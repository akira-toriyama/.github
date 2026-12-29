#!/usr/bin/env bash
# The steps of actions/go-release, as subcommands of one script, so that
# tests/go-release.test.sh runs what the action runs. action.yml only installs
# the tools between them. What the action is for, and what a repository must
# hold: docs/go-release.md.
#
#   start    read the inputs. In a run that attaches, find the draft, refuse it
#            unless it points at this run's commit, and take its files off.
#   build    refuse a version whose major the module path does not carry, build
#            with GoReleaser, check what it built, and put the files to attach
#            in one directory.
#   check    the check alone, over ./dist. `build` runs it.
#   attach   read each file's attestation back, find the draft again, and
#            attach the files, checksums.txt last.
#
# Environment:
#   TAG                the version to build, vX.Y.Z. Empty builds a snapshot.
#   DIR                the directory of cmd/<name> and internal/version, in the
#                      root module. Empty is the root.
#   DRY_RUN            `true` builds and checks, and writes nothing to GitHub.
#   GITHUB_REPOSITORY  owner/name. The name is the name of the binary, of
#                      ./cmd/<name>, of the archives and of the cask.
#   GITHUB_SHA         the commit of the run (start, build).
#   RUNNER_TEMP        the steps keep their state in $RUNNER_TEMP/go-release.
#   GH_TOKEN           for gh. `build` reads the repository's description with
#                      it, and `start` and `attach` read and write the draft.
#   GITHUB_OUTPUT      `start` writes `attach` and `home`, `build` writes `assets`.
#   GORELEASER         the GoReleaser to run. Default: `goreleaser` on PATH.
#
# Every refusal is one `::error::` line that says what to do next, and exit 1.
# After `start`, the draft holds no file, or files of the commit that it points
# at: a part of them when an upload failed. checksums.txt is
# attached last, so a draft that has it has them all.
#
# No EXIT trap, and every variable that `set -u` could stop on is checked at the
# top of its step: macOS /bin/bash 3.2 exits 0 when `set -u` stops a script that
# has an EXIT trap (bump-formula.sh has the measurement).
set -euo pipefail
# One order for every sort and every glob, whatever the runner's locale is.
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The platforms of goreleaser.yaml, written a second time on purpose: the check
# is to fail when the configuration stops building one of them.
platforms="darwin_amd64 darwin_arm64 linux_amd64 linux_arm64"

die() {
  echo "::error::$*"
  exit 1
}

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

size() {
  wc -c < "$1" | tr -d ' '
}

# Sets tag, dry_run, name, prefix, attach, work and, with a tag, major. prefix
# is empty, or dir with a / after it.
read_inputs() {
  : "${GITHUB_REPOSITORY?}" "${RUNNER_TEMP?}"
  tag="${TAG:-}"
  dry_run="${DRY_RUN:-}"
  major=""
  case "$dry_run" in
    true | false) ;;
    *) die "dry-run is '$dry_run', and it must be 'true' or 'false'." ;;
  esac
  if [ -n "$tag" ]; then
    local re='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
    [[ "$tag" =~ $re ]] || die "tag is '$tag', and it must be vX.Y.Z, the 'next' output of glyph's release workflow. A release candidate is not built here."
    major="${BASH_REMATCH[1]}"
  elif [ "$dry_run" = false ]; then
    die "tag is empty, and a snapshot has no draft to go to. Gate the job on \`needs.release.outputs.next != ''\`, or pass \`dry-run: true\` to build a snapshot."
  fi
  name="${GITHUB_REPOSITORY#*/}"
  local name_re='^[A-Za-z0-9][A-Za-z0-9._-]*$'
  [[ "$name" =~ $name_re ]] || die "the repository's name is '$name', and this action names the binary after it: it must start with a letter or a digit."
  prefix=""
  if [ -n "${DIR:-}" ]; then
    local dir_re='^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$'
    [[ "$DIR" =~ $dir_re ]] || die "dir is '$DIR', and it must be the path of a directory from the root of the repository: names of letters, digits, '_' and '-', joined by '/', such as apps/cli."
    prefix="$DIR/"
  fi
  attach=false
  if [ -n "$tag" ] && [ "$dry_run" = false ]; then
    attach=true
  fi
  work="$RUNNER_TEMP/go-release"
}

