//
//  FormattingTagHelper.swift
//  PleasantTranslate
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

import Foundation

/// Utilities for parsing, stripping, measuring, wrapping, and balancing
/// basic subtitle formatting tags (`<i>`, `<b>`, `<u>`).
struct FormattingTagHelper {
    static let supportedTags: Set<String> = ["i", "b", "u"]

    private static let tagRegex = try! NSRegularExpression(
        pattern: #"<(/?)([ibu])>"#,
        options: [.caseInsensitive]
    )

    private static let entityRegex = try! NSRegularExpression(
        pattern: #"&(apos|quot|amp|lt|gt|#\d+|#x[0-9a-fA-F]+);"#,
        options: []
    )

    private enum Token: Equatable {
        case openTag(String)
        case closeTag(String)
        case text(String)
    }

    static func containsFormattingTags(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return tagRegex.firstMatch(in: text, range: range) != nil
    }

    static func stripFormattingTags(from text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return tagRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    static func visibleCount(of text: String) -> Int {
        stripFormattingTags(from: text).count
    }

    static func extractOuterLineTags(from line: String) -> (tags: [String], innerText: String) {
        var current = line.trimmingCharacters(in: .whitespaces)
        var tags: [String] = []

        while let outer = matchOuterTag(in: current) {
            tags.append(outer.tag)
            current = outer.inner
        }

        if tags.isEmpty {
            return ([], line)
        }
        return (tags, current)
    }

    static func wrap(_ text: String, withOuterTags tags: [String]) -> String {
        guard !text.isEmpty, !tags.isEmpty else { return text }
        let prefix = tags.map { "<\($0.lowercased())>" }.joined()
        let suffix = tags.reversed().map { "</\($0.lowercased())>" }.joined()
        return prefix + text + suffix
    }

    static func balanceTagsAcrossFragments(_ fragments: [String]) -> [String] {
        var openStack: [String] = []
        var result: [String] = []
        result.reserveCapacity(fragments.count)

        for fragment in fragments {
            let parsed = tokenize(fragment)
            var tokens: [Token] = openStack.map { .openTag($0) }
            tokens.append(contentsOf: parsed)

            for token in parsed {
                switch token {
                case .openTag(let tag):
                    openStack.append(tag)
                case .closeTag(let tag):
                    if let idx = openStack.lastIndex(of: tag) {
                        openStack.remove(at: idx)
                    }
                case .text:
                    break
                }
            }

            tokens.append(contentsOf: openStack.reversed().map { .closeTag($0) })
            tokens = collapseEmptyTagPairs(tokens)
            result.append(serialize(tokens))
        }

        return result
    }

    static func unescapeBasicHtmlEntities(in text: String) -> String {
        let fullRange = NSRange(text.startIndex..., in: text)
        let matches = entityRegex.matches(in: text, range: fullRange)
        guard !matches.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        for match in matches {
            guard let matchRange = Range(match.range, in: text),
                  let entityRange = Range(match.range(at: 1), in: text) else {
                continue
            }

            output.append(contentsOf: text[cursor..<matchRange.lowerBound])
            let entity = String(text[entityRange])
            if let decoded = decodeEntity(entity) {
                output.append(decoded)
            } else {
                output.append(contentsOf: text[matchRange])
            }
            cursor = matchRange.upperBound
        }

        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    // MARK: - Private Helpers

    private static func matchOuterTag(in text: String) -> (tag: String, inner: String)? {
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = tagRegex.matches(in: text, range: nsRange)
        guard let first = matches.first,
              let last = matches.last,
              first.range.location == 0,
              last.range.location + last.range.length == nsRange.length,
              first.range.location != last.range.location,
              let firstSlashRange = Range(first.range(at: 1), in: text),
              let firstTagRange = Range(first.range(at: 2), in: text),
              let lastSlashRange = Range(last.range(at: 1), in: text),
              let lastTagRange = Range(last.range(at: 2), in: text) else {
            return nil
        }

        let isFirstClosing = !text[firstSlashRange].isEmpty
        let isLastClosing = !text[lastSlashRange].isEmpty
        let firstTag = text[firstTagRange].lowercased()
        let lastTag = text[lastTagRange].lowercased()

        guard !isFirstClosing, isLastClosing, firstTag == lastTag else {
            return nil
        }

        // Ensure the opening tag at index 0 is not closed before the final closing tag.
        var depth = 1
        for match in matches.dropFirst().dropLast() {
            guard let slashRange = Range(match.range(at: 1), in: text),
                  let tagRange = Range(match.range(at: 2), in: text) else {
                continue
            }
            let tag = text[tagRange].lowercased()
            guard tag == firstTag else { continue }

            if text[slashRange].isEmpty {
                depth += 1
            } else {
                depth -= 1
                if depth == 0 {
                    return nil
                }
            }
        }

        guard let firstFullRange = Range(first.range, in: text),
              let lastFullRange = Range(last.range, in: text) else {
            return nil
        }

        let inner = String(text[firstFullRange.upperBound..<lastFullRange.lowerBound])
        return (firstTag, inner)
    }

    private static func tokenize(_ text: String) -> [Token] {
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = tagRegex.matches(in: text, range: nsRange)
        guard !matches.isEmpty else {
            return text.isEmpty ? [] : [.text(text)]
        }

        var tokens: [Token] = []
        var cursor = text.startIndex

        for match in matches {
            guard let fullRange = Range(match.range, in: text),
                  let slashRange = Range(match.range(at: 1), in: text),
                  let tagRange = Range(match.range(at: 2), in: text) else {
                continue
            }

            if cursor < fullRange.lowerBound {
                tokens.append(.text(String(text[cursor..<fullRange.lowerBound])))
            }

            let tag = text[tagRange].lowercased()
            if text[slashRange].isEmpty {
                tokens.append(.openTag(tag))
            } else {
                tokens.append(.closeTag(tag))
            }

            cursor = fullRange.upperBound
        }

        if cursor < text.endIndex {
            tokens.append(.text(String(text[cursor..<text.endIndex])))
        }

        return tokens
    }

    private static func collapseEmptyTagPairs(_ tokens: [Token]) -> [Token] {
        var stack: [Token] = []
        stack.reserveCapacity(tokens.count)

        for token in tokens {
            if case .closeTag(let tag) = token,
               case .openTag(let openTag)? = stack.last,
               openTag == tag {
                stack.removeLast()
            } else {
                stack.append(token)
            }
        }

        return stack
    }

    private static func serialize(_ tokens: [Token]) -> String {
        tokens.map { token in
            switch token {
            case .openTag(let tag):
                return "<\(tag)>"
            case .closeTag(let tag):
                return "</\(tag)>"
            case .text(let value):
                return value
            }
        }.joined()
    }

    private static func decodeEntity(_ entity: String) -> String? {
        switch entity {
        case "apos", "#39":
            return "'"
        case "quot":
            return "\""
        case "amp":
            return "&"
        case "lt":
            return "<"
        case "gt":
            return ">"
        default:
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                let hex = entity.dropFirst(2)
                if let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            } else if entity.hasPrefix("#") {
                let dec = entity.dropFirst(1)
                if let code = UInt32(dec, radix: 10), let scalar = UnicodeScalar(code) {
                    return String(scalar)
                }
            }
            return nil
        }
    }
}

/// Maps `String.Index` and `Range<String.Index>` values from stripped plain text
/// back to the corresponding positions in formatting-tagged text.
struct TaggedTextMapper {
    private struct CharMapping {
        let leadingOpenStart: String.Index
        let rawStart: String.Index
        let rawEnd: String.Index
        var trailingCloseEnd: String.Index
    }

