#!/usr/bin/env bash
# Table-test scripts/go-toolchain-rewrite.sh — the writer that moves ONE line
# of a go.mod, the toolchain line, to a newer Go patch release.
#
# Every case is one go.mod in and the EXACT bytes out, or the exact exit code
# for a state it must refuse. Runs the REAL script; self-test.yml invokes this.
# Needs bash + awk only.
#
# The shapes come from what `go` itself does with each one, measured on
# 2026-12-13 with `go mod edit -json` and `go get toolchain@patch` (t-ernq):
# go keeps a trailing comment, rejects two toolchain lines and the block form,
# strips an indent, drops the line when the go line reaches it, and resolves
# `default`, a prerelease and a custom suffix each in its own way. The rewriter
# moves the one shape `go mod tidy` writes and refuses the rest, so every
# refusal here is a shape where a mechanical edit would be a guess.
#
# Two properties are checked on every passing case without being written per
# case:
#
#   IDEMPOTENCE — rewriting the output again must produce the same bytes. A
#     rewriter that is not idempotent re-opens the same pull request forever.
#   ONE READER — --read over the output must answer the target (or
#     `no-toolchain` where the input had no line): the caller sorts repos with
#     --read and must never see a file the rewrite calls level as off.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/go-toolchain-rewrite.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

WANT=go1.26.12

fail_() {
  echo "FAIL - $1"
  shift
  for line in "$@"; do printf '       %s\n' "$line"; done
  fails=$((fails + 1))
}

# diff_ <a> <b> — the first lines in which the two texts differ. They go through
# files: Claude Code's Bash sandbox does not let diff open a pipe, so
# `diff <(…) <(…)` has nothing to show there.
diff_() {
  local dir
  dir="$(mktemp -d "${TMPDIR:-/tmp}/go-toolchain-rewrite-test.XXXXXX")" || exit 1
  printf '%s\n' "$1" >"$dir/a"
  printf '%s\n' "$2" >"$dir/b"
  diff "$dir/a" "$dir/b" | head -10
  rm -rf "$dir"
}

# case_ <name> <go.mod-in> <go.mod-out-expected> [read-back-expected]
case_() {
  local name="$1" in_="$2" want="$3" back="${4:-$WANT}" got rc again rc2 seen
  got="$(printf '%s\n' "$in_" | bash "$script" "$WANT" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    fail_ "$name" "expected rc=0, got rc=$rc" "$(printf '%s' "$got" | sed 's/^/  /')"
    return
  fi
  if [ "$got" != "$want" ]; then
    fail_ "$name" "want:" "$(printf '%s' "$want" | sed 's/^/  /')" \
      "got:" "$(printf '%s' "$got" | sed 's/^/  /')"
    return
  fi
  again="$(printf '%s\n' "$got" | bash "$script" "$WANT" 2>&1)"; rc2=$?
  if [ "$rc2" -ne 0 ] || [ "$again" != "$got" ]; then
    fail_ "$name (idempotence)" "a second rewrite changed the file (rc=$rc2)" \
      "$(diff_ "$got" "$again")"
    return
  fi
  seen="$(printf '%s\n' "$got" | bash "$script" --read 2>&1)"
  if [ "$seen" != "$back" ]; then
    fail_ "$name (one reader)" "--read over the output answered '$seen', not '$back'"
    return
  fi
  echo "ok   - $name"
}

# same_ <name> <go.mod> <read-back> — the file must come back byte for byte.
same_() { case_ "$1" "$2" "$2" "$3"; }

# refuse_ <name> <go.mod> <expected-rc> <expected-stderr-substring> [arg]
# The refusal must write NOTHING on stdout: a caller that redirected stdout
# into the file it is about to land must not find half a go.mod there.
refuse_() {
  local name="$1" in_="$2" want_rc="$3" needle="$4" arg="${5-$WANT}" out err rc
  err="$(mktemp "${TMPDIR:-/tmp}/go-toolchain-rewrite-test.XXXXXX")" || exit 1
  out="$(printf '%s\n' "$in_" | bash "$script" "$arg" 2>"$err")"; rc=$?
  if [ "$rc" -ne "$want_rc" ]; then
    fail_ "$name" "expected rc=$want_rc, got rc=$rc" "stderr: $(head -3 "$err")"
  elif [ -n "$out" ]; then
    fail_ "$name" "a refusal wrote to stdout:" "$(printf '%s' "$out" | head -3)"
  elif ! grep -q -- "$needle" "$err"; then
    fail_ "$name" "stderr does not say '$needle':" "$(head -3 "$err")"
  else
    echo "ok   - $name"
  fi
  rm -f "$err"
}

