//
//  TargetLanguageHandlerTests.swift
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
import NaturalLanguage
@testable import PleasantTranslate

final class TargetLanguageHandlerTests: XCTestCase {

    func testAllNewHandlersRegisteredInDocument() {
        let document = PleasantTranslateDocument()
        let codes = Set(document.availableTargetLanguages.map(\.id))
        let expectedCodes: Set<LanguageTwoLetterCode> = [
            "ja", "en", "de",
            "da", "nl", "es", "fr", "zh", "it", "fi", "sv", "nb", "pt", "cs", "sk", "pl", "hu"
        ]
        XCTAssertEqual(codes, expectedCodes)
        XCTAssertEqual(document.availableTargetLanguages.count, 17)
    }

    func testHandlerMetadataAndAppendBehavior() {
        let europeanHandlers: [(any TargetLanguageHandler, LanguageTwoLetterCode, NLLanguage)] = [
            (DanishTargetLanguageHandler(), "da", .danish),
            (DutchTargetLanguageHandler(), "nl", .dutch),
            (SpanishTargetLanguageHandler(), "es", .spanish),
            (FrenchTargetLanguageHandler(), "fr", .french),
            (ItalianTargetLanguageHandler(), "it", .italian),
            (FinnishTargetLanguageHandler(), "fi", .finnish),
            (SwedishTargetLanguageHandler(), "sv", .swedish),
            (NorwegianTargetLanguageHandler(), "nb", .norwegian),
            (PortugueseTargetLanguageHandler(), "pt", .portuguese),
            (CzechTargetLanguageHandler(), "cs", .czech),
            (SlovakTargetLanguageHandler(), "sk", .slovak),
            (PolishTargetLanguageHandler(), "pl", .polish),
            (HungarianTargetLanguageHandler(), "hu", .hungarian),
        ]

        for (handler, expectedCode, expectedNL) in europeanHandlers {
            XCTAssertEqual(type(of: handler).twoLetterCode, expectedCode)
            XCTAssertEqual(type(of: handler).naturalLanguage, expectedNL)
            XCTAssertEqual(handler.maxLineLength, 50)
            XCTAssertEqual(handler.append(senctenceWithText: "World", to: "Hello"), "Hello World")
            XCTAssertFalse(handler.splitBeforeWordTriggers.isEmpty)
        }

        let chinese = ChineseTargetLanguageHandler()
        XCTAssertEqual(ChineseTargetLanguageHandler.twoLetterCode, "zh")
        XCTAssertEqual(ChineseTargetLanguageHandler.naturalLanguage, .simplifiedChinese)
        XCTAssertEqual(chinese.maxLineLength, 40)
        XCTAssertEqual(chinese.append(senctenceWithText: "世界", to: "你好"), "你好世界")
        XCTAssertFalse(chinese.splitBeforeWordTriggers.isEmpty)
        XCTAssertFalse(chinese.splitAfterWordTriggers.isEmpty)
    }

    func testSpanishSplitBeforeInvertedQuestionMarkAndConjunction() throws {
        let handler = SpanishTargetLanguageHandler()
        let lines = [
            "I want to go home",
            "¿what do you think?"
        ]
        let sentence = Sentence(
            text: "Quiero ir a casa ¿qué te parece?",
            extras: [],
            sources: [
                SentenceSource(subtitleIndex: 0, lineIndex: 0, range: lines[0].fullRange),
                SentenceSource(subtitleIndex: 0, lineIndex: 1, range: lines[1].fullRange)
            ]
        )
        let subtitle = Subtitle(id: "es", timecode: .sample, lines: lines)
        let splits = sentence.calculateSplits(subtitles: [subtitle], targetLanguageHandler: handler)
        let splitLines = sentence.split(at: splits)
        XCTAssertEqual(splitLines.count, 2)
        XCTAssertEqual(splitLines[safe: 0], "Quiero ir a casa")
        XCTAssertEqual(splitLines[safe: 1], "¿qué te parece?")
    }

    func testFrenchSplitBeforeConjunction() throws {
        let handler = FrenchTargetLanguageHandler()
        let lines = [
            "I really wanted to stay here now",
            "but it was late."
        ]
        let sentence = Sentence(
            text: "Je voulais vraiment rester ici mais il était trop tard.",
            extras: [],
            sources: [
                SentenceSource(subtitleIndex: 0, lineIndex: 0, range: lines[0].fullRange),
                SentenceSource(subtitleIndex: 0, lineIndex: 1, range: lines[1].fullRange)
            ]
        )
        let subtitle = Subtitle(id: "fr", timecode: .sample, lines: lines)
        let splits = sentence.calculateSplits(subtitles: [subtitle], targetLanguageHandler: handler)
        let splitLines = sentence.split(at: splits)
        XCTAssertEqual(splitLines.count, 2)
        XCTAssertEqual(splitLines[safe: 0], "Je voulais vraiment rester ici")
        XCTAssertEqual(splitLines[safe: 1], "mais il était trop tard.")
    }

    func testChineseSplitAtComma() throws {
        let handler = ChineseTargetLanguageHandler()
        let lines = [
            "When the rain stops,",
            "we will go outside."
        ]
        let sentence = Sentence(
            text: "雨停了以后，我们就出去吧。",
            extras: [],
            sources: [
                SentenceSource(subtitleIndex: 0, lineIndex: 0, range: lines[0].fullRange),
                SentenceSource(subtitleIndex: 0, lineIndex: 1, range: lines[1].fullRange)
            ]
        )
        let subtitle = Subtitle(id: "zh", timecode: .sample, lines: lines)
        let splits = sentence.calculateSplits(subtitles: [subtitle], targetLanguageHandler: handler)
        let splitLines = sentence.split(at: splits)
        XCTAssertEqual(splitLines.count, 2)
        XCTAssertEqual(splitLines[safe: 0], "雨停了以后，")
        XCTAssertEqual(splitLines[safe: 1], "我们就出去吧。")
    }
}
