#!/usr/bin/env bash
# Table-test what fleet-sync.yml concludes from its reads of a repository: when
# the sync step writes a file, and when the read-back calls one stale. Runs the
# REAL text of the two steps against a stubbed `gh`, whose answer about the
# default branch may change from one read to the next, as it does when a pull
# request merges in between. Needs bash 4 or newer, jq and yq.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
cd "$(dirname "$here")" || exit 1
fails=0

command -v yq >/dev/null || { echo "FAIL - yq is missing"; exit 1; }
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "FAIL - needs bash 4 or newer, this is $BASH_VERSION"; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/fleet-sync-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

# One public repository, and one canonical, SRC at DEST. The words of FILE and
# TREE are the answers to the first read, the second and so on; the last word
# answers every read after it.
#   FILE    DEST on the default branch: new (the canonical), old, reusable (a
#           workflow_call file), or an HTTP status that is an error
#   TREE    the default branch's tree: with (DEST is in it), without
#   PR      open, or merged with its branch left behind: the branch has the canonical
# Each read of FILE is a line of $STATE/file-reads, each write one of $STATE/writes.
export SRC=fleet/repo-policy.yml DEST=.github/workflows/repo-policy.yml
export STATE="$work/state" FILE TREE PR
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
cmd="$1"; shift
verb=GET; path=""; expr=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    --jq|-q) expr="$2"; shift 2 ;;
    --input) [ "$2" != - ] || cat >/dev/null; shift 2 ;;
    --no-archived|--source) shift ;;
    -*) shift 2 ;;
    *) path="${path:+$path }$1"; shift ;;
  esac
done
emit() { if [ -n "$expr" ]; then jq -r "$expr" <<<"$1"; else printf '%s\n' "$1"; fi; }
fail() { echo "gh: no (HTTP $1)" >&2; exit 1; }
holding() { emit "$(jq -n --arg c "$(base64 | tr -d '\n')" '{sha: "abc", content: $c}')"; }
answer() { # <log> <word>...: the word for this read of what the log counts
  local log="$STATE/$1" n; shift
  echo read >> "$log"
  n="$(($(wc -l < "$log")))" # BSD wc pads the number
  [ "$n" -le "$#" ] || n="$#"
  echo "${!n}"
}
[ "$verb" = GET ] || echo "$verb $path" >> "$STATE/writes"
rest="${path#repos/akira-toriyama/pub-one}"; rest="${rest#/}"
case "$cmd $verb $rest" in
  "repo GET list "*) emit '[{"id":"R_kgPub1","name":"pub-one","visibility":"PUBLIC","isFork":false}]' ;;
  "pr GET list"*) if [ "$PR" = open ]; then emit '[{"number":1}]'; else emit '[]'; fi ;;
  "api GET ") emit '{"default_branch":"main"}' ;;
  "api GET contents/$DEST?ref="*) [ "$PR" != none ] || fail 404; holding < "$SRC" ;;
  "api GET contents/$DEST")
    # shellcheck disable=SC2086 # one word per read
    word="$(answer file-reads $FILE)"
    case "$word" in
      new) holding < "$SRC" ;;
      old) echo old | holding ;;
      reusable) printf 'on:\n  workflow_call:\n' | holding ;;
      *) fail "$word" ;;
    esac ;;
  "api GET contents/.github/dependabot.yml") holding < fleet/dependabot.yml ;;
  "api GET contents/"*) fail 404 ;;
  "api GET git/trees/HEAD"*)
    paths="$DEST"
    # shellcheck disable=SC2086 # one word per read
    [ "$(answer tree-reads $TREE)" = with ] || paths=""
    emit "$(jq -n --arg p "$paths" '{truncated: false, tree: [($p, ".github/dependabot.yml") | select(. != "") | {path: ., mode: "100644", type: "blob"}]}')" ;;
  "api GET git/trees/"*) emit "$(jq -n --arg p "$DEST" '{truncated: false, tree: [{path: $p, mode: "100644", type: "blob"}]}')" ;;
  "api "*" git/"*) emit '{"object":{"sha":"abc"},"tree":{"sha":"abc"},"sha":"abc"}' ;;
  *) echo "stub gh: unhandled $cmd $verb $path" >&2; exit 64 ;;
esac
STUB
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" REPOS_TOML="$work/repos.toml"
echo '[repos.pub-one]' > "$REPOS_TOML"

yq '.jobs.sync.steps[] | select(.id == "readback") | .run' .github/workflows/fleet-sync.yml > "$work/readback.sh"
# The sync step sets MANIFEST itself: one line there, for one canonical here.
yq '.jobs.sync.steps[] | select(.id == "sync") | .run' .github/workflows/fleet-sync.yml \
  | sed "s|^MANIFEST=\".*\"\$|MANIFEST=\"$SRC:$DEST\"|" > "$work/sync.sh"
grep -qx "MANIFEST=\"$SRC:$DEST\"" "$work/sync.sh" || { echo "FAIL - no MANIFEST line in the sync step"; exit 1; }

