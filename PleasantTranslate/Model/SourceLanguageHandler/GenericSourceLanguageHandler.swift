//
//  GenericSourceLanguageHandler.swift
//  PleasantTranslate
//
//  Copyright © 2023 Pleasant Software, Freiburg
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

import Foundation
import NaturalLanguage

struct GenericSourceLanguageHandler: SourceLanguageHandler {
    // MARK: - Protocol Static Placeholders
    static var displayName: String { "" }
    static var twoLetterCode: LanguageTwoLetterCode { "" }

    // MARK: - Instance Properties
    let naturalLanguage: NLLanguage
    let isFallback = true

    var twoLetterCode: LanguageTwoLetterCode { naturalLanguage.rawValue }
    var displayName: String {
        Locale.current.localizedString(forIdentifier: naturalLanguage.rawValue)
            ?? Locale.current.localizedString(forLanguageCode: naturalLanguage.rawValue)
            ?? naturalLanguage.rawValue
    }

    // MARK: - Constants
    let continuationPatternPresets: [PrewashLineContinuationPattern] = [
        .init(lineEndPattern: "…", lineStartPattern: "…"),
        .init(lineEndPattern: "...", lineStartPattern: "..."),
    ]

    let unwantedCharactersPresets: [String] = ["♪"]

    // MARK: - Initialization
    init() {
        self.naturalLanguage = .undetermined
    }

    init(language: NLLanguage) {
        self.naturalLanguage = language
    }
}

extension NLLanguage {
    static let allSupportedLanguages: [NLLanguage] = {
        let languages: [NLLanguage] = [
            .amharic,
            .arabic,
            .armenian,
            .bengali,
            .bulgarian,
            .burmese,
            .catalan,
            .cherokee,
            .croatian,
            .czech,
            .danish,
            .dutch,
            .english,
            .finnish,
            .french,
            .georgian,
            .german,
            .greek,
            .gujarati,
            .hebrew,
            .hindi,
            .hungarian,
            .icelandic,
            .indonesian,
            .italian,
            .japanese,
            .kannada,
            .kazakh,
            .khmer,
            .korean,
            .lao,
            .malay,
            .malayalam,
            .marathi,
            .mongolian,
            .norwegian,
            .oriya,
            .persian,
            .polish,
            .portuguese,
            .punjabi,
            .romanian,
            .russian,
            .simplifiedChinese,
            .sinhalese,
            .slovak,
            .spanish,
            .swedish,
            .tamil,
            .telugu,
            .thai,
            .tibetan,
            .traditionalChinese,
            .turkish,
            .ukrainian,
            .urdu,
            .vietnamese,
        ]
        return languages.sorted { lhs, rhs in
            let lhsName = Locale.current.localizedString(forIdentifier: lhs.rawValue)
                ?? Locale.current.localizedString(forLanguageCode: lhs.rawValue)
                ?? lhs.rawValue
            let rhsName = Locale.current.localizedString(forIdentifier: rhs.rawValue)
                ?? Locale.current.localizedString(forLanguageCode: rhs.rawValue)
                ?? rhs.rawValue
            return lhsName.localizedCaseInsensitiveCompare(rhsName) == .orderedAscending
        }
    }()
}
