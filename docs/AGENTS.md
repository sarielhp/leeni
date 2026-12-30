# Agent Instructions for Maintaining `leeni`

This document provides architectural guidelines, core invariants, development workflows, and acceleration instructions for AI agents and maintainers working in the [`leeni`](leeni) repository.

> [!NOTE]
> **Work in progress**: the diagnostic-correctness work (real-world corpora, `tools/texse_corpus`, `tools/fault_corpus`) has a handoff document, [`docs/handoff.md`](handoff.md), with its state, open items and how to resume. Read it before continuing that work, and update it when you stop.

---

## 1. Core Architecture & Repository Layout

- **Primary Executable**: [`leeni`](leeni)
  - Modular Ruby executable (`#!/usr/bin/env ruby`) with zero-build development workflow (`require_relative 'lib/leeni/...'`).
  - Supports symlink personalities (`l`, `lw`, `ll`, `llua`, `latex_clean`, `latex_file_in_dir`, `latex_env_free`).
- **Modular Core Library (`lib/leeni/`)**:
  - `version.rb`: Canonical version string, executable path, and constants.
  - `tmp_space.rb`: `LeeniTmp`, the standards `ProjectTmp` helper (identical to `tools/tmp_space.rb`) with project `leeni`: the only way to create temporary files, under `<tmpdir>/<user>/leeni/<purpose>/`, private, swept of entries older than 24 hours; build locks live in its `locks/`.
  - `color.rb`: ANSI color rendering via `Rainbow` with graceful plain-text `NullString` fallback.
  - `compatibility.rb`: Environment adjustments for vendor styles (e.g. `revtex4`).
  - `config.rb`: Unified JSONC configuration loader (`.l.jsonc`, `~/.config/leeni/config.jsonc`) and quote-aware parser.
  - `build_workspace.rb`: XDG cache location and per-project build directory resolution.
  - `utils.rb`: Engine detection, main file discovery heuristics, noise filtering, and directory cleanup.
  - `cli_options.rb`: The OptionParser declarations of the CLI (one method per help group), called by `LatexCLI.build_option_parser` in `leeni`.
  - `brace_checker.rb`: Lexical environment-scoped brace validator and AUCTeX formatter.
  - `flattener.rb`: TeX input tree resolution, comment stripping, and flattening.
  - `meta_extractor.rb`: Paper metadata parsing (title, authors, abstract, comments).
  - `diagnostics.rb`: LaTeX compilation log diagnostic analysis, AUCTeX error extraction, and 4-tier categorization.
  - `builder.rb`: Compilation lifecycle manager, convergence scheduler, caching, and output finalization.
  - `build_runtime.rb`: Locking, cache workspace preparation, compiler execution, timeouts, and LaTeX passes.
  - `relatex_synctex.rb`: Opt-in background `relatex synctex` run (lualatex, `relatex_synctex`): shared pinned build date, pid file and log in the build directory, stopped on failure and by the next build; `xelatex_preview` runs leeni's passes with xelatex and relatex with `--replace-pdf`; a failed xelatex pass raises `PreviewFailed`, the passes rerun with lualatex, and on success `report_preview_failure` fails the build with the kept xelatex log's errors (`err_xelatex_preview`); relatex gets `--tag-off` for an untagged build. `TAG_OFF_HOOK` (builder.rb) precedes every untagged pass (`--tag-on`/`--tag-off`, config `tagging`).
  - `draft_passes.rb`: Draft LaTeX passes (`-draftmode`, xelatex `-no-pdf`) only before a pass that is certain to follow (bibliography or index tool known to run); a draft that ends the loop gets a regular pass at once.
  - `error_limit.rb`: `--max-errors` (config `max_errors`, default 20; `-a`, `--raw`, `--score` compile to the end): watches the engine's output, kills it when one error too many begins, cuts the pass log there with a marker line that every report turns into a note, and puts back the `.aux`, `.toc`, ... from before the pass (not twice in a row). An error counts only with its `l.<line>` context, and not when the next pass may resolve it (`TRANSIENT_ERRORS`).
  - `index_pass.rb`: makeindex pass for `--index`: when it runs, running it, and index staleness for the build cache.
  - `bib_missing.rb`: `--bib-missing`: the build runs with stdout buffered; a clean build prints only the cited keys with no bibliography entry (from the build directory, so cached builds work), and a failed build replays the buffered output.
  - `bibkit_scanner.rb`, `bibkit_collection.rb`, `bibkit_fixer.rb`: Bibkit, the standalone `.bib` library (standard library only, never prints): tolerant scanner keeping original bytes, file/collection indexes over BIBINPUTS-style search paths, comparison and the `--bib-fix` planner. See [bibkit.md](bibkit.md).
  - `bib_checks.rb`: Checks on the `.bib` files a paper uses (Bibkit scan problems such as `%` inside an entry, cached by size and mtime in the build directory; unresolved `--bib-fix` alternatives), raised as alerts; also names the `%` cause in BibTeX's "expecting a `,'" failure.
  - `bib_fix.rb`: `--bib-fix`: build, check the bibliography is local, plan with Bibkit, write with `.bak`, rebuild.
  - `packager.rb`: Portable zip archive bundler (`-z`), active figure source discovery, and styles isolation.
  - `arxiv.rb`: Sanitized, flattened arXiv submission packager and sandbox verification.
  - `sandbox.rb`: `--sandbox` check in a persistent cache sandbox (`$XDG_CACHE_HOME/leeni/sandboxes/`), rebuilt with `--no-env`; `--zip-alone` zips it.
  - `make_indep.rb`: In-place `--make-indep` (`-I`) conversion so a paper compiles with `--no-env`; verified in a sandbox before the project is touched, originals saved to `archive/old_ver_yy_mm_dd_hh_mm.zip`.
  - `cli_targets.rb`: CLI target dispatch for builds, metadata, bibliography extraction, and arXiv workflows.
