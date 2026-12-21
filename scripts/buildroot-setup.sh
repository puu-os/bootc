#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

set -euo pipefail

if (($# != 7)); then
  echo "usage: $0 <lock_file> <tarball> <hash> <board_dir> <src_dir> <stamp_file> <patch_file>" >&2
  exit 1
fi

lock_file=$1
tarball=$2
hash=$3
board_dir=$4
src_dir=$5
stamp_file=$6
patch_file=$7

mkdir -p -- "$(dirname -- "$lock_file")" "$(dirname -- "$board_dir")"
exec 9>"$lock_file"
flock 9

if [[ -f "$stamp_file" && -f "$src_dir/Makefile" ]]; then
  exit 0
fi

printf '%s  %s\n' "$hash" "$tarball" | sha256sum --check --quiet

stage=$(mktemp -d "${board_dir}.setup.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$stage/src"
tar -xf "$tarball" --strip-components=1 -C "$stage/src"
patch -d "$stage/src" -p1 -i "$patch_file"

rm -rf -- "${board_dir:?}"
mkdir -p -- "$(dirname -- "$src_dir")"
mv -T -- "$stage/src" "$src_dir"
mkdir -p -- "$(dirname -- "$stamp_file")"
touch -- "$stamp_file"
