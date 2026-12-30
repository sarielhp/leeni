# Configuration & Environment

`leeni` provides flexible configuration options that can be defined globally, set per-project, or overridden via command-line flags.

---

## 1. Configuration Hierarchy

Settings are resolved using the following order of precedence (highest to lowest):

1. **Command-line flags** (e.g. `-e lualatex`, `-f`, `-x`)
2. **Local project configuration** (`.l.jsonc` or `.leeni.jsonc` in document root)
3. **Global user configuration** (`~/.config/leeni/config.jsonc`)
4. **Built-in defaults**

---

## 2. Project Configuration (`.l.jsonc`)

To create a documented configuration file in your project directory:

```bash
l --config-init
```

This creates `.l.jsonc` pre-populated with default settings and comments:

```jsonc
{
  // Default LaTeX engine: "xelatex", "lualatex", or "pdflatex"
  "engine": "xelatex",

  // Explicit main document file to compile in this directory
  // "main_file": "paper.tex",

  // Maximum number of compilation passes (1-10)
  "passes": 5,

  // Skip PDF output on passes certain to be followed by another (--[no-]draft-passes)
  "draft_passes": false,

  // Stop a LaTeX pass after this many errors; 0: compile to the end (--max-errors).
  // -a, --raw and --score always compile to the end.
  "max_errors": 20,

  // Enable diff-based PDF replacement (requires pdftotext)
  "update_on_diff": false,

  // lualatex only: a background `relatex synctex` replaces NAME.synctex.gz with a
  // verified word-level one (--[no-]relatex-synctex; off when relatex is not on PATH).
  // Both builds share one pinned date (SOURCE_DATE_EPOCH, FORCE_SOURCE_DATE).
  // `l --synctex-status` shows the outcome.
  "relatex_synctex": false,

  // With relatex_synctex and lualatex: leeni's passes run xelatex and relatex replaces
  // that PDF and SyncTeX with its LuaLaTeX PDF and word-level SyncTeX (--[no-]xelatex-preview).
  // If xelatex fails, the build reruns with lualatex and, if that works, fails with
  // xelatex's errors (LuaLaTeX's PDF is kept).
  "xelatex_preview": false,

  // Tagged PDF (--tag-on / --tag-off). Off: leeni (and relatex synctex) add tagging=off
  // to \DocumentMetadata and drop unicode-math's math tagging, several times faster.
  "tagging": false,

  // Help screen visual style: "plain" (default) or "lines" (subdued horizontal dividers)
  "help_style": "plain",

  // Overfull \hbox threshold (in pt) to classify as an Alert
  "alert_overfull_pt": 24.0,

  // Overfull \hbox threshold (in pt) to classify as Whatever (suppressed)
  "whatever_overfull_pt": 2.5,

  // Filename patterns ignored when auto-detecting the main .tex document
  "exclude_main_tex": [
    "prefix*.tex",
    "prelim*.tex",
    "preamble*.tex",
    "*.num.tex",
    "pratenddefaultcategory.tex"
  ],

  // Patterns excluded from brace checking and diagnostic source scans
  "exclude_source_tex": [
    "styles/*",
    "macros/*",
    "pkg/*",
    "packages/*",
    "*prefix*.tex",
    "*preamble*.tex",
    "*macros*.tex",
    "*styles*.tex"
  ],

  // Directories searched for bibliography (.bib) files (in addition to root)
  "bib_dirs": ["refs", "bib", "bibliography"],

  // Files or directories l --bib-fix searches before BIBINPUTS, highest
  // priority first. A candidate from here wins any conflict outright.
  "bib_fix_sources": [],

  // Automatically mirror project subdirectories into the build directory for nested inputs
  "auto_mirror_subdirs": false,

  // Additional subdirectories inside the build directory to pre-create
  "junk_subdirs": ["figs", "fragment"],

  // Route styles to styles/ in zip packages
  "zip": {
    "inject_styles": false
  }
}
```

Comments (`//` and `/* ... */`) and trailing commas are supported in `.l.jsonc` files.

### Build directory and cleanup

With `junk_dir` unset, leeni writes intermediate files to a per-project directory under `$XDG_CACHE_HOME/leeni/projects/`, using `~/.cache` when `XDG_CACHE_HOME` is unset or invalid. The directory name combines the project basename with a hash of its canonical absolute path, so projects outside home work the same way. Final `.pdf`, `.bbl`, and `.synctex.gz` files remain beside the source.

Set `"junk_dir": "junk"` in `.l.jsonc` or use `l --junk-dir junk` to keep the previous local layout. Existing configuration files that contain this setting continue to use it. To remove a saved setting, run `l --config-unset junk_dir` for the local file or `l --config-unset junk_dir --global` for the global file.

`l -C [directory]` removes that project's cache, legacy `junk/` and `.junk/` directories, and known regenerable auxiliary files left by direct TeX runs in the project directory. `l -c` performs the same cleanup before compilation. Final PDFs and `.bbl` files are preserved, and so is the build directory's `project.json` (see Advanced Topics §12).

Cached build directories are pruned once a day, after a build: entries whose project directory no longer exists are removed, and so are projects with no build for more than `cache_days` days (default 10). `"cache_days": 0` keeps idle projects forever; directories of deleted projects always go. `l --doctor prune` runs the same sweep on demand and `l --doctor` shows what it would remove.

