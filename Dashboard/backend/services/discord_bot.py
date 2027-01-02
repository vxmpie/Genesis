import asyncio
import hashlib
import json
import os
import re
import socket
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable

import psutil
import websockets

from backend.core.config import CONFIG, DATA_DIR
from backend.core.events import add_event, get_all_events_snapshot
from backend.services.bridge_sync import run_spts_audit_and_sync, trigger_bridge_sync_now
from backend.services.discord_charts import (
    render_boss_report_png,
    render_pc_telemetry_chart_png,
    render_spts_growth_chart_png,
    resolve_spts_growth_stat,
)
from backend.services.discord_ops import (
    analyze_nightly_logs,
    build_spts_update_diff_digest,
    verify_delta_key_live,
)
from backend.services.discord_notifier import (
    DISCORD_API_BASE,
    is_quiet_hours_active,
    purge_discord_channel_messages,
    sanitize_error_text,
    should_ping_role,
)
from backend.services.discord_roblox import (
    capture_roblox_screenshot_png,
    filter_growth_entries_by_hours,
    get_live_delta_key_snapshot,
    get_live_spts_snapshot,
    get_live_warnetopia_snapshot,
    get_spts_growth_history_adb,
    get_spts_last_death_adb,
    get_spts_rejoin_history_adb,
    inject_delta_key_adb,
    reset_delta_key_timer_adb,
    send_spts_remote_command_adb,
    set_delta_key_remaining_adb,
)
from backend.services.discord_templates import (
    ALL_CATEGORIES,
    BOT_HUB_NICK,
    CATEGORY_CHILL,
    CATEGORY_FEEDS,
    CATEGORY_PC,
    CATEGORY_ROBLOX,
    CATEGORY_SPTS,
    CATEGORY_START,
    CATEGORY_STATS,
    CHANNEL_NAMES,
    CHANNEL_TOPICS,
    GUILD_HUB_NAME,
    HUD_PRESETS,
    HUD_V5_PREFIXES,
    ROLE_DEFINITIONS,
    SELF_ROLE_KEYS,
    THEME_PRESETS,
    TOPOLOGY_VERSION,
    UI_ICONS,
    attach_tech_tab_menu,
    build_command_guide_payload,
    build_delta_key_hub_payload,
    build_pc_alerts_header_payload,
    build_pc_console_payload,
    build_pvp_session_summary_payload,
    build_roblox_alerts_header_payload,
    build_server_blueprint_markdown,
    build_spts_alerts_header_payload,
    build_spts_board_payload,
    build_spts_chart_components,
    build_spts_milestones_header_payload,
    build_vault_header_payload,
    build_warnetopia_board_payload,
    build_welcome_hub_payload,
    format_v5_hud_channel_names,
    get_theme_preset,
    normalize_discord_channel_name,
)
from backend.services.intel_feeds import (
    DISCORD_DATA_DIR,
    VALID_FEED_CATEGORIES,
    VALID_LANG_MODES,
    add_custom_rss_feed,
    build_omni_briefing_payload,
    check_google_external_feeds_delta_sync,
    check_local_antigravity_delta_sync,
    fetch_ai_cortex_intel,
    fetch_cyber_cve_intel,
    fetch_free_loot_intel,
    fetch_google_gemini_intel,
    fetch_tech_radar_intel,
    fetch_world_pulse_intel,
    get_cached_hud_sensors_sync,
    lang_button_label,
    list_feed_sources,
    normalize_lang,
    remove_feed_source,
    strip_emojis,
    tr,
    tr_block,
)
from backend.services.maintenance import (
    compact_stopped_mumu_vdis,
    deep_clean_execute,
    deep_clean_preview,
    get_auto_clean_status,
    get_vm_disk_status,
    ram_boost,
    trim_vm_caches,
    update_auto_clean_config,
)
from backend.services.mumu_monitor import (
    check_mumu_health,
    get_adb_port_for_instance,
    get_instance_place_id,
    recover_roblox_instance,
)
from backend.services.telemetry import (
    get_chart_history,
    get_session_summary,
    get_system_metrics,
    get_top_processes,
)
from backend.services.tunnel import get_tunnel_status

# --- Constants & Permissions ---
_CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
STATION_STATE_PATH = DISCORD_DATA_DIR / "station.json"
COMMANDS_REGISTRY_PATH = DISCORD_DATA_DIR / "commands.json"
NOTES_PATH = DISCORD_DATA_DIR / "notes.json"
USER_AGENT = "Genesis-Gamer-Hub/5.5"

HUD_CHANNEL_PREFIXES = HUD_V5_PREFIXES
EPHEMERAL_FLAG = 64

PERMISSION_ADD_REACTIONS = 1 << 6
PERMISSION_VIEW_CHANNEL = 1 << 10
PERMISSION_SEND_MESSAGES = 1 << 11
PERMISSION_MANAGE_MESSAGES = 1 << 13
PERMISSION_EMBED_LINKS = 1 << 14
PERMISSION_ATTACH_FILES = 1 << 15
PERMISSION_READ_MESSAGE_HISTORY = 1 << 16
PERMISSION_CONNECT = 1 << 20
PERMISSION_USE_APPLICATION_COMMANDS = 1 << 31
PERMISSION_CREATE_PUBLIC_THREADS = 1 << 35
PERMISSION_CREATE_PRIVATE_THREADS = 1 << 36
PERMISSION_SEND_MESSAGES_IN_THREADS = 1 << 38

POPUP_TTL_SECONDS = 120.0

