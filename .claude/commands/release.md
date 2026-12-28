---
description: Prepare a zsv-ruby release pull request — set version.rb to the version the zsv pin dictates, move CHANGELOG Unreleased into a dated section, verify, open the PR. Merging that PR publishes the gem through CI. Use for release, publish, ship a version, bump the gem version.
argument-hint: [auto|X.Y.Z|X.Y.Z.N]
---

# /release

Target version: $ARGUMENTS (default `auto`)

**Merging a version bump into `main` publishes the gem.** Your job ends at an open, green release PR, plus the merge when the user asked for the release to go out. `RELEASE.md` is the source of truth for the pipeline and for recovery: read it first, and follow it where it differs from this file.

## Version

Derived from the zsv pin, not chosen:

```bash
pin=$(sed -n 's/^version=//p' ext/zsv/ZSV_UPSTREAM)
cur=$(ruby -r ./lib/zsv/version -e 'print ZSV::VERSION')
```

| State | Version |
|---|---|
| `$pin` is ahead of `$cur` (a `chore: zsv X.Y.Z` merged) | `$pin` |
| `$pin` equals the first three segments of `$cur` | next fourth segment (`1.4.4` → `1.4.4.1` → `1.4.4.2`) |
| an argument that fits neither row | stop and say why: `bin/repo-guards` rejects it |

A newer zsv is skill `upgrade-zsv` and its own PR, merged before this one. A breaking gem-only change needs the owner's explicit go-ahead.

## Steps

1. **Preflight.** Any failure: stop and report.
   - `git fetch origin && git status --short` is clean, on an up-to-date `main`
   - `gh run list --branch main --workflow ci.yml --limit 1` is green
   - no open `chore: zsv` PR (it ships first) and no open `release:` PR: `gh pr list --state open`
   - `## [Unreleased]` in `CHANGELOG.md` is not empty; empty → draft it from `git log v$cur..HEAD -- lib ext zsv.gemspec` and get approval
   - the version is unused: `git tag -l vX.Y.Z` prints nothing and `gem list -r zsv --all` does not list it
2. **Branch** `release/X.Y.Z`.
3. **Bump.**
   - `lib/zsv/version.rb` → `VERSION = 'X.Y.Z'`, then `bundle install`: it writes the version into `Gemfile.lock`, and CI fails on a lock that differs
   - `CHANGELOG.md` → rename the filled `## [Unreleased]` to `## [X.Y.Z] - <date +%F>`, drop empty subsections, add a fresh empty `## [Unreleased]` above it
   - other mentions of the old version: `git grep -n -F "$cur" -- ':!CHANGELOG.md' ':!ext/zsv/vendor'`
4. **Verify.** `bin/check` green, `bundle exec rake zsv:verify`, `.github/scripts/changelog-notes.sh X.Y.Z` prints the notes.
5. **PR** titled `release: X.Y.Z` (the `release-due` checkup finds it by that title), one commit with only `version.rb`, `Gemfile.lock`, `CHANGELOG.md` and the mentions found above, the changelog section as the body. `gh pr checks --watch`.
6. **Merge** only on green, and only when the user asked for the release: `gh pr merge --squash --delete-branch`. Then `gh run watch $(gh run list --workflow release.yml --limit 1 --json databaseId --jq '.[0].databaseId')`.
7. **Confirm.** `gem list -r zsv` shows X.Y.Z and `gh release view vX.Y.Z` exists. If not, name the failed job and apply `RELEASE.md` § If a release fails.

A version that reached RubyGems is never reused; one that never got there keeps its number. No feature work and no change to `ZSV_UPSTREAM` in this PR.
