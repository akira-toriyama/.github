# Releasing a family app

A release of chord, facet, glance, halo, perch or wand has one manual step:
publishing the draft release. A major version needs a human's approval first; a
minor or a patch does not. The workflows do the rest. sill releases the same way,
without a Homebrew formula.

| Stage | Starts with | What happens |
|---|---|---|
| Draft | a push to `main` | The app's `release.yml` calls [glyph's reusable workflow](https://github.com/akira-toriyama/glyph/blob/main/.github/workflows/release.yml). It computes the version and the notes from the commits, points the draft at the pushed commit, builds the app and attaches it. |
| Publish | the command [below](#publish) | GitHub creates the tag on the commit that the draft points at. |
| Tap | the published release | The app's `update-tap.yml` calls [the hub's reusable workflow](../.github/workflows/update-tap.yml), which copies the app's formula to [homebrew-tap](https://github.com/akira-toriyama/homebrew-tap). |
| Formula CI | the commit in the tap | The tap's [`formula.yml`](https://github.com/akira-toriyama/homebrew-tap/blob/main/.github/workflows/formula.yml) installs, tests and audits the formula, once with CommandLineTools alone and once with the newest Xcode. |

No commit raises a version number. `package.sh` and `build.sh` stamp the draft's
tag, which the release workflow passes as `RELEASE_TAG`, and the formula stamps
the version in its `url`. There is no draft while no commit since the last
release carries a version bump.

## Check the draft

The commands on this page read these variables:

```sh
app=facet
tag=v10.0.0
repo=akira-toriyama/$app
```

```sh
gh release list --repo "$repo" --limit 2        # the draft and the last release
gh api "repos/$repo/commits/main" --jq .sha     # the head of main
gh run list --repo "$repo" --workflow release.yml --branch main --event push \
  --limit 1 --json headSha,status,conclusion
gh release view "$tag" --repo "$repo" --json targetCommitish,assets,body
```

The draft is ready when all of these hold:

- **`targetCommitish` is the head of `main`.** The tag goes on that commit, so an
  older one releases an older tree.
- **The Release run of that commit succeeded.** The run updates the draft before
  it builds the app. After a failed build, the draft points at the new commit and
  holds the app of an earlier commit, or none.
- **The notes describe the release.** [Edit the notes](#edit-the-notes) otherwise.
- **The tap's formula holds no edit of its own.** Run the `diff` of
  [Check the release](#check-the-release) with the tag of the last release. A
  difference other than `url` and `sha256` is an edit made in the tap. Move it
  into the [source](#change-the-formula) before you publish, or `update-tap.yml`
  refuses the copy.

A dry run computes the version and the notes and builds the app without touching
the draft, from any branch. The summary of the run shows the result:

```sh
gh workflow run release.yml --repo "$repo" --ref <branch> -f dry_run=true
```

### Edit the notes

Write above the `<!-- glyph: … -->` line. glyph rewrites everything below it on
every push to `main`
([glyph's README, step 5](https://github.com/akira-toriyama/glyph#getting-started-in-your-repository)).

```sh
gh release view "$tag" --repo "$repo" --json body --jq .body > notes.md
gh release edit "$tag" --repo "$repo" --notes-file notes.md
```

A direct `PATCH` of the draft through `gh api` must send `tag_name` along with
`body`. With `body` alone, GitHub changes the draft's tag name to
`untagged-<hash>`. Sending `tag_name` puts it back. `gh release edit` always sends
the tag name. All three were measured on a draft in `glyph-livefire` on
2026-12-24.

## Publish

**Publish a minor or a patch without asking**, once
[the draft is ready](#check-the-draft), and report the version and the pull
requests that it released afterwards. The user decided this on 2026-12-30, for
every repository: glyph computes the version from the commits.

**For a major version, ask the human** to approve the version together with the
list of pull requests that it releases. In an agent team, the lead asks. One
approval covers one version of one app.

This command prints the commits since the last release. The line of a merged
pull request ends with its number. A commit pushed without a pull request, such
as one from fleet-sync, has no number, so list it by its hash.

```sh
last=v9.0.1                                     # the tag of the last release
gh api --paginate "repos/$repo/compare/$last...main" \
  --jq '.commits[] | "\(.sha[0:7]) \(.commit.message | split("\n")[0])"'
```

The question names the version and the whole list, for example:

> Publish perch v7.0.0? It releases #240 (overlays drawn with sill's pills), #241
> (held keys), #242 (overlay speed), #243 (documentation) and 7c0a5eb (fleet-sync,
> `commit-lint.yml`).

The list may also hold a pull request that is still open, to include if it is
merged before the publish.

The approval is for that version and that list, not for a commit. A merge to
`main` rewrites the draft, so [check the draft](#check-the-draft) again right
before you publish, and print the commits again:

- **Publish without asking again** when the version is the approved one and every
  commit is on the approved list or changes documentation only. The draft may
  point at another commit than it did at the approval.
- **Ask again** when the version is another one, or when a commit that is not on
  the approved list changes anything but documentation.

This command prints the files that a commit changes:

```sh
gh api "repos/$repo/commits/<sha>" --jq '.files[].filename'
```

Publish the draft:

```sh
gh release edit "$tag" --repo "$repo" --draft=false
```

Never delete a published release or its tag. Correct a bad release with the next
one. Where the repository carries `immutable-releases` in
[`repos.toml`](../repos.toml), a published release is immutable, and deleting it
makes its version unusable for good
([Immutable releases](repo-settings.md#immutable-releases--enabled-hardened)).

## Check the release

1. The run of `update-tap.yml` for the tag succeeded:

   ```sh
   gh run list --repo "$repo" --workflow update-tap.yml --limit 1
   ```

2. The tap's formula is the app's formula at the tag. The `diff` prints the `url`
   and `sha256` lines and nothing else, and the tap's `sha256` is the hash that
   the last command prints:

   ```sh
   formula() { gh api "repos/$1/contents/$2" -H 'Accept: application/vnd.github.raw'; }
   diff <(formula akira-toriyama/homebrew-tap "Formula/$app.rb") \
        <(formula "$repo" "packaging/homebrew/$app.rb?ref=$tag")
   curl -fsSL "https://github.com/$repo/archive/refs/tags/$tag.tar.gz" | shasum -a 256
   ```

3. The tap's CI is green on the commit that changed the formula:

   ```sh
   bump=$(gh api "repos/akira-toriyama/homebrew-tap/commits?path=Formula/$app.rb&per_page=1" --jq '.[0].sha')
   cifail wait --repo akira-toriyama/homebrew-tap --sha "$bump" --timeout 30m
   ```

   No CI of the app runs `brew`, so this run is the first to install the release
   through its formula. When it is red, it opens the issue
   `formula red on main: <app>` in the tap. The next green run closes the issue.

## When `update-tap.yml` fails

The release stays published, and the tap keeps the previous version. The error in
the run's log names the cause.

- **The copy was refused because of an edit made in the tap.** The log prints the
  edit. Move it into the [source](#change-the-formula) and release again. Another
  run for the same tag is refused again.
- **A download or the push to the tap failed.** Run the workflow again for the
  same tag. The run changes nothing when the tap already holds that tag's formula.

  ```sh
  gh workflow run update-tap.yml --repo "$repo" -f tag="$tag"
  ```

To move the tap back to an older release, or to drop an edit made in the tap, use
the inputs `allow-downgrade` and `discard-tap-edits` of the reusable workflow.
Its [header](../.github/workflows/update-tap.yml) says how to pass them.

## Change the formula

Change `packaging/homebrew/<app>.rb` in the app's repository. The tap's
`Formula/<app>.rb` is a copy of that file, so do not edit it. `update-tap.yml`
reads the file from the release's tag, so a change reaches the tap with the app's
next release. A change to the formula alone ships as a patch release: give its
commit the `~` sigil.

The file holds placeholders for `url` and `sha256`, because the hash is computed
from the tarball that contains the file. `update-tap.yml` fills in both values in
the copy.

## What differs in one repository

| Repository | Difference |
|---|---|
| glance | Its `update-tap.yml` runs on `released`, not on `published`, so a prerelease does not reach the tap. In the other five apps it does. The comment in [glance's `update-tap.yml`](https://github.com/akira-toriyama/glance/blob/main/.github/workflows/update-tap.yml) gives the reason. The release holds the bare binary and its `sha256` file instead of a zipped app. |
| sill | The release holds no build, and sill has no formula, so the work ends with the publish. The tag is what the apps' `Package.swift` files pin. |
