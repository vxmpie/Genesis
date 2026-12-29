import asyncio
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock, patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.api import routes  # noqa: E402
from backend.services import bridge_sync, discord_bot, discord_roblox, discord_templates  # noqa: E402


def _make_request(peer_ip: str, headers: dict[str, str] | None = None, token: str | None = None):
    hdrs = {k.lower(): v for k, v in (headers or {}).items()}
    if token:
        hdrs["x-auth-token"] = token

    class _Headers:
        def get(self, key: str, default=None):
            return hdrs.get(key.lower(), default)

    return SimpleNamespace(
        client=SimpleNamespace(host=peer_ip),
        headers=_Headers(),
        query_params={},
    )


# --- Localhost Auth Guard Tests ---
class TestLocalhostAuthGuard(unittest.TestCase):
    def test_direct_localhost_allowed_without_proxy_headers(self) -> None:
        with patch.object(routes, "is_request_authenticated", return_value=False):
            req_v4 = _make_request("127.0.0.1")
            req_v6 = _make_request("::1")
            self.assertIsNone(routes._require_auth_or_direct_localhost(req_v4))
            self.assertIsNone(routes._require_auth_or_direct_localhost(req_v6))

    def test_localhost_rejected_with_cf_or_xff_headers(self) -> None:
        with patch.object(routes, "is_request_authenticated", return_value=False):
            req_cf = _make_request("127.0.0.1", {"CF-Connecting-IP": "203.0.113.5"})
            req_xff = _make_request("::1", {"X-Forwarded-For": "198.51.100.2"})
            req_empty_cf = _make_request("127.0.0.1", {"CF-Connecting-IP": ""})
            self.assertEqual(routes._require_auth_or_direct_localhost(req_cf).status_code, 401)
            self.assertEqual(routes._require_auth_or_direct_localhost(req_xff).status_code, 401)
            self.assertEqual(routes._require_auth_or_direct_localhost(req_empty_cf).status_code, 401)

    def test_non_localhost_rejected_without_auth(self) -> None:
        with patch.object(routes, "is_request_authenticated", return_value=False):
            req = _make_request("192.168.1.50")
            resp = routes._require_auth_or_direct_localhost(req)
            self.assertIsNotNone(resp)
            self.assertEqual(resp.status_code, 401)

    def test_authenticated_remote_allowed(self) -> None:
        with patch.object(routes, "is_request_authenticated", return_value=True):
            req = _make_request("198.51.100.99", {"CF-Connecting-IP": "198.51.100.99"}, token="ok")
            self.assertIsNone(routes._require_auth_or_direct_localhost(req))


# --- Secret Redaction & Debounce Tests ---
class TestBridgeSyncRedactionAndDebounce(unittest.TestCase):
    def test_redact_secrets_covers_tokens_webhooks_and_hashes(self) -> None:
        fake_gh = "gh" + "p_" + "1234567890abcdef"
        fake_gcp = "AI" + "za" + "SyFAKEKEY123456"
        fake_oai = "s" + "k-" + "proj1234567890"
        fake_supa = "sb" + "p_" + "1234567890"
        fake_fig = "fig" + "d_" + "1234567890"
        fake_hook = "https://discord.com/api/" + "webhooks/123456/abcdef_tok"
        fake_bot = "MTE1MjM0NTY3ODkw" + ".FAKE.TOKENVALUE"
        fake_hash = "deadbeefcafebabe1234567890"
        fake_salt = "0011223344556677"

        json_sample = json.dumps(
            {
                "discord_bot_token": fake_bot,
                "pin_hash": fake_hash,
                "salt": fake_salt,
                "webhook": fake_hook,
                "gh": fake_gh,
                "gcp": fake_gcp,
                "oai": fake_oai,
                "supa": fake_supa,
                "figma": fake_fig,
            }
        )
        red = bridge_sync.redact_secrets(json_sample, ".json")
        for needle in (
            "MTE1MjM0NTY3ODkw",
            fake_hash,
            fake_salt,
            "123456/abcdef_tok",
            fake_gh,
            fake_gcp,
            fake_oai,
            fake_supa,
            fake_fig,
        ):
            self.assertNotIn(needle, red)

        py_hook = "https://discordapp.com/api/" + "webhooks/99/zz"
        py_sample = f'discord_bot_token = "DUMMY_BOT_VAL_12345"\nURL = "{py_hook}"\n'
        py_red = bridge_sync.redact_secrets(py_sample, ".py")
        self.assertNotIn("DUMMY_BOT_VAL_12345", py_red)
        self.assertNotIn("webhooks/99/zz", py_red)

    def test_should_flush_debounced(self) -> None:
        self.assertFalse(bridge_sync.should_flush_debounced(None, 100.0, 30.0))
        self.assertFalse(bridge_sync.should_flush_debounced(80.0, 105.0, 30.0))
        self.assertTrue(bridge_sync.should_flush_debounced(70.0, 100.0, 30.0))
        self.assertTrue(bridge_sync.should_flush_debounced(60.0, 100.0, 30.0))


