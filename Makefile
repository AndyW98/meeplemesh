# MeepleMesh developer commands. Run from the repository root.
# See docs/developer/building.md. Nothing here needs Tabletop Simulator.

VERSION ?= 0.0.0-dev
CHANNEL ?= dev
LUA     ?= lua5.2
BUSTED  ?= busted
LUACHECK ?= luacheck
LUACOV  ?= luacov
PYTHON  ?= python3

BUILD_DIR   := build/mod
REPORTS     := build/reports
TEST_REPORTS := $(REPORTS)/tests
COVERAGE_DIR := $(REPORTS)/coverage

export PYTHONDONTWRITEBYTECODE := 1

.DEFAULT_GOAL := help
.PHONY: help build lint test test-lua test-tools coverage check forbidden deploy deploy-dry-run release tools-check clean

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  make %-15s %s\n", $$1, $$2}'

build: ## Bundle mod/ entry scripts into build/mod (VERSION=, CHANNEL= to stamp)
	$(PYTHON) tools/build/bundle.py --version "$(VERSION)" --channel "$(CHANNEL)" --out $(BUILD_DIR)

lint: ## luacheck (TTS globals, Lua 5.2) and shell syntax checks
	$(LUACHECK) .
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done; echo "bash -n: scripts/*.sh OK"

test: test-lua test-tools ## Run all unit tests (mocked); JUnit XML in build/reports/tests

test-lua: ## busted specs on Lua 5.2 -> build/reports/tests/lua-junit.xml
	@mkdir -p $(TEST_REPORTS)
	@$(BUSTED) --lua=$(LUA) -o junit -Xoutput $(TEST_REPORTS)/lua-junit.xml; status=$$?; \
	  grep -m1 -o "<testsuites[^>]*>" $(TEST_REPORTS)/lua-junit.xml | sed 's/^/busted (Lua 5.2, mocked TTS): /'; \
	  if [ $$status -ne 0 ]; then $(BUSTED) --lua=$(LUA) -o utfTerminal; exit $$status; fi

test-tools: ## Python tooling tests -> build/reports/tests/tools-junit.xml
	$(PYTHON) tests/tools/run.py --junit $(TEST_REPORTS)/tools-junit.xml

coverage: ## LuaCov HTML report -> build/reports/coverage/index.html
	@rm -rf $(COVERAGE_DIR) && mkdir -p $(COVERAGE_DIR)
	$(BUSTED) --lua=$(LUA) --coverage -o TAP > $(COVERAGE_DIR)/busted.tap
	$(LUACOV)
	@echo "coverage report: $(COVERAGE_DIR)/index.html"

forbidden: ## Fail if saves, keys, caches or rulebooks are tracked
	scripts/check-forbidden-files.sh

check: forbidden lint test build ## Everything CI needs: forbidden files, lint, tests, build

deploy: build ## Push build/mod/global.lua into the loaded LOCAL dev save (loopback editor API)
	$(PYTHON) tools/deploy/tts_deploy.py --bundle $(BUILD_DIR)/global.lua --ui $(BUILD_DIR)/global.xml

deploy-dry-run: build ## Fetch scripts from TTS and report what deploy would change
	$(PYTHON) tools/deploy/tts_deploy.py --bundle $(BUILD_DIR)/global.lua --ui $(BUILD_DIR)/global.xml --dry-run

release: ## Build release assets into dist/ (VERSION= required, e.g. make release VERSION=1.2.3)
	@if [ "$(VERSION)" = "0.0.0-dev" ]; then echo "set VERSION, e.g. make release VERSION=1.2.3" >&2; exit 2; fi
	scripts/build-release.sh "$(VERSION)"

tools-check: ## Report whether the toolchain is installed (scripts/install-tools.sh --check)
	scripts/install-tools.sh --check

clean: ## Remove build/, dist/ and coverage stats
	rm -rf build dist luacov.stats.out luacov.report.out
