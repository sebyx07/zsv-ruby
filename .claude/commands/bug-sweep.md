---
description: Sweep one area of zsv-ruby for defects — run the detectors below, fix each with a failing spec first, ship one goal-scoped pull request. Use for bug sweep, find bugs, fix everything in, QA pass.
argument-hint: <the area or goal to sweep, e.g. "IO sources" or "headers">
---

Sweep `$ARGUMENTS` for defects. A clean area reported clean is a success: never invent a defect to have something to ship, never fix what is not broken. Read `CLAUDE.md` first, and `ext/CLAUDE.md` when the area reaches `ext/`: their invariants bind every fix.

## Steps

1. Read the area and every route into it (`foreach`, `parse`, `read`, `open`, `Parser#shift` / `each`; a path, a String and an IO take different routes through the C). Then run each detector below over it.
2. For each defect: a failing spec first, then the cause. A wrong row is asserted against `CSV`'s own answer (`csv_rows`), never a literal. A crash or lifetime bug is reproduced under `GC.stress` or `bin/check asan` (skill `debug-gc`).
3. Fix a recurring defect as a class, in the same change: an input in the shared table of `spec/api/csv_compat_spec.rb`, a case the fuzzer generates, or a guard that makes the next one fail.
4. Prove it: skill `verify-change`. C changed → also `bin/check asan` and agent `c-safety-reviewer`.
5. Ship one pull request for the area, with every defect, its spec and its `CHANGELOG.md` line. The body lists each defect: the input and options that broke it, the spec that pins it, the fix, what each gate printed. A defect outside the area is its own pull request.

A fix that changes the rows returned for an input that parsed before, an option's default or the public API is breaking: report it and stop for the owner. A defect in `ext/zsv/vendor/` is upstream's: report it there, never edit the tree.

## What to hunt — run the detector, do not just read

| Class | Detector |
|---|---|
| Stored `VALUE` the GC cannot see or move | each `VALUE` field of a struct in `ext/zsv/*.h` has a line in the mark and in the compact function; run the path under `GC.stress` and `GC.verify_compaction_references` |
| Raw pointer outliving its object | `RSTRING_PTR` / `zsv_get_cell` bytes used after a call that allocates, runs Ruby or advances the parser; `bin/check asan` |
| Exception unwinding through zsv | Ruby-touching code in a zsv callback outside `rb_protect`; a raising `#read` and a raising block, under `bin/check asan` |
| Leak or double release | close twice, close inside `each`, `break`, a raising block, a raising option, a second `#initialize`, a parser dropped unclosed then `GC.start` |
| `zsv_finish()` not exactly once | input with no trailing newline, then close, rewind and free paths |
| Rows or errors that differ from `CSV` | `bin/fuzz`; then the awkward inputs of `spec/CLAUDE.md` rule 2 through every entry point, compared with `csv_rows` |
| Data dropped silently | a row longer than `max_row_size` or wider than `max_columns`; the rows before a bad one, with `buffer_size` both small and larger than the input; a header `columns:` names that the data lacks; an ignored `enum zsv_status` |
| Option accepted and ignored | every key and value `docs/API_REFERENCE.md` does not list raises `ArgumentError` |
| Integer narrowing or overflow | `size_t` / `long` / `int` conversions and growth arithmetic with no range check; UBSan in `bin/check asan` |
| A doc, example or `llms.txt` line the code no longer matches | run the snippet in `bin/console`; read the sentence against `lib/zsv/options.rb` |
| Spec that proves nothing | break the guarded thing; if the spec stays green, the spec is the bug |
| Missing spec | an option, entry point or error path the area has that no spec exercises |
