#!/usr/bin/env bash
# Table-test actions/go-deadcode/go-deadcode.sh, the gate that go-ci.yml runs for a
# caller with `deadcode: true`. Every case is a throwaway module, and the REAL script
# judges it with the deadcode that its go.mod pins; self-test.yml invokes this. Needs
# go and jq.
#
# The exit-code contract under test: 0 pass, 1 a finding, 2 the gate could not judge.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/go-deadcode/go-deadcode.sh"
allow=.github/deadcode-allow.txt
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# The composite runs the script directly, so a missing exec bit is a "Permission
# denied" that the cases below, run through `bash`, cannot see.
if [ -x "$script" ]; then
  echo "ok   - the script is executable"
else
  echo "FAIL - the script is not executable, and the composite runs it directly"
  fails=$((fails + 1))
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/go-deadcode-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

n=0
dir=""

put() { # put <path>: write stdin to a file of the module
  mkdir -p "$dir/$(dirname "$1")"
  cat >"$dir/$1"
}

# module starts a case. Its binary reaches Live and Counter.Add of package lib, and
# nothing in lib is dead.
module() {
  n=$((n + 1))
  dir="$work/$n"
  put go.mod <<'GO'
module example.invalid/dead

go 1.21
GO
  put main.go <<'GO'
package main

import "example.invalid/dead/lib"

func main() {
	var c lib.Counter
	c.Add(lib.Live())
	println(c.N)
}
GO
  put lib/lib.go <<'GO'
package lib

type Counter struct{ N int }

func (c *Counter) Add(n int) { c.N += n }

func Live() int { return 1 }
GO
}

# dead adds a function that only a test calls, on line 3 of lib/dead.go.
dead() {
  put lib/dead.go <<'GO'
package lib

func Dead() int { return 2 }
GO
  put lib/dead_test.go <<'GO'
package lib

import "testing"

func TestDead(t *testing.T) {
	if Dead() != 2 {
		t.Fatal("not 2")
	}
}
GO
}

judge() {
  OUT="$(cd "$dir" && bash "$script" 2>&1)"
  RC=$?
}

# expect <rc> <number of ::error lines> <name> [<fixed string> ...]
expect() {
  local want="$1" errors="$2" name="$3" ok=1 got text
  shift 3
  [ "$RC" -eq "$want" ] || ok=0
  got="$(grep -c '^::error ' <<<"$OUT")"
  [ "$got" -eq "$errors" ] || ok=0
  for text in "$@"; do
    grep -qF -- "$text" <<<"$OUT" || { ok=0; echo "       not in the output: $text"; }
  done
  if [ "$ok" -eq 1 ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (rc=$RC, want $want; $got error line(s), want $errors)"
    # Indented, so the runner takes no quoted ::error for one of this job's own.
    printf '%s\n' "$OUT" | sed 's/^/       /'
    fails=$((fails + 1))
  fi
}

# What is dead

module
judge
expect 0 0 "a module without a dead function passes" \
  "judged from example.invalid/dead" "0 dead function(s), 0 line(s) in $allow"

module; dead
judge
expect 1 1 "a function that only a test calls is a finding on its line, with the three ways out" \
  "::error file=lib/dead.go,line=3,title=go-deadcode::no binary reaches Dead (lib/dead.go:3):" \
  "Delete it, move it to a _test.go file, or add \`lib/dead.go Dead  # <reason>\` to $allow."

module
put lib/dead.go <<'GO'
package lib

func (c *Counter) Reset() { c.N = 0 }

func outer() { inner() }

func inner() {}
GO
judge
expect 1 3 "a method is named with its type, and a function that only dead code calls is dead too" \
  "no binary reaches Counter.Reset (" "no binary reaches outer (" "no binary reaches inner ("

# A helper package for tests is reached by no binary as a whole. Judging it would
# report every function in it.
module
put internal/fixture/fixture.go <<'GO'
package fixture

func Value() int { return 1 }
GO
put lib/lib_test.go <<'GO'
package lib

import (
	"testing"

	"example.invalid/dead/internal/fixture"
)

func TestLive(t *testing.T) {
	if Live() != fixture.Value() {
		t.Fatal("not equal")
	}
}
GO
judge
expect 0 0 "a package that only tests import is not judged" "0 dead function(s)"

module; dead
put cmd/second/main.go <<'GO'
package main

import "example.invalid/dead/lib"

func main() { println(lib.Dead()) }
GO
judge
expect 0 0 "a function that one of two binaries reaches is alive" \
  "judged from example.invalid/dead example.invalid/dead/cmd/second"

module; dead
put lib/dead_darwin.go <<'GO'
package lib

func init() { println(Dead()) }
GO
judge
expect 1 1 "the platform is Linux on every host, so a function that only a darwin file calls is a finding" \
  "no binary reaches Dead ("

# The list of functions that stay

module; dead
put "$allow" <<'TXT'
# A comment line, and a blank one:

lib/dead.go   Dead # three packages' tests call it
TXT
judge
expect 0 0 "a listed function passes" "1 dead function(s), 1 line(s) in $allow"

module; dead
put lib/dead.go <<'GO'
package lib

func Dead() int { return 2 }

func Other() {}
GO
put "$allow" <<'TXT'
lib/dead.go Dead  # three packages' tests call it
TXT
judge
expect 1 1 "a listed function does not excuse another one in its file" "no binary reaches Other ("

module
put "$allow" <<'TXT'
# header
lib/lib.go Live  # was dead once
TXT
judge
expect 1 1 "a line whose function a binary reaches is a finding on that line" \
  "::error file=$allow,line=2,title=go-deadcode::line 2 of $allow lists \`lib/lib.go Live\`, which is not dead:"

module
put "$allow" <<'TXT'
lib/gone.go Gone  # was dead once
TXT
judge
expect 1 1 "a line whose function is gone is a finding" "\`lib/gone.go Gone\`, which is not dead:"

module; dead
put lib/moved.go <<'GO'
package lib

func Moved() {}
GO
put "$allow" <<'TXT'
lib/dead.go Dead  # three packages' tests call it
lib/dead.go Moved  # it was in dead.go
TXT
judge
expect 1 2 "a dead function that moved to another file needs its line moved" \
  "\`lib/dead.go Moved\`, which is not dead:" "no binary reaches Moved ("

module; dead
put "$allow" <<'TXT'
lib/dead.go Dead
TXT
judge
expect 1 1 "a line without a reason is a finding, and the function is not reported a second time" \
  "line 1 of $allow, \`lib/dead.go Dead\`, is not a whole entry. Write \`<file> <function>  # <reason>\`."

module; dead
put "$allow" <<'TXT'
lib/dead.go Dead  #
Dead  # no file
TXT
judge
expect 1 2 "a line with an empty reason or without a file is a finding" \
  "line=1,title=go-deadcode::line 1 of $allow, \`lib/dead.go Dead\`, is not a whole entry" \
  "line=2,title=go-deadcode::line 2 of $allow, \`Dead\`, is not a whole entry"

# What cannot be judged. A pass here would look like a module without dead code.

module
rm "$dir/main.go"
judge
expect 2 1 "a module without a main package is refused" "this module has no main package"

module
put lib/broken.go <<'GO'
package lib

func Broken() int { return "no" }
GO
judge
expect 2 1 "a module that does not compile is refused" "deadcode failed"

module
rm "$dir/go.mod"
judge
expect 2 1 "a directory without a module is refused" "go list failed"

echo
if [ "$fails" -eq 0 ]; then
  echo "all cases passed"
else
  echo "$fails case(s) failed"
  exit 1
fi
