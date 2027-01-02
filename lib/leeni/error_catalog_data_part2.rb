# frozen_string_literal: true

# rubocop:disable Layout/LineLength
# ==============================================================================
# lib/leeni/error_catalog_data_part2.rb
#
# Second half of the compiler error table of LaTeXErrorCatalog: CATALOG_PART2,
# the error patterns with their explanations, fixes and extractors.
# Loaded by lib/leeni/error_catalog_data.rb, which concatenates both parts.
# ==============================================================================

require_relative 'error_catalog_package_data'

module LaTeXErrorCatalog
  CATALOG_PART2 = [
    {
      id: :missing_endcsname,
      pattern: /Missing \\endcsname inserted/i,
      title: 'Missing \\endcsname inserted',
      hint: "Unclosed \\csname; terminate macro name with '\\endcsname'",
      why: 'A \\csname command was evaluated without finding a matching \\endcsname.',
      fix: 'Add \\endcsname to close the dynamic macro name.',
      doc_slug: '32_missing_endcsname'
    },
    {
      id: :cant_use_hrule_here,
      pattern: /You can't use `?\\hrule'? here/i,
      title: "You can't use \\hrule here except with leaders",
      hint: "\\hrule inside \\hbox; use '\\vrule' in horizontal boxes or move \\hrule outside",
      why: 'A horizontal rule \\hrule was placed inside a horizontal box (\\hbox).',
      fix: 'Use \\vrule for vertical rules in \\hbox, or place \\hrule in vertical mode.',
      doc_slug: '33_cant_use_hrule_here'
    },
    {
      id: :cant_use_spacefactor,
      pattern: /You can't use `?\\spacefactor'? in vertical mode/i,
      title: "You can't use \\spacefactor in vertical mode",
      hint: '\\spacefactor in vertical mode; set within paragraph or text mode',
      why: '\\spacefactor controls spacing between words and is only meaningful in horizontal mode.',
      fix: 'Ensure \\spacefactor is used within a paragraph.',
      doc_slug: '34_cant_use_spacefactor'
    },
    {
      id: :illegal_parameter_number,
      pattern: /Illegal parameter number in definition of (\S+?)\.?(?=\s|\z)/i,
      title: 'Illegal parameter number in definition',
      hint: lambda { |tok|
        if tok.to_s.match?(/beamer@doifinframe|\A\\iterate\z/)
          'A # inside a beamer frame body (a TikZ style or macro defined there) must be doubled: write ##1 for #1 (the same in a \\loop body)'
        elsif tok
          "Macro '#{tok}' uses parameters (#1) without declaring argument count [n]"
        else
          'Macro uses parameters without declaring argument count'
        end
      },
      why: 'A macro definition referenced #1 or #2 but omitted the parameter count declaration.',
      fix: 'Declare the number of arguments: \\newcommand{\\cmd}[1]{...}.',
      doc_slug: '35_illegal_parameter_number'
    },
    {
      id: :two_documentclass_commands,
      pattern: /Two \\documentclass(?: or \\documentstyle)? commands/i,
      title: 'LaTeX Error: Two \\documentclass commands',
      hint: 'Multiple \\documentclass declarations; keep only one in preamble',
      why: 'A LaTeX document can only have exactly one \\documentclass command.',
      fix: 'Remove the redundant \\documentclass declaration.',
      doc_slug: '36_two_documentclass_commands'
    },
    {
      id: :verb_illegal_in_argument,
      pattern: /\\verb illegal in argument/i,
      title: 'LaTeX Error: \\verb illegal in argument',
      hint: "\\verb inside command argument; use '\\texttt' or 'cprotect' package",
      why: '\\verb changes character category codes and cannot be passed inside command arguments.',
      fix: 'Use \\texttt{...} instead of \\verb, or load the cprotect package.',
      doc_slug: '37_verb_illegal_in_argument'
    },
    {
      id: :caption_outside_float,
      pattern: /\\caption outside float/i,
      title: 'LaTeX Error: \\caption outside float',
      hint: "\\caption outside figure/table; place in float or use '\\captionof' from 'caption' package",
      why: '\\caption was placed in standard text outside a figure or table environment.',
      fix: 'Move inside \\begin{figure} / \\begin{table}, or use \\captionof{figure}{...}.',
      doc_slug: '38_caption_outside_float'
    },
    {
      id: :use_of_doesnt_match_definition,
      pattern: /Use of (\S+) doesn't match its definition/i,
      title: "Use of command doesn't match its definition",
      hint: lambda { |tok|
        tok ? "Argument mismatch for delimited macro '#{tok}'; check delimiter syntax" : 'Argument mismatch for delimited macro; check delimiter syntax'
      },
      why: 'A delimited macro was defined with custom argument syntax but invoked with different delimiters.',
      fix: 'Match the macro delimiter structure (e.g. \\cmd(arg) instead of \\cmd{arg}).',
      doc_slug: '39_use_of_doesnt_match_definition'
    },
    {
      id: :ambiguous_math_fractions,
      pattern: /Ambiguous; you need another \{ and \}/i,
      title: 'Ambiguous; you need another { and }',
      hint: "Multiple '\\over' in same group; add braces or use '\\frac{a}{b}'",
      why: 'Multiple \\over commands in the same math subformula created ambiguity.',
      fix: 'Enclose each fraction in braces: ${{a \\over b} \\over c}$ or use \\frac.',
      doc_slug: '40_ambiguous_math_fractions'
    },
    {
      id: :cant_use_eqno_in_math,
      pattern: /You can't use `?\\eqno'? in math mode/i,
      title: "You can't use \\eqno in math mode",
      hint: "\\eqno used in inline math; use display math '\\[ ... \\]' or '\\tag'",
      why: '\\eqno attaches an equation number and is only valid in display math ($$).',
      fix: 'Switch from inline math ($...$) to display math (\\[ ... \\] or equation).',
      doc_slug: '41_cant_use_eqno_in_math'
    },
    {
      id: :package_babel_unknown_language,
      pattern: /Package babel Error: Unknown (?:language|option) [`']([^`'.]+)['`]/i,
      title: 'Package babel Error: Unknown language',
      hint: lambda { |tok|
        renamed = { 'francais' => 'french', 'frenchb' => 'french', 'germanb' => 'german', 'magyar' => 'hungarian',
                    'brazilian' => 'brazil', 'bahasa' => 'indonesian', 'lowersorbian' => 'lsorbian' }[tok.to_s]
        if renamed
          "Babel no longer accepts '#{tok}'; use '#{renamed}'"
        elsif tok
          "Unknown babel language '#{tok}'; check spelling, or install its language pack (texlive-lang-*, tlmgr collection-lang*)"
        else
          'Unknown babel language; check spelling or texlive-lang'
        end
      },
      why: 'The language option passed to babel is not defined or installed.',
      fix: 'Verify language spelling (e.g. english, french, german) and install language packs.',
      doc_slug: '42_package_babel_unknown_language'
    },
    {
      id: :improper_hyphenation,
      pattern: /Improper \\hyphenation will be flushed/,
      title: 'Improper \\hyphenation will be flushed',
      hint: 'A \\hyphenation word may hold only letters and -; type accented letters directly (UTF-8 with \\usepackage[T1]{fontenc}), not as \\"a or "a',
      why: 'TeX accepts only characters of the current font and hyphens in \\hyphenation. An accent macro (\\"a), a babel shorthand ("a) or any other command expands to something that is not a letter, and TeX drops the word with one error per such token.',
      fix: 'Write the word with the accented characters themselves, using UTF-8 input and a T1 font encoding, or leave the word out.',
      doc_slug: '75_improper_hyphenation'
    },
    {
      id: :keyval_unknown_key,
      pattern: /Package keyval Error: (\S+) undefined/,
      title: 'Package keyval Error: unknown key',
      token_extractor: ->(match, _block) { match[1] },
      hint: ->(tok, file) { LaTeXErrorCatalog.keyval_key_hint(tok, file) },
      why: 'A command that takes key=value options (\\includegraphics, \\usepackage options, tikz) was given a key it does not define, usually a misspelling. A key that still carries its value means the list was not split at =: it came unexpanded from a macro, or = was not read as a plain character.',
      fix: 'Correct the key name, or remove the option the command does not support.',
      doc_slug: '73_keyval_unknown_key'
    },
    {
      id: :unknown_package_option,
      pattern: /LaTeX Error: Unknown option [`'](.+?)' for package [`']?([^\s'.]+)/,
      title: 'LaTeX Error: Unknown option for package',
      token_extractor: ->(match, _block) { match[1] },
      hint: lambda { |tok|
        "The package has no option '#{tok}'; check its spelling in the package documentation (texdoc), or remove it"
      },
      why: 'Options in \\usepackage[...]{pkg} must be ones the package declares. LaTeX also passes them on when another package loads the same one later, so the error can repeat at that later \\usepackage.',
      fix: 'Correct the option name (xcolor has x11names, not 11names) or remove it.',
      doc_slug: '80_unknown_package_option'
    },
    {
      id: :tikz_external_failed,
      pattern: /Package tikz Error: Sorry, the system call '.*?' did NOT result in a usable output file/m,
      title: 'Package tikz Error: externalization system call failed',
      hint: 'TikZ externalization (\\tikzexternalize, forest\'s external option) runs TeX for each picture and needs ' \
            'shell escape: build with LATEXOPTS="-shell-escape", or remove \\tikzexternalize',
      why: 'With \\tikzexternalize each picture is compiled by a separate TeX run that the document starts through \\write18. Without shell escape that run is refused, no picture file is made, and the picture is reported as failed; the recovery adds more errors at the same line.',
      fix: 'Allow shell escape for this build (LATEXOPTS="-shell-escape" l paper.tex), or remove \\tikzexternalize (and forest\'s external option) so pictures are drawn in the main run.',
      doc_slug: '79_tikz_external_failed'
    },
    *SILENT_AND_PACKAGE_CATALOG,
    {
      id: :lua_directlua_error,
      pattern: /\[\\directlua\]:\d+: (.+)/,
      title: 'Lua error in \\directlua',
      token_extractor: ->(match, _block) { match[1].to_s.sub(/\.\z/, '') },
      # Only a syntax error can come from TeX's expansion of the code; a
      # runtime error (a nil value) is in the Lua itself (TeX.SE 489395).
      hint: lambda { |tok|
        if tok.to_s.match?(/attempt to |bad argument|stack overflow|not enough memory|module '.*' not found|in function/)
          'Lua runtime error: the code ran and failed at this line (a nil value, a wrong argument, a missing file or module); ' \
            'check the values it uses'
        else
          'Lua error in \\directlua code: TeX expands the code before Lua reads it, so macros and active characters ' \
            '(csquotes ", babel shorthands) change it; use the luacode environment or a separate .lua file'
        end
      },
      why: '\\directlua passes its argument through TeX first: macros are expanded and active characters, such as the " that csquotes makes into a quote, are replaced before Lua parses the code.',
      fix: 'Put the code in a luacode environment (\\usepackage{luacode}) or a .lua file loaded with dofile(), or switch the active characters off around it.',
      doc_slug: '78_lua_directlua_error'
    },
    {
      id: :wrong_catcode_ampersand,
      pattern: /Package pgf Error: Single ampersand used with wrong catcode/,
      title: 'Package pgf Error: Single ampersand used with wrong catcode',
      hint: '& of a TikZ matrix (matrix of nodes, tikz-cd) was read inside an argument (\\only, \\uncover, a non-fragile frame, a macro); add ampersand replacement=\\& and write \\& between cells',
      why: 'A matrix of nodes (and tikz-cd) makes & active to separate cells. Text read as an argument, such as the body of \\only{...}, \\uncover{...}, a beamer frame or a macro, has its catcodes fixed before TikZ can change them, so & arrives as an ordinary alignment character.',
      fix: 'Add the option ampersand replacement=\\& to the matrix or tikzcd and write \\& instead of & between cells; or move the matrix out of the argument (\\only<1>{} around it instead of inside, or \\begin{onlyenv}<1> ... \\end{onlyenv}).',
      doc_slug: '76_wrong_catcode_ampersand'
    },
    {
      id: :bad_register_code,
      pattern: /Bad register code/i,
      title: 'Bad register code',
      hint: 'Register number out of bounds; must be non-negative (use \\newcount)',
      why: 'A TeX register number was negative or exceeded the maximum register index.',
      fix: 'Use non-negative register numbers or allocate with \\newcount / \\newdimen.',
      doc_slug: '43_bad_register_code'
    },
    {
      id: :nested_include,
      pattern: /\\include cannot be nested/i,
      title: 'LaTeX Error: \\include cannot be nested',
      hint: "\\include called inside included file; replace secondary with '\\input'",
      why: '\\include manages page clears and aux files and cannot be called recursively.',
      fix: 'Use \\input{...} instead of \\include{...} inside secondary files.',
      doc_slug: '44_nested_include'
    },
    {
      id: :no_counter_defined,
      pattern: /No counter [`']([^`']+)['`] defined/i,
      title: 'LaTeX Error: No counter defined',
      hint: lambda { |tok|
        tok ? "Counter '#{tok}' does not exist; declare with \\newcounter{#{tok}}" : 'Counter does not exist; declare with \\newcounter'
      },
      why: 'A counter operation was performed on an undeclared counter name.',
      fix: 'Declare the counter with \\newcounter{...} or check spelling.',
      doc_slug: '45_no_counter_defined'
    },
    {
      id: :command_undefined,
      pattern: /Command `?(\\?\S+?)'? undefined/i,
      title: 'LaTeX Error: Command undefined',
      hint: lambda { |tok|
        tok ? "Command '#{tok}' is not defined; use \\newcommand instead of \\renewcommand" : 'Command is not defined; use \\newcommand instead of \\renewcommand'
      },
      why: '\\renewcommand was used on a macro that has not yet been declared.',
      fix: 'Use \\newcommand to define the command or check for typos in the name.',
      doc_slug: '46_command_undefined'
    },
    {
      id: :file_ended_while_scanning,
      pattern: /File ended while scanning (?:use|text|definition|preamble) of (\\\S+?|\S+?) ?\.?$/i,
      title: 'File ended while scanning macro',
      # beamer's frame, tabularx and environ-based environments read their body
      # as an argument: a missing \end shows up as this error on the collector.
      hint: lambda { |tok|
        if tok.to_s.match?(/collect@*body|get@body|Collect@Body/i)
          'Environment never closed; add its \\end{...} (the \\begin is on this line)'
        elsif tok.to_s.include?('pgfplots@addplotimpl')
          'An \\addplot was never ended: it must end with ; (after the closing } of table {...} or {expression}), and its braces must balance'
        elsif tok
          "Unclosed brace in argument of '#{tok}'; add missing '}' before EOF"
        else
          "Unclosed brace before end of file; add missing '}'"
        end
      },
      why: 'End of file was reached while TeX was still looking for a closing brace, or for the \\end of an ' \
           'environment that reads its body as an argument (beamer frames, tabularx).',
      fix: 'Add the missing closing curly brace } to terminate the macro argument.',
      doc_slug: '47_file_ended_while_scanning'
    },
    {
      id: :package_amsmath_split_wont_work,
      pattern: /\\begin\{split\} won't work here/i,
      title: "Package amsmath Error: \\begin{split} won't work here",
      hint: "\\begin{split} outside display math; wrap inside '\\begin{equation}'",
      why: 'split environment is only allowed inside an existing math display (equation, gather).',
      fix: 'Wrap \\begin{split} ... \\end{split} inside \\begin{equation} ... \\end{equation}.',
      doc_slug: '48_package_amsmath_split_wont_work'
    },
    {
      id: :package_amsmath_invalid_intertext,
      pattern: /Invalid use of \\intertext/i,
      title: 'Package amsmath Error: Invalid use of \\intertext',
      hint: "\\intertext inside 'equation'; switch to '\\begin{align}' or move outside",
      why: '\\intertext can only be used inside multi-line alignment environments like align.',
      fix: 'Use align instead of equation, or place text outside the math environment.',
      doc_slug: '49_package_amsmath_invalid_intertext'
    },
    {
      id: :unknown_float_option,
      pattern: /Unknown float option [`']([^`']+)['`]/i,
      title: 'LaTeX Error: Unknown float option',
      hint: ->(tok) { tok == 'H' ? "Float option '[H]' requires '\\usepackage{float}'" : "Invalid float option '#{tok}'; use [!htbp]" },
      why: 'An unrecognized float placement specifier was provided.',
      fix: 'Load \\usepackage{float} for [H] placement, or use standard specifiers [!htbp].',
      doc_slug: '50_unknown_float_option'
    },
    {
      id: :package_tikz_missing_semicolon,
      pattern: /Giving up on this path\. Did you forget a semicolon\?/i,
      title: 'Package tikz Error: Missing semicolon',
      hint: "Missing semicolon ';' at end of TikZ path command; append ';'",
      why: 'A TikZ \\draw, \\node, or \\path command was not terminated with a semicolon.',
      fix: 'Append a semicolon ; to the end of the path statement.',
      doc_slug: '51_package_tikz_missing_semicolon'
    },
    {
      id: :package_pgfkeys_unknown_key,
      pattern: /Package pgfkeys Error: I do not know the key [`']([^`']+)['`]/i,
      title: 'Package pgfkeys Error: Unknown key',
      hint: lambda { |tok|
        tok ? "Unknown pgfkeys option '#{tok}'; check spelling or load library" : 'Unknown pgfkeys option; check spelling or load library'
      },
      why: 'A key passed to a TikZ/PGF command is not recognized.',
      fix: 'Check the key spelling or load the required library (\\usetikzlibrary{...}).',
      doc_slug: '52_package_pgfkeys_unknown_key'
    },
    {
      id: :not_allowed_in_lr_mode,
      pattern: /Not allowed in LR mode/i,
      title: 'LaTeX Error: Not allowed in LR mode',
      hint: 'Block environment in LR mode; provide required arguments (e.g. \\begin{thebibliography}{99})',
      why: 'A paragraph-level or list environment was invoked inside horizontal LR mode.',
      fix: 'Check for missing mandatory arguments to environments or move outside LR box.',
      doc_slug: '53_not_allowed_in_lr_mode'
    },
    {
      id: :package_enumitem_key_undefined,
      pattern: /Package enumitem Error: (\S+) undefined/i,
      title: 'Package enumitem Error: Key undefined',
      hint: lambda { |tok|
        tok ? "Undefined enumitem key '#{tok}'; check documentation (e.g. label, leftmargin)" : 'Undefined enumitem key; check documentation'
      },
      why: 'An invalid option key was passed to an enumitem list environment.',
      fix: 'Use valid enumitem options like label, leftmargin, itemsep, or topsep.',
      doc_slug: '54_package_enumitem_key_undefined'
    },
    {
      id: :package_kvsetkeys_undefined_key,
      pattern: /Package kvsetkeys Error: Undefined key `?([^']+)'?/i,
      title: 'Package kvsetkeys Error: Undefined key',
      hint: ->(tok) { tok ? "Undefined setup key '#{tok}'; check macro setup options" : 'Undefined setup key; check macro setup options' },
      why: 'An unknown key was passed to a package setup command (e.g. \\hypersetup).',
      fix: 'Verify option name spelling in the setup declaration.',
      doc_slug: '55_package_kvsetkeys_undefined_key'
    },
    {
      id: :unclosed_group_at_end,
      pattern: /\\end\{document\} reached inside an (?:unclosed (.+? group) opened by '(.+?)'|unfinished (\\\w+) conditional)/,
      title: '\\end{document} reached inside an unclosed group',
      token_extractor: ->(match, _block) { match[2] || match[3] },
      hint: lambda { |tok|
        tok ? "Unclosed '#{tok}' still open at \\end{document}; close it" : 'Group still open at \\end{document}; close it'
      },
      why: 'A brace group, \\begingroup, math shift, or \\if conditional was opened and never closed, so the rest of the document ran inside it. TeX reports this only as a note and exits 0.',
      fix: 'Close the group or conditional on the reported line (usually a stray { or $ in the preamble, or a macro definition missing its final }).',
      doc_slug: '56_unclosed_group_at_end'
    },
    {
      id: :include_target_missing,
      pattern: /\\include target '(.+?)' not found/,
      title: '\\include target not found',
      token_extractor: ->(match, _block) { match[1] },
      hint: lambda { |tok|
        tok ? "Create '#{tok}' or fix the \\include name; LaTeX skips a missing \\include silently" : 'Fix the \\include name; LaTeX skips a missing \\include silently'
      },
      why: 'An \\include named a file that does not exist. Unlike \\input, \\include only notes "No file" in the log and continues, so the chapter is missing from the PDF.',
      fix: 'Create the file, correct the name in \\include{...}, or remove the \\include.',
      doc_slug: '57_include_target_missing'
    },
    {
      id: :missing_character,
      pattern: /Missing character: there is no (\S+)(?: \([^)]*\))? in font (.+?), so the glyph/,
      title: 'Missing character: glyph not in font',
      token_extractor: ->(match, _block) { match[1] },
      hint: lambda { |tok|
        tok ? "No glyph for '#{tok}' in the current font; switch fonts or replace the character" : 'No glyph in the current font; switch fonts or replace the character'
      },
      why: 'The current font has no glyph for a character in the source, so TeX typeset nothing in its place. TeX only notes this in the log and exits 0.',
      fix: 'Load a font that covers the character (fontspec with xelatex or lualatex), use the LaTeX command for the symbol, or remove the character.',
      doc_slug: '58_missing_character'
    },
    {
      id: :dropped_text,
      pattern: /Text typeset with no font \(nullfont\) was dropped from the PDF: '(.*)'/,
      title: 'Text dropped: no font active',
      token_extractor: ->(match, _block) { match[1] },
      hint: ->(_tok, file) { LaTeXErrorCatalog.dropped_text_hint(file) },
      why: 'Inside a tikzpicture (or another picture) no font is active outside nodes, so TeX typesets stray text in nullfont and drops it, noting each lost character in the log.',
      fix: 'Put the text in a node, attach an option list to the command it belongs to, or delete the stray characters.',
      doc_slug: '72_dropped_text'
    },
    {
      id: :no_pages_of_output,
      pattern: /No pages of output: the document body typeset nothing/,
      title: 'No pages of output',
      hint: 'Document body produced no pages; check \\include targets, \\includeonly, and where \\end{document} sits',
      why: 'TeX shipped out no pages, so no PDF was written. The body between \\begin{document} and \\end{document} typeset nothing, usually because an \\include target is missing, \\includeonly excludes everything, or \\end{document} is misplaced.',
      fix: 'Make sure the document body contains typeset material and that every \\include target exists.',
      doc_slug: '59_no_pages_of_output'
    },
    {
      id: :pdf_driver_image_failed,
      pattern: /PDF driver could not include page (\d+) of image '(.+?)'/,
      title: 'PDF driver could not include an image page',
      token_extractor: ->(match, _block) { match[2] },
      hint: lambda { |tok|
        img = tok ? "'#{File.basename(tok)}'" : 'the image'
        "Image #{img} lacks that page or is unreadable; check the page= option against its page count"
      },
      why: 'XeTeX passes each image to its PDF driver, xdvipdfmx, which failed on it: usually \includegraphics[page=N] asks for a page the PDF does not have, or the file is damaged. The driver message goes only to the terminal; XeTeX itself either reports a bare driver return code or is killed mid-document, leaving truncated auxiliary files.',
      fix: 'Correct the page= option (pdfinfo shows the page count), or regenerate the image file.',
      doc_slug: '61_pdf_driver_image_failed'
    },
    {
      id: :pdf_driver_fatal,
      pattern: /PDF driver xdvipdfmx failed: (.+?), so no PDF was written/,
      title: 'PDF driver xdvipdfmx failed',
      token_extractor: ->(match, _block) { match[1] },
      hint: 'xdvipdfmx, the PDF driver of XeTeX, stopped; the cause is in its message',
      why: 'XeTeX writes its pages to xdvipdfmx, which turns them into the PDF. A fatal driver error ends the run without a PDF, and is printed only to the terminal, never to the .log file.',
      fix: 'Fix the image, font or special the message names; if unclear, try -e lualatex to see whether the input is at fault.',
      doc_slug: '62_pdf_driver_fatal'
    },
    {
      id: :invalid_in_math_mode,
      pattern: /Command (\\[A-Za-z@]+) invalid in math mode/,
      title: 'Command invalid in math mode',
      token_extractor: ->(match, _block) { match[1] },
      hint: ->(tok) { LaTeXErrorCatalog.math_mode_hint(tok) },
      why: 'A text font declaration or size switch was used inside math. Font declarations are rejected; size switches are silently ignored, so the formula keeps its default look.',
      fix: 'Use the math equivalent (\\mathbf, \\mathit, \\mathsf, \\mathtt, \\mathrm) or move the switch outside the formula.',
      doc_slug: '60_invalid_in_math_mode'
    },
    {
      id: :cannot_write_file,
      pattern: /I can't write on file\s+[`"'](?:"?)([^'"`]+?)(?:"?)['"`]/i,
      title: 'Cannot write to file',
      token_extractor: lambda do |match, _err_block, _file = nil, _line = nil|
        match[1]
      end,
      hint: lambda do |tok|
        dir = tok ? File.dirname(tok) : nil
        if dir && dir != '.'
          "Cannot write to '#{tok}'; target directory '#{dir}' does not exist or is not writable"
        else
          "Cannot write to '#{tok}'; target directory does not exist, or file is locked/read-only"
        end
      end,
      why: "TeX attempted to write an auxiliary file ('\\openout'), but the target path cannot be created because the directory does not exist or lacks write permissions.",
      fix: 'Ensure the target directory exists and is writable, or adjust the path in your LaTeX source.'
    }
  ].freeze
end
# rubocop:enable Layout/LineLength
