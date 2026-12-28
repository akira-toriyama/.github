#!/usr/bin/env bash
# apply-repo-settings.sh — idempotently apply akira-toriyama's recommended GitHub
# settings across the fleet (t-tvzh). The recipe is the one proven on `.github`
# (t-s7me). fleet-sync distributes *files*; THESE are *repo settings*, so they go
# through gh api here instead. The safe baseline is reconciled by machine
# (.github/workflows/repo-settings-sync.yml: daily, and on every push to main that
# touches this script or repos.toml); the WITH_* opt-ins below are run by hand.
#
# WHICH REPOS A SETTING REACHES is in repos.toml, and nowhere here: what a repo is
# left out of and why, and what it opts into. A repo without a table there is not
# read and not written, and the run ends red with the table to add in its log. The
# other repos are done first: the red run holds nothing back.
#
# Two settings are a question that some repos must answer there: CodeQL's languages,
# for each language that a public repo has code in, and immutable releases for one
# whose release.yml calls glyph's release reusable. Every run asks which repos these
# are, with a WITH_* or without, so a new one that nobody decided about turns the
# daily run red (`undecided:`). So does an answer that switches a setting on in a repo
# that cannot have it (`misplaced:`), and a repo whose CodeQL languages are not the
# ones its answers give (`mismatched:`): GitHub adds a language to the default setup by
# itself when the code of a repo starts to have one (docs/repo-settings.md).
#
# Usage:
#   ./apply-repo-settings.sh                 # DRY RUN: report the diff, change nothing
#   APPLY=1 ./apply-repo-settings.sh         # apply the SAFE baseline (7 settings), read each write back
#   APPLY=1 WITH_TOKEN_FLIP=1 ...            # also flip default token -> read, except in a repo with skip-token-flip
#   APPLY=1 WITH_PROTECTION=1 ...            # also require the checks main demonstrably runs: lint, build, bite, and the review gate and repo-policy where their callers are (additive; except in a repo with skip-protection)
#   APPLY=1 WITH_IMMUTABLE=1 ...             # also enable immutable releases in the repos with immutable-releases
#   APPLY=1 WITH_CODEQL=1 ...                # also add and take out CodeQL languages, to match codeql and skip-codeql
#   ONLY=facet APPLY=1 ...                   # limit to one repo (the canary)
#   NAME_PRIVATE=1 ...                       # name the private repos, which are left out by default because the workflow's log is public
#
# Safe baseline (always): delete_branch_on_merge, allow_auto_merge (public repos),
# required_status_checks.strict=false on a protected main (public repos), private
# vuln reporting (public repos), code scanning default setup (CodeQL "actions",
# public repos), Dependabot alerts, Dependabot security updates. Token-flip /
# branch protection / immutable releases / the other CodeQL languages are opt-in
# because they need per-repo judgement.
#
# Contract for every setting, in both modes:
#   - a state this script could not READ is neither compliant nor drifted. It is
#     reported as `unreadable:`, never written to, and fails the run. The old shape
#     read every GET failure as drift: on 2026-09-24 a rate-limited token produced
#     37 repos x 2 false `would:` lines, and in APPLY mode would have PUT/PATCHed
#     every one of them (t-4ghh).
#   - `landed:` means the setting was re-read after the write and HOLDS. A 2xx
#     whose read-back does not show the change is a ::FAILED:: mutation; a
#     read-back that itself cannot read is `unreadable:` (the write was sent,
#     nothing is known). Code scanning is the one asynchronous API here: it is
#     reported `applied:` and confirmed by the next run.
set -uo pipefail

OWNER=akira-toriyama
APPLY="${APPLY:-0}"                       # 0 = dry run
ONLY="${ONLY:-}"
WITH_TOKEN_FLIP="${WITH_TOKEN_FLIP:-0}"
WITH_PROTECTION="${WITH_PROTECTION:-0}"
WITH_IMMUTABLE="${WITH_IMMUTABLE:-0}"
WITH_CODEQL="${WITH_CODEQL:-0}"

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
# What a line may print about a repo: $label, never $R or $full.
# shellcheck source=scripts/private-names.sh
. "$here/private-names.sh" || exit 1

# Tallies across every repo. A fleet-wide run makes hundreds of calls and prints
# hundreds of lines; without them the operator has to read all of it to notice
# that (say) an expired token 403'd every single mutation, or that half the fleet
# was never read at all, and the script would still exit 0 under "done".
failures=0   # mutations that failed, or whose read-back shows the change did not take
landed=0     # mutations re-read after the write and confirmed
async=0      # mutations accepted by the one asynchronous API (code scanning) — not
             # confirmed in this run; a repo that shows up here every day is stuck
drift=0      # mutations a dry run WOULD make
unread=0     # settings this run could not read — reported, never written, and fatal
undecided=0  # questions that a repo must answer in repos.toml and does not — left alone, and fatal
misplaced=0  # opt-ins that repos.toml switches on in a repo that cannot have them — the same
mismatched=0 # repos whose CodeQL languages are not the ones repos.toml gives them — the same
unlisted=0   # repos without a table in repos.toml — neither read nor written, and fatal
examined=0

