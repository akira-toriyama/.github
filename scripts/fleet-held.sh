#!/usr/bin/env bash
# fleet-held.sh <hold> <repo> <src> — does a `hold` in repos.toml keep this
# canonical out of this repo?
#
# <hold> is the whole answer of `fleet-repos.sh list hold`: entries of the form
# `repo:src-glob` separated by spaces, e.g. `canon:fleet/vale*`. <src> is a
# MANIFEST src (`fleet/vale.ini`). The glob is matched against the src the way
# bash `case` matches a pattern, so `fleet/vale*` covers every fleet/vale file.
#
# Exit 0 = held: the sync step writes nothing and the read-back records it as
# held. Exit 1 = not held. Exit 2 = an argument is missing or an entry is not
# `repo:glob`. fleet-repos.sh answers with no such entry, so 2 is not expected
# in a run. The message does not quote the entry, which may name a private
# repository.
#
# The entries are split with `read -a` and never left unquoted, so a glob is
# never expanded against the files in the hub's checkout.
set -uo pipefail

[ "$#" -eq 3 ] || { echo "usage: fleet-held.sh <hold> <repo> <src>" >&2; exit 2; }
hold="$1" repo="$2" src="$3"
[ -n "$repo" ] && [ -n "$src" ] || { echo "fleet-held.sh: empty repo or src" >&2; exit 2; }

read -r -a entries <<<"$hold"
for entry in ${entries[@]+"${entries[@]}"}; do
  case "$entry" in
    ?*:?*) ;;
    *) echo "fleet-held.sh: an entry of <hold> is not repo:src-glob" >&2; exit 2 ;;
  esac
  held_repo="${entry%%:*}" glob="${entry#*:}"
  [ "$held_repo" = "$repo" ] || continue
  # shellcheck disable=SC2254 # the glob is the pattern on purpose
  case "$src" in $glob) exit 0 ;; esac
done
exit 1
