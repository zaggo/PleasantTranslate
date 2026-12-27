//
//  TestTranslatorTests.swift
//  PleasantTranslateTests
//

import XCTest
import NaturalLanguage
import os
@testable import PleasantTranslate

private final class UnsupportedFallbackTranslator: Translator {
    static var displayName: String { "Mock Unsupported Fallback" }
    static var identifier: TranslatorIdentifier { "test.unsupportedFallback" }
    static let needsApiKey = false
    static let supportsFallbackSourceLanguages = false

    let progress: Progress
    var glossary: [String: String]
    let maxTranslationsPerRequest = 10
    let executeParallelRequests = false
    let logger = Logger(subsystem: "com.pleasantsoftware.PleasantTranslate", category: "UnsupportedFallbackTranslator")

    required init(apiKey: String, sourceLanguage: String, targetLanguage: String, glossary: [String: String], progress: Progress) throws {
        self.glossary = glossary
        self.progress = progress
    }

    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        batch
    }
}

private final class MockLLMPairCheckTranslator: Translator {
    static var displayName: String { "Mock LLM Pair Check" }
    static var identifier: TranslatorIdentifier { "test.mockLLMPairCheck" }
    static let needsApiKey = false
    static let supportsFallbackSourceLanguages = true
    static var modelIdentifierForSupportCache: String { "mock-model" }

    static var verifyCallCount = 0
    static var shouldThrowUnsupported = false

    let progress: Progress
    var glossary: [String: String]
    let maxTranslationsPerRequest = 10
    let executeParallelRequests = false
    let logger = Logger(subsystem: "com.pleasantsoftware.PleasantTranslate", category: "MockLLMPairCheckTranslator")

    required init(apiKey: String, sourceLanguage: String, targetLanguage: String, glossary: [String: String], progress: Progress) throws {
        self.glossary = glossary
        self.progress = progress
    }

    func verifyLanguagePairSupport(sourceLanguageDisplayName: String, targetLanguageDisplayName: String) async throws {
        Self.verifyCallCount += 1
        if Self.shouldThrowUnsupported {
            throw TranslatorError.unsupportedLanguagePair(
                sourceName: sourceLanguageDisplayName,
                targetName: targetLanguageDisplayName,
                serviceName: Self.displayName,
                reason: "Mock reason"
            )
        }
    }

    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        batch
    }
}

final class TestTranslatorTests: XCTestCase {
    private func makeSentences(count: Int) -> [Sentence] {
        (0..<count).map { index in
            let text = "Sentence number \(index)."
            return Sentence(
                text: text,
                extras: [],
                sources: [
                    SentenceSource(subtitleIndex: index, lineIndex: 0, range: text.startIndex..<text.endIndex)
                ]
            )
        }
    }

    func testPassthroughTranslation() async throws {
        let sentences = makeSentences(count: 3)
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = TestTranslator(latencyMs: 0, progress: progress)

        let (translated, charCount) = try await translator.translate(sentences: sentences)

        XCTAssertEqual(translated.map(\.text), sentences.map(\.text))
        XCTAssertEqual(charCount, sentences.reduce(0) { $0 + $1.text.count })
        XCTAssertEqual(progress.completedUnitCount, 3)
        for sentence in sentences {
            XCTAssertEqual(translator.glossary[sentence.text], sentence.text)
        }
    }

    func testGlossaryCacheHitSkipsDelayAndCountsZeroNewCharacters() async throws {
        let sentences = makeSentences(count: 3)
        var glossary: [String: String] = [:]
        for sentence in sentences {
            glossary[sentence.text] = "Cached: \(sentence.text)"
        }
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = TestTranslator(latencyMs: 500, glossary: glossary, progress: progress)

        let start = ContinuousClock.now
        let (translated, charCount) = try await translator.translate(sentences: sentences)
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(translated.map(\.text), sentences.map { "Cached: \($0.text)" })
        XCTAssertEqual(charCount, 0)
        XCTAssertLessThan(elapsed, .milliseconds(200))
    }

    func testEmptySentencesCompletesImmediately() async throws {
        let translator = TestTranslator(latencyMs: 500)

        let start = ContinuousClock.now
        let (translated, charCount) = try await translator.translate(sentences: [])
        let elapsed = ContinuousClock.now - start

        XCTAssertTrue(translated.isEmpty)
        XCTAssertEqual(charCount, 0)
        XCTAssertLessThan(elapsed, .milliseconds(200))
    }

