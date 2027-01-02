import copy
import json
import os
import posixpath
import re
import shlex
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

# --- Constants & Regexes ---
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
_PRESENCE_STALE_SECONDS = 60.0
_NET_STALL_DELTA_BYTES = 4096

DELTA_LICENSE_PATHS: tuple[str, ...] = (
    "/storage/emulated/0/Delta/Internals/Cache/.license",
    "/storage/emulated/0/Delta/Internals/Cache/license",
)
DELTA_KEY_STATE_REMOTE_PATH = "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/delta_key_state.json"
SPTS_DIAG_REMOTE_PATH = "/storage/emulated/0/Delta/Workspace/GenesisHub/diagnostics/spts_diag.json"
SPTS_YIELD_MEM_REMOTE_PATH = "/storage/emulated/0/Delta/Workspace/GenesisHub/cache/server_yield_memory.json"

VALID_SERVER_MODES: tuple[str, ...] = ("normal", "low_pop", "high_pop", "low_ping")
_JOB_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")

_KNOWN_DISCONNECT_CODES = {
    267,
    268,
    271,
    272,
    273,
    274,
    275,
    277,
    278,
    279,
    291,
    292,
    301,
    529,
}

_LOGCAT_CODE_RE = re.compile(
    r"(?:Error\s*Code\s*[:=]\s*|errorCode[\"']?\s*[:=]\s*)(\d{3,4})\b",
    re.IGNORECASE,
)
_LOGCAT_PHRASE_RE = re.compile(
    r"(Failed\s+to\s+connect\s+to\s+the\s+(?:Game|experience)|"
    r"Lost\s+connection\s+to\s+the\s+game|Same\s+account\s+launched|"
    r"You\s+(?:were|have\s+been)\s+kicked|ID_CONNECTION_LOST|"
    r"ID_DISCONNECTION_NOTIFICATION|ErrorPrompt)",
    re.IGNORECASE,
)
_LOGCAT_NOISE_SUBSTRINGS = (
    "httptraceerror",
    "curlopt_errorbuffer",
    "httperror",
    "httpservice",
    "curl",
)

_DISPLAY_ID_RE = re.compile(r"^\s*Display:\s*mDisplayId=(\d+)", re.IGNORECASE)
_DISPLAY_VIEWPORT_BLOCK_RE = re.compile(r"DisplayViewport\{([^}]+)\}", re.IGNORECASE)
_DISPLAY_INFO_BLOCK_RE = re.compile(r"DisplayInfo\{([^}]+)\}", re.IGNORECASE)
_VIEWPORT_DISPLAY_ID_RE = re.compile(r"\bdisplayId=(\d+)\b", re.IGNORECASE)
_INFO_DISPLAY_ID_RE = re.compile(r"\bdisplayId\s+(\d+)\b", re.IGNORECASE)
_LOCAL_UNIQUE_ID_RE = re.compile(r"\buniqueId[\s=]+['\"]local:(\d+)['\"]", re.IGNORECASE)
_PHYSICAL_DISPLAY_ID_RE = re.compile(r"\bphysicalDisplayId=(\d+)\b", re.IGNORECASE)
_SF_DISPLAY_LINE_RE = re.compile(r"Display\s+(\d+)\b", re.IGNORECASE)
_SF_HWC_RE = re.compile(r"HWC\s+display\s+(\d+)", re.IGNORECASE)
_SF_PORT_RE = re.compile(r"\bport=(\d+)\b", re.IGNORECASE)

_OCR_CODE_RE = re.compile(r"Error\s*Code\s*[:;]?\s*(\d{3,4})\b", re.IGNORECASE)
_OCR_PHRASE_RE = re.compile(
    r"(Connection\s+Failed|Failed\s+to\s+connect|No\s+response\s+from\s+server|"
    r"Same\s+account\s+launched|You\s+were\s+kicked|Lost\s+connection|"
    r"check\s+your\s+internet\s+connection|idle\s+for\s+20\s+minutes)",
    re.IGNORECASE,
)
_OCR_DISCONNECTED_RE = re.compile(r"\bdisconnected\b", re.IGNORECASE)
_OCR_DISCONNECTED_CUES = (
    "leave",
    "reconnect",
    "retry",
    "cancel",
    "internet connection",
    "try again",
    "error code",
    "kicked",
    "experience",
    "server",
    "account",
    "idle",
)

