#!/usr/bin/env bash
# Table-test what the fleet workflows print about a private repository: nothing
# that names it (scripts/private-names.sh). Runs the REAL step text of each
# workflow, taken out of its file, against a stubbed `gh` whose account holds a
# public repository and a private one. Needs bash 4 or newer, jq and yq.
#
# Every answer the stub gives quotes the repository it is about, the way gh
# does: in an error's URL, in the body `gh api` prints on stdout when a call
# fails, in a pull request's title. So a line that lets such text through shows
# the private name here. The cases cannot reach every line of every loop, so
# the last check reads the loops' text for a printed name.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
cd "$root" || exit 1
fails=0

command -v yq >/dev/null || { echo "FAIL - yq is missing"; exit 1; }
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "FAIL - needs bash 4 or newer, this is $BASH_VERSION"; exit 1; }

stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/private-names-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_dir"' EXIT

# The tags and the checksum the audits compare with, so that they get as far as
# the repositories.
GLYPH_TAG="$(bash scripts/glyph-pin-scan.sh < fleet/commit-lint.yml | awk -F'\t' '$1 == "uses" { print $2; exit }')"
FURROW_TAG="$(bash scripts/furrow-pin-scan.sh < fleet/task-lane.yml | awk -F'\t' '$1 == "uses" { print $2; exit }')"
FURROW_SHA="$(sed -nE 's/^ *FURROW_SHA256: *([0-9a-f]{64}) *$/\1/p' .github/workflows/fleet-sync-pat-expiry-reminder.yml)"
export GLYPH_TAG FURROW_TAG FURROW_SHA

# STUB_MODE:
#   works       every call succeeds
#   protected   the default branch refuses a push, everything else succeeds
#   refused     every read succeeds and every write fails
#   unreadable  every call about a repository of the account fails
# Every write is appended to $STUB_WRITES.
cat > "$stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
cmd="${1:-}"; shift
sub=""; case "$cmd" in pr|repo|secret|auth|release) sub="${1:-}"; shift ;; esac
verb=GET; path=""; expr=""; repo=""; raw=0; dest=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    --jq|-q) expr="$2"; shift 2 ;;
    --repo|-R) repo="$2"; shift 2 ;;
    -H) raw=1; shift 2 ;;
    --input) [ "$2" != - ] || cat >/dev/null; shift 2 ;;
    -f|-F|--json|--limit|--state|--head|--base|--title|--body|--branch|--depth) shift 2 ;;
    -*) shift ;;
    *) if [ -z "$path" ]; then path="$1"; elif [ -z "$dest" ]; then dest="$1"; fi; shift ;;
  esac
done
emit() { if [ -n "$expr" ]; then jq -r "$expr" <<<"$1"; else printf '%s\n' "$1"; fi; }
case "$cmd $sub" in
  "api "*) full="${path#repos/}"; name="${full#*/}"; name="${name%%/*}"; rest="${path#repos/*/"$name"}"; rest="${rest#/}" ;;
  "repo clone") name="${path##*/}"; rest="" ;;
  *) name="${repo##*/}"; rest="" ;;
esac
deny() {
  echo "{\"message\":\"no\",\"url\":\"https://api.github.com/repos/akira-toriyama/$name\"}"
  echo "gh: HTTP ${1:-500}: no (https://api.github.com/repos/akira-toriyama/$name)" >&2
  exit 1
}

case "$cmd $sub" in
  "auth token") echo token; exit 0 ;;
  "auth "*) exit 0 ;;
  "repo list")
    emit '[{"id":"R_kgHush","name":"hush-hush","visibility":"PRIVATE","isFork":false,"isEmpty":false,"defaultBranchRef":{"name":"main"}},
           {"id":"R_kgPub1","name":"pub-one","visibility":"PUBLIC","isFork":false,"isEmpty":false,"defaultBranchRef":{"name":"main"}}]'
    exit 0 ;;
  "release view")
    case "$name" in glyph) t="$GLYPH_TAG" ;; furrow) t="$FURROW_TAG" ;; *) t=v2.0.0 ;; esac
    emit "{\"tagName\":\"$t\"}"; exit 0 ;;
