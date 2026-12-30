//! The sidecar: annotations and their replies, reading and writing them, and anchoring them in the markdown.

use crate::file;
use serde::{Deserialize, Serialize};
use std::hash::{BuildHasher, Hasher, RandomState};
use std::ops::Range;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

/// The names of an enum whose variants are written as one word: in the sidecar (as `serde` writes them), in the
/// CLI's options and in what is printed.
macro_rules! names {
    ($type:ident { $($variant:ident => $name:literal),+ $(,)? }) => {
        impl $type {
            /// Every name.
            pub const NAMES: &[&str] = &[$($name),+];

            /// The name, as the sidecar has it.
            #[must_use]
            pub fn name(self) -> &'static str {
                match self {
                    $(Self::$variant => $name),+
                }
            }

            /// The one called `name`.
            #[must_use]
            pub fn from_name(name: &str) -> Option<Self> {
                match name {
                    $($name => Some(Self::$variant),)+
                    _ => None,
                }
            }
        }

        impl std::fmt::Display for $type {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(self.name())
            }
        }
    };
}

/// What an annotation asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AnnotationKind {
    /// Put `replacement` in place of `target`.
    Replace,
    /// Take `target` out.
    Delete,
    /// Put `replacement` in after `context_before`.
    Insert,
    /// A remark. Nothing changes in the markdown.
    Comment,
    /// A mark on `target`. Nothing changes in the markdown.
    Highlight,
    /// The reader looked at a change in the file since its last commit and kept it. Written by the app, already
    /// resolved: `target` is the changed text (none for text taken out: the point is after `context_before`).
    Reviewed,
}

/// Where an annotation or a reply was written.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum AnnotationSource {
    /// By the person, in the app or the CLI.
    Local,
    /// By an agent.
    Agent,
    /// On GitHub.
    Github,
    /// On GitLab.
    Gitlab,
}

names!(AnnotationKind {
    Replace => "replace",
    Delete => "delete",
    Insert => "insert",
    Comment => "comment",
    Highlight => "highlight",
    Reviewed => "reviewed",
});

names!(AnnotationSource {
    Local => "local",
    Agent => "agent",
    Github => "github",
    Gitlab => "gitlab",
});

/// A reply on an annotation's thread.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ThreadReply {
    /// Unique in the thread.
    pub id: String,
    /// The name shown for who wrote it.
    pub author: String,
    /// Where it was written.
    pub source: AnnotationSource,
    /// What it says.
    pub body: String,
    /// When, as an ISO 8601 UTC time.
    pub created: String,
}

/// How an annotation was resolved. `Resolved` is only read (spec value, never written).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ResolvedAs {
    /// A suggestion was applied to the markdown, or a highlight accepted.
    Accepted,
    /// A suggestion or a highlight was turned down.
    Rejected,
    /// Resolved without saying how.
    Resolved,
    /// A comment was dealt with.
    Dismissed,
}

/// What the reader decided about an annotation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    /// Take it.
    Accept,
    /// Turn it down.
    Reject,
}

impl ResolvedAs {
    /// The outcome of a decision on an annotation: a comment is dismissed either way; a suggestion or highlight is
    /// accepted or rejected.
    #[must_use]
    pub fn outcome(kind: AnnotationKind, decision: Decision) -> Self {
        match (kind, decision) {
            (AnnotationKind::Comment, _) => Self::Dismissed,
            (_, Decision::Accept) => Self::Accepted,
            (_, Decision::Reject) => Self::Rejected,
        }
    }
}

/// A suggestion, comment or highlight on the markdown, and its thread. The fields are those of the file, which people
/// and agents also write by hand, so it holds whatever combination of them it was given.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Annotation {
    /// Unique in the sidecar.
    pub id: String,
    /// What it asks for.
    pub kind: AnnotationKind,
    /// Where it was written.
    pub source: AnnotationSource,
    /// The name shown for who wrote it.
    pub author: String,
    /// The rendered text just before its place, which finds it.
    pub context_before: String,
    /// The rendered text it is about. None for an insert, and for a comment on a place.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target: Option<String>,
    /// The new text of a replace or an insert.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub replacement: Option<String>,
    /// What a comment says, or why a suggestion is made.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub comment: Option<String>,
    /// When, as an ISO 8601 UTC time.
    pub created: String,
    /// Whether it has been dealt with. It stays in the sidecar either way.
    pub resolved: bool,
    /// How it was resolved.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resolved_as: Option<ResolvedAs>,
    /// When it was resolved, as an ISO 8601 UTC time.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resolved_at: Option<String>,
    /// Oldest first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub replies: Vec<ThreadReply>,
}

/// What a new annotation is given. The id and the time are assigned when it is added (`Sidecar::add`).
#[derive(Debug, Clone)]
pub struct NewAnnotation {
    /// What it asks for.
    pub kind: AnnotationKind,
    /// Where it was written.
    pub source: AnnotationSource,
    /// The name shown for who wrote it.
    pub author: String,
    /// The rendered text just before its place.
    pub context_before: String,
    /// The rendered text it is about.
    pub target: Option<String>,
    /// The new text of a replace or an insert.
    pub replacement: Option<String>,
    /// What a comment says, or why a suggestion is made.
    pub comment: Option<String>,
}

/// Why a new annotation may not be added (`Sidecar::add_checked`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AddProblem {
    /// A field that its kind needs is not given.
    Missing {
        /// The field's name, as the sidecar has it.
        field: &'static str,
        /// The kind that needs it.
        kind: AnnotationKind,
    },
    /// It is of a kind that only the app writes.
    AppOnly,
    /// `context_before` + `target` is not in the document.
    NotFound,
    /// It fits more than one place.
    Ambiguous,
}

/// The problem, in the words of the sidecar's fields. A caller with names or advice of its own words it itself.
impl std::fmt::Display for AddProblem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Missing { field, kind } => write!(f, "{field} is required for kind '{kind}'"),
            Self::AppOnly => f.write_str("kind 'reviewed' is written by the app, when a change is marked reviewed"),
            Self::NotFound => f.write_str("context_before + target is not in the document"),
            Self::Ambiguous => f.write_str("context_before + target is there more than once"),
        }
    }
}

impl NewAnnotation {
    /// Refuses it without a field that its kind needs.
    fn check_fields(&self) -> Result<(), AddProblem> {
        // Empty is as good as missing: an empty target marks nothing, so a delete or highlight of it does
        // nothing. A replace's replacement may be empty: replacing with nothing is a deletion.
        let given = |value: &Option<String>| value.as_ref().is_some_and(|v| !v.is_empty());
        let field = match self.kind {
            AnnotationKind::Replace | AnnotationKind::Delete | AnnotationKind::Highlight if !given(&self.target) => "target",
            AnnotationKind::Replace if self.replacement.is_none() => "replacement",
            AnnotationKind::Insert if !given(&self.replacement) => "replacement",
            // Spaces are no comment either (unlike a target or an insert, where they are text).
            AnnotationKind::Comment if self.comment.as_ref().is_none_or(|c| c.trim().is_empty()) => "comment",
            AnnotationKind::Reviewed => return Err(AddProblem::AppOnly),
            _ => return Ok(()),
        };
        Err(AddProblem::Missing { field, kind: self.kind })
    }
}

impl Annotation {
    /// Marks it resolved by `decision`, at the time `at`.
    pub fn resolve(&mut self, decision: Decision, at: String) {
        self.resolved = true;
        self.resolved_as = Some(ResolvedAs::outcome(self.kind, decision));
        self.resolved_at = Some(at);
    }

    /// Where `target` is in the markdown `doc`, in bytes.
    ///
    /// Four passes, until one finds it:
    /// 1. Raw exact: search raw markdown bytes (backward-compatible).
    /// 2. Raw spaced: same with a single space between context and target.
    /// 3. Stripped: strip inline markdown markers, search rendered plain text,
    ///    then map the found position back to raw byte offsets.
    /// 4. Normalized: the same without stray markers and with whitespace collapsed.
    ///
    /// The copies in the raw markdown and in the rendered text both count for whether it is the only one.
    ///
    /// For `insert`/`comment` (no target) both ends are the same insertion point.
    #[must_use]
    pub fn anchor(&self, doc: &str) -> Option<Place> {
        anchor_raw_bytes(doc, &self.context_before, self.target.as_deref())
    }
}

/// Where the text of an annotation is in a document.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Place {
    /// The start and end of the target; without a target, the insertion point twice.
    pub range: (usize, usize),
    /// Whether the annotation fits nowhere else. When it does, `range` is the first place it fits: enough to show it
    /// at, but not to edit.
    pub unique: bool,
}

impl Place {
    /// The start of the document, where an annotation without any text to find it by goes.
    const START: Self = Self { range: (0, 0), unique: true };

    /// The same place with its offsets counted another way.
    fn map(self, convert: impl Fn((usize, usize)) -> (usize, usize)) -> Self {
        Self { range: convert(self.range), ..self }
    }
}

/// Search `doc` for `context_before` + `target`, in byte offsets into `doc`. Shared by `Annotation::anchor` (CLI patching) and
/// `anchor_raw_chars` (browser raw-mode anchoring) so both work off the same
/// proven 4-pass matcher without requiring a full `Annotation` in hand.
fn anchor_raw_bytes(doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    or_without_hard_breaks(context_before, target, |context, target| anchor_raw_bytes_once(doc, context, target))
}

