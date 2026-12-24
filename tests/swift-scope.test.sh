#!/usr/bin/env bash
# Table-test actions/swift-scope/swift-scope.sh, which decides whether
# swift-latest uses a macOS runner. A wrong `false` is silent: the skipped job
# reports a required check as passed. So the table holds every way to a `false`
# next to the smallest change that must turn it into a `true`.
#
# Each case is a throwaway git repository with the commits GitHub would hand
# the workflow: a merge commit for a pull request, two commits for a push.
# Runs the REAL script; self-test.yml invokes this. Needs git only.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/swift-scope/swift-scope.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# The composite runs the script directly, so a missing exec bit is a
# "Permission denied" that the cases below, run through `bash`, cannot see.
if [ -x "$script" ]; then
  echo "ok   - the script is executable"
else
  echo "FAIL - the script is not executable, and the composite runs it directly"
  fails=$((fails + 1))
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/swift-scope-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
# The runner sets these for the job that runs this table.
unset GITHUB_OUTPUT GITHUB_STEP_SUMMARY
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

n=0
dir=""
g() { git -C "$dir" "$@"; }

put() { # put <path> [<line>]
  mkdir -p "$dir/$(dirname "$1")"
  printf '%s\n' "${2:-changed}" >> "$dir/$1"
}

commit() { g add -A && g commit -q --allow-empty -m "$1"; }

# The package every case starts from. A test reads docs/glossary.md and another
# reads README.md (the shapes of chord and perch), the manifest names
# docs/architecture.md, three scripts name one document each, the last in
# another case, and a Python script, a resource and a fixture name one each.
# A third test names split.md without its directory. Nothing names CLAUDE.md
# or docs/plain.md.
dir="$work/template"
mkdir -p "$dir"
g init -q -b main
g config user.name test
g config user.email test@example.invalid
put Package.swift '// layers: docs/architecture.md'
put Package.resolved '{}'
put Sources/App/main.swift 'print("app")'
put Tests/AppTests/GlossarySyncTests.swift 'let doc = root.appendingPathComponent("docs/glossary.md")'
put Tests/AppTests/CLIGrammarTests.swift 'let readme = root.appendingPathComponent("README.md")'
put Tests/AppTests/SplitPathTests.swift 'let doc = docs.appendingPathComponent("split.md")'
put scripts/check.sh 'grep -q kind docs/kinds.md'
put scripts/case.sh 'cat docs/Mixed.md'
put scripts/gen.py 'open("docs/generated.md")'
put Sources/App/Resources/index.json '["docs/about.md"]'
put Tests/AppTests/Fixtures/cases.json '["docs/cases.md"]'
put run.sh 'cat docs/running.md'
put config.toml 'a = 1'
put .github/workflows/build.yml 'name: build'
put .github/workflows/swift-latest.yml 'name: swift-latest'
for f in CLAUDE.md README.md LICENSE glyph.toml .vale.ini docs/plain.md docs/mixed.md \
  docs/glossary.md docs/architecture.md docs/kinds.md docs/running.md \
  docs/generated.md docs/about.md docs/cases.md; do
  put "$f" 'first'
done
commit base

package() {
  n=$((n + 1))
  dir="$work/$n"
  cp -R "$work/template" "$dir"
}

# expect <name> <true|false> <reason, a fixed string> — runs the script with the
# EVENT_NAME, SHA and BEFORE_SHA in `event`, `sha` and `before`.
expect() {
  local name="$1" want="$2" why="$3" out rc=0 got
  : > "$work/output"
  out="$(cd "$dir" && EVENT_NAME="$event" SHA="$sha" BEFORE_SHA="$before" \
    GITHUB_OUTPUT="$work/output" bash "$script" 2>&1)" || rc=$?
  got="$(cat "$work/output")"
  if [ "$rc" -eq 0 ] && [ "$got" = "run=$want" ] && grep -qF -e "$why" <<<"$out"; then
    echo "ok   - $name"
  else
    echo "FAIL - $name (want run=$want because \"$why\")"
    echo "       rc=$rc output: $got"
    echo "       log: $out"
    fails=$((fails + 1))
  fi
}

# start a pull request; its commits go on the branch `pr`
open_pr() { package; g switch -q -c pr; }

