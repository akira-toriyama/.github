#!/usr/bin/env bash
# The cask half of update-tap.yml: take <cask>.rb from a published release and
# write it over the tap's copy. The cask is never made here. It names the
# release's archives by sha256, so a cask that is made again could name other
# bytes than the ones that are published.
#
# THE GATE. A draft's files and its target are two separate things on GitHub:
# glyph moves the target on every push to main, and the job after it replaces
# the files. A draft that is published in between carries files that were built
# from another commit than the one its tag is on. Publishing cannot be stopped
# from here, so this is the last place that can keep such a release from
# `brew`: every file must have an attestation that names the tag's commit.
#
# Runs on ubuntu in Actions and, for tests/bump-cask.test.sh, on macOS with
# /bin/bash 3.2 and the BSD tools. Needs gh and jq.
#
# Contract:
#   $1                  = path of the cask in the tap's checkout; created when
#                         it is not there (an app's first release)
#   env TAG             = the published release, vX.Y.Z
#   env REPO            = owner/repo of the release
#   env CASK            = the cask's name; the release's file is <cask>.rb
#   env ALLOW_DOWNGRADE = "true" permits a backward move; else refused
#   env GH_TOKEN        = for gh; `contents: read` is enough in a public repo
#   exit 0 = written, or left as it is: a prerelease, or the same cask already
#   exit 1 = refused or failed; the file at $1 is untouched
set -euo pipefail
# Checked before the EXIT trap below exists: macOS /bin/bash 3.2 exits 0 when
# set -u stops a script that has an EXIT trap (bump-formula.sh has the
# measurement).
: "${TAG?}" "${REPO?}" "${CASK?}" "${ALLOW_DOWNGRADE?}"
f="$1"

