#!/usr/bin/env bash
# Decide whether the change under test can alter what swift-latest builds or
# tests, so that the macOS job runs only when it can. Writes `run=true` or
# `run=false` to $GITHUB_OUTPUT, with the reason in the log and the job summary.
#
#   EVENT_NAME  github.event_name
#   SHA         github.sha: the merge commit of a pull request, or the pushed commit
#   BEFORE_SHA  github.event.before: what a push moved the branch from
#
# Runs in a checkout of the caller that holds both sides of the comparison.
#
# `false` needs proof. An event this script does not know, a SHA that is empty
# or missing and a git command that fails all answer `true`: a needless macOS
# job costs minutes, while a wrong skip reports a required check as passed.
#
# pull_request: `false` when every changed file is one of
#   - .github/**, except the caller of swift-latest
#   - *.md outside Sources/ and Tests/, and LICENSE*, glyph.toml and .vale.ini
#     at the root, unless the package's code names the file. Tests do read
#     documents: chord's ConfigWarningKindSyncTests reads docs/glossary.md, and
#     perch's CLIGrammarTests reads README.md. A mention in a comment counts
#     too: over the last 60 commits of each of the eight repos, this rule kept
#     22 of 259 document-only changes on macOS (2026-12-24), too few to pay for
#     telling a comment from code.
# push: `true` when Package.swift, Package.resolved or the caller changed. The
#   pull request already built the change. A run on the default branch is for
#   the SwiftPM cache, because a pull request cannot read the cache that another
#   pull request saved. The caller cancels a run when the next push arrives, so
#   a dependency change followed at once by another push saves no cache. Pull
#   requests then start from the older one until the next dependency change.
set -uo pipefail

caller=.github/workflows/swift-latest.yml

decide() { # decide <true|false> <reason>
  echo "swift-scope: run=$1 ($2)"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "swift-latest: run=$1 ($2)" >> "$GITHUB_STEP_SUMMARY"
  fi
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "run=$1" >> "$GITHUB_OUTPUT"
  fi
  exit 0
}

event="${EVENT_NAME:-}"
sha="${SHA:-}"

# `git diff "$a" "$b"` with two empty strings exits 0 and lists nothing, which
# would read as "nothing changed", so each side is resolved to a commit first.
commit() { git rev-parse --verify --quiet "$1^{commit}"; }

head="$(commit "$sha")" || decide true "cannot resolve the commit under test '$sha'"

case "$event" in
  pull_request)
    # Against the merge commit's first parent, the diff is this pull request's
    # change and nothing else. A commit with one parent is not that merge.
    commit "$head^2" >/dev/null || decide true "$head is not a merge commit, or its parents are not fetched"
    base="$(commit "$head^1")" || decide true "cannot resolve the first parent of $head"
    ;;
  push)
    # All zeros when the push created the branch.
    base="$(commit "${BEFORE_SHA:-}")" || decide true "cannot resolve the commit before the push '${BEFORE_SHA:-}'"
    ;;
  *)
    decide true "no rule for the event '$event'"
    ;;
esac

changed="$(mktemp "${TMPDIR:-/tmp}/swift-scope.XXXXXX")" || decide true "cannot create a temporary file"
trap 'rm -f "$changed"' EXIT

# -z keeps a name with special characters intact. diff-tree pairs no renames by
# default, so a moved file is listed under its old name too.
git diff-tree -r -z --name-only "$base" "$head" > "$changed" \
  || decide true "git cannot compare $base with $head"

if [ "$event" = push ]; then
  while IFS= read -r -d '' file; do
    case "$file" in
      Package.swift | Package.resolved | "$caller") decide true "$file changed" ;;
    esac
  done < "$changed"
  decide false "the push changes no dependency"
fi

[ -s "$changed" ] || decide true "the pull request changes no file"

while IFS= read -r -d '' file; do
  # %q: a name can hold a newline, and a log line that starts with `::` is a
  # command to the runner.
  shown="$(printf '%q' "$file")"
  case "$file" in
    "$caller") decide true "$shown changed" ;;
    .github/*) continue ;;
    Sources/* | Tests/* | */Sources/* | */Tests/*) decide true "$shown changed" ;;
    *.md) ;;
    */*) decide true "$shown changed" ;;
    LICENSE* | glyph.toml | .vale.ini) ;;
    *) decide true "$shown changed" ;;
  esac
  # -i because the default file system of macOS ignores case.
  rc=0
  git grep -q -i -F -e "${file##*/}" "$head" -- Sources Tests scripts '*.sh' '*.swift' || rc=$?
  case "$rc" in
    0) decide true "$shown changed, and the package's code names it" ;;
    1) ;;
    *) decide true "git grep exited $rc while looking for $shown" ;;
  esac
done < "$changed"

decide false "the build and the tests read none of the changed files"
