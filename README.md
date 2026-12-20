# Leeni

<p align="center">
  <a href="https://sarielhp.github.io/leeni/"><strong>Website & Documentation</strong></a> •
  <a href="https://github.com/sarielhp/leeni"><strong>GitHub Repository</strong></a> •
  <a href="https://sarielhp.github.io/leeni/gallery.html"><strong>Diagnostic Gallery</strong></a>
</p>

<p align="center">
  <a href="https://github.com/sarielhp/leeni/actions/workflows/ci.yml"><img src="https://github.com/sarielhp/leeni/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/sarielhp/leeni/releases/latest"><img src="https://img.shields.io/github/v/release/sarielhp/leeni?color=blue&label=release" alt="Release"></a>
  <a href="https://www.ruby-lang.org"><img src="https://img.shields.io/badge/ruby-%3E%3D%203.0-red.svg" alt="Ruby >= 3.0"></a>
  <img src="https://img.shields.io/badge/platform-Linux%20%7C%20macOS%20%7C%20Windows-lightgrey.svg" alt="Platform">
  <img src="https://img.shields.io/badge/engines-XeLaTeX%20%7C%20LuaLaTeX%20%7C%20pdfLaTeX-blueviolet.svg" alt="Engines">
  <a href="docs/llm_reference.md"><img src="https://img.shields.io/badge/AI%20Agents-Claude%20%7C%20Cursor%20%7C%20Aider-success.svg" alt="AI Agents"></a>
</p>

<p align="center">
  <img src="docs/images/leeni_demo.gif" alt="leeni Terminal Demo: Pinpointed Error Diagnostic &amp; Fix" width="100%">
</p>

**Leeni — your LaTeX genie.**

`leeni` (also invoked as `l`) brings modern compiler diagnostics (like Rust or Typst) to traditional LaTeX workflows (`xelatex`, `lualatex`, and `pdflatex`), while keeping the workspace clean and fully compatible with arXiv submission.

Like `latexmk`, it automates multi-pass convergence and bibliography processing, but adds three core architectural differences:
1. **Directory isolation**: Intermediate build files (`.aux`, `.log`, `.toc`, etc.) live in the user cache; only final outputs (`.pdf`, `.bbl`, `.synctex.gz`) remain in the working tree.
2. **4-tier diagnostic filtering**: Separates fatal errors and silent structural corruptions (**Alerts**) from standard warnings and harmless sub-millimeter layout noise (**Whatevers**).
3. **Dual human and agent interfaces**: Supports interactive terminal diagnostics with explanatory hints (`-x`), strict GNU compiler mode (`-cc`), and token-optimized plaintext for autonomous AI coding agents (`-llm`).

### Instant Diagnostics vs. Standard TeX Logs

Standard TeX compiler logs bury the root cause under dozens of lines of internal state, often missing the exact line where an unclosed macro or brace began. `leeni` intercepts and correlates token streams in real time to pinpoint the source and column immediately:

<p align="center">
  <a href="https://sarielhp.github.io/leeni/gallery.html"><img src="docs/images/error_comparison.svg" alt="Error Diagnostics Comparison: latexmk vs leeni" width="100%"></a><br>
  <em>Explore more real-world examples in the <a href="https://sarielhp.github.io/leeni/gallery.html">Diagnostic Showcase Gallery</a>.</em>
</p>

---

## Installation

### From Source

```bash
git clone https://github.com/sarielhp/leeni.git
cd leeni
./tools/install
```

*(Installs to `~/bin/leeni` along with all shortcut symlinks (`l`, `lw`, `ll`, `lp`, etc.). Ensure `~/bin` is in your `$PATH`.)*

### Windows

Install Ruby (for example `scoop install ruby`, or RubyInstaller) and TeX Live, then from a
PowerShell prompt:

```powershell
git clone https://github.com/sarielhp/leeni.git
cd leeni
ruby tools\install_windows
```

*(Installs `%USERPROFILE%\bin\leeni` with `.cmd` launchers for `leeni`, `l`, `lw`, `ll`, `lp`,
etc.; add `%USERPROFILE%\bin` to your `PATH`. `-z`, `--arxiv` and `--report` need `zip` and
`unzip` on `PATH`, e.g. `scoop install zip unzip`.)*

### Standalone Executable

To create a single-file executable without installing it, run `./tools/bundle -o leeni-standalone` from the cloned repository.

### Development and releases

`tools/build` generates the ignored `build/leeni` standalone artifact. `tools/lint`,
`tools/test`, and `tools/gate --fast|--medium|--full` check source and tests.
`tools/check` is an alias for the gate. `tools/snapshot` creates an ungated local
checkpoint, while `tools/commit MESSAGE` commits checked changes locally.

