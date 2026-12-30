import asyncio
import json
import os
import re
import subprocess
import time
from pathlib import Path

from backend.core.events import add_event
from backend.services.discord_roblox import (
    DEFAULT_LIVE_SPTS_DIR,
    pull_spts_lightweight_files,
    send_spts_remote_command_adb,
)

# --- Constants ---
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
DEV_ROOT = Path(r"C:\Dev")
GEMINI_ROOT = Path(r"C:\Users\rocke\.gemini")
BRIDGE_ROOT = Path(r"G:\My Drive\AGY-Bridge")
GENESIS_REPO = Path(r"C:\Dev\General\Genesis")
GENESIS_LATEST_DIFF_PATH = BRIDGE_ROOT / "General" / "Genesis" / "00_STATE" / "LATEST_DIFF.txt"
SYNC_BRIDGE_PS1 = GEMINI_ROOT / "bin" / "sync-bridge.ps1"
SYNC_AGY_PS1 = GEMINI_ROOT / "bin" / "sync-agy-config.ps1"

SCAN_INTERVAL_SEC = 15.0
DEBOUNCE_SEC = 30.0
SPTS_LIGHT_PULL_INTERVAL_SEC = 1200.0
SUBPROCESS_TIMEOUT_SEC = 180

_IGNORED_DIRS: frozenset[str] = frozenset(
    {
        ".git",
        "node_modules",
        ".venv",
        "venv",
        "__pycache__",
        "dist",
        "build",
        ".next",
        ".cache",
        "target",
        "dumps",
        ".pulled_dumps",
        ".firebase",
        "plugins-vault",
        "antigravity-browser-profile",
        "conversations",
        "sidecar_data",
        "daemon",
        "log",
        "logs",
        "antigravity",
        "antigravity-backup",
        "antigravity-cli",
        "antigravity-ide",
        "sandbox",
        "skills-archive-gcp",
        "workflows-archive",
    }
)
_IGNORED_EXTS: frozenset[str] = frozenset(
    {
        ".exe",
        ".dll",
        ".zip",
        ".7z",
        ".tar",
        ".gz",
        ".png",
        ".jpg",
        ".jpeg",
        ".webp",
        ".gif",
        ".mp4",
        ".mov",
        ".pdf",
        ".pdb",
        ".lock",
        ".pyc",
        ".key",
        ".pem",
        ".db",
        ".sqlite",
        ".sqlite3",
        ".vdi",
        ".bak",
        ".old",
        ".tmp",
        ".log",
        ".csv",
    }
)
_IGNORED_NAMES: frozenset[str] = frozenset(
    {
        "sessions.json",
        "mcp_oauth_tokens.json",
        "desktop.ini",
        ".remote_plugin_sync_state.lock",
        "remote_plugin_sync_state.json",
        "package-lock.json",
    }
)

_WEBHOOK_RE = re.compile(
    r"https://(?:ptb\.|canary\.)?discord(?:app)?\.com/api/webhooks/[^\s\"'<>\)]+",
    re.IGNORECASE,
)
_TOKEN_PREFIX_RE = re.compile(
    r"\b(?:ghp_|AIza|sk-|sbp_|figd_|rk_(?:live|test)_|sk_(?:live|test)_|pk_(?:live|test)_)[A-Za-z0-9_\-\.]{4,}"
)
_JSON_SECRET_RE = re.compile(
    r'(?i)("(?:discord_bot_token|pin_hash|salt|[A-Za-z0-9_.\-]*(?:token|api_?key|secret|password|webhook(?:_url)?))"\s*:\s*)"([^"]*)"'
)
_KV_SECRET_RE = re.compile(
    r"""(?i)(\b(?:discord_bot_token|pin_hash|salt)\b\s*[:=]\s*)(["'])([^"'\r\n]{4,})\2"""
)

# --- Sync Locks ---
_sync_lock = asyncio.Lock()
_audit_lock = asyncio.Lock()


