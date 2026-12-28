#!/usr/bin/env bash
# Table-test scripts/apply-repo-settings.sh — the one script here that mutates
# GitHub state across the whole fleet, and until now the only one with no test at
# all. Runs the REAL script (drift-free) against a stubbed `gh` on PATH.
#
# What this exists to stop, concretely: the branch-protection detector matched a
# `uses:` line naming the hub's OWN commit-lint reusable. #82 repointed the
# canonical caller at glyph's reusable on 2026-07-12 and #111 deleted the hub one
# — after which the detector matched ZERO repos, printed `skip(protection): no
# commit-lint caller` for every one of them, applied nothing, and exited 0. Two
# weeks of fleet runs reported a clean sweep while doing nothing at all. Nothing
# could have caught it: no test, and actionlint does not read scripts/.
#
# The load-bearing move is that the caller fixture below is READ LIVE from
# fleet/commit-lint.yml. Repoint the canonical again and this test follows it; break
# the derivation and it goes red. A hand-copied fixture would have rotted exactly
# the way the detector did.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/apply-repo-settings.sh"
canonical="$root/fleet/commit-lint.yml"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }
[ -f "$canonical" ] || { echo "FAIL - $canonical is missing"; exit 1; }

# Without its own directory there is no stub, and every APPLY=1 below would reach
# the real `gh`.
stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/apply-repo-settings-test.XXXXXX")" || { echo "FAIL - mktemp -d gave no directory for the gh stub"; exit 1; }
trap 'rm -rf "$stub_dir"' EXIT

# A `gh` that answers from files under $STUB_HOME instead of the network.
#   $STUB_HOME/repos                  the account's repositories (name<TAB>VISIBILITY);
#                                     the id of each is R_<name>
#   $STUB_HOME/commit-lint.<name>     that repo's .github/workflows/commit-lint.yml
#                                     (absent = 404, like a repo with no caller)
#   $STUB_HOME/review-gate.<name>, repo-policy.<name>, release.<name>
#                                     the same for those three caller files
#   $STUB_HOME/code.<name>            what GET languages answers for that repo, the
#                                     languages of its code (absent = {}, no code)
#   $STUB_HOME/codeql.<name>          the languages of that repo's default setup,
#                                     separated by spaces (absent = actions)
#   $STUB_HOME/commit-lint-502.<name>, review-gate-502.<name>, repo-policy-502.<name>,
#   $STUB_HOME/release-502.<name>, code-502.<name>, codeql-502.<name>
#                                     present = every GET of that file, or of those
#                                     languages, fails 502; the rest of the repo answers
#   $STUB_HOME/ruleset.<name>         the contexts that repo's ruleset requires on
#                                     main, one per line (absent = no ruleset)
#   $STUB_HOME/rulesets-502.<name>    present = every GET of the rules on that repo's
#                                     main fails 502; the rest of the repo answers
#   $STUB_HOME/fail-mutations         present = every -X call fails (403/expired token)
#   $STUB_HOME/stale-writes           present = every -X call returns 2xx but changes
#                                     nothing (the read-back must catch it)
#   $STUB_HOME/alerts-off.<name>      present = that repo's vulnerability-alerts GET
#                                     404s, i.e. Dependabot alerts are OFF (drift)
#   $STUB_HOME/dbom-off.<name>        present = delete_branch_on_merge is false (drift)
#   $STUB_HOME/automerge-off.<name>   present = allow_auto_merge is false (drift)
#   $STUB_HOME/cs-off.<name>          present = code scanning is not-configured with
#                                     `actions` detected (drift; the async PATCH)
#   $STUB_HOME/unreadable.<name>      present = every GET on that repo fails 403
#                                     (rate limit / degraded token) — no body
#   $STUB_HOME/unreadable-after-write.<name>
#                                     present = the first mutation the stub accepts
#                                     on that repo creates unreadable.<name>: the
#                                     write lands, the read-back cannot read
#   $STUB_HOME/flaky.<name>           present = the NEXT GET on that repo fails 502
#                                     once (the stub removes the marker), then works
#   $STUB_HOME/protection-unreadable.<name>
#                                     present = the branch-protection GET fails 403
#                                     (not the 404 that means "unprotected")
#   $STUB_HOME/protection.<name>      that repo's branch protection JSON (absent =
#                                     404, an unprotected branch; its
#                                     required_status_checks answers the
#                                     sub-endpoint, absent = 404 there)
#   $STUB_HOME/check-runs.<name>      the names of the check-runs that a push put on
#                                     that repo's HEAD, one per line (absent = none)
#   $STUB_HOME/dispatched-check-runs.<name>
#                                     the same for a run dispatched by hand
#   $STUB_HOME/check-runs-fail        present = the check-runs GET fails (transient)
#   $STUB_HOME/runs-fail              present = the GET of the workflow runs fails
#   $STUB_HOME/reads.log              written by the stub: the path of each GET
#   $STUB_HOME/mutations.log          written by the stub: one `VERB path` per -X
#                                     call it accepted (what the script tried to write)
#   $STUB_HOME/bodies.log             written by the stub: `path<TAB>body` per -X
#                                     call that carried an --input body (what the
#                                     script sent, byte for byte)
# A mutation the stub accepts FLIPS its state (alerts-off.<name> is removed, the
# protection body is recorded; a PATCH on required_status_checks merges into what
# is there, as the API leaves an omitted field alone), so the script's read-back
# sees what a real API would — unless stale-writes is present.
cat >"$stub_dir/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
if [ "${1:-}" = "repo" ] && [ "${2:-}" = "list" ]; then
  expr=.
  while [ "$#" -gt 0 ]; do [ "$1" != -q ] || expr="$2"; shift; done
  jq -Rn '[inputs / "\t" | {id: "R_\(.[0])", name: .[0], visibility: .[1], isFork: false}]' "$STUB_HOME/repos" \
    | jq -cr "$expr"
  exit 0
fi
[ "${1:-}" = "api" ] || { echo "stub gh: unhandled command: $*" >&2; exit 64; }
shift
verb=GET; path=""; jqexpr=""; body=""; fields=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) verb="$2"; shift 2 ;;
    -F|-f) fields="$fields $2"; shift 2 ;;
    -H) shift 2 ;;
    --jq) jqexpr="$2"; shift 2 ;;
    --input) [ "$2" = "-" ] && body="$(cat)"; shift 2 ;;
    -*) shift ;;
    *) [ -n "$path" ] || path="$1"; shift ;;
  esac
done
emit() { if [ -n "$jqexpr" ]; then printf '%s' "$1" | jq -r "$jqexpr"; else printf '%s\n' "$1"; fi; }
# repos/<owner>/<name>[/<rest>] — peel the segments one at a time. `${path#repos/*/}`
# looks like it would do this in one step, but for the bare `repos/owner/name` it
# strips through the SECOND slash and leaves the repo name as the "rest".
p="${path#repos/}"; p="${p#*/}"        # <name>[/<rest>]
name="${p%%/*}"
if [ "$p" = "$name" ]; then rest=""; else rest="${p#*/}"; fi
if [ "$verb" != GET ]; then
  [ -e "$STUB_HOME/fail-mutations" ] && exit 1
  echo "$verb $path" >>"$STUB_HOME/mutations.log"
  [ -n "$body" ] && printf '%s\t%s\n' "$path" "$body" >>"$STUB_HOME/bodies.log"
  [ -e "$STUB_HOME/stale-writes" ] && exit 0
  case "$rest" in
    "")
      case " $fields " in *" delete_branch_on_merge=true "*) rm -f "$STUB_HOME/dbom-off.$name" ;; esac
      case " $fields " in *" allow_auto_merge=true "*) rm -f "$STUB_HOME/automerge-off.$name" ;; esac ;;
    vulnerability-alerts)         rm -f "$STUB_HOME/alerts-off.$name" ;;
    code-scanning/default-setup)
      rm -f "$STUB_HOME/cs-off.$name"
      jq -r '.languages | join(" ")' <<<"$body" >"$STUB_HOME/codeql.$name" ;;
    branches/main/protection)
      printf '%s' "$body" | jq -c '{required_status_checks: .required_status_checks}' >"$STUB_HOME/protection.$name" ;;
    branches/main/protection/required_status_checks)
      f="$STUB_HOME/protection.$name"
      [ -f "$f" ] || exit 1
      jq -c --argjson b "$body" '.required_status_checks = ((.required_status_checks // {}) + $b)' "$f" >"$f.next" \
        && mv "$f.next" "$f" ;;
  esac
  [ -e "$STUB_HOME/unreadable-after-write.$name" ] && : >"$STUB_HOME/unreadable.$name"
  exit 0
