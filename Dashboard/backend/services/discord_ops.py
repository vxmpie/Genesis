import asyncio
import inspect
import json
import math
import re
import time
from collections import Counter
from datetime import datetime
from pathlib import Path
from typing import Awaitable, Callable

from backend.services.discord_roblox import (
    DEFAULT_GAME_DUMPS_DIR,
    DELTA_KEY_STATE_REMOTE_PATH,
    SPTS_DIAG_REMOTE_PATH,
    _ensure_adb_connected,
    _parse_delta_key_dict,
    _resolve_adb_serial,
    format_short_num,
    read_adb_json_file,
)

# --- Constants ---
_VERSION_DIR_RE = re.compile(r"^v(\d+)$", re.IGNORECASE)
_REASON_PLAYER_RE = re.compile(r"\s*\([^)]*\)\s*$")
_GROWTH_STAT_CANDIDATES: tuple[str, ...] = ("bt", "fs", "pp", "tp", "tokens", "shards")


# --- Helpers ---
def _safe_float(val: object, default: float = 0.0) -> float:
    if val is None or isinstance(val, bool):
        return default
    try:
        num = float(val)  # type: ignore[arg-type]
        return num if math.isfinite(num) else default
    except (TypeError, ValueError):
        return default


def _safe_int(val: object, default: int = 0) -> int:
    if val is None or isinstance(val, bool):
        return default
    try:
        return int(float(val))  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default


def _extract_entry_epoch(entry: dict) -> float | None:
    for key in ("epoch", "timestamp", "ts"):
        raw = entry.get(key)
        if raw is None or isinstance(raw, bool):
            continue
        try:
            num = float(raw)  # type: ignore[arg-type]
            if math.isfinite(num) and num > 0:
                return num
        except (TypeError, ValueError):
            continue
    return None


def _extract_stat_value(entry: dict, stat: str) -> float | None:
    if not isinstance(entry, dict):
        return None
    stat_l = stat.lower()
    stat_u = stat.upper()
    sources = (entry,)
    nested = entry.get("stats")
    if isinstance(nested, dict):
        sources = (nested, entry)
    for src in sources:
        for key in (stat, stat_l, stat_u):
            if key in src and src[key] is not None and not isinstance(src[key], bool):
                try:
                    num = float(src[key])  # type: ignore[arg-type]
                    if math.isfinite(num):
                        return num
                except (TypeError, ValueError):
                    continue
    return None


def _pick_active_growth_stat(entries: list[dict], preferred: str | None = None) -> str:
    pref = str(preferred or "").strip().lower()
    candidates: list[str] = []
    if pref in _GROWTH_STAT_CANDIDATES:
        candidates.append(pref)
    for cand in _GROWTH_STAT_CANDIDATES:
        if cand not in candidates:
            candidates.append(cand)
    for cand in candidates:
        vals = [v for e in entries if (v := _extract_stat_value(e, cand)) is not None]
        if len(vals) >= 2 and max(vals) > min(vals):
            return cand
    return pref if pref in _GROWTH_STAT_CANDIDATES else "tp"


def _read_json_safe(path: Path) -> object:
    if not path.is_file():
        return None
    try:
        return json.loads(path.read_text(encoding="utf-8", errors="replace"))
    except (OSError, ValueError, json.JSONDecodeError):
        return None


def _normalize_hop_reason(reason: object) -> str:
    raw = str(reason or "").strip()
    if not raw:
        return "Unknown"
    cleaned = _REASON_PLAYER_RE.sub("", raw).strip()
    if len(cleaned) > 48:
        cleaned = cleaned[:45] + "..."
    return cleaned or raw[:48]


