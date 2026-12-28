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
#           BASE_REF     its base branch at the event: the one that a label
#                        was put on against (THE RECORD)
#           BASE_WAS     the base branch before the event, when the event is
#                        the one that changed it, else empty
#           HEAD_SHA     its head commit at the event: the commit that the
#                        run judges
#           HEAD_REF     its head branch
#           ACTION       the event's action (opened, synchronize, labeled, …)
#           EVENT_LABEL  the label a labeled / unlabeled event names, else empty
#           THRESHOLD    whole number of lines; more than this needs a review
#           LABEL        the label that marks a review
#           EXEMPT       head-branch prefixes the gate passes unread, separated
#                        by spaces; may be empty
#           REPO_DIR     a full-history checkout of REPO holding HEAD_SHA and
#                        the base branch as origin/<branch> (default: .)
#           GH_TOKEN     for gh: reads the pull request, reads and writes its
#                        comments, removes LABEL from it, creates LABEL in
#                        REPO, re-runs workflow runs
#           GITHUB_RUN_ATTEMPT, GITHUB_RUN_ID, GITHUB_WORKFLOW_REF
#                        as Actions sets them; see RE-RUNS
#   stdout: the measures and one `review-gate: PASS|FAIL <verdict> — <reason>`
#           line; a FAIL also prints an `::error::` annotation
#   exit:   0  PASS, or a re-run that judged nothing (see RE-RUNS)
#           1  FAIL: a review is needed before the merge
#           2  the gate could not judge (an input is missing or malformed, git
#              cannot diff, or the pull request or its comments cannot be
#              read); nothing is written
#
# THE MEASURE. A pull request's changed lines are the + and - lines of
# `git diff <merge-base(origin/BASE_REF, tip)> <tip>`, each kept with its path
# (THE PATH OF A LINE).
# Their number at the head is additions + deletions, the figure GitHub prints
# on the pull request. The lines changed SINCE a review are the ones that the
# set at the head and the set at the reviewed commit do not share. That is
# compared, and not `git diff <reviewed> <head>`, so that merging the base
# branch into the pull request after a review adds nothing: the base's lines
# leave both sets when the merge base moves, and a change that the base branch
# makes too leaves the set at the reviewed commit (A CHANGE THAT THE BASE
# BRANCH MAKES TOO). The price: a line that moves within its file is in both
# sets and counts as unchanged.
# The number at the head pairs renamed files (`-M`), as GitHub does. The lines
# since a review are counted with `-M` and again with `--no-renames`, and the
# smaller count is used. Each of the two counts whole files for a small change:
#   -M            when git pairs a file as a rename at one of the two commits
#                 and not at the other, because its similarity crossed 50%
#   --no-renames  when a file is renamed after the review
# `--no-renames` compares a path with the same base text at both commits, so
# where it is the smaller it has left out no changed line but a moved one.
#
# A CHANGE THAT THE BASE BRANCH MAKES TOO. Once the base branch is merged in,
# such a change is in the diff at the reviewed commit and not in the one at the
# head, though nobody changed it since the review. The diff at the reviewed
# commit and the base branch's own diff, from that commit's merge base to the
# head's, start at one text. So a hunk that both hold, with the same lines at
# the same place, is one change that both made, and the `--no-renames` count
# leaves it out of the set at the reviewed commit. The place is compared, and
# not the text alone: a line can read the same as one that the base branch
# changed elsewhere in the file.
# A hunk that differs in one line stays in the set and counts in full: the head
# then lacks a line that the review saw, as when a conflict was resolved to the
# base's line. Two kinds of lines of a hunk that both hold stay in the set too:
#   - one that both put in and that the diff at the head takes out: the pull
#     request took it back after the merge, and it counts as it did before the
#     base branch had it
#   - one that both took out and that the head holds all the same: the pull
#     request put it back, or had moved it to another place, or the base branch
#     moved it, and not to the place where the pull request did
# Nothing is left out once the branch is built again on an older commit of the
# base branch: the diff between the two merge bases then runs backwards, and
# holds a change that the pull request undid at the review and undoes no more.
# The `-M` count leaves nothing out, and the smaller count is the one used.
#
# A BASE BRANCH THAT CHANGES AFTER A REVIEW. `gh pr edit --base` gives a pull
# request another base branch, and GitHub does when the base branch is merged
# and deleted. The head is then measured against the new base branch. The
# reviewed commit is measured from the merge base that the review saw, which
# THE RECORD keeps. So each line that enters or leaves the pull request's diff
# with the new base branch counts as changed since the review, and no change
# that the new base branch holds is left out.
# While the base branch is the one that the review saw, the reviewed commit is
# measured against that branch as it is now, and the recorded merge base is
# not read. The two differ when the base branch takes in commits of the pull
# request: both merge bases then move, and those commits' lines leave both
# sets.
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
# The last two FAILs remove LABEL from the pull request: the review that it
# marked does not cover the pull request any more, and adding LABEL again
# after the next review is then the one step that passes the gate. Until then
# the verdict is `review-needed`, and its reason still counts the lines changed
# since the review that ended (THE RECORD): the next reviewer reads those, and
# not the whole pull request again.
# `no-record` leaves LABEL on. The run that the label started can be waiting
# behind the run that fails, and it records the review only when it finds the
# label (THE PULL REQUEST AS IT IS NOW). Where no such run is waiting, taking
# LABEL off and adding it again starts one.
#
# THE PULL REQUEST AS IT IS NOW. An event carries the pull request as it was
# when GitHub made the event. Its run starts later, behind the runs of the
# pull request that were waiting (the workflow runs them one at a time), and by
# then a label is added, or an earlier run has taken it off. A run that judged
# by its event's labels failed a pull request that had the label, and told the
# reviewer of one that had lost it to add the label again
# (docs/review-gate.md). So every run reads the labels and the base branch
# from GitHub when it starts. It takes from its event what the pull request
# does not keep: the commit to judge (HEAD_SHA), and, on the `labeled` event
# that names LABEL, that the label was put on that commit while BASE_REF was
# the base branch.
# Two runs that start together then end the same way in either order. A
# push's run that finds LABEL on the pull request before the label's run has
# recorded the commit fails as `no-record`. The label's run then records the
# commit and re-runs the push's run (RE-RUNS). A label's run that finds LABEL
# gone records nothing and fails as `review-needed`: the label was taken off
# after the event.
#
# THE RECORD. GitHub does not keep the commit a label was put on. The run of
# the `labeled` event that names LABEL knows it (HEAD_SHA), and writes it into
# the first line of the gate's own comment, with the base branch of the pull
# request at that event and the merge base of the two:
#   <!-- review-gate reviewed-at=<sha> base=<branch> merge-base=<sha> -->
# Every later run reads it back from there, and writes it again as it read
# it. Only a comment that github-actions[bot] wrote is read. A pull request
# without LABEL has no reviewed commit, so the line is rewritten without one:
# whoever took LABEL off withdrew the review.
# A FAIL that takes LABEL off itself ends the review and does not withdraw it.
# It writes the record under another key, and the runs after it keep it there
# until the next label:
#   <!-- review-gate last-reviewed-at=<sha> base=<branch> merge-base=<sha> -->
# That record is read for the reason that a FAIL gives, and never for a
# verdict: with LABEL back on the pull request and no run of its `labeled`
# event yet, the verdict is `no-record`.
# The same comment carries what to do, in Japanese: it is an instruction to
# the agent that merges, and this fleet writes those in Japanese.
# A record that holds the commit alone is one that the gate wrote before it
# recorded the base branch. Its review is read as one of the pull request
# against the base branch as it is. The event that changes the base branch
# (BASE_WAS) cannot say what such a review saw, so every line of the pull
# request counts as changed since: the record becomes one whose merge base is
# the reviewed commit.
#
# RE-RUNS. The run that fails for want of a review, or of its record, and the
# run that the label starts are two runs, and GitHub keeps both: the first
# stays red beside the green one, and a tool that takes the worst run of a
# commit still reads the commit as red. So the run of the `labeled` event that
# names LABEL, once it passes, re-runs this workflow's failed runs on its
# commit. It re-runs those on the head too, when a push has moved the head
# since the label: a push's run that went first failed there as `no-record`.
# A re-run replays the event of its first attempt. It judges nothing and
# writes nothing when the pull request is closed or its head has moved.
set -uo pipefail

