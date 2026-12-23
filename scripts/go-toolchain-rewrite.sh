#!/usr/bin/env bash
# Move the `toolchain` line of ONE go.mod to a target Go patch release.
# Reads the file on stdin, writes the rewritten file on stdout.
#
#   go-toolchain-rewrite.sh go1.N.P < go.mod > rewritten.mod
#   go-toolchain-rewrite.sh --read  < go.mod          # what the line says now
#
# --read prints one line and changes nothing: the version the toolchain line
# carries (`go1.26.11`), or `no-toolchain` when the file has no such line. The
# caller uses it to sort a repo before it knows a target — a go.mod without the
# line is out of scope, not a finding — and to pick the target: the newest
# patch of the minor --read answered.
#
# Exit codes are a machine API, the same contract as glyph-pin-rewrite.sh — the
# caller branches on the integer, never on truthiness:
#
#   0  stdout is the file with its toolchain line at <want>. Byte-identical to
#      the input when nothing needed moving — the caller compares and skips.
#      Nothing needs moving when the file has no toolchain line, when the line
#      is already at <want>, and when the `go` line already requires <want> or
#      newer (see THE GO LINE). With --read: stdout is the one-line answer.
#   2  usage.
#   3  REFUSED, and this is a bug in THIS script: the rewrite changed a line
#      other than the toolchain line, changed the line count, or left the line
#      off <want>. Nothing is written. A caller must fail loudly, not skip.
#      The same code when mktemp cannot make a file.
#   4  REFUSED, and this is the FILE's state: its toolchain line is not one a
#      mechanical rewrite may move (see THE ONE SHAPE), or it sits on another
#      minor than <want>, or it is already newer than <want>. Nothing is
#      written. A caller warns and leaves the file to a person.
#
# WHY A REWRITER EXISTS AT ALL. Dependabot's gomod updater never moves the
# toolchain line (it parses `require` only; dependabot-core#13520 asks for it
# and is open), and Go's standard-library advisories raise no Dependabot alert.
# So a stdlib vulnerability reddens `govulncheck` on every repo whose toolchain
# line names the affected patch, and where that check is required it stops
# every pull request until a person raises one line (measured 2026-11-30 on
# prq, 2026-12-11 on glyph, cifail and prq; t-ernq). This script is the machine
# half of that one-line edit.
#
# WHY NOT `go get toolchain@patch`. It needs a Go toolchain and a clone, and
# the hub's writers work through the API on single files. On the three go.mod
# files the fleet has (cifail, glyph, prq) a rewrite of the one line is
# byte-identical to what `go get toolchain@patch` writes, and go.sum does not
# move (measured 2026-12-13; t-ernq).
#
# THE ONE SHAPE. The line is accepted only as `go mod tidy` writes it:
#
#   toolchain go1.N.P
#   toolchain go1.N.P // a trailing comment, kept as it is
#
# at the start of a line, one space, a release version. Everything else that
# is a toolchain line is exit 4, because each is a state `go` itself treats
# differently and none is safe to guess at:
#   - two toolchain lines, or the block form `toolchain (` — go rejects both;
#   - an indented line — go accepts it and removes the indent on its next write;
#   - `toolchain default` — an explicit "follow the go line";
#   - a custom suffix (`go1.26.11-custom`) or a prerelease (`go1.27rc1`) —
#     someone chose that toolchain on purpose.
# What counts as a toolchain line at all is one test (`toolchain` as the first
# word of a line, after optional blanks), used by both modes: one reader, so
# --read and the rewrite cannot disagree about which files are in scope.
#
# THE TARGET stays on the line's own minor. <want> on another minor is exit 4:
# crossing a minor is a decision, and only patches are handed to a machine. A
# line already newer than <want> is exit 4 too — this script never lowers.
#
# THE GO LINE. When the `go` line already names <want> or newer, the file is
# returned unchanged: that module is built with at least <want> whatever its
# toolchain line says. (`go get` would drop the toolchain line there; removing
# a line is left to a person or to `go mod tidy`.) A `go` line without a patch
# (`go 1.26`) orders below every patch of that minor, as it does for go. A
# toolchain line beside a `go` line this script cannot read is exit 4.
#
# AND THE CHECK THAT MAKES "ONE LINE" ENFORCED RATHER THAN INTENDED. After
# rewriting, the result is (a) compared line by line against the input — a
# differing line other than the toolchain line, or a change in line count, is
# exit 3 — and (b) read back through the same reader, which must now answer
# <want>. Both are pinned by mutation in tests/go-toolchain-rewrite.test.sh.
set -uo pipefail

usage() {
  echo "usage: $0 go1.N.P < go.mod > rewritten.mod" >&2
  echo "       $0 --read  < go.mod" >&2
  [ -z "${1:-}" ] || echo "  $1" >&2
  exit 2
}

# A release version and nothing else: no prerelease, no suffix, no leading zero
# (bash arithmetic reads one as octal).
ver_re='^go1\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
line_re='^toolchain go1\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)( //.*)?$'
goline_re='^go 1\.(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*))?( //.*)?$'

[ "$#" -eq 1 ] || usage
mode="write"; want="$1"; want_minor=0; want_patch=0
if [ "$want" = "--read" ]; then
  mode="read"
elif [[ "$want" =~ $ver_re ]]; then
  want_minor="${BASH_REMATCH[1]}"; want_patch="${BASH_REMATCH[2]}"
else
  usage "got '$want' — the target must be a Go release, go1.N.P: not a prerelease, not a minor alone, not empty."
fi

