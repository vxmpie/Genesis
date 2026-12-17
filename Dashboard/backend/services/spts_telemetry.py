import asyncio
import copy
import json
import subprocess
import threading
import time
from datetime import datetime, timezone
from typing import Any

from backend.core.events import broadcast_payload_threadsafe
from backend.services.discord_notifier import NotificationEvent, notifier
from backend.services.mumu_monitor import find_mumu_adb, get_mumu_instances

_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

SPTS_DIAG_REMOTE_PATH = "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/spts_diag.json"
SPTS_POLL_INTERVAL_SECONDS = 30
SPTS_STALE_THRESHOLD_SECONDS = 120
SPTS_STALL_STALE_THRESHOLD_SECONDS = 180
SPTS_ALERT_COOLDOWN_SECONDS = 300

_PRIMARY_TRAIN_MODES = frozenset(
    {"Train FS", "Train BT", "Train PP", "Train JF", "Train MS"}
)

_spts_lock = threading.RLock()
_spts_instances: dict[str, dict[str, Any]] = {}
_spts_primary_serial: str | None = None
_spts_last_poll_at: str | None = None
_spts_last_error: str | None = None
_spts_prev_state: dict[str, dict[str, Any]] = {}
_spts_alert_cooldowns: dict[str, float] = {}


# --- Formatting Helpers ---
def format_compact_number(value: Any) -> str:
    try:
        num = float(value)
    except (TypeError, ValueError):
        return "0"
    if num != num or num == float("inf") or num == float("-inf"):
        return "0"
    sign = "-" if num < 0 else ""
    num = abs(num)
    if num < 1000:
        if num == int(num):
            return f"{sign}{int(num)}"
        return f"{sign}{num:.1f}"
    suffixes = (
        "",
        "K",
        "M",
        "B",
        "T",
        "Qa",
        "Qi",
        "Sx",
        "Sp",
        "Oc",
        "No",
        "Dc",
        "Ud",
        "Dd",
        "Td",
    )
    idx = 0
    while num >= 1000.0 and idx < len(suffixes) - 1:
        num /= 1000.0
        idx += 1
    if num >= 100:
        return f"{sign}{num:.1f}{suffixes[idx]}"
    return f"{sign}{num:.2f}{suffixes[idx]}"


def format_duration_seconds(seconds: Any) -> str:
    try:
        total = int(float(seconds))
    except (TypeError, ValueError):
        return "N/A"
    if total < 0:
        return "N/A"
    if total < 60:
        return f"{total}s"
    mins, secs = divmod(total, 60)
    if mins < 60:
        return f"{mins}m {secs}s"
    hours, mins = divmod(mins, 60)
    if hours < 24:
        return f"{hours}h {mins}m"
    days, hours = divmod(hours, 24)
    return f"{days}d {hours}h"


def _parse_diag_timestamp(ts_str: Any, fallback_epoch: float) -> float:
    if isinstance(ts_str, str) and ts_str.strip():
        clean = ts_str.strip()
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S"):
            try:
                dt = datetime.strptime(clean, fmt)
                return dt.timestamp()
            except ValueError:
                continue
    return fallback_epoch


def _safe_float(val: Any, default: float = 0.0) -> float:
    try:
        num = float(val)
        if num != num or num == float("inf") or num == float("-inf"):
            return default
        return num
    except (TypeError, ValueError):
        return default


def _safe_int(val: Any, default: int = 0) -> int:
    try:
        return int(float(val))
    except (TypeError, ValueError):
        return default


def _extract_primary_stat(active_mode: str, rate_health: dict[str, Any]) -> str:
    mode = str(active_mode or "").strip()
    if mode.startswith("Train "):
        return mode.split(" ", 1)[1].strip()
    rh_stat = str(rate_health.get("stat") or "").strip()
    return rh_stat or "FS"


def _format_rate_display(per_sec: float) -> str:
    if per_sec <= 0:
        return "0/hr"
    per_hr = per_sec * 3600.0
    return f"{format_compact_number(per_hr)}/hr"