fi
echo "$path" >>"$STUB_HOME/reads.log"
if [ -e "$STUB_HOME/unreadable.$name" ]; then
  echo "gh: API rate limit exceeded (HTTP 403)" >&2; exit 1
fi
if [ -e "$STUB_HOME/flaky.$name" ]; then
  rm -f "$STUB_HOME/flaky.$name"
  echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1
fi
case "$rest" in
  "")
    dbom=true; aam=true
    [ -e "$STUB_HOME/dbom-off.$name" ] && dbom=false
    [ -e "$STUB_HOME/automerge-off.$name" ] && aam=false
    emit "{\"delete_branch_on_merge\":$dbom,\"allow_auto_merge\":$aam}" ;;
  private-vulnerability-reporting)           emit '{"enabled":true}' ;;
  code-scanning/default-setup)
    if [ -e "$STUB_HOME/codeql-502.$name" ]; then echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; fi
    f="$STUB_HOME/codeql.$name"; languages=actions
    [ ! -f "$f" ] || languages="$(cat "$f")"
    state=configured; [ ! -e "$STUB_HOME/cs-off.$name" ] || state=not-configured
    emit "$(jq -nc --arg state "$state" --arg languages "$languages" '{state: $state, languages: ($languages / " ")}')" ;;
  languages)
    if [ -e "$STUB_HOME/code-502.$name" ]; then echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; fi
    f="$STUB_HOME/code.$name"
    if [ -f "$f" ]; then emit "$(cat "$f")"; else emit '{}'; fi ;;
  vulnerability-alerts)
    if [ -e "$STUB_HOME/alerts-off.$name" ]; then echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi
    exit 0 ;;
  automated-security-fixes)                  emit '{"enabled":true}' ;;
  "rules/branches/main?per_page=100")
    if [ -e "$STUB_HOME/rulesets-502.$name" ]; then echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; fi
    f="$STUB_HOME/ruleset.$name"
    if [ -f "$f" ]; then
      emit "$(jq -Rnc '[{type: "deletion"}, {type: "required_status_checks",
        parameters: {required_status_checks: [inputs | {context: .}]}}]' <"$f")"
    else
      emit '[]'
    fi ;;
  commits/HEAD)                              emit "{\"sha\":\"sha-of-$name\"}" ;;
  # Check suite 1 is the push's and 2 the dispatch's. The API filters by the query.
  "actions/runs?"*)
    [ -e "$STUB_HOME/runs-fail" ] && exit 1
    emit "$(jq -nc --arg q "&${rest#*\?}&" --arg sha "sha-of-$name" '
      [{event: "push", check_suite_id: 1}, {event: "workflow_dispatch", check_suite_id: 2}]
      | {workflow_runs: map(select(.event as $event | $q | contains("&head_sha=\($sha)&")
          and ((contains("&event=") | not) or contains("&event=\($event)&"))))}')" ;;
  commits/HEAD/check-runs*|"commits/sha-of-$name/check-runs"*)
    [ -e "$STUB_HOME/check-runs-fail" ] && exit 1
    f="$STUB_HOME/check-runs.$name"; [ -f "$f" ] || f=/dev/null
    g="$STUB_HOME/dispatched-check-runs.$name"; [ -f "$g" ] || g=/dev/null
    emit "$({ sed 's/^/1 /' "$f"; sed 's/^/2 /' "$g"; } \
      | jq -Rnc '{check_runs: [inputs | {name: .[2:], check_suite: {id: (.[:1] | tonumber)}}]}')" ;;
  branches/main/protection|branches/main/protection/required_status_checks)
    if [ -e "$STUB_HOME/protection-unreadable.$name" ]; then echo "gh: API rate limit exceeded (HTTP 403)" >&2; exit 1; fi
    f="$STUB_HOME/protection.$name"
    [ -f "$f" ] || { echo "gh: Branch not protected (HTTP 404)" >&2; exit 1; }
    if [ "$rest" = branches/main/protection ]; then emit "$(cat "$f")"
    elif jq -e '.required_status_checks != null' "$f" >/dev/null 2>&1; then emit "$(jq -c '.required_status_checks' "$f")"
    else echo "gh: Not Found (HTTP 404)" >&2; exit 1; fi ;;
  contents/.github/workflows/commit-lint.yml|contents/.github/workflows/review-gate.yml|contents/.github/workflows/repo-policy.yml|contents/.github/workflows/release.yml)
    caller="${rest##*/}"; caller="${caller%.*}"
    if [ -e "$STUB_HOME/$caller-502.$name" ]; then echo "gh: Bad Gateway (HTTP 502)" >&2; exit 1; fi
    f="$STUB_HOME/$caller.$name"
    [ -f "$f" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$f" ;;
  *)                                         emit '{}' ;;
esac
STUB
chmod +x "$stub_dir/gh"

# tables ["<name> <line>" ...] — write the repos.toml of this fleet: a table for
# each repository in $STUB_HOME/repos, with the lines given for it.
tables() {
  local name vis arg
  while IFS=$'\t' read -r name vis; do
    if [ "$vis" = PUBLIC ]; then echo "[repos.$name]"; else echo "[private.R_$name]"; fi
    for arg; do [ "${arg%% *}" != "$name" ] || echo "${arg#* }"; done
  done <"$STUB_HOME/repos" >"$STUB_HOME/repos.toml"
}

# run_script [VAR=value ...] — sets OUT (stdout+stderr) and RC. Args are passed
# through `env`, not written as a bare prefix: a VAR=value that arrives via "$@"
# is an ordinary word, and bash would try to execute it as a command. A fleet
# whose case wrote no repos.toml gets one in which nothing differs.
run_script() {
  [ -e "$STUB_HOME/repos.toml" ] || tables
  OUT="$(PATH="$stub_dir:$PATH" env STUB_HOME="$STUB_HOME" REPOS_TOML="$STUB_HOME/repos.toml" "$@" bash "$script" 2>&1)"; RC=$?
}
pass() { echo "ok   - $1"; }
fail() {
  echo "FAIL - $1 (rc=$RC)"
  printf '%s\n' "$OUT" | awk '{ print "       " $0 }'
  fails=$((fails + 1))
}

# A fleet in which `hasit` carries the CANONICAL caller and `lacks` carries none.
STUB_HOME="$stub_dir/fleet-a"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nlacks\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"

run_script WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "skip(protection): no commit-lint caller in lacks" <<<"$OUT" \
  && ! grep -q "skip(protection): no commit-lint caller in hasit" <<<"$OUT"; then
  pass "the canonical caller is detected; a repo without one is skipped"
else
  fail "the canonical caller is detected; a repo without one is skipped"
fi

# The detector must reach the PUT/PATCH decision for the matching repo. In dry-run
# that surfaces as a `would:` line — proof it got past the grep rather than merely
# not printing a skip.
if [ "$RC" -eq 0 ] && grep -q "would: protection(PUT new): require \[lint / lint\]" <<<"$OUT"; then
  pass "a detected caller reaches the protection decision"
else
  fail "a detected caller reaches the protection decision"
fi

# The regression itself: a fleet still on the RETIRED hub reusable matches
# nothing. That must be a loud, non-zero failure, not a clean sweep.
STUB_HOME="$stub_dir/fleet-retired"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\n' >"$STUB_HOME/repos"
cat >"$STUB_HOME/commit-lint.hasit" <<'OLD'
name: commit-lint
on:
  pull_request:
jobs:
  lint:
    uses: akira-toriyama/.github/.github/workflows/commit-lint.yml@v1
OLD

run_script WITH_PROTECTION=1
if [ "$RC" -ne 0 ] && grep -q "matched NONE" <<<"$OUT"; then
  pass "zero detector matches is a loud non-zero failure"
else
  fail "zero detector matches is a loud non-zero failure"
fi

# WITH_PROTECTION off: the zero-match check must stay quiet (it examined nothing).
run_script
if [ "$RC" -eq 0 ] && ! grep -q "matched NONE" <<<"$OUT"; then
  pass "the zero-match check is silent when protection is not requested"