SLASH_COMMANDS: list[dict] = [
    {
        "_group_en": "PC & System",
        "_group_th": "ควบคุมพีซีและระบบ",
        "_desc_th": "ดูสถานะ CPU, RAM, GPU, Disk, Ping และ Tunnel สด",
        "name": "status",
        "description": "Live PC telemetry (CPU, RAM, GPU, Disk, Ping, Tunnel)",
        "type": 1,
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "ดูข้อมูลสด SPTS จาก MuMu ADB (สเตตัส เรท เควสต์ ETA)",
        "name": "spts",
        "description": "Live SPTS telemetry board from MuMu ADB",
        "type": 1,
        "options": [
            {
                "name": "instance",
                "description": "MuMu instance index (1-10)",
                "type": 4,
                "required": False,
                "min_value": 1,
                "max_value": 10,
            }
        ],
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "ดูสถานะร้านและล็อกคราฟต์สด Warnetopia จาก MuMu ADB",
        "name": "warnetopia",
        "description": "Live Warnetopia shop and crafting board from MuMu ADB",
        "type": 1,
        "options": [
            {
                "name": "instance",
                "description": "MuMu instance index (1-10)",
                "type": 4,
                "required": False,
                "min_value": 1,
                "max_value": 10,
            }
        ],
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "เช็กเวลา รีเซ็ต 24 ชม. หรือวางคีย์ Delta Key ผ่าน ADB",
        "name": "key",
        "description": "Check status, reset 24h timer, or inject Delta key via ADB",
        "type": 1,
        "options": [
            {
                "name": "action",
                "description": "Delta key action",
                "type": 3,
                "required": False,
                "choices": [
                    {"name": "Status", "value": "status"},
                    {"name": "Reset 24h Timer", "value": "reset"},
                    {"name": "Set Remaining Hours", "value": "set_hours"},
                    {"name": "Inject Key (ADB)", "value": "inject"},
                ],
            },
            {
                "name": "key_text",
                "description": "Delta key string (only used with action:inject, never echoed)",
                "type": 3,
                "required": False,
            },
            {
                "name": "hours",
                "description": "Remaining hours for action:set_hours (0.1 to 168)",
                "type": 10,
                "required": False,
                "min_value": 0.1,
                "max_value": 168.0,
            },
        ],
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "ดูสถานะจอ MuMu บัญชี เกมที่รัน และปุ่มกู้คืนรายจอ",
        "name": "mumu",
        "description": "Inspect MuMu fleet, Roblox presence, and recovery controls",
        "type": 1,
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "สร้างรายงาน Daily Boss Report (PNG 900x520) พร้อม Nightly Log Triage",
        "name": "boss-report",
        "description": "Render 900x520 Daily Boss Report PNG with Nightly Log Triage",
        "type": 1,
    },
    {
        "_group_en": "Roblox & MuMu",
        "_group_th": "Roblox และ MuMu",
        "_desc_th": "สรุปความเปลี่ยนแปลงของเกม SPTS จากไฟล์ UpdateDiff / Dump ล่าสุด",
        "name": "spts-diff",
        "description": "Show SPTS Game Update Auto-Diff Digest from latest dumps",
        "type": 1,
    },
    {
        "_group_en": "PC & System",
        "_group_th": "ควบคุมพีซีและระบบ",
        "_desc_th": "สั่ง RAM Boost ล้าง Standby List ทันที",
        "name": "boost",
        "description": "Execute RAM Boost (Standby List purge and working set trim)",
        "type": 1,
    },
    {
        "_group_en": "PC & System",
        "_group_th": "ควบคุมพีซีและระบบ",
        "_desc_th": "ล้างขยะระบบ พรีวิวแคช บีบอัด VDI หรือสลับ Auto Clean",
        "name": "clean",
        "description": "Deep Clean, preview targets, compact stopped VDI, or toggle Auto Clean",
        "type": 1,
        "options": [
            {
                "name": "mode",
                "description": "Clean operation mode (default: execute)",
                "type": 3,
                "required": False,
                "choices": [
                    {"name": "Execute Deep Clean", "value": "execute"},
                    {"name": "Preview Cleanable Targets", "value": "preview"},
                    {"name": "Compact Stopped VMs (VDI)", "value": "compact_vdi"},
                    {"name": "Enable Auto Deep Clean", "value": "auto_on"},
                    {"name": "Disable Auto Deep Clean", "value": "auto_off"},
                ],
            }
        ],
    },
    {
        "_group_en": "PC & System",
        "_group_th": "ควบคุมพีซีและระบบ",
        "_desc_th": "แคปภาพหน้าจอ MuMu หรือ Desktop เป็น PNG",
        "name": "screenshot",
        "description": "Capture live PNG screenshot from MuMu or Host desktop",
        "type": 1,
        "options": [
            {
                "name": "target",
                "description": "Capture target",
                "type": 3,
                "required": False,
                "choices": [
                    {"name": "MuMu Emulator", "value": "mumu"},
                    {"name": "Host Desktop", "value": "host"},
                ],
            }
        ],
    },
    {
        "_group_en": "PC & System",
        "_group_th": "ควบคุมพีซีและระบบ",
        "_desc_th": "ล้างข้อความแจ้งเตือนค้างทุกห้องในคลิกเดียว",
        "name": "clear-alerts",
        "description": "Sweep lingering alerts across PC, Roblox, Key, and feed channels",
        "type": 1,
    },
    {
        "_group_en": "News & Briefing",
        "_group_th": "ข่าวสารและสรุปประจำวัน",
        "_desc_th": "สรุปครบชุด (สเปกเครื่อง + อากาศ + ตลาด + ข่าว AI/Tech)",
        "name": "briefing",
        "description": "Unified briefing (Hardware + Weather + Markets + AI/Tech)",
        "type": 1,
    },
    {
        "_group_en": "News & Briefing",
        "_group_th": "ข่าวสารและสรุปประจำวัน",
        "_desc_th": "เช็กเกมแจกฟรี 100% บน Epic Games และ PC",
        "name": "loot",
        "description": "Check 100%-off Epic Games and PC giveaways",
        "type": 1,
    },
    {
        "_group_en": "News & Briefing",
        "_group_th": "ข่าวสารและสรุปประจำวัน",
        "_desc_th": "เรดาร์อัปเดต Google AI, Gemini และ Antigravity",
        "name": "google",
        "description": "Google AI, Gemini models, and local Antigravity radar",
        "type": 1,
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "สลับภาษาของบอร์ดและคำสั่ง (dual / th / en)",
        "name": "lang",
        "description": "Switch hub language mode (dual, th, en)",
        "type": 1,
        "options": [
            {
                "name": "mode",
                "description": "Language mode (omit to cycle)",
                "type": 3,
                "required": False,
                "choices": [
                    {"name": "Bilingual (EN + TH)", "value": "dual"},
                    {"name": "Thai Only (TH)", "value": "th"},
                    {"name": "English Only (EN)", "value": "en"},
                ],
            }
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "จดโน้ตด่วนหรือลิงก์ลงห้อง #my-vault",
        "name": "log",
        "description": "Save a quick note or link into #my-vault",
        "type": 1,
        "options": [
            {"name": "text", "description": "Note content to store", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "เรียกใช้คำสั่งลัดส่วนตัวที่บันทึกไว้",
        "name": "run",
        "description": "Execute a saved custom macro",
        "type": 1,
        "options": [
            {"name": "name", "description": "Custom command keyword", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "เพิ่มหรือแก้คำสั่งลัดส่วนตัวใน #command-guide",
        "name": "cmd-add",
        "description": "Add or update a custom macro in #command-guide",
        "type": 1,
        "options": [
            {"name": "name", "description": "Trigger keyword", "type": 3, "required": True},
            {"name": "description", "description": "Short label", "type": 3, "required": True},
            {"name": "response", "description": "Output returned by /run", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ลบคำสั่งลัดส่วนตัวออกจาก #command-guide",
        "name": "cmd-remove",
        "description": "Remove a custom macro from #command-guide",
        "type": 1,
        "options": [
            {"name": "name", "description": "Trigger keyword to delete", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "เพิ่มแหล่งข่าว RSS/Atom ใหม่เข้าหมวดข่าว",
        "name": "feed-add",
        "description": "Subscribe a new RSS/Atom news feed",
        "type": 1,
        "options": [
            {
                "name": "category",
                "description": "Target feed category",
                "type": 3,
                "required": True,
                "choices": [
                    {"name": "Google & Gemini", "value": "google"},
                    {"name": "AI", "value": "ai"},
                    {"name": "Tech", "value": "tech"},
                    {"name": "World", "value": "world"},
                    {"name": "Free Games", "value": "loot"},
                ],
            },
            {"name": "name", "description": "Display title", "type": 3, "required": True},
            {"name": "url", "description": "RSS or Atom URL", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ลบแหล่งข่าวออกจากหมวดข่าว",
        "name": "feed-remove",
        "description": "Remove a feed source from a category",
        "type": 1,
        "options": [
            {
                "name": "category",
                "description": "Target feed category",
                "type": 3,
                "required": True,
                "choices": [
                    {"name": "Google & Gemini", "value": "google"},
                    {"name": "AI", "value": "ai"},
                    {"name": "Tech", "value": "tech"},
                    {"name": "World", "value": "world"},
                    {"name": "Free Games", "value": "loot"},
                ],
            },
            {"name": "name", "description": "Exact source name", "type": 3, "required": True},
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ตั้งเวลาโหมดเงียบ (Quiet Hours) เปิด-ปิด และช่วงชั่วโมง",
        "name": "quiet-hours",
        "description": "Configure Quiet Hours schedule (enabled, start 0-23, end 0-23)",
        "type": 1,
        "options": [
            {
                "name": "enabled",
                "description": "Enable or disable Quiet Hours",
                "type": 5,
                "required": False,
            },
            {
                "name": "start",
                "description": "Start hour (0-23)",
                "type": 4,
                "required": False,
                "min_value": 0,
                "max_value": 23,
            },
            {
                "name": "end",
                "description": "End hour (0-23)",
                "type": 4,
                "required": False,
                "min_value": 0,
                "max_value": 23,
            },
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "เลือกรูปแบบช่องเสียง LIVE STATUS (Voice HUD Preset)",
        "name": "hud-preset",
        "description": "Select the 4-slot Voice HUD layout preset",
        "type": 1,
        "options": [
            {
                "name": "preset",
                "description": "Voice HUD layout preset",
                "type": 3,
                "required": True,
                "choices": [
                    {"name": "Default (PC / MuMu / SPTS / Key)", "value": "default"},
                    {"name": "Grinder (SPTS / Rank / Key / PC)", "value": "grinder"},
                    {"name": "Host Ops (PC / Ping / MuMu / Key)", "value": "host_ops"},
                    {"name": "Minimal (PC / SPTS / Key / Status)", "value": "minimal"},
                ],
            }
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ซิงค์โครงสร้างเซิร์ฟเวอร์ v5.5 พร้อมเลือกธีมได้",
        "name": "setup-server",
        "description": "Run or re-sync the Genesis Hub v5.5 server layout with optional theme",
        "type": 1,
        "options": [
            {
                "name": "theme",
                "description": "Server preset theme",
                "type": 3,
                "required": False,
                "choices": [
                    {"name": "Casual Gamer Hub", "value": "casual_gamer"},
                    {"name": "Esports Clan HQ", "value": "esports_clan"},
                    {"name": "Dev Studio Ops", "value": "dev_studio"},
                    {"name": "Community Hangout", "value": "community"},
                ],
            }
        ],
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ตรวจสุขภาพเซิร์ฟเวอร์ บอร์ด สิทธิ์บอท และลิงก์ ADB",
        "name": "server-doctor",
        "description": "Audit server health, channels, boards, ADB link, and offer auto-repair",
        "type": 1,
    },
    {
        "_group_en": "Hub & Customization",
        "_group_th": "ตั้งค่าฮับและคำสั่งส่วนตัว",
        "_desc_th": "ส่งออกไฟล์พิมพ์เขียวโครงสร้างเซิร์ฟเวอร์ (.md)",
        "name": "server-blueprint",
        "description": "Export a Markdown portfolio blueprint of the Genesis Gamer Hub architecture",
        "type": 1,
    },
]

_STATE_LOCK = threading.RLock()


def get_discord_api_commands() -> list[dict]:
    return [{k: v for k, v in cmd.items() if not k.startswith("_")} for cmd in SLASH_COMMANDS]


def compute_slash_commands_hash() -> str:
    serialized = json.dumps(get_discord_api_commands(), sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(serialized.encode("utf-8")).hexdigest()


async def sync_slash_commands_if_changed(
    bot_token: str,
    app_id: str,
    guild_id: str,
) -> bool:
    token = str(bot_token or "").strip()
    aid = str(app_id or "").strip()
    gid = str(guild_id or "").strip()
    if not token or not aid or not gid:
        return False

    state = load_station_state()
    current_hash = compute_slash_commands_hash()
    if state.get("commands_hash") == current_hash:
        return False

    api_commands = get_discord_api_commands()
    st, _, _ = await _discord_api(
        "PUT",
        f"/applications/{aid}/guilds/{gid}/commands",
        token,
        payload=api_commands,
    )
    if st not in (200, 201):
        return False

    latest_state = load_station_state()
    latest_state["commands_hash"] = current_hash
    save_station_state(latest_state)
    try:
        await refresh_command_guide(token)
    except Exception:
        pass
    return True


# --- Folder Encapsulation, State & Storage ---
def _migrate_legacy_files() -> None:
    DISCORD_DATA_DIR.mkdir(parents=True, exist_ok=True)
    legacy_pairs = [
        (DATA_DIR / "discord_station.json", STATION_STATE_PATH),
        (DATA_DIR / "notes.json", NOTES_PATH),
    ]
    for src, dst in legacy_pairs:
        if src.exists():
            try:
                if not dst.exists():
                    os.replace(src, dst)
                else:
                    src.unlink(missing_ok=True)
            except Exception:
                pass


def _utc_iso_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def load_station_state() -> dict:
    with _STATE_LOCK:
        _migrate_legacy_files()
        if STATION_STATE_PATH.exists():
            try:
                data = json.loads(STATION_STATE_PATH.read_text(encoding="utf-8-sig"))
                if isinstance(data, dict):
                    return data
            except Exception:
                pass
        return {}


def save_station_state(state: dict) -> None:
    with _STATE_LOCK:
        DISCORD_DATA_DIR.mkdir(parents=True, exist_ok=True)
        tmp_path = STATION_STATE_PATH.with_suffix(".json.tmp")
        tmp_path.write_text(json.dumps(state, indent=2, ensure_ascii=False), encoding="utf-8", newline="\n")
        os.replace(tmp_path, STATION_STATE_PATH)


def get_current_lang() -> str:
    state = load_station_state()
    return normalize_lang(state.get("lang", "dual"))


def set_station_lang(lang: str) -> str:
    mode = normalize_lang(lang)
    with _STATE_LOCK:
        state = load_station_state()
        state["lang"] = mode
        save_station_state(state)
    return mode


def cycle_station_lang() -> str:
    current = get_current_lang()
    idx = VALID_LANG_MODES.index(current) if current in VALID_LANG_MODES else 0
    next_mode = VALID_LANG_MODES[(idx + 1) % len(VALID_LANG_MODES)]
    return set_station_lang(next_mode)


def load_custom_commands() -> list[dict]:
    with _STATE_LOCK:
        DISCORD_DATA_DIR.mkdir(parents=True, exist_ok=True)
        if COMMANDS_REGISTRY_PATH.exists():
            try:
                data = json.loads(COMMANDS_REGISTRY_PATH.read_text(encoding="utf-8-sig"))
                if isinstance(data, list):
                    return [x for x in data if isinstance(x, dict)]
            except Exception:
                pass
        return []


def save_custom_commands(cmds: list[dict]) -> None:
    with _STATE_LOCK:
        DISCORD_DATA_DIR.mkdir(parents=True, exist_ok=True)
        tmp_path = COMMANDS_REGISTRY_PATH.with_suffix(".json.tmp")
        tmp_path.write_text(json.dumps(cmds, indent=2, ensure_ascii=False), encoding="utf-8", newline="\n")
        os.replace(tmp_path, COMMANDS_REGISTRY_PATH)


def upsert_custom_command(name: str, description: str, response: str) -> dict:
    clean_name = re.sub(r"[^a-z0-9_-]", "-", strip_emojis(name).lower()).strip("-")[:32]
    if not clean_name:
        raise ValueError("Command trigger name must contain alphanumeric characters")
    clean_desc = strip_emojis(description)[:120] or "Custom command"
    clean_resp = strip_emojis(response)[:1500]
    if not clean_resp:
        raise ValueError("Command response cannot be empty")

    with _STATE_LOCK:
        cmds = load_custom_commands()
        entry = {
            "name": clean_name,
            "description": clean_desc,
            "response": clean_resp,
            "updated_utc": _utc_iso_now(),
        }
        for idx, item in enumerate(cmds):
            if str(item.get("name", "")).lower() == clean_name:
                cmds[idx] = entry
                save_custom_commands(cmds)
                return {"action": "updated", "command": entry}
        cmds.append(entry)
        save_custom_commands(cmds)
        return {"action": "added", "command": entry}


def delete_custom_command(name: str) -> bool:
    clean_name = re.sub(r"[^a-z0-9_-]", "-", strip_emojis(name).lower()).strip("-")
    with _STATE_LOCK:
        cmds = load_custom_commands()
        kept = [c for c in cmds if str(c.get("name", "")).lower() != clean_name]
        if len(kept) == len(cmds):
            return False
        save_custom_commands(kept)
        return True


def append_quick_note(text: str, author: str = "owner") -> dict:
    clean_text = strip_emojis(text)
    entry = {
        "id": uuid.uuid4().hex[:8],
        "text": clean_text,
        "author": strip_emojis(author) or "owner",
        "timestamp_utc": _utc_iso_now(),
    }
    with _STATE_LOCK:
        _migrate_legacy_files()
        notes: list[dict] = []
        if NOTES_PATH.exists():
            try:
                loaded = json.loads(NOTES_PATH.read_text(encoding="utf-8-sig"))
                if isinstance(loaded, list):
                    notes = loaded
            except Exception:
                notes = []
        notes.insert(0, entry)
        notes = notes[:200]
        tmp_path = NOTES_PATH.with_suffix(".json.tmp")
        tmp_path.write_text(json.dumps(notes, indent=2, ensure_ascii=False), encoding="utf-8", newline="\n")
        os.replace(tmp_path, NOTES_PATH)
    return entry


# --- Discord REST & Multipart Helpers ---
def _guess_attachment_mime(filename: str) -> str:
    lower = str(filename or "").lower()
    if lower.endswith(".md"):
        return "text/markdown; charset=utf-8"
    if lower.endswith(".txt") or lower.endswith(".log"):
        return "text/plain; charset=utf-8"
    if lower.endswith(".json"):
        return "application/json; charset=utf-8"
    return "image/png"


def encode_multipart_form_data(
    payload_json: dict,
    files: list[tuple],
) -> tuple[bytes, str]:
    boundary = f"----GenesisBoundary{uuid.uuid4().hex}"
    chunks: list[bytes] = []

    chunks.append(f"--{boundary}\r\n".encode("utf-8"))
    chunks.append(b'Content-Disposition: form-data; name="payload_json"\r\n')
    chunks.append(b"Content-Type: application/json\r\n\r\n")
    chunks.append(json.dumps(payload_json, ensure_ascii=False).encode("utf-8"))
    chunks.append(b"\r\n")

    for idx, file_item in enumerate(files):
        if len(file_item) >= 4:
            _field_name, filename, content, mime_type = file_item[0], file_item[1], file_item[2], file_item[3]
        else:
            _field_name, filename, content = file_item[0], file_item[1], file_item[2]
            mime_type = _guess_attachment_mime(str(filename))
        chunks.append(f"--{boundary}\r\n".encode("utf-8"))
        chunks.append(
            f'Content-Disposition: form-data; name="files[{idx}]"; filename="{filename}"\r\n'.encode("utf-8")
        )
        chunks.append(f"Content-Type: {mime_type}\r\n\r\n".encode("utf-8"))
        chunks.append(content)
        chunks.append(b"\r\n")

    chunks.append(f"--{boundary}--\r\n".encode("utf-8"))
    return b"".join(chunks), f"multipart/form-data; boundary={boundary}"


def _discord_http_request(
    method: str,
    path: str,
    bot_token: str | None = None,
    payload: dict | list | None = None,
    raw_body: bytes | None = None,
    content_type: str | None = None,
) -> tuple[int, dict[str, str], str]:
    url = path if path.startswith("http") else f"{DISCORD_API_BASE}{path}"
    headers = {"User-Agent": USER_AGENT}
    if bot_token:
        headers["Authorization"] = f"Bot {bot_token}"

    data: bytes | None = raw_body
    if data is not None:
        if content_type:
            headers["Content-Type"] = content_type
    elif payload is not None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            body = resp.read().decode("utf-8", errors="ignore")
            return resp.status, resp_headers, body
    except urllib.error.HTTPError as exc:
        resp_headers = {k.lower(): v for k, v in exc.headers.items()} if exc.headers else {}
        body = exc.read().decode("utf-8", errors="ignore") if exc.fp else ""
        return exc.code, resp_headers, body
    except Exception as exc:
        return 0, {}, str(exc)


async def _discord_api(
    method: str,
    path: str,
    bot_token: str | None = None,
    payload: dict | list | None = None,
    raw_body: bytes | None = None,
    content_type: str | None = None,
    retries: int = 3,
) -> tuple[int, dict | list | None, str]:
    for attempt in range(retries):
        status, headers, body = await asyncio.to_thread(
            _discord_http_request,
            method,
            path,
            bot_token,
            payload,
            raw_body,
            content_type,
        )
        if status in (0, 429, 502, 503, 504) and attempt < retries - 1:
            wait_sec = 1.5
            retry_hdr = headers.get("retry-after") or headers.get("x-ratelimit-reset-after")
            if retry_hdr:
                try:
                    wait_sec = max(0.2, min(15.0, float(retry_hdr)))
                except ValueError:
                    pass
            await asyncio.sleep(wait_sec)
            continue
        parsed: dict | list | None = None
        if body:
            try:
                parsed = json.loads(body)
            except json.JSONDecodeError:
                parsed = None
        return status, parsed, body
    return 0, None, "Max retries exceeded"


# --- Telemetry & Screenshot Wrappers ---
def _format_uptime(seconds: int) -> str:
    days, rem = divmod(max(0, int(seconds)), 86400)
    hours, rem = divmod(rem, 3600)
    minutes, _ = divmod(rem, 60)
    if days > 0:
        return f"{days}d {hours}h {minutes}m"
    if hours > 0:
        return f"{hours}h {minutes}m"
    return f"{minutes}m"


def _get_selected_spts_instance(state: dict | None = None) -> int | None:
    st = state if isinstance(state, dict) else load_station_state()
    raw = st.get("selected_spts_instance")
    if raw is None or isinstance(raw, bool):
        return None
    try:
        val = int(raw)
        return val if 1 <= val <= 10 else None
    except (TypeError, ValueError):
        return None


def format_hud_channel_names(
    metrics: dict | None = None,
    mumu_health: dict | None = None,
    spts_snap: dict | None = None,
    key_snap: dict | None = None,
    hud_preset: str = "default",
) -> list[str]:
    m = metrics if metrics is not None else get_system_metrics()
    mh = mumu_health if mumu_health is not None else check_mumu_health()
    sp = spts_snap if spts_snap is not None else get_live_spts_snapshot()
    ks = key_snap if key_snap is not None else sp.get("delta_key") if isinstance(sp, dict) else get_live_delta_key_snapshot()
    return format_v5_hud_channel_names(m, mh, sp, ks, hud_preset=hud_preset)


def capture_mumu_screenshot_png(instance_idx: int | None = None) -> tuple[bytes | None, str]:
    return capture_roblox_screenshot_png(instance_idx=instance_idx)


def capture_host_screenshot_png() -> tuple[bytes | None, str]:
    tmp_path = Path(tempfile.gettempdir()) / f"genesis_cap_{uuid.uuid4().hex[:8]}.png"
    ps_script = (
        "Add-Type -AssemblyName System.Windows.Forms,System.Drawing; "
        "$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds; "
        "$bmp = New-Object System.Drawing.Bitmap($b.Width, $b.Height); "
        "$g = [System.Drawing.Graphics]::FromImage($bmp); "
        "$g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); "
        f"$bmp.Save('{str(tmp_path)}', [System.Drawing.Imaging.ImageFormat]::Png); "
        "$g.Dispose(); $bmp.Dispose()"
    )
    try:
        proc = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", ps_script],
            capture_output=True,
            text=True,
            timeout=10,
            creationflags=_CREATE_NO_WINDOW,
        )
        if proc.returncode == 0 and tmp_path.exists():
            data = tmp_path.read_bytes()
            if data.startswith(b"\x89PNG"):
                return data, f"Host Desktop ({socket.gethostname()})"
        err_text = (proc.stderr or proc.stdout or "Desktop capture unavailable in current session").strip()
        return None, f"Host capture failed: {err_text[:180]}"
    except Exception as exc:
        return None, f"Host capture error: {exc}"
    finally:
        try:
            tmp_path.unlink(missing_ok=True)
        except Exception:
            pass


# --- Payload Builders (Delegating to discord_templates) ---
def build_deck_payload(lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    state = load_station_state()
    weather, markets = get_cached_hud_sensors_sync(max_age_sec=300.0)
    return build_pc_console_payload(
        metrics=get_system_metrics(),
        mumu_health=check_mumu_health(),
        tunnel=get_tunnel_status(),
        summary=get_session_summary(),
        auto_clean=get_auto_clean_status(),
        weather=weather,
        markets=markets,
        lang=mode,
        theme=state.get("theme"),
        quiet_hours_enabled=bool(state.get("quiet_hours_enabled", False)),
        quiet_hours_start=int(state.get("quiet_hours_start", 23)),
        quiet_hours_end=int(state.get("quiet_hours_end", 7)),
    )


def build_command_wall_payload(lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    return build_command_guide_payload(
        slash_commands=SLASH_COMMANDS,
        custom_cmds=load_custom_commands(),
        feeds=list_feed_sources(),
        lang=mode,
    )


def build_status_payload(lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    metrics = get_system_metrics()
    mumu = check_mumu_health()
    tunnel = get_tunnel_status()
    summary = get_session_summary()

    cpu = metrics.get("cpu", {})
    ram = metrics.get("ram", {})
    gpu = metrics.get("gpu", {})
    net = metrics.get("network", {})
    c_drive = metrics.get("storage", {}).get("c_drive", {})

    gpu_text = tr(mode, "Unavailable", "ไม่พบข้อมูลการ์ดจอ")
    if gpu.get("available"):
        gpu_text = (
            f"{gpu.get('name', 'GPU')}\n"
            f"Load: `{gpu.get('utilization_percent', gpu.get('load_percent', 0))}%` | "
            f"Temp: `{gpu.get('temperature_c', 0)}C` | "
            f"VRAM: `{gpu.get('memory_used_mb', 0)}/{gpu.get('memory_total_mb', 0)} MB`"
        )

    tunnel_url = tunnel.get("tunnel_url") or tunnel.get("local_url") or "http://127.0.0.1:7700"
    standby_guard = summary.get("standby_guard", {})

    embed = {
        "title": f"{UI_ICONS['green']} {tr(mode, 'PC LIVE TELEMETRY', 'ข้อมูลสถานะฮาร์ดแวร์และระบบ')}",
        "color": 0x10B981,
        "fields": [
            {
                "name": tr(mode, "CPU & RAM", "ซีพียูและแรม"),
                "value": (
                    f"CPU: `{cpu.get('total_percent', 0):.1f}%` @ `{cpu.get('frequency_ghz', 0):.2f} GHz`\n"
                    f"RAM: `{ram.get('used_gb', 0)} / {ram.get('total_gb', 0)} GB` (`{ram.get('percent', 0)}%`)\n"
                    f"Active: `{ram.get('active_gb', 0)} GB` | Standby: `{ram.get('standby_gb', 0)} GB` | Free: `{ram.get('free_gb', 0)} GB`"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Storage & GPU", "ไดร์ฟ C และการ์ดจอ"),
                "value": (
                    f"Drive C: `{c_drive.get('free_gb', 0)} GB` free / `{c_drive.get('total_gb', 0)} GB` (`{c_drive.get('percent', 0)}%`)\n"
                    f"GPU: {gpu_text}"
                ),
                "inline": True,
            },
            {
                "name": tr(mode, "Network & Watchdog", "เครือข่ายและ Watchdog"),
                "value": (
                    f"Roblox Ping: `{net.get('roblox_ping_ms', 0)} ms`\n"
                    f"MuMu Active: `{mumu.get('count', 0)}` | Recoveries: `{summary.get('net_recoveries', 0)}`\n"
                    f"Standby Purges: `{standby_guard.get('purges', 0)}` (`{standby_guard.get('reclaimed_gb', 0)} GB`)"
                ),
                "inline": True,
            },
            {
                "name": tr(mode, "Uptime & Ingress", "เวลาทำงานและลิงก์ Dashboard"),
                "value": (
                    f"Uptime: `{_format_uptime(summary.get('uptime_seconds', 0))}` | "
                    f"Boosts: `{summary.get('session_boosts', 0)}` session / `{summary.get('total_boosts', 0)}` total\n"
                    f"Tunnel (`{tunnel.get('provider', 'unknown')}` / `{tunnel.get('status', 'unknown')}`): `{tunnel_url}`"
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"{GUILD_HUB_NAME} | Host: {socket.gethostname()} | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:status"},
                {"type": 2, "style": 3, "label": tr(mode, "RAM Boost", "เคลียร์แรม"), "custom_id": "cmd:boost"},
                {"type": 2, "style": 2, "label": tr(mode, "MuMu Fleet", "จอ MuMu"), "custom_id": "cmd:mumu"},
                {"type": 2, "style": 2, "label": tr(mode, "Snap Host", "แคปจอคอม"), "custom_id": "cmd:screenshot_host"},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_processes_payload(lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    procs = get_top_processes(10)
    if not procs:
        snap: list[dict] = []
        for proc in psutil.process_iter(["pid", "name", "memory_info"]):
            try:
                mem = proc.info["memory_info"]
                ram_mb = round((mem.rss if mem else 0) / (1024 ** 2), 1)
                snap.append(
                    {"pid": proc.info["pid"], "name": proc.info["name"] or "Unknown", "ram_mb": ram_mb, "protected": False}
                )
            except Exception:
                continue
        snap.sort(key=lambda x: x["ram_mb"], reverse=True)
        procs = snap[:10]

    lines = [
        f"`{idx:02d}.` **{p.get('name', 'Unknown')}** (PID `{p.get('pid', 0)}`) - `{p.get('ram_mb', 0):.1f} MB`"
        + (" `[PROTECTED]`" if p.get("protected") else "")
        for idx, p in enumerate(procs[:10], 1)
    ]
    embed = {
        "title": f"{UI_ICONS['stats']} {tr(mode, 'TOP 10 MEMORY CONSUMERS', '10 อันดับโปรเซสกินแรมสูงสุด')}",
        "description": "\n".join(lines) if lines else tr(mode, "No process telemetry sampled yet.", "ยังไม่มีข้อมูลโปรเซส"),
        "color": 0x06B6D4,
        "footer": {"text": f"{GUILD_HUB_NAME} | Host: {socket.gethostname()} | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    return {"embeds": [embed]}


def build_mumu_payload(lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    health = check_mumu_health()
    devices = health.get("devices", [])
    vm_disk = {int(v.get("instance", 0)): v for v in health.get("vm_disk", []) if v.get("instance")}

    if not devices:
        embed = {
            "title": f"{UI_ICONS['white']} {tr(mode, 'MuMu Fleet Status', 'สถานะจอ MuMu')}",
            "description": tr(mode, "No MuMu emulator instances are currently running.", "ขณะนี้ไม่มีจอ MuMu ที่เปิดอยู่"),
            "color": 0x64748B,
            "footer": {"text": f"{GUILD_HUB_NAME} | Lang: {mode.upper()}"},
            "timestamp": _utc_iso_now(),
        }
        return {"embeds": [embed]}

    fields: list[dict] = []
    buttons: list[dict] = []
    for dev in devices[:5]:
        idx = int(dev.get("index") or dev.get("instance_index") or 1)
        username = dev.get("username") or "Unlinked"
        game = strip_emojis(dev.get("active_game") or dev.get("target_game") or "Unassigned")
        presence = dev.get("presence_status") or "Unknown"
        disk_info = vm_disk.get(idx)
        disk_line = (
            f"\nVM Disk: `{disk_info.get('used_pct', 0)}%` (`{disk_info.get('used_gb', 0)}/{disk_info.get('total_gb', 0)} GB`)"
            if disk_info
            else ""
        )
        fields.append(
            {
                "name": f"Slot #{idx} (PID {dev.get('pid')})",
                "value": (
                    f"Account: `{username}` (`{presence}`)\n"
                    f"Game: `{game}`\n"
                    f"RAM: `{dev.get('ram_mb', 0):.0f} MB` | CPU: `{dev.get('cpu_percent', 0):.1f}%` | Up: `{dev.get('uptime', '0m')}`\n"
                    f"ADB: `{dev.get('adb_port', 16384)}` | Auto-Rejoin: `{'ON' if dev.get('auto_rejoin', True) else 'OFF'}`"
                    f"{disk_line}"
                ),
                "inline": False,
            }
        )
        buttons.append({"type": 2, "style": 1, "label": f"Recover #{idx}", "custom_id": f"cmd:recover:{idx}"})

    components: list[dict] = []
    if buttons:
        components.append({"type": 1, "components": buttons[:5]})
    components.append(
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu"},
                {"type": 2, "style": 2, "label": tr(mode, "Trim VM Cache", "ลดขนาด VM"), "custom_id": "cmd:trim_vm"},
            ],
        }
    )

    embed = {
        "title": f"{UI_ICONS['phone']} {tr(mode, f'MuMu Fleet ({len(devices)} Online)', f'สถานะจอ MuMu ({len(devices)} จอ)')}",
        "color": 0x3B82F6,
        "fields": fields,
        "footer": {"text": f"{GUILD_HUB_NAME} | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    return {"embeds": [embed], "components": components}


# --- Permissions & Locked Board Helpers ---
def build_readonly_board_overwrites(
    guild_id: str,
    bot_id: str,
    core_role_id: str | None = None,
) -> list[dict]:
    everyone_allow = (
        PERMISSION_VIEW_CHANNEL
        | PERMISSION_READ_MESSAGE_HISTORY
        | PERMISSION_USE_APPLICATION_COMMANDS
    )
    everyone_deny = (
        PERMISSION_SEND_MESSAGES
        | PERMISSION_ADD_REACTIONS
        | PERMISSION_CREATE_PUBLIC_THREADS
        | PERMISSION_CREATE_PRIVATE_THREADS
        | PERMISSION_SEND_MESSAGES_IN_THREADS
    )
    bot_allow = (
        PERMISSION_VIEW_CHANNEL
        | PERMISSION_SEND_MESSAGES
        | PERMISSION_MANAGE_MESSAGES
        | PERMISSION_EMBED_LINKS
        | PERMISSION_ATTACH_FILES
        | PERMISSION_READ_MESSAGE_HISTORY
    )
    overwrites: list[dict] = [
        {"id": str(guild_id), "type": 0, "allow": str(everyone_allow), "deny": str(everyone_deny)},
        {"id": str(bot_id), "type": 1, "allow": str(bot_allow), "deny": "0"},
    ]
    if core_role_id:
        overwrites.append({"id": str(core_role_id), "type": 0, "allow": str(bot_allow), "deny": "0"})
    return overwrites


def get_locked_board_channel_ids(state: dict | None = None) -> set[str]:
    st = state if isinstance(state, dict) else load_station_state()
    ids: set[str] = set()
    for key in (
        "command_deck_channel_id",
        "command_wall_channel_id",
        "central_command_channel_id",
        "reactor_channel_id",
    ):
        val = str(st.get(key, "") or "").strip()
        if val:
            ids.add(val)

    ch_map = st.get("channel_ids", {})
    if isinstance(ch_map, dict):
        for ch_key in (
            "welcome_hub",
            "command_guide",
            "spts_live",
            "spts_milestones",
            "spts_alerts",
            "warnetopia_live",
            "delta_key",
            "roblox_alerts",
            "pc_console",
            "pc_alerts",
            "free_games",
            "google_ai_radar",
            "tech_and_ai",
            "world_pulse",
        ):
            val = str(ch_map.get(ch_key, "") or "").strip()
            if val:
                ids.add(val)

    dash_cid = str(CONFIG.get("alerts", {}).get("discord_channel_id", "") or "").strip()
    if dash_cid:
        ids.add(dash_cid)

    intel_map = st.get("intel_channel_ids", {})
    if isinstance(intel_map, dict):
        for cid in intel_map.values():
            c_str = str(cid or "").strip()
            if c_str:
                ids.add(c_str)
    return ids


def get_pinned_board_msg_id_for_channel(channel_id: str, state: dict | None = None) -> str | None:
    st = state if isinstance(state, dict) else load_station_state()
    cid = str(channel_id or "").strip()
    if not cid:
        return None

    ch_map = st.get("channel_ids", {}) if isinstance(st.get("channel_ids"), dict) else {}
    board_map = st.get("board_message_ids", {}) if isinstance(st.get("board_message_ids"), dict) else {}
    for ch_key, mapped_cid in ch_map.items():
        if str(mapped_cid) == cid and board_map.get(ch_key):
            return str(board_map[ch_key])

    if cid == str(st.get("command_deck_channel_id", "")):
        return str(st.get("deck_message_id", "") or "") or None
    if cid == str(st.get("command_wall_channel_id", "")):
        return str(st.get("command_wall_message_id", "") or "") or None
    if cid == str(st.get("central_command_channel_id", "")):
        return str(st.get("central_command_message_id", "") or "") or None

    intel_chs = st.get("intel_channel_ids", {})
    intel_msgs = st.get("intel_message_ids", {})
    if isinstance(intel_chs, dict) and isinstance(intel_msgs, dict):
        for cat, icid in intel_chs.items():
            if str(icid) == cid:
                return str(intel_msgs.get(cat, "") or "") or None
    return None


def _get_channel_id(state: dict, v5_key: str, legacy_key: str = "") -> str:
    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    val = str(ch_map.get(v5_key, "") or "").strip()
    if val:
        return val
    if legacy_key:
        return str(state.get(legacy_key, "") or "").strip()
    return ""


def _set_board_msg_id(state: dict, board_key: str, msg_id: str) -> None:
    board_map = state.setdefault("board_message_ids", {})
    if isinstance(board_map, dict):
        board_map[board_key] = msg_id
    if board_key == "pc_console":
        state["deck_message_id"] = msg_id
    elif board_key == "command_guide":
        state["command_wall_message_id"] = msg_id


# --- Channel Upsert, Clutter Cleanup & Board Refreshers ---
async def _cleanup_board_channel_clutter(
    bot_token: str,
    channel_id: str,
    keep_msg_id: str,
    active_popup_id: str | None = None,
) -> int:
    st_m, msgs, _ = await _discord_api("GET", f"/channels/{channel_id}/messages?limit=30", bot_token)
    if st_m != 200 or not isinstance(msgs, list):
        return 0
    keep_set = {str(keep_msg_id)}
    if active_popup_id:
        keep_set.add(str(active_popup_id))
    deleted = 0
    for m in msgs:
        if not isinstance(m, dict):
            continue
        mid = str(m.get("id", ""))
        if not mid or mid in keep_set:
            continue
        embeds = m.get("embeds", []) if isinstance(m.get("embeds"), list) else []
        first_title = str(embeds[0].get("title", "")) if embeds and isinstance(embeds[0], dict) else ""
        if first_title.startswith("[GOOGLE RADAR ALERT]"):
            continue
        st_d, _, _ = await _discord_api("DELETE", f"/channels/{channel_id}/messages/{mid}", bot_token)
        if st_d in (200, 204):
            deleted += 1
    return deleted


async def _upsert_board_message(
    bot_token: str,
    channel_id: str,
    existing_msg_id: str | None,
    payload: dict,
    pin: bool = False,
) -> str | None:
    if existing_msg_id:
        st_edit, _, _ = await _discord_api(
            "PATCH",
            f"/channels/{channel_id}/messages/{existing_msg_id}",
            bot_token,
            payload=payload,
        )
        if st_edit != 404:
            return existing_msg_id

    st_post, msg_data, _ = await _discord_api(
        "POST",
        f"/channels/{channel_id}/messages",
        bot_token,
        payload=payload,
    )
    if 200 <= st_post < 300 and isinstance(msg_data, dict):
        msg_id = str(msg_data["id"])
        if pin:
            await _discord_api("PUT", f"/channels/{channel_id}/pins/{msg_id}", bot_token)
            await _cleanup_board_channel_clutter(bot_token, channel_id, msg_id)
        return msg_id
    return existing_msg_id


async def _refresh_named_board(
    board_key: str,
    legacy_ch_key: str,
    legacy_msg_key: str,
    payload_builder: Callable[[str], dict],
    bot_token: str | None = None,
    pin: bool = True,
) -> dict:
    token = (bot_token or str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "")).strip()
    state = load_station_state()
    cid = _get_channel_id(state, board_key, legacy_ch_key)
    if not token or not cid:
        return {"ok": False, "error": f"Channel '{board_key}' not provisioned"}

    lang = get_current_lang()
    payload = await asyncio.to_thread(payload_builder, lang)
    board_map = state.get("board_message_ids", {}) if isinstance(state.get("board_message_ids"), dict) else {}
    existing_mid = str(board_map.get(board_key) or (state.get(legacy_msg_key) if legacy_msg_key else "") or "") or None
    msg_id = await _upsert_board_message(token, cid, existing_mid, payload, pin=pin)
    if msg_id:
        _set_board_msg_id(state, board_key, msg_id)
        save_station_state(state)
    return {"ok": True, "message_id": msg_id, "channel_id": cid}


async def refresh_welcome_hub(bot_token: str | None = None) -> dict:
    state = load_station_state()
    roles_map = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    theme = state.get("theme")
    return await _refresh_named_board(
        "welcome_hub",
        "",
        "",
        lambda lang: build_welcome_hub_payload(roles_map, ch_map, lang=lang, theme=theme),
        bot_token=bot_token,
    )


async def refresh_pc_console(bot_token: str | None = None) -> dict:
    res = await _refresh_named_board(
        "pc_console",
        "command_deck_channel_id",
        "deck_message_id",
        build_deck_payload,
        bot_token=bot_token,
    )
    res["deck_message_id"] = res.get("message_id")
    return res


refresh_bridge_console = refresh_pc_console


async def refresh_command_guide(bot_token: str | None = None) -> dict:
    res = await _refresh_named_board(
        "command_guide",
        "command_wall_channel_id",
        "command_wall_message_id",
        build_command_wall_payload,
        bot_token=bot_token,
    )
    res["command_wall_message_id"] = res.get("message_id")
    return res


refresh_command_wall = refresh_command_guide


async def refresh_spts_board(
    bot_token: str | None = None,
    snap: dict | None = None,
    mumu_devices: list[dict] | None = None,
    selected_instance: int | None = None,
) -> dict:
    state = load_station_state()
    sel_inst = selected_instance if selected_instance is not None else _get_selected_spts_instance(state)
    resolved_snap = snap if isinstance(snap, dict) else await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
    if mumu_devices is None:
        mh = await asyncio.to_thread(check_mumu_health)
        devices = mh.get("devices", []) if isinstance(mh, dict) else []
    else:
        devices = mumu_devices
    return await _refresh_named_board(
        "spts_live",
        "",
        "",
        lambda lang: build_spts_board_payload(
            resolved_snap, lang=lang, mumu_devices=devices, selected_instance=sel_inst
        ),
        bot_token=bot_token,
    )


async def refresh_warnetopia_board(bot_token: str | None = None, snap: dict | None = None) -> dict:
    resolved_snap = snap if isinstance(snap, dict) else await asyncio.to_thread(get_live_warnetopia_snapshot)
    return await _refresh_named_board(
        "warnetopia_live",
        "",
        "",
        lambda lang: build_warnetopia_board_payload(resolved_snap, lang=lang),
        bot_token=bot_token,
    )


async def refresh_delta_key_hub(bot_token: str | None = None, snap: dict | None = None) -> dict:
    resolved_snap = snap if isinstance(snap, dict) else await asyncio.to_thread(get_live_delta_key_snapshot)
    return await _refresh_named_board(
        "delta_key",
        "",
        "",
        lambda lang: build_delta_key_hub_payload(resolved_snap, lang=lang),
        bot_token=bot_token,
    )


async def refresh_alert_headers(bot_token: str | None = None) -> dict:
    r_spts_milestones = await _refresh_named_board(
        "spts_milestones",
        "",
        "",
        lambda lang: build_spts_milestones_header_payload(lang=lang),
        bot_token=bot_token,
        pin=True,
    )
    r_spts_alerts = await _refresh_named_board(
        "spts_alerts",
        "",
        "",
        lambda lang: build_spts_alerts_header_payload(lang=lang),
        bot_token=bot_token,
        pin=True,
    )
    r_roblox = await _refresh_named_board(
        "roblox_alerts",
        "",
        "",
        lambda lang: build_roblox_alerts_header_payload(lang=lang),
        bot_token=bot_token,
        pin=True,
    )
    r_pc = await _refresh_named_board(
        "pc_alerts",
        "reactor_channel_id",
        "",
        lambda lang: build_pc_alerts_header_payload(lang=lang),
        bot_token=bot_token,
        pin=True,
    )
    return {
        "ok": True,
        "spts_milestones": r_spts_milestones,
        "spts_alerts": r_spts_alerts,
        "roblox_alerts": r_roblox,
        "pc_alerts": r_pc,
    }


async def refresh_vault_header(bot_token: str | None = None) -> dict:
    return await _refresh_named_board(
        "my_vault",
        "dropzone_channel_id",
        "",
        lambda lang: build_vault_header_payload(lang=lang),
        bot_token=bot_token,
        pin=True,
    )


def _build_tech_and_ai_board(tab: str = "ai", lang: str = "dual") -> dict:
    if tab == "cve":
        base = fetch_cyber_cve_intel(limit=6, lang=lang)
    elif tab == "tech":
        base = fetch_tech_radar_intel(limit=4, lang=lang)
    else:
        tab = "ai"
        base = fetch_ai_cortex_intel(limit=4, lang=lang)
    return attach_tech_tab_menu(base, active_tab=tab, lang=lang)


async def sync_intel_channels(bot_token: str | None = None, categories: tuple[str, ...] | None = None) -> dict:
    token = (bot_token or str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "")).strip()
    if not token:
        return {"ok": False, "error": "Missing discord_bot_token"}

    state = load_station_state()
    intel_channels = state.get("intel_channel_ids", {})
    if not isinstance(intel_channels, dict):
        intel_channels = {}
    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    board_msgs = state.get("board_message_ids", {}) if isinstance(state.get("board_message_ids"), dict) else {}
    intel_msgs = state.get("intel_message_ids", {}) if isinstance(state.get("intel_message_ids"), dict) else {}

    lang = get_current_lang()
    active_tab = str(state.get("tech_ai_tab") or "ai")

    feed_specs = {
        "google": ("google_ai_radar", lambda: fetch_google_gemini_intel(limit=3, lang=lang)),
        "ai": ("tech_and_ai", lambda: _build_tech_and_ai_board(tab=active_tab, lang=lang)),
        "world": ("world_pulse", lambda: fetch_world_pulse_intel(limit=5, lang=lang)),
        "loot": ("free_games", lambda: fetch_free_loot_intel(limit=6, lang=lang)),
    }

    target_keys = categories if categories else tuple(feed_specs.keys())
    updated: list[str] = []
    for key in target_keys:
        norm_key = "ai" if key == "tech" else key
        spec = feed_specs.get(norm_key)
        if not spec:
            continue
        v5_ch_key, builder_fn = spec
        cid = str(ch_map.get(v5_ch_key) or intel_channels.get(norm_key) or "").strip()
        if not cid:
            continue
        try:
            payload = await asyncio.to_thread(builder_fn)
            existing_mid = board_msgs.get(v5_ch_key) or intel_msgs.get(norm_key)
            msg_id = await _upsert_board_message(token, cid, existing_mid, payload, pin=True)
            if msg_id:
                intel_msgs[norm_key] = msg_id
                board_msgs[v5_ch_key] = msg_id
                updated.append(norm_key)
        except Exception:
            continue

    state["intel_message_ids"] = intel_msgs
    state["board_message_ids"] = board_msgs
    state["last_intel_sync_utc"] = _utc_iso_now()
    save_station_state(state)
    return {"ok": True, "synced_feeds": updated}


def _schedule_refresh_all_boards(bot_token: str | None = None) -> None:
    asyncio.create_task(refresh_welcome_hub(bot_token))
    asyncio.create_task(refresh_pc_console(bot_token))
    asyncio.create_task(refresh_command_guide(bot_token))
    asyncio.create_task(refresh_spts_board(bot_token))
    asyncio.create_task(refresh_warnetopia_board(bot_token))
    asyncio.create_task(refresh_delta_key_hub(bot_token))
    asyncio.create_task(refresh_alert_headers(bot_token))
    asyncio.create_task(refresh_vault_header(bot_token))
    asyncio.create_task(sync_intel_channels(bot_token))


# --- v5.2 Self-Healing Provisioning & Legacy Migration ---
async def _find_or_create_channel(
    bot_token: str,
    guild_id: str,
    existing_channels: list[dict],
    target_name: str,
    ch_type: int,
    parent_id: str | None = None,
    position: int | None = None,
    permission_overwrites: list[dict] | None = None,
    legacy_names: tuple[str, ...] = (),
    known_id: str | None = None,
    topic: str | None = None,
) -> dict:
    norm_target = normalize_discord_channel_name(target_name, ch_type)
    canonical_name = norm_target if ch_type == 0 else target_name
    match: dict | None = None
    if known_id:
        match = next((c for c in existing_channels if str(c.get("id")) == str(known_id)), None)
    if match is None:
        candidate_names = {
            norm_target.lower(),
            *(normalize_discord_channel_name(n, ch_type).lower() for n in legacy_names),
        }
        match = next(
            (
                c
                for c in existing_channels
                if c.get("type") == ch_type
                and normalize_discord_channel_name(str(c.get("name", "")), ch_type).lower() in candidate_names
            ),
            None,
        )

    if match is not None:
        patch_payload: dict = {}
        existing_norm = normalize_discord_channel_name(str(match.get("name", "")), ch_type)
        if existing_norm != norm_target:
            patch_payload["name"] = canonical_name
        if parent_id is not None and match.get("parent_id") != parent_id:
            patch_payload["parent_id"] = parent_id
        if position is not None and match.get("position") != position:
            patch_payload["position"] = position
        if permission_overwrites is not None:
            patch_payload["permission_overwrites"] = permission_overwrites
        if topic is not None and ch_type == 0 and (match.get("topic") or "") != topic:
            patch_payload["topic"] = topic
        if patch_payload:
            st, updated, _ = await _discord_api(
                "PATCH", f"/channels/{match['id']}", bot_token, payload=patch_payload
            )
            if 200 <= st < 300 and isinstance(updated, dict):
                match.update(updated)
        return match

    create_payload: dict = {"name": canonical_name, "type": ch_type}
    if parent_id is not None:
        create_payload["parent_id"] = parent_id
    if position is not None:
        create_payload["position"] = position
    if permission_overwrites is not None:
        create_payload["permission_overwrites"] = permission_overwrites
    if topic is not None and ch_type == 0:
        create_payload["topic"] = topic

    st, created, body = await _discord_api(
        "POST", f"/guilds/{guild_id}/channels", bot_token, payload=create_payload
    )
    if 200 <= st < 300 and isinstance(created, dict):
        existing_channels.append(created)
        return created
    raise RuntimeError(f"Failed to create channel '{canonical_name}' (HTTP {st}): {sanitize_error_text(body)}")


async def _provision_guild_roles(
    bot_token: str,
    guild_id: str,
    owner_id: str,
    bot_id: str,
) -> dict[str, str]:
    st_r, roles_raw, _ = await _discord_api("GET", f"/guilds/{guild_id}/roles", bot_token)
    roles_list = roles_raw if (st_r == 200 and isinstance(roles_raw, list)) else []
    by_name = {str(r.get("name", "")).lower(): r for r in roles_list if isinstance(r, dict)}
    legacy_role_map = {
        "owner": ("overlord",),
        "core": ("motherboard core",),
        "music": ("audio drone",),
    }
    resolved: dict[str, str] = {}

    for spec in ROLE_DEFINITIONS:
        key = spec["key"]
        r_name = spec["name"]
        existing = by_name.get(r_name.lower())
        if existing is None:
            for old_name in legacy_role_map.get(key, ()):
                existing = by_name.get(old_name)
                if existing is not None:
                    break
        role_id = str(existing["id"]) if existing else None
        payload = {
            "name": r_name,
            "color": spec["color"],
            "hoist": spec["hoist"],
            "mentionable": spec["mentionable"],
        }
        if role_id:
            await _discord_api("PATCH", f"/guilds/{guild_id}/roles/{role_id}", bot_token, payload=payload)
        else:
            st_c, created, _ = await _discord_api("POST", f"/guilds/{guild_id}/roles", bot_token, payload=payload)
            if 200 <= st_c < 300 and isinstance(created, dict) and created.get("id"):
                role_id = str(created["id"])
        if role_id:
            resolved[key] = role_id

    if resolved.get("owner") and owner_id:
        await _discord_api("PUT", f"/guilds/{guild_id}/members/{owner_id}/roles/{resolved['owner']}", bot_token)
    if resolved.get("core") and bot_id:
        await _discord_api("PUT", f"/guilds/{guild_id}/members/{bot_id}/roles/{resolved['core']}", bot_token)
    return resolved


async def provision_guild_station(
    bot_token: str | None = None,
    dashboard_channel_id: str | None = None,
    theme: str | None = None,
) -> dict:
    alerts_cfg = CONFIG.get("alerts", {})
    token = (bot_token or str(alerts_cfg.get("discord_bot_token", "") or "")).strip()
    dash_ch_id = (dashboard_channel_id or str(alerts_cfg.get("discord_channel_id", "") or "")).strip()

    if not token or not dash_ch_id:
        return {"ok": False, "error": "discord_bot_token and discord_channel_id must be configured"}

    st_me, me_data, err_me = await _discord_api("GET", "/users/@me", token)
    if st_me != 200 or not isinstance(me_data, dict):
        return {"ok": False, "error": f"Failed to fetch bot profile (HTTP {st_me}): {sanitize_error_text(err_me, bot_token=token)}"}
    app_id = str(me_data["id"])

    st_ch, ch_data, _ = await _discord_api("GET", f"/channels/{dash_ch_id}", token)
    if st_ch != 200 or not isinstance(ch_data, dict) or not ch_data.get("guild_id"):
        return {"ok": False, "error": f"Failed to resolve guild from channel {dash_ch_id} (HTTP {st_ch})"}
    guild_id = str(ch_data["guild_id"])

    st_g, guild_data, _ = await _discord_api("GET", f"/guilds/{guild_id}", token)
    owner_id = str(guild_data.get("owner_id", "")) if (st_g == 200 and isinstance(guild_data, dict)) else ""

    state = load_station_state()
    preset = get_theme_preset(theme if theme is not None else state.get("theme"))
    cats = preset["categories"]
    theme_key = preset["key"]
    warnings: list[str] = []

    try:
        await _discord_api("PATCH", f"/guilds/{guild_id}", token, payload={"name": preset["guild_name"]})
    except Exception as exc:
        warnings.append(f"guild_rename: {sanitize_error_text(str(exc), bot_token=token)}")
    try:
        await _discord_api("PATCH", f"/guilds/{guild_id}/members/@me", token, payload={"nick": BOT_HUB_NICK})
    except Exception as exc:
        warnings.append(f"bot_nick: {sanitize_error_text(str(exc), bot_token=token)}")

    roles_map: dict[str, str] = dict(state.get("roles", {})) if isinstance(state.get("roles"), dict) else {}
    try:
        roles_map = await _provision_guild_roles(token, guild_id, owner_id, app_id)
    except Exception as exc:
        warnings.append(f"roles: {sanitize_error_text(str(exc), bot_token=token)}")

    # --- Checkpoint 1: Persist Roles & Theme Metadata ---
    state["guild_id"] = guild_id
    state["app_id"] = app_id
    state["roles"] = roles_map
    state["theme"] = theme_key
    if "lang" not in state:
        state["lang"] = "dual"
    save_station_state(state)

    st_list, channels_raw, _ = await _discord_api("GET", f"/guilds/{guild_id}/channels", token)
    if st_list != 200 or not isinstance(channels_raw, list):
        return {"ok": False, "error": f"Failed to list guild channels (HTTP {st_list})", "warnings": warnings}

    channels = list(channels_raw)
    prev_ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    prev_intel = state.get("intel_channel_ids", {}) if isinstance(state.get("intel_channel_ids"), dict) else {}

    async def _safe_ch(label: str, fallback_id: str | None, **kwargs) -> dict | None:
        try:
            return await _find_or_create_channel(token, guild_id, channels, **kwargs)
        except Exception as exc:
            warnings.append(f"{label}: {sanitize_error_text(str(exc), bot_token=token)}")
            if fallback_id:
                existing = next((c for c in channels if str(c.get("id")) == str(fallback_id)), None)
                if existing is not None:
                    return existing
                return {"id": str(fallback_id), "name": kwargs.get("target_name", label)}
            return None

    def _theme_cat_legacy(cat_key: str, extra: tuple[str, ...]) -> tuple[str, ...]:
        other_names = tuple(p["categories"][cat_key] for p in THEME_PRESETS.values())
        return (*other_names, *extra)

    cat_stats = await _safe_ch(
        "cat_stats", None,
        target_name=cats["stats"], ch_type=4, position=0,
        legacy_names=_theme_cat_legacy("stats", ("[00] LIVE STATUS", "[00] TELEMETRY ARRAY", "// GENESIS TELEMETRY HUD", "// [00] ORBITAL TELEMETRY ARRAY")),
    )
    cat_start = await _safe_ch(
        "cat_start", None,
        target_name=cats["start"], ch_type=4, position=1,
        legacy_names=_theme_cat_legacy("start", ("[01] START HERE",)),
    )
    cat_spts = await _safe_ch(
        "cat_spts", None,
        target_name=cats["spts"], ch_type=4, position=2,
        legacy_names=_theme_cat_legacy("spts", ("SPTS COMMAND",)),
    )
    cat_roblox = await _safe_ch(
        "cat_roblox", None,
        target_name=cats["roblox"], ch_type=4, position=3,
        legacy_names=_theme_cat_legacy("roblox", ("[02] ROBLOX ARCADE", "ROBLOX ARCADE")),
    )
    cat_pc = await _safe_ch(
        "cat_pc", None,
        target_name=cats["pc"], ch_type=4, position=4,
        legacy_names=_theme_cat_legacy("pc", ("[03] PC CONTROL", "[01] BRIDGE COMMAND", "// OPERATIONS CORE", "// [01] BRIDGE COMMAND DECK")),
    )
    cat_feeds = await _safe_ch(
        "cat_feeds", None,
        target_name=cats["feeds"], ch_type=4, position=5,
        legacy_names=_theme_cat_legacy("feeds", ("[04] NEWS & DROPS", "[02] INTEL CORTEX", "// [02] OMNISCIENT INTEL CORTEX")),
    )
    cat_chill = await _safe_ch(
        "cat_chill", None,
        target_name=cats["chill"], ch_type=4, position=6,
        legacy_names=_theme_cat_legacy("chill", ("[05] CHILL & VOICE", "[03] CREW QUARTERS", "// PERSONAL LOUNGE", "// [03] CREW QUARTERS")),
    )

    def _pid(cat_obj: dict | None) -> str | None:
        return str(cat_obj["id"]) if (isinstance(cat_obj, dict) and cat_obj.get("id")) else None

    locked_voice_overwrites = [
        {
            "id": guild_id,
            "type": 0,
            "allow": str(PERMISSION_VIEW_CHANNEL),
            "deny": str(PERMISSION_CONNECT),
        }
    ]

    hud_preset = str(state.get("hud_preset", "default") or "default")
    hud_names = await asyncio.to_thread(format_hud_channel_names, hud_preset=hud_preset)
    saved_hud_ids = list(state.get("hud_channel_ids", []))
    channels_by_id = {str(c["id"]): c for c in channels}
    resolved_hud_ids: list[str] = []
    legacy_hud_prefixes = (
        ("PC:", "CORE:", "CPU:"),
        ("MUMU:", "MuMu:", "FLEET:"),
        ("SPTS:", "HULL C:", "C:"),
        ("KEY:", "Key:", "BKK:"),
    )

    for idx in range(4):
        try:
            existing_id = saved_hud_ids[idx] if idx < len(saved_hud_ids) else None
            ch_obj = channels_by_id.get(str(existing_id)) if existing_id else None
            if ch_obj is None:
                prefixes = (HUD_V5_PREFIXES[idx], *legacy_hud_prefixes[idx])
                ch_obj = next(
                    (
                        c for c in channels
                        if c.get("type") == 2 and any(str(c.get("name", "")).startswith(p) for p in prefixes)
                    ),
                    None,
                )
            if ch_obj is None:
                ch_obj = await _find_or_create_channel(
                    token, guild_id, channels, hud_names[idx], 2,
                    parent_id=_pid(cat_stats), position=idx,
                    permission_overwrites=locked_voice_overwrites,
                )
            else:
                patch_hud: dict = {"name": hud_names[idx], "position": idx, "permission_overwrites": locked_voice_overwrites}
                if _pid(cat_stats) is not None:
                    patch_hud["parent_id"] = _pid(cat_stats)
                await _discord_api("PATCH", f"/channels/{ch_obj['id']}", token, payload=patch_hud)
            resolved_hud_ids.append(str(ch_obj["id"]))
        except Exception as exc:
            warnings.append(f"hud_{idx}: {sanitize_error_text(str(exc), bot_token=token)}")

    state["hud_channel_ids"] = resolved_hud_ids
    state["hud_last_names"] = hud_names

    readonly_ow = build_readonly_board_overwrites(guild_id, app_id, roles_map.get("core"))

    channel_specs = [
        ("welcome_hub", _pid(cat_start), 0, readonly_ow, ("welcome-hub",), prev_ch_map.get("welcome_hub"), CHANNEL_TOPICS["welcome-hub"]),
        ("command_guide", _pid(cat_start), 1, readonly_ow, ("command-guide", "command-wall"), prev_ch_map.get("command_guide") or state.get("command_wall_channel_id"), CHANNEL_TOPICS["command-guide"]),
        ("spts_live", _pid(cat_spts), 0, readonly_ow, ("spts-live",), prev_ch_map.get("spts_live"), CHANNEL_TOPICS["spts-live"]),
        ("spts_milestones", _pid(cat_spts), 1, readonly_ow, ("spts-milestones",), prev_ch_map.get("spts_milestones"), CHANNEL_TOPICS["spts-milestones"]),
        ("spts_alerts", _pid(cat_spts), 2, readonly_ow, ("spts-alerts",), prev_ch_map.get("spts_alerts"), CHANNEL_TOPICS["spts-alerts"]),
        ("warnetopia_live", _pid(cat_roblox), 0, readonly_ow, ("warnetopia-live",), prev_ch_map.get("warnetopia_live"), CHANNEL_TOPICS["warnetopia-live"]),
        ("delta_key", _pid(cat_roblox), 1, readonly_ow, ("delta-key-hub",), prev_ch_map.get("delta_key"), CHANNEL_TOPICS["delta-key-hub"]),
        ("roblox_alerts", _pid(cat_roblox), 2, readonly_ow, ("mumu-recovery", "roblox-alerts"), prev_ch_map.get("roblox_alerts"), CHANNEL_TOPICS["mumu-recovery"]),
        ("pc_console", _pid(cat_pc), 0, readonly_ow, ("pc-console", "bridge-command", "command-deck"), prev_ch_map.get("pc_console") or state.get("command_deck_channel_id"), CHANNEL_TOPICS["pc-console"]),
        ("pc_alerts", _pid(cat_pc), 1, readonly_ow, ("pc-alerts", "reactor-telemetry", "dashboard"), prev_ch_map.get("pc_alerts") or dash_ch_id or state.get("reactor_channel_id"), CHANNEL_TOPICS["pc-alerts"]),
        ("free_games", _pid(cat_feeds), 0, readonly_ow, ("free-games", "free-games-loot"), prev_ch_map.get("free_games") or prev_intel.get("loot"), CHANNEL_TOPICS["free-games"]),
        ("google_ai_radar", _pid(cat_feeds), 1, readonly_ow, ("google-ai-radar", "google-gemini-radar"), prev_ch_map.get("google_ai_radar") or prev_intel.get("google"), CHANNEL_TOPICS["google-ai-radar"]),
        ("tech_and_ai", _pid(cat_feeds), 2, readonly_ow, ("tech-and-ai", "ai-singularity-feed"), prev_ch_map.get("tech_and_ai") or prev_intel.get("ai"), CHANNEL_TOPICS["tech-and-ai"]),
        ("world_pulse", _pid(cat_feeds), 3, readonly_ow, ("world-pulse", "world-market-pulse"), prev_ch_map.get("world_pulse") or prev_intel.get("world"), CHANNEL_TOPICS["world-pulse"]),
        ("chill_chat", _pid(cat_chill), 0, None, ("chill-chat", "observation-lounge", "general"), prev_ch_map.get("chill_chat"), CHANNEL_TOPICS["chill-chat"]),
        ("clips_media", _pid(cat_chill), 1, None, ("clips-media", "holodeck-archives", "clips-and-highlights"), prev_ch_map.get("clips_media"), CHANNEL_TOPICS["clips-media"]),
        ("my_vault", _pid(cat_chill), 2, None, ("my-vault", "captain-datacore", "dropzone"), prev_ch_map.get("my_vault") or state.get("dropzone_channel_id"), CHANNEL_TOPICS["my-vault"]),
    ]

    channel_ids: dict[str, str] = {str(k): str(v) for k, v in prev_ch_map.items() if v}
    for key, parent_id, pos, ow, legacy, known_id, topic in channel_specs:
        ch_obj = await _safe_ch(
            key, known_id,
            target_name=CHANNEL_NAMES[key],
            ch_type=0,
            parent_id=parent_id,
            position=pos,
            permission_overwrites=ow,
            legacy_names=legacy,
            known_id=known_id,
            topic=topic,
        )
        if ch_obj and ch_obj.get("id"):
            channel_ids[key] = str(ch_obj["id"])

    for v_key, v_pos, v_legacy in (
        ("voice_lobby", 3, ("Lobby", "Bridge Comms [01]", "lobby")),
        ("voice_squad", 4, ("Squad Gaming", "Tactical Ops [02]", "gaming")),
        ("voice_music", 5, ("Music Lounge",)),
        ("voice_afk", 6, ("AFK",)),
    ):
        await _safe_ch(
            v_key, None,
            target_name=CHANNEL_NAMES[v_key],
            ch_type=2,
            parent_id=_pid(cat_chill),
            position=v_pos,
            legacy_names=v_legacy,
        )

    # --- Retire Redundant Legacy v4 Bot Channels & Empty Categories ---
    obsolete_ids: set[str] = set()
    legacy_central_id = str(state.get("central_command_channel_id", "") or "").strip()
    protected_pc_ids = {channel_ids.get("pc_console", ""), channel_ids.get("pc_alerts", "")}
    if legacy_central_id and legacy_central_id not in protected_pc_ids:
        obsolete_ids.add(legacy_central_id)
    legacy_tech_id = str(prev_intel.get("tech", "") or "").strip()
    if legacy_tech_id and legacy_tech_id != channel_ids.get("tech_and_ai", ""):
        obsolete_ids.add(legacy_tech_id)

    for c in list(channels):
        cid = str(c.get("id", ""))
        cname = str(c.get("name", "")).lower()
        if c.get("type") == 0 and (cid in obsolete_ids or (cname in ("central-command", "tech-cyber-radar") and cid != channel_ids.get("tech_and_ai", ""))):
            try:
                st_del, _, _ = await _discord_api("DELETE", f"/channels/{cid}", token)
                if st_del in (200, 204):
                    channels = [x for x in channels if str(x.get("id")) != cid]
            except Exception as exc:
                warnings.append(f"retire_{cid}: {sanitize_error_text(str(exc), bot_token=token)}")

    keep_cat_ids = {cid for cid in (_pid(cat_stats), _pid(cat_start), _pid(cat_spts), _pid(cat_roblox), _pid(cat_pc), _pid(cat_feeds), _pid(cat_chill)) if cid}
    try:
        _, latest_channels, _ = await _discord_api("GET", f"/guilds/{guild_id}/channels", token)
        if isinstance(latest_channels, list):
            used_parents = {str(c.get("parent_id")) for c in latest_channels if c.get("parent_id")}
            for c in latest_channels:
                if c.get("type") == 4 and str(c["id"]) not in keep_cat_ids and str(c["id"]) not in used_parents:
                    await _discord_api("DELETE", f"/channels/{c['id']}", token)
    except Exception as exc:
        warnings.append(f"prune_cats: {sanitize_error_text(str(exc), bot_token=token)}")

    # --- Checkpoint 2: Persist Topology Version, Theme & Channel Map ---
    state["topology_version"] = TOPOLOGY_VERSION
    state["theme"] = theme_key
    state["channel_ids"] = channel_ids
    state.setdefault("board_message_ids", {})
    if channel_ids.get("pc_console"):
        state["command_deck_channel_id"] = channel_ids["pc_console"]
    if channel_ids.get("command_guide"):
        state["command_wall_channel_id"] = channel_ids["command_guide"]
    if channel_ids.get("pc_alerts"):
        state["reactor_channel_id"] = channel_ids["pc_alerts"]
    if channel_ids.get("my_vault"):
        state["dropzone_channel_id"] = channel_ids["my_vault"]
    state["central_command_channel_id"] = ""
    state["central_command_message_id"] = ""
    state["intel_channel_ids"] = {
        "google": channel_ids.get("google_ai_radar", ""),
        "ai": channel_ids.get("tech_and_ai", ""),
        "world": channel_ids.get("world_pulse", ""),
        "loot": channel_ids.get("free_games", ""),
    }
    save_station_state(state)

    try:
        await asyncio.to_thread(check_local_antigravity_delta_sync, state)
        await asyncio.to_thread(check_google_external_feeds_delta_sync, state)
    except Exception as exc:
        warnings.append(f"google_baseline: {sanitize_error_text(str(exc), bot_token=token)}")

    api_commands = get_discord_api_commands()
    try:
        st_cmd, _, err_cmd = await _discord_api(
            "PUT",
            f"/applications/{app_id}/guilds/{guild_id}/commands",
            token,
            payload=api_commands,
        )
        if st_cmd in (200, 201):
            state["commands_hash"] = compute_slash_commands_hash()
            save_station_state(state)
        else:
            warnings.append(f"commands_sync: HTTP {st_cmd} {sanitize_error_text(err_cmd, bot_token=token)}")
    except Exception as exc:
        warnings.append(f"commands_sync: {sanitize_error_text(str(exc), bot_token=token)}")

    # --- Checkpoint 3: Refresh All Pinned Boards & Feeds ---
    intel_res: dict = {"ok": False, "synced_feeds": []}
    for b_label, b_coro in (
        ("welcome_hub", refresh_welcome_hub(token)),
        ("command_guide", refresh_command_guide(token)),
        ("spts_live", refresh_spts_board(token)),
        ("warnetopia_live", refresh_warnetopia_board(token)),
        ("delta_key", refresh_delta_key_hub(token)),
        ("alert_headers", refresh_alert_headers(token)),
        ("pc_console", refresh_pc_console(token)),
        ("vault_header", refresh_vault_header(token)),
    ):
        try:
            await b_coro
        except Exception as exc:
            warnings.append(f"board_{b_label}: {sanitize_error_text(str(exc), bot_token=token)}")

    try:
        intel_res = await sync_intel_channels(token)
    except Exception as exc:
        warnings.append(f"intel_sync: {sanitize_error_text(str(exc), bot_token=token)}")

    add_event(
        "system",
        f"Genesis Hub v5.5 (topology v{TOPOLOGY_VERSION}, theme={theme_key}) provisioned in guild {guild_id} ({len(api_commands)} commands, {len(warnings)} warnings)",
    )
    return {
        "ok": True,
        "topology_version": TOPOLOGY_VERSION,
        "theme": theme_key,
        "guild_name": preset["guild_name"],
        "guild_id": guild_id,
        "app_id": app_id,
        "lang": state["lang"],
        "roles": roles_map,
        "channel_ids": channel_ids,
        "hud_channel_ids": resolved_hud_ids,
        "commands_registered": [c["name"] for c in api_commands],
        "intel_sync": intel_res,
        "warnings": warnings,
    }


async def build_server_doctor_payload(bot_token: str | None = None, lang: str | None = None) -> dict:
    mode = normalize_lang(lang or get_current_lang())
    token = (bot_token or str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "")).strip()
    state = load_station_state()
    guild_id = str(state.get("guild_id", "") or "").strip()
    app_id = str(state.get("app_id", "") or "").strip()
    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    board_map = state.get("board_message_ids", {}) if isinstance(state.get("board_message_ids"), dict) else {}
    preset = get_theme_preset(state.get("theme"))

    checks: list[tuple[str, bool, int, str]] = []
    fixes: list[str] = []

    bot_ok = False
    if token:
        st_me, me_data, _ = await _discord_api("GET", "/users/@me", token)
        bot_ok = st_me == 200 and isinstance(me_data, dict)
        if bot_ok and not app_id:
            app_id = str(me_data.get("id", ""))
    checks.append(("Bot Profile", bot_ok, 10, "Valid" if bot_ok else "Auth failed / missing token"))
    if not bot_ok:
        fixes.append("Verify `discord_bot_token` in Dashboard config.")

    guild_ok = False
    guild_channels: list[dict] = []
    if token and guild_id:
        st_g, g_data, _ = await _discord_api("GET", f"/guilds/{guild_id}", token)
        guild_ok = st_g == 200 and isinstance(g_data, dict)
        st_ch, ch_raw, _ = await _discord_api("GET", f"/guilds/{guild_id}/channels", token)
        if st_ch == 200 and isinstance(ch_raw, list):
            guild_channels = ch_raw
    checks.append(("Guild Access", guild_ok, 10, guild_id if guild_ok else "Unreachable"))
    if not guild_ok:
        fixes.append("Ensure bot is in the guild with Manage Channels & Roles permissions.")

    expected_cats = len(ALL_CATEGORIES)
    cats_found = sum(1 for c in guild_channels if c.get("type") == 4)
    cats_ok = cats_found >= expected_cats
    checks.append((f"Categories ({expected_cats})", cats_ok, 10, f"{cats_found}/{expected_cats}"))
    if not cats_ok:
        fixes.append("Click **Auto-Repair Now** to restore missing categories.")

    existing_ids = {str(c.get("id", "")) for c in guild_channels}
    expected_text_keys = (
        "welcome_hub", "command_guide", "spts_live", "spts_milestones", "spts_alerts",
        "warnetopia_live", "delta_key", "roblox_alerts", "pc_console", "pc_alerts",
        "free_games", "google_ai_radar", "tech_and_ai", "world_pulse",
        "chill_chat", "clips_media", "my_vault",
    )
    txt_found = sum(
        1 for k in expected_text_keys if str(ch_map.get(k, "") or "") and (not existing_ids or str(ch_map.get(k)) in existing_ids)
    )
    txt_ok = txt_found == len(expected_text_keys)
    checks.append((f"Text Channels ({len(expected_text_keys)})", txt_ok, 20, f"{txt_found}/{len(expected_text_keys)}"))
    if not txt_ok:
        fixes.append("Missing text channel(s); run `/setup-server` to recreate cleanly.")

    hud_ids = state.get("hud_channel_ids", []) if isinstance(state.get("hud_channel_ids"), list) else []
    hud_found = sum(1 for hid in hud_ids if hid and (not existing_ids or str(hid) in existing_ids))
    hud_ok = hud_found >= 4
    checks.append(("Voice HUD (4)", hud_ok, 10, f"{hud_found}/4"))
    if not hud_ok:
        fixes.append("Missing Voice HUD counter channel(s); click **Auto-Repair Now**.")

    expected_boards = (
        "welcome_hub", "command_guide", "spts_live", "warnetopia_live", "delta_key", "pc_console",
    )
    boards_found = sum(1 for k in expected_boards if str(board_map.get(k, "") or ""))
    boards_ok = boards_found == len(expected_boards)
    checks.append(("Pinned Boards (6)", boards_ok, 10, f"{boards_found}/6"))
    if not boards_ok:
        fixes.append("Some pinned board IDs are missing; run **Auto-Repair Now**.")

    cmd_count = 0
    if token and app_id and guild_id:
        st_c, c_raw, _ = await _discord_api("GET", f"/applications/{app_id}/guilds/{guild_id}/commands", token)
        if st_c == 200 and isinstance(c_raw, list):
            cmd_count = len(c_raw)
    cmd_ok = cmd_count >= len(SLASH_COMMANDS)
    checks.append(("Slash Commands", cmd_ok, 10, f"{cmd_count}/{len(SLASH_COMMANDS)}"))
    if not cmd_ok:
        fixes.append("Slash command count is out of sync; run `/setup-server`.")

    spts_snap = await asyncio.to_thread(get_live_spts_snapshot)
    adb_ok = bool(spts_snap.get("online"))
    mumu_cnt = int(check_mumu_health().get("count", 0))
    checks.append(("MuMu ADB Link", adb_ok, 15, f"SPTS Online ({spts_snap.get('active_stat', 'FS')} {spts_snap.get('active_rate_hr', '0')}/h)" if adb_ok else f"Offline ({mumu_cnt} VM)"))
    if not adb_ok:
        fixes.append("Launch MuMu Player & ensure SPTS diagnostic script is exporting `spts_diag.json`.")

    qh_on = bool(state.get("quiet_hours_enabled", False))
    qh_active = is_quiet_hours_active(state)
    checks.append(("Quiet Hours", True, 5, f"{'ON' if qh_on else 'OFF'}" + (" (ACTIVE)" if qh_active else "")))

    score = sum(w for _, ok, w, _ in checks if ok)
    if score >= 90:
        color = 0x10B981
        status_icon = UI_ICONS["green"]
    elif score >= 70:
        color = 0xF59E0B
        status_icon = UI_ICONS["yellow"]
    else:
        color = 0xEF4444
        status_icon = UI_ICONS["red"]

    report_lines = [
        f"{UI_ICONS['green'] if ok else UI_ICONS['red']} **{name}**: `{detail}`"
        for name, ok, _w, detail in checks
    ]
    fix_text = "\n".join(f"- {f}" for f in fixes) if fixes else tr(mode, "All systems nominal. No repairs needed.", "ระบบสมบูรณ์ครบทุกจุด ไม่ต้องซ่อมเพิ่ม")

    embed = {
        "title": f"{status_icon} {tr(mode, f'SERVER DOCTOR - HEALTH SCORE: {score}/100', f'ผลตรวจสุขภาพเซิร์ฟเวอร์: {score}/100')}",
        "description": "\n".join(report_lines)[:3000],
        "color": color,
        "fields": [
            {
                "name": tr(mode, "Actionable Fixes", "ข้อแนะนำการแก้ไข"),
                "value": fix_text[:1020],
                "inline": False,
            },
            {
                "name": tr(mode, "Topology & Theme", "โครงสร้างและธีม"),
                "value": f"Topology: `v{state.get('topology_version', 0)}` (target `v{TOPOLOGY_VERSION}`) | Theme: `{preset['key']}`",
                "inline": False,
            },
        ],
        "footer": {"text": f"{preset['guild_name']} | /server-doctor | v5.4"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": tr(mode, "Auto-Repair Now", "ซ่อมอัตโนมัติ"), "custom_id": "cmd:setup_server", "emoji": {"name": UI_ICONS["wrench"]}},
                {"type": 2, "style": 2, "label": tr(mode, "Re-Run Doctor", "ตรวจซ้ำ"), "custom_id": "cmd:server_doctor", "emoji": {"name": UI_ICONS["refresh"]}},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


# --- Alert Sweepers ---
async def purge_all_station_alerts(limit: int = 200) -> dict:
    state = load_station_state()
    channel_excludes: dict[str, set[str]] = {}
    board_msgs = state.get("board_message_ids", {}) if isinstance(state.get("board_message_ids"), dict) else {}

    def _register_target(cid_raw: object, pinned_mid_raw: object = None) -> None:
        cid = str(cid_raw or "").strip()
        if not cid:
            return
        excludes = channel_excludes.setdefault(cid, set())
        pinned_mid = str(pinned_mid_raw or "").strip()
        if pinned_mid:
            excludes.add(pinned_mid)

    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    for key in (
        "welcome_hub",
        "command_guide",
        "spts_live",
        "spts_milestones",
        "spts_alerts",
        "warnetopia_live",
        "delta_key",
        "roblox_alerts",
        "pc_console",
        "pc_alerts",
        "free_games",
        "google_ai_radar",
        "tech_and_ai",
        "world_pulse",
    ):
        _register_target(ch_map.get(key), board_msgs.get(key))

    _register_target(state.get("reactor_channel_id"))
    _register_target(CONFIG.get("alerts", {}).get("discord_channel_id"))
    _register_target(state.get("command_deck_channel_id"), state.get("deck_message_id"))
    _register_target(state.get("command_wall_channel_id"), state.get("command_wall_message_id"))
    _register_target(state.get("central_command_channel_id"), state.get("central_command_message_id"))

    intel_chs = state.get("intel_channel_ids", {})
    intel_msgs = state.get("intel_message_ids", {})
    if isinstance(intel_chs, dict):
        for cat, icid in intel_chs.items():
            pinned = intel_msgs.get(cat) if isinstance(intel_msgs, dict) else None
            _register_target(icid, pinned)

    total_deleted = 0
    total_scanned = 0
    total_errors = 0
    channels_swept = 0
    per_channel: dict[str, int] = {}

    for cid, excludes in channel_excludes.items():
        res = await purge_discord_channel_messages(
            limit=limit,
            bot_only=False,
            keep_latest=0,
            channel_id=cid,
            exclude_message_ids=excludes,
        )
        deleted = int(res.get("deleted_count", 0) or 0)
        scanned = int(res.get("scanned", 0) or 0)
        errors = int(res.get("errors", 0) or 0)
        total_deleted += deleted
        total_scanned += scanned
        total_errors += errors
        if res.get("ok"):
            channels_swept += 1
        per_channel[cid] = deleted

    if isinstance(state.get("active_popups"), dict) and state["active_popups"]:
        state["active_popups"] = {}
        save_station_state(state)

    return {
        "ok": channels_swept > 0 and (total_errors == 0 or total_deleted > 0),
        "deleted_count": total_deleted,
        "scanned": total_scanned,
        "channels_swept": channels_swept,
        "total_channels": len(channel_excludes),
        "errors": total_errors,
        "per_channel": per_channel,
    }


async def _purge_single_routed_channel(route_key: str, label: str, lang: str, limit: int = 200) -> dict:
    state = load_station_state()
    ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
    board_msgs = state.get("board_message_ids", {}) if isinstance(state.get("board_message_ids"), dict) else {}
    cid = str(ch_map.get(route_key, "") or "").strip()
    excludes = {str(board_msgs[route_key])} if board_msgs.get(route_key) else set()
    if not cid:
        return {"embeds": [{"title": f"{UI_ICONS['warn']} Channel {label} not provisioned", "color": 0xF59E0B, "timestamp": _utc_iso_now()}]}
    res = await purge_discord_channel_messages(
        limit=limit,
        bot_only=False,
        keep_latest=0,
        channel_id=cid,
        exclude_message_ids=excludes,
    )
    ok = bool(res.get("ok"))
    return {
        "embeds": [
            {
                "title": f"{UI_ICONS['green']} {tr(lang, f'{label} Alerts Cleared', f'ล้างแจ้งเตือน {label} แล้ว')}" if ok else f"{UI_ICONS['warn']} {label} Sweep Failed",
                "color": 0x10B981 if ok else 0xEF4444,
                "fields": [
                    {"name": tr(lang, "Deleted", "ลบแล้ว"), "value": f"`{res.get('deleted_count', 0)}`", "inline": True},
                    {"name": tr(lang, "Scanned", "สแกน"), "value": f"`{res.get('scanned', 0)}`", "inline": True},
                ],
                "timestamp": _utc_iso_now(),
            }
        ]
    }


# --- Command Action Dispatcher ---
async def _render_board_for_key(board_key: str, lang: str) -> dict:
    if board_key == "welcome":
        state = load_station_state()
        return await asyncio.to_thread(
            build_welcome_hub_payload,
            state.get("roles", {}),
            state.get("channel_ids", {}),
            lang,
            state.get("theme"),
        )
    if board_key in ("bridge", "deck", "pc_console"):
        return await asyncio.to_thread(build_deck_payload, lang)
    if board_key in ("wall", "command_guide"):
        return await asyncio.to_thread(build_command_wall_payload, lang)
    if board_key == "spts":
        sel_inst = _get_selected_spts_instance()
        mh = await asyncio.to_thread(check_mumu_health)
        devices = mh.get("devices", []) if isinstance(mh, dict) else []
        snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
        return await asyncio.to_thread(build_spts_board_payload, snap, lang, devices, sel_inst)
    if board_key == "warnetopia":
        return await asyncio.to_thread(lambda: build_warnetopia_board_payload(get_live_warnetopia_snapshot(), lang=lang))
    if board_key == "key":
        return await asyncio.to_thread(lambda: build_delta_key_hub_payload(get_live_delta_key_snapshot(), lang=lang))
    if board_key == "status":
        return await asyncio.to_thread(build_status_payload, lang)
    if board_key == "mumu":
        return await asyncio.to_thread(build_mumu_payload, lang)
    if board_key == "processes":
        return await asyncio.to_thread(build_processes_payload, lang)
    if board_key == "google":
        return await asyncio.to_thread(fetch_google_gemini_intel, 3, lang)
    if board_key == "ai":
        return await asyncio.to_thread(_build_tech_and_ai_board, "ai", lang)
    if board_key == "tech":
        return await asyncio.to_thread(_build_tech_and_ai_board, "tech", lang)
    if board_key == "world":
        return await asyncio.to_thread(fetch_world_pulse_intel, 5, lang)
    if board_key == "loot":
        return await asyncio.to_thread(fetch_free_loot_intel, 6, lang)
    if board_key == "briefing":
        return await asyncio.to_thread(
            lambda: build_omni_briefing_payload(
                get_system_metrics(),
                check_mumu_health(),
                get_tunnel_status(),
                get_session_summary(),
                lang=lang,
            )
        )
    return await asyncio.to_thread(build_deck_payload, lang)


def _parse_spts_remote_selection(raw_value: str) -> tuple[str, dict]:
    val = str(raw_value or "").strip()
    if ":" in val:
        action, param = val.split(":", 1)
        if action == "auto_best":
            return action, {"profile": param}
        if action == "set_mode":
            return action, {"mode": param}
        return action, {"value": param}
    return val, {}


def _filter_growth_entries_24h(entries: list[dict], now_ts: float | None = None) -> list[dict]:
    return filter_growth_entries_by_hours(entries, 24, now_ts=now_ts)


async def _deliver_and_verify_delta_key(
    raw_key: str,
    lang: str,
    instance_idx: int | None = None,
) -> tuple[dict, list[tuple] | None]:
    baseline_snap = await asyncio.to_thread(get_live_spts_snapshot, instance_idx)
    baseline_ts = (
        str(baseline_snap.get("updated_at") or "").strip()
        if isinstance(baseline_snap, dict)
        else ""
    )
    res = await asyncio.to_thread(inject_delta_key_adb, raw_key, instance_idx)
    if not res.get("ok"):
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['warn']} Delta Key Injection Failed",
                    "description": str(res.get("detail", "")),
                    "color": 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    asyncio.create_task(refresh_delta_key_hub())
    verify = await verify_delta_key_live(
        instance_idx=instance_idx,
        timeout_sec=30.0,
        baseline_diag_ts=baseline_ts,
    )
    if verify.get("verified"):
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Delta Key VERIFIED LIVE', 'ส่งและยืนยัน Delta Key สดแล้ว (VERIFIED LIVE)')}",
                    "description": (
                        f"{res.get('detail', '')}\n"
                        f"Status: `VERIFIED LIVE` | Diag Heartbeat: `{verify.get('diag_ts') or '-'}` | "
                        f"Elapsed: `{verify.get('elapsed_sec', 0)}s`"
                    ),
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    png_bytes, label = await asyncio.to_thread(capture_mumu_screenshot_png, instance_idx)
    embed: dict = {
        "title": f"{UI_ICONS['warn']} {tr(lang, 'Delta Key Delivered - NEEDS CHECK', 'ส่งคีย์แล้ว - ต้องเช็กจอ (NEEDS CHECK)')}",
        "description": (
            f"{res.get('detail', '')}\n"
            f"Status: `NEEDS CHECK` | Key State: `{verify.get('key_state', 'untracked')}` | "
            f"Waited: `{verify.get('elapsed_sec', 0)}s` (no fresh SPTS heartbeat)"
        ),
        "color": 0xF59E0B,
        "timestamp": _utc_iso_now(),
    }
    if png_bytes:
        fname = f"delta_key_check_{int(time.time())}.png"
        embed["image"] = {"url": f"attachment://{fname}"}
        embed["footer"] = {"text": f"Attached live screenshot: {label}"}
        return {
            "embeds": [embed],
            "attachments": [{"id": 0, "filename": fname}],
        }, [("files[0]", fname, png_bytes, "image/png")]
    return {"embeds": [embed]}, None


async def _build_boss_report_response(
    lang: str,
    date_label: str | None = None,
) -> tuple[dict, list[tuple]]:
    today_str = date_label or datetime.now().strftime("%Y-%m-%d")
    state = load_station_state()
    sel_inst = _get_selected_spts_instance(state)

    raw_entries = await asyncio.to_thread(get_spts_growth_history_adb, sel_inst)
    entries_24h = _filter_growth_entries_24h(raw_entries)
    rejoin_hist = await asyncio.to_thread(get_spts_rejoin_history_adb, sel_inst)
    host_events = await asyncio.to_thread(get_all_events_snapshot)
    snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
    metrics = await asyncio.to_thread(get_system_metrics)
    summary = await asyncio.to_thread(get_session_summary)

    active_stat = snap.get("active_stat") if isinstance(snap, dict) and snap.get("online") else None
    triage_bullets = analyze_nightly_logs(
        raw_entries, rejoin_hist, host_events, active_stat=active_stat
    )

    now_ts = time.time()
    hops_24h = sum(
        1
        for item in rejoin_hist
        if isinstance(item, dict)
        and isinstance(item.get("timestamp", item.get("epoch")), (int, float))
        and (now_ts - 86400.0) <= float(item.get("timestamp", item.get("epoch"))) <= (now_ts + 300.0)
    )

    png_bytes = await asyncio.to_thread(
        render_boss_report_png,
        entries_24h,
        snap,
        metrics,
        summary,
        triage_bullets,
        hops_24h,
        "DAILY BOSS REPORT",
        today_str,
    )
    resolved_stat = resolve_spts_growth_stat(entries_24h, "auto", active_stat)
    fname = f"genesis_boss_report_{today_str}.png"
    triage_text = "\n".join(f"- {b}" for b in triage_bullets[:5]) if triage_bullets else "- No triage anomalies."
    payload = {
        "embeds": [
            {
                "title": f"{UI_ICONS['chart']} {tr(lang, 'Daily Boss Report', 'รายงานประจำวัน Daily Boss Report')} ({today_str} | {resolved_stat.upper()})",
                "description": f"Active Stat: `{resolved_stat.upper()}` | Samples (24h): `{len(entries_24h)}` | Hops (24h): `{hops_24h}`",
                "color": 0xF5B82E,
                "fields": [
                    {
                        "name": f"{UI_ICONS['search']} Nightly Log Triage",
                        "value": triage_text[:1020],
                        "inline": False,
                    }
                ],
                "image": {"url": f"attachment://{fname}"},
                "timestamp": _utc_iso_now(),
            }
        ],
        "attachments": [{"id": 0, "filename": fname}],
    }
    return payload, [("files[0]", fname, png_bytes, "image/png")]


async def _maybe_emit_pvp_session_summary(
    pvp_sessions: dict[str, dict],
    slot_key: str,
    target_slot: int | None,
    lang: str,
    bot_token: str = "",
) -> bool:
    if slot_key not in pvp_sessions:
        return False
    session = pvp_sessions.pop(slot_key, None)
    if not isinstance(session, dict):
        return False
    try:
        after_snap = await asyncio.to_thread(get_live_spts_snapshot, target_slot)
        dur_sec = max(0.0, time.time() - float(session.get("started_at") or time.time()))
        summary_payload = build_pvp_session_summary_payload(
            session.get("before_snap"),
            after_snap,
            profile=str(session.get("profile") or "hero_hunter"),
            duration_sec=dur_sec,
            lang=lang,
        )
        token = str(bot_token or "").strip() or discord_bot_service._get_bot_token()
        state = load_station_state()
        target_cid = _get_channel_id(state, "spts_milestones") or _get_channel_id(state, "roblox_alerts")
        if token and target_cid:
            await _discord_api(
                "POST",
                f"/channels/{target_cid}/messages",
                token,
                payload=summary_payload,
            )
            return True
    except Exception:
        pass
    return False


def _format_spts_remote_ack_payload(r_action: str, res: dict) -> dict:
    ok = bool(res.get("ok"))
    acked = bool(res.get("acked"))
    if ok and acked:
        title_icon, color, status_txt = UI_ICONS["green"], 0x10B981, "ACKED"
    elif acked and not ok:
        title_icon, color, status_txt = UI_ICONS["red"], 0xEF4444, "REJECTED"
    elif ok:
        title_icon, color, status_txt = UI_ICONS["yellow"], 0xF59E0B, "SENT (PENDING ACK)"
    else:
        title_icon, color, status_txt = UI_ICONS["red"], 0xEF4444, "FAILED"
    return {
        "embeds": [
            {
                "title": f"{title_icon} SPTS Remote: {r_action} ({status_txt})",
                "description": (
                    f"ID: `{res.get('id') or 'none'}` | Serial: `{res.get('serial') or 'none'}`\n"
                    f"Detail: {res.get('detail', '')}"
                ),
                "color": color,
                "timestamp": _utc_iso_now(),
            }
        ]
    }


async def _execute_command_action(
    action: str,
    options: dict[str, object] | None = None,
    author_name: str = "owner",
    guild_id: str = "",
    user_id: str = "",
) -> tuple[dict, list[tuple] | None]:
    opts = options or {}
    lang = get_current_lang()

    if action in ("setup-server", "setup_server"):
        req_theme = str(opts.get("theme") or "").strip() or None
        res = await provision_guild_station(theme=req_theme)
        ok = bool(res.get("ok"))
        warns = res.get("warnings") or []
        warn_suffix = f" | Warnings: `{len(warns)}`" if warns else ""
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Genesis Hub v5.5 Synced', 'ซิงค์โครงสร้าง v5.5 เรียบร้อย')}" if ok else f"{UI_ICONS['warn']} Server Setup Failed",
                    "description": (
                        f"Theme: `{res.get('theme', 'casual_gamer')}` | Categories: `{len(ALL_CATEGORIES)}` | Commands: `{len(res.get('commands_registered', []))}` | Topology: `v{res.get('topology_version', TOPOLOGY_VERSION)}`{warn_suffix}"
                        if ok
                        else str(res.get("error", "Unknown error"))
                    ),
                    "color": 0x10B981 if ok else 0xEF4444,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action in ("server-doctor", "server_doctor"):
        doc_payload = await build_server_doctor_payload(lang=lang)
        return doc_payload, None

    if action in ("server-blueprint", "server_blueprint"):
        state = load_station_state()
        md_text = await asyncio.to_thread(build_server_blueprint_markdown, state, SLASH_COMMANDS)
        md_bytes = md_text.encode("utf-8")
        fname = "genesis_gamer_hub_blueprint.md"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['doc']} {tr(lang, 'Server Blueprint Exported', 'ส่งออกพิมพ์เขียวเซิร์ฟเวอร์เรียบร้อย')}",
                    "description": tr_block(
                        lang,
                        "Portfolio architecture spec attached as `genesis_gamer_hub_blueprint.md` (7 sections, themes, 2-way remote matrix, PNG charts, `/server-doctor`, and slash commands).",
                        "แนบไฟล์สเปกสถาปัตยกรรม `genesis_gamer_hub_blueprint.md` เรียบร้อยแล้ว (ครบ 7 หมวด ธีม รีโมต 2 ทาง กราฟ PNG และคำสั่งทั้งหมด)",
                    ),
                    "color": 0x06B6D4,
                    "timestamp": _utc_iso_now(),
                }
            ],
            "attachments": [{"id": 0, "filename": fname}],
        }, [("files[0]", fname, md_bytes, "text/markdown; charset=utf-8")]

    if action == "spts_chart" or action.startswith("spts_chart:"):
        req_stat = str(opts.get("stat") or "auto").strip().lower() or "auto"
        try:
            req_hours = int(opts.get("hours")) if opts.get("hours") is not None else 24  # type: ignore[arg-type]
        except (TypeError, ValueError):
            req_hours = 24
        if action.startswith("spts_chart:"):
            parts = action.split(":")
            if len(parts) >= 2 and parts[1].strip():
                req_stat = parts[1].strip().lower()
            if len(parts) >= 3 and parts[2].strip():
                try:
                    req_hours = int(parts[2].strip())
                except ValueError:
                    req_hours = 24
        if req_hours not in (6, 24, 168):
            req_hours = 24

        sel_inst = int(opts["instance"]) if opts.get("instance") is not None else _get_selected_spts_instance()
        raw_entries = await asyncio.to_thread(get_spts_growth_history_adb, sel_inst)
        entries = filter_growth_entries_by_hours(raw_entries, req_hours)
        snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
        active_stat = snap.get("active_stat") if isinstance(snap, dict) and snap.get("online") else None
        resolved_stat = resolve_spts_growth_stat(entries, req_stat, active_stat)
        win_label = "7D" if req_hours == 168 else f"{req_hours}H"
        png_bytes = await asyncio.to_thread(
            render_spts_growth_chart_png, entries, resolved_stat, f"SPTS GROWTH ({win_label})", active_stat
        )
        fname = f"spts_growth_{resolved_stat}_{req_hours}h_{int(time.time())}.png"
        components = build_spts_chart_components(resolved_stat, req_hours, lang=lang)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['chart']} {tr(lang, f'SPTS {win_label} Growth Chart ({resolved_stat.upper()})', f'กราฟการเติบโต SPTS {win_label} ({resolved_stat.upper()})')}",
                    "description": f"Stat: `{resolved_stat.upper()}` | Window: `{win_label}` | Samples loaded: `{len(entries)}`",
                    "color": 0xF5B82E,
                    "image": {"url": f"attachment://{fname}"},
                    "timestamp": _utc_iso_now(),
                }
            ],
            "attachments": [{"id": 0, "filename": fname}],
            "components": components,
        }, [("files[0]", fname, png_bytes, "image/png")]

    if action == "pc_chart":
        hist = await asyncio.to_thread(get_chart_history)
        ram_s = hist.get("ram", []) if isinstance(hist, dict) else []
        cpu_s = hist.get("cpu", []) if isinstance(hist, dict) else []
        png_bytes = await asyncio.to_thread(render_pc_telemetry_chart_png, ram_s, cpu_s, "PC TELEMETRY (LIVE)")
        fname = f"pc_telemetry_{int(time.time())}.png"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['chart']} {tr(lang, 'PC Live Telemetry Chart', 'กราฟ CPU และ RAM สดของพีซี')}",
                    "description": f"Samples loaded: `{max(len(ram_s), len(cpu_s))}`",
                    "color": 0x38BDF8,
                    "image": {"url": f"attachment://{fname}"},
                    "timestamp": _utc_iso_now(),
                }
            ],
            "attachments": [{"id": 0, "filename": fname}],
        }, [("files[0]", fname, png_bytes, "image/png")]

    if action == "verify_member":
        state = load_station_state()
        roles_map = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
        member_role_id = str(roles_map.get("member", "") or "").strip()
        target_guild = str(guild_id or state.get("guild_id", "") or "").strip()
        bot_token = str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "").strip()
        if not (member_role_id and target_guild and user_id and bot_token):
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['warn']} {tr(lang, 'Verification Unavailable', 'ยังไม่สามารถยืนยันตัวตนได้')}",
                        "description": tr(lang, "Member role or guild context is missing. Run `/setup-server` first.", "ไม่พบยศ Member กรุณารัน `/setup-server` ก่อน"),
                        "color": 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        st, _, err = await _discord_api(
            "PUT",
            f"/guilds/{target_guild}/members/{user_id}/roles/{member_role_id}",
            bot_token,
        )
        ok = st in (200, 204)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['shield']} {tr(lang, 'Member Verified', 'ยืนยันตัวตนสำเร็จ')}" if ok else f"{UI_ICONS['warn']} Verification Failed",
                    "description": (
                        tr(lang, f"Welcome! Role <@&{member_role_id}> has been granted.", f"ยินดีต้อนรับ ระบบมอบยศ <@&{member_role_id}> ให้เรียบร้อยแล้ว")
                        if ok
                        else f"HTTP {st}: {sanitize_error_text(err, bot_token=bot_token)[:140]}"
                    ),
                    "color": 0x10B981 if ok else 0xEF4444,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "open_ticket":
        state = load_station_state()
        ch_map = state.get("channel_ids", {}) if isinstance(state.get("channel_ids"), dict) else {}
        roles_map = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
        parent_cid = str(ch_map.get("chill_chat") or ch_map.get("welcome_hub") or "").strip()
        bot_token = str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "").strip()
        if not (parent_cid and bot_token):
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['warn']} {tr(lang, 'Ticket System Unavailable', 'ระบบตั๋วยังไม่พร้อมใช้งาน')}",
                        "description": tr(lang, "Chat channel not provisioned. Run `/setup-server` first.", "ยังไม่ได้สร้างห้องแชท กรุณารัน `/setup-server`"),
                        "color": 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        safe_user = re.sub(r"[^a-z0-9_-]", "", author_name.lower())[:16] or "member"
        t_name = f"ticket-{safe_user}-{uuid.uuid4().hex[:4]}"
        st_th, th_data, th_err = await _discord_api(
            "POST",
            f"/channels/{parent_cid}/threads",
            bot_token,
            payload={
                "name": t_name,
                "type": 12,
                "auto_archive_duration": 1440,
                "invitable": False,
            },
        )
        if not (200 <= st_th < 300 and isinstance(th_data, dict) and th_data.get("id")):
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['warn']} {tr(lang, 'Failed to Open Ticket', 'เปิดตั๋วไม่สำเร็จ')}",
                        "description": f"HTTP {st_th}: {sanitize_error_text(th_err, bot_token=bot_token)[:160]}",
                        "color": 0xEF4444,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        thread_id = str(th_data["id"])
        owner_rid = str(roles_map.get("owner", "") or "").strip()
        mentions = []
        if user_id:
            mentions.append(f"<@{user_id}>")
        if owner_rid:
            mentions.append(f"<@&{owner_rid}>")
        allowed_mentions: dict = {}
        if user_id:
            allowed_mentions["users"] = [user_id]
        if owner_rid:
            allowed_mentions["roles"] = [owner_rid]
        starter = {
            "content": " ".join(mentions) if mentions else None,
            "embeds": [
                {
                    "title": f"{UI_ICONS['chat']} Private Support Ticket",
                    "description": tr_block(
                        lang,
                        "Describe your issue or request below. Only invited members and staff can view this private thread.",
                        "อธิบายปัญหาหรือคำขอของคุณด้านล่าง เธรดนี้เป็นส่วนตัวสำหรับคุณและแอดมินเท่านั้น",
                    ),
                    "color": 0x06B6D4,
                    "timestamp": _utc_iso_now(),
                }
            ],
        }
        if allowed_mentions:
            starter["allowed_mentions"] = allowed_mentions
        if starter.get("content") is None:
            starter.pop("content", None)
        await _discord_api("POST", f"/channels/{thread_id}/messages", bot_token, payload=starter)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Support Ticket Created', 'เปิดตั๋วช่วยเหลือเรียบร้อย')}",
                    "description": f"Private thread ready: <#{thread_id}>",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action in ("quiet-hours", "quiet_hours"):
        state = load_station_state()
        cur_enabled = bool(state.get("quiet_hours_enabled", False))
        cur_start = int(state.get("quiet_hours_start", 23))
        cur_end = int(state.get("quiet_hours_end", 7))

        new_enabled = cur_enabled if opts.get("enabled") is None else bool(opts.get("enabled"))
        new_start = cur_start
        new_end = cur_end

        if opts.get("start") is not None:
            raw_s = opts.get("start")
            if isinstance(raw_s, bool):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`start` must be an integer hour between 0 and 23.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            try:
                parsed_s = int(raw_s)  # type: ignore[arg-type]
            except (TypeError, ValueError):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`start` must be an integer hour between 0 and 23.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            if not (0 <= parsed_s <= 23):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`start` must be between `0` and `23`.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            new_start = parsed_s

        if opts.get("end") is not None:
            raw_e = opts.get("end")
            if isinstance(raw_e, bool):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`end` must be an integer hour between 0 and 23.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            try:
                parsed_e = int(raw_e)  # type: ignore[arg-type]
            except (TypeError, ValueError):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`end` must be an integer hour between 0 and 23.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            if not (0 <= parsed_e <= 23):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Quiet Hours",
                            "description": "`end` must be between `0` and `23`.",
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            new_end = parsed_e

        state["quiet_hours_enabled"] = new_enabled
        state["quiet_hours_start"] = new_start
        state["quiet_hours_end"] = new_end
        save_station_state(state)
        asyncio.create_task(refresh_pc_console())
        lbl = "ON" if new_enabled else "OFF"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['sleep']} Quiet Hours Updated: {lbl}",
                    "description": (
                        f"Window: `{new_start:02d}:00 - {new_end:02d}:00`\n"
                        "Non-critical role pings are suppressed during Quiet Hours. Critical alerts ALWAYS ping."
                    ),
                    "color": 0x8B5CF6 if new_enabled else 0x64748B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action in ("hud-preset", "hud_preset"):
        chosen_preset = str(opts.get("preset") or "").strip().lower()
        if chosen_preset not in HUD_PRESETS:
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['warn']} Invalid HUD Preset",
                        "description": f"Valid presets: {', '.join(f'`{p}`' for p in HUD_PRESETS)}.",
                        "color": 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        state = load_station_state()
        state["hud_preset"] = chosen_preset
        save_station_state(state)
        asyncio.create_task(discord_bot_service.update_hud_once())
        asyncio.create_task(refresh_pc_console())
        layout_desc = {
            "default": "PC / MuMu / SPTS / Key",
            "grinder": "SPTS / Rank / Key / PC",
            "host_ops": "PC / Ping / MuMu / Key",
            "minimal": "PC / SPTS / Key / Status",
        }.get(chosen_preset, chosen_preset)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['stats']} Voice HUD Preset: `{chosen_preset}`",
                    "description": f"4-Slot Layout: `{layout_desc}`\nUpdating Voice HUD counters now.",
                    "color": 0x06B6D4,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "toggle_quiet_hours":
        state = load_station_state()
        next_qh = not bool(state.get("quiet_hours_enabled", False))
        state["quiet_hours_enabled"] = next_qh
        state.setdefault("quiet_hours_start", 23)
        state.setdefault("quiet_hours_end", 7)
        save_station_state(state)
        asyncio.create_task(refresh_pc_console())
        lbl = "ON" if next_qh else "OFF"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['sleep']} Quiet Hours: {lbl}",
                    "description": (
                        f"Window: `{int(state['quiet_hours_start']):02d}:00 - {int(state['quiet_hours_end']):02d}:00`\n"
                        "Non-critical role pings are suppressed during Quiet Hours. Critical alerts (`script_dead`, `mumu_crash`, `ram_critical`, `update_guard`) ALWAYS ping."
                    ),
                    "color": 0x8B5CF6 if next_qh else 0x64748B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "spts_audit_sync":
        sel_inst = int(opts["instance"]) if opts.get("instance") is not None else _get_selected_spts_instance()
        res = await run_spts_audit_and_sync(include_dumps=False, instance_idx=sel_inst, wait_ack_sec=25.0)
        asyncio.create_task(refresh_spts_board())
        ok = bool(res.get("ok"))
        audit_passed = bool(res.get("audit_passed", ok))
        failed_checks = [str(c) for c in (res.get("failed_checks") or []) if str(c).strip()]
        rep = res.get("reports") or {}
        ack = res.get("ack") or {}
        pull = res.get("pull") or {}
        if ok and audit_passed:
            icon = UI_ICONS["green"]
            color = 0x10B981
            title = tr(lang, "SPTS Audit & Sync Complete", "ตรวจและซิงก์ SPTS เรียบร้อย")
        elif ok and not audit_passed:
            icon = UI_ICONS["yellow"]
            color = 0xF59E0B
            title = tr(lang, "Audit Complete (Warnings)", "ตรวจเสร็จสิ้น (มีคำเตือน)")
        else:
            icon = UI_ICONS["red"]
            color = 0xEF4444
            title = tr(lang, "SPTS Audit & Sync Failed", "ตรวจและซิงก์ SPTS ล้มเหลว")
        embed: dict = {
            "title": f"{icon} {title}",
            "description": (
                f"Summary: `{res.get('summary_line', 'n/a')}`\n"
                f"Self-Test: `{rep.get('selftest', 'n/a')}` | Verify: `{rep.get('verify', 'n/a')}` | Probe: `{rep.get('probe', 'n/a')}` | Errors: `{rep.get('errors', 0)}`\n"
                f"Remote ACK: `{ack.get('detail', 'none')}`\n"
                f"Live Pull: `{pull.get('pulled_count', 0)}` files | Duration: `{res.get('duration_sec', 0)}s`"
            ),
            "color": color,
            "timestamp": _utc_iso_now(),
        }
        if ok and not audit_passed and failed_checks:
            listed = "\n".join(f"- `{item}`" for item in failed_checks[:20])
            if len(failed_checks) > 20:
                listed += f"\n- ... (+{len(failed_checks) - 20} more)"
            embed["fields"] = [
                {
                    "name": tr(lang, "Failed Checks", "รายการตรวจที่พบคำเตือน"),
                    "value": listed[:1024],
                    "inline": False,
                }
            ]
        return {"embeds": [embed]}, None

    if action == "bridge_sync":
        res = await trigger_bridge_sync_now(all_projects=True, sync_agy=True, force=True)
        ok = bool(res.get("ok"))
        icon = UI_ICONS["green"] if ok else UI_ICONS["red"]
        color = 0x10B981 if ok else 0xEF4444
        br_ok = bool((res.get("results") or {}).get("bridge", {}).get("ok"))
        agy_ok = bool((res.get("results") or {}).get("agy_config", {}).get("ok"))
        return {
            "embeds": [
                {
                    "title": f"{icon} {tr(lang, 'AGY-Bridge v2 Sync', 'ซิงก์ AGY-Bridge v2')}",
                    "description": (
                        f"Projects (`sync-bridge.ps1`): `{'OK' if br_ok else 'FAIL'}`\n"
                        f"System Config (`sync-agy-config.ps1`): `{'OK' if agy_ok else 'FAIL'}`\n"
                        f"Duration: `{res.get('duration_sec', 0)}s`"
                    ),
                    "color": color,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "spts_remote":
        raw_val = str(opts.get("value") or "")
        r_action, r_args = _parse_spts_remote_selection(raw_val)
        sel_inst = int(opts["instance"]) if opts.get("instance") is not None else _get_selected_spts_instance()
        slot_key = str(sel_inst) if sel_inst is not None else "auto"
        raw_sessions = opts.get("_pvp_sessions")
        pvp_sessions = raw_sessions if isinstance(raw_sessions, dict) else discord_bot_service._active_pvp_sessions
        bot_token = str(opts.get("_bot_token") or "")
        if sel_inst is not None:
            res = await asyncio.to_thread(send_spts_remote_command_adb, r_action, r_args, sel_inst)
        else:
            res = await asyncio.to_thread(send_spts_remote_command_adb, r_action, r_args)
        ok = bool(res.get("ok"))
        if ok and raw_val in ("auto_best:hero_hunter", "auto_best:pvp_rampage"):
            try:
                before_snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
            except Exception:
                before_snap = {}
            pvp_sessions[slot_key] = {
                "profile": str(r_args.get("profile") or raw_val.split(":", 1)[1]),
                "started_at": time.time(),
                "before_snap": before_snap,
            }
        elif raw_val in ("auto_best:best_afk", "auto_best:ultra_stealth", "auto_best:max_shards"):
            if slot_key in pvp_sessions:
                await _maybe_emit_pvp_session_summary(
                    pvp_sessions, slot_key, sel_inst, lang, bot_token=bot_token
                )
        asyncio.create_task(refresh_spts_board())
        return _format_spts_remote_ack_payload(r_action, res), None

    if action == "spts_quick_best_afk":
        sel_inst = int(opts["instance"]) if opts.get("instance") is not None else _get_selected_spts_instance()
        slot_key = str(sel_inst) if sel_inst is not None else "auto"
        raw_sessions = opts.get("_pvp_sessions")
        pvp_sessions = raw_sessions if isinstance(raw_sessions, dict) else discord_bot_service._active_pvp_sessions
        bot_token = str(opts.get("_bot_token") or "")
        if sel_inst is not None:
            res = await asyncio.to_thread(
                send_spts_remote_command_adb, "auto_best", {"profile": "best_afk"}, sel_inst
            )
        else:
            res = await asyncio.to_thread(
                send_spts_remote_command_adb, "auto_best", {"profile": "best_afk"}
            )
        if slot_key in pvp_sessions:
            await _maybe_emit_pvp_session_summary(
                pvp_sessions, slot_key, sel_inst, lang, bot_token=bot_token
            )
        asyncio.create_task(refresh_spts_board())
        return _format_spts_remote_ack_payload("auto_best", res), None

    if action == "lang":
        requested = str(opts.get("mode") or "").strip().lower()
        new_mode = set_station_lang(requested) if requested in VALID_LANG_MODES else cycle_station_lang()
        _schedule_refresh_all_boards()
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(new_mode, f'Language: {new_mode.upper()}', f'เปลี่ยนภาษาเป็น {new_mode.upper()} แล้ว')}",
                    "description": tr_block(
                        new_mode,
                        "All hub boards are refreshing to the selected language.",
                        "กำลังอัปเดตบอร์ดทั้งหมดตามภาษาที่เลือก",
                    ),
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action.startswith("lang_cycle:"):
        board_key = action.split(":", 1)[1]
        new_mode = cycle_station_lang()
        payload = await _render_board_for_key(board_key, new_mode)
        _schedule_refresh_all_boards()
        return payload, None

    if action == "welcome_refresh":
        state = load_station_state()
        return await asyncio.to_thread(
            build_welcome_hub_payload, state.get("roles", {}), state.get("channel_ids", {}), lang, state.get("theme")
        ), None

    if action == "vault_refresh":
        return await asyncio.to_thread(build_vault_header_payload, lang), None

    if action == "spts" or action == "spts_refresh":
        inst = int(opts["instance"]) if opts.get("instance") is not None else _get_selected_spts_instance()
        snap = await asyncio.to_thread(get_live_spts_snapshot, inst)
        mh = await asyncio.to_thread(check_mumu_health)
        devices = mh.get("devices", []) if isinstance(mh, dict) else []
        return await asyncio.to_thread(build_spts_board_payload, snap, lang, devices, inst), None

    if action == "spts_audit":
        snap = await asyncio.to_thread(get_live_spts_snapshot)
        yields = "\n".join(f"- {y}" for y in snap.get("top_yields", [])) or "None"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['chart']} SPTS AUDIT: {snap.get('rank', 'Offline')} ({snap.get('version', 'unknown')})",
                    "color": 0x06B6D4,
                    "description": (
                        f"Mode: `{snap.get('mode')}` | Zone: `{snap.get('zone')}` | Doing: `{snap.get('doing')}`\n"
                        f"Active ({snap.get('active_stat', 'FS')}): `{snap.get('active_rate_hr', snap.get('fs_hr'))}/h` | Kills/hr: `{snap.get('kills_hr')}` | Shards/hr: `{snap.get('shards_hr')}`\n"
                        f"Watchdog: `{snap.get('watchdog_status')}` | Stealth: `{'ON' if snap.get('stealth') else 'OFF'}` | Deaths: `{snap.get('deaths')}`\n"
                        f"Top Yields:\n{yields}"
                    ),
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "warnetopia" or action == "warnetopia_refresh":
        inst = int(opts["instance"]) if opts.get("instance") is not None else None
        snap = await asyncio.to_thread(get_live_warnetopia_snapshot, inst)
        return await asyncio.to_thread(build_warnetopia_board_payload, snap, lang), None

    if action == "key_refresh":
        snap = await asyncio.to_thread(get_live_delta_key_snapshot)
        return await asyncio.to_thread(build_delta_key_hub_payload, snap, lang), None

    if action == "key_reset":
        res = await asyncio.to_thread(reset_delta_key_timer_adb)
        asyncio.create_task(refresh_delta_key_hub())
        ok = bool(res.get("ok"))
        exp = int(res.get("expires_at") or 0)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Delta Key 24h Timer Reset', 'รีเซ็ตเวลา Delta Key 24 ชม. แล้ว')}" if ok else f"{UI_ICONS['warn']} Delta Key Reset Failed",
                    "description": f"New expiry: <t:{exp}:R> (<t:{exp}:f>)" if (ok and exp > 0) else str(res.get("error", "ADB sync failed")),
                    "color": 0x10B981 if ok else 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "key":
        sub = str(opts.get("action") or "status").strip().lower()
        if sub == "reset":
            return await _execute_command_action("key_reset", opts, author_name=author_name)
        if sub == "set_hours":
            raw_hours = opts.get("hours")
            if raw_hours is None:
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Missing Hours",
                            "description": tr(lang, "Provide `hours` between `0.1` and `168`.", "กรุณาระบุ `hours` ระหว่าง `0.1` ถึง `168`"),
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            try:
                hours_val = float(raw_hours)
            except (TypeError, ValueError):
                return {
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['warn']} Invalid Hours",
                            "description": tr(lang, "Provide a valid number for `hours` (0.1 to 168).", "กรุณาระบุตัวเลขที่ถูกต้องสำหรับ `hours` (0.1 ถึง 168)"),
                            "color": 0xF59E0B,
                            "timestamp": _utc_iso_now(),
                        }
                    ]
                }, None
            sel_inst = _get_selected_spts_instance()
            res = await asyncio.to_thread(set_delta_key_remaining_adb, hours_val, sel_inst)
            asyncio.create_task(refresh_delta_key_hub())
            ok = bool(res.get("ok"))
            exp = int(res.get("expires_at") or 0)
            applied_h = float(res.get("hours") or hours_val)
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['green']} {tr(lang, 'Delta Key Remaining Hours Set', 'ตั้งเวลาคงเหลือ Delta Key แล้ว')}" if ok else f"{UI_ICONS['warn']} Delta Key Set Hours Failed",
                        "description": (
                            f"Set to `{applied_h:g}h` | New expiry: <t:{exp}:R> (<t:{exp}:f>)"
                            if (ok and exp > 0)
                            else str(res.get("error", "ADB sync failed"))
                        ),
                        "color": 0x10B981 if ok else 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        if sub == "inject":
            raw_key = str(opts.get("key_text") or "")
            sel_inst = _get_selected_spts_instance()
            return await _deliver_and_verify_delta_key(raw_key, lang, instance_idx=sel_inst)
        snap = await asyncio.to_thread(get_live_delta_key_snapshot)
        return await asyncio.to_thread(build_delta_key_hub_payload, snap, lang), None

    if action in ("boss-report", "boss_report"):
        return await _build_boss_report_response(lang)

    if action in ("spts-diff", "spts_diff"):
        digest = await asyncio.to_thread(build_spts_update_diff_digest)
        avail = bool(digest.get("available"))
        ver_str = f"{digest.get('prev_version') or 'prev'} -> {digest.get('new_version') or 'latest'}" if avail else "Unavailable"
        summary_txt = "\n".join(digest.get("summary_lines") or ["No diff data."])[:3900]
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['doc']} {tr(lang, 'SPTS Game Update Auto-Diff', 'สรุปอัปเดตเกม SPTS อัตโนมัติ')} ({ver_str})",
                    "description": f"```\n{summary_txt}\n```",
                    "color": 0x06B6D4 if avail else 0x64748B,
                    "fields": [
                        {
                            "name": "Scripts",
                            "value": f"`+{digest.get('scripts_added', 0)} / ~{digest.get('scripts_changed', 0)} / -{digest.get('scripts_removed', 0)}`",
                            "inline": True,
                        },
                        {
                            "name": "Modules",
                            "value": f"`~{digest.get('modules_changed', 0)}`",
                            "inline": True,
                        },
                        {
                            "name": "Remotes",
                            "value": f"`+{digest.get('remotes_added', 0)} / -{digest.get('remotes_removed', 0)}`",
                            "inline": True,
                        },
                    ],
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "status":
        return await asyncio.to_thread(build_status_payload, lang), None

    if action in ("deck", "bridge", "pc_console", "deck_refresh"):
        return await asyncio.to_thread(build_deck_payload, lang), None

    if action in ("wall", "command_guide", "wall_refresh"):
        return await asyncio.to_thread(build_command_wall_payload, lang), None

    if action == "feeds_list":
        feeds = await asyncio.to_thread(list_feed_sources)
        fields = [
            {
                "name": f"Category: {cat.upper()} ({len(feeds.get(cat, []))})",
                "value": "\n".join(f"- **{f['name']}** (`{f['kind']}`): {f['url']}" for f in feeds.get(cat, []))[:1020] or "Empty",
                "inline": False,
            }
            for cat in VALID_FEED_CATEGORIES
        ]
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['feeds']} {tr(lang, 'ACTIVE NEWS SOURCES', 'แหล่งข่าวที่เปิดใช้งาน')}",
                    "color": 0x06B6D4,
                    "fields": fields,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "feed-add":
        res = await asyncio.to_thread(
            add_custom_rss_feed, str(opts.get("category") or ""), str(opts.get("name") or ""), str(opts.get("url") or "")
        )
        await sync_intel_channels(categories=(res["category"],))
        await refresh_command_guide()
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Feed Saved', 'บันทึกแหล่งข่าวแล้ว')}",
                    "description": f"Source **{res['feed']['name']}** saved under `{res['category']}`.",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "feed-remove":
        res = await asyncio.to_thread(remove_feed_source, str(opts.get("category") or ""), str(opts.get("name") or ""))
        await sync_intel_channels(categories=(res["category"],))
        await refresh_command_guide()
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Feed Removed', 'ลบแหล่งข่าวแล้ว')}",
                    "description": f"Removed **{res['name']}** from `{res['category']}`.",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "cmd-add":
        res = await asyncio.to_thread(
            upsert_custom_command, str(opts.get("name") or ""), str(opts.get("description") or ""), str(opts.get("response") or "")
        )
        await refresh_command_guide()
        cmd = res["command"]
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Custom Macro Saved', 'บันทึกมาโครแล้ว')}",
                    "description": f"Trigger: `/run name:{cmd['name']}`\nDescription: {cmd['description']}",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "cmd-remove":
        target = str(opts.get("name") or "")
        deleted = await asyncio.to_thread(delete_custom_command, target)
        if deleted:
            await refresh_command_guide()
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Macro Removed', 'ลบมาโครแล้ว')}" if deleted else f"{UI_ICONS['warn']} Macro Not Found",
                    "description": f"Removed `{target}`." if deleted else f"No macro named `{target}`.",
                    "color": 0x10B981 if deleted else 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "run":
        target = re.sub(r"[^a-z0-9_-]", "-", strip_emojis(str(opts.get("name") or "")).lower()).strip("-")
        cmds = await asyncio.to_thread(load_custom_commands)
        matched = next((c for c in cmds if str(c.get("name", "")).lower() == target), None)
        if not matched:
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['warn']} {tr(lang, 'Unknown Macro', 'ไม่พบมาโครนี้')}",
                        "description": f"Macro `{target}` not found. Add one with `/cmd-add`.",
                        "color": 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['wrench']} /{matched['name']}",
                    "description": matched.get("response", ""),
                    "color": 0x06B6D4,
                    "footer": {"text": matched.get("description", "Custom Command")},
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "briefing":
        return await asyncio.to_thread(
            lambda: build_omni_briefing_payload(
                get_system_metrics(), check_mumu_health(), get_tunnel_status(), get_session_summary(), lang=lang
            )
        ), None

    if action == "google":
        return await asyncio.to_thread(fetch_google_gemini_intel, 3, lang), None
    if action == "ai":
        return await asyncio.to_thread(_build_tech_and_ai_board, "ai", lang), None
    if action == "tech":
        return await asyncio.to_thread(_build_tech_and_ai_board, "tech", lang), None
    if action == "world":
        return await asyncio.to_thread(fetch_world_pulse_intel, 5, lang), None
    if action == "loot":
        return await asyncio.to_thread(fetch_free_loot_intel, 6, lang), None

    if action == "sync_intel":
        sync_res = await sync_intel_channels()
        await refresh_pc_console()
        await refresh_command_guide()
        ok = bool(sync_res.get("ok"))
        feeds = ", ".join(sync_res.get("synced_feeds", [])) or "none"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Feeds Synced', 'ซิงค์ข่าวเรียบร้อย')}" if ok else f"{UI_ICONS['warn']} Feed Sync Failed",
                    "description": f"Refreshed: `{feeds}`" if ok else str(sync_res.get("error", "")),
                    "color": 0x10B981 if ok else 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "processes":
        return await asyncio.to_thread(build_processes_payload, lang), None

    if action == "mumu":
        return await asyncio.to_thread(build_mumu_payload, lang), None

    if action == "boost":
        res = await asyncio.to_thread(ram_boost, True)
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'RAM Boost Completed', 'เคลียร์แรมเรียบร้อย')}",
                    "color": 0x10B981,
                    "fields": [
                        {"name": tr(lang, "Reclaimed", "คืนพื้นที่"), "value": f"`{res.get('freed_mb', 0)} MB`", "inline": True},
                        {"name": tr(lang, "RAM", "การใช้แรม"), "value": f"`{res.get('ram_before_percent', 0)}%` -> `{res.get('ram_after_percent', 0)}%`", "inline": True},
                        {"name": tr(lang, "Standby", "Standby Cache"), "value": "`Purged`" if res.get("standby_purged") else "`Healthy`", "inline": True},
                        {"name": tr(lang, "Trimmed", "โปรเซส"), "value": f"`{res.get('processes_trimmed', 0)}`", "inline": True},
                        {"name": tr(lang, "Temp Freed", "ลบ Temp"), "value": f"`{res.get('freed_temp_mb', 0)} MB`", "inline": True},
                        {"name": tr(lang, "Duration", "เวลา"), "value": f"`{res.get('duration_ms', 0)} ms`", "inline": True},
                    ],
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "clean_preview":
        opts = dict(opts)
        opts["mode"] = "preview"
        action = "clean"

    if action == "clean":
        clean_mode = str(opts.get("mode") or "execute").strip().lower()
        if clean_mode == "preview":
            preview = await asyncio.to_thread(deep_clean_preview)
            enabled_items = [p for p in preview if p.get("enabled", True)]
            total_mb = round(sum(float(p.get("size_mb", 0.0)) for p in enabled_items), 1)
            total_files = sum(int(p.get("file_count", 0)) for p in enabled_items)
            lines = [
                f"- `[{p.get('source', 'builtin')}]` **{p['name']}**: `{p['size_mb']} MB` ({p['file_count']} files)"
                + ("" if p.get("enabled", True) else " `[DISABLED]`")
                for p in preview[:20]
            ]
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['search']} {tr(lang, 'Deep Clean Scan', 'ผลสแกนไฟล์ขยะ')}",
                        "description": "\n".join(lines)[:3900] if lines else tr(lang, "No cleanable cache targets detected.", "ไม่พบแคชที่ต้องล้าง"),
                        "color": 0x06B6D4,
                        "fields": [
                            {"name": tr(lang, "Reclaimable", "ล้างได้"), "value": f"`{total_mb} MB`", "inline": True},
                            {"name": tr(lang, "Files", "จำนวนไฟล์"), "value": f"`{total_files}`", "inline": True},
                            {"name": tr(lang, "Targets", "รายการ"), "value": f"`{len(preview)}`", "inline": True},
                        ],
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None

        if clean_mode == "compact_vdi":
            action = "compact_vdi"
        elif clean_mode in ("auto_on", "auto_off"):
            desired = clean_mode == "auto_on"
            st = await asyncio.to_thread(update_auto_clean_config, {"auto_deep_clean_enabled": desired})
            asyncio.create_task(refresh_bridge_console())
            state_en = "ON" if desired else "OFF"
            state_th = "เปิด" if desired else "ปิด"
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['green']} {tr(lang, f'Auto Deep Clean: {state_en}', f'ล้างขยะอัตโนมัติ: {state_th}')}",
                        "description": (
                            f"Schedule: `{int(st.get('auto_deep_clean_hour', 4)):02d}:00` | "
                            f"Threshold: `{st.get('auto_deep_clean_threshold_mb', 500)} MB` | "
                            f"VDI Compact: `{'ON' if st.get('vdi_auto_compact_enabled', True) else 'OFF'}`"
                        ),
                        "color": 0x10B981 if desired else 0xF59E0B,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None
        else:
            res = await asyncio.to_thread(deep_clean_execute, None, "discord")
            details = res.get("details", [])
            summary_lines = [
                f"- {d['name']}: `{d['freed_mb']} MB` ({d['deleted']} files)"
                for d in details
                if d.get("deleted", 0) > 0 or d.get("freed_mb", 0) > 0
            ]
            return {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['green']} {tr(lang, 'Deep Clean Completed', 'ล้างขยะเสร็จสิ้น')}",
                        "description": "\n".join(summary_lines)[:3900] if summary_lines else tr(lang, "All tracked cache targets are already clean.", "แคชสะอาดอยู่แล้ว"),
                        "color": 0x10B981,
                        "fields": [
                            {"name": tr(lang, "Total Freed", "พื้นที่คืนได้"), "value": f"`{res.get('total_freed_mb', 0)} MB`", "inline": True},
                            {"name": tr(lang, "Files Deleted", "ไฟล์ที่ลบ"), "value": f"`{res.get('total_deleted', 0)}`", "inline": True},
                        ],
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }, None

    if action == "compact_vdi":
        vdi_res = await asyncio.to_thread(compact_stopped_mumu_vdis, "discord")
        vm_lines: list[str] = []
        for vm in vdi_res.get("vms", []):
            st = vm.get("status")
            if st == "compacted":
                vm_lines.append(f"- **{vm['vm_name']}**: `{vm['before_mb']} -> {vm['after_mb']} MB` (freed `{vm['freed_mb']} MB`)")
            elif st == "skipped_running":
                vm_lines.append(f"- **{vm['vm_name']}**: `Skipped (Running)`")
            else:
                vm_lines.append(f"- **{vm['vm_name']}**: `Error` ({vm.get('error', 'unknown')})")
        ok = bool(vdi_res.get("ok"))
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'Offline VDI Compact Done', 'บีบอัด VDI เรียบร้อย')}" if ok else f"{UI_ICONS['warn']} VDI Compact Warning",
                    "description": "\n".join(vm_lines)[:3900] if vm_lines else str(vdi_res.get("error") or "No VM disks found."),
                    "color": 0x10B981 if ok else 0xF59E0B,
                    "fields": [
                        {"name": tr(lang, "Freed", "คืนพื้นที่"), "value": f"`{vdi_res.get('total_freed_mb', 0)} MB`", "inline": True},
                        {"name": tr(lang, "Compacted", "สำเร็จ"), "value": f"`{vdi_res.get('compacted_count', 0)}`", "inline": True},
                        {"name": tr(lang, "Skipped", "ข้าม"), "value": f"`{vdi_res.get('skipped_count', 0)}`", "inline": True},
                    ],
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "toggle_auto_clean":
        cur_st = await asyncio.to_thread(get_auto_clean_status)
        next_enabled = not bool(cur_st.get("auto_deep_clean_enabled", True))
        new_st = await asyncio.to_thread(update_auto_clean_config, {"auto_deep_clean_enabled": next_enabled})
        asyncio.create_task(refresh_bridge_console())
        state_en = "ON" if next_enabled else "OFF"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} Auto Deep Clean: {state_en}",
                    "description": f"Schedule: `{int(new_st.get('auto_deep_clean_hour', 4)):02d}:00` | Threshold: `{new_st.get('auto_deep_clean_threshold_mb', 500)} MB`",
                    "color": 0x10B981 if next_enabled else 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "trim_vm":
        vm_list = await asyncio.to_thread(get_vm_disk_status)
        if not vm_list:
            return {"embeds": [{"title": f"{UI_ICONS['white']} Trim VM Cache", "description": "No active MuMu instances.", "color": 0x64748B, "timestamp": _utc_iso_now()}]}, None
        trimmed = []
        for vm in vm_list:
            port = int(vm.get("port", 0))
            if port > 0:
                ok = await asyncio.to_thread(trim_vm_caches, port)
                trimmed.append(f"Slot #{vm.get('instance')} (port {port}): `{'OK' if ok else 'Failed'}`")
        return {"embeds": [{"title": f"{UI_ICONS['green']} VM Cache Trim Dispatched", "description": "\n".join(trimmed), "color": 0x3B82F6, "timestamp": _utc_iso_now()}]}, None

    if action == "purge":
        return await _purge_single_routed_channel("pc_alerts", "PC Alerts", lang, int(opts.get("limit") or 100)), None

    if action == "purge_spts_milestones":
        return await _purge_single_routed_channel("spts_milestones", "SPTS Milestones", lang, int(opts.get("limit") or 100)), None

    if action == "purge_spts_alerts":
        return await _purge_single_routed_channel("spts_alerts", "SPTS Alerts", lang, int(opts.get("limit") or 100)), None

    if action == "purge_roblox_alerts":
        return await _purge_single_routed_channel("roblox_alerts", "MuMu Recovery", lang, int(opts.get("limit") or 100)), None

    if action == "purge_delta_key":
        return await _purge_single_routed_channel("delta_key", "Delta Key", lang, int(opts.get("limit") or 100)), None

    if action in ("purge_all_alerts", "clear-alerts"):
        res = await purge_all_station_alerts(limit=int(opts.get("limit") or 200))
        ok = bool(res.get("ok"))
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} {tr(lang, 'All Alerts Cleared', 'ล้างแจ้งเตือนทุกห้องเรียบร้อย')}" if ok else f"{UI_ICONS['warn']} Alert Sweep Partial/Failed",
                    "description": tr_block(lang, "Swept lingering alerts while keeping pinned boards safe.", "ลบข้อความแจ้งเตือนค้างแล้ว โดยเก็บกระดานปักหมุดไว้ครบ"),
                    "color": 0x10B981 if ok else 0xF59E0B,
                    "fields": [
                        {"name": tr(lang, "Deleted", "ลบแล้ว"), "value": f"`{res.get('deleted_count', 0)}`", "inline": True},
                        {"name": tr(lang, "Scanned", "สแกน"), "value": f"`{res.get('scanned', 0)}`", "inline": True},
                        {"name": tr(lang, "Channels", "ห้อง"), "value": f"`{res.get('channels_swept', 0)}/{res.get('total_channels', 0)}`", "inline": True},
                    ],
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    if action == "recover" or action.startswith("recover:"):
        target_inst = int(action.split(":", 1)[1]) if ":" in action else (int(opts["instance"]) if opts.get("instance") is not None else None)
        devices = check_mumu_health().get("devices", [])
        targets = (
            [(target_inst, f"127.0.0.1:{get_adb_port_for_instance(target_inst)}")]
            if target_inst is not None
            else [
                (
                    int(d.get("index") or d.get("instance_index") or 1),
                    f"127.0.0.1:{int(d.get('adb_port') or get_adb_port_for_instance(int(d.get('index') or 1)))}",
                )
                for d in devices
            ]
        )
        if not targets:
            return {"embeds": [{"title": f"{UI_ICONS['warn']} No Target Instance", "description": "No running MuMu instances found.", "color": 0xF59E0B, "timestamp": _utc_iso_now()}]}, None
        lines = []
        for idx, serial in targets:
            place_id = get_instance_place_id(idx, serial)
            ok = await asyncio.to_thread(recover_roblox_instance, serial, place_id, idx)
            lines.append(f"Slot #{idx} (`{serial}`, place `{place_id}`): `{'Triggered' if ok else 'Failed'}`")
        return {"embeds": [{"title": f"{UI_ICONS['green']} Roblox Recovery Dispatched", "description": "\n".join(lines), "color": 0x3B82F6, "timestamp": _utc_iso_now()}]}, None

    if action in ("screenshot", "screenshot_mumu", "screenshot_host"):
        target = "mumu" if action == "screenshot_mumu" else ("host" if action == "screenshot_host" else str(opts.get("target") or "").lower())
        if not target:
            target = "mumu" if check_mumu_health().get("count", 0) > 0 else "host"
        if target == "mumu":
            sel_inst = _get_selected_spts_instance()
            png_bytes, label = await asyncio.to_thread(capture_mumu_screenshot_png, sel_inst)
            if png_bytes is None and action == "screenshot":
                png_bytes, label = await asyncio.to_thread(capture_host_screenshot_png)
        else:
            png_bytes, label = await asyncio.to_thread(capture_host_screenshot_png)
        if png_bytes is None:
            return {"embeds": [{"title": f"{UI_ICONS['warn']} Screenshot Unavailable", "description": label, "color": 0xF59E0B, "timestamp": _utc_iso_now()}]}, None
        fname = f"genesis_{target}_{int(time.time())}.png"
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['camera']} {label}",
                    "color": 0x3B82F6,
                    "image": {"url": f"attachment://{fname}"},
                    "timestamp": _utc_iso_now(),
                }
            ],
            "attachments": [{"id": 0, "filename": fname}],
        }, [("files[0]", fname, png_bytes)]

    if action in ("note", "log"):
        text = str(opts.get("text") or "").strip()
        if not text:
            return {"content": "Log entry cannot be empty."}, None
        entry = await asyncio.to_thread(append_quick_note, text, author_name)
        state = load_station_state()
        vault_cid = _get_channel_id(state, "my_vault", "dropzone_channel_id")
        bot_token = str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "").strip()
        if vault_cid and bot_token:
            await _discord_api(
                "POST",
                f"/channels/{vault_cid}/messages",
                bot_token,
                payload={
                    "embeds": [
                        {
                            "title": f"{UI_ICONS['vault']} Note #{entry['id']}",
                            "description": entry["text"],
                            "color": 0x8B5CF6,
                            "footer": {"text": f"Saved by {entry['author']}"},
                            "timestamp": entry["timestamp_utc"],
                        }
                    ]
                },
            )
        return {
            "embeds": [
                {
                    "title": f"{UI_ICONS['green']} Saved Note #{entry['id']}",
                    "description": f"Archived in <#{vault_cid}>." if vault_cid else "Archived locally.",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                }
            ]
        }, None

    return {"content": f"Unknown command action: `{action}`"}, None


