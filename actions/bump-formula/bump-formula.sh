#!/usr/bin/env bash
# Pure Homebrew-formula mutation extracted from update-tap.yml's Bump step so
# self-test can table-test it (the git commit/push half needs a fake tap and
# stays in the reusable). Extracted byte-equivalent to the old inline logic; the
# formula path is $1 (was tap/Formula/$FORMULA.rb) and git is gone. See t-kve5.
# It has since gained two deliberate differences from that inline original, both
# noted at the code below: the rewrite is a single awk pass rather than three
# seds, and a refusal is atomic (the formula is left untouched).
#
# POSIX tools only, plus git for the copy's merge — no GNU extensions. This
# runs on ubuntu in Actions, but it has to stay runnable on the macOS dev
# machine too, because tests/bump-formula.test.sh is the ONLY way to see this
# logic execute before it reaches a tap: the git-push half is never
# smoke-tested. It previously used GNU `sed -i` with the `0,/re/` first-match
# address, so the table failed 5/8 on BSD sed and the one check that could
# catch a mutation bug locally could not be run at all.
#
# Two modes, chosen by SOURCE_PATH. Empty: move the formula's url and sha256 in
# place (the bump). Set (t-nxgf): replace the formula with the copy the caller's
# repo holds at SOURCE_PATH in TAG's tree, its url and sha256 filled by the same
# rewrite (the copy). The copy is read out of SOURCE_TARBALL, the tarball NEW_SHA
# was computed from, so the body and the sha256 always name one tree. Never from
# a later ref: a formula on main may need files TAG's tarball does not hold yet.
#
# Contract:
#   $1                    = path to the Formula .rb to mutate in place; neither
#                           mode creates it, so an app's first one is added by hand
#   env TAG               = target tag, e.g. v1.4.0
#   env NEW_SHA           = source-tarball sha256 (64 hex)
#   env REPO              = owner/repo whose archive/refs/tags tarball url is THE one
#   env FORMULA           = formula basename (messages only)
#   env ALLOW_DOWNGRADE   = "true" permits a backward move; else refused
#   env SOURCE_PATH       = "" for the bump; for the copy, the formula's path in REPO
#   env SOURCE_TARBALL    = TAG's source tarball (read by the copy only)
#   env DISCARD_TAP_EDITS = "true" lets the copy drop edits made in the tap
#   exit 0 = ok (mutated, or a no-op — file may be unchanged)
#   exit 1 = refused (backward move, edits made in the tap) or failed (an assert,
#            no file at $1 or at SOURCE_PATH, a download); the formula is left
#            untouched
set -euo pipefail
# action.yml sets all five, and so does every table case. Checked before the
# EXIT trap below exists: macOS /bin/bash 3.2 exits 0 when set -u stops a script
# that has an EXIT trap (bash 5.2 exits 1; both measured 2026-12-12), so a
# variable missing at its first use would pass for success there.
: "${TAG?}" "${NEW_SHA?}" "${REPO?}" "${FORMULA?}" "${ALLOW_DOWNGRADE?}"

f="$1"
if [ ! -f "$f" ]; then
  echo "::error::The tap holds no Formula/${FORMULA}.rb, and this run only updates a formula that is already there. Add the first one by hand: open a pull request to the tap that adds Formula/${FORMULA}.rb with its url at ${TAG} and sha256 \"${NEW_SHA}\". Later releases update it from there."
  exit 1
fi
# Match ONLY this repo's source tarball. A `resource` block vendoring a
# third-party tarball carries the same bare archive/refs/tags/vX.Y.Z.tar.gz
# shape, so an unqualified sed rewrites ITS url to this repo's tag — poisoning
# the formula (that resource tag doesn't exist) while both asserts below still
# pass, because they only check that the NEW values are present, never that
# nothing else moved. Repo-qualified + first-match scoped makes the collateral
# hit impossible rather than merely detected.
#
# `[.]` rather than `\.` throughout: identical as an ERE, but it also survives
# being handed to awk via -v, which interprets backslash escapes inside the
# value (`\.` is an undefined escape there). One spelling for both tools.
url_re="github[.]com/${REPO}/archive/refs/tags/v[0-9]+[.][0-9]+[.][0-9]+[.]tar[.]gz"
# The same url pinned to TAG — the post-condition the bump has to reach, and the
# pre-condition of the no-op below. Written once, asserted twice.
tag_url_re="github[.]com/${REPO}/archive/refs/tags/${TAG//./[.]}[.]tar[.]gz"

work="$(mktemp -d "${TMPDIR:-/tmp}/bump-formula.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

