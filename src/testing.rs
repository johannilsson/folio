//! What the unit tests share: throwaway folders and documents, and the config folder.

use crate::sidecar::{AnnotationKind, AnnotationSource, NewAnnotation};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};

/// A new, empty folder, by its canonical path.
pub fn temp_dir(tag: &str) -> PathBuf {
    static FOLDERS: AtomicU64 = AtomicU64::new(0);
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
    let name = format!("folio-{tag}-{}-{nanos}-{}", std::process::id(), FOLDERS.fetch_add(1, Ordering::Relaxed));
    let folder = std::env::temp_dir().join(name);
    std::fs::create_dir_all(&folder).unwrap();
    dunce::canonicalize(folder).unwrap()
}

/// Writes `text` to `path`, making its folder.
pub fn write(path: &Path, text: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

/// A markdown file that holds `text`, in a repo of its own.
pub fn document(tag: &str, text: &str) -> PathBuf {
    let folder = temp_dir(tag);
    std::fs::create_dir(folder.join(".git")).unwrap();
    let file = folder.join("a.md");
    std::fs::write(&file, text).unwrap();
    file
}

/// Makes `root` a checkout of the repo `repo`, on `branch`.
pub fn checkout(root: &Path, repo: &str, branch: &str) {
    write(&root.join(".git/HEAD"), &format!("ref: refs/heads/{branch}\n"));
    write(&root.join(".git/config"), &format!("[remote \"origin\"]\n\turl = git@host:team/{repo}.git\n"));
}

/// A new annotation of `kind` on `target`, after `context_before`, by an agent.
pub fn new_annotation(kind: AnnotationKind, context_before: &str, target: Option<&str>) -> NewAnnotation {
    NewAnnotation {
        kind,
        source: AnnotationSource::Agent,
        author: "bot".to_string(),
        context_before: context_before.to_string(),
        target: target.map(str::to_string),
        replacement: None,
        comment: None,
    }
}

/// A document that says `Hello world.`, with a delete of `world` by an agent and a highlight of `Hello` by the
/// local user.
pub fn annotated_document(tag: &str) -> PathBuf {
    let file = document(tag, "Hello world.\n");
    let delete = new_annotation(AnnotationKind::Delete, "Hello ", Some("world"));
    let highlight = new_annotation(AnnotationKind::Highlight, "", Some("Hello"));
    crate::commands::annotate::run(&file, delete).unwrap();
    crate::commands::annotate::run(&file, NewAnnotation { source: AnnotationSource::Local, ..highlight }).unwrap();
    file
}

/// The config folder of a test, for as long as this lives. The environment is the whole process's, so the tests that
/// have one run one at a time.
pub struct ConfigDir(#[expect(dead_code, reason = "held until the test is done")] MutexGuard<'static, ()>);

impl ConfigDir {
    pub fn set(folder: &Path) -> Self {
        static ENVIRONMENT: Mutex<()> = Mutex::new(());
        let turn = ENVIRONMENT.lock().unwrap_or_else(PoisonError::into_inner);
        std::env::set_var("FOLIO_CONFIG_DIR", folder);
        ConfigDir(turn)
    }
}

impl Drop for ConfigDir {
    fn drop(&mut self) {
        std::env::remove_var("FOLIO_CONFIG_DIR");
    }
}
