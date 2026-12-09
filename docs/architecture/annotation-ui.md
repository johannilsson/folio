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

  Accept is the same, through `Document.accept` (`Rust.accept`), which also writes the patched markdown.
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
      Doc->>Win: "folio:changed"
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
| `replace` | Red strikethrough and a green replacement preview | Accept / Reject |
| `delete` | Red strikethrough and a red bottom border | Accept / Reject |
| `insert` | Green inline preview and a green bottom border | Accept / Reject |
| `highlight` | Purple background | Accept / Reject |
| `comment` | Purple background (same as highlight) | Dismiss |

Each annotation can carry a `replies` array. The local user posts replies with `source: local`, `author: me`. The fields are in the [sidecar format](../reference/sidecar-format.md).

## Anchoring

The preview and the source anchor with `Rust.anchor(raw: true)` against the markdown.

- The anchoring text is flat: block boundaries are invisible, with **no separator** between blocks.
- So `context_before` is plain rendered text (not markdown syntax), and it never has a newline for a block break.
- Annotations written by agents must use rendered text too.

## How the cards behave

- **Pane layout.** The cards sit beside the text and scroll with it: the window's scroll view scrolls the text and the pane together ([scrolling](macos-app.md#scrolling)). When open, the pane takes 304 points of the width (280 plus a 24 margin), and the text reflows.
- **Card positioning.** A card sits at its anchor's top minus 4, in document order. It is pushed down 6 points when it would overlap the one above (real heights, measured). An annotation not found in the document is parked after the text, dimmed, with "Not found in document".
- **Focus.** Clicking annotated text (or ⌃J/⌃K) focuses an annotation: its card gets the accent border and its reply field. Clicking plain text clears it.
- **Open card.** When the comments pane is closed, the focused annotation's full card is shown next to the text.
  - It flips above the anchor near the bottom of the visible area.
  - Only the focused annotation is shown. Esc or clicking elsewhere dismisses it, and opening the pane puts it back in the pane.
  - It is the same card view as in the pane, so a half-typed reply survives.
- **Inline cards.** With the pane closed, View ▸ Comments Inline puts every card in the text, under the row its annotation ends on. See [inline comments](../features/inline-comments.md).
- **The Comment button** does not take the keyboard, so the selection in the text view stays selected.

## Coming and going

What changed is worked out each time the store changes (an action here, an undo, an agent's write), from the annotations as they were last seen (`CardMotion.changes` in FolioKit: added, removed with how they left, replied). A new file or a mode switch is not a change: nothing moves on load.

- **A new annotation** (a comment of yours, an agent's, one brought back by Undo): its card opens from nothing and fades in over 0.25 s, in the pane and inline; the cards below, or the text below its row, move down with it. Its mark in the text lights up to nearly twice its strength and settles (0.8 s, `CardMotion.arrival`). A comment posted from the form takes the form's place instead: it starts at the form's height, so nothing jumps.
- **A reply** (yours or an agent's): the card grows to its new height, and the new reply fades in.
- **A rejected suggestion or dismissed comment**: the card fades out and closes up beside where its text was, and the cards or text below close the gap. Its mark fades out over the same words.
- **An accepted suggestion**: the card fades out with a green edge. Its mark does not fade (the words change); the text flashes what it put in, as before. An inline card fades where it is, without closing its row, as the text under it changes anyway.
- **An annotation that lost its place** (its words edited or accepted away, by you or an agent): the card is parked after the text, dimmed, "Not found in document", as before, and now shakes once with an orange edge that fades; the toast says "An annotation is no longer found in the document", as the parked card may be out of sight (or not shown at all with the pane closed). Only an annotation that was placed before counts: one that is not found from the start is only parked.
- With Reduce Motion, cards and marks change at once; the toast still shows.

How it is built:

- `AnnotationController.begin` runs before the surface hears of the change, while the cards that went still have their anchors: it takes them out of `cards` into `leaving`, where they get no handlers and no accessibility, and keeps them until they have faded. New and replied cards go into `grows` (the height they are drawn at, from nothing or from their old height). A 60 fps timer (`motionStep`) lays out again each frame; `drawnHeight` cuts a card off as it does while folding.
- Inline, `CardLayout.InlineCard.presence` scales the room around a card coming or going, so the text opens and closes without a jump at either end.
- In the text, `MarkMotion` (`TextSurface.swift`, one per surface) draws the marks with a strength each (`TextSurface.applyMarks(strength:)`), and keeps drawing a mark that went over the range it had until it has faded (`AnnotationSurface.animateMarks`).
- A lost anchor is found in `anchorsChanged` (`CardMotion.lostAnchors`); the card's shake and edge are layer animations (`AnnotationCardView.flagLost`).
- One being accepted here is left out (`AnnotationController.accepting`): the document writes the text, and the surface can anchor it, before the sidecar that says it is resolved, which would otherwise call it lost and replace the "Accepted" toast.