errf="$(mktemp "${TMPDIR:-/tmp}/apply-repo-settings.XXXXXX")" || exit 1
trap 'rm -f "$errf"' EXIT

# A failed GET is retried once, unless its error is an answer (404) or a
# rate-limited token (not transient at this timescale — retrying only burns
# time). One blip must not turn the daily run red; a run that is red should be
# red for something the next run cannot heal by itself.
transient() { ! grep -qE 'HTTP 404|rate limit' "$errf"; }
# get_field <path> <jq> — the field's value; exit 1 = the GET failed (unreadable).
get_field() {
  local v try
  for try in 1 2; do
    if v=$(gh api "$1" --jq "$2" 2>"$errf"); then printf '%s\n' "$v"; return 0; fi
    transient || return 1
    [ "$try" = 1 ] && sleep 2
  done
  return 1
}
# get_toggle <path> — `on` (2xx) or `off` (404) for the bare-PUT/DELETE toggle
# endpoints (vulnerability-alerts, immutable-releases); exit 1 = any other failure.
get_toggle() {
  local try
  for try in 1 2; do
    if gh api "$1" >/dev/null 2>"$errf"; then echo on; return 0; fi
    if grep -q 'HTTP 404' "$errf"; then echo off; return 0; fi
    transient || return 1
    [ "$try" = 1 ] && sleep 2
  done
  return 1
}
# get_file <path> — the raw file behind a contents endpoint; nothing when the repo
# has no such file (404); exit 1 = any other failure (unreadable).
get_file() {
  local v try
  for try in 1 2; do
    if v=$(gh api -H "Accept: application/vnd.github.raw" "$1" 2>"$errf"); then printf '%s\n' "$v"; return 0; fi
    grep -q 'HTTP 404' "$errf" && return 0
    transient || return 1
    [ "$try" = 1 ] && sleep 2
  done
  return 1
}
# unreadable <what> [<consequence>] — report a state this run could not read.
unreadable() {
  echo "    unreadable: $1 in $label — ${2:-not touched this run} (transient API failure? rate limit?)"
  unread=$((unread + 1))
}

# holds <setting> — the read-back: re-fetch <setting> on $full. 0 = it is in its
# target state now; 1 = it is readable and is NOT; 2 = it could not be read (so
# nothing is known — neither "landed" nor "failed"). `protection` checks that
# every context in $want_ctxs (a JSON array) is required.
holds() {
  local v
  case "$1" in
    delete_branch_on_merge)          v=$(get_field "repos/$full" '.delete_branch_on_merge') || return 2; [ "$v" = "true" ] ;;
    allow_auto_merge)                v=$(get_field "repos/$full" '.allow_auto_merge') || return 2; [ "$v" = "true" ] ;;
    strict)                          v=$(get_field "repos/$full/branches/main/protection/required_status_checks" '.strict') || return 2; [ "$v" = "false" ] ;;
    private-vulnerability-reporting) v=$(get_field "repos/$full/private-vulnerability-reporting" '.enabled') || return 2; [ "$v" = "true" ] ;;
    vulnerability-alerts)            v=$(get_toggle "repos/$full/vulnerability-alerts") || return 2; [ "$v" = "on" ] ;;
    automated-security-fixes)        v=$(get_field "repos/$full/automated-security-fixes" '.enabled') || return 2; [ "$v" = "true" ] ;;
    default_workflow_permissions)    v=$(get_field "repos/$full/actions/permissions/workflow" '.default_workflow_permissions') || return 2; [ "$v" = "read" ] ;;
    immutable-releases)              v=$(get_field "repos/$full/immutable-releases" '.enabled') || return 2; [ "$v" = "true" ] ;;
    protection)
      v=$(get_field "repos/$full/branches/main/protection" '.required_status_checks.contexts // []') || return 2
      jq -e --argjson have "$v" 'all(.[]; . as $c | $have | index($c) != null)' <<<"$want_ctxs" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# run <desc> <setting> <gh api mutation...> — dry-run: report; APPLY: mutate, then
# `holds <setting>` re-reads it. `-` skips the read-back for the one asynchronous
# API (code scanning), which the next run confirms.
run() {
  local desc="$1" setting="$2" hs; shift 2
  if [ "$APPLY" != "1" ]; then
    echo "    would: $desc"
    drift=$((drift + 1))
    return
  fi
  if ! "$@" >/dev/null 2>&1; then
    echo "    ::FAILED:: $desc"
    failures=$((failures + 1))
    return
  fi
  if [ "$setting" = "-" ]; then
    echo "    applied: $desc (asynchronous — the next run reads it back)"
    async=$((async + 1))
    return
  fi
  holds "$setting"; hs=$?
  if [ "$hs" -eq 0 ]; then
    echo "    landed: $desc"
    landed=$((landed + 1))
  elif [ "$hs" -eq 2 ]; then
    unreadable "$desc" "read-back after the write: the call returned 2xx, but this run cannot confirm it"
  else
    echo "    ::FAILED:: $desc — the call returned 2xx but the read-back does not show it"
    failures=$((failures + 1))
  fi
}

