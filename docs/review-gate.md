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
verdicts in order, the record, what a run takes from its event, and what a
re-run does.
[`tests/review-gate.test.sh`](../tests/review-gate.test.sh) pins them. This
page holds what the code cannot say: where the gate runs, why it is shaped
this way, and what was measured on GitHub.

## Where it runs

fleet-sync writes the caller, [`fleet/review-gate.yml`](../fleet/review-gate.yml),
into every repository it manages. The hub calls the gate on its own pull
requests with
[`self-review-gate.yml`](../.github/workflows/self-review-gate.yml), which is
kept by hand. The other repositories that fleet-sync skips have no caller: a
template and two worked examples. `skip-fleet-sync` in
[`repos.toml`](../repos.toml) marks each of them, and its value says why.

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
   and only from a comment that `github-actions[bot]` wrote. The line also
   holds the pull request's base branch at that event and the merge base of
   the two, for decision 11.
3. **Lines changed after a review are counted from the reviewed commit, by
   comparing the pull request's own diff at the two commits.** A fix of a few
   lines after a review needs no second review; more than `threshold` lines
   do. `git diff <reviewed> <head>` would also count every line of the base
   branch that a later merge brings in. The comparison is made with git's
   rename pairing and without it, and the smaller count is used, because each
   one counts whole files for some small change
   ([measured](#renames-after-a-review)). A rename is compared as a deleted
   file and an added one when the other commit holds another file at its new
   path, because the pairing prints no line for what a renamed file keeps
   ([measured](#a-rename-that-the-other-commit-contradicts)). A file that one
   of the two commits deletes is compared as the same file that the other
   commit holds, so it counts by the lines it holds there
   ([measured](#a-file-deleted-at-one-of-the-two-commits)). A change that the
   base branch makes too is left out of the count without pairing, because a
   merge of the base branch takes it out of the pull request's diff
   ([measured](#a-change-that-the-base-branch-makes-too)).
4. **A failure that ends a review takes the label off.** `re-review` and
   `reviewed-commit-gone` mean that the review does not cover the pull request
   any more. Adding the label again after the next review is then the one step
   that passes the gate. The gate keeps the commit of the ended review on
   record, under a key of its own. So a later run, such as the one that a new
   body starts, still says how many lines changed since that commit, and the
   next reviewer reads those and not the whole pull request
   ([measured](#a-run-after-the-review-ended)). No verdict reads that key: with
   the label gone, no such count passes the gate. A label taken off by hand
   withdraws the review, and the gate drops the record.
   `no-record` leaves the label on: the run that the label started can be
   waiting behind the run that fails, and it records the review only when it
   finds the label (decision 12). Where no such run follows, the comment names
   the two commands that take the label off and add it again. GitHub started
   none for 3 of 5 labels that followed a push by about a second
   ([measured](#events-that-arrive-together)).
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
   push's run that goes before the label's finds the label and no record of
   the review, and fails as `no-record`. The label's run then records the
   commit and re-runs it (decisions 8 and 12).
8. **The run that the label starts re-runs the runs that failed before it.**
   GitHub keeps a red run beside the green one. Measured on
   glyph-livefire#230 before this was added: after the label, `cifail wait`
   still exited 1 on the old run, and `prq` still listed it as a failing
   optional check, while `prq`'s `state` had moved from `UNSTABLE` to `CLEAN`.
   The label's run re-runs the failed runs of the gate on its own commit. It
   re-runs those on the head too, when a push has moved the head since the
   label: a push's run that went before the label's run failed there as
   `no-record`. A re-run replays the event of its first attempt, and judges
   nothing once the pull request is closed or its head has moved.
9. **The comment is in Japanese.** It is an instruction to the agent that
   merges, and this fleet writes those in Japanese. The job log, like every
   log here, is in English, and says the same on its `FAIL` line.
10. **awk counts the lines changed after a review, and `comm` does not.** The
    `comm` of ubuntu-26.04 counts lines that both files hold
    ([measured](#the-comm-of-ubuntu-2604)). The awk program counts the copies of
    each line in the two files, so it needs no sorted input and no agreement
    between two tools on an order.
11. **A new base branch starts a run, and a review counts for the diff that
    it saw.** A pull request holds other lines once it has another base
    branch. `gh pr edit --base` gives it one, and GitHub does when the base
    branch is merged and deleted. Both arrive as an `edited` event, so the
    callers list it
    ([measured](#a-base-branch-that-changes-after-a-review)). A new title or
    body is `edited` too, and the gate judges it like any other event. A job
    `if:` that skipped those runs would pass the required check on a pull
    request that the gate fails, because a skipped job reports `Success`
    ([GitHub's docs](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-jobs-with-conditions)).
    While the pull request has another base branch than the recorded one,
    the reviewed commit is measured from the recorded merge base, and the
    head from its merge base with the new branch. So each line that the new
    base branch brings into the diff, or takes out of it, counts as changed
    since the review. The merge base is recorded because the old branch can
    be gone by then: the checkout of the run that followed GitHub's own
    change had none. The record finds the change, and not the event, so a
    run of any later event counts the same lines. While the base branch is
    the recorded one, the reviewed commit is measured against that branch as
    it is now, and the recorded merge base is not read. The two differ when
    the base branch takes in commits of the pull request: their lines leave
    the diff at both commits, and from the recorded merge base they would
    count as lines that left it after the review.
12. **A run judges by the labels and the base branch that the pull request
    has when the run starts.** An event carries the pull request as it was
    when GitHub made the event. The run starts seconds later, behind the runs
    of the pull request that were waiting, and by then a label is added or an
    earlier run has taken it off. A gate that judges by the labels of the
    event fails a pull request whose label's run has just passed, and tells
    the reviewer of a pull request that has lost its label to add the label
    again ([measured](#events-that-arrive-together)). The run takes from its
    event what the pull request does not keep: the commit to judge, and, on
    the `labeled` event, that the label was put on that commit and against
    which base branch. The label's run reads the labels too, and records
    nothing once the label is gone.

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

## Events that arrive together

The gate of `v2.22.0` judged by the labels of its event, and its job log
prints them. Two shapes went wrong with it on 2026-12-27.

- **A push and the label in the same second.** On
  [furrow#789](https://github.com/akira-toriyama/furrow/pull/789) GitHub
  created both runs at 04:03:27, on one commit. The label's run went first
  ([52054256266](https://github.com/akira-toriyama/furrow/actions/runs/52054256266), 04:03:34–04:03:43):
  `PASS reviewed — reviewed at 7e8a8bd`. The push's run followed
  ([52054256612](https://github.com/akira-toriyama/furrow/actions/runs/52054256612), first attempt, 04:04:02–04:04:14). Its event
  carried `LABELS: []`, so it ended `FAIL review-needed` and wrote the comment
  again without the record. The pull request kept the label and a red check.
- **An edit of the pull request right after a push.** On
  [ridge#194](https://github.com/akira-toriyama/ridge/pull/194) the push's run
  ended `FAIL re-review — 59 lines changed since the review at 7033d95` and
  took the label off ([52075145460](https://github.com/akira-toriyama/ridge/actions/runs/52075145460), first attempt). The run of the
  `edited` event followed ([52075152864](https://github.com/akira-toriyama/ridge/actions/runs/52075152864), first attempt). Its
  event carried the label, so it warned `could not remove the label`, ended
  `FAIL no-record`, and wrote `the reviewer adds the label again`. The comment
  then asked for the label alone, where 59 lines waited for a review.
  [prq#83](https://github.com/akira-toriyama/prq/pull/83) went the same way
  with 43 lines ([52068216375](https://github.com/akira-toriyama/prq/actions/runs/52068216375), [52068218066](https://github.com/akira-toriyama/prq/actions/runs/52068218066)).

Both were fired the same day in four pull requests in `glyph-livefire`, all
closed without merging. The caller pinned the gate to `5ca295c` of
[.github#406](https://github.com/akira-toriyama/.github/pull/406) in #303,
#305 and #306, and to `v2`, which was at `v2.22.0`, in #304. The threshold was
the default 10. A run is quoted on its first attempt.

**The label after a push of 3 lines.** The first column is the time from the
return of `git push` to the return of the call that added the label.

| Gap | Gate | Runs, in the order their jobs ran | The pull request after |
|---|---|---|---|
| 3.8 s | `5ca295c` | the push's, [52094422917](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094422917): `FAIL no-record`, the label left on. The label's, [52094426284](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094426284): `PASS reviewed — reviewed at 1a02785`, then `re-ran run 52094422917`, which passed | green |
| 3.8 s | `v2.22.0` | the push's, [52094434921](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094434921): `LABELS: []`, `FAIL review-needed`. The label's, [52094436109](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094436109): `PASS reviewed — reviewed at 5ea19bd`, then re-ran the push's, which passed | green |
| 2.3 s | `5ca295c` | the label's, [52094765761](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094765761): `PASS reviewed — reviewed at 4f2d601`. The push's, [52094766224](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094766224): `PASS reviewed — reviewed at 4f2d601, and 0 lines changed since` | green |
| 2.4 s | `v2.22.0` | the label's, [52094774097](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094774097): `PASS reviewed — reviewed at 44e44c2`. The push's, [52094775846](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52094775846): `LABELS: []`, `FAIL review-needed — 24 changed lines` | red, with the label on and no record in the comment |
| 1.6 s | `5ca295c` | the label's, [52097085032](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52097085032): `PASS reviewed — reviewed at c0b6a2d`. The push's, [52097085353](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52097085353): `PASS reviewed — reviewed at c0b6a2d, and 0 lines changed since` | green |
| 1.0 s | `5ca295c` | no run for the label. The push's, [52093462293](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52093462293): `FAIL no-record`, the label left on | red |
| 1.0 s | `5ca295c` | no run for the label. The push's, [52097075652](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52097075652): `FAIL no-record`, the label left on | red |
| 1.1 s | `v2.22.0` | no run for the label. The push's, [52093471411](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52093471411): `FAIL no-record`, the label taken off | red |
| 1.0 s | `5ca295c` | the label's, [52096448538](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52096448538), on the commit before the push: `PASS reviewed — reviewed at 2965c75`. The push's, [52096451483](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52096451483): `PASS reviewed — reviewed at 2965c75, and 3 lines changed since` | green |
| 1.1 s | `v2.22.0` | the label's, [52097077012](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52097077012), on the commit before the push: `PASS reviewed — reviewed at 1f48670`. The push's, [52097081459](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52097081459): `PASS reviewed — reviewed at 1f48670, and 3 lines changed since` | green |

- The fourth row is the shape of furrow#789, and the third is the same shot
  with the gate that reads the pull request.
- At a gap of about a second, no shot recorded the pushed commit. In two of
  those five the label's event named the commit before the push, and the 3
  pushed lines counted as changed since the review. In the other three GitHub
  started no run for the label, and the gate stayed red.
- The first of those red pull requests, #303, got the two commands of the
  `no-record` comment. The run of the `unlabeled` event found the label on
  again and failed as `no-record` ([52093893864](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52093893864)). The label's run ended
  `PASS reviewed — reviewed at 100d1cd` and re-ran both failed runs, which
  passed ([52093898606](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52093898606)).
- One `gh pr edit` with `--remove-label` and `--add-label` for the same label
  took the label off and did not add it (gh 2.96.0, on #305): the pull request
  got one `unlabeled` event and no `labeled` one. So the comment names two
  commands.

**A push of 12 lines after a review, and a new body 6 seconds later.** In
#304 a push of 9 lines had gone before it.

| Gate | The push's run | The run of the `edited` event | The comment after |
|---|---|---|---|
| `5ca295c` | [52095524860](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095524860): `FAIL re-review — 12 lines changed since the review at 2f0f664`, the label taken off | [52095532196](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095532196): `label "reviewed" absent`, `FAIL review-needed — 29 changed lines` | asks for a review, then the label |
| `v2.22.0` | [52095684431](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095684431): `FAIL re-review — 21 lines changed since the review at 44e44c2`, the label taken off | [52095692452](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095692452): `label "reviewed" present`, `could not remove the label`, `FAIL no-record` | asks for the label alone |

**What must stay red**, with `5ca295c`:

| Shot | Job log | The pull request after |
|---|---|---|
| The label put on and taken off within a second | the label's run, [52095321489](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095321489): `the pull request does not have the label now — no review is recorded`, `FAIL review-needed` | no label, no record |
| The label, and a push of 12 lines that returned 1.9 s later | the label's run, [52095821605](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095821605): `PASS reviewed — reviewed at 3f5d7bb`. The push's run, [52095830397](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52095830397): `FAIL re-review — 12 lines changed since the review at 3f5d7bb` | no label |
| A label whose record is gone: the gate's comment deleted by hand, then a new title | [52096088892](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52096088892): `FAIL no-record`, the label left on | the label, no record, and the two commands in the comment |

## A run after the review ended

A run that follows the one that took the label off finds no label. Fired on
2026-12-27 in
[glyph-livefire#311](https://github.com/akira-toriyama/glyph-livefire/pull/311),
with the caller pinned to `90ab1b9`, and in
[#312](https://github.com/akira-toriyama/glyph-livefire/pull/312), with `v2` at
`v2.23.0`, which keeps no record of an ended review. Both were closed without
merging. The threshold was the default 10. Each pull request added a file of 30
lines, got the label, and went through the four steps in order. The two lines
of the pin make the totals of #311 larger.

| Step | `90ab1b9` | `v2.23.0` |
|---|---|---|
| A push of 12 lines | [52116135028](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116135028): `FAIL re-review — 12 lines changed since the review at 01556b5`, the label taken off | [52116172612](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116172612): `FAIL re-review — 12 lines changed since the review at 7c2a6b3`, the label taken off |
| A new body | [52116193811](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116193811): `FAIL review-needed — 44 changed lines exceed the threshold 10 and the label "reviewed" is absent; 12 lines changed since the review at 01556b5` | [52116283745](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116283745): `FAIL review-needed — 42 changed lines exceed the threshold 10 and the label "reviewed" is absent` |
| A push that leaves 3 of the 12 lines | [52116259554](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116259554), first attempt: `FAIL review-needed — 35 changed lines`, `3 lines changed since the review at 01556b5` | [52116397900](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116397900), first attempt: `FAIL review-needed — 33 changed lines` |
| The label added again | [52116353921](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116353921): `PASS reviewed — reviewed at 1f38dda, and 0 lines changed since` | [52116513674](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52116513674): `PASS reviewed — reviewed at b03d23e, and 0 lines changed since` |

After the new body, the comment on #311 named `git diff 01556b5 9f542eb` as the
diff to review, and `prq 311` printed the reason of the second row under
`annotations`.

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

## A rename that the other commit contradicts

`git diff -M` prints a renamed file against the file it was renamed from. It
prints no line for what the two share, and none at all for a file that is
renamed and not changed. So the pull request's diff can hold the same lines at
the reviewed commit and at the head while one path holds different files. The
gate compared those lines, counted 0, and passed the pull request as
`reviewed`.

A commit contradicts a rename of the other commit when its diff holds a file
at the new path of the rename that is not the same rename: another file
renamed there, or a file added or changed there. The gate takes each
contradicted rename apart, into a deleted file and an added one, before it
compares the lines. The header of
[`scripts/review-gate.sh`](../scripts/review-gate.sh) holds the rule.

Measured on 2026-12-24 with local runs of the script of `6c9e6d4` and of
`60ef739`, with git 2.54.0. The base holds `old1.txt` and `old2.txt`, two
unrelated files of 40 lines. Each pull request also adds a file of 30 lines,
which keeps it over the threshold.

| Reviewed commit | Head | `6c9e6d4` | `60ef739` | `git diff <reviewed> <head>` |
|---|---|---|---|---|
| `old1.txt` renamed to `new.txt` | `old1.txt` back, and `old2.txt` renamed to `new.txt` | 0 | 160 | 160 |
| The same, with 2 lines added to `new.txt` | The same, with the same 2 lines | 0 | 160 | 160 |
| `old1.txt` renamed to `new.txt`, with 12 lines added | `old1.txt` back, and `new.txt` holds the 12 lines | 0 | 80 | 80 |
| A new file `new.txt` of 12 lines | `old1.txt` renamed onto `new.txt`, which keeps the 12 lines | 0 | 80 | 80 |
| `old1.txt` renamed to `new.txt`, with 2 lines added | The rename undone, and no `new.txt` | 2 | 2 | 2 with pairing, 82 without |
| `old1.txt` renamed to `new.txt` | `new.txt` renamed to `newer.txt` | 0 | 0 | 0 with pairing, 80 without |

The head of the last two rows has no file at `new.txt`, so it contradicts
nothing, and the rename stays paired. The table test pins the first five rows.

The same day both scripts were fired in two pull requests of `glyph-livefire`,
closed without merging. The caller of
[#277](https://github.com/akira-toriyama/glyph-livefire/pull/277) pinned the
gate to `v2`, which was at `v2.21.0`, and the caller of
[#278](https://github.com/akira-toriyama/glyph-livefire/pull/278) pinned it to
`60ef739`. Each pull request renamed `curry.md` to `dish.md`, got the label,
and then put `curry.md` back and renamed `haiku.md` to `dish.md`. Neither
rename changes a line, and `git diff <reviewed> <head>` is 94 lines.

| Gate | Job log |
|---|---|
| `v2.21.0` | [51602493792](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51602493792): `PASS reviewed — …, and 0 lines changed since` |
| `60ef739` | [51602497229](https://github.com/akira-toriyama/glyph-livefire/actions/runs/51602497229): `FAIL re-review — 94 lines changed since` |

`60ef739` was also run beside the script of `6c9e6d4`, on pull requests of the
fleet and on random ones:

- **472 pairs of a reviewed commit and a later commit, from 309 pull requests
  in 28 repositories of the fleet.** No count differs. One pair holds a
  contradicted rename, the first row of the table in
  [Renames after a review](#renames-after-a-review), and its count stays 31.
- **6,804 random pairs of a reviewed commit and a head, built by a script
  that was not kept.** Files were changed, deleted, copied and renamed. A
  rename was undone, undone with its added lines left at the new path, pointed
  at another name, and given another file as its source. The base branch was
  merged in between on 3,221 of the pairs, on some of them after it had made
  a change of the pull request too, a rename among them.
  - No count is lower than the one of `6c9e6d4`.
  - At a threshold of 10 the verdict changes on 241 pairs, each time from
    `reviewed` to `re-review`. Each was read, and each holds a contradicted
    rename. The two commits rename different files to one path on 114. One
    commit renames a file to a path where the other holds an added file on
    114. On 13 the head holds a changed file at the path, because the base
    branch had put a file there and was merged in. On 11 of those 13 the base
    branch had made the same rename as the pull request, which is an
    over-count that [Limits](#limits) lists.
  - Where the merge base did not move, `6c9e6d4` passes 168 pairs as
    `reviewed` on which `git diff -M <reviewed> <head>` is more than 10 lines.
    `60ef739` fails each of them. It also fails 4 pairs on which that diff is
    10 lines or fewer: the two files renamed to the path are near copies of
    one another, and git pairs the one that came back with the one that went.
- **5,084 random pairs built on 2026-12-25 by a second script that was not
  kept**, with renames that swap their files and a base branch that renames or
  deletes the source of a rename. The script of `7d888c4` lowers no count. The
  verdict changes on 128 pairs, each time to `re-review`, and each holds a
  contradicted rename. Where the merge base did not move, `6c9e6d4` passes 84
  pairs with `git diff -M <reviewed> <head>` over 10 lines, and `7d888c4` none.

**The gate uses the larger of the two counts with pairing.** A rename taken
apart can also count fewer lines than the same rename paired. That happens
where git pairs a file as a rename at one commit only: the other commit then
holds an added file at the new path, which contradicts the rename. The count
with contradicted renames taken apart is lower than the count of `6c9e6d4` on
23 of the random pairs, and it alone would change the verdict of 2 of them to
`reviewed`. On those 2, `git diff -M <reviewed> <head>` is 0 and 8 lines. On
the pull request of the second entry of [Limits](#limits), where one file stops
being paired and another is renamed after the review, it is 6 lines, and the
gate counts 82. This change was made to count the lines that pairing hid, and
it lowers no count. Whether the lower count is safe to use on every pull
request was not examined.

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
  are kept under the same path as the lines of a file that was deleted there.
  Measured on 2026-12-24: a file of 30 lines is deleted and reviewed, the base
  branch deletes it too and is merged in, and a file that starts with the same
  30 lines is renamed onto the path without them. The script with one prefix
  counts 0 lines and passes the pull request. The gate keeps a line that a
  renamed file lost with both paths of the file, and counts 60 lines. The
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

## A change that the base branch makes too

**The gate leaves such a change out of the lines changed since the review.**
A pull request and its base branch can both raise a pin, or both delete a
file. Once the base branch is merged in, the change is in the pull request's
diff at the reviewed commit and not in its diff at the head, though nobody
changed it since the review. The gate compares the reviewed diff with the base
branch's own diff between the two merge bases. A hunk that both hold, with the
same lines at the same place, is left out. The header of
[`scripts/review-gate.sh`](../scripts/review-gate.sh) holds the rule, and says
which lines of such a hunk count all the same.

All of this was measured on 2026-12-28, with three scripts: `e2beca3` is
without the rule, `b1328b3` is the first with it, and `b29f98c` also fails two
shapes of a pull request that `b1328b3` passes.

**The pull request that showed the count.** On
[wand#293](https://github.com/akira-toriyama/wand/pull/293) the review was at
`d098ad4`, and the head `61f10c6` had `main` merged in. Both sides had raised
the pin of `sill`. The gate of `v2.23.0` counted 18 lines and asked for another
review
([run 52111258017](https://github.com/akira-toriyama/wand/actions/runs/52111258017),
first attempt). 10 of the 18 are in files that only the pull request changed
after the review, and 8 are the pin's. `main` had made 7 of those 8 changes
too. The eighth is the new `originHash` of `Package.resolved`: it gave way to
the one of `main` in the merge, so the head lacks a line that the review saw.
In a local run `b1328b3` counts 12. It leaves out 6 lines, and counts the hunk
of `originHash` in full. So wand#293 needs that review with this rule too.

**Fired at GitHub**, in three pull requests in `glyph-livefire`, closed without
merging. Each had a base branch of its own, and raised four pins in a file:
8 lines, with 32 others. After the label the base branch raised the same pins,
and was merged in. The threshold was the default 10.

| Gate | Pushed with the merge | Job log |
|---|---|---|
| `v2`, at `v2.23.0` ([#323](https://github.com/akira-toriyama/glyph-livefire/pull/323)) | 10 lines | [52208793530](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52208793530): `FAIL re-review — 18 lines changed since` |
| `b1328b3` ([#325](https://github.com/akira-toriyama/glyph-livefire/pull/325)) | 10 lines | [52208793418](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52208793418): `leaves out 8 reviewed lines`, `PASS reviewed — …, and 10 lines changed since` |
| `b1328b3` (#325) | One more line, in a second push | [52208877240](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52208877240): `FAIL re-review — 11 lines changed since` |
| `b1328b3` ([#324](https://github.com/akira-toriyama/glyph-livefire/pull/324)) | The four pins taken back | [52208817465](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52208817465): `FAIL re-review — 16 lines changed since` |

**Beside the script before it**, in local runs with git 2.54.0:

- **623 pairs of a commit and a later commit of one pull request, with a merge
  base that moved between them.** They come from 115 pull requests that 19
  repositories of the fleet merged into `main` since 2026-12-10, at most 8 pairs
  from each. The count differs on 12 pairs, and is lower on each, by 1 to 6
  lines.
- **2,000 random pull requests whose base branch was merged in after the
  review**, built by a script that was not kept. It gave each line of a file a
  number, so it knew which lines the pull request had changed since the review.
  Something is left out on 952 of them. At a threshold of 10 the verdict changes
  on 256, each time from `re-review` to `reviewed`. On 255 of those at most 10
  lines had changed. On the last one 12 had, and the gate counts 9: the head
  holds three reviewed lines twice, and a line that reads like a reviewed one of
  its file counts as reviewed ([Limits](#limits)).

**Two shapes that `b1328b3` passes and `b29f98c` fails.** In each, the merge
into the base branch does what the review did not see: it adds lines that the
base branch deleted, or keeps lines that the pull request took out. The table
test holds both.

| Pull request | `b1328b3` counts | `b29f98c` counts |
|---|---|---|
| It moves three functions to another file, and the base branch deletes them. `git merge` prints no conflict, and the head puts back the 12 lines that the base branch deleted | 0 | 12, and at GitHub too ([#326](https://github.com/akira-toriyama/glyph-livefire/pull/326), [52212177682](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52212177682)) |
| It takes 20 lines of the base branch out. After the review the branch is built again on the commit before those lines, so a merge keeps them. Another branch holds the reviewed commit, so the checkout has it | 0 | 20 |

`b29f98c` was also run on these:

- **The pins at GitHub**
  ([#327](https://github.com/akira-toriyama/glyph-livefire/pull/327)): `PASS`
  with 10 lines pushed beside the merge
  ([52212149060](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52212149060)),
  and `FAIL` with one more
  ([52212207882](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52212207882)).
- **405 pairs of commits** from 125 merged pull requests of 21 repositories,
  chosen as above, at most 4 pairs from each. The count is lower than that of
  `e2beca3` on 7 pairs and higher on none, and the verdict is the same on all.
- **863 pairs of commits** from 206 pull requests of 22 repositories, merged into
  any branch since 2026-12-10, at most 6 pairs from each. The count is lower than
  that of `e2beca3` on 34 pairs and higher on none. The verdict changes on one,
  in [furrow#649](https://github.com/akira-toriyama/furrow/pull/649): the base
  branch had squash-merged its first commit and was merged in. The two commits
  hold the same tree, and the count is 0, where that of `e2beca3` is 606.
- **136 random pull requests** that also move blocks of lines between files, in
  which no two lines read the same. The count is never below the number of lines
  that had changed. On the first 93 of them the count of `b1328b3` is below it
  5 times, and passes two pull requests with 28 and 31 changed lines.

**Five broader rules were not taken**, because each passes a pull request that
the gate fails. Each row is a rule, a pull request that it passes at the
default threshold of 10, and the lines that the gate and the rule count there.
"The merged tree" is what `git merge-tree` makes of the reviewed commit and the
head's merge base, and the rule compares the head with it. Measured in local
runs with git 2.54.0, on branches built by hand: the rules on 2026-12-24, and
the gate on 2026-12-28 on branches of the same shapes. The pull requests of the
first, third and last rows also add a file, which keeps them over the threshold
after the merge.

| Rule | Pull request that it passes | Gate counts | Rule counts |
|---|---|---|---|
| Drop each reviewed line that `git diff` of the two merge bases also prints | The pull request and the base branch each take 3 functions out of one file. After the merge the pull request puts its own back: 12 lines, and 6 of them (`}` and blank lines) read the same as lines that the base branch took out | 12 | 6 |
| The merged tree, when git exits 0 | The pull request renames a file and cuts 6 lines. The base branch rewrites the file under its old name, and adds it under the new name as the pull request has it. git prints `CONFLICT (rename involved in collision)`, exits 0, and leaves conflict markers in the file | 75 | 4 |
| The same, when git prints no `CONFLICT` line either | The pull request copies `f.txt` to `g.txt` and adds 12 lines to `f.txt`. The base branch renames `f.txt` to `g.txt`. `git merge` drops the 12 lines and prints no conflict | 12 | 0 |
| The same, when the merge with the two sides swapped gives the same tree too | The pull request deletes `b.txt`, and renames `a.txt`, which differs from it by 4 of 40 lines, to `c.txt` with 2 lines changed. The base branch adds 11 lines to `b.txt`. `git merge` puts them in `c.txt`, where the review did not see them | 22 | 0 |
| The same, merged without rename detection (`-X no-renames`) | The pull request deletes a file of 40 lines, and the base branch renames it. `git merge` stops at `CONFLICT (rename/delete)`, and the author keeps the renamed file, so the 40 lines that the review saw deleted are back | 40 | 0 |

The scripts of the second, third and fourth rows are `74370b9`, `d750c56` and
`78f6fba` of [.github#391](https://github.com/akira-toriyama/.github/pull/391),
closed without merging. `git fetch origin refs/pull/391/head` gets them, and
the table test there holds the pull requests of the first three rows. The
script of the last row is `78f6fba` with the option added. The gate's own table
test holds the first, the third and the last row.

## A base branch that changes after a review

All of this section was measured on 2026-12-27 in `glyph-livefire`, in pull
requests that were closed without merging. The branches are named
`wo/t-05e1-<name>`, and the tables give the name alone.

**What GitHub sends.** A workflow on the pull requests printed each `edited`
event:

- `gh pr edit --base` sent one, and its `changes.base.ref.from` named the
  branch that the base had been
  ([#285](https://github.com/akira-toriyama/glyph-livefire/pull/285)).
  It started one run of a caller that lists all six activity types
  ([#289](https://github.com/akira-toriyama/glyph-livefire/pull/289)).
- A new title sent one that holds `changes.title` and no `changes.base`.
- GitHub changes the base branch itself when the pull request of the base
  branch is merged and the repository deletes merged branches
  (`delete_branch_on_merge`). That event came 8 seconds after the merge,
  with `changes.base` as well, and the checkout of its run had no branch of
  the old base
  ([#287](https://github.com/akira-toriyama/glyph-livefire/pull/287)).
- `gh pr merge --delete-branch` (gh 2.96.0) deletes the branch itself.
  GitHub then changed the base branch of the pull request on top and closed
  it in the same second, and no run started
  ([#292](https://github.com/akira-toriyama/glyph-livefire/pull/292)).

[GitHub's page on webhook payloads](https://docs.github.com/en/webhooks/webhook-events-and-payloads?actionType=edited#pull_request)
says that `edited` covers the title, the body and the base branch. It does
not list the fields of `changes`.

**The gate before it recorded the base branch.** The script of `v2.21.1`,
with a caller that lists `edited`. The base branch of each pull request held
88 lines more than `main`.

| Case | Run | Job log |
|---|---|---|
| [#285](https://github.com/akira-toriyama/glyph-livefire/pull/285): 2 lines | [52031115205](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52031115205) | `PASS small — 2 changed lines` |
| `gh pr edit --base main` on it | [52031340971](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52031340971) | `FAIL review-needed — 90 changed lines` |
| A new title on it | [52031575957](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52031575957) | `FAIL review-needed — 90 changed lines` |
| [#286](https://github.com/akira-toriyama/glyph-livefire/pull/286): 15 lines, with the label | [52031701087](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52031701087) | `PASS reviewed — reviewed at 828b236, and 0 lines changed since` |
| `gh pr edit --base main` on it | [52031930944](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52031930944) | `103 changed lines`, then `PASS reviewed — reviewed at 828b236, and 0 lines changed since` |
| A new title on it | [52032123167](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52032123167) | the same two lines |
| [#287](https://github.com/akira-toriyama/glyph-livefire/pull/287): 15 lines, with the label | [52032207162](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52032207162) | `PASS reviewed — reviewed at cf4ed79, and 0 lines changed since` |
| Its base branch is squash-merged, and GitHub deletes the branch | [52032321063](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52032321063) | `103 changed lines`, then `PASS reviewed — reviewed at cf4ed79, and 0 lines changed since` |

So the caller alone fails a pull request without the label, and passes one
that has it.

**The gate that records it.** Stage 2 of the
[fleet-change policy](fleet-change-policy.md). The caller was
`fleet/review-gate.yml` with the gate pinned to `2717fbc` of
[.github#397](https://github.com/akira-toriyama/.github/pull/397). `parent2`
held 52 lines more than `root2`, `parent3` 6 more than `parent2`, and
`parent4` 40 more than `root2`.

| Case | Run | Job log |
|---|---|---|
| [#289](https://github.com/akira-toriyama/glyph-livefire/pull/289): 2 lines into `parent2` | [52040057006](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040057006) | `PASS small — 2 changed lines` |
| A new title | [52040285384](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040285384) | `PASS small — 2 changed lines` |
| `gh pr edit --base` to `root2` | [52040397482](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040397482) | `FAIL review-needed — 54 changed lines` |
| A new title | [52040491842](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040491842) | `FAIL review-needed — 54 changed lines` |
| [#290](https://github.com/akira-toriyama/glyph-livefire/pull/290): 15 lines into `parent2`, and the label | [52040287714](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040287714) | `PASS reviewed — reviewed at 53786cc, and 0 lines changed since` |
| A new title | [52040401624](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040401624) | `PASS reviewed — reviewed at 53786cc, and 0 lines changed since` |
| `gh pr edit --base` to `root2` | [52040494780](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040494780) | `FAIL re-review — 52 lines changed since the review at 53786cc, with the base branch changed from wo/t-05e1-parent2 to wo/t-05e1-root2` |
| A new title | [52040610219](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040610219) | `FAIL review-needed — 67 changed lines` |
| [#291](https://github.com/akira-toriyama/glyph-livefire/pull/291): 15 lines into `parent3`, and the label | [52040613732](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040613732) | `PASS reviewed — reviewed at 7eaf156, and 0 lines changed since` |
| `gh pr edit --base` to `parent2` | [52040878120](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040878120) | `PASS reviewed — reviewed at 7eaf156, and 6 lines changed since, with the base branch changed from wo/t-05e1-parent3 to wo/t-05e1-parent2` |
| A push of 5 lines | [52040961823](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040961823) | `FAIL re-review — 11 lines changed since the review at 7eaf156, with the base branch changed` |
| [#294](https://github.com/akira-toriyama/glyph-livefire/pull/294): 15 lines into `parent4`, and the label | [52041723698](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041723698) | `PASS reviewed — reviewed at 49612d4, and 0 lines changed since` |
| `parent4` is squash-merged into `root2`, and GitHub deletes it | [52041835104](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041835104) | `FAIL re-review — 40 lines changed since the review at 49612d4, with the base branch changed from wo/t-05e1-parent4 to wo/t-05e1-root2` |
| `root2` merged into the pull request | [52041929364](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041929364) | `FAIL review-needed — 15 changed lines` |
| [#292](https://github.com/akira-toriyama/glyph-livefire/pull/292): 15 lines into `parent2`, and the label | [52040617434](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52040617434) | `PASS reviewed — reviewed at 99fe1cc, and 0 lines changed since` |
| `parent2` is squash-merged with `--delete-branch`; the pull request is closed, then reopened | [52041285640](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041285640) | `FAIL re-review — 52 lines changed since the review at 99fe1cc, with the base branch changed from wo/t-05e1-parent2 to wo/t-05e1-root2` |
| `root2` merged into the pull request | [52041553152](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041553152), first attempt | `FAIL review-needed — 15 changed lines` |
| The label added again | [52041720283](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52041720283) | `PASS reviewed — reviewed at 10dae98, and 0 lines changed since` |
| [#286](https://github.com/akira-toriyama/glyph-livefire/pull/286), whose record holds the commit alone: a push of 2 lines | [52042042665](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52042042665) | `105 changed lines`, then `PASS reviewed — reviewed at 828b236, and 2 lines changed since` |
| `gh pr edit --base` from `main` to another branch | [52042424014](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52042424014) | `FAIL re-review — 105 lines changed since the review at 828b236, with the base branch changed from main to wo/t-05e1-root` |

- **The record.** After the label, the first line of the comment on #290 was
  `<!-- review-gate reviewed-at=53786cc… base=wo/t-05e1-parent2
  merge-base=280a7e7… -->`, with both commits in full. The run that passed
  the 6 lines of #291 left the record as it was.
- **The label.** Each `FAIL re-review` run took the label off. The comment
  on #290 names both branches, and says to merge the new base branch first.
- **A pull request that GitHub closed.** The event that changed the base
  branch of #292 started no run. The event of the `reopened` run names no
  earlier base branch, and the run counted the 52 lines from the record.
- **A record that holds the commit alone.** The script of `v2.21.1` wrote
  the record of #286 while its base branch held 88 lines more than `main`,
  and the base branch became `main` before the gate recorded base branches.
  The gate reads that review as one against `main`, so it does not count
  the 88 lines, and the push passed. At the next change of the base branch,
  all 105 lines counted.

**The caller that fleet-sync writes.** Stage 3. fleet-sync wrote the caller
into `glyph-livefire` from the branch of .github#397, with `only-repo` and
the dry run off
([run 52042570328](https://github.com/akira-toriyama/.github/actions/runs/52042570328)):
one push (`fd223fb`), read-back `17 ok, 0 stale`, and the blob on `main` is
that of `fleet/review-gate.yml` (`278eb4f`). `v2` was at `v2.21.1`. On
[#295](https://github.com/akira-toriyama/glyph-livefire/pull/295),
2 lines into a branch that held 40 lines more than `main` passed as `small`
([52042715751](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52042715751)).
`gh pr edit --base main` then failed them with
`FAIL review-needed — 42 changed lines`
([52042788776](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52042788776)),
and a new title got the same line
([52042880050](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52042880050)).

**Beside the script before it.** A local run with git 2.54.0 built 1,725
random pull requests whose base branch stays `main`: commits up to a review,
then commits on `main`, merges of `main`, and more commits. Each was judged
four times: at a push and at an `edited` event with the label and its
record, at a push without the label, and at a push with the label and no
record. That is 6,900 runs of the script of `9c9ac4c`, each beside two runs
of this one, with the record in the old form and in the new one. No exit
code, log line or API call differs, and no comment below the record's line.
On 543 of the pull requests the merge base had moved since the review, and
on 79 `main` had taken in commits of the pull request. A variant that always
measures from the recorded merge base differs on 4 of 236 runs.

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
  is in the pull request's diff at both commits. So does a line that reads like
  one that the review saw added to the file: the gate compares the text of the
  lines, and not their place.
- A file that the pull request adds, and that is renamed after the review,
  counts in full under both names, with rename pairing and without it: the base
  has no file to pair it with. So does a pull request in which one file is
  renamed after the review and another stops being paired as a rename, because
  the smaller count is taken over the whole pull request and not per file. The
  gate then asks for a review that was not needed.
- A file that is deleted at one of the two commits and empty at the other
  counts as unchanged since the review: no line differs, and
  `git diff <reviewed> <head>` prints none. Measured on 2026-12-24 with a file
  of 40 lines, both ways round: the gate counts 0.
- A change that the base branch makes too is left out only as a whole hunk, and
  only from the count without rename pairing
  ([why](#a-change-that-the-base-branch-makes-too)). In these cases it counts
  as changed since the review, and the gate then asks for a review that was not
  needed. The two that name a file of 40 lines were measured on 2026-12-28:
  - The two sides differ in one line of the hunk, or one of them changes a line
    next to it. The hunk counts in full.
  - Both take a line out, and the head or the base branch puts in one that reads
    the same at another place, such as a `}`. That line counts.
  - The pull request also renames a file after the review. The count without
    pairing then holds that file in full under both names, and the smaller count
    can be the one that leaves nothing out.
  - Both rename a file, and the pull request changes it too. At the head the
    pull request's diff holds the file as changed at the new path, which
    [contradicts the rename](#a-rename-that-the-other-commit-contradicts) that
    the review saw. With a file of 40 lines and one added line the gate counts
    80, where `git diff <reviewed> <head>` is 0.
  - The base branch renames the file to another name, and the merge keeps the
    pull request's name. At the head the file is renamed from the base's name.
    With a file of 40 lines the gate counts 80, where
    `git diff <reviewed> <head>` is 0.
- A pull request whose base branch is squash-merged and deleted asks for
  the review again. GitHub gives it the next base branch, and the squashed
  lines are in its diff until that branch is merged into it. That failure
  takes the label off, so the label has to be added again after that merge,
  even when the merge leaves the diff that the review saw
  ([measured](#a-base-branch-that-changes-after-a-review)).
- A review that was recorded without its base branch counts for nothing once
  the base branch changes: every line of the pull request then counts as
  changed since. The gate wrote such records until it began to record the
  base branch, and the header of the script holds the rule. A base branch
  that changed before that is not seen: the review reads as one against the
  base branch as it is
  ([measured](#a-base-branch-that-changes-after-a-review)).
- A base branch that is rewritten under its own name starts no run, and a
  later run does not count the lines that the rewrite moved into the pull
  request's diff. Measured on 2026-12-27 in a local run: the review saw 30
  lines on a base branch of 40, the base branch then dropped its 40 lines, and
  the gate printed `70 changed lines` and `0 lines changed since`.
- A label that is put on about a second after a push can stay red. GitHub
  started no run for the label in 3 of 5 such shots, and the cause is not
  known. The push's run then fails as `no-record` until the label is taken off
  and added again. In the other 2 shots the label's event named the commit
  before the push, so the pushed lines counted as changed since the review
  ([measured](#events-that-arrive-together)).
- The order in which two waiting runs start cannot be chosen at GitHub. No
  shot shows the label's run re-running a push's run on a head that the
  label's event does not name: in both shots where the event named the commit
  before the push, the label's run went first. The table test pins the other
  order.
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
