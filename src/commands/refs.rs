//! `folio refs` and `folio relink`: the links to a file from a set's pages, the ones that no longer work, and
//! repairing those whose branch is gone.

use super::items::files;
use super::link::encode;
use super::{printable_line, Format, Run};
use crate::file;
use crate::location::canonical;
use crate::wiki::{dead_reason, moved_to, references, Here, LinkTarget, Move, Reference};
use serde::Serialize;
use std::path::{Path, PathBuf};

/// A link to the file, and the page it is in.
#[derive(Debug, Serialize)]
pub struct Found {
    /// The page the link is in.
    pub page: PathBuf,
    /// The link.
    #[serde(flatten)]
    pub reference: Reference,
}

impl Found {
    /// A line for a person, safe to print.
    fn as_text(&self) -> String {
        let to = match &self.reference.link.target {
            LinkTarget::Document => "the document".to_string(),
            LinkTarget::Annotation { id } => format!("annotation {id}"),
            LinkTarget::Passage { text, .. } => format!("passage “{text}”"),
        };
        printable_line(&format!("{}:{}  {}  → {}", self.page.display(), self.reference.line, self.reference.context, to))
    }
}

/// The pages to read for links to `file`: the set's files other than `file` itself.
fn pages(set_name: &str, file: &Path) -> anyhow::Result<Vec<PathBuf>> {
    let file = canonical(file);
    let mut all = files(&[], Some(set_name))?;
    all.retain(|page| canonical(page) != file);
    Ok(all)
}

/// The text of a page. None for one that cannot be read, such as one removed since the set was read: it has no links.
fn text_of(page: &Path) -> Option<String> {
    std::fs::read_to_string(page).ok()
}

/// Where each of `files` is, as links name it.
fn places(files: &[PathBuf]) -> Vec<Here> {
    files.iter().map(|file| Here::of(file)).collect()
}

/// The links in the set's pages to `file`, its passages or its annotations, by page and line.
///
/// # Errors
///
/// When `file` is not there or the set cannot be read.
pub fn find(file: &Path, set_name: &str) -> anyhow::Result<Vec<Found>> {
    if !file.is_file() {
        anyhow::bail!("cannot read {}", file.display());
    }
    let here = Here::of(file);
    let mut found = Vec::new();
    for page in pages(set_name, file)? {
        let Some(text) = text_of(&page) else { continue };
        found.extend(
            references(&text).into_iter().filter(|r| r.link.points_to(&here)).map(|reference| Found { page: page.clone(), reference }),
        );
    }
    Ok(found)
}

/// A link that cannot be followed, the page it is in and why.
#[derive(Debug, Serialize)]
pub struct Dead {
    /// The page the link is in.
    pub page: PathBuf,
    /// The link.
    #[serde(flatten)]
    pub reference: Reference,
    /// Why it cannot be followed.
    pub reason: String,
}

impl Dead {
    /// Lines for a person, safe to print.
    fn as_text(&self) -> String {
        let Self { page, reference, reason } = self;
        let link = printable_line(&format!("{}:{}  {}  → {}", page.display(), reference.line, reference.context, reason));
        format!("{link}\n{:<11} {}", "", printable_line(&reference.url))
    }
}

/// The links of the set's pages that cannot be followed among the set's files.
///
/// # Errors
///
/// When the set cannot be read.
pub fn find_dead(set_name: &str) -> anyhow::Result<Vec<Dead>> {
    let files = files(&[], Some(set_name))?;
    let open = places(&files);
    let mut dead = Vec::new();
    for page in &files {
        let Some(text) = text_of(page) else { continue };
        for reference in references(&text) {
            if let Some(reason) = dead_reason(&reference.link, &open) {
                dead.push(Dead { page: page.clone(), reference, reason });
            }
        }
    }
    Ok(dead)
}

/// Which links of a set's pages `folio refs` prints.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Links {
    /// Those to this file: to the document, a passage or an annotation.
    To(PathBuf),
    /// Those that cannot be followed.
    Dead,
}

/// Print the `links` of the pages of a set.
///
/// # Errors
///
/// As [`find`] and [`find_dead`].
pub fn run(links: &Links, set_name: &str, format: Format) -> anyhow::Result<()> {
    match links {
        Links::To(file) => print_found(file, &find(file, set_name)?, format),
        Links::Dead => print_dead(&find_dead(set_name)?, format),
    }
}

fn print_dead(dead: &[Dead], format: Format) -> anyhow::Result<()> {
    if format == Format::Json {
        println!("{}", serde_json::to_string_pretty(dead)?);
        return Ok(());
    }
    for d in dead {
        println!("{}", d.as_text());
    }
    if dead.is_empty() {
        println!("No dead links");
    }
    Ok(())
}

