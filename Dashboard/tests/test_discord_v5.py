import asyncio
import copy
import json
import re
import sys
import tokenize
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.core.config import DEFAULT_ALERTS_CONFIG  # noqa: E402
from backend.services import (  # noqa: E402
    bridge_sync,
    discord_bot,
    discord_charts,
    discord_notifier,
    discord_ops,
    discord_roblox,
    discord_templates,
    intel_feeds,
    mumu_monitor,
    roblox_watchdog,
)
from backend.services.discord_notifier import DiscordNotifier, NotificationEvent  # noqa: E402

_EMOJI_RE = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")
_DASH_RE = re.compile(r"[\u2013\u2014]")
_FAKE_PNG = b"\x89PNG\r\n\x1a\n" + (b"\x00" * 64)


# --- Formatters, v5.1 Emoji Theme & Comment Hygiene Tests ---
class TestDiscordV51TemplatesAndHygiene(unittest.TestCase):
    def test_v51_topology_icons_and_native_component_emojis(self) -> None:
        self.assertEqual(discord_templates.TOPOLOGY_VERSION, 8)
        self.assertEqual(len(discord_templates.ALL_CATEGORIES), 7)
        self.assertEqual(discord_templates.CATEGORY_STATS, "\U0001F4CA LIVE STATUS")
        self.assertEqual(discord_templates.CATEGORY_START, "\u2728 START HERE")
        self.assertEqual(discord_templates.CATEGORY_SPTS, "\u2694\uFE0F SPTS COMMAND")
        self.assertEqual(discord_templates.CATEGORY_ROBLOX, "\U0001F3AE ROBLOX & MUMU")
        self.assertEqual(discord_templates.CATEGORY_PC, "\U0001F5A5\uFE0F PC CONTROL")
        self.assertEqual(discord_templates.CATEGORY_FEEDS, "\U0001F4F0 NEWS & DROPS")
        self.assertEqual(discord_templates.CATEGORY_CHILL, "\U0001F6CB\uFE0F CHILL & VOICE")

        self.assertIn("spts-live", discord_templates.CHANNEL_NAMES["spts_live"])
        self.assertIn("spts-milestones", discord_templates.CHANNEL_NAMES["spts_milestones"])
        self.assertIn("spts-alerts", discord_templates.CHANNEL_NAMES["spts_alerts"])
        self.assertIn("mumu-recovery", discord_templates.CHANNEL_NAMES["roblox_alerts"])
        self.assertIn("\u30fb", discord_templates.CHANNEL_NAMES["pc_console"])
        self.assertEqual(discord_templates.CHANNEL_NAMES["voice_lobby"], "\U0001F3A7 Lobby")

        spts_snap = {
            "online": True,
            "serial": "127.0.0.1:16416",
            "version": "v8.5.0",
            "rank": "Overlord",
            "tp": "1.2B",
            "fs": "500T",
            "bt": "10Qa",
            "pp": "2.4T",
            "tokens": "15.2K",
            "shards": "340",
            "mode": "AutoFarm",
            "zone": "Plasma Gym",
            "doing": "Training FS",
            "kills_hr": "120",
            "shards_hr": "45",
            "fs_hr": "13.6Oc",
            "active_quest": "All Main Quests Complete (#31)",
            "eta_text": "14m",
            "progress_pct": 82.0,
            "next_bp": "Next Tier (62% | x10)",
            "guardian_m1": "500/500 (DONE)",
            "guardian_m2": "DONE",
            "power_sense": "ACTIVE",
            "time_coins": "850",
            "time_coins_num": 850,
            "x2_owned": True,
            "x2_shortfall": 0,
            "delta_key": {"tracked": True, "state": "armed", "remaining_sec": 36000, "short_text": "10h 0m", "expires_at": 1800000000, "renewed_at": 1799913600, "source": "manual_reset", "serial": "127.0.0.1:16416"},
            "fps": 60,
            "ram_mb": 1240.5,
            "remotes_min": 18.2,
            "deaths": 0,
            "stealth": True,
            "watchdog_status": "OK",
            "update_guard_paused": False,
            "place_version": 1590,
            "spts_hud_rate_str": "13.6Oc/h \u00b7 507M",
            "top_yields": ["Z12: 507M/h (4.2s)"],
            "updated_at": "2026-12-29 13:00:00",
        }
        warn_snap = {
            "online": True,
            "serial": "127.0.0.1:16416",
            "lot_id": 3,
            "fps": 55,
            "ram_mb": 980.0,
            "recent_crafts": ["Craft GPU (tier=4)"],
            "recent_logs": ["[13:00:00] ACT craft_gpu"],
            "updated_at": "2026-12-29 13:00:00",
        }
        payloads = [
            discord_templates.build_welcome_hub_payload({"core": "1", "music": "2"}, {"spts_live": "3"}, "dual"),
            discord_templates.build_command_guide_payload(discord_bot.SLASH_COMMANDS, [], {"google": []}, "dual"),
            discord_templates.build_spts_board_payload(spts_snap, "dual"),
            discord_templates.build_warnetopia_board_payload(warn_snap, "dual"),
            discord_templates.build_delta_key_hub_payload(spts_snap["delta_key"], "dual"),
            discord_templates.build_spts_milestones_header_payload("dual"),
            discord_templates.build_spts_alerts_header_payload("dual"),
            discord_templates.build_roblox_alerts_header_payload("dual"),
            discord_templates.build_pc_console_payload(lang="dual"),
            discord_templates.build_pc_alerts_header_payload("dual"),
            discord_templates.build_vault_header_payload("dual"),
            discord_templates.attach_tech_tab_menu({"embeds": [], "components": []}, "cve", "dual"),
        ]
        for p in payloads:
            dumped = json.dumps(p, ensure_ascii=False)
            self.assertIsNone(_DASH_RE.search(dumped), f"Em/En dash found in template: {dumped[:120]}")
            for row in p.get("components", []):
                for comp in row.get("components", []):
                    if comp.get("type") == 2:
                        self.assertIn("emoji", comp, f"Button missing native emoji: {comp}")
                        self.assertTrue(comp["emoji"].get("name"))
                    elif comp.get("type") == 3:
                        for opt in comp.get("options", []):
                            self.assertIn("emoji", opt, f"Select option missing native emoji: {opt}")
                            self.assertTrue(opt["emoji"].get("name"))

        guide_card = discord_templates.build_command_guide_payload(discord_bot.SLASH_COMMANDS, [], {}, "dual")
        guide_ids = {c.get("custom_id") for row in guide_card["components"] for c in row.get("components", [])}
        self.assertIn("cmd:macro_add_modal", guide_ids)
        self.assertIn("cmd:server_blueprint", guide_ids)

        hud = discord_templates.format_v5_hud_channel_names(
            {"cpu": {"total_percent": 24}, "ram": {"used_gb": 14, "total_gb": 32}, "network": {"roblox_ping_ms": 42}},
            {"count": 1},
            spts_snap,
            spts_snap["delta_key"],
        )
        self.assertEqual(hud[0], "\U0001F5A5\uFE0F PC: 24% \u00b7 14/32G")
        self.assertEqual(hud[1], "\U0001F4F1 MuMu: 1 ON \u00b7 42ms")
        self.assertEqual(hud[2], "\u2694\uFE0F SPTS: 13.6Oc/h \u00b7 507M")
        self.assertEqual(hud[3], "\U0001F511 Key: 10h 0m")

        hud_offline = discord_templates.format_v5_hud_channel_names({}, {}, {"online": False}, {"tracked": False})
        self.assertEqual(hud_offline[2], "\u2694\uFE0F SPTS: OFFLINE")
        self.assertEqual(hud_offline[3], "\u26AA Key: Untracked")

    def test_zero_emojis_in_python_comments_across_services(self) -> None:
        svc_dir = Path(DASHBOARD_DIR) / "backend" / "services"
        for fname in ("discord_charts.py", "discord_roblox.py", "discord_templates.py", "discord_bot.py", "discord_notifier.py", "intel_feeds.py"):
            fpath = svc_dir / fname
            with fpath.open("rb") as fh:
                for tok in tokenize.tokenize(fh.readline):
                    if tok.type == tokenize.COMMENT:
                        self.assertIsNone(_EMOJI_RE.search(tok.string), f"Emoji in comment {fname}:{tok.start[0]}")
                        self.assertIsNone(_DASH_RE.search(tok.string), f"Em/En dash in comment {fname}:{tok.start[0]}")

    def test_short_num_and_ansi_bar(self) -> None:
        self.assertEqual(discord_roblox.format_short_num(999), "999")
        self.assertEqual(discord_roblox.format_short_num(1500), "1.50K")
        self.assertEqual(discord_roblox.format_short_num(2_500_000_000), "2.50B")
        self.assertEqual(discord_roblox.format_short_num(3e15), "3.00Qa")
        self.assertEqual(discord_roblox.format_short_num(4e33), "4.00Dc")

        self.assertIn("\x1b[32m", discord_roblox.build_ansi_bar(85))
        self.assertIn("\x1b[33m", discord_roblox.build_ansi_bar(55))
        self.assertIn("\x1b[36m", discord_roblox.build_ansi_bar(25))
        self.assertIn("\x1b[36m[>---------] 5.00%", discord_roblox.build_ansi_bar(5))
        self.assertIn("\x1b[31m[----------] 0%", discord_roblox.build_ansi_bar(0))


# --- Real v8.5.0 Schema Fidelity & Key Sanitization Tests ---
class TestDiscordRobloxBridgeV51(unittest.TestCase):
    def test_real_v850_spts_and_warnetopia_schema_mapping(self) -> None:
        real_spts_v850 = {
            "version": "v8.5.0",
            "rankName": "Overlord",
            "timestamp": "2026-12-29 14:00:00",
            "stats": {"TP": 1.5e24, "FS": 2.4e27, "BT": 9.1e27, "PP": 8.0e21, "Tokens": 95000, "Shards": 12400},
            "rates": {"Kills": 412.0, "Shards": 507000000.0, "FS": 1.36e28, "Tokens": 12000.0, "BT": 5e26, "PP": 1e20},
            "activeMode": "Blitz",
            "currentZone": "Zone 12",
            "doing": "Blitz Farming",
            "nextQuestSummary": "All Main Quests Complete (#31)",
            "trainingEta": {
                "questLabel": "BT Training Goal",
                "current": 75,
                "req": 100,
                "etaText": "12 minutes",
                "etaShortText": "12m",
                "stat": "BT",
                "ratePerSec": 1e22,
            },
            "btLadder": {
                "nextBreakpoint": {
                    "label": "Titan IV",
                    "progressPct": 64.2,
                    "req": 1e28,
                    "jumpMult": 10,
                    "stat": "BT",
                }
            },
            "blitzYield": [
                {"zoneId": 8, "shardsPerHr": 120_000_000, "waveRespawnSec": 5.5, "samples": 10},
                {"zoneId": 12, "shardsPerHr": 507_000_000, "waveRespawnSec": 4.2, "samples": 14},
                {"zoneId": 10, "shardsPerHr": 310_000_000, "waveRespawnSec": 4.8, "samples": 9},
                {"zoneId": 5, "shardsPerHr": 50_000_000, "waveRespawnSec": 6.0, "samples": 5},
            ],
            "perf": {"fps": 59, "ramMB": 1423.7},
            "guardianAutopilot": {
                "mission1Pts": 500,
                "mission1Goal": 500,
                "mission2Min": 180,
                "mission2Goal": 300,
                "unlocked": True,
                "powerSenseUnlocked": False,
                "powerSenseActive": False,
                "status": "Active",
            },
            "v138Live": {
                "guardian": {"mission1Pts": 500, "mission1Goal": 500, "mission2Min": 180, "mission2Goal": 300, "unlocked": True, "powerSenseUnlocked": False},
                "powerSense": {"active": True},
            },
            "timeCoins": {"coins": 620, "x2SkillSpeed": {"owned": False}},
            "timeCoinOffers": {"coins": 620, "x2Owned": True, "x2Shortfall": 0},
            "updateGuard": {"placeVersion": 1590, "paused": False},
            "remotesPerMin": 21.4,
            "deaths": 2,
            "strictStealth": True,
            "rateHealth": {"status": "OK"},
        }
        real_warn = {
            "lotId": 4,
            "exportedAt": "2026-12-29 14:00:05",
            "perf": {"fps": 52, "robloxMemMb": 994.3},
            "byteHistory": [{"name": "byte_craft", "detail": "tier=5"}],
            "logs": [{"time": "14:00:01", "name": "order_done", "detail": "ok"}],
        }
        fake_key = {"renewedAt": 1700000000, "expiresAt": 1700086400, "durationSec": 86400, "source": "manual_reset"}

        def fake_read(_adb, _serial, remote_path):
            if remote_path == discord_roblox.SPTS_DIAG_REMOTE_PATH:
                return real_spts_v850
            if remote_path == discord_roblox.WARNETOPIA_DIAG_REMOTE_PATH:
                return real_warn
            if remote_path == discord_roblox.DELTA_KEY_STATE_REMOTE_PATH:
                return fake_key
            return None

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", side_effect=fake_read):
            sp = discord_roblox.get_live_spts_snapshot()
            wn = discord_roblox.get_live_warnetopia_snapshot()

        self.assertTrue(sp["online"])
        self.assertEqual(sp["kills_hr"], "412")
        self.assertEqual(sp["shards_hr"], "507M")
        self.assertEqual(sp["fs_hr"], "13.6Oc")
        self.assertEqual(sp["active_quest"], "BT Training Goal")
        self.assertAlmostEqual(sp["progress_pct"], 75.0, places=1)
        self.assertEqual(sp["eta_text"], "12m")
        self.assertEqual(sp["next_bp"], "Titan IV (64.2% | x10)")
        self.assertNotIn("{", sp["next_bp"])
        self.assertEqual(
            sp["top_yields"],
            ["Z12: 507M/h (4.2s)", "Z10: 310M/h (4.8s)", "Z8: 120M/h (5.5s)"],
        )
        self.assertEqual(sp["ram_mb"], 1423.7)
        self.assertEqual(sp["guardian_m1"], "500/500 (DONE)")
        self.assertEqual(sp["guardian_m2"], "180/300m")
        self.assertEqual(sp["power_sense"], "ACTIVE")
        self.assertEqual(sp["time_coins_num"], 620)
        self.assertTrue(sp["x2_owned"])
        self.assertEqual(sp["x2_shortfall"], 0)
        self.assertEqual(sp["place_version"], 1590)
        self.assertFalse(sp["update_guard_paused"])
        self.assertEqual(sp["spts_hud_rate_str"], "13.6Oc/h \u00b7 507M")

        self.assertTrue(wn["online"])
        self.assertEqual(wn["ram_mb"], 994.3)
        self.assertEqual(wn["lot_id"], 4)

    def test_string_next_quest_summary_fallback(self) -> None:
        diag = {
            "version": "v8.5.0",
            "rankName": "Overlord",
            "nextQuestSummary": "All Main Quests Complete (#31)",
            "trainingEta": {},
            "stats": {},
            "rates": {},
            "perf": {"ramMB": 512.0},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=diag):
            sp = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(sp["active_quest"], "All Main Quests Complete (#31)")
        self.assertEqual(sp["ram_mb"], 512.0)

    def test_inject_delta_key_sanitizes_and_never_leaks_raw_key(self) -> None:
        raw_secret = "SECRET_DELTA_KEY_98765;rm -rf /"
        sanitized = discord_roblox.sanitize_delta_key(raw_secret)
        self.assertNotIn(";", sanitized)
        self.assertEqual(discord_roblox.sanitize_delta_key("A" * 260), "")
        self.assertEqual(discord_roblox.sanitize_delta_key("   \n\t  "), "")

        cmds: list[list[str]] = []

        def fake_run(cmd, **_kw):
            cmds.append(list(cmd))
            return MagicMock(returncode=0, stdout="ok")

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox.subprocess, "run", side_effect=fake_run), patch.object(
            discord_roblox, "sync_delta_key_state_to_device", return_value=(True, {"expiresAt": 1700086400})
        ):
            res = discord_roblox.inject_delta_key_adb("MY_LIVE_SECRET_KEY_4321", reset_timer=True)

        self.assertTrue(res["ok"])
        self.assertTrue(res["timer_reset"])
        self.assertEqual(res["expires_at"], 1700086400)
        self.assertNotIn("MY_LIVE_SECRET_KEY_4321", res["detail"])
        self.assertIn("****4321", res["detail"])
        self.assertTrue(any("pending_delta_key.txt" in " ".join(c) for c in cmds))


