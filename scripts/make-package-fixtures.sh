#!/usr/bin/env bash
# Builds the source archives the agent e2e's stub GitHub serves: host/Resources/E2E/Packages/<Repo>-<tag>.tar.gz, each with
# a single `<Repo>-<tag>/` root like GitHub's codeload archives. WordKit needs TallyKit from 1.0.0, and TallyKit has three
# tags (1.0.0, 1.1.0, 2.0.0), so the resolver must pick 1.1.0. GreetKit has resources (a text file and en/fr strings).
#
# usage: make-package-fixtures.sh
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FIXTURES="$ROOT/host/Resources/PackageFixtures"
OUT="$ROOT/host/Resources/E2E/Packages"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
rm -rf "$OUT"
mkdir -p "$OUT"

pack() { # repo tag
  local repo=$1 tag=$2 dir="$STAGE/$1-$2"
  mkdir -p "$dir"
  cp -R "$FIXTURES/$repo/." "$dir/"
  (cd "$STAGE" && COPYFILE_DISABLE=1 tar --format pax --no-xattrs --uid 0 --gid 0 -cf - "$repo-$tag") | gzip -n > "$OUT/$repo-$tag.tar.gz"
  echo "$repo-$tag.tar.gz"
}

pack WordKit 1.0.0
pack TallyKit 1.0.0
pack TallyKit 1.1.0
pack TallyKit 2.0.0
pack GreetKit 1.0.0
