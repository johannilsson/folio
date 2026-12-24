# Where code goes

Where a new piece of the app belongs, who owns its state, and how it is tested. How the code itself is written is in [swift-style](swift-style.md).

The [drift reviews](../drift-reviews/README.md) kept finding the same three things, and this page is meant to prevent them:

- **a rule written twice**: in Swift and Rust, in the preview and the source, or in the CLI and MCP;
- **state with no owner**, kept in step by hand between two views or spread over a controller;
- **a rule only the self-test can check**, because it is in a view.

## The layers

Each layer calls only the ones below it.

```mermaid
flowchart TB
    subgraph ui["App · AppKit, macos/Sources/Folio"]
        windows["Windows<br/>AppDelegate, window controllers, sidebar, Open pane, Settings"]
        controller["AnnotationController"]
        subgraph surfaces["Surfaces: do not know each other"]
            direction LR
            preview["Preview/"]
            source["Source/"]
        end
        shared["Annotations/<br/>cards, and what both surfaces share"]
        stores["Workspace, AnnotationStore"]
        document["Document"]
    end

    kit["FolioKit · the app's rules, and the state they work on"]
    rust["libfolio · Rust, src/<br/>what the CLI, MCP and the app must agree on"]

    windows --> controller --> surfaces --> shared
    windows & controller --> stores --> document
    surfaces --> document
    ui --> kit
    kit -->|"only through Rust.swift"| rust
```

