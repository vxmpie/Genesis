import asyncio
import json
import time
import unittest
from datetime import datetime
from unittest.mock import patch

from backend.api.routes import api_spts_status
from backend.services.discord_bot import build_spts_payload
from backend.services.spts_telemetry import (
    evaluate_spts_transitions,
    get_spts_telemetry_status,
    normalize_spts_snapshot,
    poll_spts_telemetry_once,
    reset_spts_telemetry_state,
)


def _sample_raw_diag(
    ts_str: str | None = None,
    active_mode: str = "Train BT",
    main_quest_no: int = 12,
    rank_name: str = "Superhuman",
    rate_status: str = "OK",
    place_version: int = 1042,
) -> dict:
    if ts_str is None:
        ts_str = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    return {
        "app": "SPTS",
        "version": "v5.2",
        "commit": "abc1234",
        "timestamp": ts_str,
        "placeId": 2202352383,
        "stats": {
            "FS": 1_500_000_000,
            "BT": 2_400_000_000,
            "PP": 950_000_000,
            "JF": 120_000,
            "MS": 85_000,
            "TP": 4_850_000_000,
            "Tokens": 12_500,
            "Shards": 340,
            "Reputation": 500,
            "Rank": rank_name,
            "MainQuestNo": main_quest_no,
        },
        "rankName": rank_name,
        "nextQuestSummary": "#13: BT 2.40B/5.00B",
        "trainingEta": {"stat": "BT", "etaSec": 3720, "questNo": 13},
        "rates": {"BT": 1_250_000.0, "FS": 0.0},
        "activeMode": active_mode,
        "doing": "Training BT",
        "currentZone": "Lava Pit",
        "deaths": 2,
        "griefDeaths": 1,
        "mobKills": 45,
        "hpPct": 98.4,
        "isDead": False,
        "updateGuard": {"paused": False, "placeVersion": place_version, "info": "OK"},
        "btLadder": {"active": True, "overclock": True, "tier": "Lava Pit"},
        "rateHealth": {
            "status": rate_status,
            "stat": "BT",
            "currentRatePerSec": 1_250_000.0 if rate_status == "OK" else 0.0,
            "peakRatePerSec": 1_300_000.0,
            "ratioPct": 96.2 if rate_status == "OK" else 0.0,
            "stalledSec": 0 if rate_status == "OK" else 310,
            "reason": "Healthy" if rate_status == "OK" else "BT rate 0.0% of 10m peak for 310s",
        },
        "presenceAura": {"active": True, "name": "Void Aura", "bonusText": "2.5x"},
        "tokenRoi": {"bestStat": "BT", "roiPct": 14.2},
        "perf": {"fps": 58, "ramMB": 742.5},
        "recentActions": [
            {"t": "01:00:01", "tag": "TRAIN", "detail": "Action 1"},
            {"t": "01:00:02", "tag": "TRAIN", "detail": "Action 2"},
            {"t": "01:00:03", "tag": "TRAIN", "detail": "Action 3"},
            {"t": "01:00:04", "tag": "TRAIN", "detail": "Action 4"},
            {"t": "01:00:05", "tag": "TRAIN", "detail": "Action 5"},
            {"t": "01:00:06", "tag": "WATCHDOG", "detail": "Action 6"},
        ],
    }


