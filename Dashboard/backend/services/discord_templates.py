import socket
from datetime import datetime, timezone

from backend.services.discord_roblox import build_ansi_bar, format_remaining_short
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

# --- Casual Gamer Hub v5.1 Topology Constants ---
TOPOLOGY_VERSION = 6
GUILD_HUB_NAME = "Genesis Gamer Hub"
BOT_HUB_NICK = "Genesis Core"

CATEGORY_STATS = f"{UI_ICONS['stats']} LIVE STATUS"
CATEGORY_START = f"{UI_ICONS['start']} START HERE"
CATEGORY_ROBLOX = f"{UI_ICONS['roblox']} ROBLOX ARCADE"
CATEGORY_PC = f"{UI_ICONS['pc']} PC CONTROL"
CATEGORY_FEEDS = f"{UI_ICONS['feeds']} NEWS & DROPS"
CATEGORY_CHILL = f"{UI_ICONS['chill']} CHILL & VOICE"

ALL_CATEGORIES = (
    CATEGORY_STATS,
    CATEGORY_START,
    CATEGORY_ROBLOX,
    CATEGORY_PC,
    CATEGORY_FEEDS,
    CATEGORY_CHILL,
)

CHANNEL_NAMES: dict[str, str] = {
    "welcome_hub": f"{UI_ICONS['wave']}{_DOT_SEP}welcome-hub",
    "command_guide": f"{UI_ICONS['guide']}{_DOT_SEP}command-guide",
    "spts_live": f"{UI_ICONS['swords']}{_DOT_SEP}spts-live",
    "warnetopia_live": f"{UI_ICONS['shop']}{_DOT_SEP}warnetopia-live",
    "delta_key": f"{UI_ICONS['key']}{_DOT_SEP}delta-key-hub",
    "roblox_alerts": f"{UI_ICONS['siren']}{_DOT_SEP}roblox-alerts",
    "pc_console": f"{UI_ICONS['console']}{_DOT_SEP}pc-console",
    "pc_alerts": f"{UI_ICONS['warn']}{_DOT_SEP}pc-alerts",
    "free_games": f"{UI_ICONS['gift']}{_DOT_SEP}free-games",
    "google_ai_radar": f"{UI_ICONS['start']}{_DOT_SEP}google-ai-radar",
    "tech_and_ai": f"{UI_ICONS['robot']}{_DOT_SEP}tech-and-ai",
    "world_pulse": f"{UI_ICONS['globe']}{_DOT_SEP}world-pulse",
    "chill_chat": f"{UI_ICONS['chat']}{_DOT_SEP}chill-chat",
    "clips_media": f"{UI_ICONS['media']}{_DOT_SEP}clips-media",
    "my_vault": f"{UI_ICONS['vault']}{_DOT_SEP}my-vault",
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
    "warnetopia-live": "Live Warnetopia shop & crafting status from MuMu ADB | สถานะร้าน Warnetopia และล็อกคราฟต์สดจาก MuMu ADB",
    "delta-key-hub": "Delta Key countdown timer, renew tips, and ADB key paste bay | นับถอยหลัง Delta Key วิธีต่ออายุ และวางคีย์ผ่าน ADB",
    "roblox-alerts": "Dedicated alerts for MuMu crashes, script stalls, milestones, and recoveries | แจ้งเตือนเฉพาะ MuMu ล่ม สคริปต์หลุด milestone และกู้คืนอัตโนมัติ",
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
) -> list[str]:
    m = metrics if isinstance(metrics, dict) else {}
    mh = mumu_health if isinstance(mumu_health, dict) else {}
    sp = spts_snap if isinstance(spts_snap, dict) else {}
    ks = key_snap if isinstance(key_snap, dict) else {}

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
    else:
        spts_str = f"{UI_ICONS['swords']} SPTS: OFFLINE"

    if ks.get("tracked"):
        state = str(ks.get("state", "armed")).upper()
        if state == "EXPIRED":
            key_str = f"{UI_ICONS['red']} Key: EXPIRED"
        else:
            key_str = f"{UI_ICONS['key']} Key: {ks.get('short_text', format_remaining_short(ks.get('remaining_sec')))}"
    else:
        key_str = f"{UI_ICONS['white']} Key: Untracked"

    return [
        f"{UI_ICONS['pc']} PC: {cpu_pct}% {_MID_DOT} {ram_used:.0f}/{ram_total:.0f}G"[:100],
        f"{UI_ICONS['phone']} MuMu: {mumu_count} ON {_MID_DOT} {ping_ms}ms"[:100],
        spts_str[:100],
        key_str[:100],
    ]


