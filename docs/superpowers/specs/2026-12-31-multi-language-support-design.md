# Multi-Language Support & Merge Refactoring Design

**Date:** 2026-12-31
**Branch:** `Multi-Language-Support`

## 1. Intent & Why

Currently, PleasantTranslate supports creating a bilingual subtitle track by manually toggling the `Merge` processor checkbox in the sidebar, which always combines the single translated language with the original source subtitles. Users cannot choose a *second target language* (e.g. Japanese + German) from the project settings, and enabling/disabling `Merge` is disconnected from the language configuration at the top of the sidebar.

This change replaces the manual `Merge` checkbox with an explicit second-language selector (`+`) next to the target language chooser in Project Settings. Selecting a second language automatically enables `Merge` for either `Source (<language>)` or any second target language; selecting `None` disables `Merge` and returns the pipeline and UI to single-language mode.

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- Add a `+` / second-language menu next to the target language chooser in `ProjectSettingsView`.
- Support `None`, `Source (<sourceLanguage>)`, and any target language other than the currently selected primary target language.
- Automatically enable `MergeProcessor` when a second language is selected, and disable it when `None` is selected.
- Remove the manual enable/disable checkbox from `MergeProcessor` while keeping the `Merge` step visible in the sidebar (with a hint when disabled).
- Support translating and splitting two target languages when a second target language is chosen, delivering both subtitle streams to `MergeProcessor`.
- Preserve backward compatibility when opening older `.pleasanttranslate` documents.

### Non-Goals
- Supporting 3+ simultaneous target languages.
- Configuring per-stream line order (primary is always first/top, secondary/source is second/bottom) or custom styling/colors per language.
- Splitting `Translate` and `Split Translations` into separate sidebar rows for the second language.

### Anti-Goals
- Running `Merge` independently of Project Settings (manual toggle must not remain).
- Losing or colliding cached glossary entries between primary and secondary target languages.

## 3. Constraints

- **Deployment target:** macOS 13.0+ (SwiftUI, Combine, `NaturalLanguage`).
- **Pipeline architecture:** `Processor` chain in `PleasantTranslateDocument.processors` uses pull-based `inputProvider.process(ifOutdated:)` and `VersionedProcessingResult`.
- **Single-session translators:** `FoundationModelsTranslator` (macOS 26.0+) and rate-limited cloud APIs (`DeeplTranslator`, `OpenAiTranslator`, `GeminiTranslator`, `GoogleTranslator`) make sequential execution of primary and secondary translation safer and cleaner than concurrent API bursts.

## 4. Approaches Considered

### Option 1: Dual-Language Mode Inside Existing `Translate` and `Split Translations` (Chosen)
Keep the 10-step sidebar unchanged. `TranslationProcessor` and `SplitTranslationsProcessor` run sequentially for the primary and (when configured) secondary target language, storing dual-language outputs and offering a language segmented switcher in their detail/issues views.

- **Pros:** Cleanest sidebar, unchanged `inputProvider` chain, straightforward `.pleasanttranslate` serialization, full visibility into both languages' translations, glossaries, and split issues.
- **Cons:** `TranslationProcessor` and `SplitTranslationsProcessor` carry richer internal state for single vs. dual mode.

### Option 2: Dynamic Second `Translate` / `Split` Steps in the Sidebar
Insert/show a second pair of `TranslationProcessor` and `SplitTranslationsProcessor` instances in `PleasantTranslateDocument.processors` when a second target language is active.

- **Pros:** Each stream has its own sidebar row and progress indicator.
- **Cons:** Complicates `availableProcessors`, `inputProvider` wiring, `MergeProcessor` dual-parent lookup, and document DTO serialization.

### Option 3: Headless Second Pass
Run the second language silently without exposing its translations, glossary, or split issues in the UI.

- **Pros:** Minimal UI changes.
- **Cons:** Users cannot inspect or debug the second language's translations, glossaries, or split issues.

## 5. Detailed Design

### 5.1 Document Model & Persistence (`PleasantTranslateDocument`, `PleasantTranslateDocumentDTO`)

Represent the secondary language choice on `PleasantTranslateDocument` with a dedicated type:

```swift
enum SecondaryTargetLanguage: Equatable {
    case none
    case source
    case target(any TargetLanguageHandler.Type)
}
```

