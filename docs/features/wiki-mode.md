# Wiki mode

**Status: built** (steps 1–8), except the items marked "Not yet" and the open questions at the end.
This page is the design and the reference for how wiki mode behaves; the code map is in
[the macOS app](../architecture/macos-app.md#wiki-mode).

While reviewing, people keep a wiki next to the documents: notes on requirements, threat models
and documentation, things to investigate, and questions they asked in a pull or merge request and
are waiting on. Today that lives in Obsidian, whose file tree and pages miss changes made outside
it (an agent writing a note) until a hard reload, which makes it unreliable for this.

This adds that wiki to a set: a folder of markdown, shown in the sidebar and kept current, with
links into Folio's own things (a passage, an annotation) that work in both directions, and the
open items collected from it into one list. Folio does not become a wiki editor: the files stay
plain markdown that Obsidian or GitHub read as before, and writing happens in the source editor.

Mockups: https://claude.ai/artifact/G6LuZR84WQLPiBDDrY5tyV (1: the wiki in the set, 2: links and
backlinks on a card, 3: the Open list, since moved to the pane).

## Behaviour

### 1. A wiki folder in the set

- A set can hold folders as well as files: `folio set add <set> --folder ~/wiki/payments`, then
  `folio open --set <set>`. Its markdown files are listed as a tree under the folder's name, after
  the set's other files. `folio set rm <set> <folder>` takes it out again; its files cannot be
  removed from the set one by one.
- Clicking a subfolder, or the folder's heading, folds its files away (its chevron points right)
  and clicking it again unfolds them. Folding is the window's, not saved. A page opened in a folded folder, by a link or
  an open item, unfolds it; folding the folder of the page on screen keeps the page.
