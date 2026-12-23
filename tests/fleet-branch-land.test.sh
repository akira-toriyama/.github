#!/usr/bin/env bash
# Table-test scripts/fleet-branch-land.sh — the writer that lands a repo's
# rewritten files on a bot branch (glyph-pin-rewrite's `glyph-pin/vX.Y.Z`
# today). Runs the REAL script (drift-free) against a stubbed `gh` on PATH, the
# fleet-commit-bundle.test.sh pattern. Needs bash + jq only.
#
# The properties under test are the two t-xr4k exists for. A branch that
# already holds the rewrite — one commit on the base with the same tree —
# receives NOTHING: the Contents-API writer this replaced committed on every
# PUT and stacked one empty commit per night on every open pull request. And a
# branch whose base moved (or that stacked commits) is REBUILT as one commit on
# the base, its ref force-moved: 6 of the 17 v3.3.1 pull requests sat BEHIND
# under strict protection for 8 days because the old writer only ever adopted
# the branch it found. The force is fenced by the author guard, pinned here
# too: a commit this author did not write leaves the branch untouched.
#
# The author is the caller's (login and user id, two arguments), and the script
# asks GitHub who holds the login before it writes. The table pins that the
# pair glyph-pin-rewrite.yml passes — read from the workflow file itself —
# still signs the commit the script's own constants used to, byte for byte;
# that another writer's pair lands under its own name; and that a login GitHub
# gives to another id, or to nobody, writes nothing.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/fleet-branch-land.sh"
fails=0

workflow="$root/.github/workflows/glyph-pin-rewrite.yml"
[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }
[ -f "$workflow" ] || { echo "FAIL - $workflow is missing"; exit 1; }

stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/fleet-branch-land-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_dir"' EXIT

# A `gh` that answers the Git Data API from files under $STUB_HOME and appends
# every call (verb, path, then any -f/-F fields) to $STUB_HOME/calls.log:
#   $STUB_HOME/pin            sha of the pin branch; absent = the ref 404s
#   $STUB_HOME/pin-meta       "<tree> <parent>" of the pin branch's commit
#   $STUB_HOME/authors        one author per line: compare's commit list
#   $STUB_HOME/ref-500        present = reading the pin ref fails, not 404
#   $STUB_HOME/fail-blobs     present = POST git/blobs fails
#   $STUB_HOME/user-id        the id `users/<login>` answers; absent = it 404s
#   $STUB_HOME/user-500       present = reading the user fails, not 404
cat >"$stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
[ "${1:-}" = "api" ] || { echo "stub gh: unhandled command: $*" >&2; exit 64; }
shift
verb=GET; path=""; jqexpr=""; input=""; fields=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    -f|-F) fields="$fields $2"; shift 2 ;;
    --jq) jqexpr="$2"; shift 2 ;;
    --input) input="$2"; shift 2 ;;
    -*) shift ;;
    *) [ -n "$path" ] || path="$1"; shift ;;
  esac
