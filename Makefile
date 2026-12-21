# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

SHELL := bash
.ONESHELL:
.SHELLFLAGS := -euo pipefail -c

PUU_VERSION           ?= 1
PUU_VARIANT           ?= gnome

.DEFAULT_GOAL := default
include br2-sdk/Makefile
OVERLAY               ?= overlay
PUU_OVERLAY_DIR       := $(abspath $(OVERLAY))
ifeq ($(wildcard $(PUU_OVERLAY_DIR)/.),)
$(error OVERLAY=$(OVERLAY) is not a directory)
endif
BOARD_DIR             := $(abspath $(OUTPUT_DIR)/$(BOARD))
STAMP_DIR             := $(BOARD_DIR)/stamp
BUILDROOT_PATCH       := $(CURDIR)/buildroot.patch
BUILDROOT_PATCH_KEY   := $(firstword $(shell sha256sum -- "$(BUILDROOT_PATCH)"))
BUILDROOT_SRC_DIR     := $(BOARD_DIR)/src/$(BUILDROOT_HASH)/buildroot-$(BUILDROOT_VERSION)
BUILDROOT_PATCH_LOCK  := $(abspath $(OUTPUT_DIR))/.locks/$(BOARD).patch
BUILDROOT_PATCH_STAMP := $(STAMP_DIR)/$(BUILDROOT_VERSION)/$(BUILDROOT_HASH)/$(BUILDROOT_PATCH_KEY)/patch

override BOARDS       := $(patsubst configs/%_defconfig,%,$(wildcard configs/*_defconfig))

ifdef BOARD
ifneq ($(firstword $(filter $(BOARDS),$(BOARD))),$(BOARD))
$(error unknown BOARD=$(BOARD); see `make list`)
endif
board_config := $(file < configs/$(BOARD)_defconfig)
ifneq ($(filter BR2_x86_64=y,$(board_config)),)
SDK_ARCH := x86_64
else ifneq ($(filter BR2_aarch64=y BR2_TOOLCHAIN_EXTERNAL_CUSTOM_PREFIX="aarch64-%,$(board_config)),)
SDK_ARCH := aarch64
else
SDK_ARCH :=
endif
ifeq ($(SDK_ARCH),)
$(error configs/$(BOARD)_defconfig must select BR2_x86_64 or BR2_aarch64)
endif
PUU_ARCH := $(if $(filter x86_64,$(SDK_ARCH)),x64,arm64)
else
SDK_ARCH :=
PUU_ARCH :=
endif

override board_targets := configure build flatpak-update burn
ifneq ($(filter $(board_targets),$(MAKECMDGOALS)),)
ifndef BOARD
$(error BOARD is required, e.g.: make build BOARD=puu_x64)
endif
endif

ifneq ($(filter configure build,$(MAKECMDGOALS)),)
ifeq ($(BUILDROOT_PATCH_KEY),)
$(error cannot hash $(BUILDROOT_PATCH))
endif
endif

ifneq ($(filter build,$(MAKECMDGOALS)),)
ifeq ($(origin PUU_COSIGN_KEY_CMD),undefined)
$(error PUU_COSIGN_KEY_CMD is required; set it empty for an unsigned build)
endif
# Leave shell expansions in the signing commands for Bash, not Make.
override PUU_COSIGN_KEY_CMD := $(value PUU_COSIGN_KEY_CMD)
override PUU_COSIGN_PASSWORD_CMD := $(value PUU_COSIGN_PASSWORD_CMD)
export PUU_COSIGN_KEY_CMD PUU_COSIGN_PASSWORD_CMD
endif

export BOARD BOARD_DIR BUILDROOT_SRC_DIR
export BUILDROOT_PATCH_LOCK BUILDROOT_PATCH_STAMP BUILDROOT_PATCH
export PUU_VERSION PUU_VARIANT PUU_OVERLAY_DIR

.PHONY: default help list $(board_targets) clean lint release publish

default: help

help: ## Show this help
	@awk -F ':[^#]*## ?' '/^[a-z_-]+:[^#]*##/{printf "  make %-20s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
	@printf '\n'
	@printf '  %-25s %s\n' \
		'BOARD' '$(BOARDS)' \
		'PUU_FLATPAK_PRESEED' '1: seed the live image (default), 0: skip' \
		'PUU_COSIGN_KEY_CMD' 'Signing key command; set empty for unsigned builds' \
		'PUU_COSIGN_PASSWORD_CMD' 'Signing passphrase command' \
		'PUU_TARGET_IMGREF' "$${PUU_TARGET_IMGREF:-quay.io/puu/puu:$${PUU_VARIANT:-gnome}}"

list: ## List available defconfigs
	@printf '%s\n' $(BOARDS)

configure: ## Force <BOARD> configuration
build: ## Incrementally build <BOARD> (FORCE=1 to run again)
configure build: $(BUILDROOT_TARBALL) $(SDK_ROOT)configs/$(SDK_ARCH)_defconfig
	@SDK_INSTALL_DIR=$$(env -u PUU_COSIGN_KEY_CMD -u PUU_COSIGN_PASSWORD_CMD "$(SDK_BUILD)" "$(SDK_ARCH)")
	export SDK_INSTALL_DIR
	./scripts/buildroot-board.sh "$@"

flatpak-update: ## Update the pinned Flatpak snapshot for <BOARD>
	PUU_ARCH="$(PUU_ARCH)" BR2_EXTERNAL_PUU_PATH="$(CURDIR)/br2-external" ./scripts/flatpak-update.sh

burn: ## Write <BOARD>.iso to DEVICE
	./scripts/burn.sh "$(BOARD_DIR)/images/$(BOARD).iso" "$(DEVICE)"

clean: ## Remove build artifacts
	@output="$(abspath $(OUTPUT_DIR))"
	if [[ -d "$$output" ]]; then
		workspace=$$(pwd -P)
		target=$$(cd -- "$$output" && pwd -P)
		if [[ "$$target" == / || "$$workspace/" == "$$target/"* ]]; then
			echo 'Refusing to remove the workspace or a parent directory' >&2
			exit 1
		fi
	fi
	rm -rf -- "$${output:?OUTPUT_DIR is empty}"

lint: ## Run linters
	./scripts/lint.sh

release: ## Tag a signed release (VERSION=N)
	./scripts/release-tag.sh "$(VERSION)"

publish: ## Publish a GitLab release from a tag
	./scripts/release-publish.sh "$(VERSION)"
