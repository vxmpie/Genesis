import copy
import json
import sys
import tempfile
import unittest
import zipfile
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.api import routes  # noqa: E402
from backend.core import auth, config  # noqa: E402
from backend.services import backup_service, host_resilience  # noqa: E402


class _FakeRequest:
    def __init__(
        self,
        headers: dict[str, str] | None = None,
        query_params: dict[str, str] | None = None,
        peer_ip: str = "127.0.0.1",
    ) -> None:
        self.headers = headers or {}
        self.query_params = query_params or {}
        self.client = type("Client", (), {"host": peer_ip})()


class TestRamLeakAutoValve(unittest.TestCase):
    def setUp(self) -> None:
        self.base_cfg = {
            "ram_valve_enabled": True,
            "ram_valve_threshold_mb": 2600,
            "ram_valve_sustain_sec": 300,
            "ram_valve_cooldown_sec": 14400,
            "ram_valve_min_key_sec": 7200,
        }
        self.safe_diag = {
            "activeMode": "Train FS",
            "doing": "Training Fist Strength",
            "updateGuard": {"paused": False},
            "btRetreat": {"active": False},
            "combatRetreating": False,
            "evading": False,
        }
        self.safe_key = {"tracked": True, "state": "armed", "remaining_sec": 36000}

    def test_sustain_then_trigger_and_4h_cooldown(self) -> None:
        state: dict = {}
        ok, reason, state = host_resilience.evaluate_ram_valve(
            2750.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=1000.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")
        self.assertEqual(state["high_since"], 1000.0)

        ok, reason, state = host_resilience.evaluate_ram_valve(
            2800.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=1250.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")

        ok, reason, state = host_resilience.evaluate_ram_valve(
            2820.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=1300.0
        )
        self.assertTrue(ok)
        self.assertEqual(reason, "triggered")
        self.assertEqual(state["last_restart_at"], 1300.0)
        self.assertEqual(state["restart_count"], 1)

        ok, reason, state = host_resilience.evaluate_ram_valve(
            2900.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=2000.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")

        ok, reason, state = host_resilience.evaluate_ram_valve(
            2900.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=2400.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "cooldown_active")

        ok, reason, state = host_resilience.evaluate_ram_valve(
            2900.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=1300.0 + 14400.0
        )
        self.assertTrue(ok)
        self.assertEqual(reason, "triggered")

    def test_disabled_or_below_threshold_resets_sustain(self) -> None:
        state = {"high_since": 100.0}
        ok, reason, next_state = host_resilience.evaluate_ram_valve(
            2200.0, self.safe_diag, self.safe_key, state, self.base_cfg, now=500.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "below_threshold")
        self.assertIsNone(next_state["high_since"])

        cfg_off = {**self.base_cfg, "ram_valve_enabled": False}
        ok, reason, next_state = host_resilience.evaluate_ram_valve(
            3200.0, self.safe_diag, self.safe_key, {"high_since": 100.0}, cfg_off, now=500.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "disabled")
        self.assertIsNone(next_state["high_since"])

    def test_delta_key_blocking(self) -> None:
        sustained_state = {"high_since": 100.0}
        for key_state in ("locked", "warning", "expired"):
            ok, reason, _ = host_resilience.evaluate_ram_valve(
                2800.0,
                self.safe_diag,
                {"tracked": True, "state": key_state, "remaining_sec": 20000},
                sustained_state,
                self.base_cfg,
                now=500.0,
            )
            self.assertFalse(ok)
            self.assertEqual(reason, f"delta_key_{key_state}")

        ok, reason, _ = host_resilience.evaluate_ram_valve(
            2800.0,
            self.safe_diag,
            {"tracked": True, "state": "armed", "remaining_sec": 5000},
            sustained_state,
            self.base_cfg,
            now=500.0,
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "delta_key_min_remaining")

    def test_safe_gate_blocks_all_unsafe_diag_states(self) -> None:
        sustained_state = {"high_since": 100.0}
        unsafe_cases = [
            {**self.safe_diag, "updateGuard": {"paused": True}},
            {**self.safe_diag, "btRetreat": {"active": True}},
            {**self.safe_diag, "combatRetreating": True},
            {**self.safe_diag, "evading": True},
            {**self.safe_diag, "activeMode": "Quest"},
            {**self.safe_diag, "activeMode": "Gear"},
            {**self.safe_diag, "activeMode": "Evade"},
            {**self.safe_diag, "activeMode": "UpdateGuard"},
            {**self.safe_diag, "doing": "Talking to Sathopian NPC"},
            {**self.safe_diag, "doing": "Rolling aura gacha"},
        ]
        for diag in unsafe_cases:
            ok, reason, _ = host_resilience.evaluate_ram_valve(
                2900.0, diag, self.safe_key, sustained_state, self.base_cfg, now=500.0
            )
            self.assertFalse(ok, f"Expected block for diag={diag}")
            self.assertTrue(reason.startswith("unsafe_"), f"Unexpected reason={reason}")

    def test_execute_ram_valve_restart_flushes_waits_recovers_and_notifies(self) -> None:
        with patch.object(
            host_resilience,
            "send_spts_remote_command_adb",
            return_value={"ok": True, "acked": True},
        ) as mock_cmd, patch.object(
            host_resilience.time, "sleep"
        ) as mock_sleep, patch.object(
            host_resilience, "get_instance_place_id", return_value=2202352383
        ), patch.object(
            host_resilience, "recover_roblox_instance", return_value=True
        ) as mock_recover, patch.object(
            host_resilience, "add_event"
        ) as mock_event, patch.object(
            host_resilience.notifier, "_loop", None
        ), patch.object(
            host_resilience.notifier, "enqueue", return_value=True
        ) as mock_enqueue:
            res = host_resilience.execute_ram_valve_restart(1, "127.0.0.1:16384", 2810.5)

        self.assertTrue(res["ok"])
        mock_cmd.assert_called_once_with(
            "toggle_pause", {"paused": True}, instance_idx=1, wait_ack_sec=3.0
        )
        mock_sleep.assert_called_once_with(3.0)
        mock_recover.assert_called_once_with(
            "127.0.0.1:16384", 2202352383, 1, reason="ram_valve"
        )
        mock_event.assert_called_once()
        self.assertEqual(mock_event.call_args.args[0], "watchdog")
        mock_enqueue.assert_called_once()
        event_obj = mock_enqueue.call_args.args[0]
        self.assertEqual(event_obj.channel_route, "roblox_alerts")

    def test_evaluate_ram_soft_trim_sustain_cooldown_and_preserves_high_since(self) -> None:
        cfg = {
            **self.base_cfg,
            "ram_valve_soft_trim_enabled": True,
            "ram_valve_soft_trim_mb": 2200,
            "ram_valve_soft_trim_sustain_sec": 600,
            "ram_valve_soft_trim_cooldown_sec": 3600,
        }
        state: dict = {"high_since": 999.0}

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2100.0, state, cfg, now=1000.0)
        self.assertFalse(ok)
        self.assertEqual(reason, "below_threshold")
        self.assertEqual(state["high_since"], 999.0)

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2300.0, state, cfg, now=1000.0)
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")
        self.assertEqual(state["soft_trim_since"], 1000.0)
        self.assertEqual(state["high_since"], 999.0)

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2350.0, state, cfg, now=1599.0)
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2350.0, state, cfg, now=1600.0)
        self.assertTrue(ok)
        self.assertEqual(reason, "soft_trim")
        self.assertEqual(state["soft_trim_count"], 1)
        self.assertEqual(state["last_soft_trim_at"], 1600.0)
        self.assertIsNone(state["soft_trim_since"])
        self.assertEqual(state["high_since"], 999.0)

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2350.0, state, cfg, now=2000.0)
        self.assertFalse(ok)
        self.assertEqual(reason, "sustaining")

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2350.0, state, cfg, now=2600.0)
        self.assertFalse(ok)
        self.assertEqual(reason, "cooldown_active")

        ok, reason, state = host_resilience.evaluate_ram_soft_trim(2350.0, state, cfg, now=1600.0 + 3600.0)
        self.assertTrue(ok)
        self.assertEqual(reason, "soft_trim")
        self.assertEqual(state["soft_trim_count"], 2)

        ok_off, reason_off, st_off = host_resilience.evaluate_ram_soft_trim(
            2400.0, {"soft_trim_since": 100.0, "high_since": 999.0}, {**cfg, "ram_valve_soft_trim_enabled": False}, now=6000.0
        )
        self.assertFalse(ok_off)
        self.assertEqual(reason_off, "disabled")
        self.assertIsNone(st_off["soft_trim_since"])
        self.assertEqual(st_off["high_since"], 999.0)

    def test_evaluate_ram_valve_defcon1_guard(self) -> None:
        sustained_state = {"high_since": 100.0}
        diag_defcon1 = {
            **self.safe_diag,
            "aliveInsurance": {"enabled": True, "defcon": 1, "label": "DEFCON 1"},
        }
        ok, reason, next_state = host_resilience.evaluate_ram_valve(
            2900.0, diag_defcon1, self.safe_key, sustained_state, self.base_cfg, now=500.0
        )
        self.assertFalse(ok)
        self.assertEqual(reason, "unsafe_alive_defcon1")
        self.assertEqual(next_state["last_status"], "blocked:alive_defcon1")

        diag_defcon2 = {
            **self.safe_diag,
            "aliveInsurance": {"enabled": True, "defcon": 2, "label": "DEFCON 2"},
        }
        ok2, reason2, _ = host_resilience.evaluate_ram_valve(
            2900.0, diag_defcon2, self.safe_key, sustained_state, self.base_cfg, now=500.0
        )
        self.assertTrue(ok2)
        self.assertEqual(reason2, "triggered")

        cfg_no_guard = {**self.base_cfg, "ram_valve_block_defcon1": False}
        ok3, reason3, _ = host_resilience.evaluate_ram_valve(
            2900.0, diag_defcon1, self.safe_key, sustained_state, cfg_no_guard, now=500.0
        )
        self.assertTrue(ok3)
        self.assertEqual(reason3, "triggered")

    def test_step_ram_valve_check_soft_trim_and_defcon1_alert_dedupe(self) -> None:
        orig_states = copy.deepcopy(host_resilience._ram_valve_states)
        host_resilience._ram_valve_states.clear()
        try:
            fake_health = {"devices": [{"index": 1, "adb_port": 16384, "ram_mb": 2750.0}]}
            diag_defcon1 = {
                **self.safe_diag,
                "aliveInsurance": {"enabled": True, "defcon": 1},
            }
            host_resilience._ram_valve_states["1"] = {
                "soft_trim_since": 100.0,
                "high_since": 200.0,
            }
            with patch.object(host_resilience, "_get_resilience_cfg", return_value={
                **self.base_cfg,
                "ram_valve_soft_trim_enabled": True,
                "ram_valve_soft_trim_mb": 2200,
                "ram_valve_soft_trim_sustain_sec": 600,
                "ram_valve_block_defcon1": True,
            }), patch.object(
                host_resilience, "check_mumu_health", return_value=fake_health
            ), patch.object(
                host_resilience, "find_mumu_adb", return_value=Path("adb.exe")
            ), patch.object(
                host_resilience,
                "read_adb_json_file",
                side_effect=[diag_defcon1, None, diag_defcon1, None],
            ), patch.object(
                host_resilience,
                "governor_instance_action",
                return_value={"success": True, "action": "trim_ram"},
            ) as mock_gov, patch.object(
                host_resilience, "execute_ram_valve_restart"
            ) as mock_restart, patch.object(
                host_resilience, "add_event"
            ), patch.object(
                host_resilience, "_enqueue_notification", return_value=True
            ) as mock_notify:
                actions1 = host_resilience.step_ram_valve_check(now=800.0)
                actions2 = host_resilience.step_ram_valve_check(now=1200.0)

            self.assertEqual(len(actions1), 1)
            self.assertEqual(actions1[0]["action"], "soft_trim")
            self.assertTrue(actions1[0]["ok"])
            self.assertEqual(actions2, [])
            mock_gov.assert_called_once_with(1, "trim_ram")
            mock_restart.assert_not_called()
            mock_notify.assert_called_once()
            ev = mock_notify.call_args.args[0]
            self.assertEqual(ev.channel_route, "roblox_alerts")
            self.assertEqual(ev.dedupe_key, "ram_valve_defcon1:1")
        finally:
            host_resilience._ram_valve_states.clear()
            host_resilience._ram_valve_states.update(orig_states)