### Downgrading alerts to warnings

Set `alert_as_warning` to a list of diagnostic category IDs in `.l.jsonc`
for one project, or `~/.config/leeni/config.jsonc` for all projects:

```jsonc
{
  "alert_as_warning": ["type3_font", "inverted_label", "overfull_hbox_alert"]
}
```

Other alert categories include `unnumbered_label` and `multiply_defined_label`.
The `category` field in `l --json` identifies each diagnostic. A local list
replaces the global list; use `[]` locally to restore the default severities.
Downgraded items remain visible as warnings, with matching counts and output
in terminal, JSON, and editor modes. Errors are unaffected; `--werror` still
treats warnings as fatal.

`"final": true` (or `--final`) switches on the final-build profile that `-z`,
`-t` and `--arxiv` use automatically: undefined references and citations,
missing bibliography entries, an unconverged build and floats too large for
the page become errors, and draft leftovers in the source (`\includeonly`,
the `draft` class or graphicx option, `\linenumbers`, and the showkeys,
todonotes, draftwatermark and refcheck packages) are reported as alerts with
category `draft_leftover`.

Type 3 fonts can contain vector outlines or bitmap glyphs. When `mutool` from
MuPDF is on PATH, leeni inspects all glyph programs of the detected Type 3
fonts. If every program uses supported vector operations, this diagnostic
automatically becomes a warning. Bitmap glyphs, unsupported operations (such
as calls to external drawing resources), failed inspection, and missing
MuPDF keep it as an alert. The fallback includes installation and font
regeneration guidance. No additional tool is required for the manual override.

---

## 3. Global Configuration

On first execution, `leeni` automatically creates a global configuration file at:

```
~/.config/leeni/config.jsonc
```

Settings defined here apply to all projects on your machine unless overridden by a project-level `.l.jsonc` or command-line flags.

---

## 4. Environment Variables & Isolation

### Sanitizing Environment (`--no-env`)
LaTeX installations sometimes fail due to stray environment variables set in user shell profiles (`~/.bashrc`, `~/.zshrc`). The `--no-env` flag unsets TeX-related variables:

```bash
l --no-env paper.tex
```

Variables reset include:
- `TEXINPUTS`
- `BIBINPUTS`
- `BSTINPUTS`
- `TEXMFHOME`
- `TEXMFCNF`

Symlink personality: running `latex_env_free`, `bibtex_env_free`, or `pdflatex_env_free` automatically activates `--no-env`.

### Passing Custom Options (`LATEXOPTS`)
You can pass custom options to the underlying TeX engine using the `LATEXOPTS` or `LATEXOPTIONS` environment variables:

```bash
LATEXOPTS="-shell-escape -synctex=1" l paper.tex
```

---

## 5. Concurrency Locking

When compiling large documents in editor setups that trigger builds on save, multiple compiler processes can conflict. `leeni` automatically prevents simultaneous builds in the same directory using file locking (`flock` on `.l.lock`):

- **Default**: Enabled. A second process waits for the active build to complete.
- **Disabling**: Use `--no-lock` if you need to run concurrent builds intentionally.

---

## 6. Diagnostic Color Themes

`leeni` formats error headers, carets, source line numbers, and tier summaries using 24-bit TrueColor themes.

### Theme Resolution Hierarchy
1. **CLI flag**: `l --theme=<theme>`
2. **Environment variable**: `LEENI_THEME` or `L_THEME` (fallback: `COLOR_THEME`, `BASE16_THEME`)
3. **Local/Global config**: `"theme": "blush"` in `.l.jsonc` or `~/.config/leeni/config.jsonc`
4. **Built-in default**: `"blush"`

### Built-in Presets
| Theme | Error Hex | Description |
| :--- | :--- | :--- |
| **`blush`** *(default)* | `#ffcccc` | Soft pastel blush with high luminance on dark backgrounds |
| **`catppuccin`** | `#f38ba8` | Warm soothing pastel crimson (Catppuccin Mocha) |
| **`tokyo-night`** | `#f7768e` | Modern cyberpunk strawberry-rose pastel |
| **`dracula`** | `#ff5555` | Vibrant high-contrast coral red |
| **`nord`** | `#bf616a` | Calm arctic muted brick red |
| **`ansi`** | ANSI 91 | Classic terminal 16-color ANSI bright red |

### Commands
* **Cycle to next theme**:
  ```bash
  l --theme +1
  ```
  Advances to the next theme in the cycle and persists the choice to your global `config.jsonc`.
* **List available themes**:
  ```bash
  l --theme-list
  ```
* **Use custom hex**:
  ```bash
  l --theme="#ff8888"
  ```

---

## 7. Complex Workflows & Multi-Chapter Orchestration

For large projects (such as books, dissertations, or multi-chapter volumes) that require upstream data generation, plot rendering, or pre-processing scripts before compiling:

Do not attempt to embed shell execution scripts directly into LaTeX configuration files. Use a dedicated orchestrator such as **[`just`](https://github.com/casey/just)** with a single root `.justfile`.

See **[docs/orchestration.md](orchestration.md)** for a complete walkthrough of single-command book workflows using `invocation_directory()`.
