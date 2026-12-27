//
//  DeeplTranslatorTests.swift
//  PleasantTranslateTests
//

import XCTest
@testable import PleasantTranslate

private final class MockDeeplURLProtocol: URLProtocol {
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

final class DeeplTranslatorTests: XCTestCase {
    private var mockSession: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockDeeplURLProtocol.self]
        mockSession = URLSession(configuration: config)
    }

    override func tearDown() {
        MockDeeplURLProtocol.requestHandler = nil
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

    func testFreeVsProEndpointSelection() async throws {
        var capturedURLs: [String] = []
        MockDeeplURLProtocol.requestHandler = { request in
            capturedURLs.append(request.url?.absoluteString ?? "")
            let data = try JSONSerialization.data(withJSONObject: [
                "translations": [["text": "Hallo."]]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let freeTranslator = try DeeplTranslator(
            apiKey: "abc-123:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            urlSession: mockSession
        )
        _ = try await freeTranslator.translate(sentences: makeSentences(["Hello."]))

        let proTranslator = try DeeplTranslator(
            apiKey: "abc-123-pro",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            urlSession: mockSession
        )
        _ = try await proTranslator.translate(sentences: makeSentences(["Hello."]))

        XCTAssertEqual(capturedURLs, [
            "https://api-free.deepl.com/v2/translate",
            "https://api.deepl.com/v2/translate"
        ])
    }

    func testModelTypeFormalityStyleIdAndSequentialContext() async throws {
        var capturedBodies: [[String: Any]] = []
        MockDeeplURLProtocol.requestHandler = { request in
            let data = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            capturedBodies.append(json)

            let texts = json["text"] as? [String] ?? []
            let reply = texts.first == "Hello." ? "Hallo." : "Wie geht's?"
            let resp = try JSONSerialization.data(withJSONObject: [
                "translations": [["text": reply, "model_type_used": "quality_optimized", "billed_characters": 10]]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
        }

        let translator = try DeeplTranslator(
            apiKey: "key:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 2),
            modelType: .qualityOptimized,
            formality: .preferLess,
            styleId: "  style-abc-123  ",
            maxTranslationsPerRequest: 1,
            urlSession: mockSession
        )

        let (translated, _) = try await translator.translate(sentences: makeSentences(["Hello.", "How are you?"]))
        XCTAssertEqual(translated.map(\.text), ["Hallo.", "Wie geht's?"])
        XCTAssertEqual(capturedBodies.count, 2)

        XCTAssertEqual(capturedBodies[0]["model_type"] as? String, "quality_optimized")
        XCTAssertEqual(capturedBodies[0]["formality"] as? String, "prefer_less")
        XCTAssertEqual(capturedBodies[0]["style_id"] as? String, "style-abc-123")
        XCTAssertNil(capturedBodies[0]["context"])

        XCTAssertEqual(capturedBodies[1]["context"] as? String, "Hello.")
    }

    func testEmptyStyleIdAndDefaultOptionsAreOmitted() async throws {
        var capturedBody: [String: Any]?
        MockDeeplURLProtocol.requestHandler = { request in
            let data = try XCTUnwrap(self.requestBodyData(from: request))
            capturedBody = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let resp = try JSONSerialization.data(withJSONObject: [
                "translations": [["text": "Hallo."]]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
        }

        let translator = try DeeplTranslator(
            apiKey: "key:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            modelType: .apiDefault,
            formality: .apiDefault,
            styleId: "   ",
            urlSession: mockSession
        )
        _ = try await translator.translate(sentences: makeSentences(["Hello."]))

        XCTAssertNil(capturedBody?["model_type"])
        XCTAssertNil(capturedBody?["formality"])
        XCTAssertNil(capturedBody?["style_id"])
    }

    func testErrorMessageIsDecodedFromDeepLErrorResponse() async throws {
        MockDeeplURLProtocol.requestHandler = { request in
            let resp = try JSONSerialization.data(withJSONObject: [
                "message": "Quota for this billing period has been exceeded."
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 456, httpVersion: nil, headerFields: nil)!, resp)
        }

        let translator = try DeeplTranslator(
            apiKey: "key:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            urlSession: mockSession
        )

        do {
            _ = try await translator.translate(sentences: makeSentences(["Hello."]))
            XCTFail("Expected invalidHTTPStatus")
        } catch let error as TranslatorError {
            guard case .invalidHTTPStatus(let status, let msg) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(status, 456)
            XCTAssertEqual(msg, "Quota for this billing period has been exceeded.")
        }
    }

    func testSettingsViewIsNonNil() {
        XCTAssertNotNil(DeeplTranslator.settingsView)
    }

    func testDeeplCapabilities() {
        XCTAssertTrue(DeeplTranslator.supportsTranslationContext)
        XCTAssertFalse(DeeplTranslator.supportsAutoContextDetection)
    }

    func testTranslatePrependsTranslationContextBeforeRecentContext() async throws {
        var capturedBodies: [[String: Any]] = []
        MockDeeplURLProtocol.requestHandler = { request in
            let data = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            capturedBodies.append(json)

            let texts = json["text"] as? [String] ?? []
            let reply = texts.first == "Hello." ? "Hallo." : "Wie geht's?"
            let resp = try JSONSerialization.data(withJSONObject: [
                "translations": [["text": reply]]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
        }

        let translator = try DeeplTranslator(
            apiKey: "key:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 2),
            maxTranslationsPerRequest: 1,
            urlSession: mockSession
        )
        translator.translationContext = "Comedy sitcom"

        _ = try await translator.translate(sentences: makeSentences(["Hello.", "How are you?"]))

        XCTAssertEqual(capturedBodies.count, 2)
        XCTAssertEqual(capturedBodies[0]["context"] as? String, "Comedy sitcom")
        XCTAssertEqual(capturedBodies[1]["context"] as? String, "Comedy sitcom\nHello.")
    }

    func testTranslateOmitsContextWhenWhitespaceOnly() async throws {
        var capturedBody: [String: Any]?
        MockDeeplURLProtocol.requestHandler = { request in
            let data = try XCTUnwrap(self.requestBodyData(from: request))
            capturedBody = try JSONSerialization.jsonObject(with: data) as? [String: Any]

            let resp = try JSONSerialization.data(withJSONObject: [
                "translations": [["text": "Hallo."]]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, resp)
        }

        let translator = try DeeplTranslator(
            apiKey: "key:fx",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 1),
            maxTranslationsPerRequest: 10,
            urlSession: mockSession
        )
        translator.translationContext = "  \n\t "

        _ = try await translator.translate(sentences: makeSentences(["Hello."]))

        XCTAssertNil(capturedBody?["context"])
    }

    func testFetchSupportedSourceLanguagesDecodesDeeplLanguages() async throws {
        var capturedURL: URL?
        var capturedMethod: String?
        var capturedAuth: String?

        MockDeeplURLProtocol.requestHandler = { request in
            capturedURL = request.url
            capturedMethod = request.httpMethod
            capturedAuth = request.value(forHTTPHeaderField: "Authorization")

            let data = try JSONSerialization.data(withJSONObject: [
                ["language": "DE", "name": "German"],
                ["language": "ES", "name": "Spanish"]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let apiKey = "test-deepl-key-\(UUID().uuidString):fx"
        let languages = try await DeeplTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)

        XCTAssertEqual(capturedMethod, "GET")
        XCTAssertEqual(capturedURL?.absoluteString, "https://api-free.deepl.com/v2/languages?type=source")
        XCTAssertEqual(capturedAuth, "DeepL-Auth-Key \(apiKey)")
        XCTAssertEqual(languages, Set(["de", "es"]))
        XCTAssertFalse(OpenAiTranslator.supportsFallbackSourceLanguages)
        XCTAssertFalse(GeminiTranslator.supportsFallbackSourceLanguages)

        MockDeeplURLProtocol.requestHandler = { _ in
            XCTFail("Expected repeat call with same API key to hit SourceLanguageSupportCache")
            throw URLError(.cancelled)
        }
        let cachedLanguages = try await DeeplTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)
        XCTAssertEqual(cachedLanguages, Set(["de", "es"]))
    }

    func testFetchSupportedSourceLanguagesUsesProEndpointForNonFxKey() async throws {
        var capturedURL: URL?

        MockDeeplURLProtocol.requestHandler = { request in
            capturedURL = request.url
            let data = try JSONSerialization.data(withJSONObject: [
                ["language": "FR", "name": "French"]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let apiKey = "test-deepl-pro-key-\(UUID().uuidString)"
        let languages = try await DeeplTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)

        XCTAssertEqual(capturedURL?.absoluteString, "https://api.deepl.com/v2/languages?type=source")
        XCTAssertEqual(languages, Set(["fr"]))
    }

    func testFetchSupportedSourceLanguagesThrowsInvalidHTTPStatusWithDecodedMessage() async throws {
        MockDeeplURLProtocol.requestHandler = { request in
            let data = try JSONSerialization.data(withJSONObject: [
                "message": "Invalid DeepL auth key"
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!, data)
        }

        let apiKey = "test-deepl-error-key-\(UUID().uuidString):fx"
        do {
            _ = try await DeeplTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)
            XCTFail("Expected TranslatorError.invalidHTTPStatus")
        } catch TranslatorError.invalidHTTPStatus(let statusCode, let message) {
            XCTAssertEqual(statusCode, 403)
            XCTAssertEqual(message, "Invalid DeepL auth key")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