else
  fail "the zero-match check is silent when protection is not requested"
fi

# APPLY mode in which every mutation fails (an expired token) must not report
# success. This is the second half of the same defect class: run() printed
# ::FAILED:: per call, counted nothing, and the script exited 0 regardless.
STUB_HOME="$stub_dir/fleet-403"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"
: >"$STUB_HOME/fail-mutations"

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -ne 0 ] \
  && grep -q "::FAILED::" <<<"$OUT" \
  && grep -qE "[0-9]+ mutation\(s\) FAILED" <<<"$OUT"; then
  pass "APPLY with failing mutations exits non-zero"
else
  fail "APPLY with failing mutations exits non-zero"
fi

# ONLY= must still work — it is how the operator canaries one repo, and the
# fleet-change policy's canary stage depends on it.
STUB_HOME="$stub_dir/fleet-a"
run_script ONLY=lacks
if [ "$RC" -eq 0 ] \
  && grep -q "== lacks (PUBLIC) ==" <<<"$OUT" \
  && ! grep -q "== hasit (PUBLIC) ==" <<<"$OUT"; then
  pass "ONLY= limits the run to one repo"
else
  fail "ONLY= limits the run to one repo"
fi

# The `build`, `bite / bite` and `swift-latest / swift-latest` contexts (t-jvdr,
# t-a3s1, t-dmjp): required ONLY where a push
# put a check-run of that name on the default branch HEAD — ground truth,
# because a required context that no run produces wedges every PR invisibly (the
# t-c51t shape). Both were hand-added per repo; every new repo opened the hole
# again. A private repo is n/a (403 on this plan), never unreadable.
STUB_HOME="$stub_dir/fleet-build"; mkdir -p "$STUB_HOME"
printf 'appish\tPUBLIC\nlibish\tPUBLIC\ngoish\tPUBLIC\nsecretish\tPRIVATE\n' >"$STUB_HOME/repos"
for n in appish libish goish secretish; do cp "$canonical" "$STUB_HOME/commit-lint.$n"; done
printf 'build\nbite / bite\nswift-latest / swift-latest\nAnalyze (actions)\n' >"$STUB_HOME/check-runs.appish"
# libish has runs on HEAD, none of them named `build`, `bite / bite` or
# `swift-latest / swift-latest`.
printf 'test-macos\ntest-linux\n' >"$STUB_HOME/check-runs.libish"
# goish is the Go shape: a bite caller and go-ci, no `build`.
printf 'bite / bite\nci / test (ubuntu-latest)\nlint / lint\n' >"$STUB_HOME/check-runs.goish"
# secretish answers 403 to the protection endpoint, as every private repo does.
: >"$STUB_HOME/protection-unreadable.secretish"

run_script WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "would: protection(PUT new): require \[bite / bite, build, lint / lint, swift-latest / swift-latest\]" <<<"$OUT" \
  && grep -q "would: protection(PUT new): require \[lint / lint\] (admin bypass" <<<"$OUT" \
  && grep -q "would: protection(PUT new): require \[bite / bite, lint / lint\]" <<<"$OUT"; then
  pass "build, bite and swift-latest are required where HEAD demonstrably runs them, and only there"
else
  fail "build, bite and swift-latest are required where HEAD demonstrably runs them, and only there"
fi
if [ "$RC" -eq 0 ] \
  && grep -q "n/a: branch protection (private repo" <<<"$OUT" \
  && ! grep -q "unreadable: branch protection in secretish" <<<"$OUT"; then
  pass "a private repo's protection is n/a, not an unreadable that reds the run"
else
  fail "a private repo's protection is n/a, not an unreadable that reds the run"
fi
rm -f "$STUB_HOME/protection-unreadable.secretish"

# The runs of a workflow dispatched by hand leave check-runs on HEAD too, and no
# pull request gets those: glyph-livefire's `build` is a job of its dispatch-only
# e2e-v2.yml (t-800x). appish has a dispatched `build` beside the push's.
echo build >"$STUB_HOME/dispatched-check-runs.appish"
echo build >"$STUB_HOME/dispatched-check-runs.libish"
run_script WITH_PROTECTION=1 ONLY=libish
if [ "$RC" -eq 0 ] && grep -q "would: protection(PUT new): require \[lint / lint\] (admin bypass" <<<"$OUT"; then
  pass "a check that only a dispatched run put on HEAD is not required"
else
  fail "a check that only a dispatched run put on HEAD is not required"
fi
run_script WITH_PROTECTION=1 ONLY=appish
if [ "$RC" -eq 0 ] \
  && grep -q "would: protection(PUT new): require \[bite / bite, build, lint / lint, swift-latest / swift-latest\]" <<<"$OUT"; then
  pass "a check that a push put on HEAD is required, dispatched as well or not"
else
  fail "a check that a push put on HEAD is required, dispatched as well or not"
fi
rm -f "$STUB_HOME"/dispatched-check-runs.*

# `review-gate / gate` and `repo-policy / repo-policy` are each required where the
# default branch carries the caller fleet-sync distributes (fleet/review-gate.yml,
# fleet/repo-policy.yml), and nowhere else. Both run on pull requests alone, so no
# check-run on HEAD can stand in for the file. libish gets both canonicals, appish
# only repo-policy's; goish gets files at the same paths that call something else.
for c in review-gate repo-policy; do
  cp "$root/fleet/$c.yml" "$STUB_HOME/$c.libish"
  printf 'jobs:\n  %s:\n    uses: someone/else/.github/workflows/%s.yml@v1\n' "$c" "$c" >"$STUB_HOME/$c.goish"
done
cp "$root/fleet/repo-policy.yml" "$STUB_HOME/repo-policy.appish"
run_script WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "would: protection(PUT new): require \[lint / lint, repo-policy / repo-policy, review-gate / gate\] (admin bypass" <<<"$OUT" \
  && grep -q "would: protection(PUT new): require \[bite / bite, build, lint / lint, repo-policy / repo-policy, swift-latest / swift-latest\]" <<<"$OUT" \
  && grep -q "would: protection(PUT new): require \[bite / bite, lint / lint\]" <<<"$OUT" \
  && [ "$(printf '%s' "$OUT" | grep -c "review-gate / gate")" -eq 1 ] \
  && [ "$(printf '%s' "$OUT" | grep -c "repo-policy / repo-policy")" -eq 2 ]; then
  pass "the review gate and repo-policy are each required where the default branch carries the fleet's caller, and only there"
else
  fail "the review gate and repo-policy are each required where the default branch carries the fleet's caller, and only there"
fi
rm -f "$STUB_HOME"/review-gate.* "$STUB_HOME"/repo-policy.*

# Every list and file the detector searches holds its match in the first lines and
# 300 KB behind it. A search fed through a pipe stops at the match, the writer dies
# of SIGPIPE, and pipefail turns the match into "no": the run would skip the repo,
# or leave a check out of what it requires (t-mdk6).
appish_home="$STUB_HOME"
STUB_HOME="$stub_dir/fleet-long"; mkdir -p "$STUB_HOME"
printf 'longish\tPUBLIC\nheldish\tPUBLIC\n' >"$STUB_HOME/repos"
awk 'BEGIN { for (i = 0; i < 20000; i++) print "matrix (" i ")" }' >"$stub_dir/many"
sed 's/^/# /' "$stub_dir/many" >"$stub_dir/many-comments"
cat "$canonical" "$stub_dir/many-comments" >"$STUB_HOME/commit-lint.longish"
cat "$root/fleet/repo-policy.yml" "$stub_dir/many-comments" >"$STUB_HOME/repo-policy.longish"
{ echo build; cat "$stub_dir/many"; } >"$STUB_HOME/check-runs.longish"
{ echo "lint / lint"; cat "$stub_dir/many"; } >"$STUB_HOME/ruleset.longish"
cp "$canonical" "$STUB_HOME/commit-lint.heldish"
{ echo "lint / lint"; cat "$stub_dir/many"; } \
  | jq -Rnc '{required_status_checks: {strict: false, contexts: [inputs]}}' >"$STUB_HOME/protection.heldish"

