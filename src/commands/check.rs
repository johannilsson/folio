//! `folio check`: whether a sidecar is valid and its annotations anchor.

use super::{printable, printable_line, Format};
use crate::file;
use crate::sidecar::{Annotation, Sidecar};
use serde_json::json;
use std::path::Path;
use std::process;

fn warn_adjacent_sidecar(file: &Path, folio_path: &Path) {
    let mut adjacent = file.as_os_str().to_owned();
    adjacent.push(".folio");
    let adjacent = Path::new(&adjacent);
    if adjacent.exists() {
        let adjacent_canonical = adjacent.canonicalize().ok();
        let folio_canonical = folio_path.canonicalize().ok();
        if adjacent_canonical != folio_canonical {
            eprintln!(
                "warning: found adjacent sidecar {} — this file is ignored; active sidecar is {}",
                printable_line(&adjacent.display().to_string()),
                printable_line(&folio_path.display().to_string())
            );
        }
    }
}

/// Says whether the sidecar of `file` is valid and every pending annotation in it anchors in one place. Exits with 3 when not.
///
/// # Errors
///
/// None: what is wrong is printed, and the process exits.
pub fn run(file: &Path, format: Format) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    warn_adjacent_sidecar(file, &folio_path);
    let fail = |e: anyhow::Error| -> ! {
        match format {
            Format::Json => println!("{}", json!({ "valid": false, "sidecar": folio_path, "error": e.to_string() })),
            Format::Text => eprintln!("error: {}", printable(&e.to_string())),
        }
        process::exit(3);
    };
    let s = Sidecar::load(&folio_path).unwrap_or_else(|e| fail(e));

    // A document that cannot be read (gone, or not UTF-8) is an error, not one with nothing to check.
    let content = file::read(file).unwrap_or_else(|e| fail(e));
    let (unanchored, ambiguous) = (s.unanchored(&content), s.ambiguous(&content));

    if unanchored.is_empty() && ambiguous.is_empty() {
        match format {
            Format::Json => println!("{}", json!({ "valid": true, "sidecar": folio_path, "annotations": s.annotations.len() })),
            Format::Text => println!("{}  valid  ({} annotations)", printable_line(&folio_path.display().to_string()), s.annotations.len()),
        }
        return Ok(());
    }
    match format {
        Format::Json => {
            let ids = |found: &[&Annotation]| json!(found.iter().map(|a| &a.id).collect::<Vec<_>>());
            println!(
                "{}",
                json!({
                    "valid": false, "sidecar": folio_path, "annotations": s.annotations.len(),
                    "unanchorable": ids(&unanchored), "ambiguous": ids(&ambiguous),
                })
            );
        }
        Format::Text => {
            for a in &unanchored {
                let id = printable_line(&a.id);
                eprintln!("error: {id} ({}): cannot anchor — context_before + target not found in rendered document", a.kind);
            }
            for a in &ambiguous {
                let id = printable_line(&a.id);
                eprintln!("error: {id} ({}): ambiguous — context_before + target fits more than one place in the document", a.kind);
            }
        }
    }
    process::exit(3);
}