die() {
  echo "::error title=review-gate::$*"
  exit 2
}

for v in REPO PR BASE_REF HEAD_SHA HEAD_REF ACTION THRESHOLD LABEL; do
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

# The pull request as it is now, and not as the event carried it (THE PULL
# REQUEST AS IT IS NOW): whether it is open, its head, whether LABEL is on it,
# and its base branch.
unread="nothing was judged and nothing was written; re-run the job"
odd="GitHub's answer for $REPO#$PR does not hold its state, head, labels and base branch — $unread"
pull="$(gh api "repos/$REPO/pulls/$PR")" || die "cannot read $REPO#$PR — $unread"
now="$(jq -r '"\(.state) \(.head.sha)"' <<<"$pull")" || die "$odd"
labelled="$(jq -r --arg l "$LABEL" 'any(.labels[]; .name == $l)' <<<"$pull")" || die "$odd"
base_branch="$(jq -er '.base.ref' <<<"$pull")" || die "$odd"
head_now="${now#* }"
if [ "${GITHUB_RUN_ATTEMPT:-1}" != "1" ] && [ "$now" != "open $HEAD_SHA" ]; then
  echo "review-gate: this is a re-run of a run for ${HEAD_SHA:0:7}, and the pull request is now ${now% *} at ${head_now:0:7} — nothing was judged and nothing was written"
  exit 0