# The one draft named $tag, as $work/draft.json, and its target in $target.
# The list, not the tag's own endpoint: GitHub answers 404 there for a draft.
read_draft() {
  local all="$work/releases.json" named="$work/named.json" count
  gh api --paginate "repos/$GITHUB_REPOSITORY/releases?per_page=100" > "$all" \
    || die "could not list the releases of $GITHUB_REPOSITORY. Nothing was attached. Run the job again."
  jq -s --arg tag "$tag" '[.[][] | select(.tag_name == $tag)]' "$all" > "$named" \
    || die "the list of the releases of $GITHUB_REPOSITORY is not JSON. Nothing was attached. Run the job again."
  if jq -e 'any(.[]; .draft == false)' "$named" >/dev/null; then
    die "$tag is published already, and files go to a draft only. Nothing was attached. Land the next change on the default branch: glyph drafts the next version, and its run attaches the files."
  fi
  count="$(jq 'length' "$named")"
  if [ "$count" -eq 0 ]; then
    die "there is no draft release named $tag. Nothing was attached. A later push may have changed the version, and then its run attaches its own files. Otherwise check that glyph's release job wrote the draft, and that this job has \`contents: write\`: without it, a token sees no draft."
  fi
  if [ "$count" -gt 1 ]; then
    die "$count draft releases are named $tag ($(jq -r 'map(.id | tostring) | join(", ")' "$named")). Nothing was attached. Delete the ones that glyph did not write, and run the job again."
  fi
  jq '.[0]' "$named" > "$work/draft.json"
  target="$(jq -r '.target_commitish' "$work/draft.json")"
}

# $1 is the commit that this run builds.
refuse_another_target() {
  [ "$target" = "$1" ] && return 0
  die "the draft $tag points at $target, and this run builds $1. Nothing was attached. A later push has moved the draft, or this is a second run of an older one: the run of $target attaches its own files."
}

# Takes every file off the draft. A file of another version has another name,
# so replacing by name would leave it beside the new ones.
clear_draft() {
  local list="$work/old-assets.tsv" id asset
  jq -r '.assets[] | "\(.id)\t\(.name)"' "$work/draft.json" > "$list"
  while IFS=$'\t' read -r id asset; do
    gh api -X DELETE "repos/$GITHUB_REPOSITORY/releases/assets/$id" >/dev/null \
      || die "could not delete $asset from the draft $tag. Run the job again: it starts by deleting what the draft holds."
    echo "deleted $asset, which an earlier run attached"
  done < "$list"
}

cmd_start() {
  read_inputs
  : "${GITHUB_OUTPUT?}"
  rm -rf "${RUNNER_TEMP:?}/go-release"
  mkdir -p "$work"
  if [ "$attach" = true ]; then
    : "${GITHUB_SHA?}"
    read_draft
    refuse_another_target "$GITHUB_SHA"
    # Before the build, so that a build that fails leaves no file of an earlier
    # commit on a draft that points at this one.
    clear_draft
    echo "the draft $tag points at $GITHUB_SHA and holds no file now"
  elif [ -n "$tag" ]; then
    echo "dry run: builds $tag and checks it, and writes nothing to GitHub"
  else
    echo "dry run: builds a snapshot and checks it, and writes nothing to GitHub"
  fi
  {
    echo "attach=$attach"
    echo "home=$here"
  } >> "$GITHUB_OUTPUT"
}

# Go resolves a module by the /vN at the end of its path, and a tag alone adds
# nothing: v2.0.0 over a path without /v2 is no version of the module, and
# `go install …@latest` keeps answering the last v1. The rule and its history
# are in glyph's goreleaser.yml, in the step "the tag's major is the module
# path's".
refuse_another_major() {
  local path have want
  [ -f go.mod ] || die "there is no go.mod at the root of the repository, and this action builds the module there."
  path="$(sed -En 's/^module[[:space:]]+([^[:space:]]+)[[:space:]]*$/\1/p' go.mod | head -n 1)"
  [ -n "$path" ] || die "go.mod names no module path, so nothing says which major $tag belongs to."
  have="$(printf '%s\n' "$path" | sed -En 's#^.*(/v[0-9]+)$#\1#p')"
  want=""
  if [ "$major" -ge 2 ]; then
    want="/v$major"
  fi
  [ "$have" = "$want" ] && return 0
  local base="${path%"$have"}"
  if [ -n "$want" ]; then
    die "the next version is $tag, and go.mod's module path is $path, which ends in ${have:-no /vN}. Go would not serve $tag as a version of that module. Nothing was built. Move the module path to $base$want, in go.mod and in every import, on the default branch: the run of that commit builds $tag."
  fi
  die "the next version is $tag, and go.mod's module path is $path, whose $have says major ${have#/v}. Nothing was built. Either the path moved too early, and it goes back to $base, or the commit that moved it lacks the sigil that makes the next version ${have#/}.0.0."
}

