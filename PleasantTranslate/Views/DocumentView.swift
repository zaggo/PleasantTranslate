//
//  DocumentView.swift
//  PleasantTranslate
//
//  Created by Eberhard Rensch on 02.01.23.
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
import UniformTypeIdentifiers

struct DocumentView: View {
    var body: some View {
        NavigationSplitView {
            ScrollViewReader { scrollViewProxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ProjectSettingsView(document: document)
                        ForEach(document.processors) { processor in
                            VStack {
                                DataflowIndicator(processor: processor)
                                let isSelected = processor == document.selectedProcessor
                                let backgroundColor = isSelected ? Color(.unemphasizedSelectedContentBackgroundColor) : Color(.alternatingContentBackgroundColors[1])
                                processor.settingsView
                                    .frame(maxWidth: .infinity)
                                    .background(backgroundColor)
                                    .cornerRadius(5)
                                    .padding(5)
                                    .onTapGesture {
                                        withAnimation {
                                            document.selectedProcessorId = .processorId(processor.id)
                                            document.autoexpand(processor)
                                        }
                                    }
                            }
                        }
                    }
                }
                .task(id: document.selectedProcessorId) {
                    guard case .processorId(let id) = document.selectedProcessorId else { return }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation {
                        scrollViewProxy.scrollTo(id)
                    }
                }
            }
            .frame(minWidth: 250, idealWidth: 250)
        } detail: {
            Group {
                if let selectedProcessor = document.selectedProcessor {
                    if selectedProcessor.alternativeResultsTitle == nil
                        || selectedOutput == .primary {
                        selectedProcessor.resultsView
                    } else {
                        selectedProcessor.alternativeResultsView
                    }
                } else {
                    Text("Select a processor in the sidebar")
                }
            }
            .toolbar {
                if let selectedProcessor = document.selectedProcessor,
                   let alternativeTitle = selectedProcessor.alternativeResultsTitle {
                    ToolbarItem(placement: .principal) {
                        Picker(selection: $selectedOutput) {
                            Text("Result").tag(ProcessorOutput.primary)
                            Text(alternativeTitle).tag(ProcessorOutput.alternative)
                        } label: {
                            Text("Processor Output")
                        }
                        .pickerStyle(SegmentedPickerStyle())
                    }
                }
            }
        }
        .overlay {
            if dropState.isTargetedSupportedFile {
                VStack(spacing: 12) {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 40))
                        .foregroundColor(.accentColor)
                    Text("Import SRT/MKV Source file")
                        .font(.headline)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                )
                .shadow(radius: 10)
                .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], delegate: DocumentFileDropDelegate(document: document, dropState: dropState))
    }
    
    @State private var selectedOutput: ProcessorOutput = .primary
    @StateObject private var dropState = DocumentDropState()
    @ObservedObject var document: PleasantTranslateDocument
    
    enum ProcessorOutput: Hashable {
        case primary
        case alternative
    }
}

@MainActor
final class DocumentDropState: ObservableObject {
    @Published private(set) var isTargetedSupportedFile: Bool = false
    private var activeToken: UUID?

    func beginDragSession() -> UUID {
        let token = UUID()
        activeToken = token
        isTargetedSupportedFile = false
        return token
    }

    func markSupportedIfCurrent(token: UUID) {
        guard activeToken == token else { return }
        isTargetedSupportedFile = true
    }

    func endDragSession() {
        activeToken = nil
        isTargetedSupportedFile = false
    }
}

private struct DocumentFileDropDelegate: DropDelegate {
    let document: PleasantTranslateDocument
    let dropState: DocumentDropState

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        let providers = info.itemProviders(for: [.fileURL])
        Task { @MainActor in
            let token = dropState.beginDragSession()
            if let suggestedName = providers.first?.suggestedName,
               ImportProcessor.isSupportedSourceFileName(suggestedName) {
                dropState.markSupportedIfCurrent(token: token)
                return
            }
            ImportProcessor.loadSupportedSourceFileUrl(from: providers) { url in
                guard url != nil else { return }
                Task { @MainActor in
                    dropState.markSupportedIfCurrent(token: token)
                }
            }
        }
    }

    func dropExited(info: DropInfo) {
        Task { @MainActor in
            dropState.endDragSession()
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let providers = info.itemProviders(for: [.fileURL])
        Task { @MainActor in
            dropState.endDragSession()
        }
        ImportProcessor.loadSupportedSourceFileUrl(from: providers) { url in
            guard let url else { return }
            Task { @MainActor in
                await document.importSourceFile(at: url)
            }
        }
        return true
    }
}

#if DEBUG
struct ProjectView_Previews: PreviewProvider {
    static var previews: some View {
        DocumentView(document: .sample)
    }
}
#endif
