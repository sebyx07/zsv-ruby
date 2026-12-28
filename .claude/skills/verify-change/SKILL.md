---
name: verify-change
description: Use when proving a change in zsv-ruby before a commit or pull request, when bin/check, rspec, rubocop, clang-format, bin/fuzz or the compile fails, when a script exits 75, or when asked how to run the tests, the linter, the sanitizers, the fuzzer or the benchmarks.
---

# Verify a change

`bin/check` is the gate. CI runs the same script, so green here is green there for this Ruby and OS; CI adds the matrix, the sanitizers and the package build.

| Tier | Command | Scope | When |
|---|---|---|---|
| named files | `bin/check files <paths>` | rubocop, clang-format or rspec, by file type. **Never compiles** | the only tier when agents share the checkout |
| fast | `bin/check fast` | guards, lint on files changed against `origin/main`, incremental compile, specs not tagged `:slow` | after each edit |
| full | `bin/check` | guards, rubocop, clang-format, compile, full rspec | once, before the PR |
| sanitizers | `bin/check asan` | rebuild with ASan + UBSan, full rspec, rebuild of the normal extension. Linux + gcc | every change to `ext/zsv/*.{c,h}`, every zsv upgrade |
| fuzz | `bin/fuzz` | random input and options, ZSV against `CSV`, and every entry point against the others. Uses the extension already built; prints a seed and a minimal input on failure | every change to parsing, options, limits or strict mode |
| benchmarks | `bin/bench <ref>`, `bundle exec rake bench` | this tree against `<ref>`; ZSV against the `CSV` stdlib | hot-path change (`parser.c`, `row.c`), zsv upgrade, any speed claim |

Every script describes its options in its header (`--help`).

## Exit codes

| Exit | Means | Do |
|---|---|---|
| 0 | green | commit. `GREEN (NOT GRADED: clang-format)`: clang-format is not installed here, CI grades it |
| 75 | environment missing (Ruby, gems, a C compiler, the compiled extension, gcc's sanitizer runtimes); nothing was graded | `bin/setup`, rerun. Neither a failure nor a pass |
| other | a check ran and is red | read the `failing command` / `rerun` lines at the end of the output |

## Rules

1. Changed the `Gemfile`, the gemspec, `extconf.rb` or `ZSV_UPSTREAM` → `bin/setup` first. The build looks stale → `bundle exec rake clean`, then `bin/check`.
2. Red → rerun only the failing step (`bundle exec rspec --only-failures`, `bundle exec rubocop -a <file>`, `clang-format -i <file>`), then the tier. Fix the cause; `CLAUDE.md` § Never lists the ways a gate is weakened.
3. A green run that never went red proves nothing: write the failing spec first.
4. A C change is not proven by a green suite: also `bin/check asan`, and a spec that runs the changed path under `GC.stress`.
5. A fuzz failure is a bug or an undocumented difference. Turn its minimal input into a spec before fixing it.
6. A segfault, an abort, or a failure that comes and goes → skill `debug-gc`. Never retry until green.
7. Never trust a piped exit code: `bin/check | tail` reports `tail`. Run it bare, or read `${PIPESTATUS[0]}`.
8. Quote only a benchmark number you just measured, with the Ruby version and CPU.
