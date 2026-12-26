//! Accepting annotations: the edits they imply on the markdown, applied in reverse order,
//! and resolving them. Shared by `folio accept` and the app (through `ffi`).

use crate::sidecar::{now_iso8601, AnnotationKind, Decision, Sidecar};
use std::ops::Range;

/// An edit of the markdown: `text` in place of the bytes `range`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Splice {
    /// The bytes replaced; empty for an insert.
    pub range: Range<usize>,
    /// The new text; empty for a delete.
    pub text: String,
}

/// The edits that accepting the annotations at `indices` implies. A comment or a highlight implies none. The
/// annotations are all anchored in the untouched `doc` before anything is applied.
///
/// # Errors
///
/// When an annotation does not anchor in `doc`, an edit fits more than one place in it, one that needs a `replacement` has none, or two of the edits overlap.
pub fn compute_ops(doc: &str, sidecar: &Sidecar, indices: &[usize]) -> Result<Vec<Splice>, String> {
    // A file with Windows line endings keeps them: line breaks in a replacement are written as "\r\n".
    let crlf = doc.contains("\r\n");
    let mut ops = Vec::new();
    let mut ids = Vec::new();
    for &index in indices {
        let ann = &sidecar.annotations[index];
        let place = ann.anchor(doc).ok_or_else(|| {
            let target = ann.target.as_deref().unwrap_or("(none)");
            format!("anchoring failed for {} ({}): could not find {:?} + {:?}", ann.id, ann.kind, ann.context_before, target)
        })?;
        let (start, end) = place.range;
        // The sidecar may be written by hand: without a replacement, a replace would take its target out unasked.
        let replacement = || ann.replacement.as_deref().ok_or_else(|| format!("{} ({}) has no `replacement`", ann.id, ann.kind));
        let (range, text) = match ann.kind {
            AnnotationKind::Replace => (start..end, replacement()?),
            AnnotationKind::Delete => (start..end, ""),
            AnnotationKind::Insert => (start..start, replacement()?),
            AnnotationKind::Comment | AnnotationKind::Highlight | AnnotationKind::Reviewed => continue,
        };
        if !place.unique {
            return Err(format!("{} ({}) is ambiguous: it fits more than one place in the text", ann.id, ann.kind));
        }
        let text = if crlf { text.replace("\r\n", "\n").replace('\n', "\r\n") } else { text.to_string() };
        ops.push(Splice { range, text });
        ids.push(&ann.id);
    }

    // Edits are applied back to front on the untouched offsets, so two that
    // overlap would corrupt the text (or split a character). Refuse them.
    let mut by_start: Vec<usize> = (0..ops.len()).collect();
    by_start.sort_by_key(|&i| place(&ops[i]));
    for pair in by_start.windows(2) {
        let (previous, next) = (pair[0], pair[1]);
        if ops[next].range.start < ops[previous].range.end {
            return Err(format!("{} and {} overlap; accept them one at a time", ids[previous], ids[next]));
        }
    }
    Ok(ops)
}

/// What the edits are ordered by: an insert goes before the replace that starts where it is.
fn place(op: &Splice) -> (usize, usize) {
    (op.range.start, op.range.end)
}

/// Apply edits in reverse order so earlier byte offsets stay valid. An insert where a
/// replace starts goes in after the replace, so it lands before the replacement; inserts
/// at the same place keep their order.
#[must_use]
pub fn apply_ops(doc: &str, mut ops: Vec<Splice>) -> String {
    let mut new_doc = doc.to_string();
    ops.sort_by_key(place);
    for op in ops.into_iter().rev() {
        new_doc.replace_range(op.range, &op.text);
    }
    new_doc
}