# --- SPTS Telemetry Service & Integration Tests ---
class TestSptsTelemetry(unittest.TestCase):
    def setUp(self) -> None:
        reset_spts_telemetry_state()

    def tearDown(self) -> None:
        reset_spts_telemetry_state()

    def test_normalize_snapshot_and_stale_detection(self) -> None:
        now = time.time()
        fresh_ts = datetime.fromtimestamp(now - 30).strftime("%Y-%m-%d %H:%M:%S")
        fresh = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=fresh_ts),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            instance_index=1,
            pulled_at=now,
            now_epoch=now,
        )
        self.assertFalse(fresh["is_stale"])
        self.assertLessEqual(fresh["stale_seconds"], 35)
        self.assertEqual(fresh["stats_formatted"]["BT"], "2.40B")
        self.assertEqual(fresh["bt_ladder"]["display"], "Overclock (Lava Pit)")
        self.assertEqual(fresh["presence_aura"]["display"], "Void Aura (2.5x)")
        self.assertEqual(fresh["token_roi"]["display"], "BT (+14.2%)")
        self.assertEqual(len(fresh["recent_actions"]), 5)
        self.assertEqual(fresh["recent_actions"][0]["detail"], "Action 6")

        stale_ts = datetime.fromtimestamp(now - 150).strftime("%Y-%m-%d %H:%M:%S")
        stale = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=stale_ts),
            serial="127.0.0.1:16384",
            pulled_at=now,
            now_epoch=now,
        )
        self.assertTrue(stale["is_stale"])
        self.assertGreater(stale["stale_seconds"], 120)

    def test_transition_alerts_and_cooldown_dedupe(self) -> None:
        now = 1_700_000_000.0
        ts_fresh = datetime.fromtimestamp(now - 10).strftime("%Y-%m-%d %H:%M:%S")

        # Initial baseline should emit 0 events
        snap_base = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=ts_fresh, active_mode="Train BT", main_quest_no=12, rank_name="Superhuman", rate_status="OK", place_version=1042),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now,
            now_epoch=now,
        )
        events_init = evaluate_spts_transitions(snap_base, roblox_running=True, now_epoch=now)
        self.assertEqual(events_init, [])

        # Transition: STALLED + stat switch + quest advance + rank up + updateGuard version change
        now2 = now + 30
        ts_fresh2 = datetime.fromtimestamp(now2 - 10).strftime("%Y-%m-%d %H:%M:%S")
        snap_changed = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=ts_fresh2, active_mode="Train PP", main_quest_no=13, rank_name="Godly", rate_status="STALLED", place_version=1043),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now2,
            now_epoch=now2,
        )
        events = evaluate_spts_transitions(snap_changed, roblox_running=True, now_epoch=now2)
        titles = [e.title for e in events]
        self.assertEqual(len(events), 5)
        self.assertTrue(any("Rate STALLED" in t for t in titles))
        self.assertTrue(any("Stat Switch" in t for t in titles))
        self.assertTrue(any("Main Quest Advance" in t for t in titles))
        self.assertTrue(any("Rank Up" in t for t in titles))
        self.assertTrue(any("Update Guard Version Change" in t for t in titles))

        # Re-evaluating same state or flipping back within cooldown should not re-emit
        now3 = now2 + 30
        snap_ok = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=ts_fresh2, active_mode="Train PP", main_quest_no=13, rank_name="Godly", rate_status="OK", place_version=1043),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now3,
            now_epoch=now3,
        )
        evaluate_spts_transitions(snap_ok, roblox_running=True, now_epoch=now3)
        events_dup = evaluate_spts_transitions(snap_changed, roblox_running=True, now_epoch=now3 + 10)
        self.assertEqual(events_dup, [])

    def test_stale_over_180s_while_roblox_running_emits_stall_alert(self) -> None:
        now = time.time()
        ts_fresh = datetime.fromtimestamp(now - 10).strftime("%Y-%m-%d %H:%M:%S")
        snap_ok = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=ts_fresh),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now,
            now_epoch=now,
        )
        self.assertEqual(evaluate_spts_transitions(snap_ok, roblox_running=True, now_epoch=now), [])

        now_late = now + 200
        snap_stale = normalize_spts_snapshot(
            _sample_raw_diag(ts_str=ts_fresh),
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now,
            now_epoch=now_late,
        )
        events = evaluate_spts_transitions(snap_stale, roblox_running=True, now_epoch=now_late)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].event_type, "spts_stall")
        self.assertEqual(events[0].severity, "critical")

    def test_api_spts_status_and_discord_embed(self) -> None:
        # Waiting state
        waiting_embed = build_spts_payload("en")
        self.assertIn("Waiting for SPTS snapshot", waiting_embed["embeds"][0]["description"])

        with (
            patch("backend.services.spts_telemetry.find_mumu_adb", return_value="adb.exe"),
            patch(
                "backend.services.spts_telemetry.get_mumu_instances",
                return_value=[{"index": 1, "name": "MuMu #1", "running": True, "adb_port": 16384, "roblox_running": True}],
            ),
            patch("backend.services.spts_telemetry._pull_diag_json_via_adb", return_value=_sample_raw_diag()),
            patch("backend.services.spts_telemetry.broadcast_payload_threadsafe"),
        ):
            status = poll_spts_telemetry_once()
            self.assertTrue(status["available"])
            self.assertEqual(status["active_serial"], "127.0.0.1:16384")

        payload = build_spts_payload("en")
        embed = payload["embeds"][0]
        field_names = {f["name"] for f in embed["fields"]}
        self.assertIn("Active Mode", field_names)
        self.assertIn("Current Zone", field_names)
        self.assertIn("Live Rate/hr", field_names)
        self.assertIn("Main Quest ETA", field_names)
        self.assertIn("Token ROI", field_names)
        self.assertIn("BT Overclock", field_names)
        self.assertIn("Presence Aura", field_names)
        self.assertIn("HP% / Deaths / FPS", field_names)
        self.assertIn("Rate Health", field_names)
        self.assertIn("Snapshot Age", field_names)

        resp = asyncio.run(api_spts_status())
        self.assertEqual(resp.status_code, 200)
        body = json.loads(resp.body.decode("utf-8"))
        self.assertTrue(body["available"])
        self.assertIn("snapshot", body)
        self.assertIn("instances", body)

    def test_v52_live_diag_schema_and_hourly_rates(self) -> None:
        now = time.time()
        fresh_ts = datetime.fromtimestamp(now - 5).strftime("%Y-%m-%d %H:%M:%S")
        raw_v52 = {
            "app": "SPTS",
            "version": "v5.2",
            "commit": "def5678",
            "timestamp": fresh_ts,
            "activeMode": "Train BT",
            "currentZone": "Iceberg",
            "rankName": "Cosmic",
            "stats": {"BT": 1.25e21, "Tokens": 500_000, "MainQuestNo": 42},
            "rates": {"BT": 4.01e20, "FS": 0},
            "rateHealth": {
                "status": "OK",
                "stat": "BT",
                "currentRatePerSec": 1.11e17,
                "peakRatePerSec": 1.20e17,
                "ratioPct": 92.5,
                "stalledSec": 0,
                "reason": "Healthy",
            },
            "btLadder": {
                "overclockState": "GATE-LOCKED",
                "currentStep": "[BT] Iceberg (x20) + C#3",
                "nextStep": "[BT] Tornado (x50) + C#3",
                "hpBtRatio": 0.42,
                "baselineRatePerSec": 9.5e16,
                "activeNetRatePerSec": 1.11e17,
                "text": "Gate locked at Iceberg",
            },
            "presenceAura": {
                "itemName": "Celestial Presence",
                "itemId": "aura_celestial_01",
                "primaryBonus": 25,
                "verified": True,
                "stat": "BT",
            },
            "tokenRoi": {
                "summaryText": "BT x256 (450K Tok | -12m 30s)",
                "stat": "BT",
                "nextPrice": 450_000,
                "nextMulti": 256,
                "etaSavedSec": 750,
                "currentTokens": 500_000,
                "canAfford": True,
            },
        }
        snap = normalize_spts_snapshot(
            raw_v52,
            serial="127.0.0.1:16384",
            instance_name="MuMu #1",
            pulled_at=now,
            now_epoch=now,
        )

        # Hourly rates must NOT be multiplied by 3600
        self.assertEqual(snap["rates_formatted"]["BT"], "401.0Qi/hr")
        self.assertEqual(snap["rates_formatted"]["FS"], "0/hr")
        # rateHealth.currentRatePerSec (1.11e17/s * 3600 = 3.996e20/hr -> 399.6Qi/hr)
        self.assertEqual(snap["live_rate_display"], "399.6Qi/hr")

        # BT Overclock v5.2
        self.assertTrue(snap["bt_ladder"]["active"])
        self.assertTrue(snap["bt_ladder"]["overclock"])
        self.assertEqual(snap["bt_ladder"]["overclock_state"], "GATE-LOCKED")
        self.assertEqual(snap["bt_ladder"]["display"], "GATE-LOCKED | [BT] Iceberg (x20) + C#3")

        # Presence Aura v5.2
        self.assertTrue(snap["presence_aura"]["active"])
        self.assertTrue(snap["presence_aura"]["verified"])
        self.assertEqual(snap["presence_aura"]["display"], "Celestial Presence (+25 BT)")

        # Token ROI v5.2
        self.assertEqual(snap["token_roi"]["best_stat"], "BT")
        self.assertTrue(snap["token_roi"]["can_afford"])
        self.assertEqual(snap["token_roi"]["display"], "BT x256 (450K Tok | -12m 30s)")

        # Fallback when rateHealth.currentRatePerSec is 0 -> falls back to hourly rates_formatted[BT]
        raw_v52_fallback = dict(raw_v52)
        raw_v52_fallback["rateHealth"] = {"status": "OK", "stat": "BT", "currentRatePerSec": 0.0}
        raw_v52_fallback["btLadder"] = {"overclockState": "ACTIVE", "currentStep": "[BT] Tornado (x50) + C#3"}
        raw_v52_fallback["presenceAura"] = {"itemName": "None", "verified": False}
        raw_v52_fallback["tokenRoi"] = {"stat": "PP", "nextPrice": 120_000, "etaSavedSec": 90}
        snap2 = normalize_spts_snapshot(raw_v52_fallback, pulled_at=now, now_epoch=now)
        self.assertEqual(snap2["live_rate_display"], "401.0Qi/hr")
        self.assertEqual(snap2["bt_ladder"]["display"], "ACTIVE | [BT] Tornado (x50) + C#3")
        self.assertEqual(snap2["presence_aura"]["display"], "None")
        self.assertEqual(snap2["token_roi"]["display"], "PP (120.0K Tok | -1m 30s)")


if __name__ == "__main__":
    unittest.main()
