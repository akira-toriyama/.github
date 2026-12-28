#!/usr/bin/env bash
# Table-test actions/bump-formula/bump-formula.sh against tests/fixtures/tap/*.rb.
# Runs the REAL script (drift-free); self-test.yml invokes this on ubuntu, and it
# runs unchanged on the macOS dev machine — the script under test is POSIX-only
# for exactly that reason (see its header). See t-kve5.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/bump-formula/bump-formula.sh"
fixtures="$root/tests/fixtures/tap"
OLDSHA="1111111111111111111111111111111111111111111111111111111111111111"
NEWSHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
fails=0

# run_on <tag> <new_sha> <repo> <formula> <allow_downgrade>
# Runs the script against the CURRENT $WORK — so a case can chain a second bump
# onto the file the first one produced, which is what a real release loop does.
# Sets: OUT (stdout+stderr), RC (exit code).
run_on() {
  OUT="$(TAG="$1" NEW_SHA="$2" REPO="$3" FORMULA="$4" ALLOW_DOWNGRADE="$5" \
         bash "$script" "$WORK" 2>&1)"; RC=$?
}
# run_case <fixture> <tag> <new_sha> <repo> <formula> <allow_downgrade>
# Sets: WORK (a fresh mutable copy of the fixture), plus everything run_on sets.
run_case() {
  WORK="$(mktemp "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
  cp "$fixtures/$1" "$WORK"; shift
  run_on "$@"
}
pass() { echo "ok   - $1"; rm -f "$WORK"; }
fail() {
  echo "FAIL - $1 (rc=$RC)"
  # shellcheck disable=SC2001  # per-line indent of captured output — sed is clearest
  echo "$OUT" | sed 's/^/       /'
  rm -f "$WORK"
  fails=$((fails + 1))
}

run_case plain.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v2.0.0.tar.gz" "$WORK" \
  && grep -q "sha256 \"$NEWSHA\"" "$WORK"; then
  pass "plain bump moves url+sha"
else
  fail "plain bump moves url+sha"
fi

run_case with-resource.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v2.0.0.tar.gz" "$WORK" \
  && grep -q "github.com/someone-else/dep/archive/refs/tags/v9.9.9.tar.gz" "$WORK" \
  && grep -q "sha256 \"2222222222222222222222222222222222222222222222222222222222222222\"" "$WORK" \
  && grep -q "sha256 \"$NEWSHA\"" "$WORK"; then
  pass "resource block third-party url+sha untouched (#98)"
else
  fail "resource block third-party url+sha untouched (#98)"
fi

run_case with-head.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && grep -q 'head "https://github.com/akira-toriyama/facet.git", branch: "main"' "$WORK" \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v2.0.0.tar.gz" "$WORK"; then
  pass "head line unmoved"
else
  fail "head line unmoved"
fi

run_case with-revision.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && ! grep -qE '^  revision [0-9]+$' "$WORK" \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v2.0.0.tar.gz" "$WORK"; then
  pass "revision line dropped"
else
  fail "revision line dropped"
fi

run_case plain.rb v0.9.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 1 ] && grep -q "Refusing to move" <<<"$OUT"; then
  pass "downgrade refused"
else
  fail "downgrade refused"
fi

run_case plain.rb v0.9.0 "$NEWSHA" akira-toriyama/facet facet true
if [ "$RC" -eq 0 ] \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v0.9.0.tar.gz" "$WORK"; then
  pass "downgrade allowed with flag"
else
  fail "downgrade allowed with flag"
fi

run_case plain.rb v1.0.0 "$OLDSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && grep -q "already at v1.0.0" <<<"$OUT" \
  && diff -q "$WORK" "$fixtures/plain.rb" >/dev/null; then
  pass "same tag+sha is no-op"
else
  fail "same tag+sha is no-op"
fi

# url mismatches caller repo → assert loud fail (exit 1), and the formula is left
# BYTE-IDENTICAL. Without the diff this case is vacuous: it reports ok just as
# happily when the rewrite stage is entirely dead, because "URL missing" is also
# what a script that mutates nothing at all prints.
run_case mismatched-url.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 1 ] \
  && grep -q "tarball URL missing" <<<"$OUT" \
  && diff -q "$WORK" "$fixtures/mismatched-url.rb" >/dev/null; then
  pass "url mismatch loud-fails, formula untouched"