- The tree is current: a file added, renamed or removed underneath (by the agent, by Obsidian, by
  `git pull`) shows within a second, without a reload. A file that changed since the reader last
  looked at it gets a dot; a file that is new since the window opened gets a NEW tag. A short
  notice at the bottom of the sidebar says what changed ("rotation-options.md added,
  requirements.md changed · just now"). The open file reloads as it does today.
- Only `.md` files are shown. Folders starting with a dot (`.git`, `.obsidian`, `.folio`) and
  `node_modules` are skipped.
- Wiki files are documents like any other: preview, source, annotations.

### Files under review, by repo and branch

- The files picked for the set (`folio set add`, `folio open`) are grouped by **repo and branch**,
  not by the folder they are in: *PAYMENTS-SVC · main*, *PAYMENTS-SVC · fix/logout · worktree*.
  Each group lists paths relative to its root (`docs/token-refresh.md`).
- The same file in two worktrees is two entries, one per group, each with its own annotations
  (each worktree has its own `.folio/`, which is git-ignored). The window's subtitle says when the
  open file is also in another group ("also on fix/logout").
- The repo is named after the `origin` remote's last path segment, without `.git`; with no remote,
  after the main checkout's folder. The branch is the worktree's `HEAD`; a detached `HEAD` shows
  its short commit. A file outside any repo is grouped by its folder, as today.
- Two repos with the same name get enough of their path to tell them apart.

### 2. Links

Two kinds, both plain markdown links, so the files read the same outside Folio:

- **Wiki links**: `[[requirements]]`, `[[requirements#R4]]`, `[[research/rotation-options]]`, as
  Obsidian writes them: a name resolves to the shortest unique path in the wiki folder, `#` to a
  heading.
- **Folio links** are the `folio://` links `folio link` already writes, which also name the repo,
  branch and path (the absolute `file` stays as a fallback):
  - an annotation: `folio://annotation/c3d4?repo=payments-svc&branch=main&path=docs/token-refresh.md&file=…`
  - a passage: `folio://passage?repo=payments-svc&branch=main&path=docs/token-refresh.md&file=…&q=rotate%20on%20every%20use`,
    anchored with the engine like an annotation (`before=` is added when `q` alone is not unique; `folio link` refuses a passage that still is not).

  A link names repo and branch and the file's path in that checkout, never a worktree's folder:
  folders come and go, the wiki outlives them. Without `branch`, any checkout of the repo has it.
  An older link has only `file`, and still works.
- `folio link <file> <id>` / `--passage <text> [--before <words>]` prints the link; with `--markdown`
  a whole link whose text is the author and the start of the comment (or the passage):
  `[Priya: “Does rotation alone cover a token copied…”](folio://…)`, so the wiki still reads once the
  target is gone. The agent writes links with it.
- In the preview, a `[[wiki link]]` shows what it names (its alias, else the name and heading, without
  the brackets) in the link colour; a link to an annotation or a passage is a purple chip showing the
  link's own text. Clicking a live one opens the page in the set window, or the file with the
  annotation focused or the passage selected.
- A link whose target is gone is grey, with a dotted underline, says why when the mouse rests on it,
  and does nothing when clicked. It goes live again, without a reload, when the target comes back (a
  page added to the wiki, a branch checked out):
  - "fix/logout isn't checked out any more": no open checkout is on that branch. Its
    annotations went with the worktree.
  - "docs/t.md isn't in this checkout": the branch is open, without that file.
  - "“missing” isn't in the wiki or the set": no page by that name in the set's folders, nor another
    file of the set (a `[[name]]` looks in the wiki first, then at the files added on their own, so
    documents under review can link each other).
  - "payments-svc isn't in an open set": no open window has the repo.
  - "Not found in token-refresh.md": the file is there, but the annotation was resolved or deleted, or
    its text or the passage was edited away (read from the file and its sidecar, anchored as the app
    anchors). Checked again when any open file or sidecar changes.
  Not yet: "Add to Set" on a repo that is not open.

### Back and forward

- A set window keeps where it has been: each file shown. Go ▸ Back (⌘[) and
  Forward (⌘]), and the arrows in the toolbar after the sidebar (as in Finder), step through it,
  so a link followed, a reference or an open item clicked, or a file picked in the sidebar can be
  gone back from. Going somewhere new drops what was ahead. Each file comes back scrolled where it
  was left.
- A file taken out of the set is dropped from the history. The history is the window's, not saved. A single-file window has none: its links open
  other windows.
- Rule and tests: `NavigationHistory` in FolioKit; in the window `SetWindowController.history`,
  `goBack`, `goForward`. Self-tests in `wikiScenario` and `openItemsScenario`.

### Backlinks

- An annotation's card gets a **Referenced in** section: each wiki page that links to it, with the
  heading the link is under (else its line). Clicking one opens the page with the words of the link
  selected.
- A card with references and no focus shows only their count ("1 reference"). The cards in the text
  (View ▸ Comments Inline) are the same cards; a collapsed one counts them beside its header with its
  replies ("· 2 replies · 1 reference · 1 open").
- A link to an annotation is by its id; a link to a passage is on the cards of the annotations whose
  text it overlaps, and nowhere else (no marks in the text for now). Only links to the file on
  screen count, by repo, branch and path as for following a link: the copy on another branch has
  its own.
- The list follows the pages: a link added to or taken out of a page, a page added or removed, shows
  on the card without a reload.

### Between a document and the wiki

Backlinks above are per annotation. A reviewer also wants to go from the document under review to
every wiki page about it, and from a wiki page to the document, without an annotation in between.

- **Wiki → document**: a third Folio link, to the file as a whole:
  `folio://document?repo=payments-svc&branch=main&path=docs/token-refresh.md&file=…`.
  `folio link <file>` (no id, no `--passage`) prints it; with `--markdown` its text is the file's
  name. In the preview it is a chip like the other Folio links; clicking it opens the file in the
  set window. Dead as the others are ("fix/logout isn't checked out any more", "docs/t.md isn't
  in this checkout"); a document link has no "Not found in …".
- **Document → wiki**: the file on screen gets a **References** list for the whole file: every
  page of the set with a link to the document, to a passage of it or to one of its annotations,
  with the heading or line the link is under, grouped by page. It lives in the set window's
  inspector beside **Open**: a segmented control at the top of the inspector switches between
  "Open 4" and "References 3", as Xcode's inspectors switch. Open keeps its filter (the set, or
  "This file"); References is always about the file on screen and follows it as the sidebar
  changes file. The inspector's toolbar button opens the tab last shown. Clicking a row opens the
  page with the link's words selected, as a backlink does. A passage link that overlaps no annotation
  shows here and only here (today it shows nowhere). Matched by repo, branch and path, as
  backlinks are; it follows the pages without a reload.
- **Keeping links true.** A link is text in a page, written by a person or the agent, so it can go
  stale: the branch is merged and its worktree removed, the passage is edited away. The app greys
  such a link with the reason; the CLI does the same check for the agent:
  - `folio refs --set <name> --dead [--json]` lists every link in the set's pages that cannot be
    followed, with the page, line, heading and the reason the app would give ("fix/logout isn't
    checked out any more", "docs/t.md isn't in this checkout", "Not found in t.md"). "Followable"
    is judged among the files of the set, as the app judges among its open windows.
  - `folio relink --set <name> [--dry-run]` repairs the one case a tool can repair without
    guessing: the branch is gone and exactly one checkout of the repo in the set has the file. The
    link's `branch=` and `file=` are rewritten (through a temp file and a rename); with two
    candidates, or a moved file or edited text, it leaves the link for the reader or the agent.
  - The skill has the agent run `refs --dead` with its other review checks, and `relink` before it
    reports.
- Nothing is written on the document's side: the list (like the backlinks on cards) is worked out
  from the pages each time one changes, so it cannot go stale. Only the page's link can, and it
  shows so (grey, with the reason).
- A wiki page is a file of the set like any other, so the list works for it too: a page linked
  from another page lists that one. `[[wiki links]]` count for wiki pages (they name a page, not a
  document under review).
- `folio refs <file> --set <name> [--json]` prints the same list for the agent: page, line,
  heading and what the link points at (`the document`, `annotation <id>`, `passage “…”`).
- An open item that links to the document counts as about the file in the Open pane's "This file"
  (no dot: the dot is for an annotation).
- Not yet: marks in the text for passage links.

### 3. Open items

- A task item in any file of the set with one of three tags is an open item:
  ```
  - [ ] Token refresh on logout from a second device #investigate
  - [ ] Key rotation: asked in review #waiting https://github.com/…/pull/42#issuecomment-981 [Priya](folio:…#c3d4)
  - [ ] Key rotation: asked in review #replied https://github.com/…/pull/42#issuecomment-981
    - Sam: the family is revoked by the gateway since v3 (https://github.com/…#issuecomment-990)
  ```
  A numbered task item (`1. [ ]`, `1) [ ]`) is one too, as are `*` and `+` ones. Other task items are
  not collected; ticked ones (`- [x]`) are done and not shown.
- The sidebar lists files only: there is no Open row. The items are in the Open pane.
- **The Open pane** (mockup board 5) lists the items in the window's inspector, at the right beside the
  editor and its comments pane, so both can be open at once. As in Xcode, the toolbar is divided over it:
  its button, with the set's count, is at the trailing edge, and the editor's buttons stay over the editor.
  View ▸ Show Open Items (⇧⌘O) opens it too. It is 272 points wide and can be dragged shut. It lists the whole set by tag
  until the reader turns on the "This file" filter, a toggle in a bar along the pane's bottom edge as in
  Xcode's navigators, with the count beside it ("1 of 4"): the items whose Folio link points at the file
  on screen. The bar is the Open tab's; References has no filter. A purple
  dot marks an item about an annotation of that file. A row is compact: the box, the words, then the file
  and line and the short address; clicking it opens the file with the item's words selected.
- Ticking an item reads its file again, checks the item is still on that line, and writes `[x]`
  through libfolio (the disk is the truth: an item that moved is not ticked, the list reads the
  file again instead). The count and the list follow the files without a reload.
- `folio items <file>… | --set <name> [--tag <tag>] [--json]` prints the same items for the agent.
  `--tag` takes a tag as `folio set tags` does (a `#` and case are ignored); one that is not an open
  tag is refused instead of matching nothing.
- An item with a Folio link to an annotation also shows on that annotation's card, under **Open**,
  with its box (ticking it there writes the file as in the list); a card not in focus counts them
  with the references ("1 reference · 1 open"). Only links to an annotation count, not links to a
  passage.
- An item whose Folio link is dead stays in the list, marked as the link is ("fix/logout isn't
  checked out any more"). Closing it is the reader's call.

### Waiting items and the agent

Folio does not talk to GitHub or GitLab. The agent, which has `gh` and `glab`, checks waiting
items when asked (or on a schedule): for each `#waiting` item with a pull or merge request URL, it
reads the thread, and when someone replied after the question it changes the tag to `#replied` and
adds a nested line with who replied, a one-line summary and the reply's link. The reader sees the
change at once (the file and the Open list are current) and ticks the item when the question is
settled. The skill (`.claude/skills/folio`) gets this convention, so it works the same from Claude
Code and over MCP.

## How it is built

Follows [where code goes](../architecture/app-layers.md). The engine (`sidecar.rs`, `edit.rs`, `accept.rs`,
`location.rs`) gains only the repo-and-branch lookup; links and items are desktop code.

### Rust

- `location.rs`: `repo_identity(root) -> { repo, branch }`, read from files only (no `git`
  process): a `.git` file's `gitdir:` leads to the worktree's `HEAD` and, through `commondir`, to
  the shared `config` and its `origin` URL. Unit tests for a checkout, a worktree, a detached
  `HEAD`, no remote, no repo.
- `set.rs`: a set gets `folders: Vec<SetFolder>` (`path`). A set file with folders is version 2,
  so an older Folio refuses it rather than saving it without its folders; one without stays 1.
  `scan_folder` lists a folder's markdown files in tree order; loading the set lists them again. `describe` groups by
  `repo_identity` instead of the root's folder name. `folio set add --folder`, `folio open --folder`.
- `wiki.rs` (new, desktop side): parsing `[[…]]` and `folio:` links and open items out of markdown,
  resolving a wiki name to a path, and the link's text for `folio link`. Values in, values out, unit
  tested. Through `ffi.rs` to the app; `folio link` and `folio items` (open items as JSON, for the
  agent) in `commands/`.

### App

- **The folder tree** belongs to the window controller beside the set's files (one owner, see
  [who owns what](../architecture/app-layers.md#who-owns-what)). It is walked once when the window opens, then followed from what
  the file system says changed (`FolderWatcher`, FSEvents down to single files; the rules for what a change means
  are `FolderWatch` in FolioKit, and which files and folders count is the walk's own rule, `set::listed` and
  `set::walked`, through `folio_set_listed`): a markdown file's change updates it, a folder that came, went or moved is walked
  again, and the rest (the files a build writes) is ignored. Walking costs what the folder holds, and a folder
  that is a whole checkout can be tens of thousands of folders of build output; following changes costs what
  changed. The set is still read twice a second, off the main thread, for its manifest and branches, with the
  folders' files as known (`folio_set_load_known`), and once a minute the folders are walked anyway, for anything
  the file system did not say ([decisions](../decisions.md#poll-files-instead-of-watching-them)). Changed and new files are worked out by
  comparing scans (a function in FolioKit with unit tests); "changed since the reader looked" by
  modification times against when the file was last shown.
- **Links and backlinks** come from parsing every wiki file of the set again when it changes;
  the result (who links to which annotation or passage) is a value the `AnnotationController`
  reads to fill the card's sections. Rendering links and chips is `PreviewBuilder`'s, with a new
  attribute key for a link's target.
- **Open items** are parsed the same way from every file of the set; ticking writes through
  `Document.writeFile` against what is on disk.
- **The sidebar** gets the Wiki section; `SidebarViewController` keeps drawing
  from the window controller's state.

## Tests

- **Unit** (Rust): `repo_identity`, set version 2 and folders, link and item parsing, wiki name
  resolution, link text.
- **Unit** (FolioKit): comparing two scans of a folder (added, removed, renamed, changed).
- **Self-test**: a set with a wiki folder; a file added, renamed and removed underneath shows in
  the sidebar within a second; the open file reloads; clicking a Folio link opens the file and
  focuses the annotation; a card lists the wiki file that links to it; an item ticked in the Open
  list is `[x]` on disk; a link to a branch no worktree is on is greyed out.
- **Pictures** (`FOLIO_SNAPSHOT`): the sidebar with a wiki, a card with references, the Open pane,
  light and dark. The PR gets the `pictures` label.

## Steps

1. A set backed by folders: `set.rs` folders and version 2, `--folder`, the folder's tree in the
   sidebar, kept current, the changed/new marks and the notice (`SidebarTree` in FolioKit).
   Self-test for files changing underneath (`SelfTest+Wiki.swift`). Not yet: Add Folder to Set… in
   the app, and `folio open --folder`.
2. Groups by repo and branch: `repo_identity` in `location.rs`, `describe` grouping by it, headings
   such as "payments-svc · fix/logout · worktree" (`SidebarTree.headings`, which also tells apart
   two clones on one branch by the end of their path), and the subtitle "also on …"
   (`SidebarTree.subtitle`). The set is read again twice a second, so a `git checkout` in a worktree
   changes its heading. Self-test: `worktreeScenario`.
3. Links:
   - `folio link` with repo, branch and path, `--passage`, `--markdown` (`link.rs`); the app follows
     `folio://annotation` and `folio://passage` links by repo, branch and path (`FolioLink`,
     `AppServer.open`), selects a passage, and says when a branch is gone or the file is not in it.
   - `[[wikilinks]]` (`WikiLinks`: finding them in text, naming the page by the end of its path, the
     shortest path winning), drawn by `PreviewBuilder` with the other links into Folio, dead ones grey
     (`linkState`, asked by the window, which knows what is open), and `PreviewView.refreshLinks`
     redrawing them when a page or a branch comes or goes. Self-tests in `wikiScenario` and
     `worktreeScenario`.
   - `[[name#heading]]` opens the page with the heading selected.
   - "Not found in …" for an annotation resolved or deleted or a passage edited away
     (`FolioLink.targetFound`, asked by `AppServer.deadReason`; `AppServer.refreshLinks` when a file or
     sidecar changes). Self-test in `backlinkScenario`.
4. Backlinks on cards: `WikiReferences` (the `folio://` links in a page, with the heading or line
   they are under and their words, found by `wiki::references` through `folio_references`, so a link
   in a fenced block counts for neither the app nor `folio refs`) and `FolioLink.points(to:)` in FolioKit; the set window reads
   each page (again when it changes), works out which annotations of the file on screen each link
   is to (`SetWindowController.computeBacklinks`), and the card draws the count or the list
   (`AnnotationCardView.references`). Self-test: `backlinkScenario`.
5. Open items:
   - Done: `wiki.rs` (parsing and ticking, with `folio_open_items` / `folio_tick_item` for the app),
     `folio items`, `OpenList` (grouping) in FolioKit, ticking.
     Self-test: `openItemsScenario`.
   - The Open pane (`OpenPaneView`, the split view's inspector, `SetWindowController.openPaneOn` and `openScope`;
     which items are about the file on screen is `OpenList.about` / `paneRows` in FolioKit). Self-test:
     `cardItemsScenario`.
   - Items on the cards of the annotations they link to (`AnnotationCardView.items`,
     `SetWindowController.computeCardItems`). Self-test: `cardItemsScenario`.
6. The skill's convention for waiting items: done (`.claude/skills/folio/SKILL.md`, "Open items").
7. `CLAUDE.md`, the README and the docs: done.
8. Between a document and the wiki:
   - Done: `folio://document` links (`folio link <file>`, `document_url` in `link.rs`), parsing
     Folio links and the pages' references in Rust (`wiki::FolioLink`, `wiki::references`,
     `FolioLink::points_to`, the same rule as `FolioLink.points(to:)` in the app), and
     `folio refs` (`commands/refs.rs`). Unit tests for parsing, matching and a set's pages.
   - Done: `folio refs --dead` and `folio relink` (`commands/refs.rs`; `wiki::resolve`,
     `dead_reason`, `moved_to`, the same rules as `FolioLink.resolve` and `targetFound`).
   - Done (app): `FolioLink.Target.document` and `PreviewBuilder` drawing it as a chip, followed
     by `AppServer.open` and greyed like the others (`targetFound` has nothing to lose);
     `FileReferences` in FolioKit (`collect`: the links of the pages to the file on screen, whatever
     they point at; `byPage`) with unit tests; `OpenPaneView`'s Open / References control
     (`SetWindowController.paneTab`, `fileReferences`, `computeFileReferences`, kept current when a
     page or the shown file changes). Self-test in `cardItemsScenario`, a picture of the References tab.
   - Not yet: a Copy Folio Link command in the app.

## Open questions

- [ ] Where to record when the agent last checked the waiting items ("checked by Claude 10 min ago" in mockup 3). It needs a place that is not the wiki's text; left out until there is one. #investigate
- [ ] Should the review groups also list, unasked, every file in the repo with open annotations (the sidecars are all under `<root>/.folio/`)? It would make "where is there something to answer" one look. #investigate
- [ ] Carrying a worktree's unresolved annotations to main before it is removed (`folio carry --from <worktree> --to main`, re-anchored by the engine). #investigate
- [ ] Registering `folio:` as a URL scheme, so a Folio link clicked in Obsidian opens Folio. #investigate

## Not in this change

- Editing in the preview (writing is in the source editor, as today).
- Search across the wiki, quick open, graph view, plugins, sync.
- Folio talking to GitHub or GitLab itself.
- Sidecars kept outside the worktree.
