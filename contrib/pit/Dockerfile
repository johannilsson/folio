# A pit image with the folio CLI and the Folio agent skill, so an agent in a pit
# session can annotate markdown in the repos it has mounted. The sidecars land in
# the host's checkouts, where the Folio app reads them. See docs/guides/pit.md.
#
# Build from the repository root, on top of the pit image of the platform you run:
#   docker build -f contrib/pit/Dockerfile -t pit-folio:node-22 .
#   docker build -f contrib/pit/Dockerfile --build-arg PIT_IMAGE=pit:latest -t pit-folio:latest .
# Rebuild whenever you rebuild pit's images, or the session keeps the old pit.

ARG PIT_IMAGE=pit:node-22

# Built on Debian bookworm (glibc 2.36), so it runs on pit's newer Ubuntu, as pit's own
# bridge client does.
FROM rust:1-bookworm AS folio
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src/ src/
COPY .claude/skills/folio/SKILL.md .claude/skills/folio/SKILL.md
RUN cargo build --release --locked --bin folio

FROM ${PIT_IMAGE}
COPY --from=folio /src/target/release/folio /usr/local/bin/folio
# Where Claude Code and OpenCode read personal skills. Outside /workspace, so the repos stay clean.
COPY .claude/skills/folio/SKILL.md /root/.claude/skills/folio/SKILL.md
COPY .claude/skills/folio/SKILL.md /root/.config/opencode/skills/folio/SKILL.md
