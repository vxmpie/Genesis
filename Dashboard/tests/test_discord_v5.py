import asyncio
import copy
import json
import re
import sys
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.core.config import DEFAULT_ALERTS_CONFIG  # noqa: E402
from backend.services import (  # noqa: E402
    discord_bot,
    discord_notifier,
    discord_roblox,
    discord_templates,
)
from backend.services.discord_notifier import DiscordNotifier, NotificationEvent  # noqa: E402

_EMOJI_RE = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")
_DASH_RE = re.compile(r"[\u2013\u2014]")
_FAKE_PNG = b"\x89PNG\r\n\x1a\n" + (b"\x00" * 64)


# --- Formatters & Hygiene Tests ---
class TestDiscordV5TemplatesAndHygiene(unittest.TestCase):
    def test_v5_topology_constants_and_zero_emoji_dash_hygiene(self) -> None:
        self.assertEqual(discord_templates.TOPOLOGY_VERSION, 5)
        self.assertEqual(len(discord_templates.ALL_CATEGORIES), 6)
        self.assertEqual(
            discord_templates.ALL_CATEGORIES,
            (
                "[00] LIVE STATUS",
                "[01] START HERE",
                "[02] ROBLOX ARCADE",
                "[03] PC CONTROL",
                "[04] NEWS & DROPS",
                "[05] CHILL & VOICE",
            ),
        )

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
            "fs_hr": "12T",
            "active_quest": "Kill 50 Mobs",
            "eta_text": "14m",
            "progress_pct": 82.0,
            "next_bp": "BT 15Qa",
            "guardian_m1": "ON",
            "guardian_m2": "Off",
            "power_sense": "ON",
            "time_coins": "850",
            "x2_owned": True,
            "delta_key": {"tracked": True, "state": "armed", "remaining_sec": 36000, "short_text": "10h 0m", "expires_at": 1800000000, "renewed_at": 1799913600, "source": "manual_reset", "serial": "127.0.0.1:16416"},
            "fps": 60,
            "ram_mb": 1240.5,
            "remotes_min": 18.2,
            "deaths": 0,
            "stealth": True,
            "watchdog_status": "OK",
            "top_yields": ["Plasma Gym: 12T/hr"],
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
            discord_templates.build_roblox_alerts_header_payload("dual"),
            discord_templates.build_pc_console_payload(lang="dual"),
            discord_templates.build_pc_alerts_header_payload("dual"),
            discord_templates.build_vault_header_payload("dual"),
            discord_templates.attach_tech_tab_menu({"embeds": [], "components": []}, "tech", "dual"),
            discord_templates.ROLE_DEFINITIONS,
            discord_templates.CHANNEL_TOPICS,
        ]
        for p in payloads:
            dumped = json.dumps(p, ensure_ascii=False)
            self.assertIsNone(_EMOJI_RE.search(dumped), f"Emoji found in template: {dumped[:120]}")
            self.assertIsNone(_DASH_RE.search(dumped), f"Em/En dash found in template: {dumped[:120]}")

        spts_card = discord_templates.build_spts_board_payload(spts_snap, "dual")
        self.assertIn("```ansi", spts_card["embeds"][0]["description"])
        self.assertIn("<t:1800000000:R>", json.dumps(spts_card))
        key_card = discord_templates.build_delta_key_hub_payload(spts_snap["delta_key"], "dual")
        self.assertIn("<t:1800000000:R>", json.dumps(key_card))

        pc_card = discord_templates.build_pc_console_payload(lang="dual")
        self.assertEqual(len(pc_card["components"]), 3)
        self.assertEqual(pc_card["components"][1]["components"][0]["type"], 3)
        self.assertEqual(pc_card["components"][1]["components"][0]["custom_id"], "sel:pc_maint")

        welcome_card = discord_templates.build_welcome_hub_payload({}, {}, "dual")
        sel = welcome_card["components"][0]["components"][0]
        self.assertEqual(sel["type"], 3)
        self.assertEqual(sel["custom_id"], "sel:self_roles")
        self.assertEqual(sel["min_values"], 0)
        self.assertEqual(sel["max_values"], 5)

    def test_short_num_and_ansi_bar(self) -> None:
        self.assertEqual(discord_roblox.format_short_num(999), "999")
        self.assertEqual(discord_roblox.format_short_num(1500), "1.50K")
        self.assertEqual(discord_roblox.format_short_num(2_500_000_000), "2.50B")
        self.assertEqual(discord_roblox.format_short_num(3e15), "3.00Qa")
        self.assertEqual(discord_roblox.format_short_num(4e33), "4.00Dc")

        green = discord_roblox.build_ansi_bar(85)
        yellow = discord_roblox.build_ansi_bar(55)
        cyan = discord_roblox.build_ansi_bar(25)
        red = discord_roblox.build_ansi_bar(5)
        self.assertIn("\x1b[32m", green)
        self.assertIn("85%", green)
        self.assertIn("\x1b[33m", yellow)
        self.assertIn("\x1b[36m", cyan)
        self.assertIn("\x1b[31m", red)