# --- Smart Multi-Channel Alert Router & Critical Ping Tests ---
class TestDiscordNotifierSmartRouter(unittest.IsolatedAsyncioTestCase):
    async def test_routes_pc_roblox_delta_key_pings_and_webhook_fallback(self) -> None:
        bot_calls: list[tuple[str, str, dict]] = []
        bot_mp_calls: list[tuple[str, bytes, str]] = []
        webhook_calls: list[tuple[str, dict]] = []

        def fake_bot_http(method: str, url: str, _token: str, payload: dict | None):
            bot_calls.append((method, url, payload or {}))
            return 200, {}, '{"id": "m1"}'

        def fake_bot_mp(url: str, _token: str, _payload: dict, file_bytes: bytes, filename: str):
            bot_mp_calls.append((url, file_bytes, filename))
            return 200, {}, '{"id": "m2"}'

        def fake_wh(url: str, payload: dict):
            webhook_calls.append((url, payload))
            return 204, {}, ""

        cfg = {
            "alerts": {
                **copy.deepcopy(DEFAULT_ALERTS_CONFIG),
                "discord_bot_token": "FAKE_TOKEN",
                "discord_webhook_url": "https://example.invalid/fallback-hook",
                "min_alert_interval_seconds": 5,
            }
        }
        station = {
            "channel_ids": {"delta_key": "1001", "roblox_alerts": "1002", "pc_alerts": "1003"},
            "roles": {"ping_roblox": "9001", "ping_pc": "9002"},
        }

        n = DiscordNotifier(
            config_provider=lambda: cfg,
            http_sender=fake_wh,
            bot_http_fn=fake_bot_http,
            bot_multipart_fn=fake_bot_mp,
            station_state_provider=lambda: station,
            event_logger=lambda *_args: None,
            broadcaster=None,
        )
        n.start(asyncio.get_running_loop())
        try:
            n.enqueue(NotificationEvent("delta_key_alert", "warning", "Key Warn", "30m left", "k1"))
            n.enqueue(NotificationEvent("script_dead", "critical", "Script Dead", "240s", "s1", attachment_png=_FAKE_PNG, attachment_filename="s.png"))
            n.enqueue(NotificationEvent("mumu_crash", "critical", "MuMu Crash", "slot 1", "mc1"))
            n.enqueue(NotificationEvent("watchdog_recovery", "recovery", "Recovered", "slot 1", "wr1"))
            n.enqueue(NotificationEvent("ram_critical", "critical", "RAM High", "95%", "rc1"))
            n.enqueue(NotificationEvent("auto_clean", "info", "Cleaned", "200MB", "ac1"))
            n.enqueue(NotificationEvent("custom_unmapped", "info", "Fallback", "hook", "fb1"))
            await asyncio.wait_for(n._queue.join(), timeout=2.0)
        finally:
            await n.stop()

        mumu_call = next(p for _, u, p in bot_calls if "/channels/1002/messages" in u and "MuMu Crash" in p["embeds"][0]["title"])
        self.assertEqual(mumu_call.get("content"), "<@&9001>")
        self.assertEqual(mumu_call.get("allowed_mentions"), {"roles": ["9001"]})

        ram_call = next(p for _, u, p in bot_calls if "/channels/1003/messages" in u and "RAM High" in p["embeds"][0]["title"])
        self.assertEqual(ram_call.get("content"), "<@&9002>")
        self.assertEqual(ram_call.get("allowed_mentions"), {"roles": ["9002"]})

        info_call = next(p for _, u, p in bot_calls if "/channels/1003/messages" in u and "Cleaned" in p["embeds"][0]["title"])
        self.assertNotIn("content", info_call)

        self.assertEqual(len(bot_mp_calls), 1)
        self.assertIn("/channels/1002/messages", bot_mp_calls[0][0])
        self.assertEqual(len(webhook_calls), 1)

    async def test_auto_purge_excludes_pinned_board_messages(self) -> None:
        captured_exclude: set[str] = set()

        async def fake_purge(**kwargs):
            captured_exclude.update(kwargs.get("exclude_message_ids") or ())
            return {"ok": True, "deleted_count": 0}

        cfg = {
            "alerts": {
                **copy.deepcopy(DEFAULT_ALERTS_CONFIG),
                "discord_bot_token": "FAKE_TOKEN",
                "discord_channel_id": "1003",
                "auto_purge_enabled": True,
            }
        }
        station = {
            "board_message_ids": {"pc_alerts": "pin_pc_1", "pc_console": "pin_console_2"},
            "intel_message_ids": {"google": "pin_google_3"},
        }
        with patch.object(discord_notifier, "purge_discord_channel_messages", side_effect=fake_purge):
            await discord_notifier.run_auto_discord_purge(
                on_startup=False,
                config_provider=lambda: cfg,
                station_state_provider=lambda: station,
            )
        self.assertEqual(captured_exclude, {"pin_pc_1", "pin_console_2", "pin_google_3"})


# --- Phase 9B Modals, Blueprint, CVE Tab, Milestones & v5->v5.1 Migration ---
class TestDiscordV51FeaturesAndMigration(unittest.IsolatedAsyncioTestCase):
    async def test_macro_add_modal_and_server_blueprint_and_cve_tab(self) -> None:
        api_calls: list[tuple[str, str, dict | None]] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            api_calls.append((method, path, payload))
            return 204, {}, ""

        mock_state = {
            "guild_id": "g1",
            "roles": {"owner": "r1"},
            "channel_ids": {"command_guide": "c_guide", "tech_and_ai": "c_tech"},
        }
        svc = discord_bot.DiscordBotService()

        with patch.object(discord_bot, "load_station_state", return_value=mock_state), patch.object(
            discord_bot, "save_station_state"
        ), patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "upsert_custom_command", return_value={"action": "added", "command": {"name": "dash", "description": "Open UI", "response": "https://node.ts.net"}}
        ) as mock_upsert, patch.object(
            discord_bot, "refresh_command_guide", new_callable=AsyncMock
        ) as mock_ref_guide, patch.object(
            discord_bot, "fetch_cyber_cve_intel", return_value={"embeds": [{"title": "CVE"}], "components": []}
        ) as mock_cve:
            await svc._handle_interaction(
                {
                    "id": "m_open",
                    "token": "t_open",
                    "application_id": "a1",
                    "type": 3,
                    "channel_id": "c_guide",
                    "data": {"component_type": 2, "custom_id": "cmd:macro_add_modal"},
                },
                "tok",
            )
            open_cb = api_calls[-1][2]
            self.assertEqual(open_cb["type"], 9)
            self.assertEqual(open_cb["data"]["custom_id"], "modal:macro_add")
            self.assertEqual(len(open_cb["data"]["components"]), 3)

            await svc._handle_interaction(
                {
                    "id": "m_sub",
                    "token": "t_sub",
                    "application_id": "a1",
                    "type": 5,
                    "channel_id": "c_guide",
                    "data": {
                        "custom_id": "modal:macro_add",
                        "components": [
                            {"components": [{"custom_id": "macro_name", "value": "dash"}]},
                            {"components": [{"custom_id": "macro_desc", "value": "Open UI"}]},
                            {"components": [{"custom_id": "macro_resp", "value": "https://node.ts.net"}]},
                        ],
                    },
                },
                "tok",
            )
            mock_upsert.assert_called_once_with("dash", "Open UI", "https://node.ts.net")
            mock_ref_guide.assert_awaited_once()

            await svc._handle_interaction(
                {
                    "id": "tab_cve",
                    "token": "t_cve",
                    "application_id": "a1",
                    "type": 3,
                    "channel_id": "c_tech",
                    "data": {"component_type": 3, "custom_id": "sel:tech_tab", "values": ["cve"]},
                },
                "tok",
            )
            mock_cve.assert_called_once()

        with patch.object(discord_bot, "load_station_state", return_value=mock_state):
            bp_payload, bp_files = await discord_bot._execute_command_action("server-blueprint")
        self.assertEqual(bp_payload["attachments"][0]["filename"], "genesis_gamer_hub_blueprint.md")
        self.assertIsNotNone(bp_files)
        md_content = bp_files[0][2].decode("utf-8")
        self.assertIn("Seven-Section Topology", md_content)
        self.assertIn("Role Hierarchy", md_content)
        self.assertIn("Smart Multi-Channel Alert Routing Matrix", md_content)
        self.assertIn("2-Way SPTS Remote Control Matrix", md_content)
        self.assertIn("Pure-Python PNG Chart Engine", md_content)
        self.assertIn("/server-doctor", md_content)
        body, _ctype = discord_bot.encode_multipart_form_data(bp_payload, bp_files)
        self.assertIn(b"Content-Type: text/markdown; charset=utf-8", body)

        mock_cisa = {
            "vulnerabilities": [
                {
                    "cveID": "CVE-2026-1234",
                    "vendorProject": "Microsoft",
                    "product": "Exchange",
                    "vulnerabilityName": "Zero-Day RCE",
                    "dateAdded": "2026-12-28",
                    "dueDate": "2027-01-18",
                    "knownRansomwareCampaignUse": "Known",
                }
            ]
        }
        with patch.object(intel_feeds, "_fetch_json", return_value=mock_cisa):
            cve_board = intel_feeds.fetch_cyber_cve_intel(limit=3, lang="dual")
        self.assertIn("CVE-2026-1234", json.dumps(cve_board))
        self.assertIn("RANSOMWARE", json.dumps(cve_board))

    async def test_spts_milestone_alerts_seed_silently_and_dedupe(self) -> None:
        posted: list[dict] = []
        state: dict = {
            "channel_ids": {"roblox_alerts": "ch_r_alerts"},
            "roles": {"ping_roblox": "r_rblx"},
        }

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            if method == "POST" and "/channels/ch_r_alerts/messages" in path:
                posted.append(payload or {})
                return 200, {"id": "a1"}, ""
            return 200, {}, ""

        base_snap = {
            "online": True,
            "rank": "Titan",
            "time_coins_num": 500,
            "x2_owned": False,
            "power_sense": "Locked",
            "update_guard_paused": False,
            "place_version": 1590,
            "watchdog_status": "OK",
            "doing": "Farming",
        }

        with patch.object(discord_bot, "load_station_state", side_effect=lambda: state), patch.object(
            discord_bot, "save_station_state", side_effect=lambda s: state.update(s)
        ), patch.object(discord_bot, "_discord_api", side_effect=fake_api):
            first = await discord_bot.check_and_dispatch_spts_milestones("FAKE_TOK", base_snap)
            self.assertEqual(first, [])
            self.assertEqual(len(posted), 0)

            upgraded_snap = dict(
                base_snap,
                rank="Overlord",
                time_coins_num=805,
                power_sense="UNLOCKED",
                update_guard_paused=True,
                place_version=1591,
                watchdog_status="STALLED",
            )
            fired = await discord_bot.check_and_dispatch_spts_milestones("FAKE_TOK", upgraded_snap)
            self.assertEqual(
                set(fired),
                {"rank_up", "x2_skill_speed_ready", "powersense_unlocked", "update_guard", "watchdog_stalled"},
            )
            self.assertEqual(len(posted), 5)
            self.assertTrue(all(p.get("content") == "<@&r_rblx>" for p in posted))

            repeat = await discord_bot.check_and_dispatch_spts_milestones("FAKE_TOK", upgraded_snap)
            self.assertEqual(repeat, [])
            self.assertEqual(len(posted), 5)

    async def test_provision_migrates_v5_plain_names_to_v51_emoji_in_place(self) -> None:
        channels = [
            {"id": "cat_0", "name": "[00] LIVE STATUS", "type": 4},
            {"id": "cat_1", "name": "[01] START HERE", "type": 4},
            {"id": "cat_2", "name": "[02] ROBLOX ARCADE", "type": 4},
            {"id": "cat_3", "name": "[03] PC CONTROL", "type": 4},
            {"id": "cat_4", "name": "[04] NEWS & DROPS", "type": 4},
            {"id": "cat_5", "name": "[05] CHILL & VOICE", "type": 4},
            {"id": "c_welcome", "name": "welcome-hub", "type": 0, "parent_id": "cat_1"},
            {"id": "c_guide", "name": "command-guide", "type": 0, "parent_id": "cat_1"},
            {"id": "c_spts", "name": "spts-live", "type": 0, "parent_id": "cat_2"},
            {"id": "c_pc", "name": "pc-console", "type": 0, "parent_id": "cat_3"},
            {"id": "c_chill", "name": "chill-chat", "type": 0, "parent_id": "cat_5"},
            {"id": "v_lobby", "name": "Lobby", "type": 2, "parent_id": "cat_5"},
        ]
        next_id = 7000
        created_names: list[str] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            nonlocal next_id
            if method == "GET" and path == "/users/@me":
                return 200, {"id": "bot_1"}, ""
            if method == "GET" and path == "/channels/c_pc_alerts":
                return 200, {"id": "c_pc_alerts", "guild_id": "g_1"}, ""
            if method == "GET" and path == "/guilds/g_1":
                return 200, {"id": "g_1", "owner_id": "owner_1"}, ""
            if method == "GET" and path == "/guilds/g_1/roles":
                return 200, [], ""
            if method == "POST" and path == "/guilds/g_1/roles":
                next_id += 1
                return 200, {"id": f"r_{next_id}", "name": (payload or {}).get("name", "")}, ""
            if method == "GET" and path == "/guilds/g_1/channels":
                return 200, list(channels), ""
            if method == "POST" and path == "/guilds/g_1/channels":
                next_id += 1
                obj = {"id": f"c_{next_id}", **(payload or {})}
                channels.append(obj)
                created_names.append(obj["name"])
                return 200, obj, ""
            if method == "PATCH" and path.startswith("/channels/"):
                cid = path.split("/")[-1]
                for c in channels:
                    if c["id"] == cid:
                        c.update(payload or {})
                        return 200, c, ""
                return 404, {}, ""
            if method == "PUT" and path.endswith("/commands"):
                return 200, [], ""
            return 200, {}, ""

        saved_state: dict = {
            "topology_version": 5,
            "channel_ids": {
                "welcome_hub": "c_welcome",
                "command_guide": "c_guide",
                "spts_live": "c_spts",
                "pc_console": "c_pc",
                "chill_chat": "c_chill",
            },
        }

        with patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "load_station_state", side_effect=lambda: dict(saved_state)
        ), patch.object(discord_bot, "save_station_state", side_effect=lambda s: saved_state.update(s)), patch.object(
            discord_bot, "format_hud_channel_names", return_value=["\U0001F5A5\uFE0F PC: 10%", "\U0001F4F1 MuMu: 1 ON", "\u2694\uFE0F SPTS: Live", "\U0001F511 Key: 12h"]
        ), patch.object(discord_bot, "check_local_antigravity_delta_sync", return_value=([], False)), patch.object(
            discord_bot, "check_google_external_feeds_delta_sync", return_value=([], False)
        ), patch.object(discord_bot, "refresh_welcome_hub", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_command_guide", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_spts_board", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_warnetopia_board", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_delta_key_hub", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_alert_headers", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_pc_console", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_vault_header", new_callable=AsyncMock
        ), patch.object(discord_bot, "sync_intel_channels", new_callable=AsyncMock, return_value={"ok": True}):
            res = await discord_bot.provision_guild_station("FAKE_TOKEN", "c_pc_alerts")

        self.assertTrue(res["ok"])
        self.assertEqual(res["topology_version"], 8)
        self.assertEqual(saved_state["channel_ids"]["welcome_hub"], "c_welcome")
        self.assertEqual(saved_state["channel_ids"]["spts_live"], "c_spts")
        self.assertEqual(saved_state["channel_ids"]["pc_console"], "c_pc")
        self.assertIn("spts_milestones", saved_state["channel_ids"])
        self.assertIn("spts_alerts", saved_state["channel_ids"])
        by_id = {c["id"]: c["name"] for c in channels}
        by_id_obj = {c["id"]: c for c in channels}
        spts_cat_id = by_id_obj[saved_state["channel_ids"]["spts_milestones"]]["parent_id"]
        self.assertEqual(by_id[spts_cat_id], discord_templates.CATEGORY_SPTS)
        self.assertEqual(by_id_obj["c_spts"]["parent_id"], spts_cat_id)
        self.assertEqual(by_id_obj[saved_state["channel_ids"]["spts_alerts"]]["parent_id"], spts_cat_id)
        self.assertEqual(by_id["cat_2"], discord_templates.CATEGORY_ROBLOX)
        self.assertEqual(by_id["c_welcome"], discord_templates.CHANNEL_NAMES["welcome_hub"])
        self.assertEqual(by_id["c_spts"], discord_templates.CHANNEL_NAMES["spts_live"])
        self.assertEqual(by_id["c_pc"], discord_templates.CHANNEL_NAMES["pc_console"])
        self.assertEqual(by_id["v_lobby"], discord_templates.CHANNEL_NAMES["voice_lobby"])
        self.assertEqual(by_id["cat_0"], discord_templates.CATEGORY_STATS)
        self.assertNotIn(discord_templates.CHANNEL_NAMES["welcome_hub"], created_names)
        self.assertNotIn(discord_templates.CHANNEL_NAMES["spts_live"], created_names)
        self.assertNotIn(discord_templates.CHANNEL_NAMES["voice_lobby"], created_names)


