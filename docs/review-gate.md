# review-gate — a pull request over a line threshold needs a review

In this fleet an agent writes a pull request and an agent merges it. Whether a
second agent reviews it in between used to depend on the first one asking.
[`review-gate.yml`](../.github/workflows/review-gate.yml) puts the condition in
a check: a pull request that changes more lines than a threshold fails until a
reviewer has put a label on it. The rule for the agent that merges then stays
the same, whatever the condition becomes. Section 4 of the
[`CLAUDE.md` of projects](https://github.com/akira-toriyama/projects/blob/main/CLAUDE.md)
holds that rule.

The rules are the header of
[`scripts/review-gate.sh`](../scripts/review-gate.sh): the measure, the
verdicts in order, the record, and what a re-run does.
[`tests/review-gate.test.sh`](../tests/review-gate.test.sh) pins them. This
page holds what the code cannot say: where the gate runs, why it is shaped
this way, and what was measured on GitHub.

## Where it runs

fleet-sync writes the caller, [`fleet/review-gate.yml`](../fleet/review-gate.yml),
into every repository it manages. The hub calls the gate on its own pull
requests with
[`self-review-gate.yml`](../.github/workflows/self-review-gate.yml), which is
kept by hand. The repositories that fleet-sync excludes have no caller: a
template and two worked examples, each with its reason in the `EXCLUDE`
comment of [`fleet-sync.yml`](../.github/workflows/fleet-sync.yml).

The caller passes no input, so every repository runs the defaults that
[`review-gate.yml`](../.github/workflows/review-gate.yml) declares for
`threshold`, `label` and `exempt-branches`. The gate creates the label in a
repository the first time a pull request needs it.

The check is named `review-gate / gate`.

## What a red gate does and does not stop

A failing gate is a failing job, and nothing more until a repository makes
`review-gate / gate` a required status check. Measured on
[glyph-livefire#230](https://github.com/akira-toriyama/glyph-livefire/pull/230)
on 2026-12-20, where the check is not required, with the gate red and every
other check green:

- `cifail wait --pr 230` exited 1 and printed the gate's own error line, which
  names the command that adds the label.
- `prq 230` exited 0 with `"state":"UNSTABLE"`, and listed the gate under
  `non_blocking` as `FAILING (optional)`.

So an agent that merges on `prq`'s exit code alone merges past a red gate.
Branch protection is what turns the red into a block. Measured the same day
on [glyph-livefire#232](https://github.com/akira-toriyama/glyph-livefire/pull/232),
after the check was made required there: with the gate red, `prq 232` exited 1
with `"state":"BLOCKED"` and named the gate under `blockers`. After the label
it exited 0 with `"state":"CLEAN"`. `WITH_PROTECTION=1` of
[`apply-repo-settings.sh`](../scripts/apply-repo-settings.sh) makes
`review-gate / gate` a required check in a public repository whose default
branch carries the caller ([`repo-settings.md`](repo-settings.md)). This plan
offers branch protection on public repositories only, so in a private one the
gate stays a check that a merge can pass while it is red. Three public
repositories carry the caller and do not require the check either.
[Where the review gate and repo-policy are required](repo-settings.md#where-the-review-gate-and-repo-policy-are-required)
lists them, and every repository that requires it.

**`gh pr merge --admin` merges past a red gate that classic branch protection
requires.** Measured on
[glyph-livefire#249](https://github.com/akira-toriyama/glyph-livefire/pull/249)
on 2026-12-23. Its base was a temporary branch whose classic protection
required `review-gate / gate` alone, with `enforce_admins` `false`. The pull
request changed 15 lines and had no label, so the gate was red
([run 51365151584](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51365151584)):

- `prq 249` exited 1 with `"state":"BLOCKED"`.
- `gh pr merge 249 --squash` exited 1 with `the base branch policy prohibits
  the merge`. Its message also names `--admin` as the flag that merges
  immediately.
- `gh pr merge 249 --squash --admin` exited 0, and GitHub merged the pull
  request as `2bb52d0`.

`enforce_admins` is `false` in all 21 repositories that require the gate with
classic protection (read on 2026-12-23).

## Decisions

1. **The mark is a label.** Every agent here acts as the same GitHub account,
   so an approving review cannot tell the reviewer from the author. A label
   also arrives as a `pull_request` event (`labeled`), so the run that passes
   belongs to the same workflow and event as the run that failed.
2. **The gate records the reviewed commit itself.** GitHub does not keep the
   commit a label was put on: the four `labeled` and `unlabeled` events of
   glyph-livefire#230 all carry `commit_id: null` (the issue events API,
   2026-12-20). The run of the `labeled` event knows the commit, and writes
   it into the first line of the gate's comment. Later runs read it there,
   and only from a comment that `github-actions[bot]` wrote.
3. **Lines changed after a review are counted from the reviewed commit, by
   comparing the pull request's own diff at the two commits.** A fix of a few
   lines after a review needs no second review; more than `threshold` lines
   do. `git diff <reviewed> <head>` would also count every line of the base
   branch that a later merge brings in. The comparison is made with git's
   rename pairing and without it, and the smaller count is used, because each
   one counts whole files for some small change
   ([measured](#renames-after-a-review)). A file that one of the two commits
   deletes is compared as the same file that the other commit holds, so it
   counts by the lines it holds there
   ([measured](#a-file-deleted-at-one-of-the-two-commits)). When the base
   branch was merged in after the review, the reviewed commit is merged with
   the head's merge base before the comparison, so a change that the base
   branch made too is in neither diff
   ([measured](#the-base-branch-merged-in-after-a-review)).
4. **A failure on a pull request that has the label takes the label off.**
   Adding it again is then the one step that passes the gate, whatever the
   reason for the failure was.
5. **A draft is judged like any other pull request.** The fleet opens every
   pull request as a draft and merges it right after marking it ready. A gate
   that waited for `ready_for_review` would start its first run when the
   agent is already merging.
6. **The bot branches are exempt by default.** `dependabot/`, `fleet-sync/`,
   `glyph-pin/` and `go-toolchain/` pull requests are merged by
   fleet-automerge or by a rollout, and no agent reads them. A red gate on
   them would also stop
   [`merge-when-green.sh`](../scripts/merge-when-green.sh), which merges only
   when no check has failed.
7. **One run at a time per pull request, and a waiting run is never
   replaced.** A run reads the record that an earlier run wrote, so the job
   has a concurrency group per pull request. `queue: max` lets up to 100 runs
   wait in it. By default one run waits, and the next to arrive cancels it
   ([GitHub's docs](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#jobsjob_idconcurrency)).
   The re-run of decision 8 was such an arrival: it cancelled the run of a push
   made right after the label, and the required check stayed red until someone
   re-ran it ([measured](#a-push-right-after-the-label)). A group per commit
   would also keep the push's run, but two runs of one pull request could then
   write the record and the comment at the same time. GitHub starts waiting
   runs in the order they began to wait, but does not guarantee that order. A
   push's run that went before the label's would find no record of the review
   and fail as `no-record`, so a swap asks for the label again.
8. **The run that the label starts re-runs the run that failed before it.**
   Both runs are on one commit and GitHub keeps both. Measured on
   glyph-livefire#230 before this was added: after the label, `cifail wait`
   still exited 1 on the old run, and `prq` still listed it as a failing
   optional check, while `prq`'s `state` had moved from `UNSTABLE` to `CLEAN`.
   A re-run replays the event of its first attempt, so it reads the pull
   request's labels and head as they are now.
9. **The comment is in Japanese.** It is an instruction to the agent that
   merges, and this fleet writes those in Japanese. The job log, like every
   log here, is in English, and says the same on its `FAIL` line.
10. **awk counts the lines changed after a review, and `comm` does not.** The
    `comm` of ubuntu-26.04 counts lines that both files hold
    ([measured](#the-comm-of-ubuntu-2604)). The awk program counts the copies of
    each line in the two files, so it needs no sorted input and no agreement
    between two tools on an order.

## Fired at GitHub

Stage 2 of the [fleet-change policy](fleet-change-policy.md), on 2026-12-20, in
two pull requests in `glyph-livefire` that were closed without merging. Each
row is one run of `review-gate / gate`, and the quoted text is from its job
log. The caller pinned the gate to two commits of
[.github#342](https://github.com/akira-toriyama/.github/pull/342): `8387784`
for the first three rows, `ac04121` for the rest. The threshold was the default 10,
except in the last row.

| Case | Run | Job log |
|---|---|---|
| A draft that changes 10 lines | [50579184620](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50579184620) | `PASS small — 10 changed lines, threshold 10` |
| Five more lines, no label | [50579235864](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50579235864) | `FAIL review-needed — 15 changed lines exceed the threshold 10` |
| The label added on that commit | [50579338033](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50579338033) | `PASS reviewed — reviewed at af37595, and 0 lines changed since` |
| A push after the review, 3 lines since it | [50580019996](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580019996) | `PASS reviewed — reviewed at af37595, and 3 lines changed since` |
| A second push, 15 lines since the review | [50580087126](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580087126), first attempt | `FAIL re-review — 15 lines changed since the review at af37595` |
| The label added again | [50580136975](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580136975) | `PASS reviewed — reviewed at d34f108`, then `re-ran run 50580087126` |
| The run above, re-run by the gate | 50580087126, second attempt | `PASS reviewed — reviewed at d34f108, and 0 lines changed since` |
| The label taken off by hand | [50580274506](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580274506) | `FAIL review-needed — 28 changed lines exceed the threshold 10` |
| A re-run of a run whose commit is no longer the head | 50580019996, second attempt | `nothing was judged and nothing was written` |
| An exempt head branch, 14 lines, `threshold: 3` | [50580372348](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580372348) | `PASS exempt — the head branch livefire-exempt/review-gate starts with livefire-exempt/` |
| The same branch, no longer exempt | [50580423193](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50580423193) | `FAIL review-needed — 14 changed lines exceed the threshold 3` |

The same runs showed what the job's token can do with the permissions the
caller skeleton grants. The second row's run created the `reviewed` label in
the repository and posted the comment. The fifth row's run removed the label
from the pull request. The sixth row's run re-ran another run. After that
re-run, no `review-gate` run was red on the commit, and neither `cifail wait`
nor `prq` named the gate.

The count matched GitHub's own on both pull requests: the API reported 10
additions on the first commit of #230 and 14 on #231.

## The distributed caller, fired

On 2026-12-20, before the fleet got the caller, fleet-sync wrote it into two
repositories from the branch of
[.github#343](https://github.com/akira-toriyama/.github/pull/343), with
`only-repo` and the dry run off. `v2` was at `v2.16.0` (`21cee44`), and each
job log names the reusable as `review-gate.yml@refs/tags/v2`. The blob of the
caller in both repositories is the blob of `fleet/review-gate.yml`
(`c28d0e4`). Both pull requests were closed without merging.

| Where | Case | Run | Result |
|---|---|---|---|
| glyph-livefire, public, `main` protected | fleet-sync writes the caller | [50586002348](https://github.com/akira-toriyama/.github/actions/runs/50586002348) | one push (`144a439`); read-back `17 ok, 0 stale` |
| glyph-livefire#232 | 10 lines | [50586122629](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50586122629) | `PASS small` |
| glyph-livefire | `ONLY=glyph-livefire APPLY=1 WITH_PROTECTION=1 PROTECT_REPOS=glyph-livefire` | none: a local run of the script | `landed:`; the required contexts gained `review-gate / gate`, and `strict` and `enforce_admins` stayed `false` |
| glyph-livefire#232 | 15 lines, no label | [50586251446](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50586251446), first attempt | `FAIL review-needed`; `prq` exit 1, `BLOCKED` |
| glyph-livefire#232 | the label added | [50586360227](https://github.com/akira-toriyama/glyph-livefire/actions/runs/50586360227) | `PASS reviewed`, then `re-ran run 50586251446`, which passed; `prq` exit 0, `CLEAN`; `cifail wait` exit 0 |
| projects, private | fleet-sync writes the caller | [50586512117](https://github.com/akira-toriyama/.github/actions/runs/50586512117) | one push (`c4ed5fd`); read-back `16 ok, 0 stale` |
| projects#50 | 15 lines, no label | 50586634269, first attempt | `FAIL review-needed`; the gate wrote its comment and created the label in the repository; `prq` exit 0, `UNSTABLE` |
| projects#50 | the label added | 50586707695 | `PASS reviewed`, then `re-ran run 50586634269`, which passed |

The hub's own caller judged the pull request that added it. On .github#343,
[run 50583166866](https://github.com/akira-toriyama/.github/actions/runs/50583166866)
ended `FAIL review-needed — 110 changed lines exceed the threshold 10`, and
GitHub reported 87 additions and 23 deletions.

## A push right after the label

This fired the `queue: max` of [decision 7](#decisions) on 2026-12-22, in
[glyph-livefire#238](https://github.com/akira-toriyama/glyph-livefire/pull/238)
and, for the last row,
[#239](https://github.com/akira-toriyama/glyph-livefire/pull/239). Both were
closed without merging. Each shot started on a commit whose gate run was red,
added the label, and finished a push 2 to 4 seconds later. The caller pinned the
gate to `v2`, which was at `v2.17.0`, for the first row, and to `43c8ad7` of
[.github#353](https://github.com/akira-toriyama/.github/pull/353) for the rest.
The times are the job's, in UTC, on the first attempt, and on the second for
the re-run.

| Gate | Push | The label's run | The push's run | The red run, re-run by the gate |
|---|---|---|---|---|
| `v2.17.0` | 3 lines | [51056582734](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51056582734): 12:23:55–12:24:01 | [51056600213](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51056600213): waited from 12:23:55, `cancelled` at 12:24:02, no step ran | [51056476398](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51056476398): created 12:24:01, ran 12:24:09–12:24:15 |
| `43c8ad7` | 3 lines | [51057093410](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057093410): 12:27:14–12:27:22 | [51057113430](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057113430): 12:28:10–12:28:15, `PASS reviewed — reviewed at 6dde337, and 3 lines changed since` | [51056881838](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51056881838): created 12:27:22, ran 12:28:24–12:28:30 |
| `43c8ad7` | 3 lines | [51057662978](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057662978): 12:29:31–12:29:43 | [51057681310](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057681310): 12:29:50–12:29:59, `PASS reviewed — reviewed at c42e578, and 3 lines changed since` | [51057592665](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057592665): created 12:29:44, ran 12:30:06–12:30:14 |
| `43c8ad7` | 3 lines | [51058094505](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51058094505): 12:31:37–12:31:45 | [51058113750](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51058113750): 12:31:52–12:31:57, `PASS reviewed — reviewed at 9df1be7, and 3 lines changed since` | [51057986017](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057986017): created 12:31:46, ran 12:32:04–12:32:12 |
| `43c8ad7` | 11 lines | [51057051967](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057051967): 12:26:42–12:26:50 | [51057071845](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51057071845): 12:28:06–12:28:16, `FAIL re-review — 11 lines changed since the review at 9e0dcfd` | [51056851801](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51056851801): created 12:26:50, ran 12:28:23–12:28:28 |

- With `v2.17.0` the re-run's job arrived while the push's job waited, and the
  push's run was `cancelled` one second later. The check on the pushed commit
  stayed `cancelled`.
- With `queue: max` the re-run arrived the same way in all four shots, and no
  run was cancelled. The push's check concluded on its own, `success` for 3
  lines and `failure` for 11, with no re-run by hand.
- The verdict did not loosen: the push of 11 lines failed as `re-review`, and
  the gate took the label off.
- In each of those four shots the three jobs ran one at a time, in the order
  they were created: the label's, the push's, the re-run. The re-run judged
  nothing, because the head had moved.

The bug was found on
[wand#271](https://github.com/akira-toriyama/wand/pull/271) and
[capsule#44](https://github.com/akira-toriyama/capsule/pull/44) the same day,
with the same sequence of job times.

## The comm of ubuntu-26.04

`ubuntu-latest` is ubuntu-26.04, whose `sort` and `comm` are uutils coreutils
0.10.0. That `comm` compares two lines together with their newline, and a
newline sorts after a tab. So it takes `x` before `x<tab>y` as out of order,
while `sort` under `LC_ALL=C` writes them that way. The gate writes an added
blank line as `<path><tab>+`, and an added line that starts with a tab as the
same text and the rest. When a file holds one more blank line than the review
saw, `comm -3` prints every such line of the file twice.

uutils fixed it in
[7ba5e53](https://github.com/uutils/coreutils/commit/7ba5e537d), which 0.13.0
is the first release to hold. The input decides the result, so it is the same on
every run. `comm` pairs only equal lines, so the count is never too low, and no
pull request passed on it that should have failed.

Measured on 2026-12-23 on the runner image `ubuntu26 20261214.36.1`
([run 51216698653](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51216698653)),
with the script of `v2.18.0` and the one that counts with awk, `2545e81` of
[.github#358](https://github.com/akira-toriyama/.github/pull/358), on pairs of
commits from pull requests of `quern`. The script of `v2.18.0` gives the numbers
of the last column with GNU's `comm` 9.7 and with the one of macOS.

| Reviewed commit and head | `v2.18.0` | awk |
|---|---|---|
| `4ac261b`, `90619aa` | 941 | 43 |
| `df05ea9`, `4ebb33c` | 361 | 61 |
| `c0a1ae5`, `886ab11` | 679 | 65 |
| `b499b1a`, `db31b87` | 1830 | 106 |
| `886ab11`, `75c4c18` | 7 | 7 |

The same day it was fired in two pull requests, closed without merging:
[glyph-livefire#240](https://github.com/akira-toriyama/glyph-livefire/pull/240)
with `v2.18.0` and
[#241](https://github.com/akira-toriyama/glyph-livefire/pull/241) with
`2545e81`. Each added a file of 12 functions of 4 lines, a blank line and an
indented one among them, got the label, and then added functions to the file.

| Gate | Added since the review | Job log |
|---|---|---|
| `v2.18.0` | 1 function, 4 lines | [51216945187](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51216945187): `FAIL re-review — 28 lines changed since` |
| `2545e81` | 1 function, 4 lines | [51216944044](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51216944044): `PASS reviewed — …, and 4 lines changed since` |
| `2545e81` | 3 functions, 12 lines | [51217128441](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51217128441): `FAIL re-review — 12 lines changed since` |

## Renames after a review

git pairs a deleted file with an added one as a rename when their contents are
similar enough, 50% by default. A fix of a few lines after a review can move a
file across that limit. `git diff -M` then prints the lines that differ at one
commit and both whole files at the other. Without the pairing, a file that is
only renamed after the review counts in full. The table test pins both cases,
and that 11 more changed lines fail each of them.

Measured on 2026-12-24. The first row is a local run of the script on two
commits of [dotfiles#537](https://github.com/akira-toriyama/dotfiles/pull/537),
`d92afda` and `f299d86`, where the gate had counted 431 lines. The other rows
are job logs of three pull requests in `glyph-livefire`, closed without merging.

| Gate | Changed after the review | Paired | Not paired | Verdict |
|---|---|---|---|---|
| `d074b89` | dotfiles#537: 31 lines, and a renamed file is no longer paired | 431 | 31 | `FAIL re-review — 31 lines changed since` |
| `v2.20.2` | [#258](https://github.com/akira-toriyama/glyph-livefire/pull/258): 2 lines replaced in a renamed file, which is then no longer paired | 390 | not counted | [51487157434](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51487157434): `FAIL re-review — 390 lines changed since` |
| `d074b89` | [#257](https://github.com/akira-toriyama/glyph-livefire/pull/257): the same 2 lines | 390 | 4 | [51487190199](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51487190199): `PASS reviewed — …, and 4 lines changed since` |
| `d074b89` | #257: 11 more lines | 401 | 15 | [51487429621](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51487429621): `FAIL re-review — 15 lines changed since` |
| `d074b89` | [#256](https://github.com/akira-toriyama/glyph-livefire/pull/256): a file with one line changed is renamed | 4 | 156 | [51487119988](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51487119988): `PASS reviewed — …, and 4 lines changed since` |
| `d074b89` | #256: 11 more lines | 15 | 167 | [51487286810](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51487286810): `FAIL re-review — 15 lines changed since` |

## A file deleted at one of the two commits

A file that the review saw deleted, and that the head holds again, counts by
the lines it holds at the head. A file that is deleted after the review counts
by the lines it held at the review. Both are the number that
`git diff <reviewed> <head>` prints for the file. git prints the lines of a
deleted file under one prefix (`a/<path>`) and the lines removed from a file
that stays under another (`b/<path>`). The gate keeps both under one path, so
the two diffs share the lines that both commits take out of the file.

Measured on 2026-12-24 with local runs of the script of `v2.21.0`, which kept
the lines under the path as git prints it, and of `b7104e1`, the script that
keeps them under one path. The base holds a file of 40 lines. Each count is
given with rename pairing and without it.

| Reviewed commit | Head | `v2.21.0` | `b7104e1` | `git diff <reviewed> <head>` |
|---|---|---|---|---|
| The file deleted | One new line at its path | 81, 81 | 1, 1 | 1 |
| The file deleted | One new line and ten of the file's own | 71, 71 | 11, 11 | 11 |
| The file cut to 5 lines | The file deleted | 75, 75 | 5, 5 | 5 |
| The file deleted | One new line at its path, and another file of 40 lines renamed | 81, 161 | 1, 81 | 1 with pairing, 81 without |

The same day both scripts were fired in two pull requests of `glyph-livefire`,
closed without merging. The caller of
[#263](https://github.com/akira-toriyama/glyph-livefire/pull/263) pinned the
gate to `v2`, which was at `v2.21.0`, and the caller of
[#264](https://github.com/akira-toriyama/glyph-livefire/pull/264) pinned it to
`b7104e1`. Each pull request deleted a file of 31 lines, got the label, and
then put lines at the path.

| Gate | Put at the path after the review | Job log |
|---|---|---|
| `v2.21.0` | One new line | [51529642514](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51529642514): `FAIL re-review — 63 lines changed since` |
| `b7104e1` | One new line | [51530672613](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51530672613): `PASS reviewed — …, and 1 lines changed since` |
| `b7104e1` | One new line and ten of the file's own | [51530950382](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51530950382): `FAIL re-review — 11 lines changed since` |

Two smaller changes give the first row's count too. Each of them passes lines
that changed after the review, so neither was taken:

- **One prefix for both sides of the diff, and no more.** git prints the lines
  that a file loses as it is renamed under the new path. With one prefix they
  are kept under that path alone, like the lines that another file lost there.
  Measured on 2026-12-24 with `d750c56`: a file is renamed to a path without
  its first 6 lines and reviewed, and another file that starts with the same 6
  lines is then renamed to that path instead. The script with one prefix
  counts 0 lines and passes the pull request, where
  `git diff <reviewed> <head>` is 148 lines. The gate keeps a line that a
  renamed file lost with both paths of the file, and counts 12 lines. The
  table test pins the case.
- **`git diff <reviewed> <head>` as an upper bound of the count.** A merge of
  the base branch that keeps the pull request's side of a file undoes the
  base's change to it, and the file is equal at the two commits. Measured on
  2026-12-24: the base adds 20 lines to a file, and the merge keeps the file as
  the review saw it. The two commits differ by 0 lines, and the gate counts 20.

The same day `b7104e1` was run beside the script of `v2.21.0` on 1,600 random
pairs of a reviewed commit and a head, built by a script that was not kept.
Files were changed, deleted, put back, emptied, renamed and renamed onto the
path of a deleted file, and the base branch was merged in between on 656 of
the pairs.

- No count was higher than the one of `v2.21.0`, with rename pairing or
  without it. A second run the same day, on 2,400 pairs built by another
  script that was not kept, found 2 pairs where the count with rename pairing
  is higher, by 2 and by 4 lines. On each, the path that a file was renamed to
  at one commit names another file at the other commit, and both files lost
  lines that read the same. `v2.21.0` shared those lines.
- On each of the 944 pairs whose merge base did not move, the count without
  rename pairing was the number of lines by which the two commits differ,
  file by file, where a line that moved within its file differs by none. The
  script of `v2.21.0` gave that number on 767 of them.
- At a threshold of 10, the verdict changed on 39 pairs, each time from
  `re-review` to `reviewed`. On the 32 of them whose merge base did not move,
  `git diff <reviewed> <head>` is 10 lines or fewer, with rename pairing or
  without it.

## The base branch merged in after a review

When the head's merge base is not the reviewed commit's, the gate merges the
reviewed commit with the head's merge base, and takes the reviewed diff from
the merged tree against that merge base. The merge is
`git merge-tree --write-tree --messages --merge-base=<the reviewed commit's merge base> <the reviewed commit> <the head's merge base>`.
Both diffs are then the pull request's changes against one commit. A merge of
the base branch moves the head's merge base. Compared against two commits, a
change that the pull request and the base branch both made is in the diff at
the reviewed commit and not in the diff at the head. So is a line that the
pull request changes in a file that the base branch renames, under the old
name.

When git reports a conflict, the gate compares the reviewed commit as it is,
against its own merge base ([Limits](#limits)). git reports a conflict with
exit code 1 and a line that starts with `CONFLICT` among its messages. For one
kind of conflict it prints that line and exits 0 (the seventh row below), so
the gate reads both. It runs the merge under `LC_ALL=C`, because git
translates the word. The gate also makes the merge with the two sides swapped,
and takes the merged tree only when both merges are clean and give one tree:
git merges the commits of the eighth row into two trees, and prints no
`CONFLICT` line for either. `--merge-base` needs git 2.40, and the gate exits
2 when `git merge-tree` exits with another code.

Measured on 2026-12-24 with git 2.54.0, in local runs of three scripts:
`6c9e6d4`, which compared the reviewed commit as it is in every row,
`d750c56`, which took the tree of one merge, and `6cfd7ff`, which merges both
ways round. In each row the pull request also adds a file of 30 lines before
the review. The table test pins each row.

| Reviewed | The base branch, merged in after the review | After the merge | `6c9e6d4` | `d750c56` | `6cfd7ff` | `git diff <reviewed> <head>` |
|---|---|---|---|---|---|---|
| A file of 30 lines deleted | Deletes the same file | Nothing | 30 | 0 | 0 | 0 |
| The same | The same | 11 new lines | 41 | 11 | 11 | 11 |
| 6 lines added to a file | Renames that file | Nothing | 12 | 0 | 0 | 0 with rename pairing, 92 without |
| Nothing else | Adds 20 lines to a file | The merge keeps the file as the review saw it | 20 | 20 | 20 | 0 |
| 3 of the 12 functions of a file taken out | Takes 3 other functions out | The 3 functions put back, 12 lines | 12 | 12 | 12 | 24 |
| A file of 30 lines deleted, and a line added at the end of another file | Deletes the same file, and adds another line at the same place | The merge keeps the pull request's line | 31 | 31 | 31 | 0 |
| A file renamed without its first 6 lines | Rewrites the file under its old name, and adds it under the new name as the pull request has it | Nothing | 41 | 41 | 41 | 19 |
| A file of 40 lines copied to a second name, and 12 lines added to it under the first | Renames the file to the second name | The merge as git commits it: no file under the first name, and the 12 lines in no file | 52 | 0 | 52 | 52 |

git 2.54.0 calls the merge of the seventh row clean. `git merge` and
`git merge-tree` print `CONFLICT (rename involved in collision)`, exit 0, and
leave conflict markers in the renamed file. A script that reads the exit code
alone compares the head with that tree. It counts 4 lines, the ones that name
the two sides in the markers, and passes the pull request. Under `de_DE.UTF-8`
git prints `KONFLIKT`, and a script that reads the messages without
`LC_ALL=C` counts 4 lines too.

git 2.54.0 calls the merge of the eighth row clean as well, and prints no
`CONFLICT` line. The tree of `git merge`, and of `git merge-tree` with the
reviewed commit as the first side, holds the file under its second name as the
base branch has it and no file under the first name. The 12 lines that the
review saw are in no file. With the two sides swapped, `git merge-tree` exits
0 too, and its tree holds the 12 lines under the second name. `d750c56`
compares the head with the first tree, counts 0 lines and passes the pull
request. `6cfd7ff` finds two trees and compares the reviewed commit as it is.
It counts 52 lines: the 12, and the 40 of the copy, which the base branch
holds too.

Both rows come from the same code of git: `process_renames` and
`process_entry` of `merge-ort.c`, read at the tag `v2.54.0` on 2026-12-24. For
a path that both sides add with one content, git takes the first side's entry.
It still does after the content merge of a rename onto that path has replaced
the entry of the side that renamed. With the rename on the first side, the tree gets
that content merge, conflict markers included (the seventh row). With the
rename on the second side, the tree gets the first side's own copy, and what
the first side did to the file under its old name is lost (the eighth row).
The two orders give two trees in the seventh row too: a script without the
`CONFLICT` line still counts 41 there. The table test pins that line with a
git that merges in one order whichever way round it is asked.

The same day the gate was fired in two pull requests of `glyph-livefire`,
closed without merging, whose bases were temporary branches. The caller of
[#270](https://github.com/akira-toriyama/glyph-livefire/pull/270) pinned the
gate to `v2`, which was at `v2.21.0`, and the caller of
[#272](https://github.com/akira-toriyama/glyph-livefire/pull/272) pinned it to
`d750c56`. Each pull request deleted a file of 31 lines and got the label. The
base branch then deleted the same file, and the pull request merged it in. The
second pull request had also renamed a file without 6 of its lines. After 11
new lines and a second label, its base branch rewrote that file under its old
name and added it under the new name, and `git merge` 2.54.0 committed the
merge with conflict markers. The runner's git was 2.56.1.

| Gate | After the review | Job log |
|---|---|---|
| `v2.21.0` | The merge of the same deletion | [51545160132](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51545160132): `FAIL re-review — 31 lines changed since` |
| `d750c56` | The merge of the same deletion | [51549156251](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51549156251): `the reviewed commit is compared as merged with it`, then `PASS reviewed — …, and 0 lines changed since` |
| `d750c56` | That merge, then 11 new lines | [51549271743](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51549271743/attempts/1), attempt 1: `FAIL re-review — 11 lines changed since` |
| `d750c56` | The merge that git committed with conflict markers | [51549653339](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51549653339): `the reviewed commit does not merge with it cleanly`, then `FAIL re-review — 41 lines changed since` |

`6cfd7ff` was fired the same day in two more pull requests of
`glyph-livefire`, closed without merging, with git 2.56.1 on the runner. In
[#275](https://github.com/akira-toriyama/glyph-livefire/pull/275) the pull
request deleted a file of 31 lines beside other changes and got the label, and
the base branch then deleted the same file. In
[#276](https://github.com/akira-toriyama/glyph-livefire/pull/276) the pull
request added a file of 30 lines, copied a file of 24 lines to a second name,
added 12 lines to it under the first name and got the label. The base branch
then renamed the file to the second name, and the pull request merged it in as
`git merge` 2.54.0 commits it.

| Gate | After the review | Job log |
|---|---|---|
| `6cfd7ff` | The merge of the same deletion | [51561904515](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51561904515): `the reviewed commit is compared as merged with it`, then `PASS reviewed — …, and 0 lines changed since` |
| `6cfd7ff` | The merge that lost the 12 lines | [51562779288](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51562779288): `git merges the reviewed commit with e3f14cf into the tree 5c9365e, and into 911bb13 with the two sides swapped`, then `FAIL re-review — 36 lines changed since` |

The job log of the second row names two trees: git 2.56.1 merges the two
commits into two trees as well. The 36 lines are the 12, and the 24 of the
copy.

Dropping each line of the reviewed diff that `git diff` of the two merge bases
also prints gives the counts of the first two rows without a merge. It was not
taken, because it passes lines that changed after the review. The gate
compares a line by its path and its text, and a line that the base branch
changed can read the same as a line that only the pull request changed. In the
fifth row, 6 of the 12 lines that the pull request puts back are `}` and blank
lines, and the functions that the base branch took out end with the same two
lines. A script that drops lines that way counts 6 there and passes the pull
request. The fourth row is the case against `git diff <reviewed> <head>` as an
upper bound of the count
([above](#a-file-deleted-at-one-of-the-two-commits)).

The same day `d750c56` was run beside the script of `6c9e6d4` on 2,400 random
pairs of a reviewed commit and a head, built by a script that was not kept.
The base branch changed files, took files over as the pull request had them
at the review, and was merged in, cleanly or with a conflict that was then
resolved. The merge base moved on 1,830 of the pairs. The pull request was
over the threshold on 1,925: the merge base did not move on 553 of those, the
reviewed commit merges cleanly with the head's merge base on 959, and git
reports a conflict on 413.

- On the 553 and the 413, the two scripts gave the same counts, with rename
  pairing and without it.
- On the 959, the count was lower than the one of `6c9e6d4` on 490 and equal
  on 466. It was higher on 3, by 1, 1 and 5 lines. Both scripts fail those 3
  pull requests, and the count of `d750c56` is the number of lines that
  `git diff` prints between the merged tree and the head.
- The verdict changed on 160 pairs, each time from `re-review` to `reviewed`.
  Each of them was read. On 159, `git diff` between the merged tree and the
  head prints 10 lines or fewer, with rename pairing or without it. On the
  other one it prints 13 lines both ways and the gate counts 7: three of the
  lines moved within a file that the pull request adds (the first entry of
  [Limits](#limits)). The script of `6c9e6d4` counts 7 there too, when the
  merged tree is given to it as the reviewed commit.
- git exited 0 and printed `CONFLICT (rename involved in collision)` on 3 of
  the 1,830 pairs, and each of the 3 trees holds conflict markers. A script
  that reads the exit code alone passes one of the 3 pull requests, with 4
  lines. None of the 1,280 trees that git built without a `CONFLICT` line
  holds a conflict marker.
- The script that drops lines by `git diff` of the two merge bases passes 3
  pull requests that the gate fails after a clean merge. `git diff` between
  the merged tree and the head prints 11, 11 and 13 lines on them.

Two more runs the same day, by two other generators that were not kept, set
`6c9e6d4` beside `d750c56`, and the second run beside `6cfd7ff` too. The first
built 3,000 pairs. The second built 2,400, and there the base branch often
moved or copied a file to the path that the pull request had moved or copied
it to.

- In the first run, git merged the reviewed commit with the head's merge base
  cleanly on 1,653 pairs, and into two trees on 3 of them. In the second run
  it was 44 of 1,298.
- On 29 of the 47, the base branch renames a file to a path where the pull
  request adds a file, as in the eighth row. The tree with the reviewed commit
  as the first side lacks lines that the pull request added. The second run
  built 26 of the 29. `d750c56` passes 11 of the 26 pull requests as
  `reviewed`, with 0 to 10 lines. On 6 of the 11, `git diff` between the
  swapped tree and the head prints more than 10 lines, with rename pairing and
  without it.
- On the other 18, the pull request renames a file to a path where the base
  branch adds one. The tree with the reviewed commit as the first side holds
  every line of the swapped tree, and the swapped tree lacks lines that the
  base branch added. `d750c56` passes 8 of the 18 pull requests, with 0 to 6
  lines.
- `6cfd7ff` gives the counts of `6c9e6d4` on all 44 pairs of the second run,
  and fails the 19 pull requests. The gate does not tell which of two trees
  is the merge, so it takes neither, and on the 8 it asks for a review that
  `d750c56` did not ask for.
- Of the 1,254 pairs of the second run that git merges into one tree, the
  tree is the one that a merge without rename detection gives on 1,154, and
  the head's merge base with the pull request's diff applied as a patch, or
  the other way round, on 23. On the other 77 neither can be made. On 75 of
  them, each line that one side alone added or took out is in the tree as
  many times as that side holds it. The 2 others were read: a file that one
  side copied and the other renamed to the same path is in the tree once.
- Over the threshold, where the merge base did not move and where the gate
  compared the reviewed commit as it is, the scripts gave the counts of
  `6c9e6d4`: `d750c56` on 750 and 479 pairs of the first run, and `6cfd7ff` on
  635 and 451 of the second.
- With `6cfd7ff` the verdict changed from `re-review` to `reviewed` on 206
  pairs of the second run, and with `d750c56` on 263 of the first. On all but
  6 of them, `git diff` between the merged tree and the head prints 10 lines
  or fewer, with rename pairing or without it. On the 6, lines moved within a
  file that the pull request changes (the first entry of [Limits](#limits)).
  The verdict changed the other way on one pair of the first run. A file of
  59 lines, added after the review as a copy of one that the pull request
  renamed, counts 0 with `6c9e6d4`, which pairs it as a rename, and 59 with
  `d750c56`.

## The pull requests of dependabot

The gate passes a pull request of dependabot as `exempt`, and the pull request
can merge where the gate is required. By 2026-12-23, dependabot had started 53
runs of the gate, on 12 pull requests in six repositories. No run failed. Each
of the 13 head commits has at least one run that passed, and the job log of
each of the 29 runs that passed says `PASS exempt`.

| Release that `v2` named | Passed | Cancelled |
|---|---|---|
| `v2.16.0` | 3 | 3 |
| `v2.17.0` | 15 | 21 |
| `v2.18.0` | 5 | 0 |
| `v2.19.0` | 6 | 0 |

- **Cancelled runs.** Dependabot opens a pull request and labels it within
  seconds, and each of those events starts a run. Each of the 24 cancelled runs
  was cancelled while it waited, because a later run arrived. `v2.18.0` is the
  first release with the `queue: max` of [decision 7](#decisions).
- **A merge.** [ridge#193](https://github.com/akira-toriyama/ridge/pull/193)
  has two runs that passed, such as
  [50985084295](https://github.com/akira-toriyama/ridge/actions/runs/50985084295),
  and three that were cancelled. The gate is required there. Auto-merge was
  armed at 05:55:22 UTC on 2026-12-22, and GitHub merged the pull request at
  06:18:36, four seconds after the last required check passed.
- **A pull request older than the caller.** Dependabot opened
  [sill#242](https://github.com/akira-toriyama/sill/pull/242) on 2026-12-11,
  before `sill` had the caller. On 2026-12-20 dependabot rebased it with nobody
  asking that day, and
  [run 50615758990](https://github.com/akira-toriyama/sill/actions/runs/50615758990)
  started three seconds later and passed.
- **The token.** The job log of each of the 29 runs lists `Actions: write` and
  `PullRequests: write`, which the caller grants, and `Secret source:
  Dependabot`.

## The threshold

The default of 10 lines was chosen without a measurement. This one came after,
on 2026-12-20, over the 779 pull requests that the account's repositories
merged from 2026-11-20 on. 167 of them came from the four bot branch prefixes,
and 12 of those change more than 10 lines. Of the other 612:

| Lines changed | Pull requests over it | Share |
|---|---|---|
| 10 | 431 | 70% |
| 50 | 323 | 53% |
| 100 | 249 | 41% |
| 200 | 190 | 31% |

The median was 65 lines. The same number bounds the lines changed after a
review, so a lower threshold also sends more fixes to a second reviewer.

## Limits

- A line that moves within its file counts as unchanged since the review: it
  is in the pull request's diff at both commits.
- A file that the pull request adds, and that is renamed after the review,
  counts in full under both names, with rename pairing and without it: the base
  has no file to pair it with. So does a pull request in which one file is
  renamed after the review and another stops being paired as a rename, because
  the smaller count is taken over the whole pull request and not per file. The
  gate then asks for a review that was not needed.
- The gate counts 0 lines when a rename is undone after the review and only the
  lines that the pull request had added stay in the new file. With rename
  pairing, the two diffs hold the same lines. Measured on 2026-12-24 with a
  file of 40 lines, renamed with 12 lines added: `git diff <reviewed> <head>`
  is 80 lines, and the gate passes the pull request as `reviewed`.
- A file that is deleted at one of the two commits and empty at the other
  counts as unchanged since the review: no line differs, and
  `git diff <reviewed> <head>` prints none. Measured on 2026-12-24 with a file
  of 40 lines, both ways round: the gate counts 0.
- A change that the base branch makes too counts as changed since the review
  when the merge that brings it in has a conflict in any file, or gives
  another tree with its two sides swapped. The gate then
  compares the reviewed commit as it is, and the lines are in the pull
  request's diff at the reviewed commit and not in its diff at the head
  ([measured](#the-base-branch-merged-in-after-a-review), the sixth row: 31
  lines, where `git diff <reviewed> <head>` is 0). The gate then asks for a
  review that was not needed.
- The gate asks for the review again when the reviewed commit is not in its
  checkout. That is what rewriting the branch after a review is expected to
  leave, and it was not fired at GitHub: the table test stands in with a
  commit the repository does not have.
- A binary file adds no lines. The table test checks the count against
  `git diff --numstat` on a diff that holds one.
- No run shows the gate writing a comment or a label in a run that dependabot
  started: it passes an exempt branch before it writes anything. The nearest
  measurement is `version-preview`, whose caller also grants
  `pull-requests: write` to a reusable: on
  [sill#242](https://github.com/akira-toriyama/sill/pull/242), run 49563547075
  ran with dependabot as its actor and wrote its comment.
- `gh pr merge --admin` was not tried in `canon`, `zmk-vfx-beacon` and
  `zmk-vfx-lantern`, which require the gate with a ruleset. Each ruleset has no
  bypass actor, and the API reports `current_user_can_bypass` as `never`
  (2026-12-23).
