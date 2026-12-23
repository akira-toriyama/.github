#!/usr/bin/env bash
# Land a repo's rewritten files on a bot branch as ONE commit on the
# default-branch tip the rewrite was computed from — and land nothing when that
# is already what the branch holds. A hub writer that opens one pull request
# per repo calls this once per repo whose files need moving: today
# glyph-pin-rewrite.yml, for its `glyph-pin/vX.Y.Z` branches.
#
#   usage:  fleet-branch-land.sh <author-login> <author-id> <owner/repo> <base-sha> <branch> <message> <src:dest>...
#   stdout: landed <n> <commit-sha>   the branch now points at a fresh commit
#           level <commit-sha>        the branch already held it; nothing written
#   exit:   0  landed or level
#           3  the branch carries commits this author did not write — left
#              untouched (the caller warns; a person owns that branch now)
#           4  <author-login> does not resolve to <author-id> on GitHub —
#              nothing written (see THE AUTHOR below)
#           1  any other API failure (the caller counts it skipped; the next
#              scheduled run is idempotent)
#           2  usage error, a malformed <author-login> or <author-id> included
#
# THE INVARIANT: the branch is a pure function of (default-branch tip, the
# files the caller passes) — exactly one commit, parented on that tip, carrying
# those files. Every run re-derives that commit and force-moves the ref onto
# it; a branch already in that state is left alone. Two measured failures of the
# Contents-API-per-path writer this replaces (t-xr4k, 2026-09-24):
#
#   - the Contents API commits on every PUT, identical bytes included, so the
#     nightly apply stacked one EMPTY commit per night on every open pin branch
#     (chord#219: 9 commits, 8 empty, net diff one line);
#   - an existing branch was adopted as-is and never followed its base, so the
#     first fleet-sync push after the branch opened left every pin PR BEHIND
#     under `required_status_checks.strict` — 6 of the 17 v3.3.1 PRs sat
#     unmergeable for 8 days, `gh pr merge` refusing each one.
#
# Rebuilding on the tip closes both: identical bytes mean no commit, and a moved
# tip means one fresh commit on it. The force is safe BECAUSE of the author
# guard — the branch is rebuilt only when every commit on it is this author's
# own (exit 3 otherwise), so nothing a person pushed there is ever discarded.
#
# The base is the sha the CALLER read its files from, not the tip re-read here:
# a tip that moved between the read and the landing would otherwise have the
# rewrite of an older file planted over the newer one. Built on the older sha,
# the branch is merely behind by that commit, and the next run rebuilds it.
#
# THE AUTHOR is the caller's: each writer lands as its own bot, a GitHub App
# registered on this account for attribution only (no permissions, installed
# nowhere), named `hub-<workflow>`. glyph-pin-rewrite.yml passes
# `hub-glyph-pin-rewrite[bot]` and 348594492 (github.com/apps/
# hub-glyph-pin-rewrite). The pair does two jobs:
#   - attribution. The commit is signed `<author-id>+<author-login>@users.
#     noreply.github.com`, and the id prefix is what pins it: GitHub resolves an
#     author by email alone, so a bare <name>[bot]@users.noreply resolves to
#     whoever registers an App of that name (fleet-sync[bot] was a stranger's
#     from 2026-10-15; the history is in scripts/fleet-commit-bundle.sh). The
#     committer stays the PAT user, as with the Contents API path this replaces.
#   - the guard's key. The login is how a rebuild tells its own commits from a
#     person's.
# Both rest on the login being OURS, so every run asks GitHub who holds it
# before it writes anything: `users/<author-login>` must answer <author-id>.
# A login nobody has registered yet (404) or one that answers another id is
# exit 4 — a writer whose App does not exist cannot land, whatever its caller
# was told.
#
# WHAT IT PRESERVES, deliberately:
#   - the message is passed in whole. The caller composes it from the pull
#     request's title, so a squash merge — which takes the commit's own subject
#     when a PR holds exactly one commit — carries the same sigil the PR title
#     does.
#
# Files are written mode 100644 — glyph-pin-rewrite's pin sites live in
# workflow YAML and glyph.toml.
set -uo pipefail

author="${1:-}"; author_id="${2:-}"; full="${3:-}"; base="${4:-}"; branch="${5:-}"; message="${6:-}"
shift 6 2>/dev/null || true
if [ -z "$author" ] || [ -z "$author_id" ] || [ -z "$full" ] || [ -z "$base" ] || [ -z "$branch" ] \
   || [ -z "$message" ] || [ "$#" -lt 1 ]; then
  echo "usage: fleet-branch-land.sh <author-login> <author-id> <owner/repo> <base-sha> <branch> <message> <src:dest>..." >&2
  exit 2
fi
# The two are spliced into an email address and a URL: accept only the shape
# a bot login and a user id have.
case "$author" in
  *'[bot]') ;;
  *) echo "author login must be <name>[bot]: $author" >&2; exit 2 ;;
esac
author_name="${author%\[bot\]}"
case "$author_name" in
  # Spelled out, not [a-z]: a range follows the locale's collation, and in some
  # an uppercase letter sorts inside it.
  ''|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*)
    echo "author login must be lowercase letters, digits and '-' before [bot]: $author" >&2; exit 2 ;;
