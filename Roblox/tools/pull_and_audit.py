from __future__ import annotations

import argparse
import difflib
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

# --- Defaults ---
ADB_BIN = r"C:\Program Files\Netease\MuMuPlayer\nx_main\adb.exe"
ADB_DEVICE = "127.0.0.1:16416"
REMOTE_HUB_DIR = "/storage/emulated/0/Delta/Workspace/GenesisHub"
DEFAULT_OUT_DIR = Path(__file__).resolve().parent / ".pulled_dumps"

SECURITY_KEYWORDS = (
    "Kick",
    "Ban",
    "Admin",
    "Mod",
    "Anti",
    "Cheat",
    "Flag",
    "Detect",
    "InputPing",
    "FireServer",
    "InvokeServer",
    "Http",
    "Log",
)
SECURITY_RE = re.compile(r"\b(" + "|".join(SECURITY_KEYWORDS) + r")", re.IGNORECASE)
VERSION_DIR_RE = re.compile(r"^v(\d+)$")
PLAYER_PATH_RE = re.compile(r"^Players\.([^.]+)\.")
PLAYER_SCRIPTS_RE = re.compile(r"^Players\.[^.]+\.PlayerScripts\.(.+)$")
STARTER_PS_PREFIX = "StarterPlayer.StarterPlayerScripts."
BACKPACK_RE = re.compile(r"^Players\.[^.]+\.Backpack\.")
WORKSPACE_CHILD_RE = re.compile(r"^Workspace\.([^.]+)\.")

ROBLOX_ROOT = Path(__file__).resolve().parent.parent
WITH_CODE_FILES = [
    ROBLOX_ROOT / "games" / "spts" / "src" / "config.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "init.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "registry.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "state.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "services" / "combat_service.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "services" / "killlog_service.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "services" / "quest_service.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "services" / "rep_service.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "services" / "train_service.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "ui.lua",
    ROBLOX_ROOT / "games" / "spts" / "src" / "watcher.lua",
    ROBLOX_ROOT / "utils" / "ui_hub.lua",
    ROBLOX_ROOT / "utils" / "universal_tab.lua",
    ROBLOX_ROOT / "utils" / "universal_dumper.lua",
    ROBLOX_ROOT / "tools" / "pull_and_audit.py",
]


# --- ADB Helpers ---
def run_adb(adb_bin: str, device: str, args: list[str]) -> tuple[int, str, str]:
    cmd = [adb_bin, "-s", device, *args]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    return proc.returncode, proc.stdout.strip(), proc.stderr.strip()


def adb_pull(adb_bin: str, device: str, remote_path: str, local_path: Path) -> bool:
    local_path.parent.mkdir(parents=True, exist_ok=True)
    code, _, _ = run_adb(adb_bin, device, ["pull", remote_path, str(local_path)])
    return code == 0


def pick_target_game_from_guard(guard_path: Path) -> str | None:
    if not guard_path.is_file():
        return None
    try:
        data = json.loads(guard_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    places = data.get("places")
    if not isinstance(places, dict) or not places:
        return None

    def sort_key(item: tuple[str, Any]) -> tuple[int, str]:
        entry = item[1] if isinstance(item[1], dict) else {}
        pending = 1 if entry.get("pendingAudit") else 0
        ts = str(entry.get("lastDetectedAt") or entry.get("lastCheckedAt") or "")
        return (pending, ts)

    ranked = sorted(places.items(), key=sort_key, reverse=True)
    top_entry = ranked[0][1]
    if isinstance(top_entry, dict):
        clean_name = top_entry.get("cleanName")
        if isinstance(clean_name, str) and clean_name:
            return clean_name
    return None


def discover_remote_games(adb_bin: str, device: str) -> list[str]:
    code, out, _ = run_adb(adb_bin, device, ["shell", "ls", "-1", f"{REMOTE_HUB_DIR}/dumps"])
    if code != 0 or not out:
        return []
    return [line.strip().rstrip("/") for line in out.splitlines() if line.strip()]


def discover_remote_versions(adb_bin: str, device: str, game_name: str) -> list[tuple[int, str]]:
    code, out, _ = run_adb(adb_bin, device, ["shell", "ls", "-1", f"{REMOTE_HUB_DIR}/dumps/{game_name}"])
    if code != 0 or not out:
        return []
    versions: list[tuple[int, str]] = []
    for line in out.splitlines():
        name = line.strip().rstrip("/")
        m = VERSION_DIR_RE.match(name)
        if m:
            versions.append((int(m.group(1)), name))
    versions.sort(key=lambda item: item[0], reverse=True)
    return versions


# --- JSON Loaders & Normalization ---
def load_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, json.JSONDecodeError):
        return {}


def flatten_remotes(remotes_data: dict[str, Any]) -> dict[str, str]:
    out: dict[str, str] = {}
    for _, items in remotes_data.items():
        if not isinstance(items, list):
            continue
        for item in items:
            if isinstance(item, dict) and item.get("Path"):
                out[str(item["Path"])] = str(item.get("Type") or "Remote")
    return out


def extract_modules_map(modules_data: dict[str, Any]) -> dict[str, set[str]]:
    out: dict[str, set[str]] = {}
    for _, entry in modules_data.items():
        if not isinstance(entry, dict) or not entry.get("Path"):
            continue
        path = str(entry["Path"])
        data = entry.get("Data")
        keys = set(str(k) for k in data.keys()) if isinstance(data, dict) else set()
        out[path] = keys
    return out


