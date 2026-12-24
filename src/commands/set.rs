//! `folio set`: adds to, removes from and lists the named sets.

use super::{printable, printable_line, Format};
use crate::set;
use serde::Serialize;
use std::path::{Path, PathBuf};

/// Adds files and folders to the set `name`, creating it if needed. `references` are the extensions to list as
/// reference files in those folders.
///
/// # Errors
///
/// When there are `references` but no folder, a path is missing or of the wrong kind, an extension is not valid, or
/// the set cannot be read or written.
pub fn add(name: &str, files: &[PathBuf], folders: &[PathBuf], root: Option<&Path>, references: &[String]) -> anyhow::Result<()> {
    if !references.is_empty() && folders.is_empty() {
        anyhow::bail!("--references needs --folder");
    }
    if !files.is_empty() {
        let outcome = set::add_files(name, files, root)?;
        report(&outcome, "");
    }
    if !folders.is_empty() {
        report(&set::add_folders(name, folders)?, "folder ");
        if !references.is_empty() {
            for folder in folders {
                set::change_references(name, folder, references, &[])?;
            }
        }
    }
    Ok(())
}

fn report(outcome: &set::AddOutcome, what: &str) {
    for path in &outcome.added {
        println!("{}", printable_line(&format!("Added {}{}", what, path.display())));
    }
    for path in &outcome.already {
        println!("{}", printable_line(&format!("Already in set: {}{}", what, path.display())));
    }
}

/// Removes files and folders from the set `name`, or deletes the set when none are given.
///
/// # Errors
///
/// When a path is not in the set, or the set cannot be read, written or deleted.
pub fn rm(name: &str, files: &[PathBuf]) -> anyhow::Result<()> {
    if files.is_empty() {
        set::delete(name)?;
        println!("Deleted set {name}");
        return Ok(());
    }
    for path in set::remove_files(name, files)? {
        println!("{}", printable_line(&format!("Removed {}", path.display())));
    }
    Ok(())
}

/// Prints the names of the sets.
///
/// # Errors
///
/// When the folder of the sets cannot be read.
pub fn list() -> anyhow::Result<()> {
    for name in set::list_names()? {
        println!("{}", printable(&summary(&name, set::load(&name))));
    }
    Ok(())
}

/// Prints the files and folders in the set `name`.
///
/// # Errors
///
/// When the set cannot be read.
pub fn show(name: &str) -> anyhow::Result<()> {
    let loaded = set::load(name)?;
    for entry in &loaded.files {
        let line = format!("{}  {}  (root: {})", entry.id, entry.path.display(), set::resolve_root(entry).display());
        println!("{}", printable_line(&line));
    }
    for folder in &loaded.folders {
        let count = set::folder_files(folder).len();
        let path = printable_line(&folder.path.display().to_string());
        if folder.references.is_empty() {
            println!("{}  {}  (folder, {} files)", folder.id, path, count);
        } else {
            let refs = set::reference_files(folder).len();
            println!("{}  {}  (folder, {} files, {} references)", folder.id, path, count, refs);
        }
    }
    Ok(())
}

/// One line of `folio set list`. A set file that cannot be read says so instead of passing for an empty set.
fn summary(name: &str, loaded: anyhow::Result<set::Set>) -> String {
    match loaded {
        Ok(s) if !s.folders.is_empty() => format!("{}  ({} files, {} folders)", name, s.files.len(), s.folders.len()),
        Ok(s) => format!("{}  ({} files)", name, s.files.len()),
        Err(e) => format!("{name}  (unreadable: {e})"),
    }
}

/// A file of one of the set's folders.
#[derive(Debug, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum FolderEntry {
    /// A markdown file: what `folio items --set` reads.
    Member { id: String, path: PathBuf, from_folder: PathBuf, root: PathBuf, folio_path: PathBuf, missing: bool },
    /// A reference file, never annotated.
    Reference { id: String, path: PathBuf, from_folder: PathBuf, missing: bool },
}

/// Prints each member and reference file of the folders of the set `name`.
///
/// # Errors
///
/// When the set cannot be read.
pub fn list_files(name: &str, format: Format) -> anyhow::Result<()> {
    let mut entries = Vec::new();
    for folder in &set::load(name)?.folders {
        for file in set::folder_files(folder) {
            entries.push(FolderEntry::Member {
                id: file.id,
                missing: !file.path.exists(),
                path: file.path,
                from_folder: folder.path.clone(),
                root: file.described.root,
                folio_path: file.described.folio_path,
            });
        }
        for path in set::reference_files(folder) {
            let id = format!("r{}", set::path_id(&path));
            entries.push(FolderEntry::Reference { id, missing: !path.exists(), path, from_folder: folder.path.clone() });
        }
    }
    match format {
        Format::Json => println!("{}", serde_json::to_string_pretty(&entries)?),
        Format::Text => {
            for entry in &entries {
                let line = match entry {
                    FolderEntry::Member { id, path, .. } => format!("member  {id}  {}", path.display()),
                    FolderEntry::Reference { id, path, .. } => format!("reference  {id}  {}", path.display()),
                };
                println!("{}", printable_line(&line));
            }
        }
    }
    Ok(())
}

/// Show, add and remove the reference extensions of a set folder.
///
/// # Errors
///
/// When `folder` is not in the set, an extension is not valid, or the set cannot be read or written.
pub fn references(name: &str, folder: &Path, add: &[String], remove: &[String]) -> anyhow::Result<()> {
    println!("{}", set::change_references(name, folder, add, remove)?.join(","));
    Ok(())
}

/// The tags that make a set's task items open ones, with colours, after adding and removing some.
///
/// # Errors
///
/// When a tag or a colour is not valid, or the set cannot be read or written.
pub fn tags(name: &str, add: &[String], remove: &[String]) -> anyhow::Result<()> {
    for tag in set::change_tags(name, add, remove)? {
        println!("{}", printable_line(&format!("#{}  {}  ({})", tag.name, tag.label, tag.color)));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_set_that_cannot_be_read_is_not_listed_as_empty() {
        let line = summary("broken", Err(anyhow::anyhow!("invalid set file x.json: eof")));
        assert_eq!(line, "broken  (unreadable: invalid set file x.json: eof)");
    }

    #[test]
    fn a_readable_set_lists_its_files_and_folders() {
        let empty: set::Set = serde_json::from_str(r#"{"version":2,"files":[],"folders":[]}"#).unwrap();
        assert_eq!(summary("a", Ok(empty)), "a  (0 files)");
    }
}
