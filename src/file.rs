//! Files, for the engine and everything over it: reading one with its path in the error, replacing one whole, and
//! its name as text.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

/// The text of the file at `path`.
///
/// # Errors
///
/// When it cannot be read, naming it.
pub fn read(path: &Path) -> anyhow::Result<String> {
    std::fs::read_to_string(path).map_err(|e| anyhow::anyhow!("cannot read {}: {e}", path.display()))
}

/// Writes `text` to `path` through a temporary file beside it and a rename, making its folder if needed. A failed
/// write leaves the old file, and nobody (the app, an agent) reads a half-written one. A link is followed, so it stays
/// a link to the file written, and a file that was there keeps who may read it (Unix).
///
/// # Errors
///
/// When the folder cannot be made or the file cannot be written.
pub fn replace(path: &Path, text: &str) -> std::io::Result<()> {
    static WRITES: AtomicU64 = AtomicU64::new(0);
    // A rename over a link would leave a copy in its place and the file it links to unchanged.
    let real = dunce::canonicalize(path);
    let path = real.as_deref().unwrap_or(path);
    if let Some(folder) = path.parent() {
        std::fs::create_dir_all(folder)?;
    }
    // The name is unique to this write, so two writers (the CLI and the app) never share a temporary file.
    let mut temporary = path.as_os_str().to_owned();
    temporary.push(format!(".{}.{}.tmp", std::process::id(), WRITES.fetch_add(1, Ordering::Relaxed)));
    let temporary = PathBuf::from(temporary);
    write_as(&temporary, text, path).and_then(|()| std::fs::rename(&temporary, path)).inspect_err(|_| {
        // The write's own error is the one to report.
        let _ = std::fs::remove_file(&temporary);
    })
}

/// Writes `text` to a new file at `path`, with the permissions of `original` when that is there. They are set before
/// the text is written, so what only its owner may read is never open to others.
fn write_as(path: &Path, text: &str, original: &Path) -> std::io::Result<()> {
    let mut file = std::fs::File::create(path)?;
    if let (true, Ok(there)) = (cfg!(unix), original.metadata()) {
        file.set_permissions(there.permissions())?;
    }
    file.write_all(text.as_bytes())
}

/// The last part of `path`, empty when it has none (`..`, `/`).
pub fn name(path: &Path) -> String {
    path.file_name().map_or_default(|name| name.to_string_lossy().into_owned())
}

/// What to call `path` in a heading: its name, or the path as given when it has none.
pub fn title(path: &Path) -> String {
    path.file_name().unwrap_or(path.as_os_str()).to_string_lossy().into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::temp_dir;
    #[cfg(unix)]
    use crate::testing::write;

    fn names_in(folder: &Path) -> Vec<String> {
        std::fs::read_dir(folder).unwrap().map(|entry| name(&entry.unwrap().path())).collect()
    }

    #[test]
    fn replace_makes_the_folder_and_leaves_no_temporary_file() {
        let folder = temp_dir("replace").join("new");
        let path = folder.join("a.md");
        replace(&path, "one").unwrap();
        replace(&path, "two").unwrap();
        assert_eq!(read(&path).unwrap(), "two");
        assert_eq!(names_in(&folder), ["a.md"]);
    }

    #[test]
    fn a_failed_replace_leaves_no_temporary_file() {
        let folder = temp_dir("replace-fails");
        // A folder is there, which a file cannot be renamed over.
        std::fs::create_dir(folder.join("a.md")).unwrap();
        assert!(replace(&folder.join("a.md"), "text").is_err());
        assert_eq!(names_in(&folder), ["a.md"]);
    }

    #[cfg(unix)]
    #[test]
    fn replace_writes_the_file_a_link_points_at() {
        let folder = temp_dir("replace-link");
        let (real, link) = (folder.join("real/a.md"), folder.join("link.md"));
        write(&real, "one");
        std::os::unix::fs::symlink("real/a.md", &link).unwrap();
        replace(&link, "two").unwrap();
        assert!(link.is_symlink());
        assert_eq!(read(&real).unwrap(), "two");
        assert_eq!(names_in(&folder.join("real")), ["a.md"]);
    }

    #[cfg(unix)]
    #[test]
    fn replace_keeps_the_permissions() {
        use std::os::unix::fs::PermissionsExt;
        let path = temp_dir("replace-mode").join("config.toml");
        std::fs::write(&path, "one").unwrap();
        // Private, and one a new file would not get.
        for mode in [0o600, 0o640] {
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode)).unwrap();
            replace(&path, "two").unwrap();
            assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, mode);
        }
    }

    #[test]
    fn a_path_without_a_name_is_titled_as_given() {
        assert_eq!((name(Path::new("docs/a.md")), title(Path::new("docs/a.md"))), ("a.md".to_string(), "a.md".to_string()));
        assert_eq!((name(Path::new("..")), title(Path::new(".."))), (String::new(), "..".to_string()));
    }

    #[test]
    fn a_file_that_cannot_be_read_is_named() {
        assert!(read(Path::new("/nowhere/gone.md")).unwrap_err().to_string().contains("gone.md"));
        let binary = temp_dir("binary").join("binary.md");
        std::fs::write(&binary, b"Hello \xff world.\n").unwrap();
        assert!(read(&binary).unwrap_err().to_string().contains("binary.md"));
    }
}
