#!/usr/bin/env bash
# Raise the `toolchain` line of the fleet's go.mod files to the newest patch of
# the Go minor each one is on — one pull request per repo, opened here and
# merged by the repo's own required checks. go-toolchain-bump.yml runs this
# with FLEET_SYNC_PAT.
#
#   usage:  go-toolchain-bump.sh <owner> [only-repo]
#   env:    APPLY=1 writes; anything else is a dry run that reads everything and
#           writes nothing (the fleet-sync shape: dispatch defaults to dry)
#           NAME_PRIVATE=1 prints the names of private repositories, which are left
#           out by default (scripts/private-names.sh)
#           BOT_ID  the user id of hub-go-toolchain-bump[bot]. Required with
#           APPLY=1, never read without it (see THE AUTHOR)
#   stdout: one line per repo that has a root go.mod —
#             no-toolchain / up-to-date / would-bump / landed / level
#           then, for that repo, pr-opened / pr-exists and one line per stale
#           pull — closed-stale / would-close-stale / stale-left;
#           `::warning::` for what was left to a person, then `done: …` with
#           every count, and the same as a step-summary table when
#           GITHUB_STEP_SUMMARY is set
#   exit:   0 when nothing failed; 1 when the target list or the repo list
#           could not be read, the rewriter refused its own output, the
#           writer's bot does not resolve, or a write failed; 2 usage
#
# WHY A HUB JOB RAISES THIS LINE. Dependabot's gomod updater never moves it and
# Go's standard-library advisories raise no Dependabot alert, so a stdlib fix
# reaches a repo only when a person edits one line — and until then govulncheck
# is red on its main (2026-11-30 prq; 2026-12-11 glyph, cifail and prq; t-ernq).
# scripts/go-toolchain-rewrite.sh is the edit; this script decides WHICH repos
# need it, to WHAT, and lands the result.
#
# THE TARGET is the newest patch of the minor the line is already on, read
# from the module proxy's toolchain list — the `v0.0.1-go1.N.P.linux-amd64`
# lines of proxy.golang.org/golang.org/toolchain/@v/list. That is the list
# `go get toolchain@patch` reads, and the place a GOTOOLCHAIN switch downloads
# from, so a version written here is one every developer's `go` can fetch
# (go.dev/dl can name a release the proxy does not serve yet). A minor is
# never crossed: a patch is the machine's, a minor is a person's. An
# end-of-life minor still moves to its own last patch, as `go get` does.
#
# WHICH REPOS. Every non-archived source repo of <owner> whose default branch
# has a go.mod at its root. Only the root: a module in a subdirectory is not
# read. Each repo is read at ONE tip sha of its default branch, and that sha is
# the parent the branch is built on.
#   - no toolchain line: out of scope, one quiet `no-toolchain:` line. Most Go
#     repos of the fleet are this; it is not a finding.
#   - the line at the target, or a `go` line that already requires the target:
#     `up-to-date:`.
#   - a line the rewriter refuses (exit 4: two lines, the block form, an
#     indent, `default`, a custom or prerelease toolchain, a patch newer than
#     the proxy lists): a warning, nothing written, left to a person.
#   - a rewriter exit 3, or any other: a bug in the rewriter. The run fails.
#
# THE WRITE is scripts/fleet-branch-land.sh: the branch `go-toolchain/<want>`
# is one commit on the tip this run read, rebuilt on every run and left alone
# when it already is that. A branch carrying a commit another author wrote is
# not rebuilt (the lander's exit 3). The pull request's title is the commit's
# subject, `:arrow_up:(deps)~ raise the Go toolchain to <want> (<from> -> <want>)`:
# fleet-automerge reads the pair from it (scripts/automerge-tier.sh), and the
# `~` asks for a patch release at the repo's next tag, because the toolchain
# decides the standard library a shipped binary links. Merging releases
# nothing by itself.
#
# THE AUTHOR is hub-go-toolchain-bump[bot], an App registered on this account
# for attribution only. fleet-automerge arms a `go-toolchain/` pull only when
# every commit on it carries that author, and the lander asks GitHub who holds
# the login before it writes (its exit 4). So this script cannot land before
# the App exists: APPLY=1 without BOT_ID is a usage error, and a BOT_ID that is
# not the App's fails every landing.
#
# ITS OWN STALE PULLS ARE ITS OWN TO CLOSE. A writer that runs unattended on
# every Go patch would otherwise leave `go-toolchain/go1.N.<older>` pulls open
# behind each new one. After a repo's state is settled this run closes every
# open `go-toolchain/` pull of that repo that is not on the branch the repo
# needs now — all of them when the repo needs none — with a comment that says
# why, and deletes the branch. It closes only what it wrote: a pull the PAT
# user did not open, and a pull carrying a commit another author wrote, are
# each a `stale-left` warning. A repo whose new branch or pull could not be
# written this run keeps its older pulls.
#
# TO STOP A BUMP, label its pull `hold`: fleet-automerge leaves it open. A pull
# that is closed instead is opened again by the next run, as long as the line
# is still behind.
set -uo pipefail

