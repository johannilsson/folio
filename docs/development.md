# Development

## Build

```bash
# Frontend: the diagram page the app loads
cd frontend && pnpm install && pnpm build

# Rust CLI
cargo build

# macOS app: needs the frontend build (the app reads frontend/dist) and a *release* libfolio.a (the app links it).
cargo build --release && swift build --package-path macos
macos/scripts/bundle.sh   # -> macos/build/Folio.app (ad-hoc signed)
```

To run the app without bundling it:

```bash
swift run --package-path macos Folio notes.md
```

`FOLIO_SIGN_IDENTITY` selects a signing identity other than ad hoc. `folio open notes.md` starts the installed app; `FOLIO_APP=<path to .app>` points it at an uninstalled build.

**A stale `libfolio.a`** shows up only as a bare "linker command failed" from `swift build`. Run `cargo build --release` again.

`git blame` passes over the commits listed in `.git-blame-ignore-revs` (only formatting) on GitHub. For the same locally, run `git config blame.ignoreRevsFile .git-blame-ignore-revs` once in your checkout.

## Tests

```bash
cargo test                                               # Rust unit tests (anchoring, strip_markdown, sets, wiki, MCP)
cargo fmt --check && cargo clippy --all-targets -- -D warnings   # format and lints, as verify.sh runs them
scripts/swiftlint.sh                                     # the Swift lints; the first run downloads SwiftLint
swift test --package-path macos                          # FolioKit's unit tests, no desktop session needed
macos/.build/debug/Folio --self-test macos/selftest.md   # the real app against throwaway copies and the real CLI; needs a desktop session
./scripts/verify.sh                                      # everything; --skip-macos leaves the app out
./scripts/verify.sh --changed                            # only what the files changed since origin/main can affect
macos/.build/debug/Folio --self-test macos/selftest.md --only wiki,sets   # only some areas of the self-test
```

### Running less

- **`--only <areas>`** runs the checks that open the first window, then only the named areas of the self-test: `preview`, `source`, `scrolling`, `annotations`, `inline`, `find`, `windows`, `sets`, `wiki`, `items`, `welcome`. Without it every area runs. An unknown name exits with the list.
- **`verify.sh --changed [<base>]`** looks at `git diff` against `<base>` (default `origin/main`) and picks the steps, and the self-test areas. The map is the `case` in the script; several files add up. Some examples:

  | Changed | Runs |
  |---|---|
  | docs only | the token check |
  | FolioKit | the unit tests; the app is built, without the self-test |
  | a file of the app that one part owns (`Preview/`, `Source/`, `Settings/`, the sidebar, …) | the self-test areas that use it, no unit tests |
  | a file every window uses (`FolioWindowController`, `Workspace`, `Document`, …) | the whole self-test, no unit tests |
  | `mcp.rs`, `set.rs`, `wiki.rs`, `skill.rs` and most commands | Rust, the unit tests and the areas that use it |
  | the rest of the engine, `verify.sh`, CI, and any file the map does not name | everything |

  A run with the self-test also builds the frontend: the app reads the diagram page from `frontend/dist`. A base it cannot find runs everything. When you add a file to the app, or make an area check something new, update the map.
- **CI** runs on Linux only for a push. macOS and Windows runners are limited, so they start when you ask for them, once Linux has passed:

  | Job | Runs when | Does |
  |---|---|---|
  | `linux` | always | tokens, the frontend, Rust format, build and tests, and the Rust lints for all three systems |
  | `macos` | CI is run by hand, or the `pictures` label is added (pictures only) | Rust tests, Swift format and lints, the app and its tests, with the `frontend/dist` that `linux` built |
  | `windows` | CI is run by hand | Rust tests and the DLL |

  To run CI by hand: Actions ▸ CI ▸ Run workflow, and pick the branch, or `gh workflow run ci.yml --ref <branch>`. It runs every check on all three systems. Nothing else checks the Swift code or the app in CI, so for a change to the app run `./scripts/verify.sh` on a Mac, or CI by hand, before merging.

  A pull request uses `--changed`; on `main` Linux does all of its checks. A new push to a pull request cancels the run before it. Adding the `pictures` label only builds the app and takes the pictures.
