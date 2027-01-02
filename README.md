# PleasantTranslate
Better automated subtitle translation

If you need subtitles for a movie or TV show in a language other than English, you're often out of luck.

One solution might be to use an automated translation service like Google Translate or DeepL to translate existing subtitles. But the formatting of common SRT subtitle files makes this more or less impossible.

And this is where PleasantTranslate comes in.

## The problem
Just stuffing an SRT file into an automated translation service doesn't work. In addition to the subtitles, SRT files contain time code information, which might mess up the translation and also might get altered by the translation service. In addition to that, the written sentences are sometimes split over more than one line or even multiple subtitles (with different time codes).

Here's a short example from an SRT file:

```
12
00:04:34,260 --> 00:04:36,933
[MAN] Why did they stare at me?

13
00:04:41,180 --> 00:04:45,617
If she wouldn't have stared like that,
I would have kept running until I had the ball.

14
00:04:47,460 --> 00:04:52,488
Or especially there, if the shoe of
the guy hit the ball the right way...

15
00:04:52,660 --> 00:04:58,610
then I would have stayed on the 
field and I could have been on the goal.

16
00:05:14,709 --> 00:05:22,188
- It's the bloody <i>Mandy</i> and that boy. - Mum, where's
our presents? - Kensington, if theirs are here!
```

Subtitle #12 is the easiest one. It's a whole sentence in one line. The automated translation might get this one right by itself (as long as the subtitle number and time code stay intact).

In Subtitle #13, the problems begin. There's a hard `CR` character at the end of the first line (after the `,`). Most automated translation services interpret this as "the end of the sentence". This means that the translator tries to translate the first line separately from the second line, which usually doesn't end well.

It gets even worse in subtitles #14 & #15. The sentence runs not only over multiple lines, but is also split up over multiple subtitles.

Finally, subtitle #16 shows another tricky case: it contains multiple sentences spoken by different people, all packed into a single subtitle—and even onto the same line.

## The solution
PleasantTranslate tries to solve these problems by importing an SRT or MKV file, parsing its contents (to split the language from the time codes and other metadata), joining the sentences before translation and splitting the translated sentences back up after. Finally, it adds the time codes and metadata back in before writing the completed translation back into an SRT file.

## What's New in v2.0

PleasantTranslate v2.0 is a major release that expands language coverage, adds modern AI and on-device translation backends, improves subtitle formatting fidelity, and fixes key pipeline bugs:

- **17 Target Languages**: Expanded from 3 to 17 target languages (`Chinese`, `Czech`, `Danish`, `Dutch`, `English`, `Finnish`, `French`, `German`, `Hungarian`, `Italian`, `Japanese`, `Norwegian`, `Polish`, `Portuguese`, `Slovak`, `Spanish`, `Swedish`).
- **Generic / Fallback Source Languages**: In addition to the 5 dedicated source languages (`English`, `German`, `French`, `Swedish`, `Dutch`), you can now pick any language supported by Apple's `NaturalLanguage` framework (labeled `(Generic)`), with live backend support verification and cached `✓` / `✕` support badges.
- **New & Upgraded Translation Services**:
  - **OpenAI** (reworked): Structured JSON outputs, selectable model picker with live refresh, streaming progress updates, and token/cost estimation & tracking.
  - **Gemini** *(New)*: Google Gemini API support with live model discovery, configurable thinking mode and batch size, and token/cost estimation & tracking.
  - **Apple (on Device)** *(New, macOS 26.0+)*: Offline, privacy-friendly translation using Apple's on-device `Translation` framework — no API key required.
  - **DeepL** *(Upgraded)*: Automatic Free/Pro endpoint detection, configurable **Model Type**, **Formality**, and optional **Style ID**.
