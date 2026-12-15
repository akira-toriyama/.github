#!/usr/bin/env bash
# Classify ONE open bot pull request for fleet-automerge: may the machine arm
# auto-merge on it, or does a person have to look?
#
#   usage:  automerge-tier.sh <head-branch> <title> [< commit-messages]
#   stdout: <verdict>TAB<detail>   exactly one line
#           auto    a minor / patch bump, a Go toolchain patch, or a fleet-sync
#                   canonical — arm it
#           major   a major bump — a person merges (or declines) it
#           hold    unclassifiable — a person looks: prerelease, a non-semver
#                   bump (SHA -> SHA), no version pair or more than one, a move
#                   DOWN, an unknown branch family
#   exit:   0 with a verdict; 2 usage
#
# THE FAMILY IS THE HEAD BRANCH, the tier is read where each producer writes it:
#
#   glyph-pin/*    the title glyph-pin-rewrite composes carries `(vA -> vB)`;
#                  the tier is the first differing component of A and B. The
#                  title must carry exactly ONE such pair, and B must be the
#                  newer: `(v3.3.2 -> v3.3.1)` differs in the patch component
#                  like any patch does, and until t-ernq it was armed as one.
#   go-toolchain/* the title go-toolchain-bump composes carries
#                  `(go1.N.P -> go1.N.Q)`. Auto only for what that writer is
#                  allowed to write: exactly one pair in the title, both ends a
#                  Go release, the same minor, Q above P, and the head branch
#                  named for the target (`go-toolchain/go1.N.Q`). A minor is
#                  never this family's to move, so there is no `major` here —
#                  everything else is a hold.
#   fleet-sync/*   always auto. The bytes are a canonical the hub already pushed
#                  straight onto 30+ default branches; the pull request exists
#                  only because this one repo protects its branch, and the
#                  protection's required checks are the reviewer.
#   dependabot/*   the `updated-dependencies:` trailer of the commit message, the
#                  same source dependabot/fetch-metadata reads. Every entry has
#                  `update-type: version-update:semver-{major,minor,patch}` — a
#                  group takes its highest — EXCEPT a bump between two commit
#                  SHAs (an action pinned by hash), which carries no update-type
#                  at all: that is a hold, never a guess from the digest.
#
# FAIL CLOSED. Anything this cannot read as a tier is `hold`, and hold arms
# nothing. The cost of a wrong hold is one bot PR merged by hand, as all of them
# were until now; the cost of a wrong auto is a major landing unread.
#
# Why not parse "from A to B" prose for dependabot: the commit body quotes
# release notes, and release notes say "from X to Y" about anything. The trailer
# is structured and dependabot's own verdict.
#
# Why the semver components decide even under 0.x: the repo's required checks
# (build + tests) are the reviewer of a minor bump, and the fleet's own 0.x
# dependencies (golang.org/x/*) move that way monthly. Whether a 0.x minor may
# break is a question those checks answer better than a version string.
set -uo pipefail

head="${1:-}"; title="${2:-}"
if [ -z "$head" ] || [ -z "$title" ]; then
  echo "usage: automerge-tier.sh <head-branch> <title> [< commit-messages]" >&2
  exit 2
fi

verdict() { printf '%s\t%s\n' "$1" "$2"; exit 0; }

# component <version> <index> — the Nth dot-separated number of a `v`-less
# version, 0 when absent (`v4` is 4.0.0).
component() {
  local v="${1#v}" i="$2" IFS=.
  # shellcheck disable=SC2086  # word-splitting on `.` is the point
  set -- $v
  local n="${!i:-0}"
  printf '%s' "${n:-0}"
}

# tier_of <from> <to> — the first differing component; "same" when none.
tier_of() {
  local a b i
  for i in 1 2 3; do
    a="$(component "$1" "$i")"; b="$(component "$2" "$i")"
    if [ "$a" != "$b" ]; then
      case "$i" in 1) echo major ;; 2) echo minor ;; 3) echo patch ;; esac
      return
    fi
  done
  echo same
}

# moves_down <from> <to> — true when the first differing component is LOWER in
# <to>. tier_of says which component differs and nothing about the direction.
moves_down() {
  local a b i
  for i in 1 2 3; do
    a="$(component "$1" "$i")"; b="$(component "$2" "$i")"
    [ "$a" -eq "$b" ] && continue
    [ "$b" -lt "$a" ]; return
  done
  return 1
}

# A Go release as the toolchain line names one: no prerelease, no suffix, no
# leading zero. The same shape go-toolchain-rewrite.sh accepts as its target.
go_re='^go1\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

