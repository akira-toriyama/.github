#!/usr/bin/env bash
# Table-test actions/go-release: the REAL go-release.sh (drift-free), with the
# real GoReleaser and the action's own goreleaser.yaml over Go modules made
# here, and a stubbed `gh` on PATH for everything that would touch GitHub.
# Needs bash, git, jq, go, and the GoReleaser that action.yml names: on PATH,
# or as $GORELEASER.
#
# What a live run shows once and these cases pin:
#   - which inputs are refused, and that a refusal asks GitHub nothing;
#   - which drafts a run that attaches refuses (none, published, two of a
#     name, another commit's) without deleting a file, and that the right
#     draft is emptied BEFORE the build, so that a failed build leaves no file
#     of an earlier commit;
#   - that a version whose major the module path does not carry is refused
#     before anything is built, in both directions;
#   - that the configuration builds a module whose path ends in /v2 under the
#     repository's name (GoReleaser alone names it "v2");
#   - that with `dir` the tool is built from that directory, its version and
#     commit stamped there, and that a tool in a directory is refused without
#     `dir`;
#   - that a binary which does not say its version, or its commit, fails the
#     check, as does a missing or extra archive, a checksum or a cask that
#     names other bytes;
#   - that nothing is attached unless every file's attestation names the
#     built commit, that checksums.txt goes last, and that the draft is read
#     back by name, size and sha256.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/go-release/go-release.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

# The GoReleaser under test is the one the action installs. A table that ran
# another version, or skipped the builds, would pass for nothing.
want_goreleaser="$(sed -nE 's/^ *version: *v([0-9]+\.[0-9]+\.[0-9]+) *$/\1/p' "$root/actions/go-release/action.yml")"
case "$want_goreleaser" in
  "" | *"
"*) echo "FAIL - want one line 'version: vX.Y.Z' in actions/go-release/action.yml, the GoReleaser to install"; exit 1 ;;
esac
goreleaser="${GORELEASER:-$(command -v goreleaser || true)}"
if [ -z "$goreleaser" ] || [ "$("$goreleaser" --version 2>/dev/null | sed -nE 's/^GitVersion: *//p')" != "$want_goreleaser" ]; then
  echo "FAIL - this table builds with GoReleaser $want_goreleaser, the version actions/go-release/action.yml installs. Put it on PATH, or give its path as GORELEASER."
  exit 1
fi
export GORELEASER="$goreleaser"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/go-release-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"

# A `gh` that keeps one release in $STUB_HOME/release.json and answers the
# calls go-release.sh makes, appending each to $STUB_HOME/calls.log:
#   api --paginate repos/<r>/releases?per_page=100   others.json (when there),
#                                   then the release: two pages, as gh prints them
#   api repos/<r>                   the repository, with $STUB_HOME/description
#   api -X DELETE repos/<r>/releases/assets/<id>     takes the asset out
#   api -X POST <upload url>?name=<n> … --input <f>  puts the asset in
#   api repos/<r>/releases/<id>     the release
#   attestation verify <f> --repo <r> --source-digest <c>
# Files that make a call fail or lie: fail-list, fail-repo, fail-delete,
# fail-upload-<name>, short-<name> (a size one byte short), digest-<name> (an
# asset with another sha256), unattested-<name>.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
home="${STUB_HOME:?}"
release="$home/release.json"
say() { printf '%s\n' "$*" >> "$home/calls.log"; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1; else shasum -a 256 "$1" | cut -d ' ' -f 1; fi; }
if [ "${1:-}" = attestation ] && [ "${2:-}" = verify ]; then
  file="$3"; shift 3
  say "verify $(basename "$file") $*"
  [ ! -e "$home/unattested-$(basename "$file")" ] || { echo "no attestations found" >&2; exit 1; }
  exit 0
