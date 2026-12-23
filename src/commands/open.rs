//! `folio open`: a file or a set in the macOS app.

use crate::set;
use std::ffi::OsString;
use std::path::PathBuf;
use std::process::Command;

/// Bundle identifier of Folio.app (macos/Info.plist).
const BUNDLE_ID: &str = "dev.folio.Folio";

/// What to open in the app.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Subject {
    /// A markdown file.
    File(PathBuf),
    /// A named set (see `folio set`).
    Set(String),
}

/// Open a file or a set in the Folio macOS app. `FOLIO_APP` names
/// an app bundle to use instead of the registered one, e.g. a build that is not installed.
///
/// # Errors
///
/// When this is not macOS, the file or the set cannot be read, or the app cannot be launched.
pub fn run(subject: &Subject) -> anyhow::Result<()> {
    if !cfg!(target_os = "macos") {
        anyhow::bail!("`folio open` launches the macOS app, which is the only editor");
    }
    // What the app is asked to open: a file path, or folio://set/<name> for a set.
    let target: OsString = match subject {
        Subject::Set(name) => {
            set::load(name)?;
            format!("folio://set/{name}").into()
        }
        Subject::File(file) => file.canonicalize().map_err(|e| anyhow::anyhow!("cannot open {}: {}", file.display(), e))?.into_os_string(),
    };

    let mut open = Command::new("open");
    match set::env_path("FOLIO_APP") {
        Some(app) => open.arg("-a").arg(app),
        None => open.args(["-b", BUNDLE_ID]),
    };
    let status = open.arg(&target).status()?;
    if !status.success() {
        anyhow::bail!("could not launch Folio.app (is it installed?)");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{temp_dir, ConfigDir};

    #[test]
    fn a_missing_file_is_reported_before_anything_launches() {
        let err = run(&Subject::File(PathBuf::from("/definitely/not/here.md"))).unwrap_err().to_string();
        if cfg!(target_os = "macos") {
            assert!(err.contains("cannot open"), "{err}");
        }
    }

    #[test]
    fn an_unknown_set_is_reported_before_anything_launches() {
        let _config = ConfigDir::set(&temp_dir("open"));
        let err = run(&Subject::Set("nope".to_string())).unwrap_err().to_string();
        if cfg!(target_os = "macos") {
            assert!(err.contains("cannot read set"), "{err}");
        }
    }
}
