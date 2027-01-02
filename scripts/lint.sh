#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

set -euo pipefail

{
  git ls-files --cached --others --exclude-standard -z
  find "${BR2_EXTERNAL_PUU_PATH}" \( -name .git -o -name __pycache__ -o -name dist \) -prune -o -type f -print0
} | (
  sh_files=()
  py_files=()
  br2_files=()
  shebang_prefix='^#!([^[:space:]]*/)?(env([[:space:]]+-S)?[[:space:]]+)?'
  while IFS= read -r -d '' file; do
    [[ -f "$file" && ! -L "$file" ]] || continue
    if [[ "$file" == "${BR2_EXTERNAL_PUU_PATH}"/* ]]; then
      br2_files+=("$file")
    fi
    shebang=
    { IFS= read -r shebang || true; } < "$file"
    if [[ "$shebang" =~ ${shebang_prefix}(a|ba|da|k)?sh([[:space:]]|$) ]]; then
      sh_files+=("$file")
    elif [[ "$file" == *.py || "$shebang" =~ ${shebang_prefix}python3?([[:space:]]|$) ]]; then
      py_files+=("$file")
    fi
  done

  if ((${#sh_files[@]} > 0)); then
    shellcheck -x -P "${BR2_EXTERNAL_PUU_PATH}" "${sh_files[@]}"
  fi

  if ((${#py_files[@]} > 0)); then
    python3 -c '
import sys

status = 0
for path in sys.argv[1:]:
    with open(path, "rb") as handle:
        source = handle.read()
    try:
        compile(source, path, "exec")
    except SyntaxError as error:
        print(f"error: {path}:{error.lineno}: {error.msg}", file=sys.stderr)
        status = 1
sys.exit(status)
' "${py_files[@]}"
  fi

  if ((${#br2_files[@]} > 0)) && grep -InE '(\$\{BASH_SOURCE%\*/\}/\.\.|\$\(BR2_EXTERNAL_PUU_PATH\)/(\.\.|scripts)|(^|[^[:alnum:]_.-])(\.\./)+scripts([^[:alnum:]_.-]|$))' "${br2_files[@]}" >&2; then
    echo "error: br2-external must not reference files outside br2-external/" >&2
    exit 1
  fi
)

awk '
  /^[[:space:]]*chart:[[:space:]]+["\047]?oci:\/\// &&
  $0 !~ /@sha256:[0-9a-f]{64}["\047]?([[:space:]]+#.*)?[[:space:]]*$/ {
    printf "error: OCI Helm chart is not pinned by digest: %s:%d: %s\n", FILENAME, FNR, $0 > "/dev/stderr"
    invalid = 1
  }
  END { if (invalid) exit 1 }
' overlay/usr/share/puu/k3s/manifests/*.yaml