- **Translation Context**: Provide genre presets, custom instructions, or automatic context detection (`Auto (Detect)` on OpenAI and Gemini) to improve tone, register, and consistency (`DeepL`, `OpenAI`, `Gemini`).
- **Inline HTML Formatting Preservation**: New **HTML Tags** menu in `Import` (`Purge`, `Keep <i>, <b>, <u> (Experimental)`, `Don't Purge`) with tag-aware sentence parsing, translation, and line splitting.
- **Glossary Management**: Added a **Clear** button (with confirmation) in `Translate` settings, and automatic glossary reset when switching languages or translation services.
- **Important Bugfixes**:
  - Properly split inline dialogue dashes in `Parse Sentences`.
  - Remove multi-line closed captions in `Purge CC` and persist PurgeCC patterns across saved `.srtproj` files.
  - Rebalance split translation lines and preserve per-subtitle line offsets in `Split Translations`.
  - Fixed pipeline concurrency races, progress double-counting, request timeouts for large LLM batches, memory leaks, and removed API key logging.
## What's New in v2.1

- **Direct MKV Subtitle Import**: Import `.mkv` (Matroska) video files directly without extracting subtitles beforehand. An inline **Track** menu lets you choose from embedded text subtitle tracks (`SRT`, `ASS`, `SSA`, `WebVTT`, including `zlib`-compressed tracks), automatically detects the source language from track metadata, and shows an extraction progress bar. (Image-based tracks like `PGS` and `VobSub` are listed as unsupported.)
- **Dual-Language / Multi-Language Subtitles**: Click the **`+`** button next to the target language in Project Settings to add a secondary language—either the **Source Language** (translated + original) or **a second Target Language** (translating into two languages in a single run, with per-target glossaries). `Merge` enables automatically and `Export` proposes dual-language filenames (e.g., `movie.ja+en.srt`).
- **Window-Wide Drag & Drop & Import Improvements**: Drop `.srt` or `.mkv` files anywhere onto the document window, fall back automatically to ISO-8859-1 encoding for legacy `.srt` files, reset auto-detected translation context when importing a new source file, and re-process directly when import settings change.
- **Security & Reliability Improvements**: Migrated API key storage to the macOS Data Protection keychain, improved `Apple (on Device)` translation batching, and added native selection checkmarks to language menus.

## Step by step
After launching PleasantTranslate (and/or creating a new document), you'll see a window:
![PleasantTranslate document window](readmeAssets/p1.png)

In the sidebar on the left, you'll find the list of processing steps. These are executed from top to bottom to process the subtitles. Not every step has to be processed manually. If processing is started on a later step, the previous steps are processed automatically as needed.

### Source & Target language and Translation service
The basic settings for the project can be made above the `Import` step in the sidebar. Click on the line `English -> DeepL -> Japanese` to open the settings.

![Settings](readmeAssets/p2.png)

**Source Languages:**
PleasantTranslate provides dedicated `Source Language` handlers with language-specific prewash rules for `English`, `German`, `French`, `Swedish`, and `Dutch`.

For translators that support fallback source languages (`DeepL`, `Google Translate`, `OpenAI`, `Gemini`, and `Apple (on Device)`), the menu also lists all additional languages supported by Apple's `NaturalLanguage` framework, labeled **`(Generic)`**. Choosing a `(Generic)` fallback language uses default prewash rules (such as `…`/`...` continuation ellipses and `♪` removal) instead of language-specific rules. Because not every translation backend supports every language pair, PleasantTranslate verifies backend support before translating and displays cached **`✓`** (supported) or **`✕`** (unsupported) badges in the menu, along with a **Re-check Language Support** button in the sidebar.

**Translation Services:**
Currently supported translation services are:
- **`DeepL`** (API key required; automatic Free/Pro endpoint detection)
- **`Google Translate`** (API key required)
- **`OpenAI`** (API key required)
- **`Gemini`** (API key required)
- **`Apple (on Device)`** (macOS 26.0+, no API key required)

**Target Languages:**
You can choose between 17 target languages: `Chinese`, `Czech`, `Danish`, `Dutch`, `English`, `Finnish`, `French`, `German`, `Hungarian`, `Italian`, `Japanese`, `Norwegian`, `Polish`, `Portuguese`, `Slovak`, `Spanish`, and `Swedish`. (If you are a developer, it's straightforward to add more target languages as long as the translation service and Apple's NaturalLanguage SDK support them.)

