#!/usr/bin/env bash
# Table-test scripts/commit-identity-check.sh — the check the repo-policy
# reusable runs over the commits of every fleet pull request. It fails SILENTLY
# when it regresses (a pattern that matches too much, or a range that reads
# nothing, looks exactly like clean commits), so the table pins both
# directions: every allowed address passes, and every kind of refused one
# fails, in each place an address can stand.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/commit-identity-check.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# Hermetic git: the author's identity and hooks stay out, and a GIT_DIR handed
# down by a git hook must not point the fixtures at the real repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture

own='92862731+akira-toriyama@users.noreply.github.com'

work="$(mktemp -d "${TMPDIR:-/tmp}/commit-identity-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

# repo <name> — a fresh repository whose `main` holds one commit with a refused
# address. Every case judges main..HEAD, so a case that passes also shows that
# the history before the pull request is not read.
repo() {
  casedir="$work/$1"
  mkdir -p "$casedir"
  git -C "$casedir" init -q -b main
  commit 'a@example.com' 'a@example.com' 'before the pull request'
  git -C "$casedir" switch -q -c topic
}

commit() { # $1 = author, $2 = committer, $3 = message (default: "a change")
  GIT_AUTHOR_EMAIL="$1" GIT_COMMITTER_EMAIL="$2" \
    git -C "$casedir" commit -q --allow-empty -m "${3:-a change}"
}

# check <name> <want-rc> <want-grep|-> <script args…> — runs the script and
# checks its exit code, and (unless "-") that the output matches the pattern.
# The output stays in $got.
check() {
  local name="$1" want_rc="$2" want="$3" rc=0
  shift 3
  got="$(bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" != "$want_rc" ]; then
    echo "FAIL - $name (want rc=$want_rc, got rc=$rc)"
  elif [ "$want" != "-" ] && ! grep -qE -- "$want" <<<"$got"; then
    echo "FAIL - $name (missing /$want/)"
  else
    echo "ok   - $name"
    return
  fi
  echo "       out: $(printf '%s' "$got" | tr '\n' '|')"
  fails=$((fails + 1))
}

own_branch() { check "$1" "$2" "$3" "$casedir" main..HEAD; }
from_fork() { check "$1" "$2" "$3" --fork "$casedir" main..HEAD; }
on_main() { check "$1" "$2" "$3" --main "$casedir" main..HEAD; }

# --- the allowlist: each address passes as the author and as the committer
n=0
for addr in \
  "$own" \
  '92862731+Akira-Toriyama@Users.NoReply.GitHub.com' \
  'noreply@anthropic.com' \
  '49699333+dependabot[bot]@users.noreply.github.com' \
  '348354577+hub-fleet-sync[bot]@users.noreply.github.com' \
  '348594492+hub-glyph-pin-rewrite[bot]@users.noreply.github.com' \
  '348590270+hub-fleet-repin[bot]@users.noreply.github.com' \
  '369284637+hub-go-toolchain-bump[bot]@users.noreply.github.com' \
  '41898282+github-actions[bot]@users.noreply.github.com'; do
  n=$((n + 1))
  repo "allowed-$n"
  commit "$addr" "$addr"
  own_branch "allowed: $addr" 0 'read 1 commit\(s\), every address is allowed'
done

repo github-committer
commit "$own" 'noreply@github.com'
own_branch "GitHub is allowed as the committer" 0 'every address is allowed'

repo github-author
commit 'noreply@github.com' "$own"
own_branch "GitHub is refused as the author" 1 ' author <noreply@github\.com>: not an address'

# --- refused on a branch of the repository itself
n=0
for addr in 'a@example.com' 'x@y' 'lab@example.com' 'test@example.invalid' \
  'someone@machine.local' 'someone@localhost' 'someone@mail.example.org' ''; do
  n=$((n + 1))
  repo "made-up-$n"
  commit "$addr" "$addr"
  own_branch "made up: <$addr>" 1 ' author <.*>: a made-up address'
done

repo gmail
commit 'someone@gmail.com' 'someone@gmail.com'
own_branch "a mailbox is refused" 1 ' author <someone@gmail\.com>: not an address this fleet commits with'

repo other-noreply
commit '1+someone@users.noreply.github.com' "$own"
own_branch "another account's noreply address is refused" 1 ' author <1\+someone@users'

repo bot-lookalike
commit 'dependabot[bot]@example.net' "$own"
own_branch "[bot] at another domain is refused" 1 ' author <dependabot\[bot\]@example\.net>'

repo committer-only
commit "$own" 'a@example.com'
own_branch "a made-up committer alone is refused" 1 ' committer <a@example\.com>: a made-up address'
own_branch "and it is the one refusal" 1 'read 1 commit\(s\), refused 1 address'

# --- the Co-authored-by lines of the message
repo coauthor-allowed
commit "$own" "$own" 'a change

Signed-off-by: dependabot[bot] <support@github.com>
Co-Authored-By: Claude <noreply@anthropic.com>'
own_branch "an allowed co-author passes, and a sign-off is not read" 0 'every address is allowed'

