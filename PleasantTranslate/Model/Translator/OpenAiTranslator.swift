//
//  OpenAiTranslator.swift
//
//
//  Created by Eberhard Rensch on 04.05.21.
//
//  Copyright © 2024 Pleasant Software, Freiburg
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

class OpenAiTranslator: Translator {
    static var displayName: String { NSLocalizedString("OpenAI", comment: "") }
    static var identifier: TranslatorIdentifier { "openai" }

    static let modelDefaultsKey = "openAiTranslatorModel"
    static let cachedModelsDefaultsKey = "openAiCachedModels"
    static let defaultModel = "gpt-4o-mini"
    static let defaultModels = [
        "gpt-4o-mini",
        "gpt-4o",
        "gpt-4.1-mini",
        "gpt-4.1",
        "o4-mini"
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

    static let supportsTranslationContext = true
    static let supportsAutoContextDetection = true
    static var supportsFallbackSourceLanguages: Bool { true }
    static var supportsInlineFormattingTags: Bool { true }
    static var modelIdentifierForSupportCache: String { selectedModel }

    static var settingsView: AnyView? {
        AnyView(OpenAiTranslatorSettingsView())
    }

    // Approximate USD per 1M tokens (input, output) for known models.
    private static let modelPricingPerMillionTokens: [(prefix: String, input: Double, output: Double)] = [
        ("gpt-5-mini", 0.25, 2.00),
        ("gpt-5-nano", 0.05, 0.40),
        ("gpt-5", 1.25, 10.00),
        ("gpt-4.1-mini", 0.40, 1.60),
        ("gpt-4.1-nano", 0.10, 0.40),
        ("gpt-4.1", 2.00, 8.00),
        ("gpt-4o-mini", 0.15, 0.60),
        ("gpt-4o", 2.50, 10.00),
        ("o4-mini", 1.10, 4.40),
        ("o3-mini", 1.10, 4.40),
        ("o3", 2.00, 8.00),
        ("o1-mini", 1.10, 4.40),
        ("o1", 15.00, 60.00)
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
                      maxTranslationsPerRequest: 500,
                      urlSession: Self.defaultUrlSession)
    }

    init(apiKey: String,
         sourceLanguage: String,
         targetLanguage: String,
         glossary: [String: String],
         progress: Progress,
         model: String = OpenAiTranslator.selectedModel,
         maxTranslationsPerRequest: Int = 500,
         urlSession: URLSession = OpenAiTranslator.defaultUrlSession) throws {
        self.apiKey = apiKey
        self.sourceLanguage = Self.displayLanguageName(for: sourceLanguage)
        self.targetLanguage = Self.displayLanguageName(for: targetLanguage)
        self.glossary = glossary
        self.progress = progress
        self.model = model
        self.maxTranslationsPerRequest = maxTranslationsPerRequest
        self.urlSession = urlSession

        guard let apiUrl = URL(string: apiURLString) else {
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
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: urlRequest)
        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch response.statusCode {
        case (200 ..< 300):
            let modelsResponse = try JSONDecoder().decode(OpenAIModelsResponse.self, from: data)
            let filtered = Set(modelsResponse.data.map(\.id).filter(isSupportedChatModel))
                .sorted(by: { $0.localizedStandardCompare($1) == .orderedDescending })
            return filtered.isEmpty ? defaultModels : filtered
        default:
            let apiMessage = (try? JSONDecoder().decode(OpenAIErrorResponse.self, from: data))?.error.message
            throw TranslatorError.invalidHTTPStatus(response.statusCode, message: apiMessage)
        }
    }

