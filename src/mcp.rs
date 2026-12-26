//! The MCP server: the tools an assistant such as Claude desktop gets for reviewing markdown
//! with Folio. Claude starts the app's own binary with `--mcp` and speaks JSON-RPC to it over
//! stdin and stdout, one message per line. The file tools work on the markdown and its sidecar
//! on disk, with the same engine as the CLI and the app; the `current_document`, `focused_annotation`
//! and `reveal` tools ask the running app through `live`. Nothing is read or written until the person has
//! turned on Allow MCP Clients in the app (`allowed`): a client that was set up before still starts the
//! server, but every tool answers that access is off.

use crate::commands::annotate::{parse_kind, validate, MORE_CONTEXT};
use crate::commands::link::Form;
use crate::commands::open::Subject;
use crate::commands::{self, Run};
use crate::edit::{self, Edit};
use crate::file;
use crate::live::{self, LiveError};
use crate::set::{self, env_path};
use crate::sidecar::{anchor_raw_chars, render_plain_text, Annotation, AnnotationSource, NewAnnotation, Sidecar};
use serde_json::{json, Value};
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};

/// Newest first. A client asking for one of these gets it; any other gets the newest.
const PROTOCOL_VERSIONS: [&str; 3] = ["2025-06-18", "2025-03-26", "2024-11-05"];

/// Who annotations and replies are by when the assistant does not say.
const DEFAULT_AUTHOR: &str = "claude";

/// What the running app can be asked. A trait so the tools can be tested without one.
pub trait App {
    /// Asks the app to do `op` with `args`, and gives its answer.
    ///
    /// # Errors
    ///
    /// When the app is not running, or answers with an error.
    fn ask(&self, op: &str, args: Value) -> Result<Value, LiveError>;
}

/// The app that is running on this Mac, if any.
#[derive(Debug)]
pub struct RunningApp;

impl App for RunningApp {
    fn ask(&self, op: &str, args: Value) -> Result<Value, LiveError> {
        live::request(op, args)
    }
}

/// Runs the server on stdin and stdout until the client closes them. The exit code.
#[must_use]
pub fn serve_stdio() -> i32 {
    // `open` should launch the app this server belongs to, not whichever copy is registered.
    if std::env::var_os("FOLIO_APP").is_none() {
        if let Some(bundle) = own_app_bundle() {
            std::env::set_var("FOLIO_APP", bundle);
        }
    }
    let stdin = std::io::stdin();
    match serve(stdin.lock(), std::io::stdout().lock(), &RunningApp, &allowed) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("folio mcp: {e}");
            1
        }
    }
}

/// `Folio.app` when this binary is `Folio.app/Contents/MacOS/Folio`.
fn own_app_bundle() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?.canonicalize().ok()?;
    exe.ancestors().find(|p| p.extension().is_some_and(|e| e == "app")).map(Path::to_path_buf)
}

/// Whether the person has let MCP clients in: off until they turn on Allow MCP Clients in the app, which
/// writes `<config>/mcp.json`. Read for every tool call, so turning it on or off needs no restart of the client.
#[must_use]
pub fn allowed() -> bool {
    let Ok(dir) = set::config_dir() else { return false };
    std::fs::read_to_string(dir.join("mcp.json"))
        .ok()
        .and_then(|text| serde_json::from_str::<Value>(&text).ok())
        .is_some_and(|settings| settings["allowed"] == true)
}

/// Lets MCP clients in, or shuts them out again: the app's Allow MCP Clients.
///
/// # Errors
///
/// When the config folder cannot be located or written to.
pub fn set_allowed(on: bool) -> anyhow::Result<()> {
    let settings = format!("{:#}\n", json!({ "allowed": on }));
    file::replace(&set::config_dir()?.join("mcp.json"), &settings)?;
    Ok(())
}

/// What every tool answers while access is off, for the assistant to pass on.
const NOT_ALLOWED: &str = "Folio does not let MCP clients read or annotate documents until the person allows it: \
ask them to turn on Allow MCP Clients in the Folio app (on the Mac in Folio ▸ Settings… ▸ Agents, on Windows behind the MCP button \
in the toolbar). Nothing was read or written.";

/// Serves one client. `allowed` says, at each tool call, whether the person lets MCP clients in.
///
/// # Errors
///
/// When the input cannot be read or the output cannot be written.
pub fn serve(input: impl BufRead, mut output: impl Write, app: &dyn App, allowed: &dyn Fn() -> bool) -> std::io::Result<()> {
    for line in input.lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(message) => handle(&message, app, allowed),
            Err(_) => Some(failure(&Value::Null, -32700, "parse error")),
        };
        if let Some(reply) = reply {
            writeln!(output, "{reply}")?;
            output.flush()?;
        }
    }
    Ok(())
}

