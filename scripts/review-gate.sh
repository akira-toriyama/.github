#!/usr/bin/env bash
# The review gate: a pull request that changes more lines than a threshold
# needs a review, and a label is the mark that the review happened. Run by the
# review-gate reusable (.github/workflows/review-gate.yml) once per
# pull_request event; table-tested by tests/review-gate.test.sh. The reasons
# behind the rules, and what was measured on GitHub: docs/review-gate.md.
#
#   usage:  review-gate.sh          (every input comes through the environment)
#   env:    REPO         owner/repo of the pull request
#           PR           its number
#           BASE_REF     its base branch; read as origin/<BASE_REF> in REPO_DIR
#           HEAD_SHA     its head commit
#           HEAD_REF     its head branch
#           ACTION       the event's action (opened, synchronize, labeled, …)
#           EVENT_LABEL  the label a labeled / unlabeled event names, else empty
#           LABELS       the pull request's labels at the event, a JSON array
#                        of names
#           THRESHOLD    whole number of lines; more than this needs a review
#           LABEL        the label that marks a review
#           EXEMPT       head-branch prefixes the gate passes unread, separated
#                        by spaces; may be empty
#           REPO_DIR     a full-history checkout of REPO holding HEAD_SHA
#                        (default: .)
#           GH_TOKEN     for gh: reads and writes the pull request's comments,
#                        removes LABEL from it, creates LABEL in REPO, re-runs
#                        workflow runs
#           GITHUB_RUN_ATTEMPT, GITHUB_RUN_ID, GITHUB_WORKFLOW_REF
#                        as Actions sets them; see RE-RUNS
#   stdout: the measures and one `review-gate: PASS|FAIL <verdict> — <reason>`
#           line; a FAIL also prints an `::error::` annotation
#   exit:   0  PASS, or a re-run that judged nothing (see RE-RUNS)
#           1  FAIL: a review is needed before the merge
#           2  the gate could not judge (an input is missing or malformed, git
#              cannot diff, or the comments or, on a re-run, the pull request
#              cannot be read); nothing is written
#
# THE MEASURE. A pull request's changed lines are the + and - lines of
# `git diff <merge-base(origin/BASE_REF, tip)> <tip>`, each kept with its path
# (THE PATH OF A LINE).
# Their number at the head is additions + deletions, the figure GitHub prints
# on the pull request. The lines changed SINCE a review are the ones that the
# set at the head and the set at the reviewed commit do not share. That is
# compared, and not `git diff <reviewed> <head>`, so that merging the base
# branch into the pull request after a review adds nothing: the base's lines
# leave both sets when the merge base moves. The price: a line that moves
# within its file is in both sets and counts as unchanged.
# The number at the head pairs renamed files (`-M`), as GitHub does. The lines
# since a review are counted with `-M` and again with `--no-renames`, and the
# smaller count is used. Each of the two counts whole files for a small change:
#   -M            when git pairs a file as a rename at one of the two commits
#                 and not at the other, because its similarity crossed 50%
#   --no-renames  when a file is renamed after the review
# `--no-renames` compares a path with the same base text at both commits, so
# where it is the smaller it has left out no changed line but a moved one.
#
# A RENAME THAT THE OTHER COMMIT CONTRADICTS. `-M` prints a renamed file's
# lines against the file it was renamed from, and no line for what the two
# share: none at all for a file that is renamed and not changed. So two
# commits that made the file at one path out of different files can print the
# same lines for it. A commit contradicts a rename of the other commit when
# its diff holds a file at the rename's new path that is not the same rename:
# another file renamed there, or a file added or changed there. A pull request
# leaves that when it renames another file to the path after the review, and
# when it undoes a rename and keeps lines at the new path. So does a base
# branch that makes the same rename and is merged in: the file is then one
# that the pull request changes, and both files count (Limits in
# docs/review-gate.md).
# The `-M` count is taken a second time with each contradicted rename taken
# apart, into the deleted file and the added file that `--no-renames` prints
# for its two paths. The larger of the two is the `-M` count: a rename is taken
# apart to add the lines that its pairing hid, and never to take lines off
# the count (docs/review-gate.md).
# A commit with no file at the new path contradicts nothing. The file was
# renamed after the review, or the rename was undone, and it stays paired.
#
# THE PATH OF A LINE. A + line is kept with the path of the file that holds
# it. A - line is kept with the path of the file that lost it, and that is one
# path whether the file stays there or the pull request deletes it: deleting a
# file takes its lines out, as cutting it down does. So when the review saw a
# file go and the head has it again, or the other way round, the lines changed
# since are the lines of the file where it exists. Its base lines are not
# counted once as a deleted file's and again as a changed file's.
# A - line of a file that `-M` pairs as a rename is kept with both of its
# paths, the old and the new, and is shared only with the same rename at the
# other commit. git prints it under the new path. Kept with that path alone, it
# would pass for a line that reads the same and that another file lost there at
# the other commit, and lines changed since the review would go uncounted. A
# path names two files like that when the base branch deletes or adds a file
# between the two merge bases, and when the pull request renames another file
# onto the path after the review.
#
# THE VERDICTS, first match:
#   exempt         HEAD_REF starts with an EXEMPT prefix                   PASS
#   small          the pull request changes THRESHOLD lines or fewer       PASS
#   review-needed  LABEL is not on the pull request                        FAIL
#   no-record      LABEL is there, and no record says which commit it was
#                  put on                                                  FAIL
#   reviewed-commit-gone
#                  the recorded commit is not in the checkout: the branch
#                  was rewritten after the review                          FAIL
#   re-review      more than THRESHOLD lines changed since the review      FAIL
#   reviewed       THRESHOLD lines or fewer changed since the review       PASS
# The last three FAILs remove LABEL from the pull request, so that adding it
# again is the one step that passes the gate, whatever the reason was.
#
# THE RECORD. GitHub does not keep the commit a label was put on. The run of
# the `labeled` event that names LABEL knows it (HEAD_SHA), and writes it into
# the first line of the gate's own comment:
#   <!-- review-gate reviewed-at=<sha> -->
# Every later run reads it back from there. Only a comment that
# github-actions[bot] wrote is read. A pull request without LABEL has no
# reviewed commit, so the line is rewritten without one. The same comment
# carries what to do, in Japanese: it is an instruction to the agent that
# merges, and this fleet writes those in Japanese.
#
# RE-RUNS. The run that fails for want of a review and the run that the label
# starts are two runs on one commit, and GitHub keeps both: the first stays
# red beside the green one, and a tool that takes the worst run of a commit
# still reads the commit as red. So the run of the `labeled` event that names
# LABEL, once it passes, re-runs this workflow's failed runs on its commit.
# A re-run replays the event of its first attempt, whose labels are old by
# then. It reads the pull request as it is now instead, and judges nothing
# and writes nothing when the pull request is closed or its head has moved.
set -uo pipefail