tmp="$(mktemp "${TMPDIR:-/tmp}/go-toolchain-rewrite.XXXXXX")" || exit 3
out="$(mktemp "${TMPDIR:-/tmp}/go-toolchain-rewrite.XXXXXX")" || exit 3
trap 'rm -f "$tmp" "$out" "$out.trim"' EXIT
cat > "$tmp"

# The one reader. Sets tc_count, and for exactly one well-formed line tc_line
# (its number), tc_minor and tc_patch. Answers 0 for "no line" and for "one
# well-formed line"; 4, with the reason on stderr, for every other state.
tc_count=0; tc_line=0; tc_minor=0; tc_patch=0
read_toolchain() { # <file>
  local found text
  found="$(awk '/^[ \t]*toolchain([ \t(]|$)/ { print NR "\t" $0 }' "$1")"
  tc_count="$(printf '%s' "$found" | grep -c . || true)"
  [ "$tc_count" -ne 0 ] || return 0
  if [ "$tc_count" -gt 1 ]; then
    echo "$0: refusing — $tc_count toolchain lines (go.mod allows one):" >&2
    printf '%s\n' "$found" | sed 's/^\([0-9]*\)	/  line \1: /' >&2
    return 4
  fi
  tc_line="${found%%	*}"; text="${found#*	}"
  if [[ "$text" =~ $line_re ]]; then
    tc_minor="${BASH_REMATCH[1]}"; tc_patch="${BASH_REMATCH[2]}"
    return 0
  fi
  echo "$0: refusing — the toolchain line is not 'toolchain go1.N.P' as go mod tidy writes it:" >&2
  echo "  line $tc_line: $text" >&2
  return 4
}

read_toolchain "$tmp" || exit 4

if [ "$mode" = read ]; then
  if [ "$tc_count" -eq 0 ]; then echo "no-toolchain"; else echo "go1.$tc_minor.$tc_patch"; fi
  exit 0
fi

# No toolchain line — most of the fleet's go.mod files. Out of scope.
if [ "$tc_count" -eq 0 ]; then cat "$tmp"; exit 0; fi

from="go1.$tc_minor.$tc_patch"
if [ "$tc_minor" -ne "$want_minor" ]; then
  echo "$0: refusing — the toolchain line is on another minor than the target ($from, target $want); this script moves patches only" >&2
  exit 4
fi
if [ "$tc_patch" -gt "$want_patch" ]; then
  echo "$0: refusing — the toolchain line is already newer than the target ($from, target $want); this script never lowers" >&2
  exit 4
fi
if [ "$tc_patch" -eq "$want_patch" ]; then cat "$tmp"; exit 0; fi

# The go line: already at the target or past it means nothing to move.
go_found="$(awk '/^go([ \t]|$)/ { print $0 }' "$tmp")"
go_count="$(printf '%s' "$go_found" | grep -c . || true)"
if [ "$go_count" -ne 1 ] || ! [[ "$go_found" =~ $goline_re ]]; then
  echo "$0: refusing — cannot read the go line beside the toolchain line, so cannot tell whether it already requires $want:" >&2
  if [ -n "$go_found" ]; then printf '%s\n' "$go_found" | sed 's/^/  /' >&2; else echo "  (no go line)" >&2; fi
  exit 4
fi
go_minor="${BASH_REMATCH[1]}"; go_patch="${BASH_REMATCH[3]}"
if [ "$go_minor" -gt "$want_minor" ] ||
   { [ "$go_minor" -eq "$want_minor" ] && [ -n "$go_patch" ] && [ "$go_patch" -ge "$want_patch" ]; }; then
  cat "$tmp"; exit 0
fi

# The rewrite: the version on that one line, and nothing after it.
awk -v n="$tc_line" -v want="$want" '
NR == n { sub(/^toolchain go1\.[0-9]+\.[0-9]+/, "toolchain " want) }
{ print }
' "$tmp" > "$out"

# awk terminates its last line whether or not the input did. A file that ships
# without a trailing newline must come back without one, or "unchanged" stops
# being byte-exact for the lines this script did not touch.
if [ -s "$tmp" ] && [ "$(tail -c 1 "$tmp" | wc -l | tr -d ' ')" -eq 0 ]; then
  head -c "$(( $(wc -c < "$out") - 1 ))" "$out" > "$out.trim" && mv "$out.trim" "$out"
fi

# (a) Nothing but that line moved, and the file is the same length.
stray="$(awk -v n="$tc_line" '
NR == FNR { old[FNR] = $0; oldn = FNR; next }
          { new[FNR] = $0; newn = FNR }
END {
  if (oldn != newn) { print "line count changed: " oldn " -> " newn; exit }
  for (i = 1; i <= oldn; i++)
    if (old[i] != new[i] && i != n) print "line " i " changed but is not the toolchain line"
}
' "$tmp" "$out")"
if [ -n "$stray" ]; then
  echo "$0: refusing — the rewrite touched something that is not the toolchain line:" >&2
  printf '%s\n' "$stray" | sed 's/^/  /' >&2
  exit 3
fi

# (b) The same reader, over the result. A substitution that quietly matched
# nothing leaves the file unchanged and would otherwise be reported as a clean
# rewrite — the caller would compare, find no change, and call the repo level.
if ! read_toolchain "$out" 2>/dev/null || [ "$tc_count" -ne 1 ] ||
   [ "go1.$tc_minor.$tc_patch" != "$want" ]; then
  echo "$0: refusing — after rewriting, the toolchain line is still not $want" >&2
  exit 3
fi

cat "$out"
