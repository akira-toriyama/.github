#!/usr/bin/env bash
# Table-test scripts/review-gate.sh — the gate the review-gate reusable runs on
# a pull request. Runs the REAL script against real git repositories under
# mktemp and a stubbed `gh` on PATH. Needs bash, git, jq and awk.
#
# What a green live run cannot show and these cases pin:
#   - the line count is `git diff --numstat`'s sum, on a diff that holds a
#     removed `-- x` line (printed `--- x`, a file header's shape), an added
#     file, a deleted one, a rename and a binary;
#   - the threshold is inclusive: exactly at it passes, one more fails;
#   - after a review, the lines are counted from the reviewed commit and not
#     from the last push, and merging the base branch in adds none of the
#     base's lines (the fixture proves `git diff <reviewed> <head>` would have
#     failed that pull request);
#   - a change that the base branch makes too, and a file of the pull request
#     that the base branch renames, add nothing once the base is merged in;
#   - the lines of the base that such a merge drops still count, where
#     `git diff <reviewed> <head>` is empty, and so do lines that the pull
#     request puts back, where matching the reviewed lines against the base's
#     own diff drops half of them;
#   - after a merge with a conflict, the reviewed commit is compared as it is,
#     and a merge that git calls clean while it prints CONFLICT is one: git
#     2.54 commits conflict markers that way;
#   - a merge that git makes into another tree when the two sides are swapped
#     is not taken either: git 2.54 drops reviewed lines that way, and prints
#     nothing;
#   - a small fix after which git no longer pairs a file as a rename, and a
#     rename alone, do not count the whole file as changed since the review,
#     and more than the threshold of changed lines beside either one fails;
#   - the lines that a file loses as it is renamed onto a path count, though
#     another file lost lines that read the same when the review saw it renamed
#     there;
#   - a file that is deleted at the review and back at the head, or the other
#     way round, counts the lines it holds where it exists and not its base
#     lines twice;
#   - a blank line added to a reviewed file does not make its tab-indented
#     lines count as changed, as the comm of ubuntu-26.04 did;
#   - a record is read only from github-actions[bot]'s comment, and a label
#     without a record fails;
#   - every FAIL on a labelled pull request takes the label off, and a FAIL
#     that could not says so in the comment;
#   - an unreadable comment list is exit 2 with nothing written;
#   - the labeled run that passes re-runs this workflow's failed runs on its
#     commit, and no other workflow's and not itself;
#   - a re-run reads the pull request as it is now, and judges nothing once
#     the head has moved or the pull request is closed.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/review-gate.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/review-gate-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

# A `gh` that answers `gh api` from files under $STUB_HOME and appends every
# WRITE to $STUB_HOME/calls.log as `<METHOD> <path>`:
#   comments.json   the pull request's comments (default: none); the script's
#                   own --jq filter is run over it with the real jq
#   comments-fail   present = the comment list cannot be read
#   label-exists    present = the repository has the label
#   delete-fails    present = the label cannot be removed
#   pull.json       the pull request as it is now (a re-run reads it)
#   runs.json       the failed runs on the head commit (default: none)
#   runs-fail       present = the runs cannot be listed
#   rerun-fails     present = a run cannot be re-run
#   body            the body of the last comment written
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
[ "${1:-}" = "api" ] || { echo "stub gh: unhandled $*" >&2; exit 64; }
shift
method=GET; path=""; jq_expr=""; input=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    --jq) jq_expr="$2"; shift 2 ;;
    --input) input="$2"; shift 2 ;;
    -f) shift 2 ;;
    --paginate) shift ;;
    -*) echo "stub gh: unhandled flag $1" >&2; exit 64 ;;
    *) path="$1"; shift ;;
  esac
done
[ "$method" = "GET" ] || printf '%s %s\n' "$method" "$path" >>"$STUB_HOME/calls.log"
case "$method $path" in
  "GET repos/o/r/issues/7/comments?per_page=100")
    [ ! -e "$STUB_HOME/comments-fail" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    [ -e "$STUB_HOME/comments.json" ] || echo '[]' >"$STUB_HOME/comments.json"
    jq -r "$jq_expr" "$STUB_HOME/comments.json" ;;
  "POST repos/o/r/issues/7/comments" | "PATCH repos/o/r/issues/comments/"*)
    [ "$input" = "-" ] || { echo "stub gh: a comment is written with --input -" >&2; exit 64; }
    jq -r .body >"$STUB_HOME/body" ;;
  "DELETE repos/o/r/issues/7/labels/"*)
    [ ! -e "$STUB_HOME/delete-fails" ] || { echo "gh: HTTP 403" >&2; exit 1; } ;;
  "GET repos/o/r/labels/"*)
    [ -e "$STUB_HOME/label-exists" ] || { echo "gh: HTTP 404" >&2; exit 1; } ;;
  "POST repos/o/r/labels") : ;;
  "GET repos/o/r/pulls/7")
    [ -e "$STUB_HOME/pull.json" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    cat "$STUB_HOME/pull.json" ;;
  "GET repos/o/r/actions/runs?head_sha="*"&status=failure&event=pull_request&per_page=100")
    [ ! -e "$STUB_HOME/runs-fail" ] || { echo "gh: HTTP 403" >&2; exit 1; }
    [ -e "$STUB_HOME/runs.json" ] || echo '{"workflow_runs": []}' >"$STUB_HOME/runs.json"
    cat "$STUB_HOME/runs.json" ;;
  "POST repos/o/r/actions/runs/"*"/rerun")
    [ ! -e "$STUB_HOME/rerun-fails" ] || { echo "gh: HTTP 403" >&2; exit 1; } ;;
  *) echo "stub gh: unhandled $method $path" >&2; exit 64 ;;
