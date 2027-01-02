//
//  ImportProcessor.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 03.01.23.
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

import SwiftUI
import Combine
import UniformTypeIdentifiers

enum HtmlTagHandling: String, CaseIterable, Codable, Identifiable {
    case purge
    case keepBasicFormatting
    case dontPurge

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .purge:
            return NSLocalizedString("Purge", comment: "")
        case .keepBasicFormatting:
            return NSLocalizedString("Keep <i>, <b>, <u> (Experimental)", comment: "")
        case .dontPurge:
            return NSLocalizedString("Don't Purge", comment: "")
        }
    }
}

class ImportProcessor: Processor {
    // MARK: - Initialization
    required init(inputProvider: Processor?, document: PleasantTranslateDocument) {
        super.init(inputProvider: inputProvider, document: document)
    }
    
    required init(from decoder: Decoder) throws {
        try super.init(from: decoder)
        
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceFileUrl = try container.decode(.sourceFileUrl)
        rawSubtitles = try container.decodeIfPresent(.rawSubtitles)
        htmlTagHandling = try container.decodeIfPresent(.htmlTagHandling) ?? .purge
        mkvTracks = try container.decodeIfPresent(.mkvTracks) ?? []
        selectedMkvTrackNumber = try container.decodeIfPresent(.selectedMkvTrackNumber)
        
        if rawSubtitles != nil {
            Task { await process() }
        }
    }
    
