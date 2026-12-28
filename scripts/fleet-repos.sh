#!/usr/bin/env bash
# fleet-repos.sh — check repos.toml, compare it with the account's
# repositories, and answer from it what a fleet loop asks. The header of
# repos.toml says what the file holds and which keys there are. Table test:
# tests/fleet-repos.test.sh.
#
#   usage:  fleet-repos.sh check
#           fleet-repos.sh compare    < <repositories>
#           fleet-repos.sh unlisted   < <repositories>
#           fleet-repos.sh list <key> < <repositories>
#           fleet-repos.sh show       < <repositories>
#   stdin:  what `gh repo list <owner> --no-archived --source --limit <n>
#           --json id,name,visibility` prints; more fields do no harm
#   stdout: check, compare: one line that says how much was read
#           unlisted: the names of the repositories without a table
#           list: the names of the repositories that carry <key>. For the key
#           `hold`: the `repo:src-glob` pairs that fleet-held.sh takes. For
#           `dependabot`: `repo:ecosystem` pairs. For `codeql` and
#           `skip-codeql`: `repo:language` pairs, and the second holds the
#           languages that [fleet] leaves out too, for each repository whose
#           own table does not switch them on
#           show: one line for each table: the table, the repository, the keys
#   stderr: one `::error::` line for each finding, with the way to repair it
#   exit:   0  no finding
#           1  check, compare: findings. The others: findings in the file
#              itself, and then nothing is on stdout
#           2  usage, a tool or the file is missing, or stdin is not such a list
#
# Every command checks the file first. `unlisted` and `list` answer on one
# line, separated by spaces.
#
# WHAT MAY BE PRINTED. The log of a fleet loop is public. Every finding, and
# `show`, call a private repository what scripts/private-names.sh calls it, so
# NAME_PRIVATE=1 puts the name back. The answers of `unlisted` and `list` are
# the exception: they hold the names of private repositories, because a loop
# compares them with the names it has. Keep them in a variable of the step.
# Never echo them, and never write them to GITHUB_ENV: the log of the next step
# shows every value that is in it.
#
# WHY THE TEXT IS SCANNED as well as parsed: yq (4.53.3) reads a table or a key
# that is there twice without an error. It merges the tables and keeps the last
# key, so a reason or a hold would be lost without a word. The scan knows the
# two forms of table header that repos.toml uses, and refuses every other form.
#
# REPOS_TOML=<path> reads another file. Needs yq (github.com/mikefarah/yq) and
# jq, and runs on the bash 3.2 of macOS.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
file="${REPOS_TOML:-$(dirname "$here")/repos.toml}"
shown="${file##*/}"

# The keys, by the kind of value they take.
# Each flag key has a reason key that answers the same question with a no.
flag_keys='immutable-releases'
reason_keys='skip-fleet-sync skip-settings skip-token-flip skip-protection skip-immutable-releases'
# The keys whose value has a form of its own.
other_keys='codeql skip-codeql dependabot hold'
# What the default setup of code scanning takes, without `actions`, which every
# public repository has (GitHub's REST docs, "Update a code scanning default setup
# configuration", read 2026-12-28).
codeql_languages='c-cpp csharp go java-kotlin javascript-typescript python ruby swift'
# The ecosystems of Dependabot that a table asks for. fleet-sync adds the others by
# the manifest alone, so a table that names one of them would change nothing.
dependabot_ecosystems='nix'
# The one private repository that public files may name (CONTRIBUTING.md,
# "Measured claims in committed documents").
board=projects

usage() {
  echo "usage: fleet-repos.sh check | { compare | unlisted | list <key> | show } < <repositories.json>" >&2
  echo "  keys: $reason_keys $flag_keys $other_keys" >&2
  exit 2
}
die() { echo "::error::fleet-repos: $1" >&2; exit 2; }

command="${1:-}" key="${2:-}"
case "$command:$#" in
  check:1 | compare:1 | unlisted:1 | show:1) ;;
  list:2) case " $reason_keys $flag_keys $other_keys " in *" $key "*) ;; *) usage ;; esac ;;
  *) usage ;;
esac
for tool in yq jq; do command -v "$tool" >/dev/null || die "$tool is missing"; done
[ -r "$file" ] || die "cannot read $file"
# What a line may call a private repository.
# shellcheck source=scripts/private-names.sh
. "$here/private-names.sh" || exit 2