done
printf '%s %s%s\n' "$verb" "$path" "$fields" >> "$STUB_HOME/calls.log"
emit() { if [ -n "$jqexpr" ]; then printf '%s' "$1" | jq -r "$jqexpr"; else printf '%s\n' "$1"; fi; }
case "$verb $path" in
  "GET users/"*)
    [ -e "$STUB_HOME/user-500" ] && { echo "HTTP 500" >&2; exit 1; }
    [ -e "$STUB_HOME/user-id" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    emit "{\"login\":\"${path#users/}\",\"id\":$(cat "$STUB_HOME/user-id")}" ;;
  "GET "*/git/commits/base-*)
    emit '{"tree":{"sha":"tree-of-base"},"parents":[{"sha":"base-0"}]}' ;;
  "GET "*/git/commits/pin-*)
    read -r t p < "$STUB_HOME/pin-meta"
    emit "{\"tree\":{\"sha\":\"$t\"},\"parents\":[{\"sha\":\"$p\"}]}" ;;
  "GET "*/git/ref/heads/*)
    [ -e "$STUB_HOME/ref-500" ] && { echo "HTTP 500" >&2; exit 1; }
    [ -e "$STUB_HOME/pin" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    emit "{\"object\":{\"sha\":\"$(cat "$STUB_HOME/pin")\"}}" ;;
  "GET "*/compare/*)
    commits="$(jq -R '{sha: ("c-" + (. | gsub(" "; "-"))), commit: {author: {name: .}}}' "$STUB_HOME/authors" | jq -s .)"
    emit "{\"commits\":$commits}" ;;
  "POST "*/git/blobs)
    [ -e "$STUB_HOME/fail-blobs" ] && { echo "HTTP 500" >&2; exit 1; }
    n="$(grep -c 'POST .*git/blobs' "$STUB_HOME/calls.log")"
    emit "{\"sha\":\"blob-$n\"}" ;;
  "POST "*/git/trees)
    cp "$input" "$STUB_HOME/tree-payload.json"
    emit '{"sha":"tree-new"}' ;;
  "POST "*/git/commits)
    cp "$input" "$STUB_HOME/commit-payload.json"
    n="$(grep -c 'POST .*git/commits' "$STUB_HOME/calls.log")"
    emit "{\"sha\":\"commit-$n\"}" ;;
  "POST "*/git/refs) exit 0 ;;
  "PATCH "*/git/refs/heads/*) exit 0 ;;
  *) echo "stub gh: unhandled $verb $path" >&2; exit 64 ;;
esac
STUB
chmod +x "$stub_dir/gh"

# fresh [pin-sha] — reset the stub world (a pin branch at that sha, if given;
# the login held by the id the caller passes) and the two source files.
fresh() {
  export STUB_HOME="$stub_dir/home"
  rm -rf "$STUB_HOME"; mkdir -p "$STUB_HOME"
  : > "$STUB_HOME/calls.log"; : > "$STUB_HOME/authors"
  printf '%s\n' "$bot_id" > "$STUB_HOME/user-id"
  [ -z "${1:-}" ] || printf '%s\n' "$1" > "$STUB_HOME/pin"
  printf 'pinned one\n' > "$stub_dir/one.yml"
  printf 'pinned two\n' > "$stub_dir/two.toml"
}

msg=':arrow_up:(ci)= pin glyph v9.9.9 (v9.9.8 -> v9.9.9)

.github/workflows/release.yml
glyph.toml'
pairs=("$stub_dir/one.yml:.github/workflows/release.yml" "$stub_dir/two.toml:glyph.toml")

# The author pair, read from the one call site: what the table lands with is
# what glyph-pin-rewrite.yml passes, so the byte-for-byte case below judges the
# workflow's own arguments and not a copy of them kept here.
call="$(grep -E 'bash scripts/fleet-branch-land\.sh ' "$workflow")"
bot="$(printf '%s\n' "$call" | sed -n "s/.*fleet-branch-land\.sh '\([^']*\)' \([0-9][0-9]*\) .*/\1/p")"
bot_id="$(printf '%s\n' "$call" | sed -n "s/.*fleet-branch-land\.sh '\([^']*\)' \([0-9][0-9]*\) .*/\2/p")"
[ "$(printf '%s\n' "$call" | grep -c .)" -eq 1 ] && [ -n "$bot" ] && [ -n "$bot_id" ] \
  || { echo "FAIL - cannot read the author pair from the one fleet-branch-land.sh call in $workflow"; exit 1; }

run_script() { PATH="$stub_dir:$PATH" bash "$script" "$@" 2>"$stub_dir/err"; }
land() { run_script "$bot" "$bot_id" o/r base-1 glyph-pin/v9.9.9 "$msg" "${pairs[@]}"; }

jqe() { jq -e "$1" "$2" >/dev/null; }
calls() { grep -c -- "$1" "$STUB_HOME/calls.log"; }

check() { # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   - $name"; else
    echo "FAIL - $name"
    sed 's/^/         stderr: /' "$stub_dir/err"
    sed 's/^/         calls:  /' "$STUB_HOME/calls.log" 2>/dev/null
    fails=$((fails + 1))
  fi
}

# usage
fresh
run_script >/dev/null; rc=$?
check "no arguments is usage (exit 2)" [ "$rc" -eq 2 ]
run_script "$bot" "$bot_id" o/r base-1 glyph-pin/v9.9.9 "$msg" >/dev/null; rc=$?
check "no files is usage (exit 2)" [ "$rc" -eq 2 ]
# The pre-rename argument list (no author pair) must not land as somebody.
run_script o/r base-1 glyph-pin/v9.9.9 "$msg" "${pairs[@]}" >/dev/null; rc=$?
check "the old argument list, without an author pair, is usage (exit 2)" [ "$rc" -eq 2 ]
for bad in 'hub-glyph-pin-rewrite' 'Hub-Glyph[bot]' 'a b[bot]' 'x@y[bot]' '[bot]' 'a/../b[bot]'; do
  run_script "$bad" "$bot_id" o/r base-1 glyph-pin/v9.9.9 "$msg" "${pairs[@]}" >/dev/null; rc=$?
  check "a login that is not <name>[bot] is usage (exit 2): $bad" [ "$rc" -eq 2 ]
done
for bad in 0 012 -5 12x 1.5 ' 7'; do
  run_script "$bot" "$bad" o/r base-1 glyph-pin/v9.9.9 "$msg" "${pairs[@]}" >/dev/null; rc=$?
  check "an id that is not a positive integer is usage (exit 2): '$bad'" [ "$rc" -eq 2 ]
done
check "…and a usage error asks GitHub nothing" [ "$(grep -c . "$STUB_HOME/calls.log")" -eq 0 ]

# no branch yet: created at ONE commit on the base
fresh
out="$(land)"; rc=$?
check "a missing branch lands: exit 0, landed 2" \
  [ "$rc" -eq 0 -a "$out" = "landed 2 commit-1" ]
check "the ref is CREATED at that commit, never PATCHed" \
  [ "$(calls '^POST .*git/refs ref=refs/heads/glyph-pin/v9.9.9 sha=commit-1$')" -eq 1 -a "$(calls '^PATCH')" -eq 0 ]
check "exactly ONE commit for two files" \
  [ "$(calls '^POST .*git/commits$')" -eq 1 ]
check "the tree carries both paths on the base tree, mode 100644" \
  jqe '.base_tree == "tree-of-base"
         and (.tree | map(.path) == [".github/workflows/release.yml", "glyph.toml"])
         and (.tree | all(.mode == "100644"))' "$STUB_HOME/tree-payload.json"
check "the workflow's author pair is the one the script used to hard-code" \
  [ "$bot" = 'hub-glyph-pin-rewrite[bot]' -a "$bot_id" = 348594492 ]
check "the login is asked for once, before the first write" \
  [ "$(calls '^GET users/hub-glyph-pin-rewrite%5Bbot%5D$')" -eq 1 -a "$(sed -n 1p "$STUB_HOME/calls.log")" = 'GET users/hub-glyph-pin-rewrite%5Bbot%5D' ]
check "the commit is the bot's, parented on the base, message verbatim" \
  jqe '.author.name == "hub-glyph-pin-rewrite[bot]"
         and .author.email == "348594492+hub-glyph-pin-rewrite[bot]@users.noreply.github.com"
         and .parents == ["base-1"]
         and .message == ":arrow_up:(ci)= pin glyph v9.9.9 (v9.9.8 -> v9.9.9)\n\n.github/workflows/release.yml\nglyph.toml"' \
  "$STUB_HOME/commit-payload.json"
