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
