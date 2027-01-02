# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

SHELL := bash
.ONESHELL:
.SHELLFLAGS := -euo pipefail -c

PUU_VERSION           ?= 1
PUU_INSTALL_VERSION   ?= 1.4.3

.DEFAULT_GOAL := default

override native_build_targets := configure build
ifneq ($(and $(filter build live,$(MAKECMDGOALS)),$(PUU_CONTAINER)),)
ifneq ($(PUU_CONTAINER),docker)
ifneq ($(PUU_CONTAINER),container)
$(error invalid PUU_CONTAINER; expected empty, docker or container)
endif
endif
override native_build_targets := configure
endif

include br2-sdk/Makefile
PUU_EXTERNAL_PATH      ?= ../
PUU_EXTERNAL_COMMIT_ID ?= 9a24deaaf370af489536c5b129269ed441736c2f
OVERLAY               ?= overlay
PUU_OVERLAY_DIR       := $(abspath $(OVERLAY))
ifeq ($(and $(PUU_OVERLAY_DIR),$(wildcard $(PUU_OVERLAY_DIR)/.)),)
$(error OVERLAY=$(OVERLAY) is not a directory)
endif
BOARD_DIR             := $(abspath $(OUTPUT_DIR)/$(BOARD))
STAMP_DIR             := $(BOARD_DIR)/stamp
BUILDROOT_PATCH       := $(CURDIR)/buildroot.patch
BUILDROOT_SRC_DIR     := $(BOARD_DIR)/src/$(BUILDROOT_HASH)/buildroot-$(BUILDROOT_VERSION)
BUILDROOT_PATCH_LOCK  := $(abspath $(OUTPUT_DIR))/.locks/$(BOARD).patch

