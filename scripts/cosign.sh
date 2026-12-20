#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

: "${PUU_COSIGN_KEY_CMD?Set PUU_COSIGN_KEY_CMD (empty for unsigned builds)}"
export -n PUU_COSIGN_KEY_CMD PUU_COSIGN_PASSWORD_CMD
secrets_dir=
if [[ -n "${PUU_COSIGN_KEY_CMD}" ]]; then
  tmp=/dev/shm
  [[ ${OSTYPE} != darwin* ]] || tmp=${TMPDIR:-/tmp}
  secrets_dir=$(mktemp -d "${tmp}/puu-signing.XXXXXX")
  trap 'rm -rf -- "${secrets_dir}"' EXIT
  trap 'exit 1' HUP INT TERM
  (
    umask 077
    bash -euo pipefail -c "${PUU_COSIGN_KEY_CMD}" > "${secrets_dir}/keys"
    if [[ ! -s "${secrets_dir}/keys" ]]; then
      echo 'PUU_COSIGN_KEY_CMD returned no keys' >&2
      exit 1
    fi
    if [[ -n "${PUU_COSIGN_PASSWORD_CMD:-}" ]]; then
      bash -euo pipefail -c "${PUU_COSIGN_PASSWORD_CMD}" > "${secrets_dir}/passphrase"
    else
      : > "${secrets_dir}/passphrase"
    fi
  )
fi