# read_ <name> <go.mod> <expected-stdout>
read_() {
  local name="$1" in_="$2" want="$3" got rc
  got="$(printf '%s\n' "$in_" | bash "$script" --read 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] && [ "$got" = "$want" ]; then
    echo "ok   - $name"
  else
    fail_ "$name" "expected rc=0 and '$want', got rc=$rc and '$got'"
  fi
}

# ---- the shape the fleet has: cifail's and prq's go.mod on 2026-12-13 --------

case_ "the toolchain line moves to the target, and nothing else does" \
"module github.com/akira-toriyama/cifail

go 1.26.0

toolchain go1.26.11

require (
	github.com/spf13/cobra v1.10.2
	golang.org/x/term v0.48.0
)

require golang.org/x/sys v0.50.0 // indirect" \
"module github.com/akira-toriyama/cifail

go 1.26.0

toolchain go1.26.12

require (
	github.com/spf13/cobra v1.10.2
	golang.org/x/term v0.48.0
)

require golang.org/x/sys v0.50.0 // indirect"

case_ "a trailing comment on the line is kept as it is (go keeps it too)" \
"module x

go 1.26.0

toolchain go1.26.11 // pinned: GO-2026-7049 is fixed in .12" \
"module x

go 1.26.0

toolchain go1.26.12 // pinned: GO-2026-7049 is fixed in .12"

case_ "a version elsewhere in the file that looks the same is not touched" \
"module x

go 1.26.0

// toolchain go1.26.11 was the last one tested on the old runner
toolchain go1.26.11

require example.com/toolchain v1.26.11 // go1.26.11" \
"module x

go 1.26.0

// toolchain go1.26.11 was the last one tested on the old runner
toolchain go1.26.12

require example.com/toolchain v1.26.11 // go1.26.11"

case_ "a go line without a patch orders below every patch of its minor" \
"module x

go 1.26

toolchain go1.26.0" \
"module x

go 1.26

toolchain go1.26.12"

case_ "a go line on an older patch than the line moves the line (go does the same)" \
"module x

go 1.26.11

toolchain go1.26.11" \
"module x

go 1.26.11

toolchain go1.26.12"

# ---- nothing to move: the file comes back byte for byte ---------------------

same_ "no toolchain line is out of scope: the file comes back as it is" \
"module x

go 1.26.0

require golang.org/x/sys v0.50.0" no-toolchain

same_ "a line already at the target comes back as it is" \
"module x

go 1.26.0

toolchain go1.26.12" go1.26.12

# go itself REMOVES the toolchain line here; removing a line is not this
# script's edit, and the module is already built with the target.
same_ "a go line already at the target leaves the older toolchain line alone" \
"module x

go 1.26.12

toolchain go1.26.11" go1.26.11

same_ "a go line past the target leaves the older toolchain line alone" \
"module x

go 1.26.13

toolchain go1.26.11" go1.26.11

same_ "an empty file comes back empty" "" no-toolchain

# ---- the minor is never crossed, and a line is never lowered ----------------

refuse_ "a line on a newer minor than the target is refused (exit 4)" \
"module x

go 1.27.0

toolchain go1.27.5" 4 "another minor"

refuse_ "a line on an older (end-of-life) minor than the target is refused (exit 4)" \
"module x

go 1.24.0

toolchain go1.24.3" 4 "another minor"

# The caller picks the target from --read's minor, so the EOL minor's own
# newest patch is a target like any other.
if out="$(printf 'module x\n\ngo 1.24.0\n\ntoolchain go1.24.3\n' | bash "$script" go1.24.13 2>&1)" &&
   [ "$out" = "$(printf 'module x\n\ngo 1.24.0\n\ntoolchain go1.24.13')" ]; then
  echo "ok   - an end-of-life minor moves to the newest patch of that same minor"
else
  fail_ "an end-of-life minor moves to the newest patch of that same minor" "$out"
fi

refuse_ "a line already newer than the target is refused, never lowered (exit 4)" \
"module x

go 1.26.0

toolchain go1.26.13" 4 "never lowers"

# ---- the shapes that are not the one shape: exit 4, nothing written ---------