fn anchor_raw_bytes_once(doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    if context_before.is_empty() && target.is_none_or(str::is_empty) {
        return Some(Place::START);
    }
    // Decode HTML entities from annotation values so that agents who copied
    // raw entity text (e.g. &amp;) match the same way as agents who used the
    // rendered output (e.g. &).
    let ctx_decoded = decode_html_entities(context_before);
    let tgt_decoded = target.map(decode_html_entities);
    let has_entities = ctx_decoded != context_before || tgt_decoded.as_deref() != target;

    // context_before/target may themselves contain markdown syntax (e.g. an
    // agent copied a raw table row, pipes and all, into context_before) that
    // won't appear verbatim in the already-stripped document — strip them the
    // same way before searching, mirroring what anchor_chars (the browser's
    // rendered-text resolver) already does. Stripping plain text is a no-op,
    // so this only ever adds matches, never removes ones passes 1/2 found.
    let stripped = strip_markdown(doc);
    let stripped_lower = fold_case(&stripped.text);
    let ctx_stripped = strip_markdown(&ctx_decoded).text;
    let tgt_stripped = tgt_decoded.as_deref().map(|target| strip_markdown(target).text);
    let ctx = fold_case(&ctx_stripped);
    let tgt = tgt_stripped.as_deref().map(fold_case);
    let rendered = find_after(&stripped_lower, &ctx, tgt.as_deref().unwrap_or_default());

    // --- Passes 1 & 2: raw search ---
    // Skip when the annotation contained HTML entities: the decoded text may
    // produce partial-entity matches against the raw bytes (e.g. "&" matching
    // the "&" inside "&amp;"), so fall straight to the stripped pass instead.
    if !has_entities {
        let doc_lower = fold_case(doc);
        let (ctx, tgt) = (fold_case(&ctx_decoded), fold_case(tgt_decoded.as_deref().unwrap_or_default()));
        let starts =
            starts_after(&doc_lower, &ctx, &tgt).filter(|start| target.is_none() || !ends_at_partial_entity(&doc_lower, start + tgt.len()));
        if let Some((start, alone)) = first_of(starts) {
            // The raw search passes over a copy with markup in it, which plain fields may as well mean: "the limit" is
            // also "the **limit**". Fields that have markup themselves say which copy they mean.
            let plain = ctx_stripped == ctx_decoded && tgt_stripped == tgt_decoded;
            let same = |place: Place| place.unique && place.range.0 == stripped.index_at(start);
            return Some(Place { range: (start, start + tgt.len()), unique: alone && (!plain || rendered.is_none_or(same)) });
        }
    }

    // --- Pass 3: stripped search ---
    let Some(tgt) = tgt else {
        return rendered.map(|place| place.map(|(at, _)| (stripped.source_end(at), stripped.source_end(at))));
    };
    // A target that is only markup strips to nothing: an empty range, not a reversed one.
    let in_source = |(from, to): (usize, usize)| {
        let start = stripped.source_start(from);
        (start, stripped.source_end(to).max(start))
    };
    if let Some(place) = rendered {
        return Some(place.map(in_source));
    }

    // Pass 4: normalized fuzzy — strip stray markers and collapse whitespace,
    // then search again with a warning when this fallback is used.
    // Also strip a stray leading/trailing table pipe: context_before
    // can end mid-row (e.g. "...text |") without the row's own "|"
    // prefix, so strip_markdown never recognizes it as table syntax
    // and leaves the pipe (and its padding space) in place.
    let norm_ctx = Normalized::of(strip_trailing_table_pipe(&ctx)).text;
    let norm_tgt = Normalized::of(strip_leading_table_pipe(&tgt)).text;
    let normalized = Normalized::of(&stripped_lower);
    let (at, unique) = first_of(occurrences(&normalized.text, format!("{norm_ctx}{norm_tgt}")))?;
    let norm_from = char_count(&normalized.text[..at]) + char_count(&norm_ctx);
    let range = in_source(normalized.original_range(norm_from, norm_from + char_count(&norm_tgt))?);
    eprintln!("warning: strict anchor failed, matched via normalization at offset {}", range.0);
    Some(Place { range, unique })
}

/// What may stand between the context and the target: nothing, or a space that neither of them has.
const SEPARATORS: [&str; 2] = ["", " "];

/// Where `target` is in `text`, right after `context` or a space from it, in characters.
fn find_after(text: &str, context: &str, target: &str) -> Option<Place> {
    let (start, unique) = first_of(starts_after(text, context, target))?;
    let from = char_count(&text[..start]);
    Some(Place { range: (from, from + char_count(target)), unique })
}

/// The byte where each copy of `target` right after `context` starts in `text`, then of each a space from it.
fn starts_after<'a>(text: &'a str, context: &'a str, target: &'a str) -> impl Iterator<Item = usize> + 'a {
    // Without a target, the place after the space is the same one.
    let separators = if target.is_empty() { &SEPARATORS[..1] } else { &SEPARATORS[..] };
    separators.iter().flat_map(move |separator| {
        occurrences(text, format!("{context}{separator}{target}")).map(move |at| at + context.len() + separator.len())
    })
}

/// Where `needle` is in `text`, in bytes, copies that overlap included. An empty one is nowhere.
fn occurrences(text: &str, needle: String) -> impl Iterator<Item = usize> + '_ {
    let mut from = 0;
    std::iter::from_fn(move || {
        let first = needle.chars().next()?;
        let at = from + text[from..].find(&needle)?;
        from = at + first.len_utf8();
        Some(at)
    })
}

/// The first of `places`, and whether there is no other.
fn first_of(mut places: impl Iterator<Item = usize>) -> Option<(usize, bool)> {
    let first = places.next()?;
    Some((first, places.all(|place| place == first)))
}

fn char_count(text: &str) -> usize {
    text.chars().count()
}

/// Lowercases `s` for case-insensitive anchoring without moving any offset: a character
/// whose lowercase is another length (`İ` is two characters, the Kelvin sign `K` is one byte
/// as `k`) is left as it is, so byte and char positions in the result are those of `s`.
fn fold_case(s: &str) -> String {
    s.chars()
        .map(|c| {
            let mut lower = c.to_lowercase();
            match (lower.next(), lower.next()) {
                (Some(l), None) if l.len_utf8() == c.len_utf8() => l,
                _ => c,
            }
        })
        .collect()
}

/// Char-offset variant of `anchor_raw_bytes`, for the browser's CM6 raw-mode editor.
/// Like `anchor_raw_bytes`, but converts the result to **char** indices (JS
/// string offsets are per-code-unit, not per-byte) into the raw, unstripped
/// `doc` — i.e. offsets that cover the literal source text including `**`,
/// `#`, list markers, table pipes, etc.
#[must_use]
pub fn anchor_raw_chars(doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    let place = anchor_raw_bytes(doc, context_before, target)?;
    Some(place.map(|(from, to)| (char_count(&doc[..from]), char_count(&doc[..to]))))
}

/// `anchor_raw_chars` with UTF-16 offsets, which is how the macOS source editor (an
/// `NSString`) counts: a character outside the BMP is two units there and one char here.
#[must_use]
pub fn anchor_raw_utf16(doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    anchor_raw_chars(doc, context_before, target).map(|place| place.map(|range| utf16_range(doc, range)))
}

/// A range of characters in `text`, as UTF-16 offsets.
fn utf16_range(text: &str, (from, to): (usize, usize)) -> (usize, usize) {
    let utf16 = |index: usize| text.chars().take(index).map(char::len_utf16).sum();
    (utf16(from), utf16(to))
}

/// How many characters of context a selection has at least, where there are as many.
const CONTEXT_LENGTH: usize = 30;

/// The words a selection is anchored by, as rendered text.
#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct RenderedSelection {
    /// The selected text; empty for a point.
    pub target: String,
    /// The 30 characters before it, or as many more as it takes to be found nowhere else. When nothing tells it from
    /// another copy (the text before it runs out first), 30.
    pub context_before: String,
}

/// The words a selection of the raw markdown `doc` is anchored by, as rendered text (what
/// the preview and `folio render` show, which is what agents copy their contexts from),
/// without markdown syntax. `from` and `to` are UTF-16 offsets into `doc`; the same one twice is a point, which has
/// only the words before it. `None` when none of the selection is rendered text (only markup, or code in a fenced
/// block).
#[must_use]
pub fn rendered_selection(doc: &str, from: usize, to: usize) -> Option<RenderedSelection> {
    let byte_at = |utf16: usize| {
        let mut units = 0;
        for (byte, c) in doc.char_indices() {
            if units >= utf16 {
                return byte;
            }
            units += c.len_utf16();
        }
        doc.len()
    };
    let (from_byte, to_byte) = (byte_at(from), byte_at(to));
    let stripped = strip_markdown(doc);
    let chars: Vec<char> = stripped.text.chars().collect();
    let (first, last) = (stripped.index_at(from_byte), stripped.index_at(to_byte));
    if first >= last && from != to {
        return None;
    }
    let target: String = chars[first..last].iter().collect();
    let context = |length: usize| chars[first - length..first].iter().collect::<String>();
    let finds_it = |length: usize| {
        let place = anchor_raw_bytes(doc, &context(length), Some(target.as_str()).filter(|target| !target.is_empty()));
        place.is_some_and(|place| place.unique && stripped.index_at(place.range.0) == first)
    };
    let shortest = first.min(CONTEXT_LENGTH);
    let length = if finds_it(shortest) || !finds_it(first) {
        shortest
    } else {
        // Halving the range down to a length that finds it, where one character less does not.
        let (mut short, mut long) = (shortest, first);
        while long - short > 1 {
            let middle = short.midpoint(long);
            if finds_it(middle) {
                long = middle;
            } else {
                short = middle;
            }
        }
        long
    };
    let context_before = context(length);
    Some(RenderedSelection { target, context_before })
}

/// Markdown without its markers, and where in the markdown each character came from.
#[derive(Default)]
struct Stripped {
    text: String,
    /// One for each character of `text`.
    sources: Vec<Source>,
}

/// The bytes a rendered character was written as: its own, or those of the HTML entity it decodes.
#[derive(Clone, Copy)]
struct Source {
    start: usize,
    len: usize,
}

impl Stripped {
    fn push(&mut self, ch: char, source: Source) {
        self.text.push(ch);
        self.sources.push(source);
    }

    /// Adds characters of the markdown as they are.
    fn push_literal(&mut self, chars: &[(usize, char)]) {
        for &(start, ch) in chars {
            self.push(ch, Source { start, len: ch.len_utf8() });
        }
    }

    /// Adds the text of the inline markdown at `bytes` in `doc`.
    fn push_inline(&mut self, doc: &str, bytes: Range<usize>) {
        let inner = strip_from(&doc[bytes.clone()], Position::MidLine);
        self.text.push_str(&inner.text);
        self.sources.extend(inner.sources.iter().map(|source| Source { start: bytes.start + source.start, len: source.len }));
    }

    /// The first character from the byte `at` in the markdown on.
    fn index_at(&self, at: usize) -> usize {
        self.sources.partition_point(|source| source.start < at)
    }

    /// Where the character at `index` starts in the markdown; past the last one, where that ends.
    fn source_start(&self, index: usize) -> usize {
        self.sources.get(index).map_or_else(|| self.source_end(index), |source| source.start)
    }

    /// Where the characters before `index` end in the markdown.
    fn source_end(&self, index: usize) -> usize {
        index.checked_sub(1).map_or(0, |last| self.sources[last].start + self.sources[last].len)
    }
}

/// Strip inline and block-level markdown markers from `doc`.
///
/// Block boundaries (newlines) are dropped; text is concatenated with no separator.
fn strip_markdown(doc: &str) -> Stripped {
    if !doc.contains("\r\n") {
        return strip_from(doc, Position::LineStart);
    }
    // Windows line endings: the line rules look for "\n" only, so strip each "\r\n" to "\n" and
    // map the offsets back into `doc`. The k-th "\r" removed leaves its "\n" at `p - k`, and every
    // offset from there on moves one byte further for it.
    let removed: Vec<usize> = doc.match_indices("\r\n").enumerate().map(|(k, (p, _))| p - k).collect();
    let mut stripped = strip_from(&doc.replace("\r\n", "\n"), Position::LineStart);
    for source in &mut stripped.sources {
        source.start += removed.partition_point(|&r| r <= source.start);
    }
    stripped
}

/// Where in a line the text to strip goes on: block markers (`#`, `- `, a fence) count only at its start.
#[derive(Clone, Copy, PartialEq)]
enum Position {
    LineStart,
    MidLine,
}

fn char_at(chars: &[(usize, char)], index: usize) -> Option<char> {
    chars.get(index).map(|&(_, c)| c)
}

/// The index of the first character from `from` on that is not `wanted`.
fn skip_while(chars: &[(usize, char)], from: usize, wanted: impl Fn(char) -> bool) -> usize {
    from + chars[from..].iter().take_while(|&&(_, c)| wanted(c)).count()
}

