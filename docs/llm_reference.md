# `leeni` Technical Reference for LLMs & AI Agents

> **Audience**: Autonomous coding agents (Claude Code, Antigravity, Cursor, OpenCode, Aider) and programmatic pipelines.  
> **Purpose**: Dense, token-optimized technical reference covering CLI flags, configuration schemas, exit codes, and diagnostic contracts. Zero prose filler.

---

## 1. Quick Execution Contract

When compiling LaTeX documents in a repository where `leeni` (or `l`) is available:

```bash
# Recommended compile invocation for all AI agents:
l -llm paper.tex

# With all folded warnings displayed:
l -llm -a paper.tex

# Programmatic JSON response:
l --json paper.tex
```

### Exit Codes
| Exit Code | Meaning | Agent Action |
| :--- | :--- | :--- |
| `0` | Compilation succeeded (or targets up-to-date). Output is empty in `-llm` mode if 0 diagnostics. | Proceed to next task. Target PDF `<stem>.pdf` is ready. |
| `1` | Compilation failed (syntax error, missing package, or warnings with `-W`). | Parse GNU diagnostic lines (`file:line: error: msg`) and edit source. |
| `2` | Command-line option error or invalid invocation. | Review CLI arguments. |

---

## 2. Core Architectural Invariants

- **Build Quarantine**: Compilation artifacts (`.aux`, `.log`, `.toc`, `.fls`, `.out`, `.nav`, `.snm`) reside in a per-project XDG cache directory by default. Only `<file>.pdf`, `<file>.bbl`, and `<file>.synctex.gz` are written to root.
- **Engine Selection Precedence**: CLI flag (`-e`) / symlink personality (`llua`, `lp`) $>$ `% !TEX program = <engine>` magic comment $>$ `.l.jsonc` `"engine"` $>$ default (`xelatex`).
- **Convergence Loop**: Multi-pass scheduler runs up to `passes` (default 5). Exits early if `.aux` digests match across passes. Executes BibTeX/Biber if citations are unresolved or `.bib` files modified.
- **Cache State**: Persisted in the project's build cache as `.build_state.json`. If inputs (`*.tex`, `*.bib`, styles) and CLI options match SHA256 hashes, exits `0` in 0 passes.

---

## 3. Comprehensive CLI Options Reference

