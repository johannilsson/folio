//! `folio check`: whether a sidecar is valid and its annotations anchor.

use crate::sidecar::Sidecar;
use serde_json::json;
use std::path::Path;
use std::process;

fn warn_adjacent_sidecar(file: &Path, folio_path: &Path) {
    let ext = file.extension().unwrap_or_default().to_string_lossy();
    let adjacent = file.with_extension(format!("{ext}.folio"));
    if adjacent.exists() {
        let adjacent_canonical = adjacent.canonicalize().ok();
        let folio_canonical = folio_path.canonicalize().ok();
        if adjacent_canonical != folio_canonical {
            eprintln!(
                "warning: found adjacent sidecar {} — this file is ignored; active sidecar is {}",
                adjacent.display(),
                folio_path.display()
            );
        }
    }
}

/// `(id, kind)` of every unresolved annotation that cannot be anchored in `content`.
fn unanchorable(s: &Sidecar, content: &str) -> Vec<(String, String)> {
    s.annotations.iter().filter(|a| !a.resolved && a.anchor(content).is_none()).map(|a| (a.id.clone(), a.kind.to_string())).collect()
}

/// The markdown the annotations anchor in. One that cannot be read (gone, or not UTF-8) is an
/// error, not a document with nothing to check: none of its annotations can anchor.
fn document(file: &Path) -> anyhow::Result<String> {
    std::fs::read_to_string(file).map_err(|e| anyhow::anyhow!("cannot read {}: {}", file.display(), e))
}

/// Says whether the sidecar of `file` is valid and every pending annotation in it anchors. Exits with 3 when not.
///
/// # Errors
///
/// None: what is wrong is printed, and the process exits.
pub fn run(file: &Path, json: bool) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    warn_adjacent_sidecar(file, &folio_path);
    let fail = |e: anyhow::Error| -> ! {
        if json {
            println!("{}", json!({ "valid": false, "sidecar": folio_path, "error": e.to_string() }));
        } else {
            eprintln!("error: {e}");
        }
        process::exit(3);
    };
    let s = Sidecar::load(&folio_path).unwrap_or_else(|e| fail(e));

    // Check that every unresolved annotation can anchor in the source document.
    let unanchorable = unanchorable(&s, &document(file).unwrap_or_else(|e| fail(e)));

    if unanchorable.is_empty() {
        if json {
            println!("{}", json!({ "valid": true, "sidecar": folio_path, "annotations": s.annotations.len() }));
        } else {
            println!("{}  valid  ({} annotations)", folio_path.display(), s.annotations.len());
        }
        Ok(())
    } else {
        if json {
            let ids: Vec<&str> = unanchorable.iter().map(|(id, _)| id.as_str()).collect();
            println!("{}", json!({ "valid": false, "sidecar": folio_path, "annotations": s.annotations.len(), "unanchorable": ids }));
        } else {
            for (id, kind) in &unanchorable {
                eprintln!("error: {id} ({kind}): cannot anchor — context_before + target not found in rendered document");
            }
        }
        process::exit(3);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sidecar(tag: &str) -> Sidecar {
        let dir = std::env::temp_dir().join(format!("folio-check-{}-{}", tag, std::process::id()));
        std::fs::create_dir_all(dir.join(".git")).unwrap();
        let file = dir.join("a.md");
        std::fs::write(&file, "Hello world.\n").unwrap();
        let _ = std::fs::remove_file(crate::location::folio_path(&file));
        super::super::annotate::run(&file, "delete", "Hello ", Some("world"), None, None, "bot", "agent").unwrap();
        Sidecar::load(&crate::location::folio_path(&file)).unwrap()
    }

    #[test]
    fn anchorable_annotations_are_not_reported() {
        let s = sidecar("ok");
        assert_eq!(unanchorable(&s, "Hello world.\n"), []);
    }

    #[test]
    fn an_unresolved_annotation_missing_from_the_document_is_reported() {
        let s = sidecar("missing");
        let found = unanchorable(&s, "Something else entirely.\n");
        assert_eq!(found, vec![(s.annotations[0].id.clone(), "delete".to_string())]);
    }

    #[test]
    fn a_document_that_cannot_be_read_is_an_error_naming_it() {
        let dir = std::env::temp_dir().join(format!("folio-check-unreadable-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let gone = dir.join("gone.md");
        let _ = std::fs::remove_file(&gone);
        assert!(document(&gone).unwrap_err().to_string().contains("gone.md"));
        let binary = dir.join("binary.md");
        std::fs::write(&binary, b"Hello \xff world.\n").unwrap();
        assert!(document(&binary).is_err());
    }

    #[test]
    fn resolved_annotations_are_not_checked() {
        let mut s = sidecar("resolved");
        s.annotations[0].resolved = true;
        assert_eq!(unanchorable(&s, "Something else entirely.\n"), []);
    }
}
