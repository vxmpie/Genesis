from __future__ import annotations

import json
import re
import zipfile
from datetime import datetime
from pathlib import Path
from typing import Any

from backend.core.events import add_event
from backend.services.bridge_sync import redact_secrets
from backend.services.discord_roblox import DEFAULT_LIVE_SPTS_DIR

# --- Constants ---
REPO_ROOT = Path(__file__).resolve().parents[3]
DASHBOARD_DIR = REPO_ROOT / "Dashboard"
BRIDGE_GENESIS_DIR = Path(r"G:\My Drive\AGY-Bridge\General\Genesis")
DEFAULT_BACKUPS_DIR = BRIDGE_GENESIS_DIR / "98_BACKUPS"
LIVE_SPTS_DIR = DEFAULT_LIVE_SPTS_DIR

SNAPSHOT_PREFIX = "genesis_dr_"
SNAPSHOT_GLOB = "genesis_dr_*.zip"
DEFAULT_KEEP_COUNT = 7
REDACTED_PLACEHOLDER = "[REDACTED]"

_SECRET_KEY_SUBSTRINGS: tuple[str, ...] = (
    "token",
    "webhook",
    "pin_hash",
    "salt",
    "secret",
    "password",
    "api_key",
    "apikey",
    "heartbeat_url",
)
_VERIFY_WEBHOOK_RE = re.compile(
    r"https://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/[^\s\"'<>\)]+",
    re.IGNORECASE,
)
_VERIFY_PREFIX_RE = re.compile(
    r"\b(?:ghp_|AIza|sk-|sbp_|figd_|rk_(?:live|test)_|sk_(?:live|test)_|pk_(?:live|test)_)[A-Za-z0-9_\-\.]{4,}"
)
_VERIFY_JSON_KEY_RE = re.compile(
    r'(?i)"(?:discord_bot_token|pin_hash|salt|ngrok_authtoken|[A-Za-z0-9_.\-]*(?:token|api_?key|secret|password|webhook(?:_url)?))"\s*:\s*"([^"]*)"'
)


# --- Secret Scrubbing & Verification ---
def _is_secret_key(key: str) -> bool:
    low = key.lower()
    return any(sub in low for sub in _SECRET_KEY_SUBSTRINGS)


def _scrub_json_value(value: Any, raw_secrets: set[str], ext: str) -> tuple[Any, int]:
    if isinstance(value, dict):
        redacted_count = 0
        out: dict[str, Any] = {}
        for k, v in value.items():
            key_str = str(k)
            if _is_secret_key(key_str) and isinstance(v, str) and v.strip():
                if v.strip() != REDACTED_PLACEHOLDER and v.strip() != "[REDACTED_WEBHOOK]":
                    raw_secrets.add(v)
                    redacted_count += 1
                out[k] = REDACTED_PLACEHOLDER
                continue
            cleaned, sub_count = _scrub_json_value(v, raw_secrets, ext)
            out[k] = cleaned
            redacted_count += sub_count
        return out, redacted_count
    if isinstance(value, list):
        redacted_count = 0
        items: list[Any] = []
        for item in value:
            cleaned, sub_count = _scrub_json_value(item, raw_secrets, ext)
            items.append(cleaned)
            redacted_count += sub_count
        return items, redacted_count
    if isinstance(value, str):
        cleaned = redact_secrets(value, ext="")
        return cleaned, (1 if cleaned != value else 0)
    return value, 0


def _redact_file_content(raw_text: str, ext: str, raw_secrets: set[str]) -> tuple[str, int]:
    ext_low = ext.lower()
    if ext_low == ".json":
        try:
            parsed = json.loads(raw_text)
        except (ValueError, json.JSONDecodeError):
            red = redact_secrets(raw_text, ".json")
            return red, (1 if red != raw_text else 0)
        scrubbed, count = _scrub_json_value(parsed, raw_secrets, ".json")
        serialized = json.dumps(scrubbed, indent=2, ensure_ascii=False)
        final_text = redact_secrets(serialized, ".json")
        return final_text, count
    red = redact_secrets(raw_text, ext_low)
    return red, (1 if red != raw_text else 0)


def _assert_zip_secret_free(zip_path: Path, raw_secrets: set[str]) -> None:
    leaks: list[str] = []
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            text = zf.read(info.filename).decode("utf-8", errors="replace")
            for secret in raw_secrets:
                if secret and secret not in (REDACTED_PLACEHOLDER, "[REDACTED_WEBHOOK]") and secret in text:
                    leaks.append(f"{info.filename}:raw_secret")
                    break
            if _VERIFY_WEBHOOK_RE.search(text):
                leaks.append(f"{info.filename}:webhook_url")
            if _VERIFY_PREFIX_RE.search(text):
                leaks.append(f"{info.filename}:token_prefix")
            if info.filename.lower().endswith(".json"):
                for match in _VERIFY_JSON_KEY_RE.finditer(text):
                    val = match.group(1)
                    if val and val not in (REDACTED_PLACEHOLDER, "[REDACTED_WEBHOOK]"):
                        leaks.append(f"{info.filename}:json_secret_value")
                        break
    if leaks:
        raise RuntimeError(f"DR snapshot redaction check failed: {', '.join(leaks)}")


