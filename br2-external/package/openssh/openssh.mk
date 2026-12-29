# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

ifeq ($(BR2_PACKAGE_OPENSSH)$(BR2_PACKAGE_LIBFIDO2),yy)
OPENSSH_DEPENDENCIES += libfido2
OPENSSH_CONF_OPTS += --with-security-key-builtin

# Buildroot registers OpenSSH's dependency rules before loading this addon.
$(OPENSSH_TARGET_CONFIGURE): | libfido2
openssh-depends: libfido2
openssh-show-build-order: libfido2-show-build-order
LIBFIDO2_RDEPENDENCIES += openssh

ifneq ($(filter y,$(BR2_PACKAGE_OPENSSH_CLIENT) $(BR2_PACKAGE_OPENSSH_KEY_UTILS)),)
define OPENSSH_INSTALL_SK_HELPER
	$(INSTALL) -D -m 0755 $(@D)/ssh-sk-helper $(TARGET_DIR)/usr/libexec/ssh-sk-helper
endef
OPENSSH_POST_INSTALL_TARGET_HOOKS += OPENSSH_INSTALL_SK_HELPER
endif
endif