- **`verify.sh --system-only`** is what `macos` and `windows` run: it leaves out what gives the same answer on Linux.
- **An area does not rely on the ones before it.** The first window's areas run in order on one document, so `scrolling`, `annotations`, `inline` and `find` begin with `startOver()`, which puts the document, the pane and the mode in a known state. A new area on the first window does the same. An area that fails alone and passes in the full run is a bug in the self-test.
- **Wait with `until`,** which looks every 20 ms, not with a fixed sleep. A sleep is only for checking that something does *not* happen.

Which kind of test a rule gets depends on its layer ([where code goes](architecture/app-layers.md#tests)):

- **A logic or layout rule** gets a unit test in `macos/Tests/FolioKitTests/`. A suite that builds styled text (`PreviewBuilder`, `MarkdownHighlighter`, `NSFont`) is `@MainActor`, as in the app: tests run in parallel, and the system's monospaced font once came back nil in CI, most likely because several threads asked for fonts at once.
- **Wiring** gets a self-test check: windows, focus, files changing underneath, the CLI and MCP against the live app.

Add a test for new behaviour instead of writing a throwaway script.

### The self-test

`macos/Sources/Folio/SelfTest/`: `SelfTest.swift` has the run order and the helpers, and the `SelfTest+<area>.swift` extensions hold the checks. It works on throwaway copies:

- it types in the source, undoes, and copies and pastes through the Edit menu;
- it annotates with the CLI and accepts in both modes (the source editor included: typing, formatting, marks, undo, Find, drag-scroll);
- it replaces the file from outside and opens a second window;
- it starts the app's binary with `--mcp` and talks to it over its pipes, as Claude Desktop does (`SelfTest+MCP.swift`).

`FOLIO_CLI` points it at a different `folio` binary. It exits 0 when every check passes.

The self-test runs as the real app, so it reads the same user defaults as your copy of Folio. A choice you made in the app, such as View ▸ Comments Inline, changes what the checks see. The self-test turns Comments Inline off and the text to its actual size at the start, as on a fresh machine, and puts your choices back at the end. A new setting that changes what the checks see needs the same treatment in `SelfTest.run()`.

## Look at the result

Passing tests have not been enough here:

- Source-mode typing "worked" while the editor was hidden.
- A sidebar refresh bounced the page to the first file, with every check green.

For UI changes, assert what is visible, and look at a picture of the result. The preview and the source are both text views, so there is no DOM to assert on: check the text view's state and look at the pictures.

- **Pictures.** `FOLIO_SNAPSHOT=<base>` makes the self-test save pictures of the whole window: `<base>-cards.png`, `-menu.png`, `-floater.png`, `-form.png`, and more for newer features (`-inline-preview.png`, …).
- **The `pictures` label.** CI takes the pictures when the `pictures` label is added to a pull request, and shows them on the PR: those of the self-test areas the change can affect (all of them for FolioKit), and always the cards, the Comment button, the form and the open card. The label does not change which checks run. Add the label when a change touches what the app looks like. A later push does not take them again: remove the label and add it back.
- **Run `./scripts/verify.sh`** after UI changes, to confirm them in the real app.

## README screenshot

`docs/images/screenshot.png` (and `screenshot-dark.png`, for dark mode) show the `natural-wine` set from `examples/natural-wine/`.

- `scripts/readme-screenshot.sh` retakes the light one from a clean copy of the set.
- `scripts/readme-screenshot.sh --dark docs/images/screenshot-dark.png` retakes the dark one.
- The app photographs itself: `Folio --set <name> --screenshot <png> [--appearance light|dark]`. `-Theme sepia` (any id under `theme` in `design/tokens.json`) photographs it in another theme.

## Design tokens

Edit `design/tokens.json` and run `node scripts/tokens.mjs`. Never edit the generated `Tokens.swift` or `tokens.ts`. See [the overview](architecture/overview.md#design-tokens-designtokensjson).
