//! C API for the native macOS shell. Strings in, JSON strings out: Swift does all
//! file IO and calls these for the anchoring and accept logic, so there is one
//! implementation shared with the CLI.

use crate::accept::{apply_ops, compute_ops, mark_accepted};
use crate::location::{detect_root, folio_path_in};
use crate::set;
use crate::wiki;
use crate::sidecar::{anchor_raw_utf16, anchor_text, rendered_selection, Sidecar};
use serde::{Deserialize, Serialize};
use serde_json::json;
use std::collections::HashMap;
use std::ffi::{c_char, CStr, CString};
use std::path::{Path, PathBuf};

#[derive(Deserialize)]
struct AnchorRequestItem {
    id: String,
    context_before: String,
    #[serde(default)]
    target: Option<String>,
}

#[derive(Serialize)]
struct AnchorResultItem {
    id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    char_from: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    char_to: Option<usize>,
}

/// Same response shape as `POST /api/anchor` (and `/api/anchor-raw` when `raw`).
/// `doc` is the markdown when `raw`, else the preview's rendered text.
fn anchor_json(doc: &str, items_json: &str, raw: bool) -> Result<String, String> {
    let items: Vec<AnchorRequestItem> = serde_json::from_str(items_json).map_err(|e| e.to_string())?;
    let results: Vec<AnchorResultItem> = items
        .iter()
        .map(|item| {
            let found = if raw {
                anchor_raw_utf16(doc, &item.context_before, item.target.as_deref())
            } else {
                anchor_text(doc, &item.context_before, item.target.as_deref())
            };
            AnchorResultItem {
                id: item.id.clone(),
                char_from: found.map(|(f, _)| f),
                char_to: found.map(|(_, t)| t),
            }
        })
        .collect();
    serde_json::to_string(&results).map_err(|e| e.to_string())
}

/// Accept one pending annotation, as `POST /api/accept` does. Returns the patched
/// document (null when accepting changes nothing in the markdown) and the sidecar
/// (serialized exactly as `Sidecar::save` writes it).
fn accept_json(doc: &str, sidecar_json: &str, id: &str) -> Result<String, String> {
    let mut sidecar: Sidecar = serde_json::from_str(sidecar_json).map_err(|e| e.to_string())?;
    let idx = sidecar
        .annotations
        .iter()
        .position(|a| a.id == id && !a.resolved)
        .ok_or("no pending annotation with that id")?;
    let ops = compute_ops(doc, &sidecar, &[idx])?;
    let new_doc = if ops.is_empty() {
        None
    } else {
        Some(apply_ops(doc, ops))
    };
    mark_accepted(&mut sidecar, &[idx]);
    let sidecar_out = serde_json::to_string_pretty(&sidecar).map_err(|e| e.to_string())?;
    Ok(json!({ "doc": new_doc, "sidecar": sidecar_out }).to_string())
}

/// Apply one editor action (see `edit::Edit`) to a sidecar. Returns the new sidecar
/// (serialized exactly as `Sidecar::save` writes it) and the id of what the action created.
fn edit_json(sidecar_json: &str, edit_json: &str) -> Result<String, String> {
    let sidecar: Sidecar = serde_json::from_str(sidecar_json).map_err(|e| e.to_string())?;
    let edit: crate::edit::Edit = serde_json::from_str(edit_json).map_err(|e| e.to_string())?;
    let edited = crate::edit::apply(sidecar, edit)?;
    let sidecar_out = serde_json::to_string_pretty(&edited.sidecar).map_err(|e| e.to_string())?;
    Ok(json!({ "sidecar": sidecar_out, "id": edited.id }).to_string())
}

/// Where the sidecar for `file` lives: `<git root or file's folder>/.folio/<relative path>.folio`.
fn sidecar_path(file: &str) -> String {
    let file = Path::new(file);
    folio_path_in(&detect_root(file), file).to_string_lossy().into_owned()
}

fn paths_from_json(json: &str) -> Result<Vec<PathBuf>, String> {
    let paths: Vec<String> = serde_json::from_str(json).map_err(|e| e.to_string())?;
    Ok(paths.into_iter().map(PathBuf::from).collect())
}

fn path_strings(paths: &[PathBuf]) -> Vec<String> {
    paths.iter().map(|p| p.to_string_lossy().into_owned()).collect()
}

fn set_names_json() -> Result<String, String> {
    let names = set::list_names().map_err(|e| e.to_string())?;
    Ok(json!({ "names": names }).to_string())
}

/// The set's files as the app shows them, plus where its manifest lives (to watch it).
fn set_load_json(name: &str) -> Result<String, String> {
    set_load_known_json(name, None)
}

