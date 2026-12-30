#!/bin/sh
# Fail if a workflow refers to an action or reusable workflow by anything other
# than a full 40-character commit SHA with the version in a trailing comment.
# Local paths (./) are part of this commit and need no pin.
set -eu

dir=${1:-.github}
all=$(grep -rnE '^[[:space:]]*(-[[:space:]]+)?uses:' "$dir" || true)
[ -n "$all" ] || { echo "no 'uses:' lines under $dir, so nothing was checked" >&2; exit 1; }

bad=$(printf '%s\n' "$all" |
  grep -vE 'uses:[[:space:]]+\./' |
  grep -vE 'uses:[[:space:]]+[^@[:space:]]+@[0-9a-f]{40}[[:space:]]+#[[:space:]]*v[0-9]' || true)

if [ -n "$bad" ]; then
  printf 'not pinned to a commit SHA with a version comment:\n%s\n' "$bad" >&2
  exit 1
fi
echo "$(printf '%s\n' "$all" | wc -l | tr -d ' ') 'uses:' lines, all pinned"
