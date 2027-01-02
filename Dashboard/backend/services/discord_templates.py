import math
import socket
import time
from datetime import datetime, timezone

from backend.services.discord_roblox import (
    build_ansi_bar,
    format_pct,
    format_remaining_short,
    format_short_num,
)
from backend.services.intel_feeds import (
    VALID_FEED_CATEGORIES,
    lang_button_label,
    normalize_lang,
    tr,
    tr_block,
)

# --- Discord UI Icon Registry (Unicode Escapes Only) ---
UI_ICONS: dict[str, str] = {
    "stats": "\U0001F4CA",
    "start": "\u2728",
    "roblox": "\U0001F3AE",
    "pc": "\U0001F5A5\uFE0F",
    "feeds": "\U0001F4F0",
    "chill": "\U0001F6CB\uFE0F",
    "wave": "\U0001F44B",
    "guide": "\U0001F4D8",
    "swords": "\u2694\uFE0F",
    "shop": "\U0001F3EA",
    "key": "\U0001F511",
    "siren": "\U0001F6A8",
    "console": "\U0001F39B\uFE0F",
    "warn": "\u26A0\uFE0F",
    "gift": "\U0001F381",
    "robot": "\U0001F916",
    "globe": "\U0001F30D",
    "chat": "\U0001F4AC",
    "media": "\U0001F3AC",
    "vault": "\U0001F4E6",
    "headphones": "\U0001F3A7",
    "music": "\U0001F3B5",
    "sleep": "\U0001F4A4",
    "phone": "\U0001F4F1",
    "green": "\U0001F7E2",
    "yellow": "\U0001F7E1",
    "red": "\U0001F534",
    "white": "\u26AA",
    "shield": "\U0001F6E1\uFE0F",
    "crown": "\U0001F451",
    "refresh": "\U0001F504",
    "camera": "\U0001F4F8",
    "bolt": "\u26A1",
    "broom": "\U0001F9F9",
    "wrench": "\U0001F527",
    "disk": "\U0001F4BE",
    "search": "\U0001F50D",
    "chart": "\U0001F4C8",
    "doc": "\U0001F4C4",
    "plus": "\u2795",
    "trash": "\U0001F5D1\uFE0F",
    "bell": "\U0001F514",
    "pin": "\U0001F4CC",
    "sync": "\U0001F501",
    "tag": "\U0001F3F7\uFE0F",
    "memo": "\U0001F4DD",
    "fire": "\U0001F525",
    "lock": "\U0001F512",
    "unlock": "\U0001F513",
    "clock": "\u23F1\uFE0F",
    "star": "\u2B50",
    "cpu": "\u2699\uFE0F",
    "party": "\U0001F389",
    "rocket": "\U0001F680",
}

_DOT_SEP = "\u30fb"
_MID_DOT = "\u00b7"

# --- Casual Gamer Hub v5.6 Topology & Theme Constants ---
TOPOLOGY_VERSION = 8
GUILD_HUB_NAME = "Genesis Gamer Hub"
BOT_HUB_NICK = "Genesis Core"
HUD_PRESETS: tuple[str, ...] = ("default", "grinder", "host_ops", "minimal")


def normalize_discord_channel_name(name: str, ch_type: int = 0) -> str:
    cleaned = str(name or "").replace("\uFE0F", "")
    if int(ch_type) == 0:
        cleaned = cleaned.lower()
    return cleaned


def _txt_icon(icon_key: str) -> str:
    return UI_ICONS[icon_key].replace("\uFE0F", "")


THEME_PRESETS: dict[str, dict] = {
    "casual_gamer": {
        "key": "casual_gamer",
        "label": "Casual Gamer Hub",
        "guild_name": "Genesis Gamer Hub",
        "accent_color": 0x06B6D4,
        "secondary_color": 0x3B82F6,
        "tagline_en": "Personal gaming & PC command hub built for fast navigation, live Roblox telemetry, and zero channel clutter.",
        "tagline_th": "ศูนย์รวมเกม พีซี และบอท Roblox แบบเรียบง่าย สะอาดตา กดปุ่มหรือใช้คำสั่ง `/` ได้เลย",
        "categories": {
            "stats": f"{UI_ICONS['stats']} LIVE STATUS",
            "start": f"{UI_ICONS['start']} START HERE",
            "spts": f"{UI_ICONS['swords']} SPTS COMMAND",
            "roblox": f"{UI_ICONS['roblox']} ROBLOX & MUMU",
            "pc": f"{UI_ICONS['pc']} PC CONTROL",
            "feeds": f"{UI_ICONS['feeds']} NEWS & DROPS",
            "chill": f"{UI_ICONS['chill']} CHILL & VOICE",
        },
    },
    "esports_clan": {
        "key": "esports_clan",
        "label": "Esports Clan HQ",
        "guild_name": "Genesis Esports HQ",
        "accent_color": 0xF5B82E,
        "secondary_color": 0xEF4444,
        "tagline_en": "Competitive squad HQ with live telemetry counters, instant alerts, remote automation, and match-ready voice bays.",
        "tagline_th": "ศูนย์บัญชาการทีม Esports พร้อมตัวนับสด แจ้งเตือนไว คุมระยะไกล และห้องเสียงพร้อมลงแมตช์",
        "categories": {
            "stats": f"{UI_ICONS['stats']} MATCH TELEMETRY",
            "start": f"{UI_ICONS['crown']} CLAN BRIEFING",
            "spts": f"{UI_ICONS['swords']} SPTS ARENA",
            "roblox": f"{UI_ICONS['roblox']} ROBLOX & MUMU",
            "pc": f"{UI_ICONS['bolt']} RIG COMMAND",
            "feeds": f"{UI_ICONS['fire']} META & DROPS",
            "chill": f"{UI_ICONS['headphones']} COMMS & VODS",
        },
    },
    "dev_studio": {
        "key": "dev_studio",
        "label": "Dev Studio Ops",
        "guild_name": "Genesis Dev Studio",
        "accent_color": 0x10B981,
        "secondary_color": 0x6366F1,
        "tagline_en": "Engineering operations hub combining host observability, ADB automation pipelines, AI radar, and CVE intelligence.",
        "tagline_th": "ศูนย์ปฏิบัติการ Dev Studio รวมมอนิเตอร์เครื่อง ADB อัตโนมัติ เรดาร์ AI และข่าวช่องโหว่ CVE",
        "categories": {
            "stats": f"{UI_ICONS['stats']} SYS METRICS",
            "start": f"{UI_ICONS['guide']} DOCS & ONBOARD",
            "spts": f"{UI_ICONS['swords']} SPTS RUNTIME",
            "roblox": f"{UI_ICONS['cpu']} MUMU & ADB",
            "pc": f"{UI_ICONS['console']} HOST CONSOLE",
            "feeds": f"{UI_ICONS['robot']} AI & CVE RADAR",
            "chill": f"{UI_ICONS['chat']} STANDUP & VAULT",
        },
    },
    "community": {
        "key": "community",
        "label": "Community Hangout",
        "guild_name": "Genesis Community Hub",
        "accent_color": 0x8B5CF6,
        "secondary_color": 0x38BDF8,
        "tagline_en": "Friendly community lounge with onboarding verification, private support tickets, live game trackers, and curated drops.",
        "tagline_th": "คอมมูนิตี้อบอุ่นพร้อมระบบยืนยันตัวตน เปิดตั๋วช่วยเหลือ บอร์ดเกมสด และห้องแจกเกมฟรี",
        "categories": {
            "stats": f"{UI_ICONS['stats']} SERVER PULSE",
            "start": f"{UI_ICONS['wave']} WELCOME DESK",
            "spts": f"{UI_ICONS['swords']} SPTS CORNER",
            "roblox": f"{UI_ICONS['roblox']} ROBLOX & MUMU",
            "pc": f"{UI_ICONS['pc']} TECH DECK",
            "feeds": f"{UI_ICONS['gift']} NEWS & FREEBIES",
            "chill": f"{UI_ICONS['chill']} LOUNGE & VOICE",
        },
    },
}


def get_theme_preset(theme: str | None = None) -> dict:
    key = str(theme or "casual_gamer").strip().lower()
    return THEME_PRESETS.get(key, THEME_PRESETS["casual_gamer"])


CATEGORY_STATS = THEME_PRESETS["casual_gamer"]["categories"]["stats"]
CATEGORY_START = THEME_PRESETS["casual_gamer"]["categories"]["start"]
CATEGORY_SPTS = THEME_PRESETS["casual_gamer"]["categories"]["spts"]
CATEGORY_ROBLOX = THEME_PRESETS["casual_gamer"]["categories"]["roblox"]
CATEGORY_PC = THEME_PRESETS["casual_gamer"]["categories"]["pc"]
CATEGORY_FEEDS = THEME_PRESETS["casual_gamer"]["categories"]["feeds"]
CATEGORY_CHILL = THEME_PRESETS["casual_gamer"]["categories"]["chill"]

ALL_CATEGORIES = (
    CATEGORY_STATS,
    CATEGORY_START,
    CATEGORY_SPTS,
    CATEGORY_ROBLOX,
    CATEGORY_PC,
    CATEGORY_FEEDS,
    CATEGORY_CHILL,
)

CHANNEL_NAMES: dict[str, str] = {
    "welcome_hub": normalize_discord_channel_name(f"{_txt_icon('wave')}{_DOT_SEP}welcome-hub", 0),
    "command_guide": normalize_discord_channel_name(f"{_txt_icon('guide')}{_DOT_SEP}command-guide", 0),
    "spts_live": normalize_discord_channel_name(f"{_txt_icon('swords')}{_DOT_SEP}spts-live", 0),
    "spts_milestones": normalize_discord_channel_name(f"{_txt_icon('crown')}{_DOT_SEP}spts-milestones", 0),
    "spts_alerts": normalize_discord_channel_name(f"{_txt_icon('siren')}{_DOT_SEP}spts-alerts", 0),
    "warnetopia_live": normalize_discord_channel_name(f"{_txt_icon('shop')}{_DOT_SEP}warnetopia-live", 0),
    "delta_key": normalize_discord_channel_name(f"{_txt_icon('key')}{_DOT_SEP}delta-key-hub", 0),
    "roblox_alerts": normalize_discord_channel_name(f"{_txt_icon('wrench')}{_DOT_SEP}mumu-recovery", 0),
    "pc_console": normalize_discord_channel_name(f"{_txt_icon('console')}{_DOT_SEP}pc-console", 0),
    "pc_alerts": normalize_discord_channel_name(f"{_txt_icon('warn')}{_DOT_SEP}pc-alerts", 0),
    "free_games": normalize_discord_channel_name(f"{_txt_icon('gift')}{_DOT_SEP}free-games", 0),
    "google_ai_radar": normalize_discord_channel_name(f"{_txt_icon('start')}{_DOT_SEP}google-ai-radar", 0),
    "tech_and_ai": normalize_discord_channel_name(f"{_txt_icon('robot')}{_DOT_SEP}tech-and-ai", 0),
    "world_pulse": normalize_discord_channel_name(f"{_txt_icon('globe')}{_DOT_SEP}world-pulse", 0),
    "chill_chat": normalize_discord_channel_name(f"{_txt_icon('chat')}{_DOT_SEP}chill-chat", 0),
    "clips_media": normalize_discord_channel_name(f"{_txt_icon('media')}{_DOT_SEP}clips-media", 0),
    "my_vault": normalize_discord_channel_name(f"{_txt_icon('vault')}{_DOT_SEP}my-vault", 0),
    "voice_lobby": f"{UI_ICONS['headphones']} Lobby",
    "voice_squad": f"{UI_ICONS['roblox']} Squad Gaming",
    "voice_music": f"{UI_ICONS['music']} Music Lounge",
    "voice_afk": f"{UI_ICONS['sleep']} AFK",
}