| Flag | Long Form | Value Type | Default | Description |
| :--- | :--- | :--- | :--- | :--- |
| `-llm` | `--llm` | flag | `false` | **Primary agent profile**: Pure plaintext, folded warnings, silent on clean success. |
| `--json` | *(none)* | flag | `false` | Emit structured JSON result payload on stdout. |
| `-f` | `--force` | flag | `false` | Force initial LaTeX run unconditionally (bypasses build cache). |
| *(none)* | `--force-file` | flag | `false` | Force using specified file even if it matches `exclude_main_tex`. |
| `-u` | `--single-pass`| flag | `false` | Execute exactly 1 LaTeX pass without BibTeX/Biber or convergence passes. |
| `-n` | `--passes` | integer (1–10)| `5` | Maximum number of LaTeX compilation passes. |
| | `--max-errors` | integer | `20` | Stop a LaTeX pass after this many errors (`0`: never). `-a`, `--raw`, `--score` compile to the end. |
| `-b` | `--[no-]bib` | boolean | auto | Force or skip bibliography pass (Biber or BibTeX). |
| *(none)* | `--[no-]index` | boolean | `false` | Run `makeindex` when `.idx` changes. |
| `-e` | `--engine` | `x`,`l`,`p` | `x` (`xelatex`)| Compiler: `x` (`xelatex`), `l` (`lualatex`), `p` (`pdflatex`). |
| `-c` | `--clean` | flag | `false` | Remove the project cache and root auxiliary files before building. |
| `-C` | `--clean-only` | flag | `false` | Remove the project cache, legacy junk directories, and root auxiliary files, then exit. |
| *(none)* | `--junk-dir` | string | XDG cache | Override the build directory; `junk` selects the former local layout. |
| `-x` | `--explain` | flag | `false` | Print boxed plain-English explanations on first diagnostic occurrence. |
| `-a` | `--all` | flag | `false` | Display all diagnostics (disables warning folding and whatever suppression). |
| `-W` | `--werror` | flag | `false` | Treat alerts and warnings as fatal errors (exit code 1). |
| *(none)* | `--report [LEVEL]` | flag | - | Write a problem-report zip (diagnostics, build logs, environment; `full` adds sources) and print its path as `leeni: note: report written: ...`. Never sends anything. |
| *(none)* | `--doctor [TARGET]` | flag | - | Report engines, helper tools, cache state and quarantined builds (plain text; JSON with `--json`); TARGET shows one case, `clear` removes all cases, `prune` removes stale cached build directories. Exits without building. |
| *(none)* | `--final` | flag | `false` | Final-build profile: undefined references/citations, missing bib entries, unconverged builds and oversized floats are errors; draft leftovers (`\includeonly`, `draft`, `\linenumbers`, showkeys, todonotes) are alerts. Implied by `-z`, `-t`, `--arxiv`. |
| `-r` | `--raw` | flag | `false` | Print unfiltered raw stdout/stderr from TeX compilers. |
| `-s` | `--score` | flag | `false` | Suppress stdout; print numeric diagnostic counts only. |
| `-v` | `--verbose` | flag | `false` | Verbose logging; show raw overfull snippets. |
| `-T` | `--time` | flag | `false` | Print wall-clock execution time per pass. |
| `-m` | `--main` | flag | `false` | Print detected root `.tex` filename and exit. |
| `-M` | `--deps` | flag | `false` | Output Makefile dependency rule for document and exit. |
| `-z` | `--zip` | flag | `false` | Create self-contained portable zip archive of paper, styles, and figures. |
| *(none)* | `--zip-flat` | flag | `false` | Create portable zip with flattened/inlined `.tex` source. |
| `-t` | `--verify` | flag | `false` | Build the zip's contents in the cache sandbox with `--no-env`, compare PDF text, then zip that sandbox. |
| `-I` | `--make-indep` | flag | `false` | Convert the paper in place to compile with `--no-env` (styles to `styles/`, cited entries to `<doc>.bib`); verified in a sandbox first; originals saved in `archive/old_ver_yy_mm_dd_hh_mm.zip`. |
| `-Z` | `--zip-alone` | flag | `false` | Convert the paper in place as `-I` does, rebuild with `--no-env` in the cache sandbox, require no errors or alerts and a matching PDF, then zip that sandbox. |
| *(none)* | `--sandbox` | flag | `false` | After the build, rebuild an isolated copy (kept in the cache) with `--no-env` and compare PDFs; exit 1 on mismatch. |
| *(none)* | `--figs-archive-unused` | flag | `false` | Build; move files under `figs/` the build did not read (same-stem sources of used figures stay) and directories left empty to `archive/figs/`; adds `archive/` to an existing `.gitignore`. |
| *(none)* | `--dry-run` | flag | `false` | With `-I`: run the sandbox check and print copies and diffs; with `--bib-fix` or `--figs-archive-unused`: print the plan; change nothing. |
| *(none)* | `--bib-fix` | flag | `false` | Build; add missing entries, `@string` macros and `@preamble` blocks to the paper's local `.bib` from `bib_fix_sources` and `BIBINPUTS`; conflicts become `<key>_leeni_alt_N` entries with an alert; exit 1 if keys remain missing. |
| *(none)* | `--bib-missing` | flag | `false` | Build; print only cited keys missing from the bibliography, one per line; exit 1 if any is missing, 0 if none (regular output and exit 1 on build errors). |
| `-B` | `--bib-extract`| flag | `false` | Extract cited references into local standalone `.bib` file. |
| `--arxiv`| *(none)* | flag | `false` | Produce submission-ready, comment-stripped arXiv archive. |
| `--meta` | *(none)* | flag | `false` | Extract sanitized metadata and write `arxiv_<file>_meta.txt`. |
| `--update-if-changed` | flag | `false` | Skip overwriting target PDF if extracted text is unchanged (`pdftotext`). |
| `--no-env`| *(none)* | flag | `false` | Clear ambient `TEXINPUTS`, `BIBINPUTS`, and `TEXMFHOME`. |
| `--[no-]lock` | boolean | `true` | File locking concurrency protection (`flock`). |
| `--[no-]color` | boolean | auto | Terminal ANSI color escape sequences. |
| `--[no-]link` | boolean | auto | Terminal OSC 8 clickable hyperlinks. |
| `--alert-hbox` | float (pt) | `24.0` | Overfull `\hbox` size in pt promoted to **Alert**. |
| `--whatever-pt` | float (pt) | `2.5` | Overfull `\hbox` size in pt demoted to **Whatever** (suppressed). |
| `-cc` | `--compile` | flag | `false` | GNU standard compiler output (`file:line:col: severity: msg`). |
| *(none)* | `--[no-]mirror-subdirs` | boolean | `false` | Mirror project subdirectories into build directory (alias: `--[no-]copy-subdirs`). |
| `-G` | `--gitignore-init` | flag | `false` | Build the paper; if it builds, add the missing standard LaTeX & `junk/` rules (and `!**/figs/**/*.pdf`) to `.gitignore`, then exit 1 if git ignores an untracked project file the paper uses. |
| *(none)* | `--set-main-file` | string | `nil` | Set main document in local `.l.jsonc` and exit. |

