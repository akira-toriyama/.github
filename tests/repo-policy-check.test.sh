#!/usr/bin/env bash
# Table-test scripts/repo-policy-check.sh — the whole check the repo-policy
# reusable runs against every fleet repo's PR. Both checks fail SILENTLY when
# they regress (a pattern that stops matching reads exactly like a clean repo),
# so the table pins both directions: the violation that must fire, and the
# look-alike that must not (the policy doc naming README.ja.md in prose, a
# two-letter file type where a language would sit, a gate ABOVE the floor, a
# script outside the package tree).
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/repo-policy-check.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# repo <name>  — fresh git repo to stage a case in; TRACKED files only count,
# so every fixture file must be `git add`ed (add_file does).
repo() {
  casedir="$work/$1"
  mkdir -p "$casedir"
  git -C "$casedir" init -q
}

add_file() { # $1 = relative path, stdin = content
  mkdir -p "$casedir/$(dirname "$1")"
  cat > "$casedir/$1"
  git -C "$casedir" add "$1"
}

# run_case <name> <want-rc> <want-grep|-> — runs the script on $casedir;
# checks exit code, and (unless "-") that stdout matches the grep -E pattern.
run_case() {
  local name="$1" want_rc="$2" want="$3" got rc=0
  got="$(bash "$script" "$casedir" 2>&1)" || rc=$?
  if [ "$rc" != "$want_rc" ]; then
    echo "FAIL - $name (want rc=$want_rc, got rc=$rc)"
    echo "       out: $(printf '%s' "$got" | tr '\n' '|')"
    fails=$((fails + 1))
    return
  fi
  if [ "$want" != "-" ] && ! printf '%s' "$got" | grep -qE "$want"; then
    echo "FAIL - $name (missing /$want/)"
    echo "       out: $(printf '%s' "$got" | tr '\n' '|')"
    fails=$((fails + 1))
    return
  fi
  echo "ok   - $name"
}

# an empty repo is clean, not an error
repo empty
run_case "empty repo is clean" 0 "repo-policy: clean"

# check 1: translation files
repo ja-root
add_file "README.ja.md" <<'EOF'
# 日本語版
EOF
run_case "README.ja.md at the root is a violation" 1 'README\.ja\.md: translation file'

repo ja-nested
add_file "docs/guide.ja.txt" <<'EOF'
ガイド
EOF
run_case "a nested *.ja.* file is a violation" 1 'docs/guide\.ja\.txt: translation file'

# The infix must be a real `.ja.` — a file merely named ja.md, ending in .ja,
# or living in a -jp directory (the policy's own escape hatch for a future
# Japanese-canonical file) is NOT a translation file.
repo ja-lookalikes
add_file "ja.md" <<'EOF'
not a translation
EOF
add_file "notes.ja" <<'EOF'
not a translation
EOF
add_file "docs/design-jp/plan.md" <<'EOF'
canonical Japanese, escape-hatch naming
EOF
run_case "ja look-alikes and the -jp escape hatch are clean" 0 "repo-policy: clean"

# The declared-review-copy exception (doc-consistency-policy, ruled
# 2026-08-25): a .ja. file whose first ten lines carry all three header words
# (和訳 / 正本 / 基準) is a declared non-canonical copy, not a violation. The
# fixture is the verbatim header shape from akira-toriyama/projects.
repo ja-declared
add_file "docs/guide.ja.md" <<'EOF'
<!--
この文書は docs/guide.md（英語・正本）の和訳です。人間向け。
最新とは限りません — 基準: 英語版 @ 6ec65d76。
同時更新はしない — 人間の指示があった時に、基準 commit からの差分を訳して基準を進める。
-->

# ガイド
EOF
run_case "a declared review copy is clean" 0 "repo-policy: clean"

# A partial declaration is not one: without the base-commit word the copy has
# no pin to lag against, so it still reads as a parallel translation.
repo ja-partial-header
add_file "docs/guide.ja.md" <<'EOF'
<!-- この文書は docs/guide.md（正本）の和訳です。 -->
# ガイド
EOF
run_case "a header without the base-commit pin is still a violation" 1 \
  'docs/guide\.ja\.md: translation file'

# The ten-line window is the contract — a declaration buried below it does
# not count (a header is a header because it opens the file).
repo ja-buried-header
add_file "docs/guide.ja.md" <<'EOF'
# ガイド
1
2
3
4
5
6
7
8
9
<!-- 和訳・正本は英語版・基準: 英語版 @ 6ec65d76 -->
EOF
run_case "a declaration below the first ten lines does not count" 1 \
  'docs/guide\.ja\.md: translation file'