/// The index of the newline that ends the line `from` is on, or of the end of the text.
fn line_end(chars: &[(usize, char)], from: usize) -> usize {
    skip_while(chars, from, |c| c != '\n')
}

/// The next run of exactly `len` `marker`s on the line, from `from` on: what closes the one that opened.
fn closing_run(chars: &[(usize, char)], from: usize, marker: char, len: usize) -> Option<Range<usize>> {
    let end = line_end(chars, from);
    let mut at = from;
    while at < end {
        let run = at..skip_while(chars, at, |c| c == marker);
        if run.len() == len {
            return Some(run);
        }
        // Another length is content.
        at = run.end.max(at + 1);
    }
    None
}

/// The end of the fenced block (```` ``` ```` or `~~~`) that opens at `from`, or None when no fence does.
/// One that is never closed goes on to the end of the text.
fn fenced_block_end(chars: &[(usize, char)], from: usize) -> Option<usize> {
    let marker = char_at(chars, from).filter(|c| matches!(c, '`' | '~'))?;
    let info = skip_while(chars, from, |c| c == marker);
    let len = info - from;
    if len < 3 {
        return None;
    }
    let mut end = line_end(chars, info);
    while end < chars.len() {
        // The closing fence may be indented, as the opening one may (a block in a list item).
        let fence = skip_while(chars, end + 1, |c| matches!(c, ' ' | '\t'));
        let after = skip_while(chars, fence, |c| c == marker);
        end = line_end(chars, after);
        if after - fence >= len {
            break;
        }
    }
    Some(end)
}

/// A markdown link: the characters of its text, and where it ends.
struct Link {
    text: Range<usize>,
    end: usize,
}

/// The `[text](url)` whose `[` is at `open`, all on one line.
fn link_at(chars: &[(usize, char)], open: usize) -> Option<Link> {
    let close = skip_while(chars, open + 1, |c| !matches!(c, ']' | '\n'));
    if char_at(chars, close) != Some(']') || char_at(chars, close + 1) != Some('(') {
        return None;
    }
    let url_end = skip_while(chars, close + 2, |c| !matches!(c, ')' | '\n'));
    (char_at(chars, url_end) == Some(')')).then(|| Link { text: open + 1..close, end: url_end + 1 })
}

#[expect(clippy::too_many_lines, reason = "one pass over the text, whose branches share its position and its output")]
fn strip_from(doc: &str, position: Position) -> Stripped {
    let mut out = Stripped::default();
    let chars: Vec<(usize, char)> = doc.char_indices().collect();
    let bytes = |range: Range<usize>| {
        let byte = |index: usize| chars.get(index).map_or(doc.len(), |&(byte, _)| byte);
        byte(range.start)..byte(range.end)
    };
    let mut position = position;
    let mut i = 0;

    while i < chars.len() {
        let (start, ch) = chars[i];
        let next = char_at(&chars, i + 1);

        if ch == '\n' {
            // A hard break ("  \n") is a node in the preview, with no text, so
            // its two spaces are not part of the rendered text.
            if out.text.ends_with("  ") {
                out.text.truncate(out.text.trim_end_matches(' ').len());
                out.sources.truncate(char_count(&out.text));
            }
            position = Position::LineStart;
            i += 1;
            continue;
        }

        // --- Line-start: skip indentation and block markers ---
        if position == Position::LineStart {
            if ch == ' ' || ch == '\t' {
                i += 1;
                continue;
            }
            position = Position::MidLine;

            // Heading: "# ", "## ", etc.
            if ch == '#' {
                i = skip_while(&chars, i, |c| c == '#');
                if char_at(&chars, i) == Some(' ') {
                    i += 1;
                }
                continue;
            }
            let line = &chars[i..line_end(&chars, i)];
            // Horizontal rule: "---", "***", "___" or spaced "- - -" etc.
            // Checked before list markers so "- - -" is caught here rather than as "- " + stray chars.
            if matches!(ch, '-' | '*' | '_')
                && line.iter().all(|&(_, c)| c == ch || c == ' ')
                && line.iter().filter(|&&(_, c)| c == ch).count() >= 3
            {
                i += line.len();
                continue;
            }
            // Unordered list: "- ", "+ ", "* ". Blockquote: "> ".
            if matches!(ch, '-' | '+' | '*' | '>') && next == Some(' ') {
                i += 2;
                continue;
            }
            // Ordered list: "1. ", "10. " etc.
            if ch.is_ascii_digit() {
                let dot = skip_while(&chars, i, |c| c.is_ascii_digit());
                if char_at(&chars, dot) == Some('.') && char_at(&chars, dot + 1) == Some(' ') {
                    i = dot + 2;
                    continue;
                }
            }
            // Table row: "| cell | cell |"
            // Alignment rows (|---|---|) are skipped; data rows emit trimmed cell text only.
            if ch == '|' {
                let row: String = line.iter().map(|&(_, c)| c).collect();
                let is_alignment = row.split('|').all(|cell| cell.trim().chars().all(|c| matches!(c, '-' | ':')));
                if !is_alignment {
                    for cell in line[1..].split(|&(_, c)| c == '|') {
                        let is_text = |&&(_, c): &&(usize, char)| c != ' ';
                        if let (Some(&(first, _)), Some(&(last, c))) = (cell.iter().find(is_text), cell.iter().rfind(is_text)) {
                            out.push_inline(doc, first..last + c.len_utf8());
                        }
                    }
                }
                i += line.len();
                continue;
            }
            // Fenced code block: skipped whole, so diagram source (mermaid, plantuml, etc.)
            // is not included in the stripped text and does not shift offsets.
            if let Some(end) = fenced_block_end(&chars, i) {
                i = end;
                continue;
            }
        }

        // --- Inline code: `text` or ``text`` ---
        if ch == '`' {
            let content = skip_while(&chars, i, |c| c == '`');
            if let Some(close) = closing_run(&chars, content, '`', content - i) {
                out.push_literal(&chars[content..close.start]);
                i = close.end;
            } else {
                let end = line_end(&chars, content);
                out.push_literal(&chars[i..end]);
                i = end;
            }
            continue;
        }

        // --- Bold / italic: *, **, ***, _, __, ___ ---
        if ch == '*' || ch == '_' {
            let content = skip_while(&chars, i, |c| c == ch);
            let len = content - i;
            if len > 3 {
                // Not a formatting marker — emit as literal
                out.push_literal(&chars[i..content]);
                i = content;
            } else if let Some(close) = closing_run(&chars, content, ch, len) {
                out.push_inline(doc, bytes(content..close.start));
                i = close.end;
            } else {
                let end = line_end(&chars, content);
                out.push_literal(&chars[i..end]);
                i = end;
            }
            continue;
        }

        // --- Strikethrough: ~~text~~ ---
        if ch == '~' && next == Some('~') {
            let content = i + 2;
            let end = line_end(&chars, content);
            let close = (content..end).find(|&at| chars[at].1 == '~' && char_at(&chars, at + 1) == Some('~'));
            if let Some(close) = close {
                out.push_inline(doc, bytes(content..close));
                i = close + 2;
            } else {
                out.push_literal(&chars[i..end]);
                i = end;
            }
            continue;
        }

        // --- Image: ![alt](url) → emit only the alt text (same as a regular link) ---
        if ch == '!' && next == Some('[') && link_at(&chars, i + 1).is_some() {
            i += 1; // skip '!'; next iteration processes '[alt](url)' as a regular link
            continue;
        }

        // --- Markdown link: [text](url) → emit only the link text ---
        if ch == '[' {
            if let Some(link) = link_at(&chars, i) {
                out.push_inline(doc, bytes(link.text));
                i = link.end;
                continue;
            }
            // Not a valid link pattern: fall through and emit '[' literally.
        }

        // --- HTML entity: &amp; &lt; &gt; &quot; &apos; ---
        // Decode so that the source of the character is the full entity, not just
        // the single '&' byte. This keeps source_end() correct for accept patches.
        if ch == '&' {
            if let Some(entity) = decode_html_entity(&chars[i..]) {
                // All entity chars are ASCII, so as many chars as bytes.
                out.push(entity.decoded, Source { start, len: entity.len });
                i += entity.len;
                continue;
            }
        }

        // --- Regular character ---
        out.push_literal(&chars[i..=i]);
        i += 1;
    }

    out
}

/// Returns true if a raw match ending at `raw_end` in `doc` ended at the `&`
/// of an HTML entity (e.g. matched "&" but the doc has "&amp;").
/// Used to reject partial-entity hits in the raw Pass 1/2 search.
fn ends_at_partial_entity(doc: &str, raw_end: usize) -> bool {
    if raw_end == 0 || raw_end > doc.len() {
        return false;
    }
    if !doc[..raw_end].ends_with('&') {
        return false;
    }
    let after = &doc[raw_end..];
    after.starts_with("amp;")
        || after.starts_with("lt;")
        || after.starts_with("gt;")
        || after.starts_with("quot;")
        || after.starts_with("apos;")
        || after.starts_with("nbsp;")
        || after.starts_with("#39;")
        || after.starts_with("#34;")
}

/// A named HTML entity: the character it stands for, and how many it is written with.
struct Entity {
    decoded: char,
    len: usize,
}

/// The HTML entity `chars` starts with, if any.
fn decode_html_entity(chars: &[(usize, char)]) -> Option<Entity> {
    if chars.first().map(|(_, c)| *c) != Some('&') {
        return None;
    }
    let mut s = String::new();
    for (idx, &(_, c)) in chars.iter().enumerate() {
        s.push(c);
        if idx > 0 && c == ';' {
            let decoded = match s.as_str() {
                "&amp;" => '&',
                "&lt;" => '<',
                "&gt;" => '>',
                "&quot;" => '"',
                "&apos;" | "&#39;" => '\'',
                "&nbsp;" => '\u{00A0}',
                _ => return None,
            };
            return Some(Entity { decoded, len: idx + 1 });
        }
        if idx >= 9 {
            break;
        }
    }
    None
}

/// Decode common HTML entities in a string (used to normalise annotation fields).
fn decode_html_entities(s: &str) -> String {
    let chars: Vec<(usize, char)> = s.char_indices().collect();
    let n = chars.len();
    let mut out = String::with_capacity(s.len());
    let mut i = 0;
    while i < n {
        let (_, ch) = chars[i];
        if ch == '&' {
            if let Some(entity) = decode_html_entity(&chars[i..]) {
                out.push(entity.decoded);
                i += entity.len;
                continue;
            }
        }
        out.push(ch);
        i += 1;
    }
    out
}

/// Returns the plain-text representation of `doc` as seen by the anchoring engine.
#[must_use]
pub fn render_plain_text(doc: &str) -> String {
    strip_markdown(doc).text
}

/// Search `doc` for an annotation identified by `context_before` + `target`,
/// in character indices of the target in the
/// rendered plain text (i.e. what `render_plain_text` produces).
///
/// Both the document and annotation fields are stripped of markdown syntax
/// before searching, so the returned indices correspond directly to the
/// character sequence that `buildCharPos` constructs in the frontend.
///
/// Returns `None` if no match is found.
#[must_use]
pub fn anchor_chars(doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    anchor_in_rendered(&strip_markdown(doc).text, context_before, target)
}

