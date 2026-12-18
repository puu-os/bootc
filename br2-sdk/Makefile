# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2024-2026 Jarkko Sakkinen <jarkko@kernel.org>

# Use directly or include from a consumer's Makefile.
SDK_ROOT			:= $(dir $(lastword $(MAKEFILE_LIST)))
SDK_BUILD			:= $(SDK_ROOT)scripts/buildroot-sdk.sh
SDK_ARCHS			:= $(patsubst %_defconfig,%,$(notdir $(wildcard $(SDK_ROOT)configs/*_defconfig)))
OUTPUT_DIR			?= build
SDK_DIR				:= $(abspath $(OUTPUT_DIR))/br2-sdk
SDK_CACHE_DIR			?= $(HOME)/.cache/br2-sdk
SDK_HOST_CFLAGS			?= -O2
SDK_BUILDER_ID			?=
SOURCE_DATE_EPOCH		?= 1735689600

BUILDROOT_JOBS			?= 8
BUILDROOT_VERSION		?= 2026.11
BUILDROOT_HASH			?= 55ca95e9c864403ebd87e346110a68d8c079644e9922cd886872674e4797d616
BUILDROOT_URL			?= https://buildroot.org/downloads/buildroot-$(BUILDROOT_VERSION).tar.xz
BUILDROOT_DL_DIR		:= $(abspath $(SDK_CACHE_DIR))/download/buildroot
BUILDROOT_TARBALL		:= $(BUILDROOT_DL_DIR)/source/$(BUILDROOT_HASH)/buildroot-$(BUILDROOT_VERSION).tar.xz
CCACHE_DIR			:= $(abspath $(SDK_CACHE_DIR))/ccache

export SDK_CACHE_DIR SDK_HOST_CFLAGS SDK_BUILDER_ID SDK_DIR
export BUILDROOT_JOBS BUILDROOT_VERSION BUILDROOT_HASH BUILDROOT_TARBALL
export BUILDROOT_DL_DIR CCACHE_DIR SOURCE_DATE_EPOCH

.PHONY: sdk download clean-sdk $(addprefix sdk-,$(SDK_ARCHS))

sdk: $(addprefix sdk-,$(SDK_ARCHS)) ## Build and cache SDK toolchains

$(addprefix sdk-,$(SDK_ARCHS)): sdk-%: $(BUILDROOT_TARBALL) $(SDK_ROOT)configs/%_defconfig
	@"$(SDK_BUILD)" "$*"

download: $(BUILDROOT_TARBALL) ## Prime the download cache

$(BUILDROOT_TARBALL):
	"$(SDK_ROOT)scripts/download.sh" "$(BUILDROOT_URL)" "$(BUILDROOT_HASH)" "$@"

clean-sdk: ## Remove workspace SDKs, keeping the shared cache
	rm -rf "$(SDK_DIR)"