# An UNTRACKED translation file is invisible: the check reads git ls-files,
# never the working tree (scratch files must not fail CI).
repo ja-untracked
cat > "$casedir/README.ja.md" <<'EOF'
untracked scratch
EOF
run_case "an untracked *.ja.* file is not a violation" 0 "repo-policy: clean"

# A README with a language suffix is the same stored translation under the
# name the `.ja.` infix cannot see. The fixture is canon's pair as it stood
# until 2026-10: Japanese in README.md, English in README.en.md. The message
# is this shape's own — the suffixed file here IS the English text.
repo readme-en
add_file "README.md" <<'EOF'
# キーマップ
**日本語** | [English](README.en.md)
EOF
add_file "README.en.md" <<'EOF'
# Keymap
EOF
run_case "README.en.md beside a README.md is a violation" 1 \
  'README\.en\.md: language-suffixed README'

# The suffix is a shape, not a list: any separator, an optional region or
# script, any letter case, any directory, any extension of the script's list.
# `jp` is no ISO language code and is flagged all the same.
repo readme-shapes
add_file "docs/README_jp.md" <<'EOF'
説明
EOF
add_file "packages/viewer/readme.zh-CN.md" <<'EOF'
说明
EOF
add_file "README-pt_BR.rst" <<'EOF'
Leia-me
EOF
add_file "README.zh-Hant.md" <<'EOF'
說明
EOF
add_file "README.de.adoc" <<'EOF'
Liesmich
EOF
add_file "README.fr.asciidoc" <<'EOF'
Lisez-moi
EOF
run_case "separator, region, script, case, directory and extension do not hide the suffix" 1 \
  'repo-policy: 6 violation'

# What the shape must NOT take: the README itself (`md` sits where a language
# would, with nothing after it), a template of it (the closing extension is
# not a document's), a suffix that is not two letters, and — outside README —
# the two-letter infixes the fleet really tracks, which are file types.
repo readme-lookalikes
add_file "README.md" <<'EOF'
the one README
EOF
add_file "README.md.tmpl" <<'EOF'
a template of the one README
EOF
add_file "README.dev.md" <<'EOF'
three letters: a topic, not a language
EOF
add_file "README-v2.md" <<'EOF'
a digit: not a language
EOF
add_file "READMEen.md" <<'EOF'
no separator
EOF
add_file "chezmoi/run_onchange_after_install.sh.tmpl" <<'EOF'
echo hi
EOF
add_file "testdata/probe.go.txt" <<'EOF'
package probe
EOF
add_file "docs/en.md" <<'EOF'
a file named for its subject
EOF
add_file "chezmoi/README.en.md.tmpl" <<'EOF'
the name must END in the document extension: a template renders a file
somewhere else and is not this repo's README
EOF
add_file "README-ci-notes.md" <<'EOF'
five letters after the two: a topic, not a region or a script
EOF
add_file "docs/agent-readme.en.md" <<'EOF'
only a README gets the shape: the stem must be README itself
EOF
add_file "docs/policy.md" <<'EOF'
The rule's own prose names README.ja.md and README.en.md; the check reads
paths and a flagged file's head, never the tree's content.
EOF
run_case "README look-alikes, two-letter file types and prose mentions are clean" 0 "repo-policy: clean"

# The carve-out is the header's, not the name's: a declared review copy
# passes under the second shape as it does under the first.
repo readme-declared
add_file "README_ja.md" <<'EOF'
<!--
この文書は README.md（英語・正本）の和訳です。人間向け。
最新とは限りません — 基準: 英語版 @ 6ec65d76。
-->
EOF
run_case "a declared review copy named by the README shape is clean" 0 "repo-policy: clean"

# A path git would quote hides neither shape. Listed newline-separated, a
# path with a non-ASCII byte, a double quote or a backslash comes out quoted
# and escaped: the suffixed README then matched nothing, and a declared
# copy's head could not be opened, so it failed. Two repos, because in one
# the two errors cancel into the expected count. quotePath is pinned in each
# fixture: with a developer's global quotePath=false the non-ASCII half
# would pass whatever the script does (the quote and the backslash would not).
repo quoted-path-readme
git -C "$casedir" config core.quotePath true
add_file "ドキュメント/README.en.md" <<'EOF'
# Keymap
EOF
add_file 'q"dir/README.en.md' <<'EOF'
# Keymap
EOF
add_file 'back\slash/README.en.md' <<'EOF'
# Keymap
EOF
run_case "a path git would quote does not hide a suffixed README" 1 \
  'repo-policy: 3 violation'

