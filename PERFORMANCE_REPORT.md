# Inkpage performance report: 20,000-word chapter on iPhone

Measured 2026-12-10 on the connected iPhone (414×896 pt screen, 60 Hz).

## Verdict

- **Scrolling and typing hold 60 frames per second** on a 20,000-word, fully formatted chapter.
- **Moving the caret, undo, redo and paragraph formatting each block the app for about 60–110 ms.** That time is spent inside iOS's keyboard notification, not in the editor, and a stock `UITextView` holding the same text costs the same on this phone.
- Memory stays under 80 MB, and idle CPU is 1–2%.

## Update, same day: caret, undo and double-tap fixed

The numbers further down describe the editor before this fix. After it, on the same phone, document and self-test:

| Operation | Before | After (result on screen) | Keyboard catch-up afterwards |
|---|---|---|---|
| Caret jump to a distant place | 82 ms | 4.2 ms median (1.5–7.5) | 77 ms |
| Caret move within the same area | 110 ms | 2.8 ms median (1.8–4.2) | 88 ms |
| Undo | 88 ms | 14 ms | 88 ms |
| Redo | 91 ms | 13 ms | 87 ms |
| Heading / list / indent / quote | 62–113 ms | 12–17 ms | 57 ms |
| Finger lifts → tap handled | about 180 ms waiting in iOS gesture handling, then the above | under 1 ms | |

- **Cause of the stall (time profile with Instruments):** every selection or text notification makes the iOS keyboard rebuild its suggestion bar several times (`clearInputWithCandidatesCleared` → `updateAssistantView` → input-window constraint updates). The editor was also sending two notifications per move.
- **Fix:** the editor now draws the caret or the changed text first, and tells the keyboard once, 60 ms later, and never while a finger is scrolling or dragging a selection handle.
- **What remains:** the keyboard's own work still blocks the app for 55–90 ms, after the result is visible. Frames are still dropped in that moment (caret phase: 18 late frames in 7 s). A stock `UITextView` measured 88 ms for the same moves in this run. It cannot be removed through public API short of turning off the suggestion bar.
- **Taps:** iOS held each tap for about 180 ms and the second tap of a double tap never arrived, because a finished gesture recogniser gets no new touches until the system's text gestures time out. Taps are now read directly as the finger lifts: one tap places the caret, two select the word, three select the paragraph. Dragging a selection handle extends the selection.
- **Checked by touch on the phone:** single tap, double tap on a word (handles and menu appear), dragging the end handle across three more words, typing straight after a tap, and undo. Triple tap was not exercised by touch; the automation tool has no triple tap.

## The test document

A generated chapter ("Chapter sample" on the phone): 20,000 words, 117,000 characters, 653 paragraphs, about 38 repeating parts. The prose is generated filler; the structure is real. Each part contains:

- a title or heading (Title, Heading 1, 2 and 3)
- a paragraph using every character style: bold, italic, underline, strikethrough, text colour, highlight, two font sizes, Georgia, Courier New, combined styles
- a link and `#tags`
- a bulleted list and a numbered list, each nested three levels
- centred and right-aligned paragraphs
- a two-paragraph block quote
- a picture in every fourth part (10 pictures in total)

Tables are switched off and were not included.

## How it was measured

A debug-only monitor inside the app logs once a second: frames delivered, the worst gap between frames, late frames (more than half a refresh late), process CPU across all threads, memory footprint, and the time spent in each draw and each edit.

Two runs:

1. **Touch-driven run.** Real touches injected by the automation tool: 26 swipes, 5 taps in different areas each followed by typing, real backspace key presses, 6 undos, 6 redos, bold typing, and 16 swipes with the keyboard open. Unoptimised debug build.
2. **Self-test run (the numbers below unless stated).** The app drives itself with the automation tool disconnected: 14 caret jumps spread across the whole chapter, 8 short caret moves, 57 typed characters, 18 deletes, 5 undos, 5 redos, four paragraph-format changes, then a scripted scroll down and back up at 3,000 points per second. Optimised build with the instrumentation kept in.

## Results (self-test, optimised build)

| Activity | Frames/s | Late frames | Worst frame gap | CPU avg / peak | Memory peak |
|---|---|---|---|---|---|
| Idle, editor open | 60 | 1 in 36 s | 27 ms | 1% / 4% | 46 MB |
| Scroll down, 3,000 pt/s for 6 s | 59.9 | 1 | 36 ms | 35% / 40% | 79 MB |
| Scroll up, same | 60.0 | 0 | 17 ms | 37% / 42% | 79 MB |
| Typing, 57 characters | 60.0 | 0 | 17 ms | 26% / 35% | 39 MB |
| Deleting, 18 characters | 60.0 | 0 | 17 ms | 34% | 39 MB |
| Caret jumps across the chapter | 52 | 19 in 8 s | 139 ms | 17% / 30% | 50 MB |
| Undo / redo | 50–52 | 10 in 5 s | 103 ms | 19–22% | 39 MB |
| Paragraph formatting | 53 | 7 in 4 s | 197 ms | 15% / 22% | 53 MB |