# --- Phase 11 (v5.2) Portfolio Sellable Edition Tests ---
class TestDiscordV52PortfolioEdition(unittest.IsolatedAsyncioTestCase):
    def test_channel_name_normalization_strips_fe0f_and_eliminates_patch_loops(self) -> None:
        self.assertEqual(
            discord_templates.normalize_discord_channel_name("\u2694\uFE0F\u30fbspts-live", 0),
            "\u2694\u30fbspts-live",
        )
        self.assertEqual(
            discord_templates.normalize_discord_channel_name("\U0001F39B\uFE0F\u30fbPC-Console", 0),
            "\U0001F39B\u30fbpc-console",
        )
        for ch_key, ch_name in discord_templates.CHANNEL_NAMES.items():
            if not ch_key.startswith("voice_"):
                self.assertNotIn("\uFE0F", ch_name, f"Text channel {ch_key} must not contain U+FE0F")

        self.assertEqual(discord_templates.normalize_discord_channel_name(discord_templates.CHANNEL_NAMES["spts_live"], 0), discord_templates.CHANNEL_NAMES["spts_live"])

    async def test_repeated_migration_produces_zero_duplicates_and_zero_name_patches(self) -> None:
        channels = [
            {"id": "c_spts", "name": "\u2694\uFE0F\u30fbspts-live", "type": 0, "parent_id": "cat_2", "position": 0, "topic": discord_templates.CHANNEL_TOPICS["spts-live"]},
        ]
        patch_calls: list[dict] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            if method == "PATCH":
                patch_calls.append({"path": path, "payload": payload})
                return 200, payload or {}, ""
            if method == "POST":
                raise AssertionError(f"Unexpected duplicate POST: {path} {payload}")
            return 200, {}, ""

        with patch.object(discord_bot, "_discord_api", side_effect=fake_api):
            ch = await discord_bot._find_or_create_channel(
                "tok", "g1", channels, discord_templates.CHANNEL_NAMES["spts_live"], 0,
                parent_id="cat_2", position=0, topic=discord_templates.CHANNEL_TOPICS["spts-live"],
            )
        self.assertEqual(ch["id"], "c_spts")
        self.assertEqual(patch_calls, [])

    async def test_checkpoint_safe_migration_survives_single_channel_error(self) -> None:
        saved_snapshots: list[dict] = []
        state: dict = {"topology_version": 6, "channel_ids": {"spts_live": "c_spts_old"}}
        channels = [
            {"id": "c_spts_old", "name": "spts-live", "type": 0},
        ]
        next_id = 8000

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            nonlocal next_id
            if method == "GET" and path == "/users/@me":
                return 200, {"id": "bot_1"}, ""
            if method == "GET" and path == "/channels/c_pc_alerts":
                return 200, {"id": "c_pc_alerts", "guild_id": "g_1"}, ""
            if method == "GET" and path == "/guilds/g_1":
                return 200, {"id": "g_1", "owner_id": "owner_1"}, ""
            if method == "GET" and path == "/guilds/g_1/roles":
                return 200, [], ""
            if method == "POST" and path == "/guilds/g_1/roles":
                next_id += 1
                return 200, {"id": f"r_{next_id}", "name": (payload or {}).get("name", "")}, ""
            if method == "GET" and path == "/guilds/g_1/channels":
                return 200, list(channels), ""
            if method == "POST" and path == "/guilds/g_1/channels":
                cname = (payload or {}).get("name", "")
                if "clips-media" in cname:
                    return 403, {}, "Missing Permissions"
                next_id += 1
                obj = {"id": f"c_{next_id}", **(payload or {})}
                channels.append(obj)
                return 200, obj, ""
            if method == "PATCH" and path.startswith("/channels/"):
                return 200, payload or {}, ""
            if method == "PUT" and path.endswith("/commands"):
                return 200, [], ""
            return 200, {}, ""

        def fake_save(s: dict) -> None:
            state.clear()
            state.update(copy.deepcopy(s))
            saved_snapshots.append(copy.deepcopy(s))

        with patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "load_station_state", side_effect=lambda: copy.deepcopy(state)
        ), patch.object(discord_bot, "save_station_state", side_effect=fake_save), patch.object(
            discord_bot, "format_hud_channel_names", return_value=["PC: 1%", "MuMu: 1", "SPTS: Live", "Key: 1h"]
        ), patch.object(discord_bot, "check_local_antigravity_delta_sync", return_value=([], False)), patch.object(
            discord_bot, "check_google_external_feeds_delta_sync", return_value=([], False)
        ), patch.object(discord_bot, "refresh_welcome_hub", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_command_guide", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_spts_board", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_warnetopia_board", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_delta_key_hub", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_alert_headers", new_callable=AsyncMock
        ), patch.object(discord_bot, "refresh_pc_console", new_callable=AsyncMock), patch.object(
            discord_bot, "refresh_vault_header", new_callable=AsyncMock
        ), patch.object(discord_bot, "sync_intel_channels", new_callable=AsyncMock, return_value={"ok": True}):
            res = await discord_bot.provision_guild_station("FAKE_TOKEN", "c_pc_alerts", theme="esports_clan")

        self.assertTrue(res["ok"])
        self.assertEqual(res["topology_version"], 8)
        self.assertEqual(res["theme"], "esports_clan")
        self.assertEqual(res["guild_name"], "Genesis Esports HQ")
        self.assertTrue(any("clips_media" in w for w in res["warnings"]))
        self.assertGreaterEqual(len(saved_snapshots), 2)
        self.assertEqual(state["topology_version"], 8)
        self.assertEqual(state["theme"], "esports_clan")
        self.assertIn("spts_live", state["channel_ids"])
        self.assertIn("pc_console", state["channel_ids"])

    def test_train_bt_active_rate_and_fs_pp_next_jump_breakpoint(self) -> None:
        train_bt_fixture = {
            "version": "v8.5.0",
            "rankName": "Overlord",
            "timestamp": "2026-12-29 14:25:00",
            "activeMode": "Train BT",
            "currentZone": "Acid Bath",
            "doing": "Death-Train BT",
            "stats": {"TP": 5e27, "FS": 2e27, "BT": 3e27, "PP": 1e24, "Tokens": 8000, "Shards": 500},
            "rates": {"BT": 3.92e28, "PP": 2.4e23, "FS": 1.1e26, "Kills": 0, "Shards": 0, "Tokens": 3000},
            "trainingEta": {
                "stat": "BT",
                "ratePerSec": 3.92e28 / 3600.0,
                "current": 40,
                "req": 100,
                "etaShortText": "22m",
                "questLabel": "BT Training",
            },
            "btLadder": {
                "nextBreakpoint": {"label": "Death Zone", "progressPct": 40.0, "jumpMult": 10}
            },
            "perf": {"fps": 60, "ramMB": 1100},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=train_bt_fixture):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertEqual(sp["active_stat"], "BT")
        self.assertEqual(sp["active_rate_hr"], "39.2Oc")
        self.assertEqual(sp["bt_hr"], "39.2Oc")
        self.assertEqual(sp["pp_hr"], "240Sx")
        self.assertEqual(sp["spts_hud_rate_str"], "BT 39.2Oc/h")
        self.assertEqual(sp["next_bp"], "Death Zone (40.0% | x10)")

        board = discord_templates.build_spts_board_payload(sp, "dual")
        self.assertIn("Active (BT): `39.2Oc/h`", json.dumps(board))
        remote_row = board["components"][1]["components"][0]
        self.assertEqual(remote_row["custom_id"], "sel:spts_remote")
        self.assertEqual(len(remote_row["options"]), 11)

        bp_fs = discord_roblox._format_next_breakpoint(
            {"nextBreakpoint": {"label": "BT Fallback", "progressPct": 10, "jumpMult": 2}},
            {"stat": "FS", "nextJumpLabel": "Crystal Fist", "nextJumpMult": 100, "nextJumpReq": 1e15},
            active_stat="FS",
        )
        self.assertEqual(bp_fs, "Crystal Fist (x100 @ 1.00Qa)")

    def test_pure_python_png_charts_render_valid_pngs(self) -> None:
        png_pc = discord_charts.render_pc_telemetry_chart_png([35.0, 42.5, 68.0, 81.2, 55.0], [18.0, 29.0, 74.0, 88.5, 41.0])
        self.assertTrue(png_pc.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertIn(b"IHDR", png_pc)
        self.assertIn(b"IEND", png_pc)

        png_pc_empty = discord_charts.render_pc_telemetry_chart_png([], [])
        self.assertTrue(png_pc_empty.startswith(b"\x89PNG\r\n\x1a\n"))

        png_spts = discord_charts.render_spts_growth_chart_png(
            [
                {"tp": 1.0e24, "shards": 100, "kills": 50},
                {"tp": 1.5e24, "shards": 180, "kills": 95},
                {"tp": 2.4e24, "shards": 260, "kills": 140},
            ],
            stat="tp",
            title="SPTS GROWTH",
        )
        self.assertTrue(png_spts.startswith(b"\x89PNG\r\n\x1a\n"))

        png_spts_few = discord_charts.render_spts_growth_chart_png([{"tp": 1.0e24}], stat="tp")
        self.assertTrue(png_spts_few.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertGreater(len(png_spts_few), 500)

    def test_send_spts_remote_command_allowlist_and_ack(self) -> None:
        blocked = discord_roblox.send_spts_remote_command_adb("rm_rf_everything")
        self.assertFalse(blocked["ok"])
        self.assertFalse(blocked["acked"])
        self.assertIn("ALLOWED_REMOTE_ACTIONS", blocked["detail"])

        pushed_payloads: list[dict] = []

        def fake_run(cmd, **_kw):
            if "push" in cmd:
                src_file = Path(cmd[cmd.index("push") + 1])
                pushed_payloads.append(json.loads(src_file.read_text(encoding="utf-8")))
            return MagicMock(returncode=0, stdout="ok")

        def fake_read_ack(_adb, _serial, remote_path):
            if remote_path == discord_roblox.SPTS_CMD_ACK_REMOTE_PATH and pushed_payloads:
                return {"id": pushed_payloads[-1]["id"], "status": "ok", "message": "Switched to train_bt"}
            return None

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox.subprocess, "run", side_effect=fake_run), patch.object(
            discord_roblox, "read_adb_json_file", side_effect=fake_read_ack
        ):
            res = discord_roblox.send_spts_remote_command_adb("set_mode", {"mode": "train_bt"}, wait_ack_sec=2.0)

        self.assertTrue(res["ok"])
        self.assertTrue(res["acked"])
        self.assertEqual(pushed_payloads[0]["action"], "set_mode")
        self.assertEqual(pushed_payloads[0]["args"], {"mode": "train_bt"})
        self.assertIn("Switched to train_bt", res["detail"])

    async def test_remote_select_doctor_onboarding_quiet_hours_presence_and_single_adb_fetch(self) -> None:
        api_calls: list[tuple[str, str, dict | None]] = []
        state: dict = {
            "guild_id": "g1",
            "app_id": "a1",
            "topology_version": 8,
            "theme": "casual_gamer",
            "roles": {"member": "r_mem", "owner": "r_own", "ping_roblox": "r_rblx"},
            "channel_ids": {
                "welcome_hub": "c1", "command_guide": "c2", "spts_live": "c3",
                "spts_milestones": "c3m", "spts_alerts": "c3a", "warnetopia_live": "c4",
                "delta_key": "c5", "roblox_alerts": "c6", "pc_console": "c7", "pc_alerts": "c8",
                "free_games": "c9", "google_ai_radar": "c10", "tech_and_ai": "c11", "world_pulse": "c12",
                "chill_chat": "c13", "clips_media": "c14", "my_vault": "c15",
            },
            "hud_channel_ids": ["h1", "h2", "h3", "h4"],
            "board_message_ids": {
                "welcome_hub": "m1", "command_guide": "m2", "spts_live": "m3",
                "warnetopia_live": "m4", "delta_key": "m5", "pc_console": "m7",
            },
            "quiet_hours_enabled": True,
            "quiet_hours_start": 23,
            "quiet_hours_end": 7,
        }

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            api_calls.append((method, path, payload))
            if method == "GET" and path == "/users/@me":
                return 200, {"id": "a1"}, ""
            if method == "GET" and path == "/guilds/g1":
                return 200, {"id": "g1"}, ""
            if method == "GET" and path == "/guilds/g1/channels":
                chs = [{"id": f"cat_{i}", "type": 4} for i in range(7)]
                chs += [{"id": cid, "type": 0} for cid in state["channel_ids"].values()]
                chs += [{"id": hid, "type": 2} for hid in state["hud_channel_ids"]]
                return 200, chs, ""
            if method == "GET" and path.endswith("/commands"):
                return 200, list(discord_bot.SLASH_COMMANDS), ""
            if method == "POST" and path.endswith("/threads"):
                return 201, {"id": "th_99"}, ""
            return 200, {"id": "ok_1"}, ""

        svc = discord_bot.DiscordBotService(config_provider=lambda: {"alerts": {"discord_bot_token": "FAKE_TOK"}})

        with patch.object(discord_bot, "CONFIG", {"alerts": {"discord_bot_token": "FAKE_TOK"}}), patch.object(
            discord_bot, "load_station_state", side_effect=lambda: state
        ), patch.object(discord_bot, "save_station_state", side_effect=lambda s: state.update(s)), patch.object(
            discord_bot, "_discord_api", side_effect=fake_api
        ), patch.object(
            discord_bot, "send_spts_remote_command_adb",
            return_value={"ok": True, "acked": True, "id": "cmd_1", "serial": "127.0.0.1:16416", "detail": "Acked (ok)"},
        ) as mock_remote, patch.object(
            discord_bot, "refresh_spts_board", new_callable=AsyncMock
        ) as mock_ref_spts, patch.object(
            discord_bot, "get_live_spts_snapshot",
            return_value={"online": True, "active_stat": "BT", "active_rate_hr": "39.2Oc", "delta_key": {"short_text": "11h 5m"}},
        ) as mock_get_spts, patch.object(
            discord_bot, "check_mumu_health", return_value={"count": 1}
        ), patch.object(
            discord_bot, "refresh_warnetopia_board", new_callable=AsyncMock
        ), patch.object(
            discord_bot, "refresh_delta_key_hub", new_callable=AsyncMock
        ) as mock_ref_key, patch.object(
            discord_bot, "refresh_pc_console", new_callable=AsyncMock
        ), patch.object(
            discord_bot, "get_spts_growth_history_adb", return_value=[{"tp": 100}, {"tp": 250}]
        ), patch.object(
            discord_bot, "get_chart_history", return_value={"ram": [40, 55, 70], "cpu": [20, 35, 85]}
        ), patch.object(
            discord_bot, "check_and_dispatch_spts_milestones", new_callable=AsyncMock
        ):
            await svc._handle_interaction(
                {
                    "id": "i1", "token": "t1", "application_id": "a1", "type": 3, "channel_id": "c3",
                    "data": {"component_type": 3, "custom_id": "sel:spts_remote", "values": ["auto_best:max_shards"]},
                },
                "FAKE_TOK",
            )
            mock_remote.assert_called_once_with("auto_best", {"profile": "max_shards"})
            await asyncio.sleep(0)
            mock_ref_spts.assert_awaited()

            spts_chart_payload, spts_chart_files = await discord_bot._execute_command_action("spts_chart")
            self.assertTrue(spts_chart_files and spts_chart_files[0][2].startswith(b"\x89PNG\r\n\x1a\n"))
            self.assertIn("spts_growth_", spts_chart_payload["attachments"][0]["filename"])

            pc_chart_payload, pc_chart_files = await discord_bot._execute_command_action("pc_chart")
            self.assertTrue(pc_chart_files and pc_chart_files[0][2].startswith(b"\x89PNG\r\n\x1a\n"))
            self.assertIn("pc_telemetry_", pc_chart_payload["attachments"][0]["filename"])

            qh_prev = bool(state.get("quiet_hours_enabled"))
            qh_payload, _ = await discord_bot._execute_command_action("toggle_quiet_hours")
            self.assertNotEqual(bool(state.get("quiet_hours_enabled")), qh_prev)
            self.assertIn("Quiet Hours:", qh_payload["embeds"][0]["title"])

            doc_payload, _ = await discord_bot._execute_command_action("server-doctor")
            self.assertIn("100/100", doc_payload["embeds"][0]["title"])
            self.assertEqual(doc_payload["components"][0]["components"][0]["custom_id"], "cmd:setup_server")

            verify_payload, _ = await discord_bot._execute_command_action("verify_member", guild_id="g1", user_id="u_42")
            self.assertIn("Member Verified", verify_payload["embeds"][0]["title"])
            self.assertTrue(any(m == "PUT" and "/members/u_42/roles/r_mem" in p for m, p, _ in api_calls))

            ticket_payload, _ = await discord_bot._execute_command_action(
                "open_ticket", guild_id="g1", user_id="u_42", author_name="Tester One"
            )
            self.assertIn("<#th_99>", ticket_payload["embeds"][0]["description"])
            self.assertTrue(any(m == "POST" and p == "/channels/c13/threads" for m, p, _ in api_calls))

            mock_get_spts.reset_mock()
            mock_ref_spts.reset_mock()
            await svc._roblox_boards_once("FAKE_TOK")
            self.assertEqual(mock_get_spts.call_count, 1)
            self.assertIn("snap", mock_ref_spts.call_args.kwargs)
            self.assertIn("snap", mock_ref_key.call_args.kwargs)

            ws_mock = AsyncMock()
            svc._active_ws = ws_mock
            svc._connected = True
            updated = await svc.update_presence(
                spts_snap={"online": True, "active_stat": "BT", "active_rate_hr": "39.2Oc", "delta_key": {"short_text": "11h 5m"}}
            )
            self.assertTrue(updated)
            sent_frame = json.loads(ws_mock.send.call_args.args[0])
            self.assertEqual(sent_frame["op"], 3)
            self.assertIn("SPTS BT 39.2Oc/h", sent_frame["d"]["activities"][0]["name"])

        from datetime import datetime as dt_cls
        qh_state = {"quiet_hours_enabled": True, "quiet_hours_start": 23, "quiet_hours_end": 7}
        self.assertTrue(discord_notifier.is_quiet_hours_active(qh_state, dt_cls(2026, 12, 29, 2, 0)))
        self.assertFalse(discord_notifier.is_quiet_hours_active(qh_state, dt_cls(2026, 12, 29, 14, 0)))
        self.assertFalse(discord_notifier.should_ping_role("rank_up", "info", qh_state, dt_cls(2026, 12, 29, 2, 0)))
        self.assertFalse(discord_notifier.should_ping_role("delta_key_alert", "warning", qh_state, dt_cls(2026, 12, 29, 23, 30)))
        self.assertTrue(discord_notifier.should_ping_role("mumu_crash", "critical", qh_state, dt_cls(2026, 12, 29, 2, 0)))
        self.assertTrue(discord_notifier.should_ping_role("update_guard", "warning", qh_state, dt_cls(2026, 12, 29, 2, 0)))
        self.assertTrue(discord_notifier.should_ping_role("script_dead", "critical", qh_state, dt_cls(2026, 12, 29, 2, 0)))
        self.assertTrue(discord_notifier.should_ping_role("ram_critical", "critical", qh_state, dt_cls(2026, 12, 29, 2, 0)))

    async def test_lang_cycle_refreshes_all_boards(self) -> None:
        with patch.object(discord_bot, "cycle_station_lang", return_value="en"), patch.object(
            discord_bot, "_render_board_for_key", new_callable=AsyncMock, return_value={"embeds": []}
        ), patch.object(discord_bot, "refresh_welcome_hub", new_callable=AsyncMock) as r_w, patch.object(
            discord_bot, "refresh_pc_console", new_callable=AsyncMock
        ) as r_pc, patch.object(discord_bot, "refresh_command_guide", new_callable=AsyncMock) as r_cg, patch.object(
            discord_bot, "refresh_spts_board", new_callable=AsyncMock
        ) as r_sp, patch.object(discord_bot, "refresh_warnetopia_board", new_callable=AsyncMock) as r_wn, patch.object(
            discord_bot, "refresh_delta_key_hub", new_callable=AsyncMock
        ) as r_dk, patch.object(discord_bot, "refresh_alert_headers", new_callable=AsyncMock) as r_ah, patch.object(
            discord_bot, "refresh_vault_header", new_callable=AsyncMock
        ) as r_vh, patch.object(discord_bot, "sync_intel_channels", new_callable=AsyncMock) as r_in:
            await discord_bot._execute_command_action("lang_cycle:spts")
            await asyncio.sleep(0)
        for m in (r_w, r_pc, r_cg, r_sp, r_wn, r_dk, r_ah, r_vh, r_in):
            m.assert_awaited_once()

    def test_v521_contract_fixes_and_resilience(self) -> None:
        self.assertEqual(
            discord_bot._parse_spts_remote_selection("auto_best:max_shards"),
            ("auto_best", {"profile": "max_shards"}),
        )

        pushed_payloads: list[dict] = []

        def fake_run(cmd, **_kw):
            if "push" in cmd:
                src_file = Path(cmd[cmd.index("push") + 1])
                pushed_payloads.append(json.loads(src_file.read_text(encoding="utf-8")))
            return MagicMock(returncode=0, stdout="ok")

        def fake_read_reject(_adb, _serial, remote_path):
            if remote_path == discord_roblox.SPTS_CMD_ACK_REMOTE_PATH and pushed_payloads:
                return {"id": pushed_payloads[-1]["id"], "ok": False, "detail": "unknown_profile"}
            return None

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox.subprocess, "run", side_effect=fake_run), patch.object(
            discord_roblox, "read_adb_json_file", side_effect=fake_read_reject
        ):
            rej = discord_roblox.send_spts_remote_command_adb("auto_best", {"profile": "bad_one"}, wait_ack_sec=1.0)

        self.assertFalse(rej["ok"])
        self.assertTrue(rej["acked"])
        self.assertIn("Rejected", rej["detail"])
        self.assertIn("unknown_profile", rej["detail"])

        board = discord_templates.build_spts_board_payload({"online": True}, "dual")
        remote_opts = board["components"][1]["components"][0]["options"]
        opt_values = {opt["value"] for opt in remote_opts}
        self.assertIn("auto_best:best_afk", opt_values)
        self.assertIn("set_mode:quest_auto", opt_values)
        self.assertNotIn("auto_best:pure_2x_grind", opt_values)
        self.assertNotIn("auto_best:auto_optimal", opt_values)

        self.assertEqual(discord_roblox.format_short_num(1.5e36), "1.50Ud")

        now_ts = 1_800_000_000.0
        entries = [
            {"epoch": now_ts - 100_000, "tp": 1.0},
            {"epoch": now_ts - 90_000, "tp": 2.0},
            {"epoch": now_ts - 7_200, "tp": 3.0},
            {"epoch": now_ts - 3_600, "tp": 4.0},
        ]
        filtered = discord_bot._filter_growth_entries_24h(entries, now_ts=now_ts)
        self.assertEqual(len(filtered), 2)
        self.assertEqual([e["tp"] for e in filtered], [3.0, 4.0])

        reset_entries = [
            {"tp": 100.0, "shards": 10, "kills": 0},
            {"tp": 200.0, "shards": 20, "kills": 12},
            {"tp": 300.0, "shards": 30, "kills": 3},
        ]
        png_reset = discord_charts.render_spts_growth_chart_png(reset_entries, stat="tp")
        self.assertTrue(png_reset.startswith(b"\x89PNG\r\n\x1a\n"))
        kill_series = [0.0, 12.0, 3.0]
        total_kills = sum(curr - prev if curr >= prev else max(0.0, curr) for prev, curr in zip(kill_series, kill_series[1:]))
        self.assertEqual(total_kills, 15.0)


