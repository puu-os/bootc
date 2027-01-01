#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

if (($# != 1)) || [[ "$1" != configure && "$1" != build && "$1" != flatpak-update ]]; then
  echo "usage: $0 <configure|build|flatpak-update>" >&2
  exit 1
fi
command=$1
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
: "${BOARD:?BOARD is required}"
: "${BOARD_DIR:?BOARD_DIR is required}"
: "${PUU_ARCH:?PUU_ARCH is required}"
export -n PUU_COSIGN_KEY_CMD PUU_COSIGN_PASSWORD_CMD

mkdir -p "$(dirname "${BUILDROOT_PATCH_LOCK}")"
exec 8>"${BUILDROOT_PATCH_LOCK%.patch}.build"
flock 8
external_source=$(realpath -e -- "${BR2_EXTERNAL_PUU_PATH:?}")
board=$(realpath -m -- "${BOARD_DIR}")
if [[ "${external_source}/" == "${board}/"* || "${board}/" == "${external_source}/"* ]]; then
  echo "External source and board directory must not overlap: ${external_source} and ${board}" >&2
  exit 1
fi
export BR2_EXTERNAL_PUU_PATH="${BOARD_DIR}/br2-external"
if [[ -L "${BR2_EXTERNAL_PUU_PATH}" || -e "${BR2_EXTERNAL_PUU_PATH}/.git" ]]; then
  echo "Refusing to overwrite an external checkout or symlink: ${BR2_EXTERNAL_PUU_PATH}" >&2
  exit 1
fi

if [[ "${command}" != flatpak-update ]]; then
  : "${BUILDROOT_SRC_DIR:?BUILDROOT_SRC_DIR is required}"
  : "${SDK_INSTALL_DIR:?SDK_INSTALL_DIR is required}"
  SDK_INSTALL_STAMP="${SDK_INSTALL_DIR}/.archive-sha256"
  SDK_ARCHIVE_SHA256=$(<"${SDK_INSTALL_STAMP}")
  if [[ ! ${SDK_ARCHIVE_SHA256} =~ ^[0-9a-f]{64}$ ]]; then
    echo "Invalid SDK digest in ${SDK_INSTALL_STAMP}" >&2
    exit 1
  fi
  : "${SOURCE_DATE_EPOCH:?SOURCE_DATE_EPOCH is required}"
  [[ "${FORCE:-0}" == 0 || "${FORCE:-0}" == 1 ]] || { echo 'FORCE must be 0 or 1' >&2; exit 1; }
  ./scripts/buildroot-setup.sh "${BUILDROOT_PATCH_LOCK}" "${BUILDROOT_TARBALL}" \
    "${BUILDROOT_HASH}" "${BOARD_DIR}" "${BUILDROOT_SRC_DIR}" \
    "${BUILDROOT_PATCH_STAMP}" "${BUILDROOT_PATCH}"
fi

mkdir -p -- "${BOARD_DIR}"
rsync -a --checksum --delete --exclude=.git "${external_source}/" "${BR2_EXTERNAL_PUU_PATH}/"
if [[ "${command}" == flatpak-update ]]; then
  exec ./scripts/flatpak-update.sh
fi

# Setup can recreate BOARD_DIR; put scratch space in the tree it leaves.
mkdir -p "${BOARD_DIR}/tmp"
export TMPDIR="${BOARD_DIR}/tmp"
state=(python3 "${PWD}/scripts/state.py")
state_dir="${BOARD_DIR}/stamp/orchestration"
mkdir -p "${state_dir}"
make_args=(
  -j"${BUILDROOT_JOBS}" -l"${BUILDROOT_JOBS}" -C "${BUILDROOT_SRC_DIR}"
  O="${BOARD_DIR}" BR2_EXTERNAL="${BR2_EXTERNAL_PUU_PATH}" BR2_CCACHE_DIR="${CCACHE_DIR}"
  BR2_DL_DIR="${BUILDROOT_DL_DIR}" SDK_INSTALL_DIR="${SDK_INSTALL_DIR}"
  SDK_ARCHIVE_SHA256="${SDK_ARCHIVE_SHA256}"
  PUU_VERSION="${PUU_VERSION}" PUU_VARIANT="${PUU_VARIANT}"
  PUU_TARGET_IMGREF="${PUU_TARGET_IMGREF}"
  PUU_LINUX_DIR="${PWD}/linux"
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH}" BR2_CCACHE=y
)

defconfig="${PWD}/configs/${BOARD}_defconfig"
configure_args=(key --path "${defconfig}"
  --path "${BR2_EXTERNAL_PUU_PATH}/Config.in" --path "${BR2_EXTERNAL_PUU_PATH}/external.desc"
  --path "${BUILDROOT_PATCH_STAMP}"
  --path "${SDK_INSTALL_STAMP}" --path scripts/buildroot-board.sh
  --value "source=${BUILDROOT_SRC_DIR}" --value "sdk=${SDK_INSTALL_DIR}"
  --value "board=${BOARD_DIR}" --value "epoch=${SOURCE_DATE_EPOCH}")
shopt -s globstar nullglob
for path in "${BR2_EXTERNAL_PUU_PATH}"/package/**/Config.in; do
  [[ -f "${path}" || -L "${path}" ]] && configure_args+=(--path "${path}")
done
shopt -u globstar nullglob
# A stale key is a cache miss. An I/O or command error must stop the build.
state_matches() {
  local status=0
  "${state[@]}" check "$@" || status=$?
  if ((status > 1)); then
    exit "${status}"
  fi
  return "${status}"
}

configure_key=$("${state[@]}" "${configure_args[@]}")
if [[ "${command}" == configure ]] || ! state_matches "${state_dir}/configure.json" \
    --key "${configure_key}" --path "${BOARD_DIR}/.config"; then
  echo "${BOARD}: applying configuration"
  rm -f "${state_dir}/build.json"
  make "${make_args[@]}" defconfig BR2_DEFCONFIG="${defconfig}"
  make "${make_args[@]}" syncconfig
  "${state[@]}" save "${state_dir}/configure.json" --key "${configure_key}" --path "${BOARD_DIR}/.config"
fi
[[ "${command}" == build ]] || exit 0
export TARGET_DIR="${BOARD_DIR}/target" BINARIES_DIR="${BOARD_DIR}/images"
export HOST_DIR="${BOARD_DIR}/host"
flatpak_key=disabled
if [[ "${PUU_VARIANT}" != core ]]; then
  case "${PUU_FLATPAK_PRESEED:-1}" in
    1) flatpak_key=$(./scripts/flatpak-seed.sh --key) ;;
    0) ;;
    *) echo 'PUU_FLATPAK_PRESEED must be 0 or 1' >&2; exit 1 ;;
  esac