die() {
  echo "::error title=review-gate::$*"
  exit 2
}

for v in REPO PR BASE_REF HEAD_SHA HEAD_REF ACTION LABELS THRESHOLD LABEL; do
  [ -n "${!v:-}" ] || die "$v is not set — the gate reads a pull_request event (see the header of scripts/review-gate.sh)"
done
dir="${REPO_DIR:-.}"
case "$THRESHOLD" in *[!0-9]*) die "threshold must be a whole number of lines, got '$THRESHOLD'" ;; esac
case "$PR" in *[!0-9]*) die "PR must be a pull request number, got '$PR'" ;; esac
# Bash arithmetic reads a leading zero as octal, and `08` aborts it.
limit=$((10#$THRESHOLD))

set -f
for prefix in ${EXEMPT:-}; do
  case "$HEAD_REF" in
    "$prefix"*)
      echo "review-gate: PASS exempt — the head branch $HEAD_REF starts with $prefix"
      exit 0 ;;
  esac
done
set +f

current="$LABELS"
if [ "${GITHUB_RUN_ATTEMPT:-1}" != "1" ]; then
  pull="$(gh api "repos/$REPO/pulls/$PR")" || die "cannot read $REPO#$PR — nothing was judged and nothing was written; re-run the job"
  now="$(jq -r '"\(.state) \(.head.sha)"' <<<"$pull")"
  if [ "$now" != "open $HEAD_SHA" ]; then
    echo "review-gate: this is a re-run of a run for ${HEAD_SHA:0:7}, and the pull request is now ${now% *} at $(printf '%.7s' "${now#* }") — nothing was judged and nothing was written"
    exit 0
  fi
  current="$(jq -c '[.labels[].name]' <<<"$pull")"
fi

labelled="$(printf '%s' "$current" | jq -r --arg l "$LABEL" 'if type == "array" then any(.[]; . == $l) else error("not an array") end' 2>/dev/null)" \
  || die "LABELS is not a JSON array of label names"

base="origin/$BASE_REF"
git -C "$dir" rev-parse -q --verify "$base^{commit}" >/dev/null \
  || die "$base is not in the checkout at $dir — the gate needs the base branch and the full history (fetch-depth: 0)"
git -C "$dir" rev-parse -q --verify "$HEAD_SHA^{commit}" >/dev/null \
  || die "the head commit $HEAD_SHA is not in the checkout at $dir"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/review-gate.XXXXXX")" \
  || die "cannot create a work directory — nothing was judged and nothing was written"
trap 'rm -rf "$tmp"' EXIT

# pr_diff <commit> <git diff option>… — `git diff` of the pull request at
# <commit>: from the merge base of <commit> and the base branch to <commit>
pr_diff() {
  local commit="$1" mb
  shift
  mb="$(git -C "$dir" merge-base "$base" "$commit")" || return 1
  git -C "$dir" diff --no-color --no-ext-diff --no-textconv "$@" "$mb" "$commit" --
}

# pr_lines <commit> <-M | --no-renames> — the pull request's changed lines at
# <commit>, one "<path>\t<+ or -><text>" each, and
# "<old path>\t<new path>\t-<text>" for a line that a renamed file lost (see
# THE PATH OF A LINE). A file header is read only before the file's first hunk
# and content only after it, so a removed `-- x` (printed `--- x`) is content
# and never a header. git prints both paths of a file with one prefix, so the
# two are equal strings for a file that stays, however git quotes them. It
# ends a path that holds a space with a tab, which is dropped: no path here
# holds a tab, and each reads as pr_files prints it.
pr_lines() {
  pr_diff "$1" "$2" -U0 --src-prefix=b/ --dst-prefix=b/ \
    | LC_ALL=C awk '
        /^diff --git / { hunk = 0; old = new = ""; next }
        !hunk && /^--- / { old = substr($0, 5); sub(/\t$/, "", old); next }
        !hunk && /^\+\+\+ / { new = substr($0, 5); sub(/\t$/, "", new); next }
        /^@@ / {
          if (!hunk) lost = (new == "/dev/null" || new == old) ? old : (old "\t" new)
          hunk = 1; next }
        hunk && /^-/ { print lost "\t" $0 }
        hunk && /^\+/ { print new "\t" $0 }'
}

# pr_files <commit> — the files that the pull request's diff holds at <commit>
# with renames paired, one "<old path>\t<path>" each: a file that is renamed
# with the path it was renamed from, any other with its own path twice, and a
# deleted file not at all. The paths are those of pr_lines: git quotes a path
# here as it does in a patch, where the prefix goes inside the quotes.
pr_files() {
  pr_diff "$1" -M --name-status \
    | LC_ALL=C awk -F '\t' '
        function path(p) { return p ~ /^"/ ? "\"b/" substr(p, 2) : "b/" p }
        /^R/ { print path($2) "\t" path($3); next }
        !/^D/ { print path($2) "\t" path($2) }'
}

# measure <name> <commit> — the pull request at <commit>, in three files under
# $tmp: <name>.paired and <name>.split hold its lines with `-M` and with
# `--no-renames`, and <name>.files its files
measure() {
  pr_lines "$2" -M >"$tmp/$1.paired" \
    && pr_lines "$2" --no-renames >"$tmp/$1.split" \
    && pr_files "$2" >"$tmp/$1.files"
}

# take_apart <name> <other name> — writes $tmp/<name>.apart: the `-M` lines of
# <name>, with each rename that <other name> contradicts taken apart (see
# A RENAME THAT THE OTHER COMMIT CONTRADICTS). The lines of such a rename give
# way to the `--no-renames` lines of its two paths: the old path has only the
# lines of the deleted file there, and the new path only those of the added
# one.
take_apart() {
  LC_ALL=C awk -F '\t' '
    from == "other" { origin[$2] = $1; next }
    from == "files" { if ($1 != $2 && $2 in origin && origin[$2] != $1) { old[$1]; new[$2]; pair[$0] }; next }
    from == "split" { if ($1 in old || $1 in new) print; next }
    !($1 in new || ($1 FS $2) in pair)
  ' from=other "$tmp/$2.files" from=files "$tmp/$1.files" \
    from=split "$tmp/$1.split" from=paired "$tmp/$1.paired" >"$tmp/$1.apart"
}

# unshared <file> <file> — how many lines are in one of the files and not in
# the other; a line that repeats counts once for each copy the other lacks.
# Not `sort` and `comm -3`: the comm of ubuntu-26.04 (uutils 0.10.0) compares
# lines with their newline, which sorts after a tab, so it reports sorted input
# as unsorted and counts lines that both files hold (docs/review-gate.md).
unshared() {
  LC_ALL=C awk '
    { copies[$0] += side }
    END { for (line in copies) n += copies[line] < 0 ? -copies[line] : copies[line]; print n + 0 }
  ' side=1 "$1" side=-1 "$2"
}

# since_counts — sets $paired, $apart and $split: the lines changed since the
# reviewed commit with every rename paired, with the contradicted ones taken
# apart, and with none paired
since_counts() {
  measure reviewed "$reviewed" && take_apart head reviewed && take_apart reviewed head \
    && paired="$(unshared "$tmp/head.paired" "$tmp/reviewed.paired")" \
    && apart="$(unshared "$tmp/head.apart" "$tmp/reviewed.apart")" \
    && split="$(unshared "$tmp/head.split" "$tmp/reviewed.split")"
}

measure head "$HEAD_SHA" \
  || die "git cannot diff $HEAD_SHA against its merge base with $base"
whole="$(wc -l <"$tmp/head.paired" | tr -d ' ')"

# The gate's own comment: its id, and the commit its first line records.
found="$(gh api --paginate "repos/$REPO/issues/$PR/comments?per_page=100" \
  --jq '.[] | select(.user.login == "github-actions[bot]" and (.body | startswith("<!-- review-gate"))) | "\(.id) \(.body | split("\n")[0])"')" \
  || die "cannot read the comments of $REPO#$PR — nothing was judged and nothing was written; re-run the job"
found="$(printf '%s\n' "$found" | tail -n 1)"
cid="${found%% *}"
recorded="$(printf '%s\n' "$found" | sed -n 's/^[0-9]* <!-- review-gate reviewed-at=\([0-9a-f]\{40\}\) -->.*$/\1/p')"

reviewed=""
if [ "$labelled" = "true" ]; then
  if [ "$ACTION" = "labeled" ] && [ "${EVENT_LABEL:-}" = "$LABEL" ]; then
    reviewed="$HEAD_SHA"
  else
    reviewed="$recorded"
  fi
fi

echo "review-gate: $REPO#$PR at ${HEAD_SHA:0:7} ($HEAD_REF): $whole changed lines (additions + deletions), threshold $limit, label \"$LABEL\" $([ "$labelled" = "true" ] && echo present || echo absent)"

since=""
if [ "$whole" -le "$limit" ]; then
  verdict=small
elif [ "$labelled" != "true" ]; then
  verdict=review-needed
elif [ -z "$reviewed" ]; then
  verdict=no-record
elif ! git -C "$dir" cat-file -e "$reviewed^{commit}" 2>/dev/null; then
  verdict="reviewed-commit-gone"
else
  since_counts || die "cannot count the lines changed since the reviewed commit $reviewed"
  since=$((paired > apart ? paired : apart))
  since=$((since < split ? since : split))
  echo "review-gate: reviewed at ${reviewed:0:7}; $since lines changed since ($paired with every rename paired, $apart with the contradicted ones taken apart, $split with none paired)"
  if [ "$since" -le "$limit" ]; then verdict=reviewed; else verdict=re-review; fi
fi

add_label="gh pr edit $PR --repo $REPO --add-label $(printf '%q' "$LABEL")"

# A FAIL on a labelled pull request takes the label off. The comment says
# which of the two happened, because the next step differs.
removed="label \`$LABEL\` は外した。"
case "$verdict" in
  no-record | reviewed-commit-gone | re-review)
    if ! gh api -X DELETE "repos/$REPO/issues/$PR/labels/$(jq -rn --arg l "$LABEL" '$l | @uri')" >/dev/null; then
      echo "::warning title=review-gate::could not remove the label \"$LABEL\" from $REPO#$PR — remove it by hand before adding it again"
      removed="label \`$LABEL\` を外せなかった。外してから付け直すこと。"
    fi ;;
  review-needed)
    # The comment tells the reviewer to add LABEL, and gh refuses a label the
    # repository does not have.
    if ! gh api "repos/$REPO/labels/$(jq -rn --arg l "$LABEL" '$l | @uri')" >/dev/null 2>&1; then
      gh api -X POST "repos/$REPO/labels" -f name="$LABEL" -f color=0e8a16 \
        -f description="review-gate: an agent other than the author reviewed this pull request" >/dev/null \
        || echo "::warning title=review-gate::the label \"$LABEL\" is not in $REPO and could not be created — create it before adding it to the pull request"
    fi ;;