_WINRT_OCR_SCRIPT = (
    "Add-Type -AssemblyName System.Runtime.WindowsRuntime; "
    "$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]; "
    "$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]; "
    "$null = [Windows.Media.Ocr.OcrEngine, Windows.Media.Ocr, ContentType=WindowsRuntime]; "
    "$null = [Windows.Globalization.Language, Windows.Globalization, ContentType=WindowsRuntime]; "
    "$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { "
    "$_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and "
    "$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]; "
    "function Await($WinRtTask, $ResultType) { "
    "$asTask = $asTaskGeneric.MakeGenericMethod($ResultType); "
    "$netTask = $asTask.Invoke($null, @($WinRtTask)); "
    "$netTask.Wait(-1) | Out-Null; "
    "$netTask.Result }; "
    "$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($env:AGY_OCR_IMG)) "
    "([Windows.Storage.StorageFile]); "
    "$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) "
    "([Windows.Storage.Streams.IRandomAccessStream]); "
    "$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) "
    "([Windows.Graphics.Imaging.BitmapDecoder]); "
    "$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) "
    "([Windows.Graphics.Imaging.SoftwareBitmap]); "
    "$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages(); "
    "if ($null -eq $engine) { "
    "$lang = [Windows.Globalization.Language]::new('en-US'); "
    "$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang) }; "
    "if ($null -ne $engine) { "
    "$res = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult]); "
    "Write-Output $res.Text }"
)


_HEX_DIGEST_RE = re.compile(r"^[0-9a-fA-F]{12,128}$")


# --- State Model & Store ---
@dataclass
class WatchdogInstanceState:
    state: str = "healthy"
    reason: str = ""
    error_code: int | None = None
    grace_until: float = 0.0
    consecutive_failures: int = 0
    consecutive_suspect: int = 0
    consecutive_unfocused: int = 0
    consecutive_net_stall: int = 0
    last_net_bytes: int | None = None
    last_checked: float = 0.0
    last_recovery_at: float = 0.0
    last_recovery_reason: str = ""
    ticks_since_ocr: int = 0
    ocr_excerpt: str = ""
    delta_key_state: str = "untracked"
    delta_key_remaining_s: int | None = None
    delta_key_renewed_at: int = 0
    delta_key_expires_at: int = 0
    delta_key_locked: bool = False
    delta_key_source: str = "untracked"
    script_diag_age_s: int | None = None
    script_diag_stale: bool = False
    script_diag_last_mtime: int = 0
    last_diag_probe_at: float = 0.0
    last_license_mtime: int = 0
    license_hash: str = ""
    last_key_warn_expires_at: int = 0
    last_key_expired_expires_at: int = 0
    last_script_dead_alert_at: float = 0.0


_watchdog_states: dict[str, WatchdogInstanceState] = {}
_watchdog_lock = threading.RLock()


def get_watchdog_state(serial: str) -> WatchdogInstanceState:
    with _watchdog_lock:
        st = _watchdog_states.get(serial)
        if st is None:
            return WatchdogInstanceState()
        return copy.copy(st)


def update_watchdog_state(serial: str, **updates: object) -> WatchdogInstanceState:
    with _watchdog_lock:
        st = _watchdog_states.get(serial)
        if st is None:
            st = WatchdogInstanceState()
            _watchdog_states[serial] = st
        for key, value in updates.items():
            if hasattr(st, key):
                setattr(st, key, value)
        return copy.copy(st)


