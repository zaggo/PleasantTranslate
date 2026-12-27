//
//  GoogleTranslatorTests.swift
//  PleasantTranslateTests
//

import XCTest
@testable import PleasantTranslate

private final class MockGoogleURLProtocol: URLProtocol {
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

final class GoogleTranslatorTests: XCTestCase {
    private var mockSession: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGoogleURLProtocol.self]
        mockSession = URLSession(configuration: config)
    }

    override func tearDown() {
        MockGoogleURLProtocol.requestHandler = nil
        mockSession = nil
        super.tearDown()
    }

    func testFetchSupportedSourceLanguagesDecodesAndCaches() async throws {
        var callCount = 0
        var capturedURL: URL?
        var capturedMethod: String?
        var capturedApiKeyHeader: String?

        MockGoogleURLProtocol.requestHandler = { request in
            callCount += 1
            capturedURL = request.url
            capturedMethod = request.httpMethod
            capturedApiKeyHeader = request.value(forHTTPHeaderField: "X-goog-api-key")

            let data = try JSONSerialization.data(withJSONObject: [
                "data": [
                    "languages": [
                        ["language": "EN"],
                        ["language": "ES"],
                        ["language": "zh-CN"]
                    ]
                ]
            ])
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
        }

        let apiKey = "test-google-key-\(UUID().uuidString)"
        let first = try await GoogleTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)

        XCTAssertTrue(GoogleTranslator.supportsFallbackSourceLanguages)
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(capturedMethod, "GET")
        XCTAssertEqual(capturedURL?.absoluteString, "https://translation.googleapis.com/language/translate/v2/languages")
        XCTAssertEqual(capturedApiKeyHeader, apiKey)
        XCTAssertEqual(first, Set(["en", "es", "zh-cn"]))

        MockGoogleURLProtocol.requestHandler = { _ in
            XCTFail("Expected repeat call with same API key to hit SourceLanguageSupportCache")
            throw URLError(.cancelled)
        }

        let second = try await GoogleTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)
        XCTAssertEqual(second, Set(["en", "es", "zh-cn"]))
        XCTAssertEqual(callCount, 1)
    }

    func testFetchSupportedSourceLanguagesThrowsOnNon2xxStatus() async throws {
        MockGoogleURLProtocol.requestHandler = { request in
            let data = Data("{\"error\":{\"message\":\"API key not valid\"}}".utf8)
            return (HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!, data)
        }

        let apiKey = "test-google-error-key-\(UUID().uuidString)"
        do {
            _ = try await GoogleTranslator.fetchSupportedSourceLanguages(apiKey: apiKey, urlSession: mockSession)
            XCTFail("Expected TranslatorError.invalidHTTPStatus")
        } catch TranslatorError.invalidHTTPStatus(let statusCode, _) {
            XCTAssertEqual(statusCode, 403)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
