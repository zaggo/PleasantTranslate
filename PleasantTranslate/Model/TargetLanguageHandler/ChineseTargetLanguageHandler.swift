//
//  ChineseTargetLanguageHandler.swift
//  PleasantTranslate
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

import Foundation
import NaturalLanguage

struct ChineseTargetLanguageHandler: TargetLanguageHandler {
    static var displayName: String { NSLocalizedString("Chinese", comment: "") }
    static var twoLetterCode: LanguageTwoLetterCode { "zh" }
    static var naturalLanguage: NLLanguage { .simplifiedChinese }

    // MARK: - Initialization
    init() {
        tokenizer.setLanguage(Self.naturalLanguage)
    }

    // MARK: - API
    let maxLineLength = 40

    func append(senctenceWithText: String, to text: String) -> String {
        text + senctenceWithText
    }

    // MARK: - iVars
    let tokenizer = NLTokenizer(unit: .word)

    // MARK: - Constants
    let splitAfterTriggers = ["、", "，", "。", "！", "？", "；", "：", "」", "』", "”", "’", "》", "〉", "】", "）", "｝", "］", "…", " ", "　", ",", ".", "!", "?", ";", ":", ")", "]", "}", "\" "]
    let splitBeforeTriggers = ["「", "『", "“", "‘", "《", "〈", "【", "（", "｛", "［", "(", "[", "{", " \""]
    let splitBeforeWordTriggers = ["和", "或", "或者", "但是", "但", "可是", "因为", "所以", "如果", "虽然", "而且", "然后", "并且"]
    let splitAfterWordTriggers = ["的", "了"]
}