# --- #25 Deterministic Nightly Log Triage ---
def analyze_nightly_logs(
    growth_entries: list[dict] | None,
    rejoin_history: list[dict] | None,
    host_events: list[dict] | None,
    now_ts: float | None = None,
    active_stat: str | None = None,
) -> list[str]:
    now = float(now_ts if now_ts is not None else time.time())
    bullets: list[str] = []

    # --- (a) 24h vs Prior-12h Growth Pace ---
    clean_growth = [e for e in (growth_entries or []) if isinstance(e, dict)]
    timed_growth: list[tuple[float, dict]] = []
    for entry in clean_growth:
        ep = _extract_entry_epoch(entry)
        if ep is not None and ep <= (now + 300.0):
            timed_growth.append((ep, entry))
    timed_growth.sort(key=lambda item: item[0])

    win_24h = [e for ep, e in timed_growth if ep >= (now - 86400.0)]
    prior_12h = [e for ep, e in timed_growth if (now - 129600.0) <= ep < (now - 86400.0)]
    recent_12h = [e for ep, e in timed_growth if ep >= (now - 43200.0)]
    earlier_12h = [e for ep, e in timed_growth if (now - 86400.0) <= ep < (now - 43200.0)]

    basis_entries = win_24h if len(win_24h) >= 2 else clean_growth
    stat_key = _pick_active_growth_stat(basis_entries, preferred=active_stat)

    def _window_gain(items: list[dict]) -> float | None:
        vals = [v for e in items if (v := _extract_stat_value(e, stat_key)) is not None]
        if len(vals) < 2:
            return None
        return vals[-1] - vals[0]

    gain_24h = _window_gain(win_24h)
    gain_prior_12h = _window_gain(prior_12h)
    if gain_24h is not None and gain_prior_12h is not None:
        avg_12h_in_24h = gain_24h / 2.0
        if gain_prior_12h > 0:
            pace_pct = ((avg_12h_in_24h - gain_prior_12h) / gain_prior_12h) * 100.0
            sign = "+" if pace_pct >= 0 else ""
            bullets.append(
                f"Growth ({stat_key.upper()}): 24h +{format_short_num(max(0.0, gain_24h))} "
                f"vs prior-12h +{format_short_num(max(0.0, gain_prior_12h))} ({sign}{pace_pct:.0f}% pace)"
            )
        else:
            bullets.append(
                f"Growth ({stat_key.upper()}): 24h +{format_short_num(max(0.0, gain_24h))} "
                f"(prior-12h flat, {len(win_24h)} samples)"
            )
    elif gain_24h is not None:
        g_recent = _window_gain(recent_12h)
        g_early = _window_gain(earlier_12h)
        if g_recent is not None and g_early is not None and g_early > 0:
            pace_pct = ((g_recent - g_early) / g_early) * 100.0
            sign = "+" if pace_pct >= 0 else ""
            bullets.append(
                f"Growth ({stat_key.upper()}): 24h +{format_short_num(max(0.0, gain_24h))} "
                f"(last-12h vs prev-12h {sign}{pace_pct:.0f}%)"
            )
        else:
            bullets.append(
                f"Growth ({stat_key.upper()}): 24h +{format_short_num(max(0.0, gain_24h))} "
                f"across {len(win_24h)} samples"
            )
    else:
        bullets.append(
            f"Growth ({stat_key.upper()}): collecting 24h baseline ({len(clean_growth)} samples)"
        )

    # --- (b) Server-Hop / Dodge Hotspot Hour & Top Reason ---
    clean_rejoins = [e for e in (rejoin_history or []) if isinstance(e, dict)]
    recent_rejoins: list[tuple[float, dict]] = []
    for entry in clean_rejoins:
        ep = _extract_entry_epoch(entry)
        if ep is not None and (now - 86400.0) <= ep <= (now + 300.0):
            recent_rejoins.append((ep, entry))

    if recent_rejoins:
        hour_counts: Counter[int] = Counter()
        reason_counts: Counter[str] = Counter()
        disconnect_count = 0
        for ep, entry in recent_rejoins:
            hr = datetime.fromtimestamp(ep).hour
            hour_counts[hr] += 1
            reason_counts[_normalize_hop_reason(entry.get("reason"))] += 1
            src = str(entry.get("source") or "").upper()
            if src == "UNIVERSAL_REJOIN" or "disconnect" in str(entry.get("reason") or "").lower() or "lost connection" in str(entry.get("reason") or "").lower():
                disconnect_count += 1
        top_hour, top_hour_cnt = hour_counts.most_common(1)[0]
        top_reason, top_reason_cnt = reason_counts.most_common(1)[0]
        bullets.append(
            f"Hops (24h): {len(recent_rejoins)} total | hotspot {top_hour:02d}:00 ({top_hour_cnt}x) "
            f"| top: {top_reason} ({top_reason_cnt}x)"
        )
        if disconnect_count > 0:
            bullets.append(
                f"Disconnects (24h): {disconnect_count} universal rejoin(s) detected"
            )
    else:
        bullets.append("Hops (24h): 0 server hops or dodges recorded (clean session)")

    # --- (c) Host Warnings / Crashes / Boost Count ---
    clean_events = [e for e in (host_events or []) if isinstance(e, dict)]
    recent_events: list[dict] = []
    has_event_epoch = False
    for ev in clean_events:
        ep = _extract_entry_epoch(ev)
        if ep is not None:
            has_event_epoch = True
            if (now - 86400.0) <= ep <= (now + 300.0):
                recent_events.append(ev)
    if not has_event_epoch:
        recent_events = clean_events

    warn_cnt = 0
    err_cnt = 0
    crash_cnt = 0
    boost_cnt = 0
    for ev in recent_events:
        ev_type = str(ev.get("type") or "").strip().lower()
        msg_low = str(ev.get("message") or "").lower()
        if ev_type == "boost":
            boost_cnt += 1
        elif ev_type == "warning":
            warn_cnt += 1
        elif ev_type in ("error", "critical"):
            err_cnt += 1
        if "crash" in msg_low or "stalled" in msg_low or "unresponsive" in msg_low:
            crash_cnt += 1

    bullets.append(
        f"Host Ops (24h): {boost_cnt} RAM boost(s), {warn_cnt} warning(s), "
        f"{err_cnt} error(s), {crash_cnt} crash/stall flag(s)"
    )

    # --- (d) Actionable Status Summary if Needed ---
    if (err_cnt + crash_cnt) >= 3 or len(recent_rejoins) >= 15:
        bullets.append("Triage Flag: elevated instability detected; review #roblox-alerts and #pc-alerts")

    return bullets[:5]


