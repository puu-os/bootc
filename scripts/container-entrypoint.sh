#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

: "${BOARD:?BOARD is required}"
readonly workspace=/workspace
readonly artifacts_dir="/artifacts/${BOARD}"
readonly output_dir=/build

if ((EUID == 0)); then
  workspace_uid=$(stat -c %u "${workspace}")
  workspace_gid=$(stat -c %g "${workspace}")

  install -d -m 0755 -o "${workspace_uid}" -g "${workspace_gid}" \
    "${HOME}" "${output_dir}"

  if ((workspace_uid != 0)); then
    if ! getent group "${workspace_gid}" >/dev/null; then
      groupadd --gid "${workspace_gid}" puu-builder
    fi
    if ! getent passwd "${workspace_uid}" >/dev/null; then
      useradd \
        --uid "${workspace_uid}" \
        --gid "${workspace_gid}" \
        --home-dir "${HOME}" \
        --no-create-home \
        --no-log-init \
        --shell /bin/bash \
        puu-builder
    fi
    exec gosu "${workspace_uid}:${workspace_gid}" "$0" "$@"
  fi
fi

cd "${workspace}"
export PUU_COSIGN_KEY_CMD='' PUU_COSIGN_PASSWORD_CMD=''
if [[ -d /run/puu-signing ]]; then
  export PUU_COSIGN_KEY_CMD='cat /run/puu-signing/keys'
  export PUU_COSIGN_PASSWORD_CMD='cat /run/puu-signing/passphrase'
fi

goal=${1:-build}
make "${goal}" BOARD="${BOARD}" OUTPUT_DIR="${output_dir}"

board_dir="${output_dir}/${BOARD}"
install -d "${artifacts_dir}"
if [[ ${goal} == live ]]; then
  install -d "${artifacts_dir}/images"
  rsync --archive "${board_dir}/images/puu-live-${BOARD##*-}"{,"-${PUU_VERSION}"}.iso \
    "${artifacts_dir}/images/"
  exit 0
fi
rsync --archive --delete --exclude='*.iso' --exclude='rootfs-live.squashfs' \
  --filter='risk /images/cosign/***' \
  --filter='risk /images/image.signed/***' --filter='risk /images/cosign.pub' \
  --filter='protect *' \
  "${board_dir}/.config" "${board_dir}/images" "${artifacts_dir}/"
