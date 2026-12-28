# Recommended repo settings (fleet-wide)

`fleet-sync` distributes *files*; these are *repo settings*, so they go through
[`scripts/apply-repo-settings.sh`](../scripts/apply-repo-settings.sh) instead. The
safe baseline is reconciled by machine — [`repo-settings-sync.yml`](../.github/workflows/repo-settings-sync.yml),
daily and on push, in the fleet-sync shape — and the opt-ins are run by hand. The
recipe is the one proven on `.github` (t-s7me) and rolled out fleet-wide (t-tvzh).

## What it sets

**Which repositories a setting reaches is in [`repos.toml`](../repos.toml).** The
script holds no list of repositories. The table of a repository there says what it
is left out of, with the reason, and which opt-ins it takes. The header of the file
explains each key.

Safe baseline (always, idempotent):

| Setting | API |
|---|---|
| auto-delete head branch on merge | `PATCH /repos/{R}` `delete_branch_on_merge=true` |
| allow auto-merge (public repos) | `PATCH /repos/{R}` `allow_auto_merge=true` |
| required status checks not `strict` (public repos whose `main` is protected with required checks) | `PATCH /repos/{R}/branches/main/protection/required_status_checks` `{"strict":false}` |
| Private Vulnerability Reporting (public repos) | `PUT /repos/{R}/private-vulnerability-reporting` |
| Code scanning default setup — CodeQL `actions` (public repos) | `PATCH /repos/{R}/code-scanning/default-setup` `state=configured` `languages=[actions]` |
| Dependabot alerts | `PUT /repos/{R}/vulnerability-alerts` |
| Dependabot security updates | `PUT /repos/{R}/automated-security-fixes` |

