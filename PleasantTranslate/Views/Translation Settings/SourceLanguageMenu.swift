//
//  SourceLanguageMenu.swift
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

struct SourceLanguageMenu: View {
    var body: some View {
        Menu {
            Picker("", selection: selectedSourceCodeBinding) {
                ForEach(document.explicitSourceLanguages) { option in
                    Text(option.displayName + supportBadge(for: option.id))
                        .tag(option.id)
                }
                if document.translationService.supportsFallbackSourceLanguages {
                    Divider()
                    ForEach(document.fallbackSourceLanguages) { option in
                        let baseLabel = String(localized: "\(option.displayName) (Generic)")
                        Text(baseLabel + supportBadge(for: option.id))
                            .tag(option.id)
                    }
                }
            }
            .labelsHidden()
        } label: {
            Label(document.sourceLanguage.displayName,
                  systemSymbol: .mouth)
        }
    }

    private var selectedSourceCodeBinding: Binding<String> {
        Binding(
            get: { document.sourceLanguage.twoLetterCode },
            set: { newCode in
                if let option = document.explicitSourceLanguages.first(where: { $0.id == newCode })
                    ?? document.fallbackSourceLanguages.first(where: { $0.id == newCode }) {
                    document.sourceLanguage = option.payload
                }
            }
        )
    }

    private func supportBadge(for sourceCode: String) -> String {
        switch supportStore.status(
            translator: document.translationService.identifier,
            model: document.translationService.modelIdentifierForSupportCache,
            source: sourceCode,
            target: document.targetLanguage.twoLetterCode
        ) {
        case .supported:
            return " (✓)"
        case .unsupported:
            return " (✕)"
        case nil:
            return ""
        }
    }
    
    @ObservedObject var document: PleasantTranslateDocument
    @ObservedObject private var supportStore = LanguagePairSupportStore.shared
}

#if DEBUG
struct SourceLanguageMenu_Previews: PreviewProvider {
    static var previews: some View {
        SourceLanguageMenu(document: .sample)
    }
}
#endif
