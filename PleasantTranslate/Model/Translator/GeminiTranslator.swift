//
//  GeminiTranslator.swift
//
//  Copyright © 2026 Pleasant Software, Freiburg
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
import os

enum GeminiThinkingMode: String, CaseIterable, Identifiable {
    case auto
    case off
    case low
    case medium
    case high

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return NSLocalizedString("Auto", comment: "")
        case .off: return NSLocalizedString("Off", comment: "")
        case .low: return NSLocalizedString("Low", comment: "")
        case .medium: return NSLocalizedString("Medium", comment: "")
        case .high: return NSLocalizedString("High", comment: "")
        }
    }

    func thinkingBudget(for model: String) -> Int? {
        guard model.lowercased().hasPrefix("gemini-2.5") else { return nil }
        switch self {
        case .auto:
            return nil
        case .off:
            // gemini-2.5-pro does not support disabling thinking completely (minimum budget is 128).
            return model.lowercased().hasPrefix("gemini-2.5-pro") ? 128 : 0
        case .low:
            return 1024
        case .medium:
            return 8192
        case .high:
            return 24576
        }
    }

    func thinkingLevel(for model: String) -> String? {
        let lower = model.lowercased()
        if lower.hasPrefix("gemini-4") {
            switch self {
            case .auto: return nil
            case .off, .low: return "LOW"
            case .medium: return "MEDIUM"
            case .high: return "HIGH"
            }
        }
        guard lower.hasPrefix("gemini-3") else { return nil }
        switch self {
        case .auto: return nil
        case .off: return "MINIMAL"
        case .low: return "LOW"
        case .medium: return "MEDIUM"
        case .high: return "HIGH"
        }
    }
}

enum GeminiBatchSizeOption: Int, CaseIterable, Identifiable {
    case fiveHundred = 500
    case oneThousand = 1000
    case twoThousand = 2000
    case all = 100_000

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .fiveHundred: return "500"
        case .oneThousand: return "1,000"
        case .twoThousand: return "2,000"
        case .all: return NSLocalizedString("All (Single Request)", comment: "")
        }
    }
}

class GeminiTranslator: Translator {
    static var displayName: String { NSLocalizedString("Gemini", comment: "") }
    static var identifier: TranslatorIdentifier { "gemini" }
    static var supportsInlineFormattingTags: Bool { true }

    static let modelDefaultsKey = "geminiTranslatorModel"
    static let cachedModelsDefaultsKey = "geminiCachedModels"
    static let thinkingModeDefaultsKey = "geminiTranslatorThinkingMode"
    static let batchSizeDefaultsKey = "geminiTranslatorBatchSize"

    static let defaultModel = "gemini-3.5-flash-lite"
    static let defaultModels = [
        "gemini-3.5-flash-lite",
        "gemini-3-flash",
        "gemini-2.5-pro",
        "gemini-2.5-flash-lite"
    ]

    static var availableModels: [String] {
        get {
            if let cached = UserDefaults.standard.stringArray(forKey: cachedModelsDefaultsKey), !cached.isEmpty {
                return cached
            }
            return defaultModels
        }
        set {
            UserDefaults.standard.set(newValue, forKey: cachedModelsDefaultsKey)
        }
    }

    static var selectedModel: String {
        get {
            UserDefaults.standard.string(forKey: modelDefaultsKey) ?? defaultModel
        }
        set {
            UserDefaults.standard.set(newValue, forKey: modelDefaultsKey)
        }
    }

