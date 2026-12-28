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
permissions:
  contents: write
  pull-requests: read
jobs:
  release:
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
  gives it. Its `install-notes` input adds the install instructions to the notes.
- **`assets`** is one step. The action checks the repository out itself.
- **The `if:`** skips the job when no commit since the last release raises the
  version. glyph's `next` is then empty, and there is no draft.
- **The permissions** are the job's own: `contents: write` reads the draft and
  attaches the files, and `id-token: write` with `attestations: write` signs and
  stores the attestation. The permissions of glyph's reusable stay as they are.
- **`concurrency`** makes a run attach its files before the next run moves the
  draft.

With `dry_run=true`, glyph computes the version and writes nothing, and the action
builds and checks and writes nothing: no attestation, and no change to a draft.

### In a repository's CI

The same build runs on a pull request with a token that can only read. With an
empty `tag`, GoReleaser builds a snapshot, whose version is the last tag's with
`-SNAPSHOT-` and the short commit after it.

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
| `cmd/<name>/` | The main package. `<name>` is the repository's name, and the name of the binary, of the archives and of the cask. |
| The package `internal/version`, with the string variables `Version`, `Commit` and `Date` | The linker sets them to the version without its `v`, the full commit, and the date of the commit. |
| `<name> --version` | The action runs the built binary. Its first line must hold the version and at least the first 7 characters of the commit. |
| `LICENSE` and `README.md` at the root | Every archive holds both. |
| A description, on GitHub | It is the cask's `desc`. Without one, nothing is built, and the error gives the command that sets it. |

Three of these have a reason that the files do not show:

- **The name is stated to GoReleaser.** Left to itself, GoReleaser 2.20.7 takes
  the last element of the module path, so it names a module whose path ends in
  `/v2` "v2" and looks for `cmd/v2`. The table test builds such a module.
- **The description is the repository's**, so that no file holds a second wording
  of it.
- **Every date in a build is the commit's.** One commit and one version give the
  same bytes on every build, which the table test checks with two builds.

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
- **The target is read twice.** A second run of an older workflow run is refused
  at step 1. A draft that a later push moved during the build is refused at
  step 7.

Before step 1, the draft can hold the files of an earlier commit: glyph points
the draft at the new commit before this action starts. So the rule of
[Check the draft](app-release.md#check-the-draft) holds here too: publish only
after the release run of the commit that the draft points at has succeeded.

## Publish

[Releasing a family app](app-release.md) is the procedure: check the draft, ask
the human, and publish with the same command. Two things differ for a Go tool:

- **The draft also has to hold the six files.**

  ```sh
  gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name'
  ```

- **The cask is a file of the release.** The repository holds no formula and no
  `update-tap.yml`, and this action writes nothing to the tap.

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
| A caller | The steps of `action.yml` itself: the checkout, the installs, the attestation, and the requests to GitHub. No job of this repository runs them. |
