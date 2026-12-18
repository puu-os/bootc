# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) Opinsys Oy 2026

from collections.abc import Mapping
from io import BytesIO
from itertools import pairwise
import json
import math
import os
from pathlib import Path
import re
import selectors
import stat
import subprocess
import tempfile
import time
from typing import Literal, NoReturn, TypeGuard, TypedDict, cast
STATUS_PATH = Path("/run/puu-firstboot/status.json")
COMPLETION_PATH = Path("/var/lib/puu/firstboot/completed.json")
ENROLLMENT_PATH = Path("/var/lib/puu/firstboot/enrolled.json")
IDENTITY_PATH = Path("/var/lib/puu/identity.json")
IDENTITY_FAILED_PATH = IDENTITY_PATH.with_name("identity-failed.json")
BOOT_ID_PATH = Path("/proc/sys/kernel/random/boot_id")
MACHINE_ID_PATH = Path("/etc/machine-id")
CMDLINE_PATH = Path("/proc/cmdline")
MAX_BYTES = 1024 * 1024
STATUS_TTL = 180
CORE_UNITS = (
    "puu-firstboot-homectl.service",
    "k3s.service",
    "postgresql.service",
    "puu-postgresql.service",
    "puu-k3s-addons.service",
    "avahi-daemon.service",
)


class Enrollment(TypedDict):
    schema: Literal[1]
    machine_id: str
    enrolled_at: float


StepState = Literal["pending", "running", "done", "error"]


class Step(TypedDict):
    id: str
    label: str
    state: StepState
    detail: str


class Status(TypedDict):
    schema: Literal[1]
    boot_id: str
    updated_at: float
    complete: bool
    stage: str
    message: str
    details: list[str]
    steps: list[Step]

def is_live() -> bool:
    return b"puu.live" in CMDLINE_PATH.read_bytes().split()


def boot_id() -> str:
    value = BOOT_ID_PATH.read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", value):
        raise ValueError("Invalid boot identity")
    return value


def machine_id() -> str:
    value = MACHINE_ID_PATH.read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[0-9a-f]{32}", value) or value == "0" * 32:
        raise ValueError("Invalid machine identity")
    return value


def reject_constant(value: str) -> NoReturn:
    raise ValueError("Non-finite JSON number")


def decode_json(data: bytes | str) -> object:
    if isinstance(data, bytes):
        data = data.decode("utf-8")
    try:
        return json.loads(data, parse_constant=reject_constant)
    except (json.JSONDecodeError, RecursionError, ValueError) as error:
        raise ValueError(f"Invalid JSON: {error}") from error


def read_object(path: Path) -> dict[str, object]:
    def opener(name: str, flags: int) -> int:
        return os.open(name, flags | os.O_NOFOLLOW | os.O_NONBLOCK)

    with open(path, "rb", opener=opener) as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or (info.st_uid != 0 and not os.environ.get("PUU_TEST")):
            raise ValueError("Unsafe record")
        if info.st_size > MAX_BYTES:
            raise ValueError("Record too large")
        data = stream.read(info.st_size + 1)
    if len(data) != info.st_size:
        raise ValueError("Record size changed while reading")
    value = decode_json(data)
    if not isinstance(value, dict):
        raise ValueError("Expected a JSON object")
    return value


def read_record(path: Path) -> dict[str, object]:
    value = read_object(path)
    if type(value.get("schema")) is not int or value["schema"] != 1:
        raise ValueError("Invalid record schema")
    return value


def valid_timestamp(value: object) -> TypeGuard[float]:
    return type(value) in (int, float) and 0 < value < 1e12 and math.isfinite(value)


def secure_parent(path: Path, missing_ok: bool = False) -> bool:
    try:
        info = path.parent.lstat()
    except FileNotFoundError:
        if missing_ok:
            return False
        raise
    if not stat.S_ISDIR(info.st_mode) or (info.st_uid != 0 and not os.environ.get("PUU_TEST")):
        raise ValueError("Unsafe setup directory")
    return True


def pending_identity() -> bool:
    if not secure_parent(IDENTITY_PATH, missing_ok=True):
        return False
    try:
        info = IDENTITY_PATH.lstat()
    except FileNotFoundError:
        return False
    if not stat.S_ISREG(info.st_mode) or (info.st_uid != 0 and not os.environ.get("PUU_TEST")):
        raise ValueError("Unsafe pending identity")
    return True


def read_enrollment(current_machine: bool = True) -> Enrollment | None:
    if not secure_parent(ENROLLMENT_PATH, missing_ok=True):
        return None
    try:
        value = read_record(ENROLLMENT_PATH)
    except FileNotFoundError:
        return None
    identifier = value.get("machine_id")
    if not isinstance(identifier, str) or not re.fullmatch(r"[0-9a-f]{32}", identifier) or identifier == "0" * 32:
        raise ValueError("Invalid enrollment identity")
    if not valid_timestamp(value.get("enrolled_at")):
        raise ValueError("Invalid enrollment timestamp")
    if current_machine and identifier != machine_id():
        raise ValueError("Enrollment belongs to another machine")
    return cast(Enrollment, value)