refuse_ "two toolchain lines are refused (go rejects the file)" \
"module x

go 1.26.0

toolchain go1.26.11
toolchain go1.26.10" 4 "2 toolchain lines"

refuse_ "the block form is refused (go rejects the file)" \
"module x

go 1.26.0

toolchain (
	go1.26.11
)" 4 "not 'toolchain go1.N.P'"

refuse_ "an indented line is refused (go would strip the indent)" \
"module x

go 1.26.0

	toolchain go1.26.11" 4 "not 'toolchain go1.N.P'"

refuse_ "toolchain default is refused (an explicit 'follow the go line')" \
"module x

go 1.26.0

toolchain default" 4 "not 'toolchain go1.N.P'"

refuse_ "a custom suffix is refused (someone chose that toolchain)" \
"module x

go 1.26.0

toolchain go1.26.11-custom" 4 "not 'toolchain go1.N.P'"

refuse_ "a prerelease is refused" \
"module x

go 1.27

toolchain go1.27rc1" 4 "not 'toolchain go1.N.P'"

refuse_ "two spaces after the keyword are not the one shape" \
"module x

go 1.26.0

toolchain  go1.26.11" 4 "not 'toolchain go1.N.P'"

refuse_ "a leading zero in the version is not a release version" \
"module x

go 1.26.0

toolchain go1.26.011" 4 "not 'toolchain go1.N.P'"

refuse_ "a CRLF file is refused, not half-converted" \
"$(printf 'module x\r\n\r\ngo 1.26.0\r\n\r\ntoolchain go1.26.11\r')" 4 "not 'toolchain go1.N.P'"

refuse_ "a go line this script cannot read beside a line that must move is refused" \
"module x

go 1.26rc1

toolchain go1.26.11" 4 "cannot read the go line"

refuse_ "a missing go line beside a line that must move is refused" \
"module x

toolchain go1.26.11" 4 "no go line"

# ---- --read: what the caller sorts repos by --------------------------------

read_ "--read answers the version on the line" \
"module x

go 1.26.0

toolchain go1.26.11 // why" go1.26.11

read_ "--read answers no-toolchain for a go.mod without the line" \
"module x

go 1.26.0" no-toolchain

read_ "--read does not count a commented-out line or a module named toolchain" \
"module x

go 1.26.0

// toolchain go1.26.11
require example.com/toolchain v1.0.0" no-toolchain

refuse_ "--read refuses the same shapes the rewrite refuses: two lines" \
"module x

go 1.26.0

toolchain go1.26.11
toolchain go1.26.11" 4 "2 toolchain lines" --read

refuse_ "--read refuses the same shapes the rewrite refuses: default" \
"module x

go 1.26.0

toolchain default" 4 "not 'toolchain go1.N.P'" --read

# ---- usage ------------------------------------------------------------------

for bad in "" go1.26 1.26.12 v1.26.12 go1.27rc1 go1.26.12-custom go1.026.12 go2.0.0 "go1.26.12 "; do
  refuse_ "a target that is not go1.N.P is usage (exit 2): '$bad'" "module x" 2 "usage:" "$bad"
done
out="$(printf 'module x\n' | bash "$script" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 2 ] && [ -z "$out" ]; then echo "ok   - no argument is usage (exit 2)"
else fail_ "no argument is usage (exit 2)" "rc=$rc"; fi
out="$(printf 'module x\n' | bash "$script" "$WANT" extra 2>/dev/null)"; rc=$?
if [ "$rc" -eq 2 ] && [ -z "$out" ]; then echo "ok   - a second argument is usage (exit 2)"
else fail_ "a second argument is usage (exit 2)" "rc=$rc"; fi

# ---- bytes ------------------------------------------------------------------

# A file that ships without a trailing newline must come back without one. awk
# terminates its last line either way, so this is a real byte difference.
nonl_in="$(mktemp "${TMPDIR:-/tmp}/go-toolchain-rewrite-test.XXXXXX")" || exit 1
nonl_out="$(mktemp "${TMPDIR:-/tmp}/go-toolchain-rewrite-test.XXXXXX")" || exit 1
printf 'module x\n\ngo 1.26.0\n\ntoolchain go1.26.11' > "$nonl_in"
printf 'module x\n\ngo 1.26.0\n\ntoolchain go1.26.12' > "$nonl_in.want"
if bash "$script" "$WANT" < "$nonl_in" > "$nonl_out" 2>/dev/null && cmp -s "$nonl_in.want" "$nonl_out"; then
  echo "ok   - a file with no trailing newline keeps not having one"