    private static func isSupportedChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        let allowedPrefixes = ["gpt-", "o1", "o3", "o4", "o5", "chatgpt-"]
        guard allowedPrefixes.contains(where: { lower.hasPrefix($0) }) else {
            return false
        }
        let excludedSubstrings = [
            "audio", "realtime", "transcribe", "tts", "image",
            "instruct", "search", "embedding", "moderation",
            "whisper", "dall-e", "diarize"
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

        let batchCount = max(1, Int(ceil(Double(uncachedSentences.count) / 500.0)))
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
    func verifyLanguagePairSupport(sourceLanguageDisplayName: String, targetLanguageDisplayName: String) async throws {
        let prompt = """
        Can you accurately translate subtitle text from \(sourceLanguageDisplayName) to \(targetLanguageDisplayName)? \
        Respond with a JSON object: {"supported": true} if supported, or {"supported": false, "reason": "<brief explanation>"} if not supported.
        """
        let requestBody = OpenAIJsonSupportRequest(
            model: model,
            messages: [
                .init(role: "user", content: prompt)
            ],
            response_format: JsonObjectResponseFormat(type: "json_object")
        )
        let content = try await sendChatCompletion(requestBody)
        let support = try jsonDecoder.decode(LanguagePairSupportResponse.self, from: Data(content.utf8))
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
        let requestBody = OpenAIPlainRequest(
            model: model,
            messages: [
                .init(role: "user", content: prompt)
            ]
        )
        let content = try await sendChatCompletion(requestBody)
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        let inputPayload = TranslationInputPayload(
            previous_context: recentContext.isEmpty ? nil : recentContext,
            items: batch.map { TranslationItem(index: $0.index, text: $0.sentence.text) }
        )
        let inputJsonData = try jsonEncoder.encode(inputPayload)
        guard let inputJsonString = String(data: inputJsonData, encoding: .utf8) else {
            throw TranslatorError.translationIssue("Failed to encode OpenAI input batch")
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

        let requestBody = OpenAIRequest(
            model: model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: inputJsonString)
            ],
            response_format: .translationBatchSchema,
            stream: true,
            stream_options: StreamOptions(include_usage: true)
        )

        let translatedContent = try await sendStreamingChatCompletion(requestBody, expectedItemCount: batch.count)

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

    private func makeChatCompletionRequest<Request: Encodable>(_ requestBody: Request) throws -> URLRequest {
        var urlRequest = URLRequest(url: apiUrl)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 600
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try jsonEncoder.encode(requestBody)
        return urlRequest
    }

    private func decodeHTTPError(statusCode: Int, data: Data) -> TranslatorError {
        let errorBody = String(data: data, encoding: .utf8) ?? "<non-utf8 body>"
        logger.error("OpenAI HTTP \(statusCode): \(errorBody)")
        let apiMessage = (try? jsonDecoder.decode(OpenAIErrorResponse.self, from: data))?.error.message
        return TranslatorError.invalidHTTPStatus(statusCode, message: apiMessage)
    }

    private func sendChatCompletion<Request: Encodable>(_ requestBody: Request) async throws -> String {
        let urlRequest = try makeChatCompletionRequest(requestBody)
        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch response.statusCode {
        case (200 ..< 300):
            let openAiResponse = try jsonDecoder.decode(OpenAIResponse.self, from: data)
            if let usage = openAiResponse.usage {
                totalPromptTokens += usage.prompt_tokens
                totalCompletionTokens += usage.completion_tokens
            }
            guard let choice = openAiResponse.choices.first else {
                throw TranslatorError.noTranslation
            }
            guard let message = choice.message else {
                throw TranslatorError.translationIssue(choice.finish_reason)
            }
            guard let content = message.content else {
                throw TranslatorError.translationIssue(message.refusal ?? "Unknown Refusal Reason")
            }
            return content
        default:
            throw decodeHTTPError(statusCode: response.statusCode, data: data)
        }
    }

    private func sendStreamingChatCompletion(_ requestBody: OpenAIRequest, expectedItemCount: Int) async throws -> String {
        let urlRequest = try makeChatCompletionRequest(requestBody)
        let (bytes, response) = try await urlSession.bytes(for: urlRequest)

        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        guard (200 ..< 300).contains(response.statusCode) else {
            var errorData = Data()
            for try await byte in bytes {
                errorData.append(byte)
            }
            throw decodeHTTPError(statusCode: response.statusCode, data: errorData)
        }

        var accumulatedContent = ""
        var progressCounter = StreamedTranslationProgressCounter()
        var reportedItems = 0
        var lastFinishReason: String?

        for try await line in bytes.lines {
            if progress.isCancelled {
                throw TranslatorError.translationCancelled
            }
            guard line.hasPrefix("data:") else { continue }
            let payloadString = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payloadString.isEmpty { continue }
            if payloadString == "[DONE]" { break }

            let chunk = try jsonDecoder.decode(OpenAIStreamChunk.self, from: Data(payloadString.utf8))
            if let usage = chunk.usage {
                totalPromptTokens += usage.prompt_tokens
                totalCompletionTokens += usage.completion_tokens
            }

            if let choice = chunk.choices?.first {
                if let finishReason = choice.finish_reason {
                    lastFinishReason = finishReason
                }
                if let refusal = choice.delta?.refusal, !refusal.isEmpty {
                    throw TranslatorError.translationIssue(refusal)
                }
                if let deltaContent = choice.delta?.content, !deltaContent.isEmpty {
                    accumulatedContent.append(deltaContent)
                    let newlyCompleted = progressCounter.consume(deltaContent)
                    if newlyCompleted > 0, reportedItems < expectedItemCount {
                        let allowedDelta = min(newlyCompleted, expectedItemCount - reportedItems)
                        reportedItems += allowedDelta
                        progress.completedUnitCount += Int64(allowedDelta)
                    }
                }
            }
        }

        if progress.isCancelled {
            throw TranslatorError.translationCancelled
        }

        if accumulatedContent.isEmpty {
            if let lastFinishReason, lastFinishReason != "stop" {
                throw TranslatorError.translationIssue(lastFinishReason)
            }
            throw TranslatorError.noTranslation
        }

        return accumulatedContent
    }

    // MARK: - iVars
    private let apiUrl: URL
    private let apiKey: String
    private let sourceLanguage: String
    private let targetLanguage: String
    private let model: String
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
    private let apiURLString = "https://api.openai.com/v1/chat/completions"
    private static let modelsURLString = "https://api.openai.com/v1/models"
    private let maxContextItems = 8
    let maxTranslationsPerRequest: Int
    let executeParallelRequests = false
    static let needsApiKey = true

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))

    // MARK: - Helpers
    private static func displayLanguageName(for code: String) -> String {
        Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    private struct OpenAIRequest: Encodable {
        let model: String
        let messages: [RequestMessage]
        let response_format: ResponseFormat
        let stream: Bool
        let stream_options: StreamOptions?
    }

    private struct StreamOptions: Encodable {
        let include_usage: Bool
    }

    private struct OpenAIStreamChunk: Decodable {
        let choices: [StreamChoice]?
        let usage: Usage?
    }

    private struct StreamChoice: Decodable {
        let delta: StreamDelta?
        let finish_reason: String?
    }

    private struct StreamDelta: Decodable {
        let content: String?
        let refusal: String?
    }

    /// Counts completed JSON item objects inside the root `translations` array as deltas arrive.
    private struct StreamedTranslationProgressCounter {
        private var braceDepth = 0
        private var inString = false
        private var escaped = false

        mutating func consume(_ chunk: String) -> Int {
            var completedItems = 0
            for scalar in chunk.unicodeScalars {
                if inString {
                    if escaped {
                        escaped = false
                    } else if scalar == "\\" {
                        escaped = true
                    } else if scalar == "\"" {
                        inString = false
                    }
                    continue
                }

                switch scalar {
                case "\"":
                    inString = true
                case "{":
                    braceDepth += 1
                case "}":
                    if braceDepth == 2 {
                        completedItems += 1
                    }
                    if braceDepth > 0 {
                        braceDepth -= 1
                    }
                default:
                    break
                }
            }
            return completedItems
        }
    }

    private struct OpenAIPlainRequest: Encodable {
        let model: String
        let messages: [RequestMessage]
    }

    private struct OpenAIJsonSupportRequest: Encodable {
        let model: String
        let messages: [RequestMessage]
        let response_format: JsonObjectResponseFormat
    }

    private struct JsonObjectResponseFormat: Encodable {
        let type: String
    }

    private struct LanguagePairSupportResponse: Decodable {
        let supported: Bool
        let reason: String?
    }

    private struct RequestMessage: Encodable {
        let role: String
        let content: String
    }

    private struct ResponseFormat: Encodable {
        let type: String
        let json_schema: JSONSchemaWrapper

        static let translationBatchSchema = ResponseFormat(
            type: "json_schema",
            json_schema: JSONSchemaWrapper(
                name: "translation_batch",
                strict: true,
                schema: RootSchema(
                    type: "object",
                    properties: [
                        "translations": ArraySchema(
                            type: "array",
                            items: ItemSchema(
                                type: "object",
                                properties: [
                                    "index": PrimitiveSchema(type: "integer"),
                                    "text": PrimitiveSchema(type: "string")
                                ],
                                required: ["index", "text"],
                                additionalProperties: false
                            )
                        )
                    ],
                    required: ["translations"],
                    additionalProperties: false
                )
            )
        )
    }

    private struct JSONSchemaWrapper: Encodable {
        let name: String
        let strict: Bool
        let schema: RootSchema
    }

    private struct RootSchema: Encodable {
        let type: String
        let properties: [String: ArraySchema]
        let required: [String]
        let additionalProperties: Bool
    }

    private struct ArraySchema: Encodable {
        let type: String
        let items: ItemSchema
    }

    private struct ItemSchema: Encodable {
        let type: String
        let properties: [String: PrimitiveSchema]
        let required: [String]
        let additionalProperties: Bool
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

    private struct OpenAIResponse: Decodable {
        let choices: [Choice]
        let usage: Usage?
    }

    private struct Usage: Decodable {
        let prompt_tokens: Int
        let completion_tokens: Int
    }

    private struct Choice: Decodable {
        let index: Int
        let message: Message?
        let finish_reason: String
    }

    private struct Message: Decodable {
        let content: String?
        let refusal: String?
    }

    private struct OpenAIErrorResponse: Decodable {
        let error: OpenAIErrorDetail
    }

    private struct OpenAIErrorDetail: Decodable {
        let message: String
    }

    private struct OpenAIModelsResponse: Decodable {
        let data: [OpenAIModelInfo]
    }

    private struct OpenAIModelInfo: Decodable {
        let id: String
    }
}

struct OpenAiTranslatorSettingsView: View {
    @AppStorage(OpenAiTranslator.modelDefaultsKey) private var selectedModel: String = OpenAiTranslator.defaultModel
    @State private var models: [String] = OpenAiTranslator.availableModels
    @State private var isLoadingModels = false
    @State private var fetchError: String?

    private var pickerModels: [String] {
        models.contains(selectedModel) ? models : [selectedModel] + models
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
                    .help("Refresh available OpenAI models")
                }
            }

            if let fetchError {
                Text(fetchError)
                    .font(.caption2)
                    .foregroundColor(.red)
            }
        }
    }

    private func refreshModels() {
        guard let apiKey = ApiKeyStorage.shared.selectedApiKey(for: OpenAiTranslator.identifier)?.apiKey,
              !apiKey.isEmpty else {
            fetchError = NSLocalizedString("Select an OpenAI API key first.", comment: "")
            return
        }

        fetchError = nil
        isLoadingModels = true
        Task {
            do {
                let fetched = try await OpenAiTranslator.fetchAvailableModels(apiKey: apiKey)
                await MainActor.run {
                    OpenAiTranslator.availableModels = fetched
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
