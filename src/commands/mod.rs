//! The CLI's subcommands, each a thin layer over the engine.

use crate::sidecar::{AnnotationSource, Sidecar};

pub mod accept;
pub mod annotate;
pub mod changes;
pub mod check;
pub mod init;
pub mod items;
pub mod link;
pub mod open;
pub mod refs;
pub mod reject;
pub mod render;
pub mod reply;
pub mod review;
pub mod set;
pub mod status;

/// How a command prints what it found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    /// Lines for a person.
    Text,
    /// JSON for a program.
    Json,
}

/// Whether a command writes its changes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Run {
    /// It does.
    Write,
    /// It only says what they would be.
    Dry,
}

/// Which pending annotations `folio accept` and `folio reject` are about.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Selection {
    /// The one with this id.
    One(String),
    /// Every one, or every one from a source.
    All(Option<AnnotationSource>),
}

/// `text` from a file, or the name of one, as it can be printed for a person: its control characters are replaced, so
/// that it cannot retitle the terminal, write to the clipboard, or draw over other lines. Line breaks and tabs are kept.
#[must_use]
pub fn printable(text: &str) -> String {
    text.replace("\r\n", "\n").replace(|c: char| c.is_control() && !matches!(c, '\n' | '\t'), "\u{fffd}")
}

/// [`printable`] for what is printed as one line: a line break in `text`, such as one in a link's address or a file
/// name, cannot pass for a line of the command's own.
#[must_use]
pub fn printable_line(text: &str) -> String {
    printable(text).replace('\n', "\u{fffd}")
}

impl Selection {
    /// Their places in `sidecar`. Exits with 1 when there are none.
    fn indices(&self, sidecar: &Sidecar) -> Vec<usize> {
        let indices: Vec<usize> = (0..sidecar.annotations.len())
            .filter(|&i| {
                let annotation = &sidecar.annotations[i];
                !annotation.resolved
                    && match self {
                        Selection::One(id) => &annotation.id == id,
                        Selection::All(source) => source.is_none_or(|source| annotation.source == source),
                    }
            })
            .collect();
        if indices.is_empty() {
            eprintln!("no matching pending annotations");
            std::process::exit(1);
        }
        indices
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn printable_text_has_no_control_characters_but_line_breaks_and_tabs() {
        assert_eq!(printable("one\r\ntwo\n\tthree å 日本"), "one\ntwo\n\tthree å 日本");
        // Set the title, clear the screen with a one-character CSI, and go back to the start of the line.
        assert_eq!(printable("a\u{1b}]0;b\u{7}\u{9b}2Jc\rd\u{7f}"), "a\u{fffd}]0;b\u{fffd}\u{fffd}2Jc\u{fffd}d\u{fffd}");
        assert_eq!(printable_line("one\ntwo\tthree"), "one\u{fffd}two\tthree");
    }
}
