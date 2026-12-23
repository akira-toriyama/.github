#!/usr/bin/env bash
# Table-test scripts/commit-identity-audit.sh — the daily audit of the commits
# on every repo's default branch. Runs the REAL script and the REAL judge
# (scripts/commit-identity-check.sh) against a stubbed `gh` on PATH, whose
# repositories are throwaway git repositories. Needs bash, git and jq.
#
# Two ways to regress are silent, and the cases pin both: a repo that was not
# read counted as clean, and a private repo's name or an address printed into
# the public log.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/commit-identity-audit.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/commit-identity-audit-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_dir"' EXIT

# Hermetic git, as in tests/commit-identity-check.test.sh. The filter setting
# lets the stub serve the script's treeless clone from a local path.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
printf '[uploadpack]\n\tallowFilter = true\n' > "$stub_dir/gitconfig"
export GIT_CONFIG_GLOBAL="$stub_dir/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture

# A `gh` that answers from files under $STUB_HOME:
#   repos          one {"name":…,"visibility":…,"isEmpty":…} per line; absent = 500
#   origin/<name>  the repository; absent = the clone fails, and names the repo
cat >"$stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
case "$1 $2" in
  "repo list")
    [ -e "$STUB_HOME/repos" ] || { echo "gh: HTTP 500" >&2; exit 1; }
    while [ "$#" -gt 0 ]; do [ "$1" = "--jq" ] && expr="$2"; shift; done
    jq -s . "$STUB_HOME/repos" | jq -r "$expr" ;;
  "repo clone")
    full="$3"; dest="$4"; shift 5
    [ -d "$STUB_HOME/origin/${full##*/}" ] || { echo "fatal: repository $full not found" >&2; exit 1; }
    git clone "$@" "file://$STUB_HOME/origin/${full##*/}" "$dest" ;;
  *) echo "stub gh: unhandled $*" >&2; exit 64 ;;
esac
STUB
chmod +x "$stub_dir/gh"

own='92862731+akira-toriyama@users.noreply.github.com'
now="$(date +%s)"

# fresh — an empty account; list <name> <visibility> [isEmpty] — a repo in the
# list; commit <name> <address> [epoch] — a commit in it (default: now), whose
# id lands in $sha
fresh() {
  export STUB_HOME="$stub_dir/home"
  rm -rf "$STUB_HOME"
  mkdir -p "$STUB_HOME/origin"
  : > "$STUB_HOME/repos"
}
list() {
  printf '{"name":"%s","visibility":"%s","isEmpty":%s}\n' "$1" "$2" "${3:-false}" >> "$STUB_HOME/repos"
}
commit() {
  local dir="$STUB_HOME/origin/$1"
  [ -d "$dir" ] || git init -q -b main "$dir"
  GIT_AUTHOR_EMAIL="$2" GIT_COMMITTER_EMAIL="$2" \
    GIT_AUTHOR_DATE="${3:-$now} +0000" GIT_COMMITTER_DATE="${3:-$now} +0000" \
    git -C "$dir" commit -q --allow-empty -m 'a change'
  sha="$(git -C "$dir" rev-parse HEAD)"
  sha="${sha:0:12}"
}
# fleet — a clean account: two public repos and a private one
fleet() {
  fresh
  list pub-one PUBLIC; commit pub-one "$own"
  list pub-two PUBLIC; commit pub-two "$own"; commit pub-two 'bot@goreleaser.com'
  list hush-hush PRIVATE; commit hush-hush 'furrow-lane@users.noreply.github.com'
}

