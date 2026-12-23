//! Edits made from the editor, one action at a time: resolving, adding a comment, replying
//! and editing a comment. Undo puts the annotation back as it was (`Restore`, or `Remove` for
//! one that did not exist). The app applies every action to the sidecar as it is on disk
//! (never to a copy of its own), so what an agent wrote in the meantime survives. Accepting
//! is separate: it also patches the markdown (`commands::accept`).

use crate::sidecar::{fresh_id, now_iso8601, Annotation, AnnotationKind, AnnotationSource, ResolvedAs, Sidecar, ThreadReply};
use serde::{Deserialize, Serialize};

/// One action of the reader's.
#[derive(Debug, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Edit {
    /// Reject a suggestion or dismiss a comment: the annotation stays in the file, resolved.
    Resolve {
        /// The annotation to resolve.
        id: String,
    },
    /// Put an annotation back exactly as given: replaces the one with its id, or adds it.
    Restore {
        /// The annotation as it was.
        annotation: Annotation,
    },
    /// A new comment from the reader. Its id and time are assigned here.
    AddComment {
        /// The text just before the place it is about.
        context_before: String,
        /// The text it is about, none for a comment on a place.
        #[serde(default)]
        target: Option<String>,
        /// What it says.
        comment: String,
        /// Who wrote it.
        author: String,
        /// Where it was written.
        source: AnnotationSource,
    },
    /// The reader kept a change in the file since its last commit. The entry is written already resolved,
    /// so it is nobody's to deal with; `target` is the changed text, none for text taken out. Its id and
    /// time are assigned here. Undo is `Remove`.
    MarkReviewed {
        /// The text just before the change.
        context_before: String,
        /// The changed text.
        #[serde(default)]
        target: Option<String>,
        /// Who kept it.
        author: String,
    },
    /// Undo of `AddComment` and `MarkReviewed`.
    Remove {
        /// The annotation to take out.
        id: String,
    },
    /// A reply on a thread. Its id and time are assigned here.
    Reply {
        /// The annotation to reply on.
        id: String,
        /// What the reply says.
        body: String,
        /// Who wrote it.
        author: String,
        /// Where it was written.
        source: AnnotationSource,
    },
    /// New text for an annotation's comment.
    EditComment {
        /// The annotation to change.
        id: String,
        /// What its comment says from now on.
        comment: String,
    },
}

/// The sidecar after an edit, and the id of what the edit created (an annotation or a reply).
#[derive(Debug, Serialize)]
pub struct Edited {
    /// The sidecar after the edit.
    pub sidecar: Sidecar,
    /// What the edit created, if anything.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
}

fn find<'a>(sidecar: &'a mut Sidecar, id: &str) -> Result<&'a mut Annotation, String> {
    sidecar.annotations.iter_mut().find(|a| a.id == id).ok_or_else(|| format!("no annotation with id {id}"))
}

