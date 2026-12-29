from __future__ import annotations

import argparse
import asyncio
import json
import py_compile
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# --- Paths & Constants ---
ROBLOX_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = ROBLOX_ROOT.parent
DASHBOARD_DIR = REPO_ROOT / "Dashboard"
FRONTEND_DIR = DASHBOARD_DIR / "frontend"
SPTS_BUILD_PY = ROBLOX_ROOT / "games" / "spts" / "build.py"
SPTS_STRESS_PY = ROBLOX_ROOT / "games" / "spts" / "tests" / "stress_test.py"
PULL_AUDIT_PY = ROBLOX_ROOT / "tools" / "pull_and_audit.py"
SELF_PY = Path(__file__).resolve()
E2E_HISTORY_JSONL = DASHBOARD_DIR / "data" / "e2e_history.jsonl"
BRIDGE_BENCHMARK_MD = Path(r"G:\My Drive\AGY-Bridge\General\Genesis\00_STATE\E2E_BENCHMARK_LATEST.md")
LIVE_SPTS_DIAG_FALLBACK = Path(r"G:\My Drive\AGY-Bridge\General\Genesis\01_LIVE_SPTS\spts_diag.json")

DEFAULT_ADB_BIN = Path(r"C:\Program Files\Netease\MuMuPlayer\nx_main\adb.exe")
DEFAULT_ADB_SERIAL = "127.0.0.1:16416"
REMOTE_HUB_DIR = "/storage/emulated/0/Delta/Workspace/GenesisHub"
REMOTE_DEV_LUA = f"{REMOTE_HUB_DIR}/spts_dev.lua"
REMOTE_DIAG_JSON = f"{REMOTE_HUB_DIR}/diagnostics/spts_diag.json"
REMOTE_SELFTEST_JSON = f"{REMOTE_HUB_DIR}/diagnostics/spts_selftest.json"
REMOTE_VERIFY_JSON = f"{REMOTE_HUB_DIR}/diagnostics/spts_verify_v135.json"
REMOTE_DELTA_STATE_JSON = f"{REMOTE_HUB_DIR}/diagnostics/delta_key_state.json"
REMOTE_LICENSE_PATHS = (
    "/storage/emulated/0/Delta/Internals/Cache/.license",
    "/storage/emulated/0/Delta/Internals/Cache/license",
)
REQUIRED_DELTA_STATE_KEYS = (
    "version",
    "renewedAt",
    "expiresAt",
    "durationSec",
    "source",
    "updatedAt",
)
DASHBOARD_UNIT_TESTS = (
    "Dashboard/tests/test_delta_key_heartbeat.py",
    "Dashboard/tests/test_roblox_watchdog.py",
    "Dashboard/tests/test_mumu_monitor.py",
    "Dashboard/tests/test_discord_notifier.py",
    "Dashboard/tests/test_discord_bot.py",
)

_VERSION_RE = re.compile(r'"version"\s*:\s*"([^"]+)"')
_LUA_VERSION_RE = re.compile(r'version\s*=\s*"([^"]+)"')


@dataclass
class CheckResult:
    name: str
    status: str  # "PASS" | "FAIL" | "SKIP"
    duration_s: float
    detail: str = ""
    notes: list[str] = field(default_factory=list)


# --- Helpers ---
def _read_expected_spts_version() -> str:
    if not SPTS_BUILD_PY.is_file():
        return ""
    text = SPTS_BUILD_PY.read_text(encoding="utf-8", errors="replace")
    match = _VERSION_RE.search(text)
    return match.group(1) if match else ""


def _run_subprocess(cmd: list[str], cwd: Path, timeout: int = 180) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )


def _find_adb_bin() -> Path | None:
    if DEFAULT_ADB_BIN.is_file():
        return DEFAULT_ADB_BIN
    found = shutil.which("adb")
    return Path(found) if found else None