# --- Secret Redaction ---
def redact_secrets(text: str, ext: str = "") -> str:
    if not text:
        return text
    out = _WEBHOOK_RE.sub("[REDACTED_WEBHOOK]", text)
    out = _TOKEN_PREFIX_RE.sub("[REDACTED]", out)
    if ext.lower() == ".json":
        out = _JSON_SECRET_RE.sub(r'\1"[REDACTED]"', out)
    else:
        out = _KV_SECRET_RE.sub(r"\1\2[REDACTED]\2", out)
    return out


# --- Mtime Snapshot & Debounce ---
def _is_env_blocked(name: str) -> bool:
    low = name.lower()
    if low in (".env.example", ".env.sample", ".env.template"):
        return False
    return low == ".env" or low.startswith(".env.") or low.endswith(".env")


def scan_root_latest_mtime(root: Path) -> float:
    if not root.exists():
        return 0.0
    latest = 0.0
    stack: list[Path] = [root]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as it:
                for entry in it:
                    name_low = entry.name.lower()
                    if entry.is_dir(follow_symlinks=False):
                        if name_low in _IGNORED_DIRS:
                            continue
                        if name_low == "data" and current.name.lower() == "dashboard":
                            continue
                        stack.append(Path(entry.path))
                        continue
                    if name_low in _IGNORED_NAMES or _is_env_blocked(name_low):
                        continue
                    ext = os.path.splitext(name_low)[1]
                    if ext in _IGNORED_EXTS:
                        continue
                    try:
                        mt = entry.stat(follow_symlinks=False).st_mtime
                        if mt > latest:
                            latest = mt
                    except OSError:
                        continue
        except OSError:
            continue
    return latest


def should_flush_debounced(
    pending_since: float | None,
    now: float,
    debounce_sec: float = DEBOUNCE_SEC,
) -> bool:
    if pending_since is None:
        return False
    return (now - pending_since) >= max(0.0, float(debounce_sec))


# --- Hidden PowerShell Runners ---
def _run_ps1_hidden(script_path: Path, args: list[str] | None = None) -> dict:
    if not script_path.is_file():
        return {"ok": False, "returncode": -1, "output": f"Missing script: {script_path}"}
    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(script_path),
    ]
    if args:
        cmd.extend(args)
    try:
        res = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=SUBPROCESS_TIMEOUT_SEC,
            creationflags=_CREATE_NO_WINDOW,
        )
        out = ((res.stdout or "") + "\n" + (res.stderr or "")).strip()
        return {
            "ok": res.returncode == 0,
            "returncode": res.returncode,
            "output": out[-1200:],
        }
    except (subprocess.SubprocessError, OSError) as exc:
        return {"ok": False, "returncode": -1, "output": str(exc)}


async def trigger_bridge_sync_now(
    project: str | None = None,
    all_projects: bool = False,
    sync_agy: bool = False,
    force: bool = True,
) -> dict:
    t0 = time.monotonic()
    async with _sync_lock:
        results: dict[str, dict] = {}
        if all_projects:
            args = ["-All"]
            if force:
                args.append("-Force")
            results["bridge"] = await asyncio.to_thread(_run_ps1_hidden, SYNC_BRIDGE_PS1, args)
        elif project:
            args = [str(project)]
            if str(project).lower() == "genesis":
                args.extend(["-RepoPath", str(GENESIS_REPO)])
            if force:
                args.append("-Force")
            results["bridge"] = await asyncio.to_thread(_run_ps1_hidden, SYNC_BRIDGE_PS1, args)

        if sync_agy:
            results["agy_config"] = await asyncio.to_thread(_run_ps1_hidden, SYNC_AGY_PS1, None)

        if not results:
            args = ["-All", "-Force"] if force else ["-All"]
            results["bridge"] = await asyncio.to_thread(_run_ps1_hidden, SYNC_BRIDGE_PS1, args)

        all_ok = all(bool(r.get("ok")) for r in results.values())
        dur = round(time.monotonic() - t0, 2)
        return {
            "ok": all_ok,
            "duration_sec": dur,
            "results": results,
        }


