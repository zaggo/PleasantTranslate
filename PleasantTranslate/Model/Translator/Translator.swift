//
//  Translator.swift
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

import CryptoKit
import Foundation
import SwiftUI
import os

typealias TranslatorIdentifier = String

protocol Translator: AnyObject, Identifiable {
    static var displayName: String { get }
    static var identifier: TranslatorIdentifier { get }

    init(apiKey: String,
         sourceLanguage: String,
         targetLanguage: String,
         glossary: [String: String],
         progress: Progress) throws

    func translate(sentences: [Sentence]) async throws -> ([Sentence], Int)
    func translate(batch: TranslationBatch) async throws -> TranslationBatch 

    var glossary: [String: String] { get set }
    var progress: Progress { get }
    var logger: Logger { get }
    
    static var needsApiKey: Bool { get }
    static var settingsView: AnyView? { get }
    var maxTranslationsPerRequest: Int { get }
    var executeParallelRequests: Bool { get }
    var lastTranslationUsage: TranslationUsageSummary? { get }
    static func estimateUsage(for sentences: [Sentence],
                              glossary: [String: String],
                              sourceLanguage: String,
                              targetLanguage: String) -> TranslationUsageSummary?

    static var supportsTranslationContext: Bool { get }
    static var supportsAutoContextDetection: Bool { get }
    var translationContext: String? { get set }
    func detectTranslationContext(filename: String?, sampleLines: [String]) async throws -> String

    static var supportsFallbackSourceLanguages: Bool { get }
    static var supportsInlineFormattingTags: Bool { get }
    static func fetchSupportedSourceLanguages(apiKey: String, urlSession: URLSession) async throws -> Set<String>?

    static var modelIdentifierForSupportCache: String { get }
    func verifyLanguagePairSupport(sourceLanguageDisplayName: String, targetLanguageDisplayName: String) async throws
}

// MARK: Default Settings View & Usage
extension Translator {
    static var settingsView: AnyView? { nil }
    var lastTranslationUsage: TranslationUsageSummary? { nil }
    static func estimateUsage(for sentences: [Sentence],
                              glossary: [String: String],
                              sourceLanguage: String,
                              targetLanguage: String) -> TranslationUsageSummary? { nil }
}

// MARK: Default Translation Context Capabilities
extension Translator {
    static var supportsTranslationContext: Bool { false }
    static var supportsAutoContextDetection: Bool { false }
    var translationContext: String? {
        get { nil }
        set {}
    }
    func detectTranslationContext(filename: String?, sampleLines: [String]) async throws -> String { "" }
}

// MARK: Default Fallback Source Language Capabilities
extension Translator {
    static var supportsFallbackSourceLanguages: Bool { false }
    static var supportsInlineFormattingTags: Bool { false }

    static func fetchSupportedSourceLanguages(apiKey: String, urlSession: URLSession) async throws -> Set<String>? {
        nil
    }

    static func resolveSourceLanguageCode(_ code: String, supportedLanguages: Set<String>) -> String? {
        let lookup = Dictionary(
            supportedLanguages.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        if let exactMatch = lookup[code.lowercased()] {
            return exactMatch
        }

        if let hyphenIndex = code.firstIndex(of: "-") {
            let baseSubtag = String(code[..<hyphenIndex]).lowercased()
            if let baseMatch = lookup[baseSubtag] {
                return baseMatch
            }
        }

        return nil
    }
}

// MARK: Default Language Pair Support Verification
extension Translator {
    static var modelIdentifierForSupportCache: String { "" }

    func verifyLanguagePairSupport(sourceLanguageDisplayName: String, targetLanguageDisplayName: String) async throws {}
}

/// Thread-safe in-memory cache of supported source language codes keyed by translator identifier and API key hash.
final class SourceLanguageSupportCache: @unchecked Sendable {
    static let shared = SourceLanguageSupportCache()

    private struct CacheKey: Hashable {
        let identifier: TranslatorIdentifier
        let apiKeyHash: Data
    }

