//! `folio link`: the `folio://` link to a document, a passage or an annotation.

use super::printable_line;
use crate::file;
use crate::sidecar::{anchor_raw_chars, render_plain_text, Sidecar};
use crate::wiki::LinkTarget;
use std::fmt::Write;
use std::path::Path;

/// Percent-encode everything but unreserved characters and `/`.
pub(crate) fn encode(path: &str) -> String {
    let mut out = String::new();
    for b in path.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' | b'/' => out.push(b as char),
            _ => write!(out, "%{b:02X}").expect("a string takes any text"),
        }
    }
    out
}

/// Where a file is, as a link names it: the repo and branch it is checked out on and its path in
/// that checkout (they outlive a worktree's folder), and the absolute path as a fallback.
fn place(file: &Path) -> String {
    let here = crate::wiki::Here::of(file);
    let mut pairs = Vec::new();
    if let Some(repo) = &here.repo {
        pairs.push(format!("repo={}", encode(repo)));
        if let Some(branch) = &here.branch {
            pairs.push(format!("branch={}", encode(branch)));
        }
        pairs.push(format!("path={}", encode(&here.path)));
    }
    pairs.push(format!("file={}", encode(&here.file.to_string_lossy())));
    pairs.join("&")
}

/// The link that opens `file` itself, for a wiki page about the document as a whole.
#[must_use]
pub fn document_url(file: &Path) -> String {
    format!("folio://document?{}", place(file))
}

/// The link that opens `file` in Folio with the annotation `id` in view.
#[must_use]
pub fn url(file: &Path, id: &str) -> String {
    format!("folio://annotation/{}?{}", encode(id), place(file))
}

/// The link that opens `file` with `text` selected. `before` is the rendered text just before it,
/// for a passage that appears more than once; the engine anchors it as it does an annotation.
#[must_use]
pub fn passage_url(file: &Path, text: &str, before: &str) -> String {
    let before = if before.is_empty() { String::new() } else { format!("&before={}", encode(before)) };
    format!("folio://passage?{}&q={}{}", place(file), encode(text), before)
}

/// A markdown link's text: short, and about what it points at.
fn label(text: &str) -> String {
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut short: String = text.chars().take(40).collect();
    if text.chars().count() > 40 {
        short.push('…');
    }
    short.replace('[', "(").replace(']', ")")
}

/// How a link is written.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Form {
    /// The address alone.
    Address,
    /// A whole markdown link. Its text is the author and the start of the comment (or the passage, or the file's
    /// name), so the document still reads once the target is gone.
    Markdown,
}

/// What a link is to: the annotation `id`, the passage `passage` right after `before`, or (with neither) the document.
///
/// # Errors
///
/// When both an annotation and a passage are given.
pub fn target(id: Option<&str>, passage: Option<&str>, before: Option<&str>) -> anyhow::Result<LinkTarget> {
    match (id, passage) {
        (Some(id), None) => Ok(LinkTarget::Annotation { id: id.to_string() }),
        (None, Some(text)) => Ok(LinkTarget::Passage { text: text.to_string(), before: before.unwrap_or("").to_string() }),
        (None, None) => Ok(LinkTarget::Document),
        (Some(_), Some(_)) => anyhow::bail!("give an annotation id or --passage, not both"),
    }
}

/// The link to `target` in `file`, for pasting into another document.
///
/// # Errors
///
/// When the annotation or the passage is not in the file, the passage is empty or appears more than once with
/// too little before it to tell which, or the file cannot be read.
pub fn build(file: &Path, target: &LinkTarget, form: Form) -> anyhow::Result<String> {
    let (link, text) = match target {
        LinkTarget::Annotation { id } => {
            let sidecar = Sidecar::load(&crate::location::folio_path(file))?;
            let annotation = sidecar
                .annotations
                .iter()
                .find(|a| &a.id == id)
                .ok_or_else(|| anyhow::anyhow!("no annotation {} in {}", id, file.display()))?;
            let about = annotation.comment.as_deref().or(annotation.target.as_deref()).unwrap_or(id);
            (url(file, id), format!("{}: “{}”", annotation.author, label(about)))
        }
        LinkTarget::Passage { text, before } => {
            if text.trim().is_empty() {
                anyhow::bail!("the passage is empty: give the text to link to");
            }
            let doc = file::read(file)?;
            let place = anchor_raw_chars(&doc, before, Some(text)).filter(|_| render_plain_text(&doc).contains(text));
            let Some(place) = place else { anyhow::bail!("{:?} is not in {}", text, file.display()) };
            if !place.unique {
                anyhow::bail!("{:?} is in {} more than once: give --before more of the words just ahead of it", text, file.display());
            }
            (passage_url(file, text, before), label(text))
        }
        LinkTarget::Document => {
            if !file.is_file() {
                anyhow::bail!("cannot read {}", file.display());
            }
            (document_url(file), label(&file::name(file)))
        }
    };
    Ok(match form {
        Form::Address => link,
        Form::Markdown => format!("[{text}]({link})"),
    })
}

