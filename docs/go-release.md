# go-release — the files of a Go tool's release, on glyph's draft

[`actions/go-release`](../actions/go-release/action.yml) builds a Go command-line
tool into the draft release that glyph keeps. It is the job after glyph's release
reusable in the tool's `release.yml`. glyph computes the next version and writes
the draft, and builds nothing. The action builds the tool at that version with
GoReleaser, checks what was built, attests it, and attaches six files to the
draft:

- an archive for each of Linux and macOS on amd64 and arm64,
  `<name>_<version>_<os>_<arch>.tar.gz`, which holds the binary, `LICENSE` and
  `README.md`;
- `checksums.txt`, with the sha256 of each archive;
- `<name>.rb`, the Homebrew cask.

Publishing the draft is the release, and the files are on the draft before that.
No workflow adds a file to a published release, which GitHub refuses where
releases are immutable
([Immutable releases](repo-settings.md#immutable-releases--enabled-hardened)).
The publish starts the tool's `update-tap.yml`, which writes the release's cask to
the Homebrew tap ([The tap](#the-tap)).

The GoReleaser configuration,
[`goreleaser.yaml`](../actions/go-release/goreleaser.yaml), and the version of
GoReleaser are in the action, once for every repository. A repository holds no
`.goreleaser.yaml`.

## The caller

```yaml
# .github/workflows/release.yml
name: release
on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      dry_run: { description: "Preview only", type: boolean, default: false }
concurrency:
  group: release
  cancel-in-progress: false
permissions: {}
jobs:
  release:
    permissions:
      contents: write
      pull-requests: read
    uses: akira-toriyama/glyph/.github/workflows/release.yml@vX.Y.Z
    with:
      dry-run: ${{ github.event.inputs.dry_run == 'true' }}

  assets:
    needs: release
    if: needs.release.outputs.next != ''
    runs-on: ubuntu-latest
    timeout-minutes: 15
    permissions:
      contents: write
      id-token: write
      attestations: write
    steps:
      - uses: akira-toriyama/.github/actions/go-release@v2
        with:
          tag: ${{ needs.release.outputs.next }}
          dry-run: ${{ github.event.inputs.dry_run == 'true' }}
```

- **`release`** is glyph's caller, as
  [glyph's README](https://github.com/akira-toriyama/glyph#getting-started-in-your-repository)
  gives it, with the permissions in the job. Its `install-notes` input adds the
  install instructions to the notes.
- **`assets`** is one step. The action checks the repository out itself.
- **The `if:`** skips the job when no commit since the last release raises the
  version. glyph's `next` is then empty, and there is no draft.
- **The permissions** are in the jobs, and the workflow gives none. The fleet's
  zizmor check refuses a `contents: write` that one of two jobs takes from the
  workflow level (`excessive-permissions`, zizmor 1.31.1). In `release`,
  `contents: write` writes the draft and `pull-requests: read` reads the commits
  of each merged pull request. In `assets`, `contents: write` reads the draft and
  attaches the files, and `id-token: write` with `attestations: write` signs and
  stores the attestation.
- **`concurrency`** makes a run attach its files before the next run moves the
  draft.

With `dry_run=true`, glyph computes the version and writes nothing, and the action
builds and checks and writes nothing: no attestation, and no change to a draft.

### In a repository's CI

The same build runs on a pull request with a token that can only read. With an
empty `tag`, GoReleaser builds a snapshot, whose version is the last tag's with
`-SNAPSHOT-` and the short commit after it: `1.0.0-SNAPSHOT-327bbcf` after the
tag `v1.0.0`, and `0.0.0-SNAPSHOT-…` in a repository without a tag.

```yaml
  release-dryrun:
    runs-on: ubuntu-latest
    timeout-minutes: 15
    permissions:
      contents: read
    steps:
      - uses: akira-toriyama/.github/actions/go-release@v2
        with:
          dry-run: true
```

## What the repository holds

The tool's name is the repository's name, and the action reads no configuration
from the repository.

| The repository holds | What the action does with it |
|---|---|
| `go.mod` at the root | It builds that module. `actions/setup-go` installs the Go that the file names. |
| `cmd/<name>/`, at the root or in [`dir`](#a-tool-in-a-directory) | The main package. `<name>` is the repository's name, and the name of the binary, of the archives and of the cask. |
| The package `internal/version`, beside `cmd/`, with the string variables `Version`, `Commit` and `Date` | The linker sets them to the version without its `v`, the full commit, and the date of the commit. |
| `<name> --version` | The action runs the built binary. Its first line must hold the version and at least the first 7 characters of the commit. |
| `LICENSE` and `README.md` at the root | Every archive holds both. |
| A description, on GitHub | It is the cask's `desc`. Without one, nothing is built, and the error gives the command that sets it. |

Three of these have a reason that the files do not show:

- **The name is stated to GoReleaser.** Left to itself, GoReleaser 2.20.7 takes
  the last element of the module path, and not the name in the URL of `origin`.
  So it names a module whose path ends in `/v2` "v2" and looks for `cmd/v2`.
  The table test builds such a module under the stated name.
- **The description is the repository's**, so that no file holds a second wording
  of it.
- **Every date in a build is the commit's.** One commit and one version give the
  same bytes on every build, which the table test checks with two builds.

### A tool in a directory

A repository can keep the tool in a directory of its module, for example beside
other apps. The input `dir` names that directory, as a path from the root:

```yaml
      - uses: akira-toriyama/.github/actions/go-release@v2
        with:
          dir: apps/cli
          dry-run: true
```

The action then builds `apps/cli/cmd/<name>` and sets the variables of
`apps/cli/internal/version`. Everything else stays as the table says: `go.mod`,
`LICENSE` and `README.md` are at the root, and the six files have the same names.
Every step that calls the action needs the same `dir`, in `release.yml` and in the
CI. Without it, the build is refused, because there is no `cmd/<name>` at the root.

The path is one or more names of letters, digits, `_` and `-`, joined by `/`. The action
refuses any other value, such as `./apps/cli` or `apps/cli/`, before it builds or
asks GitHub anything.

## What a run does

The steps are the subcommands of
[`go-release.sh`](../actions/go-release/go-release.sh), and its header lists what
each one reads. A run that attaches goes through all of them. A dry run does
steps 2 to 5.

1. **Find the draft.** There must be exactly one draft named `tag`, and it must
   point at the commit of the run. The action then deletes every file that the
   draft holds.
2. **Check out** with the full history, and install Go and GoReleaser.
3. **Refuse a version whose major the module path does not carry.** Go resolves a
   module by the `/vN` at the end of its path: v2.0.0 over a path without `/v2`
   is no version of the module. It is the rule of glyph's own
   [`goreleaser.yml`](https://github.com/akira-toriyama/glyph/blob/main/.github/workflows/goreleaser.yml).
4. **Build.** GoReleaser builds a version only from a tag on `HEAD`, and the tag
   of a draft exists once the draft is published. So the action makes the tag in
   its own checkout, and nothing pushes it.
5. **Check** the result against a list that the action holds apart from the
   configuration: the four archives and no other, what each archive holds, the
   sha256 of each in `checksums.txt` and in the cask, and the version and the
   commit that the binary of the runner's platform prints.
6. **Attest** the six files with `actions/attest-build-provenance`.
7. **Attach.** The action reads each file's attestation back with
   `gh attestation verify --source-digest <commit>`. It finds the draft again
   and refuses it if it points at another commit. It deletes what the draft
   holds, attaches the files with `checksums.txt` last, and compares what the
   draft then holds with what it built, by name, size and sha256.

A refusal is one error line that says what to do next.

### What the draft holds

After step 1 of a run, the draft holds no file, or files of the commit that it
points at. A draft with `checksums.txt` holds all six.

- **The files are deleted by their id**, not replaced by name. A file of another
  version has another name, so replacing by name would leave it beside the new
  ones.
- **They are deleted before the build**, so a build that fails leaves a draft
  without files, not one with the files of an earlier commit.
- **The target is read twice.** When the failed job of an older workflow run is
  run again, it is refused at step 1. A draft that a later push moved during the
  build is refused at step 7.

Two states are outside that rule, and [Check the draft](app-release.md#check-the-draft)
covers both:

- **Before step 1, the draft holds the files of the commit before.** glyph points
  the draft at the new commit, and this action's job starts after that: 22 and
  90 seconds later in the two runs that were timed. So publish only after the
  release run of the commit that the draft points at has succeeded.
- **When every job of an older workflow run is run again, the draft goes back to
  that run's commit.** glyph's job runs first and points the draft at the older
  commit, with the version that it computes there. The action then finds the
  draft at its own commit and attaches that commit's files. The draft agrees
  with itself and is behind `main`, so check that it points at the head of
  `main`.

## Publish

[Releasing a family app](app-release.md) is the procedure: check the draft, ask
the human if the version is a major one, and publish with the same command. The
variables of its commands are used here too, and `app` is the tool's name. Three
things differ for a Go tool:

- **The draft also has to hold the six files.**

  ```sh
  gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name'
  ```

- **There is no formula**, so nothing in the tap has to be compared before the
  publish.
- **The release is checked [by its cask](#check-the-release).**

## The tap

The tool's `update-tap.yml` calls
[the hub's reusable workflow](../.github/workflows/update-tap.yml) with
`cask: <name>`. The header of that file has the caller to copy. The run takes
`<name>.rb` from the published release and writes it to `Casks/<name>.rb` in
[homebrew-tap](https://github.com/akira-toriyama/homebrew-tap), byte for byte.
[`actions/bump-cask`](../actions/bump-cask/bump-cask.sh) checks the release first.
It leaves the tap as it is, and the run ends red, in these cases:

- **A file of the release was built from another commit than the one the tag is
  on.** The draft was then published before the release run of its commit had
  replaced the files. The check is the attestation of each of the six files, read
  with `--source-digest <the tag's commit>`.
- **The release holds no `<name>.rb`.** The draft was published while it held no
  files. Or `cask` in the caller is not the name of the tool: correct it there.
- **The cask does not fit its own release**: another version, a URL that is no
  file of the release, or the sha256 of other bytes.
- **The tap holds a newer version.** The input `allow-downgrade` permits the move.
  The header of the reusable workflow says how to pass it.

A prerelease ends green and changes nothing, and so does a second run for the same
tag. A tap that has no cask of the tool gets its first one the same way.

### Check the release

1. The run of `update-tap.yml` for the tag succeeded:

   ```sh
   gh run list --repo "$repo" --workflow update-tap.yml --limit 1
   ```

2. The tap's cask is the release's. The `diff` prints nothing:

   ```sh
   diff <(gh api "repos/akira-toriyama/homebrew-tap/contents/Casks/$app.rb" -H 'Accept: application/vnd.github.raw') \
        <(gh release download "$tag" --repo "$repo" --pattern "$app.rb" --output -)
   ```

### When `update-tap.yml` fails

The release stays published, and the tap keeps the version before it. The error in
the run's log names the cause and says what to do.

- **A file comes from another commit, or the cask is missing or wrong.** Release the
  next version: land a change that raises the version, and publish its draft after
  the release run of that commit has succeeded. Another run for the same tag is
  refused again. Do not delete the release or its tag
  ([Publish](app-release.md#publish)).
- **A request to GitHub or the push to the tap failed.** Run the workflow again for
  the same tag:

  ```sh
  gh workflow run update-tap.yml --repo "$repo" -f tag="$tag"
  ```

## Verify a file

This command checks that a workflow of the repository built a file of the
release. All six files pass it, `checksums.txt` and the cask included.

```sh
gh attestation verify <file> --repo akira-toriyama/<name>
```

The signer is the repository's own `release.yml` on `main`, because a composite
action runs inside the job that calls it:
`https://github.com/akira-toriyama/<name>/.github/workflows/release.yml@refs/heads/main`.
So the command needs no flag that names this repository.

With `--source-digest <commit>`, the command also fails unless the file was built
from that commit. Step 7 runs it that way on each file before it attaches one, and
`actions/bump-cask` on each file of the published release.

## Raise GoReleaser

The version is one line of
[`action.yml`](../actions/go-release/action.yml), the `version:` of
`goreleaser/goreleaser-action`. Change that line in a pull request. The job
`go-release-test` reads the line and runs the table test with that version, so
the pull request shows whether the new version still builds the same six files.

The change reaches the callers when `v2` moves
([`reusable-versioning.md`](reusable-versioning.md)). Before that, run one caller
with the action at the branch and `dry_run=true`.

## What is tested where

| Where | What |
|---|---|
| [`tests/go-release.test.sh`](../tests/go-release.test.sh), in `go-release-test` | The real script and the action's own configuration through the real GoReleaser, over modules that the test makes. `gh` is a stub, so no case touches GitHub. |
| [`tests/bump-cask.test.sh`](../tests/bump-cask.test.sh), in `bump-cask-test` | The real script of `actions/bump-cask`, over releases and taps that the test makes. `gh` is a stub here too. |
| A caller | The steps of both `action.yml` files and of the reusable `update-tap.yml`: the checkouts, the installs, the attestation, the requests to GitHub and the push to the tap. No job of this repository runs them. |

### Measured in a caller, 2026-12-28

`akira-toriyama/go-release-trial` is an archived repository that was made to run
the action: a tool that prints its version, with the caller above at the branch of
the action, glyph v8.1.2, and the tag `v1.0.0` on its first commit. That caller
gave the permissions of `release` at the workflow level. Each row is one run
there.

| What was done | What the run left | Run |
|---|---|---|
| A commit that raises the version was pushed to `main` | The draft `v1.0.1` pointed at that commit and held the six files. No tag `v1.0.1` existed. | 52290910057 |
| `gh attestation verify` on each of the six files, downloaded from that draft | Exit 0 for each. The signer was `release.yml@refs/heads/main` of the repository, and the source commit was the draft's. | 52290910057 |
| The same commit and version, built on a Mac with the same script | `checksums.txt` and the cask had the same bytes as the runner's. | 52290910057 |
| A commit that raises the version to `v1.1.0` | Six files named `1.1.0`, and none named `1.0.1`. | 52291360028 |
| A commit that does not compile | The run ended red. The draft pointed at that commit and held no file. | 52292253623 |
| A commit that makes the next version `v2.0.0`, with a module path without `/v2` | The run ended red before the build, with the path to move the module to. The draft held no file. | 52292818331 |
| A commit that moves the module path to `/v2` | Six files named `2.0.0`. | 52293082502 |
| The failed job of run 52292818331, run again after that | Red at step 1: the draft pointed at the later commit. The draft's files stayed as they were. | 52292818331, attempt 2 |
| Every job of run 52292512557, an older green run, run again | glyph pointed the draft back at that run's commit and named it `v1.1.0`. The action attached that commit's files, with the bytes of the first attempt. | 52292512557, attempt 2 |
| `dry_run=true`, dispatched from a branch | Green. The draft's target, its time and each file's sha256 were unchanged, and GitHub held no attestation for the four archives of that commit. | 52294640988 |
| A pull request, with a token that had `contents: read` and `metadata: read` | The snapshot `1.0.0-SNAPSHOT-327bbcf` was built and checked. | 52296275960 |
| GoReleaser 2.20.7 on the runner, with the action's configuration and no stated name, on a module path that ends in `/v2` | `project_name: v2`, and `couldn't find main file: stat cmd/v2`. | 52296276129 |

### Measured after a publish, 2026-12-28

The same repository, with immutable releases enabled and the caller of
`update-tap.yml` at the branch that added `cask`. Its input `tap` names
`akira-toriyama/homebrew-go-release-trial`, a tap that was made for this and is
archived too. Each run is one of `go-release-trial`.

| What was done | What it left | Run |
|---|---|---|
| The draft `v2.0.0` was published, and the tap held no cask | The release was immutable, its tag was on the draft's target, and none of its six files was newer than the publish. The tap got the cask 26 seconds after the publish, with the bytes of the release's file. Without a token, the four URLs in it answered 200, and each file had the sha256 that the cask and `checksums.txt` give. | 52307988644 |
| `gh attestation verify` on each of the six files, downloaded from that release | Exit 0 for each. | |
| The target of the draft `v2.0.1` was moved to the next commit by hand, its files stayed, and it was published | Red, with both commits in the error. The tap stayed at `v2.0.0`. | 52308458167 |
| A commit that raises the version was pushed, and the draft `v2.0.2` was published after its release run | The tap went from `v2.0.0` to `v2.0.2`. | 52308860919 |
| The caller was dispatched again without a tag | It took `v2.0.2`, the latest release, and pushed nothing. | 52308999580 |
| The caller was dispatched with `v2.0.0` | Red, because the tap held `v2.0.2`. | 52309112090 |
| The same with `allow-downgrade: true`, from a temporary branch | The tap went back to `v2.0.0`. | 52309302355 |
| `v2.1.0-rc.1` was published as a prerelease | Green. The tap stayed at `v2.0.2`. | 52309219774 |
| The caller was dispatched with a tag whose release was still a draft | Red, with the advice to publish it. | 52306862721 |
| A caller with `formula`, first without and then with `formula-source` | The tap's formula went to `v1.0.0`, then to `v2.0.0`. | 52306723117, 52308154750 |