- **Workflow & Quality Tooling** (`tools/`):
  - [`tools/gate_audit_code`](tools/gate_audit_code): High-performance AST metrics auditor enforcing cognitive complexity, depth, and method sizing.
  - [`tools/bundle`](tools/bundle): Compiles modular `lib/` components into a single standalone executable. New modules go in its `MODULE_ORDER`; top-level `require`s of the sources are collected into the bundle header automatically (indented, optional ones stay in place).
  - [`tools/gate`](tools/gate): Tiered quality gate (`--fast`, `--medium`, `--full`) verifying syntax, code metrics, and tests.
  - [`tools/setup_ruby_dev`](tools/setup_ruby_dev): Automated environment auditor and installer for Ruby gems, LSPs, and CLI tools.
  - [`tools/install`](tools/install): Bundles `leeni` into a standalone binary at `~/bin/leeni` with `~/bin/l` symlink.
  - [`tools/bump`](tools/bump): Increments the version, runs the full gate on that version, commits, and atomically publishes the branch and tag.
  - [`tools/release`](tools/release): Commits checked changes, runs `tools/bump`, and installs after publication unless `--no-install`; steps already done are skipped.
  - [`tools/test_error_corpus`](tools/test_error_corpus): Runs the error-corpus expectations (`docs/errors/*/expected.json`, also in the medium test tier); `--draft` prints the current diagnostics of a new case.
  - [`tools/compare_corpus`](tools/compare_corpus): Builds real papers (arXiv samples, or entry.json + paper/ directories) with leeni and with latexmk and flags disagreements (missed errors, stricter failures, page count, PDF text, unresolved references); `-b` compares with an earlier summary.
  - [`tools/mutate_corpus`](tools/mutate_corpus): Injects realistic faults into papers that build clean and checks leeni against the injected line and against TeX (crashes, hangs, invalid JSON, `-llm`/`--json` disagreement, missed or line-less errors, worse locations than TeX, recovery after the fault is reverted).
  - [`tools/fault_corpus`](tools/fault_corpus): Runs leeni on a corpus of known faults (TeXFix-Bench, prepared in the ignored `datasets/texfix/corpus`): each broken document is judged against its fix line and TeX's first error, and its fixed version must build clean; `-p N` samples N tasks per fault type.
  - [`tools/texse_corpus`](tools/texse_corpus): Real failing documents from TeX Stack Exchange (in the ignored `datasets/texse`): `fetch` questions by tag and title words, `prepare` the next batch of documents that still fail under pdflatex, `run` leeni on it and list where its first error differs from TeX's, for review.