def extract_attr_map(attr_data: dict[str, Any]) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    root_attrs = attr_data.get("rootAttributes")
    if isinstance(root_attrs, dict):
        for root_name, attrs in root_attrs.items():
            if attrs is not None:
                out[f"<Root>.{root_name}"] = {"value": None, "attributes": attrs}
    entries = attr_data.get("entries")
    if isinstance(entries, list):
        for item in entries:
            if isinstance(item, dict) and item.get("path"):
                out[str(item["path"])] = {
                    "value": item.get("value"),
                    "attributes": item.get("attributes"),
                }
    return out


def extract_scripts_map(dec_data: dict[str, Any]) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    scripts = dec_data.get("scripts")
    if not isinstance(scripts, list):
        return out
    for item in scripts:
        if isinstance(item, dict) and item.get("path"):
            out[str(item["path"])] = {
                "ok": bool(item.get("ok")),
                "source": str(item.get("source") or ""),
                "fallbackConstants": item.get("fallbackConstants") or [],
            }
    return out


def collect_known_players(master_info: dict[str, Any], runtime_globals: dict[str, Any], scripts_map: dict[str, dict[str, Any]]) -> set[str]:
    names: set[str] = set()
    p_name = master_info.get("PlayerName")
    if isinstance(p_name, str) and p_name and p_name != "Unknown":
        names.add(p_name)
    lp = runtime_globals.get("localPlayer")
    if isinstance(lp, dict):
        lp_name = lp.get("Name")
        if isinstance(lp_name, str) and lp_name:
            names.add(lp_name)
    for path in scripts_map.keys():
        m = PLAYER_PATH_RE.match(path)
        if m:
            names.add(m.group(1))
    return names


def filter_scripts_map(scripts_map: dict[str, dict[str, Any]], known_players: set[str]) -> dict[str, dict[str, Any]]:
    live_ps_rel: set[str] = set()
    for path in scripts_map.keys():
        m = PLAYER_SCRIPTS_RE.match(path)
        if m:
            live_ps_rel.add(m.group(1))

    filtered: dict[str, dict[str, Any]] = {}
    for path, entry in scripts_map.items():
        if "playermodule" in path.lower():
            continue
        if BACKPACK_RE.match(path):
            continue
        ws_m = WORKSPACE_CHILD_RE.match(path)
        if ws_m and ws_m.group(1) in known_players:
            continue
        if path.startswith(STARTER_PS_PREFIX):
            rel = path[len(STARTER_PS_PREFIX):]
            if rel in live_ps_rel:
                continue
        filtered[path] = entry
    return filtered


# --- Diff Engine ---
def diff_versions(prev_dir: Path, new_dir: Path) -> dict[str, Any]:
    prev_master = load_json(prev_dir / "MasterDump.json").get("DumpInfo", {})
    new_master = load_json(new_dir / "MasterDump.json").get("DumpInfo", {})

    prev_remotes = flatten_remotes(load_json(prev_dir / "Remotes.json"))
    new_remotes = flatten_remotes(load_json(new_dir / "Remotes.json"))
    remotes_added = sorted(set(new_remotes.keys()) - set(prev_remotes.keys()))
    remotes_removed = sorted(set(prev_remotes.keys()) - set(new_remotes.keys()))

    prev_mods = extract_modules_map(load_json(prev_dir / "Modules.json"))
    new_mods = extract_modules_map(load_json(new_dir / "Modules.json"))
    modules_added = sorted(set(new_mods.keys()) - set(prev_mods.keys()))
    modules_removed = sorted(set(prev_mods.keys()) - set(new_mods.keys()))
    modules_changed: list[dict[str, Any]] = []
    for path in sorted(set(prev_mods.keys()) & set(new_mods.keys())):
        added_k = sorted(new_mods[path] - prev_mods[path])
        removed_k = sorted(prev_mods[path] - new_mods[path])
        if added_k or removed_k:
            modules_changed.append({"path": path, "added": added_k, "removed": removed_k})

    prev_rg = load_json(prev_dir / "RuntimeGlobals.json")
    new_rg = load_json(new_dir / "RuntimeGlobals.json")
    prev_rg_keys = set(str(k) for k in (prev_rg.get("renv_G") or {}).keys()) if isinstance(prev_rg.get("renv_G"), dict) else set()
    new_rg_keys = set(str(k) for k in (new_rg.get("renv_G") or {}).keys()) if isinstance(new_rg.get("renv_G"), dict) else set()
    prev_streaming = (prev_rg.get("environment") or {}).get("StreamingEnabled") if isinstance(prev_rg.get("environment"), dict) else None
    new_streaming = (new_rg.get("environment") or {}).get("StreamingEnabled") if isinstance(new_rg.get("environment"), dict) else None
    runtime_globals_diff = {
        "renvGAdded": sorted(new_rg_keys - prev_rg_keys),
        "renvGRemoved": sorted(prev_rg_keys - new_rg_keys),
        "prevStreamingEnabled": prev_streaming,
        "newStreamingEnabled": new_streaming,
    }

    prev_attrs = extract_attr_map(load_json(prev_dir / "AttributesAndValues.json"))
    new_attrs = extract_attr_map(load_json(new_dir / "AttributesAndValues.json"))
    attrs_added = sorted(set(new_attrs.keys()) - set(prev_attrs.keys()))
    attrs_removed = sorted(set(prev_attrs.keys()) - set(new_attrs.keys()))
    attrs_changed: list[dict[str, Any]] = []
    for path in sorted(set(prev_attrs.keys()) & set(new_attrs.keys())):
        if prev_attrs[path] != new_attrs[path]:
            attrs_changed.append({"path": path, "prev": prev_attrs[path], "new": new_attrs[path]})

    raw_prev_scripts = extract_scripts_map(load_json(prev_dir / "Decompile.json"))
    raw_new_scripts = extract_scripts_map(load_json(new_dir / "Decompile.json"))
    prev_players = collect_known_players(prev_master, prev_rg, raw_prev_scripts)
    new_players = collect_known_players(new_master, new_rg, raw_new_scripts)
    known_players = prev_players | new_players
    prev_scripts = filter_scripts_map(raw_prev_scripts, known_players)
    new_scripts = filter_scripts_map(raw_new_scripts, known_players)

    scripts_added = sorted(set(new_scripts.keys()) - set(prev_scripts.keys()))
    scripts_removed = sorted(set(prev_scripts.keys()) - set(new_scripts.keys()))
    scripts_added_sources = {path: new_scripts[path]["source"] for path in scripts_added}
    scripts_changed: list[dict[str, Any]] = []
    security_hits: list[dict[str, Any]] = []

    for path in sorted(set(prev_scripts.keys()) & set(new_scripts.keys())):
        old_src = prev_scripts[path]["source"]
        new_src = new_scripts[path]["source"]
        old_consts = prev_scripts[path]["fallbackConstants"]
        new_consts = new_scripts[path]["fallbackConstants"]
        if old_src != new_src or old_consts != new_consts:
            full_hunks = list(
                difflib.unified_diff(
                    old_src.splitlines(),
                    new_src.splitlines(),
                    fromfile=f"{prev_dir.name}/{path}",
                    tofile=f"{new_dir.name}/{path}",
                    lineterm="",
                    n=3,
                )
            )
            matched_keywords = sorted(set(m.group(1) for line in full_hunks if line.startswith(("+", "-")) for m in SECURITY_RE.finditer(line)))
            entry = {
                "path": path,
                "hunks": full_hunks[:80],
                "fullHunks": full_hunks,
                "lenOld": len(old_src),
                "lenNew": len(new_src),
                "newSource": new_src,
                "keywords": matched_keywords,
            }
            scripts_changed.append(entry)
            if matched_keywords:
                security_hits.append(entry)

    return {
        "prevDir": prev_dir.name,
        "newDir": new_dir.name,
        "prevMaster": prev_master,
        "newMaster": new_master,
        "remotesAdded": remotes_added,
        "remotesRemoved": remotes_removed,
        "modulesAdded": modules_added,
        "modulesRemoved": modules_removed,
        "modulesChanged": modules_changed,
        "runtimeGlobalsDiff": runtime_globals_diff,
        "attrsAdded": attrs_added,
        "attrsRemoved": attrs_removed,
        "attrsChanged": attrs_changed,
        "scriptsAdded": scripts_added,
        "scriptsAddedSources": scripts_added_sources,
        "scriptsRemoved": scripts_removed,
        "scriptsChanged": scripts_changed,
        "securityHits": security_hits,
    }