# merge it the way GitHub builds github.sha: base first, head second
merged() {
  g switch -q main
  g merge -q --no-ff -m merge pr
  event=pull_request sha="$(g rev-parse HEAD)" before=""
}

# pr <name> <want> <reason> <path>... — a pull request that changes the paths
pr() {
  local name="$1" want="$2" why="$3" f
  shift 3
  open_pr
  for f in "$@"; do put "$f"; done
  commit change
  merged
  expect "pull request: $name" "$want" "$why"
}

none="the build and the tests read none of the changed files"

# --- pull_request: what may be skipped, and its nearest neighbour ------------
pr "CLAUDE.md alone skips" false "$none" CLAUDE.md
pr "a document that nothing names skips" false "$none" docs/plain.md
pr "a new document skips" false "$none" docs/new.md
pr "a workflow file skips" false "$none" .github/workflows/build.yml
pr "the caller of swift-latest runs" true "swift-latest.yml changed" .github/workflows/swift-latest.yml
pr "LICENSE, glyph.toml and .vale.ini skip" false "$none" LICENSE glyph.toml .vale.ini
pr "a file under a directory called LICENSES runs" true "LICENSES/data.json changed" LICENSES/data.json
pr "glyph.toml below the root runs" true "Fixtures/glyph.toml changed" Fixtures/glyph.toml
pr "a source file runs" true "Sources/App/main.swift changed" Sources/App/main.swift
pr "a test file runs" true "Tests/AppTests/New.swift changed" Tests/AppTests/New.swift
pr "a document beside a source file runs" true "Sources/App/main.swift changed" CLAUDE.md Sources/App/main.swift
pr "a document inside Sources runs" true "Sources/App/Resources/NOTES.md changed" Sources/App/Resources/NOTES.md
pr "a document inside a nested package's Sources runs" true "Kit/Sources/Kit/NOTES.md changed" Kit/Sources/Kit/NOTES.md
pr "a document inside a nested package's Tests runs" true "Kit/Tests/KitTests/case.md changed" Kit/Tests/KitTests/case.md
pr "Package.resolved runs" true "Package.resolved changed" Package.resolved
pr "a file of no known kind runs" true "config.toml changed" config.toml
pr "an image in docs runs" true "docs/shot.svg changed" docs/shot.svg

# --- pull_request: a document that the package's code names ------------------
pr "docs/glossary.md, which a test reads (chord), runs" true "docs/glossary.md changed, and the package's code names it" docs/glossary.md
pr "README.md, which a test reads (perch), runs" true "README.md changed, and the package's code names it" README.md
pr "a document that a test names without its directory runs" true "docs/split.md changed, and" docs/split.md
pr "a document that Package.swift names runs" true "docs/architecture.md changed, and" docs/architecture.md
pr "a document that a file in scripts/ names runs" true "docs/kinds.md changed, and" docs/kinds.md
pr "a document that a Python file in scripts/ names runs" true "docs/generated.md changed, and" docs/generated.md
pr "a document that a resource in Sources names runs" true "docs/about.md changed, and" docs/about.md
pr "a document that a fixture in Tests names runs" true "docs/cases.md changed, and" docs/cases.md
pr "a document that a root script names runs" true "docs/running.md changed, and" docs/running.md
pr "a document that a script names in another case runs" true "docs/mixed.md changed, and" docs/mixed.md

open_pr
g rm -q docs/glossary.md
commit "remove a document a test reads"
merged
expect "pull request: the removal of a document that a test reads runs" true "docs/glossary.md changed, and"

open_pr
g rm -q docs/plain.md
commit "remove a document"
merged
expect "pull request: the removal of a document that nothing names skips" false "$none"

open_pr
g mv Sources/App/main.swift docs/main.md
commit "move a source file"
merged
expect "pull request: a source file moved to docs/ runs" true "Sources/App/main.swift changed"

open_pr
put "docs/用語 集.md"
commit "a name with a space and Japanese"
merged
expect "pull request: a name with a space and Japanese skips" false "$none"

open_pr
put $'a\n::error::b.toml'
commit "a name that would be a runner command"
merged
expect "pull request: a newline in a name does not start a log line" true "\$'a\\n::error::b.toml' changed"

