#!/usr/bin/env bash
# Table-test scripts/go-toolchain-bump.sh — the orchestrator that raises the
# toolchain line of the fleet's go.mod files, one pull request per repo. Runs
# the REAL script (drift-free) with the REAL rewriter beside it, against a
# stubbed `gh` and `curl` on PATH (the fleet-repin.test.sh pattern). The
# lander is a stub: it has its own table (tests/fleet-branch-land.test.sh),
# and here it records what it was handed. Needs bash + jq.
#
# What a live run cannot show and these cases pin: a dry run reads everything
# and writes NOTHING; the target is the newest patch of the line's own minor
# on the proxy's list, compared as numbers; a repo with no go.mod is silent, a
# go.mod with no toolchain line is one quiet line, and a line the rewriter
# refuses is a warning with nothing written; APPLY without the bot's id is a
# usage error before the first read; the file handed to the lander is the
# rewritten go.mod and the message is the pull request's title; the writer
# closes its own stale pulls and no one else's; and a repo whose new branch
# could not be written keeps its older pulls.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/go-toolchain-bump.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/go-toolchain-bump-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_dir"' EXIT

# The script finds its helpers beside itself, so it runs from a sandbox: the
# real orchestrator, rewriter and private-names.sh, copied, and a stub lander.
sandbox="$stub_dir/scripts"
mkdir -p "$sandbox"
cp "$script" "$root/scripts/go-toolchain-rewrite.sh" "$root/scripts/private-names.sh" "$sandbox/"

# The stub lander appends its arguments to $STUB_HOME/land.log (one line per
# call, the message's newlines shown as \n), keeps the file it was handed as
# $STUB_HOME/landed-<repo>.mod, and answers from $STUB_HOME/land-<repo>:
#   landed (default) | level | 3 | 4 | 1
cat >"$sandbox/fleet-branch-land.sh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
author="$1"; id="$2"; full="$3"; base="$4"; branch="$5"; message="$6"; shift 6
r="${full##*/}"
printf '%s|%s|%s|%s|%s|%s|%s\n' "$author" "$id" "$full" "$base" "$branch" \
  "$(printf '%s' "$message" | awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }')" "$*" | sed "s|$STUB_HOME|HOME|g; s|[^|]*/go\.mod\.new:|NEW:|" >> "$STUB_HOME/land.log"
src="${1%%:*}"
cp "$src" "$STUB_HOME/landed-$r.mod"
case "$(cat "$STUB_HOME/land-$r" 2>/dev/null || echo landed)" in
  landed) echo "landed $# c0ffee1234567890" ;;
  level)  echo "level beef001234567890" ;;
  3) echo "$full@$branch carries commit(s) not authored by $author (abc1234) — left untouched" >&2; exit 3 ;;
  4) echo "$author is not a GitHub user (no App of that name is registered) — nothing written" >&2; exit 4 ;;
  *) echo "cannot create the commit on $full" >&2; exit 1 ;;
esac
STUB

# A `curl` that answers the proxy's list from $STUB_HOME/toolchain-list;
# absent = the proxy cannot be read.
cat >"$stub_dir/curl" <<'STUB'
#!/usr/bin/env bash
echo "curl $*" >> "$STUB_HOME/calls.log"
[ -e "$STUB_HOME/toolchain-list" ] || { echo "curl: (22) The requested URL returned error: 503" >&2; exit 22; }
cat "$STUB_HOME/toolchain-list"
STUB
chmod +x "$stub_dir/curl"

# A `gh` that answers from files under $STUB_HOME and appends every call to
# $STUB_HOME/calls.log:
#   repos.json            the repo list (gh repo list); absent = the list fails
#   tip-<r>               the default branch's tip sha; absent = 500
#   gomod-<r>             the root go.mod; absent = 404. gomod-<r>.500 present
#                         = 500. gomod-<r>.blank present = a file with no content
#   prs-<r>.json          the open pull list (gh pr list); absent = [].
#                         prs-<r>.fail present = the list fails
#   authors-<r>-<n>       the pull's commit author names, one per line;
#                         absent = 500
#   prcreate-<r>          ok (default) | exists | fail
#   comment-<r>-<n>.fail  present = the comment is refused
#   close-<r>-<n>         ok (default) | refuse | ghost (answers "open")
#   delete-<r>.fail       present = the branch delete is refused
cat >"$stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
cmd="${1:-}"; shift
sub=""; case "$cmd" in pr|repo) sub="${1:-}"; shift ;; esac
verb=GET; path=""; jqexpr=""; repo=""; fields=""; head=""; base=""; title=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    --jq|-q) jqexpr="$2"; shift 2 ;;
    --repo) repo="$2"; shift 2 ;;
    --head) head="$2"; shift 2 ;;
    --base) base="$2"; shift 2 ;;
    --title) title="$2"; shift 2 ;;
    --body) printf '%s' "$2" > "$STUB_HOME/body-${repo##*/}.md"; shift 2 ;;
    -f|-F) fields="$fields $2"; shift 2 ;;
    --json|--limit|--state) shift 2 ;;
    -*) shift ;;
    *) [ -n "$path" ] || path="$1"; shift ;;
  esac