owner="${1:-}"; only="${2:-}"
if [ -z "$owner" ]; then
  echo "usage: go-toolchain-bump.sh <owner> [only-repo]" >&2
  exit 2
fi
apply="${APPLY:-0}"
dry=true; [ "$apply" = "1" ] && dry=false
bot='hub-go-toolchain-bump[bot]'
bot_id="${BOT_ID:-}"
if [ "$apply" = "1" ]; then
  case "$bot_id" in
    ''|0*|*[!0123456789]*)
      echo "go-toolchain-bump.sh: APPLY=1 needs BOT_ID, the user id of $bot — got '${bot_id}'. Nothing was read or written." >&2
      exit 2 ;;
  esac
fi

here="$(cd "$(dirname "$0")" && pwd)"
# What a line may print about a repo: $label, never $name or $full.
# shellcheck source=scripts/private-names.sh
. "$here/private-names.sh" || exit 1
rewrite="$here/go-toolchain-rewrite.sh"
land="$here/fleet-branch-land.sh"
for f in "$rewrite" "$land"; do
  [ -f "$f" ] || { echo "::error::go-toolchain-bump: $f is missing" >&2; exit 1; }
done

list_url='https://proxy.golang.org/golang.org/toolchain/@v/list'

bumps=0 landed=0 level=0 prs=0 up_to_date=0 no_toolchain=0 no_go_mod=0
closed_stale=0 would_close=0 stale_left=0 unfixable=0 skipped=0 failed=0 nrepos=0

fail()  { echo "::error::go-toolchain-bump: failed: $1"; failed=$((failed + 1)); }
skip()  { echo "::warning::go-toolchain-bump: $1 — it was NOT examined this run"; skipped=$((skipped + 1)); }
# The words of gh or of a helper, from a file, for one line of the log.
label=""
oneline() { unless_private "$label" "$(cat "$1")" 300; }

work="$(mktemp -d "${TMPDIR:-/tmp}/go-toolchain-bump.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
err="$work/err"

# The targets, once per run: "<minor> <newest patch>" per Go minor. Sorted
# numerically, so the last line of a minor is its newest patch.
if ! curl -fsSL --retry 3 --max-time 60 "$list_url" > "$work/list" 2>"$err"; then
  echo "::error::go-toolchain-bump: cannot read $list_url: $(oneline "$err")" >&2
  exit 1
fi
newest="$(sed -n 's/^v0\.0\.1-go1\.\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.linux-amd64$/\1 \2/p' "$work/list" \
  | sort -k1,1n -k2,2n | awk '{ last[$1] = $2 } END { for (m in last) print m, last[m] }')"
if [ -z "$newest" ]; then
  echo "::error::go-toolchain-bump: $list_url names no go1.N.P.linux-amd64 release — refusing to pick a target from it" >&2
  exit 1
