#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

"""Describe a pristine Buildroot SDK independently of its consumer."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys


# Buildroot's .config records the input filename and execution settings too.
# Neither an unset symbol nor a comment contributes a Make assignment.
EXECUTION_ONLY = {
    "BR2_DEFCONFIG",
    "BR2_JLEVEL",
    "BR2_DL_DIR",
    "BR2_CCACHE_DIR",
    "BR2_CCACHE_INITIAL_SETUP",
}


def configuration(path: Path) -> dict[str, str]:
    settings = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            if not line.startswith("BR2_"):
                continue
            name, value = line.removesuffix("\n").split("=", 1)
            if name not in EXECUTION_ONLY:
                settings[name] = value
    return settings


def builder() -> dict[str, object]:
    release = platform.freedesktop_os_release()
    return {
        "id": os.environ["SDK_BUILDER_ID"],
        "arch": platform.machine(),
        "os": release["ID"],
        "version": release.get("VERSION_ID"),
        "libc": platform.libc_ver(),
        "tools": {
            name: subprocess.check_output([name, "--version"], text=True).splitlines()[0]
            for name in ("gcc", "g++", "ld", "make", "tar", "gzip")
        },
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
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"SDK manifest: {error}")