die() {
  echo "::error::$*"
  exit 1
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

# The first `version "…"` line of a cask.
version_of() {
  sed -nE 's/^[[:space:]]*version "([^"]+)".*/\1/p' "$1" | head -n 1
}

work="$(mktemp -d "${TMPDIR:-/tmp}/bump-cask.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
# What to do about a release whose files are wrong. No file can be added to it
# or replaced where releases are immutable, and its version is used up.
next="Release the next version: land a change that raises the version on the default branch, and publish its draft after the release run of that commit has succeeded."

# This endpoint answers 404 for a draft.
if ! gh api "repos/$REPO/releases/tags/$TAG" >"$work/release.json" 2>"$work/err"; then
  cat "$work/err"
  if grep -q 'HTTP 404' "$work/err"; then
    die "$REPO has no published release $TAG. The tap is untouched. Check the tag. If $TAG is a draft, publish it: that starts this workflow."
  fi
  die "could not read the release $TAG of $REPO. The tap is untouched. Run this workflow again."
fi

# GitHub's flag, or the tag's own suffix: either one alone marks a prerelease,
# and `brew upgrade` must not hand it to everyone.
if [ "$(jq -r '.prerelease' "$work/release.json")" = true ] || [[ "$TAG" == v*-* ]]; then
  echo "::notice::$TAG of $REPO is a prerelease, and the tap takes none — nothing to do."
  exit 0
fi
tag_re='^v[0-9]+[.][0-9]+[.][0-9]+$'
[[ "$TAG" =~ $tag_re ]] || die "the tag $TAG is not vX.Y.Z, so its place among the versions of $CASK cannot be told. The tap is untouched."
version="${TAG#v}"

# Refuse to move the tap BACKWARD. The release event of an older version, or a
# dispatch with an older tag, would otherwise make `brew upgrade` serve it.
if [ -f "$f" ]; then
  have="$(version_of "$f")"
  [ -n "$have" ] || die "the tap's Casks/$CASK.rb has no version line, so whether $TAG is newer cannot be told. The tap is untouched. Delete that file in the tap and run this workflow again: it writes the release's."
  if [ "$have" != "$version" ] && [ "$(printf '%s\n%s\n' "$have" "$version" | sort -V | tail -n 1)" != "$version" ]; then
    [ "$ALLOW_DOWNGRADE" = true ] \
      || die "Refusing to move $CASK BACKWARD (v$have → $TAG). Re-run with allow-downgrade=true if this rollback is intended."
    echo "::warning::$CASK: v$have → $TAG moves the tap BACKWARD; proceeding (allow-downgrade=true)."
  fi
fi

jq -e --arg name "$CASK.rb" 'any(.assets[]; .name == $name)' "$work/release.json" >/dev/null \
  || die "the release $TAG of $REPO holds no $CASK.rb. The tap is untouched. If its cask has another name, pass that name as cask in the caller's update-tap.yml. If it holds no cask, its files are incomplete. $next"
# refs/tags/, although GitHub documents tags/: that form answers 422 for an
# annotated tag (measured on glyph's v8.1.2, 2026-12-28).
commit="$(gh api "repos/$REPO/commits/refs/tags/$TAG" --jq .sha)" \
  || die "could not read the commit of the tag $TAG of $REPO. The tap is untouched. Run this workflow again."
gh release download "$TAG" --repo "$REPO" --dir "$work/files" \
  || die "could not download the files of the release $TAG of $REPO. The tap is untouched. Run this workflow again."

# The commits that the attestations of a file name, one to a line. Empty when it
# has none, and when GitHub does not answer.
built_from() {
  gh attestation verify "$1" --repo "$REPO" --format json \
    --jq '.[].verificationResult.signature.certificate.sourceRepositoryDigest' 2>/dev/null | sort -u
}

# Every file, not the cask alone: the archives are what `brew` installs, and
# checksums.txt is what a user compares them with.
for file in "$work/files"/*; do
  base="$(basename "$file")"
  verified=0
  for try in 1 2 3; do
    if gh attestation verify "$file" --repo "$REPO" --source-digest "$commit" >/dev/null 2>"$work/err"; then
      verified=1
      break
    fi
    # gh exits 1 for a file of another commit and for a request that failed.
    # Only the first is final.
    from="$(built_from "$file" || true)"
    if [ -n "$from" ] && ! grep -qxF "$commit" <<<"$from"; then
      die "$base in the release $TAG was built from $(paste -s -d ' ' - <<<"$from"), and the tag $TAG is on $commit. The tap is untouched, and \`brew\` keeps serving the version before. $next"
    fi
    [ "$try" -eq 3 ] || sleep 5
  done
  if [ "$verified" -ne 1 ]; then
    cat "$work/err"
    die "$base in the release $TAG has no attestation that says it was built from $commit, the commit of the tag, or GitHub did not answer. The tap is untouched. Run this workflow again. If it fails here again, the file has none. $next"
  fi
done
echo "every file of $TAG was built from $commit, the commit of the tag"

# The cask against the release it came with: `brew` downloads what the urls name
# and compares it with the sha256 values.
new="$work/files/$CASK.rb"
[ "$(version_of "$new")" = "$version" ] \
  || die "$CASK.rb in the release $TAG says version \"$(version_of "$new")\". The tap is untouched. $next"
urls=0
sed -nE 's/^[[:space:]]*url "([^"]+)".*/\1/p' "$new" >"$work/urls"
while IFS= read -r url; do
  url="${url//'#{version}'/$version}"
  name="${url##*/}"
  [ "$url" = "https://github.com/$REPO/releases/download/$TAG/$name" ] && [ -f "$work/files/$name" ] \
    || die "$CASK.rb in the release $TAG names $url, which is no file of that release. The tap is untouched. $next"
  grep -qF "sha256 \"$(sha256 "$work/files/$name")\"" "$new" \
    || die "$CASK.rb in the release $TAG does not hold the sha256 of $name. The tap is untouched. $next"
  urls=$((urls + 1))
done <"$work/urls"
[ "$urls" -gt 0 ] || die "$CASK.rb in the release $TAG names no url. The tap is untouched. $next"

if [ -f "$f" ] && cmp -s "$f" "$new"; then
  echo "::notice::the tap already holds $CASK.rb of $TAG — nothing to do."
  exit 0
fi
mkdir -p "$(dirname "$f")"
cat "$new" >"$f"