esac
STUB
chmod +x "$work/bin/gh"

g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

# lines <file> <from> <to> — write "<file> line <n>" for n in from..to
lines() {
  local n
  mkdir -p "$repo/$(dirname "$1")"
  for ((n = $2; n <= $3; n++)); do echo "$1 line $n"; done >"$repo/$1"
}

commit() { g add -A && g commit -q -m "$1" && g rev-parse HEAD; }

# fresh — a repository whose origin/main holds one commit, with the feature
# branch checked out on top of it, and an empty stub home.
fresh() {
  n=$((${n:-0} + 1))
  repo="$work/repo-$n"
  export STUB_HOME="$work/home-$n"
  mkdir -p "$repo" "$STUB_HOME"
  git -C "$repo" init -q -b main
  lines base.txt 1 40
  commit base >/dev/null
  g update-ref refs/remotes/origin/main HEAD
  g switch -q -c wo/topic
}

# main_moves <file> <count> — origin/main gains a commit the branch does not have
main_moves() {
  g switch -q main
  lines "$1" 1 "$2"
  commit "main moves" >/dev/null
  g update-ref refs/remotes/origin/main HEAD
  g switch -q wo/topic
}

# comment <login> <first line> — the pull request has this one comment, id 55
comment() {
  jq -n --arg u "$1" --arg b "$2" '[{id: 55, user: {login: $u}, body: ($b + "\n\nearlier text")}]' \
    >"$STUB_HOME/comments.json"
}

# pull <state> <head-sha> <labels-json> — the pull request as a re-run reads it
pull() {
  jq -n --arg s "$1" --arg h "$2" --argjson l "$3" '{state: $s, head: {sha: $h}, labels: ($l | map({name: .}))}' \
    >"$STUB_HOME/pull.json"
}

# gate <action> <event-label> <labels-json> [VAR=value …] — run the script on
# the branch's HEAD with an empty write log; sets $out and $rc
gate() {
  local action="$1" event_label="$2" labels="$3"
  shift 3
  : >"$STUB_HOME/calls.log"
  out="$(env PATH="$work/bin:$PATH" REPO_DIR="$repo" REPO=o/r PR=7 BASE_REF=main \
    HEAD_SHA="$(g rev-parse HEAD)" HEAD_REF=wo/topic ACTION="$action" EVENT_LABEL="$event_label" \
    LABELS="$labels" THRESHOLD=10 LABEL=reviewed EXEMPT="dependabot/ fleet-sync/" \
    GITHUB_RUN_ATTEMPT=1 GITHUB_RUN_ID=900 GITHUB_WORKFLOW_REF=o/r/.github/workflows/review-gate.yml@refs/pull/7/merge "$@" \
    bash "$script" 2>&1)"
  rc=$?
}

ok() { echo "ok   - $1"; }
bad() {
  echo "FAIL - $1"
  echo "       rc=$rc out: $(printf '%s' "$out" | tr '\n' '|')"
  echo "       calls: $(tr '\n' '|' <"$STUB_HOME/calls.log")"
  fails=$((fails + 1))
}

# expect <name> <want-rc> <want-verdict-line-grep> [<want-calls>] — <want-calls>
# is the exact write log, `|`-joined; omitted = no write at all
expect() {
  local name="$1" want_rc="$2" want="$3" want_calls="${4:-}" calls
  calls="$(tr '\n' '|' <"$STUB_HOME/calls.log")"
  if [ "$rc" = "$want_rc" ] && grep -qE "$want" <<<"$out" && [ "${calls%|}" = "$want_calls" ]; then
    ok "$name"
  else
    bad "$name (want rc=$want_rc /$want/ calls=[$want_calls])"
  fi
}

