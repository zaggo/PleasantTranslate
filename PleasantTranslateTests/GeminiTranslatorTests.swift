//
//  GeminiTranslatorTests.swift
//  PleasantTranslateTests
//

import XCTest
@testable import PleasantTranslate

private final class MockGeminiURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class GeminiTranslatorTests: XCTestCase {
    private var mockSession: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGeminiURLProtocol.self]
        mockSession = URLSession(configuration: config)
    }

    override func tearDown() {
        MockGeminiURLProtocol.requestHandler = nil
        mockSession = nil
        super.tearDown()
    }

    private func makeSentences(_ texts: [String]) -> [Sentence] {
        texts.enumerated().map { index, text in
            Sentence(
                text: text,
                extras: [],
                sources: [
                    SentenceSource(subtitleIndex: index, lineIndex: 0, range: text.startIndex..<text.endIndex)
                ]
            )
        }
    }

    private func makeGeminiResponseData(
        content: String,
        finishReason: String = "STOP",
        promptTokens: Int? = nil,
        candidatesTokens: Int? = nil,
        thoughtsTokens: Int? = nil
    ) throws -> Data {
        var payload: [String: Any] = [
            "candidates": [
                [
                    "content": [
                        "role": "model",
                        "parts": [
                            ["text": content]
                        ]
                    ],
                    "finishReason": finishReason
                ]
            ]
        ]
        if let promptTokens, let candidatesTokens {
            var usage: [String: Any] = [
                "promptTokenCount": promptTokens,
                "candidatesTokenCount": candidatesTokens
            ]
            if let thoughtsTokens {
                usage["thoughtsTokenCount"] = thoughtsTokens
            }
            payload["usageMetadata"] = usage
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func requestBodyData(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read > 0 {
                data.append(buffer, count: read)
            } else {
                break
            }
        }
        return data
    }

    func testTranslateBatchEncodesRequestWithSafetyThinkingAndSchema() async throws {
        let sentences = makeSentences(["Hello.", "How are you?"])
        var capturedRequest: URLRequest?
        var capturedBody: [String: Any]?

        MockGeminiURLProtocol.requestHandler = { request in
            capturedRequest = request
            if let bodyData = self.requestBodyData(from: request) {
                capturedBody = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            }
            let content = #"{"translations":[{"index":0,"text":"Hallo."},{"index":1,"text":"Wie geht es dir?"}]}"#
            let responseData = try self.makeGeminiResponseData(content: content)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-gemini-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 2),
            model: "gemini-2.5-flash",
            thinkingMode: .medium,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )

        let (translated, charCount) = try await translator.translate(sentences: sentences)
        XCTAssertEqual(translated.map(\.text), ["Hallo.", "Wie geht es dir?"])
        XCTAssertEqual(charCount, 18)

        XCTAssertEqual(capturedRequest?.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "x-goog-api-key"), "test-gemini-key")

        let safetySettings = try XCTUnwrap(capturedBody?["safetySettings"] as? [[String: String]])
        let categories = Set(safetySettings.compactMap { $0["category"] })
        XCTAssertEqual(categories, [
            "HARM_CATEGORY_HARASSMENT",
            "HARM_CATEGORY_HATE_SPEECH",
            "HARM_CATEGORY_SEXUALLY_EXPLICIT",
            "HARM_CATEGORY_DANGEROUS_CONTENT"
        ])
        XCTAssertTrue(safetySettings.allSatisfy { $0["threshold"] == "BLOCK_NONE" })

        let generationConfig = try XCTUnwrap(capturedBody?["generationConfig"] as? [String: Any])
        XCTAssertEqual(generationConfig["responseMimeType"] as? String, "application/json")
        XCTAssertNotNil(generationConfig["responseSchema"] as? [String: Any])

        let thinkingConfig = try XCTUnwrap(generationConfig["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinkingConfig["thinkingBudget"] as? Int, 8192)
        XCTAssertNotNil(capturedBody?["systemInstruction"] as? [String: Any])
    }

    func testThinkingOffClampsTo128ForGemini25ProAndZeroForFlash() async throws {
        var capturedBudgets: [Int] = []

        MockGeminiURLProtocol.requestHandler = { request in
            if let bodyData = self.requestBodyData(from: request),
               let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let genConfig = json["generationConfig"] as? [String: Any],
               let thinking = genConfig["thinkingConfig"] as? [String: Any],
               let budget = thinking["thinkingBudget"] as? Int {
                capturedBudgets.append(budget)
            }
            let content = #"{"translations":[{"index":0,"text":"Hallo."}]}"#
            let responseData = try self.makeGeminiResponseData(content: content)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let proTranslator = try GeminiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-pro",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )
        _ = try await proTranslator.translate(sentences: makeSentences(["Hello."]))

        let flashTranslator = try GeminiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )
        _ = try await flashTranslator.translate(sentences: makeSentences(["Hello."]))

        XCTAssertEqual(capturedBudgets, [128, 0])
    }

    func testTranslateSequentialBatchesPropagatePreviousContextAndUsage() async throws {
        let sentences = makeSentences(["Hello.", "World."])
        var capturedInputs: [[String: Any]] = []

        MockGeminiURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
            let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
            let userText = try XCTUnwrap(parts.first?["text"] as? String)
            let inputJson = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(userText.utf8)) as? [String: Any])
            capturedInputs.append(inputJson)

            let items = try XCTUnwrap(inputJson["items"] as? [[String: Any]])
            let idx = try XCTUnwrap(items.first?["index"] as? Int)
            let replyText = idx == 0 ? "Hallo." : "Welt."
            let content = #"{"translations":[{"index":\#(idx),"text":"\#(replyText)"}]}"#
            let responseData = try self.makeGeminiResponseData(
                content: content,
                promptTokens: 100,
                candidatesTokens: 20,
                thoughtsTokens: 30
            )
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 2),
            model: "gemini-2.5-flash",
            thinkingMode: .auto,
            maxTranslationsPerRequest: 1,
            urlSession: mockSession
        )

        let (translated, _) = try await translator.translate(sentences: sentences)
        XCTAssertEqual(translated.map(\.text), ["Hallo.", "Welt."])
        XCTAssertEqual(capturedInputs.count, 2)
        XCTAssertNil(capturedInputs[0]["previous_context"])
        let prev = try XCTUnwrap(capturedInputs[1]["previous_context"] as? [[String: String]])
        XCTAssertEqual(prev, [["source": "Hello.", "translation": "Hallo."]])

        let usage = try XCTUnwrap(translator.lastTranslationUsage)
        XCTAssertEqual(usage.promptTokens, 200)
        XCTAssertEqual(usage.completionTokens, 100) // (20 + 30) * 2
        XCTAssertEqual(usage.modelName, "gemini-2.5-flash")
    }

    func testTranslateErrorCases() async throws {
        // 1. Prompt blocked
        MockGeminiURLProtocol.requestHandler = { request in
            let payload: [String: Any] = [
                "candidates": [],
                "promptFeedback": ["blockReason": "SAFETY"]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            urlSession: mockSession
        )

        do {
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
            XCTFail("Expected blockReason error")
        } catch let error as TranslatorError {
            guard case .translationIssue(let msg) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(msg.contains("SAFETY"))
        }

        // 2. Non-STOP finishReason without content
        MockGeminiURLProtocol.requestHandler = { request in
            let payload: [String: Any] = [
                "candidates": [["finishReason": "MAX_TOKENS"]]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }
        do {
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
            XCTFail("Expected finishReason error")
        } catch let error as TranslatorError {
            guard case .translationIssue(let msg) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(msg.contains("MAX_TOKENS"))
        }

        // 3. HTTP 429 error
        MockGeminiURLProtocol.requestHandler = { request in
            let payload: [String: Any] = [
                "error": ["code": 429, "message": "Quota exceeded"]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!, data)
        }
        do {
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
            XCTFail("Expected HTTP 429 error")
        } catch let error as TranslatorError {
            guard case .invalidHTTPStatus(let status, let msg) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(status, 429)
            XCTAssertEqual(msg, "Quota exceeded")
        }
    }

    func testFetchAvailableModelsFiltersAndStripsPrefix() async throws {
        var capturedRequest: URLRequest?
        MockGeminiURLProtocol.requestHandler = { request in
            capturedRequest = request
            let payload: [String: Any] = [
                "models": [
                    ["name": "models/gemini-2.5-flash", "supportedGenerationMethods": ["generateContent", "countTokens"]],
                    ["name": "models/gemini-2.5-pro", "supportedGenerationMethods": ["generateContent"]],
                    ["name": "models/text-embedding-004", "supportedGenerationMethods": ["embedContent"]],
                    ["name": "models/gemini-2.5-flash-tts", "supportedGenerationMethods": ["generateContent"]],
                    ["name": "models/imagen-3.0-generate-002", "supportedGenerationMethods": ["predict"]]
                ]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let models = try await GeminiTranslator.fetchAvailableModels(apiKey: "test-key", urlSession: mockSession)
        XCTAssertEqual(capturedRequest?.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models")
        XCTAssertEqual(capturedRequest?.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        XCTAssertEqual(models, ["gemini-2.5-pro", "gemini-2.5-flash"])
    }

    func testFetchAvailableModelsFallsBackToDefaultsWhenEmpty() async throws {
        MockGeminiURLProtocol.requestHandler = { request in
            let payload: [String: Any] = ["models": []]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let models = try await GeminiTranslator.fetchAvailableModels(apiKey: "test-key", urlSession: mockSession)
        XCTAssertEqual(models, GeminiTranslator.defaultModels)
    }

    func testCalculateCostUSDAndEstimateUsage() {
        let previousModel = UserDefaults.standard.object(forKey: GeminiTranslator.modelDefaultsKey)
        let previousBatchSize = UserDefaults.standard.object(forKey: GeminiTranslator.batchSizeDefaultsKey)
        defer {
            if let previousModel {
                UserDefaults.standard.set(previousModel, forKey: GeminiTranslator.modelDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: GeminiTranslator.modelDefaultsKey)
            }
            if let previousBatchSize {
                UserDefaults.standard.set(previousBatchSize, forKey: GeminiTranslator.batchSizeDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: GeminiTranslator.batchSizeDefaultsKey)
            }
        }
        UserDefaults.standard.set(GeminiTranslator.defaultModel, forKey: GeminiTranslator.modelDefaultsKey)
        UserDefaults.standard.set(1000, forKey: GeminiTranslator.batchSizeDefaultsKey)

        let flashLite35Cost = GeminiTranslator.calculateCostUSD(model: "gemini-3.5-flash-lite", promptTokens: 1_000_000, completionTokens: 1_000_000)
        XCTAssertNotNil(flashLite35Cost)
        XCTAssertEqual(flashLite35Cost ?? 0, 2.80, accuracy: 0.001)

        let flashCost = GeminiTranslator.calculateCostUSD(model: "gemini-2.5-flash", promptTokens: 1_000_000, completionTokens: 1_000_000)
        XCTAssertNotNil(flashCost)
        XCTAssertEqual(flashCost ?? 0, 2.80, accuracy: 0.001)

        let proCost = GeminiTranslator.calculateCostUSD(model: "gemini-2.5-pro", promptTokens: 1_000_000, completionTokens: 1_000_000)
        XCTAssertNotNil(proCost)
        XCTAssertEqual(proCost ?? 0, 11.25, accuracy: 0.001)

        let sentences = makeSentences(["Hello world.", "How are you?"])
        let estimate = GeminiTranslator.estimateUsage(for: sentences, glossary: [:], sourceLanguage: "en", targetLanguage: "de")
        XCTAssertNotNil(estimate)
        XCTAssertGreaterThan(estimate?.promptTokens ?? 0, 0)
        XCTAssertGreaterThan(estimate?.completionTokens ?? 0, 0)
        XCTAssertNotNil(estimate?.estimatedCostUSD)
    }

    func testDefaultModelIsGemini35FlashLite() {
        XCTAssertEqual(GeminiTranslator.defaultModel, "gemini-3.5-flash-lite")
        XCTAssertTrue(GeminiTranslator.defaultModels.contains("gemini-3.5-flash-lite"))
    }

    func testGemini35UsesThinkingLevelInsteadOfThinkingBudget() async throws {
        var capturedThinkingConfigs: [[String: Any]] = []

        MockGeminiURLProtocol.requestHandler = { request in
            if let bodyData = self.requestBodyData(from: request),
               let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let genConfig = json["generationConfig"] as? [String: Any],
               let thinking = genConfig["thinkingConfig"] as? [String: Any] {
                capturedThinkingConfigs.append(thinking)
            }
            let content = #"{"translations":[{"index":0,"text":"Hallo."}]}"#
            let responseData = try self.makeGeminiResponseData(content: content)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        for mode in [GeminiThinkingMode.off, .low, .medium, .high] {
            let translator = try GeminiTranslator(
                apiKey: "test-key",
                sourceLanguage: "en",
                targetLanguage: "de",
                glossary: [:],
                progress: Progress(totalUnitCount: 1),
                model: "gemini-3.5-flash-lite",
                thinkingMode: mode,
                maxTranslationsPerRequest: 1000,
                urlSession: mockSession
            )
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
        }

        XCTAssertEqual(capturedThinkingConfigs.count, 4)
        XCTAssertEqual(capturedThinkingConfigs[0]["thinkingLevel"] as? String, "MINIMAL")
        XCTAssertEqual(capturedThinkingConfigs[1]["thinkingLevel"] as? String, "LOW")
        XCTAssertEqual(capturedThinkingConfigs[2]["thinkingLevel"] as? String, "MEDIUM")
        XCTAssertEqual(capturedThinkingConfigs[3]["thinkingLevel"] as? String, "HIGH")
        XCTAssertTrue(capturedThinkingConfigs.allSatisfy { $0["thinkingBudget"] == nil })
    }

    func testGemini4NeonUsesThinkingLevelAndClampsOffToLow() async throws {
        var capturedThinkingConfigs: [[String: Any]] = []
        var capturedTimeout: TimeInterval?

        MockGeminiURLProtocol.requestHandler = { request in
            capturedTimeout = request.timeoutInterval
            if let bodyData = self.requestBodyData(from: request),
               let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let genConfig = json["generationConfig"] as? [String: Any],
               let thinking = genConfig["thinkingConfig"] as? [String: Any] {
                capturedThinkingConfigs.append(thinking)
            }
            let content = #"{"translations":[{"index":0,"text":"Hallo."}]}"#
            let responseData = try self.makeGeminiResponseData(content: content)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        for mode in [GeminiThinkingMode.off, .low, .medium, .high] {
            let translator = try GeminiTranslator(
                apiKey: "test-key",
                sourceLanguage: "en",
                targetLanguage: "de",
                glossary: [:],
                progress: Progress(totalUnitCount: 1),
                model: "gemini-4-neon",
                thinkingMode: mode,
                maxTranslationsPerRequest: 1000,
                urlSession: mockSession
            )
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
        }

        XCTAssertEqual(capturedThinkingConfigs.count, 4)
        XCTAssertEqual(capturedThinkingConfigs[0]["thinkingLevel"] as? String, "LOW")
        XCTAssertEqual(capturedThinkingConfigs[1]["thinkingLevel"] as? String, "LOW")
        XCTAssertEqual(capturedThinkingConfigs[2]["thinkingLevel"] as? String, "MEDIUM")
        XCTAssertEqual(capturedThinkingConfigs[3]["thinkingLevel"] as? String, "HIGH")
        XCTAssertTrue(capturedThinkingConfigs.allSatisfy { $0["thinkingBudget"] == nil })
        XCTAssertEqual(capturedTimeout, 600)
        XCTAssertGreaterThanOrEqual(GeminiTranslator.defaultUrlSession.configuration.timeoutIntervalForRequest, 600)
    }

    func testSettingsViewIsNonNil() {
        XCTAssertNotNil(GeminiTranslator.settingsView)
    }

    func testSystemInstructionIncludesTranslationContextWhenSet() async throws {
        XCTAssertTrue(GeminiTranslator.supportsTranslationContext)
        XCTAssertTrue(GeminiTranslator.supportsAutoContextDetection)

        let sentences = makeSentences(["Who goes there?"])
        var capturedBody: [String: Any]?

        MockGeminiURLProtocol.requestHandler = { request in
            if let bodyData = self.requestBodyData(from: request) {
                capturedBody = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            }
            let content = #"{"translations":[{"index":0,"text":"Wer ist da?"}]}"#
            let responseData = try self.makeGeminiResponseData(content: content)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-gemini-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )
        translator.translationContext = "Dark Nordic noir thriller"

        let batch: TranslationBatch = [
            TranslationRequest(index: 0, sentence: sentences[0], originalCharacterCount: sentences[0].text.count)
        ]
        _ = try await translator.translate(batch: batch)

        let systemInstruction = try XCTUnwrap(capturedBody?["systemInstruction"] as? [String: Any])
        let parts = try XCTUnwrap(systemInstruction["parts"] as? [[String: Any]])
        let systemText = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertTrue(systemText.contains("Dark Nordic noir thriller"))
    }

    func testSystemInstructionOmitsContextWhenWhitespaceOnly() async throws {
        var capturedBody: [String: Any]?

        MockGeminiURLProtocol.requestHandler = { request in
            if let bodyData = self.requestBodyData(from: request) {
                capturedBody = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            }
            let responseData = try self.makeGeminiResponseData(
                content: #"{"translations":[{"index":0,"text":"Hallo."}]}"#,
                promptTokens: 100,
                candidatesTokens: 12
            )
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-gemini-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )
        translator.translationContext = "   \n  "

        let sentences = makeSentences(["Hello."])
        let batch = [
            TranslationRequest(index: 0, sentence: sentences[0], originalCharacterCount: sentences[0].text.count)
        ]
        _ = try await translator.translate(batch: batch)

        let systemInstruction = try XCTUnwrap(capturedBody?["systemInstruction"] as? [String: Any])
        let parts = try XCTUnwrap(systemInstruction["parts"] as? [[String: Any]])
        let systemText = try XCTUnwrap(parts.first?["text"] as? String)
        XCTAssertFalse(systemText.contains("Film / Scene Context"))
    }

    func testDetectTranslationContextReturnsTrimmedSummaryAndTracksUsage() async throws {
        var capturedBody: [String: Any]?

        MockGeminiURLProtocol.requestHandler = { request in
            if let bodyData = self.requestBodyData(from: request) {
                capturedBody = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            }
            let responseData = try self.makeGeminiResponseData(
                content: "  A dark Nordic noir crime thriller set in winter.  \n",
                promptTokens: 120,
                candidatesTokens: 25
            )
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        let translator = try GeminiTranslator(
            apiKey: "test-gemini-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )

        let summary = try await translator.detectTranslationContext(
            filename: "The.Bridge.S01E01",
            sampleLines: ["Inspector, we found a body on the bridge.", "Don't touch anything."]
        )

        XCTAssertEqual(summary, "A dark Nordic noir crime thriller set in winter.")
        let usage = try XCTUnwrap(translator.lastTranslationUsage)
        XCTAssertEqual(usage.promptTokens, 120)
        XCTAssertEqual(usage.completionTokens, 25)

        let generationConfig = try XCTUnwrap(capturedBody?["generationConfig"] as? [String: Any])
        XCTAssertEqual(generationConfig["responseMimeType"] as? String, "text/plain")
        XCTAssertNil(generationConfig["responseSchema"])
    }

    func testVerifyLanguagePairSupportAcceptsSupportedAndRejectsUnsupported() async throws {
        XCTAssertTrue(GeminiTranslator.supportsFallbackSourceLanguages)
        XCTAssertEqual(GeminiTranslator.modelIdentifierForSupportCache, GeminiTranslator.selectedModel)

        let translator = try GeminiTranslator(
            apiKey: "test-gemini-key",
            sourceLanguage: "es",
            targetLanguage: "en",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            model: "gemini-2.5-flash",
            thinkingMode: .off,
            maxTranslationsPerRequest: 1000,
            urlSession: mockSession
        )

        MockGeminiURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let generationConfig = try XCTUnwrap(json["generationConfig"] as? [String: Any])
            XCTAssertEqual(generationConfig["responseMimeType"] as? String, "application/json")
            let schema = try XCTUnwrap(generationConfig["responseSchema"] as? [String: Any])
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            XCTAssertNotNil(properties["supported"])
            XCTAssertNotNil(properties["reason"])

            let responseData = try self.makeGeminiResponseData(content: #"{"supported": true}"#)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        try await translator.verifyLanguagePairSupport(
            sourceLanguageDisplayName: "Spanish",
            targetLanguageDisplayName: "English"
        )

        MockGeminiURLProtocol.requestHandler = { request in
            let responseData = try self.makeGeminiResponseData(
                content: #"{"supported": false, "reason": "Unsupported"}"#
            )
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, responseData)
        }

        do {
            try await translator.verifyLanguagePairSupport(
                sourceLanguageDisplayName: "Klingon",
                targetLanguageDisplayName: "English"
            )
            XCTFail("Expected TranslatorError.unsupportedLanguagePair to be thrown")
        } catch let TranslatorError.unsupportedLanguagePair(sourceName, targetName, serviceName, reason) {
            XCTAssertEqual(sourceName, "Klingon")
            XCTAssertEqual(targetName, "English")
            XCTAssertEqual(serviceName, GeminiTranslator.displayName)
            XCTAssertEqual(reason, "Unsupported")
        }
    }
}