def _normalize_eta(raw_eta: Any) -> dict[str, Any]:
    if not isinstance(raw_eta, dict):
        return {
            "stat": "",
            "eta_sec": None,
            "display": "N/A",
            "quest_no": None,
            "summary": "N/A",
        }
    stat = str(raw_eta.get("stat") or raw_eta.get("targetStat") or "").strip()
    eta_sec = raw_eta.get("etaSec")
    if eta_sec is None:
        eta_sec = raw_eta.get("seconds")
    eta_val = _safe_float(eta_sec, -1.0) if eta_sec is not None else -1.0
    eta_display = (
        str(raw_eta.get("etaText") or "").strip()
        or (format_duration_seconds(eta_val) if eta_val >= 0 else "N/A")
    )
    quest_no = raw_eta.get("questNo") or raw_eta.get("mainQuestNo")
    summary_parts = []
    if stat:
        summary_parts.append(stat)
    if eta_display != "N/A":
        summary_parts.append(eta_display)
    elif raw_eta.get("status"):
        summary_parts.append(str(raw_eta.get("status")))
    return {
        "stat": stat,
        "eta_sec": round(eta_val, 1) if eta_val >= 0 else None,
        "display": eta_display,
        "quest_no": _safe_int(quest_no) if quest_no is not None else None,
        "summary": " | ".join(summary_parts) if summary_parts else "N/A",
    }


def _normalize_bt_ladder(raw_bt: Any) -> dict[str, Any]:
    if not isinstance(raw_bt, dict):
        return {
            "active": False,
            "overclock": False,
            "overclock_state": "OFF",
            "tier": "",
            "current_step": "",
            "next_step": "",
            "hp_bt_ratio": None,
            "baseline_rate_per_sec": None,
            "active_net_rate_per_sec": None,
            "text": "",
            "display": "Inactive",
        }
    oc_state = str(raw_bt.get("overclockState") or "").strip().upper()
    current_step = str(
        raw_bt.get("currentStep")
        or raw_bt.get("currentZone")
        or raw_bt.get("tier")
        or raw_bt.get("targetLabel")
        or ""
    ).strip()
    next_step = str(raw_bt.get("nextStep") or "").strip()
    text = str(raw_bt.get("text") or "").strip()

    if oc_state:
        overclock = oc_state in ("BASELINING", "PROBING", "ACTIVE", "GATE-LOCKED")
        active = oc_state != "OFF"
        if current_step:
            display = f"{oc_state} | {current_step}"
        elif text:
            display = f"{oc_state} | {text}"
        else:
            display = oc_state
    else:
        overclock = bool(raw_bt.get("overclock") or raw_bt.get("isOverclock"))
        active = bool(raw_bt.get("active") or raw_bt.get("enabled") or overclock)
        state_label = "Overclock" if overclock else ("Active" if active else "Idle")
        display = f"{state_label} ({current_step})" if current_step else state_label

    return {
        "active": active,
        "overclock": overclock,
        "overclock_state": oc_state or ("ACTIVE" if overclock else "OFF"),
        "tier": current_step,
        "current_step": current_step,
        "next_step": next_step,
        "hp_bt_ratio": _safe_float(raw_bt.get("hpBtRatio"), 0.0) if raw_bt.get("hpBtRatio") is not None else None,
        "baseline_rate_per_sec": (
            _safe_float(raw_bt.get("baselineRatePerSec"), 0.0)
            if raw_bt.get("baselineRatePerSec") is not None
            else None
        ),
        "active_net_rate_per_sec": (
            _safe_float(raw_bt.get("activeNetRatePerSec"), 0.0)
            if raw_bt.get("activeNetRatePerSec") is not None
            else None
        ),
        "text": text,
        "display": display,
    }


def _normalize_presence_aura(raw_aura: Any) -> dict[str, Any]:
    if not isinstance(raw_aura, dict):
        return {
            "active": False,
            "name": "None",
            "item_id": None,
            "stat": "",
            "primary_bonus": None,
            "verified": False,
            "display": "None",
        }
    name = str(
        raw_aura.get("itemName")
        or raw_aura.get("name")
        or raw_aura.get("auraName")
        or "None"
    ).strip() or "None"
    stat = str(raw_aura.get("stat") or "").strip()
    primary_bonus = raw_aura.get("primaryBonus")
    legacy_bonus = str(raw_aura.get("bonusText") or raw_aura.get("multText") or "").strip()
    active = bool(raw_aura.get("active") or raw_aura.get("enabled") or name != "None")

    bonus_str = ""
    if isinstance(primary_bonus, (int, float)) and primary_bonus > 0:
        bonus_str = format_compact_number(primary_bonus)
    elif isinstance(primary_bonus, str) and primary_bonus.strip():
        bonus_str = primary_bonus.strip().lstrip("+")

    if name == "None":
        display = "None"
    elif bonus_str and stat:
        display = f"{name} (+{bonus_str} {stat})"
    elif bonus_str:
        display = f"{name} (+{bonus_str})"
    elif legacy_bonus:
        display = f"{name} ({legacy_bonus})"
    else:
        display = name

    return {
        "active": active,
        "name": name,
        "item_id": raw_aura.get("itemId"),
        "stat": stat,
        "primary_bonus": primary_bonus,
        "verified": bool(raw_aura.get("verified", False)),
        "display": display,
    }