    static var selectedThinkingMode: GeminiThinkingMode {
        get {
            if let raw = UserDefaults.standard.string(forKey: thinkingModeDefaultsKey),
               let mode = GeminiThinkingMode(rawValue: raw) {
                return mode
            }
            return .auto
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: thinkingModeDefaultsKey)
        }
    }

    static var selectedBatchSize: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: batchSizeDefaultsKey)
            return stored > 0 ? stored : GeminiBatchSizeOption.oneThousand.rawValue
        }
        set {
            UserDefaults.standard.set(newValue, forKey: batchSizeDefaultsKey)
        }
    }

    static var settingsView: AnyView? {
        AnyView(GeminiTranslatorSettingsView())
    }

    // Approximate USD per 1M tokens (input, output including thinking tokens) for known models.
    private static let modelPricingPerMillionTokens: [(prefix: String, input: Double, output: Double)] = [
        ("gemini-3.5-flash-lite", 0.30, 2.50),
        ("gemini-3.1-pro", 2.00, 12.00),
        ("gemini-3-pro", 2.00, 12.00),
        ("gemini-3-flash", 0.50, 3.00),
        ("gemini-2.5-pro", 1.25, 10.00),
        ("gemini-2.5-flash-lite", 0.10, 0.40),
        ("gemini-2.5-flash", 0.30, 2.50),
        ("gemini-2.0-flash-lite", 0.075, 0.30),
        ("gemini-2.0-flash", 0.10, 0.40)
    ]

    static let defaultUrlSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 1200
        return URLSession(configuration: configuration)
    }()

    // MARK: - Initialization
    required convenience init(apiKey: String,
                              sourceLanguage: String,
                              targetLanguage: String,
                              glossary: [String: String],
                              progress: Progress) throws {
        try self.init(apiKey: apiKey,
                      sourceLanguage: sourceLanguage,
                      targetLanguage: targetLanguage,
                      glossary: glossary,
                      progress: progress,
                      model: Self.selectedModel,
                      thinkingMode: Self.selectedThinkingMode,
                      maxTranslationsPerRequest: Self.selectedBatchSize,
                      urlSession: Self.defaultUrlSession)
    }

    init(apiKey: String,
         sourceLanguage: String,
         targetLanguage: String,
         glossary: [String: String],
         progress: Progress,
         model: String = GeminiTranslator.selectedModel,
         thinkingMode: GeminiThinkingMode = GeminiTranslator.selectedThinkingMode,
         maxTranslationsPerRequest: Int = GeminiTranslator.selectedBatchSize,
         urlSession: URLSession = GeminiTranslator.defaultUrlSession) throws {
        self.apiKey = apiKey
        self.sourceLanguage = Self.displayLanguageName(for: sourceLanguage)
        self.targetLanguage = Self.displayLanguageName(for: targetLanguage)
        self.glossary = glossary
        self.progress = progress
        self.model = model
        self.thinkingMode = thinkingMode
        self.maxTranslationsPerRequest = maxTranslationsPerRequest
        self.urlSession = urlSession

        guard let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let apiUrl = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw TranslatorError.cannotComposeUrl
        }
        self.apiUrl = apiUrl
    }

    // MARK: - Model Discovery & Cost Estimation
    static func fetchAvailableModels(apiKey: String, urlSession: URLSession = .shared) async throws -> [String] {
        guard let url = URL(string: modelsURLString) else {
            throw TranslatorError.cannotComposeUrl
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let (data, response) = try await urlSession.data(for: urlRequest)
        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch response.statusCode {
        case (200 ..< 300):
            let modelsResponse = try JSONDecoder().decode(GeminiModelsResponse.self, from: data)
            let filtered = Set(
                modelsResponse.models
                    .filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
                    .map { model in
                        model.name.hasPrefix("models/") ? String(model.name.dropFirst("models/".count)) : model.name
                    }
                    .filter(isSupportedTextModel)
            ).sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending })
            return filtered.isEmpty ? defaultModels : filtered
        default:
            let apiMessage = (try? JSONDecoder().decode(GeminiErrorResponse.self, from: data))?.error.message
            throw TranslatorError.invalidHTTPStatus(response.statusCode, message: apiMessage)
        }
    }

    private static func isSupportedTextModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        guard lower.hasPrefix("gemini-") else {
            return false
        }
        let excludedSubstrings = [
            "embedding", "imagen", "veo", "tts", "aqa",
            "audio", "robotics", "computer-use", "deep-research"
        ]
        return !excludedSubstrings.contains(where: { lower.contains($0) })
    }

    static func calculateCostUSD(model: String, promptTokens: Int, completionTokens: Int) -> Double? {
        let lower = model.lowercased()
        guard let pricing = modelPricingPerMillionTokens.first(where: { lower.hasPrefix($0.prefix) }) else {
            return nil
        }
        let inputCost = (Double(promptTokens) / 1_000_000.0) * pricing.input
        let outputCost = (Double(completionTokens) / 1_000_000.0) * pricing.output
        return inputCost + outputCost
    }

    static func estimateUsage(for sentences: [Sentence],
                              glossary: [String: String],
                              sourceLanguage: String,
                              targetLanguage: String) -> TranslationUsageSummary? {
        let uncachedSentences = sentences.filter { glossary[$0.text] == nil }
        guard !uncachedSentences.isEmpty else { return nil }

        let totalCharacters = uncachedSentences.reduce(0) { $0 + $1.text.count }
        let charsPerToken: Double = ["ja", "zh", "ko"].contains(sourceLanguage.lowercased()) ? 1.5 : 4.0
        let contentTokens = Int(ceil(Double(totalCharacters) / charsPerToken))

        let batchSize = Double(max(1, selectedBatchSize))
        let batchCount = max(1, Int(ceil(Double(uncachedSentences.count) / batchSize)))
        let promptOverheadPerBatch = 350
        let jsonItemOverheadPerSentence = 8

        let estimatedPromptTokens = contentTokens
            + (batchCount * promptOverheadPerBatch)
            + (uncachedSentences.count * jsonItemOverheadPerSentence)
        let outputScale: Double = ["ja", "zh", "ko"].contains(targetLanguage.lowercased()) ? 1.3 : 1.1
        let estimatedCompletionTokens = Int(ceil(Double(contentTokens) * outputScale))
            + (uncachedSentences.count * jsonItemOverheadPerSentence)

        let model = selectedModel
        let cost = calculateCostUSD(model: model,
                                    promptTokens: estimatedPromptTokens,
                                    completionTokens: estimatedCompletionTokens)
        return TranslationUsageSummary(promptTokens: estimatedPromptTokens,
                                       completionTokens: estimatedCompletionTokens,
                                       estimatedCostUSD: cost,
                                       modelName: model)
    }

    var lastTranslationUsage: TranslationUsageSummary? {
        guard totalPromptTokens > 0 || totalCompletionTokens > 0 else { return nil }
        return TranslationUsageSummary(
            promptTokens: totalPromptTokens,
            completionTokens: totalCompletionTokens,
            estimatedCostUSD: Self.calculateCostUSD(model: model,
                                                    promptTokens: totalPromptTokens,
                                                    completionTokens: totalCompletionTokens),
            modelName: model
        )
    }

    // MARK: - Service
    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        let inputPayload = TranslationInputPayload(
            previous_context: recentContext.isEmpty ? nil : recentContext,
            items: batch.map { TranslationItem(index: $0.index, text: $0.sentence.text) }
        )
        let inputJsonData = try jsonEncoder.encode(inputPayload)
        guard let inputJsonString = String(data: inputJsonData, encoding: .utf8) else {
            throw TranslatorError.translationIssue("Failed to encode Gemini input batch")
        }

        var systemPrompt = """
            You are an experienced audiovisual translator specializing in film and TV subtitles.
            Translate the dialog items in the user's JSON from \(sourceLanguage) to \(targetLanguage).

            Context & Continuity:
            - Read the entire batch first to understand the scene, speaker relationships, tone, and subtext before translating individual lines.
            - Track speaker dynamics across consecutive items (e.g. formal vs. informal address, family members, friends, strangers) and keep them consistent.
            - Maintain consistent translations for recurring names, catchphrases, and callbacks throughout the batch.
            - If `previous_context` is present, use it only as read-only context to maintain continuity across batch boundaries—do not re-translate or include `previous_context` items in `translations`.

            Idioms, Humor & Style:
            - Prioritize natural, idiomatic spoken dialog over literal word-for-word translation.
            - Adapt wordplay, puns, sarcasm, and cultural references so their humor or emotional impact lands naturally in \(targetLanguage).
            - Preserve the register, slang, and emotional intensity of the original lines.

            Subtitle Constraints & Format:
            - Keep translations concise so they fit natural subtitle reading speed and line lengths.
            - Never add translator notes, explanations, or bracketed commentary.
            - Preserve quotation marks and sentence-ending punctuation appropriately for \(targetLanguage).
            - Return one item in `translations` for every item in `items`, preserving each item's exact `index` integer.
            """

        if batch.contains(where: { FormattingTagHelper.containsFormattingTags($0.sentence.text) }) {
            systemPrompt += "\n- Preserve any inline HTML formatting tags (<i>, </i>, <b>, </b>, <u>, </u>) around the corresponding translated words or phrases; do not add, remove, or translate the tags themselves."
        }

        if let trimmedContext = translationContext?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedContext.isEmpty {
            systemPrompt += "\n\nFilm / Scene Context:\n\(trimmedContext)"
        }

        let requestBody = GeminiGenerateContentRequest(
            systemInstruction: Content(role: nil, parts: [Part(text: systemPrompt)]),
            contents: [Content(role: "user", parts: [Part(text: inputJsonString)])],
            safetySettings: Self.permissiveSafetySettings,
            generationConfig: GenerationConfig(
                responseMimeType: "application/json",
                responseSchema: .translationBatch(.translationBatchSchema),
                thinkingConfig: currentThinkingConfig()
            )
        )

        let translatedContent = try await performGenerateContentRequest(requestBody)
        let payloadData = Data(translatedContent.utf8)
        let payload: TranslationPayload
        do {
            payload = try jsonDecoder.decode(TranslationPayload.self, from: payloadData)
        } catch {
            throw TranslatorError.translationIssue("Invalid JSON translation payload: \(error.localizedDescription)")
        }

        guard payload.translations.count == batch.count else {
            throw TranslatorError.translationIssue("Translation count mismatch: expected \(batch.count), got \(payload.translations.count)")
        }

        var translatedByIndex: [Int: String] = [:]
        translatedByIndex.reserveCapacity(payload.translations.count)
        for item in payload.translations {
            if translatedByIndex.updateValue(item.text, forKey: item.index) != nil {
                throw TranslatorError.translationIssue("Duplicate translation index: \(item.index)")
            }
        }

        var result = TranslationBatch()
        result.reserveCapacity(batch.count)
        for request in batch {
            guard let text = translatedByIndex[request.index] else {
                throw TranslatorError.translationIssue("Missing translation for index \(request.index)")
            }
            let translatedSentence = request.sentence.translate(with: text)
            result.append(.init(index: request.index,
                                sentence: translatedSentence,
                                originalCharacterCount: request.originalCharacterCount))
        }

        recentContext = zip(batch, result)
            .suffix(maxContextItems)
            .map { ContextItem(source: $0.0.sentence.text, translation: $0.1.sentence.text) }

        return result
    }

    func verifyLanguagePairSupport(sourceLanguageDisplayName: String, targetLanguageDisplayName: String) async throws {
        let prompt = """
        Can you accurately translate subtitle text from \(sourceLanguageDisplayName) to \(targetLanguageDisplayName)? \
        Respond with a JSON object: {"supported": true} if supported, or {"supported": false, "reason": "<brief explanation>"} if not supported.
        """
        let requestBody = GeminiGenerateContentRequest(
            systemInstruction: nil,
            contents: [Content(role: "user", parts: [Part(text: prompt)])],
            safetySettings: Self.permissiveSafetySettings,
            generationConfig: GenerationConfig(
                responseMimeType: "application/json",
                responseSchema: .object(.languagePairSupportSchema),
                thinkingConfig: currentThinkingConfig()
            )
        )

        let responseText = try await performGenerateContentRequest(requestBody)
        let support = try jsonDecoder.decode(LanguagePairSupportResponse.self, from: Data(responseText.utf8))
        if !support.supported {
            throw TranslatorError.unsupportedLanguagePair(
                sourceName: sourceLanguageDisplayName,
                targetName: targetLanguageDisplayName,
                serviceName: Self.displayName,
                reason: support.reason
            )
        }
    }

    func detectTranslationContext(filename: String?, sampleLines: [String]) async throws -> String {
        let prompt = TranslationContextHelper.detectionPrompt(filename: filename, sampleLines: sampleLines)
        let requestBody = GeminiGenerateContentRequest(
            systemInstruction: nil,
            contents: [Content(role: "user", parts: [Part(text: prompt)])],
            safetySettings: Self.permissiveSafetySettings,
            generationConfig: GenerationConfig(
                responseMimeType: "text/plain",
                responseSchema: nil,
                thinkingConfig: currentThinkingConfig()
            )
        )

        let responseText = try await performGenerateContentRequest(requestBody)
        return responseText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func currentThinkingConfig() -> ThinkingConfig? {
        if let level = thinkingMode.thinkingLevel(for: model) {
            return ThinkingConfig(thinkingBudget: nil, thinkingLevel: level)
        } else if let budget = thinkingMode.thinkingBudget(for: model) {
            return ThinkingConfig(thinkingBudget: budget, thinkingLevel: nil)
        }
        return nil
    }

    private func performGenerateContentRequest(_ requestBody: GeminiGenerateContentRequest) async throws -> String {
        var urlRequest = URLRequest(url: apiUrl)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 600
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try jsonEncoder.encode(requestBody)

        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch response.statusCode {
        case (200 ..< 300):
            let geminiResponse = try jsonDecoder.decode(GeminiGenerateContentResponse.self, from: data)
            if let usage = geminiResponse.usageMetadata {
                totalPromptTokens += usage.promptTokenCount ?? 0
                totalCompletionTokens += (usage.candidatesTokenCount ?? 0) + (usage.thoughtsTokenCount ?? 0)
            }

            if let blockReason = geminiResponse.promptFeedback?.blockReason,
               geminiResponse.candidates?.isEmpty ?? true {
                throw TranslatorError.translationIssue("Blocked by Gemini safety filter: \(blockReason)")
            }

            guard let candidate = geminiResponse.candidates?.first else {
                throw TranslatorError.noTranslation
            }

            guard let contentText = candidate.content?.parts?.compactMap(\.text).joined(),
                  !contentText.isEmpty else {
                if let finishReason = candidate.finishReason, finishReason != "STOP" {
                    throw TranslatorError.translationIssue(finishReason)
                }
                throw TranslatorError.noTranslation
            }

            if let finishReason = candidate.finishReason, finishReason != "STOP" {
                throw TranslatorError.translationIssue(finishReason)
            }

            return contentText
        default:
            let errorBody = String(data: data, encoding: .utf8) ?? "<non-utf8 body>"
            logger.error("Gemini HTTP \(response.statusCode): \(errorBody)")
            let apiMessage = (try? jsonDecoder.decode(GeminiErrorResponse.self, from: data))?.error.message
            throw TranslatorError.invalidHTTPStatus(response.statusCode, message: apiMessage)
        }
    }

    // MARK: - iVars
    private let apiUrl: URL
    private let apiKey: String
    private let sourceLanguage: String
    private let targetLanguage: String
    private let model: String
    private let thinkingMode: GeminiThinkingMode
    private let urlSession: URLSession
    private var recentContext: [ContextItem] = []
    private var totalPromptTokens = 0
    private var totalCompletionTokens = 0
    let progress: Progress
    var glossary: [String: String]
    var translationContext: String?

    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    // MARK: - Constants
    private static let permissiveSafetySettings: [SafetySetting] = [
        SafetySetting(category: "HARM_CATEGORY_HARASSMENT", threshold: "BLOCK_NONE"),
        SafetySetting(category: "HARM_CATEGORY_HATE_SPEECH", threshold: "BLOCK_NONE"),
        SafetySetting(category: "HARM_CATEGORY_SEXUALLY_EXPLICIT", threshold: "BLOCK_NONE"),
        SafetySetting(category: "HARM_CATEGORY_DANGEROUS_CONTENT", threshold: "BLOCK_NONE")
    ]
    private let maxContextItems = 8
    let maxTranslationsPerRequest: Int
    let executeParallelRequests = false
    static let needsApiKey = true
    static let supportsTranslationContext = true
    static let supportsAutoContextDetection = true
    static var supportsFallbackSourceLanguages: Bool { true }
    static var modelIdentifierForSupportCache: String { selectedModel }

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))

    // MARK: - Helpers
    private static func displayLanguageName(for code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    // MARK: - Codable Models
    private struct GeminiGenerateContentRequest: Encodable {
        let systemInstruction: Content?
        let contents: [Content]
        let safetySettings: [SafetySetting]
        let generationConfig: GenerationConfig
    }

    private struct Content: Codable {
        let role: String?
        let parts: [Part]?
    }

    private struct Part: Codable {
        let text: String?
    }

    private struct SafetySetting: Encodable {
        let category: String
        let threshold: String
    }

    private struct GenerationConfig: Encodable {
        let responseMimeType: String
        let responseSchema: GeminiResponseSchema?
        let thinkingConfig: ThinkingConfig?
    }

    private enum GeminiResponseSchema: Encodable {
        case translationBatch(ResponseSchema)
        case object(ItemSchema)

        func encode(to encoder: Encoder) throws {
            switch self {
            case let .translationBatch(schema):
                try schema.encode(to: encoder)
            case let .object(schema):
                try schema.encode(to: encoder)
            }
        }
    }

    private struct ThinkingConfig: Encodable {
        let thinkingBudget: Int?
        let thinkingLevel: String?
    }

    private struct ResponseSchema: Encodable {
        let type: String
        let properties: [String: ArraySchema]
        let required: [String]

        static let translationBatchSchema = ResponseSchema(
            type: "OBJECT",
            properties: [
                "translations": ArraySchema(
                    type: "ARRAY",
                    items: ItemSchema(
                        type: "OBJECT",
                        properties: [
                            "index": PrimitiveSchema(type: "INTEGER"),
                            "text": PrimitiveSchema(type: "STRING")
                        ],
                        required: ["index", "text"]
                    )
                )
            ],
            required: ["translations"]
        )
    }

    private struct ArraySchema: Encodable {
        let type: String
        let items: ItemSchema
    }

    private struct ItemSchema: Encodable {
        let type: String
        let properties: [String: PrimitiveSchema]
        let required: [String]

        static let languagePairSupportSchema = ItemSchema(
            type: "OBJECT",
            properties: [
                "supported": PrimitiveSchema(type: "BOOLEAN"),
                "reason": PrimitiveSchema(type: "STRING")
            ],
            required: ["supported"]
        )
    }

    private struct LanguagePairSupportResponse: Decodable {
        let supported: Bool
        let reason: String?
    }

    private struct PrimitiveSchema: Encodable {
        let type: String
    }

    private struct TranslationInputPayload: Encodable {
        let previous_context: [ContextItem]?
        let items: [TranslationItem]
    }

    private struct ContextItem: Encodable {
        let source: String
        let translation: String
    }

    private struct TranslationPayload: Decodable {
        let translations: [TranslationItem]
    }

    private struct TranslationItem: Codable {
        let index: Int
        let text: String
    }

    private struct GeminiGenerateContentResponse: Decodable {
        let candidates: [Candidate]?
        let promptFeedback: PromptFeedback?
        let usageMetadata: UsageMetadata?
    }

    private struct Candidate: Decodable {
        let content: Content?
        let finishReason: String?
    }

    private struct PromptFeedback: Decodable {
        let blockReason: String?
    }

    private struct UsageMetadata: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?
    }

    private struct GeminiErrorResponse: Decodable {
        let error: GeminiErrorDetail
    }

    private struct GeminiErrorDetail: Decodable {
        let message: String
    }

    private struct GeminiModelsResponse: Decodable {
        let models: [GeminiModelInfo]
    }

    private struct GeminiModelInfo: Decodable {
        let name: String
        let supportedGenerationMethods: [String]?
    }

    private static let modelsURLString = "https://generativelanguage.googleapis.com/v1beta/models"
}