/// Like `anchor_chars`, but searches `text`, the preview's own rendered text, and
/// returns UTF-16 offsets into it (JS string indices). The preview sends its text
/// so the offsets line up with its positions whatever markdown it renders
/// differently from `strip_markdown`.
#[must_use]
pub fn anchor_text(text: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    anchor_in_rendered(text, context_before, target).map(|place| place.map(|range| utf16_range(text, range)))
}

fn anchor_in_rendered(text: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    or_without_hard_breaks(context_before, target, |context, target| anchor_chars_once(text, context, target))
}

/// What `find` finds for the fields, or else for them without runs of 2+ spaces: anchors saved before hard breaks lost
/// their two spaces in the rendered text still carry them.
fn or_without_hard_breaks(context_before: &str, target: Option<&str>, find: impl Fn(&str, Option<&str>) -> Option<Place>) -> Option<Place> {
    let strip = |s: &str| {
        let mut out = String::new();
        let mut spaces = 0;
        for ch in s.chars() {
            if ch == ' ' {
                spaces += 1;
                continue;
            }
            if spaces == 1 {
                out.push(' ');
            }
            spaces = 0;
            out.push(ch);
        }
        if spaces == 1 {
            out.push(' ');
        }
        out
    };
    find(context_before, target).or_else(|| {
        let (context, stripped_target) = (strip(context_before), target.map(strip));
        // Retry only when it can help.
        let changed = context != context_before || stripped_target.as_deref() != target;
        changed.then(|| find(&context, stripped_target.as_deref())).flatten()
    })
}

fn anchor_chars_once(stripped_doc: &str, context_before: &str, target: Option<&str>) -> Option<Place> {
    if context_before.is_empty() && target.is_none_or(str::is_empty) {
        return Some(Place::START);
    }
    let stripped_lower = fold_case(stripped_doc);
    let ctx = fold_case(&strip_markdown(context_before).text);

    let Some(target) = target else {
        return find_after(&stripped_lower, &ctx, "").or_else(|| {
            // Fuzzy fallback: handles padding spaces in table rows, etc.
            let norm_ctx = Normalized::of(&ctx).text;
            let normalized = Normalized::of(&stripped_lower);
            let place = find_after(&normalized.text, &norm_ctx, "")?;
            Some(place.map(|(from, to)| (normalized.original_end(from), normalized.original_end(to))))
        });
    };
    let tgt = fold_case(&strip_markdown(target).text);
    find_after(&stripped_lower, &ctx, &tgt).or_else(|| {
        // Fuzzy: strip stray markers, collapse whitespace, try both separators
        let norm_ctx = Normalized::of(strip_trailing_table_pipe(&ctx)).text;
        let norm_tgt = Normalized::of(strip_leading_table_pipe(&tgt)).text;
        let normalized = Normalized::of(&stripped_lower);
        // The separator supplies any space between context and target.
        let place = find_after(&normalized.text, norm_ctx.trim_end(), &norm_tgt)?;
        let (from, to) = place.range;
        Some(Place { range: normalized.original_range(from, to)?, ..place })
    })
}

/// Strips a stray trailing "|" (and any padding space before it) — the
/// closing pipe of a table row that ended up in `context_before` without the
/// leading "|" `strip_markdown` needs to recognize it as table syntax in the
/// first place. Leaves ordinary trailing whitespace (e.g. a `context_before`
/// ending "Some ") untouched — only strings that actually end in "|" are
/// affected.
fn strip_trailing_table_pipe(s: &str) -> &str {
    let trimmed = s.trim_end();
    match trimmed.strip_suffix('|') {
        Some(without_pipe) => without_pipe.trim_end(),
        None => s,
    }
}

/// Mirror of `strip_trailing_table_pipe`, for a stray leading "|".
fn strip_leading_table_pipe(s: &str) -> &str {
    let trimmed = s.trim_start();
    match trimmed.strip_prefix('|') {
        Some(without_pipe) => without_pipe.trim_start(),
        None => s,
    }
}

/// A text without formatting markers and with each run of whitespace as a single space, and where in the text each
/// character came from, for mapping a match back.
struct Normalized {
    text: String,
    /// The index in the original of each character of `text`.
    origins: Vec<usize>,
    /// How many characters the original has.
    original_len: usize,
}

impl Normalized {
    fn of(original: &str) -> Self {
        let mut normalized = Normalized { text: String::new(), origins: Vec::new(), original_len: char_count(original) };
        let mut last_space = false;
        for (index, ch) in original.chars().enumerate() {
            if matches!(ch, '*' | '_' | '~' | '`') {
                continue;
            }
            let space = ch.is_whitespace();
            if !(space && last_space) {
                normalized.text.push(if space { ' ' } else { ch });
                normalized.origins.push(index);
            }
            last_space = space;
        }
        normalized
    }

    /// The index in the original of the character at `index`, or the original's end past the last one.
    fn original_end(&self, index: usize) -> usize {
        self.origins.get(index).copied().unwrap_or(self.original_len)
    }

    /// The range in the original of the characters `from..to`. None when it starts past the last one.
    fn original_range(&self, from: usize, to: usize) -> Option<(usize, usize)> {
        Some((*self.origins.get(from)?, self.original_end(to)))
    }
}

/// What a `.folio` file holds.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Sidecar {
    /// The format's version, 1.
    pub version: u32,
    /// In the order they were written.
    pub annotations: Vec<Annotation>,
}

impl Sidecar {
    /// A sidecar without annotations.
    #[must_use]
    pub fn empty() -> Self {
        Self { version: 1, annotations: Vec::new() }
    }

    /// Reads the sidecar at `path`.
    ///
    /// # Errors
    ///
    /// When the file cannot be read, is not a sidecar, or is of a version other than 1.
    pub fn load(path: &Path) -> anyhow::Result<Self> {
        let content = file::read(path)?;
        let sidecar: Self = serde_json::from_str(&content).map_err(|e| {
            let line = e.line();
            let col = e.column();
            let lines: Vec<&str> = content.lines().collect();
            if line > 0 && line <= lines.len() {
                let bad_line = lines[line - 1];
                let caret = format!("{}^-- here", " ".repeat(col.saturating_sub(1)));
                anyhow::anyhow!("invalid sidecar JSON: {e}\n\n{line:>4} | {bad_line}\n       {caret}")
            } else {
                anyhow::anyhow!("invalid sidecar JSON: {e}")
            }
        })?;
        if sidecar.version != 1 {
            anyhow::bail!("unsupported sidecar version {} (expected 1)", sidecar.version);
        }
        Ok(sidecar)
    }

    /// Reads the sidecar at `path`, or gives an empty one when there is none yet.
    ///
    /// # Errors
    ///
    /// As [`Sidecar::load`], for one that is there.
    pub fn load_or_empty(path: &Path) -> anyhow::Result<Self> {
        if path.exists() {
            Self::load(path)
        } else {
            Ok(Self::empty())
        }
    }

    /// Writes the sidecar to `path`, replacing the one there and making its folder if needed.
    ///
    /// # Errors
    ///
    /// When the file cannot be written.
    pub fn save(&self, path: &Path) -> anyhow::Result<()> {
        file::replace(path, &serde_json::to_string_pretty(self)?)?;
        Ok(())
    }

    /// The annotations not resolved yet.
    pub fn pending(&self) -> impl Iterator<Item = &Annotation> {
        self.annotations.iter().filter(|a| !a.resolved)
    }

    /// The pending annotations whose place cannot be found in the markdown `doc`.
    #[must_use]
    pub fn unanchored(&self, doc: &str) -> Vec<&Annotation> {
        self.pending().filter(|a| a.anchor(doc).is_none()).collect()
    }

    /// The pending annotations that fit more than one place in the markdown `doc`.
    #[must_use]
    pub fn ambiguous(&self, doc: &str) -> Vec<&Annotation> {
        self.pending().filter(|a| a.anchor(doc).is_some_and(|place| !place.unique)).collect()
    }

    /// Adds `new`, unresolved and without replies, with an id of its own and the time now.
    pub fn add(&mut self, new: NewAnnotation) -> &mut Annotation {
        let NewAnnotation { kind, source, author, context_before, target, replacement, comment } = new;
        let id = fresh_id("ann_", |id| self.annotations.iter().any(|a| a.id == id));
        self.annotations.push_mut(Annotation {
            id,
            kind,
            source,
            author,
            context_before,
            target,
            replacement,
            comment,
            created: now_iso8601(),
            resolved: false,
            resolved_as: None,
            resolved_at: None,
            replies: Vec::new(),
        })
    }

    /// Adds `new` as [`Sidecar::add`] does, if it has the fields of its kind and fits exactly one place in the
    /// markdown `doc`. The check of an annotation from outside the app (the CLI and MCP).
    ///
    /// # Errors
    ///
    /// When it does not, and then nothing is added.
    #[expect(clippy::missing_panics_doc, reason = "what it unwraps was added just before")]
    pub fn add_checked(&mut self, new: NewAnnotation, doc: &str) -> Result<&Annotation, AddProblem> {
        new.check_fields()?;
        let problem = match self.add(new).anchor(doc) {
            None => AddProblem::NotFound,
            Some(place) if !place.unique => AddProblem::Ambiguous,
            Some(_) => return Ok(self.annotations.last().expect("it was just added")),
        };
        self.annotations.pop();
        Err(problem)
    }
}

/// `prefix` and eight letters and digits, an id that `taken` does not claim.
pub(crate) fn fresh_id(prefix: &str, taken: impl Fn(&str) -> bool) -> String {
    const LETTERS: &[u8; 32] = b"abcdefghijklmnopqrstuvwxyz012345";
    loop {
        // The standard library's hashers start from random keys.
        let random = RandomState::new().build_hasher().finish();
        let letters = (0..8).map(|i| char::from(LETTERS[(random >> (i * 5) & 31) as usize]));
        let id: String = prefix.chars().chain(letters).collect();
        if !taken(&id) {
            return id;
        }
    }
}

/// The time now in UTC, as `2026-01-01T10:00:00Z`.
#[must_use]
pub fn now_iso8601() -> String {
    // Simple ISO 8601 UTC timestamp without extra deps
    // A clock set before 1970 gives 1970.
    let secs = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |since| since.as_secs());
    let s = secs % 60;
    let m = (secs / 60) % 60;
    let h = (secs / 3600) % 24;
    let days = secs / 86400;
    // days since epoch → date (Gregorian, approximate but correct for recent dates)
    let Date { year, month, day } = Date::from_days(days);
    format!("{year:04}-{month:02}-{day:02}T{h:02}:{m:02}:{s:02}Z")
}

#[derive(Debug, PartialEq)]
struct Date {
    year: u64,
    month: u64,
    day: u64,
}

