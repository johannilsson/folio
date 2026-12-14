use crate::set;
use crate::wiki::{open_items_with, OpenItem};
use serde::Serialize;
use std::path::PathBuf;

/// An open item and the file it is in.
#[derive(Serialize)]
pub struct Found {
    pub file: PathBuf,
    #[serde(flatten)]
    pub item: OpenItem,
}

/// The files to read: those named, and every markdown file of the set (its folders as they are on disk),
/// each once: a file of the set can also be in one of its folders, and folders can nest.
pub(crate) fn files(files: &[PathBuf], set_name: Option<&str>) -> anyhow::Result<Vec<PathBuf>> {
    let mut all: Vec<PathBuf> = files.to_vec();
    if let Some(name) = set_name {
        let loaded = set::load(name)?;
        all.extend(loaded.files.iter().map(|f| f.path.clone()));
        for folder in &loaded.folders {
            all.extend(set::folder_files(folder).into_iter().map(|f| f.path));
        }
    }
    let mut seen = std::collections::HashSet::new();
    all.retain(|file| seen.insert(dunce::canonicalize(file).unwrap_or_else(|_| file.clone())));
    Ok(all)
}

/// The open items (`#investigate`, `#waiting`, `#replied`) of some files, or of a set. `tag` keeps only
/// the items with that tag (a `#` and case are ignored); one that is not an open tag is refused.
pub fn find(named: &[PathBuf], set_name: Option<&str>, tag: Option<&str>) -> anyhow::Result<Vec<Found>> {
    let mut found = Vec::new();
    let extra = match set_name {
        Some(name) => set::load(name)?.open_tags().into_iter().map(|t| t.name).collect(),
        None => crate::wiki::TAGS.map(String::from).to_vec(),
    };
    let tag = tag.map(|t| t.trim().trim_start_matches('#').to_lowercase());
    if let Some(t) = tag.as_deref().filter(|t| !extra.iter().any(|e| e == t)) {
        anyhow::bail!("unknown tag '{}': use one of {}", t, extra.join(", "));
    }
    for file in files(named, set_name)? {
        let text = std::fs::read_to_string(&file).map_err(|e| anyhow::anyhow!("cannot read {}: {}", file.display(), e))?;
        found.extend(open_items_with(&text, &extra).into_iter().filter(|i| tag.as_deref().is_none_or(|t| i.tag == t)).map(|item| Found { file: file.clone(), item }));
    }
    Ok(found)
}

/// Print the open items of some files, or of a set.
pub fn run(named: &[PathBuf], set_name: Option<&str>, tag: Option<&str>, json: bool) -> anyhow::Result<()> {
    let found = find(named, set_name, tag)?;
    if json {
        println!("{}", serde_json::to_string_pretty(&found)?);
        return Ok(());
    }
    for Found { file, item } in &found {
        println!("{:<11} {}:{}  {}", item.tag, file.display(), item.line, item.text);
        for (label, value) in [("url", &item.url), ("link", &item.folio), ("note", &item.note)] {
            if let Some(value) = value {
                println!("{:<11} {}: {}", "", label, value);
            }
        }
    }
    if found.is_empty() {
        println!("No open items");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_set_is_its_files_and_the_markdown_of_its_folders() {
        let _guard = crate::set::TEST_ENV.lock().unwrap_or_else(|e| e.into_inner());
        let tmp = dunce::canonicalize(std::env::temp_dir()).unwrap().join(format!("folio-items-{}", std::process::id()));
        std::fs::create_dir_all(tmp.join("wiki/research")).unwrap();
        std::fs::write(tmp.join("spec.md"), "- [ ] a #waiting\n").unwrap();
        std::fs::write(tmp.join("wiki/index.md"), "- [ ] b #investigate\n").unwrap();
        std::fs::write(tmp.join("wiki/research/r.md"), "- [ ] c #replied\n").unwrap();
        std::fs::write(tmp.join("wiki/notes.txt"), "- [ ] not markdown #waiting\n").unwrap();
        std::env::set_var("FOLIO_CONFIG_DIR", tmp.join("cfg"));
        set::add_files("s", &[tmp.join("spec.md")], None).unwrap();
        set::add_folders("s", &[tmp.join("wiki")]).unwrap();

        let all = files(&[], Some("s")).unwrap();
        let names: Vec<_> = all.iter().map(|p| p.strip_prefix(&tmp).unwrap().to_string_lossy().replace('\\', "/")).collect();
        assert_eq!(names, ["spec.md", "wiki/index.md", "wiki/research/r.md"]);
        // Files named too, and a set that is not there is an error.
        assert_eq!(files(&[tmp.join("other.md")], None).unwrap().len(), 1);
        assert!(files(&[], Some("nope")).is_err());
        assert!(run(&[tmp.join("missing.md")], None, None, true).is_err());

        // A file of the set that is also in one of its folders, a nested folder, and a file named
        // as well: each is read once, so its items are listed once.
        set::add_files("s", &[tmp.join("wiki/index.md")], None).unwrap();
        set::add_folders("s", &[tmp.join("wiki/research")]).unwrap();
        assert_eq!(files(&[tmp.join("spec.md")], Some("s")).unwrap().len(), 3);
        let tags: Vec<_> = find(&[], Some("s"), None).unwrap().into_iter().map(|f| f.item.tag).collect();
        assert_eq!(tags, ["waiting", "investigate", "replied"]);
        // A tag is matched as `folio set tags` takes one, and one that is not an open tag is refused
        // instead of matching nothing.
        assert_eq!(find(&[], Some("s"), Some("#Waiting")).unwrap().len(), 1);
        assert!(find(&[], Some("s"), Some("nope")).is_err());
        assert!(find(&[tmp.join("spec.md")], None, Some("nope")).is_err());
        std::env::remove_var("FOLIO_CONFIG_DIR");
        std::fs::remove_dir_all(&tmp).ok();
    }
}

