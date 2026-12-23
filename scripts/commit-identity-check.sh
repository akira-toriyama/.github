#!/usr/bin/env bash
# The commit identity check: which email addresses the commits of a repository
# may carry. Run by the repo-policy reusable
# (.github/workflows/repo-policy.yml) over the commits of a pull request, and
# with --main by scripts/commit-identity-audit.sh over the default branch of
# every repository; table-tested by tests/commit-identity-check.test.sh. The
# rule for whoever writes a commit is CONTRIBUTING.md, "Commit identity".
#
#   usage:  commit-identity-check.sh [--fork | --main] <repo-dir> <revision>...
#           <revision>... goes to `git log` as it is: a range (main..topic),
#           or a branch and `--since-as-filter=…` (plain `--since` stops at the
#           first older commit, and hides what lies behind it)
#   stdout: one "<commit> <role> <address>: <message>" per refused address,
#           what to do about them, then a summary with the number of commits
#           that were read. With --main, "<commit> <role>: <kind of address>"
#           and the summary: the audit's log is public, and it covers private
#           repositories, so the address itself is never printed
#   exit:   0 every address is allowed, 1 an address is refused, 2 nothing was
#           judged (a bad argument, git cannot read the revisions, or they hold
#           no commit: zero commits read must not pass as clean)
#
# WHY THE ADDRESS. GitHub shows a commit as the work of whoever registered its
# address, and strangers have registered a@example.com and x@y: two merged
# commits of this fleet carry a stranger's name for that reason. The account
# GitHub answers for a commit is not read, because it is not one answer: for
# the same commit REST named the stranger and GraphQL null (2026-12-21).
#
# WHAT IS READ, for every commit, merges included: the author, the committer,
# and each address on a `Co-authored-by:` line. That line is read wherever it
# stands in the message, not only in the last paragraph, where git looks for
# trailers: a squash merge writes the authors of the pull request into such
# lines, and an address is published wherever it stands. No other trailer is
# read: Dependabot signs off as support@github.com.
#
# WHAT IS ALLOWED. The addresses in allowed() and nothing else, so the owner's
# own mailbox is refused like a stranger's. This is the one list of them.
# --main adds the few in allowed_on_main(), whose commits reach a default
# branch without a pull request. With --fork, every address but a made-up one
# (made_up()): the commits of a contributor carry the contributor's own address.
set -uo pipefail

# `case` below ignores letter case, as mail domains and GitHub logins do.
shopt -s nocasematch

usage='usage: commit-identity-check.sh [--fork | --main] <repo-dir> <revision>...'

mode=branch
case "${1:-}" in
  --fork) mode=fork; shift ;;
  --main) mode=main; shift ;;
esac
[ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }
dir="$1"
shift
[ -d "$dir" ] || { echo "commit-identity: no such directory: $dir" >&2; exit 2; }

allowed() { # $1 = role, $2 = address
  case "$2" in
    92862731+akira-toriyama@users.noreply.github.com) return 0 ;;
    # Claude: the identity of a cloud session, and its Co-Authored-By line.
    noreply@anthropic.com) return 0 ;;
    # Every GitHub App and github-actions. No person can hold such an address:
    # a GitHub login has no `[`.
    *'[bot]@users.noreply.github.com') return 0 ;;
    # GitHub itself, which commits what is done on its site or through its API.
    # It is never the author.
    noreply@github.com) [ "$1" = "committer" ] ;;
    *) return 1 ;;
  esac
}

# Tools that push to a default branch themselves. A pull request never holds
# their commits, so there these addresses stay refused.
allowed_on_main() { # $1 = address
  case "$1" in
    # GoReleaser, which pushes each release's formula to homebrew-tap.
    bot@goreleaser.com) return 0 ;;
    # furrow's sync-task-lane, which pushes a task's lane to the board. No
    # account holds this name (2026-12-21); the address is furrow's to change.
    furrow-lane@users.noreply.github.com) return 0 ;;
    *) return 1 ;;
  esac
}

