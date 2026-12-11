# Reviewing with an agent

1. **Ask your agent to review a file.** For example: *"Review docs/spec.md for clarity and annotate it with Folio."* The agent reads the markdown and writes annotations to its sidecar. It never edits the `.md` itself.
2. **Open the document** in the app (`folio open docs/spec.md`). Annotations appear as highlights in the text and as cards in the comments pane. They update live while the agent works.
3. **Triage.**
   - Accept a replacement, deletion or insertion to apply it to the file.
   - Reject one to discard it.
   - Dismiss a comment.
   - Reply on any card to start a thread.
4. **Hand it back.** Replies and resolved annotations are stored in the same sidecar, so the agent can read your answers and continue where you left off. `folio changes` (or the MCP tool `annotations_since`) lists what changed since a given time.

## Teaching the agent

This repository ships a Claude Code skill, [`.claude/skills/folio`](../../.claude/skills/folio/SKILL.md). It teaches an agent the whole workflow:

- how to find the sidecar;
- how to anchor annotations to the right text;
- how to check its own work;
- how to work with sets and open items.

The app offers to install it for you: the welcome window shows an Agent Skill card until it is installed, and **Folio ▸ Install Agent Skill…** installs, updates or reinstalls it at any time. It goes into the skills folder of each agent found (Claude Code, OpenCode, Codex), or the shared `~/.agents/skills`. Without the app, copy it into `~/.claude/skills/` to use it in any project.

Any other agent can follow the [sidecar format](../reference/sidecar-format.md) directly, since it is plain JSON. Or connect it over [MCP](../mcp.md).

## The command line

`folio review`, `accept`, `reject`, `annotate`, `reply`, `changes`, `check`, `link`, `items` and `refs` work on the same annotations from scripts, CI or an agent, on any platform. `folio --help` lists everything.

### Review state on the terminal tab

`folio status <file>… | --set <name>` stays running in a terminal next to the agent and reports what is waiting on you, with the [Program Status Protocol](https://www.superlogical.com/rex/docs/build/program-status) (`OSC 7501`). A terminal that supports it, such as Rex, shows it on the tab; other terminals ignore it. It writes one record per file that has annotations:

| The sidecar | Report |
|---|---|
| Pending annotations you have seen | `blocked` (`kind=question`), with the share resolved as `progress` and "2 of 5 waiting on you" |
| Annotations added since you last resolved one | `done`: "1 new annotation to review". It stays after `folio status` stops. |
| Nothing pending | `clear`: the record goes |

What is pending when it starts counts as seen. It looks at the sidecars every second (`--interval`); `--once` reports once and exits. In a pipe it prints one plain line per change instead of the escape sequence.