# --- #19 SPTS Game Update Auto-Diff Digest ---
def _discover_version_dirs(dumps_dir: Path) -> list[tuple[int, Path]]:
    found: dict[tuple[int, str], Path] = {}
    if not dumps_dir.is_dir():
        return []
    candidates: list[Path] = []
    try:
        for child in dumps_dir.iterdir():
            if not child.is_dir():
                continue
            if _VERSION_DIR_RE.match(child.name):
                candidates.append(child)
            else:
                try:
                    for sub in child.iterdir():
                        if sub.is_dir() and _VERSION_DIR_RE.match(sub.name):
                            candidates.append(sub)
                except OSError:
                    continue
    except OSError:
        return []

    for p in candidates:
        m = _VERSION_DIR_RE.match(p.name)
        if m:
            ver_num = int(m.group(1))
            found[(ver_num, str(p))] = p

    ordered = sorted(found.items(), key=lambda kv: (kv[0][0], kv[0][1]), reverse=True)
    return [(kv[0][0], kv[1]) for kv in ordered]


def _extract_item_paths(items: object) -> list[str]:
    if not isinstance(items, list):
        return []
    out: list[str] = []
    for item in items:
        if isinstance(item, dict):
            path_str = str(item.get("path") or item.get("name") or item.get("fullName") or "").strip()
            if path_str:
                out.append(path_str)
        elif isinstance(item, str) and item.strip():
            out.append(item.strip())
    return out


