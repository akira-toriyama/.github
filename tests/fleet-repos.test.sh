#!/usr/bin/env bash
# Table-test scripts/fleet-repos.sh, the one reader of repos.toml. An error it
# misses is a repository a loop handles wrongly: one that is left out without a
# reason, or one nobody decided about. Runs the REAL script; self-test.yml
# invokes this, on ubuntu and on macOS (bash 3.2). Needs yq and jq.
#
# The inputs are written here and not under tests/fixtures/, because taplo lints
# every *.toml of this repository, and most of them are broken on purpose.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/fleet-repos.sh"
fails=0

ok() { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; shift; printf '       %s\n' "$@"; fails=$((fails + 1)); }

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/fleet-repos-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
unset NAME_PRIVATE
export REPOS_TOML="$tmp/repos.toml"

# An account of four: two public repositories, a private one, and the board.
cat > "$tmp/list.json" <<'JSON'
[{"id":"R_kgPub1","name":"pub-one","visibility":"PUBLIC"},
 {"id":"R_kgDot2","name":".github","visibility":"PUBLIC"},
 {"id":"R_kgHush","name":"hush-hush","visibility":"PRIVATE"},
 {"id":"R_kgBrd4","name":"projects","visibility":"PRIVATE"}]
JSON
whole='[repos.pub-one]
[repos.".github"]
[repos.projects]
[private.R_kgHush]'

# run <toml> <args...>: sets rc, out and err.
run() {
  printf '%s\n' "$1" > "$REPOS_TOML"
  shift
  rc=0
  bash "$script" "$@" < "$tmp/list.json" > "$tmp/out" 2> "$tmp/err" || rc=$?
  out="$(cat "$tmp/out")" err="$(cat "$tmp/err")"
}

# finds <name> <toml> <command> <text>...: one finding, exit 1, which holds
# every text, and nothing on stdout. The private name is in none.
finds() {
  local name="$1" toml="$2" command="$3" text wrong=""
  shift 3
  run "$toml" "$command"
  [ "$rc" -eq 1 ] || wrong="exit $rc, want 1"
  [ "$(grep -c '^::error::repos\.toml' <<<"$err")" -eq 1 ] && [ "$(wc -l < "$tmp/err")" -eq 1 ] || wrong="$wrong; not one finding"
  [ -z "$out" ] || wrong="$wrong; stdout is not empty"
  for text in "$@"; do case "$err" in *"$text"*) ;; *) wrong="$wrong; no '$text'" ;; esac; done
  case "$out$err" in *hush-hush*) wrong="$wrong; the private name is printed" ;; esac
  if [ -z "$wrong" ]; then ok "$name"; else bad "$name" "${wrong#; }" "stdout: $out" "stderr: $err"; fi
}

# answers <name> <toml> <want stdout> <args...>: exit 0 and nothing on stderr.
answers() {
  local name="$1" toml="$2" want="$3"
  shift 3
  run "$toml" "$@"
  if [ "$rc" -eq 0 ] && [ "$out" = "$want" ] && [ -z "$err" ]; then ok "$name"; else
    bad "$name" "exit $rc, want 0" "stdout: $out" "want:   $want" "stderr: $err"
  fi
}

# --- the file -----------------------------------------------------------------

answers "a file in which nothing differs" "$whole" "repos.toml: 4 tables, no finding" check
answers "a file that holds every key" '# a comment
[repos.pub-one] # another
skip-fleet-sync = "why # not"
skip-settings = "why"
skip-token-flip = "why"
skip-protection = "why [x]"
codeql = ["go", "c-cpp"]
skip-codeql = { python = "why", "java-kotlin" = "why, too" }
immutable-releases = true
dependabot = ["nix"]
hold = [
  { src = "fleet/vale*", reason = "why", task = "t-0000" },
  { src = "fleet/taplo.yml", reason = "why", task = "t-0000" },
]
[repos."quoted"]
skip-immutable-releases = "why"
[fleet] # what no repository has
skip-codeql = { swift = "why" }' "repos.toml: 2 tables, no finding" check

