# The annotation UI

`macos/Sources/Folio/Annotations/`: the cards, the comments pane, the card that opens next to the text, the Comment button, the new-comment form, the toast and the shortcuts. All native, the same in both modes.

## Pieces

- `AnnotationStore` is one file's annotations and every action on them, through libfolio, with undo.
- `AnnotationController` is a window's glue: the surface reports in, cards and overlays go out, and it handles the keyboard.
- `AnnotationCardView` and friends are the views, laid out by hand (heights are measured, not Auto Layout).
- The cards live in `EditorScrollView`'s canvas beside the text, so an anchor's `top` is the card's `y`.
- Both modes use it through the `AnnotationSurface` protocol: `PreviewView` for the preview, `SourceEditorView` for the source.
- **An action** goes through libfolio against the sidecar on disk, never through a copy in memory. The cards are drawn again from what was written:

  ```mermaid
  sequenceDiagram
      actor Reader
      participant Card as AnnotationCardView
      participant Store as AnnotationStore
      participant Lib as libfolio
      participant Disk
      participant Ctl as AnnotationController
      participant Surface as Preview or source

      Reader->>Card: Resolve, reply, edit…
      Card->>Store: the action
      Store->>Disk: read the sidecar
      Store->>Lib: Rust.edit(sidecar, edit)
      Lib-->>Store: the new sidecar
      Store->>Disk: write it
      Store->>Ctl: onChange
      Ctl->>Surface: annotationsChanged(pending)
      Surface->>Lib: Rust.anchor(raw: true)
      Surface-->>Ctl: onAnchors: an AnchorRect each
      Ctl->>Card: frames from CardLayout
  ```

  Accept is the same, through `Document.accept` (`Rust.accept`), which also writes the patched markdown. The toast says "Accepted" only once that has succeeded; a refusal is shown as an alert instead.
- **An agent's write** comes in through the poller. It drops the undo history, which no longer matches:

  ```mermaid
  sequenceDiagram
      participant Agent
      participant Disk
      participant Doc as Document
      participant Win as EditorWindowController
      participant Store as AnnotationStore
      participant Ctl as AnnotationController

      Agent->>Disk: writes the sidecar
      Doc->>Disk: poll, every 0.3 s
      Doc->>Win: sidecarChanged
      Win->>Store: reload()
      Store->>Store: forget the undo history
      Store->>Ctl: onChange
      Note over Ctl: then as above: anchors, then cards
  ```