# run <step>: with FILE, TREE and PR as set. What it prints lands in $got.
run() {
  rm -rf "$STATE" "$work/tmp"; mkdir -p "$STATE" "$work/tmp"
  : > "$STATE/writes"; : > "$STATE/file-reads"
  rc=0
  got="$(MANIFEST="$SRC:$DEST" PRUNE="${PRUNE-}" GH_TOKEN=x OWNER=akira-toriyama EVENT=schedule DRY_RUN='' ONLY_REPO='' \
    WRITE_PAT='' TAP_KEY='' RUNNER_TEMP="$work/tmp" GITHUB_ENV="$work/tmp/env" GITHUB_OUTPUT="$work/tmp/output" \
    GITHUB_STEP_SUMMARY="$work/tmp/summary" bash -e "$work/$1.sh" 2>&1 </dev/null)" || rc=$?
}

# check <name> <want exit> <text>...: the last run ended so and printed every
# text; a text after `!` is one it did not print.
check() {
  local name="$1" wrong=""
  [ "$rc" -eq "$2" ] || wrong="exit $rc, want $2"
  shift 2
  while [ "$#" -gt 0 ]; do
    if [ "$1" = '!' ]; then
      shift
      case "$got" in *"$1"*) wrong="$wrong; printed '$1'" ;; esac
    else
      case "$got" in *"$1"*) ;; *) wrong="$wrong; no '$1'" ;; esac
    fi
    shift
  done
  if [ -z "$wrong" ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (${wrong#; })"
    printf '%s\n' "$got" | tail -n 8 | sed 's/^/       /'
    fails=$((fails + 1))
  fi
}
count() { # <name> <want> <log>: how many lines the stub logged
  local n="$(($(wc -l < "$STATE/$3")))"
  if [ "$n" -eq "$2" ]; then echo "ok   - $1"; else echo "FAIL - $1 ($n in $3, want $2)"; fails=$((fails + 1)); fi
}

# read-back <name> <FILE> <TREE> <PR> <want exit> <text>...
readback() {
  local name="read-back: $1"; FILE="$2" TREE="$3" PR="$4"
  shift 4
  run readback
  check "$name" "$@"
}
readback "the canonical is there" new with none 0 " 1 ok, 0 pending(pr), 0 stale, 0 unreadable" ! "second read"
count "read-back: and is read once" 1 file-reads
readback "old, no open pull request, then new: it merged in between" "old new" with merged 0 \
  "ok(second read): akira-toriyama/pub-one $DEST" " 1 ok, 0 pending(pr), 0 stale, 0 unreadable" ! "::error::"
readback "missing, no open pull request, then there" "404 new" "without with" none 0 " 1 ok, 0 pending(pr), 0 stale" ! "::error::"
readback "a new file whose pull request merged after the tree was read" new "without with" none 0 \
  " 1 ok, 0 pending(pr), 0 stale, 0 unreadable" ! "::error::"
readback "old at both reads" old with none 1 "$DEST is STALE" " 0 ok, 0 pending(pr), 1 stale, 0 unreadable"
count "read-back: and is read twice" 2 file-reads
readback "missing at both reads" 404 without none 1 "$DEST is STALE" " 1 stale, 0 unreadable"
readback "a mode that both trees leave open" new without none 1 "cannot read akira-toriyama/pub-one $DEST" " 0 stale, 1 unreadable" ! STALE
readback "old, then an error" "old 500" with none 1 "HTTP 500" " 0 stale, 1 unreadable" ! STALE
readback "an error, with the pull request open" 403 with open 1 "HTTP 403" " 0 stale, 1 unreadable" ! STALE
count "read-back: and is read once" 1 file-reads
readback "old, with the pull request open" old with open 0 "pending(pr-open)" " 0 ok, 1 pending(pr), 0 stale" ! "::error::"

# A retired path. MANIFEST may not be empty, so DEST is the canonical's and the
# retired one at once: the first read of FILE is the canonical's.
PRUNE="$DEST"
readback "a retired file that is gone" "new 404" with none 0 " 2 ok, 0 pending(pr), 0 stale" ! "second read"
readback "a retired file whose pull request merged in between" "new old 404" with none 0 \
  "prune-clean(second read): akira-toriyama/pub-one $DEST" " 2 ok, 0 pending(pr), 0 stale" ! "::error::"
readback "a retired file that stays" "new old" with none 1 "still carries retired $DEST" " 1 ok, 0 pending(pr), 1 stale"
readback "a retired file, then an error" "new old 500" with none 1 "still carries retired $DEST" " 1 stale"
unset PRUNE

# sync <name> <FILE> <want exit> <text>...: the pull request plays no part here.
sync() {
  local name="sync: $1"; FILE="$2" TREE=with PR=none
  shift 2
  run sync
  check "$name" "$@"
}
sync "the canonical is there" new 0 "ok(up-to-date): akira-toriyama/pub-one $DEST" "queued=0 applied=0 pending(pr)=0 failed=0"
count "sync: and nothing is written" 0 writes
sync "a 404 is a missing file: write it" 404 0 "needs-sync: akira-toriyama/pub-one $DEST" "queued=1 applied=1 pending(pr)=0 failed=0"
sync "an old file: write it" old 0 "needs-sync: akira-toriyama/pub-one $DEST" "queued=1 applied=1 pending(pr)=0 failed=0"
for status in 403 429 500; do
  sync "a read that fails with $status is no missing file" "$status" 1 \
    "::warning::fleet: cannot read $DEST on akira-toriyama/pub-one" "HTTP $status" "queued=0 applied=0 pending(pr)=0 failed=1" ! "needs-sync"
  count "sync: and nothing is written ($status)" 0 writes
done

[ "$fails" -eq 0 ] || { echo "$fails case(s) failed"; exit 1; }
echo "all cases passed"
