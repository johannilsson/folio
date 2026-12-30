//! `folio annotate`: adds one annotation.

use crate::file;
use crate::sidecar::{AddProblem, AnnotationKind, AnnotationSource, NewAnnotation, Sidecar};
use std::path::Path;

/// What to do about a new annotation that fits more than one place.
pub(crate) const MORE_CONTEXT: &str = "context_before + target is there more than once. Start context_before earlier, or \
                                       near the start of the document, take a longer target";

/// Adds an annotation to the sidecar of `file`, once it is known to anchor there, and prints its id.
///
/// # Errors
///
/// When a field the kind needs is missing, the annotation does not anchor or is ambiguous, or a file cannot be read or written.
pub fn run(file: &Path, new: NewAnnotation) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    let mut sidecar = Sidecar::load_or_empty(&folio_path)?;
    let content = file::read(file)?;
    let added = sidecar.add_checked(new, &content).map_err(|problem| match problem {
        AddProblem::Missing { .. } => anyhow::anyhow!("--{problem}"),
        AddProblem::AppOnly => anyhow::anyhow!("{problem}"),
        AddProblem::NotFound => anyhow::anyhow!("annotation cannot be anchored: context_before + target not found in {}", file.display()),
        AddProblem::Ambiguous => anyhow::anyhow!("annotation is ambiguous in {}: {MORE_CONTEXT}", file.display()),
    })?;
    let id = added.id.clone();
    sidecar.save(&folio_path)?;
    println!("{id}");
    Ok(())
}

/// The kind called `name`, one that is written with `folio annotate`.
///
/// # Errors
///
/// When there is none.
pub fn parse_kind(name: &str) -> anyhow::Result<AnnotationKind> {
    // Only the app marks a change reviewed.
    AnnotationKind::from_name(name)
        .filter(|kind| *kind != AnnotationKind::Reviewed)
        .ok_or_else(|| anyhow::anyhow!("unknown kind '{name}'; expected replace, delete, insert, comment, or highlight"))
}

/// The source called `name`.
///
/// # Errors
///
/// When there is none.
pub fn parse_source(name: &str) -> anyhow::Result<AnnotationSource> {
    AnnotationSource::from_name(name).ok_or_else(|| anyhow::anyhow!("unknown source '{name}'; expected local, agent, github, or gitlab"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{document, new_annotation};

    #[test]
    fn parse_kind_and_source_reject_unknown_values() {
        assert!(parse_kind("replace").is_ok());
        assert!(parse_kind("highlight").is_ok());
        assert!(parse_kind("bogus").is_err());
        assert!(parse_source("agent").is_ok());
        assert!(parse_source("gitlab").is_ok());
        assert!(parse_source("bogus").is_err());
    }

    #[test]
    fn a_missing_field_is_named_by_its_option() {
        let file = document("missing-option", "Hello world.\n");

        let err = run(&file, new_annotation(AnnotationKind::Delete, "Hello ", None)).unwrap_err();
        assert_eq!(err.to_string(), "--target is required for kind 'delete'");
        assert!(!crate::location::folio_path(&file).exists());
    }

    #[test]
    fn an_unanchorable_annotation_is_not_written_to_the_sidecar() {
        let file = document("unanchored", "Hello world.\n");

        let err = run(&file, new_annotation(AnnotationKind::Delete, "Hello ", Some("nowhere"))).unwrap_err();
        assert!(err.to_string().contains("cannot be anchored"));
        let folio_path = crate::location::folio_path(&file);
        assert!(!folio_path.exists());
        assert!(!folio_path.parent().unwrap().exists(), "no empty .folio dir left behind");
    }

    #[test]
    fn an_anchorable_annotation_is_saved() {
        let file = document("anchored", "Hello world.\n");

        run(&file, new_annotation(AnnotationKind::Delete, "Hello ", Some("world"))).unwrap();
        let sidecar = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        assert_eq!(sidecar.annotations.len(), 1);
        assert_eq!(sidecar.annotations[0].target.as_deref(), Some("world"));
    }

    #[test]
    fn an_unknown_kind_or_source_is_refused_with_the_ones_there_are() {
        assert_eq!(parse_kind("insert").unwrap(), AnnotationKind::Insert);
        assert_eq!(parse_source("gitlab").unwrap(), AnnotationSource::Gitlab);
        assert!(parse_kind("bogus").unwrap_err().to_string().contains("replace, delete, insert"));
        // The app's own kind is not one to write.
        assert!(parse_kind("reviewed").is_err());
        assert!(parse_source("bogus").unwrap_err().to_string().contains("local, agent"));
    }
}
