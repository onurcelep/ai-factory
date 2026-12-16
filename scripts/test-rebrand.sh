#!/usr/bin/env bash
# A fork must validate green after rebrand.sh with zero patches
# (CONTRIBUTING.md). validate.sh cannot check that itself, because
# rebrand.sh ends by running it, so this rebrands a scratch copy of the
# tracked files and lets that run decide.
#
# Usage: scripts/test-rebrand.sh
set -euo pipefail
cd "$(dirname "$0")/.."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$TMP"
cd "$TMP"
# A repository without history: the version-bump guard has no merge base
# to compare against and skips, as it does in a fresh fork.
git init -q .

if ! out=$(bash scripts/rebrand.sh acme/factory-fork 2>&1); then
  printf '%s\n' "$out" | tail -40
  echo "FAIL: a rebranded copy does not pass validate.sh" >&2
  exit 1
fi
echo "ok: a rebranded copy passes validate.sh"
