#ifndef FOLIO_H
#define FOLIO_H

#include <stdbool.h>
#include <stddef.h>

/* All functions return a heap string owned by the caller: free it with folio_free.
   Failures are reported as a JSON object {"error": "..."}. */

/* Same items/response JSON as POST /api/anchor (raw=false) and /api/anchor-raw (raw=true).
   doc is the markdown when raw, else the preview's rendered text. char_from/char_to are UTF-16 offsets into doc.
   ambiguous: the item fits more than one place, and these are of the first. */
char *folio_anchor(const char *doc, const char *items_json, bool raw);

/* The words a selection of the markdown (from..to, UTF-16 offsets) is anchored by, as rendered text:
   {"target", "context_before"} (no target for a point, from = to), or {} when none of the selection is rendered text. */
char *folio_rendered_selection(const char *doc, size_t from, size_t to);

/* {"doc": <patched markdown or null>, "sidecar": <sidecar JSON as the CLI writes it>} */
char *folio_accept(const char *doc, const char *sidecar_json, const char *id);

/* Applies one editor action to a sidecar: {"op": "resolve" | "restore" | "add_comment" | "remove" |
   "reply" | "edit_comment", ...} (src/edit.rs).
   {"sidecar": <sidecar JSON as the CLI writes it>, "id": <id of the new annotation or reply, or null>} */
char *folio_edit(const char *sidecar_json, const char *edit_json);

/* {"items": [{"line", "tag", "text", "url"?, "folio"?, "note"?}]}: the task items of the markdown tagged
   #investigate, #waiting or #replied, or the tags a set lists (tags_json: a JSON array of names, or NULL for those). */
char *folio_open_items(const char *doc, const char *tags_json);

/* {"references": [{"line", "context", "label", "url", ...}]}: the folio:// links of the markdown, none in a
   fenced block of code (src/wiki.rs, as `folio refs` finds them). */
char *folio_references(const char *doc);

/* {"link": {"kind", "id"?, "text"?, "before"?, "repo"?, "branch"?, "path"?, "file"?}} for a folio:// link
   (the fields a reference carries), or {"link": null} when url is not one (src/wiki.rs, FolioLink::parse). */
char *folio_parse_link(const char *url);

/* {"doc": <the markdown with the task item on line (1-based) ticked>}, or an error when that line is not one. */
char *folio_tick_item(const char *doc, size_t line);

/* <git root or file's folder>/.folio/<relative path>.folio, as a plain string. */
char *folio_sidecar_path(const char *file);

/* Sets: the named lists of files kept in ~/.config/folio/sets, shared with `folio set`. */

/* {"names": ["a", "b"]} */
char *folio_set_names(void);

/* {"name", "manifest": <path of the set's JSON file>, "files": [{id, name, group, path, folio_path}]} */
char *folio_set_load(const char *name);

/* The same, without walking the folders the app watches: known_json maps a folder's path to the
   markdown files known to be in it ({"<folder>": ["<file>", ...]}); a folder not in it is walked. */
char *folio_set_load_known(const char *name, const char *known_json);

/* {"files": [...]}: the markdown files under path, found and ordered as a set folder's are. */
char *folio_scan_folder(const char *path);

/* Whether a set's folder lists the file at path (set::listed), or, when is_folder, whether its walk
   reaches the folder at path (set::walked). */
bool folio_set_listed(const char *folder, const char *path, bool is_folder);

/* files_json is an array of paths; root may be NULL. Creates the set if needed.
   {"added": [...], "already": [...]} */
char *folio_set_add(const char *name, const char *files_json, const char *root);

/* {"removed": [...]}; fails for a path that is not in the set. */
char *folio_set_remove(const char *name, const char *files_json);

/* Moves the files of group (a root folder name, as set_load gives it) to place `to` among the set's
   groups; past the end puts them last. {} */
char *folio_set_move_group(const char *name, const char *group, size_t to);

/* Deletes the set's manifest, never the files. {} */
char *folio_set_delete(const char *name);

/* The MCP server and the link between it and the running app (src/mcp.rs, src/live.rs). */

/* Runs the MCP server on stdin and stdout until the client closes them (`Folio --mcp`, started by Claude
   desktop). Returns the exit code. */
int folio_mcp_serve(void);

/* Whether the person lets MCP clients in: off until they turn on Allow MCP Clients, which writes
   <config>/mcp.json. While it is off every tool of the server answers that access is off. */
bool folio_mcp_allowed(void);

/* Lets MCP clients in (on), or shuts them out again. {} or {"error": "..."} */
char *folio_mcp_set_allowed(bool on);

/* Answers one request of the MCP server about the running app: JSON in, JSON out. The result is malloc'ed;
   the library frees it. Called on a thread of the library's. */
typedef char *(*folio_app_handler)(const char *request_json);

/* Starts answering the MCP server on <config>/app.sock. {} or {"error": "..."} (another Folio already answers). */
char *folio_app_listen(folio_app_handler handler);

/* Takes the socket away; the app is quitting. */
void folio_app_stop(void);

/* The ways to register `<exe> --mcp` in each tool: {"snippets": [{"name", "hint", "text"}]}, plus "client"
   (for folio_mcp_connect) and "config" (the file it writes) when Folio can write it itself. */
char *folio_mcp_snippets(const char *exe);

/* Registers `<exe> --mcp` as the "folio" server in a tool's config; `client` is "claude" (Claude desktop)
   or "codex". {"config": <path>, "change": "added" | "updated" | "unchanged"} */
char *folio_mcp_connect(const char *client, const char *exe);

/* Whether the Folio agent skill is installed for the agents found: {"state": "missing" | "outdated" |
   "current", "places": [{"name", "file", "state"}]} */
char *folio_skill_status(void);

/* Installs or updates the skill this build ships; same result as folio_skill_status, after. */
char *folio_skill_install(void);

void folio_free(char *ptr);

#endif
