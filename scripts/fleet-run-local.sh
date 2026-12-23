#!/usr/bin/env bash
# Run a fleet workflow's loop on a workstation, reading only, with the private
# repositories named. The public log of such a workflow says "a private
# repository" (scripts/private-names.sh); this says which one.
#
#   usage:  fleet-run-local.sh <workflow> [<only-repo>]
#           the workflow is one of the names in the list below, without .yml
#   stdout: what the workflow prints, with the names
#   exit:   the first non-zero exit of the workflow's steps, or 0; 2 usage, or
#           a tool is missing
#
# WHAT RUNS is the text of the workflow file in this checkout: every step whose
# GH_TOKEN is FLEET_SYNC_PAT, in order, with gh's own token in its place. So
# this has no copy of a loop to keep level. Nothing is written: a workflow that
# can write gets the inputs of a dry-run dispatch, and the audits only read.
# fleet-sync's read-back runs here after the dry run too, which it does not do
# in the workflow, because it is what names a repository that is stale.
#
# THE LIST is by hand on purpose. A workflow joins it when somebody has checked
# that a dry run of it writes nothing.
set -uo pipefail

workflows='commit-identity-audit fleet-automerge fleet-repin fleet-sync furrow-pin-audit glyph-pin-audit glyph-pin-rewrite go-toolchain-bump platform-floor-audit repo-settings-sync'

workflow="${1:-}"
case " $workflows " in
  *" ${workflow:-none} "*) ;;
  *)
    echo "usage: fleet-run-local.sh <workflow> [<only-repo>]" >&2
    echo "  workflows: $workflows" >&2
    exit 2 ;;
esac
# The loops use mapfile, which the bash 3.2 of macOS does not have.
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "fleet-run-local.sh: needs bash 4 or newer, this is $BASH_VERSION" >&2; exit 2; }
command -v yq >/dev/null || { echo "fleet-run-local.sh: needs yq (github.com/mikefarah/yq) to read the workflow file" >&2; exit 2; }

cd "$(dirname "$0")/.." || exit 2
file=".github/workflows/$workflow.yml"

work="$(mktemp -d "${TMPDIR:-/tmp}/fleet-run-local.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT
token="$(gh auth token)" || { echo "fleet-run-local.sh: gh has no token — run: gh auth login" >&2; exit 2; }

export RUNNER_TEMP="$work" GITHUB_ENV="$work/env" GITHUB_OUTPUT="$work/output" GITHUB_STEP_SUMMARY="$work/summary"
# Two of the workflows call `gh auth setup-git`, which writes to the global git
# configuration: give it one that goes away.
export GIT_CONFIG_GLOBAL="$work/gitconfig"
: > "$GITHUB_ENV"

# shellcheck disable=SC2016  # the ${{ }} is the workflow's text, not a shell expansion
steps='[.jobs[].steps[] | select(.env.GH_TOKEN == "${{ secrets.FLEET_SYNC_PAT }}")]'
count="$(yq "$steps | length" "$file")" || exit 2
[ "$count" -gt 0 ] || { echo "fleet-run-local.sh: $file has no step that uses FLEET_SYNC_PAT" >&2; exit 2; }

result=0
for ((i = 0; i < count; i++)); do
  # The step's own environment: a literal as it is, an expression as empty.
  while IFS='=' read -r key value; do
    # shellcheck disable=SC2016  # the workflow's text again
    case "$value" in *'${{'*) value="" ;; esac
    export "$key=$value"
  done < <(yq "$steps | .[$i].env | to_entries | .[] | .key + \"=\" + .value" "$file")
  # What an earlier step left for this one.
  while IFS='=' read -r key value; do export "$key=$value"; done < "$GITHUB_ENV"
  export GH_TOKEN="$token" OWNER=akira-toriyama EVENT=workflow_dispatch DRY_RUN=true ONLY_REPO="${2:-}"
  export NAME_PRIVATE="${NAME_PRIVATE:-1}"
  yq "$steps | .[$i].run" "$file" > "$work/step.sh"
  rc=0
  "$BASH" -e "$work/step.sh" || rc=$?
  [ "$result" -ne 0 ] || result="$rc"
done
exit "$result"
