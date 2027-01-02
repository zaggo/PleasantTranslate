//
//  ImportProcessorTests.swift
//  PleasantTranslateTests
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

import XCTest
@testable import PleasantTranslate

final class ImportProcessorTests: XCTestCase {
    private let sampleSRT = """
    1
    00:00:01,000 --> 00:00:03,000
    <i>Italic</i> and <I>uppercase</I>
    <b>Bold</b>, </B> <U>underlined</U>

    2
    00:00:04,000 --> 00:00:06,000
    <font color="#ff0000">Colored</font> <span class="note">text</span><br/>
    """

    @MainActor
    private func makeProcessor(htmlTagHandling: HtmlTagHandling, rawSubtitles: String) -> ImportProcessor {
        let processor = ImportProcessor.sample
        processor.sourceFileUrl = URL(fileURLWithPath: "/tmp/test.srt")
        processor.rawSubtitles = rawSubtitles
        processor.htmlTagHandling = htmlTagHandling
        return processor
    }

    func testHtmlTagHandlingPurgeStripsAllTags() async throws {
        let processor = await makeProcessor(htmlTagHandling: .purge, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,000
        Italic and uppercase
        Bold,  underlined

        2
        00:00:04,000 --> 00:00:06,000
        Colored text
        """
        XCTAssertEqual(output, expected)
    }

    func testHtmlTagHandlingKeepBasicFormattingKeepsOnlyIBU() async throws {
        let processor = await makeProcessor(htmlTagHandling: .keepBasicFormatting, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        let expected = """
        1
        00:00:01,000 --> 00:00:03,000
        <i>Italic</i> and <i>uppercase</i>
        <b>Bold</b>, </b> <u>underlined</u>

        2
        00:00:04,000 --> 00:00:06,000
        Colored text
        """
        XCTAssertEqual(output, expected)
    }

    func testHtmlTagHandlingDontPurgeKeepsAllTags() async throws {
        let processor = await makeProcessor(htmlTagHandling: .dontPurge, rawSubtitles: sampleSRT)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        XCTAssertEqual(output, sampleSRT)
    }

    func testImportIso8859_1EncodedSrtFallsBackToWindowsCP1252() async throws {
        let srtText = "1\r\n00:00:13,007 --> 00:00:16,920\r\nAls single wil je één ding:\r\nIsraëlische cafeïne, hè?\r\n"
        let data = try XCTUnwrap(srtText.data(using: .isoLatin1))
        let tempUrl = FileManager.default.temporaryDirectory
            .appendingPathComponent("iso8859-1-\(UUID().uuidString).nl.srt")
        try data.write(to: tempUrl)
        defer { try? FileManager.default.removeItem(at: tempUrl) }

        let processor = await MainActor.run { ImportProcessor.sample }
        await processor.resetSourceFileUrl(tempUrl)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        XCTAssertEqual(
            output,
            "1\n00:00:13,007 --> 00:00:16,920\nAls single wil je één ding:\nIsraëlische cafeïne, hè?\n"
        )
    }

    func testIsSupportedSourceFileRecognizesSrtAndMkvCaseInsensitively() {
        XCTAssertTrue(ImportProcessor.isSupportedSourceFile(URL(fileURLWithPath: "/tmp/movie.SRT")))
        XCTAssertTrue(ImportProcessor.isSupportedSourceFile(URL(fileURLWithPath: "/tmp/movie.mkv")))
        XCTAssertFalse(ImportProcessor.isSupportedSourceFile(URL(fileURLWithPath: "/tmp/notes.txt")))
        XCTAssertFalse(ImportProcessor.isSupportedSourceFile(URL(fileURLWithPath: "/tmp/video.mp4")))
    }

    func testLoadSupportedSourceFileUrlRejectsUnsupportedExtension() {
        let expectation = expectation(description: "Completion called")
        let provider = NSItemProvider(object: URL(fileURLWithPath: "/tmp/notes.txt") as NSURL)

        ImportProcessor.loadSupportedSourceFileUrl(from: [provider]) { url in
            XCTAssertNil(url)
            expectation.fulfill()
        }

        wait(for: [expectation], timeout: 2.0)
    }

    func testDocumentImportSourceFileSelectsExpandsAndProcessesImportProcessor() async throws {
        let tempUrl = FileManager.default.temporaryDirectory
            .appendingPathComponent("drop-import-\(UUID().uuidString).en.srt")
        try "1\n00:00:01,000 --> 00:00:02,000\nHello\n".write(to: tempUrl, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempUrl) }

        let document = await MainActor.run { PleasantTranslateDocument() }
        let importProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor)
        let exportProcessor = try XCTUnwrap(document.processors.first(where: { $0 is ExportProcessor }))

        await MainActor.run {
            document.selectedProcessorId = .processorId(exportProcessor.id)
            document.autoexpand(exportProcessor)
        }

        await document.importSourceFile(at: tempUrl)

        let selectedId = await MainActor.run { document.selectedProcessorId }
        let isExpanded = await MainActor.run { importProcessor.isUIExpanded }
        let sourceUrl = await MainActor.run { importProcessor.sourceFileUrl }
        XCTAssertEqual(selectedId, .processorId(importProcessor.id))
        XCTAssertTrue(isExpanded)
        XCTAssertEqual(sourceUrl, tempUrl)
    }

    @MainActor
    func testDocumentDropTargetTracksActiveSessionAcrossExit() {
        let state = DocumentDropState()
        let token = state.beginDragSession()
        state.endDragSession()
        state.markSupportedIfCurrent(token: token)
        XCTAssertFalse(state.isTargetedSupportedFile)

        let activeToken = state.beginDragSession()
        state.markSupportedIfCurrent(token: activeToken)
        XCTAssertTrue(state.isTargetedSupportedFile)

        state.endDragSession()
        XCTAssertFalse(state.isTargetedSupportedFile)
    }

    func testDecodeLegacyImportProcessorDefaultsToPurge() throws {
        let json = """
        {
            "isUIExpanded": true,
            "sourceFileUrl": "file:///tmp/test.srt",
            "rawSubtitles": "1\\n00:00:01,000 --> 00:00:02,000\\n<i>Hi</i>"
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(ImportProcessor.self, from: data)
        XCTAssertEqual(decoded.htmlTagHandling, .purge)
    }

    func testDecodeLegacyImportProcessorDefaultsMkvFieldsToEmpty() throws {
        let json = """
        {
            "isUIExpanded": true,
            "sourceFileUrl": "file:///tmp/test.srt",
            "rawSubtitles": "1\\n00:00:01,000 --> 00:00:02,000\\n<i>Hi</i>"
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let decoded = try JSONDecoder().decode(ImportProcessor.self, from: data)
        XCTAssertEqual(decoded.mkvTracks, [])
        XCTAssertNil(decoded.selectedMkvTrackNumber)
    }

    func testResetSourceFileUrlWithMkvScansTracksAutoSelectsDefaultAndExtracts() async throws {
        let mkvUrl = try makeSampleTwoTrackMkv()
        let processor = await MainActor.run { ImportProcessor.sample }

        await processor.resetSourceFileUrl(mkvUrl)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        XCTAssertEqual(processor.mkvTracks.count, 2)
        XCTAssertEqual(processor.selectedMkvTrackNumber, 2)
        XCTAssertEqual(processor.document?.sourceLanguage.twoLetterCode, "en")
        XCTAssertTrue(processor.rawSubtitles?.contains("Hello world") == true)
        XCTAssertTrue(output.contains("Hello world"))
    }

    func testResetSourceFileUrlWithMkvContainingOnlyImageTracksFails() async throws {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_HDMV/PGS",
            language: "eng",
            isDefault: true
        )
        let tracks = makeEbmlElement(id: 0x1654AE6B, payload: track1)
        let info = makeInfoElement()
        let segment = makeEbmlElement(id: 0x18538067, payload: info + tracks)
        let mkvUrl = try makeTempMkvFile(data: makeEbmlHeader() + segment)

        let processor = await MainActor.run { ImportProcessor.sample }
        await processor.resetSourceFileUrl(mkvUrl)
        let result = await processor.process(input: nil)

        if case .failure(let error) = result {
            XCTAssertEqual(error as? ProcessorError, .noSupportedMkvSubtitleTracks)
        } else {
            XCTFail("Expected failure for image-only MKV tracks")
        }
        XCTAssertEqual(processor.mkvTracks.count, 1)
        XCTAssertNil(processor.selectedMkvTrackNumber)
    }

    func testSelectMkvTrackSwitchesTrackAndClearsRawSubtitles() async throws {
        let mkvUrl = try makeSampleTwoTrackMkv()
        let processor = await MainActor.run { ImportProcessor.sample }

        await processor.resetSourceFileUrl(mkvUrl)
        _ = await processor.process(input: nil)
        XCTAssertEqual(processor.selectedMkvTrackNumber, 2)
        XCTAssertTrue(processor.rawSubtitles?.contains("Hello world") == true)

        await processor.selectMkvTrack(1)
        _ = await processor.process()

        XCTAssertEqual(processor.selectedMkvTrackNumber, 1)
        XCTAssertEqual(processor.document?.sourceLanguage.twoLetterCode, "de")
        XCTAssertTrue(processor.rawSubtitles?.contains("Hallo Welt") == true)
        XCTAssertFalse(processor.rawSubtitles?.contains("Hello world") == true)
    }

    func testResetSourceFileUrlWithPreferredMkvTrackPreservesNonDefaultTrack() async throws {
        let mkvUrl = try makeSampleTwoTrackMkv()
        let processor = await MainActor.run { ImportProcessor.sample }

        await processor.resetSourceFileUrl(mkvUrl, preferredMkvTrackNumber: 1)
        let result = await processor.process(input: nil)
        let output: String = try extractProcessorResult(from: result)

        XCTAssertEqual(processor.mkvTracks.count, 2)
        XCTAssertEqual(processor.selectedMkvTrackNumber, 1)
        XCTAssertEqual(processor.document?.sourceLanguage.twoLetterCode, "de")
        XCTAssertTrue(processor.rawSubtitles?.contains("Hallo Welt") == true)
        XCTAssertTrue(output.contains("Hallo Welt"))
        XCTAssertFalse(output.contains("Hello world"))
    }

    func testLanguageCodeMapping() {
        let makeTrack: (String, String?) -> MkvSubtitleTrack = { lang, ietf in
            MkvSubtitleTrack(
                trackNumber: 1,
                codecID: "S_TEXT/UTF8",
                codec: .srt,
                language: lang,
                languageIETF: ietf
            )
        }

        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("eng", nil)), "en")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("ger", nil)), "de")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("deu", nil)), "de")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("fre", nil)), "fr")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("fra", nil)), "fr")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("swe", nil)), "sv")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("dut", nil)), "nl")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("nld", nil)), "nl")
        XCTAssertEqual(ImportProcessor.twoLetterLanguageCode(from: makeTrack("und", "en-US")), "en")
        XCTAssertNil(ImportProcessor.twoLetterLanguageCode(from: makeTrack("und", nil)))
    }

    func testCanReprocessIsTrueAfterSettingsChangeWithExistingImport() async {
        let processor = await makeProcessor(htmlTagHandling: .purge, rawSubtitles: sampleSRT)
        let isInitiallyReprocessable = await MainActor.run { processor.canReprocess }
        XCTAssertTrue(isInitiallyReprocessable)

        _ = await processor.process()
        let canReprocessAfterProcess = await MainActor.run { processor.canReprocess }
        XCTAssertFalse(canReprocessAfterProcess)

        await MainActor.run {
            processor.htmlTagHandling = .dontPurge
        }
        try? await Task.sleep(nanoseconds: 50_000_000)

        let canReprocessAfterSettingChange = await MainActor.run { processor.canReprocess }
        XCTAssertTrue(canReprocessAfterSettingChange)
    }

    // MARK: - Synthetic MKV Helpers

    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        tempFiles.removeAll()
        super.tearDown()
    }

    private func makeTempMkvFile(data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mkv")
        try data.write(to: url)
        tempFiles.append(url)
        return url
    }

    private func makeSampleTwoTrackMkv() throws -> URL {
        let track1 = makeTrackEntry(
            trackNumber: 1,
            codecID: "S_TEXT/UTF8",
            language: "ger",
            isDefault: false
        )
        let track2 = makeTrackEntry(
            trackNumber: 2,
            codecID: "S_TEXT/UTF8",
            language: "eng",
            isDefault: true
        )
        let tracks = makeEbmlElement(id: 0x1654AE6B, payload: track1 + track2)
        let info = makeInfoElement()
        let block1 = makeBlockGroup(
            trackNumber: 1,
            relativeTimestamp: 1000,
            duration: 2000,
            payload: Data("Hallo Welt".utf8)
        )
        let block2 = makeBlockGroup(
            trackNumber: 2,
            relativeTimestamp: 1000,
            duration: 2000,
            payload: Data("Hello world".utf8)
        )
        let cluster = makeCluster(timestamp: 0, children: [block1, block2])
        let segment = makeEbmlElement(id: 0x18538067, payload: info + tracks + cluster)
        return try makeTempMkvFile(data: makeEbmlHeader() + segment)
    }

    private func encodeElementID(_ id: UInt32) -> Data {
        if id <= 0xFF {
            return Data([UInt8(id)])
        } else if id <= 0xFFFF {
            return Data([UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)])
        } else if id <= 0xFF_FFFF {
            return Data([UInt8((id >> 16) & 0xFF), UInt8((id >> 8) & 0xFF), UInt8(id & 0xFF)])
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
        if value == 0 { return Data([0]) }
        var bytes: [UInt8] = []
        var remaining = value
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xFF), at: 0)
            remaining >>= 8
        }
        return Data(bytes)
    }

    private func makeEbmlHeader() -> Data {
        let docTypeElem = makeEbmlElement(id: 0x4282, payload: Data("matroska".utf8))
        return makeEbmlElement(id: 0x1A45DFA3, payload: docTypeElem)
    }

    private func makeTrackEntry(
        trackNumber: UInt64,
        codecID: String,
        language: String,
        isDefault: Bool
    ) -> Data {
        var payload = Data()
        payload.append(makeEbmlElement(id: 0xD7, payload: encodeUInt(trackNumber)))
        payload.append(makeEbmlElement(id: 0x83, payload: encodeUInt(0x11)))
        payload.append(makeEbmlElement(id: 0x88, payload: encodeUInt(isDefault ? 1 : 0)))
        payload.append(makeEbmlElement(id: 0x22B59C, payload: Data(language.utf8)))
        payload.append(makeEbmlElement(id: 0x86, payload: Data(codecID.utf8)))
        return makeEbmlElement(id: 0xAE, payload: payload)
    }

    private func makeInfoElement() -> Data {
        let scaleElem = makeEbmlElement(id: 0x2AD7B1, payload: encodeUInt(1_000_000))
        return makeEbmlElement(id: 0x1549A966, payload: scaleElem)
    }

    private func makeBlockGroup(
        trackNumber: UInt64,
        relativeTimestamp: Int16,
        duration: UInt64,
        payload: Data
    ) -> Data {
        var blockData = Data()
        blockData.append(encodeVint(trackNumber))
        let relUnsigned = UInt16(bitPattern: relativeTimestamp)
        blockData.append(UInt8(relUnsigned >> 8))
        blockData.append(UInt8(relUnsigned & 0xFF))
        blockData.append(0x00)
        blockData.append(payload)

        var groupPayload = makeEbmlElement(id: 0xA1, payload: blockData)
        groupPayload.append(makeEbmlElement(id: 0x9B, payload: encodeUInt(duration)))
        return makeEbmlElement(id: 0xA0, payload: groupPayload)
    }

    private func makeCluster(timestamp: UInt64, children: [Data]) -> Data {
        var payload = makeEbmlElement(id: 0xE7, payload: encodeUInt(timestamp))
        for child in children {
            payload.append(child)
        }
        return makeEbmlElement(id: 0x1F43B675, payload: payload)
    }
}