# --- SPTS Live Milestone & Opportunity Push Alerts ---
_REP_TIER_NAMES: tuple[str, ...] = (
    "Protector",
    "Guardian",
    "Superhero",
    "Punisher",
    "Lightbringer",
    "Saint",
    "Paragon",
    "Lionheart",
    "Chosen One",
    "Liberator",
    "One With Glory",
    "Wonderbringer",
    "Benefactor",
    "Executioner",
    "Morningstar",
    "Flames of Fire",
    "Blinding Lights",
    "Peace Dominion",
    "Constellations",
    "Supreme Unknown",
    "Eternal Life",
    "Savior of Worlds",
)
_IGNORED_ZONE_TOKENS: tuple[str, ...] = ("None", "Idle", "Sky Perch", "SafeZone", "Regen", "Open Air")
_ZONE_ALERT_COOLDOWN_SEC = 120.0
_DEATH_REPORT_MAX_AGE_SEC = 900.0
_MAX_SEEN_ZONES_PER_STAT = 20
_RETREAT_DOING_TOKENS: tuple[str, ...] = ("retreat", "step-down", "regen", "same-chain")


def _is_ignored_training_zone(zone: str) -> bool:
    z = str(zone or "").strip()
    if not z or z == "-":
        return True
    z_low = z.lower()
    return any(tok.lower() in z_low for tok in _IGNORED_ZONE_TOKENS)