fi
[ "${1:-}" = api ] || { echo "stub gh: unhandled $*" >&2; exit 64; }
shift
# One string: \${*##…} would cut each argument on its own.
all="$*"
case "$all" in
  "--paginate repos/acme/"*"/releases?per_page=100")
    say "list"
    [ ! -e "$home/fail-list" ] || { echo "HTTP 502" >&2; exit 1; }
    [ ! -f "$home/others.json" ] || cat "$home/others.json"
    if [ -f "$release" ]; then jq -c '[.]' "$release"; else echo '[]'; fi ;;
  "-X DELETE repos/acme/"*"/releases/assets/"*)
    id="${all##*/}"
    say "delete $(jq -r --argjson id "$id" '.assets[] | select(.id == $id) | .name' "$release")"
    [ ! -e "$home/fail-delete" ] || { echo "HTTP 500" >&2; exit 1; }
    jq --argjson id "$id" '.assets |= map(select(.id != $id))' "$release" > "$release.new" && mv "$release.new" "$release" ;;
  "-X POST https://uploads.example/"*)
    url="$3"; file="${all##*--input }"
    name="${url##*\?name=}"
    say "upload $name"
    [ "${url%%\?*}" = "$(jq -r '.upload_url' "$release" | sed 's/{.*//')" ] || { echo "stub gh: upload to another release: $url" >&2; exit 64; }
    case "$all" in *"-H Content-Type: application/octet-stream"*) ;; *) echo "stub gh: upload without its content type" >&2; exit 64 ;; esac
    [ ! -e "$home/fail-upload-$name" ] || { echo "HTTP 502" >&2; exit 1; }
    size="$(wc -c < "$file" | tr -d ' ')"
    [ ! -e "$home/short-$name" ] || size=$((size - 1))
    digest="sha256:$(sha "$file")"
    [ ! -e "$home/digest-$name" ] || digest="sha256:0000000000000000000000000000000000000000000000000000000000000000"
    jq --arg name "$name" --argjson size "$size" --arg digest "$digest" \
      '.assets += [{id: ((.assets | map(.id) | max // 100) + 1), name: $name, size: $size, state: "uploaded", digest: $digest}]' \
      "$release" > "$release.new" && mv "$release.new" "$release" ;;
  "repos/acme/"*"/releases/"*)
    say "read"
    cat "$release" ;;
  "repos/acme/"*)
    say "repo"
    [ ! -e "$home/fail-repo" ] || { echo "HTTP 502" >&2; exit 1; }
    jq -n --rawfile d "$home/description" '{description: (if $d == "" then null else ($d | rtrimstr("\n")) end)}' ;;
  *) echo "stub gh: unhandled api $*" >&2; exit 64 ;;
esac
STUB
# The retries of a missing attestation wait; the table does not.
cat >"$tmp/bin/sleep" <<'STUB'
#!/usr/bin/env bash
printf 'sleep %s\n' "$*" >> "${STUB_HOME:?}/calls.log"
STUB
chmod +x "$tmp/bin/gh" "$tmp/bin/sleep"

# repo <dir> <module path> <binary> [unstamped|no-commit]: a Go module in the
# shape the action builds, as one commit on main. With DIR, cmd/ and internal/
# are in that directory of it.
repo() {
  local dir="$1" path="$2" bin="$3" kind="${4:-}" var=Version print='version.Version, short(version.Commit)'
  local sub="${DIR:+$DIR/}"
  [ "$kind" != unstamped ] || var=Number
  [ "$kind" != no-commit ] || print='version.Version, "-"'
  mkdir -p "$dir/${sub}cmd/$bin" "$dir/${sub}internal/version"
  printf 'module %s\n\ngo 1.21\n' "$path" > "$dir/go.mod"
  cat > "$dir/${sub}internal/version/version.go" <<EOF
package version

var (
	$var = "dev"
	Commit  = ""
	Date    = ""
)
EOF
  cat > "$dir/${sub}cmd/$bin/main.go" <<EOF
package main

import (
	"fmt"

	"$path/${sub}internal/version"
)

func short(c string) string {
	if len(c) > 12 {
		return c[:12]
	}
	return c
}

func main() { fmt.Printf("$bin %s (%s, %s)\n", ${print/version.Version/version.$var}, version.Date) }
EOF
  echo "MIT" > "$dir/LICENSE"
  echo "# $bin" > "$dir/README.md"
  echo "/dist/" > "$dir/.gitignore"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.name table
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" add -A
  git -C "$dir" commit -q -m "the module"
}

