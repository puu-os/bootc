#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
. scripts/cosign.sh

CONTAINER=${CONTAINER:-docker}
CONTAINER_CPUS=${CONTAINER_CPUS:-8}
CONTAINER_MEMORY=${CONTAINER_MEMORY:-16G}
container_kind=$(basename -- "${CONTAINER}")

build_args=(--tag puu-builder:latest)
if [ "${container_kind}" = container ]; then
  "${CONTAINER}" system status >/dev/null 2>&1 || "${CONTAINER}" system start
  build_args=(
    --cpus "${CONTAINER_CPUS}"
    --memory "${CONTAINER_MEMORY}"
    "${build_args[@]}"
  )
fi

for volume in puu-build puu-cache; do
  "${CONTAINER}" volume inspect "${volume}" >/dev/null 2>&1 ||
    "${CONTAINER}" volume create "${volume}" >/dev/null
done

sdk_cache=${SDK_CACHE_DIR:-${HOME}/.cache/br2-sdk}
mkdir -p -- "${sdk_cache}"
sdk_cache=$(realpath -- "${sdk_cache}")
run_args=(--env OUTPUT_DIR=/build --env SDK_CACHE_DIR=/br2-sdk-cache
  --mount "type=bind,src=${sdk_cache},dst=/br2-sdk-cache")
for var in $(compgen -v PUU_); do
  [[ ${var} != PUU_COSIGN_* ]] || continue
  run_args+=(--env "${var}")
done
for var in SDK_BUILDER_ID SDK_HOST_CFLAGS SOURCE_DATE_EPOCH; do
  if [[ -v "$var" ]]; then
    run_args+=(--env "$var")
  fi
done
if [[ -n "${secrets_dir}" ]]; then
  # Bind individual files so the detached build retains them after cleanup.
  run_args+=(--volume "${secrets_dir}/keys:/run/puu-signing/keys:ro"
    --volume "${secrets_dir}/passphrase:/run/puu-signing/passphrase:ro"
    --env 'PUU_COSIGN_KEY_CMD=cat /run/puu-signing/keys'
    --env 'PUU_COSIGN_PASSWORD_CMD=cat /run/puu-signing/passphrase')
else
  run_args+=(--env PUU_COSIGN_KEY_CMD=)
fi

"${CONTAINER}" build "${build_args[@]}" .

"${CONTAINER}" run \
  -d \
  --init \
  --cpus "${CONTAINER_CPUS}" \
  --memory "${CONTAINER_MEMORY}" \
  "${run_args[@]}" \
  --volume "${PWD}:/workspace" \
  --volume puu-build:/build \
  --volume puu-cache:/cache \
  puu-builder:latest
