//! `folio render`: the text annotations anchor in.

use std::path::Path;

/// Prints `file` as the plain text annotations anchor in.
///
/// # Errors
///
/// When the file cannot be read.
pub fn run(file: &Path) -> anyhow::Result<()> {
    let doc = std::fs::read_to_string(file)?;
    print!("{}", crate::sidecar::render_plain_text(&doc));
    Ok(())
}
