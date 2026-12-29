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
        static let timestampScale: UInt32 = 0x2AD7B1
        static let tracks: UInt32 = 0x1654AE6B
        static let cluster: UInt32 = 0x1F43B675
        static let clusterTimestamp: UInt32 = 0xE7
        static let blockGroup: UInt32 = 0xA0
        static let block: UInt32 = 0xA1
        static let blockDuration: UInt32 = 0x9B
        static let simpleBlock: UInt32 = 0xA3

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

    private struct RawCue {
        let startMs: Int64
        var endMs: Int64?
        let text: String
    }

    private struct ResolvedCue {
        let startMs: Int64
        let endMs: Int64
        let text: String
    }

    private static let subtitleTrackType: UInt64 = 0x11
    private static let maxMetadataStringLength: UInt64 = 65_536
    private static let defaultTimestampScale: UInt64 = 1_000_000
    private static let fallbackDurationMs: Int64 = 2_000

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
                let offsets = try findOffsetsInSeekHead(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    segmentDataOffset: segmentStart,
                    targetIDs: [ElementID.tracks]
                )
                if let tracksOffset = offsets[ElementID.tracks] {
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

    static func extractSubtitles(
        from url: URL,
        trackNumber: Int,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> String {
        let reader = try EbmlReader(url: url)
        let totalSize = max(reader.fileSize, 1)
        let reportStep = max(totalSize / 200, 65_536)
        var nextReportOffset: UInt64 = 0
        onProgress?(0)
        let segmentHeader = try readAndValidateContainerHeader(reader: reader)

        let segmentStart = segmentHeader.dataOffset
        let segmentEnd = min(segmentHeader.endOffset ?? reader.fileSize, reader.fileSize)

        var timestampScale = defaultTimestampScale
        var hasParsedInfo = false
        var targetTrack: MkvSubtitleTrack?
        var rawCues: [RawCue] = []

        var offset = segmentStart
        while offset < segmentEnd {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? segmentEnd, segmentEnd)

            switch header.id {
            case ElementID.seekHead:
                let offsets = try findOffsetsInSeekHead(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    segmentDataOffset: segmentStart,
                    targetIDs: [ElementID.info, ElementID.tracks]
                )
                if !hasParsedInfo, let infoOffset = offsets[ElementID.info] {
                    let infoHeader = try reader.readHeader(at: infoOffset)
                    if infoHeader.id == ElementID.info {
                        let infoEnd = min(infoHeader.endOffset ?? segmentEnd, segmentEnd)
                        timestampScale = try parseInfo(reader: reader, start: infoHeader.dataOffset, end: infoEnd)
                        hasParsedInfo = true
                    }
                }
                if targetTrack == nil, let tracksOffset = offsets[ElementID.tracks] {
                    let tracksHeader = try reader.readHeader(at: tracksOffset)
                    if tracksHeader.id == ElementID.tracks {
                        let tracksEnd = min(tracksHeader.endOffset ?? segmentEnd, segmentEnd)
                        let tracks = try parseTracks(reader: reader, start: tracksHeader.dataOffset, end: tracksEnd)
                        targetTrack = try validateTargetTrack(tracks: tracks, trackNumber: trackNumber)
                    }
                }
            case ElementID.info:
                if !hasParsedInfo {
                    timestampScale = try parseInfo(reader: reader, start: header.dataOffset, end: elementEnd)
                    hasParsedInfo = true
                }
            case ElementID.tracks:
                if targetTrack == nil {
                    let tracks = try parseTracks(reader: reader, start: header.dataOffset, end: elementEnd)
                    targetTrack = try validateTargetTrack(tracks: tracks, trackNumber: trackNumber)
                }
            case ElementID.cluster:
                if targetTrack == nil {
                    let metadata = try scanMetadataAhead(
                        reader: reader,
                        from: offset,
                        segmentEnd: segmentEnd,
                        hasParsedInfo: hasParsedInfo,
                        existingTimestampScale: timestampScale
                    )
                    timestampScale = metadata.timestampScale
                    hasParsedInfo = true
                    targetTrack = try validateTargetTrack(tracks: metadata.tracks, trackNumber: trackNumber)
                }
                guard let track = targetTrack else {
                    throw MkvReaderError.trackNotFound(trackNumber)
                }
                let nextOffset = try parseCluster(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    hasKnownSize: header.endOffset != nil,
                    timestampScale: timestampScale,
                    targetTrack: track,
                    cues: &rawCues,
                    onBlockOffset: { blockOffset in
                        if blockOffset >= nextReportOffset {
                            onProgress?(min(Double(blockOffset) / Double(totalSize), 1.0))
                            nextReportOffset = blockOffset + reportStep
                        }
                    }
                )
                if header.endOffset == nil {
                    offset = nextOffset
                    continue
                }
            default:
                break
            }

            guard let knownEnd = header.endOffset else {
                break
            }
            offset = knownEnd
        }

        if targetTrack == nil {
            throw MkvReaderError.trackNotFound(trackNumber)
        }

        onProgress?(1.0)
        return formatSrt(cues: rawCues)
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

    private static func findOffsetsInSeekHead(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        segmentDataOffset: UInt64,
        targetIDs: Set<UInt32>
    ) throws -> [UInt32: UInt64] {
        var found: [UInt32: UInt64] = [:]
        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            if header.id == ElementID.seek {
                if let (id, absoluteOffset) = try parseSeekEntry(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    segmentDataOffset: segmentDataOffset,
                    targetIDs: targetIDs
                ) {
                    found[id] = absoluteOffset
                    if found.count == targetIDs.count {
                        break
                    }
                }
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }
        return found
    }

    private static func parseSeekEntry(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        segmentDataOffset: UInt64,
        targetIDs: Set<UInt32>
    ) throws -> (UInt32, UInt64)? {
        var targetID: UInt32?
        var position: UInt64?

        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)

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

        guard let targetID, targetIDs.contains(targetID), let position else {
            return nil
        }
        return (targetID, segmentDataOffset + position)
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

    // MARK: - Info & Track Validation

    private static func parseInfo(reader: EbmlReader, start: UInt64, end: UInt64) throws -> UInt64 {
        var scale = defaultTimestampScale
        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            if header.id == ElementID.timestampScale, let size = header.dataSize, size <= 8 {
                let parsed = try reader.readUInt(at: header.dataOffset, length: Int(size))
                if parsed > 0 {
                    scale = parsed
                }
            }
            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }
        return scale
    }

    private static func scanMetadataAhead(
        reader: EbmlReader,
        from startOffset: UInt64,
        segmentEnd: UInt64,
        hasParsedInfo: Bool,
        existingTimestampScale: UInt64
    ) throws -> (tracks: [MkvSubtitleTrack], timestampScale: UInt64) {
        var timestampScale = existingTimestampScale
        var parsedInfo = hasParsedInfo
        var tracks: [MkvSubtitleTrack] = []
        var foundTracks = false

        var offset = startOffset
        while offset < segmentEnd {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? segmentEnd, segmentEnd)
            switch header.id {
            case ElementID.info where !parsedInfo:
                timestampScale = try parseInfo(reader: reader, start: header.dataOffset, end: elementEnd)
                parsedInfo = true
            case ElementID.tracks where !foundTracks:
                tracks = try parseTracks(reader: reader, start: header.dataOffset, end: elementEnd)
                foundTracks = true
            default:
                break
            }
            if parsedInfo && foundTracks {
                break
            }
            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        return (tracks, timestampScale)
    }

    private static func validateTargetTrack(tracks: [MkvSubtitleTrack], trackNumber: Int) throws -> MkvSubtitleTrack {
        guard let track = tracks.first(where: { $0.trackNumber == trackNumber }) else {
            throw MkvReaderError.trackNotFound(trackNumber)
        }
        if let unsupportedAlgo = track.unsupportedCompressionAlgorithm {
            throw MkvReaderError.unsupportedCompression(unsupportedAlgo)
        }
        guard track.codec.isTextSupported else {
            throw MkvReaderError.unsupportedCodec(track.codecID)
        }
        return track
    }

    // MARK: - Cluster & Block Streaming

    private static let clusterChildIDs: Set<UInt32> = [
        ElementID.clusterTimestamp,
        ElementID.blockGroup,
        ElementID.simpleBlock,
        0x5854, // SilentTracks
        0xA7,   // Position
        0xAB,   // PrevSize
        0xAF,   // EncryptedBlock
        0xEC,   // Void
        0xBF    // CRC-32
    ]

    private static func parseCluster(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        hasKnownSize: Bool,
        timestampScale: UInt64,
        targetTrack: MkvSubtitleTrack,
        cues: inout [RawCue],
        onBlockOffset: ((UInt64) -> Void)? = nil
    ) throws -> UInt64 {
        var clusterTimestamp: UInt64 = 0
        var offset = start

        while offset < end {
            onBlockOffset?(offset)
            let header = try reader.readHeader(at: offset)
            if !hasKnownSize && !clusterChildIDs.contains(header.id) {
                return offset
            }
            let elementEnd = min(header.endOffset ?? end, end)

            switch header.id {
            case ElementID.clusterTimestamp:
                if let size = header.dataSize, size <= 8 {
                    clusterTimestamp = try reader.readUInt(at: header.dataOffset, length: Int(size))
                }
            case ElementID.blockGroup:
                try parseBlockGroup(
                    reader: reader,
                    start: header.dataOffset,
                    end: elementEnd,
                    clusterTimestamp: clusterTimestamp,
                    timestampScale: timestampScale,
                    targetTrack: targetTrack,
                    cues: &cues
                )
            case ElementID.simpleBlock:
                if let knownEnd = header.endOffset {
                    try parseBlock(
                        reader: reader,
                        start: header.dataOffset,
                        end: min(knownEnd, end),
                        clusterTimestamp: clusterTimestamp,
                        timestampScale: timestampScale,
                        durationTicks: nil,
                        targetTrack: targetTrack,
                        cues: &cues
                    )
                }
            default:
                break
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        return end
    }

    private static func parseBlockGroup(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        clusterTimestamp: UInt64,
        timestampScale: UInt64,
        targetTrack: MkvSubtitleTrack,
        cues: inout [RawCue]
    ) throws {
        var blockRange: (start: UInt64, end: UInt64)?
        var durationTicks: UInt64?

        var offset = start
        while offset < end {
            let header = try reader.readHeader(at: offset)
            let elementEnd = min(header.endOffset ?? end, end)

            switch header.id {
            case ElementID.block:
                blockRange = (header.dataOffset, elementEnd)
            case ElementID.blockDuration:
                if let size = header.dataSize, size <= 8 {
                    durationTicks = try reader.readUInt(at: header.dataOffset, length: Int(size))
                }
            default:
                break
            }

            guard let knownEnd = header.endOffset else { break }
            offset = knownEnd
        }

        if let blockRange {
            try parseBlock(
                reader: reader,
                start: blockRange.start,
                end: blockRange.end,
                clusterTimestamp: clusterTimestamp,
                timestampScale: timestampScale,
                durationTicks: durationTicks,
                targetTrack: targetTrack,
                cues: &cues
            )
        }
    }

    private static func parseBlock(
        reader: EbmlReader,
        start: UInt64,
        end: UInt64,
        clusterTimestamp: UInt64,
        timestampScale: UInt64,
        durationTicks: UInt64?,
        targetTrack: MkvSubtitleTrack,
        cues: inout [RawCue]
    ) throws {
        let (blockTrackNumber, trackVintLength) = try reader.readVint(at: start, maskLeadingBit: true)
        guard Int(blockTrackNumber) == targetTrack.trackNumber else {
            return
        }

        let headerEnd = start + UInt64(trackVintLength) + 3
        guard headerEnd <= end else {
            throw MkvReaderError.unexpectedEOF
        }

        let rawRelative = try reader.readUInt(at: start + UInt64(trackVintLength), length: 2)
        let relativeTimestamp = Int16(bitPattern: UInt16(rawRelative))
        let flags = UInt8(try reader.readUInt(at: start + UInt64(trackVintLength) + 2, length: 1))
        let lacingMode = (flags & 0x06) >> 1

        let frames = try extractLacedFrames(
            reader: reader,
            payloadStart: headerEnd,
            blockEnd: end,
            lacingMode: lacingMode
        )

        let timestampTicks = Int64(clusterTimestamp) + Int64(relativeTimestamp)
        let startMs = max(0, (timestampTicks * Int64(timestampScale)) / 1_000_000)
        let endMs: Int64? = durationTicks.map { ticks in
            let durationMs = max(0, (Int64(ticks) * Int64(timestampScale)) / 1_000_000)
            return startMs + durationMs
        }

        for frame in frames {
            let payload = targetTrack.hasZlibCompression ? try decompressZlib(frame) : frame
            guard let rawText = String(data: payload, encoding: .utf8) else { continue }
            let normalized = normalizeSubtitleText(rawText, codec: targetTrack.codec)
            if !normalized.isEmpty {
                cues.append(RawCue(startMs: startMs, endMs: endMs, text: normalized))
            }
        }
    }

    private static func extractLacedFrames(
        reader: EbmlReader,
        payloadStart: UInt64,
        blockEnd: UInt64,
        lacingMode: UInt8
    ) throws -> [Data] {
        guard payloadStart <= blockEnd else {
            throw MkvReaderError.unexpectedEOF
        }
        let totalLength = Int(blockEnd - payloadStart)
        if lacingMode == 0 {
            return [try reader.readData(at: payloadStart, length: totalLength)]
        }

        guard totalLength >= 1 else {
            throw MkvReaderError.unexpectedEOF
        }
        let frameCount = Int(try reader.readUInt(at: payloadStart, length: 1)) + 1
        var cursor = payloadStart + 1

        if frameCount == 1 {
            return [try reader.readData(at: cursor, length: Int(blockEnd - cursor))]
        }

        var frameSizes: [Int] = []
        frameSizes.reserveCapacity(frameCount)

        switch lacingMode {
        case 1: // Xiph lacing
            for _ in 0..<(frameCount - 1) {
                var size = 0
                while cursor < blockEnd {
                    let byte = Int(try reader.readUInt(at: cursor, length: 1))
                    cursor += 1
                    size += byte
                    if byte < 0xFF {
                        break
                    }
                }
                frameSizes.append(size)
            }
            let remaining = Int(blockEnd - cursor)
            guard remaining >= 0 else { throw MkvReaderError.unexpectedEOF }
            frameSizes.append(remaining)

        case 2: // Fixed-size lacing
            let remaining = Int(blockEnd - cursor)
            guard remaining % frameCount == 0 else {
                throw MkvReaderError.invalidMatroskaFile
            }
            let frameSize = remaining / frameCount
            for _ in 0..<frameCount {
                frameSizes.append(frameSize)
            }

        case 3: // EBML lacing
            let (firstSize, firstLen) = try reader.readVint(at: cursor, maskLeadingBit: true)
            cursor += UInt64(firstLen)
            var currentSize = Int64(firstSize)
            frameSizes.append(Int(currentSize))

            if frameCount > 2 {
                for _ in 1..<(frameCount - 1) {
                    let (delta, deltaLen) = try reader.readSignedVint(at: cursor)
                    cursor += UInt64(deltaLen)
                    currentSize += delta
                    guard currentSize >= 0 else { throw MkvReaderError.invalidVint }
                    frameSizes.append(Int(currentSize))
                }
            }
            let remaining = Int(blockEnd - cursor)
            guard remaining >= 0 else { throw MkvReaderError.unexpectedEOF }
            frameSizes.append(remaining)

        default:
            return [try reader.readData(at: payloadStart, length: totalLength)]
        }

        // Subtract header bytes already consumed from total for Xiph/EBML last frame calculation
        // Note: `remaining` above is `Int(blockEnd - cursor)`, which includes all frame payloads.
        // For Xiph/EBML, the last frame size is total remaining minus sum of preceding frames.
        if lacingMode == 1 || lacingMode == 3 {
            let precedingSum = frameSizes.dropLast().reduce(0, +)
            let lastSize = frameSizes[frameSizes.count - 1] - precedingSum
            guard lastSize >= 0 else { throw MkvReaderError.unexpectedEOF }
            frameSizes[frameSizes.count - 1] = lastSize
        }

        var frames: [Data] = []
        frames.reserveCapacity(frameCount)
        for size in frameSizes {
            guard cursor + UInt64(size) <= blockEnd else {
                throw MkvReaderError.unexpectedEOF
            }
            frames.append(try reader.readData(at: cursor, length: size))
            cursor += UInt64(size)
        }
        return frames
    }

    // MARK: - Decompression & Text Normalization

    private static func decompressZlib(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return data }

        // Matroska zlib (ContentCompAlgo = 0) wraps raw deflate in a standard zlib header (0x78 ...)
        // and a 4-byte Adler-32 trailer, whereas Apple's `.zlib` expects raw deflate.
        if data.count >= 6, (data[data.startIndex] & 0x0F) == 0x08 {
            let hasDict = (data[data.startIndex + 1] & 0x20) != 0
            let headerSize = hasDict ? 6 : 2
            let trailerSize = 4
            if data.count > headerSize + trailerSize {
                let rawDeflate = data.subdata(in: (data.startIndex + headerSize)..<(data.endIndex - trailerSize))
                if let decompressed = try? (rawDeflate as NSData).decompressed(using: .zlib) as Data {
                    return decompressed
                }
            }
        }

        return try (data as NSData).decompressed(using: .zlib) as Data
    }

    private static func normalizeSubtitleText(_ text: String, codec: MkvSubtitleCodec) -> String {
        let unifiedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        switch codec {
        case .srt:
            return unifiedNewlines.trimmingCharacters(in: .whitespacesAndNewlines)

        case .ass, .ssa:
            let dialogueBody = stripAssPrefix(unifiedNewlines)
            return dialogueBody
                .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)

        case .webvtt:
            return unifiedNewlines
                .replacingOccurrences(of: "<(?!/?(?:i|b|u)>)[^>]+>", with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)

        case .pgs, .vobsub, .unknown:
            return ""
        }
    }

    private static func stripAssPrefix(_ text: String) -> String {
        // Matroska ASS/SSA block payload has 8 comma-separated fields before Dialogue text:
        // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
        var commaCount = 0
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "," {
                commaCount += 1
                if commaCount == 8 {
                    let nextIndex = text.index(after: index)
                    return String(text[nextIndex...])
                }
            }
            index = text.index(after: index)
        }
        return text
    }

    // MARK: - SRT Formatting

    private static func formatSrt(cues: [RawCue]) -> String {
        guard !cues.isEmpty else { return "" }

        let sortedByStart = cues.sorted { lhs, rhs in
            if lhs.startMs != rhs.startMs {
                return lhs.startMs < rhs.startMs
            }
            return (lhs.endMs ?? Int64.max) < (rhs.endMs ?? Int64.max)
        }

        var resolved: [ResolvedCue] = []
        resolved.reserveCapacity(sortedByStart.count)

        for index in sortedByStart.indices {
            let cue = sortedByStart[index]
            let endMs: Int64
            if let explicitEnd = cue.endMs {
                endMs = explicitEnd
            } else if index + 1 < sortedByStart.count, sortedByStart[index + 1].startMs > cue.startMs {
                endMs = min(sortedByStart[index + 1].startMs, cue.startMs + fallbackDurationMs)
            } else {
                endMs = cue.startMs + fallbackDurationMs
            }
            resolved.append(ResolvedCue(startMs: cue.startMs, endMs: endMs, text: cue.text))
        }

        let finalSorted = resolved.sorted { lhs, rhs in
            if lhs.startMs != rhs.startMs {
                return lhs.startMs < rhs.startMs
            }
            return lhs.endMs < rhs.endMs
        }

        let blocks = finalSorted.enumerated().map { idx, cue in
            "\(idx + 1)\n\(formatSrtTimestamp(cue.startMs)) --> \(formatSrtTimestamp(cue.endMs))\n\(cue.text)"
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private static func formatSrtTimestamp(_ ms: Int64) -> String {
        let clamped = max(0, ms)
        let hours = clamped / 3_600_000
        let minutes = (clamped % 3_600_000) / 60_000
        let seconds = (clamped % 60_000) / 1_000
        let millis = clamped % 1_000
        return String(format: "%02lld:%02lld:%02lld,%03lld", hours, minutes, seconds, millis)
    }
}
