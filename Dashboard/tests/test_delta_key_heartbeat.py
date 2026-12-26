import asyncio
import copy
import json
import re
import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

DASHBOARD_DIR = Path(__file__).resolve().parents[1]
if str(DASHBOARD_DIR) not in sys.path:
    sys.path.insert(0, str(DASHBOARD_DIR))

from backend.core.config import DEFAULT_ALERTS_CONFIG  # noqa: E402
from backend.services import mumu_monitor as mm  # noqa: E402
from backend.services import roblox_watchdog as rw  # noqa: E402
from backend.services.discord_notifier import (  # noqa: E402
    DiscordNotifier,
    NotificationEvent,
    build_embed_payload,
    encode_webhook_multipart,
)

_EMOJI_RE = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")
_DASH_RE = re.compile(r"[\u2013\u2014]")
_FAKE_PNG = b"\x89PNG\r\n\x1a\n" + (b"\x00" * 128)


def _make_cfg(**alert_overrides) -> dict:
    alerts = copy.deepcopy(DEFAULT_ALERTS_CONFIG)
    alerts["discord_webhook_url"] = "https://discord.com/api/webhooks/111222/fake_token_9999"
    alerts.update(alert_overrides)
    return {"alerts": alerts}


# --- Watchdog ADB Helper Tests ---
class TestDeltaKeyAdbHelpers(unittest.TestCase):
    def setUp(self) -> None:
        rw.clear_watchdog_state()

    def tearDown(self) -> None:
        rw.clear_watchdog_state()

    def test_probe_adb_file_stat_valid_and_invalid(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"

        ok_res = MagicMock(returncode=0, stdout="1798309980 10445\n")
        mtime, size = rw.probe_adb_file_stat(
            adb, serial, rw.SPTS_DIAG_REMOTE_PATH, runner=lambda *a, **kw: ok_res
        )
        self.assertEqual((mtime, size), (1798309980, 10445))

        missing_res = MagicMock(returncode=1, stdout="")
        self.assertEqual(
            rw.probe_adb_file_stat(
                adb, serial, rw.SPTS_DIAG_REMOTE_PATH, runner=lambda *a, **kw: missing_res
            ),
            (None, None),
        )

        bad_res = MagicMock(returncode=0, stdout="stat: No such file or directory\n")
        self.assertEqual(
            rw.probe_adb_file_stat(
                adb, serial, rw.SPTS_DIAG_REMOTE_PATH, runner=lambda *a, **kw: bad_res
            ),
            (None, None),
        )

        zero_res = MagicMock(returncode=0, stdout="0 12\n")
        self.assertEqual(
            rw.probe_adb_file_stat(
                adb, serial, rw.SPTS_DIAG_REMOTE_PATH, runner=lambda *a, **kw: zero_res
            ),
            (None, None),
        )

    def test_sync_delta_key_state_to_device_contract(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        captured_json: dict = {}
        commands: list[list[str]] = []

        def fake_runner(cmd, **_kw):
            commands.append(list(cmd))
            if "push" in cmd:
                tmp_file = Path(cmd[cmd.index("push") + 1])
                captured_json.update(json.loads(tmp_file.read_text(encoding="utf-8")))
            return MagicMock(returncode=0, stdout="ok")

        ok, payload = rw.sync_delta_key_state_to_device(
            adb,
            serial,
            renewed_at=1798300000,
            duration_sec=86400,
            source="adb_license_mtime",
            now=1798301234.9,
            runner=fake_runner,
        )
        self.assertTrue(ok)
        self.assertEqual(len(commands), 2)
        self.assertIn("mkdir -p", " ".join(commands[0]))
        self.assertEqual(commands[1][-1], rw.DELTA_KEY_STATE_REMOTE_PATH)

        expected = {
            "version": 1,
            "renewedAt": 1798300000,
            "expiresAt": 1798386400,
            "durationSec": 86400,
            "source": "adb_license_mtime",
            "updatedAt": 1798301234,
        }
        self.assertEqual(payload, expected)
        self.assertEqual(captured_json, expected)

    def test_watchdog_status_for_slot_nested_defaults_and_values(self) -> None:
        empty = rw.get_watchdog_status_for_slot(1, "127.0.0.1:16416")
        self.assertEqual(empty["delta_key"]["state"], "untracked")
        self.assertIsNone(empty["delta_key"]["remaining_s"])
        self.assertFalse(empty["delta_key"]["locked"])
        self.assertIsNone(empty["script_heartbeat"]["age_s"])
        self.assertFalse(empty["script_heartbeat"]["stale"])

        rw.update_watchdog_state(
            "127.0.0.1:16416",
            delta_key_state="locked",
            delta_key_remaining_s=1320,
            delta_key_renewed_at=1000,
            delta_key_expires_at=87400,
            delta_key_locked=True,
            delta_key_source="adb_license_mtime",
            script_diag_age_s=24,
            script_diag_stale=False,
            script_diag_last_mtime=86056,
        )
        populated = rw.get_watchdog_status_for_slot(1, "127.0.0.1:16416")
        self.assertEqual(populated["delta_key"]["state"], "locked")
        self.assertEqual(populated["delta_key"]["remaining_s"], 1320)
        self.assertTrue(populated["delta_key"]["locked"])
        self.assertEqual(populated["script_heartbeat"]["age_s"], 24)
        self.assertFalse(populated["script_heartbeat"]["stale"])

    def test_capture_device_screenshot_png_validates_magic(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        with patch.object(rw, "resolve_surfaceflinger_display_id", return_value="14"), patch.object(
            rw, "_capture_screencap_png", return_value=_FAKE_PNG
        ):
            out = rw.capture_device_screenshot_png(adb, serial, display_id=1)
            self.assertEqual(out, _FAKE_PNG)

        with patch.object(rw, "resolve_surfaceflinger_display_id", return_value=None), patch.object(
            rw, "_capture_screencap_png", return_value=b"NOT_A_PNG" + (b"\x00" * 128)
        ):
            self.assertIsNone(rw.capture_device_screenshot_png(adb, serial, display_id=1))


# --- Delta Key Sync & Heartbeat Guard Tests ---
class TestDeltaKeyAndHeartbeatLoop(unittest.TestCase):
    def setUp(self) -> None:
        rw.clear_watchdog_state()

    def tearDown(self) -> None:
        rw.clear_watchdog_state()

    def test_license_mtime_advances_pushes_new_json(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        now = 100000.0
        lic_mtime = 99500

        def fake_stat(_adb, _serial, remote_path):
            if remote_path == rw.DELTA_LICENSE_PATHS[0]:
                return (lic_mtime, 1156)
            if remote_path == rw.SPTS_DIAG_REMOTE_PATH:
                return (int(now) - 12, 10240)
            return (None, None)

        pushed_calls: list[tuple[int, int, str]] = []

        def fake_sync(_adb, _serial, renewed_at, duration_sec=86400, source="adb_license_mtime", now=None):
            pushed_calls.append((renewed_at, duration_sec, source))
            return True, {
                "version": 1,
                "renewedAt": renewed_at,
                "expiresAt": renewed_at + duration_sec,
                "durationSec": duration_sec,
                "source": source,
                "updatedAt": int(now or 0),
            }

        with patch.object(mm, "probe_adb_file_stat", side_effect=fake_stat), patch.object(
            mm, "read_adb_json_file", return_value={"version": 1, "renewedAt": 90000, "expiresAt": 176400, "source": "manual_reset"}
        ), patch.object(mm, "sync_delta_key_state_to_device", side_effect=fake_sync), patch.object(
            mm.notifier, "notify_sync", return_value=True
        ), patch.object(mm, "add_event"):
            res = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=now)

        self.assertFalse(res["skipped"])
        self.assertEqual(len(pushed_calls), 1)
        self.assertEqual(pushed_calls[0][0], lic_mtime)
        self.assertEqual(res["delta_key_state"], "armed")
        self.assertEqual(res["delta_key_source"], "adb_license_mtime")
        self.assertEqual(res["script_diag_age_s"], 12)
        self.assertFalse(res["script_diag_stale"])

    def test_newer_manual_reset_on_device_is_preserved(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        now = 100000.0
        lic_mtime = 90000
        manual_state = {
            "version": 1,
            "renewedAt": 99000,
            "expiresAt": 99000 + 86400,
            "durationSec": 86400,
            "source": "manual_reset",
            "updatedAt": 99000,
        }

        def fake_stat(_adb, _serial, remote_path):
            if remote_path == rw.DELTA_LICENSE_PATHS[0]:
                return (lic_mtime, 1156)
            return (None, None)

        with patch.object(mm, "probe_adb_file_stat", side_effect=fake_stat), patch.object(
            mm, "read_adb_json_file", return_value=manual_state
        ), patch.object(mm, "sync_delta_key_state_to_device") as mock_sync, patch.object(
            mm.notifier, "notify_sync", return_value=True
        ), patch.object(mm, "add_event"):
            res = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=now)

        mock_sync.assert_not_called()
        self.assertEqual(res["delta_key_renewed_at"], 99000)
        self.assertEqual(res["delta_key_expires_at"], 99000 + 86400)
        self.assertEqual(res["delta_key_source"], "manual_reset")

    def test_delta_key_warning_and_expired_alerts_deduped(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        expires_at = 200000
        device_state = {
            "version": 1,
            "renewedAt": expires_at - 86400,
            "expiresAt": expires_at,
            "durationSec": 86400,
            "source": "manual_reset",
        }
        dispatched: list[NotificationEvent] = []

        def fake_stat(_adb, _serial, remote_path):
            if remote_path == rw.DELTA_LICENSE_PATHS[0]:
                return (expires_at - 86400, 1156)
            return (None, None)

        with patch.object(mm, "probe_adb_file_stat", side_effect=fake_stat), patch.object(
            mm, "read_adb_json_file", return_value=device_state
        ), patch.object(mm.notifier, "notify_sync", side_effect=lambda ev: dispatched.append(ev) or True), patch.object(
            mm, "add_event"
        ):
            r1 = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=expires_at - 2400)
            self.assertEqual(r1["delta_key_state"], "warning")
            self.assertEqual(len(dispatched), 1)
            self.assertEqual(dispatched[0].event_type, "delta_key_alert")
            self.assertEqual(dispatched[0].severity, "warning")

            r_skip = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=expires_at - 2380)
            self.assertTrue(r_skip["skipped"])

            r2 = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=expires_at - 1500)
            self.assertEqual(r2["delta_key_state"], "locked")
            self.assertTrue(r2["delta_key_locked"])
            self.assertEqual(len(dispatched), 1)

            r3 = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=expires_at + 10)
            self.assertEqual(r3["delta_key_state"], "expired")
            self.assertEqual(len(dispatched), 2)
            self.assertEqual(dispatched[1].severity, "critical")

            r4 = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=expires_at + 120)
            self.assertEqual(r4["delta_key_state"], "expired")
            self.assertEqual(len(dispatched), 2)

    def test_script_dead_screenshot_alert_cooldown_and_recovery(self) -> None:
        adb = Path("adb.exe")
        serial = "127.0.0.1:16416"
        dispatched: list[NotificationEvent] = []
        t0 = 500000.0
        diag_mtime = int(t0) - 240

        def make_stat(cur_diag_mtime: int):
            def _stat(_adb, _serial, remote_path):
                if remote_path == rw.SPTS_DIAG_REMOTE_PATH:
                    return (cur_diag_mtime, 10240)
                return (None, None)
            return _stat

        with patch.object(mm, "probe_adb_file_stat", side_effect=make_stat(diag_mtime)), patch.object(
            mm, "probe_roblox_pid", return_value="1234"
        ), patch.object(
            mm, "probe_roblox_focus_and_display", return_value=(True, 14)
        ), patch.object(
            mm, "capture_device_screenshot_png", return_value=_FAKE_PNG
        ) as mock_cap, patch.object(
            mm.notifier, "notify_sync", side_effect=lambda ev: dispatched.append(ev) or True
        ), patch.object(mm, "add_event"):
            r1 = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=t0)
            self.assertTrue(r1["script_diag_stale"])
            self.assertEqual(mock_cap.call_count, 1)
            self.assertEqual(len(dispatched), 1)
            ev = dispatched[0]
            self.assertEqual(ev.event_type, "script_dead")
            self.assertEqual(ev.severity, "critical")
            self.assertEqual(ev.attachment_png, _FAKE_PNG)
            self.assertTrue(ev.attachment_filename.endswith(".png"))

            mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=t0 + 300)
            self.assertEqual(len(dispatched), 1)
            self.assertEqual(mock_cap.call_count, 1)

            mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=t0 + 960)
            self.assertEqual(len(dispatched), 2)
            self.assertEqual(mock_cap.call_count, 2)

        fresh_time = t0 + 1050
        with patch.object(mm, "probe_adb_file_stat", side_effect=make_stat(int(fresh_time) - 10)), patch.object(
            mm.notifier, "notify_sync", side_effect=lambda ev: dispatched.append(ev) or True
        ), patch.object(mm, "add_event"):
            r_rec = mm.probe_delta_key_and_script_heartbeat_sync(adb, serial, 1, now=fresh_time)
            self.assertFalse(r_rec["script_diag_stale"])
            self.assertEqual(len(dispatched), 3)
            self.assertEqual(dispatched[2].event_type, "script_dead")
            self.assertEqual(dispatched[2].severity, "recovery")