override BOARDS       := $(patsubst configs/%_defconfig,%,$(wildcard configs/*_defconfig))

ifdef BOARD
ifneq ($(firstword $(filter $(BOARDS),$(BOARD))),$(BOARD))
$(error unknown BOARD=$(BOARD); see `make list`)
endif
override board_config := $(file < configs/$(BOARD)_defconfig)
ifneq ($(filter BR2_x86_64=y,$(board_config)),)
override SDK_ARCH := x86_64
override PUU_ARCH := x64
else ifneq ($(filter BR2_aarch64=y BR2_TOOLCHAIN_EXTERNAL_CUSTOM_PREFIX="aarch64-%,$(board_config)),)
override SDK_ARCH := aarch64
override PUU_ARCH := arm64
else
$(error configs/$(BOARD)_defconfig must select BR2_x86_64 or BR2_aarch64)
endif
override PUU_VARIANT := $(patsubst BR2_PUU_VARIANT="%",%,$(filter BR2_PUU_VARIANT="%",$(board_config)))
override board_imgref := $(patsubst BR2_PUU_TARGET_IMGREF="%",%,$(filter BR2_PUU_TARGET_IMGREF="%",$(board_config)))
ifeq ($(PUU_VARIANT),)
$(error configs/$(BOARD)_defconfig must set BR2_PUU_VARIANT)
endif
ifeq ($(board_imgref),)
$(error configs/$(BOARD)_defconfig must set BR2_PUU_TARGET_IMGREF)
endif
override PUU_TARGET_IMGREF := $(or $(strip $(PUU_TARGET_IMGREF)),$(board_imgref))
else
SDK_ARCH :=
PUU_ARCH :=
override PUU_VARIANT :=
endif

override board_targets := configure build live flatpak-update burn
override external_targets := configure build flatpak-update lint
ifneq ($(filter $(board_targets),$(MAKECMDGOALS)),)
ifndef BOARD
$(error BOARD is required, e.g.: make build BOARD=puu-gnome-x64)
endif
endif

ifeq ($(PUU_VARIANT),core)
ifneq ($(filter flatpak-update,$(MAKECMDGOALS)),)
$(error flatpak-update is not supported for BOARD=$(BOARD); Core does not include Flatpak)
endif
else
ifneq ($(filter live burn,$(MAKECMDGOALS)),)
$(error live and burn require a Core board, e.g. BOARD=puu-core-x64)
endif
endif

ifneq ($(filter $(native_build_targets),$(MAKECMDGOALS)),)
BUILDROOT_PATCH_KEY   := $(firstword $(shell sha256sum -- "$(BUILDROOT_PATCH)"))
ifeq ($(BUILDROOT_PATCH_KEY),)
$(error cannot hash $(BUILDROOT_PATCH))
endif
BUILDROOT_PATCH_STAMP := $(STAMP_DIR)/$(BUILDROOT_VERSION)/$(BUILDROOT_HASH)/$(BUILDROOT_PATCH_KEY)/patch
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
export PUU_VERSION PUU_VARIANT PUU_OVERLAY_DIR PUU_TARGET_IMGREF

.PHONY: default help list $(board_targets) clean lint release publish

default: help

help: ## Show this help
	@awk -F ':[^#]*## ?' '\
		ENVIRON["PUU_VARIANT"] == "core" && $$1 == "flatpak-update" { next } \
		ENVIRON["PUU_VARIANT"] == "gnome" && ($$1 == "live" || $$1 == "burn") { next } \
		/^[a-z_-]+:[^#]*##/ { printf "  make %-20s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@printf '\n'
	@printf '  %-25s %s\n' \
		'BOARD' '$(BOARDS)' \
		'PUU_EXTERNAL_PATH' 'Parent directory of br2-external (default: ../)' \
		'PUU_EXTERNAL_COMMIT_ID' 'Full local commit ID; set empty to use the working tree' \
		'PUU_CONTAINER' 'empty: native (default), docker: Docker, container: Apple container'
ifneq ($(PUU_VARIANT),gnome)
	@printf '  %-25s %s\n' 'PUU_INSTALL_VERSION' 'Installer release for the live ISO (default: 1.4.3)'
	@printf '  %-25s %s\n' 'PUU_FLATPAK_PRESEED' '1: seed the live image (default), 0: skip'
endif
	@printf '  %-25s %s\n' \
		'PUU_COSIGN_KEY_CMD' 'Signing key command; set empty for unsigned builds' \
		'PUU_COSIGN_PASSWORD_CMD' 'Signing passphrase command' \
		'PUU_TARGET_IMGREF' "$${PUU_TARGET_IMGREF:-Update image reference; default from BOARD}"

list: ## List available defconfigs
	@printf '%s\n' $(BOARDS)

ifneq ($(filter $(external_targets),$(MAKECMDGOALS)),)
override external_source := $(shell CDPATH= cd -- '$(subst ','"'"',$(PUU_EXTERNAL_PATH))/br2-external' && pwd -P)
ifeq ($(and $(PUU_EXTERNAL_PATH),$(external_source)),)
$(error PUU_EXTERNAL_PATH=$(PUU_EXTERNAL_PATH) must contain br2-external)
endif
override external_source_arg := '$(subst ','"'"',$(external_source))'
ifneq ($(PUU_EXTERNAL_COMMIT_ID),)
override external_commit := $(shell GIT_ALLOW_PROTOCOL=file GIT_NO_LAZY_FETCH=1 \
	git --git-dir=$(external_source_arg)/.git rev-parse --verify --quiet \
	--end-of-options '$(subst ','"'"',$(PUU_EXTERNAL_COMMIT_ID))^{commit}')
ifneq ($(external_commit),$(PUU_EXTERNAL_COMMIT_ID))
$(error PUU_EXTERNAL_COMMIT_ID must be a full commit ID available in $(external_source))
endif
override BR2_EXTERNAL_PUU_PATH := $(abspath $(OUTPUT_DIR))/br2-external/$(external_commit)
$(external_targets): | $(BR2_EXTERNAL_PUU_PATH)
.PHONY: $(BR2_EXTERNAL_PUU_PATH)
$(BR2_EXTERNAL_PUU_PATH):
	@env -u PUU_COSIGN_KEY_CMD -u PUU_COSIGN_PASSWORD_CMD \
		./scripts/checkout-external.sh "$@" "$(external_commit)" $(external_source_arg)
else
override BR2_EXTERNAL_PUU_PATH := $(external_source)
ifneq ($(shell cd $(external_source_arg) && \
	test -f external.desc && test -f Config.in && test -f external.mk && \
	sed -nE 's/^name: +//p' external.desc),PUU)
$(error $(external_source) must contain Config.in, external.mk and 'name: PUU' in external.desc)
endif
endif
endif
export BR2_EXTERNAL_PUU_PATH
unexport PUU_EXTERNAL_PATH PUU_EXTERNAL_COMMIT_ID
configure: ## Force <BOARD> configuration
build: ## Incrementally build <BOARD> (FORCE=1 to run again)
live: ## Assemble the Core live ISO from both built editions
export PUU_INSTALL_VERSION PUU_ARCH
$(native_build_targets): $(BUILDROOT_TARBALL) $(SDK_ROOT)configs/$(SDK_ARCH)_defconfig
	@SDK_INSTALL_DIR=$$(env -u PUU_COSIGN_KEY_CMD -u PUU_COSIGN_PASSWORD_CMD "$(SDK_BUILD)" "$(SDK_ARCH)")
	export SDK_INSTALL_DIR
	./scripts/buildroot-board.sh "$@"

ifeq ($(native_build_targets),configure)
export OUTPUT_DIR
build live:
	@./scripts/container-build.sh "$(PUU_CONTAINER)" "$@"
else
live:
	@./scripts/image-live.sh
endif

flatpak-update: ## Update the pinned Flatpak snapshot for <BOARD>
	./scripts/buildroot-board.sh "$@"

burn: ## Write the Core live ISO to DEVICE
	./scripts/burn.sh "$(BOARD_DIR)/images/puu-live-$(PUU_ARCH).iso" "$(DEVICE)"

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
