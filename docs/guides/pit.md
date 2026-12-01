# Folio in a pit session

[pit](https://github.com/johannilsson/pit) runs a coding agent in a container, with the repos you
mount and little else. With the folio CLI in pit's image, that agent can annotate markdown as it would
on your Mac, while you read and accept in the app as usual.

## How it fits

- **The sidecars cross by themselves.** A sidecar lives in `<repo root>/.folio/`, inside the
  checkout, and pit mounts each repo at `/workspace/<name>`. So what the agent annotates in the
  container is on your disk at once, and an open window shows it.
- **Links name the same repo and branch** in the container as on the Mac, so the `folio://` links
  the agent writes work in the app. This holds for linked worktrees too: pit mounts a worktree's shared
  `.git` at its host path. Not for a worktree with a relative pointer (`worktree.useRelativePaths`,
  git 2.48+) unless its main checkout is mounted next to it under the same name: pit mounts only the
  pointer, and folio then names the repo after the folder, without a branch.
- **Sets stay on the Mac.** A set lists host paths and is your view for reviewing. The agent works on
  the files; add what it writes to your set in the app.
- **The app stays on the Mac.** `folio open` and the MCP tools that ask the running app
  (`focused_annotation`, `current_selection`, `reveal`) do not work in the container. Accepting is
  done by you, in the app.
- **No network.** The CLI needs none, so pit's egress allowlist needs no change.

## The image

`contrib/pit/Dockerfile` adds the folio CLI (built for Linux) and the agent skill to a pit image.
Build it from this repository's root, on top of the pit image of the platform you run:

```bash
docker build -f contrib/pit/Dockerfile -t pit-folio:node-22 .                                   # pit run node
docker build -f contrib/pit/Dockerfile --build-arg PIT_IMAGE=pit:latest -t pit-folio:latest .   # pit run ios / android
```

Rebuild it whenever you rebuild pit's images: it is a copy of the pit image underneath, and keeps the
old one until then.

The skill goes where Claude Code (`/root/.claude/skills/`) and OpenCode (`/root/.config/opencode/skills/`)
read personal skills. If OpenCode's personal config is shared with the session (`opencode-config`), pit
mounts your `~/.config/opencode` over that folder and hides the skill: put it in your own config instead.

## A session

Mount the repos the agent reads as `ro`, and the ones it writes (a worktree, the docs repo) as `rw`:

```toml
# pit.toml
schema = 1
platforms = ["node"]
harness = "claude-code"

[[repos]]
path = "payments-svc"
mode = "ro"

[[repos]]
path = "payments-svc-docs-rework"   # a worktree: a bad session costs only the worktree

[[repos]]
path = "wiki"
```

```bash
pit run --config pit.toml --image pit-folio:node-22
```

Then ask the agent to review or write a document and annotate it with Folio, and open the file in the
app on your Mac.