- **Automated Test Suite** (`test/`):
  - `test/test_*.rb`: Fast regression and end-to-end tests using `minitest`.
  - `test/fixups/`: ArXiv test repair records and schema.
- **Documentation & Configuration**:
  - [`README.md`](README.md): User-facing feature reference, options, and architecture guide.
  - [`docs/`](docs/): Comprehensive technical guides (`arxiv.md`, `diagnostics.md`, `configuration.md`, `orchestration.md`, `advanced_topics.md`, `architecture.md`) and [`docs/errors/`](docs/errors/) error catalog.
  - [`AGENTS.md`](AGENTS.md): Machine-readable contract and developer guidelines for AI agents.

---

## 2. Invariants & Strict Rules

- **Function Complexity & Sizing Invariant (Cognitive Complexity + Tiered Sizing)**:
  - **Cognitive Complexity — Hard Limit ≤ 15**: Methods must not exceed a cognitive complexity score of 15. Control jumps, nested branches, and state-dependent logic must be decomposed into named helpers.
  - **Nesting Depth — Hard Limit ≤ 4**: No code may be indented more than 4 control-flow levels deep (`def` -> level 1 -> level 2 -> level 3 -> level 4). Reaching level 5 requires immediate helper extraction. Allows natural resource blocks (`Dir.chdir`, `with_lock`) and nested algorithms (like 2D loops or edit distance).
  - **Tiered Length Ceiling**:
    - **Algorithmic / Logic Functions**: **Hard limit 80 lines**.
    - **Declarative / "Dumb" Functions**: **Up to 120 lines** allowed IF and ONLY IF Cognitive Complexity is ≤ 5 (e.g. CLI `OptionParser` option declarations, configuration dictionaries, or pure linear step pipelines).
  - **Data vs Logic Separation**: Large lookup dictionaries, explanation mappings, and static string tables must live in frozen module constants, never inside function bodies.
- **File Sizing Guidelines**:
  Keep methods concise and maintain modular files in the **300–700 line** range (soft warning at 800 lines, hard limit 1100 lines). Never split a file across a method body.
- **Language Policy**:
  All scripts, tooling, and test runners must be written in idiomatic **Ruby** (`#!/usr/bin/env ruby`). Do not introduce Python, Bash, Sed, or Awk scripts.
- **Canonical Interface & Anti-Alias Policy (Strict No Redundant Aliases)**:
  Maintain a strictly minimal, clean CLI hierarchy without redundant aliases. Aliases blow up the command-line interface of a program. Every command-line option must have at most one canonical long name and optionally at most one single-letter shortcut (e.g. `-f, --force`, `-u, --single-pass`). Never add multiple single-letter shortcuts (e.g. `-u` and `-1` to the same command) or multiple long option names (e.g. `--single-pass` and `--one-pass`) to the same command. A single-letter shortcut is fine, but two single-letter shortcuts to the same command are strictly prohibited.
