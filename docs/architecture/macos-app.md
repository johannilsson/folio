# The macOS app

`macos/` is a SwiftPM package: AppKit windows, no server. The preview (`PreviewView`) and the source editor are native. `frontend/dist` is served at `folio://app/` to the hidden diagram page, the only web view. How to build and run it is in [development](../development.md).

Where a new piece goes, who owns its state, and how it is tested: [where code goes](app-layers.md).

## Windows and documents

What a window owns. A single-file window and a set window share everything in `EditorWindowController`; the set window adds the sidebar and the Open pane.

```mermaid
classDiagram
    direction LR
    EditorWindowController <|-- FolioWindowController : one file
    EditorWindowController <|-- SetWindowController : a set
    EditorWindowController *-- Workspace
    EditorWindowController *-- EditorScrollView
    EditorWindowController *-- AnnotationController
    EditorWindowController *-- AnnotationStore : one per file
    Workspace *-- "1..*" Document
    FolioDocument --> Document : files
    AnnotationStore --> Document
    EditorScrollView *-- PreviewView
    EditorScrollView *-- SourceEditorView
    AnnotationController --> AnnotationSurface : the mode on screen
    PreviewView ..|> AnnotationSurface
    SourceEditorView ..|> AnnotationSurface
    SetWindowController *-- SidebarViewController
    SetWindowController *-- OpenPaneView

    class EditorWindowController {
        mode: preview or source
        commentsOn
    }
    class Document {
        file, sidecar
        polls both
    }
```

