import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

DASHBOARD_DIR = Path(__file__).resolve().parents[1]
if str(DASHBOARD_DIR) not in sys.path:
    sys.path.insert(0, str(DASHBOARD_DIR))

from backend.services import mumu_monitor as mm
from backend.services import roblox_watchdog as rw


# --- Watchdog Probe & State Tests ---
class TestRobloxWatchdogProbes(unittest.TestCase):
    def setUp(self) -> None:
        rw.clear_watchdog_state()

    def tearDown(self) -> None:
        rw.clear_watchdog_state()

    def test_parse_ocr_disconnect_text_variants(self) -> None:
        hit_279, code_279, _ = rw.parse_ocr_disconnect_text(
            "Connection Failed\nFailed to connect to the Game. (Error Code: 279)\nRetry  Cancel"
        )
        self.assertTrue(hit_279)
        self.assertEqual(code_279, 279)

        hit_277, code_277, _ = rw.parse_ocr_disconnect_text(
            "Disconnected\nPlease check your internet connection. (Error Code: 277)\nReconnect  Leave"
        )
        self.assertTrue(hit_277)
        self.assertEqual(code_277, 277)

        hit_267, code_267, _ = rw.parse_ocr_disconnect_text(
            "You were kicked from this experience (Error Code: 267)"
        )
        self.assertTrue(hit_267)
        self.assertEqual(code_267, 267)

        hit_273, code_273, _ = rw.parse_ocr_disconnect_text(
            "Same account launched experience from different device (Error Code: 273)"
        )
        self.assertTrue(hit_273)
        self.assertEqual(code_273, 273)

        hit_301, code_301, _ = rw.parse_ocr_disconnect_text(
            "Disconnected (Error Code: 301)\nReconnect"
        )
        self.assertTrue(hit_301)
        self.assertEqual(code_301, 301)

        hit_clean, code_clean, excerpt_clean = rw.parse_ocr_disconnect_text(
            "Level 42  Coins: 12,450  Inventory  Shop  Settings"
        )
        self.assertFalse(hit_clean)
        self.assertIsNone(code_clean)
        self.assertEqual(excerpt_clean, "")

    def test_probe_roblox_logcat_error_matches_and_ignores_benign(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"

        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(
                returncode=0,
                stdout="I/Roblox: Connection failed (Error Code: 279)\n",
            ),
        ):
            hit, code, detail = rw.probe_roblox_logcat_error(adb, serial)
            self.assertTrue(hit)
            self.assertEqual(code, 279)
            self.assertIn("279", detail)

        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(
                returncode=0,
                stdout="I/Roblox: ID_CONNECTION_LOST from server\n",
            ),
        ):
            hit_lost, code_lost, _ = rw.probe_roblox_logcat_error(adb, serial)
            self.assertTrue(hit_lost)
            self.assertIsNone(code_lost)

        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(
                returncode=0,
                stdout="I/Roblox: Frame rendered in 16.2ms\nD/Audio: Stream ok\n",
            ),
        ):
            hit_ok, code_ok, _ = rw.probe_roblox_logcat_error(adb, serial)
            self.assertFalse(hit_ok)
            self.assertIsNone(code_ok)

    def test_probe_roblox_logcat_error_filters_http_curl_noise_and_detects_real_disconnects(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"

        curl_noise = (
            "[DFLog::HttpTraceError] CURLOPT_ERRORBUFFER: Failed to connect to 10.0.2.2 port 7700 after 0 ms: Error\n"
            "[DFLog::HttpError] curl error 7\n"
            "I/Roblox: HttpService: Request failed\n"
        )
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=curl_noise),
        ):
            hit, code, detail = rw.probe_roblox_logcat_error(adb, serial)
            self.assertFalse(hit)
            self.assertIsNone(code)
            self.assertEqual(detail, "")

        genuine_samples = [
            ("I/Roblox: ID_CONNECTION_LOST", None),
            ("I/Roblox: ErrorPrompt shown to user", None),
            ("I/Roblox: Disconnect Error Code: 279", 279),
            ("I/Roblox: Error Code: 301", 301),
            ("I/Roblox: Failed to connect to the experience", None),
        ]
        for sample_line, expected_code in genuine_samples:
            with patch.object(
                rw.subprocess,
                "run",
                return_value=MagicMock(returncode=0, stdout=sample_line + "\n"),
            ):
                hit, code, detail = rw.probe_roblox_logcat_error(adb, serial)
                self.assertTrue(hit, msg=f"Expected hit for: {sample_line}")
                self.assertEqual(code, expected_code)
                self.assertTrue(detail.startswith("logcat:"))

    def test_evaluate_presence_signal_duplicate_and_staleness_guards(self) -> None:
        usernames_dup = {"1": "1_Marple", "2": "1_Marple"}
        live = {
            "1": {"presence_status": "InGame", "presence_type": 2, "place_id": 123, "last_updated": 100.0},
            "2": {"presence_status": "Online", "presence_type": 1, "place_id": None, "last_updated": 100.0},
        }
        sig1, reason1 = rw.evaluate_presence_signal(1, usernames_dup, live, now=110.0)
        self.assertEqual(sig1, "unavailable")
        self.assertEqual(reason1, "duplicate_username")

        usernames_unique = {"1": "1_Marple", "2": "2_Marple"}
        sig_stale, reason_stale = rw.evaluate_presence_signal(1, usernames_unique, live, now=200.0)
        self.assertEqual(sig_stale, "unavailable")
        self.assertEqual(reason_stale, "stale_presence")

        sig_in, _ = rw.evaluate_presence_signal(1, usernames_unique, live, now=120.0)
        self.assertEqual(sig_in, "in_game")

        sig_out, detail_out = rw.evaluate_presence_signal(2, usernames_unique, live, now=120.0)
        self.assertEqual(sig_out, "not_in_game")
        self.assertEqual(detail_out, "Online")

    def test_probe_device_net_bytes_skips_loopback(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        sample_proc_net = (
            "Inter-|   Receive                                                |  Transmit\n"
            " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets\n"
            "    lo:   10000      10    0    0    0     0          0         0    10000      10\n"
            "  eth0:  500000     500    0    0    0     0          0         0   250000     300\n"
        )
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=sample_proc_net),
        ):
            total = rw.probe_device_net_bytes(adb, serial, "4321 4322")
        self.assertEqual(total, 750000)

    def test_probe_roblox_focus_and_display_multi_display_roblox_focused(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        dumpsys_out = (
            "WINDOW MANAGER DISPLAY CONTENTS (dumpsys window displays)\n"
            "  Display: mDisplayId=0 init=1280x720 240dpi baseSent=true\n"
            "    mCurrentFocus=null\n"
            "    mFocusedApp=ActivityRecord{1234 u0 app.lawnchair/.LawnchairLauncher t1}\n"
            "  Display: mDisplayId=14 init=1280x720 240dpi baseSent=true\n"
            "    mCurrentFocus=Window{5678 u0 com.roblox.client/com.roblox.client.ActivityNativeMain}\n"
            "    mFocusedApp=ActivityRecord{9abc u0 com.roblox.client/.ActivityNativeMain t42}\n"
        )
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=dumpsys_out),
        ):
            focused, display_id = rw.probe_roblox_focus_and_display(adb, serial)
            self.assertTrue(focused)
            self.assertEqual(display_id, 14)
            self.assertTrue(rw.probe_roblox_focused(adb, serial))

    def test_probe_roblox_focus_and_display_only_lawnchair_focused(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        dumpsys_out = (
            "WINDOW MANAGER DISPLAY CONTENTS (dumpsys window displays)\n"
            "  Display: mDisplayId=0 init=1280x720 240dpi baseSent=true\n"
            "    mCurrentFocus=Window{1111 u0 app.lawnchair/app.lawnchair.LawnchairLauncher}\n"
            "    mFocusedApp=ActivityRecord{1234 u0 app.lawnchair/.LawnchairLauncher t1}\n"
        )
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=dumpsys_out),
        ):
            focused, display_id = rw.probe_roblox_focus_and_display(adb, serial)
            self.assertFalse(focused)
            self.assertIsNone(display_id)
            self.assertFalse(rw.probe_roblox_focused(adb, serial))

    def test_resolve_surfaceflinger_display_id_and_screencap_targeting(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        sf_out = (
            "Display 4619827581455741440 (HWC display 0): port=0 pnpId=EMU displayName=\"\"\n"
            "Display 4619827581455741454 (HWC display 14): port=14 pnpId=EMU displayName=\"\"\n"
        )
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=sf_out),
        ):
            sf_id = rw.resolve_surfaceflinger_display_id(adb, serial, 14)
        self.assertEqual(sf_id, "4619827581455741454")

        cmds: list[list[str]] = []

        def fake_run(cmd, *args, **kwargs):
            cmds.append(cmd)
            if "SurfaceFlinger" in cmd:
                return MagicMock(returncode=0, stdout=sf_out)
            if "screencap" in cmd:
                return MagicMock(returncode=0, stdout=b"\x89PNG" + b"0" * 128)
            return MagicMock(returncode=0, stdout="Connection Failed (Error Code: 279)")

        with patch.object(rw.subprocess, "run", side_effect=fake_run):
            hit, code, _ = rw.probe_screen_ocr_error(adb, serial, display_id=14)
        self.assertTrue(hit)
        self.assertEqual(code, 279)
        screencap_cmds = [c for c in cmds if "screencap" in c]
        self.assertEqual(len(screencap_cmds), 1)
        self.assertIn("-d", screencap_cmds[0])
        self.assertIn("4619827581455741454", screencap_cmds[0])

    def test_probe_roblox_logcat_error_passes_pid_flag(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        with patch.object(
            rw.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout="I/Roblox: ok\n"),
        ) as mock_run:
            hit, code, _ = rw.probe_roblox_logcat_error(adb, serial, pid="4321 4322")
        self.assertFalse(hit)
        self.assertIsNone(code)
        called_cmd = mock_run.call_args.args[0]
        self.assertIn("--pid=4321", called_cmd)