# body_has <name> <fixed string> / body_first <name> <first line>
body_has() {
  if grep -qF -- "$2" "$STUB_HOME/body" 2>/dev/null; then ok "$1"; else out="$(cat "$STUB_HOME/body" 2>/dev/null)"; bad "$1 (comment lacks: $2)"; fi
}
body_first() {
  if [ "$(head -n 1 "$STUB_HOME/body" 2>/dev/null)" = "$2" ]; then ok "$1"; else out="$(cat "$STUB_HOME/body" 2>/dev/null)"; bad "$1 (first line is not: $2)"; fi
}

POST_COMMENT="POST repos/o/r/issues/7/comments"
PATCH_COMMENT="PATCH repos/o/r/issues/comments/55"
DELETE_LABEL="DELETE repos/o/r/issues/7/labels/reviewed"

# --- broken input is exit 2 ---------------------------------------------------
fresh; lines a.txt 1 3; commit small >/dev/null
gate opened "" '[]' THRESHOLD=ten
expect "a threshold that is not a number is exit 2" 2 "threshold must be a whole number"
gate opened "" '[]' BASE_REF=
expect "a missing input is exit 2" 2 "BASE_REF is not set"
gate opened "" 'reviewed'
expect "labels that are not a JSON array are exit 2" 2 "LABELS is not a JSON array"
gate opened "" '[]' BASE_REF=nope
expect "a base branch the checkout lacks is exit 2" 2 "origin/nope is not in the checkout"
touch "$STUB_HOME/comments-fail"
gate opened "" '[]'
expect "an unreadable comment list is exit 2, nothing written" 2 "cannot read the comments"

# --- the threshold ------------------------------------------------------------
fresh; lines a.txt 1 10; commit ten >/dev/null
gate opened "" '[]'
expect "10 lines at a threshold of 10 pass, and no comment is written" 0 "PASS small — 10 changed lines"
gate opened "" '[]' THRESHOLD=010
expect "a threshold with a leading zero is decimal" 0 "PASS small — 10 changed lines, threshold 10"

fresh; lines a.txt 1 11; commit eleven >/dev/null
gate opened "" '[]'
expect "11 lines fail, the label is created and the comment posted" 1 "FAIL review-needed — 11 changed lines exceed the threshold 10" \
  "POST repos/o/r/labels|$POST_COMMENT"
body_first "the comment's first line records no reviewed commit" "<!-- review-gate -->"
body_has "the comment says how to pass" "gh pr edit 7 --repo o/r --add-label reviewed"
body_has "the comment gives the count" "**11 行**"

fresh; lines a.txt 1 11; commit eleven >/dev/null
touch "$STUB_HOME/label-exists"; comment "github-actions[bot]" "<!-- review-gate -->"
gate synchronize "" '[]'
expect "a label the repository has is not created, and the gate's comment is edited" 1 "FAIL review-needed" "$PATCH_COMMENT"

gate opened "" '[]' THRESHOLD=11
expect "the same pull request passes a threshold of 11, and its comment is rewritten" 0 "PASS small" "$PATCH_COMMENT"
body_has "the rewritten comment says no review is needed" "review は要らない"

# --- the count is numstat's ---------------------------------------------------
fresh
printf -- '-- a comment\nkept\n++ another\n' >"$repo/sql.txt"; lines gone.txt 1 4; lines old-name.txt 1 30
commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD
printf 'kept\n--- b/base.txt\n+++ b/base.txt\n' >"$repo/sql.txt"       # removes `-- a comment` and `++ another`
g rm -q gone.txt
g mv old-name.txt new-name.txt; echo "one more" >>"$repo/new-name.txt"
printf '\000\001\002binary' >"$repo/blob.bin"
lines dir/added.txt 1 5
commit mixed >/dev/null
want="$(g diff --numstat -M origin/main HEAD | awk '$1 != "-" { s += $1 + $2 } END { print s + 0 }')"
gate opened "" '[]'
if [ "$want" = "14" ] && grep -q ": $want changed lines (additions + deletions)" <<<"$out"; then
  ok "the count equals git diff --numstat's sum ($want) over lines shaped like a file header, a deletion, a rename and a binary"
else
  bad "the count equals git diff --numstat's sum (numstat says $want, expected 14)"
fi

# --- the review mark ----------------------------------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
gate labeled reviewed '["reviewed"]'
expect "the labeled event passes and records its head" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$POST_COMMENT"
body_first "the record is the comment's first line" "<!-- review-gate reviewed-at=$reviewed_at -->"

gate labeled hold '["hold"]'
expect "another label's event does not mark a review" 1 "FAIL review-needed" "POST repos/o/r/labels|$POST_COMMENT"