fi

base="origin/$base_branch"
git -C "$dir" rev-parse -q --verify "$base^{commit}" >/dev/null \
  || die "$base is not in the checkout at $dir — the gate needs the base branch and the full history (fetch-depth: 0)"
git -C "$dir" rev-parse -q --verify "$HEAD_SHA^{commit}" >/dev/null \
  || die "the head commit $HEAD_SHA is not in the checkout at $dir"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/review-gate.XXXXXX")" \
  || die "cannot create a work directory — nothing was judged and nothing was written"
trap 'rm -rf "$tmp"' EXIT

# merge_base <branch> <commit> — the merge base of the two, where the pull
# request's diff at <commit> starts while <branch> is its base branch
merge_base() { git -C "$dir" merge-base "$1" "$2"; }

# pr_diff <from> <commit> <git diff option>… — `git diff` of the pull request
# at <commit>, which starts at <from>
pr_diff() {
  local from="$1" commit="$2"
  shift 2
  git -C "$dir" diff --no-color --no-ext-diff --no-textconv "$@" "$from" "$commit" --
}

# pr_lines <from> <commit> <-M | --no-renames> [hunks] — the pull request's
# changed lines at <commit>, one "<path>\t<+ or -><text>" each, and
# "<old path>\t<new path>\t-<text>" for a line that a renamed file lost (see
# THE PATH OF A LINE). With `hunks`, the place of the line's hunk in <from>,
# `-<line>[,<count>]`, stands between the path and the line. A file header is
# read only before the file's first hunk and content only after it, so a
# removed `-- x` (printed `--- x`) is content and never a header. git prints
# both paths of a file with one prefix, so the two are equal strings for a
# file that stays, however git quotes them. It ends a path that holds a space
# with a tab, which is dropped: no path here holds a tab, and each reads as
# pr_files prints it.
pr_lines() {
  pr_diff "$1" "$2" "$3" -U0 --src-prefix=b/ --dst-prefix=b/ \
    | LC_ALL=C awk -v hunks="${4:-}" '
        /^diff --git / { hunk = 0; old = new = ""; next }
        !hunk && /^--- / { old = substr($0, 5); sub(/\t$/, "", old); next }
        !hunk && /^\+\+\+ / { new = substr($0, 5); sub(/\t$/, "", new); next }
        /^@@ / {
          if (!hunk) lost = (new == "/dev/null" || new == old) ? old : (old "\t" new)
          hunk = 1; at = hunks ? $2 "\t" : ""; next }
        hunk && /^-/ { print lost "\t" at $0 }
        hunk && /^\+/ { print new "\t" at $0 }'
}