    private let lock = NSLock()
    private var storage: [CacheKey: Set<String>] = [:]

    func cachedLanguages(for identifier: TranslatorIdentifier, apiKey: String) -> Set<String>? {
        let key = makeKey(identifier: identifier, apiKey: apiKey)
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func store(_ languages: Set<String>, for identifier: TranslatorIdentifier, apiKey: String) {
        let key = makeKey(identifier: identifier, apiKey: apiKey)
        lock.lock()
        defer { lock.unlock() }
        storage[key] = languages
    }

    private func makeKey(identifier: TranslatorIdentifier, apiKey: String) -> CacheKey {
        let digest = SHA256.hash(data: Data(apiKey.utf8))
        return CacheKey(identifier: identifier, apiKeyHash: Data(digest))
    }
}

// MARK: Identifiable Protocol
extension Translator {
    var id: TranslatorIdentifier { Self.identifier }
}

// MARK: Base translation algorithm
extension Translator {
    func translate(sentences: [Sentence]) async throws -> ([Sentence], Int) {        
        var glosarTranslations: TranslationBatch = []
        
        var translationBatch: TranslationBatch = []
        var translationBatches: [TranslationBatch] = []
        
        for (index, sentence) in sentences.enumerated() {
            if let translation = glossary[sentence.text] {
                glosarTranslations.append(TranslationRequest(index: index,
                                                             sentence: sentence.translate(with: translation),
                                                             originalCharacterCount: sentence.text.count))
                progress.completedUnitCount += 1
            } else {
                let requestSentence = (!Self.supportsInlineFormattingTags && FormattingTagHelper.containsFormattingTags(sentence.text))
                    ? sentence.translate(with: FormattingTagHelper.stripFormattingTags(from: sentence.text))
                    : sentence
                translationBatch.append(TranslationRequest(index: index,
                                                           sentence: requestSentence,
                                                           originalCharacterCount: sentence.text.count))
                if translationBatch.count >= maxTranslationsPerRequest {
                    translationBatches.append(translationBatch)
                    translationBatch.removeAll()
                }
            }
        }
        if !translationBatch.isEmpty {
            translationBatches.append(translationBatch)
            translationBatch.removeAll()
        }
        
        if progress.isCancelled {  throw TranslatorError.translationCancelled }
        var translatedRequests = TranslationBatch()
        if executeParallelRequests {
            translatedRequests = try await withThrowingTaskGroup(of: TranslationBatch.self) { group -> TranslationBatch in
                guard translationBatches.reduce(0, { $0 + $1.count }) > 0 else { return [] }
                for batch in translationBatches {
                    group.addTask { try await self.translate(batch: batch) }
                }
                
                var translatedRequests = TranslationBatch()
                for try await translatedBatch in group {
                    translatedRequests.append(contentsOf: translatedBatch)
                    let expectedCompleted = Int64(glosarTranslations.count + translatedRequests.count)
                    if self.progress.completedUnitCount < expectedCompleted {
                        self.progress.completedUnitCount = expectedCompleted
                    }
                    logger.debug("Update progess completion \(self.progress.completedUnitCount) by \(translatedBatch.count)")
                    if progress.isCancelled {
                        throw TranslatorError.translationCancelled
                    }
                }
                return translatedRequests
            }
        } else {
            for batch in translationBatches {
                let translatedBatch = try await self.translate(batch: batch)
                translatedRequests.append(contentsOf:  translatedBatch)
                let expectedCompleted = Int64(glosarTranslations.count + translatedRequests.count)
                if self.progress.completedUnitCount < expectedCompleted {
                    self.progress.completedUnitCount = expectedCompleted
                }
                logger.debug("Update progess completion \(self.progress.completedUnitCount) by \(translatedBatch.count)")
                if progress.isCancelled {
                    throw TranslatorError.translationCancelled
                }
            }
        }

        let allTranslations = glosarTranslations + translatedRequests
        let sortedTranslations = allTranslations.sorted(by: { $0.index < $1.index }).map({ $0.sentence })
        for (original, translation) in zip(sentences, sortedTranslations) {
            self.glossary[original.text] = translation.text
        }

        return (sortedTranslations, translatedRequests.reduce(0, { $0 + $1.originalCharacterCount }))
    }
}

enum TranslatorError: LocalizedError {
    case cannotComposeUrl
    case invalidHTTPResponse
    case invalidHTTPStatus(Int, message: String? = nil)
    case noTranslation
    case translationCancelled
    case translationIssue(String)
    case unsupportedSourceLanguage(languageName: String, serviceName: String)
    case unsupportedLanguagePair(sourceName: String, targetName: String, serviceName: String, reason: String? = nil)