# draft <tag> <target> [asset]...: the release the stub holds.
draft() {
  local tag="$1" target="$2" assets='[]' id=10
  shift 2
  for asset in "$@"; do
    assets="$(jq -c --arg name "$asset" --argjson id "$id" '. + [{id: $id, name: $name, size: 3, state: "uploaded", digest: null}]' <<<"$assets")"
    id=$((id + 1))
  done
  jq -n --arg tag "$tag" --arg target "$target" --argjson assets "$assets" \
    '{id: 7, tag_name: $tag, draft: true, target_commitish: $target, upload_url: "https://uploads.example/repos/acme/tool/releases/7/assets{?name,label}", assets: $assets}' \
    > "$STUB_HOME/release.json"
}

# fresh: a new stub home and a new RUNNER_TEMP. The module is kept.
fresh() {
  export STUB_HOME="$tmp/home"
  rm -rf "$STUB_HOME" "$tmp/runner"
  mkdir -p "$STUB_HOME" "$tmp/runner"
  : > "$STUB_HOME/calls.log"
  printf 'A tool that "quotes"\n' > "$STUB_HOME/description"
  export RUNNER_TEMP="$tmp/runner" GITHUB_OUTPUT="$tmp/runner/output" GITHUB_STEP_SUMMARY="$tmp/runner/summary"
  : > "$GITHUB_OUTPUT"
}

# step <dir> <tag> <dry-run> <step> [arg]: runs one step in <dir>; sets rc, out.
# DIR=<directory> step … gives the step the input `dir`.
step() {
  local dir="$1"
  rc=0
  out="$(cd "$dir" && PATH="$tmp/bin:$PATH" TAG="$2" DRY_RUN="$3" DIR="${DIR:-}" GITHUB_REPOSITORY="${REPOSITORY:-acme/tool}" \
    GITHUB_SHA="${SHA:-$(git -C "$dir" rev-parse HEAD)}" GH_TOKEN=stub \
    bash "$script" "${@:4}" 2>&1)" || rc=$?
}

ok() { echo "ok   - $1"; }
bad() {
  echo "FAIL - $1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/         /'
  fails=$((fails + 1))
}
# want <name> <rc> <text in the output>
want() {
  if [ "$rc" -ne "$2" ]; then bad "$1: exit $rc, want $2" "$out"; return; fi
  case "$out" in
    *"$3"*) ok "$1" ;;
    *) bad "$1: the output lacks '$3'" "$out" ;;
  esac
}
# is <name> <command>...: the command succeeds.
is() {
  local label="$1"
  shift
  if "$@"; then ok "$label"; else bad "$label: \`$*\` failed"; fi
}
# same <name> <got> <want>
same() {
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "$(printf 'want: %s\ngot:  %s' "$3" "$2")"; fi
}
# calls <name> <the whole log, one call a line>
calls() {
  local got
  got="$(cat "$STUB_HOME/calls.log")"
  if [ "$got" = "$2" ]; then ok "$1"; else bad "$1: gh was called otherwise" "$(printf 'want:\n%s\ngot:\n%s' "$2" "$got")"; fi
}
holds() { jq -r '[.assets[].name] | join(" ")' "$STUB_HOME/release.json"; }

mod="$tmp/tool"
repo "$mod" example.invalid/acme/tool tool
head_sha="$(git -C "$mod" rev-parse HEAD)"

# ---------------------------------------------------------------- the inputs
fresh
step "$mod" v1.2.3 maybe start
want "dry-run that is neither true nor false is refused" 1 "it must be 'true' or 'false'"
for tag in 1.2.3 v1.2 v1.2.3-rc.1 v01.2.3 "v1.2.3 "; do
  step "$mod" "$tag" false start
  want "the tag '$tag' is refused" 1 "it must be vX.Y.Z"
done
step "$mod" "" false start
want "a snapshot that is to be attached is refused" 1 "pass \`dry-run: true\` to build a snapshot"
REPOSITORY=acme/.github step "$mod" v1.2.3 true start
want "a repository whose name starts with a dot is refused" 1 "must start with a letter or a digit"
for dir in ../x /x apps/cli/ apps//cli ./apps/cli . apps/../cli "apps/my cli"; do
  DIR="$dir" step "$mod" v1.2.3 true start
  want "the dir '$dir' is refused" 1 "dir is '$dir', and it must be the path of a directory from the root of the repository"
