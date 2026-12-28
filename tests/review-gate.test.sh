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
#   - a change that the base branch makes too, with the same lines at the same
#     place, adds nothing once the base branch is merged in: a pin that both
#     raise, and a file that both delete;
#   - what the pull request itself takes back then still counts: a pin that
#     both raised, a reviewed line that gave way to the base's as a conflict
#     was resolved, and functions put back that read in part like the ones the
#     base branch took out. So do reviewed lines that the merge lost beside a
#     file that both added, and a file that the pull request deletes and the
#     base branch renames, which the merge keeps;
#   - a small fix after which git no longer pairs a file as a rename, and a
#     rename alone, do not count the whole file as changed since the review,
#     and more than the threshold of changed lines beside either one fails;
#   - a path that holds one renamed file at the review and another file at the
#     head counts both files in full, though `-M` prints the same lines for
#     the path at both commits: another file renamed there, a rename undone
#     with lines left there, and a file renamed onto lines that the review saw
#     added there. A rename undone with nothing left there stays paired;
#   - a file that is deleted at the review and back at the head, or the other
#     way round, counts the lines it holds where it exists and not its base
#     lines twice, and the lines that another file loses as it is renamed onto
#     the deleted file's path still count;
#   - a blank line added to a reviewed file does not make its tab-indented
#     lines count as changed, as the comm of ubuntu-26.04 did;
#   - a record is read only from github-actions[bot]'s comment, and a label
#     without a record fails;
#   - a pull request whose base branch changes after a review is measured
#     against the new one, and the review from the merge base that the gate
#     recorded: the lines that the new base branch brings in count, at the
#     event that changes it and at the first run after it, with the old base
#     branch deleted too, and they stop counting once the new base branch holds
#     them and is merged in. A base branch that only takes in commits of the
#     pull request brings in none;
#   - a record that holds the reviewed commit alone still reads, and counts
#     every line at the event that changes the base branch;
#   - the callers list the `edited` activity type, the one event of a changed
#     base branch;
#   - a FAIL that ends a review takes the label off, and one that could not
#     says so in the comment. A label without a record stays on;
#   - the runs after that FAIL still count the lines changed since the review
#     that it ended, and name its commit, until the next label. That review
#     passes nothing any more: not when the count is back under the threshold,
#     and not when the label is on again without a run that recorded it. A
#     review whose label was taken off by hand is not named;
#   - a pull request or a comment list that cannot be read is exit 2 with
#     nothing written;
#   - a run judges by the labels and the base branch that the pull request has
#     when the run starts, whatever its event carried. A push's run and the
#     label's run on one commit end green in either order. A run that follows
#     the one that took the label off asks for a review, and not for the label
#     again;
#   - no order of those runs passes a commit that was not reviewed: the label
#     alone passes nothing, a label's run records nothing once the label is
#     gone, and the lines pushed after the labelled commit are counted;
#   - the labeled run that passes re-runs this workflow's failed runs on its
#     commit and on the head, and no other workflow's and not itself;
#   - a re-run judges nothing once the head has moved or the pull request is
#     closed.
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
#   pull.json       the pull request as it is now, which `gate` writes before
#                   each run; removing a label takes it out of this file, and
#                   a label that is not there cannot be removed, as on GitHub
#   pull-fails      present = the pull request cannot be read
#   pull-odd        present = the answer for the pull request holds no labels
#   runs.json       the failed runs, each with its head_sha (default: none);
#                   a list is those of the commit that the request names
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
    [ ! -e "$STUB_HOME/delete-fails" ] || { echo "gh: HTTP 403" >&2; exit 1; }
    jq -e --arg l "${path##*/}" 'any(.labels[]; .name == $l)' "$STUB_HOME/pull.json" >/dev/null \
      || { echo "gh: HTTP 404" >&2; exit 1; }
    jq --arg l "${path##*/}" '.labels |= map(select(.name != $l))' "$STUB_HOME/pull.json" >"$STUB_HOME/pull.json.new" \
      && mv "$STUB_HOME/pull.json.new" "$STUB_HOME/pull.json" ;;
  "GET repos/o/r/labels/"*)
    [ -e "$STUB_HOME/label-exists" ] || { echo "gh: HTTP 404" >&2; exit 1; } ;;
  "POST repos/o/r/labels") : ;;
  "GET repos/o/r/pulls/7")
    [ ! -e "$STUB_HOME/pull-fails" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    if [ -e "$STUB_HOME/pull-odd" ]; then jq 'del(.labels)' "$STUB_HOME/pull.json"; else cat "$STUB_HOME/pull.json"; fi ;;
  "GET repos/o/r/actions/runs?head_sha="*"&status=failure&event=pull_request&per_page=100")
    [ ! -e "$STUB_HOME/runs-fail" ] || { echo "gh: HTTP 403" >&2; exit 1; }
    [ -e "$STUB_HOME/runs.json" ] || echo '{"workflow_runs": []}' >"$STUB_HOME/runs.json"
    sha="${path#*head_sha=}"
    jq --arg s "${sha%%&*}" '{workflow_runs: [.workflow_runs[] | select(.head_sha == $s)]}' "$STUB_HOME/runs.json" ;;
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

# record <commit> [<base branch>] — the first line of the gate's comment for a
# review at <commit> while the pull request's base branch is <base branch>
# (default: main), as that branch is now
record() {
  echo "<!-- review-gate reviewed-at=$1 base=${2:-main} merge-base=$(g merge-base "origin/${2:-main}" "$1") -->"
}

# ended <commit> [<base branch>] — the first line of the gate's comment once a
# FAIL has ended that review
ended() { record "$@" | sed 's/ reviewed-at=/ last-reviewed-at=/'; }

# written — the pull request's one comment is the one the gate wrote last
written() {
  jq -n --rawfile b "$STUB_HOME/body" '[{id: 55, user: {login: "github-actions[bot]"}, body: $b}]' \
    >"$STUB_HOME/comments.json"
}

# pull <state> <head-sha> <labels-json> <base branch> — the pull request as it
# is when a run reads it
pull() {
  jq -n --arg s "$1" --arg h "$2" --argjson l "$3" --arg b "$4" \
    '{state: $s, head: {sha: $h}, base: {ref: $b}, labels: ($l | map({name: .}))}' >"$STUB_HOME/pull.json"
}

