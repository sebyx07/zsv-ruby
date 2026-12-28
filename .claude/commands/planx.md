---
description: Write a concise, self-contained implementation plan to docs/plans/<YYYY>/<MM>/<DD>/<1NN>-<slug>/ for another agent to execute. Plan only — no source edits. Use for planx, plan this, design before building.
argument-hint: [the change you want planned]
---

# /planx

$ARGUMENTS

Plan only: no edits outside the plan dir. The executor reads `overview.md`, its own slice and the files those cite, nothing else. A one-file fix does not need a plan.

## Steps

1. **Path.** `docs/plans/$(date +%Y/%m/%d)/<1NN>-<slug>/`: the number is the highest `1NN-*` there plus one, else `101`; the slug is kebab-case, five words at most.
2. **Explore, read-only.** Record as `file:line | pattern` what the executor would otherwise search for:
   - the layer the change lands on (`CLAUDE.md` § Structure) and the invariants in play: which `VALUE`s it stores and who marks them, what can raise, where `zsv_finish` runs
   - the zsv API involved, as declared in `ext/zsv/vendor/zsv/include/`
   - what `CSV` does for the same option and input (`ruby -rcsv -e '…'`): that is the expected output
   - the specs to mirror, and the benchmark that would show a regression
   - the docs that go stale: `README.md`, `docs/API_REFERENCE.md`, `docs/QUICKSTART.md`, `llms.txt`, `CHANGELOG.md`
3. **Write several files**, never one `plan.md`:
   - `overview.md`: **Goal** (what and why, two sentences) · **Context** (facts the executor needs, `file:line`) · **Plan files in execution order** · **Done when** (named specs, `bin/check`, `bin/check asan` when C changed, `bin/fuzz` when parsing changed, `bin/bench` when the hot path changed) · **Risks / open questions**
   - one `<NN>-<aspect>.md` per separable area (`01-c-extension.md`, `02-ruby-api.md`, `03-docs.md`): `> Part of overview.md. Depends on: <NN or none>` · **Files to change** · **Steps** · **Tests** · **Done when**
4. **Write `status.yml`**, the only tracker:

```yaml
plan: <1NN>-<slug>
title: <human title>
status: not_started        # not_started | in_progress | blocked | complete | superseded
created_by: <git config user.name>
worked_by: ""              # the executor's git user.name
owner: <git config user.name>
percent: 0
current_focus: ""
slices:
  - { file: 01-<aspect>.md, status: not_started, percent: 0 }
evidence: []               # commits / PRs
works: []                  # confirmed only, each with its proof (spec, PR)
tried_failed: []           # approach + exact reason; the next session does not retry these
deviations: []             # what departed from the plan + why
next_step: ""              # exact: file, function, pattern to mirror
last_updated: <YYYY-MM-DD>
```

## Rules

- Slices are path-disjoint, and `ext/zsv/*.{c,h}` is always one slice: there is one compiled artifact.
- Reference, do not restate. No pasted code: it goes stale at once. No checkboxes in the `.md` files.
- Tests belong to the slice that changes the behaviour. A C lifetime change plans a `GC.stress` spec.
- Never plan what `CLAUDE.md` § Never forbids: a worktree, a manual release step, an edit under `ext/zsv/vendor/`, a zsv upgrade by hand.

## Output

```
✓ docs/plans/<YYYY>/<MM>/<DD>/<1NN>-<slug>/overview.md
  + 01-<aspect>.md, 02-<aspect>.md, …
  + status.yml
Next: /feature docs/plans/<YYYY>/<MM>/<DD>/<1NN>-<slug>
```