# --- Source Collection & Rotation ---
def _collect_backup_sources() -> list[tuple[Path, str]]:
    roblox_doc_local = REPO_ROOT / "Roblox" / "docs" / "PROJECT_STATE.md"
    roblox_doc_bridge = BRIDGE_GENESIS_DIR / "00_STATE" / "ROBLOX_PROJECT_STATE.md"
    roblox_doc = roblox_doc_local if roblox_doc_local.is_file() else roblox_doc_bridge

    sources: list[tuple[Path, str]] = [
        (DASHBOARD_DIR / "config.json", "Dashboard/config.json"),
        (DASHBOARD_DIR / "data" / "discord" / "station.json", "Dashboard/data/discord/station.json"),
        (DASHBOARD_DIR / "data" / "discord" / "commands.json", "Dashboard/data/discord/commands.json"),
        (DASHBOARD_DIR / "data" / "discord" / "feeds.json", "Dashboard/data/discord/feeds.json"),
        (REPO_ROOT / "docs" / "PROJECT_STATE.md", "docs/PROJECT_STATE.md"),
        (roblox_doc, "docs/ROBLOX_PROJECT_STATE.md"),
        (LIVE_SPTS_DIR / "spts_growth_history.json", "01_LIVE_SPTS/spts_growth_history.json"),
        (LIVE_SPTS_DIR / "delta_key_state.json", "01_LIVE_SPTS/delta_key_state.json"),
    ]

    settings_dir = LIVE_SPTS_DIR / "settings" / "SPTS"
    if settings_dir.is_dir():
        for item in sorted(settings_dir.glob("*.json")):
            if item.is_file():
                sources.append((item, f"01_LIVE_SPTS/settings/SPTS/{item.name}"))
    return sources


def _rotate_snapshots(target_dir: Path, keep: int) -> list[str]:
    keep_limit = max(1, int(keep))
    snapshots = sorted(
        (p for p in target_dir.glob(SNAPSHOT_GLOB) if p.is_file()),
        key=lambda p: (p.stat().st_mtime, p.name),
        reverse=True,
    )
    pruned: list[str] = []
    for old_zip in snapshots[keep_limit:]:
        try:
            old_zip.unlink()
            pruned.append(old_zip.name)
        except OSError:
            continue
    return pruned


def _next_snapshot_path(target_dir: Path, now: datetime | None = None) -> Path:
    stamp = (now or datetime.now()).strftime("%Y%m%d_%H%M%S")
    candidate = target_dir / f"{SNAPSHOT_PREFIX}{stamp}.zip"
    if not candidate.exists():
        return candidate
    idx = 1
    while True:
        alt = target_dir / f"{SNAPSHOT_PREFIX}{stamp}_{idx}.zip"
        if not alt.exists():
            return alt
        idx += 1


# --- Public API ---
def create_dr_snapshot(
    dest_dir: Path | None = None,
    keep: int = DEFAULT_KEEP_COUNT,
    sources: list[tuple[Path, str]] | None = None,
) -> dict[str, Any]:
    target_dir = Path(dest_dir) if dest_dir is not None else DEFAULT_BACKUPS_DIR
    target_dir.mkdir(parents=True, exist_ok=True)
    zip_path = _next_snapshot_path(target_dir)

    source_list = sources if sources is not None else _collect_backup_sources()
    raw_secrets: set[str] = set()
    entries: list[str] = []
    missing: list[str] = []
    total_redacted = 0

    try:
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for src_path, arc_name in source_list:
                if not src_path.is_file():
                    missing.append(arc_name)
                    continue
                raw_text = src_path.read_text(encoding="utf-8", errors="replace")
                redacted_text, count = _redact_file_content(raw_text, src_path.suffix, raw_secrets)
                total_redacted += count
                zf.writestr(arc_name, redacted_text.encode("utf-8"))
                entries.append(arc_name)
        _assert_zip_secret_free(zip_path, raw_secrets)
    except Exception:
        if zip_path.exists():
            try:
                zip_path.unlink()
            except OSError:
                pass
        raise

    pruned = _rotate_snapshots(target_dir, keep)
    kept_count = sum(1 for p in target_dir.glob(SNAPSHOT_GLOB) if p.is_file())
    size_bytes = zip_path.stat().st_size
    add_event(
        "system",
        f"DR snapshot created: {zip_path.name} ({len(entries)} files, {size_bytes}B, redacted={total_redacted}, pruned={len(pruned)})",
    )
    return {
        "ok": True,
        "path": str(zip_path),
        "filename": zip_path.name,
        "size_bytes": size_bytes,
        "entry_count": len(entries),
        "entries": entries,
        "missing": missing,
        "redacted_count": total_redacted,
        "verified_clean": True,
        "pruned": pruned,
        "kept_count": kept_count,
    }