# All three mutations in ONE awk pass. Each `!done && match(...)` guard fires on
# the first matching line in the FILE, which is what GNU sed's `0,/re/` address
# bought and POSIX sed cannot express at all:
#
#   url      — the first repo-qualified source tarball only (see the note above).
#   sha256   — the first one only: the source tarball's, at the top of the
#              formula. A later resource/bottle sha256 stays put. Dropping `/g`
#              would NOT be enough — that still substitutes once per LINE, on
#              every line.
#   Both match on a `url "` / `sha256 "` statement line only. A comment that
#   quotes either line, such as a header that shows the copy's placeholders,
#   would otherwise take the new values while the real lines keep theirs, and
#   both asserts below would still pass (t-nxgf).
#   revision — every `revision N` line is dropped on a version bump. Revision
#              only matters when REbuilding the same upstream version (e.g. an
#              install-script fix at the same tag); a fresh tag resets it
#              naturally. Without this, a revision bumped while fixing a prior
#              release rides forward and renders as `1.5.0_2`.
#
# Splicing with substr() around RSTART/RLENGTH rather than sub() also means the
# replacement is inserted LITERALLY: a `&` or a `\1` arriving in TAG or NEW_SHA
# cannot turn into a backreference, which the sed form simply had to trust.
#
# fill <in> <out> <tag> <sha>
fill() {
  awk -v url_re="$url_re" \
      -v new_url="github.com/${REPO}/archive/refs/tags/${3}.tar.gz" \
      -v new_sha="$4" '
    !url_done && /^[ \t]*url "/ && match($0, url_re) {
      $0 = substr($0, 1, RSTART - 1) new_url substr($0, RSTART + RLENGTH)
      url_done = 1
    }
    !sha_done && /^[ \t]*sha256 "/ && match($0, /sha256 "[0-9a-f]{64}"/) {
      $0 = substr($0, 1, RSTART - 1) "sha256 \"" new_sha "\"" substr($0, RSTART + RLENGTH)
      sha_done = 1
    }
    /^  revision [0-9]+$/ { next }
    { print }
  ' "$1" >"$2"
}

# The formula with its url's version and its sha256 at placeholders and no
# revision line: what is left of a formula once the rewrite's own fields are
# gone. The copy compares formulas through it, so a placeholder of any value
# (wand's copy says v3.0.0) never reads as a change.
#
# strip <in> <out>
strip() {
  fill "$1" "$2" v0.0.0 0000000000000000000000000000000000000000000000000000000000000000
}

# The formula already ships TAG: this repo's tarball url at TAG and the new sha
# both present.
at_tag() {
  grep -qE "$tag_url_re" "$1" && grep -q "sha256 \"${NEW_SHA}\"" "$1"
}

# Assert the bump landed BEFORE it becomes the formula. Checking the candidate
# rather than the file makes a refusal ATOMIC: a formula whose url format drifted
# so the url pattern matched nothing used to be left on disk with its sha256
# already rewritten — refused, but half-updated. Nothing downstream shipped that
# (update-tap.yml's commit/push steps never run after a non-zero exit), yet a
# rewritten working tree after a command that said it refused is a trap for
# whoever debugs the drift by hand.
#
# These assert PRESENCE of the new values only; they cannot see collateral damage
# elsewhere in the file, which is why the rewrites above are scoped rather than
# merely checked afterwards.
#
# assert_filled <candidate> <what the candidate was made from, for the message>
assert_filled() {
  grep -qE "$tag_url_re" "$1" \
    || { echo "::error::tap bump failed: ${TAG} tarball URL missing in ${2} after rewrite (formula left untouched)."; exit 1; }
  grep -q "sha256 \"${NEW_SHA}\"" "$1" \
    || { echo "::error::tap bump failed: sha256 not updated in ${2} after rewrite (formula left untouched)."; exit 1; }
}

