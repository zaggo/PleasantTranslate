//
//  SentenceSource.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 06.01.23.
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
struct SentenceSource: Identifiable {
    let subtitleIndex: Int
    let lineIndex: Int
    let range: Range<String.Index>
    let outerTags: [String]

    init(subtitleIndex: Int, lineIndex: Int, range: Range<String.Index>, outerTags: [String] = []) {
        self.subtitleIndex = subtitleIndex
        self.lineIndex = lineIndex
        self.range = range
        self.outerTags = outerTags
    }
    
    var id: String {
        "\(subtitleIndex)|\(lineIndex)|\(range.lowerBound)-\(range.upperBound)"
    }
}

extension SentenceSource: CustomStringConvertible {
    var description: String {
        "[\(subtitleIndex):\(lineIndex)] \(range))"
    }
}