# --- discord_roblox ADB & Key Sanitization Tests ---
class TestDiscordRobloxBridge(unittest.TestCase):
    def test_spts_warnetopia_and_delta_key_snapshot_parsing(self) -> None:
        fake_spts = {
            "version": "v8.5.0",
            "rankName": "Titan",
            "timestamp": "2026-12-29 13:10:00",
            "stats": {"tp": 2500000, "fs": 1.2e12, "bt": 3.4e12, "pp": 5e9, "tokens": 12000, "shards": 450},
            "rates": {"killsPerHour": 95, "shardsPerHour": 32, "fsPerHour": 5e10},
            "activeMode": "Blitz",
            "currentZone": "Safe Zone",
            "doing": "Farming",
            "nextQuestSummary": {"title": "Punch 100", "progressPct": 60},
            "trainingEta": {"etaText": "20m"},
            "btLadder": {"nextBreakpoint": "5T BT"},
            "timeCoins": {"balance": 1200, "x2Owned": True},
            "guardianAutopilot": {"m1State": "Active", "m2State": "Idle"},
            "v138Live": {"powerSense": {"enabled": True}},
            "perf": {"fps": 58, "ramMb": 1150.4},
            "remotesPerMin": 14.5,
            "deaths": 1,
            "strictStealth": True,
            "rateHealth": {"status": "OK"},
            "blitzYield": {"bestFs": {"name": "Crystal", "rate": 5e10}},
        }
        fake_warn = {
            "lotId": 7,
            "exportedAt": "2026-12-29 13:11:00",
            "perf": {"fps": 49, "ramMb": 870.2},
            "byteHistory": [{"name": "byte_craft", "detail": "item=RTX"}],
            "logs": [{"time": "13:11:00", "name": "order_done", "detail": "ok"}],
        }
        fake_key = {"renewedAt": 1700000000, "expiresAt": 1700086400, "durationSec": 86400, "source": "manual_reset"}

        def fake_read(_adb, _serial, remote_path):
            if remote_path == discord_roblox.SPTS_DIAG_REMOTE_PATH:
                return fake_spts
            if remote_path == discord_roblox.WARNETOPIA_DIAG_REMOTE_PATH:
                return fake_warn
            if remote_path == discord_roblox.DELTA_KEY_STATE_REMOTE_PATH:
                return fake_key
            return None

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox, "read_adb_json_file", side_effect=fake_read):
            sp = discord_roblox.get_live_spts_snapshot()
            wn = discord_roblox.get_live_warnetopia_snapshot()
            dk = discord_roblox.get_live_delta_key_snapshot()

        self.assertTrue(sp["online"])
        self.assertEqual(sp["rank"], "Titan")
        self.assertEqual(sp["tp"], "2.50M")
        self.assertEqual(sp["fs"], "1.20T")
        self.assertTrue(sp["x2_owned"])
        self.assertEqual(sp["progress_pct"], 60.0)
        self.assertTrue(sp["stealth"])
        self.assertEqual(sp["top_yields"], ["Crystal: 50.0B"])

        self.assertTrue(wn["online"])
        self.assertEqual(wn["lot_id"], 7)
        self.assertEqual(wn["fps"], 49)
        self.assertEqual(len(wn["recent_crafts"]), 1)
        self.assertEqual(len(wn["recent_logs"]), 1)

        self.assertTrue(dk["tracked"])
        self.assertEqual(dk["expires_at"], 1700086400)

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