else
  fail "url mismatch loud-fails, formula untouched"
fi

# An app's first release: the tap holds no formula yet. The error must name the
# formula and say to add it by hand, and nothing may be created at the path.
WORK="$(mktemp -u "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
run_on v1.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 1 ] && [ ! -e "$WORK" ] \
  && grep -q "::error::The tap holds no Formula/facet.rb" <<<"$OUT" \
  && grep -q "open a pull request to the tap that adds Formula/facet.rb" <<<"$OUT"; then
  pass "a formula missing from the tap fails and says to add the first one by hand"
else
  fail "a formula missing from the tap fails and says to add the first one by hand"
fi

# Two consecutive bumps across the double-digit boundary, on ONE file — the real
# release loop, where each bump reads the formula the previous one wrote. Both
# hops are live today (the fleet is at v0.11.x), and each pins a different thing
# that every other fixture is blind to, because they all sit at single digits:
#
#   v1.9.0 → v1.10.0   is FORWARD, yet lexicographically "v1.10.0" < "v1.9.0" —
#                      a plain `sort` refuses a legitimate release here.
#   v1.10.0 → v1.11.0  requires the url pattern to still MATCH a double-digit
#                      component. Narrow it to `v[0-9][.][0-9][.][0-9]` and every
#                      other case in this table still passes.
run_case double-digit-minor.rb v1.10.0 "$NEWSHA" akira-toriyama/facet facet false
first_rc=$RC
run_on v1.11.0 "$OLDSHA" akira-toriyama/facet facet false
if [ "$first_rc" -eq 0 ] && [ "$RC" -eq 0 ] \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v1.11.0.tar.gz" "$WORK" \
  && grep -q "sha256 \"$OLDSHA\"" "$WORK"; then
  pass "v1.9.0 → v1.10.0 → v1.11.0 chains across the double-digit boundary"
else
  fail "v1.9.0 → v1.10.0 → v1.11.0 chains across the double-digit boundary"
fi

# A resource vendored from THE SAME repo. with-resource.rb is protected by the
# repo-qualified pattern; here that qualification matches BOTH urls, so only the
# first-match scoping keeps the resource pinned — the one arm no other fixture
# exercises.
run_case with-own-resource.rb v2.0.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 0 ] \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v2.0.0.tar.gz" "$WORK" \
  && grep -q "github.com/akira-toriyama/facet/archive/refs/tags/v0.5.0.tar.gz" "$WORK" \
  && grep -q "sha256 \"3333333333333333333333333333333333333333333333333333333333333333\"" "$WORK" \
  && grep -q "sha256 \"$NEWSHA\"" "$WORK"; then
  pass "same-repo resource url+sha untouched"
else
  fail "same-repo resource url+sha untouched"
fi

# The backward-move refusal must name the SOURCE url's version. With two
# same-repo urls in the file, dropping the `head -1` that picks the first one
# makes `cur` a two-line string, which this exact-message assertion catches and a
# bare "Refusing to move" grep does not.
run_case with-own-resource.rb v0.9.0 "$NEWSHA" akira-toriyama/facet facet false
if [ "$RC" -eq 1 ] \
  && grep -q "Refusing to move facet BACKWARD (v1.0.0 → v0.9.0)" <<<"$OUT"; then
  pass "refusal names the source version, not the resource's"
else
  fail "refusal names the source version, not the resource's"
fi

# --- The copy: SOURCE_PATH set (t-nxgf) ---------------------------------------
# Each case builds its own tarballs in the shape GitHub serves (one top directory,
# <repo>-<tag without its v>) into a fresh STUB_DIR. The tag's tarball goes to the
# script as SOURCE_TARBALL; any other release is fetched through curl, which a
# stub first in PATH answers from the same directory, logging every url, so a
# case can assert what was downloaded and that nothing was.
ZEROSHA="0000000000000000000000000000000000000000000000000000000000000000"
SRC_PATH="packaging/homebrew/facet.rb"
FETCH_V1="https://github.com/akira-toriyama/facet/archive/refs/tags/v1.0.0.tar.gz"
A='bin.install "facet"'
B='bin.install "facet", "facet-helper"' # a release changes the body
C='bin.install "facet" # edited in the tap'
stub_bin="$(mktemp -d "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_bin"' EXIT
cat >"$stub_bin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "$url" >>"$STUB_DIR/curl.log"
tag="${url##*/}"; tag="${tag%.tar.gz}"
[ -f "$STUB_DIR/$tag.tgz" ] || exit 22 # curl -f's exit on an HTTP error
cp "$STUB_DIR/$tag.tgz" "$out"
STUB
chmod +x "$stub_bin/curl"