You can also click the **`+`** button next to the target language menu to add a **Secondary Language**—either the `Source Language` or a second `Target Language`—to produce dual-language subtitles in the `Merge` step.

### Import
Click on the `Import` step to open its details:

![Import step](readmeAssets/p3.png)

You can either click on the `Import` button or drag and drop an SRT or MKV file onto the `Import` step (or anywhere onto the document window).

After importing a file, its subtitle contents are shown on the right side of the window.

![SRT file imported](readmeAssets/p4.png)

When importing an `.mkv` file, PleasantTranslate scans the container for embedded subtitle tracks and displays a **Track** chooser in the `Import` settings. Text-based tracks (`SRT`, `ASS`, `SSA`, `WebVTT`, including `zlib`-compressed tracks) can be selected and extracted with a live progress bar, while image-based tracks (`PGS`, `VobSub`) are disabled. The document's `Source Language` is automatically detected from the selected MKV track's metadata when available.

For `.srt` files, most follow the convention of including a 2-letter language code in their file names, e.g., `test.en.srt` (`en` for `English`). If PleasantTranslate recognizes a supported source language in the file name, it automatically adjusts the `Source Language` setting of the document (see above). Non-UTF-8 `.srt` files automatically fall back to ISO-8859-1 encoding.

When reading the SRT file, PleasantTranslate can automatically normalize `cr` `nl` line breaks and handle HTML tags in the subtitles using the **HTML Tags** menu:
- **Purge** *(default)*: Strips all HTML tags so they don't interfere with translation.
- **Keep `<i>`, `<b>`, `<u>` (Experimental)**: Preserves basic inline formatting tags (`<i>`, `<b>`, `<u>`) through sentence parsing, supported translators (`DeepL`, `Google Translate`, `OpenAI`, `Gemini`), and tag-aware line splitting.
- **Don't Purge**: Leaves HTML tags untouched.

### Parse SRT
Click on the `Parse SRT` step to open its settings. Click on `Process` to parse the imported SRT file:

![SRT file parsed](readmeAssets/p5.png)