# finding <line, or 0> <text>
finding() {
  local at="$shown"
  [ "$1" = 0 ] || at="$shown:$1"
  echo "::error::$at: $2" >&2
}

# --- the file ---------------------------------------------------------------

# One row for each table header (`table <line> <kind> <name>`), each key
# (`key <line> <kind> <name> <key>`) and each fault (`fault <line> <text>`). The
# [fleet] table is of the kind `fleet` and has the name `-`.
# A fault in a header gives the line and never the text, which may be a name.
scan="$(awk '
  function fault(text) { print "fault\t" NR "\t" text }
  /^[ \t]*(#|$)/ { next }
  /^[ \t]*\[/ {
    head = $0; sub(/^[ \t]*\[/, "", head)
    kind = head; sub(/\..*$/, "", kind)
    name = substr(head, length(kind) + 2)
    table = "?"
    if (head ~ /^fleet\][ \t]*(#.*)?$/) { kind = "fleet"; name = "-" }
    else if ((kind != "repos" && kind != "private") || !sub(/\][ \t]*(#.*)?$/, "", name)) {
      fault("not a table header this file uses — write [repos.<name>], [private.<id>] for a private repository, or [fleet]"); next
    }
    quoted = (name ~ /^"[^"]*"$/ || name ~ /^\047[^\047]*\047$/)
    if (quoted) name = substr(name, 2, length(name) - 2)
    if (kind == "private" && name !~ /^R_[A-Za-z0-9_-]+$/) {
      fault("a private repository is listed by its GitHub id, which starts with R_, never by its name — write [private.<id>]"); next
    }
    if (name !~ /^[A-Za-z0-9._-]+$/ || (!quoted && name ~ /\./)) {
      fault("not the name of a repository — write [repos.<name>], with quotes around a name that holds a dot"); next
    }
    table = kind "\t" name
    if (table in first) {
      fault("this table is here twice, first on line " first[table] " — merge the two"); next
    }
    first[table] = NR
    print (kind == "fleet" ? "fleet" : "table") "\t" NR "\t" table
    next
  }
  match($0, /^[ \t]*("[^"]*"|\047[^\047]*\047|[A-Za-z0-9_.-]+)[ \t]*=/) {
    key = substr($0, RSTART, RLENGTH - 1)
    gsub(/[ \t"\047]/, "", key)
    if (table == "") { fault("a key above the first table — every key belongs to the table of a repository"); next }
    if (table == "?") next
    if ((table, key) in line) {
      fault("the key `" key "` is in this table twice, first on line " line[table, key] " — keep one"); next
    }
    line[table, key] = NR
    print "key\t" NR "\t" table "\t" key
  }
' "$file")" || die "cannot scan $file"

faults="$(grep '^fault' <<<"$scan")"
if doc="$(yq -p toml -o json '.' "$file" 2>&1)"; then
  # What the parsed file says, judged: `fault <line> <text>` again.
  # shellcheck disable=SC2016  # $scan and the rest are jq's variables
  judged="$(jq -r --arg scan "$scan" --arg reasons "$reason_keys" --arg flags "$flag_keys" \
    --arg others "$other_keys" --arg languages "$codeql_languages" --arg ecosystems "$dependabot_ecosystems" '
    def blank: type != "string" or test("^\\s*$");
    ($scan | split("\n") | map(split("\t"))) as $rows
    | ($rows | map(select(.[0] == "table") | {key: "\(.[2])\t\(.[3])", value: .[1]}) | from_entries) as $tables
    | ($rows | map(select(.[0] == "key") | {key: "\(.[2])\t\(.[3])\t\(.[4])", value: .[1]}) | from_entries) as $keys
    | ($reasons / " ") as $reasons | ($flags / " ") as $flags | ($languages / " ") as $languages
    | ($ecosystems / " ") as $ecosystems
    | def judge_hold:
        if type != "array" or length == 0 or any(.[]; type != "object")
        then "`hold` is a list: hold = [{ src = \"<src-glob>\", reason = \"<reason>\", task = \"<task id>\" }]"
        else .[]
          | ((keys_unsorted - ["src", "reason", "task"])[] | "`hold` has no field `\(.)` — it has src, reason and task"),
            (("src", "reason", "task") as $f | select(.[$f] | blank) | "a `hold` without `\($f)` — write it: a hold names its src glob, its reason and the task that ends it"),
            (select((.src | blank | not) and (.src | test("\\s"))) | "the `src` of a `hold` is one glob without a space — write one entry for each glob")
        end;
      def judge_language($k):
        if . == "actions" then "`\($k)` names `actions`, which every public repository has — take it out"
        elif . as $l | $languages | index([$l]) then empty
        else "`\($k)` names \(tojson), which is no language of CodeQL — the languages are \($languages | join(", "))"
        end;
      def judge_ecosystem:
        if . as $e | $ecosystems | index([$e]) then empty
        else "`dependabot` names \(tojson), which no table asks for — it takes \($ecosystems | join(", ")), and fleet-sync adds the others where the root has their manifest"
        end;
      def judge_names($k; $one; judge_name):
        if type != "array" or length == 0 or any(.[]; type != "string")
        then "`\($k)` is a list of \($one)s: \($k) = [\"<\($one)>\"]"
        else (.[] | judge_name),
             (group_by(.)[] | select(length > 1) | "`\($k)` names `\(.[0])` twice — keep one")
        end;
      def judge_skip_codeql:
        if type != "object" or length == 0
        then "`skip-codeql` gives each language its reason: skip-codeql = { <language> = \"<reason>\" }"
        else to_entries[]
          | (.key | judge_language("skip-codeql")),
            (select(.value | blank) | "`skip-codeql` has no reason for `\(.key)` — its value is the reason: skip-codeql = { \(.key) = \"<reason>\" }")
        end;
      def judge($k):
        if ($reasons | index([$k])) then select(blank) | "`\($k)` has no reason — its value is the reason: \($k) = \"<reason>\""
        elif ($flags | index([$k])) then select(. != true) | "`\($k)` is true or not there — take the key out, or write the reason: skip-\($k) = \"<reason>\""
        elif $k == "hold" then judge_hold
        elif $k == "codeql" then judge_names($k; "language"; judge_language($k))
        elif $k == "dependabot" then judge_names($k; "ecosystem"; judge_ecosystem)
        elif $k == "skip-codeql" then judge_skip_codeql
        else "unknown key `\($k)` — the keys are \($reasons + $flags + ($others / " ") | join(", "))"
        end;
    (. // {}) as $doc
    | [("repos", "private") as $kind | ($doc[$kind] // {}) | keys_unsorted[] | "\($kind)\t\(.)"] as $parsed
    | if ($parsed | length) == 0 then "fault\t0\tholds no table — every repository of the account has one"
      elif ($rows | any(.[0] == "fault") | not) and (($parsed | sort) != ($tables | keys | sort) or has("fleet") != any($rows[]; .[0] == "fleet"))
      then "fault\t0\tyq reads other tables than the table headers show — write each table with a header of its own, and no text of more than one line"
      else
        ((.fleet // {}) | to_entries[] | .key as $k
          | if $k == "skip-codeql" then .value | judge($k)
            else "`\($k)` is no key of [fleet] — it holds skip-codeql, and every other key belongs to the table of a repository"
            end
          | "fault\t\($keys["fleet\t-\t\($k)"] // 0)\t\(.)"),
        ($parsed[] as $t | ($t / "\t") as [$kind, $name] | $doc[$kind][$name]
        | if type != "object" then "fault\t\($tables[$t] // 0)\tnot a table — write [repos.<name>] or [private.<id>]"
          else (to_entries[] | .key as $k | .value | judge($k) | [$k, .]),
              ($flags[] as $f | select(has($f) and has("skip-\($f)"))
                | ["skip-\($f)", "`\($f)` and `skip-\($f)` are both in this table — keep the one that is true"]),
              (.codeql as $yes | select($yes | type == "array") | (.["skip-codeql"] | objects | keys[]) as $l | select($yes | index([$l]))
                | ["skip-codeql", "`\($l)` is in `codeql` and in `skip-codeql` of this table — keep the one that is true"])
            | "fault\t\($keys["\($t)\t\(.[0])"] // $tables[$t] // 0)\t\(.[1])"
          end)
      end
  ' <<<"$doc")" || die "jq cannot judge $file"
elif [ -n "$faults" ]; then
  judged="" # the scan found what yq stops at, and it knows the line
else
  doc="${doc%%$'\n'*}"
  judged="$(printf 'fault\t0\tnot TOML — repair what yq says: %s' "${doc##*"$file': "}")"
fi
faults="$(printf '%s\n%s\n' "$faults" "$judged" | grep '^fault' | sort -u | sort -t "$(printf '\t')" -k2,2n)"
if [ -n "$faults" ]; then
  while IFS=$'\t' read -r _ at text; do finding "$at" "$text"; done <<<"$faults"
  exit 1
fi
if [ "$command" = check ]; then
  echo "$shown: $(grep -c '^table' <<<"$scan") tables, no finding"
  exit 0
fi

# --- the file and the account -------------------------------------------------

[ ! -t 0 ] || usage
# An empty list is a failed read, not an account without repositories.
repos="$(jq -ce 'select(type == "array" and length > 0
  and all(.[]; [.id, .name, .visibility] | all(type == "string" and . != "")))' 2>/dev/null)" \
  || die "stdin is not a list of repositories, or an empty one — pipe in: gh repo list <owner> --no-archived --source --limit <n> --json id,name,visibility"

# ask <jq program>: over the parsed file ($doc), the list ($repos) and the
# headers ($tables: kind, name, line). `own` is the one table a repository may
# have: by name for a public one and the board, by id for any other.
# shellcheck disable=SC2016  # jq's variables
prelude='
  ($scan | split("\n") | map(split("\t") | select(.[0] == "table") | {kind: .[2], name: .[3], line: .[1]})) as $tables
  | def own: if .visibility == "PUBLIC" or .name == $board then {kind: "repos", name} else {kind: "private", name: .id} end;
    def header: if .name | test("[.]") then "[\(.kind).\"\(.name)\"]" else "[\(.kind).\(.name)]" end;
    def repo_of: . as $t | first($repos[] | select((if $t.kind == "repos" then .name else .id end) == $t.name)) // null;
    def listed: own as $o | any($tables[]; {kind, name} == $o);
    def body: $doc[.kind][.name];
  '
ask() {
  jq -nr --argjson doc "$doc" --argjson repos "$repos" --arg scan "$scan" --arg board "$board" --arg key "$key" "$prelude $1" \
    || die "jq cannot read $file beside the list"
}

case "$command" in
  compare)
    # shellcheck disable=SC2016
    rows="$(ask '
      ($tables[] | . as $t | repo_of as $r
        | if $r == null then ["gone", .line, header, "-", "-"]
          elif ($r | own) == {kind, name} then empty
          else ["form", .line, ($r | own | header), $r.name, $r.visibility]
          end),
      ($repos[] | . as $r | select(listed | not)
        | select(any($tables[]; repo_of == $r) | not)
        | ["unlisted", "0", (own | header), .name, .visibility])
      | @tsv')" || exit 2
    if [ -n "$rows" ]; then
      while IFS=$'\t' read -r what at table name visibility; do
        label="$(repo_label "$name" "$visibility")"
        case "$what" in
          unlisted) finding 0 "$label has no table — add $table, and write in it what the repository is left out of and why" ;;
          gone) finding "$at" "$table is no repository of the list: it was archived, deleted or renamed — take the table out, or correct its name" ;;
          form) finding "$at" "the table of $label has the wrong form for its visibility — write $table" ;;
        esac
      done <<<"$rows"
      exit 1
    fi
    # shellcheck disable=SC2016
    ask '"\($tables | length) tables, \($repos | length) repositories: every repository has its table"' | sed "s|^|$shown: |"
    ;;
  unlisted)
    # shellcheck disable=SC2016
    ask '[$repos[] | select(listed | not) | .name] | join(" ")'
    ;;
  list)
    # A private repository that is not in the list has no name to give. The
    # loop does not reach it either, and `compare` reports its table.
    # shellcheck disable=SC2016
    ask '[$tables[] | (if .kind == "repos" then .name else (repo_of | .name? // empty) end) as $name
          | body
          | if $key == "skip-codeql" then (($doc.fleet["skip-codeql"] // {}) + (.["skip-codeql"] // {}) | keys_unsorted) - (.codeql // [])
            else select(has($key)) | .[$key] end
          | if $key == "hold" then .[] | "\($name):\(.src)"
            elif $key == "codeql" or $key == "skip-codeql" or $key == "dependabot" then .[] | "\($name):\(.)"
            else $name end] | join(" ")'
    ;;
  show)
    # shellcheck disable=SC2016
    rows="$(ask '$tables[] | (repo_of // {name: "-", visibility: "PUBLIC"}) as $r
          | [header, $r.name, $r.visibility, (body | keys_unsorted | join(" "))] | @tsv')" || exit 2
    while IFS=$'\t' read -r table name visibility keys; do
      printf '%s\t%s\t%s\n' "$table" "$(repo_label "$name" "$visibility")" "$keys"
    done <<<"$rows"
    ;;
esac