# formula <url tag> <sha> <install line> [<line after sha256>]
formula() {
  printf '%s\n' 'class Facet < Formula' \
    '  homepage "https://github.com/akira-toriyama/facet"' \
    "  url \"https://github.com/akira-toriyama/facet/archive/refs/tags/$1.tar.gz\"" \
    "  sha256 \"$2\""
  [ -z "${4:-}" ] || printf '%s\n' "$4"
  printf '%s\n' '  license "MIT"' '' '  def install' "    $3" '  end' 'end'
}
# tarball <tag> [<file to put at SRC_PATH>] — writes $STUB_DIR/<tag>.tgz
tarball() {
  local tree top
  tree="$(mktemp -d "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
  top="facet-${1#v}"
  mkdir -p "$tree/$top/packaging/homebrew"
  echo "facet" >"$tree/$top/README.md"
  [ -z "${2:-}" ] || cp "$2" "$tree/$top/$SRC_PATH"
  tar -czf "$STUB_DIR/$1.tgz" -C "$tree" "$top"
  rm -rf "$tree"
}
# src_case — a fresh STUB_DIR and an empty WORK; the case writes both.
src_case() {
  STUB_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
  : >"$STUB_DIR/curl.log"; WORK="$STUB_DIR/tap.rb"
  export STUB_DIR
}
# release <tag> <url tag> <sha> <install line> [<line after sha256>] — the tag's
# tarball holding a source
release() {
  formula "$2" "$3" "$4" "${5:-}" >"$STUB_DIR/src.rb"; tarball "$1" "$STUB_DIR/src.rb"
}
# tap <formula args…> — writes WORK, and a copy to compare against for "untouched"
tap() {
  formula "$@" >"$WORK"; cp "$WORK" "$STUB_DIR/before.rb"
}
# run_src <tag> <allow_downgrade> <discard> — SOURCE_TARBALL is $STUB_DIR/<tag>.tgz
run_src() {
  OUT="$(PATH="$stub_bin:$PATH" TAG="$1" NEW_SHA="$NEWSHA" \
         REPO=akira-toriyama/facet FORMULA=facet ALLOW_DOWNGRADE="$2" \
         DISCARD_TAP_EDITS="$3" SOURCE_PATH="$SRC_PATH" \
         SOURCE_TARBALL="$STUB_DIR/$1.tgz" bash "$script" "$WORK" 2>&1)"; RC=$?
}
untouched() { cmp -s "$WORK" "$STUB_DIR/before.rb"; }
became() { formula "$@" >"$STUB_DIR/want.rb"; cmp -s "$WORK" "$STUB_DIR/want.rb"; }
fetched() { [ "$(cat "$STUB_DIR/curl.log")" = "$1" ]; }
src_pass() { pass "$1"; rm -rf "$STUB_DIR"; }
src_fail() { fail "$1"; rm -rf "$STUB_DIR"; }

src_case; tap v2.0.0 "$NEWSHA" "$A"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && untouched && fetched "" \
  && grep -q "already matches" <<<"$OUT"; then
  src_pass "copy: the tap already holds the tag's copy — no-op"
else
  src_fail "copy: the tap already holds the tag's copy — no-op"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && became v2.0.0 "$NEWSHA" "$A" && fetched ""; then
  src_pass "copy: a release that leaves the body alone moves url+sha, fetching nothing"
else
  src_fail "copy: a release that leaves the body alone moves url+sha, fetching nothing"
fi

