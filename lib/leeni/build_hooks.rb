# frozen_string_literal: true

# ==============================================================================
# lib/leeni/build_hooks.rb
#
# Runtime TeX hook snippets injected by LatexBuilder during compilation.
# Extracted from lib/leeni/builder.rb.
# ==============================================================================

module LeeniBuildHooks
  LABEL_HOOK = '\let\lit@orig@pw\protected@write' \
               '\long\def\protected@write#1#2#3{' \
               '\ifx#1\@auxout\typeout{LIT_LBL:\the\inputlineno:\detokenize{#3}}\fi' \
               '\lit@orig@pw{#1}{#2}{#3}}'

  BIBLATEX_HOOK = '\AtBeginDocument{\@ifpackageloaded{biblatex}{\AtEveryBibitem{\typeout{BIB_ENTRY: \thefield{entrykey}}}}{}}'

  # Lost glyphs become errors with their source line (see log_promoter.rb).
  LOST_CHARS_HOOK = '\ifdefined\AddToHook\AddToHook{begindocument/end}{\tracinglostchars=3 }\fi'

  # Marks every box start and logs float/marginpar entry points started inside
  # a box so diagnostic_lost_floats.rb can pinpoint "Float(s) lost".
  FLOAT_BOX_HOOK = '\def\leeni@fltinstall{' \
                   '\let\leeni@apbr\@arrayparboxrestore' \
                   '\def\@arrayparboxrestore{\def\leeni@inbox{}\leeni@apbr}' \
                   '\protected\def\leeni@flt##1{\ifdefined\leeni@inbox\ifinner\else' \
                   '\typeout{LEENI_FLOAT_IN_BOX:\the\inputlineno:##1}\fi\fi}' \
                   '\ifdefined\@float@Hx\let\leeni@xf\@float@Hx\def\@float@Hx##1{\leeni@flt{##1}\leeni@xf{##1}}' \
                   '\else\let\leeni@xf\@xfloat\def\@xfloat##1{\leeni@flt{##1}\leeni@xf{##1}}\fi' \
                   '\let\leeni@mp\marginpar\def\marginpar{\leeni@flt{marginpar}\leeni@mp}}' \
                   '\ifdefined\AddToHook\AddToHook{begindocument/end}{\leeni@fltinstall}\fi'

  # Untagged builds (the default; --tag-on keeps the document's): tagging=off
  # after \DocumentMetadata keys, without unicode-math tagging hooks.
  TAG_OFF_HOOK = '\makeatletter\ifdefined\DocumentMetadata\ifdefined\NewCommandCopy' \
                 '\NewCommandCopy\leeni@DocumentMetadata\DocumentMetadata' \
                 '\RenewDocumentCommand\DocumentMetadata{m}{\leeni@DocumentMetadata{#1,tagging=off}' \
                 '\@ifpackageloaded{latex-lab-testphase-math}' \
                 '{\RemoveFromHook{package/unicode-math/after}[latex-lab-testphase-math]}{}}' \
                 '\fi\fi\makeatother'

  RUNTIME_HOOK = "\\makeatletter#{LABEL_HOOK}#{BIBLATEX_HOOK}#{LOST_CHARS_HOOK}#{FLOAT_BOX_HOOK}\\makeatother".freeze
end