def _detect_adb_serial(adb: Path) -> str | None:
    proc = _run_subprocess([str(adb), "devices"], cwd=REPO_ROOT, timeout=10)
    if proc.returncode != 0:
        return None
    serials: list[str] = []
    for line in proc.stdout.splitlines()[1:]:
        parts = line.strip().split()
        if len(parts) >= 2 and parts[1] == "device":
            serials.append(parts[0])
    if DEFAULT_ADB_SERIAL in serials:
        return DEFAULT_ADB_SERIAL
    return serials[0] if serials else None


def _adb_shell(adb: Path, serial: str, cmd: str, timeout: int = 10) -> tuple[int, str]:
    proc = _run_subprocess([str(adb), "-s", serial, "shell", cmd], cwd=REPO_ROOT, timeout=timeout)
    return proc.returncode, proc.stdout


def _adb_stat(adb: Path, serial: str, remote_path: str) -> tuple[int | None, int | None]:
    code, out = _adb_shell(adb, serial, f"stat -c '%Y %s' {remote_path}")
    if code != 0 or not out.strip():
        return None, None
    parts = out.strip().split()
    if len(parts) < 2:
        return None, None
    try:
        return int(parts[0]), int(parts[1])
    except ValueError:
        return None, None


def _adb_read_json(adb: Path, serial: str, remote_path: str) -> dict[str, Any] | None:
    code, out = _adb_shell(adb, serial, f"cat {remote_path}", timeout=15)
    if code != 0 or not out.strip():
        return None
    try:
        parsed = json.loads(out)
    except (ValueError, json.JSONDecodeError):
        return None
    return parsed if isinstance(parsed, dict) else None


def _extract_summary_line(output: str) -> str:
    lines = [ln.strip() for ln in output.splitlines() if ln.strip()]
    if not lines:
        return ""
    for ln in reversed(lines):
        if any(tok in ln for tok in ("PASS", "OK", "FAILED", "Ran ", "error TS")):
            return ln[:140]
    return lines[-1][:140]


def _get_git_commit_short() -> str:
    try:
        proc = _run_subprocess(["git", "rev-parse", "--short", "HEAD"], cwd=REPO_ROOT, timeout=10)
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip()
    except Exception:
        pass
    return "unknown"


def _extract_live_perf(diag: dict[str, Any] | None) -> tuple[float | None, float | None]:
    if not isinstance(diag, dict):
        return None, None
    perf = diag.get("perf")
    if not isinstance(perf, dict):
        return None, None
    raw_fps = perf.get("fps")
    raw_ram = perf.get("ramMB")
    fps = round(float(raw_fps), 2) if isinstance(raw_fps, (int, float)) else None
    ram_mb = round(float(raw_ram), 1) if isinstance(raw_ram, (int, float)) else None
    return fps, ram_mb


def _read_previous_ledger_entry(path: Path) -> dict[str, Any] | None:
    if not path.is_file():
        return None
    try:
        lines = [ln.strip() for ln in path.read_text(encoding="utf-8", errors="replace").splitlines() if ln.strip()]
        if not lines:
            return None
        parsed = json.loads(lines[-1])
        return parsed if isinstance(parsed, dict) else None
    except (OSError, ValueError, json.JSONDecodeError):
        return None


def _fmt_delta(cur: float | None, prev: float | None, unit: str = "") -> str:
    if cur is None or prev is None:
        return "n/a"
    diff = cur - prev
    sign = "+" if diff >= 0 else ""
    return f"{sign}{diff:.2f}{unit}"


