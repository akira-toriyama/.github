#!/usr/bin/env bash
# House-policy checks that need no external tool, run per-repo by the
# repo-policy reusable (.github/workflows/repo-policy.yml) against the CALLER
# repo's checkout. Extracted here so the logic is table-tested
# (tests/repo-policy-check.test.sh) instead of living untested in workflow YAML
# — the same split as platform-floor-scan.sh / glyph-pin-scan.sh.
#
#   usage:  repo-policy-check.sh [<repo-dir>]     (default: .)
#   stdout: one "<path>[:<line>]: <message>" per violation, then a summary
#   exit:   0 clean (including "nothing applies"), 1 violations, 2 broken input
#           (an unparsable floor must not read as compliant — fail loud)
#
# Check 1 — translation files are banned (docs/doc-consistency-policy.md: the
# fleet stores no translations; English is the single source). The judgment
# starts BY PATH, on two shapes of tracked basename:
#   a. it contains `.ja.` (README.ja.md, docs/guide.ja.txt);
#   b. it is a README carrying a language suffix (README.en.md, README_ja.md,
#      readme.zh-CN.md). This is the pair facing the other way: canon kept its
#      Japanese text in README.md and the English in README.en.md, which (a)
#      cannot see — two sweeps for the literal README.ja.md called that repo
#      clean. The suffix is judged by SHAPE (two letters, an optional region
#      or script), not against a language list: README.jp.md is no ISO code
#      and is still how a Japanese copy gets named. The price: a two-letter
#      topic suffix (README.go.md) reads as a language — name such a file
#      otherwise. Only README gets (b); across every basename a two-letter
#      infix is mostly a file type (install.sh.tmpl, probe.go.txt), and the
#      name must END in an extension a README is written in (md, markdown,
#      mdx, txt, rst, adoc, asciidoc, org) for the same reason:
#      README.md.tmpl is a template of the one README, not a copy of it.
# Deliberately not a content grep over the tree: the policy document itself
# names `README.ja.md` as its example, so any content match would flag the
# rule's own text forever. A future file whose CANONICAL language is Japanese
# takes a name outside both shapes (e.g. docs/design-jp/) — the policy doc
# records that escape hatch.
#
# Check 2 — a #available/@available(macOS …) gate at or below the repo's own
# declared floor is dead code: the floor already guarantees the API, so the
# gate is always-true and its else-branch (the workaround for older macOS) can
# never run. Three more spellings of the same gate are read (t-003k):
# `#unavailable(macOS 14)`, whose own branch is the one that never runs;
# the long form `@available(macOS, introduced: 14)`; and a gate whose
# parenthesis closes on a later line. `deprecated:`, `obsoleted:`, `renamed:`
# and `unavailable` in the long form are not gates and are not read.
# The floor is read from the repo's root Package.swift via
# platform-floor-scan.sh — never hardcoded to "the latest macOS", so raising
# the floor tightens this check automatically and a gate ABOVE the floor (a
# new-API adoption gate) passes as legitimate. Scope is the PACKAGE'S OWN
# TREE: tracked *.swift under Sources/ and Tests/. One-off scripts outside it
# (packaging/icon/*.swift) build standalone, inherit no floor from
# Package.swift, and are deliberately NOT checked. A repo without a root
# Package.swift, or whose Package.swift declares no macOS floor, skips this
# check entirely (floor presence for sill consumers is platform-floor-audit's
# job, not this gate's).
set -uo pipefail

dir="${1:-.}"
here="$(cd "$(dirname "$0")" && pwd)"
floorscan="$here/platform-floor-scan.sh"
strip="$here/swift-strip-comments.awk"
violations=0
broken=0

[ -d "$dir" ] || { echo "repo-policy: no such directory: $dir" >&2; exit 2; }
[ -f "$floorscan" ] || { echo "repo-policy: missing $floorscan" >&2; exit 2; }
[ -f "$strip" ] || { echo "repo-policy: missing $strip" >&2; exit 2; }

# Check 1: translation files, by tracked path
ja_infix='(^|/)[^/]+\.ja\.[^/]+$'
# Matched with -i: GitHub renders readme.md as the README too.
readme_lang='(^|/)readme[._-][a-z]{2}([_-][a-z]{2,4})?\.(md|markdown|mdx|txt|rst|adoc|asciidoc|org)$'
# NUL-separated from git to the loop: only under -z does git print a path
# verbatim. A newline-separated listing quotes and escapes any path holding a
# non-ASCII byte, a double quote, a backslash or a control character — the
# name then ends in `"`, which the README shape's `$` never matches.
tracked() { git -C "$dir" ls-files -z; }
while IFS= read -r -d '' f; do
  if printf '%s\n' "$f" | LC_ALL=C grep -qE "$ja_infix"; then
    echo "$f: translation file — the fleet stores no translations; fold the content into the English original and delete this file (docs/doc-consistency-policy.md)"
  else
    # Its own wording: here the suffixed file may BE the English text, and
    # "fold it into the English original" would send the reader the wrong way.
    echo "$f: language-suffixed README — the fleet stores no translations, and the README without a suffix is the English one; move the English text there and delete this file (docs/doc-consistency-policy.md)"
  fi
  violations=$((violations + 1))
