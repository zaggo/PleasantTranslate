//
//  ParseSentencesProcessor.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 14.05.21.
//
//  Copyright © 2023 Pleasant Software, Freiburg
//
//  This file is part of PleasantTranslate.
//
//  PleasantTranslate is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  any later version.
//
//  PleasantTranslate is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with PleasantTranslate. If not, see <http://www.gnu.org/licenses/>.
//

import SwiftUI
import Combine
import NaturalLanguage

class ParseSentencesProcessor: Processor {

    // MARK: - UI
    override var processorName: String { NSLocalizedString("Parse Sentences", comment: "") }
    override var settingsView: AnyView {
        AnyView(
            ProcessingStepView(processor: self) {
                ParseSentencesSettingsView(processor: self)
            }
        )
    }
    
    override var resultsView: AnyView {
        var subtitles: [Subtitle] = []
        if let prewashResults = inputProvider?.processedOutput(from: PrewashProcessor.id),
           case .success(let result) = prewashResults.processingResult {
              subtitles = result as? [Subtitle] ?? []
        }

        return AnyView(
            ProcessingResultView(
                processor: self,
                content: { (content: [Sentence]) in
                    SentencesView(sentences: content, subtitles: subtitles)
                })
        )
    }

    // MARK: - Processor
    override func process(input: Any?) async -> Result<Any, Error> {
        guard let originalSubtitles = input as? [Subtitle] else {
            return .failure(ProcessorError.wrongInputFormat)
        }
                
        guard let document else {
            return .failure(ProcessorError.noDocument)
        }
        
        let hyphenRegEx = /^[\-–—]\s*(.*)$/
        let startEllipsisRegEx = /^[…\.]+\s*(.+)$/
        let endEllipsisRegEx = /^(.+)\s*(…|\.{3})$/

        let keepBasicFormatting = (document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)?.htmlTagHandling == .keepBasicFormatting

        tokenizer.setLanguage(document.sourceLanguage.naturalLanguage)

        var sentences: [Sentence] = []
        var subtitleIndex = 0
        var compount: String = ""
        var taggedCompount: String = ""
        var sources: [SentenceSource] = []
        var extras: Sentence.Extras = []
        
        repeat {
            let subtitle = originalSubtitles[subtitleIndex]
            var lineIndex = 0
            while lineIndex < subtitle.lines.count {
                let rawLine = subtitle.lines[lineIndex]
                let lineContext = LineTagContext(rawLine: rawLine, keepBasicFormatting: keepBasicFormatting)
                let line = lineContext.plainLine
                for rawFragment in splitLineIntoDashFragments(line) {
                    var lineFragment = rawFragment.trimmingCharacters(in: CharacterSet.whitespaces)
                    
                    // Check if the current sentence might be complete, due to special "sentence ending" triggers
                    if let match = lineFragment.wholeMatch(of: hyphenRegEx) {
                        // Trigger 1: the remaining fragment is hyphenated
                        if !compount.isEmpty {
                            let sentenceText = keepBasicFormatting ? taggedCompount : compount
                            let sentence = Sentence(text: sentenceText, extras: extras, sources: sources)
                            sentences.append(sentence)
                        }
                        
                        // Start the next compount
                        lineFragment = String(match.1) // remove the hyphen (it's messing up the translation)
                        extras = .hyphened // … but remember the hyphen for final assembly after translation.
                        sources = []
                        compount = ""
                        taggedCompount = ""
                        if lineFragment.isEmpty {
                            continue
                        }
                    } else if let match = lineFragment.wholeMatch(of: startEllipsisRegEx) {
                        // Trigger 2: the remaining fragment starts with an ellipsis or a point
                        if !compount.isEmpty {
                            let sentenceText = keepBasicFormatting ? taggedCompount : compount
                            let sentence = Sentence(text: sentenceText, extras: extras, sources: sources)
                            sentences.append(sentence)
                        }
                        
                        // Start the next compount
                        lineFragment = String(match.1) // remove the ellipsis (it's messing up the translation)
                        extras = .startEllipsis //  … but remember the ellipsis for final assembly after translation.
                        sources = []
                        compount = ""
                        taggedCompount = ""
                    }
                    
                    if let match = lineFragment.wholeMatch(of: endEllipsisRegEx) {
                        lineFragment = String(match.1) // remove the ellipsis (it's messing up the translation)
                        //extras.insert(.endEllipsis) //  … but remember the ellipsis for final assembly after translation.
                    }
                    
                    // Add the lineFragment
                    var previousTaggedCompount = taggedCompount
                    var appendedLineFragment = (compount.isEmpty ? "" : " ") + lineFragment
                    compount += appendedLineFragment
                    
                    // Keep track of the source, the appended fragment came from:
                    // The exact range of the fragment in the original line
                    var plainFragmentRange = line.range(of: lineFragment, range: rawFragment.startIndex..<rawFragment.endIndex) ?? rawFragment.startIndex..<rawFragment.endIndex
                    var taggedLineFragment = lineContext.taggedSubstring(forPlainRange: plainFragmentRange)
                    taggedCompount += (taggedCompount.isEmpty ? "" : " ") + taggedLineFragment
                    var source = SentenceSource(subtitleIndex: subtitleIndex,
                                                lineIndex: lineIndex,
                                                range: lineContext.rawRange(forPlainRange: plainFragmentRange),
                                                outerTags: lineContext.outerTags)

                    // The compount contains now either:
                    // 1. one complete sentences
                    // 2. one or more complete sentences and maybe the beginning of another sentence
                    // 3. only the beginning of a sentence
                    // Use the NLTokenizer to find out which it is:
                    repeat {
                        // Feed the compount to the tokenizer
                        tokenizer.string = compount
                        let tokens = tokenizer.tokens(for: compount.startIndex..<compount.endIndex)
                        
                        // If there was at least one sentence recognized in the compount,
                        // we'll get a `rangeOfSentence` from the NLTokenizer
                        guard let rangeOfSentence = tokens.first else {
                            break // If not, we definitely have only a partial sentence (case 3.) -> bail
                        }
                        
                        // The found sentence reaches the end of the compount.
                        // This could mean one of two things:
                        // a. The sentence is complete
                        // b. The NLTokenizer did recognize a (partial) sentence, but it might continue
                        //    in the next subtitle/line. To be sure, we need to add more fragments
                        //    to the compount to give the NLTokenizer more context in the next iteration
                        guard rangeOfSentence.upperBound < compount.endIndex else {
                            sources.append(source) // Remember the source of the compount for now,
                            break                  // and bail…
                        }
                        
                        // The compount is longer than the recognized sentence:
                        // We have a complete sentence!
                        let detectedSentence = String(compount[rangeOfSentence])
                        
                        // Find out how much of the last added line is included in the
                        // detected sentence
                        let unusedCharsCount = compount.count-detectedSentence.count
                        if unusedCharsCount == lineFragment.count {
                            // Nothing of it… this means the sentence was already complete
                            // before adding the new fragment (but we weren't sure)
                            
                            // Add the detected sentence to the results
                            let sentenceText = keepBasicFormatting ? previousTaggedCompount : detectedSentence
                            let sentence = Sentence(text: sentenceText, extras: extras, sources: sources)
                            sentences.append(sentence)
                            
                            // Start the next compount
                            compount = lineFragment // … with the unused fragment
                            taggedCompount = taggedLineFragment
                            previousTaggedCompount = ""
                            sources = []
                            extras = []
                            continue // -> Iterate the NLTokenizer loop
                        }
                        
                        // Create a source record reflecting the true source of the sentence
                        let splitPlainIndex = line.index(plainFragmentRange.upperBound, offsetBy: -compount.count+detectedSentence.count)
                        let usedPlainRange = plainFragmentRange.lowerBound..<splitPlainIndex
                        let unusedPlainRange = splitPlainIndex..<plainFragmentRange.upperBound
                        let partialSource = SentenceSource(subtitleIndex: subtitleIndex,
                                                           lineIndex: lineIndex,
                                                           range: lineContext.rawRange(forPlainRange: usedPlainRange),
                                                           outerTags: lineContext.outerTags)
                        sources.append(partialSource)
                        
                        // Add the detected sentence to the results
                        let sentenceText: String
                        if keepBasicFormatting {
                            let usedTaggedFragment = lineContext.taggedSubstring(forPlainRange: usedPlainRange)
                            sentenceText = previousTaggedCompount.isEmpty ? usedTaggedFragment : previousTaggedCompount + " " + usedTaggedFragment
                        } else {
                            sentenceText = detectedSentence
                        }
                        let sentence = Sentence(text: sentenceText, extras: extras, sources: sources)
                        sentences.append(sentence)

                        // Start the next compount
                        let fromIndex = appendedLineFragment.index(appendedLineFragment.endIndex, offsetBy: -unusedCharsCount)
                        compount = String(appendedLineFragment[fromIndex..<appendedLineFragment.endIndex])
                        sources = []
                        extras = []

                        // Adjust the current source record to exclude the above partial part
                        guard let sourceFromIndex = line.range(of: compount, range: plainFragmentRange)?.lowerBound else {
                            fatalError("*** Cannot find \(compount) in \(line)") // Famous last words: This shouldn't happen ever!
                        }
                        plainFragmentRange = sourceFromIndex..<plainFragmentRange.upperBound
                        lineFragment = compount
                        appendedLineFragment = compount
                        taggedLineFragment = lineContext.taggedSubstring(forPlainRange: unusedPlainRange)
                        taggedCompount = taggedLineFragment
                        previousTaggedCompount = ""
                        source = SentenceSource(subtitleIndex: subtitleIndex,
                                                lineIndex: lineIndex,
                                                range: lineContext.rawRange(forPlainRange: plainFragmentRange),
                                                outerTags: lineContext.outerTags)
                    } while true
                }
                
                lineIndex += 1
            }
            
            subtitleIndex += 1
        } while(subtitleIndex < originalSubtitles.count)
        
        // Whatever is left in the compount, we add as the last sentence
        if !compount.isEmpty {
            let sentenceText = keepBasicFormatting ? taggedCompount : compount
            let sentence = Sentence(text: sentenceText, extras: extras, sources: sources)
            sentences.append(sentence)
        }

        await setStatistics(for: sentences)
        
        return .success(sentences)
    }