fn success(id: &Value, result: &Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

fn failure(id: &Value, code: i32, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

/// The response to one message, or None for a notification (and anything that is not a request).
fn handle(message: &Value, app: &dyn App, allowed: &dyn Fn() -> bool) -> Option<Value> {
    let method = message.get("method")?.as_str()?;
    let id = message.get("id")?;
    let params = message.get("params").cloned().unwrap_or(Value::Null);
    Some(match method {
        "initialize" => {
            let asked = params.get("protocolVersion").and_then(Value::as_str);
            let version = PROTOCOL_VERSIONS.iter().find(|v| Some(**v) == asked).unwrap_or(&PROTOCOL_VERSIONS[0]);
            success(
                id,
                &json!({
                    "protocolVersion": version,
                    "capabilities": { "tools": {} },
                    "serverInfo": { "name": "folio", "version": env!("CARGO_PKG_VERSION") },
                    "instructions": INSTRUCTIONS,
                }),
            )
        }
        "ping" => success(id, &json!({})),
        "tools/list" => success(id, &json!({ "tools": tools() })),
        "tools/call" => {
            let Some(name) = params.get("name").and_then(Value::as_str) else {
                return Some(failure(id, -32602, "`name` is required (a string)"));
            };
            if !tools().iter().any(|tool| tool["name"] == name) {
                return Some(failure(id, -32602, &format!("unknown tool: {name}")));
            }
            if !allowed() {
                return Some(success(id, &json!({ "content": [{ "type": "text", "text": NOT_ALLOWED }], "isError": true })));
            }
            let args = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            let (text, is_error) = match call(name, &args, app) {
                Ok(text) => (text, false),
                Err(text) => (text, true),
            };
            success(id, &json!({ "content": [{ "type": "text", "text": text }], "isError": is_error }))
        }
        _ => failure(id, -32601, &format!("method not found: {method}")),
    })
}

const INSTRUCTIONS: &str = "Folio is a markdown review tool. You review a document by annotating it: \
replacements, deletions, insertions, highlights and comments, which the person accepts or rejects in \
the Folio app. You never edit the markdown file itself. Call `render` first and copy every \
`context_before` and `target` from its output, then `annotate`. The annotations and their threads are \
what the person works with: `list_annotations` shows them, `reply` answers one, and `focused_annotation` \
is the one they have open right now.";

/// What a tool does to the person's files and app.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Effect {
    /// It only reads.
    Reads,
    /// It writes a file, or changes what the app shows.
    Changes,
}

fn tool(name: &str, description: &str, effect: Effect, properties: &Value, required: &[&str]) -> Value {
    json!({
        "name": name,
        "description": description,
        "inputSchema": { "type": "object", "properties": properties, "required": required },
        "annotations": { "readOnlyHint": effect == Effect::Reads, "destructiveHint": false, "openWorldHint": false },
    })
}

#[expect(clippy::too_many_lines, reason = "one entry for each tool, with its description and arguments")]
fn tools() -> Vec<Value> {
    let file = json!({ "type": "string", "description": "Absolute path of the markdown file." });
    let author = json!({ "type": "string", "description": "Who is writing; shown on the card. Defaults to \"claude\"." });
    vec![
        tool(
            "render",
            "The plain text of a markdown file as Folio anchors annotations against it: no heading marks, emphasis, \
             list markers or link syntax. Read this before annotating and copy `context_before` and `target` from it.",
            Effect::Reads,
            &json!({ "file": file }),
            &["file"],
        ),
        tool(
            "list_annotations",
            "The annotations on a markdown file, with their replies. Each pending one says whether it still \
             `anchored` in the text, and whether it is `ambiguous`: it fits more than one place, so a \
             suggestion cannot be accepted. Resolved (accepted, rejected or dismissed) ones are left out unless asked for.",
            Effect::Reads,
            &json!({ "file": file, "include_resolved": { "type": "boolean", "description": "Also list resolved annotations." } }),
            &["file"],
        ),
        tool(
            "annotations_since",
            "What changed on a markdown file's annotations since a time: new annotations, new replies and resolutions \
             (accepted, rejected, dismissed), oldest first. Call it again from time to time with the `cursor` it last \
             returned as `since` to see only what is new, for instance to find the person's comments and replies. \
             Without `since` it gives everything. `since` is inclusive, so a change can come twice: recognise it by \
             `change`, `id` and `reply_id`. A resolution does not say who resolved.",
            Effect::Reads,
            &json!({
                "file": file,
                "since": { "type": "string", "description": "The `cursor` of the last call, or a time like 2026-01-01T10:00:00Z." },
                "exclude_author": { "type": "string", "description": "Leave out new annotations and replies written by this author, \
                                    usually your own `author`. Optional; resolutions are always given." },
            }),
            &["file"],
        ),
        tool(
            "annotate",
            "Add annotations to a markdown file for the person to review in Folio. Kinds: `replace` (needs target and \
             replacement), `delete` (target), `insert` (replacement, placed right after context_before), `highlight` \
             (target), `comment` (comment; with a target to attach it to a passage, without one to attach it after \
             context_before). `context_before` is the 30 to 60 characters of plain text just before the target and \
             `target` is the exact text, both as `render` shows them: no markdown syntax. All annotations are checked \
             against the document first; if any does not anchor, or fits more than one place, none is written and the error \
             says which. For text that repeats, start `context_before` earlier.",
            Effect::Changes,
            &json!({
                "file": file,
                "author": author,
                "annotations": {
                    "type": "array",
                    "minItems": 1,
                    "items": {
                        "type": "object",
                        "properties": {
                            "kind": { "type": "string", "enum": ["replace", "delete", "insert", "highlight", "comment"] },
                            "context_before": { "type": "string" },
                            "target": { "type": "string" },
                            "replacement": { "type": "string" },
                            "comment": { "type": "string", "description": "A note for the person; markdown." },
                        },
                        "required": ["kind", "context_before"],
                    },
                },
            }),
            &["file", "annotations"],
        ),
        tool(
            "reply",
            "Reply on an annotation's thread, for instance to answer a comment the person wrote. Replies to resolved \
             annotations are not shown in Folio.",
            Effect::Changes,
            &json!({
                "file": file,
                "author": author,
                "id": { "type": "string", "description": "The annotation's id, from list_annotations." },
                "body": { "type": "string", "description": "The reply; markdown." },
            }),
            &["file", "id", "body"],
        ),
        tool(
            "verify",
            "Check that every pending annotation of a markdown file still anchors in the text, and in only one \
             place (`ambiguous` lists those that do not). Run it after annotating, \
             and after the document has changed.",
            Effect::Reads,
            &json!({ "file": file }),
            &["file"],
        ),
        tool(
            "set_list",
            "Without a name, the names of the sets. With one, the files in that set. A set groups markdown files, from \
             any folders, to be reviewed together in one window.",
            Effect::Reads,
            &json!({ "name": { "type": "string" } }),
            &[],
        ),
        tool(
            "set_add",
            "Add markdown files, and wiki folders, to a set, creating the set if needed. A folder's markdown files \
             are all in the set, and follow the folder as it changes.",
            Effect::Changes,
            &json!({
                "name": { "type": "string", "description": "Letters, digits, \"-\", \"_\" and \".\"." },
                "files": { "type": "array", "items": { "type": "string" }, "description": "Absolute paths." },
                "folders": { "type": "array", "items": { "type": "string" }, "description": "Absolute paths of folders of markdown, such as a wiki." },
            }),
            &["name"],
        ),
        tool(
            "set_remove",
            "Remove files from a set. The files themselves are not touched.",
            Effect::Changes,
            &json!({
                "name": { "type": "string" },
                "files": { "type": "array", "items": { "type": "string" }, "description": "Absolute paths." },
            }),
            &["name", "files"],
        ),
        tool(
            "items",
            "The open items (`- [ ] … #investigate`, `#waiting` or `#replied`) in the markdown files of a set, \
             including its wiki folders, and in any files named: file, line, tag, text, and the pull or merge \
             request or Folio link an item points at. Use it to see what is open or waiting.",
            Effect::Reads,
            &json!({
                "set": { "type": "string", "description": "A set's name." },
                "files": { "type": "array", "items": { "type": "string" }, "description": "Absolute paths, besides the set." },
                "tag": { "type": "string", "enum": ["investigate", "waiting", "replied"] },
            }),
            &[],
        ),
        tool(
            "refs",
            "The wiki pages of a set that link to a file, to one of its passages or to one of its annotations, with \
             the heading or line each link is under. With `dead`, instead the links in the set's pages that cannot \
             be followed, with the reason (branch not checked out, file missing, annotation resolved, text edited away).",
            Effect::Reads,
            &json!({
                "set": { "type": "string", "description": "A set's name." },
                "file": { "type": "string", "description": "Absolute path of the markdown file; not needed with `dead`." },
                "dead": { "type": "boolean", "description": "List the links that cannot be followed instead." },
            }),
            &["set"],
        ),
        tool(
            "relink",
            "Repair the links in a set's pages whose branch is gone when exactly one checkout in the set has the file: \
             the link names that branch instead. Other dead links (a moved file, edited-away text, two candidates) are \
             left for you to fix; find them with `refs` and `dead`. Pages are rewritten in place; use `dry_run` to see first.",
            Effect::Changes,
            &json!({
                "set": { "type": "string", "description": "A set's name." },
                "dry_run": { "type": "boolean", "description": "Report what would change and write nothing." },
            }),
            &["set"],
        ),
        tool(
            "link",
            "The Folio link to an annotation (`id`), a passage (`passage`, with `before` when it appears more than once) \
             or, with neither, the document, for pasting into a wiki page or a note. With `markdown` a whole markdown \
             link. The link names repo, branch and path, so it finds the right copy of a file in a worktree.",
            Effect::Reads,
            &json!({
                "file": file,
                "id": { "type": "string", "description": "An annotation's id, from list_annotations." },
                "passage": { "type": "string", "description": "Rendered text in the document to link to." },
                "before": { "type": "string", "description": "The rendered text just before the passage." },
                "markdown": { "type": "boolean" },
            }),
            &["file"],
        ),
        tool(
            "open",
            "Open a markdown file, or a set, in the Folio app, starting it if needed.",
            Effect::Changes,
            &json!({ "file": file, "set": { "type": "string", "description": "Open this set instead of a file." } }),
            &[],
        ),
        tool(
            "current_document",
            "The files the person has open in Folio, the one in front first: path, sidecar, set, whether it shows \
             the preview or the source, and how many annotations are pending.",
            Effect::Reads,
            &json!({}),
            &[],
        ),
        tool(
            "focused_annotation",
            "The annotation the person has focused in the front Folio window (by clicking its card or its text, or \
             stepping to it), with its whole thread. Use it for requests like \"answer this one\" or \"fix this\".",
            Effect::Reads,
            &json!({}),
            &[],
        ),
        tool(
            "current_selection",
            "The text the person has selected in the front Folio window, as rendered text with the `context_before` \
             that `annotate` takes (pass them as `target` and `context_before`), and whether it anchors, \
             or is `ambiguous`. Use it for requests like \"this passage\" or \"comment on this\".",
            Effect::Reads,
            &json!({}),
            &[],
        ),
        tool(
            "reveal",
            "Bring a file into view in Folio, opening it if needed, and focus one of its annotations.",
            Effect::Changes,
            &json!({ "file": file, "id": { "type": "string", "description": "An annotation to focus." } }),
            &["file"],
        ),
    ]
}

fn call(name: &str, args: &Value, app: &dyn App) -> Result<String, String> {
    let result = match name {
        "render" => render(args),
        "list_annotations" => list_annotations(args),
        "annotations_since" => annotations_since(args),
        "annotate" => annotate(args),
        "reply" => reply(args),
        "verify" => verify(args),
        "set_list" => set_list(args),
        "set_add" => set_add(args),
        "set_remove" => set_remove(args),
        "items" => items(args),
        "refs" => refs(args),
        "relink" => relink(args),
        "link" => link(args),
        "open" => open(args),
        "current_document" => current_document(app),
        "focused_annotation" => focused_annotation(app),
        "current_selection" => current_selection(app),
        "reveal" => reveal(args, app),
        _ => Err(format!("unknown tool: {name}")),
    }?;
    Ok(match result {
        Value::String(text) => text,
        other => format!("{other:#}"),
    })
}

// MARK: arguments

/// The argument `key`, None when it is left out (or null). One of another type than `read` takes is refused, saying
/// `what` it must be: a `dry_run` of "yes" is not taken as no dry run.
fn optional<'a, T>(args: &'a Value, key: &str, read: impl Fn(&'a Value) -> Option<T>, what: &str) -> Result<Option<T>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => read(value).map(Some).ok_or_else(|| format!("`{key}` must be {what}")),
    }
}

fn text_arg<'a>(args: &'a Value, key: &str) -> Result<Option<&'a str>, String> {
    optional(args, key, Value::as_str, "a string")
}

fn string_arg<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    text_arg(args, key)?.ok_or_else(|| format!("`{key}` is required (a string)"))
}

/// A flag, off when it is left out.
fn flag_arg(args: &Value, key: &str) -> Result<bool, String> {
    Ok(optional(args, key, Value::as_bool, "true or false")? == Some(true))
}

fn list_arg<'a>(args: &'a Value, key: &str) -> Result<Option<&'a Vec<Value>>, String> {
    optional(args, key, Value::as_array, "an array")
}

fn author_arg(args: &Value) -> Result<String, String> {
    Ok(text_arg(args, "author")?.filter(|author| !author.trim().is_empty()).unwrap_or(DEFAULT_AUTHOR).to_string())
}

/// The person's home folder.
fn home() -> Option<PathBuf> {
    env_path("HOME").or_else(|| env_path("USERPROFILE"))
}

/// `raw` with a leading `~/` read as the home folder, as files and folders both take it.
fn home_path(raw: &str) -> PathBuf {
    match (raw.strip_prefix("~/"), home()) {
        (Some(rest), Some(home)) => home.join(rest),
        // Without a home folder a path in it is refused as not absolute.
        _ => PathBuf::from(raw),
    }
}

/// An absolute path to a markdown file. Folio only works on those, and the tools write beside them.
fn path_value(raw: &str) -> Result<PathBuf, String> {
    let path = home_path(raw);
    if !path.is_absolute() {
        return Err(format!("give an absolute path, not {raw}"));
    }
    let extension = path.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase);
    if !matches!(extension.as_deref(), Some("md" | "markdown" | "mdown" | "mkd")) {
        return Err(format!("{raw} is not a markdown file (.md, .markdown, .mdown or .mkd)"));
    }
    Ok(path)
}

fn file_arg(args: &Value) -> Result<PathBuf, String> {
    path_value(string_arg(args, "file")?)
}

/// The markdown files in `files`, none when it is left out.
fn files_arg(args: &Value) -> Result<Vec<PathBuf>, String> {
    let files = list_arg(args, "files")?.map_or(&[][..], Vec::as_slice);
    files.iter().map(|f| path_value(f.as_str().ok_or("`files` must hold strings")?)).collect()
}

