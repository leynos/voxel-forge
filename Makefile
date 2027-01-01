# Every uv call goes through the vendored helper, which cleans the environment,
# uses the global uv cache, runs offline first and goes online at most once. See
# https://github.com/leynos/shared-actions/tree/main/uv_gate for the contract.
UV_GATE ?= python3 scripts/uv_gate.py
UV ?= uv
# The helper finds uv on PATH, so a caller's UV=/path/to/uv is honoured by putting
# that uv's directory first on PATH for every recipe.
export PATH := $(if $(findstring /,$(UV)),$(patsubst %/,%,$(dir $(UV))):)$(PATH)
.PHONY: prepare fmt check-fmt lint lint-python dead-code install-nose duplication \
        lint-editor typecheck test test-editor markdownlint nixie

.DEFAULT_GOAL := fmt

prepare: ## Install the locked development environment, offline first
	$(UV_GATE) prepare --inexact

# All gates share caches and must stay sequential, including under make -j.
.NOTPARALLEL:

# Overridable so continuous integration can supply `npx --yes markdownlint-cli2`
# without duplicating the file list. There is no repository-level markdownlint
# configuration, so the maintained files are enumerated rather than globbed:
# a glob would descend into node_modules.
MDLINT ?= markdownlint-cli2

PYTHON_TARGETS := src/voxel_forge tests
# Managed PyPy 3.12 is PyPy 8; keep the parser version explicit.
PYLINT_PYTHON ?= pypy@3.12
PYLINT_VERSION ?= 4.0.9
PYLINT = $(UV_GATE) tool --managed-python --python $(PYLINT_PYTHON) --from 'pylint==$(PYLINT_VERSION)' -- pylint --load-plugins=
DF12_PYTHON ?= 3.14
DF12_PYTHON_LINTS_REF := 1d6c3bba594651823c9ba8e8b40265cae59a1c52
DF12_PYTHON_LINTS = git+https://github.com/leynos/df12-python-lints.git@$(DF12_PYTHON_LINTS_REF)
DF12_PYLINT_MESSAGES := R9101,C9102,R9103,R9104,C9105,C9106,C9107,R9108,R9109,R9110,R9111,R9112,C9112
DF12_PYLINT = $(UV_GATE) tool --managed-python --python $(DF12_PYTHON) \
	--from 'pylint==$(PYLINT_VERSION)' --with '$(DF12_PYTHON_LINTS)' \
	-- pylint --disable=all --load-plugins=df12_python_lints \
	--enable=$(DF12_PYLINT_MESSAGES)
SKYLOS = $(UV_GATE) tool --managed-python --python $(DF12_PYTHON) --from 'df12-python-lints[skylos] @ $(DF12_PYTHON_LINTS)' -- df12-skylos
DUPLICATION_GATE = $(UV_GATE) tool --managed-python --python $(DF12_PYTHON) --from '$(DF12_PYTHON_LINTS)' -- df12-duplication

MARKDOWN_PATHS := \
	README.md \
	README.th.md \
	docs/developers-guide.md \
	docs/fork-and-interface-boundary.md \
	docs/migration-0.2.md \
	docs/migration-0.3.md \
	docs/provenance.md \
	docs/users-guide.md \
	AGENTS.md \
	docs/roadmap.md \
	docs/lint-standards.md \
	docs/execplans/readiness-gate.md

fmt: prepare
	$(UV_GATE) run -- ruff format src tests
	$(UV_GATE) run -- ruff check --select I --fix src tests
	cd editor && bun run fmt

check-fmt: prepare
	$(UV_GATE) run -- ruff format --check src tests

lint: lint-python dead-code duplication yamllint actionlint

lint-python: prepare
	$(UV_GATE) run -- ruff check src tests
	$(PYLINT) $(PYTHON_TARGETS)
	$(DF12_PYLINT) $(PYTHON_TARGETS)

# Interrogate scans each target recursively, subject to its default exclusions.
INTERROGATE_VERSION ?= 1.7.0
INTERROGATE_TARGETS ?= $(PYTHON_TARGETS) scripts
# Level 2 prints a MISSED row per undocumented definition, which the
# `interrogate` recipe below looks for: the rounded percentage alone can pass a
# lone gap.
INTERROGATE_FLAGS ?= -vv --fail-under 100
INTERROGATE ?= $(UV_GATE) tool --from 'interrogate==$(INTERROGATE_VERSION)' -- interrogate

# Interrogate rounds its percentage to one decimal, so `--fail-under 100` alone
# can pass a lone gap. This recipe also fails when `grep` finds a MISSED row in
# the report on standard output. `grep` reads the whole report (no `-q`), so an
# early exit cannot break the pipe under `pipefail`.
.PHONY: interrogate
interrogate: ## Enforce complete Python docstring coverage
	@report="$$($(INTERROGATE) $(INTERROGATE_FLAGS) $(INTERROGATE_TARGETS))"; \
	  status=$$?; \
	  printf '%s\n' "$$report"; \
	  test "$$status" -eq 0 || exit "$$status"; \
	  if printf '%s\n' "$$report" | grep '| *MISSED *|' >/dev/null; then \
	    printf '%s\n' 'interrogate: undocumented definitions remain; see the MISSED rows above' >&2; \
	    exit 1; \
	  fi

# `lint` runs the docstring gate; Make adds this prerequisite to the `lint`
# rule above.
lint: interrogate

dead-code:
	$(SKYLOS) check --repository .

install-nose:
	$(DUPLICATION_GATE) install --repository .

duplication: install-nose
	$(DUPLICATION_GATE) check --repository .

lint-editor:
	cd editor && bun run check:fmt
	cd editor && bun run lint

typecheck:
	cd editor && bun run check:types

test: prepare
	$(UV_GATE) run -- pytest -q

test-editor:
	cd editor && bun run test

markdownlint:
	$(MDLINT) $(MARKDOWN_PATHS)

nixie:
	nixie

YAMLLINT ?= yamllint
ACTIONLINT ?= actionlint

.PHONY: yamllint actionlint

# yamllint reads `.yamllint.yml`, which extends `.yamllint-estate.yml`, and
# resolves that path against the current directory, so run it from the root.
yamllint: SHELL := bash
yamllint: .SHELLFLAGS := -eo pipefail -c
yamllint:
	git ls-files -z '*.yml' '*.yaml' | xargs -0 -r $(YAMLLINT) --strict --

actionlint:
	$(ACTIONLINT)
