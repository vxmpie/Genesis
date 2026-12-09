from __future__ import annotations

import argparse
import difflib
import json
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

    prev_attrs = extract_attr_map(load_json(prev_dir / "AttributesAndValues.json"))
    new_attrs = extract_attr_map(load_json(new_dir / "AttributesAndValues.json"))
    attrs_added = sorted(set(new_attrs.keys()) - set(prev_attrs.keys()))
    attrs_removed = sorted(set(prev_attrs.keys()) - set(new_attrs.keys()))
    attrs_changed: list[dict[str, Any]] = []
    for path in sorted(set(prev_attrs.keys()) & set(new_attrs.keys())):
        if prev_attrs[path] != new_attrs[path]:
            attrs_changed.append({"path": path, "prev": prev_attrs[path], "new": new_attrs[path]})

    prev_scripts = extract_scripts_map(load_json(prev_dir / "Decompile.json"))
    new_scripts = extract_scripts_map(load_json(new_dir / "Decompile.json"))
    scripts_added = sorted(set(new_scripts.keys()) - set(prev_scripts.keys()))
    scripts_removed = sorted(set(prev_scripts.keys()) - set(new_scripts.keys()))
    scripts_changed: list[dict[str, Any]] = []
    security_hits: list[dict[str, Any]] = []

    for path in sorted(set(prev_scripts.keys()) & set(new_scripts.keys())):
        old_src = prev_scripts[path]["source"]
        new_src = new_scripts[path]["source"]
        old_consts = prev_scripts[path]["fallbackConstants"]
        new_consts = new_scripts[path]["fallbackConstants"]
        if old_src != new_src or old_consts != new_consts:
            hunks = list(
                difflib.unified_diff(
                    old_src.splitlines(),
                    new_src.splitlines(),
                    fromfile=f"{prev_dir.name}/{path}",
                    tofile=f"{new_dir.name}/{path}",
                    lineterm="",
                    n=2,
                )
            )
            matched_keywords = sorted(set(m.group(1) for line in hunks if line.startswith(("+", "-")) for m in SECURITY_RE.finditer(line)))
            entry = {
                "path": path,
                "hunks": hunks[:80],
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
        "attrsAdded": attrs_added,
        "attrsRemoved": attrs_removed,
        "attrsChanged": attrs_changed,
        "scriptsAdded": scripts_added,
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


# --- CLI Entrypoint ---
def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Genesis Hub PC-Side ADB Dump Pull & Update Audit CLI")
    parser.add_argument("--game", help="CleanGameName folder to audit (defaults to latest updated game)")
    parser.add_argument("--device", default=ADB_DEVICE, help=f"ADB device address (default: {ADB_DEVICE})")
    parser.add_argument("--adb", default=ADB_BIN, help="Path to adb.exe")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT_DIR, help="Local output directory for pulled dumps")
    parser.add_argument("--no-pull", action="store_true", help="Skip ADB pull and diff existing local version folders")
    args = parser.parse_args(argv)

    out_dir: Path = args.out
    out_dir.mkdir(parents=True, exist_ok=True)
    target_game: str | None = args.game

    if not args.no_pull:
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/update_guard.json", out_dir / "update_guard.json")
        adb_pull(args.adb, args.device, f"{REMOTE_HUB_DIR}/diagnostics/spts_diag.json", out_dir / "spts_diag.json")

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

    print(f"=== Genesis Update Audit: {resolved_name} ({prev_ver_dir.name} -> {new_ver_dir.name}) ===")
    print(f"Remotes: +{len(diff_report['remotesAdded'])} / -{len(diff_report['remotesRemoved'])}")
    print(f"Modules: +{len(diff_report['modulesAdded'])} / -{len(diff_report['modulesRemoved'])} / ~{len(diff_report['modulesChanged'])}")
    print(f"Attrs/Vals: +{len(diff_report['attrsAdded'])} / -{len(diff_report['attrsRemoved'])} / ~{len(diff_report['attrsChanged'])}")
    print(f"Scripts: +{len(diff_report['scriptsAdded'])} / -{len(diff_report['scriptsRemoved'])} / ~{len(diff_report['scriptsChanged'])}")
    print(f"Security Hits: {len(diff_report['securityHits'])}")
    print(f"Report written: {report_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