    var errorDescription: String? {
        switch self {
        case .cannotComposeUrl:
            return NSLocalizedString("Unable to construct the translation service URL.", comment: "")
        case .invalidHTTPResponse:
            return NSLocalizedString("Received an invalid response from the translation service.", comment: "")
        case let .invalidHTTPStatus(status, message):
            let summary = Self.humanReadableHTTPStatus(status)
            if let message, !message.isEmpty {
                return "\(summary)\n\(message)"
            }
            return summary
        case .noTranslation:
            return NSLocalizedString("The translation service did not return a translation.", comment: "")
        case .translationCancelled:
            return NSLocalizedString("Translation was cancelled.", comment: "")
        case let .translationIssue(issue):
            return String(format: NSLocalizedString("Translation error: %@", comment: ""), issue)
        case let .unsupportedSourceLanguage(languageName, serviceName):
            return String(
                format: NSLocalizedString(
                    "The selected translation backend (%@) does not support '%@' as a source language. This is a limitation of %@, not PleasantTranslate.",
                    comment: ""
                ),
                serviceName,
                languageName,
                serviceName
            )
        case let .unsupportedLanguagePair(sourceName, targetName, serviceName, reason):
            let base = String(
                format: NSLocalizedString(
                    "The selected translation backend (%@) does not support translating from '%@' to '%@'. This is a limitation of %@, not PleasantTranslate.",
                    comment: ""
                ),
                serviceName,
                sourceName,
                targetName,
                serviceName
            )
            if let reason, !reason.isEmpty {
                return "\(base)\n\(reason)"
            }
            return base
        }
    }

    private static func humanReadableHTTPStatus(_ status: Int) -> String {
        switch status {
        case 400:
            return NSLocalizedString("Bad Request (HTTP 400) – The translation request was invalid.", comment: "")
        case 401:
            return NSLocalizedString("Unauthorized (HTTP 401) – Please check your API key.", comment: "")
        case 403:
            return NSLocalizedString("Forbidden (HTTP 403) – Access denied. Please check your API key and permissions.", comment: "")
        case 404:
            return NSLocalizedString("Not Found (HTTP 404) – The translation endpoint could not be found.", comment: "")
        case 429:
            return NSLocalizedString("Too Many Requests (HTTP 429) – Rate limit or quota exceeded. Please wait and try again.", comment: "")
        case 456:
            return NSLocalizedString("Quota Exceeded (HTTP 456) – Your translation character quota has been reached.", comment: "")
        case 500 ... 599:
            return String(format: NSLocalizedString("Server Error (HTTP %d) – The translation service is temporarily unavailable.", comment: ""), status)
        default:
            let reason = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
            return "\(reason) (HTTP \(status))"
        }
    }
}

// MARK: - Helper
struct TranslationUsageSummary: Equatable {
    let promptTokens: Int
    let completionTokens: Int
    let estimatedCostUSD: Double?
    let modelName: String?

    var totalTokens: Int { promptTokens + completionTokens }
}

typealias TranslationBatch = [TranslationRequest]
struct TranslationRequest {
    let index: Int
    let sentence: Sentence
    let originalCharacterCount: Int
}
