//
//  TranslatorTagHandlingTests.swift
//  PleasantTranslateTests
//

import XCTest
import SwiftUI
import os
@testable import PleasantTranslate

private final class MockTagHandlingURLProtocol: URLProtocol {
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

private final class MockPlainTextTranslator: Translator {
    static var displayName: String { "MockPlainText" }
    static var identifier: TranslatorIdentifier { "mock_plain_text" }
    static var needsApiKey: Bool { false }

    var glossary: [String: String]
    let progress: Progress
    let maxTranslationsPerRequest = 50
    let executeParallelRequests = false
    lazy var logger = Logger(subsystem: "com.pleasantsoftware.PleasantTranslateTests", category: "MockPlainTextTranslator")

    var capturedBatchTexts: [String] = []
    var capturedOriginalCounts: [Int] = []
    var batchCallCount = 0

    required init(apiKey: String,
                  sourceLanguage: String,
                  targetLanguage: String,
                  glossary: [String: String],
                  progress: Progress) throws {
        self.glossary = glossary
        self.progress = progress
    }

    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        batchCallCount += 1
        capturedBatchTexts.append(contentsOf: batch.map { $0.sentence.text })
        capturedOriginalCounts.append(contentsOf: batch.map { $0.originalCharacterCount })
        return batch.map { req in
            TranslationRequest(
                index: req.index,
                sentence: req.sentence.translate(with: "DE:\(req.sentence.text)"),
                originalCharacterCount: req.originalCharacterCount
            )
        }
    }
}

final class TranslatorTagHandlingTests: XCTestCase {
    private var mockSession: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTagHandlingURLProtocol.self]
        mockSession = URLSession(configuration: config)
    }

    override func tearDown() {
        MockTagHandlingURLProtocol.requestHandler = nil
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

    func testCapabilityFlags() {
        XCTAssertTrue(DeeplTranslator.supportsInlineFormattingTags)
        XCTAssertTrue(GoogleTranslator.supportsInlineFormattingTags)
        XCTAssertTrue(OpenAiTranslator.supportsInlineFormattingTags)
        XCTAssertTrue(GeminiTranslator.supportsInlineFormattingTags)
        XCTAssertFalse(TestTranslator.supportsInlineFormattingTags)
    }

    func testDeeplSendsHtmlTagHandlingWhenTagsPresent() async throws {
        var capturedBodies: [[String: Any]] = []
        MockTagHandlingURLProtocol.requestHandler = { request in
            let data = try XCTUnwrap(self.requestBodyData(from: request))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            capturedBodies.append(json)

            let texts = json["text"] as? [String] ?? []
            let translations = texts.map { ["text": $0] }
            let resp = try JSONSerialization.data(withJSONObject: ["translations": translations])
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

        _ = try await translator.translate(sentences: makeSentences(["<i>Hello</i> world", "Plain text"]))

        XCTAssertEqual(capturedBodies.count, 2)
        XCTAssertEqual(capturedBodies[0]["tag_handling"] as? String, "html")
        XCTAssertNil(capturedBodies[1]["tag_handling"])
    }

    func testUnsupportedTranslatorStripsInlineTagsBeforeBatch() async throws {
        let translator = try MockPlainTextTranslator(
            apiKey: "",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress(totalUnitCount: 2)
        )

        let taggedInput = "<i>Hello</i> <b>world</b>"
        let (results, charCount) = try await translator.translate(sentences: makeSentences([taggedInput]))

        XCTAssertFalse(MockPlainTextTranslator.supportsInlineFormattingTags)
        XCTAssertEqual(translator.batchCallCount, 1)
        XCTAssertEqual(translator.capturedBatchTexts, ["Hello world"])
        XCTAssertEqual(translator.capturedOriginalCounts, [taggedInput.count])
        XCTAssertEqual(charCount, taggedInput.count)
        XCTAssertEqual(results.map(\.text), ["DE:Hello world"])
        XCTAssertEqual(translator.glossary[taggedInput], "DE:Hello world")

        // Second call with identical tagged text should hit glossary without calling translate(batch:)
        let (cachedResults, cachedCharCount) = try await translator.translate(sentences: makeSentences([taggedInput]))
        XCTAssertEqual(translator.batchCallCount, 1)
        XCTAssertEqual(cachedCharCount, 0)
        XCTAssertEqual(cachedResults.map(\.text), ["DE:Hello world"])
    }
}