done
printf '%s %s %s %s %s %s %s %s\n' "$cmd" "$sub" "$verb" "${repo:-$path}" "$head" "$base" "$title" "$fields" | tr '\n' ' ' >> "$STUB_HOME/calls.log"; echo >> "$STUB_HOME/calls.log"
emit() { if [ -n "$jqexpr" ]; then printf '%s' "$1" | jq -r "$jqexpr"; else printf '%s\n' "$1"; fi; }
r="${repo##*/}"
case "$cmd $sub $verb" in
  "repo list GET")
    [ -e "$STUB_HOME/repos.json" ] || { echo "gh: HTTP 502" >&2; exit 1; }
    emit "$(cat "$STUB_HOME/repos.json")" ;;
  "pr list GET")
    [ -e "$STUB_HOME/prs-$r.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    f="$STUB_HOME/prs-$r.json"
    emit "$( [ -s "$f" ] && cat "$f" || echo '[]')" ;;
  "pr create GET")
    case "$(cat "$STUB_HOME/prcreate-$r" 2>/dev/null || echo ok)" in
      ok) echo "https://github.com/$repo/pull/77" ;;
      exists) echo "a pull request for branch \"$head\" into branch \"$base\" already exists:" >&2
              echo "https://github.com/$repo/pull/76" >&2; exit 1 ;;
      *) echo "pull request create failed: GraphQL: was submitted too quickly" >&2; exit 1 ;;
    esac ;;
  "api  GET")
    p="${path#repos/*/}"; rr="${p%%/*}"
    case "$path" in
      repos/*/git/ref/heads/*)
        [ -e "$STUB_HOME/tip-$rr" ] || { echo "gh: HTTP 500" >&2; exit 1; }
        emit "$(jq -n --arg s "$(cat "$STUB_HOME/tip-$rr")" '{object: {sha: $s}}')" ;;
      repos/*/contents/go.mod*)
        [ -e "$STUB_HOME/gomod-$rr.500" ] && { echo "gh: HTTP 500" >&2; exit 1; }
        [ -e "$STUB_HOME/gomod-$rr.blank" ] && { emit '{"sha":"b","content":""}'; exit 0; }
        [ -e "$STUB_HOME/gomod-$rr" ] || { echo "gh: HTTP 404: Not Found" >&2; exit 1; }
        emit "$(jq -n --arg c "$(base64 < "$STUB_HOME/gomod-$rr" | tr -d '\n')" '{sha: "b", content: $c}')" ;;
      repos/*/pulls/*/commits)
        n="${path##*/pulls/}"; n="${n%%/*}"
        f="$STUB_HOME/authors-$rr-$n"
        [ -e "$f" ] || { echo "gh: HTTP 500" >&2; exit 1; }
        emit "$(jq -R '{commit: {author: {name: .}}}' "$f" | jq -s .)" ;;
      *) echo "stub gh: unhandled api GET $path" >&2; exit 64 ;;
    esac ;;
  "api  POST")
    p="${path#repos/*/}"; rr="${p%%/*}"
    case "$path" in
      repos/*/issues/*/comments)
        n="${path##*/issues/}"; n="${n%%/*}"
        [ -e "$STUB_HOME/comment-$rr-$n.fail" ] && { echo "gh: HTTP 403" >&2; exit 1; }
        emit '{"id":1}' ;;
      *) echo "stub gh: unhandled api POST $path" >&2; exit 64 ;;
    esac ;;
  "api  PATCH")
    p="${path#repos/*/}"; rr="${p%%/*}"; n="${path##*/pulls/}"
    case "$(cat "$STUB_HOME/close-$rr-$n" 2>/dev/null || echo ok)" in
      ok) emit '{"state":"closed"}' ;;
      ghost) emit '{"state":"open"}' ;;
      *) echo "gh: HTTP 422" >&2; exit 1 ;;
    esac ;;
  "api  DELETE")
    p="${path#repos/*/}"; rr="${p%%/*}"
    [ -e "$STUB_HOME/delete-$rr.fail" ] && { echo "gh: HTTP 422: Reference does not exist" >&2; exit 1; }
    : ;;
  *) echo "stub gh: unhandled $cmd $sub $verb $path" >&2; exit 64 ;;
