//! `folio status`: the review state of files, or of a set, reported to the terminal with the Program
//! Status Protocol (`OSC 7501`, <https://www.superlogical.com/rex/docs/build/program-status>), so a
//! terminal that supports it (Rex) shows on the tab when annotations are waiting on the reader.
//! In a pipe it prints one plain line per change instead.

use crate::file;
use crate::sidecar::Sidecar;
use std::collections::HashSet;
use std::io::{IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// What a file's sidecar holds now: the ids of its pending annotations, and how many it has.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Snapshot {
    /// The ids of the annotations not resolved yet.
    pub pending: Vec<String>,
    /// How many annotations it has, resolved ones too.
    pub total: usize,
}

/// One report for a file's record.
#[derive(Debug, Clone, PartialEq)]
pub enum Report {
    /// Annotations the reader has not looked at since they were added.
    Done {
        /// How many.
        new: usize,
    },
    /// Annotations waiting on the reader, and the share resolved.
    Blocked {
        /// How many wait.
        pending: usize,
        /// How many there are, resolved ones too.
        total: usize,
    },
    /// Nothing pending: the record goes.
    Clear,
}

/// The pending ids the reader has seen. Those pending when the watch starts count as seen; new ones
/// count as seen once the reader resolves any annotation the watch had seen pending.
#[derive(Debug, Default)]
pub struct Watch {
    seen: HashSet<String>,
    last: Option<Snapshot>,
}

impl Watch {
    /// A watch that has seen what is pending in `first`.
    #[must_use]
    pub fn start(first: &Snapshot) -> Self {
        Self { seen: first.pending.iter().cloned().collect(), last: None }
    }

    /// The report for `now`, given what came before.
    pub fn report(&mut self, now: &Snapshot) -> Report {
        if let Some(last) = &self.last {
            let resolved_any = last.pending.iter().any(|id| self.seen.contains(id) && !now.pending.contains(id));
            if resolved_any {
                self.seen.extend(now.pending.iter().cloned());
            }
        }
        self.last = Some(now.clone());
        let new = now.pending.iter().filter(|id| !self.seen.contains(*id)).count();
        if now.pending.is_empty() {
            Report::Clear
        } else if new > 0 {
            Report::Done { new }
        } else {
            Report::Blocked { pending: now.pending.len(), total: now.total }
        }
    }
}

/// What the sidecar of `file` holds; nothing when it has none.
///
/// # Errors
///
/// When there is a sidecar and it cannot be read.
pub fn snapshot(file: &Path) -> anyhow::Result<Snapshot> {
    let sidecar = Sidecar::load_or_empty(&crate::location::folio_path(file))?;
    let pending = sidecar.pending().map(|a| a.id.clone()).collect();
    Ok(Snapshot { pending, total: sidecar.annotations.len() })
}

/// One line of text for a report.
fn message(report: &Report) -> String {
    match report {
        Report::Done { new: 1 } => "1 new annotation to review".to_string(),
        Report::Done { new } => format!("{new} new annotations to review"),
        Report::Blocked { pending, total } => format!("{pending} of {total} waiting on you"),
        Report::Clear => "nothing pending".to_string(),
    }
}

/// One segment of a record id from a name and a suffix that keeps it distinct: the characters the
/// protocol allows in a segment, at most 32 bytes, the suffix always kept whole.
fn id_part(name: &str, suffix: &str) -> String {
    let name: String =
        name.chars().map(|c| if c.is_ascii_alphanumeric() || "_.+-".contains(c) { c } else { '-' }).take(32 - suffix.len()).collect();
    format!("{name}{suffix}")
}