- **Temporary Files (one private tree, swept daily)**:
  Every temporary file or directory goes through `LeeniTmp` (`lib/leeni/tmp_space.rb`, the standards `ProjectTmp` helper with project `leeni`) and lives under `<tmpdir>/<user>/leeni/<purpose>/`, so the system temporary directory holds one entry per user. `LeeniTmp.mktmpdir(purpose)` first removes entries older than 24 hours (never a held lock file), including old-style `<tmpdir>/leeni_*` leftovers. `tools/test` runs every test file with `TMPDIR` and `XDG_CACHE_HOME` inside the tree, and `test/test_env.rb` (loaded first by every test file) does the same for a test file run on its own. A project that itself lives in the tree builds in its `builds/`, not in the cache. Never call `Dir.mktmpdir`, `Dir.tmpdir` or `Tempfile` directly or name a literal `/tmp` path (tests may use `Dir.mktmpdir`); the gate rejects it (`check_temporary_files` in `tools/tooling.rb`). A line may opt out only with `# tmp-exempt: <reason>`, e.g. a temporary file beside its target that is renamed over it. Caches are not temporary files: the per-project build directories stay in `$XDG_CACHE_HOME/leeni/` (see Isolated Build Output) under the `cache_days` policy. See the standards README, "Temporary and cached files".
- **Isolated Build Output (XDG cache by default)**:
  All intermediate build artifacts must remain confined to the per-project build directory under `$XDG_CACHE_HOME/leeni/projects/` (falling back to `~/.cache`). Explicit `--junk-dir junk` preserves the project-local compatibility layout. Only final targets (`<file>.pdf`, `<file>.bbl`, `<file>.synctex.gz`) are exported to the project root. Cache state lives in the build directory's `.build_state.json`.
- **Engine Support**:
  `xelatex` is the default engine, with `lualatex` and `pdflatex` supported as alternatives.
- **Dependency Minimalism**:
  Rely on Ruby standard library modules (`fileutils`, `open3`, `optparse`, `tmpdir`, `shellwords`) and minimal mature gems (`rainbow`, `minitest`).
- **Quality Gate Integrity — Strictly Never Skip**:
  Skipping or bypassing the quality gate is strictly forbidden under any circumstances. Releases, bumps, and changes must pass the required gate tier without exception.
- **Async Execution & Reactive Wait (Zero Polling)**:
  When any command runs longer than 10s and is detached to the background as an async task, the agent **must not** enter a polling loop with `manage_task(action: 'status')` or set sleep timers with `schedule`. The agent must output a single concise notification and **stop calling tools** to yield the turn. The Antigravity environment will automatically wake up the agent via a `<SYSTEM_MESSAGE>` when the command finishes.

---

## 3. The `leeni` Execution Contract

Any modifications to compilation logic must honor the following invariants:

1. **Intelligent Convergence Pass Model**:
   - **Default**: Tracks source dependencies via `-recorder` (`.fls`) and SHA256 build state. Exits in 0 passes if targets are up to date; runs 1 pass if citations/labels are stable; runs pre-primary BibTeX/Biber if `.bib` changed; and only executes extra passes (up to `-n`, default 5) when `.aux` changes or rerun is requested in logs.
   - **Force Rebuild (`-f` / `--force`)**: Bypasses the initial up-to-date check and forces the first LaTeX pass, continuing with subsequent passes and BibTeX only if needed for convergence.
   - **Single Pass (`-u` / `--single-pass`)**: Executes exactly 1 LaTeX pass with bibliography passes disabled (forces a single rebuild pass and exits immediately).
   - **`lw`**: A shortcut identical to `l`, kept for existing editor and shell setups. Incremental behaviour is unconditional (`targets_up_to_date?`); there is no `--fast` option.
2. **Bibliography Safety**:
   - Detect tool automatically: Biber (via `.bcf` / `.run.xml`) or BibTeX (via `\bibdata` and `\citation` in `.aux`).
   - Root `.bbl` is only overwritten if the generated build-directory `.bbl` contains valid bibliography entries (`\bibitem` or `\entry`).
   - `.bbl.bak` is preserved during updates.
