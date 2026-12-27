//
//  FormattingTagHelperTests.swift
//  PleasantTranslateTests
//
//  Created by Eberhard Rensch on 28.12.26.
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

final class FormattingTagHelperTests: XCTestCase {
    func testVisibleCountIgnoresIBUTags() {
        XCTAssertTrue(FormattingTagHelper.containsFormattingTags("<i>Hello</i>"))
        XCTAssertTrue(FormattingTagHelper.containsFormattingTags("<B>Hello</U>"))
        XCTAssertFalse(FormattingTagHelper.containsFormattingTags("Hello world"))
        XCTAssertFalse(FormattingTagHelper.containsFormattingTags("<span>Hello</span>"))

        XCTAssertEqual(FormattingTagHelper.stripFormattingTags(from: "<i><b>Hello</b></i> <u>world</u>"), "Hello world")
        XCTAssertEqual(FormattingTagHelper.stripFormattingTags(from: "<I>Case</I>"), "Case")

        XCTAssertEqual(FormattingTagHelper.visibleCount(of: "<i><b>Hello</b></i>"), 5)
        XCTAssertEqual(FormattingTagHelper.visibleCount(of: "<I>Hello</I> <u>world</u>!"), 12)
        XCTAssertEqual(FormattingTagHelper.visibleCount(of: "Plain text"), 10)
    }

    func testExtractOuterLineTagsSingleAndNested() {
        let single = FormattingTagHelper.extractOuterLineTags(from: "<i>- Hello</i>")
        XCTAssertEqual(single.tags, ["i"])
        XCTAssertEqual(single.innerText, "- Hello")

        let nested = FormattingTagHelper.extractOuterLineTags(from: "<i><b>Hello</b></i>")
        XCTAssertEqual(nested.tags, ["i", "b"])
        XCTAssertEqual(nested.innerText, "Hello")

        let uppercase = FormattingTagHelper.extractOuterLineTags(from: "<U><I> Test </I></U>")
        XCTAssertEqual(uppercase.tags, ["u", "i"])
        XCTAssertEqual(uppercase.innerText, " Test ")

        let plain = FormattingTagHelper.extractOuterLineTags(from: "Just text")
        XCTAssertEqual(plain.tags, [])
        XCTAssertEqual(plain.innerText, "Just text")
    }

    func testExtractOuterLineTagsDoesNotStripSplitSpans() {
        let split = "<i>Hello</i> world <i>!</i>"
        let result = FormattingTagHelper.extractOuterLineTags(from: split)
        XCTAssertEqual(result.tags, [])
        XCTAssertEqual(result.innerText, split)

        let partialStart = "<i>Hello</i> world"
        let partialStartResult = FormattingTagHelper.extractOuterLineTags(from: partialStart)
        XCTAssertEqual(partialStartResult.tags, [])
        XCTAssertEqual(partialStartResult.innerText, partialStart)
    }

    func testWrapWithOuterTags() {
        XCTAssertEqual(FormattingTagHelper.wrap("Hello", withOuterTags: ["i"]), "<i>Hello</i>")
        XCTAssertEqual(FormattingTagHelper.wrap("Hello", withOuterTags: ["i", "b"]), "<i><b>Hello</b></i>")
        XCTAssertEqual(FormattingTagHelper.wrap("Hello", withOuterTags: []), "Hello")
        XCTAssertEqual(FormattingTagHelper.wrap("", withOuterTags: ["i", "b"]), "")
    }

    func testTaggedTextMapperMapsPlainRangeToTaggedRange() {
        let mapper = TaggedTextMapper(taggedText: "I <i>told</i> you")
        XCTAssertEqual(mapper.plainText, "I told you")

        let toldRange = mapper.plainText.range(of: "told")!
        XCTAssertEqual(String(mapper.taggedText[mapper.taggedRange(forPlainRange: toldRange)]), "<i>told</i>")

        let prefixRange = mapper.plainText.range(of: "I ")!
        XCTAssertEqual(String(mapper.taggedText[mapper.taggedRange(forPlainRange: prefixRange)]), "I ")

        let suffixRange = mapper.plainText.range(of: " you")!
        XCTAssertEqual(String(mapper.taggedText[mapper.taggedRange(forPlainRange: suffixRange)]), " you")

        let wholeMapper = TaggedTextMapper(taggedText: "<i>First</i>")
        XCTAssertEqual(wholeMapper.plainText, "First")
        let wholeRange = wholeMapper.plainText.startIndex..<wholeMapper.plainText.endIndex
        XCTAssertEqual(String(wholeMapper.taggedText[wholeMapper.taggedRange(forPlainRange: wholeRange)]), "<i>First</i>")

        let adjacentMapper = TaggedTextMapper(taggedText: "<i>a</i>b")
        XCTAssertEqual(adjacentMapper.plainText, "ab")
        let aRange = adjacentMapper.plainText.range(of: "a")!
        let bRange = adjacentMapper.plainText.range(of: "b")!
        XCTAssertEqual(String(adjacentMapper.taggedText[adjacentMapper.taggedRange(forPlainRange: aRange)]), "<i>a</i>")
        XCTAssertEqual(String(adjacentMapper.taggedText[adjacentMapper.taggedRange(forPlainRange: bRange)]), "b")

        let emptyRange = mapper.plainText.startIndex..<mapper.plainText.startIndex
        let mappedEmpty = mapper.taggedRange(forPlainRange: emptyRange)
        XCTAssertTrue(mappedEmpty.isEmpty)
    }

    func testBalanceTagsAcrossFragments() {
        XCTAssertEqual(
            FormattingTagHelper.balanceTagsAcrossFragments(["<i>Hello", "world</i>"]),
            ["<i>Hello</i>", "<i>world</i>"]
        )

        XCTAssertEqual(
            FormattingTagHelper.balanceTagsAcrossFragments(["<i><b>One", "two", "three</b></i>"]),
            ["<i><b>One</b></i>", "<i><b>two</b></i>", "<i><b>three</b></i>"]
        )
    }

    func testBalanceTagsAcrossFragmentsSkipsEmptyTagPairs() {
        XCTAssertEqual(
            FormattingTagHelper.balanceTagsAcrossFragments(["Hello <i>", "world</i>"]),
            ["Hello ", "<i>world</i>"]
        )

        XCTAssertEqual(
            FormattingTagHelper.balanceTagsAcrossFragments(["<i>Hello", "</i> world"]),
            ["<i>Hello</i>", " world"]
        )

        XCTAssertEqual(
            FormattingTagHelper.balanceTagsAcrossFragments(["<i>", "Hello", "</i>"]),
            ["", "<i>Hello</i>", ""]
        )
    }

    func testUnescapeBasicHtmlEntities() {
        XCTAssertEqual(FormattingTagHelper.unescapeBasicHtmlEntities(in: "It&#39;s &apos;fine&apos;"), "It's 'fine'")
        XCTAssertEqual(FormattingTagHelper.unescapeBasicHtmlEntities(in: "&quot;Hello&quot; &amp; &lt;world&gt;"), "\"Hello\" & <world>")
        XCTAssertEqual(FormattingTagHelper.unescapeBasicHtmlEntities(in: "&amp;lt;"), "&lt;")
        XCTAssertEqual(FormattingTagHelper.unescapeBasicHtmlEntities(in: "&#65;&#x42;"), "AB")
    }
}
