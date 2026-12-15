#!/usr/bin/env bash
# CI only: fetch the pinned private blackpaw-fastlane clone over SSH with a read-only deploy key, then install its
# gems into $RUNNER_TEMP/gems. A fresh runner VM has no git credentials and no gems, so this does both.
#
# The deploy key comes from 1Password (default op://appwright-sdk-index/blackpaw-fastlane deploy key/private key)
# through `op run`, which writes it to a mode-600 file in $RUNNER_TEMP; it is never echoed or put in argv. The
# key file is removed when this script exits (the workflow also runs `fastlane_fetch.sh cleanup` under always()).
# Needs OP_SERVICE_ACCOUNT_TOKEN. SSH trusts only the pinned github.com key in github_known_hosts.
# Exports for later steps (via $GITHUB_ENV): BLACKPAW_FASTLANE_PATH, BUNDLE_PATH, BUNDLE_FROZEN.
#
# usage: fastlane_fetch.sh [fetch|cleanup]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TEMP="${RUNNER_TEMP:?RUNNER_TEMP is not set (this script is for CI)}"
KEY_FILE="$TEMP/blackpaw-fastlane-deploy-key"

if [ "${1:-fetch}" = cleanup ]; then rm -f "$KEY_FILE"; exit 0; fi

KEY_REF="${FASTLANE_DEPLOY_KEY_REF:-op://appwright-sdk-index/blackpaw-fastlane deploy key/private key}"
FASTLANE_PATH="$TEMP/blackpaw-fastlane"
GEMS="$TEMP/gems"
trap 'rm -f "$KEY_FILE"' EXIT

# shellcheck disable=SC2016 # the $ is for the child shell, on purpose
# umask 077 makes the file 600 from creation. op run resolves $DEPLOY_KEY only for this child shell.
if ! (umask 077; DEPLOY_KEY="$KEY_REF" op run -- sh -c 'printf "%s\n" "$DEPLOY_KEY" > "$1"' sh "$KEY_FILE") 2> /dev/null \
  || [ ! -s "$KEY_FILE" ]; then
  echo "error: could not read the deploy key '$KEY_REF'. Is the item 'blackpaw-fastlane deploy key' (field 'private key') in vault appwright-sdk-index, and does the service account read that vault? Setup: docs/sdk-index-runner.md" >&2
  exit 1
fi
chmod 600 "$KEY_FILE"
# The token is needed only by the op run above: git, ssh, ruby and bundle (which runs gem code) must not see it.
unset OP_SERVICE_ACCOUNT_TOKEN

export GIT_SSH_COMMAND="ssh -i $KEY_FILE -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$HERE/github_known_hosts"
BLACKPAW_FASTLANE_REPO="git@github.com:blackpaw-studio/blackpaw-fastlane.git" \
  BLACKPAW_FASTLANE_PATH="$FASTLANE_PATH" ruby "$HERE/fastlane_checkout.rb" ensure

# Frozen: Gemfile.lock must already match the Gemfile; nothing is written outside $RUNNER_TEMP.
rm -f "$KEY_FILE"
BUNDLE_GEMFILE="$FASTLANE_PATH/Gemfile" BUNDLE_PATH="$GEMS" BUNDLE_FROZEN=true bundle install --quiet

if [ -n "${GITHUB_ENV:-}" ]; then
  {
    echo "BLACKPAW_FASTLANE_PATH=$FASTLANE_PATH"
    echo "BUNDLE_PATH=$GEMS"
    echo "BUNDLE_FROZEN=true"
  } >> "$GITHUB_ENV"
fi
echo "blackpaw-fastlane pinned at $FASTLANE_PATH; gems in $GEMS"
