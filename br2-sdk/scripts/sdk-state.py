#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

"""Describe a pristine Buildroot SDK independently of its consumer."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
from typing import TypedDict


# Buildroot's .config records the input filename and execution settings too.
# Neither an unset symbol nor a comment contributes a Make assignment.
EXECUTION_ONLY = {
    "BR2_DEFCONFIG",
    "BR2_JLEVEL",
    "BR2_DL_DIR",
    "BR2_CCACHE_DIR",
    "BR2_CCACHE_INITIAL_SETUP",
}


class Builder(TypedDict):
    id: str
    arch: str
    os: str
    version: str | None
    libc: tuple[str, str]
    tools: dict[str, str]


def configuration(path: Path) -> dict[str, str]:
    settings: dict[str, str] = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            if not line.startswith("BR2_"):
                continue
            name, sep, value = line.removesuffix("\n").partition("=")
            if not sep or not name.isidentifier():
                raise ValueError(f"invalid SDK configuration line in {path}: {line!r}")
            if name in EXECUTION_ONLY:
                continue
            if name in settings:
                raise ValueError(f"duplicate SDK configuration symbol: {name}")
            settings[name] = value
    return settings


def builder() -> Builder:
    release = platform.freedesktop_os_release()
    tools = {}
    for name in ("gcc", "g++", "ld", "make", "tar", "gzip"):
        output = subprocess.check_output([name, "--version"], text=True)
        version = output.partition("\n")[0]
        if not version:
            raise ValueError(f"{name} --version returned no version")
        tools[name] = version
    return {
        "id": os.environ["SDK_BUILDER_ID"],
        "arch": platform.machine(),
        "os": release["ID"],
        "version": release.get("VERSION_ID"),
        "libc": platform.libc_ver(),
        "tools": tools,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("arch")
    parser.add_argument("config", type=Path)
    parser.add_argument("manifest", type=Path)
    args = parser.parse_args()
    config = configuration(args.config)
    if config.get("BR2_ARCH") != f'"{args.arch}"':
        parser.error(f"SDK configuration does not target {args.arch}")
    if config.get("BR2_REPRODUCIBLE") != "y":
        parser.error("SDK requires BR2_REPRODUCIBLE=y")
    if config.get("BR2_PACKAGE_HOST_LLD") != "y":
        parser.error("SDK requires BR2_PACKAGE_HOST_LLD=y")

    manifest = {
        "recipe": 2,  # Bump when changing how the SDK is built.
        "buildroot_version": os.environ["BUILDROOT_VERSION"],
        "buildroot_sha256": os.environ["BUILDROOT_HASH"],
        "source_date_epoch": os.environ["SOURCE_DATE_EPOCH"],
        "host_cflags": os.environ["SDK_HOST_CFLAGS"],
        "builder": builder(),
        "config": config,
    }
    data = (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode()
    args.manifest.write_bytes(data)
    print(hashlib.sha256(data).hexdigest())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"SDK manifest: {error}")
