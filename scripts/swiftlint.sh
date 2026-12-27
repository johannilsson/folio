#!/usr/bin/env bash
# Lints the Swift code in macos/ with the pinned SwiftLint, downloaded once into target/ and checked against its checksum.
# Anything given is passed on: scripts/swiftlint.sh lint --fix
# A new version is a new `version` and `checksum`, and a fix for what it reports. The rules: macos/.swiftlint.yml.
set -euo pipefail
cd "$(dirname "$0")/.."

version=0.65.1
checksum=c3a1d77647ca18c1b7e9be7dbc6cd4490d26422f28814b76370244ff61970869

folder=$PWD/target/swiftlint/$version
bundle=$folder/SwiftLintBinary.artifactbundle
case "$(uname -sm)" in
  Darwin*) swiftlint=$bundle/macos/swiftlint ;;
  Linux*x86_64) swiftlint=$bundle/linux/amd64/swiftlint ;;
  Linux*) swiftlint=$bundle/linux/arm64/swiftlint ;;
  *) echo "SwiftLint has no build for $(uname -sm)" >&2; exit 1 ;;
esac

# The program, not its folder: the Rust cache in CI keeps the folders in target/ without their files.
if [[ ! -x $swiftlint ]]; then
  echo "downloading SwiftLint $version"
  mkdir -p "$folder"
  # Unpacked next to its place and moved there last, so a download cut short is not taken for a whole one.
  work=$(mktemp -d "$folder/download.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  curl --fail --silent --show-error --location --retry 3 --output "$work/swiftlint.zip" \
    "https://github.com/realm/SwiftLint/releases/download/$version/SwiftLintBinary.artifactbundle.zip"
  echo "$checksum  $work/swiftlint.zip" | shasum --algorithm 256 --check --quiet
  unzip -q "$work/swiftlint.zip" -d "$work"
  rm -rf "$bundle"
  mv "$work/SwiftLintBinary.artifactbundle" "$bundle"
fi

# The rules' paths are relative to the folder they are in.
cd macos
if (($# == 0)); then set -- lint --strict --quiet; fi
"$swiftlint" "$@"