repo quoted-path-declared
git -C "$casedir" config core.quotePath true
add_file 'q"ドキュメント/guide.ja.md' <<'EOF'
<!--
この文書は guide.md（英語・正本）の和訳です。人間向け。
最新とは限りません — 基準: 英語版 @ 6ec65d76。
-->
EOF
# The leading space is for `IFS=` on the loop's read: without it the name
# loses the space, opens no file, and the declared copy fails.
add_file ' lead/guide.ja.md' <<'EOF'
<!-- この文書は guide.md（英語・正本）の和訳です。基準: 英語版 @ 6ec65d76。 -->
EOF
run_case "a declared review copy at a path git would quote is clean" 0 "repo-policy: clean"

# README.ja.md has both shapes; it is one file and one violation. The second
# `.ja.` file sits between its two listings, so only a real dedupe counts two.
repo readme-both-shapes
add_file "README.ja.md" <<'EOF'
訳
EOF
add_file "docs/guide.ja.md" <<'EOF'
訳
EOF
run_case "a file with both shapes is reported once" 1 'repo-policy: 2 violation'

# check 2: availability gates vs the declared floor
floor_pkg() { # writes a Package.swift with the family's string-form floor
  add_file "Package.swift" <<'EOF'
let package = Package(
    platforms: [.macOS("26.0")],
)
EOF
}

repo gate-below
floor_pkg
add_file "Sources/App/Panel.swift" <<'EOF'
if #available(macOS 14, *) {
    view.addSymbolEffect()
} else {
    legacyFallback()
}
EOF
run_case "a gate below the floor is dead code" 1 \
  'Sources/App/Panel\.swift:1: available\(macOS 14\) gate is dead code'

repo gate-equal
floor_pkg
add_file "Sources/App/Equal.swift" <<'EOF'
@available(macOS 26.0, *)
func f() {}
EOF
run_case "a gate equal to the floor is dead code too" 1 \
  'Equal\.swift:1: available\(macOS 26\.0\) gate is dead code'

repo gate-above
floor_pkg
add_file "Sources/App/New.swift" <<'EOF'
if #available(macOS 27, *) {
    adoptNewAPI()
}
EOF
run_case "a gate above the floor is legitimate adoption" 0 "repo-policy: clean"

# Major-only floor vs major.minor gate must compare numerically (the cmp that
# platform-floor-scan table-tests), and a multi-platform gate must read the
# macOS clause, not the first version it sees.
repo gate-multiplatform
add_file "Package.swift" <<'EOF'
    platforms: [.macOS(.v15)],
EOF
add_file "Sources/App/Multi.swift" <<'EOF'
if #available(iOS 26, macOS 14.0, *) { modern() }
EOF
run_case "the macOS clause of a multi-platform gate is compared" 1 \
  'Multi\.swift:1: available\(macOS 14\.0\) gate is dead code'

# A gate inside a comment is documentation, not code — the same hazard that
# made platform-floor-scan strip comments before matching.
repo gate-comments
floor_pkg
add_file "Sources/App/Doc.swift" <<'EOF'
// previously: if #available(macOS 14, *) { … }
/*
if #available(macOS 13, *) { legacy() }
*/
let url = "https://example.com" // #available(macOS 12, *)
EOF
run_case "commented-out gates are not violations" 0 "repo-policy: clean"

# One-off scripts OUTSIDE the package tree (packaging/icon/*.swift) build
# standalone and inherit no floor — deliberately out of scope.
repo gate-outside
floor_pkg
add_file "packaging/icon/generate-icon.swift" <<'EOF'
if #available(macOS 13.0, *) { render() }
EOF
run_case "a script outside Sources/Tests is out of scope" 0 "repo-policy: clean"

# No Package.swift, or one without a macOS floor: the check skips — floor
# PRESENCE for sill consumers is platform-floor-audit's job, not this gate's.
repo no-floor
add_file "Package.swift" <<'EOF'
let package = Package(name: "tool")
EOF
add_file "Sources/App/Gate.swift" <<'EOF'
if #available(macOS 10, *) { f() }
EOF
run_case "no declared floor means the check skips" 0 "repo-policy: clean"

# An unparsable gate version must fail LOUD (exit 2), never read as compliant.
repo gate-unparsable
add_file "Package.swift" <<'EOF'
    platforms: [.macOS("26.0.1.9")],
EOF
add_file "Sources/App/Weird.swift" <<'EOF'
if #available(macOS 14, *) { f() }
EOF
run_case "an unparsable floor is exit 2, not a verdict" 2 "unparsable"

# Both checks can fire in one repo, and the count is the sum.
repo both
floor_pkg
add_file "README.ja.md" <<'EOF'
訳
EOF
add_file "Sources/App/Old.swift" <<'EOF'
if #available(macOS 14, *) { f() }
EOF
run_case "both checks report together" 1 'repo-policy: 2 violation'

[ "$fails" -eq 0 ] || { echo "$fails repo-policy-check case(s) failed"; exit 1; }
echo "all repo-policy-check cases passed"
