# How the Rust code is written

The style of the crate in `src/`: what the compiler and clippy check, and the rules they cannot check. [The overview](overview.md#rust-src) says what each module is for.

## Checked by the tools

- **Lints** are in `[lints]` in `Cargo.toml`: clippy's whole pedantic group, docs on everything public, `Debug` on every public type, and no `unsafe` outside `ffi.rs`. `verify.sh` runs clippy with `-D warnings`.
- **Formatting** is `cargo fmt`, with lines up to 140 characters (`rustfmt.toml`). `verify.sh` checks it.
- **The toolchain** is pinned in `rust-toolchain.toml`, so a new clippy does not turn an unchanged tree red. Bump it deliberately: change the line and fix what the new clippy reports.
- **To silence a lint on one item**, use `#[expect(clippy::…, reason = "…")]`, not `#[allow]`. A lint allowed for the whole crate goes in `[lints]`, with a comment saying why.
- **CI lints for Linux, macOS and Windows**, all from Linux. Code behind `#[cfg(unix)]` or `#[cfg(windows)]` is only linted for a target that compiles it. To lint for the others from your system: `rustup target add x86_64-pc-windows-gnu aarch64-apple-darwin`; `verify.sh` then lints for each one installed.

## For you to check

- **Types hold only what can be true.** When some fields apply to only some kinds, use an enum with a variant per kind (`Edit`, `LinkTarget`), not fields that other kinds leave empty or fill with a default. The exception is `Annotation`, which has the fields of the [sidecar format](../reference/sidecar-format.md) as the file has them: people and agents write it by hand, so what a kind needs is checked where it is used.
- **A flag with two meanings is a two-variant enum**, not a `bool` argument. Where a `bool` comes from outside (a command-line flag, the C API), it becomes the enum there. A state is an enum (`skill::State`), not `0`/`1`/`2`.
- **Name what a struct field or type alias holds.** Use a small struct, not a positional tuple such as `(usize, usize, String)`. A plain range `(start, end)` is fine.
- **Write each rule once.** Logic that appears twice becomes a function both places call, tests included: what they share is in `testing.rs`.
- **Unwrap what earlier code guarantees with `expect("why it holds")`.** Never use `unwrap_or_default()` or another fallback for it: that gives a wrong answer in silence. A file, an argument or a message is never a guarantee: return an error for it. The app links this library, and a panic that reaches the C API ends the app.
- **No pointer arithmetic to find offsets.** Keep track of them while splitting.
- **A closure passed to `map` computes a value** and does not change outer variables. Use a loop or a fold for that.
- **Identical impls that differ only in their type** come from a `macro_rules!` or default methods, not copies.
