# Which `facet`, `wand`, `perch`, `chord` or `glance` a shell runs

Each of these five commands has one owner per machine, and an install script never replaces
another owner's command:

| Machine | Owner of the command | What it runs |
|---|---|---|
| The maintainer's Mac | a `sourceBuiltCLI` wrapper in dotfiles' [`home/modules/packages.nix`](https://github.com/akira-toriyama/dotfiles/blob/main/home/modules/packages.nix) | the clone's `origin/main`, built into `~/.cache/<name>` |
| A machine that installed the Homebrew formula | Homebrew's link in `/opt/homebrew/bin` | the released version |
| A machine with only a checkout | the repo's install script | the last build in that checkout |

halo has no command on PATH.

Homebrew's directory comes before the wrapper's on the maintainer's PATH. Installing one of the
five formulas there makes the released version the command again.

## The wrapper builds `origin/main`, not the checkout

Several sessions share a clone, and any of them can leave a feature branch checked out. A wrapper
that built the working tree would run that branch in every other session. The wrapper never
fetches, so a merged change reaches the command after the next `git fetch` in the clone.

- The first call after `origin/main` has moved waits for the build. A call made during that build
  runs the previous build.
- When the build fails and a previous build exists, the wrapper warns and runs that one.
- To run a branch, call the build by its path: `.build/release/<name>`, or the executable inside
  the `.app` bundle.

## The wrapper does not replace the app

glance is only a command. The other four are also apps, and the wrapper runs their bare executable
as a client of the running app. The app starts from its signed `.app` bundle, because macOS ties
the Accessibility permission to the signature. The command and the app can therefore be different
versions. Build and start the bundle again when a command needs a newer app.

## The install scripts yield

`install-cli.sh` (facet, wand, perch), `scripts/install-cli.sh` (chord) and `install.sh` (glance)
write to a directory that comes before the wrapper's on the maintainer's PATH. Each one looks for
another command of its name first. When it finds one, it prints that command's path, writes
nothing and exits 0. perch's `run.sh` runs its `install-cli.sh` after every build.

A new app repo with a command on PATH needs both halves: a line in `packages.nix`, and an install
script that yields.

## Measurements

On the maintainer's Mac, 2026-12-22, with a load average between 26 and 60 on 12 cores:

- With nothing to build, `facet --version` through the wrapper took 31.1 ms (median of 40 runs).
  chord runs `facet view --open tree` on a hotkey, so the wrapper compares its last build with
  git's ref files and starts no other process. In a copy of the wrapper that runs `true` instead
  of the build, that took 15.0 ms, and asking git took 93.2 ms (medians of 60 runs).
- The first build took 50 s (glance) to 235 s (wand). A facet build across one merge took 56 s,
  and a call made during it returned in 0.18 s.
- [dotfiles#519](https://github.com/akira-toriyama/dotfiles/pull/519) has the full table. The pull
  requests of the install scripts list which command runs after each script, for seven states:
  [facet#524](https://github.com/akira-toriyama/facet/pull/524),
  [wand#276](https://github.com/akira-toriyama/wand/pull/276),
  [perch#225](https://github.com/akira-toriyama/perch/pull/225),
  [chord#265](https://github.com/akira-toriyama/chord/pull/265),
  [glance#111](https://github.com/akira-toriyama/glance/pull/111).
