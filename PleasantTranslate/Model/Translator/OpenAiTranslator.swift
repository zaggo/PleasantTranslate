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
import os

class OpenAiTranslator: Translator {
    static var displayName: String { NSLocalizedString("OpenAI", comment: "") }
    static var identifier: TranslatorIdentifier { "openai" }
    
    // MARK: - Initialization
    required init(apiKey: String,
                  sourceLanguage: String,
                  targetLanguage: String,
                  glossary: [String: String],
                  progress: Progress) throws {
        self.apiKey = apiKey
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.glossary = glossary
        self.progress = progress
        
        guard let apiUrl = URL(string: apiURLString) else {
            throw TranslatorError.cannotComposeUrl
        }
        self.apiUrl = apiUrl
    }
    

    // MARK: - Service
    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        var urlRequest = URLRequest(url: apiUrl)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let batchText = batch
            .map { "{{\($0.index)}}\($0.sentence.text)" }
            .joined(separator: "\n")
        
        
        let requestBody: [String: Any] = [
            "model": "gpt-4o-mini",
            "messages": [
                [
                    "role": "system",
                 "content":
                        """
                        Translate the following movie dialog from \(sourceLanguage) to \(targetLanguage).
                        Each line represents a sentence. Ignore the index in the `{{}}` for the translation and just put it in front of the translated sentence unaltered. 
                        Try to keep track of the conversation context over multiple lines of the dialog.
                        """
                ],
                [
                    "role": "user",
                    "content": batchText
                ]
            ]
        ]
        
        urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: requestBody)

        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        
        guard let response = response as? HTTPURLResponse else {
            throw TranslatorError.invalidHTTPResponse
        }
        
        switch response.statusCode {
        case (200 ..< 300):
            let openAiResponse = try self.jsonDecoder.decode(OpenAIResponse.self, from: data)
            guard let translatedChoice = openAiResponse.choices.first else {
                throw TranslatorError.noTranslation
            }
            guard let translatedMessage = translatedChoice.message else {
                throw TranslatorError.translationIssue(translatedChoice.finish_reason)
            }
            guard let translatedContent = translatedMessage.content else {
                throw TranslatorError.translationIssue(translatedMessage.refusal ?? "Unknown Refusal Reason")
            }
            
            let translations = translatedContent.split(separator: "\n")
            
            let pattern = /\{\{(?<index>\d+)\}\}(?<text>.*)/
            var result = TranslationBatch()
            for (translation, request) in zip(translations, batch) {
                guard let match = try pattern.wholeMatch(in: translation), let index = Int(match.index) else {
                    throw TranslatorError.translationIssue("Wrong translation format: \(translation)")
                }
                
                let text = match.text
                guard index == request.index else {
                    throw TranslatorError.translationIssue("Wrong translation index: \(translation)")
                }
                let translatedSentence = request.sentence.translate(with: String(text))
                result.append(.init(index: request.index,
                                    sentence: translatedSentence,
                                    originalCharacterCount: request.originalCharacterCount))
            }
            return result
        default:
            logger.error("response.statusCode: \(response.statusCode)")
            throw TranslatorError.invalidHTTPStatus(response.statusCode)
        }
        
    }

    // MARK: - iVars
    private let apiUrl: URL
    private let apiKey: String
    private let sourceLanguage: String
    private let targetLanguage: String
    let progress: Progress
    var glossary: [String: String]
    
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    // MARK: - Constants
    private let apiURLString = "https://api.openai.com/v1/chat/completions"
    let maxTranslationsPerRequest = 500
    let executeParallelRequests = false
    static let needsApiKey = true

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))

    // MARK: - Helpers
    
    private struct OpenAIResponse: Decodable {
        let choices: [Choice]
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
}