in_list() { case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# opted_in <key> <the repos with it> <the repos with skip-<key>> <probe> <what the
# probe finds> — 0 = repos.toml switches the setting on in $R, and the probe confirms
# that $R can have it. Anything else is 1. A finding is an ::error:: line, so that the
# run's annotations name the repo and the key to write. A reason to leave the setting
# out is an answer in any repo, so that it can be written before the change that makes
# the repo one that must answer.
opted_in() {
  local can=off
  in_list "$R" "$3" && return 1
  if [ "$VIS" = PUBLIC ] && ! can=$("$4"); then
    unreadable "whether '$1' needs an answer" "the setting is left alone this run"
    return 1
  fi
  if in_list "$R" "$2"; then
    [ "$can" = on ] && return 0
    echo "::error::misplaced: '$1' is on in repos.toml for $label, which is not $5 — take the key out"
    misplaced=$((misplaced + 1))
  elif [ "$can" = on ]; then
    echo "::error::undecided: $label is $5 — write in its table in repos.toml $1 = true, or skip-$1 = \"<reason>\""
    undecided=$((undecided + 1))
  fi
  return 1
}
# The probe: `on` or `off` for $full; exit 1 = unreadable. opted_in calls it by name,
# which shellcheck does not see: SC2317 in the linter of ubuntu-latest, SC2329 in a
# newer one.
#
# No canonical in fleet/ holds this path. When glyph moves the reusable, no caller
# matches here, and each repo that has the key is a `misplaced:` line.
glyph_release_uses='akira-toriyama/glyph/.github/workflows/release.yml'
# shellcheck disable=SC2329,SC2317
calls_glyph_release() {
  local file
  file=$(get_file "repos/$full/contents/.github/workflows/release.yml") || return 1
  if calls "$glyph_release_uses" <<<"$file"; then echo on; else echo off; fi
}

# languages_of <pairs> — the languages that the `<repo>:<language>` pairs of
# fleet-repos.sh give $R, separated by spaces.
languages_of() {
  local pair found=""
  for pair in $1; do [ "${pair%%:*}" != "$R" ] || found="$found ${pair#*:}"; done
  echo "${found# }"
}
# without <list> <list> — the words of the first list that are not in the second.
without() {
  local word left=""
  for word in $1; do in_list "$word" "$2" || left="$left $word"; done
  echo "${left# }"
}
# commas <list> — the list as a sentence shows it.
commas() { echo "${1// /, }"; }
# CodeQL's languages for the names that GitHub gives the languages of a repo's code. A
# name that is not here is no language of the default setup. What GitHub itself goes by
# when it adds a language is not documented, so this is the nearest reading.
# shellcheck disable=SC2016  # $codeql is a jq variable
codeql_of_code='{"C": "c-cpp", "C++": "c-cpp", "C#": "csharp", "Go": "go",
  "Java": "java-kotlin", "Kotlin": "java-kotlin", "JavaScript": "javascript-typescript",
  "TypeScript": "javascript-typescript", "Python": "python", "Ruby": "ruby", "Swift": "swift"} as $codeql
  | [keys[] | $codeql[.] // empty] | unique | join(" ")'
# The state of a default setup, then its languages. GitHub's schema lets the GET answer
# `javascript` and `typescript` beside `javascript-typescript`, the one name of the three
# that the PATCH and repos.toml take. A setup that is configured and names no language is
# not an answer: read as one, it would be written over with `actions` alone.
# shellcheck disable=SC2016  # $languages is a jq variable
codeql_of_setup='(.languages // [] | map(if . == "javascript" or . == "typescript" then "javascript-typescript" else . end) | unique) as $languages
  | if .state == "configured" and $languages == [] then error("configured, and no language") else "\(.state) \($languages | join(" "))" end'

# required_by_rulesets <repo> — the status-check contexts that active rulesets
# require on that repo's main, one per line; nothing when no ruleset does; exit 1 =
# unreadable. The endpoint answers for the branch across every ruleset, so one read
# is the whole answer.
required_by_rulesets() {
  get_field "repos/$1/rules/branches/main?per_page=100" \
    '.[] | select(.type == "required_status_checks").parameters.required_status_checks[].context'
}

# pushed_checks — the names of the check-runs that a push put on $full's HEAD, one
# per line; exit 1 = unreadable. A check-run does not name the event behind it: the
# workflow run with the same check suite does. One page holds every run, because a
# push starts a workflow once. The check-runs are read page by page: a HEAD with
# matrix jobs and re-runs can carry more than one page of them.
pushed_checks() {
  local sha suites
  sha=$(get_field "repos/$full/commits/HEAD" '.sha') || return 1
  suites=$(get_field "repos/$full/actions/runs?head_sha=$sha&event=push&per_page=100" \
    '[.workflow_runs[].check_suite_id]') || return 1
  gh api --paginate "repos/$full/commits/$sha/check-runs?per_page=100" \
    --jq "$suites as \$push | .check_runs[] | select(.check_suite.id | IN(\$push[])).name" 2>/dev/null
}

# Read the repo list WITHOUT `mapfile`: this script is run by hand, from the dev
# machine, and macOS ships bash 3.2 where mapfile does not exist. It used to abort
# with "mapfile: command not found" followed by "REPOS: unbound variable" — on the
# one platform its operator actually runs it from. (It only worked here because a
# newer bash happened to be earlier in PATH.)
#
# Check the raw text BEFORE building the array, so the array is never empty when
# it is expanded: bash 3.2 treats an empty array as unset under `set -u`.
listing="$(gh repo list "$OWNER" --no-archived --source --limit 200 \
  --json id,name,isFork,visibility -q 'map(select(.isFork==false))')" || listing=""
repo_list="$(jq -r '.[] | "\(.name)\t\(.visibility)"' <<<"$listing" | sort)"
[ -n "$repo_list" ] || { echo "::error:: empty repo list (transient API failure?)"; exit 1; }
REPOS=()
while IFS= read -r repo_line; do
  [ -n "$repo_line" ] || continue
  REPOS+=("$repo_line")
done < <(printf '%s\n' "$repo_list")

# What repos.toml says about them. Each of these variables may hold the name of a
# private repo: test against it, never print it (scripts/fleet-repos.sh). A file
# with a finding of its own answers nothing, and then the run ends here, before the
# first repo: with an empty NO_PROTECTION, WITH_PROTECTION=1 would protect the repos
# that the file leaves out.
with_key() { bash "$here/fleet-repos.sh" list "$1" <<<"$listing"; }
if ! UNLISTED="$(bash "$here/fleet-repos.sh" unlisted <<<"$listing")" \
  || ! NO_SETTINGS="$(with_key skip-settings)" \
  || ! NO_TOKEN_FLIP="$(with_key skip-token-flip)" \
  || ! NO_PROTECTION="$(with_key skip-protection)" \
  || ! CODEQL="$(with_key codeql)" \
  || ! NO_CODEQL="$(with_key skip-codeql)" \
  || ! IMMUTABLE="$(with_key immutable-releases)" \
  || ! NO_IMMUTABLE="$(with_key skip-immutable-releases)"; then
  echo "::error:: could not read repos.toml — nothing was run"
  exit 1
fi
# Its findings, one ::error:: line each with the table to write, are on stderr, so
# they are in the log here, and the run turns red at its end.
differs=0
bash "$here/fleet-repos.sh" compare <<<"$listing" || differs=1

# canonical_uses <file> — the `uses:` line that fleet/<file> gives each repo, without
# its ref. DERIVED from the canonical rather than restated here. The literal that
# used to live at the detector below still named the hub's own commit-lint
# reusable, which #82 repointed at glyph on 2026-07-12 and #111 later deleted —
# so for two weeks every repo failed the match, every repo printed
# "skip(protection)", and WITH_PROTECTION=1 applied nothing while exiting 0.
# Reading the canonical means the next repoint moves this with it.
canonical_uses() {
  awk '$1 == "uses:" && $2 ~ /^akira-toriyama\// { sub(/@.*$/, "", $2); print $2; exit }' "$root/fleet/$1"
}
# calls <uses> — 0 when the workflow on stdin calls that reusable, at any ref. The
# path is escaped for ERE: it is full of dots that would otherwise be wildcards.
# Give it a here-string, never a pipe: grep -q leaves at the match, and under
# pipefail a writer killed by that turns the match into a "no".
calls() { grep -qE "^[[:space:]]*uses:[[:space:]]*${1//./[.]}@"; }

commit_lint_uses="$(canonical_uses commit-lint.yml)"
[ -n "$commit_lint_uses" ] || {
  echo "::error:: could not read the caller \`uses:\` from $root/fleet/commit-lint.yml"
  echo "          without it the protection detector matches nothing and skips the whole fleet silently"
  exit 1
}
# The checks that run on pull requests alone, as `<caller's file>|<context>`.
pr_checks='review-gate.yml|review-gate / gate
repo-policy.yml|repo-policy / repo-policy'
while IFS='|' read -r f _; do
  [ -n "$(canonical_uses "$f")" ] || {
    echo "::error:: could not read the caller \`uses:\` from $root/fleet/$f"
    echo "          without it no repo is seen to carry that caller, and its check is never required"
    exit 1
  }
done <<<"$pr_checks"
protection_matched=0     # repos whose commit-lint caller matched
protection_unmatched=0   # repos whose caller was read and did not match, or that have none

echo "mode: $([ "$APPLY" = 1 ] && echo APPLY || echo DRY-RUN)  token-flip=$WITH_TOKEN_FLIP protection=$WITH_PROTECTION immutable=$WITH_IMMUTABLE codeql=$WITH_CODEQL"
private_hint repo-settings-sync
echo

for line in "${REPOS[@]}"; do
  R="${line%%$'\t'*}"; VIS="${line##*$'\t'}"
  [ -n "$ONLY" ] && [ "$R" != "$ONLY" ] && continue
  label="$(repo_label "$R" "$VIS")"
  stderr_for "$label"
  if in_list "$R" "$UNLISTED"; then
    echo "no-table: $label — NOT examined"
    unlisted=$((unlisted + 1))
    continue
  fi
  if in_list "$R" "$NO_SETTINGS"; then
    echo "skip(settings): $label carries skip-settings in repos.toml"
    continue
  fi
  full="$OWNER/$R"
  examined=$((examined + 1))
  echo "== $label ($VIS) =="

  # 1) auto-delete head branch on merge
  if cur=$(get_field "repos/$full" '.delete_branch_on_merge'); then
    [ "$cur" = "true" ] || run "delete_branch_on_merge=true" delete_branch_on_merge \
      gh api -X PATCH "repos/$full" -F delete_branch_on_merge=true
  else
    unreadable "delete_branch_on_merge"
  fi

  # 1b) allow auto-merge. fleet-automerge.yml arms `gh pr merge --auto` on the bot
  #    pulls below a major and skips whole any repo with this off (t-5t1h). Public
  #    repos only: auto-merge can only arm on a protected branch, and on this plan
  #    a private repo answers 403 ("Upgrade to GitHub Pro") to every protection
  #    endpoint — the setting would hold there (one private repo holds it) but
  #    buy nothing.
  if [ "$VIS" = "PUBLIC" ]; then
    if cur=$(get_field "repos/$full" '.allow_auto_merge'); then
      [ "$cur" = "true" ] || run "allow_auto_merge=true" allow_auto_merge \
        gh api -X PATCH "repos/$full" -F allow_auto_merge=true
    else
      unreadable "allow_auto_merge"
    fi
  else
    echo "    n/a: allow_auto_merge (private repo; auto-merge needs branch protection, and this plan offers none on private repos)"
  fi

  # 1c) required_status_checks.strict=false where main is protected with required
  #    checks. Under strict an armed pull that is BEHIND main stays open for good
  #    (measured, glyph-livefire #99: 150 s past green, no merge) — the fleet's
  #    auto-merge trusts the required checks, not a re-run against the newest main,
  #    and the bot pulls rebase themselves (glyph-pin-rewrite nightly, dependabot on
  #    its own). The reference protection (the PUT template in 6) is strict:false;
  #    six repos carried true by hand. The PATCH carries `strict` ALONE — measured
  #    on glyph-livefire, that leaves the checks (with their app_id) and every other
  #    protection field as they were; the contexts are 6's business. 404 = no
  #    protected main, or one with no required checks: nothing to level. Private
  #    repos: 403 on this plan, as in 1b.
  if [ "$VIS" = "PUBLIC" ]; then
    if cur=$(get_field "repos/$full/branches/main/protection/required_status_checks" '.strict'); then
      [ "$cur" = "false" ] || run "required_status_checks.strict=false (checks preserved)" strict \
        gh api -X PATCH "repos/$full/branches/main/protection/required_status_checks" --input - <<<'{"strict":false}'
    elif grep -q 'HTTP 404' "$errf"; then
      echo "    n/a: required_status_checks.strict (no protected main with required checks in $label)"
    else
      unreadable "required_status_checks.strict"
    fi
  else
    echo "    n/a: required_status_checks.strict (private repo; branch protection is 403 on this plan)"
  fi

  # 2) private vulnerability reporting (public repos only; 404/N-A on private)
  if [ "$VIS" = "PUBLIC" ]; then
    if cur=$(get_field "repos/$full/private-vulnerability-reporting" '.enabled'); then
      [ "$cur" = "true" ] || run "private-vulnerability-reporting=on" private-vulnerability-reporting \
        gh api -X PUT "repos/$full/private-vulnerability-reporting"
    else
      unreadable "private-vulnerability-reporting"
    fi
  else
    echo "    n/a: private vuln reporting (private repo)"
  fi

  # 2b) code scanning default setup, for public repos (a private one needs GitHub
  #    Advanced Security). The baseline is `actions`, the no-build analysis of the
  #    workflow files, and nothing here takes it out. Every other language costs a job
  #    on every pull request, so repos.toml says yes or no to each, and only
  #    WITH_CODEQL=1 adds and takes out languages. Without it this run compares and
  #    writes nothing: GitHub changes the languages by itself, so a repo can leave its
  #    answers on any day. A language without an answer is never taken out.
  #    The PATCH always names the languages: without them GitHub takes every language
  #    it detects. Before the setup is configured, the GET returns the languages it
  #    could have, so `actions` is missing there only in a repo without a workflow.
  yes="$(languages_of "$CODEQL")"
  no="$(languages_of "$NO_CODEQL")"
  cannot="" # why the repo cannot have a language that it says yes to
  if [ "$VIS" != "PUBLIC" ]; then
    echo "    n/a: code scanning default setup (private repo; needs GH Advanced Security)"
    cannot="is not a public repo — take the key out"
  else
    have="" code="" differs_by=""
    if ! cs=$(get_field "repos/$full/code-scanning/default-setup" "$codeql_of_setup"); then
      unreadable "code scanning default setup"
    elif [ "${cs%% *}" != configured ] && ! in_list actions "${cs#* }"; then
      echo "    n/a: code scanning (no 'actions' language detected in $label)"
      cannot="has no workflow, so its code scanning is not set up — add the workflow, or move the languages to skip-codeql until it has one"
    else
      [ "${cs%% *}" != configured ] || have="${cs#* }"
      want="$have"
      if [ "$WITH_CODEQL" = "1" ]; then
        want="$(without "$have" "$no")"
        want="$want $(without "$yes" "$want")"
      else
        extra="$(without "$have" "$(without "$have" "$no")")" # in both
        lacking="$(without "$yes" "$have")"
        differs_by="${extra:+runs $(commas "$extra"), which repos.toml leaves out}"
        [ -z "$lacking" ] || differs_by="${differs_by:+$differs_by, and }does not run $(commas "$lacking"), which repos.toml switches on"
        if [ -n "$differs_by" ]; then
          echo "::error::mismatched: CodeQL in $label $differs_by — run this script with APPLY=1 WITH_CODEQL=1 ONLY=$label, or change codeql and skip-codeql in its table in repos.toml"
          mismatched=$((mismatched + 1))
        fi
      fi
      want="actions $(without "$want" actions)" # last, so that no answer takes it out
      if [ -z "$(without "$want" "$have")$(without "$have" "$want")" ]; then
        [ -n "$differs_by" ] || echo "    ok: code scanning runs [$(commas "$have")] in $label"
      else
        body=$(jq -nc --arg languages "$want" '{state: "configured", languages: ($languages | [splits(" +") | select(. != "")])}')
        run "code scanning in $label: [$(commas "$have")] -> $(jq -r '"[\(.languages | join(", "))]"' <<<"$body")" - \
          gh api -X PATCH "repos/$full/code-scanning/default-setup" --input - <<<"$body"
      fi
    fi
    if ! code=$(get_field "repos/$full/languages" "$codeql_of_code"); then
      unreadable "whether a language of CodeQL needs an answer" "the languages of its code are unknown"
    fi
    open="$(without "$have $(without "$code" "$have")" "actions $yes $no")"
    if [ -n "$open" ]; then
      counted="$(without "$open" "$have")" # in the code, and not in the setup
      echo "::error::undecided: nobody said whether CodeQL analyzes $(commas "$open") in $label — write in its table in repos.toml codeql = [\"<language>\"], or skip-codeql = { <language> = \"<reason>\" }${counted:+. If the last file of $(commas "$counted") was just deleted, write nothing and run this again later: GitHub counts a language for about an hour more}"
      undecided=$((undecided + 1))
    fi
  fi
  if [ -n "$yes" ] && [ -n "$cannot" ]; then
    echo "::error::misplaced: 'codeql' is in repos.toml for $label, which $cannot"
    misplaced=$((misplaced + 1))
  fi

  # 3) Dependabot alerts (toggle endpoint: 204 = on, 404 = off)
  if cur=$(get_toggle "repos/$full/vulnerability-alerts"); then
    [ "$cur" = "on" ] || run "vulnerability-alerts=on" vulnerability-alerts \
      gh api -X PUT "repos/$full/vulnerability-alerts"
  else
    unreadable "vulnerability-alerts"
  fi

  # 4) Dependabot security updates (needs alerts on)
  if cur=$(get_field "repos/$full/automated-security-fixes" '.enabled'); then
    [ "$cur" = "true" ] || run "automated-security-fixes=on" automated-security-fixes \
      gh api -X PUT "repos/$full/automated-security-fixes"
  else
    unreadable "automated-security-fixes"
  fi

  # 5) default workflow GITHUB_TOKEN -> read (opt-in; safe only where every job that
  #    writes declares its own permissions:, so a repo with one that does not carries
  #    skip-token-flip)
  if [ "$WITH_TOKEN_FLIP" = "1" ]; then
    if in_list "$R" "$NO_TOKEN_FLIP"; then
      echo "    skip(token-flip): $label carries skip-token-flip in repos.toml"
    elif cur=$(get_field "repos/$full/actions/permissions/workflow" '.default_workflow_permissions'); then
      [ "$cur" = "read" ] || run "default_workflow_permissions=read, can_approve=false" default_workflow_permissions \
        gh api -X PUT "repos/$full/actions/permissions/workflow" \
          -F default_workflow_permissions=read -F can_approve_pull_request_reviews=false
    else
      unreadable "default_workflow_permissions"
    fi
  fi

  # 6) branch protection: make the repo's required checks required (admin bypass).
  #    "lint / lint" for every repo carrying the fleet's commit-lint caller (the
  #    file fleet-sync distributes: fleet/commit-lint.yml, job `lint` calling
  #    glyph's reusable ⇒ context "lint / lint"). The hub itself never appears
  #    here: fleet-sync skips `.github`, and its hand-maintained
  #    self-commit-lint.yml uses job id `commit-lint` ⇒ a different context.
  #    PLUS the contexts the fleet's own callers produce — `build` (the swift
  #    family's build.yml), `bite / bite` (the go-bite / swift-bite callers,
  #    job id `bite`) and `swift-latest / swift-latest` (fleet/swift-latest.yml,
  #    t-dmjp) — but only where a push put a check-run of that name on the default
  #    branch HEAD (t-jvdr, t-a3s1). The first two were hand-added per repo, so
  #    every new repo opened the same hole: red bite/build PRs that were still
  #    mergeable. The probe is ground truth, not file inference: a required
  #    context that no run produces wedges every PR invisibly (the t-c51t shape),
  #    so we require only what the repo demonstrably runs — a build.yml whose job
  #    never fired on main is exactly the case to skip. The callers run on a push
  #    and on a pull request alike, so a push's check-run stands for the pull
  #    request's. One that was dispatched by hand, or came from a schedule, says
  #    nothing about pull requests: glyph-livefire's `build` is a job of its
  #    dispatch-only e2e-v2.yml, and no pull request there gets one (t-800x).
  #    For already-protected repos we PATCH only the status-check contexts
  #    (preserving enforce_admins / force-push / strict / reviews — a full PUT
  #    would reset allow_force_pushes etc.). For unprotected repos we PUT a fresh
  #    config matching the .github reference. Contexts an active ruleset already
  #    requires, and repos with skip-protection in repos.toml, are skipped. A
  #    caller file or rulesets that cannot be read leave the repo's protection
  #    untouched: the contexts it lacks are unknown without them. A
  #    private repo is n/a, not unreadable: this plan answers 403 to every
  #    protection endpoint there (1b), and the 2026-11-02 dry run read all 7
  #    private repos as "unreadable" and exited 1 over a state that will never
  #    change.
  if [ "$WITH_PROTECTION" = "1" ] && in_list "$R" "$NO_PROTECTION"; then
    echo "    skip(protection): $label carries skip-protection in repos.toml"
  elif [ "$WITH_PROTECTION" = "1" ] && [ "$VIS" != "PUBLIC" ]; then
    echo "    n/a: branch protection (private repo; branch protection is 403 on this plan)"
  elif [ "$WITH_PROTECTION" = "1" ]; then
    if ! cl=$(get_file "repos/$full/contents/.github/workflows/commit-lint.yml"); then
      unreadable "commit-lint caller" "branch protection not touched this run"
    elif ! calls "$commit_lint_uses" <<<"$cl"; then
      protection_unmatched=$((protection_unmatched + 1))
      echo "    skip(protection): no commit-lint caller in $label"
    else
      protection_matched=$((protection_matched + 1))
      wants="lint / lint"
      probed='build
bite / bite
swift-latest / swift-latest'
      if cr=$(pushed_checks); then
        while IFS= read -r p; do
          if grep -qxF "$p" <<<"$cr"; then
            wants=$(printf '%s\n%s' "$p" "$wants")
          fi
        done <<<"$probed"
      else
        echo "    warn: cannot read the check-runs that a push put on $label@HEAD — 'build', 'bite / bite' and 'swift-latest / swift-latest' not considered this run (the next run heals)"
      fi
      # A check of $pr_checks is required where the default branch carries the
      # fleet's caller for it. These checks run on pull requests alone, so HEAD
      # never has a check-run of theirs for the probe above to find. The caller
      # is what gives a pull request its run: none has a path filter, so every
      # pull request gets one. A pull request whose last event is older than the
      # caller has no run yet, and waits on the required check until its next
      # event (a push, or for the gate also a label) starts one.
      while IFS='|' read -r f ctx; do
        if ! caller=$(get_file "repos/$full/contents/.github/workflows/$f"); then
          unreadable "${f%.yml} caller" "branch protection not touched this run"
          wants=""
          break
        elif calls "$(canonical_uses "$f")" <<<"$caller"; then
          wants=$(printf '%s\n%s' "$ctx" "$wants")
        fi
      done <<<"$pr_checks"
      # Rulesets this run could not read are not rulesets that require nothing.
      # Read as such, they get the repo a second, classic protection beside the
      # ruleset: on 2026-12-23 a dry run that lost these reads planned one for
      # zmk-vfx-beacon and zmk-vfx-lantern and exited 0 (t-ry80).
      held=""
      if [ -n "$wants" ] && ! held=$(required_by_rulesets "$full"); then
        unreadable "rulesets" "branch protection not touched this run"
        wants=""
      fi
      need=""
      while IFS= read -r w; do
        [ -n "$w" ] || continue
        if grep -qxF "$w" <<<"$held"; then
          echo "    ok: a ruleset already requires '$w' in $label"
        else
          need="$need$w
"
        fi
      done <<<"$wants"
      if [ -z "$need" ]; then
        : # every wanted context is ruleset-held, or a caller or the rulesets were unreadable
      else
        # An unprotected branch is a 404; anything else is a state this run must
        # not act on — a fresh PUT over protection it merely failed to read would
        # reset force-push / reviews / strict on a repo that had them.
        if prot=$(gh api "repos/$full/branches/main/protection" 2>"$errf"); then :
        elif grep -q 'HTTP 404' "$errf"; then prot=""
        else unreadable "branch protection"; prot="?"
        fi
        if [ "$prot" = "?" ]; then
          :
        elif [ -n "$prot" ]; then
          existing=$(printf '%s' "$prot" | jq -r '(.required_status_checks.contexts // [])[]' 2>/dev/null || true)
          missing=$(printf '%s' "$need" | while IFS= read -r w; do
            [ -n "$w" ] || continue
            grep -qxF "$w" <<<"$existing" || printf '%s\n' "$w"
          done)
          if [ -z "$missing" ]; then
            echo "    ok: branch protection already requires [$(printf '%s' "$need" | sed '/^$/d' | jq -R . | jq -rsc 'join(", ")')]"
          else
            strict=$(printf '%s' "$prot" | jq -r '.required_status_checks.strict // false' 2>/dev/null)
            merged=$(printf '%s\n%s\n' "$existing" "$missing" | sed '/^$/d' | sort -u | jq -R . | jq -sc .)
            patch=$(jq -nc --argjson ctx "$merged" --argjson strict "$strict" '{strict:$strict, contexts:$ctx}')
            want_ctxs="$merged"
            run "protection(PATCH): require [$(printf '%s' "$merged" | jq -r 'join(", ")')] (preserve other settings)" protection \
              gh api -X PATCH "repos/$full/branches/main/protection/required_status_checks" --input - <<<"$patch"
          fi
        else
          ctxs=$(printf '%s' "$need" | sed '/^$/d' | sort -u | jq -R . | jq -sc .)
          body=$(jq -nc --argjson ctx "$ctxs" '{
            required_status_checks:{strict:false, contexts:$ctx},
            enforce_admins:false, required_pull_request_reviews:null, restrictions:null,
            allow_force_pushes:false, allow_deletions:false,
            required_linear_history:false, required_conversation_resolution:false
          }')
          want_ctxs="$ctxs"
          run "protection(PUT new): require [$(printf '%s' "$ctxs" | jq -r 'join(", ")')] (admin bypass, .github template)" protection \
            gh api -X PUT "repos/$full/branches/main/protection" --input - <<<"$body"
        fi
      fi
    fi
  fi

  # 7) immutable releases (opt-in; the repos with `immutable-releases`; release.yml hardened in #47).
  #    Toggle endpoint like vulnerability-alerts: bare PUT enables, DELETE disables —
  #    no body. (`enabled` is a GET-response field, not a writable key → 422.)
  if opted_in immutable-releases "$IMMUTABLE" "$NO_IMMUTABLE" calls_glyph_release "a public repo whose release.yml calls glyph's release reusable" \
    && [ "$WITH_IMMUTABLE" = "1" ]; then
    if cur=$(get_field "repos/$full/immutable-releases" '.enabled'); then
      [ "$cur" = "true" ] || run "immutable-releases=on" immutable-releases \
        gh api -X PUT "repos/$full/immutable-releases"
    else
      unreadable "immutable-releases"
    fi
  fi
done
stderr_for ""

echo
if [ "$APPLY" = "1" ]; then
  echo "done (mode: APPLY): landed=$landed async=$async failed=$failures unreadable=$unread undecided=$undecided misplaced=$misplaced mismatched=$mismatched unlisted=$unlisted across $examined repo(s)"
else
  echo "done (mode: DRY-RUN — NOTHING WAS APPLIED): would=$drift unreadable=$unread undecided=$undecided misplaced=$misplaced mismatched=$mismatched unlisted=$unlisted across $examined repo(s)"
fi

# Fail loud on the two ways this script has silently done nothing.
#
# A detector that matches ZERO repos is the shape of bug that hid here for two
# weeks: it is indistinguishable, in the log, from a fleet that is simply already
# compliant. Every repo carrying a caller is the norm — fleet-sync puts one in all
# of them — so zero matches out of a non-empty candidate list means the caller's
# shape moved, not that the fleet stopped using commit-lint.
rc=0
if [ "$WITH_PROTECTION" = "1" ] && [ "$protection_unmatched" -gt 0 ] && [ "$protection_matched" -eq 0 ]; then
  echo "::error:: WITH_PROTECTION=1 examined $protection_unmatched repo(s) and matched NONE."
  echo "          Expected \`uses: $commit_lint_uses@…\` (read from fleet/commit-lint.yml)."
  echo "          Either the fleet has not been synced with that caller, or the canonical moved again."
  rc=1
fi
if [ "$failures" -gt 0 ]; then
  echo "::error:: $failures mutation(s) FAILED — see the ::FAILED:: lines above."
  rc=1
fi
# Fail loud, not open: a run that could not read a setting must not be green,
# because its green would read as "compliant" for repos it never saw.
if [ "$unread" -gt 0 ]; then
  echo "::error:: $unread setting(s) could not be read — this run says nothing about them (see the unreadable: lines above)."
  rc=1
fi
if [ $((undecided + misplaced + mismatched)) -gt 0 ]; then
  echo "::error:: repos.toml has $undecided question(s) to answer, $misplaced setting(s) switched on where they cannot be, and $mismatched repo(s) whose CodeQL languages are not the ones it gives — see the undecided:, misplaced: and mismatched: lines above. Those settings were left alone."
  rc=1
fi
if [ "$differs" -ne 0 ]; then
  echo "::error:: repos.toml does not match the account — the ::error:: lines about it, at the top of this log, say what to write. $unlisted repo(s) without a table were NOT examined."
  rc=1
fi
# ONLY= is the canary. A name that reaches no repo (a typo, an archived repo, a
# fork, a repo that repos.toml leaves out) must not read as a clean canary over
# zero repos. A repo without a table has its own error above.
if [ -n "$ONLY" ] && [ $((examined + unlisted)) -eq 0 ]; then
  echo "::error:: ONLY=$ONLY reached no repo — nothing was examined (typo? archived? a fork? skip-settings in repos.toml?)."
  rc=1
fi
exit "$rc"
