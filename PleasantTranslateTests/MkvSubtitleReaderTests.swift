//
//  MkvSubtitleReaderTests.swift
//  PleasantTranslateTests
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

import XCTest
@testable import PleasantTranslate

final class MkvSubtitleReaderTests: XCTestCase {
    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempFiles.removeAll()
        super.tearDown()
    }

    // MARK: - EBML Binary Builder Helpers

    private func makeTempFile(data: Data, ext: String = "mkv") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try data.write(to: url)
        tempFiles.append(url)
        return url
    }

    private func encodeElementID(_ id: UInt32) -> Data {
        if id <= 0xFF {
            return Data([UInt8(id)])
        } else if id <= 0xFFFF {
            return Data([UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)])
        } else if id <= 0xFF_FFFF {
            return Data([
                UInt8((id >> 16) & 0xFF),
                UInt8((id >> 8) & 0xFF),
                UInt8(id & 0xFF)
            ])
        } else {
            return Data([
                UInt8((id >> 24) & 0xFF),
                UInt8((id >> 16) & 0xFF),
                UInt8((id >> 8) & 0xFF),
                UInt8(id & 0xFF)
            ])
        }
    }

    private func encodeVint(_ value: UInt64) -> Data {
        if value < 0x7F {
            return Data([UInt8(value) | 0x80])
        } else if value < 0x3FFF {
            let v = UInt16(value) | 0x4000
            return Data([UInt8(v >> 8), UInt8(v & 0xFF)])
        } else if value < 0x1F_FFFF {
            let v = UInt32(value) | 0x20_0000
            return Data([UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        } else {
            let v = UInt32(value) | 0x1000_0000
            return Data([
                UInt8((v >> 24) & 0xFF),
                UInt8((v >> 16) & 0xFF),
                UInt8((v >> 8) & 0xFF),
                UInt8(v & 0xFF)
            ])
        }
    }

    private func makeEbmlElement(id: UInt32, payload: Data) -> Data {
        var data = encodeElementID(id)
        data.append(encodeVint(UInt64(payload.count)))
        data.append(payload)
        return data
    }

    private func encodeUInt(_ value: UInt64) -> Data {
        if value == 0 {
            return Data([0])
        }
        var bytes: [UInt8] = []
        var remaining = value
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return Data(bytes)
    }

    private func makeEbmlHeader(docType: String = "matroska") -> Data {
        let docTypeElem = makeEbmlElement(id: 0x4282, payload: Data(docType.utf8))
        return makeEbmlElement(id: 0x1A45DFA3, payload: docTypeElem)
    }

    private func makeTrackEntry(
        trackNumber: UInt64,
        trackUID: UInt64? = nil,
        trackType: UInt64 = 0x11,
        codecID: String,
        name: String? = nil,
        language: String? = nil,
        languageIETF: String? = nil,
        isDefault: Bool? = nil,
        isForced: Bool? = nil,
        contentEncodings: Data? = nil
    ) -> Data {
        var payload = Data()
        payload.append(makeEbmlElement(id: 0xD7, payload: encodeUInt(trackNumber)))
        if let trackUID {
            payload.append(makeEbmlElement(id: 0x73C5, payload: encodeUInt(trackUID)))
        }
        payload.append(makeEbmlElement(id: 0x83, payload: encodeUInt(trackType)))
        if let isDefault {
            payload.append(makeEbmlElement(id: 0x88, payload: encodeUInt(isDefault ? 1 : 0)))
        }
        if let isForced {
            payload.append(makeEbmlElement(id: 0x55AA, payload: encodeUInt(isForced ? 1 : 0)))
        }
        if let name {
            payload.append(makeEbmlElement(id: 0x536E, payload: Data(name.utf8)))
        }
        if let language {
            payload.append(makeEbmlElement(id: 0x22B59C, payload: Data(language.utf8)))
        }
        if let languageIETF {
            payload.append(makeEbmlElement(id: 0x22B59D, payload: Data(languageIETF.utf8)))
        }
        payload.append(makeEbmlElement(id: 0x86, payload: Data(codecID.utf8)))
        if let contentEncodings {
            payload.append(contentEncodings)
        }
        return makeEbmlElement(id: 0xAE, payload: payload)
    }

    private func makeContentEncodings(compAlgo: UInt64) -> Data {
        let algoElem = makeEbmlElement(id: 0x4254, payload: encodeUInt(compAlgo))
        let compressionElem = makeEbmlElement(id: 0x5034, payload: algoElem)
        let encodingTypeElem = makeEbmlElement(id: 0x5033, payload: encodeUInt(0))
        let contentEncodingElem = makeEbmlElement(id: 0x6240, payload: encodingTypeElem + compressionElem)
        return makeEbmlElement(id: 0x6D80, payload: contentEncodingElem)
    }

    private func makeInfoElement(timestampScale: UInt64 = 1_000_000) -> Data {
        let scaleElem = makeEbmlElement(id: 0x2AD7B1, payload: encodeUInt(timestampScale))
        return makeEbmlElement(id: 0x1549A966, payload: scaleElem)
    }

    private func makeSeekEntry(targetID: UInt32, position: UInt64) -> Data {
        var payload = Data()
        payload.append(makeEbmlElement(id: 0x53AB, payload: encodeElementID(targetID)))
        payload.append(makeEbmlElement(id: 0x53AC, payload: encodeUInt(position)))
        return makeEbmlElement(id: 0x4DBB, payload: payload)
    }

    private func makeBlockData(
        trackNumber: UInt64,
        relativeTimestamp: Int16,
        flags: UInt8 = 0x00,
        payload: Data
    ) -> Data {
        var data = Data()
        data.append(encodeVint(trackNumber))
        let relUnsigned = UInt16(bitPattern: relativeTimestamp)
        data.append(UInt8(relUnsigned >> 8))
        data.append(UInt8(relUnsigned & 0xFF))
        data.append(flags)
        data.append(payload)
        return data
    }

    private func makeBlockGroup(
        trackNumber: UInt64,
        relativeTimestamp: Int16,
        duration: UInt64?,
        flags: UInt8 = 0x00,
        payload: Data
    ) -> Data {
        var groupPayload = makeEbmlElement(
            id: 0xA1,
            payload: makeBlockData(
                trackNumber: trackNumber,
                relativeTimestamp: relativeTimestamp,
                flags: flags,
                payload: payload
            )
        )
        if let duration {
            groupPayload.append(makeEbmlElement(id: 0x9B, payload: encodeUInt(duration)))
        }
        return makeEbmlElement(id: 0xA0, payload: groupPayload)
    }

    private func makeSimpleBlock(
        trackNumber: UInt64,
        relativeTimestamp: Int16,
        flags: UInt8 = 0x00,
        payload: Data
    ) -> Data {
        makeEbmlElement(
            id: 0xA3,
            payload: makeBlockData(
                trackNumber: trackNumber,
                relativeTimestamp: relativeTimestamp,
                flags: flags,
                payload: payload
            )
        )
    }

    private func makeCluster(timestamp: UInt64, children: [Data]) -> Data {
        var payload = makeEbmlElement(id: 0xE7, payload: encodeUInt(timestamp))
        for child in children {
            payload.append(child)
        }
        return makeEbmlElement(id: 0x1F43B675, payload: payload)
    }

    private func makeXiphLacedPayload(frames: [Data]) -> Data {
        precondition(!frames.isEmpty)
        var data = Data([UInt8(frames.count - 1)])
        for frame in frames.dropLast() {
            var remaining = frame.count
            while remaining >= 255 {
                data.append(0xFF)
                remaining -= 255
            }
            data.append(UInt8(remaining))
        }
        for frame in frames {
            data.append(frame)
        }
        return data
    }

    private func encodeSignedVint(_ value: Int64) -> Data {
        // 1-byte signed VINT range: [-63, 63] (bias = 63)
        precondition(value >= -63 && value <= 63)
        return encodeVint(UInt64(value + 63))
    }

    private func makeEbmlLacedPayload(frames: [Data]) -> Data {
        precondition(!frames.isEmpty)
        var data = Data([UInt8(frames.count - 1)])
        if frames.count >= 2 {
            data.append(encodeVint(UInt64(frames[0].count)))
            var previousSize = Int64(frames[0].count)
            for index in 1..<(frames.count - 1) {
                let currentSize = Int64(frames[index].count)
                data.append(encodeSignedVint(currentSize - previousSize))
                previousSize = currentSize
            }
        }
        for frame in frames {
            data.append(frame)
        }
        return data
    }

    private func makeFixedLacedPayload(frames: [Data]) -> Data {
        precondition(!frames.isEmpty)
        var data = Data([UInt8(frames.count - 1)])
        for frame in frames {
            data.append(frame)
        }
        return data
    }

    private func compressZlib(_ input: Data) throws -> Data {
        let rawDeflate = try (input as NSData).compressed(using: .zlib) as Data
        // Wrap raw deflate in standard zlib header (0x78 0x9C) + 4-byte Adler-32 trailer.
        var s1: UInt32 = 1
        var s2: UInt32 = 0
        for byte in input {
            s1 = (s1 + UInt32(byte)) % 65_521
            s2 = (s2 + s1) % 65_521
        }
        let adler = (s2 << 16) | s1
        var wrapped = Data([0x78, 0x9C])
        wrapped.append(rawDeflate)
        wrapped.append(UInt8((adler >> 24) & 0xFF))
        wrapped.append(UInt8((adler >> 16) & 0xFF))
        wrapped.append(UInt8((adler >> 8) & 0xFF))
        wrapped.append(UInt8(adler & 0xFF))
        return wrapped
    }

    // MARK: - Tests

    func testScanTracksWithSeekHeadFindsTextAndImageTracks() throws {
        let infoData = makeInfoElement(timestampScale: 1_000_000)
        let track1 = makeTrackEntry(
            trackNumber: 1,
            trackUID: 101,
            codecID: "S_TEXT/UTF8",
            name: "English Full",
            language: "eng",
            isDefault: true,
            isForced: false
        )
        let track2 = makeTrackEntry(
            trackNumber: 2,
            trackUID: 102,
            codecID: "S_TEXT/ASS",
            language: "ger",
            isDefault: false,
            isForced: true
        )
        let track3 = makeTrackEntry(
            trackNumber: 3,
            trackUID: 103,
            codecID: "S_HDMV/PGS",
            language: "jpn",
            isDefault: false,
            isForced: false
        )
        var tracksPayload = Data()
        tracksPayload.append(track1)
        tracksPayload.append(track2)
        tracksPayload.append(track3)
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: tracksPayload)

        // Build SeekHead with exact offsets relative to Segment data start.
        // We iterate once with placeholder positions to know SeekHead size, then rebuild.
        let placeholderSeekHead = makeEbmlElement(
            id: 0x114D9B74,
            payload: makeSeekEntry(targetID: 0x1549A966, position: 100)
                + makeSeekEntry(targetID: 0x1654AE6B, position: 200)
        )
        let infoOffset = UInt64(placeholderSeekHead.count)
        let tracksOffset = infoOffset + UInt64(infoData.count)
        let seekHead = makeEbmlElement(
            id: 0x114D9B74,
            payload: makeSeekEntry(targetID: 0x1549A966, position: infoOffset)
                + makeSeekEntry(targetID: 0x1654AE6B, position: tracksOffset)
        )
        XCTAssertEqual(seekHead.count, placeholderSeekHead.count)

        var segmentPayload = Data()
        segmentPayload.append(seekHead)
        segmentPayload.append(infoData)
        segmentPayload.append(tracksData)

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(id: 0x18538067, payload: segmentPayload))

        let url = try makeTempFile(data: fileData)
        let tracks = try MkvSubtitleReader.scanTracks(from: url)

        XCTAssertEqual(tracks.count, 3)
        XCTAssertEqual(tracks.map(\.codec.isTextSupported), [true, true, false])

        XCTAssertEqual(tracks[0].trackNumber, 1)
        XCTAssertEqual(tracks[0].trackUID, 101)
        XCTAssertEqual(tracks[0].codecID, "S_TEXT/UTF8")
        XCTAssertEqual(tracks[0].codec, .srt)
        XCTAssertEqual(tracks[0].name, "English Full")
        XCTAssertEqual(tracks[0].language, "eng")
        XCTAssertTrue(tracks[0].isDefault)
        XCTAssertFalse(tracks[0].isForced)

        XCTAssertEqual(tracks[1].trackNumber, 2)
        XCTAssertEqual(tracks[1].trackUID, 102)
        XCTAssertEqual(tracks[1].codecID, "S_TEXT/ASS")
        XCTAssertEqual(tracks[1].codec, .ass)
        XCTAssertEqual(tracks[1].language, "ger")
        XCTAssertFalse(tracks[1].isDefault)
        XCTAssertTrue(tracks[1].isForced)

        XCTAssertEqual(tracks[2].trackNumber, 3)
        XCTAssertEqual(tracks[2].trackUID, 103)
        XCTAssertEqual(tracks[2].codecID, "S_HDMV/PGS")
        XCTAssertEqual(tracks[2].codec, .pgs)
        XCTAssertEqual(tracks[2].language, "jpn")
    }

    func testScanTracksWithoutSeekHeadFallsBackToSequentialScan() throws {
        let infoData = makeInfoElement(timestampScale: 1_000_000)
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "eng",
            isDefault: true
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let clusterData = makeEbmlElement(
            id: 0x1F43B675,
            payload: makeEbmlElement(id: 0xE7, payload: encodeUInt(0))
        )

        var segmentPayload = Data()
        segmentPayload.append(infoData)
        segmentPayload.append(tracksData)
        segmentPayload.append(clusterData)

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(id: 0x18538067, payload: segmentPayload))

        let url = try makeTempFile(data: fileData)
        let tracks = try MkvSubtitleReader.scanTracks(from: url)

        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].trackNumber, 1)
        XCTAssertEqual(tracks[0].codec, .srt)
        XCTAssertEqual(tracks[0].language, "eng")
    }

    func testScanTracksDefaultsLanguageToEngWhenOmitted() throws {
        let infoData = makeInfoElement()
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: nil
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)

        var segmentPayload = Data()
        segmentPayload.append(infoData)
        segmentPayload.append(tracksData)

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(id: 0x18538067, payload: segmentPayload))

        let url = try makeTempFile(data: fileData)
        let tracks = try MkvSubtitleReader.scanTracks(from: url)

        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].language, "eng")
    }

    func testScanTracksThrowsOnNonMatroskaFile() throws {
        let url = try makeTempFile(data: Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8), ext: "srt")

        XCTAssertThrowsError(try MkvSubtitleReader.scanTracks(from: url)) { error in
            XCTAssertEqual(error as? MkvReaderError, .invalidMatroskaFile)
        }
    }

    func testScanTracksDetectsZlibAndRecordsUnsupportedCompressionWithoutAborting() throws {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "eng",
            contentEncodings: makeContentEncodings(compAlgo: 0)
        )
        let track2 = makeTrackEntry(
            trackNumber: 2,
            codecID: "S_TEXT/ASS",
            language: "ger",
            contentEncodings: makeContentEncodings(compAlgo: 3)
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1 + track2)
        let segmentPayload = makeInfoElement() + tracksData

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(id: 0x18538067, payload: segmentPayload))

        let url = try makeTempFile(data: fileData)
        let tracks = try MkvSubtitleReader.scanTracks(from: url)

        XCTAssertEqual(tracks.count, 2)
        XCTAssertTrue(tracks[0].hasZlibCompression)
        XCTAssertNil(tracks[0].unsupportedCompressionAlgorithm)
        XCTAssertFalse(tracks[1].hasZlibCompression)
        XCTAssertEqual(tracks[1].unsupportedCompressionAlgorithm, 3)
    }

    func testScanTracksCapturesLanguageIETFAndUnknownSizeSegment() throws {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "ger",
            languageIETF: "de-AT"
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let segmentPayload = makeInfoElement() + tracksData

        var fileData = makeEbmlHeader()
        // Unknown-size Segment: ID 0x18538067 + 8-byte unknown VINT (0x01FFFFFFFFFFFFFF)
        fileData.append(encodeElementID(0x18538067))
        fileData.append(Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
        fileData.append(segmentPayload)

        let url = try makeTempFile(data: fileData)
        let tracks = try MkvSubtitleReader.scanTracks(from: url)

        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].language, "ger")
        XCTAssertEqual(tracks[0].languageIETF, "de-AT")
    }

    func testEbmlReaderBufferBoundaryAndTruncatedInput() throws {
        // Create a file larger than EbmlReader's 64 KB buffer (e.g., 70_000 bytes).
        let totalSize = 70_000
        var raw = Data(count: totalSize)
        for index in 0..<totalSize {
            raw[index] = UInt8(index % 251)
        }
        let url = try makeTempFile(data: raw, ext: "bin")
        let reader = try EbmlReader(url: url, bufferSize: 65_536)

        // Read straddling the 65_536-byte buffer boundary.
        let straddle = try reader.readData(at: 65_500, length: 100)
        XCTAssertEqual(straddle, raw[65_500..<65_600])

        // Read larger than bufferSize (> 65_536 bytes).
        let large = try reader.readData(at: 100, length: 66_000)
        XCTAssertEqual(large, raw[100..<66_100])

        // Reading past EOF throws unexpectedEOF.
        XCTAssertThrowsError(try reader.readData(at: UInt64(totalSize - 10), length: 20)) { error in
            XCTAssertEqual(error as? MkvReaderError, .unexpectedEOF)
        }
    }

    func testEbmlReaderReadStringTruncatesAtFirstNullByte() throws {
        let payload = Data([0x65, 0x6E, 0x67, 0x00, 0x58, 0x59]) // "eng\0XY"
        let url = try makeTempFile(data: payload, ext: "bin")
        let reader = try EbmlReader(url: url)

        let value = try reader.readString(at: 0, length: payload.count)
        XCTAssertEqual(value, "eng")
    }

    // MARK: - Subtitle Extraction Tests

    func testExtractSrtTrackProducesFormattedSrt() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)

        // Cluster 1 at 5000 ms, block at +0 ms (5000..7000 ms)
        let cluster1 = makeCluster(timestamp: 5_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_000,
                payload: Data("Second line".utf8)
            )
        ])
        // Cluster 2 at 1000 ms (out of order), block at +500 ms (1500..3000 ms)
        let cluster2 = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 500,
                duration: 1_500,
                payload: Data("First line".utf8)
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster1 + cluster2
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:01,500 --> 00:00:03,000
        First line

        2
        00:00:05,000 --> 00:00:07,000
        Second line
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }

    func testExtractAssTrackStripsOverrideTagsAndConvertsNewlines() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/ASS", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let assPayload = "1,0,Default,,0,0,0,,{\\pos(100,200)}Hello\\N{\\i1}World{\\i0}"
        let cluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_500,
                payload: Data(assPayload.utf8)
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,500
        Hello
        World
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }

    func testExtractWebVttTrackPreservesBasicFormattingTags() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/WEBVTT", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let vttPayload = "<i>Hi</i> <c.yellow>there</c> <00:00:02.000>friend"
        let cluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_000,
                payload: Data(vttPayload.utf8)
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,000
        <i>Hi</i> there friend
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }

    func testExtractZlibCompressedTrackDecompressesPayload() throws {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "eng",
            contentEncodings: makeContentEncodings(compAlgo: 0)
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let compressed = try compressZlib(Data("Compressed subtitle line".utf8))
        let cluster = makeCluster(timestamp: 2_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 1_500,
                payload: compressed
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:02,000 --> 00:00:03,500
        Compressed subtitle line
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }

    func testExtractLacedBlockSplitsMultipleFrames() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let lacedPayload = makeXiphLacedPayload(frames: [
            Data("Frame one".utf8),
            Data("Frame two".utf8)
        ])
        // flags = 0x02 => lacing bits (0x06 >> 1) == 1 (Xiph lacing)
        let cluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_000,
                flags: 0x02,
                payload: lacedPayload
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        XCTAssertTrue(srt.contains("Frame one"))
        XCTAssertTrue(srt.contains("Frame two"))
    }

    func testExtractMissingBlockDurationUsesFallback() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let cluster = makeCluster(timestamp: 1_000, children: [
            makeSimpleBlock(
                trackNumber: 1,
                relativeTimestamp: 0,
                payload: Data("First".utf8)
            ),
            makeSimpleBlock(
                trackNumber: 1,
                relativeTimestamp: 1_500,
                payload: Data("Second".utf8)
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:01,000 --> 00:00:02,500
        First

        2
        00:00:02,500 --> 00:00:04,500
        Second
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }

    func testExtractThrowsOnUnsupportedCompressionTrackNotFoundAndUnsupportedCodec() throws {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "eng",
            contentEncodings: makeContentEncodings(compAlgo: 3)
        )
        let track2 = makeTrackEntry(
            trackNumber: 2,
            codecID: "S_HDMV/PGS",
            language: "eng"
        )
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1 + track2)
        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData
        ))

        let url = try makeTempFile(data: fileData)

        XCTAssertThrowsError(try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)) { error in
            XCTAssertEqual(error as? MkvReaderError, .unsupportedCompression(3))
        }
        XCTAssertThrowsError(try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 2)) { error in
            XCTAssertEqual(error as? MkvReaderError, .unsupportedCodec("S_HDMV/PGS"))
        }
        XCTAssertThrowsError(try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 99)) { error in
            XCTAssertEqual(error as? MkvReaderError, .trackNotFound(99))
        }
    }

    func testExtractEbmlLacedBlockSplitsMultipleFramesAndHandlesSingleFrame() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)

        // 3 frames with varying lengths to exercise signed VINT deltas (+5, then remaining)
        let multiFramePayload = makeEbmlLacedPayload(frames: [
            Data("First 1234".utf8),      // 10 bytes
            Data("Second 12345678".utf8), // 15 bytes (+5 delta)
            Data("Third 12".utf8)         // 8 bytes (last frame)
        ])
        // 1-frame EBML-laced block (frameCount == 1, flags = 0x06)
        let singleFramePayload = makeEbmlLacedPayload(frames: [
            Data("Single EBML".utf8)
        ])

        let cluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_000,
                flags: 0x06,
                payload: multiFramePayload
            ),
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 3_000,
                duration: 1_000,
                flags: 0x06,
                payload: singleFramePayload
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + cluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        XCTAssertTrue(srt.contains("First 1234"))
        XCTAssertTrue(srt.contains("Second 12345678"))
        XCTAssertTrue(srt.contains("Third 12"))
        XCTAssertTrue(srt.contains("Single EBML"))
    }

    func testExtractFixedSizeLacedBlockSplitsFramesAndRejectsUnevenSize() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)

        let validPayload = makeFixedLacedPayload(frames: [
            Data("AAAA".utf8),
            Data("BBBB".utf8)
        ])
        let validCluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 1_000,
                flags: 0x04, // lacing bits == 2 (fixed-size)
                payload: validPayload
            )
        ])

        var validFile = makeEbmlHeader()
        validFile.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + validCluster
        ))

        let validUrl = try makeTempFile(data: validFile)
        let srt = try MkvSubtitleReader.extractSubtitles(from: validUrl, trackNumber: 1)
        XCTAssertTrue(srt.contains("AAAA"))
        XCTAssertTrue(srt.contains("BBBB"))

        // Uneven remaining byte count (7 bytes / 2 frames) must fail cleanly
        let invalidPayload = makeFixedLacedPayload(frames: [
            Data("AAAA".utf8),
            Data("BBB".utf8)
        ])
        let invalidCluster = makeCluster(timestamp: 1_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 1_000,
                flags: 0x04,
                payload: invalidPayload
            )
        ])

        var invalidFile = makeEbmlHeader()
        invalidFile.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement() + tracksData + invalidCluster
        ))

        let invalidUrl = try makeTempFile(data: invalidFile)
        XCTAssertThrowsError(try MkvSubtitleReader.extractSubtitles(from: invalidUrl, trackNumber: 1)) { error in
            XCTAssertEqual(error as? MkvReaderError, .invalidMatroskaFile)
        }
    }

    func testExtractNonDefaultTimestampScaleAndUnknownSizeCluster() throws {
        let track1 = makeTrackEntry(trackNumber: 1, codecID: "S_TEXT/UTF8", language: "eng")
        let tracksData = makeEbmlElement(id: 0x1654AE6B, payload: track1)

        // TimestampScale = 500_000 (0.5 ms per tick): 2000 ticks = 1000 ms, 3000 ticks = 1500 ms
        let clusterPayload = makeEbmlElement(id: 0xE7, payload: encodeUInt(2_000))
            + makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 3_000,
                payload: Data("Half-ms scale".utf8)
            )
        var unknownSizeCluster = encodeElementID(0x1F43B675)
        unknownSizeCluster.append(Data([0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]))
        unknownSizeCluster.append(clusterPayload)

        // Follow unknown-size Cluster with another Cluster to verify boundary termination
        let secondCluster = makeCluster(timestamp: 8_000, children: [
            makeBlockGroup(
                trackNumber: 1,
                relativeTimestamp: 0,
                duration: 2_000,
                payload: Data("Second cluster".utf8)
            )
        ])

        var fileData = makeEbmlHeader()
        fileData.append(makeEbmlElement(
            id: 0x18538067,
            payload: makeInfoElement(timestampScale: 500_000) + tracksData + unknownSizeCluster + secondCluster
        ))

        let url = try makeTempFile(data: fileData)
        let srt = try MkvSubtitleReader.extractSubtitles(from: url, trackNumber: 1)

        let expected = """
        1
        00:00:01,000 --> 00:00:02,500
        Half-ms scale

        2
        00:00:04,000 --> 00:00:05,000
        Second cluster
        """
        XCTAssertEqual(srt.trimmingCharacters(in: .newlines), expected)
    }
}
