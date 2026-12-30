//! Open items: the task items in a markdown file that carry one of the tags `#investigate`,
//! `#waiting` or `#replied`, which a set collects into its Open list (docs/features/wiki-mode.md).
//!
//! ```text
//! - [ ] Key rotation: asked in review #waiting https://github.com/t/s/pull/42#issuecomment-981
//!   - Sam: the family is revoked by the gateway since v3
//! ```
//!
//! The markdown is the record: this only reads it. Ticked items (`- [x]`) are done and not collected.

use crate::file;
use crate::location::{absolute, detect_root, folio_path, repo_identity};
use crate::sidecar::{anchor_raw_chars, Sidecar};
use serde::{Deserialize, Serialize};
use std::ops::Range;
use std::path::{Path, PathBuf};

/// The colours a tag may have: the system colours the app draws them in.
pub const COLORS: [&str; 8] = ["red", "orange", "yellow", "green", "blue", "purple", "pink", "gray"];

/// A tag that makes a task item an open one: how it is written (`#name`), what the Open list calls it and the
/// colour it is drawn in. A set holds its own list (`Set::tags`), which new sets start with the defaults of.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OpenTag {
    /// Lower case, as written after the `#`.
    pub name: String,
    /// Empty: the name, capitalised.
    #[serde(default)]
    pub label: String,
    /// One of `COLORS`; anything else is gray.
    #[serde(default)]
    pub color: String,
}

impl OpenTag {
    /// The tag `name` in `color`, labelled with its name, capitalised.
    pub fn new(name: &str, color: &str) -> Self {
        let label = name.chars().take(1).flat_map(char::to_uppercase).chain(name.chars().skip(1)).collect();
        Self { name: name.to_string(), label, color: color.to_string() }
    }

    /// With the label and colour filled in, for a tag written by hand with only a name.
    #[must_use]
    pub fn resolved(&self) -> Self {
        let named = Self::new(&self.name, "");
        Self {
            name: self.name.clone(),
            label: if self.label.is_empty() { named.label } else { self.label.clone() },
            color: if COLORS.contains(&self.color.as_str()) { self.color.clone() } else { "gray".to_string() },
        }
    }
}

/// The name of a tag as a person or an agent types it: a `#` and case are ignored.
#[must_use]
pub fn tag_name(typed: &str) -> String {
    typed.trim().trim_start_matches('#').to_lowercase()
}

/// The tags a new set starts with: an answer to read, a question waiting, something to look into.
#[must_use]
pub fn default_tags() -> Vec<OpenTag> {
    vec![OpenTag::new("replied", "green"), OpenTag::new("waiting", "orange"), OpenTag::new("investigate", "gray")]
}

/// The names of the default tags: those that count for files read without a set.
#[must_use]
pub fn default_tag_names() -> Vec<String> {
    default_tags().into_iter().map(|tag| tag.name).collect()
}

/// A task item that is open: unticked, with one of the set's tags.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct OpenItem {
    /// 1-based.
    pub line: usize,
    /// One of the set's tags (the defaults for a set that has not chosen).
    pub tag: String,
    /// What the item says, without its tags, links and addresses.
    pub text: String,
    /// The pull or merge request (or other page) the question was asked in: the first `http(s)` address.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    /// The annotation, passage or document it is about: the first `folio://` link.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub folio: Option<String>,
    /// The first line nested under the item: where an answer is summed up.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
}

/// The open items of `markdown` that carry one of the tags `names` (as a set lists them: `Set::open_tags`), in
/// order. A fenced block of code has none.
#[must_use]
pub fn open_items(markdown: &str, names: &[String]) -> Vec<OpenItem> {
    let lines: Vec<&str> = markdown.lines().collect();
    let mut items = Vec::new();
    let mut fence = None;
    for (index, line) in lines.iter().enumerate() {
        if in_code(&mut fence, line) {
            continue;
        }
        let Some(item) = unticked(line) else { continue };
        let Some(tag) = tags(item.text, names).next() else { continue };
        items.push(OpenItem {
            line: index + 1,
            tag: tag.name,
            text: clean(item.text, names),
            url: address(item.text, &["https://", "http://"]),
            folio: address(item.text, &["folio://annotation", "folio://passage", "folio://document"]),
            note: nested(&lines[index + 1..], item.indent),
        });
    }
    items
}

/// The fence that opened a block of code: which character, and how many of it.
#[derive(Clone, Copy)]
struct Fence {
    mark: char,
    len: usize,
}

/// Whether `line` is a fence or inside a fenced block of code, given the open fence so far, which it
/// updates. A fence is three or more backticks or tildes; it closes on a line of only the same
/// character, at least as many, as the engine reads it.
fn in_code(open: &mut Option<Fence>, line: &str) -> bool {
    let trimmed = line.trim_start();
    let run = |mark: char| trimmed.len() - trimmed.trim_start_matches(mark).len();
    if let Some(Fence { mark, len }) = *open {
        if run(mark) >= len && trimmed.trim_start_matches(mark).trim().is_empty() {
            *open = None;
        }
        return true;
    }
    *open = ['`', '~'].into_iter().map(|mark| Fence { mark, len: run(mark) }).find(|fence| fence.len >= 3);
    open.is_some()
}