fi
newest_patch() { printf '%s\n' "$newest" | awk -v m="$1" '$1 == m { print $2 }'; }

# "<name> <visibility> <default-branch>" per repo. A repo with no default branch (the
# field null, or its name empty) is an empty repo and has no go.mod to read.
if ! repos="$(gh repo list "$owner" --no-archived --source --limit 200 --json name,isFork,visibility,defaultBranchRef \
      --jq '.[] | select(.isFork == false and (.defaultBranchRef.name // "") != "") | "\(.name) \(.visibility) \(.defaultBranchRef.name)"' 2>/dev/null | sort)"; then
  echo "::error::go-toolchain-bump: cannot list $owner's repositories" >&2; exit 1
fi
[ -n "$repos" ] || { echo "::error::go-toolchain-bump: the repository list is empty — refusing to call that a fleet run" >&2; exit 1; }
if [ -n "$only" ]; then
  repos="$(printf '%s\n' "$repos" | awk -v o="$only" '$1 == o')"
  [ -n "$repos" ] || { echo "::error::go-toolchain-bump: $only is not one of $owner's non-archived source repositories" >&2; exit 1; }
fi

stale_q='[.[] | select(.headRefName | startswith("go-toolchain/"))] | sort_by(.number) | .[]
  | [.number, .headRefName, .author.login] | @tsv'

