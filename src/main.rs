//! The `folio` command: reads the arguments and hands each subcommand to its module in `folio::commands`.

use clap::{Parser, Subcommand};
use folio::commands;
use std::path::PathBuf;

/// The sources an annotation can have, for the `--source` filters: a misspelt one would match
/// nothing and look like there is nothing pending.
const SOURCES: [&str; 4] = ["local", "agent", "github", "gitlab"];

#[derive(Parser)]
#[command(name = "folio", about = "Local markdown editor with annotation sidecar")]
struct Cli {
    #[command(subcommand)]
    command: Commands,
}

#[derive(Subcommand)]
enum Commands {
    /// Open a file, or a set of files, in the Folio macOS app
    Open {
        #[arg(required_unless_present = "set", conflicts_with = "set")]
        file: Option<PathBuf>,
        /// Open a named set of files (see `folio set`)
        #[arg(long)]
        set: Option<String>,
    },
    /// Manage named sets of files reviewed together
    Set {
        #[command(subcommand)]
        command: SetCommands,
    },
    /// Print the open items (#investigate, #waiting, #replied) of markdown files, or of a set
    Items {
        #[arg(required_unless_present = "set")]
        files: Vec<PathBuf>,
        /// Read every file of a named set (see `folio set`), its folders as they are on disk
        #[arg(long)]
        set: Option<String>,
        /// Only items with this tag (one of the set's, see `folio set tags`)
        #[arg(long)]
        tag: Option<String>,
        #[arg(long)]
        json: bool,
    },
    /// Report the review state of files, or of a set, to the terminal (Program Status Protocol, OSC 7501)
    /// until stopped: annotations waiting on you, or new since you last resolved one
    Status {
        #[arg(required_unless_present = "set")]
        files: Vec<PathBuf>,
        /// Watch every file of a named set (see `folio set`)
        #[arg(long)]
        set: Option<String>,
        /// Report once and exit
        #[arg(long)]
        once: bool,
        /// Seconds between looks at the sidecars
        #[arg(long, default_value_t = 1)]
        interval: u64,
    },
    /// Print the wiki pages of a set that link to a file: to the file, its passages or its annotations
    Refs {
        #[arg(required_unless_present = "dead")]
        file: Option<PathBuf>,
        /// The set whose files and folders are read for links
        #[arg(long)]
        set: String,
        /// Instead, print the links in the set's pages that cannot be followed, and why (a branch no
        /// longer checked out, a file moved, text edited away or an annotation resolved)
        #[arg(long, conflicts_with = "file")]
        dead: bool,
        #[arg(long)]
        json: bool,
    },
    /// Repair links in a set's pages whose branch is gone, when exactly one checkout in the set has the file
    Relink {
        /// The set whose files and folders are read for links
        #[arg(long)]
        set: String,
        /// Print what would change without writing
        #[arg(long)]
        dry_run: bool,
    },
    /// Print pending annotations
    Review {
        file: PathBuf,
        #[arg(long)]
        kind: Option<String>,
        #[arg(long, value_parser = SOURCES)]
        source: Option<String>,
        #[arg(long)]
        json: bool,
        /// With --json: add where each annotation anchors (`anchored`, and byte offsets `start` and `end`)
        #[arg(long, requires = "json")]
        positions: bool,
    },
    /// Print what changed on the annotations since a time (new annotations, replies, resolutions), as JSON
    Changes {
        file: PathBuf,
        /// A `cursor` from the last call or a UTC time (2026-01-01T10:00:00Z), inclusive; omit for everything
        #[arg(long)]
        since: Option<String>,
        /// Leave out annotations and replies written by this author
        #[arg(long)]
        exclude_author: Option<String>,
    },
    /// Accept and apply annotations
    Accept {
        file: PathBuf,
        /// One annotation, or `--all`
        #[arg(required_unless_present = "all", conflicts_with = "all")]
        id: Option<String>,
        #[arg(long)]
        all: bool,
        /// Only with `--all`: only annotations from this source
        #[arg(long, requires = "all", conflicts_with = "id", value_parser = SOURCES)]
        source: Option<String>,
        #[arg(long)]
        dry_run: bool,
    },
    /// Reject annotations
    Reject {
        file: PathBuf,
        /// One annotation, or `--all`
        #[arg(required_unless_present = "all", conflicts_with = "all")]
        id: Option<String>,
        #[arg(long)]
        all: bool,
        /// Only with `--all`: only annotations from this source
        #[arg(long, requires = "all", conflicts_with = "id", value_parser = SOURCES)]
        source: Option<String>,
        #[arg(long)]
        dry_run: bool,
    },
    /// Append a single annotation to the sidecar
    Annotate {
        file: PathBuf,
        #[arg(long)]
        kind: String,
        #[arg(long, allow_hyphen_values = true)]
        context_before: String,
        #[arg(long, allow_hyphen_values = true)]
        target: Option<String>,
        #[arg(long, allow_hyphen_values = true)]
        replacement: Option<String>,
        #[arg(long, allow_hyphen_values = true)]
        comment: Option<String>,
        #[arg(long, default_value = "cli")]
        author: String,
        #[arg(long, default_value = "local")]
        source: String,
    },
    /// Reply on an annotation's thread
    Reply {
        file: PathBuf,
        id: String,
        #[arg(long, allow_hyphen_values = true)]
        body: String,
        #[arg(long, default_value = "cli")]
        author: String,
        #[arg(long, default_value = "local")]
        source: String,
    },
    /// Create an empty sidecar
    Init { file: PathBuf },
    /// Validate sidecar schema
    Check {
        file: PathBuf,
        #[arg(long)]
        json: bool,
    },
    /// Print the folio:// link to an annotation, to a passage of the text, or (with neither) to the file
    Link {
        file: PathBuf,
        #[arg(conflicts_with = "passage")]
        id: Option<String>,
        /// Link to this passage (rendered text, as `folio render` shows it) instead of an annotation
        #[arg(long, allow_hyphen_values = true)]
        passage: Option<String>,
        /// With --passage: the rendered words just before it, when it appears more than once
        #[arg(long, requires = "passage", allow_hyphen_values = true)]
        before: Option<String>,
        /// Print a whole markdown link, its text saying what it points at
        #[arg(long)]
        markdown: bool,
    },
    /// Print the plain-text view used by the anchoring engine
    Render { file: PathBuf },
}

