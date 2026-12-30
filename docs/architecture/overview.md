# Architecture overview

Folio is a local markdown editor and annotation review tool for macOS. The app (`macos/`) is native Swift: the preview and the source editor are `NSTextView`s. `frontend/` is a small Vite page (mermaid and lowlight) that a hidden web view loads, where the native preview gets its diagrams and code colours. The Rust crate is the CLI and the engine (anchoring, accept, sets) that the app links as a static library. Agents write annotations to a `.folio` sidecar file with the CLI; humans review them in the app. There is no browser or server mode ([decisions](../decisions.md#no-browser-or-server-mode)).

**Core constraint:** the markdown source file is always clean. Annotations live only in the `.folio` sidecar ([format](../reference/sidecar-format.md)), never in the `.md` file.

## The pieces

Everything that reads or writes annotations goes through the one Rust library. The markdown file and its sidecar on disk are the only shared state: the app polls them, so it sees an agent's writes within a third of a second.

```mermaid
flowchart LR
    agent["Agent with the skill"] -->|"folio annotate, accept, …"| cli["folio CLI<br/>main.rs, commands/"]
    client["MCP client<br/>Claude Desktop, Codex, …"] <-->|"MCP over stdio"| mcp["Folio --mcp<br/>mcp.rs"]
    app["Folio.app<br/>macos/"]

    subgraph lib["folio library: libfolio.a for the app"]
        engine["Engine<br/>sidecar · edit · accept · changes · location · file"]
    end

    cli --> engine
    mcp --> engine
    app -->|"C API, ffi.rs"| engine
    engine <-->|"read, write"| files[("doc.md<br/>.folio/doc.md.folio")]
    app -.->|"polls every 0.3 s"| files
    mcp <-->|"app.sock: state, reveal"| app
    app -->|"hidden web view"| page["Diagram page<br/>frontend/dist"]
```

The app's side is on its own pages: [the macOS app](macos-app.md), [where code goes](app-layers.md), [the preview](preview.md), [the annotation UI](annotation-ui.md).

## Rust (`src/`)

`main.rs` is the CLI entry point (clap). The modules below live in the `folio` library (`lib.rs`), which the binary and the macOS app both use. `cargo build` does not touch the frontend. How the code is written, and its lints: [rust-style](rust-style.md).

Who uses whom. Arrows only point into the engine, never out of it. `tests/architecture.rs` checks that, and the arrows between the desktop modules: a new one is a change there and here. The arrows inside the engine are not checked.

```mermaid
flowchart TB
    subgraph desktop["Desktop"]
        ffi["ffi.rs<br/>C API for the app"]
        mcp["mcp.rs"]
        live["live.rs<br/>app socket"]
        commands["commands/<br/>CLI subcommands"]
        set["set.rs"]
        wiki["wiki.rs"]
        skill["skill.rs"]
    end

    subgraph engine["Engine: uses only itself"]
        accept["accept.rs"]
        file["file.rs"]
        edit["edit.rs"]
        changes["changes.rs"]
        sidecar["sidecar.rs<br/>types, anchoring"]
        location["location.rs<br/>sidecar paths, repo identity"]
    end

    ffi --> mcp & live & set & wiki & skill
    mcp --> commands & live & set
    live & skill --> set
    commands --> set & wiki
    set --> wiki
    desktop --> engine
    accept & edit & changes --> sidecar
    sidecar & location --> file
```

### The engine

`sidecar.rs`, `edit.rs`, `accept.rs`, `changes.rs`, `location.rs` and `file.rs` use only each other: no CLI, MCP, sets, config folder or launching processes, so the engine could serve another app (a mobile one, say). `tests/architecture.rs` checks this.

- `sidecar.rs`: the Annotation and Sidecar types and the [anchoring](../reference/sidecar-format.md#anchoring) algorithm. It also says whether a new annotation from outside the app may be added (`Sidecar::add_checked`: the fields its kind needs, and exactly one place), so the CLI and MCP refuse the same ones and only word why.
- `edit.rs`: the editor's actions on a sidecar (resolve, add comment, reply, edit comment, restore for undo). They are applied to what is on disk so an agent's concurrent writes survive. A comment or reply with no text is refused here, so every entry point gets the same rule. The app's `AnnotationStore` calls it through `folio_edit`.
- `accept.rs`: accepting: anchoring, reverse-order patch application, marking resolved (`folio accept` and `folio_accept`). A `replace` or `insert` without its `replacement` is refused: taken as empty, it would delete the target. So is an edit that fits [more than one place](../reference/sidecar-format.md#more-than-one-place).
- `changes.rs`: what changed since a time (new annotations, replies, resolutions; optional `exclude_author`), from the timestamps the sidecar holds (`folio changes` and the MCP tool `annotations_since`). The times are compared as text, so a `since` that is not a UTC time (`2026-01-01T10:00:00Z`, or a bare date) is refused rather than misread. So is a file that is not there: a mistyped path would otherwise report no changes on every poll.
- `location.rs`:
  - `folio_path`: the sidecar is `<git root, else the file's folder>/.folio/<path relative to root>.folio`, wherever the command runs (`detect_root`, `folio_path_in`). The CLI, sets, MCP and the app use the same rule.
  - `repo_identity`: the repo (origin's last path segment, else the main checkout's folder) and branch of a root, read from `.git` without running `git`. It names a worktree by its repo and branch, never by its folder.
- `file.rs`: reading a file with its path in the error, replacing one whole through a temporary file and a rename (sidecars, sets, wiki pages, other tools' configs), and a file's name as text.

### The desktop around it

- `ffi.rs`: the C API over anchoring, accept, editor actions, sidecar paths and sets (strings in, JSON out). The macOS app links it as a static library (`macos/Sources/CFolio/include/folio.h`).
- `set.rs`: named multi-file [sets](../guides/sets.md) (`~/.config/folio/sets/<name>.json`), explicit roots, and how a set file is shown.
  - The open-item tags a set lists, each with a label and a colour (`tags`, seeded with `wiki::default_tags` for a new set; `folio set tags`).
  - A set can also hold folders (the [wiki](../features/wiki-mode.md)), whose markdown files are listed again each time the set is loaded. A set with folders is version 2.
- `wiki.rs` (desktop side, not the engine):
  - open items: the task items tagged `#investigate`, `#waiting` or `#replied` (with their address, `folio://` link and nested answer), and ticking one;
  - the `folio://` links in a page (`references`) and whether one points at a file (`FolioLink::points_to`);
  - `resolve`, `dead_reason`, `moved_to`: why a link does not work among a set's files.

  `folio items`, `folio refs` (`--dead`), `folio relink` and the C API (`folio_open_items`, `folio_tick_item`, `folio_references`, `folio_parse_link`) use it.
- `commands/`: the CLI subcommands, thin over the engine. What a command prints for a person, its own errors and file names included, goes through `printable` or `printable_line` (`mod.rs`), so that a file cannot send escape sequences to the terminal; `tests/terminal.rs` runs the commands to check it. `folio render`, whose output is the document's text itself, and JSON do not. The engine keeps the text as written, as anchoring searches for it.
  - `set.rs`: `folio set add / rm / list` (`--folder` for a folder).
  - `link.rs`: `folio link`, as a `folio://` link naming repo, branch and path. It links an annotation, a passage (with `--passage`) or, with neither, the document.
  - `items.rs`: `folio items`.
  - `status.rs`: `folio status`, the review state of files or a set reported to the terminal as `OSC 7501` records ([the guide](../guides/agent-review.md#review-state-on-the-terminal-tab)). A pure `Watch` decides each report; the command only polls and writes.
  - `refs.rs`: `folio refs` and `folio relink`: the pages of a set that link to a file, the links that no longer work, and repairing a gone branch.
  - `open.rs`: `folio open <file>` / `--set <name>`, which launches the macOS app.
- `mcp.rs`: the MCP server (JSON-RPC over stdio) that the app's binary becomes with `Folio --mcp`. See [MCP](../mcp.md).
- `skill.rs`: the agent skill that ships in the binary, and where each agent keeps skills. See [the agent skill](macos-app.md#agent-skill).
- `live.rs`: the Unix socket (`<config>/app.sock`) between the MCP server and the running app. libfolio serves it and calls back into Swift (`AppServer.swift`). See [the app socket](../mcp.md#the-app-socket).
- `testing.rs` (tests only): throwaway folders, documents, checkouts and the config folder, for the unit tests of every module.

## Frontend (`frontend/src/`)

Only the page a hidden web view loads (`diagram.html`). There is no editor in it.

- `diagram.ts`: `window.__folioMermaid` draws a diagram (the app photographs it), and `window.__folioHighlight` gives the highlight.js scopes of a block of code.
- `mermaid-config.ts`: how mermaid is drawn, in the theme's colours (`tokens.ts`, generated). The app passes the theme's id; one the page does not know is drawn as Folio's.

## Design tokens (`design/tokens.json`)

Folio's own colours in the W3C design tokens format, which Figma and Claude Design can import. `node scripts/tokens.mjs` generates `macos/Sources/FolioKit/Tokens.swift` and `frontend/src/tokens.ts` from it.

- `color` holds what is the same in every theme (the avatars).
- `theme` holds the themes the reader picks from in Folio ▸ Settings… (Folio, Sepia, Solarized, Nord): the text background, cards, floating pieces, diagrams and code, each for light and dark. The first is the default.
  - Every theme has the tokens of the first, in its order: they are the fields of `Theme` (`FolioKit/Theme.swift`, hand-written), and the script refuses a theme that differs. A new token is a new field there too.
  - Chrome and the text itself follow the system in every theme.
  - The colours of what is marked in the text are tokens too (`AnnotationStyle.added`, `removed`, `comment`, read with `AppConfig.color`), so that each theme has them for light and dark, with text at 4.5:1:
    - `diff.added` and `diff.removed` are the green and red of what changed in the file since the last commit, and of a suggestion, which takes words out in red and puts words in in green. They are the bars beside the text (a bar is 2 px at half strength, `AnnotationStyle.bar`) and the words of an open change. A line that was reworded has no colour of its own: its bar is the label colour, so that only what is new is green and a file with many edits has no stripe of orange.
    - A suggestion is lines, not blocks: struck words get a 2 px strike in red, the words it would put in are green and slightly heavier, an insert is underlined too, a delete is struck and underlined. Only the one in focus gets a tint. A tint in the accent is the selection (`AnnotationStyle.selection`) and the comment form's band.
    - `comment` is comments and highlights, which keep a tint, in a purple per theme (a pinker violet in Folio's, to be apart from its purple accent).
- Edit the JSON, never the generated files. `verify.sh` fails when they are out of date.
- System colours are listed under `system` as samples for design tools only: the app uses them by name.