finds "TOML that yq cannot read" '[repos.pub-one]
skip-protection = "no end' check "not TOML" "new lines"
finds "a table that is there twice" '[repos.pub-one]
skip-protection = "why"
[repos.other]
[repos.pub-one]
immutable-releases = true' check "repos.toml:4:" "twice, first on line 1"
finds "a table that is there twice, once in quotes" '[repos.pub-one]
[repos."pub-one"]' check "repos.toml:2:" "twice, first on line 1"
finds "a private table that is there twice" '[private.R_kgHush]
[private.R_kgHush]' check "repos.toml:2:" "twice, first on line 1"
finds "a key that is there twice" '[repos.pub-one]
skip-protection = "a reason yq drops"
skip-protection = "why"' check "repos.toml:3:" "\`skip-protection\`" "twice, first on line 2"
finds "an unknown key" '[repos.pub-one]
skip-protecton = "why"' check "repos.toml:2:" "unknown key \`skip-protecton\`" "skip-protection"
finds "an empty reason" '[repos.pub-one]
skip-fleet-sync = ""' check "repos.toml:2:" "\`skip-fleet-sync\` has no reason"
finds "a reason of spaces" '[repos.pub-one]
skip-protection = "  "' check "repos.toml:2:" "\`skip-protection\` has no reason"
finds "an exclusion without a reason" '[repos.pub-one]
skip-settings = true' check "repos.toml:2:" "\`skip-settings\` has no reason"
finds "an exclusion without a reason, in a private table" '[repos.pub-one]
[private.R_kgHush]
skip-fleet-sync = ""' check "repos.toml:3:" "\`skip-fleet-sync\` has no reason"
finds "a switch that is off without a reason" '[repos.pub-one]
immutable-releases = false' check "repos.toml:2:" "\`immutable-releases\` is true or not there" 'skip-immutable-releases = "<reason>"'
finds "a yes and a no to the same question" '[repos.pub-one]
codeql = ["go"]
skip-immutable-releases = "why"
[private.R_kgHush]
skip-immutable-releases = "why"
immutable-releases = true' check "repos.toml:5:" "\`immutable-releases\` and \`skip-immutable-releases\` are both in this table"
finds "a yes and a no to the same language" '[repos.pub-one]
codeql = ["go", "ruby"]
skip-codeql = { python = "why", ruby = "why" }' check "repos.toml:3:" "\`ruby\` is in \`codeql\` and in \`skip-codeql\`"
finds "a language that CodeQL does not have" '[repos.pub-one]
codeql = ["golang"]' check "repos.toml:2:" "\`codeql\` names \"golang\"" "javascript-typescript"
finds "a language that CodeQL does not have, left out" '[repos.pub-one]
skip-codeql = { kotlin = "why" }' check "repos.toml:2:" "\`skip-codeql\` names \"kotlin\"" "java-kotlin"
finds "actions, which is no answer" '[repos.pub-one]
codeql = ["actions"]' check "repos.toml:2:" "\`codeql\` names \`actions\`" "take it out"
finds "actions, left out" '[repos.pub-one]
skip-codeql = { actions = "why" }' check "repos.toml:2:" "\`skip-codeql\` names \`actions\`" "take it out"
finds "a language that is there twice" '[repos.pub-one]
codeql = ["go", "go"]' check "repos.toml:2:" "\`codeql\` names \`go\` twice"
finds "languages that are not a list" '[repos.pub-one]
codeql = true' check "repos.toml:2:" "\`codeql\` is a list of languages"
finds "an empty list of languages" '[repos.pub-one]
codeql = []' check "repos.toml:2:" "\`codeql\` is a list of languages"
finds "a language left out without a reason" '[repos.pub-one]
skip-codeql = { go = "why", ruby = " " }' check "repos.toml:2:" "\`skip-codeql\` has no reason for \`ruby\`"
finds "one reason for no language" '[repos.pub-one]
skip-codeql = "why"' check "repos.toml:2:" "\`skip-codeql\` gives each language its reason"
finds "a language that [fleet] leaves out without a reason" '[fleet]
skip-codeql = { swift = "" }
[repos.pub-one]' check "repos.toml:2:" "\`skip-codeql\` has no reason for \`swift\`"
finds "a key that [fleet] does not hold" '[repos.pub-one]
[fleet]
codeql = ["go"]' check "repos.toml:3:" "\`codeql\` is no key of [fleet]"
finds "a [fleet] that is there twice" '[repos.pub-one]
[fleet]
[fleet]' check "repos.toml:3:" "twice, first on line 2"
finds "a file with no table but [fleet]" '[fleet]
skip-codeql = { swift = "why" }' check "holds no table"
finds "a key of before" '[repos.pub-one]
codeql-go = true' check "repos.toml:2:" "unknown key \`codeql-go\`" "codeql, skip-codeql"
finds "an ecosystem that needs no key" '[repos.pub-one]
dependabot = ["nix", "gomod"]' check "repos.toml:2:" "\`dependabot\` names \"gomod\"" "it takes nix" "where the root has their manifest"
finds "an ecosystem that is there twice" '[repos.pub-one]
dependabot = ["nix", "nix"]' check "repos.toml:2:" "\`dependabot\` names \`nix\` twice"
finds "ecosystems that are not a list" '[repos.pub-one]
dependabot = "nix"' check "repos.toml:2:" "\`dependabot\` is a list of ecosystems"
finds "a no without a reason" '[repos.pub-one]
skip-immutable-releases = true' check "repos.toml:2:" "\`skip-immutable-releases\` has no reason"
finds "a hold without a reason" '[repos.pub-one]
hold = [{ src = "fleet/vale*", task = "t-0000" }]' check "repos.toml:2:" "a \`hold\` without \`reason\`"
finds "a hold with an empty reason" '[repos.pub-one]
hold = [{ src = "fleet/vale*", reason = " ", task = "t-0000" }]' check "a \`hold\` without \`reason\`"
finds "a hold without a src" '[repos.pub-one]
hold = [{ reason = "why", task = "t-0000" }]' check "repos.toml:2:" "a \`hold\` without \`src\`"
finds "a hold without the task that ends it" '[repos.pub-one]
hold = [{ src = "fleet/vale*", reason = "why" }]' check "a \`hold\` without \`task\`"
finds "a hold with an unknown field" '[repos.pub-one]
hold = [{ src = "fleet/vale*", reason = "why", task = "t-0000", until = "x" }]' check "no field \`until\`"
finds "a hold with two globs in one src" '[repos.pub-one]
hold = [{ src = "fleet/a fleet/b", reason = "why", task = "t-0000" }]' check "one glob"
finds "a hold that is not a list" '[repos.pub-one]
hold = "fleet/vale*"' check "repos.toml:2:" "\`hold\` is a list"
finds "a table of another kind" '[repos.pub-one]
[other.thing]' check "repos.toml:2:" "not a table header"
finds "a private table that holds a name" '[repos.pub-one]
[private.hush-hush]' check "repos.toml:2:" "by its GitHub id"
finds "a name with a dot and no quotes" '[repos..github]' check "repos.toml:1:" "quotes around a name"
finds "a key above the first table" 'immutable-releases = true
[repos.pub-one]' check "repos.toml:1:" "above the first table"
finds "a table header inside a text" '[repos.pub-one]
skip-protection = """
[repos.hidden]
"""' check "yq reads other tables"
finds "an empty file" '# nothing' check "holds no table"

