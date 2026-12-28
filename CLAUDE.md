# CLAUDE.md

These rules bind every change. Keep this file **under 12,000 characters**: `bin/repo-guards` enforces the cap and the developerz.ai loader cuts the rest. Move detail down; never raise the cap.

| Touching | Also read (auto-loads there) |
|---|---|
| `ext/` | [`ext/CLAUDE.md`](ext/CLAUDE.md): the C rules |
| `spec/` | [`spec/CLAUDE.md`](spec/CLAUDE.md): parity, GC-stress, `:slow`, the fuzzer |
| `.github/`, `RELEASE.md`, `lib/zsv/version.rb` | [`.github/CLAUDE.md`](.github/CLAUDE.md): CI jobs, canary, release lane |

`AGENTS.md` is a symlink to this file. User reference: `README.md`, `docs/API_REFERENCE.md`, `llms.txt`. Direction (draft): `docs/idea/`.

## Structure

Ruby gem `zsv`: a CSV **parser** with the reading API of Ruby's `CSV`, a C extension over the SIMD [zsv](https://github.com/liquidaty/zsv) library. It runs inside the user's process: a bug in the C is a crash or corrupted memory in their application.

| Layer | Path | Owns |
|---|---|---|
| Ruby API | `lib/zsv.rb`, `lib/zsv/` | Module methods, option validation, input resolution (path, data or IO), errors. Prepended over the C methods |
| Bindings | `ext/zsv/zsv_ext.c` | `Init_zsv`, the `ZSV::Parser` TypedData, thin `rb_zsv_*` methods |
| Bridge | `ext/zsv/parser.c` | zsv callbacks, sources, `shift`, `rewind`, release. **The critical file** |
| Rows | `ext/zsv/row.c`, `field_cache.c` | Cell bytes to frozen Strings (equal short ones shared), Array and Hash rows |
| Checks | `ext/zsv/strict.c`, `options.c` | `liberal_parsing: false` on the bytes as they are read; options Hash to C struct |
| Build | `ext/zsv/extconf.rb`, `upstream.rb`, `ZSV_UPSTREAM`, `rakelib/zsv.rake`, `Rakefile` | Vendoring, the static libzsv, the platform gems |
| zsv | `ext/zsv/vendor/zsv/` | Upstream's parser. Read-only; API in `include/zsv.h` |

## Invariants

The rules behind 1 to 4 are in `ext/CLAUDE.md`.

1. **GC safety.** Every `VALUE` held in C memory is marked, and updated on compaction. The free path never calls Ruby. A new field needs its mark line, its compact line and a `GC.stress` spec.
2. **Callback to pull bridge.** During `zsv_parse_more()` callbacks append rows to a buffer; `shift` drains it before parsing more. No exception unwinds through zsv's C frames: Ruby code in callbacks runs under `rb_protect`.
3. **`zsv_finish()` at most once** per zsv parser, only at end of input, never from close, free or rewind. `zsv_delete()` and `fclose()` exactly once, in the one release function.
4. **No leaks on any path.** Options, `#read` and blocks may raise; blocks may `break`; a parser may be closed twice or dropped unclosed. Module methods close what they open in `ensure`.
5. **Parity with `CSV`.** For every compatible option in `docs/API_REFERENCE.md`, rows equal `CSV`'s for the same input, and specs compare with `CSV`'s output, never a literal. An error in the data is raised after every row before it was returned, whatever `buffer_size` is. Intended differences and ZSV-only options (`columns`, the limits) are listed in `docs/API_REFERENCE.md` and `llms.txt`. An unsupported option or value raises `ArgumentError` before any file is opened; never accept and ignore one.
6. **Version sync.** Gem `X.Y.Z` ships zsv `X.Y.Z`; a gem-only release appends a fourth segment. The pin may be ahead of the gem, never the reverse.
7. **Vendored, pinned, offline.** `ext/zsv/vendor/zsv/` is exactly what `rake zsv:vendor` extracts from the tarball whose version and SHA-256 are in `ZSV_UPSTREAM`. `gem install` and `rake compile` never touch the network and never link a system libzsv.
8. **Honest numbers.** No speed or memory figure in README, docs or the gemspec without a reproducible run behind it. `benchmark.yml` posts `rake bench` output; docs point there.

Supported Rubies, OSes and architectures: `required_ruby_version`, `.ruby-version` and the matrix in `ci.yml`. Never restate them in docs, README or comments.

## Never

`.claude/settings.json` denies the ones a rule can express; all of them bind.

