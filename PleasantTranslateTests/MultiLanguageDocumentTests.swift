//
//  MultiLanguageDocumentTests.swift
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

final class MultiLanguageDocumentTests: XCTestCase {
    @MainActor
    func testRoundTripSecondaryTargetLanguageNoneSourceAndTarget() throws {
        let cases: [SecondaryTargetLanguage] = [
            .none,
            .source,
            .target(GermanTargetLanguageHandler.self)
        ]

        for expected in cases {
            let document = PleasantTranslateDocument()
            document.targetLanguage = JapaneseTargetLanguageHandler.self
            document.secondaryTargetLanguage = expected

            let dto = PleasantTranslateDocumentDTO(from: document)
            XCTAssertEqual(dto.secondaryTargetLanguage, expected.serializedValue)

            let data = try JSONEncoder().encode(dto)
            let decoded = try PleasantTranslateDocument(data: data)
            XCTAssertEqual(decoded.secondaryTargetLanguage, expected)
        }
    }

    @MainActor
    func testLegacyMigrationWhenMergeWasEnabled() throws {
        let sourceDoc = PleasantTranslateDocument()
        sourceDoc.targetLanguage = JapaneseTargetLanguageHandler.self
        let mergeProcessor = try XCTUnwrap(sourceDoc.processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor)
        mergeProcessor.isEnabled = true

        let dto = PleasantTranslateDocumentDTO(from: sourceDoc)
        let encodedData = try JSONEncoder().encode(dto)

        // Strip secondaryTargetLanguage to simulate a legacy document JSON
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedData) as? [String: Any])
        json.removeValue(forKey: "secondaryTargetLanguage")
        let legacyData = try JSONSerialization.data(withJSONObject: json)

        let decoded = try PleasantTranslateDocument(data: legacyData)
        XCTAssertEqual(decoded.secondaryTargetLanguage, .source)
    }

    @MainActor
    func testCollisionGuardResetsSecondaryWhenPrimaryMatches() {
        let document = PleasantTranslateDocument()
        document.targetLanguage = JapaneseTargetLanguageHandler.self
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)
        XCTAssertEqual(document.secondaryTargetLanguage, .target(GermanTargetLanguageHandler.self))

        document.targetLanguage = GermanTargetLanguageHandler.self
        XCTAssertEqual(document.secondaryTargetLanguage, .none)

        // Also guard when setting secondaryTargetLanguage to match targetLanguage
        document.secondaryTargetLanguage = .target(GermanTargetLanguageHandler.self)
        XCTAssertEqual(document.secondaryTargetLanguage, .none)
    }
}