/// The set, its folders' files walked on disk or, for a folder in `known` (the app watches it and knows what
/// it holds), the files given there.
fn set_load_known_json(name: &str, known: Option<&HashMap<PathBuf, Vec<PathBuf>>>) -> Result<String, String> {
    let manifest = set::set_path(name).map_err(|e| e.to_string())?;
    let loaded = set::load(name).map_err(|e| e.to_string())?;
    let files: Vec<_> = loaded
        .files
        .iter()
        .map(|entry| {
            let described = set::describe(entry);
            json!({
                "id": entry.id,
                "name": described.name,
                "group": described.group,
                "path": entry.path,
                "folio_path": described.folio_path,
                "root": described.root,
                "branch": described.branch,
                "worktree": described.worktree,
            })
        })
        .collect();
    // Each folder's markdown files as they are on disk now: the app loads the set again to
    // follow files added, renamed and removed underneath.
    let folders: Vec<_> = loaded
        .folders
        .iter()
        .map(|folder| {
            let files = match known.and_then(|known| known.get(&folder.path)) {
                Some(paths) => set::described_folder_files(folder, set::known_files(&folder.path, paths)),
                None => set::folder_files(folder),
            };
            let files: Vec<_> = files
                .into_iter()
                .map(|file| {
                    json!({
                        "id": file.id,
                        "name": file.described.name,
                        "group": file.described.group,
                        "path": file.path,
                        "folio_path": file.described.folio_path,
                        "root": file.described.root,
                        "branch": file.described.branch,
                        "worktree": file.described.worktree,
                    })
                })
                .collect();
            json!({
                "id": folder.id,
                "name": folder.path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default(),
                "path": folder.path,
                "files": files,
            })
        })
        .collect();
    Ok(json!({ "name": name, "manifest": manifest, "files": files, "folders": folders, "tags": loaded.open_tags() }).to_string())
}

fn set_add_json(name: &str, files_json: &str, root: Option<&str>) -> Result<String, String> {
    let files = paths_from_json(files_json)?;
    let outcome = set::add_files(name, &files, root.map(Path::new)).map_err(|e| e.to_string())?;
    Ok(json!({ "added": path_strings(&outcome.added), "already": path_strings(&outcome.already) }).to_string())
}

fn set_remove_json(name: &str, files_json: &str) -> Result<String, String> {
    let removed = set::remove_files(name, &paths_from_json(files_json)?).map_err(|e| e.to_string())?;
    Ok(json!({ "removed": path_strings(&removed) }).to_string())
}

fn set_move_group_json(name: &str, group: &str, to: usize) -> Result<String, String> {
    set::move_group(name, group, to).map_err(|e| e.to_string())?;
    Ok("{}".to_string())
}

fn set_delete_json(name: &str) -> Result<String, String> {
    set::delete(name).map_err(|e| e.to_string())?;
    Ok("{}".to_string())
}

/// The open items of a markdown file: `{"items": [{line, tag, text, url?, folio?, note?}]}`. `tags` are the names the set
/// lists.
fn open_items_json(doc: &str, tags: &[String]) -> Result<String, String> {
    Ok(json!({ "items": wiki::open_items_with(doc, tags) }).to_string())
}

/// The `folio://` links of a markdown page: `{"references": [{line, context, label, url, …}]}`, none in a fenced block.
fn references_json(doc: &str) -> Result<String, String> {
    Ok(json!({ "references": wiki::references(doc) }).to_string())
}

/// `{"link": <the link's target, repo, branch, path and file, as in a reference> | null}`.
fn parse_link_json(url: &str) -> Result<String, String> {
    Ok(json!({ "link": wiki::FolioLink::parse(url) }).to_string())
}

/// `{"doc": <markdown with the item on `line` ticked>}`.
fn tick_item_json(doc: &str, line: usize) -> Result<String, String> {
    let ticked = wiki::tick(doc, line).ok_or_else(|| format!("line {line} is not an open task item"))?;
    Ok(json!({ "doc": ticked }).to_string())
}

fn finish(result: Result<String, String>) -> *mut c_char {
    let text = result.unwrap_or_else(|e| json!({ "error": e }).to_string());
    CString::new(text).unwrap_or_default().into_raw()
}

unsafe fn arg<'a>(p: *const c_char) -> Result<&'a str, String> {
    if p.is_null() {
        return Err("null argument".to_string());
    }
    CStr::from_ptr(p).to_str().map_err(|e| e.to_string())
}

/// Returns a JSON array of anchor results, or `{"error": ...}`. Free with `folio_free`.
/// `doc` is the markdown when `raw`, else the preview's rendered text.
///
/// # Safety
/// `doc` and `items_json` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_anchor(doc: *const c_char, items_json: *const c_char, raw: bool) -> *mut c_char {
    finish((|| anchor_json(arg(doc)?, arg(items_json)?, raw))())
}

/// Returns `{"target": ..., "context_before": ...}` for the selection `from..to` (UTF-16
/// offsets) of the markdown `doc`, as rendered text, or `{}` when none of it is rendered
/// text. Free with `folio_free`.
///
/// # Safety
/// `doc` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_rendered_selection(doc: *const c_char, from: usize, to: usize) -> *mut c_char {
    finish((|| {
        let found = rendered_selection(arg(doc)?, from, to);
        Ok(match found {
            Some((target, context_before)) => json!({ "target": target, "context_before": context_before }),
            None => json!({}),
        }
        .to_string())
    })())
}