3. **Target PDF Update Guard (`--update-if-changed`)**:
   - When `--update-if-changed` is active and `pdftotext` is available, skip replacing the target PDF if the extracted text layout matches the existing PDF (prevents document viewers from reloading on non-visual edits).
4. **Portable Paper Bundling (`-z` / `--zip`)**:
   - Gathers input dependencies from `.fls`, filtering out system TeX Live packages (`texmf-dist`).
   - Discovers companion figure source files (`.fig`, `.ipe`, `.isy`, `.svg`, `.asy`, `.gp`, `.gnuplot`, `.py`, `.R`) matching compiled figure stems and stripped view suffixes.
   - Preserves compiled `.bbl` and skips BibTeX/Biber passes when valid `.bbl` exists and no `.bib` files are present.
   - Supports supplementary assets via trailing `-- <files...>`.
   - Default `inject_styles: false` places styles in root for universal journal compatibility without modifying `.tex` source code.
5. **Sandbox Portability Verification (`-t` / `--verify`)**:
   - Stages the bundle into the persistent cache sandbox (`$XDG_CACHE_HOME/leeni/sandboxes/<project>/paper`, shared with `--sandbox` and `--zip-alone`).
   - Compiles with `leeni --no-env` (wiping ambient `TEXINPUTS`, `BIBINPUTS`, `TEXMFHOME`).
   - Compares PDF text layout against the paper's PDF with `pdftotext -layout`, then zips the sandbox.
6. **Agent & LLM Compilation Profile (`-llm` / `--llm`)**:
   - Autonomous coding agents must invoke `l -llm [file.tex]`.
   - Guaranteed plaintext: zero ANSI escape codes (`\e[...]`), zero OSC 8 terminal hyperlinks (`\e]8;;`).
   - 100% silent `exit 0` on clean builds and cached up-to-date targets.
   - Automatic warning folding (2 examples + count note for undefined citations, undefined references, and overfull boxes).
   - Low-severity notes (`whatevers`) suppressed by default.
   - Automatic log-tail fallback on unclassified compiler crashes.
   - Structured JSON output available via `--json`.
   - Complete token-optimized technical reference: see [docs/llm_reference.md](llm_reference.md).

---

## 4. Development Workflow & Automated Tooling

> [!IMPORTANT]
> **User Command Convention — "Make <something>" & "Release"**:
> An instruction from the user saying `"Make <something>"` (or `"make <something>"`) is shorthand to run `./tools/<something>`. For example:
> - `"Make install"` or `"make install"` ➔ `./tools/install -v`
> - `"Make bump"` or `"make bump"` ➔ `./tools/bump`
> - `"Make gate"` or `"make gate"` ➔ `./tools/gate --medium`
> - `"Make audit"` or `"make audit"` ➔ `./tools/gate_audit_code`
> - `"release"` or `"Release"` (or `"make release"`) ➔ Automatically triggers `./tools/release` (commits current changes, runs `tools/bump` with `tools/gate --full`, tags, pushes upstream, and runs `tools/install` to `~/bin/leeni`). If the user does not specify a commit message, generate a concise descriptive commit message.
> There is no Makefile in this repository; do not create one.

> [!IMPORTANT]
> **Black-Box Repository Tooling (No Source Reading)**:
> The scripts in `tools/` (`tools/check`, `tools/build`, `tools/lint`, `tools/gate`, `tools/commit`, `tools/bump`, `tools/release`, `tools/install`) are fixed repository contracts.
> Do NOT read, parse, or reverse-engineer the source code of `tools/` scripts when executing workflows. Invoke them directly using their documented CLI options.

Always execute quality workflows through the provided scripts:

### 1. `tools/check` (Repository Quality Gate)
- Runs the default quality gate (`tools/gate --fast`) ensuring syntax, code metrics, and fast unit tests pass.
- **Trigger**:
  ```bash
  rtk proxy tools/check
  ```