- **Published property:** `@Published var secondaryTargetLanguage: SecondaryTargetLanguage = .none` (persisted via `@LocalUserDefault` for new documents or defaulted to `.none` — builder's call whether to persist in UserDefaults like `lastTargetLanguage`, though defaulting to `.none` or persisting a string code `"none"` / `"source"` / `twoLetterCode` is clean and consistent).
- **Collision guard:**
  - When `targetLanguage` changes to match `secondaryTargetLanguage` (when `.target(handler)` has the same `twoLetterCode`), `secondaryTargetLanguage` automatically resets to `.none`.
  - When `secondaryTargetLanguage` is set to `.target(handler)` matching `targetLanguage`, it is ignored or disallowed by the menu.
- **DTO serialization (`PleasantTranslateDocumentDTO`):**
  - Add `let secondaryTargetLanguage: String?` (`nil` / `"none"`, `"source"`, or target `twoLetterCode`).
  - **Legacy migration:** When decoding an older document where `dto.secondaryTargetLanguage == nil`, check the decoded `MergeProcessor.isEnabled`. If `true`, set `secondaryTargetLanguage = .source`; otherwise `.none`.
- **Merge enablement:** `MergeProcessor.isEnabled` reflects `document.secondaryTargetLanguage != .none` (synced via Combine binding or computed/updated from `document.$secondaryTargetLanguage`).

### 5.2 Project Settings UI (`ProjectSettingsView`, `TargetLanguageMenu`)

- **Collapsed summary:**
  - `.none`: `Source → Translator → Target`
  - `.source`: `Source → Translator → Target + Source`
  - `.target(second)`: `Source → Translator → Target + <Second>`
- **Expanded controls:**
  - Place a `+` menu button next to `TargetLanguageMenu` when `secondaryTargetLanguage == .none`.
  - When `secondaryTargetLanguage != .none`, display the secondary selection as a menu button (e.g. `+ Source (English) ▾` or `+ German ▾`) below or beside `TargetLanguageMenu` so the user can change or clear it directly.
  - **Menu contents:**
    1. `None` (resets `secondaryTargetLanguage = .none`)
    2. `Source (\(document.sourceLanguage.displayName))` (sets `.source`)
    3. `Divider()`
    4. All `document.availableTargetLanguages` except the currently selected `document.targetLanguage` (either omitted or disabled), with the same `LanguagePairSupportStore` support badges (`✓` / `✕`).
- **Support check (`hasCachedSupportEntry` / `recheckLanguageSupport`):**
  - Include the secondary target language (when `.target`) in `hasCachedSupportEntry` and `recheckLanguageSupport()` so cached support status for either language pair can be cleared.

### 5.3 Translation Stage (`TranslationProcessor`)

- **Output format:**
  - Continue returning `([Sentence], [Sentence])` when `secondaryTargetLanguage` is `.none` or `.source` (or unify on a `TranslationOutput` struct containing `primary: [Sentence]`, `original: [Sentence]`, and optional `secondary: [Sentence]?` — `TranslationOutput` is cleaner and avoids tuple ambiguity across `TranslationProcessor` and `SplitTranslationsProcessor`).
- **Sequential execution:**
  - Run translation for `document.targetLanguage` first, then (if `secondaryTargetLanguage` is `.target(secondHandler)`) run translation for `secondHandler`.
  - Share `Progress` across both passes (total unit count = `sentences.count` for single, `sentences.count * 2` for dual) and aggregate `translatedCharacterCount`, `processingTime`, and `usageSummary` (or store per-language stats).
  - Verify `LanguagePairSupportStore` / `fetchSupportedSourceLanguages` / `verifyLanguagePairSupport` for both `(source, primary)` and `(source, secondary)` when applicable.
- **Glossary management:**
  - Store glossaries keyed by target language code (`glossariesByTarget: [LanguageTwoLetterCode: [String: String]]`, migrating legacy `glossary` + `glossaryTarget` on decode) so primary and secondary translations maintain independent glossaries without overwriting each other.
  - In `TranslationSettingsView`, display glossary count / clear action for the active language(s) (or combined / per-tab).
- **Detail UI (`TranslationProcessor.resultsView`):**
  - When `secondary != nil`, show a segmented picker (`Primary (<lang>)` / `Secondary (<lang>)`) at the top of the detail view to switch between the two translated sentence lists.
- **Invalidation:**
  - Observe `document.$secondaryTargetLanguage` (specifically transitions between `.none`/`.source` and `.target(...)`, or changing the secondary target language). Switching between `.none` and `.source` does **not** need to invalidate `TranslationProcessor` or `SplitTranslationsProcessor` because the primary translation is identical; only `MergeProcessor` needs to reset.

### 5.4 Split Translations Stage (`SplitTranslationsProcessor`)

- **Output format:**
  - Produce a `SplitTranslationsOutput` (or `[Subtitle]` for single-language and a struct `{ primary: [Subtitle], secondary: [Subtitle]? }` — using a dedicated struct keeps `MergeProcessor` type-safe).
  - Note: Check any other consumers of `SplitTranslationsProcessor`'s output (e.g. `SplitTranslationsProcessor.translatedSubtitles` and `MergeProcessor` / `TimeshiftProcessor` when `Merge` is disabled). `MergeProcessor` always sits between `SplitTranslationsProcessor` and `TimeshiftProcessor` and passes `[Subtitle]` downstream! So `SplitTranslationsProcessor` can emit `SplitTranslationsOutput`, and `MergeProcessor` always outputs `[Subtitle]` (passing `primary` through unchanged when disabled, or merging `primary` + `original`/`secondary` when enabled).
- **Dual splitting:**
  - Always split `primary` sentences using `document.targetLanguageHandler`.
  - If `secondary` sentences are present (`case .target(let secondHandler)`), split `secondary` sentences using `secondHandler.init()`, recording any split issues per language.
- **Detail & Issues UI:**
  - When secondary target subtitles exist, show a segmented picker (`Primary (<lang>)` / `Secondary (<lang>)`) in `resultsView` and `SplitTranslationsIssuesView`, and show combined or per-language subtitle/issue counts in `SplitTranslationsSettingsView`.
- **Invalidation:**
  - Reset when `document.$secondaryTargetLanguage` changes to/from/between `.target(...)` languages (not needed for `.none` ↔ `.source`).

### 5.5 Merge Stage (`MergeProcessor`, `MergeSettingsView`)

- **Remove `OptionalProcessor` conformance:** `MergeProcessor` no longer conforms to `OptionalProcessor`, removing the checkbox from `ProcessingStepView`.
- **Enablement:** `MergeProcessor.isEnabled` is driven by `document.secondaryTargetLanguage != .none`. When `secondaryTargetLanguage` changes, `MergeProcessor.isEnabled` updates and `resetProcessor()` is called.
- **Processing (`process(input:)`):**
  - Unpack `SplitTranslationsOutput` (`primary`, optional `secondary`).
  - If `secondaryTargetLanguage == .none`: return `.success(output.primary)`.
  - If `secondaryTargetLanguage == .source`: look up `PurgeCCProcessor` output `[Subtitle]` as today, match by `Subtitle.id`, and return `primary.copyByReplacing(lines: primary.lines + original.lines)`.
  - If `secondaryTargetLanguage == .target(_)`: match `output.secondary` by `Subtitle.id`, and return `primary.copyByReplacing(lines: primary.lines + secondary.lines)`.
- **`MergeSettingsView`:**
  - When disabled (`secondaryTargetLanguage == .none`), display a concise hint explaining how to enable multilingual mode (via `+` next to Target Language in Project Settings).
  - When enabled, display the active merge mode (e.g. `Japanese + Source` or `Japanese + German`) and `Processed Subtitles: <count>`.

### 5.6 Export Filename (`ExportProcessor`)

- Update `ExportProcessor.proposedTargetUrl`:
  - `.none`: `name.<primary>.srt` (existing behavior)
  - `.source`: `name.<primary>+<source>.srt`
  - `.target(second)`: `name.<primary>+<second>.srt`

## 6. What's Left to the Builder

- Exact SwiftUI layout/spacing for the `+` button and secondary language menu in `ProjectSettingsView` and segmented pickers in `TranslationProcessor` / `SplitTranslationsProcessor` detail views.
- Updating `SampleData` / SwiftUI previews and unit tests (`SplitTranslationsProcessorTests`, `PleasantTranslateDocument` / `MergeProcessor` tests) to cover `.none`, `.source`, and `.target(...)` modes and legacy DTO migration.