- Git worktrees or a second clone. Work in this checkout; parallel agents split into disjoint file sets.
- `git add -A`, `git add .`, `git stash`. Stage by path: the tree may hold another agent's work.
- `gem push`, `gem yank`, `rake release`, or a `v*` tag by hand.
- Edit `ext/zsv/vendor/`, or change the zsv pin by hand. A zsv bug goes upstream; an upgrade is skill `upgrade-zsv`, in its own PR.
- Bump `version.rb` outside a release PR.
- Make the build download, or add a runtime dependency.
- Compile while another agent owns the build (below).
- Weaken the gate: `rubocop:disable`, `clang-format off`, `-w`, `skip` / `pending`, deleting a failing spec, lowering a GC-stress iteration count, retrying a flaky spec.
- Swallow errors: no blanket `rescue` that returns `nil` / `[]`, no ignored `enum zsv_status`. Data is never dropped silently.
- Compat shims, deprecated aliases, dead-code comments, speculative abstractions.
- Merge a breaking change (removed or renamed method or option, changed default, different rows for an input that parsed before, a raised Ruby floor) without the owner's decision.

## Commands

Find code with the `ulsp` MCP server (`explore`, `impact`) before grep.

| Task | Command |
|---|---|
| Install | `bin/setup` (idempotent; again after a change to the Gemfile, gemspec, `version.rb`, `extconf.rb` or `ZSV_UPSTREAM`; commit the `Gemfile.lock` it changes) |
| Pre-PR gate | `bin/check`: guards, rubocop, clang-format, compile, full rspec. CI's `check` job runs it unchanged |
| Inner loop | `bin/check fast`: lint on changed files, compile, specs not tagged `:slow` |
| Named files | `bin/check files <paths>`: **never compiles**; the only tier allowed when agents share the checkout |
| Sanitizers | `bin/check asan`: ASan + UBSan, Linux + gcc. Required for every C change |
| Differential fuzzing | `bin/fuzz`: random input and options, ZSV against `CSV`. Never compiles. For every change to parsing, options or limits |
| Benchmarks | `bundle exec rake bench` (against `CSV`); `bin/bench <ref>` (this tree against another commit). For a hot-path change, a zsv upgrade or a speed claim |
| One spec | `bundle exec rspec spec/zsv_spec.rb:LINE`; reruns: `--only-failures` |
| Lint fix | `bundle exec rubocop -a <file>`, `clang-format -i ext/zsv/<file>` |
| Console | `bin/dev` (compile first) or `bin/console`: IRB with `ZSV` and `CSV` |
| zsv upstream | `bin/zsv-upstream-check` (exit 10 = newer release), `rake zsv:check` (offline), `rake zsv:verify` (network) |

**Exit 75 = the environment is missing something and nothing was graded.** Run `bin/setup` and rerun; it is neither a failure nor a pass. Tiers, exit codes and red gates: skill `verify-change`.

**One compiled artifact.** `rake compile` builds one `lib/zsv/zsv.so` through one `tmp/`, and every spec loads it. `bin/check` (every tier but `files`), `bin/dev` and `rake compile` / `spec` / `bench` build it; a lock makes a second build wait. The lock does not stop you from compiling another agent's half-edited C or replacing the library under its specs. With several agents, `ext/zsv/*.{c,h}` is one slice with one owner, the only one compiling.

## Conventions

- Match nearby code. Style is RuboCop for Ruby and `.clang-format` for our C.
- Test first. A wrong row: `CSV`'s answer for the same input is the expected value. A crash: reproduce it under `GC.stress` or `bin/check asan` first (skill `debug-gc`).
- A new option or method: a spec against `CSV` (a ZSV-only one: against the rows without it), then `docs/API_REFERENCE.md`, `README.md`, `llms.txt`, and a `CHANGELOG.md` line under `## [Unreleased]`.
- Before a PR that touches `ext/`: agent `c-safety-reviewer`.
- Work bigger than one file: `/planx`, then `/feature`.

## Pull requests

- **`CI OK` is the required check.** Every job under it must pass.
- One concern per PR, draft until ready, `.github/PULL_REQUEST_TEMPLATE.md` filled. The body claims only what the diff does; evidence you could not get is stated as missing.
- Two titles are contracts, found by the scheduled checkups: `chore: zsv X.Y.Z` (an upgrade) and `release: X.Y.Z` (a bump).
- **Merging a `version.rb` change to `main` is the release**: `release.yml` builds, publishes through RubyGems trusted publishing, tags, and creates the GitHub release. Steps and recovery: `RELEASE.md`; prepare with `/release`.

The developerz.ai agent maintains this repo under `.dz/maintainer/maintainer.yml`: it reviews every PR and merges its own and the dependency bots' on green; a person merges the rest. Outside changes to `.github/`, `bin/`, the `Rakefile`, the gemspec, `extconf.rb`, the zsv pin or `VERSION` stay with the owner.