# gate <action> <event-label> <labels-json> [VAR=value …] — run the script with
# an empty write log; sets $out and $rc. The event is one of a pull request
# into main at the branch's HEAD, and VAR=value changes what it carries
# (BASE_REF=…, HEAD_SHA=…). <labels-json> are the labels that the pull request
# has when the run reads it, and `=` leaves them as the run before left them.
# The pull request is then open, at the branch's HEAD, into the base branch of
# the event, unless one of these says otherwise:
#   NOW_STATE=closed    it is closed
#   NOW_HEAD=<sha>      its head is another commit
#   NOW_BASE=<branch>   its base branch is not the event's any more
gate() {
  local action="$1" event_label="$2" labels="$3" arg now_state=open now_head now_base=main
  shift 3
  now_head="$(g rev-parse HEAD)"
  for arg in "$@"; do
    case "$arg" in BASE_REF=*) now_base="${arg#*=}" ;; esac
  done
  for arg in "$@"; do
    case "$arg" in
      NOW_STATE=*) now_state="${arg#*=}" ;;
      NOW_HEAD=*) now_head="${arg#*=}" ;;
      NOW_BASE=*) now_base="${arg#*=}" ;;
    esac
  done
  [ "$labels" != "=" ] || labels="$(jq -c '[.labels[].name]' "$STUB_HOME/pull.json")"
  pull "$now_state" "$now_head" "$labels" "$now_base"
  : >"$STUB_HOME/calls.log"
  out="$(env PATH="$work/bin:$PATH" REPO_DIR="$repo" REPO=o/r PR=7 BASE_REF=main \
    HEAD_SHA="$(g rev-parse HEAD)" HEAD_REF=wo/topic ACTION="$action" EVENT_LABEL="$event_label" \
    THRESHOLD=10 LABEL=reviewed EXEMPT="dependabot/ fleet-sync/" \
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

# body_has <name> <fixed string> / body_lacks <name> <fixed string> /
# body_first <name> <first line>
body_has() {
  if grep -qF -- "$2" "$STUB_HOME/body" 2>/dev/null; then ok "$1"; else out="$(cat "$STUB_HOME/body" 2>/dev/null)"; bad "$1 (comment lacks: $2)"; fi
}
body_lacks() {
  if [ -s "$STUB_HOME/body" ] && ! grep -qF -- "$2" "$STUB_HOME/body"; then ok "$1"; else out="$(cat "$STUB_HOME/body" 2>/dev/null)"; bad "$1 (comment holds: $2)"; fi
}
body_first() {
  if [ "$(head -n 1 "$STUB_HOME/body" 2>/dev/null)" = "$2" ]; then ok "$1"; else out="$(cat "$STUB_HOME/body" 2>/dev/null)"; bad "$1 (first line is not: $2)"; fi
}

POST_COMMENT="POST repos/o/r/issues/7/comments"
PATCH_COMMENT="PATCH repos/o/r/issues/comments/55"
DELETE_LABEL="DELETE repos/o/r/issues/7/labels/reviewed"
RELABEL="gh pr edit 7 --repo o/r --remove-label reviewed && gh pr edit 7 --repo o/r --add-label reviewed"

# --- broken input is exit 2 ---------------------------------------------------
fresh; lines a.txt 1 3; commit small >/dev/null
gate opened "" '[]' THRESHOLD=ten
expect "a threshold that is not a number is exit 2" 2 "threshold must be a whole number"
gate opened "" '[]' BASE_REF=
expect "a missing input is exit 2" 2 "BASE_REF is not set"
touch "$STUB_HOME/pull-fails"
gate opened "" '[]'
expect "a pull request that cannot be read is exit 2, nothing written" 2 "cannot read o/r#7"
rm "$STUB_HOME/pull-fails"; touch "$STUB_HOME/pull-odd"
gate opened "" '[]'
expect "and so is an answer for it that holds no labels" 2 "does not hold its state, head, labels and base branch"
rm "$STUB_HOME/pull-odd"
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
body_first "the record is the comment's first line, with the base branch and the merge base" "$(record "$reviewed_at")"

gate labeled hold '["hold"]'
expect "another label's event does not mark a review" 1 "FAIL review-needed" "POST repos/o/r/labels|$POST_COMMENT"

gate opened "" '["reviewed"]'
expect "a label with no record fails, and the label stays on" 1 "FAIL no-record" "$POST_COMMENT"
body_first "the comment records no reviewed commit" "<!-- review-gate -->"
body_has "the comment says that the label is still on" "label は外していない。"
body_has "and names the two commands that take it off and add it again" "$RELABEL"

comment "someone-else" "$(record "$reviewed_at")"
gate synchronize "" '["reviewed"]'
expect "a record in a comment github-actions[bot] did not write is not read" 1 "FAIL no-record" "$POST_COMMENT"

# two pushes after the review, 6 lines each: each is under the threshold, and
# together they are over it
comment "github-actions[bot]" "$(record "$reviewed_at")"
lines b.txt 1 6; commit "fix 1" >/dev/null
gate synchronize "" '["reviewed"]'
expect "6 lines after the review pass, and the record is kept" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 6 lines changed since" "$PATCH_COMMENT"
body_first "the kept record is the one that was read" "$(record "$reviewed_at")"

lines c.txt 1 6; commit "fix 2" >/dev/null
gate synchronize "" '["reviewed"]'
expect "12 lines after the review fail, counted from the review and not from the last push" 1 \
  "FAIL re-review — 12 lines changed since the review at ${reviewed_at:0:7}" "$DELETE_LABEL|$PATCH_COMMENT"
body_first "a failed re-review keeps the record as one of a review that ended" "$(ended "$reviewed_at")"
body_has "the comment names the diff to review" "git diff ${reviewed_at:0:7} $(g rev-parse --short=7 HEAD)"

touch "$STUB_HOME/delete-fails"
gate synchronize "" '["reviewed"]'
expect "a label that cannot be removed is a warning, and the verdict stands" 1 "could not remove the label" "$DELETE_LABEL|$PATCH_COMMENT"
body_has "the comment then says to remove it by hand" "外してから付け直すこと"

# removing what the review saw counts too
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
lines a.txt 1 18; commit "drop 12 of the reviewed lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "dropping 12 reviewed lines is 12 lines changed since" 1 "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# the threshold is inclusive after a review too
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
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
comment "github-actions[bot]" "$(record "$reviewed_at")"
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
comment "github-actions[bot]" "$(record "$reviewed_at")"
printf 'same\n' >"$repo/a.txt"; commit "one copy" >/dev/null
gate synchronize "" '["reviewed"]'
expect "dropping two of three equal lines is 2 lines changed since" 0 "and 2 lines changed since" "$PATCH_COMMENT"

# the label taken off by hand withdraws the review
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"; touch "$STUB_HOME/label-exists"
gate unlabeled reviewed '[]'
expect "taking the label off fails the gate again, and the reason names no review" 1 \
  'FAIL review-needed — 30 changed lines exceed the threshold 10 and the label "reviewed" is absent — an agent' "$PATCH_COMMENT"