CPU is a percentage of one core.

### Time per operation

| Operation | Time |
|---|---|
| Open: read the file | 1.5 ms |
| Open: lay out all 653 paragraphs | 80 ms |
| Draw one screen while scrolling | 2.1 ms average, 10.8 ms worst |
| One keystroke (model, layout, toolbar update) | 11.4 ms average, 13.9 ms worst |
| Save (background thread) | 9 ms |
| Caret jump to a distant place | 82 ms median (47–87) |
| Caret move within the same area | 110 ms median (71–120) |
| Undo | 88 ms median |
| Redo | 91 ms median |
| Apply Heading 2 | 113 ms |
| Toggle list / indent / quote | 62–64 ms each |

### Where the time goes

- **Keystroke (11.4 ms):** Core Text typesetting of the edited paragraph 4.9 ms, building its styled string 1.8 ms, model bookkeeping 0.9 ms, repositioning the other 652 paragraphs 0.2 ms, the rest is toolbar refresh and keeping the caret in view. A keystroke re-typesets one paragraph regardless of document length.
- **Caret move, undo, redo, formatting (60–110 ms):** the editor's own callbacks total about 0.3 ms per caret move. The rest is inside iOS, in the calls that tell the keyboard the selection or text changed (`selectionWillChange` about 35 ms, `selectionDidChange` 60–75 ms; or `textDidChange` 70–85 ms when both are sent). For undo, the model and layout work is about 13 ms and the notification about 70 ms.
- **Baseline:** the same caret moves in a stock `UITextView` holding the same 117,000 characters took 94 ms median (63–111) for distant jumps and 88 ms (64–92) for nearby ones. Inkpage is level with it.

## Touch-driven run (debug build), for comparison

| Activity | Frames/s | Late frames | Worst frame gap | CPU avg |
|---|---|---|---|---|
| 20 fast flings | 59.0 | 20 in 25 s | 50 ms | 39% |
| 6 slow drags | 59.4 | 7 in 12 s | 40 ms | 39% |
| 5 taps + typing | 51.5 | 35 in 16 s | 541 ms | 21% |
| 16 flings with keyboard open | 55.4 | 62 in 22 s | 183 ms | 37% |

This run is noisier: the automation tool adds its own load, the build was unoptimised, and the 541 ms gap coincides with the keyboard appearing for the first time. Across the whole run 265 of 7,830 frames were late (3.4%). Drawing averaged 1.5 ms per frame, with one 19 ms draw the first time a picture was decoded.

## Fixed during this test

- **Fonts are now cached.** Building a font from a family name was repeated for every styled run on every keystroke.
- **The keyboard is shown a window of text around the caret** instead of the whole document. Before this, iOS asked for all 117,000 characters on selection changes. It removed those requests but did not shorten the notification time, so it is a robustness change rather than a speed-up.
- **Caret taps and keyboard scrolling** (the two bugs from earlier) were verified again on this document: taps landed within 2–4 points of the finger.

## Open issues, in order of impact

1. **Caret move / undo / formatting cost 60–110 ms.** A tap therefore shows the caret 4–7 frames late. It matches stock iOS behaviour on this phone, so it may be the device or iOS version rather than the editor. Finding the exact cause needs an Instruments time profile of the keyboard notification; I did not run one.
2. **Keystroke cost is 11–14 ms in a richly styled paragraph**, inside the 16.7 ms frame budget but with little headroom. The first, touch-driven run measured 1.3 ms per keystroke in a plain paragraph (debug build). Long paragraphs with many fonts are the worst case; re-typesetting only the changed line would cut it.
3. **Opening cost grows with length:** 80 ms of layout for 20,000 words, so roughly 0.4 s for 100,000. It is paid again on rotation.
4. **First display of a picture** decodes it on the main thread (the 10–19 ms draw spikes).

## Limits of this test

- One device, one run of each scenario; no averaging across runs.
- The self-test calls the editor directly, so it does not include the keyboard's own per-key processing. The touch-driven run does, but under automation load.
- The optimised build still contains the measuring code; a release build would be slightly faster.
- Not measured: battery, a 120 Hz display, selection handles being dragged, paste of large text, or a document with tables.
- The automation tool was stopped for the self-test, but I could not confirm that iOS accessibility services it had switched on were fully off, which could inflate the selection-change numbers for both Inkpage and the `UITextView` baseline equally.
