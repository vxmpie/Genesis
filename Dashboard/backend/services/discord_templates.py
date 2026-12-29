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

# --- Casual Gamer Hub v5.0 Topology Constants ---
TOPOLOGY_VERSION = 5
GUILD_HUB_NAME = "Genesis Gamer Hub"
BOT_HUB_NICK = "Genesis Core"

CATEGORY_STATS = "[00] LIVE STATUS"
CATEGORY_START = "[01] START HERE"
CATEGORY_ROBLOX = "[02] ROBLOX ARCADE"
CATEGORY_PC = "[03] PC CONTROL"
CATEGORY_FEEDS = "[04] NEWS & DROPS"
CATEGORY_CHILL = "[05] CHILL & VOICE"

ALL_CATEGORIES = (
    CATEGORY_STATS,
    CATEGORY_START,
    CATEGORY_ROBLOX,
    CATEGORY_PC,
    CATEGORY_FEEDS,
    CATEGORY_CHILL,
)

HUD_V5_PREFIXES = ("PC:", "MUMU:", "SPTS:", "KEY:")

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
    "roblox-alerts": "Dedicated alerts for MuMu crashes, script stalls, and watchdog recoveries | แจ้งเตือนเฉพาะ MuMu ค้าง สคริปต์หลุด และการกู้คืนอัตโนมัติ",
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


