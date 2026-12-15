#!/usr/bin/env bash
# Ensure Ruby >= 3.2 (and its bundler) leads PATH for later steps. The Ghast image's system Ruby is 2.6,
# so we fall back to Homebrew's keg-only ruby@3.4 (Bundler 2.5-compatible; plain `ruby` is 4.x), installing it when absent.
set -euo pipefail

MIN_RUBY="3.2"
FORMULA="ruby@3.4"

ruby_ok() { # $1 = ruby executable
  "$1" -e 'exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new(ARGV[0]) ? 0 : 1)' "$MIN_RUBY" > /dev/null 2>&1
}

keg_ruby() {
  local prefix candidate
  prefix="$(brew --prefix 2> /dev/null || true)"
  for candidate in "${prefix:+$prefix/opt/$FORMULA/bin/ruby}" "/opt/homebrew/opt/$FORMULA/bin/ruby"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ] && ruby_ok "$candidate"; then
      echo "$candidate"
      return 0
    fi
  done
  return 1
}

install_keg() {
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install "$FORMULA" && return 0
  echo "brew install $FORMULA failed; retrying once with auto-update (formula index may be stale)" >&2
  HOMEBREW_NO_INSTALL_CLEANUP=1 brew install "$FORMULA"
}

if command -v ruby > /dev/null 2>&1 && ruby_ok "$(command -v ruby)"; then
  ruby_bin="$(command -v ruby)"
elif command -v brew > /dev/null 2>&1; then
  ruby_bin="$(keg_ruby || true)"
  if [ -z "$ruby_bin" ]; then
    install_keg
    ruby_bin="$(keg_ruby || true)"
  fi
  [ -n "$ruby_bin" ] || { echo "error: brew installed ruby but no ruby >= $MIN_RUBY was found in its keg" >&2; exit 1; }
else
  echo "error: ruby >= $MIN_RUBY is not on PATH and Homebrew is not available to install it" >&2
  exit 1
fi

ruby_dir="$(dirname "$ruby_bin")"
gem_bindir="$("$ruby_bin" -e 'print Gem.bindir')"
export PATH="$ruby_dir:$gem_bindir:$PATH"
if [ -n "${GITHUB_PATH:-}" ]; then
  printf '%s\n%s\n' "$ruby_dir" "$gem_bindir" >> "$GITHUB_PATH"
fi

bundle_bin="$(command -v bundle || true)"
case "$bundle_bin" in
  "$ruby_dir"/* | "$gem_bindir"/*) ;;
  *) echo "error: bundle resolves to '${bundle_bin:-nothing}', not the bundler of $ruby_bin" >&2; exit 1 ;;
esac
echo "ruby $("$ruby_bin" -e 'print RUBY_VERSION') ($ruby_bin), bundle $(bundle --version) ($bundle_bin)"
