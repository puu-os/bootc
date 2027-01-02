#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

: "${PUU_INSTALL_APPIMAGE:?Set PUU_INSTALL_APPIMAGE to the standalone installer}"
: "${BOARD_DIR:?}" "${PUU_ARCH:?}"
output=$(dirname -- "${BOARD_DIR}")
export GNOME_DIR="${output}/puu-gnome-${PUU_ARCH}"
export BR2_EXTERNAL_PUU_PATH="${BOARD_DIR}/br2-external"
export HOST_DIR="${BOARD_DIR}/host" BINARIES_DIR="${BOARD_DIR}/images"
export TARGET_DIR="${BOARD_DIR}/target"

# Keep both completed board builds stable through ISO publication.
mkdir -p "${output}/.locks"
exec 8>"${output}/.locks/${BOARD:?}.build"
exec 9>"${output}/.locks/puu-gnome-${PUU_ARCH}.build"
flock 8
flock -s 9
for dir in "${BOARD_DIR}" "${GNOME_DIR}"; do
  if [[ ! -s ${dir}/stamp/orchestration/build.json ||
        ! -s ${dir}/images/image.tar || ! -s ${dir}/images/image.manifest ||
        -e ${dir}/target/usr/bin/puu-install ]]; then
    echo "Build BOARD=${dir##*/} without an embedded installer before making live media" >&2
    exit 1
  fi
done
if [[ -d ${BINARIES_DIR}/cosign || -d ${GNOME_DIR}/images/cosign ]]; then
  diff -r "${BINARIES_DIR}/cosign" "${GNOME_DIR}/images/cosign" || {
    echo 'Both editions must use the same signing keys' >&2
    exit 1
  }
fi

TARGET_DIR="${GNOME_DIR}/target" BOARD="puu-gnome-${PUU_ARCH}" ./scripts/image-live-rootfs.sh
./scripts/image-live-iso.sh