def _normalize_token_roi(raw_roi: Any) -> dict[str, Any]:
    if not isinstance(raw_roi, dict):
        return {
            "best_stat": "",
            "gain_pct": 0.0,
            "next_price": None,
            "next_multi": None,
            "eta_saved_sec": None,
            "current_tokens": None,
            "can_afford": False,
            "display": "N/A",
        }
    best = str(
        raw_roi.get("bestStat")
        or raw_roi.get("recommended")
        or raw_roi.get("stat")
        or ""
    ).strip()
    gain_pct = _safe_float(raw_roi.get("roiPct") or raw_roi.get("gainPct"), 0.0)
    summary_text = str(raw_roi.get("summaryText") or "").strip()
    next_price = raw_roi.get("nextPrice")
    cost = next_price if next_price is not None else raw_roi.get("cost")
    eta_saved_sec = raw_roi.get("etaSavedSec")

    if summary_text:
        display = summary_text
    elif best and gain_pct > 0:
        display = f"{best} (+{gain_pct:.1f}%)"
    elif best and cost is not None:
        if eta_saved_sec is not None and _safe_float(eta_saved_sec, -1.0) >= 0:
            display = f"{best} ({format_compact_number(cost)} Tok | -{format_duration_seconds(eta_saved_sec)})"
        else:
            display = f"{best} ({format_compact_number(cost)} Tok)"
    elif best:
        display = best
    else:
        display = "N/A"

    return {
        "best_stat": best,
        "gain_pct": round(gain_pct, 1),
        "next_price": next_price,
        "next_multi": raw_roi.get("nextMulti"),
        "eta_saved_sec": eta_saved_sec,
        "current_tokens": raw_roi.get("currentTokens"),
        "can_afford": bool(raw_roi.get("canAfford", False)),
        "display": display,
    }