# The base release's placeholder (v3.0.0, wand's today) differs from the tag's
# (v0.0.0): a placeholder's value must never read as an edit.
src_case; tap v1.0.0 "$OLDSHA" "$A"
formula v3.0.0 "$ZEROSHA" "$A" >"$STUB_DIR/base.rb"; tarball v1.0.0 "$STUB_DIR/base.rb"
release v2.0.0 v0.0.0 "$ZEROSHA" "$B"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && became v2.0.0 "$NEWSHA" "$B" && fetched "$FETCH_V1"; then
  src_pass "copy: a body change reaches a tap that carries no edits of its own"
else
  src_fail "copy: a body change reaches a tap that carries no edits of its own"
fi

# The release rewrites the very line the tap edited: a conflict in the merge.
src_case; tap v1.0.0 "$OLDSHA" "$C"
formula v0.0.0 "$ZEROSHA" "$A" >"$STUB_DIR/base.rb"; tarball v1.0.0 "$STUB_DIR/base.rb"
release v2.0.0 v0.0.0 "$ZEROSHA" "$B"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "$FETCH_V1" \
  && grep -qF "+    $C" <<<"$OUT" \
  && grep -q "at or next to edits made in the tap" <<<"$OUT"; then
  src_pass "copy: an edit made in the tap is refused and shown, formula untouched"
else
  src_fail "copy: an edit made in the tap is refused and shown, formula untouched"
fi

# The refusal's own advice, followed: the edit moved into the source, in a
# release that also changes another line. The tap still points at v1.0.0, whose
# source lacks the edit, so comparing with v1.0.0 alone would refuse forever.
DEP='  depends_on macos: :tahoe'
src_case; tap v1.0.0 "$OLDSHA" "$C"
formula v0.0.0 "$ZEROSHA" "$A" >"$STUB_DIR/base.rb"; tarball v1.0.0 "$STUB_DIR/base.rb"
release v2.0.1 v0.0.0 "$ZEROSHA" "$C" "$DEP"
run_src v2.0.1 false false
if [ "$RC" -eq 0 ] && became v2.0.1 "$NEWSHA" "$C" "$DEP" && fetched "$FETCH_V1"; then
  src_pass "copy: an edit moved into the source clears the refusal, other changes and all"
else
  src_fail "copy: an edit moved into the source clears the refusal, other changes and all"
fi

# The edit moved into the source, and the line right above it reworded in the
# same release: the merge conflicts, so the copy is refused although it holds
# the edit. The refusal must say that it cannot tell, and name the way through.
src_case; tap v1.0.0 "$OLDSHA" "$C"
formula v0.0.0 "$ZEROSHA" "$A" >"$STUB_DIR/base.rb"; tarball v1.0.0 "$STUB_DIR/base.rb"
formula v0.0.0 "$ZEROSHA" "$C" | sed 's/^  def install$/  def install # reworded/' >"$STUB_DIR/src.rb"
tarball v2.0.0 "$STUB_DIR/src.rb"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched \
  && grep -q "at or next to edits made in the tap" <<<"$OUT" \
  && grep -qF "+  def install # reworded" <<<"$OUT" \
  && grep -q "If the copy holds every edit above, re-run with discard-tap-edits: true" <<<"$OUT"; then
  src_pass "copy: an edit moved into the source next to another change is refused as a conflict"
else
  src_fail "copy: an edit moved into the source next to another change is refused as a conflict"
fi

# A release that changes another line and not the edited one merges without a
# conflict, yet the merge adds the edit back: the copy lacks it.
src_case; tap v1.0.0 "$OLDSHA" "$C"
formula v0.0.0 "$ZEROSHA" "$A" >"$STUB_DIR/base.rb"; tarball v1.0.0 "$STUB_DIR/base.rb"
release v2.0.0 v0.0.0 "$ZEROSHA" "$A" "$DEP"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && grep -qF "+    $C" <<<"$OUT" \
  && grep -q "the copy would drop edits made in the tap" <<<"$OUT" \
  && grep -q "discard-tap-edits: true to drop them" <<<"$OUT"; then
  src_pass "copy: a release that changes other lines but lacks the edit is refused"
else
  src_fail "copy: a release that changes other lines but lacks the edit is refused"
fi

