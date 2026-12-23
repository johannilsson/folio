//! Sets: named lists of files and folders reviewed together, each a JSON file in the config folder.

use crate::location::{detect_root, folio_path_in, repo_identity};
use crate::wiki::{default_tags, OpenTag, COLORS};
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// A file in the set.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SetFile {
    /// Made from the path (`path_id`), so it stays the same.
    pub id: String,
    /// Canonical.
    pub path: PathBuf,
    /// The folder that holds the sidecars, when it is not the file's git root.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub root: Option<PathBuf>,
}

/// A folder in the set: its markdown files are part of the set, as they are on disk now.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SetFolder {
    /// Made from the path (`path_id`), so it stays the same.
    pub id: String,
    /// Canonical.
    pub path: PathBuf,
    /// Extensions (lower case, no dot) of reference files in the folder: listed by `folio set list --files`,
    /// never annotated or scanned.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub references: Vec<String>,
}

/// A named set of files and folders, as its file holds it.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Set {
    /// 1, or 2 for a set with folders.
    pub version: u32,
    /// In the order the sidebar lists them.
    pub files: Vec<SetFile>,
    /// After the files, in the order they were added.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub folders: Vec<SetFolder>,
    /// The tags that make a task item an open one, with their labels and colours. A new set starts with the
    /// defaults to be seen and changed; a set file without the list (older ones) has the defaults too.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tags: Option<Vec<OpenTag>>,
}

impl Set {
    /// A set with nothing in it and the default tags.
    #[must_use]
    pub fn empty() -> Self {
        Self { version: 1, files: Vec::new(), folders: Vec::new(), tags: Some(default_tags()) }
    }

    /// The tags that make a task item open, resolved: the set's own list, else the defaults.
    pub fn open_tags(&self) -> Vec<OpenTag> {
        self.tags.clone().unwrap_or_else(default_tags).iter().map(OpenTag::resolved).collect()
    }

    /// Add `path` (already canonical) unless present. Returns false for duplicates.
    pub fn add(&mut self, path: PathBuf, root: Option<PathBuf>) -> bool {
        if self.files.iter().any(|f| f.path == path) {
            return false;
        }
        let mut id = path_id(&path);
        while self.files.iter().any(|f| f.id == id) {
            id.push('x');
        }
        self.files.push(SetFile { id, path, root });
        true
    }

    /// Add the folder `path` (already canonical) unless present. Returns false for duplicates.
    pub fn add_folder(&mut self, path: PathBuf) -> bool {
        if self.folders.iter().any(|f| f.path == path) {
            return false;
        }
        let mut id = path_id(&path);
        while self.folders.iter().any(|f| f.id == id) {
            id.push('x');
        }
        self.folders.push(SetFolder { id, path, references: Vec::new() });
        true
    }

    /// Remove the folder `path`. Returns false if it was not in the set.
    pub fn remove_folder(&mut self, path: &Path) -> bool {
        let before = self.folders.len();
        self.folders.retain(|f| f.path != path);
        self.folders.len() != before
    }

    /// Remove `path`. Returns false if it was not in the set.
    pub fn remove(&mut self, path: &Path) -> bool {
        let before = self.files.len();
        self.files.retain(|f| f.path != path);
        self.files.len() != before
    }
}

