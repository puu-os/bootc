#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026
# Copyright (C) 2026 Jarkko Sakkinen <jarkko@kernel.org>

from __future__ import annotations

import argparse
from array import array
import bisect
from collections import defaultdict
from collections.abc import Callable, Iterator, Mapping, Sequence
from dataclasses import dataclass
from functools import lru_cache
import hashlib
import heapq
from itertools import chain
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from typing import BinaryIO, Literal, NamedTuple, TypeGuard, TypedDict, cast

from state import BuildState

_EXCLUDES = ("__pycache__", "*.pyc", "dist", ".git")
_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9+_.-]*\Z")
_PACKAGE_DIR_RE = re.compile(r"(?:build|per-package)/" + _NAME_RE.pattern)
_SHA256_RE = re.compile(r"[0-9a-f]{64}\Z")
_CONFIG_REF_RE = re.compile(r"\bBR2_[A-Za-z0-9_]+\b")
_CONFIG_ASSIGNMENT_RE = re.compile(r"(BR2_[A-Za-z0-9_]+)=(.*)\Z")
_NOT_SET_RE = re.compile(r"# (BR2_[A-Za-z0-9_]+) is not set\Z")
_CONFIG_METADATA = frozenset(
    {
        "BR2_DEFCONFIG",
        "BR2_DL_DIR",
        "BR2_JLEVEL",
        "BR2_PRIMARY_SITE",
        "BR2_PRIMARY_SITE_ONLY",
        "BR2_BACKUP_SITE",
        "BR2_KERNEL_MIRROR",
        "BR2_GNU_MIRROR",
        "BR2_LUAROCKS_MIRROR",
        "BR2_CPAN_MIRROR",
        "BR2_GOOGLE_MIRROR",
        "BR2_EXTERNAL_NAMES",
        "BR2_HAVE_DOT_CONFIG",
        "BR2_PUU_VARIANT",
        "BR2_PUU_TARGET_IMGREF",
        "BR2_TARGET_ROOTFS_OCI_LABELS",
    }
)
_DATA_FIELDS = ("KCONFIG_FILE", "KCONFIG_FRAGMENT_FILES", "CONFIG_FILE")
_MAKE_FUNCTIONS = frozenset(
    (
        "subst patsubst strip findstring filter filter-out sort word wordlist words "
        "firstword lastword dir notdir suffix basename addsuffix addprefix join "
        "wildcard realpath abspath if or and intcmp foreach let call value eval "
        "origin flavor shell file error warning info guile"
    ).split()
)
_EPHEMERAL_MAKE_VARS = frozenset(
    {
        "MAKEFLAGS",
        "MFLAGS",
        "MAKELEVEL",
        "MAKE_TERMOUT",
        "MAKE_TERMERR",
        "DATE",
        "BR2_LOCALVERSION",
        "BR2_VERSION_FULL",
        "BR2_VERSION_GIT_EPOCH",
        "CUR_UMASK",
        "BR_ORIG_UMASK",
        "PUU_PACKAGE_STATE_DIR",
        "-*-command-variables-*-",
        "-*-eval-flags-*-",
    }
)
_ACCUMULATOR_GLOBALS = frozenset(
    {
        "KEEP_PYTHON_PY_FILES",
        "PACKAGES_BUSYBOX_CONFIG_FIXUPS",
        "PACKAGES_LINUX_CONFIG_FIXUPS",
        "PACKAGES_SELINUX_MODULES",
        "PACKAGES_SELINUX_EXTRA_MODULES_DIRS",
    }
)


class MakeVariable(NamedTuple):
    flavor: Literal["simple", "recursive", "undefined"]
    value: str


class MakeVariables:
    """Index Make's sorted JSON lines; most bodies belong to disabled packages."""

    _BLOCK_SIZE = 64

    def __init__(self, source: BinaryIO) -> None:
        self.source = source
        # Bisect on each block's last name. Only unpack the matching block.
        self._block_ends: list[str] = []
        self._blocks: list[str] = []
        self._offsets = array("Q")
        block: list[str] = []

        def flush_block() -> None:
            self._block_ends.append(block[-1])
            self._blocks.append("\0".join(block))
            block.clear()

        previous: str | None = None
        offset = 0
        for number, line in enumerate(source, 1):
            row = json.loads(line.decode("utf-8"))
            if (
                not isinstance(row, list)
                or len(row) != 3
                or not isinstance(row[0], str)
                or "\0" in row[0]
                or row[1] not in ("simple", "recursive", "undefined")
                or not isinstance(row[2], str)
                or (previous is not None and row[0] <= previous)
            ):
                raise ValueError(f"invalid Make definition at {source.name}:{number}")
            previous = row[0]
            block.append(previous)
            if len(block) == self._BLOCK_SIZE:
                flush_block()
            self._offsets.append(offset)
            offset += len(line)
        if block:
            flush_block()
        if not self._offsets:
            raise ValueError(f"empty Make definitions: {source.name}")

    def names(self, prefix: str = "") -> Iterator[str]:
        start = bisect.bisect_left(self._block_ends, prefix)
        for index in range(start, len(self._blocks)):
            for name in self._blocks[index].split("\0"):
                if name < prefix:
                    continue
                if not name.startswith(prefix):
                    return
                yield name

    def _offset(self, name: str) -> int | None:
        index = bisect.bisect_left(self._block_ends, name)
        if index == len(self._blocks):
            return None
        block = self._blocks[index].split("\0")
        pos = bisect.bisect_left(block, name)
        if block[pos] != name:
            return None
        return self._offsets[index * self._BLOCK_SIZE + pos]

    def __contains__(self, name: str) -> bool:
        return self._offset(name) is not None

    def lookup(self, name: str) -> MakeVariable:
        offset = self._offset(name)
        if offset is None:
            return MakeVariable("undefined", "")
        self.source.seek(offset)
        _, flavor, value = json.loads(self.source.readline())
        return MakeVariable(flavor, value)