body_first "and drops the record" "<!-- review-gate -->"

# --- merging the base branch in after a review --------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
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

# --- a change that the base branch makes too ------------------------------------
# more_base — the base branch is the work tree as it is now
more_base() { commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g branch -q -f main HEAD; }
# main_does <message> — the work tree becomes the base branch's next commit;
# called after `g switch -q main` and the change
main_does() { commit "$1" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g switch -q wo/topic; }
# pins <version> [<pull request's line>] [<base's line>] — pins.txt: four pins
# at the version in two places, and lines that stay between them
pins() {
  local n
  for ((n = 1; n <= 30; n++)); do
    case "$n" in
      5 | 6 | 20 | 21) echo "pin $n = $1" ;;
      12) echo "${2:-pins.txt line 12}" ;;
      28) echo "${3:-pins.txt line 28}" ;;
      *) echo "pins.txt line $n" ;;
    esac
  done >"$repo/pins.txt"
}
# both_raise — fresh, with the four pins raised by the reviewed pull request
# and then by the base branch, each with a line of its own in the file, and
# the base branch merged in
both_raise() {
  fresh; pins 13.2; more_base
  pins 13.3 "the pull request's line"; lines a.txt 1 30; reviewed_at="$(commit "raise the pins, add a.txt")"
  comment "github-actions[bot]" "$(record "$reviewed_at")"
  g switch -q main; pins 13.3 "" "the base's line"; main_does "main raises the pins too"
  g merge -q --no-edit main
}

# The shape of wand#293: 8 lines leave the pull request's diff because the base
# branch holds them, and the pull request changes 10 more.
both_raise; lines b.txt 1 10; commit "ten lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "pins that the base branch raises too leave the diff with the merge and do not count: 10 lines changed since, not 18" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 10 lines changed since" "$PATCH_COMMENT"
if grep -q "leaves out 8 reviewed lines, because main makes the same change" <<<"$out"; then ok "and the log says how many it left out"; else bad "and the log says how many it left out"; fi
lines b.txt 1 11; commit "one more" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with one more line they are 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The pull request takes the pins back after the merge. The base branch holds
# them, so the head's diff has the 8 lines the other way round, and they count
# beside the 8 that the review saw.
both_raise; pins 13.2 "the pull request's line" "the base's line"; commit "take the pins back" >/dev/null
gate synchronize "" '["reviewed"]'
expect "pins that the pull request takes back after the merge count as they did: nothing is left out" 1 \
  "FAIL re-review — 16 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# Both raise the pins, to two versions, and the conflict is resolved to the
# base's. The reviewed lines are gone, and nothing is left out.
fresh; pins 13.2; more_base
pins 13.3; lines a.txt 1 30; reviewed_at="$(commit "raise the pins, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; pins 13.4; main_does "main raises the pins further"
g merge -q --no-edit main >/dev/null 2>&1; pins 13.4; lines b.txt 1 3; commit "merge, resolved to the base's pins" >/dev/null
gate synchronize "" '["reviewed"]'
expect "reviewed lines that give way to the base's as a conflict is resolved count: 8, and 3 more" 1 \
  "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

fresh; lines gone.txt 1 30; more_base
g rm -q gone.txt; lines a.txt 1 30; reviewed_at="$(commit "delete gone.txt, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; g rm -q gone.txt; main_does "main deletes gone.txt too"
g merge -q --no-edit main
gate synchronize "" '["reviewed"]'
expect "a file that the base branch deletes too is 0 lines changed since once the base branch is merged in, not its 30 lines" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"

# The pull request and the base branch each take three functions out of a.go,
# and after the merge the pull request puts its own back. Of those 12 lines, 6
# read the same as lines that the base took out (`}` and the blank line).
# Leaving out each reviewed line that the base's own diff prints, wherever it
# prints it, counts 6 here.
fresh; go_funcs a.go 12; more_base
go_funcs a.go 12 4; lines a.txt 1 30; reviewed_at="$(commit "drop f1 to f3, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; go_funcs a.go 9; main_does "main drops f10 to f12"
g merge -q --no-edit main >/dev/null
go_funcs a.go 9; commit "put f1 to f3 back" >/dev/null
gate synchronize "" '["reviewed"]'
expect "12 lines that the pull request puts back count, though the base branch took lines that read the same out of the file" 1 \
  "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The pull request moves f1 to f3 to another file, and the base branch deletes
# them. git merges the two without a conflict, and the head puts back what the
# base branch deleted.
fresh; go_funcs a.go 12; more_base
go_funcs a.go 12 4; go_funcs b.go 3; lines a.txt 1 30; reviewed_at="$(commit "move f1 to f3 to b.go, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; go_funcs a.go 12 4; main_does "main deletes f1 to f3"
g merge -q --no-edit main
gate synchronize "" '["reviewed"]'
expect "12 lines that the pull request moved to another file, and that the base branch deletes, count" 1 \
  "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The base branch renames f.txt to g.txt, and the review saw g.txt as that
# rename leaves it, beside f.txt with 12 more lines. The merge that git 2.54
# makes has no f.txt, and prints no conflict: the 12 lines are gone.
fresh; lines f.txt 1 40; more_base
lines a.txt 1 30; cp "$repo/f.txt" "$repo/g.txt"; for ((i = 1; i <= 12; i++)); do echo "one more line $i"; done >>"$repo/f.txt"
reviewed_at="$(commit "copy f.txt to g.txt, and 12 more lines in f.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; g mv f.txt g.txt; main_does "main renames f.txt to g.txt"
g merge -q --no-commit --no-ff main >/dev/null 2>&1
rm -f "$repo/f.txt"; g show main:g.txt >"$repo/g.txt"; commit "merge, as git 2.54 leaves it" >/dev/null
gate synchronize "" '["reviewed"]'
expect "12 reviewed lines that the merge lost count, and the 40 of the file that both added do not" 1 \
  "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The base branch's own diff without rename pairing holds the deletion of
# base.txt too, and its 40 lines at the new name.
fresh; g rm -q base.txt; lines a.txt 1 30; reviewed_at="$(commit "delete base.txt, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; g mv base.txt renamed.txt; main_does "main renames base.txt"
g merge -q --no-commit --no-ff main >/dev/null 2>&1
g rm -q --cached --ignore-unmatch base.txt; rm -f "$repo/base.txt"; g show main:renamed.txt >"$repo/renamed.txt"
commit "merge, keeping the renamed file" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a file that the review saw deleted, and that the merge keeps under the name the base branch gave it, counts its 40 lines" 1 \
  "FAIL re-review — 40 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The review saw the pull request take 20 lines of the base branch out. The