# --- SPTS Audit Report Summary Helpers ---
def _read_json_safe(path: Path) -> dict | None:
    if not path.is_file():
        return None
    try:
        raw = json.loads(path.read_text(encoding="utf-8", errors="replace"))
        return raw if isinstance(raw, dict) else None
    except (OSError, ValueError, json.JSONDecodeError):
        return None


def _extract_failed_checks(report: dict, list_key: str, prefix: str) -> list[str]:
    items = report.get(list_key)
    if not isinstance(items, list):
        return []
    failed: list[str] = []
    for item in items:
        if not isinstance(item, dict) or item.get("ok") is not False:
            continue
        name = str(item.get("name") or item.get("check") or "unnamed").strip()
        failed.append(f"{prefix}:{name}" if prefix else name)
    return failed


def summarize_live_spts_reports(live_dir: Path | None = None) -> dict:
    target = live_dir or DEFAULT_LIVE_SPTS_DIR
    st = _read_json_safe(target / "spts_selftest.json") or {}
    vr = _read_json_safe(target / "spts_verify_v135.json") or {}
    pr = _read_json_safe(target / "spts_audit_probe.json") or {}

    st_pass = int(st.get("passed", 0) or 0)
    st_fail = int(st.get("failed", 0) or 0)
    vr_pass = int(vr.get("passed", 0) or 0)
    vr_fail = int(vr.get("failed", 0) or 0)
    pr_pass = int(pr.get("passed", 0) or 0)
    pr_fail = int(pr.get("failed", 0) or 0)
    rt_err = int((vr.get("health") or {}).get("runtimeErrors", 0) or 0) if isinstance(vr.get("health"), dict) else 0

    failed_checks: list[str] = []
    for label in (
        *_extract_failed_checks(vr, "summaryChecks", "verify"),
        *_extract_failed_checks(st, "checks", "selftest"),
    ):
        if label not in failed_checks:
            failed_checks.append(label)

    st_str = f"{st_pass}/{st_pass + st_fail}" if (st_pass + st_fail) > 0 else "n/a"
    vr_str = f"{vr_pass}/{vr_pass + vr_fail}" if (vr_pass + vr_fail) > 0 else "n/a"
    pr_str = f"{pr_pass}/{pr_pass + pr_fail}" if (pr_pass + pr_fail) > 0 else "n/a"
    return {
        "selftest": st_str,
        "verify": vr_str,
        "probe": pr_str,
        "errors": rt_err,
        "failed_checks": failed_checks,
        "summary_line": f"ST:{st_str} | V:{vr_str} | P:{pr_str} | Err:{rt_err}",
    }


async def run_spts_audit_and_sync(
    include_dumps: bool = False,
    instance_idx: int | None = None,
    wait_ack_sec: float = 25.0,
) -> dict:
    t0 = time.monotonic()
    async with _audit_lock:
        ack = await asyncio.to_thread(
            send_spts_remote_command_adb,
            "run_full_audit",
            {},
            instance_idx,
            min(25.0, max(0.0, float(wait_ack_sec))),
        )
        pull_res = await asyncio.to_thread(
            pull_spts_lightweight_files,
            DEFAULT_LIVE_SPTS_DIR,
            instance_idx,
            bool(include_dumps),
        )
        bridge_res = await trigger_bridge_sync_now(project="Genesis", all_projects=False, sync_agy=False, force=True)
        reports = summarize_live_spts_reports(DEFAULT_LIVE_SPTS_DIR)
        failed_checks = list(reports.get("failed_checks") or [])
        dur = round(time.monotonic() - t0, 2)
        transport_ok = (
            bool(ack.get("acked"))
            and bool(pull_res.get("ok"))
            and bool(bridge_res.get("ok"))
        )
        audit_passed = bool(ack.get("ok")) and len(failed_checks) == 0
        warn_suffix = f" | warnings={len(failed_checks)}" if (transport_ok and not audit_passed) else ""
        add_event(
            "system",
            f"SPTS Audit & Sync: {reports['summary_line']}{warn_suffix} | pull={pull_res.get('pulled_count', 0)} | {dur:.1f}s",
        )
        return {
            "ok": transport_ok,
            "audit_passed": audit_passed,
            "failed_checks": failed_checks,
            "ack": ack,
            "pull": pull_res,
            "bridge": bridge_res,
            "reports": reports,
            "summary_line": reports["summary_line"],
            "duration_sec": dur,
        }