fi

. scripts/cosign.sh

scratch=
trap 'rm -rf -- "${scratch}" "${secrets_dir}"' EXIT
scratch=$(mktemp -d "${state_dir}/inputs.XXXXXX")
packages=(python3 "${PWD}/scripts/package-state.py")
prepare_packages() {
  "${packages[@]}" prepare --root "${PWD}" --board "${BOARD_DIR}" \
    --source "${BUILDROOT_SRC_DIR}" -- "${make_args[@]}"
}

public_keys=
if [[ -n "${secrets_dir}" ]]; then
  # Invalidate stale packages before using Buildroot's Go and vendored Sigstore.
  prepare_packages
  make "${make_args[@]}" host-skopeo
  skopeo_dir=$(make "${make_args[@]}" --no-print-directory -s printvars VARS=HOST_SKOPEO_DIR)
  public_keys="${scratch}/public-keys"
  mkdir "${public_keys}"
  GOPROXY=off GOTOOLCHAIN=local "${BOARD_DIR}/per-package/host-skopeo/host/bin/go" \
    run -C "${skopeo_dir#HOST_SKOPEO_DIR=}" -mod=vendor "${PWD}/scripts/cosign-keys.go" \
    "${secrets_dir}" "${public_keys}"
  rm -- "${secrets_dir}/keys"
fi
signing_identity() {
  if [[ -n "${public_keys}" ]]; then
    (cd "${scratch}" && "${state[@]}" key --path public-keys)
  fi
}
key_identity=$(signing_identity)

