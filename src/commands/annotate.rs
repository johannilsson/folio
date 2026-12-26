//! `folio annotate`: adds one annotation, and the checks on a new one that MCP uses too.

use crate::file;
use crate::sidecar::{AnnotationKind, AnnotationSource, NewAnnotation, Sidecar};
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
    validate(&new)?;
    let folio_path = crate::location::folio_path(file);
    let mut sidecar = Sidecar::load_or_empty(&folio_path)?;
    let content = file::read(file)?;
    let annotation = sidecar.add(new);
    match annotation.anchor(&content) {
        None => anyhow::bail!("annotation cannot be anchored: context_before + target not found in {}", file.display()),
        Some(place) if !place.unique => anyhow::bail!("annotation is ambiguous in {}: {MORE_CONTEXT}", file.display()),
        Some(_) => {}
    }
    let id = annotation.id.clone();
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

/// Refuses a new annotation without a field that its kind needs, naming the option that gives it.
pub(crate) fn validate(new: &NewAnnotation) -> anyhow::Result<()> {
    // Empty is as good as missing: an empty target marks nothing, so a delete or highlight of it does
    // nothing. A replace's replacement may be empty: replacing with nothing is a deletion.
    let given = |value: &Option<String>| value.as_ref().is_some_and(|v| !v.is_empty());
    let missing = match new.kind {
        AnnotationKind::Replace | AnnotationKind::Delete | AnnotationKind::Highlight if !given(&new.target) => "--target",
        AnnotationKind::Replace if new.replacement.is_none() => "--replacement",
        AnnotationKind::Insert if !given(&new.replacement) => "--replacement",
        // Spaces are no comment either (unlike a target or an insert, where they are text).
        AnnotationKind::Comment if new.comment.as_ref().is_none_or(|c| c.trim().is_empty()) => "--comment",
        AnnotationKind::Reviewed => anyhow::bail!("kind 'reviewed' is written by the app, when a change is marked reviewed"),
        _ => return Ok(()),
    };
    anyhow::bail!("{missing} is required for kind '{}'", new.kind)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{document, new_annotation};

    /// Whether a new annotation of `kind` with these fields is valid.
    fn valid(kind: AnnotationKind, target: Option<&str>, replacement: Option<&str>, comment: Option<&str>) -> bool {
        let new = new_annotation(kind, "", target);
        validate(&NewAnnotation { replacement: replacement.map(str::to_string), comment: comment.map(str::to_string), ..new }).is_ok()
    }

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
    fn each_kind_requires_its_own_fields() {
        use AnnotationKind::*;
        assert!(!valid(Replace, Some("t"), None, None));
        assert!(!valid(Replace, None, Some("r"), None));
        assert!(valid(Replace, Some("t"), Some("r"), None));
        assert!(!valid(Delete, None, None, None));
        assert!(valid(Delete, Some("t"), None, None));
        assert!(!valid(Insert, None, None, None));
        assert!(valid(Insert, None, Some("r"), None));
        assert!(!valid(Comment, None, None, None));
        assert!(valid(Comment, None, None, Some("c")));
        assert!(!valid(Highlight, None, None, None));
        assert!(valid(Highlight, Some("t"), None, None));
    }

    #[test]
    fn an_empty_required_field_counts_as_missing() {
        use AnnotationKind::*;
        assert!(!valid(Delete, Some(""), None, None));
        assert!(!valid(Highlight, Some(""), None, None));
        assert!(!valid(Replace, Some(""), Some("r"), None));
        assert!(!valid(Insert, None, Some(""), None));
        assert!(!valid(Comment, None, None, Some("")));
        assert!(!valid(Comment, None, None, Some("  \n")));
        // Replacing with nothing is a deletion, and stays allowed.
        assert!(valid(Replace, Some("t"), Some(""), None));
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
