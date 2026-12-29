//
//  MkvSubtitleReader.swift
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

struct MkvSubtitleReader {
    private enum ElementID {
        static let ebml: UInt32 = 0x1A45DFA3
        static let docType: UInt32 = 0x4282
        static let segment: UInt32 = 0x18538067

        static let seekHead: UInt32 = 0x114D9B74
        static let seek: UInt32 = 0x4DBB
        static let seekID: UInt32 = 0x53AB
        static let seekPosition: UInt32 = 0x53AC

        static let info: UInt32 = 0x1549A966
        static let tracks: UInt32 = 0x1654AE6B
        static let cluster: UInt32 = 0x1F43B675

        static let trackEntry: UInt32 = 0xAE
        static let trackNumber: UInt32 = 0xD7
        static let trackUID: UInt32 = 0x73C5
        static let trackType: UInt32 = 0x83
        static let flagDefault: UInt32 = 0x88
        static let flagForced: UInt32 = 0x55AA
        static let name: UInt32 = 0x536E
        static let language: UInt32 = 0x22B59C
        static let languageIETF: UInt32 = 0x22B59D
        static let codecID: UInt32 = 0x86

        static let contentEncodings: UInt32 = 0x6D80
        static let contentEncoding: UInt32 = 0x6240
        static let contentEncodingType: UInt32 = 0x5033
        static let contentCompression: UInt32 = 0x5034
        static let contentCompAlgo: UInt32 = 0x4254
    }

    private static let subtitleTrackType: UInt64 = 0x11
    private static let maxMetadataStringLength: UInt64 = 65_536

    static func scanTracks(from url: URL) throws -> [MkvSubtitleTrack] {
        let reader = try EbmlReader(url: url)
        let segmentHeader = try readAndValidateContainerHeader(reader: reader)

        let segmentStart = segmentHeader.dataOffset
        let segmentEnd = min(segmentHeader.endOffset ?? reader.fileSize, reader.fileSize)

        var offset = segmentStart
        while offset < segmentEnd {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? segmentEnd, segmentEnd)

            switch header.id {
            case ElementID.seekHead:
                if let tracksOffset = try findTracksOffsetInSeekHead(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    segmentDataOffset: segmentStart
                ) {
                    let tracksHeader = try reader.readHeader(at: tracksOffset)
                    if tracksHeader.id == ElementID.tracks {
                        let tracksEnd = min(tracksHeader.endOffset ?? segmentEnd, segmentEnd)
                        return try parseTracks(reader: reader, start: tracksHeader.dataOffset, end: tracksEnd)
                    }
                }
            case ElementID.tracks:
                return try parseTracks(reader: reader, start: header.dataOffset, end: elementEnd)
            default:
                break
            }

            guard let knownEnd = header.endOffset else {
                break
            }
            offset = knownEnd
        }