The parsed subtitles are displayed on the right side of the window (be sure to select `Result` in the segmented control in the window's title bar).

In case something goes wrong during parsing, the found issues can be inspected by switching the segmented control in the window's title bar from `Result` to `Issues`. For example, if the SRT file contains an incomplete subtitle, PleasantTranslate will automatically skip the defective subtitle and generate an issue like this:

![SRT file parsed with issues](readmeAssets/p6.png)

You might try to edit the original SRT file in such a case and then re-import the file.

Some SRT files include subtitles with advertisements at the beginning or end. You can purge these from the parsed subtitles by adjusting the `Drop X Subtitles from Beginning/Ending` options in the settings.

### Purge CC
This step can remove any CC additions from the subtitles. This might be hints for "who is speaking", like `[FRANK]` or `FRANK:` in front of a sentence, additional text to describe sounds, like `(Door opening)` or song lyrics like `♪ La la la ♪`. 

![Purge CC](readmeAssets/p7.png)

These CC additions might mess up the translation. So if you do not need CC additions, it's recommended to purge them.

When you switch from `Result` to `Changes`, you can inspect every single change made by this process:

![Purge CC changes](readmeAssets/p8.png)

You are even able to suppress selected changes by switching the respective checkbox off.

In case you want to keep all CC additions, disable this step with the checkbox.

### Prewash
To improve the quality of the later joined sentences, it might be necessary to adjust subtitles, especially when a sentence spans multiple subtitles. Often an ellipsis (`…` or `...`) is used at the end (and/or the beginning) of subtitles. 

![Prewash](readmeAssets/p9.png)

As with `Purge CC` above, you can switch to `Changes` to inspect every single change made by this process and also suppress selected changes:

![Prewash changes](readmeAssets/p10.png)

It is possible (but not recommended) to skip the whole step by switching off the checkmark.

### Parse Sentences
This step uses Apple's NaturalLanguage SDK and some additional logic to join the split text from the subtitles back together into whole sentences. This step supports sentences split across multiple lines and multiple subtitle entries, as well as splitting multiple sentences within one line or subtitle entry.

![Parse Sentences](readmeAssets/p11.png)

### Translate
This step translates the sentences extracted from the subtitle file using the selected translation service.

You can choose from `DeepL`, `Google Translate`, `OpenAI`, `Gemini`, and `Apple (on Device)` (on macOS 26.0+).

**API Keys:** Cloud services (`DeepL`, `Google Translate`, `OpenAI`, `Gemini`) require a valid API key. Click on `API Key` to enter one (or more) API keys for the selected translation service (the `name` field helps you keep track of multiple keys). API keys are stored securely in the system keychain and shared across all PleasantTranslate documents on your Mac. `Apple (on Device)` runs locally using Apple's `Translation` framework and does not require an API key.

![Translate](readmeAssets/p12.png)

Depending on the selected service, additional options appear in the `Translate` settings:
- **DeepL**: Choose the **Model Type**, **Formality**, and an optional **Style ID**. Pro vs. Free API endpoints are detected automatically from your key.
- **OpenAI**: Select a model (with live model list refresh), stream live progress during translation, and view estimated/actual token usage and cost.
- **Gemini**: Select a model (with live model list refresh), configure **Thinking** mode and **Batch Size**, and view estimated/actual token usage and cost.

**Translation Context (`DeepL`, `OpenAI`, `Gemini`):**
To help the translator match the tone, register, and terminology of your video, you can set a **Context** mode:
- **Off**: No extra context is sent.
- **Auto (Detect)** *(OpenAI & Gemini only)*: Analyzes the filename and opening subtitle lines (automatically on translate, or manually via **Detect**) to generate an editable summary of the title, genre, setting, and speaker tone.
- **Genre Presets**: Choose from `Drama`, `Comedy`, `Sitcom`, `Action`, `Romance`, `Thriller`, `Sci-Fi / Fantasy`, `Horror`, `Documentary`, or `Animation`.
- **Custom**: Enter your own free-form context instructions (e.g., `"1970s British sitcom, informal..."`).

**Glossary:**
PleasantTranslate automatically builds a per-document glossary during translation and reuses it on subsequent runs—even if a modified SRT file is imported or an earlier step changes—so identical sentences are not translated twice. You can clear the cached glossary at any time using the **Clear** button, and it resets automatically if you change the source/target language or translation service.

### Split Translations
After translation, the translated sentences need to be split again in order to be rejoined with the respective subtitle time codes.

![Split Translations](readmeAssets/p13.png)

If a sentence was spread over multiple lines and/or subtitles, PleasantTranslate now tries to cut the translated text back into lines. It tries to cut the length of each line in the same (length) ratio as the original text, using Apple's NaturalLanguage SDK to ensure that cuts are only made at word boundaries. Additional logic tries to prefer special words or punctuation for split positions, if possible.

### Merge
In some cases, you might want to keep the original subtitles around *together* with the translation, or combine two different target languages in a single subtitle file. Select a secondary language using the **`+`** button in Project Settings (`Source Language` or a second `Target Language`) to automatically enable the `Merge` step and create multilingual subtitles.

### Timeshift
This is another optional step that allows you to do some basic time shifting of the subtitles. Just enter the amount (in seconds) and enable this step. For more sophisticated re-timing of subtitles, please use other dedicated tools before translating the SRT. There are many great free tools available; I personally like to use [https://github.com/denizsafak/AutoSubSync](https://github.com/denizsafak/AutoSubSync) for this.

![Timeshift](readmeAssets/p16.png)

### Export
Finally, use the `Export` step to write the translated subtitles back to disk. Click `Process` to transform the subtitles back to their text representation, then click `Export` to choose a destination for the new SRT file (even when the input was an `.mkv` file, `Export` automatically proposes an `.srt` filename, and includes both language codes such as `movie.ja+en.srt` for dual-language exports).

![Export](readmeAssets/p15.png)

## TL;DR
Choose a translation service and target language. Then import an SRT file and click `Process` on the last step (`Export`) to translate the SRT file. Then click `Export` to write the translated SRT file back to disk.

Have fun!