run_script WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "ok: a ruleset already requires 'lint / lint' in longish" <<<"$OUT" \
  && grep -q "would: protection(PUT new): require \[build, repo-policy / repo-policy\]" <<<"$OUT" \
  && grep -q "ok: branch protection already requires \[lint / lint\]" <<<"$OUT"; then
  pass "a match with 300 KB behind it is found in every caller file and list"
else
  fail "a match with 300 KB behind it is found in every caller file and list"
fi
STUB_HOME="$appish_home"

# A transient failure of either read behind the probe must NOT decide "no build"
# silently: it warns, requires lint alone this run, and leaves build to the next
# (idempotent) run.
for broken in check-runs-fail runs-fail; do
  : >"$STUB_HOME/$broken"
  run_script WITH_PROTECTION=1 ONLY=appish
  if [ "$RC" -eq 0 ] \
    && grep -q "warn: cannot read the check-runs that a push put on appish@HEAD" <<<"$OUT" \
    && grep -q "would: protection(PUT new): require \[lint / lint\] (admin bypass" <<<"$OUT"; then
    pass "an unreadable check-run probe warns instead of silently deciding ($broken)"
  else
    fail "an unreadable check-run probe warns instead of silently deciding ($broken)"
  fi
  rm -f "$STUB_HOME/$broken"
done

# A compliant fleet is a quiet green in both modes: the scheduled reconcile
# (repo-settings-sync.yml) runs APPLY=1 daily, and a run that writes nothing
# must say so under exit 0, not cry wolf.
STUB_HOME="$stub_dir/fleet-clean"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && ! grep -qE "would:|landed:|applied:|::FAILED::" <<<"$OUT" \
  && grep -q "landed=0 async=0 failed=0 unreadable=0" <<<"$OUT" \
  && [ ! -e "$STUB_HOME/mutations.log" ]; then
  pass "APPLY on a compliant fleet writes nothing and stays green"
else
  fail "APPLY on a compliant fleet writes nothing and stays green"
fi

# A drifted repo (a freshly created one, born with Dependabot alerts OFF — the
# t-qsea / t-4ghh shape) is repaired, and `landed:` is the READ-BACK, not the
# 2xx: the stub flips its state on the PUT and the script re-reads it.
STUB_HOME="$stub_dir/fleet-drifted"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nfresh\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"
: >"$STUB_HOME/alerts-off.fresh"

run_script
if [ "$RC" -eq 0 ] \
  && grep -q "would: vulnerability-alerts=on" <<<"$OUT" \
  && grep -q "DRY-RUN — NOTHING WAS APPLIED): would=1 unreadable=0" <<<"$OUT" \
  && [ ! -e "$STUB_HOME/mutations.log" ]; then
  pass "a dry run reports drift, writes nothing, and exits 0 (the operator's preview)"
else
  fail "a dry run reports drift, writes nothing, and exits 0 (the operator's preview)"
fi

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && grep -q "landed: vulnerability-alerts=on" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=0" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/fresh/vulnerability-alerts" ]; then
  pass "APPLY repairs a drifted repo and reads the setting back"
else
  fail "APPLY repairs a drifted repo and reads the setting back"
fi

# The same drift, but the API returns 2xx without changing anything: a 2xx is
# not "applied". The read-back must turn it into a ::FAILED:: and a non-zero exit.
STUB_HOME="$stub_dir/fleet-stale"; mkdir -p "$STUB_HOME"
printf 'fresh\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/alerts-off.fresh"
: >"$STUB_HOME/stale-writes"

run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && grep -q "::FAILED:: vulnerability-alerts=on — the call returned 2xx but the read-back does not show it" <<<"$OUT" \
  && ! grep -q "landed:" <<<"$OUT"; then
  pass "a 2xx whose read-back does not show the change is a FAILED mutation"
else
  fail "a 2xx whose read-back does not show the change is a FAILED mutation"
fi

# A setting the run cannot READ is neither compliant nor drifted. It is reported
# as `unreadable:`, never written to, and fails the run — in BOTH modes. The old
# shape read every failed GET as drift: 37 repos x 2 false `would:` lines under a
# rate-limited token on 2026-09-24, and in APPLY mode a PUT/PATCH on each (t-4ghh).
STUB_HOME="$stub_dir/fleet-unreadable"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nghost\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"
: >"$STUB_HOME/unreadable.ghost"

run_script
if [ "$RC" -ne 0 ] \
  && ! grep -q "would:" <<<"$OUT" \
  && [ "$(printf '%s\n' "$OUT" | grep -c "unreadable: .* in ghost")" -eq 9 ] \
  && grep -q "would=0 unreadable=9" <<<"$OUT" \
  && grep -q "9 setting(s) could not be read" <<<"$OUT"; then
  pass "an unreadable repo is reported per setting, never counted as drift, and fails the dry run"
else
  fail "an unreadable repo is reported per setting, never counted as drift, and fails the dry run"
fi

run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && ! grep -qE "landed:|applied:|::FAILED::" <<<"$OUT" \
  && [ ! -e "$STUB_HOME/mutations.log" ] \
  && grep -q "landed=0 async=0 failed=0 unreadable=9" <<<"$OUT"; then
  pass "APPLY never writes to a setting it could not read"
else
  fail "APPLY never writes to a setting it could not read"
fi

# The read-back has the same three answers as the pre-read. A write that lands
# and is then unreadable (the rate limit runs out mid-run) is `unreadable:`, not
# "::FAILED:: … the read-back does not show it" — that sentence would be false,
# and the tally would say a mutation failed when it did not.
STUB_HOME="$stub_dir/fleet-readback-lost"; mkdir -p "$STUB_HOME"
printf 'fresh\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/alerts-off.fresh"
: >"$STUB_HOME/unreadable-after-write.fresh"

# unreadable=3: the read-back, and the two reads that follow it on the same
# now-unreadable repo: automated-security-fixes and release.yml.
run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && grep -q "unreadable: vulnerability-alerts=on in fresh — read-back after the write: the call returned 2xx" <<<"$OUT" \
  && ! grep -qE "::FAILED::|landed:" <<<"$OUT" \
  && grep -q "landed=0 async=0 failed=0 unreadable=3" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/fresh/vulnerability-alerts" ]; then
  pass "a write whose read-back cannot read is unreadable, not a failed mutation"
else
  fail "a write whose read-back cannot read is unreadable, not a failed mutation"
fi

# One transient failure is retried, not reported: a 502 on the first GET and a
# clean answer on the second is a normal run.
STUB_HOME="$stub_dir/fleet-flaky"; mkdir -p "$STUB_HOME"
printf 'blip\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/flaky.blip"

run_script
if [ "$RC" -eq 0 ] \
  && ! grep -qE "unreadable:|would:" <<<"$OUT" \
  && grep -q "would=0 unreadable=0 undecided=0 misplaced=0 mismatched=0 unlisted=0 across 1 repo(s)" <<<"$OUT"; then
  pass "a single transient GET failure is retried and leaves no trace"
else
  fail "a single transient GET failure is retried and leaves no trace"
fi

# The other baseline drifts, and the one asynchronous write. delete_branch_on_merge
# is read back like the rest; code scanning is `applied:` (the API validates it
# after the PATCH returns) and counted apart, so a repo re-applied every day is
# visible in the summary instead of hiding in a `landed=` it never earned.
STUB_HOME="$stub_dir/fleet-born"; mkdir -p "$STUB_HOME"
printf 'born\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/dbom-off.born"
: >"$STUB_HOME/cs-off.born"

run_script
if [ "$RC" -eq 0 ] \
  && grep -q "would: delete_branch_on_merge=true" <<<"$OUT" \
  && grep -q "would: code scanning in born: \[\] -> \[actions\]" <<<"$OUT" \
  && grep -q "would=2 unreadable=0" <<<"$OUT"; then
  pass "delete_branch_on_merge and code-scanning drift are reported"
else
  fail "delete_branch_on_merge and code-scanning drift are reported"
fi

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && grep -q "landed: delete_branch_on_merge=true" <<<"$OUT" \
  && grep -q "applied: code scanning in born: \[\] -> \[actions\] (asynchronous" <<<"$OUT" \
  && grep -q "landed=1 async=1 failed=0 unreadable=0" <<<"$OUT" \
  && [ "$(sort "$STUB_HOME/mutations.log" | tr '\n' ' ')" = "PATCH repos/akira-toriyama/born PATCH repos/akira-toriyama/born/code-scanning/default-setup " ]; then
  pass "delete_branch_on_merge is read back; the asynchronous code-scanning write is counted apart"
