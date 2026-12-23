//! Which module of the crate may use which: the arrows of the diagram in `docs/architecture/overview.md`.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};

const ENGINE: &[&str] = &["accept", "changes", "edit", "file", "location", "sidecar"];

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

/// The modules named after `crate::` in `source`, its unit tests and comments left out.
fn used_modules(source: &str) -> BTreeSet<&str> {
    let code = source.split("\nmod tests {").next().unwrap_or(source);
    code.lines()
        .filter(|line| !line.trim_start().starts_with("//"))
        .flat_map(|line| line.split("crate::").skip(1))
        .map(|rest| rest.split(|c: char| !c.is_alphanumeric() && c != '_').next().unwrap_or_default())
        .collect()
}

#[test]
fn modules_use_only_what_is_below_them() {
    let src = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
    let mut wrong = Vec::new();
    for path in rust_files(&src) {
        let relative = path.strip_prefix(&src).unwrap().with_extension("");
        let module = relative.iter().next().unwrap().to_str().unwrap();
        if ["lib", "main", "testing"].contains(&module) {
            continue;
        }
        let source = std::fs::read_to_string(&path).unwrap().replace("\r\n", "\n");
        for used in used_modules(&source) {
            if used != module && !ENGINE.contains(&used) && (ENGINE.contains(&module) || !allowed(module).contains(&used)) {
                wrong.push(format!("{} uses {used:?}", relative.display()));
            }
        }
    }
    assert!(wrong.is_empty(), "see docs/architecture/overview.md#rust-src:\n{}", wrong.join("\n"));
}

#[test]
fn used_modules_are_read_from_code_only() {
    let source =
        "use crate::file;\n// crate::mcp\nfn f() { crate::set::load(crate::wiki::X) }\n#[cfg(test)]\nmod tests { use crate::testing; }";
    assert_eq!(used_modules(source), BTreeSet::from(["file", "set", "wiki"]));
}
