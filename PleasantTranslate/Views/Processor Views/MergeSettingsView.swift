//
//  MergeSettingsView.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 08.01.23.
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

struct MergeSettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !processor.isEnabled {
                Text("Select a second language via + in Project Settings to enable multilingual merge.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                if let modeDescription = processor.activeModeDescription {
                    Text(modeDescription)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text("Processed Subtitles: \(processor.processedSubtitlesCount)")
            }
        }
    }
    
    @ObservedObject var processor: MergeProcessor
}

#if DEBUG
struct MergeSettingsView_Previews: PreviewProvider {
    static var previews: some View {
        MergeSettingsView(processor: MergeProcessor(inputProvider: nil, document: .sample))
    }
}
#endif