esac
STUB
chmod +x "$stub_dir/gh"

fresh() {
  export STUB_HOME="$stub_dir/home"
  rm -rf "$STUB_HOME"; mkdir -p "$STUB_HOME"
  : > "$STUB_HOME/calls.log"; : > "$STUB_HOME/land.log"
  echo '[]' > "$STUB_HOME/repos.json"
  # The proxy's list as it is served: unsorted, every platform, prereleases,
  # and the two-part names of the releases before go1.21.
  printf '%s\n' \
    v0.0.1-go1.26.9.linux-amd64 v0.0.1-go1.26.12.linux-amd64 v0.0.1-go1.26.11.linux-amd64 \
    v0.0.1-go1.26.2.linux-amd64 v0.0.1-go1.26.13.darwin-arm64 v0.0.1-go1.27.5.linux-amd64 \
    v0.0.1-go1.27.0.linux-amd64 v0.0.1-go1.28rc1.linux-amd64 v0.0.1-go1.24.13.linux-amd64 \
    v0.0.1-go1.18.linux-amd64 v0.0.1-go1.26.12.linux-amd64.extra > "$STUB_HOME/toolchain-list"
  unset GITHUB_STEP_SUMMARY BOT_ID APPLY
}
# repo <name> [default-branch] [fork] — register a repo and its tip
repo() {
  local n="$1" db="${2:-main}" fork="${3:-false}"
  jq --arg n "$n" --arg db "$db" --argjson fork "$fork" \
    '. + [{name: $n, visibility: "PUBLIC", isFork: $fork, defaultBranchRef: {name: $db}}]' "$STUB_HOME/repos.json" > "$STUB_HOME/repos.tmp" \
    && mv "$STUB_HOME/repos.tmp" "$STUB_HOME/repos.json"
  printf 'tip0%s00000000000000' "$n" > "$STUB_HOME/tip-$n"
}
# gomod <repo> <go-line-version> [toolchain-line...] — the repo's go.mod
gomod() {
  local r="$1" go="$2"; shift 2
  { printf 'module example.com/%s\n\ngo %s\n' "$r" "$go"
    [ "$#" -eq 0 ] || { echo; printf '%s\n' "$@"; }
    printf '\nrequire example.com/dep v1.2.3\n'; } > "$STUB_HOME/gomod-$r"
}
# pr <repo> <number> <head> <author> [commit-author...] — an open pull
pr() {
  local r="$1" n="$2" head="$3" author="$4"; shift 4
  local f="$STUB_HOME/prs-$r.json"; [ -s "$f" ] || echo '[]' > "$f"
  jq --argjson n "$n" --arg head "$head" --arg author "$author" \
    '. + [{number: $n, headRefName: $head, author: {login: $author}}]' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  [ "$#" -eq 0 ] || printf '%s\n' "$@" > "$STUB_HOME/authors-$r-$n"
}
bot='hub-go-toolchain-bump[bot]'

run_script() { PATH="$stub_dir:$PATH" bash "$sandbox/go-toolchain-bump.sh" "$@" >"$stub_dir/out" 2>"$stub_dir/err"; }
line() { grep -F -- "$1" "$stub_dir/out" >/dev/null; }
noline() { ! grep -F -- "$1" "$stub_dir/out" >/dev/null; }
errline() { grep -F -- "$1" "$stub_dir/err" >/dev/null; }
# Every call that changes something: a non-GET api call, a pull created, a landing.
writes() { echo $(( $(grep -cE '^api  (POST|PATCH|PUT|DELETE) |^pr create ' "$STUB_HOME/calls.log") + $(grep -c . "$STUB_HOME/land.log") )); }
calls() { grep -cE -- "$1" "$STUB_HOME/calls.log"; }
landlog() { grep -F -- "$1" "$STUB_HOME/land.log" >/dev/null; }

check() { # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   - $name"; else
    echo "FAIL - $name"
    sed 's/^/         stdout: /' "$stub_dir/out"
    sed 's/^/         stderr: /' "$stub_dir/err"
    sed 's/^/         calls:  /' "$STUB_HOME/calls.log" 2>/dev/null
    sed 's/^/         land:   /' "$STUB_HOME/land.log" 2>/dev/null
    fails=$((fails + 1))
  fi
}