/// Ticks the item on `line` (1-based): its `[ ]` becomes `[x]`. None when that line is not an unticked
/// task item.
#[must_use]
pub fn tick(markdown: &str, line: usize) -> Option<String> {
    let mut out = String::with_capacity(markdown.len());
    let mut done = false;
    for (index, text) in markdown.split_inclusive('\n').enumerate() {
        if index + 1 == line {
            let indent = unticked(text.trim_end_matches(['\n', '\r']))?.indent;
            let box_at = indent + text[indent..].find("[ ]")?;
            out.push_str(&text[..box_at]);
            out.push_str("[x]");
            out.push_str(&text[box_at + 3..]);
            done = true;
        } else {
            out.push_str(text);
        }
    }
    done.then_some(out)
}

/// An unticked task item.
struct TaskItem<'a> {
    /// The width of its indent.
    indent: usize,
    /// What is after the box.
    text: &'a str,
}

/// The task item on `line`: `- [ ] text` (or `*`, `+`, or a number: `1.`, `1)`).
fn unticked(line: &str) -> Option<TaskItem<'_>> {
    let trimmed = line.trim_start();
    let indent = line.len() - trimmed.len();
    let digits = trimmed.len() - trimmed.trim_start_matches(|c: char| c.is_ascii_digit()).len();
    let marker = match digits {
        0 => trimmed.strip_prefix(['-', '*', '+']),
        // An ordered list item has at most nine digits, as in CommonMark.
        1..=9 => trimmed[digits..].strip_prefix(['.', ')']),
        _ => None,
    };
    let rest = marker?.strip_prefix(' ')?.trim_start();
    let rest = rest.strip_prefix("[ ]")?;
    // The box is followed by a space, or it is not a task item.
    (rest.is_empty() || rest.starts_with(' ')).then(|| TaskItem { indent, text: rest.trim_start() })
}

/// A `#tag` in a text.
struct FoundTag {
    /// Where it is, the `#` included.
    range: Range<usize>,
    name: String,
}

/// Each of the tags `names` in the text, as `#tag` ending at a space or punctuation.
fn tags<'a>(text: &'a str, names: &'a [String]) -> impl Iterator<Item = FoundTag> + 'a {
    text.match_indices('#').filter_map(move |(at, _)| {
        // Not the middle of a word or an address: `…#issuecomment-981` is not a tag.
        if text[..at].chars().next_back().is_some_and(|c| !c.is_whitespace() && !"([,;".contains(c)) {
            return None;
        }
        let word = &text[at + 1..];
        let end = word.find(|c: char| !(c.is_alphanumeric() || c == '-' || c == '_')).unwrap_or(word.len());
        let name = word[..end].to_lowercase();
        names.contains(&name).then_some(FoundTag { range: at..at + 1 + end, name })
    })
}

/// The first address that starts with one of `starts`, up to a space or the `)` that closes its markdown link.
fn address(text: &str, starts: &[&str]) -> Option<String> {
    let at = starts.iter().filter_map(|start| text.find(start)).min()?;
    let tail = &text[at..];
    let end = tail.find(|c: char| c.is_whitespace() || c == ')' || c == '>').unwrap_or(tail.len());
    let found = tail[..end].trim_end_matches(['.', ',', ';', ':']);
    (!found.is_empty()).then(|| found.to_string())
}

/// Whether `text` starts as a web address or a Folio link.
fn is_address(text: &str) -> bool {
    ["http://", "https://", "folio://"].iter().any(|start| text.starts_with(start))
}

/// The item's words: the tags, the markdown links to addresses and the bare addresses left out.
fn clean(text: &str, names: &[String]) -> String {
    let mut text = text.to_string();
    // Back to front, so the places stay right.
    let found: Vec<_> = tags(&text, names).map(|tag| tag.range).collect();
    for range in found.into_iter().rev() {
        text.replace_range(range, "");
    }
    // `[label](https://…)` and `[label](folio://…)`.
    let mut out = String::new();
    let mut rest = text.as_str();
    while let Some(open) = rest.find('[') {
        let after = &rest[open..];
        let linked = closing_bracket(after).filter(|&mid| after[mid..].starts_with("](")).and_then(|mid| {
            let close = after[mid..].find(')')? + mid;
            is_address(&after[mid + 2..close]).then_some(close + 1)
        });
        if let Some(len) = linked {
            out.push_str(&rest[..open]);
            rest = &rest[open + len..];
        } else {
            out.push_str(&rest[..=open]);
            rest = &rest[open + 1..];
        }
    }
    out.push_str(rest);
    let words: Vec<&str> = out.split_whitespace().filter(|word| !is_address(word)).collect();
    // A comma that followed a tag is left with a space before it.
    words.join(" ").replace(" ,", ",").trim_end_matches([' ', ':', '-', '–', '—', ',']).to_string()
}