# --- Remote Audit Allowlist, ACK Flow & Discord Component Limits ---
class TestSptsAuditAndDiscordLayout(unittest.IsolatedAsyncioTestCase):
    def test_run_full_audit_allowlist_and_ack(self) -> None:
        self.assertIn("run_full_audit", discord_roblox.ALLOWED_REMOTE_ACTIONS)
        pushed: list[dict] = []

        def fake_run(cmd, **_kw):
            if "push" in cmd:
                src = Path(cmd[cmd.index("push") + 1])
                pushed.append(json.loads(src.read_text(encoding="utf-8")))
            return MagicMock(returncode=0, stdout="ok")

        def fake_ack(_adb, _serial, remote_path):
            if remote_path == discord_roblox.SPTS_CMD_ACK_REMOTE_PATH and pushed:
                return {
                    "id": pushed[-1]["id"],
                    "ok": True,
                    "status": "ok",
                    "detail": "ST:25/25 | V:29/29 | P:5/5 | Err:0",
                }
            return None

        with patch.object(discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")), patch.object(
            discord_roblox, "_ensure_adb_connected"
        ), patch.object(discord_roblox.subprocess, "run", side_effect=fake_run), patch.object(
            discord_roblox, "read_adb_json_file", side_effect=fake_ack
        ):
            res = discord_roblox.send_spts_remote_command_adb("run_full_audit", {}, wait_ack_sec=40.0)

        self.assertTrue(res["ok"])
        self.assertTrue(res["acked"])
        self.assertEqual(pushed[0]["action"], "run_full_audit")
        self.assertIn("ST:25/25 | V:29/29 | P:5/5 | Err:0", res["detail"])

    def test_spts_live_component_limits_and_row3_buttons(self) -> None:
        board = discord_templates.build_spts_board_payload({"online": True}, "dual")
        rows = board["components"]
        self.assertLessEqual(len(rows), 5)
        self.assertEqual(len(rows), 3)
        self.assertEqual(len(rows[0]["components"]), 5)
        for row in rows:
            self.assertLessEqual(len(row["components"]), 5)
            for comp in row["components"]:
                if comp.get("type") == 2:
                    self.assertIn("emoji", comp)
                    self.assertTrue(comp["emoji"].get("name"))
        row3_ids = [c.get("custom_id") for c in rows[2]["components"]]
        self.assertEqual(row3_ids, ["cmd:spts_audit_sync", "cmd:bridge_sync"])

    async def test_discord_bot_handles_audit_and_bridge_sync(self) -> None:
        mock_audit = {
            "ok": True,
            "summary_line": "ST:25/25 | V:29/29 | P:5/5 | Err:0",
            "reports": {"selftest": "25/25", "verify": "29/29", "probe": "5/5", "errors": 0},
            "ack": {"detail": "Acked (ok): ST:25/25 | V:29/29 | P:5/5 | Err:0"},
            "pull": {"pulled_count": 8},
            "duration_sec": 6.4,
        }
        mock_bridge = {
            "ok": True,
            "duration_sec": 3.2,
            "results": {"bridge": {"ok": True}, "agy_config": {"ok": True}},
        }
        with patch.object(discord_bot, "run_spts_audit_and_sync", new_callable=AsyncMock, return_value=mock_audit), patch.object(
            discord_bot, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value=mock_bridge
        ), patch.object(discord_bot, "refresh_spts_board", new_callable=AsyncMock):
            resp_a, files_a = await discord_bot._execute_command_action("spts_audit_sync")
            resp_b, files_b = await discord_bot._execute_command_action("bridge_sync")
            await asyncio.sleep(0)

        self.assertIsNone(files_a)
        self.assertIsNone(files_b)
        self.assertIn("ST:25/25 | V:29/29 | P:5/5 | Err:0", resp_a["embeds"][0]["description"])
        self.assertIn("6.4s", resp_a["embeds"][0]["description"])
        self.assertIn("3.2s", resp_b["embeds"][0]["description"])


if __name__ == "__main__":
    unittest.main()