# ── usage, and the two lists a run cannot do without ───────────────────────
fresh
run_script; rc=$?
check "no owner is usage (exit 2)" [ "$rc" -eq 2 ]

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
APPLY=1 run_script o; rc=$?
check "APPLY without BOT_ID is usage (exit 2)" [ "$rc" -eq 2 ]
check "APPLY without BOT_ID names the bot" errline "needs BOT_ID, the user id of $bot"
check "APPLY without BOT_ID reads nothing" [ "$(grep -c . "$STUB_HOME/calls.log")" -eq 0 ]
for bad in 0 012 12a -5 '1 2'; do
  fresh
  repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
  APPLY=1 BOT_ID="$bad" run_script o; rc=$?
  check "APPLY with BOT_ID '$bad' is usage (exit 2)" [ "$rc" -eq 2 ]
  check "APPLY with BOT_ID '$bad' reads nothing" [ "$(grep -c . "$STUB_HOME/calls.log")" -eq 0 ]
done

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
rm "$STUB_HOME/toolchain-list"
run_script o; rc=$?
check "an unreadable proxy list is exit 1" [ "$rc" -eq 1 ]
check "an unreadable proxy list says so" errline "cannot read https://proxy.golang.org/golang.org/toolchain/@v/list"
check "an unreadable proxy list reads no repo" [ "$(calls '^(repo|api|pr) ')" -eq 0 ]

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
printf '%s\n' v0.0.1-go1.28rc1.linux-amd64 v0.0.1-go1.18.linux-amd64 v0.0.1-go1.26.13.darwin-arm64 > "$STUB_HOME/toolchain-list"
run_script o; rc=$?
check "a proxy list with no go1.N.P.linux-amd64 line is exit 1" [ "$rc" -eq 1 ]
check "a proxy list with no release names the refusal" errline "names no go1.N.P.linux-amd64 release"

fresh
rm "$STUB_HOME/repos.json"
run_script o; rc=$?
check "an unreadable repo list is exit 1" [ "$rc" -eq 1 ]
fresh
run_script o; rc=$?
check "an empty repo list is exit 1" [ "$rc" -eq 1 ]
check "an empty repo list is not called a fleet run" errline "the repository list is empty"

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
run_script o gamma; rc=$?
check "an only-repo outside the list is exit 1" [ "$rc" -eq 1 ]
check "an only-repo outside the list is named" errline "gamma is not one of o's non-archived source repositories"

# ── the dry run: every shape of repo, no writes ────────────────────────────
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
repo beta;  gomod beta 1.26.0 'toolchain go1.26.12'
repo gamma; gomod gamma 1.26.0
repo delta                                   # no go.mod at all
repo eps;   gomod eps 1.26.12 'toolchain go1.26.11'
repo zeta;  gomod zeta 1.26.0 'toolchain go1.26.9 // pinned for the linker fix'
repo eta;   gomod eta 1.26.0 'toolchain go1.26.11' 'toolchain go1.26.11'
repo theta; gomod theta 1.26.0 'toolchain go1.26.11-custom'
repo iota;  gomod iota 1.26.0 'toolchain go1.26.14'
repo kappa; gomod kappa 1.25.0 'toolchain go1.25.3'
repo lam;   gomod lam 1.24.0 'toolchain go1.24.3'
repo mu;    gomod mu 1.27.0 'toolchain go1.27.0'
repo nu;    gomod nu 1.26.0 'toolchain go1.26.11'; rm "$STUB_HOME/tip-nu"
repo xi;    touch "$STUB_HOME/gomod-xi.500"
repo omi;   touch "$STUB_HOME/gomod-omi.blank"
repo fork main true; gomod fork 1.26.0 'toolchain go1.26.11'
jq '. + [{name: "empty", isFork: false, defaultBranchRef: null}, {name: "hollow", isFork: false, defaultBranchRef: {name: ""}}]' "$STUB_HOME/repos.json" > "$STUB_HOME/repos.tmp" && mv "$STUB_HOME/repos.tmp" "$STUB_HOME/repos.json"
run_script o; rc=$?
check "dry run exits 0" [ "$rc" -eq 0 ]
check "dry run writes nothing" [ "$(writes)" -eq 0 ]
check "a line behind its minor's newest patch would be bumped" line "would-bump: o/alpha go1.26.11 -> go1.26.12"
check "a line at the newest patch is up-to-date" line "up-to-date: o/beta go1.26.12"
check "a go.mod with no toolchain line is one quiet line" line "no-toolchain: o/gamma"
check "a repo with no go.mod prints nothing" noline "o/delta"
check "a go line already at the target is up-to-date, with the reason" line "up-to-date: o/eps go1.26.11 (the go line already requires go1.26.12 or newer)"
check "patches compare as numbers (9 is behind 12)" line "would-bump: o/zeta go1.26.9 -> go1.26.12"
check "two toolchain lines are a warning" line "::warning::go-toolchain-bump: o/eta go.mod carries a toolchain line that cannot be moved mechanically"
check "a custom toolchain is a warning" line "::warning::go-toolchain-bump: o/theta go.mod carries a toolchain line that cannot be moved mechanically"
check "a patch newer than the proxy lists is a warning that names the target" line "::warning::go-toolchain-bump: o/iota go.mod carries a toolchain line that cannot be moved to go1.26.12 mechanically"
check "a minor the proxy does not list is a warning" line "::warning::go-toolchain-bump: o/kappa is on go1.25.3 and the proxy lists no release of go1.25"
check "an end-of-life minor moves to its own last patch" line "would-bump: o/lam go1.24.3 -> go1.24.13"
check "the target never crosses a minor" line "would-bump: o/mu go1.27.0 -> go1.27.5"
check "an unreadable tip is a warning" line "::warning::go-toolchain-bump: could not read the tip of o/nu@main"
check "an unreadable go.mod is a warning, not a missing one" line "::warning::go-toolchain-bump: could not read go.mod of o/xi@main"
check "a go.mod with no content is a warning" line "::warning::go-toolchain-bump: could not decode go.mod of o/omi@main"
check "a fork is not read" noline "o/fork"
check "a repo with no default branch is not read" noline "o/empty"
check "a repo whose default branch has no name is not read" noline "o/hollow"
check "the done line counts every shape" line "done: bumps=4 landed=0 level=0 prs=0 up-to-date=2 no-toolchain=1 no-go-mod=1 closed-stale=0 would-close-stale=0 stale-left=0 unfixable=4 skipped=3 failed=0 dry-run=true across 15 repo(s)"
check "the skipped count is said once more at the end" line "::warning::go-toolchain-bump: 3 repo(s), pull(s) or branch(es) could not be read or written"
check "the list is read with curl, once" [ "$(calls '^curl ')" -eq 1 ]
check "each go.mod is read at the tip sha, not the branch name" [ "$(calls '^api  GET repos/o/alpha/contents/go.mod\?ref=tip0alpha00000000000000 ')" -eq 1 ]