def _is_death_report_fresh(report: dict, now_epoch: float) -> bool:
    raw_ts = str(report.get("timestamp") or "").strip()
    if not raw_ts:
        return True
    try:
        dt = datetime.strptime(raw_ts, "%Y-%m-%d %H:%M:%S")
        report_epoch = dt.timestamp()
    except (ValueError, OverflowError, OSError):
        return True
    return abs(now_epoch - report_epoch) <= _DEATH_REPORT_MAX_AGE_SEC


def _copy_seen_zones(raw: object) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
    if isinstance(raw, dict):
        for k, v in raw.items():
            sk = str(k or "").strip().upper()
            if sk and isinstance(v, list):
                cleaned = [str(z).strip() for z in v if str(z or "").strip()]
                if cleaned:
                    out[sk] = cleaned[-_MAX_SEEN_ZONES_PER_STAT:]
    return out


def _record_seen_zone(seen_map: dict[str, list[str]], stat: str, zone: str) -> None:
    if not stat or _is_ignored_training_zone(zone):
        return
    bucket = seen_map.setdefault(stat, [])
    if zone not in bucket:
        bucket.append(zone)
        if len(bucket) > _MAX_SEEN_ZONES_PER_STAT:
            del bucket[:-_MAX_SEEN_ZONES_PER_STAT]


