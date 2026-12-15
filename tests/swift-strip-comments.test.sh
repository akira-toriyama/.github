#!/usr/bin/env bash
# Table-test scripts/swift-strip-comments.awk — the comment stripper both
# Swift scanners read through (platform-floor-scan.sh, and check 2 of
# repo-policy-check.sh). When it goes wrong it does not fail: it drops code,
# and a scanner that sees less reads exactly like a repo with nothing to
# report. So every case compares the WHOLE output, line for line.
#
# The cases that matter most are the two that blinded the copies this file
# replaced (t-003k): a `/*` inside a string and a `/*` inside a `//` comment,
# each of which used to open a block comment that ran to the end of the file.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
prog="$root/scripts/swift-strip-comments.awk"
fails=0

[ -f "$prog" ] || { echo "FAIL - $prog is missing"; exit 1; }

# run_case <name> <expected> <<'SWIFT' … — feeds stdin, compares full output.
# In <expected> a `·` stands for a space at the end of a line, so that no
# editor can trim what a case asserts. A failure shows both sides the same
# way, with `|` for a newline.
show() { printf '%s' "$1" | sed 's/ $/·/' | tr '\n' '|'; }
run_case() {
  local name="$1" want="${2//·/ }" got
  got="$(awk -f "$prog"; echo x)"; got="${got%x}"; got="${got%$'\n'}"
  if [ "$got" = "$want" ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name"
    echo "       want: $(show "$want")"
    echo "       got:  $(show "$got")"
    fails=$((fails + 1))
  fi
}

run_case "code with no comment is unchanged" \
'let a = 1
func f() { g(a) }' <<'SWIFT'
let a = 1
func f() { g(a) }
SWIFT

run_case "a line comment is removed, the code before it stays" \
'let a = 1·

let b = 2' <<'SWIFT'
let a = 1 // one
// a whole line
let b = 2
SWIFT

run_case "a block comment becomes one space; a multi-line one keeps the line count" \
'let a =   1

  let b = 2' <<'SWIFT'
let a = /* inline */ 1
/* opens
   still inside */ let b = 2
SWIFT

run_case "block comments nest, as Swift's do" \
'  let a = 1' <<'SWIFT'
/* outer /* inner */ still outer */ let a = 1
SWIFT

# t-003k D1, the string case: the glob is text.
run_case "a /* inside a string opens nothing" \
'let p = "/opt/homebrew/Cellar/chord/*/"
if #available(macOS 14, *) { f() }' <<'SWIFT'
let p = "/opt/homebrew/Cellar/chord/*/"
if #available(macOS 14, *) { f() }
SWIFT

# t-003k D1, the comment case.
run_case "a /* inside a line comment opens nothing" \
'
if #available(macOS 14, *) { f() }' <<'SWIFT'
// paths like ~/.config/*/settings
if #available(macOS 14, *) { f() }
SWIFT

run_case "a // inside a string is text: a URL survives, its trailing comment does not" \
'.package(url: "https://github.com/akira-toriyama/sill.git",·' <<'SWIFT'
.package(url: "https://github.com/akira-toriyama/sill.git", // shared theming
SWIFT

run_case "a // inside a block comment does not eat the block's end" \
'  let a = 1' <<'SWIFT'
/* see http://example.com // not a line comment */ let a = 1
SWIFT

run_case "an escaped quote does not end the string" \
'let s = "a \" // still text /* too"·
let t = 2' <<'SWIFT'
let s = "a \" // still text /* too" // gone
let t = 2
SWIFT

run_case "an escaped backslash before the closing quote ends the string" \
'let s = "a\\"·' <<'SWIFT'
let s = "a\\" // gone
SWIFT

run_case "a raw string: a backslash escapes nothing, a lone quote does not close it" \
'let s = #"a\"/*"#·
let t = ##"x"#/*"##·' <<'SWIFT'
let s = #"a\"/*"# // gone
let t = ##"x"#/*"## // gone
SWIFT

run_case "a multi-line string is text on every line, and ends at its closing quotes" \
'let s = """
  // not a comment /* nor this
  """·
let a = 1·' <<'SWIFT'
let s = """
  // not a comment /* nor this
  """ // gone
let a = 1 // gone
SWIFT

run_case "a raw multi-line string ends only at quotes followed by its hashes" \
'let s = #"""
  """ // still text
  """#·
let a = 1' <<'SWIFT'
let s = #"""
  """ // still text
  """# // gone
let a = 1
SWIFT

# Found on the fleet's own sources (swift-toml-edit's MultilineStringTilerTests):
# three quotes that do not end the line open no multi-line string.
run_case "a raw string whose text is three quotes is a single-line string" \
'f(#"""""#·
let a = 1·' <<'SWIFT'
f(#"""""# // """
let a = 1 // gone
SWIFT

run_case "an unterminated string ends with its line and swallows nothing after it" \
'let s = "oops /*
let a = 1·' <<'SWIFT'
let s = "oops /*
let a = 1 // gone
SWIFT

run_case "a # that opens no string is code" \
'if #available(macOS 14, *) { }
#if DEBUG
let c = #colorLiteral(red: 1, green: 0, blue: 0, alpha: 1)·' <<'SWIFT'
if #available(macOS 14, *) { }
#if DEBUG
let c = #colorLiteral(red: 1, green: 0, blue: 0, alpha: 1) // gone
SWIFT

run_case "an empty string, and two strings on one line" \
'f("", "a//b", "c/*d")·' <<'SWIFT'
f("", "a//b", "c/*d") // gone
SWIFT

run_case "/*/ opens a block and does not close it" \
'let a = 1·
  let b = 2' <<'SWIFT'
let a = 1 /*/ still inside
*/ let b = 2
SWIFT

# The documented limit: an interpolation's inner quotes end and reopen the
# string, so the state after the literal is still right.
run_case "an interpolation with a string argument leaves the state right" \
'let s = "a \(f("b")) c"·
let a = 1' <<'SWIFT'
let s = "a \(f("b")) c" // gone
let a = 1
SWIFT

[ "$fails" -eq 0 ] || { echo "$fails swift-strip-comments case(s) failed"; exit 1; }
echo "all swift-strip-comments cases passed"
