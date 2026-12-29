# CLAUDE.md — akira-toriyama/.github

この repo は、同時に 3 つのものである。(1) アカウントの**コミュニティ用の既定ファイル**（issue / PR のテンプレート、
`SECURITY.md`）。自前のものを持たない所有 repo のすべてに、GitHub がこれを当てる。(2) **共有の CI**。reusable な
`workflow_call` の workflow と、composite action の `swift-build` で、family の repo が、動く tag `@v2` で使う。
(3) **fleet-sync の配布の hub**。標準のファイル一式（と、それが必要とする secret）を、所有するすべての repo に
置き続ける。使う側のための索引は [`README.md`](README.md)。

## それぞれの話題が書かれている場所 — そこを読む。作り直さない

- **変更を配る前に、どこまで確かめるか**（段階を踏む: ローカル → POC → `glyph-livefire` での実弾 → canary → fleet。何が機械で強制され、何がされないか） → [`docs/fleet-change-policy.md`](docs/fleet-change-policy.md)（アカウント全体の規則）。
- **commit の規約**（sigil で決まる — `<:code:>[(scope)]<sigil> <subject>`。sigil `= ~ ^ ! %` が version の信号で、gitmoji は何も決めない。glyph が強制し、使う） → [`CONTRIBUTING.md`](CONTRIBUTING.md)（唯一の正本）。
- **文書の一貫性**（コードが先、事実を重複させない、翻訳 / `README.ja.md` を置かない） → [`docs/doc-consistency-policy.md`](docs/doc-consistency-policy.md)（fleet 全体。furrow が参照実装）。
- **family のアプリの release**（draft の確かめ方、公開（major だけは人間の承認の後）、tap への反映、`update-tap.yml` が失敗したとき、formula の直し方） → [`docs/app-release.md`](docs/app-release.md)。
- **この hub の ref の方針と release の切り方**（動く `v2`、不変の `v2.x.y`、破壊的変更は次の major。`v1` は `v1.5.0` で凍結） → [`docs/reusable-versioning.md`](docs/reusable-versioning.md)。
- **文章の lint**（コミットされた Markdown にかける Vale と、Claude 向けの日本語の文書にかける textlint: 規則、語彙、語の足し方、手元での実行） → [`docs/prose-lint.md`](docs/prose-lint.md)。
- **fleet-sync の仕組みと PAT の更新** → [`fleet/README.md`](fleet/README.md)。
- **fleet 全体の repo 設定**（`apply-repo-settings.sh`） → [`docs/repo-settings.md`](docs/repo-settings.md)。
- **引退した `release.yml` が、なぜあの形だったか**（immutable release の堅牢化。glyph の release の reusable が受け継いでいる） → [`docs/immutable-releases-hardening.md`](docs/immutable-releases-hardening.md)。

## 不変条件 — 全体を支えていて、壊しやすく、どのファイルも単独では示さない

- **ここの変更は、すべての repo に一度に届く。段階を踏む。いきなり出さない。** 一度もしたことのない手順には POC を
  作り、`glyph-livefire` で実弾を撃ち、1 つの repo で canary をし、*それから* fleet に出す。**これらの段階を守らせる
  機械は無い** — canary → fleet を守らせていた rollout の台帳は、17 回の rollout で何も救わなかったので、t-7t07 で
  外した。`fleet/` の正本を `main` に merge することが、そのまま deploy になる: その push が、ひとりでに fleet 全体に
  適用される。だから、merge の前に手で canary をし（`-f only-repo=<repo>`）、どの段階を実際に行い、どれを
  飛ばしたかを述べる。この規則と、何が機械で強制され、何がされないかの正直な一覧は、
  [`docs/fleet-change-policy.md`](docs/fleet-change-policy.md) にある。
- **`.github/workflows/task-lane.yml` は手で保守する。** fleet-sync は `.github` に何も書かない（それ*自体*が hub で
  ある）ので、正本の `fleet/task-lane.yml` がこのファイルに同期されることはない。このファイルの caller の本体 —
  furrow の pin、`on` / `permissions` / `secrets` — を、`fleet/task-lane.yml` と同一に保つ。違うのは、先頭の由来の
  コメントだけ。furrow の pin は**両方**で上げる。
  `.github/workflows/self-commit-lint.yml` が、2 つ目のそうした双子である: その glyph の pin と
  `on:` は、`fleet/commit-lint.yml` と一緒に動かす。hub の Vale の設定（`.vale.ini`、`.github/vale/Fleet/*.yml`、共有の語の
  一覧）と textlint の設定（`.github/textlint.yml`）が 3 つ目で、どのファイルも、対応する `fleet/vale*` と
  `fleet/textlint-config.yml` の正本とバイト単位で同一である。この 3 つすべてと、
  furrow の pin の、散らばった 3 つの呼び出し箇所は、今は
  [`tests/fleet-manifest.test.sh`](tests/fleet-manifest.test.sh) が検査する — この規則は、以前はファイル自身の
  コメントにしかなく、それでもずれた。
- **fleet に配るファイルは、[`fleet/`](fleet/) にある正本だけを編集する** — 正本の一式は、
  [`fleet/README.md`](fleet/README.md) の Files の一覧であり、ここに置いたその写しではない。repo ごとの写しは、どれも
  次の同期で上書きされる — それらは決して編集しない。
- **`main` への merge は、caller に届かない。** caller は `@v2` に pin している。変更が出るのは、`v2` の tag を release
  の commit に動かしたときだけ（`git tag -f v2 <v2.x.y> && git push -f origin v2` — force-push するのは、動く tag
  *だけ*）。手順: [`docs/reusable-versioning.md`](docs/reusable-versioning.md)。
- **ここの `vX.Y.Z` の tag は、手で切る** — この repo は自分のアプリを持たないので、release の workflow がここに tag を
  付けることはない。不変の `vX.Y.Z` の tag は、**決して**動かさず、消さない。凍結した `v1`（`v2.0.0` での引退から
  `v1.5.0` に留めてある）も動かしてはならない — 今も、どんな付け替えの後も。`v1` がまだ持っている reusable
  （`release.yml`、`commit-lint.yml`）は、`@v1` に残っている人のために、そこで動き続ける。`sync-task-status.yml` は
  動かない — `v1.5.0` に無いので、その pin はすでに確実に失敗する。今は furrow が出している。
  [`docs/reusable-versioning.md`](docs/reusable-versioning.md) を見る。
- **`run:` のブロックは、zsh ではなく bash で確かめる** — zsh は単語分割をしないので、対話的な zsh での試しに通った
  script が、Actions の bash では壊れることがある。