# --- Smart Multi-Channel Alert Router Tests ---
class TestDiscordNotifierSmartRouter(unittest.IsolatedAsyncioTestCase):
    async def test_routes_pc_roblox_and_delta_key_plus_webhook_fallback(self) -> None:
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
            "channel_ids": {
                "delta_key": "1001",
                "roblox_alerts": "1002",
                "pc_alerts": "1003",
            }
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

        urls = [u for _, u, _ in bot_calls]
        self.assertTrue(any("/channels/1001/messages" in u for u in urls))
        self.assertEqual(sum(1 for u in urls if "/channels/1002/messages" in u), 2)
        self.assertEqual(sum(1 for u in urls if "/channels/1003/messages" in u), 2)
        self.assertTrue(all("username" not in p for _, _, p in bot_calls))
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


# --- Dropdown Handlers & v4->v5 Migration Tests ---
class TestDiscordV5InteractionsAndMigration(unittest.IsolatedAsyncioTestCase):
    async def test_select_menus_pc_maint_and_self_roles(self) -> None:
        api_calls: list[tuple[str, str, dict | None]] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            api_calls.append((method, path, payload))
            return 204, {}, ""

        mock_state = {
            "guild_id": "g1",
            "roles": {
                "ping_roblox": "r_roblox",
                "ping_pc": "r_pc",
                "ping_games": "r_games",
            },
            "channel_ids": {"pc_console": "c_pc"},
        }
        svc = discord_bot.DiscordBotService()

        with patch.object(discord_bot, "load_station_state", return_value=mock_state), patch.object(
            discord_bot, "_discord_api", side_effect=fake_api
        ), patch.object(
            discord_bot, "_execute_command_action", new_callable=AsyncMock, return_value=({"embeds": [{"title": "[PREVIEW] Clean"}]}, None)
        ) as mock_exec:
            await svc._handle_interaction(
                {
                    "id": "i1",
                    "token": "t1",
                    "application_id": "a1",
                    "type": 3,
                    "channel_id": "c_pc",
                    "data": {"component_type": 3, "custom_id": "sel:pc_maint", "values": ["clean_preview"]},
                },
                "tok",
            )
            mock_exec.assert_called_once()
            self.assertEqual(mock_exec.call_args[0][0], "clean_preview")

            await svc._handle_interaction(
                {
                    "id": "i2",
                    "token": "t2",
                    "application_id": "a1",
                    "guild_id": "g1",
                    "type": 3,
                    "channel_id": "c_welcome",
                    "member": {"roles": ["r_pc"], "user": {"id": "u1", "username": "player"}},
                    "data": {"component_type": 3, "custom_id": "sel:self_roles", "values": ["ping_roblox"]},
                },
                "tok",
            )

        self.assertTrue(any(m == "PUT" and p.endswith("/members/u1/roles/r_roblox") for m, p, _ in api_calls))
        self.assertTrue(any(m == "DELETE" and p.endswith("/members/u1/roles/r_pc") for m, p, _ in api_calls))
        callbacks = [pl for m, p, pl in api_calls if m == "POST" and p.endswith("/callback")]
        self.assertTrue(all(cb == {"type": 5, "data": {"flags": 64}} for cb in callbacks))

    async def test_provision_guild_station_migrates_v4_to_v5_without_duplicates(self) -> None:
        channels = [
            {"id": "cat_hud_old", "name": "[00] TELEMETRY ARRAY", "type": 4},
            {"id": "cat_br_old", "name": "[01] BRIDGE COMMAND", "type": 4},
            {"id": "cat_in_old", "name": "[02] INTEL CORTEX", "type": 4},
            {"id": "cat_cr_old", "name": "[03] CREW QUARTERS", "type": 4},
            {"id": "ch_bridge", "name": "bridge-command", "type": 0, "parent_id": "cat_br_old"},
            {"id": "ch_wall", "name": "command-wall", "type": 0, "parent_id": "cat_br_old"},
            {"id": "ch_central", "name": "central-command", "type": 0, "parent_id": "cat_br_old"},
            {"id": "ch_reactor", "name": "reactor-telemetry", "type": 0, "parent_id": "cat_br_old"},
            {"id": "ch_datacore", "name": "captain-datacore", "type": 0, "parent_id": "cat_br_old"},
            {"id": "ch_google", "name": "google-gemini-radar", "type": 0, "parent_id": "cat_in_old"},
            {"id": "ch_ai", "name": "ai-singularity-feed", "type": 0, "parent_id": "cat_in_old"},
            {"id": "ch_tech", "name": "tech-cyber-radar", "type": 0, "parent_id": "cat_in_old"},
            {"id": "ch_world", "name": "world-market-pulse", "type": 0, "parent_id": "cat_in_old"},
            {"id": "ch_loot", "name": "free-games-loot", "type": 0, "parent_id": "cat_in_old"},
            {"id": "ch_chat", "name": "observation-lounge", "type": 0, "parent_id": "cat_cr_old"},
            {"id": "ch_clips", "name": "holodeck-archives", "type": 0, "parent_id": "cat_cr_old"},
        ]
        next_id = 5000
        deleted_ids: list[str] = []
        created_names: list[str] = []

        async def fake_api(method: str, path: str, _token=None, payload=None, **_kw):
            nonlocal next_id
            if method == "GET" and path == "/users/@me":
                return 200, {"id": "bot_1"}, ""
            if method == "GET" and path == "/channels/ch_reactor":
                return 200, {"id": "ch_reactor", "guild_id": "g_1"}, ""
            if method == "GET" and path == "/guilds/g_1":
                return 200, {"id": "g_1", "owner_id": "owner_1"}, ""
            if method == "GET" and path == "/guilds/g_1/roles":
                return 200, [{"id": "r_old_ov", "name": "OVERLORD"}], ""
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
            if method == "DELETE" and path.startswith("/channels/"):
                cid = path.split("/")[-1]
                deleted_ids.append(cid)
                channels[:] = [c for c in channels if c["id"] != cid]
                return 204, {}, ""
            if method == "PUT" and path.endswith("/commands"):
                return 200, [], ""
            return 200, {}, ""

        saved_state: dict = {
            "command_deck_channel_id": "ch_bridge",
            "command_wall_channel_id": "ch_wall",
            "central_command_channel_id": "ch_central",
            "reactor_channel_id": "ch_reactor",
            "dropzone_channel_id": "ch_datacore",
            "intel_channel_ids": {
                "google": "ch_google",
                "ai": "ch_ai",
                "tech": "ch_tech",
                "world": "ch_world",
                "loot": "ch_loot",
            },
        }

        def fake_save(st: dict) -> None:
            saved_state.clear()
            saved_state.update(st)

        with patch.object(discord_bot, "_discord_api", side_effect=fake_api), patch.object(
            discord_bot, "load_station_state", side_effect=lambda: dict(saved_state)
        ), patch.object(discord_bot, "save_station_state", side_effect=fake_save), patch.object(
            discord_bot, "format_hud_channel_names", return_value=["PC: 10%", "MUMU: 1 ON", "SPTS: Live", "KEY: 12h"]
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
            res = await discord_bot.provision_guild_station("FAKE_TOKEN", "ch_reactor")

        self.assertTrue(res["ok"])
        self.assertEqual(res["topology_version"], 5)
        self.assertEqual(saved_state["topology_version"], 5)
        self.assertEqual(saved_state["channel_ids"]["pc_console"], "ch_bridge")
        self.assertEqual(saved_state["channel_ids"]["pc_alerts"], "ch_reactor")
        self.assertEqual(saved_state["channel_ids"]["command_guide"], "ch_wall")
        self.assertEqual(saved_state["channel_ids"]["my_vault"], "ch_datacore")
        self.assertEqual(saved_state["channel_ids"]["tech_and_ai"], "ch_ai")
        self.assertIn("ch_central", deleted_ids)
        self.assertIn("ch_tech", deleted_ids)
        self.assertNotIn("ch_chat", deleted_ids)
        self.assertNotIn("ch_clips", deleted_ids)
        self.assertNotIn("pc-console", created_names)
        self.assertNotIn("pc-alerts", created_names)
        self.assertNotIn("chill-chat", created_names)
        self.assertIn("spts-live", created_names)
        self.assertIn("warnetopia-live", created_names)
        self.assertIn("delta-key-hub", created_names)
        self.assertIn("roblox-alerts", created_names)
        self.assertIn("welcome-hub", created_names)


if __name__ == "__main__":
    unittest.main()