def evaluate_spts_milestone_alerts(
    prev_state: dict,
    snap: dict,
    now_ts: float | None = None,
    fetch_last_death: Callable[[], dict | None] | None = None,
) -> tuple[list[dict], dict]:
    prev = dict(prev_state) if isinstance(prev_state, dict) else {}
    if not isinstance(snap, dict) or not snap.get("online"):
        return [], prev

    now = float(now_ts if now_ts is not None else time.time())
    cur_deaths = int(snap.get("deaths", 0) or 0)
    uses_grief = "grief_deaths" in snap
    cur_grief_deaths = int(snap.get("grief_deaths", 0) or 0) if uses_grief else cur_deaths
    cur_zone = str(snap.get("zone") or "").strip()
    cur_stat = str(snap.get("active_stat") or "").strip().upper()
    cur_rep_tier = int(snap.get("rep_tier", 0) or 0)
    cur_rep_bonus = int(snap.get("rep_bonus_pct", 0) or 0)
    cur_mode = str(snap.get("mode") or "").strip()
    cur_doing = str(snap.get("doing") or "").strip()
    cur_doing_low = cur_doing.lower()
    bt_retreating = bool(snap.get("bt_retreating"))

    if not prev.get("initialized"):
        seeded_seen: dict[str, list[str]] = {}
        _record_seen_zone(seeded_seen, cur_stat, cur_zone)
        return [], {
            "initialized": True,
            "deaths": cur_deaths,
            "grief_deaths": cur_grief_deaths,
            "zone": cur_zone,
            "active_stat": cur_stat,
            "rep_tier": cur_rep_tier,
            "last_zone_alert_ts": 0.0,
            "seen_zones_by_stat": seeded_seen,
        }

    seen_zones = _copy_seen_zones(prev.get("seen_zones_by_stat"))
    prev_zone = str(prev.get("zone") or "").strip()
    prev_stat = str(prev.get("active_stat") or "").strip().upper()
    if prev_stat and prev_stat not in seen_zones:
        _record_seen_zone(seen_zones, prev_stat, prev_zone)

    next_state = {
        "initialized": True,
        "deaths": cur_deaths,
        "grief_deaths": cur_grief_deaths,
        "zone": cur_zone,
        "active_stat": cur_stat,
        "rep_tier": cur_rep_tier,
        "last_zone_alert_ts": float(prev.get("last_zone_alert_ts", 0.0) or 0.0),
        "seen_zones_by_stat": seen_zones,
    }
    emitted: list[dict] = []

    prev_deaths = int(prev.get("deaths", 0) or 0)
    prev_grief_deaths = int(prev.get("grief_deaths", prev_deaths) or 0) if uses_grief else prev_deaths
    death_triggered = (cur_grief_deaths > prev_grief_deaths) if uses_grief else (cur_deaths > prev_deaths)
    if death_triggered:
        raw_report = snap.get("last_death_report")
        report: dict | None = raw_report if isinstance(raw_report, dict) and raw_report else None
        if report is not None and not _is_death_report_fresh(report, now):
            report = None
        if report is None and callable(fetch_last_death):
            try:
                fetched = fetch_last_death()
                if isinstance(fetched, dict) and fetched and _is_death_report_fresh(fetched, now):
                    report = fetched
            except Exception:
                report = None

        cause_txt = ""
        if isinstance(report, dict):
            defeats = report.get("recentDefeats")
            if isinstance(defeats, list) and defeats and isinstance(defeats[0], dict):
                d0 = defeats[0]
                who = str(d0.get("name") or d0.get("cause") or "Unknown").strip()
                lost = d0.get("aliveLostMin")
                cause_txt = f"Cause/Attacker: `{who}`" + (f" (Alive lost: `{lost}m`)" if lost not in (None, "", 0) else "")
            elif str(report.get("lastDodgeReason") or "").strip() not in ("", "None"):
                cause_txt = f"Last Dodge Reason: `{str(report.get('lastDodgeReason')).strip()}`"
            else:
                r_doing = str(report.get("doing") or cur_doing or "-").strip()
                r_zone = str(report.get("currentZone") or cur_zone or "-").strip()
                cause_txt = f"Activity: `{r_doing}` @ `{r_zone}`"
        else:
            cause_txt = f"Activity: `{cur_doing or '-'}` @ `{cur_zone or '-'}`"

        emitted.append(
            {
                "kind": "death_forensics",
                "severity": "critical",
                "title": "SPTS Death Forensics",
                "description": (
                    f"Grief deaths increased: `{prev_grief_deaths}` -> **`{cur_grief_deaths}`** (total deaths: `{cur_deaths}`)\n{cause_txt}"
                    if uses_grief
                    else f"Deaths increased: `{prev_deaths}` -> **`{cur_deaths}`**\n{cause_txt}"
                ),
            }
        )

    is_retreating_or_oscillating = bt_retreating or any(tok in cur_doing_low for tok in _RETREAT_DOING_TOKENS)
    seen_for_stat = seen_zones.get(cur_stat, [])
    if (
        cur_mode.startswith("Train")
        and cur_stat
        and cur_stat == prev_stat
        and cur_zone != prev_zone
        and not is_retreating_or_oscillating
        and not _is_ignored_training_zone(cur_zone)
        and not _is_ignored_training_zone(prev_zone)
        and cur_zone not in seen_for_stat
        and (now - next_state["last_zone_alert_ts"]) >= _ZONE_ALERT_COOLDOWN_SEC
    ):
        next_state["last_zone_alert_ts"] = now
        _record_seen_zone(seen_zones, cur_stat, cur_zone)
        emitted.append(
            {
                "kind": "tier_unlock",
                "severity": "info",
                "title": "SPTS Training Zone / Tier Switch",
                "description": f"Stat `{cur_stat}` moved `{prev_zone}` -> **`{cur_zone}`**.",
            }
        )

    prev_rep_tier = int(prev.get("rep_tier", 0) or 0)
    if cur_rep_tier > prev_rep_tier:
        live_title = str(snap.get("rep_title") or "").strip()
        tier_name = (
            live_title
            if live_title
            else (
                _REP_TIER_NAMES[cur_rep_tier - 1]
                if 1 <= cur_rep_tier <= len(_REP_TIER_NAMES)
                else f"Tier {cur_rep_tier}"
            )
        )
        bonus_txt = f" (`+{cur_rep_bonus}% Tokens/min`)" if cur_rep_bonus > 0 else ""
        emitted.append(
            {
                "kind": "hero_rep_tier",
                "severity": "info",
                "title": "SPTS Hero Rep Tier-Up",
                "description": f"Promoted from Tier `{prev_rep_tier}` to **`{tier_name}`** (Tier {cur_rep_tier}){bonus_txt}.",
            }
        )

    return emitted, next_state