def render_markdown_report(game_name: str, report: dict[str, Any]) -> str:
    pm = report["prevMaster"]
    nm = report["newMaster"]
    lines: list[str] = [
        f"# Genesis Update Audit Report: {game_name}",
        "",
        f"- **Previous Version:** `{report['prevDir']}` (PlaceVersion `{pm.get('PlaceVersion', '?')}`, Updated `{pm.get('UpdatedIso', '')}`)",
        f"- **New Version:** `{report['newDir']}` (PlaceVersion `{nm.get('PlaceVersion', '?')}`, Updated `{nm.get('UpdatedIso', '')}`)",
        "",
        "## Executive Summary",
        f"- **Remotes:** +{len(report['remotesAdded'])} / -{len(report['remotesRemoved'])}",
        f"- **Modules:** +{len(report['modulesAdded'])} / -{len(report['modulesRemoved'])} / ~{len(report['modulesChanged'])}",
        f"- **Attributes & Values:** +{len(report['attrsAdded'])} / -{len(report['attrsRemoved'])} / ~{len(report['attrsChanged'])}",
        f"- **Scripts:** +{len(report['scriptsAdded'])} / -{len(report['scriptsRemoved'])} / ~{len(report['scriptsChanged'])}",
        f"- **Security Keyword Hits:** {len(report['securityHits'])}",
        "",
    ]

    if report["securityHits"]:
        lines.append("## Security & Anti-Cheat Keyword Diffs")
        for hit in report["securityHits"]:
            lines.append(f"### `{hit['path']}` (Keywords: {', '.join(hit['keywords'])})")
            lines.append("```diff")
            lines.extend(hit["hunks"][:50])
            lines.append("```")
            lines.append("")

    if report["remotesAdded"] or report["remotesRemoved"]:
        lines.append("## Remote Changes")
        for r in report["remotesAdded"]:
            lines.append(f"- `[+]` `{r}`")
        for r in report["remotesRemoved"]:
            lines.append(f"- `[-]` `{r}`")
        lines.append("")

    if report["modulesAdded"] or report["modulesRemoved"] or report["modulesChanged"]:
        lines.append("## Module Changes")
        for m in report["modulesAdded"]:
            lines.append(f"- `[+]` `{m}`")
        for m in report["modulesRemoved"]:
            lines.append(f"- `[-]` `{m}`")
        for m in report["modulesChanged"]:
            lines.append(f"- `[~]` `{m['path']}` (+{len(m['added'])} keys, -{len(m['removed'])} keys)")
        lines.append("")

    if report["attrsAdded"] or report["attrsRemoved"] or report["attrsChanged"]:
        lines.append("## Attributes & ValueObjects Changes")
        for a in report["attrsAdded"][:40]:
            lines.append(f"- `[+]` `{a}`")
        for a in report["attrsRemoved"][:40]:
            lines.append(f"- `[-]` `{a}`")
        for a in report["attrsChanged"][:40]:
            lines.append(f"- `[~]` `{a['path']}`")
        lines.append("")

    if report["scriptsAdded"] or report["scriptsRemoved"] or report["scriptsChanged"]:
        lines.append("## Script Changes")
        for s in report["scriptsAdded"]:
            lines.append(f"- `[+]` `{s}`")
        for s in report["scriptsRemoved"]:
            lines.append(f"- `[-]` `{s}`")
        for s in report["scriptsChanged"]:
            lines.append(f"- `[~]` `{s['path']}`")
        lines.append("")

    return "\n".join(lines) + "\n"


