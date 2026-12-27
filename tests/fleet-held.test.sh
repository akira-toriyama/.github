#!/usr/bin/env bash
# Table-test scripts/fleet-held.sh — the answer fleet-sync's sync step and its
# read-back act on when a `hold` keeps a canonical out of a repo that is not ready
# for it. A wrong "held" withholds a file the repo is owed; a wrong "not held"
# writes a lint into a repo whose files would fail it. Runs the REAL script;
# self-test.yml invokes this. Needs bash only.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/fleet-held.sh"
fails=0

ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; echo "       $2"; fails=$((fails + 1)); }

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# expect <name> <want-rc> <args...>
expect() {
  local name="$1" want="$2" rc=0
  shift 2
  bash "$script" "$@" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then ok "$name"; else bad "$name" "exit $rc, want $want"; fi
}

hold="glyph:fleet/vale* canon:fleet/vale*"

expect "a held repo, a src the glob covers"        0 "$hold" canon fleet/vale.ini
expect "the same glob covers every file of the set" 0 "$hold" glyph fleet/vale-accept.txt
expect "a held repo, a src outside the glob"        1 "$hold" canon fleet/taplo.yml
expect "a repo the list does not name"              1 "$hold" pare fleet/vale.ini
expect "a repo whose name only starts like one"     1 "$hold" glyph-livefire fleet/vale.ini
expect "an empty list holds nothing"                1 "" canon fleet/vale.ini
expect "an exact src entry"                         0 "canon:fleet/vale.yml" canon fleet/vale.yml
expect "an exact src entry is not a prefix"         1 "canon:fleet/vale" canon fleet/vale.yml
expect "an entry without a colon"                   2 "canon" canon fleet/vale.ini
expect "an entry with an empty glob"                2 "canon:" canon fleet/vale.ini
expect "a missing argument"                         2 "$hold" canon

# The glob must be matched, never expanded: a file in the working directory
# whose name the entry would match as a path must not change the answer.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-held-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/canon:fleet"
: > "$tmp/canon:fleet/vale-decoy"
rc=0
(cd "$tmp" && bash "$script" "canon:fleet/vale*" canon fleet/vale.ini) >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then ok "a matching path in the cwd does not expand the entry"; else bad "a matching path in the cwd does not expand the entry" "exit $rc, want 0"; fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all fleet-held cases pass"