esac
case "$path" in users/*) emit '{"id":348594492}'; exit 0 ;; esac
[ "$STUB_MODE" != unreadable ] || case "$name" in hush-hush|pub-one) deny ;; esac

write=0
case "$cmd $sub" in "pr create"|"pr merge"|"pr comment"|"secret set") write=1 ;; esac
[ "$verb" = GET ] || write=1
if [ "$write" -eq 1 ]; then
  echo "$cmd $sub $verb $name $rest" >> "$STUB_WRITES"
  [ "$STUB_MODE" != refused ] || deny 403
  [ "$STUB_MODE:$verb:$rest" != "protected:PATCH:git/refs/heads/main" ] || deny 422
fi

file() { # what the repository holds at a path; its name is in every file
  echo "# $name"
  case "$1" in
    go.mod) printf 'module example.com/%s\n\ngo 1.26\n\ntoolchain go1.26.1\n' "$name" ;;
    go.sum|package.json|app.vars|Info.plist|CLAUDE.md) echo x ;;
    flake.nix) printf '  vendorHash = "sha256-old";\n' ;;
    Package.swift)
      if [ "$name" = sill ]; then echo 'let package = Package(name: "x", platforms: [.macOS(.v26)])'
      else printf 'let package = Package(name: "x", platforms: [.macOS(.v13)],\n  dependencies: [\n    .package(url: "https://github.com/akira-toriyama/sill", from: "1.0.0"),\n  ])\n'; fi ;;
    glyph.toml) [ "$name" = glyph ] || return 1; echo 'schema = 1' ;;
    scripts/repin-vendorhash.sh) echo x ;;
    .github/workflows/release.yml)
      printf 'jobs:\n  r:\n    uses: akira-toriyama/glyph/.github/workflows/release.yml@v0.0.1\n    secrets:\n      K: ${{ secrets.HOMEBREW_TAP_DEPLOY_KEY }}\n' ;;
    .github/workflows/commit-lint.yml)
      printf 'jobs:\n  l:\n    uses: akira-toriyama/glyph/.github/workflows/lint.yml@v0.0.1\n' ;;
    .github/workflows/task-lane.yml)
      printf 'jobs:\n  t:\n    uses: akira-toriyama/furrow/.github/workflows/sync-task-lane.yml@v0.0.1\n' ;;
    .github/*|.vale.ini|docs/*|*.sh) echo old ;;
    *) return 1 ;;
  esac
}
prs='[]'
for pr in "1|glyph-pin/v1.0.1|akira-toriyama|pin (v1.0.0 -> v1.0.1)|false" \
  "2|dependabot/go_modules/x|dependabot[bot]|bump x|false" \
  "3|go-toolchain/go1.26.0|akira-toriyama|raise (go1.26.0 -> go1.26.0)|false" \
  "4|fleet-sync/vale|akira-toriyama|sync|false" \
  "5|dependabot/npm/y|dependabot[bot]|bump y|true"; do
  IFS='|' read -r n head author title draft <<<"$pr"
  prs="$(jq -c --argjson n "$n" --arg head "$head" --arg author "$author" --arg title "$title in $name" --argjson draft "$draft" \
    '. + [{number: $n, headRefName: $head, baseRefName: "main", author: {login: $author}, title: $title, isDraft: $draft,
           mergeStateStatus: "BLOCKED", autoMergeRequest: null, labels: [], headRefOid: "abc"}]' <<<"$prs")"
done

case "$cmd $sub" in
  "pr list") emit "$prs" ;;
  "pr view") emit '{"state":"OPEN","autoMergeRequest":{}}' ;;
  "pr create") echo "https://github.com/akira-toriyama/$name/pull/9" ;;
  "pr "*|"secret set") echo "done on akira-toriyama/$name" ;;
  "repo clone")
    mkdir -p "$dest/scripts" && file flake.nix > "$dest/flake.nix"
    printf 'echo "  vendorHash = new" > flake.nix; echo "re-pinned %s"\n' "$name" > "$dest/scripts/repin-vendorhash.sh" ;;
  "api "*)
    case "$rest" in
      "") emit "{\"visibility\":\"$([ "$name" = pub-one ] && echo public || echo private)\",\"default_branch\":\"main\",\"allow_auto_merge\":true,\"delete_branch_on_merge\":false}" ;;
      git/trees/*) emit '{"truncated":false,"tree":[{"path":".github/workflows/release.yml","mode":"100644","type":"blob"},{"path":".github/workflows/task-lane.yml","mode":"100644","type":"blob"},{"path":".github/workflows/commit-lint.yml","mode":"100644","type":"blob"}]}' ;;
      git/*) emit '{"object":{"sha":"abc"},"tree":{"sha":"abc"},"parents":[{"sha":"def"}],"sha":"abc","ref":"r"}' ;;
      releases/tags/*) emit "{\"assets\":[{\"name\":\"furrow_${FURROW_TAG#v}_linux_amd64.tar.gz\",\"digest\":\"sha256:$FURROW_SHA\"}]}" ;;
      compare/*) emit '{"behind_by":1,"commits":[]}' ;;
      pulls/*/commits) emit "[{\"commit\":{\"author\":{\"name\":\"hub-go-toolchain-bump[bot]\"},\"message\":\"---\nupdated-dependencies:\n- dependency-name: $name\n  update-type: version-update:semver-minor\n...\"}}]" ;;
      pulls/*/files) emit '[{"filename":"go.sum"}]' ;;
      pulls/*) emit '{"state":"closed"}' ;;
      contents/*)
        [ "$verb" = GET ] || { emit '{"sha":"abc"}'; exit 0; }
        p="${rest#contents/}"; p="${p%%\?*}"
        body="$(file "$p")" || deny 404
        if [ "$raw" -eq 1 ]; then printf '%s\n' "$body"
        else emit "$(jq -n --arg c "$(printf '%s\n' "$body" | base64 | tr -d '\n')" '{sha: "abc", content: $c}')"; fi ;;
      *) [ "$verb" != GET ] || deny 404 ;;
    esac ;;
  *) echo "stub gh: unhandled $cmd $sub $verb $path" >&2; exit 64 ;;
esac
STUB
# The Go toolchain list, the one read that is not GitHub's.
cat > "$stub_dir/curl" <<'STUB'
#!/usr/bin/env bash
echo v0.0.1-go1.26.9.linux-amd64
STUB
chmod +x "$stub_dir/gh" "$stub_dir/curl"
export PATH="$stub_dir:$PATH" STUB_WRITES="$stub_dir/writes" FLEET_REPIN_READBACK_DELAY=0

# tables <line>...: the repos.toml that scripts/fleet-repos.sh reads here.
export REPOS_TOML="$stub_dir/repos.toml"
tables() { printf '%s\n' "$@" > "$REPOS_TOML"; }
tables '[repos.pub-one]' '[private.R_kgHush]'

fail() {
  echo "FAIL - $1"
  printf '%s\n' "$got" | grep -n -m 5 -E "${2:-.}" | sed 's/^/       /'
  fails=$((fails + 1))
}
has() { if grep -qE -- "$2" <<<"$got"; then echo "ok   - $1"; else fail "$1 (missing /$2/)"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$got"; then fail "$1 (found /$2/)" "$2"; else echo "ok   - $1"; fi; }

# apply <workflow> <mode>: run the workflow's steps that hold the fleet
# credential, as a scheduled run does. What the log shows lands in $got: what
# the steps print, the step summary, and before each step the values that
# GITHUB_ENV hands it, which the runner prints. The exit of the first step, the
# one with the loop, lands in $rc.
# shellcheck disable=SC2016  # the ${{ }} is the workflow's text
steps='[.jobs[].steps[] | select(.env.GH_TOKEN == "${{ secrets.FLEET_SYNC_PAT }}")]'
apply() {
  local file=".github/workflows/$1.yml" tmp="$stub_dir/run" i n
  rm -rf "$tmp"; mkdir -p "$tmp"; : > "$tmp/env"; : > "$tmp/exits"; : > "$STUB_WRITES"
  n="$(yq "$steps | length" "$file")"
  got="$(
    export STUB_MODE="$2" GH_TOKEN=x OWNER=akira-toriyama EVENT=schedule DRY_RUN='' ONLY_REPO='' SINCE='' \
      WRITE_PAT=x TAP_KEY=x BOT_ID=348594492 GIT_CONFIG_GLOBAL="$tmp/gitconfig" \
      RUNNER_TEMP="$tmp" GITHUB_ENV="$tmp/env" GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary"
    for ((i = 0; i < n; i++)); do
      while IFS='=' read -r key value; do export "$key=$value"; done < "$tmp/env"
      sed 's/^/  env: /' "$tmp/env"
      yq "$steps | .[$i].run" "$file" > "$tmp/step.sh"
      code=0
      bash -e "$tmp/step.sh" 2>&1 || code=$?
      echo "$code" >> "$tmp/exits"
    done
    cat "$tmp/summary" 2>/dev/null
  )"
  rc="$(head -1 "$tmp/exits")"
}

# The workstation runner's own list, so that no workflow on it goes untested.
workflows="$(sed -n "s/^workflows='\(.*\)'$/\1/p" scripts/fleet-run-local.sh)"
for wf in ${workflows:?no list in scripts/fleet-run-local.sh}; do
  case "$wf" in
    fleet-sync) modes='works protected refused unreadable' ;;
    *-audit) modes='works unreadable' ;;
    *) modes='works refused unreadable' ;;
  esac
  for mode in $modes; do
    apply "$wf" "$mode"
    # A run that stopped early prints no name either: the public one must be there.
    has "$wf, $mode: the public repository is named" 'pub-one'
    has "$wf, $mode: the private one is called just that" 'a private repository'
    hasnt "$wf, $mode: the private one is not named" 'hush-hush'
  done
  has "$wf: the log says how to see the names" "bash scripts/fleet-run-local\.sh $wf\$"

  : > "$STUB_WRITES"
  got="$(STUB_MODE=works bash scripts/fleet-run-local.sh "$wf" 2>&1)"
  has "$wf on a workstation: the private repository is named" 'hush-hush'
  if [ -s "$STUB_WRITES" ]; then
    got="$(cat "$STUB_WRITES")"; fail "$wf on a workstation writes nothing"
  else
    echo "ok   - $wf on a workstation writes nothing"
  fi
done

# What a workflow does with repos.toml. A repository without a table is not
# touched and turns the run red; the others are done all the same.
# reads <workflow> <name> <want exit> <the repositories it writes to> <line of repos.toml>...
reads() {
  local wf="$1" name="$1, $2" want="$3" repos="$4" wrote
  shift 4
  tables "$@"
  apply "$wf" works
  wrote="$(grep -oE 'hush-hush|pub-one' "$STUB_WRITES" | sort -u | paste -sd ' ' -)"
  if [ "$rc" -eq "$want" ]; then echo "ok   - $name: exit $want"; else fail "$name: exit $rc, want $want" '::error::'; fi
  if [ "$wrote" = "$repos" ]; then echo "ok   - $name: writes to '$repos'"; else fail "$name: writes to '$wrote', want '$repos'" '::'; fi
  hasnt "$name: the private one is not named" 'hush-hush'
}
reads glyph-pin-rewrite "every repository has its table" 0 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]'
hasnt "a file at a dest of fleet-sync is left to it" 'needs-rewrite: .* \.github/workflows/commit-lint\.yml'
reads glyph-pin-rewrite "a public repository without a table" 1 "hush-hush" '[private.R_kgHush]'
has "the log names it and the table to add" '^::error::repos\.toml: pub-one has no table — add \[repos\.pub-one\]'
has "the done line counts it" '^done: .* skipped=0 unlisted=1 '
reads glyph-pin-rewrite "a private repository without a table" 1 "pub-one" '[repos.pub-one]'
has "the log gives the table to add" '^::error::repos\.toml: a private repository has no table — add \[private\.R_kgHush\]'
reads glyph-pin-rewrite "a table without a repository" 1 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]' '[repos.gone]'
has "the log names the table" '^::error::repos\.toml:3: \[repos\.gone\] is no repository of the list'
reads glyph-pin-rewrite "a private repository that fleet-sync skips" 0 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]' 'skip-fleet-sync = "why"'
has "its file at a dest of fleet-sync is rewritten" 'needs-rewrite: a private repository \.github/workflows/commit-lint\.yml'
hasnt "and that of the other one is not" 'needs-rewrite: .*pub-one \.github/workflows/commit-lint\.yml'
reads glyph-pin-rewrite "a repos.toml with a finding" 1 "" '[repos.pub-one]' '[private.R_kgHush]' 'skip-fleet-sync = ""'

# The stub keeps no file that is written, so the read-back is red here whatever
# repos.toml says. $rc is the exit of the step before it, which writes.
reads fleet-sync "every repository has its table" 0 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]'
has "the read-back reads both" '^read-back: 2 repo\(s\) verified / 2 listed'
reads fleet-sync "a public repository without a table" 1 "hush-hush" '[private.R_kgHush]'
has "the log names it and the table to add" '^::error::repos\.toml: pub-one has no table — add \[repos\.pub-one\]'
has "the done line counts it" '^done: .* failed=0 .* unlisted=1;'
has "the read-back does not count it" '^read-back: 1 repo\(s\) verified / 2 listed'
reads fleet-sync "a private repository without a table" 1 "pub-one" '[repos.pub-one]'
has "the log gives the table to add" '^::error::repos\.toml: a private repository has no table — add \[private\.R_kgHush\]'
reads fleet-sync "a table without a repository" 1 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]' '[repos.gone]'
has "the log names the table" '^::error::repos\.toml:3: \[repos\.gone\] is no repository of the list'
reads fleet-sync "a private repository with skip-fleet-sync" 0 "pub-one" '[repos.pub-one]' '[private.R_kgHush]' 'skip-fleet-sync = "why"'
has "the log says so" '^skip\(excluded\): a private repository$'
has "the read-back does not count it" '^read-back: 1 repo\(s\) verified / 2 listed'
reads fleet-sync "a private repository with a hold" 0 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]' \
  'hold = [{ src = "fleet/vale*", reason = "why", task = "t-0000" }]'
has "the held file is not synced to it" '^hold: a private repository \.vale\.ini$'
hasnt "in no other line either" '^needs-sync: a private repository (\.vale\.ini|\.github/vale/|\.github/workflows/vale\.yml)'
has "the other repository gets it" '^needs-sync: .*pub-one \.vale\.ini$'
has "the read-back counts the five files as held" '^read-back: 2 repo\(s\) verified .* 5 held$'
reads fleet-sync "a repos.toml with a finding" 1 "" '[repos.pub-one]' '[private.R_kgHush]' 'skip-fleet-sync = ""'
has "the read-back does not pass either" '^::error::read-back: could not read repos\.toml'

# The stub keeps no setting, so a run of this one is red with any repos.toml.
# tests/apply-repo-settings.test.sh has the exits.
reads repo-settings-sync "a public repository without a table" 1 "hush-hush" '[private.R_kgHush]'
has "the log names it and the table to add" '^::error::repos\.toml: pub-one has no table — add \[repos\.pub-one\]'
has "the done line counts it" '^done .* unlisted=1 across 1 repo\(s\)'
reads repo-settings-sync "a private repository without a table" 1 "pub-one" '[repos.pub-one]'
has "the log gives the table to add" '^::error::repos\.toml: a private repository has no table — add \[private\.R_kgHush\]'
reads repo-settings-sync "a private repository with skip-settings" 1 "pub-one" '[repos.pub-one]' '[private.R_kgHush]' 'skip-settings = "why"'
has "the log says so" '^skip\(settings\): a private repository carries skip-settings'
# The workflow passes no WITH_*; a run by hand without NAME_PRIVATE=1 may.
export WITH_TOKEN_FLIP=1 WITH_PROTECTION=1 WITH_CODEQL_GO=1 WITH_IMMUTABLE=1
reads repo-settings-sync "a private repository with every other key" 1 "hush-hush pub-one" '[repos.pub-one]' '[private.R_kgHush]' \
  'skip-token-flip = "why"' 'skip-protection = "why"' 'codeql-go = true' 'immutable-releases = true'
has "the log says so" 'skip\(protection\): a private repository carries skip-protection'
unset WITH_TOKEN_FLIP WITH_PROTECTION WITH_CODEQL_GO WITH_IMMUTABLE
tables '[repos.pub-one]' '[private.R_kgHush]'

# With only-repo these two do not read the list, so they ask for the visibility.
for script in fleet-automerge fleet-repin; do
  for mode in works unreadable; do
    got="$(STUB_MODE="$mode" bash "scripts/$script.sh" akira-toriyama hush-hush 2>&1)"
    has "$script, only-repo, $mode: the run reaches the private repository" 'a private repository'
    hasnt "$script, only-repo, $mode: and does not name it" 'hush-hush'
  done
  got="$(STUB_MODE=works bash "scripts/$script.sh" akira-toriyama pub-one 2>&1)"
  has "$script, only-repo: a public repository is named" 'akira-toriyama/pub-one#'
done

got="$(STUB_MODE=works bash scripts/fleet-run-local.sh fleet-sync-pat-expiry-reminder 2>&1)"
has "a workflow outside the list is refused" '^usage: fleet-run-local\.sh'

# A line that prints one of these prints a name, or text that may hold one.
# What the loops do instead is taken out first: text inside unless_private or
# oneline, and the error of a read of glyph or furrow, which are public.
# shellcheck disable=SC2016  # the loops' text, not expansions of this script
got="$(for f in .github/workflows/{fleet-sync,glyph-pin-rewrite,glyph-pin-audit,furrow-pin-audit,platform-floor-audit}.yml \
  scripts/{apply-repo-settings,fleet-automerge,fleet-repin,go-toolchain-bump}.sh; do
  grep -nE '(^|[^[:alnum:]_])(echo|fail|skip|unreadable) ' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' \
    | sed -E 's/\$\((unless_private "\$label"|oneline) "(\$\(([^()]|\([^()]*\))*\)|[^"])*"( [0-9]+)?\)//g
              s/\$\(head -c 200 "\$ref_err"\)//' \
    | grep -E '\$\{?(full|repo|name|R|title|head|url|pr_err|SKIPPED|HELD|UNLISTED|NO_SETTINGS|NO_TOKEN_FLIP|NO_PROTECTION|CODEQL_GO|NO_CODEQL_GO|IMMUTABLE|NO_IMMUTABLE|listing)([^[:alnum:]_]|$)|(cat|head -c [0-9]+) "\$' | sed "s|^|$f:|"
done)"
hasnt "no line of a loop prints a name or unfiltered text" '.'

[ "$fails" -eq 0 ] || { echo "$fails case(s) failed"; exit 1; }
echo "all cases passed"
