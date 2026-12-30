//
//  PleasantTranslateDocument.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 02.01.23.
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
import UniformTypeIdentifiers
import NaturalLanguage
import os
import Combine

enum SecondaryTargetLanguage: Equatable {
    case none
    case source
    case target(any TargetLanguageHandler.Type)

    var twoLetterCode: String? {
        switch self {
        case .none, .source:
            return nil
        case .target(let handler):
            return handler.twoLetterCode
        }
    }

    var serializedValue: String {
        switch self {
        case .none:
            return "none"
        case .source:
            return "source"
        case .target(let handler):
            return handler.twoLetterCode
        }
    }

    var isTargetLanguage: Bool {
        if case .target = self {
            return true
        }
        return false
    }

    static func == (lhs: SecondaryTargetLanguage, rhs: SecondaryTargetLanguage) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none), (.source, .source):
            return true
        case (.target(let lhsHandler), .target(let rhsHandler)):
            return lhsHandler.twoLetterCode == rhsHandler.twoLetterCode
        default:
            return false
        }
    }
}

class PleasantTranslateDocument: FileDocument, ObservableObject {
    // MARK: - Initialization
    required init() {
        let initialTranslationService = translators
            .first(where: { $0.identifier == Self.lastTranslationService }) ?? DeeplTranslator.self
        self.translationService = initialTranslationService
        self.targetLanguage = targetLanguageHandlers
            .first(where: { $0.twoLetterCode == Self.lastTargetLanguage }) ?? JapaneseTargetLanguageHandler.self
        if let resolved = Self.sourceLanguageHandler(for: Self.lastSourceLanguage),
           !resolved.isFallback || initialTranslationService.supportsFallbackSourceLanguages {
            self.sourceLanguage = resolved
        } else {
            self.sourceLanguage = EnglishSourceLanguageHandler()
        }

        selectedProcessorId = .none
        
        var previousProcessor: Processor?
        var processors = [Processor]()
        for processorType in availableProcessors {
            let processor = processorType.init(inputProvider: previousProcessor, document: self)
            previousProcessor = processor
            processors.append(processor)
        }
        self.processors = processors
        addBindings()
        logger.info("Document initialized with \(self.processors.count) processors")
    }
    
