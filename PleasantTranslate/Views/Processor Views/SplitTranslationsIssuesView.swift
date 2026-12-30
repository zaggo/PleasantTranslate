//
//  SplitTranslationsIssuesView.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 16.05.21.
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

struct SplitTranslationsIssuesView: View {
    @ObservedObject var processor: SplitTranslationsProcessor

    private var splitOutput: SplitTranslationsOutput? {
        guard let result = processor.cachedResult?.processingResult,
              case .success(let output as SplitTranslationsOutput) = result else {
            return nil
        }
        return output
    }

    private var activeLanguageCode: LanguageTwoLetterCode? {
        guard let output = splitOutput else { return nil }
        if let selected = processor.selectedDisplayLanguage,
           selected == output.primaryLanguageCode || selected == output.secondaryLanguageCode {
            return selected
        }
        return output.primaryLanguageCode
    }

    private var isShowingSecondary: Bool {
        guard let output = splitOutput,
              output.secondary != nil,
              let secondaryCode = output.secondaryLanguageCode else {
            return false
        }
        return activeLanguageCode == secondaryCode
    }

    private var displayedIssues: [SplitTranslationsProcessor.Issue] {
        isShowingSecondary ? processor.secondaryIssues : processor.issues
    }

    private var displayedSubtitles: [Subtitle] {
        isShowingSecondary ? processor.secondaryTranslatedSubtitles : processor.translatedSubtitles
    }

    var body: some View {
        VStack(spacing: 8) {
            if let output = splitOutput,
               output.secondary != nil,
               let secondaryCode = output.secondaryLanguageCode,
               let activeCode = activeLanguageCode {
                Picker("Target Language", selection: Binding(
                    get: { activeCode },
                    set: { processor.selectedDisplayLanguage = $0 }
                )) {
                    Text("\(processor.languageDisplayName(for: output.primaryLanguageCode)) (\(processor.issues.count))")
                        .tag(output.primaryLanguageCode)
                    Text("\(processor.languageDisplayName(for: secondaryCode)) (\(processor.secondaryIssues.count))")
                        .tag(secondaryCode)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.top, 8)
            }

            if displayedIssues.isEmpty {
                Text("No Issues")
                    .font(.headline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(displayedIssues) { issue in
                            VStack(spacing: 10) {
                                Text(issue.reason.displayString)
                                    .bold()
                                SplitIssueView(sentence: issue.sentence,
                                               originalSubtitles: processor.originalSubtitles,
                                               translatedSubtitles: displayedSubtitles)
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}

#if DEBUG
struct SplitTranslationsIssuesView_Previews: PreviewProvider {
    static var previews: some View {
        SplitTranslationsIssuesView(processor: .sample)
    }
}
#endif