struct GeminiTranslatorSettingsView: View {
    @AppStorage(GeminiTranslator.modelDefaultsKey) private var selectedModel: String = GeminiTranslator.defaultModel
    @AppStorage(GeminiTranslator.thinkingModeDefaultsKey) private var selectedThinkingMode: String = GeminiThinkingMode.auto.rawValue
    @AppStorage(GeminiTranslator.batchSizeDefaultsKey) private var selectedBatchSize: Int = GeminiBatchSizeOption.oneThousand.rawValue
    @State private var models: [String] = GeminiTranslator.availableModels
    @State private var isLoadingModels = false
    @State private var fetchError: String?

    private var pickerModels: [String] {
        models.contains(selectedModel) ? models : [selectedModel] + models
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Picker("Model:", selection: $selectedModel) {
                    ForEach(pickerModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .pickerStyle(.menu)

                if isLoadingModels {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        refreshModels()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Refresh available Gemini models")
                }
            }

            Picker("Thinking:", selection: $selectedThinkingMode) {
                ForEach(GeminiThinkingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode.rawValue)
                }
            }
            .pickerStyle(.menu)

            Picker("Batch Size:", selection: $selectedBatchSize) {
                ForEach(GeminiBatchSizeOption.allCases) { option in
                    Text(option.displayName).tag(option.rawValue)
                }
            }
            .pickerStyle(.menu)

            if let fetchError {
                Text(fetchError)
                    .font(.caption2)
                    .foregroundColor(.red)
            }
        }
    }

    private func refreshModels() {
        guard let apiKey = ApiKeyStorage.shared.selectedApiKey(for: GeminiTranslator.identifier)?.apiKey,
              !apiKey.isEmpty else {
            fetchError = NSLocalizedString("Select a Gemini API key first.", comment: "")
            return
        }

        fetchError = nil
        isLoadingModels = true
        Task {
            do {
                let fetched = try await GeminiTranslator.fetchAvailableModels(apiKey: apiKey)
                await MainActor.run {
                    GeminiTranslator.availableModels = fetched
                    models = fetched
                    if !fetched.contains(selectedModel), let first = fetched.first {
                        selectedModel = first
                    }
                    isLoadingModels = false
                }
            } catch {
                await MainActor.run {
                    fetchError = error.localizedDescription
                    isLoadingModels = false
                }
            }
        }
    }
}
