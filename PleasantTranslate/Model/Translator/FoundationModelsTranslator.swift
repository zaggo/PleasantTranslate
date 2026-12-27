//
//  FoundationModelsTranslator.swift
//  PleasantTranslate
//
//  Created by Zaggo on 25.10.25.
//

import Foundation
import os
import Translation

@available(macOS 26.0, *)
class FoundationModelsTranslator: Translator {
    static var displayName: String { NSLocalizedString("Apple (on Device)", comment: "") }
    static var identifier: TranslatorIdentifier { "apple.translationSession" }
    
    // MARK: - Initialization
    required init(apiKey: String,
                  sourceLanguage: String,
                  targetLanguage: String,
                  glossary: [String: String],
                  progress: Progress) throws {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.glossary = glossary
        self.progress = progress

        let source = Locale.Language(languageCode: Locale.LanguageCode(sourceLanguage))
        let target = Locale.Language(languageCode: Locale.LanguageCode(targetLanguage))
        self.session = TranslationSession(installedSource: source, target: target)
   }
    

    // MARK: - Service
    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        let requests = batch.map { TranslationSession.Request(sourceText: $0.sentence.text, clientIdentifier: "\($0.index)" ) }
        guard !requests.isEmpty else { return TranslationBatch() }
        if !isPrepared {
            try await session.prepareTranslation()
            isPrepared = true
        }
        let response = try await session.translations(from: requests)
        var result = TranslationBatch()
        for (translation, request) in zip(response, batch) {
            let translatedSentence = request.sentence.translate(with: translation.targetText)
            result.append(.init(index: request.index,
                                sentence: translatedSentence,
                                originalCharacterCount: request.originalCharacterCount))
        }
        return result
    }

    // MARK: - iVars
    private let session: TranslationSession
    private let sourceLanguage: String
    private let targetLanguage: String
    private var isPrepared = false
    let progress: Progress
    var glossary: [String: String]
    
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    // MARK: - Constants
    let maxTranslationsPerRequest = 100
    let executeParallelRequests = false
    static let needsApiKey = false
    static let supportsFallbackSourceLanguages = true

    static func fetchSupportedSourceLanguages(apiKey: String, urlSession: URLSession) async throws -> Set<String>? {
        let supported = await LanguageAvailability().supportedLanguages
        var codes = Set<String>()
        for language in supported {
            if let code = language.languageCode?.identifier.lowercased() {
                codes.insert(code)
            } else {
                codes.insert(language.maximalIdentifier.lowercased())
            }
            codes.insert(language.minimalIdentifier.lowercased())
        }
        return codes
    }

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))

    // MARK: - Helpers
    
    private struct DeeplResponse: Decodable {
        let translations: [TranslationWrapper]
    }
    
    private struct TranslationWrapper: Decodable {
        let text: String
    }
}