/// Returns `{"doc": <string|null>, "sidecar": <string>}` or `{"error": ...}`.
/// Free with `folio_free`.
///
/// # Safety
/// All arguments must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_accept(doc: *const c_char, sidecar_json: *const c_char, id: *const c_char) -> *mut c_char {
    finish((|| accept_json(arg(doc)?, arg(sidecar_json)?, arg(id)?))())
}

/// Returns `{"sidecar": <string>, "id": <string|null>}` or `{"error": ...}`. Free with `folio_free`.
///
/// # Safety
/// Both arguments must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_edit(sidecar_json: *const c_char, edit_json_arg: *const c_char) -> *mut c_char {
    finish((|| edit_json(arg(sidecar_json)?, arg(edit_json_arg)?))())
}

/// Returns `{"items": [...]}`, the task items of the markdown `doc` tagged #investigate, #waiting or
/// #replied, or `{"error": ...}`. `tags_json` is an array of the names the set lists; null is the default three. Free with `folio_free`.
///
/// # Safety
/// `doc` must be a valid NUL-terminated UTF-8 string; `tags_json` null or the same.
#[no_mangle]
pub unsafe extern "C" fn folio_open_items(doc: *const c_char, tags_json: *const c_char) -> *mut c_char {
    finish((|| {
        let tags: Vec<String> = if tags_json.is_null() { wiki::TAGS.map(String::from).to_vec() } else { serde_json::from_str(arg(tags_json)?).map_err(|e| e.to_string())? };
        open_items_json(arg(doc)?, &tags)
    })())
}

/// Returns `{"references": [...]}`, the `folio://` links of the markdown `doc` as `folio refs` finds them,
/// or `{"error": ...}`. Free with `folio_free`.
///
/// # Safety
/// `doc` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_references(doc: *const c_char) -> *mut c_char {
    finish((|| references_json(arg(doc)?))())
}

/// Returns `{"link": {...}}`, the `folio://` link `url` as the engine reads it, `{"link": null}` when it
/// is not one, or `{"error": ...}`. Free with `folio_free`.
///
/// # Safety
/// `url` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_parse_link(url: *const c_char) -> *mut c_char {
    finish((|| parse_link_json(arg(url)?))())
}

/// Returns `{"doc": <markdown>}` with the task item on `line` (1-based) ticked, or `{"error": ...}` when
/// that line is not an open task item. Free with `folio_free`.
///
/// # Safety
/// `doc` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_tick_item(doc: *const c_char, line: usize) -> *mut c_char {
    finish((|| tick_item_json(arg(doc)?, line))())
}

/// Returns the sidecar path as a plain string, or `{"error": ...}`. Free with `folio_free`.
///
/// # Safety
/// `file` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_sidecar_path(file: *const c_char) -> *mut c_char {
    finish((|| Ok(sidecar_path(arg(file)?)))())
}

/// Returns `{"names": [...]}` or `{"error": ...}`. Free with `folio_free`.
///
/// # Safety
/// Takes no pointers.
#[no_mangle]
pub unsafe extern "C" fn folio_set_names() -> *mut c_char {
    finish(set_names_json())
}

/// Returns `{"name", "manifest", "files": [{id, name, group, path, folio_path}]}`.
/// Free with `folio_free`.
///
/// # Safety
/// `name` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_set_load(name: *const c_char) -> *mut c_char {
    finish((|| set_load_json(arg(name)?))())
}

/// The set as `folio_set_load` gives it, without walking the folders the app watches: `known_json` maps a
/// folder's path to the markdown files known to be in it (`{"<folder>": ["<file>", …]}`). A folder not in it
/// (one just added to the set) is walked. Free with `folio_free`.
///
/// # Safety
/// `name` and `known_json` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_set_load_known(name: *const c_char, known_json: *const c_char) -> *mut c_char {
    finish((|| {
        let known: HashMap<PathBuf, Vec<PathBuf>> = serde_json::from_str(arg(known_json)?).map_err(|e| e.to_string())?;
        set_load_known_json(arg(name)?, Some(&known))
    })())
}

/// The markdown files under `path`, found as a set folder's are (`set::scan_folder`), in its order:
/// `{"files": [...]}`. Free with `folio_free`.
///
/// # Safety
/// `path` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_scan_folder(path: *const c_char) -> *mut c_char {
    finish((|| Ok(json!({ "files": set::scan_folder(Path::new(arg(path)?)) }).to_string()))())
}

/// Whether a set's `folder` lists the file at `path` (`set::listed`), or, when `is_folder`, whether its walk
/// reaches the folder at `path` (`set::walked`). False for a null or invalid argument.
///
/// # Safety
/// `folder` and `path` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_set_listed(folder: *const c_char, path: *const c_char, is_folder: bool) -> bool {
    let (Ok(folder), Ok(path)) = (arg(folder), arg(path)) else { return false };
    let (folder, path) = (Path::new(folder), Path::new(path));
    if is_folder { set::walked(folder, path) } else { set::listed(folder, path) }
}