def _write_benchmark_ledger(
    results: list[CheckResult],
    duration_sec: float,
    live_fps: float | None,
    live_ram_mb: float | None,
    history_path: Path = E2E_HISTORY_JSONL,
    markdown_path: Path = BRIDGE_BENCHMARK_MD,
) -> dict[str, Any]:
    prev = _read_previous_ledger_entry(history_path)
    prev_dur = float(prev["duration_sec"]) if prev and isinstance(prev.get("duration_sec"), (int, float)) else None
    prev_fps = float(prev["live_fps"]) if prev and isinstance(prev.get("live_fps"), (int, float)) else None
    prev_ram = float(prev["live_ram_mb"]) if prev and isinstance(prev.get("live_ram_mb"), (int, float)) else None

    delta_dur = round(duration_sec - prev_dur, 2) if prev_dur is not None else None
    passed_count = sum(1 for r in results if r.status == "PASS")
    failed_count = sum(1 for r in results if r.status == "FAIL")
    skipped_count = sum(1 for r in results if r.status == "SKIP")

    entry: dict[str, Any] = {
        "timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "commit": _get_git_commit_short(),
        "duration_sec": round(duration_sec, 2),
        "suites": {
            "passed": passed_count,
            "failed": failed_count,
            "skipped": skipped_count,
            "checks": {r.name: r.status for r in results},
        },
        "live_fps": live_fps,
        "live_ram_mb": live_ram_mb,
        "delta_duration_sec": delta_dur,
    }

    history_path.parent.mkdir(parents=True, exist_ok=True)
    with history_path.open("a", encoding="utf-8", newline="\n") as fh:
        fh.write(json.dumps(entry, ensure_ascii=False) + "\n")

    lines = [
        "# Genesis E2E Benchmark Latest",
        "",
        f"- Timestamp: `{entry['timestamp']}`",
        f"- Commit: `{entry['commit']}`",
        f"- Duration: `{entry['duration_sec']:.2f}s` (delta vs prev: `{_fmt_delta(entry['duration_sec'], prev_dur, 's')}`)",
        f"- Suites: `{passed_count}` passed, `{failed_count}` failed, `{skipped_count}` skipped",
        f"- Live FPS: `{live_fps if live_fps is not None else 'n/a'}` (delta: `{_fmt_delta(live_fps, prev_fps)}`)",
        f"- Live RAM (MB): `{live_ram_mb if live_ram_mb is not None else 'n/a'}` (delta: `{_fmt_delta(live_ram_mb, prev_ram, ' MB')}`)",
        "",
        "## Suite Results",
        "",
        "| Suite | Status | Duration | Detail |",
        "| --- | --- | --- | --- |",
    ]
    for r in results:
        safe_detail = r.detail.replace("|", "/").replace("\n", " ")[:120]
        lines.append(f"| {r.name} | {r.status} | {r.duration_s:.2f}s | {safe_detail} |")

    if prev:
        prev_suites = prev.get("suites") if isinstance(prev.get("suites"), dict) else {}
        lines.extend(
            [
                "",
                "## Previous Run",
                "",
                f"- Timestamp: `{prev.get('timestamp', 'n/a')}`",
                f"- Commit: `{prev.get('commit', 'n/a')}`",
                f"- Duration: `{prev.get('duration_sec', 'n/a')}s`",
                f"- Suites: `{prev_suites.get('passed', 'n/a')}` passed, `{prev_suites.get('failed', 'n/a')}` failed, `{prev_suites.get('skipped', 'n/a')}` skipped",
            ]
        )

    markdown_path.parent.mkdir(parents=True, exist_ok=True)
    markdown_path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")
    return entry


# --- Audit Checks ---
def check_spts_stress_suite() -> CheckResult:
    t0 = time.monotonic()
    proc = _run_subprocess([sys.executable, str(SPTS_STRESS_PY)], cwd=REPO_ROOT, timeout=180)
    dt = time.monotonic() - t0
    ok = proc.returncode == 0
    detail = _extract_summary_line(proc.stdout + "\n" + proc.stderr)
    return CheckResult("SPTS Luau Stress Suite", "PASS" if ok else "FAIL", dt, detail)