done
calls "none of these refusals asked GitHub anything" ""

fresh
step "$mod" v1.2.3 true start
want "a dry run starts without a draft" 0 "writes nothing to GitHub"
calls "a dry run does not read the releases" ""
is "a dry run tells the later steps not to attach" grep -qx 'attach=false' "$GITHUB_OUTPUT"
is "start says where the script is" grep -qx "home=$root/actions/go-release" "$GITHUB_OUTPUT"

# ------------------------------------------------------- the draft, at start
fresh
draft v1.2.3 "$head_sha" tool_1.2.2_linux_amd64.tar.gz checksums.txt
# A first page of other releases: gh prints one array a page.
echo '[{"id": 1, "tag_name": "v1.2.2", "draft": false, "target_commitish": "main", "assets": []}]' > "$STUB_HOME/others.json"
step "$mod" v1.2.3 false start
want "the draft of this commit is emptied before the build" 0 "holds no file now"
calls "it lists once and deletes each old file" "list
delete tool_1.2.2_linux_amd64.tar.gz
delete checksums.txt"
same "the draft holds nothing after start" "$(holds)" ""
is "start tells the later steps to attach" grep -qx 'attach=true' "$GITHUB_OUTPUT"

fresh
step "$mod" v1.2.3 false start
want "no draft of that name is refused" 1 "there is no draft release named v1.2.3"

fresh
draft v1.2.3 0000000000000000000000000000000000000000 tool_1.2.3_linux_amd64.tar.gz
step "$mod" v1.2.3 false start
want "a draft that points at another commit is refused" 1 "points at 0000000000000000000000000000000000000000, and this run builds $head_sha"
calls "and none of its files is deleted" "list"

fresh
draft v1.2.3 "$head_sha" tool_1.2.3_linux_amd64.tar.gz
jq '.draft = false' "$STUB_HOME/release.json" > "$STUB_HOME/r" && mv "$STUB_HOME/r" "$STUB_HOME/release.json"
step "$mod" v1.2.3 false start
want "a published release is refused" 1 "v1.2.3 is published already"
calls "and none of its files is deleted" "list"

fresh
draft v1.2.3 "$head_sha"
echo "[{\"id\": 8, \"tag_name\": \"v1.2.3\", \"draft\": true, \"target_commitish\": \"$head_sha\", \"assets\": []}]" > "$STUB_HOME/others.json"
step "$mod" v1.2.3 false start
want "two drafts of one name are refused" 1 "2 draft releases are named v1.2.3 (8, 7)"

fresh
draft v1.2.3 "$head_sha"
touch "$STUB_HOME/fail-list"
step "$mod" v1.2.3 false start
want "a list that cannot be read is refused" 1 "could not list the releases"

fresh
draft v1.2.3 "$head_sha" old.tar.gz
touch "$STUB_HOME/fail-delete"
step "$mod" v1.2.3 false start
want "a file that cannot be deleted stops the run" 1 "could not delete old.tar.gz"

# ------------------------------------------- refusals of build, before a build
refused_before_build() {
  is "$2: nothing was built" test ! -e "$1/dist"
}

fresh
step "$mod" v2.0.0 true start
step "$mod" v2.0.0 true build
want "v2.0.0 over a path without /v2 is refused" 1 "Move the module path to example.invalid/acme/tool/v2"
refused_before_build "$mod" "v2.0.0 over a path without /v2"
calls "and GitHub is not asked for the description" ""

v2="$tmp/v2/tool"
repo "$v2" example.invalid/acme/tool/v2 tool
fresh
step "$v2" v1.4.0 true start
step "$v2" v1.4.0 true build
want "v1.4.0 over a path with /v2 is refused" 1 "whose /v2 says major 2"
refused_before_build "$v2" "v1.4.0 over a path with /v2"
step "$v2" v3.0.0 true build
want "v3.0.0 over a path with /v2 is refused" 1 "Move the module path to example.invalid/acme/tool/v3"

fresh
: > "$STUB_HOME/description"
step "$mod" v1.2.3 true start
step "$mod" v1.2.3 true build
want "a repository without a description is refused" 1 "gh repo edit acme/tool --description"
refused_before_build "$mod" "no description"

