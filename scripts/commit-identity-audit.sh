#!/usr/bin/env bash
# The commit identity audit: does the default branch of any repository hold a
# commit with an email address the fleet does not commit with? Run daily by
# .github/workflows/commit-identity-audit.yml; table-tested by
# tests/commit-identity-audit.test.sh. The judge of an address is
# scripts/commit-identity-check.sh, in its --main mode.
#
#   usage:  commit-identity-audit.sh [--name-private] <owner> [<YYYY-MM-DD>]
#           the date is the first day to read, in UTC; without it, the last
#           7 days are read, and nothing before 2026-12-23
#   stdout: one line per public repository with the number of commits that
#           were read, one `::error::` line per refused address and per
#           repository that could not be read, then a summary
#   exit:   0 every repository was read and every address is allowed; 1 an
#           address is refused, a repository could not be read, or the whole
#           run read no commit; 2 a bad argument
#
# THE LOG IS PUBLIC, because the repository that runs this is. So a finding
# names the commit and the kind of address, never the address, and a private
# repository is called just that: its name, and what gh or git says about it,
# are left out. --name-private puts both back. It is for a run on a
# workstation, never for a workflow.
#
# WHY A WINDOW. A commit on a default branch is not rewritten, so an audit of
# the whole history would stay red for good. Seven days outlast a few daily
# runs that GitHub dropped, and the audit is green again a week after the last
# refused commit. A commit counts by its committer date: one that waited
# longer than the window before its push is not seen.
set -uo pipefail

usage='usage: commit-identity-audit.sh [--name-private] <owner> [<YYYY-MM-DD>]'

name_private=0
if [ "${1:-}" = "--name-private" ]; then
  name_private=1
  shift
fi
case "${1:-}" in
  '' | -*) echo "$usage" >&2; exit 2 ;;
esac
[ "$#" -le 2 ] || { echo "$usage" >&2; exit 2; }
owner="$1"

# jq reads the date, not `git log --since`: git takes any word it cannot read
# as "now", and a bare date as that day at the present time of day.
if [ -n "${2:-}" ]; then
  since="$(jq -rn --arg day "$2" '$day + "T00:00:00Z" | fromdate | todate' 2>/dev/null)" \
    || { echo "commit-identity-audit: not a date (YYYY-MM-DD): $2" >&2; exit 2; }
else
  # The audit began on 2026-12-23, and the commits before it stay as they are.
  since="$(jq -rn '[(now | floor) - 7 * 86400, ("2026-12-23T00:00:00Z" | fromdate)] | max | todate')" \
    || { echo "::error::commit-identity-audit: jq cannot compute the first day to read"; exit 1; }
fi

check="$(cd "$(dirname "$0")" && pwd)/commit-identity-check.sh"
work="$(mktemp -d "${TMPDIR:-/tmp}/commit-identity-audit.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
err="$work/err"

rows="$(gh repo list "$owner" --no-archived --source --limit 1000 \
  --json name,visibility,isEmpty --jq '.[] | [.name, .visibility, .isEmpty] | @tsv' | sort)" \
  || { echo "::error::commit-identity-audit: cannot list the repositories of $owner"; exit 1; }
[ -n "$rows" ] || { echo "::error::commit-identity-audit: the repository list is empty — nothing was audited"; exit 1; }
total="$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
private="$(printf '%s\n' "$rows" | cut -f2 | grep -vc '^PUBLIC$')"
# A token that sees only public repositories returns such a list, and an audit
# of a part must not pass for one of the whole (glyph-pin-audit.yml has the
# incident). The shape of the list is the test, because a count would rot.
if [ "$private" -eq 0 ]; then
  echo "::error::commit-identity-audit: the repository list holds no private repository — the token does not see the whole fleet"
  exit 1
fi
echo "auditing $total repos ($private private), commits since $since"

hidden="a private repository"
unread=0
unread() { # $1 = label, $2 = what failed; the reason is in $err
  local why
  if [ "$1" = "$hidden" ]; then
    why="its name and the reason are left out of this public log"
  else
    why="$(head -c 200 "$err" | tr '[:cntrl:]' ' ')"
  fi
  echo "::error::$1 was NOT audited: cannot $2: $why"
  unread=$((unread + 1))
}

commits=0
refused=0
private_commits=0
# --since stops at the first commit that is older, and hides what lies behind it.
period="--since-as-filter=$since"
while IFS=$'\t' read -r -u 3 name visibility empty; do
  label="$name"
  if [ "$visibility" != PUBLIC ] && [ "$name_private" -eq 0 ]; then label="$hidden"; fi

  n=0
  if [ "$empty" != true ]; then
    # Bare and without trees: only commits are read.
    clone="$work/clone"
    rm -rf "$clone"
    if ! gh repo clone "$owner/$name" "$clone" -- \
      --quiet --bare --filter=tree:0 --single-branch --no-tags >/dev/null 2>"$err" </dev/null; then
      unread "$label" "clone it"
      continue
    fi
    if ! n="$(git -C "$clone" rev-list --count "$period" HEAD 2>"$err")"; then
      unread "$label" "read its default branch"
      continue
    fi
  fi

  # The check answers 2 for a range without commits; here that is a quiet week.
  if [ "$n" -gt 0 ]; then
    rc=0
    out="$(bash "$check" --main "$clone" HEAD "$period" 2>"$err")" || rc=$?
    found="$(printf '%s\n' "$out" | grep -E '^[0-9a-f]{12} ')"
    case "$rc:${found:+found}" in
      0:) ;;
      1:found)
        printf '%s\n' "$found" | sed "s|^|::error::$label |"
        refused=$((refused + $(printf '%s\n' "$found" | wc -l)))
        ;;
      *)
        unread "$label" "judge its commits"
        continue
        ;;
    esac
  fi
  commits=$((commits + n))
  if [ "$label" = "$hidden" ]; then
    private_commits=$((private_commits + n))
  else
    echo "$label: $n commit(s)"
  fi
done 3<<<"$rows"
[ "$name_private" -eq 1 ] || echo "the private repositories together: $private_commits commit(s)"

if [ "$refused" -gt 0 ]; then
  cat <<TEXT

What to do:
  1. Open the commit: https://github.com/$owner/<repo>/commit/<id>. For one in a
     private repository, this command on a workstation prints the name:
       bash scripts/commit-identity-audit.sh --name-private $owner ${since%%T*}
  2. Find what set the address, and fix it there: a clone's own user.email, a
     GIT_AUTHOR_EMAIL variable, the settings of a release tool.
  3. Leave the commit as it is. This audit reads the last 7 days, so it is green
     again 7 days after the last such commit.
  A tool that is meant to push with that address belongs in allowed_on_main() in
  scripts/commit-identity-check.sh.

TEXT
fi
summary="read $((total - unread)) of $total repos, $commits commit(s) since $since, refused $refused address(es)"
if [ "$refused" -gt 0 ] || [ "$unread" -gt 0 ]; then
  echo "::error::commit identity audit failed: $summary"
  exit 1
fi
if [ "$commits" -eq 0 ]; then
  echo "::error::commit identity audit failed: $summary — nothing was read, so nothing was judged"
  exit 1
fi
echo "commit identity audit passed: $summary"
