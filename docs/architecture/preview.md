# The native preview

`macos/Sources/Folio/Preview/`. The preview is read-only: hand edits go through the [source editor](macos-app.md#source-editor).

How a file becomes the preview, and how an annotation finds its place in it. Anchoring happens in the markdown; the map turns file positions into displayed ones.

```mermaid
flowchart LR
    md[("doc.md")] --> builder["PreviewBuilder.build"]
    builder --> text["PreviewText<br/>attributed text + map"]
    text --> view["PreviewTextView<br/>TextKit 1"]

    pending["Pending annotations<br/>AnnotationStore"] --> anchor["TextSurface.anchor<br/>Rust.anchor raw: true"]
    md --> anchor
    anchor -->|"file ranges"| map["The map: file → displayed"]
    text --- map
    map --> marks["Marks and suggestion previews"]
    marks --> view
    view -->|"AnchorRect per annotation"| cards["AnnotationController<br/>places the cards"]

    view -. "mermaid, code" .-> page["DiagramPage<br/>hidden web view"]
    page -. "pictures, highlight scopes" .-> view
```

- `PreviewBuilder` turns the markdown into an attributed string.
- `PreviewText` keeps the map between displayed and file characters. Both are in FolioKit. Anchors and selections go through the map to `Rust.anchor(raw: true)` / `Rust.renderedSelection`, as in the source.
- `PreviewView` owns:
  - the `PreviewTextView` (TextKit 1, laid out at full height inside `EditorScrollView`; see [scrolling](macos-app.md#scrolling));
  - the text column (`column`, 760 pt; paragraphs are indented by `side`, and only tables and `folioWide` pictures may be wider);
  - pictures and code colours.
- `DiagramPage` is the hidden web view that draws mermaid and highlights code (the [frontend](overview.md#frontend-frontendsrc)). It sits in a transparent off-screen window that must never show.
- PlantUML is drawn by a local command or a server, if one is chosen in Folio ▸ Settings… ([guide](../guides/plantuml.md)). `PlantUMLSettings` (FolioKit) reads the choice and says what draws; `SettingsWindowController` keeps it in `AppConfig.plantuml` and has each open preview draw its blocks again (`PreviewView.plantUMLChanged`).
- The theme (Folio ▸ Settings…, [tokens](overview.md#design-tokens-designtokensjson)) is kept in `AppConfig.theme`. Its colours are `NSColor`s that read the theme each time they are drawn (`AppConfig.color(\.card)`), so choosing one only has to draw every window again (`SettingsWindowController.apply(theme:)`). Diagrams are pictures, drawn by the page in the theme, so each preview draws them again (`PreviewView.themeChanged`), as it does when the appearance changes.

## Pitfalls

Rules learned the hard way:

- **Paint from the column.** Blocks painted behind the text (`PreviewTextView.drawBackground`: code, the frontmatter box, quote bars, rules) are placed from the text column (`columnInset`). Never place them from a block's bounding rect, which can reach outside the column.
- **Marks never cross a line break.** Annotation marks are temporary attributes (`TextSurface.applyMarks`), drawn line by line. The background of a line break runs to the edge of the line, outside the column.
- **Floating things stay in view.** Anything floating (the open card, the form, the Comment button) is kept inside `visibleDocumentRect` and the text column (`CardLayout.floatingOrigin`), even when the text is at the bottom of the window.
- **Map what differs, not the run.** Text shown differently from how it is written (curly quotes, an entity, an escape) is lined up with the file character by character (`PreviewBuilder.aligned`). A segment that is not linear is marked as a whole, so mapping the whole run would strike a full paragraph for a one-word suggestion.
- **Copy the text first.** `PreviewText.text` is a reference: copy it before inserting suggestion previews.