#[derive(Subcommand)]
enum SetCommands {
    /// Add files or folders to a set, creating it if needed
    Add {
        name: String,
        #[arg(required_unless_present = "folders")]
        files: Vec<PathBuf>,
        /// Add a folder: its markdown files are in the set as they are on disk (repeatable)
        #[arg(long = "folder", value_name = "FOLDER")]
        folders: Vec<PathBuf>,
        /// Directory that holds the `.folio/` sidecars (default: the file's git root)
        #[arg(long)]
        root: Option<PathBuf>,
        /// With --folder: file extensions to list as reference files, e.g. pdf,png (never annotated)
        #[arg(long, value_delimiter = ',', value_name = "EXT")]
        references: Vec<String>,
    },
    /// Remove files or folders from a set, or delete the set when none are given
    Rm { name: String, files: Vec<PathBuf> },
    /// List sets, or the files in one set
    List {
        name: Option<String>,
        /// List each folder's member and reference files
        #[arg(long)]
        files: bool,
        /// With --files: JSON
        #[arg(long)]
        json: bool,
    },
    /// Show, add (--add) or remove (--rm) the reference file extensions of a set folder
    References {
        name: String,
        folder: PathBuf,
        #[arg(long = "add", value_name = "EXT")]
        add: Vec<String>,
        #[arg(long = "rm", value_name = "EXT")]
        remove: Vec<String>,
    },
    /// Show, add (--add) or remove (--rm) the tags that make a set's task items open ones, with their colours
    Tags {
        name: String,
        /// A tag, or tag:colour (red, orange, yellow, green, blue, purple, pink, gray); repeatable
        #[arg(long = "add", value_name = "TAG[:COLOR]")]
        add: Vec<String>,
        #[arg(long = "rm", value_name = "TAG")]
        remove: Vec<String>,
    },
}