def normalize_spts_snapshot(
    raw: dict[str, Any],
    serial: str = "",
    instance_name: str = "",
    instance_index: int | None = None,
    pulled_at: float | None = None,
    now_epoch: float | None = None,
) -> dict[str, Any]:
    now = now_epoch if now_epoch is not None else time.time()
    pull_ts = pulled_at if pulled_at is not None else now
    diag_ts_str = str(raw.get("timestamp") or "")
    diag_epoch = _parse_diag_timestamp(diag_ts_str, pull_ts)
    stale_seconds = max(0, int(now - diag_epoch))
    is_stale = stale_seconds > SPTS_STALE_THRESHOLD_SECONDS

    stats_raw = raw.get("stats") if isinstance(raw.get("stats"), dict) else {}
    rates_raw = raw.get("rates") if isinstance(raw.get("rates"), dict) else {}
    rate_health_raw = raw.get("rateHealth") if isinstance(raw.get("rateHealth"), dict) else {}
    perf_raw = raw.get("perf") if isinstance(raw.get("perf"), dict) else {}
    guard_raw = raw.get("updateGuard") if isinstance(raw.get("updateGuard"), dict) else {}
    actions_raw = raw.get("recentActions") if isinstance(raw.get("recentActions"), list) else []

    active_mode = str(raw.get("activeMode") or "Idle").strip()
    primary_stat = _extract_primary_stat(active_mode, rate_health_raw)

    formatted_stats: dict[str, str] = {}
    for key in ("FS", "BT", "PP", "JF", "MS", "TP", "Tokens", "Shards", "Reputation"):
        if key in stats_raw:
            formatted_stats[key] = format_compact_number(stats_raw.get(key))

    main_quest_no = _safe_int(stats_raw.get("MainQuestNo"), 0)

    formatted_rates: dict[str, str] = {}
    for key, val in rates_raw.items():
        if isinstance(val, (int, float)):
            num_hr = _safe_float(val)
            formatted_rates[str(key)] = f"{format_compact_number(num_hr)}/hr" if num_hr > 0 else "0/hr"
        elif isinstance(val, dict):
            if "perHour" in val or "ratePerHour" in val:
                per_hr = _safe_float(val.get("perHour") or val.get("ratePerHour") or 0.0)
                formatted_rates[str(key)] = f"{format_compact_number(per_hr)}/hr" if per_hr > 0 else "0/hr"
            else:
                per_sec = _safe_float(val.get("perSec") or val.get("ratePerSec") or 0.0)
                formatted_rates[str(key)] = _format_rate_display(per_sec)

    rh_cur = _safe_float(rate_health_raw.get("currentRatePerSec"), 0.0)
    rh_peak = _safe_float(rate_health_raw.get("peakRatePerSec"), 0.0)
    rh_ratio = _safe_float(rate_health_raw.get("ratioPct"), 100.0)
    rh_status = str(rate_health_raw.get("status") or "OK").upper()
    if rh_status not in ("OK", "DEGRADED", "STALLED"):
        rh_status = "OK"

    live_rate_hr = _format_rate_display(rh_cur)
    if rh_cur <= 0 and primary_stat in formatted_rates:
        live_rate_hr = formatted_rates[primary_stat]

    recent_actions: list[dict[str, str]] = []
    for item in actions_raw[-5:]:
        if isinstance(item, dict):
            recent_actions.append(
                {
                    "t": str(item.get("t") or ""),
                    "tag": str(item.get("tag") or "SYS"),
                    "detail": str(item.get("detail") or ""),
                }
            )
    recent_actions.reverse()

    fps = _safe_int(perf_raw.get("fps"), 0)
    ram_mb = round(_safe_float(perf_raw.get("ramMB"), 0.0), 1)
    hp_pct = round(_safe_float(raw.get("hpPct"), 100.0), 1)
    deaths = _safe_int(raw.get("deaths"), 0)
    grief_deaths = _safe_int(raw.get("griefDeaths"), 0)
    mob_kills = _safe_int(raw.get("mobKills"), 0)

    return {
        "serial": serial,
        "instance_name": instance_name,
        "instance_index": instance_index,
        "app": str(raw.get("app") or "SPTS"),
        "version": str(raw.get("version") or ""),
        "commit": str(raw.get("commit") or ""),
        "timestamp": diag_ts_str,
        "pulled_at": datetime.fromtimestamp(pull_ts, tz=timezone.utc).isoformat().replace("+00:00", "Z"),
        "stale_seconds": stale_seconds,
        "is_stale": is_stale,
        "active_mode": active_mode,
        "doing": str(raw.get("doing") or ""),
        "current_zone": str(raw.get("currentZone") or "Unknown"),
        "rank_name": str(raw.get("rankName") or stats_raw.get("Rank") or "Unknown"),
        "main_quest_no": main_quest_no,
        "next_quest_summary": str(raw.get("nextQuestSummary") or "N/A"),
        "primary_stat": primary_stat,
        "live_rate_display": live_rate_hr,
        "stats": stats_raw,
        "stats_formatted": formatted_stats,
        "rates_formatted": formatted_rates,
        "training_eta": _normalize_eta(raw.get("trainingEta")),
        "bt_ladder": _normalize_bt_ladder(raw.get("btLadder")),
        "presence_aura": _normalize_presence_aura(raw.get("presenceAura")),
        "token_roi": _normalize_token_roi(raw.get("tokenRoi")),
        "rate_health": {
            "status": rh_status,
            "stat": primary_stat,
            "current_rate_per_sec": rh_cur,
            "peak_rate_per_sec": rh_peak,
            "ratio_pct": round(rh_ratio, 1),
            "stalled_sec": _safe_int(rate_health_raw.get("stalledSec"), 0),
            "reason": str(rate_health_raw.get("reason") or "Healthy"),
        },
        "hp_pct": hp_pct,
        "deaths": deaths,
        "grief_deaths": grief_deaths,
        "mob_kills": mob_kills,
        "is_dead": bool(raw.get("isDead", False)),
        "perf": {
            "fps": fps,
            "ram_mb": ram_mb,
            "display": f"{fps} FPS / {ram_mb:.0f} MB",
        },
        "update_guard": {
            "paused": bool(guard_raw.get("paused", False)),
            "place_version": _safe_int(guard_raw.get("placeVersion"), 0),
            "info": str(guard_raw.get("info") or ""),
        },
        "recent_actions": recent_actions,
    }