# branch is built again on the commit before them, so a merge keeps them. Another
# branch holds the reviewed commit, and the checkout has it.
fresh; older="$(g rev-parse HEAD)"; lines base.txt 1 60; more_base
lines base.txt 1 40; lines a.txt 1 30; reviewed_at="$(commit "take 20 lines out, add a.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g branch -q keep; g reset -q --hard "$older"; lines a.txt 1 30; commit "a.txt on the older commit" >/dev/null
gate synchronize "" '["reviewed"]'
expect "20 lines that the review saw taken out, and that a branch built again on an older base commit leaves in, count" 1 \
  "FAIL re-review — 20 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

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
comment "github-actions[bot]" "$(record "$reviewed_at")"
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
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv base.txt moved.txt; commit "rename only" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a rename alone counts the file's changed line under both names, not the whole file" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 2 lines changed since" "$PATCH_COMMENT"
for ((i = 1; i <= 11; i++)); do echo "extra line $i"; done >>"$repo/moved.txt"
commit "add eleven lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with 11 added lines they are 13, which fail" 1 "FAIL re-review — 13 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# --- a rename that the other commit contradicts ---------------------------------
# A file that is renamed and not changed adds no line to a `-M` diff, and one
# that is renamed and changed adds the lines that differ. So in each case here
# that fails, `-M` prints the same lines at the two commits, though new.txt is
# made out of another file at the head. The case checks that count of 0 beside
# the count that taking the rename apart gives.
#
# olds — fresh, with old1.txt and old2.txt, 40 lines each, and gone.txt, 30
# lines, in the base branch too
olds() {
  fresh; lines old1.txt 1 40; lines old2.txt 1 40; lines gone.txt 1 30
  commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g branch -q -f main HEAD
}
# extra <file> <count> — <count> more lines at the end of <file>
extra() {
  local i
  for ((i = 1; i <= $2; i++)); do echo "extra line $i"; done >>"$repo/$1"
}
# main_deletes <file> — origin/main deletes the file, and the branch merges it in
main_deletes() {
  g switch -q main; g rm -q "$1"; commit "main deletes $1" >/dev/null
  g update-ref refs/remotes/origin/main HEAD; g switch -q wo/topic
  g merge -q --no-edit main
}
# apart <count> <count with every rename paired> — the gate's line when taking
# the contradicted renames apart gives the count
apart() { echo "$1 lines changed since \\($2 with every rename paired, $1 with the contradicted ones taken apart"; }

olds; lines a.txt 1 30; g mv old1.txt new.txt; reviewed_at="$(commit "old1.txt becomes new.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv new.txt old1.txt; g mv old2.txt new.txt; commit "old2.txt becomes new.txt instead" >/dev/null
gate synchronize "" '["reviewed"]'
expect "another file renamed to the path that the review saw a rename to counts both files, though neither rename changes a line" 1 \
  "$(apart 160 0)" "$DELETE_LABEL|$PATCH_COMMENT"

olds; lines a.txt 1 30; g mv old1.txt new.txt; extra new.txt 2; reviewed_at="$(commit "old1.txt becomes new.txt, with two lines")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv new.txt old1.txt; lines old1.txt 1 40; g mv old2.txt new.txt; extra new.txt 2
commit "old2.txt becomes new.txt instead, with the same two lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and so it does when both renames add the same two lines" 1 \
  "$(apart 160 0)" "$DELETE_LABEL|$PATCH_COMMENT"

olds; lines a.txt 1 30; g mv old1.txt new.txt; extra new.txt 12; reviewed_at="$(commit "old1.txt becomes new.txt, with twelve lines")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
lines old1.txt 1 40; : >"$repo/new.txt"; extra new.txt 12; commit "undo the rename, and leave the twelve lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a rename undone, with the lines it added left at the new path, counts the file under both names" 1 \
  "$(apart 80 0)" "$DELETE_LABEL|$PATCH_COMMENT"

# The other way round: the review saw twelve lines added at new.txt, and the
# head renames old1.txt onto them.
olds; lines a.txt 1 30; extra new.txt 12; reviewed_at="$(commit "twelve lines at new.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv -f old1.txt new.txt; extra new.txt 12; commit "old1.txt becomes new.txt, and keeps the twelve lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a file renamed onto lines that the review saw added at the path counts under both names too" 1 \
  "$(apart 80 0)" "$DELETE_LABEL|$PATCH_COMMENT"

# No file at the new path contradicts nothing.
olds; lines a.txt 1 30; g mv old1.txt new.txt; extra new.txt 2; reviewed_at="$(commit "old1.txt becomes new.txt, with two lines")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv new.txt old1.txt; lines old1.txt 1 40; commit "undo the rename" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a rename undone with nothing left at the new path stays paired: the two lines it had added are what changed" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 2 lines changed since" "$PATCH_COMMENT"

# The first and the third case again, in a pull request that also deletes
# gone.txt, after the base branch deletes gone.txt too and is merged in. The 30
# lines of gone.txt are in the counts with rename pairing, and the count without
# it leaves them out and is the smaller.
olds; lines a.txt 1 30; g rm -q gone.txt; g mv old1.txt new.txt; reviewed_at="$(commit "old1.txt becomes new.txt, gone.txt goes")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
main_deletes gone.txt
g mv new.txt old1.txt; g mv old2.txt new.txt; commit "old2.txt becomes new.txt instead" >/dev/null
gate synchronize "" '["reviewed"]'
expect "another file renamed to the path still counts after the base branch is merged in" 1 \
  "160 lines changed since \\(30 with every rename paired, 190 with the contradicted ones taken apart, 160 with none paired\\)" "$DELETE_LABEL|$PATCH_COMMENT"

olds; lines a.txt 1 30; g rm -q gone.txt; g mv old1.txt new.txt; extra new.txt 12
reviewed_at="$(commit "old1.txt becomes new.txt, with twelve lines, gone.txt goes")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
main_deletes gone.txt
lines old1.txt 1 40; : >"$repo/new.txt"; extra new.txt 12; commit "undo the rename, and leave the twelve lines" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and so does a rename undone with its added lines left at the new path" 1 \
  "80 lines changed since \\(30 with every rename paired, 110 with the contradicted ones taken apart, 80 with none paired\\)" "$DELETE_LABEL|$PATCH_COMMENT"