/// Where the `]` is that closes the `[` that `text` starts with, past any pairs between them.
fn closing_bracket(text: &str) -> Option<usize> {
    let mut depth = 0usize;
    for (at, c) in text.char_indices() {
        match c {
            '[' => depth += 1,
            ']' if depth <= 1 => return Some(at),
            ']' => depth -= 1,
            _ => {}
        }
    }
    None
}

/// The first line under an item that is indented more than it: its answer, without a list marker.
fn nested(after: &[&str], indent: usize) -> Option<String> {
    let line = after.iter().find(|line| !line.trim().is_empty())?;
    let trimmed = line.trim_start();
    if line.len() - trimmed.len() <= indent {
        return None;
    }
    let text = trimmed.strip_prefix(['-', '*', '+']).filter(|rest| rest.starts_with(' ')).unwrap_or(trimmed);
    Some(text.trim().to_string()).filter(|text| !text.is_empty())
}

/// What a `folio://` link points at.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum LinkTarget {
    /// `folio://document?…`: the file as a whole.
    Document,
    /// `folio://annotation/<id>?…`.
    Annotation {
        /// The annotation's id.
        id: String,
    },
    /// `folio://passage?…&q=…[&before=…]`: rendered text of the file, and the words just before it
    /// when it appears more than once.
    Passage {
        /// The rendered text it points at.
        text: String,
        /// The rendered text just before it, empty when the link has none.
        #[serde(skip_serializing_if = "String::is_empty")]
        before: String,
    },
}

/// A `folio://` link as `folio link` writes it: its target, and the file's repo, branch and path in
/// that checkout (`file`, where it was on disk, for an older link or a file in no repo).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FolioLink {
    /// What it points at in the file.
    #[serde(flatten)]
    pub target: LinkTarget,
    /// The file's repo.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub repo: Option<String>,
    /// The branch it was on. None is any checkout of the repo.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub branch: Option<String>,
    /// The file's path in the checkout.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    /// Where the file was on disk.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub file: Option<String>,
}

/// Where a file is, as links name it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Here {
    /// The repo it is in, if any.
    pub repo: Option<String>,
    /// The branch its checkout is on.
    pub branch: Option<String>,
    /// The path in the checkout ("docs/t.md"), with `/` between folders.
    pub path: String,
    /// Absolute.
    pub file: PathBuf,
}

impl Here {
    /// Where `file` is, read from its checkout.
    #[must_use]
    pub fn of(file: &Path) -> Here {
        let file = absolute(file);
        let root = detect_root(&file);
        let identity = repo_identity(&root);
        let path = file.strip_prefix(&root).unwrap_or(&file).to_string_lossy().replace('\\', "/");
        Here { repo: identity.as_ref().map(|i| i.repo.clone()), branch: identity.and_then(|i| i.branch), path, file }
    }
}

impl FolioLink {
    /// Reads a `folio://` link to a document, an annotation or a passage. None when `url` is not one.
    #[must_use]
    pub fn parse(url: &str) -> Option<FolioLink> {
        let rest = url.strip_prefix("folio://")?;
        let (head, query) = rest.split_once('?').unwrap_or((rest, ""));
        let get = |name: &str| {
            let mut values = query.split('&').filter_map(|pair| pair.split_once('=')).filter(|(key, _)| *key == name);
            values.find_map(|(_, value)| Some(decode(value)).filter(|value| !value.is_empty()))
        };
        let target = match head.split_once('/').unwrap_or((head, "")) {
            ("document", _) => LinkTarget::Document,
            ("annotation", id) if !id.is_empty() => LinkTarget::Annotation { id: decode(id) },
            ("passage", _) => LinkTarget::Passage { text: get("q")?, before: get("before").unwrap_or_default() },
            _ => return None,
        };
        Some(FolioLink { target, repo: get("repo"), branch: get("branch"), path: get("path"), file: get("file") })
    }

    /// Whether the link names this file: by repo, branch and path when it has them (no branch: any
    /// checkout of the repo), else by where the file was. As `FolioLink.points(to:)` in the app.
    #[must_use]
    pub fn points_to(&self, here: &Here) -> bool {
        if let (Some(repo), Some(path)) = (&self.repo, &self.path) {
            return here.repo.as_ref() == Some(repo) && &here.path == path && (self.branch.is_none() || self.branch == here.branch);
        }
        self.file.as_ref().is_some_and(|file| absolute(Path::new(file)) == here.file)
    }
}