_SPTS_MILESTONE_ALERT_KEYS: frozenset[str] = frozenset({
    "rank_up",
    "hero_rep_tier",
    "zone_unlock",
    "tier_unlock",
    "powersense_unlocked",
    "x2_skill_speed_ready",
})

_SPTS_CRITICAL_ALERT_KEYS: frozenset[str] = frozenset({
    "death_forensics",
    "update_guard",
    "watchdog_stalled",
})


def _resolve_spts_alert_channel_id(state: dict, alert_key: str) -> str:
    if alert_key in _SPTS_CRITICAL_ALERT_KEYS:
        return _get_channel_id(state, "spts_alerts") or _get_channel_id(state, "roblox_alerts")
    if alert_key in _SPTS_MILESTONE_ALERT_KEYS:
        return _get_channel_id(state, "spts_milestones") or _get_channel_id(state, "roblox_alerts")
    return _get_channel_id(state, "roblox_alerts")


async def check_and_dispatch_spts_milestones(
    bot_token: str | None = None,
    spts_snap: dict | None = None,
) -> list[str]:
    token = (bot_token or str(CONFIG.get("alerts", {}).get("discord_bot_token", "") or "")).strip()
    snap = spts_snap if isinstance(spts_snap, dict) else await asyncio.to_thread(get_live_spts_snapshot)
    if not snap.get("online"):
        return []

    state = load_station_state()
    prev = state.get("spts_milestone_state")
    cur_rank = str(snap.get("rank") or "").strip()
    cur_coins = int(snap.get("time_coins_num", 0) or 0)
    cur_x2_owned = bool(snap.get("x2_owned"))
    cur_ps = str(snap.get("power_sense") or "Locked").strip()
    cur_ug_paused = bool(snap.get("update_guard_paused"))
    cur_place_ver = int(snap.get("place_version", 0) or 0)
    cur_wd = str(snap.get("watchdog_status") or "OK").strip().upper()

    x2_ready_now = cur_coins >= 799 and (not cur_x2_owned)

    if not isinstance(prev, dict) or not prev.get("seeded"):
        state["spts_milestone_state"] = {
            "seeded": True,
            "rank": cur_rank,
            "x2_ready_notified": x2_ready_now,
            "x2_owned": cur_x2_owned,
            "power_sense": cur_ps,
            "update_guard_paused": cur_ug_paused,
            "place_version": cur_place_ver,
            "watchdog_status": cur_wd,
        }
        _, seeded_v53 = evaluate_spts_milestone_alerts({}, snap)
        state["spts_v53_alert_state"] = seeded_v53
        save_station_state(state)
        return []

    alerts: list[tuple[str, str, dict]] = []

    prev_rank = str(prev.get("rank") or "").strip()
    if cur_rank and prev_rank and cur_rank != prev_rank and cur_rank.lower() not in ("unknown", "offline", "unavailable"):
        alerts.append(
            (
                "rank_up",
                "info",
                {
                    "title": f"{UI_ICONS['crown']} SPTS RANK UP: {cur_rank}",
                    "description": f"Promoted from `{prev_rank}` to **`{cur_rank}`**.",
                    "color": 0xF59E0B,
                    "timestamp": _utc_iso_now(),
                },
            )
        )

    x2_notified = bool(prev.get("x2_ready_notified"))
    if x2_ready_now and not x2_notified:
        alerts.append(
            (
                "x2_skill_speed_ready",
                "info",
                {
                    "title": f"{UI_ICONS['rocket']} x2 Skill Speed Ready to Buy",
                    "description": f"TimeCoins reached `{cur_coins}` (target `799`). Claim x2 Skill Speed now.",
                    "color": 0x06B6D4,
                    "timestamp": _utc_iso_now(),
                },
            )
        )
        x2_notified = True
    elif cur_x2_owned or cur_coins < 799:
        x2_notified = False

    prev_ps = str(prev.get("power_sense") or "Locked").strip()
    if prev_ps.lower() == "locked" and cur_ps.upper() in ("UNLOCKED", "ACTIVE"):
        alerts.append(
            (
                "powersense_unlocked",
                "info",
                {
                    "title": f"{UI_ICONS['party']} PowerSense Unlocked",
                    "description": f"PowerSense transitioned from `Locked` to **`{cur_ps}`**.",
                    "color": 0x10B981,
                    "timestamp": _utc_iso_now(),
                },
            )
        )

    prev_ug = bool(prev.get("update_guard_paused"))
    prev_pv = int(prev.get("place_version", 0) or 0)
    if (cur_ug_paused and not prev_ug) or (prev_pv > 0 and cur_place_ver > prev_pv):
        reason_lines = []
        if cur_ug_paused and not prev_ug:
            reason_lines.append("Update Guard switched to **PAUSED**.")
        if prev_pv > 0 and cur_place_ver > prev_pv:
            reason_lines.append(f"PlaceVersion changed: `{prev_pv}` -> `{cur_place_ver}`.")
        ug_embed: dict = {
            "title": f"{UI_ICONS['siren']} SPTS Update Guard Alert",
            "description": "\n".join(reason_lines),
            "color": 0xEF4444,
            "timestamp": _utc_iso_now(),
        }
        if prev_pv > 0 and cur_place_ver > prev_pv and state.get("last_diff_place_version") != cur_place_ver:
            try:
                diff_digest = await asyncio.to_thread(build_spts_update_diff_digest)
                diff_lines = diff_digest.get("summary_lines") or []
                if diff_lines:
                    ug_embed["fields"] = [
                        {
                            "name": "SPTS Update Auto-Diff",
                            "value": "\n".join(diff_lines)[:1020],
                            "inline": False,
                        }
                    ]
                state["last_diff_place_version"] = cur_place_ver
            except Exception:
                pass
        alerts.append(("update_guard", "critical", ug_embed))

    prev_wd = str(prev.get("watchdog_status") or "OK").strip().upper()
    if cur_wd == "STALLED" and prev_wd != "STALLED":
        alerts.append(
            (
                "watchdog_stalled",
                "critical",
                {
                    "title": f"{UI_ICONS['red']} SPTS Watchdog Stalled",
                    "description": f"Rate watchdog transitioned `{prev_wd}` -> **`STALLED`** (`{snap.get('doing', '-')}`).",
                    "color": 0xEF4444,
                    "timestamp": _utc_iso_now(),
                },
            )
        )

    state["spts_milestone_state"] = {
        "seeded": True,
        "rank": cur_rank,
        "x2_ready_notified": x2_notified,
        "x2_owned": cur_x2_owned,
        "power_sense": cur_ps,
        "update_guard_paused": cur_ug_paused,
        "place_version": cur_place_ver,
        "watchdog_status": cur_wd,
    }

    prev_v53 = state.get("spts_v53_alert_state")
    prev_v53_dict = prev_v53 if isinstance(prev_v53, dict) else {}
    death_fallback: dict | None = None
    uses_grief = "grief_deaths" in snap
    death_increased = (
        int(snap.get("grief_deaths", 0) or 0) > int(prev_v53_dict.get("grief_deaths", prev_v53_dict.get("deaths", 0)) or 0)
        if uses_grief
        else int(snap.get("deaths", 0) or 0) > int(prev_v53_dict.get("deaths", 0) or 0)
    )
    if (
        prev_v53_dict.get("initialized")
        and death_increased
        and not (isinstance(snap.get("last_death_report"), dict) and snap.get("last_death_report"))
    ):
        death_fallback = await asyncio.to_thread(get_spts_last_death_adb)

    v53_alerts, next_v53 = evaluate_spts_milestone_alerts(
        prev_v53_dict,
        snap,
        fetch_last_death=(lambda: death_fallback) if death_fallback is not None else None,
    )
    state["spts_v53_alert_state"] = next_v53
    for a in v53_alerts:
        icon_key = "siren" if a["severity"] == "critical" else ("crown" if a["kind"] == "hero_rep_tier" else "bolt")
        color_val = 0xEF4444 if a["severity"] == "critical" else (0xF59E0B if a["kind"] == "hero_rep_tier" else 0x06B6D4)
        alerts.append(
            (
                a["kind"],
                a["severity"],
                {
                    "title": f"{UI_ICONS[icon_key]} {a['title']}",
                    "description": a["description"],
                    "color": color_val,
                    "timestamp": _utc_iso_now(),
                },
            )
        )
    save_station_state(state)

    if not alerts:
        return []

    roles = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
    ping_role = str(roles.get("ping_roblox") or "").strip()
    dispatched: list[str] = []
    any_target = any(_resolve_spts_alert_channel_id(state, k) for k, _sev, _e in alerts)

    if token and any_target:
        for alert_key, severity, embed in alerts:
            target_cid = _resolve_spts_alert_channel_id(state, alert_key)
            if not target_cid:
                continue
            payload: dict = {"embeds": [embed]}
            if ping_role and should_ping_role(alert_key, severity, state):
                payload["content"] = f"<@&{ping_role}>"
                payload["allowed_mentions"] = {"roles": [ping_role]}
            st_post, _, _ = await _discord_api(
                "POST", f"/channels/{target_cid}/messages", token, payload=payload
            )
            if 200 <= st_post < 300:
                dispatched.append(alert_key)
    else:
        dispatched = [k for k, _sev, _e in alerts]
    return dispatched