# The repo list is read on fd 4 and a repo's pull list on fd 3: gh inside the
# loops must not eat the loops' own stdin.
private_hint go-toolchain-bump
while IFS=' ' read -r -u 4 name visibility db; do
  [ -n "$name" ] || continue
  nrepos=$((nrepos + 1))
  full="$owner/$name"
  label="$(repo_label "$full" "$visibility")"
  stderr_for "$label"

  base="$(gh api "repos/$full/git/ref/heads/$db" --jq .object.sha 2>/dev/null </dev/null)" || base=""
  if [ -z "$base" ]; then skip "could not read the tip of $label@$db"; continue; fi

  if mod_json="$(gh api "repos/$full/contents/go.mod?ref=$base" 2>"$err" </dev/null)"; then
    :
  elif grep -q 'HTTP 404' "$err"; then
    no_go_mod=$((no_go_mod + 1)); continue
  else
    skip "could not read go.mod of $label@$db ($(oneline "$err"))"; continue
  fi
  orig="$work/go.mod"; new="$work/go.mod.new"
  if ! printf '%s' "$mod_json" | jq -r '.content // empty' 2>/dev/null | base64 -d > "$orig" 2>/dev/null || [ ! -s "$orig" ]; then
    skip "could not decode go.mod of $label@$db"; continue
  fi

  # What the line says now, through the rewriter's own reader.
  cur="$(bash "$rewrite" --read < "$orig" 2>"$err")"; rc=$?
  case "$rc" in
    0) ;;
    4) echo "::warning::go-toolchain-bump: $label go.mod carries a toolchain line that cannot be moved mechanically: $(oneline "$err")"
       unfixable=$((unfixable + 1)); continue ;;
    *) fail "the rewriter's reader exited $rc on $label go.mod — $(oneline "$err")"; continue ;;
  esac

  # keep: the one branch an open go-toolchain/ pull of this repo may be on.
  keep=""; settled=true; why=""
  if [ "$cur" = "no-toolchain" ]; then
    echo "no-toolchain: $label"; no_toolchain=$((no_toolchain + 1))
    why="go.mod on $db has no toolchain line"
  else
    minor="${cur#go1.}"; minor="${minor%%.*}"
    patch="$(newest_patch "$minor")"
    if [ -z "$patch" ]; then
      echo "::warning::go-toolchain-bump: $label is on $cur and the proxy lists no release of go1.$minor — left as it is"
      unfixable=$((unfixable + 1)); continue
    fi
    want="go1.$minor.$patch"

    bash "$rewrite" "$want" < "$orig" > "$new" 2>"$err"; rc=$?
    case "$rc" in
      0) ;;
      4) echo "::warning::go-toolchain-bump: $label go.mod carries a toolchain line that cannot be moved to $want mechanically: $(oneline "$err")"
         unfixable=$((unfixable + 1)); continue ;;
      *) fail "the rewriter exited $rc on $label go.mod, target $want — $(oneline "$err")"; continue ;;
    esac

    if cmp -s "$orig" "$new"; then
      if [ "$cur" = "$want" ]; then
        echo "up-to-date: $label $cur"
        why="$db is already at $cur"
      else
        echo "up-to-date: $label $cur (the go line already requires $want or newer)"
        why="the go line on $db already requires $want or newer"
      fi
      up_to_date=$((up_to_date + 1))
    else
      bumps=$((bumps + 1))
      branch="go-toolchain/$want"; keep="$branch"
      why="the target is now $want, on the branch $branch"
      title=":arrow_up:(deps)~ raise the Go toolchain to $want ($cur -> $want)"
      if [ "$apply" != "1" ]; then
        echo "would-bump: $label $cur -> $want"
      else
        land_out="$(bash "$land" "$bot" "$bot_id" "$full" "$base" "$branch" "$title"$'\n\n''go.mod' "$new:go.mod" 2>"$err" </dev/null)"; rc=$?
        case "$rc" in
          0) sha="${land_out##* }"
             case "$land_out" in
               landed\ *) echo "landed: $label $branch@${sha:0:7} ($cur -> $want)"; landed=$((landed + 1)) ;;
               *)         echo "level: $label $branch@${sha:0:7} ($cur -> $want)"; level=$((level + 1)) ;;
             esac ;;
          3) echo "::warning::go-toolchain-bump: $branch on $label carries commits this writer did not author — left as it is; update or close it by hand ($(oneline "$err"))"
             skipped=$((skipped + 1)); settled=false ;;
          4) fail "$label cannot land $branch: the writer's bot does not resolve ($(oneline "$err"))"; settled=false ;;
          *) fail "$label cannot land $branch ($(oneline "$err"))"; settled=false ;;
        esac
        if [ "$settled" = true ]; then
          # shellcheck disable=SC2016  # the backticks are markdown code spans in the PR body, not command substitution
          body="$(printf 'Raises the `toolchain` line of `go.mod` from **%s** to **%s**, the newest patch of Go 1.%s on proxy.golang.org.\n\nOnly that line changed. The rewriter refuses and writes nothing if any other byte moves.\n\nWhy a hub job opens this: Dependabot never moves the toolchain line, and a Go standard-library advisory raises no Dependabot alert. A stdlib fix reaches this repo only when this line is raised.\n\nMerging releases nothing. The `~` in the title asks for a patch release at the next tag, because the toolchain decides the standard library a shipped binary links.\n\nTo stop this bump, label the pull request `hold`. A closed one is opened again by the next run.\n\nSee `akira-toriyama/.github`: `scripts/go-toolchain-bump.sh`, `scripts/go-toolchain-rewrite.sh`.\n' \
            "$cur" "$want" "$minor")"
          if url="$(gh pr create --repo "$full" --base "$db" --head "$branch" --title "$title" --body "$body" 2>"$err" </dev/null)"; then
            echo "pr-opened: $label $(unless_private "$label" "$(printf '%s\n' "$url" | tail -n 1)")"; prs=$((prs + 1))
          elif grep -q 'already exists' "$err"; then
            echo "pr-exists: $label $branch"
          else
            fail "$label has $branch but its pull request could not be opened ($(oneline "$err"))"; settled=false
          fi
        fi
      fi
    fi
  fi

  # The stale pulls (header). Not reached for a repo left to a person above,
  # and skipped for one whose new branch or pull could not be written.
  [ "$settled" = true ] || continue
  if ! open="$(gh pr list --repo "$full" --state open --limit 50 --json number,headRefName,author \
        --jq "$stale_q" 2>/dev/null </dev/null)"; then
    skip "could not list the open pull requests of $label, so its stale go-toolchain/ pulls were not looked for"; continue
  fi
  [ -n "$open" ] || continue
  while IFS=$'\t' read -r -u 3 num head author; do
    [ -n "$num" ] || continue
    [ "$head" != "$keep" ] || continue
    tag="$label#$num"; shown="$(unless_private "$label" "$head")"
    if [ "$author" != "$owner" ]; then
      echo "::warning::go-toolchain-bump: stale-left: $tag on $shown was opened by $author, not the hub's PAT user $owner — close it by hand ($why)"
      stale_left=$((stale_left + 1)); continue
    fi
    if ! names="$(gh api --paginate "repos/$full/pulls/$num/commits" --jq '.[].commit.author.name' 2>/dev/null </dev/null)"; then
      skip "could not read the commits of $tag, so it was not closed"; continue
    fi
    others="$(printf '%s\n' "$names" | awk -v b="$bot" 'NF && $0 != b' | sort -u | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')"
    if [ -n "$others" ]; then
      echo "::warning::go-toolchain-bump: stale-left: $tag on $shown carries commit(s) not authored by $bot ($(unless_private "$label" "$others")) — close it by hand ($why)"
      stale_left=$((stale_left + 1)); continue
    fi
    if [ "$apply" != "1" ]; then
      echo "would-close-stale: $tag $shown — $why"; would_close=$((would_close + 1)); continue
    fi
    if ! gh api -X POST "repos/$full/issues/$num/comments" \
          -f "body=Closed by go-toolchain-bump: $why. Nothing on this branch was merged, and the branch is deleted." >/dev/null 2>"$err" </dev/null; then
      fail "$tag could not be commented on, so it was not closed ($(oneline "$err"))"; continue
    fi
    state="$(gh api -X PATCH "repos/$full/pulls/$num" -f state=closed --jq .state 2>"$err" </dev/null)" || state=""
    if [ "$state" != "closed" ]; then
      fail "$tag was not closed: the answer says '${state}' ($(oneline "$err"))"; continue
    fi
    echo "closed-stale: $tag $shown — $why"; closed_stale=$((closed_stale + 1))
    if ! gh api -X DELETE "repos/$full/git/refs/heads/$head" >/dev/null 2>"$err" </dev/null; then
      echo "::warning::go-toolchain-bump: $tag is closed but its branch $shown could not be deleted ($(oneline "$err")) — delete it by hand"
      skipped=$((skipped + 1))
    fi
  done 3<<<"$open"
done 4<<<"$repos"
stderr_for ""

echo "done: bumps=$bumps landed=$landed level=$level prs=$prs up-to-date=$up_to_date no-toolchain=$no_toolchain no-go-mod=$no_go_mod closed-stale=$closed_stale would-close-stale=$would_close stale-left=$stale_left unfixable=$unfixable skipped=$skipped failed=$failed dry-run=$dry across $nrepos repo(s)"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## go-toolchain-bump — $nrepos repo(s), dry-run=$dry"
    echo
    echo "| bumps | landed | level | pulls opened | up to date | no toolchain line | no go.mod | closed stale | would close stale | stale left | unfixable | skipped | failed |"
    echo "|---|---|---|---|---|---|---|---|---|---|---|---|---|"
    echo "| $bumps | $landed | $level | $prs | $up_to_date | $no_toolchain | $no_go_mod | $closed_stale | $would_close | $stale_left | $unfixable | $skipped | $failed |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
# `skipped` is reported, not swallowed: it is the count of places this run is
# silent about.
[ "$skipped" -eq 0 ] || echo "::warning::go-toolchain-bump: $skipped repo(s), pull(s) or branch(es) could not be read or written — this run says nothing about them"
[ "$failed" -eq 0 ] || exit 1
exit 0
