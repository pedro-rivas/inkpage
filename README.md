# Inkpage

A rich-text document editor for iOS, written in Swift on a custom Core Text canvas. It does not use `UITextView` or a web view: the editor lays out and draws the document itself and talks to the keyboard through `UITextInput`.

It is an experiment in building a long-document editor (think chapters, not chat messages) that stays fast as the document grows.

<p>
  <img src="docs/screenshots/document.png" width="260" alt="A formatted document: title, heading, bold, italic, underline, strikethrough, colour, highlight, fonts, a link and tags">
  <img src="docs/screenshots/lists.png" width="260" alt="Centred and right-aligned paragraphs, a nested numbered list and a block quote">
  <img src="docs/screenshots/selection.png" width="260" alt="A selected word with handles, the edit menu and the format bar above the keyboard">
</p>

## Features

- **Character styles:** bold, italic, underline, strikethrough, text colour, highlight, font family, font size.
- **Paragraph styles:** Title, Heading 1 to 3, left / centre / right alignment, block quote.
- **Lists:** bulleted and numbered, nested up to eight levels. Numbers run 1. / a. / i.; bullets run disc / ring / square.
- **Links:** insert, edit and remove through a full-screen form or the edit menu; tap a link to open it.
- **Images:** inline pictures from the photo library, stored with the document.
- **Tags:** `@word` is recognised in the text and shown as a pill; the document list can be filtered by tag.
- **Selection:** tap places the caret on the tapped character, double tap selects a word, triple tap a paragraph; system handles, loupe and edit menu.
- **Undo and redo** with typing grouped by time (see [UNDO_RULES.md](UNDO_RULES.md)).
- **Documents:** a document list with create, delete and automatic saving.

## How it works

| File | Role |
|---|---|
| `DocumentStore.swift` | The model: one attributed string. Every change is a transaction that records the paragraphs it touched, which is also the undo step. |
| `Styles.swift` | Style keys, named paragraph styles, the palette and tag scanning. |
| `TextLayout.swift` | Core Text layout and drawing. Each paragraph is typeset once and cached; an edit re-typesets only the paragraphs it touched. |
| `EditorCanvasView.swift` | The editing view: `UITextInput`, taps, caret, selection, edit menu, formatting commands. |
| `EditorViewController.swift` | Scroll view, format bar wiring, saving. |
| `FormatBar.swift` | The toolbar above the keyboard. |
| `DocumentLibrary.swift` | Document list and files on disk. |
| `LinkEditorViewController.swift` | The link form. |

Three ideas carry most of the performance:

1. **Only the visible slice is drawn.** The canvas is as tall as the document but has no bitmap of its own; a small render view covers what is on screen.
2. **The keyboard sees a window of the text.** iOS re-reads the "document" on every selection change, so the editor presents about 3,000 characters around the caret and moves that window as the caret moves.
3. **Show first, tell the keyboard after.** Telling iOS that the selection or text changed makes the keyboard rebuild its suggestion bar, which blocks the app for tens of milliseconds. The editor draws the result at once, positions its own caret view, and notifies the keyboard once per burst of changes.

## Performance

Measured on an iPhone 11 Pro Max (60 Hz) with a 20,000-word, fully formatted chapter:

- Scrolling and typing hold 60 frames per second.
- A keystroke costs about 11 ms in a richly styled paragraph, whatever the document length.
- Opening the chapter takes about 80 ms of layout.
- Memory stays under 80 MB.

Method, full numbers and open issues are in [PERFORMANCE_REPORT.md](PERFORMANCE_REPORT.md).

## Build and run

Requirements: Xcode with the iOS 17 SDK or later; the app runs on iOS 17 and later.

1. Open `Inkpage.xcodeproj`.
2. Select the Inkpage scheme and a simulator or device. For a device, set your own team under Signing & Capabilities and change the bundle identifier (`com.example.inkpage`).
3. Run.

Debug builds accept two environment variables: `INKPAGE_GENERATE_SAMPLE=<words>` creates a long formatted sample chapter, and `INKPAGE_SELFTEST=1` runs the scripted performance test on a document named "Chapter sample".

## Known limitations

- **Right-to-left text is only partly handled.** Arabic and Hebrew display and type correctly, but paragraphs are not right-aligned, list markers stay on the left, and the selection highlight is wrong in RTL text.
- **Tables are switched off.** The model and layout support them, but the toolbar button is disabled (`FormatBar.tablesEnabled`).
- **Copy and paste are plain text.**
- **No import or export** (HTML, Markdown, Word). Documents are saved as a keyed archive of the attributed string.
- **Composed text** (Japanese, Chinese, Korean keyboards) works, but each composition update is its own undo step.
- **No accessibility support** beyond what `UITextInput` gives.
- **No automated tests.** Behaviour has been checked by hand and by scripted touches on one iPhone.
- iPhone layout only; not tried on iPad.

## Other documents

- [UNDO_RULES.md](UNDO_RULES.md): how undo and redo group changes.
- [GOOGLE_DOCS_UNDO_REPORT.md](GOOGLE_DOCS_UNDO_REPORT.md): the black-box test of Google Docs on iPhone that those rules are modelled on.
- [PERFORMANCE_REPORT.md](PERFORMANCE_REPORT.md): performance measurements.

## License

No license has been chosen yet, so all rights are reserved by the author.
