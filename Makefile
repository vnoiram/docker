# Build helper for the images in this repository.
#
#   make                  list images
#   make build            build every image (default targets)
#   make <image>          build one image (e.g. make nettools)
#   make <image>-<target> build a stage of a multi-target image
#                         (e.g. make builder-rust, make docs-full)
#   make test             run CLI tests and default image smoke tests
#   make test-cli         run CLI tests without a container runtime
#   make test-all         test all image stages and compose stacks
#   make test-compose     start each compose stack and check it
#   make lint             hadolint + shellcheck (via containers)
#   make scan             run secscan on this repository
#   make clean            remove test scratch files and logs

RUNTIME ?= $(shell command -v docker >/dev/null 2>&1 && echo docker || echo podman)
PREFIX  ?= local
TAG     ?= latest
UID     ?= $(shell id -u)
GID     ?= $(shell id -g)
BUILD_FLAGS ?=

# Pinned so a new linter release cannot break `make lint` unannounced.
HADOLINT_VERSION   ?= v2.15.1
SHELLCHECK_VERSION ?= v0.12.0

# Every top-level directory containing a Dockerfile is an image.
IMAGES := $(sort $(patsubst %/Dockerfile,%,$(wildcard */Dockerfile)))

# Multi-target images: the first target is the default (tag $(TAG)),
# the others are tagged with the target name.
TARGETS_builder := base go rust node full win
TARGETS_docs    := base full
MULTI           := builder docs
MULTI_RULES     := $(foreach i,$(MULTI),$(addprefix $(i)-,$(TARGETS_$(i))))
EXTRA_TEST_STAGES := $(filter-out $(addsuffix -base,$(MULTI)) builder-win,$(MULTI_RULES))

# Images that take the host UID/GID as build args.
UID_IMAGES := builder

SHELL_SCRIPTS := $(sort $(wildcard bin/* tests/*.sh */*.sh))

.PHONY: help build test test-cli test-all test-compose lint scan clean $(IMAGES) $(MULTI_RULES)

help:
	@echo "images: $(IMAGES)"
	@echo "multi-target: $(MULTI_RULES)"
	@echo "usage: make <image> | make build | make test | make test-all | make lint"

build: $(IMAGES)

$(filter-out $(MULTI),$(IMAGES)):
	$(RUNTIME) build $(BUILD_FLAGS) -t $(PREFIX)/$@:$(TAG) $@

# `make builder` == `make builder-base`, etc.
$(MULTI): %: %-base

image_of  = $(firstword $(subst -, ,$1))
target_of = $(patsubst $(call image_of,$1)-%,%,$1)

$(MULTI_RULES):
	$(RUNTIME) build $(BUILD_FLAGS) \
	  $(if $(filter $(call image_of,$@),$(UID_IMAGES)),--build-arg UID=$(UID) --build-arg GID=$(GID)) \
	  --target $(call target_of,$@) \
	  -t $(PREFIX)/$(call image_of,$@):$(if $(filter base,$(call target_of,$@)),$(TAG),$(call target_of,$@)) \
	  $(call image_of,$@)

test: test-cli
	RUNTIME=$(RUNTIME) PREFIX=$(PREFIX) TAG=$(TAG) ./tests/smoke.sh

test-cli:
	python3 tests/cli.py

test-all: test-cli
	RUNTIME=$(RUNTIME) PREFIX=$(PREFIX) TAG=$(TAG) ./tests/smoke.sh $(IMAGES) builder-win $(EXTRA_TEST_STAGES)
	$(MAKE) test-compose

test-compose:
	RUNTIME=$(RUNTIME) PREFIX=$(PREFIX) TAG=$(TAG) ./tests/compose.sh

lint:
	@for f in $(addsuffix /Dockerfile,$(IMAGES)); do \
	  echo "hadolint $$f"; \
	  $(RUNTIME) run --rm -i -v "$(CURDIR)/.hadolint.yaml:/.config/hadolint.yaml:ro" \
	    docker.io/hadolint/hadolint:$(HADOLINT_VERSION) hadolint - < $$f || exit 1; \
	done
	$(RUNTIME) run --rm -v "$(CURDIR):/mnt:ro" -w /mnt docker.io/koalaman/shellcheck:$(SHELLCHECK_VERSION) -x \
	  $(SHELL_SCRIPTS)

# Tool images run as root by design (drun maps the host user at run time),
# so the "missing USER" rules are excluded here; see also .trivyignore.
SCAN_SEMGREP_EXCLUDE := dockerfile.security.missing-user.missing-user,dockerfile.security.missing-user-entrypoint.missing-user-entrypoint

scan: secscan
	DRUN_ARGS="-v secscan-cache:/cache -e SEMGREP_EXCLUDE_RULES=$(SCAN_SEMGREP_EXCLUDE)" \
	  RUNTIME=$(RUNTIME) ./bin/drun $(PREFIX)/secscan:$(TAG)

clean:
	rm -rf tests/.tmp