impl Date {
    /// The date `days` after 1970-01-01.
    fn from_days(days: u64) -> Self {
        // Algorithm: civil_from_days (Howard Hinnant)
        let z = days + 719_468;
        let era = z / 146_097;
        let doe = z % 146_097;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let day = doy - (153 * mp + 2) / 5 + 1;
        let month = if mp < 10 { mp + 3 } else { mp - 9 };
        let year = yoe + era * 400 + u64::from(month <= 2);
        Date { year, month, day }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::temp_dir;
    use std::cell::Cell;

    // Where each finds the text. Whether that is the only place has tests of its own.
    fn anchor_chars(doc: &str, context_before: &str, target: Option<&str>) -> Option<(usize, usize)> {
        super::anchor_chars(doc, context_before, target).map(|place| place.range)
    }

    fn anchor_text(text: &str, context_before: &str, target: Option<&str>) -> Option<(usize, usize)> {
        super::anchor_text(text, context_before, target).map(|place| place.range)
    }

    fn anchor_raw_chars(doc: &str, context_before: &str, target: Option<&str>) -> Option<(usize, usize)> {
        super::anchor_raw_chars(doc, context_before, target).map(|place| place.range)
    }

    fn anchor_raw_utf16(doc: &str, context_before: &str, target: Option<&str>) -> Option<(usize, usize)> {
        super::anchor_raw_utf16(doc, context_before, target).map(|place| place.range)
    }

    #[test]
    fn fresh_id_has_the_prefix_and_eight_id_characters() {
        for prefix in ["ann_", "reply_"] {
            let id = fresh_id(prefix, |_| false);
            let rest = id.strip_prefix(prefix).unwrap_or_else(|| panic!("{id} lacks {prefix}"));
            assert_eq!(rest.len(), 8, "{id}");
            assert!(rest.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit()), "{id}");
        }
    }

    #[test]
    fn fresh_id_skips_ids_that_are_taken() {
        let seen = Cell::new(0);
        let id = fresh_id("ann_", |_| {
            seen.set(seen.get() + 1);
            seen.get() <= 3
        });
        assert_eq!(seen.get(), 4, "asked again until one was free");
        assert!(id.starts_with("ann_"));
    }