esac

steps() { # steps <what the reviewer reads>
  cat <<EOF
merge の前に、次のとおりにする。

1. この変更を実装した agent とは別の agent（review 役）が、$1を review する。実装した agent は、自分で label を付けない。
2. review が済んだら、review 役が label を付ける: \`$add_label\`
3. label が付くと check が走り直し、通る。
EOF
}

marker="<!-- review-gate -->"
case "$verdict" in
  small)
    [ -z "$reviewed" ] || marker="<!-- review-gate reviewed-at=$reviewed -->"
    reason="$whole changed lines, threshold $limit: no review is needed"
    body="### review-gate: review は要らない

この pull request の変更は $whole 行（追加と削除の合計）で、閾値の $limit 行以下。" ;;
  reviewed)
    marker="<!-- review-gate reviewed-at=$reviewed -->"
    reason="reviewed at ${reviewed:0:7}, and $since lines changed since (threshold $limit)"
    body="### review-gate: review 済み

\`${reviewed:0:7}\` の時点で review 済み（label \`$LABEL\`）。その後の変更は $since 行で、閾値の $limit 行以下。追加の review は要らない。" ;;
  review-needed)
    reason="$whole changed lines exceed the threshold $limit and the label \"$LABEL\" is absent — an agent other than the author reviews the diff, then runs: $add_label"
    body="### review-gate: review が要る

この pull request の変更は **$whole 行**（追加と削除の合計）で、閾値の $limit 行を超えている。review の印（label \`$LABEL\`）が無いので、この check は赤になっている。

$(steps "この pull request の差分")" ;;
  no-record)
    reason="the label \"$LABEL\" is present, and no record says which commit was reviewed — the reviewer adds the label again: $add_label"
    body="### review-gate: label を付け直す

label \`$LABEL\` は付いていたが、どの commit を review したかの記録が無い（label が付いたときに、この check が走っていない）。この pull request の変更は **$whole 行**で、閾値の $limit 行を超えている。$removed

review が済んでいるなら、review 役が label を付け直す: \`$add_label\`

済んでいないなら、次のとおりにする。

$(steps "この pull request の差分")" ;;
  reviewed-commit-gone)
    reason="the reviewed commit ${reviewed:0:7} is not in the branch's history any more, so the lines changed since cannot be measured — review again, then run: $add_label"
    body="### review-gate: もう一度 review が要る

review した commit \`${reviewed:0:7}\` が、この branch の履歴に無い（review の後に履歴が書き換わった）。review の後の変更を測れない。$removed

$(steps "この pull request の差分")" ;;
  re-review)
    reason="$since lines changed since the review at ${reviewed:0:7}, over the threshold $limit — an agent other than their author reviews them, then runs: $add_label"
    body="### review-gate: もう一度 review が要る

review（\`${reviewed:0:7}\` の時点）の後に変わった行が **$since 行**で、閾値の $limit 行を超えた。$removed

$(steps "review の後の差分（\`git diff ${reviewed:0:7} ${HEAD_SHA:0:7}\`）")" ;;
esac

# A small pull request that the gate never spoke on, and that has no reviewed
# commit to record, gets no comment.
if [ "$verdict" != "small" ] || [ -n "$cid" ] || [ -n "$reviewed" ]; then
  payload="$(printf '%s\n\n%s\n' "$marker" "$body" | jq -Rs '{body: .}')"
  if [ -n "$cid" ]; then
    gh api -X PATCH "repos/$REPO/issues/comments/$cid" --input - <<<"$payload" >/dev/null
  else
    gh api -X POST "repos/$REPO/issues/$PR/comments" --input - <<<"$payload" >/dev/null
  fi || echo "::warning title=review-gate::could not write the gate's comment on $REPO#$PR — the verdict below stands, and no reviewed commit is recorded"
fi

case "$verdict" in
  small | reviewed)
    echo "review-gate: PASS $verdict — $reason"
    if [ "$ACTION" = "labeled" ] && [ "${EVENT_LABEL:-}" = "$LABEL" ] && [ "${GITHUB_RUN_ATTEMPT:-1}" = "1" ] && [ -n "${GITHUB_WORKFLOW_REF:-}" ]; then
      # GITHUB_WORKFLOW_REF is <owner>/<repo>/<path>@<ref>, and <path> is what
      # a run of the same workflow carries.
      workflow="${GITHUB_WORKFLOW_REF#*/*/}"
      workflow="${workflow%%@*}"
      if red="$(gh api "repos/$REPO/actions/runs?head_sha=$HEAD_SHA&status=failure&event=pull_request&per_page=100" \
        | jq -r --arg p "$workflow" --arg me "${GITHUB_RUN_ID:-}" '.workflow_runs[] | select(.path == $p and (.id | tostring) != $me) | .id')"; then
        for id in $red; do
          if gh api -X POST "repos/$REPO/actions/runs/$id/rerun" >/dev/null; then
            echo "review-gate: re-ran run $id, which failed on ${HEAD_SHA:0:7} before the label"
          else
            echo "::warning title=review-gate::could not re-run run $id, which failed on ${HEAD_SHA:0:7} before the label — it stays red beside this run; re-run it by hand: gh run rerun $id --repo $REPO"
          fi
        done
      else
        echo "::warning title=review-gate::could not list this workflow's failed runs on ${HEAD_SHA:0:7} (the caller grants actions: write?) — a run that failed before the label stays red beside this run; re-run it by hand"
      fi
    fi
    exit 0 ;;
  *)
    echo "::error title=review-gate::$reason"
    echo "review-gate: FAIL $verdict — $reason"
    exit 1 ;;
esac
