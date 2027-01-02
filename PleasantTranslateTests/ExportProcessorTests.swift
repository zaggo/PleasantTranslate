//
//  ExportProcessorTests.swift
//  PleasantTranslateTests
//
//  Created by Eberhard Rensch on 29.12.26.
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

final class ExportProcessorTests: XCTestCase {
    @MainActor
    func testProposedTargetUrlAlwaysUsesSrtExtensionForMkvSource() throws {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        importProcessor.sourceFileUrl = URL(fileURLWithPath: "/tmp/movie.mkv")

        let exportProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ExportProcessor }) as? ExportProcessor)
        XCTAssertEqual(exportProcessor.proposedTargetUrl, URL(fileURLWithPath: "/tmp/movie.ja.srt"))
    }

    @MainActor
    func testProposedTargetUrlStripsSourceLanguageCodeForSrtSource() throws {
        let document = PleasantTranslateDocument()
        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        importProcessor.sourceFileUrl = URL(fileURLWithPath: "/tmp/movie.en.srt")

        let exportProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ExportProcessor }) as? ExportProcessor)
        XCTAssertEqual(exportProcessor.proposedTargetUrl, URL(fileURLWithPath: "/tmp/movie.ja.srt"))
    }

    @MainActor
    func testProposedTargetUrlIncludesSourceWhenSecondaryIsSource() throws {
        let document = PleasantTranslateDocument()
        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .source
        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        importProcessor.sourceFileUrl = URL(fileURLWithPath: "/tmp/movie.en.srt")

        let exportProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ExportProcessor }) as? ExportProcessor)
        XCTAssertEqual(exportProcessor.proposedTargetUrl, URL(fileURLWithPath: "/tmp/movie.ja+en.srt"))
    }

    @MainActor
    func testProposedTargetUrlIncludesSecondaryTargetCode() throws {
        let document = PleasantTranslateDocument()
        document.sourceLanguage = EnglishSourceLanguageHandler()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)
        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        importProcessor.sourceFileUrl = URL(fileURLWithPath: "/tmp/movie.mkv")

        let exportProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ExportProcessor }) as? ExportProcessor)
        XCTAssertEqual(exportProcessor.proposedTargetUrl, URL(fileURLWithPath: "/tmp/movie.ja+de.srt"))
    }
}
