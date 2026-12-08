# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

PRISM_TERNARY_VERSION = e5ed2454a6b06a857a2146ba8cc60b7814c54bdf
PRISM_TERNARY_SITE = $(call github,fraserprice,bonsai-vllm,$(PRISM_TERNARY_VERSION))
PRISM_TERNARY_LICENSE = Apache-2.0
PRISM_TERNARY_LICENSE_FILES = LICENSE NOTICE
PRISM_TERNARY_SETUP_TYPE = hatch

# The vLLM container installs the wheel from the host runtime directory.
define PRISM_TERNARY_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0644 $(@D)/dist/prism_ternary-0.1.0-py3-none-any.whl \
		$(TARGET_DIR)/usr/share/puu/vllm/runtime/prism_ternary-0.1.0-py3-none-any.whl
endef

$(eval $(python-package))