# --- Phase 3 (v5.3.0) Adaptive Pct, Active Charts, Telemetry & Milestone Alerts ---
class TestDiscordV53Phase3(unittest.IsolatedAsyncioTestCase):
    def test_format_pct_adaptive_precision(self) -> None:
        self.assertEqual(discord_roblox.format_pct(0), "0%")
        self.assertEqual(discord_roblox.format_pct(-5), "0%")
        self.assertEqual(discord_roblox.format_pct(None), "0%")
        self.assertEqual(discord_roblox.format_pct(float("nan")), "0%")
        self.assertEqual(discord_roblox.format_pct(float("inf")), "0%")
        self.assertEqual(discord_roblox.format_pct(0.0042), "0.0042%")
        self.assertEqual(discord_roblox.format_pct(0.028), "0.028%")
        self.assertEqual(discord_roblox.format_pct(2.234), "2.23%")
        self.assertEqual(discord_roblox.format_pct(89.54), "89.5%")
        self.assertEqual(discord_roblox.format_pct(100), "100%")
        self.assertEqual(discord_roblox.format_pct(150), "100%")

    def test_build_ansi_bar_cyan_pulse_and_colors(self) -> None:
        bar_pulse = discord_roblox.build_ansi_bar(2.26)
        self.assertEqual(bar_pulse, "\x1b[36m[>---------] 2.26%\x1b[0m")

        bar_zero = discord_roblox.build_ansi_bar(0)
        self.assertEqual(bar_zero, "\x1b[31m[----------] 0%\x1b[0m")

        bar_mid = discord_roblox.build_ansi_bar(50)
        self.assertEqual(bar_mid, "\x1b[33m[=====-----] 50.0%\x1b[0m")

        bar_high = discord_roblox.build_ansi_bar(90.6)
        self.assertEqual(bar_high, "\x1b[32m[=========-] 90.6%\x1b[0m")

    def test_resolve_spts_growth_stat_and_auto_chart(self) -> None:
        entries_flat_tp = [
            {"tp": 100.0, "bt": 50.0, "pp": 10.0, "fs": 20.0, "tokens": 5.0},
            {"tp": 100.0, "bt": 50.0, "pp": 45.0, "fs": 20.0, "tokens": 5.0},
        ]
        self.assertEqual(
            discord_charts.resolve_spts_growth_stat(entries_flat_tp, "auto", active_stat="PP"),
            "pp",
        )
        self.assertEqual(
            discord_charts.resolve_spts_growth_stat(entries_flat_tp, "auto", active_stat="FS"),
            "pp",
        )
        self.assertEqual(
            discord_charts.resolve_spts_growth_stat(entries_flat_tp, "fs", active_stat="PP"),
            "fs",
        )
        entries_all_flat = [{"tp": 10.0, "pp": 5.0}, {"tp": 10.0, "pp": 5.0}]
        self.assertEqual(
            discord_charts.resolve_spts_growth_stat(entries_all_flat, "auto", active_stat="BT"),
            "bt",
        )
        self.assertEqual(
            discord_charts.resolve_spts_growth_stat(entries_all_flat, "auto", active_stat=None),
            "tp",
        )
        png = discord_charts.render_spts_growth_chart_png(entries_flat_tp, stat="auto", active_stat="PP")
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))
        self.assertGreater(len(png), 500)

    def test_get_live_spts_snapshot_v53_fields_and_board_rendering(self) -> None:
        diag = {
            "version": "v8.7.1",
            "rankName": "Titan",
            "activeMode": "Train PP",
            "currentZone": "Waterfall",
            "doing": "Training PP",
            "stats": {"TP": 1e20, "FS": 1e19, "BT": 5e19, "PP": 4e19, "Tokens": 1000, "Shards": 50},
            "rates": {"PP": 3.6e18},
            "nextRank": {
                "nickname": "Overlord",
                "aliveCurMin": 120,
                "aliveReqMin": 200,
                "aliveRemMin": 80,
                "alivePct": 60.0,
                "waitingAliveOnly": True,
                "tpMet": True,
            },
            "heroOpp": {
                "enabled": True,
                "state": "STANDBY_RANK",
                "tier": 2,
                "targetTier": 5,
                "bonusPct": 20,
                "waitingRank": "Overlord",
                "aliveRemMin": 80,
                "reason": "Wait Overlord",
            },
            "efficiency": {
                "stat": "PP",
                "actualRatePerSec": 850.0,
                "theoreticalRatePerSec": 1000.0,
                "ratioPct": 85.4,
            },
            "v138Live": {
                "repBonus": {
                    "tier": 4,
                    "bonusPct": 20,
                    "title": "Punisher",
                    "nextTitle": "Lightbringer",
                    "repNeeded": 88,
                }
            },
            "lastDeathReport": {"doing": "Train BT", "currentZone": "Acid Bath"},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=diag):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertEqual(sp["next_rank"]["nickname"], "Overlord")
        self.assertEqual(sp["next_rank"]["alive_rem_min"], 80)
        self.assertEqual(sp["hero_opp"]["state"], "STANDBY_RANK")
        self.assertEqual(sp["efficiency"]["ratio_pct"], 85.4)
        self.assertEqual(sp["rep_tier"], 4)
        self.assertEqual(sp["rep_bonus_pct"], 20)
        self.assertEqual(sp["rep_title"], "Punisher")
        self.assertEqual(sp["rep_next_title"], "Lightbringer")
        self.assertEqual(sp["rep_needed"], 88)
        self.assertEqual(sp["last_death_report"]["currentZone"], "Acid Bath")

        board_standby = discord_templates.build_spts_board_payload(sp, "dual")
        dumped_standby = json.dumps(board_standby)
        self.assertIn("EFF 85.4%", dumped_standby)
        self.assertIn("Next Rank: `Overlord` (60.0% | Alive `1h 20m` left)", dumped_standby)
        self.assertIn("Rep: `Punisher (T4/22, +20% | Next: Lightbringer -88)`", dumped_standby)
        self.assertIn("Hero Opp: `STANDBY (Wait Overlord)`", dumped_standby)

        sp_armed = copy.deepcopy(sp)
        sp_armed["hero_opp"] = {"state": "ARMED", "tier": 3, "target_tier": 5, "bonus_pct": 30}
        self.assertIn("Hero Opp: `ARMED (T3/5)`", json.dumps(discord_templates.build_spts_board_payload(sp_armed, "dual")))

        sp_max = copy.deepcopy(sp)
        sp_max["rep_title"] = "Savior of Worlds"
        sp_max["hero_opp"] = {"state": "MAX_TIER", "tier": 22, "target_tier": 22, "bonus_pct": 50}
        self.assertIn(
            "Hero Opp: `SAVIOR OF WORLDS (+50%)`",
            json.dumps(discord_templates.build_spts_board_payload(sp_max, "dual")),
        )

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(None, None)):
            offline = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(offline["next_rank"], {})
        self.assertEqual(offline["hero_opp"], {})
        self.assertEqual(offline["efficiency"], {})
        self.assertEqual(offline["rep_tier"], 0)
        self.assertEqual(offline["rep_title"], "")
        self.assertEqual(offline["rep_next_title"], "")
        self.assertEqual(offline["rep_needed"], 0)
        self.assertEqual(offline["last_death_report"], {})

    def test_evaluate_spts_milestone_alerts_all_three_and_guards(self) -> None:
        base_snap = {
            "online": True,
            "deaths": 2,
            "mode": "Train BT",
            "zone": "Ice Bath",
            "active_stat": "BT",
            "rep_tier": 1,
            "rep_bonus_pct": 10,
            "doing": "Death-Train BT",
            "last_death_report": {},
        }
        alerts, st = discord_bot.evaluate_spts_milestone_alerts({}, base_snap, now_ts=1000.0)
        self.assertEqual(alerts, [])
        self.assertTrue(st["initialized"])
        self.assertEqual(st["deaths"], 2)

        off_alerts, off_st = discord_bot.evaluate_spts_milestone_alerts(st, {"online": False}, now_ts=1010.0)
        self.assertEqual(off_alerts, [])
        self.assertEqual(off_st, st)

        death_called = False

        def fake_fetch_death() -> dict:
            nonlocal death_called
            death_called = True
            return {"recentDefeats": [{"name": "PKer_99", "aliveLostMin": 45}]}

        snap_death = dict(base_snap, deaths=3)
        alerts1, st1 = discord_bot.evaluate_spts_milestone_alerts(
            st, snap_death, now_ts=1050.0, fetch_last_death=fake_fetch_death
        )
        self.assertTrue(death_called)
        self.assertEqual(len(alerts1), 1)
        self.assertEqual(alerts1[0]["kind"], "death_forensics")
        self.assertEqual(alerts1[0]["severity"], "critical")
        self.assertIn("PKer_99", alerts1[0]["description"])
        self.assertIn("45m", alerts1[0]["description"])

        snap_zone = dict(snap_death, zone="Lava Pit")
        alerts2, st2 = discord_bot.evaluate_spts_milestone_alerts(st1, snap_zone, now_ts=1100.0)
        self.assertEqual(len(alerts2), 1)
        self.assertEqual(alerts2[0]["kind"], "tier_unlock")
        self.assertEqual(alerts2[0]["severity"], "info")
        self.assertIn("Ice Bath", alerts2[0]["description"])
        self.assertIn("Lava Pit", alerts2[0]["description"])

        snap_zone_spam = dict(snap_zone, zone="Acid Bath")
        alerts3, st3 = discord_bot.evaluate_spts_milestone_alerts(st2, snap_zone_spam, now_ts=1150.0)
        self.assertEqual(alerts3, [])

        snap_zone_cool = dict(snap_zone_spam, zone="Dark Bath")
        alerts4, st4 = discord_bot.evaluate_spts_milestone_alerts(st3, snap_zone_cool, now_ts=1250.0)
        self.assertEqual(len(alerts4), 1)
        self.assertEqual(alerts4[0]["kind"], "tier_unlock")

        snap_safe = dict(snap_zone_cool, zone="SafeZone")
        alerts_safe, _ = discord_bot.evaluate_spts_milestone_alerts(st4, snap_safe, now_ts=1500.0)
        self.assertEqual(alerts_safe, [])

        snap_rep = dict(snap_zone_cool, rep_tier=3, rep_bonus_pct=30)
        alerts5, st5 = discord_bot.evaluate_spts_milestone_alerts(st4, snap_rep, now_ts=1300.0)
        self.assertEqual(len(alerts5), 1)
        self.assertEqual(alerts5[0]["kind"], "hero_rep_tier")
        self.assertEqual(alerts5[0]["severity"], "info")
        self.assertIn("Superhero", alerts5[0]["description"])
        self.assertIn("+30% Tokens/min", alerts5[0]["description"])

        snap_rep_t4 = dict(snap_zone_cool, rep_tier=4, rep_bonus_pct=20)
        alerts6, st6 = discord_bot.evaluate_spts_milestone_alerts(st5, snap_rep_t4, now_ts=1350.0)
        self.assertEqual(len(alerts6), 1)
        self.assertIn("Punisher", alerts6[0]["description"])

        snap_rep_t22 = dict(snap_zone_cool, rep_tier=22, rep_bonus_pct=110)
        alerts7, _ = discord_bot.evaluate_spts_milestone_alerts(st6, snap_rep_t22, now_ts=1400.0)
        self.assertEqual(len(alerts7), 1)
        self.assertIn("Savior of Worlds", alerts7[0]["description"])

    def test_discord_roblox_no_duplicate_defs_and_adb_helpers(self) -> None:
        import ast
        import subprocess

        src_path = Path(discord_roblox.__file__)
        tree = ast.parse(src_path.read_text(encoding="utf-8"), filename=str(src_path))
        top_defs = [node.name for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))]
        duplicates = sorted({name for name in top_defs if top_defs.count(name) > 1})
        self.assertEqual(duplicates, [], f"Duplicate top-level defs in discord_roblox.py: {duplicates}")

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(None, None)):
            self.assertEqual(discord_roblox.get_spts_growth_history_adb(), [])
            self.assertIsNone(discord_roblox.get_spts_last_death_adb())

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(
            discord_roblox, "_read_adb_json_any", return_value=[{"tp": 10}, "bad", {"tp": 20}]
        ):
            rows = discord_roblox.get_spts_growth_history_adb()
            self.assertEqual(rows, [{"tp": 10}, {"tp": 20}])

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(
            discord_roblox, "_read_adb_json_any", return_value={"entries": [{"tp": 30}, {"tp": 40}]}
        ):
            rows_wrapped = discord_roblox.get_spts_growth_history_adb()
            self.assertEqual(rows_wrapped, [{"tp": 30}, {"tp": 40}])

        fake_proc = subprocess.CompletedProcess(
            args=["adb"], returncode=0, stdout='[{"tp": 50}, {"tp": 60}]', stderr=""
        )
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox.subprocess, "run", return_value=fake_proc):
            rows_real = discord_roblox.get_spts_growth_history_adb()
            self.assertEqual(rows_real, [{"tp": 50}, {"tp": 60}])

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(
            discord_roblox, "read_adb_json_file", return_value={"doing": "Train BT"}
        ):
            death = discord_roblox.get_spts_last_death_adb()
            self.assertEqual(death, {"doing": "Train BT"})

        bp_txt = discord_roblox._format_next_breakpoint(
            {"nextBreakpoint": {"label": "Hellfire", "progressPct": 0.456, "jumpMult": 10}},
            {},
            active_stat="BT",
        )
        self.assertIn("0.456%", bp_txt)

    def test_v531_grief_death_stale_report_and_oscillator_guards(self) -> None:
        from datetime import datetime

        self.assertIn("death_forensics", discord_notifier.CRITICAL_PING_EVENTS)

        base = {
            "online": True,
            "deaths": 0,
            "grief_deaths": 0,
            "bt_retreating": False,
            "mode": "Train BT",
            "zone": "Fire Pit",
            "active_stat": "BT",
            "rep_tier": 0,
            "rep_bonus_pct": 0,
            "doing": "Training BT (Death-Train)",
            "last_death_report": {},
        }
        alerts0, st0 = discord_bot.evaluate_spts_milestone_alerts({}, base, now_ts=1000.0)
        self.assertEqual(alerts0, [])
        self.assertEqual(st0["grief_deaths"], 0)
        self.assertEqual(st0["seen_zones_by_stat"], {"BT": ["Fire Pit"]})

        # Normal BT Death-Train increment must NOT emit critical death forensics
        bt_death = dict(base, deaths=1, grief_deaths=0)
        alerts_bt, st_bt = discord_bot.evaluate_spts_milestone_alerts(st0, bt_death, now_ts=1020.0)
        self.assertEqual(alerts_bt, [])
        self.assertEqual(st_bt["deaths"], 1)
        self.assertEqual(st_bt["grief_deaths"], 0)

        # Real grief death triggers critical alert and ignores stale (>900s) last_death.json
        now_dt = datetime(2026, 12, 29, 19, 0, 0)
        stale_dt = datetime(2026, 12, 29, 18, 30, 0)
        grief_snap = dict(
            bt_death,
            deaths=2,
            grief_deaths=1,
            doing="Training BT",
            last_death_report={
                "timestamp": stale_dt.strftime("%Y-%m-%d %H:%M:%S"),
                "recentDefeats": [{"name": "OldAttacker", "aliveLostMin": 99}],
            },
        )
        alerts_grief, st_grief = discord_bot.evaluate_spts_milestone_alerts(
            st_bt, grief_snap, now_ts=now_dt.timestamp()
        )
        self.assertEqual(len(alerts_grief), 1)
        self.assertEqual(alerts_grief[0]["kind"], "death_forensics")
        self.assertEqual(alerts_grief[0]["severity"], "critical")
        self.assertNotIn("OldAttacker", alerts_grief[0]["description"])
        self.assertIn("Training BT", alerts_grief[0]["description"])

        # Retreat/oscillator movement emits ZERO tier_unlock alerts
        retreat_snap = dict(grief_snap, zone="Ice Bath", bt_retreating=True)
        alerts_ret, st_ret = discord_bot.evaluate_spts_milestone_alerts(
            st_grief, retreat_snap, now_ts=now_dt.timestamp() + 200.0
        )
        self.assertEqual(alerts_ret, [])

        # Returning to already-seen Fire Pit emits ZERO alerts
        return_snap = dict(retreat_snap, zone="Fire Pit", bt_retreating=False, doing="Training BT")
        alerts_return, st_return = discord_bot.evaluate_spts_milestone_alerts(
            st_ret, return_snap, now_ts=now_dt.timestamp() + 400.0
        )
        self.assertEqual(alerts_return, [])

        # Doing string mentioning step-down/regen suppresses alert even on unseen zone
        stepdown_snap = dict(return_snap, zone="Tornado", doing="BT step-down regen")
        alerts_step, st_step = discord_bot.evaluate_spts_milestone_alerts(
            st_return, stepdown_snap, now_ts=now_dt.timestamp() + 600.0
        )
        self.assertEqual(alerts_step, [])

        # Genuinely new zone emits tier_unlock once
        new_zone = dict(stepdown_snap, zone="Iceberg", doing="Training BT", bt_retreating=False)
        alerts_new, st_new = discord_bot.evaluate_spts_milestone_alerts(
            st_step, new_zone, now_ts=now_dt.timestamp() + 800.0
        )
        self.assertEqual(len(alerts_new), 1)
        self.assertEqual(alerts_new[0]["kind"], "tier_unlock")
        self.assertIn("Iceberg", st_new["seen_zones_by_stat"]["BT"])


