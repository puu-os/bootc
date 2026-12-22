#!/usr/bin/env bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

kernel_version() {
  local modules_dir="${TARGET_DIR}/usr/lib/modules" kver
  kver=$(find "${modules_dir}" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | tail -n1) || return 1
  if [[ -z "${kver}" ]]; then
    echo "No kernel modules found in ${modules_dir}" >&2
    return 1
  fi
  printf '%s\n' "${kver}"
}

# Callers read these architecture values after sourcing this file.
# shellcheck disable=SC2034
init_puu_arch() {
  local arch="${1:-${PUU_ARCH:-}}"
  case "${arch}" in
    x64)
      PUU_OCI_ARCH=amd64
      PUU_TARGET_ARCH=x86_64
      PUU_KERNEL_IMAGE=bzImage
      PUU_SERIAL_TTY=ttyS0
      PUU_EFI_BOOT_NAME=BOOTX64.EFI
      PUU_EFI_SDBOOT_NAME=systemd-bootx64.efi
      PUU_EFI_STUB_NAME=linuxx64.efi.stub
      PUU_LDSO_NAME=ld-linux-x86-64.so.2
      PUU_CMDLINE_EXTRA=" console=ttyS0,115200n8"
      ;;
    arm64)
      PUU_OCI_ARCH=arm64
      PUU_TARGET_ARCH=aarch64
      PUU_KERNEL_IMAGE=Image
      PUU_SERIAL_TTY=
      PUU_EFI_BOOT_NAME=BOOTAA64.EFI
      PUU_EFI_SDBOOT_NAME=systemd-bootaa64.efi
      PUU_EFI_STUB_NAME=linuxaa64.efi.stub
      PUU_LDSO_NAME=ld-linux-aarch64.so.1
      PUU_CMDLINE_EXTRA=" cma=256M plymouth.ignore-udev"
      ;;
    *)
      echo "unknown PUU_ARCH: ${arch}" >&2
      exit 1
      ;;
  esac
}