# In a patch git ends the path of a file whose name holds a space with a tab,
# and quotes a path that holds a quote. The lines of a rename are taken by the
# paths of the list of files, where git does the second and not the first.
fresh; lines "old one.txt" 1 40; lines 'old "two".txt' 1 40
commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD
lines a.txt 1 30; g mv "old one.txt" "new name.txt"; reviewed_at="$(commit "the first becomes new name.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g mv "new name.txt" "old one.txt"; g mv 'old "two".txt' "new name.txt"; commit "the second becomes new name.txt instead" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a rename is taken apart whatever its paths hold: a space, which git ends with a tab in a patch, and a quote, which it quotes" 1 \
  "$(apart 160 0)" "$DELETE_LABEL|$PATCH_COMMENT"

# --- a file deleted at one of the two commits -----------------------------------
# The review saw base.txt go, all 40 lines. What the file holds after that is
# what changed since: the line that is new, and each of its own lines that is
# back.
fresh; g rm -q base.txt; reviewed_at="$(commit "delete base.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
echo "one line" >"$repo/base.txt"; commit "put one line at the path" >/dev/null
gate synchronize "" '["reviewed"]'
expect "one line put at the path of a file whose deletion was reviewed is 1 line changed since, not the 40 deleted lines twice" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 1 lines changed since" "$PATCH_COMMENT"
lines base.txt 1 10; echo "one line" >>"$repo/base.txt"; commit "put ten of its lines back" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and with ten of the file's own lines back they are 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# The other way round: the review saw the file cut down, and then it goes.
fresh; lines base.txt 1 5; reviewed_at="$(commit "keep five lines")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g rm -q base.txt; commit "delete the file" >/dev/null
gate synchronize "" '["reviewed"]'
expect "deleting a file that the review saw cut to 5 lines is 5 lines changed since" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 5 lines changed since" "$PATCH_COMMENT"
fresh; lines base.txt 1 11; reviewed_at="$(commit "keep eleven lines")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g rm -q base.txt; commit "delete the file" >/dev/null
gate synchronize "" '["reviewed"]'
expect "and deleting one cut to 11 lines is 11, which fail" 1 "FAIL re-review — 11 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"

# A file renamed onto the deleted file's path is another file. git prints the
# lines it loses on the way under that path, and here they read like the
# deleted file's own: kept.txt starts with a copy of gone.txt. Printing the
# deleted file's lines under the same key and no more (`--src-prefix=b/`)
# counts 0 here.
fresh
lines gone.txt 1 30
{ cat "$repo/gone.txt"; for ((i = 1; i <= 60; i++)); do echo "kept.txt line $i"; done; } >"$repo/kept.txt"
commit "more base" >/dev/null; g update-ref refs/remotes/origin/main HEAD; g branch -q -f main HEAD
g rm -q gone.txt; reviewed_at="$(commit "delete gone.txt")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g switch -q main; g rm -q gone.txt; commit "main deletes gone.txt too" >/dev/null
g update-ref refs/remotes/origin/main HEAD; g switch -q wo/topic
g merge -q --no-edit main
g mv kept.txt gone.txt
for ((i = 1; i <= 60; i++)); do echo "kept.txt line $i"; done >"$repo/gone.txt"
commit "rename kept.txt onto the path, without its first 30 lines" >/dev/null
gate synchronize "" '["reviewed"]'
if [ "$(renames HEAD)" = "1" ]; then
  expect "30 lines that a file loses as it is renamed onto the path of a deleted file count, though the deleted file had the same lines" 1 \
    "FAIL re-review — 60 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
else
  bad "the fixture's kept.txt should be a rename onto gone.txt at the head"
fi

# --- a history rewritten after the review -------------------------------------
fresh; lines a.txt 1 30; commit thirty >/dev/null
gone="reviewed-at=0123456789abcdef0123456789abcdef01234567 base=main merge-base=$(g rev-parse origin/main)"
comment "github-actions[bot]" "<!-- review-gate $gone -->"; touch "$STUB_HOME/label-exists"
gate synchronize "" '["reviewed"]'
expect "a reviewed commit the checkout lacks fails, and the label is removed" 1 "FAIL reviewed-commit-gone" "$DELETE_LABEL|$PATCH_COMMENT"
written
gate edited "" =
expect "the run after it asks for a review of the whole diff" 1 \
  'FAIL review-needed — 30 changed lines exceed the threshold 10 and the label "reviewed" is absent — an agent' "$PATCH_COMMENT"
body_first "and keeps the commit on record" "<!-- review-gate last-$gone -->"

# --- a small pull request keeps its record ------------------------------------
fresh; lines a.txt 1 5; reviewed_at="$(commit five)"
gate labeled reviewed '["reviewed"]'
expect "a label on a small pull request passes as small, and its head is recorded" 0 "PASS small" "$POST_COMMENT"
body_first "the small pull request's record" "$(record "$reviewed_at")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
lines b.txt 1 9; commit "grow past the threshold" >/dev/null
gate synchronize "" '["reviewed"]'
expect "grown to 14 lines, 9 of them since the review, it passes as reviewed" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 9 lines changed since" "$PATCH_COMMENT"

fresh; lines a.txt 1 5; reviewed_at="$(commit five)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
gate unlabeled reviewed '[]'
expect "a small pull request whose label is taken off still passes" 0 "PASS small" "$PATCH_COMMENT"
body_first "and its record is dropped" "<!-- review-gate -->"

# --- the review that a FAIL ended ----------------------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"; touch "$STUB_HOME/label-exists"
lines b.txt 1 12; commit "twelve more" >/dev/null
gate synchronize "" '["reviewed"]'
written
gate edited "" =
expect "the run after the one that ended a review names its commit and the 12 lines changed since" 1 \
  "FAIL review-needed — 42 changed lines .*; 12 lines changed since the review at ${reviewed_at:0:7} — an agent" "$PATCH_COMMENT"
body_first "and keeps the record of the ended review" "$(ended "$reviewed_at")"
body_has "its comment gives both counts: the whole pull request's" "**42 行**"
body_has "and the one since the review" "\`${reviewed_at:0:7}\` の時点）の後に変わった行が **12 行**ある。"
body_has "and it names the diff to review" "git diff ${reviewed_at:0:7} $(g rev-parse --short=7 HEAD)"
written
lines b.txt 1 3; commit "nine of them dropped" >/dev/null
gate synchronize "" =
expect "3 lines since an ended review do not pass: the label is gone" 1 \
  "FAIL review-needed — 33 changed lines .*; 3 lines changed since the review at ${reviewed_at:0:7}" "$PATCH_COMMENT"
written
gate synchronize "" '["reviewed"]'
expect "the label back on does not make the ended review count" 1 "FAIL no-record" "$PATCH_COMMENT"
body_first "and the ended review stays on record" "$(ended "$reviewed_at")"
written
lines b.txt 1 12; again="$(commit "twelve again")"
gate labeled reviewed =
expect "the label's run records the next review" 0 "PASS reviewed — reviewed at ${again:0:7}, and 0 lines changed since" "$PATCH_COMMENT"
body_first "in place of the ended one" "$(record "$again")"