/// The markdown files in `files`, which the tool needs.
fn required_files_arg(args: &Value) -> Result<Vec<PathBuf>, String> {
    list_arg(args, "files")?.ok_or("`files` is required (an array of paths)")?;
    files_arg(args)
}

fn folders_arg(args: &Value) -> Result<Vec<PathBuf>, String> {
    let folders = list_arg(args, "folders")?.map_or(&[][..], Vec::as_slice);
    folders
        .iter()
        .map(|f| {
            let raw = f.as_str().ok_or("`folders` must hold strings")?;
            let path = home_path(raw);
            if !path.is_absolute() {
                return Err(format!("give an absolute path, not {raw}"));
            }
            if !path.is_dir() {
                return Err(format!("{raw} is not a folder"));
            }
            Ok(path)
        })
        .collect()
}

fn read(file: &Path) -> Result<String, String> {
    file::read(file).map_err(|e| e.to_string())
}

fn load_sidecar(folio: &Path) -> Result<Sidecar, String> {
    Sidecar::load_or_empty(folio).map_err(|e| e.to_string())
}

fn annotation_json(annotation: &Annotation) -> Value {
    serde_json::to_value(annotation).expect("an annotation is JSON")
}

fn text_list(paths: &[PathBuf]) -> Vec<String> {
    paths.iter().map(|p| p.to_string_lossy().into_owned()).collect()
}

// MARK: file tools

fn render(args: &Value) -> Result<Value, String> {
    Ok(Value::String(render_plain_text(&read(&file_arg(args)?)?)))
}

fn list_annotations(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let content = read(&file)?;
    let folio = crate::location::folio_path(&file);
    let all = flag_arg(args, "include_resolved")?;
    let annotations: Vec<Value> = load_sidecar(&folio)?
        .annotations
        .iter()
        .filter(|a| all || !a.resolved)
        .map(|a| {
            let mut value = annotation_json(a);
            if !a.resolved {
                let place = a.anchor(&content);
                value["anchored"] = json!(place.is_some());
                value["ambiguous"] = json!(place.is_some_and(|place| !place.unique));
            }
            value
        })
        .collect();
    Ok(json!({ "sidecar": folio, "annotations": annotations }))
}

fn annotations_since(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let since = text_arg(args, "since")?.filter(|s| !s.is_empty());
    let exclude_author = text_arg(args, "exclude_author")?.filter(|s| !s.is_empty());
    let report = commands::changes::find(&file, since, exclude_author).map_err(|e| e.to_string())?;
    Ok(json!({ "sidecar": crate::location::folio_path(&file), "cursor": report.cursor, "changes": report.changes }))
}

fn annotate(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let items = list_arg(args, "annotations")?
        .filter(|items| !items.is_empty())
        .ok_or("`annotations` is required (a list with at least one annotation)")?;
    let author = author_arg(args)?;
    let content = read(&file)?;
    let folio = crate::location::folio_path(&file);
    let mut sidecar = load_sidecar(&folio)?;

    let mut added = Vec::new();
    let mut problems = Vec::new();
    for (i, item) in items.iter().enumerate() {
        match add_annotation(&mut sidecar, item, &author, &content) {
            Ok(annotation) => added.push(json!({ "id": annotation.id, "kind": annotation.kind })),
            Err(problem) => problems.push(format!("annotations[{i}]: {problem}")),
        }
    }
    // The sidecar is only changed in memory so far, so none of them is there when one is wrong.
    if !problems.is_empty() {
        return Err(format!("nothing was written.\n{}", problems.join("\n")));
    }
    sidecar.save(&folio).map_err(|e| e.to_string())?;
    Ok(json!({ "sidecar": folio, "added": added }))
}

/// Adds the annotation `item` describes to `sidecar`. It is an error when it does not anchor in
/// `content`, or fits more than one place there.
fn add_annotation<'a>(sidecar: &'a mut Sidecar, item: &Value, author: &str, content: &str) -> Result<&'a Annotation, String> {
    let text = |key| Ok::<_, String>(text_arg(item, key)?.map(str::to_string));
    let new = NewAnnotation {
        kind: parse_kind(string_arg(item, "kind")?).map_err(|e| e.to_string())?,
        source: AnnotationSource::Agent,
        author: author.to_string(),
        context_before: string_arg(item, "context_before")?.to_string(),
        target: text("target")?,
        replacement: text("replacement")?,
        comment: text("comment")?,
    };
    validate(&new).map_err(|e| e.to_string().replace("--", ""))?;
    let annotation = sidecar.add(new);
    match annotation.anchor(content) {
        None => Err("does not anchor: `context_before` + `target` is not in the document's text. \
                     Copy both from `render`, without markdown syntax"
            .to_string()),
        Some(place) if !place.unique => Err(format!("ambiguous: {MORE_CONTEXT}")),
        Some(_) => Ok(annotation),
    }
}

fn reply(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let folio = crate::location::folio_path(&file);
    if !folio.exists() {
        return Err(format!("{} has no annotations yet", file.display()));
    }
    let edit = Edit::Reply {
        id: string_arg(args, "id")?.to_string(),
        body: string_arg(args, "body")?.to_string(),
        author: author_arg(args)?,
        source: AnnotationSource::Agent,
    };
    // Applied to what is on disk now, so the person's own changes in the app are kept.
    let edited = edit::apply(load_sidecar(&folio)?, edit)?;
    edited.sidecar.save(&folio).map_err(|e| e.to_string())?;
    Ok(json!({ "reply_id": edited.id }))
}

fn verify(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let content = read(&file)?;
    let folio = crate::location::folio_path(&file);
    let sidecar = load_sidecar(&folio)?;
    let ids = |found: Vec<&Annotation>| found.iter().map(|a| a.id.clone()).collect::<Vec<_>>();
    let (unanchored, ambiguous) = (ids(sidecar.unanchored(&content)), ids(sidecar.ambiguous(&content)));
    Ok(json!({
        "valid": unanchored.is_empty() && ambiguous.is_empty(), "pending": sidecar.pending().count(),
        "unanchored": unanchored, "ambiguous": ambiguous, "sidecar": folio,
    }))
}

// MARK: sets

fn set_list(args: &Value) -> Result<Value, String> {
    match text_arg(args, "name")? {
        None => Ok(json!({ "sets": set::list_names().map_err(|e| e.to_string())? })),
        Some(name) => {
            let loaded = set::load(name).map_err(|e| e.to_string())?;
            let files: Vec<Value> = loaded
                .files
                .iter()
                .map(|entry| {
                    let described = set::describe(entry);
                    json!({ "path": entry.path, "name": described.name, "group": described.group, "sidecar": described.folio_path })
                })
                .collect();
            let folders: Vec<Value> =
                loaded.folders.iter().map(|folder| json!({ "path": folder.path, "files": set::folder_files(folder).len() })).collect();
            Ok(json!({ "name": name, "files": files, "folders": folders }))
        }
    }
}

fn set_add(args: &Value) -> Result<Value, String> {
    let name = string_arg(args, "name")?;
    let folders = folders_arg(args)?;
    let files = if folders.is_empty() { required_files_arg(args)? } else { files_arg(args)? };
    let mut result = json!({});
    if !files.is_empty() {
        let outcome = set::add_files(name, &files, None).map_err(|e| e.to_string())?;
        result["added"] = json!(text_list(&outcome.added));
        result["already_in_set"] = json!(text_list(&outcome.already));
    }
    if !folders.is_empty() {
        let outcome = set::add_folders(name, &folders).map_err(|e| e.to_string())?;
        result["folders_added"] = json!(text_list(&outcome.added));
        result["folders_already_in_set"] = json!(text_list(&outcome.already));
    }
    Ok(result)
}

fn set_remove(args: &Value) -> Result<Value, String> {
    let removed = set::remove_files(string_arg(args, "name")?, &required_files_arg(args)?).map_err(|e| e.to_string())?;
    Ok(json!({ "removed": text_list(&removed) }))
}

// MARK: open items, links

fn items(args: &Value) -> Result<Value, String> {
    let named = files_arg(args)?;
    let set_name = text_arg(args, "set")?;
    if named.is_empty() && set_name.is_none() {
        return Err("give a `set`, or `files`".to_string());
    }
    let found = commands::items::find(&named, set_name, text_arg(args, "tag")?).map_err(|e| e.to_string())?;
    Ok(json!({ "items": found }))
}

fn refs(args: &Value) -> Result<Value, String> {
    let set_name = string_arg(args, "set")?;
    if flag_arg(args, "dead")? {
        let dead = commands::refs::find_dead(set_name).map_err(|e| e.to_string())?;
        return Ok(json!({ "dead": dead }));
    }
    let file = file_arg(args)?;
    let found = commands::refs::find(&file, set_name).map_err(|e| e.to_string())?;
    Ok(json!({ "references": found }))
}

fn relink(args: &Value) -> Result<Value, String> {
    let run = if flag_arg(args, "dry_run")? { Run::Dry } else { Run::Write };
    let changed = commands::refs::repair(string_arg(args, "set")?, run).map_err(|e| e.to_string())?;
    Ok(json!({ "dry_run": run == Run::Dry, "relinked": changed }))
}

fn link(args: &Value) -> Result<Value, String> {
    let file = file_arg(args)?;
    let target = commands::link::target(text_arg(args, "id")?, text_arg(args, "passage")?, text_arg(args, "before")?);
    let form = if flag_arg(args, "markdown")? { Form::Markdown } else { Form::Address };
    let link = target.and_then(|target| commands::link::build(&file, &target, form)).map_err(|e| e.to_string())?;
    Ok(Value::String(link))
}

fn open(args: &Value) -> Result<Value, String> {
    let subject = match (text_arg(args, "set")?, text_arg(args, "file")?) {
        (Some(name), _) => Subject::Set(name.to_string()),
        (None, Some(raw)) => Subject::File(path_value(raw)?),
        (None, None) => return Err("give a `file` or a `set`".to_string()),
    };
    commands::open::run(&subject).map_err(|e| e.to_string())?;
    Ok(Value::String("Opened in Folio.".to_string()))
}

