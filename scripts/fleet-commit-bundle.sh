#!/usr/bin/env bash
# Land every changed manifest file on a repo's default branch as ONE commit —
# one push, not N. fleet-sync.yml calls this once per repo that has changes.
#
#   usage:  fleet-commit-bundle.sh <owner/repo> <branch> <src:dest>...
#   stdout: bundled <n> <commit-sha>          (on success)
#   exit:   0  the ref moved to the bundled commit
#           3  the ref update was REFUSED with the branch tip unmoved — a
#              protected branch; the caller falls back to its per-file PR path
#           1  any other API failure (the caller counts it failed; the next
#              scheduled run is idempotent)
#           2  usage error
#
# WHY ONE COMMIT. The Contents API writes one commit per file, so a sync that
# updates two canonicals pushes twice, seconds apart — and every push fires the
# repo's release run. Across a fleet sweep those windows stack until several
# repos' release runs PATCH their rolling drafts in the same second and GitHub
# answers bare 403s (no Retry-After): the intermittent red t-z7c1 measured on
# 2026-07-21/26. The Git Data API (blob → tree → commit → ref) is the supported
# way to write N files in one push; this script exists because that sequence is
# too long to live readably inside a `run:` block, and extraction is what makes
# it table-testable (tests/fleet-commit-bundle.test.sh, stubbed `gh` — the
# apply-repo-settings.sh pattern).
#
# WHAT IT PRESERVES, deliberately:
#   - the hub-fleet-sync[bot] AUTHOR — attribution, and nothing more. glyph v1
#     skipped `*[bot]` / `github-actions*` / `web-flow` authors outright;
#     that rule went out with the v2 rewrite (glyph f5a7f2a, #187), and since
#     v2 the only exclusion is a literal `exclude_authors` entry matched
#     against %an. No fleet glyph.toml lists this author (measured 2026-09-13:
#     35 configs, all `['dependabot[bot]', 'renovate[bot]']`), so the sigil
#     below — not the author — is what keeps these commits clean. The Git Data
#     API takes the author explicitly and, given no committer, records the
#     author as the committer too (sill c444838); a Contents API write records
#     the PAT user as the committer.
#   - the author's EMAIL in its `<id>+<login>@users.noreply.github.com` form,
#     where the login is a GitHub App THIS account owns
#     (github.com/apps/hub-fleet-sync, bot user id 348354577, no permissions,
#     installed nowhere — it exists for attribution only). GitHub resolves a
#     commit's author by email alone, so the bare `fleet-sync[bot]@users.noreply`
#     the fleet wrote until 2026-10-26 resolved to whoever registered an App
#     of that name: from 2026-10-15 that was an unrelated organization's App,
#     and every fleet-sync commit displayed as theirs (measured 2026-10-26 on
#     glyph 82aebc5). The id prefix pins the attribution to our bot — an App
#     rename keeps the id. fleet-sync.yml's Contents API paths carry the same
#     pair; change them together.
#   - the single-file commit message SHAPE — subject only, naming the one dest;
#     the multi-file case gets a (subject + body) shape. The grammar is glyph's
#     one sanctioned form (`:wrench:(fleet)= sync …`) — and the `=` is not
#     optional. It was dropped alongside the legacy `:robot: chore(fleet):`
#     token (t-271n), leaving every subject here matching no pattern: a repo
#     past its v1-acceptance window answers exit 3 on lint and refuses to
#     version the range on release (measured 2026-09-13 — glyph-monorepo-livefire
#     run 34745527599, a private repo's run 34745642568).
#   - no force. The ref update names the base it built on; if the branch moved
#     meanwhile the update fails, the script re-reads the tip and rebuilds ON
#     the new base (twice at most). A REFUSED update with an unmoved tip is not
#     a race — it is branch protection, and that verdict (exit 3) is what
#     routes the caller to its PR fallback, the same split the Contents API
#     gave it for free.
#
#   - each file's MODE. An entry takes the mode fleet-file-mode.sh gives its
#     source: 100755 for an executable canonical, 100644 otherwise. Until
#     2026-12 every entry was written 100644: the first sync of
#     repin-vendorhash.sh dropped furrow's executable bit (fee8188, mode
#     change 100755 => 100644).
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

