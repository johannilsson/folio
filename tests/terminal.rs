//! Runs `folio` on files that try to send escape sequences to the terminal: whatever a command prints for a person
//! comes out without them.

use serde_json::json;
use std::path::PathBuf;
use std::process::{Command, Stdio};

/// Sets the title of the terminal, then clears it with a one-character CSI.
const EVIL: &str = "\u{1b}]0;title\u{7}\u{9b}2J";

/// A repo of its own to run commands in, removed after the test.
struct Repo(PathBuf);

impl Repo {
    fn new(test: &str) -> Self {
        let root = std::env::temp_dir().join(format!("folio-terminal-{test}-{}", std::process::id()));
        std::fs::create_dir_all(root.join(".git")).unwrap();
        // As a set file holds paths: the temporary folder is behind a link on macOS, and can have a short name on Windows.
        Self(dunce::canonicalize(root).unwrap())
    }

    fn write(&self, path: &str, text: &str) {
        let path = self.0.join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    }

    /// What the command prints, on both streams.
    fn folio(&self, args: &[&str]) -> String {
        let output = Command::new(env!("CARGO_BIN_EXE_folio"))
            .args(args)
            .current_dir(&self.0)
            .env("FOLIO_CONFIG_DIR", self.0.join("config"))
            .stdin(Stdio::null())
            .output()
            .unwrap();
        String::from_utf8([output.stdout, output.stderr].concat()).unwrap()
    }

    /// Runs a command that prints something hostile, and checks that it came out harmless.
    fn prints_it_harmless(&self, args: &[&str]) {
        let text = self.folio(args);
        assert!(text.contains("\u{fffd}]0;title\u{fffd}\u{fffd}2J"), "{args:?} does not print it: {text:?}");
        assert!(!text.contains(|c: char| c.is_control() && !"\n\t".contains(c)), "{args:?}: {text:?}");
    }
}

impl Drop for Repo {
    fn drop(&mut self) {
        // A folder that is left behind is in the temporary one.
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn annotation(id: &str, target: &str) -> serde_json::Value {
    json!({
        "id": id, "kind": "replace", "source": "agent", "author": format!("bot{EVIL}"), "context_before": "",
        "target": target, "replacement": format!("new{EVIL}"), "comment": format!("why{EVIL}"),
        "created": "2026-01-01T00:00:00Z", "resolved": false,
    })
}

fn sidecar(annotations: &[serde_json::Value]) -> String {
    json!({ "version": 1, "annotations": annotations }).to_string()
}

#[test]
fn a_sidecar_cannot_send_escape_sequences() {
    let repo = Repo::new("sidecar");
    repo.write("a.md", "Hello.\n");
    repo.write(".folio/a.md.folio", &sidecar(&[annotation("ann_1", "Hello"), annotation(&format!("ann{EVIL}"), "Gone")]));
    repo.prints_it_harmless(&["review", "a.md"]);
    repo.prints_it_harmless(&["check", "a.md"]);
    repo.prints_it_harmless(&["reject", "a.md", "--all", "--dry-run"]);
    repo.prints_it_harmless(&["accept", "a.md", "--all"]);
    repo.prints_it_harmless(&["link", "a.md", "ann_1", "--markdown"]);

    // The error for a sidecar that is not JSON quotes it.
    repo.write(".folio/a.md.folio", &format!("{{ {EVIL}"));
    repo.prints_it_harmless(&["review", "a.md"]);
    repo.prints_it_harmless(&["check", "a.md"]);
}

#[test]
fn a_page_cannot_send_escape_sequences() {
    let repo = Repo::new("page");
    repo.write(".git/HEAD", "ref: refs/heads/main\n");
    repo.write(".git/config", "[remote \"origin\"]\n\turl = git@host:team/svc.git\n");
    repo.write("a.md", "Hello.\n");
    let link = repo.folio(&["link", "a.md"]);
    let gone = link.replace("branch=main", "branch=%1B%5D0%3Btitle%07%C2%9B2J");
    assert_ne!(link, gone);
    repo.write(
        "wiki/page.md",
        &format!("# Heading{EVIL}\n\n- [ ] ask{EVIL} #waiting\n- [a]({})\n- [b]({}&x={EVIL})\n", link.trim(), gone.trim()),
    );
    repo.folio(&["set", "add", "s", "a.md", "--folder", "wiki"]);
    repo.prints_it_harmless(&["items", "wiki/page.md"]);
    repo.prints_it_harmless(&["refs", "a.md", "--set", "s"]);
    repo.prints_it_harmless(&["refs", "--dead", "--set", "s"]);
    repo.prints_it_harmless(&["relink", "--set", "s", "--dry-run"]);
}

#[test]
fn a_set_cannot_send_escape_sequences() {
    let repo = Repo::new("set");
    let tag = json!({ "name": "waiting", "label": format!("Waiting{EVIL}"), "color": "orange" });
    let folder = |id: &str, extension: &str| json!({ "id": id, "path": repo.0, "references": [extension] });
    let write =
        |folder| repo.write("config/sets/s.json", &json!({ "version": 2, "files": [], "folders": [folder], "tags": [tag] }).to_string());
    write(folder(&format!("id{EVIL}"), "pdf"));
    repo.prints_it_harmless(&["set", "tags", "s"]);
    repo.prints_it_harmless(&["set", "list", "s"]);
    write(folder("id", &format!("pdf{EVIL}")));
    repo.prints_it_harmless(&["set", "references", "s", "."]);
}

/// Windows has no such file names.
#[cfg(unix)]
#[test]
fn a_file_name_cannot_send_escape_sequences() {
    let repo = Repo::new("name");
    let folder = format!("wiki{EVIL}");
    let file = format!("{folder}/page{EVIL}.md");
    repo.write(&file, "Hello.\n");
    repo.prints_it_harmless(&["init", &file]);
    repo.write(&format!(".folio/{file}.folio"), &sidecar(&[annotation("ann_1", "Hello")]));
    repo.prints_it_harmless(&["check", &file]);
    repo.prints_it_harmless(&["status", &file, "--once"]);

    repo.prints_it_harmless(&["set", "add", "s", &file, "--folder", &folder]);
    repo.prints_it_harmless(&["set", "add", "s", &file, "--folder", &folder]);
    repo.prints_it_harmless(&["set", "list", "s"]);
    repo.prints_it_harmless(&["set", "list", "s", "--files"]);
    repo.prints_it_harmless(&["refs", &file, "--set", "s"]);
    repo.prints_it_harmless(&["set", "rm", "s", &file]);

    repo.write(&format!("config/sets/s{EVIL}.json"), "{}");
    repo.prints_it_harmless(&["set", "list"]);

    // A sidecar next to the file, which is not the one that is read.
    repo.write(&format!("{file}.folio"), "{}");
    repo.prints_it_harmless(&["check", &file]);
}