# Made up: a name reserved for examples and tests (RFC 2606, RFC 6761), a
# machine's own .local name, or a domain without a dot (x@y).
made_up() { # $1 = address
  case "$1" in
    *@*) ;;
    *) return 0 ;;
  esac
  case "${1##*@}" in
    example.com | example.net | example.org) return 0 ;;
    *.example.com | *.example.net | *.example.org) return 0 ;;
    *.example | *.invalid | *.test | *.localhost | *.local) return 0 ;;
    *.*) return 1 ;;
    *) return 0 ;;
  esac
}

# Sets `reason` and succeeds when the address is refused.
refused() { # $1 = role, $2 = address
  if [ "$mode" != fork ] && allowed "$1" "$2"; then
    return 1
  elif [ "$mode" = main ]; then
    allowed_on_main "$2" && return 1
    if made_up "$2"; then
      reason="a made-up address"
    else
      case "$2" in
        *@users.noreply.github.com) reason="a GitHub noreply address that is not on the list" ;;
        *) reason="a mailbox" ;;
      esac
    fi
  elif made_up "$2"; then
    reason="a made-up address — GitHub credits the commit to whoever registers it"
  elif [ "$mode" = branch ]; then
    reason="not an address this fleet commits with (the list: allowed() in scripts/commit-identity-check.sh)"
  else
    return 1
  fi
}

violations=0
report() { # $1 = commit, $2 = role, $3 = address
  violations=$((violations + 1))
  if [ "$mode" = main ]; then
    printf '%s %s: %s\n' "${1:0:12}" "$2" "$reason"
    return
  fi
  # A control character in an address could start a line that Actions reads as
  # a command.
  printf '%s %s <%s>: %s\n' "${1:0:12}" "$2" "${3//[[:cntrl:]]/?}" "$reason"
}

log="$(mktemp "${TMPDIR:-/tmp}/commit-identity.XXXXXX")" || exit 2
trap 'rm -f "$log"' EXIT
# Through a file, not a pipe into the loop: a git that fails half way must not
# read as the end of the list.
# Without log.mailmap=false, git reads .mailmap from HEAD in a bare repository,
# and in the audit's treeless clone that is one more download.
if ! git -C "$dir" -c log.showSignature=false -c log.mailmap=false log -z \
  --format='%H%x00%ae%x00%ce%x00%B' "$@" -- > "$log"; then
  echo "commit-identity: git cannot read the commits of: $*" >&2
  exit 2
fi

commits=0
while IFS= read -r -d '' sha \
  && IFS= read -r -d '' author \
  && IFS= read -r -d '' committer \
  && IFS= read -r -d '' body; do
  commits=$((commits + 1))
  if refused author "$author"; then report "$sha" author "$author"; fi
  if refused committer "$committer"; then report "$sha" committer "$committer"; fi
  while IFS= read -r coauthor; do
    if refused co-author "$coauthor"; then report "$sha" co-author "$coauthor"; fi
  done < <(printf '%s\n' "$body" \
    | LC_ALL=C grep -iE '^[[:space:]]*co-authored-by[[:space:]]*:' \
    | LC_ALL=C grep -oE '[^[:space:]<>]+@[^[:space:]<>]*') # not a bare @login
done < "$log"

if [ "$commits" -eq 0 ]; then
  echo "commit-identity: no commit in: $* — nothing was read, so nothing was judged" >&2
  exit 2
fi
if [ "$violations" -gt 0 ]; then
  [ "$mode" = main ] || cat <<'EOF'

What to do, in the clone that made the commits:
  1. Find what sets the address: `git config --show-origin --get-all user.email`,
     or a GIT_AUTHOR_EMAIL / GIT_COMMITTER_EMAIL variable. Remove a value that was
     set for this clone (`git config --unset-all user.email`, and user.name), so
     that the account's own identity applies again. A test that a git hook ran can
     have written it there.
  2. Make the commits again. The last one:
       git commit --amend --no-edit --reset-author
     Every one since <base>:
       git rebase <base> --exec 'git commit --amend --no-edit --reset-author'
     A co-author is a line of the message: `git commit --amend` and edit it.
  3. If the branch is pushed, it takes a force-push. Where that is not allowed,
     push the new commits as a new branch and open a new pull request.

EOF
  echo "commit-identity: read $commits commit(s), refused $violations address(es)"
  exit 1
fi
echo "commit-identity: read $commits commit(s), every address is allowed"
exit 0