# --- ADB Pull & Alert Transition Engine ---
def _pull_diag_json_via_adb(adb_path: str, serial: str) -> dict[str, Any] | None:
    for cmd_args in (
        [adb_path, "-s", serial, "exec-out", "cat", SPTS_DIAG_REMOTE_PATH],
        [adb_path, "-s", serial, "shell", "cat", SPTS_DIAG_REMOTE_PATH],
    ):
        try:
            res = subprocess.run(
                cmd_args,
                capture_output=True,
                timeout=8,
                creationflags=_CREATE_NO_WINDOW,
            )
            if res.returncode != 0 or not res.stdout:
                continue
            text = res.stdout.decode("utf-8", errors="replace").strip()
            if not text or not text.startswith("{"):
                continue
            parsed = json.loads(text)
            if isinstance(parsed, dict):
                return parsed
        except (subprocess.TimeoutExpired, json.JSONDecodeError, OSError):
            continue
    return None


def _can_emit_alert(cooldown_key: str, now_epoch: float) -> bool:
    last_ts = _spts_alert_cooldowns.get(cooldown_key, 0.0)
    if (now_epoch - last_ts) < SPTS_ALERT_COOLDOWN_SECONDS:
        return False
    _spts_alert_cooldowns[cooldown_key] = now_epoch
    return True


