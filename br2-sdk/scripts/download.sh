#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

set -euo pipefail

if (($# != 3)); then
  echo "usage: $0 <url> <sha256> <destination>" >&2
  exit 1
fi

url=$1
expected_sha=$2
destination=$3

if [[ ! $expected_sha =~ ^[0-9a-fA-F]{64}$ ]]; then
  echo 'error: invalid download SHA-256 digest' >&2
  exit 1
fi

if [[ -f "$destination" ]] &&
    printf '%s  %s\n' "$expected_sha" "$destination" | sha256sum --check --status; then
  exit 0
fi

mkdir -p -- "$(dirname -- "$destination")"
partial=$(mktemp -- "${destination}.partial.XXXXXX")
trap 'rm -f -- "$partial"' EXIT
trap 'exit 1' HUP INT TERM

curl -fL --retry 3 --connect-timeout 10 --progress-bar -o "$partial" -- "$url"
printf '%s  %s\n' "$expected_sha" "$partial" | sha256sum --check --quiet
mv -fT -- "$partial" "$destination"
trap - EXIT