/// Adds the files in `files_json` (an array of paths) to the set, creating it if needed.
/// `root` may be null. Returns `{"added": [...], "already": [...]}`. Free with `folio_free`.
///
/// # Safety
/// `name` and `files_json` must be valid NUL-terminated UTF-8 strings; `root` null or the same.
#[no_mangle]
pub unsafe extern "C" fn folio_set_add(name: *const c_char, files_json: *const c_char, root: *const c_char) -> *mut c_char {
    finish((|| {
        let root = if root.is_null() { None } else { Some(arg(root)?) };
        set_add_json(arg(name)?, arg(files_json)?, root)
    })())
}

/// Removes the files in `files_json` from the set. Returns `{"removed": [...]}`.
/// Free with `folio_free`.
///
/// # Safety
/// All arguments must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_set_remove(name: *const c_char, files_json: *const c_char) -> *mut c_char {
    finish((|| set_remove_json(arg(name)?, arg(files_json)?))())
}

/// Moves the files of `group` to place `to` among the set's groups (past the end: last).
/// Returns `{}`. Free with `folio_free`.
///
/// # Safety
/// `name` and `group` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_set_move_group(name: *const c_char, group: *const c_char, to: usize) -> *mut c_char {
    finish((|| set_move_group_json(arg(name)?, arg(group)?, to))())
}

/// Deletes the set (its manifest only, never the files). Returns `{}`. Free with `folio_free`.
///
/// # Safety
/// `name` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_set_delete(name: *const c_char) -> *mut c_char {
    finish((|| set_delete_json(arg(name)?))())
}

/// Runs the MCP server on stdin and stdout until the client closes them (`Folio --mcp`, started
/// by Claude desktop). Returns the exit code.
#[no_mangle]
pub extern "C" fn folio_mcp_serve() -> i32 {
    crate::mcp::serve_stdio()
}

/// Whether the person lets MCP clients in (`mcp::allowed`): off until they turn it on in the app.
#[no_mangle]
pub extern "C" fn folio_mcp_allowed() -> bool {
    crate::mcp::allowed()
}

/// Lets MCP clients in (`on`), or shuts them out again. Returns `{}` or `{"error": ...}`. Free with `folio_free`.
#[no_mangle]
pub extern "C" fn folio_mcp_set_allowed(on: bool) -> *mut c_char {
    finish(crate::mcp::set_allowed(on).map(|()| "{}".to_string()).map_err(|e| e.to_string()))
}

/// Answers one request line from the MCP server, as the app sees it: a JSON string in, a JSON
/// string out, both allocated by the caller of the callback side (Swift) and freed here with
/// `free`. See `live.rs` for the protocol.
pub type AppHandler = extern "C" fn(*const c_char) -> *mut c_char;

extern "C" {
    fn free(ptr: *mut std::ffi::c_void);
}

/// Starts answering the MCP server on the app's socket (`<config>/app.sock`). `handler` is called
/// on a thread of the library's, once per request. Returns `{}` or `{"error": ...}` (another
/// Folio already answers, or the path is too long). Free with `folio_free`.
///
/// # Safety
/// `handler` must be safe to call from any thread, and its result a `malloc`ed NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn folio_app_listen(handler: Option<AppHandler>) -> *mut c_char {
    finish((|| {
        let handler = handler.ok_or("null handler")?;
        let path = crate::live::socket_path().map_err(|e| e.to_string())?;
        crate::live::listen(&path, move |request| {
            let Ok(request) = CString::new(request) else {
                return json!({ "error": "bad request" }).to_string();
            };
            let answer = handler(request.as_ptr());
            if answer.is_null() {
                return json!({ "error": "the app gave no answer" }).to_string();
            }
            let text = CStr::from_ptr(answer).to_string_lossy().into_owned();
            free(answer.cast());
            text
        })
        .map_err(|e| e.to_string())?;
        Ok("{}".to_string())
    })())
}

/// Takes the app's socket away (the app is quitting).
#[no_mangle]
pub extern "C" fn folio_app_stop() {
    crate::live::stop();
}

/// Registers `<exe> --mcp` as the `folio` server in a tool's config; `client` is "claude" (Claude
/// desktop) or "codex". Returns `{"config": <path>, "change": "added" | "updated" | "unchanged"}`.
/// Free with `folio_free`.
///
/// # Safety
/// `client` and `exe` must be valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn folio_mcp_connect(client: *const c_char, exe: *const c_char) -> *mut c_char {
    finish((|| {
        let client = arg(client)?;
        let client = crate::mcp::Client::from_id(client).ok_or_else(|| format!("unknown MCP client {client}"))?;
        let config = client.config_path().map_err(|e| e.to_string())?;
        let change = client.connect(Path::new(arg(exe)?), &config).map_err(|e| e.to_string())?;
        let change = format!("{change:?}").to_lowercase();
        Ok(json!({ "config": config, "change": change }).to_string())
    })())
}