done < <(
  # sort -u: README.ja.md has both shapes and is one violation.
  {
    tracked | LC_ALL=C grep -zE "$ja_infix"
    tracked | LC_ALL=C grep -izE "$readme_lang"
  } | LC_ALL=C sort -zu
)

# Check 2: availability gates at or below the declared macOS floor
floor=""
if [ -f "$dir/Package.swift" ]; then
  floor="$(bash "$floorscan" < "$dir/Package.swift" \
    | awk -F'\t' '$1 == "macos-floor" { print $2; exit }')"
fi

if [ -n "$floor" ]; then
  while IFS= read -r src; do
    # Comment-stripped scan for `…available(… macOS <ver> …)`, one record per
    # gate as "<line>\t<ver>\t<kind>", kind being `available` or
    # `unavailable`. The comments come out through swift-strip-comments.awk,
    # the stripper platform-floor-scan.sh uses (a gate quoted in a // comment
    # or a /* block is documentation, not code).
    while IFS=$'\t' read -r lineno ver kind; do
      rc=0
      bash "$floorscan" cmp "$floor" "$ver" 2>/dev/null || rc=$?
      case "$rc" in
        0)
          if [ "$kind" = "unavailable" ]; then
            echo "$src:$lineno: unavailable(macOS $ver) gate is dead code — the declared floor $floor already guarantees it, so the gate's own branch can never run; drop the gate and that branch"
          else
            echo "$src:$lineno: available(macOS $ver) gate is dead code — the declared floor $floor already guarantees it; drop the gate and its fallback branch"
          fi
          violations=$((violations + 1))
          ;;
        1) ;; # gate above the floor: a legitimate new-API adoption gate
        *)
          echo "$src:$lineno: unparsable availability version '$ver' (floor '$floor') — fix it; unreadable must not pass as compliant"
          broken=$((broken + 1))
          ;;
      esac
    done < <(awk -f "$strip" "$dir/$src" | awk '
      # One gate: `#available(…)`, `#unavailable(…)` or `@available(…)`, up to
      # its first `)`. Two forms, told apart by the first argument:
      #   shorthand  `macOS 14, *` / `iOS 26, macOS 14.0, *` — the version
      #              beside `macOS`;
      #   long form  a bare platform (or `*`) and a comma first. Only
      #              `macOS, introduced: 14` is a gate. Nothing else in a long
      #              form is read: not `deprecated:`, `obsoleted:`,
      #              `renamed:` or `unavailable`, and not a `macOS 15` that
      #              its `message:` happens to spell.
      function report(seg, lineno,    kind, ver) {
        kind = (seg ~ /^#unavailable/) ? "unavailable" : "available"
        if (seg ~ /^[#@](un)?available\([ \t]*([A-Za-z]+|\*)[ \t]*,/) {
          if (seg ~ /^[#@](un)?available\([ \t]*macOS[ \t]*,/ && match(seg, /introduced:[ \t]*[0-9][0-9.]*/)) {
            ver = substr(seg, RSTART, RLENGTH)
            sub(/^introduced:[ \t]*/, "", ver)
            print lineno "\t" ver "\t" kind
          }
          return
        }
        if (match(seg, /macOS[ \t]+[0-9][0-9.]*/)) {
          ver = substr(seg, RSTART, RLENGTH)
          sub(/^macOS[ \t]+/, "", ver)
          print lineno "\t" ver "\t" kind
        }
      }
      BEGIN { carry = ""; carry_line = 0 }
      {
        rest = $0
        # A gate left open by an earlier line is closed here: it is reported
        # at the line it began on. Given up after 8 lines without a `)`.
        if (carry != "") {
          if (match(rest, /\)/)) {
            report(carry " " substr(rest, 1, RSTART), carry_line)
            rest = substr(rest, RSTART + 1); carry = ""
          } else if (NR - carry_line < 8) { carry = carry " " rest; next }
          else carry = ""
        }
        while (match(rest, /[#@](un)?available\([^)]*\)/)) {
          seg = substr(rest, RSTART, RLENGTH)
          rest = substr(rest, RSTART + RLENGTH)
          report(seg, NR)
        }
        if (match(rest, /[#@](un)?available\([^)]*$/)) { carry = substr(rest, RSTART); carry_line = NR }
      }
    ')
  done < <(git -C "$dir" ls-files -- Sources Tests | grep '\.swift$' || true)
fi

if [ "$broken" -gt 0 ]; then
  echo "repo-policy: $broken unreadable record(s) — failing loud" >&2
  exit 2
fi
if [ "$violations" -gt 0 ]; then
  echo "repo-policy: $violations violation(s)"
  exit 1
fi
echo "repo-policy: clean"
exit 0
