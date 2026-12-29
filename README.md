# .github

Shared CI (reusable workflows + composite actions) and the default
community-health files for the **akira-toriyama** repos. This front page is **the**
index of what lives here and how to consume it — the ref policy and the design
records point back at these tables rather than restating them; the deeper records
are in [`docs/`](docs/).

## Reusable workflows

Each family repo ships a **thin caller** that `uses:` one of these `workflow_call`
workflows at the moving `@v2` tag. The logic lives here once; callers only wire the
trigger and a few inputs. Copy the caller skeleton from each file's header:

```yaml
uses: akira-toriyama/.github/.github/workflows/<name>.yml@v2
```

| Reusable (`.github/workflows/…`) | What it does | Distribution |
|---|---|---|
| [`taplo.yml`](.github/workflows/taplo.yml) | TOML lint + `fmt --check` (Taplo); a no-op without `*.toml` | fleet-sync |
| [`zizmor.yml`](.github/workflows/zizmor.yml) | Actions-security lint (zizmor) as a PR gate — unpinned actions, template injection, over-broad `permissions:` | fleet-sync (caller + `.github/zizmor.yml` config) |
| [`actionlint.yml`](.github/workflows/actionlint.yml) | Workflow lint (actionlint) as a PR gate — syntax, expression types, shellcheck over `run:` blocks; complements zizmor | fleet-sync |
| [`vale.yml`](.github/workflows/vale.yml) | Prose lint (Vale) over the committed Markdown as a gate — spelling against the repo's vocabularies, repeated words, sentences over 100 words; reads the repo's own `.vale.ini` | fleet-sync (caller + config); the hub by its own [`self-vale.yml`](.github/workflows/self-vale.yml) |
| [`textlint.yml`](.github/workflows/textlint.yml) | Text lint (textlint) over the Japanese sentences of the documents written for Claude (every `CLAUDE.md`, every `.claude` folder, dotfiles' `private_dot_claude`) as a gate — sentences over 200 characters and eleven usage rules; reads the repo's own `.github/textlint.yml` | fleet-sync (caller + config, repos with a root `CLAUDE.md`); the hub by its own [`self-textlint.yml`](.github/workflows/self-textlint.yml) |
| [`repo-policy.yml`](.github/workflows/repo-policy.yml) | House-policy PR gate, tool-free — bans translation files (`*.ja.*` paths and language-suffixed READMEs), flags `available(macOS …)` gates at or below the repo's own `Package.swift` floor as dead code, and refuses a pull-request commit whose email address is not on the allowlist (from a fork: only a made-up address) | fleet-sync; the hub by its own [`self-repo-policy.yml`](.github/workflows/self-repo-policy.yml) |
| [`review-gate.yml`](.github/workflows/review-gate.yml) | Review gate — a pull request that changes more than `threshold` lines (additions + deletions, default 10) fails until an agent other than its author has reviewed it and put the `reviewed` label on it; lines changed after the review are counted from the reviewed commit, and a failing run comments what to do | fleet-sync; the hub by its own [`self-review-gate.yml`](.github/workflows/self-review-gate.yml) |
| [`picture-ban.yml`](.github/workflows/picture-ban.yml) | Picture gate, tool-free — fails on a tracked picture by name or first bytes (GIF, PNG, JPEG, WebP, BMP), a sprite pack (`.spk`, the embedded `.inc`), a path naming the sprites' source or a `sprites/` directory, or a binary of 16 KiB or more; the same script is the repos' pre-commit hook (`scripts/picture-ban-check.sh --install-hook`) | per-repo caller (the sprite repos: canon, zmk-vfx-beacon, zmk-vfx-lantern) |
| [`swift-format.yml`](.github/workflows/swift-format.yml) | `swift format lint` for Swift packages (macOS, pinned Xcode) | per-repo caller (opt-in, paths-limited) |
| [`design-md-lint.yml`](.github/workflows/design-md-lint.yml) | `DESIGN.md` validator (`@google/design.md`); fails on broken refs | per-repo caller (DESIGN.md repos only) |
| [`go-ci.yml`](.github/workflows/go-ci.yml) | Go build / vet / `test -race` / module-hygiene / vendorHash stamp check / golangci-lint v2; with `deadcode: true`, also fails on a function that no binary reaches | per-repo caller (repo-specific jobs) |
| [`go-vuln.yml`](.github/workflows/go-vuln.yml) | govulncheck (source + `-mode binary`), daily-cron capable | per-repo caller |
| [`go-bite.yml`](.github/workflows/go-bite.yml) | Runs a pull request's new/changed Go tests against the source **before** it; fails the ones that all still pass | per-repo caller |
| [`swift-bite.yml`](.github/workflows/swift-bite.yml) | The same gate for the Swift half of the fleet (XCTest and swift-testing alike) | per-repo caller |
| [`swift-latest.yml`](.github/workflows/swift-latest.yml) | Build + test of a Swift package on the newest Xcode that a standard runner label offers (the label `xcode-27`); the repo's own job that runs `actions/swift-build` on macos-26 covers the oldest toolchain the family supports. The macOS job is skipped, and the check passes, for a pull request that changes nothing the build or the tests read and for a push that changes no dependency | fleet-sync (repos with a root `Package.swift`) |
| [`update-tap.yml`](.github/workflows/update-tap.yml) | Bring `homebrew-tap` to a published release. With `formula`, bump the app's formula; with `formula-source` too, copy the app repo's own formula from the release tag instead. With `cask`, copy the cask that the release carries, after checking that every file of the release was built from the tag's commit | per-repo caller (app repos, Go tools) |

Retired in `v2.0.0` (frozen `@v1` still serves stragglers, never moved):
`release.yml` — the git-cliff rolling-DRAFT release, superseded by
[glyph](https://github.com/akira-toriyama/glyph)'s `release.yml` reusable — and
`commit-lint.yml` — the shell validator, superseded by glyph's `lint.yml`.

Where the Distribution column names fleet-sync, the caller is identical across
repos, so **fleet-sync** writes it from its canonical copy in [`fleet/`](fleet/).
Each repo's `commit-lint` caller comes from fleet-sync the same way. That caller
pins glyph's reusable at a concrete release tag, so workflow and binary ship
lockstep from that one tag. A per-repo caller is edited in place: the **Go**
callers keep repo-specific jobs (fuzz / smoke / drift guards) alongside the
`uses:` job; `swift-format` / `design-md-lint` are opt-in and paths-limited;
`update-tap` carries the name of the formula or the cask.

### Adopting Go CI in a new Go repo

1. `.github/workflows/build.yml` — a `ci:` job that `uses: …/go-ci.yml@v2` plus any
   repo-specific jobs. Copy the skeleton from [`go-ci.yml`](.github/workflows/go-ci.yml)'s
   header; mind the `go-version` / `go-version-file` / `gotoolchain` footgun noted there.
2. `.github/workflows/govulncheck.yml` — a `scan:` job that `uses: …/go-vuln.yml@v2`
   with `binary-path: ./cmd/<bin>` and a daily `schedule` cron.
3. `.github/workflows/build.yml` — a `bite:` job that `uses: …/go-bite.yml@v2`
   beside the `ci:` job, so a test that would have passed without the change it
   accompanies cannot be merged as proof of that change. See
   [`go-bite.md`](docs/go-bite.md).
4. Third-party actions in your own repo-specific jobs stay SHA-pinned with a
   `# vX.Y.Z` comment (Dependabot follows it); the shared core is pinned here once.
5. A root `flake.nix` that pins a `buildGoModule` `vendorHash` needs its stamps
   before the `ci` job passes. Once fleet-sync has shipped
   `scripts/repin-vendorhash.sh`, run `sh scripts/repin-vendorhash.sh` (needs
   nix) and commit the `flake.nix` it writes. See the script's entry in
   [`fleet/README.md`](fleet/README.md).
6. `deadcode: true` on the `ci:` job, for a module with a main package. See
   [`go-deadcode.md`](docs/go-deadcode.md).

## Composite actions

| Action | What it does |
|---|---|
| [`actions/swift-build`](actions/swift-build/action.yml) | Build + test a Swift package on the pinned latest-stable Xcode, then build it again with CommandLineTools alone, which a push skips when a push with the same dependencies already built it (`build-cmd`, `run-tests`, `clt-build` inputs) |
| [`actions/go-bite`](actions/go-bite/action.yml) | The go-bite gate as a step, for a caller that already has a Go job (the reusable above wraps it). Make it the job's last Go step: it removes setup-go's `go` problem matcher for the rest of the job, so the pre-change tree's expected compile errors do not become annotations |
| [`actions/go-release`](actions/go-release/action.yml) | The job after glyph's release reusable in a Go tool's `release.yml`: build the tool at the draft's version with GoReleaser, check and attest the files, and attach four archives, `checksums.txt` and the Homebrew cask to the draft. `dry-run` builds and checks only, and with an empty `tag` it builds a snapshot. `dir` names the directory of a tool that is not at the root. The caller and what the repository must hold: [`go-release.md`](docs/go-release.md) |
| [`actions/go-deadcode`](actions/go-deadcode/action.yml) | The dead-code gate that `go-ci.yml` runs for a caller with `deadcode: true` |
| [`actions/swift-bite`](actions/swift-bite/action.yml) | The swift-bite gate as a step (the reusable above wraps it) |
| [`actions/swift-scope`](actions/swift-scope/action.yml) | Decide whether a change can alter what `swift-latest.yml` builds or tests (output `run`, `false` only when it cannot). Needs a checkout with the full history |
| [`actions/bump-formula`](actions/bump-formula/action.yml) | Move a Homebrew formula to a new tag + source sha256 in place. With `source-path`, replace it instead with the copy at that path in the tag's source tarball. The pure file-mutation half of `update-tap.yml`, extracted so it can be table-tested. A backward move is refused unless `allow-downgrade`. A copy that would drop an edit made in the tap is refused unless `discard-tap-edits` |
| [`actions/bump-cask`](actions/bump-cask/action.yml) | Write the cask of a published release over the tap's copy. The cask half of `update-tap.yml`. It refuses a release that holds a file built from another commit than the tag's, and a backward move unless `allow-downgrade`; a prerelease changes nothing. Why and what to do then: [`go-release.md`](docs/go-release.md#the-tap) |
| [`actions/textlint`](actions/textlint/action.yml) | Install the textlint that its lockfile pins and lint the files that the given git `pathspec` patterns match (the reusable above wraps it) |

```yaml
uses: akira-toriyama/.github/actions/swift-build@v2
```

## fleet-sync — the standard-file distributor

[`fleet-sync.yml`](.github/workflows/fleet-sync.yml) keeps a set of **standard
files** (and the secrets they need) present in every owned, non-fork, non-archived
repo that has a table in [`repos.toml`](repos.toml) without `skip-fleet-sync`. That
key marks the hub itself, a template that strangers copy and each worked example of
one tool, and its value says why. A new repo gets the files on the first run after
its table is on `main`. Until then the repo gets nothing and every run ends red.
Edit the canonical copy in [`fleet/`](fleet/) — never a per-repo copy, which the
next run overwrites. Mechanism, secrets, and PAT rotation: [`fleet/README.md`](fleet/README.md).

## repos.toml — what differs from repository to repository

[`repos.toml`](repos.toml) has a table for every repository of the account that is
neither archived nor a fork: what the repository is left out of and why, and what
it opts into. Its header is the contract, with how to add a repository.
[`scripts/fleet-repos.sh`](scripts/fleet-repos.sh) reads it, and reports a
repository without a table and an exclusion without a reason. fleet-sync,
glyph-pin-rewrite and `apply-repo-settings.sh` ask it, leave a repository without a
table alone, and end red.

## glyph-pin-rewrite — the other fleet writer

fleet-sync distributes **whole files**, which works only where every repo may
carry the identical one. Four of the six things that reference glyph are lines
inside files each repo owns and writes differently — a repo's own release
workflow, `actions/install@`, the `version:` binary pin under it, and
`actions/release-notes@` — so
`fleet-sync` cannot reach them, and refuses those dests by name.
[`glyph-pin-rewrite.yml`](.github/workflows/glyph-pin-rewrite.yml) moves those
lines instead: it rewrites **only** the pin lines, in whatever file they are in,
and opens one `glyph-pin/vX.Y.Z` pull request per repo. The confinement is proved
rather than intended — [`scripts/glyph-pin-rewrite.sh`](scripts/glyph-pin-rewrite.sh)
writes nothing at all if any other line moves. The branch behind each pull
request is rebuilt on the repo's current default-branch tip on every run — one
commit, and none when the branch already holds it
([`scripts/fleet-branch-land.sh`](scripts/fleet-branch-land.sh)) — so a pull request
that a later fleet-sync push left behind catches up by itself. A pull request
below a major is merged by fleet-automerge (next section) once the repo's
required checks pass; a major pin is merged by hand. Sequence:
[`docs/glyph-rollout-runbook.md`](docs/glyph-rollout-runbook.md).

## fleet-automerge — the third fleet writer

The two writers above open pull requests; until 2026-09 every one of them was
merged by hand, none with a judgement recorded (163 glyph-pin, 39 fleet-sync and
101 dependabot pulls in 60 days; a glyph release reached the fleet 8 days after
its pulls opened, or 8 minutes when someone happened to be watching).
[`fleet-automerge.yml`](.github/workflows/fleet-automerge.yml) arms
`gh pr merge --auto --squash` on the bot pulls a person never reads — `glyph-pin/`,
`go-toolchain/` and `fleet-sync/` pulls this hub opened, `dependabot/` bumps
below a major — so each repo's **required checks** merge them. The tier is read
where the producer wrote it ([`scripts/automerge-tier.sh`](scripts/automerge-tier.sh):
the title's `(vA -> vB)`, dependabot's `update-type:` trailer) and fails closed;
a major, a move down, a draft, a conflict, a pull labelled `hold`, a
`go-toolchain/` pull carrying a commit its writer's bot did not author, and
anything unclassifiable stay a person's, one log line each. It runs here with
`FLEET_SYNC_PAT` because an
auto-merge that `GITHUB_TOKEN` armed lands as github-actions[bot]'s merge and
raises no `on: push` workflow in the repo (measured on glyph-livefire, t-ksee).
Orchestration: [`scripts/fleet-automerge.sh`](scripts/fleet-automerge.sh). It
runs as the last job of every glyph-pin-rewrite, go-toolchain-bump and
fleet-sync run, four times a day on its own, and on a push that changes it; a
dispatch defaults to dry-run.
The same run asks an armed dependabot pull to rebase when the pull stays BLOCKED
because a required check is red on a head the base has since fixed. It asks once
per head and reads the comment back. GitHub never calls such a pull BEHIND
because strict is false. Dependabot rebases only on a conflict. The header of
[`scripts/fleet-automerge.sh`](scripts/fleet-automerge.sh) has the measured
cases.

## fleet-repin — the fourth fleet writer

A `buildGoModule` flake pins its vendored modules with a fixed-output
`vendorHash` that dependabot cannot write, so every gomod bump in the Go tools
(furrow, glyph, cifail, pare, rundiff, prq) left `flake.nix` stale until a hand
re-pinned it — furrow#396 sat 17 days with auto-merge armed.
[`fleet-repin.yml`](.github/workflows/fleet-repin.yml) finds the open
`dependabot/go_modules/` pulls whose diff moves `go.sum` and not `flake.nix`,
clones each bump branch, runs the repo's own synced
[`scripts/repin-vendorhash.sh`](fleet/repin-vendorhash.sh) with nix on PATH,
and writes `flake.nix` back through the Contents API as one commit — the head's
blob sha named, so a branch dependabot moved meanwhile is a refused write, never
a clobber — then reads the pull back for the file. A diff that already carries
`flake.nix` is the idempotence signal (dependabot never writes it); a draft, a
`hold` label, a foreign author, a conflict, and a head without a flake, a
vendorHash or the synced script are each one counted line, never a guess. It
runs here with `FLEET_SYNC_PAT` for the same reason fleet-automerge does: the
commit must be a user's for the bump's checks to re-run. Orchestration:
[`scripts/fleet-repin.sh`](scripts/fleet-repin.sh), table-tested with a stubbed
`gh`; the ritual's own table is
[`tests/repin-vendorhash.test.sh`](tests/repin-vendorhash.test.sh). It runs
twenty minutes before each fleet-automerge pass, on a push that changes it, and
a dispatch defaults to dry-run.

## go-toolchain-bump — the fifth fleet writer

Dependabot's gomod updater never moves a go.mod's `toolchain` line, and a Go
standard-library advisory raises no Dependabot alert, so a stdlib fix reached a
repo only when a person raised that one line — and until then `govulncheck` was
red on its main (prq on 2026-11-30; glyph, cifail and prq on 2026-12-11).
[`go-toolchain-bump.yml`](.github/workflows/go-toolchain-bump.yml) reads the
root go.mod of every repo, and where the line is behind the newest patch of
its own minor on proxy.golang.org it opens one `go-toolchain/go1.N.P` pull
request that moves that line and nothing else
([`scripts/go-toolchain-rewrite.sh`](scripts/go-toolchain-rewrite.sh) refuses
otherwise). A minor is never crossed; a go.mod with no toolchain line is out
of scope; a line in any other shape is a warning left to a person. The branch
is one commit on the repo's default-branch tip, rebuilt on every run
([`scripts/fleet-branch-land.sh`](scripts/fleet-branch-land.sh)), and
fleet-automerge arms the pull so the repo's required checks merge it. The
writer closes its own stale pulls — an older target's, or any once the repo
needs none — and no one else's. Merging releases nothing: the `~` in the
title asks for a patch release at the repo's next tag. To stop a bump, label
its pull `hold`. Orchestration:
[`scripts/go-toolchain-bump.sh`](scripts/go-toolchain-bump.sh), table-tested
with a stubbed `gh` and `curl`. Its commits are authored by the App
`hub-go-toolchain-bump`, registered for attribution only (no permission, no
key, installed nowhere), and the script refuses to write without that bot's
id. **Its daily schedule is the canary and reaches one repo, cifail**: no
repo was behind when the writer was ready, so the next Go patch is the first
real write, and the limit comes off in a pull request of its own once that
patch has gone through cifail
([`docs/fleet-change-policy.md`](docs/fleet-change-policy.md)). A dispatch
is not limited.

## Fleet audits

Four workflows read every owned, non-fork, non-archived repo once a day and change
nothing. Each is red while a repo breaks its rule, and also when a repo could not
be read. Each workflow's header has the details.

| Workflow (`.github/workflows/…`) | Red when |
|---|---|
| [`glyph-pin-audit.yml`](.github/workflows/glyph-pin-audit.yml) | a repo references another glyph version than the canonical, or the canonical is not glyph's latest release |
| [`furrow-pin-audit.yml`](.github/workflows/furrow-pin-audit.yml) | the same for furrow |
| [`platform-floor-audit.yml`](.github/workflows/platform-floor-audit.yml) | a repo that depends on sill declares a lower macOS floor than sill's latest release |
| [`commit-identity-audit.yml`](.github/workflows/commit-identity-audit.yml) | a default branch holds a commit of the last 7 days with an email address that [`scripts/commit-identity-check.sh`](scripts/commit-identity-check.sh) does not allow. The run's public log names the commit, and neither the address nor a private repo. A dispatch takes an earlier first day (`-f since=YYYY-MM-DD`) |

## Private repositories in the logs

The run logs of this repository are public. So a workflow here that goes over the
account's repositories prints "a private repository" where it prints the name of a
public one, and leaves out what `gh` or `git` said about it and the titles of its
pull requests. The functions for that are in
[`scripts/private-names.sh`](scripts/private-names.sh), and
[`tests/private-names.test.sh`](tests/private-names.test.sh) runs each workflow over
a stubbed account that holds a private repository.

To see the names, run the workflow's loop on a workstation. It reads the real
repositories and writes nothing:

```sh
bash scripts/fleet-run-local.sh fleet-sync          # any workflow its usage lists
bash scripts/fleet-run-local.sh fleet-sync <repo>   # one repository
```

[`commit-identity-audit.sh`](scripts/commit-identity-audit.sh) has its own option,
`--name-private`. A dispatch input is printed before any script runs, so never give
`only-repo` a private repository.

## Versioning the reusables

Callers pin the **moving `@v2`** tag; merging to `main` does not reach them until
you move `v2` onto the release commit. Immutable `v2.x.y` tags are never moved
(`v1` is frozen at `v1.5.0` since the `v2.0.0` retirements). Full ref policy + how
to cut a release: [`docs/reusable-versioning.md`](docs/reusable-versioning.md).

## Community-health defaults

This repo is GitHub's [account-level default community-health](https://docs.github.com/en/communities/setting-up-your-project-for-healthy-contributions/creating-a-default-community-health-file)
source: a file here applies to **every** `akira-toriyama` repo that doesn't ship
its own. Provided: [`SECURITY.md`](SECURITY.md) (private vuln reporting),
[`SUPPORT.md`](SUPPORT.md) (where to get help), the issue templates in
[`.github/ISSUE_TEMPLATE/`](.github/ISSUE_TEMPLATE), and
[`pull_request_template.md`](.github/pull_request_template.md).

**Intentionally omitted** (recorded so their absence reads as a decision, not a
gap): `CODE_OF_CONDUCT.md` and `GOVERNANCE.md` — ceremonial for a solo author; and
`FUNDING.yml` — no sponsorship is sought. Adding a one-line `FUNDING.yml` here is
all it takes to surface a Sponsor button fleet-wide, should that ever change.

## Design records — [`docs/`](docs/)

- [`reusable-versioning.md`](docs/reusable-versioning.md) — the moving-`v2` / immutable-`v2.x.y` ref policy and how to cut a release.
- [`action-pinning-policy.md`](docs/action-pinning-policy.md) — how `uses:` refs are pinned (first-party tag / third-party SHA / self-owned tag) and why.
- [`repo-settings.md`](docs/repo-settings.md) — fleet-wide repo settings: the safe baseline is reconciled daily by `repo-settings-sync` through [`scripts/apply-repo-settings.sh`](scripts/apply-repo-settings.sh); the opt-ins are run by hand.
- [`immutable-releases-hardening.md`](docs/immutable-releases-hardening.md) — why the retired `release.yml` was deadlock-hardened for GitHub immutable releases (historical; glyph's release reusable inherits the discipline).
- [`release-tap-unification.md`](docs/release-tap-unification.md) — whether `glance` / `chord` converge onto the shared release / tap reusables (historical; the fleet has since converged onto glyph's release reusable).
- [`app-release.md`](docs/app-release.md) — how to release a family app: what to check in the draft, publishing it (a major version only after a human has approved it), what to check in the tap afterwards, and what to do when `update-tap.yml` fails.
- [`app-cli-on-path.md`](docs/app-cli-on-path.md) — which `facet`, `wand`, `perch`, `chord` or `glance` a shell runs: the wrapper that builds `origin/main`, Homebrew's link, or a checkout's install script, which yields to the other two.
- [`swift-format-adoption.md`](docs/swift-format-adoption.md) — the house procedure for turning the `swift-format` gate green in a new Swift repo.
- [`go-bite.md`](docs/go-bite.md) — why a test that passes without its own fix is refused, what the gate does and does not judge, and when opting out is honest.
- [`go-deadcode.md`](docs/go-deadcode.md) — why a function that no binary reaches fails CI, what the gate reads and misses, the three ways out of a finding, and how to turn it on.
- [`go-release.md`](docs/go-release.md) — how a Go tool is released: the caller of `actions/go-release`, what the repository must hold, what a run does to the draft and why, how the cask gets to the tap and what to do when it does not, and how to raise GoReleaser.
- [`jscpd-adoption.md`](docs/jscpd-adoption.md) — jscpd stays an on-demand duplication-measuring tool, never a CI gate: the pinned command, the load-bearing ignore list, and the fleet measurements behind the call.
- [`prose-lint.md`](docs/prose-lint.md) — Vale checks every repo's committed English Markdown (spelling against vocabularies, repeated words, sentences over 100 words) and fails CI on a finding; textlint does the same for the Japanese sentences of the documents written for Claude and of one private repository; the decisions behind both, Vale's configuration and how to add a word, and the measurements.
- [`swift-bite.md`](docs/swift-bite.md) — the same gate for Swift, and the measured `swift test` semantics (filter dialect, verdict lines, the empty-match exit 0) the design rests on.
- [`swift-toolchain.md`](docs/swift-toolchain.md) — which Swift toolchain builds and tests the Swift repos on the dev Mac, in capsule and in CI, and the commands for the dev Mac.
- [`doc-consistency-policy.md`](docs/doc-consistency-policy.md) — the fleet-wide rule that docs stay code-first, un-duplicated, and not translated in place (no stored `README.ja.md`). furrow is the reference implementation.
- [`review-gate.md`](docs/review-gate.md) — why a pull request over a line threshold needs a label from a reviewer, how the gate knows which commit was reviewed, what a red gate does and does not stop (`prq` exits 0 on it unless the check is required), and the runs that fired it at GitHub.
- [`fleet-change-policy.md`](docs/fleet-change-policy.md) — how far to verify before a change here reaches every repo (local → POC → live ammunition in `glyph-livefire` → canary → fleet), and an honest list of which of those stages a machine enforces and which it does not.
- [`glyph-rollout-runbook.md`](docs/glyph-rollout-runbook.md) — the procedure for levelling the fleet on a new glyph release, including the binary `version:` pin that no `uses:`-shaped check could see until `glyph-pin-audit` grew one.

The commit convention — the single source of truth for every repo — lives in
[`CONTRIBUTING.md`](CONTRIBUTING.md).
