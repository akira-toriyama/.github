# shellcheck shell=bash
# What a fleet loop may print about a repository. Sourced, never run, by the
# loops over the account's repositories that a workflow here runs;
# tests/private-names.test.sh runs each of those workflows over a fleet that
# holds a private repository.
#
# THE LOG IS PUBLIC, because the repository that runs these loops is. So a loop
# prints a label where it used to print a name, and the label of a repository
# that is not PUBLIC is "a private repository". Text the loop did not write
# itself is left out for such a repository: an error of gh or git quotes the
# name or the URL, and a pull request's title may hold anything.
#
# NAME_PRIVATE=1 puts the names and the text back. It is for a run on a
# workstation (scripts/fleet-run-local.sh sets it), never for a workflow.
#
# WHY NOT `::add-mask::`, which would hide a name without a change to any loop.
# It masks a value wherever the value occurs, and some of the names are
# ordinary words. A longer word around the mask then gives the name away.
#
# In a loop, once per repository, before anything is printed about it:
#   label="$(repo_label "$full" "$visibility")"
#   stderr_for "$label"
# and `stderr_for ""` after the loop.

private_label='a private repository'
exec 9>&2 # the caller's stderr, for stderr_for

# repo_label <owner/name> <visibility>: what the log calls that repository. A
# visibility that could not be read counts as private.
repo_label() {
  if [ "$2" = PUBLIC ] || [ "${NAME_PRIVATE:-0}" = 1 ]; then
    printf '%s' "$1"
  else
    printf '%s' "$private_label"
  fi
}

# stderr_for <label>: drop stderr while the loop is on a private repository, so
# that an error nobody captured does not reach the log. The loop's own lines go
# to stdout and are not affected.
stderr_for() {
  if [ "$1" = "$private_label" ]; then exec 2>/dev/null; else exec 2>&9; fi
}

# unless_private <label> <text> [<max characters>]: the text on one line, cut
# at 200 characters by default, or a stand-in for a private repository.
unless_private() {
  if [ "$1" = "$private_label" ]; then
    printf '(left out of this public log)'
  else
    local text="${2//$'\n'/ }"
    printf '%s' "${text:0:${3:-200}}"
  fi
}

# private_hint <workflow>: where the names are. One line, before the loop.
private_hint() {
  [ "${NAME_PRIVATE:-0}" = 1 ] \
    || echo "This log is public and names no private repository. For the names, run on a workstation: bash scripts/fleet-run-local.sh $1"
}