# Keep working-tree edits to tracked files, but never copy untracked files.
# Intersect with find's file list so rsync cannot follow a directory symlink
# that replaced a tracked file's parent.
prepare_overlay() {
  local source="${PUU_OVERLAY_DIR:?PUU_OVERLAY_DIR is required}"
  if [[ -L "${source}" ]]; then
    echo 'refusing a symlinked rootfs overlay' >&2
    return 1
  fi
  local -a exclude=()
  if [[ "${PUU_VARIANT}" == core ]]; then
    local -a desktop_paths=(
      etc/pam.d/{gdm-autologin,gdm-launch-environment,gdm-password}
      etc/plymouth
      usr/lib/bootc/kargs.d/{10-puu-plymouth,15-puu-arm64-plymouth}.toml
      usr/lib/dracut/{dracut.conf.d/35-puu-live.conf,modules.d/91puu-live}
      usr/lib/environment.d/10-puu-gtk-renderer.conf
      usr/lib/puu/puu-live-setup
      usr/lib/systemd/system/flatpak-sync.{service,timer}
      usr/lib/systemd/system/{gdm.service.d/10-puu-ordering.conf,puu-gdm-pulse-cookie.service}
      usr/lib/systemd/system/puu-firstboot-homectl.service
      usr/lib/systemd/system/{,multi-user.target.wants/}puu-live-setup.service
      usr/lib/systemd/system/fwupd-refresh.timer.d/10-puu-live.conf
      usr/lib/systemd/user/org.gnome.Shell@user.service.d/10-puu-rt-scheduling.conf
      usr/lib/systemd/user/puu-bootc-notify.{path,service}
      usr/lib/tmpfiles.d/puu-gdm-pulse.conf
      usr/lib/user-tmpfiles.d/puu-{evolution,wireplumber}.conf
      usr/libexec/puu/puu-{ensure-gdm-pulse-cookie,firstboot-homectl,flatpak-sync}
      usr/share/flatpak/remotes.d/flathub.flatpakrepo
      usr/share/mime/packages/image-jxl.xml
      usr/share/plymouth
      usr/share/polkit-1/rules.d/50-puu-{gdm,live-networkmanager}.rules
      usr/share/puu/{flatpaks.list,live}
    )
    local path
    for path in "${desktop_paths[@]}"; do
      exclude+=(":(exclude,literal)${path}")
    done
  fi
  git -C "${source}" ls-files -z --cached --deduplicate -- . "${exclude[@]}" |
    LC_ALL=C sort -z > "${scratch}/tracked"
  (cd "${source}" && find . \( -type f -o -type l \) -printf '%P\0') | LC_ALL=C sort -z > "${scratch}/present"
  rm -rf -- "${scratch}/overlay"
  mkdir "${scratch}/overlay"
  LC_ALL=C comm -z -12 "${scratch}/tracked" "${scratch}/present" |
    rsync -a --from0 --files-from=- "${source}/" "${scratch}/overlay/"
}

kernel_config="linux/${PUU_ARCH}_efi_defconfig"
input_args=(key --exclude .git --exclude __pycache__ --exclude '*.pyc' --exclude dist
  --path Makefile --path "${BR2_EXTERNAL_PUU_PATH}" --path scripts --path buildroot.patch
  --path "${defconfig}" --path "${kernel_config}" --path "${SDK_INSTALL_STAMP}"
  --value "source=${BUILDROOT_SRC_DIR}" --value "sdk=${SDK_INSTALL_DIR}"
  --value "board=${BOARD_DIR}" --value "epoch=${SOURCE_DATE_EPOCH}"
  --value "keys=${key_identity}" --value "flatpaks=${flatpak_key}")
has_overrides=false
if [[ -e "${BOARD_DIR}/local.mk" ]]; then
  has_overrides=true
fi
env_names=$(compgen -e | LC_ALL=C sort)
while IFS= read -r name; do
  [[ "${name}" =~ ^(PUU_|BR2_|[A-Za-z0-9_]+_OVERRIDE_SRCDIR$) ]] || continue
  case "${name}" in
    PUU_COSIGN_*|*PASSWORD*|*TOKEN*|*SECRET*) continue ;;
    *_OVERRIDE_SRCDIR) has_overrides=true ;;
  esac
  if [[ "${PUU_VARIANT}" == core && "${name}" == PUU_FLATPAK_PRESEED ]]; then
    continue
  fi
  input_args+=(--value "${name}=${!name}")