`tools/release MESSAGE` commits the current changes, increments the patch version,
runs the full gate against that version, and atomically pushes the branch and tag
to the configured upstream. The tag push triggers GitHub Actions to attach the
standalone executable to a GitHub Release. It then installs (`tools/install`) unless
`--no-install` is given;
steps already done are skipped, so a rerun only confirms. For a version-only release, use
`tools/bump` (`minor`, `major`, `--resume` after an interruption, or `--abandon` to drop an
interrupted bump that published nothing). Installation can also be run independently
with `tools/install`.

### Requirements

- **Operating System**: **Linux** (primary target; macOS is supported/functional via Homebrew/MacTeX; Windows is supported natively with TeX Live, see above).
- **Ruby**: 3.0 or newer.
- **TeX Distribution**: TeX Live, MacTeX, or compatible (`xelatex`, `lualatex`, or `pdflatex`).
- **Optional**: `poppler-utils` (provides `pdftotext` for `-d` / `--update-if-changed` text diffing; `brew install poppler` on macOS).

---

## Quick Start

Run `l` inside any LaTeX project directory:

```bash
# Finds and compiles the main document automatically
l

# Or specify a file
l paper.tex
```

Everyday commands:

```bash
lw          # Same as l (kept for existing shortcuts)
l -f        # Force a rebuild even if files haven't changed
l -llm      # Token-optimized plaintext build for AI coding agents
l -x        # Show plain-English explanations and fixes for errors
l --errors-only # Suppress alerts and warnings; fail only on real errors
l --final       # Submission profile: undefined refs/cites are errors, draft leftovers are alerts (implied by -z, --arxiv)
l -C        # Clean auxiliary and temporary files
l -B        # Extract cited references into local .bib file
l --bib-missing  # Build; print only the keys of missing bib entries (exit 1 if any)
l --bib-fix      # Add missing entries and @string macros to the local .bib from BIBINPUTS
l -I        # Make the paper compile with --no-env (styles/ + local .bib; originals zipped)
l -r        # Print raw compiler output (debug mode)
```

> **Tip**: For the full catalog of command-line flags, defaults, and symlink shortcuts (`ll`, `lp`, `clean_latex`), see **[docs/cli_options.md](docs/cli_options.md)** or run `l -h`.

---

## Why `leeni`?

| Capability | `leeni` | `latexmk` | `rubber` | Standard IDEs (VS Code / Overleaf) |
| :--- | :--- | :--- | :--- | :--- |
| **Intermediate file isolation** | Automatic (XDG cache; only `.pdf`, `.bbl`, `.synctex.gz` exported) | Manual (`-outdir`; can break relative `\input` paths) | Manual (`--into`) | Root directory or local `.aux` clutter |
| **Multi-pass convergence** | Dependency tracking (`.fls`) + SHA256 build state (1–10 passes) | Re-run loop on `.log`/`.aux` changes | Rule-based dependency tree | Fixed passes or background re-compilation |
| **Silent structural flaw detection** | **Errors**: duplicate labels, unclosed groups at `\end{document}`, missing `\include` targets, missing glyphs, no pages of output. **Alerts**: inverted `\label` before `\caption`, large overflows, unused class options | None (exits 0; buried in log) | None (exits 0; buried in log) | None (treated as successful compile) |
| **Sub-millimeter noise suppression** | **Whatevers**: $\le 2.5\text{pt}$ overfulls counted in summary, hidden by default | Emits every warning to log | Emits every warning to log | Displays full warning count in problems pane |
| **AI agent & LLM mode (`-llm`)** | Built-in: pure plaintext, folded warnings, silent on clean success | None (raw log or verbose stdout) | None | None |
| **Structured JSON output** | Built-in (`--json`) | None | None | Varies (IDE internal API) |
| **Submission packaging** | Built-in (`--arxiv`, `-z`): comment stripping, flattening, sandbox audit | External scripts required | None | Overleaf export (unflattened zip) |
| **Text-diff PDF guard** | Optional (`--update-if-changed`): avoids viewer reload on non-visual edits | None | None | None |
| **Runtime dependencies** | Pure Ruby standard library (single standalone executable) | Perl + TeX Live | Python + TeX Live | Electron / Qt / Browser |

---

## Built for Humans & Autonomous AI Agents

While humans enjoy rich TrueColor terminal diagnostics and plain-English error explanation boxes (`-x`), `leeni` also provides first-class support for autonomous AI coding agents (Claude Code, Cursor, Aider, OpenCode):

- **0 tokens on success**: Exits `0` silently with zero stdout/stderr on clean builds or up-to-date targets.
- **Precise line & column diagnostics**: Emits exact `file:line:col: error: message` headers so agents jump straight to the fix.
- **Warning folding**: Automatically collapses 50+ repeated citation or layout warnings into the first 2 instances plus count, preventing context window blowout.
- **Automatic cache isolation**: Keeps generated `.aux`, `.log`, and `.fls` files outside the source tree.

### Drop-in Configuration for AI Agents (`CLAUDE.md`, `.cursorrules`)

```markdown
### LaTeX Compilation Rule
When compiling or checking LaTeX documents, always use `l -llm <file>.tex` instead of `pdflatex` or `latexmk`:
- Runs in token-optimized mode (silent on clean build; exact file:line:col diagnostics on failure).
- Confines auxiliary build artifacts to the user cache automatically.
```

