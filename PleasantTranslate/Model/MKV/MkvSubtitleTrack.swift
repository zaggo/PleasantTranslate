//
//  MkvSubtitleTrack.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 29.12.26.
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

enum MkvSubtitleCodec: String, Codable, Hashable {
    case srt = "S_TEXT/UTF8"
    case ass = "S_TEXT/ASS"
    case ssa = "S_TEXT/SSA"
    case webvtt = "S_TEXT/WEBVTT"
    case pgs = "S_HDMV/PGS"
    case vobsub = "S_VOBSUB"
    case unknown

    init(codecID: String) {
        self = MkvSubtitleCodec(rawValue: codecID) ?? .unknown
    }

    var isTextSupported: Bool {
        switch self {
        case .srt, .ass, .ssa, .webvtt:
            return true
        case .pgs, .vobsub, .unknown:
            return false
        }
    }

    var shortDisplayName: String {
        switch self {
        case .srt:
            return "SRT"
        case .ass:
            return "ASS"
        case .ssa:
            return "SSA"
        case .webvtt:
            return "WebVTT"
        case .pgs:
            return "PGS"
        case .vobsub:
            return "VobSub"
        case .unknown:
            return "Unknown"
        }
    }
}

struct MkvSubtitleTrack: Identifiable, Codable, Hashable {
    var id: Int { trackNumber }

    let trackNumber: Int
    let trackUID: UInt64?
    let codecID: String
    let codec: MkvSubtitleCodec
    let name: String?
    let language: String
    let languageIETF: String?
    let isDefault: Bool
    let isForced: Bool
    let hasZlibCompression: Bool
    let unsupportedCompressionAlgorithm: UInt64?

    init(
        trackNumber: Int,
        trackUID: UInt64? = nil,
        codecID: String,
        codec: MkvSubtitleCodec,
        name: String? = nil,
        language: String = "eng",
        languageIETF: String? = nil,
        isDefault: Bool = true,
        isForced: Bool = false,
        hasZlibCompression: Bool = false,
        unsupportedCompressionAlgorithm: UInt64? = nil
    ) {
        self.trackNumber = trackNumber
        self.trackUID = trackUID
        self.codecID = codecID
        self.codec = codec
        self.name = name
        self.language = language
        self.languageIETF = languageIETF
        self.isDefault = isDefault
        self.isForced = isForced
        self.hasZlibCompression = hasZlibCompression
        self.unsupportedCompressionAlgorithm = unsupportedCompressionAlgorithm
    }

    var displayName: String {
        let langCode = languageIETF ?? language
        let localizedLang = Locale.current.localizedString(forLanguageCode: langCode) ?? langCode
        var parts = ["Track \(trackNumber): \(localizedLang)"]
        if let name, !name.isEmpty {
            parts.append("— \(name)")
        }
        parts.append("(\(codec.shortDisplayName))")
        if isDefault {
            parts.append("[Default]")
        }
        if isForced {
            parts.append("[Forced]")
        }
        if !codec.isTextSupported {
            parts.append("(Image-based, not supported)")
        }
        return parts.joined(separator: " ")
    }
}

enum MkvReaderError: Error, LocalizedError, Equatable {
    case invalidMatroskaFile
    case unexpectedEOF
    case invalidVint
    case unsupportedCompression(UInt64)
    case trackNotFound(Int)
    case unsupportedCodec(String)

    var errorDescription: String? {
        switch self {
        case .invalidMatroskaFile:
            return NSLocalizedString("The file is not a valid Matroska (MKV) file.", comment: "")
        case .unexpectedEOF:
            return NSLocalizedString("Unexpected end of MKV file.", comment: "")
        case .invalidVint:
            return NSLocalizedString("Invalid EBML variable-length integer.", comment: "")
        case .unsupportedCompression(let algo):
            return String(
                format: NSLocalizedString("Unsupported MKV track compression algorithm (%llu).", comment: ""),
                algo
            )
        case .trackNotFound(let trackNumber):
            return String(
                format: NSLocalizedString("MKV subtitle track %d was not found.", comment: ""),
                trackNumber
            )
        case .unsupportedCodec(let codecID):
            return String(
                format: NSLocalizedString("Unsupported MKV subtitle codec: %@.", comment: ""),
                codecID
            )
        }
    }
}