// MARK: what the person is looking at

fn ask(app: &dyn App, op: &str, args: Value) -> Result<Value, String> {
    app.ask(op, args).map_err(|e| e.to_string())
}

/// The windows the app reports, the front one marked `"front": true`.
fn windows(app: &dyn App) -> Result<Vec<Value>, String> {
    let state = ask(app, "state", json!({}))?;
    state.get("windows").and_then(Value::as_array).cloned().ok_or_else(|| "Folio did not say which windows it has.".to_string())
}

/// The field `key` that the app gives for every window.
fn window_text<'a>(window: &'a Value, key: &str) -> Result<&'a str, String> {
    window[key].as_str().ok_or_else(|| format!("Folio did not say the `{key}` of its front window."))
}

fn front_window(app: &dyn App) -> Result<Value, String> {
    windows(app)?.into_iter().find(|w| w["front"] == true).ok_or_else(|| "No document is open in Folio.".to_string())
}

fn current_document(app: &dyn App) -> Result<Value, String> {
    let windows = windows(app)?;
    if windows.is_empty() {
        return Err("No document is open in Folio.".to_string());
    }
    Ok(json!({ "windows": windows }))
}

fn focused_annotation(app: &dyn App) -> Result<Value, String> {
    let window = front_window(app)?;
    let file = window_text(&window, "file")?;
    let Some(id) = window.get("focused").and_then(Value::as_str) else {
        return Ok(Value::String(format!("No annotation is focused in {file}.")));
    };
    let folio = Path::new(window_text(&window, "sidecar")?);
    let found = load_sidecar(folio)?.annotations.into_iter().find(|a| a.id == id);
    match found {
        Some(annotation) => Ok(json!({ "file": file, "annotation": annotation })),
        None => Err(format!("annotation {id} is no longer in {}", folio.display())),
    }
}

fn current_selection(app: &dyn App) -> Result<Value, String> {
    let window = front_window(app)?;
    let file = window_text(&window, "file")?;
    let Some(selection) = window.get("selection").filter(|s| s.is_object()) else {
        return Ok(Value::String(format!("No text is selected in {file}.")));
    };
    let mut selection = selection.clone();
    let place = match (selection["text"].as_str(), selection["context_before"].as_str()) {
        (Some(text), Some(before)) if selection["truncated"] != true => anchor_raw_chars(&read(Path::new(file))?, before, Some(text)),
        _ => None,
    };
    selection["anchored"] = json!(place.is_some());
    selection["ambiguous"] = json!(place.is_some_and(|place| !place.unique));
    Ok(json!({ "file": file, "sidecar": window["sidecar"], "selection": selection }))
}

fn reveal(args: &Value, app: &dyn App) -> Result<Value, String> {
    let file = file_arg(args)?;
    let mut request = json!({ "file": file });
    if let Some(id) = text_arg(args, "id")? {
        request["id"] = json!(id);
    }
    ask(app, "reveal", request)?;
    Ok(Value::String("Shown in Folio.".to_string()))
}

// MARK: connecting Claude desktop and Codex

/// A tool whose config Folio can write itself (the Add for Me button in the app's Settings ▸ Agents).
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Client {
    /// Claude desktop.
    ClaudeDesktop,
    /// Codex, the CLI and the app.
    Codex,
}

impl Client {
    /// As the app names it to `folio_mcp_connect`.
    #[must_use]
    pub fn from_id(id: &str) -> Option<Client> {
        match id {
            "claude" => Some(Client::ClaudeDesktop),
            "codex" => Some(Client::Codex),
            _ => None,
        }
    }

    /// What the app calls it (`folio_mcp_connect`).
    #[must_use]
    pub fn id(self) -> &'static str {
        match self {
            Client::ClaudeDesktop => "claude",
            Client::Codex => "codex",
        }
    }

    /// The config file it reads its MCP servers from.
    ///
    /// # Errors
    ///
    /// When the home folder is not known.
    pub fn config_path(self) -> anyhow::Result<PathBuf> {
        match self {
            Client::ClaudeDesktop => claude_config_path(),
            Client::Codex => codex_config_path(),
        }
    }

    /// Registers `exe --mcp` as the `folio` MCP server in `config`.
    ///
    /// # Errors
    ///
    /// As [`connect_claude`] and [`connect_codex`].
    pub fn connect(self, exe: &Path, config: &Path) -> anyhow::Result<Connected> {
        match self {
            Client::ClaudeDesktop => connect_claude(exe, config),
            Client::Codex => connect_codex(exe, config),
        }
    }
}

/// Claude desktop's config file.
///
/// # Errors
///
/// When `HOME` is not set.
pub fn claude_config_path() -> anyhow::Result<PathBuf> {
    if let Some(path) = env_path("FOLIO_CLAUDE_CONFIG") {
        return Ok(path);
    }
    #[cfg(windows)]
    if let Some(appdata) = env_path("APPDATA") {
        return Ok(appdata.join("Claude").join("claude_desktop_config.json"));
    }
    let home = env_path("HOME").ok_or_else(|| anyhow::anyhow!("HOME is not set"))?;
    Ok(home.join("Library/Application Support/Claude/claude_desktop_config.json"))
}

/// Codex's config file (the CLI's and the app's): `$CODEX_HOME/config.toml`, by default in `~/.codex`.
///
/// # Errors
///
/// When neither `HOME` nor `USERPROFILE` is set.
pub fn codex_config_path() -> anyhow::Result<PathBuf> {
    if let Some(folder) = env_path("CODEX_HOME") {
        return Ok(folder.join("config.toml"));
    }
    let home = home().ok_or_else(|| anyhow::anyhow!("HOME is not set"))?;
    Ok(home.join(".codex").join("config.toml"))
}

/// What connecting did to a config.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Connected {
    /// `folio` was not there, and is now.
    Added,
    /// `folio` was there with another command, and has this one now.
    Updated,
    /// `folio` was there as it should be.
    Unchanged,
}

impl Connected {
    /// What the app calls it (`folio_mcp_connect`).
    #[must_use]
    pub fn id(self) -> &'static str {
        match self {
            Connected::Added => "added",
            Connected::Updated => "updated",
            Connected::Unchanged => "unchanged",
        }
    }
}

/// Registers `exe --mcp` as the `folio` MCP server in Claude desktop's config, keeping everything
/// else in the file. Claude reads the file at startup, so it has to be restarted after.
///
/// # Errors
///
/// When Claude is not installed, or its config cannot be read, understood or written.
pub fn connect_claude(exe: &Path, config: &Path) -> anyhow::Result<Connected> {
    let text = read_config("Claude", config)?;
    let mut root: Value = if text.trim().is_empty() {
        json!({})
    } else {
        serde_json::from_str(&text)
            .map_err(|e| anyhow::anyhow!("{} is not valid JSON ({e}). Fix or remove it, then try again.", config.display()))?
    };
    let servers = root
        .as_object_mut()
        .ok_or_else(|| anyhow::anyhow!("{} does not hold a JSON object", config.display()))?
        .entry("mcpServers")
        .or_insert_with(|| json!({}))
        .as_object_mut()
        .ok_or_else(|| anyhow::anyhow!("\"mcpServers\" in {} is not an object", config.display()))?;

    let command = json!(exe.to_string_lossy());
    let args = json!(["--mcp"]);
    let outcome = match servers.get("folio") {
        None => Connected::Added,
        Some(entry) if entry["command"] == command && entry["args"] == args => return Ok(Connected::Unchanged),
        Some(_) => Connected::Updated,
    };
    // Other keys of an existing entry (an `env`, say) stay.
    let entry = servers.entry("folio").or_insert_with(|| json!({}));
    if !entry.is_object() {
        *entry = json!({});
    }
    entry["command"] = command;
    entry["args"] = args;

    file::replace(config, &(serde_json::to_string_pretty(&root)? + "\n"))?;
    Ok(outcome)
}

/// Registers `exe --mcp` as the `folio` MCP server in Codex's config (`[mcp_servers.folio]`), keeping
/// everything else in the file, comments and layout included. Codex reads it when it starts.
///
/// # Errors
///
/// When Codex is not installed, or its config cannot be read, understood or written.
#[expect(clippy::missing_panics_doc, reason = "the entry was just made a table")]
pub fn connect_codex(exe: &Path, config: &Path) -> anyhow::Result<Connected> {
    use toml_edit::{value, Array, DocumentMut, Item, Table};

    let text = read_config("Codex", config)?;
    let mut doc: DocumentMut =
        text.parse().map_err(|e| anyhow::anyhow!("{} is not valid TOML ({e}). Fix or remove it, then try again.", config.display()))?;
    let servers = doc.entry("mcp_servers").or_insert_with(|| {
        let mut table = Table::new();
        table.set_implicit(true);
        Item::Table(table)
    });
    let servers = servers.as_table_like_mut().ok_or_else(|| anyhow::anyhow!("\"mcp_servers\" in {} is not a table", config.display()))?;

    let command = exe.to_string_lossy();
    let outcome = match servers.get("folio") {
        None => Connected::Added,
        Some(entry)
            if entry.get("command").and_then(Item::as_str) == Some(&*command)
                && entry
                    .get("args")
                    .and_then(Item::as_array)
                    .is_some_and(|a| a.len() == 1 && a.get(0).and_then(|v| v.as_str()) == Some("--mcp")) =>
        {
            return Ok(Connected::Unchanged)
        }
        Some(_) => Connected::Updated,
    };
    // Other keys of an existing entry (an `env`, say) stay.
    let entry = servers.entry("folio").or_insert(Item::Table(Table::new()));
    if !entry.is_table_like() {
        *entry = Item::Table(Table::new());
    }
    let entry = entry.as_table_like_mut().expect("a table");
    entry.insert("command", value(&*command));
    entry.insert("args", value(Array::from_iter(["--mcp"])));

    file::replace(config, &doc.to_string())?;
    Ok(outcome)
}

