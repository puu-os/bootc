#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

import json
from pathlib import Path
from string import Template
import subprocess
import sys

from state import BuildState


def main() -> None:
    arch, version, installer, template, core, gnome = sys.argv[1:]
    with Path(installer).open("rb") as stream:
        header = stream.read(20)
    machine = {"amd64": 62, "arm64": 183}[arch]
    if (header[:6] != b"\x7fELF\x02\x01" or header[8:11] != b"AI\x02"
            or int.from_bytes(header[18:20], "little") != machine):
        sys.exit(f"{installer}: expected a {arch} Type 2 AppImage")

    values = {}
    for edition, directory in (("core", core), ("gnome", gnome)):
        archive = Path(directory) / "image.tar"
        manifest = json.loads(archive.with_suffix(".manifest").read_text())
        digest = BuildState.oci_archive_digest(archive)
        if (manifest["digest"] != digest or manifest["version"] != version
                or manifest["imgref"] != "oci:latest"):
            sys.exit(f"{archive}: image.manifest does not match archive or build version")
        config = json.loads(subprocess.check_output([
            "skopeo", "inspect", "--config", f"oci-archive:{archive}:latest",
        ]))
        labels = config["config"]["Labels"]
        if (config["architecture"] != arch or config["os"] != "linux"
                or labels["org.opencontainers.image.variant"] != edition
                or labels["org.opencontainers.image.version"] != version):
            sys.exit(f"{archive}: expected {edition} {version} for linux/{arch}")
        values[f"{edition}_digest"] = json.dumps(digest)
        values[f"{edition}_ref"] = json.dumps(manifest["target_imgref"])
    print(Template(Path(template).read_text()).substitute(values), end="")


if __name__ == "__main__":
    main()