run '[repos.pub-one]
skip-protection = ""
[repos.pub-one]
immutable-releases = false' check
if [ "$rc" -eq 1 ] && [ "$(sed -E 's/^::error::repos\.toml:([0-9]+):.*/\1/' "$tmp/err" | tr '\n' ' ')" = "2 3 4 " ]; then
  ok "every finding of a file is reported, in the order of its lines"
else
  bad "every finding of a file is reported, in the order of its lines" "exit $rc" "stderr: $err"
fi

# --- the file and the account ---------------------------------------------------

answers "every repository has its table" "$whole" \
  "repos.toml: 4 tables, 4 repositories: every repository has its table" compare
finds "a public repository without a table is named" '[repos.".github"]
[repos.projects]
[private.R_kgHush]' compare "pub-one has no table" "add [repos.pub-one]"
finds "the header to add quotes a name with a dot" '[repos.pub-one]
[repos.projects]
[private.R_kgHush]' compare 'add [repos.".github"]'
finds "a private repository without a table is not named" '[repos.pub-one]
[repos.".github"]
[repos.projects]' compare "a private repository has no table" "add [private.R_kgHush]"
finds "a table without a repository" "$whole
[repos.gone]" compare "repos.toml:5:" "[repos.gone] is no repository of the list"
finds "a private table without a repository" "$whole
[private.R_kgGone]" compare "repos.toml:5:" "[private.R_kgGone] is no repository of the list"
finds "a public repository listed by its id" '[private.R_kgPub1]
[repos.".github"]
[repos.projects]
[private.R_kgHush]' compare "repos.toml:1:" "the table of pub-one" "write [repos.pub-one]"
finds "a private repository listed by its name is not named" '[repos.pub-one]
[repos.".github"]
[repos.projects]
[repos.hush-hush]' compare "repos.toml:4:" "the table of a private repository" "write [private.R_kgHush]"
finds "the board listed by its id" '[repos.pub-one]
[repos.".github"]
[private.R_kgBrd4]
[private.R_kgHush]' compare "repos.toml:3:" "write [repos.projects]"
finds "a broken file is not compared" '[repos.pub-one]
skip-protection = ""' compare "repos.toml:2:" "has no reason"

