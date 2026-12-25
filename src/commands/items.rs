//! `folio items`: the open items of files or of a set.

use super::{printable_line, Format};
use crate::file;
use crate::location::canonical;
use crate::set;
use crate::wiki::{default_tag_names, open_items, tag_name, OpenItem};
use serde::Serialize;
use std::path::PathBuf;

/// An open item and the file it is in.
#[derive(Debug, Serialize)]
pub struct Found {
    /// The markdown file.
    pub file: PathBuf,
    /// The item in it.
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
    all.retain(|file| seen.insert(canonical(file)));
    Ok(all)
}

/// The open items (`#investigate`, `#waiting`, `#replied`) of some files, or of a set. `tag` keeps only the items
/// with that tag (a `#` and case are ignored).
///
/// # Errors
///
/// When the set or one of the files cannot be read, or `tag` is not one of the open tags.
pub fn find(named: &[PathBuf], set_name: Option<&str>, tag: Option<&str>) -> anyhow::Result<Vec<Found>> {
    let mut found = Vec::new();
    let tags: Vec<String> = match set_name {
        Some(name) => set::load(name)?.open_tags().into_iter().map(|t| t.name).collect(),
        None => default_tag_names(),
    };
    let tag = tag.map(tag_name);
    if let Some(unknown) = tag.as_ref().filter(|t| !tags.contains(t)) {
        anyhow::bail!("unknown tag '{}': use one of {}", unknown, tags.join(", "));
    }
    for file in files(named, set_name)? {
        let text = file::read(&file)?;
        found.extend(
            open_items(&text, &tags)
                .into_iter()
                .filter(|i| tag.as_ref().is_none_or(|t| i.tag == *t))
                .map(|item| Found { file: file.clone(), item }),
        );
    }
    Ok(found)
}

/// Print the open items of some files, or of a set.
///
/// # Errors
///
/// As [`find`].
pub fn run(named: &[PathBuf], set_name: Option<&str>, tag: Option<&str>, format: Format) -> anyhow::Result<()> {
    let found = find(named, set_name, tag)?;
    if format == Format::Json {
        println!("{}", serde_json::to_string_pretty(&found)?);
        return Ok(());
    }
    for item in &found {
        println!("{}", as_text(item));
    }
    if found.is_empty() {
        println!("No open items");
    }
    Ok(())
}

/// The item as lines for a person, safe to print.
fn as_text(Found { file, item }: &Found) -> String {
    let mut lines = vec![printable_line(&format!("{:<11} {}:{}  {}", item.tag, file.display(), item.line, item.text))];
    for (label, value) in [("url", &item.url), ("link", &item.folio), ("note", &item.note)] {
        if let Some(value) = value {
            lines.push(printable_line(&format!("{:<11} {}: {}", "", label, value)));
        }
    }
    lines.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{temp_dir, write, ConfigDir};

    #[test]
    fn a_set_is_its_files_and_the_markdown_of_its_folders() {
        let tmp = temp_dir("items");
        write(&tmp.join("spec.md"), "- [ ] a #waiting\n");
        write(&tmp.join("wiki/index.md"), "- [ ] b #investigate\n");
        write(&tmp.join("wiki/research/r.md"), "- [ ] c #replied\n");
        write(&tmp.join("wiki/notes.txt"), "- [ ] not markdown #waiting\n");
        let _config = ConfigDir::set(&tmp.join("cfg"));
        set::add_files("s", &[tmp.join("spec.md")], None).unwrap();
        set::add_folders("s", &[tmp.join("wiki")]).unwrap();

        let all = files(&[], Some("s")).unwrap();
        let names: Vec<_> = all.iter().map(|p| p.strip_prefix(&tmp).unwrap().to_string_lossy().replace('\\', "/")).collect();
        assert_eq!(names, ["spec.md", "wiki/index.md", "wiki/research/r.md"]);
        // Files named too, and a set that is not there is an error.
        assert_eq!(files(&[tmp.join("other.md")], None).unwrap().len(), 1);
        assert!(files(&[], Some("nope")).is_err());
        assert!(run(&[tmp.join("missing.md")], None, None, Format::Json).is_err());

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
    }

    #[test]
    fn an_item_cannot_send_escape_sequences_to_the_terminal() {
        let tmp = temp_dir("items-escapes");
        let evil = "\u{1b}]0;title\u{7}";
        let file = tmp.join("a.md");
        write(&file, &format!("- [ ] ask{evil} https://x.y/{evil} folio://document?file={evil} #waiting\n  - note{evil}\n"));
        let found = find(&[file], None, None).unwrap();
        assert!(found[0].item.url.is_some() && found[0].item.folio.is_some() && found[0].item.note.is_some());
        let text = as_text(&found[0]);
        assert_eq!(text.matches("\u{fffd}]0;title\u{fffd}").count(), 4, "{text:?}");
        assert!(!text.contains(['\u{1b}', '\u{7}']), "{text:?}");
    }
}
