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
            HStack {
                Text("Glossary contains \(processor.glossary.count) translations")
                Button("Clear") {
                    showClearGlossaryConfirmation = true
                }
                .disabled(processor.glossary.isEmpty)
            }
            .alert("Clear Glossary?", isPresented: $showClearGlossaryConfirmation) {
                Button("Clear", role: .destructive) {
                    processor.clearGlossary()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This will remove all \(processor.glossary.count) cached translations from the glossary.")
            }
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
    @State private var showClearGlossaryConfirmation: Bool = false
}

#if DEBUG
struct TranslationSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        TranslationSettingsView(processor: .sample)
    }
}
#endif
