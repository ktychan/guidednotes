# vim:number
LATEXMK = latexmk -halt-on-error -interaction=nonstopmode -silent

GREEN  = \033[32m
RED    = \033[31m
YELLOW = \033[33m
ORANGE = \033[38;5;208m
RESET  = \033[0m

# Timestamp is fixed at parse time so all rules in one invocation share the
# same log file.
TS  := $(shell date +%Y%m%d-%H%M%S)
LOG  = .aux/make-$(TS).log

# RUN_ONE: shell function body.
# Runs latexmk synchronously, then prints okay/fail with the elapsed time
# in orange brackets on the right edge of the terminal.
# Called as: run_one() { $(RUN_ONE); }; run_one [latexmk options] file.tex
RUN_ONE = \
	_cols=$$(tput cols 2>/dev/null || echo $${COLUMNS:-80}); \
	printf '[latexmk, $(YELLOW)....$(RESET)] %s' "$$*"; \
	_start=$$(date +%s); \
	( set -x; $(LATEXMK) "$$@" ) >> $(LOG) 2>&1; \
	_rc=$$?; _el=$$(( $$(date +%s) - $$_start )); \
	_timer=$$(printf '[%d:%02d]' "$$(( $$_el / 60 ))" "$$(( $$_el % 60 ))"); \
	_tlen=$$(printf '%s' "$$_timer" | wc -c); \
	_col=$$(( $$_cols - $$_tlen + 1 )); \
	if [ $$_rc -eq 0 ]; then \
	    printf '\r[latexmk, $(GREEN)okay$(RESET)] %s\033[%dG$(ORANGE)%s$(RESET)\n' \
	        "$$*" "$$_col" "$$_timer"; \
	else \
	    printf '\r[latexmk, $(RED)FAIL$(RESET)] %s  (see $(LOG))\033[%dG$(ORANGE)%s$(RESET)\n' \
	        "$$*" "$$_col" "$$_timer"; \
	    exit 1; \
	fi

# run_latex <[latexmk options] file>: make-level wrapper for one latexmk run.
define run_latex
	@mkdir -p .aux
	@ln -sf make-$(TS).log .aux/make.log
	@run_one() { $(RUN_ONE); }; run_one $(1)
endef

.PHONY: FORCE
FORCE:

.NOTPARALLEL:

%-final.pdf: %.tex FORCE
	$(call run_latex,-jobname=final $<)

%-draft.pdf: %.tex FORCE
	$(call run_latex,-jobname=draft $<)

%.pdf: %.tex FORCE
	$(call run_latex,$<)