# --- Watchdog Integration & Escalation Tests ---
class TestWatchdogEvaluationAndRecovery(unittest.TestCase):
    def setUp(self) -> None:
        rw.clear_watchdog_state()
        mm._mumu_consecutive_idle.clear()
        mm._bot_heartbeats.clear()
        mm._instance_live_presence.clear()
        self._orig_cfg = {
            "auto_reconnect": mm.CONFIG["mumu"].get("auto_reconnect", True),
            "instance_auto_rejoin": dict(mm.CONFIG["mumu"].get("instance_auto_rejoin", {})),
            "instance_places": dict(mm.CONFIG["mumu"].get("instance_places", {})),
            "instance_usernames": dict(mm.CONFIG["mumu"].get("instance_usernames", {})),
            "instance_server_modes": dict(mm.CONFIG["mumu"].get("instance_server_modes", {})),
        }
        mm.CONFIG["mumu"]["auto_reconnect"] = True
        mm.CONFIG["mumu"]["instance_auto_rejoin"] = {}
        mm.CONFIG["mumu"]["instance_places"] = {"1": 2753915549}
        mm.CONFIG["mumu"]["instance_usernames"] = {}
        mm.CONFIG["mumu"]["instance_server_modes"] = {}

    def tearDown(self) -> None:
        rw.clear_watchdog_state()
        mm._mumu_consecutive_idle.clear()
        mm._bot_heartbeats.clear()
        mm._instance_live_presence.clear()
        mm.CONFIG["mumu"]["auto_reconnect"] = self._orig_cfg["auto_reconnect"]
        mm.CONFIG["mumu"]["instance_auto_rejoin"] = self._orig_cfg["instance_auto_rejoin"]
        mm.CONFIG["mumu"]["instance_places"] = self._orig_cfg["instance_places"]
        mm.CONFIG["mumu"]["instance_usernames"] = self._orig_cfg["instance_usernames"]
        mm.CONFIG["mumu"]["instance_server_modes"] = self._orig_cfg["instance_server_modes"]

    def test_recover_roblox_instance_uses_force_stop_and_deeplink_unconditionally(self) -> None:
        serial = "127.0.0.1:16384"
        adb = Path("adb.exe")
        cmds: list[list[str]] = []

        def fake_run(cmd, *args, **kwargs):
            cmds.append(cmd)
            return MagicMock(returncode=0, stdout="")

        with patch.object(mm, "find_mumu_adb", return_value=adb), patch.object(
            mm, "read_adb_json_file", return_value=None
        ), patch.object(
            mm.subprocess, "run", side_effect=fake_run
        ), patch.object(mm.time, "sleep"), patch.object(mm, "add_event"), patch.object(
            mm, "increment_watchdog_recovery"
        ), patch.object(mm.notifier, "notify_sync") as mock_notify:
            ok = mm.recover_roblox_instance(
                serial,
                place_id=2753915549,
                instance_idx=1,
                reason="disconnect_modal",
                error_code=279,
                now=1000.0,
            )

        self.assertTrue(ok)
        self.assertEqual(len(cmds), 2)
        self.assertEqual(cmds[0][-3:], ["am", "force-stop", "com.roblox.client"])
        self.assertEqual(
            cmds[1][-6:],
            ["am", "start", "-a", "android.intent.action.VIEW", "-d", "roblox://placeId=2753915549"],
        )
        for cmd in cmds:
            self.assertNotIn("tap", cmd)
            self.assertNotIn("dumpsys", cmd)
        mock_notify.assert_called_once()
        st = rw.get_watchdog_state(serial)
        self.assertEqual(st.state, "grace_period")
        self.assertEqual(st.grace_until, 1090.0)
        self.assertEqual(st.consecutive_failures, 1)

    def test_grace_period_skips_recovery_while_loading(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        rw.mark_recovery_result(
            serial,
            success=True,
            reason="disconnect_modal",
            error_code=279,
            grace_seconds=90.0,
            now=1000.0,
        )
        with patch.object(mm, "recover_roblox_instance") as mock_rec:
            status = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1045.0)
        self.assertEqual(status, "grace_period")
        mock_rec.assert_not_called()

    def test_periodic_ocr_triggers_every_4_ticks_when_presence_unavailable(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        mm.CONFIG["mumu"]["ocr_safety_interval_ticks"] = 4

        with patch.object(mm, "probe_roblox_pid", return_value="1234"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(mm, "probe_roblox_logcat_error", return_value=(False, None, "")), patch.object(
            mm, "probe_device_net_bytes", return_value=None
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ) as mock_ocr:
            for tick in range(4):
                res = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1000.0 + tick * 20)
                self.assertEqual(res, "ok")
            self.assertEqual(mock_ocr.call_count, 0)

            with patch.object(mm, "recover_roblox_instance", return_value=True) as mock_rec:
                mock_ocr.return_value = (True, 279, "Connection Failed (Error Code: 279)")
                res_5 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1080.0)
                self.assertEqual(res_5, "recovered_modal")
                self.assertEqual(mock_ocr.call_count, 1)
                mock_rec.assert_called_once()
                self.assertEqual(mock_rec.call_args.kwargs.get("error_code"), 279)

    def test_three_consecutive_failures_trigger_backoff_and_discord_warning(self) -> None:
        serial = "127.0.0.1:16384"
        adb = Path("adb.exe")

        with patch.object(mm, "find_mumu_adb", return_value=adb), patch.object(
            mm, "read_adb_json_file", return_value=None
        ), patch.object(
            mm.subprocess, "run", return_value=MagicMock(returncode=0, stdout="")
        ), patch.object(mm.time, "sleep"), patch.object(mm, "add_event"), patch.object(
            mm, "increment_watchdog_recovery"
        ), patch.object(mm.notifier, "notify_sync") as mock_notify:
            mm.recover_roblox_instance(serial, place_id=2753915549, instance_idx=1, reason="modal", error_code=279, now=1000.0)
            mm.recover_roblox_instance(serial, place_id=2753915549, instance_idx=1, reason="modal", error_code=279, now=1100.0)
            mm.recover_roblox_instance(serial, place_id=2753915549, instance_idx=1, reason="modal", error_code=279, now=1200.0)

        st = rw.get_watchdog_state(serial)
        self.assertEqual(st.state, "cooldown_alert")
        self.assertEqual(st.consecutive_failures, 3)
        self.assertEqual(st.grace_until, 1380.0)
        dedupe_keys = [call.args[0].dedupe_key for call in mock_notify.call_args_list]
        self.assertIn("watchdog_repeated_fail:1", dedupe_keys)

    def test_in_game_presence_guards_logcat_only_recovery(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"
        mm.CONFIG["mumu"]["instance_usernames"] = {"1": "1_Marple"}
        mm._instance_live_presence["1"] = {
            "presence_status": "InGame",
            "presence_type": 2,
            "place_id": 2753915549,
            "last_updated": 995.0,
        }

        with patch.object(mm, "probe_roblox_pid", return_value="4321"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mm, "probe_roblox_logcat_error", return_value=(True, 277, "logcat:Error 277")
        ), patch.object(
            mm, "probe_device_net_bytes", return_value=100000
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ), patch.object(
            mm, "recover_roblox_instance"
        ) as mock_rec:
            res_1 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1000.0)
            res_2 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1020.0)

        self.assertEqual(res_1, "suspect")
        self.assertEqual(res_2, "suspect")
        mock_rec.assert_not_called()

    def test_uncorroborated_logcat_does_not_recover_across_multiple_ticks(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"

        with patch.object(mm, "probe_roblox_pid", return_value="4321"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mm, "probe_roblox_logcat_error", return_value=(True, None, "logcat:ErrorPrompt")
        ), patch.object(
            mm, "probe_device_net_bytes", side_effect=[100000, 150000, 200000]
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ), patch.object(
            mm, "recover_roblox_instance"
        ) as mock_rec:
            res_1 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1000.0)
            res_2 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1020.0)
            res_3 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1040.0)

        self.assertEqual(res_1, "suspect")
        self.assertEqual(res_2, "suspect")
        self.assertEqual(res_3, "suspect")
        mock_rec.assert_not_called()

    def test_logcat_recovers_when_corroborated_by_net_stall_or_not_in_game(self) -> None:
        adb = Path("adb.exe")
        serial_stall = "127.0.0.1:16384"

        with patch.object(mm, "probe_roblox_pid", return_value="4321"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mm, "probe_roblox_logcat_error", return_value=(True, 277, "logcat:Error 277")
        ), patch.object(
            mm, "probe_device_net_bytes", side_effect=[100000, 100500]
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ), patch.object(
            mm, "recover_roblox_instance", return_value=True
        ) as mock_rec_stall:
            res_1 = mm.evaluate_watchdog_device_sync(adb, serial_stall, enum_idx=1, now=1000.0)
            res_2 = mm.evaluate_watchdog_device_sync(adb, serial_stall, enum_idx=1, now=1020.0)

        self.assertEqual(res_1, "suspect")
        self.assertEqual(res_2, "recovered_modal")
        mock_rec_stall.assert_called_once()
        self.assertEqual(mock_rec_stall.call_args.kwargs.get("reason"), "logcat_error")

        serial_presence = "127.0.0.1:16416"
        mm.CONFIG["mumu"]["instance_usernames"] = {"2": "2_Marple"}
        mm._instance_live_presence["2"] = {
            "presence_status": "Online",
            "presence_type": 1,
            "place_id": None,
            "last_updated": 995.0,
        }

        with patch.object(mm, "probe_roblox_pid", return_value="5678"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mm, "probe_roblox_logcat_error", return_value=(True, 279, "logcat:Error 279")
        ), patch.object(
            mm, "probe_device_net_bytes", return_value=200000
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ), patch.object(
            mm, "recover_roblox_instance", return_value=True
        ) as mock_rec_pres:
            res_pres = mm.evaluate_watchdog_device_sync(adb, serial_presence, enum_idx=2, now=1000.0)

        self.assertEqual(res_pres, "recovered_modal")
        mock_rec_pres.assert_called_once()
        self.assertEqual(mock_rec_pres.call_args.kwargs.get("reason"), "logcat_error")

    def test_resolve_surfaceflinger_display_id_prefers_dumpsys_display_over_hwc(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        dumpsys_display_out = (
            "mViewports=[DisplayViewport{type=INTERNAL, valid=true, isActive=true, displayId=6, "
            "uniqueId='local:4619827203584079877', physicalPort=5, orientation=0}, "
            "DisplayViewport{type=INTERNAL, valid=true, isActive=true, displayId=7, "
            "uniqueId='local:4619827052952829958', physicalPort=6, orientation=0}]\n"
        )
        sf_out = (
            "Display 4619827203584079877 (HWC display 5): port=5 pnpId=EMU\n"
            "Display 4619827052952829958 (HWC display 6): port=6 pnpId=EMU\n"
        )

        def fake_run(cmd, *args, **kwargs):
            if "display" in cmd:
                return MagicMock(returncode=0, stdout=dumpsys_display_out)
            if "SurfaceFlinger" in cmd:
                return MagicMock(returncode=0, stdout=sf_out)
            return MagicMock(returncode=1, stdout="")

        with patch.object(rw.subprocess, "run", side_effect=fake_run):
            sf_id = rw.resolve_surfaceflinger_display_id(adb, serial, 6)
        self.assertEqual(sf_id, "4619827203584079877")

    def test_probe_screen_ocr_error_falls_back_on_blank_targeted_ocr(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        dumpsys_display_out = (
            "DisplayViewport{type=INTERNAL, valid=true, isActive=true, displayId=6, "
            "uniqueId='local:4619827203584079877', physicalPort=5}\n"
        )
        targeted_png = b"\x89PNG\r\n\x1a\n" + b"A" * 128
        default_png = b"\x89PNG\r\n\x1a\n" + b"B" * 128
        screencap_cmds: list[list[str]] = []

        def fake_run(cmd, *args, **kwargs):
            if "display" in cmd:
                return MagicMock(returncode=0, stdout=dumpsys_display_out)
            if "screencap" in cmd:
                screencap_cmds.append(cmd)
                if "-d" in cmd:
                    return MagicMock(returncode=0, stdout=targeted_png)
                return MagicMock(returncode=0, stdout=default_png)
            return MagicMock(returncode=1, stdout="")

        with patch.object(rw.subprocess, "run", side_effect=fake_run), patch.object(
            rw, "_run_winrt_ocr_on_png", side_effect=["   ", "Disconnected\nError Code: 277\nReconnect  Leave"]
        ) as mock_ocr:
            hit, code, excerpt = rw.probe_screen_ocr_error(adb, serial, display_id=6)

        self.assertTrue(hit)
        self.assertEqual(code, 277)
        self.assertIn("277", excerpt)
        self.assertEqual(mock_ocr.call_count, 2)
        self.assertEqual(len(screencap_cmds), 2)
        self.assertIn("-d", screencap_cmds[0])
        self.assertNotIn("-d", screencap_cmds[1])

    def test_parse_ocr_disconnect_text_guards_lone_disconnected_in_chat(self) -> None:
        hit_chat, code_chat, _ = rw.parse_ocr_disconnect_text("Player1: Disconnected\nGG everyone")
        self.assertFalse(hit_chat)
        self.assertIsNone(code_chat)

        hit_idle, code_idle, _ = rw.parse_ocr_disconnect_text(
            "Disconnected\nYou were idle for 20 minutes\nLeave"
        )
        self.assertTrue(hit_idle)
        self.assertIsNone(code_idle)

    def test_filter_canonical_watchdog_devices_dedupes_legacy_7555_alias(self) -> None:
        with patch.object(mm, "_cached_mumu_instances", [
            {"type": "Emulator", "instance_index": 2, "adb_port": 16416},
        ]):
            filtered = mm.filter_canonical_watchdog_devices(
                ["127.0.0.1:7555", "127.0.0.1:16416", "127.0.0.1:16416"]
            )
            self.assertEqual(filtered, ["127.0.0.1:16416"])

            legacy_only = mm.filter_canonical_watchdog_devices(["127.0.0.1:7555"])
            self.assertEqual(legacy_only, ["127.0.0.1:7555"])

    def test_evaluate_presence_signal_respects_active_slots_for_duplicates(self) -> None:
        usernames = {"1": "1_Marple", "2": "1_Marple"}
        live = {
            "2": {
                "presence_status": "InGame",
                "presence_type": 2,
                "place_id": 2202352383,
                "last_updated": 995.0,
            }
        }
        sig_all, reason_all = rw.evaluate_presence_signal(2, usernames, live, now=1000.0)
        self.assertEqual(sig_all, "unavailable")
        self.assertEqual(reason_all, "duplicate_username")

        sig_active, reason_active = rw.evaluate_presence_signal(
            2, usernames, live, now=1000.0, active_slots={2}
        )
        self.assertEqual(sig_active, "in_game")
        self.assertEqual(reason_active, "InGame:2202352383")

    def test_stale_heartbeat_expires_without_triggering_recovery(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        mm._bot_heartbeats[serial] = {"last_seen": 900.0, "status": "ok", "place_id": 2753915549}

        with patch.object(mm, "probe_roblox_pid", return_value="4321"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(mm, "probe_roblox_logcat_error", return_value=(False, None, "")), patch.object(
            mm, "probe_device_net_bytes", return_value=100000
        ), patch.object(
            mm, "probe_screen_ocr_error", return_value=(False, None, "")
        ), patch.object(
            mm, "recover_roblox_instance"
        ) as mock_rec:
            result = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=2, now=1000.0)

        self.assertEqual(result, "ok")
        self.assertNotIn(serial, mm._bot_heartbeats)
        mock_rec.assert_not_called()

    def test_grace_period_takes_precedence_over_bot_heartbeat(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        mm._bot_heartbeats[serial] = {"last_seen": 900.0, "status": "ok", "place_id": 2753915549}
        rw.mark_recovery_result(
            serial,
            success=True,
            reason="disconnect_modal",
            grace_seconds=90.0,
            now=1000.0,
        )

        with patch.object(mm, "recover_roblox_instance") as mock_rec:
            status = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=2, now=1030.0)

        self.assertEqual(status, "grace_period")
        self.assertIn(serial, mm._bot_heartbeats)
        mock_rec.assert_not_called()

    def test_unfocused_pauses_rejoin_without_recovery_across_ticks(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16384"

        with patch.object(mm, "probe_roblox_pid", return_value="4321"), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(False, None)
        ), patch.object(mm, "recover_roblox_instance") as mock_rec:
            r1 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1000.0)
            r2 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1020.0)
            r3 = mm.evaluate_watchdog_device_sync(adb, serial, enum_idx=1, now=1040.0)

        self.assertEqual([r1, r2, r3], ["unfocused", "unfocused", "unfocused"])
        st = rw.get_watchdog_state(serial)
        self.assertEqual(st.state, "unfocused")
        self.assertEqual(st.consecutive_unfocused, 3)
        self.assertIn("rejoin paused", st.reason)
        mock_rec.assert_not_called()

    def test_pick_roblox_server_job_id_modes_and_fallback(self) -> None:
        import json as _json
        import urllib.error as _urlerr

        class _FakeResp:
            def __init__(self, body: dict) -> None:
                self._raw = _json.dumps(body).encode("utf-8")

            def read(self) -> bytes:
                return self._raw

            def __enter__(self) -> "_FakeResp":
                return self

            def __exit__(self, *args: object) -> bool:
                return False

        servers = {
            "data": [
                {"id": "aaaaaaaa-1111-2222-3333-444444444444", "playing": 19, "maxPlayers": 20, "ping": 80},
                {"id": "bbbbbbbb-1111-2222-3333-444444444444", "playing": 18, "maxPlayers": 20, "ping": 120},
                {"id": "cccccccc-1111-2222-3333-444444444444", "playing": 3, "maxPlayers": 20, "ping": 150},
                {"id": "dddddddd-1111-2222-3333-444444444444", "playing": 5, "maxPlayers": 20, "ping": 35},
                {"id": "eeeeeeee-1111-2222-3333-444444444444", "playing": 20, "maxPlayers": 20, "ping": 10},
            ]
        }

        with patch.object(rw.urllib.request, "urlopen", return_value=_FakeResp(servers)):
            low_id, low_detail = rw.pick_roblox_server_job_id(2753915549, "low_pop")
            self.assertEqual(low_id, "cccccccc-1111-2222-3333-444444444444")
            self.assertIn("low_pop:3/20", low_detail)

            high_id, high_detail = rw.pick_roblox_server_job_id(2753915549, "high_pop")
            self.assertEqual(high_id, "bbbbbbbb-1111-2222-3333-444444444444")
            self.assertIn("high_pop:18/20", high_detail)

            ping_id, ping_detail = rw.pick_roblox_server_job_id(2753915549, "low_ping")
            self.assertEqual(ping_id, "dddddddd-1111-2222-3333-444444444444")
            self.assertIn("low_ping:35ms", ping_detail)

        with patch.object(
            rw.urllib.request,
            "urlopen",
            side_effect=_urlerr.URLError("timeout"),
        ):
            err_id, err_detail = rw.pick_roblox_server_job_id(2753915549, "low_pop")
            self.assertIsNone(err_id)
            self.assertEqual(err_detail, "low_pop_fallback_normal")

        with patch.object(rw.urllib.request, "urlopen", return_value=_FakeResp({"data": []})):
            empty_id, empty_detail = rw.pick_roblox_server_job_id(2753915549, "high_pop")
            self.assertIsNone(empty_id)
            self.assertEqual(empty_detail, "high_pop_fallback_normal")

    def test_recover_roblox_instance_quotes_game_instance_id_for_android_shell(self) -> None:
        serial = "127.0.0.1:16416"
        adb = Path("adb.exe")
        mm.CONFIG["mumu"]["instance_server_modes"] = {"2": "low_pop"}
        mm._bot_heartbeats[serial] = {"last_seen": 900.0, "status": "ok", "place_id": 2753915549}
        cmds: list[list[str]] = []

        def fake_run(cmd, *args, **kwargs):
            cmds.append(cmd)
            return MagicMock(returncode=0, stdout="")

        job_id = "cccccccc-1111-2222-3333-444444444444"
        expected_link = f"roblox://experiences/start?placeId=2753915549&gameInstanceId={job_id}"

        with patch.object(mm, "find_mumu_adb", return_value=adb), patch.object(
            mm, "read_adb_json_file", return_value=None
        ), patch.object(
            mm, "pick_roblox_server_job_id", return_value=(job_id, "low_pop:3/20")
        ), patch.object(mm.subprocess, "run", side_effect=fake_run), patch.object(
            mm.time, "sleep"
        ), patch.object(mm, "add_event"), patch.object(
            mm, "increment_watchdog_recovery"
        ), patch.object(mm.notifier, "notify_sync") as mock_notify:
            ok = mm.recover_roblox_instance(
                serial,
                place_id=2753915549,
                instance_idx=2,
                reason="disconnect_modal",
                error_code=277,
                now=1000.0,
            )

        self.assertTrue(ok)
        self.assertNotIn(serial, mm._bot_heartbeats)
        self.assertEqual(
            cmds[1][-1],
            f'am start -a android.intent.action.VIEW -d "{expected_link}"',
        )
        notify_event = mock_notify.call_args.args[0]
        field_names = [f["name"] for f in notify_event.fields]
        self.assertIn("Server Mode", field_names)

    def test_set_instance_server_mode_persists_and_validates(self) -> None:
        with patch.object(mm, "save_config") as mock_save, patch.object(mm, "add_event"):
            res = mm.set_instance_server_mode(2, "high_pop")
            self.assertEqual(res["instance"], 2)
            self.assertEqual(res["mode"], "high_pop")
            self.assertEqual(mm.get_instance_server_mode(2), "high_pop")
            self.assertEqual(mm.CONFIG["mumu"]["instance_server_modes"]["2"], "high_pop")
            mock_save.assert_called_once()

            res_normal = mm.set_instance_server_mode(2, "normal")
            self.assertEqual(res_normal["mode"], "normal")
            self.assertEqual(mm.get_instance_server_mode(2), "normal")
            self.assertNotIn("2", mm.CONFIG["mumu"]["instance_server_modes"])

            with self.assertRaises(ValueError):
                mm.set_instance_server_mode(0, "low_pop")
            with self.assertRaises(ValueError):
                mm.set_instance_server_mode(1, "invalid_mode")

    def test_build_device_game_fields_does_not_falsely_report_offline_on_missing_presence(self) -> None:
        serial = f"127.0.0.1:{mm.get_adb_port_for_instance(2)}"
        mm._instance_live_presence.clear()
        rw.clear_watchdog_state(serial)

        fields_unknown = mm._build_device_game_fields(2, "1_Marple")
        self.assertEqual(fields_unknown["presence_status"], "Unknown")

        rw.update_watchdog_state(serial, state="healthy", last_checked=1000.0)
        fields_running = mm._build_device_game_fields(2, "1_Marple")
        self.assertEqual(fields_running["presence_status"], "Running")

        rw.update_watchdog_state(serial, state="unfocused", last_checked=1020.0)
        fields_bg = mm._build_device_game_fields(2, "1_Marple")
        self.assertEqual(fields_bg["presence_status"], "Background")

        rw.update_watchdog_state(serial, state="process_dead", last_checked=1040.0)
        fields_stopped = mm._build_device_game_fields(2, "1_Marple")
        self.assertEqual(fields_stopped["presence_status"], "Stopped")

    def test_select_golden_server_job_id_filters_and_ranks(self) -> None:
        now_ts = 10000.0
        live = [
            ("expired0-1111-2222-3333-444444444444", 2, 20, 40),
            ("griefed0-1111-2222-3333-444444444444", 2, 20, 40),
            ("dodged00-1111-2222-3333-444444444444", 2, 20, 40),
            ("short000-1111-2222-3333-444444444444", 2, 20, 40),
            ("hopped00-1111-2222-3333-444444444444", 2, 20, 40),
            ("gold_a00-1111-2222-3333-444444444444", 4, 20, 90),
            ("gold_b00-1111-2222-3333-444444444444", 4, 20, 50),
            ("combat00-1111-2222-3333-444444444444", 3, 20, 70),
        ]
        yield_mem = {
            "expired0-1111-2222-3333-444444444444": {"expires_at": now_ts - 10, "grief_count": 0, "dodge_count": 0, "dur_sec": 600, "mode": "train"},
            "griefed0-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 1, "dodge_count": 0, "dur_sec": 600, "mode": "train"},
            "dodged00-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 1, "dur_sec": 600, "mode": "train"},
            "short000-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 0, "dur_sec": 299, "mode": "train"},
            "hopped00-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 0, "hop_count": 2, "dur_sec": 600, "mode": "train"},
            "offline0-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 0, "dur_sec": 9999, "mode": "train"},
            "gold_a00-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 0, "dur_sec": 1200, "mode": "train"},
            "gold_b00-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 0, "dur_sec": 500, "mode": "train"},
            "combat00-1111-2222-3333-444444444444": {"expires_at": now_ts + 600, "grief_count": 0, "dodge_count": 1, "dur_sec": 450, "shards_hr": 500},
        }

        best_id, best_detail = rw.select_golden_server_job_id(yield_mem, live, now_ts=now_ts)
        self.assertEqual(best_id, "combat00-1111-2222-3333-444444444444")
        self.assertEqual(best_detail, "golden:3/20")

        train_id, train_detail = rw.select_golden_server_job_id(
            yield_mem, live, exclude_job_id="combat00-1111-2222-3333-444444444444", now_ts=now_ts
        )
        self.assertEqual(train_id, "gold_a00-1111-2222-3333-444444444444")
        self.assertEqual(train_detail, "golden:4/20")

        none_id, none_detail = rw.select_golden_server_job_id(
            {"offline0-1111-2222-3333-444444444444": yield_mem["offline0-1111-2222-3333-444444444444"]},
            live,
            now_ts=now_ts,
        )
        self.assertIsNone(none_id)
        self.assertEqual(none_detail, "")

    def test_select_golden_server_job_id_live_lua_camelcase_schema(self) -> None:
        now_ts = 20000.0
        live = [
            ("luagrief-1111-2222-3333-444444444444", 1, 20, 30),
            ("luadodge-1111-2222-3333-444444444444", 1, 20, 30),
            ("luahop20-1111-2222-3333-444444444444", 1, 20, 30),
            ("luashort-1111-2222-3333-444444444444", 1, 20, 30),
            ("luaexp00-1111-2222-3333-444444444444", 1, 20, 30),
            ("luacmb00-1111-2222-3333-444444444444", 3, 20, 65),
            ("luatrn01-1111-2222-3333-444444444444", 4, 20, 80),
            ("luatrn02-1111-2222-3333-444444444444", 4, 20, 40),
        ]
        lua_yield_mem = {
            "luagrief-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1200,
                "durationSec": 900,
                "griefCount": 1,
                "hopCount": 0,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luadodge-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1200,
                "durationSec": 900,
                "griefCount": 0,
                "hopCount": 0,
                "dodgeCount": 1,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luahop20-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1200,
                "durationSec": 900,
                "griefCount": 0,
                "hopCount": 2,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luashort-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1200,
                "durationSec": 0,
                "dur_sec": 900,
                "griefCount": 0,
                "hopCount": 0,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luaexp00-1111-2222-3333-444444444444": {
                "expiresAt": now_ts - 5,
                "durationSec": 900,
                "griefCount": 0,
                "hopCount": 0,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luacmb00-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1800,
                "durationSec": 720,
                "griefCount": 0,
                "hopCount": 1,
                "dodgeCount": 1,
                "shardsPerHr": 15000,
                "killsPerHr": 1400,
                "mode": "combat",
            },
            "luatrn01-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1800,
                "durationSec": 1800,
                "griefCount": 0,
                "grief_count": 3,
                "hopCount": 0,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
            "luatrn02-1111-2222-3333-444444444444": {
                "expiresAt": now_ts + 1800,
                "durationSec": 600,
                "griefCount": 0,
                "hopCount": 0,
                "dodgeCount": 0,
                "shardsPerHr": 0,
                "killsPerHr": 0,
                "mode": "train",
            },
        }

        cmb_id, cmb_detail = rw.select_golden_server_job_id(lua_yield_mem, live, now_ts=now_ts)
        self.assertEqual(cmb_id, "luacmb00-1111-2222-3333-444444444444")
        self.assertEqual(cmb_detail, "golden:3/20")

        trn_id, trn_detail = rw.select_golden_server_job_id(
            lua_yield_mem,
            live,
            exclude_job_id="luacmb00-1111-2222-3333-444444444444",
            now_ts=now_ts,
        )
        self.assertEqual(trn_id, "luatrn01-1111-2222-3333-444444444444")
        self.assertEqual(trn_detail, "golden:4/20")

        rejected_only = {
            k: v
            for k, v in lua_yield_mem.items()
            if k not in ("luacmb00-1111-2222-3333-444444444444", "luatrn01-1111-2222-3333-444444444444", "luatrn02-1111-2222-3333-444444444444")
        }
        rej_id, rej_detail = rw.select_golden_server_job_id(rejected_only, live, now_ts=now_ts)
        self.assertIsNone(rej_id)
        self.assertEqual(rej_detail, "")

    def test_pick_roblox_server_job_id_golden_bridge_and_zero_network_normal(self) -> None:
        import json as _json
        import time as _time

        class _FakeResp:
            def __init__(self, body: dict) -> None:
                self._raw = _json.dumps(body).encode("utf-8")

            def read(self) -> bytes:
                return self._raw

            def __enter__(self) -> "_FakeResp":
                return self

            def __exit__(self, *args: object) -> bool:
                return False

        with patch.object(rw.urllib.request, "urlopen") as mock_open:
            job_id, detail = rw.pick_roblox_server_job_id(2753915549, "normal")
            self.assertIsNone(job_id)
            self.assertEqual(detail, "normal")
            mock_open.assert_not_called()

        servers = {
            "data": [
                {"id": "lowpop00-1111-2222-3333-444444444444", "playing": 2, "maxPlayers": 20, "ping": 50},
                {"id": "golden00-1111-2222-3333-444444444444", "playing": 5, "maxPlayers": 20, "ping": 60},
            ]
        }
        ym = {
            "golden00-1111-2222-3333-444444444444": {
                "expires_at": _time.time() + 3600,
                "grief_count": 0,
                "dodge_count": 0,
                "hop_count": 0,
                "dur_sec": 900,
                "mode": "train",
            }
        }
        with patch.object(rw.urllib.request, "urlopen", return_value=_FakeResp(servers)):
            g_id, g_detail = rw.pick_roblox_server_job_id(2753915549, "normal", yield_mem=ym)
            self.assertEqual(g_id, "golden00-1111-2222-3333-444444444444")
            self.assertEqual(g_detail, "golden:5/20")

            gl_id, gl_detail = rw.pick_roblox_server_job_id(2753915549, "low_pop", yield_mem=ym)
            self.assertEqual(gl_id, "golden00-1111-2222-3333-444444444444")
            self.assertEqual(gl_detail, "golden:5/20")

            stale_ym = {
                "missing0-1111-2222-3333-444444444444": {
                    "expires_at": _time.time() + 3600,
                    "grief_count": 0,
                    "dodge_count": 0,
                    "dur_sec": 900,
                    "mode": "train",
                }
            }
            fb_id, fb_detail = rw.pick_roblox_server_job_id(2753915549, "normal", yield_mem=stale_ym)
            self.assertIsNone(fb_id)
            self.assertEqual(fb_detail, "normal")

        with patch.object(mm, "read_adb_json_file", return_value=ym), patch.object(
            mm, "pick_roblox_server_job_id", return_value=("golden00-1111-2222-3333-444444444444", "golden:5/20")
        ) as mock_pick:
            link, mode, detail = mm._resolve_launch_deeplink_for_instance(
                1, 2753915549, adb=Path("adb.exe"), serial="127.0.0.1:16384"
            )
            self.assertEqual(mode, "normal")
            self.assertEqual(detail, "golden:5/20")
            self.assertIn("gameInstanceId=golden00-1111-2222-3333-444444444444", link)
            self.assertEqual(mock_pick.call_args.kwargs.get("yield_mem"), ym)


