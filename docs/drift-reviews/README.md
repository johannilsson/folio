# Drift reviews

A weekly review of design drift and maintainability in Folio. Each run adds a dated file to this folder (`YYYY-MM-DD.md`) and one new row to this table. Each run arrives as a pull request labelled `drift-review` with a short summary in its description.

| Date | Trend | Top finding | Opened | Closed |
|---|---|---|---|---|
| [2026-10-18](2026-10-18.md) | Baseline: stable | The page saves the whole sidecar from its own copy, which can drop an agent's concurrent writes | [#22](https://github.com/johannilsson/folio/issues/22), [#23](https://github.com/johannilsson/folio/issues/23) | none |
| [2026-10-19](2026-10-19.md) | Stable | The page saves the whole sidecar from its own copy, which can drop an agent's concurrent writes | none | none |
| [2026-10-26](2026-10-26.md) | Improving | A set with a custom `--root` is read from a different sidecar by the app and by the CLI and MCP tools | [#86](https://github.com/johannilsson/folio/issues/86) | [#22](https://github.com/johannilsson/folio/issues/22) |
| [2026-11-02](2026-11-02.md) | Improving | A set with a custom `--root` is read from a different sidecar by the app and by the CLI and MCP tools | [#107](https://github.com/johannilsson/folio/issues/107) | none |
| [2026-11-09](2026-11-09.md) | Stable | A set with a custom `--root` is read from a different sidecar by the app and by the CLI and MCP tools | none | none |
| [2026-11-16](2026-11-16.md) | Worsening | `folio://` links are parsed, resolved and checked twice, in Rust and in Swift, and the two already differ | [#131](https://github.com/johannilsson/folio/issues/131), [#133](https://github.com/johannilsson/folio/issues/133)–[#137](https://github.com/johannilsson/folio/issues/137) | none |
| [2026-11-23](2026-11-23.md) | Improving | The rest of the `folio://` link rules (parsing, resolution, dead-link reasons) are still written in both Rust and Swift | [#148](https://github.com/johannilsson/folio/issues/148) | none |
| [2026-11-30](2026-11-30.md) | Stable | The `folio://` resolution and dead-link rules are still written in both Rust and Swift | [#164](https://github.com/johannilsson/folio/issues/164) | [#148](https://github.com/johannilsson/folio/issues/148) |
| [2026-12-07](2026-12-07.md) | Stable | The `folio://` resolution and dead-link rules are still written in both Rust and Swift | [#177](https://github.com/johannilsson/folio/issues/177) | none |
| [2026-12-14](2026-12-14.md) | Worsening | The `folio://` resolution and dead-link rules are still written in both Rust and Swift; new: card motion state and the lost-place rule live in `AnnotationController` | [#196](https://github.com/johannilsson/folio/issues/196)–[#198](https://github.com/johannilsson/folio/issues/198) | none |
| [2026-12-21](2026-12-21.md) | Worsening | Change review (open runs, the committed text and their rules) is written twice, in `PreviewView` and `SourceEditorView` | [#207](https://github.com/johannilsson/folio/issues/207) | none |
| [2026-12-28](2026-12-28.md) | Improving | The CLI and MCP each put together the same checks and answers about annotations, and each new rule is written twice | [#232](https://github.com/johannilsson/folio/issues/232), [#233](https://github.com/johannilsson/folio/issues/233) | none |

## How to read a review

- Each review ranks at most 5 findings, and each finding says whether it is **small** or **needs design**.
- Each small finding gets a `refactor-candidate` issue. Findings that need design stay on the review page.
- A finding that comes back in another place means the architecture is unclear, not only the code. Fix [where code goes](../architecture/app-layers.md) in the same review: the line that was missing, or a check. A finding that is settled comes off its [Not there yet](../architecture/app-layers.md#not-there-yet) list.
- A `refactor-candidate` issue is closed if it is no longer valid, or if nobody has touched it for three reviews.
