# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

PUU_INSTALL_VERSION = 1.4.1
PUU_INSTALL_SITE = $(call github,puu-os,install,$(PUU_INSTALL_VERSION))
PUU_INSTALL_LICENSE = GPL-2.0-or-later
PUU_INSTALL_LICENSE_FILES = LICENSE
PUU_INSTALL_DEPENDENCIES = host-pkgconf openssl
PUU_INSTALL_CARGO_ENV = OPENSSL_NO_VENDOR=1

$(eval $(cargo-package))