fn print_found(file: &Path, found: &[Found], format: Format) -> anyhow::Result<()> {
    if format == Format::Json {
        println!("{}", serde_json::to_string_pretty(found)?);
        return Ok(());
    }
    for f in found {
        println!("{}", f.as_text());
    }
    if found.is_empty() {
        println!("No pages link to {}", printable_line(&file.display().to_string()));
    }
    Ok(())
}

/// The branch as a link names it. A checkout whose branch cannot be read has none, which is any checkout of the repo.
fn branch_name(here: &Here) -> &str {
    here.branch.as_deref().unwrap_or("")
}

/// `url` with its branch and file replaced by those of `to`.
fn moved(url: &str, to: &Here) -> String {
    let (head, query) = url.split_once('?').unwrap_or((url, ""));
    let pairs: Vec<String> = query
        .split('&')
        .map(|pair| match pair.split_once('=') {
            Some(("branch", _)) => format!("branch={}", encode(branch_name(to))),
            Some(("file", _)) => format!("file={}", encode(&to.file.to_string_lossy())),
            _ => pair.to_string(),
        })
        .collect();
    format!("{}?{}", head, pairs.join("&"))
}

/// A link `relink` repaired, or would.
#[derive(Debug, Serialize)]
pub struct Relinked {
    /// The page the link is in.
    pub page: PathBuf,
    /// 1-based.
    pub line: usize,
    /// The branch the link named.
    pub from: String,
    /// The branch it names now.
    pub to: String,
}

impl Relinked {
    /// A line for a person, safe to print.
    fn as_text(&self) -> String {
        printable_line(&format!("{}:{}  {} → {}", self.page.display(), self.line, self.from, self.to))
    }
}

/// Repairs the links whose branch is gone when one checkout in the set has the file: the link names
/// that branch (and file) instead. Everything else is the reader's or the agent's call (`refs --dead`).
/// A dry run writes nothing.
///
/// # Errors
///
/// When the set cannot be read or a page cannot be written.
pub fn repair(set_name: &str, run: Run) -> anyhow::Result<Vec<Relinked>> {
    let files = files(&[], Some(set_name))?;
    let open = places(&files);
    let mut changed = Vec::new();
    for page in &files {
        let Some(mut text) = text_of(page) else { continue };
        let mut fixed = false;
        for reference in references(&text.clone()) {
            let Some(Move { from, to }) = moved_to(&reference.link, &open) else { continue };
            changed.push(Relinked { page: page.clone(), line: reference.line, from, to: branch_name(to).to_string() });
            text = text.replace(&reference.url, &moved(&reference.url, to));
            fixed = true;
        }
        if fixed && run == Run::Write {
            file::replace(page, &text).map_err(|e| anyhow::anyhow!("cannot write {}: {}", page.display(), e))?;
        }
    }
    Ok(changed)
}