else
  fail "delete_branch_on_merge is read back; the asynchronous code-scanning write is counted apart"
fi

# A private repo gets three of the seven baseline settings; the four that need a
# public repo (private vulnerability reporting, code scanning, and the two
# merge-flow settings — this plan has no branch protection on private repos, so
# auto-merge can never arm there) are n/a, never drift, never written.
STUB_HOME="$stub_dir/fleet-private"; mkdir -p "$STUB_HOME"
printf 'vault\tPRIVATE\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/alerts-off.vault"

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && grep -q "n/a: private vuln reporting (private repo)" <<<"$OUT" \
  && grep -q "n/a: code scanning default setup (private repo" <<<"$OUT" \
  && grep -q "n/a: allow_auto_merge (private repo" <<<"$OUT" \
  && grep -q "n/a: required_status_checks.strict (private repo" <<<"$OUT" \
  && grep -q "landed: vulnerability-alerts=on" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=0" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/vault/vulnerability-alerts" ]; then
  pass "a private repo gets the three settings that apply to it and nothing else"
else
  fail "a private repo gets the three settings that apply to it and nothing else"
fi

# The two merge-flow settings fleet-automerge relies on (t-5t1h): with
# allow_auto_merge off it skips the repo whole, and under required_status_checks
# .strict an armed pull that is BEHIND main stays open for good (measured,
# glyph-livefire #99). The PATCH that lowers strict carries `strict` ALONE — measured
# on glyph-livefire, that leaves the checks (app_id included) and every other
# protection field as they were. `behind` has both drifts; `level` is protected
# and already strict:false; `bare` has no protection at all (a 404 is "nothing to
# level", never drift).
STUB_HOME="$stub_dir/fleet-merge"; mkdir -p "$STUB_HOME"
printf 'behind\tPUBLIC\nlevel\tPUBLIC\nbare\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/automerge-off.behind"
printf '%s' '{"required_status_checks":{"strict":true,"checks":[{"context":"build","app_id":15368},{"context":"lint / lint","app_id":15368}],"contexts":["build","lint / lint"]},"enforce_admins":{"enabled":false}}' \
  >"$STUB_HOME/protection.behind"
printf '%s' '{"required_status_checks":{"strict":false,"checks":[{"context":"lint / lint","app_id":15368}],"contexts":["lint / lint"]}}' \
  >"$STUB_HOME/protection.level"

run_script
if [ "$RC" -eq 0 ] \
  && grep -q "would: allow_auto_merge=true" <<<"$OUT" \
  && grep -q "would: required_status_checks.strict=false (checks preserved)" <<<"$OUT" \
  && grep -q "n/a: required_status_checks.strict (no protected main with required checks in bare)" <<<"$OUT" \
  && grep -q "would=2 unreadable=0 undecided=0 misplaced=0 mismatched=0 unlisted=0 across 3 repo(s)" <<<"$OUT" \
  && [ ! -e "$STUB_HOME/mutations.log" ]; then
  pass "auto-merge off and strict on are drift; a level repo and an unprotected main are quiet"
else
  fail "auto-merge off and strict on are drift; a level repo and an unprotected main are quiet"
fi

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && grep -q "landed: allow_auto_merge=true" <<<"$OUT" \
  && grep -q "landed: required_status_checks.strict=false (checks preserved)" <<<"$OUT" \
  && grep -q "landed=2 async=0 failed=0 unreadable=0" <<<"$OUT" \
  && [ "$(sort "$STUB_HOME/mutations.log" | tr '\n' ' ')" = "PATCH repos/akira-toriyama/behind PATCH repos/akira-toriyama/behind/branches/main/protection/required_status_checks " ] \
  && [ "$(cut -f2 "$STUB_HOME/bodies.log")" = '{"strict":false}' ] \
  && jq -e '.required_status_checks == {strict:false, checks:[{context:"build",app_id:15368},{context:"lint / lint",app_id:15368}], contexts:["build","lint / lint"]}
            and .enforce_admins.enabled == false' "$STUB_HOME/protection.behind" >/dev/null \
  && [ ! -e "$STUB_HOME/automerge-off.behind" ]; then
  pass "strict is lowered by a PATCH carrying strict alone, the checks survive, and both settings are read back"
else
  fail "strict is lowered by a PATCH carrying strict alone, the checks survive, and both settings are read back"
fi

# ONLY= is the canary. A name that matches nothing must not be a clean canary
# over zero repos.
STUB_HOME="$stub_dir/fleet-a"
run_script ONLY=lacsk APPLY=1
if [ "$RC" -ne 0 ] \
  && grep -q "ONLY=lacsk reached no repo" <<<"$OUT" \
  && grep -q "across 0 repo(s)" <<<"$OUT"; then
  pass "ONLY= naming no repo is a loud non-zero, not a clean canary"
else
  fail "ONLY= naming no repo is a loud non-zero, not a clean canary"
fi

# Branch protection (opt-in) has the same contract, and a sharper failure mode:
# a fresh PUT over protection the run merely failed to read would reset
# force-push / reviews / strict on a repo that had them. Only a 404 means
# "unprotected"; anything else is unreadable and untouched.
STUB_HOME="$stub_dir/fleet-protection"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nheld\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.hasit"
cp "$canonical" "$STUB_HOME/commit-lint.held"
: >"$STUB_HOME/protection-unreadable.held"

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -ne 0 ] \
  && grep -q "landed: protection(PUT new): require \[lint / lint\]" <<<"$OUT" \
  && grep -q "unreadable: branch protection in held" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/hasit/branches/main/protection" ] \
  && jq -e '.required_status_checks.contexts == ["lint / lint"]' "$STUB_HOME/protection.hasit" >/dev/null; then
  pass "protection is read back after the PUT, and unreadable protection is never overwritten"
else
  fail "protection is read back after the PUT, and unreadable protection is never overwritten"
fi

# A context is added to protection that is already there: the contexts the repo
# required before are in the PATCH, and nothing but the checks is in it.
STUB_HOME="$stub_dir/fleet-add"; mkdir -p "$STUB_HOME"
printf 'held\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.held"
for c in review-gate repo-policy; do cp "$root/fleet/$c.yml" "$STUB_HOME/$c.held"; done
printf '%s' '{"required_status_checks":{"strict":false,"contexts":["scan / govulncheck","lint / lint","review-gate / gate"]},"enforce_admins":{"enabled":true}}' \
  >"$STUB_HOME/protection.held"

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "landed: protection(PATCH): require" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PATCH repos/akira-toriyama/held/branches/main/protection/required_status_checks" ] \
  && jq -e '(.required_status_checks.contexts | sort) == ["lint / lint","repo-policy / repo-policy","review-gate / gate","scan / govulncheck"]
            and .enforce_admins.enabled' "$STUB_HOME/protection.held" >/dev/null; then
  pass "a missing context is added beside the ones already required, and the rest of the protection stays"
else
  fail "a missing context is added beside the ones already required, and the rest of the protection stays"
fi

# A caller file the run could not read is not a missing caller. Read as one, a
# failed commit-lint read skips the repo, and a failed read of either other caller
# leaves its check out of the required ones: all under exit 0. `nolint`, `nogate`
# and `nopolicy` each lose one caller file to a 502, and `hasit` shows that the
# rest of the run goes on. The missing file (404) is the first case of this table.
STUB_HOME="$stub_dir/fleet-caller-unreadable"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nnolint\tPUBLIC\nnogate\tPUBLIC\nnopolicy\tPUBLIC\n' >"$STUB_HOME/repos"
for n in hasit nolint nogate nopolicy; do
  for c in commit-lint review-gate repo-policy; do cp "$root/fleet/$c.yml" "$STUB_HOME/$c.$n"; done
done
: >"$STUB_HOME/commit-lint-502.nolint"
: >"$STUB_HOME/review-gate-502.nogate"
: >"$STUB_HOME/repo-policy-502.nopolicy"

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -ne 0 ] \
  && grep -q "unreadable: commit-lint caller in nolint" <<<"$OUT" \
  && grep -q "unreadable: review-gate caller in nogate" <<<"$OUT" \
  && grep -q "unreadable: repo-policy caller in nopolicy" <<<"$OUT" \
  && ! grep -q "no commit-lint caller in" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=3" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/hasit/branches/main/protection" ]; then
  pass "a caller file that cannot be read is unreadable, and that repo's protection is not written"