esac
case "$author_id" in
  ''|0*|*[!0123456789]*) echo "author id must be a positive integer: $author_id" >&2; exit 2 ;;
esac
author_email="${author_id}+${author}@users.noreply.github.com"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-branch-land.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

# Who holds the login, asked before the first write (THE AUTHOR, above). Only a
# 404 proves nobody does; any other failure leaves it unknown and is exit 1.
if held_id="$(gh api "users/${author_name}%5Bbot%5D" --jq .id 2>"$tmp/user.err")"; then
  if [ "$held_id" != "$author_id" ]; then
    echo "$author is user id $held_id on GitHub, not $author_id — nothing written" >&2
    exit 4
  fi
elif grep -q 'HTTP 404' "$tmp/user.err"; then
  echo "$author is not a GitHub user (no App of that name is registered) — nothing written" >&2
  exit 4
else
  echo "cannot read the user $author: $(head -c 200 "$tmp/user.err")" >&2
  exit 1
fi

base_tree="$(gh api "repos/$full/git/commits/$base" --jq .tree.sha)" \
  || { echo "cannot read the tree of $full@$base" >&2; exit 1; }

# blobs → one tree entry per file, on the base's tree. Blobs and trees are
# content-addressed: re-posting what already exists answers the same sha and
# writes nothing, so building the tree first is what lets "level" be decided by
# comparing whole trees rather than trusting a per-path read.
entries="[]"
for pair in "$@"; do
  src="${pair%%:*}"; dest="${pair##*:}"
  [ -f "$src" ] || { echo "source file missing: $src" >&2; exit 1; }
  b64="$(base64 < "$src" | tr -d '\n')"
  blob="$(gh api -X POST "repos/$full/git/blobs" -f "content=$b64" -f "encoding=base64" --jq .sha)" \
    || { echo "cannot create a blob for $dest on $full" >&2; exit 1; }
  entries="$(printf '%s' "$entries" | jq --arg p "$dest" --arg s "$blob" \
    '. + [{path: $p, mode: "100644", type: "blob", sha: $s}]')" \
    || { echo "cannot build the tree entry for $dest" >&2; exit 1; }
done
jq -n --arg base "$base_tree" --argjson tree "$entries" '{base_tree: $base, tree: $tree}' > "$tmp/tree.json" \
  || { echo "cannot build the tree payload" >&2; exit 1; }
tree="$(gh api -X POST "repos/$full/git/trees" --input "$tmp/tree.json" --jq .sha)" \
  || { echo "cannot create the tree on $full" >&2; exit 1; }

# The branch, if it exists. Level = one commit on the base with this exact
# tree; anything else (a moved tip, stacked commits, different bytes) is
# rebuilt — but only over this author's own commits.
exists=0
if head="$(gh api "repos/$full/git/ref/heads/$branch" --jq .object.sha 2>"$tmp/ref.err")"; then
  exists=1
  head_meta="$(gh api "repos/$full/git/commits/$head" --jq '"\(.tree.sha) \(.parents[0].sha // "-")"')" \
    || { echo "cannot read the commit at $full@$branch" >&2; exit 1; }
  if [ "${head_meta%% *}" = "$tree" ] && [ "${head_meta##* }" = "$base" ]; then
    echo "level $head"
    exit 0
  fi
  foreign="$(gh api "repos/$full/compare/$base...$branch" \
    | jq -r --arg a "$author" '[.commits[] | select(.commit.author.name != $a) | .sha[0:7]] | join(" ")')" \
    || { echo "cannot compare $full@$branch against $base" >&2; exit 1; }
  if [ -n "$foreign" ]; then
    echo "$full@$branch carries commit(s) not authored by $author ($foreign) — left untouched" >&2
    exit 3
  fi
elif ! grep -q 'HTTP 404' "$tmp/ref.err"; then
  # Only a 404 proves absence. Any other answer leaves the branch's state
  # UNKNOWN, and creating over an unknown branch is exactly what the author
  # guard above exists to prevent.
  echo "cannot read $full@$branch: $(head -c 200 "$tmp/ref.err")" >&2
  exit 1
fi

jq -n --arg msg "$message" --arg tree "$tree" --arg parent "$base" --arg a "$author" --arg e "$author_email" \
  '{message: $msg, tree: $tree, parents: [$parent],
    author: {name: $a, email: $e}}' > "$tmp/commit.json" \
  || { echo "cannot build the commit payload" >&2; exit 1; }
commit="$(gh api -X POST "repos/$full/git/commits" --input "$tmp/commit.json" --jq .sha)" \
  || { echo "cannot create the commit on $full" >&2; exit 1; }

if [ "$exists" -eq 1 ]; then
  gh api -X PATCH "repos/$full/git/refs/heads/$branch" -f "sha=$commit" -F force=true >/dev/null \
    || { echo "cannot move $full@$branch onto $commit" >&2; exit 1; }
else
  gh api -X POST "repos/$full/git/refs" -f "ref=refs/heads/$branch" -f "sha=$commit" >/dev/null \
    || { echo "cannot create $full@$branch at $commit" >&2; exit 1; }
fi
echo "landed $# $commit"