# --- Boot-Time Commit Drift Sync ---
_BRANCH_COMMIT_RE = re.compile(r"^BranchCommit:\s*(.+)$", re.MULTILINE)


def _get_local_git_short_head(repo_path: Path = GENESIS_REPO) -> str:
    if not repo_path.is_dir():
        return ""
    try:
        res = subprocess.run(
            ["git", "-C", str(repo_path), "rev-parse", "--short", "HEAD"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=10,
            creationflags=_CREATE_NO_WINDOW,
        )
        if res.returncode == 0:
            return (res.stdout or "").strip()
    except (subprocess.SubprocessError, OSError):
        pass
    return ""


def _read_bridge_branch_commit(diff_path: Path = GENESIS_LATEST_DIFF_PATH) -> str:
    if not diff_path.is_file():
        return ""
    try:
        text = diff_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    match = _BRANCH_COMMIT_RE.search(text)
    if not match:
        return ""
    raw_val = match.group(1).strip()
    if "@" in raw_val:
        raw_val = raw_val.rsplit("@", 1)[-1].strip()
    return raw_val


async def sync_genesis_bridge_if_commit_mismatched(
    repo_path: Path = GENESIS_REPO,
    diff_path: Path = GENESIS_LATEST_DIFF_PATH,
) -> bool:
    local_head = await asyncio.to_thread(_get_local_git_short_head, repo_path)
    if not local_head:
        return False
    bridge_head = await asyncio.to_thread(_read_bridge_branch_commit, diff_path)
    same_commit = bool(bridge_head) and (
        local_head.startswith(bridge_head) or bridge_head.startswith(local_head)
    )
    if same_commit:
        return False
    await trigger_bridge_sync_now(project="Genesis", force=True)
    return True


# --- Background Watcher Loop (15s scan / 30s debounce / 20m SPTS pull) ---
async def bridge_watcher_loop() -> None:
    try:
        await sync_genesis_bridge_if_commit_mismatched()
    except asyncio.CancelledError:
        raise
    except Exception:
        pass

    last_dev_mtime = await asyncio.to_thread(scan_root_latest_mtime, DEV_ROOT)
    last_gem_mtime = await asyncio.to_thread(scan_root_latest_mtime, GEMINI_ROOT)
    dev_pending_since: float | None = None
    gem_pending_since: float | None = None
    last_spts_pull_at = time.monotonic()

    while True:
        await asyncio.sleep(SCAN_INTERVAL_SEC)
        now = time.monotonic()

        try:
            cur_dev_mtime = await asyncio.to_thread(scan_root_latest_mtime, DEV_ROOT)
            if cur_dev_mtime > last_dev_mtime:
                last_dev_mtime = cur_dev_mtime
                if dev_pending_since is None:
                    dev_pending_since = now

            cur_gem_mtime = await asyncio.to_thread(scan_root_latest_mtime, GEMINI_ROOT)
            if cur_gem_mtime > last_gem_mtime:
                last_gem_mtime = cur_gem_mtime
                if gem_pending_since is None:
                    gem_pending_since = now

            flush_dev = should_flush_debounced(dev_pending_since, now, DEBOUNCE_SEC)
            flush_gem = should_flush_debounced(gem_pending_since, now, DEBOUNCE_SEC)
            if flush_dev or flush_gem:
                if flush_dev:
                    dev_pending_since = None
                if flush_gem:
                    gem_pending_since = None
                await trigger_bridge_sync_now(
                    all_projects=flush_dev,
                    sync_agy=flush_gem,
                    force=True,
                )

            if (now - last_spts_pull_at) >= SPTS_LIGHT_PULL_INTERVAL_SEC:
                last_spts_pull_at = now
                await asyncio.to_thread(pull_spts_lightweight_files, DEFAULT_LIVE_SPTS_DIR, None, False)
        except asyncio.CancelledError:
            raise
        except Exception:
            continue