/// The ways to register `<exe> --mcp` in each tool: `{"snippets": [{"name", "hint", "text"}]}`, plus
/// `"client"` (the id for `folio_mcp_connect`) and `"config"` (the file it writes) when Folio can
/// write it itself. Free with `folio_free`.
///
/// # Safety
/// `exe` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn folio_mcp_snippets(exe: *const c_char) -> *mut c_char {
    finish((|| {
        let snippets: Vec<_> = crate::mcp::client_snippets(Path::new(arg(exe)?))
            .into_iter()
            .map(|s| {
                let mut item = json!({ "name": s.name, "hint": s.hint, "text": s.text });
                if let Some(client) = s.client {
                    item["client"] = json!(client.id());
                    item["config"] = json!(client.config_path().ok());
                }
                item
            })
            .collect();
        Ok(json!({ "snippets": snippets }).to_string())
    })())
}

fn skill_json(places: &[crate::skill::Place]) -> String {
    let list: Vec<_> = places
        .iter()
        .map(|p| json!({ "name": p.name, "file": p.file, "state": p.state.id() }))
        .collect();
    json!({ "state": crate::skill::overall(places).id(), "places": list }).to_string()
}

/// Whether the Folio agent skill is installed for the agents found: `{"state": "missing" | "outdated" |
/// "current", "places": [{"name", "file", "state"}]}`. Free with `folio_free`.
#[no_mangle]
pub extern "C" fn folio_skill_status() -> *mut c_char {
    finish((|| {
        let home = crate::skill::home().map_err(|e| e.to_string())?;
        Ok(skill_json(&crate::skill::places(&home)))
    })())
}

/// Installs (or updates) the skill this build ships for the agents found; same result as
/// `folio_skill_status`, after. Free with `folio_free`.
#[no_mangle]
pub extern "C" fn folio_skill_install() -> *mut c_char {
    finish((|| {
        let home = crate::skill::home().map_err(|e| e.to_string())?;
        let places = crate::skill::install(&home).map_err(|e| e.to_string())?;
        Ok(skill_json(&places))
    })())
}

