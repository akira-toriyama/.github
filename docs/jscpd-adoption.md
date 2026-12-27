# jscpd — an on-demand measuring tool, not a CI gate

**Decision (2026-08-16, t-x13w; confirmed on 2026-12-27 with jscpd 5.4.4,
t-cj3q): jscpd stays an on-demand tool. No hub reusable, no fleet caller stub,
no standing CI gate anywhere.** Run it when you want a number; do not wire it
into anything that turns red.

## The command

```sh
npx jscpd@5.4.4 . --min-tokens 100 --similarity=0.8 --fail-on-empty \
  --ignore '**/.git/**,**/.claude/**,**/docs/superpowers/plans/**,**/node_modules/**,**/pnpm-lock.yaml,**/Package.resolved,**/go.sum'
```

To list only the clones that a branch added, append:

```sh
  --baseline-from-ref "$(git merge-base origin/main HEAD)" --new-only
```

dotfiles puts this command on `PATH` as `jscpd-check`, whose option
`--since origin/main` gives the second form
([`packages.nix`](https://github.com/akira-toriyama/dotfiles/blob/main/home/modules/packages.nix)).
The version and the ignore list there change together with this page.

- **Pin the exact version.** The official composite action is rejected: its
  installer is `curl | bash` with no integrity verification, its `version`
  input defaults to `latest`, and its internal actions are tag-pinned.
- **`--min-tokens 100`.** At the default 50, Go table-test boilerplate rings
  in every Go repo.
- **`--similarity=0.8`** reports two functions with the same structure as a
  `similar` clone. `--min-tokens` does not limit these pairs: the limit is
  `--min-nodes`, 20 syntax-tree nodes by default. The 17 pairs in `quern` at
  `a0375df` have 22 to 66 tokens. Test files, shell and Nix are left out.
- **`--fail-on-empty`** exits 1 when jscpd analyses no file. Without it, such
  a scan prints a warning and exits 0.
- **The merge base, not `origin/main`.** When `origin/main` has removed a copy
  since the branch left it, a comparison with `origin/main` itself lists that
  copy as new.
- **The ignore list is load-bearing.** `docs/superpowers/plans/**` is the
  house practice of pasting implementation verbatim into plan documents — it
  accounts for 70–100% of strict clones in 6 repos (sill, cifail, vista,
  swift-toml-edit among them) and makes any un-ignored number meaningless.
  `.claude/**` excludes embedded worktrees (a second checkout of the repo
  inside itself — furrow measured 49% raw because of one). Add `**/report/**`
  when you use a file reporter such as `json`: it writes to `report/` INSIDE
  the scan tree, and the next run counts that file.
- **Per-repo waivers** on top of the baseline: canon `keymap-drawer/**`
  (generated SVG, self-similar by construction) and chord
  `config.schema.json` + `docs/schema/**` (versioned schema snapshots —
  similarity is the point).

## Why not a gate

A gate would be `--fail-on-new-clones` against the merge base. `--threshold`
is one percentage over the whole scan: at the fleet's real levels (0.1–0.8%
after noise), an achievable value stops nothing, and a tight one turns red on
unrelated growth.

Measured with jscpd 5.4.4 on 2026-12-27 (t-cj3q):

1. **It does not name the copy that caused a bug.** The fleet has one recorded
   bug that duplication caused: `IsAncestor` in glyph read git's exit status
   before the context
   ([glyph#57](https://github.com/akira-toriyama/glyph/pull/57), `12f516d`).
   Compared with the parent of that commit, jscpd exits 1, but the pair it
   names is `run` and `runStdin`, which are both correct (0.84). `IsAncestor`
   and `run` score 0.54. With `--similarity=0.5` that pair is one of the 19
   `similar` pairs in glyph at that commit; at `9a371d9` there are 51.
2. **An edit to an old clone turns it red.** Renaming one local variable in
   `quern`'s `inferred` (`internal/bind/expr.go` at `a0375df`), which has an
   old copy in `internal/exec/dropped.go`, makes jscpd exit 1 with one new
   clone.
3. **What it finds is small.** In the last 405 merges of seven repositories,
   14 merges added a clone, 10 of them in `quern`. They added 29 clones, all
   of 14 lines or fewer. The count leaves out the merges that reason 2 turns
   red, so a gate would be red more often than that.
4. **In prose it finds almost nothing to fix.** In the last 523 merges of nine
   repositories, English Markdown gained two clones, and neither needed a fix.
   In Japanese at 25 tokens, 22 of 24 clones were URLs or stock references. No
   setting reports a paraphrase, or one text in Japanese and in English.

Two reasons from August 2026 do not hold for 5.4.4. Version 5.0.15 had no
baseline, and it exited 0 for a path that does not exist. 5.4.4 has
`--baseline-from-ref`, and exits 1 for such a path. One still
holds: jscpd only warns about a misspelled key in a config file, and exits 0. A
gate would pass its settings as flags, because an unknown flag exits 2.

## What would reverse this

- **A gate, in that repository only:** duplication causes another bug, and
  jscpd, run on the commit that brought the copy in, exits 1 and names the
  broken copy itself. The gate is then a reusable of its own, not a step of
  `go-ci.yml`.
- **No tool at all, `jscpd-check` included:** two cleanup passes over the
  output of jscpd produce no task.

## Fleet measurements (2026-08-16, jscpd 5.0.15, 28 of ~35 repos)

This is one sweep, made with 5.0.15, without `--similarity` and with
`**/report/**` also ignored. Numbers from the command above are not comparable
with it.

Raw top offenders were all artifacts, not code smell:

| repo | strict dup% | what it actually was | after baseline ignore |
|---|---|---|---|
| furrow | 49.45 | embedded worktree under `.claude/worktrees/` | 0.76 |
| canon | 17.25 | generated `keymap-drawer/imprint.svg`, 100% self-similar | 18.50 (waiver) |
| cifail | 9.32 | one plan doc pasting the implementation verbatim | 0.00 |
| swift-toml-edit | 5.39 | plan-doc self-copy | 0.14 |
| chord | 4.92 | `docs/schema/*.v{1,3,4}.json` version snapshots | 5.03 (waiver) |
| vista | 2.67 | plan doc ↔ `src-tauri/src/*.rs` | 0.00 |

After noise removal, **sill was the only repo with human-fixable duplication**
(whole-repo 1.80% / 48 clones; `Tests/` alone 4.78% / 36 clones). The ten Go
repos measured 0.13–0.81% strict — no production signal. halo, capsule,
zmk-keyboards, prmap: zero. The same version and settings give sill 0.34% / 18
clones at `cf3ef28` (2026-12-27).

Verification status: the original sweep ran on local checkouts (some on topic
branches / behind main). Re-verified on fresh clones 2026-08-16: sill 1.80% /
48 clones and `Tests/` 4.78% / 36 clones (exact match), cifail 0.00 after
baseline ignore (exact match), pare 0.81% vs 0.64% originally (one clone
either way — same conclusion).
