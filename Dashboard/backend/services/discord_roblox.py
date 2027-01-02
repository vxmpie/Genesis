import json
import math
import posixpath
import re
import shlex
import subprocess
import tempfile
import time
import uuid
from pathlib import Path

from backend.services.mumu_monitor import (
    check_mumu_health,
    find_mumu_adb,
    get_adb_port_for_instance,
)
from backend.services.roblox_watchdog import (
    DELTA_KEY_STATE_REMOTE_PATH,
    DELTA_LICENSE_PATHS,
    SPTS_DIAG_REMOTE_PATH,
    capture_device_screenshot_png,
    probe_adb_file_sha256_prefix,
    probe_adb_file_stat,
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
SPTS_CMD_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/spts_cmd.json"
)
SPTS_CMD_ACK_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/spts_cmd_ack.json"
)
SPTS_GROWTH_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/spts_growth_history.json"
)
SPTS_LAST_DEATH_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/last_death.json"
)
SPTS_REJOIN_HISTORY_REMOTE_PATH = (
    "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/rejoin_history.json"
)
ALLOWED_REMOTE_ACTIONS: frozenset[str] = frozenset(
    {
        "auto_best",
        "set_mode",
        "toggle_pause",
        "toggle_extreme_afk",
        "toggle_3d",
        "run_selftest",
        "run_full_audit",
    }
)
GENESIS_HUB_REMOTE_ROOT = "/storage/emulated/0/Delta/Workspace/GenesisHub"
DEFAULT_LIVE_SPTS_DIR = Path(r"G:\My Drive\AGY-Bridge\General\Genesis\01_LIVE_SPTS")
DEFAULT_GAME_DUMPS_DIR = Path(r"G:\My Drive\AGY-Bridge\General\Genesis\99_GAME_DUMPS")
LIGHT_SPTS_DIAG_FILES: tuple[str, ...] = (
    "spts_diag.json",
    "spts_selftest.json",
    "spts_verify_v135.json",
    "spts_audit_probe.json",
    "spts_growth_history.json",
    "last_death.json",
    "rejoin_history.json",
    "delta_key_state.json",
)
_OBSOLETE_DUMP_VERSIONS: frozenset[str] = frozenset({"v1644", "v1645", "v1664"})
_MAX_ACK_WAIT_SEC = 25.0
_DUMP_MAX_BYTES = 5 * 1024 * 1024

_SHORT_NUM_SUFFIXES = (
    "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc",
    "Ud", "Dd", "Td", "Qad", "Qid", "Sxd", "Spd", "Ocd", "Nod", "Vg",
)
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


def format_pct(pct: float | int | None) -> str:
    if pct is None or isinstance(pct, bool):
        return "0%"
    try:
        raw = float(pct)
    except (TypeError, ValueError):
        return "0%"
    if math.isnan(raw) or math.isinf(raw):
        return "0%"
    p = max(0.0, min(100.0, raw))
    if p <= 0.0:
        return "0%"
    if p >= 100.0:
        return "100%"
    if p < 0.01:
        return f"{p:.4f}%"
    if p < 1.0:
        return f"{p:.3f}%"
    if p < 10.0:
        return f"{p:.2f}%"
    return f"{p:.1f}%"


def build_ansi_bar(pct: float | int | None, width: int = 10) -> str:
    if pct is None or isinstance(pct, bool):
        raw = 0.0
    else:
        try:
            raw = float(pct)
        except (TypeError, ValueError):
            raw = 0.0
    if math.isnan(raw) or math.isinf(raw):
        raw = 0.0
    clamped = max(0.0, min(100.0, raw))
    safe_width = max(4, min(30, int(width)))
    filled = int(round((clamped / 100.0) * safe_width))

    if 0.0 < clamped < 10.0 and filled <= 1:
        bar = ">" + ("-" * (safe_width - 1))
        color = "\x1b[36m"
    else:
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
    return f"{color}[{bar}] {format_pct(clamped)}\x1b[0m"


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


def _optional_positive_float(val: object) -> float | None:
    if val is None or isinstance(val, bool):
        return None
    try:
        num = float(val)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    if not math.isfinite(num) or num <= 0:
        return None
    return num


VALID_GROWTH_HOURS: tuple[int, ...] = (6, 24, 168)


def filter_growth_entries_by_hours(
    entries: list[dict],
    hours: int,
    now_ts: float | None = None,
) -> list[dict]:
    clean = [e for e in (entries or []) if isinstance(e, dict)]
    if not clean:
        return []
    try:
        req_hours = int(hours)
    except (TypeError, ValueError):
        req_hours = 24
    if req_hours not in VALID_GROWTH_HOURS:
        req_hours = 24
    now = float(now_ts if now_ts is not None else time.time())
    cutoff = now - (req_hours * 3600.0)
    recent: list[dict] = []
    has_epoch = False
    for entry in clean:
        raw_epoch = entry.get("epoch")
        if raw_epoch is None or isinstance(raw_epoch, bool):
            continue
        try:
            ep = float(raw_epoch)
        except (TypeError, ValueError):
            continue
        if not math.isfinite(ep):
            continue
        has_epoch = True
        if cutoff <= ep <= (now + 300.0):
            recent.append(entry)
    if not has_epoch:
        return clean
    if len(recent) >= 2:
        return recent
    return clean


