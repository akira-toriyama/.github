# go-deadcode — a function that no binary reaches fails CI

`go-ci.yml` runs this gate for a caller that sets `deadcode: true`. It fails when the
repo's shipping code holds a function that none of its binaries can reach: only tests
call it, only other dead functions call it, or nothing does.

Such a function keeps its tests green and gets maintained, and no user ever runs it.
golangci-lint's `unused` misses most of them, because it counts a test as a use and leaves
exported functions alone (measured with v2.14.0 on 2026-12-27). Three repos had some. The gate finds these on the commits
named here (replayed on 2026-12-27):

| Repo and commit | Dead functions |
|---|---|
| glyph `a189ebf` (2026-08-17) | 14 |
| furrow `051a6ec` (2026-10-14) | 4 |
| cifail `a9b7382` (2026-12-15) | 1 |

## What it judges

The gate gives [`deadcode`](https://pkg.go.dev/golang.org/x/tools/cmd/deadcode) every
main package of the module. `deadcode` starts at each `main` and `init`, follows the
calls, and reports the functions of this module that it does not come to.

- **Only packages that a binary imports, directly or not.** A package that only tests
  import would be reported function by function: `deadcode ./...` finds 55 dead
  functions in furrow, and the gate finds 1 (2026-12-27).
- **Without `deadcode -test`**, which starts at the tests too. A function that only a
  test calls is alive for it, and it reports none of the functions in the table above.
- **The Linux files, on every host.** So a run on a Mac gives the verdict of CI.
- **Not** functions in generated files, and not an empty unexported method that marks
  the types of an interface. `deadcode` leaves both out by itself.

## When it finds something

Each finding is an annotation on the function. There are three ways out:

1. **Delete it**, and the tests that call nothing else.
2. **Move it to a `_test.go` file**, when the tests of its own package need it.
3. **List it** in `.github/deadcode-allow.txt`, when it has to stay.

```text
# <file> <function>  # <reason>
internal/clock/clock.go SetClock  # the tests of three packages set the clock
```

The file and the name are written as the finding prints them, a method as
`Type.Method`. The reason is required. **A line whose function is not dead is a finding
too**, so the list holds only what it still excuses.

These have to be listed:

- A function that the tests of several packages share. A `_test.go` file exports
  nothing to another package.
- A method that an interface requires and nothing calls. The type needs it to compile.
- A function that only the files of another platform call, such as `x_darwin.go`.
- A function that is called only through a `//go:linkname` directive. `deadcode` does not
  follow one.

A listed function does not make the functions it calls alive. Each of those needs a line
of its own.

## What it does not see

- A whole package that no binary imports. The gate cannot tell a helper package for
  tests from one that lost its last user.
- A call that never runs, such as one behind a condition that is always false.
- An exported method that nothing calls, when a binary converts its type to an interface,
  for example to print a value. `deadcode` counts the method as reachable, because
  reflection could call it (measured with v0.54.0 on 2026-12-27).
- Types, constants, variables and struct fields.

## Turning it on

```yaml
# .github/workflows/build.yml, in the ci: job
with:
  deadcode: true
```

First run the gate at the root of the repo, with a checkout of this repository beside it:

```sh
bash ../.github/actions/go-deadcode/go-deadcode.sh
```

It exits 0 for a pass, 1 for a finding and 2 when it cannot judge. A module without a
main package is exit 2, because a pass there would say nothing.

The gate is the last step of the `ci / test` job, on the Linux runner only. Where that
check is required, a finding blocks the merge.

## Fired at GitHub

Stage 2 of the [fleet-change policy](fleet-change-policy.md), on 2026-12-27, in
[glyph-livefire#301](https://github.com/akira-toriyama/glyph-livefire/pull/301), which was
closed without merging. `main` there imports a package and calls one of its five
functions. The caller pinned `go-ci.yml` to two commits of
[.github#402](https://github.com/akira-toriyama/.github/pull/402): `cda1acb` for the first
two rows, `dbdd9a0` for the rest. A second job called the same `go-ci.yml` without the
input.

| Case | Run | The step |
|---|---|---|
| Four dead functions, no list | [52078226874](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52078226874) | red, one annotation on each function |
| The four are listed | [52078274767](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52078274767) | green, `4 dead function(s), 4 line(s)` |
| `main` calls `Title` in place of `Greet` | [52079325230](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52079325230) | red twice: the line of `Title` is stale, and `Greet` is dead |
| `Greet` listed in place of `Title` | [52079369291](https://github.com/akira-toriyama/glyph-livefire/actions/runs/52079369291) | green |

In each of the four runs the job without the input skipped the step and was green, and
golangci-lint, with `unused` on, passed in both jobs. The step took 9 to 11 seconds.

## The version of `deadcode`

[`actions/go-deadcode/go.mod`](../actions/go-deadcode/go.mod) pins it, and Dependabot
moves the pin. The gate builds `deadcode` with `GOTOOLCHAIN=auto`, because `x/tools`
v0.54.0 needs Go 1.26 and pare is on Go 1.25. Only that build uses the newer Go. On a
Mac with Go 1.25.11 and an empty module cache, the gate took 21 seconds on pare, the
download of Go 1.26.0 included, and 1.2 seconds the second time (2026-12-27).

## Where it lives

| | |
|---|---|
| [`actions/go-deadcode/go-deadcode.sh`](../actions/go-deadcode/go-deadcode.sh) | the gate |
| [`actions/go-deadcode/action.yml`](../actions/go-deadcode/action.yml) | the composite |
| [`.github/workflows/go-ci.yml`](../.github/workflows/go-ci.yml) | the reusable that callers pin |
| [`tests/go-deadcode.test.sh`](../tests/go-deadcode.test.sh) | the case table, each case a throwaway module |