---

## 4. Configuration Schema (`.l.jsonc`)

Local file: `./.l.jsonc` (or `./.leeni.jsonc`).
Global file: `~/.config/leeni/config.jsonc`.

```jsonc
{
  "main_file": "paper.tex",          // string (explicit main document to compile)
  "engine": "xelatex",               // "xelatex" | "lualatex" | "pdflatex"
  "passes": 5,                       // 1 .. 10
  "max_errors": 20,                  // 0: compile to the end
  // Set "junk_dir": "junk" only for a project-local build directory.
  "index": false,                    // boolean (makeindex)
  "update_on_diff": false,           // boolean (suppress PDF write if text unchanged)
  "time": false,                     // boolean (timing diagnostics)
  "raw": false,                      // boolean (unfiltered engine output)
  "trace": false,                    // boolean (log subprocess commands)
  "color": null,                     // true | false | null (auto)
  "links": null,                     // true | false | null (auto OSC 8 links)
  "theme": "blush",                  // "blush" | "catppuccin" | "tokyo-night" | "dracula" | "nord" | "ansi"
  "lock": true,                      // boolean (flock concurrency guard)
  "werror": false,                   // boolean (warnings are fatal)
  "alert_overfull_pt": 24.0,         // float (threshold for Alert tier)
  "whatever_overfull_pt": 2.5,       // float (threshold for Whatever tier)
  "suppress_whatevers": true,        // boolean (hide micro-noise)
  "suppress_warnings": false,        // boolean (hide standard warnings)
  "suppress_alerts": false,          // boolean (hide structural alerts)
  "bib_dirs": ["refs", "bib"],       // string[] (directories to scan for .bib files)
  "junk_subdirs": ["figs"],          // string[] (subdirs to pre-create in junk_dir)
  "auto_mirror_subdirs": false,      // boolean (mirror project subdirs into junk_dir)
  "exclude_main_tex": ["preamble*"], // string[] (globs ignored for main file detection)
  "exclude_source_tex": ["styles/*"] // string[] (globs ignored for brace/syntax audit)
}
```

---

## 5. Diagnostic Severity Tiers

| Tier | Severity Label | Definition & Examples | Default Behavior in `-llm` |
| :--- | :--- | :--- | :--- |
| **Errors** | `error:` | Hard compilation crashes preventing PDF output. Syntax errors, missing packages, undefined control sequences. | Emitted first (max 5 errors displayed). Suppresses all lower tiers. |
| **Alerts** | `warning: [alert]` | Silent flaws that compile with exit code 0 but corrupt document semantics. Inverted `\label` before `\caption`, overfull `\hbox` or `\vbox` $\ge 24\text{pt}$, floats too large for the page, unused `\documentclass` options, text font switches ignored inside math, unconverged builds, repeated `.bib` entries, duplicate hyperlink destinations, mixed page sizes, Type 3 raster fonts. Duplicate labels, unclosed groups at `\end{document}`, missing `\include` targets, missing glyphs, and no pages of output are errors. | Displayed in plaintext. Counted towards `-W` fatal errors. |
| **Warnings**| `warning:` | Standard typesetting notices. Undefined citations, undefined `\ref`, overfull `\hbox` ($2.5\text{pt} < \text{pt} < 24\text{pt}$). | Folded: top 2 instances displayed + summary count note. |
| **Whatevers**| `note:` | Harmless cosmetic noise. Micro-overfull `\hbox` ($\le 2.5\text{pt}$), `hyperref` bookmark math removals, font substitutions. | **Suppressed** by default. Shown only with `-a`. |

---

## 6. Behavior of `-llm` Mode

1. **Zero ANSI / OSC 8**: Guaranteed plaintext. No `\e[` sequences, no OSC 8 hyperlinks `\e]8;;`.
2. **Silence on Clean Success**: If exit code is 0 and no actionable alerts/warnings exist, output is 0 bytes.
3. **Category Folding**: Undefined citations, references, and overfull boxes show at most 2 instances:
   ```text
   paper.tex:12: warning: [alert] undefined citation 'knuth1984'
   paper.tex:15: warning: [alert] undefined citation 'lamport1994'
   leeni: note: 48 more undefined citations in paper.tex (pass -a to show all)
   ```