def _index_dump_map(raw: object) -> dict[str, str]:
    result: dict[str, str] = {}
    if isinstance(raw, dict):
        for k, v in raw.items():
            if isinstance(v, dict):
                sig = str(v.get("hash") or v.get("sourceHash") or v.get("len") or len(json.dumps(v, sort_keys=True)))
                result[str(k)] = sig
            elif isinstance(v, str):
                result[str(k)] = f"len:{len(v)}:{hash(v) & 0xFFFFFFFF:x}"
    elif isinstance(raw, list):
        for item in raw:
            if isinstance(item, dict):
                key = str(item.get("path") or item.get("name") or item.get("fullName") or "").strip()
                if key:
                    sig = str(item.get("hash") or item.get("sourceHash") or item.get("len") or len(json.dumps(item, sort_keys=True)))
                    result[key] = sig
            elif isinstance(item, str) and item.strip():
                result[item.strip()] = item.strip()
    return result


def _compare_two_dump_dirs(prev_dir: Path, new_dir: Path, prev_ver: str, new_ver: str) -> dict:
    prev_scripts = _index_dump_map(_read_json_safe(prev_dir / "Decompile.json"))
    new_scripts = _index_dump_map(_read_json_safe(new_dir / "Decompile.json"))
    prev_mods = _index_dump_map(_read_json_safe(prev_dir / "Modules.json"))
    new_mods = _index_dump_map(_read_json_safe(new_dir / "Modules.json"))
    prev_rem = _index_dump_map(_read_json_safe(prev_dir / "Remotes.json"))
    new_rem = _index_dump_map(_read_json_safe(new_dir / "Remotes.json"))

    s_added = sorted(set(new_scripts) - set(prev_scripts))
    s_removed = sorted(set(prev_scripts) - set(new_scripts))
    s_changed = sorted(k for k in (set(new_scripts) & set(prev_scripts)) if new_scripts[k] != prev_scripts[k])

    m_changed = sorted(
        k for k in (set(new_mods) & set(prev_mods)) if new_mods[k] != prev_mods[k]
    ) + sorted(set(new_mods) - set(prev_mods))
    r_added = sorted(set(new_rem) - set(prev_rem))
    r_removed = sorted(set(prev_rem) - set(new_rem))

    top_paths = (s_changed + s_added + m_changed + r_added + s_removed + r_removed)[:8]
    summary_lines = [
        f"SPTS Diff: {prev_ver} -> {new_ver} (folder compare)",
        f"Scripts: +{len(s_added)} / ~{len(s_changed)} / -{len(s_removed)} | Modules: ~{len(m_changed)} | Remotes: +{len(r_added)} / -{len(r_removed)}",
    ]
    for p in top_paths[:5]:
        summary_lines.append(f"- {p}")

    return {
        "available": True,
        "prev_version": prev_ver,
        "new_version": new_ver,
        "scripts_added": len(s_added),
        "scripts_changed": len(s_changed),
        "scripts_removed": len(s_removed),
        "modules_changed": len(m_changed),
        "remotes_added": len(r_added),
        "remotes_removed": len(r_removed),
        "top_changed_paths": top_paths,
        "summary_lines": summary_lines,
    }