case "$head" in
  fleet-sync/*)
    verdict auto "fleet-sync canonical" ;;

  glyph-pin/*)
    pair="$(printf '%s\n' "$title" | grep -oE '\(v?[0-9][^ ()]* -> v?[0-9][^ ()]*\)')"
    [ -n "$pair" ] || verdict hold 'no "(vA -> vB)" in the title'
    # Exactly one: reading the first of two would arm on a patch pair while a
    # major sat in the second.
    [ "$(printf '%s\n' "$pair" | grep -c .)" -eq 1 ] || verdict hold 'more than one "(vA -> vB)" in the title'
    pair="${pair#(}"; pair="${pair%)}"
    from="${pair%% -> *}"; to="${pair##* -> }"
    for v in "$from" "$to"; do
      printf '%s' "${v#v}" | grep -qE '^[0-9]+(\.[0-9]+)*$' || verdict hold "$from -> $to is not a release-to-release move"
    done
    t="$(tier_of "$from" "$to")"
    [ "$t" = same ] && verdict hold "$from -> $to moves nothing"
    moves_down "$from" "$to" && verdict hold "$from -> $to moves down"
    case "$t" in
      major) verdict major "$from -> $to" ;;
      *)     verdict auto "$from -> $to ($t)" ;;
    esac ;;

  go-toolchain/*)
    pair="$(printf '%s\n' "$title" | grep -oE '\([^ ()]+ -> [^ ()]+\)')"
    [ -n "$pair" ] || verdict hold 'no "(go1.N.P -> go1.N.Q)" in the title'
    [ "$(printf '%s\n' "$pair" | grep -c .)" -eq 1 ] || verdict hold 'more than one "(A -> B)" in the title'
    pair="${pair#(}"; pair="${pair%)}"
    from="${pair%% -> *}"; to="${pair##* -> }"
    [[ "$from" =~ $go_re ]] || verdict hold "$from -> $to is not a Go release-to-release move"
    from_minor="${BASH_REMATCH[1]}"; from_patch="${BASH_REMATCH[2]}"
    [[ "$to" =~ $go_re ]] || verdict hold "$from -> $to is not a Go release-to-release move"
    to_minor="${BASH_REMATCH[1]}"; to_patch="${BASH_REMATCH[2]}"
    [ "$from_minor" -eq "$to_minor" ] || verdict hold "$from -> $to crosses a minor"
    [ "$to_patch" -ne "$from_patch" ] || verdict hold "$from -> $to moves nothing"
    [ "$to_patch" -gt "$from_patch" ] || verdict hold "$from -> $to moves down"
    [ "$head" = "go-toolchain/$to" ] || verdict hold "the head branch $head is not go-toolchain/$to, the title's target"
    verdict auto "$from -> $to (patch)" ;;

  dependabot/*)
    # The trailer is YAML between `---` and `...`; entries begin at
    # `- dependency-name:`. Several commits on stdin accumulate (a rebased
    # dependabot PR still carries one, but nothing here depends on that).
    summary="$(awk '
      /^updated-dependencies:/ { inside = 1; next }
      /^\.\.\.$/                { inside = 0; next }
      !inside                   { next }
      /^- dependency-name:/ {
        entries++
        name = $0; sub(/^- dependency-name:[[:space:]]*/, "", name); gsub(/^["'"'"']|["'"'"']$/, "", name)
        names[entries] = name; typed[entries] = ""
        next
      }
      entries && /^[[:space:]]+update-type:[[:space:]]*version-update:semver-(major|minor|patch)[[:space:]]*$/ {
        t = $0; sub(/.*semver-/, "", t); sub(/[[:space:]]+$/, "", t)
        typed[entries] = t
      }
      END {
        if (!entries) { print "none"; exit }
        rank["patch"] = 1; rank["minor"] = 2; rank["major"] = 3
        high = ""; highrank = 0; untyped = ""
        for (i = 1; i <= entries; i++) {
          if (typed[i] == "") { if (untyped == "") untyped = names[i]; continue }
          if (rank[typed[i]] > highrank) { highrank = rank[typed[i]]; high = typed[i] }
        }
        if (untyped != "") { print "untyped\t" untyped; exit }
        print high "\t" entries
      }')"
    kind="${summary%%	*}"; rest="${summary#*	}"
    case "$kind" in
      none)    verdict hold "no updated-dependencies trailer in the commit message" ;;
      untyped) verdict hold "$rest has no semver update-type (a SHA or non-semver bump)" ;;
      major)   verdict major "$rest update(s), highest semver-major" ;;
      *)       verdict auto "$rest update(s), highest semver-$kind" ;;
    esac ;;

  *)
    verdict hold "$head is not a bot branch family (glyph-pin/ go-toolchain/ fleet-sync/ dependabot/)" ;;
esac
