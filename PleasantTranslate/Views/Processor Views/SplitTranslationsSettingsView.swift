//
//  SplitTranslationsSettingsView.swift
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

struct SplitTranslationsSettingsView: View {
    @State private var showIssueSheet = false
    @ObservedObject var processor: SplitTranslationsProcessor

    private var splitOutput: SplitTranslationsOutput? {
        guard let result = processor.cachedResult?.processingResult,
              case .success(let output as SplitTranslationsOutput) = result else {
            return nil
        }
        return output
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("Number of Subtitles: \(processor.numberOfSubtitles)")
            if let output = splitOutput,
               output.secondary != nil,
               let secondaryCode = output.secondaryLanguageCode {
                Text("Issues (\(processor.languageDisplayName(for: output.primaryLanguageCode))): \(processor.issues.count)")
                Text("Issues (\(processor.languageDisplayName(for: secondaryCode))): \(processor.secondaryIssues.count)")
            } else {
                Text("Issues: \(processor.issues.count)")
            }
        }
    }
}

#if DEBUG
struct SplitTranslationsSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SplitTranslationsSettingsView(processor: .sample)
    }
}
#endif
