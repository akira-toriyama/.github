# fleet — repo standardizer

Keeps a set of **standard files** present in every owned, non-fork, non-archived
repo, and distributes the secrets those files need. [`repos.toml`](../repos.toml)
says which repos and which files it leaves out, and why. A new repo gets the files
on the first run after its table is there. A repo without a table gets nothing and
turns every run red, so there is never a silent "this repo has it / that one
doesn't" gap.

It is **general on purpose**: `task-lane` is just the first managed file. To
standardize more files across the fleet, drop the canonical copy here and add a
line to `MANIFEST` in [`.github/workflows/fleet-sync.yml`](../.github/workflows/fleet-sync.yml)
— `src:dest`, or `src:dest:probe` for a file owed only to the repos whose root
carries `probe` (`a+b` = all of them; checked per repo through the Contents
API, 404 = not this repo).

A canonical's git mode ships with it: a file that is executable here (mode
100755, `git update-index --chmod=+x`) lands executable, and every other file
lands 100644. fleet-sync compares the mode as well as the bytes
([`scripts/fleet-file-mode.sh`](../scripts/fleet-file-mode.sh)), so it rewrites
a copy whose mode drifted. Until then, the read-back (the step that re-fetches
every managed file from every repo after an apply run, and fails on any stale
one) counts that copy stale.

## Files

- `task-lane.yml` → each repo's `.github/workflows/task-lane.yml` (the thin
  caller stub for furrow's bundled
  [`sync-task-lane`](https://github.com/akira-toriyama/furrow/blob/main/.github/workflows/sync-task-lane.yml)
  reusable — pinned to a concrete furrow release tag; bump the pin here per
  furrow release, once furrow's `release.yml` run for that tag is green). It was
  `task-status.yml` calling `sync-task-status` until furrow v11.0.0.
- `dependabot.yml` + `dependabot.d/*.yml` → each repo's `.github/dependabot.yml`
  (keeps deps fresh fleet-wide). **Assembled** per repo: the base carries only
  github-actions (every repo has workflows); one `dependabot.d/` block is
  appended per package ecosystem whose root manifest exists on the target
  (`go.mod` → gomod, `Package.swift` → swift, `package.json` → npm). An
  ecosystem without its manifest is a weekly *failing* Dependabot run, not a
  no-op (t-s3fp); and a base-only overwrite *erases* a repo's real ecosystems —
  the old go.mod-only variant selection wiped chord's swift and study-engine's
  npm entries, killing their bump PRs (t-vhr9). New ecosystems = drop a block
  in `dependabot.d/` and add its `manifest:block` probe pair to the loop in
  `fleet-sync.yml`. The `nix` block, which updates `flake.lock`, asks for more
  than its manifest: the repo's table in [`repos.toml`](../repos.toml) also needs
  `dependabot = ["nix"]`. `fleet-automerge` holds the pull request of that block
  for somebody to merge, because a bump from one commit to another carries no
  semver level ([`scripts/automerge-tier.sh`](../scripts/automerge-tier.sh)).
- `commit-lint.yml` → each repo's `.github/workflows/commit-lint.yml` (caller
  stub pinning [glyph](https://github.com/akira-toriyama/glyph)'s `lint.yml`
  reusable at a concrete release tag; enforces the commit convention on every
  PR. It hands the reusable `runner: ${{ vars.CI_RUNNER }}`, so a private
  repository that owns a self-hosted runner moves its lint job with that one
  Actions variable and every repository that leaves it unset stays on
  ubuntu-latest. The hub's own shell-validator reusable it once called is
  retired).
- `taplo.yml` → each repo's `.github/workflows/taplo.yml` (caller stub for the
  shared [`taplo`](../.github/workflows/taplo.yml) reusable; a no-op on repos
  without any `*.toml`).
- `zizmor.yml` → each repo's `.github/workflows/zizmor.yml` (caller stub for the
  shared [`zizmor`](../.github/workflows/zizmor.yml) reusable — Actions-security
  lint as a PR gate). The zizmor version + action SHA live in the reusable, so this
  caller carries no third-party pin for a per-repo Dependabot to bump.
- `zizmor-config.yml` → each repo's `.github/zizmor.yml` (the `unpinned-uses` policy
  the gate reads; pairs with `zizmor.yml` above).