def evaluate_spts_transitions(
    snapshot: dict[str, Any],
    roblox_running: bool = True,
    now_epoch: float | None = None,
) -> list[NotificationEvent]:
    now = now_epoch if now_epoch is not None else time.time()
    serial = str(snapshot.get("serial") or "default")
    inst_label = str(snapshot.get("instance_name") or serial)
    rh = snapshot.get("rate_health") or {}
    cur_rh_status = str(rh.get("status") or "OK")
    cur_stale_sec = _safe_int(snapshot.get("stale_seconds"), 0)
    cur_mode = str(snapshot.get("active_mode") or "")
    cur_quest = _safe_int(snapshot.get("main_quest_no"), 0)
    cur_rank = str(snapshot.get("rank_name") or "")
    cur_place_ver = _safe_int((snapshot.get("update_guard") or {}).get("place_version"), 0)

    events: list[NotificationEvent] = []
    prev = _spts_prev_state.get(serial)

    if prev is None:
        _spts_prev_state[serial] = {
            "rate_status": cur_rh_status,
            "stale_alerted": cur_stale_sec >= SPTS_STALL_STALE_THRESHOLD_SECONDS,
            "active_mode": cur_mode,
            "main_quest_no": cur_quest,
            "rank_name": cur_rank,
            "place_version": cur_place_ver,
        }
        return events

    prev_rh_status = str(prev.get("rate_status") or "OK")
    if cur_rh_status in ("STALLED", "DEGRADED") and cur_rh_status != prev_rh_status:
        if _can_emit_alert(f"stall:{serial}:{cur_rh_status}", now):
            severity = "critical" if cur_rh_status == "STALLED" else "warning"
            events.append(
                NotificationEvent(
                    event_type="spts_stall",
                    severity=severity,
                    title=f"SPTS Rate {cur_rh_status} ({inst_label})",
                    description=str(rh.get("reason") or f"Rate status changed to {cur_rh_status}"),
                    dedupe_key=f"spts_stall:{serial}:{cur_rh_status}",
                    fields=[
                        {"name": "Mode", "value": cur_mode or "N/A", "inline": True},
                        {"name": "Live Rate", "value": str(snapshot.get("live_rate_display") or "0/hr"), "inline": True},
                        {"name": "Ratio vs Peak", "value": f"{rh.get('ratio_pct', 0)}%", "inline": True},
                    ],
                )
            )

    is_critically_stale = roblox_running and cur_stale_sec >= SPTS_STALL_STALE_THRESHOLD_SECONDS
    prev_stale_alerted = bool(prev.get("stale_alerted", False))
    if is_critically_stale and not prev_stale_alerted:
        if _can_emit_alert(f"stale:{serial}", now):
            events.append(
                NotificationEvent(
                    event_type="spts_stall",
                    severity="critical",
                    title=f"SPTS Telemetry Stale ({inst_label})",
                    description=f"Snapshot age reached {cur_stale_sec}s while Roblox is running.",
                    dedupe_key=f"spts_stale:{serial}",
                    fields=[
                        {"name": "Snapshot Age", "value": format_duration_seconds(cur_stale_sec), "inline": True},
                        {"name": "Last Mode", "value": cur_mode or "N/A", "inline": True},
                    ],
                )
            )

    prev_mode = str(prev.get("active_mode") or "")
    if (
        cur_mode in _PRIMARY_TRAIN_MODES
        and prev_mode in _PRIMARY_TRAIN_MODES
        and cur_mode != prev_mode
    ):
        if _can_emit_alert(f"mode:{serial}:{prev_mode}->{cur_mode}", now):
            events.append(
                NotificationEvent(
                    event_type="spts_milestone",
                    severity="info",
                    title=f"SPTS Stat Switch ({inst_label})",
                    description=f"Training switched from {prev_mode} to {cur_mode}.",
                    dedupe_key=f"spts_mode:{serial}:{cur_mode}",
                    fields=[
                        {"name": "Zone", "value": str(snapshot.get("current_zone") or "Unknown"), "inline": True},
                        {"name": "Main Quest", "value": f"#{cur_quest}", "inline": True},
                    ],
                )
            )

    prev_quest = _safe_int(prev.get("main_quest_no"), 0)
    if cur_quest > prev_quest and prev_quest > 0:
        if _can_emit_alert(f"quest:{serial}:{cur_quest}", now):
            events.append(
                NotificationEvent(
                    event_type="spts_milestone",
                    severity="info",
                    title=f"SPTS Main Quest Advance ({inst_label})",
                    description=f"MainQuestNo advanced from #{prev_quest} to #{cur_quest}.",
                    dedupe_key=f"spts_quest:{serial}:{cur_quest}",
                    fields=[
                        {"name": "Next Quest", "value": str(snapshot.get("next_quest_summary") or "N/A"), "inline": False},
                    ],
                )
            )

    prev_rank = str(prev.get("rank_name") or "")
    if cur_rank and prev_rank and cur_rank != prev_rank and cur_rank != "Unknown":
        if _can_emit_alert(f"rank:{serial}:{cur_rank}", now):
            events.append(
                NotificationEvent(
                    event_type="spts_milestone",
                    severity="info",
                    title=f"SPTS Rank Up ({inst_label})",
                    description=f"Rank progressed from {prev_rank} to {cur_rank}.",
                    dedupe_key=f"spts_rank:{serial}:{cur_rank}",
                    fields=[
                        {"name": "Zone", "value": str(snapshot.get("current_zone") or "Unknown"), "inline": True},
                    ],
                )
            )

    prev_place_ver = _safe_int(prev.get("place_version"), 0)
    if cur_place_ver > 0 and prev_place_ver > 0 and cur_place_ver != prev_place_ver:
        if _can_emit_alert(f"updateguard:{serial}:{cur_place_ver}", now):
            paused = bool((snapshot.get("update_guard") or {}).get("paused", False))
            events.append(
                NotificationEvent(
                    event_type="spts_milestone",
                    severity="warning" if paused else "info",
                    title=f"SPTS Update Guard Version Change ({inst_label})",
                    description=f"PlaceVersion changed from {prev_place_ver} to {cur_place_ver}.",
                    dedupe_key=f"spts_update:{serial}:{cur_place_ver}",
                    fields=[
                        {"name": "Guard Paused", "value": "YES" if paused else "NO", "inline": True},
                        {"name": "Info", "value": str((snapshot.get("update_guard") or {}).get("info") or "N/A"), "inline": True},
                    ],
                )
            )

    prev["rate_status"] = cur_rh_status
    prev["stale_alerted"] = is_critically_stale
    if cur_mode in _PRIMARY_TRAIN_MODES:
        prev["active_mode"] = cur_mode
    elif not prev.get("active_mode"):
        prev["active_mode"] = cur_mode
    if cur_quest > 0:
        prev["main_quest_no"] = cur_quest
    if cur_rank and cur_rank != "Unknown":
        prev["rank_name"] = cur_rank
    if cur_place_ver > 0:
        prev["place_version"] = cur_place_ver

    return events