# The pull request shrinks under the threshold and grows again.
fresh; lines a.txt 1 9; reviewed_at="$(commit nine)"
comment "github-actions[bot]" "$(ended "$reviewed_at")"; touch "$STUB_HOME/label-exists"
gate synchronize "" '[]'
expect "a small pull request passes after a review that ended" 0 "PASS small — 9 changed lines" "$PATCH_COMMENT"
body_first "and keeps its record as it was" "$(ended "$reviewed_at")"
written
lines b.txt 1 4; commit "four more" >/dev/null
gate synchronize "" =
expect "grown past the threshold, it fails and counts since that review" 1 \
  "FAIL review-needed — 13 changed lines .*; 4 lines changed since the review at ${reviewed_at:0:7}" "$PATCH_COMMENT"

# --- the red run the label leaves behind ----------------------------------------
# failed_runs <commit>:<run id>:<workflow file> … — the failed runs
failed_runs() {
  printf '%s\n' "$@" | jq -Rn '{workflow_runs: [inputs | split(":")
    | {head_sha: .[0], id: (.[1] | tonumber), path: (".github/workflows/" + .[2])}]}' >"$STUB_HOME/runs.json"
}

fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
failed_runs "$reviewed_at:800:review-gate.yml" "$reviewed_at:801:build.yml" "$reviewed_at:900:review-gate.yml" \
  "0123456789abcdef0123456789abcdef01234567:802:review-gate.yml"
gate labeled reviewed '["reviewed"]'
expect "the labeled run that passes re-runs this workflow's failed run on its commit, not another workflow's, not itself and not another commit's" 0 \
  "re-ran run 800" "$POST_COMMENT|POST repos/o/r/actions/runs/800/rerun"
touch "$STUB_HOME/rerun-fails"
gate labeled reviewed '["reviewed"]'
expect "a run that cannot be re-run is a warning that names the command" 0 "gh run rerun 800 --repo o/r" "$POST_COMMENT|POST repos/o/r/actions/runs/800/rerun"
touch "$STUB_HOME/runs-fail"
gate labeled reviewed '["reviewed"]'
expect "failed runs that cannot be listed are a warning, and the verdict stands" 0 "could not list this workflow's failed runs" "$POST_COMMENT"
# with the list unreadable, a run that asks for it says so
comment "github-actions[bot]" "$(record "$reviewed_at")"
gate labeled hold '["hold", "reviewed"]'
if [ "$rc" = 0 ] && ! grep -q "could not list" <<<"$out"; then ok "another label's event that passes lists no runs"; else bad "another label's event that passes lists no runs"; fi
gate labeled reviewed '["reviewed"]' GITHUB_RUN_ATTEMPT=2
if [ "$rc" = 0 ] && ! grep -q "could not list" <<<"$out"; then ok "a re-run of the labeled run lists no runs"; else bad "a re-run of the labeled run lists no runs"; fi

# --- a re-run -------------------------------------------------------------------
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
gate synchronize "" '["reviewed"]' GITHUB_RUN_ATTEMPT=2
expect "a re-run of the run that failed before the label passes" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"
gate labeled reviewed '[]' GITHUB_RUN_ATTEMPT=2
expect "a re-run of the labeled run fails once the label is gone" 1 "FAIL review-needed" "POST repos/o/r/labels|$PATCH_COMMENT"
gate synchronize "" '["reviewed"]' GITHUB_RUN_ATTEMPT=2 NOW_HEAD=0123456789abcdef0123456789abcdef01234567
expect "a re-run for a commit that is no longer the head judges and writes nothing" 0 "now open at 0123456 — nothing was judged"
gate synchronize "" '[]' GITHUB_RUN_ATTEMPT=2 NOW_STATE=closed
expect "a re-run on a closed pull request judges and writes nothing" 0 "now closed at ${reviewed_at:0:7} — nothing was judged"

# --- runs that start together -----------------------------------------------------
# An event carries the labels that the pull request had when GitHub made the
# event. Its run starts seconds later, behind the runs that were waiting, and
# by then a label is added or an earlier run has taken it off. Each case here
# is a sequence of runs on one pull request: `=` gives a run the labels as the
# run before left them, and `written` the comment that it wrote. LABELS is
# what the reusable handed the script from the event before the script read
# the pull request itself, and here it shows that the event's labels decide
# nothing.

# A push and the label in the same second: two runs on one commit, and the
# push's event has no label. The label's run goes first.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
gate labeled reviewed '["reviewed"]'
written
gate synchronize "" = LABELS='[]'
expect "the push's run that follows the label's run on its commit passes, though its event has no label" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"
body_first "and it keeps the record that the label's run wrote" "$(record "$reviewed_at")"

# The same two runs the other way round: the label is on, and nothing is
# recorded yet.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
gate synchronize "" '["reviewed"]'
expect "the push's run that goes before the label's run fails, and leaves the label on" 1 "FAIL no-record" "$POST_COMMENT"
body_has "its comment says to wait for the label's run" "label が始めた run が記録を書き、この check を走り直す。"
written
failed_runs "$reviewed_at:800:review-gate.yml"
gate labeled reviewed =
expect "the label's run then finds the label, records its commit and re-runs the push's run" 0 \
  "re-ran run 800, which had failed on ${reviewed_at:0:7}" "$PATCH_COMMENT|POST repos/o/r/actions/runs/800/rerun"
written
gate synchronize "" = LABELS='[]' GITHUB_RUN_ATTEMPT=2
expect "and that re-run passes" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$PATCH_COMMENT"

# A push of 12 lines after a review, and a new body right after the push: the
# event of the edit still carries the label that the push's run takes off.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"; touch "$STUB_HOME/label-exists"
lines b.txt 1 12; commit "twelve more" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a push of 12 lines after the review fails, and its run takes the label off" 1 "FAIL re-review — 12 lines changed since" "$DELETE_LABEL|$PATCH_COMMENT"
written
gate edited "" = LABELS='["reviewed"]'
expect "the run of an edit that follows asks for a review, though its event still has the label" 1 \
  "FAIL review-needed — 42 changed lines .*; 12 lines changed since the review at ${reviewed_at:0:7}" "$PATCH_COMMENT"
body_lacks "and its comment does not say to take the label off and add it again" "--remove-label"

# No order of the runs passes a commit that was not reviewed.
# The label alone passes nothing, however often a run reads it.
fresh; lines a.txt 1 30; commit thirty >/dev/null
gate synchronize "" '["reviewed"]'
written
gate edited "" =
expect "a second run on a label without a record fails as the first did" 1 "FAIL no-record" "$PATCH_COMMENT"
body_first "and still records no reviewed commit" "<!-- review-gate -->"