gate opened "" '["reviewed"]'
expect "a label with no record fails, and the label is removed" 1 "FAIL no-record" "$DELETE_LABEL|$POST_COMMENT"
body_has "the comment says the label was removed" "label \`reviewed\` は外した。"

comment "someone-else" "<!-- review-gate reviewed-at=$reviewed_at -->"
gate synchronize "" '["reviewed"]'
expect "a record in a comment github-actions[bot] did not write is not read" 1 "FAIL no-record" "$DELETE_LABEL|$POST_COMMENT"

# two pushes after the review, 6 lines each: each is under the threshold, and
# together they are over it
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
lines b.txt 1 6; commit "fix 1" >/dev/null
gate synchronize "" '["reviewed"]'
expect "6 lines after the review pass, and the record is kept" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 6 lines changed since" "$PATCH_COMMENT"
body_first "the kept record still names the reviewed commit" "<!-- review-gate reviewed-at=$reviewed_at -->"

lines c.txt 1 6; commit "fix 2" >/dev/null
gate synchronize "" '["reviewed"]'
expect "12 lines after the review fail, counted from the review and not from the last push" 1 \
  "FAIL re-review — 12 lines changed since the review at ${reviewed_at:0:7}" "$DELETE_LABEL|$PATCH_COMMENT"
body_first "a failed re-review drops the record" "<!-- review-gate -->"
body_has "the comment names the diff to review" "git diff ${reviewed_at:0:7} $(g rev-parse --short=7 HEAD)"

touch "$STUB_HOME/delete-fails"
gate synchronize "" '["reviewed"]'
expect "a label that cannot be removed is a warning, and the verdict stands" 1 "could not remove the label" "$DELETE_LABEL|$PATCH_COMMENT"
body_has "the comment then says to remove it by hand" "外してから付け直すこと"

# removing what the review saw counts too
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
lines a.txt 1 18; commit "drop 12 of the reviewed lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "dropping 12 reviewed lines is 12 lines changed since" 1 "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# the threshold is inclusive after a review too
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
lines b.txt 1 10; commit "ten more" >/dev/null
gate synchronize "" '["reviewed"]'
expect "exactly 10 lines after the review pass" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 10 lines changed since" "$PATCH_COMMENT"

# An added blank line is `<path>\t+`, and an added indented line starts with
# that and goes on with a tab. With one more blank line in the file than the
# review saw, the comm of ubuntu-26.04 (uutils 0.10.0) counts every indented
# line of the file twice, on every run: 28 here. GNU's and macOS's count 4.
fresh
go_funcs() { # go_funcs <file> <last> [<first>] — functions f<first, or 1> to f<last>, a blank line after each
  local n
  for ((n = ${3:-1}; n <= $2; n++)); do printf 'func f%d() int {\n\treturn %d\n}\n\n' "$n" "$n"; done >"$repo/$1"
}
go_funcs a.go 12; reviewed_at="$(commit "twelve functions")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
go_funcs a.go 13; commit "one more function" >/dev/null
gate synchronize "" '["reviewed"]'
expect "one more function in a reviewed file is 4 lines changed since, whatever the lines it shares start with" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 4 lines changed since" "$PATCH_COMMENT"
go_funcs a.go 15; commit "two more functions" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and three more functions are 12, which fail" 1 "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# a line counts as often as it repeats
fresh
printf 'same\nsame\nsame\n' >"$repo/a.txt"; lines b.txt 1 20; reviewed_at="$(commit "three copies")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
printf 'same\n' >"$repo/a.txt"; commit "one copy" >/dev/null
gate synchronize "" '["reviewed"]'
expect "dropping two of three equal lines is 2 lines changed since" 0 "and 2 lines changed since" "$PATCH_COMMENT"

# the label taken off by hand withdraws the review
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"; touch "$STUB_HOME/label-exists"
gate unlabeled reviewed '[]'
expect "taking the label off fails the gate again" 1 "FAIL review-needed" "$PATCH_COMMENT"
body_first "and drops the record" "<!-- review-gate -->"

# --- merging the base branch in after a review --------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
main_moves elsewhere.txt 50
g merge -q --no-edit main
lines b.txt 1 4; commit "fix after the merge" >/dev/null
two_dot="$(g diff --numstat "$reviewed_at" HEAD | awk '{ s += $1 + $2 } END { print s + 0 }')"
gate synchronize "" '["reviewed"]'
if [ "$two_dot" = "54" ]; then
  expect "the base's 50 merged-in lines are not counted: 4 lines changed since (git diff <reviewed> <head> is $two_dot)" 0 \
    "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 4 lines changed since" "$PATCH_COMMENT"
else
  bad "the merge fixture should differ by 54 lines two-dot, got $two_dot"
fi