# --- [01] START HERE ---
def build_welcome_hub_payload(
    roles_map: dict | None = None,
    channel_map: dict | None = None,
    lang: str | None = "dual",
) -> dict:
    mode = normalize_lang(lang)
    rm = roles_map if isinstance(roles_map, dict) else {}
    cm = channel_map if isinstance(channel_map, dict) else {}

    core_mention = f"<@&{rm['core']}>" if rm.get("core") else "`Genesis Core`"
    music_mention = f"<@&{rm['music']}>" if rm.get("music") else "`Music Bot`"

    server_map_lines = [
        f"**{CATEGORY_STATS}** - Real-time PC, MuMu, SPTS, and Delta Key counters",
        f"**{CATEGORY_START}** - {_ch_mention(cm, 'welcome_hub', 'welcome-hub')} | {_ch_mention(cm, 'command_guide', 'command-guide')}",
        f"**{CATEGORY_ROBLOX}** - {_ch_mention(cm, 'spts_live', 'spts-live')} | {_ch_mention(cm, 'warnetopia_live', 'warnetopia-live')} | {_ch_mention(cm, 'delta_key', 'delta-key-hub')} | {_ch_mention(cm, 'roblox_alerts', 'roblox-alerts')}",
        f"**{CATEGORY_PC}** - {_ch_mention(cm, 'pc_console', 'pc-console')} | {_ch_mention(cm, 'pc_alerts', 'pc-alerts')}",
        f"**{CATEGORY_FEEDS}** - {_ch_mention(cm, 'free_games', 'free-games')} | {_ch_mention(cm, 'google_ai_radar', 'google-ai-radar')} | {_ch_mention(cm, 'tech_and_ai', 'tech-and-ai')} | {_ch_mention(cm, 'world_pulse', 'world-pulse')}",
        f"**{CATEGORY_CHILL}** - {_ch_mention(cm, 'chill_chat', 'chill-chat')} | {_ch_mention(cm, 'clips_media', 'clips-media')} | {_ch_mention(cm, 'my_vault', 'my-vault')}",
    ]

    ansi_header = _ansi_block(
        [
            "\x1b[36mGENESIS GAMER HUB v5.1\x1b[0m  |  \x1b[32mSTATUS: ONLINE\x1b[0m",
            "Theme : 1-Glance Gaming Hub | Ephemeral-First Controls",
            "Bots  : Genesis Core (Telemetry/ADB) + Jockie Music (Audio)",
        ]
    )

    embed = {
        "title": f"{UI_ICONS['wave']} {tr(mode, 'GENESIS GAMER HUB v5.1', 'ยินดีต้อนรับสู่ Genesis Gamer Hub v5.1')}",
        "description": (
            ansi_header
            + "\n"
            + tr_block(
                mode,
                "Personal gaming & PC command hub built for fast navigation, live Roblox telemetry, and zero channel clutter. All board responses are private (ephemeral) so channels stay spotless.",
                "ศูนย์รวมเกม พีซี และบอท Roblox แบบเรียบง่าย สะอาดตา กดปุ่มหรือใช้คำสั่ง `/` ได้เลย ข้อความตอบกลับจะเป็นแบบส่วนตัว (Ephemeral) เพื่อไม่ให้ห้องรก",
            )
        ),
        "color": 0x06B6D4,
        "fields": [
            {
                "name": tr(mode, "Server Map (6 Sections)", "แผนที่เซิร์ฟเวอร์ (6 หมวด)"),
                "value": "\n".join(server_map_lines)[:1020],
                "inline": False,
            },
            {
                "name": tr(mode, "Companion Bots", "บอทประจำเซิร์ฟเวอร์"),
                "value": (
                    f"{core_mention} - Live telemetry, ADB bridge, PC optimizer, smart alert router\n"
                    f"{music_mention} - Jockie Music ready for voice rooms (`Music Lounge`)"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Self-Assignable Ping Roles", "เลือกยศแจ้งเตือนด้วยตัวเอง"),
                "value": tr(
                    mode,
                    "Use the dropdown menu below to toggle ping roles anytime (Roblox, PC, Free Games, AI & Tech, Squad).",
                    "เลือกเปิดหรือปิดยศแจ้งเตือนที่ต้องการได้จากเมนูด้านล่างทุกเมื่อ",
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"{GUILD_HUB_NAME} | v5.1 (Topology v{TOPOLOGY_VERSION}) | Lang: {mode.upper()}"},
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
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:welcome", "emoji": _emoji("globe")},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Guide", "รีเฟรชหน้านี้"), "custom_id": "cmd:welcome_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 1, "label": tr(mode, "Command Guide", "คู่มือคำสั่ง"), "custom_id": "cmd:wall", "emoji": _emoji("guide")},
                {"type": 2, "style": 2, "label": tr(mode, "Export Blueprint", "ส่งออกพิมพ์เขียว"), "custom_id": "cmd:server_blueprint", "emoji": _emoji("doc")},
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
        "footer": {"text": f"Slash Commands: {len(slash_commands)} | v5.1 (Topology v{TOPOLOGY_VERSION}) | Lang: {mode.upper()}"},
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
def build_spts_board_payload(snap: dict | None, lang: str | None = "dual") -> dict:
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

    flight_lines = [
        f"LINK : {status_ansi}  |  VER: {s.get('version', 'offline')}  |  WD: {wd_color}{wd_status}\x1b[0m",
        f"RANK : \x1b[36m{s.get('rank', 'Offline')}\x1b[0m  |  MODE: {s.get('mode', 'Idle')}",
        f"ZONE : {s.get('zone', '-')}  |  ACT : {s.get('doing', '-')}",
        f"PERF : {s.get('fps', 0)} FPS  |  RAM {s.get('ram_mb', 0)} MB  |  REM {s.get('remotes_min', 0)}/m",
        f"QUEST: {bar}",
    ]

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

    embed = {
        "title": f"{UI_ICONS['swords']} {tr(mode, 'SPTS LIVE FLIGHT DECK', 'ข้อมูลสด SPTS จาก MuMu ADB')}",
        "description": f"**{status_pill}** | {UI_ICONS['crown']} `{s.get('rank', 'Offline')}` | {stealth_badge}\n" + _ansi_block(flight_lines),
        "color": color,
        "fields": [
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
                    f"Kills/hr : `{s.get('kills_hr', '0')}`\n"
                    f"Shards/hr: `{s.get('shards_hr', '0')}`\n"
                    f"FS/hr    : `{s.get('fs_hr', '0')}`"
                ),
                "inline": True,
            },
            {
                "name": tr(mode, "Quest & Breakpoint", "เควสต์และเป้าหมายถัดไป"),
                "value": (
                    f"Quest: `{s.get('active_quest', 'None')}` | ETA: `{s.get('eta_text', '-')}`\n"
                    f"Next BP: `{s.get('next_bp', '-')}`"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Top Blitz Yields", "จุดฟาร์มคุ้มสุด"),
                "value": yields_text[:1020],
                "inline": True,
            },
            {
                "name": tr(mode, "Badges & Safety", "สถานะเสริมและความปลอดภัย"),
                "value": (
                    f"Guardian: `M1 {s.get('guardian_m1', 'Off')}` / `M2 {s.get('guardian_m2', 'Off')}`\n"
                    f"PowerSense: `{s.get('power_sense', 'Off')}` | Deaths: `{s.get('deaths', 0)}`\n"
                    f"TimeCoins: `{s.get('time_coins', '0')}` (x2: `{x2_badge}`)\n"
                    f"Delta Key: {key_line}"
                ),
                "inline": True,
            },
        ],
        "footer": {
            "text": f"Serial: {s.get('serial') or 'none'} | Updated: {s.get('updated_at') or 'waiting'} | Lang: {mode.upper()}"
        },
        "timestamp": _utc_iso_now(),
    }

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:spts_refresh", "emoji": _emoji("refresh")},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu", "emoji": _emoji("camera")},
                {"type": 2, "style": 2, "label": tr(mode, "Audit Summary", "สรุปย่อ"), "custom_id": "cmd:spts_audit", "emoji": _emoji("chart")},
                {"type": 2, "style": 4, "label": tr(mode, "Recover Roblox", "กู้คืนเกม"), "custom_id": "cmd:recover", "emoji": _emoji("siren")},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:spts", "emoji": _emoji("globe")},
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


def build_roblox_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"{UI_ICONS['siren']} {tr(mode, 'ROBLOX WATCHDOG & MILESTONE FEED', 'ห้องแจ้งเตือน MuMu และ Milestone')}",
        "description": tr_block(
            mode,
            "Receives MuMu crashes, script stalls (with PNG screenshot), watchdog recoveries, and live SPTS milestones.",
            "รับแจ้งเตือน MuMu ล่ม สคริปต์หลุด (พร้อมภาพหน้าจอ) การกู้คืนอัตโนมัติ และ SPTS milestone",
        ),
        "color": 0x38BDF8,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated Roblox Alert Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep Roblox Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_roblox_alerts", "emoji": _emoji("trash")},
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
) -> dict:
    mode = normalize_lang(lang)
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

    embed = {
        "title": f"{UI_ICONS['console']} {tr(mode, 'PC CONSOLE & OPTIMIZER', 'แผงควบคุมพีซีและบำรุงรักษา')}",
        "description": f"**{UI_ICONS['green']} ONLINE** | Auto Clean: `{'ON' if auto_on else 'OFF'}`\n" + panel,
        "color": 0x3B82F6,
        "fields": [
            {
                "name": tr(mode, "Quick Summary", "สรุประบบ"),
                "value": (
                    f"Auto Clean: `{'ON' if auto_on else 'OFF'}` (`{auto_hour:02d}:00`)\n"
                    f"Ingress: `{tunnel_url}`\n"
                    f"Bangkok: {bkk_line} | BTC: {btc_line}"
                ),
                "inline": False,
            },
            {
                "name": tr(mode, "Maintenance Menu", "เมนูบำรุงรักษา"),
                "value": tr(
                    mode,
                    "Pick Deep Clean, VDI Compact, VM Trim, Auto-Clean toggle, Top Processes, or Omni-Briefing from the dropdown below.",
                    "เลือกงานบำรุงรักษา เครื่องมือ VDI และสรุประบบจากเมนูดรอปดาวน์ด้านล่าง",
                ),
                "inline": False,
            },
        ],
        "footer": {"text": f"{GUILD_HUB_NAME} | Ephemeral-First Console | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    maint_options = [
        {"label": "Preview Deep Clean", "value": "clean_preview", "description": "Scan reclaimable cache size before deleting", "emoji": _emoji("search")},
        {"label": "Run Deep Clean", "value": "clean", "description": "Execute safe system & cache deep clean", "emoji": _emoji("broom")},
        {"label": "Compact Stopped VDI", "value": "compact_vdi", "description": "Compact offline MuMu VDI disks safely", "emoji": _emoji("disk")},
        {"label": "Trim VM Cache", "value": "trim_vm", "description": "Trim caches inside running MuMu VMs", "emoji": _emoji("wrench")},
        {"label": f"Toggle Auto-Clean ({'ON' if auto_on else 'OFF'})", "value": "toggle_auto_clean", "description": "Switch scheduled daily auto clean", "emoji": _emoji("cpu")},
        {"label": "Top 10 Processes", "value": "processes", "description": "Show top 10 RAM consumers on host", "emoji": _emoji("chart")},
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

    lines: list[str] = [
        f"# {GUILD_HUB_NAME} - Portfolio Blueprint (v5.1 / Topology v{TOPOLOGY_VERSION})",
        "",
        "Generated automatically from the active Genesis Discord architecture.",
        "",
        "## 1. Architecture Summary",
        "- Edition: Casual Gamer Hub v5.1 (Portfolio Edition)",
        f"- Topology Version: `{TOPOLOGY_VERSION}`",
        f"- Bot Identity: `{BOT_HUB_NICK}` + Companion `Jockie Music`",
        "- Interaction Model: Ephemeral-first (`flags: 64`) to keep pinned consoles spotless",
        "- Telemetry Bridge: Live MuMu ADB (`spts_diag.json`, `warnetopia_diag.json`, `delta_key_state.json`)",
        "- Alert Routing: Smart Multi-Channel Router (`pc_alerts`, `roblox_alerts`, `delta_key`) with webhook fallback",
        "",
        "## 2. Six-Section Topology & Channel Map",
        "| Section | Channel | Type | Access | Route / ID |",
        "| --- | --- | --- | --- | --- |",
        f"| LIVE STATUS | PC / MuMu / SPTS / Key counters | Voice (4) | Locked view | HUD updater (6m) |",
        f"| START HERE | welcome-hub | Text | Read-only board | `{ch_map.get('welcome_hub', 'unprovisioned')}` |",
        f"| START HERE | command-guide | Text | Read-only board | `{ch_map.get('command_guide', 'unprovisioned')}` |",
        f"| ROBLOX ARCADE | spts-live | Text | Read-only board | `{ch_map.get('spts_live', 'unprovisioned')}` |",
        f"| ROBLOX ARCADE | warnetopia-live | Text | Read-only board | `{ch_map.get('warnetopia_live', 'unprovisioned')}` |",
        f"| ROBLOX ARCADE | delta-key-hub | Text | Read-only board | `{ch_map.get('delta_key', 'unprovisioned')}` |",
        f"| ROBLOX ARCADE | roblox-alerts | Text | Read-only alerts | `{ch_map.get('roblox_alerts', 'unprovisioned')}` |",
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
            "## 4. Companion Bot Setup",
            f"- **{BOT_HUB_NICK}**: Primary Python Gateway + REST v10 bot (handles slash commands, dropdowns, modals, ADB bridge, and alerts).",
            "- **Jockie Music**: Optional voice audio companion assigned under the `Music Bot` role for `Music Lounge`.",
            "",
            "## 5. Smart Multi-Channel Alert Routing Matrix",
            "| Event Type | Target Route | Channel | Ping Role (Critical) |",
            "| --- | --- | --- | --- |",
            "| `delta_key_alert` | `delta_key` | `delta-key-hub` | `Roblox Ping` |",
            "| `script_dead` | `roblox_alerts` | `roblox-alerts` | `Roblox Ping` |",
            "| `mumu_crash` | `roblox_alerts` | `roblox-alerts` | `Roblox Ping` |",
            "| `watchdog_recovery` | `roblox_alerts` | `roblox-alerts` | - |",
            "| `ram_critical` / `vm_disk_critical` | `pc_alerts` | `pc-alerts` | `PC Alerts` |",
            "| `startup` / `drift` / `tunnel_change` / `net_outage` / `auto_clean` / `test` | `pc_alerts` | `pc-alerts` | - |",
            "",
            f"## 6. Slash Command Catalog ({len(cmds)} Commands)",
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
