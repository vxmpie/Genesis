import asyncio
import copy
import json
import os
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

DASHBOARD_DIR = str(Path(__file__).resolve().parents[1])
if DASHBOARD_DIR not in sys.path:
    sys.path.insert(0, DASHBOARD_DIR)

from backend.core import auth as auth_mod  # noqa: E402
from backend.core.config import DEFAULT_CONFIG  # noqa: E402
from backend.services import discord_bot, discord_notifier, maintenance  # noqa: E402
from tests.test_security_and_api import _call_asgi  # noqa: E402

_EMOJI_RE = re.compile(r"[\U0001F300-\U0001FAFF\u2600-\u27BF]")


class TestAutoDeepCleanEngine(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self._orig_maint = copy.deepcopy(maintenance.CONFIG.get("maintenance", {}))
        self._orig_mumu = copy.deepcopy(maintenance.CONFIG.get("mumu", {}))
        with maintenance._AUTO_CLEAN_STATE_LOCK:
            self._orig_state = dict(maintenance._auto_clean_state)
            maintenance._auto_clean_state.update(
                {
                    "last_auto_clean_at": None,
                    "last_auto_clean_freed_mb": 0.0,
                    "last_trigger": None,
                    "last_threshold_run_ts": 0.0,
                    "last_scheduled_date": None,
                    "last_vdi_compact_at": None,
                    "last_vdi_compact_result": None,
                    "is_cleaning": False,
                    "is_compacting_vdi": False,
                }
            )

    def tearDown(self) -> None:
        with maintenance.CONFIG_LOCK:
            maintenance.CONFIG["maintenance"] = copy.deepcopy(self._orig_maint)
            maintenance.CONFIG["mumu"] = copy.deepcopy(self._orig_mumu)
        with maintenance._AUTO_CLEAN_STATE_LOCK:
            maintenance._auto_clean_state.update(self._orig_state)

    def test_validate_clean_target_path_blocks_dangerous_and_symlink_escapes(self) -> None:
        blocked_paths = [
            "",
            "relative/path",
            r"\\server\share\cache",
            r"C:\\",
            r"C:\Temp",
            r"C:\Windows",
            r"C:\Windows\System32",
            r"C:\Windows\WinSxS",
            r"C:\Program Files",
            r"C:\Program Files (x86)",
            r"C:\Users",
            r"C:\Dev",
            os.path.expandvars(r"%USERPROFILE%"),
            os.path.expandvars(r"%USERPROFILE%\Desktop"),
            os.path.expandvars(r"%USERPROFILE%\Documents"),
            os.path.expandvars(r"%USERPROFILE%\Downloads"),
            os.path.expandvars(r"%LOCALAPPDATA%"),
            os.path.expandvars(r"%APPDATA%"),
        ]
        for path in blocked_paths:
            ok, _resolved, reason = maintenance.validate_clean_target_path(path)
            self.assertFalse(ok, f"Expected path to be blocked: {path!r}")
            self.assertTrue(reason)

        with tempfile.TemporaryDirectory() as tmpdir:
            safe_dir = Path(tmpdir) / "MyCustomApp" / "Cache"
            safe_dir.mkdir(parents=True)
            ok, resolved, reason = maintenance.validate_clean_target_path(str(safe_dir))
            self.assertTrue(ok, f"Expected safe path to pass, got: {reason}")
            self.assertEqual(os.path.normpath(resolved).lower(), os.path.normpath(os.path.realpath(safe_dir)).lower())

            escape_target = Path(tmpdir) / "OutsideSensitive"
            escape_target.mkdir()
            symlink_path = Path(tmpdir) / "MyCustomApp" / "LinkCache"
            try:
                os.symlink(escape_target, symlink_path, target_is_directory=True)
            except OSError:
                self.skipTest("Symlink creation requires elevated or developer privilege")

            ok_link, _res_link, link_reason = maintenance.validate_clean_target_path(str(symlink_path))
            self.assertFalse(ok_link, "Expected symlink escape to be blocked")
            self.assertIn("symlink", link_reason.lower())

    def test_discover_dynamic_cache_targets_filters_protected_and_excludes(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            cache_data = root / "CoolApp" / "Cache" / "Cache_Data"
            updater_pending = root / "foo-updater" / "pending"
            local_storage = root / "BrowserApp" / "User Data" / "Local Storage"
            indexed_db = root / "BrowserApp" / "User Data" / "IndexedDB"
            excluded_cache = root / "SkipMe" / "Code Cache"
            tiny_cache = root / "TinyApp" / "GPUCache"

            for d in (cache_data, updater_pending, local_storage, indexed_db, excluded_cache, tiny_cache):
                d.mkdir(parents=True, exist_ok=True)

            (cache_data / "blob.bin").write_bytes(b"x" * 200_000)
            (updater_pending / "update.exe").write_bytes(b"y" * 200_000)
            (local_storage / "0001.ldb").write_bytes(b"z" * 500_000)
            (indexed_db / "db.bin").write_bytes(b"w" * 500_000)
            (excluded_cache / "js.bin").write_bytes(b"q" * 500_000)
            (tiny_cache / "tiny.bin").write_bytes(b"t" * 1024)

            with patch.object(maintenance, "DEEP_CLEAN_TARGETS", []):
                discovered = maintenance.discover_dynamic_cache_targets(
                    roots=[str(root)],
                    min_mb=0.1,
                    excludes=["SkipMe"],
                    max_depth=4,
                )
            names = {item["name"] for item in discovered}
            paths = {os.path.normpath(item["path"]).lower() for item in discovered}

            self.assertIn(os.path.normpath(os.path.realpath(cache_data)).lower(), paths)
            self.assertIn(os.path.normpath(os.path.realpath(updater_pending)).lower(), paths)
            self.assertNotIn(os.path.normpath(os.path.realpath(local_storage)).lower(), paths)
            self.assertNotIn(os.path.normpath(os.path.realpath(indexed_db)).lower(), paths)
            self.assertNotIn(os.path.normpath(os.path.realpath(excluded_cache)).lower(), paths)
            self.assertNotIn(os.path.normpath(os.path.realpath(tiny_cache)).lower(), paths)
            self.assertTrue(all(item["source"] == "discovered" for item in discovered))
            self.assertTrue(any("CoolApp" in n for n in names))

    def test_deep_clean_execute_max_age_disabled_targets_and_cooldown(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            aged_dir = root / "AgedLogs" / "logs"
            dis_dir = root / "DisabledApp" / "Cache"
            aged_dir.mkdir(parents=True)
            dis_dir.mkdir(parents=True)

            old_file = aged_dir / "old.log"
            fresh_file = aged_dir / "fresh.log"
            old_slog = aged_dir / "old_session.slog"
            fresh_slog = aged_dir / "active_session.slog"
            dis_file = dis_dir / "junk.bin"

            old_file.write_bytes(b"a" * 2048)
            fresh_file.write_bytes(b"b" * 2048)
            old_slog.write_bytes(b"c" * 2048)
            fresh_slog.write_bytes(b"d" * 2048)
            dis_file.write_bytes(b"e" * 4096)

            now = time.time()
            five_days_ago = now - (5 * 86400)
            one_hour_ago = now - 3600
            os.utime(old_file, (five_days_ago, five_days_ago))
            os.utime(old_slog, (five_days_ago, five_days_ago))
            os.utime(fresh_file, (one_hour_ago, one_hour_ago))
            os.utime(fresh_slog, (one_hour_ago, one_hour_ago))

            mock_targets = [
                {
                    "name": "Test Aged Logs",
                    "category": "Logs",
                    "description": "Test aged logs",
                    "path": str(aged_dir),
                    "requires_service_stop": None,
                    "max_age_days": 3,
                    "skip_recent_slog_hours": 24,
                },
                {
                    "name": "Test Disabled Cache",
                    "category": "Cache",
                    "description": "Test disabled",
                    "path": str(dis_dir),
                    "requires_service_stop": None,
                },
            ]

            with maintenance.CONFIG_LOCK:
                maintenance.CONFIG["maintenance"]["disabled_clean_targets"] = ["Test Disabled Cache"]
                maintenance.CONFIG["maintenance"]["auto_discovery_enabled"] = False
                maintenance.CONFIG["maintenance"]["auto_deep_clean_threshold_mb"] = 100
                maintenance.CONFIG["maintenance"]["auto_deep_clean_min_free_gb"] = 30.0
                maintenance.CONFIG["maintenance"]["auto_deep_clean_cooldown_hours"] = 6

            with patch.object(maintenance, "DEEP_CLEAN_TARGETS", mock_targets), patch.object(
                maintenance, "_MEMORY_DMP", str(root / "nonexistent.dmp")
            ), patch.object(maintenance.subprocess, "run") as mock_sub:
                res = maintenance.deep_clean_execute(trigger="manual")

            self.assertFalse(old_file.exists())
            self.assertFalse(old_slog.exists())
            self.assertTrue(fresh_file.exists())
            self.assertTrue(fresh_slog.exists())
            self.assertTrue(dis_file.exists())
            self.assertEqual(res["total_deleted"], 2)
            self.assertTrue(mock_sub.called)

            with patch.object(
                maintenance,
                "deep_clean_preview",
                return_value=[{"name": "BigCache", "size_mb": 650.0, "enabled": True}],
            ), patch.object(
                maintenance,
                "deep_clean_execute",
                return_value={"total_freed_mb": 0.0, "total_deleted": 0, "details": []},
            ) as mock_exec, patch.object(
                maintenance.psutil,
                "disk_usage",
                return_value=SimpleNamespace(free=100 * (1024 ** 3)),
            ):
                t0 = 1_700_000_000.0
                first = maintenance.evaluate_threshold_auto_clean(now_ts=t0)
                self.assertIsNotNone(first)
                self.assertEqual(mock_exec.call_count, 1)

                second = maintenance.evaluate_threshold_auto_clean(now_ts=t0 + 1800.0)
                self.assertIsNone(second)
                self.assertEqual(mock_exec.call_count, 1)

                third = maintenance.evaluate_threshold_auto_clean(now_ts=t0 + (6 * 3600) + 10.0)
                self.assertIsNotNone(third)
                self.assertEqual(mock_exec.call_count, 2)

    def test_compact_stopped_mumu_vdis_skips_all_when_any_vm_running(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            mumu_root = Path(tmpdir) / "MuMuPlayer"
            vmm_exe = mumu_root / "nx_device" / "12.0" / "hypervisor" / "MuMuVMMManage.exe"
            vmm_exe.parent.mkdir(parents=True)
            vmm_exe.write_bytes(b"MZ")

            vm_running = mumu_root / "vms" / "MuMuPlayerGlobal-12.0-1"
            vm_stopped = mumu_root / "vms" / "MuMuPlayerGlobal-15.0-0"
            vm_running.mkdir(parents=True)
            vm_stopped.mkdir(parents=True)
            (vm_running / "data.vdi").write_bytes(b"1" * (2 * 1024 * 1024))
            (vm_stopped / "data.vdi").write_bytes(b"2" * (4 * 1024 * 1024))

            with maintenance.CONFIG_LOCK:
                maintenance.CONFIG["mumu"]["install_path"] = str(mumu_root)

            fake_proc = SimpleNamespace(
                info={
                    "name": "MuMuVMMHeadless.exe",
                    "cmdline": [
                        "MuMuVMMHeadless.exe",
                        "--comment",
                        "MuMuPlayerGlobal-12.0-1",
                        "--startvm",
                        "uuid-1",
                    ],
                }
            )

            with patch.object(maintenance.psutil, "process_iter", return_value=[fake_proc]), patch.object(
                maintenance, "_is_vdi_file_locked", return_value=False
            ), patch.object(maintenance.subprocess, "run") as mock_run, patch.object(
                maintenance, "add_event"
            ) as mock_event:
                res = maintenance.compact_stopped_mumu_vdis(trigger="manual")

            self.assertTrue(res["ok"])
            self.assertEqual(res["compacted_count"], 0)
            self.assertEqual(res["skipped_count"], 2)
            self.assertEqual(res["error_count"], 0)
            self.assertEqual(res["total_freed_mb"], 0.0)
            mock_run.assert_not_called()
            by_name = {v["vm_name"]: v for v in res["vms"]}
            self.assertEqual(by_name["MuMuPlayerGlobal-12.0-1"]["status"], "skipped_running")
            self.assertEqual(
                by_name["MuMuPlayerGlobal-12.0-1"]["reason"],
                "All MuMu VMs must be offline before VDI compact",
            )
            self.assertEqual(by_name["MuMuPlayerGlobal-15.0-0"]["status"], "skipped_running")
            self.assertEqual(
                by_name["MuMuPlayerGlobal-15.0-0"]["reason"],
                "All MuMu VMs must be offline before VDI compact",
            )
            mock_event.assert_called_once()
            self.assertEqual(mock_event.call_args[0][0], "clean")
            self.assertIn("all VMs must be offline", mock_event.call_args[0][1])

    def test_compact_stopped_mumu_vdis_compacts_when_all_offline(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            mumu_root = Path(tmpdir) / "MuMuPlayer"
            vmm_exe = mumu_root / "nx_device" / "12.0" / "hypervisor" / "MuMuVMMManage.exe"
            vmm_exe.parent.mkdir(parents=True)
            vmm_exe.write_bytes(b"MZ")

            vm_one = mumu_root / "vms" / "MuMuPlayerGlobal-12.0-1"
            vm_two = mumu_root / "vms" / "MuMuPlayerGlobal-15.0-0"
            vm_one.mkdir(parents=True)
            vm_two.mkdir(parents=True)
            (vm_one / "data.vdi").write_bytes(b"1" * (2 * 1024 * 1024))
            (vm_two / "data.vdi").write_bytes(b"2" * (4 * 1024 * 1024))

            with maintenance.CONFIG_LOCK:
                maintenance.CONFIG["mumu"]["install_path"] = str(mumu_root)

            def fake_sub_run(cmd, **kwargs):
                self.assertIn("creationflags", kwargs)
                vdi_arg = Path(cmd[3])
                vdi_arg.write_bytes(b"2" * (1 * 1024 * 1024))
                return SimpleNamespace(returncode=0, stdout="", stderr="")

            with patch.object(maintenance.psutil, "process_iter", return_value=[]), patch.object(
                maintenance, "_is_vdi_file_locked", return_value=False
            ), patch.object(maintenance.subprocess, "run", side_effect=fake_sub_run) as mock_run, patch.object(
                maintenance, "add_event"
            ) as mock_event:
                res = maintenance.compact_stopped_mumu_vdis(trigger="scheduled")

            self.assertTrue(res["ok"])
            self.assertEqual(res["compacted_count"], 2)
            self.assertEqual(res["skipped_count"], 0)
            self.assertEqual(res["error_count"], 0)
            self.assertEqual(res["total_freed_mb"], 4.0)
            self.assertEqual(mock_run.call_count, 2)
            by_name = {v["vm_name"]: v for v in res["vms"]}
            self.assertEqual(by_name["MuMuPlayerGlobal-12.0-1"]["status"], "compacted")
            self.assertEqual(by_name["MuMuPlayerGlobal-15.0-0"]["status"], "compacted")
            mock_event.assert_called_once()
            self.assertEqual(mock_event.call_args[0][0], "clean")

    def test_compact_stopped_mumu_vdis_logs_warning_on_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            mumu_root = Path(tmpdir) / "MuMuPlayer"
            vmm_exe = mumu_root / "nx_device" / "12.0" / "hypervisor" / "MuMuVMMManage.exe"
            vmm_exe.parent.mkdir(parents=True)
            vmm_exe.write_bytes(b"MZ")

            vm_offline = mumu_root / "vms" / "MuMuPlayerGlobal-15.0-0"
            vm_offline.mkdir(parents=True)
            (vm_offline / "data.vdi").write_bytes(b"2" * (4 * 1024 * 1024))

            with maintenance.CONFIG_LOCK:
                maintenance.CONFIG["mumu"]["install_path"] = str(mumu_root)

            failed_proc = SimpleNamespace(returncode=1, stdout="", stderr="VBoxManage error")
            with patch.object(maintenance.psutil, "process_iter", return_value=[]), patch.object(
                maintenance, "_is_vdi_file_locked", return_value=False
            ), patch.object(maintenance.subprocess, "run", return_value=failed_proc), patch.object(
                maintenance, "add_event"
            ) as mock_event:
                res = maintenance.compact_stopped_mumu_vdis(trigger="manual")

            self.assertFalse(res["ok"])
            self.assertEqual(res["compacted_count"], 0)
            self.assertEqual(res["error_count"], 1)
            self.assertEqual(res["vms"][0]["status"], "error")
            mock_event.assert_called_once()
            self.assertEqual(mock_event.call_args[0][0], "warning")
            self.assertIn("1 errors", mock_event.call_args[0][1])

    async def test_discord_clean_modes_and_notifier_toggle(self) -> None:
        self.assertEqual(discord_notifier.EVENT_TOGGLE_MAP["auto_clean"], "notify_on_auto_clean")
        self.assertIn("auto_clean", discord_notifier.EVENT_ICON_SHORTCODES)
        self.assertIn("notify_on_auto_clean", DEFAULT_CONFIG["alerts"])

        with patch.object(discord_bot, "get_current_lang", return_value="dual"), patch.object(
            discord_bot,
            "deep_clean_preview",
            return_value=[
                {
                    "name": "npm Cache",
                    "source": "builtin",
                    "size_mb": 42.5,
                    "file_count": 120,
                    "enabled": True,
                }
            ],
        ):
            preview_payload, _ = await discord_bot._execute_command_action("clean", {"mode": "preview"})
        self.assertIn("npm Cache", preview_payload["embeds"][0]["description"])
        self.assertIsNone(_EMOJI_RE.search(json.dumps(preview_payload)))

        with patch.object(discord_bot, "get_current_lang", return_value="dual"), patch.object(
            discord_bot,
            "deep_clean_execute",
            return_value={
                "total_freed_mb": 55.2,
                "total_deleted": 34,
                "details": [{"name": "User Temp", "freed_mb": 55.2, "deleted": 34}],
            },
        ):
            exec_payload, _ = await discord_bot._execute_command_action("clean", {"mode": "execute"})
        self.assertIn("55.2 MB", exec_payload["embeds"][0]["fields"][0]["value"])

        with patch.object(discord_bot, "get_current_lang", return_value="dual"), patch.object(
            discord_bot,
            "compact_stopped_mumu_vdis",
            return_value={
                "ok": True,
                "total_freed_mb": 120.0,
                "compacted_count": 1,
                "skipped_count": 1,
                "error_count": 0,
                "vms": [
                    {
                        "vm_name": "MuMuPlayerGlobal-15.0-0",
                        "status": "compacted",
                        "before_mb": 500.0,
                        "after_mb": 380.0,
                        "freed_mb": 120.0,
                    }
                ],
            },
        ):
            vdi_payload, _ = await discord_bot._execute_command_action("clean", {"mode": "compact_vdi"})
        self.assertIn("MuMuPlayerGlobal-15.0-0", vdi_payload["embeds"][0]["description"])

        with patch.object(discord_bot, "get_current_lang", return_value="dual"), patch.object(
            maintenance, "save_config"
        ), patch.object(
            discord_bot, "refresh_bridge_console", new_callable=AsyncMock, return_value={"ok": True}
        ):
            off_payload, _ = await discord_bot._execute_command_action("clean", {"mode": "auto_off"})
            self.assertIn("OFF", off_payload["embeds"][0]["title"])
            self.assertFalse(maintenance.CONFIG["maintenance"]["auto_deep_clean_enabled"])

            on_payload, _ = await discord_bot._execute_command_action("clean", {"mode": "auto_on"})
            self.assertIn("ON", on_payload["embeds"][0]["title"])
            self.assertTrue(maintenance.CONFIG["maintenance"]["auto_deep_clean_enabled"])

    async def test_rest_deep_clean_custom_targets_validation_and_status(self) -> None:
        with patch.object(auth_mod, "is_auth_enabled", return_value=False), patch.object(
            maintenance, "save_config"
        ):
            st_status, body_status = await _call_asgi("GET", "/api/deep-clean/status")
            self.assertEqual(st_status, 200)
            self.assertIn("auto_deep_clean_enabled", body_status)

            st_bad, body_bad = await _call_asgi(
                "POST",
                "/api/deep-clean/custom-targets",
                body={"name": "BadTarget", "path": r"C:\Windows\System32"},
            )
            self.assertEqual(st_bad, 400)
            self.assertIn("error", body_bad)

            with tempfile.TemporaryDirectory() as tmpdir:
                valid_dir = Path(tmpdir) / "MyApp" / "Cache"
                valid_dir.mkdir(parents=True)
                st_add, body_add = await _call_asgi(
                    "POST",
                    "/api/deep-clean/custom-targets",
                    body={"name": "MyCustomApp", "path": str(valid_dir), "max_age_days": 7},
                )
                self.assertEqual(st_add, 200)
                self.assertTrue(body_add["ok"])
                self.assertEqual(body_add["target"]["name"], "MyCustomApp")

                st_del, body_del = await _call_asgi("DELETE", "/api/deep-clean/custom-targets/MyCustomApp")
                self.assertEqual(st_del, 200)
                self.assertTrue(body_del["ok"])


class _FakeProc:
    def __init__(self, name: str, cmdline: list[str] | None = None) -> None:
        self.info = {"name": name, "cmdline": cmdline or []}


def _fake_iter(names: list[str]):
    def _inner(_attrs: list[str] | None = None):
        return [_FakeProc(n) for n in names]

    return _inner


class TestGatedCleanupTargets(unittest.TestCase):
    def setUp(self) -> None:
        self._orig_maint = copy.deepcopy(maintenance.CONFIG.get("maintenance", {}))
        with maintenance.CONFIG_LOCK:
            maintenance.CONFIG.setdefault("maintenance", {})["auto_discovery_enabled"] = False
            maintenance.CONFIG["maintenance"]["disabled_clean_targets"] = []
            maintenance.CONFIG["maintenance"]["custom_clean_targets"] = []
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name)

    def tearDown(self) -> None:
        with maintenance.CONFIG_LOCK:
            maintenance.CONFIG["maintenance"] = copy.deepcopy(self._orig_maint)
        self._tmp.cleanup()

    def _target(self, name: str) -> dict:
        return next(t for t in maintenance.DEEP_CLEAN_TARGETS if t["name"] == name)

    def test_new_targets_present_with_expected_paths(self) -> None:
        local = os.path.expandvars(r"%LOCALAPPDATA%")
        expected = {
            "NVIDIA DX Shader Cache": os.path.join(local, "NVIDIA", "DXCache"),
            "NVIDIA GL Shader Cache": os.path.join(local, "NVIDIA", "GLCache"),
            "Roblox Asset Cache": os.path.join(local, "Roblox", "rbx-storage"),
            "Roblox Downloads": os.path.join(local, "Roblox", "Downloads"),
            "LINE Render Cache": os.path.join(local, "LINE", "Cache"),
        }
        for name, path in expected.items():
            self.assertEqual(os.path.normcase(self._target(name)["path"]), os.path.normcase(path))
        self.assertEqual(self._target("Roblox Asset Cache")["blocking_processes"], "roblox")
        self.assertEqual(self._target("LINE Render Cache")["blocking_processes"], "line")
        all_paths = " ".join(t["path"].lower() for t in maintenance.DEEP_CLEAN_TARGETS)
        self.assertNotIn("programdata\\nvidia corporation", all_paths)
        self.assertNotIn("roblox\\versions", all_paths)
        self.assertNotIn("mumu", all_paths)

    def _run_execute(self, targets: list[dict], procs: list[str]) -> dict:
        with patch.object(maintenance, "DEEP_CLEAN_TARGETS", targets), patch.object(
            maintenance, "_is_safe_clean_path", return_value=True
        ), patch.object(maintenance.psutil, "process_iter", side_effect=_fake_iter(procs)), patch.object(
            maintenance.subprocess, "run"
        ), patch.object(maintenance, "add_event"):
            return maintenance.deep_clean_execute(targets=None, trigger="manual")

    def _roblox_targets(self) -> tuple[list[dict], Path]:
        store = self.base / "Roblox" / "rbx-storage"
        (store / "ab").mkdir(parents=True)
        (store / "ab" / "asset.bin").write_bytes(b"x" * 64)
        target = dict(self._target("Roblox Asset Cache"))
        target["path"] = str(store)
        return [target], store

    def test_roblox_gate_skips_when_running(self) -> None:
        targets, store = self._roblox_targets()
        res = self._run_execute(targets, ["RobloxPlayerBeta.exe", "explorer.exe"])
        detail = next(d for d in res["details"] if d["name"] == "Roblox Asset Cache")
        self.assertTrue(detail["skipped"])
        self.assertIn("robloxplayerbeta.exe", detail["skip_reason"])
        self.assertTrue((store / "ab" / "asset.bin").exists())

    def test_roblox_gate_proceeds_when_closed(self) -> None:
        targets, store = self._roblox_targets()
        res = self._run_execute(targets, ["explorer.exe"])
        detail = next(d for d in res["details"] if d["name"] == "Roblox Asset Cache")
        self.assertFalse(detail.get("skipped", False))
        self.assertEqual(detail["deleted"], 1)
        self.assertTrue(store.exists())
        self.assertFalse((store / "ab" / "asset.bin").exists())

    def _line_layout(self) -> tuple[list[dict], Path]:
        line = self.base / "LINE"
        cache = line / "Cache"
        for sub in ("qmlcache", "qtpipelinecache-x86_64-little_endian-llp64", "3f9a1c2e7b"):
            (cache / sub).mkdir(parents=True)
            (cache / sub / "blob.dat").write_bytes(b"y" * 32)
        (cache / "dinfo.bin").write_bytes(b"d")
        (cache / "uinfo.bin").write_bytes(b"u")
        (line / "Data").mkdir()
        (line / "Data" / "chat.db").write_bytes(b"c")
        target = dict(self._target("LINE Render Cache"))
        target["path"] = str(cache)
        return [target], line

    def test_line_gate_skips_when_running(self) -> None:
        targets, line = self._line_layout()
        res = self._run_execute(targets, ["LINE.exe"])
        detail = next(d for d in res["details"] if d["name"] == "LINE Render Cache")
        self.assertTrue(detail["skipped"])
        self.assertTrue((line / "Cache" / "qmlcache" / "blob.dat").exists())

    def test_line_only_render_subfolders_cleaned(self) -> None:
        targets, line = self._line_layout()
        res = self._run_execute(targets, [])
        detail = next(d for d in res["details"] if d["name"] == "LINE Render Cache")
        self.assertEqual(detail["deleted"], 2)
        cache = line / "Cache"
        self.assertFalse((cache / "qmlcache" / "blob.dat").exists())
        self.assertFalse((cache / "qtpipelinecache-x86_64-little_endian-llp64" / "blob.dat").exists())
        self.assertTrue((cache / "qmlcache").is_dir())
        self.assertTrue((cache / "dinfo.bin").exists())
        self.assertTrue((cache / "uinfo.bin").exists())
        self.assertTrue((cache / "3f9a1c2e7b" / "blob.dat").exists())
        self.assertTrue((line / "Data" / "chat.db").exists())

    def test_discovery_never_sweeps_line(self) -> None:
        line_gpu = self.base / "LINE" / "Data" / "GPUCache"
        line_gpu.mkdir(parents=True)
        (line_gpu / "data_0").write_bytes(b"z" * 2048)
        with patch.dict(os.environ, {"LOCALAPPDATA": str(self.base)}):
            found = maintenance.discover_dynamic_cache_targets(roots=[str(self.base)], min_mb=0, excludes=[])
        self.assertFalse(any("line" in item["path"].lower() for item in found))


class TestComponentStoreCleanup(unittest.TestCase):
    def _run(self, procs: list[str], reboot: bool = False) -> tuple[dict, object]:
        def _open_key(_hive: object, sub_key: str, *_a: object) -> object:
            if reboot and "RebootPending" in sub_key:
                return object()
            raise FileNotFoundError(sub_key)

        with patch.object(maintenance.winreg, "OpenKey", side_effect=_open_key), patch.object(
            maintenance.winreg, "CloseKey"
        ), patch.object(maintenance.psutil, "process_iter", side_effect=_fake_iter(procs)), patch.object(
            maintenance.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout="done", stderr="")
        ) as run_mock, patch.object(maintenance, "add_event"):
            return maintenance.run_component_store_cleanup("manual"), run_mock

    def test_skips_on_pending_reboot(self) -> None:
        res, run_mock = self._run([], reboot=True)
        self.assertTrue(res["skipped"])
        self.assertIn("reboot", res["skip_reason"].lower())
        run_mock.assert_not_called()

    def test_skips_when_tiworker_running(self) -> None:
        res, run_mock = self._run(["TiWorker.exe"])
        self.assertTrue(res["skipped"])
        self.assertIn("tiworker.exe", res["skip_reason"])
        run_mock.assert_not_called()

    def test_skips_when_mumu_running(self) -> None:
        res, run_mock = self._run(["MuMuVMMHeadless.exe"])
        self.assertTrue(res["skipped"])
        self.assertIn("MuMu", res["skip_reason"])
        run_mock.assert_not_called()

    def test_skips_when_dism_running(self) -> None:
        res, run_mock = self._run(["dism.exe"])
        self.assertTrue(res["skipped"])
        run_mock.assert_not_called()

    def test_runs_without_resetbase(self) -> None:
        res, run_mock = self._run([])
        self.assertTrue(res["ok"])
        run_mock.assert_called_once()
        cmd = run_mock.call_args.args[0]
        self.assertIn("/StartComponentCleanup", cmd)
        self.assertFalse(any("resetbase" in str(p).lower() for p in cmd))
        self.assertEqual(run_mock.call_args.kwargs["timeout"], 1800)

    def test_non_manual_trigger_refused(self) -> None:
        with patch.object(maintenance.subprocess, "run") as run_mock:
            res = maintenance.run_component_store_cleanup("scheduled")
        self.assertTrue(res["skipped"])
        run_mock.assert_not_called()

    def test_auto_loop_never_calls_dism(self) -> None:
        with patch.object(maintenance, "run_component_store_cleanup") as dism_mock, patch.object(
            maintenance, "deep_clean_execute", return_value={"total_freed_mb": 0.0, "total_deleted": 0, "details": []}
        ), patch.object(
            maintenance, "compact_stopped_mumu_vdis", return_value={"ok": True, "total_freed_mb": 0.0}
        ), patch.object(maintenance, "_emit_auto_clean_notification"), patch.object(
            maintenance.psutil, "disk_usage", return_value=SimpleNamespace(free=0)
        ):
            try:
                maintenance.run_scheduled_auto_clean()
            except Exception:
                pass
            try:
                maintenance.evaluate_threshold_auto_clean(now_ts=time.time() + 10**9)
            except Exception:
                pass
        dism_mock.assert_not_called()
        src = Path(maintenance.__file__).read_text(encoding="utf-8")
        loop_src = src[src.index("async def maintenance_loop"):]
        self.assertNotIn("component_store_cleanup", loop_src)


class TestComponentCleanupRoutes(unittest.IsolatedAsyncioTestCase):
    async def test_routes_require_auth(self) -> None:
        with patch.object(auth_mod, "is_auth_enabled", return_value=True), patch.object(
            maintenance.subprocess, "run"
        ) as run_mock:
            st_prev, _ = await _call_asgi("GET", "/api/deep-clean/component-cleanup/preview")
            st_run, _ = await _call_asgi("POST", "/api/deep-clean/component-cleanup/run", body={})
        self.assertEqual(st_prev, 401)
        self.assertEqual(st_run, 401)
        run_mock.assert_not_called()

    async def test_preview_and_run_report_skip(self) -> None:
        reason = "All MuMu VMs must be offline before component store cleanup"
        with patch.object(auth_mod, "is_auth_enabled", return_value=False), patch.object(
            maintenance, "get_component_cleanup_skip_reason", return_value=reason
        ), patch.object(maintenance.subprocess, "run") as run_mock, patch.object(maintenance, "add_event"):
            st_prev, body_prev = await _call_asgi("GET", "/api/deep-clean/component-cleanup/preview")
            st_run, body_run = await _call_asgi("POST", "/api/deep-clean/component-cleanup/run", body={})
        self.assertEqual(st_prev, 200)
        self.assertIsNone(body_prev["size_mb"])
        self.assertEqual(body_prev["skip_reason"], reason)
        self.assertEqual(st_run, 200)
        self.assertTrue(body_run["skipped"])
        self.assertEqual(body_run["trigger"], "manual")
        run_mock.assert_not_called()

    async def test_run_starts_background_task_when_safe(self) -> None:
        mock_result = {
            "name": "Windows Component Store Cleanup",
            "trigger": "manual",
            "timestamp": "2026-12-04 10:15:00",
            "ok": True,
            "skipped": False,
            "return_code": 0,
        }
        with patch.object(auth_mod, "is_auth_enabled", return_value=False), patch.object(
            maintenance, "get_component_cleanup_skip_reason", return_value=None
        ), patch.object(
            maintenance, "run_component_store_cleanup", return_value=mock_result
        ), patch(
            "backend.api.routes.broadcast_event", new_callable=unittest.mock.AsyncMock
        ) as bcast_mock:
            st_run, body_run = await _call_asgi("POST", "/api/deep-clean/component-cleanup/run", body={})
            await asyncio.sleep(0.05)
        self.assertEqual(st_run, 202)
        self.assertTrue(body_run["started"])
        self.assertFalse(body_run["skipped"])
        types_sent = [call.args[0]["type"] for call in bcast_mock.await_args_list]
        self.assertIn("component_cleanup_started", types_sent)
        self.assertIn("component_cleanup_result", types_sent)

    def test_execute_rechecks_running_processes_per_target(self) -> None:
        preview_items = [
            {
                "name": "Roblox Asset Cache",
                "path": r"C:\Users\test\AppData\Local\Roblox\rbx-storage",
                "file_count": 1,
                "size_mb": 1.0,
                "blocking_processes": "roblox",
                "source": "builtin",
                "enabled": True,
            },
            {
                "name": "LINE Render Cache",
                "path": r"C:\Users\test\AppData\Local\LINE\Cache",
                "file_count": 1,
                "size_mb": 1.0,
                "blocking_processes": "line",
                "subdir_filter": "line_render",
                "source": "builtin",
                "enabled": True,
            },
        ]
        with patch.object(maintenance, "deep_clean_preview", return_value=preview_items), patch.object(
            maintenance, "_is_safe_clean_path", return_value=True
        ), patch.object(
            maintenance, "_running_process_names", side_effect=[set(), {"line.exe"}]
        ), patch.object(
            maintenance.os.path, "exists", return_value=False
        ), patch.object(
            maintenance.os.path, "isfile", return_value=False
        ), patch.object(
            maintenance, "add_event"
        ):
            res = maintenance.deep_clean_execute(trigger="manual")
        by_name = {d["name"]: d for d in res["details"]}
        self.assertFalse(by_name["Roblox Asset Cache"].get("skipped", False))
        self.assertTrue(by_name["LINE Render Cache"].get("skipped", False))
        self.assertIn("line.exe", by_name["LINE Render Cache"]["skip_reason"])


class TestShadowCopyCleanup(unittest.TestCase):
    def test_parse_vss_storage_mb(self) -> None:
        self.assertEqual(
            maintenance._parse_vss_storage_mb("Used Shadow Copy Storage space: 4.5 GB (1%)"),
            4608.0,
        )
        self.assertEqual(
            maintenance._parse_vss_storage_mb("Used Shadow Copy Storage space: 512.3 MB"),
            512.3,
        )
        self.assertEqual(
            maintenance._parse_vss_storage_mb("Used Shadow Copy Storage space: 2048 KB"),
            2.0,
        )
        self.assertEqual(
            maintenance._parse_vss_storage_mb("Used Shadow Copy Storage space: 1,048,576 B"),
            1.0,
        )
        self.assertEqual(
            maintenance._parse_vss_storage_mb("Used Shadow Copy Storage space: 1 TB"),
            1048576.0,
        )
        self.assertEqual(maintenance._parse_vss_storage_mb("No items found"), 0.0)
        self.assertEqual(maintenance._parse_vss_storage_mb(""), 0.0)

    def test_preview_parses_storage_and_count(self) -> None:
        storage_proc = SimpleNamespace(
            returncode=0,
            stdout="Used Shadow Copy Storage space: 2.5 GB (2%)\n",
            stderr="",
        )
        shadows_proc = SimpleNamespace(
            returncode=0,
            stdout="Shadow Copy ID: {111}\nShadow Copy ID: {222}\n",
            stderr="",
        )
        with patch.object(maintenance, "_running_process_names", return_value=set()), patch.object(
            maintenance.subprocess, "run", side_effect=[storage_proc, shadows_proc]
        ):
            preview = maintenance.shadow_copy_preview()
        self.assertEqual(preview["used_mb"], 2560.0)
        self.assertEqual(preview["used_gb"], 2.5)
        self.assertEqual(preview["shadow_count"], 2)
        self.assertIsNone(preview["skip_reason"])
        self.assertTrue(preview["manual_only"])

    def test_preview_handles_access_denied(self) -> None:
        denied_proc = SimpleNamespace(returncode=1, stdout="", stderr="Error: Access is denied.\n")
        with patch.object(maintenance, "_running_process_names", return_value=set()), patch.object(
            maintenance.subprocess, "run", side_effect=[denied_proc, denied_proc]
        ):
            preview = maintenance.shadow_copy_preview()
        self.assertEqual(preview["used_mb"], 0.0)
        self.assertEqual(preview["shadow_count"], 0)
        self.assertEqual(preview["skip_reason"], "Administrator privileges required for vssadmin")

    def test_non_manual_trigger_refused(self) -> None:
        with patch.object(maintenance.subprocess, "run") as run_mock:
            res = maintenance.run_shadow_copy_cleanup("scheduled")
        self.assertFalse(res["ok"])
        self.assertTrue(res["skipped"])
        run_mock.assert_not_called()

    def test_skips_when_tiworker_or_vssadmin_running(self) -> None:
        for proc_name in ("TiWorker.exe", "vssadmin.exe"):
            with patch.object(
                maintenance, "_running_process_names", return_value={proc_name.lower()}
            ), patch.object(maintenance.subprocess, "run") as run_mock, patch.object(
                maintenance, "add_event"
            ):
                res = maintenance.run_shadow_copy_cleanup("manual")
            self.assertTrue(res["ok"])
            self.assertTrue(res["skipped"])
            self.assertIn(proc_name.lower(), res["skip_reason"])
            run_mock.assert_not_called()

    def test_noop_when_no_shadows_present(self) -> None:
        empty_preview = {
            "name": "System Restore & Shadow Copies",
            "used_mb": 0.0,
            "shadow_count": 0,
            "skip_reason": None,
        }
        with patch.object(maintenance, "_running_process_names", return_value=set()), patch.object(
            maintenance, "shadow_copy_preview", return_value=empty_preview
        ), patch.object(maintenance.subprocess, "run") as run_mock:
            res = maintenance.run_shadow_copy_cleanup("manual")
        self.assertTrue(res["ok"])
        self.assertFalse(res["skipped"])
        self.assertEqual(res["freed_mb"], 0.0)
        self.assertEqual(res["deleted_count"], 0)
        run_mock.assert_not_called()

    def test_run_success_computes_freed_mb_and_deleted_count(self) -> None:
        before = {"used_mb": 3072.0, "shadow_count": 3}
        after = {"used_mb": 0.0, "shadow_count": 0}
        delete_proc = SimpleNamespace(returncode=0, stdout="Successfully deleted", stderr="")
        with patch.object(maintenance, "_running_process_names", return_value=set()), patch.object(
            maintenance, "shadow_copy_preview", side_effect=[before, after]
        ), patch.object(
            maintenance.subprocess, "run", return_value=delete_proc
        ) as run_mock, patch.object(maintenance, "add_event"):
            res = maintenance.run_shadow_copy_cleanup("manual")
        self.assertTrue(res["ok"])
        self.assertFalse(res["skipped"])
        self.assertEqual(res["freed_mb"], 3072.0)
        self.assertEqual(res["deleted_count"], 3)
        self.assertEqual(res["return_code"], 0)
        cmd = run_mock.call_args.args[0]
        self.assertEqual(tuple(cmd), maintenance._SHADOW_CLEANUP_COMMAND)
        self.assertEqual(run_mock.call_args.kwargs["timeout"], 120)

    def test_auto_loop_never_calls_shadow_cleanup(self) -> None:
        with patch.object(maintenance, "run_shadow_copy_cleanup") as shadow_mock, patch.object(
            maintenance, "deep_clean_execute", return_value={"total_freed_mb": 0.0, "total_deleted": 0, "details": []}
        ), patch.object(
            maintenance, "compact_stopped_mumu_vdis", return_value={"ok": True, "total_freed_mb": 0.0}
        ), patch.object(maintenance, "_emit_auto_clean_notification"), patch.object(
            maintenance.psutil, "disk_usage", return_value=SimpleNamespace(free=0)
        ):
            try:
                maintenance.run_scheduled_auto_clean()
            except Exception:
                pass
            try:
                maintenance.evaluate_threshold_auto_clean(now_ts=time.time() + 10**9)
            except Exception:
                pass
        shadow_mock.assert_not_called()
        src = Path(maintenance.__file__).read_text(encoding="utf-8")
        loop_src = src[src.index("async def maintenance_loop"):]
        self.assertNotIn("shadow_copy_cleanup", loop_src)


class TestShadowCopyRoutes(unittest.IsolatedAsyncioTestCase):
    async def test_routes_require_auth(self) -> None:
        with patch.object(auth_mod, "is_auth_enabled", return_value=True), patch.object(
            maintenance.subprocess, "run"
        ) as run_mock:
            st_prev, _ = await _call_asgi("GET", "/api/deep-clean/shadow-cleanup/preview")
            st_run, _ = await _call_asgi("POST", "/api/deep-clean/shadow-cleanup/run", body={})
        self.assertEqual(st_prev, 401)
        self.assertEqual(st_run, 401)
        run_mock.assert_not_called()

    async def test_preview_and_run_broadcast_result(self) -> None:
        mock_preview = {
            "name": "System Restore & Shadow Copies",
            "category": "System",
            "description": "Delete Volume Shadow Copies on C: (manual only)",
            "used_mb": 1024.0,
            "used_gb": 1.0,
            "shadow_count": 2,
            "manual_only": True,
            "running": False,
            "skip_reason": None,
        }
        mock_result = {
            "name": "System Restore & Shadow Copies",
            "trigger": "manual",
            "timestamp": "2026-12-07 00:37:00",
            "ok": True,
            "skipped": False,
            "freed_mb": 1024.0,
            "deleted_count": 2,
            "return_code": 0,
        }
        with patch.object(auth_mod, "is_auth_enabled", return_value=False), patch(
            "backend.api.routes.shadow_copy_preview", return_value=mock_preview
        ), patch(
            "backend.api.routes.run_shadow_copy_cleanup_async",
            new_callable=unittest.mock.AsyncMock,
            return_value=mock_result,
        ), patch(
            "backend.api.routes.broadcast_event", new_callable=unittest.mock.AsyncMock
        ) as bcast_mock:
            st_prev, body_prev = await _call_asgi("GET", "/api/deep-clean/shadow-cleanup/preview")
            st_run, body_run = await _call_asgi("POST", "/api/deep-clean/shadow-cleanup/run", body={})
        self.assertEqual(st_prev, 200)
        self.assertEqual(body_prev["used_mb"], 1024.0)
        self.assertEqual(body_prev["shadow_count"], 2)
        self.assertEqual(st_run, 200)
        self.assertEqual(body_run["freed_mb"], 1024.0)
        self.assertEqual(body_run["deleted_count"], 2)
        bcast_mock.assert_awaited_once_with({"type": "shadow_cleanup_result", "data": mock_result})


if __name__ == "__main__":
    unittest.main()