# main_does <message> — commit the work tree as the base branch's next commit;
# call it after `g switch -q main` and the change
main_does() { commit "$1" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g switch -q wo/topic; }
# more_base — the base branch is the work tree as it is now
more_base() { commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g branch -q -f main HEAD; }

# The review saw gone.txt deleted. The base branch then deletes it too, and the
# merge takes the 30 lines out of the pull request's diff. Nobody changed them
# since the review.
fresh; lines gone.txt 1 30; more_base
g rm -q gone.txt; lines a.txt 1 30; reviewed_at="$(commit "delete gone.txt, add a.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; g rm -q gone.txt; main_does "main deletes gone.txt too"
g merge -q --no-edit main
gate synchronize "" '["reviewed"]'
expect "a file that the base branch deletes too, once it is merged in, is 0 lines changed since, not its 30 lines" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"
lines b.txt 1 11; commit "eleven lines after the merge" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and 11 lines after that merge are 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The base branch renames a file that the pull request changes. The merge
# carries the pull request's 6 lines to the new name, where they are the same
# 6 lines.
fresh; lines a.txt 1 30; for ((i = 1; i <= 6; i++)); do echo "added line $i"; done >>"$repo/base.txt"
reviewed_at="$(commit "thirty, and six in base.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; g mv base.txt renamed.txt; main_does "main renames base.txt"
g merge -q --no-edit main
gate synchronize "" '["reviewed"]'
expect "6 lines in a file that the base branch renames are 0 lines changed since, not 6 under each name" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"

# A merge can drop what the base branch did. This one keeps base.txt as the
# review saw it, without the 20 lines that the base added, so the two commits
# are equal and the pull request now takes 20 lines out of the base.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
main_moves base.txt 60
g merge -q --no-commit --no-ff main >/dev/null 2>&1; g checkout -q wo/topic -- base.txt
commit "merge, keeping base.txt as it was" >/dev/null
two_dot="$(g diff --numstat "$reviewed_at" HEAD | awk '{ s += $1 + $2 } END { print s + 0 }')"
gate synchronize "" '["reviewed"]'
if [ "$two_dot" = "0" ]; then
  expect "20 lines of the base that the merge drops are 20 lines changed since (git diff <reviewed> <head> is $two_dot)" 1 \
    "FAIL re-review — 20 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  bad "the fixture's two commits should be equal, and differ by $two_dot lines"
fi

# The pull request and the base branch each take three functions out of a.go,
# and after the merge the pull request puts its own back. Of those 12 lines, 6
# read the same as lines that the base took out (`}` and the blank line).
# Dropping every reviewed line that the base's own diff also prints counts 6
# here.
fresh; go_funcs a.go 12; more_base
go_funcs a.go 12 4; lines a.txt 1 30; reviewed_at="$(commit "drop f1 to f3, add a.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; go_funcs a.go 9; main_does "main drops f10 to f12"
g merge -q --no-edit main >/dev/null
go_funcs a.go 9; commit "put f1 to f3 back" >/dev/null
gate synchronize "" '["reviewed"]'
expect "12 lines that the pull request puts back count, though the base branch took lines that read the same out of the file" 1 \
  "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# A merge with a conflict, resolved to the pull request's side. The reviewed
# commit is then compared as it is: the file that both deleted counts, and so
# does the line of the base that the resolution dropped.
fresh; lines gone.txt 1 30; more_base
g rm -q gone.txt; lines a.txt 1 30; echo "the pull request's line" >>"$repo/base.txt"
reviewed_at="$(commit "delete gone.txt, add a.txt and a line")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; g rm -q gone.txt; echo "the base's line" >>"$repo/base.txt"; main_does "main deletes gone.txt and adds a line"
g merge -q --no-edit main >/dev/null 2>&1
g checkout -q wo/topic -- base.txt; commit "merge, resolved to the pull request's line" >/dev/null
two_dot="$(g diff --numstat "$reviewed_at" HEAD | awk '{ s += $1 + $2 } END { print s + 0 }')"
gate synchronize "" '["reviewed"]'
if [ "$two_dot" = "0" ] && grep -q "does not merge with it cleanly" <<<"$out"; then
  expect "after a merge with a conflict, a file that the base branch deletes too still counts: 31 lines changed since" 1 \
    "FAIL re-review — 31 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  bad "the fixture's merge should have a conflict, and leave the two commits equal"
fi

