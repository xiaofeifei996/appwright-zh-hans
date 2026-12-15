#!/usr/bin/env bash
# Fail fast, with one clear message, when the ephemeral runner image lacks a tool the SDK index job needs.
# Ghast VMs start clean and nothing is installed for us: a missing tool means a different image, not a flake.
set -uo pipefail
missing=()
need() { command -v "$1" > /dev/null 2>&1 || missing+=("$1"); }
for tool in git curl shasum pkgutil python3 ruby bundle gh xcodebuild xcrun swift; do need "$tool"; done
if [ ${#missing[@]} -gt 0 ]; then
  echo "error: runner image is missing: ${missing[*]} (label blackpaw-macos-tahoe-xcode-27-2 should provide them)" >&2
  exit 1
fi
ruby -e 'exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.2") ? 0 : 1)' || { echo "error: ruby $(ruby -e 'print RUBY_VERSION') is older than 3.2 (fastlane_checkout.rb uses Data.define)" >&2; exit 1; }
xcodebuild -version > /dev/null 2>&1 || { echo "error: xcodebuild is present but Xcode is not usable (xcode-select?)" >&2; exit 1; }
echo "preflight ok: $(python3 --version), ruby $(ruby -e 'print RUBY_VERSION'), $(xcodebuild -version | head -1)"