/// Which open file a link means (as `FolioLink.resolve(among:)` in the app): a link names repo, branch
/// and path, never a folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Resolution {
    /// The index in the files given.
    Found(usize),
    /// The repo is there but not on this branch any more.
    BranchGone(String),
    /// The repo is there on the branch, without this path.
    Missing(String),
    /// The link names no repo that is there (or none): go by `file`.
    Unknown,
}

/// Which of the `open` files `link` means.
#[must_use]
pub fn resolve(link: &FolioLink, open: &[Here]) -> Resolution {
    let (Some(repo), Some(path)) = (&link.repo, &link.path) else { return Resolution::Unknown };
    let same: Vec<usize> = (0..open.len()).filter(|&i| open[i].repo.as_ref() == Some(repo)).collect();
    if same.is_empty() {
        return Resolution::Unknown;
    }
    let on_branch = match &link.branch {
        None => same,
        Some(branch) => {
            let on_it: Vec<usize> = same.into_iter().filter(|&i| open[i].branch.as_ref() == Some(branch)).collect();
            if on_it.is_empty() {
                return Resolution::BranchGone(branch.clone());
            }
            on_it
        }
    };
    match on_branch.iter().find(|&&i| &open[i].path == path) {
        Some(&i) => Resolution::Found(i),
        None => Resolution::Missing(path.clone()),
    }
}

/// Whether what the link points at is in `file`: the document itself, an annotation its sidecar has,
/// unresolved, whose text the markdown still has, or a passage the markdown has. Anchored as the app does.
#[must_use]
pub fn target_found(target: &LinkTarget, file: &Path) -> bool {
    let Ok(markdown) = std::fs::read_to_string(file) else { return false };
    match target {
        LinkTarget::Document => true,
        LinkTarget::Passage { text, before } => anchor_raw_chars(&markdown, before, Some(text)).is_some(),
        LinkTarget::Annotation { id } => {
            let Ok(sidecar) = Sidecar::load(&folio_path(file)) else { return false };
            let annotation = sidecar.pending().find(|a| &a.id == id);
            annotation.is_some_and(|a| anchor_raw_chars(&markdown, &a.context_before, a.target.as_deref()).is_some())
        }
    }
}

/// Why a link cannot be followed among the `open` files, None when it can. The same reasons the app
/// greys a link with.
#[must_use]
pub fn dead_reason(link: &FolioLink, open: &[Here]) -> Option<String> {
    let in_file = |file: &Path| (!target_found(&link.target, file)).then(|| format!("Not found in {}", file::name(file)));
    match resolve(link, open) {
        Resolution::Found(index) => in_file(&open[index].file),
        Resolution::BranchGone(branch) => Some(format!("{branch} isn't checked out any more")),
        Resolution::Missing(path) => Some(format!("{path} isn't in this checkout")),
        Resolution::Unknown => match &link.file {
            // Not in the set, but where the file was is still there.
            Some(file) if Path::new(file).is_file() => in_file(Path::new(file)),
            Some(file) => Some(match &link.repo {
                Some(repo) => format!("{repo} isn't in the set"),
                None => format!("{} isn't there any more", file::name(Path::new(file))),
            }),
            None => Some(link.repo.as_ref().map_or("The link names no file".to_string(), |repo| format!("{repo} isn't in the set"))),
        },
    }
}

/// Where a link whose branch is gone can go instead.
#[derive(Debug, PartialEq, Eq)]
pub struct Move<'a> {
    /// The branch the link names.
    pub from: String,
    /// The file, on the branch it is on now.
    pub to: &'a Here,
}

/// Where a link whose branch is gone can move to: the one checkout among `open` of the repo that
/// has the file. None when the link is not in that state, or two branches have the file (the reader's
/// call).
#[must_use]
pub fn moved_to<'a>(link: &FolioLink, open: &'a [Here]) -> Option<Move<'a>> {
    let Resolution::BranchGone(from) = resolve(link, open) else { return None };
    let mut has = open.iter().filter(|here| here.repo == link.repo && Some(&here.path) == link.path.as_ref());
    match (has.next(), has.next()) {
        (Some(to), None) => Some(Move { from, to }),
        _ => None,
    }
}

fn decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        match (bytes[i], bytes.get(i + 1).copied().and_then(hex), bytes.get(i + 2).copied().and_then(hex)) {
            (b'%', Some(high), Some(low)) => {
                out.push(u8::try_from(high * 16 + low).expect("two hex digits make one byte"));
                i += 3;
            }
            (b, ..) => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// A `folio://` link in a page, where it is and what it says.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Reference {
    /// 1-based.
    pub line: usize,
    /// The heading the link is under, else its line, short.
    pub context: String,
    /// The words of the markdown link (`[these](folio://…)`), empty for a bare one.
    pub label: String,
    /// The link as written.
    pub url: String,
    /// What it says.
    #[serde(flatten)]
    pub link: FolioLink,
}

