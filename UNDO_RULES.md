# Inkpage undo and redo rules

Inkpage follows the rules measured in Google Docs on iPhone (evidence in `GOOGLE_DOCS_UNDO_REPORT.md`). All of them live in `Inkpage/DocumentStore.swift`.

## The rules

1. **Typing is grouped by time.** Keystrokes join the current undo step until 2 seconds have passed since that step's first keystroke. The next keystroke then starts a new step.
   - A pause between keys does not end a step; only the step's age does.
   - Word boundaries play no part, so a step can cut through a word.
   - Keystrokes only join a step if they continue it: same paragraph, caret exactly where the last keystroke left it. Moving the caret and typing elsewhere starts a new step.
2. **Every delete is its own step**, however fast, and it ends the typing step before it.
3. **Every Return is its own step**, even inside a fast burst, and it ends the typing step before it.
4. **Every other action is one step:** each character format on a selection (bold, italic, underline, strikethrough, colour, highlight, font, size), each paragraph action (style, alignment, list on or off, indent, outdent, block quote), and each insert, edit or removal of a link, image or table.
5. **Typing over a selection is its own step.** Text typed after it starts a new typing step.
6. **Redo survives caret moves and is discarded by the next edit.**
7. **Undo and redo restore the selection** the step started from or ended with. Undoing a backspace leaves the restored character selected.
8. **History lasts while the document is open.** It is not saved; closing and reopening the document starts with an empty history.

## Where each rule is in the code

| Rule | Code |
|---|---|
| Length of the typing window | `DocumentStore.typingStepWindow` (2.0 s) |
| Clock used for the window | `DocumentStore.now` (replaceable, for checks) |
| What counts as typing | `replace(...)`: an insertion that removes nothing and contains no line break (`isTyping`) |
| Joining keystrokes into a step | `transact(...)`: the merge test, including `time - last.startedAt < typingStepWindow` |
| When a step began | `EditRecord.startedAt`, set once when the step is created |
| Redo discarded by an edit | `transact(...)`: `redoStack.removeAll()` |
| Selection restored | `undo()` returns `selectionBefore`, `redo()` returns `selectionAfter`; `EditorCanvasView.performUndo/performRedo` apply it |

To change how typing is grouped, change `typingStepWindow`. Setting it very large gives back the old behaviour (a whole run of typing in one paragraph is one step).

## Differences from Google Docs

- **Redo never repeats the last action.** In Docs, pressing Redo with nothing to redo repeats the last edit. Inkpage's Redo button is disabled instead.
- **Style toggles at a bare caret are not steps.** Turning bold on with no selection only affects the next typed text; it adds nothing to the history. Docs appeared to record them, but that test was inconclusive.
- **Composed text is not grouped.** With keyboards that compose text before committing it (Japanese, Chinese, Korean), each composition update is currently its own step.
- **A single-line paste or a new link at a bare caret counts as typing.** It can join a typing step that began less than 2 s earlier in the same place. Docs was not tested for this.
- **The window is 2.0 s.** Docs measured between 2.2 s and about 2.6 s; the exact figure could not be pinned down.

## Checked on the iPhone (2026-12-10)

In a new document, "Undo rules test", reading the text back after each Undo press:

| Case | Result |
|---|---|
| `alphabet is a fun thing` on the real keys, about 0.65 s apart | six steps: `ing` · `n th` · ` a fu` · ` is` · `abet` · `alph` |
| 40 characters injected in 1 s | one step |
| Bursts starting at 0, 1.05, 2.60 and 3.74 s | two steps: the first two bursts, then the last two |
| Five backspaces injected at once | five steps |
| `⏎foo⏎bar baz` injected as one burst | four steps |
| Bold, underline, bulleted list, indent on a selected word | four steps, one each |
| Undo, redo, move the caret, redo | second redo still worked |
| Undo twice, type `x`, redo | Redo disabled, nothing happened |

Not checked: undo after autocorrection, paste, and composed text.