else
  fail "a caller file that cannot be read is unreadable, and that repo's protection is not written"
fi

# Rulesets the run could not read are not rulesets that require nothing. Read as
# such, a repo whose ruleset holds every check gets a classic protection beside it,
# under exit 0. `ruled` has that ruleset and is left alone; `lost` has it too, and
# its read fails 502. `alike` has a ruleset whose one context only begins like the
# wanted one, so the wanted one is still missing there.
STUB_HOME="$stub_dir/fleet-rulesets"; mkdir -p "$STUB_HOME"
printf 'ruled\tPUBLIC\nlost\tPUBLIC\nalike\tPUBLIC\n' >"$STUB_HOME/repos"
for n in ruled lost alike; do cp "$canonical" "$STUB_HOME/commit-lint.$n"; done
for n in ruled lost; do
  for c in review-gate repo-policy; do cp "$root/fleet/$c.yml" "$STUB_HOME/$c.$n"; done
  printf 'lint / lint\npicture-ban / picture-ban\nreview-gate / gate\nrepo-policy / repo-policy\n' >"$STUB_HOME/ruleset.$n"
done
printf 'lint / lint (docs)\n' >"$STUB_HOME/ruleset.alike"
: >"$STUB_HOME/rulesets-502.lost"

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -ne 0 ] \
  && [ "$(printf '%s\n' "$OUT" | grep -c "ok: a ruleset already requires .* in ruled")" -eq 3 ] \
  && grep -q "unreadable: rulesets in lost — branch protection not touched this run" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=1" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/alike/branches/main/protection" ]; then
  pass "rulesets that cannot be read are unreadable, and no classic protection is made beside them"
else
  fail "rulesets that cannot be read are unreadable, and no classic protection is made beside them"
fi

# Which repos a setting reaches is in repos.toml. `kept` and `hasit` carry the same
# callers, so nothing but the key keeps a run from protecting `kept`. The second run
# takes the key away to show that.
STUB_HOME="$stub_dir/fleet-skip"; mkdir -p "$STUB_HOME"
printf 'hasit\tPUBLIC\nkept\tPUBLIC\n' >"$STUB_HOME/repos"
for n in hasit kept; do
  cp "$canonical" "$STUB_HOME/commit-lint.$n"
  cp "$root/fleet/review-gate.yml" "$STUB_HOME/review-gate.$n"
done
tables 'kept skip-protection = "why"'

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -eq 0 ] \
  && grep -q "skip(protection): kept carries skip-protection" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/hasit/branches/main/protection" ]; then
  pass "WITH_PROTECTION=1 leaves a repo with skip-protection alone"
else
  fail "WITH_PROTECTION=1 leaves a repo with skip-protection alone"
fi

tables
run_script WITH_PROTECTION=1 ONLY=kept
if [ "$RC" -eq 0 ] \
  && grep -q "would: protection(PUT new): require \[lint / lint, review-gate / gate\]" <<<"$OUT"; then
  pass "without the key the same repo is protected, so the key is what held it back"
else
  fail "without the key the same repo is protected, so the key is what held it back"
fi

# The other three opt-ins, over two repos in the same state, with go in both setups:
# `marked` takes CodeQL's ruby and immutable releases and is left out of the token
# flip, and `plain` is the other way round.
printf 'jobs:\n  release:\n    uses: akira-toriyama/glyph/.github/workflows/release.yml@v0.0.1\n' >"$stub_dir/release"
STUB_HOME="$stub_dir/fleet-keys"; mkdir -p "$STUB_HOME"
printf 'marked\tPUBLIC\nplain\tPUBLIC\n' >"$STUB_HOME/repos"
for n in marked plain; do
  echo '{"Go": 2, "Ruby": 1, "Nix": 1}' >"$STUB_HOME/code.$n"
  echo 'actions go' >"$STUB_HOME/codeql.$n"
  cp "$stub_dir/release" "$STUB_HOME/release.$n"
done
tables 'marked skip-token-flip = "why"' 'marked codeql = ["go", "ruby"]' 'marked immutable-releases = true' \
  'plain skip-codeql = { go = "why", ruby = "why" }' 'plain skip-immutable-releases = "why"'

run_script WITH_TOKEN_FLIP=1 WITH_CODEQL=1 WITH_IMMUTABLE=1
want="== marked (PUBLIC) ==
would: code scanning in marked: [actions, go] -> [actions, go, ruby]
skip(token-flip): marked carries skip-token-flip in repos.toml
would: immutable-releases=on
== plain (PUBLIC) ==
would: code scanning in plain: [actions, go] -> [actions]
would: default_workflow_permissions=read, can_approve=false"
if [ "$RC" -eq 0 ] \
  && [ "$(grep -oE '(==|would:|skip).*' <<<"$OUT")" = "$want" ]; then
  pass "the token flip, CodeQL's languages and immutable releases follow the keys of repos.toml"
else
  fail "the token flip, CodeQL's languages and immutable releases follow the keys of repos.toml"
fi