# --- pull_request: which commits are compared --------------------------------
open_pr
put CLAUDE.md
commit change
g switch -q main
put Sources/App/main.swift
commit "the base moves on"
merged
expect "pull request: a source file the base changed meanwhile does not count" false "$none"

open_pr
put Sources/App/main.swift
commit "source first"
put CLAUDE.md
commit "document last"
merged
expect "pull request: a source file in an earlier commit counts" true "Sources/App/main.swift changed"

open_pr
commit "empty"
merged
expect "pull request: one that changes nothing runs" true "changes no file"

open_pr
put CLAUDE.md
commit change
event=pull_request sha="$(g rev-parse HEAD)" before=""
expect "pull request: a commit that is not the merge runs" true "is not a merge commit"

pr "the control for the three cases below skips" false "$none" CLAUDE.md
full="$dir" good="$sha"
git clone -q --depth 1 "file://$full" "$work/shallow"
dir="$work/shallow"
expect "pull request: a checkout without the parents runs" true "is not a merge commit, or its parents are not fetched"
dir="$full" sha=""
expect "pull request: an empty SHA runs" true "cannot resolve the commit under test ''"
sha=1111111111111111111111111111111111111111
expect "pull request: a SHA that is not in the checkout runs" true "cannot resolve the commit under test"
mkdir -p "$work/empty"
dir="$work/empty" sha="$good"
expect "outside a repository runs" true "cannot resolve the commit under test"

# A git whose one subcommand fails, in front of the real one.
real_git="$(command -v git)"
mkdir -p "$work/bin"
cat > "$work/bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "\${GIT_FAILS:-}" ]; then echo "fatal: stub" >&2; exit 128; fi
exec "$real_git" "\$@"
STUB
chmod +x "$work/bin/git"
dir="$full" sha="$good"
path="$PATH"
export PATH="$work/bin:$path"
expect "the stub git alone changes nothing" false "$none"
export GIT_FAILS=diff-tree
expect "a diff that git cannot read runs" true "git cannot compare"
export GIT_FAILS=grep
expect "a git grep that fails runs" true "git grep exited 128"
unset GIT_FAILS
export PATH="$path"

# --- push --------------------------------------------------------------------
# push <name> <want> <reason> <path>... — one commit for each path
push() {
  local name="$1" want="$2" why="$3" f
  shift 3
  package
  before="$(g rev-parse HEAD)"
  for f in "$@"; do put "$f"; commit "$f"; done
  event=push sha="$(g rev-parse HEAD)"
  expect "push: $name" "$want" "$why"
}

push "Package.resolved changed runs" true "Package.resolved changed" Package.resolved
push "Package.swift changed runs" true "Package.swift changed" Package.swift
push "the caller changed runs" true "swift-latest.yml changed" .github/workflows/swift-latest.yml
push "a dependency in the first of three commits runs" true "Package.resolved changed" Package.resolved Sources/App/main.swift CLAUDE.md
push "no dependency changed skips" false "the push changes no dependency" Sources/App/main.swift Tests/AppTests/New.swift README.md

# The last push case is a skip, so each `true` below comes from the one value
# it takes away.
old="$before" new="$sha"
before=0000000000000000000000000000000000000000
expect "push: a new branch (before is all zeros) runs" true "cannot resolve the commit before the push"
before=""
expect "push: an empty before runs" true "cannot resolve the commit before the push ''"
before=2222222222222222222222222222222222222222
expect "push: a before that is not in the checkout runs" true "cannot resolve the commit before the push"
before="$old" sha=""
expect "push: an empty SHA runs" true "cannot resolve the commit under test ''"
# `git diff "...""` exits 0 with no output, so two empty SHAs read as no change.
before="" sha=""
expect "push: two empty SHAs run" true "cannot resolve the commit under test ''"

# --- other events ------------------------------------------------------------
before="$old" sha="$new"
event=workflow_dispatch
expect "an event without a rule runs" true "no rule for the event 'workflow_dispatch'"
event=""
expect "an empty event runs" true "no rule for the event ''"

echo
if [ "$fails" -eq 0 ]; then echo "all swift-scope cases passed"; else echo "$fails case(s) failed"; exit 1; fi