    override func encode(to encoder: Encoder) throws {
        try super.encode(to: encoder)
        
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceFileUrl, forKey: .sourceFileUrl)
        try container.encode(rawSubtitles, forKey: .rawSubtitles)
        try container.encode(htmlTagHandling, forKey: .htmlTagHandling)
        try container.encode(mkvTracks, forKey: .mkvTracks)
        try container.encode(selectedMkvTrackNumber, forKey: .selectedMkvTrackNumber)
    }

    // MARK: - UI
    override var processorName: String { NSLocalizedString("Import SRT / MKV", comment: "") }
    override class var defaultActionName: String { NSLocalizedString("Import", comment: "") }
    override var noResultString: String { NSLocalizedString("No subtitles imported", comment: "") }

    override func defaultAction() {
        Task{ await selectFile() }
    }

    override var canReprocess: Bool {
        (rawSubtitles != nil || sourceFileUrl != nil) && cachedResult == nil && !processorState.isProcessing
    }

    override func reprocessAction() {
        Task.detached {
            await self.process()
        }
    }
    
    override var settingsView: AnyView {
        AnyView(
            ProcessingStepView(processor: self) {
                ImportSettingsView(processor: self)
            }
        )
    }
    
    override var resultsView: AnyView {
        AnyView(
            ProcessingResultView(
                processor: self,
                content: { (content: String) in
                    ScrollView {
                        DecoratedTextView(text: content)
                            .padding()
                    }
                })
        )
    }

    // MARK: - API
    static let supportedSourceExtensions: Set<String> = ["srt", "mkv"]

    static func isSupportedSourceFile(_ url: URL) -> Bool {
        supportedSourceExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSupportedSourceFileName(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return supportedSourceExtensions.contains(ext)
    }

    static func loadSupportedSourceFileUrl(from providers: [NSItemProvider], completion: @escaping (URL?) -> Void) {
        let fileUrlType = UTType.fileURL.identifier
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(fileUrlType) }) else {
            completion(nil)
            return
        }
        provider.loadDataRepresentation(forTypeIdentifier: fileUrlType) { data, _ in
            guard let data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  isSupportedSourceFile(url) else {
                completion(nil)
                return
            }
            completion(url)
        }
    }

    var isMkvSource: Bool {
        sourceFileUrl?.pathExtension.lowercased() == "mkv"
    }

    @MainActor
    func resetSourceFileUrl(_ url: URL, preferredMkvTrackNumber: Int? = nil) {
        if url.pathExtension.lowercased() == "mkv" {
            sourceFileUrl = url
            rawSubtitles = nil
            mkvTracks = []
            selectedMkvTrackNumber = preferredMkvTrackNumber
            resetProcessor()
        } else {
            let languageKey = url.deletingPathExtension().pathExtension
            if !languageKey.isEmpty {
                applySourceLanguage(forTwoLetterCode: languageKey)
            }
            sourceFileUrl = url
            rawSubtitles = nil
            mkvTracks = []
            selectedMkvTrackNumber = nil
            resetProcessor()
        }

        if let translationProcessor = document?.processors.first(where: { $0 is TranslationProcessor }) as? TranslationProcessor {
            translationProcessor.resetAutoDetectedContextIfNeeded()
        }
    }

    @MainActor
    func selectMkvTrack(_ trackNumber: Int) {
        guard let url = sourceFileUrl else { return }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            NSOpenPanel.chooseSrt { result in
                guard case let .success(relocatedUrl) = result else { return }
                Task.detached {
                    await self.resetSourceFileUrl(relocatedUrl, preferredMkvTrackNumber: trackNumber)
                    await self.process()
                }
            }
            return
        }

        selectedMkvTrackNumber = trackNumber
        if let track = mkvTracks.first(where: { $0.trackNumber == trackNumber }) {
            applySourceLanguage(from: track)
        }
        rawSubtitles = nil
        resetProcessor()
        Task { await process() }
    }

    static func twoLetterLanguageCode(from mkvTrack: MkvSubtitleTrack) -> String? {
        if let ietf = mkvTrack.languageIETF, let code = resolveTwoLetterCode(from: ietf) {
            return code
        }
        return resolveTwoLetterCode(from: mkvTrack.language)
    }

    private static let iso639_2BToTwoLetter: [String: String] = [
        "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my",
        "chi": "zh", "cze": "cs", "dut": "nl", "fre": "fr",
        "geo": "ka", "ger": "de", "gre": "el", "ice": "is",
        "mac": "mk", "mao": "mi", "may": "ms", "per": "fa",
        "rum": "ro", "slo": "sk", "tib": "bo", "wel": "cy"
    ]

    private static func resolveTwoLetterCode(from rawCode: String) -> String? {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "und" else { return nil }

        if let mapped = iso639_2BToTwoLetter[trimmed] {
            return mapped
        }

        let canonical = Locale.canonicalLanguageIdentifier(from: trimmed)
        let primary = canonical.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? canonical
        if primary.count == 2, primary != "un" {
            return primary
        }

        if let alpha2 = Locale.LanguageCode(trimmed).identifier(.alpha2), alpha2.count == 2, alpha2 != "un" {
            return alpha2
        }

        return nil
    }

    // MARK: - Processor
    override func process(input: Any?) async -> Result<Any, Error> {
        guard let url = sourceFileUrl else {
            await selectFile()
            return .failure(ProcessorError.missingInput)
        }

        var processedString: String
        if let rawSubtitles {
            processedString = rawSubtitles
        } else if isMkvSource {
            do {
                if mkvTracks.isEmpty {
                    let tracks = try await Task.detached {
                        try MkvSubtitleReader.scanTracks(from: url)
                    }.value
                    await MainActor.run {
                        self.mkvTracks = tracks
                        if let preferredTrackNumber = self.selectedMkvTrackNumber,
                           tracks.contains(where: { $0.trackNumber == preferredTrackNumber && $0.codec.isTextSupported }) {
                            self.selectedMkvTrackNumber = preferredTrackNumber
                        } else {
                            self.selectedMkvTrackNumber = tracks.first(where: { $0.codec.isTextSupported && $0.isDefault })?.trackNumber
                                ?? tracks.first(where: { $0.codec.isTextSupported })?.trackNumber
                        }
                    }
                }

                guard let trackNumber = selectedMkvTrackNumber,
                      let selectedTrack = mkvTracks.first(where: { $0.trackNumber == trackNumber }),
                      selectedTrack.codec.isTextSupported else {
                    return .failure(ProcessorError.noSupportedMkvSubtitleTracks)
                }

                let extractionProgress = Progress(totalUnitCount: 1000)
                await MainActor.run {
                    self.applySourceLanguage(from: selectedTrack)
                    self.progress = extractionProgress
                }

                do {
                    processedString = try await Task.detached {
                        try MkvSubtitleReader.extractSubtitles(
                            from: url,
                            trackNumber: trackNumber,
                            onProgress: { fraction in
                                let completed = Int64((fraction * 1000).rounded())
                                Task { @MainActor in
                                    extractionProgress.completedUnitCount = completed
                                }
                            }
                        )
                    }.value
                } catch {
                    await MainActor.run { self.progress = nil }
                    throw error
                }
                await MainActor.run { self.progress = nil }
                await setRawSubtitles(processedString)
            } catch {
                return .failure(error)
            }
        } else {
            do {
                processedString = try readSrtFile(from: url)
                await setRawSubtitles(processedString)
            } catch {
                return .failure(error)
            }
        }
        
        switch htmlTagHandling {
        case .purge:
            processedString = processedString.purgeHTMLTags
        case .keepBasicFormatting:
            processedString = processedString.keepBasicFormattingHTMLTags
        case .dontPurge:
            break
        }
        
        if replaceCRNL {
            processedString = processedString.replacingOccurrences(of: "\r\n", with: "\n")
        }
        
        return .success(processedString)
    }

    // MARK: - Service
    @MainActor
    private func selectFile() {
        NSOpenPanel.chooseSrt { (result) in
            guard case let .success(url) = result else { return }
            Task.detached {
                await self.resetSourceFileUrl(url)
                await self.process()
            }
        }
    }

    private func readSrtFile(from url: URL) throws -> String {
        var encoding = String.Encoding(rawValue: 0)
        do {
            let rawString = try String(contentsOf: url, usedEncoding: &encoding)
            guard encoding != .utf8 else { return rawString }
            return try rawString.convertedToUtf8()
        } catch {
            let nsError = error as NSError
            let fallbackErrorCodes: Set<Int> = [
                NSFileReadUnknownStringEncodingError,
                NSFileReadCorruptFileError,
                NSFileReadInapplicableStringEncodingError
            ]
            if nsError.domain == NSCocoaErrorDomain
                && fallbackErrorCodes.contains(nsError.code)
                && encoding != .windowsCP1252 {
                return try String(contentsOf: url, encoding: .windowsCP1252).convertedToUtf8()
            }
            logger.error("\(error)")
            throw error
        }
    }

    @MainActor
    func setRawSubtitles(_ content: String?) {
        rawSubtitles = content
    }

    @MainActor
    private func applySourceLanguage(from track: MkvSubtitleTrack) {
        guard let twoLetterCode = Self.twoLetterLanguageCode(from: track) else { return }
        applySourceLanguage(forTwoLetterCode: twoLetterCode)
    }

    @MainActor
    private func applySourceLanguage(forTwoLetterCode twoLetterCode: String) {
        if let handler = document?.sourceLanguageHandler(for: twoLetterCode),
           !handler.isFallback || (document?.translationService.supportsFallbackSourceLanguages ?? false) {
            document?.sourceLanguage = handler
        }
    }
    
    // MARK: - Publishers
    @Published var rawSubtitles: String?
    @Published var sourceFileUrl: URL?
    @Published var mkvTracks: [MkvSubtitleTrack] = []
    @Published var selectedMkvTrackNumber: Int? = nil
    @Published var progress: Progress?
    
    @Published var replaceCRNL: Bool = true {
        didSet { Task{ await resetProcessor() } }
    }
    @Published var htmlTagHandling: HtmlTagHandling = .purge {
        didSet { Task { await resetProcessor() } }
    }

    // MARK: - Constants
    private enum CodingKeys: CodingKey {
        case sourceFileUrl, rawSubtitles, htmlTagHandling, mkvTracks, selectedMkvTrackNumber
    }
}

extension String {
    var purgeHTMLTags: String {
        self.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression, range: nil)
    }

    var keepBasicFormattingHTMLTags: String {
        guard let regex = try? NSRegularExpression(pattern: "<[^>]+>") else {
            return self
        }
        let nsString = self as NSString
        let matches = regex.matches(in: self, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else { return self }

        let allowedTags: Set<String> = ["<i>", "</i>", "<b>", "</b>", "<u>", "</u>"]
        let mutable = NSMutableString(string: self)
        for match in matches.reversed() {
            let tag = nsString.substring(with: match.range)
            let lowercased = tag.lowercased()
            if allowedTags.contains(lowercased) {
                mutable.replaceCharacters(in: match.range, with: lowercased)
            } else {
                mutable.replaceCharacters(in: match.range, with: "")
            }
        }
        return mutable as String
    }
}
