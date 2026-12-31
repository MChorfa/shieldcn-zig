#!/usr/bin/env bash
# Make or check the bill of materials with ckx-compliance-bom, which signs it,
# grades it and refuses a score under 80. The maintainer's git hooks run this
# with --check-only. The result goes to compliance/, which is not committed.
#
#     scripts/generate_sbom_oscal.sh [--check-only]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

case "${1-}" in
  "" | --check-only) ;;
  *) echo "usage: $0 [--check-only]" >&2; exit 2 ;;
esac
command -v ckx-compliance-bom >/dev/null || { echo "ckx-compliance-bom is not on PATH" >&2; exit 1; }
python3 "$root/tools/bom_parts.py" check
[ -z "${1-}" ] || python3 "$root/tools/bom_parts.py" current

# ckx-compliance-bom calls syft by name. Put a syft first on PATH that runs the
# real one and then adds the parts syft cannot see.
if [ -z "${1-}" ]; then
  real=$(command -v syft) || { echo "syft is not on PATH" >&2; exit 1; }
  bin=$(mktemp -d)
  trap 'rm -r "$bin"' EXIT
  printf '#!/bin/sh\nexec python3 "%s" syft "%s" "$@"\n' "$root/tools/bom_parts.py" "$real" >"$bin/syft"
  chmod +x "$bin/syft"
  # It adds these folders in front unless they are already there.
  PATH="$bin:/opt/homebrew/bin:$HOME/.cargo/bin:$HOME/.local/bin:$PATH"
fi
ckx-compliance-bom --repo "$root" --name shieldcn-zig --min-score 80 "$@"
