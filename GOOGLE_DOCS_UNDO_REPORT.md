# Google Docs on iPhone: how undo and redo work

Tested 2026-12-10 on the connected iPhone, in a new document called "Undo redo test" (it is still in your Drive). Black-box test: I typed and formatted through the app, pressed Undo or Redo, and read the document text and toolbar state back after every press.

## Short answer

- **Typing is undone by time, not by letter or by word.** Everything typed within about 2 to 2.5 seconds of the first keystroke is one undo step.
- **Deleting is undone by letter.** Every backspace is its own step, however fast.
- **Everything else is undone by action.** Each Return, each formatting tap, each colour tap and each list action is one step.

## Typing

| What I typed | How | Undo steps (what each press removed) |
|---|---|---|
| `one two three` | real keys, about 0.65 s apart | `hree` · `wo t` · `ne t` · `o` |
| `alphabet is a fun thing` | real keys, about 0.65 s apart | `hing` · `un t` · ` a f` · `t is` · `habe` · `alp` |
| 40 characters, a whole sentence | injected in about 1 s | all 40 in one step |
| `AAAA`, `BBBB`, `CCCC` | three bursts inside 2.2 s | one step |
| `DDDD`, `EEEE` then `FFFF`, `GGGG` | bursts starting 0, 1.7, 3.5 and 5.2 s after the first | `DDDD EEEE` together, `FFFF GGGG` together |

What this shows:

- Steps cut through the middle of words (`alp` · `habe` · `t is`), so word boundaries play no part.
- The step size follows the clock. Slow typing gives about four letters per step; fast typing gives 40.
- A pause is not what ends a step. A 1.2 s gap stayed in the same step and a 1.3 s gap started a new one; what differed was the time since the step began (1.7 s against 3.5 s).
- The window is somewhere between 2.2 s (still joined) and 2.6 s (split). The 2.6 s figure relies on the typing tool's nominal key spacing, which I did not measure, so treat the window as "about 2 to 2.5 s".
- I could not tell whether the window starts at the first keystroke of each step or runs on a fixed clock. Both fit the data.

## Return and delete

| Action | Result |
|---|---|
| `⏎foo⏎bar baz` injected as one burst | four steps: `bar baz` · `⏎` · `foo` · `⏎` |
| Six backspaces, 0.65 s apart | one step per backspace |
| Five backspaces injected at once | still one step per backspace |
| `xyz`, two backspaces, `q` in one burst | four steps: `q` · backspace · backspace · `xyz` |

- Return always ends the current typing step and is a step by itself, even inside a fast burst.
- A delete also ends the typing step before it, and typing after a delete starts a new one.

## Formatting, colour and lists

With a word selected:

| Action | Undo steps |
|---|---|
| Bold, then underline | two, one each |
| Colour picker: tapped Black (no change), the red family, then a dark red | three, one per tap, including the tap that changed nothing |
| Bullets on, indent, switch to numbered, centre | four, one each |
| Typed `item two` in the list | one |
| Return on a list item, Return on the empty item (which outdents it) | one each |

With only a caret (no selection), turning on bold, italic, underline and a colour changed how the next word was typed. The styled word came back as a single step. Around it, several Undo presses changed nothing I could see; the likeliest reading is that each style toggle at the caret was recorded as a step, but the count did not match exactly on redo, so I am not certain.

Undo also puts the selection back: after undoing a delete, the restored letter was selected.

## Redo

- Redo replays the undone steps in order, one press per step.
- **Moving the caret does not lose redo.** I undid two steps, tapped elsewhere in the document, and Redo still worked.
- **Any new edit discards redo.** After undoing two steps and typing `x`, the undone steps were gone.
- **With nothing to redo, the Redo button repeats the last action.** After typing `x`, each Redo press typed another `x`. After applying bold to a selection, each press toggled bold again. This is the "repeat" behaviour desktop Docs has on the same shortcut.

## How long the history lasts

| Situation | History kept? |
|---|---|
| Leaving edit mode (tick) and tapping the pencil again | Yes |
| Going to the home screen and returning | Yes |
| Closing the document and opening it again | No, Undo did nothing |

## Limits of this test

- One device, one document, mostly one run per case.
- "Fast" typing was injected by the automation tool, not typed on the keys, so it skips the keyboard's own handling. Slow typing used real key taps.
- Autocorrection was switched off for the test, so I did not see how an autocorrected word is undone.
- Not tested: paste, cut, tables, images, links, find and replace, a second person editing at the same time, or shake-to-undo.
- The interface was in Spanish; button names above are translated.

## What this means for Inkpage

Inkpage already records typing as merged steps and formatting as single steps. If you want it to feel like Docs, the rules to copy are:

1. Close a typing step about 2 seconds after it began, rather than on a pause or a word boundary.
2. Make every backspace and every Return its own step.
3. Keep redo when the caret moves; drop it on the next edit.
4. Restore the selection on undo.

The "Redo repeats the last action" behaviour is optional and easy to trigger by accident; I would leave it out.
