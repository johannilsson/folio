//! Folio's engine and CLI commands: annotations on a markdown file, kept in a sidecar beside it. The `folio` binary
//! and the macOS app (through `ffi`) both use it.

pub mod accept;
pub mod changes;
pub mod commands;
pub mod edit;
pub mod ffi;
mod file;
pub mod live;
pub mod location;
pub mod mcp;
pub mod set;
pub mod sidecar;
pub mod skill;
#[cfg(test)]
mod testing;
pub mod wiki;
