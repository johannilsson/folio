# How the Swift code is written

The code in `macos/` follows Apple's [API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/), as most Swift code does. [Where code goes](app-layers.md) says which layer a piece belongs in.

## Tools

`verify.sh` runs both on a Mac, and fails on any report.

- **`swift format`**, which comes with Xcode, decides the layout: its defaults, with 4 spaces and lines up to 120 characters (`macos/.swift-format`). To format, in `macos/`: `swift format -i --recursive Sources Tests Package.swift scripts`.
- **SwiftLint** checks its default rules, a few common opt-in ones, and [where code goes](app-layers.md#what-is-checked) (`macos/.swiftlint.yml`). `scripts/swiftlint.sh` runs it, with the version pinned there.

To silence a rule on one line, write `// swiftlint:disable:next <rule>` with the reason in a comment above it.

## Conventions

- **Names read as a phrase where they are used**: `offset(of: table)`, `isBlank(at: index)`. A `Bool` reads as a statement (`isCollapsed`), and a method that changes something is a verb.
- **`struct` and `enum` for values, `final class` for views, controllers and what has an identity.**
- **An enum for a fixed set of kinds**, with associated values for what only one kind has, not a string or several optionals (`Document.Event`, `SidebarViewController.Row`).
- **A small struct instead of a tuple** of three or more values.
- **`guard` for what has to hold**, so the function goes on without nesting.
- **No `!`** outside the self-test: use `guard let` or `??`, and `try #require` in tests. An outlet that a controller makes while it sets itself up may be implicitly unwrapped.
- **`Codable` for JSON.** `Rust.swift` decodes what libfolio returns, and an edit is a `SidecarEdit`.
- **`private` unless something else needs it**, and `fileprivate` only where another type in the file does.
- **`self.` only where the compiler asks for it**, and `[weak self]` in a closure that is kept.
- **`async` only where something is awaited.** UI code is on the main actor.
- **`// MARK:` between the parts of a long file**, and an extension for a protocol where that reads better.
- **`///` on what other files use**, unless the name says it all. A comment inside a function says why.
