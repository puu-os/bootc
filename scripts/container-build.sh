#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
backend=${1:?expected container backend}
: "${BOARD:?BOARD is required}"
goal=${2:-build}
if [[ ${goal} == build ]]; then
  : "${PUU_COSIGN_KEY_CMD?Set PUU_COSIGN_KEY_CMD (empty for unsigned builds)}"
fi
export -n PUU_COSIGN_KEY_CMD PUU_COSIGN_PASSWORD_CMD

workspace=${PWD}
resolved_overlay=$(realpath -- "${PUU_OVERLAY_DIR}")
if [[ "${PUU_OVERLAY_DIR}/" != "${workspace}/"* || "${resolved_overlay}/" != "${workspace}/"* ]]; then
  printf 'error: container builds require OVERLAY inside the workspace: %s\n' "${PUU_OVERLAY_DIR}" >&2
  exit 1
fi
relative_overlay=${PUU_OVERLAY_DIR#"${workspace}"}
relative_overlay=${relative_overlay#/}

sdk_cache=${SDK_CACHE_DIR:-${HOME}/.cache/br2-sdk}
mkdir -p -- "${sdk_cache}" "${OUTPUT_DIR:?OUTPUT_DIR is empty}"
sdk_cache=$(realpath -- "${sdk_cache}")
artifacts_dir=$(realpath -- "${OUTPUT_DIR}")

run_args=(
  --env "BOARD=${BOARD}"
  --env "OVERLAY=${relative_overlay:-.}"
  --env SDK_CACHE_DIR=/br2-sdk-cache
  --mount "type=bind,source=${sdk_cache},target=/br2-sdk-cache"
  --mount "type=bind,source=${artifacts_dir},target=/artifacts"
  --mount "type=bind,source=${workspace},target=/workspace"
)
if [[ ${goal} == live ]]; then
  installer=$(realpath -- "${PUU_INSTALL_APPIMAGE:?Set PUU_INSTALL_APPIMAGE to the standalone installer}")
  [[ -f ${installer} ]] || { echo "Missing AppImage: ${installer}" >&2; exit 1; }
  run_args+=(--env PUU_INSTALL_APPIMAGE=/installer.AppImage
    --mount "type=bind,source=${installer},target=/installer.AppImage,readonly")
else
  run_args+=(--env PUU_EXTERNAL_PATH=/ --env PUU_EXTERNAL_COMMIT_ID=
    --mount "type=bind,source=${BR2_EXTERNAL_PUU_PATH:?},target=/br2-external,readonly")
fi
for var in FORCE PUU_VERSION PUU_TARGET_IMGREF PUU_FLATPAK_PRESEED \
    SDK_BUILDER_ID SDK_HOST_CFLAGS SOURCE_DATE_EPOCH BUILDROOT_JOBS \
    BUILDROOT_VERSION BUILDROOT_HASH BUILDROOT_URL; do
  if [[ ${!var+x} ]]; then
    run_args+=(--env "${var}=${!var}")
  fi
done

limits=(
  --cpus "${CONTAINER_CPUS:-8}"
  --memory "${CONTAINER_MEMORY:-16G}"
)

builder_image=docker.io/library/puu-builder:latest
build_args=(--tag "${builder_image}")
if [[ "${backend}" == container ]]; then
  "${backend}" system status >/dev/null 2>&1 || "${backend}" system start
  build_args+=("${limits[@]}")
fi

for volume in puu-build puu-cache; do
  "${backend}" volume inspect "${volume}" >/dev/null 2>&1 ||
    "${backend}" volume create "${volume}" >/dev/null
done

"${backend}" build "${build_args[@]}" .
if [[ ${goal} == build ]]; then
  . scripts/cosign.sh
  if [[ -n "${secrets_dir}" ]]; then
    run_args+=(--mount "type=bind,source=${secrets_dir},target=/run/puu-signing,readonly")
  fi
fi

"${backend}" run \
  --rm \
  --init \
  "${limits[@]}" \
  "${run_args[@]}" \
  --volume puu-build:/build \
  --volume puu-cache:/cache \
  "${builder_image}" /usr/local/bin/container-entrypoint "${goal}"
