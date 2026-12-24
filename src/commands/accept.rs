//! `folio accept`: applies pending annotations to the markdown.

use super::{printable, Run, Selection};
use crate::accept::{apply_ops, compute_ops, resolve};
use crate::file;
use crate::sidecar::{Decision, Sidecar};
use std::path::Path;
use std::process;

/// Accepts the selected annotations and writes what they change in the markdown. A dry run only prints the changes.
/// Exits with 1 when none match and with 2 when one cannot be applied.
///
/// # Errors
///
/// When the sidecar or the markdown cannot be read or written.
pub fn run(file: &Path, selection: &Selection, run: Run) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    let mut sidecar = Sidecar::load(&folio_path)?;
    let doc = file::read(file)?;
    let indices = selection.indices(&sidecar);

    let ops = compute_ops(&doc, &sidecar, &indices).unwrap_or_else(|message| {
        eprintln!("{}", printable(&message));
        process::exit(2);
    });

    if run == Run::Dry {
        for op in &ops {
            println!("  [{}..{}] → {:?}", op.range.start, op.range.end, op.text);
        }
        return Ok(());
    }

    // Accepting only comments and highlights changes nothing in the markdown: leave the file alone.
    if !ops.is_empty() {
        std::fs::write(file, apply_ops(&doc, ops))?;
    }

    resolve(&mut sidecar, &indices, Decision::Accept);
    sidecar.save(&folio_path)?;

    println!("accepted {} annotation(s)", indices.len());
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::{AnnotationSource, ResolvedAs};
    use crate::testing::annotated_document;

    #[test]
    fn accepting_by_id_edits_the_file_and_resolves_only_that_annotation() {
        let file = annotated_document("accept-by-id");
        let folio = crate::location::folio_path(&file);
        let id = Sidecar::load(&folio).unwrap().annotations[0].id.clone();

        run(&file, &Selection::One(id), Run::Write).unwrap();

        assert_eq!(std::fs::read_to_string(&file).unwrap(), "Hello .\n");
        let s = Sidecar::load(&folio).unwrap();
        assert!(s.annotations[0].resolved);
        assert_eq!(s.annotations[0].resolved_as, Some(ResolvedAs::Accepted));
        assert!(!s.annotations[1].resolved);
    }

    #[test]
    fn all_with_a_source_filter_accepts_only_that_source() {
        let file = annotated_document("accept-source");
        let folio = crate::location::folio_path(&file);

        run(&file, &Selection::All(Some(AnnotationSource::Local)), Run::Write).unwrap();

        // The local highlight is resolved; the agent's delete is untouched and the text unchanged.
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "Hello world.\n");
        let s = Sidecar::load(&folio).unwrap();
        let resolved: Vec<bool> = s.annotations.iter().map(|a| a.resolved).collect();
        assert_eq!(resolved, vec![false, true]);
    }

    #[test]
    fn accepting_only_a_highlight_does_not_write_the_markdown() {
        let file = annotated_document("accept-no-write");
        let folio = crate::location::folio_path(&file);
        let old = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_000_000);
        std::fs::File::options().write(true).open(&file).unwrap().set_modified(old).unwrap();

        run(&file, &Selection::All(Some(AnnotationSource::Local)), Run::Write).unwrap();

        assert_eq!(std::fs::metadata(&file).unwrap().modified().unwrap(), old);
        assert!(Sidecar::load(&folio).unwrap().annotations[1].resolved);
    }

    #[test]
    fn dry_run_leaves_the_file_and_sidecar_untouched() {
        let file = annotated_document("accept-dry");
        let folio = crate::location::folio_path(&file);

        run(&file, &Selection::All(None), Run::Dry).unwrap();

        assert_eq!(std::fs::read_to_string(&file).unwrap(), "Hello world.\n");
        assert!(Sidecar::load(&folio).unwrap().annotations.iter().all(|a| !a.resolved));
    }
}