        return []
    }

    // MARK: - Header Validation

    private static func readAndValidateContainerHeader(reader: EbmlReader) throws -> EbmlElementHeader {
        let ebmlHeader: EbmlElementHeader
        do {
            ebmlHeader = try reader.readHeader(at: 0)
        } catch {
            throw MkvReaderError.invalidMatroskaFile
        }

        guard ebmlHeader.id == ElementID.ebml, let ebmlEnd = ebmlHeader.endOffset, ebmlEnd <= reader.fileSize else {
            throw MkvReaderError.invalidMatroskaFile
        }

        var docType = "matroska"
        var offset = ebmlHeader.dataOffset
        while offset < ebmlEnd {
            let child = try reader.readHeader(at: offset)
            guard let childEnd = child.endOffset, childEnd <= ebmlEnd else {
                throw MkvReaderError.invalidMatroskaFile
            }
            if child.id == ElementID.docType, let size = child.dataSize {
                let capped = Int(min(size, maxMetadataStringLength))
                docType = try reader.readString(at: child.dataOffset, length: capped)
            }
            offset = childEnd
        }

        guard docType == "matroska" || docType == "webm" else {
            throw MkvReaderError.invalidMatroskaFile
        }

        var segmentOffset = ebmlEnd
        while segmentOffset < reader.fileSize {
            let header = try reader.readHeader(at: segmentOffset)
            if header.id == ElementID.segment {
                return header
            }
            guard let nextOffset = header.endOffset else {
                throw MkvReaderError.invalidMatroskaFile
            }
            segmentOffset = nextOffset
        }

        throw MkvReaderError.invalidMatroskaFile
    }

    // MARK: - SeekHead Parsing

    private static func findTracksOffsetInSeekHead(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        segmentDataOffset: UInt64
    ) throws -> UInt64? {
        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            if header.id == ElementID.seek {
                if let tracksOffset = try parseSeekEntry(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    segmentDataOffset: segmentDataOffset
                ) {
                    return tracksOffset
                }
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }
        return nil
    }

    private static func parseSeekEntry(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        segmentDataOffset: UInt64
    ) throws -> UInt64? {
        var targetID: UInt32?
        var position: UInt64?

        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            if let size = header.dataSize {
                switch header.id {
                case ElementID.seekID where size <= 4:
                    let rawID = try reader.readUInt(at: header.dataOffset, length: Int(size))
                    targetID = UInt32(rawID)
                case ElementID.seekPosition where size <= 8:
                    position = try reader.readUInt(at: header.dataOffset, length: Int(size))
                default:
                    break
                }
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        guard targetID == ElementID.tracks, let position else {
            return nil
        }
        return segmentDataOffset + position
    }

    // MARK: - Tracks Parsing

    private static func parseTracks(reader: EbmlReader, start: UInt64, end: UInt64) throws -> [MkvSubtitleTrack] {
        var tracks: [MkvSubtitleTrack] = []
        var offset = start

        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            if header.id == ElementID.trackEntry {
                if let track = try parseTrackEntry(reader: reader, start: header.dataOffset, end: elementEnd) {
                    tracks.append(track)
                }
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        return tracks
    }

    private static func parseTrackEntry(reader: EbmlReader, start: UInt64, end: UInt64) throws -> MkvSubtitleTrack? {
        var trackNumber: Int?
        var trackUID: UInt64?
        var trackType: UInt64?
        var isDefault = true
        var isForced = false
        var name: String?
        var language = "eng"
        var languageIETF: String?
        var codecID = ""
        var compressionInfo: (hasZlib: Bool, unsupportedAlgo: UInt64?) = (false, nil)

        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            switch header.id {
            case ElementID.trackNumber:
                if let size = header.dataSize {
                    trackNumber = Int(try reader.readUInt(at: header.dataOffset, length: Int(size)))
                }
            case ElementID.trackUID:
                if let size = header.dataSize {
                    trackUID = try reader.readUInt(at: header.dataOffset, length: Int(size))
                }
            case ElementID.trackType:
                if let size = header.dataSize {
                    trackType = try reader.readUInt(at: header.dataOffset, length: Int(size))
                }
            case ElementID.flagDefault:
                if let size = header.dataSize {
                    isDefault = try reader.readUInt(at: header.dataOffset, length: Int(size)) != 0
                }
            case ElementID.flagForced:
                if let size = header.dataSize {
                    isForced = try reader.readUInt(at: header.dataOffset, length: Int(size)) != 0
                }
            case ElementID.name:
                if let size = header.dataSize {
                    let capped = Int(min(size, maxMetadataStringLength))
                    name = try reader.readString(at: header.dataOffset, length: capped)
                }
            case ElementID.language:
                if let size = header.dataSize {
                    let capped = Int(min(size, maxMetadataStringLength))
                    let parsed = try reader.readString(at: header.dataOffset, length: capped)
                    if !parsed.isEmpty {
                        language = parsed
                    }
                }
            case ElementID.languageIETF:
                if let size = header.dataSize {
                    let capped = Int(min(size, maxMetadataStringLength))
                    let parsed = try reader.readString(at: header.dataOffset, length: capped)
                    if !parsed.isEmpty {
                        languageIETF = parsed
                    }
                }
            case ElementID.codecID:
                if let size = header.dataSize {
                    let capped = Int(min(size, maxMetadataStringLength))
                    codecID = try reader.readString(at: header.dataOffset, length: capped)
                }
            case ElementID.contentEncodings:
                compressionInfo = try parseContentEncodings(reader: reader, start: header.dataOffset, end: elementEnd)
            default:
                break
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        guard trackType == subtitleTrackType, let trackNumber else {
            return nil
        }

        return MkvSubtitleTrack(
            trackNumber: trackNumber,
            trackUID: trackUID,
            codecID: codecID,
            codec: MkvSubtitleCodec(codecID: codecID),
            name: name,
            language: language,
            languageIETF: languageIETF,
            isDefault: isDefault,
            isForced: isForced,
            hasZlibCompression: compressionInfo.hasZlib,
            unsupportedCompressionAlgorithm: compressionInfo.unsupportedAlgo
        )
    }

    private static func parseContentEncodings(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64
    ) throws -> (hasZlib: Bool, unsupportedAlgo: UInt64?) {
        var hasZlib = false
        var offset = start

        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            if header.id == ElementID.contentEncoding {
                let result = try parseContentEncoding(reader: reader, start: header.dataOffset, end: elementEnd)
                if let unsupportedAlgo = result.unsupportedAlgo {
                    return (hasZlib, unsupportedAlgo)
                }
                if result.hasZlib {
                    hasZlib = true
                }
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        return (hasZlib, nil)
    }

    private static func parseContentEncoding(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64
    ) throws -> (hasZlib: Bool, unsupportedAlgo: UInt64?) {
        var encodingType: UInt64 = 0
        var compAlgo: UInt64?
        var offset = start

        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            switch header.id {
            case ElementID.contentEncodingType:
                if let size = header.dataSize {
                    encodingType = try reader.readUInt(at: header.dataOffset, length: Int(size))
                }
            case ElementID.contentCompression:
                compAlgo = try parseContentCompression(reader: reader, start: header.dataOffset, end: elementEnd)
            default:
                break
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        if encodingType != 0 {
            return (false, encodingType)
        }
        if let compAlgo {
            if compAlgo == 0 {
                return (true, nil)
            } else {
                return (false, compAlgo)
            }
        }
        return (false, nil)
    }

    private static func parseContentCompression(reader: EbmlReader, start: UInt64, end: UInt64) throws -> UInt64 {
        var algo: UInt64 = 0
        var offset = start

        while offset < end {
            let header = try reader.readHeader(at: offset)
            if header.id == ElementID.contentCompAlgo, let size = header.dataSize {
                algo = try reader.readUInt(at: header.dataOffset, length: Int(size))
            }
            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        return algo
    }
}