/// Stable short id derived from the path (FNV-1a), so re-adding a file after
/// removing it gives the same URL.
#[must_use]
pub fn path_id(path: &Path) -> String {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for b in path.to_string_lossy().bytes() {
        hash ^= u64::from(b);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{:08x}", hash & 0xffff_ffff)
}

/// Folio's config folder: `FOLIO_CONFIG_DIR`, else `folio` in the system's place for config.
///
/// # Errors
///
/// When no variable names the folder and `HOME` is not set.
pub fn config_dir() -> anyhow::Result<PathBuf> {
    if let Some(d) = std::env::var_os("FOLIO_CONFIG_DIR").filter(|d| !d.is_empty()) {
        return Ok(PathBuf::from(d));
    }
    if let Some(d) = std::env::var_os("XDG_CONFIG_HOME").filter(|d| !d.is_empty()) {
        return Ok(PathBuf::from(d).join("folio"));
    }
    // Windows has no HOME of its own; the app data folder is where config goes.
    #[cfg(windows)]
    if let Some(d) = std::env::var_os("APPDATA").filter(|d| !d.is_empty()) {
        return Ok(PathBuf::from(d).join("folio"));
    }
    let home = std::env::var_os("HOME").ok_or_else(|| anyhow::anyhow!("cannot locate config dir: HOME is not set"))?;
    Ok(PathBuf::from(home).join(".config").join("folio"))
}

fn sets_dir() -> anyhow::Result<PathBuf> {
    Ok(config_dir()?.join("sets"))
}

fn validate_name(name: &str) -> anyhow::Result<()> {
    let ok =
        !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.') && !name.starts_with('.');
    if !ok {
        anyhow::bail!("invalid set name '{name}': use letters, digits, '-', '_' and '.'");
    }
    Ok(())
}

/// The file that holds the set `name`.
///
/// # Errors
///
/// When `name` is not valid for a set, or the config folder cannot be located.
pub fn set_path(name: &str) -> anyhow::Result<PathBuf> {
    validate_name(name)?;
    Ok(sets_dir()?.join(format!("{name}.json")))
}

/// Reads the set `name`.
///
/// # Errors
///
/// When there is no such set, or its file is not valid or is of a newer version.
pub fn load(name: &str) -> anyhow::Result<Set> {
    let path = set_path(name)?;
    let content = std::fs::read_to_string(&path).map_err(|e| anyhow::anyhow!("cannot read set '{}' ({}): {}", name, path.display(), e))?;
    let set: Set = serde_json::from_str(&content).map_err(|e| anyhow::anyhow!("invalid set file {}: {}", path.display(), e))?;
    if set.version != 1 && set.version != 2 {
        anyhow::bail!("unsupported set version {} (expected 1 or 2)", set.version);
    }
    Ok(set)
}

/// Writes the set `name`, replacing the one there.
///
/// # Errors
///
/// When `name` is not valid for a set, or the file cannot be written.
pub fn save(name: &str, set: &Set) -> anyhow::Result<()> {
    let path = set_path(name)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    // A set with folders is version 2, so an older Folio refuses it instead of saving it
    // again without them.
    let mut set = set.clone();
    set.version = if set.folders.is_empty() { 1 } else { 2 };
    // Through a temp file and a rename, so a failed write leaves the old set and the app never
    // reads a half-written one (sidecars are saved the same way).
    let mut tmp = path.as_os_str().to_owned();
    tmp.push(".tmp");
    let tmp = PathBuf::from(tmp);
    std::fs::write(&tmp, serde_json::to_string_pretty(&set)?)?;
    std::fs::rename(&tmp, &path).inspect_err(|_| {
        let _ = std::fs::remove_file(&tmp);
    })?;
    Ok(())
}

/// Deletes the set `name`, never the files in it.
///
/// # Errors
///
/// When there is no such set, or its file cannot be deleted.
pub fn delete(name: &str) -> anyhow::Result<()> {
    let path = set_path(name)?;
    std::fs::remove_file(&path).map_err(|e| anyhow::anyhow!("cannot delete set '{name}': {e}"))
}

/// The names of the sets there are, sorted.
///
/// # Errors
///
/// When the config folder cannot be located.
pub fn list_names() -> anyhow::Result<Vec<String>> {
    let dir = sets_dir()?;
    let Ok(entries) = std::fs::read_dir(&dir) else {
        return Ok(Vec::new());
    };
    let mut names: Vec<String> = entries
        .filter_map(Result::ok)
        .filter_map(|e| {
            let p = e.path();
            if p.extension()? == "json" {
                Some(p.file_stem()?.to_string_lossy().to_string())
            } else {
                None
            }
        })
        .collect();
    names.sort();
    Ok(names)
}

/// The folder that holds the sidecar of `entry`: the root it names, else its git root.
#[must_use]
pub fn resolve_root(entry: &SetFile) -> PathBuf {
    entry.root.clone().unwrap_or_else(|| detect_root(&entry.path))
}

/// How a set file is shown and where its sidecar lives.
#[derive(Debug)]
pub struct Described {
    /// Path relative to the root.
    pub name: String,
    /// The repo's name, used to group files (the root's folder when it is not a checkout).
    pub group: String,
    /// The file's sidecar.
    pub folio_path: PathBuf,
    /// Where the sidecars live. Worktrees of one repo share `group` but not `root`.
    pub root: PathBuf,
    /// The branch the root has checked out; none when it is not a checkout.
    pub branch: Option<String>,
    /// The root is a linked worktree, not the repo's main checkout.
    pub worktree: bool,
}

fn folder_name(path: &Path) -> String {
    path.file_name().map_or_default(|n| n.to_string_lossy().to_string())
}

/// How `entry` is shown, by its path in its repo.
#[must_use]
pub fn describe(entry: &SetFile) -> Described {
    let root = resolve_root(entry);
    let identity = repo_identity(&root);
    Described {
        name: entry.path.strip_prefix(&root).unwrap_or(&entry.path).to_string_lossy().to_string(),
        group: identity.as_ref().map_or_else(|| folder_name(&root), |i| i.repo.clone()),
        folio_path: folio_path_in(&root, &entry.path),
        branch: identity.as_ref().and_then(|i| i.branch.clone()),
        worktree: identity.is_some_and(|i| i.worktree),
        root,
    }
}

/// The markdown files in a set's folder, in the order the sidebar lists them: in each folder its
/// files by name, then its subfolders by name. Hidden files and folders (`.git`, `.obsidian`,
/// `.folio`) and `node_modules` are skipped, and links to folders are not followed.
#[must_use]
pub fn scan_folder(folder: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    scan_into(folder, &is_markdown, &mut found);
    found
}

/// The reference files of a set folder (those with one of its `references` extensions), in the same order and
/// with the same skip rules as `scan_folder`, plus Office lock files (`~$…`).
#[must_use]
pub fn reference_files(folder: &SetFolder) -> Vec<PathBuf> {
    let mut found = Vec::new();
    if folder.references.is_empty() {
        return found;
    }
    let wanted = |path: &Path| {
        let name = path.file_name().map_or_default(|n| n.to_string_lossy().to_string());
        let ext = path.extension().map_or_default(|e| e.to_string_lossy().to_lowercase());
        !name.starts_with("~$") && folder.references.contains(&ext)
    };
    scan_into(&folder.path, &wanted, &mut found);
    found
}

fn scan_into(dir: &Path, wanted: &dyn Fn(&Path) -> bool, found: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    let mut files = Vec::new();
    let mut dirs = Vec::new();
    for entry in entries.filter_map(Result::ok) {
        let name = entry.file_name().to_string_lossy().to_string();
        if name.starts_with('.') || name == "node_modules" {
            continue;
        }
        let Ok(kind) = entry.file_type() else { continue };
        let path = entry.path();
        if kind.is_dir() {
            dirs.push((name.to_lowercase(), path));
        } else if (kind.is_file() || (kind.is_symlink() && path.is_file())) && wanted(&path) {
            files.push((name.to_lowercase(), path));
        }
    }
    files.sort();
    dirs.sort();
    found.extend(files.into_iter().map(|(_, p)| p));
    for (_, sub) in dirs {
        scan_into(&sub, wanted, found);
    }
}

fn is_markdown(path: &Path) -> bool {
    path.extension().map(|e| e.to_string_lossy().to_lowercase()).is_some_and(|e| e == "md" || e == "markdown")
}

/// A file found in a set's folder: shown by its path in the folder, under the folder's name.
/// Its sidecar follows the same rule as everywhere else (`detect_root`), so the CLI run on the
/// file writes where the app reads.
#[derive(Debug)]
pub struct FolderFile {
    /// Distinct from the ids of the set's files, so a file that is both is two entries.
    pub id: String,
    /// The file.
    pub path: PathBuf,
    /// How it is shown.
    pub described: Described,
}

/// The markdown files of `folder` among `paths` (those the app knows are there, from watching the folder), in
/// the order `scan_folder` lists them, so the folder is not walked again. Only paths in the folder count, by the
/// scan's rules (markdown, nothing under a hidden folder or `node_modules`), each once.
#[must_use]
pub fn known_files(folder: &Path, paths: &[PathBuf]) -> Vec<PathBuf> {
    // In each folder its files before its subfolders, each by name: a file's place is the names of the folders
    // down to it, then its own, a file before any folder at the same level.
    let mut known: Vec<(Vec<(bool, String)>, PathBuf)> = paths
        .iter()
        .filter_map(|path| {
            let names: Vec<String> = path.strip_prefix(folder).ok()?.iter().map(|n| n.to_string_lossy().to_string()).collect();
            if names.is_empty() || names.iter().any(|n| n.starts_with('.') || n == "node_modules") || !is_markdown(path) {
                return None;
            }
            let place = names.iter().enumerate().map(|(i, name)| (i + 1 < names.len(), name.to_lowercase())).collect();
            Some((place, path.clone()))
        })
        .collect();
    known.sort();
    known.dedup_by(|a, b| a.1 == b.1);
    known.into_iter().map(|(_, path)| path).collect()
}

/// The markdown files of `folder` as they are on disk now.
#[must_use]
pub fn folder_files(folder: &SetFolder) -> Vec<FolderFile> {
    described_folder_files(folder, scan_folder(&folder.path))
}

/// `paths`, files in `folder`, as the set lists them.
#[must_use]
pub fn described_folder_files(folder: &SetFolder, paths: Vec<PathBuf>) -> Vec<FolderFile> {
    let group = folder_name(&folder.path);
    paths
        .into_iter()
        .map(|path| {
            let root = detect_root(&path);
            FolderFile {
                id: format!("w{}", path_id(&path)),
                described: Described {
                    name: path.strip_prefix(&folder.path).unwrap_or(&path).to_string_lossy().to_string(),
                    group: group.clone(),
                    folio_path: folio_path_in(&root, &path),
                    root,
                    // A wiki is listed under its folder's name, not by repo and branch.
                    branch: None,
                    worktree: false,
                },
                path,
            }
        })
        .collect()
}

/// Add and remove open-item tags of the set `name`. An added tag is `blocked` or `blocked:red` (a `#` and case
/// are ignored; one already there only changes colour, when one is given). Returns the tags it has now. A
/// name with a character other than a letter, digit, `-` or `_`, or a colour not in `COLORS`, fails before
/// anything is saved.
///
/// # Errors
///
/// When a tag or a colour is not valid, or the set cannot be read or written.
pub fn change_tags(name: &str, add: &[String], remove: &[String]) -> anyhow::Result<Vec<OpenTag>> {
    fn clean(tag: &str) -> anyhow::Result<String> {
        let tag = tag.trim().trim_start_matches('#').to_lowercase();
        if tag.is_empty() || !tag.chars().all(|c| c.is_alphanumeric() || c == '-' || c == '_') {
            anyhow::bail!("invalid tag '{tag}': use letters, digits, '-' and '_'");
        }
        Ok(tag)
    }
    let mut current = load(name)?;
    let mut tags = current.open_tags();
    let remove = remove.iter().map(|t| clean(t)).collect::<anyhow::Result<Vec<_>>>()?;
    let mut added = Vec::new();
    for tag in add {
        let (tag, color) = match tag.split_once(':') {
            Some((tag, color)) => (tag, Some(color.trim().to_lowercase())),
            None => (tag.as_str(), None),
        };
        if let Some(color) = color.as_deref().filter(|c| !COLORS.contains(c)) {
            anyhow::bail!("unknown colour '{}': use one of {}", color, COLORS.join(", "));
        }
        added.push((clean(tag)?, color));
    }
    tags.retain(|t| !remove.contains(&t.name));
    for (tag, color) in added {
        match tags.iter_mut().find(|t| t.name == tag) {
            Some(existing) => existing.color = color.unwrap_or_else(|| existing.color.clone()),
            None => tags.push(OpenTag::new(&tag, color.as_deref().unwrap_or("gray"))),
        }
    }
    current.tags = Some(tags.clone());
    save(name, &current)?;
    Ok(tags)
}

/// Add folders to the set `name`, creating it if needed. A missing path or one that is not a
/// folder fails before anything is saved.
///
/// # Errors
///
/// When a path is missing or is not a folder, or the set cannot be read or written.
pub fn add_folders(name: &str, folders: &[PathBuf]) -> anyhow::Result<AddOutcome> {
    // As in `add_files`: only a set that does not exist yet starts empty.
    let mut current = if set_path(name)?.exists() { load(name)? } else { Set::empty() };
    let mut outcome = AddOutcome { added: Vec::new(), already: Vec::new() };
    for folder in folders {
        let canonical = dunce::canonicalize(folder).map_err(|e| anyhow::anyhow!("cannot read {}: {}", folder.display(), e))?;
        if !canonical.is_dir() {
            anyhow::bail!("{} is not a folder", folder.display());
        }
        if current.add_folder(canonical.clone()) {
            outcome.added.push(canonical);
        } else {
            outcome.already.push(canonical);
        }
    }
    save(name, &current)?;
    Ok(outcome)
}

/// `pdf`, `.PDF` → `pdf`. An empty or spaced extension is refused.
fn clean_extensions(list: &[String]) -> anyhow::Result<Vec<String>> {
    list.iter()
        .map(|e| {
            let ext = e.trim().trim_start_matches('.').to_lowercase();
            if ext.is_empty() || ext.contains(|c: char| c.is_whitespace() || c == '/' || c == '.') {
                anyhow::bail!("not a file extension: {e:?}");
            }
            Ok(ext)
        })
        .collect()
}

/// Add and remove reference extensions of the folder `folder` in the set `name`. Returns the ones it has now.
///
/// # Errors
///
/// When `folder` is not in the set, an extension is not valid, or the set cannot be read or written.
pub fn change_references(name: &str, folder: &Path, add: &[String], remove: &[String]) -> anyhow::Result<Vec<String>> {
    let (add, remove) = (clean_extensions(add)?, clean_extensions(remove)?);
    let mut current = load(name)?;
    let canonical = dunce::canonicalize(folder).unwrap_or_else(|_| folder.to_path_buf());
    let entry = current
        .folders
        .iter_mut()
        .find(|f| f.path == canonical)
        .ok_or_else(|| anyhow::anyhow!("{} is not a folder of set {}", folder.display(), name))?;
    entry.references.retain(|e| !remove.contains(e));
    for ext in add {
        if !entry.references.contains(&ext) {
            entry.references.push(ext);
        }
    }
    let now = entry.references.clone();
    save(name, &current)?;
    Ok(now)
}

/// What `add_files` and `add_folders` did with each path.
#[derive(Debug)]
pub struct AddOutcome {
    /// Added now.
    pub added: Vec<PathBuf>,
    /// In the set before.
    pub already: Vec<PathBuf>,
}

/// Add files to the set `name`, creating it if needed. Paths are canonicalised; a
/// missing or non-file path fails before anything is saved.
///
/// # Errors
///
/// When `root` or a path is missing, a path is not a file, or the set cannot be read or written.
pub fn add_files(name: &str, files: &[PathBuf], root: Option<&Path>) -> anyhow::Result<AddOutcome> {
    let root = match root {
        Some(r) => Some(dunce::canonicalize(r).map_err(|e| anyhow::anyhow!("cannot read root {}: {}", r.display(), e))?),
        None => None,
    };
    // Only a set that does not exist yet starts empty: a malformed or newer-version file must not
    // be overwritten with an empty set.
    let mut current = if set_path(name)?.exists() { load(name)? } else { Set::empty() };
    let mut outcome = AddOutcome { added: Vec::new(), already: Vec::new() };
    for file in files {
        let canonical = dunce::canonicalize(file).map_err(|e| anyhow::anyhow!("cannot read {}: {}", file.display(), e))?;
        if !canonical.is_file() {
            anyhow::bail!("{} is not a file", file.display());
        }
        if current.add(canonical.clone(), root.clone()) {
            outcome.added.push(canonical);
        } else {
            outcome.already.push(canonical);
        }
    }
    save(name, &current)?;
    Ok(outcome)
}

/// Remove files or folders from the set `name`; a path that is not in it is an error.
///
/// # Errors
///
/// When a path is not in the set, or the set cannot be read or written.
pub fn remove_files(name: &str, files: &[PathBuf]) -> anyhow::Result<Vec<PathBuf>> {
    let mut current = load(name)?;
    let mut removed = Vec::new();
    for file in files {
        // The file may no longer exist, so fall back to the path as given.
        let path = dunce::canonicalize(file).unwrap_or_else(|_| file.clone());
        if !current.remove(&path) && !current.remove_folder(&path) {
            anyhow::bail!("{} is not in set {}", path.display(), name);
        }
        removed.push(path);
    }
    save(name, &current)?;
    Ok(removed)
}

/// The order of the files after moving the group `group` to place `to` among the groups, as
/// indices into `groups` (each file's group). Groups keep the order they first appear in, and
/// each group's files stay together and in their order. None when no file is in `group`.
fn moved_group_order(groups: &[String], group: &str, to: usize) -> Option<Vec<usize>> {
    let mut order: Vec<&str> = Vec::new();
    for g in groups {
        if !order.contains(&g.as_str()) {
            order.push(g);
        }
    }
    let from = order.iter().position(|g| *g == group)?;
    let moved = order.remove(from);
    order.insert(to.min(order.len()), moved);
    Some(order.iter().flat_map(|g| (0..groups.len()).filter(move |&i| groups[i] == *g)).collect())
}

/// Moves the files of `group` (a root folder name, as `describe` gives it) to place `to` among
/// the set's groups; `to` past the end puts them last.
///
/// # Errors
///
/// When no file is in `group`, or the set cannot be read or written.
pub fn move_group(name: &str, group: &str, to: usize) -> anyhow::Result<()> {
    let mut current = load(name)?;
    let groups: Vec<String> = current.files.iter().map(|f| describe(f).group).collect();
    let order = moved_group_order(&groups, group, to).ok_or_else(|| anyhow::anyhow!("no files of {group} in set {name}"))?;
    current.files = order.into_iter().map(|i| current.files[i].clone()).collect();
    save(name, &current)
}

// FOLIO_CONFIG_DIR is process-wide, so tests that set it (here and in ffi.rs) run one at a time.
#[cfg(test)]
pub(crate) static TEST_ENV: std::sync::Mutex<()> = std::sync::Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;
    use TEST_ENV as ENV;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "folio-set-{}-{}-{}",
            tag,
            std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dunce::canonicalize(dir).unwrap()
    }

    #[test]
    fn explicit_root_overrides_detection() {
        let entry = SetFile { id: "x".into(), path: PathBuf::from("/a/b/c.md"), root: Some(PathBuf::from("/a")) };
        assert_eq!(resolve_root(&entry), PathBuf::from("/a"));
    }

    #[test]
    fn add_skips_duplicates_and_ids_are_stable() {
        let mut set = Set::empty();
        assert!(set.add(PathBuf::from("/a/x.md"), None));
        assert!(!set.add(PathBuf::from("/a/x.md"), None));
        let id = set.files[0].id.clone();
        assert!(set.remove(Path::new("/a/x.md")));
        assert!(set.add(PathBuf::from("/a/x.md"), None));
        assert_eq!(set.files[0].id, id);
        assert!(!set.remove(Path::new("/a/missing.md")));
    }

    #[test]
    fn save_load_delete_round_trip() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("cfg");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);

        assert_eq!(list_names().unwrap(), Vec::<String>::new());
        let mut set = Set::empty();
        set.add(PathBuf::from("/a/x.md"), None);
        set.add(PathBuf::from("/b/y.md"), Some(PathBuf::from("/b")));
        save("demo", &set).unwrap();

        assert_eq!(list_names().unwrap(), vec!["demo".to_string()]);
        let loaded = load("demo").unwrap();
        assert_eq!(loaded.files.len(), 2);
        assert_eq!(loaded.files[0].root, None);
        assert_eq!(loaded.files[1].root, Some(PathBuf::from("/b")));

        delete("demo").unwrap();
        assert!(load("demo").is_err());
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn a_new_set_lists_the_default_tags_and_they_can_be_changed() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("tags");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        save("demo", &Set::empty()).unwrap();
        let names = |tags: &[OpenTag]| tags.iter().map(|t| format!("{}:{}", t.name, t.color)).collect::<Vec<_>>();
        assert_eq!(names(&load("demo").unwrap().open_tags()), ["replied:green", "waiting:orange", "investigate:gray"]);

        let add = ["#Blocked:red".to_string(), "decision".to_string(), "waiting:blue".to_string()];
        let tags = change_tags("demo", &add, &["investigate".to_string()]).unwrap();
        assert_eq!(names(&tags), ["replied:green", "waiting:blue", "blocked:red", "decision:gray"]);
        assert_eq!(names(&load("demo").unwrap().open_tags()), names(&tags));
        assert!(change_tags("demo", &["bad tag".to_string()], &[]).is_err());
        assert!(change_tags("demo", &["x:teal".to_string()], &[]).is_err());
        assert_eq!(load("demo").unwrap().open_tags().len(), 4);
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn a_set_file_without_tags_has_the_defaults() {
        let set: Set = serde_json::from_str(r#"{"version":1,"files":[]}"#).unwrap();
        assert_eq!(set.open_tags().len(), 3);
    }

    #[test]
    fn save_replaces_the_set_and_leaves_no_temp_file() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("saveatomic");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        let mut set = Set::empty();
        set.add(PathBuf::from("/a/x.md"), None);
        save("demo", &set).unwrap();
        set.add(PathBuf::from("/b/y.md"), None);
        save("demo", &set).unwrap();

        assert_eq!(load("demo").unwrap().files.len(), 2);
        let names: Vec<_> = std::fs::read_dir(tmp.join("sets")).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(names, vec![std::ffi::OsString::from("demo.json")]);
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn add_files_reports_duplicates_and_saves_nothing_on_a_bad_path() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("addfiles");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let a = tmp.join("a.md");
        std::fs::write(&a, "# a\n").unwrap();

        let first = add_files("s", std::slice::from_ref(&a), None).unwrap();
        assert_eq!(first.added, vec![a.clone()]);
        let again = add_files("s", std::slice::from_ref(&a), None).unwrap();
        assert_eq!(again.added, Vec::<PathBuf>::new());
        assert_eq!(again.already, vec![a.clone()]);

        // A missing file and a folder both fail, and the good file before them is not saved.
        let b = tmp.join("b.md");
        std::fs::write(&b, "# b\n").unwrap();
        assert!(add_files("s", &[b.clone(), tmp.join("missing.md")], None).is_err());
        assert!(add_files("s", &[b.clone(), tmp.clone()], None).is_err());
        assert_eq!(load("s").unwrap().files.len(), 1);
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    // Canonical paths on Windows start with `\\?\`, which a file dialog's path or `C:\...` typed by
    // hand never does; the set and the sidecar keep the plain form so they compare equal.
    #[cfg(windows)]
    #[test]
    fn windows_paths_are_kept_without_the_verbatim_prefix() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("verbatim");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let a = tmp.join("a.md");
        std::fs::write(&a, "# a\n").unwrap();
        add_files("s", std::slice::from_ref(&a), Some(&tmp)).unwrap();
        let entry = &load("s").unwrap().files[0];
        for path in [&entry.path, entry.root.as_ref().unwrap(), &describe(entry).folio_path] {
            assert!(!path.to_string_lossy().starts_with(r"\\?\"), "{}", path.display());
        }
        assert_eq!(entry.path, a);
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn remove_files_fails_for_a_file_not_in_the_set_and_saves_nothing() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("rmfiles");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let a = tmp.join("a.md");
        std::fs::write(&a, "# a\n").unwrap();
        add_files("s", std::slice::from_ref(&a), None).unwrap();

        assert!(remove_files("s", &[a.clone(), tmp.join("other.md")]).is_err());
        assert_eq!(load("s").unwrap().files.len(), 1);

        // A file deleted from disk can still be removed by the path it was added with.
        std::fs::remove_file(&a).unwrap();
        assert_eq!(remove_files("s", std::slice::from_ref(&a)).unwrap(), vec![a]);
        assert!(load("s").unwrap().files.is_empty());
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn folders_are_kept_once_and_make_the_set_version_2() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("folders");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let wiki = tmp.join("wiki");
        std::fs::create_dir_all(&wiki).unwrap();
        let note = wiki.join("a.md");
        std::fs::write(&note, "# A").unwrap();

        save("s", &Set::empty()).unwrap();
        let raw = std::fs::read_to_string(set_path("s").unwrap()).unwrap();
        assert!(raw.contains("\"version\": 1") && !raw.contains("folders"), "{raw}");

        let outcome = add_folders("s", std::slice::from_ref(&wiki)).unwrap();
        assert_eq!(outcome.added, vec![wiki.clone()]);
        assert_eq!(add_folders("s", std::slice::from_ref(&wiki)).unwrap().already, vec![wiki.clone()]);
        let raw = std::fs::read_to_string(set_path("s").unwrap()).unwrap();
        assert!(raw.contains("\"version\": 2"), "{raw}");
        assert_eq!(load("s").unwrap().folders.len(), 1);

        assert!(add_folders("s", std::slice::from_ref(&note)).err().unwrap().to_string().contains("is not a folder"));
        assert_eq!(remove_files("s", std::slice::from_ref(&wiki)).unwrap(), vec![wiki]);
        let raw = std::fs::read_to_string(set_path("s").unwrap()).unwrap();
        assert!(raw.contains("\"version\": 1"), "{raw}");
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn a_folder_lists_its_markdown_files_then_its_subfolders() {
        let tmp = temp_dir("scan");
        for (path, body) in [
            ("b.md", ""),
            ("A.md", ""),
            ("notes.txt", ""),
            (".hidden.md", ""),
            ("c.markdown", ""),
            ("research/z.md", ""),
            ("research/deep/y.md", ""),
            ("archive/x.md", ""),
            (".obsidian/w.md", ""),
            (".folio/a.md.folio", ""),
            ("node_modules/pkg/readme.md", ""),
        ] {
            let file = tmp.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, body).unwrap();
        }
        let names: Vec<String> =
            scan_folder(&tmp).iter().map(|p| p.strip_prefix(&tmp).unwrap().to_string_lossy().replace('\\', "/")).collect();
        assert_eq!(names, ["A.md", "b.md", "c.markdown", "archive/x.md", "research/z.md", "research/deep/y.md"]);
    }

    #[test]
    fn known_files_are_put_in_the_order_a_scan_finds_them() {
        let tmp = temp_dir("known");
        for path in ["b.md", "A.md", "c.markdown", "research/z.md", "research/deep/y.md", "archive/x.md"] {
            let file = tmp.join(path);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, "").unwrap();
        }
        let scanned = scan_folder(&tmp);
        let mut shuffled = scanned.clone();
        shuffled.reverse();
        // The same file twice, and what a scan would not list: in a hidden folder or `node_modules`, not
        // markdown, outside the folder.
        shuffled.push(tmp.join("b.md"));
        for skipped in [".obsidian/w.md", "node_modules/pkg/readme.md", "notes.txt"] {
            shuffled.push(tmp.join(skipped));
        }
        shuffled.push(PathBuf::from("/elsewhere/a.md"));
        assert_eq!(known_files(&tmp, &shuffled), scanned);
    }

    #[test]
    fn folder_files_are_named_in_their_folder_with_ids_of_their_own() {
        let tmp = temp_dir("folderfiles");
        std::fs::create_dir_all(tmp.join("wiki/research")).unwrap();
        std::fs::write(tmp.join("wiki/research/r.md"), "").unwrap();
        let folder = SetFolder { id: "f".into(), path: tmp.join("wiki"), references: Vec::new() };
        let files = folder_files(&folder);
        assert_eq!(files.len(), 1);
        let file = &files[0];
        assert_eq!(file.described.name, Path::new("research").join("r.md").to_string_lossy());
        assert_eq!(file.described.group, "wiki");
        assert!(file.id.starts_with('w'));
        assert_ne!(file.id, path_id(&file.path));
        // The same rule as the CLI: no repo here, so the sidecar is beside the file.
        assert_eq!(file.described.folio_path, folio_path_in(&detect_root(&file.path), &file.path));
    }

    #[test]
    fn reference_files_follow_the_scan_rules_and_the_folders_extensions() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("references");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        let wiki = tmp.join("wiki");
        for dir in ["a/deep", ".hidden", "node_modules"] {
            std::fs::create_dir_all(wiki.join(dir)).unwrap();
        }
        for file in
            ["x.PDF", "a/y.pdf", "a/deep/z.pdf", ".hidden/h.pdf", "node_modules/n.pdf", "~$lock.pdf", "pic.png", "n.MD", "m.markdown"]
        {
            std::fs::write(wiki.join(file), "").unwrap();
        }
        add_folders("s", std::slice::from_ref(&wiki)).unwrap();
        let folder = || load("s").unwrap().folders.remove(0);
        assert_eq!(reference_files(&folder()), Vec::<PathBuf>::new());
        let names = |f: &SetFolder| -> Vec<String> {
            reference_files(f)
                .iter()
                .map(|p| p.strip_prefix(dunce::canonicalize(&wiki).unwrap()).unwrap().to_string_lossy().replace('\\', "/"))
                .collect()
        };
        assert_eq!(change_references("s", &wiki, &[".PDF".into()], &[]).unwrap(), ["pdf"]);
        assert_eq!(names(&folder()), ["x.PDF", "a/y.pdf", "a/deep/z.pdf"]);
        assert_eq!(change_references("s", &wiki, &["png".into()], &["pdf".into()]).unwrap(), ["png"]);
        assert_eq!(names(&folder()), ["pic.png"]);
        // Members are unchanged by references.
        assert_eq!(folder_files(&folder()).len(), 2);
        assert!(change_references("s", &wiki, &["a b".into()], &[]).is_err());
        assert!(change_references("s", &tmp, &["pdf".into()], &[]).is_err());
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn load_rejects_an_unsupported_version() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("version");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        std::fs::create_dir_all(tmp.join("sets")).unwrap();
        std::fs::write(tmp.join("sets/v3.json"), r#"{"version":3,"files":[]}"#).unwrap();
        let err = load("v3").unwrap_err().to_string();
        assert!(err.contains("unsupported set version 3"), "{err}");
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn list_names_is_sorted_and_skips_files_that_are_not_sets() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("names");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        save("zeta", &Set::empty()).unwrap();
        save("alpha", &Set::empty()).unwrap();
        std::fs::write(tmp.join("sets").join("notes.txt"), "x").unwrap();
        assert_eq!(list_names().unwrap(), vec!["alpha".to_string(), "zeta".to_string()]);
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn load_reports_a_malformed_set_file() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("malformed");
        std::env::set_var("FOLIO_CONFIG_DIR", &tmp);
        std::fs::create_dir_all(tmp.join("sets")).unwrap();
        std::fs::write(tmp.join("sets").join("bad.json"), "{ not json").unwrap();
        let err = load("bad").unwrap_err().to_string();
        assert!(err.contains("invalid set file"), "{err}");
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn moving_a_group_keeps_its_files_together_and_in_order() {
        let groups: Vec<String> = ["a", "b", "a", "c"].map(String::from).to_vec();
        assert_eq!(moved_group_order(&groups, "c", 0), Some(vec![3, 0, 2, 1]));
        assert_eq!(moved_group_order(&groups, "a", 1), Some(vec![1, 0, 2, 3]));
        assert_eq!(moved_group_order(&groups, "a", 99), Some(vec![1, 3, 0, 2]));
        assert_eq!(moved_group_order(&groups, "b", 1), Some(vec![0, 2, 1, 3]));
        assert_eq!(moved_group_order(&groups, "z", 0), None);
    }

    #[test]
    fn move_group_saves_the_new_order() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("movegroup");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let (a, b) = (tmp.join("ra/a.md"), tmp.join("rb/b.md"));
        for file in [&a, &b] {
            std::fs::create_dir_all(file.parent().unwrap().join(".git")).unwrap();
            std::fs::write(file, "# x\n").unwrap();
        }
        add_files("s", &[a.clone(), b.clone()], None).unwrap();

        move_group("s", "rb", 0).unwrap();
        let files: Vec<PathBuf> = load("s").unwrap().files.into_iter().map(|f| f.path).collect();
        assert_eq!(files, vec![b, a]);
        assert!(move_group("s", "missing", 0).is_err());
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn add_files_does_not_overwrite_a_set_file_it_cannot_read() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("keepbad");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let sets = tmp.join("cfg").join("sets");
        std::fs::create_dir_all(&sets).unwrap();
        let bad = sets.join("s.json");
        std::fs::write(&bad, "{ not json").unwrap();
        let a = tmp.join("a.md");
        std::fs::write(&a, "# a\n").unwrap();
        assert!(add_files("s", &[a], None).is_err());
        assert_eq!(std::fs::read_to_string(&bad).unwrap(), "{ not json");
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn add_folders_does_not_overwrite_a_set_file_it_cannot_read() {
        let _guard = ENV.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        let tmp = temp_dir("keepbadfolders");
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        let sets = tmp.join("cfg").join("sets");
        std::fs::create_dir_all(&sets).unwrap();
        let wiki = tmp.join("wiki");
        std::fs::create_dir_all(&wiki).unwrap();
        for (name, raw) in [("bad", "{ not json"), ("newer", r#"{"version":3,"files":[]}"#)] {
            let file = sets.join(format!("{name}.json"));
            std::fs::write(&file, raw).unwrap();
            assert!(add_folders(name, std::slice::from_ref(&wiki)).is_err());
            assert_eq!(std::fs::read_to_string(&file).unwrap(), raw);
        }
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }

    #[test]
    fn rejects_bad_names() {
        assert!(validate_name("../evil").is_err());
        assert!(validate_name("").is_err());
        assert!(validate_name(".hidden").is_err());
        assert!(validate_name("checkout-redesign_2").is_ok());
    }
}
