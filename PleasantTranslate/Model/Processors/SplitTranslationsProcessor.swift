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
                Task { @MainActor in self.resetProcessor() }
            })
            .store(in: &bindings)

        document?.$secondaryTargetLanguage
            .map { $0.twoLetterCode }
            .removeDuplicates()
            .dropFirst()
            .sink(receiveValue: { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in self.resetProcessor() }
            })
            .store(in: &bindings)

        $cachedResult
            .map { cachedResults in
                guard let processResult = cachedResults?.processingResult,
                      case .success(let result) = processResult,
                      let output = result as? SplitTranslationsOutput else {
                    return []
                }
                return output.primary
            }
            .assign(to: &$translatedSubtitles)

        $cachedResult
            .map { cachedResults in
                guard let processResult = cachedResults?.processingResult,
                      case .success(let result) = processResult,
                      let output = result as? SplitTranslationsOutput else {
                    return []
                }
                return output.secondary ?? []
            }
            .assign(to: &$secondaryTranslatedSubtitles)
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
                content: { (content: SplitTranslationsOutput) in
                    SplitTranslationsResultsContentView(processor: self, output: content)
                }
            )
        )
    }

    func languageDisplayName(for code: LanguageTwoLetterCode) -> String {
        if let option = document?.availableTargetLanguages.first(where: { $0.id == code }) {
            return option.displayName
        }
        return Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    func targetLanguageHandler(for code: LanguageTwoLetterCode) -> (any TargetLanguageHandler)? {
        guard let document else { return nil }
        return targetLanguageHandler(for: code, in: document)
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
        secondaryIssues.removeAll()
        numberOfSubtitles = 0
        originalSubtitles = []
        translatedSentences = []
        secondaryTranslatedSentences = []
        translatedSubtitles = []
        secondaryTranslatedSubtitles = []
    }
    
    // MARK: - Processor
    override func process(input: Any?) async -> Result<Any, Error> {
        guard let translationOutput = input as? TranslationOutput else {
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
        
        let primaryHandler = targetLanguageHandler(for: translationOutput.primaryLanguageCode, in: document)
            ?? document.targetLanguageHandler
        let preserveFormattingTags = (document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)?.htmlTagHandling == .keepBasicFormatting

        let primaryResult = split(
            sentences: translationOutput.primary,
            originalSubtitles: originalSubtitles,
            targetLanguageHandler: primaryHandler,
            preserveFormattingTags: preserveFormattingTags
        )

        var secondaryResult: (subtitles: [Subtitle], issues: [Issue])?
        var resolvedSecondaryCode: LanguageTwoLetterCode?
        if let secondarySentences = translationOutput.secondary,
           let secondaryCode = translationOutput.secondaryLanguageCode,
           let secondaryHandler = targetLanguageHandler(for: secondaryCode, in: document) {
            secondaryResult = split(
                sentences: secondarySentences,
                originalSubtitles: originalSubtitles,
                targetLanguageHandler: secondaryHandler,
                preserveFormattingTags: preserveFormattingTags
            )
            resolvedSecondaryCode = secondaryCode
        }

        let finalSecondaryResult = secondaryResult

        let output = SplitTranslationsOutput(
            primary: primaryResult.subtitles,
            secondary: finalSecondaryResult?.subtitles,
            primaryLanguageCode: translationOutput.primaryLanguageCode,
            secondaryLanguageCode: resolvedSecondaryCode
        )
        
        await MainActor.run {
            self.translatedSubtitles = primaryResult.subtitles
            self.secondaryTranslatedSubtitles = finalSecondaryResult?.subtitles ?? []
            self.numberOfSubtitles = primaryResult.subtitles.count
            self.originalSubtitles = originalSubtitles
            self.translatedSentences = translationOutput.primary
            self.secondaryTranslatedSentences = finalSecondaryResult != nil ? (translationOutput.secondary ?? []) : []
            self.issues = primaryResult.issues
            self.secondaryIssues = finalSecondaryResult?.issues ?? []
        }
        
        return .success(output)
    }
    
    // MARK: - Service
    private func targetLanguageHandler(for code: LanguageTwoLetterCode,
                                       in document: PleasantTranslateDocument) -> (any TargetLanguageHandler)? {
        if document.targetLanguage.twoLetterCode == code {
            return document.targetLanguageHandler
        }
        if case .target(let handlerType) = document.secondaryTargetLanguage,
           handlerType.twoLetterCode == code {
            return handlerType.init()
        }
        return document.availableTargetLanguages.first(where: { $0.id == code })?.payload.init()
    }

    private func split(sentences: [Sentence],
                       originalSubtitles: [Subtitle],
                       targetLanguageHandler: any TargetLanguageHandler,
                       preserveFormattingTags: Bool) -> (subtitles: [Subtitle], issues: [Issue]) {
        var translatedSubtitlesByIndex: [Int: Subtitle] = [:]
        var lineOffsetsBySubtitleIndex: [Int: Int] = [:]
        var lastSentenceBySubtitleIndex: [Int: Sentence] = [:]
        var outerTagsBySubtitleAndLine: [Int: [Int: [[String]]]] = [:]
        var collectedIssues: [Issue] = []
        
        for sentence in sentences {
            let lineSplits = sentence.calculateSplits(subtitles: originalSubtitles,
                                                      targetLanguageHandler: targetLanguageHandler,
                                                      preserveFormattingTags: preserveFormattingTags)
            var splittedLines = sentence.split(at: lineSplits, preserveFormattingTags: preserveFormattingTags)
            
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
                    collectedIssues.append(.init(sentence: sentence, reason: .lessLines))
                } else {
                    let translatedLine = splittedLines.removeFirst()
                    let appended = targetLanguageHandler.append(senctenceWithText: translatedLine, to: line)
                    let appendedLength = preserveFormattingTags ? FormattingTagHelper.visibleCount(of: appended) : appended.count
                    if appendedLength > targetLanguageHandler.maxLineLength && translatedSubtitle.lines.count < 3 {
                        isLineExisting = false
                        line = translatedLine
                        isVirtualSplit = true
                    } else {
                        line = appended
                    }
                    
                    var lines = translatedSubtitle.lines
                    let targetLineIndex: Int
                    if isLineExisting {
                        targetLineIndex = lineSplit.lineIndex + lineOffset
                        lines[targetLineIndex] = line.trimmingCharacters(in: CharacterSet.whitespaces)
                    } else {
                        lines.append(line.trimmingCharacters(in: CharacterSet.whitespaces))
                        targetLineIndex = lines.count - 1
                    }
                    translatedSubtitle.lines = lines

                    if preserveFormattingTags {
                        let sourceOuterTags = sentence.sources.first(where: {
                            $0.subtitleIndex == lineSplit.subtitleIndex && $0.lineIndex == lineSplit.lineIndex
                        })?.outerTags ?? []
                        outerTagsBySubtitleAndLine[lineSplit.subtitleIndex, default: [:]][targetLineIndex, default: []]
                            .append(sourceOuterTags)
                    }
                }
                translatedSubtitlesByIndex[lineSplit.subtitleIndex] = translatedSubtitle
                lastSentenceBySubtitleIndex[lineSplit.subtitleIndex] = sentence
                
                if isVirtualSplit {
                    lineOffsetsBySubtitleIndex[lineSplit.subtitleIndex, default: 0] += 1
                    if translatedSubtitle.lines.count <= 2 {
                        collectedIssues.append(.init(sentence: sentence, reason: .longLineSplit))
                    }
                }
            }
        }
        
        var translatedSubtitles: [Subtitle] = []
        for subtitleIndex in translatedSubtitlesByIndex.keys.sorted() {
            guard var subtitle = translatedSubtitlesByIndex[subtitleIndex] else { continue }
            var wasRebalanced = false
            if subtitle.lines.count > 2 {
                let targetLineCount = originalSubtitles[subtitleIndex].lines.count
                let rebalanced = Self.rebalanceLines(subtitle.lines,
                                                     targetLineCount: targetLineCount,
                                                     targetLanguageHandler: targetLanguageHandler,
                                                     preserveFormattingTags: preserveFormattingTags)
                subtitle = subtitle.copyByReplacing(lines: rebalanced)
                wasRebalanced = true
            }
            if preserveFormattingTags {
                let wrappedLines = Self.applyOuterTags(to: subtitle.lines,
                                                       lineOuterTags: outerTagsBySubtitleAndLine[subtitleIndex],
                                                       wasRebalanced: wasRebalanced)
                subtitle = subtitle.copyByReplacing(lines: wrappedLines)
            }
            if subtitle.lines.count > 2, let sentence = lastSentenceBySubtitleIndex[subtitleIndex] {
                collectedIssues.append(.init(sentence: sentence, reason: .moreThan2Lines))
            }
            translatedSubtitles.append(subtitle)
        }

        return (translatedSubtitles, collectedIssues)
    }

    private static func rebalanceLines(_ lines: [String],
                                       targetLineCount: Int,
                                       targetLanguageHandler: any TargetLanguageHandler,
                                       preserveFormattingTags: Bool = false) -> [String] {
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
            resultLines.append(contentsOf: wrapSegment(segment,
                                                       targetLanguageHandler: targetLanguageHandler,
                                                       preserveFormattingTags: preserveFormattingTags))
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
                let candidateLength = preserveFormattingTags
                    ? FormattingTagHelper.visibleCount(of: candidate)
                    : candidate.count
                if candidateLength <= targetLanguageHandler.maxLineLength && candidateLength < bestLength {
                    bestLength = candidateLength
                    bestMergeIndex = index
                    bestMergedText = candidate
                }
            }

            guard let mergeIndex = bestMergeIndex, let mergedText = bestMergedText else {
                break
            }
            resultLines.replaceSubrange(mergeIndex...(mergeIndex + 1), with: [mergedText])
        }

        if preserveFormattingTags {
            resultLines = FormattingTagHelper.balanceTagsAcrossFragments(resultLines)
        }

        return resultLines
    }

    private static func wrapSegment(_ segment: String,
                                    targetLanguageHandler: any TargetLanguageHandler,
                                    preserveFormattingTags: Bool = false) -> [String] {
        let maxLength = targetLanguageHandler.maxLineLength
        let segmentLength = preserveFormattingTags
            ? FormattingTagHelper.visibleCount(of: segment)
            : segment.count
        guard segmentLength > maxLength, maxLength > 0 else {
            return [segment]
        }

        let lineCount = max(2, Int(ceil(Double(segmentLength) / Double(maxLength))))
        let baseLength = segmentLength / lineCount
        var remainder = segmentLength % lineCount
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

        let optimizedSplits = targetLanguageHandler.optimizeSplits(for: segment,
                                                                   splits: dummySplits,
                                                                   preserveFormattingTags: preserveFormattingTags)
        var fragments: [String] = []
        if preserveFormattingTags {
            let mapper = TaggedTextMapper(taggedText: segment)
            let plainText = mapper.plainText
            var plainLowerBound = plainText.startIndex
            for split in optimizedSplits.dropLast() {
                guard let plainUpperBound = plainText.index(plainLowerBound,
                                                            offsetBy: split.proposedSplitPosition,
                                                            limitedBy: plainText.endIndex) else {
                    break
                }
                let taggedRange = mapper.taggedRange(forPlainRange: plainLowerBound..<plainUpperBound)
                let fragment = String(segment[taggedRange]).trimmingCharacters(in: .whitespaces)
                if !fragment.isEmpty {
                    fragments.append(fragment)
                }
                plainLowerBound = plainUpperBound
            }
            let trailingRange = mapper.taggedRange(forPlainRange: plainLowerBound..<plainText.endIndex)
            let trailing = String(segment[trailingRange]).trimmingCharacters(in: .whitespaces)
            if !trailing.isEmpty {
                fragments.append(trailing)
            }
            return fragments.isEmpty ? [segment] : fragments
        }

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

    private static func applyOuterTags(to lines: [String],
                                       lineOuterTags: [Int: [[String]]]?,
                                       wasRebalanced: Bool) -> [String] {
        guard let lineOuterTags, !lineOuterTags.isEmpty else { return lines }
        if wasRebalanced {
            let allTags = lineOuterTags.values.flatMap { $0 }
            guard let sharedTags = sharedNonEmptyOuterTags(from: allTags) else { return lines }
            return lines.map { wrapIfNeeded($0, withOuterTags: sharedTags) }
        } else {
            return lines.enumerated().map { index, line in
                guard let candidates = lineOuterTags[index],
                      let sharedTags = sharedNonEmptyOuterTags(from: candidates) else {
                    return line
                }
                return wrapIfNeeded(line, withOuterTags: sharedTags)
            }
        }
    }

    private static func sharedNonEmptyOuterTags(from candidates: [[String]]) -> [String]? {
        guard let first = candidates.first, !first.isEmpty else { return nil }
        return candidates.allSatisfy { $0 == first } ? first : nil
    }

    private static func wrapIfNeeded(_ line: String, withOuterTags tags: [String]) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return line }
        let existingOuterTags = FormattingTagHelper.extractOuterLineTags(from: trimmed).tags
        if existingOuterTags == tags {
            return line
        }
        return FormattingTagHelper.wrap(line, withOuterTags: tags)
    }
    
    // MARK: - Publishers
    @Published var numberOfSubtitles: Int = 0
    @Published var translatedSubtitles: [Subtitle] = []
    @Published var secondaryTranslatedSubtitles: [Subtitle] = []
    @Published var issues: [Issue] = []
    @Published var secondaryIssues: [Issue] = []
    @Published var selectedDisplayLanguage: LanguageTwoLetterCode?
    
    // MARK: - iVars
    private(set) var originalSubtitles: [Subtitle] = []
    private(set) var translatedSentences: [Sentence] = []
    private(set) var secondaryTranslatedSentences: [Sentence] = []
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