# Byte for byte: the whole commit payload, as the script wrote it before the
# author became an argument (jq's own formatting of that object).
printf '%s\n' '{' \
  '  "message": ":arrow_up:(ci)= pin glyph v9.9.9 (v9.9.8 -> v9.9.9)\n\n.github/workflows/release.yml\nglyph.toml",' \
  '  "tree": "tree-new",' \
  '  "parents": [' \
  '    "base-1"' \
  '  ],' \
  '  "author": {' \
  '    "name": "hub-glyph-pin-rewrite[bot]",' \
  '    "email": "348594492+hub-glyph-pin-rewrite[bot]@users.noreply.github.com"' \
  '  }' \
  '}' > "$stub_dir/commit-before.json"
check "…and the commit payload is byte-identical to the pre-rename script's" \
  cmp -s "$stub_dir/commit-before.json" "$STUB_HOME/commit-payload.json"

# level: one commit on the base with this tree → NOTHING is written
# The empty-commit-per-night failure: the old writer PUT identical bytes here.
fresh pin-1
printf 'tree-new base-1\n' > "$STUB_HOME/pin-meta"
out="$(land)"; rc=$?
check "a branch already holding the rewrite is level: exit 0" \
  [ "$rc" -eq 0 -a "$out" = "level pin-1" ]
check "…and receives NO commit and NO ref update" \
  [ "$(calls '^POST .*git/commits$')" -eq 0 -a "$(calls '^PATCH')" -eq 0 -a "$(calls '^POST .*git/refs ')" -eq 0 ]

# behind: same tree, but not on the base → rebuilt ON the base
# The BEHIND failure: fleet-sync moved main under the branch, and the stacked
# nightly commits sit on the old tip. All the bot's own, so the force is safe.
fresh pin-9
printf 'tree-new base-0\n' > "$STUB_HOME/pin-meta"
printf 'hub-glyph-pin-rewrite[bot]\n%.0s' 1 2 3 > "$STUB_HOME/authors"
out="$(land)"; rc=$?
check "a branch behind its base is rebuilt: exit 0, landed" \
  [ "$rc" -eq 0 -a "$out" = "landed 2 commit-1" ]
check "the new commit parents on the base, not on the stale head" \
  jqe '.parents == ["base-1"]' "$STUB_HOME/commit-payload.json"
check "the ref is force-moved exactly once, not re-created" \
  [ "$(calls '^PATCH .*git/refs/heads/glyph-pin/v9.9.9 sha=commit-1 force=true$')" -eq 1 -a "$(calls '^POST .*git/refs ')" -eq 0 ]

# on the base but with other bytes (a partial earlier write) → rebuilt
fresh pin-2
printf 'tree-old base-1\n' > "$STUB_HOME/pin-meta"
printf 'hub-glyph-pin-rewrite[bot]\n' > "$STUB_HOME/authors"
out="$(land)"; rc=$?
check "a branch on the base with other bytes is rebuilt" \
  [ "$rc" -eq 0 -a "$out" = "landed 2 commit-1" -a "$(calls '^PATCH')" -eq 1 ]

# a person's commit on the branch → untouched, exit 3
fresh pin-3
printf 'tree-new base-0\n' > "$STUB_HOME/pin-meta"
printf 'hub-glyph-pin-rewrite[bot]\nSome Person\n' > "$STUB_HOME/authors"
out="$(land)"; rc=$?
check "a commit this workflow did not author exits 3" [ "$rc" -eq 3 ]
check "…names the stranger, and moves nothing" \
  sh -c "grep -q 'not authored by hub-glyph-pin-rewrite\[bot\] (c-Some-)' '$stub_dir/err' \
         && [ \"\$(grep -c '^PATCH' '$STUB_HOME/calls.log')\" -eq 0 ] \
         && [ \"\$(grep -c '^POST .*git/commits\$' '$STUB_HOME/calls.log')\" -eq 0 ]"

# the ref cannot be read, and it is not a 404 → exit 1, nothing created
fresh
touch "$STUB_HOME/ref-500"
out="$(land)"; rc=$?
check "an unreadable ref that is not a 404 exits 1" [ "$rc" -eq 1 ]
check "…and neither creates nor moves nor commits" \
  [ "$(calls '^POST .*git/refs ')" -eq 0 -a "$(calls '^PATCH')" -eq 0 -a "$(calls '^POST .*git/commits$')" -eq 0 ]