repo coauthor-refused
commit "$own" "$own" 'a change

Co-authored-by: someone <someone@gmail.com>
Co-Authored-By: Claude <noreply@anthropic.com>'
own_branch "a refused co-author" 1 ' co-author <someone@gmail\.com>: not an address'

repo coauthor-mid-body
commit "$own" "$own" 'a change

CO-AUTHORED-BY: x <x@y>

A paragraph below it, so git reads no trailer above.'
own_branch "a co-author above the last paragraph" 1 ' co-author <x@y>: a made-up address'

repo coauthor-prose
commit "$own" "$own" 'a change

Co-authored-by: lines carry an address, and this one has none.
The text may name a@example.com in a sentence.'
own_branch "prose that names the line or an address passes" 0 'every address is allowed'

# --- a pull request from a fork
repo fork-ordinary
commit 'someone@gmail.com' 'someone@gmail.com' 'a change

Co-authored-by: other <1+other@users.noreply.github.com>
Co-authored-by: @other <1+other@users.noreply.github.com>'
from_fork "fork: ordinary addresses pass" 0 'read 1 commit\(s\), every address is allowed'

n=0
for addr in 'a@example.com' 'x@y' 'someone@machine.local' 'test@example.invalid'; do
  n=$((n + 1))
  repo "fork-made-up-$n"
  commit "$addr" "$addr"
  from_fork "fork: made up: $addr" 1 ' author <.*>: a made-up address'
done

repo fork-coauthor
commit 'someone@gmail.com' 'someone@gmail.com' 'a change

Co-authored-by: x <x@y>'
from_fork "fork: a made-up co-author is refused" 1 ' co-author <x@y>: a made-up address'

# --- --main: commits that are on a default branch, for a public log
n=0
for addr in 'bot@goreleaser.com' 'furrow-lane@users.noreply.github.com'; do
  n=$((n + 1))
  repo "main-tool-$n"
  commit "$addr" "$addr"
  on_main "main: a tool that pushes there passes: $addr" 0 'every address is allowed'
  own_branch "and is refused in a pull request" 1 ' author <.*>: not an address'
done

repo main-allowed
commit "$own" 'noreply@github.com' 'a change

Co-Authored-By: Claude <noreply@anthropic.com>'
on_main "main: the allowlist applies" 0 'every address is allowed'

repo main-refused
commit 'someone@gmail.com' '1+someone@users.noreply.github.com' 'a change

Co-authored-by: x <a@example.com>'
bad="$(git -C "$casedir" rev-parse HEAD)"
on_main "main: a mailbox, by the commit's id" 1 "^${bad:0:12} author: a mailbox\$"
on_main "main: another noreply address" 1 ' committer: a GitHub noreply address that is not on the list$'
on_main "main: a made-up co-author" 1 ' co-author: a made-up address$'
on_main "main: the output is the findings and the summary" 1 'refused 3 address'
if [ "$(wc -l <<<"$got" | tr -d ' ')" = 4 ] && ! grep -q '@' <<<"$got"; then
  echo "ok   - main: no address and no advice for a pull request in the output"
else
  echo "FAIL - main: the output holds more than the findings: $(tr '\n' '|' <<<"$got")"
  fails=$((fails + 1))
fi

# --- which commits are read, and what the reader is told
repo several
commit "$own" "$own"
commit 'a@example.com' "$own" 'the bad one'
bad="$(git -C "$casedir" rev-parse HEAD)"
git -C "$casedir" switch -q -c side HEAD~1
commit "$own" "$own" 'on a side branch'
git -C "$casedir" switch -q topic
GIT_AUTHOR_EMAIL="$own" GIT_COMMITTER_EMAIL="$own" \
  git -C "$casedir" merge -q --no-ff -m 'a merge' side
own_branch "a refused commit below the head is found, by its id" 1 "^${bad:0:12} author <a@example\.com>"
own_branch "merges are read and counted" 1 'read 4 commit\(s\), refused 1 address'
own_branch "the output says how to make the commit again" 1 'git commit --amend --no-edit --reset-author'
own_branch "the output says a pushed branch takes a force-push" 1 'force-push'

# A carriage return ends a line for the Actions runner, which would then read
# `::error::` as a command.
repo control-character
commit "$(printf 'a\r::error::b@example.com')" "$own"
own_branch "a control character in an address is not printed" 1 ' author <a\?::error::b@example\.com>'

# --- nothing judged is not a pass
repo nothing
own_branch "no commit is exit 2" 2 'nothing was read'
check "an unknown revision is exit 2" 2 'git cannot read' "$casedir" no-such-branch..HEAD
check "a directory that is no repository is exit 2" 2 'git cannot read' "$work" main..HEAD
check "a missing directory is exit 2" 2 'no such directory' "$work/absent" main..HEAD
check "no revision is exit 2" 2 '^usage: ' "$casedir"
check "--fork alone is exit 2" 2 '^usage: ' --fork

[ "$fails" -eq 0 ] || { echo "$fails commit-identity-check case(s) failed"; exit 1; }
echo "all commit-identity-check cases passed"