def render_ai_audit_bundle(
    game_name: str,
    report: dict[str, Any],
    out_dir: Path,
    new_ver_dir: Path,
    with_code: bool = False,
) -> str:
    pm = report["prevMaster"]
    nm = report["newMaster"]
    rg = report.get("runtimeGlobalsDiff", {})
    lines: list[str] = [
        f"=== AI AUDIT BUNDLE: {game_name} ===",
        f"Version: {report['prevDir']} -> {report['newDir']}",
        f"PlaceVersion: {pm.get('PlaceVersion', '?')} -> {nm.get('PlaceVersion', '?')}",
        f"UpdatedIso: {pm.get('UpdatedIso', '')} -> {nm.get('UpdatedIso', '')}",
        f"Summary: Remotes +{len(report['remotesAdded'])}/-{len(report['remotesRemoved'])} | "
        f"Modules +{len(report['modulesAdded'])}/-{len(report['modulesRemoved'])}/~{len(report['modulesChanged'])} | "
        f"Attrs +{len(report['attrsAdded'])}/-{len(report['attrsRemoved'])}/~{len(report['attrsChanged'])} | "
        f"Scripts +{len(report['scriptsAdded'])}/-{len(report['scriptsRemoved'])}/~{len(report['scriptsChanged'])} | "
        f"SecurityHits {len(report['securityHits'])}",
        "",
        "--- 1. REMOTES DIFF ---",
        f"Added ({len(report['remotesAdded'])}):",
    ]
    for r in report["remotesAdded"]:
        lines.append(f"  + {r}")
    lines.append(f"Removed ({len(report['remotesRemoved'])}):")
    for r in report["remotesRemoved"]:
        lines.append(f"  - {r}")
    lines.append("")

    lines.append("--- 2. MODULES DIFF ---")
    lines.append(f"Added ({len(report['modulesAdded'])}):")
    for m in report["modulesAdded"]:
        lines.append(f"  + {m}")
    lines.append(f"Removed ({len(report['modulesRemoved'])}):")
    for m in report["modulesRemoved"]:
        lines.append(f"  - {m}")
    lines.append(f"Changed ({len(report['modulesChanged'])}):")
    for m in report["modulesChanged"]:
        lines.append(f"  ~ {m['path']}")
        if m["added"]:
            lines.append(f"    +keys: {', '.join(m['added'])}")
        if m["removed"]:
            lines.append(f"    -keys: {', '.join(m['removed'])}")
    lines.append("")

    lines.append("--- 3. RUNTIME GLOBALS DIFF ---")
    lines.append(f"StreamingEnabled: {rg.get('prevStreamingEnabled')} -> {rg.get('newStreamingEnabled')}")
    lines.append(f"renv_G Added ({len(rg.get('renvGAdded', []))}): {', '.join(rg.get('renvGAdded', []))}")
    lines.append(f"renv_G Removed ({len(rg.get('renvGRemoved', []))}): {', '.join(rg.get('renvGRemoved', []))}")
    lines.append("")

    lines.append("--- 4. ATTRIBUTES AND VALUES DIFF ---")
    for a in report["attrsAdded"]:
        lines.append(f"  + {a}")
    for a in report["attrsRemoved"]:
        lines.append(f"  - {a}")
    for a in report["attrsChanged"]:
        lines.append(f"  ~ {a['path']}: {json.dumps(a['prev'], ensure_ascii=False)} -> {json.dumps(a['new'], ensure_ascii=False)}")
    lines.append("")

    lines.append("--- 5. UNCAPPED SCRIPT UNIFIED DIFFS (n=3) ---")
    for s in report["scriptsChanged"]:
        lines.append(f"=== DIFF: {s['path']} ({s['lenOld']} -> {s['lenNew']} bytes, keywords={','.join(s['keywords']) or 'none'}) ===")
        lines.extend(s["fullHunks"])
        lines.append("")

    lines.append("--- 6. FULL SOURCE: NEW & HEAVILY EXPANDED SCRIPTS ---")
    added_sources = report.get("scriptsAddedSources", {})
    for path in report["scriptsAdded"]:
        src = added_sources.get(path, "")
        lines.append(f"=== NEW SCRIPT: {path} ({len(src)} bytes) ===")
        lines.append(src)
        lines.append("")
    for s in report["scriptsChanged"]:
        len_old = s["lenOld"]
        len_new = s["lenNew"]
        if len_new >= (len_old * 1.25) and (len_new - len_old) >= 2000:
            lines.append(f"=== EXPANDED SCRIPT: {s['path']} ({len_old} -> {len_new} bytes) ===")
            lines.append(s["newSource"])
            lines.append("")

    lines.append("--- 7. DIAGNOSTICS & UPDATEDIFF ---")
    for diag_name in ("spts_verify_v135.json", "spts_diag.json", "spts_selftest.json", "last_death.json"):
        diag_path = out_dir / diag_name
        if diag_path.is_file():
            lines.append(f"=== {diag_name} ===")
            lines.append(diag_path.read_text(encoding="utf-8", errors="replace"))
            lines.append("")
    update_diff_path = new_ver_dir / "UpdateDiff.json"
    if update_diff_path.is_file():
        lines.append("=== UpdateDiff.json ===")
        lines.append(update_diff_path.read_text(encoding="utf-8", errors="replace"))
        lines.append("")

    if with_code:
        lines.append("--- 8. LOCAL SPTS CORE SOURCE FILES ---")
        code_files = list(WITH_CODE_FILES)
        spts_ui_dir = ROBLOX_ROOT / "games" / "spts" / "src" / "ui"
        if spts_ui_dir.is_dir():
            code_files.extend(sorted(spts_ui_dir.glob("*.lua")))
        for code_path in code_files:
            if code_path.is_file():
                rel = code_path.relative_to(ROBLOX_ROOT.parent) if ROBLOX_ROOT.parent in code_path.parents else code_path
                lines.append(f"=== SOURCE: {rel.as_posix()} ===")
                lines.append(code_path.read_text(encoding="utf-8", errors="replace"))
                lines.append("")

    return "\n".join(lines) + "\n"