# --- Select Menu Handlers ---
async def _handle_self_roles_select(
    guild_id: str,
    user_id: str,
    member_roles: list[str],
    selected_keys: list[str],
    bot_token: str,
    lang: str,
) -> dict:
    state = load_station_state()
    roles_map = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
    current_set = {str(r) for r in (member_roles or [])}
    selected_set = {str(k) for k in (selected_keys or []) if k in SELF_ROLE_KEYS}

    added: list[str] = []
    removed: list[str] = []
    label_by_key = {r["key"]: r["name"] for r in ROLE_DEFINITIONS}

    for key in SELF_ROLE_KEYS:
        rid = str(roles_map.get(key, "") or "").strip()
        if not rid:
            continue
        wants_role = key in selected_set
        has_role = rid in current_set
        if wants_role and not has_role:
            st, _, _ = await _discord_api("PUT", f"/guilds/{guild_id}/members/{user_id}/roles/{rid}", bot_token)
            if st in (200, 204):
                added.append(label_by_key.get(key, key))
        elif not wants_role and has_role:
            st, _, _ = await _discord_api("DELETE", f"/guilds/{guild_id}/members/{user_id}/roles/{rid}", bot_token)
            if st in (200, 204):
                removed.append(label_by_key.get(key, key))

    active_names = [label_by_key.get(k, k) for k in SELF_ROLE_KEYS if k in selected_set]
    lines = [
        f"Active: {', '.join(f'`{n}`' for n in active_names) if active_names else '`None`'}"
    ]
    if added:
        lines.append(f"Added: {', '.join(f'`{n}`' for n in added)}")
    if removed:
        lines.append(f"Removed: {', '.join(f'`{n}`' for n in removed)}")

    return {
        "embeds": [
            {
                "title": f"{UI_ICONS['green']} {tr(lang, 'Ping Roles Updated', 'อัปเดตยศแจ้งเตือนแล้ว')}",
                "description": "\n".join(lines),
                "color": 0x10B981,
                "timestamp": _utc_iso_now(),
            }
        ]
    }