# --- Phase 2 (v5.4) Interactive Telemetry & Fleet Control Tests ---
class TestDiscordV54InteractiveFleetAndControls(unittest.IsolatedAsyncioTestCase):
    def test_growth_chart_all_stats_and_edge_cases(self) -> None:
        entries = [
            {"epoch": 1_800_000_000, "bt": 1e12, "fs": 2e12, "pp": 3e12, "tp": 4e12, "tokens": 0, "shards": 15},
            {"epoch": 1_800_003_600, "bt": 1.5e12, "fs": 2.4e12, "pp": 3.2e12, "tp": 5e12, "tokens": 2500, "shards": 95},
            {"epoch": 1_800_007_200, "bt": 2.2e12, "fs": 3.0e12, "pp": 3.2e12, "tp": 6e12, "tokens": 5000, "shards": 95},
        ]
        for stat in ("bt", "fs", "pp", "tp", "tokens", "shards"):
            resolved = discord_charts.resolve_spts_growth_stat(entries, stat)
            self.assertEqual(resolved, stat)
            png = discord_charts.render_spts_growth_chart_png(entries, stat=stat, title=f"TEST {stat.upper()}")
            self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"), f"Invalid PNG for stat={stat}")
            self.assertIn(b"IHDR", png)
            self.assertIn(b"IEND", png)

        # Nested stats + flat zeros + bad string/nan should never raise or emit NaN
        tricky_entries = [
            {"stats": {"tokens": 0, "shards": 0}},
            {"stats": {"tokens": "not_a_num", "shards": float("nan")}},
            {"stats": {"tokens": 0, "shards": 0}},
        ]
        for stat in ("tokens", "shards"):
            png = discord_charts.render_spts_growth_chart_png(tricky_entries, stat=stat)
            self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))

    def test_filter_growth_entries_by_hours_windows(self) -> None:
        now_ts = 1_800_000_000.0
        entries = [
            {"epoch": now_ts - 200 * 3600, "tp": 1},
            {"epoch": now_ts - 100 * 3600, "tp": 2},
            {"epoch": now_ts - 12 * 3600, "tp": 3},
            {"epoch": now_ts - 2 * 3600, "tp": 4},
            {"epoch": now_ts - 1 * 3600, "tp": 5},
        ]
        w6 = discord_roblox.filter_growth_entries_by_hours(entries, 6, now_ts=now_ts)
        self.assertEqual([e["tp"] for e in w6], [4, 5])

        w24 = discord_roblox.filter_growth_entries_by_hours(entries, 24, now_ts=now_ts)
        self.assertEqual([e["tp"] for e in w24], [3, 4, 5])

        w168 = discord_roblox.filter_growth_entries_by_hours(entries, 168, now_ts=now_ts)
        self.assertEqual([e["tp"] for e in w168], [2, 3, 4, 5])

        # Gracefully returns all entries when history spans less than requested or has <2 matches
        short_entries = [
            {"epoch": now_ts - 10 * 3600, "tp": 10},
            {"epoch": now_ts - 9 * 3600, "tp": 20},
        ]
        self.assertEqual(len(discord_roblox.filter_growth_entries_by_hours(short_entries, 6, now_ts=now_ts)), 2)
        self.assertEqual(len(discord_roblox.filter_growth_entries_by_hours(short_entries, 168, now_ts=now_ts)), 2)

        no_epoch = [{"tp": 1}, {"tp": 2}]
        self.assertEqual(discord_roblox.filter_growth_entries_by_hours(no_epoch, 24, now_ts=now_ts), no_epoch)

    def test_build_spts_chart_components_active_styles_and_limits(self) -> None:
        rows = discord_templates.build_spts_chart_components("shards", 168, lang="dual")
        self.assertEqual(len(rows), 2)
        self.assertEqual(len(rows[0]["components"]), 5)
        self.assertEqual(len(rows[1]["components"]), 4)
        for row in rows:
            self.assertLessEqual(len(row["components"]), 5)
            for btn in row["components"]:
                self.assertEqual(btn["type"], 2)
                self.assertIn("emoji", btn)

        all_btns = rows[0]["components"] + rows[1]["components"]
        by_id = {b["custom_id"]: b for b in all_btns}
        self.assertEqual(by_id["cmd:spts_chart:shards:168"]["style"], 1)
        self.assertEqual(by_id["cmd:spts_chart:bt:168"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:fs:168"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:pp:168"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:tp:168"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:tokens:168"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:shards:6"]["style"], 2)
        self.assertEqual(by_id["cmd:spts_chart:shards:24"]["style"], 2)

        rows_fs = discord_templates.build_spts_chart_components("fs", 6)
        by_id_fs = {b["custom_id"]: b for r in rows_fs for b in r["components"]}
        self.assertEqual(by_id_fs["cmd:spts_chart:fs:6"]["style"], 1)
        self.assertEqual(by_id_fs["cmd:spts_chart:fs:24"]["style"], 2)
        self.assertEqual(by_id_fs["cmd:spts_chart:tokens:6"]["style"], 2)

    def test_milestones_extraction_calendar_and_fleet_switcher_row4(self) -> None:
        diag = {
            "version": "v8.8.0",
            "rankName": "Titan",
            "activeMode": "Train FS",
            "stats": {"TP": 1e20, "FS": 1e19, "BT": 5e19, "PP": 4e19, "Tokens": 1000, "Shards": 50},
            "rates": {"FS": 3.6e18},
            "trainingEta": {
                "stat": "FS",
                "questLabel": "FS Daily #2",
                "etaSec": 900,
                "current": 1000,
                "nextJumpLabel": "Crystal Fist",
                "nextJumpReq": 4600,
                "ratePerSec": 10,
            },
            "tokenRoi": {"stat": "FS", "nextMult": 262144, "tokensEtaSec": 1800},
            "nextRank": {"nickname": "Overlord", "aliveCurMin": 60, "aliveReqMin": 120, "aliveRemMin": 60, "alivePct": 50.0},
            "timeCoinOffers": {"coins": 600, "x2Owned": False, "x2Shortfall": 199, "coinsPerHour": 100},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=diag):
            sp = discord_roblox.get_live_spts_snapshot()

        ms = sp["milestones"]
        self.assertEqual(ms["quest_label"], "FS Daily #2")
        self.assertEqual(ms["quest_eta_sec"], 900.0)
        self.assertEqual(ms["next_jump_label"], "Crystal Fist")
        self.assertAlmostEqual(ms["next_jump_eta_sec"], 360.0)
        self.assertTrue(ms["token_roi_label"].startswith("FS x"))
        self.assertEqual(ms["token_roi_eta_sec"], 1800.0)
        self.assertEqual(ms["next_rank_label"], "Overlord")
        self.assertEqual(ms["next_rank_eta_sec"], 3600.0)
        self.assertAlmostEqual(ms["x2_tc_eta_sec"], (199 / 100) * 3600.0)

        # BT fallback via btLadder.nextBreakpoint when nextJumpReq is absent
        bt_diag = {
            "version": "v8.8.0",
            "activeMode": "Train BT",
            "stats": {"BT": 1000},
            "rates": {"BT": 3600},
            "trainingEta": {"stat": "BT", "ratePerSec": 2.0},
            "btLadder": {"nextBreakpoint": {"label": "Acid Bath", "req": 1200, "progressPct": 50.0}},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=bt_diag):
            sp_bt = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(sp_bt["milestones"]["next_jump_label"], "Acid Bath")
        self.assertAlmostEqual(sp_bt["milestones"]["next_jump_eta_sec"], 100.0)

        # Render board with Milestone Calendar + 12 MuMu devices (capped to Auto + 10)
        devices = [
            {"index": i, "username": f"Acct{i}", "presence_status": "InGame", "active_game": "SPTS"}
            for i in range(1, 13)
        ]
        now_ts = 1_800_000_000.0
        payload = discord_templates.build_spts_board_payload(
            sp, lang="dual", mumu_devices=devices, selected_instance=2, now_ts=now_ts
        )
        cal_field = next(f for f in payload["embeds"][0]["fields"] if "Milestone Calendar" in f["name"])
        self.assertLessEqual(len(cal_field["value"]), 1024)
        self.assertIn(f"<t:{int(now_ts + 360)}:R>", cal_field["value"])
        self.assertIn(f"<t:{int(now_ts + 900)}:R>", cal_field["value"])
        self.assertIn(f"<t:{int(now_ts + 1800)}:R>", cal_field["value"])
        self.assertIn(f"<t:{int(now_ts + 3600)}:R>", cal_field["value"])
        self.assertIn("x2 Skill Speed (TC)", cal_field["value"])
        self.assertEqual(len(cal_field["value"].splitlines()), 5)

        rows = payload["components"]
        self.assertLessEqual(len(rows), 5)
        self.assertEqual(len(rows), 4)
        for row in rows:
            btn_count = sum(1 for c in row["components"] if c.get("type") == 2)
            self.assertLessEqual(btn_count, 5)

        inst_sel = rows[3]["components"][0]
        self.assertEqual(inst_sel["custom_id"], "sel:spts_instance")
        self.assertEqual(len(inst_sel["options"]), 11)
        self.assertEqual(inst_sel["options"][0]["value"], "auto")
        self.assertFalse(inst_sel["options"][0]["default"])
        slot2 = next(o for o in inst_sel["options"] if o["value"] == "2")
        self.assertTrue(slot2["default"])
        self.assertIn("Slot #2", slot2["label"])
        self.assertIn("Acct2", slot2["label"])
        for opt in inst_sel["options"]:
            self.assertIn("emoji", opt)

    def test_hud_presets_all_four_slots(self) -> None:
        self.assertEqual(discord_templates.HUD_PRESETS, ("default", "grinder", "host_ops", "minimal"))
        metrics = {"cpu": {"total_percent": 31}, "ram": {"used_gb": 16, "total_gb": 32}, "network": {"roblox_ping_ms": 55}}
        mumu = {"count": 2}
        spts = {"online": True, "rank": "Overlord", "spts_hud_rate_str": "FS 10T/h"}
        key = {"tracked": True, "state": "armed", "short_text": "8h 10m"}

        out_def = discord_templates.format_v5_hud_channel_names(metrics, mumu, spts, key, hud_preset="default")
        self.assertEqual(len(out_def), 4)
        self.assertIn("PC:", out_def[0])
        self.assertIn("MuMu:", out_def[1])
        self.assertIn("SPTS:", out_def[2])
        self.assertIn("Key:", out_def[3])

        out_grind = discord_templates.format_v5_hud_channel_names(metrics, mumu, spts, key, hud_preset="grinder")
        self.assertEqual(len(out_grind), 4)
        self.assertIn("SPTS:", out_grind[0])
        self.assertIn("Rank:", out_grind[1])
        self.assertIn("Key:", out_grind[2])
        self.assertIn("PC:", out_grind[3])

        out_ops = discord_templates.format_v5_hud_channel_names(metrics, mumu, spts, key, hud_preset="host_ops")
        self.assertEqual(len(out_ops), 4)
        self.assertIn("PC:", out_ops[0])
        self.assertIn("Ping:", out_ops[1])
        self.assertIn("MuMu:", out_ops[2])
        self.assertIn("Key:", out_ops[3])

        out_min = discord_templates.format_v5_hud_channel_names(metrics, mumu, spts, key, hud_preset="minimal")
        self.assertEqual(len(out_min), 4)
        self.assertIn("PC:", out_min[0])
        self.assertIn("SPTS:", out_min[1])
        self.assertIn("Key:", out_min[2])
        self.assertIn("Status:", out_min[3])

    async def test_quiet_hours_hud_preset_fleet_switcher_and_chart_in_place(self) -> None:
        state: dict = {"guild_id": "g1", "quiet_hours_enabled": False, "quiet_hours_start": 23, "quiet_hours_end": 7}
        api_calls: list[tuple[str, str, dict | None, bytes | None]] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, raw_body=None, **_kw):
            api_calls.append((method, path, payload, raw_body))
            return 200, {"id": "ok"}, ""

        svc = discord_bot.DiscordBotService(config_provider=lambda: {"alerts": {"discord_bot_token": "FAKE_TOK"}})

        with patch.object(discord_bot, "load_station_state", side_effect=lambda: state), patch.object(
            discord_bot, "save_station_state", side_effect=lambda s: state.update(s)
        ), patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "refresh_pc_console", new_callable=AsyncMock
        ) as mock_ref_pc, patch.object(
            discord_bot.discord_bot_service, "update_hud_once", new_callable=AsyncMock
        ) as mock_hud_once, patch.object(
            discord_bot, "check_mumu_health", return_value={"count": 2, "devices": [{"index": 2, "username": "Alt2"}]}
        ), patch.object(
            discord_bot, "get_live_spts_snapshot", return_value={"online": True, "active_stat": "TP", "milestones": {}}
        ) as mock_spts, patch.object(
            discord_bot, "get_spts_growth_history_adb", return_value=[{"epoch": 1_800_000_000, "shards": 10}, {"epoch": 1_800_003_600, "shards": 50}]
        ) as mock_hist:
            p_ok, _ = await discord_bot._execute_command_action("quiet-hours", {"enabled": True, "start": 22, "end": 6})
            await asyncio.sleep(0)
            self.assertTrue(state["quiet_hours_enabled"])
            self.assertEqual(state["quiet_hours_start"], 22)
            self.assertEqual(state["quiet_hours_end"], 6)
            self.assertIn("22:00 - 06:00", p_ok["embeds"][0]["description"])
            mock_ref_pc.assert_awaited()

            p_bad, _ = await discord_bot._execute_command_action("quiet-hours", {"start": 25})
            self.assertIn("Invalid", p_bad["embeds"][0]["title"])
            self.assertEqual(state["quiet_hours_start"], 22)

            p_bad_bool, _ = await discord_bot._execute_command_action("quiet-hours", {"end": True})
            self.assertIn("Invalid", p_bad_bool["embeds"][0]["title"])
            self.assertEqual(state["quiet_hours_end"], 6)

            p_hud, _ = await discord_bot._execute_command_action("hud-preset", {"preset": "grinder"})
            await asyncio.sleep(0)
            self.assertEqual(state["hud_preset"], "grinder")
            self.assertIn("grinder", p_hud["embeds"][0]["title"])
            mock_hud_once.assert_awaited_once()

            p_hud_bad, _ = await discord_bot._execute_command_action("hud-preset", {"preset": "bogus"})
            self.assertIn("Invalid", p_hud_bad["embeds"][0]["title"])
            self.assertEqual(state["hud_preset"], "grinder")

            await svc._handle_interaction(
                {
                    "id": "sel_i", "token": "sel_t", "application_id": "a1", "type": 3, "channel_id": "c3",
                    "data": {"component_type": 3, "custom_id": "sel:spts_instance", "values": ["2"]},
                },
                "FAKE_TOK",
            )
            self.assertEqual(state["selected_spts_instance"], 2)
            mock_spts.assert_called_with(2)
            self.assertEqual(api_calls[-2][2], {"type": 6})
            self.assertIn("/messages/@original", api_calls[-1][1])

            await svc._handle_interaction(
                {
                    "id": "ch_i", "token": "ch_t", "application_id": "a1", "type": 3, "channel_id": "c3",
                    "data": {"component_type": 2, "custom_id": "cmd:spts_chart:shards:168"},
                },
                "FAKE_TOK",
            )
            mock_hist.assert_called_with(2)
            self.assertEqual(api_calls[-2][2], {"type": 6})
            self.assertIsNotNone(api_calls[-1][3])
            self.assertIn(b"spts_growth_shards_168h_", api_calls[-1][3])

    def test_zero_duplicate_top_level_defs_in_discord_modules(self) -> None:
        import ast

        for mod in (discord_bot, discord_roblox, discord_templates, discord_charts, discord_ops, bridge_sync):
            src_path = Path(mod.__file__)
            tree = ast.parse(src_path.read_text(encoding="utf-8"), filename=str(src_path))
            top_defs = [
                node.name for node in tree.body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
            ]
            dups = sorted({name for name in top_defs if top_defs.count(name) > 1})
            self.assertEqual(dups, [], f"Duplicate top-level defs in {src_path.name}: {dups}")