# only-repo
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
repo beta;  gomod beta 1.26.0 'toolchain go1.26.11'
run_script o beta; rc=$?
check "only-repo exits 0" [ "$rc" -eq 0 ]
check "only-repo reads that repo" line "would-bump: o/beta go1.26.11 -> go1.26.12"
check "only-repo reads no other" [ "$(calls 'o/alpha')" -eq 0 ]
check "only-repo counts one repo" line "dry-run=true across 1 repo(s)"

# ── apply: land, open, and what is handed to the lander ────────────────────
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11 // keep'
repo beta;  gomod beta 1.26.0 'toolchain go1.26.12'
repo gamma; gomod gamma 1.26.0
repo delta trunk; gomod delta 1.26.0 'toolchain go1.26.2'; echo level > "$STUB_HOME/land-delta"; echo exists > "$STUB_HOME/prcreate-delta"
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "apply exits 0" [ "$rc" -eq 0 ]
check "a bump lands its branch" line "landed: o/alpha go-toolchain/go1.26.12@c0ffee1 (go1.26.11 -> go1.26.12)"
check "a landed bump opens its pull" line "pr-opened: o/alpha https://github.com/o/alpha/pull/77"
check "a branch already level says level" line "level: o/delta go-toolchain/go1.26.12@beef001 (go1.26.2 -> go1.26.12)"
check "a pull already open says pr-exists" line "pr-exists: o/delta go-toolchain/go1.26.12"
check "an up-to-date repo lands nothing" [ "$(grep -c 'o/beta' "$STUB_HOME/land.log")" -eq 0 ]
check "the lander gets the bot, its id, the tip, the branch, the title as subject, and go.mod" \
  landlog "$bot|4242|o/alpha|tip0alpha00000000000000|go-toolchain/go1.26.12|:arrow_up:(deps)~ raise the Go toolchain to go1.26.12 (go1.26.11 -> go1.26.12)\n\ngo.mod|NEW:go.mod"
check "the file handed to the lander is the rewritten go.mod" \
  cmp -s "$STUB_HOME/landed-alpha.mod" <(sed 's/^toolchain go1\.26\.11 /toolchain go1.26.12 /' "$STUB_HOME/gomod-alpha")
check "the rewritten go.mod differs from the original in that line only" \
  [ "$(diff "$STUB_HOME/gomod-alpha" "$STUB_HOME/landed-alpha.mod" | grep -c '^[<>]')" -eq 2 ]
