# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

TPM2_LIBRARY_VERSION = 1.10.3
TPM2_LIBRARY_SITE = $(call github,puavo-org,tpm2-library,$(TPM2_LIBRARY_VERSION))
TPM2_LIBRARY_LICENSE = GPL-2.0-or-later
TPM2_LIBRARY_LICENSE_FILES = packages/tpm2sh/LICENSE packages/tpm2cd/LICENSE
TPM2_LIBRARY_DEPENDENCIES = host-clang host-pkgconf libcurl openssl
TPM2_LIBRARY_CARGO_BUILD_OPTS = --package tpm2sh --package tpm2cd
TPM2_LIBRARY_CARGO_ENV = \
	LIBCLANG_PATH="$(HOST_DIR)/lib" \
	BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(STAGING_DIR)"

define TPM2_LIBRARY_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 -t $(TARGET_DIR)/usr/bin \
		$(@D)/target/$(RUSTC_TARGET_NAME)/$(if $(BR2_ENABLE_DEBUG),debug,release)/tpm2sh \
		$(@D)/target/$(RUSTC_TARGET_NAME)/$(if $(BR2_ENABLE_DEBUG),debug,release)/tpm2cd
endef

$(eval $(cargo-package))