# The label is taken off again before its run starts.
fresh; lines a.txt 1 30; commit thirty >/dev/null
gate labeled reviewed '[]' LABELS='["reviewed"]'
expect "the label's run fails once the label is gone, though its event has the label" 1 \
  "FAIL review-needed" "POST repos/o/r/labels|$POST_COMMENT"
body_first "and it records no reviewed commit" "<!-- review-gate -->"

# The label is put on one commit, and a push of 12 lines follows before any
# run starts. The push's run goes first.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"; lines b.txt 1 12; pushed="$(commit "twelve more")"
gate synchronize "" '["reviewed"]'
expect "the run of a push that follows the label fails when it goes before the label's run" 1 "FAIL no-record" "$POST_COMMENT"
# The label that the comment asks for lands on the head, whichever run wrote it.
gate opened "" '["reviewed"]' HEAD_SHA="$reviewed_at"
body_has "a late run of the commit before the push names the head as the commit to review" "\`${pushed:0:7}\` の時点の差分を review する"
written
failed_runs "$pushed:810:review-gate.yml"
gate labeled reviewed = HEAD_SHA="$reviewed_at"
expect "the label's run then re-runs the failed run on the head, which is not its own commit" 0 \
  "re-ran run 810, which had failed on ${pushed:0:7}" "$PATCH_COMMENT|POST repos/o/r/actions/runs/810/rerun"
body_first "and records the commit of its event, not the head" "$(record "$reviewed_at")"
written
gate synchronize "" = GITHUB_RUN_ATTEMPT=2
expect "the re-run counts the 12 lines that the review did not see, and fails" 1 \
  "FAIL re-review — 12 lines changed since the review at ${reviewed_at:0:7}" "$DELETE_LABEL|$PATCH_COMMENT"

# --- a base branch that changes after a review ----------------------------------
# stacked <count> — fresh, with origin/parent one commit of <count> lines ahead
# of origin/main, and the feature branch on top of it: a pull request into
# parent that `gh pr edit --base main` turns into one into main
stacked() {
  fresh
  g switch -q -c parent; lines parent.txt 1 "$1"; commit "parent" >/dev/null
  g update-ref refs/remotes/origin/parent HEAD
  g switch -q -C wo/topic
}
# lands — parent is squash-merged into main and deleted, as GitHub does it
# before it gives the pull requests into parent the base branch main
lands() {
  g switch -q main; g checkout -q parent -- parent.txt; commit "parent (squashed)" >/dev/null
  g update-ref refs/remotes/origin/main HEAD; g update-ref -d refs/remotes/origin/parent
  g switch -q wo/topic
}
# moved <count> — the gate's line for a count taken across a change of the base branch
moved() { echo "$1 lines changed since the review at ${reviewed_at:0:7}, with the base branch changed from parent to main"; }

# Without a label the whole pull request is counted against the base branch of
# the event, so the event that changes the base branch is all it takes.
stacked 40; lines a.txt 1 2; commit "two lines" >/dev/null
gate opened "" '[]' BASE_REF=parent
expect "2 lines on a parent branch of 40 pass while the parent is the base branch" 0 "PASS small — 2 changed lines"
gate edited "" '[]' BASE_WAS=parent
expect "and fail at the event that makes main the base branch: 42 lines" 1 "FAIL review-needed — 42 changed lines" \
  "POST repos/o/r/labels|$POST_COMMENT"

# The review saw 30 lines against parent. Against main the pull request holds
# parent's 40 lines too, at the same commit.
stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
gate labeled reviewed '["reviewed"]' BASE_REF=parent
expect "a label on a pull request into another branch than main passes" 0 "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since" "$POST_COMMENT"
body_first "and its record names that branch and the merge base with it" "$(record "$reviewed_at" parent)"
written
gate edited "" '["reviewed"]' BASE_WAS=parent
expect "the event that changes the base branch counts the 40 lines that the review did not see" 1 \
  "FAIL re-review — $(moved 40)" "$DELETE_LABEL|$PATCH_COMMENT"
body_first "the failed re-review keeps the base branch that the review saw on record" "$(ended "$reviewed_at" parent)"
body_has "the comment names both base branches" "base が \`parent\` から \`main\` に替わった"
body_has "and sends the reviewer to the whole diff, not to git diff <reviewed> <head>" "この pull request の今の差分を review する"
written; touch "$STUB_HOME/label-exists"
gate edited "" =
expect "the run after it still says that the base branch changed, and counts the 40 lines" 1 \
  "FAIL review-needed — 70 changed lines .*; $(moved 40) — an agent other than the author reviews the diff" "$PATCH_COMMENT"
body_has "its comment names both base branches" "base が \`parent\` から \`main\` に替わった"
body_has "and sends the reviewer to the whole diff too" "この pull request の今の差分を review する"

# The record is what finds the change, not the event: here the first run after
# it is a push's.
stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at" parent)"
lines b.txt 1 3; commit "fix" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a push after the base branch changed counts them too, with its own 3 lines" 1 \
  "FAIL re-review — $(moved 43)" "$DELETE_LABEL|$PATCH_COMMENT"

# Under the threshold the record stays as it was read, so the lines that the
# new base branch brought in keep counting.
stacked 6; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at" parent)"; kept="$(record "$reviewed_at" parent)"
gate edited "" '["reviewed"]' BASE_WAS=parent
expect "6 lines that a new base branch brings in pass" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 6 lines changed since, with the base branch changed from parent to main" "$PATCH_COMMENT"
body_first "and the record still names the base branch that the review saw" "$kept"
written
lines b.txt 1 5; commit "five more" >/dev/null
gate synchronize "" '["reviewed"]'
expect "5 more lines after that are 11 since the review, which fail" 1 "FAIL re-review — $(moved 11)" "$DELETE_LABEL|$PATCH_COMMENT"

# GitHub changes the base branch itself when parent is merged and deleted. The
# checkout then has no origin/parent, and the recorded merge base is all that
# says what the review saw.
stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at" parent)"
lands
gate edited "" '["reviewed"]' BASE_WAS=parent
expect "a parent that is squash-merged and deleted leaves its 40 lines in the pull request's diff, and they count" 1 \
  "FAIL re-review — $(moved 40)" "$DELETE_LABEL|$PATCH_COMMENT"
body_has "the comment says that merging the new base branch in takes such lines out" "先に \`main\` を merge する"
g merge -q --no-edit main
gate synchronize "" '["reviewed"]'
expect "with main merged in, the diff is the one that the review saw: 0 lines changed since" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since, with the base branch changed from parent to main" "$PATCH_COMMENT"