### 2. `tools/gate` (Tiered Quality Gate)
- `--fast` (default) checks Ruby syntax and deterministic unit tests. Run it after every edit.
- `--medium` adds practical real-LaTeX integration tests. Run it after roughly ten fast checks and before committing or changing build logic.
- `--full` adds long-running integration, BWS, archive/visual verification, and ArXiv corpus tests. Run it before bumping or pushing, and in CI.
- Every tier checks Ruby syntax across `leeni`, `tools/`, and `test/`.
- **Trigger**: Run the appropriate tier continuously during development.
  ```bash
  rtk ./tools/gate --fast
  rtk ./tools/gate --medium
  rtk ./tools/gate --full
  ```

### 3. `tools/setup_ruby_dev` (Environment & Tooling Auditor)
- Audits and provisions local gems and system binaries.
- **Audit mode**:
  ```bash
  ./tools/setup_ruby_dev --check-only
  ```
- **Auto-install mode**:
  ```bash
  ./tools/setup_ruby_dev
  ```

### 4. Static Analysis & Linting
- Verify code style and syntax offenses:
  ```bash
  rtk rubocop leeni tools/ test/
  ```
- Automatically correct safe offenses:
  ```bash
  rtk rubocop -A leeni tools/ test/
  ```

### 5. `tools/commit` (Checked Commit Workflow)
- Runs the gate verification and creates a validated commit with the specified commit message.
- **Trigger**:
  ```bash
  rtk proxy tools/commit "Your descriptive commit message"
  ```

### 6. `tools/install` (Local Binary Installation)
- Copies `leeni` to `~/bin/leeni` (setting permissions to `0755`).
- Creates symbolic link `~/bin/l -> leeni`.
- **Trigger**:
  ```bash
  ./tools/install
  ```

### 7. `tools/bump` (Version Bump, Tag & Push Workflow)
- Ensures working tree is completely clean (aborts if uncommitted changes exist).
- Increments version by +0.0.1 (patch by default, or `--major` / `--minor`) in [`lib/leeni/version.rb`](lib/leeni/version.rb).
- Runs [`tools/gate --full`](tools/gate) against the new version, commits, and atomically pushes the branch and tag to the configured upstream.
- Use `--resume` to finish an interrupted release without incrementing the version again.
- Use `--abandon` to drop an interrupted release that published nothing (e.g. when the fix needed its own commit, so `--resume` refuses); never delete `.git/tooling-release.json` by hand.
- Every `tools/` script prints its help and runs nothing for `-h`/`--help`.
- **Trigger**:
  ```bash
  ./tools/bump
  ```

### 8. `tools/release` (Full Release & Publication Workflow)
- Triggered automatically whenever the user types `"release"` or `"Release"` (or `"make release"`).
- Runs `tools/commit`, followed by `tools/bump` (which runs `tools/gate --full`, tags, and pushes upstream), and automatically installs the binary to `~/bin/` (`tools/install`).
- **Trigger**:
  ```bash
  tools/release "Your release commit message"
  ```

---

## 5. Pre-Installed Tooling & Acceleration

The following developer tools are pre-configured in the environment:

| Tool | Location / Command | Purpose for AI Agents |
| :--- | :--- | :--- |
| **`ast-grep` (`sg`)** | `sg` (in `PATH`) | **Structural AST search & rewrite.** Use `sg -p '<pattern>' -l ruby` instead of fragile regex searches. |
| **`rubocop`** | `rubocop` (Ruby gem) | **Static analysis & formatting.** Lint and auto-correct Ruby code. |
| **`ruby-lsp`** | `ruby-lsp` (Ruby gem) | **Shopify Language Server.** Fast symbol navigation, definitions, and code intelligence. |
| **`repomix`** | `repomix` (in `PATH`) | **Repository context packer.** Generates token-optimized codebase snapshots for LLM prompts. |
| **`pdftotext`** | `pdftotext` (in `PATH`) | **Poppler PDF text extractor.** Enables text diff verification in `leeni --update-if-changed`. |
| **`minitest`** | Ruby gem | **Unit test runner.** Powers `tools/gate` and `test/test_*.rb`. |
| **`rainbow`** | Ruby gem | **Colorized diagnostics.** ANSI color rendering in terminal output. |