def check_tools_syntax() -> CheckResult:
    t0 = time.monotonic()
    errors: list[str] = []
    for target in (PULL_AUDIT_PY, SELF_PY):
        try:
            py_compile.compile(str(target), doraise=True)
        except Exception as exc:
            errors.append(f"{target.name}: {exc}")
    dt = time.monotonic() - t0
    if errors:
        return CheckResult("SPTS Tools Syntax", "FAIL", dt, "; ".join(errors))
    return CheckResult("SPTS Tools Syntax", "PASS", dt, "pull_and_audit.py, run_genesis_e2e_audit.py compiled")


def check_dashboard_unit_tests() -> CheckResult:
    t0 = time.monotonic()
    cmd = [sys.executable, "-m", "unittest", *DASHBOARD_UNIT_TESTS]
    proc = _run_subprocess(cmd, cwd=REPO_ROOT, timeout=180)
    dt = time.monotonic() - t0
    combined = proc.stdout + "\n" + proc.stderr
    ok = proc.returncode == 0
    ran_match = re.search(r"Ran (\d+) tests?", combined)
    detail = f"{ran_match.group(0)} - {_extract_summary_line(combined)}" if ran_match else _extract_summary_line(combined)
    return CheckResult("Dashboard Backend Unit Tests", "PASS" if ok else "FAIL", dt, detail)


def check_frontend_typecheck(skip_frontend: bool) -> CheckResult:
    if skip_frontend:
        return CheckResult("Dashboard Frontend TypeCheck", "SKIP", 0.0, "--skip-frontend specified")
    t0 = time.monotonic()
    npx_bin = shutil.which("npx.cmd") or shutil.which("npx")
    if not npx_bin:
        return CheckResult("Dashboard Frontend TypeCheck", "FAIL", time.monotonic() - t0, "npx not found in PATH")
    proc = _run_subprocess([npx_bin, "tsc", "--noEmit"], cwd=FRONTEND_DIR, timeout=180)
    dt = time.monotonic() - t0
    if proc.returncode == 0:
        return CheckResult("Dashboard Frontend TypeCheck", "PASS", dt, "tsc --noEmit: 0 errors")
    return CheckResult("Dashboard Frontend TypeCheck", "FAIL", dt, _extract_summary_line(proc.stdout + "\n" + proc.stderr))


