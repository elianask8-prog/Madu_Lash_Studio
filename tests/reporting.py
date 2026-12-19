"""Incremental, credential-scrubbed report for the local final validation."""
from __future__ import annotations

import json
import re
import traceback
from datetime import datetime, timezone
from pathlib import Path

REPORT_PATH = Path(__file__).resolve().parent / "artifacts" / "latest-validation.json"
_report: dict = {}
_redactions: list[str] = []


def _now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _save() -> None:
    REPORT_PATH.parent.mkdir(parents=True, exist_ok=True)
    temporary = REPORT_PATH.with_suffix(".json.tmp")
    temporary.write_text(json.dumps(_report, ensure_ascii=False, indent=2), encoding="utf-8")
    temporary.replace(REPORT_PATH)


def start(secrets: list[str]) -> None:
    global _report, _redactions
    _redactions = sorted({value for value in secrets if value}, key=len, reverse=True)
    _report = {
        "started_utc": _now(),
        "status": "running",
        "target": "madu-agenda-teste",
        "steps": [],
    }
    _save()


def stage(name: str) -> None:
    _report["current_stage"] = name
    _save()


def add_redactions(secrets: list[str]) -> None:
    global _redactions
    _redactions = sorted(set(_redactions).union(value for value in secrets if value), key=len, reverse=True)


def passed(name: str, detail: str | None = None) -> None:
    item = {"name": name, "status": "passed", "time_utc": _now()}
    if detail:
        item["detail"] = _scrub(detail)
    _report["steps"].append(item)
    _save()


def failed(name: str, exc: BaseException) -> None:
    frames = traceback.extract_tb(exc.__traceback__)
    location = None
    if frames:
        frame = frames[-1]
        location = {"file": Path(frame.filename).name, "line": frame.lineno}
    detail = str(exc)
    state = getattr(exc, "sqlstate", None)
    item = {
        "name": name,
        "status": "failed",
        "time_utc": _now(),
        "error_type": type(exc).__name__,
        "detail": _scrub(detail)[:1600],
        "location": location,
    }
    if state:
        item["sqlstate"] = str(state)
    _report["steps"].append(item)
    _report["status"] = "failed"
    _save()


def finish(status: str, summary: dict | None = None) -> None:
    if _report.get("status") == "failed" and status == "passed":
        status = "failed"
    _report["status"] = status
    _report["finished_utc"] = _now()
    _report.pop("current_stage", None)
    if summary is not None:
        _report["summary"] = summary
    _save()


def has_failure() -> bool:
    return any(step.get("status") == "failed" for step in _report.get("steps", []))


def _scrub(value: str) -> str:
    result = value
    for secret in _redactions:
        result = result.replace(secret, "[REDACTED]")
    result = re.sub(r"eyJ[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", "[REDACTED_JWT]", result)
    result = re.sub(r"sb_(?:secret|publishable)_[A-Za-z0-9_-]+", "[REDACTED_KEY]", result)
    result = re.sub(r"(?i)(postgres(?:ql)?://)[^\s'\"]+", r"\1[REDACTED]", result)
    result = re.sub(r"(?i)(password|passwd|token|api[_-]?key)(\s*[:=]\s*)[^\s,;]+", r"\1\2[REDACTED]", result)
    return result.replace("\x00", "")