full="${1:-}"; branch="${2:-}"; shift 2 2>/dev/null || true
if [ -z "$full" ] || [ -z "$branch" ] || [ "$#" -lt 1 ]; then
  echo "usage: fleet-commit-bundle.sh <owner/repo> <branch> <src:dest>..." >&2
  exit 2
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-commit-bundle.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

message() {
  if [ "$#" -eq 1 ]; then
    printf ':wrench:(fleet)= sync %s' "$1"
  else
    printf ':wrench:(fleet)= sync %d standard files in one push\n\n' "$#"
    printf '%s\n' "$@"
  fi
}

attempt=0
while :; do
  attempt=$((attempt + 1))

  base="$(gh api "repos/$full/git/ref/heads/$branch" --jq .object.sha)" \
    || { echo "cannot read the tip of $full@$branch" >&2; exit 1; }
  base_tree="$(gh api "repos/$full/git/commits/$base" --jq .tree.sha)" \
    || { echo "cannot read the tree of $full@$base" >&2; exit 1; }

  entries="[]"
  dests=()
  for pair in "$@"; do
    src="${pair%%:*}"; dest="${pair##*:}"
    [ -f "$src" ] || { echo "source file missing: $src" >&2; exit 1; }
    mode="$(bash "$here/fleet-file-mode.sh" want "$src")" \
      || { echo "cannot tell the mode of $src" >&2; exit 1; }
    b64="$(base64 < "$src" | tr -d '\n')"
    blob="$(gh api -X POST "repos/$full/git/blobs" \
      -f "content=$b64" -f "encoding=base64" --jq .sha)" \
      || { echo "cannot create a blob for $dest on $full" >&2; exit 1; }
    entries="$(printf '%s' "$entries" | jq --arg p "$dest" --arg m "$mode" --arg s "$blob" \
      '. + [{path: $p, mode: $m, type: "blob", sha: $s}]')" \
      || { echo "cannot build the tree entry for $dest" >&2; exit 1; }
    dests+=("$dest")
  done

  jq -n --arg base "$base_tree" --argjson tree "$entries" \
    '{base_tree: $base, tree: $tree}' > "$tmp/tree.json" \
    || { echo "cannot build the tree payload" >&2; exit 1; }
  tree="$(gh api -X POST "repos/$full/git/trees" --input "$tmp/tree.json" --jq .sha)" \
    || { echo "cannot create the tree on $full" >&2; exit 1; }

  jq -n --arg msg "$(message "${dests[@]}")" --arg tree "$tree" --arg parent "$base" \
    '{message: $msg, tree: $tree, parents: [$parent],
      author: {name: "hub-fleet-sync[bot]", email: "348354577+hub-fleet-sync[bot]@users.noreply.github.com"}}' \
    > "$tmp/commit.json" \
    || { echo "cannot build the commit payload" >&2; exit 1; }
  commit="$(gh api -X POST "repos/$full/git/commits" --input "$tmp/commit.json" --jq .sha)" \
    || { echo "cannot create the commit on $full" >&2; exit 1; }

  if gh api -X PATCH "repos/$full/git/refs/heads/$branch" -f "sha=$commit" >/dev/null 2>"$tmp/ref.err"; then
    echo "bundled $# $commit"
    exit 0
  fi

  # The update failed. A moved tip is a race — rebuild on the new base. An
  # unmoved tip means the branch itself refused us: protection, so hand the
  # caller its PR-fallback verdict instead of guessing from an error string.
  now="$(gh api "repos/$full/git/ref/heads/$branch" --jq .object.sha)" \
    || { echo "ref update failed and the tip of $full@$branch cannot be re-read: $(head -c 200 "$tmp/ref.err")" >&2; exit 1; }
  if [ "$now" = "$base" ]; then
    echo "ref update refused on $full@$branch with the tip unmoved — protected branch: $(head -c 200 "$tmp/ref.err")" >&2
    exit 3
  fi
  if [ "$attempt" -ge 2 ]; then
    echo "the tip of $full@$branch keeps moving ($base -> $now); giving up this run (the next sync is idempotent)" >&2
    exit 1
  fi
done
