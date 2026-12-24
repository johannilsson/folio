//! `folio review`: the pending annotations of a file.

use crate::file;
use crate::sidecar::{Annotation, AnnotationKind, AnnotationSource, Sidecar};
use serde_json::json;
use std::path::Path;

/// How `folio review` prints the annotations.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Output {
    /// Lines for a person.
    Text,
    /// JSON, as the sidecar has them.
    Json,
    /// JSON, with where each one anchors.
    JsonWithPositions,
}

/// Unresolved annotations, narrowed by kind (its name) and source when given.
fn pending<'a>(sidecar: &'a Sidecar, kind: Option<&str>, source: Option<AnnotationSource>) -> Vec<&'a Annotation> {
    sidecar
        .pending()
        .filter(|a| kind.is_none_or(|kind| a.kind.name() == kind))
        .filter(|a| source.is_none_or(|source| a.source == source))
        .collect()
}

/// An annotation as JSON, with where it anchors in `content`: `anchored`, and when it does,
/// the `start` and `end` byte offsets into the file (equal for a comment or an insertion).
fn with_position(ann: &Annotation, content: &str) -> serde_json::Value {
    let mut value = serde_json::to_value(ann).expect("an annotation is JSON");
    let span = ann.anchor(content);
    value["anchored"] = json!(span.is_some());
    if let Some((start, end)) = span {
        value["start"] = json!(start);
        value["end"] = json!(end);
    }
    value
}

/// Prints the pending annotations of `file`, narrowed by kind and source when given.
///
/// # Errors
///
/// When the sidecar cannot be read, or for the positions the markdown.
pub fn run(file: &Path, kind: Option<&str>, source: Option<AnnotationSource>, output: Output) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    let sidecar = Sidecar::load(&folio_path)?;

    let pending = pending(&sidecar, kind, source);

    match output {
        Output::Text => print_text(file, &pending),
        Output::Json => println!("{}", serde_json::to_string_pretty(&pending)?),
        Output::JsonWithPositions => {
            let content = file::read(file)?;
            let located: Vec<_> = pending.iter().map(|a| with_position(a, &content)).collect();
            println!("{}", serde_json::to_string_pretty(&located)?);
        }
    }
    Ok(())
}

fn print_text(file: &Path, pending: &[&Annotation]) {
    println!("{}  ·  {} pending annotations\n", file::title(file), pending.len());

    for ann in pending {
        let author_str = format!("{}/{}", ann.source, ann.author);
        println!("  {}  {}   {}", ann.id, ann.kind, author_str);

        match ann.kind {
            AnnotationKind::Replace => {
                if let Some(t) = &ann.target {
                    println!("  ❝ …{t}❞");
                }
                if let Some(r) = &ann.replacement {
                    println!("  → {r}");
                }
            }
            AnnotationKind::Delete => {
                if let Some(t) = &ann.target {
                    println!("  ❝ …{t}❞");
                }
            }
            AnnotationKind::Insert => {
                if let Some(r) = &ann.replacement {
                    println!("  + {r}");
                }
            }
            AnnotationKind::Comment | AnnotationKind::Highlight | AnnotationKind::Reviewed => {
                println!("  ❝ {}…❞", ann.context_before.chars().take(60).collect::<String>());
            }
        }

        if let Some(c) = &ann.comment {
            println!("  {c}");
        }
        println!();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::annotated_document;

    /// A delete of `world`, a highlight of `Hello`, and a resolved copy of the delete.
    fn sidecar(tag: &str) -> Sidecar {
        let mut s = Sidecar::load(&crate::location::folio_path(&annotated_document(tag))).unwrap();
        s.annotations.push(s.annotations[0].clone());
        s.annotations[2].resolved = true;
        s
    }

    #[test]
    fn resolved_annotations_are_never_listed() {
        let s = sidecar("resolved");
        assert_eq!(pending(&s, None, None).len(), 2);
    }

    #[test]
    fn kind_and_source_filters_narrow_the_list() {
        let s = sidecar("filters");
        assert_eq!(pending(&s, Some("delete"), None).len(), 1);
        assert_eq!(pending(&s, None, Some(AnnotationSource::Local)).len(), 1);
        assert!(pending(&s, Some("delete"), Some(AnnotationSource::Local)).is_empty());
        assert!(pending(&s, Some("bogus"), None).is_empty());
    }

    #[test]
    fn a_position_is_the_byte_span_of_the_target() {
        let s = sidecar("positions");
        let doc = "Hello world.\n";
        let delete = with_position(&s.annotations[0], doc);
        assert_eq!((delete["anchored"].as_bool(), delete["start"].as_u64(), delete["end"].as_u64()), (Some(true), Some(6), Some(11)));
        assert_eq!(delete["id"], s.annotations[0].id);
    }

    #[test]
    fn an_annotation_that_no_longer_anchors_has_no_span() {
        let s = sidecar("unanchored");
        let value = with_position(&s.annotations[0], "Something else entirely.\n");
        assert_eq!(value["anchored"], false);
        assert!(value.get("start").is_none() && value.get("end").is_none());
    }
}
