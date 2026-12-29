#!/usr/bin/env bash
# Delete the remote-tracking refs of the dependency checkouts in the SwiftPM
# scratch directories given as arguments. A directory that does not exist, or
# that holds no checkouts, is skipped.
#
# SwiftPM clones checkouts/<name> from repositories/<name>-<hash> and borrows
# its objects. A later resolve updates that repository and not the refs of the
# checkout. When a branch upstream is force-pushed (Dependabot does that to its
# own), git's automatic maintenance in time deletes the commit that the
# checkout's ref still names. The next change of the dependency's version then
# dies on that ref: `git checkout -f`, as SwiftPM 6.3 runs it, walks every ref
# to say which commits it leaves behind (`fatal: bad object refs/remotes/…`).
# A cache that carries the ref fails every run that starts from it.
#
# Every remote ref goes, not only the ones already broken: the maintenance runs
# inside `swift build` too, after this script. SwiftPM checks out by commit and
# reads versions from repositories/, so nothing uses these refs. Deleting
# checkouts/ instead would do, but SwiftPM then writes every source file anew,
# and a new modification time makes it compile every dependency again.
set -euo pipefail

for scratch in "$@"; do
  for git_dir in "$scratch"/checkouts/*/.git; do
    [ -d "$git_dir" ] || continue
    # --no-deref: origin/HEAD is a symbolic ref to another ref of the list, and
    # git refuses to delete one ref twice.
    git --git-dir="$git_dir" for-each-ref --format='delete %(refname)' refs/remotes |
      git --git-dir="$git_dir" update-ref --no-deref --stdin
  done
done