# Refuse to move the formula BACKWARD. Nothing upstream guarantees the resolved
# tag is newer than what the tap already ships: the release path trusts the event
# payload (publishing an older release moves it back), and the latest-fetch
# fallback resolves the newest PUBLISHED release, which lags the tap whenever a
# shipped release gets re-drafted. Either way the bump below would rewrite
# url+sha, pass both asserts and push a silent `brew upgrade` DOWNGRADE, green.
# Rolling a bad release back is a real need, so it stays possible — but only when
# asked for explicitly (allow-downgrade=true).
#
# Sets cur: the version the tap's formula points at, "" when its url is not one
# of REPO's tarballs.
refuse_backward() {
  cur="$(grep -oE "$url_re" "$f" | head -1 | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' || true)"
  if [ -n "$cur" ] && [ "$cur" != "${TAG}" ]; then
    newest="$(printf '%s\n%s\n' "$cur" "${TAG}" | sort -V | tail -1)"
    if [ "$newest" != "${TAG}" ]; then
      if [ "${ALLOW_DOWNGRADE}" = "true" ]; then
        echo "::warning::${FORMULA}: ${cur} → ${TAG} moves the tap BACKWARD; proceeding (allow-downgrade=true)."
      else
        echo "::error::Refusing to move ${FORMULA} BACKWARD (${cur} → ${TAG}). Re-run with allow-downgrade=true if this rollback is intended."
        exit 1
      fi
    fi
  fi
}

if [ -z "${SOURCE_PATH:-}" ]; then
  # No-op when the formula already matches (repo tarball url at TAG and the new
  # sha both present). Leaves the file untouched.
  if at_tag "$f"; then
    echo "::notice::Formula already at ${TAG} — nothing to do."
    exit 0
  fi
  refuse_backward
  fill "$f" "$work/new.rb" "$TAG" "$NEW_SHA"
  assert_filled "$work/new.rb" "$f"
  # Commit. Write THROUGH the original path rather than `mv` — keeps the inode,
  # mode and any git-tracked permissions of the formula the caller handed us.
  cat "$work/new.rb" >"$f"
  exit 0
fi

