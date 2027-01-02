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
        glossarySource = try container.decodeIfPresent(String.self, forKey: .glossarySource) ?? ""
        glossaryTarget = try container.decodeIfPresent(String.self, forKey: .glossaryTarget) ?? ""
        if let decodedGlossaries = try container.decodeIfPresent([LanguageTwoLetterCode: [String: String]].self, forKey: .glossariesByTarget) {
            glossariesByTarget = decodedGlossaries
        } else {
            let legacyGlossary = try container.decodeIfPresent([String: String].self, forKey: .glossary) ?? [:]
            if !legacyGlossary.isEmpty, !glossaryTarget.isEmpty {
                glossariesByTarget = [glossaryTarget: legacyGlossary]
            } else {
                glossariesByTarget = [:]
            }
        }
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
        try container.encode(glossariesByTarget, forKey: .glossariesByTarget)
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
                content: { (content: TranslationOutput) in
                    TranslationResultsContentView(processor: self, output: content)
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
    
    @MainActor
    override func resetProcessor() {
        super.resetProcessor()
        translatedCharacterCount = 0
        self.processingTime = nil
        self.usageSummary = nil
    }

    /// Resets cached auto-detected context when importing a new source file.
    @MainActor
    func resetAutoDetectedContextIfNeeded() {
        guard let document,
              document.translationService.supportsTranslationContext,
              document.translationService.supportsAutoContextDetection,
              contextMode == .auto else {
            return
        }
        detectedContext = ""
        contextDetectionError = nil
    }

    /// Removes cached glossary translations for a specific target language and resets cached results.
    @MainActor
    func clearGlossary(for targetCode: LanguageTwoLetterCode) {
        glossariesByTarget.removeValue(forKey: targetCode)
        if targetCode == document?.targetLanguage.twoLetterCode {
            glossaryTarget = ""
        }
        resetProcessor()
    }

    /// Removes all cached glossary translations and resets cached translation results.
    @MainActor
    func clearGlossary() {
        glossariesByTarget = [:]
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

        Publishers.Merge(serviceChanged, sourceChanged)
            .sink { [weak self] in
                self?.resetGlossaryAndProcessor()
            }
            .store(in: &documentBindings)

        document.$targetLanguage
            .map { $0.twoLetterCode }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.resetProcessorOnMainActor()
            }
            .store(in: &documentBindings)

        document.$secondaryTargetLanguage
            .map { $0.twoLetterCode }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.resetProcessorOnMainActor()
            }
            .store(in: &documentBindings)
    }

    private func resetProcessorOnMainActor() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.resetProcessor()
            }
        } else {
            Task { @MainActor in
                self.resetProcessor()
            }
        }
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
            let primaryHandler = document.targetLanguage
            let secondaryHandler: (any TargetLanguageHandler.Type)? = {
                if case .target(let handler) = document.secondaryTargetLanguage {
                    return handler
                }
                return nil
            }()

            let languageCount = secondaryHandler != nil ? 2 : 1
            let progress = Progress(totalUnitCount: Int64(originalSentences.count * languageCount))
            let apiKey = try resolveApiKey(for: document)
            let sourceCode = document.sourceLanguage.twoLetterCode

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

            await MainActor.run {
                self.originalSentences = originalSentences
            }

            if glossarySource != sourceCode {
                await MainActor.run {
                    glossariesByTarget = [:]
                    glossarySource = sourceCode
                }
            }
            let primaryTargetCode = primaryHandler.twoLetterCode
            await MainActor.run {
                glossaryTarget = primaryTargetCode
            }

            let startTranslationAt = Date()

            await MainActor.run {
                self.progress = progress
                self.toTranslateCharacterCount = originalSentences.reduce(0, { $0 + $1.text.count }) * languageCount
            }

            let sentenceCount = Int64(originalSentences.count)
            let primaryProgress = Progress(
                totalUnitCount: sentenceCount,
                parent: progress,
                pendingUnitCount: sentenceCount
            )
            let primaryResult = try await translateSentences(
                originalSentences,
                sourceCode: sourceCode,
                targetHandler: primaryHandler,
                document: document,
                apiKey: apiKey,
                supportedSourceLanguages: supportedSourceLanguages,
                progress: primaryProgress,
                translationContext: nil,
                resolveContextIfNeeded: true
            )

            var secondarySentences: [Sentence]? = nil
            var secondaryTranslatedCharacters = 0
            var secondaryUsage: TranslationUsageSummary? = nil

            if let secondaryHandler {
                let secondaryProgress = Progress(
                    totalUnitCount: sentenceCount,
                    parent: progress,
                    pendingUnitCount: sentenceCount
                )
                let secondaryResult = try await translateSentences(
                    originalSentences,
                    sourceCode: sourceCode,
                    targetHandler: secondaryHandler,
                    document: document,
                    apiKey: apiKey,
                    supportedSourceLanguages: supportedSourceLanguages,
                    progress: secondaryProgress,
                    translationContext: primaryResult.resolvedContext,
                    resolveContextIfNeeded: false
                )
                secondarySentences = secondaryResult.sentences
                secondaryTranslatedCharacters = secondaryResult.translatedCharacters
                secondaryUsage = secondaryResult.usage
            }

            let endTranslationAt = Date()
            let duration = endTranslationAt.timeIntervalSince(startTranslationAt)
            let formattedDuration = durationFormatter.string(from: duration)
            let totalTranslatedCharacters = primaryResult.translatedCharacters + secondaryTranslatedCharacters
            let combinedUsage = combineUsage(primaryResult.usage, secondaryUsage)

            await MainActor.run {
                self.processingTime = formattedDuration ?? String(format: NSLocalizedString("%1.1lf s", comment: ""), duration)
                self.progress = nil
                self.translatedCharacterCount = totalTranslatedCharacters
                self.usageSummary = combinedUsage
            }

            let output = TranslationOutput(
                original: originalSentences,
                primary: primaryResult.sentences,
                secondary: secondarySentences,
                primaryLanguageCode: primaryHandler.twoLetterCode,
                secondaryLanguageCode: secondaryHandler?.twoLetterCode
            )
            return .success(output)
        } catch {
            await MainActor.run {
                self.progress = nil
            }
            return .failure(error)
        }
    }

    private func translateSentences(
        _ originalSentences: [Sentence],
        sourceCode: LanguageTwoLetterCode,
        targetHandler: any TargetLanguageHandler.Type,
        document: PleasantTranslateDocument,
        apiKey: String,
        supportedSourceLanguages: Set<String>?,
        progress: Progress,
        translationContext: String?,
        resolveContextIfNeeded: Bool
    ) async throws -> (sentences: [Sentence], translatedCharacters: Int, usage: TranslationUsageSummary?, resolvedContext: String?) {
        let translatorId = document.translationService.identifier
        let modelId = document.translationService.modelIdentifierForSupportCache
        let targetCode = targetHandler.twoLetterCode

        var resolvedSourceLanguage: String?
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
                        targetName: targetHandler.displayName,
                        serviceName: document.translationService.displayName,
                        reason: cachedEntry.reason
                    )
                }
            } else {
                needsLLMPairVerification = true
            }
        }

        let targetGlossary = await MainActor.run {
            self.glossariesByTarget[targetCode] ?? [:]
        }

        let translator = try makeTranslator(
            for: document,
            targetCode: targetCode,
            glossary: targetGlossary,
            progress: progress,
            resolvedSourceLanguage: resolvedSourceLanguage
        )

        if needsLLMPairVerification {
            do {
                try await translator.verifyLanguagePairSupport(
                    sourceLanguageDisplayName: document.sourceLanguage.displayName,
                    targetLanguageDisplayName: targetHandler.displayName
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

        let effectiveContext: String?
        if resolveContextIfNeeded {
            effectiveContext = await resolveEffectiveContext(using: translator, sentences: originalSentences)
        } else {
            effectiveContext = translationContext
        }
        translator.translationContext = effectiveContext

        let (translatedSentences, translatedCharacters) = try await translator.translate(sentences: originalSentences)

        await MainActor.run {
            self.glossariesByTarget[targetCode] = translator.glossary
        }

        return (translatedSentences, translatedCharacters, translator.lastTranslationUsage, effectiveContext)
    }

    private func combineUsage(_ lhs: TranslationUsageSummary?, _ rhs: TranslationUsageSummary?) -> TranslationUsageSummary? {
        switch (lhs, rhs) {
        case (nil, nil):
            return nil
        case (let single?, nil), (nil, let single?):
            return single
        case (let first?, let second?):
            let combinedCost: Double?
            switch (first.estimatedCostUSD, second.estimatedCostUSD) {
            case (let c1?, let c2?): combinedCost = c1 + c2
            case (let c1?, nil): combinedCost = c1
            case (nil, let c2?): combinedCost = c2
            case (nil, nil): combinedCost = nil
            }
            return TranslationUsageSummary(
                promptTokens: first.promptTokens + second.promptTokens,
                completionTokens: first.completionTokens + second.completionTokens,
                estimatedCostUSD: combinedCost,
                modelName: first.modelName ?? second.modelName
            )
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
        targetCode: LanguageTwoLetterCode? = nil,
        glossary: [String: String]? = nil,
        progress: Progress,
        resolvedSourceLanguage: String? = nil
    ) throws -> any Translator {
        let apiKey = try resolveApiKey(for: document)
        let resolvedTargetCode = targetCode ?? document.targetLanguage.twoLetterCode
        let resolvedGlossary = glossary ?? (glossariesByTarget[resolvedTargetCode] ?? [:])

        return try document.translationService.init(
            apiKey: apiKey,
            sourceLanguage: resolvedSourceLanguage ?? document.sourceLanguage.twoLetterCode,
            targetLanguage: resolvedTargetCode,
            glossary: resolvedGlossary,
            progress: progress
        )
    }

    var estimatedUsageSummary: TranslationUsageSummary? {
        guard let document,
              case .success(let input) = inputProvider?.cachedResult?.processingResult,
              let sentences = input as? [Sentence] else {
            return nil
        }
        let primaryCode = document.targetLanguage.twoLetterCode
        let primaryEstimate = document.translationService.estimateUsage(
            for: sentences,
            glossary: glossariesByTarget[primaryCode] ?? [:],
            sourceLanguage: document.sourceLanguage.twoLetterCode,
            targetLanguage: primaryCode
        )
        if case .target(let secondHandler) = document.secondaryTargetLanguage {
            let secondaryCode = secondHandler.twoLetterCode
            let secondaryEstimate = document.translationService.estimateUsage(
                for: sentences,
                glossary: glossariesByTarget[secondaryCode] ?? [:],
                sourceLanguage: document.sourceLanguage.twoLetterCode,
                targetLanguage: secondaryCode
            )
            return combineUsage(primaryEstimate, secondaryEstimate)
        }
        return primaryEstimate
    }

    // MARK: - Publishers
    @Published var changedSubtitles: [ChangedSubtitle] = []
    @Published var translationServiceName: String
    @Published var progress: Progress?
    @Published var toTranslateCharacterCount: Int = 0
    @Published var translatedCharacterCount: Int = 0
    @Published var processingTime: String? = nil
    @Published var usageSummary: TranslationUsageSummary? = nil
    @Published var glossariesByTarget: [LanguageTwoLetterCode: [String: String]] = [:]
    @Published var selectedDisplayLanguage: LanguageTwoLetterCode? = nil
    @Published var contextMode: TranslationContextMode = .off
    @Published var customContext: String = ""
    @Published var detectedContext: String = ""
    @Published var isDetectingContext: Bool = false
    @Published var contextDetectionError: String? = nil

    var glossary: [String: String] {
        get {
            let targetCode = document?.targetLanguage.twoLetterCode ?? glossaryTarget
            guard !targetCode.isEmpty else { return [:] }
            return glossariesByTarget[targetCode] ?? [:]
        }
        set {
            let targetCode = document?.targetLanguage.twoLetterCode ?? glossaryTarget
            guard !targetCode.isEmpty else { return }
            if newValue.isEmpty {
                glossariesByTarget.removeValue(forKey: targetCode)
            } else {
                glossariesByTarget[targetCode] = newValue
            }
        }
    }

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
        case glossariesByTarget
        case contextMode
        case customContext
        case detectedContext
    }
}

private struct TranslationResultsContentView: View {
    @ObservedObject var processor: TranslationProcessor
    let output: TranslationOutput

    private var activeLanguageCode: LanguageTwoLetterCode {
        if let selected = processor.selectedDisplayLanguage,
           selected == output.primaryLanguageCode || selected == output.secondaryLanguageCode {
            return selected
        }
        return output.primaryLanguageCode
    }

    private var displayedTranslations: [Sentence] {
        if let secondary = output.secondary,
           let secondaryCode = output.secondaryLanguageCode,
           activeLanguageCode == secondaryCode {
            return secondary
        }
        return output.primary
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
                    ForEach(Array(zip(displayedTranslations, output.original)), id: \.0.id) { translation in
                        VStack {
                            TranslationView(original: translation.1, translation: translation.0)
                            Divider()
                        }
                    }
                }
            }
        }
    }
}