# a failed blob → exit 1 before anything moves
fresh pin-1
printf 'tree-new base-1\n' > "$STUB_HOME/pin-meta"
touch "$STUB_HOME/fail-blobs"
out="$(land)"; rc=$?
check "a failed blob exits 1 with no commit and no ref update" \
  [ "$rc" -eq 1 -a "$(calls '^POST .*git/commits$')" -eq 0 -a "$(calls '^PATCH')" -eq 0 ]

# another writer: its own login and id sign the commit and key the guard
other='hub-other-writer[bot]'
fresh
printf '424242\n' > "$STUB_HOME/user-id"
out="$(run_script "$other" 424242 o/r base-1 other-writer/go1.2.3 "$msg" "${pairs[@]}")"; rc=$?
check "another author pair lands on its own branch family" \
  [ "$rc" -eq 0 -a "$out" = "landed 2 commit-1" -a "$(calls '^POST .*git/refs ref=refs/heads/other-writer/go1.2.3 sha=commit-1$')" -eq 1 ]
check "…signed with that pair, id-prefixed" \
  jqe '.author == {name: "hub-other-writer[bot]", email: "424242+hub-other-writer[bot]@users.noreply.github.com"}' \
  "$STUB_HOME/commit-payload.json"
fresh pin-4
printf '424242\n' > "$STUB_HOME/user-id"
printf 'tree-new base-0\n' > "$STUB_HOME/pin-meta"
printf '%s\n' "$other" "$bot" > "$STUB_HOME/authors"
out="$(run_script "$other" 424242 o/r base-1 other-writer/go1.2.3 "$msg" "${pairs[@]}")"; rc=$?
check "the guard is keyed on the author passed: another hub bot's commit is foreign (exit 3)" \
  [ "$rc" -eq 3 -a "$(calls '^PATCH')" -eq 0 -a "$(calls '^POST .*git/commits$')" -eq 0 ]

# the login is held by another id → exit 4, nothing written at all
writes() { grep -c -E '^(POST|PATCH|PUT|DELETE) ' "$STUB_HOME/calls.log"; }
fresh
printf '999\n' > "$STUB_HOME/user-id"
out="$(land)"; rc=$?
check "a login GitHub gives to another id exits 4" [ "$rc" -eq 4 ]
check "…says both ids, and writes NOTHING — no blob, tree, commit or ref" \
  sh -c "grep -q 'is user id 999 on GitHub, not $bot_id' '$stub_dir/err' && [ \"\$(grep -c -E '^(POST|PATCH|PUT|DELETE) ' '$STUB_HOME/calls.log')\" -eq 0 ]"

# the login is nobody's (the App is not registered yet) → exit 4, nothing written
fresh
rm -f "$STUB_HOME/user-id"
out="$(land)"; rc=$?
check "a login no App holds (404) exits 4 and writes nothing" \
  [ "$rc" -eq 4 -a "$(writes)" -eq 0 ]

# the user cannot be read, and it is not a 404 → exit 1, nothing written
fresh
touch "$STUB_HOME/user-500"
out="$(land)"; rc=$?
check "an unreadable user that is not a 404 exits 1 and writes nothing" \
  [ "$rc" -eq 1 -a "$(writes)" -eq 0 ]

# level still costs no write with the check in front
fresh pin-1
printf 'tree-new base-1\n' > "$STUB_HOME/pin-meta"
out="$(land)"; rc=$?
check "a level branch writes no commit and no ref with the author check in front" \
  [ "$rc" -eq 0 -a "$out" = "level pin-1" -a "$(calls '^POST .*git/commits$')" -eq 0 -a "$(calls '^PATCH')" -eq 0 ]

echo
if [ "$fails" -gt 0 ]; then
  echo "$fails fleet-branch-land case(s) failed"
  exit 1
fi
echo "all fleet-branch-land cases passed"
