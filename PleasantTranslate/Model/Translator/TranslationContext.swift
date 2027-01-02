//
//  TranslationContext.swift
//  PleasantTranslate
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

import Foundation

enum TranslationContextMode: String, Codable, CaseIterable, Identifiable, Hashable {
    case off
    case auto
    case drama
    case comedy
    case sitcom
    case action
    case romance
    case thriller
    case sciFiFantasy
    case horror
    case documentary
    case animation
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return NSLocalizedString("Off", comment: "")
        case .auto: return NSLocalizedString("Auto (Detect)", comment: "")
        case .drama: return NSLocalizedString("Drama", comment: "")
        case .comedy: return NSLocalizedString("Comedy", comment: "")
        case .sitcom: return NSLocalizedString("Sitcom", comment: "")
        case .action: return NSLocalizedString("Action", comment: "")
        case .romance: return NSLocalizedString("Romance", comment: "")
        case .thriller: return NSLocalizedString("Thriller", comment: "")
        case .sciFiFantasy: return NSLocalizedString("Sci-Fi / Fantasy", comment: "")
        case .horror: return NSLocalizedString("Horror", comment: "")
        case .documentary: return NSLocalizedString("Documentary", comment: "")
        case .animation: return NSLocalizedString("Animation", comment: "")
        case .custom: return NSLocalizedString("Custom", comment: "")
        }
    }

    var isGenrePreset: Bool {
        switch self {
        case .off, .auto, .custom:
            return false
        default:
            return true
        }
    }

    var promptDescription: String? {
        switch self {
        case .off, .auto, .custom:
            return nil
        case .drama:
            return "Character-driven drama. Preserve emotional nuance, natural conversational register, and subtle subtext between speakers."
        case .comedy:
            return "Comedy film or series. Preserve comedic timing, wordplay, sarcasm, and informal colloquial tone; adapt idioms naturally."
        case .sitcom:
            return "Situation comedy with recurring ensemble banter. Use brisk, punchy everyday speech, casual register, and natural punchlines."
        case .action:
            return "Fast-paced action film or series. Keep dialogue crisp, direct, and urgent, matching short tactical or high-stakes exchanges."
        case .romance:
            return "Romantic drama or comedy. Preserve warmth, intimacy, emotional vulnerability, and appropriate formal/informal address."
        case .thriller:
            return "Suspense or crime thriller. Maintain tension, guarded or terse phrasing, investigative terminology, and formal/informal distance."
        case .sciFiFantasy:
            return "Science fiction or fantasy. Preserve world-building terms, invented names, and elevated or technical register consistently."
        case .horror:
            return "Horror film or series. Preserve eerie atmosphere, panic, fragmented exclamations, and stark, unsettling phrasing."
        case .documentary:
            return "Documentary narration and interviews. Use clear, accurate, informative phrasing; distinguish formal narration from natural interviewee speech."
        case .animation:
            return "Animated film or series. Keep dialogue lively, expressive, and accessible, matching playful or heightened character voices."
        }
    }
}

enum TranslationContextHelper {
    private static let releaseTokens: Set<String> = [
        "1080p", "720p", "2160p", "480p", "4k", "8k",
        "web-dl", "webdl", "webrip", "web",
        "bluray", "blu-ray", "bdrip", "brrip",
        "hdtv", "dvdrip", "dvd", "hdrip", "cam", "ts",
        "x264", "x265", "h264", "h265", "hevc", "avc", "xvid", "divx",
        "aac", "ac3", "dts", "ddp5", "dd5", "atmos", "truehd", "flac", "mp3",
        "remux", "proper", "repack", "extended", "unrated", "hdr", "hdr10", "dv", "10bit"
    ]

    private static let isoLanguageCodes: Set<String> = Set(Locale.LanguageCode.isoLanguageCodes.map { $0.identifier.lowercased() })

    static func cleanedTitleHint(from url: URL?) -> String? {
        guard let url else { return nil }
        let stem = url.pathExtension.lowercased() == "srt"
            ? url.deletingPathExtension().lastPathComponent
            : url.lastPathComponent

        let spaced = stem
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")

        var tokens = spaced
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        if tokens.count > 1,
           let last = tokens.last,
           last.count == 2,
           isoLanguageCodes.contains(last.lowercased()) {
            tokens.removeLast()
        }

        let filtered = tokens.filter { !releaseTokens.contains($0.lowercased()) }
        let result = filtered.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    static func detectionPrompt(filename: String?, sampleLines: [String]) -> String {
        var parts: [String] = [
            "Analyze the following subtitle metadata and opening dialogue lines, and summarize the film or TV show context in 1 to 3 concise sentences.",
            "Include: likely title (if recognizable from the filename), genre, era or setting, and typical speaker tone/register (e.g. formal vs. informal address, slang, humor)."
        ]

        if let filename = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !filename.isEmpty {
            parts.append("Filename: \(filename)")
        }

        let cleanedSamples = sampleLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanedSamples.isEmpty {
            parts.append("Opening dialogue lines:\n" + cleanedSamples.joined(separator: "\n"))
        }

        parts.append("Respond with only the concise context summary, no preamble or bullet points.")
        return parts.joined(separator: "\n\n")
    }
}