    func testConfiguredLatencyDelaysTranslation() async throws {
        let sentences = makeSentences(count: 12) // 2 batches at maxTranslationsPerRequest == 10
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = TestTranslator(latencyMs: 100, progress: progress)

        let start = ContinuousClock.now
        let (translated, _) = try await translator.translate(sentences: sentences)
        let elapsed = ContinuousClock.now - start

        XCTAssertEqual(translated.count, 12)
        XCTAssertGreaterThanOrEqual(elapsed, .milliseconds(180))
    }

    func testTaskCancellationDuringLatency() async throws {
        let sentences = makeSentences(count: 3)
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = TestTranslator(latencyMs: 2000, progress: progress)

        let task = Task {
            try await translator.translate(sentences: sentences)
        }

        try await Task.sleep(for: .milliseconds(50))
        task.cancel()

        let start = ContinuousClock.now
        do {
            _ = try await task.value
            XCTFail("Expected translation to throw on task cancellation")
        } catch is CancellationError {
            // Expected
        } catch TranslatorError.translationCancelled {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .milliseconds(500))
    }

    func testProgressCancellationDuringLatency() async throws {
        let sentences = makeSentences(count: 3)
        let progress = Progress(totalUnitCount: Int64(sentences.count))
        let translator = TestTranslator(latencyMs: 2000, progress: progress)

        let task = Task {
            try await translator.translate(sentences: sentences)
        }

        try await Task.sleep(for: .milliseconds(50))
        progress.cancel()

        let start = ContinuousClock.now
        do {
            _ = try await task.value
            XCTFail("Expected translation to throw on progress cancellation")
        } catch TranslatorError.translationCancelled {
            // Expected
        } catch is CancellationError {
            // Expected
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let elapsed = ContinuousClock.now - start
        XCTAssertLessThan(elapsed, .milliseconds(500))
    }

    func testMetadataAndSettingsView() {
        XCTAssertFalse(TestTranslator.needsApiKey)
        XCTAssertNotNil(TestTranslator.settingsView)
    }

    func testResolveSourceLanguageCode() {
        let supported: Set<String> = ["en", "es", "zh"]
        XCTAssertEqual(TestTranslator.resolveSourceLanguageCode("es", supportedLanguages: supported), "es")
        XCTAssertEqual(TestTranslator.resolveSourceLanguageCode("ES", supportedLanguages: supported), "es")
        XCTAssertEqual(TestTranslator.resolveSourceLanguageCode("zh-Hans", supportedLanguages: supported), "zh")
        XCTAssertNil(TestTranslator.resolveSourceLanguageCode("tlh", supportedLanguages: supported))
    }

    func testUnsupportedSourceLanguageErrorDescription() {
        let error = TranslatorError.unsupportedSourceLanguage(languageName: "Spanish", serviceName: "DeepL")
        let description = error.errorDescription ?? ""
        XCTAssertTrue(description.contains("DeepL"))
        XCTAssertTrue(description.contains("Spanish"))
        XCTAssertTrue(description.contains("not PleasantTranslate"))
    }

    func testDefaultFallbackSourceLanguageCapabilities() async throws {
        XCTAssertFalse(UnsupportedFallbackTranslator.supportsFallbackSourceLanguages)
        let defaultFetched = try await UnsupportedFallbackTranslator.fetchSupportedSourceLanguages(apiKey: "key", urlSession: .shared)
        XCTAssertNil(defaultFetched)

        XCTAssertTrue(OpenAiTranslator.supportsFallbackSourceLanguages)
        let openAiFetched = try await OpenAiTranslator.fetchSupportedSourceLanguages(apiKey: "key", urlSession: .shared)
        XCTAssertNil(openAiFetched)

        XCTAssertTrue(GeminiTranslator.supportsFallbackSourceLanguages)
        let geminiFetched = try await GeminiTranslator.fetchSupportedSourceLanguages(apiKey: "key", urlSession: .shared)
        XCTAssertNil(geminiFetched)
    }

    func testTestTranslatorSupportsFallbackLanguages() async throws {
        XCTAssertTrue(TestTranslator.supportsFallbackSourceLanguages)
        let defaultSet = try await TestTranslator.fetchSupportedSourceLanguages(apiKey: "", urlSession: .shared)
        XCTAssertEqual(defaultSet, ["en", "de", "fr", "sv", "nl", "es", "ja", "zh"])

        let previousOverride = TestTranslator.supportedSourceLanguagesOverride
        defer { TestTranslator.supportedSourceLanguagesOverride = previousOverride }

        TestTranslator.supportedSourceLanguagesOverride = ["en", "es"]
        let overriddenSet = try await TestTranslator.fetchSupportedSourceLanguages(apiKey: "", urlSession: .shared)
        XCTAssertEqual(overriddenSet, ["en", "es"])
    }

    func testSourceLanguageSupportCacheSeparatesTranslatorAndApiKey() {
        let cache = SourceLanguageSupportCache()
        XCTAssertNil(cache.cachedLanguages(for: "deepl", apiKey: "key-1"))

        cache.store(["en", "es"], for: "deepl", apiKey: "key-1")
        cache.store(["en", "fr"], for: "deepl", apiKey: "key-2")
        cache.store(["en", "de"], for: "google", apiKey: "key-1")

        XCTAssertEqual(cache.cachedLanguages(for: "deepl", apiKey: "key-1"), ["en", "es"])
        XCTAssertEqual(cache.cachedLanguages(for: "deepl", apiKey: "key-2"), ["en", "fr"])
        XCTAssertEqual(cache.cachedLanguages(for: "google", apiKey: "key-1"), ["en", "de"])
    }

    func testTranslationProcessorRejectsUnsupportedFallbackLanguage() async {
        let previousOverride = TestTranslator.supportedSourceLanguagesOverride
        TestTranslator.supportedSourceLanguagesOverride = ["en", "de"]

        let document = PleasantTranslateDocument()
        document.translationService = TestTranslator.self
        document.sourceLanguage = GenericSourceLanguageHandler(language: .spanish)

        let translatorId = TestTranslator.identifier
        let modelId = TestTranslator.modelIdentifierForSupportCache
        let sourceCode = document.sourceLanguage.twoLetterCode
        let targetCode = document.targetLanguage.twoLetterCode
        LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        defer {
            TestTranslator.supportedSourceLanguagesOverride = previousOverride
            LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        }

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSentences(count: 1)

        let result = await processor.process(input: sentences)

        switch result {
        case .success:
            XCTFail("Expected TranslationProcessor.process to fail for unsupported fallback language")
        case .failure(let error):
            guard let translatorError = error as? TranslatorError,
                  case .unsupportedSourceLanguage(let languageName, let serviceName) = translatorError else {
                XCTFail("Expected TranslatorError.unsupportedSourceLanguage, got \(error)")
                return
            }
            XCTAssertEqual(languageName, GenericSourceLanguageHandler(language: .spanish).displayName)
            XCTAssertEqual(serviceName, TestTranslator.displayName)
            let description = translatorError.errorDescription ?? ""
            XCTAssertTrue(description.contains("Spanish"))
            XCTAssertTrue(description.contains(TestTranslator.displayName))
            XCTAssertEqual(
                LanguagePairSupportStore.shared.status(translator: translatorId, model: modelId, source: sourceCode, target: targetCode),
                .unsupported
            )
        }
    }

    func testTranslationProcessorResolvesBaseSubtagForFallbackLanguage() async {
        let previousOverride = TestTranslator.supportedSourceLanguagesOverride
        let previousLastSourceLanguage = TestTranslator.lastInitializedSourceLanguage
        TestTranslator.supportedSourceLanguagesOverride = ["en", "zh"]
        TestTranslator.lastInitializedSourceLanguage = nil

        let document = PleasantTranslateDocument()
        document.translationService = TestTranslator.self
        document.sourceLanguage = GenericSourceLanguageHandler(language: .simplifiedChinese)

        let translatorId = TestTranslator.identifier
        let modelId = TestTranslator.modelIdentifierForSupportCache
        let sourceCode = document.sourceLanguage.twoLetterCode
        let targetCode = document.targetLanguage.twoLetterCode
        LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        defer {
            TestTranslator.supportedSourceLanguagesOverride = previousOverride
            TestTranslator.lastInitializedSourceLanguage = previousLastSourceLanguage
            LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        }

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSentences(count: 1)

        let result = await processor.process(input: sentences)

        switch result {
        case .success:
            XCTAssertEqual(TestTranslator.lastInitializedSourceLanguage, "zh")
            XCTAssertEqual(
                LanguagePairSupportStore.shared.status(translator: translatorId, model: modelId, source: sourceCode, target: targetCode),
                .supported
            )
        case .failure(let error):
            XCTFail("Expected TranslationProcessor.process to succeed, got \(error)")
        }
    }

    func testTranslationProcessorRejectsServiceWithoutFallbackSupport() async {
        let document = PleasantTranslateDocument()
        document.translationService = UnsupportedFallbackTranslator.self
        document.sourceLanguage = GenericSourceLanguageHandler(language: .spanish)

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSentences(count: 1)

        let result = await processor.process(input: sentences)

        switch result {
        case .success:
            XCTFail("Expected TranslationProcessor.process to fail when service does not support fallback languages")
        case .failure(let error):
            guard let translatorError = error as? TranslatorError,
                  case .unsupportedSourceLanguage(let languageName, let serviceName) = translatorError else {
                XCTFail("Expected TranslatorError.unsupportedSourceLanguage, got \(error)")
                return
            }
            XCTAssertEqual(languageName, GenericSourceLanguageHandler(language: .spanish).displayName)
            XCTAssertEqual(serviceName, UnsupportedFallbackTranslator.displayName)
        }
    }

    func testLanguagePairSupportStorePersistsEntryReasonAndClears() {
        let suiteName = "com.pleasantsoftware.PleasantTranslateTests.LanguagePairSupportStore.\(UUID().uuidString)"
        guard let userDefaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let store = LanguagePairSupportStore(userDefaults: userDefaults)
        store.setStatus(.unsupported, reason: "No Klingon", translator: "openai", model: "gpt-4o", source: "tlh", target: "ja")
        store.setStatus(.supported, reason: nil, translator: "openai", model: "gpt-4o", source: "en", target: "ja")

        let reloadedStore = LanguagePairSupportStore(userDefaults: userDefaults)
        XCTAssertEqual(reloadedStore.status(translator: "openai", model: "gpt-4o", source: "tlh", target: "ja"), .unsupported)
        XCTAssertEqual(reloadedStore.entry(translator: "openai", model: "gpt-4o", source: "tlh", target: "ja")?.reason, "No Klingon")
        XCTAssertEqual(reloadedStore.status(translator: "openai", model: "gpt-4o", source: "en", target: "ja"), .supported)

        reloadedStore.clear(translator: "openai", model: "gpt-4o", source: "tlh", target: "ja")
        XCTAssertNil(reloadedStore.entry(translator: "openai", model: "gpt-4o", source: "tlh", target: "ja"))
        XCTAssertEqual(reloadedStore.status(translator: "openai", model: "gpt-4o", source: "en", target: "ja"), .supported)

        reloadedStore.clearAll()
        XCTAssertNil(reloadedStore.entry(translator: "openai", model: "gpt-4o", source: "en", target: "ja"))
    }

    func testUnsupportedLanguagePairErrorDescription() {
        let error = TranslatorError.unsupportedLanguagePair(
            sourceName: "Klingon",
            targetName: "Japanese",
            serviceName: "OpenAI",
            reason: "Not supported"
        )
        let description = error.errorDescription ?? ""
        XCTAssertTrue(description.contains("OpenAI"))
        XCTAssertTrue(description.contains("Klingon"))
        XCTAssertTrue(description.contains("Japanese"))
        XCTAssertTrue(description.contains("not PleasantTranslate"))
        XCTAssertTrue(description.contains("Not supported"))
    }

    func testTranslationProcessorCachesSupportedLLMLanguagePair() async {
        let document = PleasantTranslateDocument()
        document.translationService = MockLLMPairCheckTranslator.self
        document.sourceLanguage = GenericSourceLanguageHandler(language: .spanish)

        let translatorId = MockLLMPairCheckTranslator.identifier
        let modelId = MockLLMPairCheckTranslator.modelIdentifierForSupportCache
        let sourceCode = document.sourceLanguage.twoLetterCode
        let targetCode = document.targetLanguage.twoLetterCode

        LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        MockLLMPairCheckTranslator.verifyCallCount = 0
        MockLLMPairCheckTranslator.shouldThrowUnsupported = false
        defer {
            LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
            MockLLMPairCheckTranslator.verifyCallCount = 0
            MockLLMPairCheckTranslator.shouldThrowUnsupported = false
        }

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSentences(count: 1)

        let firstResult = await processor.process(input: sentences)
        guard case .success = firstResult else {
            XCTFail("Expected first TranslationProcessor.process to succeed, got \(firstResult)")
            return
        }
        XCTAssertEqual(MockLLMPairCheckTranslator.verifyCallCount, 1)
        XCTAssertEqual(
            LanguagePairSupportStore.shared.status(translator: translatorId, model: modelId, source: sourceCode, target: targetCode),
            .supported
        )

        let secondResult = await processor.process(input: sentences)
        guard case .success = secondResult else {
            XCTFail("Expected second TranslationProcessor.process to succeed, got \(secondResult)")
            return
        }
        XCTAssertEqual(MockLLMPairCheckTranslator.verifyCallCount, 1)
    }

    func testTranslationProcessorCachesUnsupportedLLMLanguagePairWithReason() async {
        let document = PleasantTranslateDocument()
        document.translationService = MockLLMPairCheckTranslator.self
        document.sourceLanguage = GenericSourceLanguageHandler(language: .spanish)

        let translatorId = MockLLMPairCheckTranslator.identifier
        let modelId = MockLLMPairCheckTranslator.modelIdentifierForSupportCache
        let sourceCode = document.sourceLanguage.twoLetterCode
        let targetCode = document.targetLanguage.twoLetterCode

        LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        MockLLMPairCheckTranslator.verifyCallCount = 0
        MockLLMPairCheckTranslator.shouldThrowUnsupported = true
        defer {
            LanguagePairSupportStore.shared.clear(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
            MockLLMPairCheckTranslator.verifyCallCount = 0
            MockLLMPairCheckTranslator.shouldThrowUnsupported = false
        }

        let processor = TranslationProcessor(inputProvider: nil, document: document)
        let sentences = makeSentences(count: 1)

        let firstResult = await processor.process(input: sentences)
        switch firstResult {
        case .success:
            XCTFail("Expected first TranslationProcessor.process to fail")
        case .failure(let error):
            guard let translatorError = error as? TranslatorError,
                  case let .unsupportedLanguagePair(sourceName, targetName, serviceName, reason) = translatorError else {
                XCTFail("Expected TranslatorError.unsupportedLanguagePair, got \(error)")
                return
            }
            XCTAssertEqual(sourceName, document.sourceLanguage.displayName)
            XCTAssertEqual(targetName, document.targetLanguage.displayName)
            XCTAssertEqual(serviceName, MockLLMPairCheckTranslator.displayName)
            XCTAssertEqual(reason, "Mock reason")
        }

        XCTAssertEqual(MockLLMPairCheckTranslator.verifyCallCount, 1)
        let cachedEntry = LanguagePairSupportStore.shared.entry(translator: translatorId, model: modelId, source: sourceCode, target: targetCode)
        XCTAssertEqual(cachedEntry?.status, .unsupported)
        XCTAssertEqual(cachedEntry?.reason, "Mock reason")

        let secondResult = await processor.process(input: sentences)
        switch secondResult {
        case .success:
            XCTFail("Expected second TranslationProcessor.process to fail from cache")
        case .failure(let error):
            guard let translatorError = error as? TranslatorError,
                  case let .unsupportedLanguagePair(sourceName, targetName, serviceName, reason) = translatorError else {
                XCTFail("Expected TranslatorError.unsupportedLanguagePair, got \(error)")
                return
            }
            XCTAssertEqual(sourceName, document.sourceLanguage.displayName)
            XCTAssertEqual(targetName, document.targetLanguage.displayName)
            XCTAssertEqual(serviceName, MockLLMPairCheckTranslator.displayName)
            XCTAssertEqual(reason, "Mock reason")
        }
        XCTAssertEqual(MockLLMPairCheckTranslator.verifyCallCount, 1)
    }
}
