#!/bin/sh

# SPDX-License-Identifier: GPL-2.0-or-later

set -eu

install_cuda_headers() {
    # Match the CUDA libraries of the pinned arm64 vLLM image. The header
    # packages only set lower bounds on their runtime dependencies.
    set -- \
        libcublas-13-0=13.1.1.3-1 libcublas-dev-13-0=13.1.1.3-1 \
        libcusparse-13-0=12.6.3.3-1 libcusparse-dev-13-0=12.6.3.3-1 \
        libcusolver-13-0=12.0.4.66-1 libcusolver-dev-13-0=12.0.4.66-1 \
        cuda-culibos-dev-13-0=13.0.85-1
    apt_cache=/var/lib/vllm/prism-ternary/apt
    mkdir -p "$apt_cache/lists/partial" "$apt_cache/archives/partial"
    if [ "$(cat "$apt_cache/.ready" 2>/dev/null)" != "$*" ]; then
        apt-get -o Dir::State::lists="$apt_cache/lists" update
    fi
    apt-get -o Dir::State::lists="$apt_cache/lists" \
        -o Dir::Cache::archives="$apt_cache/archives" \
        -o APT::Keep-Downloaded-Packages=true install -y --no-install-recommends \
        "$@"
    printf '%s\n' "$*" > "$apt_cache/.ready"
}

install_cuda_headers
target=$(mktemp -d)
python3 -m pip install --no-index --no-deps --break-system-packages --target "$target" \
    /usr/share/puu/vllm/runtime/prism_ternary-0.1.0-py3-none-any.whl
export PYTHONPATH="$target${PYTHONPATH:+:$PYTHONPATH}"
exec python3 -m vllm.entrypoints.openai.api_server "$@"