class Recipe(TypedDict):
    prefix: str
    expanded: dict[str, str]
    raw: dict[str, str]
    definitions: dict[str, str]
    hooks: dict[str, dict[str, str]]


class PackageFiles(TypedDict, total=False):
    hashes: list[str]
    patches: list[str]


class PackageInfo(PackageFiles):
    name: str
    package_dir: str
    stamp_dir: str
    type: Literal["host", "target"]
    virtual: bool
    dependencies: list[str]


class Package(TypedDict):
    identity: str
    dependencies: list[str]
    build_dirs: list[str]
    virtual: bool
    conservative: bool


class Snapshot(TypedDict):
    version: Literal[1]
    infrastructure: str
    external_mk: str
    packages: dict[str, Package]


class Journal(TypedDict):
    version: Literal[1]
    phase: Literal["invalidating", "prepared"]
    snapshot: Snapshot
    dirty: list[str]
    paths: list[str]


@dataclass(frozen=True, slots=True)
class ScanResult:
    references: frozenset[str]
    calls: frozenset[tuple[str, tuple[str, ...]]]
    prefixes: frozenset[str]
    suffixes: frozenset[str]
    opaque: bool


class MakeScanner:
    @staticmethod
    def split_call_arguments(text: str) -> list[str]:
        arguments: list[str] = []
        start = 0
        parens = 0
        braces = 0
        for index, char in enumerate(text):
            if char == "(":
                parens += 1
            elif char == ")":
                parens = max(0, parens - 1)
            elif char == "{":
                braces += 1
            elif char == "}":
                braces = max(0, braces - 1)
            elif char == "," and parens == 0 and braces == 0:
                arguments.append(text[start:index].strip())
                start = index + 1
        arguments.append(text[start:].strip())
        return arguments

    @staticmethod
    def bind_context(text: str, prefix: str, params: Sequence[str] = ()) -> str:
        def replace(match: re.Match[str]) -> str:
            if match.group(0) == "$$":
                return "$$"
            token = match.group(1) or match.group(2)
            if token == "PKG":
                return prefix
            position = int(token)
            return params[position - 1] if position <= len(params) else ""

        return re.sub(r"\$\$|\$\((PKG|[1-9])\)|\$\{(PKG|[1-9])\}", replace, text)

    @classmethod
    @lru_cache(maxsize=256)
    def scan_bound(cls, text: str) -> ScanResult:
        references: set[str] = set()
        calls: set[tuple[str, tuple[str, ...]]] = set()
        prefixes: set[str] = set()
        suffixes: set[str] = set()
        opaque = False
        index = 0
        while True:
            index = text.find("$", index)
            if index < 0 or index + 1 == len(text):
                break
            opening = text[index + 1]
            if opening == "$":
                index += 2
                continue
            if opening not in "({":
                if opening not in "@%<?^+*|0123456789":
                    references.add(opening)
                index += 2
                continue
            closing = ")" if opening == "(" else "}"
            end = index + 2
            depth = 1
            while end < len(text) and depth:
                depth += (text[end] == opening) - (text[end] == closing)
                end += 1
            if depth:
                return ScanResult(
                    frozenset(references),
                    frozenset(calls),
                    frozenset(prefixes),
                    frozenset(suffixes),
                    True,
                )
            body = text[index + 2 : end - 1].strip()
            if not body or re.fullmatch(
                r"(?:[@%<?^+*|][DF]?|[0-9]+|\$\(strip\s*\))", body
            ):
                pass
            elif re.fullmatch(r"[A-Za-z_.][A-Za-z0-9_.-]*", body):
                references.add(body)
            elif match := re.fullmatch(
                r"\$\(strip\s+([A-Za-z_.][A-Za-z0-9_.-]*)\)", body
            ):
                references.add(match[1])
            else:
                match = re.match(r"([A-Za-z-]+)(?:\s+|\Z)", body)
                if match and match[1] in _MAKE_FUNCTIONS:
                    function = match[1]
                    rest = body[match.end() :]
                    arguments = cls.split_call_arguments(rest) if rest else [""]
                    if function == "call":
                        target = arguments[0]
                        if re.fullmatch(r"[A-Za-z_.][A-Za-z0-9_.-]*", target):
                            calls.add((target, tuple(arguments[1:])))
                        elif pfx_match := re.match(
                            r"([A-Za-z_.][A-Za-z0-9_.-]*)\$", target
                        ):
                            prefixes.add(pfx_match[1])
                        else:
                            opaque = True
                    elif function in ("value", "origin", "flavor"):
                        if re.fullmatch(r"[A-Za-z_.][A-Za-z0-9_.-]*", arguments[0]):
                            references.add(arguments[0])
                        else:
                            opaque = True
                    elif function == "eval":
                        if not rest.lstrip().startswith("__tmp "):
                            opaque = True
                    elif function == "guile":
                        opaque = True
                elif match := re.match(r"([A-Za-z_.][A-Za-z0-9_.-]*):", body):
                    references.add(match[1])
                elif pfx_match := re.match(r"([A-Za-z_.][A-Za-z0-9_.-]*)\$", body):
                    prefixes.add(pfx_match[1])
                elif sfx_match := re.fullmatch(
                    r"\$\(call\s+UPPERCASE,\$\([A-Za-z_][A-Za-z0-9_]*\)\)(_[A-Za-z0-9_]+)",
                    body,
                ):
                    suffixes.add(sfx_match[1])
                else:
                    opaque = True
                nested = cls.scan_bound(body)
                references.update(nested.references)
                calls.update(nested.calls)
                prefixes.update(nested.prefixes)
                suffixes.update(nested.suffixes)
                opaque |= nested.opaque
            index = end
        return ScanResult(
            frozenset(references),
            frozenset(calls),
            frozenset(prefixes),
            frozenset(suffixes),
            opaque,
        )

    @staticmethod
    def prefixed(names: Sequence[str], prefix: str) -> Iterator[str]:
        """Yield the contiguous prefix matches in a sorted sequence."""
        start = bisect.bisect_left(names, prefix)
        for index in range(start, len(names)):
            name = names[index]
            if not name.startswith(prefix):
                break
            yield name

    @classmethod
    def package_definitions(
        cls,
        prefix: str,
        package_prefixes: Sequence[str],
        variables: MakeVariables,
    ) -> dict[str, str]:
        stem = f"{prefix}_"
        # A longer package prefix owns its own definitions, e.g. LINUX_TOOLS_.
        excluded = (
            f"{stem}FINAL_",
            *(f"{other}_" for other in cls.prefixed(package_prefixes, stem)),
        )
        return {
            key: variables.lookup(key).value
            for key in variables.names(stem)
            if not key.startswith(excluded)
            and not key.endswith(("_DEPENDENCIES", "_RDEPENDENCIES"))
        }

    @classmethod
    def helper_inputs(
        cls,
        data: Recipe,
        variables: MakeVariables,
        globals_data: Mapping[str, str],
        config_only: Sequence[str],
        suffix_cache: dict[str, list[str]],
    ) -> tuple[dict[str, Mapping[str, str]], bool]:
        prefix = data["prefix"]
        resolved = {
            **globals_data,
            **{f"{prefix}_{field}": value for field, value in data["expanded"].items()},
        }
        helpers: dict[str, Mapping[str, str]] = {}
        seen: set[tuple[str, tuple[str, ...], bool]] = set()
        opaque = False
        queue: list[tuple[str, tuple[str, ...], int, bool]] = [
            (name, (), 0, False) for name in data["definitions"]
        ]
        for hooks in data["hooks"].values():
            queue.extend((hook, (), 0, True) for hook in hooks)

        def enqueue_matches(
            prefixes: frozenset[str], suffixes: frozenset[str]
        ) -> None:
            for pfx in prefixes:
                names = heapq.merge(variables.names(pfx), cls.prefixed(config_only, pfx))
                queue.extend((item, (), 0, True) for item in names)
            for sfx in suffixes:
                matches = suffix_cache.get(sfx)
                if matches is None:
                    names = chain(variables.names(), config_only)
                    matches = sorted(item for item in names if item.endswith(sfx))
                    suffix_cache[sfx] = matches
                queue.extend((item, (), 0, True) for item in matches)

        for field, body in data["raw"].items():
            scanned = cls.scan_bound(cls.bind_context(body, prefix))
            queue.extend((name, (), 0, True) for name in scanned.references)
            queue.extend((target, args, 1, True) for target, args in scanned.calls)
            enqueue_matches(scanned.prefixes, scanned.suffixes)
            opaque |= scanned.opaque
            if field.endswith("_HOOKS"):
                queue.extend(
                    (word, (), 0, True)
                    for word in re.findall(r"[A-Za-z_][A-Za-z0-9_.-]*", body)
                    if word in variables
                )
        while queue:
            name, params, depth, called = queue.pop()
            if name in _EPHEMERAL_MAKE_VARS or name.startswith("PUU_STATE_"):
                continue
            if (name, params, called) in seen:
                continue
            seen.add((name, params, called))
            if name in resolved:
                flavor, body = "simple", resolved[name]
            else:
                flavor, body = variables.lookup(name)
            helpers.setdefault(name, {"value": body, "flavor": flavor})
            if name.endswith("_HOOKS"):
                queue.extend(
                    (word, (), 0, True)
                    for word in re.findall(r"[A-Za-z_][A-Za-z0-9_.-]*", body)
                    if word in variables
                )
            if flavor != "recursive":
                continue
            if not called and re.search(r"\$(?:[1-9]|\([1-9]\)|\{[1-9]\})", body):
                continue
            if depth > 6:
                opaque = True
                continue
            scanned = cls.scan_bound(cls.bind_context(body, prefix, params))
            queue.extend((target, (), 0, True) for target in scanned.references)
            queue.extend(
                (target, args, depth + 1, True) for target, args in scanned.calls
            )
            enqueue_matches(scanned.prefixes, scanned.suffixes)
            opaque |= scanned.opaque
        return helpers, opaque


