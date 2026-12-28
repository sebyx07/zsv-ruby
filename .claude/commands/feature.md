---
description: Take one change in zsv-ruby from idea to merged — explore, build test-first, prove it with bin/check (and the sanitizers when C changed), open one pull request, watch CI, merge. Use for feature, implement, build it, ship this, fix and merge, execute a plan dir.
argument-hint: <what you want built or fixed, or a docs/plans/… dir>
---

# /feature — idea to merged

$ARGUMENTS

**Done means merged with CI green on `main`.** A green local gate is not done; an open PR is not done. Publishing the gem is a separate act (`/release`). Report what you verified, never what you assume happened.

"Just ship it" → decide everything and put the decisions in the PR body. A tentative ask → clarify what is genuinely ambiguous and stop before the merge. Always stop for a breaking change the owner has not decided.

## Steps

1. **Understand.** Restate the goal in one line and name the layer it lands on (`CLAUDE.md` § Structure). Read a cited issue first (`gh issue view <n>`). For a plan dir read `status.yml`, then `overview.md`, and resume from `next_step`.
2. **Distrust the paperwork.** Check a plan or doc claim against the code before working from it. Say which claims were wrong and fix the doc in the same change.
3. **Reproduce first.** A failing spec. A wrong row: the same input through `CSV` is the expected output. A crash: skill `debug-gc`. A platform-only CI failure: `gh run view <id> --log-failed`.
4. **Branch.** `git fetch origin && git status --short` (expect clean), then `git checkout -b <type>/<slug>`.
5. **Build**, spec before code. C rules: `ext/CLAUDE.md`. Docs and changelog for user-visible changes: `CLAUDE.md` § Conventions.
6. **Prove it** with skill `verify-change`: `bin/check fast` while iterating, `bin/check` once before the PR, then what the change calls for:
   - C → `bin/check asan`, and agent `c-safety-reviewer` over the diff
   - parsing, options or limits → `bin/fuzz`
   - hot path or a speed claim → `bin/bench origin/main`, its table in the PR body

   Read `git diff main...` once more with fresh eyes: delete debug output, specs of Ruby's own behaviour and checks for impossible cases.
7. **Open the PR.** `git add <named paths>`, read `git status --short`, commit, push, `gh pr create` with the template filled. `gh pr checks --watch`; red → `gh run view --log-failed`, fix the cause, push. One PR in flight.
8. **Merge** with `gh pr merge --squash --delete-branch`, `git checkout main && git pull`, and confirm the `main` run is green before starting anything else.
9. **Close.** Check the original symptom on `main`. Update the plan's `status.yml`. Close issues the PR did not close by itself.

## Several agents, one checkout

Most tasks here are one agent's job. Split only for a broad read-only search, or for work that spans separate layers (C, `lib/`, `spec/`, docs). Then:

- `ext/zsv/*.{c,h}` is one slice. Its owner, or the coordinator, is the only one who compiles.
- Every brief names an exclusive file set and the paths the other agents hold. An agent that needs a file it does not own stops and reports.
- Agents run no git command that writes, and check only with `bin/check files <paths>`.
- A hypothesis in a brief is labelled unverified. An agent drops a premise the code contradicts, and says so. It cannot ask the user: it decides and flags the assumption, or stops with evidence.
- Shared files (`lib/zsv.rb`, `ext/zsv/common.h`, `zsv.gemspec`, `Rakefile`, `CHANGELOG.md`, `README.md`) have one owner, or the coordinator edits them last.
- The coordinator runs the repo-wide gates once, after every agent has returned.

## Output

```
Shipped:   <what changed, one line per slice>
Gate:      bin/check <green|red>   asan <clean|not run: why>   CI on main <green|red|not checked>
Bench:     <before → after, or "hot path untouched">
PR:        #NNN <merged|open>
Deferred:  <n> — <what, and why not now>        [never omit this line]
Falsified: <plan/doc claims that were wrong, now corrected>
```
