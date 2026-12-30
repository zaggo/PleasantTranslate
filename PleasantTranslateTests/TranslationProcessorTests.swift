//
//  TranslationProcessorTests.swift
//  PleasantTranslateTests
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
@testable import PleasantTranslate

final class TranslationProcessorTests: XCTestCase {
    private var previousLatencyMs: Any?

    override func setUp() {
        super.setUp()
        previousLatencyMs = UserDefaults.standard.object(forKey: TestTranslator.latencyDefaultsKey)
        TestTranslator.defaultLatencyMs = 0
    }

    override func tearDown() {
        if let previousLatencyMs {
            UserDefaults.standard.set(previousLatencyMs, forKey: TestTranslator.latencyDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: TestTranslator.latencyDefaultsKey)
        }
        super.tearDown()
    }

    private func makeDocument(
        targetLanguage: any TargetLanguageHandler.Type = JapaneseTargetLanguageHandler.self,
        secondaryTargetLanguage: SecondaryTargetLanguage = .none
    ) -> PleasantTranslateDocument {
        let document = PleasantTranslateDocument()
        document.translationService = TestTranslator.self
        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = targetLanguage
        document.secondaryTargetLanguage = secondaryTargetLanguage
        return document
    }

    private func makeSampleSentences() -> [Sentence] {
        [
            Sentence(text: "Hello world.", extras: [], sources: []),
            Sentence(text: "How are you?", extras: [], sources: [])
        ]
    }

    func testSingleLanguageTranslationProducesTranslationOutputWithoutSecondary() async throws {
        let document = makeDocument(
            targetLanguage: JapaneseTargetLanguageHandler.self,
            secondaryTargetLanguage: .none
        )
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSampleSentences()

        let result = await processor.process(input: sentences)

        switch result {
        case .success(let value):
            let output = try XCTUnwrap(value as? TranslationOutput)
            XCTAssertEqual(output.original.count, sentences.count)
            XCTAssertEqual(output.primary.count, sentences.count)
            XCTAssertNil(output.secondary)
            XCTAssertEqual(output.primaryLanguageCode, "ja")
            XCTAssertNil(output.secondaryLanguageCode)
            XCTAssertNotNil(processor.glossariesByTarget["ja"])
            XCTAssertEqual(processor.glossariesByTarget["ja"]?.count, sentences.count)
            XCTAssertEqual(processor.glossary, processor.glossariesByTarget["ja"])
        case .failure(let error):
            XCTFail("Expected TranslationProcessor.process to succeed, got \(error)")
        }
    }

    func testDualLanguageTranslationRunsSequentiallyAndKeepsSeparateGlossaries() async throws {
        let document = makeDocument(
            targetLanguage: JapaneseTargetLanguageHandler.self,
            secondaryTargetLanguage: .target(GermanTargetLanguageHandler.self)
        )
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSampleSentences()

        let result = await processor.process(input: sentences)

        switch result {
        case .success(let value):
            let output = try XCTUnwrap(value as? TranslationOutput)
            XCTAssertEqual(output.primary.count, sentences.count)
            XCTAssertEqual(output.secondary?.count, sentences.count)
            XCTAssertEqual(output.primaryLanguageCode, "ja")
            XCTAssertEqual(output.secondaryLanguageCode, "de")
            XCTAssertNotNil(processor.glossariesByTarget["ja"])
            XCTAssertNotNil(processor.glossariesByTarget["de"])
            XCTAssertEqual(processor.glossariesByTarget["ja"]?.count, sentences.count)
            XCTAssertEqual(processor.glossariesByTarget["de"]?.count, sentences.count)
        case .failure(let error):
            XCTFail("Expected dual-language TranslationProcessor.process to succeed, got \(error)")
        }
    }

    @MainActor
    func testClearingSecondaryGlossaryPreservesPrimaryGlossary() async throws {
        let document = makeDocument(
            targetLanguage: JapaneseTargetLanguageHandler.self,
            secondaryTargetLanguage: .target(GermanTargetLanguageHandler.self)
        )
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSampleSentences()

        let result = await processor.process(input: sentences)
        if case .failure(let error) = result {
            XCTFail("Expected TranslationProcessor.process to succeed, got \(error)")
            return
        }

        XCTAssertNotNil(processor.glossariesByTarget["ja"])
        XCTAssertNotNil(processor.glossariesByTarget["de"])

        processor.clearGlossary(for: "de")

        XCTAssertNil(processor.glossariesByTarget["de"])
        XCTAssertNotNil(processor.glossariesByTarget["ja"])
        XCTAssertEqual(processor.glossariesByTarget["ja"]?.count, sentences.count)
    }

    @MainActor
    func testTogglingNoneAndSourceDoesNotResetCachedTranslation() async {
        let document = makeDocument(
            targetLanguage: JapaneseTargetLanguageHandler.self,
            secondaryTargetLanguage: .none
        )
        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSampleSentences()

        await processor.processAndCacheResultsForUnitTest(input: sentences)
        XCTAssertNotNil(processor.cachedResult)

        document.secondaryTargetLanguage = .source
        // Allow Combine pipeline to settle on main run loop
        await Task.yield()
        XCTAssertNotNil(processor.cachedResult)

        document.secondaryTargetLanguage = .none
        await Task.yield()
        XCTAssertNotNil(processor.cachedResult)
    }
}