fresh
touch "$STUB_HOME/fail-repo"
step "$mod" v1.2.3 true start
step "$mod" v1.2.3 true build
want "a description that cannot be read is refused" 1 "could not read the description"

fresh
step "$mod" v1.2.3 true start
REPOSITORY=acme/other step "$mod" v1.2.3 true build
want "a module without cmd/<the repository's name> is refused" 1 "there is no cmd/other"

# The tool in a directory of the module, as a repository with several apps
# keeps it.
nested="$tmp/nested/tool"
DIR=apps/cli repo "$nested" example.invalid/acme/tool tool
fresh
step "$nested" v1.2.3 true start
step "$nested" v1.2.3 true build
want "a tool in apps/cli is refused without dir" 1 "there is no cmd/tool"
refused_before_build "$nested" "a tool in apps/cli, without dir"
DIR=apps/other step "$nested" v1.2.3 true build
want "a dir that does not hold cmd/<name> is refused" 1 "there is no apps/other/cmd/tool"
refused_before_build "$nested" "a dir without cmd/<name>"

bare="$tmp/bare/tool"
repo "$bare" example.invalid/acme/tool tool
git -C "$bare" rm -q LICENSE
git -C "$bare" commit -q -m "no licence"
fresh
step "$bare" v1.2.3 true start
step "$bare" v1.2.3 true build
want "a module without LICENSE is refused" 1 "there is no LICENSE"

taken="$tmp/taken/tool"
repo "$taken" example.invalid/acme/tool tool
git -C "$taken" tag v1.2.3
git -C "$taken" commit -q --allow-empty -m "the next commit"
fresh
step "$taken" v1.2.3 true start
step "$taken" v1.2.3 true build
want "a tag that is on another commit is refused" 1 "the tag v1.2.3 exists already"
refused_before_build "$taken" "a taken tag"

fresh
draft v1.2.3 "$head_sha"
step "$mod" v1.2.3 false start
SHA=1111111111111111111111111111111111111111 step "$mod" v1.2.3 false build
want "a checkout at another commit than the run's is refused" 1 "the run is for 1111111111111111111111111111111111111111"

# ------------------------------------- one run that attaches, start to finish
fresh
draft v1.2.3 "$head_sha" tool_1.2.2_darwin_arm64.tar.gz
step "$mod" v1.2.3 false start
step "$mod" v1.2.3 false build
want "the module builds at v1.2.3" 0 "checked: tool 1.2.3 of $head_sha"
assets="$RUNNER_TEMP/go-release/assets"
six="checksums.txt tool.rb tool_1.2.3_darwin_amd64.tar.gz tool_1.2.3_darwin_arm64.tar.gz tool_1.2.3_linux_amd64.tar.gz tool_1.2.3_linux_arm64.tar.gz"
# shellcheck disable=SC2012 # six names of this table's own making
same "build puts the six files in one directory" "$(LC_ALL=C ls "$assets" | tr '\n' ' ')" "$six "
is "build says where the files are" grep -qx "assets=$assets" "$GITHUB_OUTPUT"
is "the cask's desc is the repository's description" grep -qF 'desc "A tool that \"quotes\""' "$assets/tool.rb"
is "the cask's urls name the repository's release" grep -qF 'url "https://github.com/acme/tool/releases/download/v#{version}/tool_#{version}_darwin_arm64.tar.gz"' "$assets/tool.rb"
same "the tag is made in the checkout" "$(git -C "$mod" tag --points-at HEAD)" v1.2.3
first_sums="$(cat "$assets/checksums.txt")"