else
  fail_ "a file with no trailing newline keeps not having one" \
    "in:  $(wc -c < "$nonl_in") bytes, out: $(wc -c < "$nonl_out") bytes" "$(cat "$nonl_out")"
fi
# …and one that ends with a newline keeps exactly one (the $(…) cases above
# cannot see trailing newlines at all).
printf 'module x\n\ngo 1.26.0\n\ntoolchain go1.26.11\n' > "$nonl_in"
printf 'module x\n\ngo 1.26.0\n\ntoolchain go1.26.12\n' > "$nonl_in.want"
if bash "$script" "$WANT" < "$nonl_in" > "$nonl_out" 2>/dev/null && cmp -s "$nonl_in.want" "$nonl_out"; then
  echo "ok   - a file ending in a newline comes back with exactly that newline"
else
  fail_ "a file ending in a newline comes back with exactly that newline" \
    "in:  $(wc -c < "$nonl_in") bytes, out: $(wc -c < "$nonl_out") bytes"
fi
rm -f "$nonl_in" "$nonl_in.want" "$nonl_out"

# ---- the two runtime guards, pinned by MUTATION ------------------------------
#
# Everything above proves the rewriter is right on inputs it handles correctly.
# Neither of its own refusals — (a) "only that line moved", (b) the read-back —
# can be reached that way: they fire only when the substitution itself is
# wrong. So break the script on purpose, in a copy, and require the refusal
# (the glyph-pin-rewrite.test.sh pattern).
mutant_() { # <name> <sed-expression> <expected-rc> <go.mod>
  local name="$1" expr="$2" want_rc="$3" in_="$4" dir rc out
  dir="$(mktemp -d "${TMPDIR:-/tmp}/go-toolchain-rewrite-test.XXXXXX")" || exit 1
  if ! sed "$expr" "$script" > "$dir/go-toolchain-rewrite.sh"; then
    fail_ "$name" "sed failed to build the mutant"
    rm -rf "$dir"; return
  fi
  # A mutation that no longer applies is NOT a pass: the guard would be unproven.
  if cmp -s "$dir/go-toolchain-rewrite.sh" "$script"; then
    fail_ "$name" "the mutation changed nothing — re-derive it against the current script" \
      "sed: $expr"
    rm -rf "$dir"; return
  fi
  out="$(printf '%s\n' "$in_" | bash "$dir/go-toolchain-rewrite.sh" "$WANT" 2>/dev/null)"; rc=$?
  if [ "$rc" -eq "$want_rc" ] && [ -z "$out" ]; then
    echo "ok   - $name"
  else
    fail_ "$name" "the broken rewriter exited $rc (want $want_rc) and wrote ${#out} byte(s) — the guard did not fire"
  fi
  rm -rf "$dir"
}

MUT_MOD="module x

go 1.26.0

toolchain go1.26.11

require example.com/y v1.26.11 // built with go1.26.11"

# (b) the read-back. Make the substitution match nothing: the file comes back
# byte-identical, the line check is satisfied (nothing moved!), and without the
# read-back the caller is told the rewrite succeeded, compares, finds no
# change, and calls a repo on a vulnerable toolchain level.
mutant_ "a rewrite that silently matches nothing is caught, not reported clean" \
  's|sub(/^toolchain go1|sub(/^TOOLCHAIN go1|' 3 "$MUT_MOD"

# (a) confinement. Drop the "that line only" condition and loosen the anchor:
# the version in the require line's comment moves too.
mutant_ "a rewrite that escapes the toolchain line is caught before anything is written" \
  's|^NR == n { sub(/^toolchain go1\\\.\[0-9\]+\\\.\[0-9\]+/, "toolchain " want) }|{ sub(/go1\\.[0-9]+\\.[0-9]+/, want) }|' 3 "$MUT_MOD"

# (a) again, the other half: a rewrite that drops a line.
mutant_ "a rewrite that changes the line count is caught" \
  's|^{ print }$|NR != 2 { print }|' 3 "$MUT_MOD"

[ "$fails" -eq 0 ] || { echo "$fails go-toolchain-rewrite case(s) failed"; exit 1; }
echo "all go-toolchain-rewrite cases passed"