def _ansi_strip(text: str) -> str:
    return (
        text.replace("\x1b[32m", "")
        .replace("\x1b[33m", "")
        .replace("\x1b[36m", "")
        .replace("\x1b[31m", "")
        .replace("\x1b[0m", "")
    )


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
        spts_str = f"SPTS: {sp.get('rank', 'Live')} | {sp.get('fps', 0)}FPS"
    else:
        spts_str = "SPTS: OFFLINE"

    if ks.get("tracked"):
        state = str(ks.get("state", "armed")).upper()
        if state == "EXPIRED":
            key_str = "KEY: EXPIRED"
        else:
            key_str = f"KEY: {ks.get('short_text', format_remaining_short(ks.get('remaining_sec')))}"
    else:
        key_str = "KEY: UNTRACKED"

    return [
        f"PC: {cpu_pct}% | RAM {ram_used:.1f}/{ram_total:.0f}G"[:100],
        f"MUMU: {mumu_count} ON | {ping_ms}MS"[:100],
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
        f"**[00] LIVE STATUS** - Real-time PC, MuMu, SPTS, and Delta Key counters",
        f"**[01] START HERE** - {_ch_mention(cm, 'welcome_hub', 'welcome-hub')} | {_ch_mention(cm, 'command_guide', 'command-guide')}",
        f"**[02] ROBLOX ARCADE** - {_ch_mention(cm, 'spts_live', 'spts-live')} | {_ch_mention(cm, 'warnetopia_live', 'warnetopia-live')} | {_ch_mention(cm, 'delta_key_hub', 'delta-key-hub')} | {_ch_mention(cm, 'roblox_alerts', 'roblox-alerts')}",
        f"**[03] PC CONTROL** - {_ch_mention(cm, 'pc_console', 'pc-console')} | {_ch_mention(cm, 'pc_alerts', 'pc-alerts')}",
        f"**[04] NEWS & DROPS** - {_ch_mention(cm, 'free_games', 'free-games')} | {_ch_mention(cm, 'google_ai_radar', 'google-ai-radar')} | {_ch_mention(cm, 'tech_and_ai', 'tech-and-ai')} | {_ch_mention(cm, 'world_pulse', 'world-pulse')}",
        f"**[05] CHILL & VOICE** - {_ch_mention(cm, 'chill_chat', 'chill-chat')} | {_ch_mention(cm, 'clips_media', 'clips-media')} | {_ch_mention(cm, 'my_vault', 'my-vault')}",
    ]

    ansi_header = _ansi_block(
        [
            "\x1b[36mGENESIS GAMER HUB v5.0\x1b[0m  |  \x1b[32mSTATUS: ONLINE\x1b[0m",
            "Design: Clean 6-Section Casual Hub | Ephemeral-First Controls",
            f"Bots  : Genesis Core (System/Telemetry) + Jockie Music (Audio)",
        ]
    )

    embed = {
        "title": f"[WELCOME] {tr(mode, 'GENESIS GAMER HUB v5.0', 'ยินดีต้อนรับสู่ Genesis Gamer Hub v5.0')}",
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
        "footer": {"text": f"{GUILD_HUB_NAME} | Topology v{TOPOLOGY_VERSION} | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }

    role_options = [
        {"label": "Roblox Ping", "value": "ping_roblox", "description": "MuMu crashes, script stalls, watchdog alerts"},
        {"label": "PC Alerts", "value": "ping_pc", "description": "RAM spikes, VM disk warnings, drift alerts"},
        {"label": "Free Games", "value": "ping_games", "description": "Epic Games & 100%-off PC drops"},
        {"label": "AI & Tech", "value": "ping_ai", "description": "Gemini, Antigravity, GitHub & CVE updates"},
        {"label": "Squad", "value": "ping_squad", "description": "Squad gaming sessions and voice pings"},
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
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:welcome"},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Guide", "รีเฟรชหน้านี้"), "custom_id": "cmd:welcome_refresh"},
                {"type": 2, "style": 1, "label": tr(mode, "Command Guide", "คู่มือคำสั่ง"), "custom_id": "cmd:wall"},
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
        "title": f"[GUIDE] {tr(mode, 'COMMAND DIRECTORY', 'คู่มือคำสั่งทั้งหมด')}",
        "description": tr_block(
            mode,
            "Type `/` in any channel to trigger autocomplete. Responses are ephemeral (only you see them) so boards stay clean.",
            "พิมพ์ `/` ในช่องไหนก็ได้เพื่อดูรายการคำสั่ง ข้อความตอบกลับจะเป็นแบบส่วนตัวเพื่อไม่ให้บอร์ดรก",
        ),
        "color": 0x06B6D4,
        "fields": directory_fields[:25],
        "footer": {"text": f"Slash Commands: {len(slash_commands)} | Topology v{TOPOLOGY_VERSION} | Lang: {mode.upper()}"},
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
            "No custom macros saved yet. Use `/cmd-add` to add quick links or notes.",
            "ยังไม่มีคำสั่งลัดส่วนตัว ใช้ `/cmd-add` เพื่อเพิ่มลิงก์หรือมาโครที่ใช้บ่อยได้เลย",
        )
    )

    feed_lines: list[str] = []
    safe_feeds = feeds if isinstance(feeds, dict) else {}
    for cat in VALID_FEED_CATEGORIES:
        names = [str(f.get("name", "")) for f in safe_feeds.get(cat, []) if f.get("enabled", True)]
        feed_lines.append(f"`{cat.upper()}` ({len(names)}): {', '.join(names) if names else 'None'}")

    embed_dynamic = {
        "title": f"[MACROS & FEEDS] {tr(mode, 'CUSTOM COMMANDS & ACTIVE SOURCES', 'มาโครส่วนตัวและแหล่งข่าวที่เปิดอยู่')}",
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
                {"type": 2, "style": 1, "label": tr(mode, "Refresh Guide", "รีเฟรชคู่มือ"), "custom_id": "cmd:wall_refresh"},
                {"type": 2, "style": 2, "label": tr(mode, "List Feeds", "ดูแหล่งข่าว"), "custom_id": "cmd:feeds_list"},
                {"type": 2, "style": 3, "label": tr(mode, "Sync All Feeds", "อัปเดตข่าว"), "custom_id": "cmd:sync_intel"},
                {"type": 2, "style": 2, "label": tr(mode, "PC Console", "แผงพีซี"), "custom_id": "cmd:pc_console"},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:wall"},
            ],
        }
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
        color = 0x10B981
    else:
        status_ansi = "\x1b[31mOFFLINE\x1b[0m"
        color = 0x64748B

    wd_status = str(s.get("watchdog_status") or "OFFLINE")
    wd_color = "\x1b[32m" if wd_status.upper() == "OK" else "\x1b[33m"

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

    stealth_badge = "ON" if s.get("stealth") else "OFF"
    x2_badge = "OWNED" if s.get("x2_owned") else "NO"

    embed = {
        "title": f"[SPTS LIVE] {tr(mode, 'FLIGHT DECK TELEMETRY', 'ข้อมูลสด SPTS จาก MuMu ADB')}",
        "description": _ansi_block(flight_lines),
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
                    f"Power Sense: `{s.get('power_sense', 'Off')}` | Stealth: `{stealth_badge}`\n"
                    f"TimeCoins: `{s.get('time_coins', '0')}` (x2: `{x2_badge}`) | Deaths: `{s.get('deaths', 0)}`\n"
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
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:spts_refresh"},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu"},
                {"type": 2, "style": 2, "label": tr(mode, "Audit Summary", "สรุปย่อ"), "custom_id": "cmd:spts_audit"},
                {"type": 2, "style": 4, "label": tr(mode, "Recover Roblox", "กู้คืนเกม"), "custom_id": "cmd:recover"},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:spts"},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_warnetopia_board_payload(snap: dict | None, lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    w = snap if isinstance(snap, dict) else {}
    online = bool(w.get("online"))
    status_ansi = "\x1b[32mONLINE\x1b[0m" if online else "\x1b[31mOFFLINE\x1b[0m"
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
        "title": f"[WARNETOPIA LIVE] {tr(mode, 'SHOP & CRAFTING BOARD', 'กระดานร้านและคราฟต์สด Warnetopia')}",
        "description": panel,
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
                {"type": 2, "style": 1, "label": tr(mode, "Refresh", "รีเฟรช"), "custom_id": "cmd:warnetopia_refresh"},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu"},
                {"type": 2, "style": 4, "label": tr(mode, "Recover Roblox", "กู้คืนเกม"), "custom_id": "cmd:recover"},
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:warnetopia"},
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
        "ARMED": (0x10B981, "\x1b[32mARMED\x1b[0m"),
        "WARNING": (0xF59E0B, "\x1b[33mWARN\x1b[0m"),
        "LOCKED": (0xF97316, "\x1b[33mLOCKED\x1b[0m"),
        "EXPIRED": (0xEF4444, "\x1b[31mLOCKED\x1b[0m"),
        "UNTRACKED": (0x64748B, "\x1b[36mUNTRACKED\x1b[0m"),
    }
    color, badge_ansi = style_map.get(state, (0x64748B, "\x1b[36mUNTRACKED\x1b[0m"))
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
        "title": f"[DELTA KEY BAY] {tr(mode, 'KEY COUNTDOWN & RENEWAL HUB', 'ศูนย์นับถอยหลังและต่ออายุ Delta Key')}",
        "description": panel,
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
                {"type": 2, "style": 3, "label": tr(mode, "Paste Key (ADB)", "วางคีย์ (ADB)"), "custom_id": "cmd:key_inject_modal"},
                {"type": 2, "style": 1, "label": tr(mode, "Reset 24h Timer", "รีเซ็ต 24 ชม."), "custom_id": "cmd:key_reset"},
                {"type": 2, "style": 2, "label": tr(mode, "Sync Status", "เช็กสถานะ"), "custom_id": "cmd:key_refresh"},
                {"type": 2, "style": 4, "label": tr(mode, "Clear Key Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_delta_key"},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}