    required convenience init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try self.init(data: data)
    }

    init(data: Data) throws {
        let decoder = JSONDecoder()
        let dto = try decoder.decode(PleasantTranslateDocumentDTO.self, from: data)
        
        let initialTranslationService = translators
            .first(where: { $0.identifier == dto.translationService }) ?? DeeplTranslator.self
        self.translationService = initialTranslationService
        let resolvedTargetLanguage = targetLanguageHandlers
            .first(where: { $0.twoLetterCode == dto.targetLanguage }) ?? JapaneseTargetLanguageHandler.self
        self.targetLanguage = resolvedTargetLanguage
        if let resolved = Self.sourceLanguageHandler(for: dto.sourceLanguage),
           !resolved.isFallback || initialTranslationService.supportsFallbackSourceLanguages {
            self.sourceLanguage = resolved
        } else {
            self.sourceLanguage = EnglishSourceLanguageHandler()
        }
                
        selectedProcessorId = .none
        
        var previousProcessor: Processor?
        var processors = [Processor]()
        for processorType in availableProcessors {
            if let data = dto.processorSettings[processorType.id],
               let processor = try? decoder.decode(processorType, from: data) {
                processor.initalSetup(inputProvider: previousProcessor, document: self)
                previousProcessor = processor
                processors.append(processor)
            } else {
                let processor = processorType.init(inputProvider: previousProcessor, document: self)
                previousProcessor = processor
                processors.append(processor)
            }
        }
        self.processors = processors
        self.secondaryTargetLanguage = Self.resolveSecondaryTargetLanguage(
            dto.secondaryTargetLanguage,
            primaryTargetLanguage: resolvedTargetLanguage,
            targetLanguageHandlers: targetLanguageHandlers,
            processors: processors
        )
        addBindings()
        logger.info("Document loaded with \(self.processors.count) processors")
    }

    private static func resolveSecondaryTargetLanguage(
        _ serializedValue: String?,
        primaryTargetLanguage: any TargetLanguageHandler.Type,
        targetLanguageHandlers: [any TargetLanguageHandler.Type],
        processors: [Processor]
    ) -> SecondaryTargetLanguage {
        switch serializedValue {
        case "source":
            return .source
        case "none":
            return .none
        case .some(let code):
            if let handler = targetLanguageHandlers.first(where: { $0.twoLetterCode == code }),
               handler.twoLetterCode != primaryTargetLanguage.twoLetterCode {
                return .target(handler)
            }
            return .none
        case nil:
            if let mergeProcessor = processors.first(where: { $0 is MergeProcessor }) as? MergeProcessor,
               mergeProcessor.legacyDecodedIsEnabled {
                return .source
            }
            return .none
        }
    }
    
    private func addBindings() {
        $selectedProcessorId
            .map { [weak self] selectedProcessorId in
                switch selectedProcessorId {
                case .none:
                    return nil
                case .processorId(let id):
                    return self?.processors.first(where: { $0.id == id })
                }
            }
            .assign(to: &$selectedProcessor)
    }
    
    // MARK: - Lifecycle
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let dto = PleasantTranslateDocumentDTO(from: self)
        let data = try JSONEncoder().encode(dto)
        return .init(regularFileWithContents: data)
    }
    
    // MARK: - API
    static func sourceLanguageHandler(for twoLetterCode: LanguageTwoLetterCode) -> (any SourceLanguageHandler)? {
        if let handlerType = sourceLanguageHandlers.first(where: { $0.twoLetterCode == twoLetterCode }) {
            return handlerType.init()
        }
        if let nlLanguage = NLLanguage.allSupportedLanguages.first(where: { $0.rawValue == twoLetterCode }) {
            return GenericSourceLanguageHandler(language: nlLanguage)
        }
        return nil
    }

    func sourceLanguageHandler(for twoLetterCode: LanguageTwoLetterCode) -> (any SourceLanguageHandler)? {
        Self.sourceLanguageHandler(for: twoLetterCode)
    }
    
    var targetLanguageHandler: any TargetLanguageHandler { targetLanguage.init() }

    var currentSourceUrl: URL? {
        guard let importProcessor = processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor else { return nil }
        return importProcessor.sourceFileUrl
    }

    @MainActor
    func importSourceFile(at url: URL) async {
        guard let importProcessor = processors.first(where: { $0 is ImportProcessor }) as? ImportProcessor else { return }
        selectedProcessorId = .processorId(importProcessor.id)
        autoexpand(importProcessor)
        importProcessor.resetSourceFileUrl(url)
        await importProcessor.process()
    }
    
    // MARK: - ViewModel
    lazy var explicitSourceLanguages: [DisplayableOption<LanguageTwoLetterCode, any SourceLanguageHandler>] = {
        Self.sourceLanguageHandlers.map {
            let handler = $0.init()
            return DisplayableOption(displayName: handler.displayName,
                                     id: handler.twoLetterCode,
                                     payload: handler)
        }
    }()

    lazy var fallbackSourceLanguages: [DisplayableOption<LanguageTwoLetterCode, any SourceLanguageHandler>] = {
        let explicitCodes = Set(Self.sourceLanguageHandlers.map { $0.twoLetterCode })
        return NLLanguage.allSupportedLanguages
            .filter { !explicitCodes.contains($0.rawValue) }
            .map { GenericSourceLanguageHandler(language: $0) }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map { DisplayableOption(displayName: $0.displayName,
                                     id: $0.twoLetterCode,
                                     payload: $0) }
    }()

    lazy var availableTargetLanguages: [DisplayableOption] = {
        targetLanguageHandlers
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map({ DisplayableOption(displayName: $0.displayName,
                                       id: $0.twoLetterCode,
                                       payload: $0)  })
    }()

    lazy var availableTranslators: [DisplayableOption] = {
        translators.map({ DisplayableOption(displayName: $0.displayName,
                                            id: $0.identifier,
                                            payload: $0)  })
    }()

    // MARK: - Publishers
    @Published var sourceLanguage: any SourceLanguageHandler {
        didSet { Self.lastSourceLanguage = sourceLanguage.twoLetterCode }
    }
    @Published var targetLanguage: any TargetLanguageHandler.Type {
        didSet {
            Self.lastTargetLanguage = targetLanguage.twoLetterCode
            if case .target(let second) = secondaryTargetLanguage,
               second.twoLetterCode == targetLanguage.twoLetterCode {
                secondaryTargetLanguage = .none
            }
        }
    }
    @Published var secondaryTargetLanguage: SecondaryTargetLanguage = .none {
        didSet {
            if case .target(let second) = secondaryTargetLanguage,
               second.twoLetterCode == targetLanguage.twoLetterCode {
                secondaryTargetLanguage = .none
            }
        }
    }
    @Published var translationService: any Translator.Type {
        didSet {
            Self.lastTranslationService = translationService.identifier
            if !translationService.supportsFallbackSourceLanguages && sourceLanguage.isFallback {
                sourceLanguage = EnglishSourceLanguageHandler()
            }
        }
    }
    
    @Published var selectedProcessorId: ProcessorSelection
    @Published var selectedProcessor: Processor?

    // MARK: - UserDefaults
    @LocalUserDefault(key: "lastSourceLanguage", defaultValue: EnglishSourceLanguageHandler.twoLetterCode)
    private static var lastSourceLanguage: LanguageTwoLetterCode
    
    @LocalUserDefault(key: "lastTargetLanguage", defaultValue: JapaneseTargetLanguageHandler.twoLetterCode)
    private static var lastTargetLanguage: LanguageTwoLetterCode
    
    @LocalUserDefault(key: "lastTranslationService", defaultValue: DeeplTranslator.identifier)
    private static var lastTranslationService: TranslatorIdentifier
    
    // MARK: - iVars
    private(set) var processors: [Processor] = []

    // MARK: - Constants
    static var readableContentTypes: [UTType] { [.subtitleProject] }
    
    private let availableProcessors: [Processor.Type] = [
        ImportProcessor.self,
        ParserProcessor.self,
        PurgeCCProcessor.self,
        PrewashProcessor.self,
        ParseSentencesProcessor.self,
        TranslationProcessor.self,
        SplitTranslationsProcessor.self,
        MergeProcessor.self,
        TimeshiftProcessor.self,
        ExportProcessor.self
    ]

    private let translators: [any Translator.Type] = {
        var list: [any Translator.Type] = [
            GoogleTranslator.self,
            DeeplTranslator.self,
            OpenAiTranslator.self,
            GeminiTranslator.self,
        ]
        if #available(macOS 26.0, *) {
            list.append(FoundationModelsTranslator.self)
        }
        #if DEBUG
        list.append(TestTranslator.self)
        #endif
        return list
    }()
    
    private static let sourceLanguageHandlers: [any SourceLanguageHandler.Type] = [
        EnglishSourceLanguageHandler.self,
        GermanSourceLanguageHandler.self,
        FrenchSourceLanguageHandler.self,
        SwedishSourceLanguageHandler.self,
        DutchSourceLanguageHandler.self,
    ]

    private let targetLanguageHandlers: [any TargetLanguageHandler.Type] = [
        ChineseTargetLanguageHandler.self,
        CzechTargetLanguageHandler.self,
        DanishTargetLanguageHandler.self,
        DutchTargetLanguageHandler.self,
        EnglishTargetLanguageHandler.self,
        FinnishTargetLanguageHandler.self,
        FrenchTargetLanguageHandler.self,
        GermanTargetLanguageHandler.self,
        HungarianTargetLanguageHandler.self,
        ItalianTargetLanguageHandler.self,
        JapaneseTargetLanguageHandler.self,
        NorwegianTargetLanguageHandler.self,
        PolishTargetLanguageHandler.self,
        PortugueseTargetLanguageHandler.self,
        SlovakTargetLanguageHandler.self,
        SpanishTargetLanguageHandler.self,
        SwedishTargetLanguageHandler.self,
    ]
    
    enum ProcessorSelection: Equatable {
        case none
        case processorId(ProcessorId)
    }

    lazy var logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate", category: String(describing: Self.self))
}
