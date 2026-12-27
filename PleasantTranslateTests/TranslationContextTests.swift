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
@testable import PleasantTranslate

final class TranslationContextTests: XCTestCase {
    func testCleanedTitleHintStripsReleaseTagsAndLanguageCode() {
        let url = URL(fileURLWithPath: "/tmp/The.Office.US.S02E01.1080p.WEB-DL.x264.en.srt")
        XCTAssertEqual(TranslationContextHelper.cleanedTitleHint(from: url), "The Office US S02E01")
    }

    func testCleanedTitleHintHandlesNilAndSimpleFilename() {
        XCTAssertNil(TranslationContextHelper.cleanedTitleHint(from: nil))
        let url = URL(fileURLWithPath: "/tmp/Casablanca (1942).srt")
        XCTAssertEqual(TranslationContextHelper.cleanedTitleHint(from: url), "Casablanca (1942)")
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
}