def get_watchdog_status_for_slot(
    slot_idx: int,
    serial: str,
    now: float | None = None,
) -> dict:
    ts = now if now is not None else time.time()
    with _watchdog_lock:
        st = _watchdog_states.get(serial)
        if st is None:
            return {
                "state": "healthy",
                "reason": "",
                "error_code": None,
                "grace_remaining_s": 0,
                "consecutive_failures": 0,
                "last_recovery_reason": "",
                "last_recovery_at": 0.0,
                "delta_key": {
                    "state": "untracked",
                    "remaining_s": None,
                    "renewed_at": 0,
                    "expires_at": 0,
                    "locked": False,
                    "source": "untracked",
                },
                "script_heartbeat": {
                    "age_s": None,
                    "stale": False,
                    "last_mtime": 0,
                },
            }
        grace_rem = max(0, int(round(st.grace_until - ts))) if st.grace_until > ts else 0
        return {
            "state": st.state,
            "reason": st.reason,
            "error_code": st.error_code,
            "grace_remaining_s": grace_rem,
            "consecutive_failures": st.consecutive_failures,
            "last_recovery_reason": st.last_recovery_reason,
            "last_recovery_at": st.last_recovery_at,
            "delta_key": {
                "state": st.delta_key_state,
                "remaining_s": st.delta_key_remaining_s,
                "renewed_at": st.delta_key_renewed_at,
                "expires_at": st.delta_key_expires_at,
                "locked": st.delta_key_locked,
                "source": st.delta_key_source,
            },
            "script_heartbeat": {
                "age_s": st.script_diag_age_s,
                "stale": st.script_diag_stale,
                "last_mtime": st.script_diag_last_mtime,
            },
        }


def mark_recovery_started(
    serial: str,
    reason: str = "watchdog",
    error_code: int | None = None,
    now: float | None = None,
) -> None:
    ts = now if now is not None else time.time()
    with _watchdog_lock:
        st = _watchdog_states.setdefault(serial, WatchdogInstanceState())
        st.state = "recovering"
        st.reason = reason
        st.error_code = error_code
        st.last_checked = ts


def mark_recovery_result(
    serial: str,
    success: bool,
    reason: str = "watchdog",
    error_code: int | None = None,
    grace_seconds: float = 90.0,
    max_failures: int = 3,
    backoff_seconds: float = 180.0,
    now: float | None = None,
) -> tuple[int, bool]:
    ts = now if now is not None else time.time()
    with _watchdog_lock:
        st = _watchdog_states.setdefault(serial, WatchdogInstanceState())
        st.consecutive_failures += 1
        st.consecutive_suspect = 0
        st.consecutive_unfocused = 0
        st.consecutive_net_stall = 0
        st.ticks_since_ocr = 0
        st.last_net_bytes = None
        st.last_checked = ts
        st.last_recovery_at = ts
        st.last_recovery_reason = reason
        st.error_code = error_code

        escalated = st.consecutive_failures >= max(1, int(max_failures))
        if escalated:
            st.grace_until = ts + max(float(grace_seconds), float(backoff_seconds))
            st.state = "cooldown_alert"
            st.reason = f"{reason} (streak {st.consecutive_failures})"
        else:
            st.grace_until = ts + float(grace_seconds)
            st.state = "grace_period" if success else "suspect"
            st.reason = reason

        return st.consecutive_failures, escalated


def clear_watchdog_state(serial: str | None = None) -> None:
    with _watchdog_lock:
        if serial is None:
            _watchdog_states.clear()
        else:
            _watchdog_states.pop(serial, None)