HUD_V5_PREFIXES = (
    f"{UI_ICONS['pc']} PC:",
    f"{UI_ICONS['phone']} MuMu:",
    f"{UI_ICONS['swords']} SPTS:",
    f"{UI_ICONS['key']} Key:",
)

ROLE_DEFINITIONS: list[dict] = [
    {"key": "owner", "name": "Owner", "color": 0xF59E0B, "hoist": True, "mentionable": True, "self_assign": False},
    {"key": "core", "name": "Genesis Core", "color": 0x06B6D4, "hoist": True, "mentionable": True, "self_assign": False},
    {"key": "music", "name": "Music Bot", "color": 0x8B5CF6, "hoist": True, "mentionable": True, "self_assign": False},
    {"key": "member", "name": "Member", "color": 0x34D399, "hoist": False, "mentionable": False, "self_assign": False},
    {"key": "ping_roblox", "name": "Roblox Ping", "color": 0x38BDF8, "hoist": False, "mentionable": True, "self_assign": True},
    {"key": "ping_pc", "name": "PC Alerts", "color": 0xEF4444, "hoist": False, "mentionable": True, "self_assign": True},
    {"key": "ping_games", "name": "Free Games", "color": 0x10B981, "hoist": False, "mentionable": True, "self_assign": True},
    {"key": "ping_ai", "name": "AI & Tech", "color": 0x6366F1, "hoist": False, "mentionable": True, "self_assign": True},
    {"key": "ping_squad", "name": "Squad", "color": 0xF97316, "hoist": False, "mentionable": True, "self_assign": True},
]

SELF_ROLE_KEYS = ("ping_roblox", "ping_pc", "ping_games", "ping_ai", "ping_squad")

CHANNEL_TOPICS: dict[str, str] = {
    "welcome-hub": "Start here: server map, quick overview, and pick your ping roles | เริ่มต้นที่นี่: แผนที่เซิร์ฟเวอร์และเลือกยศแจ้งเตือน",
    "command-guide": "Slash commands, custom macros, and active news feeds | รวมคำสั่ง Slash Commands มาโครส่วนตัว และแหล่งข่าวทั้งหมด",
    "spts-live": "Live SPTS telemetry deck synced from MuMu ADB (stats, rates, quest, ETA) | แดชบอร์ด SPTS สดจาก MuMu ADB (สเตตัส เรท เควสต์ ETA)",
    "spts-milestones": "SPTS Rank Up, Hero Rep 22-tier promotions, Zone Unlocks, PowerSense, x2 Skill Speed, PvP Session Summaries & Daily Recaps | อัปเดต Rank Up ยศฮีโร่ 22 ระดับ ปลดล็อกโซน PowerSense x2 Skill Speed สรุป PvP และรีแคปรายวัน",
    "spts-alerts": "Critical SPTS in-game incidents: Death Forensics, Update Guard, Watchdog Stalls, Script Heartbeat Dead | แจ้งเตือนวิกฤต SPTS: วิเคราะห์การตาย Update Guard Watchdog ค้าง และสคริปต์หยุดทำงาน",
    "warnetopia-live": "Live Warnetopia shop & crafting status from MuMu ADB | สถานะร้าน Warnetopia และล็อกคราฟต์สดจาก MuMu ADB",
    "delta-key-hub": "Delta Key countdown timer, renew tips, and ADB key paste bay | นับถอยหลัง Delta Key วิธีต่ออายุ และวางคีย์ผ่าน ADB",
    "mumu-recovery": "MuMu crashes, Error 277 reconnects, and Watchdog RESOLVED recoveries | แจ้งเตือน MuMu ล่ม Error 277 และสถานะกู้คืนอัตโนมัติ (Watchdog RESOLVED)",
    "pc-console": "Clean PC control panel: RAM Boost, MuMu Fleet, deep clean, and screenshots | แผงควบคุมพีซี: เคลียร์แรม ดูจอ MuMu ล้างขยะ และแคปจอ",
    "pc-alerts": "System alerts for RAM spikes, VM disk warnings, drift, and auto-clean | แจ้งเตือนระบบเครื่อง แรมเต็ม ดิสก์ VM และล้างขยะอัตโนมัติ",
    "free-games": "100% off Epic Games and PC giveaway drops | แจ้งเตือนเกมแจกฟรี 100% บน Epic Games และ PC",
    "google-ai-radar": "Official Google AI, Gemini models, DeepMind, and Antigravity updates | เรดาร์ข่าว Google AI โมเดล Gemini และอัปเดต Antigravity",
    "tech-and-ai": "Combined AI papers, GitHub trending, Hacker News, and cyber CVE radar | รวมเปเปอร์ AI โปรเจกต์ฮิต GitHub ข่าวเทค และ CVE",
    "world-pulse": "World news, Bangkok weather, crypto/FX rates, and GitHub pulse | ข่าวโลก อากาศกรุงเทพ คริปโต/ค่าเงิน และกิจกรรม GitHub",
    "chill-chat": "General chat, squad banter, and casual hangout | ห้องแชททั่วไปและคุยเล่น",
    "clips-media": "Screenshots, game clips, highlights, and memes | คลังคลิป ไฮไลต์ ภาพหน้าจอ และมีม",
    "my-vault": "Personal notes & dropzone: paste links/files or use /log to archive | คลังโน้ตส่วนตัว วางข้อความหรือไฟล์เพื่อเก็บเข้า Vault อัตโนมัติ",
}


# --- Helpers ---
def _utc_iso_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


def _format_uptime(seconds: int) -> str:
    days, rem = divmod(max(0, int(seconds)), 86400)
    hours, rem = divmod(rem, 3600)
    minutes, _ = divmod(rem, 60)
    if days > 0:
        return f"{days}d {hours}h {minutes}m"
    if hours > 0:
        return f"{hours}h {minutes}m"
    return f"{minutes}m"


def _ch_mention(channel_map: dict, key: str, fallback: str) -> str:
    cid = str(channel_map.get(key, "") or "").strip()
    return f"<#{cid}>" if cid else f"`#{fallback}`"


def _ansi_block(lines: list[str]) -> str:
    return "```ansi\n" + "\n".join(lines) + "\n```"


def _emoji(name: str) -> dict:
    return {"name": UI_ICONS[name]}


# --- [00] LIVE STATUS Voice HUD ---
def format_v5_hud_channel_names(
    metrics: dict | None = None,
    mumu_health: dict | None = None,
    spts_snap: dict | None = None,
    key_snap: dict | None = None,
    hud_preset: str = "default",
) -> list[str]:
    m = metrics if isinstance(metrics, dict) else {}
    mh = mumu_health if isinstance(mumu_health, dict) else {}
    sp = spts_snap if isinstance(spts_snap, dict) else {}
    ks = key_snap if isinstance(key_snap, dict) else {}
    preset = str(hud_preset or "default").strip().lower()
    if preset not in HUD_PRESETS:
        preset = "default"

    cpu_pct = round(float(m.get("cpu", {}).get("total_percent", 0.0)))
    ram = m.get("ram", {})
    ram_used = float(ram.get("used_gb", 0.0))
    ram_total = float(ram.get("total_gb", 0.0))

    mumu_count = int(mh.get("count", 0))
    ping_ms = round(float(m.get("network", {}).get("roblox_ping_ms", 0.0)))

    if sp.get("online"):
        hud_rate = str(sp.get("spts_hud_rate_str") or "").strip()
        if not hud_rate:
            hud_rate = f"{sp.get('fs_hr', '0')}/h"
        spts_str = f"{UI_ICONS['swords']} SPTS: {hud_rate}"
        rank_name = str(sp.get("rank") or "Unknown").strip()[:40]
        rank_str = f"{UI_ICONS['crown']} Rank: {rank_name}"
    else:
        spts_str = f"{UI_ICONS['swords']} SPTS: OFFLINE"
        rank_str = f"{UI_ICONS['crown']} Rank: OFFLINE"

    if ks.get("tracked"):
        state = str(ks.get("state", "armed")).upper()
        if state == "EXPIRED":
            key_str = f"{UI_ICONS['red']} Key: EXPIRED"
        else:
            key_str = f"{UI_ICONS['key']} Key: {ks.get('short_text', format_remaining_short(ks.get('remaining_sec')))}"
    else:
        key_str = f"{UI_ICONS['white']} Key: Untracked"

    pc_str = f"{UI_ICONS['pc']} PC: {cpu_pct}% {_MID_DOT} {ram_used:.0f}/{ram_total:.0f}G"
    mumu_str = f"{UI_ICONS['phone']} MuMu: {mumu_count} ON {_MID_DOT} {ping_ms}ms"
    mumu_only_str = f"{UI_ICONS['phone']} MuMu: {mumu_count} ON"
    ping_str = f"{UI_ICONS['globe']} Ping: {ping_ms}ms"
    if sp.get("online"):
        status_str = f"{UI_ICONS['green']} Status: GRIND"
    elif mumu_count > 0:
        status_str = f"{UI_ICONS['yellow']} Status: MUMU"
    else:
        status_str = f"{UI_ICONS['white']} Status: IDLE"

    if preset == "grinder":
        slots = [spts_str, rank_str, key_str, pc_str]
    elif preset == "host_ops":
        slots = [pc_str, ping_str, mumu_only_str, key_str]
    elif preset == "minimal":
        slots = [pc_str, spts_str, key_str, status_str]
    else:
        slots = [pc_str, mumu_str, spts_str, key_str]

    return [slot[:100] for slot in slots]


