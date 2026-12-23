#!/usr/bin/env bash
# Table-test scripts/fleet-file-mode.sh — the one rule for which git mode a
# canonical ships at, and the judgment of whether a copy holds the canonical.
# fleet-sync.yml's up-to-date check, its protected-branch fallback and its
# read-back all ask `holds`, so a wrong answer here is a fleet that never
# repairs a lost executable bit, or a read-back that passes one. Needs bash +
# jq only.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$(dirname "$here")/scripts/fleet-file-mode.sh"
fails=0
[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/fleet-file-mode-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

# expect <name> <want-exit> <want-stdout> <stdin-file> -- <args...>
expect() {
  local name="$1" want_rc="$2" want_out="$3" input="$4"; shift 5
  local out rc=0
  out="$(bash "$script" "$@" < "$input" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq "$want_rc" ] && [ "$out" = "$want_out" ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (exit $rc, stdout '$out'; want exit $want_rc, stdout '$want_out')"
    fails=$((fails + 1))
  fi
}

printf 'x\n' > "$work/plain.yml"; chmod 644 "$work/plain.yml"
printf 'x\n' > "$work/tool.sh"; chmod 755 "$work/tool.sh"
expect "want: an executable source ships 100755" 0 100755 /dev/null -- want "$work/tool.sh"
expect "want: a plain source ships 100644" 0 100644 /dev/null -- want "$work/plain.yml"
expect "want: a missing source is a usage error" 2 "" /dev/null -- want "$work/absent.sh"

# A recursive listing as GitHub returns it: blobs carry their mode, a directory
# is a tree entry, a symlink is a blob at 120000.
cat > "$work/tree.json" <<'JSON'
{"sha": "t", "truncated": false, "tree": [
  {"path": ".github", "mode": "040000", "type": "tree"},
  {"path": ".github/workflows/task-lane.yml", "mode": "100644", "type": "blob"},
  {"path": "stop.sh", "mode": "100755", "type": "blob"},
  {"path": "link.sh", "mode": "120000", "type": "blob"}
]}
JSON
expect "held: an executable file reads 100755" 0 100755 /dev/null -- held "$work/tree.json" stop.sh
expect "held: a nested plain file reads 100644" 0 100644 /dev/null -- held "$work/tree.json" .github/workflows/task-lane.yml
expect "held: a symlink reads 120000, never a file mode" 0 120000 /dev/null -- held "$work/tree.json" link.sh
expect "held: an absent path exits 4" 4 "" /dev/null -- held "$work/tree.json" app.vars
expect "held: a directory is not a file" 4 "" /dev/null -- held "$work/tree.json" .github

jq '.truncated = true' "$work/tree.json" > "$work/truncated.json"
expect "held: a path inside a truncated listing still answers" 0 100755 /dev/null -- held "$work/truncated.json" stop.sh
expect "held: absent from a truncated listing is unread, not absent" 1 "" /dev/null -- held "$work/truncated.json" app.vars

# gh api writes the error body to stdout on an HTTP failure.
printf '{"message":"Not Found","status":"404"}\n' > "$work/error.json"
: > "$work/empty.json"
expect "held: an API error body is unreadable" 1 "" /dev/null -- held "$work/error.json" stop.sh
expect "held: an empty file is unreadable" 1 "" /dev/null -- held "$work/empty.json" stop.sh
expect "held: a missing listing is unreadable" 1 "" /dev/null -- held "$work/absent.json" stop.sh
expect "usage: no subcommand" 2 "" /dev/null --

# holds: the judgment all three fleet-sync checks make. A Contents API answer
# carries the bytes (base64, wrapped as GitHub wraps it); the tree the mode.
contents_of() { jq -n --arg c "$(base64 < "$1" | fold -w 60)" '{type: "file", encoding: "base64", content: ($c + "\n")}'; }
cp "$work/tool.sh" "$work/stop.sh"
contents_of "$work/stop.sh" > "$work/stop.json"
printf 'y\n' > "$work/other"; contents_of "$work/other" > "$work/other.json"
jq '.tree[2].mode = "100644"' "$work/tree.json" > "$work/lost-bit.json"
expect "holds: canonical bytes at the canonical mode" 0 "" "$work/stop.json" -- holds "$work/stop.sh" "$work/tree.json" stop.sh
expect "holds: canonical bytes at 100644 is a lost executable bit" 3 "mode 100644, canonical 100755" "$work/stop.json" -- holds "$work/stop.sh" "$work/lost-bit.json" stop.sh
expect "holds: an executable copy of a plain canonical differs too" 3 "mode 100755, canonical 100644" "$work/stop.json" -- holds "$work/plain.yml" "$work/tree.json" stop.sh
expect "holds: other bytes differ, whatever the mode" 3 "bytes differ" "$work/other.json" -- holds "$work/stop.sh" "$work/tree.json" stop.sh
expect "holds: matching bytes with an unreadable tree are unread, not ok" 1 "" "$work/stop.json" -- holds "$work/stop.sh" "$work/empty.json" stop.sh
expect "holds: matching bytes the tree does not list are a misread" 1 "" "$work/stop.json" -- holds "$work/stop.sh" "$work/tree.json" app.vars
printf 'not json\n' > "$work/garbage"
expect "holds: an empty contents answer is unreadable" 1 "" "$work/empty.json" -- holds "$work/stop.sh" "$work/tree.json" stop.sh
expect "holds: a contents answer that is not JSON is unreadable" 1 "" "$work/garbage" -- holds "$work/stop.sh" "$work/tree.json" stop.sh
expect "holds: a contents answer without content is unreadable" 1 "" "$work/error.json" -- holds "$work/stop.sh" "$work/tree.json" stop.sh
expect "holds: a missing source is a usage error" 2 "" "$work/stop.json" -- holds "$work/absent.sh" "$work/tree.json" stop.sh

if [ "$fails" -gt 0 ]; then
  echo "$fails case(s) failed"
  exit 1
fi
echo "all cases passed"