class PackageCollector:
    @staticmethod
    def digest(value: object) -> str:
        return hashlib.sha256(
            json.dumps(
                value, sort_keys=True, ensure_ascii=True, separators=(",", ":")
            ).encode()
        ).hexdigest()

    @staticmethod
    def read_config(path: Path) -> dict[str, str]:
        config: dict[str, str] = {}
        with path.open(encoding="utf-8") as source:
            for raw_line in source:
                line = raw_line.removesuffix("\n")
                if match := _CONFIG_ASSIGNMENT_RE.fullmatch(line):
                    name, value = match.groups()
                elif match := _NOT_SET_RE.fullmatch(line):
                    name, value = match.group(1), "n"
                elif not line or line.startswith("#"):
                    continue
                else:
                    raise ValueError(f"unrecognized configuration line in {path}: {line!r}")
                if name in config:
                    raise ValueError(f"duplicate configuration symbol: {name}")
                config[name] = value
        if config.get("BR2_HAVE_DOT_CONFIG") != "y":
            raise ValueError(f"not a configured Buildroot output directory: {path.parent}")
        return config

    @staticmethod
    def global_config(config: Mapping[str, str]) -> dict[str, str]:
        return {
            name: value
            for name, value in config.items()
            if not name.startswith(("BR2_PACKAGE_", "BR2_LINUX_KERNEL", "BR2_CCACHE"))
            and not (
                name.startswith("BR2_EXTERNAL_")
                and name.endswith(("_PATH", "_VERSION"))
            )
            and name not in _CONFIG_METADATA
        }

    @staticmethod
    def normalizer(
        root: Path,
        external: Path,
        board: Path,
        source: Path,
        download: Path | None = None,
    ) -> Callable[[Mapping[str, object]], dict[str, object]]:
        items: list[tuple[Path, str]] = [
            (root, "<workspace>"),
            (external, "<external>"),
            (board, "<output>"),
            (source, "<buildroot>"),
        ]
        if download is not None:
            items.append((download, "<download>"))
        prefixes = sorted(
            ((str(path), label) for path, label in items),
            key=lambda item: len(item[0]),
            reverse=True,
        )
        pattern = re.compile(
            "(?:"
            + "|".join(re.escape(prefix) for prefix, _ in prefixes)
            + r")(?![A-Za-z0-9_.+-])"
        )
        labels = dict(prefixes)

        def normalize(value: object) -> object:
            if isinstance(value, str):
                return pattern.sub(lambda match: labels[match.group()], value)
            if isinstance(value, list):
                return [normalize(item) for item in value]
            if isinstance(value, dict):
                return normalize_fields(value)
            return value

        def normalize_fields(fields: Mapping[str, object]) -> dict[str, object]:
            return {key: normalize(value) for key, value in fields.items()}

        return normalize_fields

    @staticmethod
    def input_path(
        value: str,
        external: Path,
        board: Path,
        source: Path,
        *,
        board_relative: bool = False,
        allow_external: bool = False,
        trees: Sequence[Path] = (),
    ) -> Path:
        path = Path(value)
        if not path.is_absolute():
            base = board if board_relative and (board / path).exists() else source
            path = base / path
        path = Path(os.path.normpath(path))
        resolved = path.resolve()
        if resolved.is_relative_to(board) and not (
            resolved.is_relative_to(source) or resolved.is_relative_to(external)
        ):
            raise ValueError(f"configured data input points into build output: {path}")
        if not allow_external and not any(
            resolved.is_relative_to(tree) for tree in (external, source, *trees)
        ):
            raise ValueError(
                f"unclassified package input outside external/Buildroot trees: {path}"
            )
        if not path.exists():
            raise FileNotFoundError(f"missing configured package input: {path}")
        return path

    @staticmethod
    def build_dirs(info: PackageInfo) -> list[str]:
        value = info["stamp_dir"]
        if not value:
            if info["virtual"]:
                return []
            raise ValueError(f"missing nonvirtual stamp_dir: {info!r}")
        if not value.startswith("build/") or not _PACKAGE_DIR_RE.fullmatch(value):
            raise ValueError(f"unsafe stamp_dir: {value!r}")
        return [value]

    @staticmethod
    def make_arguments(
        make_args: Sequence[str],
        external: Path,
        board: Path,
        source: Path,
        linux: Path,
    ) -> tuple[list[str], dict[str, str]]:
        index = 0
        assignments: dict[str, str] = {}
        while index < len(make_args):
            arg = make_args[index]
            if arg in ("-j", "-l", "-C"):
                index += 1
                if index == len(make_args):
                    raise ValueError(f"missing value after {arg}")
                value = make_args[index]
                if arg == "-C":
                    if Path(value).resolve() != source:
                        raise ValueError("make -C does not match source")
                elif not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", value):
                    raise ValueError(f"invalid make option: {arg} {value}")
            elif re.fullmatch(r"-[jl][0-9]+(?:\.[0-9]+)?", arg):
                pass
            elif arg.startswith("-C") and Path(arg[2:]).resolve() == source:
                pass
            elif match := re.fullmatch(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", arg, re.DOTALL):
                name, value = match.groups()
                assignments[name] = value
            else:
                raise ValueError(f"unsupported metadata make argument: {arg!r}")
            index += 1
        for name, expected in (
            ("O", board),
            ("BR2_EXTERNAL", external),
            ("PUU_LINUX_DIR", linux),
        ):
            if name in assignments and Path(assignments[name]).resolve() != expected:
                raise ValueError(f"make {name} does not match collector input")
        overrides = {
            name: value
            for name, value in assignments.items()
            if name
            not in {
                "O",
                "BR2_EXTERNAL",
                "BR2_CCACHE_DIR",
                "BR2_DL_DIR",
                "PUU_VERSION",
                "PUU_VARIANT",
                "PUU_TARGET_IMGREF",
                "PUU_LINUX_DIR",
            }
        }
        return [*make_args, "-C", str(source), f"O={board}", f"BR2_EXTERNAL={external}"], overrides

    @staticmethod
    def package_graph(output: bytes) -> dict[str, PackageInfo]:
        upstream = json.loads(output)
        if not isinstance(upstream, dict) or not upstream:
            raise ValueError("Buildroot show-info did not return a package graph")
        records: dict[str, PackageInfo] = {}
        for name, info in upstream.items():
            if not _NAME_RE.fullmatch(name) or not isinstance(info, dict):
                raise ValueError(f"invalid upstream package metadata: {name!r}")
            if info.get("type") == "rootfs":
                continue
            virtual = info.get("virtual")
            if info.get("type") not in ("host", "target") or not isinstance(virtual, bool):
                raise ValueError(f"unsupported package type/virtual metadata: {name}")
            raw_name = info.get("name")
            if not isinstance(raw_name, str) or not _NAME_RE.fullmatch(raw_name):
                raise ValueError(f"invalid upstream raw package name: {name}")
            package_dir = info.get("package_dir")
            if not isinstance(package_dir, str) or not package_dir:
                raise ValueError(f"missing package_dir: {name}")
            if not isinstance(info.get("stamp_dir"), str):
                raise ValueError(f"missing or invalid stamp_dir: {name}")
            for field, items in (
                ("dependencies", info.get("dependencies")),
                ("hashes", info.get("hashes", [])),
                ("patches", info.get("patches", [])),
            ):
                if not isinstance(items, list) or not all(isinstance(item, str) for item in items):
                    raise ValueError(f"invalid upstream {field}: {name}")
            records[name] = cast(PackageInfo, info)
        if not records:
            raise ValueError("Buildroot show-info returned no host or target packages")
        for name, record in records.items():
            if any(dep not in records for dep in record["dependencies"]):
                raise ValueError(f"incomplete package dependency graph: {name}")
        return records

    @staticmethod
    def is_string_map(value: object) -> TypeGuard[dict[str, str]]:
        return isinstance(value, dict) and all(
            isinstance(key, str) and isinstance(item, str) for key, item in value.items()
        )

    @classmethod
    def read_recipe(
        cls,
        directory: Path,
        name: str,
        info: PackageInfo,
        package_prefixes: Sequence[str],
        variables: MakeVariables,
    ) -> Recipe:
        with (directory / f"{name}.json").open(encoding="utf-8") as source:
            data = json.load(source)
        if not isinstance(data, dict) or data.pop("info", None) != {name: info}:
            raise ValueError(f"inconsistent package metadata: {name}")
        prefix = data.get("prefix")
        if not isinstance(prefix, str) or not _NAME_RE.fullmatch(prefix):
            raise ValueError(f"invalid package prefix: {name}")
        expanded = data.get("expanded")
        raw = data.get("raw")
        if not cls.is_string_map(expanded) or not cls.is_string_map(raw):
            raise ValueError(f"invalid bounded inputs: {name}")
        hooks = data.get("hooks")
        if not isinstance(hooks, dict) or not all(map(cls.is_string_map, hooks.values())):
            raise ValueError(f"invalid hook metadata: {name}")
        return {
            "prefix": prefix,
            "expanded": expanded,
            "raw": raw,
            "hooks": hooks,
            "definitions": MakeScanner.package_definitions(prefix, package_prefixes, variables),
        }

    @classmethod
    def collect(
        cls, root: Path, board: Path, source: Path, make_args: Sequence[str]
    ) -> Snapshot:
        with tempfile.TemporaryDirectory(prefix="puu-package-state-") as temporary:
            return cls._collect(root, board, source, make_args, Path(temporary))

    @classmethod
    def _collect(
        cls, root: Path, board: Path, source: Path, make_args: Sequence[str], directory: Path
    ) -> Snapshot:
        root = root.resolve(strict=True)
        external = (board / "br2-external").resolve(strict=True)
        linux = (root / "linux").resolve(strict=True)
        board = board.resolve(strict=True)
        source = source.resolve(strict=True)
        config = cls.read_config(board / ".config")
        if config.get("BR2_PER_PACKAGE_DIRECTORIES") != "y":
            raise ValueError("safe invalidation requires BR2_PER_PACKAGE_DIRECTORIES=y")
        arguments, overrides = cls.make_arguments(
            make_args, external, board, source, linux
        )
        collector = Path(__file__).resolve().with_name("package-state.mk")
        command = [
            "make", *arguments, "--no-print-directory", "-s",
            "-f", str(source / "Makefile"), "-f", str(collector),
            f"PUU_PACKAGE_STATE_DIR={directory}", "show-info",
        ]
        records = cls.package_graph(subprocess.check_output(command, cwd=source, umask=0o022))
        with (directory / "globals.json").open(encoding="utf-8") as stream:
            globals_data = json.load(stream)
        if not cls.is_string_map(globals_data) or not globals_data.get("BR2_VERSION"):
            raise ValueError("invalid Buildroot global metadata")
        package_prefixes = sorted(globals_data.pop("PUU_STATE_PACKAGE_PREFIXES").split())
        if not package_prefixes or not all(_NAME_RE.fullmatch(p) for p in package_prefixes):
            raise ValueError("invalid Buildroot package prefixes")
        download = Path(globals_data["DL_DIR"]).resolve() if globals_data.get("DL_DIR") else None
        normalize = cls.normalizer(root, external, board, source, download)

        packages: dict[str, Package] = {}
        content_cache: dict[Path, str] = {}
        suffix_cache: dict[str, list[str]] = {}

        def content(path: Path) -> list[str]:
            if path not in content_cache:
                content_cache[path] = BuildState.fingerprint(
                    [path.name], excludes=_EXCLUDES, base=path.parent
                )
            return [str(path), content_cache[path]]

        # Only Linux incorporates its direct dependencies' normalized metadata.
        # Hash all other inputs immediately rather than retaining a second graph.
        linux_deps = records["linux"]["dependencies"] if "linux" in records else []
        dependency_metadata: dict[str, dict[str, object]] = {}

        def collect_package(name: str) -> Package:
            info = records.pop(name)
            data = cls.read_recipe(directory, name, info, package_prefixes, variables)
            recipe = cls.input_path(info["package_dir"], external, board, source)
            if not recipe.is_dir():
                raise ValueError(f"package_dir is not a directory: {recipe}")
            inputs = [content(recipe)]
            patches = external / "patches" / info["name"]
            if patches.exists():
                inputs.append(content(patches))
            for paths, board_relative in (
                (info.get("hashes", []), False),
                (info.get("patches", []), True),
            ):
                for value in paths:
                    if "://" in value:
                        continue
                    path = cls.input_path(
                        value, external, board, source, board_relative=board_relative
                    )
                    inputs.append(content(path))
            expanded = data["expanded"]
            for field in _DATA_FIELDS:
                for value in expanded.get(field, "").split():
                    path = cls.input_path(value, external, board, source, trees=(linux,))
                    inputs.append(content(path))
            override_srcdir = expanded.get("OVERRIDE_SRCDIR", "")
            if override_srcdir:
                path = cls.input_path(
                    override_srcdir, external, board, source, allow_external=True
                )
                inputs.append(content(path))
            elif expanded.get("SITE_METHOD") == "local" and expanded.get("SITE", ""):
                inputs.append(
                    content(cls.input_path(expanded["SITE"], external, board, source))
                )
            helpers, opaque = MakeScanner.helper_inputs(
                data, variables, globals_data, config_only, suffix_cache
            )
            references = set(
                _CONFIG_REF_RE.findall(
                    json.dumps([data["definitions"], data["raw"], data["hooks"], helpers])
                )
            )
            if opaque:
                references.update(
                    symbol for symbol in config if symbol.startswith("BR2_PACKAGE_")
                )
            package_config = {
                symbol: config.get(symbol, "n")
                for symbol in sorted(references)
                if not (
                    symbol.startswith("BR2_EXTERNAL_")
                    and symbol.endswith(("_PATH", "_VERSION"))
                )
            }
            if name == "linux":
                inputs.append(content(linux))
                package_config.update(
                    {
                        symbol: value
                        for symbol, value in config.items()
                        if symbol.startswith("BR2_LINUX_KERNEL")
                    }
                )
            metadata = {
                key: val
                for key, val in info.items()
                if key not in ("dependencies", "reverse_dependencies")
            }
            pkg_inputs = normalize(
                {
                    "metadata": metadata,
                    "expanded": expanded,
                    "raw": data["raw"],
                    "hooks": data["hooks"],
                    "definitions": data["definitions"],
                    "config": package_config,
                    "files": inputs,
                    "helpers": helpers,
                }
            )
            if name == "linux":
                pkg_inputs["dependency_metadata"] = dependency_metadata
            elif name in linux_deps:
                dependency_metadata[name] = {
                    key: value for key, value in pkg_inputs.items() if key != "files"
                }
            return {
                "identity": cls.digest(pkg_inputs),
                "dependencies": sorted(set(info["dependencies"])),
                "build_dirs": cls.build_dirs(info),
                "virtual": info["virtual"],
                "conservative": opaque,
            }

        with (directory / "raw-definitions.jsonl").open("rb") as definitions:
            variables = MakeVariables(definitions)
            config_only = sorted(name for name in config if name not in variables)
            for name in sorted(records, key=lambda name: (name == "linux", name)):
                packages[name] = collect_package(name)

        common = [
            source / name
            for name in (
                "Makefile",
                "Makefile.legacy",
                "Config.in",
                "Config.in.legacy",
                "arch",
                "toolchain",
                "support",
                "system",
                "package/Makefile.in",
            )
        ]
        common.extend(sorted((source / "package").glob("pkg-*.mk")))
        common.append(root / "buildroot.patch")
        common.extend(external / name for name in ("Config.in", "external.desc"))
        infrastructure = normalize(
            {
                "files": [content(path) for path in common],
                "globals": {
                    name: value
                    for name, value in globals_data.items()
                    if name not in _ACCUMULATOR_GLOBALS
                },
                "config": cls.global_config(config),
                "overrides": overrides,
                "source_hash": (
                    source.parent.name
                    if _SHA256_RE.fullmatch(source.parent.name)
                    else None
                ),
            }
        )
        return {
            "version": 1,
            "infrastructure": cls.digest(infrastructure),
            "external_mk": (external / "external.mk").read_text(encoding="utf-8"),
            "packages": packages,
        }


class PackageInvalidator:
    @staticmethod
    def read_json(path: Path) -> object:
        with path.open(encoding="utf-8") as source:
            return json.load(source)

    @staticmethod
    def state_paths(board: Path) -> tuple[Path, Path, Path]:
        directory = board / "stamp/orchestration"
        return (
            directory,
            directory / "packages.json",
            directory / "packages.pending.json",
        )

    @staticmethod
    def validate_snapshot(snapshot: object) -> Snapshot:
        if (
            not isinstance(snapshot, dict)
            or type(snapshot.get("version")) is not int
            or snapshot["version"] != 1
            or not isinstance(snapshot.get("infrastructure"), str)
            or not _SHA256_RE.fullmatch(snapshot["infrastructure"])
            or not isinstance(snapshot.get("external_mk"), str)
            or not isinstance(snapshot.get("packages"), dict)
            or not snapshot["packages"]
        ):
            raise ValueError("invalid package state snapshot")
        for name, package in snapshot["packages"].items():
            if (
                not isinstance(name, str)
                or not _NAME_RE.fullmatch(name)
                or not isinstance(package, dict)
                or not isinstance(package.get("virtual"), bool)
                or not isinstance(package.get("conservative"), bool)
                or not isinstance(package.get("identity"), str)
                or not _SHA256_RE.fullmatch(package["identity"])
                or not isinstance(package.get("dependencies"), list)
                or not all(
                    isinstance(dep, str) and dep in snapshot["packages"]
                    for dep in package["dependencies"]
                )
                or not isinstance(package.get("build_dirs"), list)
                or (not package["virtual"] and not package["build_dirs"])
                or not all(
                    isinstance(path, str)
                    and path.startswith("build/")
                    and _PACKAGE_DIR_RE.fullmatch(path)
                    for path in package["build_dirs"]
                )
            ):
                raise ValueError(f"invalid package state for {name}")
        return cast(Snapshot, snapshot)

    @classmethod
    def read_journal(cls, path: Path) -> Journal:
        journal = cls.read_json(path)
        if (
            not isinstance(journal, dict)
            or type(journal.get("version")) is not int
            or journal["version"] != 1
            or journal.get("phase") not in ("invalidating", "prepared")
            or not isinstance(journal.get("dirty"), list)
            or not all(
                isinstance(name, str) and _NAME_RE.fullmatch(name)
                for name in journal["dirty"]
            )
            or not isinstance(journal.get("paths"), list)
            or not all(
                isinstance(item, str) and _PACKAGE_DIR_RE.fullmatch(item)
                for item in journal["paths"]
            )
            or (journal["phase"] == "invalidating" and not journal["dirty"])
        ):
            raise ValueError(f"invalid package invalidation journal: {path}")
        cls.validate_snapshot(journal.get("snapshot"))
        return cast(Journal, journal)

    @staticmethod
    def include_layout(text: str) -> bool:
        if "\0" in text:
            return False
        includes = 0
        for raw_line in text.splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            if not line.startswith("include "):
                return False
            includes += 1
            expression = line.removeprefix("include ").replace(
                "$(BR2_EXTERNAL_PUU_PATH)/package/*/*.mk", "\0"
            )
            expression = re.sub(r"\$\((?:sort|wildcard|filter-out)\s+", "(", expression)
            if "\0" not in expression or not re.fullmatch(r"[\x00(),\s]+", expression):
                return False
        return includes > 0

    @staticmethod
    def board_path(board: Path, relative: str) -> Path:
        if not _PACKAGE_DIR_RE.fullmatch(relative) or relative == "build/buildroot-config":
            raise ValueError(f"not a board-owned package directory: {relative}")
        result = board / relative
        if result.parent.is_symlink() or result.is_symlink():
            raise ValueError(f"refusing a symlinked package directory: {result}")
        return result

    @staticmethod
    def cached_packages(board: Path) -> bool:
        packages = board / "per-package"
        return (
            (packages.is_dir() and any(packages.iterdir()))
            or any(
                path.parent.name != "buildroot-config"
                for path in (board / "build").glob("*/.stamp_*")
            )
            or any(
                path.is_file() or path.is_symlink()
                for name in ("target", "host")
                for path in (board / name).rglob("*")
            )
        )

    @classmethod
    def plan(
        cls,
        board: Path,
        current: Snapshot,
        baseline: Snapshot | None,
        journal: Journal | None,
    ) -> tuple[set[str], set[str]]:
        reference = baseline
        snapshots = [current]
        if baseline is not None:
            snapshots.append(baseline)
        if journal is not None:
            snapshots.append(journal["snapshot"])
            if journal["phase"] == "prepared":
                reference = journal["snapshot"]
        for snap in snapshots:
            if snap["infrastructure"] != current["infrastructure"]:
                raise ValueError(
                    "build infrastructure or toolchain changed; targeted invalidation is not sufficient"
                )
            if snap["external_mk"] != current["external_mk"] and not (
                cls.include_layout(snap["external_mk"])
                and cls.include_layout(current["external_mk"])
            ):
                raise ValueError(
                    "unclassified external.mk change; refusing to reuse cached packages"
                )
        previous: dict[str, Package] = reference["packages"] if reference else {}
        packages = current["packages"]
        dirty = {name for name, package in packages.items() if previous.get(name) != package}
        dirty.update(name for name in previous if name not in packages)
        paths: set[str] = set()
        if journal is not None and journal["phase"] == "invalidating":
            dirty.update(journal["dirty"])
            paths.update(journal["paths"])
        if not dirty:
            return dirty, paths
        reverse: defaultdict[str, set[str]] = defaultdict(set)
        for snap in snapshots:
            for name, package in snap["packages"].items():
                for dependency in package["dependencies"]:
                    reverse[dependency].add(name)
        queue = list(dirty)
        while queue:
            for consumer in reverse.get(queue.pop(), ()):
                if consumer not in dirty:
                    dirty.add(consumer)
                    queue.append(consumer)
        for name in dirty:
            paths.add(f"per-package/{name}")
            for snap in snapshots:
                cached = snap["packages"].get(name)
                if cached is not None:
                    paths.update(cached["build_dirs"])
        for relative in paths:
            cls.board_path(board, relative)
        return dirty, paths

    @classmethod
    def prepare(
        cls, board: Path, current: Snapshot, *, readonly: bool = False
    ) -> None:
        directory, baseline_path, journal_path = cls.state_paths(board)
        cls.validate_snapshot(current)
        baseline = (
            cls.validate_snapshot(cls.read_json(baseline_path))
            if baseline_path.exists() else None
        )
        journal = cls.read_journal(journal_path) if journal_path.exists() else None
        if baseline is None and journal is None and cls.cached_packages(board):
            raise ValueError(
                "cached packages have no verified package metadata; run a clean build first"
            )
        dirty, paths = cls.plan(board, current, baseline, journal)
        cached = sorted(
            name
            for name in dirty
            if (board / "per-package" / name).exists()
            or any(
                cls.board_path(board, rel).exists()
                for snap in (baseline, current, journal["snapshot"] if journal else None)
                if snap is not None and name in snap["packages"]
                for rel in snap["packages"][name]["build_dirs"]
            )
        )
        if readonly:
            print(
                json.dumps(
                    {
                        "dirty": sorted(dirty),
                        "cached": cached,
                        "paths": sorted(paths),
                    },
                    sort_keys=True,
                )
            )
            return
        BuildState.write_json(directory / "packages.next.json", current)
        if not dirty and journal is None:
            return
        if dirty:
            if cached:
                print(
                    f"{board.name}: invalidating {len(cached)} cached packages: {' '.join(cached)}",
                    flush=True,
                )
            pending: Journal = {
                "version": 1,
                "phase": "invalidating",
                "snapshot": current,
                "dirty": sorted(dirty),
                "paths": sorted(paths),
            }
            BuildState.write_json(journal_path, pending)
            (directory / "build.json").unlink(missing_ok=True)
            for relative in sorted(paths):
                path = cls.board_path(board, relative)
                if path.exists():
                    shutil.rmtree(path)
            for sync_target in (board / "build", board / "per-package", board):
                if sync_target.exists():
                    BuildState.sync_directory(sync_target)
            pending["phase"] = "prepared"
            BuildState.write_json(journal_path, pending)
        elif journal is not None:
            journal["snapshot"] = current
            BuildState.write_json(journal_path, journal)
            (directory / "build.json").unlink(missing_ok=True)

    @classmethod
    def assemble(cls, board: Path) -> None:
        directory, _, journal_path = cls.state_paths(board)
        current = cls.validate_snapshot(cls.read_json(directory / "packages.next.json"))
        if journal_path.exists():
            journal = cls.read_journal(journal_path)
            if journal["phase"] != "prepared" or journal["snapshot"] != current:
                raise ValueError(
                    "package invalidation must finish before aggregate assembly"
                )
        else:
            BuildState.write_json(
                journal_path,
                {
                    "version": 1,
                    "phase": "prepared",
                    "snapshot": current,
                    "dirty": [],
                    "paths": [],
                },
            )
        aggregates = (board / "target", board / "host")
        for path in aggregates:
            if path.is_symlink() or (path.exists() and not path.is_dir()):
                raise ValueError(f"invalid aggregate directory: {path}")
        (directory / "build.json").unlink(missing_ok=True)
        for path in aggregates:
            if path.exists():
                shutil.rmtree(path)
        BuildState.sync_directory(board)

    @classmethod
    def commit(cls, board: Path, current: Snapshot) -> None:
        directory, baseline_path, journal_path = cls.state_paths(board)
        next_path = directory / "packages.next.json"
        info = next_path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError(f"invalid staged package snapshot: {next_path}")
        expected = cls.validate_snapshot(cls.read_json(next_path))
        cls.validate_snapshot(current)
        if current != expected:
            raise ValueError(
                "package inputs changed during the build; not recording success"
            )
        if journal_path.exists():
            journal = cls.read_journal(journal_path)
            if journal["phase"] != "prepared" or journal["snapshot"] != current:
                raise ValueError("package invalidation is not ready to commit")
        next_path.replace(baseline_path)
        BuildState.sync_directory(directory)
        journal_path.unlink(missing_ok=True)
        BuildState.sync_directory(directory)


class PackageStateCli:
    @staticmethod
    def run(argv: Sequence[str] | None = None) -> int:
        parser = argparse.ArgumentParser()
        subparsers = parser.add_subparsers(dest="command", required=True)

        snapshot_parser = subparsers.add_parser("snapshot")
        for name in ("root", "board", "source", "output"):
            snapshot_parser.add_argument(f"--{name}", type=Path, required=True)
        snapshot_parser.add_argument("make_args", nargs=argparse.REMAINDER)

        for name in ("prepare", "plan", "commit"):
            cmd_parser = subparsers.add_parser(name)
            cmd_parser.add_argument("--root", required=True, type=Path)
            cmd_parser.add_argument("--board", required=True, type=Path)
            cmd_parser.add_argument("--source", required=True, type=Path)
            cmd_parser.add_argument("make_args", nargs=argparse.REMAINDER)

        assemble_parser = subparsers.add_parser("assemble")
        assemble_parser.add_argument("--board", required=True, type=Path)

        args = parser.parse_args(argv)
        board = args.board.resolve()
        if not board.is_dir() or not (board / ".config").is_file():
            parser.error("board must be an existing configured Buildroot output")
        try:
            if args.command == "assemble":
                PackageInvalidator.assemble(board)
            else:
                make_args = (
                    args.make_args[1:]
                    if args.make_args[:1] == ["--"]
                    else args.make_args
                )
                snapshot = PackageCollector.collect(
                    args.root.resolve(), board, args.source.resolve(), make_args
                )
                if args.command == "snapshot":
                    BuildState.write_json(args.output, snapshot, indent=2)
                elif args.command == "commit":
                    PackageInvalidator.commit(board, snapshot)
                else:
                    PackageInvalidator.prepare(
                        board, snapshot, readonly=args.command == "plan"
                    )
        except (
            OSError,
            ValueError,
            KeyError,
            subprocess.CalledProcessError,
        ) as error:
            print(f"package-state: {error}", file=sys.stderr)
            return 1
        return 0


if __name__ == "__main__":
    raise SystemExit(PackageStateCli.run())
