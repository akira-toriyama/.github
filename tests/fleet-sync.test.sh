#!/usr/bin/env bash
# Table-test what fleet-sync.yml concludes from its reads of a repository: when
# the sync step writes a file, deletes one or sets a secret, and when the
# read-back calls a file stale. A read that fails is never a "no". Runs the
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
#           workflow_call file), broken (does not decode), or an HTTP status that
#           is an error
#   TREE    the default branch's tree: with (DEST is in it), without
#   PR      open, or merged with its branch left behind: the branch has the
#           canonical; none. Or <branch>/<list>, the two answers by themselves.
#           <branch> is what DEST is there: new, old or an HTTP status; tip or tree,
#           which cannot be read; bare, whose tree has no DEST. <list> is what the
#           list of open pull requests says: open, none or an HTTP status
#   LANE, RELEASE  what the sync step reads before it sets a secret: task-lane.yml,
#           and the three release workflows in the order it asks for them. A word
#           is uses (it names the secret), other, broken (does not decode) or an
#           HTTP status
#   LOCK    flake.lock in the root: there, or an HTTP status
# Each read of FILE is a line of $STATE/file-reads, each write one of $STATE/writes.
# A write to the default branch through the Contents API is refused.
export SRC=fleet/repo-policy.yml DEST=.github/workflows/repo-policy.yml
export STATE="$work/state" FILE TREE PR LANE RELEASE LOCK=404
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
cmd="$1"; shift
verb=GET; path=""; expr=""; onto=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    -f) case "$2" in branch=*) onto="${2#branch=}" ;; esac; shift 2 ;;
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
workflow() { # <word>: a workflow's answer
  case "$1" in
    uses) echo 'secrets.HOMEBREW_TAP_DEPLOY_KEY' | holding ;;
    other) echo 'on: push' | holding ;;
    broken) emit '{"sha":"abc","content":""}' ;;
    *) fail "$1" ;;
  esac
}
case "$PR" in
  open) branch=new list=open ;;
  merged) branch=new list=none ;;
  none) branch=404 list=none ;;
  *) branch="${PR%/*}" list="${PR#*/}" ;;
esac
[ "$verb" = GET ] || echo "$verb $path${onto:+ on $onto}" >> "$STATE/writes"
rest="${path#repos/akira-toriyama/pub-one}"; rest="${rest#/}"
case "$cmd $verb $rest" in
  "repo GET list "*) emit '[{"id":"R_kgPub1","name":"pub-one","visibility":"PUBLIC","isFork":false}]' ;;
  "pr GET list"*) case "$list" in open) emit '[{"number":1}]' ;; none) emit '[]' ;; *) fail "$list" ;; esac ;;
  "pr GET create"*) echo "pr create" >> "$STATE/writes" ;;
  "secret GET set "*) cat >/dev/null; echo "$path" >> "$STATE/writes" ;;
  "api GET ") emit '{"default_branch":"main"}' ;;
  "api GET contents/$DEST?ref="*) case "$branch" in [0-9]*) fail "$branch" ;; old) echo old | holding ;; *) holding < "$SRC" ;; esac ;;
  "api DELETE contents/$DEST") [ -n "$onto" ] || fail 409 ;;
  "api GET contents/$DEST")
    # shellcheck disable=SC2086 # one word per read
    word="$(answer file-reads $FILE)"
    case "$word" in
      new) holding < "$SRC" ;;
      old) echo old | holding ;;
      reusable) printf 'on:\n  workflow_call:\n' | holding ;;
      broken) emit '{"sha":"abc","content":""}' ;;
      *) fail "$word" ;;
    esac ;;
  "api GET contents/.github/dependabot.yml") holding < fleet/dependabot.yml ;;
  "api GET contents/flake.lock") echo read >> "$STATE/lock-reads"; [ "$LOCK" = there ] || fail "$LOCK"; echo '{}' | holding ;;
  "api GET contents/.github/workflows/task-lane.yml") workflow "$LANE" ;;
  "api GET contents/.github/workflows/release.yml" | "api GET contents/.github/workflows/update-tap.yml" \
    | "api GET contents/.github/workflows/goreleaser.yml")
    # shellcheck disable=SC2086 # one word per read
    workflow "$(answer release-reads $RELEASE)" ;;
  "api GET contents/"*) fail 404 ;;
  "api GET git/trees/HEAD"*)
    paths="$DEST"
    # shellcheck disable=SC2086 # one word per read
    [ "$(answer tree-reads $TREE)" = with ] || paths=""
    emit "$(jq -n --arg p "$paths" '{truncated: false, tree: [($p, ".github/dependabot.yml") | select(. != "") | {path: ., mode: "100644", type: "blob"}]}')" ;;
  "api GET git/ref/heads/fleet-sync/"*) [ "$branch" != tip ] || fail 500; emit '{"object":{"sha":"abc"}}' ;;
  "api GET git/trees/"*) [ "$branch" != tree ] || fail 500; p="$DEST"; [ "$branch" != bare ] || p=other; emit "$(jq -n --arg p "$p" '{truncated: false, tree: [{path: $p, mode: "100644", type: "blob"}]}')" ;;
  "api "*" git/"*) emit '{"object":{"sha":"abc"},"tree":{"sha":"abc"},"sha":"abc"}' ;;
  *) echo "stub gh: unhandled $cmd $verb $path" >&2; exit 64 ;;