# A second file that an earlier run left, attached after start: attach takes it off.
jq '.assets += [{id: 55, name: "stray.txt", size: 1, state: "uploaded", digest: null}]' "$STUB_HOME/release.json" > "$STUB_HOME/r" && mv "$STUB_HOME/r" "$STUB_HOME/release.json"
: > "$STUB_HOME/calls.log"
step "$mod" v1.2.3 false attach
want "the files are attached" 0 "the draft v1.2.3 holds the six files of $head_sha"
calls "each file is verified against the commit, then the draft is emptied, and checksums.txt goes last" "verify checksums.txt --repo acme/tool --source-digest $head_sha
verify tool.rb --repo acme/tool --source-digest $head_sha
verify tool_1.2.3_darwin_amd64.tar.gz --repo acme/tool --source-digest $head_sha
verify tool_1.2.3_darwin_arm64.tar.gz --repo acme/tool --source-digest $head_sha
verify tool_1.2.3_linux_amd64.tar.gz --repo acme/tool --source-digest $head_sha
verify tool_1.2.3_linux_arm64.tar.gz --repo acme/tool --source-digest $head_sha
list
delete stray.txt
upload tool.rb
upload tool_1.2.3_darwin_amd64.tar.gz
upload tool_1.2.3_darwin_arm64.tar.gz
upload tool_1.2.3_linux_amd64.tar.gz
upload tool_1.2.3_linux_arm64.tar.gz
upload checksums.txt
read"
same "the draft holds the six files and no other" "$(holds | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" "$six "

# The attach step again, over the same build, with one thing wrong each time.
again() {
  rm -f "$STUB_HOME"/unattested-* "$STUB_HOME"/fail-* "$STUB_HOME"/short-* "$STUB_HOME"/digest-*
  draft v1.2.3 "$head_sha" tool_1.2.2_darwin_arm64.tar.gz
  : > "$STUB_HOME/calls.log"
}

again
touch "$STUB_HOME/unattested-tool.rb"
step "$mod" v1.2.3 false attach
want "a file without an attestation of the commit stops the run" 1 "tool.rb has no attestation that says it was built from $head_sha"
same "and the draft is as it was" "$(holds)" "tool_1.2.2_darwin_arm64.tar.gz"
same "after three tries" "$(grep -c '^verify tool.rb ' "$STUB_HOME/calls.log")" 3

again
draft v1.2.3 2222222222222222222222222222222222222222 newer.tar.gz
step "$mod" v1.2.3 false attach
want "a draft that moved during the build is refused" 1 "points at 2222222222222222222222222222222222222222, and this run builds $head_sha"
same "and the newer run's file is left alone" "$(holds)" "newer.tar.gz"

again
jq '.draft = false' "$STUB_HOME/release.json" > "$STUB_HOME/r" && mv "$STUB_HOME/r" "$STUB_HOME/release.json"
step "$mod" v1.2.3 false attach
want "a draft that was published during the build is refused" 1 "v1.2.3 is published already"
same "and the release is as it was" "$(holds)" "tool_1.2.2_darwin_arm64.tar.gz"

again
touch "$STUB_HOME/fail-upload-tool_1.2.3_darwin_arm64.tar.gz"
step "$mod" v1.2.3 false attach
want "an upload that fails stops the run" 1 "could not attach tool_1.2.3_darwin_arm64.tar.gz"
case " $(holds) " in *" checksums.txt "*) bad "checksums.txt was attached to a draft that lacks a file: $(holds)" ;; *) ok "and the draft has no checksums.txt" ;; esac

again
touch "$STUB_HOME/short-tool_1.2.3_linux_arm64.tar.gz"
step "$mod" v1.2.3 false attach
want "an asset of another size fails the read-back" 1 "does not hold the files that this run built"

again
touch "$STUB_HOME/digest-tool.rb"
step "$mod" v1.2.3 false attach
want "an asset of another sha256 fails the read-back" 1 "holds a tool.rb with another sha256"

again
step "$mod" v1.2.3 true attach
want "attach refuses to run in a dry run" 1 "ran in a dry run"

# ------------------------------------------------- the check, over that build
# Each case breaks one thing in a copy of the dist directory and puts it back.
cp -R "$mod/dist" "$tmp/dist.good"
broken() {
  rm -rf "$mod/dist"
  cp -R "$tmp/dist.good" "$mod/dist"
}
step "$mod" v1.2.3 true check 1.2.3
want "the build passes the check on its own" 0 "checked: tool 1.2.3"

broken
rm "$mod/dist/tool_1.2.3_linux_arm64.tar.gz"
step "$mod" v1.2.3 true check 1.2.3
want "a missing archive fails the check" 1 "there is no dist/tool_1.2.3_linux_arm64.tar.gz"