# Copy SOURCE_PATH out of a GitHub source tarball; return 1 when its tree holds
# no file there. The top directory is matched by the glob, never built from the
# tag: GitHub names it <repo>-<tag without its v> (wand-11.0.0/ in wand's
# v11.0.0 tarball), and that is GitHub's choice, not a contract. The whole
# tarball is unpacked because GNU tar and bsdtar select a member by pattern
# with different flags.
#
# extract <tarball> <out>
extract() {
  local tree hit
  tree="$(mktemp -d "$work/tree.XXXXXX")" || exit 1
  tar -xzf "$1" -C "$tree" \
    || { echo "::error::cannot unpack ${1} — ${FORMULA} not copied (formula left untouched)."; exit 1; }
  for hit in "$tree"/*/"$SOURCE_PATH"; do
    if [ -f "$hit" ]; then
      cp "$hit" "$2"
      return 0
    fi
  done
  return 1
}

if ! extract "${SOURCE_TARBALL:-}" "$work/source.rb"; then
  echo "::error::${REPO} holds no file ${SOURCE_PATH} at ${TAG} — ${FORMULA} not copied (formula left untouched)."
  exit 1
fi
fill "$work/source.rb" "$work/new.rb" "$TAG" "$NEW_SHA"
assert_filled "$work/new.rb" "${SOURCE_PATH} at ${TAG}"

if cmp -s "$f" "$work/new.rb"; then
  echo "::notice::${FORMULA} in the tap already matches ${SOURCE_PATH} at ${TAG} — nothing to do."
  exit 0
fi
refuse_backward

# Refuse to overwrite an edit made in the tap. Eight pull requests edited the
# tap's formulas directly on 2026-12-09..11 (homebrew-tap#24–#30 and #32), and
# without this check such an edit vanishes at the next release of a source that
# lacks it. The tap's formula CI notices only a loss that breaks brew install,
# test or audit; a caveats or comment edit goes unseen.
#
# An edit is a difference between the tap's formula and the source at the release
# that formula points at (cur). The release being copied cannot be the reference:
# a difference from it is also what every change the release makes to the source
# looks like. The copy drops an edit when merging the edits into it changes it; a
# copy that already holds every edit merges to itself. So after a refusal, a later
# release whose source holds the edits is written, even when that release also
# changes the formula elsewhere — comparing the tap with the source at cur alone
# would refuse every release from then on, because the tap stays at cur. A release
# that changes a line at or next to an edit conflicts in the merge, which cannot
# tell whether the copy holds the edit; that refusal says so.
mkdir "$work/cmp"
strip "$f" "$work/cmp/tap.rb"
strip "$work/new.rb" "$work/cmp/copy.rb"
if cmp -s "$work/cmp/tap.rb" "$work/cmp/copy.rb"; then
  # Only url, sha256 or a revision line differ — the bump's own fields. Keep a
  # revision the tap added at TAG, as the bump does: dropping it would move the
  # formula's version backward (1.0.0_1 → 1.0.0).
  if at_tag "$f"; then
    echo "::notice::Formula already at ${TAG} — nothing to do."
    exit 0
  fi
elif [ "${DISCARD_TAP_EDITS:-}" = "true" ]; then
  echo "::warning::${FORMULA}: copying ${SOURCE_PATH} at ${TAG} over the tap's formula without looking for edits made in the tap (discard-tap-edits=true)."
else
  if [ -z "$cur" ]; then
    echo "::error::Refusing to copy ${SOURCE_PATH} at ${TAG} over Formula/${FORMULA}.rb: its url names no ${REPO} release tarball, so there is no release to tell its edits from. The lines the copy would change, url and sha256 at placeholders:"
    (cd "$work/cmp" && diff -u tap.rb copy.rb) || true
    echo "If every line above is meant, re-run with discard-tap-edits: true."
    exit 1
  fi
  if [ "$cur" = "$TAG" ]; then
    cp "$work/source.rb" "$work/base-source.rb"
  else
    if ! curl -fsSL -o "$work/base.tgz" "https://github.com/${REPO}/archive/refs/tags/${cur}.tar.gz"; then
      echo "::error::cannot download ${REPO} ${cur}, the release the tap's formula points at — ${FORMULA} not copied (formula left untouched). Re-run if the download failed on the way. Without that release the tap's edits cannot be told from the release's changes; the lines the copy would change, url and sha256 at placeholders:"
      (cd "$work/cmp" && diff -u tap.rb copy.rb) || true
      echo "If that release is gone and every line above is meant, re-run with discard-tap-edits: true."
      exit 1
    fi
    if ! extract "$work/base.tgz" "$work/base-source.rb"; then
      echo "::error::Refusing to copy ${SOURCE_PATH} at ${TAG} over Formula/${FORMULA}.rb: ${REPO} holds no file ${SOURCE_PATH} at ${cur}, the release the tap's formula points at, so the tap's edits cannot be told from the release's changes. The lines the copy would change, url and sha256 at placeholders:"
      (cd "$work/cmp" && diff -u tap.rb copy.rb) || true
      echo "If every line above is meant, re-run with discard-tap-edits: true."
      exit 1
    fi
  fi
  strip "$work/base-source.rb" "$work/cmp/base.rb"
  # git merge-file exits with the number of conflicts (at most 127), or above
  # that on an error. It needs no repository, yet it reads the one around its
  # working directory, and stops at a .git it cannot follow (a worktree copied
  # elsewhere, measured 2026-12-12): run it where no repository can be found.
  merged=0
  (cd "$work/cmp" && GIT_CEILING_DIRECTORIES="$work" git merge-file -p copy.rb base.rb tap.rb) >"$work/cmp/merged.rb" || merged=$?
  if [ "$merged" -gt 127 ]; then
    echo "::error::git merge-file failed (exit ${merged}) — ${FORMULA} not copied (formula left untouched)."
    exit 1
  fi
  # A conflicted merge holds its markers, so it never equals the copy.
  if cmp -s "$work/cmp/merged.rb" "$work/cmp/copy.rb"; then
    echo "::notice::${SOURCE_PATH} at ${TAG} holds every edit made in the tap against ${cur} — copying."
  else
    if [ "$merged" -eq 0 ]; then
      echo "::error::Refusing to copy ${SOURCE_PATH} at ${TAG} over Formula/${FORMULA}.rb: the copy would drop edits made in the tap. The edits, against ${SOURCE_PATH} at ${cur}, the release the tap's formula points at (base.rb = that release, tap.rb = the tap), url and sha256 at placeholders:"
    else
      echo "::error::Refusing to copy ${SOURCE_PATH} at ${TAG} over Formula/${FORMULA}.rb: the release changes lines at or next to edits made in the tap, so whether the copy holds them cannot be told. The edits, against ${SOURCE_PATH} at ${cur}, the release the tap's formula points at (base.rb = that release, tap.rb = the tap), url and sha256 at placeholders:"
    fi
    (cd "$work/cmp" && diff -u base.rb tap.rb) || true
    if [ "$merged" -ne 0 ]; then
      echo "The lines the copy would change in the tap's formula (copy.rb = the copy):"
      (cd "$work/cmp" && diff -u tap.rb copy.rb) || true
      echo "If the copy holds every edit above, re-run with discard-tap-edits: true. If not, move the edits into ${SOURCE_PATH} in ${REPO} and release again."
    else
      echo "Move the edits into ${SOURCE_PATH} in ${REPO} and release again, or re-run with discard-tap-edits: true to drop them."
    fi
    exit 1
  fi
fi
cat "$work/new.rb" >"$f"