# pr_files <from> <commit> — the files that the pull request's diff holds at
# <commit> with renames paired, one "<old path>\t<path>" each: a file that is
# renamed with the path it was renamed from, any other with its own path
# twice, and a deleted file not at all. The paths are those of pr_lines: git
# quotes a path here as it does in a patch, where the prefix goes inside the
# quotes.
pr_files() {
  pr_diff "$1" "$2" -M --name-status \
    | LC_ALL=C awk -F '\t' '
        function path(p) { return p ~ /^"/ ? "\"b/" substr(p, 2) : "b/" p }
        /^R/ { print path($2) "\t" path($3); next }
        !/^D/ { print path($2) "\t" path($2) }'
}

# measure <name> <from> <commit> — the pull request at <commit>, which starts
# at <from>, in three files under $tmp: <name>.paired and <name>.split hold
# its lines with `-M` and with `--no-renames`, and <name>.files its files
measure() {
  pr_lines "$2" "$3" -M >"$tmp/$1.paired" \
    && pr_lines "$2" "$3" --no-renames >"$tmp/$1.split" \
    && pr_files "$2" "$3" >"$tmp/$1.files"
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

# leave_out <from> <to> — writes $tmp/reviewed.own: the `--no-renames` lines of
# the reviewed commit, whose diff starts at <from>, without the changes that the
# base branch made too on its way from <from> to <to> (see A CHANGE THAT THE
# BASE BRANCH MAKES TOO); reads $tmp/head.split
leave_out() {
  pr_lines "$1" "$2" --no-renames hunks >"$tmp/base.hunks" \
    && pr_lines "$1" "$reviewed" --no-renames hunks >"$tmp/reviewed.hunks" \
    && LC_ALL=C awk -F '\t' '
      from == "head" { if ($2 ~ /^-/) cut[$0]++; else put[substr($0, length($1) + 3)]++; next }
      { hunk = $1 FS $2; line = substr($0, length(hunk) + 2) }
      from == "base" { theirs[hunk, ++in_theirs[hunk]] = line; base_hunk[++b] = hunk; base_line[b] = line; next }
      {
        i = ++in_ours[hunk]
        if (!((hunk, i) in theirs) || theirs[hunk, i] != line) differs[hunk]
        path[++n] = $1; hunk_of[n] = hunk; text[n] = line
      }
      function both(h) { return in_ours[h] == in_theirs[h] && !(h in differs) }
      function undone(i) { return text[i] ~ /^\+/ && cut[path[i] FS "-" substr(text[i], 2)]-- > 0 }
      function kept(i) { return text[i] ~ /^-/ && put[substr(text[i], 2)]-- > 0 }
      END {
        for (i = 1; i <= b; i++) if (base_line[i] ~ /^\+/ && !both(base_hunk[i])) put[substr(base_line[i], 2)]++
        for (i = 1; i <= n; i++) if (!both(hunk_of[i]) || undone(i) || kept(i)) print path[i] FS text[i]
      }
    ' from=head "$tmp/head.split" from=base "$tmp/base.hunks" from=reviewed "$tmp/reviewed.hunks" >"$tmp/reviewed.own"
}

# since_counts <from> <to> — sets $paired, $apart and $split: the lines changed
# since the reviewed commit, whose diff starts at <from>, with every rename
# paired, with the contradicted ones taken apart, and with none paired. $split
# is without the $left_out reviewed lines that the base branch changed the same
# way between <from> and <to>.
since_counts() {
  measure reviewed "$1" "$reviewed" && take_apart head reviewed && take_apart reviewed head \
    && leave_out "$1" "$2" \
    && paired="$(unshared "$tmp/head.paired" "$tmp/reviewed.paired")" \
    && apart="$(unshared "$tmp/head.apart" "$tmp/reviewed.apart")" \
    && split="$(unshared "$tmp/head.split" "$tmp/reviewed.own")" \
    && left_out=$(($(wc -l <"$tmp/reviewed.split") - $(wc -l <"$tmp/reviewed.own")))
}

head_from="$(merge_base "$base" "$HEAD_SHA")" \
  || die "$HEAD_SHA and $base have no merge base"
measure head "$head_from" "$HEAD_SHA" \
  || die "git cannot diff $HEAD_SHA against its merge base with $base"
whole="$(wc -l <"$tmp/head.paired" | tr -d ' ')"

# The gate's own comment: its id, and what its first line records.
found="$(gh api --paginate "repos/$REPO/issues/$PR/comments?per_page=100" \
  --jq '.[] | select(.user.login == "github-actions[bot]" and (.body | startswith("<!-- review-gate"))) | "\(.id) \(.body | split("\n")[0])"')" \
  || die "cannot read the comments of $REPO#$PR — nothing was judged and nothing was written; re-run the job"
found="$(printf '%s\n' "$found" | tail -n 1)"
cid="${found%% *}"
record_shape='^[0-9]+ <!-- review-gate (reviewed-at|last-reviewed-at)=([0-9a-f]{40})( base=([^ ]+) merge-base=([0-9a-f]{40}))? -->'

# What the review saw: the commit, the base branch of the pull request then,
# and the merge base of the two. $key is the record's key: `reviewed-at` for a
# review that counts, `last-reviewed-at` for one that a FAIL ended (THE RECORD).
reviewed="" reviewed_base="" reviewed_from="" key=""
if [ "$labelled" = "true" ] && [ "$ACTION" = "labeled" ] && [ "${EVENT_LABEL:-}" = "$LABEL" ]; then
  # The base branch of the event: the label was put on while that branch was
  # the base. The pull request has another one once its base branch has
  # changed, and this one can be deleted by then.
  key=reviewed-at reviewed="$HEAD_SHA" reviewed_base="$BASE_REF"
  reviewed_from="$(merge_base "origin/$BASE_REF" "$HEAD_SHA" 2>/dev/null)" \
    || die "origin/$BASE_REF, the base branch when the label was added, is not in the checkout at $dir — nothing was judged and nothing was written; take the label off and add it again"
elif [[ "$found" =~ $record_shape ]] && { [ "$labelled" = "true" ] || [ "${BASH_REMATCH[1]}" = "last-reviewed-at" ]; }; then
  key="${BASH_REMATCH[1]}" reviewed="${BASH_REMATCH[2]}" reviewed_base="${BASH_REMATCH[4]}" reviewed_from="${BASH_REMATCH[5]}"
  if [ -z "$reviewed_base" ] && [ -n "${BASE_WAS:-}" ] && [ "$BASE_WAS" != "$base_branch" ]; then
    reviewed_base="$BASE_WAS" reviewed_from="$reviewed"
  fi
fi

echo "review-gate: $REPO#$PR at ${HEAD_SHA:0:7} ($HEAD_REF): $whole changed lines (additions + deletions), threshold $limit, label \"$LABEL\" $([ "$labelled" = "true" ] && echo present || echo absent)"
if [ "$labelled" != "true" ] && [ "$ACTION" = "labeled" ] && [ "${EVENT_LABEL:-}" = "$LABEL" ]; then
  echo "review-gate: this run's event put the label on ${HEAD_SHA:0:7}, and the pull request does not have the label now — no review is recorded"
fi

reviewed_is_here() { git -C "$dir" cat-file -e "$reviewed^{commit}" 2>/dev/null; }

# count_since — sets $since, the lines changed since the reviewed commit, and
# $was, the base branch that the review saw when the pull request has another
# one now
since="" was=""
count_since() {
  local from to
  if [ -n "$reviewed_base" ] && [ "$reviewed_base" != "$base_branch" ]; then
    was="$reviewed_base" from="$reviewed_from" to="$reviewed_from"
    echo "review-gate: the review at ${reviewed:0:7} saw the pull request against $was, from ${from:0:7}, and the base branch is now $base_branch"
  else
    from="$(merge_base "$base" "$reviewed")" \
      || die "cannot count the lines changed since the reviewed commit $reviewed: it has no merge base with $base"
    # The base branch went from one to the other only when it holds them in
    # that order (A CHANGE THAT THE BASE BRANCH MAKES TOO).
    if git -C "$dir" merge-base --is-ancestor "$from" "$head_from"; then to="$head_from"; else to="$from"; fi
  fi
  since_counts "$from" "$to" || die "cannot count the lines changed since the reviewed commit $reviewed"
  since=$((paired > apart ? paired : apart))
  since=$((since < split ? since : split))
  echo "review-gate: reviewed at ${reviewed:0:7}; $since lines changed since ($paired with every rename paired, $apart with the contradicted ones taken apart, $split with none paired)"
  [ "$left_out" -eq 0 ] || echo "review-gate: the count with none paired leaves out $left_out reviewed lines, because $base_branch makes the same change"
}

if [ "$whole" -le "$limit" ]; then
  verdict=small
elif [ "$labelled" != "true" ]; then
  verdict=review-needed
  # For the reason alone: without LABEL, this count passes nothing. When
  # the commit is gone there is no count, and the whole diff is to be read.
  if [ -n "$reviewed" ] && reviewed_is_here; then count_since; fi
elif [ "$key" != "reviewed-at" ]; then
  verdict=no-record
elif ! reviewed_is_here; then
  verdict="reviewed-commit-gone"
else
  count_since
  if [ "$since" -le "$limit" ]; then verdict=reviewed; else verdict=re-review; fi
fi

add_label="gh pr edit $PR --repo $REPO --add-label $(printf '%q' "$LABEL")"
# Two commands: one `gh pr edit` with both flags takes the label off and does
# not add it (gh 2.96.0, docs/review-gate.md).
relabel="gh pr edit $PR --repo $REPO --remove-label $(printf '%q' "$LABEL") && $add_label"

# A FAIL that ends a review takes the label off (THE VERDICTS). The comment
# says whether the label went, because the next step differs.
removed="label \`$LABEL\` は外した。"
case "$verdict" in
  reviewed-commit-gone | re-review)
    key=last-reviewed-at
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