# check <name> <want-rc> <want-grep> <script args…> — runs the script; the
# output, stderr included, stays in $got for has / hasnt
check() {
  local name="$1" want_rc="$2" want="$3" rc=0
  shift 3
  got="$(PATH="$stub_dir:$PATH" bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" != "$want_rc" ]; then
    fail "$name (want rc=$want_rc, got rc=$rc)"
  else
    has "$name" "$want"
  fi
}
has() { if grep -qE -- "$2" <<<"$got"; then echo "ok   - $1"; else fail "$1 (missing /$2/)"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$got"; then fail "$1 (found /$2/)"; else echo "ok   - $1"; fi; }
fail() {
  echo "FAIL - $1"
  echo "       out: $(printf '%s' "$got" | tr '\n' '|')"
  fails=$((fails + 1))
}

# --- green, and what the public log says
fleet
check "a clean fleet passes, with every repo counted" 0 'passed: read 3 of 3 repos, 4 commit\(s\)' acct
has "a public repo is named with its commits" '^pub-two: 2 commit\(s\)$'
has "the private repos are one number" '^the private repositories together: 1 commit\(s\)$'
hasnt "a private repo's name is not printed" 'hush-hush'

fleet
list new-repo PUBLIC true
check "an empty repo is read, and has nothing to judge" 0 'read 4 of 4 repos' acct

# --- a refused address is red, by its commit
fleet
commit pub-one 'someone@gmail.com'
check "a mailbox in a public repo" 1 "^::error::pub-one $sha author: a mailbox\$" acct
has "both roles are counted" '^::error::commit identity audit failed: read 3 of 3 repos, 5 commit\(s\) .* refused 2 address'
has "the output says that the commit stays" 'Leave the commit as it is'
hasnt "the address is not printed" 'gmail'

fleet
commit hush-hush 'a@example.com'
check "a made-up address in a private repo" 1 "^::error::a private repository $sha author: a made-up address\$" acct
hasnt "neither the name nor the address is printed" 'hush-hush|example\.com'
check "--name-private prints the name" 1 "^::error::hush-hush $sha author: a made-up address\$" --name-private acct
hasnt "and still not the address" 'example\.com'

fleet
sed 's/"PRIVATE"/"INTERNAL"/' "$STUB_HOME/repos" > "$STUB_HOME/r" && mv "$STUB_HOME/r" "$STUB_HOME/repos"
check "any visibility but PUBLIC counts as private" 0 'auditing 3 repos \(1 private\)' acct
hasnt "and that repo is not named" 'hush-hush'

# --- the window
fleet
commit pub-one 'someone@gmail.com' "$((now - 8 * 86400))"
commit pub-one "$own"
check "a commit older than 7 days is not read, and hides none behind it" 0 'read 3 of 3 repos, 5 commit' acct
fresh
list pub-one PUBLIC; list hush-hush PRIVATE
commit pub-one 'someone@gmail.com' "$(jq -n '"2026-12-22T00:00:00Z" | fromdate')"
old="$sha"
commit pub-one "$own"; commit hush-hush "$own"
check "a commit from before the audit began is not read" 0 'read 2 of 2 repos, 2 commit' acct
check "the first day can be given, and counts from 00:00 UTC" 1 "^::error::pub-one $old author: a mailbox" acct 2026-12-22
check "the day after it leaves the commit out" 0 'since 2026-12-23T00:00:00Z, refused 0' acct 2026-12-23

# --- a repo that was not read has not passed
fleet
list gone PUBLIC
check "a public repo that cannot be cloned" 1 '^::error::gone was NOT audited: cannot clone it: fatal: repository acct/gone not found' acct
has "it is missing from the count" 'failed: read 3 of 4 repos'

fleet
list hush-gone PRIVATE
check "a private repo that cannot be cloned" 1 '^::error::a private repository was NOT audited: cannot clone it' acct
hasnt "git's message would name it, so it is left out" 'hush-gone'
check "--name-private prints git's message" 1 '^::error::hush-gone was NOT audited: .*acct/hush-gone not found' --name-private acct

fleet
list headless PUBLIC
git init -q -b main "$STUB_HOME/origin/headless"
check "a repo without a default branch that is not listed as empty" 1 '^::error::headless was NOT audited: cannot read its default branch' acct

fleet
mkdir "$stub_dir/scripts" && cp "$script" "$stub_dir/scripts/"
echo 'echo "a broken judge" >&2; exit 2' > "$stub_dir/scripts/commit-identity-check.sh"
script="$stub_dir/scripts/commit-identity-audit.sh" \
  check "a repo whose commits cannot be judged" 1 '^::error::pub-one was NOT audited: cannot judge its commits: a broken judge' acct

# --- a list that is not the fleet
fleet
grep -v hush-hush "$STUB_HOME/repos" > "$STUB_HOME/r" && mv "$STUB_HOME/r" "$STUB_HOME/repos"
check "no private repo in the list" 1 'holds no private repository' acct
fresh
check "an empty list" 1 'the repository list is empty' acct
rm "$STUB_HOME/repos"
check "a list that cannot be read" 1 'cannot list the repositories of acct' acct

fleet
check "no commit in the whole fleet is not a pass" 1 'read 3 of 3 repos, 0 commit\(s\) .* nothing was judged' acct 2099-01-01

# --- arguments
check "no owner" 2 '^usage: '
check "an unknown flag" 2 '^usage: ' --names acct
check "a third argument" 2 '^usage: ' acct 2026-12-23 x
check "a word is no date" 2 'not a date' acct yesterday
check "a month 13 is no date" 2 'not a date' acct 2026-13-01

[ "$fails" -eq 0 ] || { echo "$fails commit-identity-audit case(s) failed"; exit 1; }
echo "all commit-identity-audit cases passed"
