#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

target=${1:?missing checkout path}
commit=${2:?missing br2-external commit}
source_dir=${3:?missing local br2-external repository}
if [[ ! -e "$target" ]]; then
  mkdir -p -- "${target%/*}"
  stage=$(mktemp -d "${target%/*}/.checkout.XXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  trap 'exit 1' HUP INT TERM
  git init -q "$stage"
  GIT_ALLOW_PROTOCOL=file GIT_NO_LAZY_FETCH=1 \
    git -C "$stage" fetch --depth=1 --no-tags "$source_dir" "$commit"
  git -C "$stage" checkout -q --detach "$commit"
  if [[ ! -f "$stage/Config.in" || ! -f "$stage/external.mk" ||
        $(sed -nE 's/^name: +//p' "$stage/external.desc") != PUU ]]; then
    echo "Expected a Puu external tree at $commit in $source_dir" >&2
    exit 1
  fi
  python3 - "$stage" "$target" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PY
fi

head=$(git -C "$target" rev-parse --verify HEAD)
changes=$(git -C "$target" status --porcelain --untracked-files=normal --ignored)
if [[ "$head" != "$commit" || -n "$changes" ]]; then
  echo "Expected a clean br2-external checkout at $commit in $target" >&2
  exit 1
fi
