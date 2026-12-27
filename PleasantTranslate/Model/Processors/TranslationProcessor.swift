//
//  TranslationProcessor.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 15.05.21.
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
//import AnyCodable
import Combine
import NaturalLanguage

class TranslationProcessor: Processor {
    // MARK: - Initialization
    required init(inputProvider: Processor?, document: PleasantTranslateDocument) {
        translationServiceName = document.translationService.displayName
        super.init(inputProvider: inputProvider, document: document)
    }
    
    required init(from decoder: Decoder) throws {
        translationServiceName = "Decoded"
        try super.init(from: decoder)
        
        let container = try decoder.container(keyedBy: CodingKeys.self)
        glossarySource = try container.decode(.glossarySource)
        glossaryTarget = try container.decode(.glossaryTarget)
        glossary = try container.decode(.glossary)
        contextMode = try container.decodeIfPresent(.contextMode) ?? .off
        customContext = try container.decodeIfPresent(.customContext) ?? ""
        detectedContext = try container.decodeIfPresent(.detectedContext) ?? ""
    }
    
    override func initalSetup(inputProvider: Processor?, document: PleasantTranslateDocument) {
        super.initalSetup(inputProvider: inputProvider, document: document)
        translationServiceName = document.translationService.displayName
        addDocumentBindings()
    }
    
    override func encode(to encoder: Encoder) throws {
        try super.encode(to: encoder)
        
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(glossarySource, forKey: .glossarySource)
        try container.encode(glossaryTarget, forKey: .glossaryTarget)
        try container.encode(glossary, forKey: .glossary)
        try container.encode(contextMode, forKey: .contextMode)
        try container.encode(customContext, forKey: .customContext)
        try container.encode(detectedContext, forKey: .detectedContext)
    }
    
    override func addBindings() {
        super.addBindings()

        addDocumentBindings()

        $contextMode
            .dropFirst()
            .sink(receiveValue: { [weak self] _ in
                guard let self else { return }
                Task { await self.resetProcessor() }
            })
            .store(in: &bindings)

        $customContext
            .dropFirst()
            .sink(receiveValue: { [weak self] _ in
                guard let self else { return }
                Task { await self.resetProcessor() }
            })
            .store(in: &bindings)

        $detectedContext
            .dropFirst()
            .sink(receiveValue: { [weak self] _ in
                guard let self, !self.isDetectingContext, self.contextMode == .auto else { return }
                Task { await self.resetProcessor() }
            })
            .store(in: &bindings)
    }
    
    // MARK: - UI
    override var processorName: String { NSLocalizedString("Translate", comment: "") }
    override var settingsView: AnyView {
        AnyView(
            ProcessingStepView(processor: self) {
                TranslationSettingsView(processor: self)
            }
        )
    }
    
    override var resultsView: AnyView {
        AnyView(
            ProcessingResultView(
                processor: self,
                content: { (content: ([Sentence], [Sentence])) in
                    ScrollView {
                        LazyVStack {
                            ForEach(Array(zip(content.0, content.1)), id: \.0.id) { translation in
                                VStack {
                                    TranslationView(original: translation.1, translation: translation.0)
                                    Divider()
                                }
                            }
                        }
                    }
                }
            )
        )
    }
    
    @MainActor
    override func resetProcessor() {
        super.resetProcessor()
        translatedCharacterCount = 0
        self.processingTime = nil
        self.usageSummary = nil
    }

    /// Removes all cached glossary translations and resets cached translation results.
    @MainActor
    func clearGlossary() {
        glossary = [:]
        glossarySource = ""
        glossaryTarget = ""
        resetProcessor()
    }

    private func addDocumentBindings() {
        documentBindings.removeAll()
        guard let document else { return }

        document.$translationService
            .map { $0.displayName }
            .sink { [weak self] name in
                self?.translationServiceName = name
            }
            .store(in: &documentBindings)

        let serviceChanged = document.$translationService
            .map { $0.identifier }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        let sourceChanged = document.$sourceLanguage
            .map { $0.twoLetterCode }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        let targetChanged = document.$targetLanguage
            .map { $0.twoLetterCode }
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }

        Publishers.Merge3(serviceChanged, sourceChanged, targetChanged)
            .sink { [weak self] in
                self?.resetGlossaryAndProcessor()
            }
            .store(in: &documentBindings)
    }

    private func resetGlossaryAndProcessor() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.clearGlossary()
            }
        } else {
            Task { @MainActor in
                self.clearGlossary()
            }
        }
    }
    
    override func process(input: Any?) async -> Result<Any, Error> {
        guard let originalSentences = input as? [Sentence] else {
            return .failure(ProcessorError.wrongInputFormat)
        }
        
        guard let document else {
            return .failure(ProcessorError.noDocument)
        }
        
        do {
            let progress = Progress(totalUnitCount: Int64(originalSentences.count))
            let apiKey = try resolveApiKey(for: document)

            let translatorId = document.translationService.identifier
            let modelId = document.translationService.modelIdentifierForSupportCache
            let sourceCode = document.sourceLanguage.twoLetterCode
            let targetCode = document.targetLanguage.twoLetterCode

            var resolvedSourceLanguage: String?
            if document.sourceLanguage.isFallback {
                guard document.translationService.supportsFallbackSourceLanguages else {
                    throw TranslatorError.unsupportedSourceLanguage(
                        languageName: document.sourceLanguage.displayName,
                        serviceName: document.translationService.displayName
                    )
                }
            }

            let supportedSourceLanguages = try await document.translationService.fetchSupportedSourceLanguages(
                apiKey: apiKey,
                urlSession: .shared
            )

            var needsLLMPairVerification = false
            if let supported = supportedSourceLanguages {
                if let matchedCode = document.translationService.resolveSourceLanguageCode(
                    sourceCode,
                    supportedLanguages: supported
                ) {
                    LanguagePairSupportStore.shared.setStatus(
                        .supported,
                        reason: nil,
                        translator: translatorId,
                        model: modelId,
                        source: sourceCode,
                        target: targetCode
                    )
                    if document.sourceLanguage.isFallback {
                        resolvedSourceLanguage = matchedCode
                    }
                } else {
                    LanguagePairSupportStore.shared.setStatus(
                        .unsupported,
                        reason: nil,
                        translator: translatorId,
                        model: modelId,
                        source: sourceCode,
                        target: targetCode
                    )
                    throw TranslatorError.unsupportedSourceLanguage(
                        languageName: document.sourceLanguage.displayName,
                        serviceName: document.translationService.displayName
                    )
                }
            } else {
                if let cachedEntry = LanguagePairSupportStore.shared.entry(
                    translator: translatorId,
                    model: modelId,
                    source: sourceCode,
                    target: targetCode
                ) {
                    if cachedEntry.status == .unsupported {
                        throw TranslatorError.unsupportedLanguagePair(
                            sourceName: document.sourceLanguage.displayName,
                            targetName: document.targetLanguage.displayName,
                            serviceName: document.translationService.displayName,
                            reason: cachedEntry.reason
                        )
                    }
                } else {
                    needsLLMPairVerification = true
                }
            }

            let translator = try makeTranslator(
                for: document,
                progress: progress,
                resolvedSourceLanguage: resolvedSourceLanguage
            )

            if needsLLMPairVerification {
                do {
                    try await translator.verifyLanguagePairSupport(
                        sourceLanguageDisplayName: document.sourceLanguage.displayName,
                        targetLanguageDisplayName: document.targetLanguage.displayName
                    )
                    LanguagePairSupportStore.shared.setStatus(
                        .supported,
                        reason: nil,
                        translator: translatorId,
                        model: modelId,
                        source: sourceCode,
                        target: targetCode
                    )
                } catch let error as TranslatorError {
                    if case .unsupportedLanguagePair(_, _, _, let reason) = error {
                        LanguagePairSupportStore.shared.setStatus(
                            .unsupported,
                            reason: reason,
                            translator: translatorId,
                            model: modelId,
                            source: sourceCode,
                            target: targetCode
                        )
                    }
                    throw error
                }
            }

            await MainActor.run {
                self.originalSentences = originalSentences
            }
            
            if glossarySource != document.sourceLanguage.twoLetterCode
                || glossaryTarget != document.targetLanguage.twoLetterCode {
                await MainActor.run {
                    glossary = [:]
                    glossarySource = document.sourceLanguage.twoLetterCode
                    glossaryTarget = document.targetLanguage.twoLetterCode
                }
            }
            
            let startTranslationAt = Date()
            
            await MainActor.run {
                self.progress = progress
                self.toTranslateCharacterCount = originalSentences.reduce(0, { $0 + $1.text.count })
            }

            translator.translationContext = await resolveEffectiveContext(using: translator, sentences: originalSentences)

            let (translatedSentences, translatedCharacters) = try await translator.translate(sentences: originalSentences)
            
            let endTranslationAt = Date()
            
            let duration = endTranslationAt.timeIntervalSince(startTranslationAt)
            let formattedDuration = durationFormatter.string(from: duration)
            
            await MainActor.run {
                self.glossary = translator.glossary
                self.processingTime = formattedDuration ?? String(format: NSLocalizedString("%1.1lf s", comment: ""), duration)
                self.progress = nil
                self.translatedCharacterCount = translatedCharacters
                self.usageSummary = translator.lastTranslationUsage
            }
            return .success((translatedSentences, originalSentences))
        } catch {
            await MainActor.run {
                self.progress = nil
            }
            return .failure(error)
        }
    }
    
    /// Resolves the effective translation context string for the current `contextMode` and `translator`.
    func resolveEffectiveContext(using translator: any Translator, sentences: [Sentence]) async -> String? {
        switch contextMode {
        case .off:
            return nil
        case .custom:
            let trimmed = customContext.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .auto:
            guard type(of: translator).supportsAutoContextDetection else {
                return nil
            }
            let cached = detectedContext.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cached.isEmpty {
                return cached
            }
            await MainActor.run {
                self.isDetectingContext = true
                self.contextDetectionError = nil
            }
            do {
                let (titleHint, sampleLines) = contextDetectionInput(from: sentences)
                let detected = try await translator.detectTranslationContext(filename: titleHint, sampleLines: sampleLines)
                let trimmed = detected.trimmingCharacters(in: .whitespacesAndNewlines)
                await MainActor.run {
                    self.detectedContext = trimmed
                    self.contextDetectionError = nil
                    self.isDetectingContext = false
                }
                return trimmed.isEmpty ? nil : trimmed
            } catch {
                logger.warning("Auto-detecting translation context failed: \(error.localizedDescription)")
                await MainActor.run {
                    self.contextDetectionError = error.localizedDescription
                    self.isDetectingContext = false
                }
                return nil
            }
        default:
            return contextMode.promptDescription
        }
    }

    /// Triggers on-demand context detection from the UI using available sample sentences and the source filename.
    @MainActor
    func detectContextNow() {
        guard let document,
              document.translationService.supportsAutoContextDetection,
              !isDetectingContext else {
            return
        }

        isDetectingContext = true
        contextDetectionError = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isDetectingContext = false }

            do {
                let translator = try self.makeTranslator(for: document, progress: Progress())
                let sampleSentences: [Sentence]
                if case .success(let input) = self.inputProvider?.cachedResult?.processingResult,
                   let sentences = input as? [Sentence] {
                    sampleSentences = sentences
                } else {
                    sampleSentences = []
                }
                let (titleHint, sampleLines) = self.contextDetectionInput(from: sampleSentences)
                let detected = try await translator.detectTranslationContext(filename: titleHint, sampleLines: sampleLines)
                self.detectedContext = detected.trimmingCharacters(in: .whitespacesAndNewlines)
                if self.contextMode == .auto {
                    self.resetProcessor()
                }
            } catch {
                self.logger.warning("On-demand context detection failed: \(error.localizedDescription)")
                self.contextDetectionError = error.localizedDescription
            }
        }
    }

    private func contextDetectionInput(from sentences: [Sentence]) -> (titleHint: String?, sampleLines: [String]) {
        let titleHint = TranslationContextHelper.cleanedTitleHint(from: document?.currentSourceUrl)
        let sampleLines = Array(sentences.prefix(15)).map(\.text)
        return (titleHint, sampleLines)
    }

    private func resolveApiKey(for document: PleasantTranslateDocument) throws -> String {
        guard document.translationService.needsApiKey else {
            return ""
        }
        guard let apiKeyRecord = ApiKeyStorage.shared.selectedApiKey(for: document.translationService.identifier),
              let key = apiKeyRecord.apiKey else {
            throw ProcessorError.noApiKey
        }
        return key
    }

    private func makeTranslator(
        for document: PleasantTranslateDocument,
        progress: Progress,
        resolvedSourceLanguage: String? = nil
    ) throws -> any Translator {
        let apiKey = try resolveApiKey(for: document)

        return try document.translationService.init(
            apiKey: apiKey,
            sourceLanguage: resolvedSourceLanguage ?? document.sourceLanguage.twoLetterCode,
            targetLanguage: document.targetLanguage.twoLetterCode,
            glossary: glossary,
            progress: progress
        )
    }

    var estimatedUsageSummary: TranslationUsageSummary? {
        guard let document,
              case .success(let input) = inputProvider?.cachedResult?.processingResult,
              let sentences = input as? [Sentence] else {
            return nil
        }
        return document.translationService.estimateUsage(
            for: sentences,
            glossary: glossary,
            sourceLanguage: document.sourceLanguage.twoLetterCode,
            targetLanguage: document.targetLanguage.twoLetterCode
        )
    }

    // MARK: - Publishers
    @Published var changedSubtitles: [ChangedSubtitle] = []
    @Published var translationServiceName: String
    @Published var progress: Progress?
    @Published var toTranslateCharacterCount: Int = 0
    @Published var translatedCharacterCount: Int = 0
    @Published var processingTime: String? = nil
    @Published var usageSummary: TranslationUsageSummary? = nil
    @Published var glossary: [String: String] = [:]
    @Published var contextMode: TranslationContextMode = .off
    @Published var customContext: String = ""
    @Published var detectedContext: String = ""
    @Published var isDetectingContext: Bool = false
    @Published var contextDetectionError: String? = nil

    // MARK: - iVars
    private var glossarySource: String = ""
    private var glossaryTarget: String = ""
    private var originalSentences: [Sentence]?
    private var bindings: [AnyCancellable] = []
    private var documentBindings: [AnyCancellable] = []
    
    // MARK: - Constants
    private let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [ .hour, .minute, .second ]
        formatter.zeroFormattingBehavior = [ .pad ]
        return formatter
    }()

    private enum CodingKeys: CodingKey {
        case disabledSubtitleIds
        case glossarySource
        case glossaryTarget
        case glossary
        case contextMode
        case customContext
        case detectedContext
    }
}