def setup_required() -> bool:
    pending = pending_identity()
    enrollment = read_enrollment(current_machine=not pending)
    return pending or enrollment is not None or IDENTITY_FAILED_PATH.exists()


def verification_valid(value: Mapping[str, object]) -> bool:
    models = value.get("models")
    if not isinstance(models, list):
        return False
    return (
        value.get("verification") == "kubeai"
        and all(isinstance(model, str) and re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]{0,38}[a-z0-9])?", model)
                for model in models)
        and all(left < right for left, right in pairwise(models))
    )


def completion_valid() -> bool:
    try:
        enrollment = read_enrollment()
        if enrollment is None or pending_identity() or IDENTITY_FAILED_PATH.exists():
            return False
        value = read_record(COMPLETION_PATH)
        return (
            value.get("machine_id") == machine_id()
            and verification_valid(value)
            and valid_timestamp(value.get("completed_at"))
            and type(value.get("enrolled_at")) in (int, float)
            and value["enrolled_at"] == enrollment["enrolled_at"]
        )
    except (OSError, ValueError, subprocess.SubprocessError):
        return False


def text(value: object, maximum: int = 512) -> TypeGuard[str]:
    return isinstance(value, str) and len(value) <= maximum and all(c.isprintable() for c in value)


def read_status() -> Status:
    value = read_record(STATUS_PATH)
    if value.get("boot_id") != boot_id():
        raise ValueError("Status belongs to another boot")
    updated = value.get("updated_at")
    if not valid_timestamp(updated) or time.time() - updated < -30:
        raise ValueError("Invalid status timestamp")
    if not value.get("complete") and time.time() - updated > STATUS_TTL:
        raise ValueError("Status is stale")
    if type(value.get("complete")) is not bool:
        raise ValueError("Invalid completion state")
    if not text(value.get("stage"), 64) or not text(value.get("message")):
        raise ValueError("Invalid status text")
    details = value.get("details")
    if not isinstance(details, list) or len(details) > 32 or not all(text(item) for item in details):
        raise ValueError("Invalid status details")
    steps = value.get("steps")
    if not isinstance(steps, list) or not 1 <= len(steps) <= 16:
        raise ValueError("Invalid status steps")
    identifiers = set()
    for step in steps:
        if not isinstance(step, dict):
            raise ValueError("Invalid step")
        if not text(step.get("id"), 64) or not step["id"] or step["id"] in identifiers:
            raise ValueError("Invalid step identity")
        identifiers.add(step["id"])
        if not text(step.get("label"), 128) or not text(step.get("detail")):
            raise ValueError("Invalid step text")
        if step.get("state") not in ("pending", "running", "done", "error"):
            raise ValueError("Invalid step state")
    if value["complete"] and not completion_valid():
        raise ValueError("Completion is not durably verified")
    return cast(Status, value)


def atomic_record(path: Path, value: Mapping[str, object]) -> None:
    if os.geteuid() != 0 and not os.environ.get("PUU_TEST"):
        raise PermissionError("First-boot records require root")
    path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    secure_parent(path)
    data = json.dumps(value, ensure_ascii=True, allow_nan=False).encode("ascii") + b"\n"
    if len(data) > MAX_BYTES:
        raise ValueError("Record too large")
    fd, name = tempfile.mkstemp(prefix=".firstboot-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            os.fchmod(stream.fileno(), 0o644)
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    except BaseException:
        Path(name).unlink(missing_ok=True)
        raise
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def command(arguments: list[str], timeout: float = 15) -> bytes:
    deadline = time.monotonic() + timeout
    with selectors.DefaultSelector() as selector, subprocess.Popen(
        arguments, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
    ) as proc:
        try:
            assert proc.stdout is not None
            selector.register(proc.stdout, selectors.EVENT_READ)
            output = BytesIO()
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not selector.select(remaining):
                    raise TimeoutError("Command timed out")
                chunk = proc.stdout.read1(65536)
                if not chunk:
                    break
                if output.tell() + len(chunk) > MAX_BYTES:
                    raise ValueError("Command response too large")
                output.write(chunk)
            if proc.wait(timeout=max(0, deadline - time.monotonic())):
                raise OSError(f"{arguments[0]} exited with status {proc.returncode}")
            return output.getvalue()
        except subprocess.TimeoutExpired as exc:
            raise TimeoutError("Command timed out") from exc
        finally:
            if proc.poll() is None:
                proc.kill()


def unit_state(unit: str, timeout: float = 5) -> dict[str, str]:
    output = command([
        "systemctl", "show", unit, "--no-pager",
        "--property=LoadState,ActiveState,SubState,Result,ExecMainStatus,ExecMainCode,ExecMainStartTimestampMonotonic,Job",
    ], timeout=timeout).decode("utf-8")
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def unit_completed(value: Mapping[str, str]) -> bool:
    return (
        value.get("LoadState") == "loaded"
        and value.get("ActiveState") == "active"
        and value.get("SubState") == "exited"
        and value.get("Result") == "success"
        and value.get("ExecMainCode") == "1"
        and value.get("ExecMainStatus") == "0"
        and value.get("ExecMainStartTimestampMonotonic", "0").isdigit()
        and int(value["ExecMainStartTimestampMonotonic"]) > 0
    )