class TestNightPowerCapProfile(unittest.TestCase):
    def setUp(self) -> None:
        self._orig_cfg = copy.deepcopy(config.CONFIG)
        self._orig_night = copy.deepcopy(host_resilience._night_state)
        host_resilience._night_state.update(
            {
                "night_active": False,
                "saved_day_guid": "",
                "active_scheme_guid": "",
                "last_transition": "",
                "last_transition_at": "",
                "extreme_afk_applied": False,
                "last_check_at": "",
            }
        )

    def tearDown(self) -> None:
        config.CONFIG.clear()
        config.CONFIG.update(self._orig_cfg)
        host_resilience._night_state.clear()
        host_resilience._night_state.update(self._orig_night)

    def test_window_check_standard_and_overnight_wrap(self) -> None:
        cfg_std = {"night_profile_enabled": True, "night_start_hour": 1, "night_end_hour": 7}
        self.assertFalse(host_resilience.is_night_window_active(cfg_std, datetime(2026, 12, 30, 0, 59)))
        self.assertTrue(host_resilience.is_night_window_active(cfg_std, datetime(2026, 12, 30, 1, 0)))
        self.assertTrue(host_resilience.is_night_window_active(cfg_std, datetime(2026, 12, 30, 6, 59)))
        self.assertFalse(host_resilience.is_night_window_active(cfg_std, datetime(2026, 12, 30, 7, 0)))

        cfg_wrap = {"night_profile_enabled": True, "night_start_hour": 23, "night_end_hour": 6}
        self.assertFalse(host_resilience.is_night_window_active(cfg_wrap, datetime(2026, 12, 30, 22, 30)))
        self.assertTrue(host_resilience.is_night_window_active(cfg_wrap, datetime(2026, 12, 30, 23, 0)))
        self.assertTrue(host_resilience.is_night_window_active(cfg_wrap, datetime(2026, 12, 31, 2, 15)))
        self.assertFalse(host_resilience.is_night_window_active(cfg_wrap, datetime(2026, 12, 31, 6, 0)))

        cfg_off = {"night_profile_enabled": False, "night_start_hour": 23, "night_end_hour": 6}
        self.assertFalse(host_resilience.is_night_window_active(cfg_off, datetime(2026, 12, 31, 2, 0)))

    def test_step_night_saves_and_restores_original_guid(self) -> None:
        day_guid = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
        config.CONFIG["resilience"] = {
            **config.DEFAULT_CONFIG["resilience"],
            "night_profile_enabled": True,
            "night_start_hour": 23,
            "night_end_hour": 6,
            "night_spts_extreme_afk": True,
        }
        set_calls: list[str] = []

        def fake_set(guid: str) -> bool:
            set_calls.append(guid)
            return True

        with patch.object(
            host_resilience, "get_active_power_scheme_guid", return_value=day_guid
        ), patch.object(
            host_resilience, "set_power_scheme_guid", side_effect=fake_set
        ), patch.object(
            host_resilience, "send_spts_remote_command_adb", return_value={"ok": True}
        ) as mock_cmd, patch.object(
            host_resilience, "_save_persisted_night_state"
        ), patch.object(
            host_resilience, "add_event"
        ):
            enter_res = host_resilience.step_night_power_profile(datetime(2026, 12, 30, 23, 30))
            self.assertEqual(enter_res["action"], "activated_power_saver")
            self.assertTrue(enter_res["night_active"])
            self.assertEqual(enter_res["saved_day_guid"], day_guid)
            self.assertEqual(set_calls, [host_resilience.POWER_SAVER_GUID])
            mock_cmd.assert_called_with("toggle_extreme_afk", {"enabled": True}, wait_ack_sec=2.0)

            leave_res = host_resilience.step_night_power_profile(datetime(2026, 12, 31, 6, 15))
            self.assertEqual(leave_res["action"], "restored_day_plan")
            self.assertFalse(leave_res["night_active"])
            self.assertEqual(leave_res["saved_day_guid"], "")
            self.assertEqual(set_calls, [host_resilience.POWER_SAVER_GUID, day_guid])

    def test_night_spts_extreme_afk_defaults_to_false(self) -> None:
        self.assertFalse(config.DEFAULT_CONFIG["resilience"]["night_spts_extreme_afk"])
        config.CONFIG["resilience"] = {}
        status = host_resilience.get_resilience_status()
        self.assertFalse(status["config"]["night_spts_extreme_afk"])