# git 2.54 calls this merge clean, and commits n2.txt with conflict markers in
# it: the pull request renames t2.txt to n2.txt without 6 lines, and the base
# branch rewrites t2.txt and adds n2.txt as the pull request has it. git says
# CONFLICT only in the messages of merge-tree. Read by its exit code alone,
# the merged tree is this head but for the names in the markers, and the count
# is 4.
fresh; lines t2.txt 1 40; more_base
lines a.txt 1 30; g rm -q t2.txt; for ((i = 7; i <= 40; i++)); do echo "t2.txt line $i"; done >"$repo/n2.txt"
reviewed_at="$(commit "t2.txt becomes n2.txt, without 6 lines")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; g checkout -q "$reviewed_at" -- n2.txt
for ((i = 1; i <= 16; i++)); do echo "rewritten line $i"; done >"$repo/t2.txt"
main_does "main rewrites t2.txt and adds n2.txt"
g merge -q --no-commit --no-ff main >/dev/null 2>&1
{ echo "<<<<<<<< HEAD:n2.txt"; g show "$reviewed_at:n2.txt"; echo "========"; g show main:t2.txt; echo ">>>>>>>> main:t2.txt"; } >"$repo/n2.txt"
rm -f "$repo/t2.txt"; commit "merge, as git 2.54 leaves it" >/dev/null
gate synchronize "" '["reviewed"]'
if grep -q "does not merge with it cleanly" <<<"$out"; then
  expect "a merge that git calls clean, and that leaves conflict markers, is a conflict: a head that holds the markers fails" 1 \
    "FAIL re-review — 41 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  bad "the fixture's merge should print CONFLICT, whatever its exit code"
fi
# With the two sides swapped, git 2.54 merges this fixture into another tree,
# and that alone stops the gate (the next fixture). So the CONFLICT line is
# pinned with a git that merges the two commits in one order whichever way
# round they are given, and so into one tree. Read by its exit code alone, the
# count is then 4 or 19, by the order.
mkdir -p "$work/one-order"
cat >"$work/one-order/git" <<STUB
#!/usr/bin/env bash
n=\$#
case " \$* " in
  *" merge-tree "*)
    if [[ "\${@:n-1:1}" > "\${@:n:1}" ]]; then set -- "\${@:1:n-2}" "\${@:n:1}" "\${@:n-1:1}"; fi ;;
esac
exec "$(command -v git)" "\$@"
STUB
chmod +x "$work/one-order/git"
gate synchronize "" '["reviewed"]' PATH="$work/one-order:$work/bin:$PATH"
if grep -q "with the two sides swapped" <<<"$out"; then
  bad "the one-order git should merge the fixture into one tree both ways"
else
  expect "and it is a conflict where git merges the two commits into one tree both ways: the CONFLICT line is read" 1 \
    "FAIL re-review — 41 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
fi
# git 2.54 prints KONFLIKT for it under this locale. Where the locale is not
# installed, git prints English and the case shows nothing.
gate synchronize "" '["reviewed"]' PATH="$work/one-order:$work/bin:$PATH" LC_ALL=de_DE.UTF-8
expect "the conflict is read where git translates its messages" 1 \
  "FAIL re-review — 41 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# git 2.54 calls this merge clean too, and prints no CONFLICT: the base branch
# renames f.txt to g.txt, and the pull request holds g.txt as that rename
# leaves it, beside f.txt with 12 more lines. The merged tree has g.txt as the
# base has it and no f.txt, so the 12 reviewed lines are gone, and `git merge`
# commits that. Merged with the two sides swapped, the tree has the 12 lines
# in g.txt. Compared with the first tree alone, this head counts 0. A git that
# merges the two into one tree keeps the 12 lines, and the count is then 12.
fresh; lines f.txt 1 40; more_base
lines a.txt 1 30; cp "$repo/f.txt" "$repo/g.txt"; for ((i = 1; i <= 12; i++)); do echo "one more line $i"; done >>"$repo/f.txt"
reviewed_at="$(commit "copy f.txt to g.txt, and 12 more lines in f.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g switch -q main; g mv f.txt g.txt; main_does "main renames f.txt to g.txt"
g merge -q --no-commit --no-ff main >/dev/null 2>&1
rm -f "$repo/f.txt"; g show main:g.txt >"$repo/g.txt"; commit "merge, as git 2.54 leaves it" >/dev/null
gate synchronize "" '["reviewed"]'
if grep -q "with the two sides swapped" <<<"$out"; then
  expect "a merge that git makes into two trees, one for each order of the two sides, is not taken: 12 reviewed lines that the head lost count" 1 \
    "FAIL re-review — 52 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  expect "12 reviewed lines that the head lost in a merge count (this git merges the two commits into one tree)" 1 \
    "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
fi

# --- renames after a review -----------------------------------------------------
# mix <n> — new.txt holds the first <n> of old.txt's 40 lines, then lines of its
# own up to 40; git pairs the two files as a rename from 21 lines on
mix() {
  local n
  for ((n = 1; n <= 40; n++)); do
    if [ "$n" -le "$1" ]; then echo "old.txt line $n"; else echo "new.txt line $n"; fi
  done >"$repo/new.txt"
}
renames() { g diff --summary -M origin/main "$1" | grep -c '^ rename '; }

