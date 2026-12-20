SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

IMAGE_NAME := sshjumphost
IMAGE_TAG ?= test
IMAGE ?= $(IMAGE_NAME):$(IMAGE_TAG)
TRIVY_CACHE_DIR ?= $(HOME)/.cache/trivy
BUILD_ARGS ?=
SKIP_TRIVY ?= 0

COMMIT_REF ?= $(shell git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)
COMMIT_HASH ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo unknown)
BUILD_DATE ?= $(shell date -u +%Y-%m-%dT%H:%M:%SZ)

.PHONY: help build lint lint-dockerfile lint-shell lint-compose test test-no-build scan check clean

help:
	@echo "$(IMAGE_NAME) — common container tasks"
	@echo ""
	@echo "  make build          Build Docker image ($(IMAGE))"
	@echo "  make lint           Run Dockerfile, shell script, compose, and README lints"
	@echo "  make test           Run ./tests/run.sh (respects TEST_IMAGE if set)"
	@echo "  make test-no-build  Run ./tests/run.sh --no-build against $(IMAGE)"
	@echo "  make scan           Run Trivy vulnerability scan (HIGH,CRITICAL, --ignore-unfixed)"
	@echo "  make check          Run lint, test, and scan (SKIP_TRIVY=1 to skip Trivy)"
	@echo "  make clean          Remove local image ($(IMAGE))"

build:
	docker build \
		--build-arg COMMIT_REF="$(COMMIT_REF)" \
		--build-arg COMMIT_HASH="$(COMMIT_HASH)" \
		--build-arg BUILD_DATE="$(BUILD_DATE)" \
		$(BUILD_ARGS) \
		-t "$(IMAGE)" .

lint-dockerfile:
	@set -euo pipefail; \
	if command -v hadolint >/dev/null 2>&1; then \
		hadolint Dockerfile; \
	elif command -v docker >/dev/null 2>&1; then \
		docker run --rm -i hadolint/hadolint < Dockerfile; \
	else \
		echo "FAIL: neither hadolint nor docker is available" >&2; \
		exit 1; \
	fi; \
	echo "OK [hadolint]: Dockerfile"

lint-shell:
	@set -euo pipefail; \
	sh_files=(); \
	while IFS= read -r -d '' f; do \
		sh_files+=("$${f#./}"); \
	done < <(find . \
		\( -path './.git' -o -path './_dev' \) -prune -o \
		-type f \( -name '*.sh' -o -name 'entrypoint' -o -name 'sshjumphost' \) \
		-print0 | sort -z); \
	if [ "$${#sh_files[@]}" -gt 0 ]; then \
		if command -v shellcheck >/dev/null 2>&1; then \
			shellcheck "$${sh_files[@]}"; \
		elif command -v docker >/dev/null 2>&1; then \
			docker run --rm -v "$$(realpath .):/mnt:ro" -w /mnt koalaman/shellcheck:stable "$${sh_files[@]}"; \
		else \
			echo "FAIL: neither shellcheck nor docker is available" >&2; \
			exit 1; \
		fi; \
		echo "OK [shellcheck]: $${sh_files[*]}"; \
	else \
		echo "OK [shellcheck]: no shell scripts found"; \
	fi

lint-compose:
	@set -euo pipefail; \
	if ! command -v docker >/dev/null 2>&1; then \
		echo "FAIL: docker is required to validate examples/docker-compose*.yml" >&2; \
		exit 1; \
	fi; \
	found=0; \
	for f in examples/docker-compose*.yml examples/docker-compose*.yaml; do \
		[ -f "$$f" ] || continue; \
		found=1; \
		docker compose -f "$$f" config -q; \
		echo "OK [compose]: $$f"; \
	done; \
	if [ "$$found" -eq 0 ]; then \
		echo "FAIL: no examples/docker-compose*.yml found" >&2; \
		exit 1; \
	fi

lint: lint-dockerfile lint-shell lint-compose
	@set -euo pipefail; \
	if [ -f README.md ]; then \
		sz=$$(wc -c < README.md); \
		if [ "$$sz" -ge 25000 ]; then \
			echo "FAIL [readme]: README.md is $${sz} bytes (>= 25000 Docker Hub limit)" >&2; \
			exit 1; \
		fi; \
		echo "OK [readme]: $${sz} bytes (< 25000)"; \
	fi

test:
	IMAGE="$(IMAGE)" ./tests/run.sh

test-no-build:
	IMAGE="$(IMAGE)" ./tests/run.sh --no-build

scan:
	@set -euo pipefail; \
	target="$${TEST_IMAGE:-$(IMAGE)}"; \
	if ! docker image inspect "$$target" >/dev/null 2>&1; then \
		echo "Image $$target not found locally; building first..."; \
		$(MAKE) --no-print-directory build IMAGE="$$target"; \
	fi; \
	mkdir -p "$(TRIVY_CACHE_DIR)"; \
	if command -v trivy >/dev/null 2>&1; then \
		trivy image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed "$$target"; \
	else \
		docker run --rm \
			-v /var/run/docker.sock:/var/run/docker.sock \
			-v "$(TRIVY_CACHE_DIR):/root/.cache/trivy" \
			aquasec/trivy image --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed "$$target"; \
	fi

check: lint test
	@if [ "$(SKIP_TRIVY)" != "1" ]; then \
		$(MAKE) --no-print-directory scan; \
	else \
		echo "=== Skipping Trivy scan (SKIP_TRIVY=1) ==="; \
	fi

clean:
	docker rmi -f "$(IMAGE)" 2>/dev/null || true