def check_live_mumu_audit(
    offline_only: bool,
    perf_out: dict[str, float | None] | None = None,
) -> CheckResult:
    if offline_only:
        return CheckResult("Live MuMu ADB & Contract Audit", "SKIP", 0.0, "--offline-only specified")

    t0 = time.monotonic()
    notes: list[str] = []
    failures: list[str] = []

    adb = _find_adb_bin()
    if not adb:
        return CheckResult("Live MuMu ADB & Contract Audit", "FAIL", time.monotonic() - t0, "adb.exe not found")

    serial = _detect_adb_serial(adb)
    if not serial:
        return CheckResult("Live MuMu ADB & Contract Audit", "FAIL", time.monotonic() - t0, "No online MuMu ADB device")
    notes.append(f"serial={serial}")

    expected_ver = _read_expected_spts_version()
    _code_head, dev_head = _adb_shell(adb, serial, f"head -n 45 {REMOTE_DEV_LUA}")
    dev_ver_match = _LUA_VERSION_RE.search(dev_head)
    dev_ver = dev_ver_match.group(1) if dev_ver_match else "unknown"
    if expected_ver and dev_ver != expected_ver:
        failures.append(f"spts_dev.lua version={dev_ver} != expected {expected_ver}")
    else:
        notes.append(f"spts_dev.lua={dev_ver}")

    now_epoch = int(time.time())
    best_lic_mtime = 0
    best_lic_path = ""
    for lic_path in REMOTE_LICENSE_PATHS:
        lic_mtime, lic_size = _adb_stat(adb, serial, lic_path)
        if lic_mtime is not None and lic_mtime > best_lic_mtime:
            best_lic_mtime = lic_mtime
            best_lic_path = f"{Path(lic_path).name}({lic_size}B)"
    if best_lic_mtime > 0:
        notes.append(f"license={best_lic_path}@mtime={best_lic_mtime}")
    else:
        failures.append("Delta .license/license not found on device")

    delta_state = _adb_read_json(adb, serial, REMOTE_DELTA_STATE_JSON)
    if delta_state is None:
        notes.append("delta_key_state.json=MISSING (awaiting Dashboard restart or first Watchdog v3.1 sync)")
    else:
        missing_keys = [k for k in REQUIRED_DELTA_STATE_KEYS if k not in delta_state]
        if missing_keys:
            failures.append(f"delta_key_state.json missing keys: {missing_keys}")
        else:
            rem_s = int(delta_state["expiresAt"]) - now_epoch
            notes.append(f"delta_key_state.json=OK(source={delta_state['source']},rem={rem_s}s)")

    diag_mtime, _diag_size = _adb_stat(adb, serial, REMOTE_DIAG_JSON)
    diag = _adb_read_json(adb, serial, REMOTE_DIAG_JSON)
    if diag_mtime is None or diag is None:
        failures.append("spts_diag.json missing or unreadable")
    else:
        fps, ram_mb = _extract_live_perf(diag)
        if perf_out is not None:
            perf_out["fps"] = fps
            perf_out["ram_mb"] = ram_mb
        diag_age = max(0, now_epoch - diag_mtime)
        diag_ver = str(diag.get("version") or "unknown")
        if isinstance(diag.get("runtimeErrors"), list):
            rt_err = len(diag["runtimeErrors"])
        else:
            rt_err = int(diag.get("runtimeErrorCount", 0) or 0)
        diag_meta = diag.get("meta") if isinstance(diag.get("meta"), dict) else {}
        boot_ui_err = int(diag.get("bootUiErrorCount", diag_meta.get("bootUiErrorCount", 0)) or 0)
        notes.append(f"diag_ver={diag_ver}, diag_age={diag_age}s, runtimeErr={rt_err}, bootUiErr={boot_ui_err}")
        if diag_age >= 120:
            failures.append(f"spts_diag.json stale ({diag_age}s >= 120s)")
        if rt_err != 0:
            failures.append(f"runtimeErrorCount={rt_err}")
        if boot_ui_err != 0:
            failures.append(f"bootUiErrorCount={boot_ui_err}")

    selftest = _adb_read_json(adb, serial, REMOTE_SELFTEST_JSON)
    if selftest is None:
        failures.append("spts_selftest.json missing or unreadable")
    else:
        st_passed = int(selftest.get("passed", selftest.get("pass", 0)) or 0)
        st_failed = int(selftest.get("failed", selftest.get("fail", 0)) or 0)
        st_total = int(selftest.get("total", st_passed + st_failed) or 0)
        if st_total == 0 and isinstance(selftest.get("checks"), list):
            st_total = len(selftest["checks"])
            st_passed = sum(1 for c in selftest["checks"] if isinstance(c, dict) and c.get("ok"))
            st_failed = st_total - st_passed
        notes.append(f"selftest={st_passed}/{st_total}")
        if st_total == 0 or st_failed != 0 or st_passed != st_total:
            failures.append(f"spts_selftest.json={st_passed}/{st_total} (failed={st_failed})")

    verify = _adb_read_json(adb, serial, REMOTE_VERIFY_JSON)
    if verify is None:
        failures.append("spts_verify_v135.json missing or unreadable")
    else:
        summary = verify.get("summary") if isinstance(verify.get("summary"), dict) else {}
        v_meta = verify.get("meta") if isinstance(verify.get("meta"), dict) else {}
        verify_ver = str(v_meta.get("version") or verify.get("version") or "unknown")
        v_passed = int(summary.get("passed", verify.get("passed", 0)) or 0)
        v_failed = int(summary.get("failed", verify.get("failed", 0)) or 0)
        v_total = int(summary.get("total", verify.get("total", v_passed + v_failed)) or 0)
        has_v137 = "v137" in verify or (isinstance(verify.get("checks"), dict) and "v137" in verify["checks"])
        has_delta_key = "deltaKey" in json.dumps(verify)
        if verify_ver != expected_ver and expected_ver:
            notes.append(
                f"verify={v_passed}/{v_total}(live={verify_ver}, pending reload to {expected_ver} for v137/deltaKey)"
            )
        else:
            notes.append(f"verify={v_passed}/{v_total}({verify_ver}), v137={has_v137}, deltaKey={has_delta_key}")
            if not has_v137:
                failures.append("spts_verify_v135.json missing v137 section")
            if not has_delta_key:
                failures.append("spts_verify_v135.json missing deltaKey telemetry")
        if v_total == 0 or v_failed != 0 or v_passed != v_total:
            failures.append(f"spts_verify_v135.json={v_passed}/{v_total} (failed={v_failed})")

    dt = time.monotonic() - t0
    if failures:
        return CheckResult("Live MuMu ADB & Contract Audit", "FAIL", dt, "; ".join(failures), notes)
    return CheckResult("Live MuMu ADB & Contract Audit", "PASS", dt, " | ".join(notes), notes)