# --- Phase 3 (v5.5) Proactive Ops, Auto-Diff & Zero-Touch Sync Tests ---
class TestDiscordV55ProactiveOps(unittest.IsolatedAsyncioTestCase):
    def test_phase2_fixes_next_multi_daily_quest_jump_eta_and_dynamic_blueprint_qh(self) -> None:
        milestones = discord_roblox._extract_milestones(
            eta={
                "stat": "FS",
                "current": 0,
                "req": 100,
                "nextJumpLabel": "Crystal Fist",
                "nextJumpReq": 1e16,
                "ratePerSec": 1e14,
            },
            bt_ladder={},
            token_roi={"stat": "FS", "nextMulti": 262144, "tokensEtaSec": 600},
            next_rank={},
            stats={"FS": 9e15, "BT": 1e15},
            bt_raw=0,
            active_stat="FS",
            active_quest="Daily FS Quest",
            x2_owned=True,
            x2_shortfall=0,
            time_coin_offers={},
            tc_dict={},
            rates={},
        )
        self.assertEqual(milestones["token_roi_label"], "FS x262K")
        self.assertAlmostEqual(milestones["next_jump_eta_sec"], 10.0, places=2)

        bp_md = discord_templates.build_server_blueprint_markdown(
            {"quiet_hours_enabled": True, "quiet_hours_start": 22, "quiet_hours_end": 6},
            discord_bot.SLASH_COMMANDS,
        )
        self.assertIn("ON (22:00-06:00)", bp_md)
        self.assertIn("v5.5", bp_md)
        self.assertEqual(discord_templates.TOPOLOGY_VERSION, 8)

    async def test_sync_slash_commands_if_changed_put_and_skip(self) -> None:
        state: dict = {"guild_id": "g_sync"}
        put_calls: list[str] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            if method == "PUT" and path.endswith("/commands"):
                put_calls.append(path)
                return 200, [], ""
            return 200, {}, ""

        with patch.object(discord_bot, "load_station_state", side_effect=lambda: dict(state)), patch.object(
            discord_bot, "save_station_state", side_effect=lambda s: state.update(s)
        ), patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "refresh_command_guide", new_callable=AsyncMock
        ) as mock_ref_guide:
            first = await discord_bot.sync_slash_commands_if_changed("TOK", "app1", "g_sync")
            second = await discord_bot.sync_slash_commands_if_changed("TOK", "app1", "g_sync")

        self.assertTrue(first)
        self.assertFalse(second)
        self.assertEqual(len(put_calls), 1)
        self.assertEqual(state.get("commands_hash"), discord_bot.compute_slash_commands_hash())
        mock_ref_guide.assert_awaited_once()

    async def test_verify_delta_key_live_verified_and_timeout(self) -> None:
        sleep_mock = AsyncMock()
        live_seq = iter(
            [
                ("2026-12-30 10:00:00", "armed"),
                ("2026-12-30 10:00:05", "armed"),
            ]
        )
        res_ok = await discord_ops.verify_delta_key_live(
            timeout_sec=30.0,
            poll_interval_sec=5.0,
            baseline_diag_ts="2026-12-30 10:00:00",
            reader=lambda _idx: next(live_seq),
            sleep_fn=sleep_mock,
        )
        self.assertTrue(res_ok["verified"])
        self.assertEqual(res_ok["status"], "VERIFIED_LIVE")
        self.assertEqual(res_ok["diag_ts"], "2026-12-30 10:00:05")

        res_timeout = await discord_ops.verify_delta_key_live(
            timeout_sec=15.0,
            poll_interval_sec=5.0,
            baseline_diag_ts="2026-12-30 10:00:00",
            reader=lambda _idx: ("2026-12-30 10:00:00", "locked"),
            sleep_fn=AsyncMock(),
        )
        self.assertFalse(res_timeout["verified"])
        self.assertEqual(res_timeout["status"], "NEEDS_CHECK")
        self.assertEqual(res_timeout["key_state"], "locked")

    def test_render_boss_report_png_dimensions_header_and_speed(self) -> None:
        import struct
        import time

        now = 1_800_000_000.0
        entries = [
            {"epoch": now - 86400 + i * 3600, "bt": 1e27 + i * 5e25, "fs": 2e27 + i * 1e25, "pp": 5e21, "tokens": 1000 + i * 50, "shards": 500 + i * 20}
            for i in range(25)
        ]
        snap = {
            "online": True,
            "active_stat": "BT",
            "deaths": 1,
            "grief_deaths": 0,
            "efficiency": {"ratio_pct": 92.4},
            "delta_key": {"tracked": True, "state": "armed", "short_text": "18h 20m"},
        }
        metrics = {"ram": {"percent": 61.5}, "cpu": {"total_percent": 28.0}}
        summary = {"uptime_seconds": 93600, "session_boosts": 4}
        triage = ["Growth (BT): 24h +1.20Oc vs prior-12h +500Sp (+20% pace)"]

        t0 = time.perf_counter()
        png = discord_charts.render_boss_report_png(
            growth_entries=entries,
            spts_snap=snap,
            metrics=metrics,
            summary=summary,
            triage_bullets=triage,
            hops_count=6,
            date_label="2026-12-30",
        )
        elapsed = time.perf_counter() - t0
        self.assertTrue(png.startswith(b"\x89PNG\r\n\x1a\n"))
        w, h = struct.unpack(">II", png[16:24])
        self.assertEqual((w, h), (900, 520))
        self.assertLess(elapsed, 0.4, f"Boss report render too slow: {elapsed:.3f}s")

    def test_analyze_nightly_logs_deterministic_bullets(self) -> None:
        now = 1_800_000_000.0
        growth = [
            {"epoch": now - 126000, "bt": 1e15},
            {"epoch": now - 88000, "bt": 2e15},
            {"epoch": now - 82000, "bt": 2.1e15},
            {"epoch": now - 600, "bt": 5.1e15},
        ]
        rejoins = [
            {"timestamp": now - 7200, "source": "SPTS_HOP", "reason": "UI Dodge Hop (PlayerA)"},
            {"timestamp": now - 7100, "source": "SPTS_HOP", "reason": "UI Dodge Hop (PlayerB)"},
            {"timestamp": now - 7000, "source": "SPTS_HOP", "reason": "Witness Hop (PlayerC)"},
            {"timestamp": now - 3600, "source": "UNIVERSAL_REJOIN", "reason": "GuiService Error: Lost connection"},
        ]
        host_events = [
            {"epoch": now - 5000, "type": "boost", "message": "RAM boost freed 1.2GB"},
            {"epoch": now - 4000, "type": "warning", "message": "MuMu slot 1 stalled"},
            {"epoch": now - 3000, "type": "error", "message": "Watchdog crash recovery"},
        ]
        bullets = discord_ops.analyze_nightly_logs(growth, rejoins, host_events, now_ts=now, active_stat="BT")
        self.assertGreaterEqual(len(bullets), 3)
        self.assertLessEqual(len(bullets), 5)
        joined = "\n".join(bullets)
        self.assertIn("Growth (BT)", joined)
        self.assertIn("UI Dodge Hop", joined)
        self.assertIn("1 RAM boost(s)", joined)
        self.assertIn("1 warning(s)", joined)
        self.assertIn("1 error(s)", joined)

    def test_build_spts_update_diff_digest_synthetic_and_missing(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            v_dir = root / "X2XMASSuper_Power_Training_Simulator" / "v1673"
            v_dir.mkdir(parents=True)
            (v_dir / "UpdateDiff.json").write_text(
                json.dumps(
                    {
                        "prevVersion": 1672,
                        "newVersion": 1673,
                        "summaryCounts": {
                            "scriptsAdded": 1,
                            "scriptsChanged": 2,
                            "scriptsRemoved": 0,
                            "modulesChanged": 1,
                            "remotesAdded": 1,
                            "remotesRemoved": 0,
                        },
                        "scriptsAdded": [{"path": "ReplicatedStorage.NewEventScript"}],
                        "scriptsChanged": [
                            {"path": "Players.Local.TrainingClient"},
                            {"path": "ReplicatedStorage.QuestHandler"},
                        ],
                        "modulesChanged": [{"path": "ReplicatedStorage.Modules.RankConfig"}],
                        "remotesAdded": [{"path": "ReplicatedStorage.RemoteEvent.WinterBoss"}],
                    }
                ),
                encoding="utf-8",
            )
            digest = discord_ops.build_spts_update_diff_digest(root)
            self.assertTrue(digest["available"])
            self.assertEqual(digest["prev_version"], "v1672")
            self.assertEqual(digest["new_version"], "v1673")
            self.assertEqual(digest["scripts_added"], 1)
            self.assertEqual(digest["scripts_changed"], 2)
            self.assertEqual(digest["modules_changed"], 1)
            self.assertEqual(digest["remotes_added"], 1)
            self.assertIn("Players.Local.TrainingClient", digest["top_changed_paths"])
            self.assertTrue(any("v1672 -> v1673" in line for line in digest["summary_lines"]))

        missing = discord_ops.build_spts_update_diff_digest(Path(td) / "nonexistent_dir")
        self.assertFalse(missing["available"])
        self.assertEqual(missing["scripts_changed"], 0)
        self.assertTrue(len(missing["summary_lines"]) >= 1)

    def test_v900_spts_live_telemetry_and_pvp_remote_controls(self) -> None:
        v900_diag = {
            "version": "v9.0.0",
            "rankName": "Overlord",
            "timestamp": "2026-12-30 18:10:00",
            "activeMode": "Train BT",
            "currentZone": "Acid Bath",
            "doing": "Death-Train BT",
            "stats": {"TP": 2e28, "FS": 4e27, "BT": 1.2e28, "PP": 2e24, "Tokens": 50000, "Shards": 9000},
            "rates": {"BT": 5e28, "FS": 1e26, "PP": 1e22, "Kills": 0, "Shards": 0, "Tokens": 8000},
            "perf": {"fps": 60, "ramMB": 1100.0},
            "perfStats": {"adaptiveFpsMode": "AFK_15"},
            "efficiency": {
                "stat": "BT",
                "actualRatePerSec": 1.38e25,
                "theoreticalRatePerSec": 1.40e25,
                "ratioPct": 98.6,
                "calibrated": True,
                "cadence": 1.04,
            },
            "empiricalCadence": {
                "BT": {"cadence": 1.04, "samples": 42, "calibrated": True},
            },
            "brainDecision": {
                "kind": "DOMINO_SNIPE",
                "stat": "BT",
                "rationale": "Domino snipe BT x10 saves 2h 15m across 2 quests",
                "dominoSavedSec": 8100,
            },
            "aliveInsurance": {
                "enabled": True,
                "defcon": 1,
                "label": "DEFCON 1",
                "alivePct": 78.5,
                "waitingRank": "Grandmaster",
            },
            "rateHealth": {"status": "OK"},
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=v900_diag):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertTrue(sp["online"])
        self.assertEqual(sp["version"], "v9.0.0")
        self.assertEqual(sp["brain_decision"]["kind"], "DOMINO_SNIPE")
        self.assertEqual(sp["brain_decision"]["stat"], "BT")
        self.assertAlmostEqual(sp["brain_decision"]["domino_saved_sec"], 8100.0)
        self.assertEqual(sp["alive_insurance"]["defcon"], 1)
        self.assertEqual(sp["alive_insurance"]["waiting_rank"], "Grandmaster")
        self.assertTrue(sp["efficiency"]["calibrated"])
        self.assertAlmostEqual(sp["efficiency"]["cadence"], 1.04)
        self.assertEqual(sp["adaptive_fps_mode"], "AFK_15")
        self.assertIn("BT", sp["empirical_cadence"])

        payload = discord_templates.build_spts_board_payload(sp, "dual")
        dumped = json.dumps(payload, ensure_ascii=False)
        self.assertIn("BRAIN: Domino snipe BT x10 saves 2h 15m across 2 quests", dumped)
        self.assertIn("DEFCON 1 (PROTECT)", dumped)
        self.assertIn("EFF 98.6% (cal)", dumped)
        self.assertIn("FPS Gear: `AFK_15`", dumped)
        self.assertIsNone(_DASH_RE.search(dumped))

        remote_sel = None
        for row in payload.get("components", []):
            for comp in row.get("components", []):
                if comp.get("custom_id") == "sel:spts_remote":
                    remote_sel = comp
        self.assertIsNotNone(remote_sel)
        opts_by_val = {opt["value"]: opt for opt in remote_sel["options"]}
        self.assertIn("auto_best:hero_hunter", opts_by_val)
        self.assertIn("auto_best:pvp_rampage", opts_by_val)
        self.assertTrue(opts_by_val["auto_best:hero_hunter"]["emoji"].get("name"))
        self.assertTrue(opts_by_val["auto_best:pvp_rampage"]["emoji"].get("name"))

        self.assertEqual(
            discord_bot._parse_spts_remote_selection("auto_best:hero_hunter"),
            ("auto_best", {"profile": "hero_hunter"}),
        )
        self.assertEqual(
            discord_bot._parse_spts_remote_selection("auto_best:pvp_rampage"),
            ("auto_best", {"profile": "pvp_rampage"}),
        )

        bp_md = discord_templates.build_server_blueprint_markdown({}, [])
        self.assertIn("Hero Hunter (PvP)", bp_md)
        self.assertIn("PvP Rampage (All)", bp_md)

    async def test_v91_telemetry_pvp_summary_card_and_bot_session_lifecycle(self) -> None:
        v91_diag = {
            "version": "v9.1.0",
            "rankName": "Grandmaster",
            "timestamp": "2026-12-30 19:20:00",
            "activeMode": "Train BT",
            "currentZone": "Acid Bath",
            "doing": "Death-Train BT",
            "stats": {
                "TP": 2e28,
                "FS": 4e27,
                "BT": 1.2e28,
                "PP": 2e24,
                "Tokens": 50000,
                "Shards": 9000,
                "VillainKilled": 14,
                "HeroKilled": 3,
                "InnocentKilled": 1,
            },
            "counterKills": 5,
            "deaths": 2,
            "rates": {"BT": 5e28},
            "perf": {"fps": 60, "ramMB": 1100.0},
            "brainDecision": {
                "kind": "DOMINO_SNIPE",
                "stat": "BT",
                "rationale": "Chain BT x10 -> FS x10 saves 4h 30m",
                "dominoSavedSec": 16200,
                "superDomino": True,
            },
            "nemesisGuard": {
                "guardEnabled": True,
                "autoBounty": True,
                "onlineCount": 2,
                "names": ["GrieferA", "GrieferB"],
                "lastAction": "evade_hop",
            },
            "msJfPacing": {
                "mode": "SMART_2X",
                "smartPacing": True,
            },
            "v138Live": {"repBonus": {"tier": 2, "bonusPct": 20}},
            "rateHealth": {"status": "OK"},
        }
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=v91_diag
        ):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertTrue(sp["brain_decision"]["super_domino"])
        self.assertEqual(sp["nemesis_guard"]["online_count"], 2)
        self.assertTrue(sp["nemesis_guard"]["guard_enabled"])
        self.assertEqual(sp["nemesis_guard"]["names"], ["GrieferA", "GrieferB"])
        self.assertEqual(sp["ms_jf_pacing"]["mode"], "SMART_2X")
        self.assertTrue(sp["ms_jf_pacing"]["smart_pacing"])
        self.assertEqual(sp["counter_kills"], 5)
        self.assertEqual(sp["villain_killed"], 14)
        self.assertEqual(sp["hero_killed"], 3)
        self.assertEqual(sp["innocent_killed"], 1)

        board_payload = discord_templates.build_spts_board_payload(sp, "dual")
        board_text = json.dumps(board_payload, ensure_ascii=False)
        self.assertIn("BRAIN: [SUPER] Chain BT x10 -> FS x10 saves 4h 30m", board_text)
        self.assertIn("Nemesis: `ALERT (2 online)`", board_text)
        self.assertIn("MS/JF Pace: `SMART_2X`", board_text)
        self.assertIsNone(_DASH_RE.search(board_text))

        sp_clear = copy.deepcopy(sp)
        sp_clear["nemesis_guard"]["online_count"] = 0
        board_clear_text = json.dumps(discord_templates.build_spts_board_payload(sp_clear, "dual"), ensure_ascii=False)
        self.assertIn("Nemesis: `GUARD ON`", board_clear_text)

        after_snap = {
            **sp,
            "villain_killed": 20,
            "hero_killed": 5,
            "innocent_killed": 1,
            "counter_kills": 8,
            "deaths": 3,
            "rep_tier": 4,
            "rep_bonus_pct": 40,
        }
        pvp_card = discord_templates.build_pvp_session_summary_payload(
            sp, after_snap, profile="hero_hunter", duration_sec=420.0, lang="dual"
        )
        card_json = json.dumps(pvp_card, ensure_ascii=False)
        self.assertEqual(pvp_card["embeds"][0]["color"], 0xF59E0B)
        self.assertIn("Total PvP Kills: `11`", card_json)
        self.assertIn("Villains: `6`", card_json)
        self.assertIn("Heroes: `2`", card_json)
        self.assertIn("Counter: `3`", card_json)
        self.assertIn("Deaths: `1`", card_json)
        self.assertIn("T2 -> T4", card_json)
        self.assertIn("+20% -> +40%", card_json)
        self.assertIsNone(_DASH_RE.search(card_json))
        btns = pvp_card["components"][0]["components"]
        self.assertEqual([b["custom_id"] for b in btns], ["cmd:spts_quick_best_afk", "cmd:spts_refresh"])

        rampage_card = discord_templates.build_pvp_session_summary_payload(
            after_snap, sp, profile="pvp_rampage", duration_sec=45.0, lang="en"
        )
        self.assertEqual(rampage_card["embeds"][0]["color"], 0xEF4444)
        self.assertIn("Total PvP Kills: `0`", json.dumps(rampage_card, ensure_ascii=False))

        # Bot interaction lifecycle: start Hero Hunter -> click cmd:spts_quick_best_afk -> posts summary card
        state = {"guild_id": "g1", "channel_ids": {"roblox_alerts": "ch_alerts"}, "selected_spts_instance": 1}
        posted_alerts: list[tuple[str, str, dict | None]] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            if method == "POST" and path == "/channels/ch_alerts/messages":
                posted_alerts.append((method, path, payload))
            return 200, {"id": "ok"}, ""

        svc = discord_bot.DiscordBotService(config_provider=lambda: {"alerts": {"discord_bot_token": "FAKE_TOK"}})
        snaps = iter([sp, after_snap])

        with patch.object(discord_bot, "load_station_state", side_effect=lambda: dict(state)), patch.object(
            discord_bot, "_discord_api", side_effect=fake_api
        ), patch.object(
            discord_bot, "send_spts_remote_command_adb", return_value={"ok": True, "acked": True, "id": "c1", "serial": "127.0.0.1:16384", "detail": "ok"}
        ) as mock_adb_cmd, patch.object(
            discord_bot, "get_live_spts_snapshot", side_effect=lambda _idx=None: next(snaps)
        ), patch.object(discord_bot, "refresh_spts_board", new_callable=AsyncMock):
            await svc._handle_interaction(
                {
                    "id": "i_pvp1",
                    "token": "t_pvp1",
                    "application_id": "a1",
                    "type": 3,
                    "channel_id": "c_spts",
                    "data": {"component_type": 3, "custom_id": "sel:spts_remote", "values": ["auto_best:hero_hunter"]},
                },
                "FAKE_TOK",
            )
            self.assertIn("1", svc._active_pvp_sessions)
            self.assertEqual(svc._active_pvp_sessions["1"]["profile"], "hero_hunter")

            await svc._handle_interaction(
                {
                    "id": "i_pvp2",
                    "token": "t_pvp2",
                    "application_id": "a1",
                    "type": 3,
                    "channel_id": "ch_alerts",
                    "data": {"component_type": 2, "custom_id": "cmd:spts_quick_best_afk"},
                },
                "FAKE_TOK",
            )
            self.assertNotIn("1", svc._active_pvp_sessions)
            self.assertEqual(len(posted_alerts), 1)
            self.assertIn("PVP SESSION SUMMARY", json.dumps(posted_alerts[0][2], ensure_ascii=False))
            self.assertEqual(mock_adb_cmd.call_args_list[-1].args[:2], ("auto_best", {"profile": "best_afk"}))

    def test_v91_live_lua_camelcase_nemesis_and_msjf_schema_parity(self) -> None:
        live_lua_diag = {
            "version": "v9.1.0",
            "rankName": "Grandmaster",
            "timestamp": "2026-12-30 19:45:00",
            "stats": {"TP": 2e28, "BT": 1.2e28},
            "rates": {"BT": 5e28},
            "perf": {"fps": 60, "ramMB": 1050.0},
            "nemesisGuard": {
                "guardEnabled": True,
                "autoBountyEnabled": True,
                "onlineCount": 1,
                "names": ["ApexGriefer"],
                "lastAction": "evade_hop",
            },
            "msJfPacing": {
                "mode": "ECO",
                "smartPacingEnabled": True,
            },
            "rateHealth": {"status": "OK"},
        }
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=live_lua_diag
        ):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertTrue(sp["nemesis_guard"]["guard_enabled"])
        self.assertTrue(sp["nemesis_guard"]["auto_bounty"])
        self.assertEqual(sp["nemesis_guard"]["online_count"], 1)
        self.assertEqual(sp["nemesis_guard"]["names"], ["ApexGriefer"])
        self.assertEqual(sp["ms_jf_pacing"]["mode"], "ECO")
        self.assertTrue(sp["ms_jf_pacing"]["smart_pacing"])

        snake_diag = copy.deepcopy(live_lua_diag)
        snake_diag["nemesisGuard"] = {
            "guard_enabled": True,
            "auto_bounty": True,
            "online_count": 0,
            "names": [],
            "last_action": "clear",
        }
        snake_diag["msJfPacing"] = {
            "mode": "FAST",
            "smart_pacing": True,
        }
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=snake_diag
        ):
            sp_snake = discord_roblox.get_live_spts_snapshot()

        self.assertTrue(sp_snake["nemesis_guard"]["auto_bounty"])
        self.assertTrue(sp_snake["ms_jf_pacing"]["smart_pacing"])

        explicit_false_diag = copy.deepcopy(live_lua_diag)
        explicit_false_diag["nemesisGuard"]["autoBountyEnabled"] = False
        explicit_false_diag["nemesisGuard"]["autoBounty"] = True
        explicit_false_diag["msJfPacing"]["smartPacingEnabled"] = False
        explicit_false_diag["msJfPacing"]["smartPacing"] = True
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=explicit_false_diag
        ):
            sp_false = discord_roblox.get_live_spts_snapshot()

        self.assertFalse(sp_false["nemesis_guard"]["auto_bounty"])
        self.assertFalse(sp_false["ms_jf_pacing"]["smart_pacing"])

    def test_v920_pvp_hunter_telemetry_parity_and_cards(self) -> None:
        live_v920_diag = {
            "version": "v9.2.0",
            "rankName": "Grandmaster",
            "timestamp": "2026-12-31 04:00:00",
            "stats": {"TP": 3e28, "BT": 1.5e28, "VillainKilled": 10},
            "rates": {"BT": 5e28},
            "perf": {"fps": 60, "ramMB": 1020.0},
            "perfStats": {"adaptiveFpsMode": "PVP_60"},
            "repKills": 12,
            "pvpHunter": {
                "activeTier": "one_shot",
                "lastTarget": "TargetPlayerX",
                "oneShotKills": 7,
                "burstKills": 2,
                "abortedTanks": 1,
                "ghostEscapes": 8,
                "emptyHops": 4,
                "dodgeAborts": 3,
                "tankCacheCount": 3,
            },
            "rateHealth": {"status": "OK"},
        }
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=live_v920_diag
        ):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertEqual(sp["rep_kills"], 12)
        self.assertEqual(sp["adaptive_fps_mode"], "PVP_60")
        self.assertEqual(
            sp["pvp_hunter"],
            {
                "active_tier": "ONE_SHOT",
                "last_target": "TargetPlayerX",
                "one_shot_kills": 7,
                "burst_kills": 2,
                "aborted_tanks": 1,
                "ghost_escapes": 8,
                "empty_hops": 4,
                "dodge_aborts": 3,
                "tank_cache_count": 3,
            },
        )

        snake_diag = copy.deepcopy(live_v920_diag)
        del snake_diag["repKills"]
        del snake_diag["pvpHunter"]
        snake_diag["rep_kills"] = -5
        snake_diag["pvp_hunter"] = {
            "active_tier": "burst",
            "last_target": "   ",
            "one_shot_kills": -2,
            "burst_kills": 5,
            "aborted_tanks": 1,
            "ghost_escapes": 2,
            "empty_hops": 0,
            "dodge_aborts": 1,
            "tank_cache_count": 2,
        }
        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=snake_diag
        ):
            sp_snake = discord_roblox.get_live_spts_snapshot()

        self.assertEqual(sp_snake["rep_kills"], 0)
        self.assertEqual(sp_snake["pvp_hunter"]["active_tier"], "BURST")
        self.assertEqual(sp_snake["pvp_hunter"]["last_target"], "None")
        self.assertEqual(sp_snake["pvp_hunter"]["one_shot_kills"], 0)
        self.assertEqual(sp_snake["pvp_hunter"]["burst_kills"], 5)
        self.assertEqual(sp_snake["pvp_hunter"]["tank_cache_count"], 2)

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(None, None)):
            sp_offline = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(sp_offline["rep_kills"], 0)
        self.assertEqual(sp_offline["pvp_hunter"], {})

        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "read_adb_json_file", return_value=None
        ):
            sp_nodiag = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(sp_nodiag["rep_kills"], 0)
        self.assertEqual(sp_nodiag["pvp_hunter"], {})

        board_active = discord_templates.build_spts_board_payload(sp, "dual")
        board_active_json = json.dumps(board_active, ensure_ascii=False)
        self.assertIn("Assassin [ONE_SHOT]: `1S:7 B:2 Ab:1 Gh:8 TC:3`", board_active_json)
        self.assertIn("FPS Gear: `PVP_60`", board_active_json)
        self.assertIsNone(_DASH_RE.search(board_active_json))

        sp_empty_ph = copy.deepcopy(sp)
        sp_empty_ph["pvp_hunter"] = {}
        board_empty_json = json.dumps(discord_templates.build_spts_board_payload(sp_empty_ph, "dual"), ensure_ascii=False)
        self.assertNotIn("Assassin [", board_empty_json)

        sp_idle_zero = copy.deepcopy(sp)
        sp_idle_zero["pvp_hunter"] = {
            "active_tier": "IDLE",
            "last_target": "None",
            "one_shot_kills": 0,
            "burst_kills": 0,
            "aborted_tanks": 0,
            "ghost_escapes": 0,
            "empty_hops": 0,
            "dodge_aborts": 0,
            "tank_cache_count": 0,
        }
        board_idle_json = json.dumps(discord_templates.build_spts_board_payload(sp_idle_zero, "dual"), ensure_ascii=False)
        self.assertNotIn("Assassin [", board_idle_json)

        before_snap = {
            "villain_killed": 10,
            "hero_killed": 1,
            "innocent_killed": 0,
            "counter_kills": 2,
            "deaths": 1,
            "rep_tier": 1,
            "rep_bonus_pct": 10,
            "pvp_hunter": {
                "one_shot_kills": 2,
                "burst_kills": 1,
                "aborted_tanks": 1,
                "ghost_escapes": 3,
                "dodge_aborts": 1,
                "empty_hops": 2,
                "tank_cache_count": 1,
            },
        }
        after_snap = {
            "villain_killed": 15,
            "hero_killed": 2,
            "innocent_killed": 0,
            "counter_kills": 4,
            "deaths": 1,
            "rep_tier": 2,
            "rep_bonus_pct": 20,
            "pvp_hunter": {
                "one_shot_kills": 9,
                "burst_kills": 4,
                "aborted_tanks": 3,
                "ghost_escapes": 11,
                "dodge_aborts": 4,
                "empty_hops": 6,
                "tank_cache_count": 5,
            },
        }
        pvp_card = discord_templates.build_pvp_session_summary_payload(
            before_snap, after_snap, profile="hero_hunter", duration_sec=300.0, lang="dual"
        )
        pvp_fields = pvp_card["embeds"][0]["fields"]
        self.assertEqual(len(pvp_fields), 4)
        self.assertIn("Phantom Assassin Telemetry", pvp_fields[3]["name"])
        self.assertEqual(
            pvp_fields[3]["value"],
            "1-Shot: `7` | Burst: `3` | Tank Aborts: `2`\nGhost Escapes: `8` | Dodge Aborts: `3` | Empty Hops: `4` | Tank Cache: `5`",
        )
        self.assertIsNone(_DASH_RE.search(json.dumps(pvp_card, ensure_ascii=False)))

        before_no_ph = {k: v for k, v in before_snap.items() if k != "pvp_hunter"}
        after_no_ph = {k: v for k, v in after_snap.items() if k != "pvp_hunter"}
        legacy_card = discord_templates.build_pvp_session_summary_payload(
            before_no_ph, after_no_ph, profile="hero_hunter", duration_sec=300.0, lang="dual"
        )
        self.assertEqual(len(legacy_card["embeds"][0]["fields"]), 3)