> [!NOTE]
> **Sandboxing & Host Tool Access**:
> Developer tools such as `rubocop`, `ruby-lsp`, `rainbow`, `minitest` (user gems in `~/.local/share/gem/`) and CLI binaries like `ast-grep` and `repomix` (in `~/.local/bin/`) reside on the host system.
> In sandboxed agent environments (e.g. Bubblewrap or Antigravity default sandbox mode), paths outside the repository workspace are isolated, masking `~/.local/bin/` (except `agy`) and `~/.local/share/gem/`.
> If a required pre-installed tool (such as `rubocop`) is reported missing or if pushing commits/tags upstream fails during `tools/check`, `tools/gate`, `tools/commit`, or `tools/release`, this is an artifact of sandbox filesystem/network isolation. Run the command outside the sandbox (`BypassSandbox: true`) where the host environment tools and network reside, rather than inspecting `tools/` source or attempting to reinstall gems.

---

## 6. Adversarial Audit Lenses

When reviewing, refactoring, or evaluating changes to `leeni`, evaluate across these 5 domain lenses:

1. **Systems & Concurrency**:
   - File locking (`--lock` with `flock`) must prevent race conditions without deadlocking.
   - Child process execution via `Open3.capture2e` must handle process exit statuses and signal termination gracefully.
2. **Correctness & Heuristics**:
   - Main file heuristic detection must accurately resolve `main_file` config, directory name matching, and candidate filtering without false positives.
   - Auxiliary file hashing (`compute_aux_hash`) must accurately reflect all `.aux` changes across subdirectories.
3. **Resilience & Fault Tolerance**:
   - Missing compilers (`xelatex`, `biber`, `bibtex`) or system tools must fail fast with actionable error messages.
   - Subprocess noise (METAFONT, `mktextfm`) must be filtered cleanly without suppressing underlying TeX errors.
4. **Performance & Incremental Efficiency**:
   - `targets_up_to_date?` must avoid redundant LaTeX and bibliography passes whenever the cached build state is valid.
   - Text diff checking (`-d`) must avoid disk writes and unnecessary PDF viewer reloads when content is identical.
5. **CLI Consistency & User Experience**:
   - Clean, readable `-h` help text.
   - Colorized diagnostic outputs with fallback to plain text if `rainbow` is absent or `--emacs` is supplied.

---

## 7. Agent Batching & Efficiency Guidelines

- **Autonomous Batching**:
  Combine code edits, test updates, and quality gate verification (`tools/gate`) within a single agent turn instead of requesting piecemeal confirmations.
- **Fast Feedback**:
  Execute `./tools/gate` for sub-second verification after making modifications.
- **AST Pattern Refactoring**:
  Use `ast-grep` (`sg`) to inspect or transform method signatures and patterns:
  ```bash
  sg -p 'def $NAME($$$ARGS) $$$BODY end' -l ruby leeni
  ```
- **Async Background Tasks & Reactive Wait**:
  `run_command` has a 10s synchronous timeout (`WaitMsBeforeAsync: 10000`). When a task runs in the background:
  - **Never poll**: Do NOT call `manage_task(action: 'status')` or loop in turns.
  - **Yield immediately**: Post a single concise update explaining the operation is running in the background, and invoke **zero tools** in that turn.
  - **Await reactive wakeup**: The Antigravity platform automatically wakes the agent with a `<SYSTEM_MESSAGE>` containing the exit code and complete output as soon as the background task finishes.
  - **Never skip quality gates**: Impatience or long execution time is never a justification to bypass `--full` or skip checks.