def check_discord_screenshot_e2e(enabled: bool, offline_only: bool) -> CheckResult:
    if not enabled:
        return CheckResult("Discord Multipart Screenshot E2E", "SKIP", 0.0, "pass --test-discord-screenshot to run")
    if offline_only:
        return CheckResult("Discord Multipart Screenshot E2E", "SKIP", 0.0, "skipped due to --offline-only")

    t0 = time.monotonic()
    if str(DASHBOARD_DIR) not in sys.path:
        sys.path.insert(0, str(DASHBOARD_DIR))

    try:
        from backend.core.config import CONFIG
        from backend.services.discord_notifier import DiscordNotifier, NotificationEvent
        from backend.services.roblox_watchdog import capture_device_screenshot_png
    except Exception as exc:
        return CheckResult("Discord Multipart Screenshot E2E", "FAIL", time.monotonic() - t0, f"import error: {exc}")

    webhook_configured = bool(str(CONFIG.get("alerts", {}).get("discord_webhook_url", "") or "").strip())
    if not webhook_configured:
        return CheckResult("Discord Multipart Screenshot E2E", "FAIL", time.monotonic() - t0, "discord_webhook_url not configured")

    adb = _find_adb_bin()
    if not adb:
        return CheckResult("Discord Multipart Screenshot E2E", "FAIL", time.monotonic() - t0, "adb.exe not found")
    serial = _detect_adb_serial(adb)
    if not serial:
        return CheckResult("Discord Multipart Screenshot E2E", "FAIL", time.monotonic() - t0, "No online MuMu ADB device")

    png_bytes = capture_device_screenshot_png(adb, serial)
    if not png_bytes or not png_bytes.startswith(b"\x89PNG"):
        return CheckResult("Discord Multipart Screenshot E2E", "FAIL", time.monotonic() - t0, "Failed to capture valid PNG from MuMu")

    async def _send() -> dict:
        local_notifier = DiscordNotifier(
            config_provider=lambda: CONFIG,
            event_logger=lambda *_args: None,
            broadcaster=None,
        )
        ev = NotificationEvent(
            event_type="script_dead",
            severity="info",
            title="Genesis E2E Audit Screenshot Test",
            description="Automated verification of Watchdog v3.1 multipart PNG webhook delivery.",
            dedupe_key=f"e2e_screenshot_test:{int(time.time())}",
            fields=[
                {"name": "Serial", "value": serial, "inline": True},
                {"name": "PNG Size", "value": f"{len(png_bytes)} bytes", "inline": True},
            ],
            bypass_cooldown=True,
            bypass_toggle=True,
            attachment_png=png_bytes,
            attachment_filename="genesis_e2e_audit.png",
        )
        webhook_url = str(CONFIG.get("alerts", {}).get("discord_webhook_url", "") or "").strip()
        return await local_notifier._deliver_with_retry(ev, webhook_url)

    entry = asyncio.run(_send())
    dt = time.monotonic() - t0
    if entry.get("status") == "delivered":
        return CheckResult(
            "Discord Multipart Screenshot E2E",
            "PASS",
            dt,
            f"delivered HTTP {entry.get('http_status')} ({len(png_bytes)} bytes)",
        )
    return CheckResult(
        "Discord Multipart Screenshot E2E",
        "FAIL",
        dt,
        f"delivery failed HTTP {entry.get('http_status')} ({entry.get('error', '')})",
    )


