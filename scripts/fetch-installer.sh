#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2027

set -euo pipefail

version=${PUU_INSTALL_VERSION:?}
name="puu-install-${version}-linux-${PUU_ARCH:?}.AppImage"
case "$name" in
  puu-install-1.4.3-linux-x64.AppImage)
    digest=bc89c6512b6e5d278f77a003d274da200c0af59fcf9cf01e3519b42417973ea9 ;;
  puu-install-1.4.3-linux-arm64.AppImage)
    digest=e7154850649744254a819d8abe6410e4bcceb4b2be55d7014bfcb1e760a8367e ;;
  *) echo "No pinned SHA-256 for $name" >&2; exit 1 ;;
esac

cd "${BOARD_DIR:?}"
if [[ ! -f $name ]]; then
  tmp=$(mktemp "$name.XXXXXX")
  trap 'rm -f -- "$tmp"' EXIT
  curl --proto '=https' --fail --silent --show-error --location --retry 3 \
    -o "$tmp" "https://github.com/puu-os/install/releases/download/$version/$name"
  printf '%s  %s\n' "$digest" "$tmp" | sha256sum -c - >&2
  mv -f -- "$tmp" "$name"
else
  printf '%s  %s\n' "$digest" "$name" | sha256sum -c - >&2
fi
printf '%s/%s\n' "$PWD" "$name"
