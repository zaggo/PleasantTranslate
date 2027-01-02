//
//  TranslationProcessorView.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 15.05.21.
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

struct TranslationSettingsView: View {
    var body: some View {
        VStack(spacing: 5) {
            Text("Service: \(processor.translationServiceName)")
            if let settingsView = processor.document?.translationService.settingsView {
                settingsView
            }
            if processor.document?.translationService.needsApiKey == true {
                Button("API Key") {
                    showApiKeyManager.toggle()
                }
                .popover(isPresented: $showApiKeyManager) {
                    if let transaltionService = processor.document?.translationService {
                        let vm = ApiKeyManagementViewModel(with: transaltionService)
                        ApiKeyManagementView(viewModel: vm)
                    }
                }
            }
            if let service = processor.document?.translationService, service.supportsTranslationContext {
                translationContextView(supportsAuto: service.supportsAutoContextDetection)
            }
            glossarySectionView
            if let progress = processor.progress {
                ProgressView(progress)
            }
            if let time = processor.processingTime {
                VStack(spacing: 0) {
                    Text("Translation finished after")
                    Text(time)
                }
            }
            if processor.processorState.didProcess {
                Text("\(processor.translatedCharacterCount) characters translated with \(processor.translationServiceName), \(processor.toTranslateCharacterCount-processor.translatedCharacterCount) translated with glossary")
                if let usage = processor.usageSummary {
                    Text(formatUsageText(usage, isEstimate: false))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else if let estimate = processor.estimatedUsageSummary {
                Text(formatUsageText(estimate, isEstimate: true))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func translationContextView(supportsAuto: Bool) -> some View {
        let availableModes = TranslationContextMode.allCases.filter { $0 != .auto || supportsAuto }

        VStack(alignment: .leading, spacing: 4) {
            Picker("Context:", selection: $processor.contextMode) {
                ForEach(availableModes) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)

            if processor.contextMode == .auto, supportsAuto {
                HStack(alignment: .top, spacing: 4) {
                    TextField("Detected context (auto on translate)", text: $processor.detectedContext, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                    Button {
                        processor.detectContextNow()
                    } label: {
                        if processor.isDetectingContext {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Detect")
                        }
                    }
                    .disabled(processor.isDetectingContext)
                }
                if let error = processor.contextDetectionError {
                    Text(error)
                        .font(.caption2)
                        .foregroundColor(.red)
                }
            } else if processor.contextMode == .custom {
                TextField("e.g. 1970s British sitcom, informal...", text: $processor.customContext, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
            } else if let description = processor.contextMode.promptDescription {
                Text(description)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .onChange(of: supportsAuto) { _, canAutoDetect in
            if !canAutoDetect, processor.contextMode == .auto {
                processor.contextMode = .off
            }
        }
    }

    @ViewBuilder
    private var glossarySectionView: some View {
        let primaryCode = processor.document?.targetLanguage.twoLetterCode
        let secondaryHandler: (any TargetLanguageHandler.Type)? = {
            if case .target(let handler) = processor.document?.secondaryTargetLanguage {
                return handler
            }
            return nil
        }()

        VStack(alignment: .leading, spacing: 4) {
            if let secondaryHandler, let primaryCode, let primaryName = processor.document?.targetLanguage.displayName {
                let primaryCount = processor.glossariesByTarget[primaryCode]?.count ?? 0
                let secondaryCode = secondaryHandler.twoLetterCode
                let secondaryCount = processor.glossariesByTarget[secondaryCode]?.count ?? 0

                HStack {
                    Text("Glossary (\(primaryName)): \(primaryCount) translations")
                    Button("Clear") {
                        pendingClearTarget = (code: primaryCode, name: primaryName, count: primaryCount)
                    }
                    .disabled(primaryCount == 0)
                }
                HStack {
                    Text("Glossary (\(secondaryHandler.displayName)): \(secondaryCount) translations")
                    Button("Clear") {
                        pendingClearTarget = (code: secondaryCode, name: secondaryHandler.displayName, count: secondaryCount)
                    }
                    .disabled(secondaryCount == 0)
                }
            } else {
                HStack {
                    Text("Glossary contains \(processor.glossary.count) translations")
                    Button("Clear") {
                        if let primaryCode, let primaryName = processor.document?.targetLanguage.displayName {
                            pendingClearTarget = (code: primaryCode, name: primaryName, count: processor.glossary.count)
                        } else {
                            showClearAllGlossaryConfirmation = true
                        }
                    }
                    .disabled(processor.glossary.isEmpty)
                }
            }
        }
        .alert("Clear Glossary?", isPresented: Binding(
            get: { pendingClearTarget != nil },
            set: { if !$0 { pendingClearTarget = nil } }
        )) {
            Button("Clear", role: .destructive) {
                if let target = pendingClearTarget {
                    processor.clearGlossary(for: target.code)
                    pendingClearTarget = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingClearTarget = nil
            }
        } message: {
            if let target = pendingClearTarget {
                Text("This will remove all \(target.count) cached translations for \(target.name) from the glossary.")
            }
        }
        .alert("Clear Glossary?", isPresented: $showClearAllGlossaryConfirmation) {
            Button("Clear", role: .destructive) {
                processor.clearGlossary()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will remove all \(processor.glossary.count) cached translations from the glossary.")
        }
    }

    private func formatUsageText(_ usage: TranslationUsageSummary, isEstimate: Bool) -> String {
        let prefix = isEstimate ? "Est. usage: ~" : "Usage: "
        let tokensPart = "\(prefix)\(usage.promptTokens) in / \(isEstimate ? "~" : "")\(usage.completionTokens) out tokens"
        if let cost = usage.estimatedCostUSD {
            return "\(tokensPart) (\(String(format: isEstimate ? "~$%.4f" : "$%.4f", cost)))"
        }
        return tokensPart
    }

    @ObservedObject var processor: TranslationProcessor
    @AppStorage(OpenAiTranslator.modelDefaultsKey) private var selectedOpenAiModel: String = OpenAiTranslator.defaultModel
    @AppStorage(GeminiTranslator.modelDefaultsKey) private var selectedGeminiModel: String = GeminiTranslator.defaultModel
    @AppStorage(GeminiTranslator.batchSizeDefaultsKey) private var selectedGeminiBatchSize: Int = GeminiBatchSizeOption.oneThousand.rawValue
    @State private var showApiKeyManager: Bool = false
    @State private var showClearAllGlossaryConfirmation: Bool = false
    @State private var pendingClearTarget: (code: LanguageTwoLetterCode, name: String, count: Int)? = nil
}

#if DEBUG
struct TranslationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        TranslationSettingsView(processor: .sample)
    }
}
#endif