*(See [docs/llm_reference.md](docs/llm_reference.md) for the complete token-optimized technical reference.)*

---

## Documentation

For technical guides, configuration options, and advanced features, see:

- **[docs/cli_options.md](docs/cli_options.md)**: Complete command-line options catalog, usage examples, and flag reference.
- **[docs/diagnostics.md](docs/diagnostics.html)**: The 4-tier diagnostic hierarchy (**Alerts** & **Whatevers** explained), error explanations (`-x`), and threshold tuning.
- **[docs/errors/README.md](docs/errors/README.md)**: Master catalog of 55 TeX/LaTeX errors with causes, solutions, and reproducers.
- **[docs/gallery.md](docs/gallery.md)**: Side-by-side diagnostic gallery comparing standard LaTeX/latexmk against leeni on real errors.
- **[docs/configuration.md](docs/configuration.md)**: Project configuration (`.l.jsonc`), global settings, and theme customization.
- **Editor Integrations**: [Visual Studio Code](docs/vscode.md) • [GNU Emacs / AUCTeX](docs/emacs.md) • [Vi / Vim / Neovim](docs/vim.md).
- **[docs/arxiv.md](docs/arxiv.md)**: arXiv submission packaging, flattening, comment stripping, and verification.
- **[docs/orchestration.md](docs/orchestration.md)**: Orchestrating complex multi-chapter and book setups using `just` and `leeni`.
- **[docs/advanced_topics.md](docs/advanced_topics.md)**: Advanced paper packaging (`-z`, `-Z`, `--zip-flat`), cited bibliography extraction (`-B`), text-diff guards, sandboxing, and environment isolation.
- **[docs/architecture.md](docs/architecture.md)**: Internal design, build lifecycle, modular Ruby structure, and Architectural Decision Records (ADRs).

---

## Frequently Asked Questions (FAQ)

### Can I get word-level SyncTeX with lualatex?
Yes, if `relatex` is on `PATH`: set `"relatex_synctex": true` in `.l.jsonc` (or pass `--relatex-synctex`). Each lualatex rebuild then starts `relatex synctex` in the background with the same pinned build date (`SOURCE_DATE_EPOCH`, `FORCE_SOURCE_DATE`); when its PDF is byte-identical to leeni's, it replaces `<doc>.synctex.gz` with a word-level one, so a viewer that re-reads the SyncTeX file needs no PDF reload. `l --synctex-status` shows the outcome; see [docs/cli_options.md](docs/cli_options.md). Add `--xelatex-preview` (`"xelatex_preview": true`) to build a quick XeLaTeX preview instead, which relatex then replaces with its own LuaLaTeX PDF and word-level SyncTeX. A paper that fails under XeLaTeX but builds with LuaLaTeX is rebuilt with LuaLaTeX at once, and leeni sets `"xelatex_preview": "never"` in its `.l.jsonc` so later builds skip the preview.

### Does `leeni` modify my `.tex` source files?
**No.** Standard compilation (`l`, `l paper.tex`) never touches or modifies your source documents. When generating publication packages (`--zip-flat` or `--arxiv`), source flattening and comment stripping operate exclusively inside isolated temporary staging directories. The exceptions are `-I` (`--make-indep`) and `-Z` (`--zip-alone`), which convert the paper in place so it compiles without your TeX environment, after verifying the result (the originals of changed files are saved in `archive/old_ver_yy_mm_dd_hh_mm.zip`), and `--figs-archive-unused`, which moves the files under `figs/` the paper does not use to `archive/figs/`.

### Where do intermediate build files go?
Intermediate build files (`.aux`, `.log`, `.out`, `.toc`, `.fls`, `.bcf`, etc.) go under `$XDG_CACHE_HOME/leeni/projects/` (or `~/.cache/leeni/projects/` when unset). Each project gets a directory named with its basename and a hash of its canonical path, including projects outside home. Only final outputs (`<doc>.pdf`, `<doc>.bbl`, and `<doc>.synctex.gz`) remain in the working directory. Use `--junk-dir junk` or set `"junk_dir": "junk"` to keep the former local layout. `l -C` removes the selected project's cache and root auxiliary files; `l -c` does the same before compiling. Existing `junk/` and `.junk/` directories are also removed by cleanup. Once a day, after a build, leeni prunes cached build directories of deleted projects and of projects idle for more than `cache_days` days (default 10); `l --doctor prune` does it on demand.

### Why use `l -llm` instead of an MCP server for AI coding agents?
Standard GNU compiler plaintext (`file:line: error: message`) takes ~75% fewer context tokens than JSON-RPC payloads, and coding agents already possess native terminal execution tools. For details, see [docs/decisions.md (ADR-0002)](docs/decisions.md).

---

## Credits

Program and documentation were developed using AI tools (primarily `antigravity-cli`).
