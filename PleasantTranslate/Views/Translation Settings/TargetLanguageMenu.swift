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
            ForEach(document.availableTargetLanguages) { option in
                Button(option.displayName + supportBadge(for: option.id, document: document, supportStore: supportStore), action: {
                    document.targetLanguage = option.payload
                })
            }
        } label: {
            Label(document.targetLanguage.displayName,
                  systemSymbol: .ear)
        }
    }

    @ObservedObject var document: PleasantTranslateDocument
    @ObservedObject private var supportStore = LanguagePairSupportStore.shared
}

struct SecondaryTargetLanguageMenu: View {
    var body: some View {
        Menu {
            Button(NSLocalizedString("None", comment: "")) {
                document.secondaryTargetLanguage = .none
            }
            Button(String(format: NSLocalizedString("Source (%@)", comment: ""), document.sourceLanguage.displayName)) {
                document.secondaryTargetLanguage = .source
            }
            Divider()
            ForEach(document.availableTargetLanguages.filter { $0.id != document.targetLanguage.twoLetterCode }) { option in
                Button(option.displayName + supportBadge(for: option.id, document: document, supportStore: supportStore), action: {
                    document.secondaryTargetLanguage = .target(option.payload)
                })
            }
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
        return " ✓"
    case .unsupported:
        return " ✕"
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
