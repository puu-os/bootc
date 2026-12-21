#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

set -euo pipefail
umask 022

# Only the resolved installation path goes to the caller's stdout.
exec 3>&1 >&2
arch=${1:?expected SDK architecture}
sdk_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
: "${SDK_DIR:?}" "${SDK_CACHE_DIR:?}" "${BUILDROOT_HASH:?}"
if [[ ! "$arch" =~ ^[a-zA-Z0-9_]+$ || ! "$BUILDROOT_HASH" =~ ^[0-9a-f]{64}$ ||
      ! "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ || ! "$BUILDROOT_JOBS" =~ ^[1-9][0-9]*$ ]]; then
  echo 'error: invalid SDK architecture, Buildroot digest, epoch or job count'
  exit 1
fi
printf '%s  %s\n' "$BUILDROOT_HASH" "$BUILDROOT_TARBALL" | sha256sum --check --quiet

work="$SDK_DIR/.work/$BUILDROOT_HASH/$arch"
src="$work/src"
cache=$(realpath -m "$SDK_CACHE_DIR")
mkdir -p "$work/home"
exec 8>"$work/lock"
flock 8
trap 'exit 1' HUP INT TERM

# Reuse the pristine source and Kconfig host tools, never a partial SDK build.
if [[ ! -d "$src" ]]; then
  stage=$(mktemp -d "$work/unpack.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  tar -xf "$BUILDROOT_TARBALL" --strip-components=1 -C "$stage"
  mv -T -- "$stage" "$src"
  trap - EXIT
fi
cp "$sdk_root/configs/${arch}_defconfig" "$work/defconfig"

# Do not inherit the parent's MAKEFLAGS, host flags, external tree or Git ID.
builder=(env -i PATH=/usr/bin:/bin LC_ALL=C TZ=UTC HOME="$work/home")
for var in http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY; do
  if [[ -v "$var" ]]; then
    builder+=("$var=${!var}")
  fi
done
sdk_make=(
  "${builder[@]}" HOST_CFLAGS="$SDK_HOST_CFLAGS" GIT_CEILING_DIRECTORIES="$work"
  make -C "$src" BR2_LOCALVERSION= BR2_EXTERNAL= BR2_SDK_PREFIX=sdk
  BR2_DL_DIR="$BUILDROOT_DL_DIR" BR2_CCACHE_DIR="$CCACHE_DIR"
  BR2_JLEVEL="$BUILDROOT_JOBS" SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"
)
"${sdk_make[@]}" -s O="$work/config" defconfig BR2_DEFCONFIG="$work/defconfig"
manifest="$work/manifest.json"
key=$("${builder[@]}" BUILDROOT_VERSION="$BUILDROOT_VERSION" BUILDROOT_HASH="$BUILDROOT_HASH" \
  SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" SDK_HOST_CFLAGS="$SDK_HOST_CFLAGS" \
  SDK_BUILDER_ID="$SDK_BUILDER_ID" python3 "$sdk_root/scripts/sdk-state.py" \
  "$arch" "$work/config/.config" "$manifest")
if [[ ! "$key" =~ ^[0-9a-f]{64}$ ]]; then
  echo 'error: invalid SDK manifest digest'
  exit 1
fi

entry="$cache/v1/$key"
dest="$SDK_DIR/$key"
mkdir -p "$cache/locks" "$cache/v1"
exec 9>"$cache/locks/$key.lock"
flock 9

if [[ ! -d "$entry" ]]; then
  echo "SDK $arch: building $key"
  rm -rf "$work/build"
  "${sdk_make[@]}" -s O="$work/build" defconfig BR2_DEFCONFIG="$work/defconfig"
  cmp "$work/config/.config" "$work/build/.config"
  # Buildroot has no host-only Clang option. Build it before SDK finalization.
  "${sdk_make[@]}" O="$work/build" host-clang
  # Normalize just the SDK tarball, not package downloads or extraction.
  "${sdk_make[@]}" O="$work/build" \
    --eval="sdk: private export TAR_OPTIONS = --sort=name --mtime=@$SOURCE_DATE_EPOCH" sdk

  stage=$(mktemp -d "$cache/v1/.$key.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  cp "$manifest" "$stage/manifest.json"
  cp "$work/build/images/sdk.tar.gz" "$stage/"
  (cd "$stage" && sha256sum sdk.tar.gz > sdk.tar.gz.sha256)
  mv -T "$stage" "$entry"
  trap - EXIT
  rm -rf "$work/build"
fi

cmp "$manifest" "$entry/manifest.json"
checksum=$(cd "$entry" && sha256sum sdk.tar.gz)
if [[ "$checksum" != "$(<"$entry/sdk.tar.gz.sha256")" ]]; then
  echo "error: SDK checksum mismatch in $entry"
  exit 1
fi
digest=${checksum%% *}
if [[ ! -f "$dest/.archive-sha256" || $(<"$dest/.archive-sha256") != "$digest" ||
      ! -x "$dest/relocate-sdk.sh" || ! -f "$dest/share/buildroot/sdk-location" ||
      $(<"$dest/share/buildroot/sdk-location") != "$dest" ]]; then
  stage=$(mktemp -d "$SDK_DIR/.$key.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  tar -xzf "$entry/sdk.tar.gz" --strip-components=1 -C "$stage"
  # Buildroot's relocation script does not enable errexit itself.
  sh -e "$stage/relocate-sdk.sh" "$dest"
  [[ $(<"$stage/share/buildroot/sdk-location") == "$dest" ]]
  echo "$digest" > "$stage/.archive-sha256"
  rm -rf "$dest"
  mv -T "$stage" "$dest"
  trap - EXIT
fi
printf '%s\n' "$dest" >&3
