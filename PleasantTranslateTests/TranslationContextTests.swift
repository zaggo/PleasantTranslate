//
//  TranslationContextTests.swift
//  PleasantTranslateTests
//
//  Created by Eberhard Rensch on 27.12.26.
//
//  Copyright © 2026 Pleasant Software, Freiburg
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

import XCTest
import os
@testable import PleasantTranslate

private final class MockFailingAutoDetectTranslator: Translator {
    static let displayName = "Mock Failing Auto-Detect"
    static let identifier = "mockFailingAutoDetect"
    static let needsApiKey = false
    static let supportsTranslationContext = true
    static let supportsAutoContextDetection = true

    static var lastRecordedContext: String?
    static var detectCallCount = 0
    static var simulatedResult: String?

    var glossary: [String: String]
    let progress: Progress
    let logger = Logger(subsystem: "test", category: "Mock")
    let maxTranslationsPerRequest = 10
    let executeParallelRequests = false
    var translationContext: String? {
        didSet { Self.lastRecordedContext = translationContext }
    }

    init(apiKey: String,
         sourceLanguage: String,
         targetLanguage: String,
         glossary: [String: String],
         progress: Progress) throws {
        self.glossary = glossary
        self.progress = progress
        Self.lastRecordedContext = nil
    }

    func detectTranslationContext(filename: String?, sampleLines: [String]) async throws -> String {
        Self.detectCallCount += 1
        if let simulatedResult = Self.simulatedResult {
            return simulatedResult
        }
        throw NSError(domain: "TestError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Simulated detection failure"])
    }

    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        batch.map { request in
            TranslationRequest(
                index: request.index,
                sentence: request.sentence.translate(with: "Translated: \(request.sentence.text)"),
                originalCharacterCount: request.originalCharacterCount
            )
        }
    }
}

final class TranslationContextTests: XCTestCase {
    func testCleanedTitleHintStripsReleaseTagsAndLanguageCode() {
        let url = URL(fileURLWithPath: "/tmp/The.Office.US.S02E01.1080p.WEB-DL.x264.en.srt")
        XCTAssertEqual(TranslationContextHelper.cleanedTitleHint(from: url), "The Office US S02E01")
    }

    func testCleanedTitleHintHandlesNilAndSimpleFilename() {
        XCTAssertNil(TranslationContextHelper.cleanedTitleHint(from: nil))
        let url = URL(fileURLWithPath: "/tmp/Casablanca (1942).srt")
        XCTAssertEqual(TranslationContextHelper.cleanedTitleHint(from: url), "Casablanca (1942)")
        let twoLetterTitle = URL(fileURLWithPath: "/tmp/It.srt")
        XCTAssertEqual(TranslationContextHelper.cleanedTitleHint(from: twoLetterTitle), "It")
    }

    func testDetectionPromptOmitsEmptyMetadata() {
        let prompt = TranslationContextHelper.detectionPrompt(filename: "   ", sampleLines: ["", "  \n "])
        XCTAssertFalse(prompt.contains("Filename:"))
        XCTAssertFalse(prompt.contains("Opening lines:"))
    }

    func testGenreDescriptionsAreNonEmptyAndOffAutoCustomAreNil() {
        XCTAssertNil(TranslationContextMode.off.promptDescription)
        XCTAssertNil(TranslationContextMode.auto.promptDescription)
        XCTAssertNil(TranslationContextMode.custom.promptDescription)

        for mode in TranslationContextMode.allCases where mode.isGenrePreset {
            XCTAssertNotNil(mode.promptDescription, "Expected non-nil promptDescription for \(mode)")
            XCTAssertFalse(mode.promptDescription?.isEmpty ?? true, "Expected non-empty promptDescription for \(mode)")
        }
    }

    func testDefaultTranslatorCapabilitiesAreFalse() {
        XCTAssertFalse(GoogleTranslator.supportsTranslationContext)
        XCTAssertFalse(GoogleTranslator.supportsAutoContextDetection)
    }