/// Repairs what [`repair`] can and prints each link; a dry run only prints them.
///
/// # Errors
///
/// As [`repair`].
pub fn relink(set_name: &str, run: Run) -> anyhow::Result<()> {
    let changed = repair(set_name, run)?;
    for c in &changed {
        println!("{}", c.as_text());
    }
    if changed.is_empty() {
        println!("No links to repair");
    } else if run == Run::Dry {
        println!("{} link(s) would change", changed.len());
    } else {
        println!("{} link(s) repaired", changed.len());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::set;
    use crate::testing::{checkout, temp_dir, write, ConfigDir};

    #[test]
    fn the_pages_of_a_set_that_link_to_a_file() {
        let tmp = temp_dir("refs");
        checkout(&tmp.join("svc"), "svc", "main");
        let spec = tmp.join("svc/docs/spec.md");
        write(&spec, "We rotate on every use.\n");
        write(&tmp.join("svc/docs/other.md"), "Other.\n");
        let document = crate::commands::link::document_url(&spec);
        let passage = crate::commands::link::passage_url(&spec, "rotate on every use", "");
        let elsewhere = crate::commands::link::document_url(&tmp.join("svc/docs/other.md"));
        let other_branch = document.replace("branch=main", "branch=fix");
        write(
            &tmp.join("wiki/requirements.md"),
            &format!("# R4\n\nSee [the spec]({document}).\n\n## Rotation\n\n- [ ] [why]({passage}) #investigate\n- [other]({elsewhere}) [fix]({other_branch})\n"),
        );
        write(&tmp.join("wiki/index.md"), "Nothing here.\n");
        let _config = ConfigDir::set(&tmp.join("cfg"));
        set::add_files("s", std::slice::from_ref(&spec), None).unwrap();
        set::add_folders("s", &[tmp.join("wiki")]).unwrap();

        let found = find(&spec, "s").unwrap();
        let summary: Vec<_> = found
            .iter()
            .map(|f| {
                (
                    f.page.file_name().unwrap().to_string_lossy().to_string(),
                    f.reference.line,
                    f.reference.context.clone(),
                    f.reference.label.clone(),
                )
            })
            .collect();
        assert_eq!(
            summary,
            [
                ("requirements.md".to_string(), 3, "R4".to_string(), "the spec".to_string()),
                ("requirements.md".to_string(), 7, "Rotation".to_string(), "why".to_string()),
            ]
        );
        assert!(find(&tmp.join("svc/docs/missing.md"), "s").is_err());
        assert!(find(&spec, "nope").is_err());
        assert!(run(&Links::To(spec), "s", Format::Json).is_ok());
    }

    /// `docs/spec.md` holding `text`, in the checkout of `svc` on `branch` at `root`.
    fn spec_in(root: &Path, branch: &str, text: &str) -> PathBuf {
        checkout(root, "svc", branch);
        let spec = root.join("docs").join("spec.md");
        write(&spec, text);
        spec
    }

    #[test]
    fn dead_links_say_why_and_a_gone_branch_moves_to_the_checkout_that_has_the_file() {
        let tmp = temp_dir("dead");
        let old = spec_in(&tmp.join("old"), "fix/logout", "We rotate on every use.\n");
        let main = spec_in(&tmp.join("main"), "main", "We rotate on every use.\n");
        // The links are written from the fix branch's checkout, which is not in the set (it was removed).
        let on_fix = crate::commands::link::document_url(&old);
        let passage = crate::commands::link::passage_url(&old, "rotate on every use", "");
        write(&tmp.join("wiki/notes.md"), &format!("# Notes\n\n[spec]({on_fix})\n\n[why]({passage})\n\n[web](https://example.com)\n"));
        let _config = ConfigDir::set(&tmp.join("cfg"));
        set::add_files("s", std::slice::from_ref(&main), None).unwrap();
        set::add_folders("s", &[tmp.join("wiki")]).unwrap();

        // Only `main` is in the set; the links name fix/logout, which no file of the set is on.
        let dead = find_dead("s").unwrap();
        assert_eq!(dead.len(), 2);
        assert!(
            dead.iter().all(|d| d.reason == "fix/logout isn't checked out any more"),
            "{:?}",
            dead.iter().map(|d| &d.reason).collect::<Vec<_>>()
        );

        // Moving them: the one checkout of svc that has docs/spec.md is main.
        relink("s", Run::Dry).unwrap();
        assert_eq!(find_dead("s").unwrap().len(), 2, "a dry run writes nothing");
        relink("s", Run::Write).unwrap();
        let page = std::fs::read_to_string(tmp.join("wiki/notes.md")).unwrap();
        assert!(page.contains("branch=main&path=docs/spec.md"), "{page}");
        assert!(page.contains(&format!("file={}", encode(&main.to_string_lossy()))), "{page}");
        assert!(page.contains("[web](https://example.com)"));
        assert!(find_dead("s").unwrap().is_empty());

        // The passage edited away, the file there: a different reason, and nothing to repair.
        std::fs::write(&main, "Tokens are replaced on every refresh.\n").unwrap();
        let dead = find_dead("s").unwrap();
        assert_eq!(dead.len(), 1);
        assert_eq!(dead[0].reason, "Not found in spec.md");
        assert_eq!(dead[0].reference.line, 5);
        relink("s", Run::Write).unwrap();
        assert_eq!(find_dead("s").unwrap().len(), 1);
        assert!(run(&Links::Dead, "s", Format::Json).is_ok());
    }

    #[test]
    fn a_link_cannot_send_escape_sequences_to_the_terminal() {
        let tmp = temp_dir("refs-escapes");
        let spec = spec_in(&tmp.join("main"), "main", "Hello.\n");
        let document = crate::commands::link::document_url(&spec);
        // Escaped in the address, so that only following the link decodes it, and as written in the heading.
        let gone = document.replace("branch=main", "branch=%0A%1B%5D0%3Btitle%07");
        let passage = crate::commands::link::passage_url(&spec, "\u{1b}]0;title\u{7}", "");
        write(&tmp.join("wiki/a.md"), &format!("# \u{1b}]0;title\u{7}\n\n[a]({gone})\n\n[b]({passage})\n"));
        let _config = ConfigDir::set(&tmp.join("cfg"));
        set::add_files("s", std::slice::from_ref(&spec), None).unwrap();
        set::add_folders("s", &[tmp.join("wiki")]).unwrap();

        let found = find(&spec, "s").unwrap();
        let dead = find_dead("s").unwrap();
        let relinked = repair("s", Run::Dry).unwrap();
        assert_eq!((found.len(), dead.len(), relinked.len()), (1, 2, 1));
        // The heading and the passage; the heading and the branch; the branch.
        for (text, times) in [(found[0].as_text(), 2), (dead[0].as_text(), 2), (relinked[0].as_text(), 1)] {
            assert_eq!(text.matches("\u{fffd}]0;title\u{fffd}").count(), times, "{text:?}");
            assert!(!text.contains(['\u{1b}', '\u{7}']), "{text:?}");
        }
        assert_eq!(relinked[0].as_text().lines().count(), 1, "a line break in a link starts no line");
    }
}