def _extract_milestones(
    eta: dict,
    bt_ladder: dict,
    token_roi: dict,
    next_rank: dict,
    stats: dict,
    bt_raw: object,
    active_stat: str,
    active_quest: str,
    x2_owned: bool,
    x2_shortfall: int,
    time_coin_offers: dict,
    tc_dict: dict,
    rates: dict,
) -> dict:
    quest_eta_sec = _optional_positive_float(eta.get("etaSec"))
    quest_label = str(eta.get("questLabel") or "").strip()[:64] or (
        active_quest if active_quest and active_quest != "None" else None
    )

    eta_stat_u = str(eta.get("stat") or "").strip().upper()
    eta_rate_sec = _safe_float(eta.get("ratePerSec"), 0.0)
    nj_label = str(eta.get("nextJumpLabel") or "").strip()
    nj_req = _safe_float(eta.get("nextJumpReq"), 0.0)
    nj_cur = _safe_float(eta.get("current"), 0.0)
    if eta_stat_u in ("FS", "BT", "PP", "MS", "JF"):
        stat_raw = stats.get(eta_stat_u)
        if stat_raw is None:
            stat_raw = stats.get(eta_stat_u.lower())
        if stat_raw is not None and not isinstance(stat_raw, bool):
            stat_val = _safe_float(stat_raw, -1.0)
            if stat_val >= 0.0 and math.isfinite(stat_val) and (nj_cur <= 0.0 or stat_val < nj_req):
                nj_cur = stat_val
    next_jump_label: str | None = nj_label[:48] if nj_label else None
    next_jump_eta_sec: float | None = None

    if (
        nj_req > nj_cur
        and eta_rate_sec > 0
        and math.isfinite(nj_req)
        and math.isfinite(nj_cur)
        and math.isfinite(eta_rate_sec)
    ):
        cand = (nj_req - nj_cur) / eta_rate_sec
        if math.isfinite(cand) and cand > 0:
            next_jump_eta_sec = cand
            if not next_jump_label:
                next_jump_label = f"{eta_stat_u or active_stat} Jump"[:48]
    elif eta_stat_u == "BT" or active_stat == "BT":
        bp = _as_dict(bt_ladder.get("nextBreakpoint"))
        bp_req = _safe_float(bp.get("req"), 0.0)
        bp_cur = _safe_float(bp.get("current"), 0.0)
        if bp_cur <= 0:
            stat_bt = stats.get("BT") if "BT" in stats else stats.get("bt")
            bp_cur = _safe_float(stat_bt, nj_cur)
        bp_rate = eta_rate_sec if eta_rate_sec > 0 else (_safe_float(bt_raw, 0.0) / 3600.0)
        if (
            bp_req > bp_cur
            and bp_rate > 0
            and math.isfinite(bp_req)
            and math.isfinite(bp_cur)
            and math.isfinite(bp_rate)
        ):
            cand = (bp_req - bp_cur) / bp_rate
            if math.isfinite(cand) and cand > 0:
                next_jump_eta_sec = cand
                bp_label = str(bp.get("label") or "BT Breakpoint").strip()[:48]
                next_jump_label = bp_label

    token_roi_eta_sec = _optional_positive_float(token_roi.get("tokensEtaSec"))
    tr_label_raw = str(token_roi.get("label") or "").strip()
    tr_stat = str(token_roi.get("stat") or token_roi.get("bestStat") or "").strip().upper()
    tr_mult = token_roi.get("nextMulti")
    if tr_mult is None:
        tr_mult = token_roi.get("nextMult")
    if tr_mult is None:
        tr_mult = token_roi.get("mult")
    if tr_mult is None:
        tr_mult = token_roi.get("jumpMult")
    token_roi_label: str | None = None
    if tr_label_raw:
        token_roi_label = tr_label_raw[:48]
    elif tr_stat and tr_mult is not None:
        token_roi_label = f"{tr_stat} x{format_short_num(tr_mult)}"[:48]
    elif tr_stat:
        token_roi_label = tr_stat[:48]
    elif token_roi_eta_sec is not None:
        token_roi_label = "Token ROI Upgrade"

    nr_nick = str(next_rank.get("nickname") or "").strip()[:40]
    nr_rem_min = _safe_float(next_rank.get("alive_rem_min"), 0.0)
    next_rank_label: str | None = nr_nick or None
    next_rank_eta_sec: float | None = (
        (nr_rem_min * 60.0) if (math.isfinite(nr_rem_min) and nr_rem_min > 0) else None
    )

    x2_tc_eta_sec: float | None = None
    if not x2_owned and x2_shortfall > 0:
        cph_raw: object = None
        if "coinsPerHour" in time_coin_offers:
            cph_raw = time_coin_offers.get("coinsPerHour")
        elif "coinsPerHour" in tc_dict:
            cph_raw = tc_dict.get("coinsPerHour")
        elif "TimeCoins" in rates:
            cph_raw = rates.get("TimeCoins")
        if cph_raw is not None and not isinstance(cph_raw, bool):
            cph = _safe_float(cph_raw, 0.0)
            if math.isfinite(cph):
                cand = (x2_shortfall / max(1.0, cph)) * 3600.0
                if math.isfinite(cand) and cand > 0:
                    x2_tc_eta_sec = cand

    return {
        "quest_label": quest_label,
        "quest_eta_sec": quest_eta_sec,
        "next_jump_label": next_jump_label,
        "next_jump_eta_sec": next_jump_eta_sec,
        "token_roi_label": token_roi_label,
        "token_roi_eta_sec": token_roi_eta_sec,
        "next_rank_label": next_rank_label,
        "next_rank_eta_sec": next_rank_eta_sec,
        "x2_tc_eta_sec": x2_tc_eta_sec,
    }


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


def _parse_active_stat(eta: dict, active_mode: str) -> str:
    eta_stat = str(eta.get("stat") or "").strip().upper()
    if eta_stat in ("FS", "BT", "PP", "JF", "MS", "TP"):
        return eta_stat
    mode_match = re.search(r"\btrain\s+(fs|bt|pp|jf|ms|tp)\b", str(active_mode or ""), flags=re.IGNORECASE)
    if mode_match:
        return mode_match.group(1).upper()
    return eta_stat or "FS"