# --- [01] START HERE ---
def build_welcome_hub_payload(
    roles_map: dict | None = None,
    channel_map: dict | None = None,
    lang: str | None = "dual",
    theme: str | None = None,
) -> dict:
    mode = normalize_lang(lang)
    preset = get_theme_preset(theme)
    cats = preset["categories"]
    rm = roles_map if isinstance(roles_map, dict) else {}
    cm = channel_map if isinstance(channel_map, dict) else {}

    core_mention = f"<@&{rm['core']}>" if rm.get("core") else "`Genesis Core`"
    music_mention = f"<@&{rm['music']}>" if rm.get("music") else "`Music Bot`"

    server_map_lines = [
        f"**{cats['stats']}** - Real-time PC, MuMu, SPTS, and Delta Key counters",
        f"**{cats['start']}** - {_ch_mention(cm, 'welcome_hub', 'welcome-hub')} | {_ch_mention(cm, 'command_guide', 'command-guide')}",
        f"**{cats['spts']}** - {_ch_mention(cm, 'spts_live', 'spts-live')} | {_ch_mention(cm, 'spts_milestones', 'spts-milestones')} | {_ch_mention(cm, 'spts_alerts', 'spts-alerts')}",
        f"**{cats['roblox']}** - {_ch_mention(cm, 'warnetopia_live', 'warnetopia-live')} | {_ch_mention(cm, 'delta_key', 'delta-key-hub')} | {_ch_mention(cm, 'roblox_alerts', 'mumu-recovery')}",
        f"**{cats['pc']}** - {_ch_mention(cm, 'pc_console', 'pc-console')} | {_ch_mention(cm, 'pc_alerts', 'pc-alerts')}",
        f"**{cats['feeds']}** - {_ch_mention(cm, 'free_games', 'free-games')} | {_ch_mention(cm, 'google_ai_radar', 'google-ai-radar')} | {_ch_mention(cm, 'tech_and_ai', 'tech-and-ai')} | {_ch_mention(cm, 'world_pulse', 'world-pulse')}",
        f"**{cats['chill']}** - {_ch_mention(cm, 'chill_chat', 'chill-chat')} | {_ch_mention(cm, 'clips_media', 'clips-media')} | {_ch_mention(cm, 'my_vault', 'my-vault')}",
    ]

    ansi_header = _ansi_block(
        [
            f"\x1b[36m{preset['guild_name'].upper()} v5.5\x1b[0m  |  \x1b[32mSTATUS: ONLINE\x1b[0m",
            f"Theme : {preset['label']} ({preset['key']}) | Ephemeral-First Controls",
            "Bots  : Genesis Core (Telemetry/ADB) + Jockie Music (Audio)",
        ]
    )

    guild_label = str(preset["guild_name"])
    embed = {
        "title": f"{UI_ICONS['wave']} {tr(mode, f'{guild_label.upper()} v5.5', f'ยินดีต้อนรับสู่ {guild_label} v5.5')}",
        "description": (
            ansi_header
            + "\n"
            + tr_block(
                mode,
                f"{preset['tagline_en']} All board responses are private (ephemeral) so channels stay spotless.",
                f"{preset['tagline_th']} ข้อความตอบกลับจะเป็นแบบส่วนตัว (Ephemeral) เพื่อไม่ให้ห้องรก",
            )
        ),
        "color": int(preset["accent_color"]),
        "fields": [
            {
                "name": tr(mode, "Server Map (7 Sections)", "แผนที่เซิร์ฟเวอร์ (7 หมวด)"),
                "value": "\n".join(server_map_lines)[:1020],
                "inline": False,
            },
            {
                "name": tr(mode, "Companion Bots", "บอทประจำเซิร์ฟเวอร์"),
                "value": (
                    f"{core_mention} - Live telemetry, ADB 2-way bridge, PNG charts, smart alert router\n"
                    f"{music_mention} - Jockie Music ready for voice rooms (`Music Lounge`)"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Onboarding & Self-Roles", "ยืนยันตัวตนและเลือกยศแจ้งเตือน"),
                "value": tr(
                    mode,
                    "Click **Verify Member** for access, **Open Support Ticket** for a private thread, or pick ping roles below.",
                    "กด **Verify Member** เพื่อรับยศ Member กด **Open Support Ticket** เพื่อเปิดห้องส่วนตัว หรือเลือกยศแจ้งเตือนด้านล่าง",
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"{preset['guild_name']} | v5.5 (Topology v{TOPOLOGY_VERSION}) | Theme: {preset['key']} | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    role_options = [
        {"label": "Roblox Ping", "value": "ping_roblox", "description": "MuMu crashes, script stalls, milestones", "emoji": _emoji("roblox")},
        {"label": "PC Alerts", "value": "ping_pc", "description": "RAM spikes, VM disk warnings, drift alerts", "emoji": _emoji("warn")},
        {"label": "Free Games", "value": "ping_games", "description": "Epic Games & 100%-off PC drops", "emoji": _emoji("gift")},
        {"label": "AI & Tech", "value": "ping_ai", "description": "Gemini, Antigravity, GitHub & CVE updates", "emoji": _emoji("robot")},
        {"label": "Squad", "value": "ping_squad", "description": "Squad gaming sessions and voice pings", "emoji": _emoji("headphones")},
    ]

    components = [
        {
            "type": 1,
            "components": [
                {
                    "type": 3,
                    "custom_id": "sel:self_roles",
                    "placeholder": tr(mode, "Pick your ping roles...", "เลือกยศแจ้งเตือนของคุณ...")[:100],
                    "min_values": 0,
                    "max_values": 5,
                    "options": role_options,
                }
            ],
        },
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": tr(mode, "Verify Member", "ยืนยันตัวตน"), "custom_id": "cmd:verify_member", "emoji": _emoji("shield")},
                {"type": 2, "style": 1, "label": tr(mode, "Open Support Ticket", "เปิดตั๋วช่วยเหลือ"), "custom_id": "cmd:open_ticket", "emoji": _emoji("chat")},
                {"type": 2, "style": 2, "label": tr(mode, "Command Guide", "คู่มือคำสั่ง"), "custom_id": "cmd:wall", "emoji": _emoji("guide")},
                {"type": 2, "style": 2, "label": tr(mode, "Export Blueprint", "ส่งออกพิมพ์เขียว"), "custom_id": "cmd:server_blueprint", "emoji": _emoji("doc")},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:welcome", "emoji": _emoji("globe")},
            ],
        },
    ]
    return {"embeds": [embed], "components": components}


def build_command_guide_payload(
    slash_commands: list[dict],
    custom_cmds: list[dict],
    feeds: dict,
    lang: str | None = "dual",
) -> dict:
    mode = normalize_lang(lang)
    grouped: dict[str, list[str]] = {}
    for cmd in slash_commands:
        grp = tr(mode, str(cmd.get("_group_en", "General")), str(cmd.get("_group_th", "ทั่วไป")))
        opts = cmd.get("options") or []
        opt_str = " ".join(f"[{o['name']}]" if not o.get("required") else f"<{o['name']}>" for o in opts)
        sig = f"`/{cmd['name']}{' ' + opt_str if opt_str else ''}`"
        desc = tr(mode, str(cmd.get("description", "")), str(cmd.get("_desc_th", cmd.get("description", ""))))
        grouped.setdefault(grp, []).append(f"{sig} - {desc}")

    directory_fields = [
        {"name": grp_name, "value": "\n".join(lines)[:1020], "inline": False}
        for grp_name, lines in grouped.items()
    ]

    embed_directory = {
        "title": f"{UI_ICONS['guide']} {tr(mode, 'COMMAND DIRECTORY', 'คู่มือคำสั่งทั้งหมด')}",
        "description": tr_block(
            mode,
            "Type `/` in any channel to trigger autocomplete. Responses are ephemeral (only you see them) so boards stay clean.",
            "พิมพ์ `/` ในช่องไหนก็ได้เพื่อดูรายการคำสั่ง ข้อความตอบกลับจะเป็นแบบส่วนตัวเพื่อไม่ให้บอร์ดรก",
        ),
        "color": 0x06B6D4,
        "fields": directory_fields[:25],
        "footer": {"text": f"Slash Commands: {len(slash_commands)} | v5.5 (Topology v{TOPOLOGY_VERSION}) | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    custom_lines = [
        f"- `/run name:{c['name']}` - {c.get('description', 'Custom macro')}"
        for c in (custom_cmds or [])[:15]
    ]
    custom_val = (
        "\n".join(custom_lines)
        if custom_lines
        else tr(
            mode,
            "No custom macros saved yet. Click **New Macro** below or use `/cmd-add`.",
            "ยังไม่มีคำสั่งลัดส่วนตัว กดปุ่ม **New Macro** ด้านล่างหรือใช้ `/cmd-add` ได้เลย",
        )
    )

    feed_lines: list[str] = []
    safe_feeds = feeds if isinstance(feeds, dict) else {}
    for cat in VALID_FEED_CATEGORIES:
        names = [str(f.get("name", "")) for f in safe_feeds.get(cat, []) if f.get("enabled", True)]
        feed_lines.append(f"`{cat.upper()}` ({len(names)}): {', '.join(names) if names else 'None'}")

    embed_dynamic = {
        "title": f"{UI_ICONS['wrench']} {tr(mode, 'CUSTOM MACROS & ACTIVE FEEDS', 'มาโครส่วนตัวและแหล่งข่าวที่เปิดอยู่')}",
        "color": 0x8B5CF6,
        "fields": [
            {
                "name": tr(mode, f"Custom Macros ({len(custom_cmds or [])})", f"มาโครส่วนตัว ({len(custom_cmds or [])})"),
                "value": custom_val[:1020],
                "inline": False,
            },
            {
                "name": tr(mode, "Active News Feeds (/feed-add & /feed-remove)", "แหล่งข่าวที่ใช้งาน (/feed-add, /feed-remove)"),
                "value": "\n".join(feed_lines)[:1020],
                "inline": False,
            },
        ],
        "footer": {"text": f"{GUILD_HUB_NAME} | Host: {socket.gethostname()}"},
        "timestamp": _utc_iso_now(),
    }

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": tr(mode, "New Macro", "สร้างมาโคร"), "custom_id": "cmd:macro_add_modal", "emoji": _emoji("plus")},
                {"type": 2, "style": 1, "label": tr(mode, "Export Blueprint", "ส่งออกพิมพ์เขียว"), "custom_id": "cmd:server_blueprint", "emoji": _emoji("doc")},
                {"type": 2, "style": 2, "label": tr(mode, "List Feeds", "ดูแหล่งข่าว"), "custom_id": "cmd:feeds_list", "emoji": _emoji("feeds")},
                {"type": 2, "style": 2, "label": tr(mode, "Sync All Feeds", "อัปเดตข่าว"), "custom_id": "cmd:sync_intel", "emoji": _emoji("sync")},
            ],
        },
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Refresh Guide", "รีเฟรชคู่มือ"), "custom_id": "cmd:wall_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "PC Console", "แผงพีซี"), "custom_id": "cmd:pc_console", "emoji": _emoji("console")},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:wall", "emoji": _emoji("globe")},
            ],
        },
    ]
    return {"embeds": [embed_directory, embed_dynamic], "components": components}


# --- [02] ROBLOX ARCADE ---
def build_spts_chart_components(
    active_stat: str,
    active_hours: int,
    lang: str = "dual",
) -> list[dict]:
    _ = normalize_lang(lang)
    valid_stats = ("bt", "fs", "pp", "tp", "tokens", "shards")
    stat = str(active_stat or "tp").strip().lower()
    if stat not in valid_stats:
        stat = "tp"
    try:
        hours = int(active_hours)
    except (TypeError, ValueError):
        hours = 24
    if hours not in (6, 24, 168):
        hours = 24

    def _stat_btn(key: str, label: str, icon: str) -> dict:
        return {
            "type": 2,
            "style": 1 if stat == key else 2,
            "label": label,
            "custom_id": f"cmd:spts_chart:{key}:{hours}",
            "emoji": _emoji(icon),
        }

    def _tf_btn(h_val: int, label: str) -> dict:
        return {
            "type": 2,
            "style": 1 if hours == h_val else 2,
            "label": label,
            "custom_id": f"cmd:spts_chart:{stat}:{h_val}",
            "emoji": _emoji("clock"),
        }

    row1 = [
        _stat_btn("bt", "BT", "shield"),
        _stat_btn("fs", "FS", "swords"),
        _stat_btn("pp", "PP", "start"),
        _stat_btn("tp", "TP", "crown"),
        _stat_btn("tokens", "Tokens", "star"),
    ]
    row2 = [
        _stat_btn("shards", "Shards", "fire"),
        _tf_btn(6, "6h"),
        _tf_btn(24, "24h"),
        _tf_btn(168, "7d"),
    ]
    return [
        {"type": 1, "components": row1},
        {"type": 1, "components": row2},
    ]


