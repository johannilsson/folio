#!/usr/bin/env bash
# Builds everything and runs all checks: the generated design tokens, the frontend build, Rust format, tests and lints, and on macOS
# the Swift format and lints, the app's unit tests (FolioKit) and its self-test.
# Runs every step even if one fails, then reports a summary.
# Usage: scripts/verify.sh [--skip-macos] [--system-only] [--changed [<base>]] [--plan]
#   --changed runs only what the files changed since <base> (default origin/main) can affect; anything it
#   does not recognise, or a base it cannot find, runs everything. See docs/development.md.
#   --system-only leaves out what gives the same answer on Linux (tokens, frontend, Rust format and lints), for
#   CI's macOS and Windows jobs. The self-test then needs a frontend/dist built elsewhere.
#   --plan runs nothing: it prints whether macOS and Windows have anything to check, for CI.
cd "$(dirname "$0")/.."

# What to run. Everything, unless --changed narrows it.
run_frontend=1 run_rust=1 run_macos_build=1 run_swift_tests=1 run_selftest=1
all_areas=0
areas=""   # a comma-separated list for the self-test's --only; empty means all of it

args=" $* "
has() { [[ "$args" == *" $1 "* ]]; }
if has --changed; then
  base=origin/main
  for a in "$@"; do [[ $a != --* ]] && base=$a; done
  if changed=$(git diff --name-only "$(git merge-base "$base" HEAD 2>/dev/null)" 2>/dev/null) && [[ -n $changed ]]; then
    run_frontend=0 run_rust=0 run_macos_build=0 run_swift_tests=0 run_selftest=0
    add_area() { [[ ",$areas," == *",$1,"* ]] || areas="${areas:+$areas,}$1"; }
    app() { run_macos_build=1 run_swift_tests=1 run_selftest=1 all_areas=1; }
    full() { run_frontend=1 run_rust=1; app; }
    while IFS= read -r f; do
      case "$f" in
        # Built into the CLI (src/skill.rs), and the document the self-test opens.
        .claude/skills/folio/SKILL.md) full; break ;;
        macos/selftest.md) app ;;
        docs/*|*.md|examples/*|LICENSE*|.github/dependabot.yml) ;;
        frontend/*) run_frontend=1 run_macos_build=1 run_selftest=1; add_area preview ;;
        macos/Sources/FolioKit/*|macos/Tests/*) run_macos_build=1 run_swift_tests=1 ;;
        macos/Sources/Folio/SelfTest/SelfTest+Preview*|macos/Sources/Folio/SelfTest/SelfTest+MCP.swift|macos/Sources/Folio/Preview/*)
          run_macos_build=1 run_selftest=1; add_area preview ;;
        macos/Sources/Folio/SelfTest/SelfTest+Source.swift) run_macos_build=1 run_selftest=1; add_area source ;;
        macos/Sources/Folio/SelfTest/SelfTest+Scrolling.swift) run_macos_build=1 run_selftest=1; add_area scrolling ;;
        macos/Sources/Folio/SelfTest/SelfTest+Sets.swift) run_macos_build=1 run_selftest=1; add_area sets ;;
        macos/Sources/Folio/SelfTest/SelfTest+Wiki.swift) run_macos_build=1 run_selftest=1; add_area wiki; add_area items ;;
        macos/Sources/Folio/SelfTest/SelfTest+Welcome.swift) run_macos_build=1 run_selftest=1; add_area welcome ;;
        # The annotation and inline checks too, which rely on the areas before them.
        macos/*) app ;;
        design/*) run_frontend=1; app ;;
        # Rust code too: the app links it.
        *) full; break ;;
      esac
    done <<< "$changed"
    ((all_areas)) && areas=""
    # The app reads the diagram page from frontend/dist, so the self-test needs the frontend built.
    ((run_selftest)) && run_frontend=1
    echo "▸ --changed: frontend=$run_frontend rust=$run_rust macos-build=$run_macos_build swift-tests=$run_swift_tests self-test=${run_selftest}${areas:+ ($areas)}" >&2
  else
    echo "▸ --changed: no base to compare with, running everything" >&2
  fi
fi

if has --plan; then
  echo "macos=$run_macos_build"
  echo "windows=$run_rust"
  exit 0
fi

failed=()
step() {
  local name=$1; shift
  echo "▸ $name"
  "$@" || failed+=("$name")
}

if ! has --system-only; then
  step "design tokens" node scripts/tokens.mjs --check
  ((run_frontend)) && step "frontend build" bash -c 'cd frontend && pnpm build'
  if ((run_rust)); then
    step "rust format" cargo fmt --check
    step "rust build" cargo build
    step "rust lints" cargo clippy --all-targets -- -D warnings
    # Code behind cfg(windows) or cfg(target_os = "macos") is linted from any system that has the target
    # installed (rustup target add), as CI's Linux job does.
    for target in x86_64-pc-windows-gnu aarch64-apple-darwin; do
      if rustup target list --installed 2>/dev/null | grep -qx "$target"; then
        step "rust lints ($target)" cargo clippy --all-targets --target "$target" -- -D warnings
      fi
    done
  fi
fi
((run_rust)) && step "rust tests" cargo test
# A Windows client calls the engine as a DLL. Not a crate type in Cargo.toml: next to libfolio.a,
# a libfolio.dylib would be what the macOS app links.
if ((run_rust)) && [[ "$OS" == "Windows_NT" ]]; then
  step "windows dll" cargo rustc --release --lib --crate-type cdylib
fi
# The macOS app opens real windows, so it needs a logged-in desktop session.
if [[ "$(uname)" == "Darwin" ]] && ! has --skip-macos; then
  ((run_macos_build)) && step "swift format" swift format lint --strict --parallel --recursive macos/Sources macos/Tests macos/Package.swift macos/scripts
  ((run_macos_build)) && step "swift lints" scripts/swiftlint.sh
  ((run_macos_build)) && step "macos build" bash -c 'cargo build --release && swift build --package-path macos'
  ((run_swift_tests)) && step "macos unit tests" swift test --package-path macos
  # The file goes before --only: after `--only <areas>` the run hung in CI before its first check, probably because AppKit
  # took the leftover file name for a document to open at launch.
  # The CLI is the release one the build above made, so a run without Rust steps needs no debug build.
  ((run_selftest)) && step "macos self-test" env FOLIO_CLI="${FOLIO_CLI:-$PWD/target/release/folio}" \
    macos/.build/debug/Folio --self-test macos/selftest.md ${areas:+--only "$areas"}
fi

if ((${#failed[@]})); then
  echo "✗ failed: ${failed[*]}"
  exit 1
fi
echo "✓ all checks passed"