def _format_next_breakpoint(bt_ladder: dict, eta: dict, active_stat: str = "") -> str:
    eta_stat = str(eta.get("stat") or "").strip().upper()
    act_stat = str(active_stat or "").strip().upper()
    nj_label = str(eta.get("nextJumpLabel") or "").strip()
    if nj_label and (eta_stat != "BT" or act_stat in ("FS", "PP")):
        nj_mult = format_short_num(eta.get("nextJumpMult", 1))
        nj_req = format_short_num(eta.get("nextJumpReq", 0))
        return f"{nj_label} (x{nj_mult} @ {nj_req})"[:64]

    bp = bt_ladder.get("nextBreakpoint")
    if isinstance(bp, dict):
        label = str(bp.get("label") or bp.get("stat") or "Next Tier").strip()
        pct = max(0.0, min(100.0, _safe_float(bp.get("progressPct"), 0.0)))
        jump = _safe_float(bp.get("jumpMult"), 0.0)
        if jump > 0:
            return f"{label} ({format_pct(pct)} | x{format_short_num(jump)})"[:64]
        return f"{label} ({format_pct(pct)})"[:64]
    if isinstance(bp, str) and bp.strip():
        return bp.strip()[:64]
    for fallback_key in ("currentStep", "summaryText"):
        val = bt_ladder.get(fallback_key)
        if isinstance(val, str) and val.strip():
            return val.strip()[:64]
    if nj_label:
        nj_mult = format_short_num(eta.get("nextJumpMult", 1))
        nj_req = format_short_num(eta.get("nextJumpReq", 0))
        return f"{nj_label} (x{nj_mult} @ {nj_req})"[:64]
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
            "bt_hr": "0",
            "pp_hr": "0",
            "tokens_hr": "0",
            "active_stat": "FS",
            "active_rate_hr": "0",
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
            "grief_deaths": 0,
            "bt_retreating": False,
            "stealth": False,
            "watchdog_status": "OFFLINE",
            "update_guard_paused": False,
            "place_version": 0,
            "spts_hud_rate_str": "OFFLINE",
            "top_yields": [],
            "next_rank": {},
            "hero_opp": {},
            "efficiency": {},
            "brain_decision": {},
            "alive_insurance": {},
            "empirical_cadence": {},
            "adaptive_fps_mode": "",
            "nemesis_guard": {},
            "ms_jf_pacing": {},
            "counter_kills": 0,
            "rep_kills": 0,
            "pvp_hunter": {},
            "villain_killed": 0,
            "hero_killed": 0,
            "innocent_killed": 0,
            "rep_tier": 0,
            "rep_bonus_pct": 0,
            "rep_title": "",
            "rep_next_title": "",
            "rep_needed": 0,
            "hero_grind": {},
            "partial_multi": {},
            "last_death_report": {},
            "milestones": {},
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
            "bt_hr": "0",
            "pp_hr": "0",
            "tokens_hr": "0",
            "active_stat": "FS",
            "active_rate_hr": "0",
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
            "grief_deaths": 0,
            "bt_retreating": False,
            "stealth": False,
            "watchdog_status": "NO_DIAG",
            "update_guard_paused": False,
            "place_version": 0,
            "spts_hud_rate_str": "NO DIAG",
            "top_yields": [],
            "next_rank": {},
            "hero_opp": {},
            "efficiency": {},
            "brain_decision": {},
            "alive_insurance": {},
            "empirical_cadence": {},
            "adaptive_fps_mode": "",
            "nemesis_guard": {},
            "ms_jf_pacing": {},
            "counter_kills": 0,
            "rep_kills": 0,
            "pvp_hunter": {},
            "villain_killed": 0,
            "hero_killed": 0,
            "innocent_killed": 0,
            "rep_tier": 0,
            "rep_bonus_pct": 0,
            "rep_title": "",
            "rep_next_title": "",
            "rep_needed": 0,
            "hero_grind": {},
            "partial_multi": {},
            "last_death_report": {},
            "milestones": {},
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

    active_mode_str = str(diag.get("activeMode") or "Idle")[:32]
    active_stat = _parse_active_stat(eta, active_mode_str)
    next_bp = _format_next_breakpoint(bt_ladder, eta, active_stat=active_stat)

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
    bt_raw = rates.get("BT") if rates.get("BT") is not None else (rates.get("btPerHour") or rates.get("bt_hr") or 0)
    pp_raw = rates.get("PP") if rates.get("PP") is not None else (rates.get("ppPerHour") or rates.get("pp_hr") or 0)
    tokens_raw = (
        rates.get("Tokens")
        if rates.get("Tokens") is not None
        else (rates.get("tokensPerHour") or rates.get("tokens_hr") or 0)
    )

    fs_hr_str = format_short_num(fs_raw)
    bt_hr_str = format_short_num(bt_raw)
    pp_hr_str = format_short_num(pp_raw)
    tokens_hr_str = format_short_num(tokens_raw)

    eta_rate_hr = _safe_float(eta.get("ratePerSec"), 0.0) * 3600.0
    if eta_rate_hr > 0:
        active_rate_raw = eta_rate_hr
    else:
        stat_rate_candidate = rates.get(active_stat)
        if stat_rate_candidate is None:
            stat_rate_candidate = rates.get(active_stat.lower())
        if _safe_float(stat_rate_candidate, 0.0) > 0:
            active_rate_raw = _safe_float(stat_rate_candidate, 0.0)
        else:
            active_rate_raw = _safe_float(fs_raw, 0.0)
    active_rate_hr = format_short_num(active_rate_raw)

    top_shard_short = _extract_top_shard_rate_short(blitz_raw)
    if active_mode_str.lower().startswith("train"):
        spts_hud_rate_str = f"{active_stat} {active_rate_hr}/h"
    elif top_shard_short:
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

    nr_raw = _as_dict(diag.get("nextRank"))
    next_rank: dict = {}
    if nr_raw:
        next_rank = {
            "nickname": str(nr_raw.get("nickname") or "").strip()[:40],
            "alive_cur_min": max(0, _safe_int(nr_raw.get("aliveCurMin"), 0)),
            "alive_req_min": max(0, _safe_int(nr_raw.get("aliveReqMin"), 0)),
            "alive_rem_min": max(0, _safe_int(nr_raw.get("aliveRemMin"), 0)),
            "alive_pct": max(0.0, min(100.0, _safe_float(nr_raw.get("alivePct"), 0.0))),
            "waiting_alive_only": bool(nr_raw.get("waitingAliveOnly")),
            "tp_met": bool(nr_raw.get("tpMet")),
        }

    ho_raw = _as_dict(diag.get("heroOpp"))
    hero_opp: dict = {}
    if ho_raw:
        hero_opp = {
            "enabled": bool(ho_raw.get("enabled")),
            "state": str(ho_raw.get("state") or "").strip()[:24],
            "tier": _safe_int(ho_raw.get("tier"), 0),
            "target_tier": _safe_int(ho_raw.get("targetTier"), 5),
            "bonus_pct": _safe_int(ho_raw.get("bonusPct"), 0),
            "waiting_rank": str(ho_raw.get("waitingRank") or "").strip()[:40],
            "alive_rem_min": max(0, _safe_int(ho_raw.get("aliveRemMin"), 0)),
            "reason": str(ho_raw.get("reason") or "").strip()[:80],
        }

    eff_raw = _as_dict(diag.get("efficiency"))
    efficiency: dict = {}
    if eff_raw:
        raw_ratio = eff_raw.get("ratioPct")
        ratio_pct: float | None = None
        if raw_ratio is not None and not isinstance(raw_ratio, bool):
            try:
                rf = float(raw_ratio)
                if math.isfinite(rf):
                    ratio_pct = rf
            except (TypeError, ValueError):
                ratio_pct = None
        efficiency = {
            "stat": str(eff_raw.get("stat") or "").strip().upper()[:8],
            "actual_rate_sec": _safe_float(eff_raw.get("actualRatePerSec"), 0.0),
            "theoretical_rate_sec": _safe_float(eff_raw.get("theoreticalRatePerSec"), 0.0),
            "ratio_pct": ratio_pct,
            "calibrated": bool(eff_raw.get("calibrated")),
            "cadence": _optional_positive_float(eff_raw.get("cadence")),
        }

    brain_raw = _as_dict(diag.get("brainDecision"))
    brain_decision: dict = {}
    if brain_raw:
        brain_decision = {
            "kind": str(brain_raw.get("kind") or "").strip()[:24],
            "stat": str(brain_raw.get("stat") or "").strip().upper()[:8],
            "rationale": str(brain_raw.get("rationale") or "").strip()[:88],
            "domino_saved_sec": _safe_float(brain_raw.get("dominoSavedSec"), 0.0),
            "super_domino": bool(brain_raw.get("superDomino")),
        }

    ng_raw = _as_dict(diag.get("nemesisGuard"))
    nemesis_guard: dict = {}
    if ng_raw:
        raw_names = ng_raw.get("names")
        clean_names = [
            str(n).strip()[:32]
            for n in (raw_names if isinstance(raw_names, list) else [])
            if str(n or "").strip()
        ][:5]
        nemesis_guard = {
            "guard_enabled": bool(
                ng_raw.get("guardEnabled") if "guardEnabled" in ng_raw else ng_raw.get("guard_enabled")
            ),
            "auto_bounty": bool(
                ng_raw["autoBountyEnabled"]
                if "autoBountyEnabled" in ng_raw
                else (ng_raw["autoBounty"] if "autoBounty" in ng_raw else ng_raw.get("auto_bounty"))
            ),
            "online_count": max(
                0,
                _safe_int(
                    ng_raw.get("onlineCount") if "onlineCount" in ng_raw else ng_raw.get("online_count"),
                    0,
                ),
            ),
            "names": clean_names,
            "last_action": str(
                (ng_raw.get("lastAction") if "lastAction" in ng_raw else ng_raw.get("last_action")) or ""
            ).strip()[:32],
        }

    msjf_raw = _as_dict(diag.get("msJfPacing"))
    ms_jf_pacing: dict = {}
    if msjf_raw:
        ms_jf_pacing = {
            "mode": str(msjf_raw.get("mode") or "").strip()[:16],
            "smart_pacing": bool(
                msjf_raw["smartPacingEnabled"]
                if "smartPacingEnabled" in msjf_raw
                else (msjf_raw["smartPacing"] if "smartPacing" in msjf_raw else msjf_raw.get("smart_pacing"))
            ),
        }

    ph_raw = _as_dict(diag.get("pvpHunter") if "pvpHunter" in diag else diag.get("pvp_hunter"))
    pvp_hunter: dict = {}
    if ph_raw:
        pvp_hunter = {
            "active_tier": (
                str((ph_raw.get("activeTier") if "activeTier" in ph_raw else ph_raw.get("active_tier")) or "IDLE")
                .strip()
                .upper()[:16]
                or "IDLE"
            ),
            "last_target": (
                str((ph_raw.get("lastTarget") if "lastTarget" in ph_raw else ph_raw.get("last_target")) or "None")
                .strip()[:40]
                or "None"
            ),
            "one_shot_kills": max(
                0,
                _safe_int(
                    ph_raw.get("oneShotKills") if "oneShotKills" in ph_raw else ph_raw.get("one_shot_kills"),
                    0,
                ),
            ),
            "burst_kills": max(
                0,
                _safe_int(
                    ph_raw.get("burstKills") if "burstKills" in ph_raw else ph_raw.get("burst_kills"),
                    0,
                ),
            ),
            "aborted_tanks": max(
                0,
                _safe_int(
                    ph_raw.get("abortedTanks") if "abortedTanks" in ph_raw else ph_raw.get("aborted_tanks"),
                    0,
                ),
            ),
            "ghost_escapes": max(
                0,
                _safe_int(
                    ph_raw.get("ghostEscapes") if "ghostEscapes" in ph_raw else ph_raw.get("ghost_escapes"),
                    0,
                ),
            ),
            "empty_hops": max(
                0,
                _safe_int(
                    ph_raw.get("emptyHops") if "emptyHops" in ph_raw else ph_raw.get("empty_hops"),
                    0,
                ),
            ),
            "dodge_aborts": max(
                0,
                _safe_int(
                    ph_raw.get("dodgeAborts") if "dodgeAborts" in ph_raw else ph_raw.get("dodge_aborts"),
                    0,
                ),
            ),
            "tank_cache_count": max(
                0,
                _safe_int(
                    ph_raw.get("tankCacheCount") if "tankCacheCount" in ph_raw else ph_raw.get("tank_cache_count"),
                    0,
                ),
            ),
        }

    rep_kills = max(0, _safe_int(diag.get("repKills") if "repKills" in diag else diag.get("rep_kills"), 0))

    alive_raw = _as_dict(diag.get("aliveInsurance"))
    alive_insurance: dict = {}
    if alive_raw:
        alive_insurance = {
            "enabled": bool(alive_raw.get("enabled")),
            "defcon": _safe_int(alive_raw.get("defcon"), 2),
            "label": str(alive_raw.get("label") or "").strip()[:16],
            "alive_pct": max(0.0, min(100.0, _safe_float(alive_raw.get("alivePct"), 0.0))),
            "waiting_rank": str(alive_raw.get("waitingRank") or "").strip()[:40],
        }

    cadence_raw = _as_dict(diag.get("empiricalCadence"))
    empirical_cadence: dict = {}
    if cadence_raw:
        for k, v in list(cadence_raw.items())[:16]:
            key_s = str(k or "").strip()[:24]
            if not key_s:
                continue
            if isinstance(v, dict):
                empirical_cadence[key_s] = {
                    str(sk)[:24]: (
                        _safe_float(sv, 0.0)
                        if isinstance(sv, (int, float)) and not isinstance(sv, bool)
                        else (bool(sv) if isinstance(sv, bool) else str(sv or "")[:40])
                    )
                    for sk, sv in list(v.items())[:8]
                }
            elif isinstance(v, (int, float)) and not isinstance(v, bool):
                empirical_cadence[key_s] = _safe_float(v, 0.0)
            elif isinstance(v, bool):
                empirical_cadence[key_s] = v
            elif v is not None:
                empirical_cadence[key_s] = str(v)[:40]

    perf_stats_raw = _as_dict(diag.get("perfStats"))
    adaptive_fps_mode = str(perf_stats_raw.get("adaptiveFpsMode") or "").strip()[:16]

    rep_bonus = _as_dict(v138.get("repBonus"))
    hero_rep_bd = _as_dict(diag.get("heroRepBreakdown"))
    rep_tier = (
        _safe_int(rep_bonus.get("tier"), 0)
        or _safe_int(hero_rep_bd.get("tier"), 0)
        or _safe_int(hero_opp.get("tier"), 0)
    )
    rep_bonus_pct = (
        _safe_int(rep_bonus.get("bonusPct"), 0)
        or _safe_int(hero_rep_bd.get("bonusPct"), 0)
        or _safe_int(hero_opp.get("bonus_pct"), 0)
    )
    rep_title = str(
        rep_bonus.get("title") or hero_rep_bd.get("title") or stats.get("Status") or ""
    ).strip()[:32]
    rep_next_title = str(
        rep_bonus.get("nextTitle") or hero_rep_bd.get("nextTitle") or ""
    ).strip()[:32]
    rep_needed = max(
        0,
        _safe_int(rep_bonus.get("repNeeded"), 0)
        or _safe_int(hero_rep_bd.get("repNeeded"), 0),
    )

    hero_grind_raw = _as_dict(diag.get("heroGrind"))
    hero_grind: dict = {}
    if hero_grind_raw:
        hero_grind = {
            "kills_1h": max(0, _safe_int(hero_grind_raw.get("kills1h"), 0)),
            "rep_per_hr": max(0, _safe_int(hero_grind_raw.get("repPerHr"), 0)),
            "cur_tier": max(0, _safe_int(hero_grind_raw.get("curTier"), 0)),
            "target_tier": max(0, _safe_int(hero_grind_raw.get("targetTier"), 0)),
            "rep_needed": max(0, _safe_int(hero_grind_raw.get("repNeeded"), 0)),
            "eta_text": str(hero_grind_raw.get("etaText") or "").strip()[:24],
            "hop_state": str(hero_grind_raw.get("hopState") or "").strip()[:20],
            "pool_size": max(0, _safe_int(hero_grind_raw.get("poolSize"), 0)),
            "idle_dumbbell": bool(hero_grind_raw.get("idleDumbbellActive")),
        }

    partial_multi_raw = _as_dict(diag.get("partialMulti"))
    partial_multi: dict = {}
    if partial_multi_raw:
        partial_multi = {
            "stat": str(partial_multi_raw.get("stat") or "").strip()[:8],
            "base": _safe_float(partial_multi_raw.get("base"), 0.0),
            "next_multi": _safe_float(partial_multi_raw.get("nextMulti"), 0.0),
            "paid": _safe_float(partial_multi_raw.get("paid"), 0.0),
            "cost": _safe_float(partial_multi_raw.get("cost"), 0.0),
            "paid_pct": round(max(0.0, min(100.0, _safe_float(partial_multi_raw.get("paidPct"), 0.0))), 1),
            "effective_multi": _safe_float(partial_multi_raw.get("effectiveMulti"), 0.0),
        }

    last_death_report = _as_dict(diag.get("lastDeathReport"))
    token_roi = _as_dict(diag.get("tokenRoi"))
    milestones = _extract_milestones(
        eta=eta,
        bt_ladder=bt_ladder,
        token_roi=token_roi,
        next_rank=next_rank,
        stats=stats,
        bt_raw=bt_raw,
        active_stat=active_stat,
        active_quest=active_quest,
        x2_owned=x2_owned,
        x2_shortfall=x2_shortfall,
        time_coin_offers=time_coin_offers,
        tc_dict=tc_dict,
        rates=rates,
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
        "mode": active_mode_str,
        "zone": str(diag.get("currentZone") or "-")[:40],
        "doing": str(diag.get("doing") or "-")[:60],
        "kills_hr": format_short_num(kills_raw),
        "shards_hr": format_short_num(shards_raw),
        "fs_hr": fs_hr_str,
        "bt_hr": bt_hr_str,
        "pp_hr": pp_hr_str,
        "tokens_hr": tokens_hr_str,
        "active_stat": active_stat,
        "active_rate_hr": active_rate_hr,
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
        "grief_deaths": _safe_int(diag.get("griefDeaths"), 0),
        "bt_retreating": bool(_as_dict(diag.get("btRetreat")).get("active")),
        "stealth": bool(diag.get("strictStealth")),
        "watchdog_status": str(rate_health.get("status") or "OK")[:20],
        "update_guard_paused": bool(update_guard.get("paused")),
        "place_version": _safe_int(update_guard.get("placeVersion"), 0),
        "spts_hud_rate_str": spts_hud_rate_str,
        "top_yields": _extract_top_yields(blitz_raw),
        "next_rank": next_rank,
        "hero_opp": hero_opp,
        "efficiency": efficiency,
        "brain_decision": brain_decision,
        "alive_insurance": alive_insurance,
        "empirical_cadence": empirical_cadence,
        "adaptive_fps_mode": adaptive_fps_mode,
        "nemesis_guard": nemesis_guard,
        "ms_jf_pacing": ms_jf_pacing,
        "counter_kills": _safe_int(diag.get("counterKills"), 0),
        "rep_kills": rep_kills,
        "pvp_hunter": pvp_hunter,
        "villain_killed": _safe_int(
            stats.get("VillainKilled") if "VillainKilled" in stats else stats.get("villainKilled"), 0
        ),
        "hero_killed": _safe_int(
            stats.get("HeroKilled") if "HeroKilled" in stats else stats.get("heroKilled"), 0
        ),
        "innocent_killed": _safe_int(
            stats.get("InnocentKilled") if "InnocentKilled" in stats else stats.get("innocentKilled"), 0
        ),
        "rep_tier": rep_tier,
        "rep_bonus_pct": rep_bonus_pct,
        "rep_title": rep_title,
        "rep_next_title": rep_next_title,
        "rep_needed": rep_needed,
        "hero_grind": hero_grind,
        "partial_multi": partial_multi,
        "last_death_report": last_death_report,
        "milestones": milestones,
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
def _probe_current_license_hash(adb: Path, serial: str) -> str:
    best_path: str | None = None
    best_nonempty = False
    best_empty = False
    best_mtime = 0
    for lic_path in DELTA_LICENSE_PATHS:
        lic_mtime, lic_size = probe_adb_file_stat(adb, serial, lic_path)
        if lic_mtime is None:
            continue
        is_nonempty = lic_size is not None and lic_size > 0
        is_empty = lic_size == 0
        if (
            best_path is None
            or (is_nonempty and not best_nonempty)
            or (is_nonempty == best_nonempty and lic_mtime > best_mtime)
        ):
            best_path = lic_path
            best_nonempty = is_nonempty
            best_empty = is_empty
            best_mtime = lic_mtime
    if best_path:
        if best_empty:
            return ""
        return (probe_adb_file_sha256_prefix(adb, serial, best_path) or "").strip().lower()
    for lic_path in DELTA_LICENSE_PATHS:
        digest = probe_adb_file_sha256_prefix(adb, serial, lic_path)
        if digest:
            return digest.strip().lower()
    return ""


def set_delta_key_remaining_adb(
    hours: float,
    instance_idx: int | None = None,
) -> dict:
    try:
        hours_val = float(hours)
    except (TypeError, ValueError):
        return {"ok": False, "expires_at": 0, "serial": None, "error": "Invalid hours value"}
    if not math.isfinite(hours_val):
        return {"ok": False, "expires_at": 0, "serial": None, "error": "Invalid hours value"}

    clamped_hours = max(0.1, min(168.0, hours_val))
    duration_sec = int(round(clamped_hours * 3600))
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {"ok": False, "expires_at": 0, "serial": serial, "error": "MuMu ADB device unavailable"}

    _ensure_adb_connected(adb, serial)
    cur_hash = _probe_current_license_hash(adb, serial)
    now_ts = int(time.time())
    ok, payload = sync_delta_key_state_to_device(
        adb,
        serial,
        renewed_at=now_ts,
        duration_sec=duration_sec,
        source="manual_set_hours",
        now=float(now_ts),
        license_hash=cur_hash or None,
    )
    return {
        "ok": bool(ok),
        "hours": clamped_hours,
        "duration_sec": duration_sec,
        "expires_at": int(payload.get("expiresAt", 0)) if ok else 0,
        "serial": serial,
        "license_hash": cur_hash,
    }


def reset_delta_key_timer_adb(
    instance_idx: int | None = None,
    duration_sec: int = 86400,
) -> dict:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {"ok": False, "expires_at": 0, "serial": serial, "error": "MuMu ADB device unavailable"}

    _ensure_adb_connected(adb, serial)
    cur_hash = _probe_current_license_hash(adb, serial)
    now_ts = int(time.time())
    ok, payload = sync_delta_key_state_to_device(
        adb,
        serial,
        renewed_at=now_ts,
        duration_sec=duration_sec,
        source="manual_reset",
        now=float(now_ts),
        license_hash=cur_hash or None,
    )
    return {
        "ok": bool(ok),
        "expires_at": int(payload.get("expiresAt", 0)) if ok else 0,
        "serial": serial,
        "license_hash": cur_hash,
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
        cur_hash = _probe_current_license_hash(adb, serial)
        now_ts = int(time.time())
        ok_sync, payload = sync_delta_key_state_to_device(
            adb,
            serial,
            renewed_at=now_ts,
            duration_sec=duration_sec,
            source="discord_key_inject",
            now=float(now_ts),
            license_hash=cur_hash or None,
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


# --- 2-Way SPTS Remote Control & Growth History ---
def send_spts_remote_command_adb(
    action: str,
    args: dict | None = None,
    instance_idx: int | None = None,
    wait_ack_sec: float = 5.0,
) -> dict:
    clean_action = str(action or "").strip()
    if clean_action not in ALLOWED_REMOTE_ACTIONS:
        return {
            "ok": False,
            "acked": False,
            "id": "",
            "serial": None,
            "detail": f"Action '{clean_action}' is not in ALLOWED_REMOTE_ACTIONS",
        }

    cmd_id = f"cmd_{int(time.time())}_{uuid.uuid4().hex[:6]}"
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {
            "ok": False,
            "acked": False,
            "id": cmd_id,
            "serial": serial,
            "detail": "MuMu ADB device unavailable",
        }

    _ensure_adb_connected(adb, serial)
    remote_dir = posixpath.dirname(SPTS_CMD_REMOTE_PATH)
    tmp_remote = f"{SPTS_CMD_REMOTE_PATH}.tmp"
    payload = {
        "id": cmd_id,
        "action": clean_action,
        "args": args if isinstance(args, dict) else {},
        "issuedAt": int(time.time()),
    }

    tmp_path: Path | None = None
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
            suffix=".json",
            delete=False,
        ) as tf:
            json.dump(payload, tf, ensure_ascii=False)
            tmp_path = Path(tf.name)

        push_res = subprocess.run(
            [str(adb), "-s", serial, "push", str(tmp_path), tmp_remote],
            capture_output=True,
            text=True,
            timeout=8,
            creationflags=_CREATE_NO_WINDOW,
        )
        if push_res.returncode != 0:
            return {
                "ok": False,
                "acked": False,
                "id": cmd_id,
                "serial": serial,
                "detail": "Failed to push spts_cmd.json over ADB",
            }

        mv_res = subprocess.run(
            [
                str(adb),
                "-s",
                serial,
                "shell",
                f"mv -f {shlex.quote(tmp_remote)} {shlex.quote(SPTS_CMD_REMOTE_PATH)}",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
        if mv_res.returncode != 0:
            return {
                "ok": False,
                "acked": False,
                "id": cmd_id,
                "serial": serial,
                "detail": "Failed to finalize spts_cmd.json atomically on device",
            }
    except (subprocess.SubprocessError, OSError) as exc:
        return {
            "ok": False,
            "acked": False,
            "id": cmd_id,
            "serial": serial,
            "detail": f"ADB command error: {exc}",
        }
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass

    budget = max(0.0, min(_MAX_ACK_WAIT_SEC, float(wait_ack_sec)))
    deadline = time.monotonic() + budget
    acked = False
    ack_succeeded = True
    ack_detail = ""

    while True:
        ack_data = read_adb_json_file(adb, serial, SPTS_CMD_ACK_REMOTE_PATH)
        if isinstance(ack_data, dict) and str(ack_data.get("id") or "") == cmd_id:
            acked = True
            ack_ok_raw = ack_data.get("ok")
            ack_status = str(ack_data.get("status") or "ok")
            ack_msg = str(ack_data.get("message") or ack_data.get("detail") or "").strip()
            if ack_ok_raw is False or ack_status.lower() in ("error", "fail", "failed", "rejected"):
                ack_succeeded = False
                ack_detail = f"Rejected: {ack_msg}" if ack_msg else "Rejected by device"
            else:
                ack_succeeded = True
                ack_detail = f"Acked ({ack_status})" + (f": {ack_msg}" if ack_msg else "")
            break
        remaining = deadline - time.monotonic()
        if remaining <= 0.0:
            break
        time.sleep(min(0.6, remaining))

    if acked and not ack_succeeded:
        return {
            "ok": False,
            "acked": True,
            "id": cmd_id,
            "serial": serial,
            "detail": ack_detail,
        }

    return {
        "ok": True,
        "acked": acked,
        "id": cmd_id,
        "serial": serial,
        "detail": ack_detail if acked else f"Sent {clean_action} (awaiting ack on device)",
    }


def _read_adb_json_any(adb: Path, serial: str, remote_path: str) -> object:
    quoted_path = shlex.quote(remote_path)
    try:
        res = subprocess.run(
            [str(adb), "-s", serial, "shell", f"cat {quoted_path}"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=6,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return None
    if res.returncode != 0 or not res.stdout or not res.stdout.strip():
        return None
    try:
        return json.loads(res.stdout)
    except (ValueError, json.JSONDecodeError):
        return None


def get_spts_growth_history_adb(instance_idx: int | None = None) -> list[dict]:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return []
    _ensure_adb_connected(adb, serial)
    raw = _read_adb_json_any(adb, serial, SPTS_GROWTH_REMOTE_PATH)
    if isinstance(raw, list):
        return [item for item in raw if isinstance(item, dict)]
    if isinstance(raw, dict):
        for key in ("entries", "history", "samples"):
            val = raw.get(key)
            if isinstance(val, list):
                return [item for item in val if isinstance(item, dict)]
    return []


def get_spts_last_death_adb(instance_idx: int | None = None) -> dict | None:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return None
    _ensure_adb_connected(adb, serial)
    raw = read_adb_json_file(adb, serial, SPTS_LAST_DEATH_REMOTE_PATH)
    return raw if isinstance(raw, dict) else None


def get_spts_rejoin_history_adb(instance_idx: int | None = None) -> list[dict]:
    adb, serial = _resolve_adb_serial(instance_idx)
    raw: object = None
    if adb and serial:
        _ensure_adb_connected(adb, serial)
        raw = _read_adb_json_any(adb, serial, SPTS_REJOIN_HISTORY_REMOTE_PATH)
    if raw is None:
        fallback_path = DEFAULT_LIVE_SPTS_DIR / "rejoin_history.json"
        if fallback_path.is_file():
            try:
                raw = json.loads(fallback_path.read_text(encoding="utf-8", errors="replace"))
            except (OSError, ValueError, json.JSONDecodeError):
                raw = None
    if isinstance(raw, list):
        return [item for item in raw if isinstance(item, dict)]
    if isinstance(raw, dict):
        for key in ("entries", "history", "hops"):
            val = raw.get(key)
            if isinstance(val, list):
                return [item for item in val if isinstance(item, dict)]
    return []


def _redact_light_json_text(text: str) -> str:
    cleaned = re.sub(
        r"https://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/[^\s\"'<>\)]+",
        "[REDACTED_WEBHOOK]",
        text,
        flags=re.IGNORECASE,
    )
    cleaned = re.sub(
        r"\b(?:ghp_|AIza|sk-|sbp_|figd_|rk_(?:live|test)_|sk_(?:live|test)_|pk_(?:live|test)_)[A-Za-z0-9_\-\.]{4,}",
        "[REDACTED]",
        cleaned,
    )
    return re.sub(
        r'(?i)("(?:discord_bot_token|pin_hash|salt|[A-Za-z0-9_.\-]*(?:token|api_?key|secret|password|webhook(?:_url)?))"\s*:\s*)"([^"]*)"',
        r'\1"[REDACTED]"',
        cleaned,
    )


_DUMP_VERSION_RE = re.compile(r"^v\d+$")


def _discover_remote_spts_dump_versions(adb: Path, serial: str) -> list[tuple[str, str]]:
    dumps_root = f"{GENESIS_HUB_REMOTE_ROOT}/dumps"
    try:
        d_ls = subprocess.run(
            [str(adb), "-s", serial, "shell", f"ls -1 {shlex.quote(dumps_root)} 2>/dev/null"],
            capture_output=True,
            text=True,
            timeout=8,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return []
    if d_ls.returncode != 0:
        return []

    folders = [
        line.strip()
        for line in (d_ls.stdout or "").splitlines()
        if line.strip()
        and "warnetopia" not in line.strip().lower()
        and "super_power_training_simulator" in line.strip().lower()
    ]
    versions: list[tuple[str, str]] = []
    seen: set[tuple[str, str]] = set()
    for folder in folders:
        folder_remote = f"{dumps_root}/{folder}"
        try:
            v_ls = subprocess.run(
                [str(adb), "-s", serial, "shell", f"ls -1 {shlex.quote(folder_remote)} 2>/dev/null"],
                capture_output=True,
                text=True,
                timeout=8,
                creationflags=_CREATE_NO_WINDOW,
            )
        except (subprocess.SubprocessError, OSError):
            continue
        if v_ls.returncode != 0:
            continue
        for line in (v_ls.stdout or "").splitlines():
            ver = line.strip()
            if not ver or not _DUMP_VERSION_RE.fullmatch(ver) or ver in _OBSOLETE_DUMP_VERSIONS:
                continue
            pair = (folder, ver)
            if pair not in seen:
                seen.add(pair)
                versions.append(pair)
    return versions


def _remote_file_exists(adb: Path, serial: str, remote_path: str) -> bool:
    try:
        res = subprocess.run(
            [str(adb), "-s", serial, "shell", f"test -f {shlex.quote(remote_path)} && echo 1 || echo 0"],
            capture_output=True,
            text=True,
            timeout=6,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return False
    return res.returncode == 0 and (res.stdout or "").strip() == "1"


def pull_spts_lightweight_files(
    dest_dir: Path | None = None,
    instance_idx: int | None = None,
    include_dumps: bool = False,
) -> dict:
    target_dir = Path(dest_dir) if dest_dir is not None else DEFAULT_LIVE_SPTS_DIR
    dumps_dir = target_dir.parent / "99_GAME_DUMPS" if dest_dir is not None else DEFAULT_GAME_DUMPS_DIR
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return {
            "ok": False,
            "serial": serial,
            "pulled_count": 0,
            "dumps_pulled": 0,
            "missing_versions_pulled": [],
            "place_version": "",
            "detail": "MuMu ADB device unavailable",
        }

    _ensure_adb_connected(adb, serial)
    target_dir.mkdir(parents=True, exist_ok=True)
    settings_dst = target_dir / "settings" / "SPTS"
    settings_dst.mkdir(parents=True, exist_ok=True)

    pulled_files: list[str] = []
    place_version = ""

    with tempfile.TemporaryDirectory(prefix="spts_light_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        for fname in LIGHT_SPTS_DIAG_FILES:
            remote_file = f"{GENESIS_HUB_REMOTE_ROOT}/diagnostics/{fname}"
            local_tmp = tmp_dir / fname
            try:
                res = subprocess.run(
                    [str(adb), "-s", serial, "pull", remote_file, str(local_tmp)],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    creationflags=_CREATE_NO_WINDOW,
                )
            except (subprocess.SubprocessError, OSError):
                continue
            if res.returncode == 0 and local_tmp.is_file():
                raw = local_tmp.read_text(encoding="utf-8", errors="replace")
                (target_dir / fname).write_text(_redact_light_json_text(raw), encoding="utf-8", newline="\n")
                pulled_files.append(fname)
                if fname == "spts_diag.json":
                    try:
                        diag = json.loads(raw)
                        if isinstance(diag, dict):
                            ug = diag.get("updateGuard")
                            if isinstance(ug, dict) and ug.get("placeVersion") is not None:
                                place_version = str(ug["placeVersion"])
                    except (ValueError, json.JSONDecodeError):
                        pass

        try:
            ls_res = subprocess.run(
                [str(adb), "-s", serial, "shell", f"ls -1 {shlex.quote(GENESIS_HUB_REMOTE_ROOT + '/settings/SPTS')} 2>/dev/null"],
                capture_output=True,
                text=True,
                timeout=6,
                creationflags=_CREATE_NO_WINDOW,
            )
            setting_names = [line.strip() for line in (ls_res.stdout or "").splitlines() if line.strip().endswith(".json")]
        except (subprocess.SubprocessError, OSError):
            setting_names = []

        for sname in setting_names:
            local_tmp = tmp_dir / f"settings_{sname}"
            remote_file = f"{GENESIS_HUB_REMOTE_ROOT}/settings/SPTS/{sname}"
            try:
                res = subprocess.run(
                    [str(adb), "-s", serial, "pull", remote_file, str(local_tmp)],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    creationflags=_CREATE_NO_WINDOW,
                )
            except (subprocess.SubprocessError, OSError):
                continue
            if res.returncode == 0 and local_tmp.is_file():
                raw = local_tmp.read_text(encoding="utf-8", errors="replace")
                (settings_dst / sname).write_text(_redact_light_json_text(raw), encoding="utf-8", newline="\n")
                pulled_files.append(f"settings/SPTS/{sname}")

        dumps_pulled = 0
        missing_versions_pulled: list[str] = []
        marker = dumps_dir / ".last_place_version.txt"
        prev_ver = marker.read_text(encoding="utf-8", errors="replace").strip() if marker.is_file() else ""
        remote_versions = _discover_remote_spts_dump_versions(adb, serial)
        missing_remote_versions: list[tuple[str, str]] = []
        for folder, ver in remote_versions:
            local_ver_dir = dumps_dir / folder / ver
            if not local_ver_dir.is_dir():
                missing_remote_versions.append((folder, ver))
            elif not (local_ver_dir / "UpdateDiff.json").is_file():
                remote_diff = f"{GENESIS_HUB_REMOTE_ROOT}/dumps/{folder}/{ver}/UpdateDiff.json"
                if _remote_file_exists(adb, serial, remote_diff):
                    missing_remote_versions.append((folder, ver))

        has_remote_place_ver = bool(
            place_version and any(ver == f"v{place_version}" for _folder, ver in remote_versions)
        )
        should_pull_dumps = (
            include_dumps
            or bool(missing_remote_versions)
            or (bool(place_version) and place_version != prev_ver and has_remote_place_ver)
        )

        if should_pull_dumps:
            dumps_dir.mkdir(parents=True, exist_ok=True)
            if include_dumps:
                try:
                    d_ls = subprocess.run(
                        [str(adb), "-s", serial, "shell", f"ls -1 {shlex.quote(GENESIS_HUB_REMOTE_ROOT + '/dumps')} 2>/dev/null"],
                        capture_output=True,
                        text=True,
                        timeout=8,
                        creationflags=_CREATE_NO_WINDOW,
                    )
                    dump_folders = [
                        line.strip()
                        for line in (d_ls.stdout or "").splitlines()
                        if line.strip()
                        and "warnetopia" not in line.strip().lower()
                        and "super_power_training_simulator" in line.strip().lower()
                    ]
                except (subprocess.SubprocessError, OSError):
                    dump_folders = []
            else:
                target_folders = {folder for folder, _ver in missing_remote_versions}
                if place_version and place_version != prev_ver and has_remote_place_ver:
                    target_folders.update(
                        folder for folder, ver in remote_versions if ver == f"v{place_version}"
                    )
                dump_folders = sorted(target_folders)

            for folder in dump_folders:
                local_dump_dir = tmp_dir / "dumps" / folder
                local_dump_dir.parent.mkdir(parents=True, exist_ok=True)
                try:
                    pull_d = subprocess.run(
                        [str(adb), "-s", serial, "pull", f"{GENESIS_HUB_REMOTE_ROOT}/dumps/{folder}", str(local_dump_dir)],
                        capture_output=True,
                        text=True,
                        timeout=45,
                        creationflags=_CREATE_NO_WINDOW,
                    )
                except (subprocess.SubprocessError, OSError):
                    continue
                if pull_d.returncode != 0 or not local_dump_dir.is_dir():
                    continue
                for fpath in local_dump_dir.rglob("*"):
                    if not fpath.is_file():
                        continue
                    rel = fpath.relative_to(local_dump_dir)
                    if any(part in _OBSOLETE_DUMP_VERSIONS for part in rel.parts):
                        continue
                    if fpath.stat().st_size > _DUMP_MAX_BYTES:
                        continue
                    out_file = dumps_dir / folder / rel
                    out_file.parent.mkdir(parents=True, exist_ok=True)
                    out_file.write_bytes(fpath.read_bytes())
                    dumps_pulled += 1

            for folder, ver in missing_remote_versions:
                if (dumps_dir / folder / ver).is_dir():
                    missing_versions_pulled.append(f"{folder}/{ver}")

        if place_version and dumps_dir.is_dir():
            place_ver_present = any(
                p.is_dir() and "super_power_training_simulator" in p.parent.name.lower()
                for p in dumps_dir.glob(f"*/v{place_version}")
            )
            if place_ver_present:
                marker.write_text(place_version, encoding="utf-8", newline="\n")

    return {
        "ok": len(pulled_files) > 0,
        "serial": serial,
        "pulled_count": len(pulled_files),
        "pulled_files": pulled_files,
        "dumps_pulled": dumps_pulled,
        "missing_versions_pulled": missing_versions_pulled,
        "place_version": place_version,
        "detail": f"Pulled {len(pulled_files)} live files" + (f" + {dumps_pulled} dump files" if dumps_pulled else ""),
    }
