//! `folio changes`: what happened on a file's annotations since a time.

use crate::sidecar::Sidecar;
use std::path::Path;

/// Print what changed on a file's annotations since a time, as JSON (see `changes`). A file that
/// is not there is refused: a mistyped path would otherwise report no changes, every time.
///
/// # Errors
///
/// When the file is not there, its sidecar cannot be read, or `since` is not a UTC time.
pub fn run(file: &Path, since: Option<&str>, exclude_author: Option<&str>) -> anyhow::Result<()> {
    if !file.is_file() {
        anyhow::bail!("cannot read {}", file.display());
    }
    let folio_path = crate::location::folio_path(file);
    let sidecar = if folio_path.exists() { Sidecar::load(&folio_path)? } else { Sidecar::empty() };
    let report = crate::changes::report(&sidecar, since, exclude_author).map_err(anyhow::Error::msg)?;
    println!("{}", serde_json::to_string_pretty(&report)?);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_file_that_is_not_there_is_an_error_naming_it() {
        let missing = std::env::temp_dir().join(format!("folio-changes-missing-{}.md", std::process::id()));
        let err = run(&missing, None, None).unwrap_err().to_string();
        assert!(err.contains("cannot read") && err.contains("folio-changes-missing"), "{err}");
    }
}
