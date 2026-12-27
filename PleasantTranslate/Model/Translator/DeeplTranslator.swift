//
//  DeeplTranslator.swift
//  
//
//  Created by Eberhard Rensch on 04.05.21.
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
import os

enum DeeplModelType: String, CaseIterable, Identifiable {
    case qualityOptimized = "quality_optimized"
    case latencyOptimized = "latency_optimized"
    case apiDefault = ""

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qualityOptimized: return NSLocalizedString("Quality Optimized (Next-Gen)", comment: "")
        case .latencyOptimized: return NSLocalizedString("Latency Optimized", comment: "")
        case .apiDefault: return NSLocalizedString("API Default", comment: "")
        }
    }

    var apiValue: String? {
        rawValue.isEmpty ? nil : rawValue
    }
}

enum DeeplFormality: String, CaseIterable, Identifiable {
    case apiDefault = ""
    case preferLess = "prefer_less"
    case preferMore = "prefer_more"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apiDefault: return NSLocalizedString("Default", comment: "")
        case .preferLess: return NSLocalizedString("Prefer Informal (Du)", comment: "")
        case .preferMore: return NSLocalizedString("Prefer Formal (Sie)", comment: "")
        }
    }

    var apiValue: String? {
        rawValue.isEmpty ? nil : rawValue
    }
}

class DeeplTranslator: Translator {
    static var displayName: String { NSLocalizedString("DeepL", comment: "") }
    static var identifier: TranslatorIdentifier { "deepl" }
    static var supportsInlineFormattingTags: Bool { true }

    static let modelTypeDefaultsKey = "deeplTranslatorModelType"
    static let formalityDefaultsKey = "deeplTranslatorFormality"
    static let styleIdDefaultsKey = "deeplTranslatorStyleId"

