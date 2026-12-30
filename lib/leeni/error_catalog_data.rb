# frozen_string_literal: true

# ==============================================================================
# lib/leeni/error_catalog_data.rb
#
# The compiler error table of LaTeXErrorCatalog: CATALOG, the error patterns
# with their explanations, fixes and extractors.
# Loaded by lib/leeni/error_catalog.rb after the helpers the tables call.
# ==============================================================================

require_relative 'error_catalog_data_part2'

module LaTeXErrorCatalog
  CATALOG_PART1 = [
    {
      id: :misplaced_alignment_tab,
      pattern: /Misplaced alignment tab character &/i,
      title: 'Misplaced Alignment Tab Character (&)',
      token_extractor: lambda do |_match, err_block, file = nil, line = nil|
        extract_misplaced_tab_env(err_block, file, line)
      end,
      hint: ->(tok) { suggest_alignment_tab(tok) },
      why: "An alignment tab '&' was encountered outside a table or align environment.",
      fix: "Use an environment that supports '&' (e.g., align*, tabular) or write '\\&'.",
      doc_slug: '01_misplaced_alignment_tab'
    },
    {
      id: :undefined_control_sequence,
      pattern: /Undefined control sequence/i,
      title: 'Undefined Control Sequence',
      token_extractor: UNDEFINED_CS_EXTRACTOR,
      hint: lambda do |tok, file = nil, macro = nil, junk_dir = nil|
        suggest_command(tok, file: file, macro: macro, junk_dir: junk_dir)
      end,
      why: 'LaTeX does not recognize this macro or command name.',
      fix: 'Check for typos or include the package defining this macro in preamble.',
      doc_slug: '02_undefined_control_sequence'
    },
    {
      id: :missing_item,
      pattern: /perhaps a missing \\item/i,
      title: "Something's wrong--perhaps a missing \\item",
      hint: 'Text inside list without \\item; add \\item before list entries',
      why: 'Text was typed directly inside an itemize, enumerate, or description environment before any \\item.',
      fix: 'Add \\item before the text or check if \\begin{itemize} is misplaced.',
      doc_slug: '03_missing_item'
    },
    {
      id: :missing_dollar,
      pattern: /Missing \$ inserted/i,
      title: 'Missing $ inserted',
      token_extractor: lambda do |_match, err_block, file = nil, line = nil|
        extract_missing_dollar_info(err_block, file, line)
      end,
      hint: ->(tok) { suggest_missing_dollar(tok) },
      why: "A math-mode token was used in text mode or an unclosed '$' crossed a paragraph break.",
      fix: "Close the open '$' delimiter, enclose math in $...$, or escape literal characters (e.g., '\\_').",
      doc_slug: '04_missing_dollar'
    },
    {
      id: :extra_closing_brace,
      pattern: /(?:Too many }'s|Extra }, or forgotten \$)/i,
      title: "Too many }'s / Extra closing brace",
      hint: "Unmatched closing brace '}'; remove extra '}' or check balance",
      why: "A closing brace '}' was encountered without a matching opening brace '{'.",
      fix: "Remove the stray '}' or check brace nesting with 'leeni --check-braces'.",
      doc_slug: '05_extra_closing_brace'
    },
    {
      id: :paragraph_ended_before_complete,
      pattern: /(?:Paragraph ended before \S+ +was complete|Runaway argument\?)/i,
      title: 'Paragraph ended before macro was complete / Runaway argument',
      hint: 'Unclosed brace across paragraph or blank line inside short macro argument',
      why: 'A macro argument containing an unclosed brace encountered a blank line / paragraph break.',
      fix: "Close the unclosed brace '{' or ensure no blank lines are inside macro arguments.",
      doc_slug: '06_paragraph_ended_before_complete'
    },
    {
      id: :environment_undefined,
      pattern: /Environment (\S+) undefined/i,
      title: 'Environment undefined',
      hint: lambda { |tok|
        tok ? "Undefined environment '#{tok}'; check spelling or \\usepackage" : 'Undefined environment; check spelling or \\usepackage'
      },
      why: 'The environment named in \\begin{...} is not defined by any loaded package.',
      fix: 'Check environment name spelling or load the package that provides it.',
      doc_slug: '07_environment_undefined'
    },
    {
      id: :no_line_here_to_end,
      pattern: /There's no line here to end/i,
      title: "There's no line here to end",
      hint: "Line break '\\\\' at start of paragraph or after section/math",
      why: "A line break '\\\\' or '\\newline' was issued when LaTeX was not in horizontal text mode.",
      fix: "Remove '\\\\' and use a blank line for paragraph separation, or \\vspace for vertical space.",
      doc_slug: '08_no_line_here_to_end'
    },
    {
      id: :font_not_loadable,
      pattern: %r{Font \S+?/([^/(]+)\(\d+\)/\S+ at [\d.]+pt not loadable|Font \\\S+=([^:\s]+)\S* at [\d.]+pt not loadable},
      title: 'Font not loadable',
      token_extractor: ->(match, _block) { match[1] || match[2] },
      hint: lambda { |tok|
        "Font '#{tok}' is not installed: install it, or give \\setmainfont (fontspec) a font this system has (fc-list)"
      },
      why: 'XeTeX and LuaTeX look fonts up by name in the system and TeX font directories; a name that is not installed (Helvetica, a commercial font) cannot be loaded, and fontspec then reports more errors for the same font.',
      fix: 'Install the font, or name one that is installed (TeX Gyre Heros for Helvetica, TeX Gyre Termes for Times).',
      doc_slug: '88_font_not_loadable'
    },
    {
      id: :file_not_found,
      pattern: /File (?!or installed font)`?([^']+)'? not found/i,
      title: 'File not found',
      hint: ->(tok) { LaTeXErrorCatalog.file_not_found_hint(tok) },
      why: 'An \\input{...}, \\include{...}, or \\usepackage{...} targeted a file that does not exist in TeX search path.',
      fix: 'Verify that the file exists and that the relative path is correct.',
      doc_slug: '09_file_not_found'
    },
    {
      id: :command_already_defined,
      pattern: /Command [`']?(\\?[^\s`']+)'? already defined/i,
      title: 'Command already defined',
      hint: lambda { |tok|
        tok ? "Command '#{tok}' already defined; use \\renewcommand or rename" : 'Command already defined; use \\renewcommand or rename'
      },
      why: '\\newcommand tried to define a macro that already exists in LaTeX or a loaded package.',
      fix: 'Use \\renewcommand instead of \\newcommand, or choose a different macro name.',
      doc_slug: '10_command_already_defined'
    },
    {
      id: :extra_alignment_tab,
      pattern: /Extra alignment tab has been changed to \\cr/i,
      title: 'Extra alignment tab has been changed to \\cr',
      hint: "Too many '&' columns in table row; check column specifier",
      why: "A table or matrix row contains more '&' separators than defined in the column specification.",
      fix: 'Add another column to the environment preamble (e.g., {c|c|c}) or remove the extra ampersand.',
      doc_slug: '11_extra_alignment_tab'
    },
    {
      id: :missing_number_treated_as_zero,
      pattern: /Missing number, treated as zero/i,
      title: 'Missing number, treated as zero',
      hint: 'Missing numeric value; provide a number before dimension unit',
      why: 'TeX expected a numeric constant or dimension value but found text or a unit without a leading number.',
      fix: 'Provide a numeric value before the unit (e.g. \\hspace{10pt} instead of \\hspace{pt}).',
      doc_slug: '12_missing_number_treated_as_zero'
    },
    {
      id: :illegal_unit_of_measure,
      pattern: /Illegal unit of measure \(pt inserted\)/i,
      title: 'Illegal unit of measure (pt inserted)',
      hint: 'Missing length unit; append pt, cm, mm, in, or em',
      why: 'A dimension had a numeric value but omitted the measurement unit.',
      fix: 'Specify a valid TeX unit after the number (e.g. \\vspace{10pt} or \\setlength{\\parindent}{1cm}).',
      doc_slug: '13_illegal_unit_of_measure'
    },
    {
      id: :double_subscript,
      pattern: /Double subscript/i,
      title: 'Double subscript',
      hint: "Consecutive '_' subscripts; wrap in braces like 'x_{a_b}'",
      why: "Multiple subscript operators '_' were applied directly to the same base.",
      fix: 'Group the subscripts with curly braces: $x_{a_b}$ or $x_{a,b}$.',
      doc_slug: '14_double_subscript'
    },
    {
      id: :double_superscript,
      pattern: /Double superscript/i,
      title: 'Double superscript',
      hint: "Consecutive '^' superscripts; wrap in braces like 'x^{a^b}'",
      why: "Multiple superscript operators '^' were applied directly to the same base.",
      fix: 'Group the superscripts with curly braces: $x^{a^b}$ or $x^{a,b}$.',
      doc_slug: '15_double_superscript'
    },
    {
      id: :option_clash_for_package,
      pattern: /Option clash for package ([a-zA-Z0-9_-]+)/i,
      title: 'Option clash for package',
      hint: lambda { |tok|
        tok ? "Conflicting options for package '#{tok}'; pass all options in first \\usepackage" : 'Conflicting package options; unify options in first \\usepackage'
      },
      why: 'A package was loaded multiple times with mutually conflicting options.',
      fix: 'Move all required package options to the first \\usepackage call or use \\PassOptionsToPackage.',
      doc_slug: '16_option_clash_for_package'
    },
    {
      id: :lonely_item,
      pattern: /Lonely \\item--perhaps a missing list environment/i,
      title: 'Lonely \\item--perhaps a missing list environment',
      hint: '\\item used outside list; wrap in \\begin{itemize} or \\begin{enumerate}',
      why: 'An \\item command was used outside any list environment.',
      fix: 'Enclose items within \\begin{itemize}...\\end{itemize} or \\begin{enumerate}...\\end{enumerate}.',
      doc_slug: '17_lonely_item'
    },
    {
      id: :cannot_determine_size_of_graphic,
      pattern: /Cannot determine size of graphic in (\S+)/i,
      title: 'Cannot determine size of graphic',
      hint: ->(tok) { tok ? "Invalid image format or missing BoundingBox for '#{tok}'" : 'Invalid image format or missing BoundingBox' },
      why: 'The graphics driver cannot read the image file format or find its bounding box dimensions.',
      fix: 'Ensure the file is a valid PDF, PNG, or JPG, or convert it to a supported format.',
      doc_slug: '18_cannot_determine_size_of_graphic'
    },
    {
      id: :not_in_outer_par_mode,
      pattern: /Not in outer par mode/i,
      title: 'Not in outer par mode',
      hint: 'Float (figure/table) or \\marginpar (maybe inside a macro such as \\todo) in a box or math; ' \
            'move it out, or use \\captionof / \\marginnote',
      why: 'A figure, table or \\marginpar (written directly or produced by a macro such as \\todo) was started ' \
           'inside a box (\\mbox, \\fbox, a measured caption), in math, or inside another float, where nothing can float.',
      fix: 'Move the float or \\marginpar out of the box; inside a box use a non-floating minipage with \\captionof, ' \
           'and \\marginnote (marginnote package) instead of \\marginpar.',
      doc_slug: '19_not_in_outer_par_mode'
    },
    {
      id: :float_lost,
      pattern: /Float\(s\) lost/i,
      title: 'LaTeX Error: Float(s) lost',
      hint: 'A \\marginpar or float (often from a comment or \\todo macro) sits in a box, float or caption; ' \
            'this line is only where LaTeX noticed. \\FloatBarrier does not help',
      why: 'A figure, table or \\marginpar was started inside a box: a minipage, \\parbox, footnote, tcolorbox, ' \
           'table cell, or another float\'s body or caption (often through a macro that uses \\marginpar, such ' \
           'as \\todo or a comment macro). It never reaches the page, LaTeX\'s float queue falls one step behind, ' \
           'and the loss surfaces only at the next \\clearpage or \\end{document}; the float reported missing ' \
           'may be an innocent later one.',
      fix: 'Move that \\marginpar or float out of the box, or use \\marginnote / \\todo[inline]. If it comes from ' \
           'a macro in a caption, remove the macro there or rewrite it without \\marginpar. ' \
           '\\FloatBarrier and \\clearpage cannot recover the lost float.',
      show_doc: true,
      doc_slug: '90_float_lost'
    },
    {
      id: :missing_delimiter,
      pattern: /Missing delimiter \(\. inserted\)/i,
      title: 'Missing delimiter (. inserted)',
      hint: "\\left or \\right without delimiter; use '.' for empty delimiter (e.g. '\\right.')",
      why: 'A \\left or \\right command was not followed by a valid delimiter character.',
      fix: "Specify a delimiter after \\left or \\right. Use a period '.' if no visible delimiter is desired.",
      doc_slug: '20_missing_delimiter'
    },
    {
      id: :only_in_preamble,
      pattern: /Can be used only in preamble/i,
      title: 'Can be used only in preamble',
      hint: 'Preamble command (like \\usepackage) used after \\begin{document}; move before \\begin{document}',
      why: 'A configuration command that can only run in the document preamble was executed in the document body.',
      fix: 'Move \\usepackage and configuration declarations before \\begin{document}.',
      doc_slug: '21_only_in_preamble'
    },
    {
      id: :extra_right,
      pattern: /Extra \\right\b/i,
      title: 'Extra \\right',
      hint: '\\right without matching \\left; check delimiter balance',
      why: 'A \\right delimiter was closed without a corresponding \\left delimiter earlier in the formula.',
      fix: "Ensure every \\right has a corresponding \\left, or use '\\left.' for an invisible opening delimiter.",
      doc_slug: '22_extra_right'
    },
    {
      id: :missing_end_document,
      pattern: /ended before \\end\{document\}|no legal \\end found/i,
      title: 'File ended before \\end{document}',
      hint: ->(_tok, file) { LaTeXErrorCatalog.missing_end_document_hint(file) },
      why: 'TeX read to the end of the main file without meeting \\end{document}, so it stopped the job ' \
           '("*** (job aborted, no legal \\end found)"). The file was cut short, \\end{document} was deleted, ' \
           'or an \\endinput or an unclosed conditional skipped it.',
      fix: 'Restore \\end{document} at the end of the main file; if it is there, look for \\endinput, an unclosed ' \
           '\\iffalse or comment environment, or a file truncated by an editor or a merge.',
      doc_slug: '66_missing_end_document'
    },
    {
      id: :missing_begin_document,
      pattern: /Missing \\begin\{document\}/i,
      title: 'Missing \\begin{document}',
      hint: 'Printable text in preamble; move text after \\begin{document}',
      why: 'Text, characters, or typesetting commands appeared in the preamble before \\begin{document}.',
      fix: 'Move body text after \\begin{document} or remove stray characters from preamble.',
      doc_slug: '23_missing_begin_document'
    },
    {
      id: :dimension_too_large,
      pattern: /Dimension too large/i,
      title: 'Dimension too large',
      hint: 'Coordinate or dimension exceeds TeX maximum (~5.75m / 16383pt); check scaling',
      why: "A length, coordinate, or calculation exceeded TeX's arithmetic limit (16383.99999pt).",
      fix: 'Scale down coordinates, font size, or TikZ graph dimensions.',
      doc_slug: '24_dimension_too_large'
    },
    {
      id: :misplaced_noalign,
      pattern: /(?:Misplaced \\noalign|Misplaced \\omit)/i,
      title: 'Misplaced \\noalign / \\omit',
      hint: "\\hline or \\cline placed after content; must follow '\\\\' immediately",
      why: "\\hline or \\cline was placed in a table row after table cells rather than immediately after a newline '\\\\'.",
      fix: "Place \\hline or \\cline directly after '\\\\' with no intervening text.",
      doc_slug: '25_misplaced_noalign'
    },
    {
      id: :bad_math_environment_delimiter,
      pattern: /Bad math environment delimiter/i,
      title: 'Bad math environment delimiter',
      hint: "Mismatched inline/display math delimiters; match '\\(' with '\\)' or '\\[ ' with '\\]'",
      why: 'A LaTeX math delimiter was closed with a mismatched counterpart (e.g. \\( ... \\]).',
      fix: 'Match opening and closing delimiters: \\( ... \\) or \\[ ... \\].',
      doc_slug: '26_bad_math_environment_delimiter'
    },
    {
      id: :counter_too_large,
      pattern: /Counter(?: (\S+))? too large/i,
      title: 'Counter too large',
      hint: lambda { |tok|
        tok ? "Counter '#{tok}' exceeded limit (e.g. fnsymbol pool); reset or switch to numeric" : 'Counter exceeded limit (e.g. fnsymbol pool); reset or switch to numeric'
      },
      why: 'A counter representation (such as \\fnsymbol for footnotes) exceeded its fixed symbol pool.',
      fix: 'Reset the counter per page or switch to arabic numerals.',
      doc_slug: '27_counter_too_large'
    },
    {
      id: :amsmath_multiple_tag,
      pattern: /Multiple \\tag/i,
      title: 'Package amsmath: Multiple \\tag',
      hint: 'Multiple \\tag commands on same equation line; keep only one \\tag',
      why: 'More than one \\tag{...} was specified for a single equation.',
      fix: 'Remove the duplicate \\tag or use \\split / \\align for multi-line formulas.',
      doc_slug: '28_amsmath_multiple_tag'
    },
    {
      id: :undefined_color,
      pattern: /Undefined color `?([^']+)'?/i,
      title: 'Package xcolor: Undefined color',
      hint: lambda { |tok|
        tok ? "Undefined color '#{tok}'; define with \\definecolor or load colornames" : 'Undefined color; define with \\definecolor or load colornames'
      },
      why: 'A color name was passed to \\textcolor or \\colorbox that has not been defined.',
      fix: 'Define the color using \\definecolor or load \\usepackage[dvipsnames]{xcolor}.',
      doc_slug: '29_undefined_color'
    },
    {
      id: :mismatched_environment,
      pattern: /\\begin\{([^}]+)\} (?:on input line \d+ )?ended by \\end\{([^}]+)\}/i,
      title: 'Mismatched \\begin and \\end environments',
      token_extractor: ->(match, _block) { "#{match[1]} vs #{match[2]}" },
      hint: lambda { |tok|
        tok ? "Environment mismatch ('#{tok}'); ensure \\begin{foo} matches \\end{foo}" : 'Environment mismatch; ensure \\begin matches \\end'
      },
      why: 'An environment was opened with \\begin{foo} but closed with \\end{bar}.',
      fix: 'Ensure the environment name in \\end matches the opening \\begin.',
      doc_slug: '30_mismatched_environment'
    },
    {
      id: :missing_closing_brace,
      pattern: /Missing \} inserted/i,
      title: 'Missing } inserted',
      hint: "Unclosed math group or argument; insert matching '}'",
      why: 'A group or macro argument was opened with { but never closed before math mode or the line ended.',
      fix: 'Add the missing closing brace } before ending math or group.',
      doc_slug: '31_missing_closing_brace'
    }
  ].freeze

  CATALOG = (CATALOG_PART1 + CATALOG_PART2).freeze
end
