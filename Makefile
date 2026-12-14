# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

SHELL := bash
.ONESHELL:
.SHELLFLAGS := -euo pipefail -c

PUU_VERSION           ?= 1
PUU_VARIANT           ?= gnome
SOURCE_DATE_EPOCH     ?= 1735689600

OUTPUT_DIR            ?= build
OVERLAY               ?= overlay
PUU_OVERLAY_DIR       := $(abspath $(OVERLAY))
ifeq ($(wildcard $(PUU_OVERLAY_DIR)/.),)
$(error OVERLAY=$(OVERLAY) is not a directory)
endif
BOARD_DIR             := $(abspath $(OUTPUT_DIR)/$(BOARD))
CACHE_DIR             := $(HOME)/.cache/puu
DOWNLOAD_DIR          := $(CACHE_DIR)/download
CCACHE_DIR            := $(CACHE_DIR)/ccache
STAMP_DIR             := $(BOARD_DIR)/stamp

BUILDROOT_JOBS        ?= 8
BUILDROOT_VERSION     ?= 2026.08
BUILDROOT_HASH        ?= 87aaca4164ea9d5c8085854953018263f7963f07c22e73a2a2185cc98c581c34
BUILDROOT_URL         ?= https://buildroot.org/downloads/buildroot-$(BUILDROOT_VERSION).tar.xz
BUILDROOT_DL_DIR      := $(DOWNLOAD_DIR)/buildroot
BUILDROOT_TARBALL     := $(BUILDROOT_DL_DIR)/source/$(BUILDROOT_HASH)/buildroot-$(BUILDROOT_VERSION).tar.xz
BUILDROOT_PATCH       := $(CURDIR)/buildroot.patch
BUILDROOT_PATCH_KEY   := $(shell sha256sum $(BUILDROOT_PATCH) | cut -d' ' -f1)
BUILDROOT_SRC_DIR     := $(BOARD_DIR)/src/$(BUILDROOT_HASH)/buildroot-$(BUILDROOT_VERSION)
BUILDROOT_PATCH_LOCK  := $(abspath $(OUTPUT_DIR))/.locks/$(BOARD).patch
BUILDROOT_PATCH_STAMP := $(STAMP_DIR)/$(BUILDROOT_VERSION)/$(BUILDROOT_HASH)/$(BUILDROOT_PATCH_KEY)/patch

SDK_CACHE_DIR         ?= $(HOME)/.cache/buildroot-sdk
SDK_HOST_CFLAGS       ?= -O2
SDK_BUILDER_ID        ?=
SDK_DIR               := $(abspath $(OUTPUT_DIR))/sdk
SDK_ARCHS             := $(patsubst sdk/%_defconfig,%,$(wildcard sdk/*_defconfig))
BOARDS                := $(patsubst configs/%_defconfig,%,$(wildcard configs/*_defconfig))

ifdef BOARD
ifeq ($(wildcard configs/$(BOARD)_defconfig),)
$(error unknown BOARD=$(BOARD); see `make list`)
endif
SDK_ARCH := $(strip $(if $(filter BR2_x86_64=y,$(file < configs/$(BOARD)_defconfig)),x86_64,\
	$(if $(filter BR2_aarch64=y BR2_TOOLCHAIN_EXTERNAL_CUSTOM_PREFIX="aarch64-%,$(file < configs/$(BOARD)_defconfig)),aarch64)))
ifeq ($(SDK_ARCH),)
$(error configs/$(BOARD)_defconfig must select BR2_x86_64 or BR2_aarch64)
endif
PUU_ARCH := $(if $(filter x86_64,$(SDK_ARCH)),amd64,arm64)
else
SDK_ARCH :=
PUU_ARCH :=
endif

ifneq ($(filter configure build flatpak-update burn,$(MAKECMDGOALS)),)
ifndef BOARD
$(error BOARD is required, e.g.: make build BOARD=puu_amd64)
endif
endif

ifneq ($(filter build,$(MAKECMDGOALS)),)
ifeq ($(origin PUU_COSIGN_KEYS),undefined)
$(error PUU_COSIGN_KEYS is required; set it empty for an unsigned build)
endif
endif

export BOARD BOARD_DIR BUILDROOT_SRC_DIR BUILDROOT_JOBS BUILDROOT_DL_DIR
export BUILDROOT_PATCH_LOCK BUILDROOT_TARBALL BUILDROOT_HASH BUILDROOT_PATCH_STAMP BUILDROOT_PATCH
export BUILDROOT_VERSION CCACHE_DIR SOURCE_DATE_EPOCH
export PUU_VERSION PUU_VARIANT PUU_OVERLAY_DIR
export SDK_CACHE_DIR SDK_HOST_CFLAGS SDK_BUILDER_ID SDK_DIR

.PHONY: default help list download sdk clean-sdk configure build flatpak-update burn clean lint release publish

default: help

help: ## Show this help
	@awk -F ':[^#]*## ?' '/^[a-z_-]+:[^#]*##/{printf "  make %-20s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

list: ## List available defconfigs
	@printf '%s\n' $(BOARDS)

download: $(BUILDROOT_TARBALL) ## Prime the download cache

$(BUILDROOT_TARBALL):
	./scripts/download.sh "$(BUILDROOT_URL)" "$(BUILDROOT_HASH)" "$@"

.PHONY: $(addprefix sdk-,$(SDK_ARCHS))
$(addprefix sdk-,$(SDK_ARCHS)): sdk-%: $(BUILDROOT_TARBALL) sdk/%_defconfig
	@./scripts/buildroot-sdk.sh "$*"

sdk: $(addprefix sdk-,$(SDK_ARCHS)) ## Build and cache SDK toolchains

configure: ## Force <BOARD> configuration
build: ## Incrementally build <BOARD> (FORCE=1 to run again)
configure build: $(BUILDROOT_TARBALL) sdk/$(SDK_ARCH)_defconfig
	@SDK_INSTALL_DIR=$$(./scripts/buildroot-sdk.sh "$(SDK_ARCH)")
	export SDK_INSTALL_DIR
	./scripts/buildroot-board.sh "$@"

flatpak-update: ## Update the pinned Flatpak snapshot for <BOARD>
	PUU_ARCH="$(PUU_ARCH)" BR2_EXTERNAL_PUU_PATH="$(CURDIR)/br2-external" ./scripts/flatpak-update.sh

burn: ## Write <BOARD>.iso to DEVICE
	./scripts/burn.sh "$(BOARD_DIR)/images/$(BOARD).iso" "$(DEVICE)"

clean: ## Remove build artifacts
	rm -rf "$(abspath $(OUTPUT_DIR))"

clean-sdk: ## Remove workspace SDKs, keeping shared archives
	rm -rf "$(SDK_DIR)"

lint: ## Run linters
	./scripts/lint.sh

release: ## Tag a signed release (VERSION=N)
	./scripts/release-tag.sh "$(VERSION)"

publish: ## Publish a GitLab release from a tag
	./scripts/release-publish.sh "$(VERSION)"
