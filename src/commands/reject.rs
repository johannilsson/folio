//! `folio reject`: resolves pending annotations without applying them.

use super::{printable_line, Run, Selection};
use crate::accept::resolve;
use crate::sidecar::{Decision, Sidecar};
use std::path::Path;

/// Rejects the selected annotations. A dry run only prints them. Exits with 1 when none match.
///
/// # Errors
///
/// When the sidecar cannot be read or written.
pub fn run(file: &Path, selection: &Selection, run: Run) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    let mut sidecar = Sidecar::load(&folio_path)?;
    let indices = selection.indices(&sidecar);

    if run == Run::Dry {
        for &index in &indices {
            println!("  would reject {}", printable_line(&sidecar.annotations[index].id));
        }
        return Ok(());
    }

    resolve(&mut sidecar, &indices, Decision::Reject);
    sidecar.save(&folio_path)?;

    println!("rejected {} annotation(s)", indices.len());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::{AnnotationSource, ResolvedAs};
    use crate::testing::annotated_document;

    #[test]
    fn rejecting_by_id_resolves_only_that_annotation() {
        let file = annotated_document("reject-by-id");
        let folio = crate::location::folio_path(&file);
        let id = Sidecar::load(&folio).unwrap().annotations[0].id.clone();

        run(&file, &Selection::One(id), Run::Write).unwrap();

        let s = Sidecar::load(&folio).unwrap();
        assert!(s.annotations[0].resolved);
        assert_eq!(s.annotations[0].resolved_as, Some(ResolvedAs::Rejected));
        assert!(s.annotations[0].resolved_at.is_some());
        assert!(!s.annotations[1].resolved);
    }

    #[test]
    fn all_with_a_source_filter_rejects_only_that_source() {
        let file = annotated_document("reject-source");
        let folio = crate::location::folio_path(&file);

        run(&file, &Selection::All(Some(AnnotationSource::Agent)), Run::Write).unwrap();

        let s = Sidecar::load(&folio).unwrap();
        let resolved: Vec<bool> = s.annotations.iter().map(|a| a.resolved).collect();
        assert_eq!(resolved, vec![true, false]);
    }

    #[test]
    fn dry_run_leaves_the_sidecar_untouched() {
        let file = annotated_document("reject-dry");
        let folio = crate::location::folio_path(&file);

        run(&file, &Selection::All(None), Run::Dry).unwrap();

        let s = Sidecar::load(&folio).unwrap();
        assert!(s.annotations.iter().all(|a| !a.resolved));
    }
}