# --- Delta Key Content-Hash & Error 277 Fast-Path Tests ---
class TestDeltaKeyHashAndFastPathWatchdog(unittest.TestCase):
    def setUp(self) -> None:
        self._orig_mumu = copy.deepcopy(mumu_monitor.CONFIG.get("mumu", {}))
        self._orig_hb = copy.deepcopy(mumu_monitor._bot_heartbeats)
        mumu_monitor.CONFIG["mumu"] = {
            "install_path": "C:/Program Files/Netease/MuMuPlayer",
            "process_names": ["MuMuNxDevice.exe", "MuMuNxMain.exe"],
            "adb_base_port": 16384,
            "adb_port_step": 32,
            "max_instances": 10,
            "auto_reconnect": True,
            "delta_key_duration_seconds": 86400,
            "delta_key_warn_minutes": 45,
            "script_dead_timeout_seconds": 180,
            "script_diag_check_interval_seconds": 60,
        }
        mumu_monitor._bot_heartbeats.clear()
        roblox_watchdog.clear_watchdog_state()

    def tearDown(self) -> None:
        mumu_monitor.CONFIG["mumu"] = self._orig_mumu
        mumu_monitor._bot_heartbeats.clear()
        mumu_monitor._bot_heartbeats.update(self._orig_hb)
        roblox_watchdog.clear_watchdog_state()

    def test_probe_adb_file_sha256_prefix_and_md5_fallback(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        sha_full = "ABCDEF1234567890" + ("0" * 48)
        calls: list[str] = []

        def fake_sha_ok(cmd, **_kw):
            calls.append(cmd[-1])
            return MagicMock(returncode=0, stdout=f"{sha_full}  /storage/emulated/0/Delta/Internals/Cache/.license\n")

        self.assertEqual(
            roblox_watchdog.probe_adb_file_sha256_prefix(
                adb, serial, roblox_watchdog.DELTA_LICENSE_PATHS[0], runner=fake_sha_ok
            ),
            "abcdef123456",
        )
        self.assertTrue(calls[0].startswith("sha256sum "))

        calls.clear()
        md5_full = "0123456789ABCDEF0123456789ABCDEF"

        def fake_md5_fallback(cmd, **_kw):
            calls.append(cmd[-1])
            if cmd[-1].startswith("sha256sum "):
                return MagicMock(returncode=127, stdout="")
            return MagicMock(returncode=0, stdout=f"{md5_full}  /path\n")

        self.assertEqual(
            roblox_watchdog.probe_adb_file_sha256_prefix(
                adb, serial, roblox_watchdog.DELTA_LICENSE_PATHS[0], runner=fake_md5_fallback
            ),
            "0123456789ab",
        )
        self.assertEqual(len(calls), 2)
        self.assertTrue(calls[1].startswith("md5sum "))

        def fake_non_hex(_cmd, **_kw):
            return MagicMock(returncode=0, stdout="RAW_SECRET_KEY_VALUE\n")

        self.assertIsNone(
            roblox_watchdog.probe_adb_file_sha256_prefix(
                adb, serial, roblox_watchdog.DELTA_LICENSE_PATHS[0], runner=fake_non_hex
            )
        )

    def test_delta_key_anti_false_reset_manual_lock_and_hash_change(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        now = 200000.0

        def make_stat(mtime: int, size: int = 1024):
            def _stat(_adb, _serial, remote_path):
                if remote_path == roblox_watchdog.DELTA_LICENSE_PATHS[0]:
                    return (mtime, size)
                return (None, None)
            return _stat

        existing_adb = {
            "version": 1,
            "renewedAt": 190000,
            "expiresAt": 190000 + 86400,
            "durationSec": 86400,
            "source": "adb_license_hash",
            "licenseHash": "aaaabbbbcccc",
        }
        with patch.object(mumu_monitor, "probe_adb_file_stat", side_effect=make_stat(199500)), patch.object(
            mumu_monitor, "probe_adb_file_sha256_prefix", return_value="aaaabbbbcccc"
        ), patch.object(mumu_monitor, "read_adb_json_file", return_value=existing_adb), patch.object(
            mumu_monitor, "sync_delta_key_state_to_device"
        ) as mock_sync, patch.object(mumu_monitor.notifier, "notify_sync", return_value=True), patch.object(
            mumu_monitor, "add_event"
        ):
            r_same = mumu_monitor.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=now, force=True)

        mock_sync.assert_not_called()
        self.assertEqual(r_same["delta_key_expires_at"], 190000 + 86400)
        self.assertEqual(r_same["delta_key_source"], "adb_license_hash")

        existing_manual = {
            "version": 1,
            "renewedAt": 195000,
            "expiresAt": 195000 + 21600,
            "durationSec": 21600,
            "source": "manual_set_hours",
        }
        with patch.object(mumu_monitor, "probe_adb_file_stat", side_effect=make_stat(199900)), patch.object(
            mumu_monitor, "probe_adb_file_sha256_prefix", return_value="111122223333"
        ), patch.object(mumu_monitor, "read_adb_json_file", return_value=existing_manual), patch.object(
            mumu_monitor, "sync_delta_key_state_to_device", return_value=(True, existing_manual)
        ) as mock_sync, patch.object(mumu_monitor.notifier, "notify_sync", return_value=True), patch.object(
            mumu_monitor, "add_event"
        ):
            r_manual = mumu_monitor.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=now, force=True)

        mock_sync.assert_called_once()
        kw = mock_sync.call_args.kwargs
        self.assertEqual(kw["source"], "manual_set_hours")
        self.assertEqual(kw["expires_at"], 195000 + 21600)
        self.assertEqual(kw["license_hash"], "111122223333")
        self.assertEqual(r_manual["delta_key_expires_at"], 195000 + 21600)
        self.assertEqual(r_manual["delta_key_source"], "manual_set_hours")

        existing_manual_hashed = {
            "version": 1,
            "renewedAt": 195000,
            "expiresAt": 195000 + 86400,
            "durationSec": 86400,
            "source": "manual_reset",
            "licenseHash": "111122223333",
        }

        def fake_sync(_adb, _serial, renewed_at, duration_sec=86400, source="adb_license_hash", now=None, license_hash=None, expires_at=None):
            return True, {
                "version": 1,
                "renewedAt": renewed_at,
                "expiresAt": expires_at or (renewed_at + duration_sec),
                "durationSec": duration_sec,
                "source": source,
                "licenseHash": license_hash or "",
                "updatedAt": int(now or 0),
            }

        with patch.object(mumu_monitor, "probe_adb_file_stat", side_effect=make_stat(199950)), patch.object(
            mumu_monitor, "probe_adb_file_sha256_prefix", return_value="999988887777"
        ), patch.object(mumu_monitor, "read_adb_json_file", return_value=existing_manual_hashed), patch.object(
            mumu_monitor, "sync_delta_key_state_to_device", side_effect=fake_sync
        ) as mock_sync, patch.object(mumu_monitor.notifier, "notify_sync", return_value=True), patch.object(
            mumu_monitor, "add_event"
        ):
            r_changed = mumu_monitor.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=now, force=True)

        mock_sync.assert_called_once()
        self.assertEqual(r_changed["delta_key_source"], "adb_license_hash")
        self.assertEqual(r_changed["delta_key_renewed_at"], 199950)
        self.assertEqual(r_changed["delta_key_expires_at"], 199950 + 86400)
        self.assertEqual(roblox_watchdog.get_watchdog_state(serial).license_hash, "999988887777")

    def test_set_delta_key_remaining_adb_clamps_and_writes_hash(self) -> None:
        captured: list[dict] = []

        def fake_sync(_adb, _serial, renewed_at, duration_sec=86400, source="", now=None, license_hash=None, expires_at=None):
            payload = {
                "renewedAt": renewed_at,
                "expiresAt": renewed_at + duration_sec,
                "durationSec": duration_sec,
                "source": source,
                "licenseHash": license_hash or "",
            }
            captured.append(payload)
            return True, payload

        with patch.object(
            discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
        ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
            discord_roblox, "probe_adb_file_stat", return_value=(199000, 512)
        ), patch.object(
            discord_roblox, "probe_adb_file_sha256_prefix", return_value="deadbeef1234"
        ), patch.object(discord_roblox, "sync_delta_key_state_to_device", side_effect=fake_sync):
            low = discord_roblox.set_delta_key_remaining_adb(0.01, instance_idx=2)
            mid = discord_roblox.set_delta_key_remaining_adb(6.5, instance_idx=2)
            high = discord_roblox.set_delta_key_remaining_adb(999.0, instance_idx=2)
            bad = discord_roblox.set_delta_key_remaining_adb(float("nan"), instance_idx=2)

        self.assertTrue(low["ok"])
        self.assertAlmostEqual(low["hours"], 0.1)
        self.assertEqual(captured[0]["durationSec"], 360)
        self.assertEqual(captured[0]["source"], "manual_set_hours")
        self.assertEqual(captured[0]["licenseHash"], "deadbeef1234")

        self.assertTrue(mid["ok"])
        self.assertEqual(captured[1]["durationSec"], 23400)
        self.assertEqual(captured[1]["source"], "manual_set_hours")

        self.assertTrue(high["ok"])
        self.assertAlmostEqual(high["hours"], 168.0)
        self.assertEqual(captured[2]["durationSec"], 604800)

        self.assertFalse(bad["ok"])

        key_cmd = next(c for c in discord_bot.SLASH_COMMANDS if c["name"] == "key")
        action_opt = next(o for o in key_cmd["options"] if o["name"] == "action")
        self.assertIn("set_hours", [ch["value"] for ch in action_opt["choices"]])
        hours_opt = next(o for o in key_cmd["options"] if o["name"] == "hours")
        self.assertEqual(hours_opt["type"], 10)

        with patch.object(
            discord_bot,
            "set_delta_key_remaining_adb",
            return_value={"ok": True, "hours": 6.5, "duration_sec": 23400, "expires_at": 1800000000, "serial": "127.0.0.1:16416"},
        ) as mock_set, patch.object(discord_bot, "refresh_delta_key_hub", new_callable=AsyncMock):
            resp, _ = asyncio.run(
                discord_bot._execute_command_action("key", {"action": "set_hours", "hours": 6.5}, author_name="tester")
            )
        mock_set.assert_called_once()
        self.assertIn("6.5h", resp["embeds"][0]["description"])

    def test_disconnected_heartbeat_clears_and_fast_path_recovers_error_277(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"

        with patch.object(mumu_monitor, "find_mumu_adb", return_value=adb), patch.object(
            mumu_monitor, "get_mumu_adb_devices", return_value=[serial]
        ):
            mumu_monitor.record_bot_heartbeat(2753915549, 2, "PlayerOne", "ok", {})
            self.assertIn(serial, mumu_monitor._bot_heartbeats)
            mumu_monitor.record_bot_heartbeat(2753915549, 2, "PlayerOne", "disconnected", {})
            self.assertNotIn(serial, mumu_monitor._bot_heartbeats)

        mumu_monitor._bot_heartbeats[serial] = {"last_seen": 1000.0, "status": "ok", "place_id": 2753915549}
        with patch.object(mumu_monitor, "probe_roblox_logcat_error") as mock_logcat:
            res_fresh = mumu_monitor.evaluate_watchdog_device_sync(adb, serial, enum_idx=2, now=1005.0)
        self.assertEqual(res_fresh, "ok")
        mock_logcat.assert_not_called()

        mumu_monitor._bot_heartbeats[serial] = {"last_seen": 1000.0, "status": "ok", "place_id": 2753915549}
        with patch.object(mumu_monitor, "probe_roblox_pid", return_value="4321"), patch.object(
            mumu_monitor, "probe_roblox_logcat_error", return_value=(True, 277, "logcat:Error 277")
        ) as mock_logcat, patch.object(
            mumu_monitor, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mumu_monitor, "probe_device_net_bytes", return_value=10000
        ), patch.object(
            mumu_monitor, "probe_screen_ocr_error", return_value=(True, 277, "Disconnected (Error Code: 277)")
        ), patch.object(
            mumu_monitor, "recover_roblox_instance", return_value=True
        ) as mock_rec:
            res_fast = mumu_monitor.evaluate_watchdog_device_sync(adb, serial, enum_idx=2, now=1010.0)

        mock_logcat.assert_called_once()
        mock_rec.assert_called_once()
        self.assertEqual(res_fast, "recovered_modal")
        self.assertNotIn(serial, mumu_monitor._bot_heartbeats)

    def test_v102_hero_grind_rep_breakdown_and_partial_multi_telemetry(self) -> None:
        diag = {
            "version": "10.2.0",
            "rankName": "Overlord",
            "stats": {"tp": 1e9, "fs": 1e8, "bt": 1e8, "pp": 1e8, "tokens": 5000, "shards": 100},
            "heroGrind": {
                "kills1h": 14,
                "repPerHr": 420,
                "curTier": 5,
                "targetTier": 8,
                "repNeeded": 630,
                "etaText": "1h 30m",
                "hopState": "SCANNING",
                "poolSize": 6,
                "idleDumbbellActive": True,
            },
            "heroRepBreakdown": {
                "tier": 5,
                "bonusPct": 25,
                "title": "Lightbringer",
                "nextTitle": "Peacekeeper",
                "repNeeded": 630,
            },
            "partialMulti": {
                "stat": "FS",
                "base": 16.0,
                "nextMulti": 32.0,
                "paid": 4500.0,
                "cost": 10000.0,
                "paidPct": 125.44,
                "effectiveMulti": 23.2,
            },
        }
        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=diag):
            sp = discord_roblox.get_live_spts_snapshot()

        self.assertEqual(sp["rep_tier"], 5)
        self.assertEqual(sp["rep_bonus_pct"], 25)
        self.assertEqual(sp["rep_title"], "Lightbringer")
        self.assertEqual(sp["rep_next_title"], "Peacekeeper")
        self.assertEqual(sp["rep_needed"], 630)
        self.assertEqual(
            sp["hero_grind"],
            {
                "kills_1h": 14,
                "rep_per_hr": 420,
                "cur_tier": 5,
                "target_tier": 8,
                "rep_needed": 630,
                "eta_text": "1h 30m",
                "hop_state": "SCANNING",
                "pool_size": 6,
                "idle_dumbbell": True,
            },
        )
        self.assertEqual(
            sp["partial_multi"],
            {
                "stat": "FS",
                "base": 16.0,
                "next_multi": 32.0,
                "paid": 4500.0,
                "cost": 10000.0,
                "paid_pct": 100.0,
                "effective_multi": 23.2,
            },
        )

        sp_board = copy.deepcopy(sp)
        sp_board["partial_multi"]["paid_pct"] = 45.0
        dumped = json.dumps(discord_templates.build_spts_board_payload(sp_board, "dual"))
        self.assertIn("Partial-Pay (FS): `45.0% paid -> x23.2`", dumped)
        self.assertIn("Hero Grind: `+420/h | 14k(1h) | ETA T8: 1h 30m | Pool:6 [DB]`", dumped)

        sp_empty = copy.deepcopy(sp)
        sp_empty["hero_grind"] = {"rep_per_hr": 0, "kills_1h": 0, "hop_state": "IDLE"}
        sp_empty["partial_multi"] = {"stat": "FS", "paid_pct": 0.0, "paid": 0.0, "effective_multi": 0.0}
        dumped_empty = json.dumps(discord_templates.build_spts_board_payload(sp_empty, "dual"))
        self.assertNotIn("Partial-Pay (", dumped_empty)
        self.assertNotIn("Hero Grind:", dumped_empty)

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(None, None)):
            offline_no_adb = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(offline_no_adb["hero_grind"], {})
        self.assertEqual(offline_no_adb["partial_multi"], {})

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", return_value=None):
            offline_no_diag = discord_roblox.get_live_spts_snapshot()
        self.assertEqual(offline_no_diag["hero_grind"], {})
        self.assertEqual(offline_no_diag["partial_multi"], {})