fresh; lines old.txt 1 40; commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD
g rm -q old.txt; mix 21; reviewed_at="$(commit "old.txt becomes new.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
mix 19; commit "replace two lines" >/dev/null
gate synchronize "" '["reviewed"]'
if [ "$(renames "$reviewed_at") $(renames HEAD)" = "1 0" ]; then
  expect "two replaced lines that end a rename's pairing are 4 lines changed since, not the two whole files" 0 \
    "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 4 lines changed since" "$PATCH_COMMENT"
else
  bad "the fixture's file should be a rename at the review and not at the head"
fi
for ((i = 1; i <= 11; i++)); do echo "extra line $i"; done >>"$repo/new.txt"
commit "add eleven lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with 11 added lines they are 15, which fail" 1 "FAIL re-review — 15 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The line that the review saw added to base.txt counts under both names.
fresh; lines a.txt 1 30; echo "changed" >>"$repo/base.txt"; reviewed_at="$(commit "thirty and one")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g mv base.txt moved.txt; commit "rename only" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a rename alone counts the file's changed line under both names, not the whole file" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 2 lines changed since" "$PATCH_COMMENT"
for ((i = 1; i <= 11; i++)); do echo "extra line $i"; done >>"$repo/moved.txt"
commit "add eleven lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with 11 added lines they are 13, which fail" 1 "FAIL re-review — 13 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The review saw old1.txt renamed to new.txt without its first 6 lines. Then
# old1.txt is back, and old2.txt is renamed to new.txt instead, without its
# first 6 lines, which read the same. git prints the lines that each file lost
# under new.txt. Kept with that path alone (`--src-prefix=b/` and no more),
# the two diffs share them and the count is 0.
fresh; lines old1.txt 1 40
{ head -n 6 "$repo/old1.txt"; for ((i = 7; i <= 40; i++)); do echo "old2.txt line $i"; done; } >"$repo/old2.txt"
commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD
lines a.txt 1 30; g rm -q old1.txt; for ((i = 7; i <= 40; i++)); do echo "old1.txt line $i"; done >"$repo/new.txt"
reviewed_at="$(commit "old1.txt becomes new.txt, without 6 lines")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
lines old1.txt 1 40; g rm -q old2.txt; for ((i = 7; i <= 40; i++)); do echo "old2.txt line $i"; done >"$repo/new.txt"
commit "old2.txt becomes new.txt instead, without the same 6 lines" >/dev/null
gate synchronize "" '["reviewed"]'
if [ "$(renames "$reviewed_at") $(renames HEAD)" = "1 1" ]; then
  expect "6 lines that a file loses as it is renamed onto a path count, though another file lost the same 6 as the review saw it renamed there" 1 \
    "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  bad "the fixture's new.txt should be a rename at the review and at the head"
fi

# --- a file deleted at one of the two commits -----------------------------------
# The review saw base.txt go, all 40 lines. What the file holds after that is
# what changed since: the line that is new, and each of its own lines that is
# back.
fresh; g rm -q base.txt; reviewed_at="$(commit "delete base.txt")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
echo "one line" >"$repo/base.txt"; commit "put one line at the path" >/dev/null
gate synchronize "" '["reviewed"]'
expect "one line put at the path of a file whose deletion was reviewed is 1 line changed since, not the 40 deleted lines twice" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 1 lines changed since" "$PATCH_COMMENT"
lines base.txt 1 10; echo "one line" >>"$repo/base.txt"; commit "put ten of its lines back" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with ten of the file's own lines back they are 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The other way round: the review saw the file cut down, and then it goes.
fresh; lines base.txt 1 5; reviewed_at="$(commit "keep five lines")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g rm -q base.txt; commit "delete the file" >/dev/null
gate synchronize "" '["reviewed"]'
expect "deleting a file that the review saw cut to 5 lines is 5 lines changed since" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 5 lines changed since" "$PATCH_COMMENT"
fresh; lines base.txt 1 11; reviewed_at="$(commit "keep eleven lines")"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
g rm -q base.txt; commit "delete the file" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and deleting one cut to 11 lines is 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# --- a history rewritten after the review -------------------------------------
fresh; lines a.txt 1 30; commit thirty >/dev/null
comment "github-actions[bot]" "<!-- review-gate reviewed-at=0123456789abcdef0123456789abcdef01234567 -->"
gate synchronize "" '["reviewed"]'
expect "a reviewed commit the checkout lacks fails, and the label is removed" 1 "FAIL reviewed-commit-gone" "$DELETE_LABEL|$PATCH_COMMENT"