src_case; tap v1.0.0 "$OLDSHA" "$C"; release v2.0.0 v0.0.0 "$ZEROSHA" "$B"
run_src v2.0.0 false true
if [ "$RC" -eq 0 ] && became v2.0.0 "$NEWSHA" "$B" && fetched ""; then
  src_pass "copy: discard-tap-edits overwrites the edit without fetching the base"
else
  src_fail "copy: discard-tap-edits overwrites the edit without fetching the base"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A"; tarball v1.0.0
release v2.0.0 v0.0.0 "$ZEROSHA" "$B"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "$FETCH_V1" \
  && grep -q "holds no file $SRC_PATH at v1.0.0" <<<"$OUT" \
  && grep -qF "+    $B" <<<"$OUT"; then
  src_pass "copy: a base release without the file (the first copy) is refused"
else
  src_fail "copy: a base release without the file (the first copy) is refused"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A"; tarball v2.0.0
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched \
  && grep -q "holds no file $SRC_PATH at v2.0.0" <<<"$OUT"; then
  src_pass "copy: a tag without the file fails, formula untouched"
else
  src_fail "copy: a tag without the file fails, formula untouched"
fi

# An app's first release: the source is there, the tap's formula is not.
# discard-tap-edits must not turn the copy into the one that creates it.
for discard in false true; do
  src_case; release v1.0.0 v0.0.0 "$ZEROSHA" "$A"
  run_src v1.0.0 false "$discard"
  if [ "$RC" -eq 1 ] && [ ! -e "$WORK" ] && fetched "" \
    && grep -q "::error::The tap holds no Formula/facet.rb" <<<"$OUT" \
    && grep -q "open a pull request to the tap that adds Formula/facet.rb" <<<"$OUT"; then
    src_pass "copy: a formula missing from the tap fails (discard-tap-edits=$discard)"
  else
    src_fail "copy: a formula missing from the tap fails (discard-tap-edits=$discard)"
  fi
done

src_case; tap v1.0.0 "$OLDSHA" "$A"; release v0.9.0 v0.0.0 "$ZEROSHA" "$B"
run_src v0.9.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "" \
  && grep -q "Refusing to move facet BACKWARD (v1.0.0 → v0.9.0)" <<<"$OUT"; then
  src_pass "copy: a backward move is refused before anything is compared"
else
  src_fail "copy: a backward move is refused before anything is compared"
fi

# The same backward move with the body left alone: the strip comparison alone
# would write it, so only a refusal that runs first keeps the tap where it is.
src_case; tap v1.0.0 "$OLDSHA" "$A"; release v0.9.0 v0.0.0 "$ZEROSHA" "$A"
run_src v0.9.0 false false
if [ "$RC" -eq 1 ] && untouched \
  && grep -q "Refusing to move facet BACKWARD (v1.0.0 → v0.9.0)" <<<"$OUT"; then
  src_pass "copy: a backward move of an unchanged body is refused"
else
  src_fail "copy: a backward move of an unchanged body is refused"
fi

# The tap already points at TAG, so the base is the tag's own copy: comparing
# with it must not download anything.
src_case; tap v2.0.0 "$NEWSHA" "$C"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "" \
  && grep -qF "+    $C" <<<"$OUT"; then
  src_pass "copy: same tag, an edit in the tap is refused against the tag's own copy"
else
  src_fail "copy: same tag, an edit in the tap is refused against the tag's own copy"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A"
formula v0.0.0 "$ZEROSHA" "$A" | sed 's#akira-toriyama/facet/archive#akira-toriyama/OTHER/archive#' >"$STUB_DIR/src.rb"
tarball v2.0.0 "$STUB_DIR/src.rb"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched \
  && grep -q "tarball URL missing in $SRC_PATH at v2.0.0" <<<"$OUT"; then
  src_pass "copy: a source whose url names another repo fails the assert, formula untouched"
else
  src_fail "copy: a source whose url names another repo fails the assert, formula untouched"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A" "  revision 1"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && became v2.0.0 "$NEWSHA" "$A" && fetched ""; then
  src_pass "copy: a revision the tap added is dropped on a new tag"
else
  src_fail "copy: a revision the tap added is dropped on a new tag"
fi

src_case; tap v2.0.0 "$NEWSHA" "$A" "  revision 1"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && untouched && fetched "" \
  && grep -q "already at v2.0.0" <<<"$OUT"; then
  src_pass "copy: a revision the tap added at the same tag is kept (no-op)"