fn main() {
    let cli = Cli::parse();

    let result = match cli.command {
        Commands::Open { file, set } => commands::open::run(file.as_deref(), set.as_deref()),
        Commands::Set { command } => match command {
            SetCommands::Add { name, files, folders, root, references } => {
                commands::set::add(&name, &files, &folders, root.as_ref(), &references)
            }
            SetCommands::Rm { name, files } => commands::set::rm(&name, &files),
            SetCommands::List { name, files, json } => commands::set::list(name.as_deref(), files, json),
            SetCommands::References { name, folder, add, remove } => commands::set::references(&name, &folder, &add, &remove),
            SetCommands::Tags { name, add, remove } => commands::set::tags(&name, &add, &remove),
        },
        Commands::Items { files, set, tag, json } => commands::items::run(&files, set.as_deref(), tag.as_deref(), json),
        Commands::Status { files, set, once, interval } => commands::status::run(&files, set.as_deref(), once, interval),
        Commands::Refs { file, set, dead, json } => commands::refs::run(file.as_deref(), &set, dead, json),
        Commands::Relink { set, dry_run } => commands::refs::relink(&set, dry_run),
        Commands::Review { file, kind, source, json, positions } => {
            commands::review::run(&file, kind.as_deref(), source.as_deref(), json, positions)
        }
        Commands::Changes { file, since, exclude_author } => commands::changes::run(&file, since.as_deref(), exclude_author.as_deref()),
        Commands::Accept { file, id, all, source, dry_run } => commands::accept::run(&file, id.as_deref(), all, source.as_deref(), dry_run),
        Commands::Reject { file, id, all, source, dry_run } => commands::reject::run(&file, id.as_deref(), all, source.as_deref(), dry_run),
        Commands::Reply { file, id, body, author, source } => commands::reply::run(&file, &id, &body, &author, &source),
        Commands::Annotate { file, kind, context_before, target, replacement, comment, author, source } => commands::annotate::run(
            &file,
            &kind,
            &context_before,
            target.as_deref(),
            replacement.as_deref(),
            comment.as_deref(),
            &author,
            &source,
        ),
        Commands::Init { file } => commands::init::run(&file),
        Commands::Check { file, json } => commands::check::run(&file, json),
        Commands::Link { file, id, passage, before, markdown } => {
            commands::link::run(&file, id.as_deref(), passage.as_deref(), before.as_deref(), markdown)
        }
        Commands::Render { file } => commands::render::run(&file),
    };

    if let Err(e) = result {
        eprintln!("error: {e}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Text copied from a document can start with `-` (a list item): it is a value, not a flag.
    #[test]
    fn text_arguments_may_start_with_a_hyphen() {
        let annotate = Cli::try_parse_from([
            "folio",
            "annotate",
            "a.md",
            "--kind",
            "replace",
            "--context-before",
            "- one ",
            "--target",
            "- two",
            "--replacement",
            "- three",
            "--comment",
            "- four",
        ])
        .unwrap();
        match annotate.command {
            Commands::Annotate { context_before, target, replacement, comment, .. } => {
                assert_eq!(
                    (context_before.as_str(), target.as_deref(), replacement.as_deref(), comment.as_deref()),
                    ("- one ", Some("- two"), Some("- three"), Some("- four"))
                );
            }
            _ => panic!("not annotate"),
        }

        let link = Cli::try_parse_from(["folio", "link", "a.md", "--passage", "- two", "--before", "- one"]).unwrap();
        match link.command {
            Commands::Link { passage, before, .. } => {
                assert_eq!((passage.as_deref(), before.as_deref()), (Some("- two"), Some("- one")));
            }
            _ => panic!("not link"),
        }

        let reply = Cli::try_parse_from(["folio", "reply", "a.md", "ann_1", "--body", "- agreed"]).unwrap();
        match reply.command {
            Commands::Reply { body, .. } => assert_eq!(body, "- agreed"),
            _ => panic!("not reply"),
        }
    }

    #[test]
    fn a_flag_after_a_text_argument_is_still_a_flag() {
        let cli = Cli::try_parse_from([
            "folio",
            "annotate",
            "a.md",
            "--kind",
            "comment",
            "--context-before",
            "x",
            "--comment",
            "y",
            "--author",
            "me",
        ])
        .unwrap();
        match cli.command {
            Commands::Annotate { comment, author, .. } => {
                assert_eq!((comment.as_deref(), author.as_str()), (Some("y"), "me"));
            }
            _ => panic!("not annotate"),
        }
    }

    /// `--source` filters `--all`; without it, or with an id too, it would be ignored and the
    /// command would act on something other than what was asked.
    #[test]
    fn accept_and_reject_take_an_id_or_all() {
        for verb in ["accept", "reject"] {
            assert!(Cli::try_parse_from(["folio", verb, "a.md", "ann_1"]).is_ok());
            assert!(Cli::try_parse_from(["folio", verb, "a.md", "--all", "--source", "agent"]).is_ok());
            assert!(Cli::try_parse_from(["folio", verb, "a.md"]).is_err(), "{verb} with neither");
            assert!(Cli::try_parse_from(["folio", verb, "a.md", "ann_1", "--all"]).is_err(), "{verb} with both");
            assert!(Cli::try_parse_from(["folio", verb, "a.md", "--source", "agent"]).is_err(), "{verb} --source alone");
            assert!(Cli::try_parse_from(["folio", verb, "a.md", "ann_1", "--source", "agent"]).is_err(), "{verb} id --source");
        }
    }

    #[test]
    fn an_unknown_source_filter_is_refused() {
        for args in [
            &["folio", "accept", "a.md", "--all", "--source"][..],
            &["folio", "reject", "a.md", "--all", "--source"],
            &["folio", "review", "a.md", "--source"],
        ] {
            for source in ["local", "agent", "github", "gitlab"] {
                assert!(Cli::try_parse_from(args.iter().copied().chain([source])).is_ok(), "{args:?} {source}");
            }
            assert!(Cli::try_parse_from(args.iter().copied().chain(["agnet"])).is_err(), "{args:?} agnet");
        }
    }
}