# --- ADB Elevation Guard (WinError 740) Tests ---
class TestAdbElevationGuard(unittest.TestCase):
    def setUp(self) -> None:
        rw.clear_watchdog_state()
        mm._clear_adb_elevation_error()

    def tearDown(self) -> None:
        rw.clear_watchdog_state()
        mm._clear_adb_elevation_error()

    def test_get_mumu_adb_devices_handles_winerror_740_once_and_clears_on_success(self) -> None:
        err = OSError("The requested operation requires elevation")
        err.winerror = 740
        serial = "127.0.0.1:16384"

        with patch.object(mm, "find_mumu_adb", return_value=Path("adb.exe")), patch.object(
            mm,
            "_cached_mumu_instances",
            [{"type": "Emulator", "instance_index": 1, "adb_port": 16384}],
        ), patch.object(mm.subprocess, "run", side_effect=err), patch.object(
            mm, "add_event"
        ) as mock_event:
            self.assertEqual(mm.get_mumu_adb_devices(), [])
            self.assertEqual(mm.get_mumu_adb_devices(), [])

        self.assertIn("WinError 740", mm.get_adb_elevation_error())
        mock_event.assert_called_once()
        self.assertEqual(mock_event.call_args.args[0], "warning")
        self.assertIn("WinError 740", mock_event.call_args.args[1])

        st = rw.get_watchdog_state(serial)
        self.assertEqual(st.state, "admin_required")
        self.assertIn("WinError 740", st.reason)
        self.assertEqual(
            mm.check_mumu_health().get("adb_elevation_error"),
            mm.get_adb_elevation_error(),
        )

        ok_stdout = "List of devices attached\n127.0.0.1:16384\tdevice\n"
        with patch.object(mm, "find_mumu_adb", return_value=Path("adb.exe")), patch.object(
            mm.subprocess,
            "run",
            return_value=MagicMock(returncode=0, stdout=ok_stdout),
        ):
            devices = mm.get_mumu_adb_devices()

        self.assertEqual(devices, [serial])
        self.assertEqual(mm.get_adb_elevation_error(), "")
        self.assertEqual(mm.check_mumu_health().get("adb_elevation_error"), "")

    def test_run_cmd_records_winerror_740(self) -> None:
        err = OSError("The requested operation requires elevation")
        err.winerror = 740
        with patch.object(mm.subprocess, "run", side_effect=err), patch.object(
            mm, "add_event"
        ) as mock_event:
            res = mm._run_cmd(["adb.exe", "devices"])

        self.assertEqual(res.returncode, -1)
        self.assertIn("WinError 740", mm.get_adb_elevation_error())
        mock_event.assert_called_once()


if __name__ == "__main__":
    unittest.main()