else
  src_fail "copy: a revision the tap added at the same tag is kept (no-op)"
fi

# Same tag, same body, another sha256 (GitHub served a re-cut tarball): the url
# alone already names the tag, so only the sha half of the no-op test sees it.
src_case; tap v2.0.0 "$OLDSHA" "$A"; release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 0 ] && became v2.0.0 "$NEWSHA" "$A" && fetched ""; then
  src_pass "copy: same tag with another sha256 writes the new sha256"
else
  src_fail "copy: same tag with another sha256 writes the new sha256"
fi

src_case; tap v1.0.0 "$OLDSHA" "$A"; release v2.0.0 v0.0.0 "$ZEROSHA" "$B"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "$FETCH_V1" \
  && grep -q "cannot download akira-toriyama/facet v1.0.0" <<<"$OUT" \
  && grep -qF "+    $B" <<<"$OUT" \
  && grep -q "re-run with discard-tap-edits: true" <<<"$OUT"; then
  src_pass "copy: a failed download of the base fails, formula untouched"
else
  src_fail "copy: a failed download of the base fails, formula untouched"
fi

# A header that shows the placeholders quotes both lines. Only the formula's own
# url and sha256 statements may take the new values; filling the comment would
# leave the real lines at their placeholders, and the asserts would still pass.
hdr() {
  printf '%s\n' "# Placeholders that update-tap fills:" \
    "#   url \"https://github.com/akira-toriyama/facet/archive/refs/tags/v0.0.0.tar.gz\"" \
    "#   sha256 \"$ZEROSHA\""
}
src_case; { hdr; formula v1.0.0 "$OLDSHA" "$A"; } >"$WORK"; cp "$WORK" "$STUB_DIR/before.rb"
{ hdr; formula v0.0.0 "$ZEROSHA" "$A"; } >"$STUB_DIR/src.rb"; tarball v2.0.0 "$STUB_DIR/src.rb"
run_src v2.0.0 false false
{ hdr; formula v2.0.0 "$NEWSHA" "$A"; } >"$STUB_DIR/want.rb"
if [ "$RC" -eq 0 ] && cmp -s "$WORK" "$STUB_DIR/want.rb" && fetched ""; then
  src_pass "copy: a comment that quotes the url and sha256 lines is left alone"
else
  src_fail "copy: a comment that quotes the url and sha256 lines is left alone"
fi

src_case
formula v1.0.0 "$OLDSHA" "$A" | sed 's#akira-toriyama/facet/archive#akira-toriyama/OTHER/archive#' >"$WORK"
cp "$WORK" "$STUB_DIR/before.rb"
release v2.0.0 v0.0.0 "$ZEROSHA" "$A"
run_src v2.0.0 false false
if [ "$RC" -eq 1 ] && untouched && fetched "" \
  && grep -q "names no akira-toriyama/facet release tarball" <<<"$OUT"; then
  src_pass "copy: a tap formula that points at no release of the repo is refused"
else
  src_fail "copy: a tap formula that points at no release of the repo is refused"
fi

# A variable left unset must fail. This bites under macOS /bin/bash 3.2 only
# (posix-portability): there a set -u stop after the script's EXIT trap exists
# exits 0, so without the check at the script's head this backward move, which
# meets ALLOW_DOWNGRADE first in the refusal, reports success.
WORK="$(mktemp "${TMPDIR:-/tmp}/bump-formula-test.XXXXXX")" || exit 1
cp "$fixtures/plain.rb" "$WORK"
OUT="$(unset ALLOW_DOWNGRADE; TAG=v0.9.0 NEW_SHA="$NEWSHA" REPO=akira-toriyama/facet \
       FORMULA=facet bash "$script" "$WORK" 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && diff -q "$WORK" "$fixtures/plain.rb" >/dev/null; then
  pass "an unset ALLOW_DOWNGRADE fails, formula untouched"
else
  fail "an unset ALLOW_DOWNGRADE fails, formula untouched"
fi

[ "$fails" -eq 0 ] || { echo "$fails bump-formula case(s) failed"; exit 1; }
echo "all bump-formula cases passed"