esac
STUB
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" REPOS_TOML="$work/repos.toml"
echo '[repos.pub-one]' > "$REPOS_TOML"

yq '.jobs.sync.steps[] | select(.id == "readback") | .run' .github/workflows/fleet-sync.yml > "$work/readback.sh"
# The sync step sets MANIFEST and PRUNE itself: one line each there, for one
# canonical here and for the PRUNE of the case.
yq '.jobs.sync.steps[] | select(.id == "sync") | .run' .github/workflows/fleet-sync.yml \
  | sed "s|^MANIFEST=\".*\"\$|MANIFEST=\"$SRC:$DEST\"|; s|^PRUNE=\".*\"\$|: the PRUNE of the case|" > "$work/sync.sh"
grep -qx "MANIFEST=\"$SRC:$DEST\"" "$work/sync.sh" || { echo "FAIL - no MANIFEST line in the sync step"; exit 1; }
grep -qx ": the PRUNE of the case" "$work/sync.sh" || { echo "FAIL - no PRUNE line in the sync step"; exit 1; }

# run <step>: with FILE, TREE and PR as set. What it prints lands in $got.
run() {
  rm -rf "$STATE" "$work/tmp"; mkdir -p "$STATE" "$work/tmp"
  : > "$STATE/writes"; : > "$STATE/file-reads"; : > "$STATE/lock-reads"
  rc=0
  got="$(MANIFEST="$SRC:$DEST" PRUNE="${PRUNE-}" GH_TOKEN=x OWNER=akira-toriyama EVENT=schedule DRY_RUN='' ONLY_REPO='' \
    WRITE_PAT=x TAP_KEY=x RUNNER_TEMP="$work/tmp" GITHUB_ENV="$work/tmp/env" GITHUB_OUTPUT="$work/tmp/output" \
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
readback "old, and so is the file on the branch of the open pull request" old with old/open 1 "$DEST is STALE" \
  " 0 ok, 0 pending(pr), 1 stale, 0 unreadable"
for pr in 500/open tip/open tree/open new/500; do
  readback "old, and of the pull request ($pr) a part cannot be read" old with "$pr" 1 \
    "whether an open PR carries it cannot be told: gh: no (HTTP 500)" " 0 stale, 1 unreadable" ! STALE
done
readback "old, and the mode on the pull request's branch cannot be told" old with bare/open 1 \
  "its bytes or its mode on fleet-sync/repo-policy cannot be told" " 0 stale, 1 unreadable" ! STALE
readback "old, a pull request that cannot be read, then new" "old new" with new/500 0 \
  "ok(second read): akira-toriyama/pub-one $DEST" " 1 ok, 0 pending(pr), 0 stale" ! "::error::"
readback "a tree that cannot tell, then old with the pull request open" "new old" "without with" open 0 \
  "pending(pr-open)" " 0 ok, 1 pending(pr), 0 stale" ! "::error::"

# A retired path. MANIFEST may not be empty, so DEST is the canonical's and the
# retired one at once: the first read of FILE is the canonical's.
PRUNE="$DEST"
readback "a retired file that is gone" "new 404" with none 0 " 2 ok, 0 pending(pr), 0 stale" ! "second read"
readback "a retired file whose pull request merged in between" "new old 404" with none 0 \
  "prune-clean(second read): akira-toriyama/pub-one $DEST" " 2 ok, 0 pending(pr), 0 stale" ! "::error::"
readback "a retired file that stays" "new old" with none 1 "still carries retired $DEST" " 1 ok, 0 pending(pr), 1 stale"
readback "a retired file, then an error" "new old 500" with none 1 "cannot read akira-toriyama/pub-one $DEST again" " 0 stale, 1 unreadable" \
  ! "still carries"
readback "a retired file that an open pull request deletes" "new old" with 404/open 0 "pending(prune-pr-open)" " 1 ok, 1 pending(pr), 0 stale" \
  ! "::error::"
readback "a retired file that the branch of an open pull request still has" "new old" with open 1 "still carries retired $DEST" " 1 stale"
for pr in 500/open 404/500; do
  readback "a retired file, and of the pull request ($pr) a part cannot be read" "new old" with "$pr" 1 \
    "whether an open PR deletes it cannot be told: gh: no (HTTP 500)" " 0 pending(pr), 0 stale, 1 unreadable" ! "pending(prune-pr-open)"
done
unset PRUNE

# sync <name> <FILE> <want exit> <text>...: with PR, LANE and RELEASE as set.
PR=none LANE=404 RELEASE=404
sync() {
  local name="sync: $1"; FILE="$2" TREE=with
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

# A secret goes to a repository that has the workflow that uses it.
lane_skip="skip-secret(no task-lane stub on default branch)" tap_skip="skip-tap-secret(no HOMEBREW_TAP_DEPLOY_KEY consumer"
sync "no workflow that uses a secret" new 0 "$lane_skip" "$tap_skip" "failed=0 secrets-set=0"
LANE=other RELEASE="404 other uses"
sync "both secrets have a workflow that uses them" new 0 "secrets-set: akira-toriyama/pub-one" "tap-secret-set: akira-toriyama/pub-one" \
  "failed=0 secrets-set=2"
count "sync: and both are set" 2 writes
for status in 403 429 500; do
  LANE="$status" RELEASE=404
  sync "a task-lane.yml that cannot be read ($status) is no missing one" new 1 \
    "::warning::fleet: cannot read task-lane.yml on akira-toriyama/pub-one" "HTTP $status" "failed=1 secrets-set=0" ! "$lane_skip"
  LANE=404 RELEASE="404 $status other"
  sync "a release workflow that cannot be read ($status) is no missing one" new 1 \
    "::warning::fleet: cannot tell whether akira-toriyama/pub-one uses HOMEBREW_TAP_DEPLOY_KEY" "update-tap.yml: gh: no (HTTP $status)" \
    "failed=1 secrets-set=0" ! "$tap_skip"
done
LANE=404 RELEASE="other broken 404"
sync "a release workflow that does not decode" new 1 "update-tap.yml does not decode" "failed=1 secrets-set=0" ! "$tap_skip"
RELEASE="500 uses"
sync "a release workflow that cannot be read, and the next one uses the key" new 0 "tap-secret-set: akira-toriyama/pub-one" \
  "failed=0 secrets-set=1" ! "::warning::"
LANE=404 RELEASE=404

# The nix block of dependabot.yml: for a repository whose table asks for it and
# whose root has a flake.lock. The stub's dependabot.yml holds the base alone.
# assembled <name> <file>...: what the sync step made for the repository.
assembled() {
  local name="$1"; shift
  if cat "$@" | cmp -s - "$work/tmp/assembled/pub-one.yml"; then echo "ok   - sync: $name"; else
    echo "FAIL - sync: $name (dependabot.yml is not $*)"; fails=$((fails + 1))
  fi
}
base=fleet/dependabot.yml no_dep="ok(up-to-date): akira-toriyama/pub-one .github/dependabot.yml"
LOCK=there
sync "a flake.lock, and a table that does not ask for nix" new 0 "$no_dep" "queued=0"
assembled "and dependabot.yml has no nix block" "$base"
count "sync: and flake.lock is not even read" 0 lock-reads
printf '[repos.pub-one]\ndependabot = ["nix"]\n' > "$REPOS_TOML"
sync "a flake.lock, and a table that asks for nix" new 0 "needs-sync: akira-toriyama/pub-one .github/dependabot.yml" "queued=1 applied=1"
assembled "and dependabot.yml has the nix block" "$base" fleet/dependabot.d/nix.yml
LOCK=404
sync "a table that asks for nix, and no flake.lock" new 0 "$no_dep" "queued=0"
assembled "and dependabot.yml has no nix block then either" "$base"
LOCK=500
sync "a table that asks for nix, and a flake.lock that cannot be read" new 1 \
  "::warning::fleet: dependabot probe failed for akira-toriyama/pub-one flake.lock" "HTTP 500" "queued=0 applied=0 pending(pr)=0 failed=1"
echo '[repos.pub-one]' > "$REPOS_TOML"; LOCK=404

# A retired path, which is DEST once more: the first read of FILE is the canonical's.
PRUNE="$DEST"
sync "a retired file that is gone" "new 404" 0 "queued=0 applied=0 pending(pr)=0 failed=0" ! "::warning::"
sync "a retired file that cannot be read is not gone" "new 500" 1 "::warning::fleet: cannot read $DEST on akira-toriyama/pub-one" "HTTP 500" \
  "queued=0 applied=0 pending(pr)=0 failed=1" ! "needs-prune"
count "sync: and nothing is deleted" 0 writes
sync "a reusable at a retired path" "new reusable" 0 "skip(reusable)" "queued=0 applied=0 pending(pr)=0 failed=0"
sync "a retired file that does not decode" "new broken" 1 "to tell a caller from a reusable" "queued=0 applied=0 pending(pr)=0 failed=1" ! "needs-prune"
PR=new/none
sync "a retired file on a protected branch" "new old" 0 "prune-pr-opened: akira-toriyama/pub-one $DEST" "pending(pr)=1 failed=0"
PR=404/none
sync "and its branch, where it is deleted already" "new old" 0 "prune-pr-opened: akira-toriyama/pub-one $DEST" "pending(pr)=1 failed=0"
PR=500/none
sync "and its branch, which cannot be read" "new old" 1 "cannot read $DEST on akira-toriyama/pub-one@fleet-sync/prune-repo-policy" \
  "pending(pr)=0 failed=1" ! "prune-pr-opened"
unset PRUNE

[ "$fails" -eq 0 ] || { echo "$fails case(s) failed"; exit 1; }
echo "all cases passed"
