//! The Folio agent skill (`.claude/skills/folio/SKILL.md`), baked into the binary so the app can put the copy
//! that matches its own version into each agent's skills folder, and tell when an installed copy is older.
//!
//! Which agents are present is read off their config folders. Claude Code reads `~/.claude/skills`, `OpenCode`
//! `~/.config/opencode/skills`, and Codex (and most other agents) the shared `~/.agents/skills`. When no agent
//! is found, the shared folder is used, since anything that reads skills reads that one.

use crate::set::env_path;
use std::path::{Path, PathBuf};

/// The skill, as this build ships it.
pub const SKILL: &str = include_str!("../.claude/skills/folio/SKILL.md");

/// Where an agent keeps its skills, and what shows it is installed.
struct Agent {
    name: &'static str,
    /// Exists when the agent is installed.
    marker: &'static [&'static str],
    skills: &'static [&'static str],
}

impl Agent {
    /// The skill file, in the agent's skills folder.
    fn file(&self, home: &Path) -> PathBuf {
        join(home, self.skills).join("folio").join("SKILL.md")
    }

    fn place(&self, home: &Path) -> Place {
        let file = self.file(home);
        Place { name: self.name, state: state_of(&file), file }
    }
}

/// The agent that has the shared folder.
const SHARED: Agent = Agent { name: "Codex and other agents", marker: &[".codex"], skills: &[".agents", "skills"] };

const AGENTS: [Agent; 3] = [
    Agent { name: "Claude Code", marker: &[".claude"], skills: &[".claude", "skills"] },
    Agent { name: "OpenCode", marker: &[".config", "opencode"], skills: &[".config", "opencode", "skills"] },
    SHARED,
];

/// How an agent's copy of the skill compares with this build's.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum State {
    /// There is none.
    Missing,
    /// There is one, and it is not this build's.
    Outdated,
    /// It is this build's.
    Current,
}

impl State {
    /// What the app calls it (`folio_skill_status`).
    #[must_use]
    pub fn id(self) -> &'static str {
        match self {
            State::Missing => "missing",
            State::Outdated => "outdated",
            State::Current => "current",
        }
    }
}

/// A place the skill goes, for one agent.
#[derive(Debug, PartialEq)]
pub struct Place {
    /// The agent.
    pub name: &'static str,
    /// The skill file there.
    pub file: PathBuf,
    /// Whether it is there and up to date.
    pub state: State,
}

/// The home folder skills go under: `FOLIO_SKILL_HOME` (tests), else `HOME`.
///
/// # Errors
///
/// When `HOME` is not set.
pub fn home() -> anyhow::Result<PathBuf> {
    env_path("FOLIO_SKILL_HOME").or_else(|| env_path("HOME")).ok_or_else(|| anyhow::anyhow!("HOME is not set"))
}

fn join(home: &Path, parts: &[&str]) -> PathBuf {
    parts.iter().fold(home.to_path_buf(), |path, part| path.join(part))
}

fn state_of(file: &Path) -> State {
    match std::fs::read_to_string(file) {
        Ok(text) if text == SKILL => State::Current,
        Ok(_) => State::Outdated,
        Err(_) => State::Missing,
    }
}

/// Where the skill goes: each agent that is installed or already has it, else the shared folder.
#[must_use]
pub fn places(home: &Path) -> Vec<Place> {
    let mut places: Vec<Place> = AGENTS
        .iter()
        .filter(|agent| join(home, agent.marker).exists() || agent.file(home).exists())
        .map(|agent| agent.place(home))
        .collect();
    if places.is_empty() {
        places.push(SHARED.place(home));
    }
    places
}

/// The state of the skill overall: missing if any place lacks it, else outdated if any is old.
#[must_use]
pub fn overall(places: &[Place]) -> State {
    if places.iter().any(|p| p.state == State::Missing) {
        State::Missing
    } else if places.iter().any(|p| p.state == State::Outdated) {
        State::Outdated
    } else {
        State::Current
    }
}

/// Writes this build's skill into every place that does not have it as it is. Returns the places after.
///
/// # Errors
///
/// When a skills folder or the skill in it cannot be written.
#[expect(clippy::missing_panics_doc, reason = "every place is a file in a skills folder")]
pub fn install(home: &Path) -> anyhow::Result<Vec<Place>> {
    for place in places(home).iter().filter(|p| p.state != State::Current) {
        let dir = place.file.parent().expect("a skill file has a folder");
        std::fs::create_dir_all(dir).map_err(|e| anyhow::anyhow!("cannot create {}: {e}", dir.display()))?;
        std::fs::write(&place.file, SKILL).map_err(|e| anyhow::anyhow!("cannot write {}: {e}", place.file.display()))?;
    }
    Ok(places(home))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::temp_dir;

    #[test]
    fn with_no_agent_found_the_shared_folder_is_used() {
        let home = temp_dir("skill-none");
        let places = places(&home);
        assert_eq!(places.len(), 1);
        assert_eq!(places[0].file, home.join(".agents/skills/folio/SKILL.md"));
        assert_eq!(overall(&places), State::Missing);
    }

    #[test]
    fn it_installs_for_each_agent_found_and_nothing_else() {
        let home = temp_dir("skill-found");
        std::fs::create_dir_all(home.join(".claude")).unwrap();
        std::fs::create_dir_all(home.join(".config/opencode")).unwrap();
        let placed = install(&home).unwrap();
        let names: Vec<_> = placed.iter().map(|p| p.name).collect();
        assert_eq!(names, ["Claude Code", "OpenCode"]);
        assert_eq!(overall(&placed), State::Current);
        assert_eq!(std::fs::read_to_string(home.join(".claude/skills/folio/SKILL.md")).unwrap(), SKILL);
        assert!(!home.join(".agents").exists());
    }

    #[test]
    fn an_old_copy_is_outdated_until_installed_again() {
        let home = temp_dir("skill-old");
        let file = home.join(".agents/skills/folio/SKILL.md");
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(&file, "an older skill").unwrap();
        assert_eq!(overall(&places(&home)), State::Outdated);
        assert_eq!(overall(&install(&home).unwrap()), State::Current);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), SKILL);
    }

    #[test]
    fn a_deleted_copy_is_missing_again_for_an_agent_that_is_installed() {
        let home = temp_dir("skill-deleted");
        std::fs::create_dir_all(home.join(".codex")).unwrap();
        install(&home).unwrap();
        std::fs::remove_file(home.join(".agents/skills/folio/SKILL.md")).unwrap();
        assert_eq!(overall(&places(&home)), State::Missing);
    }
}
