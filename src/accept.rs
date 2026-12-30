//! Accepting annotations: the edits they imply on the markdown, applied in reverse order,
//! and resolving them. Shared by `folio accept` and the app (through `ffi`).

use crate::sidecar::{now_iso8601, strip_markdown, AnnotationKind, Decision, Markup, Sidecar, Stripped};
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
        let mut op = keep_markup_whole(doc, Splice { range, text: text.to_string() });
        if crlf {
            op.text = op.text.replace("\r\n", "\n").replace('\n', "\r\n");
        }
        ops.push(op);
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

/// `op`, changed where it would take one of a pair of markers (`**`, a link's brackets) and leave the other. The target
/// is rendered text, which does not show where they are.
///
/// Then only the words that differ are replaced, so that the ones that stay keep their formatting. When that still cuts
/// a pair, the markers go round the words that are left in it, or away when there are none.
fn keep_markup_whole(doc: &str, op: Splice) -> Splice {
    let stripped = strip_markdown(doc);
    if !stripped.markup.iter().any(|markup| is_cut(markup, &op.range)) {
        return op;
    }
    let op = without_common_words(&stripped, op);
    let Range { start, end } = op.range.clone();
    let (first, last) = (stripped.index_at(start), stripped.index_at(end).max(stripped.index_at(start)));
    let is_blank: Vec<bool> = stripped.text.chars().map(char::is_whitespace).collect();
    let cut = || stripped.markup.iter().filter(|markup| is_cut(markup, &op.range));

    // The pairs that open before the edit. A marker cannot follow a blank, so the blanks before the edit go after it.
    let opened: Vec<&Markup> = cut().filter(|markup| markup.open.start < start).collect();
    let outermost = opened.iter().map(|markup| markup.open.start).min().unwrap_or(start);
    let mut before = first;
    while before > 0 && is_blank[before - 1] && stripped.sources[before - 1].start >= outermost {
        before -= 1;
    }
    let (mut closing, emptied): (Vec<&Markup>, Vec<&Markup>) =
        opened.into_iter().partition(|markup| stripped.index_at(markup.open.end) < before);
    let from = if before < first { stripped.source_start(before) } else { start };
    let from = emptied.iter().map(|markup| markup.open.start).fold(from, usize::min);

    // And those that close after it, the other way round.
    let closed: Vec<&Markup> = cut().filter(|markup| markup.open.start >= start).collect();
    let outermost = closed.iter().map(|markup| markup.close.end).max().unwrap_or(end);
    let mut after = last;
    while after < is_blank.len() && is_blank[after] && stripped.sources[after].start < outermost {
        after += 1;
    }
    let (mut opening, emptied): (Vec<&Markup>, Vec<&Markup>) =
        closed.into_iter().partition(|markup| stripped.index_at(markup.close.start) > after);
    let to = if after > last { stripped.source_end(after) } else { end };
    let to = emptied.iter().map(|markup| markup.close.end).fold(to, usize::max);

    closing.sort_by_key(|markup| markup.close.start);
    opening.sort_by_key(|markup| markup.open.start);
    let blanks = |range: Range<usize>| stripped.sources[range].iter().map(|source| &doc[source.start..source.start + source.len]);
    let mut text = String::new();
    text.extend(closing.iter().map(|markup| &doc[markup.close.clone()]));
    text.extend(blanks(before..first));
    text.push_str(&op.text);
    text.extend(blanks(last..after));
    text.extend(opening.iter().map(|markup| &doc[markup.open.clone()]));
    Splice { range: from..to, text }
}

/// Whether taking out `range` takes one of the markers and leaves the other.
fn is_cut(markup: &Markup, range: &Range<usize>) -> bool {
    let takes = |marker: &Range<usize>| marker.start < range.end && range.start < marker.end;
    takes(&markup.open) != takes(&markup.close)
}