broken
cp "$mod/dist/tool_1.2.3_linux_arm64.tar.gz" "$mod/dist/tool_1.2.3_windows_amd64.tar.gz"
step "$mod" v1.2.3 true check 1.2.3
want "an archive of another platform fails the check" 1 "tool_1.2.3_windows_amd64.tar.gz is not the archive of a platform"

broken
sed 's/^[0-9a-f]\{8\}/00000000/' "$tmp/dist.good/checksums.txt" > "$mod/dist/checksums.txt"
step "$mod" v1.2.3 true check 1.2.3
want "a checksum of other bytes fails the check" 1 "checksums.txt gives another sha256"

broken
sed 's/sha256 "[0-9a-f]\{8\}/sha256 "00000000/' "$tmp/dist.good/homebrew/Casks/tool.rb" > "$mod/dist/homebrew/Casks/tool.rb"
step "$mod" v1.2.3 true check 1.2.3
want "a cask of other bytes fails the check" 1 "the cask does not hold the sha256"

broken
step "$mod" v1.2.3 true check 1.2.4
want "a build of another version than the tag fails the check" 1 "GoReleaser built version 1.2.3, and the tag asks for 1.2.4"
broken

# One commit and one version give the same bytes again.
fresh
step "$mod" v1.2.3 true start
step "$mod" v1.2.3 true build
want "a second build of the same commit passes" 0 "checked: tool 1.2.3"
same "and gives the same archives, byte for byte" "$(cat "$RUNNER_TEMP/go-release/assets/checksums.txt")" "$first_sums"
calls "a dry run asks GitHub for the description alone" "repo"
is "the summary of a dry run says that nothing was attached" grep -q 'nothing was attested' "$GITHUB_STEP_SUMMARY"

# ------------------------------------------------------------ other modules
fresh
step "$v2" v2.0.0 true start
step "$v2" v2.0.0 true build
want "a module whose path ends in /v2 builds at v2.0.0, under the repository's name" 0 "checked: tool 2.0.0"

fresh
DIR=apps/cli step "$nested" v1.2.3 true start
DIR=apps/cli step "$nested" v1.2.3 true build
want "a tool in apps/cli builds with dir, and says its version and commit" 0 "checked: tool 1.2.3 of $(git -C "$nested" rev-parse HEAD)"
# shellcheck disable=SC2012 # six names of this table's own making
same "and its six files have the names that a tool at the root gets" "$(LC_ALL=C ls "$RUNNER_TEMP/go-release/assets" | tr '\n' ' ')" "$six "

snap="$tmp/snap/tool"
repo "$snap" example.invalid/acme/tool tool
fresh
step "$snap" "" true start
step "$snap" "" true build
want "a repository without a tag builds a snapshot" 0 "checked: tool 0.0.0-SNAPSHOT-"
git -C "$snap" tag v0.0.0
fresh
step "$snap" "" true start
step "$snap" "" true build
want "a repository whose one tag is v0.0.0 builds a snapshot" 0 "checked: tool 0.0.0-SNAPSHOT-"
same "a snapshot makes no tag" "$(git -C "$snap" tag)" v0.0.0

unstamped="$tmp/unstamped/tool"
repo "$unstamped" example.invalid/acme/tool tool unstamped
fresh
step "$unstamped" v1.2.3 true start
step "$unstamped" v1.2.3 true build
want "a binary that does not say its version fails the check" 1 "does not name the version 1.2.3"
is "and no file is put up for attaching" test ! -e "$RUNNER_TEMP/go-release/assets"

astray="$tmp/astray/tool"
DIR=apps/cli repo "$astray" example.invalid/acme/tool tool unstamped
fresh
DIR=apps/cli step "$astray" v1.2.3 true start
DIR=apps/cli step "$astray" v1.2.3 true build
want "with dir, the failed check names the package in that directory" 1 "the variable Version in its package apps/cli/internal/version"

nocommit="$tmp/nocommit/tool"
repo "$nocommit" example.invalid/acme/tool tool no-commit
fresh
step "$nocommit" "" true start
step "$nocommit" "" true build
want "a snapshot whose binary does not say its commit fails the check" 1 "does not name the commit"

echo
if [ "$fails" -eq 0 ]; then
  echo "go-release: all cases pass"
else
  echo "go-release: $fails case(s) failed"
  exit 1
fi