/// `text` cut to at most `max` bytes, on a character boundary.
fn clip(text: &str, max: usize) -> &str {
    let mut end = text.len().min(max);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// Standard base64 with padding, as the protocol wants for `msg` and `title`.
fn base64(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let n = chunk.iter().enumerate().fold(0u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(TABLE[(n >> (18 - 6 * i) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

/// The `OSC 7501` sequence for a file's record.
#[must_use]
pub fn osc(id: &str, title: &str, report: &Report) -> String {
    let mut pairs = vec![];
    match report {
        Report::Done { .. } => pairs.push("state=done".to_string()),
        Report::Blocked { pending, total } => {
            pairs.push("state=blocked".to_string());
            pairs.push("kind=question".to_string());
            pairs.push(format!("progress={}", (total - pending) * 100 / total.max(&1)));
        }
        Report::Clear => pairs.push("state=clear".to_string()),
    }
    pairs.push(format!("id={id}"));
    if *report != Report::Clear {
        pairs.push("app=folio".to_string());
        pairs.push(format!("title={}", base64(clip(title, 192).as_bytes())));
        pairs.push(format!("msg={}", base64(message(report).as_bytes())));
    }
    format!("\x1b]7501;{}\x1b\\", pairs.join(":"))
}

/// The plain line for a report, for a pipe.
fn line(title: &str, report: &Report) -> String {
    let state = match report {
        Report::Done { .. } => "done",
        Report::Blocked { .. } => "blocked",
        Report::Clear => "clear",
    };
    format!("{state:<8} {title}  {}", message(report))
}

/// How long `folio status` goes on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Repeat {
    /// It reports once.
    Once,
    /// It looks at the sidecars again and again, this far apart, until stopped.
    Every(Duration),
}

/// A file that is reported on.
struct Watched {
    file: PathBuf,
    title: String,
    watch: Watch,
    /// What was found last, whether or not it was worth a report. None the first time.
    last: Option<Report>,
}

/// Report the review state of some files, or of a set.
///
/// # Errors
///
/// When the set or a sidecar cannot be read, or the output cannot be written.
pub fn run(named: &[PathBuf], set_name: Option<&str>, repeat: Repeat) -> anyhow::Result<()> {
    let terminal = std::io::stdout().is_terminal();
    let prefix = set_name.map_or_default(|s| format!("{}/", id_part(s, "")));
    let mut watched = Vec::new();
    for file in super::items::files(named, set_name)? {
        let watch = Watch::start(&snapshot(&file)?);
        watched.push(Watched { title: file::title(&file), file, watch, last: None });
    }
    let mut out = std::io::stdout();
    loop {
        for (i, Watched { file, title, watch, last }) in watched.iter_mut().enumerate() {
            let report = watch.report(&snapshot(file)?);
            // A file with nothing pending says nothing until it has something.
            let first_clear = last.is_none() && report == Report::Clear;
            if last.as_ref() != Some(&report) && !first_clear {
                if terminal {
                    let id = format!("{prefix}{}", id_part(title, &format!("-{i}")));
                    write!(out, "{}", osc(&id, title, &report))?;
                } else {
                    writeln!(out, "{}", super::printable_line(&line(title, &report)))?;
                }
                out.flush()?;
            }
            *last = Some(report);
        }
        match repeat {
            Repeat::Once => return Ok(()),
            Repeat::Every(interval) => std::thread::sleep(interval),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap(pending: &[&str], total: usize) -> Snapshot {
        Snapshot { pending: pending.iter().map(ToString::to_string).collect(), total }
    }

    #[test]
    fn what_is_pending_at_the_start_is_waiting_on_the_reader() {
        let first = snap(&["a", "b"], 3);
        let mut watch = Watch::start(&first);
        assert_eq!(watch.report(&first), Report::Blocked { pending: 2, total: 3 });
    }

    #[test]
    fn annotations_added_while_watching_are_new_until_the_reader_resolves_one() {
        let mut watch = Watch::start(&snap(&["a"], 1));
        watch.report(&snap(&["a"], 1));
        assert_eq!(watch.report(&snap(&["a", "b", "c"], 3)), Report::Done { new: 2 });
        assert_eq!(watch.report(&snap(&["b", "c"], 3)), Report::Blocked { pending: 2, total: 3 });
    }

    #[test]
    fn nothing_pending_clears_the_record() {
        let mut watch = Watch::start(&snap(&["a"], 1));
        assert_eq!(watch.report(&snap(&[], 1)), Report::Clear);
    }

    #[test]
    fn a_report_is_an_osc_7501_sequence_with_base64_text() {
        let seq = osc("plan.md-0", "plan.md", &Report::Blocked { pending: 1, total: 4 });
        assert_eq!(
            seq,
            "\x1b]7501;state=blocked:kind=question:progress=75:id=plan.md-0:app=folio:title=cGxhbi5tZA==:msg=MSBvZiA0IHdhaXRpbmcgb24geW91\x1b\\"
        );
        assert_eq!(osc("plan.md-0", "plan.md", &Report::Clear), "\x1b]7501;state=clear:id=plan.md-0\x1b\\");
    }

    #[test]
    fn base64_pads_like_the_standard() {
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foo"), "Zm9v");
    }

    #[test]
    fn an_id_keeps_only_the_characters_the_protocol_allows() {
        assert_eq!(id_part("my plan (v2),x=y.md", "-0"), "my-plan--v2--x-y.md-0");
    }

    #[test]
    fn an_id_segment_is_at_most_32_bytes_and_keeps_its_suffix() {
        let part = id_part("example-very-long-document-filename.md", "-12");
        assert_eq!(part, "example-very-long-document-fi-12");
        assert_eq!(part.len(), 32);
        assert_eq!(id_part("a-set-name-that-is-longer-than-32-bytes", "").len(), 32);
    }

    #[test]
    fn a_long_title_is_cut_to_192_bytes_on_a_character_boundary() {
        let title = "å".repeat(100);
        assert_eq!(clip(&title, 192).len(), 192);
        assert_eq!(clip(&"å".repeat(100), 191).len(), 190);
        assert_eq!(clip("plan.md", 192), "plan.md");
    }
}
