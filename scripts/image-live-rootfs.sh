#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

: "${TARGET_DIR:?TARGET_DIR must be set by Buildroot}"
: "${BINARIES_DIR:?BINARIES_DIR must be set by Buildroot}"
: "${HOST_DIR:?HOST_DIR must be set by Buildroot}"
: "${BR2_EXTERNAL_PUU_PATH:?BR2_EXTERNAL_PUU_PATH must be set by Buildroot}"
: "${PUU_ARCH:?PUU_ARCH must be set (x64 or arm64)}"
: "${SOURCE_DATE_EPOCH:?SOURCE_DATE_EPOCH must be set by Buildroot}"
export SOURCE_DATE_EPOCH TZ=UTC
export PATH="${HOST_DIR}/bin:${HOST_DIR}/sbin:${PATH}"

script_dir="${BASH_SOURCE%/*}"
image_lib="${BR2_EXTERNAL_PUU_PATH}/board/puu/image-lib.sh"
# shellcheck source=board/puu/image-lib.sh
. "${image_lib}"
init_puu_arch "${PUU_ARCH}"
state_helper="${script_dir}/state.py"
state="${BINARIES_DIR}/.image-live-rootfs.state"
rootfs="${BINARIES_DIR}/rootfs.squashfs"
output="${BINARIES_DIR}/rootfs-live.squashfs"
overlay=${PUU_OVERLAY_DIR:?}
machine_src="${overlay}/usr/share/puu/live/machine.yaml"
setup=usr/lib/puu/puu-live-setup
unit=usr/lib/systemd/system/puu-live-setup.service
config=$(python3 -B "${script_dir}/image-live-config.py" "${PUU_OCI_ARCH}" "${PUU_VERSION:?}" \
  "${PUU_INSTALL_APPIMAGE:?}" "${machine_src}" "${BINARIES_DIR}" "${GNOME_DIR:?}/images")

flatpak_key=""
case "${PUU_FLATPAK_PRESEED:-1}" in
  1) flatpak_key=$("${script_dir}/flatpak-seed.sh" --key) ;;
  0) ;;
  *) echo "PUU_FLATPAK_PRESEED must be 0 or 1" >&2; exit 1 ;;
esac

inputs=(--value "arch=${PUU_ARCH}" --value "epoch=${SOURCE_DATE_EPOCH}"
  --value "config=${config}" --value "preseed=${PUU_FLATPAK_PRESEED:-1}"
  --value "flatpak_snapshot=${flatpak_key}")
for path in "${BASH_SOURCE[0]}" "${image_lib}" "${state_helper}" \
  "${rootfs}" "${machine_src}" "${script_dir}/image-live-config.py" "${PUU_INSTALL_APPIMAGE}" \
  "${overlay}/${setup}" "${overlay}/${unit}" "${HOST_DIR}/bin/fakeroot" "${HOST_DIR}/bin/faked" \
  "${HOST_DIR}/bin/unsquashfs" "${HOST_DIR}/bin/mksquashfs"; do
  resolved=$(realpath -e "${path}")
  inputs+=(--path "${path}")
  [ "${path}" = "${resolved}" ] || inputs+=(--path "${resolved}")
done
if [ "${PUU_FLATPAK_PRESEED:-1}" = 1 ]; then
  inputs+=(--path "${script_dir}/flatpak-seed.sh" --path "${script_dir}/flatpak-snapshot.sh")
  for path in "${TARGET_DIR}/usr/share/puu/flatpaks.list" "${TARGET_DIR}/etc/flatpak" \
    "${TARGET_DIR}/usr/share/flatpak/remotes.d"; do
    if [ -e "${path}" ] || [ -L "${path}" ]; then
      inputs+=(--path "${path}")
    else
      inputs+=(--value "missing=${path}")
    fi
  done
fi
key=$(python3 "${state_helper}" key "${inputs[@]}")
if python3 "${state_helper}" check "${state}" --key "${key}" --metadata-path "${output}"; then
  echo "live rootfs is up to date"
  exit 0
else
  status=$?
  [ "${status}" = 1 ] || exit "${status}"
fi