private struct SplitTranslationsResultsContentView: View {
    @ObservedObject var processor: SplitTranslationsProcessor
    let output: SplitTranslationsOutput

    private var activeLanguageCode: LanguageTwoLetterCode {
        if let selected = processor.selectedDisplayLanguage,
           selected == output.primaryLanguageCode || selected == output.secondaryLanguageCode {
            return selected
        }
        return output.primaryLanguageCode
    }

    private var displayedSubtitles: [Subtitle] {
        if let secondary = output.secondary,
           let secondaryCode = output.secondaryLanguageCode,
           activeLanguageCode == secondaryCode {
            return secondary
        }
        return output.primary
    }

    private var displayedSentences: [Sentence] {
        if let secondaryCode = output.secondaryLanguageCode,
           activeLanguageCode == secondaryCode,
           !processor.secondaryTranslatedSentences.isEmpty {
            return processor.secondaryTranslatedSentences
        }
        return processor.translatedSentences
    }

    private var activeTargetLanguageHandler: (any TargetLanguageHandler)? {
        processor.targetLanguageHandler(for: activeLanguageCode) ?? processor.document?.targetLanguageHandler
    }

    var body: some View {
        VStack(spacing: 8) {
            if output.secondary != nil, let secondaryCode = output.secondaryLanguageCode {
                Picker("Target Language", selection: Binding(
                    get: { activeLanguageCode },
                    set: { processor.selectedDisplayLanguage = $0 }
                )) {
                    Text(processor.languageDisplayName(for: output.primaryLanguageCode))
                        .tag(output.primaryLanguageCode)
                    Text(processor.languageDisplayName(for: secondaryCode))
                        .tag(secondaryCode)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.top, 8)
            }

            ScrollView {
                LazyVStack {
                    ForEach(displayedSentences) { sentence in
                        VStack {
                            TranslatedSubtitleView(sentence: sentence,
                                                   originalSubtitles: processor.originalSubtitles,
                                                   translatedSubtitles: displayedSubtitles,
                                                   targetLanguageHandler: activeTargetLanguageHandler)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