def poll_spts_telemetry_once() -> dict[str, Any]:
    global _spts_primary_serial, _spts_last_poll_at, _spts_last_error
    now = time.time()
    adb = find_mumu_adb()
    instances = get_mumu_instances()
    running_instances = [inst for inst in instances if inst.get("running")]

    pending_events: list[NotificationEvent] = []
    updated_any = False

    if not adb:
        with _spts_lock:
            _spts_last_poll_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
            _spts_last_error = "adb.exe not found"
        return get_spts_telemetry_status()

    for inst in running_instances:
        port = inst.get("adb_port")
        if not port:
            continue
        serial = f"127.0.0.1:{port}"
        inst_name = str(inst.get("name") or f"MuMu #{inst.get('index', '?')}")
        inst_idx = inst.get("index")
        roblox_running = bool(inst.get("roblox_running", False))

        raw = _pull_diag_json_via_adb(str(adb), serial)
        if raw is not None:
            normalized = normalize_spts_snapshot(
                raw,
                serial=serial,
                instance_name=inst_name,
                instance_index=inst_idx,
                pulled_at=now,
                now_epoch=now,
            )
            with _spts_lock:
                _spts_instances[serial] = {
                    "snapshot": normalized,
                    "pulled_at": now,
                    "roblox_running": roblox_running,
                }
                _spts_primary_serial = serial
                _spts_last_error = None
            updated_any = True
            pending_events.extend(
                evaluate_spts_transitions(normalized, roblox_running=roblox_running, now_epoch=now)
            )
        else:
            with _spts_lock:
                existing = _spts_instances.get(serial)
                if existing and isinstance(existing.get("snapshot"), dict):
                    snap = existing["snapshot"]
                    diag_epoch = _parse_diag_timestamp(snap.get("timestamp"), existing.get("pulled_at", now))
                    snap["stale_seconds"] = max(0, int(now - diag_epoch))
                    snap["is_stale"] = snap["stale_seconds"] > SPTS_STALE_THRESHOLD_SECONDS
                    existing["roblox_running"] = roblox_running
                    pending_events.extend(
                        evaluate_spts_transitions(snap, roblox_running=roblox_running, now_epoch=now)
                    )

    with _spts_lock:
        _spts_last_poll_at = datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
        if not running_instances:
            _spts_last_error = None

    for ev in pending_events:
        notifier.emit(ev)

    status = get_spts_telemetry_status()
    if updated_any or pending_events:
        broadcast_payload_threadsafe({"type": "spts_update", "data": status})
    return status


def get_spts_telemetry_status() -> dict[str, Any]:
    now = time.time()
    with _spts_lock:
        instances_out: list[dict[str, Any]] = []
        primary_snap: dict[str, Any] | None = None
        primary_roblox_running = False

        for serial, entry in _spts_instances.items():
            snap = copy.deepcopy(entry.get("snapshot"))
            if not isinstance(snap, dict):
                continue
            diag_epoch = _parse_diag_timestamp(snap.get("timestamp"), float(entry.get("pulled_at", now)))
            snap["stale_seconds"] = max(0, int(now - diag_epoch))
            snap["is_stale"] = snap["stale_seconds"] > SPTS_STALE_THRESHOLD_SECONDS
            instances_out.append(snap)
            if serial == _spts_primary_serial or primary_snap is None:
                primary_snap = snap
                primary_roblox_running = bool(entry.get("roblox_running", False))

        return {
            "available": primary_snap is not None,
            "last_poll_at": _spts_last_poll_at,
            "active_serial": primary_snap.get("serial") if primary_snap else None,
            "active_instance_name": primary_snap.get("instance_name") if primary_snap else None,
            "active_instance_index": primary_snap.get("instance_index") if primary_snap else None,
            "roblox_running": primary_roblox_running,
            "stale_seconds": primary_snap.get("stale_seconds") if primary_snap else None,
            "is_stale": bool(primary_snap.get("is_stale")) if primary_snap else False,
            "snapshot": primary_snap,
            "instances": instances_out,
            "last_error": _spts_last_error,
        }


def reset_spts_telemetry_state() -> None:
    with _spts_lock:
        _spts_instances.clear()
        _spts_prev_state.clear()
        _spts_alert_cooldowns.clear()
        global _spts_primary_serial, _spts_last_poll_at, _spts_last_error
        _spts_primary_serial = None
        _spts_last_poll_at = None
        _spts_last_error = None


async def spts_telemetry_loop() -> None:
    await asyncio.sleep(3.0)
    while True:
        try:
            await asyncio.to_thread(poll_spts_telemetry_once)
        except asyncio.CancelledError:
            break
        except Exception:
            pass
        await asyncio.sleep(SPTS_POLL_INTERVAL_SECONDS)