- **Undo.** The document has no undo manager on purpose ([decisions](../decisions.md#the-document-has-no-undo-manager)).
  - In the preview, ⌘Z and Edit ▸ Undo go to the annotation actions (`AppDelegate.undoEdit`).
  - In the source, typing and annotation actions share the text view's one history.

## What each kind looks like

| Kind | Inline decoration | Card actions |
|---|---|---|
| `replace` | A 2 px strike in red, and the replacement previewed in green, slightly heavier | Accept / Reject |
| `delete` | A 2 px strike and an underline in red | Accept / Reject |
| `insert` | The inserted words previewed in green, slightly heavier, underlined | Accept / Reject |
| `highlight` | A tint in the comment colour | Accept / Reject |
| `comment` | A tint in the comment colour (same as highlight) | Dismiss |

A suggestion is lines, not blocks: only the one in focus (or under the mouse) gets a faint tint, red behind the struck words and green behind the new ones. The red and green are the diff's, the same as what changed in the file since the last commit, and the comment colour is its own; all are theme tokens ([design tokens](overview.md#design-tokens-designtokensjson)).

Each annotation can carry a `replies` array. The local user posts replies with `source: local`, `author: me`. The fields are in the [sidecar format](../reference/sidecar-format.md).

## Anchoring

The preview and the source anchor with `Rust.anchor(raw: true)` against the markdown.

- The anchoring text is flat: block boundaries are invisible, with **no separator** between blocks.
- So `context_before` is plain rendered text (not markdown syntax), and it never has a newline for a block break.
- Annotations written by agents must use rendered text too.
- An annotation that fits [more than one place](../reference/sidecar-format.md#more-than-one-place) is given at the first, marked `isAmbiguous` (`Rust.Place`, `AnchorRect`). `AnnotationPlacement` in FolioKit says what its card shows and whether it can be accepted.

## How the cards behave

- **Pane layout.** The cards sit beside the text and scroll with it: the window's scroll view scrolls the text and the pane together ([scrolling](macos-app.md#scrolling)). When open, the pane takes 304 points of the width (280 plus a 24 margin), and the text reflows.
- **Card positioning.** A card sits at its anchor's top minus 4, in document order. It is pushed down 6 points when it would overlap the one above (real heights, measured). An annotation not found in the document is parked after the text, dimmed, with "Not found in document". One that fits several places stays at the first, with "Fits several places".
- **Focus.** Clicking annotated text (or ⌃J/⌃K) focuses an annotation: its card gets the accent border and its reply field. Clicking plain text clears it.
- **Open card.** When the comments pane is closed, the focused annotation's full card is shown next to the text.
  - It flips above the anchor near the bottom of the visible area.
  - Only the focused annotation is shown. Esc or clicking elsewhere dismisses it, and opening the pane puts it back in the pane.
  - It is the same card view as in the pane, so a half-typed reply survives.
- **Inline cards.** With the pane closed, View ▸ Comments Inline puts every card in the text, under the row its annotation ends on. See [inline comments](../features/inline-comments.md).
- **The Comment button** does not take the keyboard, so the selection in the text view stays selected.

## Coming and going

What changed is worked out each time the store changes (an action here, an undo, an agent's write), from the annotations as they were last seen (`CardMotion.changes` in FolioKit: added, removed with how they left, replied). A new file or a mode switch is not a change: nothing moves on load.

Each change is told in beats rather than all at once: a new card's room opens before the card fades into it, and a card that goes fades before its room closes. What moves settles like a spring (fast, then slowing, no overshoot); what appears eases out; what leaves fades steadily. The timings and curves are `CardMotion`'s, as functions of the time since the change started, with unit tests.

- **A new annotation** (a comment of yours, an agent's, one brought back by Undo): its room opens (0.34 s), in the pane and inline, and the cards below, or the text below its row, move down with it; the card fades in a moment after and settles 6 points down into place. Its mark in the text paints across its words, left to right, then glows and settles (`CardMotion.inked`). A comment posted from the form takes the form's place instead: it starts at the form's height, so nothing jumps.
- **Something new from an agent** (an annotation, or a reply): its card gets a dot beside the time, in the accent colour, until the reader points at the card or its text, or focuses it; then it fades (`CardMotion.unseen`). Not on load: only what came while the file was open.
- **A reply** (yours or an agent's): the card grows to its new height, then the new reply rises a few points into place and fades in.
- **The focus moving**: the card that gets it and the one that loses it change height smoothly as the reply field comes and goes.
- **A rejected suggestion or dismissed comment**: the card fades and drifts a few points aside, then its room closes and the cards or text below close the gap. Its mark fades out over the same words.
- **An accepted suggestion**: a green check draws itself where the card's buttons were and its edge turns green; it holds for half a second, then goes as a rejected one does. Its mark does not fade (the words change). In the pane, the cards that the changed text moves glide to their new places.
- **An annotation that lost its place** (its words edited or accepted away, by you or an agent): in the pane its card glides to where it is parked, after the text; inline, a copy of it fades where it was while its row closes, and the card comes in where it is parked. It dims and "Not found in document" fades in. The toast says "An annotation is no longer found in the document", as the parked card may be out of sight. Only an annotation that was placed before counts: one that is not found from the start is only parked.
- **The card that opens next to the text** (pane closed) fades in, settling a few points towards its place, and fades out when it closes.
- **A mark under the mouse or in focus** strengthens and weakens again over 0.12 s rather than at once.
- With Reduce Motion nothing moves: cards and marks fade, briefly (0.15 s); the toast still shows.

How it is built:

- **One clock per window** (`FrameClock`, owned by `AnnotationController`, which gives it to both surfaces). It ticks with the display (a `CADisplayLink`, at most 60 times a second even on a 120 Hz display; a timer before macOS 14) while anything moves, and stops when nothing does. Within a frame its time stands still, so everything drawn in a frame is drawn at the same moment, and the inline room, laid out again until the text stops moving, finds the same sizes and settles. In the first frame after a motion starts it moves on at most 1/30 s (`CardMotion.clockStep`): what starts a motion is often followed by work that keeps the window from drawing (the preview read and anchored again), and the motion waits for it rather than being a third done before its first frame. After that it keeps real time: a clock that never moved on more than 1/30 s drew every motion out in slow motion whenever frames took longer than that.
- `AnnotationController.begin` runs before the surface hears of the change, while the cards that went still have their anchors: it takes them out of `cards` into `leaving`, where they get no handlers and no accessibility, and keeps them until they have gone. New cards go into `arrivals`, cards changing height into `grows`, new replies into `newReplies`, agents' news into `unseen`. `motionStep` lets go of what has finished and lays out again each frame; `applyMotion` sets what each card looks like (its fade, its check, its new replies, its dot). `drawnHeight` cuts a card off as it does while folding.
- A card keeps its last layout (`CardLayout.Measured`) until what it shows changes (`rebuild`, its reply or edit field changing height) or it is laid out at another width; until then `layoutContent` only gives it its size again and does not redraw it, so a frame measures and draws the cards that move and not all of them. `moveEntries` takes back the rise it gave the new replies last frame before it gives the next, as a kept layout leaves them where they were drawn.
- Inline, `CardLayout.InlineCard.presence` scales the room around a card coming or going, so the text opens and closes without a jump at either end. A card that went is put under its row looked up again (`AnnotationSurface.row(again:)`), as the text may have moved.
- `InlineRoom.set` takes a room that moved by less than a hundredth of a point as unchanged. While a card opens or folds the rooms are fractional, and the room under a row below one, worked out again from where the text went, can differ in its last digits each time: with an exact comparison the text was laid out again until the stack ran out.
- In the pane, cards that move glide from where they were drawn (`glideFrom`, which keeps the distance and lets it run down).
- In the text, `MarkMotion` (`TextSurface.swift`, one per surface, on the window's clock) cuts a new mark's range to as far as it has painted, gives each mark a strength and an emphasis (`TextSurface.applyMarks(emphasis:strength:)`), and keeps drawing a mark that went over the range it had until it has faded (`AnnotationSurface.animateMarks`). A frame of that motion (and a change of emphasis) draws again only the characters whose marks changed: `MarkPainter` keeps the runs last drawn in each text view and `MarkRuns.changed` (FolioKit) says where the new ones differ; removing the marks over the whole text would have the whole document drawn again every frame. Anything else (a new or rebuilt text, an edit, the end of a flash) clears and draws every mark, as does a frame on a text that is not the one last drawn on.
- **A lost anchor** is not trusted at once. An agent's `folio accept` writes the text before the sidecar, and the document polls each, so for a moment an accepted annotation is still pending with its words gone. An annotation whose words went keeps its last place for `CardMotion.lostGrace` (0.7 s, `suspects`); it is lost only if it is still pending and still not in the text after that. The rule is `CardMotion.confirmedLost` in FolioKit; the controller keeps the timer and applies the result (`confirmLost`). One being accepted here is left out from the start (`accepting`), and keeps its place too (`CardMotion.keepingPlace`): its card shows its check and closes up where it was. Inline, that is under the row the new words end in, or the words taken out were in (`CardMotion.acceptedPlace`), as the row's old end is a position in the text before the accept. An accepted highlight changes no text and keeps its row. When the accept fails, the annotation is no longer left out, so if its words did go, it is lost as any other.
