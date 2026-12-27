#!/usr/bin/env bash
# Table-test actions/go-bite/go-bite.sh. Every case builds a throwaway Go repo with
# `git init`, commits a "before" state, commits a "after" state on a branch, and
# asserts the verdict the gate reaches. Runs the REAL script (drift-free);
# self-test.yml invokes this. Needs git and go; portable to macOS and ubuntu.
#
# The exit-code contract under test: 0 the tests bite (or the gate stood down),
# 1 the tests pin nothing, 2 usage/environment error.
#
# Before you push a change here, add a case that fails on the old go-bite.sh, or put
# a `Bite-exempt: <reason>` trailer on EVERY commit: see go-bite-self in self-test.yml.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/go-bite/go-bite.sh"
fails=0

[ -x "$script" ] || [ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# Tests run without -race: the fixtures are trivial and a race build needs a C
# toolchain that this table has no reason to require.
export TEST_ARGS="-count=1"

# harness

# repo_new creates a git repo whose "before" commit holds a package with one
# always-passing test, and leaves $REPO/$BEFORE set.
repo_new() {
  REPO="$(mktemp -d "${TMPDIR:-/tmp}/go-bite-test.XXXXXX")" || exit 1
  git -C "$REPO" init --quiet -b main
  git -C "$REPO" config user.email bite@example.invalid
  git -C "$REPO" config user.name bite
  git -C "$REPO" config commit.gpgsign false
  mkdir -p "$REPO/pkg"
  cat >"$REPO/go.mod" <<'EOF'
module example.invalid/bite

go 1.21
EOF
  cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + name
}
EOF
  cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

func TestGreetExisting(t *testing.T) {
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}
EOF
  commit "before"
  BEFORE="$(git -C "$REPO" rev-parse HEAD)"
}

commit() {
  git -C "$REPO" add -A
  git -C "$REPO" commit --quiet --allow-empty -m "$1" >/dev/null
}

# run_gate commits the working tree as the head state and runs the gate over it.
# Sets OUT (stdout+stderr) and RC.
run_gate() {
  commit "${1:-after}"
  HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
  OUT="$(cd "$REPO" && BASE_SHA="$BEFORE" HEAD_SHA="$HEAD_SHA" bash "$script" 2>&1)"
  RC=$?
}

# expect <rc> <name> [<grep-pattern> ...]
expect() {
  want="$1"; name="$2"; shift 2
  ok=1
  [ "$RC" -eq "$want" ] || ok=0
  for pat in "$@"; do
    grep -q -- "$pat" <<<"$OUT" || ok=0
  done
  if [ "$ok" -eq 1 ]; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (rc=$RC, want $want)"
    printf '%s\n' "$OUT" | sed 's/^/       /'
    fails=$((fails + 1))
  fi
  rm -rf "$REPO"
}

# cases

# A new test that passes against the old source pins nothing. This is the whole
# point of the gate: the fix is real, but the test would have been green without it.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Shout is the fix.
func Shout(name string) string { return "HI " + name }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetVacuous(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 1 "a new test that passes on the old source fails the gate, and a pushed branch needs no force-push" \
  'passes against' 'TestGreetVacuous' \
  '^::error::.*trailer to every commit\. If commits without the trailer are already pushed, do not force-push: make them again with the trailer on a new branch, and open a new pull request from it\.$'

# The same shape, but the test asserts the fixed behaviour: it fails on the old
# source, so the pull request has shown what it claims.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetFixed(t *testing.T) {
	if Greet("a") != "hello a" {
		t.Fatalf("got %q", Greet("a"))
	}
}
EOF
run_gate
expect 0 "a new test that fails on the old source passes the gate" \
  'bites' 'fails without the change'

