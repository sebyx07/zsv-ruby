## Symptom

The scheduled release check reported `release-needed` on 2026-11-30. It did not establish that an unpublished user-facing change exists.

## Evidence

GitHub's latest release API reports `v1.4.4`, published 2026-11-23, at commit `0a2b7ffd`. The GitHub compare API for `v1.4.4...5c5da5f6c4eb` reports `ahead_by: 9`, `behind_by: 0`. Its complete net changed-file list contains no `lib/`, `ext/` or `zsv.gemspec` changes. The changes are to development tooling, CI, policy and documentation. The checkout's `CHANGELOG.md` has an empty `Unreleased` section; `lib/zsv/version.rb` and `ext/zsv/ZSV_UPSTREAM` both specify 1.4.4. GitHub CI run 46128085583 for the latest main commit concluded `success`. The previous checkup's filings signal was unavailable.

The nine individual GitHub commit records also show no shipping-path changes, including changes subsequently reverted: `aa82c53` changes development setup, `8b94719`, `1ffd307`, `ad967bb`, `7a414fc` and `da1f10d` change only reports, `0fa27e7` changes agent guidance, and `f63e0d1` and `5c5da5f` change CI, policy and documentation. The release commit is their ancestor `0a2b7ffd`.

## Root cause

The release-needed signal is not supported by the current release window: no net changes in shipped implementation or gemspec, and no unreleased changelog entries, distinguish main from the published release. The version pin has not advanced.

## Fix

No release bump or release pull request is warranted. No production changes were made. The report is the only run deliverable.

## Verify

Review https://github.com/sebyx07/zsv-ruby/compare/v1.4.4...5c5da5f6c4eb and inspect its changed files. The observed comparison contains no changed `lib/`, `ext/` or `zsv.gemspec` files. The harness ran `./bin/check` and reported `ok: true`.