# What GoReleaser left in ./dist, against what a release needs. $1 is the
# expected version without its v, or empty for a snapshot, whose version is
# GoReleaser's to make up.
cmd_check() {
  read_inputs
  local want_version="${1:-}" meta=dist/metadata.json version commit head fail=0
  [ -f "$meta" ] || die "there is no $meta: GoReleaser did not run to its end."
  version="$(jq -r '.version // ""' "$meta")"
  commit="$(jq -r '.commit // ""' "$meta")"
  [ -n "$version" ] && [ -n "$commit" ] || die "$meta names no version or no commit."
  note() {
    echo "::error::$*"
    fail=1
  }
  if [ -n "$want_version" ] && [ "$version" != "$want_version" ]; then
    note "GoReleaser built version $version, and the tag asks for $want_version."
  fi
  head="$(git rev-parse HEAD)"
  [ "$commit" = "$head" ] || note "GoReleaser built commit $commit, and the checkout is at $head."

  # The archives: one for each platform, and no other.
  local platform archive found
  for found in dist/*.tar.gz; do
    [ -f "$found" ] || continue
    platform="${found#dist/"$name"_"$version"_}"
    platform="${platform%.tar.gz}"
    case " $platforms " in
      *" $platform "*) ;;
      *) note "$found is not the archive of a platform that this action releases ($platforms)." ;;
    esac
  done
  local sums=dist/checksums.txt cask="dist/homebrew/Casks/$name.rb" lines sum
  [ -f "$sums" ] || note "there is no $sums."
  [ -f "$cask" ] || note "there is no $cask."
  for platform in $platforms; do
    archive="${name}_${version}_${platform}.tar.gz"
    if [ ! -f "dist/$archive" ]; then
      note "there is no dist/$archive."
      continue
    fi
    sum="$(sha256 "dist/$archive")"
    if [ -f "$sums" ]; then
      lines="$(awk -v f="$archive" '$2 == f' "$sums" | wc -l | tr -d ' ')"
      [ "$lines" = 1 ] || note "checksums.txt names $archive on $lines lines, and it must name it once."
      [ "$(awk -v f="$archive" '$2 == f { print $1 }' "$sums" | head -n 1)" = "$sum" ] \
        || note "checksums.txt gives another sha256 for $archive than the file has."
    fi
    if [ -f "$cask" ]; then
      grep -qF "sha256 \"$sum\"" "$cask" || note "the cask does not hold the sha256 of $archive."
    fi
    # What an archive holds: the binary, and the two files every release ships.
    [ "$(tar -tzf "dist/$archive" | LC_ALL=C sort | tr '\n' ' ')" = "$(printf '%s\n' LICENSE README.md "$name" | LC_ALL=C sort | tr '\n' ' ')" ] \
      || note "dist/$archive does not hold exactly LICENSE, README.md and $name."
  done
  if [ -f "$cask" ]; then
    grep -qF "version \"$version\"" "$cask" || note "the cask does not say version \"$version\"."
  fi

  # The binary of this machine must say the version and the commit. A linker
  # flag that names a variable the module does not have stamps nothing and
  # fails nothing, and the binary then says "dev".
  local os arch out rest hex stamped=0
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    aarch64 | arm64) arch=arm64 ;;
    *) arch="" ;;
  esac
  archive="dist/${name}_${version}_${os}_${arch}.tar.gz"
  if [ -z "$arch" ] || [ ! -f "$archive" ]; then
    note "no archive was built for this machine ($os, $(uname -m)), so no binary can be run. Run this action on a Linux or macOS runner, amd64 or arm64."
  else
    rm -rf "$work/run"
    mkdir -p "$work/run"
    tar -xzf "$archive" -C "$work/run" "$name"
    # Without the token: the binary holds the code of every dependency.
    out="$(env -u GH_TOKEN -u GITHUB_TOKEN "$work/run/$name" --version 2>&1 | head -n 1)" || true
    local escaped="${version//./\\.}"
    escaped="${escaped//+/\\+}"
    local version_re="(^|[^0-9A-Za-z.+-])${escaped}([^0-9A-Za-z.+-]|\$)"
    if [[ ! "$out" =~ $version_re ]]; then
      note "\`$name --version\` prints '$out', which does not name the version $version. The module must have the variable Version in its package ${prefix}internal/version, and print it."
    fi
    # Outside the version: a snapshot's version ends in the short commit.
    rest="${out/"$version"/}"
    for hex in $(printf '%s\n' "$rest" | grep -oE '[0-9a-f]{7,40}' || true); do
      case "$commit" in "$hex"*) stamped=1 ;; esac
    done
    [ "$stamped" -eq 1 ] || note "\`$name --version\` prints '$out', which does not name the commit $commit by its first 7 characters or more. The module must have the variable Commit in its package ${prefix}internal/version, and print it."
  fi
  [ "$fail" -eq 0 ] || exit 1
  echo "checked: $name $version of $commit — 4 archives, checksums.txt, $name.rb, and a binary that says its version and commit"
}

cmd_build() {
  read_inputs
  : "${GITHUB_SHA?}" "${GITHUB_OUTPUT?}"
  [ -d "$work" ] || die "the step \`start\` did not run before \`build\`."
  local commit description missing
  commit="$(git rev-parse HEAD)"
  if [ "$attach" = true ] && [ "$commit" != "$GITHUB_SHA" ]; then
    die "the checkout is at $commit, and the run is for $GITHUB_SHA. Nothing was built."
  fi
  if [ -n "$tag" ]; then
    refuse_another_major
  fi
  [ -f go.mod ] || die "there is no go.mod at the root of the repository, and this action builds the module there."
  [ -d "${prefix}cmd/$name" ] || die "there is no ${prefix}cmd/$name. This action builds the package cmd/<the repository's name> into the binary of that name, and looks for it at the root, or in the directory that the input \`dir\` names."
  for missing in LICENSE README.md; do
    [ -f "$missing" ] || die "there is no $missing at the root of the repository, and every archive holds one."
  done

  # The cask's description is the repository's, so that no file holds a second
  # wording of it.
  description="$(gh api "repos/$GITHUB_REPOSITORY" | jq -r '.description // ""')" \
    || die "could not read the description of $GITHUB_REPOSITORY. Nothing was built. Run the job again."
  [ -n "$description" ] || die "$GITHUB_REPOSITORY has no description, and the cask takes its \`desc\` from it. Nothing was built. Give it one: gh repo edit $GITHUB_REPOSITORY --description '<one line>'"

  # Without a name GoReleaser takes the last element of the module path, which
  # is "v2" once the path ends in /v2 (v2.20.7: it then looks for cmd/v2).
  {
    printf 'project_name: "%s"\n' "$name"
    cat "$here/goreleaser.yaml"
  } > "$work/goreleaser.yaml"

  local args=(release --clean "--skip=publish,announce" --config "$work/goreleaser.yaml")
  if [ -n "$tag" ]; then
    # GoReleaser builds a version only from a tag on HEAD, and the tag of a
    # draft exists once the draft is published. So the tag is made here, in
    # this checkout alone. Nothing pushes it.
    local have
    if have="$(git rev-parse -q --verify "refs/tags/$tag^{commit}")"; then
      [ "$have" = "$commit" ] || die "the tag $tag exists already, on $have, and this run builds $commit. Nothing was built. That version is taken: the next change on the default branch gets the next one."
    else
      git tag "$tag" "$commit"
    fi
    # Stated, so that GoReleaser does not pick another tag of this commit.
    export GORELEASER_CURRENT_TAG="$tag"
  else
    unset GORELEASER_CURRENT_TAG
    args+=(--snapshot)
  fi
  export GO_RELEASE_PREFIX="$prefix"
  export CASK_DESCRIPTION="$description"
  export GITHUB_REPOSITORY_OWNER="${GITHUB_REPOSITORY%%/*}"
  # The build needs no token.
  env -u GH_TOKEN -u GITHUB_TOKEN "${GORELEASER:-goreleaser}" "${args[@]}"

  cmd_check "${tag#v}"

  # One directory holds what is attested and what is attached, so the two sets
  # cannot differ.
  local version assets="$work/assets" platform
  version="$(jq -r '.version' dist/metadata.json)"
  rm -rf "$assets"
  mkdir -p "$assets"
  for platform in $platforms; do
    cp "dist/${name}_${version}_${platform}.tar.gz" "$assets/"
  done
  cp dist/checksums.txt "dist/homebrew/Casks/$name.rb" "$assets/"
  printf '%s\n' "$commit" > "$work/commit"
  echo "assets=$assets" >> "$GITHUB_OUTPUT"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "## $name $version, built from \`$commit\`"
      echo
      echo '```'
      cat dist/checksums.txt
      echo '```'
      if [ "$attach" = false ]; then
        echo
        echo "A dry run: nothing was attested, and nothing was attached to a release."
      fi
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

cmd_attach() {
  read_inputs
  [ "$attach" = true ] || die "the step \`attach\` ran in a dry run. action.yml gates it on the output \`attach\` of \`start\`."
  local assets="$work/assets" commit file base try verified
  [ -d "$assets" ] && [ -f "$work/commit" ] || die "the step \`build\` did not run to its end before \`attach\`."
  commit="$(cat "$work/commit")"

  # Each file that is about to be attached, read back the way a user reads it:
  # a file without an attestation of this commit is not attached. The store
  # can lag behind the step that wrote the attestation, so each file gets three
  # tries.
  for file in "$assets"/*; do
    base="$(basename "$file")"
    verified=0
    for try in 1 2 3; do
      if gh attestation verify "$file" --repo "$GITHUB_REPOSITORY" --source-digest "$commit" >/dev/null; then
        verified=1
        break
      fi
      [ "$try" -eq 3 ] || sleep 5
    done
    [ "$verified" -eq 1 ] || die "$base has no attestation that says it was built from $commit in $GITHUB_REPOSITORY. Nothing was attached. Run the job again."
    echo "attested: $base"
  done

  # The draft again, now: it is the one thing that another run can have moved
  # since the start.
  read_draft
  refuse_another_target "$commit"
  clear_draft

  local upload
  upload="$(jq -r '.upload_url' "$work/draft.json")"
  upload="${upload%%\{*}"
  attach_one() {
    gh api -X POST "$upload?name=$1" -H 'Content-Type: application/octet-stream' --input "$assets/$1" >/dev/null \
      || die "could not attach $1 to the draft $tag. The draft holds a part of the files, and no checksums.txt. Run the job again: it starts by deleting what the draft holds."
    echo "attached: $1"
  }
  for file in "$assets"/*; do
    base="$(basename "$file")"
    [ "$base" = checksums.txt ] || attach_one "$base"
  done
  # Last, so that a draft with checksums.txt holds every file.
  attach_one checksums.txt

  # What the draft holds now, against what was built.
  local id now="$work/attached.json" want have
  id="$(jq -r '.id' "$work/draft.json")"
  gh api "repos/$GITHUB_REPOSITORY/releases/$id" > "$now" \
    || die "the files were attached to the draft $tag, and the draft could not be read back. Run the job again."
  want="$(for file in "$assets"/*; do printf '%s %s\n' "$(basename "$file")" "$(size "$file")"; done | LC_ALL=C sort)"
  have="$(jq -r '.assets[] | select(.state == "uploaded") | "\(.name) \(.size)"' "$now" | LC_ALL=C sort)"
  if [ "$want" != "$have" ]; then
    echo "built:"
    printf '%s\n' "$want"
    echo "on the draft:"
    printf '%s\n' "$have"
    die "the draft $tag does not hold the files that this run built, by name and size. Run the job again: it starts by deleting what the draft holds."
  fi
  # GitHub states the sha256 of an asset. Where it does, the bytes are compared
  # too.
  local stated
  for file in "$assets"/*; do
    base="$(basename "$file")"
    stated="$(jq -r --arg name "$base" '.assets[] | select(.name == $name) | .digest // ""' "$now")"
    if [ -n "$stated" ] && [ "$stated" != "sha256:$(sha256 "$file")" ]; then
      die "the draft $tag holds a $base with another sha256 than the one this run built. Run the job again: it starts by deleting what the draft holds."
    fi
  done
  [ "$(jq -r '.target_commitish' "$now")" = "$commit" ] \
    || die "the draft $tag moved to $(jq -r '.target_commitish' "$now") while the files of $commit were attached. The run of that commit replaces them."
  echo "the draft $tag holds the six files of $commit"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo
      echo "Attested, and attached to the draft release \`$tag\`. Publishing the draft is the release."
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

case "${1:-}" in
  start) cmd_start ;;
  build) cmd_build ;;
  check)
    shift
    cmd_check "${1:-}"
    ;;
  attach) cmd_attach ;;
  *)
    echo "usage: go-release.sh start|build|check [version]|attach" >&2
    exit 2
    ;;
esac
