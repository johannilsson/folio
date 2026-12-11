//! `folio status`: the review state of files, or of a set, reported to the terminal with the Program
//! Status Protocol (`OSC 7501`, https://www.superlogical.com/rex/docs/build/program-status), so a
//! terminal that supports it (Rex) shows on the tab when annotations are waiting on the reader.
//! In a pipe it prints one plain line per change instead.

use crate::sidecar::Sidecar;
use std::collections::HashSet;
use std::io::{IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// What a file's sidecar holds now: the ids of its pending annotations, and how many it has.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Snapshot {
    pub pending: Vec<String>,
    pub total: usize,
}

/// One report for a file's record.
#[derive(Debug, Clone, PartialEq)]
pub enum Report {
    /// Annotations the reader has not looked at since they were added.
    Done { new: usize },
    /// Annotations waiting on the reader, and the share resolved.
    Blocked { pending: usize, total: usize },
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
pub fn snapshot(file: &Path) -> anyhow::Result<Snapshot> {
    let path = crate::location::folio_path(file);
    if !path.exists() {
        return Ok(Snapshot::default());
    }
    let sidecar = Sidecar::load(&path)?;
    let pending = sidecar.annotations.iter().filter(|a| !a.resolved).map(|a| a.id.clone()).collect();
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

/// A record id from a name: the characters the protocol allows in a value, at most 64 bytes.
fn id_part(name: &str) -> String {
    let id: String = name
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || "_.,+=-".contains(c) { c } else { '-' })
        .collect();
    id.chars().take(64).collect()
}

/// Standard base64 with padding, as the protocol wants for `msg` and `title`.
fn base64(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let n = chunk.iter().enumerate().fold(0u32, |n, (i, b)| n | (*b as u32) << (16 - 8 * i));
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
        pairs.push(format!("title={}", base64(title.as_bytes())));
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

/// Report the review state of some files, or of a set, until stopped (or once, with `once`).
pub fn run(named: &[PathBuf], set_name: Option<&str>, once: bool, interval: u64) -> anyhow::Result<()> {
    let files = super::items::files(named, set_name)?;
    let terminal = std::io::stdout().is_terminal();
    let prefix = set_name.map(|s| format!("{}/", id_part(s))).unwrap_or_default();
    let mut watched: Vec<(PathBuf, String, Watch, Option<Report>)> = Vec::new();
    for file in files {
        let title = file.file_name().unwrap_or(file.as_os_str()).to_string_lossy().into_owned();
        let watch = Watch::start(&snapshot(&file)?);
        watched.push((file, title, watch, None));
    }
    let mut out = std::io::stdout();
    loop {
        for (i, (file, title, watch, last)) in watched.iter_mut().enumerate() {
            let report = watch.report(&snapshot(file)?);
            // A file with nothing pending says nothing until it has something.
            let first_clear = last.is_none() && report == Report::Clear;
            if last.as_ref() != Some(&report) && !first_clear {
                if terminal {
                    let id = format!("{prefix}{}-{i}", id_part(title));
                    write!(out, "{}", osc(&id, title, &report))?;
                } else {
                    writeln!(out, "{}", line(title, &report))?;
                }
                out.flush()?;
            }
            *last = Some(report);
        }
        if once {
            return Ok(());
        }
        std::thread::sleep(Duration::from_secs(interval.max(1)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap(pending: &[&str], total: usize) -> Snapshot {
        Snapshot { pending: pending.iter().map(|s| s.to_string()).collect(), total }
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
        assert_eq!(id_part("my plan (v2).md"), "my-plan--v2-.md");
    }
}