    static var selectedModelType: DeeplModelType {
        get {
            if let raw = UserDefaults.standard.string(forKey: modelTypeDefaultsKey),
               let value = DeeplModelType(rawValue: raw) {
                return value
            }
            return .qualityOptimized
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modelTypeDefaultsKey)
        }
    }

    static var selectedFormality: DeeplFormality {
        get {
            if let raw = UserDefaults.standard.string(forKey: formalityDefaultsKey),
               let value = DeeplFormality(rawValue: raw) {
                return value
            }
            return .apiDefault
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: formalityDefaultsKey)
        }
    }

    static var selectedStyleId: String {
        get {
            UserDefaults.standard.string(forKey: styleIdDefaultsKey) ?? ""
        }
        set {
            UserDefaults.standard.set(newValue, forKey: styleIdDefaultsKey)
        }
    }

    static var settingsView: AnyView? {
        AnyView(DeeplTranslatorSettingsView())
    }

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
                      modelType: Self.selectedModelType,
                      formality: Self.selectedFormality,
                      styleId: Self.selectedStyleId,
                      maxTranslationsPerRequest: 500,
                      urlSession: .shared)
    }

    init(apiKey: String,
         sourceLanguage: String,
         targetLanguage: String,
         glossary: [String: String],
         progress: Progress,
         modelType: DeeplModelType = DeeplTranslator.selectedModelType,
         formality: DeeplFormality = DeeplTranslator.selectedFormality,
         styleId: String = DeeplTranslator.selectedStyleId,
         maxTranslationsPerRequest: Int = 500,
         urlSession: URLSession = .shared) throws {
        self.apiKey = apiKey
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.glossary = glossary
        self.progress = progress
        self.modelType = modelType
        self.formality = formality
        let trimmedStyleId = styleId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.styleId = trimmedStyleId.isEmpty ? nil : trimmedStyleId
        self.maxTranslationsPerRequest = maxTranslationsPerRequest
        self.urlSession = urlSession

        let endpoint = Self.apiURLString(for: apiKey)
        guard let apiUrl = URL(string: endpoint) else {
            throw TranslatorError.cannotComposeUrl
        }
        self.apiUrl = apiUrl
    }

    private static func apiURLString(for apiKey: String) -> String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix(":fx") ? freeApiURLString : proApiURLString
    }

    // MARK: - Service
    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        var contextParts: [String] = []
        if let trimmedContext = translationContext?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedContext.isEmpty {
            contextParts.append(trimmedContext)
        }
        contextParts.append(contentsOf: recentContext)
        let contextString = contextParts.isEmpty ? nil : contextParts.joined(separator: "\n")

        let hasFormattingTags = batch.contains { FormattingTagHelper.containsFormattingTags($0.sentence.text) }
        let body = DeepLBody(
            text: batch.map { $0.sentence.text },
            source_lang: sourceLanguage.uppercased(),
            target_lang: targetLanguage.uppercased(),
            split_sentences: "0",
            model_type: modelType.apiValue,
            formality: formality.apiValue,
            style_id: styleId,
            context: contextString,
            tag_handling: hasFormattingTags ? "html" : nil
        )

        var urlRequest = URLRequest(url: apiUrl)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try jsonEncoder.encode(body)

        try await Task.sleep(for: .milliseconds(300))
        let (data, response) = try await urlSession.data(for: urlRequest)

        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch response.statusCode {
        case (200 ..< 300):
            let deeplResponse = try self.jsonDecoder.decode(DeeplResponse.self, from: data)
            var result = TranslationBatch()
            result.reserveCapacity(batch.count)
            for (translation, request) in zip(deeplResponse.translations, batch) {
                let translatedSentence = request.sentence.translate(with: translation.text)
                result.append(.init(index: request.index,
                                    sentence: translatedSentence,
                                    originalCharacterCount: request.originalCharacterCount))
            }
            recentContext = batch.suffix(maxContextItems).map(\.sentence.text)
            return result
        default:
            let errorBody = String(data: data, encoding: .utf8) ?? "<non-utf8 body>"
            logger.error("DeepL HTTP \(response.statusCode): \(errorBody)")
            let apiMessage = (try? jsonDecoder.decode(DeeplErrorResponse.self, from: data))?.message
            throw TranslatorError.invalidHTTPStatus(response.statusCode, message: apiMessage)
        }
    }

    // MARK: - iVars
    private let apiUrl: URL
    private let apiKey: String
    private let sourceLanguage: String
    private let targetLanguage: String
    private let modelType: DeeplModelType
    private let formality: DeeplFormality
    private let styleId: String?
    private let urlSession: URLSession
    private var recentContext: [String] = []
    let progress: Progress
    var glossary: [String: String]
    var translationContext: String?

    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    // MARK: - Constants
    private static let freeApiURLString = "https://api-free.deepl.com/v2/translate"
    private static let proApiURLString = "https://api.deepl.com/v2/translate"
    private let maxContextItems = 8
    let maxTranslationsPerRequest: Int
    let executeParallelRequests = false
    static let needsApiKey = true
    static let supportsTranslationContext = true
    static let supportsFallbackSourceLanguages = true

    static func fetchSupportedSourceLanguages(apiKey: String, urlSession: URLSession) async throws -> Set<String>? {
        if let cached = SourceLanguageSupportCache.shared.cachedLanguages(for: identifier, apiKey: apiKey) {
            return cached
        }

        let translateURLString = apiURLString(for: apiKey)
        guard let translateURL = URL(string: translateURLString) else {
            throw TranslatorError.cannotComposeUrl
        }
        let languagesBaseURL = translateURL.deletingLastPathComponent().appendingPathComponent("languages")
        var components = URLComponents(url: languagesBaseURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "type", value: "source")]
        guard let url = components?.url else {
            throw TranslatorError.cannotComposeUrl
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await urlSession.data(for: urlRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }

        switch httpResponse.statusCode {
        case (200 ..< 300):
            let decoded = try JSONDecoder().decode([DeeplLanguage].self, from: data)
            let languages = Set(decoded.map { $0.language.lowercased() })
            SourceLanguageSupportCache.shared.store(languages, for: identifier, apiKey: apiKey)
            return languages
        default:
            let apiMessage = (try? JSONDecoder().decode(DeeplErrorResponse.self, from: data))?.message
            throw TranslatorError.invalidHTTPStatus(httpResponse.statusCode, message: apiMessage)
        }
    }

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))

    // MARK: - Helpers
    private struct DeepLBody: Encodable {
        let text: [String]
        let source_lang: String
        let target_lang: String
        let split_sentences: String
        let model_type: String?
        let formality: String?
        let style_id: String?
        let context: String?
        let tag_handling: String?
    }

    private struct DeeplResponse: Decodable {
        let translations: [TranslationWrapper]
    }

    private struct TranslationWrapper: Decodable {
        let text: String
        let model_type_used: String?
        let billed_characters: Int?
    }

    private struct DeeplErrorResponse: Decodable {
        let message: String?
    }

    private struct DeeplLanguage: Decodable {
        let language: String
    }
}

struct DeeplTranslatorSettingsView: View {
    @AppStorage(DeeplTranslator.modelTypeDefaultsKey) private var selectedModelType: String = DeeplModelType.qualityOptimized.rawValue
    @AppStorage(DeeplTranslator.formalityDefaultsKey) private var selectedFormality: String = DeeplFormality.apiDefault.rawValue
    @AppStorage(DeeplTranslator.styleIdDefaultsKey) private var styleId: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Model Type:", selection: $selectedModelType) {
                ForEach(DeeplModelType.allCases) { modelType in
                    Text(modelType.displayName).tag(modelType.rawValue)
                }
            }
            .pickerStyle(.menu)

            Picker("Formality:", selection: $selectedFormality) {
                ForEach(DeeplFormality.allCases) { formality in
                    Text(formality.displayName).tag(formality.rawValue)
                }
            }
            .pickerStyle(.menu)

            TextField("Style ID (optional)", text: $styleId)
                .textFieldStyle(.roundedBorder)
        }
    }
}
