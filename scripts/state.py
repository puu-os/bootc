#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

from __future__ import annotations

import argparse
from collections.abc import Sequence
import fnmatch
import hashlib
from itertools import chain
import json
import os
from pathlib import Path
import re
import stat
import sys
import tarfile
import tempfile

_OCI_DIGEST_RE = re.compile(r"sha256:[0-9a-f]{64}\Z")
_MAX_STATE_BYTES = 1024 * 1024


class BuildState:
    @staticmethod
    def fingerprint(
        paths: Sequence[str],
        values: Sequence[str] = (),
        excludes: Sequence[str] = (),
        *,
        metadata: bool = False,
        base: Path | None = None,
    ) -> str:
        digest = hashlib.sha256()
        buffer = None if metadata else memoryview(bytearray(256 * 1024))
        encode_json = json.JSONEncoder(separators=(",", ":")).encode
        excluded = None
        if excludes:
            excluded = re.compile("|".join(map(fnmatch.translate, excludes)))

        def record(value: object) -> None:
            digest.update(encode_json(value).encode())
            digest.update(b"\n")

        pending: list[tuple[str, str, list[str]]] = []

        def visit(path: str, relative: str, name: str) -> None:
            if excluded and (excluded.match(relative) or excluded.match(name)):
                return
            info = os.lstat(path)
            record([relative, stat.S_IMODE(info.st_mode)])
            if metadata:
                record(
                    [
                        info.st_dev,
                        info.st_ino,
                        info.st_size,
                        info.st_uid,
                        info.st_gid,
                        info.st_mtime_ns,
                        info.st_ctime_ns,
                    ]
                )
            if stat.S_ISLNK(info.st_mode):
                record(["link", os.readlink(path)])
            elif stat.S_ISDIR(info.st_mode):
                record("directory")
                # Keep only sibling names pending, in reverse traversal order.
                children = os.listdir(path)
                if children:
                    children.sort(reverse=True)
                    pending.append((path, relative, children))
            elif stat.S_ISREG(info.st_mode):
                record(["file", info.st_size])
                if buffer is not None:
                    with open(path, "rb", buffering=0) as handle:
                        while size := handle.readinto(buffer):
                            digest.update(buffer[:size])
                    digest.update(b"\n")
            else:
                raise ValueError(f"unsupported build input: {path}")

        record(["build-state", 1])
        for value in values:
            record(["value", value])
        for name in paths:
            path = Path(name) if base is None else base / name
            label = os.path.normpath(name)
            record(["path", label])
            visit(str(path), label, path.name)
            while pending:
                parent, relative, children = pending[-1]
                child = children.pop()
                if not children:
                    pending.pop()
                visit(os.path.join(parent, child), f"{relative}/{child}", child)
        return digest.hexdigest()

    @staticmethod
    def build_tree_key(board: Path) -> str:
        # Stream the same compact JSON array used by existing cache keys.
        digest = hashlib.sha256(b"[")
        encode_json = json.JSONEncoder(separators=(",", ":")).encode
        separator = b""

        def record(entry: list[str | int]) -> None:
            nonlocal separator
            digest.update(separator)
            digest.update(encode_json(entry).encode())
            separator = b","

        def stat_entry(label: str, path: Path | str) -> None:
            try:
                info = os.lstat(path)
            except FileNotFoundError:
                record([label, "missing"])
            else:
                record(
                    [label, info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns]
                )

        for rel in ("target", "target/usr", "target/etc", "host", "host/bin", "staging"):
            stat_entry(rel, board / rel)

        for tree in ("build", "per-package"):
            root = board / tree
            if not root.is_dir():
                record([tree, "missing"])
                continue
            with os.scandir(root) as packages:
                package_entries = sorted(
                    (entry for entry in packages if entry.is_dir(follow_symlinks=False)),
                    key=lambda entry: entry.name,
                )
            for package in package_entries:
                prefix = f"{tree}/{package.name}"
                stat_entry(prefix, package.path)
                if tree == "build":
                    with os.scandir(package.path) as children:
                        stamps = sorted(
                            (child for child in children if child.name.startswith(".stamp")),
                            key=lambda child: child.name,
                        )
                    for stamp in stamps:
                        stat_entry(f"{prefix}/{stamp.name}", stamp.path)
                else:
                    for sub in ("host", "target", "staging"):
                        stat_entry(f"{prefix}/{sub}", os.path.join(package.path, sub))
        digest.update(b"]")
        return digest.hexdigest()

    @classmethod
    def build_key(cls, board: Path, input_key: str) -> str:
        return cls.fingerprint(
            [str(board / ".config"), str(board / "stamp/orchestration/packages.json")],
            [f"inputs={input_key}", f"packages={cls.build_tree_key(board)}"],
        )

    @staticmethod
    def sync_directory(path: Path) -> None:
        dir_fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)

    @classmethod
    def write_json(
        cls,
        path: Path,
        value: object,
        *,
        indent: int | None = None,
    ) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary: Path | None = None
        try:
            with tempfile.NamedTemporaryFile(
                mode="w", dir=path.parent, delete=False, encoding="utf-8"
            ) as handle:
                temporary = Path(handle.name)
                json.dump(value, handle, sort_keys=True, indent=indent)
                handle.write("\n")
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, path)
            cls.sync_directory(path.parent)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)

    @classmethod
    def save(
        cls,
        path: Path,
        key: str,
        outputs: Sequence[str],
        metadata_outputs: Sequence[str],
    ) -> None:
        for output in chain(outputs, metadata_outputs):
            if not Path(output).exists():
                raise FileNotFoundError(f"missing build output: {output}")
        data = {
            "version": 1,
            "key": key,
            "outputs": cls.fingerprint(outputs),
            "metadata_outputs": cls.fingerprint(metadata_outputs, metadata=True),
        }
        cls.write_json(path, data)

    @classmethod
    def check(
        cls,
        path: Path,
        key: str,
        outputs: Sequence[str],
        metadata_outputs: Sequence[str],
    ) -> bool:
        try:
            with path.open("rb") as stream:
                size = os.fstat(stream.fileno()).st_size
                if size > _MAX_STATE_BYTES:
                    return False
                raw = stream.read(size + 1)
            if len(raw) != size:
                return False
            data = json.loads(raw.decode("utf-8"))
        except (FileNotFoundError, ValueError, RecursionError):
            return False
        if (
            not isinstance(data, dict)
            or type(data.get("version")) is not int
            or data["version"] != 1
            or data.get("key") != key
        ):
            return False
        if any(not Path(item).exists() for item in chain(outputs, metadata_outputs)):
            return False
        if data.get("outputs") != cls.fingerprint(outputs):
            return False
        return data.get("metadata_outputs") == cls.fingerprint(metadata_outputs, metadata=True)

    @staticmethod
    def oci_archive_digest(archive_path: Path) -> str:
        with tarfile.open(archive_path) as archive:
            try:
                entry = archive.getmember("index.json")
            except KeyError as error:
                raise ValueError(f"missing index.json in {archive_path}") from error
            if not entry.isfile() or not 0 < entry.size <= 4 * 1024 * 1024:
                raise ValueError(f"invalid index.json entry in {archive_path}")
            member = archive.extractfile(entry)
            if member is None:
                raise ValueError(f"unreadable index.json in {archive_path}")
            with member:
                index = json.load(member)
        manifests = index.get("manifests") if isinstance(index, dict) else None
        if not isinstance(manifests, list) or not manifests or not isinstance(manifests[0], dict):
            raise ValueError(f"invalid index.json in {archive_path}")
        digest = manifests[0].get("digest")
        if not isinstance(digest, str) or not _OCI_DIGEST_RE.fullmatch(digest):
            raise ValueError(f"invalid OCI digest in {archive_path}")
        return digest


