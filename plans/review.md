# Plan: focused review of the changes since the December 24 deep review

Status: planned, not started (written 2026-12-30, at 1.1.2).

## Why focused, not full

The last deep review, [`docs/review-2026-12-24.md`](../docs/review-2026-12-24.md), covered
1.0.117, and its resolution summary says all verified findings were fixed. Repeating it over
the whole code base (about 23,000 lines) would mostly cover the same ground. About 1,700 lines
were added to `leeni` and `lib/` since that report was committed (`2c60d46`), and it did not
cover them.

Do this review before adding more features. Keep the next full review for after a larger batch
of changes.

## Scope, in order of risk

```bash
git diff 2c60d46 HEAD -- leeni lib      # items 1, 2 and 4
git log --oneline 4bdf6b9..2c60d46      # item 3: the fixes for the review's findings
```

1. **Error limit** (`7a14be1`; `lib/leeni/error_limit.rb`, `build_runtime.rb`). It kills TeX in
   the middle of a pass, cuts the log, and restores or deletes `.aux`, `.toc`, ... A mistake
   could stop a good build or leave bad auxiliary files. Written and tested in one session, so
   it needs an independent reader.
   - Can text of a document that builds cleanly be counted as errors?
   - Do the stale `.bbl`/`.aux`, quarantine and xelatex-preview reruns still work after a stopped pass?
   - Can the files that are put back cause errors that do not go away?
   - Is the count honest in every output mode, including `--json` and `--diagnostics`?
2. **Up-to-date check** (`8a19d5e`, the mtime and size cache for `targets_up_to_date?`). A mistake
   silently leaves an old PDF.
   - Edits within the timestamp resolution, same-size edits, restored mtimes, `git checkout`, clock changes.
3. **The December 24 fixes** (locking, deletion, path confinement, configuration trust). Many
   commits in one day, tested, with no second review on record.
   - Does each fix cover the finding it names? Did any of them break a normal use?
4. **Options and diagnostics restructuring** (`c53aa6d`, `9e9a5bd`, `991ade8`), `--analyze-log`
   (`7533b84`) and `--diagnostics` (`fbb7f29`). Lower risk: mistakes mostly show as wrong output.

## Run it on real papers too

The `URI::RFC2396_PARSER` crash was there before the December review, which did not find it;
building a real book did. Alongside reading the code:

- [ ] Run `tools/compare_corpus` on a batch of real papers, with `-b` against an earlier summary if there is one.
- [ ] Repeat some builds in a terminal with hyperlinks on (the crash happened only then), and with `-a`, `-llm`, `--json` and `--emacs`.
- [ ] Use the oldest Ruby at hand. CI runs the fast tests on 3.1 to 3.3 without TeX, so real builds are tested only locally.

Never commit names or content of private papers: the repository is public.

## Not part of this review

Six modules are within about 20 lines of the 800-line soft limit: `error_catalog_data.rb`,
`builder.rb`, `build_runtime.rb`, `diagnostic_log_parsing.rb`, `config.rb` and
`diagnostic_summary.rb`. Split each one the next time it is worked on.

## To decide before starting

- A report only, or fixes as well (one tested commit per fix)?