check "the pull is opened on the default branch with the commit's subject as its title" \
  [ "$(calls '^pr create GET o/delta go-toolchain/go1.26.12 trunk :arrow_up:\(deps\)~ raise the Go toolchain to go1.26.12 \(go1.26.2 -> go1.26.12\) ')" -eq 1 ]
check "the pull's body names both versions" grep -q 'from \*\*go1.26.11\*\* to \*\*go1.26.12\*\*, the newest patch of Go 1.26' "$STUB_HOME/body-alpha.md"
# shellcheck disable=SC2016  # the backticks are the markdown the body carries, not command substitution
check "the pull's body says how to stop the bump" grep -q 'label the pull request `hold`' "$STUB_HOME/body-alpha.md"
check "apply's done line" line "done: bumps=2 landed=1 level=1 prs=1 up-to-date=1 no-toolchain=1 no-go-mod=0 closed-stale=0 would-close-stale=0 stale-left=0 unfixable=0 skipped=0 failed=0 dry-run=false across 4 repo(s)"

# the title is one fleet-automerge arms, and the bot is the one its gate names
tier="$root/scripts/automerge-tier.sh"
verdict="$(bash "$tier" go-toolchain/go1.26.12 ':arrow_up:(deps)~ raise the Go toolchain to go1.26.12 (go1.26.11 -> go1.26.12)' </dev/null)"
check "automerge-tier reads this writer's title as an auto patch" [ "${verdict%%	*}" = auto ]
check "fleet-automerge's commit-author gate names the same bot" grep -qF "go-toolchain) printf '%s' '$bot' ;;" "$root/scripts/fleet-automerge.sh"

# ── apply: the lander's refusals and a pull that cannot be opened ──────────
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'; echo 3 > "$STUB_HOME/land-alpha"
pr alpha 5 go-toolchain/go1.26.10 o "$bot"
repo beta;  gomod beta 1.26.0 'toolchain go1.26.11'; echo 4 > "$STUB_HOME/land-beta"
pr beta 6 go-toolchain/go1.26.10 o "$bot"
repo gamma; gomod gamma 1.26.0 'toolchain go1.26.11'; echo 1 > "$STUB_HOME/land-gamma"
pr gamma 7 go-toolchain/go1.26.10 o "$bot"
repo delta; gomod delta 1.26.0 'toolchain go1.26.11'; echo fail > "$STUB_HOME/prcreate-delta"
pr delta 8 go-toolchain/go1.26.10 o "$bot"
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "a run with a failed landing exits 1" [ "$rc" -eq 1 ]
check "a branch with another author's commits is a warning" line "::warning::go-toolchain-bump: go-toolchain/go1.26.12 on o/alpha carries commits this writer did not author"
check "a bot that does not resolve is a failure" line "::error::go-toolchain-bump: failed: o/beta cannot land go-toolchain/go1.26.12: the writer's bot does not resolve"
check "any other landing failure is a failure" line "::error::go-toolchain-bump: failed: o/gamma cannot land go-toolchain/go1.26.12 (cannot create the commit on o/gamma"
check "a pull that cannot be opened is a failure" line "::error::go-toolchain-bump: failed: o/delta has go-toolchain/go1.26.12 but its pull request could not be opened"
check "no pull is opened where nothing landed" [ "$(calls '^pr create ')" -eq 1 ]
check "an unsettled repo's older pulls are not listed" [ "$(calls '^pr list ')" -eq 0 ]
check "an unsettled repo's older pulls are not closed" [ "$(calls '^api  (POST|PATCH|DELETE) ')" -eq 0 ]
check "the refusals' done line" line "done: bumps=4 landed=1 level=0 prs=0 up-to-date=0 no-toolchain=0 no-go-mod=0 closed-stale=0 would-close-stale=0 stale-left=0 unfixable=0 skipped=1 failed=3 dry-run=false across 4 repo(s)"