/// The text of the config of `app`: empty when there is none yet. One that is there but cannot be read (not UTF-8,
/// no permission) is an error, so it is not written over as if it were empty. Without its folder there is no `app`.
fn read_config(app: &str, config: &Path) -> anyhow::Result<String> {
    if let Some(folder) = config.parent().filter(|folder| !folder.is_dir()) {
        anyhow::bail!("{app} does not seem to be installed: {} does not exist", folder.display());
    }
    match std::fs::read_to_string(config) {
        Ok(text) => Ok(text),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
        Err(e) => anyhow::bail!("cannot read {} ({e}). Fix or remove it, then try again.", config.display()),
    }
}

// MARK: connecting other tools

/// What to run or paste to register `exe --mcp` as the `folio` server in a tool.
#[derive(Debug, PartialEq)]
pub struct Snippet {
    /// The tool it is for.
    pub name: &'static str,
    /// Where it goes.
    pub hint: &'static str,
    /// What to run or paste.
    pub text: String,
    /// Set when Folio can also write it into the tool's config itself.
    pub client: Option<Client>,
}

/// A path as one word of a shell command.
fn shell_word(text: &str) -> String {
    format!("'{}'", text.replace('\'', "'\\''"))
}

/// A string as TOML and JSON both write it: quoted, with quotes, backslashes and control characters escaped.
fn quoted(text: &str) -> String {
    Value::from(text).to_string()
}

