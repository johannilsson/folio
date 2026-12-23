//! `folio annotate`: adds one annotation, and the checks on its fields that MCP uses too.

use crate::sidecar::{fresh_id, Annotation, AnnotationKind, AnnotationSource, Sidecar};
use std::path::Path;

/// Adds an annotation to the sidecar of `file`, once it is known to anchor there, and prints its id.
///
/// # Errors
///
/// When the kind or the source is unknown, a field the kind needs is missing, the annotation does not anchor, or a
/// file cannot be read or written.
#[expect(clippy::too_many_arguments, reason = "one for each option of the command")]
pub fn run(
    file: &Path,
    kind: &str,
    context_before: &str,
    target: Option<&str>,
    replacement: Option<&str>,
    comment: Option<&str>,
    author: &str,
    source: &str,
) -> anyhow::Result<()> {
    let kind = parse_kind(kind)?;
    let source = parse_source(source)?;

    validate_fields(&kind, target, replacement, comment)?;

    let folio_path = crate::location::folio_path(file);
    let mut sidecar = if folio_path.exists() { Sidecar::load(&folio_path)? } else { Sidecar::empty() };

    let id = fresh_id(|c| sidecar.annotations.iter().any(|a| a.id == c), "ann_");
    let annotation = Annotation::pending(
        id.clone(),
        kind,
        source,
        author.to_string(),
        context_before.to_string(),
        target.map(str::to_string),
        replacement.map(str::to_string),
        comment.map(str::to_string),
    );

    let content = std::fs::read_to_string(file).map_err(|e| anyhow::anyhow!("cannot read {}: {}", file.display(), e))?;
    if annotation.anchor(&content).is_none() {
        anyhow::bail!("annotation cannot be anchored: context_before + target not found in {}", file.display());
    }

    if let Some(parent) = folio_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    sidecar.annotations.push(annotation);
    sidecar.save(&folio_path)?;
    println!("{id}");
    Ok(())
}

pub(crate) fn parse_kind(s: &str) -> anyhow::Result<AnnotationKind> {
    match s {
        "replace" => Ok(AnnotationKind::Replace),
        "delete" => Ok(AnnotationKind::Delete),
        "insert" => Ok(AnnotationKind::Insert),
        "comment" => Ok(AnnotationKind::Comment),
        "highlight" => Ok(AnnotationKind::Highlight),
        _ => anyhow::bail!("unknown kind '{s}'; expected replace, delete, insert, comment, or highlight"),
    }
}

pub(crate) fn parse_source(s: &str) -> anyhow::Result<AnnotationSource> {
    match s {
        "local" => Ok(AnnotationSource::Local),
        "agent" => Ok(AnnotationSource::Agent),
        "github" => Ok(AnnotationSource::Github),
        "gitlab" => Ok(AnnotationSource::Gitlab),
        _ => anyhow::bail!("unknown source '{s}'; expected local, agent, github, or gitlab"),
    }
}

pub(crate) fn validate_fields(
    kind: &AnnotationKind,
    target: Option<&str>,
    replacement: Option<&str>,
    comment: Option<&str>,
) -> anyhow::Result<()> {
    // Empty is as good as missing: an empty target marks nothing, so a delete or highlight of it does
    // nothing. A replace's replacement may be empty: replacing with nothing is a deletion.
    let given = |value: Option<&str>| value.is_some_and(|v| !v.is_empty());
    match kind {
        AnnotationKind::Replace => {
            if !given(target) {
                anyhow::bail!("--target is required for kind 'replace'");
            }
            if replacement.is_none() {
                anyhow::bail!("--replacement is required for kind 'replace'");
            }
        }
        AnnotationKind::Delete => {
            if !given(target) {
                anyhow::bail!("--target is required for kind 'delete'");
            }
        }
        AnnotationKind::Insert => {
            if !given(replacement) {
                anyhow::bail!("--replacement is required for kind 'insert'");
            }
        }
        AnnotationKind::Comment => {
            // Spaces are no comment either (unlike a target or an insert, where they are text).
            if comment.is_none_or(|c| c.trim().is_empty()) {
                anyhow::bail!("--comment is required for kind 'comment'");
            }
        }
        AnnotationKind::Highlight => {
            if !given(target) {
                anyhow::bail!("--target is required for kind 'highlight'");
            }
        }
        // `parse_kind` never gives it: only the app marks a change reviewed.
        AnnotationKind::Reviewed => anyhow::bail!("kind 'reviewed' is written by the app, when a change is marked reviewed"),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "folio-annotate-{}-{}-{}",
            tag,
            std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dunce::canonicalize(dir).unwrap()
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
        assert!(validate_fields(&Replace, Some("t"), None, None).is_err());
        assert!(validate_fields(&Replace, None, Some("r"), None).is_err());
        assert!(validate_fields(&Replace, Some("t"), Some("r"), None).is_ok());
        assert!(validate_fields(&Delete, None, None, None).is_err());
        assert!(validate_fields(&Delete, Some("t"), None, None).is_ok());
        assert!(validate_fields(&Insert, None, None, None).is_err());
        assert!(validate_fields(&Insert, None, Some("r"), None).is_ok());
        assert!(validate_fields(&Comment, None, None, None).is_err());
        assert!(validate_fields(&Comment, None, None, Some("c")).is_ok());
        assert!(validate_fields(&Highlight, None, None, None).is_err());
        assert!(validate_fields(&Highlight, Some("t"), None, None).is_ok());
    }

    #[test]
    fn an_empty_required_field_counts_as_missing() {
        use AnnotationKind::*;
        assert!(validate_fields(&Delete, Some(""), None, None).is_err());
        assert!(validate_fields(&Highlight, Some(""), None, None).is_err());
        assert!(validate_fields(&Replace, Some(""), Some("r"), None).is_err());
        assert!(validate_fields(&Insert, None, Some(""), None).is_err());
        assert!(validate_fields(&Comment, None, None, Some("")).is_err());
        assert!(validate_fields(&Comment, None, None, Some("  \n")).is_err());
        // Replacing with nothing is a deletion, and stays allowed.
        assert!(validate_fields(&Replace, Some("t"), Some(""), None).is_ok());
    }

    #[test]
    fn an_unanchorable_annotation_is_not_written_to_the_sidecar() {
        let tmp = temp_dir("unanchored");
        std::fs::create_dir_all(tmp.join(".git")).unwrap();
        let file = tmp.join("a.md");
        std::fs::write(&file, "Hello world.\n").unwrap();

        let err = run(&file, "delete", "Hello ", Some("nowhere"), None, None, "me", "local").unwrap_err();
        assert!(err.to_string().contains("cannot be anchored"));
        let folio_path = crate::location::folio_path(&file);
        assert!(!folio_path.exists());
        assert!(!folio_path.parent().unwrap().exists(), "no empty .folio dir left behind");
    }

    #[test]
    fn an_anchorable_annotation_is_saved() {
        let tmp = temp_dir("anchored");
        std::fs::create_dir_all(tmp.join(".git")).unwrap();
        let file = tmp.join("a.md");
        std::fs::write(&file, "Hello world.\n").unwrap();

        run(&file, "delete", "Hello ", Some("world"), None, None, "me", "agent").unwrap();
        let sidecar = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        assert_eq!(sidecar.annotations.len(), 1);
        assert_eq!(sidecar.annotations[0].target.as_deref(), Some("world"));
    }
}