marker="<!-- review-gate${reviewed:+ $key=$reviewed}${reviewed_base:+ base=$reviewed_base merge-base=$reviewed_from} -->"

# What a FAIL says of the lines changed since a review, in the reason and in
# the comment, and what the next reviewer reads. `git diff <reviewed> <head>`
# does not hold the lines that a new base branch brought in, so the reviewer
# then reads the whole diff.
if [ -z "$was" ]; then
  changed="$since lines changed since the review at ${reviewed:0:7}"
  who_reads="an agent other than their author reviews them"
  changed_ja="review（\`${reviewed:0:7}\` の時点）の後に変わった行が **$since 行**"
  merge_first=""
  unread="review の後の差分（\`git diff ${reviewed:0:7} ${HEAD_SHA:0:7}\`）"
else
  changed="$since lines changed since the review at ${reviewed:0:7}, with the base branch changed from $was to $base_branch"
  who_reads="an agent other than the author reviews the diff"
  changed_ja="review（\`${reviewed:0:7}\` の時点）の後に、base が \`$was\` から \`$base_branch\` に替わった。review が見た差分と今の差分とで違う行が **$since 行**"
  merge_first="\`$was\` の変更がすでに \`$base_branch\` に入っているなら、先に \`$base_branch\` を merge する。その変更の行は、この pull request の差分から消える。