    #[test]
    fn concurrent_saves_to_one_path_each_succeed_and_leave_a_valid_file() {
        let dir = temp_dir("save-race");
        let path = dir.join("a.md.folio");
        let handles: Vec<_> = (0..8)
            .map(|_| {
                let path = path.clone();
                std::thread::spawn(move || {
                    for _ in 0..50 {
                        Sidecar::empty().save(&path).unwrap();
                    }
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        assert_eq!(Sidecar::load(&path).unwrap().annotations.len(), 0);
        let names: Vec<_> = std::fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(names, vec![std::ffi::OsString::from("a.md.folio")]);
    }

    #[test]
    fn dates_handle_epoch_leap_days_and_year_ends() {
        assert_eq!(Date::from_days(0), Date { year: 1970, month: 1, day: 1 });
        assert_eq!(Date::from_days(11016), Date { year: 2000, month: 2, day: 29 }); // century leap year
        assert_eq!(Date::from_days(19782), Date { year: 2024, month: 2, day: 29 });
        assert_eq!(Date::from_days(19783), Date { year: 2024, month: 3, day: 1 });
        assert_eq!(Date::from_days(20453), Date { year: 2025, month: 12, day: 31 });
        assert_eq!(Date::from_days(20454), Date { year: 2026, month: 1, day: 1 });
    }

    #[test]
    fn now_iso8601_has_the_expected_shape() {
        let t = now_iso8601();
        assert_eq!(t.len(), 20);
        assert!(t.ends_with('Z') && t.as_bytes()[10] == b'T', "{t}");
    }

    #[test]
    fn load_rejects_unsupported_version_and_points_at_bad_json() {
        let dir = temp_dir("load");
        let path = dir.join("a.md.folio");

        std::fs::write(&path, r#"{"version": 2, "annotations": []}"#).unwrap();
        let err = Sidecar::load(&path).unwrap_err().to_string();
        assert!(err.contains("unsupported sidecar version 2"), "{err}");

        std::fs::write(&path, "{\n  \"version\": 1,\n  \"annotations\": [,]\n}").unwrap();
        let err = Sidecar::load(&path).unwrap_err().to_string();
        assert!(err.contains("invalid sidecar JSON") && err.contains("^-- here"), "{err}");

        assert!(Sidecar::load(&dir.join("missing.folio")).is_err());
    }

    fn ann(context_before: &str, target: Option<&str>) -> Annotation {
        Annotation {
            id: "test".into(),
            kind: AnnotationKind::Comment,
            source: AnnotationSource::Agent,
            author: "test".into(),
            context_before: context_before.into(),
            target: target.map(Into::into),
            replacement: None,
            comment: None,
            created: "2026-01-01T00:00:00Z".into(),
            resolved: false,
            resolved_as: None,
            resolved_at: None,
            replies: vec![],
        }
    }

    // ── strip_markdown ────────────────────────────────────────────────────────

    #[test]
    fn strip_heading_marker() {
        let s = strip_markdown("## Hello world").text;
        assert_eq!(s, "Hello world");
    }

    #[test]
    fn strip_bold_markers() {
        let s = strip_markdown("Some **bold** text.").text;
        assert_eq!(s, "Some bold text.");
    }

    #[test]
    fn strip_italic_markers() {
        let s = strip_markdown("Some *italic* text.").text;
        assert_eq!(s, "Some italic text.");
    }

    #[test]
    fn strip_list_marker() {
        let s = strip_markdown("- List item text").text;
        assert_eq!(s, "List item text");
    }

    #[test]
    fn strip_preserves_inline_code_content() {
        let s = strip_markdown("Use `foo()` here.").text;
        assert_eq!(s, "Use foo() here.");
    }

    #[test]
    fn block_boundaries_concatenated_without_separator() {
        let s = strip_markdown("First paragraph.\n\nSecond paragraph.").text;
        assert_eq!(s, "First paragraph.Second paragraph.");
    }

    #[test]
    fn anchor_chars_returns_char_indices() {
        // "## Heading\n\nThe target sentence here."
        // stripped: "HeadingThe target sentence here."
        // ctx = "HeadingThe " (11 chars), tgt = "target" (6 chars)
        // → from_ci = 11, to_ci = 17
        let doc = "## Heading\n\nThe target sentence here.";
        let (from, to) = anchor_chars(doc, "HeadingThe ", Some("target")).unwrap();
        assert_eq!(from, 11);
        assert_eq!(to, 17);
    }

    #[test]
    fn anchor_chars_strips_link_syntax_in_annotation() {
        let doc = "see REF-001 for details";
        let (from, to) = anchor_chars(doc, "see ", Some("[REF-001](docs/other.md) for details")).unwrap();
        assert_eq!(from, 4);
        assert_eq!(to, 23);
    }

    #[test]
    fn a_target_that_is_only_markup_anchors_to_an_empty_range_without_panicking() {
        let doc = "()```x] ```_(<*\n-<a)^```>]>|[";
        let (from, to) = anchor_raw_chars(doc, "()`", Some("```")).unwrap();
        assert_eq!(from, to);
    }

    #[test]
    fn anchor_raw_chars_returns_raw_char_indices() {
        // Unlike anchor_chars, markdown syntax counts toward the offsets: the
        // returned range covers the literal raw text "target", including the
        // fact that context_before itself contains "## " and "**".
        let doc = "## Heading\n\nThe **target** sentence here.";
        let (from, to) = anchor_raw_chars(doc, "## Heading\n\nThe **", Some("target")).unwrap();
        assert_eq!(from, 18);
        assert_eq!(to, 24);
        let matched: String = doc.chars().skip(from).take(to - from).collect();
        assert_eq!(matched, "target");
    }

    #[test]
    fn anchor_raw_chars_handles_multibyte_before_target() {
        // Regression guard for byte-vs-char: a multibyte café/em-dash prefix
        // must not throw off char indices the way raw byte offsets would.
        let doc = "café — the target word";
        let (from, to) = anchor_raw_chars(doc, "café — the ", Some("target")).unwrap();
        assert_eq!(from, "café — the ".chars().count());
        assert_eq!(to, from + "target".chars().count());
        let matched: String = doc.chars().skip(from).take(to - from).collect();
        assert_eq!(matched, "target");
    }

    #[test]
    fn anchor_raw_chars_case_change_of_another_length_does_not_shift_the_target() {
        // The Kelvin sign lowercases to a one-byte "k" and "İ" to two characters; neither may
        // move the offsets of a target after it.
        for doc in ["5\u{212A} then fix this word.", "\u{0130}stanbul then fix this word."] {
            let (from, to) = anchor_raw_chars(doc, "then fix ", Some("this")).unwrap();
            let matched: String = doc.chars().skip(from).take(to - from).collect();
            assert_eq!(matched, "this", "in {doc:?}");
        }
    }

    #[test]
    fn anchor_chars_case_change_of_another_length_does_not_shift_the_target() {
        for doc in ["**5\u{212A}** then fix this word.", "\u{0130}stanbul then fix this word."] {
            let rendered = strip_markdown(doc).text;
            let (from, to) = anchor_chars(doc, "then fix ", Some("this")).unwrap();
            let matched: String = rendered.chars().skip(from).take(to - from).collect();
            assert_eq!(matched, "this", "in {doc:?}");
        }
    }

    #[test]
    fn anchor_raw_chars_no_target_table_row_with_pipe_padding_mismatch() {
        // Regression for the pet-nat bug: a comment annotation (no target) whose
        // context_before is a raw table row copied without the file's actual
        // column padding. Pass 1 (raw exact) fails on the padding mismatch, and
        // pre-fix, pass 3 also failed because it searched the raw, pipe-containing
        // context_before against the already-pipe-stripped document.
        let doc = "| Orange wine    | 1 week – 6 months          | Result |\n| Next row | x | y |";
        let ctx = "| Orange wine | 1 week – 6 months | Result |";
        let (from, to) = anchor_raw_chars(doc, ctx, None).unwrap();
        assert_eq!(from, to); // comment/insert — insertion point, no range
    }

    #[test]
    fn anchor_raw_chars_context_ends_mid_table_row_stray_trailing_pipe() {
        // Regression for ann_demo005: context_before ends with the closing "|"
        // of the PREVIOUS table row ("...is a flaw |\n") but doesn't start with
        // "|" itself, so strip_markdown never enters table-row parsing for that
        // fragment and leaves the pipe (plus its padding space) in place —
        // mismatching the fully-stripped document, which has zero characters
        // between "flaw" and the next row's first cell.
        let doc = "| A | B | pronounced VA is a flaw |\n\
                   | Mousiness | Fault | Lactic bacteria producing THP; irreversible |\n";
        let ctx = "pronounced VA is a flaw |\n";
        let target = "| Mousiness | Fault | Lactic bacteria producing THP; irreversible |";
        let (from, to) = anchor_raw_chars(doc, ctx, Some(target)).unwrap();
        let matched: String = doc.chars().skip(from).take(to - from).collect();
        assert_eq!(matched, target);
    }

    #[test]
    fn anchor_chars_context_ends_mid_table_row_stray_trailing_pipe() {
        // Preview-side counterpart of the raw-mode ann_demo005 regression.
        let doc = "| A | B | pronounced VA is a flaw |\n\
                   | Mousiness | Fault | Lactic bacteria producing THP; irreversible |\n";
        let ctx = "pronounced VA is a flaw |\n";
        let target = "| Mousiness | Fault | Lactic bacteria producing THP; irreversible |";
        let (from, to) = anchor_chars(doc, ctx, Some(target)).unwrap();
        let plain: Vec<char> = render_plain_text(doc).chars().collect();
        let matched: String = plain[from..to].iter().collect();
        assert_eq!(matched, "MousinessFaultLactic bacteria producing THP; irreversible");
    }

    #[test]
    fn anchor_chars_no_target_fuzzy_table_spacing() {
        // Table pipes and padding are stripped, so a context_before that uses pipes
        // ("| Orange wine |...") matches the stripped cell text via the exact pass.
        let doc = "| Orange wine    | 1 week – 6 months          | Result |\n| Next row | x | y |";
        let ctx = "| Orange wine | 1 week – 6 months | Result |";
        let (from, to) = anchor_chars(doc, ctx, None).unwrap();
        assert_eq!(from, to); // insert/comment — no range
    }

    #[test]
    fn strip_markdown_horizontal_rule_skipped() {
        let s = strip_markdown("---").text;
        assert_eq!(s, "");
        let s = strip_markdown("***").text;
        assert_eq!(s, "");
        let s = strip_markdown("- - -").text;
        assert_eq!(s, "");
        // Text before and after a horizontal rule is preserved.
        let s = strip_markdown("Before.\n\n---\n\nAfter.").text;
        assert_eq!(s, "Before.After.");
    }

    #[test]
    fn strip_markdown_image_emits_alt_only() {
        let s = strip_markdown("see ![diagram](img.png) here").text;
        assert_eq!(s, "see diagram here");
        // Lone '!' without a valid image pattern is emitted literally.
        let s = strip_markdown("not an image !").text;
        assert_eq!(s, "not an image !");
    }

    #[test]
    fn strip_markdown_table_alignment_row_skipped() {
        let s = strip_markdown("| --- | --- |").text;
        assert_eq!(s, "");
        // Colon-aligned variants are also skipped.
        let s = strip_markdown("| :---: | ---: |").text;
        assert_eq!(s, "");
    }

    #[test]
    fn strip_markdown_table_data_row_extracts_cells() {
        let Stripped { text: s, sources: map } = strip_markdown("| Cell1 | Cell2 |");
        assert_eq!(s, "Cell1Cell2");
        // 'C' of Cell1 is at raw byte 2; 'C' of Cell2 is at raw byte 10.
        assert_eq!(map[0].start, 2);
        assert_eq!(map[5].start, 10);
    }

    #[test]
    fn strip_markdown_table_inline_formatting_in_cell() {
        let s = strip_markdown("| **Bold** | `code` |").text;
        assert_eq!(s, "Boldcode");
    }

    #[test]
    fn anchor_chars_after_table_correct_char_indices() {
        // stripped: "Section ACol1Col2ABTarget sentence here."
        //            9         8      2  21                   = 40 chars total
        // "AB" ends at char 19; target starts at 19, ends at 40.
        let doc = "## Section A\n\n| Col1 | Col2 |\n|------|------|\n| A    | B    |\n\nTarget sentence here.";
        let (from, to) = anchor_chars(doc, "AB", Some("Target sentence here.")).unwrap();
        assert_eq!(from, 19);
        assert_eq!(to, 40);
    }

    #[test]
    fn strip_markdown_fenced_code_block_skipped() {
        let s = strip_markdown("```mermaid\ngraph TD\nA --> B\n```").text;
        assert_eq!(s, "");
        // Tilde fences also skipped.
        let s = strip_markdown("~~~\nsome code\n~~~").text;
        assert_eq!(s, "");
        // Text before and after the block is preserved.
        let s = strip_markdown("Before.\n\n```\ncode\n```\n\nAfter.").text;
        assert_eq!(s, "Before.After.");
    }

    #[test]
    fn an_indented_fenced_block_closes_at_its_indented_fence() {
        // A block in a list item: its fences are indented, and the text after it is still text.
        let doc = "- Step:\n\n  ```sh\n  make\n  ```\n\nAfter the step.";
        let s = strip_markdown(doc).text;
        assert_eq!(s, "Step:After the step.");
        assert!(anchor_chars(doc, "Step:", Some("After the step.")).is_some());
    }

    #[test]
    fn anchor_chars_after_mermaid_diagram() {
        // Diagram source must not appear in stripped text so char indices after it are correct.
        // anchor_chars returns char indices into the stripped text, not byte offsets into doc.
        let doc = "## Intro\n\n```mermaid\ngraph TD\n    A --> B\n    B --> C\n```\n\nThis sentence follows the diagram.";
        let stripped = strip_markdown(doc).text;
        assert!(!stripped.contains("graph"), "diagram source should be stripped");
        // stripped = "IntroThis sentence follows the diagram." — 39 chars total
        let (from, to) = anchor_chars(doc, "Intro", Some("This sentence follows the diagram.")).unwrap();
        let chars: Vec<char> = stripped.chars().collect();
        let extracted: String = chars[from..to].iter().collect();
        assert_eq!(extracted, "This sentence follows the diagram.");
    }

    #[test]
    fn anchor_chars_repro_italic_target_across_bullet_boundary() {
        // Reproducer from bug report: replace annotation whose target contains
        // *primary* (italic) and whose context_before ends at the previous bullet.
        let doc = "# Repro\n\n### Section\n\n\
- Bullet Alpha ends with the word widget because the widget layer is what matters, not the wrapper by itself.\n\
- Bullet Beta describes the *primary* control path and how it interacts with the wrapper before any downstream call. Without this ordering, a stale wrapper could cause the first call after startup to fail against the widget once the switch to *primary* has happened.\n\
- Bullet Gamma plans for the eventual widget change.";

        let context_before = "the widget layer is what matters, not the wrapper by itself.";
        let target = "Bullet Beta describes the *primary* control path and how it interacts with the wrapper before any downstream call. Without this ordering, a stale wrapper could cause the first call after startup to fail against the widget once the switch to *primary* has happened.";

        let stripped = strip_markdown(doc).text;
        let (from_ci, to_ci) = anchor_chars(doc, context_before, Some(target)).unwrap();
        let chars: Vec<char> = stripped.chars().collect();

        // from_ci must land on 'B' of "Bullet Beta", not somewhere inside Bullet Alpha.
        assert_eq!(chars[from_ci], 'B', "from_ci={} should be 'B' (start of Bullet Beta), got '{}'", from_ci, chars[from_ci]);
        let extracted: String = chars[from_ci..to_ci].iter().collect();
        // The extracted range should match the stripped target (asterisks removed).
        let expected = "Bullet Beta describes the primary control path and how it interacts with the wrapper before any downstream call. Without this ordering, a stale wrapper could cause the first call after startup to fail against the widget once the switch to primary has happened.";
        assert_eq!(extracted, expected);
    }

    #[test]
    fn anchor_chars_returns_none_on_no_match() {
        let result = anchor_chars("Hello world", "missing ", Some("text"));
        assert!(result.is_none());
    }

    #[test]
    fn strip_markdown_link_to_text() {
        let s = strip_markdown("see [REF-001](docs/other.md) for details").text;
        assert_eq!(s, "see REF-001 for details");
    }

    #[test]
    fn strip_markdown_incomplete_link_emits_literally() {
        let s = strip_markdown("not a [link").text;
        assert_eq!(s, "not a [link");
    }

    #[test]
    fn strip_markdown_bracket_without_paren_emits_literally() {
        let s = strip_markdown("[not a link] (space before paren)").text;
        assert_eq!(s, "[not a link] (space before paren)");
    }

    #[test]
    fn pos_map_offset_for_heading() {
        // "## Hello world" → stripped "Hello world", 'H' is at raw byte 3
        let Stripped { text: s, sources: map } = strip_markdown("## Hello world");
        assert_eq!(s, "Hello world");
        assert_eq!(map[0].start, 3); // 'H'
        assert_eq!(map[5].start, 8); // ' ' between Hello and world
    }

    #[test]
    fn pos_map_offset_for_bold() {
        // "Some **bold** text." → stripped "Some bold text.", 'b' is at raw byte 7
        let Stripped { text: s, sources: map } = strip_markdown("Some **bold** text.");
        assert_eq!(s, "Some bold text.");
        assert_eq!(map[5].start, 7); // 'b' of "bold"
    }

    #[test]
    fn strip_nested_bold_inside_italic() {
        let s = strip_markdown("*italic with **bold** inside*").text;
        assert_eq!(s, "italic with bold inside");
    }

    #[test]
    fn strip_nested_italic_inside_bold() {
        let s = strip_markdown("**bold with _italic_ inside**").text;
        assert_eq!(s, "bold with italic inside");
    }

    #[test]
    fn strip_nested_bold_pos_map() {
        // "*a **b** c*" — 'b' is nested inside italic+bold.
        // Raw bytes: 0:'*', 1:'a', 2:' ', 3:'*', 4:'*', 5:'b', 6:'*', 7:'*', 8:' ', 9:'c', 10:'*'
        // Stripped: "a b c"
        let Stripped { text: s, sources: map } = strip_markdown("*a **b** c*");
        assert_eq!(s, "a b c");
        assert_eq!(map[0].start, 1); // 'a' at raw byte 1
        assert_eq!(map[2].start, 5); // 'b' at raw byte 5
        assert_eq!(map[4].start, 9); // 'c' at raw byte 9
    }

    // ── Annotation::anchor ────────────────────────────────────────────────────

    #[test]
    fn anchor_target_in_middle_of_paragraph() {
        let doc = "Hello world, this is a test.";
        assert_eq!(ann("Hello ", Some("world")).anchor(doc).map(|place| place.range), Some((6, 11)));
    }

    #[test]
    fn anchor_target_at_end_of_first_block() {
        // "line." ends the first paragraph; raw search finds it directly.
        let doc = "First line.\n\nSecond line.";
        assert_eq!(ann("First ", Some("line.")).anchor(doc).map(|place| place.range), Some((6, 11)));
    }

    #[test]
    fn anchor_case_insensitive() {
        let doc = "Hello World.";
        assert_eq!(ann("HELLO ", Some("WORLD")).anchor(doc).map(|place| place.range), Some((6, 11)));
    }

    #[test]
    fn anchor_no_target_returns_insertion_point() {
        // insert/comment annotations have no target; both offsets are identical.
        let doc = "Hello world.";
        assert_eq!(ann("Hello ", None).anchor(doc).map(|place| place.range), Some((6, 6)));
    }

    #[test]
    fn anchor_not_found_returns_none() {
        let doc = "Hello world.";
        assert_eq!(ann("does not exist", Some("here")).anchor(doc).map(|place| place.range), None);
    }

    #[test]
    fn anchor_stripped_bold_target() {
        // context_before and target are plain text; the doc has **bold** markers.
        // Raw search "Some important" won't match; stripped search will.
        // "Some **important** text." — 'i' of "important" is at raw byte 7.
        let doc = "Some **important** text.";
        assert_eq!(ann("Some ", Some("important")).anchor(doc).map(|place| place.range), Some((7, 16)));
    }

    #[test]
    fn anchor_target_in_first_bullet_after_heading() {
        // "## Header\n\n- First bullet text"
        // 'F' of "First" is at raw byte 13 (after `## Header\n\n- `).
        // context_before = "Header" (plain rendered text, no `## ` prefix).
        // Pass 1 raw: "headerfirst" not in raw doc (block markers and newlines separate them).
        // Pass 3 stripped: "HeaderFirst bullet text" → from_ci=6 → pos_map[6]=13.
        let doc = "## Header\n\n- First bullet text";
        assert_eq!(ann("Header", Some("First")).anchor(doc).map(|place| place.range), Some((13, 18)));
    }

    #[test]
    fn anchor_target_in_first_bullet_context_crosses_boundary() {
        // Verifies that when context_before is rendered text from the heading and the
        // target is the first word of the following bullet, anchoring resolves to the
        // bullet and not to anything inside the heading.
        let doc = "## Intro\n\n- Start of bullet here";
        // "Intro" ends at raw byte 8. "- " is at 10-11. 'S' of "Start" is at raw byte 12.
        assert_eq!(ann("Intro", Some("Start")).anchor(doc).map(|place| place.range), Some((12, 17)));
    }

    #[test]
    fn anchor_context_spans_block_boundary() {
        // Stripped text concatenates blocks with no separator, so context_before
        // can bridge a paragraph boundary that is invisible in rendered text.
        // "End of first.\n\nStart of second." — 's' of "second." is at raw byte 24.
        let doc = "End of first.\n\nStart of second.";
        assert_eq!(ann("End of first.Start of ", Some("second.")).anchor(doc).map(|place| place.range), Some((24, 31)));
    }

    #[test]
    fn anchor_nested_bold_inside_italic() {
        // The reported bug: agent targets "documented instructions" but the doc has
        // *...**documented instructions**...* — nested bold inside italic.
        // After the fix, Pass 3 (stripped) resolves correctly.
        let doc = "*This paragraph has **documented instructions** inside it.*";
        // Raw bytes: 0:'*', then "This paragraph has " (1-19), then "**" (20-21),
        // then "documented instructions" (22-44), then "**" (45-46), ...
        let result = ann("This paragraph has ", Some("documented instructions")).anchor(doc).map(|place| place.range);
        assert!(result.is_some(), "should anchor nested bold target");
        let (start, end) = result.unwrap();
        assert_eq!(&doc[start..end], "documented instructions");
    }

    #[test]
    fn strip_list_marker_inside_inline_span() {
        // The text inside must be read from mid-line so that
        // "- " at the start of span content is NOT stripped as a list marker.
        let s = strip_markdown("*- list item*").text;
        assert_eq!(s, "- list item");
    }

    #[test]
    fn anchor_empty_target_at_doc_end_no_panic() {
        // When target="" and context_before ends at the document end,
        // from_ci == pos_map.len() — must not panic.
        let doc = "hello";
        let result = ann("hello", Some("")).anchor(doc).map(|place| place.range);
        assert!(result.is_some());
        let (start, end) = result.unwrap();
        assert_eq!(start, end); // insertion point at end of doc
    }

    #[test]
    fn anchor_fuzzy_stray_markers() {
        // If the target contains stray markers (e.g. agent forgot to strip them),
        // Pass 4 normalized fuzzy match finds the annotation anyway.
        let doc = "Some important text here.";
        // Target has stray markers that should have been stripped; fuzzy removes them.
        let result = ann("Some ", Some("**important**")).anchor(doc).map(|place| place.range);
        assert!(result.is_some(), "fuzzy pass should match stray-marker target");
        let (start, end) = result.unwrap();
        assert_eq!(&doc[start..end], "important");
    }

    // ── HTML entity handling ──────────────────────────────────────────────────

    #[test]
    fn strip_decodes_html_entities() {
        let s = strip_markdown("cats &amp; dogs").text;
        assert_eq!(s, "cats & dogs");
    }

    #[test]
    fn anchor_entity_in_doc_decoded_annotation() {
        // Doc has &amp; on disk; agent used folio render and wrote the decoded "&".
        // Pass 3 (stripped) must find it and the accepted byte range must span
        // all 5 bytes of &amp;, not just the leading "&".
        let doc = "foo &amp; bar";
        // "&amp;" occupies bytes 4-8; space after is byte 9.
        let result = ann("foo ", Some("&")).anchor(doc).map(|place| place.range);
        assert!(result.is_some(), "decoded annotation should anchor against entity doc");
        let (start, end) = result.unwrap();
        assert_eq!(&doc[start..end], "&amp;");
    }

    #[test]
    fn anchor_entity_annotation_against_entity_doc() {
        // Agent copied &amp; literally from the raw file.
        // Pass 1 raw search finds it; byte range spans the full entity.
        let doc = "foo &amp; bar";
        let result = ann("foo ", Some("&amp;")).anchor(doc).map(|place| place.range);
        assert!(result.is_some());
        let (start, end) = result.unwrap();
        assert_eq!(&doc[start..end], "&amp;");
    }

    #[test]
    fn anchor_entity_in_context_before() {
        // Entity appears in context_before, not target.
        let doc = "foo &amp; bar baz";
        let result = ann("foo &amp; bar ", Some("baz")).anchor(doc).map(|place| place.range);
        assert!(result.is_some());
        let (start, end) = result.unwrap();
        assert_eq!(&doc[start..end], "baz");
    }

    // ── ThreadReply serialization ─────────────────────────────────────────────

    #[test]
    fn reply_round_trip() {
        let mut a = ann("Hello ", Some("world"));
        a.replies.push(ThreadReply {
            id: "reply-1".into(),
            author: "me".into(),
            source: AnnotationSource::Local,
            body: "Looks good".into(),
            created: "2026-06-01T00:00:00Z".into(),
        });
        let json = serde_json::to_string(&a).unwrap();
        let decoded: Annotation = serde_json::from_str(&json).unwrap();
        assert_eq!(decoded.replies.len(), 1);
        assert_eq!(decoded.replies[0].body, "Looks good");
    }

    #[test]
    fn reply_backward_compat_missing_key() {
        let json = r#"{
            "id":"t","kind":"comment","source":"agent","author":"a",
            "context_before":"x","created":"2026-01-01T00:00:00Z","resolved":false
        }"#;
        let a: Annotation = serde_json::from_str(json).unwrap();
        assert!(a.replies.is_empty());
    }

    #[test]
    fn empty_replies_omitted_from_json() {
        let a = ann("Hello ", Some("world"));
        let json = serde_json::to_string(&a).unwrap();
        assert!(!json.contains("replies"));
    }

    #[test]
    fn anchor_chars_across_markdown_hard_break() {
        let doc = "### Example section\n\n**Description:**  \nThe sample application processes incoming requests.\n";
        // The preview has no text for the break, so indices must skip the spaces.
        assert_eq!(strip_markdown(doc).text, "Example sectionDescription:The sample application processes incoming requests.");
        assert_eq!(anchor_chars(doc, "Example sectionDescription:", Some("The sample application")), Some((27, 49)));
        assert_eq!(anchor_chars(doc, "Example sectionDescription:  ", Some("The sample application")), Some((27, 49)));
    }

    #[test]
    fn anchors_saved_with_hard_break_spaces_still_resolve() {
        let doc = "### Example section\n\n**Description:**  \nThe sample application processes incoming requests.\n";
        // Anchors written before the break's spaces were dropped still carry them.
        assert_eq!(anchor_chars(doc, "Description:  The ", Some("sample")), Some((31, 37)));
        assert_eq!(anchor_chars(doc, "Example section", Some("Description:  The sample")), Some((15, 37)));
        assert_eq!(anchor_raw_chars(doc, "Description:  The ", Some("sample")), Some((44, 50)));
        assert_eq!(anchor_raw_chars(doc, "Example sectionDescription:  ", Some("The sample")), Some((40, 50)));
    }

    #[test]
    fn anchor_text_returns_utf16_offsets_into_the_given_text() {
        // The emoji is one char but two UTF-16 units, as the preview counts.
        assert_eq!(anchor_text("Party 🎉 time is here", "time is ", Some("here")), Some((17, 21)));
        assert_eq!(anchor_text("Party 🎉 time is here", "time is ", None), Some((17, 17)));
        assert_eq!(anchor_text("Summary:The example", "Summary:  The ", Some("example")), Some((12, 19)));
    }

    #[test]
    fn anchor_raw_utf16_counts_a_character_outside_the_bmp_as_two_units() {
        let doc = "Party 🎉 **time** is here";
        // "Party 🎉 **" is 10 chars but 11 UTF-16 units.
        assert_eq!(anchor_raw_chars(doc, "Party 🎉 **", Some("time")), Some((10, 14)));
        assert_eq!(anchor_raw_utf16(doc, "Party 🎉 **", Some("time")), Some((11, 15)));
    }

    /// `rendered_selection` for the UTF-16 range of the first `selected` in `doc`.
    fn select(doc: &str, selected: &str) -> Option<RenderedSelection> {
        let byte = doc.find(selected).unwrap();
        let from = doc[..byte].encode_utf16().count();
        rendered_selection(doc, from, from + selected.encode_utf16().count())
    }

    fn selection(target: &str, context_before: &str) -> RenderedSelection {
        RenderedSelection { target: target.to_string(), context_before: context_before.to_string() }
    }

    #[test]
    fn rendered_selection_leaves_the_markdown_syntax_out() {
        let doc = "## Heading\n\nThe **target** sentence here.";
        // With or without the stars in the selection, and the heading marker is not in the context.
        assert_eq!(select(doc, "**target**"), Some(selection("target", "HeadingThe ")));
        assert_eq!(select(doc, "target"), Some(selection("target", "HeadingThe ")));
    }

    #[test]
    fn rendered_selection_context_is_at_most_30_characters() {
        let doc = format!("{} end", "x".repeat(50));
        assert_eq!(select(&doc, "end"), Some(selection("end", &format!("{} ", "x".repeat(29)))));
    }

    const TWICE: &str = "# Kinds\n\n## Replace\n\nIt is refused without one of these.\n\n**Reject:** no source change.\n\n\
                         ## Insert\n\nIt is refused without one of these.\n\n**Reject:** no source change.\n";

    /// `rendered_selection` for the last `selected` in `doc` (without characters outside the BMP).
    fn select_last(doc: &str, selected: &str) -> RenderedSelection {
        let from = doc[..doc.rfind(selected).unwrap()].encode_utf16().count();
        rendered_selection(doc, from, from + selected.encode_utf16().count()).unwrap()
    }

    #[test]
    fn rendered_selection_context_grows_until_it_fits_one_place() {
        let second = select_last(TWICE, "no source change.");
        // One character past what the two sections share.
        assert_eq!(second.context_before, "tIt is refused without one of these.Reject: ");
        let place = super::anchor_raw_utf16(TWICE, &second.context_before, Some(&second.target)).unwrap();
        assert_eq!((place.unique, place.range.0), (true, TWICE.rfind("no source").unwrap()));
        // The first one too, of which the copy comes later.
        let first = select(TWICE, "no source change.").unwrap();
        assert_eq!(first.context_before, "eIt is refused without one of these.Reject: ");
    }

    #[test]
    fn rendered_selection_that_nothing_tells_apart_keeps_the_usual_context() {
        // Before the title there is nothing to add.
        assert_eq!(select("# Folio\n\nFolio is an app.", "Folio"), Some(selection("Folio", "")));
        let doc = format!("{0}end.\n\n## Again\n\n{0}end.", "x y ".repeat(20));
        assert_eq!(select(&doc, "end").unwrap().context_before.chars().count(), 30);
    }

    #[test]
    fn rendered_selection_of_a_point_has_the_words_before_it() {
        let at = TWICE.rfind("no source").unwrap();
        let point = rendered_selection(TWICE, at, at).unwrap();
        assert_eq!(point, selection("", "tIt is refused without one of these.Reject: "));
        let place = super::anchor_raw_utf16(TWICE, &point.context_before, None).unwrap();
        assert_eq!((place.unique, place.range), (true, (at, at)));
    }

    // ── Whether a place is the only one ───────────────────────────────────────

    fn is_unique(doc: &str, context_before: &str, target: Option<&str>) -> bool {
        let raw = super::anchor_raw_chars(doc, context_before, target).unwrap();
        let rendered = super::anchor_chars(doc, context_before, target).unwrap();
        assert_eq!(raw.unique, rendered.unique, "the markdown and the rendered text agree");
        raw.unique
    }

    #[test]
    fn text_that_fits_two_places_is_not_unique_and_the_first_is_given() {
        let doc = "One fox here.\n\nTwo fox here.";
        assert_eq!(super::anchor_raw_chars(doc, "", Some("fox")), Some(Place { range: (4, 7), unique: false }));
        assert_eq!(super::anchor_raw_chars(doc, "Two ", Some("fox")), Some(Place { range: (19, 22), unique: true }));
        assert!(!is_unique(doc, " fox here", None));
        // Copies that overlap are two.
        assert!(!is_unique("a-a-a", "", Some("a-a")));
        // With and without the space between context and target.
        assert!(!is_unique("the cat, thecat", "the", Some("cat")));
    }

    #[test]
    fn a_copy_with_markup_counts() {
        // The raw search finds only the plain one, which comes second.
        for doc in ["Set the **limit** now. Set the limit.", "Set the limit. Set the **limit** now."] {
            assert!(!is_unique(doc, "Set the ", Some("limit")), "{doc}");
            assert!(!is_unique(doc, "Set the limit", None), "{doc}");
        }
        // Markup in the annotation says which one is meant.
        let place = super::anchor_raw_chars("Set the limit. Set the **limit**.", "Set the **", Some("limit")).unwrap();
        assert!(place.unique);
    }

    #[test]
    fn one_place_found_in_more_than_one_way_is_unique() {
        assert!(is_unique("Hello world.", "Hello", Some(" world")));
        assert!(is_unique("Hello world.", "", Some("world")));
        assert!(is_unique("Hello world.", "Hello world.", Some("")));
        assert!(is_unique("## One\n\n- The **bold** word\n", "OneThe ", Some("bold")));
        assert!(is_unique("| a | b |\r\n|---|---|\r\n| x | y |\r\n", "x | ", Some("y")));
        // Without any text to find, the start of the document.
        assert!(is_unique("Hello world.", "", None));
        // Text that is only found with its whitespace collapsed.
        assert!(is_unique("A wide   gap.", "A ", Some("wide gap")));
        assert!(!is_unique("A wide   gap. A wide    gap.", "A ", Some("wide gap")));
    }

    #[test]
    fn rendered_selection_counts_utf16_offsets() {
        // The emoji is two UTF-16 units but one char and four bytes.
        let doc = "Party 🎉 **time** is here";
        assert_eq!(select(doc, "time"), Some(selection("time", "Party 🎉 ")));
    }

    #[test]
    fn rendered_selection_skips_code_blocks_in_the_context() {
        let doc = "Before.\n\n```\ncode\n```\n\nAfter text.";
        assert_eq!(select(doc, "text"), Some(selection("text", "Before.After ")));
        // Only code selected: no rendered text.
        assert_eq!(select(doc, "code\n"), None);
    }

    #[test]
    fn rendered_selection_of_only_markup_is_none() {
        assert_eq!(select("A **b** c", "**"), None);
        assert_eq!(select("# Title", "# "), None);
    }

    #[test]
    fn rendered_selection_anchors_back_to_the_selected_text() {
        // What the source stores for a comment must find the same text again.
        let doc = "## Heading\n\nThe **target** sentence here.";
        let RenderedSelection { target, context_before } = select(doc, "**target**").unwrap();
        let (from, to) = anchor_raw_chars(doc, &context_before, Some(&target)).unwrap();
        let found: String = doc.chars().skip(from).take(to - from).collect();
        assert_eq!(found, "target");
    }

    const LF_DOC: &str = "# Title\n\nFirst **bold** words.\nSecond line.\n\n---\n\n- one\n- two\n\n| a | b |\n|---|---|\n| x | y |\n\n```\ncode\n```\n\nLast.\n";

    #[test]
    fn windows_line_endings_render_the_same_text() {
        let crlf = LF_DOC.replace('\n', "\r\n");
        assert_eq!(render_plain_text(&crlf), render_plain_text(LF_DOC));
        assert_eq!(render_plain_text(&crlf), "TitleFirst bold words.Second line.onetwoabxyLast.");
    }

    #[test]
    fn windows_line_endings_anchor_across_lines_and_blocks() {
        let crlf = LF_DOC.replace('\n', "\r\n");
        let found = |ctx: &str, target: Option<&str>| {
            let (from, to) = anchor_raw_utf16(&crlf, ctx, target).unwrap();
            String::from_utf16(&crlf.encode_utf16().collect::<Vec<_>>()[from..to]).unwrap()
        };
        assert_eq!(found("bold words.", Some("Second")), "Second");
        assert_eq!(found("line.one", Some("two")), "two");
        assert_eq!(found("ab", Some("x")), "x");
        assert_eq!(found("xy", Some("Last")), "Last");
        // An insertion point after a line lands before its "\r\n".
        let (at, _) = anchor_raw_utf16(&crlf, "Second line.", None).unwrap();
        assert!(crlf.encode_utf16().skip(at).take(2).eq("\r\n".encode_utf16()));
    }

    #[test]
    fn windows_line_endings_select_without_carriage_returns() {
        let crlf = LF_DOC.replace('\n', "\r\n");
        for selected in ["Second", "x", "Last"] {
            assert_eq!(select(&crlf, selected), select(LF_DOC, selected), "{selected}");
        }
    }

    #[test]
    fn what_no_longer_anchors_is_unanchored_unless_resolved() {
        let mut s = Sidecar::empty();
        let new = |target| crate::testing::new_annotation(AnnotationKind::Delete, "Hello ", Some(target));
        let kept = s.add(new("world")).id.clone();
        let lost = s.add(new("moon")).id.clone();
        s.add(new("sun")).resolve(Decision::Reject, now_iso8601());
        let ids = |doc: &str| s.unanchored(doc).iter().map(|a| a.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids("Bye.\n"), [kept, lost.clone()]);
        assert_eq!(ids("Hello world.\n"), [lost]);
    }

    /// Why a new annotation of `kind` with these fields is refused in a document that says `t`, if it is.
    fn refusal(kind: AnnotationKind, target: Option<&str>, replacement: Option<&str>, comment: Option<&str>) -> Option<AddProblem> {
        let new = crate::testing::new_annotation(kind, "", target);
        let new = NewAnnotation { replacement: replacement.map(str::to_string), comment: comment.map(str::to_string), ..new };
        Sidecar::empty().add_checked(new, "t").err()
    }

    /// The field a new annotation of `kind` with these fields is refused for lack of.
    fn lacks(kind: AnnotationKind, target: Option<&str>, replacement: Option<&str>, comment: Option<&str>) -> Option<&'static str> {
        refusal(kind, target, replacement, comment).map(|problem| match problem {
            AddProblem::Missing { field, .. } => field,
            other => panic!("{other}"),
        })
    }

    #[test]
    fn each_kind_requires_its_own_fields() {
        use AnnotationKind::*;
        assert_eq!(lacks(Replace, Some("t"), None, None), Some("replacement"));
        assert_eq!(lacks(Replace, None, Some("r"), None), Some("target"));
        assert_eq!(lacks(Replace, Some("t"), Some("r"), None), None);
        assert_eq!(lacks(Delete, None, None, None), Some("target"));
        assert_eq!(lacks(Delete, Some("t"), None, None), None);
        assert_eq!(lacks(Insert, None, None, None), Some("replacement"));
        assert_eq!(lacks(Insert, None, Some("r"), None), None);
        assert_eq!(lacks(Comment, None, None, None), Some("comment"));
        assert_eq!(lacks(Comment, None, None, Some("c")), None);
        assert_eq!(lacks(Highlight, None, None, None), Some("target"));
        assert_eq!(lacks(Highlight, Some("t"), None, None), None);
    }

    #[test]
    fn an_empty_required_field_counts_as_missing() {
        use AnnotationKind::*;
        assert_eq!(lacks(Delete, Some(""), None, None), Some("target"));
        assert_eq!(lacks(Highlight, Some(""), None, None), Some("target"));
        assert_eq!(lacks(Replace, Some(""), Some("r"), None), Some("target"));
        assert_eq!(lacks(Insert, None, Some(""), None), Some("replacement"));
        assert_eq!(lacks(Comment, None, None, Some("")), Some("comment"));
        assert_eq!(lacks(Comment, None, None, Some("  \n")), Some("comment"));
        // Replacing with nothing is a deletion, and stays allowed.
        assert_eq!(lacks(Replace, Some("t"), Some(""), None), None);
    }

    #[test]
    fn only_the_app_writes_a_reviewed_change() {
        assert_eq!(refusal(AnnotationKind::Reviewed, Some("t"), None, None), Some(AddProblem::AppOnly));
    }

    #[test]
    fn a_checked_annotation_is_added_only_when_it_fits_one_place() {
        let mut s = Sidecar::empty();
        let delete = |context, target| crate::testing::new_annotation(AnnotationKind::Delete, context, Some(target));
        let doc = "One: the end. Two: the end.\n";
        assert_eq!(s.add_checked(delete("", "moon"), doc).unwrap_err(), AddProblem::NotFound);
        assert_eq!(s.add_checked(delete("the ", "end"), doc).unwrap_err(), AddProblem::Ambiguous);
        assert!(s.annotations.is_empty());
        let id = s.add_checked(delete("Two: the ", "end"), doc).unwrap().id.clone();
        assert_eq!(s.annotations.iter().map(|a| &a.id).collect::<Vec<_>>(), [&id]);
    }

    #[test]
    fn a_sidecar_that_is_malformed_is_not_read_as_empty() {
        let path = temp_dir("load-or-empty").join("a.md.folio");
        assert!(Sidecar::load_or_empty(&path).unwrap().annotations.is_empty());
        std::fs::write(&path, "{").unwrap();
        assert!(Sidecar::load_or_empty(&path).is_err());
    }

    #[test]
    fn a_name_is_the_one_in_the_file() {
        for name in AnnotationKind::NAMES {
            let kind = AnnotationKind::from_name(name).unwrap();
            assert_eq!((kind.name(), serde_json::to_value(kind).unwrap()), (*name, serde_json::json!(name)));
        }
        for name in AnnotationSource::NAMES {
            let source = AnnotationSource::from_name(name).unwrap();
            assert_eq!((source.name(), serde_json::to_value(source).unwrap()), (*name, serde_json::json!(name)));
        }
    }
}
