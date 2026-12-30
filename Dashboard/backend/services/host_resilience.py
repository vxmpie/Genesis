from __future__ import annotations

import asyncio
import copy
import json
import os
import re
import subprocess
import threading
import time
from datetime import datetime
from typing import Any

from backend.core.config import CONFIG, CONFIG_LOCK, DATA_DIR, mask_config_for_client, save_config
from backend.core.events import add_event
from backend.services.discord_notifier import NotificationEvent, notifier
from backend.services.discord_roblox import (
    _parse_delta_key_dict,
    send_spts_remote_command_adb,
)
from backend.services.mumu_monitor import (
    check_mumu_health,
    find_mumu_adb,
    get_adb_port_for_instance,
    get_instance_place_id,
    governor_instance_action,
    recover_roblox_instance,
)
from backend.services.roblox_watchdog import (
    DELTA_KEY_STATE_REMOTE_PATH,
    SPTS_DIAG_REMOTE_PATH,
    read_adb_json_file,
)

# --- Constants ---
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
POWER_SAVER_GUID = "a1841308-3541-4fab-bc81-f71556f20b4a"
_GUID_RE = re.compile(
    r"([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})"
)
_EXACT_GUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)
_UNSAFE_ACTIVE_MODES: frozenset[str] = frozenset(
    {"Quest", "Gear", "Evade", "UpdateGuard"}
)
_BLOCKING_KEY_STATES: frozenset[str] = frozenset({"locked", "warning", "expired"})
_RESILIENCE_STATE_PATH = DATA_DIR / "host_resilience_state.json"

_resilience_lock = threading.RLock()
_ram_valve_states: dict[str, dict[str, Any]] = {}