/// `op` without the words that its text starts and ends with as the text it replaces does.
fn without_common_words(stripped: &Stripped, op: Splice) -> Splice {
    let first = stripped.index_at(op.range.start);
    let last = stripped.index_at(op.range.end);
    let old: Vec<char> = stripped.text.chars().take(last).skip(first).collect();
    let new: Vec<char> = op.text.chars().collect();
    // Not inside a word, which would leave it half formatted.
    let between_words = |text: &[char], at: usize| {
        let is_word = |at: Option<usize>| at.and_then(|at| text.get(at)).is_some_and(|c| c.is_alphanumeric());
        !(is_word(at.checked_sub(1)) && is_word(Some(at)))
    };
    let shorter = old.len().min(new.len());
    let same = (0..shorter).take_while(|&i| old[i] == new[i]).count();
    let start = (0..=same).rev().find(|&at| between_words(&old, at) && between_words(&new, at)).unwrap_or(0);
    let same = (1..=shorter - start).take_while(|&i| old[old.len() - i] == new[new.len() - i]).count();
    let end = (0..=same).rev().find(|&count| between_words(&old, old.len() - count) && between_words(&new, new.len() - count)).unwrap_or(0);
    if start == 0 && end == 0 {
        return op;
    }
    let from = if start == 0 { op.range.start } else { stripped.source_start(first + start) };
    let to = if end == 0 { op.range.end } else { stripped.source_end(last - end) };
    Splice { range: from..to.max(from), text: new[start..new.len() - end].iter().collect() }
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

    /// `doc` with `target` after `context` replaced by accepting it.
    fn replaced(doc: &str, context: &str, target: &str, replacement: &str) -> String {
        let s = sidecar(vec![ann("r", AnnotationKind::Replace, context, Some(target), Some(replacement))]);
        apply_ops(doc, compute_ops(doc, &s, &[0]).unwrap())
    }

    #[test]
    fn a_target_that_is_partly_formatted_keeps_the_formatting_of_the_words_that_stay() {
        let doc = "**Reject:** no source change.";
        assert_eq!(replaced(doc, "", "Reject: no source change.", "Reject: it is dropped."), "**Reject:** it is dropped.");
        // The replacement may bring its own.
        assert_eq!(replaced(doc, "", "Reject: no source change.", "**Reject:** it is dropped."), "**Reject:** it is dropped.");
        // Nothing is left of the bold.
        assert_eq!(replaced(doc, "", "Reject: no source change.", "Dropped."), "Dropped.");

        let doc = "It is **very big** indeed.";
        assert_eq!(replaced(doc, "very ", "big indeed", "small"), "It is **very** small.");
        assert_eq!(replaced(doc, "It ", "is very", "was"), "It was **big** indeed.");
        assert_eq!(replaced(doc, "It ", "is very", "is not"), "It is **not big** indeed.");
        assert_eq!(replaced(doc, "It ", "is very ", ""), "It **big** indeed.");
        // Whole words only: "very" and "wary" end alike.
        assert_eq!(replaced(doc, "It ", "is very", "be wary"), "It be wary **big** indeed.");
    }

    #[test]
    fn links_and_code_are_kept_whole_too() {
        assert_eq!(replaced("See [the docs](u.md) now.", "the ", "docs now", "page"), "See [the](u.md) page.");
        assert_eq!(replaced("See ![the docs](u.png) now.", "", "See the", "Read"), "Read ![docs](u.png) now.");
        assert_eq!(replaced("Run `cargo test` first.", "cargo ", "test first", "build"), "Run `cargo` build.");
        assert_eq!(replaced("A **b *c* d** e.", "A b ", "c d e", "x"), "A **b** x.");
        // With Windows line endings too.
        assert_eq!(replaced("One.\r\n\r\nTwo **a b** c.\r\n", "a ", "b c", "x"), "One.\r\n\r\nTwo **a** x.\r\n");
    }

    #[test]
    fn a_target_with_whole_formatting_is_replaced_as_it_is() {
        let doc = "It is **very big** indeed.";
        assert_eq!(replaced(doc, "It is ", "very big", "small"), "It is **small** indeed.");
        assert_eq!(replaced(doc, "It ", "is very big indeed", "is small"), "It is small.");
    }

    #[test]
    fn replacing_any_words_changes_only_them_in_the_rendered_text() {
        for doc in [
            "One **two three** four *five* ~~six seven~~ eight.",
            "One **two _three four_ five** six.",
            "# One **two** three\n\n- [four five](u.md) six `seven eight` nine\n- __ten__ eleven ![twelve thirteen](p.png)\n",
            "One ***two three*** four &amp; **five &amp; six** seven.\r\n\r\nEight **nine ten** eleven.\r\n",
        ] {
            let text = strip_markdown(doc).text;
            let edge = |at: usize| {
                let is_word = |c: Option<char>| c.is_some_and(char::is_alphanumeric);
                is_word(text[..at].chars().next_back()) != is_word(text[at..].chars().next())
            };
            let edges: Vec<usize> = (0..=text.len()).filter(|&at| text.is_char_boundary(at) && edge(at)).collect();
            for (index, &from) in edges.iter().enumerate() {
                // Anchoring in the rendered text passes over a space that the target starts with.
                if text[from..].starts_with(' ') {
                    continue;
                }
                for &to in &edges[index + 1..] {
                    let new = replaced(doc, &text[..from], &text[from..to], "new");
                    let expected = format!("{}new{}", &text[..from], &text[to..]);
                    assert_eq!(strip_markdown(&new).text, expected, "{:?} in {doc:?} gave {new:?}", &text[from..to]);
                }
            }
        }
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