# --- Gateway Service & Background Loops ---
class DiscordBotService:
    def __init__(
        self,
        config_provider: Callable[[], dict] | None = None,
        popup_ttl_sec: float = POPUP_TTL_SECONDS,
    ) -> None:
        self._config_provider = config_provider or (lambda: CONFIG)
        self._popup_ttl_sec = float(popup_ttl_sec)
        self._active_popups: dict[str, str] = {}
        self._popup_timers: dict[str, asyncio.Task] = {}
        self._active_pvp_sessions: dict[str, dict] = {}
        self._loop: asyncio.AbstractEventLoop | None = None
        self._gateway_task: asyncio.Task | None = None
        self._hud_task: asyncio.Task | None = None
        self._roblox_board_task: asyncio.Task | None = None
        self._intel_task: asyncio.Task | None = None
        self._morning_task: asyncio.Task | None = None
        self._midnight_task: asyncio.Task | None = None
        self._google_watcher_task: asyncio.Task | None = None
        self._stop_event: asyncio.Event | None = None
        self._seq: int | None = None
        self._app_id: str | None = None
        self._active_ws: object | None = None
        self._connected = False

    def start(self, loop: asyncio.AbstractEventLoop | None = None) -> None:
        running_loop = loop or asyncio.get_running_loop()
        self._loop = running_loop
        if self._stop_event is None:
            self._stop_event = asyncio.Event()
        else:
            self._stop_event.clear()

        if self._gateway_task is None or self._gateway_task.done():
            self._gateway_task = running_loop.create_task(self._gateway_supervisor_loop())
        if self._hud_task is None or self._hud_task.done():
            self._hud_task = running_loop.create_task(self._hud_updater_loop())
        if self._roblox_board_task is None or self._roblox_board_task.done():
            self._roblox_board_task = running_loop.create_task(self._roblox_boards_loop())
        if self._intel_task is None or self._intel_task.done():
            self._intel_task = running_loop.create_task(self._intel_broadcast_loop())
        if self._morning_task is None or self._morning_task.done():
            self._morning_task = running_loop.create_task(self._morning_briefing_loop())
        if self._midnight_task is None or self._midnight_task.done():
            self._midnight_task = running_loop.create_task(self._midnight_recap_loop())
        if self._google_watcher_task is None or self._google_watcher_task.done():
            self._google_watcher_task = running_loop.create_task(self._google_antigravity_watcher_loop())

    async def stop(self) -> None:
        if self._stop_event:
            self._stop_event.set()
        for t_popup in list(self._popup_timers.values()):
            if t_popup and not t_popup.done():
                t_popup.cancel()
        self._popup_timers.clear()
        for task in (
            self._gateway_task,
            self._hud_task,
            self._roblox_board_task,
            self._intel_task,
            self._morning_task,
            self._midnight_task,
            self._google_watcher_task,
        ):
            if task and not task.done():
                task.cancel()
                try:
                    await task
                except (asyncio.CancelledError, Exception):
                    pass
        self._gateway_task = None
        self._hud_task = None
        self._roblox_board_task = None
        self._intel_task = None
        self._morning_task = None
        self._midnight_task = None
        self._google_watcher_task = None
        self._active_ws = None
        self._connected = False

    def _get_bot_token(self) -> str:
        cfg = self._config_provider()
        return str(cfg.get("alerts", {}).get("discord_bot_token", "") or "").strip()

    async def _handle_datacore_message(self, msg: dict, bot_token: str) -> None:
        channel_id = str(msg.get("channel_id", "") or "")
        msg_id = str(msg.get("id", "") or "")
        mtype = int(msg.get("type", 0))
        author = msg.get("author", {}) if isinstance(msg.get("author"), dict) else {}
        is_bot = bool(author.get("bot"))

        state = load_station_state()
        locked_ids = get_locked_board_channel_ids(state)
        if channel_id in locked_ids:
            if mtype == 6 or not is_bot:
                if msg_id:
                    await _discord_api("DELETE", f"/channels/{channel_id}/messages/{msg_id}", bot_token)
                return

        if is_bot:
            return
        vault_id = _get_channel_id(state, "my_vault", "dropzone_channel_id")
        if not vault_id or channel_id != vault_id:
            return

        content = str(msg.get("content", "") or "").strip()
        attachments = msg.get("attachments", []) or []
        att_urls = [
            f"[{a.get('filename', 'file')}]({a.get('url', '')})"
            for a in attachments
            if isinstance(a, dict) and a.get("url")
        ]
        parts = [p for p in [content, " ".join(att_urls)] if p]
        if not parts:
            return

        username = str(author.get("username", "owner"))
        entry = await asyncio.to_thread(append_quick_note, "\n".join(parts), username)
        lang = get_current_lang()
        ack_payload = {
            "content": f"`[VAULT #{entry['id']}]` {tr(lang, 'Archived to vault.', 'บันทึกลง Vault อัตโนมัติแล้ว')}",
            "message_reference": {"message_id": msg_id},
        }
        await _discord_api("POST", f"/channels/{vault_id}/messages", bot_token, payload=ack_payload)

    async def _send_modal(self, int_id: str, int_token: str, custom_id: str, title: str, input_id: str, label: str, placeholder: str, style: int = 1) -> None:
        modal_payload = {
            "type": 9,
            "data": {
                "custom_id": custom_id,
                "title": title[:45],
                "components": [
                    {
                        "type": 1,
                        "components": [
                            {
                                "type": 4,
                                "custom_id": input_id,
                                "label": label[:45],
                                "style": style,
                                "required": True,
                                "placeholder": placeholder[:100],
                            }
                        ],
                    }
                ],
            },
        }
        await _discord_api("POST", f"/interactions/{int_id}/{int_token}/callback", None, payload=modal_payload)

    async def _handle_interaction(self, data: dict, bot_token: str) -> None:
        int_id = str(data.get("id", ""))
        int_token = str(data.get("token", ""))
        app_id = str(data.get("application_id") or self._app_id or "")
        int_type = int(data.get("type", 0))
        payload_data = data.get("data", {}) if isinstance(data.get("data"), dict) else {}
        channel_id = str(data.get("channel_id", "") or "")
        guild_id = str(data.get("guild_id", "") or "")
        clicked_msg = str((data.get("message") or {}).get("id", "")) if isinstance(data.get("message"), dict) else ""

        member = data.get("member", {}) if isinstance(data.get("member"), dict) else {}
        user = member.get("user") if isinstance(member.get("user"), dict) else data.get("user", {})
        user_id = str(user.get("id", "")) if isinstance(user, dict) else ""
        author_name = str(user.get("username", "owner")) if isinstance(user, dict) else "owner"
        member_roles = [str(r) for r in member.get("roles", [])] if isinstance(member.get("roles"), list) else []

        state = load_station_state()
        lang = get_current_lang()
        board_msg_id = get_pinned_board_msg_id_for_channel(channel_id, state)

        # --- Modal Submit (type 5) ---
        if int_type == 5:
            modal_id = str(payload_data.get("custom_id", ""))
            await _discord_api(
                "POST",
                f"/interactions/{int_id}/{int_token}/callback",
                None,
                payload={"type": 5, "data": {"flags": EPHEMERAL_FLAG}},
            )
            extracted = ""
            for row in payload_data.get("components", []) or []:
                for comp in row.get("components", []) or []:
                    if isinstance(comp, dict) and comp.get("value") is not None:
                        extracted = str(comp.get("value"))
                        break
            modal_files: list[tuple] | None = None
            if modal_id == "modal:key_inject":
                sel_inst = _get_selected_spts_instance(state)
                resp_payload, modal_files = await _deliver_and_verify_delta_key(
                    extracted, lang, instance_idx=sel_inst
                )
                resp_payload["flags"] = EPHEMERAL_FLAG
            elif modal_id == "modal:vault_note":
                resp_payload, _ = await _execute_command_action("log", {"text": extracted}, author_name=author_name)
                resp_payload["flags"] = EPHEMERAL_FLAG
            elif modal_id == "modal:macro_add":
                fields_by_id: dict[str, str] = {}
                for row in payload_data.get("components", []) or []:
                    for comp in row.get("components", []) or []:
                        if isinstance(comp, dict) and comp.get("custom_id"):
                            fields_by_id[str(comp["custom_id"])] = str(comp.get("value") or "")
                try:
                    resp_payload, _ = await _execute_command_action(
                        "cmd-add",
                        {
                            "name": fields_by_id.get("macro_name", ""),
                            "description": fields_by_id.get("macro_desc", ""),
                            "response": fields_by_id.get("macro_resp", ""),
                        },
                        author_name=author_name,
                    )
                except ValueError as exc:
                    resp_payload = {
                        "embeds": [
                            {
                                "title": f"{UI_ICONS['warn']} Invalid Macro Input",
                                "description": str(exc),
                                "color": 0xF59E0B,
                                "timestamp": _utc_iso_now(),
                            }
                        ]
                    }
                resp_payload["flags"] = EPHEMERAL_FLAG
            else:
                resp_payload = {"flags": EPHEMERAL_FLAG, "content": f"Unknown modal: `{modal_id}`"}
            patch_path = f"/webhooks/{app_id}/{int_token}/messages/@original"
            if modal_files:
                raw_body, ctype = encode_multipart_form_data(resp_payload, modal_files)
                await _discord_api("PATCH", patch_path, None, raw_body=raw_body, content_type=ctype)
            else:
                await _discord_api("PATCH", patch_path, None, payload=resp_payload)
            return

        action = ""
        opts: dict[str, object] = {}
        ack_type = 5
        ephemeral = True

        # --- Slash Command (type 2) ---
        if int_type == 2:
            action = str(payload_data.get("name", ""))
            for opt in payload_data.get("options", []) or []:
                if isinstance(opt, dict) and "name" in opt:
                    opts[str(opt["name"])] = opt.get("value")

        # --- Component Interaction (type 3: Buttons & String Select Menus) ---
        elif int_type == 3:
            comp_type = int(payload_data.get("component_type", 2))
            custom_id = str(payload_data.get("custom_id", ""))

            if custom_id == "cmd:key_inject_modal":
                await self._send_modal(
                    int_id, int_token, "modal:key_inject",
                    "Paste Delta Key (ADB)", "delta_key_input",
                    "Delta Key (never echoed publicly)", "Enter your fresh Delta key", style=1,
                )
                return

            if custom_id == "cmd:vault_note_modal":
                await self._send_modal(
                    int_id, int_token, "modal:vault_note",
                    "Add Quick Note", "vault_note_input",
                    "Note or URL", "Type your note to save into #my-vault", style=2,
                )
                return

            if custom_id == "cmd:macro_add_modal":
                macro_modal = {
                    "type": 9,
                    "data": {
                        "custom_id": "modal:macro_add",
                        "title": "New Custom Macro",
                        "components": [
                            {
                                "type": 1,
                                "components": [
                                    {
                                        "type": 4,
                                        "custom_id": "macro_name",
                                        "label": "Trigger Name (e.g. dashboard)",
                                        "style": 1,
                                        "required": True,
                                        "max_length": 32,
                                        "placeholder": "lowercase letters, numbers, - or _",
                                    }
                                ],
                            },
                            {
                                "type": 1,
                                "components": [
                                    {
                                        "type": 4,
                                        "custom_id": "macro_desc",
                                        "label": "Short Description",
                                        "style": 1,
                                        "required": True,
                                        "max_length": 120,
                                        "placeholder": "Shown in #command-guide",
                                    }
                                ],
                            },
                            {
                                "type": 1,
                                "components": [
                                    {
                                        "type": 4,
                                        "custom_id": "macro_resp",
                                        "label": "Response Text or Link",
                                        "style": 2,
                                        "required": True,
                                        "max_length": 1500,
                                        "placeholder": "Output returned when running /run",
                                    }
                                ],
                            },
                        ],
                    },
                }
                await _discord_api("POST", f"/interactions/{int_id}/{int_token}/callback", None, payload=macro_modal)
                return

            if comp_type == 3 or custom_id.startswith("sel:"):
                values = [str(v) for v in (payload_data.get("values") or [])]
                if custom_id == "sel:self_roles":
                    await _discord_api(
                        "POST",
                        f"/interactions/{int_id}/{int_token}/callback",
                        None,
                        payload={"type": 5, "data": {"flags": EPHEMERAL_FLAG}},
                    )
                    resp_payload = await _handle_self_roles_select(
                        guild_id or str(state.get("guild_id", "")),
                        user_id,
                        member_roles,
                        values,
                        bot_token,
                        lang,
                    )
                    resp_payload["flags"] = EPHEMERAL_FLAG
                    await _discord_api("PATCH", f"/webhooks/{app_id}/{int_token}/messages/@original", None, payload=resp_payload)
                    return

                if custom_id == "sel:pc_maint":
                    action = values[0] if values else "clean_preview"
                    opts["from_select"] = True
                    ephemeral = True
                    ack_type = 5

                elif custom_id == "sel:spts_remote":
                    action = "spts_remote"
                    opts["value"] = values[0] if values else ""
                    opts["from_select"] = True
                    ephemeral = True
                    ack_type = 5

                elif custom_id == "sel:spts_instance":
                    raw_choice = values[0] if values else "auto"
                    chosen_inst: int | None = None
                    if raw_choice != "auto":
                        try:
                            parsed = int(raw_choice)
                            if 1 <= parsed <= 10:
                                chosen_inst = parsed
                        except (TypeError, ValueError):
                            chosen_inst = None
                    state["selected_spts_instance"] = chosen_inst
                    save_station_state(state)
                    await _discord_api("POST", f"/interactions/{int_id}/{int_token}/callback", None, payload={"type": 6})
                    mh = await asyncio.to_thread(check_mumu_health)
                    devices = mh.get("devices", []) if isinstance(mh, dict) else []
                    snap = await asyncio.to_thread(get_live_spts_snapshot, chosen_inst)
                    board_payload = await asyncio.to_thread(
                        build_spts_board_payload, snap, lang, devices, chosen_inst
                    )
                    await _discord_api("PATCH", f"/webhooks/{app_id}/{int_token}/messages/@original", None, payload=board_payload)
                    return

                elif custom_id == "sel:tech_tab":
                    chosen_tab = values[0] if values else "ai"
                    state["tech_ai_tab"] = chosen_tab
                    save_station_state(state)
                    await _discord_api("POST", f"/interactions/{int_id}/{int_token}/callback", None, payload={"type": 6})
                    board_payload = await asyncio.to_thread(_build_tech_and_ai_board, chosen_tab, lang)
                    await _discord_api("PATCH", f"/webhooks/{app_id}/{int_token}/messages/@original", None, payload=board_payload)
                    return
                else:
                    return

            elif custom_id.startswith("cmd:"):
                action = custom_id[4:]
                opts["from_button"] = True
                inline_refresh_actions = {
                    "deck_refresh",
                    "wall_refresh",
                    "welcome_refresh",
                    "spts_refresh",
                    "warnetopia_refresh",
                    "key_refresh",
                    "vault_refresh",
                }
                if action in inline_refresh_actions or action.startswith("lang_cycle:") or action.startswith("spts_chart:"):
                    ack_type = 6
                    ephemeral = False
                elif action in VALID_FEED_CATEGORIES:
                    ch_map = state.get("intel_channel_ids", {}) if isinstance(state.get("intel_channel_ids"), dict) else {}
                    if channel_id == str(ch_map.get(action, "")) and (not clicked_msg or clicked_msg == board_msg_id):
                        ack_type = 6
                        ephemeral = False
            else:
                return
        else:
            return

        cb_payload: dict = {"type": ack_type}
        if ack_type == 5 and ephemeral:
            cb_payload["data"] = {"flags": EPHEMERAL_FLAG}
        await _discord_api("POST", f"/interactions/{int_id}/{int_token}/callback", None, payload=cb_payload)

        opts["_pvp_sessions"] = self._active_pvp_sessions
        opts["_bot_token"] = bot_token
        try:
            resp_payload, files = await _execute_command_action(
                action,
                opts,
                author_name=author_name,
                guild_id=guild_id or str(state.get("guild_id", "")),
                user_id=user_id,
            )
        except Exception as exc:
            resp_payload = {
                "embeds": [
                    {
                        "title": f"{UI_ICONS['red']} Command Execution Failed",
                        "description": sanitize_error_text(str(exc), bot_token=bot_token),
                        "color": 0xEF4444,
                        "timestamp": _utc_iso_now(),
                    }
                ]
            }
            files = None

        if ack_type == 5 and ephemeral and isinstance(resp_payload, dict):
            resp_payload["flags"] = EPHEMERAL_FLAG

        patch_path = f"/webhooks/{app_id}/{int_token}/messages/@original"
        if files:
            raw_body, ctype = encode_multipart_form_data(resp_payload, files)
            await _discord_api("PATCH", patch_path, None, raw_body=raw_body, content_type=ctype)
        else:
            await _discord_api("PATCH", patch_path, None, payload=resp_payload)

    async def _run_gateway_session(self, bot_token: str) -> None:
        st, gw_data, err = await _discord_api("GET", "/gateway/bot", bot_token)
        ws_url = "wss://gateway.discord.gg/?v=10&encoding=json"
        if st == 200 and isinstance(gw_data, dict) and gw_data.get("url"):
            ws_url = f"{gw_data['url'].rstrip('/')}/?v=10&encoding=json"
        elif st in (401, 403):
            add_event("error", f"Discord Gateway auth rejected (HTTP {st}): {sanitize_error_text(err, bot_token=bot_token)[:120]}")
            await asyncio.sleep(60)
            return

        async with websockets.connect(ws_url, max_size=4 * 1024 * 1024) as ws:
            hello = json.loads(await ws.recv())
            if hello.get("op") != 10:
                return
            hb_interval = max(5.0, float(hello["d"]["heartbeat_interval"]) / 1000.0)
            identify_payload = {
                "op": 2,
                "d": {
                    "token": bot_token,
                    "intents": 1 | (1 << 9),
                    "properties": {
                        "os": "windows",
                        "browser": "genesis_gamer_hub",
                        "device": "genesis_gamer_hub",
                    },
                    "presence": {
                        "status": "online",
                        "activities": [{"name": "Genesis Hub v5.5", "type": 3}],
                    },
                },
            }
            self._active_ws = ws
            await ws.send(json.dumps(identify_payload))

            async def _heartbeat_sender() -> None:
                await asyncio.sleep(hb_interval * 0.5)
                while True:
                    await ws.send(json.dumps({"op": 1, "d": self._seq}))
                    await asyncio.sleep(hb_interval)

            hb_task = asyncio.create_task(_heartbeat_sender())
            try:
                async for raw_msg in ws:
                    frame = json.loads(raw_msg)
                    if frame.get("s") is not None:
                        self._seq = int(frame["s"])
                    op = frame.get("op")
                    t_name = frame.get("t")
                    d_body = frame.get("d")
                    if op == 1:
                        await ws.send(json.dumps({"op": 1, "d": self._seq}))
                    elif op == 7:
                        break
                    elif op == 9:
                        self._seq = None
                        await asyncio.sleep(3)
                        break
                    elif op == 0 and t_name == "READY" and isinstance(d_body, dict):
                        self._connected = True
                        app_info = d_body.get("application", {})
                        if isinstance(app_info, dict) and app_info.get("id"):
                            self._app_id = str(app_info["id"])
                        elif isinstance(d_body.get("user"), dict):
                            self._app_id = str(d_body["user"].get("id", ""))
                        ready_state = load_station_state()
                        ready_gid = str(ready_state.get("guild_id") or "").strip()
                        if self._app_id and ready_gid:
                            asyncio.create_task(
                                sync_slash_commands_if_changed(bot_token, self._app_id, ready_gid)
                            )
                        add_event("system", f"Genesis Gamer Hub v5.5 (topology v{TOPOLOGY_VERSION}) Gateway online")
                    elif op == 0 and t_name == "INTERACTION_CREATE" and isinstance(d_body, dict):
                        asyncio.create_task(self._handle_interaction(d_body, bot_token))
                    elif op == 0 and t_name == "MESSAGE_CREATE" and isinstance(d_body, dict):
                        asyncio.create_task(self._handle_datacore_message(d_body, bot_token))
            finally:
                self._connected = False
                self._active_ws = None
                hb_task.cancel()
                try:
                    await hb_task
                except (asyncio.CancelledError, Exception):
                    pass

    async def _gateway_supervisor_loop(self) -> None:
        backoff = 2.0
        while True:
            try:
                token = self._get_bot_token()
                if not token:
                    await asyncio.sleep(15)
                    continue
                state = load_station_state()
                if int(state.get("topology_version", 0) or 0) < TOPOLOGY_VERSION:
                    try:
                        await provision_guild_station(token)
                    except Exception as exc:
                        add_event("warning", f"Auto v5 migration failed: {sanitize_error_text(str(exc), bot_token=token)}")
                await self._run_gateway_session(token)
                backoff = 2.0
            except asyncio.CancelledError:
                break
            except Exception as exc:
                self._connected = False
                add_event("warning", f"Discord Gateway disconnected ({sanitize_error_text(str(exc))}); reconnecting...")
                await asyncio.sleep(backoff)
                backoff = min(60.0, backoff * 2)

    async def update_presence(
        self,
        spts_snap: dict | None = None,
        metrics: dict | None = None,
        mumu_health: dict | None = None,
    ) -> bool:
        ws = self._active_ws
        if ws is None or not self._connected:
            return False
        sp = spts_snap if isinstance(spts_snap, dict) else await asyncio.to_thread(get_live_spts_snapshot)
        if sp.get("online"):
            active_stat = str(sp.get("active_stat") or "FS")
            active_rate = str(sp.get("active_rate_hr") or sp.get("fs_hr") or "0")
            key_info = sp.get("delta_key", {}) if isinstance(sp.get("delta_key"), dict) else {}
            key_short = str(key_info.get("short_text") or "N/A")
            activity_name = f"SPTS {active_stat} {active_rate}/h \u00b7 Key {key_short}"[:120]
        else:
            m = metrics if isinstance(metrics, dict) else await asyncio.to_thread(get_system_metrics)
            mh = mumu_health if isinstance(mumu_health, dict) else await asyncio.to_thread(check_mumu_health)
            cpu_pct = round(float(m.get("cpu", {}).get("total_percent", 0.0)))
            mumu_cnt = int(mh.get("count", 0))
            activity_name = f"PC {cpu_pct}% \u00b7 {mumu_cnt} MuMu"[:120]

        payload = {
            "op": 3,
            "d": {
                "since": None,
                "activities": [{"name": activity_name, "type": 3}],
                "status": "online",
                "afk": False,
            },
        }
        try:
            await ws.send(json.dumps(payload))  # type: ignore[attr-defined]
            return True
        except Exception:
            return False

    async def update_hud_once(self) -> bool:
        token = self._get_bot_token()
        if not token:
            return False
        state = load_station_state()
        hud_ids = state.get("hud_channel_ids", [])
        if not isinstance(hud_ids, list) or not hud_ids:
            return False

        sel_inst = _get_selected_spts_instance(state)
        hud_preset = str(state.get("hud_preset", "default") or "default")
        metrics = await asyncio.to_thread(get_system_metrics)
        mumu_health = await asyncio.to_thread(check_mumu_health)
        spts_snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
        names = format_hud_channel_names(
            metrics=metrics,
            mumu_health=mumu_health,
            spts_snap=spts_snap,
            key_snap=spts_snap.get("delta_key"),
            hud_preset=hud_preset,
        )
        last_names = state.get("hud_last_names", [])
        updated_any = False

        for idx in range(min(len(hud_ids), len(names))):
            cid = str(hud_ids[idx])
            new_name = names[idx]
            old_name = last_names[idx] if idx < len(last_names) else None
            if new_name != old_name:
                st, _, _ = await _discord_api("PATCH", f"/channels/{cid}", token, payload={"name": new_name})
                if 200 <= st < 300:
                    updated_any = True

        if updated_any:
            state["hud_last_names"] = names[: len(hud_ids)]
            save_station_state(state)

        await self.update_presence(spts_snap=spts_snap, metrics=metrics, mumu_health=mumu_health)
        return updated_any

    async def _hud_updater_loop(self) -> None:
        await asyncio.sleep(30)
        while True:
            try:
                await self.update_hud_once()
                token = self._get_bot_token()
                if token:
                    try:
                        await refresh_pc_console(token)
                    except Exception:
                        pass
                await asyncio.sleep(360)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(120)

    async def _roblox_boards_once(self, token: str) -> None:
        state = load_station_state()
        sel_inst = _get_selected_spts_instance(state)
        spts_snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
        key_snap = spts_snap.get("delta_key") if isinstance(spts_snap, dict) else None
        mh = await asyncio.to_thread(check_mumu_health)
        devices = mh.get("devices", []) if isinstance(mh, dict) else []
        await refresh_spts_board(token, snap=spts_snap, mumu_devices=devices, selected_instance=sel_inst)
        await refresh_warnetopia_board(token)
        await refresh_delta_key_hub(token, snap=key_snap)
        await check_and_dispatch_spts_milestones(token, spts_snap=spts_snap)

    async def _roblox_boards_loop(self) -> None:
        await asyncio.sleep(25)
        while True:
            try:
                token = self._get_bot_token()
                if token:
                    await self._roblox_boards_once(token)
                await asyncio.sleep(90)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(90)

    async def _intel_broadcast_loop(self) -> None:
        await asyncio.sleep(45)
        while True:
            try:
                token = self._get_bot_token()
                if token:
                    await sync_intel_channels(token)
                await asyncio.sleep(7200)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(600)

    async def _morning_briefing_loop(self) -> None:
        await asyncio.sleep(60)
        while True:
            try:
                now = datetime.now()
                if now.hour == 8 and 30 <= now.minute <= 45:
                    today_str = now.strftime("%Y-%m-%d")
                    state = load_station_state()
                    token = self._get_bot_token()
                    target_cid = _get_channel_id(state, "world_pulse") or str((state.get("intel_channel_ids") or {}).get("world", "") or "")
                    if token and target_cid and state.get("last_morning_briefing_date") != today_str:
                        lang = get_current_lang()
                        sel_inst = _get_selected_spts_instance(state)
                        payload = await asyncio.to_thread(
                            build_omni_briefing_payload,
                            get_system_metrics(),
                            check_mumu_health(),
                            get_tunnel_status(),
                            get_session_summary(),
                            lang,
                            True,
                        )
                        try:
                            raw_entries = await asyncio.to_thread(get_spts_growth_history_adb, sel_inst)
                            rejoin_hist = await asyncio.to_thread(get_spts_rejoin_history_adb, sel_inst)
                            host_events = await asyncio.to_thread(get_all_events_snapshot)
                            snap = await asyncio.to_thread(get_live_spts_snapshot, sel_inst)
                            active_stat = snap.get("active_stat") if isinstance(snap, dict) and snap.get("online") else None
                            triage_bullets = analyze_nightly_logs(
                                raw_entries, rejoin_hist, host_events, active_stat=active_stat
                            )
                            if triage_bullets and isinstance(payload, dict) and payload.get("embeds"):
                                payload["embeds"][0].setdefault("fields", []).append(
                                    {
                                        "name": f"{UI_ICONS['search']} Nightly Log Triage",
                                        "value": "\n".join(f"- {b}" for b in triage_bullets[:5])[:1020],
                                        "inline": False,
                                    }
                                )
                        except Exception:
                            pass
                        st, _, _ = await _discord_api("POST", f"/channels/{target_cid}/messages", token, payload=payload)
                        if 200 <= st < 300:
                            state["last_morning_briefing_date"] = today_str
                            save_station_state(state)
                await asyncio.sleep(30)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(60)

    async def _midnight_recap_loop(self) -> None:
        await asyncio.sleep(60)
        while True:
            try:
                now = datetime.now()
                if now.hour == 0 and 5 <= now.minute <= 20:
                    today_str = now.strftime("%Y-%m-%d")
                    state = load_station_state()
                    token = self._get_bot_token()
                    target_cid = _get_channel_id(state, "spts_milestones") or _get_channel_id(state, "roblox_alerts")
                    if token and target_cid and state.get("last_midnight_recap_date") != today_str:
                        lang = get_current_lang()
                        payload, files = await _build_boss_report_response(lang, date_label=today_str)
                        raw_body, ctype = encode_multipart_form_data(payload, files)
                        st, _, _ = await _discord_api(
                            "POST",
                            f"/channels/{target_cid}/messages",
                            token,
                            raw_body=raw_body,
                            content_type=ctype,
                        )
                        if 200 <= st < 300:
                            state["last_midnight_recap_date"] = today_str
                            save_station_state(state)
                await asyncio.sleep(30)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(60)

    async def _dispatch_google_delta_alerts(self, token: str, state: dict, deltas: list[dict]) -> None:
        google_cid = _get_channel_id(state, "google_ai_radar") or str((state.get("intel_channel_ids") or {}).get("google", "") or "")
        if not google_cid:
            return
        await sync_intel_channels(token, categories=("google",))
        roles = state.get("roles", {}) if isinstance(state.get("roles"), dict) else {}
        ping_role_id = str(roles.get("ping_ai") or roles.get("owner") or "")
        mention_text = f"<@&{ping_role_id}> " if ping_role_id else ""
        lang = get_current_lang()

        fields = [
            {
                "name": f"[{d.get('source', 'Google')}] {d.get('title', 'Update')}"[:250],
                "value": str(d.get("description", ""))[:1020],
                "inline": False,
            }
            for d in deltas[:10]
        ]
        alert_payload = {
            "content": f"{mention_text}`[GOOGLE / GEMINI / ANTIGRAVITY ALERT]` {tr(lang, 'New release or update detected.', 'ตรวจพบอัปเดตใหม่ทันที')}",
            "embeds": [
                {
                    "title": f"[BREAKING] {tr(lang, 'GOOGLE, GEMINI & ANTIGRAVITY UPDATE', 'ตรวจพบอัปเดตใหม่จาก Google, Gemini หรือ Antigravity')}",
                    "color": 0x4285F4,
                    "fields": fields,
                    "footer": {"text": f"{GUILD_HUB_NAME} Instant Radar | Host: {socket.gethostname()}"},
                    "timestamp": _utc_iso_now(),
                }
            ],
        }
        await _discord_api("POST", f"/channels/{google_cid}/messages", token, payload=alert_payload)

    async def _google_antigravity_watcher_loop(self) -> None:
        await asyncio.sleep(15)
        cycle = 0
        while True:
            try:
                token = self._get_bot_token()
                if token:
                    state = load_station_state()
                    all_deltas: list[dict] = []
                    changed_any = False

                    agy_deltas, agy_changed = await asyncio.to_thread(check_local_antigravity_delta_sync, state)
                    if agy_deltas:
                        all_deltas.extend(agy_deltas)
                    if agy_changed:
                        changed_any = True

                    if cycle % 12 == 0:
                        ext_deltas, ext_changed = await asyncio.to_thread(check_google_external_feeds_delta_sync, state)
                        if ext_deltas:
                            all_deltas.extend(ext_deltas)
                        if ext_changed:
                            changed_any = True

                    if changed_any:
                        save_station_state(state)

                    if all_deltas:
                        await self._dispatch_google_delta_alerts(token, state, all_deltas)

                cycle = (cycle + 1) % 12
                await asyncio.sleep(5)
            except asyncio.CancelledError:
                break
            except Exception:
                await asyncio.sleep(15)


discord_bot_service = DiscordBotService()