def build_spts_update_diff_digest(dumps_dir: Path | str | None = None) -> dict:
    root = Path(dumps_dir) if dumps_dir is not None else DEFAULT_GAME_DUMPS_DIR
    empty_res = {
        "available": False,
        "prev_version": "",
        "new_version": "",
        "scripts_added": 0,
        "scripts_changed": 0,
        "scripts_removed": 0,
        "modules_changed": 0,
        "remotes_added": 0,
        "remotes_removed": 0,
        "top_changed_paths": [],
        "summary_lines": ["No SPTS game dumps available for diff."],
    }
    if not root.is_dir():
        return empty_res

    version_dirs = _discover_version_dirs(root)
    if not version_dirs:
        direct_diff = _read_json_safe(root / "UpdateDiff.json")
        if not isinstance(direct_diff, dict):
            return empty_res
        newest_ver_str = f"v{_safe_int(direct_diff.get('newVersion'), 0)}" if direct_diff.get("newVersion") else "latest"
        diff_data = direct_diff
        prev_fallback_ver = ""
    else:
        newest_num, newest_dir = version_dirs[0]
        newest_ver_str = f"v{newest_num}"
        prev_fallback_ver = f"v{version_dirs[1][0]}" if len(version_dirs) >= 2 else ""
        diff_raw = _read_json_safe(newest_dir / "UpdateDiff.json")
        if isinstance(diff_raw, dict):
            diff_data = diff_raw
        elif len(version_dirs) >= 2:
            prev_num, prev_dir = version_dirs[1]
            return _compare_two_dump_dirs(prev_dir, newest_dir, f"v{prev_num}", newest_ver_str)
        else:
            return {
                **empty_res,
                "new_version": newest_ver_str,
                "summary_lines": [
                    f"Single SPTS dump ({newest_ver_str}) found with no UpdateDiff.json or prior version."
                ],
            }

    counts = diff_data.get("summaryCounts") if isinstance(diff_data.get("summaryCounts"), dict) else {}
    s_added_list = _extract_item_paths(diff_data.get("scriptsAdded"))
    s_changed_list = _extract_item_paths(diff_data.get("scriptsChanged"))
    s_removed_list = _extract_item_paths(diff_data.get("scriptsRemoved"))
    m_changed_list = _extract_item_paths(diff_data.get("modulesChanged"))
    r_added_list = _extract_item_paths(diff_data.get("remotesAdded"))
    r_removed_list = _extract_item_paths(diff_data.get("remotesRemoved"))

    s_added = _safe_int(counts.get("scriptsAdded"), len(s_added_list))
    s_changed = _safe_int(counts.get("scriptsChanged"), len(s_changed_list))
    s_removed = _safe_int(counts.get("scriptsRemoved"), len(s_removed_list))
    m_changed = _safe_int(counts.get("modulesChanged"), len(m_changed_list))
    r_added = _safe_int(counts.get("remotesAdded"), len(r_added_list))
    r_removed = _safe_int(counts.get("remotesRemoved"), len(r_removed_list))

    raw_prev = diff_data.get("prevVersion")
    raw_new = diff_data.get("newVersion")
    prev_ver = f"v{raw_prev}" if raw_prev not in (None, "") else prev_fallback_ver
    new_ver = f"v{raw_new}" if raw_new not in (None, "") else newest_ver_str

    top_paths: list[str] = []
    for group in (s_changed_list, s_added_list, m_changed_list, r_added_list, s_removed_list, r_removed_list):
        for p in group:
            if p not in top_paths:
                top_paths.append(p)
            if len(top_paths) >= 8:
                break
        if len(top_paths) >= 8:
            break

    header = f"SPTS Diff: {prev_ver or 'prev'} -> {new_ver}"
    counts_line = (
        f"Scripts: +{s_added} / ~{s_changed} / -{s_removed} | "
        f"Modules: ~{m_changed} | Remotes: +{r_added} / -{r_removed}"
    )
    summary_lines = [header, counts_line]
    for p in top_paths[:5]:
        summary_lines.append(f"- {p}")
    if not top_paths:
        summary_lines.append("No script/module/remote path changes listed.")

    return {
        "available": True,
        "prev_version": prev_ver,
        "new_version": new_ver,
        "scripts_added": s_added,
        "scripts_changed": s_changed,
        "scripts_removed": s_removed,
        "modules_changed": m_changed,
        "remotes_added": r_added,
        "remotes_removed": r_removed,
        "top_changed_paths": top_paths,
        "summary_lines": summary_lines,
    }


