//
//  TargetLanguageMenu.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 09.05.21.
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
import SFSafeSymbols

struct TargetLanguageMenu: View {
    var body: some View {
        Menu {
            Picker("", selection: selectedTargetCodeBinding) {
                ForEach(document.availableTargetLanguages) { option in
                    Text(option.displayName + supportBadge(for: option.id, document: document, supportStore: supportStore))
                        .tag(option.id)
                }
            }
            .labelsHidden()
        } label: {
            Label(document.targetLanguage.displayName,
                  systemSymbol: .ear)
        }
    }

    private var selectedTargetCodeBinding: Binding<String> {
        Binding(
            get: { document.targetLanguage.twoLetterCode },
            set: { newCode in
                if let option = document.availableTargetLanguages.first(where: { $0.id == newCode }) {
                    document.targetLanguage = option.payload
                }
            }
        )
    }

    @ObservedObject var document: PleasantTranslateDocument
    @ObservedObject private var supportStore = LanguagePairSupportStore.shared
}

struct SecondaryTargetLanguageMenu: View {
    var body: some View {
        Menu {
            Picker("", selection: selectedSecondaryKeyBinding) {
                Text(NSLocalizedString("None", comment: ""))
                    .tag("none")
                Text(String(format: NSLocalizedString("Source (%@)", comment: ""), document.sourceLanguage.displayName))
                    .tag("source")
                Divider()
                ForEach(document.availableTargetLanguages.filter { $0.id != document.targetLanguage.twoLetterCode }) { option in
                    Text(option.displayName + supportBadge(for: option.id, document: document, supportStore: supportStore))
                        .tag(option.id)
                }
            }
            .labelsHidden()
        } label: {
            switch document.secondaryTargetLanguage {
            case .none:
                Image(systemSymbol: .plus)
            case .source:
                Label(document.sourceLanguage.displayName, systemSymbol: .plus)
            case .target(let handler):
                Label(handler.displayName, systemSymbol: .plus)
            }
        }
        .accessibilityLabel(NSLocalizedString("Secondary Target Language", comment: ""))
    }

    private var selectedSecondaryKeyBinding: Binding<String> {
        Binding(
            get: { document.secondaryTargetLanguage.serializedValue },
            set: { newValue in
                switch newValue {
                case "none":
                    document.secondaryTargetLanguage = .none
                case "source":
                    document.secondaryTargetLanguage = .source
                default:
                    if let option = document.availableTargetLanguages.first(where: { $0.id == newValue }) {
                        document.secondaryTargetLanguage = .target(option.payload)
                    }
                }
            }
        )
    }

    @ObservedObject var document: PleasantTranslateDocument
    @ObservedObject private var supportStore = LanguagePairSupportStore.shared
}

private func supportBadge(
    for targetCode: String,
    document: PleasantTranslateDocument,
    supportStore: LanguagePairSupportStore
) -> String {
    switch supportStore.status(
        translator: document.translationService.identifier,
        model: document.translationService.modelIdentifierForSupportCache,
        source: document.sourceLanguage.twoLetterCode,
        target: targetCode
    ) {
    case .supported:
        return " (✓)"
    case .unsupported:
        return " (✕)"
    case nil:
        return ""
    }
}

#if DEBUG
struct LanguageMenu_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: 4) {
            TargetLanguageMenu(document: .sample)
            SecondaryTargetLanguageMenu(document: .sample)
        }
    }
}
#endif