# Each opt-in asks for its own key: here no two of them reach the same repos, and
# each repo leaves one of the two questions without an answer.
tables 'marked skip-token-flip = "why"' 'marked skip-immutable-releases = "why"' 'plain codeql = ["go", "ruby"]'
run_script WITH_TOKEN_FLIP=1 WITH_CODEQL=1 WITH_IMMUTABLE=1
if [ "$(grep -oE "skip.*carries|would: (code|imm).*|undecided: (nobody [^—]*|[a-z]+ is a public repo whose)" <<<"$OUT")" = "undecided: nobody said whether CodeQL analyzes go, ruby in marked 
skip(token-flip): marked carries
would: code scanning in plain: [actions, go] -> [actions, go, ruby]
undecided: plain is a public repo whose" ]; then
  pass "each opt-in asks for its own key"
else
  fail "each opt-in asks for its own key"
fi

# Immutable releases are a question that a repo with the file must answer in repos.toml.
# `silent` has the file and no answer. `yes` and `no` have it and answer. `early` has no
# file and says no already. `wrong` says yes, and its release.yml names glyph's reusable
# in a comment and calls another one. `vault` is private, where no file is a question,
# and says yes, to CodeQL as well.
STUB_HOME="$stub_dir/fleet-questions"; mkdir -p "$STUB_HOME"
printf 'silent\tPUBLIC\nyes\tPUBLIC\nno\tPUBLIC\nearly\tPUBLIC\nwrong\tPUBLIC\nvault\tPRIVATE\nmute\tPRIVATE\n' >"$STUB_HOME/repos"
for n in silent yes no vault mute; do cp "$stub_dir/release" "$STUB_HOME/release.$n"; done
for n in vault mute; do echo '{"Go": 1}' >"$STUB_HOME/code.$n"; done
sed 's|uses:.*|uses: someone/else/.github/workflows/release.yml@v1|; s|^jobs:|#   uses: akira-toriyama/glyph/.github/workflows/release.yml@v1\n&|' \
  "$stub_dir/release" >"$STUB_HOME/release.wrong"
: >"$STUB_HOME/alerts-off.silent"
tables 'yes immutable-releases = true' 'wrong immutable-releases = true' 'vault immutable-releases = true' \
  'vault codeql = ["go"]' 'no skip-immutable-releases = "why"' 'early skip-immutable-releases = "why"'

# findings — the landed: lines and the findings of OUT, sorted.
findings() { sed -nE 's/^    (landed: )/\1/p; s/^::error::((misplaced|undecided|mismatched): )/\1/p' <<<"$OUT" | LC_ALL=C sort; }

# The daily run passes no WITH_*. It asks all the same, and applies the baseline.
release_rule="a public repo whose release.yml calls glyph's release reusable"
want="landed: vulnerability-alerts=on
misplaced: 'codeql' is in repos.toml for a private repository, which is not a public repo — take the key out
misplaced: 'immutable-releases' is on in repos.toml for a private repository, which is not $release_rule — take the key out
misplaced: 'immutable-releases' is on in repos.toml for wrong, which is not $release_rule — take the key out
undecided: silent is $release_rule — write in its table in repos.toml immutable-releases = true, or skip-immutable-releases = \"<reason>\""
run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && [ "$(findings)" = "$want" ] \
  && grep -q "landed=1 async=0 failed=0 unreadable=0 undecided=1 misplaced=3 mismatched=0 unlisted=0 across 7 repo(s)" <<<"$OUT" \
  && grep -q "^::error:: repos.toml has 1 question(s) to answer, 3 setting(s) switched on where they cannot be" <<<"$OUT" \
  && ! grep -q "vault\|mute" <<<"$OUT"; then
  pass "a repo that does not answer, and one that says yes where it cannot, are named and end a run without WITH_* red"
else
  fail "a repo that does not answer, and one that says yes where it cannot, are named and end a run without WITH_* red"
fi

rm "$STUB_HOME/mutations.log"
run_script APPLY=1 WITH_CODEQL=1 WITH_IMMUTABLE=1
if [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/yes/immutable-releases" ]; then
  pass "immutable releases are written only where the repo says yes and has the file, and CodeQL never to a private repo"
else
  fail "immutable releases are written only where the repo says yes and has the file, and CodeQL never to a private repo"
fi

# Either finding alone ends the run red.
for n in silent wrong; do
  run_script ONLY="$n"
  if [ "$RC" -ne 0 ]; then pass "one finding is enough ($n)"; else fail "one finding is enough ($n)"; fi
done

# A file the run could not read is not a file that is not there: read as such, it
# would make a repo that says yes a wrong one, and one without an answer a clean one.
for n in yes silent; do
  rm "$STUB_HOME/mutations.log"
  : >"$STUB_HOME/release-502.$n"
  : >"$STUB_HOME/alerts-off.$n"
  run_script APPLY=1 WITH_IMMUTABLE=1 ONLY="$n"
  if [ "$RC" -ne 0 ] \
    && grep -q "unreadable: whether 'immutable-releases' needs an answer in $n — the setting is left alone" <<<"$OUT" \
    && grep -q "failed=0 unreadable=1 undecided=0 misplaced=0" <<<"$OUT" \
    && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/$n/vulnerability-alerts" ]; then
    pass "a file that cannot be read is unreadable, and its setting is not written ($n)"
  else
    fail "a file that cannot be read is unreadable, and its setting is not written ($n)"
  fi
done

# CodeQL's languages are a question for each language that a repo has code in, and the
# answers are compared with GitHub's setting in both directions: GitHub adds a language
# by itself when the code starts to have one. `level` runs what its answers give, with
# swift left out by [fleet]. `grown` runs go against its own no, and swift against that
# of [fleet]. `short` does not run the ruby it says yes to. `both` is wrong both ways.
# `silent` has code in two languages that no answer names, and runs go, which none names
# either. `swifty` overrides [fleet]. `fresh` has no setup yet, and its GET names what
# the setup could have. `web` has one language under the three names that GitHub's schema
# allows for it.
STUB_HOME="$stub_dir/fleet-codeql"; mkdir -p "$STUB_HOME"
printf 'level\tPUBLIC\ngrown\tPUBLIC\nshort\tPUBLIC\nboth\tPUBLIC\nsilent\tPUBLIC\nswifty\tPUBLIC\nfresh\tPUBLIC\nweb\tPUBLIC\n' >"$STUB_HOME/repos"
# holds_code <name> <GET languages> <the languages of its setup>
holds_code() { echo "$2" >"$STUB_HOME/code.$1"; echo "$3" >"$STUB_HOME/codeql.$1"; }
holds_code level '{"Swift": 9, "Go": 5, "Python": 2, "Shell": 1}' 'actions go'
holds_code grown '{"Swift": 9, "Go": 5}' 'actions go swift'
holds_code short '{"Ruby": 9, "Nix": 1}' 'actions'
holds_code both '{"Ruby": 9, "C": 3, "C++": 2}' 'actions c-cpp'
holds_code silent '{"Python": 9, "TypeScript": 5, "JavaScript": 3}' 'actions go'
holds_code swifty '{"Swift": 9}' 'actions swift'
holds_code fresh '{"Go": 9}' 'actions go'
holds_code web '{"TypeScript": 9, "JavaScript": 1}' 'actions javascript javascript-typescript typescript'
: >"$STUB_HOME/cs-off.fresh"
# with_fleet ["<name> <line>" ...] — `tables`, with a [fleet] that leaves swift out.
with_fleet() { tables "$@"; printf '[fleet]\nskip-codeql = { swift = "why" }\n' >>"$STUB_HOME/repos.toml"; }
answers=('level codeql = ["go"]' 'level skip-codeql = { python = "why" }' 'grown skip-codeql = { go = "why" }'
  'short codeql = ["ruby"]' 'both codeql = ["ruby"]' 'both skip-codeql = { c-cpp = "why" }'
  'swifty codeql = ["swift"]' 'fresh codeql = ["go"]' 'web codeql = ["javascript-typescript"]')
with_fleet "${answers[@]}"
repair() { echo "run this script with APPLY=1 WITH_CODEQL=1 ONLY=$1, or change codeql and skip-codeql in its table in repos.toml"; }
want="mismatched: CodeQL in both runs c-cpp, which repos.toml leaves out, and does not run ruby, which repos.toml switches on — $(repair both)
mismatched: CodeQL in fresh does not run go, which repos.toml switches on — $(repair fresh)
mismatched: CodeQL in grown runs go, swift, which repos.toml leaves out — $(repair grown)
mismatched: CodeQL in short does not run ruby, which repos.toml switches on — $(repair short)
undecided: nobody said whether CodeQL analyzes go, javascript-typescript, python in silent — write in its table in repos.toml codeql = [\"<language>\"], or skip-codeql = { <language> = \"<reason>\" }. If the last file of javascript-typescript, python was just deleted, write nothing and run this again later: GitHub counts a language for about an hour more"

run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && [ "$(findings)" = "$want" ] \
  && grep -q "undecided=1 misplaced=0 mismatched=4 unlisted=0 across 8 repo(s)" <<<"$OUT" \
  && grep -q "and 4 repo(s) whose CodeQL languages are not the ones it gives" <<<"$OUT" \
  && ! grep -qE "ok: code scanning .* in (both|grown|short)" <<<"$OUT" \
  && [ "$(cat "$STUB_HOME/bodies.log")" = "repos/akira-toriyama/fresh/code-scanning/default-setup	{\"state\":\"configured\",\"languages\":[\"actions\"]}" ]; then
  pass "a run without WITH_CODEQL names every difference from the answers, and writes nothing but the baseline"
else
  fail "a run without WITH_CODEQL names every difference from the answers, and writes nothing but the baseline"
fi

# Each finding alone ends a run red, and a repo that runs what its answers give is green.
for n in grown short silent; do
  run_script ONLY="$n"
  if [ "$RC" -ne 0 ]; then pass "one difference is enough ($n)"; else fail "one difference is enough ($n)"; fi
done
for n in level swifty web; do
  run_script ONLY="$n"
  if [ "$RC" -eq 0 ] && grep -q "ok: code scanning runs \[actions, " <<<"$OUT"; then
    pass "a repo that runs what its answers give is green ($n)"
  else
    fail "a repo that runs what its answers give is green ($n)"
  fi
done

# WITH_CODEQL=1 makes the setting what the answers give: it adds and takes out, never
# `actions`, and never a language that nobody answered for. A repo without a setup gets
# `actions` and its answers in one write.
: >"$STUB_HOME/cs-off.fresh"
rm "$STUB_HOME/bodies.log"
run_script APPLY=1 WITH_CODEQL=1
if [ "$RC" -ne 0 ] \
  && [ "$(findings)" = "$(grep '^undecided' <<<"$want")" ] \
  && grep -q "async=4 failed=0 unreadable=0 undecided=1 misplaced=0 mismatched=0" <<<"$OUT" \
  && [ "$(sed 's|^repos/akira-toriyama/\([a-z]*\)/code-scanning/default-setup.*"languages":|\1 |' "$STUB_HOME/bodies.log" | LC_ALL=C sort)" = 'both ["actions","ruby"]}
fresh ["actions","go"]}
grown ["actions"]}
short ["actions","ruby"]}' ]; then
  pass "WITH_CODEQL=1 adds and takes out the languages that the answers name, and no other"
else
  fail "WITH_CODEQL=1 adds and takes out the languages that the answers name, and no other"
fi

# With the last answer written, the next daily run finds nothing.
rm "$STUB_HOME/bodies.log"
with_fleet "${answers[@]}" 'silent codeql = ["go"]' 'silent skip-codeql = { python = "why", javascript-typescript = "why" }'
run_script APPLY=1
if [ "$RC" -eq 0 ] && [ -z "$(findings)" ] && [ ! -e "$STUB_HOME/bodies.log" ]; then
  pass "the run after it is green and writes nothing"
else
  fail "the run after it is green and writes nothing"
fi

# A repo without a workflow has no setup, whatever it says yes to: that is no green run.
STUB_HOME="$stub_dir/fleet-codeql-bare"; mkdir -p "$STUB_HOME"
printf 'bare\tPUBLIC\n' >"$STUB_HOME/repos"
holds_code bare '{"Go": 9}' ''
: >"$STUB_HOME/cs-off.bare"
with_fleet 'bare codeql = ["go"]'
for with in 0 1; do
  run_script APPLY=1 WITH_CODEQL="$with"
  if [ "$RC" -ne 0 ] \
    && grep -q "^misplaced: 'codeql' is in repos.toml for bare, which has no workflow" <<<"$(findings)" \
    && grep -q "undecided=0 misplaced=1 mismatched=0" <<<"$OUT" \
    && [ ! -e "$STUB_HOME/bodies.log" ]; then
    pass "a yes in a repo without a workflow ends the run red (WITH_CODEQL=$with)"
  else
    fail "a yes in a repo without a workflow ends the run red (WITH_CODEQL=$with)"
  fi
done

# Languages that could not be read are not languages that are missing: neither read may
# end in a write, a difference or a green run. The other read still asks its question.
# The setup of `empty` is configured and names no language, which is no answer either.
STUB_HOME="$stub_dir/fleet-codeql-unreadable"; mkdir -p "$STUB_HOME"
printf 'nosetup\tPUBLIC\nnocode\tPUBLIC\nwants\tPUBLIC\nempty\tPUBLIC\n' >"$STUB_HOME/repos"
holds_code empty '{}' ''
for n in nosetup nocode wants; do holds_code "$n" '{"Python": 9}' 'actions go'; done
: >"$STUB_HOME/codeql-502.nosetup"
: >"$STUB_HOME/code-502.nocode"
: >"$STUB_HOME/codeql-502.wants"
with_fleet 'wants codeql = ["ruby"]' 'wants skip-codeql = { python = "why" }'
for with in 0 1; do
  run_script APPLY=1 WITH_CODEQL="$with"
  if [ "$RC" -ne 0 ] \
    && grep -q "failed=0 unreadable=4 undecided=2 misplaced=0 mismatched=0" <<<"$OUT" \
    && [ "$(grep -oE "(unreadable|undecided): [^—]* in [a-z]+" <<<"$OUT" | LC_ALL=C sort)" = "undecided: nobody said whether CodeQL analyzes go in nocode
undecided: nobody said whether CodeQL analyzes python in nosetup
unreadable: code scanning default setup in empty
unreadable: code scanning default setup in nosetup
unreadable: code scanning default setup in wants
unreadable: whether a language of CodeQL needs an answer in nocode" ] \
    && [ ! -e "$STUB_HOME/bodies.log" ]; then
    pass "languages that cannot be read are unreadable, and nothing is written (WITH_CODEQL=$with)"
  else
    fail "languages that cannot be read are unreadable, and nothing is written (WITH_CODEQL=$with)"
  fi
done

# A repo that repos.toml leaves out whole is not read, and it is no canary either.
STUB_HOME="$stub_dir/fleet-out"; mkdir -p "$STUB_HOME"
printf 'fresh\tPUBLIC\nout\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/alerts-off.fresh"
: >"$STUB_HOME/alerts-off.out"
tables 'out skip-settings = "why"'

run_script APPLY=1
if [ "$RC" -eq 0 ] \
  && grep -q "skip(settings): out carries skip-settings" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=0 undecided=0 misplaced=0 mismatched=0 unlisted=0 across 1 repo(s)" <<<"$OUT" \
  && ! grep -q "/out" "$STUB_HOME/reads.log" "$STUB_HOME/mutations.log"; then
  pass "a repo with skip-settings is neither read nor written"
else
  fail "a repo with skip-settings is neither read nor written"
fi

run_script ONLY=out
if [ "$RC" -ne 0 ] && grep -q "ONLY=out reached no repo" <<<"$OUT"; then
  pass "ONLY= naming a repo with skip-settings is not a clean canary"
else
  fail "ONLY= naming a repo with skip-settings is not a clean canary"
fi

# A repo without a table: nobody has said yet what it is left out of. It is neither
# read nor written, it is counted, and the run is red once the others are done.
STUB_HOME="$stub_dir/fleet-unlisted"; mkdir -p "$STUB_HOME"
printf 'fresh\tPUBLIC\nborn\tPUBLIC\nvault\tPRIVATE\n' >"$STUB_HOME/repos"
for n in fresh born vault; do : >"$STUB_HOME/alerts-off.$n"; done
printf '[repos.fresh]\n' >"$STUB_HOME/repos.toml"

run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && grep -q "^::error::repos.toml: born has no table — add \[repos.born\]" <<<"$OUT" \
  && grep -q "^::error::repos.toml: a private repository has no table — add \[private.R_vault\]" <<<"$OUT" \
  && grep -q "no-table: born — NOT examined" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=0 undecided=0 misplaced=0 mismatched=0 unlisted=2 across 1 repo(s)" <<<"$OUT" \
  && ! grep -q "/born\|/vault" "$STUB_HOME/reads.log" \
  && [ "$(cat "$STUB_HOME/mutations.log")" = "PUT repos/akira-toriyama/fresh/vulnerability-alerts" ]; then
  pass "a repo without a table is left alone and counted, and the run ends red after the others"
else
  fail "a repo without a table is left alone and counted, and the run ends red after the others"
fi

run_script ONLY=born
if [ "$RC" -ne 0 ] \
  && grep -q "unlisted=1 across 0 repo(s)" <<<"$OUT" \
  && ! grep -q "reached no repo" <<<"$OUT"; then
  pass "ONLY= naming a repo without a table is red for the missing table"
else
  fail "ONLY= naming a repo without a table is red for the missing table"
fi

# The other way round: a table whose repo is gone.
STUB_HOME="$stub_dir/fleet-gone"; mkdir -p "$STUB_HOME"
printf 'fresh\tPUBLIC\n' >"$STUB_HOME/repos"
: >"$STUB_HOME/alerts-off.fresh"
printf '[repos.fresh]\n[repos.retired]\n' >"$STUB_HOME/repos.toml"

run_script APPLY=1
if [ "$RC" -ne 0 ] \
  && grep -q "^::error::repos.toml:2: \[repos.retired\] is no repository of the list" <<<"$OUT" \
  && grep -q "landed=1 async=0 failed=0 unreadable=0 undecided=0 misplaced=0 mismatched=0 unlisted=0 across 1 repo(s)" <<<"$OUT"; then
  pass "a table without a repo turns the run red after the repos are done"
else
  fail "a table without a repo turns the run red after the repos are done"
fi

# A repos.toml with a finding of its own answers nothing. Read as an empty answer,
# it would give WITH_PROTECTION=1 every repo that the file leaves out.
STUB_HOME="$stub_dir/fleet-broken"; mkdir -p "$STUB_HOME"
printf 'kept\tPUBLIC\n' >"$STUB_HOME/repos"
cp "$canonical" "$STUB_HOME/commit-lint.kept"
tables 'kept skip-protection = ""'

run_script APPLY=1 WITH_PROTECTION=1
if [ "$RC" -ne 0 ] \
  && grep -q "skip-protection. has no reason" <<<"$OUT" \
  && grep -q "could not read repos.toml — nothing was run" <<<"$OUT" \
  && [ ! -e "$STUB_HOME/reads.log" ] && [ ! -e "$STUB_HOME/mutations.log" ]; then
  pass "a repos.toml with a finding stops the run before the first repo"
else
  fail "a repos.toml with a finding stops the run before the first repo"
fi

[ "$fails" -eq 0 ] || { echo "$fails apply-repo-settings case(s) failed"; exit 1; }
echo "all apply-repo-settings cases passed"
