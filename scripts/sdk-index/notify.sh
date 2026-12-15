#!/usr/bin/env bash
# Report a failure once: to the job log, and as a GitHub issue in the private companion repo.
#
# usage: notify.sh <title> [file]      (file: its last lines go in the issue body)
#   NOTIFY_GH_TOKEN  a token that may create issues in $NOTIFY_REPO (in the workflow: GITHUB_TOKEN with
#                    `issues: write`). Unset: the job log only.
#   NOTIFY_REPO      default blackpaw-studio/appwright-sdk-index
# Never retries; always exits 0 so it can't mask the failure it reports. Leo Chat is a follow-up backend.
set -uo pipefail
TITLE="${1:?usage: notify.sh <title> [file]}"
FILE="${2:-}"
REPO="${NOTIFY_REPO:-blackpaw-studio/appwright-sdk-index}"
TAIL_LINES=60

BODY="$(mktemp "${TMPDIR:-/tmp}/sdk-index-notify.XXXXXX")"
trap 'rm -f "$BODY"' EXIT
{
  echo "The SDK index job failed: $TITLE"
  echo
  if [ -n "$FILE" ] && [ -r "$FILE" ]; then
    echo '```'
    tail -n "$TAIL_LINES" "$FILE" | tr -d '\000-\010\013\014\016-\037' | sed 's/```/'"'''"'/g'
    echo '```'
  fi
} > "$BODY"

echo "NOTIFY: $TITLE" >&2
if [ -n "${NOTIFY_GH_TOKEN:-}" ]; then
  if GH_TOKEN="$NOTIFY_GH_TOKEN" gh issue create --repo "$REPO" --title "SDK index: $TITLE" --body-file "$BODY" >&2; then
    echo "NOTIFY: issue filed in $REPO" >&2
  else
    echo "NOTIFY: could not file an issue in $REPO (job log only)" >&2
  fi
else
  echo "NOTIFY: no NOTIFY_GH_TOKEN, so no issue filed (job log only)" >&2
fi
exit 0