- `FolioDocument` is one `NSDocument` per file.
- `SetWindowController` is a window for a [set](../guides/sets.md): a sidebar and the editor. The sidebar switches files by loading them into the preview.
- Both build on `EditorWindowController`: the toolbar, the two modes, Find.
- A `Workspace` holds the window's files by id.
- `Document` does the file IO and polls for changes ([why polling](../decisions.md#poll-files-instead-of-watching-them)).
- The mode (preview or source) and the comments pane are the window's state (`EditorWindowController.mode`, `commentsOn`).

## FolioKit

`macos/Sources/FolioKit/`, with tests in `macos/Tests/FolioKitTests/` (run with `swift test`). It is the logic the app is built on:

- the bridge to libfolio (`Rust.swift`; FolioKit is the target that links it);
- the sidecar model, the preview's builder and map, the source highlighter, and the card layout (`CardLayout`).

What it may and may not hold:

- It has no views, windows, files, clocks or threads. It has the types for state that has rules (`NavigationHistory`); the app keeps the values.
- It may use AppKit types and produce styled attributed strings (fonts, system colours, the `folio…` attribute keys).
- What is loaded or drawn (pictures, diagrams, code colours from the hidden page) stays in the app.
- What the app uses from it is `public`.

It also holds the process-level Rust calls (`mcpServe`, `appListen`, `mcpSnippets`, `connectMCP`). Logic code does not call them.

## The preview

See [the native preview](preview.md).

## Source editor

`macos/Sources/Folio/Source/`.

- `SourceEditorView` is a TextKit 1 `NSTextView`, laid out at full height inside `EditorScrollView` (it does not scroll itself).
- It comes with `MarkdownHighlighter` (line-based, in FolioKit), `LineNumberView`, and annotation marks drawn as temporary attributes.
  - The highlighter runs over the whole text with every key, but sets attributes only where they differ: setting them, even to what they were, makes TextKit lay that text out again. It compares after `fixAttributes`, as the storage holds AppKit's fallback fonts (for "↩", say).
- `SourceFences` in FolioKit reads which lines are in a fenced block, for the highlighter, its tables and `SourcePictures`. It closes a block as the engine does (`Fence` in `sidecar.rs`): on a line of only the character that opened it, at least as many.
- The text is in the preview's font; code and tables are monospaced. A table's rows are not wrapped, so its columns stay lined up: a table wider than the text scrolls sideways on its own, with a thin bar under it.
  - `MarkdownHighlighter.tables` finds the tables; `TableScroll` (FolioKit) is how far one may scroll and where it goes to show the caret.
  - `TableScroller` keeps how far each table is scrolled. `TableContainer` gives a table's row room past the edge, moved left by that much, and `SourceLayoutManager` clips what it draws to the text.
  - `SourceTextView` scrolls a table on a sideways scroll over it, and to the caret when it moves past the edge.
- A ` ```mermaid ` or ` ```plantuml ` block, and an image alone on its line, is drawn as a picture in place of its lines until the caret (or a selection) is in it; then the lines come back, and the picture returns when the caret leaves ("swap in place", chosen over the other designs for being the simplest).
  - `SourcePictures` in FolioKit is the rule: which lines are a picture, when the caret opens one (`opens`; the start of the line after the block is not in it), and how big it is and how much room it needs (`Fit`).
  - The lines stay in the text. `InlineRoom.swapped` gives the first line's fragment the picture's room and the others one point, and `SourceLayoutManager.hidden` leaves their glyphs undrawn, so anchors, the caret and undo still work on the real text. `SourceTextView.drawSwapped` draws the picture; `LineNumberView` shows the block's first number, a "⋮" and its last.
  - Pictures come from `PreviewAsset.load`, as in the preview. A block whose picture is not had (a mistake in the diagram, no PlantUML, a missing file) stays as text. A block being edited is not drawn again with each key: it is asked for when the caret leaves.
  - Moving the caret can fold or unfold a picture, which moves the text below it. To scroll to where the caret goes, set the selection first and measure after (`SourceEditorView.select(offset:)`).
  - While the pointer is over a picture, a chip at its top right (`‹› mermaid`, `SourceTextView.drawHint`) says it has source behind it; a click anywhere on the picture opens it.
- It writes the file itself (debounced, `Document.writeFile`).
- It reloads on outside changes unless there are unsaved edits. Then the save asks whether to keep the typing or the file. Accepting and ticking an open item save first, and do nothing when that save has to ask or fails.
- It anchors with `Rust.anchor(raw: true)` against its own text.
- ⌘-click on a link follows it as a click in the preview would (`FolioWindowController.follow(source:)`). `SourceLinks` in FolioKit finds the link under the character: `[text](target)`, `[[page]]`, a web address. While ⌘ is held, the pointer is a hand over a link (`SourceTextView.mouseMoved`, `flagsChanged`).

### Change marks

In a file in a git repository, the gutter marks the lines that differ from the last commit, right of the line numbers: a green bar for lines added, a grey one (the label colour) for lines changed, and a short red dash between two lines where lines were taken out. The bars are 2 pt at half strength; the one that is hovered or open is at full strength, and open also 3 pt. A bar is drawn a line at a time with square ends, so that a run joins up, and two runs side by side have a 1 pt gap. The marks follow the typing. Go ▸ Next Change and Previous Change (⌥⌘↓, ⌥⌘↑) move the caret to them, round from the last to the first. The preview marks the same runs left of the text column, beside the rendered text of those lines, and Next and Previous Change work there too.

- `LineChanges` in FolioKit is the rule: a line diff (Myers) of the committed text against the text now, which line a run shows on, where a deletion's wedge goes, and the next and previous run. `GitBinary` is where git is.
- `CommittedText` (`Annotations/`) asks git for the file at HEAD (`git show HEAD:./<name>`) and for HEAD itself, off the main thread, and stops a git that hangs. A file outside a repository or not committed yet has no marks, nor does a Mac without git.
  - It never runs `/usr/bin/git`: without Apple's developer tools, that stand-in asks to install them. So Homebrew's git and the developer tools' or Xcode's own are used, and with none there are no marks.
- `CommittedCopy` keeps the committed text and the commit it was read at, and reads it again only when HEAD has moved. `AnnotationController` has the one of the window and gives the text to the source and the preview (`committedText`). `EditorWindowController.refreshCommitted` asks for it when a file is shown (before the views load it, so that neither compares it with the last file's), on going to the source, on a change on disk, and when the window comes forward.
- `SourceEditorView` works the changes out again each time the text is styled; `LineNumberView` draws the marks.
- `PreviewChanges` in FolioKit turns the runs into displayed ranges through the preview's map (`PreviewText`): a changed heading is its text without the `#`, a deletion is the point where the text after the gap starts, and a run with nothing shown (a blank line) has no mark. `PreviewView` works them out again each time the text is built or a suggestion's preview goes in; `PreviewTextView.drawChanges` draws them, joining the lines of a run, and table cells side by side, into one bar.
- Runs with only blank lines between them are one run (`LineChanges`): an edit over several paragraphs is one change, with one bar and one card, and Revert puts the whole of it back.
- Self-test: `changeMarkChecks` in `SelfTest+Source.swift`, and `setChangeChecks` in `SelfTest+Sets.swift` for the files of a set, each in a repository of its own; skipped without git.

#### A change opened in place (preview)

Tapping a change bar beside the preview (the tap area reaches well past the bar, and the pointer is a hand over it) opens that run in place as tracked changes; tapping again closes it. The words taken out come back faded and struck through in red, and the new words are green with a hairline underline at half strength (the same as in the source). There is no block behind an open run: its bar, 3 pt at full strength, says it is open; only the run under the mouse gets a faint accent band. Go ▸ Next Change and Previous Change open the next or previous run and close the one left. The toolbar counts the runs (`ChangesPill`, in the source too).

- `WordDiff` in FolioKit is the rule: the words that differ between a run's committed lines and its lines now (the same Myers diff, over words), where the removed ones were and which ranges are new. `PreviewChanges.Run` carries the committed lines, its range in the file, its line and the line counts the card says (`ChangeSummary`); `Run.reverting` and `PreviewChanges.step` are the rules for Revert and for the step. `ChangeReview` in FolioKit holds which runs are open and the rules both views share, with unit tests: toggling a run, Show All Changes, the run at the caret (placed by `range` in the preview, by `source` in the file), the step from the open runs, and the next unexplained run after a Keep.
- `PreviewView` is given which runs are open (`openChanges`, by the run's index) and puts the removed words in as ghosts in `rebuild()`, as it does a suggestion's preview. They carry `.folioGhost` ids `change:<run>:<n>`, so the room for inline cards and the search treat them as text that is not in the file.
- `ChangeCardView` is the card in the comments pane, at the height of its run and stacked with the annotations' cards in order (`AnnotationController`). It is compact until clicked, then shows Revert and Comment…, as an annotation's card does when focused. There is no card with the pane closed. It highlights with its run's text on hover, and moves with `CardMotion` on the window's clock (comes in, grows, closes up).
- Revert writes the run's committed lines back to the file (`Document.writeFile`) and opens what takes its place. It has no undo of its own yet.
- A word taken out at the start of a table's cell goes in that cell: `PreviewText.startsShownText` says that the file's offset starts shown text, so the position is not snapped back to the end of the cell before it.

#### Opening animates

A change that is opened by a tap, a key or Show All Changes comes in over 0.4 s, in beats (`ChangeOpening` in FolioKit, with unit tests; the curves are `CardMotion`'s, on the window's clock): HEAD's old words come into view where they are, the red strike inks in through them, and last the new words take their green and their hairline. Nothing slides sideways: the room for words inside a line is there from the start. In the source, whole lines taken out also have their room open over `CardMotion.open` (a spring), and the text below moves with it. Closing is at once. With Reduce Motion there is none.

- The preview restyles the ghost words and the new words (`.folioAdded`) each frame (`PreviewView.styleOpening`); the source keeps how long each change has been opening (`SourceTextView.openFor`) and draws from it.

#### Commands

- Go ▸ Toggle Change (⌥⌘↩) opens or closes the change at the caret, or the next one after it. Show All Changes (View, ⇧⌘D) opens every change, or closes them when all are open. Esc closes whatever is open, after it has done its other jobs (the comment form, the annotation in focus). What is open is shared by the two views.
- Go ▸ Keep Change (⌥⌘K) and Revert Change do what the card's buttons do, for the change at the caret, open or not; Keep is dimmed for a change that is already explained. Revert has no key. All are menu items, so the command palette lists them.
- The toolbar's count (`ChangesPill`) is in the theme's accent, drawn each time so that it follows the theme and the appearance.

#### A change opened in place (source)

Tapping a change's bar in the gutter opens it in the source too (the bar is wider, and the tap area reaches into the gutter); tapping the bar again, or HEAD's struck lines, closes it. The source shows the file itself, so what is new is the file's own text, underlined in green and edited as any other; what HEAD had is drawn from outside it:

- Words taken out of a line are struck through in red just where they were, inside the line. `SourceEditorView.fitGaps` leaves the space for them as an extra advance (`kern`) on the character before them, and `SourceTextView.drawRemovedWords` draws them into it. It is a look of the text, not text, and the highlighter's restyle (every edit) takes it away, so `showOpenChanges` runs after it.
- Whole lines taken out, and words taken out at the start of a line (no character before them to leave space after), are shown above the line that follows, struck through in a red band, in room left after the line before. That uses the `drawn` table of `InlineRoom`, the one the suggestions' wrapped text uses (`SourceTextView.drawnRoom`). The gutter has a red "−" for each of them, and the bar through them is red for a removal and grey for a change.
- A change that is open is shown by its bar alone, 3 pt at full strength; there is no block behind it. HEAD's lines are faded, with a red strike, and the new words have a hairline (1 px, half strength) in green. A change that is not open gets a faint accent band while its bar, its lines or its card are under the mouse (`SourceTextView.drawHoveredChange`). The band, and the caret's band (same edges), stay inside the text area: the gutter and its numbers are never tinted. The numbers end left of where the open bar reaches, so that the bar is never over a digit.
- Words are inline only while they are short (`SourceDiff.longestInline`): a longer stretch makes a gap wider than a line, which wraps the line and lets the struck text run across the next one. When any stretch of a HEAD line is long, or goes above, the whole HEAD line is shown above and none of it inline.
- `SourceDiff` in FolioKit is the rule that sorts the words HEAD had into those two, and finds the new words (`WordDiff.words`: no blank space, none across a line break). `LineChanges` still gives the runs here, merged by blank lines only: the source has no states.
- The source has the same runs as the preview, with the same ids and states: `SourceEditorView.updateChanges` builds them with `PreviewChanges` and no preview (`preview: nil`, so a run is placed in the file itself), and `ChangeExplanations` finds the accepted suggestions and the reader's marks in its text, as the preview does. The gutter is drawn from them (`PreviewChanges.lineChanges`), so an accepted or reviewed run has a faded bar there too.
- The open runs get the same card in the comments pane (`AnnotationController` takes the cards from the view that is showing; none with the pane closed, and none laid over the code). Keep, Unreview and Comment… work as in the preview. Revert puts the run's lines back as typing would, one step of the text's own history, so Undo puts the change back. ⌥⌘↓ and ⌥⌘↑ open the next and previous run and close the one left.
- Which runs are open is shared by the two views: `AnnotationController` keeps the one `ChangeReview` of the window, runs the commands and the cards' buttons on it, and gives both views the open runs (`openChanges`), so what is open follows the reader between the preview and the source. The runs have the same ids in both. A view only finds the runs in its text, draws them, and reports a tapped bar (`onToggleChange`); going to a run, selecting its words and saying where the open ones are is the same code for both (`TextSurface`). Runs are known by number, so a set closes them before its views load another file (`AnnotationController.closeChanges`); otherwise the same numbers would open there. The menu commands go through `AnnotationSurface`, without asking which view is showing.
- Hovering a change's bar, or the lines of one that is open, lights up its card, and hovering its card tints its lines: in the preview and in the source (`AnnotationController.hoveredChange`). The source's caret band covers every row of a line that wraps.
- Not built yet: a change that starts on the first line (there is no line before it to leave room after).
- `WordDiff` drops a match that is no longer than the edits on both sides of it (`WordDiff.cleaned`), so a rewritten sentence is one edit, not a scatter of the words it shares with the old one.

#### What explains a change (preview)

A run is `unreviewed` (changed on disk, nothing says why), `accepted` (every word it took out and every new word is the text of a suggestion accepted in the app or by `folio accept`, which the sidecar keeps as `resolved_as: "accepted"`) or `reviewed` (the reader pressed Keep: an entry of kind `reviewed` in the sidecar is on its text, see [the sidecar format](../reference/sidecar-format.md#reviewed)). The bar of an explained run is faded until it is opened, and its card says who wrote the suggestion, or "Reviewed". The toolbar counts only the unreviewed runs ("N unreviewed"), and Next and Previous Change pass over the others while any run is unreviewed.

- **Keep** (on the card of an unreviewed run, once it is clicked) writes the mark (`AnnotationStore.markReviewed`, the `mark_reviewed` edit of libfolio) and opens the next unreviewed run, closing the one kept. It is one undoable action like the others, so ⌘Z in the preview takes the mark off. **Unreview**, on a reviewed run's card, deletes the entry (`unmarkReviewed`).
- What the entry holds is the rendered words of the run and the words before them (`PreviewView.reviewMark`, from `Rust.renderedSelection`, as a comment's selection is), or only the words before the gap for text taken out. A mark that fits several places does not count (`TextPlace.marks`). It is found again with `Rust.anchor` like any annotation, so it follows edits above it and lapses on its own when its text changes: a run is `reviewed` when a mark found in the file touches its words (`PreviewChanges.Run.isMarked`). An accepted suggestion that explains a run wins over a mark.

- Finding the accepted text is anchoring, so it runs in libfolio: `PreviewView.anchorAccepted` gives each accepted suggestion (`Annotation.acceptedEdit`: its rendered words before it, and the text it put in, or a point for a deletion) to `TextSurface.anchor` (`Rust.anchor`); one that fits several places explains nothing. `AnnotationController` hands the accepted annotations to the preview whenever the store changes.
- The rule is `PreviewChanges.Run.explainer` in FolioKit: every changed or removed word of the run has to lie inside one of those ranges (blank space beside a range counts as part of it). A run with one hand edit among them is unreviewed.
- States are worked out per change before neighbours are merged, and only runs in the same state merge (`PreviewChanges.init`; `LineChanges(merging: false)`). Otherwise an accepted edit a blank line away from an unexplained one would be lost in it. The source's gutter has no states and still merges in `LineChanges`.
- Not built yet: tidying away marks and accepted entries for text that has been committed, a check mark on the bar, and states in the source.

## Scrolling

The preview and the source have no scroll view of their own. Each is laid out at its full height (`layoutContent`), and `EditorScrollView` scrolls it together with the comments pane. Scroll positions are kept as a fraction, per file and across the source/preview toggle.

## Text zoom

View ▸ Bigger Text (⌘+, and ⌘= unseen), Smaller Text (⌘−) and Actual Size (⌘0), or a pinch on the trackpad, change the size of the document's text in every window, from 50% to 300%. The cards, the sidebar and the line numbers keep their size.

- `TextZoom` in FolioKit holds the rules: the levels the keys step through, how far a pinch goes for one step (`pinch`), and `apply`, which scales the fonts and paragraph styles of a built text. The builders stay at actual size: `PreviewBuilder.build(zoom:)` and `MarkdownHighlighter.apply(to:zoom:)` scale what they built. The characters do not change, so the preview's map to the file still holds.
- `AppConfig.textZoom` keeps the choice in the defaults (`TextZoom`), always as one of the levels.
- `EditorWindowController.setTextZoom` lays out every window again at the new size (`PreviewView.zoomChanged`, `SourceEditorView.zoomChanged`), each one staying about as far into its document. The pinch is `EditorWindowController.magnify(with:)`.
- In the preview, the text column (`TextSurface.column`) and the pictures grow with the text. A picture is still never wider than the window.

## Command palette

File ▸ Open Quickly… (⌘P) finds a file, an annotation of the file on screen, or a menu command by a few of its letters; Go ▸ Go to Line… (⌘L) is the same palette with a colon typed (`:42`). `>` keeps to commands.

- `FuzzyMatch` in FolioKit finds the letters typed, in order, and scores where they are: together, at the start of a word or a path component, in a file's name rather than its folders. It gives the offsets, which the row marks in bold.
- `Palette` in FolioKit is the rest of the rule: what the field means (`query`), which rows show in what order (`rows`: nothing typed lists files, then annotations, then commands; typed, the best match first, a file ahead of a command that matches as well), going to a line (`lineRow`, `lineStart`), and which menu items are commands (`commands`, over plain `MenuEntry` values).
- The commands are the menu bar's, read when the palette opens (`EditorWindowController.menuEntries`), each menu brought up to date first so its titles and dimmed items are this window's. There is no list of commands beside the menus. A chosen command runs through its menu (`performActionForItem`), validated again first.
- The files: a set window offers the set's files and wiki pages (`SetWindowController.paletteFiles`), opened as a click in the sidebar opens them; a single-file window offers the recent files.
- `PalettePanel` is the panel: a borderless child window over the top of the editor, with the field and a table. The keyboard stays in the field (`perform`: ↑, ↓, Return, Esc), and a click elsewhere closes it. It tells VoiceOver how many rows match.
- Self-tests: `paletteChecks` in `SelfTest+Preview.swift`.

## Annotations

See [the annotation UI](annotation-ui.md).

## Wiki mode

A set can hold a folder of notes next to the files under review. The design and what is built are in [wiki mode](../features/wiki-mode.md). The main types:

- **The sidebar.** `Workspace` reads the set again twice a second, so the sidebar follows a `git checkout` and files added, renamed, changed and removed underneath. `SidebarTree` in FolioKit gives:
  - the tree rows;
  - the headings by repo and branch;
  - the "also on …" subtitle;
  - the notice.
- **Links into Folio.**
  - `FolioLink` is the `folio://annotation/…`, `folio://passage?…` and `folio://document?…` links. The engine reads them (`folio_parse_link`, and `folio_references` for a page's links), so the app and `folio refs` agree on what is a link. They are found by repo, branch and path in the open windows (`AppServer.open`).
  - `WikiLinks` is `[[page]]` links.
  - `WikiReferences` is the links a page holds, for the backlinks on cards. The engine finds them (`folio_references`), as for `folio refs`.
  - `PreviewBuilder` draws links live, or grey with the reason. The reason comes from `linkState`, which asks the window, since the window knows what is open. `PreviewView.refreshLinks` redraws when that changes.
- **The Open list.**
  - `OpenList` handles the grouping, and which items are about the file on screen (`about`, `paneRows`).
- **The Open pane** (`OpenPaneView`) is the set window's inspector, with two tabs:
  - Open.
  - References: `FileReferences` in FolioKit, the links of the wiki pages to the file on screen, whatever they point at, including `folio://document`. In the window: `SetWindowController.paneTab`, `fileReferences`.

  It is a third split view item, with its own tracking separator, so its toolbar button sits over it and the editor's buttons stay over the editor. In the window: `SetWindowController.openPaneOn`, `openScope`; ⇧⌘O toggles it.
- **Back and forward.** `NavigationHistory` in FolioKit is the rule (going somewhere new drops what was ahead; places that go away are dropped). `SetWindowController.history` holds a `Place`, a file; `openFile` records a visit unless Back or Forward called them (`recording: false`).
- **Ticking an item** writes the item's file through libfolio, after checking the item is still on its line.
- **Cards** list the pages that link to them and the open items about them (`AnnotationCardView.references`, `.items`). The set window works these out: `SetWindowController.computeBacklinks`, `computeCardItems`.
- Self-tests: `SelfTest+Wiki.swift`.

## Recent files

Recent files are kept in `<config>/recents.json`, beside the sets (`RecentFiles`; `FOLIO_CONFIG_DIR` moves it). AppKit's own list does not survive a rebuild of an ad-hoc signed app, so it is not enough.

- File ▸ Open Recent and the welcome window read ours.
- Clear Menu and the welcome list's Clear All Recents empty it. (`welcomeChecks` runs last in the self-test.)

## Menus and Settings

- **The Folio menu** has only About, Settings… (⌘,), Hide and Quit. Nothing else goes there: a setting goes into the Settings window, an action on a document into File, Edit, View or Go.
- **File** groups what opens (Open…, Open Recent, Open Quickly…), the sets (New Set…, Open Set), what changes the set in front (Add Files to Set…, Remove from Set, Delete Set…), and Close.
- **View** items for a pane or mode say what choosing them does: Show Comments or Hide Comments, Show Markdown Source or Show Preview (`MenuTitles`, set in the window controllers' `validateMenuItem`). The split view names Show/Hide Sidebar itself. The All forms of Collapse and Expand Comment are alternates, shown while ⇧ is held.
- **Settings** (`SettingsWindowController`, `macos/Sources/Folio/Settings/`) is one window with a tab per topic, picked in its toolbar. Each tab is a view controller that reads what is kept when it is shown (`refresh()`) and keeps a change as it is made, with no Apply:
  - General (`GeneralSettingsPane`): the theme ([preview](preview.md)), and Show comments inline, the same choice as View ▸ Comments Inline (`EditorWindowController.setCommentsInline`).
  - Diagrams (`DiagramSettingsPane`): how PlantUML is drawn. See [PlantUML](../guides/plantuml.md).
  - Agents (`AgentSettingsPane`): Allow MCP Clients, connecting a client, and the agent skill. See [MCP](../mcp.md) and the agent skill below.
- A new setting goes on the tab of its topic, or on a new tab (a case of `SettingsWindowController.Tab`); its rule, if it has one, goes in FolioKit.
- Self-tests: the Diagrams tab in `SelfTest+Preview.swift`, the Agents tab in `SelfTest+MCP.swift`.

## Agent skill

The app offers to install the Folio skill for the agents on the Mac, and to update it when a newer one ships.

- The skill is `.claude/skills/folio/SKILL.md`, baked into libfolio (`skill.rs`, `include_str!`), so the installed copy always matches the app's version. An installed copy that differs is "outdated".
- libfolio finds the agents by their config folders and writes `folio/SKILL.md` into each one's skills folder: Claude Code `~/.claude/skills`, OpenCode `~/.config/opencode/skills`, Codex `~/.agents/skills`. With none found, it uses `~/.agents/skills`, which Codex, OpenCode and most other agents read. `FOLIO_SKILL_HOME` replaces the home folder (the self-test uses it).
- The welcome window's Agent Skill card (`WelcomeWindowController.showSkill`) is shown while the skill is missing (Recommended) or outdated (Update available), and says Installed right after installing. It is put away the next time the window is shown. Settings ▸ Agents has the same action (Install, Update or Reinstall, by state) at all times, for someone who skipped the card. `AppDelegate.installSkill()` does both.
- `SkillStatus` in FolioKit holds the wording rules. Tests: `AgentSkillTests`, `skill.rs`, and `welcomeChecks`.

## MCP

`main.swift` turns `--mcp` into the MCP server before AppKit starts; nothing may print on stdout but the protocol. `AppServer` answers the server's questions about windows and the focused annotation. See [MCP](../mcp.md).

## Chrome

Chrome follows the system: system toolbar items, Finder-style sidebar selection. Folio's own purple is for content: annotations, avatars. The theme (Folio ▸ Settings…) colours only the content: the paper behind the text and behind the Open pane, cards, diagrams and code ([preview](preview.md)). Its accent (`AnnotationStyle.accent`) stands in for the system's accent colour: the selection in the text (softer while the text does not have the keyboard, instead of the system's grey: `AnnotationStyle.textBackground`), the card in focus, a field being typed in, the dot on what is new, the file the sidebar shows, the Open pane's chosen tab, and links in the Open pane and on cards.

## Pitfalls

- **The set window's views come first, then the toolbar.** A set window has a full-height sidebar, like Finder or Preview. It is built from `.fullSizeContentView`, an `NSSplitViewController`, and a toolbar installed *after* the split view exists, with `.toggleSidebar` and an `NSTrackingSeparatorToolbarItem`.
  - Do not give that window an intermediate `contentView` first. The replacement ends up above the title bar and hides the traffic lights and the toolbar.
  - No check notices this by itself, so the self-test asserts the order.
- **Choose a symbol, not a size.** Toolbar glyphs are drawn at a fixed size, whatever symbol configuration you give them.
- **A table's row is placed by the text container, before it is laid out.** Moved and widened afterwards (the layout manager's delegate), a row cut at the edge keeps its end at that edge, and the caret at the end of the row is drawn there. And since its rows start left of the container, `SourceTextView` pins `textContainerOrigin` to the inset: `NSTextView` would move the whole text right to bring them back, out of the window.
- **Resizing a text view must not scroll the window.** AppKit scrolls a text view's selection into view when it is resized, and overriding `scrollToVisible` does not catch it. So `PreviewTextView` and `SourceTextView` put the clip view back where it was in `setFrameSize`.
- **Watch what is visible.** Source-mode typing "worked" while the editor was hidden. A sidebar refresh bounced the page to the first file with every check green. See [development](../development.md#look-at-the-result).