    private static let tagRegex = try! NSRegularExpression(
        pattern: #"<(/?)([ibu])>"#,
        options: [.caseInsensitive]
    )

    let taggedText: String
    let plainText: String
    private let mappings: [CharMapping]

    init(taggedText: String) {
        self.taggedText = taggedText

        let nsRange = NSRange(taggedText.startIndex..., in: taggedText)
        let matches = Self.tagRegex.matches(in: taggedText, range: nsRange)

        var plain = ""
        plain.reserveCapacity(taggedText.count)
        var builtMappings: [CharMapping] = []
        builtMappings.reserveCapacity(taggedText.count)

        var cursor = taggedText.startIndex
        var pendingOpenStart: String.Index?

        func appendPlainSlice(_ sliceRange: Range<String.Index>) {
            for charIdx in taggedText[sliceRange].indices {
                let nextIdx = taggedText.index(after: charIdx)
                let leadingStart = pendingOpenStart ?? charIdx
                pendingOpenStart = nil
                builtMappings.append(
                    CharMapping(
                        leadingOpenStart: leadingStart,
                        rawStart: charIdx,
                        rawEnd: nextIdx,
                        trailingCloseEnd: nextIdx
                    )
                )
                plain.append(taggedText[charIdx])
            }
        }

        for match in matches {
            guard let fullRange = Range(match.range, in: taggedText),
                  let slashRange = Range(match.range(at: 1), in: taggedText) else {
                continue
            }

            if cursor < fullRange.lowerBound {
                appendPlainSlice(cursor..<fullRange.lowerBound)
            }

            let isClosing = !taggedText[slashRange].isEmpty
            if isClosing {
                pendingOpenStart = nil
                if !builtMappings.isEmpty && builtMappings[builtMappings.count - 1].trailingCloseEnd == fullRange.lowerBound {
                    builtMappings[builtMappings.count - 1].trailingCloseEnd = fullRange.upperBound
                }
            } else {
                if pendingOpenStart == nil {
                    pendingOpenStart = fullRange.lowerBound
                }
            }

            cursor = fullRange.upperBound
        }

        if cursor < taggedText.endIndex {
            appendPlainSlice(cursor..<taggedText.endIndex)
        }

        self.plainText = plain
        self.mappings = builtMappings
    }

    func taggedIndex(forPlainIndex index: String.Index) -> String.Index {
        guard !mappings.isEmpty, index < plainText.endIndex else {
            return taggedText.endIndex
        }
        let offset = plainText.distance(from: plainText.startIndex, to: index)
        return mappings[offset].leadingOpenStart
    }

    func taggedRange(forPlainRange range: Range<String.Index>) -> Range<String.Index> {
        if range.lowerBound == range.upperBound {
            let idx = taggedIndex(forPlainIndex: range.lowerBound)
            return idx..<idx
        }

        let lowerOffset = plainText.distance(from: plainText.startIndex, to: range.lowerBound)
        let upperOffset = plainText.distance(from: plainText.startIndex, to: range.upperBound)

        let start = mappings[lowerOffset].leadingOpenStart
        let end = mappings[upperOffset - 1].trailingCloseEnd
        return start..<end
    }
}