# --- #10 Delta Key 30s Live Verifier ---
def _read_live_key_probe_adb(instance_idx: int | None = None) -> tuple[str, str]:
    adb, serial = _resolve_adb_serial(instance_idx)
    if not adb or not serial:
        return "", "untracked"
    _ensure_adb_connected(adb, serial)
    diag = read_adb_json_file(adb, serial, SPTS_DIAG_REMOTE_PATH)
    key_raw = read_adb_json_file(adb, serial, DELTA_KEY_STATE_REMOTE_PATH)
    diag_ts = str(diag.get("timestamp") or "").strip() if isinstance(diag, dict) else ""
    key_snap = _parse_delta_key_dict(key_raw if isinstance(key_raw, dict) else None, serial=serial)
    return diag_ts, str(key_snap.get("state") or "untracked")


def _unpack_probe_result(raw: object) -> tuple[str, str]:
    if isinstance(raw, dict):
        return str(raw.get("diag_ts") or "").strip(), str(raw.get("key_state") or "untracked").strip().lower()
    if isinstance(raw, (tuple, list)) and len(raw) >= 2:
        return str(raw[0] or "").strip(), str(raw[1] or "untracked").strip().lower()
    return "", "untracked"


async def verify_delta_key_live(
    instance_idx: int | None = None,
    timeout_sec: float = 30.0,
    poll_interval_sec: float = 5.0,
    baseline_diag_ts: str | None = None,
    reader: Callable[[int | None], object] | None = None,
    sleep_fn: Callable[[float], Awaitable[None]] | None = None,
) -> dict:
    budget = max(0.0, float(timeout_sec))
    interval = max(0.1, float(poll_interval_sec))
    sleeper = sleep_fn or asyncio.sleep
    t0 = time.monotonic()

    async def _probe() -> tuple[str, str]:
        if reader is not None:
            res = reader(instance_idx)
            if inspect.isawaitable(res):
                res = await res
            return _unpack_probe_result(res)
        return await asyncio.to_thread(_read_live_key_probe_adb, instance_idx)

    initial_ts = str(baseline_diag_ts).strip() if baseline_diag_ts is not None else None
    last_diag_ts = ""
    last_key_state = "untracked"
    simulated_elapsed = 0.0
    max_polls = max(1, int(math.ceil(budget / interval))) + 1

    for poll_idx in range(max_polls):
        cur_ts, cur_state = await _probe()
        last_diag_ts = cur_ts
        last_key_state = cur_state

        if initial_ts is None:
            initial_ts = cur_ts
            if cur_state == "armed" and cur_ts and poll_idx > 0:
                elapsed = max(time.monotonic() - t0, simulated_elapsed)
                return {
                    "verified": True,
                    "status": "VERIFIED_LIVE",
                    "diag_ts": cur_ts,
                    "key_state": cur_state,
                    "elapsed_sec": round(elapsed, 2),
                }
        else:
            ts_advanced = bool(cur_ts) and (cur_ts != initial_ts)
            if cur_state == "armed" and ts_advanced:
                elapsed = max(time.monotonic() - t0, simulated_elapsed)
                return {
                    "verified": True,
                    "status": "VERIFIED_LIVE",
                    "diag_ts": cur_ts,
                    "key_state": cur_state,
                    "elapsed_sec": round(elapsed, 2),
                }

        real_elapsed = time.monotonic() - t0
        effective_elapsed = max(real_elapsed, simulated_elapsed)
        remaining = budget - effective_elapsed
        if remaining <= 0.0:
            break
        step = min(interval, remaining)
        await sleeper(step)
        simulated_elapsed += step

    final_elapsed = max(time.monotonic() - t0, simulated_elapsed)
    return {
        "verified": False,
        "status": "NEEDS_CHECK",
        "diag_ts": last_diag_ts,
        "key_state": last_key_state,
        "elapsed_sec": round(final_elapsed, 2),
    }