/// The `folio://document`, `folio://annotation` and `folio://passage` links of `markdown`, in order.
/// A fenced block of code has none.
#[must_use]
pub fn references(markdown: &str) -> Vec<Reference> {
    let mut found = Vec::new();
    let mut heading: Option<String> = None;
    let mut fence = None;
    for (index, line) in markdown.lines().enumerate() {
        if in_code(&mut fence, line) {
            continue;
        }
        let hashes = line.len() - line.trim_start_matches('#').len();
        if hashes > 0 && line[hashes..].starts_with(' ') {
            let title = line.trim_start_matches('#').trim().trim_end_matches('#').trim();
            if !title.is_empty() {
                heading = Some(title.to_string());
            }
        }
        for (at, _) in line.match_indices("folio://") {
            let tail = &line[at..];
            let end = tail.find(|c: char| c.is_whitespace() || ")>]\"'".contains(c)).unwrap_or(tail.len());
            let url = &tail[..end];
            let Some(link) = FolioLink::parse(url) else { continue };
            found.push(Reference {
                line: index + 1,
                context: heading.clone().unwrap_or_else(|| snippet(line)),
                label: link_words(&line[..at]),
                url: url.to_string(),
                link,
            });
        }
    }
    found
}

/// The words of the markdown link whose target starts right after `before`: `[these](`.
fn link_words(before: &str) -> String {
    let Some(head) = before.strip_suffix("](") else { return String::new() };
    head.rfind('[').map_or_default(|open| head[open + 1..].trim().to_string())
}