work=$(mktemp -d "${BINARIES_DIR}/rootfs-live.XXXXXX")
published=0
committed=0
cleanup() {
  if [ "${published}" = 1 ] && [ "${committed}" = 0 ]; then
    if [ -e "${work}/previous" ] || [ -L "${work}/previous" ]; then
      mv -fT "${work}/previous" "${output}"
    else
      rm -f "${output}"
    fi
  fi
  rm -rf -- "${work}"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

flatpak_root=""
if [ "${PUU_FLATPAK_PRESEED:-1}" = 1 ]; then
  flatpak_root="${work}/flatpak"
  mkdir -p "${flatpak_root}"
  DEST_DIR="${flatpak_root}" PUU_FLATPAK_KEY="${flatpak_key}" "${script_dir}/flatpak-seed.sh"
  copied_key=$("${script_dir}/flatpak-seed.sh" --key)
  if [ "${copied_key}" != "${flatpak_key}" ]; then
    echo "Flatpak snapshot changed during live rootfs preparation; rerun the image stage" >&2
    exit 1
  fi
fi
mkdir -p "${work}/root"
printf '%s\n' "${config}" > "${work}/config.yaml"
export setup unit overlay

# Extraction, ownership changes and packing must share one fakeroot session.
# shellcheck disable=SC2016
"${HOST_DIR}/bin/fakeroot" -- bash -c '
  set -euo pipefail
  unsquashfs="$1"
  mksquashfs="$2"
  rootfs="$3"
  stage="$4"
  output="$5"
  installer="$6"
  source_date_epoch="$7"
  config="$8"
  flatpak_root="$9"

  "$unsquashfs" -q -d "$stage" "$rootfs"
  if [ -n "$flatpak_root" ] && [ -d "$flatpak_root/var/lib/flatpak" ]; then
    mkdir -p "$stage/var/lib"
    rm -rf "$stage/var/lib/flatpak"
    mv "$flatpak_root/var/lib/flatpak" "$stage/var/lib/flatpak"
    chown -hR 0:0 "$stage/var/lib/flatpak"
  fi
  install -Dm755 "$installer" "$stage/usr/bin/puu-install"
  install -Dm644 "$config" "$stage/usr/share/puu-install/config.yaml"
  install -Dm755 "$overlay/$setup" "$stage/$setup"
  install -Dm644 "$overlay/$unit" "$stage/$unit"
  system="$stage/etc/systemd/system"
  mkdir -p "$system/multi-user.target.wants"
  ln -s "/$unit" "$system/multi-user.target.wants/puu-live-setup.service"
  ln -sfT /dev/null "$system/getty@tty1.service"
  python3 - "$stage/etc/containers/policy.json" <<PY
import json
from pathlib import Path
import sys

path = Path(sys.argv[1])
policy = json.loads(path.read_text())
policy["transports"]["oci-archive"] = {
    f"/run/puu-install/payload/{edition}/image.tar": [{"type": "insecureAcceptAnything"}]
    for edition in ("core", "gnome")
}
path.write_text(json.dumps(policy, indent=4) + "\n")
PY
  touch -d "@${source_date_epoch}" "$stage/usr/bin/puu-install" \
    "$stage/usr/share/puu-install/config.yaml" "$stage/$setup" "$stage/$unit" \
    "$stage/etc/containers/policy.json"
  SOURCE_DATE_EPOCH="$source_date_epoch" "$mksquashfs" "$stage" "$output" -noappend -b 128K -comp zstd
' _ "${HOST_DIR}/bin/unsquashfs" "${HOST_DIR}/bin/mksquashfs" \
  "${rootfs}" "${work}/root" "${work}/rootfs.squashfs" "${PUU_INSTALL_APPIMAGE}" \
  "${SOURCE_DATE_EPOCH}" "${work}/config.yaml" "${flatpak_root}"

test -s "${work}/rootfs.squashfs"
if [ -e "${output}" ] || [ -L "${output}" ]; then
  ln -P "${output}" "${work}/previous"
fi
published=1
mv -fT "${work}/rootfs.squashfs" "${output}"
python3 "${state_helper}" save "${state}" --key "${key}" --metadata-path "${output}"
committed=1
