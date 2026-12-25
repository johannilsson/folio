//! `folio reply`: a reply on an annotation's thread.

use crate::edit::{self, Edit};
use crate::sidecar::{AnnotationSource, Sidecar};
use std::path::Path;

/// Adds a reply to the thread of the annotation `id` and prints the reply's id.
///
/// # Errors
///
/// When no annotation has the id, the reply has no text, or the sidecar cannot be read or written.
#[expect(clippy::missing_panics_doc, reason = "an added reply has an id")]
pub fn run(file: &Path, id: &str, body: &str, author: &str, source: AnnotationSource) -> anyhow::Result<()> {
    let folio_path = crate::location::folio_path(file);
    let sidecar = Sidecar::load(&folio_path)?;
    let edit = Edit::Reply { id: id.to_string(), body: body.to_string(), author: author.to_string(), source };
    let edited = edit::apply(sidecar, edit).map_err(anyhow::Error::msg)?;
    edited.sidecar.save(&folio_path)?;
    println!("{}", edited.id.expect("a reply that was added has an id"));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::AnnotationKind;
    use crate::testing::{document, new_annotation};
    use std::path::PathBuf;

    /// A document with one annotation, and that one's id.
    struct Annotated {
        file: PathBuf,
        id: String,
    }

    fn annotated(tag: &str) -> Annotated {
        let file = document(tag, "Hello world.\n");
        super::super::annotate::run(&file, new_annotation(AnnotationKind::Highlight, "", Some("Hello"))).unwrap();
        let id = Sidecar::load(&crate::location::folio_path(&file)).unwrap().annotations[0].id.clone();
        Annotated { file, id }
    }

    #[test]
    fn a_reply_joins_the_thread() {
        let Annotated { file, id } = annotated("reply-joins");
        run(&file, &id, "Because.", "me", AnnotationSource::Local).unwrap();
        let sidecar = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        let replies = &sidecar.annotations[0].replies;
        assert_eq!((replies.len(), replies[0].body.as_str(), replies[0].author.as_str()), (1, "Because.", "me"));
        assert!(replies[0].id.starts_with("reply_"));
        assert!(!sidecar.annotations[0].resolved);
    }

    #[test]
    fn replying_to_an_unknown_annotation_fails_and_writes_nothing() {
        let Annotated { file, .. } = annotated("reply-unknown");
        let err = run(&file, "nope", "x", "me", AnnotationSource::Local).unwrap_err();
        assert!(err.to_string().contains("no annotation with id nope"));
        assert!(Sidecar::load(&crate::location::folio_path(&file)).unwrap().annotations[0].replies.is_empty());
    }

    #[test]
    fn an_empty_reply_fails_and_writes_nothing() {
        let Annotated { file, id } = annotated("reply-empty");
        let folio = crate::location::folio_path(&file);
        let before = std::fs::read_to_string(&folio).unwrap();
        for body in ["", "   "] {
            let err = run(&file, &id, body, "me", AnnotationSource::Local).unwrap_err();
            assert!(err.to_string().contains("`body` is required"));
        }
        assert_eq!(std::fs::read_to_string(&folio).unwrap(), before);
    }
}
