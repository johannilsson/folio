//! `folio init`: an empty sidecar.

use super::printable_line;
use crate::sidecar::Sidecar;
use std::path::Path;

/// Creates an empty sidecar for `file`, unless it has one.
///
/// # Errors
///
/// When the sidecar cannot be written.
pub fn run(file: &Path) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    if folio_path.exists() {
        return Ok(());
    }
    Sidecar::empty().save(&folio_path)?;
    println!("Created {}", printable_line(&folio_path.display().to_string()));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::AnnotationKind;
    use crate::testing::{document, new_annotation};

    #[test]
    fn creates_an_empty_sidecar() {
        let file = document("init-create", "Hello.\n");
        run(&file).unwrap();
        let s = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        assert!(s.annotations.is_empty());
    }

    #[test]
    fn leaves_an_existing_sidecar_alone() {
        let file = document("init-existing", "Hello.\n");
        super::super::annotate::run(&file, new_annotation(AnnotationKind::Highlight, "", Some("Hello"))).unwrap();
        run(&file).unwrap();
        let s = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        assert_eq!(s.annotations.len(), 1);
    }
}