/// A line without its list marker, short.
fn snippet(line: &str) -> String {
    let mut text = line.trim();
    for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ ", "> "] {
        if let Some(rest) = text.strip_prefix(marker) {
            text = rest.trim();
            break;
        }
    }
    if text.chars().count() > 80 {
        format!("{}…", text.chars().take(80).collect::<String>())
    } else {
        text.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sidecar::AnnotationKind;
    use crate::testing::{document, new_annotation, temp_dir};

    /// The open items of `markdown` with the default tags.
    fn items_in(markdown: &str) -> Vec<OpenItem> {
        open_items(markdown, &default_tag_names())
    }

    const MR: &str = "https://github.com/team/svc/pull/42#issuecomment-981";

    #[test]
    fn an_item_has_its_tag_text_address_and_line() {
        let doc = format!("# Notes\n\n- [ ] Key rotation: asked in review #waiting {MR}\n");
        let items = items_in(&doc);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].line, 3);
        assert_eq!(items[0].tag, "waiting");
        assert_eq!(items[0].text, "Key rotation: asked in review");
        assert_eq!(items[0].url.as_deref(), Some(MR));
        assert_eq!(items[0].folio, None);
    }

    #[test]
    fn the_three_tags_and_no_others() {
        let doc = "- [ ] a #investigate\n- [ ] b #waiting\n- [ ] c #replied\n- [ ] d #todo\n- [ ] e no tag\n";
        let tags: Vec<_> = items_in(doc).into_iter().map(|i| i.tag).collect();
        assert_eq!(tags, ["investigate", "waiting", "replied"]);
    }

    #[test]
    fn a_set_counts_the_tags_it_lists() {
        let doc = "- [ ] a #Blocked\n- [ ] b #waiting\n- [ ] c #todo\n- [ ] see issue#blocked\n";
        let names = vec!["blocked".to_string()];
        let items = open_items(doc, &names);
        assert_eq!(items.iter().map(|i| (i.tag.as_str(), i.text.as_str())).collect::<Vec<_>>(), [("blocked", "a")]);
        assert_eq!(items_in(doc).len(), 1);
    }

    #[test]
    fn a_tag_written_by_hand_gets_a_label_and_a_known_colour() {
        let tag: OpenTag = serde_json::from_str(r#"{"name":"blocked","color":"teal"}"#).unwrap();
        assert_eq!(tag.resolved(), OpenTag { name: "blocked".into(), label: "Blocked".into(), color: "gray".into() });
        assert_eq!(default_tags().iter().map(|t| t.color.as_str()).collect::<Vec<_>>(), ["green", "orange", "gray"]);
    }

    #[test]
    fn tags_ignore_case_and_may_come_first() {
        let items = items_in("- [ ] #Waiting asked Anna\n- [ ] ask #INVESTIGATE, later\n");
        assert_eq!(items.iter().map(|i| i.tag.as_str()).collect::<Vec<_>>(), ["waiting", "investigate"]);
        assert_eq!(items[0].text, "asked Anna");
        assert_eq!(items[1].text, "ask , later".replace(" ,", ","));
    }

    #[test]
    fn a_hash_inside_an_address_or_word_is_not_a_tag() {
        assert_eq!(items_in(&format!("- [ ] see {MR}#waiting\n")), []);
        assert_eq!(items_in("- [ ] issue#waiting\n"), []);
        assert_eq!(items_in("- [ ] a #waiting-room\n"), []);
    }

    #[test]
    fn ticked_and_plain_items_are_not_open() {
        let doc = "- [x] done #waiting\n- [X] done too #waiting\n- plain #waiting\n[ ] no marker #waiting\n- [ ]no space #waiting\n";
        assert_eq!(items_in(doc), []);
    }

    #[test]
    fn other_list_markers_and_indents_work() {
        let items = items_in("* [ ] star #waiting\n+ [ ] plus #waiting\n    - [ ] deep #investigate\n");
        assert_eq!(items.iter().map(|i| i.text.as_str()).collect::<Vec<_>>(), ["star", "plus", "deep"]);
    }

    #[test]
    fn numbered_task_items_are_open_items_and_can_be_ticked() {
        let doc = "1. [ ] first #waiting\n2) [ ] second #investigate\n  10. [ ] nested #replied\n";
        let items = items_in(doc);
        assert_eq!(items.iter().map(|i| (i.line, i.text.as_str())).collect::<Vec<_>>(), [(1, "first"), (2, "second"), (3, "nested")]);
        assert_eq!(tick(doc, 2).unwrap(), "1. [ ] first #waiting\n2) [x] second #investigate\n  10. [ ] nested #replied\n");
        // Not list items: no marker after the number, no space after it, or too many digits.
        assert_eq!(items_in("1 [ ] a #waiting\n1.[ ] b #waiting\n1234567890. [ ] c #waiting\n"), []);
    }

    #[test]
    fn a_folio_link_is_the_annotation_it_is_about() {
        let link = "folio://annotation/c3d4?repo=svc&branch=main&path=docs/t.md&file=/x/docs/t.md";
        let items = items_in(&format!("- [ ] Key rotation #waiting {MR} [Priya]({link})\n"));
        assert_eq!(items[0].folio.as_deref(), Some(link));
        assert_eq!(items[0].url.as_deref(), Some(MR));
        assert_eq!(items[0].text, "Key rotation");
    }

    #[test]
    fn a_link_to_the_document_is_what_the_item_is_about_too() {
        let link = "folio://document?repo=svc&branch=main&path=docs/t.md&file=/x/docs/t.md";
        let items = items_in(&format!("- [ ] Check the whole spec #investigate [spec.md]({link})\n"));
        assert_eq!(items[0].folio.as_deref(), Some(link));
        assert_eq!(items[0].text, "Check the whole spec");
    }

    #[test]
    fn a_markdown_link_to_an_address_is_left_out_of_the_text() {
        let items = items_in(&format!("- [ ] Asked in [the MR]({MR}) about rotation #waiting\n"));
        assert_eq!(items[0].url.as_deref(), Some(MR));
        assert_eq!(items[0].text, "Asked in about rotation");
        // A link that is not to an address stays in the words.
        assert_eq!(items_in("- [ ] see [notes](notes.md) #waiting\n")[0].text, "see [notes](notes.md)");
    }

    #[test]
    fn brackets_before_a_link_keep_the_words_between_them() {
        let text = |item: &str| items_in(&format!("- [ ] {item} #waiting\n"))[0].text.clone();
        assert_eq!(text(&format!("See [[tokens]] for rotation, asked in [the MR]({MR})")), "See [[tokens]] for rotation, asked in");
        assert_eq!(text(&format!("Check [RFC 6749] refresh rules [the MR]({MR})")), "Check [RFC 6749] refresh rules");
        // One that is never closed is a bracket, not the start of the link after it.
        assert_eq!(text(&format!("Range [0, 1) or not [the MR]({MR})")), "Range [0, 1) or not");
        // A link's own words may have brackets in them.
        assert_eq!(text(&format!("Rotation [re: [draft] the MR]({MR})")), "Rotation");
    }

    #[test]
    fn the_first_nested_line_is_the_note() {
        let doc = "- [ ] Rotation #replied\n  - Sam: the family is revoked by the gateway\n  - second\n- [ ] Next #waiting\n";
        let items = items_in(doc);
        assert_eq!(items[0].note.as_deref(), Some("Sam: the family is revoked by the gateway"));
        assert_eq!(items[1].note, None);
    }

    #[test]
    fn a_line_at_the_same_indent_is_not_nested() {
        let items = items_in("- [ ] a #waiting\n- [ ] b #waiting\n\n  later paragraph\n");
        assert_eq!(items[0].note, None);
        assert_eq!(items[1].note.as_deref(), Some("later paragraph"));
    }

    #[test]
    fn code_blocks_have_no_items() {
        assert_eq!(items_in("```\n- [ ] in code #waiting\n```\n"), []);
        assert_eq!(items_in("```\nx\n```\n- [ ] after #waiting\n").len(), 1);
    }

    #[test]
    fn tilde_fences_and_longer_fences_are_code_too() {
        // A tilde fence, as the engine reads one.
        assert_eq!(items_in("~~~\n- [ ] in code #waiting\n~~~\n"), []);
        // A four-backtick block that shows a three-backtick one stays open until its own fence.
        let doc = "````md\n```\n- [ ] in code #waiting\n```\n````\n- [ ] after #waiting\n";
        let items = items_in(doc);
        assert_eq!(items.iter().map(|i| i.line).collect::<Vec<_>>(), [6]);
        // A backtick line does not close a tilde block, and an info string does not close one.
        assert_eq!(items_in("~~~\n```\n- [ ] a #waiting\n~~~\n"), []);
        assert_eq!(items_in("```\n```js\n- [ ] a #waiting\n```\n"), []);
        // Links in such a block are not references either.
        let refs = references("~~~\nfolio://document?path=t.md\n~~~\n[spec](folio://document?path=t.md)\n");
        assert_eq!(refs.iter().map(|r| r.line).collect::<Vec<_>>(), [4]);
    }

    #[test]
    fn windows_line_endings_work() {
        let items = items_in("- [ ] a #waiting\r\n  - note\r\n- [ ] b #replied\r\n");
        assert_eq!(items.len(), 2);
        assert_eq!(items[0].text, "a");
        assert_eq!(items[0].note.as_deref(), Some("note"));
    }

    #[test]
    fn ticking_an_item_changes_only_its_box() {
        let doc = "# Notes\n\n- [ ] a #waiting\n- [ ] b #waiting\n";
        assert_eq!(tick(doc, 3).unwrap(), "# Notes\n\n- [x] a #waiting\n- [ ] b #waiting\n");
        assert_eq!(tick("  * [ ] deep #waiting", 1).unwrap(), "  * [x] deep #waiting");
        assert_eq!(tick("- [ ] crlf #waiting\r\n- [ ] b\r\n", 1).unwrap(), "- [x] crlf #waiting\r\n- [ ] b\r\n");
    }

    #[test]
    fn ticking_what_is_not_an_open_item_changes_nothing() {
        assert_eq!(tick("- [x] done\n", 1), None);
        assert_eq!(tick("plain\n", 1), None);
        assert_eq!(tick("- [ ] a\n", 2), None);
    }

    #[test]
    fn a_link_parses_to_its_target_and_place() {
        let link =
            FolioLink::parse("folio://passage?repo=svc&branch=fix/logout&path=docs/t.md&file=/x/a%20b.md&q=rotate%20on&before=We%20")
                .unwrap();
        assert_eq!(link.target, LinkTarget::Passage { text: "rotate on".into(), before: "We ".into() });
        assert_eq!(
            (link.repo.as_deref(), link.branch.as_deref(), link.path.as_deref()),
            (Some("svc"), Some("fix/logout"), Some("docs/t.md"))
        );
        assert_eq!(link.file.as_deref(), Some("/x/a b.md"));
        assert_eq!(FolioLink::parse("folio://annotation/c3d4?file=/x").unwrap().target, LinkTarget::Annotation { id: "c3d4".into() });
        assert_eq!(FolioLink::parse("folio://document?path=a.md").unwrap().target, LinkTarget::Document);
        assert_eq!(FolioLink::parse("folio://wiki?name=x"), None);
        assert_eq!(FolioLink::parse("folio://passage?repo=svc"), None);
        assert_eq!(FolioLink::parse("https://example.com"), None);
    }

    #[test]
    fn a_link_points_to_a_file_by_repo_branch_and_path() {
        // A real file: an absolute path means something else on Windows ("/w/…" has no drive).
        let file = temp_dir("points").join("t.md");
        std::fs::write(&file, "x\n").unwrap();
        let here = Here { repo: Some("svc".into()), branch: Some("main".into()), path: "docs/t.md".into(), file: file.clone() };
        let link = |q: &str| FolioLink::parse(&format!("folio://document?{q}")).unwrap();
        assert!(link("repo=svc&branch=main&path=docs/t.md").points_to(&here));
        assert!(link("repo=svc&path=docs/t.md").points_to(&here));
        assert!(!link("repo=svc&branch=fix&path=docs/t.md").points_to(&here));
        assert!(!link("repo=svc&branch=main&path=docs/u.md").points_to(&here));
        assert!(!link("repo=other&branch=main&path=docs/t.md").points_to(&here));
        // The place wins over `file`; an older link has only `file`.
        let there = file.to_string_lossy();
        assert!(!link(&format!("repo=svc&branch=fix&path=docs/t.md&file={there}")).points_to(&here));
        assert!(link(&format!("file={there}")).points_to(&here));
        assert!(!link(&format!("file={}", file.with_file_name("u.md").to_string_lossy())).points_to(&here));
    }

    #[test]
    fn references_have_their_line_heading_and_words() {
        let doc = "Intro [spec](folio://document?path=t.md) here\n\n## Rotation ##\n\n- [Priya: “Does”](folio://annotation/c3d4?path=t.md) and folio://passage?path=t.md&q=x.\n```\nfolio://document?path=t.md\n```\n[[page]] [web](https://x)\n";
        let refs = references(doc);
        assert_eq!(refs.len(), 3);
        assert_eq!(
            (refs[0].line, refs[0].context.as_str(), refs[0].label.as_str()),
            (1, "Intro [spec](folio://document?path=t.md) here", "spec")
        );
        assert_eq!((refs[1].line, refs[1].context.as_str(), refs[1].label.as_str()), (5, "Rotation", "Priya: “Does”"));
        assert_eq!(refs[1].url, "folio://annotation/c3d4?path=t.md");
        assert_eq!(refs[2].label, "");
        assert_eq!(refs[2].link.target, LinkTarget::Passage { text: "x.".into(), before: String::new() });
    }

    fn here(branch: &str, path: &str) -> Here {
        Here { repo: Some("svc".into()), branch: Some(branch.into()), path: path.into(), file: format!("/nowhere/{branch}/{path}").into() }
    }

    #[test]
    fn a_link_resolves_to_an_open_file_or_says_why_not() {
        let open = [here("main", "docs/t.md"), here("fix", "docs/u.md")];
        let link = |q: &str| FolioLink::parse(&format!("folio://document?{q}")).unwrap();
        assert_eq!(resolve(&link("repo=svc&branch=main&path=docs/t.md"), &open), Resolution::Found(0));
        assert_eq!(resolve(&link("repo=svc&path=docs/u.md"), &open), Resolution::Found(1));
        assert_eq!(resolve(&link("repo=svc&branch=gone&path=docs/t.md"), &open), Resolution::BranchGone("gone".into()));
        assert_eq!(resolve(&link("repo=svc&branch=main&path=docs/x.md"), &open), Resolution::Missing("docs/x.md".into()));
        assert_eq!(resolve(&link("repo=other&branch=main&path=docs/t.md"), &open), Resolution::Unknown);
        assert_eq!(resolve(&link("file=/x/y.md"), &open), Resolution::Unknown);
        let reasons = |q: &str| dead_reason(&link(q), &open);
        assert_eq!(reasons("repo=svc&branch=gone&path=docs/t.md").as_deref(), Some("gone isn't checked out any more"));
        assert_eq!(reasons("repo=svc&branch=main&path=docs/x.md").as_deref(), Some("docs/x.md isn't in this checkout"));
        assert_eq!(reasons("repo=other&path=a.md&file=/no/such.md").as_deref(), Some("other isn't in the set"));
        assert_eq!(reasons("file=/no/such.md").as_deref(), Some("such.md isn't there any more"));
    }

    #[test]
    fn a_link_with_a_gone_branch_moves_to_the_only_checkout_that_has_the_file() {
        let link = FolioLink::parse("folio://document?repo=svc&branch=gone&path=docs/t.md").unwrap();
        let main = here("main", "docs/t.md");
        assert_eq!(moved_to(&link, &[main.clone(), here("fix", "docs/u.md")]), Some(Move { from: "gone".into(), to: &main }));
        // Two branches have it: the reader's call. Nothing is gone: nothing moves.
        assert_eq!(moved_to(&link, &[here("main", "docs/t.md"), here("fix", "docs/t.md")]), None);
        assert_eq!(moved_to(&link, &[here("fix", "docs/u.md")]), None);
        let live = FolioLink::parse("folio://document?repo=svc&branch=main&path=docs/t.md").unwrap();
        assert_eq!(moved_to(&live, &[here("main", "docs/t.md")]), None);
    }

    #[test]
    fn a_target_is_found_while_the_file_still_has_it() {
        let file = document("target", "We rotate on every use. Then we rotate again.\n");
        let highlight = new_annotation(AnnotationKind::Highlight, "We ", Some("rotate on every use"));
        crate::commands::annotate::run(&file, highlight).unwrap();
        let sidecar = folio_path(&file);
        let id = Sidecar::load(&sidecar).unwrap().annotations[0].id.clone();
        let passage = |text: &str, before: &str| LinkTarget::Passage { text: text.into(), before: before.into() };
        assert!(target_found(&LinkTarget::Document, &file));
        assert!(target_found(&passage("rotate again", ""), &file));
        assert!(target_found(&LinkTarget::Annotation { id: id.clone() }, &file));
        assert!(!target_found(&LinkTarget::Annotation { id: "ann_nope".into() }, &file));
        assert!(!target_found(&LinkTarget::Document, &file.with_file_name("missing.md")));
        // Edited away: the passage and the annotation's text are gone.
        std::fs::write(&file, "Tokens are replaced on every refresh.\n").unwrap();
        assert!(!target_found(&passage("rotate again", ""), &file));
        assert!(!target_found(&LinkTarget::Annotation { id }, &file));
    }
}