# A test for a brand-new API cannot compile against the old source. That is the
# same evidence a failing assertion gives, so it counts as a bite.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Farewell is new.
func Farewell(name string) string { return "bye " + name }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestFarewell(t *testing.T) {
	if Farewell("a") != "bye a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test for a new API counts as a bite (it cannot build without it)" \
  'does not build without the change'

# That compile error is printed on a runner where setup-go has registered a problem
# matcher (owner `go`), which reads a `file.go:line:col: message` line as a failure
# annotation on the pull request's diff — from a job that passed. The gate has to
# take the matcher off BEFORE the first line of pre-change output. Only the order is
# visible to a shell test; what the runner does with the command was read off a real
# run instead (glyph-livefire#143, cited beside the command in the script).
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Farewell is new.
func Farewell(name string) string { return "bye " + name }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestFarewell(t *testing.T) {
	if Farewell("a") != "bye a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
unmatch="$(printf '%s\n' "$OUT" | grep -n '^::remove-matcher owner=go::$' | sed -n '1p' | cut -d: -f1)"
trial="$(printf '%s\n' "$OUT" | grep -n '^::group::go test ' | sed -n '1p' | cut -d: -f1)"
if [ -z "$unmatch" ] || [ -z "$trial" ] || [ "$unmatch" -ge "$trial" ]; then RC=99; fi
expect 0 "the go problem matcher is removed before the pre-change tree is printed" \
  'pkg_test.go:[0-9]*:[0-9]*: undefined: Farewell'

# A test that deliberately pins current behaviour opts out — with a reason.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

// TestGreetKnownLimitation records what Greet does today.
//
// bite-exempt: pins current behaviour, not a fix
func TestGreetKnownLimitation(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 0 "a bite-exempt test is skipped, quoting its reason and nothing else" \
  'opted out — pins current behaviour, not a fix$'

# The opt-out costs an explanation, or it becomes a reflex.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

// bite-exempt:
func TestGreetUnexplained(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 2 "bite-exempt without a reason is an error" \
  'no reason'

# A case added to an existing table-driven test is a changed function, and the gate
# must notice: this is how most fixes in this fleet are pinned.
repo_new
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

func TestGreetTable(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"a", "hi a"},
	} {
		if got := Greet(c.in); got != c.want {
			t.Fatalf("Greet(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}
EOF
commit "table before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

import "strings"

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + strings.TrimSpace(name)
}
EOF
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

func TestGreetTable(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"a", "hi a"},
		{" a ", "hi a"},
	} {
		if got := Greet(c.in); got != c.want {
			t.Fatalf("Greet(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}
EOF
run_gate
expect 0 "a case added to an existing table-driven test is selected and bites" \
  'TestGreetTable' 'fails without the change'

# Rewording a comment inside a test must not put that test on trial — otherwise
# every typo fix in a test file needs an opt-out.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

func TestGreetExisting(t *testing.T) {
	// Greet must never return the empty string. (reworded)
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}
EOF
run_gate
expect 0 "a comment-only edit inside a test does not select it" \
  'beyond comments'

# A pull request that touches no shipping source claims nothing about behaviour,
# so there is nothing for the gate to prove.
repo_new
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetCoverage(t *testing.T) {
	if Greet("") != "hi " {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test-only pull request stands the gate down" \
  'claims nothing about behaviour'

# A pure refactor moves shipping source without changing behaviour, so no test can
# bite. The commit footer is the honest way through.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

func prefix() string { return "hi " }

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return prefix() + name
}
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestPrefix(t *testing.T) {
	if prefix() != "hi " {
		t.Fatal("wrong")
	}
}
EOF
git -C "$REPO" add -A
git -C "$REPO" commit --quiet -m "refactor

Bite-exempt: extracts a helper, behaviour unchanged"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(cd "$REPO" && BASE_SHA="$BEFORE" HEAD_SHA="$HEAD_SHA" bash "$script" 2>&1)"
RC=$?
expect 0 "a Bite-exempt trailer on every commit waives the gate" \
  'waived by a Bite-exempt trailer' 'behaviour unchanged'

# A trailer whose reason is still the placeholder waives nothing. The commit is pushed by
# the time the gate reads it, so the message says how to correct it without a force-push.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
git -C "$REPO" add -A
git -C "$REPO" commit --quiet -m "refactor

Bite-exempt: <reason>"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(cd "$REPO" && BASE_SHA="$BEFORE" HEAD_SHA="$HEAD_SHA" bash "$script" 2>&1)"
RC=$?
expect 2 "a Bite-exempt trailer that is still the placeholder is an error that says how to correct it" \
  'still the placeholder' 'do not force-push: make the commits again with the reason on a new branch'

# A golden file updated to the fixed output is half the assertion, so testdata has
# to travel back onto the old tree with the test. Without the fixture travelling,
# the old source and the OLD golden agree and the gate would call this vacuous.
repo_new
mkdir -p "$REPO/pkg/testdata"
printf 'hi a\n' >"$REPO/pkg/testdata/golden.txt"
commit "golden before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
printf 'hello a\n' >"$REPO/pkg/testdata/golden.txt"
cat >"$REPO/pkg/golden_test.go" <<'EOF'
package pkg

import (
	"os"
	"strings"
	"testing"
)

func TestGreetGolden(t *testing.T) {
	want, err := os.ReadFile("testdata/golden.txt")
	if err != nil {
		t.Fatal(err)
	}
	if Greet("a") != strings.TrimSpace(string(want)) {
		t.Fatalf("got %q, want %q", Greet("a"), string(want))
	}
}
EOF
run_gate
expect 0 "an updated golden file travels back with the test and bites" \
  'TestGreetGolden' 'fails without the change'

# An example WITH an output comment runs, so it can pin a fix like any test.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func ExampleGreet() {
	fmt.Println(Greet("a"))
	// Output: hello a
}
EOF
sed 's/^import "testing"$/import (\n\t"fmt"\n\t"testing"\n)/' "$REPO/pkg/pkg_test.go" >"$REPO/pkg/pkg_test.go.new"
mv "$REPO/pkg/pkg_test.go.new" "$REPO/pkg/pkg_test.go"
run_gate
expect 0 "an example with an output comment bites" \
  'ExampleGreet' 'fails without the change'

# An example WITHOUT an output comment is compiled but never run, so `go test`
# reports a vacuous PASS for it. Selecting it would read that PASS as "pins
# nothing" and fail an honest pull request.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func ExampleGreet_undocumented() {
	_ = Greet("a")
}
EOF
run_gate
expect 0 "an example with no output comment is not selected" \
  'no test function was added'

# A package can exit non-zero with every selected test PASSING — here a pre-existing
# TestMain that fails after m.Run. Reading the package's exit code as the verdict
# would credit a vacuous test with a bite it had no part in.
repo_new
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestMain(m *testing.M) {
	code := m.Run()
	if leaked {
		code = 1
	}
	os.Exit(code)
}
EOF
sed 's/^import "testing"$/import (\n\t"os"\n\t"testing"\n)/' "$REPO/pkg/pkg_test.go" >"$REPO/pkg/t" && mv "$REPO/pkg/t" "$REPO/pkg/pkg_test.go"
cat >>"$REPO/pkg/pkg.go" <<'EOF'

var leaked = true
EOF
commit "testmain before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
python3 - "$REPO/pkg/pkg.go" <<'PYEOF'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
p.write_text(p.read_text().replace("var leaked = true", "var leaked = false"))
PYEOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetVacuousBesideALeak(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 2 "a package failing outside the selected tests is not a bite" \
  'without any selected test failing'

# Carrying HEAD's go.mod back can stop the OLD SOURCE compiling — here by lowering
# the language version out from under a construct the old source uses. That build
# failure is an artefact of the gate, not evidence, and a vacuous test must not ride
# it to green.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + first([]string{name})
}

func first[T any](xs []T) T { return xs[0] }
EOF
commit "generics before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/go.mod" <<'EOF'
module example.invalid/bite

go 1.17
EOF
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + name
}
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetVacuousBesideALanguageDowngrade(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 2 "a pre-change tree that does not compile on its own is not a bite" \
  'does not compile on its own' 'trailer on every commit\. If commits .* do not force-push'

# A committed fuzz crasher IS the regression test, and it arrives with no `_test.go`
# change at all — the gate has to follow the seed to its target.
repo_new
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func FuzzGreet(f *testing.F) {
	f.Add("a")
	f.Fuzz(func(t *testing.T, name string) {
		if strings.HasSuffix(Greet(name), " ") {
			t.Fatalf("Greet(%q) = %q ends in a space", name, Greet(name))
		}
	})
}
EOF
sed 's/^import "testing"$/import (\n\t"strings"\n\t"testing"\n)/' "$REPO/pkg/pkg_test.go" >"$REPO/pkg/t" && mv "$REPO/pkg/t" "$REPO/pkg/pkg_test.go"
commit "fuzz before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	if name == "" {
		return "hi stranger"
	}
	return "hi " + name
}
EOF
mkdir -p "$REPO/pkg/testdata/fuzz/FuzzGreet"
cat >"$REPO/pkg/testdata/fuzz/FuzzGreet/crasher" <<'EOF'
go test fuzz v1
string("")
EOF
run_gate
expect 0 "a fuzz seed committed with a fix is followed to its target and bites" \
  'FuzzGreet' 'fails without the change'

# A changed line inside no test function — a package-level fixture table — is the
# cheapest way to slip a vacuous pull request past a span-based selection.
repo_new
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

var cases = []struct{ in, want string }{
	{"a", "hi a"},
}

func TestGreetAgainstTheTable(t *testing.T) {
	for _, c := range cases {
		if got := Greet(c.in); got != c.want {
			t.Fatalf("Greet(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}
EOF
commit "table fixture before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

import "strings"

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + strings.TrimSpace(name)
}
EOF
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg

import "testing"

var cases = []struct{ in, want string }{
	{"a", "hi a"},
	{" a ", "hi a"},
}

func TestGreetAgainstTheTable(t *testing.T) {
	for _, c := range cases {
		if got := Greet(c.in); got != c.want {
			t.Fatalf("Greet(%q) = %q, want %q", c.in, got, c.want)
		}
	}
}
EOF
run_gate
expect 0 "a case added to a package-level fixture table puts the suite on trial" \
  'whole test suite on trial' 'fails without the change'

# go reads `Test`, `Fuzz` or `Example` as the start of a test name only when no lowercase
# letter follows. A helper such as `Testdata` is therefore no test, and a change in it is a
# change outside every test function. A gate that goes by the prefix alone waits for a
# result that `Testdata` never gives, which is exit 2, and it takes `Exampletext` for an
# example that does not run, which judges nothing.
for helper in Testdata Fuzzinput Exampletext; do
  repo_new
  cat >"$REPO/pkg/helper_test.go" <<EOF
package pkg

import "testing"

func $helper() string { return "hi a" }

func TestGreetWithAHelper(t *testing.T) {
	if got := Greet("a"); got != $helper() {
		t.Fatalf("got %q, want %q", got, $helper())
	}
}
EOF
  commit "helper before"
  BEFORE="$(git -C "$REPO" rev-parse HEAD)"
  sed 's/"hi "/"hello "/' "$REPO/pkg/pkg.go" >"$REPO/pkg/pkg.go.new"
  mv "$REPO/pkg/pkg.go.new" "$REPO/pkg/pkg.go"
  sed 's/"hi a"/"hello a"/' "$REPO/pkg/helper_test.go" >"$REPO/pkg/helper_test.go.new"
  mv "$REPO/pkg/helper_test.go.new" "$REPO/pkg/helper_test.go"
  run_gate
  expect 0 "a changed helper named $helper is no test, so it puts the suite on trial" \
    'whole test suite on trial' 'TestGreetWithAHelper — bites — fails without the change'
done

# The trailer waives the whole pull request, so every commit has to carry it — and
# it has to be a real trailer, not a line that happens to start a paragraph.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
git -C "$REPO" add -A
git -C "$REPO" commit --quiet -m "first

Bite-exempt: mechanical only"
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetVacuousInASecondCommit(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate "second commit with no trailer"
expect 1 "a trailer on only one commit does not waive the pull request" \
  'pin nothing'

# A `Bite-exempt:` line buried in prose is not a trailer, and must not waive.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetVacuousBesideProse(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
git -C "$REPO" add -A
git -C "$REPO" commit --quiet -m "refactor

Bite-exempt: this line opens a paragraph rather than closing the message,
so it is prose and git does not read it as a trailer."
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
OUT="$(cd "$REPO" && BASE_SHA="$BEFORE" HEAD_SHA="$HEAD_SHA" bash "$script" 2>&1)"
RC=$?
expect 1 "a Bite-exempt line inside a paragraph is not a trailer" \
  'pin nothing'

# One biting test carries the pull request, and the vacuous one beside it is still
# named and warned about rather than hidden behind a package-level verdict.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
cat >>"$REPO/pkg/pkg_test.go" <<'EOF'

func TestGreetFixedHere(t *testing.T) {
	if Greet("a") != "hello a" {
		t.Fatalf("got %q", Greet("a"))
	}
}

func TestGreetVacuousHere(t *testing.T) {
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}
EOF
run_gate
expect 0 "a vacuous test beside a biting one is reported, not hidden" \
  'TestGreetFixedHere — bites' 'TestGreetVacuousHere — passes'

# A test that panics on the old source ends the test binary, and `go test` never
# starts the tests after it. They are run again without it, so each one still gets a
# verdict of its own: the vacuous one is named, and the fixed one bites
# (akira-toriyama/quern#28, where the gate said that the next test "never ran").
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello: " + name
}
EOF
cat >"$REPO/pkg/panic_test.go" <<'EOF'
package pkg

import (
	"strings"
	"testing"
)

func TestGreetPanicsFirst(t *testing.T) {
	if strings.Split(Greet("a"), ": ")[1] != "a" {
		t.Fatal("wrong")
	}
}

func TestGreetVacuousAfterAPanic(t *testing.T) {
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}

func TestGreetFixedAfterAPanic(t *testing.T) {
	if Greet("a") != "hello: a" {
		t.Fatalf("got %q", Greet("a"))
	}
}
EOF
run_gate
expect 0 "the tests after a panic are run again and judged one by one" \
  'TestGreetPanicsFirst — bites — fails without the change' \
  'TestGreetVacuousAfterAPanic — passes without the change' \
  'TestGreetFixedAfterAPanic — bites — fails without the change'

# A panic on a goroutine that the test started leaves no `--- FAIL:` line for the
# test. No other test finished in that process, so the panic is its own.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello: " + name
}
EOF
cat >"$REPO/pkg/panic_test.go" <<'EOF'
package pkg

import (
	"strings"
	"testing"
)

func TestGreetPanicsOnAGoroutine(t *testing.T) {
	got := make(chan string)
	go func() { got <- strings.Split(Greet("a"), ": ")[1] }()
	if <-got != "a" {
		t.Fatal("wrong")
	}
}

func TestGreetVacuousAfterAPanic(t *testing.T) {
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}
EOF
run_gate
expect 0 "a test that panics on another goroutine bites, and the next one is judged" \
  'TestGreetPanicsOnAGoroutine — bites — ends the test binary without the change' \
  'TestGreetVacuousAfterAPanic — passes without the change'

# When such a panic interrupts parallel tests, the output does not say whose it was. The
# verdict says that they were judged together, so it does not claim that each one bites.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello: " + name
}
EOF
cat >"$REPO/pkg/panic_test.go" <<'EOF'
package pkg

import (
	"strings"
	"testing"
	"time"
)

func TestGreetVacuousInParallel(t *testing.T) {
	t.Parallel()
	time.Sleep(2 * time.Second)
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}

func TestGreetPanicsInParallel(t *testing.T) {
	t.Parallel()
	got := make(chan string)
	go func() { got <- strings.Split(Greet("a"), ": ")[1] }()
	if <-got != "a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "parallel tests that a panic interrupts are judged collectively, and the verdict says so" \
  'TestGreetVacuousInParallel — bites — one of the tests in progress .*judged collectively' \
  'TestGreetPanicsInParallel — bites — one of the tests in progress .*judged collectively'

# The goroutine can also outlive the test that started it and panic while the next
# test runs. That next test must not be credited with a bite: on its own it passes.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >"$REPO/pkg/panic_test.go" <<'EOF'
package pkg

import (
	"testing"
	"time"
)

func TestGreetLeavesAGoroutine(t *testing.T) {
	go func() {
		time.Sleep(100 * time.Millisecond)
		panic("left behind")
	}()
}

func TestGreetVacuousBesideAGoroutine(t *testing.T) {
	time.Sleep(2 * time.Second)
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
grep -q 'ends the test binary' <<<"$OUT" && RC=99
expect 2 "a panic left behind by another test is not credited to the one it interrupts" \
  'without any selected test failing'

# A panic before the first test leaves nothing to run again. The gate stops, and it
# does not suggest a build constraint, which has nothing to do with it.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello: " + name
}
EOF
cat >"$REPO/pkg/panic_test.go" <<'EOF'
package pkg

import (
	"strings"
	"testing"
)

var greeted = strings.Split(Greet("a"), ": ")[1]

func TestGreetAfterAnInitPanic(t *testing.T) {
	if greeted != "a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
grep -q 'build constraint' <<<"$OUT" && RC=99
expect 2 "a panic before the first test is an error that does not blame a build constraint" \
  'ended without a result for TestGreetAfterAnInitPanic'

# A test that hangs ends the test binary at `-timeout`, like a panic. Only the test that
# is running at that moment hangs. One that ended before it, one that waits in t.Parallel()
# and one that had not started pin nothing here, and the table has to say so. The hanging
# test leaves its line open, so the timeout panic does not start at column 0 either.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	if name == "" {
		select {}
	}
	return "hi " + name
}
EOF
commit "before that hangs on empty"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + name
}
EOF
cat >"$REPO/pkg/hang_test.go" <<'EOF'
package pkg

import (
	"fmt"
	"testing"
)

func TestVacuousBeforeAHang(t *testing.T) {}

func TestVacuousInParallel(t *testing.T) { t.Parallel() }

func TestGreetHangs(t *testing.T) {
	fmt.Print("greeting...")
	if Greet("") != "hi " {
		t.Fatal("wrong")
	}
}

func TestVacuousAfterAHang(t *testing.T) {}

func ExampleGreet() {
	fmt.Println(Greet(""))
	// Output: hi
}
EOF
TEST_ARGS="-count=1 -timeout=3s" run_gate
expect 0 "only the test that is running hangs, and the tests around it are judged one by one" \
  'TestVacuousBeforeAHang — passes without the change' \
  'TestVacuousInParallel — passes without the change' \
  'TestGreetHangs — bites — hangs without the change' \
  'TestVacuousAfterAHang — passes without the change' \
  'ExampleGreet — bites — hangs without the change'

# Each hang costs a whole `-timeout`, and the job has 20 minutes. The gate stops after
# the third one, with the bites it has, and it does not guess about the rest, which
# includes the packages that it has not run yet.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	select {}
}
EOF
cat >"$REPO/pkg/pkg_test.go" <<'EOF'
package pkg
EOF
commit "before that always hangs"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + name
}
EOF
cat >"$REPO/pkg/hang_test.go" <<'EOF'
package pkg

import "testing"

func TestHang1(t *testing.T) { Greet("a") }
func TestHang2(t *testing.T) { Greet("a") }
func TestHang3(t *testing.T) { Greet("a") }
func TestHang4(t *testing.T) { Greet("a") }
EOF
mkdir "$REPO/pkgz"
cat >"$REPO/pkgz/hang_test.go" <<'EOF'
package pkgz

import (
	"testing"

	"example.invalid/bite/pkg"
)

func TestHangElsewhere(t *testing.T) { pkg.Greet("a") }
EOF
TEST_ARGS="-count=1 -timeout=2s" run_gate
expect 0 "the gate stops after three runs that hang, and says which test it did not judge" \
  'TestHang1 — bites — hangs' 'TestHang2 — bites — hangs' 'TestHang3 — bites — hangs' \
  'TestHang4 — not judged — go-bite stops after 3 runs that hang' \
  'pkgz TestHangElsewhere — not judged'

# Output that does not end in a newline pushes the result line away from column 0
# (`progress...--- PASS: TestX`). The gate must still find it, in a test that passes and
# in one that fails, and the log must not get the control characters that it searches for.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
cat >"$REPO/pkg/progress_test.go" <<'EOF'
package pkg

import (
	"fmt"
	"testing"
)

func TestGreetVacuousWithProgress(t *testing.T) {
	fmt.Print("progress...")
	if Greet("a") == "" {
		t.Fatal("empty")
	}
}

func TestGreetFixedWithProgress(t *testing.T) {
	got := Greet("a")
	defer fmt.Print("progress...")
	if got != "hello a" {
		t.Errorf("got %q", got)
	}
}

func TestGreetSkippedWithProgress(t *testing.T) {
	defer fmt.Print("progress...")
	t.Skip("not here")
}
EOF
run_gate
grep -q $'[\016\017\026]' <<<"$OUT" && RC=99
expect 0 "a test whose output does not end in a newline is judged by its result" \
  'TestGreetVacuousWithProgress — passes without the change' \
  'TestGreetFixedWithProgress — bites — fails without the change' \
  'TestGreetSkippedWithProgress — skipped itself'

# The same output before a panic on another goroutine, which leaves no result line.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello: " + name
}
EOF
cat >"$REPO/pkg/progress_test.go" <<'EOF'
package pkg

import (
	"fmt"
	"strings"
	"testing"
)

func TestGreetPanicsWithProgress(t *testing.T) {
	fmt.Print("progress...")
	got := make(chan string)
	go func() { got <- strings.Split(Greet("a"), ": ")[1] }()
	if <-got != "a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test that ends the binary after an open line still bites" \
  'TestGreetPanicsWithProgress — bites — ends the test binary without the change'

# go itself writes `FAIL<TAB><import path> [build failed]` for a package that it cannot
# compile, and `[setup failed]` for one that it cannot load. A test can print the same
# line, and the tests of a tool that reads go's logs do. Such a test ran, so its package
# was built, and its own result is the verdict. A gate that searches the whole output for
# the words reads the first line as a build failure, which makes a test that pins nothing
# a bite, and the second as a tree that does not resolve, which is exit 2.
for word in build setup; do
  repo_new
  cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
  cat >"$REPO/pkg/golog_test.go" <<EOF
package pkg

import (
	"fmt"
	"testing"
)

func TestGreetVacuousWithAGoLog(t *testing.T) {
	fmt.Println("FAIL\texample.invalid/bite/pkg [$word failed]")
	t.Log("FAIL\texample.invalid/bite/pkg [$word failed]")
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
  run_gate
  expect 1 "a test that passes and prints go's [$word failed] line pins nothing" \
    'TestGreetVacuousWithAGoLog — passes without the change'

  repo_new
  cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hello " + name
}
EOF
  cat >"$REPO/pkg/golog_test.go" <<EOF
package pkg

import (
	"fmt"
	"testing"
)

func TestGreetFixedWithAGoLog(t *testing.T) {
	fmt.Println("FAIL\texample.invalid/bite/pkg [$word failed]")
	if Greet("a") != "hello a" {
		t.Fatal("FAIL\texample.invalid/bite/pkg [$word failed]")
	}
}
EOF
  run_gate
  expect 0 "a test that fails and prints go's [$word failed] line bites by its own result" \
    'TestGreetFixedWithAGoLog — bites — fails without the change'
done

# A test binary can also print that line and exit before its first test. No `=== RUN` line
# shows that it ran, but go does: after a test binary that fails, go puts the test2json
# mark before its own closing `FAIL` line, and after one that exits with 0, `go test` exits
# with 0. So this is not a build failure, and it is not a bite either, because no selected
# test has a result.
for status in 1 0; do
  repo_new
  cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
  cat >"$REPO/pkg/golog_test.go" <<EOF
package pkg

import (
	"fmt"
	"os"
	"testing"
)

func TestMain(m *testing.M) {
	fmt.Println("FAIL\texample.invalid/bite/pkg [build failed]")
	os.Exit($status)
}

func TestGreetVacuousBehindATestMain(t *testing.T) {}
EOF
  run_gate
  grep -q 'does not build' <<<"$OUT" && RC=99
  expect 2 "a test binary that prints go's [build failed] line and exits with $status before its first test is not a build failure" \
    '::error::go-bite: .*TestGreetVacuousBehindATestMain.* cannot judge it'
done

# The line that go itself writes still counts. Here the pull request renames the module,
# so the old source, under the go.mod that travels back with the tests, imports a package
# that no module provides.
repo_new
mkdir "$REPO/pkgz"
cat >"$REPO/pkgz/pkgz.go" <<'EOF'
package pkgz

import "example.invalid/bite/pkg"

// Welcome is the shipping behaviour under test.
func Welcome(name string) string { return pkg.Greet(name) + "!" }
EOF
commit "before the module is renamed"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/go.mod" <<'EOF'
module example.invalid/renamed

go 1.21
EOF
cat >"$REPO/pkgz/pkgz.go" <<'EOF'
package pkgz

import "example.invalid/renamed/pkg"

// Welcome is the shipping behaviour under test.
func Welcome(name string) string { return pkg.Greet(name) + "!" }
EOF
cat >"$REPO/pkgz/pkgz_test.go" <<'EOF'
package pkgz

import "testing"

func TestWelcomeVacuousBesideARename(t *testing.T) {
	if Welcome("a") != "hi a!" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 2 "a pre-change tree that go cannot load is still an error" \
  'does not resolve' 'reports \[setup failed\]'

# One cause of `[setup failed]` is evidence. A test in an existing package imports a
# package that the pull request adds: the old source has no such directory, so go cannot
# load the test there. It is the test for a new API again, one package further away. A
# gate that reads every `[setup failed]` as a tree that does not resolve stops here with
# exit 2 and suggests the trailer (t-jfc1).
repo_new
mkdir "$REPO/newpkg"
cat >"$REPO/newpkg/newpkg.go" <<'EOF'
package newpkg

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/pkg/shout_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/bite/newpkg"
)

func TestGreetShouted(t *testing.T) {
	if newpkg.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
grep -q 'does not resolve' <<<"$OUT" && RC=99
expect 0 "a test that imports a package the pull request adds bites" \
  'no required module provides package example.invalid/bite/newpkg' \
  'pkg TestGreetShouted — bites — does not build without the change'

# When the added package has a test file of its own, that file travels back and leaves a
# directory with a test and no source. go then writes `[build failed]` for the test that
# imports the package, and the two tests bite the same way.
repo_new
mkdir "$REPO/newpkg"
cat >"$REPO/newpkg/newpkg.go" <<'EOF'
package newpkg

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/newpkg/newpkg_test.go" <<'EOF'
package newpkg

import "testing"

func TestShout(t *testing.T) {
	if Shout("a") != "HI a" {
		t.Fatal("wrong")
	}
}
EOF
cat >"$REPO/pkg/shout_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/bite/newpkg"
)

func TestGreetShouted(t *testing.T) {
	if newpkg.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test that imports an added package bites when that package has a test of its own" \
  'example.invalid/bite/newpkg: no non-test Go files' \
  'newpkg TestShout — bites — does not build without the change' \
  'pkg TestGreetShouted — bites — does not build without the change'

# Each package is one run, and each test keeps a verdict of its own: the packages before
# and after the one that go cannot load are judged as they would be without it.
repo_new
mkdir "$REPO/alpha" "$REPO/zeta"
cat >"$REPO/alpha/alpha.go" <<'EOF'
package alpha

// One is the shipping behaviour under test.
func One() int { return 1 }
EOF
cat >"$REPO/zeta/zeta.go" <<'EOF'
package zeta

// Last is the shipping behaviour under test.
func Last() string { return "z" }
EOF
commit "before, with a package on each side"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
mkdir "$REPO/newpkg"
cat >"$REPO/newpkg/newpkg.go" <<'EOF'
package newpkg

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/zeta/zeta.go" <<'EOF'
package zeta

// Last is the shipping behaviour under test.
func Last() string { return "zeta" }
EOF
cat >"$REPO/alpha/alpha_test.go" <<'EOF'
package alpha

import "testing"

func TestOneVacuous(t *testing.T) {
	if One() != 1 {
		t.Fatal("changed")
	}
}
EOF
cat >"$REPO/pkg/shout_test.go" <<'EOF'
package pkg_test

import (
	"testing"

	"example.invalid/bite/newpkg"
	"example.invalid/bite/pkg"
)

func TestGreetShoutedFromOutside(t *testing.T) {
	if newpkg.Shout(pkg.Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
cat >"$REPO/zeta/zeta_test.go" <<'EOF'
package zeta

import "testing"

func TestLastFixed(t *testing.T) {
	if Last() != "zeta" {
		t.Fatalf("got %q", Last())
	}
}
EOF
run_gate
expect 0 "a package that go cannot load, between two that it can, leaves each test its own verdict" \
  'alpha TestOneVacuous — passes without the change' \
  'pkg TestGreetShoutedFromOutside — bites — does not build without the change' \
  'zeta TestLastFixed — bites — fails without the change'

# A module path with no dot in its first element reads as a standard library path, and go
# words the missing import differently. The added package here is the module's root.
repo_new
cat >"$REPO/go.mod" <<'EOF'
module bite

go 1.21
EOF
commit "before, as a module with no dot in its path"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/bite.go" <<'EOF'
package bite

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/pkg/shout_test.go" <<'EOF'
package pkg

import (
	"testing"

	"bite"
)

func TestGreetShoutedByTheRoot(t *testing.T) {
	if bite.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test that imports an added package bites under a module path with no dot" \
  'package bite is not in ' \
  'pkg TestGreetShoutedByTheRoot — bites — does not build without the change'

# The import path is read under the module that holds the test, which need not be at the
# root of the repository.
repo_new
mkdir -p "$REPO/tool/cmd"
cat >"$REPO/tool/go.mod" <<'EOF'
module example.invalid/tool

go 1.21
EOF
cat >"$REPO/tool/cmd/cmd.go" <<'EOF'
package cmd

// Name is the shipping behaviour under test.
func Name() string { return "tool" }
EOF
commit "before, with a module below the root"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
mkdir "$REPO/tool/newpkg"
cat >"$REPO/tool/newpkg/newpkg.go" <<'EOF'
package newpkg

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/tool/cmd/cmd_test.go" <<'EOF'
package cmd

import (
	"testing"

	"example.invalid/tool/newpkg"
)

func TestNameShouted(t *testing.T) {
	if newpkg.Shout(Name()) != "HI tool" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 0 "a test that imports an added package bites in a module below the root" \
  'tool/cmd TestNameShouted — bites — does not build without the change'

# go's words alone are not evidence: a mistyped import reads the same. The pull request
# has to add the package, which git shows and this one does not.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >"$REPO/pkg/nowhere_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/bite/nowhere"
)

func TestGreetWithAPackageThatNobodyAdds(t *testing.T) {
	if nowhere.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 2 "a test that imports a package the pull request does not add is still an error" \
  'no required module provides package example.invalid/bite/nowhere' \
  'does not resolve' 'not for a test that imports a package this pull request adds'

# A dependency that go cannot load is a failure of the environment, and the test that
# imports it has shown nothing. Here go.mod requires a module that go.sum does not hold,
# which is where a download that failed leaves the tree.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/go.mod" <<'EOF'

require example.invalid/dep v1.0.0
EOF
cat >"$REPO/pkg/dep_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/dep"
)

func TestGreetWithADependencyThatIsNotThere(t *testing.T) {
	if dep.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
GOPROXY=off run_gate
expect 2 "a test whose dependency go cannot load is still an error" \
  'example.invalid/dep' 'does not resolve' 'reports \[setup failed\]'

# A dependency that the pull request adds to go.mod resolves against the old source too,
# because go.mod travels back with the tests. The test that imports it is judged by its
# own result, and this one pins nothing. The module stands outside the repository, as a
# downloaded one does.
repo_new
DEP="$(mktemp -d "${TMPDIR:-/tmp}/go-bite-test-dep.XXXXXX")" || exit 1
cat >"$DEP/go.mod" <<'EOF'
module example.invalid/dep

go 1.21
EOF
cat >"$DEP/dep.go" <<'EOF'
package dep

// Shout stands for a library that the pull request starts to use.
func Shout(name string) string { return "HI " + name }
EOF
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >>"$REPO/go.mod" <<EOF

require example.invalid/dep v0.0.0

replace example.invalid/dep => $DEP
EOF
cat >"$REPO/pkg/dep_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/dep"
)

func TestGreetVacuousWithANewDependency(t *testing.T) {
	if dep.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
rm -rf "$DEP"
expect 1 "a test that imports a dependency the pull request adds to go.mod is judged by its own result" \
  'TestGreetVacuousWithANewDependency — passes without the change'

# The added package does not excuse a pre-change tree that is broken on its own. The same
# `go build ./...` stands behind this bite as behind a test that does not build.
repo_new
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + first([]string{name})
}

func first[T any](xs []T) T { return xs[0] }
EOF
commit "generics before"
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
cat >"$REPO/go.mod" <<'EOF'
module example.invalid/bite

go 1.17
EOF
cat >"$REPO/pkg/pkg.go" <<'EOF'
package pkg

// Greet is the shipping behaviour under test.
func Greet(name string) string {
	return "hi " + name
}
EOF
mkdir "$REPO/newpkg"
cat >"$REPO/newpkg/newpkg.go" <<'EOF'
package newpkg

// Shout is new, in a package that is new.
func Shout(name string) string { return "HI " + name }
EOF
cat >"$REPO/pkg/shout_test.go" <<'EOF'
package pkg

import (
	"testing"

	"example.invalid/bite/newpkg"
)

func TestGreetShoutedBesideALanguageDowngrade(t *testing.T) {
	if newpkg.Shout(Greet("a")) != "HI hi a" {
		t.Fatal("wrong")
	}
}
EOF
run_gate
expect 2 "a test that imports an added package is not a bite when the pre-change tree does not compile on its own" \
  'no required module provides package example.invalid/bite/newpkg' \
  'does not compile on its own'

# A build constraint that leaves the test out is still named as the usual cause.
repo_new
cat >>"$REPO/pkg/pkg.go" <<'EOF'

// Unrelated is the shipping change.
func Unrelated() int { return 1 }
EOF
cat >"$REPO/pkg/excluded_test.go" <<'EOF'
//go:build neverbuilt

package pkg

import "testing"

func TestGreetExcluded(t *testing.T) {
	if Greet("a") != "hi a" {
		t.Fatal("changed")
	}
}
EOF
run_gate
expect 2 "a test that a build constraint leaves out is an error that says so" \
  'TestGreetExcluded never ran' 'build constraint'


# The gate must never search its captured test output THROUGH A PIPE.
#
# `printf '%s' "$out" | grep -q PATTERN` reports a MATCH as a failure whenever
# grep exits first: grep -q stops at the first hit, printf takes SIGPIPE (141),
# and `set -o pipefail` hands the `if` that 141. Measured, this shell, bash 3.2:
#
#   out=$(... >64 KiB ...); printf '%s' "$out" | grep -q '^--- PASS: Test7 '
#   -> rc 141, five times out of five, though the line is right there
#
# So a test whose result really was in the log read as "never ran against the
# pre-change tree" and the gate died with exit 2 — on precisely the pull
# requests it chooses to try WHOLE (one touching a shared test helper), because
# those are the ones whose output is big enough for printf to still be writing
# (akira-toriyama/glyph#66).
#
# This is asserted on the SOURCE rather than through a fixture on purpose: the
# fault is a race between the writer and grep, and a text smaller than a pipe
# holds loses it only now and then (tests/contents-has.test.sh has the numbers).
# A fixture would pass vacuously most of the time — and a gate case that only
# sometimes tests something is worse than one that says what it means.
# A private temp file, not a fixed /tmp path: a world-writable well-known name is
# both a symlink target and a collision between two concurrent runs.
pipe_hits="$(mktemp "${TMPDIR:-/tmp}/go-bite-test.XXXXXX")" || exit 1
# shellcheck disable=SC2016  # the pattern is literal source text being searched for
if grep -nE 'printf .%s. "\$out" \| *grep' "$script" >"$pipe_hits"; then
  echo "FAIL - the gate searches \$out through a pipe (SIGPIPE + pipefail reads a match as a miss)"
  sed 's/^/       /' "$pipe_hits"
  fails=$((fails + 1))
else
  echo "ok   - the gate searches its captured output without a pipe"
fi
rm -f "$pipe_hits"

# The gate needs the base commit in the checkout; a shallow clone must say so
# rather than guess.
repo_new
run_gate "noop"
OUT="$(cd "$REPO" && BASE_SHA=0000000000000000000000000000000000000000 HEAD_SHA="$HEAD_SHA" bash "$script" 2>&1)"
RC=$?
expect 2 "an unreachable base commit is an environment error" \
  'fetch-depth'

# A path that git quotes is refused, also when a long list of paths follows it: 600 KB
# is more than any pipe holds, so a search that reads the list through a pipe from
# another command loses the match every time.
repo_new
: >"$REPO/a\"quote.txt"
long="$(printf 'x%.0s' $(seq 200))"
mkdir "$REPO/pad"
for i in $(seq 3000); do : >"$REPO/pad/$i-$long"; done
run_gate
expect 2 "a path that needs quoting is refused in a diff of 3,000 files" \
  'needs c-style quoting'

# HEAD_SHA = BASE_SHA is what a local run on a clean main hands the gate. There is
# no pull request in that range, and the gate must say so — not "only tests and
# fixtures changed", which is false about an empty diff.
repo_new
OUT="$(cd "$REPO" && BASE_SHA="$BEFORE" HEAD_SHA="$BEFORE" bash "$script" 2>&1)"
RC=$?
grep -q 'claims nothing about behaviour' <<<"$OUT" && RC=99
expect 0 "an empty range is named as such, not as a test-only pull request" \
  'nothing to judge' 'the range is empty'

# result
if [ "$fails" -ne 0 ]; then
  echo "$fails case(s) failed"
  exit 1
fi
echo "all go-bite cases passed"