def _build_milestone_calendar_lines(milestones: dict, now_ts: float) -> list[str]:
    if not isinstance(milestones, dict) or not milestones:
        return []
    candidates: list[tuple[float, str]] = []

    def _add(label: object, eta_raw: object) -> None:
        if eta_raw is None or isinstance(eta_raw, bool):
            return
        try:
            eta_sec = float(eta_raw)  # type: ignore[arg-type]
        except (TypeError, ValueError):
            return
        if not math.isfinite(eta_sec) or eta_sec <= 0:
            return
        lbl = str(label or "").strip()[:44]
        if not lbl:
            return
        epoch = int(now_ts + eta_sec)
        candidates.append((eta_sec, f"- `{lbl}`: <t:{epoch}:R>"))

    _add(milestones.get("quest_label") or "Quest", milestones.get("quest_eta_sec"))
    _add(milestones.get("next_jump_label") or "Next Jump", milestones.get("next_jump_eta_sec"))
    _add(milestones.get("token_roi_label") or "Token ROI", milestones.get("token_roi_eta_sec"))
    _add(milestones.get("next_rank_label") or "Next Rank", milestones.get("next_rank_eta_sec"))
    _add("x2 Skill Speed (TC)", milestones.get("x2_tc_eta_sec"))

    candidates.sort(key=lambda pair: pair[0])
    return [line for _, line in candidates[:5]]


def _build_spts_instance_options(
    mumu_devices: list[dict] | None,
    selected_instance: int | None,
) -> list[dict]:
    opts: list[dict] = [
        {
            "label": "Auto (First Online)",
            "value": "auto",
            "description": "Automatically track the first active MuMu instance",
            "default": selected_instance is None,
            "emoji": _emoji("bolt"),
        }
    ]
    seen: set[int] = set()
    for dev in (mumu_devices or [])[:10]:
        if not isinstance(dev, dict):
            continue
        raw_idx = dev.get("index") or dev.get("instance_index")
        if raw_idx is None or isinstance(raw_idx, bool):
            continue
        try:
            idx = int(raw_idx)
        except (TypeError, ValueError):
            continue
        if idx < 1 or idx > 10 or idx in seen:
            continue
        seen.add(idx)
        username = str(dev.get("username") or "").strip()
        presence = str(dev.get("presence_status") or "Online").strip()
        label_parts = [f"Slot #{idx}"]
        if username:
            label_parts.append(username)
        else:
            label_parts.append(presence)
        label = " - ".join(label_parts)[:100]
        game = str(dev.get("active_game") or dev.get("target_game") or "").strip()
        desc = f"{presence}" + (f" | {game}" if game else "")
        opts.append(
            {
                "label": label,
                "value": str(idx),
                "description": desc[:100],
                "default": selected_instance == idx,
                "emoji": _emoji("phone"),
            }
        )
    if selected_instance is not None and 1 <= selected_instance <= 10 and selected_instance not in seen and len(opts) < 11:
        opts.append(
            {
                "label": f"Slot #{selected_instance} (Offline)",
                "value": str(selected_instance),
                "description": "Saved target slot (currently offline)",
                "default": True,
                "emoji": _emoji("phone"),
            }
        )
    return opts