# --- Layer 1 Probes: Process & Focus ---
def probe_roblox_pid(
    adb: Path,
    serial: str,
    runner: Callable[..., subprocess.CompletedProcess] | None = None,
) -> str:
    exec_fn = runner or subprocess.run
    try:
        res = exec_fn(
            [str(adb), "-s", serial, "shell", "pidof", "com.roblox.client"],
            capture_output=True,
            text=True,
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
        return res.stdout.strip() if res.returncode == 0 else ""
    except (subprocess.SubprocessError, OSError):
        return ""


def probe_roblox_focus_and_display(adb: Path, serial: str) -> tuple[bool, int | None]:
    try:
        res = subprocess.run(
            [str(adb), "-s", serial, "shell", "dumpsys", "window", "displays"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return (True, None)

    if res.returncode != 0 or not res.stdout.strip():
        return (True, None)

    current_display_id: int | None = None
    saw_focus_line = False
    for line in res.stdout.splitlines():
        disp_match = _DISPLAY_ID_RE.match(line)
        if disp_match:
            current_display_id = int(disp_match.group(1))
            continue

        if "mCurrentFocus" in line or "mFocusedApp" in line:
            saw_focus_line = True
            if "com.roblox.client" in line or "ActivityNativeMain" in line:
                return (True, current_display_id)

    if saw_focus_line:
        return (False, None)

    if "com.roblox.client" in res.stdout or "ActivityNativeMain" in res.stdout:
        return (True, None)
    if "Lawnchair" in res.stdout:
        return (False, None)
    return (True, None)


def probe_roblox_focused(adb: Path, serial: str) -> bool:
    focused, _ = probe_roblox_focus_and_display(adb, serial)
    return focused


# --- Layer 2 Probe: Presence API with Duplicate Guard ---
def evaluate_presence_signal(
    slot_idx: int,
    instance_usernames: dict,
    live_presence: dict,
    now: float | None = None,
    active_slots: set[int] | None = None,
) -> tuple[str, str]:
    ts = now if now is not None else time.time()
    slot_key = str(slot_idx)
    username = str(instance_usernames.get(slot_key, "") or "").strip()
    if not username:
        return ("unavailable", "no_username")

    uname_lower = username.lower()
    active_keys = {str(s) for s in active_slots} if active_slots is not None else None
    dup_count = sum(
        1
        for key, val in instance_usernames.items()
        if (active_keys is None or str(key) in active_keys)
        and str(val or "").strip().lower() == uname_lower
    )
    if dup_count > 1:
        return ("unavailable", "duplicate_username")

    pres = live_presence.get(slot_key)
    if not isinstance(pres, dict) or not pres:
        return ("unavailable", "no_presence_data")

    last_updated = float(pres.get("last_updated", 0) or 0)
    if last_updated <= 0 or (ts - last_updated) > _PRESENCE_STALE_SECONDS:
        return ("unavailable", "stale_presence")

    status = str(pres.get("presence_status", "") or "").strip()
    ptype = pres.get("presence_type")
    if status == "InGame" or ptype == 2:
        return ("in_game", f"InGame:{pres.get('place_id') or ''}")

    return ("not_in_game", status or "Offline")


# --- Layer 3 Probes: Logcat & Network Stall ---
def probe_roblox_logcat_error(adb: Path, serial: str, pid: str = "") -> tuple[bool, int | None, str]:
    tokens = pid.strip().split()
    first_pid = tokens[0] if tokens else ""
    cmd = [str(adb), "-s", serial, "logcat", "-d"]
    if first_pid.isdigit():
        cmd.append(f"--pid={first_pid}")
    cmd.extend(["-t", "120"])

    try:
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return (False, None, "")

    if res.returncode != 0 or not res.stdout:
        return (False, None, "")

    filtered_lines = [
        line
        for line in res.stdout.splitlines()
        if not any(noise in line.lower() for noise in _LOGCAT_NOISE_SUBSTRINGS)
    ]
    text = "\n".join(filtered_lines)
    if not text:
        return (False, None, "")
    code_match = _LOGCAT_CODE_RE.search(text)
    matched_code: int | None = None
    if code_match:
        parsed = int(code_match.group(1))
        if parsed in _KNOWN_DISCONNECT_CODES:
            matched_code = parsed

    phrase_match = _LOGCAT_PHRASE_RE.search(text)
    if matched_code is not None or phrase_match:
        detail = (
            f"logcat:Error {matched_code}"
            if matched_code is not None
            else f"logcat:{phrase_match.group(1)}"
        )
        return (True, matched_code, detail)

    return (False, None, "")


def probe_device_net_bytes(adb: Path, serial: str, pid: str) -> int | None:
    tokens = pid.strip().split()
    first_pid = tokens[0] if tokens else ""
    if not first_pid.isdigit():
        return None

    try:
        res = subprocess.run(
            [str(adb), "-s", serial, "shell", "cat", f"/proc/{first_pid}/net/dev"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=4,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return None

    if res.returncode != 0 or not res.stdout:
        return None

    total_bytes = 0
    found_iface = False
    for line in res.stdout.splitlines():
        if ":" not in line:
            continue
        iface, stats = line.split(":", 1)
        if iface.strip() == "lo":
            continue
        cols = stats.split()
        if len(cols) < 9:
            continue
        try:
            rx_bytes = int(cols[0])
            tx_bytes = int(cols[8])
        except ValueError:
            continue
        total_bytes += rx_bytes + tx_bytes
        found_iface = True

    return total_bytes if found_iface else None


# --- Layer 4 Probe: On-Demand Windows WinRT OCR ---
def parse_ocr_disconnect_text(text: str) -> tuple[bool, int | None, str]:
    if not text or not text.strip():
        return (False, None, "")

    code_match = _OCR_CODE_RE.search(text)
    matched_code = int(code_match.group(1)) if code_match else None
    phrase_match = _OCR_PHRASE_RE.search(text)

    lower = text.lower()
    button_combo = "reconnect" in lower and ("leave" in lower or "retry" in lower)
    disconnected_modal = bool(_OCR_DISCONNECTED_RE.search(text)) and any(
        cue in lower for cue in _OCR_DISCONNECTED_CUES
    )

    if matched_code is not None or phrase_match or button_combo or disconnected_modal:
        excerpt = " ".join(text.split())[:140]
        return (True, matched_code, excerpt)

    return (False, None, "")


def _parse_dumpsys_display_sf_id(stdout: str, logical_display_id: int) -> str | None:
    for block in _DISPLAY_VIEWPORT_BLOCK_RE.findall(stdout):
        did_match = _VIEWPORT_DISPLAY_ID_RE.search(block)
        if not did_match or int(did_match.group(1)) != logical_display_id:
            continue
        uid_match = _LOCAL_UNIQUE_ID_RE.search(block)
        if uid_match:
            return uid_match.group(1)

    for block in _DISPLAY_INFO_BLOCK_RE.findall(stdout):
        did_match = _INFO_DISPLAY_ID_RE.search(block)
        if not did_match or int(did_match.group(1)) != logical_display_id:
            continue
        uid_match = _LOCAL_UNIQUE_ID_RE.search(block)
        if uid_match:
            return uid_match.group(1)
        phys_match = _PHYSICAL_DISPLAY_ID_RE.search(block)
        if phys_match:
            return phys_match.group(1)

    return None


def resolve_surfaceflinger_display_id(
    adb: Path,
    serial: str,
    logical_display_id: int | None,
) -> str | None:
    if logical_display_id is None:
        return None

    try:
        disp_res = subprocess.run(
            [str(adb), "-s", serial, "shell", "dumpsys", "display"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
        if disp_res.returncode == 0 and disp_res.stdout:
            sf_from_display = _parse_dumpsys_display_sf_id(disp_res.stdout, logical_display_id)
            if sf_from_display:
                return sf_from_display
    except (subprocess.SubprocessError, OSError):
        pass

    try:
        res = subprocess.run(
            [str(adb), "-s", serial, "shell", "dumpsys", "SurfaceFlinger", "--display-id"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return None

    if res.returncode != 0 or not res.stdout.strip():
        return None

    for line in res.stdout.splitlines():
        disp_match = _SF_DISPLAY_LINE_RE.search(line)
        if not disp_match:
            continue
        sf_id = disp_match.group(1)
        hwc_match = _SF_HWC_RE.search(line)
        port_match = _SF_PORT_RE.search(line)
        hwc_id = int(hwc_match.group(1)) if hwc_match else None
        port_id = int(port_match.group(1)) if port_match else None
        if hwc_id == logical_display_id or port_id == logical_display_id:
            return sf_id

    return None


def _run_winrt_ocr_on_png(png_bytes: bytes) -> str:
    if not png_bytes or len(png_bytes) < 64:
        return ""
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as tf:
            tmp_path = Path(tf.name)
        tmp_path.write_bytes(png_bytes)

        env = os.environ.copy()
        env["AGY_OCR_IMG"] = str(tmp_path)
        ocr_res = subprocess.run(
            [
                "powershell.exe",
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                _WINRT_OCR_SCRIPT,
            ],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=8,
            env=env,
            creationflags=_CREATE_NO_WINDOW,
        )
        if ocr_res.returncode != 0 or not ocr_res.stdout:
            return ""
        return ocr_res.stdout
    except (subprocess.SubprocessError, OSError):
        return ""
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass


def _capture_screencap_png(adb: Path, serial: str, sf_id: str | None = None) -> bytes | None:
    cmd = [str(adb), "-s", serial, "exec-out", "screencap"]
    if sf_id:
        cmd.extend(["-d", sf_id])
    cmd.append("-p")
    try:
        cap = subprocess.run(
            cmd,
            capture_output=True,
            timeout=6,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return None
    if cap.returncode != 0 or len(cap.stdout) < 64:
        return None
    return cap.stdout


def probe_screen_ocr_error(
    adb: Path,
    serial: str,
    display_id: int | None = None,
) -> tuple[bool, int | None, str]:
    sf_id = resolve_surfaceflinger_display_id(adb, serial, display_id) if display_id is not None else None
    if sf_id:
        targeted_png = _capture_screencap_png(adb, serial, sf_id=sf_id)
        if targeted_png:
            ocr_text = _run_winrt_ocr_on_png(targeted_png)
            if ocr_text.strip():
                return parse_ocr_disconnect_text(ocr_text)

    fallback_png = _capture_screencap_png(adb, serial, sf_id=None)
    if not fallback_png:
        return (False, None, "")
    return parse_ocr_disconnect_text(_run_winrt_ocr_on_png(fallback_png))


# --- Delta Key & Script Heartbeat ADB Helpers ---
def probe_adb_file_stat(
    adb: Path,
    serial: str,
    remote_path: str,
    runner: Callable[..., subprocess.CompletedProcess] | None = None,
) -> tuple[int | None, int | None]:
    exec_fn = runner or subprocess.run
    quoted_path = shlex.quote(remote_path)
    try:
        res = exec_fn(
            [str(adb), "-s", serial, "shell", f"stat -c '%Y %s' {quoted_path}"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=5,
            creationflags=_CREATE_NO_WINDOW,
        )
    except (subprocess.SubprocessError, OSError):
        return (None, None)

    if res.returncode != 0 or not res.stdout:
        return (None, None)

    parts = res.stdout.strip().split()
    if len(parts) < 2:
        return (None, None)
    try:
        epoch_mtime = int(parts[0])
        byte_size = int(parts[1])
    except ValueError:
        return (None, None)
    if epoch_mtime <= 0 or byte_size < 0:
        return (None, None)
    return (epoch_mtime, byte_size)


def probe_adb_file_sha256_prefix(
    adb: Path,
    serial: str,
    remote_path: str,
    runner: Callable[..., subprocess.CompletedProcess] | None = None,
) -> str | None:
    exec_fn = runner or subprocess.run
    quoted_path = shlex.quote(remote_path)
    for hash_cmd in (f"sha256sum {quoted_path}", f"md5sum {quoted_path}"):
        try:
            res = exec_fn(
                [str(adb), "-s", serial, "shell", hash_cmd],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=5,
                creationflags=_CREATE_NO_WINDOW,
            )
        except (subprocess.SubprocessError, OSError):
            continue

        if res.returncode != 0 or not res.stdout:
            continue
        first_line = res.stdout.strip().splitlines()[0].strip() if res.stdout.strip() else ""
        if not first_line:
            continue
        token = first_line.split()[0].lstrip("\\").strip()
        if _HEX_DIGEST_RE.match(token):
            return token[:12].lower()
    return None


def read_adb_json_file(
    adb: Path,
    serial: str,
    remote_path: str,
    runner: Callable[..., subprocess.CompletedProcess] | None = None,
) -> dict | None:
    exec_fn = runner or subprocess.run
    quoted_path = shlex.quote(remote_path)
    try:
        res = exec_fn(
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
        parsed = json.loads(res.stdout)
    except (ValueError, json.JSONDecodeError):
        return None
    return parsed if isinstance(parsed, dict) else None


def sync_delta_key_state_to_device(
    adb: Path,
    serial: str,
    renewed_at: int,
    duration_sec: int = 86400,
    source: str = "adb_license_mtime",
    now: float | None = None,
    runner: Callable[..., subprocess.CompletedProcess] | None = None,
    license_hash: str | None = None,
    expires_at: int | None = None,
) -> tuple[bool, dict]:
    exec_fn = runner or subprocess.run
    ts_int = int(now if now is not None else time.time())
    renewed_int = int(renewed_at)
    src_str = str(source or "adb_license_mtime")
    min_dur = 300 if src_str == "manual_set_hours" else 3600
    dur_int = max(min_dur, min(86400 * 7, int(duration_sec)))
    expires_int = int(expires_at) if (expires_at is not None and int(expires_at) > 0) else (renewed_int + dur_int)
    payload: dict[str, object] = {
        "version": 1,
        "renewedAt": renewed_int,
        "expiresAt": expires_int,
        "durationSec": dur_int,
        "source": src_str,
        "updatedAt": ts_int,
    }
    clean_hash = str(license_hash).strip().lower()[:16] if license_hash else ""
    if clean_hash:
        payload["licenseHash"] = clean_hash
    remote_dir = posixpath.dirname(DELTA_KEY_STATE_REMOTE_PATH)
    tmp_path: Path | None = None
    try:
        exec_fn(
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
            json.dump(payload, tf, indent=2, ensure_ascii=True)
            tf.write("\n")
            tmp_path = Path(tf.name)

        res = exec_fn(
            [str(adb), "-s", serial, "push", str(tmp_path), DELTA_KEY_STATE_REMOTE_PATH],
            capture_output=True,
            text=True,
            timeout=8,
            creationflags=_CREATE_NO_WINDOW,
        )
        return (res.returncode == 0, payload)
    except (subprocess.SubprocessError, OSError):
        return (False, payload)
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError:
                pass


def capture_device_screenshot_png(
    adb: Path,
    serial: str,
    display_id: int | None = None,
) -> bytes | None:
    if display_id is not None:
        sf_id = resolve_surfaceflinger_display_id(adb, serial, display_id)
        if sf_id:
            targeted = _capture_screencap_png(adb, serial, sf_id=sf_id)
            if targeted and targeted.startswith(b"\x89PNG"):
                return targeted

    fallback = _capture_screencap_png(adb, serial, sf_id=None)
    if fallback and fallback.startswith(b"\x89PNG"):
        return fallback
    return None


# --- Server Join Mode & Deeplink Helpers ---
def normalize_server_mode(mode: object) -> str:
    if not isinstance(mode, str):
        return "normal"
    cleaned = mode.strip().lower()
    return cleaned if cleaned in VALID_SERVER_MODES else "normal"


def build_roblox_launch_deeplink(place_id: int, job_id: str | None = None) -> str:
    clean_job = str(job_id or "").strip()
    if clean_job and _JOB_ID_RE.fullmatch(clean_job):
        return f"roblox://experiences/start?placeId={place_id}&gameInstanceId={clean_job}"
    return f"roblox://placeId={place_id}"


def _safe_num_float(val: object, default: float = 0.0) -> float:
    if isinstance(val, bool) or val is None:
        return default
    try:
        num = float(val)  # type: ignore[arg-type]
        return default if num != num else num
    except (TypeError, ValueError):
        return default


def _safe_num_int(val: object, default: int = 0) -> int:
    if isinstance(val, bool) or val is None:
        return default
    try:
        return int(float(val))  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default


def select_golden_server_job_id(
    yield_mem: dict | None,
    live_candidates: list[tuple[str, int, int, int | None]],
    exclude_job_id: str = "",
    now_ts: float | None = None,
) -> tuple[str | None, str]:
    if not isinstance(yield_mem, dict) or not yield_mem or not live_candidates:
        return (None, "")

    now_val = float(now_ts if now_ts is not None else time.time())
    exclude_clean = str(exclude_job_id or "").strip()
    matches: list[tuple[int, int, int, str, int, int]] = []

    for job_id, playing, max_players, ping_val in live_candidates:
        if exclude_clean and job_id == exclude_clean:
            continue
        entry = yield_mem.get(job_id)
        if not isinstance(entry, dict):
            continue

        expires_at = _safe_num_float(
            entry["expiresAt"] if "expiresAt" in entry else entry.get("expires_at"),
            0.0,
        )
        grief_count = _safe_num_int(
            entry["griefCount"] if "griefCount" in entry else entry.get("grief_count"),
            0,
        )
        hop_count = _safe_num_int(
            entry["hopCount"] if "hopCount" in entry else entry.get("hop_count"),
            0,
        )
        dodge_count = _safe_num_int(
            entry["dodgeCount"] if "dodgeCount" in entry else entry.get("dodge_count"),
            0,
        )
        dur_sec = _safe_num_int(
            entry["durationSec"] if "durationSec" in entry else entry.get("dur_sec"),
            0,
        )
        shards_hr = _safe_num_float(
            entry["shardsPerHr"] if "shardsPerHr" in entry else entry.get("shards_hr"),
            0.0,
        )
        kills_hr = _safe_num_float(
            entry["killsPerHr"] if "killsPerHr" in entry else entry.get("kills_hr"),
            0.0,
        )

        if expires_at <= now_val or grief_count > 0 or dur_sec < 300 or hop_count >= 2:
            continue

        m_mode = str(entry.get("mode") or "").strip().lower()
        if m_mode not in ("train", "combat"):
            m_mode = "combat" if (shards_hr > 0 or kills_hr > 0) else "train"

        if m_mode == "train":
            if dodge_count != 0:
                continue
        else:
            if not (shards_hr > 0 or kills_hr >= 1000):
                continue

        matches.append(
            (
                playing,
                -dur_sec,
                ping_val if ping_val is not None else 9999,
                job_id,
                playing,
                max_players,
            )
        )

    if not matches:
        return (None, "")

    matches.sort()
    _, _, _, best_job_id, best_playing, best_max_players = matches[0]
    return (best_job_id, f"golden:{best_playing}/{best_max_players}")


def pick_roblox_server_job_id(
    place_id: int,
    mode: str,
    exclude_job_id: str = "",
    yield_mem: dict | None = None,
) -> tuple[str | None, str]:
    normalized = normalize_server_mode(mode)
    has_yield_mem = isinstance(yield_mem, dict) and len(yield_mem) > 0
    if not place_id or place_id <= 0:
        return (None, "normal")
    if normalized == "normal" and not has_yield_mem:
        return (None, "normal")

    sort_order = "Desc" if normalized == "high_pop" else "Asc"
    url = (
        f"https://games.roblox.com/v1/games/{place_id}/servers/Public"
        f"?sortOrder={sort_order}&excludeFullGames=true&limit=25"
    )
    exclude_clean = str(exclude_job_id or "").strip()

    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 Genesis/3.0"})
        with urllib.request.urlopen(req, timeout=4.0) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, OSError, ValueError, json.JSONDecodeError):
        return (None, "normal" if normalized == "normal" else f"{normalized}_fallback_normal")
    except Exception:
        return (None, "normal" if normalized == "normal" else f"{normalized}_fallback_normal")

    raw_items = payload.get("data", []) if isinstance(payload, dict) else []
    if not isinstance(raw_items, list):
        return (None, "normal" if normalized == "normal" else f"{normalized}_fallback_normal")

    candidates: list[tuple[str, int, int, int | None]] = []
    for item in raw_items:
        if not isinstance(item, dict):
            continue
        job_id = str(item.get("id") or "").strip()
        if not _JOB_ID_RE.fullmatch(job_id):
            continue
        if exclude_clean and job_id == exclude_clean:
            continue
        playing = item.get("playing")
        max_players = item.get("maxPlayers")
        if (
            isinstance(playing, bool)
            or isinstance(max_players, bool)
            or not isinstance(playing, int)
            or not isinstance(max_players, int)
        ):
            continue
        if not (0 < playing < max_players):
            continue
        raw_ping = item.get("ping")
        ping_val: int | None = None
        if not isinstance(raw_ping, bool) and isinstance(raw_ping, (int, float)) and raw_ping > 0:
            ping_val = int(round(raw_ping))
        candidates.append((job_id, playing, max_players, ping_val))

    if not candidates:
        return (None, "normal" if normalized == "normal" else f"{normalized}_fallback_normal")

    if has_yield_mem and normalized in ("normal", "low_pop"):
        golden_id, golden_detail = select_golden_server_job_id(
            yield_mem,
            candidates,
            exclude_job_id=exclude_clean,
        )
        if golden_id:
            return (golden_id, golden_detail)

    if normalized == "normal":
        return (None, "normal")

    if normalized == "low_pop":
        candidates.sort(key=lambda c: (c[1], c[3] if c[3] is not None else 9999))
        job_id, playing, max_players, _ = candidates[0]
        return (job_id, f"low_pop:{playing}/{max_players}")

    if normalized == "high_pop":
        buffered = [c for c in candidates if (c[2] - c[1]) >= 2]
        pool = buffered if buffered else candidates
        pool.sort(key=lambda c: (-c[1], c[3] if c[3] is not None else 9999))
        job_id, playing, max_players, _ = pool[0]
        return (job_id, f"high_pop:{playing}/{max_players}")

    with_ping = [c for c in candidates if c[3] is not None and c[3] > 0]
    if with_ping:
        with_ping.sort(key=lambda c: (c[3] if c[3] is not None else 9999, -c[1]))
        job_id, _, _, ping_val = with_ping[0]
        return (job_id, f"low_ping:{ping_val}ms")

    job_id, playing, max_players, _ = candidates[0]
    return (job_id, f"low_ping:{playing}/{max_players}")
