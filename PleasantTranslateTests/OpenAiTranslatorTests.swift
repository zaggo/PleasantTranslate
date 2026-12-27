//
//  OpenAiTranslatorTests.swift
//  PleasantTranslateTests
//

import XCTest
@testable import PleasantTranslate

private final class MockURLProtocol: URLProtocol {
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

final class OpenAiTranslatorTests: XCTestCase {
    private var mockSession: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        mockSession = URLSession(configuration: config)
    }

    override func tearDown() {
        MockURLProtocol.requestHandler = nil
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

    private func makeOpenAIResponseData(content: String, promptTokens: Int? = nil, completionTokens: Int? = nil) throws -> Data {
        var payload: [String: Any] = [
            "choices": [
                [
                    "index": 0,
                    "message": [
                        "content": content,
                        "refusal": NSNull()
                    ],
                    "finish_reason": "stop"
                ]
            ]
        ]
        if let promptTokens, let completionTokens {
            payload["usage"] = [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens
            ]
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func makeOpenAIStreamData(content: String, promptTokens: Int? = nil, completionTokens: Int? = nil) throws -> Data {
        try makeOpenAIStreamData(chunks: [content], promptTokens: promptTokens, completionTokens: completionTokens)
    }

    private func makeOpenAIStreamData(chunks: [String], promptTokens: Int? = nil, completionTokens: Int? = nil) throws -> Data {
        var lines: [String] = []
        for (idx, chunk) in chunks.enumerated() {
            let isLastContent = idx == chunks.count - 1
            let payload: [String: Any] = [
                "choices": [
                    [
                        "index": 0,
                        "delta": [
                            "content": chunk
                        ],
                        "finish_reason": isLastContent ? "stop" : NSNull()
                    ]
                ]
            ]
            let jsonData = try JSONSerialization.data(withJSONObject: payload)
            let jsonString = String(decoding: jsonData, as: UTF8.self)
            lines.append("data: \(jsonString)\n\n")
        }
        if let promptTokens, let completionTokens {
            let usagePayload: [String: Any] = [
                "choices": [],
                "usage": [
                    "prompt_tokens": promptTokens,
                    "completion_tokens": completionTokens
                ]
            ]
            let usageData = try JSONSerialization.data(withJSONObject: usagePayload)
            let usageString = String(decoding: usageData, as: UTF8.self)
            lines.append("data: \(usageString)\n\n")
        }
        lines.append("data: [DONE]\n\n")
        return Data(lines.joined().utf8)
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

    func testTranslatorErrorConformsToLocalizedError() {
        let issueError: Error = TranslatorError.translationIssue("Missing index 3")
        XCTAssertEqual(issueError.localizedDescription, "Translation error: Missing index 3")

        let unauthorizedError: Error = TranslatorError.invalidHTTPStatus(401)
        XCTAssertEqual(unauthorizedError.localizedDescription, "Unauthorized (HTTP 401) – Please check your API key.")

        let rateLimitError: Error = TranslatorError.invalidHTTPStatus(429, message: "Rate limit reached")
        XCTAssertEqual(
            rateLimitError.localizedDescription,
            "Too Many Requests (HTTP 429) – Rate limit or quota exceeded. Please wait and try again.\nRate limit reached"
        )
    }

    func testTranslateUsesStructuredJsonSchemaAndHandlesGlossaryGaps() async throws {
        let sentences = makeSentences([
            "Mum, it's the wrong parcel.",
            "Merry Christmas, Mum.",
            "Merry Christmas, Mum.",
            "Thank you."
        ])

        // Pre-populate glossary so indices 1 and 2 are skipped, leaving a gap (0, 3) in the API batch
        let initialGlossary = ["Merry Christmas, Mum.": "Frohe Weihnachten, Mama."]
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: initialGlossary,
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")

            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, OpenAiTranslator.selectedModel)
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let systemContent = try XCTUnwrap(messages.first?["content"] as? String)
            XCTAssertTrue(systemContent.contains("English"))
            XCTAssertTrue(systemContent.contains("German"))
            let responseFormat = try XCTUnwrap(json["response_format"] as? [String: Any])
            XCTAssertEqual(responseFormat["type"] as? String, "json_schema")
            let jsonSchema = try XCTUnwrap(responseFormat["json_schema"] as? [String: Any])
            XCTAssertEqual(jsonSchema["strict"] as? Bool, true)

            // Return out-of-order items to verify matching by index
            let content = """
            {"translations":[{"index":3,"text":"Danke."},{"index":0,"text":"Mama, es ist das falsche Paket."}]}
            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        let (translated, charCount) = try await translator.translate(sentences: sentences)
        XCTAssertEqual(translated.map { $0.text }, [
            "Mama, es ist das falsche Paket.",
            "Frohe Weihnachten, Mama.",
            "Frohe Weihnachten, Mama.",
            "Danke."
        ])
        XCTAssertEqual(charCount, "Mum, it's the wrong parcel.".count + "Thank you.".count)
    }

    func testCustomModelAndBatchContextOverlap() async throws {
        let sentences = makeSentences([
            "Hello, Mum.",
            "How are you?",
            "I'm fine.",
            "Thank you."
        ])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            model: "gpt-4.1",
            maxTranslationsPerRequest: 2,
            urlSession: mockSession
        )

        var requestCount = 0
        MockURLProtocol.requestHandler = { request in
            requestCount += 1
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, "gpt-4.1")

            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let userContent = try XCTUnwrap(messages.last?["content"] as? String)
            let userJson = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(userContent.utf8)) as? [String: Any])

            let content: String
            if requestCount == 1 {
                XCTAssertNil(userJson["previous_context"])
                content = #"{"translations":[{"index":0,"text":"Hallo, Mama."},{"index":1,"text":"Wie geht es dir?"}]}"#
            } else {
                let previousContext = try XCTUnwrap(userJson["previous_context"] as? [[String: String]])
                XCTAssertEqual(previousContext.count, 2)
                XCTAssertEqual(previousContext[0]["source"], "Hello, Mum.")
                XCTAssertEqual(previousContext[0]["translation"], "Hallo, Mama.")
                XCTAssertEqual(previousContext[1]["source"], "How are you?")
                XCTAssertEqual(previousContext[1]["translation"], "Wie geht es dir?")
                content = #"{"translations":[{"index":2,"text":"Mir geht es gut."},{"index":3,"text":"Danke."}]}"#
            }

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        let (translated, _) = try await translator.translate(sentences: sentences)
        XCTAssertEqual(requestCount, 2)
        XCTAssertEqual(translated.map { $0.text }, [
            "Hallo, Mama.",
            "Wie geht es dir?",
            "Mir geht es gut.",
            "Danke."
        ])
    }

    func testTranslateThrowsWhenResponseOmitsBatchItem() async throws {
        let sentences = makeSentences([
            "Merry Christmas, Mum.",
            "Thank you."
        ])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            // Missing index 1
            let content = #"{"translations":[{"index":0,"text":"Frohe Weihnachten, Mama."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        do {
            _ = try await translator.translate(sentences: sentences)
            XCTFail("Expected TranslatorError.translationIssue when response omits a batch item")
        } catch TranslatorError.translationIssue {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTranslateThrowsInvalidHTTPStatusOnFailure() async throws {
        let sentences = makeSentences(["Thank you."])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "bad-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            let errorData = Data(#"{"error":{"message":"Incorrect API key provided"}}"#.utf8)
            return (response, errorData)
        }

        do {
            _ = try await translator.translate(sentences: sentences)
            XCTFail("Expected TranslatorError.invalidHTTPStatus(401)")
        } catch TranslatorError.invalidHTTPStatus(let status, let message) {
            XCTAssertEqual(status, 401)
            XCTAssertEqual(message, "Incorrect API key provided")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSettingsViewIsProvided() {
        XCTAssertNotNil(OpenAiTranslator.settingsView)
    }

    func testFetchAvailableModelsFiltersNonChatModels() async throws {
        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = """
            {
              "data": [
                {"id": "gpt-6.3-mini"},
                {"id": "gpt-4o-mini"},
                {"id": "o4-mini"},
                {"id": "whisper-1"},
                {"id": "tts-1"},
                {"id": "dall-e-3"},
                {"id": "text-embedding-3-small"},
                {"id": "gpt-4o-realtime-preview"}
              ]
            }
            """
            return (response, Data(body.utf8))
        }

        let models = try await OpenAiTranslator.fetchAvailableModels(apiKey: "test-key", urlSession: mockSession)
        XCTAssertTrue(models.contains("gpt-6.3-mini"))
        XCTAssertTrue(models.contains("gpt-4o-mini"))
        XCTAssertTrue(models.contains("o4-mini"))
        XCTAssertFalse(models.contains("whisper-1"))
        XCTAssertFalse(models.contains("tts-1"))
        XCTAssertFalse(models.contains("dall-e-3"))
        XCTAssertFalse(models.contains("text-embedding-3-small"))
        XCTAssertFalse(models.contains("gpt-4o-realtime-preview"))
    }

    func testUsageAccumulatesAcrossBatchesAndCalculatesCostForKnownModels() async throws {
        let sentences = makeSentences([
            "Hello.",
            "World.",
            "Foo.",
            "Bar."
        ])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            model: "gpt-4o-mini",
            maxTranslationsPerRequest: 2,
            urlSession: mockSession
        )

        var callCount = 0
        MockURLProtocol.requestHandler = { request in
            callCount += 1
            let content = callCount == 1
                ? #"{"translations":[{"index":0,"text":"Hallo."},{"index":1,"text":"Welt."}]}"#
                : #"{"translations":[{"index":2,"text":"Foo."},{"index":3,"text":"Bar."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content, promptTokens: 500, completionTokens: 100))
        }

        _ = try await translator.translate(sentences: sentences)
        let usage = try XCTUnwrap(translator.lastTranslationUsage)
        XCTAssertEqual(usage.promptTokens, 1000)
        XCTAssertEqual(usage.completionTokens, 200)
        XCTAssertEqual(usage.totalTokens, 1200)
        // gpt-4o-mini: $0.15 / 1M in + $0.60 / 1M out => 0.00015 + 0.00012 = 0.00027
        let cost = try XCTUnwrap(usage.estimatedCostUSD)
        XCTAssertEqual(cost, 0.00027, accuracy: 1e-8)
    }

    func testEstimateUsageExcludesGlossaryEntries() {
        let sentences = makeSentences([
            "Mum, it's the wrong parcel.",
            "Merry Christmas, Mum."
        ])
        let glossary = ["Merry Christmas, Mum.": "Frohe Weihnachten, Mama."]
        let estimate = OpenAiTranslator.estimateUsage(
            for: sentences,
            glossary: glossary,
            sourceLanguage: "en",
            targetLanguage: "de"
        )
        XCTAssertNotNil(estimate)
        XCTAssertGreaterThan(estimate?.promptTokens ?? 0, 0)
        XCTAssertGreaterThan(estimate?.completionTokens ?? 0, 0)
    }

    func testSystemPromptIncludesTranslationContextWhenSet() async throws {
        XCTAssertTrue(OpenAiTranslator.supportsTranslationContext)
        XCTAssertTrue(OpenAiTranslator.supportsAutoContextDetection)

        let sentences = makeSentences(["Hello, Mum."])
        let progress = Progress(totalUnitCount: 1)
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )
        translator.translationContext = "1970s British comedy-drama"

        var capturedSystemContent: String?
        MockURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            capturedSystemContent = messages.first?["content"] as? String

            let content = #"{"translations":[{"index":0,"text":"Hallo, Mama."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        let batch = [TranslationRequest(index: 0, sentence: sentences[0], originalCharacterCount: sentences[0].text.count)]
        _ = try await translator.translate(batch: batch)

        let systemContent = try XCTUnwrap(capturedSystemContent)
        XCTAssertTrue(systemContent.contains("Film / Scene Context:"))
        XCTAssertTrue(systemContent.contains("1970s British comedy-drama"))
    }

    func testSystemPromptOmitsContextWhenWhitespaceOnly() async throws {
        let sentences = makeSentences(["Hello, Mum."])
        let progress = Progress(totalUnitCount: 1)
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )
        translator.translationContext = "   \n "

        var capturedSystemContent: String?
        MockURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            capturedSystemContent = messages.first?["content"] as? String

            let content = #"{"translations":[{"index":0,"text":"Hallo, Mama."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        let batch = [TranslationRequest(index: 0, sentence: sentences[0], originalCharacterCount: sentences[0].text.count)]
        _ = try await translator.translate(batch: batch)

        let systemContent = try XCTUnwrap(capturedSystemContent)
        XCTAssertFalse(systemContent.contains("Film / Scene Context"))
    }

    func testDetectTranslationContextReturnsTrimmedSummaryAndTracksUsage() async throws {
        let progress = Progress(totalUnitCount: 1)
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertNil(json["response_format"])
            let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
            let userContent = try XCTUnwrap(messages.last?["content"] as? String)
            XCTAssertTrue(userContent.contains("Fawlty.Towers.S01E01"))
            XCTAssertTrue(userContent.contains("Good morning, Mr. Fawlty."))

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIResponseData(
                content: "  A witty 1970s British sitcom about an eccentric hotelier. \n ",
                promptTokens: 120,
                completionTokens: 25
            ))
        }

        let summary = try await translator.detectTranslationContext(
            filename: "Fawlty.Towers.S01E01",
            sampleLines: ["Good morning, Mr. Fawlty."]
        )
        XCTAssertEqual(summary, "A witty 1970s British sitcom about an eccentric hotelier.")

        let usage = try XCTUnwrap(translator.lastTranslationUsage)
        XCTAssertEqual(usage.promptTokens, 120)
        XCTAssertEqual(usage.completionTokens, 25)
    }

    func testVerifyLanguagePairSupportAcceptsSupportedAndRejectsUnsupported() async throws {
        XCTAssertTrue(OpenAiTranslator.supportsFallbackSourceLanguages)
        XCTAssertEqual(OpenAiTranslator.modelIdentifierForSupportCache, OpenAiTranslator.selectedModel)

        let progress = Progress(totalUnitCount: 1)
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "es",
            targetLanguage: "en",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let responseFormat = try XCTUnwrap(json["response_format"] as? [String: Any])
            XCTAssertEqual(responseFormat["type"] as? String, "json_object")

            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIResponseData(content: #"{"supported": true}"#))
        }

        try await translator.verifyLanguagePairSupport(
            sourceLanguageDisplayName: "Spanish",
            targetLanguageDisplayName: "English"
        )

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIResponseData(content: #"{"supported": false, "reason": "Unsupported"}"#))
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
            XCTAssertEqual(serviceName, OpenAiTranslator.displayName)
            XCTAssertEqual(reason, "Unsupported")
        }
    }

    func testChatCompletionUsesExtendedTimeout() async throws {
        XCTAssertGreaterThanOrEqual(OpenAiTranslator.defaultUrlSession.configuration.timeoutIntervalForRequest, 600)
        XCTAssertGreaterThanOrEqual(OpenAiTranslator.defaultUrlSession.configuration.timeoutIntervalForResource, 1200)

        var capturedTimeout: TimeInterval?
        MockURLProtocol.requestHandler = { request in
            capturedTimeout = request.timeoutInterval
            let content = #"{"translations":[{"index":0,"text":"Hallo."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            urlSession: mockSession
        )
        _ = try await translator.translate(sentences: makeSentences(["Hello."]))

        XCTAssertEqual(capturedTimeout, 600)
    }

    func testTranslateDoesNotDoubleCountIncrementalProgress() async throws {
        let sentences = makeSentences(["One.", "Two."])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            let content = #"{"translations":[{"index":0,"text":"Eins."},{"index":1,"text":"Zwei."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        _ = try await translator.translate(sentences: sentences)
        XCTAssertEqual(progress.completedUnitCount, Int64(sentences.count))
    }

    func testTranslateStreamsProgressIncrementallyAndTracksUsage() async throws {
        let sentences = makeSentences([
            "Hello {world}.",
            "Check \"index\": 99 inside text.",
            "Goodbye."
        ])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        var observedCounts: [Int64] = []
        let observation = progress.observe(\.completedUnitCount, options: [.new]) { _, change in
            if let value = change.newValue {
                observedCounts.append(value)
            }
        }
        defer { observation.invalidate() }

        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            model: "gpt-4o-mini",
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            let bodyData = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(json["stream"] as? Bool, true)
            let streamOptions = try XCTUnwrap(json["stream_options"] as? [String: Any])
            XCTAssertEqual(streamOptions["include_usage"] as? Bool, true)

            let chunks = [
                #"{"translations":[{"index":0,"text":"Hallo {Welt}."}"#,
                #",{"index":1,"text":"Prüfe \"index\": 99 im Text."}"#,
                #",{"index":2,"text":"Tschüss."}]}"#
            ]
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(chunks: chunks, promptTokens: 250, completionTokens: 80))
        }

        let (translated, _) = try await translator.translate(sentences: sentences)
        XCTAssertEqual(translated.map(\.text), [
            "Hallo {Welt}.",
            "Prüfe \"index\": 99 im Text.",
            "Tschüss."
        ])
        XCTAssertEqual(progress.completedUnitCount, 3)
        XCTAssertTrue(observedCounts.contains(1))
        XCTAssertTrue(observedCounts.contains(2))
        XCTAssertTrue(observedCounts.contains(3))
        XCTAssertFalse(observedCounts.contains(where: { $0 > 3 }))
        XCTAssertEqual(translator.lastTranslationUsage?.promptTokens, 250)
        XCTAssertEqual(translator.lastTranslationUsage?.completionTokens, 80)
    }

    func testTranslateStreamingThrowsInvalidHTTPStatusOnFailure() async throws {
        let sentences = makeSentences(["Thank you."])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            let errorData = Data(#"{"error":{"message":"Rate limit reached"}}"#.utf8)
            return (response, errorData)
        }

        do {
            _ = try await translator.translate(sentences: sentences)
            XCTFail("Expected TranslatorError.invalidHTTPStatus(429)")
        } catch TranslatorError.invalidHTTPStatus(let status, let message) {
            XCTAssertEqual(status, 429)
            XCTAssertEqual(message, "Rate limit reached")
        }
    }

    func testTranslateStreamingRespectsCancellation() async throws {
        let sentences = makeSentences(["One.", "Two."])
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = try OpenAiTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: progress,
            urlSession: mockSession
        )

        MockURLProtocol.requestHandler = { request in
            progress.cancel()
            let content = #"{"translations":[{"index":0,"text":"Eins."},{"index":1,"text":"Zwei."}]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try self.makeOpenAIStreamData(content: content))
        }

        do {
            _ = try await translator.translate(sentences: sentences)
            XCTFail("Expected TranslatorError.translationCancelled")
        } catch TranslatorError.translationCancelled {
            // Expected
        }
    }
}