def find_local_versions(game_dir: Path) -> list[tuple[int, Path]]:
    versions: list[tuple[int, Path]] = []
    if not game_dir.is_dir():
        return versions
    for child in game_dir.iterdir():
        if child.is_dir():
            m = VERSION_DIR_RE.match(child.name)
            if m:
                versions.append((int(m.group(1)), child))
    versions.sort(key=lambda item: item[0], reverse=True)
    return versions


def resolve_local_game_dir(out_dir: Path, game_name: str | None) -> tuple[str, Path]:
    if game_name:
        return game_name, out_dir / game_name
    guard_pick = pick_target_game_from_guard(out_dir / "update_guard.json")
    if guard_pick and (out_dir / guard_pick).is_dir():
        return guard_pick, out_dir / guard_pick
    if out_dir.is_dir():
        for child in sorted(out_dir.iterdir()):
            if child.is_dir() and find_local_versions(child):
                return child.name, child
        if find_local_versions(out_dir):
            return out_dir.name, out_dir
    return game_name or "Unknown", out_dir / (game_name or "Unknown")


def run_verify_only(args: argparse.Namespace, out_dir: Path) -> int:
    diag_files = (
        "spts_verify_v135.json",
        "spts_diag.json",
        "spts_selftest.json",
        "last_death.json",
    )
    if not args.no_pull:
        for fname in diag_files:
            adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/{fname}", out_dir / fname)

    verify_data = load_json(out_dir / "spts_verify_v135.json")
    diag_data = load_json(out_dir / "spts_diag.json")
    selftest_data = load_json(out_dir / "spts_selftest.json")
    last_death_data = load_json(out_dir / "last_death.json")

    bundle = {
        "verify": verify_data,
        "diag": diag_data,
        "selftest": selftest_data,
        "lastDeath": last_death_data if last_death_data else None,
    }
    bundle_path = out_dir / "V135_VERIFY_BUNDLE.json"
    bundle_text = json.dumps(bundle, indent=2, ensure_ascii=False)
    bundle_path.write_text(bundle_text, encoding="utf-8")

    if args.to_downloads:
        user_profile = os.environ.get("USERPROFILE") or str(Path.home())
        downloads_path = Path(user_profile) / "Downloads" / "V135_VERIFY_BUNDLE.json"
        downloads_path.parent.mkdir(parents=True, exist_ok=True)
        downloads_path.write_text(bundle_text, encoding="utf-8")

    if not verify_data:
        print("[ERROR] spts_verify_v135.json not found or empty.", file=sys.stderr)
        print(f"Bundle written: {bundle_path}")
        return 1

    meta = verify_data.get("meta") or {}
    passed = int(verify_data.get("passed") or 0)
    failed = int(verify_data.get("failed") or 0)
    checks = verify_data.get("summaryChecks") or []
    print(f"=== Genesis SPTS Verify v8.0.0 Summary ({meta.get('version', '?')} @ {meta.get('commit', '?')}, PV {meta.get('placeVersion', '?')}) ===")
    print(f"Overall: {passed} passed, {failed} failed")
    for ch in checks:
        if isinstance(ch, dict):
            status = "PASS" if ch.get("ok") else "FAIL"
            print(f"  [{status}] {ch.get('name', '?')}")
    p1 = verify_data.get("phase1") or {}
    p2 = verify_data.get("phase2") or {}
    p3 = verify_data.get("phase3") or {}
    p4 = verify_data.get("phase4") or {}
    p5 = verify_data.get("phase5") or {}
    rp = p2.get("renderProbe") or {}
    health = verify_data.get("health") or {}
    print(f"Phase 1: saveLoaded={p1.get('saveLoaded')} desynced={p1.get('dataDesynced')} zeroDmgMobs={(p1.get('dodgeZeroDmg') or {}).get('zeroDamageMobs')}")
    print(f"Phase 2: fpsRecovered={rp.get('fpsRecovered')} beforeFps={(rp.get('before') or {}).get('fps')} afterFps={(rp.get('afterRestore') or {}).get('fps')} trendSamples={len(p2.get('trendHistory') or [])}")
    print(f"Phase 3: fastSkillSpeed={(p3.get('cooldowns') or {}).get('fastSkillSpeed')} activeTrainStat={p3.get('activeTrainStat')}")
    print(f"Phase 4: f2pAcceptGifts={(p4.get('f2pGuard') or {}).get('serverAcceptGifts')} otherPlayers={len((p4.get('serverPowerAudit') or {}).get('otherPlayers') or [])}")
    print(f"Phase 5: predictive={(p5.get('predictive') or {}).get('configEnabled')} sniper={(p5.get('sniper') or {}).get('configEnabled')}")
    v720 = verify_data.get("v720") or {}
    if v720:
        v1 = v720.get("phase1") or {}
        v2 = v720.get("phase2") or {}
        v3 = v720.get("phase3") or {}
        v1_stealth = v1.get("stealth") or {}
        sc = v3.get("sniperCatalog") or {}
        sc_zones = sc.get("zones") or []
        sc_eligible = sum(1 for z in sc_zones if isinstance(z, dict) and z.get("eligible"))
        pw = v3.get("piecewiseEtaAudit") or {}
        pw_summary = ", ".join(
            f"{k}:jumps={int((pw.get(k) or {}).get('jumpCount') or 0)}"
            for k in ("FS", "BT", "PP")
            if isinstance(pw.get(k), dict)
        )
        print(f"v7.2.0 P1: head9Or10FalsePositive={v1_stealth.get('head9Or10FalsePositive')} src={v1.get('localPowerSource')} lbCache={v1.get('leaderboardCacheCount')}")
        print(f"v7.2.0 P2: preWarp={v2.get('preWarpCount')} dualPerch={v2.get('dualPerchPair')}/{v2.get('dualPerchMidpoint')} fsRateHealth={v2.get('fsRateHealth')}")
        print(f"v7.2.0 P3: sniperZones={len(sc_zones)} eligible={sc_eligible} swordRain={sc.get('swordRainUnlocked')} specials={sc.get('specialCount')} clampOk={v3.get('clampToWorldBoundsAvailable')}")
        if pw_summary:
            print(f"v7.2.0 ETA: {pw_summary}")
    v810 = verify_data.get("v810") or {}
    if v810:
        ab = v810.get("antiBan") or {}
        v138l = v810.get("v138Live") or {}
        print(
            f"VERIFY_V810: universalAlive={v810.get('universalAlive')} kpiGrid={v810.get('kpiGridReady')} "
            f"travelMode={v810.get('travelMode')} expertMode={v810.get('expertMode')} "
            f"ghostPct={ab.get('ghostRatioPct')} risk={ab.get('watchlistRisk')} "
            f"tokMin={v138l.get('rankTokensPerMin')} gift={v138l.get('pendingTokenGift')}"
        )
    v800 = verify_data.get("v800") or {}
    if v800:
        print(
            f"VERIFY_V800: rejoinHook={v800.get('rejoinHookActive')} strictStealth={v800.get('strictStealth')} "
            f"adminAction={v800.get('adminAction')} sniperReapBlocked={v800.get('sniperReapBlocked')} "
            f"packWeights={v800.get('packChanceWeightsLoaded')} tcShop={v800.get('timeCoinShopLoaded')} "
            f"skillCdStrip={v800.get('skillCdStripReady')} uiSyncClean={v800.get('uiSyncClean')}"
        )
    v790 = verify_data.get("v790") or {}
    if v790:
        ss = v790.get("sovereignShield") or {}
        bc = v790.get("blitzCycle") or {}
        sr = bc.get("sessionRates") or {}
        fw = v790.get("frostWraithReadiness") or {}
        unsup = bc.get("dualPerchUnsupported") or {}
        print(f"v7.9.2 Shield: alt={ss.get('skySiegeAlt')} perchAlt={ss.get('skySiegeCooldownPerchAlt')} orbitR={ss.get('skySiegeOrbitRadius')} mobDodge={ss.get('mobDodgeCount')} uiDodge={ss.get('uiDodgeCount')} lastDodge={ss.get('lastDodgeReason')} respawnWalk={ss.get('respawnWalkCount')} deaths={ss.get('deaths')} grief={ss.get('griefDeaths')}")
        print(f"v7.9.2 BlitzCycle: btDipEn={bc.get('idleBtDipEnabled')} btDipCnt={bc.get('idleBtDipCount')} ({bc.get('idleBtDipSec')}s) hideDrop={bc.get('perfHideDropVfx')} hideXp={bc.get('perfHideXpPopups')} visited={bc.get('visitedZoneCount')} {bc.get('visitedZoneIds')} preWarp={bc.get('preWarpCount')} wakeProbes={bc.get('wakeProbeCount')} spawnAnt={bc.get('spawnAnticipationCount')} unsup={list(unsup.keys()) if isinstance(unsup, dict) else []} FS={sr.get('FS')} BT={sr.get('BT')} PP={sr.get('PP')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={bc.get('remotesPerMin')}")
        print(f"v7.9.2 FrostWraith: fsPct={fw.get('fsTarget100SxPct')} specials={fw.get('unlockedSpecialSkills')} sniperCatalog={fw.get('sniperCatalogCount')}")
    v780 = verify_data.get("v780") or {}
    if v780:
        gs = v780.get("godmodeShield") or {}
        qf = v780.get("quadFarm") or {}
        sr = qf.get("sessionRates") or {}
        fw = v780.get("frostWraithReadiness") or {}
        unsup = qf.get("dualPerchUnsupported") or {}
        print(f"v7.8.0 Shield: alt={gs.get('skySiegeAlt')} orbitR={gs.get('skySiegeOrbitRadius')} mobDodge={gs.get('mobDodgeCount')} lastDodge={gs.get('lastDodgeReason')} respawnWalk={gs.get('respawnWalkCount')} deaths={gs.get('deaths')} grief={gs.get('griefDeaths')}")
        print(f"v7.8.0 QuadFarm: btDip={qf.get('idleBtDipActive')}/{qf.get('idleBtDipCount')} ({qf.get('idleBtDipSec')}s) visited={qf.get('visitedZoneCount')} {qf.get('visitedZoneIds')} preWarp={qf.get('preWarpCount')} wakeProbes={qf.get('wakeProbeCount')} spawnAnt={qf.get('spawnAnticipationCount')} unsup={list(unsup.keys()) if isinstance(unsup, dict) else []} FS={sr.get('FS')} BT={sr.get('BT')} PP={sr.get('PP')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={qf.get('remotesPerMin')}")
        print(f"v7.8.0 FrostWraith: fsPct={fw.get('fsTarget100SxPct')} specials={fw.get('unlockedSpecialSkills')} sniperCatalog={fw.get('sniperCatalogCount')}")
    v770 = verify_data.get("v770") or {}
    if v770:
        zds = v770.get("zeroDeathShield") or {}
        hb = v770.get("hyperBlitz") or {}
        sr = hb.get("sessionRates") or {}
        fw = v770.get("frostWraithReadiness") or {}
        unsup = hb.get("dualPerchUnsupported") or {}
        print(f"v7.7.0 Shield: alt={zds.get('skySiegeAlt')} skySiege={zds.get('skySiegeActive')}/{zds.get('skySiegeZoneId')} slamBlocked={zds.get('slamReflectBlockedCount')} mobDodge={zds.get('mobDodgeCount')} deaths={zds.get('deaths')} grief={zds.get('griefDeaths')} lastKiller={zds.get('lastDeathKiller')}")
        print(f"v7.7.0 HyperBlitz: visited={hb.get('visitedZoneCount')} {hb.get('visitedZoneIds')} preWarp={hb.get('preWarpCount')} wakeProbes={hb.get('wakeProbeCount')} spawnAnt={hb.get('spawnAnticipationCount')} unsup={list(unsup.keys()) if isinstance(unsup, dict) else []} FS={sr.get('FS')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={hb.get('remotesPerMin')}")
        print(f"v7.7.0 FrostWraith: fsPct={fw.get('fsTarget100SxPct')} specials={fw.get('unlockedSpecialSkills')} sniperCatalog={fw.get('sniperCatalogCount')}")
    v760 = verify_data.get("v760") or {}
    if v760:
        sh = v760.get("immortalShield") or {}
        tb = v760.get("tightBlitz") or {}
        sr = tb.get("sessionRates") or {}
        ac = v760.get("armorCalibration") or {}
        bc = ac.get("leaderboardBoardCounts") or {}
        unsup = tb.get("dualPerchUnsupported") or {}
        print(f"v7.6.0 Shield: skySiege={sh.get('skySiegeActive')}/{sh.get('skySiegeZoneId')} slamBlocked={sh.get('slamReflectBlockedCount')} deaths={sh.get('deaths')} grief={sh.get('griefDeaths')} lastKiller={sh.get('lastDeathKiller')}")
        print(f"v7.6.0 TightBlitz: visited={tb.get('visitedZoneCount')} {tb.get('visitedZoneIds')} wakeProbes={tb.get('wakeProbeCount')} preWarp={tb.get('preWarpCount')} spawnAnt={tb.get('spawnAnticipationCount')} unsup={list(unsup.keys()) if isinstance(unsup, dict) else []} FS={sr.get('FS')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={tb.get('remotesPerMin')}")
        print(f"v7.6.0 ArmorCal: boards(tp/fs/bt)={bc.get('tp')}/{bc.get('fs')}/{bc.get('bt')} others={len(ac.get('otherPlayers') or [])}")
    v750 = verify_data.get("v750") or {}
    if v750:
        pw = v750.get("proximityWake") or {}
        sr = pw.get("sessionRates") or {}
        pi = v750.get("powerIntel") or {}
        bc = pi.get("leaderboardBoardCounts") or {}
        unsup = pw.get("dualPerchUnsupported") or {}
        print(f"v7.5.0 ProximityWake: visited={pw.get('visitedZoneCount')} {pw.get('visitedZoneIds')} wakeProbes={pw.get('wakeProbeCount')} preWarp={pw.get('preWarpCount')} spawnAnt={pw.get('spawnAnticipationCount')} dualPerch={pw.get('dualPerchPair')}/{pw.get('dualPerchMidpoint')} unsup={list(unsup.keys()) if isinstance(unsup, dict) else []} FS={sr.get('FS')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={pw.get('remotesPerMin')}")
        print(f"v7.5.0 Power: localTP={pi.get('localTP')} boards(tp/fs/bt)={bc.get('tp')}/{bc.get('fs')}/{bc.get('bt')} others={len(pi.get('otherPlayers') or [])}")
    v740 = verify_data.get("v740") or {}
    if v740:
        hc = v740.get("hyperCycle") or {}
        sr = hc.get("sessionRates") or {}
        pi = v740.get("powerIntel") or {}
        bench = hc.get("dualPerchBench") or {}
        print(f"v7.4.0 HyperCycle: preWarp={hc.get('preWarpCount')} spawnAnt={hc.get('spawnAnticipationCount')} sphereSuppressed={hc.get('sphereSuppressed')} dualPerch={hc.get('dualPerchPair')}/{hc.get('dualPerchMidpoint')} benchKeys={len(bench) if isinstance(bench, dict) else 0} FS={sr.get('FS')} Shards={sr.get('Shards')} Kills={sr.get('Kills')} rpm={hc.get('remotesPerMin')}")
        print(f"v7.4.0 Power: localTP={pi.get('localTP')} lbCache={pi.get('leaderboardCacheCount')} others={len(pi.get('otherPlayers') or [])}")
    v730 = verify_data.get("v730") or {}
    if v730:
        pi = v730.get("powerIntel") or {}
        od = v730.get("overdrive") or {}
        sr = od.get("sessionRates") or {}
        print(f"v7.3.0 Power: src={pi.get('localPlayerSource')} lbCache={pi.get('leaderboardCacheCount')} others={len(pi.get('otherPlayers') or [])}")
        print(f"v7.3.0 Overdrive: preWarp={od.get('preWarpCount')} spawnAnt={od.get('spawnAnticipationCount')} sphereSuppressed={od.get('sphereSuppressed')} dualPerch={od.get('dualPerchPair')}/{od.get('dualPerchMidpoint')} FS={sr.get('FS')} Shards={sr.get('Shards')} Kills={sr.get('Kills')}")
    print(f"Health: selfTest={health.get('passed')}/{int(health.get('passed') or 0) + int(health.get('failed') or 0)} runtimeErrors={health.get('runtimeErrors')} deaths={health.get('deaths')}")
    print(f"Bundle written: {bundle_path}")
    return 0 if failed == 0 else 1