def build_spts_board_payload(
    snap: dict | None,
    lang: str | None = "dual",
    mumu_devices: list[dict] | None = None,
    selected_instance: int | None = None,
    now_ts: float | None = None,
) -> dict:
    mode = normalize_lang(lang)
    s = snap if isinstance(snap, dict) else {}
    online = bool(s.get("online"))
    key = s.get("delta_key", {}) if isinstance(s.get("delta_key"), dict) else {}
    pct = float(s.get("progress_pct", 0.0) or 0.0)
    bar = build_ansi_bar(pct, width=10)

    if online:
        status_ansi = "\x1b[32mONLINE\x1b[0m"
        status_pill = f"{UI_ICONS['green']} ONLINE"
        color = 0x10B981
    else:
        status_ansi = "\x1b[31mOFFLINE\x1b[0m"
        status_pill = f"{UI_ICONS['red']} OFFLINE"
        color = 0x64748B

    wd_status = str(s.get("watchdog_status") or "OFFLINE")
    wd_color = "\x1b[32m" if wd_status.upper() == "OK" else "\x1b[33m"
    if s.get("update_guard_paused"):
        status_pill = f"{UI_ICONS['yellow']} UPDATE GUARD"
        color = 0xF59E0B

    next_rank = s.get("next_rank") if isinstance(s.get("next_rank"), dict) else {}
    hero_opp = s.get("hero_opp") if isinstance(s.get("hero_opp"), dict) else {}
    eff = s.get("efficiency") if isinstance(s.get("efficiency"), dict) else {}
    eff_ratio = eff.get("ratio_pct")
    eff_suffix = ""
    if isinstance(eff_ratio, (int, float)) and not isinstance(eff_ratio, bool) and math.isfinite(eff_ratio) and eff_ratio > 0:
        eff_suffix = f"  |  EFF {eff_ratio:.1f}% (cal)" if eff.get("calibrated") else f"  |  EFF {eff_ratio:.1f}%"

    flight_lines = [
        f"LINK : {status_ansi}  |  VER: {s.get('version', 'offline')}  |  WD: {wd_color}{wd_status}\x1b[0m",
        f"RANK : \x1b[36m{s.get('rank', 'Offline')}\x1b[0m  |  MODE: {s.get('mode', 'Idle')}",
        f"ZONE : {s.get('zone', '-')}  |  ACT : {s.get('doing', '-')}",
        f"PERF : {s.get('fps', 0)} FPS  |  RAM {s.get('ram_mb', 0)} MB  |  REM {s.get('remotes_min', 0)}/m{eff_suffix}",
        f"QUEST: {bar}",
    ]
    brain = s.get("brain_decision") if isinstance(s.get("brain_decision"), dict) else {}
    brain_rationale = str(brain.get("rationale") or "").strip()
    if brain_rationale and str(brain.get("kind") or "").strip().upper() != "IDLE":
        brain_prefix = "[SUPER] " if bool(brain.get("super_domino")) else ""
        flight_lines.append(f"BRAIN: {(brain_prefix + brain_rationale)[:64]}")

    key_exp = int(key.get("expires_at") or 0)
    if key.get("tracked") and key_exp > 0:
        key_line = f"`{str(key.get('state', 'armed')).upper()}` - expires <t:{key_exp}:R>"
    else:
        key_line = "`UNTRACKED`"

    yields = s.get("top_yields") if isinstance(s.get("top_yields"), list) else []
    yields_text = "\n".join(f"- {y}" for y in yields[:3]) if yields else tr(mode, "No blitz yield data yet.", "ยังไม่มีข้อมูล Blitz Yield")

    stealth_badge = f"{UI_ICONS['shield']} STEALTH ON" if s.get("stealth") else f"{UI_ICONS['white']} STEALTH OFF"
    x2_owned = bool(s.get("x2_owned"))
    x2_shortfall = int(s.get("x2_shortfall", 0) or 0)
    x2_badge = "OWNED" if x2_owned else (f"NEED {x2_shortfall}" if x2_shortfall > 0 else "READY")

    quest_bp_lines = [
        f"Quest: `{s.get('active_quest', 'None')}` | ETA: `{s.get('eta_text', '-')}`",
        f"Next BP: `{s.get('next_bp', '-')}`",
    ]
    nr_nick = str(next_rank.get("nickname") or "").strip()
    nr_req_min = int(next_rank.get("alive_req_min", 0) or 0)
    if nr_nick and nr_req_min > 0:
        nr_rem_min = int(next_rank.get("alive_rem_min", 0) or 0)
        nr_pct_str = format_pct(next_rank.get("alive_pct", 0.0))
        if nr_rem_min <= 0:
            quest_bp_lines.append(f"Next Rank: `{nr_nick}` ({nr_pct_str} | Alive `READY`)")
        else:
            rem_txt = format_remaining_short(nr_rem_min * 60)
            quest_bp_lines.append(f"Next Rank: `{nr_nick}` ({nr_pct_str} | Alive `{rem_txt}` left)")

    partial_multi = s.get("partial_multi") if isinstance(s.get("partial_multi"), dict) else {}
    if partial_multi:
        try:
            pm_pct = max(0.0, min(100.0, float(partial_multi.get("paid_pct") or 0.0)))
        except (TypeError, ValueError):
            pm_pct = 0.0
        try:
            pm_paid = float(partial_multi.get("paid") or 0.0)
        except (TypeError, ValueError):
            pm_paid = 0.0
        try:
            pm_eff = float(partial_multi.get("effective_multi") or 0.0)
        except (TypeError, ValueError):
            pm_eff = 0.0
        if pm_pct > 0 or (pm_eff > 0 and pm_paid > 0):
            pm_stat = str(partial_multi.get("stat") or "STAT").strip()[:8] or "STAT"
            quest_bp_lines.append(
                f"Partial-Pay ({pm_stat}): `{pm_pct:.1f}% paid -> x{format_short_num(pm_eff)}`"
            )

    badges_lines = [
        f"Guardian: `M1 {s.get('guardian_m1', 'Off')}` / `M2 {s.get('guardian_m2', 'Off')}`",
        f"PowerSense: `{s.get('power_sense', 'Off')}` | Deaths: `{s.get('deaths', 0)}`",
        f"TimeCoins: `{s.get('time_coins', '0')}` (x2: `{x2_badge}`)",
    ]
    rep_tier = int(s.get("rep_tier", 0) or 0)
    rep_bonus_pct = int(s.get("rep_bonus_pct", 0) or 0)
    rep_title = str(s.get("rep_title") or "").strip()
    rep_next_title = str(s.get("rep_next_title") or "").strip()
    rep_needed = max(0, int(s.get("rep_needed", 0) or 0))
    if rep_tier > 0 or rep_title:
        rep_label = rep_title or f"Tier {rep_tier}"
        rep_details: list[str] = []
        if rep_tier > 0:
            rep_details.append(f"T{rep_tier}/22")
        if rep_bonus_pct > 0:
            rep_details.append(f"+{rep_bonus_pct}%")
        meta_head = ", ".join(rep_details)
        if rep_next_title and rep_needed > 0:
            rep_next = f" | Next: {rep_next_title} -{rep_needed}"
        elif rep_next_title:
            rep_next = f" | Next: {rep_next_title}"
        else:
            rep_next = ""
        if meta_head or rep_next:
            badges_lines.append(f"Rep: `{rep_label} ({meta_head}{rep_next})`")
        else:
            badges_lines.append(f"Rep: `{rep_label}`")
    ho_state = str(hero_opp.get("state") or "").strip().upper()
    if ho_state:
        if ho_state == "STANDBY_RANK":
            wait_rank = str(hero_opp.get("waiting_rank") or "").strip() or "Rank"
            hero_badge = f"STANDBY (Wait {wait_rank})"
        elif ho_state == "MAX_TIER":
            ho_tier = int(hero_opp.get("tier", 0) or 0)
            max_label = rep_title.upper() if rep_title else (f"TIER {ho_tier}" if ho_tier > 0 else "MAX TIER")
            hero_badge = f"{max_label} (+{int(hero_opp.get('bonus_pct', 0) or 0)}%)"
        elif ho_state == "ARMED":
            hero_badge = f"ARMED (T{int(hero_opp.get('tier', 0) or 0)}/{int(hero_opp.get('target_tier', 10) or 10)})"
        elif ho_state == "ACTIVE":
            hero_badge = "ACTIVE"
        else:
            hero_badge = "OFF"
        badges_lines.append(f"Hero Opp: `{hero_badge}`")
    hero_grind = s.get("hero_grind") if isinstance(s.get("hero_grind"), dict) else {}
    if hero_grind:
        try:
            hg_rep_hr = max(0, int(hero_grind.get("rep_per_hr") or 0))
        except (TypeError, ValueError):
            hg_rep_hr = 0
        try:
            hg_kills_1h = max(0, int(hero_grind.get("kills_1h") or 0))
        except (TypeError, ValueError):
            hg_kills_1h = 0
        hg_hop = str(hero_grind.get("hop_state") or "").strip().upper()[:20]
        if hg_rep_hr > 0 or hg_kills_1h > 0 or hg_hop not in ("", "IDLE"):
            try:
                hg_target = max(0, int(hero_grind.get("target_tier") or 0))
            except (TypeError, ValueError):
                hg_target = 0
            try:
                hg_pool = max(0, int(hero_grind.get("pool_size") or 0))
            except (TypeError, ValueError):
                hg_pool = 0
            hg_eta = str(hero_grind.get("eta_text") or "").strip()[:24] or "-"
            hg_db = " [DB]" if hero_grind.get("idle_dumbbell") else ""
            badges_lines.append(
                f"Hero Grind: `+{hg_rep_hr}/h | {hg_kills_1h}k(1h) | ETA T{hg_target}: {hg_eta} | Pool:{hg_pool}{hg_db}`"
            )
    badges_lines.append(f"Delta Key: {key_line}")
    alive_ins = s.get("alive_insurance") if isinstance(s.get("alive_insurance"), dict) else {}
    if alive_ins.get("defcon") == 1:
        badges_lines.append("Alive Shield: `DEFCON 1 (PROTECT)`")
    elif alive_ins:
        badges_lines.append("Alive Shield: `DEFCON 2`")
    afps = str(s.get("adaptive_fps_mode") or "").strip()
    if afps and afps.upper() != "OFF":
        badges_lines.append(f"FPS Gear: `{afps[:16]}`")
    nemesis_guard = s.get("nemesis_guard") if isinstance(s.get("nemesis_guard"), dict) else {}
    if nemesis_guard:
        try:
            ng_online = int(nemesis_guard.get("online_count") or 0)
        except (TypeError, ValueError):
            ng_online = 0
        if ng_online > 0:
            badges_lines.append(f"Nemesis: `ALERT ({ng_online} online)`")
        else:
            badges_lines.append(f"Nemesis: `{'GUARD ON' if nemesis_guard.get('guard_enabled') else 'OFF'}`")
    ms_jf_pacing = s.get("ms_jf_pacing") if isinstance(s.get("ms_jf_pacing"), dict) else {}
    if ms_jf_pacing and str(ms_jf_pacing.get("mode") or "").strip():
        badges_lines.append(f"MS/JF Pace: `{str(ms_jf_pacing['mode']).strip()[:16]}`")
    pvp_hunter = s.get("pvp_hunter") if isinstance(s.get("pvp_hunter"), dict) else {}
    if pvp_hunter:
        def _ph_int(key: str) -> int:
            try:
                return max(0, int(pvp_hunter.get(key) or 0))
            except (TypeError, ValueError):
                return 0

        ph_1s = _ph_int("one_shot_kills")
        ph_b = _ph_int("burst_kills")
        ph_ab = _ph_int("aborted_tanks")
        ph_gh = _ph_int("ghost_escapes")
        ph_da = _ph_int("dodge_aborts")
        ph_tc = _ph_int("tank_cache_count")
        ph_tier = str(pvp_hunter.get("active_tier") or "IDLE").strip().upper()[:16] or "IDLE"
        if ph_tier != "IDLE" or (ph_1s + ph_b + ph_ab + ph_gh + ph_da + ph_tc) > 0:
            badges_lines.append(f"Assassin [{ph_tier}]: `1S:{ph_1s} B:{ph_b} Ab:{ph_ab} Gh:{ph_gh} TC:{ph_tc}`")

    milestones = s.get("milestones") if isinstance(s.get("milestones"), dict) else {}
    cal_now = float(now_ts if now_ts is not None else time.time())
    cal_lines = _build_milestone_calendar_lines(milestones, cal_now)

    fields = [
        {
            "name": tr(mode, "Core Stats", "สเตตัสหลัก"),
            "value": (
                f"TP: `{s.get('tp', '0')}` | FS: `{s.get('fs', '0')}` | BT: `{s.get('bt', '0')}`\n"
                f"PP: `{s.get('pp', '0')}` | Tokens: `{s.get('tokens', '0')}` | Shards: `{s.get('shards', '0')}`"
            ),
            "inline": True,
        },
        {
            "name": tr(mode, "Live Rates (/hr)", "เรทฟาร์มสด (/ชม.)"),
            "value": (
                f"Active ({s.get('active_stat', 'FS')}): `{s.get('active_rate_hr', s.get('fs_hr', '0'))}/h`\n"
                f"Kills/hr : `{s.get('kills_hr', '0')}`\n"
                f"Shards/hr: `{s.get('shards_hr', '0')}`"
            ),
            "inline": True,
        },
        {
            "name": tr(mode, "Quest & Breakpoint", "เควสต์และเป้าหมายถัดไป"),
            "value": "\n".join(quest_bp_lines)[:1020],
            "inline": False,
        },
    ]
    if cal_lines:
        fields.append(
            {
                "name": tr(mode, "Milestone Calendar", "ปฏิทินเป้าหมาย"),
                "value": "\n".join(cal_lines)[:1020],
                "inline": False,
            }
        )
    fields.extend(
        [
            {
                "name": tr(mode, "Top Blitz Yields", "จุดฟาร์มคุ้มสุด"),
                "value": yields_text[:1020],
                "inline": True,
            },
            {
                "name": tr(mode, "Badges & Safety", "สถานะเสริมและความปลอดภัย"),
                "value": "\n".join(badges_lines)[:1020],
                "inline": True,
            },
        ]
    )

    slot_tag = f"Slot #{selected_instance}" if selected_instance is not None else "Auto"
    embed = {
        "title": f"{UI_ICONS['swords']} {tr(mode, 'SPTS LIVE FLIGHT DECK', 'ข้อมูลสด SPTS จาก MuMu ADB')}",
        "description": f"**{status_pill}** | {UI_ICONS['crown']} `{s.get('rank', 'Offline')}` | {stealth_badge}\n" + _ansi_block(flight_lines),
        "color": color,
        "fields": fields,
        "footer": {
            "text": f"Slot: {slot_tag} | Serial: {s.get('serial') or 'none'} | Updated: {s.get('updated_at') or 'waiting'} | Lang: {mode.upper()}"
        },
        "timestamp": _utc_iso_now(),
    }

    remote_options = [
        {"label": "Best AFK Farm", "value": "auto_best:best_afk", "description": "Let Genesis pick optimal training/farm config", "emoji": _emoji("star")},
        {"label": "Max Shards Blitz", "value": "auto_best:max_shards", "description": "Switch to maximum shard blitz farm preset", "emoji": _emoji("fire")},
        {"label": "Quest Priority Auto", "value": "set_mode:quest_auto", "description": "Auto-route training by Daily/Main/Weekly/Special quest priority", "emoji": _emoji("bolt")},
        {"label": "Ultra-Stealth AFK", "value": "auto_best:ultra_stealth", "description": "Low-profile remote rate stealth mode", "emoji": _emoji("shield")},
        {"label": "Hero Hunter (PvP)", "value": "auto_best:hero_hunter", "description": "Hunt villains (+Rep), disable prox/crowd hop, High-Pop hop", "emoji": _emoji("swords")},
        {"label": "PvP Rampage (All)", "value": "auto_best:pvp_rampage", "description": "Safe anti-reflect hunt ALL players, disable prox/crowd hop", "emoji": _emoji("siren")},
        {"label": "Train PP (Catch-Up)", "value": "set_mode:train_pp", "description": "Switch active training mode to Psychic Power", "emoji": _emoji("start")},
        {"label": "Train BT (Death-Train)", "value": "set_mode:train_bt", "description": "Switch active training mode to Body Toughness", "emoji": _emoji("swords")},
        {"label": "Toggle Pause / Resume", "value": "toggle_pause", "description": "Pause or resume SPTS autopilot loop", "emoji": _emoji("clock")},
        {"label": "Toggle Extreme AFK", "value": "toggle_extreme_afk", "description": "Toggle low-power extreme AFK throttle", "emoji": _emoji("sleep")},
        {"label": "Run Self-Test + Verify", "value": "run_selftest", "description": "Trigger diagnostic self-test on MuMu", "emoji": _emoji("wrench")},
    ]

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:spts_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "Growth Chart", "กราฟเติบโต"), "custom_id": "cmd:spts_chart", "emoji": _emoji("chart")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu", "emoji": _emoji("camera")},
                {"type": 2, "style": 4, "label": tr(mode, "Recover Roblox", "กู้คืนเกม"), "custom_id": "cmd:recover", "emoji": _emoji("siren")},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:spts", "emoji": _emoji("globe")},
            ],
        },
        {
            "type": 1,
            "components": [
                {
                    "type": 3,
                    "custom_id": "sel:spts_remote",
                    "placeholder": tr(mode, "2-Way Remote Control (writes spts_cmd.json)...", "สั่งงาน SPTS ระยะไกล (ผ่าน ADB)...")[:100],
                    "min_values": 1,
                    "max_values": 1,
                    "options": remote_options,
                }
            ],
        },
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": tr(mode, "Audit & Sync", "ตรวจและซิงก์"), "custom_id": "cmd:spts_audit_sync", "emoji": _emoji("wrench")},
                {"type": 2, "style": 2, "label": tr(mode, "Sync Bridge", "ซิงก์ Bridge"), "custom_id": "cmd:bridge_sync", "emoji": _emoji("sync")},
            ],
        },
        {
            "type": 1,
            "components": [
                {
                    "type": 3,
                    "custom_id": "sel:spts_instance",
                    "placeholder": tr(mode, "Select MuMu instance slot...", "เลือกจอ MuMu เป้าหมาย...")[:100],
                    "min_values": 1,
                    "max_values": 1,
                    "options": _build_spts_instance_options(mumu_devices, selected_instance),
                }
            ],
        },
    ]
    return {"embeds": [embed], "components": components}