/// Applies `edit` to `sidecar`.
///
/// # Errors
///
/// When no annotation has the id, or a comment or a reply has no text.
pub fn apply(mut sidecar: Sidecar, edit: Edit) -> Result<Edited, String> {
    let mut created = None;
    match edit {
        Edit::Resolve { id } => {
            let ann = find(&mut sidecar, &id)?;
            // Already resolved (say, accepted by the CLI while the card was still showing): keep how.
            if ann.resolved {
                return Ok(Edited { sidecar, id: None });
            }
            ann.resolved = true;
            ann.resolved_as = Some(ResolvedAs::outcome(&ann.kind, false));
            ann.resolved_at = Some(now_iso8601());
        }
        Edit::Restore { annotation } => match sidecar.annotations.iter_mut().find(|a| a.id == annotation.id) {
            Some(slot) => *slot = annotation,
            None => sidecar.annotations.push(annotation),
        },
        Edit::AddComment { context_before, target, comment, author, source } => {
            if comment.trim().is_empty() {
                return Err("`comment` is required (a comment with some text)".into());
            }
            let id = fresh_id(|c| sidecar.annotations.iter().any(|a| a.id == c), "ann_");
            sidecar.annotations.push(Annotation::pending(
                id.clone(),
                AnnotationKind::Comment,
                source,
                author,
                context_before,
                target,
                None,
                Some(comment),
            ));
            created = Some(id);
        }
        Edit::MarkReviewed { context_before, target, author } => {
            let id = fresh_id(|c| sidecar.annotations.iter().any(|a| a.id == c), "ann_");
            let mut entry = Annotation::pending(
                id.clone(),
                AnnotationKind::Reviewed,
                AnnotationSource::Local,
                author,
                context_before,
                target,
                None,
                None,
            );
            entry.resolved = true;
            entry.resolved_as = Some(ResolvedAs::Accepted);
            entry.resolved_at = Some(entry.created.clone());
            sidecar.annotations.push(entry);
            created = Some(id);
        }
        Edit::Remove { id } => {
            let before = sidecar.annotations.len();
            sidecar.annotations.retain(|a| a.id != id);
            if sidecar.annotations.len() == before {
                return Err(format!("no annotation with id {id}"));
            }
        }
        Edit::Reply { id, body, author, source } => {
            if body.trim().is_empty() {
                return Err("`body` is required (a reply with some text)".into());
            }
            let ann = find(&mut sidecar, &id)?;
            let reply_id = fresh_id(|c| ann.replies.iter().any(|r| r.id == c), "reply_");
            ann.replies.push(ThreadReply { id: reply_id.clone(), author, source, body, created: now_iso8601() });
            created = Some(reply_id);
        }
        Edit::EditComment { id, comment } => {
            let ann = find(&mut sidecar, &id)?;
            // A suggestion's note may be cleared; a comment is nothing without its text.
            if ann.kind == AnnotationKind::Comment && comment.trim().is_empty() {
                return Err("`comment` is required (a comment with some text)".into());
            }
            ann.comment = Some(comment);
        }
    }
    Ok(Edited { sidecar, id: created })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sidecar() -> Sidecar {
        serde_json::from_str(
            r#"{"version":1,"annotations":[
              {"id":"c1","kind":"comment","source":"agent","author":"a","context_before":"x","target":"y","comment":"hm","created":"2026-01-01T00:00:00Z","resolved":false},
              {"id":"r1","kind":"replace","source":"agent","author":"a","context_before":"x","target":"y","replacement":"z","created":"2026-01-01T00:00:00Z","resolved":false}
            ]}"#,
        )
        .unwrap()
    }

    fn edit(json: &str) -> Edit {
        serde_json::from_str(json).unwrap()
    }

    #[test]
    fn a_comment_is_dismissed_and_a_suggestion_rejected() {
        let out = apply(sidecar(), edit(r#"{"op":"resolve","id":"c1"}"#)).unwrap().sidecar;
        let out = apply(out, edit(r#"{"op":"resolve","id":"r1"}"#)).unwrap().sidecar;
        assert_eq!(out.annotations[0].resolved_as, Some(ResolvedAs::Dismissed));
        assert_eq!(out.annotations[1].resolved_as, Some(ResolvedAs::Rejected));
        assert!(out.annotations.iter().all(|a| a.resolved && a.resolved_at.is_some()));
    }

    #[test]
    fn resolving_an_already_resolved_annotation_keeps_its_outcome() {
        let mut s = sidecar();
        s.annotations[1].resolved = true;
        s.annotations[1].resolved_as = Some(ResolvedAs::Accepted);
        s.annotations[1].resolved_at = Some("2026-01-02T00:00:00Z".into());
        let out = apply(s, edit(r#"{"op":"resolve","id":"r1"}"#)).unwrap().sidecar;
        assert_eq!(out.annotations[1].resolved_as, Some(ResolvedAs::Accepted));
        assert_eq!(out.annotations[1].resolved_at.as_deref(), Some("2026-01-02T00:00:00Z"));
    }

    #[test]
    fn restoring_puts_an_annotation_back_as_it_was() {
        let before = sidecar().annotations[1].clone();
        let resolved = apply(sidecar(), edit(r#"{"op":"resolve","id":"r1"}"#)).unwrap().sidecar;
        assert!(resolved.annotations[1].resolved);
        let out = apply(resolved, Edit::Restore { annotation: before.clone() }).unwrap().sidecar;
        assert_eq!(serde_json::to_value(&out.annotations[1]).unwrap(), serde_json::to_value(&before).unwrap());
        // One that is gone is added again; order of the others is kept.
        let removed = apply(out, Edit::Remove { id: "c1".into() }).unwrap().sidecar;
        let back = apply(removed, Edit::Restore { annotation: sidecar().annotations[0].clone() }).unwrap().sidecar;
        assert_eq!(back.annotations.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(), ["r1", "c1"]);
    }

    #[test]
    fn a_new_comment_gets_an_id_and_removing_it_undoes_the_add() {
        let added = apply(
            sidecar(),
            edit(r#"{"op":"add_comment","context_before":"a ","target":"b","comment":"note","author":"me","source":"local"}"#),
        )
        .unwrap();
        let id = added.id.clone().unwrap();
        assert!(id.starts_with("ann_") && id.len() == 12);
        let ann = added.sidecar.annotations.last().unwrap();
        assert_eq!((ann.id.as_str(), ann.kind.clone(), ann.resolved), (id.as_str(), AnnotationKind::Comment, false));
        assert_eq!(ann.comment.as_deref(), Some("note"));
        let out = apply(added.sidecar, Edit::Remove { id }).unwrap().sidecar;
        assert_eq!(out.annotations.len(), 2);
    }

    #[test]
    fn a_change_marked_reviewed_is_written_resolved_and_removing_it_undoes_the_mark() {
        let added = apply(sidecar(), edit(r#"{"op":"mark_reviewed","context_before":"a ","target":"b","author":"me"}"#)).unwrap();
        let id = added.id.clone().unwrap();
        let ann = added.sidecar.annotations.last().unwrap();
        assert_eq!(ann.kind, AnnotationKind::Reviewed);
        // Nobody's to deal with: resolved from the start, so it is never pending.
        assert!(ann.resolved && ann.resolved_at.is_some());
        assert_eq!((ann.target.as_deref(), ann.context_before.as_str()), (Some("b"), "a "));
        assert_eq!(added.sidecar.annotations.iter().filter(|a| !a.resolved).count(), 2);
        // Written as "reviewed" and read back the same.
        let text = serde_json::to_string(&added.sidecar).unwrap();
        assert!(text.contains(r#""kind":"reviewed""#));
        assert_eq!(serde_json::from_str::<Sidecar>(&text).unwrap().annotations.last().unwrap().kind, AnnotationKind::Reviewed);
        assert_eq!(apply(added.sidecar, Edit::Remove { id }).unwrap().sidecar.annotations.len(), 2);
        // Text taken out has no target: the point after the words before it.
        let point = apply(sidecar(), edit(r#"{"op":"mark_reviewed","context_before":"a ","author":"me"}"#)).unwrap();
        assert_eq!(point.sidecar.annotations.last().unwrap().target, None);
    }

    #[test]
    fn a_reply_is_added_with_its_own_id() {
        let added = apply(sidecar(), edit(r#"{"op":"reply","id":"c1","body":"thanks","author":"me","source":"local"}"#)).unwrap();
        let reply_id = added.id.clone().unwrap();
        assert!(reply_id.starts_with("reply_"));
        assert_eq!(added.sidecar.annotations[0].replies[0].body, "thanks");
        assert_eq!(added.sidecar.annotations[0].replies[0].id, reply_id);
    }

    #[test]
    fn an_empty_or_blank_reply_is_refused() {
        for body in ["", "  \\n"] {
            let json = format!(r#"{{"op":"reply","id":"c1","body":"{body}","author":"me","source":"local"}}"#);
            assert!(apply(sidecar(), edit(&json)).is_err());
        }
    }

    #[test]
    fn an_empty_or_blank_comment_is_refused() {
        for comment in ["", "  \\n"] {
            let add = format!(r#"{{"op":"add_comment","context_before":"x","comment":"{comment}","author":"me","source":"local"}}"#);
            assert!(apply(sidecar(), edit(&add)).is_err());
            let change = format!(r#"{{"op":"edit_comment","id":"c1","comment":"{comment}"}}"#);
            assert!(apply(sidecar(), edit(&change)).is_err());
        }
        // A suggestion's note is optional, so it may be cleared.
        let cleared = apply(sidecar(), edit(r#"{"op":"edit_comment","id":"r1","comment":""}"#)).unwrap();
        assert_eq!(cleared.sidecar.annotations[1].comment.as_deref(), Some(""));
    }

    #[test]
    fn replies_keep_their_order_and_get_distinct_ids() {
        let reply = r#"{"op":"reply","id":"c1","body":"one","author":"me","source":"local"}"#;
        let first = apply(sidecar(), edit(reply)).unwrap();
        let second = apply(first.sidecar, edit(&reply.replace("one", "two"))).unwrap();
        let replies = &second.sidecar.annotations[0].replies;
        assert_eq!(replies.iter().map(|r| r.body.as_str()).collect::<Vec<_>>(), ["one", "two"]);
        assert_ne!(replies[0].id, replies[1].id);
        assert_eq!(second.id.as_deref(), Some(replies[1].id.as_str()));
    }

    #[test]
    fn editing_replaces_the_comment() {
        let out = apply(sidecar(), edit(r#"{"op":"edit_comment","id":"c1","comment":"better"}"#)).unwrap().sidecar;
        assert_eq!(out.annotations[0].comment.as_deref(), Some("better"));
    }

    #[test]
    fn unknown_ids_are_errors() {
        for json in [
            r#"{"op":"resolve","id":"nope"}"#,
            r#"{"op":"remove","id":"nope"}"#,
            r#"{"op":"reply","id":"nope","body":"x","author":"me","source":"local"}"#,
            r#"{"op":"edit_comment","id":"nope","comment":"x"}"#,
        ] {
            assert!(apply(sidecar(), edit(json)).is_err(), "{json}");
        }
    }

    #[test]
    fn editing_a_comment_keeps_its_replies_and_leaves_others_alone() {
        let replied = apply(sidecar(), edit(r#"{"op":"reply","id":"c1","body":"thanks","author":"me","source":"local"}"#)).unwrap().sidecar;
        let out = apply(replied, edit(r#"{"op":"edit_comment","id":"c1","comment":"better"}"#)).unwrap().sidecar;
        assert_eq!(out.annotations[0].comment.as_deref(), Some("better"));
        assert_eq!(out.annotations[0].replies.len(), 1);
        assert_eq!(serde_json::to_value(&out.annotations[1]).unwrap(), serde_json::to_value(&sidecar().annotations[1]).unwrap());
    }

    #[test]
    fn a_failed_edit_reports_the_missing_id() {
        let err = apply(sidecar(), edit(r#"{"op":"remove","id":"nope"}"#)).unwrap_err();
        assert!(err.contains("nope"), "{err}");
    }

    #[test]
    fn an_agents_other_annotations_are_untouched() {
        // The edit applies to what is on disk, so everything else comes through as it was.
        let out = apply(sidecar(), edit(r#"{"op":"resolve","id":"c1"}"#)).unwrap().sidecar;
        assert_eq!(serde_json::to_value(&out.annotations[1]).unwrap(), serde_json::to_value(&sidecar().annotations[1]).unwrap());
    }
}