- `actionlint.yml` → each repo's `.github/workflows/actionlint.yml` (caller stub
  for the shared [`actionlint`](../.github/workflows/actionlint.yml) reusable —
  workflow-syntax + expression-type lint, with shellcheck over `run:` blocks, as
  a PR gate). Complements `zizmor.yml` above without overlapping it (zizmor =
  Actions *security*). The actionlint version + SHA256 live in the reusable, so
  this caller carries no third-party pin for a per-repo Dependabot to bump;
  per-repo waivers go in that repo's own `.github/actionlint.yaml`, which
  actionlint auto-discovers.
- `version-preview.yml` → each repo's `.github/workflows/version-preview.yml`
  (caller stub for [glyph](https://github.com/akira-toriyama/glyph)'s `pr-verdict.yml`
  reusable, pinned at a concrete release tag — bump it here per adopted glyph
  release, as with `commit-lint.yml`). Posts one sticky PR comment saying what
  merging would do to the version. Advisory: `commit-lint.yml` owns enforcement, and
  this is deliberately not a required check. The filename deliberately does **not**
  match the reusable it calls — the file's own header explains why, and
  `fleet-sync.yml`'s reusable-collision guard now refuses that mistake outright.
- `commit-convention.md` → each repo's `docs/commit-convention.md` (a universal
  pointer to the canonical [`CONTRIBUTING.md`](../CONTRIBUTING.md); carries no
  local-hook assumptions, so it fits hook-less repos too).
- `repo-policy.yml` → each repo's `.github/workflows/repo-policy.yml` (caller
  stub for the shared [`repo-policy`](../.github/workflows/repo-policy.yml)
  reusable — the tool-free house-policy PR gate: no translation files, no
  `available(macOS …)` gate at or below the repo's own `Package.swift` floor,
  and no commit in the pull request with an email address that
  [`scripts/commit-identity-check.sh`](../scripts/commit-identity-check.sh)
  refuses. The caller lists the `edited` activity type, so the gate reads the
  commits again when the pull request gets another base branch.
  Which file names count as a translation is
  [`scripts/repo-policy-check.sh`](../scripts/repo-policy-check.sh)'s to say,
  and why is the [doc-consistency-policy](../docs/doc-consistency-policy.md).
  Repos without a `Package.swift` skip the floor check automatically, so the
  stub is safe on non-Swift repos. The repos where a red `repo-policy` stops a
  merge are in
  [`docs/repo-settings.md`](../docs/repo-settings.md#where-the-review-gate-and-repo-policy-are-required)).
- `review-gate.yml` → each repo's `.github/workflows/review-gate.yml` (caller
  stub for the shared [`review-gate`](../.github/workflows/review-gate.yml)
  reusable: a pull request that changes more than 10 lines fails until an
  agent other than its author has reviewed it and put the `reviewed` label on
  it. The caller lists the `labeled`, `unlabeled` and `edited` activity types
  and grants `pull-requests: write` and `actions: write`; its own comments say
  what each is for. The gate passes the pull requests that fleet-sync opens,
  by their `fleet-sync/` branch. What a red gate stops and what it does not:
  [`docs/review-gate.md`](../docs/review-gate.md)).