# --- CLI Entry Point ---
def main() -> int:
    parser = argparse.ArgumentParser(description="Genesis Unified Full-Stack E2E Audit Suite")
    parser.add_argument("--offline-only", action="store_true", help="Skip live MuMu ADB contract checks")
    parser.add_argument("--skip-frontend", action="store_true", help="Skip frontend TypeScript check")
    parser.add_argument(
        "--test-discord-screenshot",
        action="store_true",
        help="Capture one live MuMu PNG and deliver a test multipart embed to Discord",
    )
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON summary")
    args = parser.parse_args()

    t_start = time.monotonic()
    perf_out: dict[str, float | None] = {"fps": None, "ram_mb": None}
    results = [
        check_spts_stress_suite(),
        check_tools_syntax(),
        check_dashboard_unit_tests(),
        check_frontend_typecheck(args.skip_frontend),
        check_live_mumu_audit(args.offline_only, perf_out=perf_out),
        check_discord_screenshot_e2e(args.test_discord_screenshot, args.offline_only),
    ]
    total_duration = time.monotonic() - t_start

    live_fps = perf_out["fps"]
    live_ram_mb = perf_out["ram_mb"]
    if (live_fps is None or live_ram_mb is None) and not args.offline_only and LIVE_SPTS_DIAG_FALLBACK.is_file():
        try:
            fallback_diag = json.loads(LIVE_SPTS_DIAG_FALLBACK.read_text(encoding="utf-8", errors="replace"))
            fb_fps, fb_ram = _extract_live_perf(fallback_diag)
            if live_fps is None:
                live_fps = fb_fps
            if live_ram_mb is None:
                live_ram_mb = fb_ram
        except (OSError, ValueError, json.JSONDecodeError):
            pass

    ledger_entry: dict[str, Any] | None = None
    try:
        ledger_entry = _write_benchmark_ledger(results, total_duration, live_fps, live_ram_mb)
    except OSError as exc:
        if not args.json:
            print(f"[WARN] Failed to update E2E benchmark ledger: {exc}")

    failed = [r for r in results if r.status == "FAIL"]
    passed = [r for r in results if r.status == "PASS"]
    skipped = [r for r in results if r.status == "SKIP"]

    if args.json:
        payload = {
            "ok": len(failed) == 0,
            "passed": len(passed),
            "failed": len(failed),
            "skipped": len(skipped),
            "duration_sec": round(total_duration, 2),
            "ledger": ledger_entry,
            "checks": [
                {
                    "name": r.name,
                    "status": r.status,
                    "duration_s": round(r.duration_s, 2),
                    "detail": r.detail,
                    "notes": r.notes,
                }
                for r in results
            ],
        }
        print(json.dumps(payload, indent=2))
    else:
        print("=== Genesis Full-Stack E2E Audit ===")
        for r in results:
            print(f"[{r.status}] {r.name:<36} ({r.duration_s:5.2f}s) {r.detail}")
        print(f"Summary: {len(passed)} passed, {len(failed)} failed, {len(skipped)} skipped ({total_duration:.2f}s)")
        if ledger_entry is not None:
            print(f"Ledger: {E2E_HISTORY_JSONL} | {BRIDGE_BENCHMARK_MD}")

    return 0 if not failed else 1


if __name__ == "__main__":
    raise SystemExit(main())
