//! `folio changes`: what happened on a file's annotations since a time.

use crate::changes::{self, Changes};
use crate::sidecar::Sidecar;
use std::path::Path;

/// What changed on a file's annotations since a time (see `changes`). A file that is not there is refused: a mistyped
/// path would otherwise report no changes, every time.
///
/// # Errors
///
/// When the file is not there, its sidecar cannot be read, or `since` is not a UTC time.
pub fn find(file: &Path, since: Option<&str>, exclude_author: Option<&str>) -> anyhow::Result<Changes> {
    if !file.is_file() {
        anyhow::bail!("cannot read {}", file.display());
    }
    let sidecar = Sidecar::load_or_empty(&crate::location::folio_path(file))?;
    changes::report(&sidecar, since, exclude_author).map_err(anyhow::Error::msg)
}

/// Print what [`find`] gives, as JSON.
///
/// # Errors
///
/// As [`find`].
pub fn run(file: &Path, since: Option<&str>, exclude_author: Option<&str>) -> anyhow::Result<()> {
    println!("{}", serde_json::to_string_pretty(&find(file, since, exclude_author)?)?);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::temp_dir;

    #[test]
    fn a_file_that_is_not_there_is_an_error_naming_it() {
        let missing = temp_dir("changes").join("missing.md");
        let err = run(&missing, None, None).unwrap_err().to_string();
        assert!(err.contains("cannot read") && err.contains("missing.md"), "{err}");
    }
}