    // MARK: - Service
    /// Splits a subtitle line at inline dialogue dashes that follow sentence-ending punctuation
    /// so each speaker turn is processed as its own hyphenated fragment without splitting mid-sentence dashes.
    private func splitLineIntoDashFragments(_ line: String) -> [Substring] {
        let inlineDashRegEx = /([.?!…]["'”’»]?)\s+([-–—])/
        var fragments: [Substring] = []
        var currentStart = line.startIndex
        for match in line.matches(of: inlineDashRegEx) {
            let splitEnd = match.1.endIndex
            if currentStart < splitEnd {
                fragments.append(line[currentStart..<splitEnd])
            }
            currentStart = match.2.startIndex
        }
        if currentStart < line.endIndex {
            fragments.append(line[currentStart..<line.endIndex])
        }
        return fragments
    }

    @MainActor
    private func setStatistics(for sentences: [Sentence]) {
        numberOfSentences = sentences.count
        numberOfCharacters = sentences.reduce(0, { $0 + $1.text.count })
    }

    // MARK: - Publishers
    @Published var numberOfSentences: Int = 0
    @Published var numberOfCharacters: Int = 0

    // MARK: - Constants
    private let tokenizer = NLTokenizer(unit: .sentence)
}

private struct LineTagContext {
    let rawLine: String
    let outerTags: [String]
    let innerText: String
    let plainLine: String
    private let innerStartInRaw: String.Index
    private let mapper: TaggedTextMapper?

    init(rawLine: String, keepBasicFormatting: Bool) {
        self.rawLine = rawLine
        if keepBasicFormatting {
            let extracted = FormattingTagHelper.extractOuterLineTags(from: rawLine)
            self.outerTags = extracted.tags
            self.innerText = extracted.innerText
            self.innerStartInRaw = Self.findInnerStart(in: rawLine, outerTags: extracted.tags)
            let mapper = TaggedTextMapper(taggedText: extracted.innerText)
            self.mapper = mapper
            self.plainLine = mapper.plainText
        } else {
            self.outerTags = []
            self.innerText = rawLine
            self.innerStartInRaw = rawLine.startIndex
            self.mapper = nil
            self.plainLine = rawLine
        }
    }

    func taggedSubstring(forPlainRange plainRange: Range<String.Index>) -> String {
        let innerRange = mapper?.taggedRange(forPlainRange: plainRange) ?? plainRange
        return String(innerText[innerRange])
    }

    func rawRange(forPlainRange plainRange: Range<String.Index>) -> Range<String.Index> {
        guard let mapper else {
            return plainRange
        }
        let innerRange = mapper.taggedRange(forPlainRange: plainRange)
        let startOffset = innerText.distance(from: innerText.startIndex, to: innerRange.lowerBound)
        let endOffset = innerText.distance(from: innerText.startIndex, to: innerRange.upperBound)
        let rawStart = rawLine.index(innerStartInRaw, offsetBy: startOffset)
        let rawEnd = rawLine.index(innerStartInRaw, offsetBy: endOffset)
        return rawStart..<rawEnd
    }

    private static func findInnerStart(in rawLine: String, outerTags: [String]) -> String.Index {
        guard !outerTags.isEmpty else {
            return rawLine.startIndex
        }
        var idx = rawLine.startIndex
        while idx < rawLine.endIndex, rawLine[idx].unicodeScalars.allSatisfy({ CharacterSet.whitespaces.contains($0) }) {
            idx = rawLine.index(after: idx)
        }
        for tag in outerTags {
            idx = rawLine.index(idx, offsetBy: tag.count + 2)
        }
        return idx
    }
}