/// Frees a string returned by any `folio_*` function.
///
/// # Safety
/// `ptr` must come from this library and not have been freed already.
#[no_mangle]
pub unsafe extern "C" fn folio_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    const DOC: &str = "# Title\n\nThe quick **brown** fox jumps.\n";

    #[test]
    fn parse_link_gives_the_fields_a_reference_carries() {
        let out: Value = serde_json::from_str(&parse_link_json("folio://passage?repo=r&path=a.md&q=rotate%20it&before=We%20").unwrap()).unwrap();
        assert_eq!(out["link"], serde_json::json!({"kind": "passage", "text": "rotate it", "before": "We ", "repo": "r", "path": "a.md"}));
        let out: Value = serde_json::from_str(&parse_link_json("folio://set/x").unwrap()).unwrap();
        assert!(out["link"].is_null());
    }

    #[test]
    fn anchor_matches_direct_call_in_both_modes() {
        let items = r#"[{"id":"a","context_before":"The quick ","target":"brown"},{"id":"b","context_before":"nothing like this","target":"x"}]"#;
        for raw in [false, true] {
            let out: Vec<Value> = serde_json::from_str(&anchor_json(DOC, items, raw).unwrap()).unwrap();
            let direct = if raw {
                anchor_raw_utf16(DOC, "The quick ", Some("brown"))
            } else {
                anchor_text(DOC, "The quick ", Some("brown"))
            }
            .unwrap();
            assert_eq!(out[0]["char_from"], direct.0);
            assert_eq!(out[0]["char_to"], direct.1);
            assert!(out[1].get("char_from").is_none());
        }
    }

    fn sidecar_with(kind: &str, extra: &str) -> String {
        format!(
            r#"{{"version":1,"annotations":[{{"id":"x1","kind":"{kind}","source":"agent","author":"a","context_before":"The quick **brown** ","created":"2026-01-01T00:00:00Z","resolved":false{extra}}}]}}"#
        )
    }

    #[test]
    fn accept_replace_patches_doc_and_resolves() {
        let sc = sidecar_with("replace", r#","target":"fox","replacement":"dog""#);
        let out: Value = serde_json::from_str(&accept_json(DOC, &sc, "x1").unwrap()).unwrap();
        assert_eq!(out["doc"], "# Title\n\nThe quick **brown** dog jumps.\n");
        let saved: Sidecar = serde_json::from_str(out["sidecar"].as_str().unwrap()).unwrap();
        assert!(saved.annotations[0].resolved);
        assert_eq!(saved.annotations[0].resolved_as, Some(crate::sidecar::ResolvedAs::Accepted));
    }

    #[test]
    fn accept_comment_leaves_doc_alone() {
        let sc = sidecar_with("comment", r#","target":"fox","comment":"hm""#);
        let out: Value = serde_json::from_str(&accept_json(DOC, &sc, "x1").unwrap()).unwrap();
        assert!(out["doc"].is_null());
    }

    #[test]
    fn accept_errors_are_reported() {
        let sc = sidecar_with("replace", r#","target":"fox","replacement":"dog""#);
        assert!(accept_json(DOC, &sc, "missing").unwrap_err().contains("no pending"));
        let unanchored = sc.replace("fox", "wolf");
        assert!(accept_json(DOC, &unanchored, "x1").unwrap_err().contains("anchoring failed"));
    }

    #[test]
    fn edit_returns_the_sidecar_as_save_writes_it_and_the_new_id() {
        let sc = sidecar_with("comment", r#","target":"fox","comment":"hm""#);
        let add = r#"{"op":"add_comment","context_before":"The quick ","target":"brown","comment":"n","author":"me","source":"local"}"#;
        let out: Value = serde_json::from_str(&edit_json(&sc, add).unwrap()).unwrap();
        let saved: Sidecar = serde_json::from_str(out["sidecar"].as_str().unwrap()).unwrap();
        assert_eq!(saved.annotations.len(), 2);
        assert_eq!(out["id"], saved.annotations[1].id.as_str());
        assert_eq!(out["sidecar"].as_str().unwrap(), serde_json::to_string_pretty(&saved).unwrap());
        // An action that creates nothing has a null id; a bad one is an error.
        let resolved: Value = serde_json::from_str(&edit_json(&sc, r#"{"op":"resolve","id":"x1"}"#).unwrap()).unwrap();
        assert!(resolved["id"].is_null());
        assert!(edit_json(&sc, r#"{"op":"resolve","id":"nope"}"#).unwrap_err().contains("no annotation"));
    }

    #[test]
    fn sidecar_path_uses_git_root() {
        let dir = std::env::temp_dir().join(format!("folio-ffi-{}", std::process::id()));
        std::fs::create_dir_all(dir.join(".git")).unwrap();
        std::fs::create_dir_all(dir.join("docs")).unwrap();
        let file = dir.join("docs/a.md");
        assert_eq!(
            sidecar_path(file.to_str().unwrap()),
            dir.join(".folio").join("docs").join("a.md.folio").to_string_lossy()
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn open_items_and_ticking_go_through_the_json_api() {
        let doc = "# Notes\n\n- [ ] Asked about rotation #waiting https://x.test/mr/1\n  - Sam: revoked by the gateway\n";
        let out: Value = serde_json::from_str(&open_items_json(doc, &wiki::TAGS.map(String::from)).unwrap()).unwrap();
        let item = &out["items"][0];
        assert_eq!((item["line"].as_u64(), item["tag"].as_str()), (Some(3), Some("waiting")));
        assert_eq!(item["text"], "Asked about rotation");
        assert_eq!(item["url"], "https://x.test/mr/1");
        assert_eq!(item["note"], "Sam: revoked by the gateway");
        assert!(item.get("folio").is_none());

        let ticked: Value = serde_json::from_str(&tick_item_json(doc, 3).unwrap()).unwrap();
        assert!(ticked["doc"].as_str().unwrap().contains("- [x] Asked about rotation #waiting"));
        assert!(tick_item_json(doc, 1).unwrap_err().contains("not an open task item"));
    }

    #[test]
    fn references_go_through_the_json_api_and_skip_fenced_blocks() {
        let link = "folio://annotation/c3d4?repo=svc&path=docs/t.md";
        let doc = format!("# Threat model\n\nAsked [Priya]({link}).\n\n```\n[shown]({link})\n```\n");
        let out: Value = serde_json::from_str(&references_json(&doc).unwrap()).unwrap();
        let refs = out["references"].as_array().unwrap();
        assert_eq!(refs.len(), 1);
        assert_eq!((refs[0]["line"].as_u64(), refs[0]["context"].as_str()), (Some(3), Some("Threat model")));
        assert_eq!((refs[0]["label"].as_str(), refs[0]["url"].as_str()), (Some("Priya"), Some(link)));
    }

    #[test]
    fn sets_round_trip_through_the_json_api() {
        let _guard = crate::set::TEST_ENV.lock().unwrap_or_else(|e| e.into_inner());
        let tmp = std::env::temp_dir().join(format!("folio-ffi-sets-{}", std::process::id()));
        std::fs::create_dir_all(&tmp).unwrap();
        let tmp = dunce::canonicalize(&tmp).unwrap();
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));

        // Two files in separate "repos".
        let (a, b) = (tmp.join("a/alpha.md"), tmp.join("b/beta.md"));
        for file in [&a, &b] {
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::create_dir_all(file.parent().unwrap().join(".git")).unwrap();
            std::fs::write(file, "# x\n").unwrap();
        }
        let a_json = serde_json::to_string(&[a.to_string_lossy()]).unwrap();
        let both = serde_json::to_string(&[a.to_string_lossy(), b.to_string_lossy()]).unwrap();

        assert_eq!(serde_json::from_str::<Value>(&set_names_json().unwrap()).unwrap()["names"], json!([]));
        let added: Value = serde_json::from_str(&set_add_json("demo", &a_json, None).unwrap()).unwrap();
        assert_eq!(added["added"].as_array().unwrap().len(), 1);
        // Adding again reports the duplicate rather than failing; the new file is added.
        let again: Value = serde_json::from_str(&set_add_json("demo", &both, None).unwrap()).unwrap();
        assert_eq!(again["added"].as_array().unwrap().len(), 1);
        assert_eq!(again["already"].as_array().unwrap().len(), 1);

        let loaded: Value = serde_json::from_str(&set_load_json("demo").unwrap()).unwrap();
        let files = loaded["files"].as_array().unwrap();
        assert_eq!(files.len(), 2);
        assert_eq!(files[0]["name"], "alpha.md");
        assert_eq!(files[0]["group"], "a");
        assert!(std::path::Path::new(files[0]["folio_path"].as_str().unwrap()).ends_with("a/.folio/alpha.md.folio"));
        assert!(std::path::Path::new(loaded["manifest"].as_str().unwrap()).ends_with("cfg/sets/demo.json"));
        assert_eq!(loaded["folders"], json!([]));
        // An empty `.git` folder: the repo is named after the folder, and there is no branch.
        assert_eq!(files[0]["branch"], Value::Null);
        assert_eq!(files[0]["worktree"], false);
        assert!(std::path::Path::new(files[0]["root"].as_str().unwrap()).ends_with("a"));

        // The same file in a checkout and in its worktree: one repo, two roots, each its branch.
        let main = tmp.join("main/payments-svc");
        let linked = tmp.join("main/payments-svc-logout");
        let write = |path: std::path::PathBuf, text: &str| {
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        };
        write(main.join(".git/HEAD"), "ref: refs/heads/main\n");
        write(main.join(".git/config"), "[remote \"origin\"]\n\turl = git@host:team/payments-svc.git\n");
        write(main.join(".git/worktrees/logout/HEAD"), "ref: refs/heads/fix/logout\n");
        write(main.join(".git/worktrees/logout/commondir"), "../..\n");
        write(linked.join(".git"), &format!("gitdir: {}\n", main.join(".git/worktrees/logout").display()));
        let (m, l) = (main.join("docs/t.md"), linked.join("docs/t.md"));
        write(m.clone(), "# t\n");
        write(l.clone(), "# t\n");
        let pair = serde_json::to_string(&[m.to_string_lossy(), l.to_string_lossy()]).unwrap();
        set_add_json("wt", &pair, None).unwrap();
        let wt: Value = serde_json::from_str(&set_load_json("wt").unwrap()).unwrap();
        let wt = wt["files"].as_array().unwrap();
        assert_eq!((wt[0]["group"].as_str(), wt[0]["branch"].as_str(), wt[0]["worktree"].as_bool()), (Some("payments-svc"), Some("main"), Some(false)));
        assert_eq!((wt[1]["group"].as_str(), wt[1]["branch"].as_str(), wt[1]["worktree"].as_bool()), (Some("payments-svc"), Some("fix/logout"), Some(true)));
        assert_eq!(wt[0]["name"], wt[1]["name"]);
        assert_ne!(wt[0]["root"], wt[1]["root"]);
        assert_ne!(wt[0]["folio_path"], wt[1]["folio_path"]);
        set_delete_json("wt").unwrap();

        // A folder's files are listed as they are on disk, each time the set is loaded.
        let wiki = tmp.join("b/wiki");
        std::fs::create_dir_all(&wiki).unwrap();
        std::fs::write(wiki.join("one.md"), "").unwrap();
        crate::set::add_folders("demo", &[wiki.clone()]).unwrap();
        let folder_names = || -> Vec<Value> {
            let loaded: Value = serde_json::from_str(&set_load_json("demo").unwrap()).unwrap();
            let folder = &loaded["folders"][0];
            assert_eq!(folder["name"], "wiki");
            folder["files"].as_array().unwrap().iter().map(|f| f["name"].clone()).collect()
        };
        assert_eq!(folder_names(), vec![json!("one.md")]);
        std::fs::write(wiki.join("two.md"), "").unwrap();
        std::fs::remove_file(wiki.join("one.md")).unwrap();
        assert_eq!(folder_names(), vec![json!("two.md")]);
        let loaded: Value = serde_json::from_str(&set_load_json("demo").unwrap()).unwrap();
        let file = &loaded["folders"][0]["files"][0];
        assert_eq!(file["group"], "wiki");
        // Inside repo b, so its sidecar is under b/.folio, as `folio annotate` would write it.
        assert!(std::path::Path::new(file["folio_path"].as_str().unwrap()).ends_with("b/.folio/wiki/two.md.folio"));
        // A folder the app watches is not walked: its files are the ones it knows of. One it does not, is.
        std::fs::write(wiki.join("three.md"), "").unwrap();
        let known_names = |known: HashMap<PathBuf, Vec<PathBuf>>| -> Vec<Value> {
            let loaded: Value = serde_json::from_str(&set_load_known_json("demo", Some(&known)).unwrap()).unwrap();
            loaded["folders"][0]["files"].as_array().unwrap().iter().map(|f| f["name"].clone()).collect()
        };
        assert_eq!(known_names(HashMap::from([(wiki.clone(), vec![wiki.join("two.md")])])), vec![json!("two.md")]);
        assert_eq!(known_names(HashMap::new()), vec![json!("three.md"), json!("two.md")]);
        crate::set::remove_files("demo", &[wiki]).unwrap();

        let removed: Value = serde_json::from_str(&set_remove_json("demo", &a_json).unwrap()).unwrap();
        assert_eq!(removed["removed"].as_array().unwrap().len(), 1);
        assert!(set_remove_json("demo", &a_json).unwrap_err().contains("not in set"));
        assert_eq!(serde_json::from_str::<Value>(&set_load_json("demo").unwrap()).unwrap()["files"].as_array().unwrap().len(), 1);

        set_delete_json("demo").unwrap();
        assert!(set_load_json("demo").is_err());
        assert!(set_load_json("../evil").is_err());

        std::env::remove_var("FOLIO_CONFIG_DIR");
        std::fs::remove_dir_all(&tmp).ok();
    }

    #[cfg(unix)]
    extern "C" {
        fn strdup(s: *const c_char) -> *mut c_char;
    }

    #[cfg(unix)]
    extern "C" fn pong(request: *const c_char) -> *mut c_char {
        let request = unsafe { CStr::from_ptr(request) }.to_str().unwrap();
        assert!(request.contains("\"op\":\"state\""), "{request}");
        unsafe { strdup(c"{\"ok\":\"pong\"}".as_ptr()) }
    }

    fn take(p: *mut c_char) -> Value {
        let text = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_string();
        unsafe { folio_free(p) };
        serde_json::from_str(&text).unwrap()
    }

    // The app link is a Unix socket (src/live.rs).
    #[cfg(unix)]
    #[test]
    fn the_app_answers_the_mcp_server_through_a_callback() {
        let _guard = crate::set::TEST_ENV.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::path::PathBuf::from(format!("/tmp/folio-ffi-app-{}", std::process::id()));
        std::env::set_var("FOLIO_CONFIG_DIR", &dir);

        assert!(take(unsafe { folio_app_listen(None) }).get("error").is_some());
        assert_eq!(take(unsafe { folio_app_listen(Some(pong)) }), json!({}));
        assert_eq!(crate::live::request("state", json!({})), Ok(json!("pong")));
        assert!(take(unsafe { folio_app_listen(Some(pong)) })["error"].as_str().unwrap().contains("already"));

        folio_app_stop();
        assert_eq!(crate::live::request("state", json!({})), Err(crate::live::LiveError::NotRunning));
        std::env::remove_var("FOLIO_CONFIG_DIR");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn connecting_claude_reports_what_it_changed() {
        let _guard = crate::set::TEST_ENV.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("folio-ffi-claude-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let config = dir.join("claude_desktop_config.json");
        std::env::set_var("FOLIO_CLAUDE_CONFIG", &config);

        let exe = CString::new("/Applications/Folio.app/Contents/MacOS/Folio").unwrap();
        let claude = CString::new("claude").unwrap();
        let first = take(unsafe { folio_mcp_connect(claude.as_ptr(), exe.as_ptr()) });
        assert_eq!((first["change"].as_str(), first["config"].as_str()), (Some("added"), config.to_str()));
        assert_eq!(take(unsafe { folio_mcp_connect(claude.as_ptr(), exe.as_ptr()) })["change"], "unchanged");
        assert!(take(unsafe { folio_mcp_connect(claude.as_ptr(), std::ptr::null()) }).get("error").is_some());
        let chatgpt = CString::new("chatgpt").unwrap();
        assert!(take(unsafe { folio_mcp_connect(chatgpt.as_ptr(), exe.as_ptr()) }).get("error").is_some());

        std::env::remove_var("FOLIO_CLAUDE_CONFIG");
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn extern_wrappers_report_errors() {
        unsafe {
            let doc = CString::new(DOC).unwrap();
            let bad = CString::new("not json").unwrap();
            let p = folio_anchor(doc.as_ptr(), bad.as_ptr(), false);
            let text = CStr::from_ptr(p).to_str().unwrap().to_string();
            folio_free(p);
            assert!(serde_json::from_str::<Value>(&text).unwrap().get("error").is_some());

            let p = folio_sidecar_path(std::ptr::null());
            assert!(CStr::from_ptr(p).to_str().unwrap().contains("error"));
            folio_free(p);
        }
    }
}