def _load_persisted_night_state() -> dict[str, Any]:
    default_state: dict[str, Any] = {
        "night_active": False,
        "saved_day_guid": "",
        "active_scheme_guid": "",
        "last_transition": "",
        "last_transition_at": "",
        "extreme_afk_applied": False,
        "last_check_at": "",
    }
    if _RESILIENCE_STATE_PATH.is_file():
        try:
            raw = json.loads(_RESILIENCE_STATE_PATH.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                default_state.update(
                    {
                        "night_active": bool(raw.get("night_active", False)),
                        "saved_day_guid": str(raw.get("saved_day_guid", "") or "").strip().lower(),
                        "active_scheme_guid": str(raw.get("active_scheme_guid", "") or "").strip().lower(),
                        "last_transition": str(raw.get("last_transition", "") or ""),
                        "last_transition_at": str(raw.get("last_transition_at", "") or ""),
                        "extreme_afk_applied": bool(raw.get("extreme_afk_applied", False)),
                    }
                )
        except Exception:
            pass
    return default_state


_night_state: dict[str, Any] = _load_persisted_night_state()


def _save_persisted_night_state() -> None:
    try:
        DATA_DIR.mkdir(exist_ok=True)
        tmp_path = _RESILIENCE_STATE_PATH.with_suffix(".json.tmp")
        with open(tmp_path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(_night_state, f, indent=2)
        os.replace(tmp_path, _RESILIENCE_STATE_PATH)
    except Exception:
        pass


def _get_resilience_cfg() -> dict[str, Any]:
    with CONFIG_LOCK:
        raw = CONFIG.get("resilience", {})
        return copy.deepcopy(raw) if isinstance(raw, dict) else {}


def _enqueue_notification(event: NotificationEvent) -> bool:
    loop = getattr(notifier, "_loop", None)
    if loop is not None and loop.is_running():
        loop.call_soon_threadsafe(notifier.enqueue, event)
        return True
    return bool(notifier.enqueue(event))


# --- #14 MuMu RAM Leak Auto-Valve ---
def evaluate_ram_soft_trim(
    ram_mb: float,
    state: dict,
    cfg: dict,
    now: float,
) -> tuple[bool, str, dict]:
    next_state = dict(state) if isinstance(state, dict) else {}
    now_ts = float(now)
    ram_val = float(ram_mb)

    enabled = bool(cfg.get("ram_valve_soft_trim_enabled", True))
    trim_mb = float(cfg.get("ram_valve_soft_trim_mb", 2200))
    sustain_sec = float(cfg.get("ram_valve_soft_trim_sustain_sec", 600))
    cooldown_sec = float(cfg.get("ram_valve_soft_trim_cooldown_sec", 3600))

    if not enabled:
        next_state["soft_trim_since"] = None
        next_state["soft_trim_status"] = "disabled"
        return False, "disabled", next_state

    if ram_val < trim_mb:
        next_state["soft_trim_since"] = None
        next_state["soft_trim_status"] = "ok"
        return False, "below_threshold", next_state

    soft_trim_since = next_state.get("soft_trim_since")
    if soft_trim_since is None:
        soft_trim_since = now_ts
        next_state["soft_trim_since"] = soft_trim_since

    sustained = now_ts - float(soft_trim_since)
    if sustained < sustain_sec:
        next_state["soft_trim_status"] = f"sustaining:{int(sustained)}s/{int(sustain_sec)}s"
        return False, "sustaining", next_state

    last_soft_trim_at = float(next_state.get("last_soft_trim_at") or 0.0)
    if last_soft_trim_at > 0.0 and (now_ts - last_soft_trim_at) < cooldown_sec:
        next_state["soft_trim_status"] = "blocked:cooldown"
        return False, "cooldown_active", next_state

    next_state["soft_trim_since"] = None
    next_state["last_soft_trim_at"] = now_ts
    next_state["soft_trim_count"] = int(next_state.get("soft_trim_count") or 0) + 1
    next_state["soft_trim_status"] = "trimmed"
    return True, "soft_trim", next_state


def evaluate_ram_valve(
    ram_mb: float,
    diag: dict,
    key_snap: dict,
    state: dict,
    cfg: dict,
    now: float,
) -> tuple[bool, str, dict]:
    next_state = dict(state) if isinstance(state, dict) else {}
    now_ts = float(now)
    ram_val = float(ram_mb)
    next_state["last_ram_mb"] = round(ram_val, 1)
    next_state["last_eval_at"] = now_ts

    enabled = bool(cfg.get("ram_valve_enabled", True))
    threshold_mb = float(cfg.get("ram_valve_threshold_mb", 2600))
    sustain_sec = float(cfg.get("ram_valve_sustain_sec", 300))
    cooldown_sec = float(cfg.get("ram_valve_cooldown_sec", 14400))
    min_key_sec = float(cfg.get("ram_valve_min_key_sec", 7200))

    if not enabled:
        next_state["high_since"] = None
        next_state["last_status"] = "disabled"
        return False, "disabled", next_state

    if ram_val < threshold_mb:
        next_state["high_since"] = None
        next_state["last_status"] = "ok"
        return False, "below_threshold", next_state

    high_since = next_state.get("high_since")
    if high_since is None:
        high_since = now_ts
        next_state["high_since"] = high_since

    sustained = now_ts - float(high_since)
    if sustained < sustain_sec:
        next_state["last_status"] = f"sustaining:{int(sustained)}s/{int(sustain_sec)}s"
        return False, "sustaining", next_state

    last_restart_at = float(next_state.get("last_restart_at") or 0.0)
    if last_restart_at > 0.0 and (now_ts - last_restart_at) < cooldown_sec:
        next_state["last_status"] = "blocked:cooldown"
        return False, "cooldown_active", next_state

    ks = key_snap if isinstance(key_snap, dict) else {}
    key_state = str(ks.get("state") or "").strip().lower()
    if key_state in _BLOCKING_KEY_STATES:
        next_state["last_status"] = f"blocked:delta_key_{key_state}"
        return False, f"delta_key_{key_state}", next_state

    if bool(ks.get("tracked")):
        raw_rem = ks.get("remaining_sec")
        if raw_rem is None:
            raw_rem = ks.get("remaining_s")
        if raw_rem is not None:
            try:
                if float(raw_rem) < min_key_sec:
                    next_state["last_status"] = "blocked:delta_key_min_remaining"
                    return False, "delta_key_min_remaining", next_state
            except (TypeError, ValueError):
                pass

    d = diag if isinstance(diag, dict) else {}
    update_guard = d.get("updateGuard") if isinstance(d.get("updateGuard"), dict) else {}
    if bool(update_guard.get("paused")):
        next_state["last_status"] = "blocked:update_guard_paused"
        return False, "unsafe_update_guard", next_state

    bt_retreat = d.get("btRetreat") if isinstance(d.get("btRetreat"), dict) else {}
    if bool(bt_retreat.get("active")):
        next_state["last_status"] = "blocked:bt_retreat_active"
        return False, "unsafe_bt_retreat", next_state

    if bool(d.get("combatRetreating")):
        next_state["last_status"] = "blocked:combat_retreating"
        return False, "unsafe_combat_retreat", next_state

    if bool(d.get("evading")):
        next_state["last_status"] = "blocked:evading"
        return False, "unsafe_evading", next_state

    alive_ins = d.get("aliveInsurance") if isinstance(d.get("aliveInsurance"), dict) else {}
    try:
        raw_defcon = alive_ins.get("defcon")
        defcon_val = int(raw_defcon) if raw_defcon is not None and not isinstance(raw_defcon, bool) else 2
    except (TypeError, ValueError):
        defcon_val = 2
    if bool(cfg.get("ram_valve_block_defcon1", True)) and defcon_val == 1:
        next_state["last_status"] = "blocked:alive_defcon1"
        return False, "unsafe_alive_defcon1", next_state

    active_mode = str(d.get("activeMode") or "").strip()
    if active_mode in _UNSAFE_ACTIVE_MODES:
        next_state["last_status"] = f"blocked:mode_{active_mode}"
        return False, f"unsafe_mode_{active_mode}", next_state

    doing_low = str(d.get("doing") or "").lower()
    if "talking" in doing_low or "rolling" in doing_low:
        next_state["last_status"] = "blocked:doing_busy"
        return False, "unsafe_doing", next_state

    next_state["high_since"] = None
    next_state["last_restart_at"] = now_ts
    next_state["restart_count"] = int(next_state.get("restart_count") or 0) + 1
    next_state["last_status"] = "triggered"
    return True, "triggered", next_state


def execute_ram_valve_restart(slot_idx: int, serial: str, ram_mb: float) -> dict[str, Any]:
    pause_res = send_spts_remote_command_adb(
        "toggle_pause",
        {"paused": True},
        instance_idx=slot_idx,
        wait_ack_sec=3.0,
    )
    time.sleep(3.0)
    place_id = get_instance_place_id(slot_idx, serial)
    recovered = bool(
        recover_roblox_instance(
            serial,
            place_id,
            slot_idx,
            reason="ram_valve",
        )
    )
    add_event(
        "watchdog",
        f"RAM Auto-Valve: Restarted Instance {slot_idx} ({serial}) at {ram_mb:.0f} MB (recovered={recovered})",
    )
    _enqueue_notification(
        NotificationEvent(
            event_type="watchdog_recovery",
            severity="warning" if recovered else "critical",
            title=f"RAM Auto-Valve Restart (Slot {slot_idx})",
            description=(
                f"MuMu slot {slot_idx} (`{serial}`) sustained high RAM ({ram_mb:.0f} MB). "
                f"Flushed SPTS state and triggered controlled Roblox restart."
            ),
            dedupe_key=f"ram_valve:{slot_idx}",
            fields=[
                {"name": "Slot / Serial", "value": f"#{slot_idx} ({serial})", "inline": True},
                {"name": "RAM Peak", "value": f"{ram_mb:.0f} MB", "inline": True},
                {"name": "Recovery", "value": "Success" if recovered else "Failed", "inline": True},
            ],
            channel_route="roblox_alerts",
        )
    )
    return {
        "ok": recovered,
        "slot_idx": slot_idx,
        "serial": serial,
        "ram_mb": round(float(ram_mb), 1),
        "place_id": place_id,
        "pause_cmd": pause_res,
        "recovered": recovered,
    }


def step_ram_valve_check(now: float | None = None) -> list[dict[str, Any]]:
    now_ts = float(now) if now is not None else time.time()
    cfg = _get_resilience_cfg()
    health = check_mumu_health()
    devices = health.get("devices", []) if isinstance(health, dict) else []
    threshold_mb = float(cfg.get("ram_valve_threshold_mb", 2600))
    adb = find_mumu_adb()
    actions: list[dict[str, Any]] = []

    for dev in devices:
        if not isinstance(dev, dict):
            continue
        slot_idx = int(dev.get("index") or dev.get("instance_index") or 1)
        adb_port = int(dev.get("adb_port") or get_adb_port_for_instance(slot_idx))
        serial = f"127.0.0.1:{adb_port}"
        ram_mb = float(dev.get("ram_mb") or 0.0)
        slot_key = str(slot_idx)

        diag: dict[str, Any] = {}
        key_snap: dict[str, Any] = {"tracked": False, "state": "untracked", "remaining_sec": None}
        if bool(cfg.get("ram_valve_enabled", True)) and ram_mb >= threshold_mb and adb:
            raw_diag = read_adb_json_file(adb, serial, SPTS_DIAG_REMOTE_PATH)
            if isinstance(raw_diag, dict):
                diag = raw_diag
            raw_key = read_adb_json_file(adb, serial, DELTA_KEY_STATE_REMOTE_PATH)
            key_embedded = diag.get("deltaKey") if isinstance(diag.get("deltaKey"), dict) else None
            key_snap = _parse_delta_key_dict(raw_key or key_embedded or None, serial=serial, now_ts=now_ts)

        with _resilience_lock:
            prev_state = _ram_valve_states.get(slot_key, {})
            should_trim, trim_reason, trim_state = evaluate_ram_soft_trim(
                ram_mb=ram_mb,
                state=prev_state,
                cfg=cfg,
                now=now_ts,
            )
            should_restart, reason, next_state = evaluate_ram_valve(
                ram_mb=ram_mb,
                diag=diag,
                key_snap=key_snap,
                state=trim_state,
                cfg=cfg,
                now=now_ts,
            )
            next_state["serial"] = serial
            should_alert_defcon1 = False
            if reason == "unsafe_alive_defcon1":
                last_alert_at = float(next_state.get("last_defcon1_alert_at") or 0.0)
                if last_alert_at <= 0.0 or (now_ts - last_alert_at) >= 3600.0:
                    next_state["last_defcon1_alert_at"] = now_ts
                    should_alert_defcon1 = True
            _ram_valve_states[slot_key] = next_state

        if should_trim and not should_restart:
            trim_res = governor_instance_action(slot_idx, "trim_ram")
            trim_ok = bool(trim_res.get("success")) if isinstance(trim_res, dict) else False
            add_event(
                "watchdog",
                f"RAM Soft-Trim: Trimmed Instance {slot_idx} ({serial}) at {ram_mb:.0f} MB (ok={trim_ok})",
            )
            actions.append(
                {
                    "slot_idx": slot_idx,
                    "reason": trim_reason,
                    "action": "soft_trim",
                    "ok": trim_ok,
                    "ram_mb": round(ram_mb, 1),
                }
            )

        if should_alert_defcon1:
            _enqueue_notification(
                NotificationEvent(
                    event_type="ram_critical",
                    severity="warning",
                    title=f"RAM High - Restart Blocked by DEFCON 1 (Slot {slot_idx})",
                    description=(
                        f"MuMu slot {slot_idx} (`{serial}`) reached {ram_mb:.0f} MB, but Z-Class / rank AliveTime "
                        "protection (DEFCON 1) blocked hard restart to prevent wiping AliveTime. "
                        "Stage-1 Soft-Trim is used instead."
                    ),
                    dedupe_key=f"ram_valve_defcon1:{slot_idx}",
                    fields=[
                        {"name": "Slot / Serial", "value": f"#{slot_idx} ({serial})", "inline": True},
                        {"name": "RAM Peak", "value": f"{ram_mb:.0f} MB", "inline": True},
                        {"name": "Protection", "value": "DEFCON 1 (Soft-Trim Only)", "inline": True},
                    ],
                    channel_route="roblox_alerts",
                )
            )

        if should_restart:
            result = execute_ram_valve_restart(slot_idx, serial, ram_mb)
            actions.append({"slot_idx": slot_idx, "reason": reason, **result})

    return actions


# --- #15 Windows Night Power-Cap Profile ---
def get_active_power_scheme_guid() -> str | None:
    try:
        res = subprocess.run(
            ["powercfg", "/getactivescheme"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return None
    if res.returncode != 0:
        return None
    match = _GUID_RE.search(res.stdout or "")
    return match.group(1).lower() if match else None


def set_power_scheme_guid(guid: str) -> bool:
    clean_guid = str(guid or "").strip().lower()
    if not _EXACT_GUID_RE.match(clean_guid):
        return False
    try:
        res = subprocess.run(
            ["powercfg", "/setactive", clean_guid],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return False
    return res.returncode == 0


def is_night_window_active(cfg: dict, now_dt: datetime | None = None) -> bool:
    if not isinstance(cfg, dict) or not bool(cfg.get("night_profile_enabled", False)):
        return False
    start_hour = int(cfg.get("night_start_hour", 1)) % 24
    end_hour = int(cfg.get("night_end_hour", 7)) % 24
    if start_hour == end_hour:
        return False
    cur_hour = (now_dt or datetime.now()).hour
    if start_hour < end_hour:
        return start_hour <= cur_hour < end_hour
    return cur_hour >= start_hour or cur_hour < end_hour


def step_night_power_profile(now_dt: datetime | None = None) -> dict[str, Any]:
    now = now_dt or datetime.now()
    cfg = _get_resilience_cfg()
    in_night = is_night_window_active(cfg, now_dt=now)
    action = "noop"

    with _resilience_lock:
        _night_state["last_check_at"] = now.strftime("%H:%M:%S")
        was_night = bool(_night_state.get("night_active", False))
        saved_guid = str(_night_state.get("saved_day_guid", "") or "").strip().lower()

        if in_night and not was_night:
            current_guid = get_active_power_scheme_guid()
            if current_guid and current_guid != POWER_SAVER_GUID and not saved_guid:
                saved_guid = current_guid
                _night_state["saved_day_guid"] = saved_guid
            switched = set_power_scheme_guid(POWER_SAVER_GUID)
            if switched:
                _night_state["night_active"] = True
                _night_state["active_scheme_guid"] = POWER_SAVER_GUID
                _night_state["last_transition"] = "entered_night"
                _night_state["last_transition_at"] = now.strftime("%Y-%m-%d %H:%M:%S")
                action = "activated_power_saver"
                add_event(
                    "system",
                    f"Night Power-Cap active: switched to Power Saver (saved day GUID: {saved_guid or 'none'})",
                )
                if bool(cfg.get("night_spts_extreme_afk", False)):
                    try:
                        cmd_res = send_spts_remote_command_adb(
                            "toggle_extreme_afk",
                            {"enabled": True},
                            wait_ack_sec=2.0,
                        )
                        _night_state["extreme_afk_applied"] = bool(cmd_res.get("ok"))
                    except Exception:
                        _night_state["extreme_afk_applied"] = False
                _save_persisted_night_state()
            else:
                action = "activate_failed"

        elif not in_night and (was_night or saved_guid):
            restored = True
            if saved_guid:
                restored = set_power_scheme_guid(saved_guid)
            if restored:
                _night_state["night_active"] = False
                _night_state["active_scheme_guid"] = saved_guid or (get_active_power_scheme_guid() or "")
                _night_state["saved_day_guid"] = ""
                _night_state["last_transition"] = "restored_day"
                _night_state["last_transition_at"] = now.strftime("%Y-%m-%d %H:%M:%S")
                action = "restored_day_plan"
                add_event(
                    "system",
                    f"Night Power-Cap ended: restored Power Plan ({saved_guid or 'default'})",
                )
                if bool(_night_state.get("extreme_afk_applied", False)):
                    try:
                        send_spts_remote_command_adb(
                            "toggle_extreme_afk",
                            {"enabled": False},
                            wait_ack_sec=2.0,
                        )
                    except Exception:
                        pass
                    _night_state["extreme_afk_applied"] = False
                _save_persisted_night_state()
            else:
                action = "restore_failed"
        else:
            if not _night_state.get("active_scheme_guid"):
                current_guid = get_active_power_scheme_guid()
                if current_guid:
                    _night_state["active_scheme_guid"] = current_guid

        return {
            "action": action,
            "night_active": bool(_night_state.get("night_active", False)),
            "saved_day_guid": str(_night_state.get("saved_day_guid", "") or ""),
            "active_scheme_guid": str(_night_state.get("active_scheme_guid", "") or ""),
            "last_transition": str(_night_state.get("last_transition", "") or ""),
            "last_transition_at": str(_night_state.get("last_transition_at", "") or ""),
        }


# --- Status, Config & Background Loop ---
def get_resilience_status() -> dict[str, Any]:
    cfg = _get_resilience_cfg()
    masked = mask_config_for_client(CONFIG)
    mobile_api = masked.get("mobile_api", {"configured": False, "enabled": True, "rate_limit_per_min": 12})

    with _resilience_lock:
        if not _night_state.get("active_scheme_guid"):
            active_guid = get_active_power_scheme_guid()
            if active_guid:
                _night_state["active_scheme_guid"] = active_guid
        night_snap = copy.deepcopy(_night_state)
        slots_snap = copy.deepcopy(_ram_valve_states)

    return {
        "config": {
            "ram_valve_enabled": bool(cfg.get("ram_valve_enabled", True)),
            "ram_valve_threshold_mb": int(cfg.get("ram_valve_threshold_mb", 2600)),
            "ram_valve_sustain_sec": int(cfg.get("ram_valve_sustain_sec", 300)),
            "ram_valve_cooldown_sec": int(cfg.get("ram_valve_cooldown_sec", 14400)),
            "ram_valve_min_key_sec": int(cfg.get("ram_valve_min_key_sec", 7200)),
            "ram_valve_soft_trim_enabled": bool(cfg.get("ram_valve_soft_trim_enabled", True)),
            "ram_valve_soft_trim_mb": int(cfg.get("ram_valve_soft_trim_mb", 2200)),
            "ram_valve_soft_trim_sustain_sec": int(cfg.get("ram_valve_soft_trim_sustain_sec", 600)),
            "ram_valve_block_defcon1": bool(cfg.get("ram_valve_block_defcon1", True)),
            "night_profile_enabled": bool(cfg.get("night_profile_enabled", False)),
            "night_start_hour": int(cfg.get("night_start_hour", 1)),
            "night_end_hour": int(cfg.get("night_end_hour", 7)),
            "night_spts_extreme_afk": bool(cfg.get("night_spts_extreme_afk", False)),
        },
        "ram_valve": {
            "slots": slots_snap,
            "total_restarts": sum(int(v.get("restart_count") or 0) for v in slots_snap.values()),
        },
        "night_profile": {
            **night_snap,
            "power_saver_guid": POWER_SAVER_GUID,
            "in_window_now": is_night_window_active(cfg),
        },
        "mobile_api": mobile_api,
    }


def update_resilience_config(patch: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(patch, dict):
        raise ValueError("Resilience config patch must be a JSON object")

    night_changed = False
    with CONFIG_LOCK:
        target = CONFIG.setdefault("resilience", {})
        if "ram_valve_enabled" in patch:
            target["ram_valve_enabled"] = bool(patch["ram_valve_enabled"])
        if "ram_valve_threshold_mb" in patch:
            target["ram_valve_threshold_mb"] = max(1200, min(16384, int(patch["ram_valve_threshold_mb"])))
        if "ram_valve_sustain_sec" in patch:
            target["ram_valve_sustain_sec"] = max(30, min(3600, int(patch["ram_valve_sustain_sec"])))
        if "ram_valve_cooldown_sec" in patch:
            target["ram_valve_cooldown_sec"] = max(300, min(86400, int(patch["ram_valve_cooldown_sec"])))
        if "ram_valve_min_key_sec" in patch:
            target["ram_valve_min_key_sec"] = max(300, min(86400, int(patch["ram_valve_min_key_sec"])))
        if "ram_valve_soft_trim_enabled" in patch:
            target["ram_valve_soft_trim_enabled"] = bool(patch["ram_valve_soft_trim_enabled"])
        if "ram_valve_soft_trim_mb" in patch:
            target["ram_valve_soft_trim_mb"] = max(1000, min(16384, int(patch["ram_valve_soft_trim_mb"])))
        if "ram_valve_soft_trim_sustain_sec" in patch:
            target["ram_valve_soft_trim_sustain_sec"] = max(30, min(3600, int(patch["ram_valve_soft_trim_sustain_sec"])))
        if "ram_valve_block_defcon1" in patch:
            target["ram_valve_block_defcon1"] = bool(patch["ram_valve_block_defcon1"])
        if "night_profile_enabled" in patch:
            target["night_profile_enabled"] = bool(patch["night_profile_enabled"])
            night_changed = True
        if "night_start_hour" in patch:
            target["night_start_hour"] = int(patch["night_start_hour"]) % 24
            night_changed = True
        if "night_end_hour" in patch:
            target["night_end_hour"] = int(patch["night_end_hour"]) % 24
            night_changed = True
        if "night_spts_extreme_afk" in patch:
            target["night_spts_extreme_afk"] = bool(patch["night_spts_extreme_afk"])
        save_config(CONFIG)

    if night_changed:
        step_night_power_profile()

    return get_resilience_status()


async def host_resilience_loop() -> None:
    while True:
        try:
            await asyncio.to_thread(step_ram_valve_check)
            await asyncio.to_thread(step_night_power_profile)
        except asyncio.CancelledError:
            raise
        except Exception:
            pass
        await asyncio.sleep(60)