class TestDiscordV8TopologyAndRouting(unittest.IsolatedAsyncioTestCase):
    async def test_spts_milestones_and_alerts_split_routing_and_fallback(self) -> None:
        posted_by_ch: list[tuple[str, dict]] = []
        state: dict = {
            "channel_ids": {
                "spts_milestones": "ch_ms",
                "spts_alerts": "ch_sa",
                "roblox_alerts": "ch_mumu",
            },
            "roles": {"ping_roblox": "r_rblx"},
        }

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            if method == "POST" and path.endswith("/messages"):
                cid = path.split("/")[2]
                posted_by_ch.append((cid, payload or {}))
                return 200, {"id": "m1"}, ""
            return 200, {}, ""

        base_snap = {
            "online": True,
            "rank": "Titan",
            "rep_tier": 1,
            "rep_title": "Rookie Hero",
            "time_coins_num": 500,
            "x2_owned": False,
            "power_sense": "Locked",
            "update_guard_paused": False,
            "place_version": 1590,
            "watchdog_status": "OK",
            "deaths": 0,
            "mode": "Train FS",
            "zone": "Zone 1",
            "doing": "Farming",
        }
        upgraded_snap = dict(
            base_snap,
            rank="Overlord",
            rep_tier=3,
            rep_title="Rising Hero",
            time_coins_num=805,
            power_sense="UNLOCKED",
            update_guard_paused=True,
            place_version=1591,
            watchdog_status="STALLED",
            deaths=1,
            last_death_report={"killer": "TestBoss", "lostMin": 12},
        )

        with patch.object(discord_bot, "load_station_state", side_effect=lambda: state), patch.object(
            discord_bot, "save_station_state", side_effect=lambda s: state.update(s)
        ), patch.object(discord_bot, "_discord_api", side_effect=fake_api):
            self.assertEqual(await discord_bot.check_and_dispatch_spts_milestones("FAKE_TOK", base_snap), [])
            fired = await discord_bot.check_and_dispatch_spts_milestones("FAKE_TOK", upgraded_snap)

        self.assertIn("rank_up", fired)
        self.assertIn("hero_rep_tier", fired)
        self.assertIn("death_forensics", fired)
        self.assertIn("update_guard", fired)
        self.assertIn("watchdog_stalled", fired)

        routed = {
            title: cid
            for cid, p in posted_by_ch
            for title in [p["embeds"][0]["title"]]
        }
        for title, cid in routed.items():
            if any(k in title for k in ("RANK UP", "Hero Rep Tier-Up", "x2 Skill Speed", "PowerSense")):
                self.assertEqual(cid, "ch_ms", f"Expected milestone route for {title}")
            elif any(k in title for k in ("Death Forensics", "Update Guard", "Watchdog Stalled")):
                self.assertEqual(cid, "ch_sa", f"Expected alert route for {title}")

        fallback_state = {"channel_ids": {"roblox_alerts": "ch_mumu"}}
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "rank_up"), "ch_mumu")
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "hero_rep_tier"), "ch_mumu")
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "zone_unlock"), "ch_mumu")
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "death_forensics"), "ch_mumu")
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "update_guard"), "ch_mumu")
        self.assertEqual(discord_bot._resolve_spts_alert_channel_id(fallback_state, "watchdog_stalled"), "ch_mumu")

    async def test_notifier_script_dead_routes_to_spts_alerts_and_mumu_to_recovery(self) -> None:
        self.assertEqual(discord_notifier.EVENT_CHANNEL_ROUTE_MAP["script_dead"], "spts_alerts")
        self.assertEqual(discord_notifier.EVENT_CHANNEL_ROUTE_MAP["mumu_crash"], "roblox_alerts")
        self.assertEqual(discord_notifier.EVENT_CHANNEL_ROUTE_MAP["watchdog_recovery"], "roblox_alerts")
        self.assertEqual(discord_notifier.EVENT_CHANNEL_ROUTE_MAP["delta_key_alert"], "delta_key")
        self.assertEqual(discord_notifier.ROUTE_CRITICAL_ROLE_KEY["spts_alerts"], "ping_roblox")
        self.assertEqual(discord_notifier.ROUTE_CRITICAL_ROLE_KEY["spts_milestones"], "ping_roblox")

        bot_calls: list[tuple[str, str, dict]] = []

        def fake_bot_http(method: str, url: str, _token: str, payload: dict | None):
            bot_calls.append((method, url, payload or {}))
            return 200, {}, '{"id": "m1"}'

        cfg = {
            "alerts": {
                **copy.deepcopy(DEFAULT_ALERTS_CONFIG),
                "discord_bot_token": "FAKE_TOKEN",
                "min_alert_interval_seconds": 5,
            }
        }
        station = {
            "channel_ids": {
                "delta_key": "2001",
                "spts_alerts": "2002",
                "spts_milestones": "2003",
                "roblox_alerts": "2004",
                "pc_alerts": "2005",
            },
            "roles": {"ping_roblox": "9001"},
        }
        n = DiscordNotifier(
            config_provider=lambda: cfg,
            bot_http_fn=fake_bot_http,
            station_state_provider=lambda: station,
            event_logger=lambda *_args: None,
            broadcaster=None,
        )
        n.start(asyncio.get_running_loop())
        try:
            n.enqueue(NotificationEvent("script_dead", "critical", "Script Dead", "240s", "sd1"))
            n.enqueue(NotificationEvent("mumu_crash", "critical", "MuMu Crash", "slot 1", "mc1"))
            n.enqueue(NotificationEvent("watchdog_recovery", "recovery", "Watchdog Resolved", "slot 1", "wr1"))
            await asyncio.wait_for(n._queue.join(), timeout=2.0)
        finally:
            await n.stop()

        sd_call = next(u for _, u, p in bot_calls if "Script Dead" in p["embeds"][0]["title"])
        mc_call = next(u for _, u, p in bot_calls if "MuMu Crash" in p["embeds"][0]["title"])
        wr_call = next(u for _, u, p in bot_calls if "Watchdog Resolved" in p["embeds"][0]["title"])
        self.assertIn("/channels/2002/messages", sd_call)
        self.assertIn("/channels/2004/messages", mc_call)
        self.assertIn("/channels/2004/messages", wr_call)


if __name__ == "__main__":
    unittest.main()
