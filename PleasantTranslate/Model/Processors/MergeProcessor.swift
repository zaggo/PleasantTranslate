//
//  MergeProcessor.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 27.05.21.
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

import Foundation
import SwiftUI
import Combine

class MergeProcessor: Processor {
    // MARK: - Initialization
    required init(inputProvider: Processor?, document: PleasantTranslateDocument) {
        super.init(inputProvider: inputProvider, document: document)
        bindDocumentSettings(document: document)
    }
    
    required init(from decoder: Decoder) throws {
        try super.init(from: decoder)
        
        let container = try decoder.container(keyedBy: CodingKeys.self)
        
        legacyDecodedIsEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
    }
    
    override func encode(to encoder: Encoder) throws {
        try super.encode(to: encoder)
        
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
    }

    override func initalSetup(inputProvider: Processor?, document: PleasantTranslateDocument) {
        super.initalSetup(inputProvider: inputProvider, document: document)
        bindDocumentSettings(document: document)
    }

    // MARK: - UI
    override var processorName: String { NSLocalizedString("Merge", comment: "") }
    override var settingsView: AnyView {
        AnyView(
            ProcessingStepView(processor: self) {
                MergeSettingsView(processor: self)
            }
        )
    }
    
    override var resultsView: AnyView {
        AnyView(
            ProcessingResultView(
                processor: self,
                content: { (content: [Subtitle]) in
                    SubtitlesView(subtitles: content)
                })
        )
    }

    // MARK: - API
    @MainActor
    override func resetProcessor() {
        super.resetProcessor()
        processedSubtitlesCount = 0
    }

    // MARK: - Processor
    override func process(input: Any?) async -> Result<Any, Error> {
        let mode = document?.secondaryTargetLanguage ?? .none
        let primary: [Subtitle]
        let secondary: [Subtitle]?
        if let output = input as? SplitTranslationsOutput {
            primary = output.primary
            secondary = output.secondary
        } else if let subtitles = input as? [Subtitle], mode == .none {
            primary = subtitles
            secondary = nil
        } else {
            return .failure(ProcessorError.wrongInputFormat)
        }

        switch mode {
        case .none:
            return .success(primary)

        case .source:
            guard let versionedProcessingResults = inputProvider?.processedOutput(from: PurgeCCProcessor.id),
                  case .success(let result) = versionedProcessingResults.processingResult,
                  let originalSubtitles = result as? [Subtitle] else {
                return .failure(ProcessorError.wrongInputFormat)
            }

            let processedSubtitles = merge(primary, with: originalSubtitles)
            await setProcessedSubtitlesCount(processedSubtitles.count)
            return .success(processedSubtitles)

        case .target:
            guard let secondary else {
                return .failure(ProcessorError.wrongInputFormat)
            }

            let processedSubtitles = merge(primary, with: secondary)
            await setProcessedSubtitlesCount(processedSubtitles.count)
            return .success(processedSubtitles)
        }
    }

    private func merge(_ primary: [Subtitle], with secondary: [Subtitle]) -> [Subtitle] {
        let secondaryById = Dictionary(secondary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return primary.map { subtitle in
            if let matched = secondaryById[subtitle.id] {
                return subtitle.copyByReplacing(lines: subtitle.lines + matched.lines)
            }
            return subtitle
        }
    }

    private func bindDocumentSettings(document: PleasantTranslateDocument) {
        bindings.removeAll()

        document.$secondaryTargetLanguage
            .map { $0 != .none }
            .assign(to: &$isEnabled)

        document.$secondaryTargetLanguage
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.resetProcessor() }
            }
            .store(in: &bindings)

        Publishers.CombineLatest(document.$targetLanguage, document.$secondaryTargetLanguage)
            .map { primary, secondary -> String? in
                switch secondary {
                case .none:
                    return nil
                case .source:
                    return "\(primary.displayName) + \(NSLocalizedString("Source", comment: ""))"
                case .target(let handler):
                    return "\(primary.displayName) + \(handler.displayName)"
                }
            }
            .assign(to: &$activeModeDescription)
    }

    @MainActor
    private func setProcessedSubtitlesCount(_ count: Int) {
        self.processedSubtitlesCount = count
    }
    
    // MARK: - Publishers
    @Published var processedSubtitlesCount: Int = 0
    @Published private(set) var activeModeDescription: String?

    // MARK: - iVars
    private(set) var legacyDecodedIsEnabled: Bool = false
    private var bindings = Set<AnyCancellable>()
    
    // MARK: - Constants
    private enum CodingKeys: CodingKey {
        case isEnabled
    }
}