**The baseline of code scanning is `actions` alone.** That is the no-build CodeQL
analysis that machine-detects the script-injection / over-broad-`permissions:`
patterns we otherwise audit by hand — highest value on the hub's ~1,000 lines of
YAML-embedded bash. The script always names the languages in its PATCH, because
without them GitHub takes **every** language it detects. Every other language is an
answer in `repos.toml` ([CodeQL's languages](#codeqls-languages)). The GET returns the
detectable languages even when `not-configured`, so the step guards on it: repos
with no workflow (`actions` not detected) are skipped, an already-`actions` config
is a no-op, a repo configured for *other* languages gets `actions` **added**
(union, never clobbered), and a GET that fails is `unreadable:` (see the contract
below) rather than a false "no actions". Because the PATCH kicks off an async
validation run, it is the one write the script does not read back in the same run
(`applied:`, counted as `async=` in the summary, not `landed:`); re-running
back-to-back while that validation is still pending can make the PATCH itself
fail (a `::FAILED::` line), and the next run reconciles it. A repo that shows up
as `async=1` every day is one whose validation keeps failing — look at it.

**Auto-merge and `strict` are there for
[`fleet-automerge`](../.github/workflows/fleet-automerge.yml)** (t-5t1h). It arms
`gh pr merge --auto` on the bot pulls below a major and lets the repo's required
checks decide; a repo with `allow_auto_merge` off is skipped there whole, and
under `required_status_checks.strict` an armed pull that is BEHIND `main` stays
open for good (measured on glyph-livefire #99: 150 s past green, no merge; the fleet's
first apply run left facet#478 and wand#231 waiting exactly so). The hub's own
reference protection — the fresh-PUT template of `WITH_PROTECTION` — has always
been `strict:false`; six repos (chord dotfiles facet perch swift-toml-edit wand)
carried `true` by hand. The PATCH carries `strict` **alone**: measured on
glyph-livefire, that leaves the checks (with their `app_id`) and every other
protection field exactly as they were. Both settings are public-only: on this plan a private repo
answers 403 ("Upgrade to GitHub Pro") to every protection endpoint, so auto-merge
can never arm there and there is nothing to level (`n/a:` lines, never drift).
`strict=false` is the one baseline setting that loosens rather than tightens — the
pull still needs every required check green; what it no longer needs is a re-run
against the newest `main`, and the bot pulls rebase themselves (glyph-pin-rewrite
nightly, dependabot on its own).

**Contract for every setting, in both modes** (pinned by
[`tests/apply-repo-settings.test.sh`](../tests/apply-repo-settings.test.sh)):

- A state the script could not *read* is neither compliant nor drifted. It is
  reported as `unreadable:`, never written to, and fails the run — in dry-run and
  in `APPLY=1` alike. Before this, every failed GET read as drift: on 2026-09-24
  a rate-limited token produced 37 repos × 2 false `would:` lines, and an apply
  would have PUT/PATCHed every one of them (t-4ghh). For branch protection the
  same rule means only a 404 is "unprotected"; a fresh PUT over protection the
  run merely failed to read would reset force-push / reviews / strict. A failed
  GET is retried once first, unless the error is a 404 (an answer) or a rate
  limit (not transient at this timescale).
- `landed:` is a read-back: the setting was re-fetched after the write and holds.
  A 2xx whose read-back does not show the change is a `::FAILED::` mutation and a
  non-zero exit — the same honesty fleet-sync applies to files. A read-back that
  itself cannot read is `unreadable:` (the write was sent; nothing is known).
- A repo whose table lacks an answer it must hold gets the safe baseline, keeps the
  setting in question as it is, and turns the run red
  ([The two questions](#the-two-questions-that-a-repo-must-answer)).
- A repo without a table in `repos.toml` is neither read nor written. The run
  prints `no-table:` for it, counts it in `unlisted=`, does the other repos, and
  exits non-zero with the table to add in its log. A table without a repo is a
  non-zero exit too. A `repos.toml` with an error of its own, such as an exclusion
  without a reason, stops the run before the first repo.
- `ONLY=` that reaches no repo is a non-zero exit, not a clean canary over zero
  repos.

Opt-in (need per-repo judgement, hence flags):

- `WITH_TOKEN_FLIP=1` — default workflow `GITHUB_TOKEN` → read-only + no PR approvals.
  Only safe where every write-needing job declares its own `permissions:` block.
  `akira-toriyama` and `dotfiles` (the only write-default repos) were audited and
  cleared. A repo to hold back carries `skip-token-flip`.
- `WITH_PROTECTION=1` — make `lint / lint` a required check (admin bypass:
  `enforce_admins:false`), **plus `build`, `bite / bite` and
  `swift-latest / swift-latest` where a push put a check-run of that name on
  the default branch HEAD** (t-jvdr, t-a3s1, t-dmjp). The probe is
  ground truth, not file inference: a required context that no run produces
  wedges every PR invisibly (the t-c51t shape), so the script requires only what
  the repo demonstrably runs — the swift family's hand-added `build` and the
  go-bite / swift-bite callers' hand-added `bite / bite` are now distributed,
  and a new repo gets each on the first run after it first lands on main. A
  check-run from a workflow run that was dispatched by hand or started by a
  schedule does not count, because no pull request gets it. The `build` on the
  HEAD of `glyph-livefire` is one: it is a job of `e2e-v2.yml`, which only a
  dispatch starts, and the last three pull requests there have no `build`
  (measured 2026-12-27, t-800x). A
  transient probe failure warns and requires `lint` alone that run (never a
  silent "no build"); the next run heals. **`review-gate / gate` and
  `repo-policy / repo-policy` are each required where the default branch
  carries the caller that [`fleet/review-gate.yml`](../fleet/review-gate.yml)
  or [`fleet/repo-policy.yml`](../fleet/repo-policy.yml) distributes.** The two
  checks run on pull requests alone, so no check-run on HEAD can show them, and
  the caller files are read instead. A pull request whose last event is older
  than a caller has no run of its check, and waits on the required check until
  a push starts one. Private
  repos are `n/a:` (this plan
  answers 403 to every protection endpoint there). Protection the run cannot read
  (anything but a 404) is `unreadable:` and never overwritten. Already-protected repos are
  **PATCH**ed (only the
  status-check contexts change, preserving `strict`/force-push/reviews); unprotected
  repos get a fresh **PUT** matching the `.github` template. Contexts whose *ruleset*
  already requires them (e.g. `canon`) are skipped, and so is every repo that
  carries `skip-protection`
  ([Where the review gate and repo-policy are required](#where-the-review-gate-and-repo-policy-are-required)).
  A repo counts as having a caller when its `.github/workflows/commit-lint.yml`
  carries the `uses:` line that [`fleet/commit-lint.yml`](../fleet/commit-lint.yml)
  distributes — read from that file at run time, not restated in the script. When
  the script cannot read one of a repo's three caller files (any
  failure but a 404, which means that the repo has no such file), the caller is
  `unreadable:` and the run leaves that repo's protection as it is. The same
  holds for the rules that rulesets put on the repo's `main`: read as "no
  ruleset", a failed read would get a repo with a ruleset a second, classic
  protection. If the `uses:` line
  matches **zero** repos the run now fails loudly instead of reporting a clean
  sweep: between #82 and this change the detector still named the hub's own retired
  reusable, so every repo printed `skip(protection)` and nothing was ever applied.
  [`tests/apply-repo-settings.test.sh`](../tests/apply-repo-settings.test.sh) seeds
  its fixture from the canonical, so the next repoint cannot disarm it again.
  In two public repositories whose `main` is protected, the review gate and
  `repo-policy` are added by hand, with a PATCH of `required_status_checks`
  that keeps the contexts already required. The hub has no fleet commit-lint
  caller, so the script skips it (`skip(protection)`). `dotfiles` requires
  `ci-gate` in place of `lint / lint`, which the script would add, so it carries
  `skip-protection`.
- `WITH_IMMUTABLE=1` — enable immutable releases on the repos that carry
  `immutable-releases`. `release.yml` was hardened for it — see below.
- `WITH_CODEQL=1` — make the CodeQL languages of each public repo the ones that its
  answers give ([CodeQL's languages](#codeqls-languages)). It adds and takes out
  languages. It never takes out `actions`, nor a language without an answer. If the
  default query suite is noisy on a repo, narrow it there (`query_suite=extended`/filters)
  — a per-repo follow-up, not baked in here.

### The two questions that a repo must answer

CodeQL's languages and immutable releases are decided repo by repo, so the script asks
each repo that could have them. The answer is in its table in `repos.toml`:

| The repo that must answer | Yes | No |
|---|---|---|
| a public one, for each CodeQL language that it has code in | `codeql = ["<language>"]` | `skip-codeql = { <language> = "<reason>" }` |
| a public one whose `.github/workflows/release.yml` calls glyph's release reusable | `immutable-releases = true` | `skip-immutable-releases = "<reason>"` |

The script asks on every run, the daily one included. Four results turn a run red:

- `undecided:` — an answer is missing. The line says what to write.
- `misplaced:` — the answer is yes, and the repo cannot have the setting. For CodeQL it
  is private or has no workflow, and for immutable releases it is private or its
  `release.yml` does not call the reusable. The setting is not switched on.
- `mismatched:` — CodeQL runs a language whose answer is no, or does not run one whose
  answer is yes. The next section says what to do.
- `unreadable:` — the run could not read what it needs to ask or to compare.

A no is allowed before the repo has the code or the file. So write a no before the
pull request that adds it, and no run is red in between. Where the answer is to be yes,
the reason of that no is `not yet`, and the yes replaces it after the pull request is
merged.

The daily run does not check that a repo with `immutable-releases` has the setting. A
dry run by hand with `WITH_IMMUTABLE=1` does.

### CodeQL's languages

What the code is for decides the answer (the user's decision of 2026-12-28):

| The code | The answer |
|---|---|
| a tool or an app that people or CI run, or firmware | yes |
| a Homebrew cask or formula, in a template too | yes |
| a live-fire harness, a worked example, any other code of a template, a test fixture | no |
| `swift` in any repo | no, unless the repo's own table switches it on. The `[fleet]` table of `repos.toml` holds the reason |
| a language whose first analysis fails | no, with the run that failed |

**GitHub adds a language to the default setup by itself** when the code of a repo comes
to include it, and goes back to the languages of before when the analysis then fails
([docs](https://docs.github.com/en/code-security/concepts/code-scanning/setup-types)).
Its run is named `CodeQL`, and its actor is `github-advanced-security[bot]`. Three such
runs:

| Run | What the push brought | Result |
|---|---|---|
| `go-template` 52199325724 (2026-12-28) | the first `go.mod` and Go code | `go` is in, 99 seconds after the push |
| `swift-template` 52200865014 (2026-12-28) | an empty app in Swift, with a Ruby formula | `swift` and `ruby` are in. The `swift` job took 16 min 34 s on macOS |
| `.github` 30373770624 (2026-07-28) | the Swift files of `swift-bite` and a C header | both analyses failed, and the setup kept `actions` and `go` |

GitHub has not put back a language that was taken out:

- `glyph-livefire` got `go` and lost it again on 2026-12-28, and the next ordinary push
  left the setup at `actions`. A later push brought enough Ruby for GitHub to count it.
  38 minutes after that push GitHub added `ruby` (run 52210963671), and not `go`.
- `zmk-vfx-beacon` lost `swift` on 2026-12-24. It was still out on 2026-12-28, after 27
  pushes to `main`.
- When GitHub added `ruby` to `chord`, `facet`, `glance` and `halo` on 2026-12-23, it did
  not add `swift`, which was in their code and not in their setup.

So the daily run compares the answers with the setup in both directions, and changes no
language. When it is red for a repo:

- `undecided:` names the languages. Look at the files, because the name of a language does
  not say what its code is for, and write each language in `codeql` or in `skip-codeql`.
  If the last file of the language is gone, write nothing: GitHub counts it for a while.
  `glyph-livefire` still had its Ruby 55 minutes after the push that deleted it, and no
  longer after 60 minutes.
- `mismatched:` — if the answer is right, make the setup follow it:
  `APPLY=1 WITH_CODEQL=1 ONLY=<repo> ./scripts/apply-repo-settings.sh`. GitHub analyzes
  an added language before it changes the setup, so the difference stays for some minutes:
  100 seconds for the `go` of `glyph-livefire`. If the setup is right, change the answer.

The GET of the setup has two more names for `javascript-typescript`: GitHub's
[schema](https://github.com/github/rest-api-description) (read 2026-12-28) lets it answer
`javascript` and `typescript` too, and the PATCH takes neither. The script reads the three
as one language, and `repos.toml` takes only `javascript-typescript`.

Which languages a repo has code in comes from `GET /repos/{R}/languages`. GitHub does not
document what it goes by itself. The two can differ: `wand` and `homebrew-tap` have Ruby
code, and GitHub has not added `ruby` there.

What a language costs is a job on every pull request, on `ubuntu-latest` except for
`swift`. The mean over the last 10 to 12 successful runs on pull requests, for each repo
(2026-12-28):

| Language | Seconds | Repos measured |
|---|---|---|
| `actions` | 33 to 40 | 12 repos |
| `ruby` | 38 to 39 | `chord`, `facet`, `glance`, `halo`, `perch` |
| `python` | 38 to 42 | `capsule`, `zmk-vfx-beacon`, `zmk-vfx-lantern` |
| `c-cpp` | 50 | `zmk-vfx-lantern` |
| `go` | 66 to 90 | `furrow`, `glyph`, `quern` |

CodeQL's `go` detects code patterns — SQL injection, path traversal, tampering — that
`govulncheck` (reachable known-CVEs) does not, so the two are **complementary**.

## Usage

```sh
./scripts/apply-repo-settings.sh                      # DRY RUN (report only: exit 0 on drift, non-zero on anything unreadable)
APPLY=1 ./scripts/apply-repo-settings.sh              # apply the safe baseline (what the workflow does)
APPLY=1 WITH_TOKEN_FLIP=1 ./scripts/apply-repo-settings.sh
APPLY=1 WITH_PROTECTION=1 ./scripts/apply-repo-settings.sh
APPLY=1 WITH_CODEQL=1 ./scripts/apply-repo-settings.sh
ONLY=facet APPLY=1 ./scripts/apply-repo-settings.sh   # one repo (the canary)
```

The repo list is fetched at run time. A new repo gets its settings once it has a
table in `repos.toml`, and until then every run is red.

## Reconcile (scheduled, and on push)

[`repo-settings-sync.yml`](../.github/workflows/repo-settings-sync.yml) runs the
script with `APPLY=1` every day (07:15Z) and on every push to `main` that touches
the script, `fleet-repos.sh`, `repos.toml` or the workflow — the fleet-sync shape:
merging the change *is* the deploy, a dispatch defaults to dry-run, and
`-f only-repo=<repo>` is the canary.
It passes no `WITH_*` flag, so the opt-ins stay a hand-run with per-repo
judgement. A new repo is level once the run that the push of its table starts has
finished. The cron's time is the earliest GitHub may start the daily run, not
when it does, so no interval is promised; to level a drifted repo at once, dispatch
the workflow with `-f only-repo=<repo> -f dry-run=false`.

It landed in two steps, because GitHub registers a workflow for dispatch from the
default branch alone (measured 2026-09-25): #240 put the file on `main` with
`workflow_dispatch` only; the canary ran from there on `glyph-livefire`, both halves
(the dry run wrote nothing; the apply landed three settings and read each back —
runs 36090265429 and 36090367335, the first write `FLEET_SYNC_PAT` ever made
from Actions); then `schedule` and `push` were enabled.

Why the machine applies. The script only ever ran by hand, and every repo
created after the last hand-run was born with the baseline OFF: on 2026-07-26,
10 of 35 repos had Dependabot alerts disabled, 6 of them with real dependency
manifests (t-qsea). t-qsea added a daily dry-run *audit* that went red on drift
and left the apply to a human. That audit was red on 22 of the 29 days to
2026-09-24 — four repos (glyph-monorepo-livefire, furrow-usage-example and
two private ones) were born drifted after the one hand-run in that window and
stayed so for up to three weeks (t-4ghh). A red that waits for a human is not acted on
in this fleet. The blast radius of a bad run is the seven baseline settings, each
idempotent — six are "on" toggles, and `strict=false` loosens one knob on a `main`
whose required checks still gate the merge (above); rollback is a revert of the
workflow.

Canary before merging a change to the script, `fleet-repos.sh` or the workflow,
from the branch, both halves — knock a baseline setting off on `glyph-livefire` by hand (the fleet
is level, so nothing else exercises the write path; the two merge-flow settings
are the cheap ones to knock off), then:

```sh
gh api -X PATCH repos/akira-toriyama/glyph-livefire -F allow_auto_merge=false
gh api -X PATCH repos/akira-toriyama/glyph-livefire/branches/main/protection/required_status_checks --input - <<<'{"strict":true}'
gh workflow run repo-settings-sync.yml --ref <branch> -f dry-run=true  -f only-repo=glyph-livefire   # expect would:, nothing applied
gh workflow run repo-settings-sync.yml --ref <branch> -f dry-run=false -f only-repo=glyph-livefire   # expect landed:
```

and read the setting back with `gh api` before believing the log.

## Where the review gate and repo-policy are required

24 public repositories require both `review-gate / gate`, the check of the
[review gate](review-gate.md), and `repo-policy / repo-policy`, the check of
[`repo-policy.yml`](../.github/workflows/repo-policy.yml). The user decided
which ones: on 2026-12-20 for the gate, and on 2026-12-21 for `repo-policy`,
which is required wherever `main` already had required checks. The table lists
every public repository that carries the two callers, by the setting that
requires the checks there.

| Repositories | The setting that requires the two checks | What adds a check to it |
|---|---|---|
| `capsule`, `chord`, `cifail`, `facet`, `furrow`, `glance`, `glossary-site`, `glyph`, `glyph-livefire`, `halo`, `homebrew-tap`, `pare`, `perch`, `prq`, `quern`, `ridge`, `sill`, `swift-toml-edit`, `wand` | `required_status_checks` of classic branch protection | `APPLY=1 WITH_PROTECTION=1` |
| `.github`, `dotfiles` | The same | The PATCH by hand that the opt-in list above describes |
| `canon`, `zmk-vfx-beacon`, `zmk-vfx-lantern` | The repository ruleset `main protection` | A PUT of the ruleset by hand: the script reads a ruleset and never writes one |
| `go-template`, `swift-template` | None: `main` is unprotected until their CI jobs are there (t-q6wr, t-8bvs) | `APPLY=1 WITH_PROTECTION=1` |
| `akira-toriyama`, `furrow-usage-example`, `glyph-monorepo-livefire` | None: the two checks run there, and a merge can pass them while they are red | Nothing: left out by the decision of 2026-12-20 |

The three repositories in the last row have `skip-protection` in
[`repos.toml`](../repos.toml). They carry the callers, so without that key a run
with `WITH_PROTECTION=1` would protect them. To require the checks in one of them,
take the key out of its table.

### A repository's own checks

The script requires the checks that the fleet's callers give a repository. A
repository's own CI is required by hand, in a PATCH of `required_status_checks`.
The reason to do it is
[`fleet-automerge`](../.github/workflows/fleet-automerge.yml). It arms
auto-merge on the bot pull requests below a major wherever `main` is
protected, and the required checks are then the only reviewer of such a pull
request (the header of
[`fleet-automerge.sh`](../scripts/fleet-automerge.sh)). So the required checks
of `quern`, for example, include its tests.

`homebrew-tap` requires `lint / lint`, the gate and `repo-policy` alone. The
jobs of its `formula` workflow that test a formula are named after the formula
and its toolchain. They give no fixed context to require, and they are not
required.

**`enforce_admins` stays `false` in `homebrew-tap`.** Every release pushes its
cask to that `main` with the tap's write deploy key
([`fleet/README.md`](../fleet/README.md)), and the pushed commit has passed no
check. Measured on 2026-12-20 on a branch of `glyph-livefire` whose protection
required `review-gate / gate`: with `enforce_admins` `false`, GitHub accepted
a push made with a write deploy key and printed `Bypassed rule violations`.
With `enforce_admins` `true`, it refused the next such push with
`GH006: Protected branch update failed`. The branch, its protection and the
key were deleted after the two pushes.

To take the protection back and leave `main` unprotected:

```sh
gh api -X DELETE repos/akira-toriyama/<repo>/branches/main/protection
```

### `canon`, `zmk-vfx-beacon` and `zmk-vfx-lantern`

Each has one ruleset, `main protection`, with no bypass actor, so every change
reaches `main` through a pull request, fleet-sync's files included. The gate
and `repo-policy` are two more entries in the `required_status_checks` rule of
that ruleset. This command adds one:

```sh
R=akira-toriyama/<repo>
ctx='repo-policy / repo-policy'
id=$(gh api "repos/$R/rulesets" --jq '.[] | select(.name == "main protection").id')
gh api "repos/$R/rulesets/$id" \
  | jq --arg ctx "$ctx" '{name, target, enforcement, conditions, bypass_actors,
         rules: [.rules[] | if .type == "required_status_checks"
           then .parameters.required_status_checks += [{context: $ctx}]
           else . end]}' \
  | gh api -X PUT "repos/$R/rulesets/$id" --input -
```

To take one back, replace the `then` line with this one:

```sh
           then .parameters.required_status_checks |= map(select(.context != $ctx))
```

Run the command before any `WITH_PROTECTION=1` run that covers the repository.
The script skips only the contexts that the ruleset requires already, and gives
the repository a new classic protection for a missing one (dry run on `canon`,
2026-12-23).

The PUT replaces the whole ruleset, which is why the body carries every rule
the ruleset already had. Both forms ran on `zmk-vfx-beacon` on 2026-12-20, for
the gate. After the take-back the ruleset required its three earlier contexts.
After the gate was added again, the ruleset was identical to the one before the
take-back.

A pull request that fleet-sync opens passes the gate by its `fleet-sync/`
branch. The three that brought the caller each have a green
`review-gate / gate` on their head:
[canon#354](https://github.com/akira-toriyama/canon/pull/354),
[zmk-vfx-beacon#100](https://github.com/akira-toriyama/zmk-vfx-beacon/pull/100)
and
[zmk-vfx-lantern#76](https://github.com/akira-toriyama/zmk-vfx-lantern/pull/76).

### Fired at GitHub

On 2026-12-20, with the review gate required in both, a pull request of 15
lines went to one repository of each kind. Both were closed without merging.

| Pull request | With the gate red | After the label |
|---|---|---|
| [capsule#38](https://github.com/akira-toriyama/capsule/pull/38), classic protection | Run [50591903471](https://github.com/akira-toriyama/capsule/actions/runs/50591903471), first attempt: `FAIL review-needed`. `prq` exit 1, `BLOCKED`, the gate under `blockers`, `lint / lint` green | Run [50592040387](https://github.com/akira-toriyama/capsule/actions/runs/50592040387) passed and re-ran the first, which passed. `cifail wait` exit 0. `prq` exit 0, `CLEAN` |
| [zmk-vfx-beacon#101](https://github.com/akira-toriyama/zmk-vfx-beacon/pull/101), ruleset | Run [50592344102](https://github.com/akira-toriyama/zmk-vfx-beacon/actions/runs/50592344102), first attempt, failed. `prq` exit 1, `BLOCKED`, the gate under `blockers`, the other three required checks green | Run [50593181077](https://github.com/akira-toriyama/zmk-vfx-beacon/actions/runs/50593181077) passed and re-ran the first, which passed. `prq` exit 0 with no blocker and four required checks green, while one optional check was still running (`UNSTABLE`) |

Not measured on `capsule` and `homebrew-tap`, whose protection is from that day:

- A release's cask push to `homebrew-tap`. The two pushes with a deploy key
  above went to a branch of `glyph-livefire` with the same protection.
- A push of fleet-sync. The same day, fleet-sync pushed `144a439` to the
  protected `main` of `glyph-livefire` ([review-gate.md](review-gate.md#the-distributed-caller-fired)).
  Where a push is refused, fleet-sync opens a pull request for each file
  ([`fleet-sync.yml`](../.github/workflows/fleet-sync.yml)).

## Immutable releases — enabled (hardened)

Compatible with the rolling-DRAFT flow: immutability is conferred at *publish*, so
drafts stay mutable. An adversarial review found a reachable footgun — if a
*published* immutable release is ever deleted, its tag is **permanently** burned,
yet a tag-based version-compute would recompute that version, auto-create a draft,
and the manual Publish would be hard-blocked; the stale-draft cleanup also collided
with delete-protection (cli/cli#9367). `release.yml` was hardened before enabling:
the next version must be strictly greater than the latest *published* release (fail
loud otherwise), and stale-draft cleanup deletes drafts **by release id**, never by
tag name. Full rationale: [`immutable-releases-hardening.md`](immutable-releases-hardening.md)
(that reusable is retired since `v2.0.0` — glyph's release reusable keeps the same guards).

**Discipline (still required):** never delete a published immutable release or its
tag. The full "delete release *and* tag" case leaves no trace in either `git tag`
or the releases API, so the guard can't auto-detect it — if it ever happens, that
version is permanently burned; bump past it manually. The repositories with
immutable releases carry `immutable-releases` in [`repos.toml`](../repos.toml).
A repository that releases through glyph's reusable and leaves them out says why
there, in `skip-immutable-releases`.