done <<< "${env_names}"
prepare_overlay
overlay_key=$(cd "${scratch}" && "${state[@]}" key --path overlay)
input_key=$("${state[@]}" "${input_args[@]}" --value "overlay=${overlay_key}")
configuration_key=$("${state[@]}" key --path "${BOARD_DIR}/.config")

outputs=(--metadata-path "${BOARD_DIR}/images/image.tar"
  --path "${BOARD_DIR}/images/image.manifest"
  --path "${BOARD_DIR}/images/image-${PUU_VERSION}.tar"
  --path "${BOARD_DIR}/images/image-${PUU_VERSION}.manifest")
if [[ "${PUU_VARIANT}" != core ]]; then
  outputs+=(--metadata-path "${BOARD_DIR}/images/${BOARD}.iso"
    --metadata-path "${BOARD_DIR}/images/rootfs.squashfs"
    --metadata-path "${BOARD_DIR}/images/rootfs-live.squashfs"
    --path "${BOARD_DIR}/images/${BOARD}-${PUU_VERSION}.iso")
fi
if [[ -n "${key_identity}" ]]; then
  outputs+=(--path "${BOARD_DIR}/images/cosign"
    --metadata-path "${BOARD_DIR}/images/image.signed")
fi
unsigned_clean=true
if [[ -z "${key_identity}" ]] && {
  [[ -e "${BOARD_DIR}/images/cosign" || -L "${BOARD_DIR}/images/cosign" ]] ||
  [[ -e "${BOARD_DIR}/images/image.signed" || -L "${BOARD_DIR}/images/image.signed" ]];
}; then
  unsigned_clean=false
fi

build_key_cmd=("${state[@]}" build-key "${BOARD_DIR}" "${input_key}")

exit_if_current() {
  if [[ "${FORCE:-0}" == 1 || "${unsigned_clean}" == false ||
        ! -f "${state_dir}/packages.json" || -e "${state_dir}/packages.pending.json" ]]; then
    return 0
  fi
  build_key=$("${build_key_cmd[@]}")
  if state_matches "${state_dir}/build.json" --key "${build_key}" "${outputs[@]}"; then
    rm -f "${state_dir}/packages.next.json"
    echo "${BOARD}: up to date"
    exit 0
  fi
}

# Source overrides need a fresh package snapshot before checking the build key.
if [[ "${has_overrides}" == false ]]; then
  exit_if_current
fi
if [[ -z "${secrets_dir}" ]]; then
  prepare_packages
fi
if [[ "${has_overrides}" == true ]]; then
  exit_if_current
fi
if [[ "${FORCE:-0}" == 1 ]]; then
  echo "${BOARD}: forced build"
else
  echo "${BOARD}: inputs, package state or outputs changed; running incremental build"
fi
rm -f "${state_dir}/build.json"
"${packages[@]}" assemble --board "${BOARD_DIR}"

linux_version=$(awk -F '"' '/^BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE="/ { print $2; exit }' "${defconfig}")
[[ -n "${linux_version}" ]] || { echo 'missing kernel version in board defconfig' >&2; exit 1; }
linux_dir="${BOARD_DIR}/build/linux-${linux_version}"
linux_changed=false
linux_built=
kernel_key=$("${state[@]}" key --path "${kernel_config}")
if [[ -f "${state_dir}/linux.key" ]]; then
  IFS= read -r previous_kernel < "${state_dir}/linux.key"
  [[ "${kernel_key}" == "${previous_kernel}" ]] || linux_changed=true
fi
if [[ "${linux_changed}" == true || ! -d "${linux_dir}" || ! -f "${linux_dir}/.stamp_configured" || ! -d "${BOARD_DIR}/per-package/linux" || "${kernel_config}" -nt "${linux_dir}/.stamp_configured" ]]; then
  linux_changed=true
  if [[ -d "${linux_dir}" || -d "${BOARD_DIR}/per-package/linux" ]]; then
    make "${make_args[@]}" linux-dirclean
  fi
elif [[ ! -f "${linux_dir}/.stamp_built" ]]; then
  linux_changed=true
else
  linux_built="${linux_dir}/.stamp_built"
