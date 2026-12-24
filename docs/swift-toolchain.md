# Swift toolchain: the dev Mac, capsule and CI

On the dev Mac, `swift build` and `swift test` run on the Xcode that is
selected there, and neither needs a wrapper script or a `DEVELOPER_DIR`. CI
also builds each package with CommandLineTools alone and with a newer Xcode,
and a merge needs both to pass. This page covers chord, facet, glance, halo,
perch, sill, swift-toml-edit and wand.

## The two ends of the range

A package must build on both of these:

- **CommandLineTools alone**, the oldest end. The Homebrew formulae build from
  source and do not require Xcode, so a user's Mac may have nothing else.
  CommandLineTools gives `swift test` no XCTest or Swift Testing, so it runs no
  tests. It also lacks the macro plugins that Xcode carries. Code that expands
  SwiftUI's `@Entry` or `#Preview` therefore builds with Xcode and fails with
  CommandLineTools, even when both have the same Swift version.
- **The newest stable Xcode**, the other end. wand v10.1.0 built under Swift
  6.3.3 and failed to build under Swift 6.4.2.

## What runs where

| Where | Toolchain | Set in | Version on 2026-12-22 |
|---|---|---|---|
| Dev Mac | the selected Xcode | dotfiles, [`run_onchange_after_install-xcode.sh`](https://github.com/akira-toriyama/dotfiles/blob/main/chezmoi/run_onchange_after_install-xcode.sh) | Xcode 27.2, Swift 6.4.2 |
| Dev Mac, on request | CommandLineTools | the [command below](#build-with-commandlinetools-alone) | 26.6, Swift 6.3.3 |
| [capsule](https://github.com/akira-toriyama/capsule)'s `make verify` | the selected Xcode of the Mac it runs on; the VM has no toolchain | `verify.sh`, which writes the versions to `artifacts/<name>/toolchain.txt` | as the dev Mac |
| CI, `build` (`test-macos` in swift-toml-edit) | the newest stable Xcode on `macos-26` for the release build and the tests, then CommandLineTools alone for a debug build | [`actions/swift-build`](../actions/swift-build/action.yml) | Xcode 26.6, then CommandLineTools; Swift 6.3.3 in both |
| CI, `swift-latest / swift-latest` | the newest stable Xcode on `xcode-27`, release build and tests | [`swift-latest.yml`](../.github/workflows/swift-latest.yml) | Xcode 27.3, Swift 6.4.4 |
| CI, `bite / bite` | the newest stable Xcode on `macos-26` | [`swift-bite.yml`](../.github/workflows/swift-bite.yml) | Xcode 26.6, Swift 6.3.3 |
| CI of [homebrew-tap](https://github.com/akira-toriyama/homebrew-tap), `<formula> (clt)` and `<formula> (xcode-27)` | CommandLineTools on `macos-26`, and the newest stable Xcode on `xcode-27` | `.github/workflows/formula.yml` there | Swift 6.3.3, and Xcode 27.3 with Swift 6.4.4 |

The three CI checks of the Swift repos are required checks in all eight. A CI
job pins the runner label, not the Xcode version, so the version changes when
GitHub updates the image. The job's log has the version, in its
`Show toolchain` step or in the output of `setup-xcode`.

**The CommandLineTools build runs on every pull request.** It starts from a cache
of its own, keyed on the toolchain, `Package.swift` and `Package.resolved`. A
push to `main` skips it when the cache has that exact key, because an earlier
push built the same dependencies and passed. Two pull requests that are each
green, and that need a macro only together, therefore pass on `main`, and the
next pull request fails (measured 2026-12-24 on throwaway branches of wand).

sill commits no `Package.resolved`, so a new release of swift-markdown, which its
`Package.swift` takes by range, does not change that key. SwiftPM keeps the
version it finds in a restored cache (measured 2026-12-24 on a local package), so
a green `build` in sill can mean an older swift-markdown.

**`swift-latest` builds nothing when the change cannot affect it.** The job
`swift-latest / scope` compares the change on `ubuntu-latest` first. The macOS
job is skipped, and its required check passes, in two cases:

- **A pull request that changes only files that neither the build nor the tests
  read**: `.github/` except the caller `swift-latest.yml`, `*.md` outside
  `Sources/` and `Tests/`, and `LICENSE*`, `glyph.toml` and `.vale.ini` at the
  root. The job still runs when the package's code or scripts name the changed
  file, even in a comment, because some tests read a document.
- **A push to `main` that leaves `Package.swift`, `Package.resolved` and the
  caller as they were.** The pull request already checked the change. A push
  that changes one of them runs it again, to save the SwiftPM cache that later
  pull requests start from.

The log and the summary of `scope` give the reason for each answer. The rules
are in [`swift-scope.sh`](../actions/swift-scope/swift-scope.sh), and
[`tests/swift-scope.test.sh`](../tests/swift-scope.test.sh) pins them. A test
that finds a document without naming it, for example by listing `docs/`, needs a
new rule there: the script searches for the file name. No test in the eight
repos does that (measured 2026-12-24).

**The dev Mac can be behind CI.** The dotfiles script installs the newest Xcode
only when `/Applications` has none, and it never updates one. When
`swift-latest` fails on code that builds locally, compare `swift --version`
with the log first. `xcodes install --latest --experimental-unxip --select`
updates the dev Mac. A human runs it, because it can ask for an Apple ID.

## On the dev Mac

```sh
swift build    # compiles the products, not the test targets
swift test     # compiles and runs the tests
```

A green `swift build` says nothing about whether the tests compile, on Xcode
and on CommandLineTools alike (measured 2026-12-22 on a package whose test
target has a type error).

### Build with CommandLineTools alone

```sh
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift build --scratch-path .build/clt
```

Run it before you push a change that adds or updates a dependency, or that
starts to use a macro. For any other change, the `build` job in CI is enough.

Keep the separate scratch path. With both toolchains in `.build`, each build
points the link `.build/debug` at its own products, so `.build/debug/<app>`
becomes the binary of whichever toolchain built last (measured 2026-12-22,
Xcode 27.2 and CommandLineTools 26.6). Every repo's `.gitignore` already covers
`.build/clt`.

### `no such module 'XCTest'`

`swift test` prints this, or the same line for `Testing`, when CommandLineTools
is the selected toolchain. `xcode-select -p` shows the selection. Run the one
command on the installed Xcode:

```sh
DEVELOPER_DIR=/Applications/Xcode-<version>.app/Contents/Developer swift test
```

The dotfiles script installs Xcode with `xcodes`, which puts the version in the
name, so there is no `/Applications/Xcode.app`.
An agent does not change the selection itself: it applies to every session on
the Mac. A human changes it with `xcodes select <version>`.

On a Mac with no Xcode at all, no test runs, and CI is the first run of any test
written there. A report from such a Mac says so.