# The other way round: the review saw parent's 40 lines in a pull request into
# main, and parent, the new base branch, holds them.
stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"
gate edited "" '["reviewed"]' BASE_REF=parent BASE_WAS=main
expect "the lines that leave the pull request's diff with the new base branch count as well" 1 \
  "FAIL re-review — 40 lines changed since the review at ${reviewed_at:0:7}, with the base branch changed from main to parent" "$DELETE_LABEL|$PATCH_COMMENT"

# While the base branch is the one that the review saw, the reviewed commit is
# measured against it as it is, and the recorded merge base is not read. Here
# main takes in the pull request's first commit as it is: both merge bases
# move, and its 20 lines leave both diffs. Measured from the recorded merge
# base they would count as 20 lines that left the pull request.
fresh; lines a.txt 1 20; first="$(commit twenty)"; lines b.txt 1 30; reviewed_at="$(commit "thirty more")"
comment "github-actions[bot]" "$(record "$reviewed_at")"
g update-ref refs/remotes/origin/main "$first"
lines c.txt 1 3; commit "fix" >/dev/null
gate synchronize "" '["reviewed"]'
expect "a base branch that takes in a commit of the pull request brings in no line: 3 lines changed since" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 3 lines changed since \(threshold 10\)" "$PATCH_COMMENT"

# An `edited` event that leaves the base branch alone is a new title or body.
fresh; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "$(record "$reviewed_at")"; touch "$STUB_HOME/label-exists"
gate edited "" '["reviewed"]'
expect "a new title on a reviewed pull request is judged as a push is: it passes" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since \(threshold 10\)" "$PATCH_COMMENT"
gate edited "" '[]'
expect "and a new title on a pull request that needs a review does not pass it" 1 "FAIL review-needed — 30 changed lines" "$PATCH_COMMENT"

# A record that holds the commit alone: the gate wrote those before it
# recorded the base branch.
stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
gate edited "" '["reviewed"]' BASE_REF=parent
expect "a record without a base branch reads as a review against the base branch as it is" 0 \
  "PASS reviewed — reviewed at ${reviewed_at:0:7}, and 0 lines changed since \(threshold 10\)" "$PATCH_COMMENT"
body_first "and is written back as it was read" "<!-- review-gate reviewed-at=$reviewed_at -->"
gate edited "" '["reviewed"]' BASE_WAS=parent
expect "at the event that changes the base branch, all 70 lines of the pull request count" 1 \
  "FAIL re-review — $(moved 70)" "$DELETE_LABEL|$PATCH_COMMENT"

stacked 4; lines a.txt 1 5; reviewed_at="$(commit five)"
comment "github-actions[bot]" "<!-- review-gate reviewed-at=$reviewed_at -->"
gate edited "" '["reviewed"]' BASE_WAS=parent
expect "a small pull request with such a record still passes at that event" 0 "PASS small — 9 changed lines" "$PATCH_COMMENT"
body_first "and its record becomes one of a review that saw no line" "<!-- review-gate reviewed-at=$reviewed_at base=parent merge-base=$reviewed_at -->"
written
lines b.txt 1 2; commit "two more" >/dev/null
gate synchronize "" '["reviewed"]'
expect "so every line counts once it grows past the threshold" 1 "FAIL re-review — $(moved 11)" "$DELETE_LABEL|$PATCH_COMMENT"

# A run whose event names a base branch that the pull request has no more: it
# started after the base branch changed, or it is a re-run.
stacked 40; lines a.txt 1 2; commit "two lines" >/dev/null
gate opened "" '[]' BASE_REF=parent NOW_BASE=main
expect "a run whose event saw 2 lines against parent fails the 42 against main, the base branch now" 1 \
  "FAIL review-needed — 42 changed lines" "POST repos/o/r/labels|$POST_COMMENT"

stacked 40; lines a.txt 1 30; reviewed_at="$(commit thirty)"
gate labeled reviewed '["reviewed"]' BASE_REF=parent NOW_BASE=main
expect "the labeled run records the base branch of its event, and counts the 40 lines that main brings in" 1 \
  "FAIL re-review — $(moved 40)" "$DELETE_LABEL|$POST_COMMENT"
g update-ref -d refs/remotes/origin/parent
gate labeled reviewed '["reviewed"]' BASE_REF=parent NOW_BASE=main GITHUB_RUN_ATTEMPT=2
expect "and its re-run is exit 2 with nothing written once that branch is deleted" 2 "origin/parent, the base branch when the label was added, is not in the checkout"

# --- exempt head branches -----------------------------------------------------
fresh; lines a.txt 1 30; commit thirty >/dev/null
touch "$STUB_HOME/comments-fail"
gate opened "" '[]' HEAD_REF=fleet-sync/commit-lint
expect "an exempt head branch passes without reading or writing anything" 0 "PASS exempt — the head branch fleet-sync/commit-lint starts with fleet-sync/"
gate opened "" '[]' HEAD_REF=wo/fleet-sync/x
expect "the prefix is matched at the start of the branch name only" 2 "cannot read the comments"
gate opened "" '[]' HEAD_REF=fleet-sync/commit-lint EXEMPT=
expect "an empty exempt list exempts nothing" 2 "cannot read the comments"

# --- the callers ----------------------------------------------------------------
# A pull request whose base branch changes gets no other event than `edited`,
# and a caller that does not list it leaves the verdict of the old base branch
# standing. The reusable hands the script the base branch before the event.
out=""; rc=0; : >"$STUB_HOME/calls.log"
for caller in fleet/review-gate.yml .github/workflows/self-review-gate.yml; do
  if grep -Eq '^    types: \[([a-z_]+, )*edited(, [a-z_]+)*\]$' "$root/$caller"; then
    ok "$caller runs on the edited activity type"
  else
    bad "$caller runs on the edited activity type"
  fi
done
# shellcheck disable=SC2016  # the pattern is the workflow's literal expression
if grep -Fq 'BASE_WAS: ${{ github.event.changes.base.ref.from }}' "$root/.github/workflows/review-gate.yml"; then
  ok "the reusable passes the base branch before the event as BASE_WAS"
else
  bad "the reusable passes the base branch before the event as BASE_WAS"
fi
# The event's labels are old when the run starts, and the script reads the
# pull request's own.
if grep -Fq 'github.event.pull_request.labels' "$root/.github/workflows/review-gate.yml"; then
  bad "the reusable hands the script no labels of the event"
else
  ok "the reusable hands the script no labels of the event"
fi

[ "$fails" -eq 0 ] || { echo "$fails review-gate case(s) failed"; exit 1; }
echo "all review-gate cases passed"