/// Print what `build` gives.
///
/// # Errors
///
/// As [`build`].
pub fn run(file: &Path, target: &LinkTarget, form: Form) -> anyhow::Result<()> {
    println!("{}", printable_line(&build(file, target, form)?));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{annotated_document, checkout, temp_dir, write};

    fn passage(text: &str, before: &str) -> LinkTarget {
        LinkTarget::Passage { text: text.to_string(), before: before.to_string() }
    }

    #[test]
    fn the_path_is_percent_encoded() {
        if cfg!(windows) {
            let link = url(Path::new(r"C:\definitely\not here\a&b.md"), "ann_k7mxpq2r");
            assert_eq!(link, "folio://annotation/ann_k7mxpq2r?file=C%3A%5Cdefinitely%5Cnot%20here%5Ca%26b.md");
        } else {
            let link = url(Path::new("/definitely/not here/a&b.md"), "ann_k7mxpq2r");
            assert_eq!(link, "folio://annotation/ann_k7mxpq2r?file=/definitely/not%20here/a%26b.md");
        }
    }

    /// `docs/t.md` holding `doc`, in a checkout with a remote and a branch.
    fn repo_with(doc: &str) -> std::path::PathBuf {
        let root = temp_dir("link");
        checkout(&root, "payments-svc", "fix/logout");
        // Joined with the platform's separator: "docs/t.md" would keep its "/" on Windows.
        let file = root.join("docs").join("t.md");
        write(&file, doc);
        file
    }

    #[test]
    fn a_link_names_the_repo_the_branch_and_the_path_in_the_checkout() {
        let file = repo_with("We rotate on every use.\n");
        let link = url(&file, "ann_k7mxpq2r");
        assert!(link.starts_with("folio://annotation/ann_k7mxpq2r?repo=payments-svc&branch=fix/logout&path=docs/t.md&file="), "{link}");
        assert!(link.ends_with(&encode(&file.to_string_lossy())), "{link}");
    }

    #[test]
    fn a_passage_link_carries_the_text_and_what_comes_before_it() {
        let file = repo_with("We rotate on every use. Then we rotate again.\n");
        let link = passage_url(&file, "rotate on every use", "We ");
        assert!(link.starts_with("folio://passage?repo=payments-svc&branch=fix/logout&path=docs/t.md&file="), "{link}");
        assert!(link.ends_with("&q=rotate%20on%20every%20use&before=We%20"), "{link}");
        assert!(!passage_url(&file, "again", "").contains("before"));
    }

    #[test]
    fn a_passage_must_be_in_the_file_and_unambiguous() {
        let file = repo_with("We rotate here. We rotate there and there.\n");
        assert!(build(&file, &passage("nowhere", ""), Form::Address).unwrap_err().to_string().contains("is not in"));
        let err = build(&file, &passage("rotate", ""), Form::Address).unwrap_err().to_string();
        assert!(err.contains("more than once") && err.contains("--before"), "{err}");
        // Both have "We " before them.
        assert!(build(&file, &passage("rotate", "We "), Form::Address).unwrap_err().to_string().contains("more than once"));
        assert!(build(&file, &passage("rotate", "here. We "), Form::Address).is_ok());
        assert!(build(&file, &passage("there and there", ""), Form::Address).is_ok());
        // An empty passage is in every text, but a link to it selects nothing.
        for blank in ["", "  "] {
            let err = build(&file, &passage(blank, "We "), Form::Address).unwrap_err().to_string();
            assert!(err.contains("passage is empty"), "{err}");
        }
    }

    #[test]
    fn a_document_link_names_the_file_and_nothing_in_it() {
        let file = repo_with("A whole document, linked as one.\n");
        let link = document_url(&file);
        assert!(link.starts_with("folio://document?repo=payments-svc&branch=fix/logout&path=docs/t.md&file="), "{link}");
        assert_eq!(build(&file, &LinkTarget::Document, Form::Markdown).unwrap(), format!("[t.md]({link})"));
        assert!(build(&file.with_file_name("none.md"), &LinkTarget::Document, Form::Address)
            .unwrap_err()
            .to_string()
            .contains("cannot read"));
    }

    #[test]
    fn a_label_is_short_and_cannot_close_the_link() {
        assert_eq!(label("Does   rotation alone\ncover [it]?"), "Does rotation alone cover (it)?");
        assert_eq!(label(&"a".repeat(60)), format!("{}…", "a".repeat(40)));
    }

    #[test]
    fn a_link_to_an_unknown_annotation_is_refused() {
        let file = annotated_document("link-unknown");
        let id = Sidecar::load(&crate::location::folio_path(&file)).unwrap().annotations[0].id.clone();
        assert!(build(&file, &LinkTarget::Annotation { id }, Form::Address).is_ok());
        let err = build(&file, &LinkTarget::Annotation { id: "ann_nope".to_string() }, Form::Address).unwrap_err().to_string();
        assert!(err.contains("no annotation ann_nope"), "{err}");
    }

    #[test]
    fn a_link_is_to_one_thing() {
        assert_eq!(target(Some("a"), None, None).unwrap(), LinkTarget::Annotation { id: "a".to_string() });
        assert_eq!(target(None, Some("x"), Some("y ")).unwrap(), passage("x", "y "));
        assert_eq!(target(None, None, None).unwrap(), LinkTarget::Document);
        assert!(target(Some("a"), Some("x"), None).unwrap_err().to_string().contains("not both"));
    }
}
