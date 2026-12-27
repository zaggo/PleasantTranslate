//
//  ImportProcessorTests.swift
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
@testable import PleasantTranslate

final class ImportProcessorTests: XCTestCase {
    private let sampleSRT = """
    1
    00:00:01,000 --> 00:00:03,000
    <i>Italic</i> and <I>uppercase</I>
    <b>Bold</b>, </B> <U>underlined</U>

    2
    00:00:04,000 --> 00:00:06,000
    <font color="#ff0000">Colored</font> <span class="note">text</span><br/>
    """

    @MainActor
    private func makeProcessor(htmlTagHandling: HtmlTagHandling, rawSubtitles: String) -> ImportProcessor {
        let processor = ImportProcessor.sample
        processor.sourceFileUrl = URL(fileURLWithPath: "/tmp/test.srt")
        processor.rawSubtitles = rawSubtitles
        processor.htmlTagHandling = htmlTagHandling
        return processor
    }

    func testHtmlTagHandlingPurgeStripsAllTags() async throws {
        let processor = await makeProcessor(htmlTagHandling: .purge, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,000
        Italic and uppercase
        Bold,  underlined

        2
        00:00:04,000 --> 00:00:06,000
        Colored text
        """
        XCTAssertEqual(output, expected)
    }

    func testHtmlTagHandlingKeepBasicFormattingKeepsOnlyIBU() async throws {
        let processor = await makeProcessor(htmlTagHandling: .keepBasicFormatting, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,000
        <i>Italic</i> and <i>uppercase</i>
        <b>Bold</b>, </b> <u>underlined</u>

        2
        00:00:04,000 --> 00:00:06,000
        Colored text
        """
        XCTAssertEqual(output, expected)
    }

    func testHtmlTagHandlingDontPurgeKeepsAllTags() async throws {
        let processor = await makeProcessor(htmlTagHandling: .dontPurge, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        XCTAssertEqual(output, sampleSRT)
    }

    func testDecodeLegacyImportProcessorDefaultsToPurge() throws {
        let json = """
        {
            "isUIExpanded": true,
            "sourceFileUrl": "file:///tmp/test.srt",
            "rawSubtitles": "1\\n00:00:01,000 --> 00:00:02,000\\n<i>Hi</i>"
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(ImportProcessor.self, from: data)
        XCTAssertEqual(decoded.htmlTagHandling, .purge)
    }
}