4. **Log-Tail Fallback on Crash**: If engine exits non-zero without a standard regex match:
   ```text
   paper.tex:1: error: compilation failed with unclassified error
   paper.tex:1: note: compiler log tail:
   > ! Emergency stop.
   > <read 2> \relax
   > l.42 \include{missing}
   ```

---

## 7. `--json` Schema Specification

```json
{
  "success": false,
  "exit_code": 1,
  "pdf_path": null,
  "summary": {
    "errors": 1,
    "alerts": 0,
    "warnings": 2,
    "whatevers": 0
  },
  "diagnostics": [
    {
      "file": "paper.tex",
      "line": 42,
      "col": 1,
      "tier": "errors",
      "category": "undefined_control_sequence",
      "message": "undefined control sequence \\myTypo",
      "token": "\\myTypo",
      "hint": "did you mean \\myType?",
      "index": 0,
      "repeat_count": 1
    }
  ],
  "folded_counts": {},
  "log_tail": null
}
```

Overfull/underfull box diagnostics also carry `box_kind` (`paragraph`, `heading`, `alignment`, `detected_line` or `other`, from the TeX header form: `in paragraph at lines N--M` vs `detected at line N`, which is how display math and alignment rows are reported), `line_end` (span end, when the header gives one) and `snippet` (cleaned echo of the offending text, when TeX printed any). `heading` replaces `paragraph` when the box is the head line of a `\section`-family command or of a titled theorem-like environment whose text starts right after its opening lines (the unbreakable "Theorem N (Title)." head is the likely culprit); `heading` then holds `section` or the environment name. For `paragraph` boxes, `math_line` and `math_chars` give the start line and non-space size of the longest inline math span (`$..$`, `\(..\)`, `\begin{math}`) in the box's lines, when it has at least 20 characters; `$` spans are paired only for an even count with no `$$`. Source-side hints (heuristic, from `lib/leeni/box_context.rb`): `env` and `env_start` (for `detected_line` boxes, the display that closes on that line: `align*`, `equation*`, `\[ ... \]` or `$$`; for paragraph boxes, the innermost enclosing environment other than `document`), and for displays with several rows `rows` and `widest` (line range of the row with the most source characters; a rough guess).

In `-llm` text output, alerts and warnings are sorted alerts-first, then by file and line, and box lines end with `[box: paragraph 87-95 in lemma from 85 (longest inline math: line 88, 61 chars)] "snippet"`, `[box: heading 98-100 in theorem from 95]` or `[box: detected-line in align* 74-84 (3 rows, widest 80-83)]`.

---

## 8. Common LaTeX Errors & Agent Remediations

| Error Pattern | Root Cause | Agent Remediation |
| :--- | :--- | :--- |
| `undefined control sequence \foo` | Typo in macro or missing package. | Verify spelling; check if `\usepackage{...}` is required in preamble. |
| `Inverted \label before \caption` | `\label` placed before `\caption`. | Move `\label{...}` to immediately *after* `\caption{...}` inside float. |
| `Missing $ inserted` | Math symbol (`_`, `^`, `\alpha`) in text mode. | Wrap symbol in `$ ... $` or escape (`\_`). |
| `File ended while scanning use of` | Unclosed brace `{` or environment argument. | Check line for missing closing brace `}`. |
| `\begin{env} ended by \end{other}` | Mismatched environment tags. | Ensure `\begin{foo}` matches `\end{foo}`. |
| `Package biblatex Error: File ... not found` | Missing compiled `.bbl` or backend mismatch. | Run `l -f` to force rebuild; verify `bib_dirs` in `.l.jsonc`. |
| `Token not allowed in a PDF string` | Math or formatting macro inside `\section{...}`. | Use `\texorpdfstring{$O(n)$}{O(n)}` in section title. |
| `Overfull \hbox ... (>= 24pt)` | Line extends >8.5mm past page margin. | Add discretionary hyphen `\-` or wrap offending text in `sloppypar`. |
| `Overfull \hbox ... [bib entry key]` | biblatex sets the bibliography without extra stretch; XeLaTeX also lacks font expansion. | Add `\AtBeginBibliography{\emergencystretch=3em}` to the preamble. |
