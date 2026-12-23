//! `folio check`: whether a sidecar is valid and its annotations anchor.

use super::{printable, Format};
use crate::file;
use crate::sidecar::Sidecar;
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
                adjacent.display(),
                folio_path.display()
            );
        }
    }
}

/// Says whether the sidecar of `file` is valid and every pending annotation in it anchors. Exits with 3 when not.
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
    let unanchored = s.unanchored(&file::read(file).unwrap_or_else(|e| fail(e)));

    if unanchored.is_empty() {
        match format {
            Format::Json => println!("{}", json!({ "valid": true, "sidecar": folio_path, "annotations": s.annotations.len() })),
            Format::Text => println!("{}  valid  ({} annotations)", folio_path.display(), s.annotations.len()),
        }
        return Ok(());
    }
    match format {
        Format::Json => {
            let ids: Vec<&str> = unanchored.iter().map(|a| a.id.as_str()).collect();
            println!("{}", json!({ "valid": false, "sidecar": folio_path, "annotations": s.annotations.len(), "unanchorable": ids }));
        }
        Format::Text => {
            for a in &unanchored {
                let id = printable(&a.id);
                eprintln!("error: {id} ({}): cannot anchor — context_before + target not found in rendered document", a.kind);
            }
        }
    }
    process::exit(3);
}