# --- a small pull request keeps its record ------------------------------------
fresh; lines a.txt 1 5; reviewed_at="$(commit five)"
gate labeled reviewed '["reviewed"]'
expect "a label on a small pull request passes as small, and its head is recorded" 0 "PASS small" "$POST_COMMENT"
body_first "the small pull request's record" "<!-- review-gate reviewed-at=$reviewed_at -->"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
lines b.txt 1 9; commit "grow past the threshold" >/dev/null
gate synchronize "" '["reviewed"]'
expect "grown to 14 lines, 9 of them since the review, it passes as reviewed" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 9 lines changed since" "$PATCH_COMMENT"

fresh; lines a.txt 1 5; reviewed_at="$(commit five)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
gate unlabeled reviewed '[]'
expect "a small pull request whose label is taken off still passes" 0 "PASS small" "$PATCH_COMMENT"
body_first "and its record is dropped" "<!-- review-gate -->"

# --- the red run the label leaves behind ----------------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
jq -n '{workflow_runs: [
  {id: 800, path: ".github/workflows/review-gate.yml"},
  {id: 801, path: ".github/workflows/build.yml"},
  {id: 900, path: ".github/workflows/review-gate.yml"}]}' >"$STUB_HOME/runs.json"
gate labeled reviewed '["reviewed"]'
expect "the labeled run that passes re-runs this workflow's failed run, not another workflow's and not itself" 0 \
  "re-ran run 800" "$POST_COMMENT|POST repos/o/r/actions/runs/800/rerun"
touch "$STUB_HOME/rerun-fails"
gate labeled reviewed '["reviewed"]'
expect "a run that cannot be re-run is a warning that names the command" 0 "gh run rerun 800 --repo o/r" "$POST_COMMENT|POST repos/o/r/actions/runs/800/rerun"
touch "$STUB_HOME/runs-fail"
gate labeled reviewed '["reviewed"]'
expect "failed runs that cannot be listed are a warning, and the verdict stands" 0 "could not list this workflow's failed runs" "$POST_COMMENT"
# with the list unreadable, a run that asks for it says so
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
pull open "$reviewed_at" '["reviewed"]'
gate labeled hold '["hold", "reviewed"]'
if [ "$rc" = 0 ] && ! grep -q "could not list" <<<"$out"; then ok "another label's event that passes lists no runs"; else bad "another label's event that passes lists no runs"; fi
gate labeled reviewed '["reviewed"]' GITHUB_RUN_ATTEMPT=2
if [ "$rc" = 0 ] && ! grep -q "could not list" <<<"$out"; then ok "a re-run of the labeled run lists no runs"; else bad "a re-run of the labeled run lists no runs"; fi

# --- a re-run reads the pull request as it is now -------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
pull open "$reviewed_at" '["reviewed"]'
gate synchronize "" '[]' GITHUB_RUN_ATTEMPT=2
expect "a re-run of the run that failed before the label passes: it reads today's labels, not its event's" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"
pull open "$reviewed_at" '[]'
gate labeled reviewed '["reviewed"]' GITHUB_RUN_ATTEMPT=2
expect "a re-run of the labeled run fails once the label is gone" 1 "FAIL review-needed" "POST repos/o/r/labels|$PATCH_COMMENT"
pull open 0123456789abcdef0123456789abcdef01234567 '["reviewed"]'
gate synchronize "" '[]' GITHUB_RUN_ATTEMPT=2
expect "a re-run for a commit that is no longer the head judges and writes nothing" 0 "now open at 0123456 — nothing was judged"
pull closed "$reviewed_at" '[]'
gate synchronize "" '[]' GITHUB_RUN_ATTEMPT=2
expect "a re-run on a closed pull request judges and writes nothing" 0 "now closed at ${reviewed_at:0:7} — nothing was judged"
rm "$STUB_HOME/pull.json"
gate synchronize "" '[]' GITHUB_RUN_ATTEMPT=2
expect "a re-run that cannot read the pull request is exit 2" 2 "cannot read o/r#7"

# --- exempt head branches -----------------------------------------------------
fresh; lines a.txt 1 30; commit thirty >/dev/null
touch "$STUB_HOME/comments-fail"
gate opened "" '[]' HEAD_REF=fleet-sync/commit-lint
expect "an exempt head branch passes without reading or writing anything" 0 "PASS exempt — the head branch fleet-sync/commit-lint starts with fleet-sync/"
gate opened "" '[]' HEAD_REF=wo/fleet-sync/x
expect "the prefix is matched at the start of the branch name only" 2 "cannot read the comments"
gate opened "" '[]' HEAD_REF=fleet-sync/commit-lint EXEMPT=
expect "an empty exempt list exempts nothing" 2 "cannot read the comments"

[ "$fails" -eq 0 ] || { echo "$fails review-gate case(s) failed"; exit 1; }
echo "all review-gate cases passed"
