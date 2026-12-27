# PleasantTranslate

A document-based macOS SwiftUI application (deployment target: macOS 13.0) for automated translation of `.srt` subtitle files. Instead of translating isolated lines, it reconstructs full sentences across line/subtitle boundaries, translates them with glossary caching, and splits translations back into timed subtitle lines.

---

## Architecture

The app uses a **Document-Centric Pipeline (Chain-of-Responsibility) + MVVM** architecture:

- **Entry & Document Scene:** `PleasantTranslate/PleasantTranslateApp.swift` defines a `DocumentGroup` backed by `PleasantTranslateDocument` (`FileDocument`, `ObservableObject`) and menu commands (`PreviousProcessorCommand`, `NextProcessorCommand`) via `@FocusedSceneValue`.
- **Document & Persistence:** `PleasantTranslate/Model/PleasantTranslateDocument.swift` owns project settings (`sourceLanguage`, `targetLanguage`, `translationService`, persisted via `@LocalUserDefault` and per-document) and the ordered `processors` chain. Documents serialize to JSON via `PleasantTranslateDocumentDTO`.
- **UI Layout:** `PleasantTranslate/Views/DocumentView.swift` renders a `NavigationSplitView`:
  - **Sidebar:** `ProjectSettingsView` + each processor's `settingsView` (`ProcessingStepView`) and `DataflowIndicator`.
  - **Detail:** Selected processor's `resultsView` (`ProcessingResultView`) or `alternativeResultsView` (e.g., Issues / Changes) via a toolbar segmented picker.

### Processing Pipeline (`Processor`)

`PleasantTranslate/Model/Processors/Processor.swift` is the base class (`ObservableObject`, `Codable`, `Identifiable`, `Hashable`) for all pipeline stages:

1. **Pull-Based Execution & Caching:** Calling `process()` on any stage recursively pulls from `inputProvider.process(ifOutdated: lastInputVersion)`. Results are wrapped in `VersionedProcessingResult` (`version: Int`, `processingResult: Result<Any, Error>`) and reused if the upstream version matches `lastInputVersion`. Concurrent `process()` calls on the same processor are coalesced via `activeProcessingTask`.
2. **Reactive Invalidation:** Combine bindings observe `inputProvider.$cachedResult` and `$lastInputVersion`, calling `resetProcessor()` on `@MainActor` when upstream outputs or local settings change.
3. **State Machine:** `ProcessorState` tracks `.waitingForInput`, `.readyToProcess`, `.processing`, `.processed`, and `.error(Error)`.
4. **Protocols:**
   - `OptionalProcessor`: Adds an enable/disable toggle in the sidebar (`PurgeCCProcessor`, `PrewashProcessor`, `MergeProcessor`, `TimeshiftProcessor`).
   - `DisabledSubtitleIdsProvider`: Allows users to suppress per-subtitle changes (`PurgeCCProcessor`, `PrewashProcessor`).

#### Pipeline Stages (in execution order)

1. `ImportProcessor` — Loads `.srt` text, normalizes CRLF, strips HTML tags, auto-detects source language from filename.
2. `ParserProcessor` — Parses raw text into `[Subtitle]` (`id`, `SubtitleTimecode`, `lines`), records `Issue`s, optionally drops leading/trailing ad subtitles.
3. `PurgeCCProcessor` *(Optional)* — Strips closed-caption annotations (speaker labels, sound cues, lyrics).
4. `PrewashProcessor` *(Optional)* — Removes continuation patterns (e.g., ellipses) and unwanted characters via `SourceLanguageHandler`.
5. `ParseSentencesProcessor` — Uses Apple's `NaturalLanguage` framework to merge fragments into `[Sentence]` with `SentenceSource` back-references (`subtitleIndex`, `lineIndex`, `range`).
6. `TranslationProcessor` — Translates `[Sentence]` using the selected `Translator`, maintaining a per-document `glossary: [String: String]` to avoid duplicate API calls.
7. `SplitTranslationsProcessor` — Splits translated sentences back into subtitle lines proportional to original line lengths, refined by `TargetLanguageHandler` triggers; indexes output by `subtitleIndex` to preserve alignment.
8. `MergeProcessor` *(Optional)* — Combines translated and original subtitles (matched by `Subtitle.id`) for bilingual output.
9. `TimeshiftProcessor` *(Optional)* — Shifts subtitle timecodes.
10. `ExportProcessor` — Formats `[Subtitle]` back to `.srt` and writes atomically to disk.

---

## Extensible Subsystems

- **Translators** (`PleasantTranslate/Model/Translator/`):
  - `Translator` protocol handles batching, parallel/sequential execution, `Progress` tracking, and `glossary` lookup/updates.
  - Implementations: `DeeplTranslator`, `GoogleTranslator` (uses `X-goog-api-key` header), `OpenAiTranslator`, `FoundationModelsTranslator` (`macOS 26.0+` Apple `TranslationSession`, no API key).
  - API keys are stored in macOS Keychain via `ApiKeyStorage` (`NSLock`-synchronized singleton using `KeychainAccess`) and managed by `ApiKeyManagementViewModel`.
- **Source Language Handlers** (`PleasantTranslate/Model/SourceLanguageHandler/`):
  - Provide `NLLanguage`, continuation patterns, and unwanted-character rules (`en`, `de`, `fr`, `sv`, `nl`).
- **Target Language Handlers** (`PleasantTranslate/Model/TargetLanguageHandler/`):
  - Provide `NLTokenizer`, `maxLineLength`, and word/punctuation split triggers (`ja`, `en`, `de`).

---

## Dependencies & Testing

- **Swift Packages** (`PleasantTranslate.xcodeproj/project.pbxproj`):
  - `KeychainAccess` (`4.2.2`)
  - `SFSafeSymbols` (`4.1.0`)
- **Tests** (`PleasantTranslateTests/`):
  - Covers `Subtitle`, `Sentence`, `ParserProcessor`, `PurgeCCProcessor`, `ParseSentencesProcessor`, `SplitTranslationsProcessor`, `SourceLanguageHandler`, and `String+Utilities`.
- **Run Tests:**
  ```sh
  xcodebuild test -scheme PleasantTranslate -destination 'platform=macOS'
  ```

---

## Known WIP / Notes

- `OpenAiTranslator`'s prompt formatting and newline-based response parsing are still experimental/WIP and scheduled for rework.