class StateCli:
    @staticmethod
    def run(argv: Sequence[str] | None = None) -> int:
        parser = argparse.ArgumentParser()
        subparsers = parser.add_subparsers(dest="command", required=True)

        key_parser = subparsers.add_parser("key")
        key_parser.add_argument("--value", action="append", default=[])
        key_parser.add_argument("--path", action="append", default=[])
        key_parser.add_argument("--exclude", action="append", default=[])

        tree_parser = subparsers.add_parser("build-tree")
        tree_parser.add_argument("board", type=Path)

        build_parser = subparsers.add_parser("build-key")
        build_parser.add_argument("board", type=Path)
        build_parser.add_argument("input_key")

        digest_parser = subparsers.add_parser("oci-digest")
        digest_parser.add_argument("archive", type=Path)

        for name in ("check", "save"):
            cmd_parser = subparsers.add_parser(name)
            cmd_parser.add_argument("state", type=Path)
            cmd_parser.add_argument("--key", required=True)
            cmd_parser.add_argument("--path", action="append", default=[])
            cmd_parser.add_argument("--metadata-path", action="append", default=[])

        args = parser.parse_args(argv)
        if args.command in ("check", "save") and not (args.path or args.metadata_path):
            parser.error(f"{args.command} requires at least one --path or --metadata-path")
        try:
            if args.command == "key":
                print(BuildState.fingerprint(args.path, args.value, args.exclude))
            elif args.command == "build-tree":
                print(BuildState.build_tree_key(args.board))
            elif args.command == "build-key":
                print(BuildState.build_key(args.board, args.input_key))
            elif args.command == "oci-digest":
                print(BuildState.oci_archive_digest(args.archive))
            elif args.command == "save":
                BuildState.save(args.state, args.key, args.path, args.metadata_path)
            else:
                return 0 if BuildState.check(
                    args.state, args.key, args.path, args.metadata_path
                ) else 1
        except (OSError, ValueError, tarfile.TarError, RecursionError) as error:
            print(f"state: {error}", file=sys.stderr)
            return 2
        return 0


if __name__ == "__main__":
    raise SystemExit(StateCli.run())
