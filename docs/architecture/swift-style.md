# How the Swift code is written

The style of the app and its tests in `macos/`: what the tools check, and the rules they cannot check. [Where Swift code goes](app-layers.md) says which layer a piece belongs in. The same page for the Rust code is [rust-style](rust-style.md).

## Checked by the tools

`verify.sh` runs all of these on a Mac, and fails on any report.

- **Formatting** is `swift format`, which comes with Xcode, with lines up to 140 characters (`macos/.swift-format`). To format: `swift format -i --parallel --recursive macos/Sources macos/Tests macos/Package.swift macos/scripts`.
- **Lints** are SwiftLint's, all of its rules except those listed in `macos/.swiftlint.yml` with the reason each is off. `scripts/swiftlint.sh` runs it, on Linux too.
- **The compiler's warnings** are errors in `verify.sh` (`FOLIO_WARNINGS_AS_ERRORS`, read in `macos/Package.swift`), not in the build you make while you work.
- **SwiftLint's version** is pinned in `scripts/swiftlint.sh`, which downloads it into `target/`. Bump it deliberately: a new version turns on its new rules. The compiler and `swift format` follow Xcode's version, so a new Xcode can report something new.
- **To silence a rule on one line**, write `// swiftlint:disable:next <rule>` with the reason in a comment above it. A rule that does not suit the code at all goes in `disabled_rules`, with the reason.
- **The self-test** may unwrap with `!` and has long functions (`macos/Sources/Folio/SelfTest/.swiftlint.yml`): it runs on files it wrote itself, and a check that crashes has failed.
- **`Tokens.swift`** is generated: it is formatted by `scripts/tokens.mjs` and not linted.

## For you to check

- **Name what a value holds.** Three or more values together are a small struct (`Palette.LineRow`, `CardLayout.Inline`), next to the one function that returns it. A tuple of two with labels is fine.
- **A string that names a kind is an enum** (`Document.Event`, `PreviewBlock`), and so is a flag with two meanings. Where the string comes from outside (an attribute, JSON), it becomes the enum there.
- **An optional says "there is none"**, and nothing else. When `nil` would mean a third state of a `Bool`, or some fields apply to only some kinds, use an enum with a case per kind (`SidebarViewController.Row`).
- **What goes to and from libfolio has a type.** `Rust.swift` encodes and decodes it with `Codable`, and an edit is a `SidecarEdit`. `[String: Any]` is for two things only: a whole annotation kept to be put back, as the sidecar may hold fields this app does not know, and what `AppServer` answers agents, which nothing in the app reads.
- **Unwrap with `guard let`, and say what happens without.** In a test, use `try #require`. What only a mistake in the code can break stops the app with a reason (`NSRegularExpression(constant:)`), not with a quiet fallback.
- **Write each rule once.** Text ranges are counted in UTF-16, as AppKit counts them: `fullRange`, `isBlank(at:)`, `trimmingBlanks` and the rest are in `TextRanges.swift`. Change a paragraph style with `style.with { … }`.
- **A long function is split where its comments already divide it**, into functions named after those parts (`AnnotationCardView.rebuild`, one function per menu in `AppDelegate`).
- **`async` only where something is awaited**, and a `Task` only to start something that is. An `NSImage` does not cross to another thread: send its `Data`.
- **`self.` only where the compiler asks for it**, `Self` for the type's own name, and a key path for a closure that only reads a property.
- **A comment says why**, or what a name cannot. `///` is for declarations; inside a function, use `//`.