def build_roblox_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"[ROBLOX ALERTS] {tr(mode, 'WATCHDOG & CRASH FEED', 'ห้องแจ้งเตือน MuMu และ Watchdog')}",
        "description": tr_block(
            mode,
            "Receives only MuMu crashes, script stalls (with PNG screenshot), and automatic watchdog recoveries.",
            "รับเฉพาะแจ้งเตือน MuMu ล่ม สคริปต์หลุด (พร้อมภาพหน้าจอ) และการกู้คืนอัตโนมัติ",
        ),
        "color": 0x38BDF8,
        "footer": {"text": f"{GUILD_HUB_NAME} | Dedicated Roblox Alert Route | Lang: {mode.upper()}"},
        "timestamp": _utc_iso_now(),
    }
    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 4, "label": tr(mode, "Sweep Roblox Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge_roblox_alerts"},
                {"type": 2, "style": 2, "label": tr(mode, "MuMu Fleet", "ดูจอ MuMu"), "custom_id": "cmd:mumu"},
                {"type": 2, "style": 2, "label": tr(mode, "Snap MuMu", "แคปจอ"), "custom_id": "cmd:screenshot_mumu"},
                {"type": 2, "style": 1, "label": tr(mode, "Recover All", "กู้คืนทุกจอ"), "custom_id": "cmd:recover"},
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
        "title": f"[PC CONSOLE] {tr(mode, 'CLEAN HARDWARE & SYSTEM CONTROL', 'แผงควบคุมพีซีและบำรุงรักษา')}",
        "description": panel,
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
        {"label": "Preview Deep Clean", "value": "clean_preview", "description": "Scan reclaimable cache size before deleting"},
        {"label": "Run Deep Clean", "value": "clean", "description": "Execute safe system & cache deep clean"},
        {"label": "Compact Stopped VDI", "value": "compact_vdi", "description": "Compact offline MuMu VDI disks safely"},
        {"label": "Trim VM Cache", "value": "trim_vm", "description": "Trim caches inside running MuMu VMs"},
        {"label": f"Toggle Auto-Clean ({'ON' if auto_on else 'OFF'})", "value": "toggle_auto_clean", "description": "Switch scheduled daily auto clean"},
        {"label": "Top 10 Processes", "value": "processes", "description": "Show top 10 RAM consumers on host"},
        {"label": "Omni-Briefing", "value": "briefing", "description": "Full hardware + weather + markets + AI briefing"},
    ]

    components = [
        {
            "type": 1,
            "components": [
                {"type": 2, "style": 1, "label": tr(mode, "Live Status", "สถานะเครื่อง"), "custom_id": "cmd:status"},
                {"type": 2, "style": 3, "label": tr(mode, "RAM Boost", "เคลียร์แรม"), "custom_id": "cmd:boost"},
                {"type": 2, "style": 2, "label": tr(mode, "MuMu Fleet", "จอ MuMu"), "custom_id": "cmd:mumu"},
                {"type": 2, "style": 2, "label": tr(mode, "Snap Desktop", "แคปจอคอม"), "custom_id": "cmd:screenshot_host"},
                {"type": 2, "style": 4, "label": tr(mode, "Clear All Alerts", "ล้างแจ้งเตือนหมด"), "custom_id": "cmd:purge_all_alerts"},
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
                {"type": 2, "style": 3, "label": lang_button_label(mode), "custom_id": "cmd:lang_cycle:bridge"},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Console", "รีเฟรชแผง"), "custom_id": "cmd:deck_refresh"},
            ],
        },
    ]
    return {"embeds": [embed], "components": components}