"
  unread="この pull request の今の差分"
fi

case "$verdict" in
  small)
    reason="$whole changed lines, threshold $limit: no review is needed"
    body="### review-gate: review は要らない

この pull request の変更は $whole 行（追加と削除の合計）で、閾値の $limit 行以下。" ;;
  reviewed)
    if [ -z "$was" ]; then
      reason="reviewed at ${reviewed:0:7}, and $since lines changed since (threshold $limit)"
      body="### review-gate: review 済み

\`${reviewed:0:7}\` の時点で review 済み（label \`$LABEL\`）。その後の変更は $since 行で、閾値の $limit 行以下。追加の review は要らない。"
    else
      reason="reviewed at ${reviewed:0:7}, and $since lines changed since, with the base branch changed from $was to $base_branch (threshold $limit)"
      body="### review-gate: review 済み

\`${reviewed:0:7}\` の時点で review 済み（label \`$LABEL\`）。その後に、base が \`$was\` から \`$base_branch\` に替わった。review が見た差分と今の差分とで違う行は $since 行で、閾値の $limit 行以下。追加の review は要らない。"
    fi ;;
  review-needed)
    reason="$whole changed lines exceed the threshold $limit and the label \"$LABEL\" is absent"
    body="### review-gate: review が要る

この pull request の変更は **$whole 行**（追加と削除の合計）で、閾値の $limit 行を超えている。review の印（label \`$LABEL\`）が無いので、この check は赤になっている。"
    if [ -z "$since" ]; then
      reason="$reason — an agent other than the author reviews the diff, then runs: $add_label"
      body="$body

$(steps "この pull request の差分")"
    else
      reason="$reason; $changed — $who_reads, then runs: $add_label"
      body="$body

最後の ${changed_ja}ある。

$merge_first$(steps "$unread")"
    fi ;;
  no-record)
    reason="the label \"$LABEL\" is on the pull request, and no record says which commit it was put on — the run that the label started writes the record and re-runs this one; when every run of the gate on this pull request has finished and this one is still red, the agent that reviewed ${head_now:0:7} takes the label off and adds it again: $relabel"
    body="### review-gate: label の記録が無い

label \`$LABEL\` は付いているが、どの commit に付けたかの記録が無い。この pull request の変更は **$whole 行**で、閾値の $limit 行を超えている。label は外していない。

**label を付けた直後なら、何もせずに待つ。** label が始めた run が記録を書き、この check を走り直す。

この pull request の review-gate の run がすべて終わっても赤いままなら、記録を書く run は来ない。merge の前に、次のとおりにする。

1. この変更を実装した agent とは別の agent（review 役）が、\`${head_now:0:7}\` の時点の差分を review する。review 済みなら、やり直さない。実装した agent は、自分で label を付けない。
2. review 役が label を外して、付け直す: \`$relabel\`
3. label が付くと check が走り直し、通る。" ;;
  reviewed-commit-gone)
    reason="the reviewed commit ${reviewed:0:7} is not in the branch's history any more, so the lines changed since cannot be measured — review again, then run: $add_label"
    body="### review-gate: もう一度 review が要る

review した commit \`${reviewed:0:7}\` が、この branch の履歴に無い（review の後に履歴が書き換わった）。review の後の変更を測れない。$removed

$(steps "この pull request の差分")" ;;
  re-review)
    reason="$changed, over the threshold $limit — $who_reads, then runs: $add_label"
    body="### review-gate: もう一度 review が要る

${changed_ja}で、閾値の $limit 行を超えた。$removed

$merge_first$(steps "$unread")" ;;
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
      commits="$HEAD_SHA"
      [ "$head_now" = "$HEAD_SHA" ] || commits="$commits $head_now"
      for sha in $commits; do
        if red="$(gh api "repos/$REPO/actions/runs?head_sha=$sha&status=failure&event=pull_request&per_page=100" \
          | jq -r --arg p "$workflow" --arg me "${GITHUB_RUN_ID:-}" '.workflow_runs[] | select(.path == $p and (.id | tostring) != $me) | .id')"; then
          for id in $red; do
            if gh api -X POST "repos/$REPO/actions/runs/$id/rerun" >/dev/null; then
              echo "review-gate: re-ran run $id, which had failed on ${sha:0:7}"
            else
              echo "::warning title=review-gate::could not re-run run $id, which had failed on ${sha:0:7} — it stays red; re-run it by hand: gh run rerun $id --repo $REPO"
            fi
          done
        else
          echo "::warning title=review-gate::could not list this workflow's failed runs on ${sha:0:7} (the caller grants actions: write?) — a run that had failed there stays red; re-run it by hand"
        fi
      done
    fi
    exit 0 ;;
  *)
    echo "::error title=review-gate::$reason"
    echo "review-gate: FAIL $verdict — $reason"
    exit 1 ;;
esac
