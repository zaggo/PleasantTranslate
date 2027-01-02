//
//  MergeProcessorTests.swift
//  PleasantTranslateTests
//
//  Created by Eberhard Rensch on 30.12.26.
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

final class MergeProcessorTests: XCTestCase {
    @MainActor
    func testMergeProcessorDoesNotConformToOptionalProcessor() throws {
        let document = PleasantTranslateDocument()
        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        XCTAssertFalse((mergeProcessor as Any) is OptionalProcessor)
    }

    @MainActor
    func testMergeDisabledReturnsPrimaryUnchanged() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .none

        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        XCTAssertFalse(mergeProcessor.isEnabled)

        let primary = [
            Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"]),
            Subtitle(id: "2", timecode: .sample, lines: ["さようなら"])
        ]
        let input = SplitTranslationsOutput(
            primary: primary,
            secondary: [Subtitle(id: "1", timecode: .sample, lines: ["Hallo"])],
            primaryLanguageCode: JapaneseTargetLanguageHandler.twoLetterCode,
            secondaryLanguageCode: GermanTargetLanguageHandler.twoLetterCode
        )

        let result = await mergeProcessor.process(input: input)
        let merged = try XCTUnwrap(try result.get() as? [Subtitle])
        XCTAssertEqual(merged, primary)
    }

    @MainActor
    func testMergeSourceModeAppendsOriginalLinesById() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .source

        let purgeCCProcessor = try XCTUnwrap(document.processors.first(where: { $0 is PurgeCCProcessor }) as? PurgeCCProcessor)
        purgeCCProcessor.isEnabled = false
        let originalSubtitles = [
            Subtitle(id: "1", timecode: .sample, lines: ["Hello"]),
            Subtitle(id: "3", timecode: .sample, lines: ["Unused"])
        ]
        await purgeCCProcessor.processAndCacheResultsForUnitTest(input: originalSubtitles)

        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        XCTAssertTrue(mergeProcessor.isEnabled)

        let primary = [
            Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"]),
            Subtitle(id: "2", timecode: .sample, lines: ["さようなら"])
        ]
        let input = SplitTranslationsOutput(
            primary: primary,
            secondary: nil,
            primaryLanguageCode: JapaneseTargetLanguageHandler.twoLetterCode,
            secondaryLanguageCode: nil
        )

        let result = await mergeProcessor.process(input: input)
        let merged = try XCTUnwrap(try result.get() as? [Subtitle])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].lines, ["こんにちは", "Hello"])
        XCTAssertEqual(merged[1].lines, ["さようなら"])
    }

    @MainActor
    func testMergeTargetModeAppendsSecondaryLinesById() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)

        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        XCTAssertTrue(mergeProcessor.isEnabled)

        let primary = [
            Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"]),
            Subtitle(id: "2", timecode: .sample, lines: ["さようなら"])
        ]
        let secondary = [
            Subtitle(id: "1", timecode: .sample, lines: ["Hallo"])
        ]
        let input = SplitTranslationsOutput(
            primary: primary,
            secondary: secondary,
            primaryLanguageCode: JapaneseTargetLanguageHandler.twoLetterCode,
            secondaryLanguageCode: GermanTargetLanguageHandler.twoLetterCode
        )

        let result = await mergeProcessor.process(input: input)
        let merged = try XCTUnwrap(try result.get() as? [Subtitle])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].lines, ["こんにちは", "Hallo"])
        XCTAssertEqual(merged[1].lines, ["さようなら"])
    }

    @MainActor
    func testMergeDisabledAcceptsSubtitleArrayFallback() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .none

        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        let subtitles = [
            Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"]),
            Subtitle(id: "2", timecode: .sample, lines: ["さようなら"])
        ]

        let result = await mergeProcessor.process(input: subtitles)
        let merged = try XCTUnwrap(try result.get() as? [Subtitle])
        XCTAssertEqual(merged, subtitles)
    }

    @MainActor
    func testMergeWrongInputFormatErrors() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)

        // [Subtitle] fallback is rejected when merge is enabled
        document.secondaryTargetLanguage = .source
        let arrayResult = await mergeProcessor.process(input: [Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"])])
        if case .failure(let error as ProcessorError) = arrayResult {
            XCTAssertEqual(error, .wrongInputFormat)
        } else {
            XCTFail("Expected ProcessorError.wrongInputFormat for [Subtitle] input when enabled")
        }

        // nil secondary in .target mode is rejected
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)
        let outputWithoutSecondary = SplitTranslationsOutput(
            primary: [Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"])],
            secondary: nil,
            primaryLanguageCode: JapaneseTargetLanguageHandler.twoLetterCode,
            secondaryLanguageCode: nil
        )
        let nilSecondaryResult = await mergeProcessor.process(input: outputWithoutSecondary)
        if case .failure(let error as ProcessorError) = nilSecondaryResult {
            XCTAssertEqual(error, .wrongInputFormat)
        } else {
            XCTFail("Expected ProcessorError.wrongInputFormat when secondary is nil in .target mode")
        }
    }

    @MainActor
    func testReactiveBindingUpdatesAndInvalidatesCachedResult() async throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .none

        let mergeProcessor = try XCTUnwrap(document.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        XCTAssertFalse(mergeProcessor.isEnabled)
        XCTAssertNil(mergeProcessor.activeModeDescription)

        let purgeCCProcessor = try XCTUnwrap(document.processors.first(where: { $0 is PurgeCCProcessor }) as? PurgeCCProcessor)
        purgeCCProcessor.isEnabled = false
        await purgeCCProcessor.processAndCacheResultsForUnitTest(input: [
            Subtitle(id: "1", timecode: .sample, lines: ["Hello"])
        ])

        document.secondaryTargetLanguage = .source
        XCTAssertTrue(mergeProcessor.isEnabled)
        XCTAssertEqual(mergeProcessor.activeModeDescription, "Japanese + Source")

        let input = SplitTranslationsOutput(
            primary: [Subtitle(id: "1", timecode: .sample, lines: ["こんにちは"])],
            secondary: nil,
            primaryLanguageCode: JapaneseTargetLanguageHandler.twoLetterCode,
            secondaryLanguageCode: nil
        )
        await mergeProcessor.processAndCacheResultsForUnitTest(input: input)
        XCTAssertNotNil(mergeProcessor.cachedResult)
        XCTAssertEqual(mergeProcessor.processedSubtitlesCount, 1)

        // Switching from .source to .target keeps isEnabled == true, but must still invalidate cachedResult
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)
        XCTAssertTrue(mergeProcessor.isEnabled)
        XCTAssertEqual(mergeProcessor.activeModeDescription, "Japanese + German")

        await Task.yield()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(mergeProcessor.cachedResult)
        XCTAssertEqual(mergeProcessor.processedSubtitlesCount, 0)
    }
}