class TestMobileApiAndSptsLiveRoutes(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self._orig_cfg = copy.deepcopy(config.CONFIG)
        auth.reset_mobile_rate_limits()
        routes._invalidate_spts_live_cache()

    def tearDown(self) -> None:
        config.CONFIG.clear()
        config.CONFIG.update(self._orig_cfg)
        auth.reset_mobile_rate_limits()
        routes._invalidate_spts_live_cache()

    def test_mask_config_and_dr_backup_strip_mobile_key_secrets(self) -> None:
        with patch.object(auth, "save_config"):
            raw_key = auth.rotate_mobile_api_key()
        self.assertTrue(raw_key.startswith("gns_mob_"))
        stored_hash = config.CONFIG["mobile_api"]["api_key_hash"]
        stored_salt = config.CONFIG["mobile_api"]["salt"]
        self.assertTrue(stored_hash and stored_salt)

        masked = config.mask_config_for_client(config.CONFIG)
        self.assertEqual(
            set(masked["mobile_api"].keys()),
            {"configured", "enabled", "rate_limit_per_min"},
        )
        self.assertTrue(masked["mobile_api"]["configured"])
        masked_text = json.dumps(masked)
        self.assertNotIn(raw_key, masked_text)
        self.assertNotIn(stored_hash, masked_text)
        self.assertNotIn(stored_salt, masked_text)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            cfg_file = root / "config.json"
            cfg_file.write_text(json.dumps(config.CONFIG), encoding="utf-8")
            with patch.object(backup_service, "add_event"):
                res = backup_service.create_dr_snapshot(
                    dest_dir=root / "backups",
                    keep=7,
                    sources=[(cfg_file, "Dashboard/config.json")],
                )
            with zipfile.ZipFile(res["path"], "r") as zf:
                dumped = zf.read("Dashboard/config.json").decode("utf-8")
                self.assertNotIn(stored_hash, dumped)
                self.assertNotIn(stored_salt, dumped)
                parsed = json.loads(dumped)
                self.assertEqual(parsed["mobile_api"]["api_key_hash"], "[REDACTED]")
                self.assertEqual(parsed["mobile_api"]["salt"], "[REDACTED]")

    async def test_mobile_api_auth_rate_limit_allowlist_and_snap(self) -> None:
        config.CONFIG["auth"]["enabled"] = False
        config.CONFIG["mobile_api"] = {
            "enabled": True,
            "api_key_hash": "",
            "salt": "",
            "rate_limit_per_min": 3,
        }

        unconfigured_resp = await routes.api_mobile_status(_FakeRequest(peer_ip="127.0.0.1"))
        self.assertEqual(unconfigured_resp.status_code, 401)

        with patch.object(auth, "save_config"):
            raw_key = auth.rotate_mobile_api_key()
        config.CONFIG["mobile_api"]["rate_limit_per_min"] = 3

        missing_resp = await routes.api_mobile_status(_FakeRequest(peer_ip="127.0.0.1"))
        self.assertEqual(missing_resp.status_code, 401)

        wrong_resp = await routes.api_mobile_status(
            _FakeRequest(headers={"Authorization": "Bearer wrong_key"}, peer_ip="127.0.0.1")
        )
        self.assertEqual(wrong_resp.status_code, 401)

        fake_snap = {"online": True, "rank": "Superhuman", "mode": "Train FS", "active_stat": "FS", "active_rate_hr": "1.2M", "delta_key": {"short_text": "18h"}}
        with patch.object(routes, "get_live_spts_snapshot", return_value=fake_snap), patch.object(
            routes, "check_mumu_health", return_value={"devices": [{"index": 1}]}
        ), patch.object(
            routes, "get_resilience_status", return_value={"config": {"ram_valve_enabled": True}, "night_profile": {"night_active": False}}
        ), patch.object(
            routes, "capture_roblox_screenshot_png", return_value=(b"\x89PNG\r\n\x1a\nfake", "MuMu (1)")
        ):
            ok_status = await routes.api_mobile_status(
                _FakeRequest(headers={"Authorization": f"Bearer {raw_key}"}, peer_ip="10.0.0.5")
            )
            self.assertEqual(ok_status.status_code, 200)
            body = json.loads(ok_status.body.decode("utf-8"))
            self.assertTrue(body["ok"])
            self.assertEqual(body["action"], "status")

            bad_action = await routes.api_mobile_action(
                _FakeRequest(headers={"X-Mobile-Key": raw_key}, peer_ip="10.0.0.5"),
                "drop_database",
            )
            self.assertEqual(bad_action.status_code, 400)

            snap_resp = await routes.api_mobile_action(
                _FakeRequest(headers={"Authorization": f"Bearer {raw_key}"}, peer_ip="10.0.0.5"),
                "snap_mumu",
            )
            self.assertEqual(snap_resp.status_code, 200)
            self.assertEqual(snap_resp.media_type, "image/png")
            self.assertTrue(snap_resp.body.startswith(b"\x89PNG"))

            burst_resp = await routes.api_mobile_status(
                _FakeRequest(headers={"Authorization": f"Bearer {raw_key}"}, peer_ip="10.0.0.5")
            )
            self.assertEqual(burst_resp.status_code, 429)
            self.assertIn("Retry-After", burst_resp.headers)

        with patch.object(auth, "save_config"):
            auth.revoke_mobile_api_key()
        revoked_resp = await routes.api_mobile_status(
            _FakeRequest(headers={"Authorization": f"Bearer {raw_key}"}, peer_ip="10.0.0.9")
        )
        self.assertEqual(revoked_resp.status_code, 401)

    async def test_spts_live_15s_ttl_cache_and_force_bypass(self) -> None:
        calls = 0

        def fake_snapshot() -> dict:
            nonlocal calls
            calls += 1
            return {"online": True, "rank": "Hero", "tp": str(calls * 100)}

        with patch.object(routes, "get_live_spts_snapshot", side_effect=fake_snapshot), patch.object(
            routes, "get_resilience_status", return_value={"config": {"ram_valve_enabled": True}}
        ):
            r1 = await routes.api_spts_live(_FakeRequest())
            d1 = json.loads(r1.body.decode("utf-8"))
            self.assertEqual(r1.status_code, 200)
            self.assertFalse(d1["cached"])
            self.assertEqual(calls, 1)

            r2 = await routes.api_spts_live(_FakeRequest())
            d2 = json.loads(r2.body.decode("utf-8"))
            self.assertTrue(d2["cached"])
            self.assertEqual(d2["tp"], "100")
            self.assertEqual(calls, 1)

            r3 = await routes.api_spts_live(_FakeRequest(query_params={"force": "1"}))
            d3 = json.loads(r3.body.decode("utf-8"))
            self.assertFalse(d3["cached"])
            self.assertEqual(d3["tp"], "200")
            self.assertEqual(calls, 2)

    async def test_mobile_audit_sync_returns_summary_line(self) -> None:
        config.CONFIG["auth"]["enabled"] = False
        with patch.object(auth, "save_config"):
            raw_key = auth.rotate_mobile_api_key()
        config.CONFIG["mobile_api"]["rate_limit_per_min"] = 12
        fake_audit = {
            "ok": True,
            "summary_line": "ST:25/25 | V:29/29 | P:5/5 | Err:0",
            "detail": "fallback detail",
        }
        with patch.object(routes, "run_spts_audit_and_sync", return_value=fake_audit):
            resp = await routes.api_mobile_action(
                _FakeRequest(headers={"Authorization": f"Bearer {raw_key}"}, peer_ip="10.0.0.8"),
                "audit_sync",
            )
        self.assertEqual(resp.status_code, 200)
        body = json.loads(resp.body.decode("utf-8"))
        self.assertTrue(body["ok"])
        self.assertEqual(body["summary"], "ST:25/25 | V:29/29 | P:5/5 | Err:0")


if __name__ == "__main__":
    unittest.main()
