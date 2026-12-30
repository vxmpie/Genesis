import asyncio
import json
import os
import sys
import tempfile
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

    def test_scan_root_latest_mtime_ignores_dashboard_data_and_noise_files(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            src_file = root / "Dashboard" / "backend" / "app.py"
            src_file.parent.mkdir(parents=True, exist_ok=True)
            src_file.write_text("# app\n", encoding="utf-8")
            base_ts = 1_700_000_000.0
            os.utime(src_file, (base_ts, base_ts))

            before = bridge_sync.scan_root_latest_mtime(root)
            self.assertAlmostEqual(before, base_ts, places=1)

            noise_files = [
                root / "Dashboard" / "data" / "chart_history.json",
                root / "Dashboard" / "data" / "history.json",
                root / "Dashboard" / "data" / "discord" / "station.json",
                root / "Dashboard" / "frontend" / "package-lock.json",
                root / "app.log",
                root / "results" / "export.csv",
            ]
            newer_ts = base_ts + 500.0
            for nf in noise_files:
                nf.parent.mkdir(parents=True, exist_ok=True)
                nf.write_text("noise\n", encoding="utf-8")
                os.utime(nf, (newer_ts, newer_ts))

            after_noise = bridge_sync.scan_root_latest_mtime(root)
            self.assertAlmostEqual(after_noise, base_ts, places=1)

            real_update_ts = base_ts + 800.0
            src_file.write_text("# updated\n", encoding="utf-8")
            os.utime(src_file, (real_update_ts, real_update_ts))
            after_src = bridge_sync.scan_root_latest_mtime(root)
            self.assertAlmostEqual(after_src, real_update_ts, places=1)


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
        self.assertEqual(len(rows), 4)
        self.assertEqual(len(rows[0]["components"]), 5)
        for row in rows:
            self.assertLessEqual(len(row["components"]), 5)
            for comp in row["components"]:
                if comp.get("type") == 2:
                    self.assertIn("emoji", comp)
                    self.assertTrue(comp["emoji"].get("name"))
        row3_ids = [c.get("custom_id") for c in rows[2]["components"]]
        self.assertEqual(row3_ids, ["cmd:spts_audit_sync", "cmd:bridge_sync"])
        self.assertEqual(rows[3]["components"][0].get("custom_id"), "sel:spts_instance")

    async def test_discord_bot_handles_audit_and_bridge_sync(self) -> None:
        mock_audit = {
            "ok": True,
            "audit_passed": True,
            "failed_checks": [],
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
        self.assertEqual(resp_a["embeds"][0]["color"], 0x10B981)
        self.assertIn("ST:25/25 | V:29/29 | P:5/5 | Err:0", resp_a["embeds"][0]["description"])
        self.assertIn("6.4s", resp_a["embeds"][0]["description"])
        self.assertIn("3.2s", resp_b["embeds"][0]["description"])

    async def test_discord_bot_audit_sync_warning_and_error_embeds(self) -> None:
        warn_audit = {
            "ok": True,
            "audit_passed": False,
            "failed_checks": ["verify:checkAlpha", "selftest:State.HpSanity"],
            "summary_line": "ST:24/25 | V:28/29 | P:5/5 | Err:0",
            "reports": {"selftest": "24/25", "verify": "28/29", "probe": "5/5", "errors": 0},
            "ack": {"detail": "Acked (warn)"},
            "pull": {"pulled_count": 8},
            "duration_sec": 4.1,
        }
        fail_audit = {
            "ok": False,
            "audit_passed": False,
            "failed_checks": [],
            "summary_line": "ST:n/a | V:n/a | P:n/a | Err:0",
            "reports": {"selftest": "n/a", "verify": "n/a", "probe": "n/a", "errors": 0},
            "ack": {"detail": "timeout"},
            "pull": {"pulled_count": 0},
            "duration_sec": 25.0,
        }
        with patch.object(discord_bot, "run_spts_audit_and_sync", new_callable=AsyncMock, return_value=warn_audit), patch.object(
            discord_bot, "refresh_spts_board", new_callable=AsyncMock
        ):
            resp_warn, _ = await discord_bot._execute_command_action("spts_audit_sync")
        warn_embed = resp_warn["embeds"][0]
        self.assertEqual(warn_embed["color"], 0xF59E0B)
        self.assertIn("Audit Complete (Warnings)", warn_embed["title"])
        self.assertEqual(warn_embed["fields"][0]["name"], "Failed Checks")
        self.assertIn("verify:checkAlpha", warn_embed["fields"][0]["value"])
        self.assertIn("selftest:State.HpSanity", warn_embed["fields"][0]["value"])

        with patch.object(discord_bot, "run_spts_audit_and_sync", new_callable=AsyncMock, return_value=fail_audit), patch.object(
            discord_bot, "refresh_spts_board", new_callable=AsyncMock
        ):
            resp_fail, _ = await discord_bot._execute_command_action("spts_audit_sync")
        self.assertEqual(resp_fail["embeds"][0]["color"], 0xEF4444)

    def test_summarize_live_spts_reports_extracts_failed_checks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            live = Path(td)
            (live / "spts_verify_v135.json").write_text(
                json.dumps(
                    {
                        "passed": 2,
                        "failed": 1,
                        "summaryChecks": [
                            {"name": "versionMatchesBuildInfo", "ok": True},
                            {"name": "v870EvGuard", "ok": False},
                        ],
                        "health": {"runtimeErrors": 0},
                    }
                ),
                encoding="utf-8",
            )
            (live / "spts_selftest.json").write_text(
                json.dumps(
                    {
                        "passed": 1,
                        "failed": 1,
                        "checks": [
                            {"name": "State.ClientPlrData", "ok": True},
                            {"name": "State.HpSanity", "ok": False},
                        ],
                    }
                ),
                encoding="utf-8",
            )
            (live / "spts_audit_probe.json").write_text(
                json.dumps({"passed": 5, "failed": 0}),
                encoding="utf-8",
            )
            summary = bridge_sync.summarize_live_spts_reports(live)
        self.assertEqual(summary["failed_checks"], ["verify:v870EvGuard", "selftest:State.HpSanity"])
        self.assertEqual(summary["selftest"], "1/2")
        self.assertEqual(summary["verify"], "2/3")

    async def test_run_spts_audit_and_sync_separates_transport_and_verdict(self) -> None:
        base_bridge = {"ok": True, "duration_sec": 1.0, "results": {}}
        base_reports = {
            "selftest": "25/25",
            "verify": "29/29",
            "probe": "5/5",
            "errors": 0,
            "failed_checks": [],
            "summary_line": "ST:25/25 | V:29/29 | P:5/5 | Err:0",
        }
        warn_reports = {
            "selftest": "24/25",
            "verify": "28/29",
            "probe": "5/5",
            "errors": 0,
            "failed_checks": ["verify:v870EvGuard", "selftest:State.HpSanity"],
            "summary_line": "ST:24/25 | V:28/29 | P:5/5 | Err:0",
        }

        with patch.object(
            bridge_sync, "send_spts_remote_command_adb", return_value={"ok": True, "acked": False, "detail": "pending"}
        ), patch.object(
            bridge_sync, "pull_spts_lightweight_files", return_value={"ok": True, "pulled_count": 5}
        ), patch.object(
            bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value=base_bridge
        ), patch.object(
            bridge_sync, "summarize_live_spts_reports", return_value=base_reports
        ), patch.object(bridge_sync, "add_event"):
            res_unacked = await bridge_sync.run_spts_audit_and_sync()
        self.assertFalse(res_unacked["ok"])
        self.assertFalse(res_unacked["ack"]["acked"])

        with patch.object(
            bridge_sync, "send_spts_remote_command_adb", return_value={"ok": True, "acked": True, "detail": "ok"}
        ), patch.object(
            bridge_sync, "pull_spts_lightweight_files", return_value={"ok": False, "pulled_count": 0}
        ), patch.object(
            bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value=base_bridge
        ), patch.object(
            bridge_sync, "summarize_live_spts_reports", return_value=base_reports
        ), patch.object(bridge_sync, "add_event"):
            res_pull_fail = await bridge_sync.run_spts_audit_and_sync()
        self.assertFalse(res_pull_fail["ok"])
        self.assertFalse(res_pull_fail["pull"]["ok"])

        with patch.object(
            bridge_sync, "send_spts_remote_command_adb", return_value={"ok": False, "acked": True, "detail": "warn"}
        ), patch.object(
            bridge_sync, "pull_spts_lightweight_files", return_value={"ok": True, "pulled_count": 8}
        ), patch.object(
            bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value=base_bridge
        ), patch.object(
            bridge_sync, "summarize_live_spts_reports", return_value=warn_reports
        ), patch.object(bridge_sync, "add_event"):
            res_warn = await bridge_sync.run_spts_audit_and_sync()
        self.assertTrue(res_warn["ok"])
        self.assertFalse(res_warn["audit_passed"])
        self.assertEqual(res_warn["failed_checks"], ["verify:v870EvGuard", "selftest:State.HpSanity"])

        with patch.object(
            bridge_sync, "send_spts_remote_command_adb", return_value={"ok": True, "acked": True, "detail": "ok"}
        ), patch.object(
            bridge_sync, "pull_spts_lightweight_files", return_value={"ok": True, "pulled_count": 8}
        ), patch.object(
            bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value=base_bridge
        ), patch.object(
            bridge_sync, "summarize_live_spts_reports", return_value=base_reports
        ), patch.object(bridge_sync, "add_event"):
            res_ok = await bridge_sync.run_spts_audit_and_sync()
        self.assertTrue(res_ok["ok"])
        self.assertTrue(res_ok["audit_passed"])
        self.assertEqual(res_ok["failed_checks"], [])

    async def test_audit_sync_route_http_200_on_warning_and_502_on_transport_fail(self) -> None:
        class _JsonReq:
            def __init__(self, peer_ip: str):
                self.client = SimpleNamespace(host=peer_ip)
                self.headers = {}
                self.query_params = {}

            async def json(self):
                return {}

        warn_payload = {
            "ok": True,
            "audit_passed": False,
            "failed_checks": ["verify:v870EvGuard"],
            "summary_line": "ST:25/25 | V:28/29 | P:5/5 | Err:0",
        }
        fail_payload = {
            "ok": False,
            "audit_passed": False,
            "failed_checks": [],
            "summary_line": "ST:n/a | V:n/a | P:n/a | Err:0",
        }
        with patch.object(routes, "is_request_authenticated", return_value=False), patch.object(
            routes, "run_spts_audit_and_sync", new_callable=AsyncMock, return_value=warn_payload
        ):
            resp_warn = await routes.api_spts_audit_sync(_JsonReq("127.0.0.1"))
        self.assertEqual(resp_warn.status_code, 200)
        body_warn = json.loads(resp_warn.body.decode("utf-8"))
        self.assertTrue(body_warn["ok"])
        self.assertFalse(body_warn["audit_passed"])
        self.assertEqual(body_warn["failed_checks"], ["verify:v870EvGuard"])

        with patch.object(routes, "is_request_authenticated", return_value=False), patch.object(
            routes, "run_spts_audit_and_sync", new_callable=AsyncMock, return_value=fail_payload
        ):
            resp_fail = await routes.api_spts_audit_sync(_JsonReq("127.0.0.1"))
        self.assertEqual(resp_fail.status_code, 502)

    async def test_boot_time_commit_mismatch_triggers_bridge_sync(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            diff_file = Path(td) / "LATEST_DIFF.txt"
            diff_file.write_text(
                "Sync timestamp: 2026-12-30 10:00:00 +07:00\nProject: General\\Genesis\nBranchCommit: main@abc1234\n",
                encoding="utf-8",
            )
            with patch.object(bridge_sync, "_get_local_git_short_head", return_value="def5678"), patch.object(
                bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value={"ok": True}
            ) as mock_sync:
                did_sync = await bridge_sync.sync_genesis_bridge_if_commit_mismatched(
                    repo_path=Path(td), diff_path=diff_file
                )
            self.assertTrue(did_sync)
            mock_sync.assert_awaited_once_with(project="Genesis", force=True)

            with patch.object(bridge_sync, "_get_local_git_short_head", return_value="abc1234"), patch.object(
                bridge_sync, "trigger_bridge_sync_now", new_callable=AsyncMock, return_value={"ok": True}
            ) as mock_skip:
                did_skip = await bridge_sync.sync_genesis_bridge_if_commit_mismatched(
                    repo_path=Path(td), diff_path=diff_file
                )
            self.assertFalse(did_skip)
            mock_skip.assert_not_awaited()


# --- SPTS Dump Sync Race Condition Tests ---
class TestSptsDumpSync(unittest.TestCase):
    def _make_fake_adb_run(self, place_version: str, remote_dumps: dict[str, dict[str, dict[str, str]]]):
        pull_dump_calls: list[str] = []

        def fake_run(cmd, **_kw):
            if "shell" in cmd:
                shell_cmd = cmd[cmd.index("shell") + 1]
                if "/settings/SPTS" in shell_cmd:
                    return MagicMock(returncode=0, stdout="")
                if shell_cmd.startswith("test -f "):
                    for folder, vers in remote_dumps.items():
                        for ver, files in vers.items():
                            for fname in files:
                                if f"/dumps/{folder}/{ver}/{fname}" in shell_cmd:
                                    return MagicMock(returncode=0, stdout="1\n")
                    return MagicMock(returncode=0, stdout="0\n")
                for folder, vers in remote_dumps.items():
                    if f"/dumps/{folder}" in shell_cmd:
                        return MagicMock(returncode=0, stdout="\n".join(vers.keys()) + "\n")
                if "/dumps" in shell_cmd:
                    return MagicMock(returncode=0, stdout="\n".join(remote_dumps.keys()) + "\n")
                return MagicMock(returncode=0, stdout="")

            if "pull" in cmd:
                pull_idx = cmd.index("pull")
                remote = cmd[pull_idx + 1]
                local = Path(cmd[pull_idx + 2])
                if remote.endswith("/diagnostics/spts_diag.json"):
                    local.parent.mkdir(parents=True, exist_ok=True)
                    local.write_text(
                        json.dumps({"updateGuard": {"placeVersion": int(place_version)}}),
                        encoding="utf-8",
                    )
                    return MagicMock(returncode=0, stdout="pulled")
                if "/dumps/" in remote:
                    folder = remote.rsplit("/dumps/", 1)[1]
                    pull_dump_calls.append(folder)
                    if folder in remote_dumps:
                        for ver, files in remote_dumps[folder].items():
                            ver_dir = local / ver
                            ver_dir.mkdir(parents=True, exist_ok=True)
                            for fname, content in files.items():
                                (ver_dir / fname).write_text(content, encoding="utf-8")
                        return MagicMock(returncode=0, stdout="pulled")
                    return MagicMock(returncode=1, stdout="")
                return MagicMock(returncode=1, stdout="")

            return MagicMock(returncode=0, stdout="")

        return fake_run, pull_dump_calls

    def test_marker_not_advanced_when_dump_missing_on_device(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            live_dir = root / "01_LIVE_SPTS"
            dumps_dir = root / "99_GAME_DUMPS"
            dumps_dir.mkdir(parents=True, exist_ok=True)
            marker = dumps_dir / ".last_place_version.txt"
            marker.write_text("1672", encoding="utf-8")
            (dumps_dir / "Super_Power_Training_Simulator" / "v1672").mkdir(parents=True, exist_ok=True)
            (dumps_dir / "Super_Power_Training_Simulator" / "v1672" / "UpdateDiff.json").write_text("{}", encoding="utf-8")

            remote_dumps = {
                "Super_Power_Training_Simulator": {
                    "v1672": {"UpdateDiff.json": '{"ver": 1672}'},
                }
            }
            fake_run, pull_dump_calls = self._make_fake_adb_run("1673", remote_dumps)

            with patch.object(
                discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
            ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
                discord_roblox.subprocess, "run", side_effect=fake_run
            ):
                res = discord_roblox.pull_spts_lightweight_files(dest_dir=live_dir, include_dumps=False)

            self.assertEqual(marker.read_text(encoding="utf-8").strip(), "1672")
            self.assertEqual(res["dumps_pulled"], 0)
            self.assertEqual(res["missing_versions_pulled"], [])
            self.assertEqual(pull_dump_calls, [])

    def test_new_remote_dump_auto_detected_and_pulled(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            live_dir = root / "01_LIVE_SPTS"
            dumps_dir = root / "99_GAME_DUMPS"
            dumps_dir.mkdir(parents=True, exist_ok=True)
            marker = dumps_dir / ".last_place_version.txt"
            marker.write_text("1672", encoding="utf-8")
            (dumps_dir / "Super_Power_Training_Simulator" / "v1672").mkdir(parents=True, exist_ok=True)
            (dumps_dir / "Super_Power_Training_Simulator" / "v1672" / "UpdateDiff.json").write_text("{}", encoding="utf-8")

            remote_dumps = {
                "Super_Power_Training_Simulator": {
                    "v1672": {"UpdateDiff.json": '{"ver": 1672}'},
                    "v1673": {"UpdateDiff.json": '{"ver": 1673}', "Summary.json": '{"ok": true}'},
                }
            }
            fake_run, pull_dump_calls = self._make_fake_adb_run("1673", remote_dumps)

            with patch.object(
                discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
            ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
                discord_roblox.subprocess, "run", side_effect=fake_run
            ):
                res = discord_roblox.pull_spts_lightweight_files(dest_dir=live_dir, include_dumps=False)

            self.assertTrue((dumps_dir / "Super_Power_Training_Simulator" / "v1673" / "UpdateDiff.json").is_file())
            self.assertEqual(marker.read_text(encoding="utf-8").strip(), "1673")
            self.assertGreater(res["dumps_pulled"], 0)
            self.assertEqual(res["missing_versions_pulled"], ["Super_Power_Training_Simulator/v1673"])
            self.assertEqual(pull_dump_calls, ["Super_Power_Training_Simulator"])

    def test_skips_dump_pull_when_all_remote_versions_exist_locally(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            live_dir = root / "01_LIVE_SPTS"
            dumps_dir = root / "99_GAME_DUMPS"
            local_v = dumps_dir / "Super_Power_Training_Simulator" / "v1673"
            local_v.mkdir(parents=True, exist_ok=True)
            (local_v / "UpdateDiff.json").write_text('{"ver": 1673}', encoding="utf-8")
            (dumps_dir / ".last_place_version.txt").write_text("1673", encoding="utf-8")

            remote_dumps = {
                "Super_Power_Training_Simulator": {
                    "v1673": {"UpdateDiff.json": '{"ver": 1673}'},
                }
            }
            fake_run, pull_dump_calls = self._make_fake_adb_run("1673", remote_dumps)

            with patch.object(
                discord_roblox, "_resolve_adb_serial", return_value=(Path("adb.exe"), "127.0.0.1:16416")
            ), patch.object(discord_roblox, "_ensure_adb_connected"), patch.object(
                discord_roblox.subprocess, "run", side_effect=fake_run
            ):
                res = discord_roblox.pull_spts_lightweight_files(dest_dir=live_dir, include_dumps=False)

            self.assertEqual(res["dumps_pulled"], 0)
            self.assertEqual(res["missing_versions_pulled"], [])
            self.assertEqual(pull_dump_calls, [])


if __name__ == "__main__":
    unittest.main()
