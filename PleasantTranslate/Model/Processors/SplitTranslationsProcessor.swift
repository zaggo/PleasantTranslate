//
//  SplitTranslationsProcessor.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 16.05.21.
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

class SplitTranslationsProcessor: Processor {
    
    // MARK: - Initialization
    override func addBindings() {
        super.addBindings()
        
        document?.$targetLanguage
            .sink(receiveValue: { [weak self] _ in
                guard let self else { return }
                Task { await self.resetProcessor() }
            })
            .store(in: &bindings)

        $cachedResult
            .map { cachedResults in
                guard let processResult = cachedResults?.processingResult,
                      case .success(let result) = processResult,
                      let translatedSubtitles = result as? [Subtitle] else {
                    return []
                }
                return translatedSubtitles
            }
            .assign(to: &$translatedSubtitles)
    }
    
    
    // MARK: - UI
    override var processorName: String { NSLocalizedString("Split Translations", comment: "") }
    override var settingsView: AnyView {
        AnyView(
            ProcessingStepView(processor: self) {
                SplitTranslationsSettingsView(processor: self)
            }
        )
    }

    override var resultsView: AnyView {
        AnyView(
            ProcessingResultView(
                processor: self,
                content: { (content: [Subtitle]) in
                    ScrollView {
                        LazyVStack {
                            ForEach(self.translatedSentences) { sentence in
                                VStack {
                                    TranslatedSubtitleView(sentence: sentence,
                                                           originalSubtitles: self.originalSubtitles,
                                                           translatedSubtitles: content,
                                                           targetLanguageHandler: self.document?.targetLanguageHandler)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            )
        )
    }
    
    override var alternativeResultsView: AnyView {
        AnyView(SplitTranslationsIssuesView(processor: self))
    }
    
    override var alternativeResultsTitle: String? { NSLocalizedString("Issues", comment: "") }
    
    // MARK: - API
    @MainActor
    override func resetProcessor() {
        super.resetProcessor()
        issues.removeAll()
        numberOfSubtitles = 0
        originalSubtitles = []
        translatedSentences = []
    }
    
    // MARK: - Processor
    override func process(input: Any?) async -> Result<Any, Error> {
        guard let (translatedSentences, _) = input as? ([Sentence], [Sentence]) else {
            return .failure(ProcessorError.wrongInputFormat)
        }
        
        guard let document else {
            return .failure(ProcessorError.noDocument)
        }
        
        guard let prewashResults = inputProvider?.processedOutput(from: PrewashProcessor.id),
              case .success(let results) = prewashResults.processingResult,
              let originalSubtitles = results as? [Subtitle] else {
            return .failure(ProcessorError.missingInput)
        }
        
        let targetLanguageHandler = document.targetLanguageHandler
        
        var translatedSubtitlesByIndex: [Int: Subtitle] = [:]
        var lineOffsetsBySubtitleIndex: [Int: Int] = [:]
        var lastSentenceBySubtitleIndex: [Int: Sentence] = [:]
        
        for sentence in translatedSentences {
            let lineSplits = sentence.calculateSplits(subtitles: originalSubtitles,
                                                      targetLanguageHandler: targetLanguageHandler)
            var splittedLines = sentence.split(at: lineSplits)
            
            for lineSplit in lineSplits {
                guard originalSubtitles.indices.contains(lineSplit.subtitleIndex) else { continue }
                var translatedSubtitle: Subtitle
                if let existing = translatedSubtitlesByIndex[lineSplit.subtitleIndex] {
                    translatedSubtitle = existing
                } else {
                    translatedSubtitle = originalSubtitles[lineSplit.subtitleIndex].copyByReplacing(lines: [])
                }
                
                let lineOffset = lineOffsetsBySubtitleIndex[lineSplit.subtitleIndex, default: 0]
                var isLineExisting = translatedSubtitle.lines.indices.contains(lineSplit.lineIndex+lineOffset)
                var line = isLineExisting ? translatedSubtitle.lines[lineSplit.lineIndex+lineOffset] : ""
                var isVirtualSplit = lineSplit.isVirtualSplit
                if splittedLines.isEmpty {
                    await addIssue(.init(sentence: sentence, reason: .lessLines))
                } else {
                    let translatedLine = splittedLines.removeFirst()
                    let appended = targetLanguageHandler.append(senctenceWithText: translatedLine, to: line)
                    if appended.count > targetLanguageHandler.maxLineLength && translatedSubtitle.lines.count < 3 {
                        isLineExisting = false
                        line = translatedLine
                        isVirtualSplit = true
                    } else {
                        line = appended
                    }
                    
                    var lines = translatedSubtitle.lines
                    if isLineExisting {
                        lines[lineSplit.lineIndex+lineOffset] = line.trimmingCharacters(in: CharacterSet.whitespaces)
                    } else {
                        lines.append(line.trimmingCharacters(in: CharacterSet.whitespaces))
                    }
                    translatedSubtitle.lines = lines
                }
                translatedSubtitlesByIndex[lineSplit.subtitleIndex] = translatedSubtitle
                lastSentenceBySubtitleIndex[lineSplit.subtitleIndex] = sentence
                
                if isVirtualSplit {
                    lineOffsetsBySubtitleIndex[lineSplit.subtitleIndex, default: 0] += 1
                    if translatedSubtitle.lines.count <= 2 {
                        await addIssue(.init(sentence: sentence, reason: .longLineSplit))
                    }
                }
            }
        }
        
        var translatedSubtitles: [Subtitle] = []
        for subtitleIndex in translatedSubtitlesByIndex.keys.sorted() {
            guard var subtitle = translatedSubtitlesByIndex[subtitleIndex] else { continue }
            if subtitle.lines.count > 2 {
                let targetLineCount = originalSubtitles[subtitleIndex].lines.count
                let rebalanced = Self.rebalanceLines(subtitle.lines,
                                                     targetLineCount: targetLineCount,
                                                     targetLanguageHandler: targetLanguageHandler)
                subtitle = subtitle.copyByReplacing(lines: rebalanced)
            }
            if subtitle.lines.count > 2, let sentence = lastSentenceBySubtitleIndex[subtitleIndex] {
                await addIssue(.init(sentence: sentence, reason: .moreThan2Lines))
            }
            translatedSubtitles.append(subtitle)
        }
        
        await MainActor.run {
            self.translatedSubtitles = translatedSubtitles
            self.numberOfSubtitles = translatedSubtitles.count
            self.originalSubtitles = originalSubtitles
            self.translatedSentences = translatedSentences
        }
        
        return .success(translatedSubtitles)
    }
    
    // MARK: - Service
    @MainActor
    private func addIssue(_ issue: Issue) {
        self.issues.append(issue)
    }

    private static func rebalanceLines(_ lines: [String],
                                       targetLineCount: Int,
                                       targetLanguageHandler: any TargetLanguageHandler) -> [String] {
        guard !lines.isEmpty else { return lines }

        var joined = lines[0]
        for line in lines.dropFirst() {
            joined = targetLanguageHandler.append(senctenceWithText: line, to: joined)
                .trimmingCharacters(in: .whitespaces)
        }

        // Keep each dialogue turn ("- ...") on its own line first.
        let rawTurns = joined.components(separatedBy: " - ")
        var segments: [String] = []
        for (index, turn) in rawTurns.enumerated() {
            let trimmed = turn.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            segments.append(index == 0 ? trimmed : "- \(trimmed)")
        }

        var resultLines: [String] = []
        for segment in segments {
            resultLines.append(contentsOf: wrapSegment(segment, targetLanguageHandler: targetLanguageHandler))
        }

        // If we still exceed the source subtitle's line count, merge adjacent lines
        // without exceeding maxLineLength (relaxing the dialogue-dash-per-line rule).
        while resultLines.count > targetLineCount && resultLines.count > 1 {
            var bestMergeIndex: Int?
            var bestMergedText: String?
            var bestLength = Int.max

            for index in 0..<(resultLines.count - 1) {
                let candidate = targetLanguageHandler.append(senctenceWithText: resultLines[index + 1],
                                                             to: resultLines[index])
                    .trimmingCharacters(in: .whitespaces)
                if candidate.count <= targetLanguageHandler.maxLineLength && candidate.count < bestLength {
                    bestLength = candidate.count
                    bestMergeIndex = index
                    bestMergedText = candidate
                }
            }

            guard let mergeIndex = bestMergeIndex, let mergedText = bestMergedText else {
                break
            }
            resultLines.replaceSubrange(mergeIndex...(mergeIndex + 1), with: [mergedText])
        }

        return resultLines
    }

    private static func wrapSegment(_ segment: String,
                                    targetLanguageHandler: any TargetLanguageHandler) -> [String] {
        let maxLength = targetLanguageHandler.maxLineLength
        guard segment.count > maxLength, maxLength > 0 else {
            return [segment]
        }

        let lineCount = max(2, Int(ceil(Double(segment.count) / Double(maxLength))))
        let baseLength = segment.count / lineCount
        var remainder = segment.count % lineCount
        var cumulative = 0
        var dummySplits: [LineSplitInfo] = []

        for index in 0..<lineCount {
            let chunkLength = baseLength + (remainder > 0 ? 1 : 0)
            if remainder > 0 { remainder -= 1 }
            cumulative += chunkLength
            dummySplits.append(LineSplitInfo(id: "rebalance-\(index)",
                                             line: segment,
                                             subtitleIndex: 0,
                                             lineIndex: 0,
                                             isVirtualSplit: false,
                                             percentage: 1.0 / Double(lineCount),
                                             proposedSplitPosition: cumulative))
        }

        let optimizedSplits = targetLanguageHandler.optimizeSplits(for: segment, splits: dummySplits)
        var fragments: [String] = []
        var lowerBound = segment.startIndex
        for split in optimizedSplits.dropLast() {
            guard let upperBound = segment.index(lowerBound,
                                                 offsetBy: split.proposedSplitPosition,
                                                 limitedBy: segment.endIndex) else {
                break
            }
            let fragment = String(segment[lowerBound..<upperBound]).trimmingCharacters(in: .whitespaces)
            if !fragment.isEmpty {
                fragments.append(fragment)
            }
            lowerBound = upperBound
        }
        let trailing = String(segment[lowerBound..<segment.endIndex]).trimmingCharacters(in: .whitespaces)
        if !trailing.isEmpty {
            fragments.append(trailing)
        }
        return fragments.isEmpty ? [segment] : fragments
    }
    
    // MARK: - Publishers
    @Published var numberOfSubtitles: Int = 0
    @Published var translatedSubtitles: [Subtitle] = []
    @Published var issues: [Issue] = []
    
    // MARK: - iVars
    private(set) var originalSubtitles: [Subtitle] = []
    private(set) var translatedSentences: [Sentence] = []
    private var bindings: [AnyCancellable] = []

    // MARK: - Helpers
    struct Issue: Identifiable {
        let id: String = UUID().uuidString
        //        let original: Subtitle
        //        let translated: Subtitle
        let sentence: Sentence
        let reason: Reason
        
        enum Reason {
            case lessLines
            case longLineSplit
            case moreThan2Lines
        }
    }
}

extension SplitTranslationsProcessor.Issue.Reason {
    var displayString: String {
        switch self {
        case .lessLines:
            return "Less Lines"
        case .longLineSplit:
            return "Long Line Split"
        case .moreThan2Lines:
            return "More than 2 lines"
        }
    }
}
