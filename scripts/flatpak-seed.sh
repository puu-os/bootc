#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

case "${1:-}" in
  '') : "${DEST_DIR:?DEST_DIR must be set}" ;;
  --key) ;;
  *) echo "usage: $0 [--key]" >&2; exit 1 ;;
esac
[ "$#" -le 1 ] || { echo "usage: $0 [--key]" >&2; exit 1; }

# shellcheck source=scripts/flatpak-snapshot.sh
. "${BASH_SOURCE%/*}/flatpak-snapshot.sh"
flatpak_snapshot_init
if [ "${1:-}" != --key ]; then
  flatpak_snapshot_check_target
fi

if ((${#refs[@]})); then
  flatpak_snapshot_ensure
else
  snapshot_generation_key=${snapshot_input_key}
fi
if [[ -n ${PUU_FLATPAK_KEY:-} && ${snapshot_generation_key} != "${PUU_FLATPAK_KEY}" ]]; then
  echo 'Flatpak snapshot changed during the build; rerun the build' >&2
  exit 1
fi
if [[ ${1:-} == --key ]]; then
  printf '%s\n' "${snapshot_generation_key}"
  exit 0
fi
((${#refs[@]})) || exit 0

mkdir -p "${DEST_DIR}/var/lib"
if [ -e "${DEST_DIR}/var/lib/flatpak" ] || [ -L "${DEST_DIR}/var/lib/flatpak" ]; then
  echo "Flatpak seed destination already exists: ${DEST_DIR}/var/lib/flatpak" >&2
  exit 1
fi
cp -a -- "${snapshot_dir}/flatpak" "${DEST_DIR}/var/lib/flatpak"