- The prose lint, five files that ship as one set
  ([`docs/prose-lint.md`](../docs/prose-lint.md) has the rules and how to add a
  word): `vale.yml` → `.github/workflows/vale.yml` (caller stub for the shared
  [`vale`](../.github/workflows/vale.yml) reusable, which runs Vale over the
  committed Markdown and fails on any finding), `vale.ini` → `.vale.ini`,
  `vale-spelling.yml` → `.github/vale/Fleet/Spelling.yml`,
  `vale-sentence-length.yml` → `.github/vale/Fleet/SentenceLength.yml`, and
  `vale-accept.txt` → `.github/vale/config/vocabularies/Repo/fleet/accept.txt`
  (the shared word list). Each repo's own word list,
  `.github/vale/config/vocabularies/Repo/accept.txt`, is that repo's file and is
  never written. The hub lints itself with byte-identical copies of the four
  config files, which `tests/fleet-manifest.test.sh` compares. The set is held
  back from each repo whose table in `repos.toml` has a `hold` for it (see "Holding
  a canonical back" below).

- The Japanese text lint, two files that ship as one set to each repo whose root
  carries a `CLAUDE.md` (the probe on both `MANIFEST` entries):
  `textlint.yml` → `.github/workflows/textlint.yml` (caller stub for the shared
  [`textlint`](../.github/workflows/textlint.yml) reusable, which checks the
  documents written for Claude and fails on any finding) and
  `textlint-config.yml` → `.github/textlint.yml` (the rules it reads). The hub's
  own copy of the config is byte-identical, which
  `tests/fleet-manifest.test.sh` compares. The rules and why:
  [`docs/prose-lint.md`](../docs/prose-lint.md#japanese-textlint).

- `swift-latest.yml` → `.github/workflows/swift-latest.yml` in each repo whose
  root carries a `Package.swift` (the probe on its `MANIFEST` entry). Caller
  stub for the shared [`swift-latest`](../.github/workflows/swift-latest.yml)
  reusable, which builds and tests the package on the newest Xcode that a
  standard runner label offers. Each of those repos has its own job that runs
  `actions/swift-build` on macos-26. That job builds with Xcode and again with
  CommandLineTools alone. The reusable reads what differs between repos (a root
  `build.sh`, a `Tests` directory) from the tree, so this caller is the same
  file everywhere.

- `stop.sh` → `stop.sh` in each repo whose root carries an `app.vars` (the
  probe on its `MANIFEST` entry: the family apps chord, facet, glance, halo,
  perch and wand). Stops every running instance of the app, waits up to about
  2 s for TERM to take effect, and then lists what still runs in two groups:
  the instances that survived TERM, and the ones started during the wait, for
  example by a KeepAlive job. It matches `ps`'s comm, never the command line,
  so a shell whose command line names the app is neither killed nor counted
  as a survivor (facet#214). The script reads the executable's name from
  `EXE` in that `app.vars` at run time, so every app's copy of `stop.sh` is
  the same bytes. Without the `app.vars`, the script exits 2 and names the
  missing file. It ships executable (mode 100755).

- `setup-signing-cert.sh` → `setup-signing-cert.sh` in the same repos as
  `stop.sh`. Creates the app's self-signed code-signing identity in the login
  keychain, which keeps a macOS permission (TCC) granted to the app across
  builds and upgrades. It reads `EXE` and `SIGNING_CN` (the identity's name)
  from `app.vars` at run time, and ships executable. A person runs it, in a
  terminal: nothing in the fleet calls it. Four Homebrew formulas (chord,
  facet, perch, wand) ship it under `share/`, and each has to ship `app.vars`
  beside it. Test a change in a Tart VM, against the VM's login keychain. A
  keychain made with `security create-keychain` cannot stand in for it: it
  shows no partition list and accepts a wrong password (macOS 26, 2026-11-07).

- `package.sh` → `package.sh` in each repo whose root carries both an `app.vars`
  and an `Info.plist` (the probe on its `MANIFEST` entry: the family apps
  without glance, which ships a bare binary). Builds the release binary and
  assembles the signed `.app` bundle. With `--dev` the bundle gets a name and a
  bundle id of its own. The script derives them from `Info.plist`, so no repo
  keeps a second plist. It reads `APP` (the bundle's name), `EXE` and `ICON`
  (the path of the `.icns` file) from `app.vars` at run time, and ships
  executable. The version goes into the bundle's `Info.plist` and into the
  binary: `RELEASE_TAG` if set, else `git describe`. glyph's reusable
  `release.yml` calls the script with `RELEASE_TAG` and `CODESIGN_ID=-`. A
  Homebrew formula does not call it: each formula has build steps of its own.

- `repin-vendorhash.sh` → `scripts/repin-vendorhash.sh` in each repo whose root
  carries both a `flake.nix` and a `go.sum` (the probe on its `MANIFEST` entry:
  the Go tools furrow, glyph, cifail, pare and prq, and the live-fire
  harness glyph-livefire. The flake of each of those repos pins a
  `buildGoModule` `vendorHash`; `flake.nix` alone would also match dotfiles).
  The one-command re-pin ritual (fakeHash → `nix build` → paste the `got:` hash →
  stamp `flake.nix`):
  [`fleet-repin`](../.github/workflows/fleet-repin.yml) runs it on every
  dependabot gomod branch, because the fixed-output hash is nothing dependabot
  can write and every bump used to wait for a hand (furrow#140, #396 — 17 days
  with auto-merge armed); a session that changes `go.sum` by hand, adds the
  first import of a package or removes the last one, runs it before pushing. The
  stamps are two comment lines in `flake.nix`. `# go.sum sha256:` holds the sha256 of the
  `go.sum` that the `got:` hash was derived from. `# vendor/modules.txt sha256:`
  holds the sha256 of the list of modules and packages that nix vendored for it.
  The second line is there because the first import of a package whose module is
  already in `go.sum` changes the `vendorHash` and not `go.sum`.
  `--check` compares the stamps without nix: the first with `go.sum`, the second
  with what `go mod vendor` writes, so it needs `go`.
  [`go-ci.yml`](../.github/workflows/go-ci.yml) runs it in its `test` job, on
  the Linux leg, wherever the root `flake.nix` pins a `vendorHash` beside a
  `go.sum`, so either change without a re-pin fails that job. So does a
  `flake.nix` that lacks one of the two lines; a run of the script adds the line.
  Table-tested against a stubbed `nix` and `go` in
  [`tests/repin-vendorhash.test.sh`](../tests/repin-vendorhash.test.sh).

**Edit these canonical copies, never the per-repo copies** — fleet-sync overwrites
them on the next run.

## How it runs

`fleet-sync.yml` applies **on the push that lands a `fleet/**` change on main** —
merging a canonical is the deploy. It also runs daily (cron `06:00Z`, onboarding
each repo whose table is new and repairing drift) and on demand via **Run
workflow**. A change to `repos.toml` alone starts no run.

GitHub starts a scheduled run when it gets to it, hours after the cron minute
on a busy day, so a "daily" apply promises a day and not a time of day; the pin
workflows queued behind it (`glyph-pin-rewrite`, `glyph-pin-audit`,
`furrow-pin-audit`) wait the same way. That wait is why the push trigger
exists: a merged canonical used to wait most of a day for a timer. It is
**dormant** until its secrets exist:

| Secret (on this `.github` repo) | What it is |
|---|---|
| `FLEET_SYNC_PAT` | classic PAT with `repo` + `workflow` scopes. `workflow` is **required** to write `.github/workflows/*` in other repos; the default `GITHUB_TOKEN` cannot. It is the widest-privilege secret here, so give it a bounded **expiry** (e.g. 1 year); the `fleet-sync-pat-expiry-reminder` workflow files a rotation task ~30 days before it lapses. |
| `PROJECTS_WRITE_PAT` | fine-grained PAT scoped to the tracker repo (`projects`) with **Contents: Read & write only**, auto-expiring — fanned out to each repo as `PROJECTS_WRITE_PAT`. Replaces the retired furrow-status-bot App master key (t-ke0v): a leak now reaches only the tracker and expires on its own. |
| `HOMEBREW_TAP_DEPLOY_KEY` | private half of `homebrew-tap`'s **write deploy key** — the cask-push credential every releasing repo uses (t-6bhz). Fanned out to each repo whose release-channel workflow (`release.yml`, `update-tap.yml`, or `goreleaser.yml`) references it. No expiry by design: a deploy key has no rotation calendar to miss, and a leak grants git push to the one tap repo, not an account-scoped API surface. |

Manual runs **default to dry-run** (log only). Use `only-repo` to target one repo. The
public log shows its value, so never name a private repo there
([`README.md`, "Private repositories in the logs"](../README.md#private-repositories-in-the-logs)).

## Holding a canonical back

In a repo's table in [`repos.toml`](../repos.toml), `skip-fleet-sync` takes the
repo out of the fleet for good. `hold` keeps a new canonical out of a repo that is
not ready for it yet, for example a lint whose findings that repo has not fixed.
An entry of `hold` names a glob over the canonicals (`src = "fleet/vale*"`, matched
by [`scripts/fleet-held.sh`](../scripts/fleet-held.sh)), the reason, and the task
that ends it. A held file is neither written nor counted stale: the read-back
reports it as held.

Every entry is owed a removal. The task it names does the work that makes the repo
ready, and its last step is the hub PR that deletes the entry. That PR changes
no file under `fleet/`, so its merge starts no apply: dispatch the workflow
with `only-repo` set to the repo and dry-run off, and the read-back of that run
confirms the files landed (the daily run would write them too). A person edits
`hold`, and it is not a status: nothing removes an entry by itself, and nothing
notices one that stayed too long.

## Notes

- **Idempotent**: a file is rewritten only when its bytes or its mode differ; the fanned-out secrets
  are overwritten every run, but each only on repos that already carry its consumer
  workflow on their default branch (least privilege — a repo holds a credential only
  once it runs the workflow that needs it).
- **Security trade-off**: each fanned-out credential reaches exactly one repo —
  `PROJECTS_WRITE_PAT` is fine-grained to the tracker (`Contents: Read & write`
  only), and `HOMEBREW_TAP_DEPLOY_KEY` grants git push to `homebrew-tap` and no
  API surface at all. Fan-out is **gated on the consumer workflow** on the
  target's default branch — the `task-lane` stub existing for the tracker PAT;
  a release-channel workflow (`release.yml`, `update-tap.yml`, or `goreleaser.yml`)
  actually **referencing** `HOMEBREW_TAP_DEPLOY_KEY` for the tap credential
  (existence alone was too broad: some repos release without pushing a cask) — so
  each credential lands only in repos that actually use it (a stub still in an open
  fleet-sync PR waits for merge). `skip-fleet-sync` in a repo's table in
  `repos.toml` keeps both credentials from it, and the files too.
- No GitHub App is involved any more (the furrow-status-bot App master key was
  retired in t-ke0v). Auth is the credential-only PAT above — no App install, no
  server, no token minting.

## Rotating `PROJECTS_WRITE_PAT`

The PAT is copied into every repo's secrets, so rotation matters — but because it is
fine-grained (tracker `Contents:RW` only) and auto-expiring, the blast radius is
small and the deadline is bounded automatically. `projects`'s `pat-expiry-reminder`
workflow auto-files a furrow task when the PAT is within ~30 days of expiry, so this
is never forgotten.

1. **Generate** a new fine-grained PAT: GitHub → Settings → Developer settings →
   Fine-grained tokens → **Generate new token**, scoped to **only**
   `akira-toriyama/projects` with **Contents: Read and write**, and a sensible
   expiry (e.g. 1 year).
2. **Update** the hub secret:
   `gh secret set PROJECTS_WRITE_PAT --repo akira-toriyama/.github` (paste the token).
3. **Redistribute**: run `fleet-sync` (Actions → Run workflow with dry-run **off**, or
   wait for the daily run) so every repo gets the new PAT.
4. **Revoke the OLD token** in the Fine-grained tokens page once the run of step 3 has
   finished green — that invalidates any leaked/stale copy. (Leave the old one valid
   until the new PAT is redistributed, so sync never breaks mid-rotation.)

**Audit**: the Fine-grained tokens page lists each token's expiry; `gh secret list --repo <r>`
shows where `PROJECTS_WRITE_PAT` exists per repo.

## Replacing `HOMEBREW_TAP_DEPLOY_KEY` (no rotation calendar)

The deploy key does not expire, so there is no scheduled rotation — this procedure
is for a **suspected compromise** (or a deliberate re-key). Same
never-a-dead-window ordering as the PAT rotations above: add-new → redistribute →
remove-old.

1. **Generate** a fresh keypair: `ssh-keygen -t ed25519 -N '' -f tap-deploy-key`.
2. **Register** the public half as a second write deploy key on the tap:
   `gh api -X POST repos/akira-toriyama/homebrew-tap/keys -f title=… -f key=@tap-deploy-key.pub -F read_only=false`
   (a repo can hold several deploy keys, so the old one keeps working meanwhile).
3. **Update** the hub secret with the private half:
   `gh secret set HOMEBREW_TAP_DEPLOY_KEY --repo akira-toriyama/.github < tap-deploy-key`.
4. **Redistribute**: run `fleet-sync` (Actions → Run workflow with dry-run **off**, or
   wait for the daily run).
5. **Delete the OLD deploy key** (`gh api repos/akira-toriyama/homebrew-tap/keys` →
   `gh api -X DELETE repos/akira-toriyama/homebrew-tap/keys/<id>`) once the run of
   step 4 has finished green, and shred the local private-key files.

There is no liveness probe either. The retired PAT's
`homebrew-tap-token-expiry-reminder` workflow watched for token death by HTTP 401;
SSH has no equivalent signal worth a weekly probe, and a dead key fails the next
release loudly at `git push`, so that reminder was deleted with the PAT rather
than rebuilt for SSH (t-6bhz).

## Rotating `FLEET_SYNC_PAT`

`FLEET_SYNC_PAT` is a **classic** PAT (`repo` + `workflow`) and the widest-privilege
secret in this system — it writes files and sets secrets across every repo. Give it a
bounded **expiry**; `.github`'s `fleet-sync-pat-expiry-reminder` workflow then files a
furrow task ~30 days before it lapses so rotation is never forgotten. (While the token
is non-expiring the reminder stays quiet — reissue it *with* an expiry to arm it.)

1. **Generate** a new classic PAT: GitHub → Settings → Developer settings → Tokens
   (classic) → **Generate new token**, scopes `repo` + `workflow`, expiry e.g. 1 year.
2. **Update** the hub secret:
   `gh secret set FLEET_SYNC_PAT --repo akira-toriyama/.github` (paste the token).
3. **Verify**: run `fleet-sync` (Actions → Run workflow, dry-run) — it should list
   candidate repos instead of the "dormant" notice.
4. **Revoke the OLD token** in the Tokens (classic) page once step 3 passes.
