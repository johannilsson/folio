//! Which module of the crate may use which: the arrows of the diagram in `docs/architecture/overview.md`.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

const ENGINE: &[&str] = &["accept", "changes", "edit", "file", "location", "sidecar"];

/// What the engine does not do: launch processes, or read settings from the environment.
const OUTSIDE: &[&str] = &["Command::new", "env::var"];

/// What a module outside the engine may use besides the engine.
fn allowed(module: &str) -> &'static [&'static str] {
    match module {
        "commands" => &["set", "wiki"],
        "ffi" => &["live", "mcp", "set", "skill", "wiki"],
        "live" | "skill" => &["set"],
        "mcp" => &["commands", "live", "set"],
        "set" => &["wiki"],
        _ => &[],
    }
}

/// The Rust files in `folder` and the folders in it.
fn rust_files(folder: &Path) -> Vec<PathBuf> {
    let entries = std::fs::read_dir(folder).unwrap().map(|entry| entry.unwrap().path());
    entries
        .flat_map(|path| if path.is_dir() { rust_files(&path) } else { vec![path] })
        .filter(|path| path.extension().is_some_and(|extension| extension == "rs"))
        .collect()
}

/// `source` without its unit tests and comments.
fn code(source: &str) -> String {
    let code = source.split("\nmod tests {").next().unwrap_or(source);
    code.lines().filter(|line| !line.trim_start().starts_with("//")).collect::<Vec<_>>().join("\n")
}

/// The names a path goes on with: one, or each of a `{…}` list.
fn next_names(rest: &str) -> Vec<&str> {
    let mut starts = vec![rest];
    if let Some(list) = rest.strip_prefix('{') {
        starts = vec![list];
        let mut depth = 0;
        for (at, c) in list.char_indices() {
            match c {
                '{' => depth += 1,
                '}' if depth == 0 => break,
                '}' => depth -= 1,
                ',' if depth == 0 => starts.push(&list[at + 1..]),
                _ => {}
            }
        }
    }
    let is_end = |c: char| !c.is_alphanumeric() && c != '_';
    starts.iter().map(|start| start.trim_start().split(is_end).next().unwrap_or_default()).collect()
}

/// Which of `modules` the code names, after `crate::` or `super::`.
fn used_modules<'a>(code: &'a str, modules: &BTreeSet<String>) -> BTreeSet<&'a str> {
    ["crate::", "super::"]
        .iter()
        .flat_map(|root| code.split(root).skip(1))
        .flat_map(next_names)
        .filter(|name| modules.contains(*name))
        .collect()
}

/// The module at the top of `src` that `path` belongs to.
fn module_of(path: &Path, src: &Path) -> String {
    let relative = path.strip_prefix(src).unwrap().with_extension("");
    relative.iter().next().unwrap().to_str().unwrap().to_owned()
}

#[test]
fn modules_use_only_what_is_below_them() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let files = rust_files(&src);
    let modules: BTreeSet<String> = files.iter().map(|path| module_of(path, &src)).collect();
    let mut wrong = Vec::new();
    for path in files {
        let module = module_of(&path, &src);
        if ["lib", "main", "testing"].contains(&module.as_str()) {
            continue;
        }
        let in_engine = ENGINE.contains(&module.as_str());
        let code = code(&std::fs::read_to_string(&path).unwrap().replace("\r\n", "\n"));
        for used in used_modules(&code, &modules) {
            if used != module && !ENGINE.contains(&used) && (in_engine || !allowed(&module).contains(&used)) {
                wrong.push(format!("{} uses {used}", path.display()));
            }
        }
        for call in OUTSIDE.iter().filter(|call| in_engine && code.contains(**call)) {
            wrong.push(format!("{} is in the engine and uses {call}", path.display()));
        }
    }
    assert!(wrong.is_empty(), "see docs/architecture/overview.md#rust-src:\n{}", wrong.join("\n"));
}

#[test]
fn used_modules_are_read_from_code_only() {
    let source = "use crate::file;\n// crate::mcp\nfn f() { super::set::load(crate::wiki::X) }\nmod tests { use crate::live; }";
    let modules = ["file", "live", "mcp", "set", "wiki"].map(String::from).into();
    assert_eq!(used_modules(&code(source), &modules), BTreeSet::from(["file", "set", "wiki"]));
}

#[test]
fn a_list_names_each_of_its_modules() {
    let source = "use crate::{\n    file::{read, live},\n    set as sets,\n    Error,\n};\nuse std::mcp;";
    let modules = ["file", "live", "mcp", "set"].map(String::from).into();
    assert_eq!(used_modules(source, &modules), BTreeSet::from(["file", "set"]));
}