# --- CLI Entrypoint ---
def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Genesis Hub PC-Side ADB Dump Pull & Update Audit CLI")
    parser.add_argument("--game", help="CleanGameName folder to audit (defaults to latest updated game)")
    parser.add_argument("--device", default=ADB_DEVICE, help=f"ADB device address (default: {ADB_DEVICE})")
    parser.add_argument("--adb", default=ADB_BIN, help="Path to adb.exe")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT_DIR, help="Local output directory for pulled dumps")
    parser.add_argument("--no-pull", action="store_true", help="Skip ADB pull and diff existing local version folders")
    parser.add_argument("--verify-only", action="store_true", help="Pull only v8.1.0/VERIFY_V810 verification & diagnostics JSONs and write V135_VERIFY_BUNDLE.json")
    parser.add_argument("--with-code", action="store_true", help="Append local SPTS core source files to AI_AUDIT_BUNDLE.txt")
    parser.add_argument("--bundle-out", type=Path, default=None, help="Output path for AI_AUDIT_BUNDLE.txt")
    parser.add_argument("--to-downloads", action="store_true", help="Copy output bundle to %%USERPROFILE%%\\Downloads")
    args = parser.parse_args(argv)

    out_dir: Path = args.out
    out_dir.mkdir(parents=True, exist_ok=True)
    if args.verify_only:
        return run_verify_only(args, out_dir)
    target_game: str | None = args.game

    if not args.no_pull:
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/update_guard.json", out_dir / "update_guard.json")
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/spts_verify_v135.json", out_dir / "spts_verify_v135.json")
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/spts_diag.json", out_dir / "spts_diag.json")
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/spts_selftest.json", out_dir / "spts_selftest.json")
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/last_death.json", out_dir / "last_death.json")

        if not target_game:
            target_game = pick_target_game_from_guard(out_dir / "update_guard.json")
        if not target_game:
            remote_games = discover_remote_games(args.adb, args.device)
            if remote_games:
                target_game = remote_games[0]

        if not target_game:
            print("[ERROR] Could not determine target game from update_guard.json or remote dumps.", file=sys.stderr)
            return 1

        remote_versions = discover_remote_versions(args.adb, args.device, target_game)
        if not remote_versions:
            print(f"[ERROR] No versioned dumps found on device for {target_game}.", file=sys.stderr)
            return 1

        for _, ver_name in remote_versions[:2]:
            local_ver_dir = out_dir / target_game / ver_name
            adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/dumps/{target_game}/{ver_name}", local_ver_dir)

    resolved_name, game_dir = resolve_local_game_dir(out_dir, target_game)
    local_versions = find_local_versions(game_dir)
    if len(local_versions) < 2:
        print(f"[ERROR] Need at least 2 versioned folders in {game_dir} to diff (found {len(local_versions)}).", file=sys.stderr)
        return 1

    new_ver_dir = local_versions[0][1]
    prev_ver_dir = local_versions[1][1]
    diff_report = diff_versions(prev_ver_dir, new_ver_dir)
    md_text = render_markdown_report(resolved_name, diff_report)

    report_path = game_dir / "AUDIT_REPORT.md"
    report_path.write_text(md_text, encoding="utf-8")

    bundle_text = render_ai_audit_bundle(resolved_name, diff_report, out_dir, new_ver_dir, with_code=args.with_code)
    bundle_path: Path = args.bundle_out if args.bundle_out is not None else (game_dir / "AI_AUDIT_BUNDLE.txt")
    bundle_path.parent.mkdir(parents=True, exist_ok=True)
    bundle_path.write_text(bundle_text, encoding="utf-8")

    if args.to_downloads:
        user_profile = os.environ.get("USERPROFILE") or str(Path.home())
        downloads_path = Path(user_profile) / "Downloads" / "AI_AUDIT_BUNDLE.txt"
        downloads_path.parent.mkdir(parents=True, exist_ok=True)
        downloads_path.write_text(bundle_text, encoding="utf-8")

    print(f"=== Genesis Update Audit: {resolved_name} ({prev_ver_dir.name} -> {new_ver_dir.name}) ===")
    print(f"Remotes: +{len(diff_report['remotesAdded'])} / -{len(diff_report['remotesRemoved'])}")
    print(f"Modules: +{len(diff_report['modulesAdded'])} / -{len(diff_report['modulesRemoved'])} / ~{len(diff_report['modulesChanged'])}")
    print(f"Attrs/Vals: +{len(diff_report['attrsAdded'])} / -{len(diff_report['attrsRemoved'])} / ~{len(diff_report['attrsChanged'])}")
    print(f"Scripts: +{len(diff_report['scriptsAdded'])} / -{len(diff_report['scriptsRemoved'])} / ~{len(diff_report['scriptsChanged'])}")
    print(f"Security Hits: {len(diff_report['securityHits'])}")
    print(f"Report written: {report_path}")
    print(f"Bundle written: {bundle_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