# a rewriter that refuses its own output reds the run and lands nothing
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
cp "$sandbox/go-toolchain-rewrite.sh" "$stub_dir/rewrite.real"
cat > "$sandbox/go-toolchain-rewrite.sh" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "--read" ]; then echo go1.26.11; exit 0; fi
echo "REFUSED: the rewrite changed a line other than the toolchain line" >&2; exit 3
STUB
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "a rewriter exit 3 exits 1" [ "$rc" -eq 1 ]
check "a rewriter exit 3 is a failure that names the target" line "::error::go-toolchain-bump: failed: the rewriter exited 3 on o/alpha go.mod, target go1.26.12"
check "a rewriter exit 3 lands nothing" [ "$(writes)" -eq 0 ]
cat > "$sandbox/go-toolchain-rewrite.sh" <<'STUB'
#!/usr/bin/env bash
echo "boom" >&2; exit 7
STUB
run_script o; rc=$?
check "a reader that breaks exits 1" [ "$rc" -eq 1 ]
check "a reader that breaks is a failure" line "::error::go-toolchain-bump: failed: the rewriter's reader exited 7 on o/alpha go.mod"
cp "$stub_dir/rewrite.real" "$sandbox/go-toolchain-rewrite.sh"
rm "$sandbox/go-toolchain-rewrite.sh"
: > "$STUB_HOME/calls.log"
run_script o; rc=$?
check "a missing rewriter is exit 1" [ "$rc" -eq 1 ]
check "a missing rewriter stops the run before any read" [ "$(grep -c . "$STUB_HOME/calls.log")" -eq 0 ]
cp "$stub_dir/rewrite.real" "$sandbox/go-toolchain-rewrite.sh"

# ── the stale pulls ────────────────────────────────────────────────────────
stale_fixture() {
  fresh
  # alpha needs go1.26.12: #1 is on it and stays; #2 is superseded.
  repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'; echo level > "$STUB_HOME/land-alpha"; echo exists > "$STUB_HOME/prcreate-alpha"
  pr alpha 1 go-toolchain/go1.26.12 o "$bot"
  pr alpha 2 go-toolchain/go1.26.11 o "$bot" "$bot"
  pr alpha 3 feature/unrelated o 'Some Person'
  # beta is up to date: every go-toolchain/ pull is stale, the current one too.
  repo beta; gomod beta 1.26.0 'toolchain go1.26.12'
  pr beta 4 go-toolchain/go1.26.12 o "$bot"
  # gamma has no toolchain line any more.
  repo gamma; gomod gamma 1.26.0
  pr gamma 5 go-toolchain/go1.26.11 o "$bot"
  # delta: pulls this writer did not write are left, each with its reason.
  repo delta; gomod delta 1.26.0 'toolchain go1.26.12'
  pr delta 6 go-toolchain/go1.26.11 stranger "$bot"
  pr delta 7 go-toolchain/go1.26.10 o "$bot" 'Some Person' 'Another One'
  pr delta 8 go-toolchain/go1.26.9 o                       # commits unreadable
  # eps: a line left to a person — its pulls are not looked at.
  repo eps; gomod eps 1.26.0 'toolchain go1.26.11-custom'
  pr eps 9 go-toolchain/go1.26.11 o "$bot"
}

stale_fixture
run_script o; rc=$?
check "stale, dry: exits 0" [ "$rc" -eq 0 ]
check "stale, dry: writes nothing" [ "$(writes)" -eq 0 ]
check "stale, dry: a superseded pull would be closed" line "would-close-stale: o/alpha#2 go-toolchain/go1.26.11 — the target is now go1.26.12, on the branch go-toolchain/go1.26.12"
check "stale, dry: the pull on the needed branch stays" noline "o/alpha#1"
check "stale, dry: a pull of another family is not this writer's" noline "o/alpha#3"
check "stale, dry: an up-to-date repo's pull would be closed" line "would-close-stale: o/beta#4 go-toolchain/go1.26.12 — main is already at go1.26.12"
check "stale, dry: a repo with no line any more" line "would-close-stale: o/gamma#5 go-toolchain/go1.26.11 — go.mod on main has no toolchain line"
check "stale, dry: a stranger's pull is left" line "::warning::go-toolchain-bump: stale-left: o/delta#6 on go-toolchain/go1.26.11 was opened by stranger, not the hub's PAT user o"
check "stale, dry: a pull with another author's commits is left, named in order" line "::warning::go-toolchain-bump: stale-left: o/delta#7 on go-toolchain/go1.26.10 carries commit(s) not authored by $bot (Another One, Some Person)"
check "stale, dry: unreadable commits close nothing" line "::warning::go-toolchain-bump: could not read the commits of o/delta#8, so it was not closed"
check "stale, dry: a repo left to a person keeps its pulls unread" [ "$(calls '^pr list GET o/eps ')" -eq 0 ]
check "stale, dry: the done line" line "done: bumps=1 landed=0 level=0 prs=0 up-to-date=2 no-toolchain=1 no-go-mod=0 closed-stale=0 would-close-stale=3 stale-left=2 unfixable=1 skipped=1 failed=0 dry-run=true across 5 repo(s)"

