#!/usr/bin/env bash
# Whether a repo holds a canonical file — its bytes AND its git mode — and the
# mode fleet-sync gives a canonical. fleet-commit-bundle.sh writes the mode
# `want` names, and fleet-sync.yml's up-to-date check, protected-branch
# fallback and read-back all judge a copy through `holds`, so the writer and
# the three checks of its result share one rule and one table test
# (tests/fleet-file-mode.test.sh).
#
#   usage:  fleet-file-mode.sh want <src>
#           fleet-file-mode.sh held <tree.json> <path>
#           fleet-file-mode.sh holds <src> <tree.json> <dest> < <contents.json>
#   stdout: want, held: the mode (100755 or 100644 for a file)
#           holds, exit 3: what differs — "bytes differ" or "mode <held>, canonical <want>"
#   exit:   0  want, held: printed. holds: the copy has the canonical's bytes and mode
#           3  holds: the bytes or the mode differ
#           4  held: <path> is not in the tree
#           1  a response cannot be read; or the bytes match and the mode cannot be
#              read; or the listing is truncated and <path> is not in the part
#              GitHub returned (absent and unread look alike)
#           2  usage error, or <src> is missing
#
# <tree.json> is a `GET repos/<r>/git/trees/<ref>?recursive=1` response: no
# other answer carries a mode. The Contents API neither returns nor sets one,
# which is why every write of a canonical goes through the Git Data API.
# GitHub truncates a recursive listing past 100,000 entries or 7 MB; a path
# found in a truncated listing is still answered. <contents.json> is the
# `GET repos/<r>/contents/<dest>[?ref=<branch>]` response for the same copy.
#
# want: 100755 when <src> is executable, 100644 otherwise. The hub's checkout
# carries the mode git records for fleet/<file>, so a canonical ships
# executable by being executable here (git update-index --chmod=+x).
set -uo pipefail

usage() {
  echo "usage: fleet-file-mode.sh want <src> | held <tree.json> <path> | holds <src> <tree.json> <dest> < <contents.json>" >&2
  exit 2
}

want_mode() { if [ -x "$1" ]; then echo 100755; else echo 100644; fi; }

held_mode() { # <tree.json> <path> — the exit codes of `held`
  local tree="$1" path="$2" mode
  jq -e '.tree | type == "array"' "$tree" >/dev/null 2>&1 \
    || { echo "not a git tree listing: $tree" >&2; return 1; }
  mode="$(jq -r --arg p "$path" 'first(.tree[] | select(.path == $p and .type == "blob") | .mode) // empty' "$tree")" \
    || { echo "cannot read $tree" >&2; return 1; }
  if [ -n "$mode" ]; then
    echo "$mode"
  elif [ "$(jq -r '.truncated == true' "$tree")" = true ]; then
    echo "$path is not in the truncated part of the listing — absent or unread" >&2
    return 1
  else
    return 4
  fi
}

case "${1:-}" in
  want)
    [ "$#" -eq 2 ] && [ -f "$2" ] || usage
    want_mode "$2"
    ;;
  held)
    [ "$#" -eq 3 ] || usage
    held_mode "$2" "$3"
    ;;
  holds)
    [ "$#" -eq 4 ] && [ -f "$2" ] || usage
    src="$2"; tree="$3"; dest="$4"
    got_b64="$(jq -er '.content | strings' | tr -d '\n')" \
      || { echo "cannot read the contents response for $dest" >&2; exit 1; }
    if [ "$got_b64" != "$(base64 < "$src" | tr -d '\n')" ]; then
      echo "bytes differ"
      exit 3
    fi
    # The bytes match, so the copy exists: a tree without it is a misread.
    held="$(held_mode "$tree" "$dest")" \
      || { echo "the bytes of $dest match but its mode cannot be read" >&2; exit 1; }
    want="$(want_mode "$src")"
    if [ "$held" != "$want" ]; then
      echo "mode $held, canonical $want"
      exit 3
    fi
    ;;
  *)
    usage
    ;;
esac