/// Resolves the annotations at `indices` by `decision`, now.
pub fn resolve(sidecar: &mut Sidecar, indices: &[usize], decision: Decision) {
    let now = now_iso8601();
    for &index in indices {
        sidecar.annotations[index].resolve(decision, now.clone());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::{Annotation, AnnotationSource, ResolvedAs};

    fn ann(id: &str, kind: AnnotationKind, ctx: &str, target: Option<&str>, repl: Option<&str>) -> Annotation {
        Annotation {
            id: id.into(),
            kind,
            source: AnnotationSource::Agent,
            author: "tester".into(),
            context_before: ctx.into(),
            target: target.map(String::from),
            replacement: repl.map(String::from),
            comment: None,
            created: "2026-01-01T00:00:00Z".into(),
            resolved: false,
            resolved_as: None,
            resolved_at: None,
            replies: vec![],
        }
    }

    fn sidecar(annotations: Vec<Annotation>) -> Sidecar {
        Sidecar { version: 1, annotations }
    }

    fn splice(range: Range<usize>, text: &str) -> Splice {
        Splice { range, text: text.to_string() }
    }

    #[test]
    fn replace_delete_and_insert_become_edits_and_comments_do_not() {
        let doc = "The quick brown fox jumps.";
        let s = sidecar(vec![
            ann("r", AnnotationKind::Replace, "The ", Some("quick"), Some("slow")),
            ann("d", AnnotationKind::Delete, "quick brown ", Some("fox "), None),
            ann("i", AnnotationKind::Insert, "fox jumps", None, Some(" high")),
            ann("c", AnnotationKind::Comment, "The ", Some("quick"), None),
        ]);
        let ops = compute_ops(doc, &s, &[0, 1, 2, 3]).unwrap();
        assert_eq!(ops, [splice(4..9, "slow"), splice(16..20, ""), splice(25..25, " high")]);
    }

    #[test]
    fn anchoring_failure_names_the_annotation() {
        let s = sidecar(vec![ann("gone", AnnotationKind::Delete, "nowhere ", Some("missing"), None)]);
        let err = compute_ops("some text", &s, &[0]).unwrap_err();
        assert!(err.contains("gone"), "{err}");
    }

    #[test]
    fn an_annotation_that_fits_two_places_is_refused() {
        let doc = "## Replace\n\nIt is refused without one.\n\n**Reject:** no change.\n\n\
                   ## Insert\n\nIt is refused without one.\n\n**Reject:** no change.\n";
        let replace = |ctx| sidecar(vec![ann("r", AnnotationKind::Replace, ctx, Some("no change."), Some("none."))]);
        let err = compute_ops(doc, &replace("It is refused without one.Reject: "), &[0]).unwrap_err();
        assert!(err.contains("r (replace) is ambiguous"), "{err}");
        // With the heading before it, only the second one is left.
        let ops = compute_ops(doc, &replace("InsertIt is refused without one.Reject: "), &[0]).unwrap();
        assert_eq!(ops[0].range.start, doc.rfind("no change.").unwrap());
        assert!(compute_ops(doc, &sidecar(vec![ann("i", AnnotationKind::Insert, "without one.", None, Some("!"))]), &[0]).is_err());
        // A comment changes nothing, wherever it is.
        let comment = sidecar(vec![ann("c", AnnotationKind::Comment, "without one.", None, None)]);
        assert_eq!(compute_ops(doc, &comment, &[0]).unwrap(), []);
    }

    #[test]
    fn a_suggestion_without_its_replacement_is_refused() {
        let s = sidecar(vec![
            ann("r", AnnotationKind::Replace, "The ", Some("quick"), None),
            ann("i", AnnotationKind::Insert, "The ", None, None),
            ann("empty", AnnotationKind::Replace, "The ", Some("quick "), Some("")),
        ]);
        for (index, id) in [(0, "r"), (1, "i")] {
            let err = compute_ops("The quick fox.", &s, &[index]).unwrap_err();
            assert!(err.starts_with(id) && err.contains("`replacement`"), "{err}");
        }
        // An empty one is a choice: replacing with nothing.
        assert_eq!(compute_ops("The quick fox.", &s, &[2]).unwrap(), [splice(4..10, "")]);
    }

    #[test]
    fn overlapping_edits_are_refused() {
        let doc = "The quick brown fox jumps.";
        let s = sidecar(vec![
            ann("r", AnnotationKind::Replace, "The ", Some("quick brown"), Some("slow")),
            ann("d", AnnotationKind::Delete, "quick ", Some("brown fox"), None),
        ]);
        let err = compute_ops(doc, &s, &[0, 1]).unwrap_err();
        assert!(err.contains('r') && err.contains('d') && err.contains("overlap"), "{err}");
        // Either one alone is fine.
        assert!(compute_ops(doc, &s, &[0]).is_ok());
        assert!(compute_ops(doc, &s, &[1]).is_ok());
    }

    #[test]
    fn touching_edits_are_not_overlapping() {
        let doc = "The quick brown fox jumps.";
        let s = sidecar(vec![
            ann("r", AnnotationKind::Replace, "The ", Some("quick"), Some("slow")),
            ann("i", AnnotationKind::Insert, "The quick", None, Some("!")),
        ]);
        assert_eq!(compute_ops(doc, &s, &[0, 1]).unwrap().len(), 2);
    }

    #[test]
    fn an_insert_where_a_replace_starts_lands_before_the_replacement() {
        let doc = "The quick brown fox.";
        let s = sidecar(vec![
            ann("i", AnnotationKind::Insert, "The ", None, Some("very ")),
            ann("r", AnnotationKind::Replace, "The ", Some("quick"), Some("slow")),
        ]);
        let ops = compute_ops(doc, &s, &[0, 1]).unwrap();
        assert_eq!(apply_ops(doc, ops), "The very slow brown fox.");
        // The same whichever comes first in the sidecar.
        let ops = compute_ops(doc, &s, &[1, 0]).unwrap();
        assert_eq!(apply_ops(doc, ops), "The very slow brown fox.");
    }

    #[test]
    fn inserts_at_the_same_place_keep_their_order() {
        let doc = "The fox.";
        let s = sidecar(vec![
            ann("a", AnnotationKind::Insert, "The ", None, Some("quick ")),
            ann("b", AnnotationKind::Insert, "The ", None, Some("brown ")),
        ]);
        let ops = compute_ops(doc, &s, &[0, 1]).unwrap();
        assert_eq!(apply_ops(doc, ops), "The quick brown fox.");
    }

    #[test]
    fn a_file_with_windows_line_endings_keeps_them() {
        let doc = "First line.\r\nSecond line.\r\n";
        let s = sidecar(vec![
            ann("i", AnnotationKind::Insert, "First line.", None, Some("\nAdded.")),
            ann("r", AnnotationKind::Replace, "line.", Some("Second"), Some("Two\r\nlines")),
        ]);
        let ops = compute_ops(doc, &s, &[0, 1]).unwrap();
        assert_eq!(apply_ops(doc, ops), "First line.\r\nAdded.\r\nTwo\r\nlines line.\r\n");
        // A file with "\n" gets the replacement as written.
        let s = sidecar(vec![ann("i", AnnotationKind::Insert, "First line.", None, Some("\nAdded."))]);
        let ops = compute_ops("First line.\n", &s, &[0]).unwrap();
        assert_eq!(apply_ops("First line.\n", ops), "First line.\nAdded.\n");
    }

    #[test]
    fn ops_apply_in_reverse_so_earlier_offsets_stay_valid() {
        let doc = "The quick brown fox jumps.";
        let ops = vec![splice(4..9, "slow"), splice(16..20, ""), splice(25..25, " high")];
        assert_eq!(apply_ops(doc, ops), "The slow brown jumps high.");
    }

    #[test]
    fn resolve_marks_only_the_given_indices() {
        let mut s = sidecar(vec![ann("a", AnnotationKind::Comment, "x", None, None), ann("b", AnnotationKind::Comment, "y", None, None)]);
        resolve(&mut s, &[1], Decision::Accept);
        assert!(!s.annotations[0].resolved);
        assert!(s.annotations[1].resolved);
        assert_eq!(s.annotations[1].resolved_as, Some(ResolvedAs::Dismissed));
        assert!(s.annotations[1].resolved_at.is_some());
    }

    #[test]
    fn outcome_depends_on_kind_and_decision() {
        use AnnotationKind::*;
        for decision in [Decision::Accept, Decision::Reject] {
            assert_eq!(ResolvedAs::outcome(Comment, decision), ResolvedAs::Dismissed);
        }
        assert_eq!(ResolvedAs::outcome(Highlight, Decision::Accept), ResolvedAs::Accepted);
        assert_eq!(ResolvedAs::outcome(Replace, Decision::Reject), ResolvedAs::Rejected);
    }
}