export NAME_PRIVATE=1
run '[repos.pub-one]
[repos.".github"]
[repos.projects]' compare
case "$rc:$err" in
  1:*"hush-hush has no table"*) ok "NAME_PRIVATE=1 names the private repository" ;;
  *) bad "NAME_PRIVATE=1 names the private repository" "exit $rc" "stderr: $err" ;;
esac
tab="$(printf '\t')"
answers "NAME_PRIVATE=1: show says which repository an id is" "$whole
skip-protection = \"why\"
codeql = [\"go\"]" "[repos.pub-one]${tab}pub-one${tab}
[repos.\".github\"]${tab}.github${tab}
[repos.projects]${tab}projects${tab}
[private.R_kgHush]${tab}hush-hush${tab}skip-protection codeql" show
unset NAME_PRIVATE
answers "show names no private repository" "$whole" "[repos.pub-one]${tab}pub-one${tab}
[repos.\".github\"]${tab}.github${tab}
[repos.projects]${tab}a private repository${tab}
[private.R_kgHush]${tab}a private repository${tab}" show

# --- the answers a loop takes ---------------------------------------------------

some='[repos.pub-one]
skip-fleet-sync = "why"
hold = [
  { src = "fleet/vale*", reason = "why", task = "t-0000" },
  { src = "fleet/taplo.yml", reason = "why", task = "t-0000" },
]
[repos.".github"]
skip-fleet-sync = "why"
[repos.projects]
[private.R_kgHush]
skip-fleet-sync = "why"
hold = [{ src = "fleet/vale*", reason = "why", task = "t-0000" }]
[private.R_kgGone]
skip-fleet-sync = "why"'
answers "list: the names that carry a key, private ones too" "$some" "pub-one .github hush-hush" list skip-fleet-sync
answers "list: a key that no table carries" "$some" "" list skip-protection
answers "list hold: the pairs of fleet-held.sh" "$some" \
  "pub-one:fleet/vale* pub-one:fleet/taplo.yml hush-hush:fleet/vale*" list hold
held="$out"
for case in "0 hush-hush fleet/vale.ini" "0 pub-one fleet/taplo.yml" "1 hush-hush fleet/taplo.yml" "1 .github fleet/vale.ini"; do
  read -r want repo src <<<"$case"
  rc=0
  bash "$root/scripts/fleet-held.sh" "$held" "$repo" "$src" || rc=$?
  if [ "$rc" -eq "$want" ]; then ok "fleet-held.sh reads the pairs: $repo $src"; else bad "fleet-held.sh reads the pairs: $repo $src" "exit $rc, want $want"; fi
done
languages='[fleet]
skip-codeql = { swift = "why", csharp = "why" }
[repos.pub-one]
codeql = ["ruby", "swift"]
skip-codeql = { go = "why" }
[repos.".github"]
[repos.projects]
codeql = ["go"]
[private.R_kgHush]
skip-codeql = { swift = "its own why" }
[private.R_kgGone]
codeql = ["go"]'
answers "list codeql: a pair for each language" "$languages" "pub-one:ruby pub-one:swift projects:go" list codeql
answers "list skip-codeql: what [fleet] leaves out counts for every repository, except where its table says yes" "$languages" \
  "pub-one:csharp pub-one:go .github:swift .github:csharp projects:swift projects:csharp hush-hush:swift hush-hush:csharp" list skip-codeql
answers "list skip-codeql: without a [fleet]" '[repos.pub-one]
skip-codeql = { go = "why" }
[repos.".github"]' "pub-one:go" list skip-codeql
answers "list dependabot: a pair for each ecosystem, private repositories too" '[repos.pub-one]
dependabot = ["nix"]
[repos.".github"]
[private.R_kgHush]
dependabot = ["nix"]' "pub-one:nix hush-hush:nix" list dependabot
answers "compare: [fleet] is no repository's table" "$whole
[fleet]
skip-codeql = { swift = \"why\" }" "repos.toml: 4 tables, 4 repositories: every repository has its table" compare
answers "unlisted: nothing" "$whole" "" unlisted
answers "unlisted: a table of the wrong form is not a table" '[private.R_kgPub1]
[repos.".github"]
[repos.projects]' "pub-one hush-hush" unlisted
finds "a broken file gives no answer to unlisted" '[repos.pub-one]
skip-protection = ""' unlisted "has no reason"
run '[repos.pub-one]
skip-protection = ""
codeql = ["go"]' list codeql
if [ "$rc" -eq 1 ] && [ -z "$out" ]; then ok "a broken file gives no answer to list"; else bad "a broken file gives no answer to list" "exit $rc" "stdout: $out"; fi

# --- what is not a finding: exit 2 ----------------------------------------------

# refuses <name> <stdin> <args...>: exit 2 and nothing on stdout.
refuses() {
  local name="$1" input="$2" rc=0 out
  shift 2
  printf '%s\n' "$whole" > "$REPOS_TOML"
  out="$(printf '%s' "$input" | bash "$script" "$@" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 2 ] && [ -z "$out" ]; then ok "$name"; else bad "$name" "exit $rc, want 2" "stdout: $out"; fi
}
refuses "no command" ""
refuses "an unknown command" "" names
refuses "list without a key" "[]" list
refuses "list with an unknown key" "[]" list skip-protecton
refuses "an empty list of repositories" "[]" compare
refuses "no list at all" "" compare
refuses "a list without ids" '[{"name":"pub-one","visibility":"PUBLIC"}]' unlisted
export REPOS_TOML="$tmp/missing.toml"
rc=0
bash "$script" check >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then ok "a file that is not there"; else bad "a file that is not there" "exit $rc, want 2"; fi
unset REPOS_TOML

# --- repos.toml itself ----------------------------------------------------------

if real="$(bash "$script" check 2>&1)"; then ok "repos.toml has no finding ($real)"; else bad "repos.toml has no finding" "$real"; fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all fleet-repos cases pass"
