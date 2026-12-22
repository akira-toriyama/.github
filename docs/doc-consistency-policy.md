# Documentation consistency policy (fleet-wide)

The rule for every repo in this account: **documentation must not drift — from
the code it describes, or from itself.** A doc that has gone stale is not
neutral; it is worse than no doc, because a reader trusts it. This policy says
where truth lives, how little to write, and why translations are not kept.

It is language-neutral, and it is the canonical statement — each repo's
`CLAUDE.md` points here rather than restating it.
[furrow](https://github.com/akira-toriyama/furrow) is the **reference
implementation**: its `README.md` is a thin skeleton over `docs/architecture.md`
(the canonical mechanism), `docs/glossary.md` (the vocabulary), and
`docs/non-goals.md` (the decision record) — each fact has one home and the rest
point to it.

Which language each kind of text is written in is set by the language rule in dotfiles,
[`chezmoi/private_dot_claude/rules/language.md`](https://github.com/akira-toriyama/dotfiles/blob/main/chezmoi/private_dot_claude/rules/language.md).

## Principles

1. **Code-first.** The source of truth is the code and the CLI (`--help`,
   including a cobra command's `Short` / `Long` / `Example`). A doc is either a
   pointer to that truth or the prose the code cannot carry — a rationale, a
   decision record, an architecture map. It is never a hand-kept copy of a fact
   the binary already states, and where a copy is unavoidable it is **generated**
   and drift-guarded, not typed by hand.
2. **Reduce before you copy.** The same fact lives in exactly one place; every
   other mention is a pointer to it. Two copies drift; one cannot.
3. **Translations are not stored.** The canonical text is one language. A reader
   who wants another asks their tooling to translate on demand — a stored
   translation (a `README.ja.md`, a checked-in parallel file) is just another
   copy that rots against the original. Existing stored translations are
   **deleted**, not maintained.

4. **Stale docs are a cost, not a gap.** Anything that *can* drift is either
   bound by a machine guard (a drift check, a generated block) or removed. A
   check that keeps a claim honest is worth more than the claim written twice.
5. **Few, high-value docs.** Prefer a short doc a reader finishes to a long one
   they skim.

## Rollout

Immediately actionable: the repos that still carry a `README.ja.md` delete it and
thin the `README.md` toward the shape above (principles 1–2). The ban is
machine-held by the fleet-distributed `repo-policy` gate, which judges **by
path first** — a tracked basename containing `.ja.`, or a README carrying a
language suffix (`README.en.md`, `README_ja.md`: two letters, an optional
region or script, then one of the extensions the check lists, `.md` first —
so the pair that keeps the English in the suffixed file is held too), fails
the PR.
A file whose *canonical* language is Japanese, such as a `CLAUDE.md`, passes
because its name is outside those patterns — the gate reads names, never the
content, on purpose. Deeper code-first
cleanup is **opportunistic** — done as each repo is touched, not as a separate
campaign — so a repo is never blocked on a full rewrite to drop a stale
translation. Each repo's `CLAUDE.md` gains a one-line pointer to this policy as
it is touched.

This is a per-repo, self-contained change (a repo's own docs affect no other
repo), so it is ordinary work under
[`fleet-change-policy.md`](fleet-change-policy.md) — ship it normally, one PR per
repo.