def build_pc_alerts_header_payload(lang: str | None = "dual") -> dict:
    mode = normalize_lang(lang)
    embed = {
        "title": f"[PC ALERTS] {tr(mode, 'SYSTEM & HARDWARE GUARD FEED', 'ห้องแจ้งเตือนระบบและฮาร์ดแวร์พีซี')}",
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
                {"type": 2, "style": 4, "label": tr(mode, "Sweep PC Alerts", "ล้างแจ้งเตือน"), "custom_id": "cmd:purge"},
                {"type": 2, "style": 3, "label": tr(mode, "RAM Boost", "เคลียร์แรม"), "custom_id": "cmd:boost"},
                {"type": 2, "style": 1, "label": tr(mode, "Live Status", "สถานะเครื่อง"), "custom_id": "cmd:status"},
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
        },
        {
            "label": "Tech & GitHub Trending",
            "value": "tech",
            "description": "Hacker News and GitHub trending repos",
            "default": active_tab == "tech",
        },
        {
            "label": "Cyber CVE Radar",
            "value": "cve",
            "description": "CISA Known Exploited Vulnerabilities",
            "default": active_tab == "cve",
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
        "title": f"[MY VAULT] {tr(mode, 'PERSONAL NOTES & DROPZONE', 'คลังโน้ตและลิงก์ส่วนตัว')}",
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
                {"type": 2, "style": 1, "label": tr(mode, "Add Quick Note", "จดโน้ตด่วน"), "custom_id": "cmd:vault_note_modal"},
                {"type": 2, "style": 2, "label": tr(mode, "Refresh Vault Card", "รีเฟรชการ์ด"), "custom_id": "cmd:vault_refresh"},
            ],
        }
    ]
    return {"embeds": [embed], "components": components}