stale_fixture
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "stale, apply: exits 0" [ "$rc" -eq 0 ]
check "stale, apply: a superseded pull is closed" line "closed-stale: o/alpha#2 go-toolchain/go1.26.11 — the target is now go1.26.12, on the branch go-toolchain/go1.26.12"
check "stale, apply: it is commented on, then closed, then its branch deleted" \
  [ "$(grep -nE '^api  (POST|PATCH|DELETE) repos/o/alpha/' "$STUB_HOME/calls.log" | sed 's/^[0-9]*:api  //; s/ *$//' | tr '\n' ';')" = \
    "POST repos/o/alpha/issues/2/comments     body=Closed by go-toolchain-bump: the target is now go1.26.12, on the branch go-toolchain/go1.26.12. Nothing on this branch was merged, and the branch is deleted.;PATCH repos/o/alpha/pulls/2     state=closed;DELETE repos/o/alpha/git/refs/heads/go-toolchain/go1.26.11;" ]
check "stale, apply: the pull on the needed branch is not touched" [ "$(calls '^api  (POST|PATCH) repos/o/alpha/(issues|pulls)/1[/ ]')" -eq 0 ]
check "stale, apply: three pulls closed" [ "$(calls '^api  PATCH ')" -eq 3 ]
check "stale, apply: three branches deleted" [ "$(calls '^api  DELETE ')" -eq 3 ]
check "stale, apply: nothing of delta is written" [ "$(calls '^api  (POST|PATCH|DELETE) repos/o/delta/')" -eq 0 ]
check "stale, apply: nothing of eps is written" [ "$(calls '^api  (POST|PATCH|DELETE) repos/o/eps/')" -eq 0 ]
check "stale, apply: the done line" line "done: bumps=1 landed=0 level=1 prs=0 up-to-date=2 no-toolchain=1 no-go-mod=0 closed-stale=3 would-close-stale=0 stale-left=2 unfixable=1 skipped=1 failed=0 dry-run=false across 5 repo(s)"

# a close that fails at each of its three steps
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.12'
pr alpha 1 go-toolchain/go1.26.9 o "$bot";  touch "$STUB_HOME/comment-alpha-1.fail"
pr alpha 2 go-toolchain/go1.26.10 o "$bot"; echo refuse > "$STUB_HOME/close-alpha-2"
pr alpha 3 go-toolchain/go1.26.11 o "$bot"; echo ghost > "$STUB_HOME/close-alpha-3"
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "a failed close exits 1" [ "$rc" -eq 1 ]
check "a refused comment closes nothing" line "::error::go-toolchain-bump: failed: o/alpha#1 could not be commented on, so it was not closed"
check "a refused comment sends no close" [ "$(calls '^api  PATCH repos/o/alpha/pulls/1 ')" -eq 0 ]
check "a refused close is a failure" line "::error::go-toolchain-bump: failed: o/alpha#2 was not closed"
check "a close that answers 'open' is a failure, read back" line "::error::go-toolchain-bump: failed: o/alpha#3 was not closed: the answer says 'open'"
check "a pull that was not closed keeps its branch" [ "$(calls '^api  DELETE ')" -eq 0 ]
check "no closed-stale line for a close that failed" noline "closed-stale:"

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.12'
pr alpha 1 go-toolchain/go1.26.11 o "$bot"; touch "$STUB_HOME/delete-alpha.fail"
APPLY=1 BOT_ID=4242 run_script o; rc=$?
check "a branch that cannot be deleted: exit 0" [ "$rc" -eq 0 ]
check "a branch that cannot be deleted: the pull is still closed" line "closed-stale: o/alpha#1 go-toolchain/go1.26.11"
check "a branch that cannot be deleted is a warning" line "::warning::go-toolchain-bump: o/alpha#1 is closed but its branch go-toolchain/go1.26.11 could not be deleted"

fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.12'; touch "$STUB_HOME/prs-alpha.fail"
run_script o; rc=$?
check "an unreadable pull list exits 0" [ "$rc" -eq 0 ]
check "an unreadable pull list is a warning" line "::warning::go-toolchain-bump: could not list the open pull requests of o/alpha"

# the step summary mirrors the counts
fresh
repo alpha; gomod alpha 1.26.0 'toolchain go1.26.11'
repo beta;  gomod beta 1.26.0
export GITHUB_STEP_SUMMARY="$stub_dir/summary.md"; : > "$GITHUB_STEP_SUMMARY"
run_script o; rc=$?
check "step summary is written" grep -q '^| 1 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |$' "$GITHUB_STEP_SUMMARY"
unset GITHUB_STEP_SUMMARY

[ "$fails" -eq 0 ] || { echo "$fails go-toolchain-bump case(s) failed"; exit 1; }
echo "all go-toolchain-bump cases passed"