/// How to register `exe --mcp` in each tool Folio knows, and in any other.
#[must_use]
pub fn client_snippets(exe: &Path) -> Vec<Snippet> {
    let exe = exe.to_string_lossy();
    let json = json!({ "mcpServers": { "folio": { "command": exe, "args": ["--mcp"] } } });
    vec![
        Snippet {
            name: "Claude Code",
            hint: "Run it in a terminal.",
            text: format!("claude mcp add folio -- {} --mcp\n", shell_word(&exe)),
            client: None,
        },
        Snippet {
            name: "Claude Desktop",
            hint: "Goes in Claude's config, merged into its \"mcpServers\". Restart Claude after.",
            text: format!("{json:#}\n"),
            client: Some(Client::ClaudeDesktop),
        },
        Snippet {
            name: "Codex",
            hint: "Run it in a terminal, or put the lines in Codex's config. Restart Codex after.",
            text: format!(
                "codex mcp add folio -- {word} --mcp\n\n[mcp_servers.folio]\ncommand = {path}\nargs = [\"--mcp\"]\n",
                word = shell_word(&exe),
                path = quoted(&exe)
            ),
            client: Some(Client::Codex),
        },
        Snippet {
            name: "Other tools (JSON)",
            hint: "Cursor (~/.cursor/mcp.json), Gemini CLI, Windsurf and most others take this in their MCP settings.",
            text: format!("{json:#}\n"),
            client: None,
        },
        Snippet {
            name: "Any MCP client",
            hint: "For a tool that asks for a command and its arguments. The server speaks MCP over stdio.",
            text: format!("command:    {exe}\narguments: --mcp\n"),
            client: None,
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{document, temp_dir, ConfigDir};
    use std::io::Cursor;
    use std::sync::Mutex;

    struct NoApp;
    impl App for NoApp {
        fn ask(&self, _op: &str, _args: Value) -> Result<Value, LiveError> {
            Err(LiveError::NotRunning)
        }
    }

    /// An app with canned answers; it remembers what it was asked.
    struct FakeApp {
        windows: Value,
        asked: Mutex<Vec<Question>>,
    }
    #[derive(Debug, PartialEq)]
    struct Question {
        op: String,
        args: Value,
    }
    impl App for FakeApp {
        fn ask(&self, op: &str, args: Value) -> Result<Value, LiveError> {
            self.asked.lock().unwrap().push(Question { op: op.to_string(), args });
            Ok(if op == "state" { json!({ "windows": self.windows }) } else { json!({}) })
        }
    }

    /// An absolute path on this system: `/etc/hosts`, or `C:/etc/hosts` on Windows.
    fn absolute(path: &str) -> String {
        if cfg!(windows) {
            format!("C:{path}")
        } else {
            path.to_string()
        }
    }

    const DOC: &str = "# Title\n\nThe quick **brown** fox jumps over the lazy dog.\n";

    /// Sends the messages and returns the responses.
    fn exchange(app: &dyn App, messages: &[Value]) -> Vec<Value> {
        let input: String = messages.iter().map(ToString::to_string).collect::<Vec<_>>().join("\n");
        let mut output = Vec::new();
        serve(Cursor::new(input), &mut output, app, &|| true).unwrap();
        String::from_utf8(output).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect()
    }

    /// What the tool answers: `Err` when it says that it failed.
    fn tool_call(app: &dyn App, name: &str, args: Value) -> Result<String, String> {
        let mut message = json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": name } });
        message["params"]["arguments"] = args;
        let reply = &exchange(app, &[message])[0];
        let text = reply["result"]["content"][0]["text"].as_str().unwrap().to_string();
        if reply["result"]["isError"] == true {
            Err(text)
        } else {
            Ok(text)
        }
    }

    fn ok(app: &dyn App, name: &str, args: Value) -> Value {
        let text = tool_call(app, name, args).unwrap_or_else(|text| panic!("{name}: {text}"));
        serde_json::from_str(&text).unwrap_or(Value::String(text))
    }

    fn err(app: &dyn App, name: &str, args: Value) -> String {
        tool_call(app, name, args).expect_err(name)
    }

    #[test]
    fn the_handshake_lists_the_tools_and_ignores_notifications() {
        let replies = exchange(
            &NoApp,
            &[
                json!({ "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": { "protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": { "name": "t", "version": "1" } } }),
                json!({ "jsonrpc": "2.0", "method": "notifications/initialized" }),
                json!({ "jsonrpc": "2.0", "id": 2, "method": "ping" }),
                json!({ "jsonrpc": "2.0", "id": 3, "method": "tools/list" }),
                json!({ "jsonrpc": "2.0", "id": 4, "method": "nope" }),
                json!({ "jsonrpc": "2.0", "id": 5, "method": "initialize", "params": { "protocolVersion": "1999-01-01" } }),
            ],
        );
        // The notification got no reply.
        assert_eq!(replies.len(), 5);
        assert_eq!(replies[0]["id"], 1);
        assert_eq!(replies[0]["result"]["protocolVersion"], "2024-11-05");
        assert_eq!(replies[0]["result"]["serverInfo"]["name"], "folio");
        assert!(replies[0]["result"]["capabilities"]["tools"].is_object());
        assert_eq!(replies[1]["result"], json!({}));
        let names: Vec<&str> = replies[2]["result"]["tools"].as_array().unwrap().iter().map(|t| t["name"].as_str().unwrap()).collect();
        assert_eq!(
            names,
            [
                "render",
                "list_annotations",
                "annotations_since",
                "annotate",
                "reply",
                "verify",
                "set_list",
                "set_add",
                "set_remove",
                "items",
                "refs",
                "relink",
                "link",
                "open",
                "current_document",
                "focused_annotation",
                "current_selection",
                "reveal"
            ]
        );
        for tool in replies[2]["result"]["tools"].as_array().unwrap() {
            assert_eq!(tool["inputSchema"]["type"], "object");
            assert!(tool["description"].as_str().unwrap().len() > 20);
        }
        assert_eq!(replies[3]["error"]["code"], -32601);
        // An unknown version gets the newest.
        assert_eq!(replies[4]["result"]["protocolVersion"], PROTOCOL_VERSIONS[0]);
    }

    #[test]
    fn while_access_is_off_every_tool_says_so_and_nothing_is_written() {
        let file = document("off", DOC);
        let call = json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": "annotate", "arguments": {
            "file": file, "annotations": [{ "kind": "comment", "context_before": "", "target": "Title", "comment": "x" }] } } });
        let hello = json!({ "jsonrpc": "2.0", "id": 2, "method": "initialize", "params": {} });
        let mut output = Vec::new();
        serve(Cursor::new(format!("{hello}\n{call}\n")), &mut output, &NoApp, &|| false).unwrap();
        let lines: Vec<Value> = String::from_utf8(output).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        // The client still connects; the tool answers that access is off.
        assert_eq!(lines[0]["result"]["serverInfo"]["name"], "folio");
        assert_eq!(lines[1]["result"]["isError"], true);
        assert!(lines[1]["result"]["content"][0]["text"].as_str().unwrap().contains("Allow MCP Clients"));
        assert!(!crate::location::folio_path(Path::new(&file)).exists());
    }

    #[test]
    fn a_wiki_folder_in_a_set_open_items_links_and_references() {
        let dir = temp_dir("wiki");
        let _config = ConfigDir::set(&dir.join("cfg"));
        std::fs::create_dir_all(dir.join(".git")).unwrap();
        std::fs::create_dir_all(dir.join("wiki")).unwrap();
        let spec = dir.join("spec.md");
        std::fs::write(&spec, "We rotate on every use.\n").unwrap();

        // A folder goes into the set, and set_list says so.
        let wiki = dir.join("wiki");
        let added = ok(&NoApp, "set_add", json!({ "name": "w", "files": [spec], "folders": [wiki] }));
        assert_eq!(added["folders_added"].as_array().unwrap().len(), 1);
        let again = ok(&NoApp, "set_add", json!({ "name": "w", "folders": [wiki] }));
        assert_eq!(again["folders_already_in_set"].as_array().unwrap().len(), 1);
        assert!(err(&NoApp, "set_add", json!({ "name": "w", "folders": [dir.join("nope")] })).contains("is not a folder"));
        assert!(err(&NoApp, "set_add", json!({ "name": "w" })).contains("`files` is required"));

        // A link to a passage, as an agent writes it into a page that also has an open item.
        let passage = ok(&NoApp, "link", json!({ "file": spec, "passage": "rotate on every use" }));
        let passage = passage.as_str().unwrap().to_string();
        assert!(passage.starts_with("folio://passage?"), "{passage}");
        let document = ok(&NoApp, "link", json!({ "file": spec, "markdown": true }));
        assert!(document.as_str().unwrap().starts_with("[spec.md](folio://document?"));
        assert!(err(&NoApp, "link", json!({ "file": spec, "passage": "not in the text" })).contains("is not in"));
        std::fs::write(wiki.join("requirements.md"), format!("# R4\n\n- [ ] [why]({passage}) #investigate\n- [ ] ask #waiting\n")).unwrap();

        let items = ok(&NoApp, "items", json!({ "set": "w" }));
        assert_eq!(items["items"].as_array().unwrap().len(), 2);
        let waiting = ok(&NoApp, "items", json!({ "set": "w", "tag": "waiting" }));
        assert_eq!(waiting["items"][0]["text"], "ask");
        assert!(err(&NoApp, "items", json!({})).contains("give a `set`"));

        let refs = ok(&NoApp, "refs", json!({ "set": "w", "file": spec }));
        assert_eq!(refs["references"][0]["context"], "R4");
        let dead = ok(&NoApp, "refs", json!({ "set": "w", "dead": true }));
        assert!(dead["dead"].is_array());
        assert!(err(&NoApp, "refs", json!({ "set": "w" })).contains("`file` is required"));

        let planned = ok(&NoApp, "relink", json!({ "set": "w", "dry_run": true }));
        assert_eq!((planned["dry_run"].clone(), planned["relinked"].is_array()), (json!(true), true));
    }

    #[test]
    fn access_is_off_until_it_is_turned_on_and_can_be_turned_off_again() {
        let config = temp_dir("allowed-config");
        let _config = ConfigDir::set(&config);
        assert!(!allowed());
        set_allowed(true).unwrap();
        assert!(allowed());
        set_allowed(false).unwrap();
        assert!(!allowed());
        // A file that says nothing about it, or is not JSON, is off.
        std::fs::write(config.join("mcp.json"), "{}").unwrap();
        assert!(!allowed());
        std::fs::write(config.join("mcp.json"), "yes").unwrap();
        assert!(!allowed());
    }

    #[test]
    fn garbage_and_unknown_tools_are_errors_not_crashes() {
        let mut output = Vec::new();
        serve(
            Cursor::new("not json\n\n{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}\n"),
            &mut output,
            &NoApp,
            &|| true,
        )
        .unwrap();
        let lines: Vec<Value> = String::from_utf8(output).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        assert_eq!(lines[0]["error"]["code"], -32700);
        assert_eq!(lines[1]["id"], 7);
        assert_eq!(lines[1]["error"]["code"], -32602);
    }

    #[test]
    fn paths_must_be_absolute_markdown_files() {
        assert!(err(&NoApp, "render", json!({ "file": "doc.md" })).contains("absolute"));
        assert!(err(&NoApp, "render", json!({ "file": absolute("/etc/passwd") })).contains("not a markdown file"));
        assert!(err(&NoApp, "render", json!({})).contains("`file` is required"));
        assert!(err(&NoApp, "render", json!({ "file": absolute("/definitely/not/here.md") })).contains("cannot read"));
    }

    #[test]
    fn an_argument_of_the_wrong_type_is_refused_and_null_is_none() {
        let file = document("types", DOC);
        // Taken as no dry run, this would write.
        assert!(err(&NoApp, "relink", json!({ "set": "x", "dry_run": "yes" })).contains("`dry_run` must be true or false"));
        assert!(err(&NoApp, "list_annotations", json!({ "file": file, "include_resolved": 1 })).contains("`include_resolved` must be"));
        assert!(err(&NoApp, "render", json!({ "file": 7 })).contains("`file` must be a string"));
        let item = json!({ "kind": "comment", "context_before": "The ", "target": 7, "comment": "x" });
        assert!(err(&NoApp, "annotate", json!({ "file": file, "annotations": [item] })).contains("annotations[0]: `target` must be"));
        ok(&NoApp, "list_annotations", json!({ "file": file, "include_resolved": null }));
    }

    #[test]
    fn an_answer_from_the_app_without_what_a_tool_needs_is_an_error() {
        let app = FakeApp { windows: Value::Null, asked: Mutex::default() };
        assert!(err(&app, "current_document", json!({})).contains("did not say which windows"));
        let app = FakeApp { windows: json!([{ "front": true, "focused": "ann_1" }]), asked: Mutex::default() };
        assert!(err(&app, "focused_annotation", json!({})).contains("did not say the `file`"));
    }

    #[test]
    fn render_gives_the_text_annotations_anchor_against() {
        let file = document("render", DOC);
        let text = ok(&NoApp, "render", json!({ "file": file }));
        assert!(text.as_str().unwrap().contains("The quick brown fox"), "{text}");
        assert!(!text.as_str().unwrap().contains("**"));
    }

    #[test]
    fn annotations_since_gives_what_is_new_and_the_filter_is_optional() {
        let file = document("since", DOC);
        // No sidecar yet: nothing, and a cursor to start from.
        let none = ok(&NoApp, "annotations_since", json!({ "file": file }));
        assert_eq!(none["changes"], json!([]));
        assert!(none["cursor"].as_str().unwrap().ends_with('Z'));

        ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "author": "reviewer", "annotations": [
            { "kind": "comment", "context_before": "The quick brown ", "target": "fox", "comment": "why a fox?" }] }),
        );
        let id = ok(&NoApp, "list_annotations", json!({ "file": file }))["annotations"][0]["id"].as_str().unwrap().to_string();
        ok(&NoApp, "reply", json!({ "file": file, "author": "me", "id": id, "body": "because" }));

        let all = ok(&NoApp, "annotations_since", json!({ "file": file }));
        let changes = all["changes"].as_array().unwrap();
        assert_eq!(changes.len(), 2);
        assert_eq!(changes[0]["change"], "new_annotation");
        assert_eq!(changes[0]["text"], "why a fox?");
        assert_eq!(changes[1]["change"], "new_reply");
        assert_eq!(changes[1]["text"], "because");

        let others = ok(&NoApp, "annotations_since", json!({ "file": file, "exclude_author": "reviewer" }));
        assert_eq!(others["changes"].as_array().unwrap().len(), 1);
        assert_eq!(others["changes"][0]["change"], "new_reply");

        // An empty filter is no filter, and a later `since` leaves older changes out.
        assert_eq!(ok(&NoApp, "annotations_since", json!({ "file": file, "exclude_author": "" }))["changes"].as_array().unwrap().len(), 2);
        let later = ok(&NoApp, "annotations_since", json!({ "file": file, "since": "2999-01-01T00:00:00Z" }));
        assert_eq!(later["changes"], json!([]));
    }

    #[test]
    fn annotations_since_refuses_a_file_that_is_not_there() {
        let missing = document("since-missing", DOC).with_file_name("typo.md");
        assert!(err(&NoApp, "annotations_since", json!({ "file": missing })).contains("cannot read"));
    }

    #[test]
    fn annotate_writes_the_sidecar_the_cli_and_app_read() {
        let file = document("annotate", DOC);
        let out = ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [
                { "kind": "replace", "context_before": "The quick brown ", "target": "fox", "replacement": "cat", "comment": "tone" },
                { "kind": "comment", "context_before": "jumps over the lazy ", "target": "dog", "comment": "which dog?" },
            ] }),
        );
        assert_eq!(out["added"].as_array().unwrap().len(), 2);
        let folio = crate::location::folio_path(&file);
        assert_eq!(out["sidecar"], json!(folio));
        let sidecar = Sidecar::load(&folio).unwrap();
        assert_eq!(sidecar.annotations.len(), 2);
        let first = &sidecar.annotations[0];
        assert_eq!((first.author.as_str(), first.source, first.resolved), ("claude", AnnotationSource::Agent, false));
        assert_eq!(first.replacement.as_deref(), Some("cat"));
        assert_ne!(first.id, sidecar.annotations[1].id);
        // The markdown is never touched.
        assert_eq!(std::fs::read_to_string(&file).unwrap(), DOC);

        // A later call adds to the file rather than replacing it.
        ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "author": "reviewer", "annotations": [{ "kind": "highlight", "context_before": "The quick ", "target": "brown" }] }),
        );
        let sidecar = Sidecar::load(&folio).unwrap();
        assert_eq!(sidecar.annotations.len(), 3);
        assert_eq!(sidecar.annotations[2].author, "reviewer");
    }

    #[test]
    fn annotate_writes_nothing_unless_every_annotation_anchors_and_says_which_does_not() {
        let file = document("allornothing", DOC);
        let message = err(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [
                { "kind": "delete", "context_before": "The quick brown ", "target": "fox" },
                { "kind": "delete", "context_before": "nowhere ", "target": "to be found" },
                { "kind": "replace", "context_before": "The ", "target": "quick" },
                { "kind": "bogus", "context_before": "x" },
            ] }),
        );
        assert!(message.contains("nothing was written"), "{message}");
        assert!(!message.contains("annotations[0]"), "{message}");
        assert!(message.contains("annotations[1]: does not anchor"), "{message}");
        assert!(message.contains("annotations[2]") && message.contains("replacement"), "{message}");
        assert!(message.contains("annotations[3]") && message.contains("unknown kind"), "{message}");
        assert!(!crate::location::folio_path(&file).exists());
        assert!(err(&NoApp, "annotate", json!({ "file": file, "annotations": [] })).contains("`annotations` is required"));
    }

    #[test]
    fn list_annotations_hides_resolved_ones_and_flags_those_that_no_longer_anchor() {
        let file = document("list", DOC);
        ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [
            { "kind": "delete", "context_before": "The quick brown ", "target": "fox" },
            { "kind": "delete", "context_before": "jumps over the lazy ", "target": "dog" },
        ] }),
        );
        let empty = ok(&NoApp, "list_annotations", json!({ "file": document("list-empty", DOC) }));
        assert_eq!(empty["annotations"], json!([]));

        // The text changes underneath one of them, and the person rejects the other.
        let folio = crate::location::folio_path(&file);
        let mut sidecar = Sidecar::load(&folio).unwrap();
        let rejected = edit::apply(sidecar.clone(), Edit::Resolve { id: sidecar.annotations[1].id.clone() }).unwrap();
        sidecar = rejected.sidecar;
        sidecar.save(&folio).unwrap();
        std::fs::write(&file, DOC.replace("fox", "cat")).unwrap();

        let listed = ok(&NoApp, "list_annotations", json!({ "file": file }));
        let pending = listed["annotations"].as_array().unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(pending[0]["anchored"], false);
        let all = ok(&NoApp, "list_annotations", json!({ "file": file, "include_resolved": true }));
        assert_eq!(all["annotations"].as_array().unwrap().len(), 2);
        assert!(all["annotations"][1].get("anchored").is_none());

        let checked = ok(&NoApp, "verify", json!({ "file": file }));
        assert_eq!((checked["valid"].clone(), checked["pending"].clone()), (json!(false), json!(1)));
        assert_eq!(checked["unanchored"], json!([pending[0]["id"]]));
        std::fs::write(&file, DOC).unwrap();
        assert_eq!(ok(&NoApp, "verify", json!({ "file": file }))["valid"], true);
    }

    #[test]
    fn text_that_repeats_needs_enough_context_to_tell_the_copies_apart() {
        let file = document("ambiguous", "One: the quick fox.\n");
        let delete =
            |before: &str| json!({ "file": file, "annotations": [{ "kind": "delete", "context_before": before, "target": "quick " }] });
        ok(&NoApp, "annotate", delete("the "));
        // The sentence is copied underneath it.
        std::fs::write(&file, "One: the quick fox.\n\nTwo: the quick fox.\n").unwrap();
        let listed = ok(&NoApp, "list_annotations", json!({ "file": file }))["annotations"][0].clone();
        assert_eq!((&listed["anchored"], &listed["ambiguous"]), (&json!(true), &json!(true)));
        let checked = ok(&NoApp, "verify", json!({ "file": file }));
        assert_eq!((&checked["valid"], &checked["ambiguous"]), (&json!(false), &json!([listed["id"]])));
        assert_eq!(checked["unanchored"], json!([]));

        assert!(err(&NoApp, "annotate", delete("the ")).contains("annotations[0]: ambiguous"));
        ok(&NoApp, "annotate", delete("Two: the "));
    }

    #[test]
    fn a_reply_joins_the_thread_and_keeps_what_else_is_on_disk() {
        let file = document("reply", DOC);
        assert!(err(&NoApp, "reply", json!({ "file": file, "id": "x", "body": "hi" })).contains("no annotations yet"));
        let added = ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [{ "kind": "comment", "context_before": "The quick brown ", "target": "fox", "comment": "why a fox?" }] }),
        );
        let id = added["added"][0]["id"].as_str().unwrap();

        let replied = ok(&NoApp, "reply", json!({ "file": file, "id": id, "body": "Because.", "author": "claude-2" }));
        assert!(replied["reply_id"].as_str().unwrap().starts_with("reply_"));
        let sidecar = Sidecar::load(&crate::location::folio_path(&file)).unwrap();
        let thread = &sidecar.annotations[0].replies;
        assert_eq!(
            (thread[0].body.as_str(), thread[0].author.as_str(), thread[0].source),
            ("Because.", "claude-2", AnnotationSource::Agent)
        );
        assert!(err(&NoApp, "reply", json!({ "file": file, "id": "nope", "body": "x" })).contains("no annotation with id"));
        // An empty reply is refused and leaves the thread alone.
        assert!(err(&NoApp, "reply", json!({ "file": file, "id": id, "body": "  \n" })).contains("`body` is required"));
        assert_eq!(Sidecar::load(&crate::location::folio_path(&file)).unwrap().annotations[0].replies.len(), 1);
    }

    #[test]
    fn sets_are_listed_added_to_and_removed_from() {
        let config = temp_dir("sets-config");
        let _config = ConfigDir::set(&config);
        let (a, b) = (document("set-a", DOC), document("set-b", DOC));

        assert_eq!(ok(&NoApp, "set_list", json!({})), json!({ "sets": [] }));
        let added = ok(&NoApp, "set_add", json!({ "name": "review", "files": [a, b] }));
        assert_eq!(added["added"].as_array().unwrap().len(), 2);
        let again = ok(&NoApp, "set_add", json!({ "name": "review", "files": [a] }));
        assert_eq!(again["already_in_set"].as_array().unwrap().len(), 1);
        assert_eq!(ok(&NoApp, "set_list", json!({})), json!({ "sets": ["review"] }));
        let files = ok(&NoApp, "set_list", json!({ "name": "review" }));
        assert_eq!(files["files"].as_array().unwrap().len(), 2);
        assert_eq!(files["files"][0]["name"], "a.md");
        assert_eq!(ok(&NoApp, "set_remove", json!({ "name": "review", "files": [a] }))["removed"].as_array().unwrap().len(), 1);
        assert_eq!(ok(&NoApp, "set_list", json!({ "name": "review" }))["files"].as_array().unwrap().len(), 1);
        assert!(err(&NoApp, "set_list", json!({ "name": "../evil" })).contains("invalid set name"));
        assert!(err(&NoApp, "set_add", json!({ "name": "review", "files": [absolute("/etc/hosts")] })).contains("not a markdown file"));
    }

    #[test]
    fn a_folder_may_start_with_the_home_folder_as_a_file_may() {
        let home = home().unwrap();
        assert_eq!(folders_arg(&json!({ "folders": ["~/"] })).unwrap(), vec![home.join("")]);
        assert_eq!(path_value("~/doc.md").unwrap(), home.join("doc.md"));
        assert!(folders_arg(&json!({ "folders": ["notes"] })).unwrap_err().contains("absolute"));
    }

    fn window(file: &Path, front: bool, focused: &Value) -> Value {
        json!({
            "front": front,
            "file": file,
            "sidecar": crate::location::folio_path(file),
            "mode": "preview",
            "pending": 1,
            "focused": focused,
        })
    }

    #[test]
    fn the_tools_for_the_running_app_report_what_the_person_is_looking_at() {
        let file = document("live", DOC);
        let added = ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [{ "kind": "comment", "context_before": "The quick brown ", "target": "fox", "comment": "why?" }] }),
        );
        let id = added["added"][0]["id"].clone();
        let other = document("live-other", DOC);

        let app = FakeApp { windows: json!([window(&other, false, &Value::Null), window(&file, true, &id)]), asked: Mutex::default() };
        let current = ok(&app, "current_document", json!({}));
        assert_eq!(current["windows"].as_array().unwrap().len(), 2);
        assert_eq!(current["windows"][1]["front"], true);

        let focused = ok(&app, "focused_annotation", json!({}));
        assert_eq!(focused["annotation"]["id"], id);
        assert_eq!(focused["annotation"]["comment"], "why?");

        // The thread comes with it, so an answer can build on what was said.
        ok(&NoApp, "reply", json!({ "file": file, "id": id, "body": "Because." }));
        assert_eq!(ok(&app, "focused_annotation", json!({}))["annotation"]["replies"][0]["body"], "Because.");

        ok(&app, "reveal", json!({ "file": file, "id": "ann_1" }));
        assert_eq!(
            app.asked.lock().unwrap().last().unwrap(),
            &Question { op: "reveal".to_string(), args: json!({ "file": file, "id": "ann_1" }) }
        );

        // Nothing focused is an answer, not an error.
        let idle = FakeApp { windows: json!([window(&file, true, &Value::Null)]), asked: Mutex::default() };
        assert!(ok(&idle, "focused_annotation", json!({})).as_str().unwrap().starts_with("No annotation is focused"));
        let none = FakeApp { windows: json!([]), asked: Mutex::default() };
        assert!(err(&none, "focused_annotation", json!({})).contains("No document is open"));
    }

    #[test]
    fn current_selection_gives_what_annotate_takes_and_says_when_nothing_is_selected() {
        let file = document("selection", DOC);
        let mut with = window(&file, true, &Value::Null);
        with["selection"] = json!({ "text": "fox", "context_before": "The quick brown ", "length": 3, "truncated": false });
        let app = FakeApp { windows: json!([with]), asked: Mutex::default() };
        let got = ok(&app, "current_selection", json!({}));
        assert_eq!(got["selection"]["text"], "fox");
        assert_eq!(got["selection"]["anchored"], true);
        // What it returns is what `annotate` takes.
        let added = ok(
            &NoApp,
            "annotate",
            json!({ "file": file, "annotations": [{ "kind": "comment", "context_before": got["selection"]["context_before"], "target": got["selection"]["text"], "comment": "x" }] }),
        );
        assert_eq!(added["added"].as_array().unwrap().len(), 1);

        // Across a block boundary the context is rendered text, with no separator between blocks.
        let fenced = document("selection-fenced", "```\nAlice -> Bob\n```\n\nThe last paragraph.\n");
        let rendered = render_plain_text(&read(&fenced).unwrap());
        let at = rendered.find("The last paragraph.").unwrap();
        let mut across = window(&fenced, true, &Value::Null);
        across["selection"] = json!({ "text": "The last paragraph.", "context_before": &rendered[..at], "length": 19, "truncated": false });
        let app = FakeApp { windows: json!([across]), asked: Mutex::default() };
        assert_eq!(ok(&app, "current_selection", json!({}))["selection"]["anchored"], true);

        let mut lost = window(&file, true, &Value::Null);
        lost["selection"] = json!({ "text": "no such words", "context_before": "", "length": 13, "truncated": false });
        let app = FakeApp { windows: json!([lost]), asked: Mutex::default() };
        assert_eq!(ok(&app, "current_selection", json!({}))["selection"]["anchored"], false);

        let idle = FakeApp { windows: json!([window(&file, true, &Value::Null)]), asked: Mutex::default() };
        assert!(ok(&idle, "current_selection", json!({})).as_str().unwrap().starts_with("No text is selected"));
    }

    #[test]
    fn the_app_tools_say_so_when_folio_is_not_running() {
        for name in ["current_document", "focused_annotation", "current_selection"] {
            assert!(err(&NoApp, name, json!({})).contains("Folio is not running"), "{name}");
        }
        assert!(err(&NoApp, "reveal", json!({ "file": absolute("/a.md") })).contains("Folio is not running"));
    }

    #[test]
    fn open_reports_what_it_cannot_do_before_launching_anything() {
        assert!(err(&NoApp, "open", json!({})).contains("give a `file` or a `set`"));
        assert!(err(&NoApp, "open", json!({ "file": "relative.md" })).contains("absolute"));
    }

    #[test]
    fn other_tools_get_snippets_that_quote_the_path() {
        let exe = Path::new("/Users/me/My \"Apps\"/it's/Folio.app/Contents/MacOS/Folio");
        let snippets = client_snippets(exe);
        let names: Vec<_> = snippets.iter().map(|s| s.name).collect();
        assert_eq!(names, ["Claude Code", "Claude Desktop", "Codex", "Other tools (JSON)", "Any MCP client"]);
        let clients: Vec<_> = snippets.iter().map(|s| s.client).collect();
        assert_eq!(clients, [None, Some(Client::ClaudeDesktop), Some(Client::Codex), None, None]);

        assert!(snippets[0].text.starts_with("claude mcp add folio -- '/Users"));
        let json: Value = serde_json::from_str(&snippets[1].text).unwrap();
        assert_eq!(json["mcpServers"]["folio"], json!({ "command": exe, "args": ["--mcp"] }));

        let codex = &snippets[2].text;
        assert!(
            codex.starts_with("codex mcp add folio -- '/Users/me/My \"Apps\"/it'\\''s/Folio.app/Contents/MacOS/Folio' --mcp"),
            "{codex}"
        );
        // The TOML half parses as a basic string holding the same path.
        let command = codex.lines().find_map(|l| l.strip_prefix("command = ")).unwrap();
        assert_eq!(serde_json::from_str::<String>(command).unwrap(), exe.to_string_lossy());
        assert!(codex.contains("[mcp_servers.folio]") && codex.contains("args = [\"--mcp\"]"));

        let json: Value = serde_json::from_str(&snippets[3].text).unwrap();
        assert_eq!(json["mcpServers"]["folio"], json!({ "command": exe, "args": ["--mcp"] }));
        assert!(snippets[4].text.contains(&*exe.to_string_lossy()) && snippets[4].text.contains("--mcp"));
        assert!(snippets.iter().all(|s| !s.hint.is_empty()));
    }

    // MARK: connecting Claude

    #[test]
    fn connecting_creates_the_entry_and_keeps_everything_else() {
        let exe = Path::new("/Applications/Folio.app/Contents/MacOS/Folio");
        let config = temp_dir("connect").join("claude_desktop_config.json");

        assert_eq!(connect_claude(exe, &config).unwrap(), Connected::Added);
        let written: Value = serde_json::from_str(&std::fs::read_to_string(&config).unwrap()).unwrap();
        assert_eq!(written["mcpServers"]["folio"], json!({ "command": exe, "args": ["--mcp"] }));

        // Another server, an unrelated setting, and an `env` on our entry survive; the order is kept.
        std::fs::write(
            &config,
            r#"{ "theme": "dark", "mcpServers": { "other": { "command": "x" }, "folio": { "command": "/old/Folio", "args": ["--mcp"], "env": { "A": "1" } } }, "zeta": 1 }"#,
        )
        .unwrap();
        assert_eq!(connect_claude(exe, &config).unwrap(), Connected::Updated);
        let text = std::fs::read_to_string(&config).unwrap();
        let written: Value = serde_json::from_str(&text).unwrap();
        assert_eq!(written["theme"], "dark");
        assert_eq!(written["mcpServers"]["other"], json!({ "command": "x" }));
        assert_eq!(written["mcpServers"]["folio"], json!({ "command": exe, "args": ["--mcp"], "env": { "A": "1" } }));
        assert!(
            text.find("theme").unwrap() < text.find("mcpServers").unwrap() && text.find("mcpServers").unwrap() < text.find("zeta").unwrap()
        );

        // Doing it again changes nothing.
        let before = std::fs::read_to_string(&config).unwrap();
        assert_eq!(connect_claude(exe, &config).unwrap(), Connected::Unchanged);
        assert_eq!(std::fs::read_to_string(&config).unwrap(), before);
    }

    #[test]
    fn connecting_does_not_overwrite_a_config_it_cannot_read() {
        let exe = Path::new("/Applications/Folio.app/Contents/MacOS/Folio");
        let dir = temp_dir("connect-bad");
        let config = dir.join("claude_desktop_config.json");
        std::fs::write(&config, "{ not json").unwrap();
        let message = connect_claude(exe, &config).unwrap_err().to_string();
        assert!(message.contains("not valid JSON"), "{message}");
        assert_eq!(std::fs::read_to_string(&config).unwrap(), "{ not json");

        std::fs::write(&config, r#"{ "mcpServers": [] }"#).unwrap();
        assert!(connect_claude(exe, &config).unwrap_err().to_string().contains("not an object"));
        std::fs::write(&config, "[]").unwrap();
        assert!(connect_claude(exe, &config).unwrap_err().to_string().contains("JSON object"));

        // A file that is not UTF-8 is not read as empty and written over.
        let latin1 = b"{ \"theme\": \"caf\xe9\" }".to_vec();
        std::fs::write(&config, &latin1).unwrap();
        let message = connect_claude(exe, &config).unwrap_err().to_string();
        assert!(message.contains("cannot read"), "{message}");
        assert_eq!(std::fs::read(&config).unwrap(), latin1);

        // An empty file is as good as none; a missing Claude folder is reported.
        std::fs::write(&config, "").unwrap();
        assert_eq!(connect_claude(exe, &config).unwrap(), Connected::Added);
        let missing = connect_claude(exe, &dir.join("no-such-folder/claude_desktop_config.json")).unwrap_err().to_string();
        assert!(missing.contains("does not seem to be installed"), "{missing}");
    }

    // MARK: connecting Codex

    #[test]
    fn connecting_codex_adds_the_table_and_keeps_everything_else() {
        let exe = Path::new("/Applications/My \"Apps\"/Folio.app/Contents/MacOS/Folio");
        let dir = temp_dir("codex");
        let config = dir.join("config.toml");

        assert_eq!(connect_codex(exe, &config).unwrap(), Connected::Added);
        let written: toml_edit::DocumentMut = std::fs::read_to_string(&config).unwrap().parse().unwrap();
        assert_eq!(written["mcp_servers"]["folio"]["command"].as_str(), Some(&*exe.to_string_lossy()));

        // Comments, other servers, other settings and an `env` on our entry survive.
        std::fs::write(
            &config,
            "# mine\nmodel = \"o3\"\n\n[mcp_servers.other]\ncommand = \"x\"\n\n[mcp_servers.folio]\ncommand = \"/old/Folio\"\nargs = [\"--mcp\"]\nenv = { A = \"1\" }\n",
        )
        .unwrap();
        assert_eq!(connect_codex(exe, &config).unwrap(), Connected::Updated);
        let text = std::fs::read_to_string(&config).unwrap();
        assert!(text.starts_with("# mine\nmodel = \"o3\"\n"), "{text}");
        let written: toml_edit::DocumentMut = text.parse().unwrap();
        assert_eq!(written["mcp_servers"]["other"]["command"].as_str(), Some("x"));
        let folio = &written["mcp_servers"]["folio"];
        assert_eq!(folio["command"].as_str(), Some(&*exe.to_string_lossy()));
        assert_eq!(folio["args"].as_array().unwrap().iter().map(|v| v.as_str()).collect::<Vec<_>>(), [Some("--mcp")]);
        assert_eq!(folio["env"]["A"].as_str(), Some("1"));

        // Doing it again changes nothing.
        assert_eq!(connect_codex(exe, &config).unwrap(), Connected::Unchanged);
        assert_eq!(std::fs::read_to_string(&config).unwrap(), text);
    }

    #[test]
    fn connecting_codex_does_not_overwrite_a_config_it_cannot_read() {
        let exe = Path::new("/Applications/Folio.app/Contents/MacOS/Folio");
        let dir = temp_dir("codex-bad");
        let config = dir.join("config.toml");
        std::fs::write(&config, "[not toml").unwrap();
        let message = connect_codex(exe, &config).unwrap_err().to_string();
        assert!(message.contains("not valid TOML"), "{message}");
        assert_eq!(std::fs::read_to_string(&config).unwrap(), "[not toml");

        // A file that is not UTF-8 is not read as empty and written over.
        let latin1 = b"# caf\xe9\nmodel = \"o3\"\n".to_vec();
        std::fs::write(&config, &latin1).unwrap();
        let message = connect_codex(exe, &config).unwrap_err().to_string();
        assert!(message.contains("cannot read"), "{message}");
        assert_eq!(std::fs::read(&config).unwrap(), latin1);

        std::fs::write(&config, "mcp_servers = 1\n").unwrap();
        assert!(connect_codex(exe, &config).unwrap_err().to_string().contains("not a table"));

        let missing = connect_codex(exe, &dir.join("no-such-folder/config.toml")).unwrap_err().to_string();
        assert!(missing.contains("does not seem to be installed"), "{missing}");
        assert_eq!(Client::from_id(Client::Codex.id()), Some(Client::Codex));
        assert_eq!(Client::from_id("chatgpt"), None);
    }
}