# --- Discord Multipart Attachment Tests ---
class TestDiscordMultipartDelivery(unittest.IsolatedAsyncioTestCase):
    async def test_encode_webhook_multipart_contains_json_and_png(self) -> None:
        ev = NotificationEvent(
            event_type="script_dead",
            severity="critical",
            title="Roblox Script Heartbeat Dead",
            description="spts_diag.json has not updated for 240s.",
            dedupe_key="script_dead:1",
            fields=[{"name": "Diag Age", "value": "240s", "inline": True}],
            attachment_png=_FAKE_PNG,
            attachment_filename="mumu_slot1_script_dead.png",
        )
        payload = build_embed_payload(ev)
        embed = payload["embeds"][0]
        self.assertEqual(embed["image"]["url"], "attachment://mumu_slot1_script_dead.png")
        self.assertEqual(payload["attachments"], [{"id": 0, "filename": "mumu_slot1_script_dead.png"}])
        self.assertIsNone(_EMOJI_RE.search(embed["title"]))
        self.assertIsNone(_EMOJI_RE.search(embed["description"]))
        self.assertIsNone(_DASH_RE.search(embed["title"]))
        self.assertIsNone(_DASH_RE.search(embed["description"]))

        body, content_type = encode_webhook_multipart(payload, _FAKE_PNG, "mumu_slot1_script_dead.png")
        self.assertTrue(content_type.startswith("multipart/form-data; boundary="))
        self.assertIn(b'name="payload_json"', body)
        self.assertIn(b'name="files[0]"; filename="mumu_slot1_script_dead.png"', body)
        self.assertIn(b"Content-Type: image/png", body)
        self.assertIn(_FAKE_PNG, body)

    async def test_deliver_with_retry_routes_png_to_multipart_sender(self) -> None:
        multipart_calls: list[tuple[str, dict, bytes, str]] = []
        json_calls: list[tuple[str, dict]] = []

        def fake_json_sender(url: str, payload: dict):
            json_calls.append((url, payload))
            return 204, {}, ""

        def fake_mp_sender(url: str, payload: dict, file_bytes: bytes, filename: str):
            multipart_calls.append((url, payload, file_bytes, filename))
            return 200, {}, '{"id": "123"}'

        notifier = DiscordNotifier(
            config_provider=lambda: _make_cfg(),
            http_sender=fake_json_sender,
            event_logger=lambda *_args: None,
            broadcaster=None,
            multipart_sender=fake_mp_sender,
        )
        notifier.start(asyncio.get_running_loop())
        try:
            ev_png = NotificationEvent(
                event_type="script_dead",
                severity="critical",
                title="Roblox Script Heartbeat Dead",
                description="Test attachment delivery",
                dedupe_key="script_dead:1",
                attachment_png=_FAKE_PNG,
                attachment_filename="shot.png",
            )
            ev_text = NotificationEvent(
                event_type="delta_key_alert",
                severity="warning",
                title="Delta Key Expiring Soon",
                description="35m remaining",
                dedupe_key="delta_key_warn:1:999",
            )
            self.assertTrue(notifier.enqueue(ev_png))
            self.assertTrue(notifier.enqueue(ev_text))
            await asyncio.wait_for(notifier._queue.join(), timeout=2.0)

            self.assertEqual(len(multipart_calls), 1)
            self.assertEqual(multipart_calls[0][2], _FAKE_PNG)
            self.assertEqual(multipart_calls[0][3], "shot.png")
            self.assertEqual(
                multipart_calls[0][1]["embeds"][0]["image"]["url"],
                "attachment://shot.png",
            )
            self.assertEqual(len(json_calls), 1)
            self.assertNotIn("attachments", json_calls[0][1])
        finally:
            await notifier.stop()


if __name__ == "__main__":
    unittest.main()
