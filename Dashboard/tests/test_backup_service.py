import json
import os
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.api import routes  # noqa: E402
from backend.services import backup_service  # noqa: E402


class TestBackupService(unittest.TestCase):
    def _build_fixture(self, root: Path) -> tuple[list[tuple[Path, str]], dict[str, str]]:
        fake_bot = "MTE1MjM0NTY3ODkw" + ".FAKE.TOKENVALUE"
        fake_hook = "https://discord.com/api/" + "webhooks/987654/secret_hook_val"
        fake_hash = "deadbeefcafebabe0123456789abcdef"
        fake_salt = "00112233445566778899aabbccddeeff"
        fake_ngrok = "2fakeNgrokAuthTokenValueXYZ123456"
        fake_gh = "gh" + "p_" + "fixturetoken123456789"
        secrets = {
            "bot": fake_bot,
            "hook": fake_hook,
            "hash": fake_hash,
            "salt": fake_salt,
            "ngrok": fake_ngrok,
            "gh": fake_gh,
        }

        cfg = root / "config.json"
        cfg.write_text(
            json.dumps(
                {
                    "server": {"port": 8765},
                    "auth": {"enabled": True, "salt": fake_salt, "pin_hash": fake_hash},
                    "alerts": {
                        "discord_bot_token": fake_bot,
                        "discord_webhook_url": fake_hook,
                        "heartbeat_url": "https://hc-ping.com/secret-uuid",
                    },
                    "tunnel": {"provider": "ngrok", "ngrok_authtoken": fake_ngrok},
                }
            ),
            encoding="utf-8",
        )
        station = root / "station.json"
        station.write_text(json.dumps({"guild_id": "12345", "webhook_url": fake_hook}), encoding="utf-8")
        doc = root / "PROJECT_STATE.md"
        doc.write_text(
            f"# Project State\nwebhook: {fake_hook}\ntoken: {fake_gh}\n",
            encoding="utf-8",
        )
        farm = root / "Farm.json"
        farm.write_text(json.dumps({"farmEnabled": True, "version": "v8.7.3"}), encoding="utf-8")

        sources = [
            (cfg, "Dashboard/config.json"),
            (station, "Dashboard/data/discord/station.json"),
            (root / "commands.json", "Dashboard/data/discord/commands.json"),
            (doc, "docs/PROJECT_STATE.md"),
            (farm, "01_LIVE_SPTS/settings/SPTS/Farm.json"),
        ]
        return sources, secrets

    def test_create_dr_snapshot_redacts_all_secrets_and_reports_missing(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            backups = root / "98_BACKUPS"
            sources, secrets = self._build_fixture(root)
            with patch.object(backup_service, "add_event"):
                res = backup_service.create_dr_snapshot(dest_dir=backups, keep=7, sources=sources)

            self.assertTrue(res["ok"])
            self.assertTrue(res["verified_clean"])
            self.assertEqual(res["entry_count"], 4)
            self.assertEqual(res["missing"], ["Dashboard/data/discord/commands.json"])
            zip_path = Path(res["path"])
            self.assertTrue(zip_path.is_file())
            self.assertTrue(zip_path.name.startswith("genesis_dr_"))
            self.assertTrue(zip_path.name.endswith(".zip"))

            with zipfile.ZipFile(zip_path, "r") as zf:
                names = set(zf.namelist())
                self.assertIn("Dashboard/config.json", names)
                self.assertIn("01_LIVE_SPTS/settings/SPTS/Farm.json", names)
                for name in names:
                    content = zf.read(name).decode("utf-8")
                    for val in secrets.values():
                        self.assertNotIn(val, content, f"Secret leaked in {name}")
                    self.assertNotIn("secret-uuid", content, f"heartbeat_url leaked in {name}")
                cfg_data = json.loads(zf.read("Dashboard/config.json").decode("utf-8"))
                self.assertEqual(cfg_data["server"]["port"], 8765)
                self.assertEqual(cfg_data["auth"]["pin_hash"], "[REDACTED]")
                self.assertEqual(cfg_data["auth"]["salt"], "[REDACTED]")
                self.assertEqual(cfg_data["alerts"]["discord_bot_token"], "[REDACTED]")
                self.assertEqual(cfg_data["tunnel"]["ngrok_authtoken"], "[REDACTED]")

    def test_rotation_keeps_only_newest_seven_snapshots(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            backups = root / "98_BACKUPS"
            backups.mkdir(parents=True, exist_ok=True)
            base_ts = time.time() - 10_000
            for i in range(9):
                old = backups / f"genesis_dr_2026120{i}_010000.zip"
                with zipfile.ZipFile(old, "w") as zf:
                    zf.writestr("ok.txt", "clean")
                ts = base_ts + i * 60
                os.utime(old, (ts, ts))

            farm = root / "Farm.json"
            farm.write_text('{"ok": true}', encoding="utf-8")
            with patch.object(backup_service, "add_event"):
                res = backup_service.create_dr_snapshot(
                    dest_dir=backups,
                    keep=7,
                    sources=[(farm, "01_LIVE_SPTS/settings/SPTS/Farm.json")],
                )

            remaining = sorted(p.name for p in backups.glob("genesis_dr_*.zip"))
            self.assertEqual(len(remaining), 7)
            self.assertEqual(res["kept_count"], 7)
            self.assertEqual(len(res["pruned"]), 3)
            self.assertIn("genesis_dr_20261200_010000.zip", res["pruned"])
            self.assertIn("genesis_dr_20261201_010000.zip", res["pruned"])
            self.assertIn("genesis_dr_20261202_010000.zip", res["pruned"])
            self.assertIn(res["filename"], remaining)

    def test_secret_verifier_aborts_and_deletes_zip_on_leak(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            backups = root / "98_BACKUPS"
            farm = root / "Farm.json"
            farm.write_text('{"ok": true}', encoding="utf-8")
            with patch.object(
                backup_service,
                "_redact_file_content",
                return_value=('{"discord_bot_token": "raw_unredacted_value"}', 0),
            ), patch.object(backup_service, "add_event"):
                with self.assertRaises(RuntimeError):
                    backup_service.create_dr_snapshot(
                        dest_dir=backups,
                        keep=7,
                        sources=[(farm, "01_LIVE_SPTS/settings/SPTS/Farm.json")],
                    )
            self.assertEqual(list(backups.glob("genesis_dr_*.zip")), [])


class TestBackupRoute(unittest.IsolatedAsyncioTestCase):
    async def test_backup_route_allows_direct_localhost_and_blocks_remote(self) -> None:
        class _Req:
            def __init__(self, peer_ip: str, headers: dict | None = None):
                self.client = type("C", (), {"host": peer_ip})()
                self.headers = headers or {}

            async def json(self):
                return {"keep": 7}

        with patch.object(routes, "is_request_authenticated", return_value=False):
            unauth = await routes.api_system_backup(_Req("198.51.100.10"))
        self.assertEqual(unauth.status_code, 401)

        fake_res = {"ok": True, "filename": "genesis_dr_test.zip", "verified_clean": True}
        with patch.object(routes, "is_request_authenticated", return_value=False), patch.object(
            routes, "create_dr_snapshot", return_value=fake_res
        ):
            ok_resp = await routes.api_system_backup(_Req("127.0.0.1"))
        self.assertEqual(ok_resp.status_code, 200)
        self.assertTrue(json.loads(ok_resp.body.decode("utf-8"))["ok"])


if __name__ == "__main__":
    unittest.main()
