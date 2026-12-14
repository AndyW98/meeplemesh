# MeepleMesh developer commands. Run from the repository root.
# See docs/developer/building.md. Nothing here needs Tabletop Simulator.

VERSION ?= 0.0.0-dev
CHANNEL ?= dev
LUA     ?= lua5.2
BUSTED  ?= busted
LUACHECK ?= luacheck
LUACOV  ?= luacov
PYTHON  ?= python3
GO      ?= go
# Use the installed Go (1.24.1+); never download another toolchain implicitly.
GOTOOLCHAIN ?= local
export GOTOOLCHAIN

BUILD_DIR   := build/mod
REPORTS     := build/reports
TEST_REPORTS := $(REPORTS)/tests
COVERAGE_DIR := $(REPORTS)/coverage

export PYTHONDONTWRITEBYTECODE := 1

.DEFAULT_GOAL := help
.PHONY: help build lint test test-lua test-tools test-connector harness live-harness connector connector-release coverage check forbidden deploy deploy-dry-run deploy-controller release tools-check clean

help: ## List targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "}; {printf "  make %-15s %s\n", $$1, $$2}'

build: ## Bundle mod/ entry scripts into build/mod (VERSION=, CHANNEL= to stamp)
	$(PYTHON) tools/build/bundle.py --version "$(VERSION)" --channel "$(CHANNEL)" --out $(BUILD_DIR)

lint: ## luacheck (TTS globals, Lua 5.2) and shell syntax checks
	$(LUACHECK) .
	@for f in scripts/*.sh; do bash -n "$$f" || exit 1; done; echo "bash -n: scripts/*.sh OK"

test: test-lua test-tools test-connector ## Run all unit tests (mocked); reports in build/reports/tests

test-lua: ## busted specs on Lua 5.2 -> build/reports/tests/lua-junit.xml
	@mkdir -p $(TEST_REPORTS)
	@$(BUSTED) --lua=$(LUA) -o junit -Xoutput $(TEST_REPORTS)/lua-junit.xml; status=$$?; \
	  grep -m1 -o "<testsuites[^>]*>" $(TEST_REPORTS)/lua-junit.xml | sed 's/^/busted (Lua 5.2, mocked TTS): /'; \
	  if [ $$status -ne 0 ]; then $(BUSTED) --lua=$(LUA) -o utfTerminal; exit $$status; fi

test-tools: ## Python tooling tests -> build/reports/tests/tools-junit.xml
	$(PYTHON) tests/tools/run.py --junit $(TEST_REPORTS)/tools-junit.xml

test-connector: ## Connector (Go): gofmt, vet for every OS, unit tests (mock upstreams), packaging tests
	@command -v $(GO) >/dev/null 2>&1 || { echo "Go 1.24.1+ is needed for the Connector: see docs/developer/connector.md" >&2; exit 1; }
	@unformatted="$$(cd connector && gofmt -l .)"; if [ -n "$$unformatted" ]; then echo "gofmt needed: $$unformatted" >&2; exit 1; fi
	cd connector && $(GO) vet ./... && GOOS=windows $(GO) vet ./... && GOOS=darwin $(GO) vet ./...
	@mkdir -p $(TEST_REPORTS)
	@cd connector && $(GO) test -count=1 -cover ./... > ../$(TEST_REPORTS)/connector-go-test.txt 2>&1; status=$$?; \
	  sed 's/^/go test (Connector, mock upstreams): /' ../$(TEST_REPORTS)/connector-go-test.txt; exit $$status
	$(PYTHON) -m unittest connector/scripts/test_notices.py connector/scripts/test_package.py

harness: ## Headless tic-tac-toe games and generic-mode rounds on the fake table (mocked TTS, scripted seeded model), each run twice for determinism
	$(LUA) tests/harness/run_tictactoe.lua --seed 1 --games 10 --mistakes 15 --save-load-at 4
	$(LUA) tests/harness/run_generic.lua --seed 1 --rounds 6 --mistakes 15 --object-every 3 --save-load-at 4 --talk-every 5

live-harness: ## OWNER ONLY, not in check: games vs a real endpoint (ENDPOINT= MODEL= TYPE=local|connector|cloud [KEY_ENV=NAME GAMES=N])
	$(LUA) tests/harness/run_live_tictactoe.lua --endpoint "$(ENDPOINT)" --model "$(MODEL)" --endpoint-type "$(TYPE)" \
	  $(if $(KEY_ENV),--key-env "$(KEY_ENV)") $(if $(GAMES),--games "$(GAMES)") $(if $(MODEL_VERSION),--model-version "$(MODEL_VERSION)")

connector: ## Build the Connector for this computer -> build/connector/meeplemesh-connector
	cd connector && CGO_ENABLED=0 $(GO) build -trimpath -ldflags "-X main.version=$(VERSION)" -o ../build/connector/ ./cmd/meeplemesh-connector

connector-release: ## Cross-compile Connector assets into dist/ (run after make release, VERSION= required)
	@if [ "$(VERSION)" = "0.0.0-dev" ]; then echo "set VERSION, e.g. make connector-release VERSION=1.2.3" >&2; exit 2; fi
	connector/scripts/release.sh "$(VERSION)"

coverage: ## LuaCov HTML report -> build/reports/coverage/index.html
	@rm -rf $(COVERAGE_DIR) && mkdir -p $(COVERAGE_DIR)
	$(BUSTED) --lua=$(LUA) --coverage -o TAP > $(COVERAGE_DIR)/busted.tap
	$(LUACOV)
	@echo "coverage report: $(COVERAGE_DIR)/index.html"

forbidden: ## Fail if saves, keys, caches or rulebooks are tracked
	scripts/check-forbidden-files.sh

check: forbidden lint test harness build ## Everything CI needs: forbidden files, lint, tests, harness, build

deploy: build ## Push build/mod/global.lua into the loaded LOCAL dev save (loopback editor API)
	$(PYTHON) tools/deploy/tts_deploy.py --bundle $(BUILD_DIR)/global.lua --ui $(BUILD_DIR)/global.xml

deploy-dry-run: build ## Fetch scripts from TTS and report what deploy would change
	$(PYTHON) tools/deploy/tts_deploy.py --bundle $(BUILD_DIR)/global.lua --ui $(BUILD_DIR)/global.xml --dry-run

deploy-controller: build ## Push build/mod/controller.lua into the controller block (needs a placeholder script first; OBJECT_GUID= optional)
	$(PYTHON) tools/deploy/tts_deploy.py --controller --bundle $(BUILD_DIR)/controller.lua $(if $(OBJECT_GUID),--object-guid $(OBJECT_GUID),)

release: ## Build release assets (mod + Connector) into dist/ (VERSION= required, e.g. make release VERSION=1.2.3)
	@if [ "$(VERSION)" = "0.0.0-dev" ]; then echo "set VERSION, e.g. make release VERSION=1.2.3" >&2; exit 2; fi
	scripts/build-release.sh "$(VERSION)"
	connector/scripts/release.sh "$(VERSION)"

tools-check: ## Report whether the toolchain is installed (scripts/install-tools.sh --check)
	scripts/install-tools.sh --check

clean: ## Remove build/, dist/ and coverage stats
	rm -rf build dist luacov.stats.out luacov.report.out