fi
modules_changed=${linux_changed}
nvidia_count=0
for package in linux-tools nvidia-driver; do
  if [[ "${package}" == linux-tools ]]; then
    package_dir="${BOARD_DIR}/build/linux-tools"
  elif [[ -d "${BOARD_DIR}/build" ]]; then
    package_dir=$(find "${BOARD_DIR}/build" -mindepth 1 -maxdepth 1 -type d -name 'nvidia-driver-[0-9]*' -print -quit)
    nvidia_count=$(find "${BOARD_DIR}/build" -mindepth 1 -maxdepth 1 -type d -name 'nvidia-driver-[0-9]*' -printf x | wc -c)
  else
    package_dir=
  fi
  package_cache="${BOARD_DIR}/per-package/${package}"
  if [[ ( -d "${package_dir}" || -d "${package_cache}" ) && ( "${linux_changed}" == true || ! -d "${package_cache}" || "${linux_built}" -nt "${package_dir}/.stamp_configured" || ( "${package}" == nvidia-driver && "${nvidia_count}" -gt 1 ) ) ]]; then
    make "${make_args[@]}" "${package}-dirclean"
    modules_changed=true
  fi
done
if [[ "${modules_changed}" == true ]]; then
  rm -rf -- "${BOARD_DIR}/target/usr/lib/modules"
fi

PUU_PUBLIC_KEYS="${public_keys}" make "${make_args[@]}" BR2_ROOTFS_OVERLAY="${scratch}/overlay"
if [[ "${PUU_VARIANT}" != core ]]; then
  PUU_OVERLAY_DIR="${scratch}/overlay" PUU_FLATPAK_KEY="${flatpak_key}" \
    ./scripts/image-live-rootfs.sh
fi
./scripts/image-sign.sh "${secrets_dir}" "${public_keys}"
if [[ -n "${secrets_dir}" ]]; then
  rm -- "${secrets_dir}/passphrase" "${secrets_dir}"/key-*.private
fi
if [[ "${PUU_VARIANT}" != core ]]; then
  ./scripts/image-live-iso.sh
fi

current_key_identity=$(signing_identity)
current_flatpak_key=disabled
if [[ "${flatpak_key}" != disabled ]]; then
  current_flatpak_key=$(./scripts/flatpak-seed.sh --key)
fi
prepare_overlay
current_overlay_key=$(cd "${scratch}" && "${state[@]}" key --path overlay)
current_input_key=$("${state[@]}" "${input_args[@]}" --value "overlay=${current_overlay_key}")
current_configuration_key=$("${state[@]}" key --path "${BOARD_DIR}/.config")
if [[ "${flatpak_key}" != "${current_flatpak_key}" || "${key_identity}" != "${current_key_identity}" || \
    "${input_key}" != "${current_input_key}" || "${configuration_key}" != "${current_configuration_key}" ]]; then
  echo "${BOARD}: inputs changed during the build; not recording an up-to-date result" >&2
  [[ "${flatpak_key}" == "${current_flatpak_key}" ]] || echo "  flatpak key changed: ${flatpak_key} -> ${current_flatpak_key}" >&2
  [[ "${key_identity}" == "${current_key_identity}" ]] || echo "  signing key changed: ${key_identity} -> ${current_key_identity}" >&2
  [[ "${input_key}" == "${current_input_key}" ]] || echo "  input key changed: ${input_key} -> ${current_input_key}" >&2
  [[ "${configuration_key}" == "${current_configuration_key}" ]] || echo "  configuration key changed: ${configuration_key} -> ${current_configuration_key}" >&2
  exit 1
fi
"${packages[@]}" commit --root "${PWD}" --board "${BOARD_DIR}" \
  --source "${BUILDROOT_SRC_DIR}" -- "${make_args[@]}"
build_key=$("${build_key_cmd[@]}")
"${state[@]}" save "${state_dir}/configure.json" --key "${configure_key}" --path "${BOARD_DIR}/.config"
printf '%s\n' "${kernel_key}" > "${state_dir}/linux.key.tmp"
mv "${state_dir}/linux.key.tmp" "${state_dir}/linux.key"
"${state[@]}" save "${state_dir}/build.json" --key "${build_key}" "${outputs[@]}"
