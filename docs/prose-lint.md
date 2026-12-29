# Prose lint — Vale for English Markdown, textlint for Japanese

**Decision (2026-12-15, t-d6hq; the user chose each point below): Vale checks
the committed English Markdown of every repo.** fleet-sync gives each repo the
configuration described under [The configuration](#the-configuration), and the
hub lints itself with its own copies (`self-vale.yml`).
Japanese has [its own section](#japanese-textlint) below: textlint checks the
documents written for Claude, and the Markdown of one private repository.

## The decisions

| # | Point | Decision | Why |
|---|---|---|---|
| 1 | Tool per language | Vale for English. textlint for Japanese | Vale does not split Japanese into sentences or words. textlint's English rules were slower and its default term list fights the house style (see Measurements). |
| 2 | Files | Committed `*.md` only, without the documents written for Claude and the glossaries. The documents for Claude are every `CLAUDE.md`, every `.claude` folder, and `chezmoi/private_dot_claude` in dotfiles (the user chose this on 2026-12-17, t-3jna). The glossaries are every `.headword` folder, which the [`headword`](https://github.com/akira-toriyama/headword) CLI reads (2026-12-29, t-w5gf) | Task bodies drew 18,846 textlint findings with quotations removed, and the rules quiet enough to ship found 4 real problems. Spelling in code comments flagged identifiers. glyph already lints commit subjects. The documents for Claude are written in Japanese (t-3jna), and so are the glossaries (the user chose this on 2026-12-29). Vale checks English (decision 1). |
| 3 | Distribution | A hub reusable plus a thin caller in [`fleet/`](../fleet/) that fleet-sync copies to every repo (the `taplo` shape). The caller runs on pull requests and pushes that change `**/*.md` | Every repo has English Markdown, so no repo gets a dead caller. |
| 4 | Where the rules live | fleet-sync copies `.vale.ini` and the shared style into every repo, as it copies zizmor's config. The canonical copy is in `fleet/`. A repo's own vocabulary is a file that fleet-sync never writes | Claude Code can run `vale <file>` in any checkout, a cloud session included, with no setup. Vale finds `.vale.ini` by walking up from the working directory. |
| 5 | Failing | Every shipped rule is `error`, so a finding turns CI red. A rule that fires on the current docs ships only after they reach zero findings | `cifail` reads failed runs only. A warning on a green run never reaches the agent that waits on CI. |
| 6 | Dependency | The reusable pins Vale's version and SHA256 and checks the release binary, as [`actionlint.yml`](../.github/workflows/actionlint.yml) does | Vale is one static binary. A repo gains no node and no `package.json`. |
| 7 | Running it locally | A Claude Code `PostToolUse` hook in dotfiles runs Vale on a Markdown file right after a Write or Edit. dotfiles installs `vale` | The user chose a hook over a line in CLAUDE.md: a hook stops the finding, a line only asks. Cloud sessions carry no dotfiles hooks, so CI catches what they miss. |
| 8 | First rules | `Vale.Spelling` with vocabularies, `Vale.Repetition`, and a limit of 100 words per sentence | Each one is a check that the writing skill leaves to a machine (below). The current docs reach zero with the changes listed under Measurements. |
| 9 | Japanese Markdown | Vale reads it as it is, except the documents for Claude and the glossaries (decision 2). The words it flags there go in the vocabularies (the user chose this on 2026-12-15, t-4a9x) | Vale flags no Japanese sentence and no Japanese word, only the English words in them: 604 findings over 193 files. Leaving such a file out would need a test of its language in both CI and the local hook. Decision 2 leaves these two out by their paths, which needs no such test. |

The writing skill (`deliverable-prose` in dotfiles) lists spelling, a sentence
that is too long, and a repeated word as checks for a machine. None of its ten
rules covers them, so no rule is held in both places.

## The configuration

Every file below sits in each repository. In the hub they are the hub's own
copies.

| File | What it holds |
|---|---|
| `.vale.ini` | `StylesPath`, the `Repo` vocabulary, the paths Vale skips (furrow's board, `LICENSE.md` files, the documents for Claude and the `.headword` glossaries), and the rules for `*.md` |
| `.github/vale/Fleet/Spelling.yml` | Spelling against Vale's built-in en_US dictionary |
| `.github/vale/Fleet/SentenceLength.yml` | More than 100 words in one sentence |
| `.github/vale/config/vocabularies/Repo/accept.txt` | The repository's own words |
| `.github/vale/config/vocabularies/Repo/fleet/accept.txt` | The words that two or more repositories use, one of them public |

Repetition is Vale's built-in `Vale.Repetition`, set to `error` in
`.vale.ini`. Every rule is `error`, so `vale` exits 1 on any finding (decision
5). The reusable [`vale.yml`](../.github/workflows/vale.yml) runs the pinned
binary over `git ls-files '*.md'` and turns each finding into an annotation on
its line.

### Running it

`vale <file>` from anywhere in a checkout. Vale finds `.vale.ini` by walking up
from the working directory, so it needs no flags. Only `error` sets a non-zero
exit, and `--output=JSON` gives a parseable result.

### Adding a word

When Vale flags a word that is spelled right, add it to
`.github/vale/config/vocabularies/Repo/accept.txt`, one word per line. A line
that starts with `# ` is a comment. An entry also accepts the word's possessive
and any capitalization, so `glyph` covers `glyph's` and `Glyph`. Code belongs in
backticks, where Vale does not read it, rather than in the vocabulary.

The shared list (`Repo/fleet/accept.txt`) is fleet-sync's copy in every repo
but the hub, and the next run overwrites an edit made there. A word goes in it
by a hub PR that changes both [`fleet/vale-accept.txt`](../fleet/vale-accept.txt)
and the hub's own copy; `tests/fleet-manifest.test.sh` fails when the two
differ. The same holds for `.vale.ini` and the two rules.

### Distribution

fleet-sync writes the four configuration files and the caller
(`.github/workflows/vale.yml`) into every repo it manages. A new repo is one of
them once it has a table in [`repos.toml`](../repos.toml). A repo's own word list
is not among the files, so a new repo starts with none and adds one when Vale
first flags a word there.

The caller is not a required check, so a red Vale run does not stop a merge by
itself.

### Why it is built this way

Measured with Vale 3.31.0 on 2026-12-15 (t-4a9x), unless a point gives
another date:

- **A vocabulary, not a spelling ignore file.** A vocabulary entry is a
  regular expression that Vale matches as a whole word and without regard to
  case, so it accepts `ZMK's`, `Zmk` and `zmk` for `ZMK`. An ignore file is a
  Hunspell word list and accepted none of the three.
- **The repository's words at the top, the shared words one folder down.** Vale
  stops with an error when `.vale.ini` names a vocabulary that has no folder.
  The shared list that fleet-sync writes keeps the `Repo` folder present, so a
  repository with no words of its own needs no file. Vale reads every
  `accept.txt` under a vocabulary folder. Its documentation shows only the top
  file, so this is measured behaviour and is checked again on each Vale bump.
- **A word that only private repositories use stays out of the shared
  list.** The shared list is in every repository, the public ones included,
  so such a word goes in the lists of the private repositories that use it.
  Seven words moved for that.
- **Spelling is a rule of our own.** It does what `Vale.Spelling` does, with a
  message that says where to add a word. Its `split` option stays off: it
  checks every part of an identifier, every acronym and every commit hash, and
  it raised the unknown words from 1,195 to 1,627.
- **A license file is skipped.** Two vendored licenses (sill's SimpleIcons and
  one in a private repository) held a sentence of more than 100 words, and
  their text is not the repository's to rewrite.
- **The documents for Claude are skipped by name** (2026-12-17, t-z745). In
  `IgnoredPaths`, a name with no slash matches at any depth, and a folder
  takes every file under it. Vale skips such a path even when the command
  line names it, as the reusable does. The measurement ran over the default
  branches of the hub and the 34 repositories that fleet-sync manages, the
  four held ones included, each with the canonical configuration in place.
  The names took 40 files in 26 repositories out of the run and no other
  file: 26 `CLAUDE.md`
  files, 11 files under dotfiles' `chezmoi/private_dot_claude`, and 3 under
  a private repository's `.claude`. They removed 68 findings, all in the
  `CLAUDE.md` of a held repository: 33 sentences over 100 words (zmk-vfx-lantern 18, canon 9,
  zmk-vfx-beacon 6) and 35 unknown words. The other 31 repositories had no
  finding before or after.
- **The glossaries are skipped by name too** (2026-12-29, t-w5gf). Without
  that, an English term that Vale's dictionary lacks needs a second entry, in
  `accept.txt`. A sample of 99 Japanese terms, in `testdata/sample/.headword`
  of a copy of headword, had 6 findings before `.headword` was in
  `IgnoredPaths` and none after. With it there, a file with 2 unknown words
  had no finding under `.headword` and 2 under `docs/`.
- **A worked example loses Vale on its `CLAUDE.md`.** An example repository
  keeps its `CLAUDE.md` in English (t-3jna), but fleet-sync writes one
  `.vale.ini` to every repository it manages, so Vale skips that file too.
  furrow-usage-example is the one example repository that fleet-sync
  manages.
- **Front matter must be valid YAML.** Vale stops with exit 2 on a file whose
  front matter does not parse, and then reports nothing for any file in the
  run. One file in a private repository did this, a `description` that starts
  with a backtick.

## Measurements (2026-12-15)

Vale 3.31.0, textlint 16.1.4 and typos 1.53.0 ran over the default branch of
the 42 repos that are neither archived nor forks. The English corpus is 242
committed Markdown files. Task boards are left out, and so is any file whose
text is at least 3% Japanese characters.

- **Off-the-shelf Vale styles** (Vale, Google, Microsoft, write-good,
  proselint, alex, Readability): 115,784 findings from 139 rules. None of
  these styles ships as it is.
- **Spelling**: `Vale.Spelling` flagged 964 words 3,896 times. A read of the
  150 most frequent words and the roughly 600 that appear at most twice found
  no real typo: they are technical terms, identifiers and names. 201 of the
  words appear in two or more repos (2,458 findings) and go in the shared
  vocabulary. The other 763 belong to a single repo's vocabulary. typos, the
  spelling checker dotfiles runs, flagged 20 words 61 times, again with no
  real typo.
- **Repetition**: `Vale.Repetition` fired 4 times, and none was a mistake:
  three sentences repeat a word on purpose (`had had`, `IS is`, `A a`), and
  one is the identifier `Module.Module`. The 4 lines are rewritten before
  rollout.
- **Sentence length**, in words per sentence: over 40, 1,784; over 50, 1,022;
  over 60, 626; over 80, 242; over 100, 113 in 9 repos; over 120, 52. Every
  sample read above 80 words was one long sentence, not a misread table or
  list. The 113 sentences over 100 words are rewritten before rollout. A
  lower limit is measured after it.
- **textlint on English** (write-good, terminology, alex, en-capitalization,
  no-unmatched-pair, a 300-character sentence limit): 12,709 findings in 170
  seconds, against 70 seconds for all seven Vale styles. Its default term
  list rewrites `repo` to `repository` 419 times and `README` to `readme` 152
  times.
- **Vale on Japanese**: a `scope: sentence` length rule never fires on a
  Japanese sentence. An `existence` rule matches a Japanese word only with
  `nonword: true`. Japanese can be checked only with regular expressions.
- **Vocabularies** (measured again for t-4a9x): 509 committed Markdown files
  in 42 repos, 316 English and 193 Japanese. Vale flagged 1,316 distinct
  words, which make 1,218 vocabulary entries once a possessive folds into its
  word and case is ignored. 252 of them appear in two or more repos, a public
  one among them. The other 966 sit in the lists of 36 repos. With them in place, the docs hold 117
  sentences over 100 words in 11 repos and 5 repetitions, and no unknown word.
- **Code comments**: `Vale.Spelling` over the Go and Swift sources of furrow,
  glyph and sill gave 1,027 to 2,421 findings per repo, almost all
  identifiers.

## Japanese: textlint

**Decision (2026-12-17, t-3jna; the user chose it): textlint checks the
Japanese sentences of the documents written for Claude, from the hub.**
Decision 2 keeps the same files out of Vale: every `CLAUDE.md`, every
`.claude` folder, and `chezmoi/private_dot_claude` in dotfiles. The
[language rule in dotfiles](https://github.com/akira-toriyama/dotfiles/blob/main/chezmoi/private_dot_claude/rules/language.md)
makes them Japanese. It replaces the decision of 2026-12-15 (t-6ag3) that kept
textlint to one private repository.

| File | What it holds |
|---|---|
| [`.github/workflows/textlint.yml`](../.github/workflows/textlint.yml) | The reusable. Its `files` input is the list of paths, as git `pathspec` patterns |
| [`actions/textlint/`](../actions/textlint/) | The composite action that installs textlint and runs it, with the `package.json` and lockfile that pin it. A repo that calls the reusable has neither |
| [`fleet/textlint.yml`](../fleet/textlint.yml) | The caller, which fleet-sync writes to `.github/workflows/textlint.yml`. It runs on pull requests and pushes that change a document for Claude or the config |
| [`fleet/textlint-config.yml`](../fleet/textlint-config.yml) | The rules, which fleet-sync writes to `.github/textlint.yml`. The hub keeps its own copy, and `tests/fleet-manifest.test.sh` fails when the two differ |

fleet-sync writes both files into every repo whose root has a `CLAUDE.md`, and
the daily run adds a repo that gains one.

The private repository of t-6ag3 has no root `CLAUDE.md`, so it keeps both files
by hand. Its caller passes `files: '*.md'`, which is all of its committed
Markdown. A change to the rules here is copied to its `.github/textlint.yml` by
hand.

- **Why the config is not a root `.textlintrc.yml`.** One private repository
  lints its YAML data with a `.textlintrc.yml` of its own, with other rules and
  a plugin.
- **What counts as Japanese.** A sentence with hiragana and with 、 or 。,
  once 「…」 and 『…』 quotations are removed (`sentence-length`'s
  `skipPatterns`). Without that test, 70 of the 79 sentences over 200
  characters in three private repositories were English (2026-12-15),
  and English sentence length is Vale's (decision 1). A Japanese bullet with
  neither 、 nor 。 is therefore not checked for length. An English
  `CLAUDE.md`, which a worked example keeps, passes.
- **Rules.** `preset-ja-technical-writing` with 200 characters as the sentence
  limit, plus the eleven rules that found nothing in the private
  repository of t-6ag3: `ja-no-abusage`, `ja-no-redundant-expression`,
  `ja-unnatural-alphabet`, `no-double-negative-ja`, `no-doubled-conjunction`,
  `no-doubled-conjunctive-particle-ga`, `no-dropping-the-ra`,
  `no-hankaku-kana`, `no-invalid-control-character`, `no-nfd` and
  `no-zero-width-spaces`. The preset's other rules are off. On a sample they
  fired against the house style or wrongly: on a bullet with no 。, a
  `**…**:` lead, a quotation, a list of hex values, or a fact stated as
  uncertain.
- **Failing.** As for Vale (decision 5): any finding turns CI red. The check
  is not a required one.
- **Other Japanese Markdown is not checked.** On 2026-12-22 the same rules ran
  over the committed Markdown of the 41 repositories besides the hub, task
  boards left out. The 48 documents for Claude had no finding, nor did the
  rest of the Markdown, except 42 sentences over 200 characters in design
  notes under sill's `docs/superpowers`. The language rule makes `docs/*.md`
  English. textlint does not check the `.headword` glossaries either: their
  Japanese has caused no problem so far (2026-12-29, t-w5gf).
- **Vale reads the Markdown of the private repository of t-6ag3 too** (decision
  9). It flags only the English words in it: it flags no Japanese word and
  checks the length of no Japanese sentence (see Measurements).

### Running it

In a checkout of the hub, install once with `npm ci --ignore-scripts` in
`actions/textlint`. Then, from the root of the repo to check:

```sh
hub=<path to the hub checkout>/actions/textlint
"$hub/node_modules/.bin/textlint" --config .github/textlint.yml \
  --rules-base-directory "$hub/node_modules" CLAUDE.md
```

### Other tools considered (2026-12-22)

Two Rust programs implement the textlint preset's rules:
[jafix](https://github.com/mjun0812/jafix) and
[tsuzulint](https://github.com/simorgh3196/tsuzulint). By its README, jafix is
one binary with a Claude Code hook, which would remove node. It was a month
old, with one author and `v0.2.0` two days before. tsuzulint had no release.
Neither was run. textlint read the 48 documents in under 2 seconds on a
laptop, so speed is no reason to change either. jafix is worth trying once it
has a longer release history.