def build_pvp_session_summary_payload(
    before_snap: dict | None,
    after_snap: dict | None,
    profile: str = "hero_hunter",
    duration_sec: float = 0.0,
    lang: str | None = "dual",
) -> dict:
    mode = normalize_lang(lang)
    b = before_snap if isinstance(before_snap, dict) else {}
    a = after_snap if isinstance(after_snap, dict) else {}

    def _safe_i(src: dict, key: str) -> int:
        val = src.get(key)
        if val is None or isinstance(val, bool):
            return 0
        try:
            return int(float(val))
        except (TypeError, ValueError):
            return 0

    d_villains = max(0, _safe_i(a, "villain_killed") - _safe_i(b, "villain_killed"))
    d_heroes = max(0, _safe_i(a, "hero_killed") - _safe_i(b, "hero_killed"))
    d_innocents = max(0, _safe_i(a, "innocent_killed") - _safe_i(b, "innocent_killed"))
    d_counter = max(0, _safe_i(a, "counter_kills") - _safe_i(b, "counter_kills"))
    total_pvp_kills = d_villains + d_heroes + d_innocents + d_counter
    d_deaths = max(0, _safe_i(a, "deaths") - _safe_i(b, "deaths"))

    before_tier = _safe_i(b, "rep_tier")
    after_tier = _safe_i(a, "rep_tier")
    before_bonus_pct = _safe_i(b, "rep_bonus_pct")
    after_bonus_pct = _safe_i(a, "rep_bonus_pct")

    prof_clean = str(profile or "hero_hunter").strip().lower()
    is_rampage = prof_clean == "pvp_rampage"
    profile_label = "PvP Rampage (All)" if is_rampage else "Hero Hunter (PvP)"
    color = 0xEF4444 if is_rampage else 0xF59E0B

    try:
        dur_int = max(0, int(round(float(duration_sec or 0.0))))
    except (TypeError, ValueError):
        dur_int = 0
    dur_label = f"{dur_int}s" if dur_int < 60 else format_remaining_short(dur_int)

    fields = [
        {
            "name": tr(mode, "Session Mode & Duration", "โหมดและระยะเวลา"),
            "value": f"Mode: `{profile_label}`\nDuration: `{dur_label}`",
            "inline": True,
        },
        {
            "name": tr(mode, "Kills & Deaths", "คิลและจำนวนตาย"),
            "value": (
                f"Total PvP Kills: `{total_pvp_kills}` | Deaths: `{d_deaths}`\n"
                f"Villains: `{d_villains}` | Heroes: `{d_heroes}` | Innocents: `{d_innocents}` | Counter: `{d_counter}`"
            ),
            "inline": True,
        },
        {
            "name": tr(mode, "Rep Tier & Token Bonus Delta", "การเปลี่ยนแปลง Rep Tier และโบนัส Token"),
            "value": (
                f"Rep Tier: `T{before_tier} -> T{after_tier}` | "
                f"Token Bonus: `+{before_bonus_pct}% -> +{after_bonus_pct}%`"
            ),
            "inline": False,
        },
    ]

    b_ph = b.get("pvp_hunter") if isinstance(b.get("pvp_hunter"), dict) else {}
    a_ph = a.get("pvp_hunter") if isinstance(a.get("pvp_hunter"), dict) else {}
    if bool(b_ph) or bool(a_ph):
        d_one_shot = max(0, _safe_i(a_ph, "one_shot_kills") - _safe_i(b_ph, "one_shot_kills"))
        d_burst = max(0, _safe_i(a_ph, "burst_kills") - _safe_i(b_ph, "burst_kills"))
        d_aborts = max(0, _safe_i(a_ph, "aborted_tanks") - _safe_i(b_ph, "aborted_tanks"))
        d_ghosts = max(0, _safe_i(a_ph, "ghost_escapes") - _safe_i(b_ph, "ghost_escapes"))
        d_dodge_aborts = max(0, _safe_i(a_ph, "dodge_aborts") - _safe_i(b_ph, "dodge_aborts"))
        d_empty_hops = max(0, _safe_i(a_ph, "empty_hops") - _safe_i(b_ph, "empty_hops"))
        tank_cache_now = max(0, _safe_i(a_ph, "tank_cache_count"))
        fields.append(
            {
                "name": tr(mode, "Phantom Assassin Telemetry", "สถิติ Phantom Assassin"),
                "value": (
                    f"1-Shot: `{d_one_shot}` | Burst: `{d_burst}` | Tank Aborts: `{d_aborts}`\n"
                    f"Ghost Escapes: `{d_ghosts}` | Dodge Aborts: `{d_dodge_aborts}` | Empty Hops: `{d_empty_hops}` | Tank Cache: `{tank_cache_now}`"
                ),
                "inline": False,
            }
        )

    embed = {
        "title": f"{UI_ICONS['swords']} {tr(mode, 'PVP SESSION SUMMARY', 'สรุปผลการออกล่า PvP')}",
        "description": tr(
            mode,
            f"Session ended for `{profile_label}`. Use the button below to jump straight back to Best AFK.",
            f"จบโหมด `{profile_label}` แล้ว กดปุ่มด้านล่างเพื่อกลับไปโหมด Best AFK ทันที",
        ),
        "color": color,
        "fields": fields,
        "footer": {"text": f"{GUILD_HUB_NAME} | SPTS PvP Session Card | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    components = [
        {
            "type": 1,
            "components": [
                {
                    "type": 2,
                    "style": 3,
                    "label": tr(mode, "Back to Best AFK", "กลับไป Best AFK"),
                    "custom_id": "cmd:spts_quick_best_afk",
                    "emoji": _emoji("star"),
                },
                {
                    "type": 2,
                    "style": 2,
                    "label": tr(mode, "SPTS Live", "ดูบอร์ด SPTS"),
                    "custom_id": "cmd:spts_refresh",
                    "emoji": _emoji("refresh"),
                },
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_warnetopia_board_payload(snap: dict | None, lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    w = snap if isinstance(snap, dict) else {}
    online = bool(w.get("online"))
    status_ansi = "\x1b[32mONLINE\x1b[0m" if online else "\x1b[31mOFFLINE\x1b[0m"
    status_pill = f"{UI_ICONS['green']} ONLINE" if online else f"{UI_ICONS['red']} OFFLINE"
    color = 0x38BDF8 if online else 0x64748B

    lot_id = w.get("lot_id")
    lot_str = str(lot_id) if lot_id not in (None, "") else "-"
    panel = _ansi_block(
        [
            f"LINK  : {status_ansi}  |  LOT ID: \x1b[36m{lot_str}\x1b[0m",
            f"PERF  : {w.get('fps', 0)} FPS  |  RAM {w.get('ram_mb', 0)} MB",
            f"SERIAL: {w.get('serial') or 'none'}",
        ]
    )

    crafts = w.get("recent_crafts") if isinstance(w.get("recent_crafts"), list) else []
    logs = w.get("recent_logs") if isinstance(w.get("recent_logs"), list) else []
    crafts_text = "\n".join(f"- {c}" for c in crafts[-5:]) if crafts else tr(mode, "No recent crafts logged.", "ยังไม่มีรายการคราฟต์ล่าสุด")
    logs_text = "\n".join(f"`{ln}`" for ln in logs[-5:]) if logs else tr(mode, "No recent logs yet.", "ยังไม่มีล็อกล่าสุด")

    embed = {
        "title": f"{UI_ICONS['shop']} {tr(mode, 'WARNETOPIA LIVE BOARD', 'กระดานร้านและคราฟต์สด Warnetopia')}",
        "description": f"**{status_pill}** | Lot `{lot_str}`\n" + panel,
        "color": color,
        "fields": [
            {
                "name": tr(mode, "Recent Crafts / Byte Actions", "รายการคราฟต์ล่าสุด"),
                "value": crafts_text[:1020],
                "inline": False,
            },
            {
                "name": tr(mode, "Recent Logs", "ล็อกล่าสุด"),
                "value": logs_text[:1020],
                "inline": False,
            },
        ],
        "footer": {
            "text": f"Updated: {w.get('updated_at') or 'waiting'} | Source: warnetopia_diag.json | Lang: {mode.upper()}"
        },
        "timestamp": _utc_iso_now(),
    }

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:warnetopia_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu", "emoji": _emoji("camera")},
                {"type": 2, "style": 4, "label": tr(mode, "Recover Roblox", "กู้คืนเกม"), "custom_id": "cmd:recover", "emoji": _emoji("siren")},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:warnetopia", "emoji": _emoji("globe")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_delta_key_hub_payload(snap: dict | None, lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    k = snap if isinstance(snap, dict) else {}
    state = str(k.get("state") or "untracked").upper()
    tracked = bool(k.get("tracked"))
    expires_at = int(k.get("expires_at") or 0)
    renewed_at = int(k.get("renewed_at") or 0)

    style_map = {
        "ARMED": (0x10B981, "\x1b[32mARMED\x1b[0m", f"{UI_ICONS['green']} ARMED"),
        "WARNING": (0xF59E0B, "\x1b[33mWARN\x1b[0m", f"{UI_ICONS['yellow']} WARN"),
        "LOCKED": (0xF97316, "\x1b[33mLOCKED\x1b[0m", f"{UI_ICONS['yellow']} LOCKED"),
        "EXPIRED": (0xEF4444, "\x1b[31mEXPIRED\x1b[0m", f"{UI_ICONS['red']} EXPIRED"),
        "UNTRACKED": (0x64748B, "\x1b[36mUNTRACKED\x1b[0m", f"{UI_ICONS['white']} UNTRACKED"),
    }
    color, badge_ansi, pill = style_map.get(state, (0x64748B, "\x1b[36mUNTRACKED\x1b[0m", f"{UI_ICONS['white']} UNTRACKED"))
    short_text = str(k.get("short_text") or "Untracked")
    rem_sec = int(k.get("remaining_sec") or 0) if tracked else 0
    pct_left = max(0.0, min(100.0, (rem_sec / 86400.0) * 100.0)) if tracked and rem_sec > 0 else 0.0

    panel = _ansi_block(
        [
            f"STATE : {badge_ansi} ({state})",
            f"LIFE  : {build_ansi_bar(pct_left, width=10)}",
            f"LEFT  : {short_text}  |  SOURCE: {k.get('source', 'none')}",
        ]
    )

    countdown_val = f"<t:{expires_at}:R> (<t:{expires_at}:f>)" if (tracked and expires_at > 0) else "`No active key timer`"
    renewed_val = f"<t:{renewed_at}:R>" if (tracked and renewed_at > 0) else "`-`"

    embed = {
        "title": f"{UI_ICONS['key']} {tr(mode, 'DELTA KEY COUNTDOWN & RENEWAL HUB', 'ศูนย์นับถอยหลังและต่ออายุ Delta Key')}",
        "description": f"**{pill}**\n" + panel,
        "color": color,
        "fields": [
            {
                "name": tr(mode, "Countdown", "เวลานับถอยหลัง"),
                "value": f"Expires: {countdown_val}\nLast Renewed: {renewed_val}",
                "inline": False,
            },
            {
                "name": tr(mode, "Quick 3-Step Renew", "ขั้นตอนต่ออายุไว 3 สเต็ป"),
                "value": tr_block(
                    mode,
                    "1. Grab your fresh Delta key from the official checkpoint.\n2. Click **Paste Key (ADB)** below (never echoed publicly).\n3. Press **Reset 24h Timer** if renewed directly inside MuMu.",
                    "1. คัดลอกคีย์ Delta ใหม่จากหน้าต่ออายุ\n2. กดปุ่ม **วางคีย์ (ADB)** ด้านล่าง (ส่งแบบส่วนตัว ไม่หลุดลงแชท)\n3. ถ้าต่อในจอ MuMu โดยตรง กด **Reset 24h Timer** ได้เลย",
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"Serial: {k.get('serial') or 'none'} | Never posts raw keys | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": tr(mode, "Paste Key (ADB)", "วางคีย์ (ADB)"), "custom_id": "cmd:key_inject_modal", "emoji": _emoji("key")},
                {"type": 2, "style": 1, "label": tr(mode, "Reset 24h Timer", "รีเซ็ต 24 ชม."), "custom_id": "cmd:key_reset", "emoji": _emoji("clock")},
                {"type": 2, "style": 2, "label": tr(mode, "Sync Status", "เช็กสถานะ"), "custom_id": "cmd:key_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 4, "label": tr(mode, "Clear Key Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_delta_key", "emoji": _emoji("trash")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_spts_milestones_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['crown']} {tr(mode, 'SPTS MILESTONES & RECAP FEED', 'ห้องอัปเดต SPTS Milestone และสรุปรายวัน')}",
        "description": tr_block(
            mode,
            "Receives SPTS Rank Up, Hero Rep 22-tier promotions, Zone Unlocks, PowerSense, x2 Skill Speed, PvP Session Summaries, and Midnight Recaps.",
            "รับแจ้งเตือน Rank Up ยศฮีโร่ 22 ระดับ ปลดล็อกโซน PowerSense x2 Skill Speed สรุป PvP และรีแคปเที่ยงคืน",
        ),
        "color": 0xF59E0B,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated SPTS Milestones Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep Milestones", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_spts_milestones", "emoji": _emoji("trash")},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh SPTS", "รีเฟรช SPTS"), "custom_id": "cmd:spts_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "Growth Chart", "กราฟเติบโต"), "custom_id": "cmd:spts_chart", "emoji": _emoji("chart")},
                {"type": 2, "style": 1, "label": tr(mode, "Boss Report", "รายงานรายวัน"), "custom_id": "cmd:boss_report", "emoji": _emoji("crown")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_spts_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['siren']} {tr(mode, 'SPTS CRITICAL INCIDENT FEED', 'ห้องแจ้งเตือนวิกฤต SPTS')}",
        "description": tr_block(
            mode,
            "Receives critical SPTS in-game incidents: Death Forensics, Update Guard pauses/diffs, Watchdog Stalls, and Script Heartbeat Dead alerts.",
            "รับแจ้งเตือนเหตุการณ์วิกฤตในเกม SPTS: วิเคราะห์การตาย Update Guard Watchdog ค้าง และสคริปต์หยุดทำงาน",
        ),
        "color": 0xEF4444,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated SPTS Critical Alert Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep SPTS Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_spts_alerts", "emoji": _emoji("trash")},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh SPTS", "รีเฟรช SPTS"), "custom_id": "cmd:spts_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu", "emoji": _emoji("camera")},
                {"type": 2, "style": 1, "label": tr(mode, "Audit & Sync", "ตรวจและซิงค์"), "custom_id": "cmd:spts_audit_sync", "emoji": _emoji("wrench")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_roblox_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['wrench']} {tr(mode, 'MUMU RECOVERY & WATCHDOG FEED', 'ห้องกู้คืน MuMu และ Watchdog')}",
        "description": tr_block(
            mode,
            "Receives MuMu crashes, Error 277 reconnects, and Watchdog RESOLVED recoveries (with screenshots when available).",
            "รับแจ้งเตือน MuMu ล่ม Error 277 และสถานะกู้คืนอัตโนมัติ (Watchdog RESOLVED)",
        ),
        "color": 0x38BDF8,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated MuMu Recovery Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep Recovery Log", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_roblox_alerts", "emoji": _emoji("trash")},
                {"type": 2, "style": 2, "label": tr(mode, "MuMu Fleet", "ดูจอ MuMu"), "custom_id": "cmd:mumu", "emoji": _emoji("phone")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu", "emoji": _emoji("camera")},
                {"type": 2, "style": 1, "label": tr(mode, "Recover All", "กู้คืนทุกจอ"), "custom_id": "cmd:recover", "emoji": _emoji("siren")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


# --- [03] PC CONTROL ---
def build_pc_console_payload(
    metrics: dict | None = None,
    mumu_health: dict | None = None,
    tunnel: dict | None = None,
    summary: dict | None = None,
    auto_clean: dict | None = None,
    weather: dict | None = None,
    markets: dict | None = None,
    lang: str | None = "dual",
    theme: str | None = None,
    quiet_hours_enabled: bool = False,
    quiet_hours_start: int = 23,
    quiet_hours_end: int = 7,
) -> dict:
    mode = normalize_lang(lang)
    preset = get_theme_preset(theme)
    m = metrics if isinstance(metrics, dict) else {}
    mh = mumu_health if isinstance(mumu_health, dict) else {}
    tn = tunnel if isinstance(tunnel, dict) else {}
    sm = summary if isinstance(summary, dict) else {}
    ac = auto_clean if isinstance(auto_clean, dict) else {}
    wx = weather if isinstance(weather, dict) else {}
    mk = markets if isinstance(markets, dict) else {}

    cpu_pct = float(m.get("cpu", {}).get("total_percent", 0.0))
    ram = m.get("ram", {})
    ram_used = float(ram.get("used_gb", 0.0))
    ram_total = float(ram.get("total_gb", 0.0))
    ram_pct = float(ram.get("percent", 0.0))
    gpu = m.get("gpu", {})
    gpu_str = f"{gpu.get('utilization_percent', gpu.get('load_percent', 0))}% | {gpu.get('temperature_c', 0)}C" if gpu.get("available") else "N/A"
    c_free = float(m.get("storage", {}).get("c_drive", {}).get("free_gb", 0.0))
    ping_ms = round(float(m.get("network", {}).get("roblox_ping_ms", 0.0)))
    tunnel_url = tn.get("tunnel_url") or tn.get("local_url") or "http://127.0.0.1:7700"
    auto_on = bool(ac.get("auto_deep_clean_enabled", True))
    auto_hour = int(ac.get("auto_deep_clean_hour", 4))

    ram_bar = build_ansi_bar(ram_pct, width=10)
    panel = _ansi_block(
        [
            f"HOST : \x1b[36m{socket.gethostname()}\x1b[0m  |  UP: {_format_uptime(sm.get('uptime_seconds', 0))}",
            f"CPU  : {cpu_pct:.1f}%  |  GPU: {gpu_str}  |  PING: {ping_ms}ms",
            f"RAM  : {ram_bar}  ({ram_used:.1f}/{ram_total:.0f} GB)",
            f"DISK : Drive C {c_free:.1f} GB free  |  MUMU: {mh.get('count', 0)} ON  |  BOOSTS: {sm.get('session_boosts', 0)}",
        ]
    )

    bkk_line = f"`{wx['temp_c']:.1f}C`" if wx.get("ok") else "`Offline`"
    btc_line = f"`${mk['btc_usd']:,.0f}`" if mk.get("ok") else "`Offline`"

    qh_label = "ON" if quiet_hours_enabled else "OFF"
    qh_window = f"{int(quiet_hours_start) % 24:02d}:00-{int(quiet_hours_end) % 24:02d}:00"
    embed = {
        "title": f"{UI_ICONS['console']} {tr(mode, 'PC CONSOLE & OPTIMIZER', 'แผงควบคุมพีซีและบำรุงรักษา')}",
        "description": f"**{UI_ICONS['green']} ONLINE** | Auto Clean: `{'ON' if auto_on else 'OFF'}` | Quiet Hours: `{qh_label}`\n" + panel,
        "color": int(preset["secondary_color"]),
        "fields": [
            {
                "name": tr(mode, "Quick Summary", "สรุประบบ"),
                "value": (
                    f"Auto Clean: `{'ON' if auto_on else 'OFF'}` (`{auto_hour:02d}:00`) | Quiet Hours ({qh_window}): `{qh_label}`\n"
                    f"Ingress: `{tunnel_url}`\n"
                    f"Bangkok: {bkk_line} | BTC: {btc_line}"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Maintenance Menu", "เมนูบำรุงรักษา"),
                "value": tr(
                    mode,
                    "Pick PC Chart, Deep Clean, VDI Compact, VM Trim, Auto-Clean toggle, Top Processes, or Omni-Briefing from the dropdown below.",
                    "เลือกกราฟพีซี งานบำรุงรักษา เครื่องมือ VDI และสรุประบบจากเมนูดรอปดาวน์ด้านล่าง",
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"{preset['guild_name']} | Ephemeral-First Console | v5.5 | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    maint_options = [
        {"label": "PC Chart (Live PNG)", "value": "pc_chart", "description": "Render live RAM & CPU dual-line PNG chart", "emoji": _emoji("chart")},
        {"label": "Preview Deep Clean", "value": "clean_preview", "description": "Scan reclaimable cache size before deleting", "emoji": _emoji("search")},
        {"label": "Run Deep Clean", "value": "clean", "description": "Execute safe system & cache deep clean", "emoji": _emoji("broom")},
        {"label": "Compact Stopped VDI", "value": "compact_vdi", "description": "Compact offline MuMu VDI disks safely", "emoji": _emoji("disk")},
        {"label": "Trim VM Cache", "value": "trim_vm", "description": "Trim caches inside running MuMu VMs", "emoji": _emoji("wrench")},
        {"label": f"Toggle Auto-Clean ({'ON' if auto_on else 'OFF'})", "value": "toggle_auto_clean", "description": "Switch scheduled daily auto clean", "emoji": _emoji("cpu")},
        {"label": "Top 10 Processes", "value": "processes", "description": "Show top 10 RAM consumers on host", "emoji": _emoji("stats")},
        {"label": "Omni-Briefing", "value": "briefing", "description": "Full hardware + weather + markets + AI briefing", "emoji": _emoji("globe")},
    ]

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Live Status", "สถานะเครื่อง"), "custom_id": "cmd:status", "emoji": _emoji("stats")},
                {"type": 2, "style": 3, "label": tr(mode, "RAM Boost", "เคลียร์แรม"), "custom_id": "cmd:boost", "emoji": _emoji("bolt")},
                {"type": 2, "style": 2, "label": tr(mode, "MuMu Fleet", "จอ MuMu"), "custom_id": "cmd:mumu", "emoji": _emoji("phone")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap Desktop", "แคปจอคอม"), "custom_id": "cmd:screenshot_host", "emoji": _emoji("camera")},
                {"type": 2, "style": 4, "label": tr(mode, "Clear All Alerts", "ล้างแจ้งเตือนหมด"), "custom_id": "cmd:purge_all_alerts", "emoji": _emoji("trash")},
            ],
        },
        {
            "type": 1,
            "components": [
                {
                    "type": 3,
                    "custom_id": "sel:pc_maint",
                    "placeholder": tr(mode, "Maintenance & tools...", "เลือกเมนูบำรุงรักษา...")[:100],
                    "min_values": 1,
                    "max_values": 1,
                    "options": maint_options,
                }
            ],
        },
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:bridge", "emoji": _emoji("globe")},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Console", "รีเฟรชแผง"), "custom_id": "cmd:deck_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, f"Quiet Hours: {qh_label}", f"โหมดเงียบ: {qh_label}"), "custom_id": "cmd:toggle_quiet_hours", "emoji": _emoji("sleep")},
            ],
        },
    ]
    return {"embeds": [embed], "components": components}


def build_pc_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['warn']} {tr(mode, 'PC SYSTEM & HARDWARE GUARD', 'ห้องแจ้งเตือนระบบและฮาร์ดแวร์พีซี')}",
        "description": tr_block(
            mode,
            "Receives RAM critical warnings, VM disk alerts, drift checks, tunnel updates, net outages, and auto-clean summaries.",
            "รับเฉพาะแจ้งเตือนแรมเต็ม ดิสก์ VM ดริฟต์ Tunnel เน็ตหลุด และสรุปล้างขยะอัตโนมัติ",
        ),
        "color": 0xEF4444,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated PC Alert Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep PC Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge", "emoji": _emoji("trash")},
                {"type": 2, "style": 3, "label": tr(mode, "RAM Boost", "เคลียร์แรม"), "custom_id": "cmd:boost", "emoji": _emoji("bolt")},
                {"type": 2, "style": 1, "label": tr(mode, "Live Status", "สถานะเครื่อง"), "custom_id": "cmd:status", "emoji": _emoji("stats")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


# --- [04] NEWS & DROPS Tabbed Component Helper ---
def attach_tech_tab_menu(payload: dict, active_tab: str = "ai", lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    out = dict(payload)
    components = list(out.get("components") or [])
    tab_options = [
        {
            "label": "AI Papers & News",
            "value": "ai",
            "description": "HuggingFace papers and AI updates",
            "default": active_tab == "ai",
            "emoji": _emoji("robot"),
        },
        {
            "label": "Tech & GitHub Trending",
            "value": "tech",
            "description": "Hacker News and GitHub trending repos",
            "default": active_tab == "tech",
            "emoji": _emoji("fire"),
        },
        {
            "label": "Cyber CVE Radar",
            "value": "cve",
            "description": "CISA Known Exploited Vulnerabilities",
            "default": active_tab == "cve",
            "emoji": _emoji("shield"),
        },
    ]
    dropdown_row = {
        "type": 1,
        "components": [
            {
                "type": 3,
                "custom_id": "sel:tech_tab",
                "placeholder": tr(mode, "Switch Tech & AI view...", "สลับแท็บ Tech & AI...")[:100],
                "min_values": 1,
                "max_values": 1,
                "options": tab_options,
            }
        ],
    }
    components = [r for r in components if not any(c.get("custom_id") == "sel:tech_tab" for c in r.get("components", []))]
    components.insert(0, dropdown_row)
    out["components"] = components[:5]
    return out


# --- [05] CHILL & VOICE ---
def build_vault_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['vault']} {tr(mode, 'MY VAULT & DROPZONE', 'คลังโน้ตและลิงก์ส่วนตัว')}",
        "description": tr_block(
            mode,
            "Drop any text, link, or file straight into this channel to archive automatically into `Dashboard/data/discord/notes.json` - or click **Add Quick Note** below.",
            "พิมพ์ข้อความ วางลิงก์ หรือโยนไฟล์ลงห้องนี้เพื่อบันทึกลง Vault อัตโนมัติ หรือกดปุ่ม **Add Quick Note** ด้านล่างได้เลย",
        ),
        "color": 0x8B5CF6,
        "footer": {"text": f"{GUILD_HUB_NAME} | Auto-Archive Vault | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Add Quick Note", "จดโน้ตด่วน"), "custom_id": "cmd:vault_note_modal", "emoji": _emoji("memo")},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Vault Card", "รีเฟรชการ์ด"), "custom_id": "cmd:vault_refresh", "emoji": _emoji("refresh")},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


# --- Portfolio Blueprint Exporter ---
def build_server_blueprint_markdown(state: dict | None = None, slash_commands: list[dict] | None = None) -> str:
    st = state if isinstance(state, dict) else {}
    cmds = slash_commands if isinstance(slash_commands, list) else []
    ch_map = st.get("channel_ids", {}) if isinstance(st.get("channel_ids"), dict) else {}
    preset = get_theme_preset(st.get("theme"))
    qh_start_raw = st.get("quiet_hours_start", 23)
    qh_end_raw = st.get("quiet_hours_end", 7)
    qh_start = int(qh_start_raw if qh_start_raw is not None else 23) % 24
    qh_end = int(qh_end_raw if qh_end_raw is not None else 7) % 24
    qh_window = f"{qh_start:02d}:00-{qh_end:02d}:00"
    qh_state = f"ON ({qh_window})" if bool(st.get("quiet_hours_enabled", False)) else f"OFF ({qh_window})"

    lines: list[str] = [
        f"# {preset['guild_name']} - Portfolio Blueprint (v5.5 / Topology v{TOPOLOGY_VERSION})",
        "",
        "Generated automatically from the active Genesis Discord architecture.",
        "",
        "## 1. Architecture Summary",
        "- Edition: Portfolio Sellable 100/100 Edition (v5.5)",
        f"- Topology Version: `{TOPOLOGY_VERSION}`",
        f"- Active Theme Preset: `{preset['key']}` ({preset['label']})",
        f"- Available Theme Presets: {', '.join(f'`{k}`' for k in THEME_PRESETS)}",
        f"- Quiet Hours: `{qh_state}` (suppresses non-critical role pings; critical pings stay active)",
        f"- Bot Identity: `{BOT_HUB_NICK}` + Companion `Jockie Music`",
        "- Interaction Model: Ephemeral-first (`flags: 64`) to keep pinned consoles spotless",
        "- Onboarding & Support: `Verify Member` (`Member` role) + `Open Support Ticket` (private thread)",
        "- Diagnostics: `/server-doctor` health audit (0-100 score + 1-click auto-repair)",
        "- Telemetry Bridge: Live MuMu ADB (`spts_diag.json`, `warnetopia_diag.json`, `delta_key_state.json`, `spts_growth_history.json`)",
        "- Alert Routing: Smart Multi-Channel Router (`pc_alerts`, `spts_milestones`, `spts_alerts`, `roblox_alerts`/`mumu-recovery`, `delta_key`) with webhook fallback",
        "",
        "## 2. Seven-Section Topology & Channel Map",
        "| Section | Channel | Type | Access | Route / ID |",
        "| --- | --- | --- | --- | --- |",
        "| LIVE STATUS | PC / MuMu / SPTS / Key counters | Voice (4) | Locked view | HUD updater (6m) + Live Presence |",
        f"| START HERE | welcome-hub | Text | Read-only board | `{ch_map.get('welcome_hub', 'unprovisioned')}` |",
        f"| START HERE | command-guide | Text | Read-only board | `{ch_map.get('command_guide', 'unprovisioned')}` |",
        f"| SPTS COMMAND | spts-live | Text | Read-only board | `{ch_map.get('spts_live', 'unprovisioned')}` |",
        f"| SPTS COMMAND | spts-milestones | Text | Read-only feed | `{ch_map.get('spts_milestones', 'unprovisioned')}` |",
        f"| SPTS COMMAND | spts-alerts | Text | Read-only alerts | `{ch_map.get('spts_alerts', 'unprovisioned')}` |",
        f"| ROBLOX & MUMU | warnetopia-live | Text | Read-only board | `{ch_map.get('warnetopia_live', 'unprovisioned')}` |",
        f"| ROBLOX & MUMU | delta-key-hub | Text | Read-only board | `{ch_map.get('delta_key', 'unprovisioned')}` |",
        f"| ROBLOX & MUMU | mumu-recovery | Text | Read-only alerts | `{ch_map.get('roblox_alerts', 'unprovisioned')}` |",
        f"| PC CONTROL | pc-console | Text | Read-only board | `{ch_map.get('pc_console', 'unprovisioned')}` |",
        f"| PC CONTROL | pc-alerts | Text | Read-only alerts | `{ch_map.get('pc_alerts', 'unprovisioned')}` |",
        f"| NEWS & DROPS | free-games | Text | Read-only feed | `{ch_map.get('free_games', 'unprovisioned')}` |",
        f"| NEWS & DROPS | google-ai-radar | Text | Read-only feed | `{ch_map.get('google_ai_radar', 'unprovisioned')}` |",
        f"| NEWS & DROPS | tech-and-ai | Text | Read-only tabbed | `{ch_map.get('tech_and_ai', 'unprovisioned')}` |",
        f"| NEWS & DROPS | world-pulse | Text | Read-only feed | `{ch_map.get('world_pulse', 'unprovisioned')}` |",
        f"| CHILL & VOICE | chill-chat | Text | Open chat | `{ch_map.get('chill_chat', 'unprovisioned')}` |",
        f"| CHILL & VOICE | clips-media | Text | Open media | `{ch_map.get('clips_media', 'unprovisioned')}` |",
        f"| CHILL & VOICE | my-vault | Text | Auto-archive dropzone | `{ch_map.get('my_vault', 'unprovisioned')}` |",
        "| CHILL & VOICE | Lobby / Squad Gaming / Music Lounge / AFK | Voice (4) | Open voice | Casual rooms |",
        "",
        "## 3. Role Hierarchy",
        "| Role Key | Display Name | Color Hex | Hoisted | Self-Assign |",
        "| --- | --- | --- | --- | --- |",
    ]
    for r in ROLE_DEFINITIONS:
        lines.append(
            f"| `{r['key']}` | {r['name']} | `#{r['color']:06X}` | `{r['hoist']}` | `{r.get('self_assign', False)}` |"
        )

    lines.extend(
        [
            "",
            "## 4. 2-Way SPTS Remote Control Matrix (`sel:spts_remote`)",
            "Commands are written atomically to `spts_cmd.json` over ADB and polled against `spts_cmd_ack.json`.",
            "| Select Option | Action | Args |",
            "| --- | --- | --- |",
            "| Best AFK Farm | `auto_best` | `profile=best_afk` |",
            "| Max Shards Blitz | `auto_best` | `profile=max_shards` |",
            "| Quest Priority Auto | `set_mode` | `mode=quest_auto` |",
            "| Ultra-Stealth AFK | `auto_best` | `profile=ultra_stealth` |",
            "| Hero Hunter (PvP) | `auto_best` | `profile=hero_hunter` |",
            "| PvP Rampage (All) | `auto_best` | `profile=pvp_rampage` |",
            "| Train PP (Catch-Up) | `set_mode` | `mode=train_pp` |",
            "| Train BT (Death-Train) | `set_mode` | `mode=train_bt` |",
            "| Toggle Pause / Resume | `toggle_pause` | `{}` |",
            "| Toggle Extreme AFK | `toggle_extreme_afk` | `{}` |",
            "| Run Self-Test + Verify | `run_selftest` | `{}` |",
            "| Audit & Sync (Row 3 Button `cmd:spts_audit_sync`) | `run_full_audit` | `{}` (async, ACK <=25s + lightweight pull + Bridge sync) |",
            "| Sync Bridge (Row 3 Button `cmd:bridge_sync`) | `POST /api/bridge/sync` | `all=true` |",
            "",
            "## 5. Pure-Python PNG Chart Engine (`discord_charts.py`)",
            "- Zero third-party dependencies (stdlib `zlib`, `struct`, `math` only).",
            "- Dark-mode palette: `#0D1117` canvas, `#161B22` card, `#21262D` grid, gold/cyan/emerald/red series.",
            "- `render_pc_telemetry_chart_png`: Dual-line RAM + CPU chart with 80% warning threshold and min/avg/now legend.",
            "- `render_spts_growth_chart_png`: Growth curve from `spts_growth_history.json` with delta %, Shards/Kills summary, and `<2` sample fallback card.",
            "- Scheduled daily digests: Morning Briefing (08:30 -> `#world-pulse`) and Midnight 24h SPTS Growth Recap (00:05 -> `#spts-milestones` with PNG chart).",
            "",
            "## 6. Smart Multi-Channel Alert Routing Matrix",
            "| Event Type | Target Route | Channel | Ping Role (Critical) |",
            "| --- | --- | --- | --- |",
            "| `delta_key_alert` | `delta_key` | `delta-key-hub` | `Roblox Ping` |",
            "| `rank_up` / `hero_rep_tier` / `zone_unlock` / `powersense_unlocked` / `x2_skill_speed_ready` / PvP & Daily Recaps | `spts_milestones` | `spts-milestones` | `Roblox Ping` |",
            "| `death_forensics` / `update_guard` / `watchdog_stalled` / `script_dead` | `spts_alerts` | `spts-alerts` | `Roblox Ping` |",
            "| `mumu_crash` | `roblox_alerts` | `mumu-recovery` | `Roblox Ping` |",
            "| `watchdog_recovery` | `roblox_alerts` | `mumu-recovery` | - |",
            "| `ram_critical` / `vm_disk_critical` | `pc_alerts` | `pc-alerts` | `PC Alerts` |",
            "| `startup` / `drift` / `tunnel_change` / `net_outage` / `auto_clean` / `test` | `pc_alerts` | `pc-alerts` | - |",
            "",
            f"## 7. Slash Command Catalog ({len(cmds)} Commands)",
            "| Command | Group | Description |",
            "| --- | --- | --- |",
        ]
    )
    for c in cmds:
        name = str(c.get("name", ""))
        grp = str(c.get("_group_en", "General"))
        desc = str(c.get("description", ""))
        lines.append(f"| `/{name}` | {grp} | {desc} |")

    lines.append("")
    return "\n".join(lines)
