# Shared helpers for the sideload scripts (sourced, not executed).

# app_file_name <root>: APP_DISPLAY_NAME from host/project.yml with whitespace removed.
app_file_name() {
  sed -n 's/^ *APP_DISPLAY_NAME: *//p' "$1/host/project.yml" | head -1 | tr -d ' "'"'"
}

# tag_versions <tag>: prints "<marketing> <build>".
#   sN or sN-suffix           -> "0.N N"
#   vMAJOR.MINOR[.PATCH]+BUILD -> "MAJOR.MINOR[.PATCH] BUILD" (v1.0+45 -> "1.0 45")
# Any other tag is an error (message on stderr, non-zero status).
tag_versions() {
  if [[ $1 =~ ^s([0-9]+) ]]; then
    local n=$((10#${BASH_REMATCH[1]}))
    echo "0.$n $n"
  elif [[ $1 =~ ^v([0-9]+\.[0-9]+(\.[0-9]+)?)\+([0-9]+)$ ]]; then
    echo "${BASH_REMATCH[1]} $((10#${BASH_REMATCH[3]}))"
  else
    echo "error: unsupported tag '$1' (want sN, or vMAJOR.MINOR[.PATCH]+BUILD such as v1.0+45)" >&2
    return 1
  fi
}

# tag_slug <tag>: the tag as a file-name component. '+' becomes '-' (v1.0+45 -> v1.0-45); '.' is already safe.
tag_slug() { echo "${1//+/-}"; }
