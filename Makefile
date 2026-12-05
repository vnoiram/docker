# Build helper for the images in this repository.
#
#   make                  list images
#   make build            build every image
#   make <image>          build one image (e.g. make nettools)
#   make builder-full     build a builder target (base|go|rust|node|full)
#   make test             build + run smoke tests
#   make lint             hadolint + shellcheck (via containers)

RUNTIME ?= $(shell command -v docker >/dev/null 2>&1 && echo docker || echo podman)
PREFIX  ?= local
TAG     ?= latest
UID     ?= $(shell id -u)
GID     ?= $(shell id -g)
BUILD_FLAGS ?=

# Every top-level directory containing a Dockerfile is an image.
IMAGES  := $(sort $(patsubst %/Dockerfile,%,$(wildcard */Dockerfile)))
BUILDER_TARGETS := base go rust node full

.PHONY: help build test lint $(IMAGES) $(addprefix builder-,$(BUILDER_TARGETS))

help:
	@echo "images: $(IMAGES)"
	@echo "builder targets: $(addprefix builder-,$(BUILDER_TARGETS))"
	@echo "usage: make <image> | make build | make test | make lint"

build: $(IMAGES)

$(filter-out builder,$(IMAGES)):
	$(RUNTIME) build $(BUILD_FLAGS) -t $(PREFIX)/$@:$(TAG) $@

builder: builder-base

$(addprefix builder-,$(BUILDER_TARGETS)):
	$(RUNTIME) build $(BUILD_FLAGS) \
	  --build-arg UID=$(UID) --build-arg GID=$(GID) \
	  --target $(@:builder-%=%) \
	  -t $(PREFIX)/builder:$(if $(filter base,$(@:builder-%=%)),$(TAG),$(@:builder-%=%)) builder

test:
	RUNTIME=$(RUNTIME) PREFIX=$(PREFIX) TAG=$(TAG) ./tests/smoke.sh

lint:
	@for f in $(addsuffix /Dockerfile,$(IMAGES)); do \
	  echo "hadolint $$f"; \
	  $(RUNTIME) run --rm -i -v "$(CURDIR)/.hadolint.yaml:/.config/hadolint.yaml:ro" \
	    docker.io/hadolint/hadolint:latest hadolint - < $$f || exit 1; \
	done
	$(RUNTIME) run --rm -v "$(CURDIR):/mnt:ro" -w /mnt docker.io/koalaman/shellcheck:stable \
	  bin/drun tests/smoke.sh sshd/entrypoint.sh
