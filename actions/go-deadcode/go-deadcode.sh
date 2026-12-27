#!/usr/bin/env bash
# Fail on a function that no binary of the module reaches: only tests call it, or
# nothing does. golangci-lint's `unused` misses most of these: it skips exported functions
# and counts a test as a use. docs/go-deadcode.md has the reasoning and what the gate misses.
#
# Run from the root of the module. deadcode gets the main packages by name, so it reads
# only what they import, directly or not. With `./...` it would also read a package
# that only tests import, and report every function in it.
#
# .github/deadcode-allow.txt keeps a function that has to stay, one per line:
#
#   internal/clock/clock.go SetClock  # the tests of three packages set the clock
#
# The first two fields are the file and the name as a finding prints them (a method
# is Type.Method). The reason is required. A line whose function is not dead fails
# the gate too, so the list cannot outlive what it excuses.
#
# Exit codes: 0 pass, 1 a finding, 2 the gate could not judge.
set -euo pipefail

allow=.github/deadcode-allow.txt
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/go-deadcode.XXXXXX")"
trap 'rm -rf "$work"' EXIT

cannot_judge() {
  echo "::error title=go-deadcode::$1"
  exit 2
}

# go.mod beside this script pins deadcode, and Dependabot moves it. x/tools needs a
# newer Go than some callers have, and setup-go exports GOTOOLCHAIN=local, so this
# one command may fetch a toolchain. Everything below runs the caller's own go.
GOTOOLCHAIN=auto GOBIN="$work" go -C "$here" install golang.org/x/tools/cmd/deadcode \
  || cannot_judge "could not build deadcode from actions/go-deadcode/go.mod (the log says why)."

# deadcode reads the files of one platform. Naming it gives a run on a Mac the
# verdict that CI gives.
export GOOS=linux

go list -f '{{if eq .Name "main"}}{{.ImportPath}}{{end}}' ./... >"$work/list" \
  || cannot_judge "go list failed (the log says why)."
mains=()
while IFS= read -r main; do
  if [ -n "$main" ]; then mains+=("$main"); fi
done <"$work/list"
[ "${#mains[@]}" -gt 0 ] \
  || cannot_judge "this module has no main package, so no function can be judged. Take \`deadcode: true\` out of the go-ci caller."

"$work/deadcode" -json "${mains[@]}" >"$work/report.json" \
  || cannot_judge "deadcode failed (the log says why)."

# One line per dead function: file, name, line number. deadcode prints null when it
# has nothing to report.
jq -r '(. // [])[].Funcs[] | [.Position.File, .Name, .Position.Line] | @tsv' \
  "$work/report.json" >"$work/dead" \
  || cannot_judge "deadcode's report has a shape that this gate does not know."

if [ -f "$allow" ]; then cp "$allow" "$work/allow"; else : >"$work/allow"; fi

echo "go-deadcode: judged from ${mains[*]}"
awk -v allow="$allow" '
  # The job log leaves out the file and the line of an annotation, so each text
  # names them too.
  function finding(path, at, text) {
    printf "::error file=%s,line=%s,title=go-deadcode::%s\n", path, at, text
    bad = 1
  }
  FILENAME == ARGV[1] { # dead: tab-separated, because a file name can hold a space
    split($0, f, "\t")
    key = f[1] " " f[2]
    if (!(key in line)) order[++dead] = key
    file[key] = f[1]; name[key] = f[2]; line[key] = f[3]
    next
  }
  {
    entry = $0; reason = ""
    hash = index($0, "#")
    if (hash) { entry = substr($0, 1, hash - 1); reason = substr($0, hash + 1) }
    gsub(/^[ \t\r]+|[ \t\r]+$/, "", entry); gsub(/[ \t\r]/, "", reason)
    if (entry == "") next
    entries++
    at = match(entry, /[^ \t]+$/)
    key = substr(entry, 1, at - 1); sub(/[ \t]+$/, "", key)
    key = key " " substr(entry, at)
    allowed[key] = 1
    if (at == 1 || reason == "")
      finding(allow, FNR, "line " FNR " of " allow ", `" entry "`, is not a whole entry. Write `<file> <function>  # <reason>`.")
    else if (!(key in line))
      finding(allow, FNR, "line " FNR " of " allow " lists `" key "`, which is not dead: a binary reaches it, or that file does not declare it. Remove the line.")
  }
  END {
    for (i = 1; i <= dead; i++) {
      key = order[i]
      if (!(key in allowed))
        finding(file[key], line[key], "no binary reaches " name[key] " (" file[key] ":" line[key] "): at most tests and other dead functions call it. Delete it, move it to a _test.go file, or add `" key "  # <reason>` to " allow ".")
    }
    printf "go-deadcode: %d dead function(s), %d line(s) in %s\n", dead, entries, allow
    exit bad
  }
' "$work/dead" "$work/allow"
