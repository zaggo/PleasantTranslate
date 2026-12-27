//
//  TestTranslator.swift
//  PleasantTranslate
//

import Foundation
import SwiftUI
import os

final class TestTranslator: Translator {
    static var displayName: String { NSLocalizedString("Test (Passthrough)", comment: "") }
    static var identifier: TranslatorIdentifier { "test.passthrough" }
    static let needsApiKey = false
    static let supportsFallbackSourceLanguages = true
    static let defaultSupportedSourceLanguages: Set<String> = ["en", "de", "fr", "sv", "nl", "es", "ja", "zh"]
    nonisolated(unsafe) static var supportedSourceLanguagesOverride: Set<String>?
    nonisolated(unsafe) static var lastInitializedSourceLanguage: String?

    static func fetchSupportedSourceLanguages(apiKey: String, urlSession: URLSession) async throws -> Set<String>? {
        supportedSourceLanguagesOverride ?? defaultSupportedSourceLanguages
    }

    static let latencyDefaultsKey = "testTranslatorLatencyMs"
    static var defaultLatencyMs: Double {
        get {
            UserDefaults.standard.object(forKey: latencyDefaultsKey) as? Double ?? 100.0
        }
        set {
            UserDefaults.standard.set(newValue, forKey: latencyDefaultsKey)
        }
    }

    static var settingsView: AnyView? {
        AnyView(TestTranslatorSettingsView())
    }

    // MARK: - Initialization
    required convenience init(apiKey: String,
                              sourceLanguage: String,
                              targetLanguage: String,
                              glossary: [String: String],
                              progress: Progress) throws {
        self.init(latencyMs: Self.defaultLatencyMs,
                  sourceLanguage: sourceLanguage,
                  targetLanguage: targetLanguage,
                  glossary: glossary,
                  progress: progress)
    }

    init(latencyMs: Double,
         sourceLanguage: String = "en",
         targetLanguage: String = "de",
         glossary: [String: String] = [:],
         progress: Progress = Progress()) {
        self.latencyMs = latencyMs
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.glossary = glossary
        self.progress = progress
        Self.lastInitializedSourceLanguage = sourceLanguage
    }

    // MARK: - Service
    func translate(batch: TranslationBatch) async throws -> TranslationBatch {
        guard !batch.isEmpty else { return [] }
        if progress.isCancelled {
            throw TranslatorError.translationCancelled
        }

        if latencyMs > 0 {
            let sleepTask = Task {
                try await Task.sleep(for: .milliseconds(latencyMs))
            }
            progress.cancellationHandler = {
                sleepTask.cancel()
            }
            defer {
                progress.cancellationHandler = nil
            }
            if progress.isCancelled {
                sleepTask.cancel()
                throw TranslatorError.translationCancelled
            }
            try await withTaskCancellationHandler {
                try await sleepTask.value
            } onCancel: {
                sleepTask.cancel()
            }
        }

        if progress.isCancelled {
            throw TranslatorError.translationCancelled
        }

        return batch.map { request in
            TranslationRequest(
                index: request.index,
                sentence: request.sentence.translate(with: request.sentence.text),
                originalCharacterCount: request.originalCharacterCount
            )
        }
    }

    // MARK: - Properties
    let latencyMs: Double
    private let sourceLanguage: String
    private let targetLanguage: String
    let progress: Progress
    var glossary: [String: String]

    let maxTranslationsPerRequest = 10
    let executeParallelRequests = false

    lazy var logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.pleasantsoftware.PleasantTranslate",
        category: String(describing: Self.self)
    )
}

struct TestTranslatorSettingsView: View {
    @AppStorage(TestTranslator.latencyDefaultsKey) private var latencyMs: Double = 100.0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Latency:")
                Spacer()
                Text("\(Int(latencyMs)) ms")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $latencyMs, in: 0...2000, step: 50)
        }
        .padding(.vertical, 2)
    }
}