    func testTranslationProcessorDecodesLegacyDataWithoutContextKeys() throws {
        let json = """
        {
            "isUIExpanded": false,
            "glossarySource": "en",
            "glossaryTarget": "de",
            "glossary": { "Hello": "Hallo" }
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let processor = try JSONDecoder().decode(TranslationProcessor.self, from: data)

        XCTAssertEqual(processor.contextMode, .off)
        XCTAssertEqual(processor.customContext, "")
        XCTAssertEqual(processor.detectedContext, "")
        XCTAssertEqual(processor.glossary, ["Hello": "Hallo"])
    }

    func testTranslationProcessorRoundTripsContextSettings() throws {
        let document = PleasantTranslateDocument()
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.contextMode = .custom
        processor.customContext = "Sci-fi"
        processor.detectedContext = "Detected context"

        let data = try JSONEncoder().encode(processor)
        let decoded = try JSONDecoder().decode(TranslationProcessor.self, from: data)

        XCTAssertEqual(decoded.contextMode, .custom)
        XCTAssertEqual(decoded.customContext, "Sci-fi")
        XCTAssertEqual(decoded.detectedContext, "Detected context")
    }

    func testResolveEffectiveContextHandlesAutoUnsupportedAndWhitespace() async throws {
        let document = PleasantTranslateDocument()
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let translator = try GoogleTranslator(
            apiKey: "test-key",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress()
        )
        let sentences = [Sentence(text: "Hello there.", extras: [], sources: [])]

        processor.contextMode = .off
        let offResult = await processor.resolveEffectiveContext(using: translator, sentences: sentences)
        XCTAssertNil(offResult)

        processor.contextMode = .custom
        processor.customContext = "   "
        let whitespaceResult = await processor.resolveEffectiveContext(using: translator, sentences: sentences)
        XCTAssertNil(whitespaceResult)

        processor.customContext = "  Film noir  "
        let customResult = await processor.resolveEffectiveContext(using: translator, sentences: sentences)
        XCTAssertEqual(customResult, "Film noir")

        processor.contextMode = .drama
        let dramaResult = await processor.resolveEffectiveContext(using: translator, sentences: sentences)
        XCTAssertEqual(dramaResult, TranslationContextMode.drama.promptDescription)

        processor.contextMode = .auto
        let autoUnsupportedResult = await processor.resolveEffectiveContext(using: translator, sentences: sentences)
        XCTAssertNil(autoUnsupportedResult)
    }

    func testAutoDetectionFailureDoesNotAbortTranslation() async {
        let document = PleasantTranslateDocument()
        let originalService = document.translationService
        defer { document.translationService = originalService }

        document.translationService = MockFailingAutoDetectTranslator.self
        MockFailingAutoDetectTranslator.detectCallCount = 0
        MockFailingAutoDetectTranslator.simulatedResult = nil
        MockFailingAutoDetectTranslator.lastRecordedContext = "non-nil-sentinel"

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.contextMode = .auto

        let sentences = [Sentence(text: "Hello world.", extras: [], sources: [])]
        let result = await processor.process(input: sentences)

        switch result {
        case .success(let output):
            guard let translationOutput = output as? TranslationOutput else {
                XCTFail("Unexpected output type")
                return
            }
            XCTAssertEqual(translationOutput.original.count, 1)
            XCTAssertEqual(translationOutput.primary.first?.text, "Translated: Hello world.")
        case .failure(let error):
            XCTFail("Expected translation to succeed despite auto-detection failure, got error: \(error)")
        }

        XCTAssertEqual(MockFailingAutoDetectTranslator.detectCallCount, 1)
        XCTAssertNil(MockFailingAutoDetectTranslator.lastRecordedContext)
    }

    func testResolveEffectiveContextUsesCachedDetectedContext() async throws {
        let document = PleasantTranslateDocument()
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.contextMode = .auto
        processor.detectedContext = "  1990s workplace comedy  "

        MockFailingAutoDetectTranslator.detectCallCount = 0
        MockFailingAutoDetectTranslator.simulatedResult = nil
        let translator = try MockFailingAutoDetectTranslator(
            apiKey: "",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress()
        )

        let resolved = await processor.resolveEffectiveContext(using: translator, sentences: [])
        XCTAssertEqual(resolved, "1990s workplace comedy")
        XCTAssertEqual(MockFailingAutoDetectTranslator.detectCallCount, 0)
    }

    @MainActor
    func testDetectContextNowPopulatesDetectedContext() async throws {
        let document = PleasantTranslateDocument()
        let originalService = document.translationService
        defer {
            document.translationService = originalService
            MockFailingAutoDetectTranslator.simulatedResult = nil
        }

        document.translationService = MockFailingAutoDetectTranslator.self
        MockFailingAutoDetectTranslator.detectCallCount = 0
        MockFailingAutoDetectTranslator.simulatedResult = "  British period drama, formal register.  "

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.contextMode = .auto
        processor.detectContextNow()

        for _ in 0..<50 where processor.isDetectingContext {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertFalse(processor.isDetectingContext)
        XCTAssertNil(processor.contextDetectionError)
        XCTAssertEqual(processor.detectedContext, "British period drama, formal register.")
        XCTAssertEqual(MockFailingAutoDetectTranslator.detectCallCount, 1)
    }

    @MainActor
    func testSwitchingSourceLanguageResetsGlossary() {
        let document = PleasantTranslateDocument()
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        let originalService = document.translationService
        defer {
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
            document.translationService = originalService
        }

        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = GermanTargetLanguageHandler.self
        document.translationService = GoogleTranslator.self

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.glossary = ["Hello": "Hallo"]

        document.sourceLanguage = FrenchSourceLanguageHandler()

        XCTAssertTrue(processor.glossary.isEmpty)
    }

    @MainActor
    func testSwitchingTargetLanguageResetsGlossary() {
        let document = PleasantTranslateDocument()
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        let originalService = document.translationService
        defer {
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
            document.translationService = originalService
        }

        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = GermanTargetLanguageHandler.self
        document.translationService = GoogleTranslator.self

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.glossary = ["Hello": "Hallo"]

        document.targetLanguage = EnglishTargetLanguageHandler.self

        XCTAssertTrue(processor.glossary.isEmpty)
    }

    @MainActor
    func testSwitchingTranslationServiceResetsGlossary() {
        let document = PleasantTranslateDocument()
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        let originalService = document.translationService
        defer {
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
            document.translationService = originalService
        }

        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = GermanTargetLanguageHandler.self
        document.translationService = GoogleTranslator.self

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        processor.glossary = ["Hello": "Hallo"]

        document.translationService = DeeplTranslator.self

        XCTAssertTrue(processor.glossary.isEmpty)
    }

    @MainActor
    func testDecodedTranslationProcessorPreservesGlossaryAndResetsOnSwitch() throws {
        let document = PleasantTranslateDocument()
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        let originalService = document.translationService
        defer {
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
            document.translationService = originalService
        }

        document.sourceLanguage = GermanSourceLanguageHandler()
        document.targetLanguage = EnglishTargetLanguageHandler.self
        document.translationService = GoogleTranslator.self

        let json = """
        {
            "isUIExpanded": false,
            "glossarySource": "de",
            "glossaryTarget": "en",
            "glossary": { "Hallo": "Hello" }
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let processor = try JSONDecoder().decode(TranslationProcessor.self, from: data)
        processor.initalSetup(inputProvider: nil, document: document)

        XCTAssertEqual(processor.glossary, ["Hallo": "Hello"])

        document.translationService = DeeplTranslator.self
        XCTAssertTrue(processor.glossary.isEmpty)
    }

    @MainActor
    func testImportingNewSourceFileResetsAutoDetectedContextAndRedetects() async throws {
        let document = PleasantTranslateDocument()
        let originalService = document.translationService
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        defer {
            document.translationService = originalService
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
            MockFailingAutoDetectTranslator.detectCallCount = 0
            MockFailingAutoDetectTranslator.simulatedResult = nil
        }

        document.translationService = MockFailingAutoDetectTranslator.self
        MockFailingAutoDetectTranslator.detectCallCount = 0
        MockFailingAutoDetectTranslator.simulatedResult = "Updated show context"

        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        let translationProcessor = try XCTUnwrap(document.processors.first(where: { $0 is TranslationProcessor }) as? TranslationProcessor)

        translationProcessor.contextMode = .auto
        translationProcessor.detectedContext = "Old movie context"
        translationProcessor.contextDetectionError = "Previous error"

        let tempUrl = FileManager.default.temporaryDirectory.appendingPathComponent("new-show-\(UUID().uuidString).srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nHello world.\n".write(to: tempUrl, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempUrl) }

        await document.importSourceFile(at: tempUrl)

        XCTAssertEqual(translationProcessor.detectedContext, "")
        XCTAssertNil(translationProcessor.contextDetectionError)

        let translator = try MockFailingAutoDetectTranslator(
            apiKey: "",
            sourceLanguage: "en",
            targetLanguage: "de",
            glossary: [:],
            progress: Progress()
        )
        let resolved = await translationProcessor.resolveEffectiveContext(
            using: translator,
            sentences: [Sentence(text: "Hello world.", extras: [], sources: [])]
        )

        XCTAssertEqual(resolved, "Updated show context")
        XCTAssertEqual(translationProcessor.detectedContext, "Updated show context")
        XCTAssertEqual(MockFailingAutoDetectTranslator.detectCallCount, 1)
        XCTAssertNotNil(importProcessor.sourceFileUrl)
    }

    @MainActor
    func testImportingNewSourceFileDoesNotResetContextWhenNotInAutoModeOrUnsupported() throws {
        let document = PleasantTranslateDocument()
        let originalService = document.translationService
        let originalSource = document.sourceLanguage
        let originalTarget = document.targetLanguage
        defer {
            document.translationService = originalService
            document.sourceLanguage = originalSource
            document.targetLanguage = originalTarget
        }

        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        let translationProcessor = try XCTUnwrap(document.processors.first(where: { $0 is TranslationProcessor }) as? TranslationProcessor)

        document.translationService = MockFailingAutoDetectTranslator.self
        translationProcessor.contextMode = .custom
        translationProcessor.customContext = "Keep custom context"
        translationProcessor.detectedContext = "Keep stale detected"

        let firstUrl = FileManager.default.temporaryDirectory.appendingPathComponent("first-\(UUID().uuidString).srt")
        importProcessor.resetSourceFileUrl(firstUrl)

        XCTAssertEqual(translationProcessor.customContext, "Keep custom context")
        XCTAssertEqual(translationProcessor.detectedContext, "Keep stale detected")

        document.translationService = GoogleTranslator.self
        translationProcessor.contextMode = .auto
        translationProcessor.detectedContext = "Keep when unsupported"

        let secondUrl = FileManager.default.temporaryDirectory.appendingPathComponent("second-\(UUID().uuidString).srt")
        importProcessor.resetSourceFileUrl(secondUrl)

        XCTAssertEqual(translationProcessor.detectedContext, "Keep when unsupported")
    }
}
