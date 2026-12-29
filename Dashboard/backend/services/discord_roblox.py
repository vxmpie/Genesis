import json
import posixpath
import re
import shlex
import subprocess
import tempfile
import time
from pathlib import Path

from backend.services.mumu_monitor import (
    check_mumu_health,
    find_mumu_adb,
    get_adb_port_for_instance,
)
from backend.services.roblox_watchdog import (
    DELTA_KEY_STATE_REMOTE_PATH,
    SPTS_DIAG_REMOTE_PATH,
    capture_device_screenshot_png,
    read_adb_json_file,
    sync_delta_key_state_to_device,
)

# --- Constants ---
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
WARNETOPIA_DIAG_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/warnetopia_diag.json"
)
PENDING_DELTA_KEY_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/pending_delta_key.txt"
)

_SHORT_NUM_SUFFIXES = ("", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc")
_CONTROL_AND_SHELL_META_RE = re.compile(r"[\x00-\x1f\x7f;&|`$<>\"'\\]")
_MAX_DELTA_KEY_LEN = 256


# --- Formatters & Key Sanitization ---
def format_short_num(val: object) -> str:
    if val is None or isinstance(val, bool):
        return "0"
    if isinstance(val, str):
        cleaned = val.strip().replace(",", "")
        if not cleaned:
            return "0"
        try:
            num = float(cleaned)
        except ValueError:
            return cleaned[:16]
    else:
        try:
            num = float(val)
        except (TypeError, ValueError):
            return "0"

    if num != num or num in (float("inf"), float("-inf")):
        return "0"

    sign = "-" if num < 0 else ""
    abs_num = abs(num)
    if abs_num < 1000:
        if abs_num == int(abs_num):
            return f"{sign}{int(abs_num)}"
        return f"{sign}{abs_num:.1f}"

    idx = 0
    while abs_num >= 1000.0 and idx < len(_SHORT_NUM_SUFFIXES) - 1:
        abs_num /= 1000.0
        idx += 1

    suffix = _SHORT_NUM_SUFFIXES[idx]
    if abs_num >= 100:
        return f"{sign}{abs_num:.0f}{suffix}"
    if abs_num >= 10:
        return f"{sign}{abs_num:.1f}{suffix}"
    return f"{sign}{abs_num:.2f}{suffix}"


def build_ansi_bar(pct: float | int | None, width: int = 10) -> str:
    try:
        raw = float(pct if pct is not None else 0.0)
    except (TypeError, ValueError):
        raw = 0.0
    if raw != raw:
        raw = 0.0
    clamped = max(0.0, min(100.0, raw))
    safe_width = max(4, min(30, int(width)))
    filled = int(round((clamped / 100.0) * safe_width))
    empty = safe_width - filled
    bar = ("=" * filled) + ("-" * empty)

    if clamped >= 80.0:
        color = "\x1b[32m"
    elif clamped >= 40.0:
        color = "\x1b[33m"
    elif clamped >= 15.0:
        color = "\x1b[36m"
    else:
        color = "\x1b[31m"
    return f"{color}[{bar}] {clamped:.0f}%\x1b[0m"


def format_remaining_short(seconds: int | float | None) -> str:
    try:
        sec = int(seconds if seconds is not None else 0)
    except (TypeError, ValueError):
        sec = 0
    if sec <= 0:
        return "0m"
    hours, rem = divmod(sec, 3600)
    mins = rem // 60
    if hours > 0:
        return f"{hours}h {mins}m"
    return f"{mins}m"


def sanitize_delta_key(key_text: object) -> str:
    raw = str(key_text or "")
    cleaned = _CONTROL_AND_SHELL_META_RE.sub("", raw).strip()
    if not cleaned:
        return ""
    if len(cleaned) > _MAX_DELTA_KEY_LEN:
        return ""
    return cleaned


def mask_delta_key(key_text: str) -> str:
    cleaned = str(key_text or "").strip()
    if not cleaned:
        return ""
    if len(cleaned) <= 4:
        return "****"
    return f"****{cleaned[-4:]}"


# --- ADB Resolution Helpers ---
def _resolve_adb_serial(instance_idx: int | None = None) -> tuple[Path | None, str | None]:
    adb = find_mumu_adb()
    if not adb:
        return None, None

    if instance_idx is not None:
        port = get_adb_port_for_instance(int(instance_idx))
        return adb, f"127.0.0.1:{port}"

    health = check_mumu_health()
    devices = health.get("devices", []) if isinstance(health, dict) else []
    if not devices:
        return adb, None

    first = devices[0]
    idx = int(first.get("index") or first.get("instance_index") or 1)
    port = int(first.get("adb_port") or get_adb_port_for_instance(idx))
    return adb, f"127.0.0.1:{port}"


def _ensure_adb_connected(adb: Path, serial: str) -> None:
    try:
        subprocess.run(
            [str(adb), "connect", serial],
            capture_output=True,
            text=True,
            timeout=4,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        pass


def _safe_float(val: object, default: float = 0.0) -> float:
    try:
        num = float(val)  # type: ignore[arg-type]
        return default if num != num else num
    except (TypeError, ValueError):
        return default


def _safe_int(val: object, default: int = 0) -> int:
    try:
        return int(float(val))  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default


def _as_dict(val: object) -> dict:
    return val if isinstance(val, dict) else {}


def _as_list(val: object) -> list:
    return val if isinstance(val, list) else []


def _parse_delta_key_dict(
    key_raw: dict | None,
    serial: str | None = None,
    now_ts: float | None = None,
    warn_minutes: int = 45,
) -> dict:
    now = float(now_ts if now_ts is not None else time.time())
    if not isinstance(key_raw, dict) or not key_raw:
        return {
            "tracked": False,
            "state": "untracked",
            "remaining_sec": None,
            "short_text": "Untracked",
            "expires_at": 0,
            "renewed_at": 0,
            "source": "none",
            "serial": serial,
        }

    renewed_at = _safe_int(key_raw.get("renewedAt") or key_raw.get("renewed_at"), 0)
    duration_sec = max(3600, _safe_int(key_raw.get("durationSec") or key_raw.get("duration_sec"), 86400))
    expires_at = _safe_int(key_raw.get("expiresAt") or key_raw.get("expires_at"), 0)
    if renewed_at > 0 and expires_at <= 0:
        expires_at = renewed_at + duration_sec

    if expires_at <= 0:
        return {
            "tracked": False,
            "state": "untracked",
            "remaining_sec": None,
            "short_text": "Untracked",
            "expires_at": 0,
            "renewed_at": renewed_at,
            "source": str(key_raw.get("source") or "device_state"),
            "serial": serial,
        }

    remaining_sec = int(expires_at - now)
    warn_buffer = max(5, int(warn_minutes)) * 60
    lock_buffer = 30 * 60
    if remaining_sec <= 0:
        state = "expired"
    elif remaining_sec <= lock_buffer:
        state = "locked"
    elif remaining_sec <= warn_buffer:
        state = "warning"
    else:
        state = "armed"

    return {
        "tracked": True,
        "state": state,
        "remaining_sec": remaining_sec,
        "short_text": format_remaining_short(remaining_sec) if remaining_sec > 0 else "Expired",
        "expires_at": expires_at,
        "renewed_at": renewed_at,
        "source": str(key_raw.get("source") or "device_state"),
        "serial": serial,
    }


def _extract_top_yields(blitz_raw: object) -> list[str]:
    if isinstance(blitz_raw, list):
        zone_rows = [
            item
            for item in blitz_raw
            if isinstance(item, dict) and ("zoneId" in item or "shardsPerHr" in item)
        ]
        if zone_rows:
            sorted_rows = sorted(
                zone_rows,
                key=lambda r: _safe_float(r.get("shardsPerHr"), 0.0),
                reverse=True,
            )
            out: list[str] = []
            for row in sorted_rows[:3]:
                z_id = row.get("zoneId")
                sph = _safe_float(row.get("shardsPerHr"), 0.0)
                resp = _safe_float(row.get("waveRespawnSec"), 0.0)
                z_label = f"Z{z_id}" if z_id not in (None, "") else "Z?"
                line = f"{z_label}: {format_short_num(sph)}/h"
                if resp > 0:
                    line += f" ({resp:.1f}s)"
                out.append(line)
            return out

        out_generic: list[str] = []
        for item in blitz_raw[:3]:
            if isinstance(item, dict):
                label = str(item.get("name") or item.get("label") or item.get("stat") or "Yield")
                val = item.get("summary") or item.get("rate") or item.get("value") or ""
                out_generic.append(f"{label}: {val}".strip(": "))
            elif isinstance(item, str) and item.strip():
                out_generic.append(item.strip()[:80])
        return out_generic

    if isinstance(blitz_raw, dict):
        top = blitz_raw.get("top") or blitz_raw.get("items") or blitz_raw.get("summary")
        if isinstance(top, list):
            return _extract_top_yields(top)
        if isinstance(top, str) and top.strip():
            return [top.strip()[:120]]
        lines: list[str] = []
        for key in ("bestFs", "bestBt", "bestPp", "bestTokens", "bestShards"):
            entry = blitz_raw.get(key)
            if isinstance(entry, dict):
                lbl = str(entry.get("name") or entry.get("label") or key)
                rate = entry.get("rateText") or format_short_num(entry.get("rate"))
                lines.append(f"{lbl}: {rate}")
            elif isinstance(entry, str) and entry.strip():
                lines.append(f"{key}: {entry.strip()[:60]}")
        return lines[:3]
    return []


def _extract_top_shard_rate_short(blitz_raw: object) -> str:
    if isinstance(blitz_raw, list):
        zone_rows = [
            item
            for item in blitz_raw
            if isinstance(item, dict) and _safe_float(item.get("shardsPerHr"), 0.0) > 0
        ]
        if zone_rows:
            best = max(zone_rows, key=lambda r: _safe_float(r.get("shardsPerHr"), 0.0))
            return format_short_num(_safe_float(best.get("shardsPerHr"), 0.0))
    return ""


def _format_next_breakpoint(bt_ladder: dict, eta: dict) -> str:
    bp = bt_ladder.get("nextBreakpoint")
    if isinstance(bp, dict):
        label = str(bp.get("label") or bp.get("stat") or "Next Tier").strip()
        pct = max(0.0, min(100.0, _safe_float(bp.get("progressPct"), 0.0)))
        jump = _safe_float(bp.get("jumpMult"), 0.0)
        if jump > 0:
            return f"{label} ({pct:.0f}% | x{format_short_num(jump)})"[:64]
        return f"{label} ({pct:.0f}%)"[:64]
    if isinstance(bp, str) and bp.strip():
        return bp.strip()[:64]
    for fallback_key in ("currentStep", "summaryText"):
        val = bt_ladder.get(fallback_key)
        if isinstance(val, str) and val.strip():
            return val.strip()[:64]
    eta_target = eta.get("nextTarget")
    if isinstance(eta_target, str) and eta_target.strip():
        return eta_target.strip()[:64]
    return "-"


# --- Live Snapshot Builders ---
def get_live_delta_key_snapshot(instance_idx: int | None = None) -> dict:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return _parse_delta_key_dict(None, serial=serial)

    _ensure_adb_connected(adb, serial)
    raw = read_adb_json_file(adb, serial, DELTA_KEY_STATE_REMOTE_PATH)
    return _parse_delta_key_dict(raw, serial=serial)


def get_live_spts_snapshot(instance_idx: int | None = None) -> dict:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {
            "online": False,
            "serial": serial,
            "version": "offline",
            "rank": "Offline",
            "tp": "0",
            "fs": "0",
            "bt": "0",
            "pp": "0",
            "tokens": "0",
            "shards": "0",
            "mode": "Offline",
            "zone": "-",
            "doing": "MuMu not running",
            "kills_hr": "0",
            "shards_hr": "0",
            "fs_hr": "0",
            "active_quest": "None",
            "eta_text": "-",
            "progress_pct": 0.0,
            "next_bp": "-",
            "guardian_m1": "Off",
            "guardian_m2": "Off",
            "power_sense": "Off",
            "time_coins": "0",
            "time_coins_num": 0,
            "x2_owned": False,
            "x2_shortfall": 799,
            "delta_key": _parse_delta_key_dict(None, serial=serial),
            "fps": 0,
            "ram_mb": 0.0,
            "remotes_min": 0.0,
            "deaths": 0,
            "stealth": False,
            "watchdog_status": "OFFLINE",
            "update_guard_paused": False,
            "place_version": 0,
            "spts_hud_rate_str": "OFFLINE",
            "top_yields": [],
            "updated_at": "",
        }

    _ensure_adb_connected(adb, serial)
    diag = read_adb_json_file(adb, serial, SPTS_DIAG_REMOTE_PATH)
    key_file = read_adb_json_file(adb, serial, DELTA_KEY_STATE_REMOTE_PATH)

    if not isinstance(diag, dict):
        key_snap = _parse_delta_key_dict(key_file, serial=serial)
        return {
            "online": False,
            "serial": serial,
            "version": "unknown",
            "rank": "Unavailable",
            "tp": "0",
            "fs": "0",
            "bt": "0",
            "pp": "0",
            "tokens": "0",
            "shards": "0",
            "mode": "Idle",
            "zone": "-",
            "doing": "Waiting for spts_diag.json",
            "kills_hr": "0",
            "shards_hr": "0",
            "fs_hr": "0",
            "active_quest": "None",
            "eta_text": "-",
            "progress_pct": 0.0,
            "next_bp": "-",
            "guardian_m1": "Off",
            "guardian_m2": "Off",
            "power_sense": "Off",
            "time_coins": "0",
            "time_coins_num": 0,
            "x2_owned": False,
            "x2_shortfall": 799,
            "delta_key": key_snap,
            "fps": 0,
            "ram_mb": 0.0,
            "remotes_min": 0.0,
            "deaths": 0,
            "stealth": False,
            "watchdog_status": "NO_DIAG",
            "update_guard_paused": False,
            "place_version": 0,
            "spts_hud_rate_str": "NO DIAG",
            "top_yields": [],
            "updated_at": "",
        }

    stats = _as_dict(diag.get("stats"))
    rates = _as_dict(diag.get("rates"))
    quest_raw = diag.get("nextQuestSummary")
    quest = _as_dict(quest_raw)
    quest_str = quest_raw.strip() if isinstance(quest_raw, str) else ""
    eta = _as_dict(diag.get("trainingEta"))
    time_coins_obj = diag.get("timeCoins")
    time_coin_offers = _as_dict(diag.get("timeCoinOffers"))
    guardian_ap = _as_dict(diag.get("guardianAutopilot"))
    v138 = _as_dict(diag.get("v138Live"))
    perf = _as_dict(diag.get("perf"))
    rate_health = _as_dict(diag.get("rateHealth"))
    bt_ladder = _as_dict(diag.get("btLadder"))
    update_guard = _as_dict(diag.get("updateGuard"))
    blitz_raw = diag.get("blitzYield")
    key_embedded = _as_dict(diag.get("deltaKey"))

    key_snap = _parse_delta_key_dict(key_file or key_embedded or None, serial=serial)

    tc_dict = _as_dict(time_coins_obj)
    if time_coin_offers:
        tc_val = time_coin_offers.get("coins")
        if tc_val is None:
            tc_val = tc_dict.get("coins") or tc_dict.get("balance") or tc_dict.get("amount") or 0
    elif isinstance(time_coins_obj, dict):
        tc_val = tc_dict.get("coins") or tc_dict.get("balance") or tc_dict.get("amount") or 0
    else:
        tc_val = time_coins_obj or 0

    time_coins_num = max(0, _safe_int(tc_val, 0))
    x2_entry = _as_dict(tc_dict.get("x2SkillSpeed"))
    x2_owned = bool(
        time_coin_offers.get("x2Owned")
        or tc_dict.get("hasX2SkillSpeed")
        or x2_entry.get("owned")
        or tc_dict.get("x2Owned")
        or tc_dict.get("has2x")
        or tc_dict.get("x2_owned")
        or diag.get("x2Owned")
    )
    if x2_owned:
        x2_shortfall = 0
    elif "x2Shortfall" in time_coin_offers:
        x2_shortfall = max(0, _safe_int(time_coin_offers.get("x2Shortfall"), 0))
    else:
        x2_shortfall = max(0, 799 - time_coins_num)

    guardian_info = _as_dict(v138.get("guardian"))
    g_merged: dict = dict(guardian_info)
    g_merged.update({k: v for k, v in guardian_ap.items() if v is not None})
    ps_info = _as_dict(v138.get("powerSense"))

    def _badge_text(v: object) -> str:
        if isinstance(v, bool):
            return "ON" if v else "Off"
        txt = str(v or "").strip()
        return txt[:24] if txt else "Off"

    if "mission1Pts" in g_merged or "mission1Goal" in g_merged:
        m1_pts = _safe_int(g_merged.get("mission1Pts"), 0)
        m1_goal = max(1, _safe_int(g_merged.get("mission1Goal"), 500))
        guardian_m1 = f"{m1_pts}/{m1_goal} (DONE)" if m1_pts >= m1_goal else f"{m1_pts}/{m1_goal}"
    else:
        guardian_m1 = _badge_text(
            g_merged.get("m1State") or g_merged.get("m1") or g_merged.get("m1Status") or g_merged.get("unlocked")
        )

    ps_unlocked = bool(g_merged.get("powerSenseUnlocked"))
    ps_active = bool(g_merged.get("powerSenseActive") or ps_info.get("active"))
    if "mission2Min" in g_merged or "mission2Goal" in g_merged:
        m2_min = _safe_int(g_merged.get("mission2Min"), 0)
        m2_goal = max(1, _safe_int(g_merged.get("mission2Goal"), 300))
        if ps_unlocked or m2_min >= m2_goal:
            guardian_m2 = "DONE"
        else:
            guardian_m2 = f"{m2_min}/{m2_goal}m"
    else:
        guardian_m2 = _badge_text(g_merged.get("m2State") or g_merged.get("m2") or g_merged.get("m2Status"))

    if ps_active:
        power_sense = "ACTIVE"
    elif ps_unlocked:
        power_sense = "UNLOCKED"
    elif "powerSenseUnlocked" in g_merged or "powerSenseActive" in g_merged or "active" in ps_info:
        power_sense = "Locked"
    else:
        power_sense = _badge_text(ps_info.get("enabled") if "enabled" in ps_info else ps_info.get("state"))

    eta_label = str(eta.get("questLabel") or "").strip()
    active_quest = (
        eta_label
        or quest_str
        or str(quest.get("title") or quest.get("label") or quest.get("summary") or quest.get("questName") or "").strip()
        or "None"
    )[:64]

    eta_req = _safe_float(eta.get("req"), 0.0)
    eta_cur = _safe_float(eta.get("current"), 0.0)
    if eta_req > 0:
        progress_pct = (eta_cur / eta_req) * 100.0
    else:
        progress_pct = _safe_float(
            eta.get("progressPct") or quest.get("progressPct") or quest.get("pct"),
            0.0,
        )
    progress_pct = max(0.0, min(100.0, progress_pct))

    eta_text = str(
        eta.get("etaShortText")
        or eta.get("etaText")
        or eta.get("summary")
        or quest.get("etaText")
        or "-"
    )[:40]

    next_bp = _format_next_breakpoint(bt_ladder, eta)

    kills_raw = (
        rates.get("Kills")
        if rates.get("Kills") is not None
        else (rates.get("killsPerHour") or rates.get("mobKillsPerHr") or rates.get("kills_hr") or 0)
    )
    shards_raw = (
        rates.get("Shards")
        if rates.get("Shards") is not None
        else (rates.get("shardsPerHour") or rates.get("shards_hr") or 0)
    )
    fs_raw = (
        rates.get("FS")
        if rates.get("FS") is not None
        else (rates.get("fsPerHour") or rates.get("fs_hr") or 0)
    )

    fs_hr_str = format_short_num(fs_raw)
    top_shard_short = _extract_top_shard_rate_short(blitz_raw)
    if top_shard_short:
        spts_hud_rate_str = f"{fs_hr_str}/h \u00b7 {top_shard_short}"
    elif _safe_float(shards_raw, 0.0) > 0:
        spts_hud_rate_str = f"{fs_hr_str}/h \u00b7 {format_short_num(shards_raw)}"
    else:
        spts_hud_rate_str = f"{fs_hr_str}/h"

    ram_mb = round(
        _safe_float(
            perf.get("ramMB")
            or perf.get("ramMb")
            or perf.get("ram_mb")
            or diag.get("ramMB")
            or diag.get("ramMb"),
            0.0,
        ),
        1,
    )

    return {
        "online": True,
        "serial": serial,
        "version": str(diag.get("version") or "unknown")[:24],
        "rank": str(diag.get("rankName") or stats.get("rank") or "Unknown")[:40],
        "tp": format_short_num(stats.get("tp") if "tp" in stats else stats.get("TP")),
        "fs": format_short_num(stats.get("fs") if "fs" in stats else stats.get("FS")),
        "bt": format_short_num(stats.get("bt") if "bt" in stats else stats.get("BT")),
        "pp": format_short_num(stats.get("pp") if "pp" in stats else stats.get("PP")),
        "tokens": format_short_num(stats.get("tokens") if "tokens" in stats else stats.get("Tokens")),
        "shards": format_short_num(stats.get("shards") if "shards" in stats else stats.get("Shards")),
        "mode": str(diag.get("activeMode") or "Idle")[:32],
        "zone": str(diag.get("currentZone") or "-")[:40],
        "doing": str(diag.get("doing") or "-")[:60],
        "kills_hr": format_short_num(kills_raw),
        "shards_hr": format_short_num(shards_raw),
        "fs_hr": fs_hr_str,
        "active_quest": active_quest,
        "eta_text": eta_text,
        "progress_pct": progress_pct,
        "next_bp": next_bp,
        "guardian_m1": guardian_m1,
        "guardian_m2": guardian_m2,
        "power_sense": power_sense,
        "time_coins": format_short_num(time_coins_num),
        "time_coins_num": time_coins_num,
        "x2_owned": x2_owned,
        "x2_shortfall": x2_shortfall,
        "delta_key": key_snap,
        "fps": _safe_int(perf.get("fps") or diag.get("fps"), 0),
        "ram_mb": ram_mb,
        "remotes_min": round(_safe_float(diag.get("remotesPerMin"), 0.0), 1),
        "deaths": _safe_int(diag.get("deaths"), 0),
        "stealth": bool(diag.get("strictStealth")),
        "watchdog_status": str(rate_health.get("status") or "OK")[:20],
        "update_guard_paused": bool(update_guard.get("paused")),
        "place_version": _safe_int(update_guard.get("placeVersion"), 0),
        "spts_hud_rate_str": spts_hud_rate_str,
        "top_yields": _extract_top_yields(blitz_raw),
        "updated_at": str(diag.get("timestamp") or "")[:32],
    }


def get_live_warnetopia_snapshot(instance_idx: int | None = None) -> dict:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {
            "online": False,
            "serial": serial,
            "lot_id": None,
            "fps": 0,
            "ram_mb": 0.0,
            "recent_crafts": [],
            "recent_logs": [],
            "updated_at": "",
        }

    _ensure_adb_connected(adb, serial)
    diag = read_adb_json_file(adb, serial, WARNETOPIA_DIAG_REMOTE_PATH)
    if not isinstance(diag, dict):
        return {
            "online": False,
            "serial": serial,
            "lot_id": None,
            "fps": 0,
            "ram_mb": 0.0,
            "recent_crafts": [],
            "recent_logs": [],
            "updated_at": "",
        }

    perf = _as_dict(diag.get("perf"))
    logs = _as_list(diag.get("logs"))
    byte_history = _as_list(diag.get("byteHistory"))

    recent_logs: list[str] = []
    for entry in logs[-5:]:
        if isinstance(entry, dict):
            t_str = str(entry.get("time") or "")
            name = str(entry.get("name") or entry.get("kind") or "LOG")
            detail = str(entry.get("detail") or "").strip()
            line = f"[{t_str}] {name}" + (f": {detail}" if detail else "")
            recent_logs.append(line[:110])
        elif isinstance(entry, str) and entry.strip():
            recent_logs.append(entry.strip()[:110])

    recent_crafts: list[str] = []
    for entry in byte_history[-5:]:
        if isinstance(entry, dict):
            name = str(entry.get("name") or "craft")
            detail = str(entry.get("detail") or "").strip()
            recent_crafts.append(f"{name}" + (f" ({detail})" if detail else ""))
        elif isinstance(entry, str) and entry.strip():
            recent_crafts.append(entry.strip()[:90])

    return {
        "online": True,
        "serial": serial,
        "lot_id": diag.get("lotId"),
        "fps": _safe_int(perf.get("fps") or diag.get("fps"), 0),
        "ram_mb": round(
            _safe_float(
                perf.get("robloxMemMb")
                or perf.get("ramMB")
                or perf.get("ramMb")
                or perf.get("ram_mb")
                or diag.get("robloxMemMb")
                or diag.get("ramMb"),
                0.0,
            ),
            1,
        ),
        "recent_crafts": recent_crafts,
        "recent_logs": recent_logs,
        "updated_at": str(diag.get("exportedAt") or "")[:32],
    }


# --- Delta Key Control Actions ---
def reset_delta_key_timer_adb(
    instance_idx: int | None = None,
    duration_sec: int = 86400,
) -> dict:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {"ok": False, "expires_at": 0, "serial": serial, "error": "MuMu ADB device unavailable"}

    _ensure_adb_connected(adb, serial)
    now_ts = int(time.time())
    ok, payload = sync_delta_key_state_to_device(
        adb,
        serial,
        renewed_at=now_ts,
        duration_sec=duration_sec,
        source="manual_reset",
        now=float(now_ts),
    )
    return {
        "ok": bool(ok),
        "expires_at": int(payload.get("expiresAt", 0)) if ok else 0,
        "serial": serial,
    }


def inject_delta_key_adb(
    key_text: str,
    instance_idx: int | None = None,
    reset_timer: bool = True,
    duration_sec: int = 86400,
) -> dict:
    sanitized = sanitize_delta_key(key_text)
    if not sanitized:
        return {
            "ok": False,
            "serial": None,
            "detail": "Invalid key: must be non-empty and at most 256 safe characters",
            "timer_reset": False,
            "expires_at": 0,
        }

    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {
            "ok": False,
            "serial": serial,
            "detail": "MuMu ADB device unavailable",
            "timer_reset": False,
            "expires_at": 0,
        }

    _ensure_adb_connected(adb, serial)
    masked = mask_delta_key(sanitized)
    remote_dir = posixpath.dirname(PENDING_DELTA_KEY_REMOTE_PATH)
    tmp_path: Path | None = None
    wrote_file = False
    clip_ok = False
    input_ok = False

    try:
        subprocess.run(
            [str(adb), "-s", serial, "shell", f"mkdir -p {shlex.quote(remote_dir)}"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            newline="\n",
            suffix=".txt",
            delete=False,
        ) as tf:
            tf.write(sanitized)
            tmp_path = Path(tf.name)

        push_res = subprocess.run(
            [str(adb), "-s", serial, "push", str(tmp_path), PENDING_DELTA_KEY_REMOTE_PATH],
            capture_output=True,
            text=True,
            timeout=8,
            creationflags=_CREATE_NO_WINDOW,
        )
        wrote_file = push_res.returncode == 0

        quoted_key = shlex.quote(sanitized)
        clip_res = subprocess.run(
            [str(adb), "-s", serial, "shell", f"cmd clipboard set-text {quoted_key}"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
        clip_ok = clip_res.returncode == 0

        if not clip_ok:
            inp_res = subprocess.run(
                [str(adb), "-s", serial, "shell", f"input text {quoted_key}"],
                capture_output=True,
                text=True,
                timeout=5,
                creationflags=_CREATE_NO_WINDOW,
            )
            input_ok = inp_res.returncode == 0
    except (subprocess.SubprocessError, OSError):
        pass
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass

    expires_at = 0
    timer_reset = False
    if reset_timer and wrote_file:
        now_ts = int(time.time())
        ok_sync, payload = sync_delta_key_state_to_device(
            adb,
            serial,
            renewed_at=now_ts,
            duration_sec=duration_sec,
            source="discord_key_inject",
            now=float(now_ts),
        )
        if ok_sync:
            timer_reset = True
            expires_at = int(payload.get("expiresAt", 0))

    method_parts = []
    if wrote_file:
        method_parts.append("pending_file")
    if clip_ok:
        method_parts.append("clipboard")
    elif input_ok:
        method_parts.append("input_text")

    ok = wrote_file or clip_ok or input_ok
    if ok:
        detail = f"Key {masked} delivered via {', '.join(method_parts)}"
    else:
        detail = f"Failed to deliver key {masked} over ADB"

    return {
        "ok": ok,
        "serial": serial,
        "detail": detail,
        "timer_reset": timer_reset,
        "expires_at": expires_at,
    }


def capture_roblox_screenshot_png(instance_idx: int | None = None) -> tuple[bytes | None, str]:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return None, "MuMu ADB device unavailable"
    _ensure_adb_connected(adb, serial)
    png_bytes = capture_device_screenshot_png(adb, serial)
    if png_bytes:
        return png_bytes, f"MuMu ({serial})"
    return None, f"Failed to capture screencap from {serial}"