- **libfolio** (Rust) decides what is true of a file, a sidecar, a set or a link. Its own layers are in [the overview](overview.md#rust-src).
- **FolioKit** (Swift) decides what the app does with that: what is shown, in what order, where, and what a command does next. It works on the values it is given: no views, files, clocks or threads.
- **The app** (AppKit) turns events into calls on the logic, and the results into frames and attributes. It applies decisions; it does not make them.

One arrow goes up: `AnnotationController` has its window as `owner`, to ask for the mode and what the set says about an annotation. The cards and the surfaces do not.

## Where does it go?

Take the first line that fits.

| What you are adding | Where | Example |
|---|---|---|
| A rule about markdown, annotations, sets, `folio://` links or open items, or anything the CLI or MCP also answers | Rust, called through `Rust.swift` | anchoring, `tick_item` |
| A check that input is valid (an empty comment, say) | The engine function every entry point calls, not the button, the command or the MCP tool | `edit.rs` refuses a blank reply |
| A rule of the app that you can say in a sentence | A FolioKit function | `CardLayout.stack`: a card is pushed down when it would overlap |
| State with rules (what is open, what comes next, what has finished) | A FolioKit `struct` with `mutating` functions. Its [owner](#who-owns-what) keeps one in a `private var` | `NavigationHistory` |
| A rule about time | The same, with the time passed in | `CardMotion.arrival(_:)` |
| AppKit code that the preview and the source both need | `Annotations/`, without knowing which one is asking | `TextSurface`, `MarkPainter` |
| What differs between the preview and the source | A member of `AnnotationSurface`, so the caller does not ask which mode it is | `flush()` |
| Reading or writing a file | `Document` for a markdown file and its sidecar, `Workspace` for a set | |
| Drawing, layout, events | The view | |

**A feature for both modes** is written once: the rules and the state in FolioKit, one owner for the state, and in each surface only how it finds a place in its text and draws there. If you are copying a function from `PreviewView` to `SourceEditorView`, or adding another `mode == .source`, it belongs in one of the lines above.

**State does not have to stay in a controller because it changes.** A FolioKit struct holds it and says what each event does to it; the controller sends the events and shows the result. Moving only the functions out leaves the state in two places.

## Who owns what

Everything has one owner. Others are given it or ask for it, and do not keep a copy to update.

| State | Owner |
|---|---|
| The markdown file and its sidecar | The disk. `Document` reads, writes and polls them |
| The annotations of a file, and undoing an action on them | `AnnotationStore` |
| The files of a set or a window, and the set's tags | `Workspace` |
| Preview or source, and whether the comments pane is open | `EditorWindowController` |
| The file on screen, back and forward, open items and backlinks | `SetWindowController` |
| Focus, collapsed cards, the selection being commented on | `AnnotationController` |
| Which changes are open, and the committed text they are compared with | One per window ([not yet](#not-there-yet)) |
| The text being typed, until it is saved | `SourceEditorView` |
| What the reader chose in Settings and View | `AppConfig` (user defaults) |

- **The disk is the truth.** Changes are read, modified and written through libfolio, so an agent's writes at the same time survive. Nothing in Swift assumes its copy in memory is current.
- **An owner reports a change through a closure** it was given (`onChange`), not a posted notification.
- **Dependencies are passed in.** `AppConfig`, `RecentFiles` and `AppServer` are the edges of the process; add no others.
- **A protocol only for two real implementations**, as `AnnotationSurface` has. To test a rule, move it to FolioKit instead of mocking what is around it.
- **UI code is on the main actor.** Move work off it only when it is measured to be slow (diagrams, very large files).

## Tests

A rule is tested in the layer it is in, which is faster and fails closer to the cause:

- **Rust**: `cargo test`.
- **FolioKit**: `swift test`. If a rule can only be checked by opening a window, it is in the wrong layer.
- **Wiring** (focus, windows, files changing underneath, the CLI and MCP against the live app): the self-test, and only this. See [development](../development.md#tests).

## What is checked

`verify.sh` fails on these. The message says where to put the code instead.

| Rule | Check |
|---|---|
| Only `Rust.swift` calls libfolio | `bridge_import` |
| FolioKit has no views or windows | `foliokit_views` |
| FolioKit has no files, settings, processes, timers, threads or current time, and nothing tied to the main actor | `foliokit_effects` |
| The preview and the source do not know each other, and what they share knows neither | `preview_uses_source`, `source_uses_preview`, `surface_uses_other_surface` |
| Cards and surfaces do not know the window, the workspace or the store | `view_uses_window` |
| JSON is decoded into types | `json_dictionary` |
| No shared instances or posted notifications | `shared_instance`, `posted_notification` |
| No Swift file over 1,500 lines | `file_length`: a limit on growth, to be lowered as the largest are split |
| Which Rust module may use which, and an engine that launches nothing and reads no environment variables | `tests/architecture.rs` |

The Swift ones are in `macos/.swiftlint.yml`. When a rule is wrong for one line, silence it there with the reason ([how](swift-style.md#tools)). When it is wrong in general, change it here and there together.

No tool sees a rule written twice, or state with two owners. Look for those in review, with the two tables above.

## Not there yet

Older code that does not follow this page. Do not copy it; when you change it, move it closer.

| What | Issue |
|---|---|
| Which changes are open, the committed text and their rules are kept by both surfaces | [#207](https://github.com/johannilsson/folio/issues/207) |
| The motion of the cards, and when an annotation has lost its place, are a dozen collections in `AnnotationController` | [#196](https://github.com/johannilsson/folio/issues/196), [#197](https://github.com/johannilsson/folio/issues/197) |
| The room for inline cards is kept by each surface and shifted by hand | [#136](https://github.com/johannilsson/folio/issues/136) |
| Resolving a `folio://` link, and why one is dead, is in Swift too | [#133](https://github.com/johannilsson/folio/issues/133) |
| Which files a set folder lists is in `FolderWatch` too | [#198](https://github.com/johannilsson/folio/issues/198) |
| MCP's `annotate` does not share the CLI's path | [#135](https://github.com/johannilsson/folio/issues/135) |
| A set with a custom root has another sidecar in the app than in the CLI and MCP | [#134](https://github.com/johannilsson/folio/issues/134) |
| The self-test checks rules, not only wiring | [#137](https://github.com/johannilsson/folio/issues/137) |
