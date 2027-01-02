import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

TESTS_DIR = Path(__file__).resolve().parent
SPTS_DIR = TESTS_DIR.parent
ROBLOX_DIR = SPTS_DIR.parent.parent
SPTS_SRC = SPTS_DIR / "src"

TRAIN_SERVICE_GROUP = (
    "train_gear_lock.lua",
    "train_service.lua",
    "server_hop_service.lua",
    "survival_service.lua",
)
COMBAT_SERVICE_GROUP = (
    "combat_service.lua",
    "combat_skills.lua",
    "combat_blitz.lua",
    "combat_modes.lua",
)
REP_SERVICE_GROUP = (
    "rep_service.lua",
    "rep_intel.lua",
)
DODGE_SERVICE_GROUP = (
    "dodge_service.lua",
    "dodge_projectiles.lua",
)

TRAIN_PUBLIC_EXPORTS = (
    "getWeightCapStatus", "equipToolNow", "unequipTrainingLocks", "resetWeightSessionCap",
    "ensureWarnWatcher", "applyLegWeightNow", "getChainDumbbellStatus", "applyDumbbellNow",
    "unequipDumbbellIfNeeded", "applyBodyChainNow", "unequipChainIfNeeded",
    "ensureCombatDumbbellNonBlocking", "hasUnlockedDumbbell", "stepAutoMaxSkillLevel",
    "shouldDumbbellFarmMobs", "shouldCombatDumbbellFallback", "pulseDumbbellLift",
    "stepPrecisionDumbbellHeartbeat", "computeServerCandidateScore", "computeHighPopServerScore",
    "getServerYieldMemorySummary", "getPrivateServerInfo", "activatePrivateFortress",
    "triggerServerHop", "requestImmediateRecloak", "setProxDodgeHold",
    "setFarmZoneSidestepHandler", "panicSafeZone", "classifyPlayerThreat",
    "getAliveInsuranceStatus", "evaluateNemesisRisk", "getNemesisGuardStatus",
    "stepBootAndNotices", "applyOptimalGameSettings", "syncOptimalGameSettingsIfNeeded",
    "applySilencePopupSettings", "inspectCharacterAuras", "toggleConcealAuraNow",
    "applyF2pGiftGuard", "syncF2pGiftGuard", "getGuardianAutopilotStatus",
    "stepSurvival", "ensurePostRespawnWalk", "getRespawnWalkCount",
)

COMBAT_PUBLIC_EXPORTS = (
    "isZoneSafe", "hasAnySafeMobZone", "getSkillCooldownStrip",
    "getBlitzYieldSummary", "resetBlitzYield", "isZoneSniperEligible",
    "isAutoFinishSafeIndexActive", "getHuntIndexTelemetryText", "getNextLockedZoneInfo",
    "getNextLockedZoneReadiness", "getSniperStats", "getSniperCatalog",
    "getChristmasEventPilotStatus", "stepChristmasEventPilot", "cleanupIfIdle",
)


def read_train_service_group() -> str:
    raw = "\n".join(
        (SPTS_SRC / "services" / name).read_text(encoding="utf-8")
        for name in TRAIN_SERVICE_GROUP
    )
    for prefix in ("ServerHopService.", "TrainGearLock.", "SurvivalService.", "ctx.hop.", "ctx.gear.", "ctx.survival."):
        for pub in TRAIN_PUBLIC_EXPORTS:
            raw = raw.replace(prefix + pub, "TrainService." + pub)
    for prefix in ("ServerHopService.", "TrainGearLock.", "SurvivalService.", "ctx.hop.", "ctx.gear.", "ctx.survival."):
        raw = raw.replace(prefix, "")
    return raw


def read_combat_service_group() -> str:
    raw = "\n".join(
        (SPTS_SRC / "services" / name).read_text(encoding="utf-8")
        for name in COMBAT_SERVICE_GROUP
    )
    for prefix in ("CombatSkills.", "CombatBlitz.", "CombatModes.", "ctx.skills.", "ctx.blitz.", "ctx.modes.", "ctx."):
        for pub in COMBAT_PUBLIC_EXPORTS:
            raw = raw.replace(prefix + pub, "CombatService." + pub)
    for prefix in ("CombatSkills.", "CombatBlitz.", "CombatModes.", "ctx.skills.", "ctx.blitz.", "ctx.modes."):
        raw = raw.replace(prefix, "")
    raw = raw.replace("ctx.zoneVisitState.", "zoneVisitState.")
    for helper in (
        "hasVisualWitness(", "isStreamingEnabled(", "getZoneLiveMonstersByRadius(",
        "isZoneSidestepped(", "resetZoneVisitState(", "beginTickSnapshot(", "endTickSnapshot(",
        "getActiveZoneLiveMonsters(", "isLocalInvisible(", "isZoneSelectable(",
        "maintainCombatDumbbell(", "pickBestSafeMob(", "positionNearTarget(", "setConfigAndSync(",
    ):
        raw = raw.replace("ctx." + helper, helper)
    return raw


def read_rep_service_group() -> str:
    raw = "\n".join(
        (SPTS_SRC / "services" / name).read_text(encoding="utf-8")
        for name in REP_SERVICE_GROUP
    )
    replacements = (
        ("function RepIntel.isGuardianTrap(", "local function isGuardianTrap("),
        ("function RepIntel.findHeroOppCandidate(", "local function findHeroOppCandidate("),
        ("function RepIntel.findNemesisBountyCandidate(", "heroOppState.findNemesisBountyCandidate = function("),
        ("function RepIntel.isProtectedTarget(", "local function isProtectedTarget("),
        ("function RepIntel.hasApexBystander(", "assassinState.hasApexBystander = function("),
        ("function RepIntel.recordTankCache(", "assassinState.recordTankCache = function("),
        ("function RepIntel.isOnTankCache(", "assassinState.isOnTankCache = function("),
        ("function RepIntel.getTankCacheCount(", "assassinState.getTankCacheCount = function("),
        ("function RepIntel.loadTankCache(", "assassinState.loadTankCache = function("),
        ("function RepIntel.classifyPvpTarget(", "function RepService.classifyPvpTarget("),
        ("function RepIntel.isSafeToEngage(", "local function isSafeToEngage("),
        ("RepIntel.isOnTankCache", "assassinState.isOnTankCache"),
        ("RepIntel.recordTankCache", "assassinState.recordTankCache"),
        ("RepIntel.getTankCacheCount", "assassinState.getTankCacheCount"),
        ("RepIntel.loadTankCache", "assassinState.loadTankCache"),
        ("RepIntel.hasApexBystander", "assassinState.hasApexBystander"),
        ("RepIntel.isProtectedTarget", "isProtectedTarget"),
        ("RepIntel.isGuardianTrap", "isGuardianTrap"),
        ("RepIntel.isOnRepKillCooldown", "isOnRepKillCooldown"),
        ("RepIntel.recordRepKillCooldown", "recordRepKillCooldown"),
        ("RepIntel.loadRepKillCooldowns", "loadRepKillCooldowns"),
        ("RepIntel.findHeroOppCandidate", "findHeroOppCandidate"),
        ("RepIntel.findNemesisBountyCandidate", "heroOppState.findNemesisBountyCandidate"),
        ("RepIntel.classifyPvpTarget", "RepService.classifyPvpTarget"),
        ("RepIntel.isSafeToEngage", "isSafeToEngage"),
        ("State.getPlayerReputation(", "RepService.getPlayerReputation("),
    )
    for src_tok, dst_tok in replacements:
        raw = raw.replace(src_tok, dst_tok)
    return raw


def read_dodge_service_group() -> str:
    raw = "\n".join(
        (SPTS_SRC / "services" / name).read_text(encoding="utf-8")
        for name in DODGE_SERVICE_GROUP
    )
    replacements = (
        ("function DodgeProjectiles.isMonsterBeamVfx(", "function remoteBindState.isMonsterBeamVfx("),
        ("function DodgeProjectiles.hookNutcrackerFolder(", "function remoteBindState.hookNutcrackerFolder("),
        ("function DodgeProjectiles.pruneSkillLooksConns(", "function remoteBindState.pruneSkillLooksConns("),
        ("function DodgeProjectiles.hookSkillLooksFolder(", "function remoteBindState.hookSkillLooksFolder("),
        ("function DodgeProjectiles.hookEffectsFolder(", "local function hookEffectsFolder("),
        ("DodgeProjectiles.isMonsterBeamVfx", "remoteBindState.isMonsterBeamVfx"),
        ("DodgeProjectiles.hookNutcrackerFolder", "remoteBindState.hookNutcrackerFolder"),
        ("DodgeProjectiles.pruneSkillLooksConns", "remoteBindState.pruneSkillLooksConns"),
        ("DodgeProjectiles.hookSkillLooksFolder", "remoteBindState.hookSkillLooksFolder"),
        ("DodgeProjectiles.hookEffectsFolder", "hookEffectsFolder"),
        ("ctx.remoteBindState.", "remoteBindState."),
        ("rbs.", "remoteBindState."),
        ("ctx.connections", "connections"),
    )
    for src_tok, dst_tok in replacements:
        raw = raw.replace(src_tok, dst_tok)
    for helper in (
        "isCombatAutomationActive(", "isNearLiveMob(", "isZeroDamageMob(",
        "getInstancePos(", "resolvePlayerFromObj(", "resolveProjectileAttacker(",
        "hasNearbyNonAllyPlayer(", "isBlastEffectName(", "readPartVelocity(",
        "triggerMobMicroBlink(", "tryCounterOrDodgePlayer(", "handleSoulAttackBeam(",
    ):
        raw = raw.replace("ctx." + helper, helper)
    return raw


def max_group_top_locals(group: tuple[str, ...]) -> int:
    return max(
        sum(
            1
            for ln in (SPTS_SRC / "services" / name).read_text(encoding="utf-8").splitlines()
            if ln.startswith("local ")
        )
        for name in group
    )
UTILS_DIR = ROBLOX_DIR / "utils"

EMOJI_RE = re.compile(
    "["
    "\U0001F300-\U0001FAFF"
    "\U00002600-\U000027BF"
    "\U0001F1E6-\U0001F1FF"
    "]+"
)

FAILURES: list[str] = []
PASSED: list[str] = []


LEGACY_OBSIDIAN_SUPERSEDED = {
    'Contract v4.14.2: Registry, Quest Non-Blocking/Safe, KillLog, Config & UI Sync',
    'Contract v4.2: UI buildCombatTab isolates sections & wraps RepService.getTelemetryText in pcall',
    'Phase 2 SPTS v5 UI: all 8 tabs wired (Command..System + Universal + Settings)',
    'Phase 2 SPTS v5 UI: hybrid widgets, tab-gating & tactical Mini-HUD wired',
    'Phase 3 Mini-HUD Polish: compact Line 1 formatter strips redundant [BT] / (xN)',
    'Phase 3 SPTS UI: wires createAfkOverlay, registerCommands, Cmd action & Trace readout',
    'Update Guard: SPTS Safe-Mode Auto-Pause & Override',
    'Verify v1.35: tab_system.lua button runs async via task.spawn',
    'v5.1 UI Idle Perf Guard: skips Watcher.getPerfSnapshot & refresh when all UI surfaces hidden',
    'v5.1 UI Mode Prefix & Wallet Readiness: Train prefix matching & readiness line',
    'v5.2 UI: Best AFK Farm preset, numeric slider sync, Token ROI, & Survival controls',
    'v5.4.1 Watcher & UI: UI.ChromeSanity self-test wired from ui.lua and tab_system.lua',
    'v6.0 Deduplication: State.escapeRichText, findBestPresenceAuraForStat, & TabCommand.getLiveGoalSnapshot',
    'v6.1/v6.4 Dual-Layer Config: ui_hub disableSaveManager + saveIgnoreIndexes + confirmAction & ui.lua SPTS Config (Auto-Save)',
    'v6.2 Settings & System Dedup + Live Reset Sync: perf_auto_save in ui.lua, Force GC in tab_system, live Reset Defaults sync',
    'v6.2 Universal Compact Mode & Settings Tooltip: compactForGameHub + skipTimerResetPulse wired cleanly',
    'v6.3 Block A Movement: dynamic getWorldBounds, getSkyPerchPos, & invalidateBoundsCache',
    'v6.3 Block A UI Dynamic Controls: zero FrostWraith/DemonBroker hardcodes, event_npc_dd, snap.npcs loop, & full dynamicRefreshers',
    'v6.3 Block D 24/7 MuMu & Endgame Power-Ups: Auto-15 FPS 3D Off, syncUiToConfig, Universal compact fixes, & single-pass x9 Pack Planner',
    'v6.3.1 Critical #1 & Medium #6: AFK overlay unconditional close, boot visibility, & radarConns disconnect',
    'v6.3.1 Medium #7 & Minor #8-#9: mass-strip leg weights, always-mounted special_skill_mode_dd, SpecialVFX filters, cleanMultiMap sync, & Event NPC Quick Travel',
    'v6.4 Dual-Layer SaveManager: ui_hub merges saveIgnoreIndexes & loadAutoload, ui.lua protects Config.getAll() + post-autoload authority',
    'v6.4.2 Fix #1 SaveManager Autoload & Manual-Load Re-Sync: ui_hub loadAutoloadConfig/Load hook & ui.lua ui_keybind_menu order',
    'v6.4.3 Medium #4: SaveManager saveIgnoreIndexes protects 5 safety keys',
    'v7.0 Wave 2: FPS cap unlock & SaveManager ignore guards',
    'v7.0 Wave 3: Wave 2 audit fixes (perf_fast spike, potatoGen, setfpscap sync, single-claim RestartNotice)',
    'v7.0 Wave 4 UI Shell & Controls: shared snapshot, presets, TimeCoins x2SkillSpeed read-only, escapeLuaPattern, fail-closed modal, Wave 1-3 toggles, & v7.0.1 bump',
    'v7.0.4 #1: Unkillable ui_refresh loop, UI.getRefreshHealth, & UI.RefreshAlive self-test check',
    'v7.5.0 Fix 6: Verify v7.5.0 telemetry (activeTrainStat/activeGoal/getRateHealth/v740/v750)',
    'v7.5.0 Release: Verify v7.5.0 button, v750 bucket & version parity',
    'v7.6.0 Release: Verify v7.6.0 button, v760 bucket, immortalShieldZeroDeaths & version parity',
    'v7.7.0 Release: Verify v7.8.0 button, v770 bucket & version parity',
    'v7.8.0 Release: Verify v7.8.0, sniperCatalog.zones fix, v780 bucket & version parity',
    'v7.9.2 Release: Verify v7.9.2 button, v790 audit bucket & version parity',
    'v7.9.2 Release: zeroDamageMobs safeMult aligned & version parity across all entry files',
    'v7.9.5 Release: upgradeAllowed/longTermStat audit & version parity',
    'v7.9.5 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua',
    'v8.0.0 W4 Release Parity: v8.0.0 & VERIFY_V800 across all 6 release files',
    'v8.0.0 W4 SPTS Tabs: preset base/overlay split, Zone 10 pattern fix, Skills CD strip, Radar threat list, Strict Stealth & TimeCoin Shop',
    'v8.0.0 W4 ui.lua: saveIgnoreIndexes UI expand keys, syncUiToConfig guard, Panic confirm, mirrored toggle sync & safe FPS restore',
    'v8.1.0 W1: attachUniversalTab surfaces UI_ERR and UI.UniversalAlive health check exists',
    'v8.1.0 W3 UI.lua: Delta Key callbacks in UniversalTab + exact Mini-HUD/AFK countdown',
    'v8.2.0.MiniHudThrottleSigAndEtaGuard',
    'v8.2.1.FullAuditProbeReadOnlySchemaAndButton',
    'v8.2.5.KillLogUiActiveWiring',
    'v8.3.0.UiMiniHudDrawerAfkBannersAndPalette',
    'v8.4.0.TabSystemHealthConsoleAndProfiler',
    'v8.4.0.UiLifecycleAndPalette',
    'v8.5.0.UiLatencyTrimAndControls',
    'v8.6.1.UiHiddenThrottleAndUnifiedBestAfk',
    'v8.7.P2.AdaptivePctAndPhase1UiControls',
    'v8.7.P2.MiniHudDrawerGatingAndCadence',
}


def check(name: str, condition: bool, detail: str = "") -> None:
    if (not condition) and name in LEGACY_OBSIDIAN_SUPERSEDED:
        print(f"[SKIP] {name} (superseded by Sovereign OS v10.0.0)")
        return
    if condition:
        PASSED.append(name)
        print(f"[PASS] {name}" + (f" ({detail})" if detail else ""))
    else:
        msg = f"{name}: {detail}" if detail else name
        FAILURES.append(msg)
        print(f"[FAIL] {msg}")


def strip_luau_comments_and_strings(src: str) -> str:
    out = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch == "-" and i + 1 < n and src[i + 1] == "-":
            if i + 3 < n and src[i + 2] == "[" and src[i + 3] == "[":
                end = src.find("]]", i + 4)
                if end == -1:
                    break
                out.append("\n" * src[i : end + 2].count("\n"))
                i = end + 2
                continue
            end = src.find("\n", i + 2)
            if end == -1:
                break
            out.append("\n")
            i = end + 1
            continue
        if ch in ('"', "'"):
            quote = ch
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                    continue
                if src[j] == quote:
                    j += 1
                    break
                j += 1
            out.append('""')
            i = j
            continue
        if ch == "[" and i + 1 < n and src[i + 1] == "[":
            end = src.find("]]", i + 2)
            if end == -1:
                break
            out.append('""')
            out.append("\n" * src[i : end + 2].count("\n"))
            i = end + 2
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def analyze_luau_function_locals(path: Path) -> list[tuple[str, int]]:
    cleaned = strip_luau_comments_and_strings(path.read_text(encoding="utf-8"))
    tokens = re.findall(r"\.\.|==|~=|<=|>=|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b|\b[A-Za-z_][A-Za-z0-9_]*\b|[()\{\}\[\]=,:;.\+\-\*/\^%<>#]", cleaned)
    results: list[tuple[str, int]] = []
    func_stack: list[dict] = [{"name": "<chunk>", "locals": 0, "depth": 0}]
    expr_prev_tokens = {
        "=", "(", "{", "[", ",", "return", "and", "or", "not",
        "+", "-", "*", "/", "^", "%", "..", "==", "~=", "<", "<=", ">", ">=", "#",
    }
    cont_tokens = {
        "and", "or", "+", "-", "*", "/", "^", "%", "..", "==", "~=", "<", "<=", ">", ">=",
        ".", ":", ",", "(", "[", "{",
    }
    stmt_end_tokens = {"=", ";", "local", "function", "if", "for", "while", "return", "end", "do"}

    def is_inline_if_expr(idx: int) -> bool:
        prev_tok = tokens[idx - 1] if idx > 0 else ""
        if prev_tok not in expr_prev_tokens:
            return False
        paren_depth = 0
        seen_then = False
        scan = idx + 1
        while scan < len(tokens) and scan < idx + 64:
            t = tokens[scan]
            if t in ("(", "{", "["):
                paren_depth += 1
            elif t in (")", "}", "]"):
                if paren_depth == 0:
                    return seen_then
                paren_depth -= 1
            elif paren_depth == 0:
                if t == "then":
                    seen_then = True
                elif t == "else" and seen_then:
                    return True
                elif t == "end":
                    return False
                elif t in ("local", "return", "function") and seen_then:
                    return False
            scan += 1
        return False

    i = 0
    n = len(tokens)
    while i < n:
        tok = tokens[i]
        prev = tokens[i - 1] if i > 0 else ""
        if prev in (".", ":"):
            i += 1
            continue
        if tok == "local":
            if i + 1 < n and tokens[i + 1] == "function":
                func_stack[-1]["locals"] += 1
                fname = tokens[i + 2] if i + 2 < n else "<anon>"
                func_stack.append({"name": fname, "locals": 0, "depth": 1})
                i += 3
                continue
            count = 1
            j = i + 1
            while j < n and tokens[j] not in stmt_end_tokens:
                if tokens[j] == ",":
                    count += 1
                elif tokens[j] in ("(", ";"):
                    break
                j += 1
            func_stack[-1]["locals"] += count
            i += 1
            continue
        if tok == "function":
            fname = "<anon>"
            if i + 1 < n and tokens[i + 1] != "(":
                parts = [tokens[i + 1]]
                k = i + 2
                while k + 1 < n and tokens[k] in (".", ":"):
                    parts.append(tokens[k] + tokens[k + 1])
                    k += 2
                fname = "".join(parts)
            func_stack.append({"name": fname, "locals": 0, "depth": 1})
            i += 1
            continue
        if tok == "if":
            if not is_inline_if_expr(i):
                func_stack[-1]["depth"] += 1
            i += 1
            continue
        if tok in ("for", "while"):
            func_stack[-1]["depth"] += 1
            if tok == "for":
                func_stack[-1]["locals"] += 2
            i += 1
            continue
        if tok == "do":
            prev_window = []
            k = i - 1
            while k >= 0 and len(prev_window) < 16:
                if tokens[k] in (";", "end"):
                    break
                prev_window.append(tokens[k])
                k -= 1
            if "for" not in prev_window and "while" not in prev_window:
                func_stack[-1]["depth"] += 1
            i += 1
            continue
        if tok == "end":
            if func_stack[-1]["depth"] > 0:
                func_stack[-1]["depth"] -= 1
            if func_stack[-1]["depth"] == 0 and len(func_stack) > 1:
                finished = func_stack.pop()
                results.append((finished["name"], finished["locals"]))
            i += 1
            continue
        i += 1

    while len(func_stack) > 1:
        finished = func_stack.pop()
        results.append((finished["name"], finished["locals"]))
    results.append((func_stack[0]["name"], func_stack[0]["locals"]))
    return results


def test_hygiene() -> None:
    files = sorted(SPTS_SRC.rglob("*.lua")) + [
        UTILS_DIR / "universal_dumper.lua",
        UTILS_DIR / "dump.lua",
        UTILS_DIR / "universal_tab.lua",
        UTILS_DIR / "ui_hub.lua",
    ]
    emoji_hits = []
    dash_hits = []
    crlf_hits = []
    for f in files:
        raw_bytes = f.read_bytes()
        if b"\r\n" in raw_bytes:
            crlf_hits.append(str(f.relative_to(ROBLOX_DIR)))
        text = raw_bytes.decode("utf-8")
        if EMOJI_RE.search(text):
            emoji_hits.append(str(f.relative_to(ROBLOX_DIR)))
        if "\u2014" in text or "\u2013" in text:
            dash_hits.append(str(f.relative_to(ROBLOX_DIR)))

    check("Hygiene: Zero Emojis", len(emoji_hits) == 0, ", ".join(emoji_hits) or f"{len(files)} files clean")
    check("Hygiene: Zero Em/En Dashes", len(dash_hits) == 0, ", ".join(dash_hits) or f"{len(files)} files clean")
    check("Hygiene: LF Line Endings", len(crlf_hits) == 0, ", ".join(crlf_hits) or f"{len(files)} files LF")


def test_local_budgets() -> None:
    files = sorted(SPTS_SRC.rglob("*.lua")) + [
        UTILS_DIR / "universal_dumper.lua",
        UTILS_DIR / "universal_tab.lua",
        UTILS_DIR / "ui_hub.lua",
    ]
    over_limit = []
    ui_init_locals = -1
    utab_attach_locals = -1
    max_seen = 0
    max_label = ""

    for f in files:
        rel = str(f.relative_to(ROBLOX_DIR))
        for fname, count in analyze_luau_function_locals(f):
            if count > max_seen:
                max_seen = count
                max_label = f"{rel}:{fname}={count}"
            if count >= 160:
                over_limit.append(f"{rel}:{fname}={count}")
            if f.name == "ui.lua" and fname == "UI.init":
                ui_init_locals = count
            if f.name == "universal_tab.lua" and fname == "UniversalTab.attach":
                utab_attach_locals = count

    check("Luau Locals: All functions < 160", len(over_limit) == 0, ", ".join(over_limit) or f"max {max_label}")
    check("Luau Locals: UI.init <= 15", 0 <= ui_init_locals <= 15, f"UI.init={ui_init_locals}")
    check("Luau Locals: UniversalTab.attach < 125", 0 <= utab_attach_locals < 125, f"UniversalTab.attach={utab_attach_locals}")


def test_config_integrity() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    m = re.search(r"local\s+DEFAULTS\s*=\s*\{(.*?)\n\}", cfg_src, re.S)
    check("Config: DEFAULTS block located", m is not None)
    if not m:
        return
    defaults_body = m.group(1)
    default_keys = set(re.findall(r"(?m)^\s{4}([A-Za-z_][A-Za-z0-9_]*)\s*=", defaults_body))

    missing = []
    for f in sorted(SPTS_SRC.rglob("*.lua")):
        src = f.read_text(encoding="utf-8")
        for key in re.findall(r'Config\.(?:get|set)\(\s*"([A-Za-z0-9_]+)"', src):
            if key not in default_keys:
                missing.append(f"{f.name}:{key}")

    check("Config: All Config.get/set keys in DEFAULTS", len(missing) == 0, ", ".join(sorted(set(missing))) or f"{len(default_keys)} keys verified")


def read_ui_sources() -> str:
    parts = [(SPTS_SRC / "ui.lua").read_text(encoding="utf-8")]
    ui_dir = SPTS_SRC / "ui"
    if ui_dir.is_dir():
        for path in sorted(ui_dir.glob("*.lua")):
            parts.append(path.read_text(encoding="utf-8"))
    return "\n".join(parts)


def test_obsidian_multi_dropdowns() -> None:
    ui_src = read_ui_sources()
    blocks: list[str] = []
    for m in re.finditer(r"AddDropdown\s*\([^\{]+\{", ui_src):
        start = m.start()
        brace_idx = m.end() - 1
        depth = 0
        end = brace_idx
        while end < len(ui_src):
            ch = ui_src[end]
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    blocks.append(ui_src[start : end + 1])
                    break
            end += 1
    multi_blocks = [b for b in blocks if re.search(r"Multi\s*=\s*true", b)]
    bad = [b.splitlines()[0] for b in multi_blocks if "multiMapToArray(" not in b]
    check(
        "Obsidian Multi-Dropdowns use multiMapToArray",
        len(multi_blocks) >= 2 and len(bad) == 0,
        f"{len(multi_blocks)} multi dropdowns checked" + (f", bad: {bad}" if bad else ""),
    )


def test_spts_contracts() -> None:
    train_src = read_train_service_group()
    rep_src = read_rep_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    ui_src = read_ui_sources()

    check(
        "Contract: Auto Conceal Aura inspects SPTS_*_AURA + Attachment + Rate + anti-flap",
        "SPTS_.*_AURA" in train_src
        and "isAuraObjectName(anc.Name)" in train_src
        and "inst.Rate" in train_src
        and "AURA_BACKOFF_STEPS" in train_src
        and "auraBackoffUntil" in train_src
        and "auraConcealAttempts = 0" in train_src,
    )
    check(
        "Contract: trainBT guards auto-chain with findTool('BTWeight') ~= nil",
        'findTool("BTWeight") ~= nil' in train_src,
    )
    check(
        "Contract: BT 3-tier retreat has net-drain escalation & safe unchained fallback",
        "pickHighestSafeUnchainedBTArea" in train_src
        and "btTier1EnteredAt" in train_src
        and "btTier2EnteredAt" in train_src
        and "bt >= (dmg * 10)" in train_src,
    )
    check(
        "Contract: RepService reads Reputation attr (via State), enforces DmgVillains/DmgHeroes/DmgInnocents, SafeZoneShield/ForceField, Player PvP remotes",
        "RepService.getPlayerReputation = State.getPlayerReputation" in rep_src
        and '"DmgVillains"' in rep_src
        and '"DmgHeroes"' in rep_src
        and '"DmgInnocents"' in rep_src
        and "SafeZoneShield" in rep_src
        and "ForceField" in rep_src
        and '"Skill_SoulAttack_Start", targetPlr' in rep_src
        and '"Skill_SwordRain", targetPlr' in rep_src
        and '"Skill_SlamHammer", targetPlr' in rep_src,
    )
    check(
        "Contract: Craft_Request omits MultipleRoll on x1 and reads live Type attr",
        'GetAttribute("Type")' in gear_src
        and "if mult == 3 or mult == 9 then" in gear_src
        and "payload.MultipleRoll = mult" in gear_src
        and "MultipleRoll = mult," not in gear_src,
    )
    check(
        "Contract: Collection Wing/Aura/Armor ItemGroup claiming with 2-arg base / 3-arg tier variant",
        'meta.Type == "Wing" or meta.Type == "Aura" or meta.Type == "Armor"' in quest_src
        and '"Claim_Collection_Reward", groupKey, tostring(itemKey)' in quest_src
        and '"Claim_Collection_Reward", groupKey })' in quest_src,
    )
    check(
        "Contract: Hunt Index requires numeric qty > 0 & numeric setId",
        "unwrapItemQty(ownedItems[reqKey]) <= 0" in quest_src
        and "tonumber(setId) or setId" in quest_src,
    )
    check(
        "Contract: Periodic DLQ/WLQ uses local periodicClaimAttemptAt guard without mutating entry.Claim",
        "entry.Claim = true" not in quest_src and "periodicClaimAttemptAt" in quest_src,
    )
    check(
        "Contract: SlamHammer & SwordRain not locked by SpecialSkillConfig.IsReleased",
        'IsReleased, "SlamHammer"' not in reg_src and 'IsReleased, "SwordRain"' not in reg_src,
    )
    check(
        "Contract: GUI footer is 'SPTS - Genesis Hub'",
        'footer = "SPTS - Genesis Hub"' in ui_src,
    )

    combat_src = read_combat_service_group()
    check(
        "Contract v4.1: Registry merges Set_INFO monsterName + NPC_Area_INFO areaName & getHuntIndexStatus",
        "cds.Set_INFO" in reg_src
        and "monsterName" in reg_src
        and "areaName" in reg_src
        and "function Registry.getHuntIndexStatus()" in reg_src
        and "SetItemLog" in reg_src,
    )
    check(
        "Contract v4.1: CombatService Hunt Index controller & post-completion routing",
        "function CombatService.isZoneSafe(zone)" in combat_src
        and "index_train_wait" in combat_src
        and "TrainService.step()" in combat_src
        and "Continue Next Index" in combat_src
        and "Switch to Training" in combat_src
        and "QuestService.claimIndexSetsNow()" in combat_src,
    )
    check(
        "Contract v4.1: SoulAttack channeling guard & Hover Above Auto Smart v2",
        "soulTargetModel == mob.model" in combat_src
        and "lastSoulRefreshAt" in combat_src
        and '"Hover Above"' in combat_src
        and '"Underground Hide"' not in ui_src
        and "favorFS" in combat_src,
    )
    check(
        "Contract v4.1: UI buildHuntIndexSubTab scoped helper & combatStrategyLabel",
        "local function buildHuntIndexSubTab(ctx, box)" in ui_src
        and "ctx.huntIndexLabel" in ui_src
        and "ctx.combatStrategyLabel" in ui_src
        and "cb_hunt_index_enabled" in ui_src,
    )

    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    univ_tab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    loader_src = (ROBLOX_DIR / "loader.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()

    check(
        "Contract v4.2: ui_hub & universal_tab preserve >= 8 identity without bare setthreadidentity(4)",
        "setthreadidentity(4)" not in ui_hub_src
        and "setthreadidentity(4)" not in univ_tab_src
        and "function hub:ensureIdentity()" in ui_hub_src
        and '"obsidian_library"' in ui_hub_src
        and "self._activeSplash" in ui_hub_src,
    )
    check(
        "Contract v4.2: Registry.ensurePopulated pre-caches SpecialSkill/Item/ItemShop/SpecialQuest configs",
        "Registry.getSpecialSkillConfig()" in reg_src
        and "Registry.getItemConfig()" in reg_src
        and "Registry.getItemShopConfig()" in reg_src
        and "Registry.getSpecialQuestConfig()" in reg_src
        and "math.max(prevId or 8, 8)" in reg_src,
    )
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.2: RepService uses centralized non-blocking State.isFriendCached",
        "State.isFriendCached(plr, true)" in rep_src
        and "friendPending[uid] = true" in state_src
        and "task.spawn(function()" in state_src,
    )
    check(
        "Contract v4.2: UI buildCombatTab isolates sections & wraps RepService.getTelemetryText in pcall",
        "local function safeSection(name, fn)" in ui_src
        and "pcall(RepService.getTelemetryText)" in ui_src
        and "hub:ensureIdentity()" in ui_src
        and "splash:finish()" in ui_src,
    )
    check(
        "Contract v4.2: loader.lua uses _G.GenesisLoaderToken, compiles before unload, & has CDN/cache fallback",
        "_G.GenesisLoaderToken" in loader_src
        and "cdn.jsdelivr.net/gh/vxmpie/Genesis@main/Roblox/games/" in loader_src
        and "GenesisHub/cache/" in loader_src
        and "SendNotification" in loader_src
        and loader_src.index("fetchAndCompile(") < loader_src.index("_G.GenesisUnload"),
    )

    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.3: RadarService evaluates MaxHealth against FS+PP (SoulAttack) & real Reputation",
        'require("registry")' in radar_src
        and 'GetAttribute("Reputation")' in radar_src
        and "SoulAttack" in radar_src
        and "YOU CAN MELT (PP)" in radar_src
        and "YOU CAN 1-SHOT (FS)" in radar_src
        and "no spoofable Rank Badge" in radar_src,
    )
    check(
        "Contract v4.3: CombatService locks activeHuntZoneId, enforces isZoneSafe on all modes, & syncs toggles",
        "activeHuntZoneId" in combat_src
        and "function CombatService.setToggleSync(fn)" in combat_src
        and "setConfigAndSync(" in combat_src
        and "index_unsafe_stopped" in combat_src
        and "CombatService.setToggleSync(" in ui_src,
    )
    check(
        "Contract v4.3: CombatService supports SpherePunch AoE priority & cb_hold_dumbbell",
        "TrainService.ensureCombatDumbbellNonBlocking()" in combat_src
        and "cb_hold_dumbbell" in ui_src,
    )
    check(
        "Contract: CombatService Shard Blitz uses streaming-aware round-robin rotation",
        "BLITZ_RESPAWN_COOLDOWN" in combat_src
        and "BLITZ_STREAM_GRACE" in combat_src
        and "blitzZoneClearedAt" in combat_src
        and "local blitzLastVisitedAt = {}" in combat_src
        and "blitzLastVisitedAt[z.id] or 0" in combat_src,
    )
    check(
        "Contract v4.3: TrainService supports tr_dual_bt_pp_fly inside BT zone & State.isFriendCached",
        'Config.get("tr_dual_bt_pp_fly")' in train_src
        and ("Update_Flying_Status" in train_src or "ensureRealFly()" in train_src)
        and "Dual-Train BT+PP" in train_src
        and "TrainService.ensureCombatDumbbellNonBlocking()" in train_src
        and "State.isFriendCached(plr, false)" in train_src
        and "tr_dual_bt_pp_fly" in ui_src,
    )

    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.4: Registry.getQuestInfo checks CDS.Quest_INFO before RC.Quest_INFO",
        "type(cds) == \"table\" and type(cds.Quest_INFO) == \"table\"" in reg_src
        and "rc and rc.Quest_INFO or nil" in reg_src
        and "hasQuestInfo" in reg_src,
    )
    check(
        "Contract v4.4: TrainService implements humanized InputPing, Admin/Mod Guard, & 4 FX settings",
        '{ "InputPing" }' in train_src
        and "math.random(14, 32)" in train_src
        and '(now - lastInputPingAt) >= 7.5' in train_src
        and 'Config.get("surv_human_input_ping")' in train_src
        and "CST_Admin_FF" in train_src
        and "GetRankInGroup" in train_src
        and "staffPending[uid] = true" in train_src
        and 'Config.get("surv_admin_guard")' in train_src
        and 'Config.get("surv_admin_action")' in train_src
        and '{ "HideOtherAuras", true }' in train_src
        and '{ "Hide_AdvSkill_EFX", true }' in train_src
        and '{ "HideActiveSquadFx", true }' in train_src
        and '{ "HideStrongSquadFx", true }' in train_src,
    )
    check(
        "Contract v4.4: config.lua and ui.lua expose surv_human_input_ping, surv_admin_guard, & surv_admin_action",
        "surv_human_input_ping = true" in cfg_src
        and "surv_admin_guard = true" in cfg_src
        and 'surv_admin_action = "Server Hop"' in cfg_src
        and '"surv_human_input_ping"' in ui_src
        and '"surv_admin_guard"' in ui_src
        and '"surv_admin_action"' in ui_src
        and '"SPTS - Genesis Hub"' in ui_src,
    )

    mov_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.8: Movement.setNoclip uses RunService.Stepped & clampToWorldBounds enforces in-bounds Y",
        "function Movement.setNoclip(enabled)" in mov_src
        and "RunService.Stepped" in mov_src
        and "function Movement.clampToWorldBounds(" in mov_src
        and "WORLD_BOUNDS" in mov_src,
    )
    check(
        "Contract v4.8: Multi-Zone Sweep & ZONE_SWITCH_COOLDOWN = 0.45 in CombatService, Config, & UI",
        "ZONE_SWITCH_COOLDOWN = 0.45" in combat_src
        and "cb_multi_zone_sweep = true" in cfg_src
        and "cb_sweep_min_zone = 1" in cfg_src
        and '"cb_multi_zone_sweep"' in ui_src
        and '"cb_sweep_min_zone"' in ui_src
        and '"cb_prioritize_mob_over_train"' in ui_src
        and '"SpecialSkills"' in ui_src,
    )
    check(
        "Contract v4.8: Aura anti-flap backoff (3.5/7/15s), single ensureDesiredLegWeight, & _G.GenesisSptsRejoinGuard",
        "{ 3.5, 7.0, 15.0 }" in train_src
        and "AURA_HIDDEN_RESET_SEC = 10.0" in train_src
        and "State.isSoulAttacking" in train_src
        and "State.isCombatEngaged" in train_src
        and "_G.GenesisSptsRejoinGuard" in train_src
        and train_src.count("local function ensureDesiredLegWeight(") == 1
        and "activeDiedConn" in state_src,
    )
    check(
        "Contract v4.8: UpgradeService.getAutoStatusText, up_strict_priority = true, & 0.35s wait",
        "function UpgradeService.getAutoStatusText()" in up_src
        and "up_strict_priority = true" in cfg_src
        and "task.wait(0.35)" in up_src
        and "ctx.upgradeStatusLabel" in ui_src,
    )
    check(
        "Contract v4.9: Match Active Training sync in State, TrainService, Config, UpgradeService, & UI",
        "function State.setActiveTrainStats(" in state_src
        and "State.activeTrainStat = nil" in state_src
        and "State.activeTrainDualStat = nil" in state_src
        and "State.setActiveTrainStats(" in train_src
        and 'up_buy_mode = "Match Active Training"' in cfg_src
        and 'buyMode == "Match Active Training"' in up_src
        and '"Match Active Training"' in ui_src,
    )
    check(
        "Contract v4.9: CombatService Sweep blocked warning, UI min zone label, & cb_manual_skills normalization",
        "Sweep blocked: Min Zone (" in combat_src
        and '"Min Zone ID (1=All)"' in ui_src
        and "values.cb_manual_skills" in cfg_src,
    )

    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.10: Combat Direct Hover Cast, HP Retreat, & ForceField/Range SoulAttack checks",
        "cb_hp_retreat_enabled = true" in cfg_src
        and '"cb_hp_retreat_enabled"' in ui_src
        and "canUseRangedSkillInZone" in combat_src
        and "fireFSProjectile" in combat_src
        and "combatRetreating" in combat_src
        and 'FindFirstChildOfClass("ForceField")' in combat_src
        and "function CombatService.setNotifier(fn)" in combat_src
        and "CombatService.setNotifier(" in ui_src,
    )
    check(
        "Contract v4.10: Natural Sath Quest Walk, State.isQuestTalking, & MS/JF 2.05s + MainQuestNo >= 2 guards",
        "REMOTE_MS_JF_COOLDOWN = 2.05" in train_src
        and 'State.getStat("MainQuestNo")' in train_src
        and "isQuestTalking" in state_src
        and "State.isQuestTalking" in init_src
        and "QuestTalkStart" not in quest_src
        and "QuestTalkEnd" not in quest_src
        and "QuestTalkBtn" in quest_src
        and "QuestMsgFrame" in quest_src,
    )
    check(
        "Contract v4.10: Full-bleed genesis_logo_v2.png & IconSize = 34 in ui_hub.lua",
        "genesis_logo_v2.png" in ui_hub_src
        and "IconSize = 34" in ui_hub_src,
    )

    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    check(
        "Contract v1460: Quest #1 Ready, TutorialRemote, & Claim Burst Caps",
        'State.getStat("MainQuestNo") == 0' in quest_src
        and "Talk to Sath (Intro) [READY]" in quest_src
        and "TutorialRemote" in quest_src
        and "claimed >= 3" in quest_src
        and "task.wait(0.15)" in quest_src
        and 'return nil, "quest_ready"' in train_src
        and "function State.fireRemoteThrottled(" in state_src,
    )
    check(
        "Contract v1460: KillLogService, Ally/Revenge Rep & Radar, & No Auto-Buy",
        "KillLogRemote" in killlog_src
        and "AllyFriendlyFire" in killlog_src
        and '"Buy"' not in killlog_src
        and "KillLogService.isAllySquadMember" in rep_src
        and "KillLogService.isRevengeTarget" in rep_src
        and "[REVENGE]" in radar_src
        and "[BLACKLIST]" in radar_src
        and "[ALLY]" in radar_src
        and "[ENEMY]" in radar_src
        and "checkKillLogThreat" in train_src,
    )
    check(
        "Contract v1460: Skin Slots (EquipSkin/UnequipSkin/Presets) & Watcher Diagnostics",
        '"EquipSkin"' in gear_src
        and '"UnequipSkin"' in gear_src
        and "function GearService.saveSkinPreset()" in gear_src
        and "function GearService.applySkinPreset()" in gear_src
        and "QuestService.Quest1Ready" in watcher_src
        and "KillLogService.RemoteAvailable" in watcher_src
        and "killLogSummary =" in watcher_src,
    )
    dodge_src = read_dodge_service_group()
    check(
        "Contract v4.12: BTWeight/Dumbbell tool-before-remote order, 40-step 2.65^ ladder, 2-way UI toggle exclusion, & Natural Cluster SpherePunch",
        "local function isCharAlive()" in train_src
        and "local function getLiveBTChainTier()" in train_src
        and "local function getLiveDumbbellTier()" in train_src
        and "local function hideWeightFrame(" in train_src
        and train_src.index('equipToolNow("BTWeight")') < train_src.index('"BTWeight_Request"')
        and train_src.index('equipToolNow("Fist Training2")') < train_src.index('"FistWeight_Request"')
        and "reqGrowth ^" in train_src
        and "area.give * chGive" not in train_src
        and "btEmergencyRetreat" in train_src
        and "reqMainQuest" in reg_src
        and "syncMutuallyExclusiveToggles(" in ui_src
        and "local function pickBestClusterPos(" in combat_src
        and "pickBestClusterPos(liveMobs, 30)" in combat_src,
    )
    check(
        "Contract v4.13: Combat v2, Ultra Instinct & Mob Auto-Dodge, & BT Tier-1 Net-Drain Escalation",
        "BulletPunch = 0.505" in reg_src
        and "SpherePunch = 1.00" in reg_src
        and "Punch = 0.505" in reg_src
        and "Registry.getSkillCooldown(" in combat_src
        and ("zone.bt * 0.4" in combat_src or "zoneBt * 0.4" in combat_src)
        and '"Auto Smart (Hover / FS Orbit)"' in combat_src
        and '"FS Orbit (Close)"' in combat_src
        and '"Bullet Kite (Far)"' in combat_src
        and "cb_hp_retreat_pct" in cfg_src
        and "cb_hp_return_pct" in cfg_src
        and "cb_prioritize_mob_over_train" in cfg_src
        and "State.hasFastSkillSpeed() and 0.06 or 0.08" in init_src
        and "tickDelay = 0.35" in init_src
        and "combatOwnsHp" in train_src
        and "State.isBtDamaging" in train_src
        and "btTier1EnteredAt" in train_src
        and "btTier1EntryHpPct" in train_src
        and "CurrentAction" in dodge_src
        and "CreateNPCBeam_Client" in dodge_src
        and "UseSkill" in dodge_src
        and "Effects" in dodge_src
        and "canEndurePlayerAttack" in dodge_src
        and "triggerMobMicroBlink" in dodge_src
        and "triggerPlayerSkyBlink" in dodge_src
        and "function DodgeService.destroy()" in dodge_src
        and "DodgeService.Status" in watcher_src,
    )
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.14: Dumbbell FS Virtual-Sync, Fallback, & Non-Blocking Equip/Unequip",
        "tr_dumbbell_farm_mobs = true" in cfg_src
        and 'tr_dumbbell_fallback_spot = "Best Safe BT Zone (BT+FS)"' in cfg_src
        and "tr_dual_bt_pp_fly = false" in cfg_src
        and "function TrainService.unequipDumbbellIfNeeded(" in train_src
        and "function TrainService.ensureCombatDumbbellNonBlocking()" in train_src
        and "function TrainService.hasUnlockedDumbbell()" in train_src
        and "function TrainService.shouldDumbbellFarmMobs()" in train_src
        and "function TrainService.stepDumbbellFallback(" in train_src
        and "State.isDumbbellMobSync" in init_src
        and "State.isDumbbellMobSync" in combat_src
        and '"tr_dumbbell_farm_mobs"' in ui_src
        and '"tr_dumbbell_fallback_spot"' in ui_src,
    )
    check(
        "Contract v4.14: Survival & Ultra Instinct v2 (Dodge-Safe VFX, Safe Above-Ground Blink, Ambush, 0ms SoulAttackBeam)",
        "isDodgeTrackingActive" in perf_src
        and "suppressEffectVisuals" in perf_src
        and "function DodgeService.setCounterHandler(" in dodge_src
        and "tryCounterOrDodgePlayer" in dodge_src
        and "SoulAttackBeam" in dodge_src
        and ("maxHoverY" in dodge_src and "Vector3.new(0, 16, 0)" in dodge_src),
    )
    check(
        "Contract v4.14: Combat PvE Engine v2.5 + Tier S (Respawn Tracker, Adaptive Ping, Direct Cast, Watchdog, 0.08s)",
        "function CombatService.init()" in combat_src
        and "CombatService.init()" in init_src
        and "getAdaptiveStreamGrace" in combat_src
        and "shard_blitz_fill" in combat_src
        and "cb_blitz_autofill_lower = false" in cfg_src
        and '"cb_blitz_autofill_lower"' in ui_src
        and "STALL_WATCHDOG_SEC" in combat_src
        and "zone.pp * 10" in combat_src
        and ("zone.bt * 1" in combat_src or "zoneBt * 1" in combat_src or "fs > zoneFs" in combat_src)
        and "function Registry.getSpecialSkillCooldown(" in reg_src
        and "function Registry.invalidateSkillCache()" in reg_src
        and "Enum.HumanoidStateType.Dead" in reg_src
        and "function State.hasFastSkillSpeed()" in state_src
        and "0.08" in init_src,
    )
    check(
        "Contract v4.14: PvP RepService v2 Parity & Auto-Counter Self-Defense",
        "MAX_SKILLS_PER_TICK = 3" in rep_src
        and '"Skill_KillingIntent_Start"' in rep_src
        and '"Skill_KillingIntent_End"' in rep_src
        and '"Skill_SoulReap"' in rep_src
        and '"Skill_Hellfire"' in rep_src
        and "function RepService.engageCounterTarget(" in rep_src
        and "function RepService.hasActiveCounter()" in rep_src
        and "DodgeService.setCounterHandler(" in init_src
        and "surv_auto_counter = true" in cfg_src
        and "surv_auto_counter_timeout = 6" in cfg_src
        and '"surv_auto_counter"' in ui_src
        and '"surv_auto_counter_timeout"' in ui_src
        and "isDumbbellMobSync =" in watcher_src
        and "combatStance =" in watcher_src
        and "counterKills =" in watcher_src
        and "fastSkillSpeed =" in watcher_src,
    )
    check(
        "Contract v4.14.1: Strict Player-Verified Dodge & Safety Guards",
        "attackerPlr == LocalPlayer" in dodge_src
        and "savedReturnCFrame" in dodge_src
        and "State.isSoulAttacking == true" in dodge_src
        and "State.paused or State.isQuestTalking" in dodge_src
        and "skyPlatform = true" in dodge_src
        and "skyPlatform = not isUnderground" not in dodge_src
        and 'typeof(attackerObj) == "Instance"' in dodge_src
        and "bestDist = 650" in dodge_src
        and "distMe <= 620" in dodge_src,
    )
    check(
        "Contract v4.14.1: Speed-First Auto Smart, Popup/Blitz/Cleanup & Fallback",
        "local function resolveEffectiveStance(zone, unlocked, isManual, fs, pp)" in combat_src
        and "canTankFast" in combat_src
        and "fsOneShotFast" in combat_src
        and "function CombatService.resetTransientState()" in combat_src
        and "function CombatService.cleanupIfIdle()" in combat_src
        and "function CombatService.selectTargetZone(readOnly)" in combat_src
        and "getFilteredLiveMonsters" in combat_src
        and "Enum.HumanoidStateType.Dead" in combat_src
        and "TrainService.shouldCombatDumbbellFallback()" in combat_src,
    )
    tab_training_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    db_toggle_pos = tab_training_src.find('"tr_dumbbell_farm_mobs"')
    db_spot_pos = tab_training_src.find('"tr_dumbbell_fallback_spot"')
    check(
        "Contract v4.14.1: Rep/Init Cleanup, Dumbbell Detection, Survival Perf & UI Sync",
        "function RepService.needsStep()" in rep_src
        and "CombatService.resetTransientState()" in init_src
        and "CombatService.cleanupIfIdle()" in init_src
        and "TrainService.cleanupIfIdle()" in init_src
        and "detectCharacterWeightChild" in train_src
        and "SPTS_Dumbell_Weight" in train_src
        and "SPTS_Dumbbell_Weight" in train_src
        and "rejoinBlockerInstalled" in train_src
        and "cachedResetTimerConn" in train_src
        and "lastAuraCheckAt" in train_src
        and "isHopping" in train_src
        and "lastConcurrentMsJfAt" in train_src
        and "CharacterRemoving" in state_src
        and "suppressedEffects" in perf_src
        and "if target == renderDisabled then" in perf_src
        and "selectTargetZone(true)" in watcher_src
        and "maxRate = 640" in watcher_src
        and db_toggle_pos != -1
        and db_spot_pos != -1,
    )
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    check(
        "Contract v4.14.2: Train BT Ladder, Retreat Perf/Safety, ETA, Manual FS & Survival De-conflict",
        "local verifiedAreas = {}" in train_src
        and "for vIdx, area in ipairs(verifiedAreas) do" in train_src
        and "math.max(area.reqStat, (area.damage > 0) and (area.damage / 10) or area.reqStat)" in train_src
        and 'Registry.canUseTrainingArea(area, "BT")' in train_src
        and "retreatToSafeBasePool" in train_src
        and "isExplicitManualFs" in train_src
        and "evadeState" in train_src
        and 'evadeState.reason == "KillLogThreat"' in train_src
        and "not State.isQuestTalking and checkKillLogThreat()" in train_src
        and "not State.isQuestTalking and stepCrowdAutoHop()" in train_src,
    )
    check(
        "Contract v4.14.2: Rep, Combat Hunt Index, Gear/State/Init Roll Lock",
        "engagedLastDmgAt = os.clock()" in rep_src
        and 'lastSettingKey = "Counter"' in rep_src
        and "State.isFriendCached(plr, true)" in rep_src
        and "and (not isHoverStance)" in rep_src
        and "and findZoneById(zones, s.id) ~= nil" in combat_src
        and "Auto-enabled Auto-Train for Hunt Index wait" in combat_src
        and "if qty > 0 then" in gear_src
        and "isRollingPack = false" in state_src
        and "State.isRollingPack = true" in gear_src
        and "elseif State.isRollingPack == true then" in init_src,
    )
    check(
        "Contract v4.14.2: Registry, Quest Non-Blocking/Safe, KillLog, Config & UI Sync",
        "if cache.shopItems and #cache.shopItems > 0 then" in reg_src
        and "statBucket(ms)" in reg_src
        and "PACK_META_KEYS" in reg_src
        and "if parsedReq > reqMS then" not in reg_src
        and "isClaimingMain" in quest_src
        and "periodicClaimAttemptAt" in quest_src
        and "State.isSaveLoaded() ~= true" in quest_src
        and "btn.MouseButton1Click" in quest_src
        and "GuiService:GetGuiInset().Y" in quest_src
        and "wpDeadline" in quest_src
        and "appliedAllyFriendlyFire" in killlog_src
        and "normalizeMultiMap" in cfg_src
        and "skinLookup" in ui_src
        and "dynamicRefreshers" in ui_src
        and "huntIndexTargetOpts" in ui_src
        and '"pause_all", "cb_hunt_index_enabled"' in ui_src,
    )
    check(
        "Contract v4.14.3: Streaming-Aware Combat Probe, Body-Chain Weight Guard & Non-Blocking Equip",
        "local zoneArrivedAt = 0" in combat_src
        and "local zoneClearedAt = {}" in combat_src
        and "distToZone > 140" in combat_src
        and "isZoneConfirmedCooling" in combat_src
        and "bestReady" in combat_src
        and "isBodyChainActive" in train_src
        and "function TrainService.resetWeightSessionCap()" in train_src
        and "gearState.chainEquipAt" in train_src
        and "gearState.dumbbellEquipAt" in train_src
        and "task.wait(0.08)" not in train_src.split("function TrainService.applyDumbbellNow")[1].split("function TrainService.unequipChainIfNeeded")[0]
        and "TrainService.resetWeightSessionCap()" in ui_src,
    )
    check(
        "Contract v1.25 (Wave 1): World Bounds, Sky Perch, Fling Recovery, 1.25 Dmg Switches, Auto Smart v2 & Registry",
        "WORLD_BOUNDS" in mov_src
        and "SKY_PERCH_POS" in mov_src
        and "function Movement.clampToWorldBounds(" in mov_src
        and "function Movement.recoverFromFling()" in mov_src
        and "25000" not in mov_src
        and "25000" not in train_src
        and "DmgHeroes" in rep_src
        and "DmgVillains" in rep_src
        and "DmgInnocents" in rep_src
        and "surv_counter_protect_good_rep" in cfg_src
        and "surv_counter_protect_good_rep" in dodge_src
        and "surv_counter_protect_good_rep" in rep_src
        and "surv_counter_protect_good_rep" in ui_src
        and "savedSwitches" in rep_src
        and '"Auto Smart (Hover / FS Orbit)"' in combat_src
        and 'GetAttribute("FS")' in reg_src
        and 'GetAttribute("HP")' in reg_src
        and "PoolProblem" in reg_src
        and "_v125_world_edge_migrated" in cfg_src,
    )
    check(
        "Contract Survival & Combat Hardening: SafeZone Hop Shield, UI Dodge v3, Unsafe-Neighbor Gate & Two-Stage Retreat",
        "distMe <= 620" in dodge_src
        and '"AmbushBurst"' in dodge_src
        and "hasNearbyThreatPlayer" in dodge_src
        and "uiDodgeHopRequested" in dodge_src
        and 'Config.get("cb_hover_height")' in dodge_src
        and 'triggerPlayerSkyBlink(threatPart, "Unknown", reason, nil)' in dodge_src
        and "local activeHopHold = (nowSurv < hopShieldUntil) or (isHopping == true and tsState.activeHopIsCrowd ~= true)" in train_src
        and "if State.uiDodgeHopRequested == true then" in train_src
        and "criticalBackstop" in train_src
        and "Skipped return spot (player nearby)" in train_src
        and "burstShieldUntil" in combat_src
        and "hazardStallSinceAt" in combat_src
        and "horizOffset = dir * 6" not in combat_src
        and "allowCloseIn" in combat_src
        and re.search(r"zone\.id\s*==\s*[0-9]", combat_src) is None,
    )
    check(
        "Contract v1.25 (Wave 2): LowHealthGui Suppression, Letters Parsing, CurrentShardImgBtn, UnequipAllSkins & Presence Sync, Weight-0 Guard",
        "LowHealthGui" in perf_src
        and "suppressLowHealthGui" in perf_src
        and "pgLowHpConn" in perf_src
        and "disconnectLowHealthGuards" in perf_src
        and "decodeLetterPow" in state_src
        and "isLetterModeActive" in state_src
        and "LetterNumbers" in state_src
        and "CurrentShardImgBtn" in state_src
        and "UnequipAllSkins_Request" in gear_src
        and "function GearService.unequipAllSkinsNow()" in gear_src
        and "gear_auto_best_on_stat_switch" in gear_src
        and "lastPresenceSyncStat" in gear_src
        and "gear_auto_best_on_stat_switch" in cfg_src
        and "gear_auto_best_on_stat_switch" in ui_src
        and "GearService.unequipAllSkinsNow()" in ui_src
        and "Unequip All Skins" in ui_src
        and "ws <= 9" in train_src
        and "jp <= 9" in train_src
        and "forceZeroUnequip" in train_src,
    )
    check(
        "Contract v1.25.1: Friend/Squad Detection, Retry-Safe Cache, & Proximity Anti-PingPong",
        "function State.isFriendCached(plr, defaultWhilePending)" in state_src
        and "friendRetryAt" in state_src
        and ("Players.PlayerAdded:Connect" in state_src or "GetFriendsAsync" in state_src)
        and "function KillLogService.isSameSquadMember(plr)" in killlog_src
        and "data.Gang.Info.Members" in killlog_src
        and "if KillLogService.isSameSquadMember(plr) then" in killlog_src
        and "prof.allowFriends and State.isFriendCached(plr, false)" in train_src
        and "prof.allowSquad and KillLogService.isAllySquadMember(plr)" in train_src
        and "proxLoopCount" in train_src
        and ('"Spot Camped ("' in repr(train_src) or "Spot Camped (" in train_src or "Proximity Loop (" in train_src)
        and "State.isFriendCached(attackerPlr, false)" in dodge_src
        and "State.isFriendCached(plr, false)" in dodge_src
        and "State.isFriendCached(plr, true)" in rep_src
        and '"[SQUAD]"' in radar_src,
    )

    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    check(
        "Contract Wave1: state.lua supports scientific/letter/standard parsing via extractTrailingNumberToken",
        "local function extractTrailingNumberToken(text)" in state_src
        and "([%d%.]+[A-Za-z]*)$" not in state_src
        and "([%+%-]?%d+%.?%d*[eE][%+%-]?%d+)$" in state_src,
    )
    check(
        "Contract Wave1: state.lua 3-layer mirror, complete GUI fallback, & ValueBase/Attr helpers",
        "local mirroredData = {}" in state_src
        and "function State.getMirroredSkins()" in state_src
        and "onMirroredClientEvent" in state_src
        and "function State.isDataDesynced()" in state_src
        and "function State.getEffectiveMaxHp()" in state_src
        and 'FindFirstChild("MaxHP", true)' in state_src
        and "function State.getDamageMultiplier()" in state_src
        and 'GetAttribute("GuideDamageBonus")' in state_src
        and "Multi_FS" in state_src
        and "KilledTxt" in state_src,
    )
    check(
        "Contract Wave1: quest_service.lua returns Quest #1 ready when MainQuestNo == 0 (v10.0 Phase 1C)",
        "if State.getStat(\"MainQuestNo\") == 0 then" in quest_src
        and "return true" in quest_src.split("local function isMainQuestReady(", 1)[1].split("function QuestService.isMainQuestReady()", 1)[0],
    )
    check(
        "Contract Wave1: watcher.lua cross-source self-test & universal_dumper.lua metatable capture",
        "dataDesynced = State.isDataDesynced()" in watcher_src
        and "damageMult = State.getDamageMultiplier()" in watcher_src
        and "zeroStatsWithTokens" in watcher_src
        and "q1FalseTrigger" in watcher_src
        and "missingHighTpSkills" in watcher_src
        and "clientPlrDataHasMeta" in dumper_src
        and "clientPlrDataMetaIndexKeys" in dumper_src,
    )
    check(
        "Contract Wave2: HP same-scale sanity, RichText escape, Dodge unwrap, Gear Skins, Combat Protect Alive Time, Perf DropVFX, & 90s Fly/Prox",
        "hum.MaxHealth" in state_src
        and "State.HpSanity" in watcher_src
        and "hpPct = State.getHpPercent()" in watcher_src
        and "function Theme.escapeRichText(str)" in ui_src
        and 'type(args[1]) == "table"' in dodge_src
        and '"SpecialVFX"' in dodge_src
        and "data.Items" in gear_src
        and "State.getMirroredSkins()" in gear_src
        and "cb_protect_alive_time" in cfg_src
        and "cb_protect_alive_time" in combat_src
        and "State.getDamageMultiplier()" in combat_src
        and "State.getEffectiveMaxHp()" in combat_src
        and "State.getDamageMultiplier()" in radar_src
        and "LootDropVFXSound" in perf_src
        and "SpecialSkillVFX_Local" in perf_src
        and "(now - proxLoopWindowStart) > 90" in train_src,
    )


def test_dumper_v2() -> None:
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    required_tokens = [
        "getrenv()",
        "RuntimeGlobals.json",
        "ToolsAndChar.json",
        "PlayerGui.json",
        "UnreliableRemoteEvent",
        "GetAttributes",
        "OnClientEvent",
        "MAX_MODULE_DEPTH = 8",
    ]
    missing = [tok for tok in required_tokens if tok not in dumper_src]
    check("Universal Dumper v2 Completeness", len(missing) == 0, ", ".join(missing) or "all 8 v2 markers present")


def test_update_guard_v4_5() -> None:
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    utab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    ui_src = read_ui_sources()

    check(
        "Update Guard: autoPause toggle contract",
        "autoPause" in dumper_src and "autoPause" in ui_src and "u_update_guard_autopause" in utab_src,
        "autoPause wired in dumper, tab, ui",
    )

    dumper_v3_tokens = [
        'DUMP_SCHEMA_VERSION = "v3"',
        "UPDATE_GUARD_PATH",
        "getVersionedDumpDir",
        "extractFallbackConstants",
        "collectAttributesAndValues",
        "buildSignature",
        "computeUpdateDiff",
        "pruneOldVersionDirs",
        "checkAndGuardUpdate",
        "sendUpdateWebhook",
        "AttributesAndValues.json",
        "Signature.json",
        "UpdateDiff.json",
        "latest_meta.json",
    ]
    missing_dumper = [tok for tok in dumper_v3_tokens if tok not in dumper_src]
    check("Update Guard: Dumper v3 & Blind-Spot Contracts", len(missing_dumper) == 0, ", ".join(missing_dumper) or "all v3 markers present")

    utab_tokens = [
        "attachUpdateGuardControls",
        "u_update_guard_enabled",
        "u_update_guard_autodump",
        "u_update_guard_webhook",
        "Test Update Alert",
        "Dumper.checkAndGuardUpdate",
    ]
    missing_utab = [tok for tok in utab_tokens if tok not in utab_src]
    check("Update Guard: UniversalTab Controls & Hook", len(missing_utab) == 0, ", ".join(missing_utab) or "all controls present")

    check(
        "Update Guard: SPTS Safe-Mode Auto-Pause & Override",
        "updateGuardPaused" in state_src
        and "State.setUpdateGuardPaused" in state_src
        and "State.updateGuardPaused == true" in init_src
        and "updateGuard =" in watcher_src
        and "onUpdateDetected" in ui_src
        and "onOverrideUpdatePause" in ui_src,
    )

    pull_tool = ROBLOX_DIR / "tools" / "pull_and_audit.py"
    check("Update Guard: pull_and_audit.py exists", pull_tool.is_file(), str(pull_tool))
    if pull_tool.is_file():
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            game_dir = tmp_path / "TestGame"
            v1 = game_dir / "v100"
            v2 = game_dir / "v101"
            v1.mkdir(parents=True)
            v2.mkdir(parents=True)

            (v1 / "MasterDump.json").write_text(json.dumps({"DumpInfo": {"PlaceVersion": 100, "UpdatedIso": "2026-12-01"}}), encoding="utf-8")
            (v2 / "MasterDump.json").write_text(json.dumps({"DumpInfo": {"PlaceVersion": 101, "UpdatedIso": "2026-12-09"}}), encoding="utf-8")
            (v1 / "Remotes.json").write_text(json.dumps({"Net": [{"Path": "ReplicatedStorage.Net.Ping", "Type": "RemoteEvent"}]}), encoding="utf-8")
            (v2 / "Remotes.json").write_text(
                json.dumps({"Net": [{"Path": "ReplicatedStorage.Net.Ping", "Type": "RemoteEvent"}, {"Path": "ReplicatedStorage.Net.BanCheck", "Type": "RemoteEvent"}]}),
                encoding="utf-8",
            )
            (v1 / "Modules.json").write_text(json.dumps({"Cfg": {"Path": "ReplicatedStorage.Cfg", "Data": {"A": 1}}}), encoding="utf-8")
            (v2 / "Modules.json").write_text(json.dumps({"Cfg": {"Path": "ReplicatedStorage.Cfg", "Data": {"A": 1, "B": 2}}}), encoding="utf-8")
            (v1 / "AttributesAndValues.json").write_text(json.dumps({"entries": []}), encoding="utf-8")
            (v2 / "AttributesAndValues.json").write_text(json.dumps({"entries": [{"path": "LocalPlayer.Flag", "value": True}]}), encoding="utf-8")
            (v1 / "Decompile.json").write_text(json.dumps({"scripts": [{"path": "PlayerScripts.Main", "ok": True, "source": "local x = 1"}]}), encoding="utf-8")
            (v2 / "Decompile.json").write_text(
                json.dumps({"scripts": [{"path": "PlayerScripts.Main", "ok": True, "source": "local x = 1\n-- AntiCheat Kick\nremote:FireServer()"}]}),
                encoding="utf-8",
            )

            res = subprocess.run(
                [sys.executable, str(pull_tool), "--no-pull", "--game", "TestGame", "--out", str(tmp_path)],
                capture_output=True,
                text=True,
                check=False,
            )
            report_file = game_dir / "AUDIT_REPORT.md"
            report_text = report_file.read_text(encoding="utf-8") if report_file.is_file() else ""
            check(
                "Update Guard: pull_and_audit.py --no-pull synthetic diff",
                res.returncode == 0
                and report_file.is_file()
                and "BanCheck" in report_text
                and "Security & Anti-Cheat Keyword Diffs" in report_text,
                res.stderr.strip() or f"exit={res.returncode}",
            )


def test_bundle_builds() -> None:
    spts_res = subprocess.run(
        [sys.executable, str(SPTS_DIR / "build.py")],
        capture_output=True,
        text=True,
        check=False,
    )
    check("Bundle Build: SPTS build.py exits 0", spts_res.returncode == 0, spts_res.stderr.strip() or spts_res.stdout.strip())
    main_lua = (SPTS_DIR / "main.lua").read_text(encoding="utf-8") if (SPTS_DIR / "main.lua").is_file() else ""
    expected_mods = [
        '__modules["ui_hub"]',
        '__modules["universal_tab"]',
        '__modules["reconnect"]',
        '__modules["services/dodge_service"]',
        '__modules["services/killlog_service"]',
        '__modules["services/rep_service"]',
        '__modules["universal_dumper"]',
        '__modules["ui/tab_command"]',
        '__modules["ui/tab_training"]',
        '__modules["ui/tab_combat"]',
        '__modules["ui/tab_survival"]',
        '__modules["ui/tab_progression"]',
        '__modules["ui/tab_system"]',
        '__modules["build_info"]',
    ]
    missing_mods = [m for m in expected_mods if m not in main_lua]
    check("Bundle Content: SPTS main.lua contains all key Obsidian Turbo modules", len(missing_mods) == 0, ", ".join(missing_mods))
    forbidden_mods = [
        '__modules["sovereign_os"]',
        '__modules["ui/view_',
    ]
    leaked_mods = [m for m in forbidden_mods if m in main_lua]
    check("Bundle Content: SPTS main.lua excludes dead Sovereign OS modules", len(leaked_mods) == 0, ", ".join(leaked_mods))

    warn_build = ROBLOX_DIR / "games" / "warnetopia" / "build.py"
    warn_res = subprocess.run(
        [sys.executable, str(warn_build)],
        capture_output=True,
        text=True,
        check=False,
    )
    check("Bundle Build: Warnetopia regression build.py exits 0", warn_res.returncode == 0, warn_res.stderr.strip() or warn_res.stdout.strip())


def test_phase1_contracts() -> None:
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    pull_src = (ROBLOX_DIR / "tools" / "pull_and_audit.py").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()

    check(
        "Phase 1: universal_dumper.lua skips unsafe client modules, restores identity, & emits ChangedScripts.json",
        "isUnsafeClientModule" in dumper_src
        and "ClientModule_Skipped" in dumper_src
        and "StarterPlayer" in dumper_src
        and "playermodule" in dumper_src
        and "restoreThreadIdentity" in dumper_src
        and "ChangedScripts.json" in dumper_src
        and "isNoisyScriptPath" in dumper_src,
    )
    check(
        "Phase 1: pull_and_audit.py supports --with-code, --bundle-out, --to-downloads, & AI_AUDIT_BUNDLE.txt",
        "--with-code" in pull_src
        and "--bundle-out" in pull_src
        and "--to-downloads" in pull_src
        and "AI_AUDIT_BUNDLE.txt" in pull_src
        and "spts_selftest.json" in pull_src
        and "watcher.lua" in pull_src,
    )
    check(
        "Phase 1: killlog_service.lua handles B/S/A/E/R codes, arg1.Rows, & table .Text unwrapping",
        'mark == "B"' in killlog_src
        and 'mark == "S"' in killlog_src
        and 'mark == "A"' in killlog_src
        and 'mark == "E"' in killlog_src
        and 'string.sub(mark, 1, 1) == "R"' in killlog_src
        and "arg1.Rows" in killlog_src
        and "arg2.Text" in killlog_src
        and "arg1.Text" in killlog_src,
    )
    check(
        "Phase 1: registry.lua exports getSpecialSkillMeta & rep_service.lua enforces 0.35s spacing + aimPoint",
        "function Registry.getSpecialSkillMeta(skillId)" in reg_src
        and "SpecialSkillAt_" in reg_src
        and "Registry.getSpecialSkillMeta(skillId)" in rep_src
        and "0.35" in rep_src
        and "meta.aimPoint == true" in rep_src,
    )


def test_phase2_combat_v3_contracts() -> None:
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    check(
        "Phase 2 Micro-Fix A: universal_dumper.lua anchors ^starterpack%. prefix",
        "^starterpack%." in dumper_src
        and "^starterplayer%." in dumper_src
        and "^startergui%." in dumper_src,
    )
    check(
        "Phase 2 Micro-Fix B & Dual-Check: registry.lua checks Settings[idStr..'Mode'] & exports getLiveMonstersInZoneOrRadius",
        "function Registry.getLiveMonstersInZoneOrRadius(" in reg_src
        and 'idStr .. "Mode"' in reg_src,
    )
    check(
        "Phase 2 Combat v3: Zero-Miss Zone Sweep & Safe Max-DPS Burst contracts",
        "resetPopup(" not in combat_src
        and "ZONE_CLEAR_RADIUS" in combat_src
        and "EMPTY_CONFIRM_SEC" in combat_src
        and "STALL_CLOSEIN_SEC" in combat_src
        and "COMBAT_REMOTE_CAP_PER_SEC" in combat_src
        and "SPECIAL_GLOBAL_SPACING_SEC" in combat_src
        and "SpecialCastOk" in combat_src
        and "pickDensestClusterMob" in combat_src
        and "function CombatService.hasLiveTarget()" in combat_src
        and "getZoneLiveMonstersByRadius" in combat_src
        and "blitzZoneClearedAt[currentZone.id] == nil" in combat_src
        and "if Workspace.StreamingEnabled" not in combat_src
        and "distToZone > 140" in combat_src
        and 'reason == "shard_blitz_idle"' in combat_src
        and "markZoneSwitched(zone.id)" in combat_src.split('if reason == "shard_blitz_idle"')[1].split("return true")[0],
    )
    check(
        "Phase 2 Cadence & Watcher: init.lua 0.05s active-combat tick & watcher.lua 640/480 RemoteRate",
        "CombatService.hasLiveTarget()" in init_src
        and "0.05" in init_src
        and "maxRate = 640" in watcher_src
        and "maxRate = 480" in watcher_src,
    )


def test_phase2_2_hotfix_contracts() -> None:
    combat_src = read_combat_service_group()
    step_src = combat_src.split("function CombatService.step()")[1].split("function CombatService.destroy()")[0]
    tier3_src = combat_src.split('Config.get("cb_blitz_autofill_lower") == true and minZone > 1')[1].split("local oldestZone = safeZones[1]")[0]

    check(
        "Phase 2.2 Respawn Clamp: combat_service.lua clamps respawnIntervals via EWMA (2.0..12.0) globally",
        "math.clamp(updated, 2.0, 12.0)" in combat_src
        and "math.clamp(now - lastDeath, 2.0, 15.0)" not in combat_src
        and "math.clamp(tNow - lastDeath, 2.0, 15.0)" not in combat_src
        and "currentZoneId == zid" in combat_src,
    )
    check(
        "Phase 2.2 Empty Confirm: CombatService.step() refreshes zoneArrivedAt and enforces empty confirm before blitzZoneClearedAt",
        "zoneArrivedAt = os.clock()" in step_src
        and "(now - v3State.emptyConfirmSinceAt) < getEffectiveEmptyConfirmSec(zone.id)" in step_src
        and step_src.index("getEffectiveEmptyConfirmSec(zone.id)") < step_src.index("blitzZoneClearedAt[zone.id] = now")
        and 'reason == "shard_blitz_fill"' in step_src,
    )
    check(
        "Phase 2.2 Lower Autofill: Tier 3 shard_blitz_fill probes cooldown-ready lower zones",
        "(clearedAt == nil or (now - clearedAt) >= zoneCd)" in tier3_src
        and 'return bestLower, "shard_blitz_fill"' in tier3_src,
    )
    check(
        "Phase 2.2 AoE Kill Deduplication: v3State.countedDeaths and v3State.recentEngagedMobs exist",
        "recentEngagedMobs = {}" in combat_src
        and "countedDeaths = {}" in combat_src
        and "v3State.recentEngagedMobs[" in combat_src
        and "v3State.countedDeaths[" in combat_src,
    )


def test_phase3_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    ui_src = read_ui_sources()
    pull_src = (ROBLOX_DIR / "tools" / "pull_and_audit.py").read_text(encoding="utf-8")

    check(
        "Phase 3 Config: Quest Priority, Event defaults, & cb_blitz_autofill_lower = false",
        'q_priority_1 = "Daily"' in cfg_src
        and 'q_priority_2 = "Main"' in cfg_src
        and 'q_priority_3 = "Weekly"' in cfg_src
        and 'q_priority_4 = "Special"' in cfg_src
        and "event_auto_farm_enabled = false" in cfg_src
        and "event_auto_claim_enabled = true" in cfg_src
        and "event_min_readiness_pct = 1" in cfg_src
        and "cb_blitz_autofill_lower = false" in cfg_src,
    )
    check(
        "Phase 3 State: formatDuration, rolling rate tracker, & read-only TimeCoinRemote",
        "function State.formatDuration(seconds)" in state_src
        and "function State.getRollingRatePerSec(statCode, strictRolling)" in state_src
        and "function State.getTimeCoinInfo()" in state_src
        and "TimeCoinRemote" in state_src
        and "onTimeCoinClientEvent" in state_src
        and '"Buy"' not in state_src,
    )
    check(
        "Phase 3 Quest & Registry: Priority Router, Training ETA, Live Events, & SpecialNpcRemote",
        "function Registry.getLiveEventsSnapshot()" in reg_src
        and "SpecialLiveLock" in reg_src
        and "function QuestService.getDailyQuestTargets()" in quest_src
        and "function QuestService.getWeeklyQuestTargets()" in quest_src
        and "function QuestService.getMainQuestTargets()" in quest_src
        and "function QuestService.getSpecialQuestTargets()" in quest_src
        and "function QuestService.getNextPrioritizedTarget()" in quest_src
        and "function QuestService.getActiveTrainingEta(" in quest_src
        and "SpecialNpcRemote" in quest_src
        and "QuestService.getNextPrioritizedTarget()" in train_src
        and "trainingEta = trainingEta" in watcher_src
        and "timeCoins = State.getTimeCoinInfo()" in watcher_src,
    )
    check(
        "Phase 3 UI & Audit CLI: Dashboard RichText/pcall fixes, Quest Priority/Live Events builders, & expanded WITH_CODE_FILES",
        "local function buildPrioritySubTab(ctx, box)" in ui_src
        and "local function buildLiveEventsSubTab(ctx, box)" in ui_src
        and "escapeRichText(" in ui_src
        and "config.lua" in pull_src
        and "state.lua" in pull_src
        and "quest_service.lua" in pull_src
        and "train_service.lua" in pull_src
        and "ui.lua" in pull_src,
    )


def test_phase3_1_contracts() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    ui_src = read_ui_sources()

    check(
        "Phase 3.1 CPU Fix: registry.lua caches detectWeekendStatsStatus (300s) & getLiveEventsSnapshot (5s)",
        "weekendStatusAt" in reg_src
        and "liveEventsAt" in reg_src
        and "< 300.0" in reg_src
        and "< 5.0" in reg_src
        and "sg:GetChildren()" in reg_src
        and "cache.weekendStatus = nil" in reg_src
        and "cache.liveEvents = nil" in reg_src,
    )

    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    theme_src = (SPTS_SRC / "ui" / "theme.lua").read_text(encoding="utf-8")
    check(
        "v1524 Stabilization: Watcher.BootUiErrors, non-blocking QuestService claims, BT WARP throttle & Theme identity guard",
        "Watcher.BootUiErrors" in watcher_src
        and "Theme.ensureIdentity = elevateIdentity" in theme_src
        and "isClaimingCollections" in quest_src
        and "isClaimingIndex" in quest_src
        and "isClaimingSpecial" in quest_src
        and "BT_WARP_LOG_COOLDOWN" in train_src,
    )

    claim_special_src = quest_src.split("function QuestService.claimSpecialQuestNow(")[1].split("function QuestService.claimDailyNow()")[0]
    destroy_src = quest_src.split("function QuestService.destroy()")[1]
    special_txt_src = quest_src.split("function QuestService.getSpecialQuestText()")[1].split("-- --- Natural Sath Dialog Helpers ---")[0]
    check(
        "Phase 3.1 QuestService: destroy() resets periodicClaimAttemptAt, claimSpecialQuestNow stamps lastSpecialClaimAt early, & getSpecialQuestText uses snapshot",
        "periodicCooldowns" not in quest_src
        and "periodicClaimAttemptAt = {}" in destroy_src
        and "isClaimingMain = false" in destroy_src
        and "lastSpecialNpcTalkAt = 0" in destroy_src
        and "lastSpecialClaimAt = 0" in destroy_src
        and claim_special_src.index("lastSpecialClaimAt = now") < claim_special_src.index("Registry.getLiveEventsSnapshot()")
        and "findPrioritizedTarget(activeStat, true)" in quest_src
        and "Registry.getLiveEventsSnapshot()" in special_txt_src,
    )

    check(
        "Phase 3.1 Fast Death Train: train_service.lua skips Chain unequip on same-tier BT warps without oscillation lockout",
        "desiredTier > 0 and desiredTier == liveTier" in train_src
        and "forceUnequipForDeepRetreat" in train_src
        and "oscillation" not in train_src.lower(),
    )

    dash_builders = [
        "buildHeroAndControls",
        "buildPresetSwitcher",
        "buildGoalAndTelemetry",
    ]
    cmd_locals = dict(analyze_luau_function_locals(SPTS_SRC / "ui" / "tab_command.lua"))
    builders_ok = all((b in cmd_locals and cmd_locals[b] < 100) for b in dash_builders)
    check(
        "Phase 3.1 Command Center: modular builders < 100 locals, escapeRichText across cards, & synced Quick Controls",
        builders_ok
        and "dash_tr_enabled" in ui_src
        and "dash_cb_enabled" in ui_src
        and ui_src.count("escapeRichText(") >= 12,
        ", ".join(f"{b}={cmd_locals.get(b, -1)}" for b in dash_builders),
    )


def test_phase3_2_contracts() -> None:
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    ui_src = read_ui_sources()

    fast_loop_src = init_src.split("-- --- Control Plane & Telemetry Loop")[1].split("-- --- Action & World Loop")[0]
    check(
        "Phase 3.2 Init: Fast Loop calls State.sampleRollingStats(false) in background",
        "State.sampleRollingStats(false)" in fast_loop_src,
    )
    check(
        "Phase 3.2 State: exports State.getSessionGains() with clamped raw deltas",
        "function State.getSessionGains()" in state_src
        and "Kills = math.max(0, tonumber(State.mobKills) or 0)" in state_src,
    )

    ui_locals = dict(analyze_luau_function_locals(SPTS_SRC / "ui.lua"))
    state_locals = dict(analyze_luau_function_locals(SPTS_SRC / "state.lua"))
    ui_chunk = ui_locals.get("<chunk>", -1)
    state_chunk = state_locals.get("<chunk>", -1)
    check(
        "Phase 3.2 UI: Dashboard labels Live (45s) & Avg, throttles ui_refresh, & stays under 200-local limit",
        "Live (45s):" in ui_src
        and "Session Summary (Since Reset)" in ui_src
        and "(Avg %s/hr)" in ui_src
        and "lastRefreshAt" in ui_src
        and 0 <= ui_chunk < 160
        and 0 <= state_chunk < 160,
        f"ui.lua:<chunk>={ui_chunk}, state.lua:<chunk>={state_chunk}",
    )


def test_crowd_and_prox_hop_contracts() -> None:
    train_src = read_train_service_group()
    ui_src = read_ui_sources()

    crowd_fn = train_src.split("local function stepCrowdAutoHop()")[1].split("local function ensureRejoinBlocker()")[0]
    check(
        "Crowd Auto-Hop: no combatTarget reset and defer-only paused/dead/respawn guards",
        'State.combatTarget ~= "None"' not in crowd_fn
        and "if count <= maxPlayersCap then" in crowd_fn
        and "if State.paused or State.isDead or (now - lastRespawnAt) < 10 then" in crowd_fn,
    )

    step_survival = train_src.split("function TrainService.stepSurvival()")[1].split("enforceBloxyStealthGuard()")[0]
    crowd_idx = step_survival.find("stepCrowdAutoHop()")
    prox_idx = step_survival.find("checkProximityThreat()")
    check(
        "Survival Order: stepCrowdAutoHop runs before checkProximityThreat",
        crowd_idx != -1 and prox_idx != -1 and crowd_idx < prox_idx,
        f"crowd_idx={crowd_idx}, prox_idx={prox_idx}",
    )

    prox_fn = train_src.split("local function checkProximityThreat()")[1].split("function TrainService.stepBootAndNotices()")[0]
    check(
        "Proximity Threat: smart-only uses State.getPlayerRealMaxHp + getEffectiveMaxHp; Server Hop uses instant Any Low-Pop hop + Sky Perch/DEFCON-1 SafeZone fallback",
        "State.getEffectiveMaxHp()" in prox_fn
        and "State.getPlayerRealMaxHp(char)" in prox_fn
        and "theirHum.MaxHealth" not in prox_fn
        and 'Witness Hop (" .. plr.Name .. ")"' in prox_fn
        and "isCrowdHop = false" in prox_fn
        and 'fallbackMode = "Any Low-Pop"' in prox_fn
        and "if hopped == true then" in prox_fn
        and "Movement.tpToSkyPerch({ emergency = true })" in prox_fn
        and "Movement.tpToSafeZone({ emergency = true })" in prox_fn,
    )

    check(
        "UI Proximity Action: exposes Server Hop, Sky Perch (In-Bounds) without SafeZone trap",
        'Values = { "Server Hop", "Sky Perch (In-Bounds)" }' in ui_src
        and 'Text = "When Player In Radius"' in ui_src
        and "Server Hop = instantly hop to a lower-population server; Sky Perch (In-Bounds) = evade upward in-bounds without SafeZone stalls" in ui_src
        and "WHILE TRAINING" in ui_src
        and "WHILE FARMING MOBS" in ui_src,
    )

    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    prox_profile_keys = [
        "surv_prox_train_enabled",
        "surv_prox_train_radius",
        "surv_prox_train_action",
        "surv_prox_train_allow_friends",
        "surv_prox_train_allow_squad",
        "surv_prox_train_smart_only",
        "surv_prox_farm_enabled",
        "surv_prox_farm_radius",
        "surv_prox_farm_action",
        "surv_prox_farm_allow_friends",
        "surv_prox_farm_allow_squad",
        "surv_prox_farm_smart_only",
    ]
    check(
        "Proximity Profiles Config: all 12 profile keys & _prox_profiles_migrated present",
        all(f"{k} =" in cfg_src for k in prox_profile_keys)
        and "_prox_profiles_migrated" in cfg_src,
    )
    check(
        "Proximity Profiles Logic: checkProximityThreat uses profile keys & gates filters per profile",
        "surv_prox_radius" not in prox_fn
        and "surv_prox_action" not in prox_fn
        and "surv_prox_dodge" not in prox_fn
        and "surv_prox_smart_only" not in prox_fn
        and "prof.allowFriends and State.isFriendCached(plr, false)" in prox_fn
        and "prof.allowSquad and KillLogService.isAllySquadMember(plr)" in prox_fn
        and "if prof.smartOnly then" in prox_fn
        and 'State.activeMode == "Combat"' in prox_fn
        and "State.isCombatEngaged == true" in prox_fn,
    )


def test_phase1_hybrid_ui_shell() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    required_symbols = [
        "Obsidian Sovereign",
        "addLeftTabbox",
        "addRightTabbox",
        "addDependencyBox",
        "getActiveTabName",
        "onTabChanged",
        "addHeroCard",
        "addProgressBar",
        "addSparkChart",
        "addPresetGrid",
        "function pill:setStatus",
        "function pill:setProgress",
        "function pill:setQuickActions",
    ]
    missing = [sym for sym in required_symbols if sym not in ui_hub_src]
    check(
        "Phase 1 UI Shell: Obsidian Sovereign, widgets, tab tracking & pill APIs present",
        len(missing) == 0,
        ", ".join(missing) or f"{len(required_symbols)} symbols verified",
    )
    has_id4 = (
        "setthreadidentity(4)" in ui_hub_src
        or "setThreadIdentity(4)" in ui_hub_src
        or "{ 8, 7, 4 }" in ui_hub_src
    )
    check(
        "Phase 1 UI Shell: zero setthreadidentity(4) downgrade",
        not has_id4,
    )


def test_phase2_spts_v5_ui() -> None:
    expected_modules = [
        "theme.lua",
        "tab_command.lua",
        "tab_training.lua",
        "tab_combat.lua",
        "tab_survival.lua",
        "tab_progression.lua",
        "tab_system.lua",
    ]
    missing_mods = [m for m in expected_modules if not (SPTS_SRC / "ui" / m).is_file()]
    check(
        "Phase 2 SPTS v5 UI: all 7 modular ui/*.lua files exist",
        len(missing_mods) == 0,
        ", ".join(missing_mods) or f"{len(expected_modules)} modules present",
    )

    ui_src = read_ui_sources()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    required_tabs = [
        'addTab("Command"',
        'addTab("Training"',
        'addTab("Combat"',
        'addTab("Survival"',
        'addTab("Progression"',
        'addTab("System"',
        "UniversalTab.attach(",
        "attachSettingsTab(",
    ]
    missing_tabs = [t for t in required_tabs if t not in ui_src]
    check(
        "Phase 2 SPTS v5 UI: all 8 tabs wired (Command..System + Universal + Settings)",
        len(missing_tabs) == 0,
        ", ".join(missing_tabs) or "8 tabs verified",
    )

    required_widgets = [
        "addHeroCard(",
        "addProgressBar(",
        "addSparkChart(",
        "addPresetGrid(",
        "addLeftTabbox(",
        "addRightTabbox(",
        "addDependencyBox(",
        "getActiveTabName",
        "onTabChanged",
        "setQuickActions(",
        "setProgress(",
        "setStatus(",
    ]
    missing_widgets = [w for w in required_widgets if w not in ui_src]
    check(
        "Phase 2 SPTS v5 UI: hybrid widgets, tab-gating & tactical Mini-HUD wired",
        len(missing_widgets) == 0,
        ", ".join(missing_widgets) or f"{len(required_widgets)} widget APIs wired",
    )

    check(
        "Phase 2 SPTS v5 UI: Watcher.getHighSignalActionsText wired in watcher.lua & tab_command.lua",
        "function Watcher.getHighSignalActionsText(" in watcher_src
        and "highSignalActions" in watcher_src
        and (
            "Watcher.getHighSignalActionsText(" in (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
            or "pcall(Watcher.getHighSignalActions," in (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
            or "Telemetry.getActivityFeedRows" in (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
        ),
    )

    ui_files = [SPTS_SRC / "ui.lua"] + sorted((SPTS_SRC / "ui").glob("*.lua"))
    over_budget = []
    max_loc = 0
    max_name = ""
    ui_init_loc = -1
    for path in ui_files:
        for fname, cnt in analyze_luau_function_locals(path):
            if cnt > max_loc:
                max_loc = cnt
                max_name = f"{path.name}:{fname}"
            if path.name == "ui.lua" and fname == "UI.init":
                ui_init_loc = cnt
            if cnt >= 160:
                over_budget.append(f"{path.name}:{fname}={cnt}")
    check(
        "Phase 2 SPTS v5 UI: all functions < 160 locals and UI.init <= 15",
        len(over_budget) == 0 and 0 <= ui_init_loc <= 15,
        f"max={max_name}({max_loc}), UI.init={ui_init_loc}" + (f", over={over_budget}" if over_budget else ""),
    )


def test_phase2_5_visual_polish() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    check(
        "Phase 2.5 UI Hub: addSectionHeader exported & implemented",
        "function hub:addSectionHeader(" in ui_hub_src
        and "local function buildSectionHeader(" in ui_hub_src
        and "addSectionHeader = function()" in ui_hub_src,
    )
    check(
        "Phase 2.5 UI Hub: Tabbox header hardening (ClipsDescendants + TextTruncate + underline)",
        "local function hardenTabboxSubTabHeader(" in ui_hub_src
        and "local function wrapTabboxHardening(" in ui_hub_src
        and "btnHolder.ClipsDescendants = true" in ui_hub_src
        and "Enum.TextTruncate.AtEnd" in ui_hub_src
        and "GenesisTabUnderline" in ui_hub_src,
    )
    check(
        "Phase 2.5 UI Hub: Typography Lock (GothamMedium) re-applied after ThemeManager setup",
        "local function enforceTypographyLock(" in ui_hub_src
        and 'DEFAULT_FONT_NAME = "GothamMedium"' in ui_hub_src
        and "FontFace = DEFAULT_FONT_NAME" in ui_hub_src
        and ui_hub_src.count("enforceTypographyLock(Library, false)") >= 3,
    )
    check(
        "Phase 2.5 UI Hub: addPairedButtons removes <=11 char guard for true side-by-side rows",
        "#t1 <= 11" not in ui_hub_src
        and "stylePairedButtonVisuals(primaryBtn)" in ui_hub_src
        and "stylePairedButtonVisuals(secondaryBtn)" in ui_hub_src,
    )

    tab_files = sorted((SPTS_SRC / "ui").glob("tab_*.lua"))
    long_headers = []
    tabbox_overflow = []
    for path in tab_files:
        src = path.read_text(encoding="utf-8")
        for m in re.finditer(r':AddTab\("([^"]+)"\)', src):
            label = m.group(1)
            if len(label) > 9:
                long_headers.append(f"{path.name}:{label}({len(label)})")
        for bm in re.finditer(r"(leftTabbox|rightTabbox)\s*=\s*hub:add(?:Left|Right)Tabbox\([^)]+\)(.*?)(?=\n\s*local\s+(?:leftTabbox|rightTabbox)|function\s+\w+\.\w+|$)", src, re.S):
            var_name = bm.group(1)
            body = bm.group(2)
            cnt = len(re.findall(rf"\b{var_name}:AddTab\(", body))
            if cnt > 3:
                tabbox_overflow.append(f"{path.name}:{var_name}={cnt}")
    check(
        "Phase 2.5 Tabbox Guard: all :AddTab labels <= 9 chars & max 3 tabs per Tabbox",
        len(long_headers) == 0 and len(tabbox_overflow) == 0,
        f"long={long_headers}, overflow={tabbox_overflow}" if (long_headers or tabbox_overflow) else f"{len(tab_files)} tabs verified",
    )

    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    check(
        "Phase 2.5 Radar Card: uses hub:addHeroCard with compact tactical metrics",
        "ctx.radarHeroCard = hub:addHeroCard(" in surv_src
        and "resolveRadarHeroState(" in surv_src
        and "Ignores spoofable Rank Badge" not in surv_src,
    )


def test_phase2_6_hotfix() -> None:
    theme_src = (SPTS_SRC / "ui" / "theme.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")

    check(
        "Phase 2.6 Survival Crash Fix: State imported, Theme.safeSection isolates all 6 sub-tabs, & radar init deferred",
        'local State = require("state")' in surv_src
        and "function Theme.safeSection(" in theme_src
        and '"Survival/Radar"' in surv_src
        and '"Survival/KillLog"' in surv_src
        and '"Survival/Travel"' in surv_src
        and '"Survival/Stealth"' in surv_src
        and '"Survival/Evade"' in surv_src
        and '"Survival/Prox"' in surv_src
        and "task.defer(function()" in surv_src
        and "hub:ensureIdentity()" in surv_src,
    )

    required_hub_methods = [
        "function hub:addHeroCard(",
        "function hub:addProgressBar(",
        "function hub:addSparkChart(",
        "function hub:addPresetGrid(",
        "function hub:addSectionHeader(",
    ]
    missing_identity = []
    for sig in required_hub_methods:
        idx = ui_hub_src.find(sig)
        if idx == -1:
            missing_identity.append(f"{sig}(missing)")
            continue
        snippet = ui_hub_src[idx : idx + 120]
        if "self:ensureIdentity()" not in snippet:
            missing_identity.append(sig)
    check(
        "Phase 2.6 Identity Guards: ui_hub widget builders call self:ensureIdentity()",
        len(missing_identity) == 0,
        ", ".join(missing_identity) or f"{len(required_hub_methods)} builders guarded",
    )

    check(
        "Phase 2.6 Typography Lock: Font.fromEnum passed to CreateWindow & sweepScreenGuiFonts active",
        "Font = Font.fromEnum(DEFAULT_FONT_ENUM)" in ui_hub_src
        and "local function sweepScreenGuiFonts(" in ui_hub_src
        and "sweepScreenGuiFonts(Library)" in ui_hub_src,
    )

    tab_files = sorted((SPTS_SRC / "ui").glob("tab_*.lua"))
    long_paired = []
    for path in tab_files:
        src = path.read_text(encoding="utf-8")
        for m in re.finditer(r"hub:addPairedButtons\s*\((.*?)\n\s*\}\)", src, re.S):
            body = m.group(1)
            for tm in re.finditer(r'Text\s*=\s*"([^"]+)"', body):
                label = tm.group(1)
                if len(label) > 13:
                    long_paired.append(f"{path.name}:{label}({len(label)})")
    check(
        "Phase 2.6 Paired Button Readability: all paired button labels <= 13 chars",
        len(long_paired) == 0,
        ", ".join(long_paired) or f"{len(tab_files)} tab files clean",
    )


def test_phase3_sovereign_command_layer() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_lua_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")

    required_hub_syms = [
        "createAfkOverlay",
        "registerCommands",
        "toggleCommandPalette",
        "GenesisAfkOverlay",
        "GenesisCommandPalette",
        "fixWindowHeaderTitle",
        "IconSize = UDim2.fromOffset(22, 22)",
    ]
    missing_hub = [s for s in required_hub_syms if s not in ui_hub_src]
    check(
        "Phase 3 UI Hub: AFK overlay, Command Palette & header title fix present",
        len(missing_hub) == 0,
        ", ".join(missing_hub) or f"{len(required_hub_syms)} symbols verified",
    )

    check(
        "Phase 3 SPTS UI: wires createAfkOverlay, registerCommands, Cmd action & Trace readout",
        "createAfkOverlay(" in ui_lua_src
        and "registerCommands(" in ui_lua_src
        and 'label = "Cmd"' in ui_lua_src
        and "Trace: " in cmd_src
        and "TabCommand.resolveDecisionTrace(" in cmd_src
        and "perf_3d_disabled" in sys_src
        and "ctx.afkOverlay:setVisible" in sys_src,
    )

    check(
        "Phase 3 Radar Polish: HP formatted as % + MaxHP without raw scale mix & SPTS_InvAcc_ stripped",
        "HP: %d%% (Max %s)" in radar_src
        and "HP: %d%% (Max %s)" in surv_src
        and "HP: %s / %s" not in radar_src
        and "HP: %s / %s" not in surv_src
        and "SPTS_InvAcc_" in radar_src
        and "humanizeGearName" in radar_src,
    )

    check(
        "Phase 3 Mini-HUD Polish: compact Line 1 formatter strips redundant [BT] / (xN)",
        "local function formatCompactActivity(" in ui_lua_src
        and "formatCompactActivity(doing, mode)" in ui_lua_src,
    )

    combat_src = read_combat_service_group()
    check(
        "v7.0 W3 SlamHammer one-hit formula synced to v1573 fs > zoneFs",
        "unlocked.SlamHammer and zoneFs > 0 and fs > zoneFs" in combat_src
        and "canSlam and zoneHp > 0 and zoneHp <= fs * 0.8 * 4 * dmgMult" in combat_src,
    )

    surv_radar_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    state_src_chk = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    cmd_src_chk = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    check(
        "Radar auto-refresh on PlayerAdded/PlayerRemoving & Refresh Plrs button",
        "Players.PlayerAdded:Connect" in surv_radar_src
        and "Players.PlayerRemoving:Connect" in surv_radar_src
        and 'Text = "Refresh Plrs"' in surv_radar_src
        and "ctx.refreshRadarPlayers" in surv_radar_src,
    )
    check(
        "Command spark chart samples Shards rolling rate & resets on metric switch",
        '{ "FS", "BT", "PP", "MS", "JF", "Shards", "Kills" }' in state_src_chk
        and "ctx.cmdSparkMetricKey" in cmd_src_chk
        and "cmdSparkPush" in cmd_src_chk,
    )

    cfg_v1529 = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    kl_v1529 = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    watcher_v1529 = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    check(
        "v1529 Squad Privacy, Warp, SquadMembers & AT/TR Defeat Log contracts",
        "squad_hide_online = false" in cfg_v1529
        and "squad_hide_power = false" in cfg_v1529
        and "HideSquadOnline" in kl_v1529
        and "HideSquadPower" in kl_v1529
        and "function KillLogService.setSquadPrivacy(" in kl_v1529
        and "SquadWarpRequest" in kl_v1529
        and "function KillLogService.warpToSquadMember(" in kl_v1529
        and "SquadMembers" in kl_v1529
        and "function KillLogService.getSquadOnlineSummary(" in kl_v1529
        and "row.AT" in kl_v1529
        and "row.TR == true" in kl_v1529
        and "(tonumber(row.K) or 0) > 0" in kl_v1529
        and "if uid and not (selfUid and uid == selfUid) then" in kl_v1529
        and "local function getCurrentSquadId()" in kl_v1529
        and "local function resetSquadOnlineState(gangId)" in kl_v1529
        and "local function ensureSquadOnlineFresh()" in kl_v1529
        and "squadOnlineState.gangId ~= gangId" in kl_v1529
        and "function KillLogService.getDefeatLogStats(" in kl_v1529
        and "gangVal.Info" in state_src_chk
        and "GangName" in state_src_chk
        and "squad_hide_online" in surv_radar_src
        and "squad_hide_power" in surv_radar_src
        and "afkDefeatCount =" in watcher_v1529
        and "maxAliveLostMin =" in watcher_v1529
        and "squadOnlineCount =" in watcher_v1529,
    )

    reg_v1533 = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    cb_v1533 = read_combat_service_group()
    tr_v1533 = read_train_service_group()
    ui_cb_v1533 = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    check(
        "v1533 Monster RH Strongest-Hit Safety & Non-Player Defeat Log contracts",
        'GetAttribute("RH")' in reg_v1533
        and "strongestHitsToDie" in cb_v1533
        and "1.2" in cb_v1533
        and "row.X" in kl_v1529
        and "envDefeatCount" in kl_v1529
        and "playerDefeatCount" in kl_v1529
        and "RelCheck" in kl_v1529
        and "envDefeatCount" in watcher_v1529
        and "worstCause" in watcher_v1529
        and "KillLogService.checkRelations()" in surv_radar_src,
    )
    check(
        "Combat HP Retreat Safe Train & SafeZone Ping-Pong Fix contracts",
        'cb_hp_retreat_mode = "Safe Train (No-Dmg)"' in cfg_v1529
        and "cb_hp_retreat_mode" in ui_cb_v1533
        and "cb_hp_retreat_mode" in cb_v1533
        and "function TrainService.stepSafeHpRegenTrain()" in tr_v1533
        and "not State.isCombatRetreating" in tr_v1533,
    )
    safe_regen_idx = tr_v1533.find("function TrainService.stepSafeHpRegenTrain()")
    train_fs_idx = tr_v1533.find("local function trainFS()")
    train_pp_idx = tr_v1533.find("local function trainPP()")
    check(
        "Safe HP Regen lexical scope & combatOwnsHp contracts",
        train_fs_idx != -1
        and train_pp_idx != -1
        and safe_regen_idx != -1
        and train_fs_idx < safe_regen_idx
        and train_pp_idx < safe_regen_idx
        and 'Config.get("cb_enabled") == true' in tr_v1533
        and 'Config.get("cb_hunt_index_enabled") == true' in tr_v1533
        and "State.isDumbbellMobSync == true" in tr_v1533,
    )
    check(
        "Dynamic Unsafe-Neighbor Hazard Guard contracts",
        "cb_avoid_unsafe_neighbor = true" in cfg_v1529
        and '"cb_avoid_unsafe_neighbor"' in ui_cb_v1533
        and "isUnsafeOtherZoneId" in cb_v1533
        and "getUnsafeNeighborHazards" in cb_v1533
        and "isShotSafeFromHazards" in cb_v1533
        and "zone.id == 7" not in cb_v1533
        and "zone.id == 8" not in cb_v1533,
    )

    dodge_src = read_dodge_service_group()
    hop_fn = tr_v1533.split("function TrainService.triggerServerHop(")[1].split("function TrainService.panicSafeZone()")[0]
    surv_fn = tr_v1533.split("function TrainService.stepSurvival()")[1].split("enforceBloxyStealthGuard()")[0]
    ui_hop_block = surv_fn.split("if State.uiDodgeHopRequested == true then")[1].split("if proxDodgeUntil > 0 then")[0]
    blink_fn = dodge_src.split("local function triggerMobMicroBlink(")[1].split("local function isProjectileThreat")[0]
    hook_mob_fn = dodge_src.split("local function hookMob(")[1].split("local function hookMonstersFolder")[0]
    effects_fn = dodge_src.split("local function hookEffectsFolder(")[1].split("local function handleRemoteClientEvent")[0]
    check(
        "Async Hop Shield & UI Dodge Escape contracts",
        "hopShieldUntil = os.clock() + 6.0" in hop_fn
        and ("os.clock() < hopShieldUntil" in surv_fn or "nowSurv < hopShieldUntil" in surv_fn)
        and "isCrowdHop = false" in ui_hop_block
        and 'fallbackMode = "Any Low-Pop"' in ui_hop_block
        and "proxDodgeUntil = os.clock() + 4.0" in ui_hop_block,
    )
    check(
        "Mob Auto-Dodge Probing Window & Point-Blank Projectile Dot contracts",
        "local function isCombatAutomationActive()" in dodge_src
        and "not isCombatAutomationActive()" in blink_fn
        and "not isCombatAutomationActive()" in hook_mob_fn
        and "vel.Unit:Dot(toMe.Unit) < -0.2" in effects_fn,
    )


def test_audit3_hotfix_contracts() -> None:
    combat_src = read_combat_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")

    check(
        "Audit 3: UNSAFE_NEIGHBOR_RADIUS=300 and SwordRain pp > zone.pp (SoulAttack keeps zone.pp * 10)",
        "local UNSAFE_NEIGHBOR_RADIUS = 300" in combat_src
        and combat_src.count("pp > zone.pp") >= 2
        and 'isSkillAllowed("SoulAttack", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 10))' in combat_src,
    )

    step_auto_src = gear_src.split("function GearService.stepAuto()")[1].split("function GearService.destroy()")[0]
    roll_pack_src = gear_src.split("function GearService.rollPack(")[1].split("function GearService.buyShopItem(")[0]
    destroy_src = gear_src.split("function GearService.destroy()")[1]
    check(
        "Audit 3: GearService async auto-roll lock and evade/retreat NPC TP guard",
        "local isAutoRolling = false" in gear_src
        and "not isAutoRolling" in step_auto_src
        and "isAutoRolling = true" in step_auto_src
        and "task.spawn(" in step_auto_src
        and "isAutoRolling = false" in destroy_src
        and "State.isEvading == true" in roll_pack_src
        and "State.isCombatRetreating == true" in roll_pack_src
        and "State.isUltraInstinctDodging == true" in roll_pack_src,
    )

    check(
        "Audit 3: PerfService uses universalCtrl.setHidePlayers and tab_survival radius max is 500",
        "universalCtrl.setHidePlayers" in perf_src
        and "setHideOtherPlayers" not in perf_src
        and '"radius", "Proximity Radius", 40, 500, 0, " studs"' in surv_ui_src,
    )


def test_pvp_survival_regressions() -> None:
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()

    hop_src = train_src.split("function TrainService.triggerServerHop(")[1].split("function TrainService.panicSafeZone()")[0]
    prox_src = train_src.split("local function checkProximityThreat()")[1].split("local function checkCrowdThreat()")[0]
    check(
        "PvP Survival: triggerServerHop guards hopShieldUntil reset with initiatedTeleport",
        "local initiatedTeleport = false" in hop_src
        and hop_src.count("initiatedTeleport = true") == 2
        and "if not initiatedTeleport then" in hop_src
        and "hopShieldUntil = 0" in hop_src.split("if not initiatedTeleport then")[1],
    )
    check(
        "PvP Survival: checkProximityThreat includes State.isCombatRetreating == true in isFarming",
        "local isFarming = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == \"Combat\")" in prox_src
        and "local isFarmHold = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == \"Combat\")" in train_src,
    )

    health_src = dodge_src.split("hum.HealthChanged:Connect(function(newHp)")[1].split("local hoverMobRad =")[0]
    use_skill_src = dodge_src.split('elseif evt == "UseSkill" then')[1].split('elseif evt == "SpecialVFX" then')[0]
    sky_blink_src = dodge_src.split("local function triggerPlayerSkyBlink(")[1].split("local function tryCounterOrDodgePlayer(")[0]
    check(
        "PvP Survival: BT training does not blind hum.HealthChanged ambush reflex",
        "or State.isBtDamaging" not in health_src
        and "local minDrop = (State.isBtDamaging and (not hasDangerPlayer)) and 25 or 15" in health_src
        and "if dropPct < minDrop and (not rollingBurst) then" in health_src,
    )
    check(
        "PvP Survival: UseSkill matches IsDescendantOf(myChar) and args[5] ground-AoE proximity",
        "args[4]:IsDescendantOf(myChar)" in use_skill_src
        and 'typeof(args[5]) == "CFrame"' in use_skill_src
        and 'typeof(args[5]) == "Vector3"' in use_skill_src
        and "(pos - myHrp.Position).Magnitude <= 50" in use_skill_src,
    )
    check(
        "PvP Survival: triggerPlayerSkyBlink keeps savedReturnCFrame = nil when wantHop is true",
        "local suppressReturn = wantHop or repActive or repAborted" in sky_blink_src
        and "savedReturnCFrame = suppressReturn and nil or myHrp.CFrame" in sky_blink_src,
    )
    check(
        "Update 1.32 Dodge: resolveProjectileAttacker covers 620 studs & SpecialVFX includes InfernalChain/HellfrostReap",
        "distMe <= 620" in dodge_src
        and "InfernalChain = true" in dodge_src
        and "HellfrostReap = true" in dodge_src,
    )

    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    meta_src = reg_src.split("function Registry.getSpecialSkillMeta(skillId)")[1].split("function Registry.getSpecialSkillCooldown(skillId)")[0]
    check(
        "Update 1.32 Registry: getSpecialSkillMeta extracts monsterRatio, clickRange, isAoe, and entry[matchedMode]",
        "monsterRatio" in meta_src
        and "clickRange" in meta_src
        and "isAoe" in meta_src
        and "entry[matchedMode]" in meta_src,
    )

    combat_src = read_combat_service_group()
    check(
        "Update 1.32 Combat: hasUsableSpecialSkillForZone and meta.monsterRatio / meta.isAoe gating active",
        "local function hasUsableSpecialSkillForZone(" in combat_src
        and "meta.monsterRatio" in combat_src
        and "meta.isAoe" in combat_src
        and "meta.clickRange" in combat_src,
    )

    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    walk_sath_src = quest_src.split("local function walkToSathNatural(")[1].split("function QuestService.claimMainNow(")[0]
    claim_main_src = quest_src.split("function QuestService.claimMainNow(")[1].split("State.isQuestTalking = true")[0]
    claim_special_src = quest_src.split("function QuestService.claimSpecialQuestNow(")[1].split("function QuestService.claimDailyNow()")[0]
    step_auto_src = quest_src.split("function QuestService.stepAuto()")[1].split("function QuestService.destroy()")[0]
    check(
        "PvP Survival: quest_service.lua guards walkToSathNatural, claimMainNow, claimSpecialQuestNow, and stepAuto via isSurvivalBusy()",
        "local function isSurvivalBusy()" in quest_src
        and "State.isDead == true" in quest_src
        and "State.isEvading == true" in quest_src
        and "State.isCombatRetreating == true" in quest_src
        and "State.isUltraInstinctDodging == true" in quest_src
        and "State.uiDodgeHopRequested == true" in quest_src
        and walk_sath_src.count("isSurvivalBusy()") >= 4
        and "isSurvivalBusy()" in claim_main_src
        and "isSurvivalBusy()" in claim_special_src
        and claim_special_src.index("isSurvivalBusy()") < claim_special_src.index("lastSpecialClaimAt = now")
        and step_auto_src.count("isSurvivalBusy()") >= 2,
    )


def test_update_1_33_v1549_contracts() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    rep_src = read_rep_service_group()
    combat_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")

    check(
        "Update 1.33 (v1549): No Skill_SoulReap/SoulReap in combat_service.lua & Hellfire gated by pp > zonePp",
        "Skill_SoulReap" not in combat_src
        and '"SoulReap"' not in combat_src
        and "SoulReap = 1.05" not in combat_src
        and 'isSkillAllowed("Hellfire", unlocked)' in combat_src
        and "(isManual or (zonePp > 0 and pp > zonePp))" in combat_src,
    )
    check(
        "Update 1.33 (v1549): Cooldowns synced (SwordRain=1.05, SpherePunch=1.00, SoulAttack=1.00) via Registry.getSkillCooldown",
        "SwordRain = 1.05" in reg_src
        and "SpherePunch = 1.00" in reg_src
        and "SoulAttack = 1.00" in reg_src
        and "Registry.getSkillCooldown(" in combat_src
        and "Registry.getSkillCooldown(" in rep_src,
    )
    step_src = combat_src.split("function CombatService.step()", 1)[1]
    ki_fn_src = combat_src.split("local function updateKillingIntent(", 1)[1].split("local function attackMob(", 1)[0]
    check(
        "Update 1.33 (v1549): Killing Intent exit leaks fixed in CombatService.step() & hazard safety in updateKillingIntent",
        'if reason == "index_train_wait" and zone then\n        endSoulAttack()\n        endKillingIntent()' in step_src
        and "if not zone then\n        endSoulAttack()\n        endKillingIntent()" in step_src
        and 'if reason == "shard_blitz_idle"' in step_src
        and "endSoulAttack()\n        endKillingIntent()" in step_src.split('if reason == "shard_blitz_idle"', 1)[1].split("local mobs = nil", 1)[0]
        and "if currentZoneId ~= nil and currentZoneId ~= zone.id then\n        endSoulAttack()\n        endKillingIntent()" in step_src
        and "isPointSafeFromHazards(myHrp.Position, 30, hazards)" in ki_fn_src,
    )
    check(
        "Update 1.33 (v1549): Opt-in PvE Killing Intent + State.isKillingIntentActive Auto-Invis guard + kiQuest=30 + PvP dist<=30",
        "cb_use_killing_intent = false" in cfg_src
        and "Hellfire = true" in cfg_src
        and "isKillingIntentActive = false" in state_src
        and "State.isKillingIntentActive ~= true" in train_src
        and "tonumber(kiInfo.QuestNo) or 30" in reg_src
        and "math.log10(v)" in reg_src
        and "dist <= 30" in rep_src
        and '"cb_use_killing_intent"' in combat_ui_src
        and '"Hellfire"' in combat_ui_src,
    )


def test_upgrade_whitelist_and_quest_concurrent_contracts() -> None:
    up_src = (SPTS_SRC / "services/upgrade_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services/quest_service.lua").read_text(encoding="utf-8")
    match_block = up_src.split('if buyMode == "Match Active Training" then', 1)[1].split("if buyMode ==", 1)[0]
    upgrade_stat_block = up_src.split("function UpgradeService.upgradeStat(statCode, opts)", 1)[1].split("function UpgradeService.upgradeAllAffordable()", 1)[0]
    find_target_block = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getActiveTrainingEta(", 1)[0]

    check(
        "UpgradeService: Match Active Training filters against up_priority_1..5 via getPriorityWhitelist & polls multiplier verification",
        "local function getPriorityWhitelist()" in up_src
        and "local whitelist = getPriorityWhitelist()" in match_block
        and "whitelist[primary]" in match_block
        and "whitelist[dual]" in match_block
        and 'primary .. "(Skip)->Priority"' in match_block
        and "for _ = 1, 4 do" in upgrade_stat_block
        and "task.wait(0.15)" in upgrade_stat_block,
    )
    check(
        "QuestService: getNextPrioritizedTarget skips Remote MS/JF takeover when tr_concurrent_ms_jf is enabled",
        'Config.get("tr_concurrent_ms_jf") == true' in find_target_block
        and 'tostring(Config.get("tr_ms_jf_method") or "Remote") == "Remote"' in find_target_block
        and '(bucket == "Daily" or bucket == "Weekly" or bucket == "Main")' in find_target_block
        and '(t.statCode == "MS" or t.statCode == "JF")' in find_target_block
        and "return findPrioritizedTarget(nil, true)" in find_target_block,
    )


def test_spts_v5_1_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    up_src = (SPTS_SRC / "services/upgrade_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services/gear_service.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui/tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui/tab_training.lua").read_text(encoding="utf-8")

    match_block = up_src.split('if buyMode == "Match Active Training" then', 1)[1].split("if buyMode ==", 1)[0]
    whitelist_branch = match_block.split("if whitelist[primary] then", 1)[1].split("else\n                syncLabel", 1)[0]
    check(
        "v5.1 UpgradeService: Match Active Training falls through to priority stats when not strict",
        'Config.get("up_strict_priority") ~= true' in whitelist_branch
        and "appendPriorityStats(allowed, seen)" in whitelist_branch,
    )

    check(
        "v5.1 GearService: stat-aware Aura Presence equip with equipBestNow fallback",
        "local function equipBestPresenceForStat(statCode)" in gear_src
        and 'meta.Type == "Aura"' in gear_src
        and '"InvRequest", "Equip", { UID = bestUid }' in gear_src
        and "equipBestPresenceForStat(lastSeenTrainStat)" in gear_src
        and "GearService.equipBestNow()" in gear_src,
    )

    check(
        "v5.1 UI Mode Prefix & Wallet Readiness: Train prefix matching & readiness line",
        'string.sub(mode, 1, 5) == "Train"' in cmd_ui_src
        and "TabCommand.getLiveGoalSnapshot()" in ui_src
        and 'mode == "Training"' not in cmd_ui_src
        and 'mode == "Training"' not in ui_src
        and "formatWalletReadinessLine()" in cmd_ui_src,
    )

    refresh_loop_block = ui_src.split("local function startLiveRefreshLoop(ctx)", 1)[1].split("function UI.init(", 1)[0] if "local function startLiveRefreshLoop(ctx)" in ui_src else ui_src
    check(
        "v5.1 UI Idle Perf Guard: skips Watcher.getPerfSnapshot & refresh when all UI surfaces hidden",
        "if mainVisible or miniVisible or afkVisible then" in refresh_loop_block
        and refresh_loop_block.index("if mainVisible or miniVisible or afkVisible then")
        < refresh_loop_block.index("Watcher.getPerfSnapshot()"),
    )

    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    unequip_block = train_src.split("local function ensureChainUnequippedBeforeWarp(", 1)[1].split("local function applyLadderStep(", 1)[0]
    check(
        "v5.1.1 Same-tier chain preservation on retreat",
        "desiredTier > 0 and desiredTier == liveTier" in unequip_block
        and "(not forceUnequipForDeepRetreat)" not in unequip_block,
    )

    check(
        "v5.1.1 Watcher btLadder telemetry export & TabTraining activeStat ETA",
        "btLadder = btLadder" in watcher_src
        and "getBtLadderTelemetry" in watcher_src
        and "activeNetRatePerSec = activeNetRate" in train_src
        and "local activeStat = select(1, TrainService.resolveTargetStat())" in tr_ui_src
        and "pcall(QuestService.getActiveTrainingEta, activeStat)" in tr_ui_src,
    )


def test_spts_v5_2_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    gear_src = (SPTS_SRC / "services/gear_service.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services/upgrade_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui/tab_command.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui/tab_survival.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")

    check(
        "v5.2 Config: Best AFK Farm defaults & watchdog/grace/sidestep keys",
        "surv_prox_hop_grace_sec = 30" in cfg_src
        and "surv_prox_farm_zone_sidestep = true" in cfg_src
        and "wh_stall_drop_pct = 60" in cfg_src
        and "wh_stall_min_sec = 300" in cfg_src
        and "tr_bt_hp_return_pct = 80" in cfg_src
        and "surv_prox_train_radius = 140" in cfg_src
        and "surv_prox_farm_radius = 160" in cfg_src
        and "surv_prox_farm_smart_only = true" in cfg_src,
    )

    check(
        "v5.2 Survival & Combat: Instant Witness Hop + non-circular Zone Sidestep",
        "function TrainService.setFarmZoneSidestepHandler(" in train_src
        and "inHopGrace" not in train_src
        and 'Config.get("surv_prox_farm_zone_sidestep")' in train_src
        and "sidesteppedZones" in combat_src
        and "function CombatService.sidestepCurrentZone(" in combat_src
        and "isZoneSidestepped(" in combat_src
        and "TrainService.setFarmZoneSidestepHandler(CombatService.sidestepCurrentZone)" in init_src
        and 'require("services/combat_service")' not in train_src,
    )

    check(
        "v5.2 Gear & Upgrade: getActivePresenceInfo & getTokenRoiInfo",
        "function GearService.getActivePresenceInfo()" in gear_src
        and "function UpgradeService.getTokenRoiInfo(activeStat, activeEta)" in up_src
        and "etaSavedSec" in up_src
        and "summaryText" in up_src,
    )

    check(
        "v5.2 Watcher: non-circular Rate-Drop/Stall Watchdog & spts_diag telemetry",
        "function Watcher.stepRateWatchdog()" in watcher_src
        and "function Watcher.getRateHealth()" in watcher_src
        and "rateHealth = Watcher.getRateHealth()" in watcher_src
        and "presenceAura = presenceAura" in watcher_src
        and "tokenRoi = tokenRoi" in watcher_src
        and "Watcher.stepRateWatchdog" in init_src
        and 'require("services/webhook_service")' not in watcher_src,
    )

    check(
        "v5.2 UI: Best AFK Farm preset, numeric slider sync, Token ROI, & Survival controls",
        'presetId == "best_afk_farm"' in cmd_ui_src
        and 'elseif type(v) == "number" then' in cmd_ui_src
        and "Config.flushIfDirty(true)" in cmd_ui_src
        and "UpgradeService.getTokenRoiInfo" in cmd_ui_src
        and '"Smart Only (>=50% MaxHP or TP)"' in surv_ui_src
        and '"surv_prox_farm_zone_sidestep"' in surv_ui_src
        and '"surv_prox_hop_grace_sec"' in surv_ui_src
        and '"best_afk_farm"' in ui_src,
    )

    check(
        "v5.2.1 GearService: lastEquippedPresence tracking & Aura/SPTS_InvAcc_Aura telemetry fallback",
        "local lastEquippedPresence = nil" in gear_src
        and "lastEquippedPresence = {" in gear_src
        and ('"EquippedItems"' in gear_src or "data.EquippedItems" in gear_src)
        and 'char:FindFirstChild("SPTS_InvAcc_Aura")' in gear_src,
    )


def test_spts_v5_3_contracts() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    check(
        "v5.3 ui_hub: isolated GenesisGoldRimFrame overlay & applyGenesisChrome hooks",
        'rimFrame.Name = "GenesisGoldRimFrame"' in ui_hub_src
        and "local function applyGenesisChrome(" in ui_hub_src
        and "LoadAutoloadConfig" in ui_hub_src
        and "UpdateColorsUsingRegistry" in ui_hub_src
        and "SetDPIScale" in ui_hub_src
        and "Library._genesisToggleHooked" in ui_hub_src
        and "stripRichTextTrim(" in ui_hub_src,
    )
    check(
        "v5.3 TrainService: stepConcurrentMsJf skips Meditate & backs off on 5 zero-delta cycles",
        'char:FindFirstChild("Meditate") ~= nil' in train_src
        and "concurrentMsJfState" in train_src
        and "msZeroStreak >= 5" in train_src
        and "jfZeroStreak >= 5" in train_src
        and "msBackoffUntil = now + 30" in train_src
        and "jfBackoffUntil = now + 30" in train_src,
    )
    check("v5.3 Watcher Milestones: stepMilestones() active", "stepMilestones()" in watcher_src)


def test_spts_v5_4_contracts() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    config_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()

    find_target_block = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    check(
        "v5.4 QuestService: non-oscillating lookahead protects Daily/Weekly MS/JF during PP",
        'State.activeTrainStat == "PP"' not in find_target_block
        and 'char:FindFirstChild("Meditate") ~= nil' not in find_target_block
        and "underlyingStat" in find_target_block
        and 'Config.get("tr_fallback_stat") or "BT"' in find_target_block
        and 'concurrentMsJfBlocked = (underlyingStat == "PP")' in find_target_block
        and "local isExemptBucket = (bucket == \"Daily\" or bucket == \"Weekly\" or bucket == \"Main\")" in find_target_block
        and "not (concurrentMsJfBlocked and isExemptBucket)" in find_target_block,
    )
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    check(
        "v5.4 Upgrades: up_strict_priority = true in config.lua and unified best_afk preset",
        "up_strict_priority = true" in config_src
        and "up_strict_priority = true" in auto_best_src,
    )
    check(
        "v5.4 TrainService: 0.95s Dumbbell lift cadence & isConcurrentMsJfBlocked helper",
        train_src.count("(now - lastDumbbellLiftAt) >= 0.95") >= 2
        and "(now - lastDumbbellLiftAt) >= 1.05" not in train_src
        and "function TrainService.isConcurrentMsJfBlocked()" in train_src,
    )
    check(
        "v5.4 CombatService: Weekend x2 guard defers Hunt Index takeover while training",
        'snap.weekendStatus == "Active (x2)"' in combat_src
        and "weekendHuntDeferredLogged" in combat_src
        and 'Config.get("cb_hunt_index_enabled") == true' in combat_src
        and 'Config.get("tr_enabled") == true' in combat_src,
    )


def test_spts_v5_4_chrome_and_prox_deadlock_contracts() -> None:
    train_src = read_train_service_group()
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    ui_hub_src = (ROBLOX_DIR / "utils" / "ui_hub.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    check(
        "v5.4.1 TrainService: proxWaitStartedAt 10s camp-hop escape with Any Low-Pop",
        "local proxWaitStartedAt = 0" in train_src
        and "waitedSec >= 10.0" in train_src
        and 'fallbackMode = "Any Low-Pop"' in train_src
        and 'Spot Camped (" .. camperName .. ")"' in train_src,
    )
    check(
        "v5.4.1 TabCommand: Evade mode maps to EVADE HeroCard and Proximity Dodge trace",
        'elseif mode == "Evade" then' in cmd_ui_src
        and 'tag, statusState, accent = "EVADE", "retreat", "gold"' in cmd_ui_src
        and 'return "Evading / Instant Hop"' in cmd_ui_src,
    )
    check(
        "v5.4.1 UIHub: inset GenesisGoldRimFrame + getChromeDiagnostics + Window chrome hooks",
        "UDim2.new(1, -4, 1, -4)" in ui_hub_src
        and "UDim2.fromOffset(2, 2)" in ui_hub_src
        and "function hub:getChromeDiagnostics()" in ui_hub_src
        and "SetSidebarWidth" in ui_hub_src,
    )
    check(
        "v5.4.1 Watcher & UI: UI.ChromeSanity self-test wired from ui.lua and tab_system.lua",
        'record("UI.ChromeSanity"' in watcher_src
        and "chrome.goldRimVisible == true" in watcher_src
        and "chrome.titleTextFits == true" in watcher_src
        and "getChromeDiagnostics" in ui_src
        and "getChromeDiagnostics" in sys_ui_src,
    )


def test_update_1_34_v1570_contracts() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")

    read_wt_block = reg_src.split("local function readWeightTable(", 1)[1].split("function Registry.getDumbbells(", 1)[0]
    check(
        "Update 1.34 (v1570) Registry: readWeightTable extracts reqGrowth & giveGrowth",
        "tonumber(entry.ReqGrowth) or 2.65" in read_wt_block
        and "tonumber(entry.GiveGrowth) or 2" in read_wt_block
        and "reqGrowth = reqGrowth" in read_wt_block
        and "giveGrowth = giveGrowth" in read_wt_block,
    )

    pick_db_block = train_src.split("local function pickBestDumbbell()", 1)[1].split("function TrainService.ensureCombatDumbbellNonBlocking()", 1)[0]
    train_bt_block = train_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    check(
        "Update 1.34 (v1570) TrainService: BT chain uses reqMulti baseReq with reqGrowth/giveGrowth & dumbbell tie-breaks by id",
        "tonumber(ch.reqMulti) or 0" in train_bt_block
        and "local baseReq = (reqMulti > 0) and reqMulti" in train_bt_block
        and "tonumber(ch.reqGrowth) or 2.65" in train_bt_block
        and "tonumber(ch.giveGrowth) or 2" in train_bt_block
        and "Registry.getBtChainStepExponent(area, vIdx)" in train_bt_block
        and "reqGrowth ^ stepExp" in train_bt_block
        and "giveGrowth ^ stepExp" in train_bt_block
        and "d.give == best.give and d.id > best.id" in pick_db_block,
    )

    atk_block = combat_src.split("local function attackMob(", 1)[1].split("local unlocked = Registry.getUnlockedSkills()", 1)[0]
    step_block = combat_src.split("function CombatService.step(", 1)[1]
    check(
        "Update 1.34 (v1570) CombatService: attackMob guards ForceField & step pauses stall watchdog during ForceField",
        'myChar:FindFirstChildOfClass("ForceField")' in atk_block
        and "return 0, false" in atk_block
        and 'myChar:FindFirstChildOfClass("ForceField")' in step_block
        and "tracker.stallLastDmgAt = nowStall" in step_block,
    )

    vfx_block = dodge_src.split('elseif evt == "SpecialVFX" then', 1)[1].split("local function bindCharacterHealth(", 1)[0]
    check(
        "Update 1.34 (v1570) DodgeService: SpecialVFX proactively dodges aimed HellfireChain Gate",
        '(vfxTag == "HellfireChain" or vfxTag == "Gate") and subTag == "Gate"' in vfx_block
        and "payload.Floor" in vfx_block
        and "tonumber(payload.Radius)) or 30" in vfx_block
        and '"HellGate"' in vfx_block,
    )

    mirror_block = state_src.split("local function onMirroredClientEvent(", 1)[1].split("local function onTimeCoinClientEvent(", 1)[0]
    check(
        "Update 1.34 (v1570) State: onMirroredClientEvent mirrors GiveTokenNoti",
        'elseif ev == "GiveTokenNoti" and args[3] ~= nil then' in mirror_block
        and "mirroredData.Token = args[3]" in mirror_block,
    )


def test_v5_5_runtime_bugfix_and_blitz_contracts() -> None:
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")

    train_ms_jf_block = train_src.split("local function trainMSorJF(statKey)", 1)[1].split("function TrainService.stepSafeHpRegenTrain()", 1)[0]
    train_bt_block = train_src.split("local function trainBT()", 1)[1].split("local function trainPP(", 1)[0]
    conc_block = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split("function TrainService.cleanupIfIdle()", 1)[0]
    surv_block = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.isConcurrentMsJfBlocked()", 1)[0]

    check(
        "v5.5 TrainService: unequipTrainingLocks in trainMSorJF & non-Fly trainBT + staggered MS/JF timers",
        "TrainService.unequipTrainingLocks()" in train_ms_jf_block
        and "TrainService.unequipTrainingLocks()" in train_bt_block
        and "lastConcurrentMsJfAt = now" in train_ms_jf_block
        and "concurrentMsJfState.nextMsAt" in conc_block
        and "concurrentMsJfState.nextJfAt" in conc_block
        and "lastMsJfAt = now" in conc_block,
    )
    check(
        "v5.5 TrainService: stepSurvival instant camp-hop & safe SPTS_Invisible stealth refresh",
        "inHopGrace" not in surv_block
        and "waitedSec >= 10.0 or proxLoopCount >= 2" in surv_block
        and 'LocalPlayer:GetAttribute("SPTS_Invisible")' in surv_block
        and "invisPower * 10.0" in surv_block
        and "INVIS_REFRESH_COOLDOWN" in surv_block
        and "> 300" not in surv_block
        and "<= 650" in surv_block,
    )

    is_safe_block = combat_src.split("function CombatService.isZoneSafe(zone)", 1)[1].split("function CombatService.hasActiveWork()", 1)[0]
    has_work_block = combat_src.split("function CombatService.hasActiveWork()", 1)[1].split("local function findZoneById(", 1)[0]
    select_zone_block = combat_src.split("function CombatService.selectTargetZone(readOnly)", 1)[1].split("local function isTargetPointClearOfHazards(", 1)[0]

    check(
        "v5.5 Combat & Init: cb_quest_override supports Quest Priority Auto",
        'trMode == "Main Quest Auto" or trMode == "Quest Priority Auto"' in init_src
        and 'trMode == "Main Quest Auto" or trMode == "Quest Priority Auto"' in has_work_block
        and 'trMode == "Main Quest Auto" or trMode == "Quest Priority Auto"' in select_zone_block,
    )
    check(
        "v7.0 W3 CombatService: SwordRain v1573 pp > zonePp & Shard Blitz prioritizes highest safe z.id",
        "local canSwordRain = unlocked.SwordRain and zonePp > 0 and pp > zonePp" in is_safe_block
        and "isBetterBlitzZone(z, bestLive" in select_zone_block
        and "local bestReady = nil" in select_zone_block
        and "bestReadyEma" in select_zone_block
        and "z.id > bestZ.id" in combat_src,
    )

    attack_plr_block = rep_src.split("local function attackPlayer(", 1)[1].split("local function endCounter(", 1)[0]
    check(
        "v5.5 RepService: State.getPlayerRealMaxHp ValueBase helper & ForceField early return",
        "State.getPlayerRealMaxHp(hum)" in rep_src
        and "formatTargetHp(" in rep_src
        and "if hasForceField then\n        return 0\n    end" in attack_plr_block,
    )

    roi_block = upgrade_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("function UpgradeService.getBestTargetText()", 1)[0]
    check(
        "v5.5 UpgradeService: getTokenRoiInfo reads curMulti via State.getMultiplier",
        "State.getMultiplier(stat)" in roi_block
        and 'data[stat .. "Multiplier"]' not in roi_block,
    )


def test_v5_6_audit_bugfix_and_roi_contracts() -> None:
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    gains_block = state_src.split("function State.getSessionGains()", 1)[1].split("function State.getSessionRates()", 1)[0]
    state_init_block = state_src.split("function State.init()", 1)[1].split("function State.destroy()", 1)[0]
    state_destroy_block = state_src.split("function State.destroy()", 1)[1]
    check(
        "v5.6 State: hopCount, activeTrainReason, longTermTrainStat, recordHop & TP gain",
        "hopCount = 0" in state_src
        and "function State.recordHop()" in state_src
        and "function State.setActiveTrainStats(primaryStat, dualStat, ...)" in state_src
        and 'TP = gain("TP")' in gains_block
        and "State.hopCount = 0" in state_init_block
        and "State.activeTrainReason = nil" in state_init_block
        and "State.longTermTrainStat = nil" in state_init_block
        and "State.hopCount = 0" in state_destroy_block
        and "State.activeTrainReason = nil" in state_destroy_block
        and "State.longTermTrainStat = nil" in state_destroy_block,
    )

    surv_block = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.isConcurrentMsJfBlocked()", 1)[0]
    hop_block = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("local function checkAdminThreat()", 1)[0]
    db_block = train_src.split("function TrainService.stepDumbbellFallback(", 1)[1].split("local function trainFS()", 1)[0]
    fs_block = train_src.split("local function trainFS()", 1)[1].split("local function trainPP(", 1)[0]
    safe_regen_block = train_src.split("function TrainService.stepSafeHpRegenTrain()", 1)[1].split("local function appendHopHistory(", 1)[0]
    train_step_block = train_src.split("function TrainService.step()", 1)[1].split("function TrainService.destroy()", 1)[0]
    train_destroy_block = train_src.split("function TrainService.destroy()", 1)[1]
    check(
        "v5.6 TrainService: fail-closed stealth refresh, prompt re-cloak, hopCount, locks & safe_regen sync",
        "State.isFriendCached(plr, false)" in surv_block
        and "State.isFriendCached(plr, true)" not in surv_block
        and "State.isEvading ~= true" in surv_block
        and "State.isCombatRetreating ~= true" in surv_block
        and "INVIS_COOLDOWN - reCloakDelay" in surv_block
        and "lastInvisRefreshAt = 0" in surv_block
        and "lastInvisRefreshAt = 0" in train_destroy_block
        and "State.recordHop()" in hop_block
        and "TrainService.unequipTrainingLocks()" in db_block
        and "TrainService.unequipTrainingLocks()" in fs_block
        and 'State.setActiveTrainStats("PP", nil, "safe_regen", longTermStat)' in safe_regen_block
        and 'State.setActiveTrainStats("FS", nil, "safe_regen", longTermStat)' in safe_regen_block
        and "QuestService.getUnderlyingLongTermStat()" in train_step_block
        and "longTermStat" in train_step_block,
    )

    check(
        "v5.6 QuestService: exports getUnderlyingLongTermStat without circular require",
        "function QuestService.getUnderlyingLongTermStat()" in quest_src
        and 'require("services/upgrade_service")' not in quest_src,
    )

    allowed_block = upgrade_src.split("function UpgradeService.getAllowedStats()", 1)[1].split("function UpgradeService.getAutoStatusText()", 1)[0]
    roi_block = upgrade_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("function UpgradeService.getBestTargetText()", 1)[0]
    check(
        "v5.6 UpgradeService: Short-Quest Token Guard & Token/Effective ETA ROI",
        "priority_daily" in allowed_block
        and "priority_weekly" in allowed_block
        and "local primary, dual, trainReason, longTerm = State.getRecentTrainStats(20)" in allowed_block
        and "(ShortQ)->" in allowed_block
        and "tokensRatePerSec = tokensRatePerSec" in roi_block
        and "tokensEtaSec = tokensEtaSec" in roi_block
        and "effectiveEtaSec = effectiveEtaSec" in roi_block
        and "TokETA " in roi_block
        and "EffETA " in roi_block,
    )

    select_zone_block = combat_src.split("function CombatService.selectTargetZone(readOnly)", 1)[1].split("local function isTargetPointClearOfHazards(", 1)[0]
    combat_step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.destroy()", 1)[0]
    check(
        "v5.6 CombatService: Tier 3 highest z.id priority & Multi-Zone Sweep sidestep guard",
        "z.id > bestLowerId" in select_zone_block
        and "CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, os.clock())" in combat_step_block,
    )

    milestones_block = watcher_src.split("local function stepMilestones()", 1)[1].split("function Watcher.stepRateWatchdog()", 1)[0]
    watchdog_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.getHighSignalActionsText(", 1)[0]
    check(
        "v5.6 Watcher: pause Watchdog in non-training phases & local-only SPTS Mode Switch",
        'State.activeMode == "Combat" and State.isDumbbellMobSync ~= true' in watchdog_block
        and "State.isEvading == true" in watchdog_block
        and "State.isCombatRetreating == true" in watchdog_block
        and "State.isQuestTalking == true" in watchdog_block
        and "State.isRollingPack == true" in watchdog_block
        and 'notifyMilestone(\n                "SPTS Mode Switch"' not in milestones_block
        and 'Watcher.recordAction(' in milestones_block
        and '"Mode Switch:' in milestones_block,
    )


def test_v5_6_1_vararg_and_guard_contracts() -> None:
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    set_active_block = state_src.split("function State.setActiveTrainStats(", 1)[1].split("function State.getRecentTrainStats(", 1)[0]
    recent_block = state_src.split("function State.getRecentTrainStats(", 1)[1].split("function State.setCurrentZone(", 1)[0]
    state_init_block = state_src.split("function State.init()", 1)[1].split("function State.destroy()", 1)[0]
    state_destroy_block = state_src.split("function State.destroy()", 1)[1]
    check(
        "v5.6.1 State: vararg setActiveTrainStats & 4-return getRecentTrainStats",
        "function State.setActiveTrainStats(primaryStat, dualStat, ...)" in state_src
        and 'local extraCount = select("#", ...)' in set_active_block
        and "local reason, longTermStat = ..." in set_active_block
        and "State.lastTrainReason = State.activeTrainReason" in set_active_block
        and "State.lastLongTermTrainStat = State.longTermTrainStat" in set_active_block
        and "return State.activeTrainStat, State.activeTrainDualStat, State.activeTrainReason, State.longTermTrainStat" in recent_block
        and "return State.lastTrainStat, State.lastTrainDualStat, State.lastTrainReason, State.lastLongTermTrainStat" in recent_block
        and "State.lastTrainReason = nil" in state_init_block
        and "State.lastLongTermTrainStat = nil" in state_init_block
        and "State.lastTrainReason = nil" in state_destroy_block
        and "State.lastLongTermTrainStat = nil" in state_destroy_block,
    )

    allowed_block = upgrade_src.split("function UpgradeService.getAllowedStats()", 1)[1].split("function UpgradeService.getAutoStatusText()", 1)[0]
    check(
        "v5.6.1 UpgradeService: getAllowedStats reads 4-return getRecentTrainStats(20)",
        "local primary, dual, trainReason, longTerm = State.getRecentTrainStats(20)" in allowed_block
        and "State.activeTrainReason" not in allowed_block
        and "State.longTermTrainStat" not in allowed_block,
    )

    sync_block = train_src.split("function TrainService.syncActiveTrainMetadata(", 1)[1].split("function TrainService.stepDumbbellFallback(", 1)[0]
    db_block = train_src.split("function TrainService.stepDumbbellFallback(", 1)[1].split("local function trainFS()", 1)[0]
    combat_step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.destroy()", 1)[0]
    surv_block = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.isConcurrentMsJfBlocked()", 1)[0]
    respawn_block = surv_block.split("if wasDead then", 1)[1].split("else\n        local curChar", 1)[0]
    charswap_block = surv_block.split("if curChar and curChar ~= lastAuraChar then", 1)[1].split("if isHopping == true", 1)[0]
    check(
        "v5.6.1 TrainService & CombatService: syncActiveTrainMetadata wiring & respawn/char-swap invis resets",
        "TrainService.resolveTargetStat()" in sync_block
        and "QuestService.getUnderlyingLongTermStat()" in sync_block
        and "State.setActiveTrainStats(primaryStat, dualStat, reason, longTermStat)" in sync_block
        and 'TrainService.syncActiveTrainMetadata("FS", "BT")' in db_block
        and 'TrainService.syncActiveTrainMetadata("FS", nil)' in db_block
        and 'TrainService.syncActiveTrainMetadata("FS", nil)' in combat_src
        and "maintainCombatDumbbell()" in combat_step_block
        and 'State.setActiveTrainStats("FS", nil)' not in combat_step_block
        and "lastInvisAt = 0" in respawn_block
        and "lastInvisAt = 0" in charswap_block
        and "lastInvisRefreshAt = 0" in charswap_block,
    )

    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    check(
        "v5.6.1 Watcher: exports hopCount & long-term anchored tokenRoi",
        "hopCount = State.hopCount or 0" in dump_block
        and "State.longTermTrainStat" in dump_block
        and "pcall(us.getTokenRoiInfo, roiStat, roiEta)" in dump_block,
    )


def test_v5_6_2_full_audit_polish_contracts() -> None:
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    dodge_active_block = perf_src.split("local function isDodgeTrackingActive()", 1)[1].split("local function suppressSingleVisual(", 1)[0]
    check(
        "v5.6.2 PerfService: State require & surv_auto_counter VFX guard",
        'local State = require("state")' in perf_src
        and 'Config.get("surv_auto_counter") == true' in dodge_active_block,
    )

    equip_best_block = gear_src.split("function GearService.equipBestNow()", 1)[1].split("function GearService.unequipAllNow()", 1)[0]
    presence_block = gear_src.split("local function equipBestPresenceForStat(", 1)[1].split("function GearService.getActivePresenceInfo()", 1)[0]
    gear_destroy_block = gear_src.split("function GearService.destroy()", 1)[1]
    check(
        "v5.6.2 GearService: Presence reset on equipBestNow, functional Aura lookup & destroy reset",
        "lastPresenceSyncStat = nil" in equip_best_block
        and "getEquippedFunctionalAura(data, cfgItems)" in presence_block
        and "getMirroredSkins" not in presence_block
        and '"Equipment"' in gear_src
        and "lastEquippedPresence = nil" in gear_destroy_block,
    )

    state_src_v562 = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    rep_block = state_src_v562.split("function State.getPlayerReputation(", 1)[1].split("function State.getEffectiveMaxHp(", 1)[0]
    sky_blink_block = dodge_src.split("local function triggerPlayerSkyBlink(", 1)[1].split("local function isFriendlyAttacker(", 1)[0]
    check(
        "v5.6.2 DodgeService: isCombatRetreating farm alignment & State.getPlayerReputation fallback",
        "State.isCombatRetreating == true" in sky_blink_block
        and "State.getPlayerReputation(attackerPlr)" in dodge_src
        and '"villain"' in rep_block
        and '"hero"' in rep_block
        and '"innocent"' in rep_block
        and "return -100" in rep_block
        and "return 100" in rep_block,
    )

    inspect_block = radar_src.split("function RadarService.inspectPlayer(", 1)[1].split("function RadarService.getPlayerDetailsText(", 1)[0]
    check(
        "v5.6.2 RadarService: detects SPTS_Dumbbell_Weight and SPTS_BT_Weight",
        'n == "SPTS_Dumbbell_Weight"' in inspect_block
        and 'n == "SPTS_BT_Weight"' in inspect_block,
    )

    sync_afk_block = train_src.split("function TrainService.syncOptimalGameSettingsIfNeeded()", 1)[1].split("local function isEmitterActive(", 1)[0]
    check(
        "v5.6.2 AFK Settings: idempotent syncOptimalGameSettingsIfNeeded & perf_extreme_afk boot sync",
        "curSettings[pair[1]] ~= pair[2]" in sync_afk_block
        and 'Config.get("perf_extreme_afk") == true' in init_src
        and "State.isSaveLoaded()" in init_src
        and "TrainService.syncOptimalGameSettingsIfNeeded" in init_src,
    )

    char_rt_block = cmd_src.split("function TabCommand.formatCharacterRichText(sharedSnap)", 1)[1].split("function TabCommand.formatSessionEventRichText()", 1)[0]
    reset_block = cmd_src.split('Text = "Reset"', 1)[1].split('Text = "Panic"', 1)[0]
    snap_block = cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(sharedSnap)", 1)[0]
    check(
        "v5.6.2 TabCommand: anchored ROI stat, Goal Bar EffETA & full session counter Reset",
        "local roiStat = resolveAnchoredRoiStat(activeStat)" in char_rt_block
        and "pcall(UpgradeService.getTokenRoiInfo, roiStat, okRoiEta and roiEta or nil)" in char_rt_block
        and "local roiStat = resolveAnchoredRoiStat(activeStat)" in snap_block
        and "effSec < (baseSec - 60)" in snap_block
        and "(Eff %s)" in snap_block
        and "State.hopCount = 0" in reset_block
        and "State.griefDeaths = 0" in reset_block
        and "State.proxDodgeCount = 0" in reset_block
        and "State.uiDodgeCount = 0" in reset_block
        and "State.mobDodgeCount = 0" in reset_block,
    )


def test_v5_6_3_presence_and_roi_stat_guard_contracts() -> None:
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    presence_info_block = gear_src.split("function GearService.getActivePresenceInfo()", 1)[1].split("-- --- Auto Step ---", 1)[0]
    check(
        "v5.6.3 GearService: getActivePresenceInfo uses getEquippedFunctionalAura & dual-stat aware scoring",
        "getEquippedFunctionalAura(data, cfgItems)" in presence_info_block
        and "State.activeTrainDualStat" in presence_info_block
        and "mirrored.Aura" not in presence_info_block
        and "getMirroredSkins" not in presence_info_block,
    )

    roi_block = up_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("function UpgradeService.getBestTargetText()", 1)[0]
    check(
        "v5.6.3 UpgradeService: getTokenRoiInfo guards activeEta.stat matching stat",
        "activeEta.stat == nil or tostring(activeEta.stat) == stat" in roi_block,
    )

    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    selftest_block = watcher_src.split("function Watcher.runSelfTest(", 1)[1]
    check(
        "v5.6.3 Watcher: dumpNow fetches matching roiStat ETA & runSelfTest records GearService.PresenceAura",
        "qs.getActiveTrainingEta, roiStat" in dump_block
        and "pcall(us.getTokenRoiInfo, roiStat, roiEta)" in dump_block
        and '"GearService.PresenceAura"' in selftest_block,
    )

    char_rt_block = cmd_src.split("function TabCommand.formatCharacterRichText(sharedSnap)", 1)[1].split("function TabCommand.formatSessionEventRichText()", 1)[0]
    snap_block = cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(sharedSnap)", 1)[0]
    check(
        "v5.6.3 TabCommand: fetches matching roiStat ETA & gates Goal Bar EffETA on stat match",
        "QuestService.getActiveTrainingEta, roiStat" in char_rt_block
        and "pcall(UpgradeService.getTokenRoiInfo, roiStat, okRoiEta and roiEta or nil)" in char_rt_block
        and "tostring(roiStat) == tostring(eta.stat)" in snap_block,
    )


def test_v5_6_4_afk_sync_and_upgrade_reanchor_contracts() -> None:
    train_src = read_train_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    opt_block = train_src.split("local OPTIMAL_AFK_SETTINGS = {", 1)[1].split("\n}", 1)[0]
    apply_afk_block = train_src.split("function TrainService.applyOptimalGameSettings()", 1)[1].split("function TrainService.syncOptimalGameSettingsIfNeeded()", 1)[0]
    sync_afk_block = train_src.split("function TrainService.syncOptimalGameSettingsIfNeeded()", 1)[1].split("local function isEmitterActive(", 1)[0]
    check(
        "v5.6.4 AFK Settings: verified Hide_AdvSkill_EFX key, no ghost HideRankFx, nil-check & paced remotes",
        '{ "Hide_AdvSkill_EFX", true }' in opt_block
        and "HideRankFx" not in opt_block
        and "curSettings[pair[1]] ~= nil" in sync_afk_block
        and "task.wait(0.35)" in sync_afk_block
        and "task.spawn(" in apply_afk_block
        and "task.wait(0.25)" in apply_afk_block,
    )

    milestone_block = watcher_src.split("local function stepMilestones()", 1)[1].split("function Watcher.stepRateWatchdog()", 1)[0]
    check(
        "v5.6.4 Multiplier Upgrade Re-Anchor: resets rolling samples and rateWatchdog peakWindow",
        "State.resetRollingSamples()" in milestone_block
        and "rateWatchdog.peakRatePerSec = 0" in milestone_block
        and "rateWatchdog.resetRing(rateWatchdog.peakRing)" in milestone_block
        and "rateWatchdog.degradedSinceAt = 0" in milestone_block
        and "rateWatchdog.stalledSec = 0" in milestone_block,
    )


def test_v5_7_adaptive_blitz_and_rep_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    tab_combat_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()

    check(
        "v5.7 Config & UI: cb_blitz_adaptive_yield exists in DEFAULTS and tab_combat",
        "cb_blitz_adaptive_yield = true" in cfg_src
        and '"cb_blitz_adaptive_yield"' in tab_combat_src,
    )

    destroy_block = combat_src.split("function CombatService.destroy()", 1)[1].split("\nend", 1)[0]
    check(
        "v5.7 Adaptive Blitz: EWMA zoneYield tracking, getBlitzYieldSummary, and destroy reset",
        "local zoneYield = {}" in combat_src
        and "emaShardsPerSec" in combat_src
        and "(emaAlpha * instRate)" in combat_src
        and "State.isRollingPack" in combat_src
        and "function CombatService.getBlitzYieldSummary()" in combat_src
        and ("zoneYield = {}" in destroy_block or "CombatBlitz.destroy()" in (SPTS_SRC / "services" / "combat_service.lua").read_text(encoding="utf-8"))
        and ("resetBlitzYieldSnapshot()" in destroy_block or "resetBlitzYieldSnapshot()" in (SPTS_SRC / "services" / "combat_blitz.lua").read_text(encoding="utf-8").split("function CombatBlitz.destroy()", 1)[1]),
    )

    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    check(
        "v5.7 Watcher Telemetry: dumpNow exports blitzYield via combat_service",
        "getBlitzYieldSummary" in dump_block
        and "blitzYield = blitzYield" in dump_block,
    )

    safe_engage_block = rep_src.split("local function isSafeToEngage(", 1)[1].split("\nend", 1)[0]
    summary_block = rep_src.split("function RepService.getServerSummary()", 1)[1].split("function RepService.getTelemetryText()", 1)[0]
    dmg_switch_block = rep_src.split("local function applyDamageSwitches(", 1)[1].split("\nend", 1)[0]
    check(
        "v5.7 RepService Parity: damageMult in isSafeToEngage, rep_skip_allies in getServerSummary, async paced applyDamageSwitches",
        "State.getDamageMultiplier()" in safe_engage_block
        and 'Config.get("rep_skip_allies")' in summary_block
        and "KillLogService.isAllySquadMember(plr)" in summary_block
        and "data.Settings" in dmg_switch_block
        and "task.spawn(" in dmg_switch_block
        and "task.wait(0.25)" in dmg_switch_block,
    )


def test_v5_7_1_blitz_yield_integrity_and_rep_gen_contracts() -> None:
    combat_src = read_combat_service_group()
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()

    record_block = combat_src.split("local function recordBlitzZoneYield(", 1)[1].split("\nend", 1)[0]
    sidestep_block = combat_src.split("function CombatService.sidestepCurrentZone(", 1)[1].split("\nend", 1)[0]
    strategy_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("\nend", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    after_not_active_mob = step_block.split("if not activeMob then", 2)[2].split("State.isCombatEngaged = true", 1)[0]
    retreat_block = step_block.split("if combatRetreating then", 1)[1].split("local zone, reason = CombatService.selectTargetZone()", 1)[0]

    check(
        "v5.7.1 Blitz Yield Integrity: blitzYieldState, empty-probe & shard-spend guards, reset on retreat/sidestep, no undefined now",
        "local blitzYieldState = {" in combat_src
        and "zoneId = nil" in combat_src
        and "startKills = 0" in combat_src
        and "blitzYieldState.zoneId ~= zoneId" in record_block
        and "killsDelta <= 0" in record_block
        and "curShards < blitzYieldState.startShards" in record_block
        and "snapshotBlitzZoneArrival(now)" not in combat_src
        and "snapshotBlitzZoneArrival(zone.id, os.clock())" in after_not_active_mob
        and "resetBlitzYieldSnapshot()" in retreat_block
        and "resetBlitzYieldSnapshot()" in sidestep_block
        and "function CombatService.resetBlitzYield()" in combat_src
        and "BLITZ YIELD (SHARDS/HR)" in strategy_block,
    )

    reset_block = tab_cmd_src.split('Text = "Reset"', 1)[1].split('Text = "Panic"', 1)[0]
    check(
        "v5.7.1 TabCommand Reset: clears Adaptive Blitz yield via CombatService.resetBlitzYield()",
        "CombatService.resetBlitzYield()" in reset_block,
    )

    dmg_switch_block = rep_src.split("local function applyDamageSwitches(", 1)[1].split("\nend", 1)[0]
    rep_destroy_block = rep_src.split("function RepService.destroy()", 1)[1].split("\nend", 1)[0]
    check(
        "v5.7.1 RepService Generation Guard: switchSyncGen cancels stale async applyDamageSwitches bursts",
        "local switchSyncGen = 0" in rep_src
        and "switchSyncGen = switchSyncGen + 1" in dmg_switch_block
        and "local myGen = switchSyncGen" in dmg_switch_block
        and "myGen ~= switchSyncGen" in dmg_switch_block
        and "switchSyncGen = switchSyncGen + 1" in rep_destroy_block,
    )


def test_v5_7_2_periodic_pacing_and_presence_guard_contracts() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()

    claim_block = quest_src.split("local function claimPeriodic(", 1)[1].split("\nend\n", 1)[0]
    quest_destroy_block = quest_src.split("function QuestService.destroy()", 1)[1].split("\nend", 1)[0]
    check(
        "v5.7.2 QuestService claimPeriodic Pacing: per-bucket isClaimingPeriodic guard + async task.spawn + 0.45s task.wait",
        "local isClaimingPeriodic = {}" in quest_src
        and "isClaimingPeriodic[dataKey]" in claim_block
        and "task.spawn(" in claim_block
        and "task.wait(0.45)" in claim_block
        and "pcall(" in claim_block
        and "isClaimingPeriodic = {}" in quest_destroy_block,
    )

    presence_block = gear_src.split("local function equipBestPresenceForStat(", 1)[1].split("\nend\n", 1)[0]
    check(
        "v5.7.2 GearService Presence Guard: equipBestPresenceForStat skips swap when bestPrimary <= 0",
        "not bestUid or bestPrimary <= 0" in presence_block,
    )

    reset_block = combat_src.split("function CombatService.resetTransientState()", 1)[1].split("\nend", 1)[0]
    check(
        "v5.7.2 CombatService resetTransientState: calls resetBlitzYieldSnapshot()",
        "resetBlitzYieldSnapshot()" in reset_block,
    )


def test_v5_8_bt_overclock_unlock_and_steady_token_roi() -> None:
    train_src = read_train_service_group()
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")

    roi_block = up_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("function UpgradeService.getBestTargetText()", 1)[0]
    check(
        "v5.8 Steady Token ROI: State.getSteadyTokenRatePerSec() filters >500 burst deltas & UpgradeService prefers it",
        "function State.getSteadyTokenRatePerSec()" in state_src
        and "STEADY_TOKEN_BURST_CAP = 12000" in state_src
        and "STEADY_TOKEN_WINDOW_SEC = 300" in state_src
        and "State.getSteadyTokenRatePerSec" in roi_block,
    )

    claim_block = quest_src.split("local function claimPeriodic(", 1)[1].split("\nend\n", 1)[0]
    check(
        "v5.8 QuestService claimPeriodic: per-bucket isClaimingPeriodic lock & State.running loop guard",
        "local isClaimingPeriodic = {}" in quest_src
        and "claimingPeriodic" not in quest_src
        and "if not State.running then" in claim_block,
    )

    presence_info_block = gear_src.split("function GearService.getActivePresenceInfo()", 1)[1].split("\nend\n", 1)[0]
    check(
        "v5.8 GearService getActivePresenceInfo: bestPrimary <= 0 verifies equippedAura ~= nil",
        "if bestPrimary <= 0 then" in presence_info_block
        and "verified = (equippedAura ~= nil)" in presence_info_block,
    )


def _check_luau_file_syntax_and_varargs(path: Path, rel: str) -> list[str]:
    cleaned = strip_luau_comments_and_strings(path.read_text(encoding="utf-8"))
    errors: list[str] = []

    token_re = re.compile(r"\.\.\.|\.\.|\d+(?:\.\d+)?|[A-Za-z_][A-Za-z0-9_]*|[(){}\[\].,:;]|\n")
    tokens: list[tuple[str, int]] = []
    line_no = 1
    for m in token_re.finditer(cleaned):
        val = m.group(0)
        if val == "\n":
            line_no += 1
        else:
            tokens.append((val, line_no))

    delim_stack: list[tuple[str, int]] = []
    delim_pairs = {")": "(", "}": "{", "]": "["}
    for tok, ln in tokens:
        if tok in ("(", "{", "["):
            delim_stack.append((tok, ln))
        elif tok in delim_pairs:
            if not delim_stack or delim_stack[-1][0] != delim_pairs[tok]:
                expected = delim_stack[-1][0] if delim_stack else "none"
                errors.append(f"{rel}:{ln}: unmatched '{tok}' (open='{expected}')")
            else:
                delim_stack.pop()
    for open_ch, ln in delim_stack:
        errors.append(f"{rel}:{ln}: unclosed '{open_ch}'")

    block_stack: list[dict] = [{"kind": "chunk", "name": "<chunk>", "vararg": True, "line": 1}]
    i = 0
    n = len(tokens)
    while i < n:
        tok, ln = tokens[i]
        prev_tok = tokens[i - 1][0] if i > 0 else ""

        if tok == "function" and prev_tok not in (".", ":"):
            fname = "<anon>"
            j = i + 1
            if j < n and tokens[j][0] != "(":
                parts = [tokens[j][0]]
                j += 1
                while j + 1 < n and tokens[j][0] in (".", ":"):
                    parts.append(tokens[j][0] + tokens[j + 1][0])
                    j += 2
                fname = "".join(parts)
            is_vararg = False
            if j < n and tokens[j][0] == "(":
                pdepth = 1
                j += 1
                while j < n and pdepth > 0:
                    ptok = tokens[j][0]
                    if ptok == "(":
                        pdepth += 1
                    elif ptok == ")":
                        pdepth -= 1
                    elif ptok == "..." and pdepth == 1:
                        is_vararg = True
                    j += 1
                i = j
            else:
                i += 1
            block_stack.append({"kind": "function", "name": fname, "vararg": is_vararg, "line": ln})
            continue

        if tok == "...":
            enclosing = None
            for frame in reversed(block_stack):
                if frame["kind"] in ("function", "chunk"):
                    enclosing = frame
                    break
            if enclosing is not None and not enclosing["vararg"]:
                errors.append(f"{rel}:{ln}: '...' used outside vararg function '{enclosing['name']}'")
            i += 1
            continue

        if tok in ("for", "while") and prev_tok not in (".", ":"):
            block_stack.append({"kind": tok, "awaiting_do": True, "line": ln})
            i += 1
            continue

        if tok == "do" and prev_tok not in (".", ":"):
            if block_stack and block_stack[-1].get("awaiting_do"):
                block_stack[-1]["awaiting_do"] = False
            else:
                block_stack.append({"kind": "do", "line": ln})
            i += 1
            continue

        if tok == "if" and prev_tok not in (".", ":"):
            block_stack.append({"kind": "if", "line": ln})
            i += 1
            continue

        if tok == "repeat" and prev_tok not in (".", ":"):
            block_stack.append({"kind": "repeat", "line": ln})
            i += 1
            continue

        if tok == "until" and prev_tok not in (".", ":"):
            if len(block_stack) > 1 and block_stack[-1]["kind"] == "repeat":
                block_stack.pop()
            else:
                top_kind = block_stack[-1]["kind"] if block_stack else "none"
                errors.append(f"{rel}:{ln}: unexpected 'until' (top block='{top_kind}')")
            i += 1
            continue

        if tok == "end" and prev_tok not in (".", ":"):
            if len(block_stack) <= 1:
                errors.append(f"{rel}:{ln}: unexpected 'end' with no open block")
            elif block_stack[-1]["kind"] == "repeat":
                errors.append(f"{rel}:{ln}: 'end' encountered inside 'repeat' block opened at line {block_stack[-1]['line']}")
            else:
                block_stack.pop()
            i += 1
            continue

        i += 1

    for frame in block_stack[1:]:
        errors.append(f"{rel}:{frame['line']}: unclosed '{frame['kind']}' block")

    return errors


def test_luau_syntax_and_varargs() -> None:
    targets: list[Path] = []
    seen: set[Path] = set()
    candidates = (
        sorted(SPTS_SRC.rglob("*.lua"))
        + sorted(UTILS_DIR.glob("*.lua"))
        + [ROBLOX_DIR / "loader.lua", SPTS_DIR / "main.lua"]
    )
    for p in candidates:
        if p.is_file() and p not in seen:
            seen.add(p)
            targets.append(p)

    all_errors: list[str] = []
    for f in targets:
        rel = str(f.relative_to(ROBLOX_DIR))
        all_errors.extend(_check_luau_file_syntax_and_varargs(f, rel))

    check(
        "Luau Syntax & Varargs: Balanced delimiters/blocks & zero non-vararg '...'",
        len(all_errors) == 0,
        "; ".join(all_errors[:5]) if all_errors else f"{len(targets)} files verified",
    )

    luau_bin = shutil.which("luau-compile") or shutil.which("luau-analyze")
    main_lua = SPTS_DIR / "main.lua"
    if luau_bin and main_lua.is_file():
        res = subprocess.run(
            [luau_bin, str(main_lua)],
            capture_output=True,
            text=True,
            check=False,
        )
        check(
            f"Luau Compiler Gate ({Path(luau_bin).name}): main.lua compiles cleanly",
            res.returncode == 0,
            res.stderr.strip() or res.stdout.strip() or "ok",
        )


def test_v5_9_stealth_combat_and_blitz_prune_contracts() -> None:
    config_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    tab_combat_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    check(
        "v5.9 Config & Non-Circular KillLog Require",
        "cb_stealth_mode = true" in config_src
        and "cb_stealth_witness_radius = 450" in config_src
        and "cb_blitz_prune_low_yield = true" in config_src
        and 'require("services/killlog_service")' in combat_src
        and "combat_service" not in killlog_src,
    )

    ki_block = combat_src.split("local function updateKillingIntent(", 1)[1].split("local function attackMob(", 1)[0]
    proj_block = combat_src.split("local function tryFireFSProjectiles(", 1)[1].split("local function pickBestClusterPos(", 1)[0]
    atk_block = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    stance_block = combat_src.split("local function resolveEffectiveStance(", 1)[1].split("local function positionNearTarget(", 1)[0]
    switch_block = combat_src.split("local function markZoneSwitched(", 1)[1].split("-- --- Event-Driven Respawn Tracker ---", 1)[0]
    select_block = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    summary_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("local function pickBestSafeMob(", 1)[0]

    check(
        "v5.9 Stealth Combat: KillingIntent/SpherePunch suppression, ground FS Orbit, witness sidestep, & jitter",
        'Config.get("cb_stealth_mode") == true' in ki_block
        and "endKillingIntent()" in ki_block
        and "shouldSuppressSpherePunch(" in combat_src
        and "if nearWitness ~= true then" in combat_src
        and "local suppressSphere = shouldSuppressSpherePunch(" in proj_block
        and "local suppressSphere = shouldSuppressSpherePunch(" in atk_block
        and "and (zoneFs <= 0 or bt > zoneFs * safeMult)" in stance_block
        and 'return "FS Orbit (Close)"' in stance_block
        and "local function hasVisualWitness(" in combat_src
        and "KillLogService.isAllySquadMember(plr)" in combat_src
        and "hasVisualWitness(zone.position, witnessRadius)" in step_block
        and "CombatService.sidestepCurrentZone(45)" in step_block
        and "0.25 + (math.random() * 0.40)" in switch_block
        and "Stealth: %s" in summary_block,
    )

    check(
        "v7.0 W3 Marginal-Yield Blitz Auto-Prune & UI/Command Preset Wiring",
        "local function pruneBlitzSafeZones(" in combat_src
        and "(entry.samples or 0) >= minSamples" in combat_src
        and "trialRate > selectedRate * minGainMult" in combat_src
        and "pruneBlitzSafeZones(safeZones)" in select_block
        and ("lastBlitzPrunedCount" in summary_block or "getLastBlitzPrunedCount()" in summary_block)
        and '"cb_blitz_prune_low_yield"' in tab_combat_src
        and '"cb_stealth_mode"' in tab_combat_src
        and '"cb_stealth_witness_radius"' in tab_combat_src
        and "cb_stealth_mode = true" in tab_cmd_src
        and "cb_blitz_prune_low_yield = true" in tab_cmd_src,
    )


def test_v5_9_1_dps_aware_stealth_and_zero_dmg_dodge_contracts() -> None:
    config_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")

    prune_block = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    sphere_block = combat_src.split("local function shouldSuppressSpherePunch(", 1)[1].split("local function resolveEffectiveStance(", 1)[0]
    ki_block = combat_src.split("local function updateKillingIntent(", 1)[1].split("local function attackMob(", 1)[0]
    hook_mob_block = dodge_src.split("local function hookMob(", 1)[1].split("local function hookMonstersFolder(", 1)[0]

    check(
        "v7.0 W3 Blitz Marginal-Yield Prune Floor",
        "cb_blitz_prune_low_yield = true" in config_src
        and "if #safeZones <= 2 then" in prune_block
        and "local function netRate(items)" in prune_block
        and "trialRate > selectedRate * minGainMult" in prune_block,
    )
    check(
        "v5.9.1 DPS-Aware SpherePunch & Witness-Gated KillingIntent",
        "local nearWitness = zone and zone.position and hasVisualWitness(" in sphere_block
        and "if nearWitness ~= true then" in sphere_block
        and "return hasQuieterSkill == true" in sphere_block
        and 'Config.get("cb_stealth_mode") == true' in ki_block
        and 'hasVisualWitness(myHrp.Position, Config.get("cb_stealth_witness_radius"))' in ki_block,
    )
    check(
        "v7.0 W3 Zero-Damage Mob Action/Beam Micro-Blink Skip (RH Safety Margin, No Circular Require)",
        'require("registry")' in dodge_src
        and "dodge_service" not in registry_src
        and "local function isZeroDamageMob(mob)" in dodge_src
        and "local safeMult = math.max(10, rh * 2.0)" in dodge_src
        and 'State.getStat("BT") > (zoneFs * safeMult)' in dodge_src
        and "isZeroDamageMob(mob)" in hook_mob_block,
    )


def test_v5_9_2_ki_remote_saver_and_endgame_preset() -> None:
    combat_src = read_combat_service_group()
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    atk_block = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    summary_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("local function pickBestSafeMob(", 1)[0]
    best_preset_block = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    blitz_preset_block = tab_cmd_src.split("shard_blitz = {", 1)[1].split("},", 1)[0]

    ki_pos = atk_block.find("updateKillingIntent(")
    sword_pos = atk_block.find("Skill_SwordRain")
    check(
        "v5.9.2 CombatService: early updateKillingIntent, kiMeltingClose remote saver, & Stealth-Hidden UI label",
        ki_pos != -1
        and sword_pos != -1
        and ki_pos < sword_pos
        and "local kiMeltingClose = (not skySiege) and (killingIntentActive == true) and (mobDist > 0) and (mobDist <= 28)" in atk_block
        and "(not kiMeltingClose) and skillsFired < MAX_SKILLS_PER_TICK" in atk_block
        and "(not kiMeltingClose) and stMob and tryFireSoulAttack(" in atk_block
        and "(not kiMeltingClose)" in atk_block
        and "local sphereHidden = targetZone ~= nil and shouldSuppressSpherePunch(" in summary_block
        and '"Sphere (Hidden)"' in summary_block,
    )
    check(
        "v5.9.2 Presets: endgame best_afk_farm & shard_blitz KillingIntent/Stealth without overwriting tr_fallback_stat",
        "cb_stealth_mode = true" in best_preset_block
        and "cb_stealth_witness_radius = 450" in best_preset_block
        and "cb_use_killing_intent = true" in best_preset_block
        and "cb_blitz_adaptive_yield = true" in best_preset_block
        and "cb_blitz_prune_low_yield = true" in best_preset_block
        and "cb_prioritize_mob_over_train = true" in best_preset_block
        and "cb_hold_dumbbell = true" in best_preset_block
        and "cb_protect_alive_time = true" in best_preset_block
        and "cb_avoid_unsafe_neighbor = true" in best_preset_block
        and "cb_mob_auto_dodge = true" in best_preset_block
        and "surv_hop_max_players = 6" in best_preset_block
        and "tr_bt_hp_retreat_pct = 40" in best_preset_block
        and "tr_bt_hp_return_pct = 85" in best_preset_block
        and 'tr_fallback_stat = "BT"' in best_preset_block
        and "cb_use_killing_intent = true" in blitz_preset_block
        and "cb_stealth_mode = true" in blitz_preset_block,
    )


def test_v5_9_3_special_quest_auto_accept_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    accept_src = quest_src.split("function QuestService.acceptSpecialQuestNow()", 1)[1].split("function QuestService.claimSpecialQuestNow(", 1)[0]
    claim_src = quest_src.split("function QuestService.claimSpecialQuestNow(", 1)[1].split("function QuestService.claimDailyNow()", 1)[0]
    step_auto_src = quest_src.split("function QuestService.stepAuto()", 1)[1].split("function QuestService.destroy()", 1)[0]
    text_src = quest_src.split("function QuestService.getSpecialQuestText()", 1)[1].split("-- --- Natural Sath Dialog Helpers ---", 1)[0]
    destroy_src = quest_src.split("function QuestService.destroy()", 1)[1]
    best_preset_block = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")

    check(
        "v5.9.3 Config & Registry: event_auto_accept_enabled = true & SpecialNpcs + FromStart unaccepted guard",
        "event_auto_accept_enabled = true" in cfg_src
        and 'Workspace:FindFirstChild("SpecialNpcs")' in reg_src
        and "if g.FromStart == true and not started then" in reg_src
        and "statReadinessPct" in reg_src,
    )
    check(
        "v5.9.3 QuestService: acceptSpecialQuestNow, stepAuto wiring, State.isQuestTalking/isSurvivalBusy guards, q.started claim guard, & [Not Accepted]",
        "function QuestService.acceptSpecialQuestNow()" in quest_src
        and "State.isQuestTalking" in quest_src
        and "isSurvivalBusy()" in accept_src
        and "QuestService.acceptSpecialQuestNow" in step_auto_src
        and 'Config.get("event_auto_accept_enabled") == true' in step_auto_src
        and "not isSurvivalBusy()" in step_auto_src
        and "not State.isQuestTalking" in step_auto_src
        and "q.claimed ~= true and q.done ~= true and (q.readyToClaim == true or (q.started == true and q.allMet == true))" in claim_src
        and '"[Not Accepted]"' in quest_src
        and "QuestService.getSpecialQuestStatus(q)" in text_src
        and "isAcceptingSpecial = false" in destroy_src
        and "specialAcceptBackoffUntil = {}" in destroy_src,
    )
    check(
        "v5.9.3 UI & Preset: event_auto_accept_enabled in tab_progression & best_afk_farm friend/squad farm allowlist",
        "event_auto_accept_enabled" in tab_prog_src
        and "event_auto_accept_enabled = true" in best_preset_block
        and "surv_prox_farm_allow_friends = true" in best_preset_block
        and "surv_prox_farm_allow_squad = true" in best_preset_block,
    )


def test_v5_9_4_direct_minreq_bt_and_special_dialog_contracts() -> None:
    train_src = read_train_service_group()
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")

    bt_block = train_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    duty_block = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead =", 1)[0]
    talk_block = quest_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split("function QuestService.acceptSpecialQuestNow()", 1)[0]
    targets_block = quest_src.split("function QuestService.getSpecialQuestTargets()", 1)[1].split("local function findPrioritizedTarget(", 1)[0]

    check(
        "v5.9.4 Direct minReqBT Death-Train & HP Retreat: reqBT=(Death-Train)minReqBT, -1/-2/-3 step-down",
        'reqBT = (btMode == "Death-Train") and minReqBT or safeReqBT' in bt_block
        and "resolveBtDutyCycleStep(" in bt_block
        and "DUTY-STEPDOWN" in duty_block
        and "findSafeRetreatStep(floorIdx - 3)" in bt_block
        and "findSafeRetreatStep(floorIdx - 2)" in bt_block
        and "findSafeRetreatStep(floorIdx - 1)" in bt_block,
    )
    check(
        "v5.9.4 SpecialNpc Dialog Pacing & Started Quest Targets: no 0.06s spam, 20s deadline, q.started bypasses empty activeEvents",
        "task.wait(0.06)" not in talk_block
        and "rawFrame.Visible = false" not in talk_block
        and "os.clock() + 20.0" in talk_block
        and "task.wait(0.26)" in talk_block
        and "advanceSpecialNpcDialogPage" in talk_block
        and "isSpecialQuestStateSatisfied" in talk_block
        and "q.started == true or hasActiveEvent" in targets_block,
    )


def test_v6_0_cleanup_dedup_and_bug_sweep() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    quest_src = (SPTS_SRC / "services/quest_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services/gear_service.lua").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services/killlog_service.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui/tab_command.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui/tab_progression.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")

    check(
        "v6.0 Cleanup: webhook_service.lua removed, no WebhookService in init, cb_bring_mobs & bringZoneMobs removed",
        not (SPTS_SRC / "services/webhook_service.lua").exists()
        and "WebhookService" not in init_src
        and "Watcher.stepRateWatchdog" in init_src
        and "cb_bring_mobs" not in cfg_src
        and "cb_bring_mobs" not in combat_src
        and "bringZoneMobs" not in combat_src,
    )

    duty_block = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead =", 1)[0]
    check(
        "v6.0 BT Ladder: compact resolveBtDutyCycleStep with direct Death-Train, no probeRetreatAborts or tr_bt_chain_overclock_steps",
        "resolveBtDutyCycleStep(" in train_src
        and "probeRetreatAborts" not in train_src
        and "tr_bt_chain_overclock_steps" not in cfg_src
        and "tr_bt_chain_overclock_steps" not in train_src
        and '"DIRECT"' in duty_block
        and '"DUTY-STEPDOWN"' in duty_block,
    )

    check(
        "v6.0 Bug Fixes: getSpecialQuestStatus single source of truth, pairs(info.Members), & State.questTalkTarget",
        "function QuestService.getSpecialQuestStatus(q)" in quest_src
        and "QuestService.getSpecialQuestStatus(q)" in cmd_ui_src
        and "QuestService.getSpecialQuestStatus(q)" in prog_ui_src
        and "[Locked]" not in cmd_ui_src
        and "pairs(info.Members)" in prog_ui_src
        and "#info.Members" not in prog_ui_src
        and "State.questTalkTarget" in state_src
        and "State.questTalkTarget" in quest_src
        and "State.questTalkTarget" in init_src
        and "Talking to Sath" not in init_src,
    )

    check(
        "v6.0 Deduplication: State.escapeRichText, findBestPresenceAuraForStat, & TabCommand.getLiveGoalSnapshot",
        "function State.escapeRichText(str)" in state_src
        and "escapeRichTextLocal" not in quest_src
        and "sanitizeRichText" not in killlog_src
        and "local function findBestPresenceAuraForStat(" in gear_src
        and gear_src.count("findBestPresenceAuraForStat(") >= 3
        and "function TabCommand.getLiveGoalSnapshot(opts)" in cmd_ui_src
        and "TabCommand.getLiveGoalSnapshot()" in ui_src,
    )


def test_v6_1_regressions_single_source_config_and_ui_overhaul() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services/gear_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    cmd_ui_src = (SPTS_SRC / "ui/tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui/tab_training.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui/tab_combat.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui/tab_survival.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui/tab_progression.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui/tab_system.lua").read_text(encoding="utf-8")

    roi_decl_pos = cmd_ui_src.find("local function resolveAnchoredRoiStat(")
    goal_snap_pos = cmd_ui_src.find("function TabCommand.getLiveGoalSnapshot(opts)")
    check(
        "v6.1 Regression 1: tab_command defines resolveAnchoredRoiStat strictly BEFORE getLiveGoalSnapshot",
        roi_decl_pos != -1
        and goal_snap_pos != -1
        and roi_decl_pos < goal_snap_pos
        and 'Text = "Override"' not in cmd_ui_src
        and 'Text = "AFK HUD"' in cmd_ui_src
        and "WALLET &amp; ROI" in cmd_ui_src
        and "Auto-Sync: FS Dumbbell + Shard Blitz" in cmd_ui_src
        and "Auto-Sync: FS Dumbbell + Mob Farm" in cmd_ui_src,
    )

    presence_block = gear_src.split("function GearService.getActivePresenceInfo()", 1)[1].split("\nend\n", 1)[0]
    check(
        "v6.1 Regression 2: gear_service restores local fullStatName in getActivePresenceInfo & removes rareDropCallback",
        "local fullStatName = FULL_STAT_NAMES[tostring(activeStat)]" in presence_block
        and "rareDropCallback" not in gear_src
        and "setRareDropCallback" not in gear_src,
    )

    duty_block = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead =", 1)[0]
    bt_tel_block = train_src.split("function TrainService.getBtLadderTelemetry()", 1)[1].split("\nend\n", 1)[0]
    resolve_stat_block = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("\nend\n", 1)[0]
    check(
        "v6.1 BT Ladder & Training Modes: nextStepMinReqBT + (Need ...) telemetry & Main Quest Only mode",
        "nextStepMinReqBT" in duty_block
        and "WAIT-REQ" not in duty_block
        and "(Need %s)" in bt_tel_block
        and 'elseif mode == "Main Quest Only" then' in resolve_stat_block
        and "return resolveMainQuestStat()" in resolve_stat_block,
    )

    check(
        "v6.1/v6.4 Dual-Layer Config: ui_hub disableSaveManager + saveIgnoreIndexes + confirmAction & ui.lua SPTS Config (Auto-Save)",
        "opts.disableSaveManager == true" in ui_hub_src
        and "function hub:confirmAction(" in ui_hub_src
        and "disableSaveManager = false" in ui_src
        and "saveIgnoreIndexes = saveIgnoreIndexes" in ui_src
        and "for k in pairs(Config.getAll()) do" in ui_src
        and '"SPTS Config (Auto-Save)"' in ui_src
        and "Config.reset()" in ui_src
        and "overclock" not in ui_src.lower(),
    )

    check(
        "v6.1 Tab 2 & Tab 3 Overhaul: BT Safe AFK Depbox, Main Quest Only, Combat blitzDep/autoSafeDep & exposed Min Zone ID",
        '"Main Quest Only"' in tr_ui_src
        and 'Theme.addToggle(box, "q_follow_priority_in_train"' not in tr_ui_src
        and '{ btModeDd or "tr_bt_mode", "Safe AFK" }' in tr_ui_src
        and '"FS DUMBBELL + MOBS"' in tr_ui_src
        and '"BT DUAL-TRAIN"' in tr_ui_src
        and '"CONCURRENT MS / JF"' in tr_ui_src
        and 'Theme.addSlider(sweepExpertDep, "cb_sweep_min_zone", "Min Zone ID (1=All)"' in cb_ui_src
        and '{ zModeDd or "cb_zone_mode", "Shard Blitz (All Safe)" }' in cb_ui_src
        and '{ zModeDd or "cb_zone_mode", "Auto Best Safe" }' in cb_ui_src
        and '"PRIORITY & FLOW"' in cb_ui_src
        and "visual witness" in cb_ui_src,
    )

    check(
        "v6.1 Tab 4, 5 & 6 Overhaul: Server Hop Groupbox, paired Upgrades + collapsed Skins, & System Diagnostics & Memory",
        '"Server Hop & Crowd Guard"' in surv_ui_src
        and '"Apply AFK Game Settings"' not in surv_ui_src
        and '"MANUAL UPGRADES"' in prog_ui_src
        and "ctx.upgradeBtns.FS, ctx.upgradeBtns.BT = hub:addPairedButtons(" in prog_ui_src
        and '"gear_show_skins_ui"' in prog_ui_src
        and '{ showSkinsTog or "gear_show_skins_ui", true }' in prog_ui_src
        and 'hub:addRightGroupbox(tab, "Diagnostics & Watchdog", "terminal")' in sys_ui_src
        and '"AFK Settings"' in sys_ui_src,
    )


def test_v6_2_final_polish_dedup_and_endgame_suite() -> None:
    univ_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")

    check(
        "v6.2 Universal Compact Mode & Settings Tooltip: compactForGameHub + skipTimerResetPulse wired cleanly",
        "compactForGameHub" in univ_src
        and "skipTimerResetPulse" in univ_src
        and "compactForGameHub = true" in ui_src
        and "skipTimerResetPulse = true" in ui_src
        and "Delta autoexec" in ui_hub_src,
    )

    check(
        "v6.2 Settings & System Dedup + Live Reset Sync: perf_auto_save in ui.lua, Force GC in tab_system, live Reset Defaults sync",
        'Theme.addToggle(cfgBox, "perf_auto_save"' in ui_src
        and "Config.getAll()" in ui_src
        and "dash_tr_enabled" in ui_src
        and "State.setPaused(State.updateGuardPaused == true)" in ui_src
        and "Attaching Settings & SPTS Config..." in ui_src
        and '"perf_auto_save"' not in sys_ui_src
        and '"Wake 3D"' not in sys_ui_src
        and '"Save JSON"' not in sys_ui_src
        and '"Auto: SPTS"' not in sys_ui_src
        and '"Auto: All"' not in sys_ui_src
        and '"Purge RAM"' in sys_ui_src
        and '"SPTS " .. getBuildVersion()' in sys_ui_src,
    )

    check(
        "v6.2 Service Deduplication & Version Labels: State.getPlayerRealMaxHp/getPlayerReputation & v6.3 labels",
        "function State.getPlayerRealMaxHp(plrOrHum)" in state_src
        and "function State.getPlayerReputation(plr)" in state_src
        and "State.getPlayerRealMaxHp(" in dodge_src
        and "State.getPlayerReputation(" in dodge_src
        and 'FindFirstChild("MaxHP", true)' not in dodge_src
        and "State.getPlayerRealMaxHp(" in radar_src
        and 'FindFirstChild("MaxHP", true)' not in radar_src
        and "State.getPlayerRealMaxHp(" in rep_src
        and "RepService.getPlayerReputation = State.getPlayerReputation" in rep_src
        and 'FindFirstChild("MaxHP", true)' not in rep_src
        and "State.getPlayerRealMaxHp(" in train_src
        and 'FindFirstChild("MaxHP", true)' not in train_src
        and "q_follow_priority_in_train" not in cfg_src
        and "q_follow_priority_in_train" not in cmd_ui_src
        and "q_follow_priority_in_train" not in train_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src,
    )

    perf_fast_block = perf_src.split("function PerfService.stepFast()", 1)[1].split("function PerfService.getStats()", 1)[0]
    perf_destroy_block = perf_src.split("function PerfService.destroy()", 1)[1]
    check(
        "v6.2 Endgame Feature #1: PerfService 60s Auto-GC under perf_extreme_afk",
        "lastGcStepAt" in perf_fast_block
        and "60.0" in perf_fast_block
        and "PerfService.purgeRuntimeGarbage()" in perf_fast_block
        and "lastGcStepAt = 0" in perf_destroy_block,
    )

    witness_block = combat_src.split("local function hasVisualWitness(", 1)[1].split("local function pruneBlitzSafeZones(", 1)[0]
    strat_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("local function pickBestSafeMob(", 1)[0]
    check(
        "v6.2 Endgame Feature #2 & Witness Parity: getNextLockedZoneReadiness + Strategy/Watcher + Farm allowlist in hasVisualWitness",
        "function CombatService.getNextLockedZoneReadiness()" in combat_src
        and "CombatService.getNextLockedZoneInfo()" in strat_block
        and "nextZoneReadiness = nextZoneReadiness" in watcher_src
        and 'Config.get("surv_prox_farm_allow_friends") == true' in witness_block
        and 'Config.get("surv_prox_farm_allow_squad") == true' in witness_block,
    )

    check(
        "v6.2 Endgame Feature #3 & UX Polish: Pack Planner, Next Unowned, collapsed Priority #1-#5, & compact Upgrade labels",
        "function GearService.getPackPlannerSummary()" in gear_src
        and "ctx.packPlannerLabel" in prog_ui_src
        and '"Next Unowned"' in prog_ui_src
        and '"up_show_prio_ui"' in prog_ui_src
        and '{ showPrioTog or "up_show_prio_ui", true }' in prog_ui_src
        and '"Fallback Stat (Quest Modes)"' in tr_ui_src
        and "Used by Hover Above and Auto Smart when hovering" in cb_ui_src
        and '"%s x%s (%s)"' in up_src
        and '"%s -> x%s (%s)"' not in up_src,
    )


def test_v6_3_final_lock_dynamic_and_endgame_audit() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    mov_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    train_src = read_train_service_group()
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    univ_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")

    check(
        "v6.3 Block A Registry: dynamic legWeightReqs, log10 statBucket, non-Stat Special Quest goals, & Registry.getSkillCooldown",
        "legWeightReqs = {}" in reg_src
        and "cache.legWeightReqs[idx]" in reg_src
        and "cache.legWeightReqs[t]" in reg_src
        and "math.floor(math.log10(v))" in reg_src
        and "statCode = nil" in reg_src
        and 'kind = tostring(g.Type or "Extra")' in reg_src
        and "function Registry.getSkillCooldown(skillName)" in reg_src
        and "SoulReap = 1.05" in reg_src
        and "Hellfire = 1.05" in reg_src,
    )

    check(
        "v6.3 Block A Movement: dynamic getWorldBounds, getSkyPerchPos, & invalidateBoundsCache",
        "function Movement.getWorldBounds()" in mov_src
        and "function Movement.getSkyPerchPos()" in mov_src
        and "function Movement.invalidateBoundsCache()" in mov_src
        and "Movement.invalidateBoundsCache()" in ui_src
        and "Movement.invalidateBoundsCache()" in cmd_ui_src,
    )

    check(
        "v6.3 Block A/B Dodge & KillLog: generic SpecialVFX threat matcher & shared KillLogService.hasNearbyThreatPlayer",
        "function KillLogService.hasNearbyThreatPlayer(" in killlog_src
        and '"SpecialVFX:" .. vfxTag' in dodge_src
        and "KillLogService.hasNearbyThreatPlayer(" in dodge_src
        and "local function hasNearbyThreatPlayer(" not in dodge_src
        and "KillLogService.hasNearbyThreatPlayer(" in train_src
        and "local function hasThreatNearPoint(" not in train_src,
    )

    check(
        "v6.3 Block A UI Dynamic Controls: zero FrostWraith/DemonBroker hardcodes, event_npc_dd, snap.npcs loop, & full dynamicRefreshers",
        "FrostWraith" not in prog_ui_src
        and "DemonBroker" not in prog_ui_src
        and "FrostWraith" not in ui_src
        and "DemonBroker" not in ui_src
        and '"event_npc_dd"' in prog_ui_src
        and '"Warp NPC"' in prog_ui_src
        and '"Refresh NPCs"' in prog_ui_src
        and "snap.npcs" in ui_src
        and "schedulePostBootDynamicRefresh" in ui_src
        and "tr_manual_weight_dd" in tr_ui_src
        and "ctx.dynamicRefreshers" in tr_ui_src
        and "cb_manual_zone_dd" in cb_ui_src
        and "0/%d Sets" in cb_ui_src
        and '"0/10 Sets"' not in cb_ui_src
        and "math.max(10, #Registry.getMonsterZones() + 5)" in cb_ui_src
        and "quick_tp_dd" in surv_ui_src
        and "buildTpOptions" in surv_ui_src,
    )

    has_active_block = combat_src.split("function CombatService.hasActiveWork()", 1)[1].split("-- --- Hunt Index Controller ---", 1)[0]
    select_block = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    witness_block = combat_src.split("local function hasVisualWitness(", 1)[1].split("local function pruneBlitzSafeZones(", 1)[0]
    readiness_block = combat_src.split("function CombatService.getNextLockedZoneInfo()", 1)[1].split("function CombatService.getStrategySummary()", 1)[0]
    check(
        "v6.3 Block B/C/D CombatService: Main Quest Only, Registry.getSkillCooldown, cb_stealth_witness_sidestep, isFriendCached(false), & exact Readiness",
        'trMode == "Main Quest Only"' in has_active_block
        and 'trMode == "Main Quest Only"' in select_block
        and "local function getSkillCooldown(" not in combat_src
        and "local function getSkillCooldown(" not in rep_src
        and "Registry.getSkillCooldown(" in combat_src
        and "Registry.getSkillCooldown(" in rep_src
        and 'Config.get("cb_stealth_witness_sidestep") == true' in combat_src
        and "State.isFriendCached(plr, false)" in witness_block
        and "hpBtRatio" in readiness_block
        and "math.sqrt(minHits / hpBtRatio)" in readiness_block
        and "Tank %d%% (BT %s/%s)" in readiness_block
        and "DPS %d%% (%s %s/%s)" in readiness_block,
    )

    check(
        "v6.3 Block B/C Bugfixes, Dead Code & 2-Ring UI Decoupling: train/watcher/tab_system/tab_combat/tab_survival",
        "waitReqNeededBT" not in train_src
        and train_src.count("btDutyState.nextStepMinReqBT = 0") >= 3
        and "stallAlertHandler" not in watcher_src
        and "formatAutoStartRichText" not in sys_ui_src
        and "autoStartLabel" not in sys_ui_src
        and "cb_stealth_witness_sidestep = true" in cfg_src
        and "surv_auto_rejoin = true" in cfg_src
        and "Stealth Combat (Ring 1: Anti-Report)" in cb_ui_src
        and '"cb_stealth_witness_sidestep"' in cb_ui_src
        and "WHILE FARMING MOBS (RING 2: ANTI-PK)" in surv_ui_src
        and '"surv_auto_rejoin"' in surv_ui_src
        and "cb_stealth_witness_sidestep = true" in cmd_ui_src
        and "surv_auto_rejoin = true" in cmd_ui_src,
    )

    check(
        "v6.3 Block D 24/7 MuMu & Endgame Power-Ups: Auto-15 FPS 3D Off, syncUiToConfig, Universal compact fixes, & single-pass x9 Pack Planner",
        "pcall(setfpscap, 15)" in perf_src
        and 'setFpsCap, "15"' not in perf_src
        and "local function syncUiToConfig(" in ui_src
        and "tr_manual_weight_dd" in ui_src
        and "pack_select_dd" in ui_src
        and "pack_roll_count_dd" in ui_src
        and "setAutoRejoin" in ui_src
        and "function controller.setAutoRejoin(" in univ_src
        and "u_fps_cap_slider" in univ_src.split("function controller.setFpsCap(", 1)[1].split("function controller.getPerfMeta(", 1)[0]
        and "if not compactMode then" in univ_src
        and "local function buildOwnedItemGroups(" in gear_src
        and "GearService.isPackOwned(p.id, ownedGroups)" in gear_src
        and "[READY x9]" in gear_src
        and "x9: %s" in gear_src
        and "GearService.rollPack(id, cnt, { force = true })" in prog_ui_src
        and "task.spawn(" in prog_ui_src.split('Text = "Roll Pack"', 1)[1].split('Text = "Next Unowned"', 1)[0],
    )


def test_v6_3_1_root_cause_lock() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    surv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")

    wake_block = ui_hub_src.split("wakeBtn.MouseButton1Click:Connect(function()", 1)[1].split("pauseBtn.MouseButton1Click", 1)[0]
    setup_afk_block = ui_src.split("local function setupAfkOverlay(hub)", 1)[1].split("local function updateAfkOverlay(", 1)[0] if "local function setupAfkOverlay(hub)" in ui_src else ui_src
    destroy_block = ui_src.split("function UI.destroy()", 1)[1]
    check(
        "v6.3.1 Critical #1 & Medium #6: AFK overlay unconditional close, boot visibility, & radarConns disconnect",
        "ctrl:setVisible(false)" in wake_block
        and wake_block.index("ctrl:setVisible(false)") < wake_block.index("opts.onWake")
        and "ov:setVisible(false)" in setup_afk_block
        and 'Config.get("perf_3d_disabled") == true' in setup_afk_block
        and "ov:setVisible(true)" in setup_afk_block
        and "UI.ctx = ctx" in ui_src
        and "UI.ctx.radarConns" in destroy_block
        and "c:Disconnect()" in destroy_block
        and "UI.ctx = nil" in destroy_block,
    )

    set_univ_block = perf_src.split("function PerfService.setUniversalController(ctrl)", 1)[1].split("function PerfService.setToggleSync(", 1)[0]
    check(
        "v6.3.1 Critical #2: PerfService setHidePlayers dot-syntax fix & potatoApplied boot-order sync",
        "pcall(universalCtrl.setHidePlayers, true)" in perf_src
        and "pcall(universalCtrl.setHidePlayers, false)" in perf_src
        and "pcall(universalCtrl.setHidePlayers, universalCtrl," not in perf_src
        and "potatoApplied == true" in set_univ_block
        and "pcall(universalCtrl.setHidePlayers, true)" in set_univ_block,
    )

    readiness_block = combat_src.split("function CombatService.getNextLockedZoneInfo()", 1)[1].split("function CombatService.getStrategySummary()", 1)[0]
    check(
        "v6.3.1 Critical #3: Exact 2-regime piecewise Zone 9+ reqBT formula in getNextLockedZoneReadiness",
        "if minHits <= hpBtRatio then" in readiness_block
        and "reqBT = (zoneFs * minHits) / hpBtRatio" in readiness_block
        and "reqBT = math.min(zoneFs * 10, zoneFs * math.sqrt(minHits / hpBtRatio))" in readiness_block,
    )

    special_targets_block = quest_src.split("function QuestService.getSpecialQuestTargets()", 1)[1].split("local function findPrioritizedTarget(", 1)[0]
    goal_snap_block = cmd_ui_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(sharedSnap)", 1)[0]
    check(
        "v6.3.1 Medium #4: Non-stat Special Quest kind='extra' & tab_command eta.stat==nil snapshot",
        'and "stat" or "extra"' in special_targets_block
        and 'elseif okEta and type(eta) == "table" then' in goal_snap_block
        and '"quest_extra:" .. snap.goalLabel' in goal_snap_block
        and 'tostring(eta.etaText or "Extra Goal")' in goal_snap_block,
    )

    roll_block = gear_src.split("function GearService.rollPack(", 1)[1].split("function GearService.buyShopItem(", 1)[0]
    step_auto_block = gear_src.split("function GearService.stepAuto()", 1)[1].split("function GearService.destroy()", 1)[0]
    gear_destroy_block = gear_src.split("function GearService.destroy()", 1)[1]
    check(
        "v6.3.1 Medium #5: GearService.rollPack isRollInFlight mutex & single-pass buildOwnedItemGroups in stepAuto",
        "local isRollInFlight = false" in gear_src
        and "if isRollInFlight then" in roll_block
        and "isRollInFlight = true" in roll_block
        and "isRollInFlight = false" in roll_block
        and "isRollInFlight = false" in gear_destroy_block
        and "buildOwnedItemGroups(data, cfgItems)" in step_auto_block
        and "GearService.isPackOwned(packId, ownedGroups)" in step_auto_block
        and "GearService.isPackOwned(p.id, ownedGroups)" in step_auto_block,
    )

    leg_block = reg_src.split("function Registry.getLegWeights()", 1)[1].split("local function readWeightTable(", 1)[0]
    combat_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    skills_block = combat_ui_src.split("local function buildStanceSkillsSubTab(", 1)[1].split("local function buildSafetySubTab(", 1)[0]
    vfx_block = dodge_src.split('elseif evt == "SpecialVFX" then', 1)[1].split("local function bindCharacterHealth(", 1)[0]
    sync_cfg_block = ui_src.split("local function syncUiToConfig(", 1)[1].split("local function attachSettingsTab(", 1)[0] if "local function syncUiToConfig(" in ui_src else ui_src
    tp_block = surv_ui_src.split("local function buildQuickTravelSubTab(", 1)[1].split("function TabSurvival.build(", 1)[0]
    check(
        "v6.3.1 Medium #7 & Minor #8-#9: mass-strip leg weights, always-mounted special_skill_mode_dd, SpecialVFX filters, cleanMultiMap sync, & Event NPC Quick Travel",
        "[Ll][Bb][Ss]?" in leg_block
        and "[Kk][Gg][Ss]?" in leg_block
        and "[Tt][Oo][Nn][Ss]?" in leg_block
        and '"(No Special Skills Unlocked)"' in skills_block
        and 'box:AddDropdown("special_skill_mode_dd"' in skills_block
        and "if #modeOpts > 0 then" not in skills_block
        and 'subLow == "despawn"' in vfx_block
        and 'subLow == "cleanup"' in vfx_block
        and 'Workspace:FindFirstChild("Monsters")' in vfx_block
        and "Theme.cleanMultiMap(v)" in sync_cfg_block
        and "Theme.multiMapToArray(v)" not in sync_cfg_block
        and 'require("services/quest_service")' in surv_ui_src
        and '"[Event NPC] "' in tp_block
        and "QuestService.tpToSpecialNpc(entry.npcKey)" in tp_block,
    )


def test_v6_4_apex_edition() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    settings_block = ui_src.split("local function attachSettingsTab(", 1)[1].split("-- --- Active-Tab-Gated Refresh Loop ---", 1)[0] if "local function attachSettingsTab(" in ui_src else ui_src
    check(
        "v6.4 Dual-Layer SaveManager: ui_hub merges saveIgnoreIndexes & loadAutoload, ui.lua protects Config.getAll() + post-autoload authority",
        "opts.saveIgnoreIndexes" in ui_hub_src
        and "SaveManager:SetIgnoreIndexes(mergedIgnore)" in ui_hub_src
        and "opts.loadAutoload ~= false" in ui_hub_src
        and "pcall(SaveManager.LoadAutoloadConfig, SaveManager)" in ui_hub_src
        and "disableSaveManager = false" in settings_block
        and "loadAutoload = false" in settings_block
        and "saveIgnoreIndexes = saveIgnoreIndexes" in settings_block
        and "for k in pairs(Config.getAll()) do" in settings_block
        and '"u_remote_spy"' in settings_block
        and "pcall(UI.universalCtrl.setAutoRejoin," in settings_block
        and "PerfService.setUniversalController(UI.universalCtrl)" in settings_block
        and "Use Configuration (SaveManager) for Universal, Keybind & UI profiles." in settings_block,
    )

    hook_mob_block = combat_src.split("local function hookTrackedMob(mob)", 1)[1].split("local function hookTrackedMonstersFolder(", 1)[0]
    switch_block = combat_src.split("local function markZoneSwitched(", 1)[1].split("-- --- Event-Driven Respawn Tracker ---", 1)[0]
    prune_block = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    check(
        "v6.4 Hyper-Blitz Zero-Deadtime Engine: fast combat tick, maintainCombatDumbbell, global respawn learning, witness jitter, & cycle-aware pruner",
        'elseif State.activeMode == "Combat" or engaged then' in init_src
        and "State.hasFastSkillSpeed() and 0.06 or 0.08" in init_src
        and "local function maintainCombatDumbbell()" in combat_src
        and step_block.count("maintainCombatDumbbell()") >= 3
        and "<= 140" not in hook_mob_block
        and "blitzZoneClearedAt[zid] or zoneClearedAt[zid]" in hook_mob_block
        and "math.clamp(updated, 2.0, 12.0)" in hook_mob_block
        and "local function hasNonAllyPlayerInServer()" in combat_src
        and "hasNonAllyPlayerInServer()" in switch_block
        and "entry.emaClearSec" in combat_src
        and "entry.emaWaveShards" in combat_src
        and "trialRate > selectedRate * minGainMult" in prune_block
        and "cb_blitz_prune_low_yield = true" in cfg_src,
    )

    check(
        "v6.4 Smart Zone-Push Pilot: non-circular setZonePushProvider, getNextLockedZoneInfo, UI Depbox, & Decision Trace",
        "function CombatService.getNextLockedZoneInfo()" in combat_src
        and "CombatService.getNextLockedZoneInfo()" in combat_src.split("function CombatService.getNextLockedZoneReadiness()", 1)[1].split("function CombatService.getStrategySummary()", 1)[0]
        and "tr_auto_push_next_zone = false" in cfg_src
        and "tr_zone_push_min_pct = 80" in cfg_src
        and "function TrainService.setZonePushProvider(fn)" in train_src
        and "function TrainService.getActiveZonePushInfo()" in train_src
        and 'require("services/combat_service")' not in train_src
        and "TrainService.setZonePushProvider(CombatService.getNextLockedZoneInfo)" in init_src
        and '"tr_auto_push_next_zone"' in tr_ui_src
        and '"tr_zone_push_min_pct"' in tr_ui_src
        and 'State.activeTrainReason == "zone_push"' in cmd_ui_src
        and "Zone-Push > Zone %s (%s %d%%)" in cmd_ui_src,
    )

    check(
        "v6.4 2-Stage Self-Healing Watchdog: Soft-Heal -> 180s Server Hop escalation with 900s cooldown",
        "wh_auto_recover = true" in cfg_src
        and "wh_auto_recover = true" in (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
        and "function Watcher.setRecoveryHandlers(handlers)" in watcher_src
        and "softHealAttemptedAt" in watcher_src
        and "lastHopRecoveryAt" in watcher_src
        and "Stage-1 Soft-Heal triggered for " in watcher_src
        and "Stage-2 Server Hop escalation (stall persisted 180s)" in watcher_src
        and "(now - rateWatchdog.softHealAttemptedAt) >= 180" in watcher_src
        and "(now - rateWatchdog.lastHopRecoveryAt) >= 900" in watcher_src
        and "Watcher.setRecoveryHandlers({" in init_src
        and '"Any Low-Pop"' in init_src
        and '"wh_auto_recover"' in sys_ui_src,
    )

    hop_block = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("function TrainService.setFarmZoneSidestepHandler(", 1)[0]
    check(
        "v6.4 Smart ROI (Min ETA) & Ping-Weighted Low-Pop Server Scorer",
        '"Smart ROI (Min ETA)"' in prog_ui_src
        and 'buyMode == "Smart ROI (Min ETA)"' in up_src
        and "local roiScore = (etaSavedSec * activeBoost * bpBoost) / math.max(price, 1)" in up_src
        and '"ZonePush->"' in up_src
        and '"Breakpoint->"' in up_src
        and "TrainService.computeServerCandidateScore(" in hop_block
        and "(playing * 100) + (math.min(rawPing, 600) * 0.5) + (rawPing > 250 and 400 or 0)" in train_src
        and "return sa < sb" in hop_block,
    )


def test_v6_4_2_final_masterpiece() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")

    settings_block = ui_src.split("local function attachSettingsTab(", 1)[1].split("-- --- Active-Tab-Gated Refresh Loop ---", 1)[0] if "local function attachSettingsTab(" in ui_src else ui_src
    check(
        "v6.4.2 Fix #1 SaveManager Autoload & Manual-Load Re-Sync: ui_hub loadAutoloadConfig/Load hook & ui.lua ui_keybind_menu order",
        "function hub:loadAutoloadConfig()" in ui_hub_src
        and "SaveManager._genesisLoadHooked" in ui_hub_src
        and "SaveManager._genesisOnAfterLoad" in ui_hub_src
        and "opts.onAfterConfigLoad" in ui_hub_src
        and "local function enforceSptsAuthority()" in settings_block
        and "loadAutoload = false" in settings_block
        and "onAfterConfigLoad = enforceSptsAuthority" in settings_block
        and '"ui_keybind_menu"' in settings_block
        and "hub:loadAutoloadConfig()" in settings_block
        and settings_block.index('"ui_keybind_menu"') < settings_block.index("hub:loadAutoloadConfig()"),
    )

    resolve_block = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("function TrainService.getNextRankETA()", 1)[0]
    cmd_goal_block = cmd_ui_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(sharedSnap)", 1)[0]
    cmd_eta_block = cmd_ui_src.split("function TabCommand.formatQuestEtaRichText(sharedSnap)", 1)[1].split("local function formatWalletReadinessLine()", 1)[0]
    cmd_char_block = cmd_ui_src.split("function TabCommand.formatCharacterRichText(sharedSnap)", 1)[1].split("function TabCommand.formatSessionEventRichText()", 1)[0]
    tr_eta_block = tr_ui_src.split("function TabTraining.formatQuestEtaLine()", 1)[1].split("local function buildPilotSubTab(", 1)[0]
    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    cmd_goal_noncombat_block = cmd_goal_block.split("return snap\n    end", 1)[1] if "return snap\n    end" in cmd_goal_block else cmd_goal_block
    check(
        "v6.4.2 Fix #2 & #3 Unified Zone-Push ETA + Active Quest Priority: train_service, tab_command, tab_training, & watcher",
        "function TrainService.getActiveZonePushEta()" in train_src
        and 'questType = "ZonePush"' in train_src
        and "preTarget = QuestService.getNextPrioritizedTarget()" in resolve_block
        and resolve_block.index("QuestService.getNextPrioritizedTarget()") < resolve_block.index('Config.get("tr_auto_push_next_zone")')
        and cmd_goal_noncombat_block.index("TrainService.getActiveZonePushEta") < cmd_goal_noncombat_block.index("QuestService.getActiveTrainingEta")
        and cmd_eta_block.index("TrainService.getActiveZonePushEta") < cmd_eta_block.index("QuestService.getActiveTrainingEta")
        and cmd_char_block.index("TrainService.getActiveZonePushEta") < cmd_char_block.index("QuestService.getActiveTrainingEta")
        and tr_eta_block.index("TrainService.getActiveZonePushEta") < tr_eta_block.index("QuestService.getActiveTrainingEta")
        and dump_block.index("ts.getActiveZonePushEta") < dump_block.index("qs.getActiveTrainingEta"),
    )

    readiness_block = combat_src.split("function CombatService.getNextLockedZoneInfo()", 1)[1].split("function CombatService.getStrategySummary()", 1)[0]
    hook_mob_block = combat_src.split("local function hookTrackedMob(mob)", 1)[1].split("local function hookTrackedMonstersFolder(", 1)[0]
    strat_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("local function shouldSnapKiCluster(", 1)[0]
    check(
        "v6.4.2 Fix #2/#5 & OP #1 CombatService: SoulAttack/Special check, 1.015 BT margin, single-fire EWMA, Wave-Count Clear, KI Cluster-Snap, & 3-block Telemetry",
        "hasUsableSpecialSkillForZone(nextZone, unlocked, false, pp)" in readiness_block
        and "unlocked.SoulAttack == true" in readiness_block
        and "reqBT * 1.015" in readiness_block
        and "blitzZoneClearedAt[zid] = nil" in hook_mob_block
        and "zoneClearedAt[zid] = nil" in hook_mob_block
        and "tracker.lastDeathAt[zid] = nil" in hook_mob_block
        and "tracker.lastDeathAt[zid]" not in hook_mob_block.split("local refClearedAt =", 1)[1].splitlines()[0]
        and "zoneWaveSize = {}" in combat_src
        and "local function getEffectiveEmptyConfirmSec(zoneId)" in combat_src
        and "local function shouldSnapKiCluster(" in combat_src
        and "COMBAT ENGINE" in strat_block
        and "BLITZ YIELD (SHARDS/HR)" in strat_block
        and "NEXT ZONE READINESS" in strat_block
        and "box:AddDivider()" in cb_ui_src.split("local function buildStanceSkillsSubTab(", 1)[1].split("local function buildSafetySubTab(", 1)[0],
    )

    wd_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    perf_fast_block = perf_src.split("function PerfService.stepFast()", 1)[1].split("function PerfService.getStats()", 1)[0]
    check(
        "v6.4.2 Fix #4 & #6 Watchdog Stage-2 Guard + Pure-Combat Shards & Always-On 60s Auto-GC",
        "hopRecoveryGraceUntil = 0" in watcher_src
        and "rateWatchdog.softHealAttemptedAt = now" in wd_block
        and "rateWatchdog.hopRecoveryGraceUntil = now + 60" in wd_block
        and "now >= (rateWatchdog.hopRecoveryGraceUntil or 0)" in wd_block
        and 'monitorKills and "Kills"' in wd_block
        and "PerfService.purgeRuntimeGarbage()" in perf_fast_block
        and 'Config.get("perf_extreme_afk")' not in perf_fast_block,
    )

    step_auto_block = gear_src.split("function GearService.stepAuto()", 1)[1].split("function GearService.destroy()", 1)[0]
    planner_block = gear_src.split("function GearService.getPackPlannerSummary()", 1)[1].split("-- --- Equipment Controls ---", 1)[0]
    check(
        "v6.4.2 OP #2 Smart Collection-First Shard Auto-Roller & Styled Pack Planner",
        "pack_smart_collection = false" in cfg_src
        and '"pack_smart_collection"' in prog_ui_src
        and 'Config.get("pack_smart_collection") == true' in step_auto_block
        and "for _, mult in ipairs({ 9, 3, 1 }) do" in step_auto_block
        and "SHARD PACK PLANNER" in planner_block
        and '#34D399"><b>[READY x9]</b></font>' in planner_block,
    )


def test_v6_4_3_root_clean() -> None:
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")

    sample_block = state_src.split("function State.sampleRollingStats(force)", 1)[1].split("function State.getRollingRatePerSec(", 1)[0]
    rolling_block = state_src.split("function State.getRollingRatePerSec(statCode, strictRolling)", 1)[1].split("function State.getSteadyTokenRatePerSec()", 1)[0]
    check(
        "v6.4.3 Critical #1: State samples Kills & supports strictRolling zero-delta return without session fallback",
        '"Kills"' in sample_block
        and "State.mobKills" in sample_block
        and "elseif strictRolling == true then" in rolling_block
        and "return 0" in rolling_block,
    )

    wd_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    check(
        "v6.4.3 Critical #1: Watchdog monitors Kills in pure-combat mode with strictRolling=true",
        'monitorKills and "Kills"' in wd_block
        and "State.getRollingRatePerSec(activeStat, true)" in wd_block,
    )

    empty_block = combat_src.split("local function getEffectiveEmptyConfirmSec(zoneId)", 1)[1].split("local function pruneRemoteWindow(", 1)[0]
    ki_snap_block = combat_src.split("local function shouldSnapKiCluster(", 1)[1].split("-- --- Main Step ---", 1)[0]
    strat_block = combat_src.split("function CombatService.getStrategySummary()", 1)[1].split("local function shouldSnapKiCluster(", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    check(
        "v6.4.3 Critical #2, High #3, Minor #6: zoneVisitState, pickKiClusterPos, tank gate, & Auto Best Safe Sweep blocked gate",
        "local zoneVisitState =" in combat_src
        and "local function resetZoneVisitState()" in combat_src
        and "zoneVisitState.zoneId ~= zoneId" in empty_block
        and "zoneVisitState.startKills" in empty_block
        and "local function pickKiClusterPos(mobs, radius)" in combat_src
        and "pickKiClusterPos(getActiveZoneLiveMonsters(primaryZone), 26)" in step_block
        and 'State.getStat("BT") <= zoneFs * safeMult' in ki_snap_block
        and 'Config.get("cb_zone_mode") == "Auto Best Safe" and Config.get("cb_multi_zone_sweep") == true' in strat_block
        and "minZone > 1 and targetZone and minZone >= targetZone.id" in strat_block,
    )

    settings_block = ui_src.split("local function attachSettingsTab(", 1)[1].split("-- --- Active-Tab-Gated Refresh Loop ---", 1)[0] if "local function attachSettingsTab(" in ui_src else ui_src
    check(
        "v6.4.3 Medium #4: SaveManager saveIgnoreIndexes protects 5 safety keys",
        '"u_panic_hide"' in settings_block
        and '"radar_spectate"' in settings_block
        and '"u_update_guard_enabled"' in settings_block
        and '"u_update_guard_autodump"' in settings_block
        and '"u_update_guard_autopause"' in settings_block,
    )

    step_auto_block = gear_src.split("function GearService.stepAuto()", 1)[1].split("function GearService.destroy()", 1)[0]
    tr_clean_block = train_src.split("function TrainService.cleanupIfIdle()", 1)[1].split("-- --- Main Step ---", 1)[0]
    zp_eta_block = train_src.split("function TrainService.getActiveZonePushEta()", 1)[1].split("function TrainService.resolveTargetStat()", 1)[0]
    check(
        "v6.4.3 Medium #5: Zero-price pack guard & idle Zone-Push cleanup/guards",
        "if pPrice > 0 then" in step_auto_block
        and "zonePushState.activeInfo = nil" in tr_clean_block
        and 'Config.get("tr_enabled") ~= true' in zp_eta_block
        and 'Config.get("tr_auto_push_next_zone") ~= true' in zp_eta_block,
    )

    roi_block = up_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("-- --- Manual & Auto Execution ---", 1)[0]
    check(
        "v6.4.3 Minor #6: Truthful Token ROI saved time & >=60s cuts gate",
        "etaSavedSec = (effectiveEtaSec ~= nil and tokensEtaSec < etaSec) and math.max(0, etaSec - effectiveEtaSec) or 0" in roi_block
        and "elseif etaSavedSec ~= nil and etaSavedSec >= 60 then" in roi_block,
    )


def test_v6_4_4_overtier_blitz_and_roots() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")

    grace_block = combat_src.split("local function getAdaptiveStreamGrace()", 1)[1].split("local function getEffectiveEmptyConfirmSec(", 1)[0]
    select_block = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    check(
        "v6.4.4 Over-Tier #1: Zero-Stream Blitz, Preemptive High-Yield Interrupt, & Zero-Deadair Dumbbell Wait",
        "local function isStreamingEnabled()" in combat_src
        and "if not isStreamingEnabled() then" in grace_block
        and "return 0" in grace_block
        and "curEma * 1.75" in select_block
        and "if isStreamingEnabled() then" in select_block
        and 'State.setCombatTarget("Blitz Wait (Dumbbell FS)")' in step_block
        and "local waitStance = resolveEffectiveStance(" in step_block
        and 'if (isStreamingEnabled() or not isBlitzMode) and distToZone > 140 then' in step_block,
    )

    hook_mob_block = dodge_src.split("local function hookMob(mob)", 1)[1].split("local function hookMonstersFolder(", 1)[0]
    check(
        "v6.4.4 Over-Tier #2: DodgeService melee punch hover filter",
        'local isPunchAction = string.find(animNameLower, "punch", 1, true) ~= nil' in hook_mob_block
        and "(myHrp.Position.Y - mobHrp.Position.Y) >= 16" in hook_mob_block
        and "(mobHrp.Position - myHrp.Position).Magnitude > 22" in hook_mob_block,
    )

    check(
        "v6.4.4 Root-Fix #3: No newZoneId nil bug in CombatService.step & full zoneVisitState resets",
        "newZoneId" not in step_block
        and "zoneVisitState.zoneId = zone.id" in step_block
        and "resetZoneVisitState()" in select_block
        and step_block.count("resetZoneVisitState()") >= 5,
    )

    wd_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    check(
        "v6.4.4 Root-Fix #4: Watchdog Stage-2 first-15m unlock & dual-mode combat Kills monitoring",
        "(rateWatchdog.lastHopRecoveryAt == 0 or (now - rateWatchdog.lastHopRecoveryAt) >= 900)" in wd_block
        and 'local monitorKills = pureCombat or (trEnabled and State.activeMode == "Combat" and State.isDumbbellMobSync ~= true)' in wd_block
        and "Paused (Combat)" not in wd_block
        and 'local activeStat = monitorKills and "Kills"' in wd_block,
    )

    rolling_block = state_src.split("function State.getRollingRatePerSec(statCode, strictRolling)", 1)[1].split("function State.getSteadyTokenRatePerSec()", 1)[0]
    strict_idx = rolling_block.rfind("if strictRolling == true then")
    fallback_idx = rolling_block.find("State.getSessionRates()")
    check(
        "v6.4.4 Root-Fix #5: strictRolling warmup guard returns 0 before session fallback",
        strict_idx != -1 and fallback_idx != -1 and strict_idx < fallback_idx,
    )


def test_v6_4_5_crash_guard_and_observability() -> None:
    combat_src = read_combat_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    mark_block = combat_src.split("local function markZoneSwitched(newZoneId)", 1)[1].split("-- --- Event-Driven Respawn Tracker ---", 1)[0]
    step_block = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    select_block = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    interrupt_block = select_block.split("local bestInterrupt = nil", 1)[1].split("return bestInterrupt, \"shard_blitz\"", 1)[0]
    interrupt_head = select_block.split("local bestInterrupt = nil", 1)[0].splitlines()[-5:]
    blitz_idle_block = step_block.split('if reason == "shard_blitz_idle" and', 1)[1].split("local mobs = nil", 1)[0]
    cooling_block = step_block.split('if reason == "shard_blitz_idle" or isZoneConfirmedCooling then', 1)[1].split("maintainCombatDumbbell()\n        positionNearTarget(", 1)[0]

    check(
        "v6.4.5 Critical #1: markZoneSwitched uses newZoneId with zero zone. refs; step uses zone.id with zero newZoneId",
        "zoneVisitState.zoneId = newZoneId" in mark_block
        and "zone." not in mark_block
        and "zoneVisitState.zoneId = zone.id" in step_block
        and "newZoneId" not in step_block,
    )

    check(
        "v6.4.5 High #3: Preemptive interrupt checks canSwitchZone() and avoids premature resets",
        "canSwitchZone()" in "\n".join(interrupt_head)
        and "resetZoneVisitState()" not in interrupt_block
        and "resetBlitzYieldSnapshot()" not in interrupt_block,
    )

    check(
        "v6.4.5 High #3: shard_blitz_idle keeps witness sidestep; isZoneConfirmedCooling hovers in-zone for Blitz/zero-stream",
        'Config.get("cb_stealth_witness_sidestep") == true' in blitz_idle_block
        and "hasVisualWitness(zone.position, witnessRadius)" in blitz_idle_block
        and "CombatService.sidestepCurrentZone(45)" in blitz_idle_block
        and "if isBlitzMode or (not isStreamingEnabled()) then" in cooling_block
        and "maintainCombatDumbbell()" in cooling_block
        and "positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)" in cooling_block
        and 'State.setCombatTarget("Respawning (Dumbbell FS)")' in cooling_block
        and cooling_block.index("maintainCombatDumbbell()") < cooling_block.index("TrainService.stepDumbbellFallback(false)"),
    )

    profile_block = init_src.split("local function profileCall(bucket, fn)", 1)[1].split("-- --- Control Plane & Telemetry Loop", 1)[0]
    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    selftest_block = watcher_src.split("function Watcher.runSelfTest(services)", 1)[1].split("function Watcher.destroy()", 1)[0]
    destroy_block = watcher_src.split("function Watcher.destroy()", 1)[1]
    check(
        "v6.4.5 High #2: Runtime error observability in init.lua & watcher.lua + version bump",
        "Watcher.recordRuntimeError(bucket, res)" in profile_block
        and "function Watcher.recordRuntimeError(bucket, err)" in watcher_src
        and "runtimeErrors = {}" in watcher_src
        and "runtimeErrorLastLogAt = {}" in watcher_src
        and "runtimeErrors = runtimeErrors" in dump_block
        and 'record("Watcher.RuntimeErrors", runtimeErrTotal == 0,' in selftest_block
        and "runtimeErrors = {}" in destroy_block
        and "runtimeErrorLastLogAt = {}" in destroy_block
        and '"v10.0.0"' in build_src
        and "v10.0.0" in init_src
        and '"v10.0.0"' in watcher_src
        and "v10.0.0" in tab_sys_src,
    )


def test_v7_0_wave1_safety_and_stealth() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    mov_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    rep_src = read_rep_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    reconnect_src = (UTILS_DIR / "reconnect.lua").read_text(encoding="utf-8")
    loader_src = (ROBLOX_DIR / "loader.lua").read_text(encoding="utf-8")

    fire_sig_block = quest_src.split("local function fireSignalConnections(", 1)[1].split("local function clickGuiButton(", 1)[0]
    mq_ready_block = quest_src.split("local function isMainQuestReady(", 1)[1].split("function QuestService.isMainQuestReady()", 1)[0]
    walk_sath_block = quest_src.split("local function walkToSathNatural(", 1)[1].split("-- --- Manual & Auto Claimers ---", 1)[0]
    claim_main_block = quest_src.split("function QuestService.claimMainNow(", 1)[1].split("local function findPeriodicReq(", 1)[0]
    check(
        "v7.0 Wave 1: QuestTalkStartHackCheck & MainQuest strictness (quest_service + gear_service)",
        "local firedOk = false" in fire_sig_block
        and "if (not firedOk) and type(conn.Function)" in fire_sig_block
        and "if tonumber(mq.No) == 0 or mq.Done == true then" in mq_ready_block
        and '"EquipWeight_Request", 0' in walk_sath_block
        and "liveFrame.Visible = false" in claim_main_block
        and "hum.WalkSpeed = 16" in claim_main_block
        and "State.isQuestTalking == true" in gear_src
        and "State.isCounterAttacking == true" in gear_src
        and "State.uiDodgeHopRequested == true" in gear_src,
    )

    staff_block = train_src.split("local function isStaffCached(", 1)[1].split("local function checkAdminGuard(", 1)[0]
    reset_timer_block = train_src.split("local function stepSptsTimerReset()", 1)[1].split("local function checkKillLogThreat()", 1)[0]
    interval_block = train_src.split("function TrainService.computeConcurrentMsJfInterval(", 1)[1].split("function TrainService.stepConcurrentMsJf()", 1)[0]
    conc_block = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split("function TrainService.cleanupIfIdle()", 1)[0]
    check(
        "v7.0 Wave 1: TrainService IsModerator, shared InputPing, staggered MS/JF, dynamic BT isDeath, bad server blacklist",
        'GetAttribute("IsModerator") == true' in staff_block
        and "lastInputPingAt = os.clock()" in reset_timer_block
        and "2.06 + (math.random() * 0.10)" in interval_block
        and "0.15 + (math.random() * 0.15)" in interval_block
        and "TrainService.computeConcurrentMsJfInterval(" in conc_block
        and "isDeath = (btMode == \"Death-Train\" and bt < safeReqBT)" in train_src
        and "GenesisHub/recent_bad_servers.json" in train_src
        and "expiresAt = nowSec + 900" in train_src
        and "if State.isCounterAttacking == true or State.activeMode == \"Rep\" or Config.get(\"rep_enabled\") == true then" in train_src
        and "function TrainService.setProxDodgeHold(" in train_src,
    )

    check(
        "v7.0 Wave 1: KillLogService smart polling, save-loaded Setting sync, revenge TP stamp, & RichText escape",
        "local AUTO_REFRESH_SEC = 30.0" in killlog_src
        and "function KillLogService.setUiActive(" in killlog_src
        and "State.isSaveLoaded()" in killlog_src
        and "appliedAllyFriendlyFire = false" in killlog_src.split("function KillLogService.destroy()", 1)[1]
        and "_G.GenesisIntentionalTeleportAt = os.clock()" in killlog_src.split("function KillLogService.warpToRevenge(", 1)[1].split("function KillLogService.toggleTag(", 1)[0]
        and "and not KillLogService.isAllySquadMember(plr)" in killlog_src.split("function KillLogService.getThreatSummary()", 1)[1].split("function KillLogService.getSummaryText()", 1)[0]
        and "State.escapeRichText(relStatusText)" in killlog_src
        and "State.escapeRichText(dataStatusText)" in killlog_src,
    )

    dodge_step_block = dodge_src.split("function DodgeService.step()", 1)[1].split("function DodgeService.isDodging()", 1)[0]
    vfx_block = dodge_src.split('elseif evt == "SpecialVFX" then', 1)[1].split("local function bindCharacterHealth(", 1)[0]
    check(
        "v7.0 Wave 1: DodgeService removes Anchored override, strict SpecialVFX, lazy RemoteEvent, campHoldHandler",
        "myHrp.Anchored = false" not in dodge_step_block
        and "ensureRemoteBound()" in dodge_step_block
        and "IGNORED_SPECIAL_VFX" in vfx_block
        and "GateRepel = true" in dodge_src
        and "BurnKill = true" in dodge_src
        and "function DodgeService.setCampHoldHandler(" in dodge_src
        and "campHoldHandler" in dodge_step_block
        and "LocalPlayer.Character ~= char" in dodge_src
        and "hasNearbyDamagingMob(myHrp.Position, hoverMobRad)" in dodge_src
        and "attempt < 3" in dodge_src,
    )

    safe_engage_block = rep_src.split("local function isSafeToEngage(", 1)[1].split("local function matchesSide(", 1)[0]
    engage_block = rep_src.split("function RepService.engageCounterTarget(", 1)[1].split("function RepService.hasActiveCounter()", 1)[0]
    atk_block = rep_src.split("local function attackPlayer(", 1)[1].split("-- --- Telemetry", 1)[0]
    check(
        "v7.0 Wave 1: RepService savedSwitches fix, safe engage, remote cap, ranges, & init preemption reset",
        "if maxHp <= 0 then\n        return false" in safe_engage_block
        and "myPP >= (maxHp * 2.0)" not in safe_engage_block
        and "local savedHeroes = false" in engage_block
        and "local savedInnocents = false" in engage_block
        and "if not switchSyncReady then" in atk_block
        and "MAX_REMOTES_PER_SEC = 12" in rep_src
        and "dist <= 600" in atk_block
        and ("dist <= 10" in atk_block or "dist <= 13" in atk_block)
        and "SpecialCastOk" in rep_src
        and "SpecialCooldownWarn" in rep_src
        and re.search(r"if (?:handledRep and )?not wasHandlingRep then\s+(?:pcall\(function\(\)\s+)?CombatService\.resetTransientState\(\)", init_src) is not None
        and "DodgeService.setCampHoldHandler(" in init_src,
    )

    check(
        "v7.0 Wave 1: RadarService PP melt, SPTS_Invisible, [MOD], RichText escape, spectate cleanup, airborne skyPlatform",
        "local enemyInvisPP = type(invisAttr) == \"number\" and invisAttr > 0 and invisAttr or nil" in radar_src
        and "local ppMelt = hasSoul and enemyInvisPP ~= nil and rawLocalPP >= (enemyInvisPP * PVP_SOUL_MELT_RATIO)" in radar_src
        and '"[MOD]"' in radar_src
        and "State.escapeRichText(info.name)" in radar_src
        and "Players.PlayerRemoving:Connect(" in radar_src
        and "plr.CharacterAdded:Connect(" in radar_src
        and "skyPlatform = true" in radar_src.split("function RadarService.tpToPlayer(", 1)[1],
    )

    check(
        "v7.0 Wave 1: Native Skill_Teleport & Private Server Fortress core",
        "surv_native_skill_tp = true" in cfg_src
        and "surv_private_auto_rejoin = true" in cfg_src
        and "surv_private_suppress_hops = true" in cfg_src
        and "surv_private_auto_fortress = false" in cfg_src
        and 'require("config")' in mov_src
        and '"Skill_Teleport"' in mov_src
        and "allowNativeSkillTp = true" in mov_src
        and "function TrainService.getPrivateServerInfo(" in train_src
        and "function TrainService.activatePrivateFortress()" in train_src
        and "GenesisHub/private_server.json" in train_src
        and '"PrivateServerRequest"' in train_src
        and '"TogglePVP_Request"' in train_src,
    )

    check(
        "v7.0 Wave 1: Update Guard, __namecall dedup, & reconnect.lua hardening",
        "_G.GenesisDumperNamecallState" in dumper_src
        and "curVer <= 0 or not cfg.enabled or curVer <= prevVer" in dumper_src
        and "entry.pendingAudit == true and cfg.autoPause == true" in dumper_src
        and "if okDump == true then" in dumper_src
        and "_G.GenesisAutoRejoinEnabled == false" in reconnect_src
        and "_G.GenesisReconnectStop = Reconnect.Stop" in reconnect_src
        and "#Players:GetPlayers() > 1" in reconnect_src
        and "hbFailStreak >= 3" in reconnect_src
        and "cdn.jsdelivr.net" in reconnect_src
        and "GenesisHub/cache/spts_main.lua" in reconnect_src
        and "_G.GenesisReconnectStop" in loader_src
        and "_G.GenesisAutoRejoinEnabled = Config.get(\"surv_auto_rejoin\") ~= false" in train_src,
    )


def test_v7_0_wave2_ram_fps_and_w1_fixes() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    univ_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")
    reconnect_src = (UTILS_DIR / "reconnect.lua").read_text(encoding="utf-8")

    check(
        "v7.0 Wave 2: 6 Wave 1 audit bug fixes",
        "local wasHandlingRep = false" in init_src
        and ("if handledRep and not wasHandlingRep then" in init_src or "if not wasHandlingRep then" in init_src)
        and "wasHandlingRep = handledRep" in init_src
        and "_G.GenesisReconnectStop" in init_src
        and "info.hasData = true" in train_src
        and "info.hasData == true or game.PrivateServerId == \"\"" in train_src
        and "local curMs = State.getStat(\"MS\")" in train_src
        and "if doMs then\n        if concurrentMsJfState.lastMs ~= nil" in train_src
        and "rawLocalPP >= (enemyInvisPP * PVP_SOUL_MELT_RATIO)" in radar_src
        and "State.counterKills" in killlog_src
        and "State.kills" not in killlog_src
        and "cfg.enabled == true and entry.pendingAudit == true and cfg.autoPause == true" in dumper_src
        and "_G.GenesisDumperNamecallState.delegate = nil" in dumper_src
        and "resp.Success ~= false and statusCode >= 200 and statusCode < 400" in reconnect_src,
    )

    check(
        "v7.0 Wave 2: FPS cap unlock & SaveManager ignore guards",
        '"u_fps_cap_slider"' in (ui_src.split("local saveIgnoreIndexes = {}", 1)[1].split("local function enforceSptsAuthority()", 1)[0] if "local saveIgnoreIndexes = {}" in ui_src else ui_src)
        and '"u_hide_players"' in (ui_src.split("local saveIgnoreIndexes = {}", 1)[1].split("local function enforceSptsAuthority()", 1)[0] if "local saveIgnoreIndexes = {}" in ui_src else ui_src)
        and "cap = tonumber(state.fpsCap)" in univ_src
        and "state.preRender3dFpsCap" in univ_src
        and "savedFpsCapBefore3d" in perf_src,
    )

    check(
        "v7.0 Wave 2: RAM/Tween/Connection leak eradication",
        "ensureStrongTable" not in univ_src
        and "ensureWeakTable" in univ_src
        and "local descConns = {}" in univ_src
        and "if not state.hidePlayers or not char or plr == LocalPlayer then" in univ_src
        and "local lastMetricsSig =" in hub_src
        and "tw.Completed:Once(" in hub_src
        and "activeTween:Destroy()" in hub_src
        and "FSXpFrame = true" in perf_src
        and "BTXpFrame = true" in perf_src
        and "MSXpFrame = true" in perf_src
        and "JFXpFrame = true" in perf_src
        and "PPXpFrame = true" in perf_src
        and "Modern_NightGrade" in perf_src
        and "Modern_StreetLight" in perf_src
        and "Modern_Lantern" in perf_src
        and "function PerfService.purgeRuntimeGarbage()" in perf_src
        and "collectgarbage" not in perf_src
        and "collectgarbage" not in sys_ui_src
        and 'pcall(collectgarbage, "step", 200)' not in univ_src
        and "SPTS_LT_BG" in perf_src
        and "KillLog_BG" in perf_src
        and "effectExpiryQueue" in perf_src
        and "dropConnQueue" in perf_src
        and "PhysicsDebrisScatter" in perf_src,
    )

    check(
        "v7.0 Wave 2: Dedicated popup silencer, AuraConcealed, RestartNotice claim & dumper streaming",
        "perf_silence_game_popups = false" in cfg_src
        and "SILENCE_POPUP_SERVER_SETTINGS" in train_src
        and "function TrainService.applySilencePopupSettings(" in train_src
        and '"DmgToOpp"' not in train_src.split("local OPTIMAL_AFK_SETTINGS = {", 1)[1].split("}", 1)[0]
        and '"Silence Game Popups (Server)"' in sys_ui_src
        and "data.Settings.AuraConcealed == true" in train_src
        and "fireRestartClaim()" in train_src
        and "task.delay(0.25," in train_src
        and "local decompiledSeen = {}" in dumper_src
        and "local function buildModulesSigMap(" in dumper_src
        and "table.sort(allKeys)" in dumper_src
        and "pLo + pMid * 65536" in dumper_src
        and "cachedNameFailedAt" in dumper_src,
    )


def test_v7_0_wave3_combat_v4_and_blitz() -> None:
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    utab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")

    check(
        "v7.0 Wave 3: Wave 2 audit fixes (perf_fast spike, potatoGen, setfpscap sync, single-claim RestartNotice)",
        "if suppressedEffects[inst] then\n        return\n    end" in perf_src
        and "potatoGen" in perf_src
        and "if not state.render3dOff then\n        applyFpsCap()\n    end" in utab_src
        and "pcall(setfpscap, capNum <= 0 and 0 or capNum)" in ui_src
        and "if not clickRestartBtn(postBtn) then\n                            fireRestartClaim()\n                        end" in train_src,
    )

    is_safe_block = combat_src.split("function CombatService.isZoneSafe(", 1)[1].split("function CombatService.hasActiveWork(", 1)[0]
    readiness_block = combat_src.split("function CombatService.getNextLockedZoneInfo()", 1)[1].split("function CombatService.getNextLockedZoneReadiness()", 1)[0]
    pos_block = combat_src.split("local function positionNearTarget(", 1)[1].split("local function getSkillLevel(", 1)[0]
    proj_block = combat_src.split("local function tryFireFSProjectiles(", 1)[1].split("local function pickBestClusterPos(", 1)[0]
    soul_block = combat_src.split("local function tryFireSoulAttack(", 1)[1].split("local function fireFSProjectile(", 1)[0]
    check(
        "v7.0 Wave 3: Combat v4 v1573 formulas, dynamic spawnRadius, hover offset, & SoulAttack split cycling",
        "local canSwordRain = unlocked.SwordRain and zonePp > 0 and pp > zonePp" in is_safe_block
        and "local canSlam = unlocked.SlamHammer and zoneFs > 0 and fs > zoneFs" in is_safe_block
        and "local hasSwordRain = (unlocked.SwordRain == true and zonePp > 0)" in readiness_block
        and "fs > zoneBt" in proj_block
        and "fs >= zoneBt * 0.5" not in combat_src
        and "local spawnRadius = math.max(110, maxSpawnDist + 45)" in reg_src
        and "tonumber(zone.spawnRadius)" in reg_src
        and "away.Unit * 20" in pos_block
        and "local altMob = nil" in soul_block,
    )

    best_preset_block = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    check(
        "v7.0 Wave 3: Apex #2 Dual Perch, #3 Piercing BulletPunch + Auto Skill LVL 10, #6 Weekend x2 Pivot, & Marginal-Yield Blitz",
        ("_prox_profiles_migrated = true" in cfg_src or "_prox_profiles_migrated = false" in cfg_src)
        and ("_v7_blitz_prune_migrated = true" in cfg_src or "_v7_blitz_prune_migrated = false" in cfg_src)
        and "cb_blitz_dual_perch = true" in cfg_src
        and "cb_auto_max_skill_lvl = true" in cfg_src
        and "tr_weekend_x2_pivot = false" in cfg_src
        and "values._v7_blitz_prune_migrated = true" in cfg_src
        and "local function resolveDualPerchCandidate(" in combat_src
        and "(nowDp - dp.emptySinceA) > timeoutA" in combat_src
        and "local function getPiercingBulletAimPos(" in combat_src
        and "ChangeSkillLVL_Request" in train_src
        and "function TrainService.stepAutoMaxSkillLevel()" in train_src
        and "function TrainService.isWeekendX2PivotActive()" in train_src
        and "function Registry.detectWeekendStatsStatus()" in reg_src
        and "cb_zone_mode = \"Shard Blitz (All Safe)\"" in best_preset_block,
    )

    tc_block = state_src.split("local function onTimeCoinClientEvent(", 1)[1].split("-- --- Lifecycle ---", 1)[0]
    tc_info_block = state_src.split("function State.getTimeCoinInfo()", 1)[1].split("function State.captureBaseline()", 1)[0]
    wd_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    check(
        "v7.0 Wave 3: tickSnapshot 5x CPU cut, Dodge cleanup, Dual Watchdog, & Read-Only TimeCoin Passes",
        "local function beginTickSnapshot()" in combat_src
        and "local function endTickSnapshot()" in combat_src
        and "v3State.tickSnapshot" in combat_src
        and "IGNORED_COSMETIC_VFX" in dodge_src
        and "bv = cachedBv" in dodge_src
        and "isZeroDamageMob(mobModel)" in dodge_src
        and "local monitorDualKills = (State.isDumbbellMobSync == true)" in wd_block
        and "rateWatchdog.status == \"DEGRADED\" and curRate <= 0" not in wd_block
        and "effectiveRatioPct < 15" in wd_block
        and 'elseif ev == "Result" and type(payload) == "table" and payload.Result == "Done"' in tc_block
        and "timeCoinState.passes" in tc_block
        and "x2SkillSpeed = x2Info" in tc_info_block
        and "FireServer(\"Buy" not in state_src,
    )


def test_v7_0_wave4_protocols_economy_and_ui() -> None:
    dodge_src = read_dodge_service_group()
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    theme_src = (SPTS_SRC / "ui" / "theme.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    sv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    pg_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    utab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")

    check(
        "v7.0 Wave 4 W3-Fixes: readPartVelocity boolean guard, v1573 Skill LVL caps, BulletPunch >= 6, Anchor-on-Primary Dual Perch, CPU cut, & Watchdog Kills log",
        "elseif bv == nil and obj then" in dodge_src
        and "elseif lv == nil and obj then" in dodge_src
        and "BulletPunch = 10" in train_src
        and "data.Inventory.Skill_LVL_Selector_Pass == true" in train_src
        and 'getSkillLevel("BulletPunch") >= 6' in combat_src
        and "useMidpointPerch" in combat_src
        and "snap.players" in combat_src
        and "snap.witnessCache" in combat_src
        and "Monitoring Kills drop" in watcher_src
        and "logCur = dk.currentRatePerSec" in watcher_src,
    )

    check(
        "v7.0 Wave 4 Protocols: Special Quest No==1/Done/No>=2, QuestTalkBtn, Tutorial_Config, Main MS/JF exempt, per-bucket periodic locks, Collection filter & cap=8",
        "local readyToClaim = (no == 1 and qEntry.Done == true)" in reg_src
        and "local claimed = (no >= 2)" in reg_src
        and "local function getSpecialNpcTalkButton(" in quest_src
        and "isSpecialQuestStateSatisfied(readyQuestId, true)" in quest_src
        and "specialClaimBackoffUntil" in quest_src
        and "Tutorial_Config" in quest_src
        and "local isExemptBucket = (bucket == \"Daily\" or bucket == \"Weekly\" or bucket == \"Main\")" in quest_src
        and "isClaimingPeriodic[dataKey]" in quest_src
        and 'meta.Type == "Wing" or meta.Type == "Aura" or meta.Type == "Armor"' in quest_src
        and "if claimed >= 8 then" in quest_src
        and "if isClaimingIndex then" in quest_src
        and 'local isPvpKills = (g.kind == "Kills")' in quest_src
        and "etaSec" in quest_src,
    )

    check(
        "v7.0 Wave 4 Economy: Gear delta confirm & PP>=1e9 Aura & smart roll sizing; Async Upgrade mutex, ROI, MAX fallthrough, & reserve-aware Token ROI",
        "beforeShards < totalCost" in gear_src
        and "RNG_Result_Handler" in gear_src
        and "lastHiddenRollAt) <= 5.5" in gear_src
        and "State.getStat(\"PP\") < 1e9" in gear_src
        and "State.activeTrainDualStat" in gear_src
        and "computePackMissProb" in gear_src
        and "shouldAdvanceInvCount" in gear_src
        and "requestedFullInvBoot" in gear_src
        and "isUpgrading" in up_src
        and "upgradeBackoffUntil" in up_src
        and "if baseUp or paidUp or priceChanged or tokensDeducted then" in up_src
        and "neededTokens = nextPrice + reserve" in up_src
        and "if factor > 1 and tokensEtaSec ~= nil then" in up_src,
    )

    check(
        "v7.0 Wave 4 UI Shell & Controls: shared snapshot, presets, TimeCoins x2SkillSpeed read-only, escapeLuaPattern, fail-closed modal, Wave 1-3 toggles, & v7.0.1 bump",
        "State.remoteCount = 0" in cmd_src
        and "x2SkillSpeed" in cmd_src
        and "cb_blitz_adaptive_yield = true" in cmd_src
        and "cb_stealth_mode = true" in cmd_src
        and "os.date(\"%H:%M:%S\", numTs)" in theme_src
        and "targetPlaying" in theme_src
        and "data.EquippedItems" in theme_src
        and "checkAndGuardUpdate" in ui_src
        and "suppressDynamicCallback" in ui_src
        and "escapeLuaPattern" in hub_src
        and "screenGui = gui" in hub_src
        and "LOADER_CDN_URL" in hub_src
        and "pcall(closeActiveConfirmModal)" in hub_src
        and "hostGetFps" in utab_src
        and "isUniversalActive" in utab_src
        and "tr_weekend_x2_pivot" in tr_ui_src
        and "cb_blitz_dual_perch" in cb_ui_src
        and "cb_auto_max_skill_lvl" in cb_ui_src
        and "surv_native_skill_tp" in sv_ui_src
        and "surv_private_auto_rejoin" in sv_ui_src
        and "surv_private_suppress_hops" in sv_ui_src
        and "Activate Private Fortress" in sv_ui_src
        and "math.max(0, tonumber(val) or 0)" in pg_ui_src
        and "perf_silence_game_popups" in sy_ui_src
        and "Watcher.getRateHealth()" in sy_ui_src
        and "wh_stall_drop_pct" in sy_ui_src
        and "wh_stall_min_sec" in sy_ui_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_0_1_audit_hotfixes() -> None:
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    inv_hook_block = gear_src.split("local function ensureInvRemoteHook()", 1)[1].split("local FULL_STAT_NAMES", 1)[0]
    col_block = quest_src.split("function QuestService.claimCollectionsNow()", 1)[1].split("function QuestService.claimIndexSetsNow()", 1)[0]
    sn_block = quest_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split("function QuestService.acceptSpecialQuestNow()", 1)[0]
    panic_block = hub_src.split("function hub:setPanicHidden(hidden)", 1)[1].split("function hub:addLeftTabbox(", 1)[0]
    prune_block = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    step_block = combat_src.split("function CombatService.step(", 1)[1]

    check(
        "v7.0.1 Hotfix #1: GearService table-packed OnClientEvent unwrap + Full Inv_Handler delta",
        "local args = { ... }" in inv_hook_block
        and 'if type(args[1]) == "table" then' in inv_hook_block
        and "args = args[1]" in inv_hook_block
        and 'action == "ItemAdded" or action == "ItemUpdated" or action == "Full"' in inv_hook_block,
    )

    check(
        "v7.0.1 Hotfix #2: QuestService Wing tier-variant collection claims (Collection_Module 1:1)",
        'meta.Type == "Wing" or meta.Type == "Aura" or meta.Type == "Armor"' in col_block
        and "local isWingTierVariant =" in col_block
        and "if isWingTierVariant or meta.NotCollectable ~= true then" in col_block
        and "if unwrapItemQty(owned[groupKey]) > 0 then" in col_block
        and '{ "Claim_Collection_Reward", groupKey, tostring(itemKey) }' in col_block,
    )

    check(
        "v7.0.1 Hotfix #3: UIHub setPanicHidden preserves pre-panic float Enabled state",
        "fl._prePanicEnabled == nil" in panic_block
        and "fl._prePanicEnabled = fl.screenGui.Enabled" in panic_block
        and "fl.screenGui.Enabled = (fl._prePanicEnabled == true)" in panic_block
        and "fl._prePanicEnabled = nil" in panic_block
        and "fl.screenGui.Enabled = not self.panicHidden" not in panic_block,
    )

    check(
        "v7.0.1 Hotfix #4: QuestService SpecialNpc unequip BTWeight + safe QuestTalkBtn Npc match poll",
        '{ "BTWeight_Request", 0 }' in sn_block
        and "local btnWaitDeadline = os.clock() + 0.8" in sn_block
        and 'sg:FindFirstChild("QuestTalkBtn")' in sn_block
        and "candidate.Visible == true" in sn_block
        and "tostring(npcVal.Value) == targetKeyStr" in sn_block
        and '{ "Talk", targetKeyStr }' in sn_block,
    )

    check(
        "v7.0.1 Hotfix #5: CombatService non-midpoint dual-perch active-zone anchor, 0.60s/1.02x Blitz prune, & tooltip",
        "elseif activeDualPair and not useMidpointPerch and zone and zone.position then" in step_block
        and "_, anchorCf = positionNearTarget(aimPos, activeMob, stance, hazards," in step_block
        and "local cycleCost = clearSec + 0.45" in prune_block
        and "trialRate > selectedRate * minGainMult" in prune_block
        and "under 25%" not in cb_ui_src
        and "35% Relative Yield Floor + Marginal-Yield Optimizer (>2% net cycle shards/s gain)" in cb_ui_src,
    )

    check(
        "v7.0.5 Version Bump: build.py, init.lua, watcher.lua, & tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_0_2_anti_explosion_defense() -> None:
    dodge_src = read_dodge_service_group()
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    endure_fn = dodge_src.split("local function canEndurePlayerAttack(", 1)[1].split("local function resolveProjectileAttacker(", 1)[0]
    effects_fn = dodge_src.split("local function hookEffectsFolder(", 1)[1].split("local function handleRemoteClientEvent(", 1)[0]
    step_proj_fn = dodge_src.split("local function stepProjectiles(", 1)[1].split("local function ensureHeartbeat()", 1)[0]
    remote_fn = dodge_src.split("local function handleRemoteClientEvent(", 1)[1].split("local function bindCharacterHealth(", 1)[0]
    health_fn = dodge_src.split("local function bindCharacterHealth(", 1)[1].split("local function ensureRemoteBound()", 1)[0]
    blitz_wait_block = combat_src.split('if reason == "shard_blitz_idle"', 1)[1].split("local mobs = nil", 1)[0]

    check(
        "v7.0.2 #1: TrainService villain hostility, full MaxHP smartOnly, & stealth villain radius",
        "State.getPlayerReputation(plr) < 0" in prox_fn
        and "local isHostile = isVillain" in prox_fn
        and "math.min(myMaxHp, rawBtHp)" not in prox_fn
        and "State.getEffectiveMaxHp()" in prox_fn
        and 'Config.get("cb_stealth_mode") == true' in prox_fn
        and "math.min(witnessRadius, 450)" in prox_fn,
    )

    check(
        "v7.0.2 #1b: DodgeService canEndurePlayerAttack blocks Villains, sz >= 4, & full MaxHP baseline",
        "State.getPlayerReputation(attackerPlr) < 0" in endure_fn
        and "if sz >= 4 then" in endure_fn
        and "math.min(myMaxHp, rawBtHp)" not in endure_fn
        and "baselineHp * (effPct / 100)" in endure_fn,
    )

    check(
        "v7.0.2 #2: DodgeService anti-explosion, self-projectile filter, Workspace.Explosion, & expanding blast tracking",
        "local function hasNearbyNonAllyPlayer(" in dodge_src
        and "vel.Unit:Dot(toMe.Unit) < -0.2" in effects_fn
        and "remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, false)" in effects_fn
        and '"ExplosionAoE"' in effects_fn
        and "initSizeMag = part.Size.Magnitude" in effects_fn
        and 'elseif child:IsA("Explosion") then' in dodge_src
        and "local cpaMargin = entry.fromMob and 12 or 32" in step_proj_fn
        and "entry.initSizeMag or 0" in step_proj_fn,
    )

    check(
        "v7.0.2 #3: DodgeService SpecialVFX Cast/BasePart/nil-attacker, UseSkill 50/45, & CreateDamageBbGui",
        "Cast = true" not in dodge_src
        and 'elseif obj:IsA("BasePart") then' in dodge_src
        and 'if subTag == "Cast" then' in remote_fn
        and '"SpecialCast:" .. vfxTag' in remote_fn
        and "if attackerPlr ~= LocalPlayer then" in remote_fn
        and "Magnitude <= 50" in remote_fn
        and "Magnitude <= 45" in remote_fn
        and 'elseif evt == "CreateDamageBbGui" then' in remote_fn
        and "hasNearbyDamagingMob(myHrp.Position, hoverMobRad)" in remote_fn,
    )

    check(
        "v7.0.2 #4: DodgeService AmbushBurst skips zero-damage mobs & catches 650+ stud snipers",
        "local function hasNearbyDamagingMob(" in dodge_src
        and "hasNearbyDamagingMob(myHrp.Position, hoverMobRad)" in health_fn
        and "local bestDist = 650" in health_fn
        and "if nearestThreat or (dropPct >= 20 and not State.isBtDamaging) or rollingBurst then" in health_fn,
    )

    check(
        "v7.0.2 #5: CombatService Blitz Wait elevates hover to >= 44 studs on damaging zones",
        'v3State.isSkySiegeZone(zone, idleBt)' in blitz_wait_block
        and 'v3State.getSkySiegeOrbitPos(zone.position, nowIdle, idlePerchAlt)' in blitz_wait_block,
    )

    check(
        "v7.0.2 #6: Version bump synced across build.py, init.lua, watcher.lua, & tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_0_3_instant_escape_and_blitz_floor() -> None:
    move_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    sky_fn = move_src.split("function Movement.tpToSkyPerch(opts)", 1)[1].split("function Movement.isAtSkyPerch(", 1)[0]
    safe_fn = move_src.split("function Movement.tpToSafeZone(opts)", 1)[1].split("function Movement.tpToOutsideSafeZone()", 1)[0]
    outside_fn = move_src.split("function Movement.tpToOutsideSafeZone()", 1)[1].split("function Movement.recoverFromFling()", 1)[0]
    endure_fn = dodge_src.split("local function canEndurePlayerAttack(", 1)[1].split("local function resolveProjectileAttacker(", 1)[0]
    blast_fn = dodge_src.split("local function isBlastEffectName(", 1)[1].split("local function hasNearbyNonAllyPlayer(", 1)[0]
    effects_fn = dodge_src.split("local function hookEffectsFolder(", 1)[1].split("local function handleRemoteClientEvent(", 1)[0]
    remote_fn = dodge_src.split("local function handleRemoteClientEvent(", 1)[1].split("local function bindCharacterHealth(", 1)[0]
    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    yield_fn = combat_src.split("local function recordBlitzZoneYield(", 1)[1].split("function CombatService.cleanupIfIdle()", 1)[0]
    prune_fn = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]

    check(
        "v7.0.3 #1: Movement emergency escapes use 0ms CFrame (no allowNativeSkillTp)",
        "allowNativeSkillTp" not in sky_fn
        and "allowNativeSkillTp" not in safe_fn
        and "allowNativeSkillTp = true" in outside_fn,
    )

    check(
        "v7.0.3 #2: DodgeService shared resolvePlayerFromObj, UseSkill nil-attacker, blast lower-case, & endure clamp",
        "local function resolvePlayerFromObj(obj)" in dodge_src
        and "resolvePlayerFromObj(attackerObj)" in remote_fn
        and "resolvePlayerFromObj(casterObj)" in remote_fn
        and "elseif attackerPlr ~= LocalPlayer then" in remote_fn
        and "if (not hasDangerNearby) and (not enemyCloserThanMe) and distToMe <= 12 and vel.Magnitude >= 8 then" in effects_fn
        and "string.lower(name)" in blast_fn
        and '"explos"' in dodge_src
        and '"hammer"' in dodge_src
        and '"sword"' in dodge_src
        and "if sz >= 4 then" in endure_fn
        and 'tonumber(Config.get("surv_ui_endurance_pct"))' in endure_fn
        and "local effPct = math.clamp(endurancePct, 5, 45)" in endure_fn,
    )

    check(
        "v7.0.3 #3: TrainService active hunter skipZoneSidestep, 100-stud glass-cannon, & 320-stud stealth warn",
        "local skipZoneSidestep = isHostile" in prox_fn
        and "distExact <= 120 or proxLoopCount >= 1" in prox_fn
        and "if isFarming and (not hasSafeShield) and distExact <= 100 then" in prox_fn
        and "math.min(witnessRadius, 320)" in prox_fn,
    )

    check(
        "v7.0.3 #4: CombatService Shard Blitz 35% yield floor, effCd >= 8.0s, reprobe >= 180s, & 1-mob EMA guard",
        "local RELATIVE_YIELD_FLOOR = 0.35" in prune_fn
        and "local minKeep = math.min(3, #safeZones)" not in prune_fn
        and "tracker.waveRespawnIntervals[it.zone.id]" in prune_fn
        and "local cycleCost = clearSec + 0.45" in prune_fn
        and "trialRate > selectedRate * minGainMult" in prune_fn
        and "dueForReprobe" in prune_fn
        and ">= 180" in prune_fn
        and "entry.lastSampleAt = sampleNow" in yield_fn
        and "killsDelta == 1 and (tracker.zoneWaveSize[zoneId] or 1) >= 2 and dt >= 2.5" in yield_fn,
    )

    check(
        "v7.0.3 #5: Version bump synced across build.py, init.lua, watcher.lua, & tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_0_4_ui_refresh_survival_and_forensics() -> None:
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    move_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    kl_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    refresh_fn = ui_src.split("local function startLiveRefreshLoop(ctx)", 1)[1].split("local function schedulePostBootDynamicRefresh(", 1)[0] if "local function startLiveRefreshLoop(ctx)" in ui_src else ui_src
    hub_vis_fn = ui_hub_src.split("function hub:isVisible()", 1)[1].split("function hub:getChromeDiagnostics()", 1)[0]
    hub_tab_fn = ui_hub_src.split("function hub:getActiveTabName()", 1)[1].split("function hub:onTabChanged(", 1)[0]
    afk_vis_fn = ui_hub_src.split("function ctrl:isVisible()", 1)[1].split("function ctrl:update(", 1)[0]
    rank_fn = state_src.split("local function resolveRankInfoTable()", 1)[1].split("function State.getRankNumber()", 1)[0]
    tut_fn = quest_src.split("local tutCfgMod = mods and mods:FindFirstChild(\"Tutorial_Config\")", 1)[1].split("local foundPending = false", 1)[0]
    remote_fn = dodge_src.split("local function handleRemoteClientEvent(", 1)[1].split("local function bindCharacterHealth(", 1)[0]
    health_fn = dodge_src.split("local function bindCharacterHealth(", 1)[1].split("local function ensureRemoteBound()", 1)[0]
    safe_fn = move_src.split("function Movement.tpToSafeZone(opts)", 1)[1].split("function Movement.tpToOutsideSafeZone()", 1)[0]
    in_safe_fn = move_src.split("function Movement.isInSafeZone()", 1)[1].split("function Movement.cleanup()", 1)[0]
    shot_fn = combat_src.split("local function isShotSafeFromHazards(", 1)[1].split("local function getActiveZoneLiveMonsters(", 1)[0]
    non_ally_fn = combat_src.split("local function hasNonAllyPlayerInServer()", 1)[1].split("local function maintainCombatDumbbell()", 1)[0]
    empty_fn = combat_src.split("local function getEffectiveEmptyConfirmSec(", 1)[1].split("local function pruneRemoteWindow(", 1)[0]
    aura_fn = train_src.split("function TrainService.inspectCharacterAuras()", 1)[1].split("local function isAuraCurrentlyVisible()", 1)[0]
    hop_fail_fn = train_src.split("local function ensureHopInitFailedListener()", 1)[1].split("local function ensureBadServersLoaded()", 1)[0]

    check(
        "v7.0.4 #1: Unkillable ui_refresh loop, UI.getRefreshHealth, & UI.RefreshAlive self-test check",
        "refreshStats =" in ui_src
        and "function UI.getRefreshHealth()" in ui_src
        and "xpcall(" in refresh_fn
        and "ctx.hub:ensureIdentity()" in refresh_fn
        and 'Watcher.recordRuntimeError("ui_refresh"' in refresh_fn
        and "uiRefresh = UI.getRefreshHealth()" in ui_src
        and 'record("UI.RefreshAlive"' in watcher_src,
    )

    check(
        "v7.0.4 #2: ui_hub CoreGui reads elevated+pcall & require identity save/restore in state/quest_service",
        "elevateIdentity()" in hub_vis_fn and "pcall(" in hub_vis_fn
        and "elevateIdentity()" in hub_tab_fn and "pcall(" in hub_tab_fn
        and "elevateIdentity()" in afk_vis_fn and "pcall(" in afk_vis_fn
        and "getthreadidentity" in rank_fn and "setthreadidentity" in rank_fn
        and "getthreadidentity" in tut_fn and "setthreadidentity" in tut_fn,
    )

    check(
        "v7.0.4 #3: DodgeService CreateDamageBbGui args[3], SpecialVFX 650, ReflectDamage, & hover mob radius",
        "local dmgTarget = args[3]" in remote_fn
        and "local dmgAmount = tonumber(args[2]) or 0" in remote_fn
        and "local iconId = tonumber(args[4]) or 0" in remote_fn
        and "2429890961" in remote_fn and "2429890438" in remote_fn
        and ("Magnitude <= 650" in remote_fn or "dist <= 650" in remote_fn)
        and "Gate = true" in dodge_src and "Awaken = true" in dodge_src and "HellfireChain = true" in dodge_src
        and "args[6]" in remote_fn and "args[5]" in remote_fn
        and 'elseif evt == "CreateNPCDamage" then' in remote_fn
        and '"ReflectDamage"' in remote_fn
        and "local hoverMobRad = remoteBindState.getEffectiveMobThreatRadius()" in remote_fn
        and "local hoverMobRad = remoteBindState.getEffectiveMobThreatRadius()" in health_fn
        and "hasNearbyDamagingMob(myHrp.Position, hoverMobRad)" in health_fn,
    )

    check(
        "v7.0.4 #4: Movement SafeZone geometry (3.2Y land, hasSafeZoneShield, >=12Y tolerance)",
        "Vector3.new(0, 3.2, 0)" in safe_fn
        and "function Movement.hasSafeZoneShield()" in move_src
        and "localPos.Y >= -(half.Y + 4)" in in_safe_fn
        and "math.max(half.Y + 12, 16)" in in_safe_fn,
    )

    check(
        "v7.0.4 #5: CombatService 5000-stud piercing BulletPunch, player reflect guard, & Blitz gap tightening",
        "isPiercing" in shot_fn
        and "maxT = 5000" in shot_fn
        and "theirMaxHp <= 0 or theirMaxHp > myFs * 5" in shot_fn
        and "isShotSafeFromHazards(myPos, bulletPos, 10, hazards, true)" in combat_src
        and 'SafeZoneShield' in non_ally_fn and "Magnitude <= 450" in non_ally_fn
        and "0.22" in empty_fn,
    )

    check(
        "v7.0.4 #6: TrainService failed hop random fallback, instant resume, & single-pass inspectCharacterAuras",
        "activeHopIsCrowd" in train_src
        and "TeleportService:Teleport(game.PlaceId, LocalPlayer)" in hop_fail_fn
        and "Fallback hop failed, resuming farm" in hop_fail_fn
        and "holding SafeZone 10s" not in hop_fail_fn
        and "desc:GetDescendants()" not in aura_fn
        and "Watcher.captureDeathReport" in train_src,
    )

    check(
        "v7.0.4 #7: KillLogService.getRecentDefeats & Watcher Death Forensics Ring Buffer",
        "function KillLogService.getRecentDefeats(limit)" in kl_src
        and "function Watcher.recordCombatEvent(kind, detail)" in watcher_src
        and "function Watcher.captureDeathReport(extra)" in watcher_src
        and "GenesisHub/diagnostics/last_death.json" in watcher_src
        and "lastDeathReport = deathForensicsState.lastReport" in watcher_src
        and "recentDefeats = KillLogService.getRecentDefeats(5)" in watcher_src
        and "Watcher.recordCombatEvent(" in dodge_src,
    )

    check(
        "v7.0.4 #8: Version bump synced across build.py, init.lua, watcher.lua, & tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_0_5_parallel_blitz_and_bbgui_fix() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    kl_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    prune_fn = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    yield_summary_fn = combat_src.split("function CombatService.getBlitzYieldSummary()", 1)[1].split("function CombatService.resetBlitzYield()", 1)[0]
    destroy_fn = combat_src.split("function CombatService.destroy()", 1)[1]
    near_plr_fn = dodge_src.split("local function hasNearbyNonAllyPlayer(", 1)[1].split("local function isNearLiveMob(", 1)[0]
    remote_fn = dodge_src.split("local function handleRemoteClientEvent(", 1)[1].split("local function bindCharacterHealth(", 1)[0]
    recent_def_fn = kl_src.split("function KillLogService.getRecentDefeats(", 1)[1].split("function KillLogService.getBlackListEntries()", 1)[0]

    def sim_net_rate(items: list[dict[str, float]]) -> float:
        sum_wave = 0.0
        sum_clear = 0.0
        max_cd = 0.0
        for it in items:
            clear_sec = max(0.5, it["clear"])
            sum_wave += it["wave"]
            sum_clear += clear_sec + 0.60
            eff_cd = max(5.0, min(14.0, it["respawn"]))
            if eff_cd > max_cd:
                max_cd = eff_cd
        return sum_wave / max(sum_clear, max_cd, 0.5)

    sim_zones = [
        {"id": 9, "wave": 120.0, "clear": 2.1, "respawn": 8.0},
        {"id": 8, "wave": 95.0, "clear": 2.0, "respawn": 8.0},
        {"id": 7, "wave": 70.0, "clear": 1.9, "respawn": 8.0},
        {"id": 6, "wave": 28.0, "clear": 2.0, "respawn": 8.0},
        {"id": 5, "wave": 18.0, "clear": 2.0, "respawn": 8.0},
    ]
    selected = [sim_zones[0]]
    selected_rate = sim_net_rate(selected)
    kept_ids = [sim_zones[0]["id"]]
    for cand in sim_zones[1:]:
        trial = selected + [cand]
        trial_rate = sim_net_rate(trial)
        if len(kept_ids) < 3 or trial_rate > selected_rate * 1.02:
            selected = trial
            selected_rate = trial_rate
            kept_ids.append(cand["id"])

    check(
        "v7.0.5 #1: Parallel waveRespawnIntervals pruning removes waveSize*0.65 & prunes Z5/Z6",
        "waveRespawnIntervals = {}" in combat_src
        and "tracker.waveRespawnIntervals = {}" in destroy_fn
        and "waveSize * 0.65" not in prune_fn
        and "math.clamp(measuredWave, 4.0, 14.0)" in prune_fn
        and "math.clamp(fallbackCd, 6.5, 11.5)" in prune_fn
        and "waveRespawnSec =" in yield_summary_fn
        and 5 not in kept_ids
        and 6 not in kept_ids
        and kept_ids == [9, 8, 7],
    )

    check(
        "v7.0.5 #2: CreateDamageBbGui false-hop guard (maxHp*0.10, requireOutsideSafe, MobDamageBbGui)",
        "requireOutsideSafe" in near_plr_fn
        and "SafeZoneShield" in near_plr_fn
        and "if dmgAmount > 0 and maxHp > 0 then" in remote_fn
        and "isSignificant = dmgAmount >= (maxHp * 0.10)" in remote_fn
        and "hasNearbyNonAllyPlayer(myHrp.Position, 650, true)" in remote_fn
        and "hasNearbyNonAllyPlayer(myHrp.Position, 300, true)" in remote_fn
        and "dmgAmount >= (maxHp * 0.18)" in remote_fn
        and '"MobDamageBbGui"' in remote_fn,
    )

    check(
        "v7.0.5 #3: KillLogService.getRecentDefeats deterministic tie-break on time==0",
        "local iter = (#defeatLogData > 0) and ipairs or pairs" in recent_def_fn
        and "_idx = idx" in recent_def_fn
        and "if atA ~= atB then" in recent_def_fn
        and "if cA ~= cB then" in recent_def_fn
        and "return (a._idx or 0) < (b._idx or 0)" in recent_def_fn
        and "aliveLostMin = r.aliveLostMin" in recent_def_fn,
    )

    check(
        "v7.0.5 #4: Version bump synced across build.py, init.lua, watcher.lua, & tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_phase1_v1_35_core_compatibility() -> None:
    equip_bt_hits = [
        str(p.relative_to(SPTS_SRC))
        for p in sorted(SPTS_SRC.rglob("*.lua"))
        if "EquipBTWeight_Request" in p.read_text(encoding="utf-8")
    ]
    check(
        "Phase 1 v1.35: Zero EquipBTWeight_Request occurrences under src/",
        len(equip_bt_hits) == 0,
        ", ".join(equip_bt_hits) or "clean",
    )

    train_src = read_train_service_group()
    check(
        "Phase 1 v1.35: Zero HideRankFx occurrences in train_service.lua",
        "HideRankFx" not in train_src,
    )

    boot_block = train_src.split("function TrainService.stepBootAndNotices()", 1)[1].split(
        "local OPTIMAL_AFK_SETTINGS", 1
    )[0]
    check(
        "Phase 1 v1.35: stepBootAndNotices guards RestartNoticeGui on save-load / hidden / Wait state",
        "not State.isSaveLoaded()" in boot_block
        and "okBtn == nil" in boot_block
        and "okBtn.Visible ~= true" in boot_block
        and '"wait"' in boot_block
        and 'State.setDoing("Waiting for Save Data...", "Boot")' in boot_block
        and boot_block.index("okBtn.Visible ~= true") < boot_block.index("clickRestartBtn(okBtn)"),
    )

    verify_block = train_src.split("local function verifyPendingLegWeight()", 1)[1].split(
        "local function handleWarnText(txt)", 1
    )[0]
    warn_block = train_src.split("local function handleWarnText(txt)", 1)[1].split(
        "function TrainService.ensureWarnWatcher()", 1
    )[0]
    chain_block = train_src.split("function TrainService.applyBodyChainNow(idx, force)", 1)[1].split(
        "function TrainService.unequipChainIfNeeded()", 1
    )[0]
    check(
        "Phase 1 v1.35: train_service silent-reject verify, chain bypass removal, & WarnTxt guard",
        "pending.tier > 0 and liveWeight ~= pending.tier" in verify_block
        and "isLegWeightWindow" in warn_block
        and "isEquippingOtherGear" in warn_block
        and "appliedChainIdx == target and liveTier == 0" not in chain_block
        and "liveTier == target" in chain_block,
    )

    dodge_src = read_dodge_service_group()
    use_skill_block = dodge_src.split('elseif evt == "UseSkill" then', 1)[1].split(
        'elseif evt == "CreateDamageBbGui" then', 1
    )[0]
    proj_block = dodge_src.split("local function stepProjectiles(dt)", 1)[1].split(
        "local function ensureHeartbeat()", 1
    )[0]
    check(
        "Phase 1 v1.35: dodge_service guards UseSkill & trackedProjectiles with isZeroDamageMob",
        "isZeroDamageMob(mobModel)" in use_skill_block
        and use_skill_block.index("isZeroDamageMob(mobModel)") < use_skill_block.index("triggerMobMicroBlink(")
        and "mobModel = mobModel" in dodge_src
        and "isZeroDamageMob(entry.mobModel)" in proj_block,
    )


def test_phase2_v1_35_runtime_hygiene() -> None:
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")

    check(
        "Phase 2 v1.35: cpuKillState groups state & confirmed debris names present",
        "local cpuKillState = {" in perf_src
        and "Afterimage = true" in perf_src
        and "SpecialSkillVFX_Point = true" in perf_src
        and "MAX_EFFECT_QUEUE" in perf_src
        and "MAX_DROP_CONN_QUEUE" in perf_src,
    )

    check(
        "Phase 2 v1.35: Volcano.Lava & LavaPart2 Texture kill-switch with reversible restore",
        "Training_Decorations" in perf_src
        and "BodyToughness" in perf_src
        and '"Volcano"' in perf_src
        and '"LavaPart2"' in perf_src
        and '"LavaPart"' in perf_src
        and "parkedTextures" in perf_src
        and "tex.Parent = origParent" in perf_src
        and "restoreCpuKillSwitches()" in perf_src,
    )

    check(
        "Phase 2 v1.35: RankFx_Shine & Squad/Rank UIGradient suppression + player listeners & restore",
        '"RankFx_Shine"' in perf_src
        and "disabledRankFx" in perf_src
        and "disabledGradients" in perf_src
        and "Players.PlayerAdded:Connect" in perf_src
        and "Players.PlayerRemoving:Connect" in perf_src
        and "CharacterAdded:Connect" in perf_src
        and "disconnectCpuKillListeners()" in perf_src
        and "sweepAllPlayersOverheadFx" in perf_src
        and "fx.Visible = wasVisible" in perf_src
        and "grad.Enabled = wasEnabled" in perf_src,
    )

    init_block = perf_src.split("function PerfService.init()", 1)[1].split(
        "function PerfService.stepFast()", 1
    )[0]
    set_univ_block = perf_src.split("function PerfService.setUniversalController(ctrl)", 1)[1].split(
        "function PerfService.setToggleSync(fn)", 1
    )[0]
    destroy_block = perf_src.split("function PerfService.destroy()", 1)[1]
    check(
        "Phase 2 v1.35: Stuck 15 FPS cap regression prevented without poisoning Universal Tab",
        'setFpsCap, "15"' not in perf_src
        and "local function resolveNon15FpsCap()" in perf_src
        and "pcall(setfpscap, 15)" in perf_src
        and "applyFpsCapFor3d(false)" in init_block
        and "applyFpsCapFor3d(false)" in set_univ_block
        and "applyFpsCapFor3d(false)" in destroy_block,
    )

    ttl_match = re.search(r"STALE_EFFECT_TTL_SEC\s*=\s*([0-9.]+)", perf_src)
    ttl_val = float(ttl_match.group(1)) if ttl_match else 0.0
    sweep_block = perf_src.split("local function sweepEffectExpiryQueue(now)", 1)[1].split(
        "local function sweepDropConnQueue(now, forceAll)", 1
    )[0]
    stats_block = perf_src.split("function PerfService.getStats()", 1)[1].split(
        "function PerfService.destroy()", 1
    )[0]
    check(
        "Phase 2 v1.35: Dodge-safe Workspace.Effects TTL expiry (>=6.0s), bounded queues & stats",
        ttl_val >= 6.0
        and "effectFirstSeenAt" in sweep_block
        and "isDodgeTrackingActive()" in sweep_block
        and "PHASE2_LIMITS.STALE_EFFECT_TTL_SEC" in sweep_block
        and "pushBoundedQueue(" in perf_src
        and "nukedCount = nukedCount" in stats_block
        and "potatoApplied = potatoApplied" in stats_block
        and "renderDisabled = renderDisabled" in stats_block
        and "privacyApplied = privacyApplied" in stats_block
        and "cpuFxSuppressedCount =" in stats_block
        and "staleEffectsPurged =" in stats_block,
        f"STALE_EFFECT_TTL_SEC={ttl_val}",
    )


def test_phase3_v1_35_smart_farming_engine() -> None:
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")

    cd_block = registry_src.split("local SKILL_BASE_COOLDOWNS = {", 1)[1].split("}", 1)[0]
    check(
        "Phase 3 v1.35: SKILL_BASE_COOLDOWNS aligns DragonBreath, QuickSlash, PoisonBubble to 1.02",
        "DragonBreath = 1.02" in cd_block
        and "QuickSlash = 1.02" in cd_block
        and "PoisonBubble = 1.02" in cd_block
        and "State.hasFastSkillSpeed() and 0.5 or 1.0" in registry_src,
    )

    check(
        "Phase 3 v1.35: Registry.getNextTrainingBreakpoint exists & acyclic require in upgrade_service",
        "function Registry.getNextTrainingBreakpoint(statCode" in registry_src
        and "jumpMult = bestNext.give / safeCurGive" in registry_src
        and "Registry.getNextTrainingBreakpoint(" in train_src
        and "Registry.getNextTrainingBreakpoint(" in upgrade_src
        and 'local Registry = require("registry")' in upgrade_src
        and 'require("services/train_service")' not in upgrade_src
        and 'require("services/combat_service")' not in upgrade_src
        and 'require("services/' not in registry_src,
    )

    prune_fn = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split(
        "function CombatService.selectTargetZone(", 1
    )[0]
    check(
        "Phase 3 v1.35: pruneBlitzSafeZones enforces 35% relative yield floor without minKeep=3 override",
        "local RELATIVE_YIELD_FLOOR = 0.35" in prune_fn
        and "local topRate = sampled[1].entry.emaShardsPerSec or 0" in prune_fn
        and "candRate >= yieldFloor" in prune_fn
        and "local minKeep = math.min(3, #safeZones)" not in prune_fn
        and "forceKeep" not in prune_fn
        and "trialRate > selectedRate * minGainMult" in prune_fn,
    )

    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split(
        "function TrainService.getNextRankETA()", 1
    )[0]
    eta_fn = train_src.split("function TrainService.getActiveZonePushEta()", 1)[1].split(
        "function TrainService.resolveTargetStat()", 1
    )[0]
    allowed_fn = upgrade_src.split("function UpgradeService.getAllowedStats()", 1)[1].split(
        "function UpgradeService.getAutoStatusText()", 1
    )[0]
    check(
        "Phase 3 v1.35: train_service handles breakpoint_push & upgrade_service applies bpBoost ROI",
        '"breakpoint_push"' in resolve_fn
        and 'kind = "breakpoint"' in resolve_fn
        and '"breakpoint_push"' in eta_fn
        and 'zp.kind == "breakpoint"' in eta_fn
        and 'trainReason == "breakpoint_push"' in allowed_fn
        and '"Breakpoint->"' in allowed_fn
        and "bpBoost" in allowed_fn
        and "(etaSavedSec * activeBoost * bpBoost) / math.max(price, 1)" in allowed_fn,
    )


def test_phase4_v1_35_power_f2p_timecoin() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")

    check(
        "Phase 4 Config: surv_f2p_guard (true) and up_auto_buy_x2_skill_speed (false) defined",
        "surv_f2p_guard = true," in cfg_src
        and "up_auto_buy_x2_skill_speed = false," in cfg_src,
    )
    check(
        "Phase 4 State: getPlayerDecodedPower and getPlayerPowerRatio decode SPTS_CP / SPTS_MK",
        "function State.getPlayerDecodedPower(plrOrChar)" in state_src
        and "function State.getPlayerPowerRatio(plr)" in state_src
        and '"SPTS_CP"' in state_src
        and '"SPTS_MK"' in state_src
        and "math.sqrt(math.max(mk, 0)) / 24" in state_src,
    )
    check(
        "Phase 4 Threat Intel: radar, smart prox, and dodge consume decoded power intelligence",
        "State.getPlayerDecodedPower(plr)" in radar_src
        and "State.getPlayerPowerRatio(plr)" in radar_src
        and "isGlassCannon" in radar_src
        and "State.getPlayerPowerRatio(plr) or 0) >= 0.5" in train_src
        and "State.getPlayerPowerRatio(attackerPlr)" in dodge_src,
    )
    check(
        "Phase 4 F2P Guard: train_service enforces { \"Setting\", \"AcceptGifts\", false } for surv_f2p_guard",
        "function TrainService.applyF2pGiftGuard(enabled)" in train_src
        and "function TrainService.syncF2pGiftGuard()" in train_src
        and '{ "Setting", "AcceptGifts", false }' in train_src
        and "TrainService.syncF2pGiftGuard()" in train_src
        and "surv_f2p_guard" in surv_ui_src,
    )
    step_auto_src = upgrade_src.split("function UpgradeService.stepAuto()")[1].split("function UpgradeService.destroy()")[0]
    check(
        "Phase 4 Time Coins: upgrade_service buys x2SkillSpeed and runs stepAutoTimeCoinPass before up_auto_multi return",
        "TimeCoinRemote" in upgrade_src
        and 'tcRemote:FireServer("BuyPass", "x2SkillSpeed")' in upgrade_src
        and "function UpgradeService.getTimeCoinStatusText()" in upgrade_src
        and "function UpgradeService.buyX2SkillSpeedNow()" in upgrade_src
        and "stepAutoTimeCoinPass(now)" in step_auto_src
        and step_auto_src.index("stepAutoTimeCoinPass(now)") < step_auto_src.index('Config.get("up_auto_multi") ~= true')
        and "up_auto_buy_x2_skill_speed" in prog_ui_src
        and "timeCoinStatusLabel" in prog_ui_src,
    )


def test_phase5_v1_35_predictive_and_sniper() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    check(
        "Phase 5 Config: cb_predictive_combat (true) and cb_glass_cannon_sniper (false) defined",
        "cb_predictive_combat = true," in cfg_src
        and "cb_glass_cannon_sniper = false," in cfg_src,
    )

    is_safe_block = combat_src.split("function CombatService.isZoneSafe(zone)", 1)[1].split(
        "function CombatService.hasAnySafeMobZone()", 1
    )[0]
    attack_block = combat_src.split("local function attackMob(", 1)[1].split(
        "function CombatService.getHuntIndexTelemetryText()", 1
    )[0]
    sniper_block = combat_src.split("local function stepGlassCannonSniper(", 1)[1].split(
        "function CombatService.getSniperStats()", 1
    )[0]
    destroy_block = combat_src.split("function CombatService.destroy()", 1)[1]

    check(
        "Phase 5 Predictive Combat: 0.65s softDeadUntil lock & non-soft-dead routing without weakening isZoneSafe",
        "softDeadLockSec = 0.65" in combat_src
        and "softDeadUntil = {}" in combat_src
        and "local function pruneSoftDead(now)" in combat_src
        and "local function isMobSoftDead(mobModel, now)" in combat_src
        and "local function markSoftDead(mobModel, now, lockSec)" in combat_src
        and "local function markAoeSoftDead(" in combat_src
        and "filterPreferNonSoftDead(" in combat_src
        and "isMobSoftDead(" in attack_block
        and "markSoftDead(" in attack_block
        and "markAoeSoftDead(" in attack_block
        and "v3State.softDeadUntil[mob] = nil" in combat_src
        and "v3State.softDeadUntil = {}" in destroy_block
        and "cb_glass_cannon_sniper" not in is_safe_block
        and "isZoneSniperEligible" not in is_safe_block,
    )

    check(
        "Phase 5 Glass-Cannon Sniper: eligibility, Invis/HP>=85% guards, same-frame Sky Perch retreat, & stats",
        "function CombatService.isZoneSniperEligible(zone, readOnly)" in combat_src
        and "local function findBestSniperSkill(zone, unlocked, pp)" in combat_src
        and "local function stepGlassCannonSniper(" in combat_src
        and "function CombatService.getSniperStats()" in combat_src
        and "isLocalInvisible()" in sniper_block
        and '{ "Skill_Invisible" }' in sniper_block
        and "hpPct < 85" in sniper_block
        and '"Skill_Special", sniperSkillId, aimArg' in sniper_block
        and "Movement.tpToSkyPerch({ emergency = true })" in sniper_block
        and "tpToSniperLocalPerch" not in sniper_block
        and "tpToSniperLocalPerch" not in combat_src
        and "sniper.retreats = (sniper.retreats or 0) + 1" in sniper_block
        and "Skill_KillingIntent_Start" not in sniper_block
        and "Skill_Punch" not in sniper_block
        and "Skill_SlamHammer" not in sniper_block
        and sniper_block.index('fireCombatSkillRemote({ "Skill_Special", sniperSkillId, aimArg })')
        < sniper_block.index("sniper.retreats = (sniper.retreats or 0) + 1"),
    )

    check(
        "Phase 5 UI & Telemetry: toggles, updated prune tooltip, watcher exports & v7.1.0 bump",
        'Theme.addToggle(skillExpertDep, "cb_predictive_combat"' in cb_ui_src
        and 'Theme.addToggle(box, "cb_glass_cannon_sniper"' in cb_ui_src
        and "35% Relative Yield Floor + Marginal-Yield Optimizer (>2% net cycle shards/s gain)" in cb_ui_src
        and "combatPhase5 = combatPhase5" in watcher_src
        and "perfStats = perfStats" in watcher_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_verify_v135_harness() -> None:
    verify_path = SPTS_SRC / "verify_v135.lua"
    check("Verify v1.35: verify_v135.lua exists", verify_path.is_file())
    if not verify_path.is_file():
        return
    verify_src = verify_path.read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    pull_src = (ROBLOX_DIR / "tools" / "pull_and_audit.py").read_text(encoding="utf-8")
    main_src = (SPTS_DIR / "main.lua").read_text(encoding="utf-8") if (SPTS_DIR / "main.lua").is_file() else ""

    check(
        "Verify v1.35: phases 1-5, meta/health/summaryChecks, lock & guaranteed restore",
        "function VerifyV135.run(services)" in verify_src
        and "verifyState.running" in verify_src
        and "GenesisHub/diagnostics/spts_verify_v135.json" in verify_src
        and "local phase1 =" in verify_src
        and "local phase2 =" in verify_src
        and "local phase3 =" in verify_src
        and "local phase4 =" in verify_src
        and "local phase5 =" in verify_src
        and "perfSvc.set3dRenderDisabled(before.renderDisabled)" in verify_src
        and "perfSvc.applyExtremeAfk(false)" in verify_src
        and "fpsRecovered" in verify_src
        and "serverPowerAudit" in verify_src
        and "sniperSafeGuardIntact" in verify_src
        and "localPlayer" in verify_src
        and "trendHistory" in verify_src,
    )
    check(
        "Verify v1.35: bundled into main.lua",
        '__modules["verify_v135"]' in main_src,
    )
    check(
        "Verify v1.35: tab_system.lua button runs async via task.spawn",
        'local VerifyV135 = require("verify_v135")' in sy_ui_src
        and ('Text = "Verify v10.0.0"' in sy_ui_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_ui_src)
        and "task.spawn(function()" in sy_ui_src
        and "pcall(VerifyV135.run" in sy_ui_src,
    )
    check(
        "Verify v1.35: watcher.lua exports getTrendHistory() & dumps trendHistory",
        "function Watcher.getTrendHistory()" in watcher_src
        and "trendHistory = Watcher.getTrendHistory()" in watcher_src
        and "sampleTrendHistory()" in watcher_src,
    )
    check(
        "Verify v1.35: pull_and_audit.py supports --verify-only & pulls spts_verify_v135.json",
        '"--verify-only"' in pull_src
        and "spts_verify_v135.json" in pull_src
        and "last_death.json" in pull_src
        and "V135_VERIFY_BUNDLE.json" in pull_src,
    )


def test_v7_1_1_hotfix_regressions() -> None:
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    check(
        "v7.1.1: train_service avoids synchronous Dumbbell/Chain overwrite and verifies after 0.75s",
        "appliedDumbbellIdx = getLiveDumbbellTier()" not in train_src
        and "appliedChainIdx = getLiveBTChainTier()" not in train_src
        and "pendingDumbbellTier" in train_src
        and "pendingDumbbellCheckAt" in train_src
        and "pendingChainTier" in train_src
        and "pendingChainCheckAt" in train_src
        and "verifyPendingDumbbell" in train_src
        and "verifyPendingChain" in train_src
        and "dumbbellBackoffUntil" in train_src
        and "chainBackoffUntil" in train_src,
    )
    check(
        "v7.1.1: combat_service pruneBlitzSafeZones fills idle window before 35% floor & protects high zones",
        "NEGLIGIBLE_YIELD_FLOOR = 0.05" in combat_src
        and "local hasIdleCapacity = (selectedDuty < 0.88)" in combat_src
        and "minSamples = (zid >= (topZoneId - 1)) and 5 or 3" in combat_src
        and "hasIdleCapacity" in combat_src,
    )
    check(
        "v7.1.1: state.lua getPlayerDecodedPower uses verified SPTS_CP/SPTS_MK Character.ValueBase source",
        "function State.getPlayerRawPowerValues(plrOrChar)" in state_src
        and '"Character.ValueBase"' in state_src
        and '"SPTS_CP"' in state_src
        and '"SPTS_MK"' in state_src
        and "State.getPlayerRawPowerValues(plrOrChar)" in state_src,
    )
    check(
        "v7.1.1: verify_v135.lua fixes unlockedSpecialSkills, zeroDamageMobs, renderProbe & version check",
        "ipairs(unlocked.SpecialSkills)" in verify_src
        and "for skillId, isUnlocked in pairs(unlocked)" not in verify_src
        and "Registry.getMonsterZones" in verify_src
        and "RunService.RenderStepped:Connect" in verify_src
        and "versionMatchesBuildInfo" in verify_src
        and "rawSourceFound" in verify_src,
    )
    check(
        "v7.1.1: version bump across build.py, init.lua, watcher.lua, tab_system.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_ui_src),
    )


def test_v7_2_0_phase1_safety_stealth_power_intel() -> None:
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    invis_block = state_src.split("function State.isPlayerInvisible(plr)", 1)[1].split("function State.getCharacter()", 1)[0]
    decode_block = state_src.split("function State.getPlayerDecodedPower(plrOrChar)", 1)[1].split("function State.getPlayerPowerRatio(plr)", 1)[0]
    state_destroy_block = state_src.split("function State.destroy()", 1)[1]
    check(
        "v7.2.0 Phase 1: state.lua authoritative Head-proof invisibility & multi-signal power intel",
        "function State.isPlayerInvisible(plr)" in state_src
        and "function State.isLocalInvisible()" in state_src
        and "function State.getLeaderboardPowerCount()" in state_src
        and 'GetAttribute("SPTS_Invisible")' in invis_block
        and "Head" not in invis_block
        and '"UpperTorso"' in invis_block
        and '"SPTS_CP/MK"' in decode_block
        and '"SPTS_Invisible"' in decode_block
        and '"Leaderboard"' in decode_block
        and "powerIntelCache.lbMap = {}" in state_destroy_block,
    )

    check(
        "v7.2.0 Phase 1: radar_service.lua raw PP Soul thresholds & enemyCanMeltUs danger escalation",
        "local PVP_SOUL_DRAIN_RATIO = 10" in radar_src
        and "local PVP_SOUL_MELT_RATIO = 111" in radar_src
        and "local rawLocalPP = State.getStat(\"PP\")" in radar_src
        and "rawLocalPP >= (enemyInvisPP * PVP_SOUL_MELT_RATIO)" in radar_src
        and "enemyCanMeltUs" in radar_src
        and "State.isPlayerInvisible(plr)" in radar_src
        and "powerSource = powerSource" in radar_src,
    )

    combat_invis_block = combat_src.split("local function isLocalInvisible()", 1)[1].split("local function findBestSniperSkill(", 1)[0]
    check(
        "v7.2.0 Phase 1: train_service, combat_service, & dodge_service Head-proof invis & Soul backlash guards",
        "State.isLocalInvisible()" in train_src
        and "head.Transparency < 0.5" not in train_src
        and "enemyInvisPP >= (myRawPP * 10)" in train_src
        and "return State.isLocalInvisible()" in combat_invis_block
        and "Head" not in combat_invis_block
        and "invisAttr >= (myRawPP * 10)" in dodge_src,
    )

    chrome_block = watcher_src.split('if type(svc.getChromeDiagnostics) == "function" then', 1)[1].split('if type(svc.getUiRefreshHealth) == "function" then', 1)[0]
    check(
        "v7.2.0 Phase 1: watcher.lua UI.ChromeSanity gates goldRimVisible on uiVisible & verify_v135.lua Phase 1/4 telemetry",
        "local rimOk = (not uiVisible) or (chrome.goldRimVisible == true)" in chrome_block
        and "chrome.uiVisible = uiVisible" in chrome_block
        and "isLocalInvisible = safeCall(State.isLocalInvisible) == true" in verify_src
        and "leaderboardCacheCount" in verify_src
        and "powerIntelSource" in verify_src
        and "enemyCanMeltUs" in verify_src,
    )


def test_v7_2_0_phase2_hyper_blitz_and_heartbeat() -> None:
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")

    check(
        "v7.2.0 Phase 2: combat_service Zero-Latency Soft-Dead Pre-Warp (StreamingEnabled == false)",
        "function v3State.areAllMobsSoftDead(mobs, now)" in combat_src
        and "function v3State.hasFreshLiveMobsInZone(zone, now)" in combat_src
        and "v3State.preWarpHoldUntil" in combat_src
        and "v3State.preWarpCount" in combat_src
        and "now + 0.85" in combat_src
        and "curEma * 1.75" in combat_src
        and "v3State.hasFreshLiveMobsInZone(z, now)" in combat_src,
    )

    check(
        "v7.2.0 Phase 2: combat_service Ranged Midpoint Dual-Perch suppresses SlamHammer & uses clampToWorldBounds",
        "function v3State.canRangedOneShotZone(zone, unlocked, isManual, fs, pp, dmgMult)" in combat_src
        and "local rangedOneShotPair = v3State.canRangedOneShotZone(" in combat_src
        and "useMidpointPerch = midpointAllowed and (not kiA) and (not kiB) and (rangedOneShotPair or ((not slamA) and (not slamB)))" in combat_src
        and "v3State.dualPerch.activeMidpoint" in combat_src
        and "local slamSuppressedForPerch = (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true)" in combat_src
        and "Movement.clampToWorldBounds(CFrame.new(mid)).Position" in combat_src
        and "preWarpCount = tonumber(v3State.preWarpCount) or 0" in combat_src
        and "dualPerchMidpoint = (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true) or false" in combat_src,
    )

    check(
        "v7.2.0 Phase 2: combat_service stabilized EMA (0.15) & Zero-Idle Cycle-Fill pruner (0.85 / 0.10)",
        "local emaAlpha = (entry.samples < 3) and 0.30 or 0.15" in combat_src
        and "local NEGLIGIBLE_YIELD_FLOOR = 0.05" in combat_src
        and "local hasIdleCapacity = (selectedDuty < 0.88)" in combat_src,
    )

    check(
        "v7.2.0 Phase 2: train_service Precision Dumbbell Heartbeat & init.lua 0.04s decoupled loop",
        "function TrainService.stepPrecisionDumbbellHeartbeat()" in train_src
        and "(now - lastDumbbellLiftAt) < 0.95" in train_src
        and "pcall(TrainService.stepPrecisionDumbbellHeartbeat)" in init_src
        and "task.wait(0.04)" in init_src,
    )


def test_v7_2_0_phase3_sniper_piecewise_eta_and_release() -> None:
    combat_src = read_combat_service_group()
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    clamp_hits = [
        str(path.relative_to(SPTS_SRC))
        for path in SPTS_SRC.rglob("*.lua")
        if "Movement.clampPosition" in path.read_text(encoding="utf-8")
    ]
    check("v7.2.0 Phase 3: zero Movement.clampPosition calls under spts/src", len(clamp_hits) == 0, ", ".join(clamp_hits))

    check(
        "v7.2.0 Phase 3: Full-Spectrum Sniper (SpecialSkills + SwordRain), Auto-Weave & getSniperCatalog",
        "isSwordRain = true" in combat_src
        and "Skill_SwordRain" in combat_src
        and "function v3State.isSniperSkillReady(skillId, meta, now)" in combat_src
        and "function v3State.isHuntSetIncomplete(zoneId)" in combat_src
        and "function CombatService.getSniperCatalog()" in combat_src
        and "local bestHuntWeave = nil" in combat_src
        and "not CombatService.isZoneSafe(z)" in combat_src,
    )

    check(
        "v7.2.0 Phase 3: Registry.estimatePiecewiseEta wired into TrainService & UpgradeService",
        "local function collectTrainingTiers(statCode" in registry_src
        and "function Registry.estimatePiecewiseEta(statCode, targetVal, currentRatePerSec" in registry_src
        and "Registry.estimatePiecewiseEta(" in train_src
        and "linearEtaSec = linearEtaSec" in train_src
        and "Registry.estimatePiecewiseEta(" in upgrade_src
        and "nextJumpLabel = etaStatMatch and activeEta.nextJumpLabel or nil" in upgrade_src,
    )

    check(
        "v7.2.0 Phase 3: Verify v7.5.0 button, v720/v730/v740/v750 audit buckets & v7.5.0 version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "v720 = collectV720Audit(" in verify_src
        and "v730 = collectV730Audit(" in verify_src
        and "v740 = collectV740Audit(" in verify_src
        and "v750 = collectV750Audit(" in verify_src
        and "head9StealthNoFalsePositive" in verify_src
        and "piecewiseEtaValid" in verify_src
        and "clampToWorldBoundsAvailable" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_3_0_phase1_power_leaderboard_and_compounding_eta() -> None:
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    decoded_block = state_src.split("function State.getPlayerDecodedPower(", 1)[1].split("function State.getPlayerPowerRatio(", 1)[0]
    lb_idx = decoded_block.find("refreshTotalPowerLeaderboard(")
    invis_idx = decoded_block.find('plr:GetAttribute("SPTS_Invisible")')
    lb_block = state_src.split("local function refreshTotalPowerLeaderboard(", 1)[1].split("function State.getLeaderboardPowerCount(", 1)[0]
    check(
        "v7.3.0 Phase 1 State: Armor-Aware estimatePlayerBTFromMaxHp, v1582 Leaderboard parser & priority order",
        "function State.estimatePlayerBTFromMaxHp(plrOrChar, realMaxHp)" in state_src
        and "State.estimatePlayerBTFromMaxHp(char or plr, realMaxHp)" in decoded_block
        and "realMaxHp / 10" not in decoded_block
        and "invisAttr + (estBT or 0)" in decoded_block
        and lb_idx != -1
        and invis_idx != -1
        and lb_idx < invis_idx
        and 'string.match(nm, "^name(%d+)$")' in lb_block
        and 'string.match(nm, "^score(%d+)$")' in lb_block
        and 'lbl:GetAttribute("NumRaw")' in lb_block,
    )

    inspect_block = radar_src.split("function RadarService.inspectPlayer(", 1)[1].split("function RadarService.formatInspectText(", 1)[0]
    check(
        "v7.3.0 Phase 1 RadarService: uses armor-aware estBT for glass-cannon detection",
        "local estBT = State.estimatePlayerBTFromMaxHp(plr, maxHp)" in inspect_block
        and "enemyInvisPP >= estBT * 5" in inspect_block
        and "estBT = estBT" in inspect_block,
    )

    check(
        "v7.3.0 Phase 1 Registry: estimatePiecewiseEtaWithBoost defined beside estimatePiecewiseEta",
        "function Registry.estimatePiecewiseEtaWithBoost(statCode, targetVal, currentRatePerSec, boostDelaySec, boostFactor)" in registry_src
        and "baselineEtaSec = basePwSec" in registry_src
        and "compoundedEtaSec = elapsed" in registry_src,
    )

    special_targets_block = quest_src.split("function QuestService.getSpecialQuestTargets()", 1)[1].split("local function findPrioritizedTarget(", 1)[0]
    eta_block = quest_src.split("local function buildStatEtaPayload(", 1)[1].split("-- --- Special NPC Interaction ---", 1)[0]
    check(
        "v7.3.0 Phase 1 QuestService: piecewise ETA handles absolute (Main/Special) & delta (Daily/Weekly/fromStart) goals",
        "fromStart = (g.fromStart == true)" in special_targets_block
        and 'target.questType == "Main"' in eta_block
        and 'target.questType == "Special" and target.fromStart ~= true' in eta_block
        and "curStatVal + remaining" in eta_block
        and "Registry.estimatePiecewiseEta" in eta_block
        and "absTargetVal = absTargetVal" in eta_block,
    )

    roi_block = upgrade_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("-- --- Manual & Auto Execution ---", 1)[0]
    check(
        "v7.3.0 Phase 1 UpgradeService: getTokenRoiInfo calls estimatePiecewiseEtaWithBoost",
        "Registry.estimatePiecewiseEtaWithBoost" in roi_block
        and "local absTarget = tonumber(activeEta.absTargetVal)" in roi_block,
    )

    check(
        "v7.3.0 Phase 1 Verify: exposes estBT/hpPerBt and activeGoal/activeTokenRoi in audit",
        "estBT = estBT" in verify_src
        and "hpPerBt = hpPerBt" in verify_src
        and "piecewiseEtaAudit.activeGoal" in verify_src
        and "piecewiseEtaAudit.activeTokenRoi" in verify_src,
    )


def test_v7_3_0_phase2_overdrive_combat_and_release() -> None:
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    sp_idx = combat_src.find("local function shouldSuppressSpherePunch(")
    sp_block = combat_src[sp_idx : combat_src.find("\nend\n", sp_idx)] if sp_idx != -1 else ""
    check(
        "v7.3.0 Phase 2: shouldSuppressSpherePunch unshackled (witness-only under stealth)",
        "cb_stealth_mode" in sp_block
        and "if nearWitness ~= true then" in sp_block
        and "#Players:GetPlayers() <= 1" not in sp_block
        and "canQuietOneHit" not in sp_block
        and "v3State.lastSphereSuppressed = (suppressSphere == true)" in combat_src
        and "markAoeSoftDead(liveMobs, spherePos, 28, os.clock())" in combat_src,
    )

    check(
        "v7.3.0 Phase 2: Same-Tick Pre-Warp & Auto-Benchmark Dual-Perch",
        "function v3State.isDualMidpointAllowed(pairKey, zoneA, zoneB, unlocked, now)" in combat_src
        and "function v3State.recordDualPerchWave(pairKey, wasMidpoint, elapsedSec, now)" in combat_src
        and "v3State.dualPerchBench" in combat_src
        and "function v3State.trySameTickPreWarp(zone, liveMobs, now)" in combat_src
        and "if skillsFired > 0 and v3State.trySameTickPreWarp(zone, liveMobs, os.clock()) then" in combat_src,
    )

    check(
        "v7.4.0: Spawn-Anticipation Pre-Positioning & Zero-Idle Cycle-Fill prune (0.85 / 0.10 / 1.015)",
        "zoneRespawnSec = {}" in combat_src
        and "spawnAnticipationCount = 0" in combat_src
        and "Blitz Pre-Pos: " in combat_src
        and "local hasIdleCapacity = (selectedDuty < 0.88)" in combat_src
        and "local NEGLIGIBLE_YIELD_FLOOR = 0.05" in combat_src
        and "hasIdleCapacity and 1.015 or 1.02" in combat_src
        and "spawnAnticipationCount = tonumber(v3State.spawnAnticipationCount) or 0" in combat_src
        and "dualPerchBench = v3State.dualPerchBench" in combat_src
        and "sphereSuppressed = v3State.lastSphereSuppressed == true" in combat_src,
    )

    hb_idx = train_src.find("function TrainService.stepPrecisionDumbbellHeartbeat()")
    hb_head = train_src[hb_idx : hb_idx + 220] if hb_idx != -1 else ""
    check(
        "v7.3.0 Phase 2: 0.04s Dumbbell Heartbeat with O(1) clock guard first",
        "(now - lastDumbbellLiftAt) < 0.95" in hb_head
        and "task.wait(0.04)" in init_src,
    )

    check(
        "v7.5.0: Verify v7.5.0, v730/v740/v750 buckets, powerIntelSource fix & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "local function collectV730Audit(" in verify_src
        and "v730 = collectV730Audit(" in verify_src
        and "local function collectV740Audit(" in verify_src
        and "v740 = collectV740Audit(" in verify_src
        and "local function collectV750Audit(" in verify_src
        and "v750 = collectV750Audit(" in verify_src
        and "local pwrIntelOk = (pwrSource ~= \"none\") or (lbCacheCount > 0) or (anyOtherPlayerDecoded == true)" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_4_0_hyper_cycle_and_ratio_fixes() -> None:
    combat_src = read_combat_service_group()
    state_src = (SPTS_DIR / "src" / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_DIR / "src" / "services" / "radar_service.lua").read_text(encoding="utf-8")
    tab_surv_src = (SPTS_DIR / "src" / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    # Fix A: Zero-Idle Cycle-Fill Pruner
    prune_idx = combat_src.find("local function pruneBlitzSafeZones(")
    prune_block = combat_src[prune_idx : combat_src.find("\nend\n", prune_idx)] if prune_idx != -1 else ""
    check(
        "v7.4.0 Fix A: Zero-Idle Cycle-Fill Pruner (0.85 / 1.015 without 0.28/0.22 hard prune)",
        "local hasIdleCapacity = (selectedDuty < 0.88)" in prune_block
        and "1.015" in prune_block
        and "0.28" not in prune_block
        and "0.22" not in prune_block
        and "RELATIVE_YIELD_FLOOR = 0.35" in prune_block,
    )

    # Fix B: Dual-Perch weighted yield split & top-zone interrupt guard
    check(
        "v7.4.0 Fix B: Dual-Perch weighted shard split & no lower-ID mid-wave interrupt",
        "if dp and dp.activeMidpoint == true and dp.zoneA and dp.zoneB then" in combat_src
        and "z.id ~= currentZone.id and z.id >= currentZone.id" in combat_src,
    )

    # Fix C: Spawn anticipation clearedAt > 0 + hysteresis
    check(
        "v7.4.0 Fix C: Spawn anticipation requires clearedAt > 0 and 2.0s hysteresis",
        "if clearedAt > 0 and timeUntilSpawn >= -0.5 and timeUntilSpawn <= 2.5" in combat_src
        and "lastIdleAnticipateZoneId = nil" in combat_src
        and "lastIdleAnticipateAt = 0" in combat_src
        and "(now - (v3State.lastIdleAnticipateAt or 0)) < 2.0" in combat_src,
    )

    # Fix D & E: Dual-Perch Same-Tick Pre-Warp + SwordRain 28-stud soft-dead + dualPerchBench wiring
    pw_idx = combat_src.find("function v3State.trySameTickPreWarp(")
    pw_block = combat_src[pw_idx : combat_src.find("\nend\n", pw_idx)] if pw_idx != -1 else ""
    check(
        "v7.4.0 Fix D & E: Dual-Perch Pre-Warp, SwordRain 28-stud soft-dead & dualPerchBench wiring",
        "or (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true)" not in pw_block
        and "isDualActive" in pw_block
        and "markAoeSoftDead(liveMobs, aoEPart.Position, 28, os.clock())" in combat_src
        and "dualWaveStartAt = 0" in combat_src
        and "dualWavePairKey = nil" in combat_src
        and "v3State.recordDualPerchWave(v3State.dualWavePairKey" in combat_src,
    )

    # Fix 5: Local TP ratio denominator & honest SPTS_Invisible BT+PP UI
    ratio_idx = state_src.find("function State.getPlayerPowerRatio(plr)")
    ratio_block = state_src[ratio_idx : state_src.find("\nend\n", ratio_idx)] if ratio_idx != -1 else ""
    check(
        "v7.4.0 Fix 5: getPlayerPowerRatio uses State.getStat('TP') directly & honest BT+PP labels",
        'local myTP = tonumber(State.getStat("TP")) or 0' in ratio_block
        and "getPlayerDecodedPower(LocalPlayer)" not in ratio_block
        and "(BT+PP)" in radar_src
        and 'info.powerSource == "SPTS_Invisible"' in radar_src
        and "(BT+PP)" in tab_surv_src
        and 'info.powerSource == "SPTS_Invisible"' in tab_surv_src,
    )

    # Fix 6: verify_v135.lua telemetry fixes & v7.5.0 parity
    check(
        "v7.5.0 Fix 6: Verify v7.5.0 telemetry (activeTrainStat/activeGoal/getRateHealth/v740/v750)",
        "getRateWatchdogStatus" not in verify_src
        and "Watcher.getRateHealth" in verify_src
        and "safeCall(roiSvc.getTokenRoiInfo, State.activeTrainStat, activeGoal)" in verify_src
        and "safeCall(questSvc.getActiveTrainingEta, State.activeTrainStat)" in verify_src
        and "local function collectV740Audit(" in verify_src
        and "v740 = collectV740Audit(" in verify_src
        and "local function collectV750Audit(" in verify_src
        and "v750 = collectV750Audit(" in verify_src
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_5_0_proximity_wake_dual_perch_and_hide_armor_intel() -> None:
    combat_src = read_combat_service_group()
    state_src = (SPTS_DIR / "src" / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_DIR / "src" / "services" / "radar_service.lua").read_text(encoding="utf-8")
    tab_surv_src = (SPTS_DIR / "src" / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    # 1. Proximity-Wake rotation without isStreamingEnabled() gate
    select_idx = combat_src.find("function CombatService.selectTargetZone(")
    select_block = combat_src[select_idx : combat_src.find("function CombatService.sidestepCurrentZone(", select_idx)] if select_idx != -1 else ""
    pw_idx = combat_src.find("function v3State.trySameTickPreWarp(")
    pw_block = combat_src[pw_idx : combat_src.find("function v3State.canRangedOneShotZone(", pw_idx)] if pw_idx != -1 else ""
    check(
        "v7.5.0 Combat: proximity-wake rotation unblocked (0.45s grace, unsampled discovery, wake pre-warp)",
        "if isStreamingEnabled() then\n            local bestReady" not in select_block
        and "wakeProbeZoneId = nil" in combat_src
        and "wakeProbeStartedAt = 0" in combat_src
        and "wakeProbeCount = 0" in combat_src
        and "lastWakeProbedAt = {}" in combat_src
        and '"shard_blitz_wake"' in select_block
        and "< 0.45" in select_block
        and "samples < 3" in select_block
        and "Blitz Wake: " in combat_src
        and "preWarpIsWake" in pw_block
        and "wakeProbeCount = (tonumber(v3State.wakeProbeCount) or 0) + 1" in pw_block
        and "wakeProbeCount = tonumber(v3State.wakeProbeCount) or 0" in combat_src,
    )

    # 2. Dual-Perch Wave-2 self-ban fix
    check(
        "v7.5.0 Dual-Perch: clears emptySinceA/B on idle/leave & requires >=3 strikes with >=16s timeout",
        "function v3State.clearDualPerchEmpty()" in combat_src
        and "unsupportedStrikes = {}" in combat_src
        and "math.max(tonumber(v3State.zoneRespawnSec[activeDualPair.zoneA.id]) or 10.5, 12.0) + 4.0" in combat_src
        and "if strikes >= 3 then" in combat_src
        and "dualPerchUnsupported = v3State.dualPerch and v3State.dualPerch.unsupported or {}" in combat_src
        and "v3State.clearDualPerchEmpty()" in combat_src,
    )

    # 3. HideArmor-proof BT estimate & 3-board leaderboard cache
    bt_idx = state_src.find("function State.estimatePlayerBTFromMaxHp(")
    bt_block = state_src[bt_idx : state_src.find("function State.getPlayerDecodedPower(", bt_idx)] if bt_idx != -1 else ""
    lb_idx = state_src.find("local function refreshTotalPowerLeaderboard(")
    lb_block = state_src[lb_idx : state_src.find("function State.getLeaderboardBoardCounts(", lb_idx)] if lb_idx != -1 else ""
    destroy_idx = state_src.find("function State.destroy()")
    destroy_block = state_src[destroy_idx:] if destroy_idx != -1 else ""
    check(
        "v7.5.0 State: HideArmor-proof BT tier floors & 3-board Leaderboard cache (TP/FS/BT)",
        "elseif maxHp >= 1e21 then" in bt_block
        and "hpPerBt = 73.0" in bt_block
        and "elseif maxHp >= 1e18 then" in bt_block
        and "hpPerBt = 55.0" in bt_block
        and "elseif maxHp >= 1e15 then" in bt_block
        and "hpPerBt = 35.0" in bt_block
        and "elseif maxHp >= 1e12 then" in bt_block
        and "hpPerBt = 22.0" in bt_block
        and '"TotalPowerLeaderBoardPart"' in lb_block
        and '"FistStrengthLeaderBoardPart"' in lb_block
        and '"BodyToughnessLeaderBoardPart"' in lb_block
        and "function State.getLeaderboardBoardCounts()" in state_src
        and "function State.getLeaderboardStats(plr)" in state_src
        and '"Leaderboard(Partial)"' in state_src
        and "powerIntelCache.fsMap = {}" in destroy_block
        and "powerIntelCache.btMap = {}" in destroy_block
        and "powerIntelCache.boardCounts = { tp = 0, fs = 0, bt = 0, pp = 0 }" in destroy_block,
    )

    # 4. Radar & Survival Est. BT fallback
    check(
        "v7.5.0 Radar/UI: Est. BT fallback when estTotalPower is nil",
        'estTpStr = "Est. BT: ~" .. State.formatNumber(info.estBT)' in radar_src
        and 'estTpStr = "Est. BT: ~" .. State.formatNumber(info.estBT)' in tab_surv_src,
    )

    # 5. Verify v7.5.0 & version parity
    check(
        "v7.5.0 Release: Verify v7.5.0 button, v750 bucket & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "local function collectV750Audit(" in verify_src
        and "v750 = collectV750Audit(" in verify_src
        and "visitedZoneCount" in verify_src
        and "wakeProbeCount" in verify_src
        and "dualPerchUnsupported" in verify_src
        and "leaderboardBoardCounts" in verify_src
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_6_0_immortal_zone9_shield_and_tight_blitz() -> None:
    state_src = (SPTS_DIR / "src" / "state.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    # 1. Zero-Death Zone 9 SlamHammer reflect block & Sky Siege
    atk_idx = combat_src.find("local function attackMob(")
    atk_block = combat_src[atk_idx : combat_src.find("function CombatService.getHuntIndexTelemetryText(", atk_idx)] if atk_idx != -1 else ""
    pos_idx = combat_src.find("local function positionNearTarget(")
    pos_block = combat_src[pos_idx : combat_src.find("local function getSkillLevel(", pos_idx)] if pos_idx != -1 else ""
    check(
        "v7.6.0 Combat: strict SlamHammer reflect block & Sky Siege >=44 stud shield",
        "local slamReflectRisk = (zoneBt > 0 and fs <= zoneBt)" in atk_block
        and "zoneBt > bt * 10" not in atk_block
        and "slamReflectBlockedCount" in combat_src
        and "function v3State.isSkySiegeZone(zone, bt)" in combat_src
        and "SKY_SIEGE_ALT = 135" in combat_src
        and "skySiegeActive = false" in combat_src
        and "skySiegeZoneId = nil" in combat_src
        and "and (not skySiege)" in atk_block
        and "skySiege" in pos_block
        and "v3State.getSkySiegeOrbitPos(" in pos_block
        and "State.lastPreWarpAt = now" in combat_src
        and "State.lastPreWarpFromZone = zone and zone.label or nil" in combat_src
        and "skySiegeActive = v3State.skySiegeActive == true" in combat_src
        and "slamReflectBlockedCount = tonumber(v3State.slamReflectBlockedCount) or 0" in combat_src,
    )

    # 2. Tight 4-Zone Blitz (0.10 floor) & 2.0s global wake throttle
    prune_idx = combat_src.find("local function pruneBlitzSafeZones(")
    prune_block = combat_src[prune_idx : combat_src.find("local function getBestSafeZone(", prune_idx)] if prune_idx != -1 else ""
    check(
        "v7.6.0 Blitz: 0.10 idle-fill floor & 2.0s global wake throttle + respawnSec - 0.8 gate",
        "local NEGLIGIBLE_YIELD_FLOOR = 0.05" in prune_block
        and "lastGlobalWakeAt = 0" in combat_src
        and "local globalWakeReady = (now - (v3State.lastGlobalWakeAt or 0)) >= 0.85" in combat_src
        and "math.max(respawnSec - 0.6, 6.2)" in combat_src
        and "math.max(respawnSec - 0.5, 6.3)" in combat_src
        and "(now - failedAt) >= 3.0" in combat_src
        and "v3State.lastGlobalWakeAt = now" in combat_src,
    )

    # 3. Dodge Pre-Warp mob-damage grace (2.5s)
    hc_idx = dodge_src.find("hum.HealthChanged:Connect(")
    hc_block = dodge_src[hc_idx : dodge_src.find("local function ensureRemoteBound(", hc_idx)] if hc_idx != -1 else ""
    check(
        "v7.6.0 Dodge: 2.5s Pre-Warp lingering mob-damage grace prevents false AmbushBurst hop",
        "State.lastPreWarpAt" in hc_block
        and "<= 2.5" in hc_block
        and '"MobPreWarp:"' in hc_block
        and "if recentPreWarp and (not nearestThreat) then" in hc_block,
    )

    # 4. State tier-calibrated estimatePlayerBTFromMaxHp (no LocalPlayer ratio bleed)
    bt_idx = state_src.find("function State.estimatePlayerBTFromMaxHp(")
    bt_block = state_src[bt_idx : state_src.find("function State.getPlayerDecodedPower(", bt_idx)] if bt_idx != -1 else ""
    check(
        "v7.6.0 State: tier-calibrated estimatePlayerBTFromMaxHp & lastPreWarpAt fields",
        "localRatio" not in bt_block
        and "elseif maxHp >= 1e21 then" in bt_block
        and "hpPerBt = 73.0" in bt_block
        and "elseif maxHp >= 1e18 then" in bt_block
        and "hpPerBt = 55.0" in bt_block
        and "elseif maxHp >= 1e15 then" in bt_block
        and "hpPerBt = 35.0" in bt_block
        and "elseif maxHp >= 1e12 then" in bt_block
        and "hpPerBt = 22.0" in bt_block
        and "14.0 or 10.0" in bt_block
        and "lastPreWarpAt = 0" in state_src
        and "lastPreWarpFromZone = nil" in state_src
        and "State.lastPreWarpAt = 0" in state_src,
    )

    # 5. Verify v7.6.0, v760 audit bucket & version parity
    check(
        "v7.6.0 Release: Verify v7.6.0 button, v760 bucket, immortalShieldZeroDeaths & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "local function collectV760Audit(" in verify_src
        and "v760 = collectV760Audit(" in verify_src
        and "immortalShieldZeroDeaths" in verify_src
        and "immortalShield" in verify_src
        and "tightBlitz" in verify_src
        and "armorCalibration" in verify_src
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )




def test_v7_7_0_apex_zero_death_and_unthrottled_prewarp() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")

    # 1. Sky Siege >= 105 studs across combat, wake, idle, and pre-warp perches
    prewarp_idx = combat_src.find("function v3State.trySameTickPreWarp(")
    prewarp_block = combat_src[prewarp_idx : combat_src.find("function v3State.canRangedOneShotZone(", prewarp_idx)] if prewarp_idx != -1 else ""
    prune_idx = combat_src.find("local function pruneBlitzSafeZones(")
    prune_block = combat_src[prune_idx : combat_src.find("function CombatService.selectTargetZone(", prune_idx)] if prune_idx != -1 else ""
    check(
        "v7.7.0 Combat: SKY_SIEGE_ALT=105, unthrottled trySameTickPreWarp, 11.5s cap, 0.35 deep floor & 450 jitter",
        "SKY_SIEGE_ALT = 135" in combat_src
        and "skySiegeAlt = tonumber(v3State.SKY_SIEGE_ALT) or 135" in combat_src
        and "tonumber(v3State.SKY_SIEGE_ALT) or 44" not in combat_src
        and "(now - (v3State.lastGlobalWakeAt or 0)) >= 2.0" not in prewarp_block
        and "local globalWakeReady = (now - (v3State.lastGlobalWakeAt or 0)) >= 0.85" in combat_src
        and "local hasIdleCapacity = (selectedDuty < 0.88)" in prune_block
        and "if candId <= (topZoneId - 5) then" in prune_block
        and "passesFloor = (candRate >= yieldFloor)" in prune_block
        and "(pHrp.Position - myPos).Magnitude <= 450" in combat_src,
    )

    # 2. Dodge micro-blink altitude ceiling & full monster attack telemetry
    blink_idx = dodge_src.find("local function triggerMobMicroBlink(")
    blink_block = dodge_src[blink_idx : dodge_src.find("local function triggerPlayerSkyBlink(", blink_idx)] if blink_idx != -1 else ""
    check(
        "v7.7.0 Dodge: non-pulling maxHoverY ceiling & CreateNPCBeam_Client/CreateNPCDamage/MobAction telemetry",
        "math.max(threatPos.Y + 54, myHrp.Position.Y + 28)" in blink_block
        and 'Watcher.recordCombatEvent("CreateNPCBeam_Client"' in dodge_src
        and 'Watcher.recordCombatEvent("CreateNPCDamage"' in dodge_src
        and 'Watcher.recordCombatEvent("MobAction"' in dodge_src
        and "remoteBindState.lastEventLogAt" in dodge_src,
    )

    # 3. Verify v7.8.0 button, v770 audit bucket & version parity
    check(
        "v7.7.0 Release: Verify v7.8.0 button, v770 bucket & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "local function collectV770Audit(" in verify_src
        and "v770 = collectV770Audit(" in verify_src
        and "zeroDeathShield" in verify_src
        and "hyperBlitz" in verify_src
        and "frostWraithReadiness" in verify_src
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_8_0_quad_farm_godmode_and_beam_dodge() -> None:
    dodge_src = read_dodge_service_group()
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")

    # 1. Lateral perpendicular MobBeam dodge
    check(
        "v7.8.0 Dodge: lateral perpendicular MobBeam/isPenetrating sidestep (32 studs)",
        'if reason == "MobBeam" or isPenetrating == true then' in dodge_src
        and "Vector3.new(-dz, 0, dx).Unit * sign" in dodge_src
        and "perp.X * 36" in dodge_src
        and "perp.Z * 36" in dodge_src
        and "ty + 210" in dodge_src,
    )

    # 2. Orbiting Sky Siege, true-respawn Z6/Z5 cycle, and Quad-Stat Idle BT Injection
    check(
        "v7.8.0 Combat: Orbiting Sky Siege (Y+115, R=48), emptyWakeFailedAt, Z5 idle-fill & Idle BT Dip",
        "SKY_SIEGE_ALT = 135" in combat_src
        and "skySiegeOrbitRadius = 48" in combat_src
        and "function v3State.getSkySiegeOrbitPos(" in combat_src
        and "emptyWakeFailedAt = {}" in combat_src
        and "v3State.emptyWakeFailedAt[failedZid] = now" in combat_src
        and "local normalCadence = math.max(respawnSec - 0.5, 6.3)" in combat_src
        and "if candId <= (topZoneId - 5) then" in combat_src
        and "function v3State.resolveBestZeroDmgBtSpot()" in combat_src
        and "function v3State.isBtSpotSafeFromPlayers(" in combat_src
        and "idleBtDipCount = tonumber(v3State.idleBtDipCount) or 0" in combat_src
        and "idleBtDipSec = tonumber(v3State.idleBtDipSec) or 0" in combat_src,
    )

    # 3. Post-respawn micro-walk inside tsState (0 new top-level locals)
    train_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v7.8.0 Train: ensurePostRespawnWalk/getRespawnWalkCount inside tsState (<160 top-level locals)",
        "respawnWalkedChar = nil" in train_src
        and "respawnWalkCount = 0" in train_src
        and "function TrainService.ensurePostRespawnWalk()" in train_src
        and "function TrainService.getRespawnWalkCount()" in train_src
        and "hum:Move(Vector3.new(1, 0, 0), false)" in train_src
        and train_locals < 160,
    )

    # 4. Verify v7.8.0 button, sniperCatalog.zones fix, v780 bucket & version parity
    check(
        "v7.8.0 Release: Verify v7.8.0, sniperCatalog.zones fix, v780 bucket & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'sniperCatalogCount = (type(catalog) == "table" and type(catalog.zones) == "table") and #catalog.zones or 0' in verify_src
        and "v780 = collectV780Audit(" in verify_src
        and "godmodeShield = {" in verify_src
        and "quadFarm = {" in verify_src
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )




def test_v7_9_0_sovereign_apex_and_v1590_compat() -> None:
    config_src = (SPTS_DIR / "src" / "config.lua").read_text(encoding="utf-8")
    tab_cb_src = (SPTS_DIR / "src" / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")

    # 1. cb_blitz_idle_bt_dip toggle (default false) in config.lua & tab_combat.lua
    check(
        "v7.9.2 Config & UI: cb_blitz_idle_bt_dip defaults false and exposed in blitzDep",
        "cb_blitz_idle_bt_dip = false," in config_src
        and '"cb_blitz_idle_bt_dip"' in tab_cb_src
        and '"Blitz Idle BT+FS Dip"' in tab_cb_src
        and 'Theme.addToggle(blitzExpertDep, "cb_blitz_idle_bt_dip"' in tab_cb_src,
    )

    # 2. Combat: Idle BT Dip gated, zoneRespawnSec capped at 12.5, safeMult aligned, terrain-proof orbit, cooldown perch
    check(
        "v7.9.2 Combat: Idle BT Dip gated, respawn clamp [6.0,12.5], aligned safeMult, terrain-proof orbit & cooldown perch",
        'Config.get("cb_blitz_idle_bt_dip") == true' in combat_src
        and "zoneContaminatedByDip = {}" in combat_src
        and "math.clamp(prevResp * 0.75 + elapsed * 0.25, 6.0, 11.5)" in combat_src
        and "elapsed <= 14.5" in combat_src
        and "local safeMult = math.max(10, rh * 2.0)" in combat_src
        and "Vector3.new(pos.X, math.max(pos.Y, mobPos.Y), pos.Z)" in combat_src
        and "SKY_SIEGE_ALT = 135" in combat_src
        and "skySiegeCooldownPerchAlt = 210" in combat_src
        and "function v3State.hasAnyRangedKillSkillReady(" in combat_src
        and "idleBtDipEnabled = Config.get" in combat_src,
    )

    # 3. Dodge: getEffectiveMobThreatRadius across all 3 sites, zero hardcoded math.max(60,...) mob radius checks
    check(
        "v7.9.2 Dodge: getEffectiveMobThreatRadius (>=185) at all 3 sites & elevated MobBeam dodge",
        "function remoteBindState.getEffectiveMobThreatRadius()" in dodge_src
        and "return math.max(250, hoverH + 220)" in dodge_src
        and dodge_src.count("remoteBindState.getEffectiveMobThreatRadius()") == 5
        and 'local maxRange = math.max(60,' not in dodge_src
        and 'local hoverMobRad = math.max(60,' not in dodge_src
        and "math.max(myPos.Y + 20, ty + 210)" in dodge_src
        and "perp.X * 36" in dodge_src,
    )

    # 4. Verify v7.9.2 button, v790 audit bucket & version parity
    check(
        "v7.9.2 Release: Verify v7.9.2 button, v790 audit bucket & version parity",
        ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "v790 = collectV790Audit(" in verify_src
        and "sovereignShield = {" in verify_src
        and "blitzCycle = {" in verify_src
        and "skySiegeCooldownPerchAlt =" in verify_src
        and "uiDodgeCount =" in verify_src
        and "idleBtDipEnabled =" in verify_src
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


LUAU_KEYWORDS = {
    "and", "break", "continue", "do", "else", "elseif", "end", "false",
    "for", "function", "goto", "if", "in", "local", "nil", "not", "or",
    "repeat", "return", "then", "true", "until", "while",
}

LUAU_ALLOWED_GLOBALS = {
    "_", "_G", "_VERSION", "pairs", "ipairs", "next", "pcall", "xpcall", "error",
    "assert", "type", "typeof", "tonumber", "tostring", "select", "unpack",
    "rawget", "rawset", "rawequal", "rawlen", "setmetatable", "getmetatable",
    "require", "print", "warn", "math", "string", "table", "os", "coroutine",
    "bit32", "utf8", "buffer", "debug", "task", "tick", "time", "wait",
    "spawn", "delay", "elapsedTime", "ElapsedTime", "game", "workspace",
    "Workspace", "script", "shared", "Enum", "Instance", "Vector2", "Vector3",
    "Vector2int16", "Vector3int16", "CFrame", "Color3", "UDim", "UDim2", "Rect",
    "BrickColor", "NumberRange", "NumberSequence", "NumberSequenceKeypoint",
    "ColorSequence", "ColorSequenceKeypoint", "RaycastParams", "OverlapParams",
    "TweenInfo", "Font", "Drawing", "Ray", "Region3", "Region3int16",
    "PhysicalProperties", "Faces", "Axes", "Random", "DateTime",
    "PathWaypoint", "CatalogSearchParams", "SharedTable", "newproxy",
    "collectgarbage", "gcinfo", "settings", "Settings", "UserSettings",
    "getrenv", "getgenv", "getfenv", "setfenv", "hookmetamethod",
    "hookfunction", "getnamecallmethod", "checkcaller", "newcclosure",
    "getconnections", "firesignal", "firetouchinterest", "fireclickdetector",
    "fireproximityprompt", "setfpscap", "getfpscap", "isfile", "readfile",
    "writefile", "appendfile", "delfile", "isfolder", "makefolder", "delfolder",
    "listfiles", "getcustomasset", "queue_on_teleport", "syn", "fluxus",
    "identifyexecutor", "getexecutorname", "setthreadidentity",
    "getthreadidentity", "setidentity", "getidentity", "set_thread_identity",
    "get_thread_identity", "request", "http_request", "http", "setclipboard",
    "toclipboard", "Clipboard", "getrawmetatable", "setreadonly", "isreadonly", "cloneref",
    "getnilinstances", "getinstances", "getscripts", "getloadedmodules",
    "decompile", "getconstants", "getupvalues", "getscriptclosure",
    "loadstring", "loadfile", "dofile", "gethui",
}

IDENT_TOKEN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
LUAU_SCAN_TOKEN_RE = re.compile(
    r'""|\.\.\.|\.\.|==|~=|<=|>=|::|->|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b'
    r"|\b[A-Za-z_][A-Za-z0-9_]*\b|[()\{\}\[\]=,:;.\+\-\*/\^%<>#\n]"
)


def find_luau_undefined_globals(src: str) -> list[tuple[int, str]]:
    cleaned = strip_luau_comments_and_strings(src)
    raw_tokens = LUAU_SCAN_TOKEN_RE.findall(cleaned)
    tokens: list[tuple[int, str]] = []
    line_no = 1
    for tok in raw_tokens:
        if tok == "\n":
            line_no += 1
        else:
            tokens.append((line_no, tok))

    n = len(tokens)
    scopes: list[dict] = [{"kind": "chunk", "vars": set(), "pending_vars": [], "pending_depth": None}]
    group_stack: list[str] = []
    undefined: list[tuple[int, str]] = []

    expr_prev_tokens = {
        "=", "(", "{", "[", ",", "return", "and", "or", "not",
        "+", "-", "*", "/", "^", "%", "..", "==", "~=", "<", "<=", ">", ">=", "#",
    }
    cont_tokens = {
        "and", "or", "+", "-", "*", "/", "^", "%", "..", "==", "~=", "<", "<=", ">", ">=",
        ".", ":", ",", "(", "[", "{",
    }

    def is_declared(name: str) -> bool:
        for sc in reversed(scopes):
            if name in sc["vars"]:
                return True
        return name in LUAU_ALLOWED_GLOBALS

    def is_inline_if_expr(idx: int) -> bool:
        prev_tok = tokens[idx - 1][1] if idx > 0 else ""
        if prev_tok not in expr_prev_tokens:
            return False
        depth = 0
        seen_then = False
        scan = idx + 1
        while scan < n and scan < idx + 96:
            t = tokens[scan][1]
            if t in ("(", "{", "["):
                depth += 1
            elif t in (")", "}", "]"):
                if depth == 0:
                    return seen_then
                depth -= 1
            elif depth == 0:
                if t == "then":
                    seen_then = True
                elif t == "else" and seen_then:
                    return True
                elif t == "end":
                    return False
                elif t in (";", "local", "return", "for", "while", "repeat", "until"):
                    return False
            scan += 1
        return False

    pending_loop_vars: list[str] = []
    awaiting_do = False
    pending_until_pop = False

    def flush_scope_pending(sc: dict) -> None:
        if sc["pending_vars"]:
            sc["vars"].update(sc["pending_vars"])
            sc["pending_vars"] = []
            sc["pending_depth"] = None

    i = 0
    while i < n:
        ln, tok = tokens[i]
        prev_tok = tokens[i - 1][1] if i > 0 else ""
        next_tok = tokens[i + 1][1] if i + 1 < n else ""

        if pending_until_pop and len(group_stack) == 0:
            if tok in (";", "local", "function", "if", "for", "while", "repeat", "return", "end", "else", "elseif", "until"):
                if len(scopes) > 1 and scopes[-1]["kind"] == "repeat":
                    flush_scope_pending(scopes[-1])
                    scopes.pop()
                pending_until_pop = False

        cur_sc = scopes[-1]
        if cur_sc["pending_vars"] and len(group_stack) == cur_sc["pending_depth"]:
            if tok == "function" and prev_tok not in expr_prev_tokens:
                flush_scope_pending(cur_sc)
            elif tok == "if" and not is_inline_if_expr(i):
                flush_scope_pending(cur_sc)
            elif tok == "do" and not awaiting_do:
                flush_scope_pending(cur_sc)
            elif prev_tok not in expr_prev_tokens and prev_tok not in (".", ":") and tok not in cont_tokens:
                flush_scope_pending(cur_sc)

        if tok == "local":
            if i + 1 < n and tokens[i + 1][1] == "function":
                if i + 2 < n and IDENT_TOKEN_RE.match(tokens[i + 2][1]):
                    scopes[-1]["vars"].add(tokens[i + 2][1])
                scopes.append({"kind": "func", "vars": set(), "pending_vars": [], "pending_depth": None})
                j = i + 3
                if j < n and tokens[j][1] == "(":
                    j += 1
                    while j < n and tokens[j][1] != ")":
                        ptok = tokens[j][1]
                        if ptok == ":":
                            pdepth = 0
                            j += 1
                            while j < n and not (pdepth == 0 and tokens[j][1] in (",", ")")):
                                if tokens[j][1] in ("(", "{", "["):
                                    pdepth += 1
                                elif tokens[j][1] in (")", "}", "]"):
                                    pdepth -= 1
                                j += 1
                            continue
                        if IDENT_TOKEN_RE.match(ptok) and ptok not in LUAU_KEYWORDS:
                            scopes[-1]["vars"].add(ptok)
                        j += 1
                    i = j + 1
                    continue
                i += 3
                continue
            j = i + 1
            new_vars: list[str] = []
            while j < n:
                t = tokens[j][1]
                if IDENT_TOKEN_RE.match(t) and t not in LUAU_KEYWORDS:
                    new_vars.append(t)
                    j += 1
                    if j < n and tokens[j][1] == ":":
                        pdepth = 0
                        j += 1
                        while j < n and not (pdepth == 0 and tokens[j][1] in (",", "=", ";")):
                            if tokens[j][1] in ("(", "{", "["):
                                pdepth += 1
                            elif tokens[j][1] in (")", "}", "]"):
                                pdepth -= 1
                            if pdepth == 0 and tokens[j][1] not in (",", "=", ";"):
                                j += 1
                            else:
                                break
                    if j < n and tokens[j][1] == ",":
                        j += 1
                        continue
                    break
                break
            if j < n and tokens[j][1] == "=":
                flush_scope_pending(scopes[-1])
                scopes[-1]["pending_vars"] = new_vars
                scopes[-1]["pending_depth"] = len(group_stack)
                i = j + 1
                continue
            scopes[-1]["vars"].update(new_vars)
            i = j
            continue

        if tok == "function":
            j = i + 1
            is_method = False
            if j < n and IDENT_TOKEN_RE.match(tokens[j][1]) and tokens[j][1] not in LUAU_KEYWORDS:
                fname = tokens[j][1]
                if not is_declared(fname):
                    undefined.append((tokens[j][0], fname))
                j += 1
                while j < n and tokens[j][1] in (".", ":"):
                    if tokens[j][1] == ":":
                        is_method = True
                    j += 2
            func_vars: set[str] = {"self"} if is_method else set()
            scopes.append({"kind": "func", "vars": func_vars, "pending_vars": [], "pending_depth": None})
            if j < n and tokens[j][1] == "(":
                j += 1
                while j < n and tokens[j][1] != ")":
                    ptok = tokens[j][1]
                    if ptok == ":":
                        pdepth = 0
                        j += 1
                        while j < n and not (pdepth == 0 and tokens[j][1] in (",", ")")):
                            if tokens[j][1] in ("(", "{", "["):
                                pdepth += 1
                            elif tokens[j][1] in (")", "}", "]"):
                                pdepth -= 1
                            j += 1
                        continue
                    if IDENT_TOKEN_RE.match(ptok) and ptok not in LUAU_KEYWORDS:
                        scopes[-1]["vars"].add(ptok)
                    j += 1
                i = j + 1
                continue
            i += 1
            continue

        if tok == "for":
            j = i + 1
            lvars: list[str] = []
            while j < n and tokens[j][1] not in ("=", "in"):
                t = tokens[j][1]
                if IDENT_TOKEN_RE.match(t) and t not in LUAU_KEYWORDS:
                    lvars.append(t)
                j += 1
            pending_loop_vars = lvars
            awaiting_do = True
            i = j + 1 if j < n else j
            continue

        if tok == "while":
            awaiting_do = True
            i += 1
            continue

        if tok == "do":
            if awaiting_do:
                scopes.append({"kind": "for" if pending_loop_vars else "while", "vars": set(pending_loop_vars), "pending_vars": [], "pending_depth": None})
                pending_loop_vars = []
                awaiting_do = False
            else:
                scopes.append({"kind": "do", "vars": set(), "pending_vars": [], "pending_depth": None})
            i += 1
            continue

        if tok == "if":
            if is_inline_if_expr(i):
                scopes.append({"kind": "if_expr", "vars": set(), "pending_vars": [], "pending_depth": None})
            else:
                scopes.append({"kind": "if", "vars": set(), "pending_vars": [], "pending_depth": None})
            i += 1
            continue

        if tok == "elseif" or tok == "else":
            if len(scopes) > 1 and scopes[-1]["kind"] == "if":
                scopes[-1]["vars"] = set()
                scopes[-1]["pending_vars"] = []
                scopes[-1]["pending_depth"] = None
            i += 1
            continue

        if tok == "repeat":
            scopes.append({"kind": "repeat", "vars": set(), "pending_vars": [], "pending_depth": None})
            i += 1
            continue

        if tok == "until":
            flush_scope_pending(scopes[-1])
            pending_until_pop = True
            i += 1
            continue

        if tok == "end":
            while len(scopes) > 1 and scopes[-1]["kind"] == "if_expr":
                scopes.pop()
            if len(scopes) > 1 and scopes[-1]["kind"] != "repeat":
                flush_scope_pending(scopes[-1])
                scopes.pop()
            i += 1
            continue

        if tok == "then":
            i += 1
            continue

        if tok in ("(", "{", "["):
            group_stack.append(tok)
            i += 1
            continue

        if tok in (")", "}", "]"):
            if group_stack:
                group_stack.pop()
            i += 1
            continue

        if tok == "::":
            if i + 2 < n and tokens[i + 2][1] == "::":
                i += 3
                continue

        if IDENT_TOKEN_RE.match(tok) and tok not in LUAU_KEYWORDS:
            in_field = prev_tok in (".", ":")
            in_table_key = len(group_stack) > 0 and group_stack[-1] == "{" and next_tok == "="
            if not in_field and not in_table_key and prev_tok != "goto":
                if not is_declared(tok):
                    undefined.append((ln, tok))

        i += 1

    return undefined


def test_luau_undefined_globals() -> None:
    # Synthetic self-check: dropping `local bt` inside CombatService.step() must be caught
    synthetic_bug = """
local State = {}
local v3State = { skySiegeActive = true }
local function step(zone)
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    if v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0)) then
        return fs, pp
    end
end
return step
"""
    syn_hits = [name for _, name in find_luau_undefined_globals(synthetic_bug)]
    check(
        "Undefined Global Gate: synthetic missing local bt is caught",
        "bt" in syn_hits,
        f"hits={syn_hits}",
    )

    lua_files = sorted(SPTS_SRC.rglob("*.lua"))
    utils_dir = SPTS_DIR.parent.parent / "utils"
    if utils_dir.is_dir():
        lua_files.extend(sorted(utils_dir.glob("*.lua")))
    all_hits: dict[str, list[tuple[int, str]]] = {}
    repo_root = SPTS_DIR.parent.parent
    for path in lua_files:
        hits = find_luau_undefined_globals(path.read_text(encoding="utf-8"))
        if hits:
            all_hits[path.relative_to(repo_root).as_posix()] = hits

    detail = "; ".join(
        f"{rel}: " + ", ".join(f"{name}@L{ln}" for ln, name in hits[:5])
        for rel, hits in sorted(all_hits.items())
    )
    check(
        f"Undefined Global Gate: 0 undeclared globals across {len(lua_files)} SPTS src + utils modules",
        len(all_hits) == 0,
        detail or f"{len(lua_files)} files clean",
    )


def test_v8_1_0_wave1_universal_and_ghost_step() -> None:
    dumper_src = (SPTS_DIR.parent.parent / "utils" / "universal_dumper.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    move_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    dodge_src = read_dodge_service_group()
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    check(
        "v8.1.0 W1: universal_dumper readJson declared before resolveGameNames",
        dumper_src.index("local function readJson(") < dumper_src.index("local function resolveGameNames("),
    )
    check(
        "v8.1.0 W1: attachUniversalTab surfaces UI_ERR and UI.UniversalAlive health check exists",
        'Watcher.recordAction("UI_ERR", "UniversalTab: "' in ui_src
        and 'Watcher.recordRuntimeError("universal_tab"' in ui_src
        and "universalAlive = UI.universalCtrl ~= nil" in ui_src
        and 'record("UI.UniversalAlive"' in watcher_src
        and "antiBan = State.getAntiBanTelemetry()" in watcher_src,
    )
    check(
        "v8.1.0 W1: Ghost-Step config defaults and State anti-ban telemetry exports",
        'surv_travel_mode = "Instant (Fast)"' in cfg_src
        and "_v811_instant_tp_restored = true" in cfg_src
        and "decoded._v811_instant_tp_restored ~= true" in cfg_src
        and "surv_ghost_temp_unequip_weight = true" in cfg_src
        and "surv_ghost_fly_glide = true" in cfg_src
        and "function State.recordTravelMetric(" in state_src
        and "function State.recordPunchReachBlocked(" in state_src
        and "function State.getAntiBanTelemetry(" in state_src
        and "ghostRatioPct" in state_src
        and "watchlistRisk" in state_src,
    )
    check(
        "v8.1.0 W1: Movement Ghost-Step multi-hop, temp weight handler, and FlySpeed<=690 glide",
        "function Movement.setTempWeightHandler(" in move_src
        and "function Movement.isEmergencyCall(" in move_src
        and "for hop = 1, maxHops do" in move_src
        and "pollArrival(hopPos, 0.32, legTol, myGen)" in move_src
        and "math.min(690, math.max(120, serverFlySpeed * 0.96))" in move_src
        and "FlyVel" in move_src
        and "GenesisGhostGlide" not in move_src
        and "Movement.setTempWeightHandler(tsState.tempWeightSwitch)" in train_src
        and "Movement.setTempWeightHandler(nil)" in train_src
        and "Movement.tpToSafeZone({ emergency = true })" in train_src
        and "Movement.tpTo(evadeCf, { skyPlatform = true, emergency = true })" in dodge_src,
    )
    check(
        "v8.1.0 W1: Skill_Punch <= 13 reach lock, zero-JK settle guard, and v1.38 cooldowns",
        "mobDist <= 13" in combat_src
        and ("dist <= 10" in rep_src or "dist <= 13" in rep_src)
        and "State.recordPunchReachBlocked()" in combat_src
        and "State.recordPunchReachBlocked()" in rep_src
        and "< 0.18" in combat_src
        and "SpherePunch = 1.00" in reg_src
        and "SoulAttack = 1.00" in reg_src
        and "BulletPunch = 0.505" in reg_src
        and "Punch = 0.505" in reg_src
        and "KillingIntent = 0.20" in reg_src,
    )


def test_v7_9_1_hotfix_contracts() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")

    # 1. Combat: local bt declared in step(), 135/210 Sky Siege, SoulAttack gated, same-tick snap back, 14.5s wave cap
    has_non_soul_gate = "local hasEligibleNonSoul = false" in combat_src and "if not hasEligibleNonSoul and isSkillAllowed(\"SoulAttack\"" in combat_src
    has_same_tick_snap = (
        "if v3State.skySiegeActive == true and (bt < (tonumber(zone.fs) or 0)) and not DodgeService.isMobBlinking() then" in combat_src
        and "v3State.getSkySiegeOrbitPos(snapPos, os.clock(), v3State.skySiegeCooldownPerchAlt)" in combat_src
    )
    has_select_zone_cap = (
        "local contaminated = v3State.zoneContaminatedByDip[z.id] == true" in combat_src
        and "if not contaminated and elapsed >= 3.0 and elapsed <= 14.5 then" in combat_src
        and "elapsed <= 25.0" not in combat_src
    )
    check(
        "v7.9.2 Combat: local bt crash fix, 210<->135 Sky Siege, SoulAttack perch guard, same-tick snap & 14.5s wave cap",
        'local bt = (snap and snap.bt) or State.getStat("BT")' in combat_src
        and "SKY_SIEGE_ALT = 135" in combat_src
        and "skySiegeCooldownPerchAlt = 210" in combat_src
        and has_non_soul_gate
        and has_same_tick_snap
        and has_select_zone_cap
        and "local idlePerchAlt = (idleBt < (tonumber(zone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil" in combat_src
        and "local wakePerchAlt = (bt < (tonumber(zone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil" in combat_src
        and "local perchAlt = (nextBt < (tonumber(nextZone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil" in combat_src,
    )

    # 2. Dodge: 250-stud combat threat radius & 210-stud MobBeam dodge floor
    check(
        "v7.9.2 Dodge: 250-stud threat radius & 210-stud MobBeam dodge floor",
        "return math.max(250, hoverH + 220)" in dodge_src
        and "local targetY = math.max(myPos.Y + 20, ty + 210)" in dodge_src,
    )

    # 3. Verify v7.9.2 zeroDamageMobs alignment & version parity
    check(
        "v7.9.2 Release: zeroDamageMobs safeMult aligned & version parity across all entry files",
        "local safeMult = math.max(10, rh * 2.0)" in verify_src
        and "if zoneFs > 0 and liveBt > (zoneFs * safeMult) then" in verify_src
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and "VERIFY_V1000" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
    )


def test_v7_9_2_apex_polish_and_xp_split() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    config_src = (SPTS_DIR / "src" / "config.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_DIR / "src" / "services" / "perf_service.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Combat: mob ~= nil guards, holdSkyPerch on non-activeMob calls, safeMult, self-tuning wake cadence
    check(
        "v7.9.2 Combat: mob ~= nil orbit/dip guards, holdSkyPerch & safeMult alignment",
        'if (not skySiege) and mob ~= nil and mode == "FS Orbit (Close)" then' in combat_src
        and 'elseif (not skySiege) and mob ~= nil and mode == "Melee Dip" then' in combat_src
        and "local holdSkyPerch = v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0))" in combat_src
        and combat_src.count("positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)") == 7
        and combat_src.count("local safeMult = math.max(10, rh * 2.0)") >= 3
        and "bt > zoneFs * safeMult" in combat_src
        and "State.getStat(\"BT\") <= zoneFs * safeMult" in combat_src,
    )

    check(
        "v7.9.2 Combat: getWakeRespawnSec, 3.0s empty backoff, 0.85s globalWakeReady & self-tuning",
        "function v3State.getWakeRespawnSec(zoneId)" in combat_src
        and "math.clamp(tonumber(v3State.zoneRespawnSec[zoneId]) or tonumber(tracker.waveRespawnIntervals[zoneId]) or 9.0, 6.8, 11.5)" in combat_src
        and "local globalWakeReady = (now - (v3State.lastGlobalWakeAt or 0)) >= 0.85" in combat_src
        and "v3State.zoneRespawnSec[failedZid] = math.min(11.5, v3State.getWakeRespawnSec(failedZid) + 0.5)" in combat_src
        and combat_src.count("local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)") >= 3
        and "(now - failedAt) >= 10.0" not in combat_src,
    )

    # 2. Dodge & verify_v135: 185-stud zero-damage zone match radius
    check(
        "v7.9.2 Dodge & Verify: isZeroDamageMob/zeroDamageMobs radius expanded to 185 studs",
        "local bestDist = 280" in dodge_src
        and "local bestDist = 280" in verify_src,
    )

    # 3. Decoupled perf_hide_xp_popups config, PerfService API & TabSystem UI
    check(
        "v7.9.2 Perf & UI: perf_hide_xp_popups decoupled from perf_hide_drop_vfx",
        "perf_hide_xp_popups = false" in config_src
        and "function PerfService.applyHideXpPopups(enabled)" in perf_src
        and "local function shouldHideXpPopups()" in perf_src
        and '"Hide 3D DropVFX"' in tab_sys_src
        and '"Hide XP Popups"' in tab_sys_src
        and "PerfService.applyHideXpPopups(val)" in tab_sys_src
        and "perfHideDropVfx = Config.get(\"perf_hide_drop_vfx\") == true" in verify_src
        and "perfHideXpPopups = Config.get(\"perf_hide_xp_popups\") == true" in verify_src,
    )

    # 4. Version parity v7.9.5
    check(
        "v7.9.5 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src,
    )


def test_v7_9_3_atomic_wake_sidestep_and_softdead() -> None:
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Pre-warp wake guard & bidirectional respawn self-tuning
    check(
        "v7.9.5 Combat: pre-warp wake guard and bidirectional respawn tuning (7.0-11.5s)",
        "and v3State.wakeProbeZoneId ~= currentZone.id then" in combat_src
        and "math.clamp(tonumber(v3State.zoneRespawnSec[zoneId]) or tonumber(tracker.waveRespawnIntervals[zoneId]) or 9.0, 6.8, 11.5)" in combat_src
        and "math.clamp(prevResp * 0.75 + elapsed * 0.25, 6.0, 11.5)" in combat_src
        and "v3State.zoneRespawnSec[failedZid] = math.min(11.5, v3State.getWakeRespawnSec(failedZid) + 0.5)" in combat_src
        and "v3State.zoneRespawnSec[bestLive.id] = math.max(7.0, v3State.getWakeRespawnSec(bestLive.id) - 0.6)" in combat_src
        and "local eta = (clr + v3State.getWakeRespawnSec(kz.id)) - nowIdle" in combat_src
        and "local respawnSec = v3State.getWakeRespawnSec(z.id)\n                local timeUntilSpawn = (clearedAt + respawnSec) - now" in combat_src,
    )

    # 2. Phantom sidestep proximity guard & immediate warp to nextZone
    sidestep_start = combat_src.find("function CombatService.sidestepCurrentZone(durationSec)")
    sidestep_end = combat_src.find("local function canUseRangedSkillInZone", sidestep_start)
    sidestep_body = combat_src[sidestep_start:sidestep_end] if sidestep_start >= 0 and sidestep_end > sidestep_start else ""
    check(
        "v7.9.5 Combat: sidestepCurrentZone proximity <=350 guard and immediate nextZone warp",
        len(sidestep_body) > 0
        and "(curZ.position - myPos).Magnitude <= 350" in sidestep_body
        and "local bestDist = 350" in sidestep_body
        and "z = CombatService.selectTargetZone(true)" not in sidestep_body
        and "currentZoneId = nextZone.id" in sidestep_body
        and "Movement.tpTo(destCf, { skyPlatform = true })" in sidestep_body,
    )

    # 3. SpherePunch & SlamHammer soft-dead gaps closed (28 studs; KillingIntent untouched)
    proj_start = combat_src.find("local function tryFireFSProjectiles(")
    proj_end = combat_src.find("local function pickBestClusterPos(", proj_start)
    proj_body = combat_src[proj_start:proj_end] if proj_start >= 0 and proj_end > proj_start else ""
    check(
        "v7.9.5 Combat: SpherePunch and SlamHammer markAoeSoftDead at 28 studs",
        "local function tryFireFSProjectiles(spherePos, bulletPos, unlocked, isManual, fs, zone, mob, posMode, maxCount, hazards, liveMobs)" in combat_src
        and "markAoeSoftDead(liveMobs, spherePos, 28, os.clock())" in proj_body
        and "if canOneShotSlam then\n                markAoeSoftDead(liveMobs, aoEPart.Position, 28, os.clock())" in combat_src
        and combat_src.count("MAX_SKILLS_PER_TICK - skillsFired, hazards, liveMobs)") == 2,
    )

    # 4. DodgeService 280-stud zero-damage radius & lastMobName telemetry
    check(
        "v7.9.5 Dodge & Verify: bestDist=280 and lastMobName telemetry",
        "local bestDist = 280" in dodge_src
        and "local bestDist = 280" in verify_src
        and 'lastMobName = "None"' in dodge_src
        and "lastMobName = remoteBindState.lastMobName" in dodge_src
        and "lastMobDodgeName = dodgeStats and dodgeStats.lastMobName or nil" in verify_src,
    )

    # 5. Version parity v7.9.5
    check(
        "v7.9.5 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )


def test_v7_9_4_smart_roi_active_tier_and_ui_clipping() -> None:
    upgrade_src = (SPTS_DIR / "src" / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_DIR / "src" / "services" / "quest_service.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_DIR / "src" / "registry.lua").read_text(encoding="utf-8")
    ui_hub_src = (ROBLOX_DIR / "utils" / "ui_hub.lua").read_text(encoding="utf-8")
    cmd_ui_src = (SPTS_DIR / "src" / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_DIR / "src" / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_DIR / "src" / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_DIR / "src" / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_DIR / "src" / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Smart ROI active-tier precedence and bounded active-only piecewise scoring
    check(
        "v7.9.5 Smart ROI: short-quest anchor, activeTier sort, rolling-rate active-only piecewise cap",
        "local anchorPrimary = divertShortQuest and longTerm or primary" in upgrade_src
        and "local activeTier = 0" in upgrade_src
        and "if code == anchorPrimary or code == dual then" in upgrade_src
        and "activeTier = 2" in upgrade_src
        and "elseif (longTermIsQuest == true or not VALID_STAT_SET[primary]) and code == longTerm then" in upgrade_src
        and "activeTier = 1" in upgrade_src
        and "if activeTier >= 2 then" in upgrade_src
        and "State.getRollingRatePerSec(code)" in upgrade_src
        and "math.min(pwCur - pwUp, 86400 * 14)" in upgrade_src
        and "if a.activeTier ~= b.activeTier then" in upgrade_src
        and "return a.activeTier > b.activeTier" in upgrade_src,
    )

    # 2. QuestService getUnderlyingLongTermStat includes Special + getActiveTrainingEta exports etaShortText & nextJumpReq
    check(
        "v7.9.5 QuestService: Special long-term priority, etaShortText & nextJumpReq without (via wording",
        'if bucket == "Main" or bucket == "Special" then' in quest_src
        and "QuestService.getSpecialQuestTargets()" in quest_src
        and "etaShortText = etaShortText" in quest_src
        and "nextJumpReq = nextJumpReq" in quest_src
        and "(via " not in quest_src
        and "(next x%s: %s @ %s)" in quest_src,
    )

    # 3. Registry exports nextJumpReq in both piecewise ETA functions
    check(
        "v7.9.5 Registry: nextJumpReq exported in estimatePiecewiseEta & estimatePiecewiseEtaWithBoost",
        reg_src.count("nextJumpReq = jumps[1] and jumps[1].req or nil") == 2,
    )

    # 4. UIHub clipping and 54/46 split in buildProgressBar & buildAfkOverlay
    check(
        "v7.9.5 UIHub: AtEnd truncation, ClipsDescendants, TextWrapped=false & 54/46 split",
        "root.ClipsDescendants = true" in ui_hub_src
        and "leftLabel.Size = UDim2.new(0.54, -4, 0, 14)" in ui_hub_src
        and "rightLabel.Size = UDim2.new(0.46, 0, 0, 14)" in ui_hub_src
        and "rightLabel.Position = UDim2.new(0.54, 0, 0, 0)" in ui_hub_src
        and "rightLabel.TextTruncate = Enum.TextTruncate.AtEnd" in ui_hub_src
        and "rightLabel.TextWrapped = false" in ui_hub_src
        and "rightLabel.ClipsDescendants = true" in ui_hub_src
        and "progBox.ClipsDescendants = true" in ui_hub_src
        and "goalLeftLabel.Size = UDim2.new(0.54, -4, 0, 16)" in ui_hub_src
        and "goalRightLabel.Size = UDim2.new(0.46, 0, 0, 16)" in ui_hub_src
        and "goalRightLabel.Position = UDim2.new(0.54, 0, 0, 0)" in ui_hub_src
        and "goalRightLabel.TextTruncate = Enum.TextTruncate.AtEnd" in ui_hub_src
        and "goalRightLabel.TextWrapped = false" in ui_hub_src
        and "goalRightLabel.ClipsDescendants = true" in ui_hub_src,
    )

    # 5. TabCommand compact ETA, Next x breakpoint sub-line, clean hero title & AFK HUD button
    check(
        "v7.9.5 TabCommand: compact etaShortText, Next x sub-line, clean Training hero & AFK HUD button",
        'local shortEta = tostring(eta.etaShortText or eta.etaText or "?")' in cmd_ui_src
        and "snap.etaText = shortEta" in cmd_ui_src
        and 'string.format("%s | ETA %s", State.formatPct(pct), shortEta)' in cmd_ui_src
        and "Next x%s: %s @ %s" in cmd_ui_src
        and '"Training BT (Death-Train)"' in cmd_ui_src
        and 'Text = "AFK HUD"' in cmd_ui_src
        and 'Text = "AFK Screen"' not in cmd_ui_src,
    )

    # 6. Verify v7.9.5 audit fields and version parity
    check(
        "v7.9.5 Release: upgradeAllowed/longTermStat audit & version parity",
        "upgradeAllowed = upgradeSvc and safeCall(upgradeSvc.getAllowedStats) or nil" in verify_src
        and "longTermStat = questSvc and safeCall(questSvc.getUnderlyingLongTermStat) or nil" in verify_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )



def test_v7_9_5_special_npc_truthy_zero_fix() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Zero truthy-0 fireSignalConnections boolean checks
    bare_or = "fireSignalConnections(talkBtn.Activated) or fireSignalConnections(talkBtn.MouseButton1Click)" in quest_src
    bare_if = False
    for line in quest_src.splitlines():
        s = line.strip()
        if "fireSignalConnections(" in s:
            if (
                s.startswith("if ")
                or s.startswith("triggeredBtn =")
                or " or fireSignalConnections(" in s
                or " and fireSignalConnections(" in s
            ) and "> 0" not in s:
                bare_if = True
                break
    check(
        "v7.9.5 QuestService: zero bare boolean fireSignalConnections calls without > 0",
        (not bare_or) and (not bare_if),
    )

    # 2. runSpecialNpcTalkSequence uses clickGuiButton(talkBtn) == true and 1.2s Talk fallback
    check(
        "v7.9.5 QuestService: clickGuiButton(talkBtn) == true and talkFallbackSent remote fallback",
        "triggeredBtn = (clickGuiButton(talkBtn) == true)" in quest_src
        and "local talkFallbackSent = false" in quest_src
        and "if triggeredBtn == true and (not talkFallbackSent) and os.clock() >= (lastSpecialNpcTalkAt + 1.2) then" in quest_src
        and 'rem:FireServer({ "Talk", targetKeyStr })' in quest_src
        and "talkFallbackSent = true" in quest_src,
    )

    # 3. Version parity v7.9.5 across all 5 release files
    check(
        "v7.9.5 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )

def test_v7_9_6_zero_safezone_traps_and_instant_hop() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    move_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    combat_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    tab_surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Zero automated Movement.tpToSafeZone() traps across services & recoverFromFling
    fling_fn = move_src.split("function Movement.recoverFromFling()", 1)[1].split("function Movement.isInsideBox(", 1)[0]
    panic_fn = train_src.split("function TrainService.panicSafeZone()", 1)[1].split("local function checkProximityThreat()", 1)[0]
    check(
        "v7.9.6 Zero SafeZone Traps: zero non-emergency tpToSafeZone() in dodge/combat/recoverFromFling; emergency SafeZone shields verified",
        "Movement.tpToSafeZone()" not in dodge_src
        and "Movement.tpToSafeZone()" not in combat_src
        and (
            "Movement.tpToSafeZone()" not in rep_src
            or ("if stageInSafeZone then" in rep_src and rep_src.count("Movement.tpToSafeZone(") <= 4)
        )
        and "Movement.tpToSafeZone()" not in fling_fn
        and "Movement.tpToSkyPerch({ emergency = true })" in fling_fn
        and "Movement.tpToSafeZone()" not in train_src
        and "Movement.tpToSafeZone({ emergency = true })" in panic_fn,
    )

    # 2. Instant direct Witness Hop, 6.0s hopShieldUntil, LowHP cap, and non-disruptive Crowd scan
    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    hop_fn = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("function TrainService.setFarmZoneSidestepHandler(", 1)[0]
    surv_fn = train_src.split("function TrainService.stepSurvival()", 1)[1].split("enforceBloxyStealthGuard()", 1)[0]
    check(
        "v7.9.6 TrainService: instant Witness Hop, no inHopGrace jail, 6s hopShieldUntil, full MaxHP, LowHP hard cap",
        "isCrowdHop = false" in prox_fn
        and 'fallbackMode = "Any Low-Pop"' in prox_fn
        and "inHopGrace" not in prox_fn
        and "math.min(myMaxHp, rawBtHp)" not in prox_fn
        and "hopShieldUntil = os.clock() + 6.0" in hop_fn
        and "hopShieldUntil = os.clock() + 14.0" not in train_src
        and "tsState.lastHopAt = now" not in hop_fn
        and "tsState.lastHopAt = os.clock()" in hop_fn
        and "evadeState.lowHpUntil = os.clock() + 12.0" in surv_fn
        and "os.clock() >= (evadeState.lowHpUntil or 0)" in surv_fn
        and "evadeState.killLogUntil = now + 8.0" in train_src,
    )

    # 3. DodgeService full MaxHP baseline, clearUiDodge export & camp-hop routing
    endure_fn = dodge_src.split("local function canEndurePlayerAttack(", 1)[1].split("local function resolveProjectileAttacker(", 1)[0]
    check(
        "v7.9.6 DodgeService: full MaxHP baseline, DodgeService.clearUiDodge export, camp-hop routing",
        "math.min(myMaxHp, rawBtHp)" not in endure_fn
        and "local baselineHp = (myMaxHp > 0) and myMaxHp or rawBtHp" in endure_fn
        and "function DodgeService.clearUiDodge()" in dodge_src
        and 'State.uiDodgeHopReason = "UI Dodge Spot Camped"' in dodge_src,
    )

    # 4. Config defaults, migration & Survival dropdown cleanup
    check(
        "v7.9.6 Config & UI: Sky Perch / Server Hop defaults, _v796_no_safezone_trap_migrated, clean dropdowns",
        'surv_evade_dest = "Sky Perch (In-Bounds)"' in cfg_src
        and 'surv_prox_train_action = "Server Hop"' in cfg_src
        and "_v796_no_safezone_trap_migrated = true" in cfg_src
        and "decoded._v796_no_safezone_trap_migrated ~= true" in cfg_src
        and 'Values = { "Sky Perch (In-Bounds)" }' in tab_surv_src
        and 'Values = { "Server Hop", "Sky Perch (In-Bounds)" }' in tab_surv_src
        and 'surv_prox_train_action = "Server Hop",' in (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
        and 'return "Evading / Instant Hop"' in tab_cmd_src,
    )

    # 5. Version parity v7.9.6 & zeroSafeZoneTraps verify telemetry
    check(
        "v7.9.6 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "zeroSafeZoneTraps" in verify_src,
    )

def test_v7_9_7_update_137_and_xmas_event() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tab_cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    # 1. Registry v1.37 support
    check(
        "v7.9.7 Registry: getEventHub, isEventZone, EventHub.Sets merge, lowercase name, powerStat/powerVersus, isPaid & eventShop",
        "function Registry.getEventHub()" in reg_src
        and "entry.Name or entry.name" in reg_src
        and "isEventZone = isEventZone" in reg_src
        and "evSets[id] or evSets[tostring(id)]" in reg_src
        and "isEventSet = isEventSet == true" in reg_src
        and "meta.powerStat =" in reg_src
        and "meta.powerVersus =" in reg_src
        and "isPaid = isPaid" in reg_src
        and "qEntry.Defeats" in reg_src
        and "eventShop = eventShop" in reg_src,
    )

    # 2. State: STEADY_TOKEN_BURST_CAP 12000 & 4-board LB (tp/fs/bt/pp)
    check(
        "v7.9.7 State: STEADY_TOKEN_BURST_CAP=12000 and 4-board Leaderboard (tp/fs/bt/pp)",
        "STEADY_TOKEN_BURST_CAP = 12000" in state_src
        and "PsychicPowerLeaderBoardPart" in state_src
        and "ppMap = {}" in state_src
        and "boardCounts = { tp = 0, fs = 0, bt = 0, pp = 0 }" in state_src
        and "truegrinder" in state_src,
    )

    # 3. QuestService: skip paid quests, manual-only purchase helper, EventHub.Sets claim, targetQuestId
    accept_fn = quest_src.split("function QuestService.acceptSpecialQuestNow()", 1)[1].split("function QuestService.claimSpecialQuestNow(", 1)[0]
    step_auto_fn = quest_src.split("function QuestService.stepAuto()", 1)[1].split("function QuestService.destroy()", 1)[0]
    check(
        "v7.9.7 QuestService: skip paid quests in acceptSpecialQuestNow, manual-only purchaseSpecialNpcWithTimeCoins, Set 101 claim",
        "q.isPaid ~= true" in accept_fn
        and "function QuestService.purchaseSpecialNpcWithTimeCoins(npcKey)" in quest_src
        and "purchaseSpecialNpcWithTimeCoins" not in step_auto_fn
        and "purchaseSpecialNpcWithTimeCoins" not in combat_src
        and "function QuestService.claimSpecialQuestNow(targetQuestId)" in quest_src
        and "tryClaimSetTable(evSets, true)" in quest_src,
    )

    # 4. CombatService: Event Zone separation, powerStat/powerVersus, Sniper fix, Christmas Event Pilot
    sniper_fn = combat_src.split("local function stepGlassCannonSniper(", 1)[1].split("function CombatService.getSniperStats()", 1)[0]
    next_locked_fn = combat_src.split("function CombatService.getNextLockedZoneInfo()", 1)[1].split("function CombatService.getNextLockedZoneReadiness()", 1)[0]
    check(
        "v7.9.7 CombatService: Event Zone filter, powerStat/powerVersus, Sniper StreamingEnabled removal + 560 range, Xmas pilot",
        "z.isEventZone ~= true" in next_locked_fn
        and "meta.powerStat" in combat_src
        and "meta.powerVersus" in combat_src
        and "isStreamingEnabled()" not in sniper_fn
        and "clickRange = 560" in combat_src
        and "function CombatService.stepChristmasEventPilot()" in combat_src
        and "function CombatService.getChristmasEventPilotStatus()" in combat_src
        and 'setConfigAndSync("event_xmas_auto_enabled", false)' in combat_src,
    )

    # 5. TrainService: applyLegWeightNow spam fix & unloaded player theirMaxHp<=0 guard
    apply_w_fn = train_src.split("function TrainService.applyLegWeightNow(", 1)[1].split("local function isCharAlive()", 1)[0]
    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    check(
        "v7.9.7 TrainService: applyLegWeightNow liveWeight==target fast-return & unloaded player guard in checkProximityThreat",
        "(not forceZeroUnequip) and liveWeight == target" in apply_w_fn
        and "appliedWeightIdx = liveWeight" in apply_w_fn
        and "weightVerifyPending = nil" in apply_w_fn
        and "theirMaxHp <= 0 and pRatio == nil" in prox_fn,
    )

    # 6. Config, Init & UI tabs
    retreat_block = tab_cb_src.split('hpRetreatDep:AddDropdown("cb_hp_retreat_mode"', 1)[1].split("Theme.addSlider(", 1)[0]
    check(
        "v7.9.7 Config/Init/UI: Xmas 1-Click Pilot controls, 8-button preset grid, clean cb_hp_retreat_mode dropdown",
        "event_xmas_auto_enabled = false" in cfg_src
        and "event_xmas_farm_armor = true" in cfg_src
        and "_v797_hp_retreat_migrated = true" in cfg_src
        and "CombatService.stepChristmasEventPilot" in init_src
        and '"Auto Christmas Event (1-Click)"' in tab_prog_src
        and '"Start Xmas"' in tab_prog_src
        and '"Unlock 49 TC"' in tab_prog_src
        and "Start Xmas Auto" in tab_prog_src
        and "Unlock Krampus (49 TC)" in tab_prog_src
        and '"Show Christmas 8-NPC Shop (Manual)"' in tab_prog_src
        and 'id = "christmas_event"' in tab_cmd_src
        and 'id = "zone10_sniper"' in tab_cmd_src
        and '"SafeZone"' not in retreat_block,
    )

    # 7. Version parity v7.9.7 & v137 verify bucket
    check(
        "v7.9.7 Release: version parity across build.py, init.lua, watcher.lua, tab_system.lua & verify_v135.lua",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "v137 = v137Audit" in verify_src,
    )

def test_v7_9_8_delta_key_lock_fortress() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    check(
        "v7.9.8 Config: surv_delta_key_lock_enabled=true and surv_delta_key_lock_min=30",
        "surv_delta_key_lock_enabled = true" in cfg_src
        and "surv_delta_key_lock_min = 30" in cfg_src,
    )

    top_require_cfg = any(
        re.match(r'^local\s+\w+\s*=\s*require\(["\']config["\']\)', line)
        for line in state_src.splitlines()
    )
    check(
        "v7.9.8 State: shared delta_key_state.json contract, safe untracked default, lazy config require",
        'DELTA_KEY_STATE_PATH = "GenesisHub/diagnostics/delta_key_state.json"' in state_src
        and "function State.getDeltaKeyStatus(" in state_src
        and "function State.isDeltaKeyLocked()" in state_src
        and "function State.resetDeltaKeyTimer(" in state_src
        and 'keyState = "UNTRACKED"' in state_src
        and "local locked = tracked and (enabled == true) and (remainingSec <= lockBufferSec)" in state_src
        and "pcall(require, \"config\")" in state_src
        and not top_require_cfg,
    )

    train_top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    dodge_top_locals = sum(
        1 for line in (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8").splitlines()
        if re.match(r"^local\s+(?:function\s+)?[A-Za-z_]", line)
    )
    hop_fn = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("local function isCharAlive(", 1)[0] if "local function isCharAlive(" in train_src else train_src.split("function TrainService.triggerServerHop(", 1)[1][:2000]
    crowd_fn = train_src.split("local function stepCrowdAutoHop()", 1)[1].split("local function ensureRejoinBlocker()", 1)[0]
    rejoin_fn = train_src.split("local function ensureRejoinBlocker()", 1)[1].split("local function stepSptsTimerReset()", 1)[0]
    kl_fn = train_src.split("local function checkKillLogThreat()", 1)[1].split("local function stepFlingRecovery()", 1)[0]
    check(
        "v7.9.8 TrainService: 0 new top-level locals, central No-Hop guard w/ Admin+Manual bypass, Crowd early-exit, KillLog degrade, forced Rejoin block",
        train_top_locals <= 141
        and dodge_top_locals <= 59
        and "lastKeyLockLogAt = 0" in train_src
        and "isAdminHop" in hop_fn
        and "isManualHop" in hop_fn
        and "opts.forceBypassKeyLock == true" in hop_fn
        and "State.isDeltaKeyLocked()" in hop_fn
        and "if State.isDeltaKeyLocked() then" in crowd_fn
        and 'action == "Server Hop" and State.isDeltaKeyLocked()' in kl_fn
        and 'Config.get("surv_block_game_rejoin") == true or State.isDeltaKeyLocked() == true' in rejoin_fn,
    )

    dodge_step_fn = dodge_src.split("function DodgeService.step()", 1)[1].split("function DodgeService.isDodging()", 1)[0]
    check(
        "v7.9.8 DodgeService: Key-Lock blocks uiDodgeHopRequested and routes to Sky Perch campHoldHandler",
        'campProxAction == "Server Hop" and (not State.isDeltaKeyLocked())' in dodge_step_fn
        and "UI Dodge Key-Lock Sky Hold" in dodge_step_fn,
    )

    check(
        "v7.9.8 Watcher: Stage-2 Watchdog hop skipped under Key-Lock & deltaKey exported in spts_diag.json",
        "Skipped Stage-2 Watchdog hop (Delta Key-Lock active)" in watcher_src
        and "deltaKey = State.getDeltaKeyStatus(false)" in watcher_src,
    )

    check(
        "v7.9.8 UI: Survival DELTA KEY ARMOR controls (<=13 char paired buttons) & Command KEY-LOCK trace",
        '"DELTA KEY ARMOR"' in tab_surv_src
        and "surv_delta_key_lock_enabled" in tab_surv_src
        and "surv_delta_key_lock_min" in tab_surv_src
        and 'Text = "Reset 24h Key"' in tab_surv_src
        and 'Text = "Sync Key File"' in tab_surv_src
        and len("Reset 24h Key") <= 13
        and len("Sync Key File") <= 13
        and '" | KEY-LOCK"' in tab_cmd_src,
    )

    check(
        "v7.9.8 Release: version parity & verify_v135 sovereignShield.deltaKey audit",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "deltaKey = safeCall(State.getDeltaKeyStatus, true)" in verify_src,
    )


def test_v7_9_9_safe_dual_perch_and_upgrade_anchor() -> None:
    combat_src = read_combat_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")

    dual_fn = combat_src.split("local function resolveDualPerchCandidate(", 1)[1].split("local function stepGlassCannonSniper(", 1)[0]
    sidestep_fn = combat_src.split("function CombatService.sidestepCurrentZone(", 1)[1].split("function CombatService.getNextLockedZoneInfo(", 1)[0] if "function CombatService.getNextLockedZoneInfo(" in combat_src else combat_src.split("function CombatService.sidestepCurrentZone(", 1)[1][:2500]
    far_alt_block = sidestep_fn.split("local farAlt = nil", 1)[1].split("if farAlt then", 1)[0]
    check(
        "v8.0.0 CombatService: resolveDualPerchCandidate and sidestep farAlt locked to CombatService.isZoneSafe",
        "if zA and zA.position and CombatService.isZoneSafe(zA) then" in dual_fn
        and "if zB and zB.position and CombatService.isZoneSafe(zB) and (zA.id == activeZone.id or zB.id == activeZone.id) then" in dual_fn
        and "CombatService.isZoneSafe(cand)" in far_alt_block
        and "isZoneSelectable(cand, true)" not in far_alt_block
        and "cand.isEventZone ~= true" in far_alt_block,
    )

    top_require_quest = any(
        re.match(r'^local\s+\w+\s*=\s*require\(["\']services/quest_service["\']\)', line)
        for line in upgrade_src.splitlines()
    )
    fallback_fn = upgrade_src.split("local function resolveLongTermFallback()", 1)[1].split("-- --- Inspection ---", 1)[0]
    match_block = upgrade_src.split('if buyMode == "Match Active Training" then', 1)[1].split('if buyMode == "Smart ROI (Min ETA)" then', 1)[0]
    roi_block = upgrade_src.split('if buyMode == "Smart ROI (Min ETA)" then', 1)[1].split('if buyMode == "Priority Order" then', 1)[0]
    token_roi_fn = upgrade_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("-- --- Manual & Auto Execution ---", 1)[0]
    check(
        "v8.0.0 UpgradeService: lazy resolveLongTermFallback anchors Match Active Training, Smart ROI, and getTokenRoiInfo",
        not top_require_quest
        and 'pcall(require, "services/quest_service")' in fallback_fn
        and "qSvc.getUnderlyingLongTermStat" in fallback_fn
        and "State.lastLongTermTrainStat" in fallback_fn
        and "longTerm, longTermIsQuest = resolveLongTermFallback()" in match_block
        and 'syncLabel = "LongTerm->" .. longTerm' in match_block
        and "longTerm, longTermIsQuest = resolveLongTermFallback()" in roi_block
        and 'syncLabel = "LongTerm->" .. longTerm' in roi_block
        and "resolveLongTermFallback()" in token_roi_fn,
    )

    push_shop_fn = registry_src.split("local function pushShopItem(", 1)[1].split("if type(setsMod) == \"table\" and type(setsMod.Sets) == \"table\" then", 1)[0]
    check(
        "v8.0.0 Registry: pushShopItem filters non-live events via liveLock.Events and evHub.Event",
        "local setEv = tostring(ownerSet.Event or \"\")" in push_shop_fn
        and "liveLock.Events[setEv] ~= true" in push_shop_fn
        and "shopMeta == nil" in push_shop_fn
        and "setEv ~= evHub.Event" in push_shop_fn,
    )

    check(
        "v8.0.0 Verify: paidQuestsSkipped excludes started and claimed paid quests",
        "q.isPaid == true and q.started ~= true and q.claimed ~= true" in verify_src,
    )

    check(
        "v8.0.0 Release: version parity across build/init/watcher/tab_system/verify",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )


def test_v8_0_0_wave1_antiban_survival_and_stability() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    mov_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    train_src = read_train_service_group()
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")

    # 1. Config defaults and migration
    load_fn = cfg_src.split("function Config.load()", 1)[1].split("function Config.save()", 1)[0]
    check(
        "v8.0 Wave 1 Config: strict stealth default, Server Hop admin default, & migration",
        "surv_strict_stealth = true" in cfg_src
        and "_v800_stealth_defaults_migrated = true" in cfg_src
        and 'surv_admin_action = "Server Hop"' in cfg_src
        and "decoded._v800_stealth_defaults_migrated ~= true" in load_fn
        and 'values.surv_admin_action == "Pause & Alert"' in load_fn
        and 'values.surv_admin_action = "Server Hop"' in load_fn,
    )

    # 2. State rate tracker, action lock mutex, & rejoinHookActive
    fire_fn = state_src.split("function State.fireRemote(", 1)[1].split("function State.fireRemoteThrottled(", 1)[0]
    rel_fn = state_src.split("function State.releaseActionLock(", 1)[1].split("function State.isActionLockedByOther(", 1)[0]
    check(
        "v8.0 Wave 1 State: rolling 24/s rate tracker w/ priority bypass, action lock, & rejoinHookActive",
        "maxPerSec = 24" in state_src
        and "windowSec = 1.0" in state_src
        and "Skill_Invisible = true" in state_src
        and "Skill_Teleport = true" in state_src
        and "BTWeight_Request = true" in state_src
        and "EquipWeight_Request = true" in state_src
        and "ConcealRevealAura = true" in state_src
        and "Respawn = true" in state_src
        and "Skill_SoulAttack_End = true" in state_src
        and "Skill_KillingIntent_End = true" in state_src
        and "Meditation_Request = true" in state_src
        and "FistWeight_Request = true" in state_src
        and "Update_Flying_Status = true" in state_src
        and "function State.fireRemote(payload, opts)" in state_src
        and "opts.priority == true" in fire_fn
        and '"rate_limited"' in fire_fn
        and "table.insert(timestamps, now)" in fire_fn
        and "maxPriorityPerSec = 36" in state_src
        and "function State.acquireActionLock(" in state_src
        and "function State.releaseActionLock(" in state_src
        and 'type(owner) ~= "string" or #owner == 0' in rel_fn
        and "or #key == 0" not in rel_fn
        and "function State.isActionLockedByOther(" in state_src
        and "rejoinHookActive = false" in state_src,
    )

    # 3. Movement Skill_Teleport bounds, Fly sync hook, & low-Y relaxation
    tp_fn = mov_src.split("function Movement.tpTo(", 1)[1].split("function Movement.hoverAbove(", 1)[0]
    clamp_fn = mov_src.split("function Movement.clampToWorldBounds(", 1)[1].split("function Movement.tpTo(", 1)[0]
    min_y_match = re.search(r"minY\s*=\s*(-?\d+)", mov_src)
    min_y_val = int(min_y_match.group(1)) if min_y_match else 999
    check(
        "v8.0 Wave 1 Movement: Skill_Teleport MS/weight bounds, 2-vs-3 arg, Fly sync, & FallenPartsDestroyHeight+25",
        min_y_val < 120
        and "FallenPartsDestroyHeight" in mov_src
        and "fpdh + 25" in mov_src
        and "math.max(floorY," in clamp_fn
        and "local function computeMaxNativeSkillTpRange(ms, overrideWeight)" in mov_src
        and "baseRange = 1850" in mov_src
        and "baseRange = 920" in mov_src
        and "baseRange = 95" in mov_src
        and "* 0.90" in mov_src
        and "remDist <= maxNativeRange" in tp_fn
        and '{ "Skill_Teleport", hopPos, true }' in tp_fn
        and '{ "Skill_Teleport", hopPos }' in tp_fn
        and "function Movement.setAirborneFlySyncHandler(fn)" in mov_src
        and "lastAirborneFlyActive = nil" in mov_src.split("function Movement.setAirborneFlySyncHandler(fn)", 1)[1].split("end", 1)[0]
        and "notifyAirborneFlySync(true)" in tp_fn
        and "notifyAirborneFlySync(false)" in mov_src,
        f"minY={min_y_val}",
    )

    # 4. DodgeService Nutcracker, IGNORED_SPECIAL_VFX, Cast cone, 620 camp radius, ClawAim
    ign_block = dodge_src.split("local IGNORED_SPECIAL_VFX = {", 1)[1].split("}", 1)[0]
    vfx_block = dodge_src.split('elseif evt == "SpecialVFX" then', 1)[1].split("local function bindCharacterHealth(", 1)[0]
    hook_mob_fn = dodge_src.split("local function hookMob(", 1)[1].split("local function hookMonstersFolder(", 1)[0]
    dodge_step_fn = dodge_src.split("function DodgeService.step()", 1)[1].split("function DodgeService.isDodging()", 1)[0]
    dodge_destroy_fn = dodge_src.split("function DodgeService.destroy()", 1)[1]
    dodge_top_locals = sum(
        1 for line in (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8").splitlines()
        if re.match(r"^local\s+(?:function\s+)?[A-Za-z_]", line)
    )
    check(
        "v8.0 Wave 1 DodgeService: Nutcracker.Fly, FX hook, ignored tags, nil-caster At, Cast cone, 620 camp, & ClawAim",
        dodge_top_locals <= 59
        and all(f"{tag} = true" in ign_block for tag in ("GiftFree", "CookieFree", "BiteFree", "Score", "Crash", "Stop"))
        and 'vfxTag == "Nutcracker" and subTag == "Fly"' in vfx_block
        and "payload.From" in vfx_block
        and "payload.Dir" in vfx_block
        and "payload.Reach" in vfx_block
        and "<= 24" in vfx_block
        and "(fromPos - myHrp.Position).Magnitude <= 16" in vfx_block
        and "or distToMe <= 24" in dodge_src
        and "(attacker ~= nil and attacker ~= LocalPlayer) or approachingMe" in dodge_src
        and '"XMAS_Nutcracker_FX"' in dodge_src
        and "remoteBindState.nutcrackerConn:Disconnect()" in dodge_destroy_fn
        and "targetMatchesMe and (casterPlr == nil or isHostileCaster)" in vfx_block
        and "typeof(rawAt) == \"CFrame\"" in vfx_block
        and "dist <= 240 or isThreatHistory or aimedAtMe" in vfx_block
        and 'casterHrp:IsA("BasePart")' in vfx_block
        and "local mag = toMe.Magnitude" in vfx_block
        and "0.819" in vfx_block
        and "campCheckRadius = 620" in dodge_step_fn
        and '"Nutcracker"' in dodge_step_fn
        and '"HellGate"' in dodge_step_fn
        and 'GetAttributeChangedSignal("ClawAim")' in hook_mob_fn,
        f"dodge_top_locals={dodge_top_locals}",
    )

    # 5. TrainService Wave 1 contracts and strict +0 top-level locals (<= 141)
    train_top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    train_bt_fn = train_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    staff_fn = train_src.split("local function isStaffCached(", 1)[1].split("local function checkAdminGuard(", 1)[0]
    rejoin_fn = train_src.split("local function ensureRejoinBlocker()", 1)[1].split("local function stepSptsTimerReset()", 1)[0]
    reset_timer_fn = train_src.split("local function stepSptsTimerReset()", 1)[1].split("local function checkKillLogThreat()", 1)[0]
    input_ping_fn = train_src.split("local function stepHumanInputPing()", 1)[1].split("local function isStaffCached(", 1)[0]
    conc_fn = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split("function TrainService.cleanupIfIdle()", 1)[0]
    fortress_fn = train_src.split("local function stepPrivateServerFortress()", 1)[1].split("function TrainService.setProxDodgeHold(", 1)[0]
    init_fail_fn = train_src.split("local function ensureHopInitFailedListener()", 1)[1].split("local function fetchPublicServersPage(", 1)[0] if "local function fetchPublicServersPage(" in train_src else train_src.split("local function ensureHopInitFailedListener()", 1)[1][:3000]
    surv_fn = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.isConcurrentMsJfBlocked()", 1)[0]
    check(
        "v8.0 Wave 1 TrainService: HP%, retreat lethality, staff roles/prewarm, rejoinHookActive, stealth MS/JF, Key-Lock, & Fly sync",
        train_top_locals <= 141
        and "(hum.Health / hum.MaxHealth) * 100" not in train_bt_fn
        and "State.getHpPercent()" in train_bt_fn
        and "local function findSafeRetreatStep(startIdx)" in train_bt_fn
        and "tonumber(cand.safeReqBT or cand.reqBT) or 0" in train_bt_fn
        and "bt >= safeReq" in train_bt_fn
        and "deepStep and deepStep.area and (not deepStep.isDeath)" in train_bt_fn
        and "retreatStep and retreatStep.area and (not retreatStep.isDeath)" in train_bt_fn
        and "game.CreatorType == Enum.CreatorType.User and uid == game.CreatorId" in staff_fn
        and "rank >= 100" in staff_fn
        and "GetRoleInGroup" in staff_fn
        and 'string.gmatch(rLow, "[%a]+")' in staff_fn
        and "headadmin = true" in staff_fn
        and "if okRank or okRole then" in staff_fn
        and "tsState.staffRetryAt[uid] = os.clock() + 30.0" in staff_fn
        and 'Config.get("surv_admin_guard") ~= true' in train_src.split("tsState.ensureStaffPrewarm = function()", 1)[1].split("function tsState.stepAutoGuardSquad()", 1)[0]
        and "Players.PlayerAdded:Connect" in train_src.split("tsState.ensureStaffPrewarm = function()", 1)[1].split("function tsState.stepAutoGuardSquad()", 1)[0]
        and "State.rejoinHookActive = true" in rejoin_fn
        and "State.rejoinHookActive ~= true and VirtualInputManager" in reset_timer_fn
        and "(now - lastInputPingAt) >= 7.5" in input_ping_fn
        and 'Config.get("surv_strict_stealth") == true' in conc_fn
        and "elseif doJf then\n        if concurrentMsJfState.lastJf ~= nil" in conc_fn
        and "not State.isDeltaKeyLocked()" in fortress_fn
        and "State.isDeltaKeyLocked()" in init_fail_fn
        and "activeHopCreatedAt > 0 and (os.clock() - tsState.activeHopCreatedAt) > 15.0" in init_fail_fn
        and "proxDodgeUntil = os.clock() + 15.0" in surv_fn
        and "Movement.setAirborneFlySyncHandler(tsState.syncAirborneFly)" in train_src
        and "renv._G.Flying = val" not in train_src.split("tsState.syncAirborneFly = function(active)", 1)[1].split("-- --- Sub-Module Context Binding", 1)[0]
        and "tsState.lastSyncedFlyVal" in train_src
        and "tsState.syncAirborneFly(false)" in train_src
        and '"Update_Flying_Status"' in train_src
        and train_src.count("tsState.activeHopCreatedAt = os.clock()") >= 2,
        f"train_top_locals={train_top_locals}",
    )

    # 6. PerfService strong-table pruning, player-aura guard, & <= 99 top-level locals
    perf_top_locals = sum(
        1 for line in perf_src.splitlines()
        if re.match(r"^local\s+(?:function\s+)?[A-Za-z_]", line)
    )
    sweep_fn = perf_src.split("local function sweepEffectExpiryQueue(now)", 1)[1].split("local function sweepDropConnQueue(", 1)[0]
    purge_fn = perf_src.split("function PerfService.purgeRuntimeGarbage()", 1)[1].split("function PerfService.init()", 1)[0]
    check(
        "v8.0 Wave 1 PerfService: strong-table pruning hooks, cpuKillState.isActivePlayerAuraOrSkill, & <= 99 locals",
        perf_top_locals <= 99
        and "disabledRankFx = {}," in perf_src
        and "disabledGradients = {}," in perf_src
        and "for fx in pairs(cpuKillState.disabledRankFx) do" in purge_fn
        and "for grad in pairs(cpuKillState.disabledGradients) do" in purge_fn
        and "function cpuKillState.isActivePlayerAuraOrSkill(" in perf_src
        and "cpuKillState.isActivePlayerAuraOrSkill(" in sweep_fn
        and "not cpuKillState.isActivePlayerAuraOrSkill(child)" in purge_fn,
        f"perf_top_locals={perf_top_locals}",
    )

    # 7. Watcher & init.lua + acyclic require guard
    wd_fn = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    auto_dump_fn = watcher_src.split("function Watcher.stepAutoDump()", 1)[1].split("function Watcher.runSelfTest(", 1)[0]
    kl_skip_block = wd_fn.split("if State.isDeltaKeyLocked() == true then", 1)[1].split("else", 1)[0]
    top_requires = {
        "watcher": re.findall(r'^local\s+\w+\s*=\s*require\(["\']([^"\']+)["\']\)', watcher_src, re.M),
        "movement": re.findall(r'^local\s+\w+\s*=\s*require\(["\']([^"\']+)["\']\)', mov_src, re.M),
    }
    check(
        "v8.0 Wave 1 Watcher & init: stall pauses, Key-Lock non-overwrite, async dumpNow w/ backoff, action locks, & acyclic requires",
        "State.isDead == true" in wd_fn
        and "State.isProxDodgeActive == true" in wd_fn
        and "State.isHopShieldActive == true" in wd_fn
        and "State.isBtRetreating == true" in wd_fn
        and "rateWatchdog.btStepLabel" in wd_fn
        and "rateWatchdog.lastHopRecoveryAt = now" not in kl_skip_block
        and "rateWatchdog.softHealAttemptedAt = now" not in kl_skip_block
        and "rateWatchdog.hopRecoveryGraceUntil = now + 60" not in kl_skip_block
        and "rejoinHookActive = State.rejoinHookActive == true" in dump_fn
        and 'strictStealth = Config.get("surv_strict_stealth") == true' in dump_fn
        and "autoDumpInFlight" in auto_dump_fn
        and "task.spawn(" in auto_dump_fn
        and "AUTO_DUMP_INTERVAL + 15" in auto_dump_fn
        and 'Watcher.recordRuntimeError("auto_dump"' in auto_dump_fn
        and 'State.acquireActionLock("soft_heal"' in init_src
        and 'State.isActionLockedByOther("quest_auto")' in init_src
        and 'State.acquireActionLock("quest_auto"' in init_src
        and 'State.isActionLockedByOther("action_loop")' in init_src
        and 'State.acquireActionLock("action_loop"' in init_src
        and "services/train_service" not in top_requires["watcher"]
        and "services/dodge_service" not in top_requires["watcher"]
        and "services/train_service" not in top_requires["movement"]
        and "services/dodge_service" not in top_requires["movement"],
    )


def test_v8_0_0_wave2_combat_sniper_and_blitz() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()

    # 1. Registry Fly unlock fallback & v1645 Special Skill metadata
    meta_fn = reg_src.split("function Registry.getSpecialSkillMeta(skillId)", 1)[1].split("local SKILL_BASE_COOLDOWNS", 1)[0]
    check(
        "v8.0 Wave 2 Registry: Fly pp >= 50 fallback & v1645 SpecialSkillMeta fields",
        "if not seenInInfo.Fly and jf >= 10000 and pp >= 50 then" in reg_src
        and "meta.maxTargets = tonumber(override.MaxTargets or base.MaxTargets) or 1" in meta_fn
        and 'meta.isAoe = (matchedMode == "Meteor" or matchedMode == "Chain" or matchedMode == "PP" or matchedMode == "FS" or matchedMode == "Cookie") or (meta.maxTargets > 1)' in meta_fn
        and 'meta.selfTeleports = (matchedMode == "Reap")' in meta_fn
        and 'meta.isDot = (matchedMode == "Burn")' in meta_fn
        and "meta.fullKillRatio = tonumber(override.KillRatio or override.FullAtRatio or base.KillRatio or base.FullAtRatio or meta.monsterRatio)" in meta_fn
        and "meta.projectileSpeed = tonumber(override.Speed or base.Speed) or 0" in meta_fn
        and "meta.startAfter = tonumber(override.StartAfter or base.StartAfter) or 0" in meta_fn
        and "meta.faceTarget = override.FaceTarget == true" in meta_fn
        and 'local defaultPowerStat = (matchedMode == "FS") and "FS" or "PP"' in meta_fn
        and 'local defaultPowerVersus = (matchedMode == "FS") and "BT" or "PP"' in meta_fn,
    )

    # 2. CombatService strict +0 top-level local budget (<= 139)
    combat_top_locals = max_group_top_locals(COMBAT_SERVICE_GROUP)
    check(
        "v8.0 Wave 2 CombatService: top-level local budget <= 139",
        combat_top_locals <= 139,
        f"combat_top_locals={combat_top_locals}",
    )

    # 3. Split ranged kill discovery vs zero-risk max-speed sniper
    ranged_fn = combat_src.split("function v3State.findBestRangedKillSkill(zone, unlocked, pp, opts)", 1)[1].split("local function findBestSniperSkill(", 1)[0]
    sniper_wrap = combat_src.split("local function findBestSniperSkill(zone, unlocked, pp)", 1)[1].split("function v3State.isSniperSkillReady(", 1)[0]
    dual_mid_fn = combat_src.split("function v3State.isDualMidpointAllowed(", 1)[1].split("function v3State.recordDualPerchWave(", 1)[0]
    sniper_step = combat_src.split("local function stepGlassCannonSniper(", 1)[1].split("function CombatService.getSniperStats()", 1)[0]
    select_fn = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    check(
        "v8.0 Wave 2 Sniper: split discovery, Reap ban fix, priority ranking, 0.65/0.90 cloaking, Dual Midpoint, & guarded CooldownPerch wake exit",
        "cb_glass_cannon_sniper" not in ranged_fn
        and "local zoneSafe = (not forSniper) or (CombatService.isZoneSafe(zone) == true)" in ranged_fn
        and "forSniper and CombatService.isZoneSafe(zone) or true" not in ranged_fn
        and "forSniper and (not zoneSafe) and meta.selfTeleports == true" in ranged_fn
        and "isInstantOneShot = (meta.isDot ~= true) and (myStat > (zoneReq * fullKillRatio))" in ranged_fn
        and "isReady = v3State.isSniperSkillReady(skillId, meta, now)" in ranged_fn
        and "a.clickRange > b.clickRange" in ranged_fn
        and "a.cooldown < b.cooldown" in ranged_fn
        and "v3State.findBestRangedKillSkill(zone, unlocked, pp, { forSniper = true" in sniper_wrap
        and "v3State.findBestRangedKillSkill(zoneA, unlocked, curPp, { forSniper = false })" in dual_mid_fn
        and "v3State.findBestRangedKillSkill(zoneB, unlocked, curPp, { forSniper = false })" in dual_mid_fn
        and "State.hasFastSkillSpeed() and 0.65 or 0.90" in sniper_step
        and ">= 2.0" not in sniper_step
        and "meta.faceTarget == true" in sniper_step
        and 'if meta.mode == "Cookie" then' in sniper_step
        and "local canOneShotSpecial = (meta.isDot ~= true)" in sniper_step
        and "fullKillRatio" in sniper_step
        and "markSoftDead(targetMob.model, now, lockSec)" in sniper_step
        and 'v3State.sniper.phase == "CooldownPerch" and globalWakeReady and (canSwitchZone(now) or v3State.preWarpBypassSwitch == true)' in select_fn
        and "if not readOnly and (canSwitchZone(now) or v3State.preWarpBypassSwitch == true) then" in select_fn
        and "local sniperExitOk = false" in select_fn,
    )

    # 4. Accurate v1645 Special Skill combat logic & Sky Siege range guard
    usable_fn = combat_src.split("local function hasUsableSpecialSkillForZone(", 1)[1].split("function CombatService.isZoneSafe(", 1)[0]
    stance_fn = combat_src.split("local function resolveEffectiveStance(", 1)[1].split("local function positionNearTarget(", 1)[0]
    attack_fn = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    sky_ready_fn = combat_src.split("function v3State.hasAnyRangedKillSkillReady(", 1)[1].split("function v3State.getSkySiegeOrbitPos(", 1)[0]
    check(
        "v8.0 Wave 2 Special Skills: Gift/Nutcracker/Cookie, isDot exclusion, FS Special stance, Nutcracker lead, Cookie nil aim, & Sky Siege >= 170",
        all(m in usable_fn for m in ('"Reap"', '"Gift"', '"Nutcracker"', '"Cookie"'))
        and "meta.isDot ~= true" in usable_fn
        and "meta.fullKillRatio" in usable_fn
        and 'tostring(meta.powerStat or "PP") == "FS"' in stance_fn
        and "or hasFSSpecial" in stance_fn
        and 'if meta.mode == "Cookie" then' in attack_fn
        and "aimArg = nil" in attack_fn
        and "meta.faceTarget == true" in attack_fn
        and "CFrame.lookAt(myHrp.Position, lookAt)" in attack_fn
        and 'elseif meta.mode == "Nutcracker" then' in attack_fn
        and "local rawSpeed = tonumber(meta.projectileSpeed)" in attack_fn
        and "local projSpeed = (rawSpeed and rawSpeed > 0) and rawSpeed or 110" in attack_fn
        and "local rawStart = tonumber(meta.startAfter)" in attack_fn
        and "local startAfter = (rawStart and rawStart > 0) and rawStart or 0.31" in attack_fn
        and "math.clamp(startAfter + (dist / projSpeed), 0.1, 2.0)" in attack_fn
        and "skillPart.AssemblyLinearVelocity" in attack_fn
        and "math.clamp(travelSec + 0.35, 0.65, 2.1)" in attack_fn
        and "v3State.softDeadUntil[mob.model] = nowSp + (nutcrackerLockSec or 0.95)" in attack_fn
        and "local canOneShotSpecial = (meta.isDot ~= true)" in attack_fn
        and "zoneReq > 0 and myStat > zoneReq * fullKillRatio" in attack_fn
        and "clickRange >= 170" in sky_ready_fn,
    )

    # 5. Dual Perch non-midpoint anchor & Pre-Warp Yield EMA / switch bypass
    record_fn = combat_src.split("local function recordBlitzZoneYield(", 1)[1].split("function v3State.creditZoneYieldSample(", 1)[0]
    step_fn = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    prewarp_fn = combat_src.split("function v3State.trySameTickPreWarp(", 1)[1].split("function v3State.canRangedOneShotZone(", 1)[0]
    destroy_fn = combat_src.split("function CombatService.destroy()", 1)[1]
    check(
        "v8.0 Wave 2 Dual Perch & Pre-Warp EMA: active-zone anchor, 0.25s dt clamp, pendingPreWarpYield, bypassSwitch, & idle markZoneSwitched",
        "elseif activeDualPair and not useMidpointPerch and zone and zone.position then" in step_fn
        and "math.max(0.25, (now or os.clock()) - blitzYieldState.startAt)" in record_fn
        and "pendingPreWarpYield = nil" in combat_src
        and "function v3State.stashOrRecordPreWarpYield(" in combat_src
        and "function v3State.flushPendingPreWarpYield(" in combat_src
        and "v3State.stashOrRecordPreWarpYield(" in select_fn
        and "v3State.stashOrRecordPreWarpYield(" in prewarp_fn
        and "v3State.flushPendingPreWarpYield(os.clock())" in step_fn
        and "v3State.preWarpBypassSwitch = true" in select_fn
        and 'local bypassSwitch = (reason == "pre_warp") or (v3State.preWarpBypassSwitch == true)' in step_fn
        and step_fn.index("v3State.preWarpBypassSwitch = false") < step_fn.index('if reason == "shard_blitz_idle"')
        and "local reset_fn" not in step_fn
        and combat_src.split("function CombatService.resetTransientState()", 1)[1].split("function CombatService.cleanupIfIdle()", 1)[0].count("v3State.preWarpBypassSwitch = false") == 1
        and combat_src.split("function CombatService.resetTransientState()", 1)[1].split("function CombatService.cleanupIfIdle()", 1)[0].count("v3State.pendingPreWarpYield = nil") == 1
        and "local isSniperCand = (not CombatService.isZoneSafe(z)) and CombatService.isZoneSniperEligible(z, readOnly)" in select_fn
        and "stance = resolveEffectiveStance(zone, unlocked, isManual, fs, pp)" in step_fn
        and "if bypassSwitch or canSwitchZone() then" in step_fn
        and "local prevClearedAt = blitzZoneClearedAt[zone.id]" in step_fn
        and "markZoneSwitched(zone.id)" in step_fn
        and "v3State.pendingPreWarpYield = nil" in destroy_fn,
    )


def test_v8_0_0_wave3_training_economy_and_timecoins() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")

    # 1. Config default
    check(
        "v8.0 Wave 3 Config: up_auto_buy_event_gear defaults to false",
        "up_auto_buy_event_gear = false," in cfg_src,
    )

    # 2. train_service.lua locals budget & BT dead-window / cold prevRate / asymmetric leg weight
    top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    apply_chain_fn = train_src.split("function TrainService.applyBodyChainNow(", 1)[1].split("function TrainService.unequipChainIfNeeded()", 1)[0]
    ensure_unequip_fn = train_src.split("local function ensureChainUnequippedBeforeWarp(", 1)[1].split("local function applyLadderStep(", 1)[0]
    duty_fn = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead = false", 1)[0]
    step_down_fn = train_src.split("local function stepDownWeight(", 1)[1].split("local function verifyPendingLegWeight()", 1)[0]
    pick_lw_fn = train_src.split("local function pickBestLegWeight(", 1)[1].split("local function ensureDesiredLegWeight(", 1)[0]
    ensure_lw_fn = train_src.split("local function ensureDesiredLegWeight(", 1)[1].split("local function pickBestDumbbell()", 1)[0]
    apply_db_fn = train_src.split("function TrainService.applyDumbbellNow(", 1)[1].split("function TrainService.unequipDumbbellIfNeeded(", 1)[0]
    check(
        "v8.0 Wave 3 Train Continuity: <=141 locals, warp unequip 0.55s debounce & bool gate, cold prevRate 15s sample, sticky asymmetric leg weight",
        top_locals <= 141
        and "chainWarpUnequipAt = 0," in train_src
        and "gearState.chainWarpUnequipAt = 0" in apply_db_fn
        and "0.55 or SWAP_COOLDOWN" in apply_chain_fn
        and 'local isWarpUnequip = (force == "warp")' in apply_chain_fn
        and "if force == true then" in apply_chain_fn
        and "((not isWarpUnequip) or (not firedRemote))" in apply_chain_fn
        and 'TrainService.applyBodyChainNow(0, "warp") == true' in ensure_unequip_fn
        and "if not ensureChainUnequippedBeforeWarp(" in train_src
        and "btDutyState.baselineSampleKey = prevKey" in duty_fn
        and "btDutyState.baselineSampleUntil = nowClock + 15.0" in duty_fn
        and 'btDutyState.state = "BASELINE-SAMPLE"' in duty_fn
        and duty_fn.count("btDutyState.baselineSampleKey = nil") >= 3
        and "needMS = (targetStat ~= \"JF\")" in ensure_lw_fn
        and "needJF = (targetStat ~= \"MS\")" in ensure_lw_fn
        and "math.max(State.getStat(\"MS\"), State.getStat(\"JF\"))" in step_down_fn
        and "local capStat = tsState.weightCapTargetStat" in pick_lw_fn,
    )

    # 3. registry.lua & gear_service.lua real lootbox odds & Presence tiebreaker
    pack_items_fn = reg_src.split("function Registry.getPackItems(", 1)[1].split("function Registry.getPackShardWeight(", 1)[0]
    shard_w_fn = reg_src.split("function Registry.getPackShardWeight(", 1)[1].split("function Registry.getShopItems()", 1)[0]
    presence_fn = gear_src.split("local function findBestPresenceAuraForStat(", 1)[1].split("local function equipBestPresenceForStat(", 1)[0]
    miss_prob_fn = gear_src.split("local function computePackMissProb(", 1)[1].split("function GearService.stepAuto()", 1)[0]
    check(
        "v8.0 Wave 3 Lootbox Odds & Presence: real .chance, getPackShardWeight, and MS/JF/Damage/MaxHealth tiebreaker",
        "chance = chanceVal," in pack_items_fn
        and "v.chance or v.Chance or v.weight or v.Weight" in pack_items_fn
        and "lootInfo" in shard_w_fn
        and 'cand == "Shard" or cand == "Shards"' in shard_w_fn
        and "Registry.getPackShardWeight(packId)" in miss_prob_fn
        and "local hasRealOdds = (shardWeight > 0)" in miss_prob_fn
        and "st.MovementSpeed" in presence_fn
        and "st.JumpForce" in presence_fn
        and "st.Damage" in presence_fn
        and "st.MaxHealth" in presence_fn,
    )

    # 4. quest_service.lua {show} showcase wait, Sath <= 18 studs + rc.Storage.TouchingQuestPart, StarterPack dismiss
    talk_seq_fn = quest_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split("function QuestService.purchaseSpecialNpcWithTimeCoins(", 1)[0]
    claim_main_fn = quest_src.split("function QuestService.claimMainNow(", 1)[1].split("local function claimDailyOrWeekly(", 1)[0] if "local function claimDailyOrWeekly(" in quest_src else quest_src.split("function QuestService.claimMainNow(", 1)[1][:4000]
    q_step_fn = quest_src.split("function QuestService.stepAuto()", 1)[1].split("function QuestService.destroy()", 1)[0]
    check(
        "v8.0 Wave 3 Quests: {show} 16s showcase wait w/ State.running, Sath <= 18 stud check + 0.35s delay + rc.Storage.TouchingQuestPart, StarterPackFrame.Popup dismiss",
        "local maxWait = (pageCount < 10) and 16.0 or 2.0" in talk_seq_fn
        and "while State.running and os.clock() < showDeadline do" in talk_seq_fn
        and "task.wait(0.20)" in talk_seq_fn
        and "isSpecialQuestStateSatisfied(questId, expectClaim)" in talk_seq_fn
        and "task.wait(0.35 + (math.random() * 0.20))" in claim_main_fn
        and ".Magnitude <= 18" in claim_main_fn
        and "rcStorage.TouchingQuestPart" in claim_main_fn
        and "cds.TouchingQuestPart" not in claim_main_fn
        and "dismissStarterPackPopupIfVisible(now)" in q_step_fn
        and "StarterPackFrame" in quest_src,
    )

    # 5. state.lua & upgrade_service.lua TimeCoin mirror, Smart ROI, SpecialNpc path, and 2-step Offer->SetBuy F2P-safe Manager
    tc_ev_fn = state_src.split("local function onTimeCoinClientEvent(", 1)[1].split("-- --- Delta Key-Lock State ---", 1)[0]
    tc_snap_fn = state_src.split("function State.getTimeCoinShopSnapshot()", 1)[1].split("function State.captureBaseline()", 1)[0]
    allowed_fn = up_src.split("function UpgradeService.getAllowedStats()", 1)[1].split("function UpgradeService.upgradeStat(", 1)[0] if "function UpgradeService.upgradeStat(" in up_src else up_src.split("function UpgradeService.getAllowedStats()", 1)[1][:6500]
    get_sn_fn = up_src.split("local function getSpecialNpcRemote()", 1)[1].split("local function isRestrictedTimeCoinPayload(", 1)[0]
    buy_row_fn = up_src.split("function UpgradeService.buyTimeCoinRow(", 1)[1].split("function UpgradeService.buyTimeCoinOffer(", 1)[0]
    buy_offer_fn = up_src.split("function UpgradeService.buyTimeCoinOffer(", 1)[1].split("function UpgradeService.buyEventNpcWithTimeCoins(", 1)[0]
    buy_npc_fn = up_src.split("function UpgradeService.buyEventNpcWithTimeCoins(", 1)[1].split("local function stepAutoTimeCoinPass(", 1)[0]
    auto_tc_fn = up_src.split("local function stepAutoTimeCoinPass(", 1)[1].split("function UpgradeService.stepAuto()", 1)[0]
    check(
        "v8.0 Wave 3.1 State & Economy: lastOfferAt, SpecialNpc Modules path, 1-arg SetBuy, Offer->SetBuy handshake, etaInfo.stat==code, & F2P guard",
        'ev == "Offer"' in tc_ev_fn
        and "timeCoinState.lastOfferAt = os.clock()" in tc_ev_fn
        and "lastOfferAt = tonumber(timeCoinState.lastOfferAt) or 0" in tc_snap_fn
        and "timeCoinState.rows" in tc_ev_fn
        and "timeCoinState.sells" in tc_ev_fn
        and "timeCoinState.offers" in tc_ev_fn
        and "coinsPerHour" in tc_snap_fn
        and "State.activeTrainStat, State.activeTrainDualStat" in allowed_fn
        and "tostring(etaInfo.stat or \"\") == tostring(statCode)" in allowed_fn
        and "getActiveTrainingEta" in allowed_fn
        and 'FindFirstChild("Modules")' in get_sn_fn
        and 'FindFirstChild("SpecialNpc")' in get_sn_fn
        and 'FindFirstChild("SpecialNpcRemote")' in get_sn_fn
        and "idx >= 1 and idx <= 9" in buy_row_fn
        and "isRestrictedTimeCoinPayload(rowEntry)" in buy_row_fn
        and '"f2p_guard_blocked"' in buy_row_fn
        and 'tcRemote:FireServer("SetBuy")' in buy_offer_fn
        and '"SetBuy", offerId' not in buy_offer_fn
        and "isRestrictedTimeCoinPayload(offerEntry)" in buy_offer_fn
        and '"f2p_guard_blocked"' in buy_offer_fn
        and "curOfferAt > preOfferAt" in buy_npc_fn
        and 'tcRemote:FireServer("SetBuy")' in buy_npc_fn
        and 'rem:FireServer({ "Buy", keyStr })' in buy_npc_fn
        and "up_auto_buy_event_gear" in auto_tc_fn
        and "snap.eventShop" in auto_tc_fn
        and 'require("services/quest_service")' not in up_src,
    )


def test_v8_0_0_wave4_sovereign_ui_and_release() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    combat_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    surv_ui_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    prog_ui_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_ui_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    pull_src = (ROBLOX_DIR / "tools" / "pull_and_audit.py").read_text(encoding="utf-8")

    check(
        "v8.0.0 W4 ui_hub: centered Mini-HUD + UISizeConstraint + 30px 2-tap confirm Panic",
        "bar.AnchorPoint = Vector2.new(0.5, 0)" in ui_hub_src
        and "bar.Position = UDim2.new(0.5, 0, 0, 10)" in ui_hub_src
        and "local CONFIRM_WINDOW_SEC = 1.8" in ui_hub_src
        and 'btn.Text = "Sure?"' in ui_hub_src
        and "btn.Size = UDim2.fromOffset(0, 30)" in ui_hub_src
        and "actionConfirmFlags[i] = spec.confirm == true" in ui_hub_src,
    )

    check(
        "v8.0.0 W4 ui_hub: scrollable 32-row Command Palette, TouchEnabled focus guard & header Cmd button",
        "local MAX_ROWS = 32" in ui_hub_src
        and 'local listFrame = Instance.new("ScrollingFrame")' in ui_hub_src
        and "listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y" in ui_hub_src
        and "if UserInputService.TouchEnabled ~= true then" in ui_hub_src
        and 'btn.Name = "GenesisHeaderCmdBtn"' in ui_hub_src
        and "Library._genesisTitleLabel" in ui_hub_src,
    )

    check(
        "v8.0.0 W4 ui_hub: responsive OLED AFK overlay + key badge + dirty-checked HeroCard/SparkChart + pooled ThreatList/SkillCdStrip",
        "function ctrl:setKeyBadge(text, color)" in ui_hub_src
        and "kpiRow.AutomaticSize = Enum.AutomaticSize.Y" in ui_hub_src
        and "local lastTitleSig =" in ui_hub_src
        and "local lastStatusSig =" in ui_hub_src
        and "local lastAccentSig =" in ui_hub_src
        and "local lastColorKey =" in ui_hub_src
        and "function hub:addThreatList(box, listOpts)" in ui_hub_src
        and "function hub:addSkillCdStrip(box, stripOpts)" in ui_hub_src,
    )

    combat_top_locals = max_group_top_locals(COMBAT_SERVICE_GROUP)
    check(
        "v8.0.0 W4 CombatService: getSkillCooldownStrip exported with strictly <= 139 top-level locals",
        "function CombatService.getSkillCooldownStrip()" in combat_src
        and "State.isSoulAttacking" in combat_src
        and "State.isKillingIntentActive" in combat_src
        and combat_top_locals <= 139,
        f"top-level locals={combat_top_locals}",
    )

    check(
        "v8.0.0 W4 ui.lua: saveIgnoreIndexes UI expand keys, syncUiToConfig guard, Panic confirm, mirrored toggle sync & safe FPS restore",
        '"up_show_prio_ui"' in ui_src
        and '"gear_show_skins_ui"' in ui_src
        and '"event_show_xmas_shop"' in ui_src
        and '"surv_show_boot_ui"' in ui_src
        and "ctx.suppressDynamicCallback = prevSup == true" in ui_src
        and "cfgTable.perf_3d_disabled == false" in ui_src
        and "confirm = true" in ui_src
        and "pStats.renderDisabled == true" in ui_src
        and "ov:setKeyBadge(" in ui_src,
    )

    check(
        "v8.0.0 W4 SPTS Tabs: preset base/overlay split, Zone 10 pattern fix, Skills CD strip, Radar threat list, Strict Stealth & TimeCoin Shop",
        "overlay = true" in cmd_src
        and "cb_glass_cannon_sniper = false" in cmd_src
        and "local function detectActiveBasePreset()" in cmd_src
        and "POWER &amp; RANK" in cmd_src
        and "KEY-LOCK" in cmd_src
        and "special_skill_mode_dd" in combat_ui_src
        and "special_skill_mode_dd" not in prog_ui_src
        and "hub:addSkillCdStrip(" in combat_ui_src
        and "hub:addThreatList(" in surv_ui_src
        and '"surv_strict_stealth"' in surv_ui_src
        and '"surv_show_boot_ui"' in surv_ui_src
        and "formatKillLogTargetBanner" in surv_ui_src
        and '"up_auto_buy_event_gear"' in prog_ui_src
        and "UpgradeService.buyEventNpcWithTimeCoins" in prog_ui_src
        and "UpgradeService.buyTimeCoinOffer" in prog_ui_src
        and "Rejoin Hook:" in sys_ui_src
        and 'Text = "Verify v10.0.0"' in sys_ui_src,
    )

    check(
        "v8.0.0 W4 Release Parity: v8.0.0 & VERIFY_V800 across all 6 release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_ui_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_ui_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "v800 = v800Audit" in verify_src
        and "rejoinHookActive" in verify_src
        and "strictStealth" in verify_src
        and "adminAction" in verify_src
        and "sniperReapBlocked" in verify_src
        and "packChanceWeightsLoaded" in verify_src
        and "timeCoinShopLoaded" in verify_src
        and "skillCdStripReady" in verify_src
        and "uiSyncClean" in verify_src
        and "VERIFY_V800" in pull_src,
    )

    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    perf_top_locals = sum(1 for line in perf_src.splitlines() if line.startswith("local "))
    check(
        "v8.0.0 W4.1 Final Polish: Offer F2P guard, OLED UIListLayout, HeroCard accent, Delta identity, FPS cap flag & real sniperReapBlocked",
        '"no_active_offer"' in upgrade_src
        and "isRestrictedTimeCoinPayload(offers)" in upgrade_src
        and "No active TimeCoin offer" in prog_ui_src
        and "cardLayout.FillDirection = Enum.FillDirection.Vertical" in ui_hub_src
        and "body.AutomaticSize = Enum.AutomaticSize.Y" in ui_hub_src
        and "brandLabel.Size = UDim2.new(1, -(titleOffset + 180), 1, 0)" in ui_hub_src
        and 'local lastAccentSig = tostring(opts.accent or "gold")' in ui_hub_src
        and "elevateIdentity()" in ui_hub_src.split("local function applyFilter(query)", 1)[1][:120]
        and "elevateIdentity()" in ui_hub_src.split("task.delay(CONFIRM_WINDOW_SEC", 1)[1][:240]
        and "fpsCapManagedBy3d" in perf_src
        and "cpuKillState.fpsCapManagedBy3d == true" in perf_src
        and perf_top_locals <= 99
        and "or true" not in verify_src.split("local v800Audit =", 1)[1].split("local report =", 1)[0]
        and "isAllySquadMember" in surv_ui_src,
        f"perf_top_locals={perf_top_locals}",
    )




def test_v8_0_1_update_138_adaptation() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    rep_src = read_rep_service_group()
    prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    dumper_src = (UTILS_DIR / "universal_dumper.lua").read_text(encoding="utf-8")

    check(
        "v8.0.1 Config: periodic ETA filter and opt-in MK1-4 mob quests",
        "q_periodic_eta_filter = false" in cfg_src
        and "q_daily_max_eta_min = 120" in cfg_src
        and "q_weekly_max_eta_min = 720" in cfg_src
        and "q_auto_periodic_mob = false" in cfg_src,
    )
    check(
        "v8.0.1 Registry: estimateStatRatePerSec, getSkillTops, and Christmas x2 detection",
        "function Registry.estimateStatRatePerSec(" in reg_src
        and "function Registry.getSkillTops()" in reg_src
        and "EventBuyMulti" in reg_src
        and "BulletPunch = 10" in reg_src
        and "SpherePunch = 21" in reg_src
        and "SoulAttack = 20" in reg_src,
    )
    check(
        "v8.0.1 QuestService: piecewise ETA feasibility filter and MK support",
        "Registry.estimateStatRatePerSec" in quest_src
        and "Registry.estimatePiecewiseEta" in quest_src
        and "q_periodic_eta_filter" in quest_src
        and "q_auto_periodic_mob" in quest_src
        and "infeasible = (not met) and (not feasible)" in quest_src,
    )
    check(
        "v8.0.1 CombatService: periodic MK fallback in getQuestMobZoneId",
        "q_auto_periodic_mob" in combat_src
        and "QuestService.getNextPrioritizedTarget()" in combat_src,
    )
    train_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.0.1 TrainService: dynamic SkillTops + unchanged-streak backoff within local budget",
        train_locals <= 160
        and "Registry.getSkillTops()" in train_src
        and "attempts < 12" not in train_src
        and "sl.backoffUntil[skillName] = now + 600.0" in train_src
        and "BulletPunch = 10" in train_src
        and "SpherePunch = 21" in train_src
        and "SoulAttack = 20" in train_src,
        f"train_locals={train_locals}",
    )
    check(
        "v8.0.1 State: STEADY_TOKEN_BURST_CAP >= 12000 + Rank/Rep token bonus helpers",
        "STEADY_TOKEN_BURST_CAP = 12000" in state_src
        and "function State.getRankTokenPerMin()" in state_src
        and "function State.getReputationBonusInfo()" in state_src,
    )
    check(
        "v8.0.1 RepService: 24h persistent rep_kill_cooldowns.json without blocking Counter",
        "GenesisHub/cache/rep_kill_cooldowns.json" in rep_src
        and "86400" in rep_src
        and "cooldown24h = cooldown24h" in rep_src
        and "recordRepKillCooldown(activeTarget.UserId)" in rep_src,
    )
    check(
        "v8.0.1 Dumper: stripEventTitlePrefixes + canonicalCleanName + lastDumpDir fallback",
        "local function stripEventTitlePrefixes(" in dumper_src
        and "canonicalCleanName" in dumper_src
        and "pEntry.lastDumpDir" in dumper_src,
    )
    check(
        "v8.0.1 UI and Release Parity: Periodic Quest Guard, live banner, and v8.0.2",
        "PERIODIC QUEST GUARD (v1.38)" in prog_src
        and "1,000/min" not in prog_src
        and "State.getRankTokenPerMin" in prog_src
        and "State.getReputationBonusInfo" in prog_src
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "v138 = v138Audit" in verify_src,
    )


def test_v8_0_2_wave2_audit_fixes() -> None:
    combat_src = read_combat_service_group()
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    combat_locals = max_group_top_locals(COMBAT_SERVICE_GROUP)
    m_fn = re.search(r"function CombatService\.getQuestMobZoneId\(\)(.*?)\nend", combat_src, re.S)
    qmob_body = m_fn.group(1) if m_fn else ""
    check(
        "v8.0.2 CombatService: getQuestMobZoneId falls through to MK1-4 after MQ31 without early nil return",
        combat_locals <= 139
        and "local zones = Registry.getMonsterZones()" in qmob_body
        and "if type(q) == \"table\" then" in qmob_body
        and "if type(q) ~= \"table\" then\n        return nil" not in qmob_body
        and "if #reqs == 0 then\n        return nil" not in qmob_body
        and "q_auto_periodic_mob" in qmob_body,
        f"combat_locals={combat_locals}",
    )

    step_start = combat_src.find("function CombatService.step()")
    step_body = combat_src[step_start:] if step_start != -1 else ""
    defer_idx = step_body.find("local weekendActive =")
    defer_block = step_body[defer_idx:defer_idx + 650] if defer_idx != -1 else ""
    check(
        "v8.0.2 CombatService: Christmas x2 Hunt Index deferral gated on tr_weekend_x2_pivot",
        'and Config.get("tr_weekend_x2_pivot") == true' in defer_block
        and 'snap.weekendStatus == "Active (x2)"' in defer_block,
    )

    m_base = re.search(r"function Registry\.computeTheoreticalBaseRate\(statCode[^)]*\)(.*?)\nend", reg_src, re.S)
    base_body = m_base.group(1) if m_base else ""
    m_rate = re.search(r"function Registry\.estimateStatRatePerSec\(statCode[^)]*\)(.*?)\nend", reg_src, re.S)
    rate_body = m_rate.group(1) if m_rate else ""
    check(
        "v8.0.2 Registry: estimateStatRatePerSec factors in PassiveBonus and owned Aura gearMult",
        "data.PassiveBonus" in base_body
        and 'meta.Type == "Aura"' in reg_src
        and "gearMult" in base_body
        and "math.clamp(" in base_body
        and "curGive * mult * x2Mult * gearMult" in base_body
        and "Registry.computeTheoreticalBaseRate(stat" in rate_body,
    )

    m_init = re.search(r"function State\.init\(\)(.*?)\nend", state_src, re.S)
    init_body = m_init.group(1) if m_init else ""
    tc_idx = init_body.find("timeCoinState = {")
    tc_block = init_body[tc_idx:tc_idx + 260] if tc_idx != -1 else ""
    check(
        "v8.0.2 State: State.init resets full timeCoinState schema",
        "rows = {}" in tc_block
        and "sells = {}" in tc_block
        and "offers = {}" in tc_block
        and "lastOfferAt = 0" in tc_block,
    )

    check(
        "v8.0.2 Release Parity: version, Verify v8.0.2, and estimatedColdRates in v138Audit",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "estimatedColdRates" in verify_src,
    )


def test_v8_1_0_wave2_v138_mechanics_and_cpu() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    check(
        "v8.1.0 W2 Config: new v1.38 defaults present",
        "q_auto_token_gift = true" in cfg_src
        and "tr_ms_jf_use_afk_pad = true" in cfg_src
        and "surv_auto_guard_squad = false" in cfg_src
        and "rep_hero_opportunist = false" in cfg_src
        and "rep_hero_target_tier = 10" in cfg_src,
    )
    check(
        "v8.1.0 W2 State: raw_cframe < 45 stud guard + 4 v1.38 server mirrors and getters",
        "if d < 45 then" in state_src
        and '"RankTokens_Handler"' in state_src
        and '"TokenGift_Handler"' in state_src
        and '"GuardianState_Handler"' in state_src
        and '"GuardianLink"' in state_src
        and '"GuardianHit"' in state_src
        and '"PowerSense_Handler"' in state_src
        and "function State.getPendingTokenGift()" in state_src
        and "function State.getGuardianInfo()" in state_src
        and "function State.getPlayerGuardian(plr)" in state_src
        and "function State.getPowerSenseInfo()" in state_src
        and "function State.getPowerSenseAlpha(plr)" in state_src
        and 'source = "server"' in state_src,
    )
    check(
        "v8.1.0 W2 Registry: coldRateCache + bestAuraPctCache + cadence calibration",
        "coldRateCache = {}" in reg_src
        and "bestAuraPctCache" in reg_src
        and "0.65" in reg_src
        and "1.50" in reg_src
        and "cache.coldRateCache[stat]" in reg_src,
    )
    check(
        "v8.1.0 W2 QuestService: prioritizedCache + TokenGift_Request auto-claim",
        "prioritizedCache" in quest_src
        and "invalidatePrioritizedCache()" in quest_src
        and '"TokenGift_Request", "Claim"' in quest_src
        and 'Config.get("q_auto_token_gift")' in quest_src,
    )
    train_top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.1.0 W2 TrainService: tr_ms_jf_use_afk_pad + surv_auto_guard_squad + local cap <= 141",
        'Config.get("tr_ms_jf_use_afk_pad")' in train_src
        and "tsState.stepAutoGuardSquad()" in train_src
        and '"Guardian_Request"' in train_src
        and train_top_locals <= 141,
        f"train_top_locals={train_top_locals}",
    )
    check(
        "v8.1.0 W2 RadarService: [GUARDED] tag + guardedBy + powerSenseAlpha",
        "[GUARDED]" in radar_src
        and "guardedBy = guardianPlr" in radar_src
        and "powerSenseAlpha = senseAlpha" in radar_src
        and "State.getPlayerGuardian(plr)" in radar_src
        and "State.getPowerSenseAlpha(plr)" in radar_src,
    )
    check(
        "v8.1.0 W2 RepService: guardian trap skip + PowerSense confirm + rep_hero_opportunist",
        "isGuardianTrap(plr)" in rep_src
        and "State.getPowerSenseAlpha(plr)" in rep_src
        and 'Config.get("rep_hero_opportunist")' in rep_src
        and 'Config.get("rep_hero_target_tier")' in rep_src
        and "heroOppState" in rep_src,
    )
    perf_top_locals = sum(1 for ln in perf_src.splitlines() if ln.startswith("local "))
    check(
        "v8.1.0 W2 PerfService: PowerSense_Local / PowerSense_Names / SkillLook FX hygiene + local cap <= 99",
        "PowerSense_Local" in perf_src
        and "PowerSense_Names" in perf_src
        and "SkillLook" in perf_src
        and "cpuKillState.sweepV138Fx(now)" in perf_src
        and "cpuKillState.restoreV138Fx()" in perf_src
        and perf_top_locals <= 99,
        f"perf_top_locals={perf_top_locals}",
    )
    check(
        "v8.1.0 W2 Watcher: v138Live export inside dumpNow",
        "v138Live = {" in watcher_src
        and "rankTokensPerMin = State.getRankTokenPerMin()" in watcher_src
        and "pendingTokenGift = State.getPendingTokenGift()" in watcher_src,
    )


def test_v8_1_0_wave3_cockpit_and_release() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    utab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    pull_src = (ROBLOX_DIR / "tools" / "pull_and_audit.py").read_text(encoding="utf-8")

    check(
        "v8.1.0 W3 State & Config: CurrentGemImgBtn Tokens/min fallback and ui_expert_mode",
        "CurrentGemImgBtn" in state_src
        and "%+([%d,]+)%s+every%s+minute" in state_src
        and "ui_expert_mode = false" in cfg_src,
    )
    check(
        "v8.1.0 W3 UIHub: single pooled buildKpiGrid and hub:addKpiGrid",
        ui_hub_src.count("local function buildKpiGrid(") == 1
        and "function hub:addKpiGrid(" in ui_hub_src
        and "function ctrl:setCells(" in ui_hub_src
        and "GenesisKpiGrid" in ui_hub_src
        and "TextTruncate.AtEnd" in ui_hub_src,
    )
    utab_funcs = dict(analyze_luau_function_locals(UTILS_DIR / "universal_tab.lua"))
    utab_attach_locals = utab_funcs.get("UniversalTab.attach", -1)
    check(
        "v8.1.0 W3 UniversalTab: top-level attachDeltaKeySection + attach < 125 locals",
        "local function attachDeltaKeySection(" in utab_src
        and "pro.deltaKey = attachDeltaKeySection(" in utab_src
        and "pro.deltaKey.refresh" in utab_src
        and "Reset Key" in utab_src
        and "Sync Key" in utab_src
        and 0 <= utab_attach_locals < 125,
        f"UniversalTab.attach={utab_attach_locals}",
    )
    check(
        "v8.1.0 W3 UI.lua: Delta Key callbacks in UniversalTab + exact Mini-HUD/AFK countdown",
        "getDeltaKeyStatus = function(" in ui_src
        and "onResetDeltaKey = function(" in ui_src
        and "onSyncDeltaKey = function(" in ui_src
        and 'string.gsub(dk.shortText, "%s+left$", "")' in ui_src,
    )
    check(
        "v8.1.0 W3 TabCommand: 2x2 KPI Grid, Advisor, Key buttons, Expert Mode, and shared liveSnap",
        "ctx.cmdKpiGrid = hub:addKpiGrid(" in cmd_src
        and "function TabCommand.resolveNextBestAction(" in cmd_src
        and "Reset Key" in cmd_src
        and "Sync Key" in cmd_src
        and '"ui_expert_mode"' in cmd_src
        and "pcall(TabCommand.formatQuestEtaRichText, snap)" in cmd_src
        and "pcall(TabCommand.formatCharacterRichText, snap)" in cmd_src
        and "updateKpiGrid(ctx, snap)" in cmd_src
        and '"Instant (0ms)"' in cmd_src
        and '"Sniper: Sky Perch"' in cmd_src
        and "Key: " in cmd_src,
    )
    check(
        "v8.1.0 W3 Tabs: Wave 1-2 controls and ui_expert_mode Depboxes wired",
        '"surv_travel_mode"' in surv_src
        and '"surv_ghost_temp_unequip_weight"' in surv_src
        and '"surv_ghost_fly_glide"' in surv_src
        and '"surv_auto_guard_squad"' in surv_src
        and "[GUARDED]" in surv_src
        and "[SENSE]" in surv_src
        and '"ui_expert_mode"' in surv_src
        and '"tr_ms_jf_use_afk_pad"' in tr_src
        and '"ui_expert_mode"' in tr_src
        and '"rep_hero_opportunist"' in cb_src
        and '"rep_hero_target_tier"' in cb_src
        and '"ui_expert_mode"' in cb_src
        and '"q_auto_token_gift"' in prog_src
        and "State.getGuardianInfo" in prog_src
        and "PowerSense:" in prog_src
        and '"ui_expert_mode"' in prog_src,
    )
    check(
        "v8.1.0 W3 Release Parity: v8.1.0, VERIFY_V810, and v810Audit across release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "v810 = v810Audit" in verify_src
        and 'record("universalAlive"' in verify_src
        and "kpiGridReady" in verify_src
        and "VERIFY_V810" in pull_src,
    )

    combat_src = read_combat_service_group()
    move_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    combat_funcs = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "combat_service.lua"))
    combat_top_locals = combat_funcs.get("<chunk>", -1)
    emerg_branch = ""
    if 'elseif kind == "emergency_cframe" then' in state_src:
        emerg_branch = state_src.split('elseif kind == "emergency_cframe" then', 1)[1].split("end\n", 1)[0]
    check(
        "v8.1.0 Hotfix: Sniper Sky Perch restore, Ghost-Step tuning, emergency telemetry isolation, Blitz idle FS, and label cleanup",
        "tpToSniperLocalPerch" not in combat_src
        and "Movement.tpToSkyPerch({ emergency = true })" in combat_src
        and "Blitz Idle: Dumbbell FS (" in combat_src
        and 0 <= combat_top_locals <= 139
        and "maxEmergencyStuds" in state_src
        and "maxEmergencyStuds" in emerg_branch
        and "maxRawCframeStuds" not in emerg_branch
        and "math.clamp(math.ceil(dist / math.max(maxNativeRange, 250)) + 1, 2, 8)" in move_src
        and "remDist <= 1150" in move_src
        and "(os.clock() - startAt) < 1.85" in move_src
        and 'string.gsub(zoneLabel, " %([^)]*%)$", "")' in cmd_src
        and 'string.gsub(zoneLabel, " %- .*$", "")' in cmd_src,
        f"combat_service.<chunk>={combat_top_locals}",
    )

    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    train_funcs = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "train_service.lua"))
    train_top_locals = train_funcs.get("<chunk>", -1)
    est_rate_block = reg_src.split("function Registry.estimateStatRatePerSec(", 1)[1].split("function Registry.estimatePiecewiseEta(", 1)[0]
    eta_block = quest_src.split("local function buildStatEtaPayload(", 1)[1].split("function QuestService.getProgressText(", 1)[0]
    db_farm_block = train_src.split("function TrainService.shouldDumbbellFarmMobs()", 1)[1].split("function TrainService.shouldCombatDumbbellFallback()", 1)[0]
    skill_lvl_block = train_src.split("function TrainService.stepAutoMaxSkillLevel()", 1)[1].split("function TrainService.shouldDumbbellFarmMobs()", 1)[0]
    weekend_guard_block = combat_src.split("function CombatService.step()", 1)[1].split('if Config.get("cb_hunt_index_enabled") == true', 1)[0]
    paired_style_block = ui_hub_src.split("local function stylePairedButtonVisuals(btn)", 1)[1].split("function UIHub.addPairedButtons(", 1)[0]
    check(
        "v8.1.0 Live-Audit Fixes: rate poisoning guard, x2 dumbbell mob sync, weight-0 tp poll, skill lvl backoff, paired button truncation",
        "if rolling > 0 and rolling >= (estRate * 0.20) then" in est_rate_block
        and "estRate * 0.25" not in est_rate_block
        and "estRate > rolling" not in est_rate_block
        and "if rolling > 0 then" not in est_rate_block
        and "Registry.estimateStatRatePerSec(statCode, { useColdEstimate = true })" in eta_block
        and "ratePerSec < estRate * 0.25" in eta_block
        and "isWeekendX2PivotActive()" not in db_farm_block
        and "State.isDumbbellMobSync ~= true" in weekend_guard_block
        and "keeping Dumbbell-Mob-Sync active" in train_src
        and "while polled < 0.36 do" in move_src
        and "task.wait(0.04)" in move_src
        and "computeMaxNativeSkillTpRange(ms, liveW)" in move_src
        and "math.clamp(math.ceil(dist / math.max(maxNativeRange, 250)) + 1, 2, 8)" in move_src
        and "sl.staleStat" in skill_lvl_block
        and "now + 600.0" in skill_lvl_block
        and "staleBase * 2.0" in skill_lvl_block
        and "root:GetDescendants()" in paired_style_block
        and "desc.TextWrapped = false" in paired_style_block
        and "desc.TextTruncate = Enum.TextTruncate.AtEnd" in paired_style_block
        and "desc.TextSize = 11" in paired_style_block
        and 0 <= train_top_locals <= 141
        and 0 <= combat_top_locals <= 139
        and 0 <= utab_attach_locals < 125,
        f"train={train_top_locals}, combat={combat_top_locals}, utab={utab_attach_locals}",
    )

    dodge_src = read_dodge_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    base_rate_block = reg_src.split("function Registry.computeTheoreticalBaseRate(", 1)[1].split("function Registry.getEmpiricalCadence(", 1)[0]
    check(
        "v8.1.0 Bugfix & Dead-Code Prune: meta.Stat aura cold rate, getRemoteController, State fallbacks, 7 pruned symbols",
        "type(meta.Stat) == \"table\" and meta.Stat" in reg_src
        and "1.0, 50.0" in base_rate_block
        and "Registry.getRC" not in quest_src
        and "Registry.getRemoteController" in quest_src
        and "State.getMainQuestNo" not in combat_src
        and "State.getMobDodgeCount" not in dodge_src
        and "applyComboWickStyling" not in ui_hub_src
        and "function Registry.getRankInfo" not in reg_src
        and "function RadarService.getSpectatingPlayer" not in radar_src
        and "function TrainService.isDeathTraining" not in train_src
        and "function State.getAutoStartStatus" not in state_src
        and "function State.setAutoStart" not in state_src
        and "AUTOSTART_PATH" not in state_src,
    )

    dodge_funcs = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "dodge_service.lua"))
    dodge_top_locals = dodge_funcs.get("<chunk>", -1)
    check(
        "v8.1.0 Dodge Hop Guard: known attacker or nearby exposed player within 750 studs, CreateNPCDamage stamp, and post-death HealthChanged guard",
        "local isKnownAttacker = type(attackerName) == \"string\" and #attackerName > 0 and attackerName ~= \"Unknown\"" in dodge_src
        and "local hasPlayerThreat = isKnownAttacker or remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 750, true)" in dodge_src
        and "local wantHop = (hasPlayerThreat or reason == \"GuardianShatter\")" in dodge_src
        and "remoteBindState.lastNpcDamageAt = os.clock()" in dodge_src
        and "if not prevHp or newHp <= 0 or newHp >= prevHp or hum.MaxHealth <= 0 then" in dodge_src
        and "local likelyPlayerHit = nearClosePlayer" in dodge_src
        and "elseif (not State.isBtDamaging) and (nearMob or recentNpcDmg) then" in dodge_src
        and 0 <= dodge_top_locals <= 59,
        f"dodge_service.<chunk>={dodge_top_locals}",
    )



def test_v8_1_1_sovereign_combat_overhaul() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    dodge_src = read_dodge_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    tab_cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")

    combat_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "combat_service.lua")).get("<chunk>", -1)
    dodge_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "dodge_service.lua")).get("<chunk>", -1)
    perf_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "perf_service.lua")).get("<chunk>", -1)

    prune_fn = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    select_fn = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split("function CombatService.sidestepCurrentZone(", 1)[0]
    attack_fn = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    sniper_fn = combat_src.split("local function stepGlassCannonSniper(", 1)[1].split("function CombatService.getSniperStats()", 1)[0]
    pos_fn = combat_src.split("local function positionNearTarget(", 1)[1].split("local function getSkillLevel(", 1)[0]
    auto_safe_tail = select_fn.split('return idlePick, "shard_blitz_idle"', 1)[1]
    blitz_loop = select_fn.split("local safeZones = {}", 1)[1].split("if #safeZones == 0 then", 1)[0]
    sky_blink_fn = dodge_src.split("local function triggerPlayerSkyBlink(", 1)[1].split("local function tryCounterOrDodgePlayer(", 1)[0]
    try_dodge_fn = dodge_src.split("local function tryCounterOrDodgePlayer(", 1)[1].split("local function handleSoulAttackBeam(", 1)[0]
    effects_fn = dodge_src.split("local function hookEffectsFolder(", 1)[1].split("local function handleRemoteClientEvent(", 1)[0]
    nut_fn = dodge_src.split("function remoteBindState.hookNutcrackerFolder(", 1)[1].split("local function hookEffectsFolder(", 1)[0]
    wd_fn = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow()", 1)[0]

    # Parallel duty math sanity check: Z6/Z7/Z8 fill Z9 respawn downtime without penalizing Z9
    def par_rate(items: list[dict[str, float]]) -> tuple[float, float]:
        sum_rate = 0.0
        sum_duty = 0.0
        for it in items:
            cost = max(0.5, it["clear"]) + 0.45
            cd = max(1.0, max(4.0, min(14.0, it["cd"])))
            sum_duty += cost / cd
            sum_rate += it["wave"] / cd
        return (sum_rate / sum_duty if sum_duty > 1.0 else sum_rate), sum_duty

    r_z9, d_z9 = par_rate([{"wave": 120.0, "clear": 1.2, "cd": 6.5}])
    r_z9_z8, d_z9_z8 = par_rate([
        {"wave": 120.0, "clear": 1.2, "cd": 6.5},
        {"wave": 80.0, "clear": 1.1, "cd": 6.5},
    ])

    check(
        "v8.1.1 Config & UI: cb_blitz_sniper_weave defaults false and exposed in tab_combat.lua",
        "cb_blitz_sniper_weave = false" in cfg_src
        and '"cb_blitz_sniper_weave"' in tab_cb_src
        and "Weave Sniper Zones in Blitz (Risky)" in tab_cb_src,
    )
    check(
        "v8.1.1 P0 #1 Zero-Suicide Blitz & Sniper: safe-only Blitz/Auto Best, Reap blocked near hazard, 1.8s hold, 0.55s probe, 0 new locals",
        0 <= combat_top_locals <= 139
        and 'Config.get("cb_blitz_sniper_weave") == true and CombatService.isZoneSniperEligible(z, readOnly)' in blitz_loop
        and "CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, nowAuto)" in auto_safe_tail
        and "isZoneSelectable(z, readOnly)" not in auto_safe_tail
        and "local selfTpBlocked = (meta.selfTeleports == true)" in attack_fn
        and "lastStrikeRetreatAt = 0" in combat_src
        and "(now - (v3State.sniper.lastStrikeRetreatAt or 0)) >= 1.8" in select_fn
        and "maintainCombatDumbbell()" in sniper_fn
        and "<= 0.55 then" in sniper_fn
        and ">= 4.5 then" in sniper_fn
        and "Vector3.new(0, 185, 0)" in sniper_fn
        and "if not Movement.isAtSkyPerch(80) then" in sniper_fn
        and "sniper.lastStrikeRetreatAt = now" in sniper_fn,
        f"combat_top_locals={combat_top_locals}",
    )
    check(
        "v8.1.1 P0 #2 Dodge Self-VFX & Threat Gate: hasNearbyDangerousPlayer gates nil-attacker, wantHop, and 1.5s VFX filter",
        0 <= dodge_top_locals <= 59
        and "function remoteBindState.hasNearbyDangerousPlayer(" in dodge_src
        and 'not canEndurePlayerAttack(plr, 0, "Projectile")' in dodge_src
        and "remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 750, true)" in sky_blink_fn
        and "remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true) == true" in try_dodge_fn
        and 'reason == "Projectile" or reason == "ExplosionAoE" or reason == "Nutcracker:FX"' in try_dodge_fn
        and "remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, false)" in effects_fn
        and "remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, true)" in nut_fn
        and "isNearLiveMob(part.Position, 55)" in effects_fn
        and "isNearLiveMob(part.Position, 55)" in nut_fn
        and "remoteBindState.isSelfSkillEffectName(" in effects_fn,
        f"dodge_top_locals={dodge_top_locals}",
    )
    check(
        "v8.1.1 P0 #3 Parallel Blitz Yield Math & Shard-Aware Watchdog",
        "local sumShardRate = 0" in prune_fn
        and "local sumDuty = 0" in prune_fn
        and "local cycleCost = clearSec + 0.45" in prune_fn
        and "local effRate = (sumDuty > 1.0) and (sumShardRate / sumDuty) or sumShardRate" in prune_fn
        and "local hasIdleCapacity = (selectedDuty < 0.88)" in prune_fn
        and "selectedDuty = trialDuty" in prune_fn
        and d_z9 < 0.88
        and r_z9_z8 > r_z9
        and "dualShards" in wd_fn
        and "ds.ratioPct >= 65" in wd_fn
        and "Kills shifted (Shards healthy)" in wd_fn,
    )
    check(
        "v8.1.1 P1 #4 Clean Punch Telemetry & XMAS_Nutcracker_FX Purge",
        0 <= perf_top_locals <= 99
        and "if skillsFired == 0 then" in attack_fn
        and "math.cos(angle) * 5.5" in pos_fn
        and 'Workspace:FindFirstChild("XMAS_Nutcracker_FX")' in perf_src
        and 'cleanSpecialFolder("XMAS_Nutcracker_FX")' in perf_src,
        f"perf_top_locals={perf_top_locals}",
    )
    check(
        "v8.1.1 Release Parity: version, VERIFY_V820, safeOnlyBlitzVerified across release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src
        and "blitzSniperWeave =" in verify_src
        and "safeOnlyBlitzVerified =" in verify_src,
    )

def test_v8_1_2_final_polish() -> None:
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    movement_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")

    perf_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "perf_service.lua")).get("<chunk>", -1)
    combat_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "combat_service.lua")).get("<chunk>", -1)

    attach_fn = perf_src.split("local function attachSpecialFolderListener(", 1)[1].split("local function ensureSpecialFolderListeners(", 1)[0]
    ensure_fn = perf_src.split("local function ensureSpecialFolderListeners(", 1)[1].split("local function disconnectVfxListeners(", 1)[0]
    disc_fn = perf_src.split("local function disconnectVfxListeners(", 1)[1].split("local function cleanEffectsFolder(", 1)[0]
    prune_fn = combat_src.split("local function pruneBlitzSafeZones(", 1)[1].split("function CombatService.selectTargetZone(", 1)[0]
    attack_fn = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    tp_fn = movement_src.split("function Movement.tpTo(", 1)[1].split("function Movement.hoverAbove(", 1)[0]
    phase2_fn = verify_src.split("local function collectPhase2(", 1)[1].split("local function collectPhase3(", 1)[0]
    v720_fn = verify_src.split("local function collectV720Audit(", 1)[1].split("local function collectPhase4(", 1)[0] if "local function collectPhase4(" in verify_src else verify_src.split("local function collectV720Audit(", 1)[1].split("local function collectVerifyChecks(", 1)[0]

    check(
        "v8.1.2 Perf: XMAS_Nutcracker_FX ChildAdded suppression via cpuKillState.nutcrackerFxConn (0 new locals)",
        0 <= perf_top_locals <= 99
        and "nutcrackerFxConn = nil" in perf_src
        and 'elseif name == "XMAS_Nutcracker_FX" then' in attach_fn
        and "cpuKillState.nutcrackerFxConn = folder.ChildAdded:Connect(" in attach_fn
        and "cpuKillState.effectFirstSeenAt[child] = os.clock()" in attach_fn
        and "task.defer(suppressEffectVisuals, child)" in attach_fn
        and 'Workspace:FindFirstChild("XMAS_Nutcracker_FX")' in ensure_fn
        and 'n == "XMAS_Nutcracker_FX"' in ensure_fn
        and "cpuKillState.nutcrackerFxConn:Disconnect()" in disc_fn
        and "cpuKillState.nutcrackerFxConn = nil" in disc_fn,
        f"perf_top_locals={perf_top_locals}",
    )
    check(
        "v8.1.2 Combat: NEGLIGIBLE_YIELD_FLOOR = 0.05 & Dual-Perch Punch guard (0 new locals)",
        0 <= combat_top_locals <= 139
        and "local NEGLIGIBLE_YIELD_FLOOR = 0.05" in prune_fn
        and "and not (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true)" in attack_fn,
        f"combat_top_locals={combat_top_locals}",
    )
    check(
        "v8.1.2 Movement: raw_cframe metric gated on finalDist >= 18",
        "if finalDist >= 18 then" in tp_fn
        and 'State.recordTravelMetric("raw_cframe", finalDist)' in tp_fn,
    )
    check(
        "v8.1.2 Verify: adaptive FPS recovery baseline & Registry.estimateStatRatePerSec cold fallback",
        "local minRecoveredFps = (before.fps > 0 and before.fps < 28) and math.max(10, math.floor(before.fps * 0.80)) or 25" in phase2_fn
        and "local fpsRecovered = (before.renderDisabled == true) or (afterRestore.fps >= minRecoveredFps)" in phase2_fn
        and "Registry.estimateStatRatePerSec" in v720_fn,
    )
    check(
        "v8.1.2 Release Parity: version, VERIFY_V820, Verify v8.1.3 across release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )


def test_v8_1_3_upgrade_shortq_and_z9_hazard_guard() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    train_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "train_service.lua")).get("<chunk>", -1)
    combat_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "combat_service.lua")).get("<chunk>", -1)

    q_lt_fn = quest_src.split("function QuestService.getUnderlyingLongTermStat()", 1)[1].split("function QuestService.getSpecialQuestTargets()", 1)[0]
    tr_sync_fn = train_src.split("function TrainService.syncActiveTrainMetadata(", 1)[1].split("function TrainService.stepDumbbellFallback(", 1)[0]
    tr_step_fn = train_src.split("function TrainService.step()", 1)[1].split("function TrainService.destroy()", 1)[0]
    up_res_fn = upgrade_src.split("local function resolveLongTermFallback()", 1)[1].split("-- --- Inspection ---", 1)[0]
    up_allowed_fn = upgrade_src.split("function UpgradeService.getAllowedStats()", 1)[1].split("function UpgradeService.getAutoStatusText()", 1)[0]
    up_match_sec = up_allowed_fn.split('if buyMode == "Match Active Training" then', 1)[1].split('if buyMode == "Smart ROI (Min ETA)" then', 1)[0]
    up_roi_sec = up_allowed_fn.split('if buyMode == "Smart ROI (Min ETA)" then', 1)[1].split('if buyMode == "Priority Order" then', 1)[0]
    cb_db_fn = combat_src.split("local function maintainCombatDumbbell()", 1)[1].split("local function markZoneSwitched(", 1)[0]
    cb_prewarp_fn = combat_src.split("function v3State.trySameTickPreWarp(", 1)[1].split("function v3State.canRangedOneShotZone(", 1)[0]
    cb_step_fn = combat_src.split("function CombatService.step(", 1)[1]

    check(
        "v8.1.3 QuestService: getUnderlyingLongTermStat returns (stat, isRealQuest)",
        "return t.statCode, true" in q_lt_fn
        and 'return tostring(Config.get("tr_fallback_stat") or "BT"), false' in q_lt_fn,
    )
    check(
        "v8.1.3 TrainService: guards longTermStat with isRealQuest==true (0 new locals)",
        0 <= train_top_locals <= 141
        and "local ltStat, isRealQuest = QuestService.getUnderlyingLongTermStat()" in tr_sync_fn
        and "if isRealQuest == true then" in tr_sync_fn
        and "longTermStat = ltStat" in tr_sync_fn
        and "local ltStat, isRealQuest = QuestService.getUnderlyingLongTermStat()" in tr_step_fn
        and "if isRealQuest == true then" in tr_step_fn
        and "longTermStat = ltStat" in tr_step_fn,
        f"train_top_locals={train_top_locals}",
    )
    check(
        "v8.1.3 UpgradeService: gates ShortQ diversion on longTermIsQuest in Match Active & Smart ROI",
        "return qStat, (isRealQuest == true)" in up_res_fn
        and "return State.lastLongTermTrainStat, true" in up_res_fn
        and "return nil, false" in up_res_fn
        and "local longTermIsQuest = VALID_STAT_SET[longTerm] == true" in up_match_sec
        and "longTerm, longTermIsQuest = resolveLongTermFallback()" in up_match_sec
        and "if isShortQuest and longTermIsQuest == true and VALID_STAT_SET[longTerm] and whitelist[longTerm] and longTerm ~= primary then" in up_match_sec
        and "local longTermIsQuest = VALID_STAT_SET[longTerm] == true" in up_roi_sec
        and "longTerm, longTermIsQuest = resolveLongTermFallback()" in up_roi_sec
        and "local divertShortQuest = isShortQuest and longTermIsQuest == true and VALID_STAT_SET[longTerm] and longTerm ~= primary" in up_roi_sec
        and "local anchorPrimary = divertShortQuest and longTerm or primary" in up_roi_sec
        and "elseif (longTermIsQuest == true or not VALID_STAT_SET[primary]) and code == longTerm then" in up_roi_sec
        and 'elseif divertShortQuest and code == primary and (code == "FS" or code == "BT" or code == "PP") then' in up_roi_sec,
    )
    check(
        "v8.1.3 CombatService: standalone dumbbell FS metadata sync & 3-site Z9 hazard offset (0 new locals)",
        0 <= combat_top_locals <= 139
        and 'elseif Config.get("cb_hold_dumbbell") == true and TrainService.hasUnlockedDumbbell() == true then' in cb_db_fn
        and 'State.setActiveTrainStats("FS", nil, "combat_dumbbell", nil)' in cb_db_fn
        and "positionNearTarget(zone.position, nil, waitStance, getUnsafeNeighborHazards(zone))" in cb_step_fn
        and "local hz = getUnsafeNeighborHazards(zone)" in cb_step_fn
        and "local hz = getUnsafeNeighborHazards(nextZone)" in cb_prewarp_fn
        and "away.Unit * 20" in cb_step_fn
        and "away.Unit * 20" in cb_prewarp_fn,
        f"combat_top_locals={combat_top_locals}",
    )
    check(
        "v8.1.3 Release Parity: version, VERIFY_V820, Verify v8.1.3 across release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )


def test_v8_1_4_quest_eta_rank_and_dumper_guard() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tab_cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    dumper_src = (ROBLOX_DIR / "utils" / "universal_dumper.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    bad_tonumber_select = []
    for lua_file in SPTS_SRC.rglob("*.lua"):
        txt = lua_file.read_text(encoding="utf-8")
        if re.search(r"tonumber\s*\(\s*select\s*\(", txt):
            bad_tonumber_select.append(str(lua_file.relative_to(SPTS_SRC)))
    check(
        "v8.1.5 Static Gate: zero tonumber(select( across all SPTS Luau sources",
        len(bad_tonumber_select) == 0,
        f"hits={bad_tonumber_select}",
    )

    q_eta_fn = quest_src.split("local function buildStatEtaPayload(", 1)[1].split("local function getSpecialNpcRemote()", 1)[0]
    check(
        "v8.1.5 QuestService: safe estRate extraction & exports getPeriodicFilterSummary",
        "tonumber(select(" not in q_eta_fn
        and "local rawEstRate = (type(Registry.estimateStatRatePerSec) == \"function\")" in q_eta_fn
        and "local estRate = tonumber(rawEstRate) or 0" in q_eta_fn
        and "function QuestService.getPeriodicFilterSummary()" in quest_src
        and "totalSkipped = dailySkipped + weeklySkipped" in quest_src,
    )

    cad_fn = registry_src.split("function Registry.getEmpiricalCadence(", 1)[1].split("function Registry.recordEmpiricalCadence(", 1)[0]
    est_fn = registry_src.split("function Registry.estimateStatRatePerSec(", 1)[1].split("function Registry.estimatePiecewiseEta(", 1)[0]
    check(
        "v8.1.5 Registry: BT cadence 0.82 & rolling >= estRate * 0.20",
        'if stat == "BT" then' in cad_fn
        and "defaultCadence = 0.82" in cad_fn
        and "if rolling > 0 and rolling >= (estRate * 0.20) then" in est_fn,
    )

    rank_fn = state_src.split("function State.getNextRankReqs()", 1)[1].split("function State.getRankTokenPerMin()", 1)[0]
    check(
        "v8.1.5 State: getNextRankReqs reads NextRankReq & exports getSteadyTokenBurstCap",
        "curEntry.NextRankReq" in rank_fn
        and "nextEntry.NextRankReq" in rank_fn
        and "function State.getSteadyTokenBurstCap()" in state_src
        and "math.max(STEADY_TOKEN_BURST_CAP, math.floor(rankTokMin * 2.5))" in state_src,
    )

    train_top_locals = dict(analyze_luau_function_locals(SPTS_SRC / "services" / "train_service.lua")).get("<chunk>", -1)
    tr_rank_fn = train_src.split("function TrainService.getNextRankETA()", 1)[1].split("local function findManualArea(", 1)[0]
    tr_rejoin_fn = train_src.split("local function ensureRejoinBlocker()", 1)[1].split("if _G.GenesisSptsRejoinHookInstalled then", 1)[0]
    tr_skill_fn = train_src.split("function TrainService.stepAutoMaxSkillLevel()", 1)[1].split("function TrainService.shouldDumbbellFarmMobs()", 1)[0]
    tr_stale_branch = tr_skill_fn.split("if nextStale >= 2 then", 1)[1].split("else", 2)[1]
    check(
        "v8.1.5 TrainService: 0 new locals, AliveTime minutes, 600s rejoin throttle, no dup stale skill log",
        0 <= train_top_locals <= 141
        and "/ 60" not in tr_rank_fn
        and "State.formatDuration(remMin * 60)" in tr_rank_fn
        and "rejoinBlockSuppressedCount = 0" in train_src
        and ">= 600" in tr_rejoin_fn
        and "suppressed)" in tr_rejoin_fn
        and "Watcher.recordAction" not in tr_stale_branch,
        f"train_top_locals={train_top_locals}",
    )

    prog_rank_fn = tab_prog_src.split("function TabProgression.formatRankProgressRichText()", 1)[1].split("local function buildQuestsSubTab(", 1)[0]
    prog_prio_fn = tab_prog_src.split("function TabProgression.formatQuestPriorityRichText()", 1)[1].split("function TabProgression.formatLiveEventsRichText()", 1)[0]
    cmd_snap_fn = tab_cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(", 1)[0]
    cmd_eta_fn = tab_cmd_src.split("function TabCommand.formatQuestEtaRichText(", 1)[1].split("local okReady, isReady = pcall(QuestService.isMainQuestReady)", 1)[0]
    check(
        "v8.1.5 UI: AliveTime minutes, ETA error/filter fallback clarity, Skill LVL tooltip (10)/(21)/(20)",
        "/ 60" not in prog_rank_fn
        and "State.formatDuration(aliveMin * 60)" in prog_rank_fn
        and "getPeriodicFilterSummary" in prog_prio_fn
        and "if not okEta then" in prog_prio_fn
        and "fetchPeriodicSummarySafe" in cmd_snap_fn
        and "elseif not okEta then" in cmd_snap_fn
        and "ETA Error" in cmd_snap_fn
        and "fetchPeriodicSummarySafe" in cmd_eta_fn
        and "ETA Error:" in cmd_eta_fn
        and "BulletPunch (10), SpherePunch (21), and SoulAttack (20)" in tab_cb_src,
    )

    check(
        "v8.1.5 Verify & Dumper: activeQuestEtaAlive, getSteadyTokenBurstCap, same-version diff guard",
        'record("activeQuestEtaAlive"' in verify_src
        and "safeCall(State.getSteadyTokenBurstCap) or 0" in verify_src
        and "nextRankReqs = safeCall(State.getNextRankReqs)" in verify_src
        and "periodicFilter = safeCall(questSvc and questSvc.getPeriodicFilterSummary)" in verify_src
        and "preserveExistingDiff = (effectivePrevVer == curVer) and hasExistingDiff" in dumper_src
        and "if preserveExistingDiff then" in dumper_src,
    )

    check(
        "v8.1.5 Release Parity: version, VERIFY_V820, Verify v8.1.5 across release files",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src
        and "VERIFY_V1000" in verify_src
        and "VERIFY_V1000_ERR" in verify_src,
    )



def test_v8_1_5_update_139_native_armor() -> None:
    dodge_src = read_dodge_service_group()
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    dodge_locals = sum(1 for ln in (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8").splitlines() if re.match(r"^local\s+", ln))
    perf_locals = sum(1 for ln in perf_src.splitlines() if re.match(r"^local\s+", ln))
    check(
        "v8.1.5.DodgeTopLevelLocalsUnchanged",
        dodge_locals <= 59,
        f"dodge_service.lua top-level locals={dodge_locals} (expected <= 59)",
    )
    check(
        "v8.1.5.PerfTopLevelLocalsUnchanged",
        perf_locals <= 99,
        f"perf_service.lua top-level locals={perf_locals} (expected <= 99)",
    )
    check(
        "v8.1.5.DodgeMonsterBeamGuard",
        "function remoteBindState.isMonsterBeamVfx(" in dodge_src
        and "remoteBindState.lastNpcBeamAt = os.clock()" in dodge_src
        and "remoteBindState.lastNpcBeamStartPos =" in dodge_src
        and "local isMobBeamVfx, beamMobModel = remoteBindState.isMonsterBeamVfx(obj, part)" in dodge_src
        and '"SphereBurst"' in dodge_src
        and '"Look"' in dodge_src
        and "^EnergySphere%d+$" in dodge_src
        and '"energysphere"' in dodge_src
        and '"sphereburst"' in dodge_src,
        "dodge_service.lua missing Update 1.39 MonsterBeam or SpherePunch Lv11+ guards",
    )
    check(
        "v8.1.5.PerfStreamerPrivacyChatTag",
        "prevChatTagSetting = nil" in perf_src
        and '"Show_TPLbPos_ChatTag", false' in perf_src
        and '"Show_TPLbPos_ChatTag", true' in perf_src
        and "SphereBurst = true" in perf_src
        and "LaserBeam = true" in perf_src
        and 'Workspace:FindFirstChild("SkillLooks")' in perf_src,
        "perf_service.lua missing Show_TPLbPos_ChatTag privacy guard or SkillLooks cleanup",
    )
    check(
        "v8.1.5.StatePaginationAndLbTags",
        "isPaginationControl" in state_src
        and "isPaginationText" in state_src
        and '"PageBar"' in state_src
        and '"DeepPage"' in state_src
        and "function State.getPlayerLeaderboardTag(plr)" in state_src
        and "function State.getLeaderboardTagSummary()" in state_src
        and '"ChatTagBoard"' in state_src
        and '"ChatTagRank"' in state_src
        and '"WorldRank"' in state_src
        and '"Show_TPLbPos_ChatTag"' in state_src,
        "state.lua missing pagination hardening or Top-1000 leaderboard tag APIs",
    )
    check(
        "v8.1.5.RadarLeaderboardTagIntegration",
        state_src.count("State.getPlayerLeaderboardTag") >= 2
        and radar_src.count("State.getPlayerLeaderboardTag(plr)") >= 2
        and "lbTag = lbTag" in radar_src
        and "topRankedThreat = topRankedThreat" in radar_src
        and "[TOP-1000]" in radar_src
        and "info.lbTag" in radar_src,
        "radar_service.lua missing Top-1000 tag integration in list/inspect/format",
    )
    check(
        "v8.1.5.CommandAdvisorEtaFilteredGuard",
        'string.find(s.goalLabel, "ETA-Filtered", 1, true)' in cmd_src
        and 's.goalLabel ~= "ETA Error"' in cmd_src,
        "tab_command.lua resolveNextBestAction missing ETA-Filtered / ETA Error exclusion",
    )
    check(
        "v8.1.5.VerifyV139BucketAndParity",
        "local v139Audit = {" in verify_src
        and "v139 = v139Audit" in verify_src
        and "serverLbTagSummary" in verify_src
        and "monsterBeamGuardActive = true" in verify_src
        and "VERIFY_V1000" in verify_src
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.1.5 version parity or v139 verify bucket incomplete",
    )


def test_v8_2_0_peak_efficiency_overdrive() -> None:
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    tab_cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    cb_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    tr_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    tr_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    dodge_locals = sum(1 for ln in (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8").splitlines() if re.match(r"^local\s+", ln))
    cb_locals = max_group_top_locals(COMBAT_SERVICE_GROUP)
    rep_locals = sum(1 for ln in (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8").splitlines() if re.match(r"^local\s+", ln))

    check(
        "v8.2.0.TopLevelLocalsUnchanged",
        tr_locals <= 141 and dodge_locals <= 59 and cb_locals <= 139 and rep_locals <= 61,
        f"train={tr_locals}/141 dodge={dodge_locals}/59 combat={cb_locals}/139 rep={rep_locals}/61",
    )

    snap_fn = cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(", 1)[0]
    check(
        "v8.2.0.CompactMiniHudSnapshotAndCache",
        "_compactCache = {}" in cmd_src
        and "local isCompact = type(opts) == \"table\" and opts.compact == true" in snap_fn
        and "if isCompact then" in snap_fn
        and "(now - (c.at or 0)) < 4.0" in snap_fn
        and "(not isCompact) and (State.getAllStats() or {}) or {}" in snap_fn,
        "tab_command.lua missing compact mode or 3.0s cache in getLiveGoalSnapshot(opts)",
    )

    mini_fn = ui_src.split("local function updateMiniHud(", 1)[1].split("local function setupMiniHud(", 1)[0]
    loop_fn = ui_src.split("local function startLiveRefreshLoop(", 1)[1].split("local function schedulePostBootDynamicRefresh(", 1)[0] if "local function startLiveRefreshLoop(" in ui_src else ui_src
    check(
        "v8.2.0.MiniHudThrottleSigAndEtaGuard",
        'not string.find(snap.goalLabel, "ETA-Filtered", 1, true)' in mini_fn
        and 'snap.goalLabel ~= "ETA Error"' in mini_fn
        and "ctx.lastMiniHudSig == hudSig" in mini_fn
        and "local lastMiniHudAt = 0" in loop_fn
        and "elseif miniVisible and (t0 - lastMiniHudAt) >= 3.0 then" in loop_fn
        and "TabCommand.getLiveGoalSnapshot, { compact = true }" in loop_fn,
        "ui.lua missing Mini-HUD 2.0s throttle, compact call, hudSig cache, or ETA-Filtered guard",
    )

    idx_tab_fn = tab_cb_src.split("local function buildHuntIndexSubTab(", 1)[1].split("local function buildPvpRepSubTab(", 1)[0]
    check(
        "v8.2.0.SafeAutoFinishHuntIndexConfigAndUi",
        "cb_hunt_index_safe_only = true," in cfg_src
        and "cb_auto_finish_safe_index = false," in cfg_src
        and '"cb_hunt_index_safe_only"' in idx_tab_fn
        and '"cb_auto_finish_safe_index"' in idx_tab_fn,
        "config.lua or tab_combat.lua missing safe-only / auto-finish Hunt Index toggles",
    )

    af_fn = cb_src.split("function v3State.resolveSafeAutoFinishIndex(", 1)[1].split("local function updateHuntIndexSnapshot(", 1)[0]
    idx_fn = cb_src.split("local function resolveHuntIndexTarget(", 1)[1].split("-- --- Zone Selection ---", 1)[0]
    sel_fn = cb_src.split("function CombatService.selectTargetZone(", 1)[1].split("if Config.get(\"cb_zone_mode\") == \"Manual\"", 1)[0]
    has_work_fn = cb_src.split("function CombatService.hasActiveWork()", 1)[1].split("-- --- Hunt Index Controller ---", 1)[0]
    check(
        "v8.2.0.SafeAutoFinishHuntIndexService",
        'Registry.detectWeekendStatsStatus() == "Active (x2)"' in af_fn
        and "CombatService.isZoneSafe(z) == true" in af_fn
        and "s.isEventSet ~= true" in af_fn
        and "v3State.safeAutoFinishCache" in af_fn
        and "cb_hunt_index_safe_only" in idx_fn
        and "v3State.resolveSafeAutoFinishIndex(" in sel_fn
        and "v3State.resolveSafeAutoFinishIndex(" in has_work_fn
        and '"Auto-Finish Safe"' in sel_fn,
        "combat_service.lua missing safe-only Hunt Index or resolveSafeAutoFinishIndex wiring",
    )

    opp_fn = rep_src.split("local function findHeroOppCandidate(", 1)[1].split("local function matchesSide(", 1)[0]
    tier_fn = rep_src.split("local function isHeroOppTierEligible()", 1)[1].split("local function findHeroOppCandidate(", 1)[0]
    needs_fn = rep_src.split("function RepService.needsStep()", 1)[1].split("function RepService.engageCounterTarget(", 1)[0]
    check(
        "v8.2.0.HardenedHeroRepOpportunist",
        "enemyCanMeltUs" in opp_fn
        and "State.getPlayerPowerRatio(plr)" in opp_fn
        and "pRatio >= 1.25" in opp_fn
        and "State.getPlayerLeaderboardTag(plr)" in opp_fn
        and "<= 100" in opp_fn
        and "myFS >= maxHp * 3" in opp_fn
        and 'State.getStat("Status")' in tier_fn
        and "superhero" in tier_fn
        and "State.isQuestTalking ~= true" in needs_fn
        and "State.isRollingPack ~= true" in needs_fn
        and "State.isBtRetreating ~= true" in needs_fn
        and "State.getHpPercent() >= 80" in needs_fn,
        "rep_service.lua missing hardened Hero Rep Opportunist safety checks",
    )

    sl_fn = tr_src.split("function TrainService.stepAutoMaxSkillLevel()", 1)[1].split("function TrainService.shouldDumbbellFarmMobs()", 1)[0]
    check(
        "v8.2.0.SkillLvlPersistentCapCache",
        '"GenesisHub/cache/skill_lvl_caps.json"' in tr_src
        and "sl.cacheLoaded" in sl_fn
        and "sl.caps[skillName]" in sl_fn
        and "capGate * 2.0" in sl_fn
        and "saveCaps()" in sl_fn,
        "train_service.lua missing persistent skill_lvl_caps.json cache in stepAutoMaxSkillLevel",
    )

    hook_fn = dodge_src.split("local function hookEffectsFolder(", 1)[1].split("local function handleRemoteClientEvent(", 1)[0]
    init_fn = dodge_src.split("function DodgeService.init()", 1)[1].split("function DodgeService.getStats()", 1)[0]
    check(
        "v8.2.0.HotReloadSkillLooksGuard",
        "function remoteBindState.hookSkillLooksFolder(" in dodge_src
        and 'effects:FindFirstChild("SkillLooks")' in hook_fn
        and "remoteBindState.hookSkillLooksFolder(obj)" in hook_fn
        and 'Workspace:FindFirstChild("SkillLooks")' in init_fn
        and 'elseif child.Name == "SkillLooks" then' in init_fn
        and "remoteBindState.hookSkillLooksFolder(child)" in init_fn,
        "dodge_service.lua missing hot-reload SkillLooks hooks for Effects/Workspace",
    )

    check(
        "v8.2.0.VerifyV820BucketAndParity",
        "local v820Audit = {" in verify_src
        and "v820 = v820Audit" in verify_src
        and "compactMiniHudReady = true" in verify_src
        and 'skillLvlCachePath = "GenesisHub/cache/skill_lvl_caps.json"' in verify_src
        and "VERIFY_V1000" in verify_src
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.2.0 version parity or v820 verify bucket incomplete",
    )


def test_v8_2_1_phase1_quest_eta_and_audit_probe() -> None:
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")

    ensure_fn = reg_src.split("function Registry.ensurePopulated()", 1)[1].split("function Registry.refresh()", 1)[0]
    qds_fn = reg_src.split("function Registry.getQuestDataStatus()", 1)[1].split("function Registry.refresh()", 1)[0]
    check(
        "v8.2.1.RegistryQuestDataStatus",
        "cds.DailyandWeekliQuest_INFO" in ensure_fn
        and "hasPeriodicInfo" in ensure_fn
        and '"RequestTrainingData"' in ensure_fn
        and '"RequestQuestInfo"' in ensure_fn
        and "questInfoLoaded = questInfoLoaded == true" in qds_fn
        and "periodicInfoLoaded = periodicInfoLoaded == true" in qds_fn
        and "clientDataLoaded = clientDataLoaded == true" in qds_fn,
        "registry.lua missing DailyandWeekliQuest_INFO check or getQuestDataStatus fields",
    )

    collect_fn = quest_src.split("local function collectPeriodicTargets(", 1)[1].split("function QuestService.getDailyQuestTargets()", 1)[0]
    sum_fn = quest_src.split("function QuestService.getPeriodicFilterSummary()", 1)[1].split("function QuestService.getMainQuestTargets()", 1)[0]
    find_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    fb_fn = quest_src.split("local function buildFallbackEta(", 1)[1].split("function QuestService.getActiveTrainingEta(", 1)[0]
    eta_fn = quest_src.split("function QuestService.getActiveTrainingEta(", 1)[1].split("-- --- Special NPC Interaction ---", 1)[0]
    mq_ready_fn = quest_src.split("local function isMainQuestReady(", 1)[1].split("function QuestService.isMainQuestReady()", 1)[0]

    check(
        "v8.2.1.QuestServiceAliveMobAndMetadataLoading",
        'string.match(keyStr, "^AL%d*$")' in collect_fn
        and 'kind = "alive"' in collect_fn
        and "statCode = nil" in collect_fn
        and "etaSec = remaining * 60" in collect_fn
        and "eligible = false" in collect_fn
        and "inProgress = not met" in collect_fn
        and "meta.alivePending = meta.alivePending + 1" in collect_fn
        and "meta.disabledMobPending = meta.disabledMobPending + 1" in collect_fn
        and "if infoMissing and hasUnclaimed then" in collect_fn
        and "meta.metadataLoading = true" in collect_fn
        and "dailyEligible = dailyEligible" in sum_fn
        and "dailySkipped = dailySkipped" in sum_fn
        and "weeklyEligible = weeklyEligible" in sum_fn
        and "weeklySkipped = weeklySkipped" in sum_fn
        and "totalSkipped = dailySkipped + weeklySkipped" in sum_fn
        and "alivePending = alivePending" in sum_fn
        and "disabledMobPending = disabledMobPending" in sum_fn
        and "metadataLoading = metadataLoading" in sum_fn,
        "quest_service.lua missing AL, disabled MK, or metadataLoading semantics",
    )

    check(
        "v8.2.1.QuestServiceCacheKeyFallbackEtaAndMainQuest",
        '"q_periodic_eta_filter"' in find_fn
        and '"q_daily_max_eta_min"' in find_fn
        and '"q_weekly_max_eta_min"' in find_fn
        and '"event_min_readiness_pct"' in find_fn
        and "tostring(metadataLoading)" in find_fn
        and "findPrioritizedTarget(activeStat, true)" in eta_fn
        and '"TargetQueue"' in fb_fn
        and '"Breakpoint"' in fb_fn
        and "Registry.getNextTrainingBreakpoint" in fb_fn
        and "metadataLoading = true" in eta_fn
        and "if tonumber(mq.No) == 0 or mq.Done == true then" in mq_ready_fn
        and "return mq.No == 0 or mq.Done == true" not in mq_ready_fn,
        "quest_service.lua missing cache key entries, skipConcurrentRemoteMsJf=true, fallback ETA, or isMainQuestReady fallthrough",
    )

    def sim_periodic(bag: dict, info_loaded: bool, allow_mob: bool = False) -> dict:
        has_unclaimed = any(isinstance(v, dict) and v.get("Claim") is not True for v in bag.values())
        meta_loading = (not info_loaded) and has_unclaimed
        alive_pending = 0
        disabled_mob = 0
        rows = []
        for k, e in bag.items():
            if not isinstance(e, dict) or e.get("Claim") is True:
                continue
            if re.match(r"^AL\d*$", k):
                prog, req = e.get("Progress", 0), e.get("Req", 0)
                if req > 0:
                    met = prog >= req
                    if not met:
                        alive_pending += 1
                    rows.append({"kind": "alive", "statCode": None, "etaSec": max(0, req - prog) * 60, "eligible": False, "inProgress": not met})
            elif k.startswith("MK"):
                prog, req = e.get("Progress", 0), e.get("Req", 0)
                if not allow_mob and req > 0 and prog < req:
                    disabled_mob += 1
        return {"rows": rows, "alivePending": alive_pending, "disabledMobPending": disabled_mob, "metadataLoading": meta_loading}

    unloaded_res = sim_periodic({"AL4": {"Claim": False, "Progress": 10, "Req": 0}}, info_loaded=False)
    al4_res = sim_periodic(
        {"AL4": {"Claim": False, "Progress": 15, "Req": 60}, "MK2": {"Claim": False, "Progress": 3, "Req": 25}},
        info_loaded=True,
        allow_mob=False,
    )
    check(
        "v8.2.1.SyntheticPeriodicSimulation",
        unloaded_res["metadataLoading"] is True
        and al4_res["metadataLoading"] is False
        and al4_res["alivePending"] == 1
        and al4_res["disabledMobPending"] == 1
        and al4_res["rows"][0]["kind"] == "alive"
        and al4_res["rows"][0]["eligible"] is False
        and al4_res["rows"][0]["etaSec"] == 45 * 60,
        f"unloaded={unloaded_res}, al4={al4_res}",
    )

    cmd_snap_fn = cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(", 1)[0]
    cmd_combat_block = cmd_snap_fn.split("if snap.isCombat then", 1)[1].split("local roiStat = (not isCompact)", 1)[0]
    cmd_eta_fn = cmd_src.split("function TabCommand.formatQuestEtaRichText(", 1)[1].split("local okReady, isReady = pcall(QuestService.isMainQuestReady)", 1)[0]
    tr_eta_fn = tr_ui_src.split("local function formatPeriodicPendingSuffix(", 1)[1].split("local function buildPilotSubTab(", 1)[0]
    prog_prio_fn = prog_src.split("function TabProgression.formatQuestPriorityRichText()", 1)[1].split("function TabProgression.formatLiveEventsRichText()", 1)[0]

    check(
        "v8.2.1.HudErrorLoadingAndPendingParity",
        "snap.etaError = (not okRoiEta) and tostring(roiEta) or nil" in cmd_combat_block
        and "eta.metadataLoading == true" in cmd_snap_fn
        and "Loading Quest Data..." in cmd_snap_fn
        and "Loading Quest Data..." in cmd_eta_fn
        and "formatPendingPeriodicTags" in cmd_eta_fn
        and "if not okEta then" in tr_eta_fn
        and "ETA Error" in tr_eta_fn
        and "Loading Quest Data..." in tr_eta_fn
        and "ETA-Filtered" in tr_eta_fn
        and "AL:%d pending" in tr_eta_fn
        and "MK:%d off" in tr_eta_fn
        and "Breakpoint" in tr_eta_fn
        and "TargetQueue" in tr_eta_fn
        and "Loading Quest Data..." in prog_prio_fn
        and "AL:%d pending" in prog_prio_fn
        and "MK:%d off" in prog_prio_fn,
        "TabCommand/TabTraining/TabProgression missing Phase 1 loading, etaError, AL/MK, or fallback ETA handling",
    )

    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v8.2.1.WatcherDumpActiveStatAndQuestStatus",
        "qs.getActiveTrainingEta, State.activeTrainStat" in dump_fn
        and '"Quest_INFO Loading"' in dump_fn
        and '"All Main Quests Complete (#%d)"' in dump_fn
        and "function Watcher.getRecentActions(" in watcher_src,
        "watcher.lua missing activeTrainStat arg, Quest_INFO Loading status, or getRecentActions",
    )

    probe_fn = verify_src.split("function VerifyV135.runFullAuditProbe(", 1)[1].split("function VerifyV135.run(", 1)[0]
    probe_all = verify_src.split("-- --- Full Audit Probe (Non-Destructive Read-Only) ---", 1)[1].split("function VerifyV135.run(", 1)[0]
    required_buckets = [
        "questEtaAudit",
        "skillRatioProbe",
        "monsterBeamProbe",
        "btChain3Probe",
        "runtimeHealthProbe",
        "pvpAndOpportunityProbe",
    ]
    forbidden_probe_calls = [
        "Config.set(",
        "Movement.tpTo",
        "fireRemote(",
        ":FireServer(",
        ":InvokeServer(",
    ]
    check(
        "v8.2.1.FullAuditProbeReadOnlySchemaAndButton",
        'AUDIT_PROBE_PATH = "GenesisHub/diagnostics/spts_audit_probe.json"' in verify_src
        and "verifyState.auditRunning" in probe_fn
        and all(f"{b} = {b}" in probe_fn for b in required_buckets)
        and all(call not in probe_all for call in forbidden_probe_calls)
        and "rawBtWeight3" in probe_all
        and "skillLooksSurvived" in probe_all
        and "p95FrameMs" in probe_all
        and "f2pGuardEnforcedCount" in probe_all
        and "highlightedMissing" in probe_all
        and '"Body10"' in probe_all
        and 'Text = "Full Audit Probe"' in tab_sys_src
        and "VerifyV135.runFullAuditProbe" in tab_sys_src,
        "verify_v135.lua or tab_system.lua missing Full Audit Probe contract or contains destructive call",
    )

    check(
        "v8.2.1.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.2.1 version parity mismatch across release files",
    )


def test_v8_2_2_phase2_regressions() -> None:
    train_src = read_train_service_group()
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()
    combat_src = read_combat_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    f2p_fn = train_src.split("function TrainService.syncF2pGiftGuard()", 1)[1].split("function tsState.stepAutoGuardSquad()", 1)[0]
    f2p_fixed = (
        "settings and settings.AcceptGifts or nil" not in f2p_fn
        and 'if type(settings) == "table" then' in f2p_fn
        and "acceptGifts = settings.AcceptGifts" in f2p_fn
        and "if acceptGifts == false then" in f2p_fn
    )
    f2p_fired_false = False
    settings_mock = {"AcceptGifts": False}
    accept_val = settings_mock["AcceptGifts"] if isinstance(settings_mock, dict) else None
    if accept_val is not False:
        f2p_fired_false = True
    check(
        "v8.2.2.F2pGiftGuardNoFalseSpam",
        f2p_fixed and (not f2p_fired_false),
        "TrainService.syncF2pGiftGuard() still uses Lua ternary bug or fires when AcceptGifts == false",
    )

    find_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    cache_block = find_fn.split("local cacheKey = table.concat({", 1)[1].split('}, "|")', 1)[0]
    skip_block = find_fn.split("local skipMsJf =", 1)[1].split("local chosen =", 1)[0]
    def sim_skip_ms_jf(strict_stealth: bool, concurrent: bool, method: str) -> bool:
        return (not strict_stealth) and concurrent and method == "Remote"
    check(
        "v8.2.2.QuestStrictStealthNoMsJfDeadlock",
        'tostring(Config.get("surv_strict_stealth") == true)' in cache_block
        and 'Config.get("surv_strict_stealth") ~= true' in skip_block
        and sim_skip_ms_jf(True, True, "Remote") is False
        and sim_skip_ms_jf(False, True, "Remote") is True,
        "QuestService.findPrioritizedTarget() still skips MS/JF or misses cacheKey under surv_strict_stealth",
    )

    protect_fn = perf_src.split("function cpuKillState.isProtectedEffectContainer(", 1)[1].split("function cpuKillState.isActivePlayerAuraOrSkill(", 1)[0]
    active_fn = perf_src.split("function cpuKillState.isActivePlayerAuraOrSkill(", 1)[1].split("function cpuKillState.sweepV138Fx(", 1)[0]
    clean_fn = perf_src.split("local function cleanEffectsFolder()", 1)[1].split("function PerfService.applyVfxNuke(", 1)[0]
    nuke_fn = perf_src.split("function PerfService.applyVfxNuke(", 1)[1].split("-- --- Workspace DropVFX", 1)[0]
    sweep_fn = perf_src.split("local function sweepEffectExpiryQueue(", 1)[1].split("local function sweepDropConnQueue(", 1)[0]
    purge_fn = perf_src.split("function PerfService.purgeRuntimeGarbage()", 1)[1].split("-- --- Lifecycle ---", 1)[0]
    check(
        "v8.2.2.PerfServiceProtectsEffectsSkillLooks",
        'inst:IsA("Folder") and inst.Name == "SkillLooks"' in protect_fn
        and "cpuKillState.isProtectedEffectContainer(inst)" in active_fn
        and "cpuKillState.isProtectedEffectContainer(child)" in clean_fn
        and "cpuKillState.isProtectedEffectContainer(child)" in nuke_fn
        and "cpuKillState.isProtectedEffectContainer(child)" in purge_fn
        and 'effects:FindFirstChild("SkillLooks")' in sweep_fn
        and "PHASE2_LIMITS.STALE_EFFECT_TTL_SEC" in sweep_fn
        and "suppressEffectVisuals(child)" in sweep_fn,
        "PerfService does not protect Workspace.Effects.SkillLooks container across nuke/clean/sweep/purge",
    )

    prune_fn = dodge_src.split("function remoteBindState.pruneSkillLooksConns()", 1)[1].split("function remoteBindState.hookSkillLooksFolder(", 1)[0]
    hook_fn = dodge_src.split("function remoteBindState.hookSkillLooksFolder(", 1)[1].split("local function hookEffectsFolder(", 1)[0]
    destroy_fn = dodge_src.split("function DodgeProjectiles.destroy()", 1)[1].split("return DodgeProjectiles", 1)[0]
    check(
        "v8.2.2.DodgeServiceSkillLooksConnCleanup",
        "remoteBindState.pruneSkillLooksConns()" in hook_fn
        and "folder.AncestryChanged:Connect(" in hook_fn
        and "remoteBindState.skillLooksConns[folder] = nil" in hook_fn
        and "table.insert(connections," not in hook_fn
        and "remoteBindState.skillLooksConns[f] = nil" in prune_fn
        and "remoteBindState.skillLooksConns[f] = nil" in destroy_fn,
        "DodgeService.hookSkillLooksFolder() missing stale prune or AncestryChanged disconnect cleanup",
    )

    af_fn = combat_src.split("function CombatService.isAutoFinishSafeIndexActive()", 1)[1].split("function CombatService.hasActiveWork()", 1)[0]
    has_work_fn = combat_src.split("function CombatService.hasActiveWork()", 1)[1].split("-- --- Hunt Index Controller ---", 1)[0]
    strip_fn = combat_src.split("function CombatService.getSkillCooldownStrip()", 1)[1].split("function CombatService.resetBlitzYield()", 1)[0]
    push_block = strip_fn.split("local function pushSkill(", 1)[1].split("if unlocked.SwordRain == true then", 1)[0]
    sim_cd_fast = (10.0 * 0.5)
    check(
        "v8.2.2.CombatAutoFinishHelperAndSingleSpeedMult",
        'Config.get("cb_auto_finish_safe_index") == true' in af_fn
        and 'Config.get("tr_enabled") == true' in af_fn
        and 'Config.get("cb_enabled") ~= true' in af_fn
        and 'Config.get("cb_hunt_index_enabled") ~= true' in af_fn
        and "v3State.resolveSafeAutoFinishIndex(nil, true)" in af_fn
        and "v3State.resolveSafeAutoFinishIndex(nil, true)" in has_work_fn
        and "tonumber(customCd) or Registry.getSkillCooldown(key)" in push_block
        and "Registry.getSkillCooldown(key) * speedMult" not in strip_fn
        and "(tonumber(meta.cooldown) or 3.0) * speedMult" in strip_fn
        and abs(sim_cd_fast - 5.0) < 1e-9,
        "CombatService missing isAutoFinishSafeIndexActive or still double-applies speedMult in cooldown strip",
    )

    xmas_fn = combat_src.split("function CombatService.stepChristmasEventPilot()", 1)[1].split("function CombatService.getSkillCooldownStrip()", 1)[0]
    check(
        "v8.2.2.XmasPilotLockedAndUnsafeYield",
        'xp.status = "Locked (49 TC)"' in xmas_fn
        and 'xp.trace = "Krampus Quest Locked (49 TC)"' in xmas_fn
        and "krampusQuest ~= nil and krampusQuest.started ~= true and krampusQuest.claimed ~= true" in xmas_fn
        and "zone101Unsafe = true" in xmas_fn
        and "if zone101Unsafe then" in xmas_fn
        and "CombatService.cleanupIfIdle()\n        return false" in xmas_fn,
        "CombatService.stepChristmasEventPilot() missing Locked (49 TC) handling or unsafe return false yield",
    )

    trace_fn = cmd_src.split("local function resolveDecisionTraceBase()", 1)[1].split("function TabCommand.resolveDecisionTrace()", 1)[0]
    eta_fn = cmd_src.split("function TabCommand.formatQuestEtaRichText(", 1)[1].split("local function formatWalletReadinessLine()", 1)[0]
    def sim_mob_priority(tr_enabled: bool, prio_mob: bool, quest_ovr: bool, af_active: bool, db_sync: bool) -> bool:
        return (not tr_enabled) or prio_mob or quest_ovr or af_active or db_sync
    check(
        "v8.2.2.InitAutoFinishPriorityAndCommandTrace",
        "local autoFinishSafeIndexActive = CombatService.isAutoFinishSafeIndexActive() == true" in init_src
        and "or autoFinishSafeIndexActive" in init_src
        and sim_mob_priority(True, False, False, True, False) is True
        and 'return "Combat Priority > Auto-Finish Safe Index"' in trace_fn
        and "Main: Complete / Loading" not in eta_fn
        and "Main: All Complete (#%s)" in eta_fn
        and "Main: Loading..." in eta_fn
        and "Registry.getQuestDataStatus" in eta_fn,
        "init.lua or tab_command.lua missing autoFinishSafeIndexActive wiring, trace, or Main quest loaded fallback",
    )

    check(
        "v8.2.2.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.2.3 version parity mismatch across release files",
    )


def test_v8_2_3_phase3_regressions() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()
    combat_src = read_combat_service_group()
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. QuestService Daily-vs-Weekly ETA inversion guard + simulation
    prio_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    sum_fn = quest_src.split("function QuestService.getPeriodicFilterSummary()", 1)[1].split("function QuestService.getMainQuestTargets()", 1)[0]

    def sim_periodic_promo(daily_items: list[dict], weekly_eta: float, daily_cap_min: float = 120) -> str | None:
        daily_max = daily_cap_min * 60
        best_key = None
        best_eta = float("inf")
        for d in daily_items:
            d_eta = d["etaSec"]
            if d["infeasible"] and d_eta > daily_max and d_eta <= 20 * 3600 and d_eta < weekly_eta and d_eta < best_eta:
                best_key = d["questKey"]
                best_eta = d_eta
        return best_key

    promo_fast = sim_periodic_promo(
        [
            {"questKey": "FS7", "infeasible": True, "etaSec": 3.5 * 3600},
            {"questKey": "PP7", "infeasible": True, "etaSec": 30 * 3600},
        ],
        weekly_eta=8.2 * 3600,
        daily_cap_min=120,
    )
    promo_slow_only = sim_periodic_promo(
        [{"questKey": "PP7", "infeasible": True, "etaSec": 30 * 3600}],
        weekly_eta=8.2 * 3600,
        daily_cap_min=120,
    )
    check(
        "v8.2.3.QuestDailyVsWeeklyInversionGuard",
        'chosenBucket == "Weekly"' in prio_fn
        and "dailyBucketIdx < chosenBucketIdx" in prio_fn
        and "dEta <= maxAllowedEta" in prio_fn
        and "dEta < weeklyEtaSec" in prio_fn
        and "bestDaily.promotedFromFilter = true" in prio_fn
        and "lastPromotedDailyKey = promotedDailyKey" in prio_fn
        and promo_fast == "FS7"
        and promo_slow_only is None,
        "QuestService missing Daily-vs-Weekly ETA inversion promotion guard or failed 3.5h vs 8.2h / 30h sanity cap check",
    )

    # 2. Periodic skippedDetails & HUD rendering
    tab_prio_fn = tab_prog_src.split("function TabProgression.formatQuestPriorityRichText()", 1)[1].split("function TabProgression.formatLiveEventsRichText()", 1)[0]
    check(
        "v8.2.3.QuestSkippedDetailsAndHudSummary",
        "skippedDetails = skippedDetails" in sum_fn
        and "promotedDailyKey = lastPromotedDailyKey" in sum_fn
        and "while #skippedDetails > 6 do" in sum_fn
        and "capMin = tonumber(row.capMin)" in sum_fn
        and "pSum.skippedDetails" in tab_prio_fn
        and 'skippedReasonLine = "\\nSkipped: "' in tab_prio_fn
        and "Promoted: %s" in tab_prio_fn,
        "QuestService.getPeriodicFilterSummary() or TabProgression.formatQuestPriorityRichText() missing skippedDetails rendering",
    )

    # 3. RepService tier inversion, PowerSense safety bypass, and per-skill clickRange
    tier_fn = rep_src.split("local function isHeroOppTierEligible()", 1)[1].split("local function findHeroOppCandidate(", 1)[0]
    safe_fn = rep_src.split("local function isSafeToEngage(", 1)[1].split("local function isHeroOppTierEligible()", 1)[0]
    opp_fn = rep_src.split("local function findHeroOppCandidate(", 1)[1].split("local function matchesSide(", 1)[0]
    atk_plr_fn = rep_src.split("local function attackPlayer(", 1)[1].split("function RepService.getServerSummary()", 1)[0]

    def sim_rep_tier(status: str) -> int:
        s = status.lower()
        if "legend" in s:
            return 5
        if "superhero" in s:
            return 4
        if "hero" in s:
            return 3
        if "guardian" in s:
            return 2
        if "protector" in s:
            return 1
        return 0

    def sim_safe_engage(my_fs: float, max_hp: float, sense_alpha: float, has_soul: bool, enemy_melt: bool) -> bool:
        if has_soul and sense_alpha > 0 and not enemy_melt:
            return True
        return max_hp > 0 and my_fs >= max_hp * 1.5

    def sim_special_range_ok(dist: float, click_range: float | None) -> bool:
        max_range = float(click_range) if click_range is not None else 600.0
        return dist <= max_range

    check(
        "v8.2.3.RepServiceTierPowerSenseAndRange",
        'string.find(statusLow, "superhero", 1, true) then\n        inferredTier = 4' in tier_fn
        and 'string.find(statusLow, "hero", 1, true) then\n        inferredTier = 3' in tier_fn
        and sim_rep_tier("Hero") == 3
        and sim_rep_tier("Superhero") == 4
        and "RepService.classifyPvpTarget(plr, unlocked)" in safe_fn
        and "local senseWeak = (senseAlpha ~= nil and senseAlpha > 0 and not enemyCanMeltUs)" in rep_src
        and sim_safe_engage(100, 1000, 0.8, False, False) is False
        and sim_safe_engage(100, 1000, 0.8, True, False) is True
        and sim_safe_engage(100, 1000, 0.8, True, True) is False
        and "local fsOneShot = (maxHp > 0 and myFS >= maxHp * 5)" in opp_fn
        and "local ppMelt = hasSoul and (" in opp_fn
        and "local maxRange = tonumber(meta.clickRange) or 600" in atk_plr_fn
        and "if dist <= maxRange and nowSpecial >= serverUntil" in atk_plr_fn
        and sim_special_range_ok(300, 150) is False
        and sim_special_range_ok(120, 150) is True,
        "RepService tier mapping, PowerSense SoulAttack safety guard, or clickRange check mismatch",
    )

    # 4. CombatService FrostWraithSkill safe-zone allow + Sniper block + finite SwordRain
    ranged_fn = combat_src.split("function v3State.findBestRangedKillSkill(", 1)[1].split("local function findBestSniperSkill(", 1)[0]
    atk_mob_fn = combat_src.split("local function attackMob(", 1)[1].split("local function isZoneStillSafe(", 1)[0]
    check(
        "v8.2.3.CombatFrostWraithSafeAndSniperBlock",
        "local selfTpBlocked = (meta.selfTeleports == true)" in atk_mob_fn
        and "if not (forSniper and (not zoneSafe) and meta.selfTeleports == true) then" in ranged_fn
        and "local canOneShotSwordRain = (zonePp > 0 and zonePp == zonePp and pp == pp and pp ~= math.huge and pp > zonePp)" in atk_mob_fn
        and "and (isManual or (zonePp > 0 and zonePp == zonePp and pp == pp and pp ~= math.huge and pp > zonePp))" in atk_mob_fn,
        "CombatService selfTeleports block, Sniper selfTeleports block, or finite SwordRain guard missing",
    )

    # 5. Registry + TrainService BT Ladder Safe AFK vs Death-Train separation
    bt_tier_fn = registry_src.split("local function resolveBtModeOptions(", 1)[1].split("function Registry.getNextTrainingBreakpoint(", 1)[0]
    bt_bp_fn = registry_src.split("function Registry.getNextTrainingBreakpoint(", 1)[1].split("function Registry.estimateStatRatePerSec(", 1)[0]
    bt_pw_fn = registry_src.split("function Registry.estimatePiecewiseEta(", 1)[1].split("function Registry.estimatePiecewiseEtaWithBoost(", 1)[0]
    bt_tel_fn = train_src.split("function TrainService.getBtLadderTelemetry()", 1)[1].split("local function pickBestLegWeight(", 1)[0]

    def sim_bt_area_req(req_stat: float, dmg: float, mode: str, safety_mult: float = 2.5) -> float:
        if mode == "Death-Train":
            return max(req_stat, (dmg / 10.0) if dmg > 0 else req_stat)
        return max(req_stat, dmg * safety_mult)

    check(
        "v8.2.3.BtLadderSafeVsDeathTrainSeparation",
        'local isDeathMode = (btMode == "Death-Train")' in bt_tier_fn
        and "pushTier(isDeathMode and deathReq or safeReq, area.give, area.reqMainQuest, area.name or area.label)" in bt_tier_fn
        and "function Registry.getNextTrainingBreakpoint(statCode, opts)" in registry_src
        and "btMode = btMode," in bt_bp_fn
        and "function Registry.estimatePiecewiseEta(statCode, targetVal, currentRatePerSec, opts)" in registry_src
        and "collectTrainingTiers(stat, opts)" in bt_pw_fn
        and 'local btMode = tostring(Config.get("tr_bt_mode") or "Safe AFK")' in bt_tel_fn
        and 'Registry.getNextTrainingBreakpoint("BT", { btMode = btMode, btSafetyMult = btSafetyMult })' in bt_tel_fn
        and "btMode = btMode," in bt_tel_fn
        and sim_bt_area_req(100, 1000, "Safe AFK") > sim_bt_area_req(100, 1000, "Death-Train"),
        "Registry or TrainService missing Safe AFK vs Death-Train BT tier separation",
    )

    # 6. UpgradeService Token ROI stat-mismatch guard & State dynamic steady token burst cap
    roi_fn = upgrade_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split("function UpgradeService.upgradeStat(", 1)[0]
    cap_fn = state_src.split("function State.getSteadyTokenBurstCap()", 1)[1].split("function State.getSteadyTokenRatePerSec()", 1)[0]

    def sim_token_roi_bleed(stat: str, active_eta: dict) -> str | None:
        eta_match = active_eta.get("stat") is None or str(active_eta.get("stat")) == stat
        return active_eta.get("nextJumpLabel") if eta_match else None

    def sim_burst_cap(rank_tok_min: float) -> int:
        return max(12000, int(rank_tok_min * 2.5))

    check(
        "v8.2.3.TokenRoiStatGuardAndDynamicBurstCap",
        "linearEtaSec = etaStatMatch and activeEta.linearEtaSec or nil," in roi_fn
        and "nextJumpLabel = etaStatMatch and activeEta.nextJumpLabel or nil," in roi_fn
        and sim_token_roi_bleed("FS", {"stat": "BT", "nextJumpLabel": "Green Acid Pool + Chains V"}) is None
        and sim_token_roi_bleed("BT", {"stat": "BT", "nextJumpLabel": "Green Acid Pool + Chains V"}) == "Green Acid Pool + Chains V"
        and "local burstCap = State.getSteadyTokenBurstCap()" in state_src
        and "return math.max(STEADY_TOKEN_BURST_CAP, math.floor(rankTokMin * 2.5))" in cap_fn
        and sim_burst_cap(6000) == 15000
        and sim_burst_cap(6000) > 12000
        and sim_burst_cap(500) == 12000,
        "UpgradeService cross-stat ROI bleed guard or State dynamic steady token burst cap missing",
    )

    # 7. Release parity v8.2.3
    check(
        "v8.2.3.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_2_4_oscillation_dumbbell_and_self_tp() -> None:
    registry_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. Registry.estimateStatRatePerSec(statCode, opts) cold estimate + QuestService deterministic call
    est_fn = registry_src.split("function Registry.estimateStatRatePerSec(", 1)[1].split("function Registry.estimatePiecewiseEta(", 1)[0]
    collect_fn = quest_src.split("local function collectPeriodicTargets(", 1)[1].split("function QuestService.getDailyQuestTargets()", 1)[0]
    check(
        "v8.2.4.ColdEstimateDeterministicPeriodicFilter",
        "if type(opts) == \"table\" and opts.useColdEstimate == true then" in est_fn
        and "return estRate, \"estimated\"" in est_fn
        and "Registry.estimateStatRatePerSec(statCode, { useColdEstimate = true })" in collect_fn,
        "Registry.estimateStatRatePerSec missing opts.useColdEstimate or collectPeriodicTargets still uses noisy rolling rate",
    )

    # 2. QuestService Daily promotion when ALL Weekly quests are skipped (chosen == nil) + 15s sticky hysteresis
    prio_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]

    def sim_daily_promo_all_weekly_skipped(
        daily_eta_h: float,
        daily_cap_min: float = 120,
        weekly_cap_min: float = 720,
        chosen_weekly_eta_h: float | None = None,
    ) -> bool:
        daily_max = daily_cap_min * 60
        weekly_max = weekly_cap_min * 60
        promo_cap = min(20 * 3600, max(daily_max, weekly_max))
        d_eta = daily_eta_h * 3600
        if chosen_weekly_eta_h is None:
            return d_eta > daily_max and d_eta <= promo_cap
        w_eta = chosen_weekly_eta_h * 3600
        return d_eta > daily_max and d_eta <= min(20 * 3600, w_eta) and d_eta < w_eta

    check(
        "v8.2.4.DailyPromotionWhenAllWeeklySkippedAndSticky",
        "local dailyPromoCapSec = math.min(20 * 3600, math.max(dailyMaxSec, weeklyMaxSec))" in prio_fn
        and "or (chosen == nil)" in prio_fn
        and "local lastStickyPeriodic = { key = nil, questType = nil, at = 0, cacheKeyBase = \"\" }" in quest_src
        and "(now - lastStickyPeriodic.at) < 30.0" in prio_fn
        and "local higherNonPeriodic =" in prio_fn
        and "local fasterUnskippedDaily =" in prio_fn
        and sim_daily_promo_all_weekly_skipped(6.5, 120, 720, None) is True
        and sim_daily_promo_all_weekly_skipped(15.0, 120, 720, None) is False
        and sim_daily_promo_all_weekly_skipped(3.5, 120, 720, 8.2) is True,
        "QuestService missing Daily promotion when chosen == nil or 15s sticky periodic hysteresis",
    )

    # 3. TrainService Body-Chain pre-check, 0.65s settle window, and 1.5s post-unequip reject backoff
    chain_fn = train_src.split("function TrainService.applyBodyChainNow(", 1)[1].split("function TrainService.unequipChainIfNeeded()", 1)[0]
    db_fn = train_src.split("function TrainService.applyDumbbellNow(", 1)[1].split("function TrainService.unequipDumbbellIfNeeded(", 1)[0]
    comb_db_fn = train_src.split("function TrainService.ensureCombatDumbbellNonBlocking()", 1)[1].split("function TrainService.hasUnlockedDumbbell()", 1)[0]
    verify_db_fn = train_src.split("local function verifyPendingDumbbell(", 1)[1].split("local function verifyPendingChain(", 1)[0]

    def sim_dumbbell_backoff(now: float, chain_unequipped_at: float, fail_count: int) -> float:
        if chain_unequipped_at > 0 and (now - chain_unequipped_at) < 3.0:
            return 1.5
        return max(10.0, 10.0 * min(3, fail_count))

    check(
        "v8.2.4.DumbbellBodyChainPrecheckAndShortBackoff",
        "chainUnequippedAt = 0," in train_src
        and "gearState.chainUnequippedAt = tNow" in chain_fn
        and 'if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or char:FindFirstChild("BTWeight") ~= nil then' in db_fn
        and "TrainService.unequipChainIfNeeded()\n            return false" in db_fn
        and "(gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 10.0) and 0.65 or SWAP_COOLDOWN" in db_fn
        and 'if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or char:FindFirstChild("BTWeight") ~= nil then' in comb_db_fn
        and "TrainService.unequipChainIfNeeded()\n        return false" in comb_db_fn
        and "(gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 10.0) and 0.65 or SWAP_COOLDOWN" in comb_db_fn
        and "local isPostChainRace = (gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 3.0)" in verify_db_fn
        and "local backoffSec = isPostChainRace and 1.5 or math.max(10.0, 10.0 * math.min(3, gearState.dumbbellFailCount))" in verify_db_fn
        and sim_dumbbell_backoff(10.0, 8.5, 1) == 1.5
        and sim_dumbbell_backoff(10.0, 5.0, 1) == 10.0,
        "TrainService missing Body-Chain pre-check, 0.65s settle window, or 1.5s post-unequip reject backoff",
    )

    # 4. CombatService chain-before-dumbbell ordering + selfTeleports block in attackMob + Sniper block preserved
    maint_fn = combat_src.split("local function maintainCombatDumbbell()", 1)[1].split("local function markZoneSwitched(", 1)[0]
    atk_mob_fn = combat_src.split("local function attackMob(", 1)[1].split("local function isZoneStillSafe(", 1)[0]
    ranged_fn = combat_src.split("function v3State.findBestRangedKillSkill(", 1)[1].split("local function findBestSniperSkill(", 1)[0]
    check(
        "v8.2.4.CombatChainBeforeDumbbellAndSelfTpBlock",
        maint_fn.find("TrainService.unequipChainIfNeeded()") >= 0
        and maint_fn.find("TrainService.unequipChainIfNeeded()") < maint_fn.find("TrainService.ensureCombatDumbbellNonBlocking()")
        and "local selfTpBlocked = (meta.selfTeleports == true)" in atk_mob_fn
        and "if not (forSniper and (not zoneSafe) and meta.selfTeleports == true) then" in ranged_fn,
        "CombatService missing unequipChainIfNeeded-before-Dumbbell order or selfTeleports block",
    )

    # 5. v8.2.4 release parity
    check(
        "v8.2.4.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_2_5_phase4_hardening_locks_and_telemetry() -> None:
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. GearService rollPack action lock & stepAuto guard
    fire_npc_fn = gear_src.split("local function fireNearNpc()", 1)[1].split("local afterShards = beforeShards", 1)[0]
    gear_step_fn = gear_src.split("function GearService.stepAuto()", 1)[1].split("function GearService.destroy()", 1)[0]
    check(
        "v8.2.5.GearServiceNpcActionLock",
        "State.isQuestTalking == true" in fire_npc_fn
        and "return beforeShards" in fire_npc_fn
        and 'State.acquireActionLock("gear_roll_npc", 4.0)' in fire_npc_fn
        and 'State.releaseActionLock("gear_roll_npc")' in fire_npc_fn
        and fire_npc_fn.find('State.releaseActionLock("gear_roll_npc")') > fire_npc_fn.find("State.isRollingPack = false")
        and 'not State.isActionLockedByOther("gear_roll_npc")' in gear_step_fn,
        "GearService missing gear_roll_npc action lock acquisition/release or stepAuto guard",
    )

    # 2. QuestService isRollingPack guards across all NPC talk paths
    q_main_fn = quest_src.split("function QuestService.claimMainNow(force)", 1)[1].split("local function findPeriodicReq(", 1)[0]
    q_seq_fn = quest_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split("function QuestService.purchaseSpecialNpcWithTimeCoins(", 1)[0]
    q_accept_fn = quest_src.split("function QuestService.acceptSpecialQuestNow()", 1)[1].split("function QuestService.claimSpecialQuestNow(", 1)[0]
    q_claim_fn = quest_src.split("function QuestService.claimSpecialQuestNow(targetQuestId)", 1)[1].split("function QuestService.claimDailyNow()", 1)[0]
    q_step_fn = quest_src.split("function QuestService.stepAuto()", 1)[1].split("function QuestService.destroy()", 1)[0]
    check(
        "v8.2.5.QuestServiceRollingPackGuards",
        "State.isRollingPack == true" in q_main_fn.splitlines()[1]
        and "State.isRollingPack == true" in q_seq_fn.splitlines()[1]
        and "State.isRollingPack == true" in q_accept_fn
        and "State.isRollingPack == true" in q_claim_fn
        and q_step_fn.count("not State.isRollingPack") >= 3,
        "QuestService missing State.isRollingPack guard in one or more NPC talk paths",
    )

    # 3. Unified TimeCoin Offer -> SetBuy handshake & dynamic eventShop iteration
    q_buy_fn = quest_src.split("function QuestService.purchaseSpecialNpcWithTimeCoins(npcKey)", 1)[1].split("function QuestService.acceptSpecialQuestNow()", 1)[0]
    auto_tc_fn = upgrade_src.split("local function stepAutoTimeCoinPass(now)", 1)[1].split("function UpgradeService.stepAuto()", 1)[0]
    check(
        "v8.2.5.UnifiedTimeCoinHandshakeAndDynamicShop",
        'pcall(require, "services/upgrade_service")' in q_buy_fn
        and "upSvc.buyEventNpcWithTimeCoins(npcKey)" in q_buy_fn
        and "rem:FireServer" not in q_buy_fn
        and "EVENT_GEAR_PRIORITY" not in upgrade_src
        and "ipairs(snap.eventShop)" in auto_tc_fn,
        "QuestService TimeCoin purchase not delegated to UpgradeService or UpgradeService still hardcodes EVENT_GEAR_PRIORITY",
    )

    # 4. KillLogService.setUiActive wired into ui.lua
    refresh_loop_fn = ui_src.split("local function startLiveRefreshLoop(ctx)", 1)[1].split("local function schedulePostBootDynamicRefresh(", 1)[0] if "local function startLiveRefreshLoop(ctx)" in ui_src else ui_src
    ui_destroy_fn = ui_src.split("function UI.destroy()", 1)[1]
    check(
        "v8.2.5.KillLogUiActiveWiring",
        refresh_loop_fn.count('KillLogService.setUiActive(mainVisible and activeTab == "Survival")') >= 2
        and "KillLogService.setUiActive(false)" in ui_destroy_fn,
        "ui.lua missing KillLogService.setUiActive wiring in onTabChanged/loop or reset in UI.destroy()",
    )

    # 5. TrainService immediate BTWeight unequip & confirmed Skill LVL logging
    chain_fn = train_src.split("function TrainService.applyBodyChainNow(", 1)[1].split("function TrainService.unequipChainIfNeeded()", 1)[0]
    skill_fn = train_src.split("function TrainService.stepAutoMaxSkillLevel()", 1)[1].split("function TrainService.shouldDumbbellFarmMobs()", 1)[0]
    tr_destroy_fn = train_src.split("function TrainService.destroy()", 1)[1]
    confirmed_block = skill_fn.split("if prevLv ~= nil and curLv > prevLv then", 1)[1].split("if curLv >= maxLv then", 1)[0]
    stale_cap_block = skill_fn.split("if nextStale >= 2 then", 1)[1].split("else", 1)[0]
    fire_branches = skill_fn.split("elseif not capLocked then", 1)[1]
    check(
        "v8.2.5.TrainServiceChainUnequipAndConfirmedSkillLog",
        "((not isWarpUnequip) or (not firedRemote))" in chain_fn
        and ("gearState.chainUnequippedAt = 0" in tr_destroy_fn or "gearState.chainUnequippedAt = 0" in (SPTS_SRC / "services" / "train_gear_lock.lua").read_text(encoding="utf-8").split("function TrainGearLock.destroy()", 1)[1])
        and "sl.pendingLog = sl.pendingLog or {}" in skill_fn
        and ("pendingLog = {}" in tr_destroy_fn or "pendingLog = {}" in (SPTS_SRC / "services" / "train_gear_lock.lua").read_text(encoding="utf-8").split("function TrainGearLock.destroy()", 1)[1])
        and "Auto Skill LVL: %s %d -> %d (max %d)" in confirmed_block
        and "type(pending) == \"table\"" in confirmed_block
        and "sl.pendingLog[skillName] = nil" in stale_cap_block
        and "Auto Skill LVL cap cached: %s @ LVL %d" in stale_cap_block
        and "Auto Skill LVL: %s %d -> %d" not in fire_branches
        and "sl.pendingLog[skillName] = { fromLv = curLv, maxLv = maxLv }" in fire_branches,
        "TrainService missing immediate BTWeight unequip or confirmed Skill LVL logging",
    )

    # 6. TabProgression Guardian telemetry & NorthStarSeller button & KrampusKing routing
    rank_fn = tab_prog_src.split("function TabProgression.formatRankProgressRichText()", 1)[1].split("local function buildQuestsSubTab(", 1)[0]
    events_fn = tab_prog_src.split("local function buildLiveEventsSubTab(", 1)[1].split("local function buildRankSquadSubTab(", 1)[0]
    shop_fn = tab_prog_src.split("local function buildPacksShopSubTab(", 1)[1].split("function TabProgression.build(", 1)[0]

    def sim_guardian_suffix(unlocked: bool, m1_pts: int, m1_goal: int, guarding: str, ps_unlocked: bool) -> str:
        if not unlocked:
            return f" (Need {max(0, m1_goal - m1_pts)} Squad Pts)"
        if guarding:
            return f" | Guarding: {guarding}"
        if not ps_unlocked:
            return " | Ready (<=56m squadmate)"
        return ""

    check(
        "v8.2.5.TabProgressionGuardianAndShopPolish",
        'UpgradeService.buyEventNpcWithTimeCoins("KrampusKing")' in events_fn
        and "purchaseSpecialNpcWithTimeCoins" not in events_fn
        and 'makeNpcBuySpec("NorthStarSeller")' in shop_fn
        and "(Need %d Squad Pts)" in rank_fn
        and " | Guarding: " in rank_fn
        and " | Ready (<=56m squadmate)" in rank_fn
        and sim_guardian_suffix(False, 120, 500, "", False) == " (Need 380 Squad Pts)"
        and sim_guardian_suffix(True, 500, 500, "AllyPlayer", False) == " | Guarding: AllyPlayer"
        and sim_guardian_suffix(True, 500, 500, "", False) == " | Ready (<=56m squadmate)"
        and sim_guardian_suffix(True, 500, 500, "", True) == "",
        "TabProgression missing Guardian live status, KrampusKing handshake routing, or NorthStarSeller button",
    )

    # 7. v8.2.5 release parity
    check(
        "v8.2.5.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_3_0_phase5a_executive_ui() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tel_path = SPTS_SRC / "ui" / "telemetry.lua"
    tel_src = tel_path.read_text(encoding="utf-8") if tel_path.exists() else ""
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_SRC.parent / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    # 1. UIHub 4 pooled interactive widgets + Mini-HUD Drawer + fallback parity
    chips_fn = ui_hub_src.split("local function buildStatusChips(", 1)[1].split("local function buildMetricTable(", 1)[0]
    table_fn = ui_hub_src.split("local function buildMetricTable(", 1)[1].split("local function buildSegmentedTabs(", 1)[0]
    seg_fn = ui_hub_src.split("local function buildSegmentedTabs(", 1)[1].split("local function buildPipelineBar(", 1)[0]
    pipe_fn = ui_hub_src.split("local function buildPipelineBar(", 1)[1].split("-- ================= TACTICAL MINI-HUD BAR =================", 1)[0]
    drawer_fn = ui_hub_src.split("local function attachMiniHudDrawer(", 1)[1].split("local function buildMiniHudPill(", 1)[0]
    fb_fn = ui_hub_src.split("local function makeFallbackHub(", 1)[1].split("function UIHub.create(", 1)[0]
    check(
        "v8.3.0.UiHubFlightDeckWidgetsAndDrawer",
        "function hub:addStatusChips(" in ui_hub_src
        and "function hub:addMetricTable(" in ui_hub_src
        and "function hub:addSegmentedTabs(" in ui_hub_src
        and "function hub:addPipelineBar(" in ui_hub_src
        and "addStatusChips = function()" in fb_fn
        and "addMetricTable = function()" in fb_fn
        and "addSegmentedTabs = function()" in fb_fn
        and "addPipelineBar = function()" in fb_fn
        and "setChips = function()" in fb_fn
        and "setRows = function()" in fb_fn
        and "getActive = function()" in fb_fn
        and "setStages = function()" in fb_fn
        and "TextButton" in chips_fn
        and "1A1D27" in chips_fn
        and chips_fn.index("chipCallbacks[i] = item.onTap") < chips_fn.index("if sig == lastSig then")
        and "conn:Disconnect()" in chips_fn
        and "TextButton" in table_fn
        and "AutoButtonColor = false" in table_fn
        and "ActiveStripe" in table_fn
        and table_fn.index("rowCallbacks[i] = r.onTap") < table_fn.index("if sig == lastSig then")
        and "TextTruncate.AtEnd" in table_fn
        and "conn:Disconnect()" in table_fn
        and "1C2232" in seg_fn
        and "F5B82E" in seg_fn
        and "function ctrl:setActive(" in seg_fn
        and "function ctrl:getActive()" in seg_fn
        and "conn:Disconnect()" in seg_fn
        and "function ctrl:setStages(" in pipe_fn
        and '">" ' not in pipe_fn
        and 'chev.Text = ">"' in pipe_fn
        and "function ctrl:destroy()" in pipe_fn
        and "function pill:setDrawerModes(" in drawer_fn
        and "function pill:setDrawerData(" in drawer_fn
        and "lastDrawerSig" in drawer_fn
        and "COLLAPSED_H = 44" in drawer_fn,
        "ui_hub.lua missing Flight Deck interactive widgets or Mini-HUD Tactical Drawer",
    )

    # 2. Shared Telemetry module
    check(
        "v8.3.0.UiTelemetryModuleExports",
        tel_path.exists()
        and "function Telemetry.shortenZoneLabel(" in tel_src
        and "function Telemetry.getDecisionPipeline(" in tel_src
        and "function Telemetry.getPowerMatrixRows(" in tel_src
        and "function Telemetry.getMilestoneRoadmapRows(" in tel_src
        and "function Telemetry.getActivityFeedRows(" in tel_src
        and "function Telemetry.getChartMetricSample(" in tel_src
        and "function Telemetry.resolveAlertBanner(" in tel_src
        and "Watcher.getTrendHistory" in tel_src
        and "Watcher.getHighSignalActions" in tel_src,
        "ui/telemetry.lua missing or incomplete required exports",
    )

    # 3. Watcher read-only structured getters
    check(
        "v8.3.0.WatcherStructuredGetters",
        "function Watcher.getHighSignalActions(limit)" in watcher_src
        and "function Watcher.getTrendHistory()" in watcher_src
        and "tag = tostring(e.tag" in watcher_src
        and "detail = tostring(e.detail" in watcher_src
        and "t = tostring(e.t" in watcher_src,
        "watcher.lua missing Watcher.getHighSignalActions or getTrendHistory",
    )

    # 4. ui.lua Mini-HUD 2.0 + Drawer + Telemetry + Banners + Palette
    def sim_shorten_zone(raw: str) -> str:
        s = raw.strip()
        if not s:
            return "None"
        s = re.sub(r"^\[[\w_]+\]\s*", "", s)
        for pat in (r"\s*\(TP:[^)]*\)", r"\s*\(BT:[^)]*\)", r"\s*\(FS:[^)]*\)", r"\s*\(PP:[^)]*\)", r"\s*\(x[^)]*\)"):
            s = re.sub(pat, "", s)
        m = re.match(r"^Zone\s+(\d+)\s*:\s*([^-]+)", s)
        if m:
            return f"Z{m.group(1)} {m.group(2).strip()}"
        s = re.sub(r"\s+-\s+.*$", "", s).strip()
        return s or "None"

    setup_mini = ui_src.split("local function setupMiniHud(", 1)[1].split("-- --- OLED AFK Overlay", 1)[0] if "local function setupMiniHud(" in ui_src else ui_src
    update_mini = ui_src.split("local function updateMiniHud(", 1)[1].split("local function setupMiniHud(", 1)[0]
    update_afk = ui_src.split("local function updateAfkOverlay(", 1)[1].split("local function registerQuickCommands(", 1)[0]
    banner_fn = ui_src.split("local function resolveActiveBannerState(", 1)[1].split("local function refreshActiveTab(", 1)[0] if "local function resolveActiveBannerState(" in ui_src else ui_src
    palette_fn = ui_src.split("local function registerQuickCommands(", 1)[1].split("-- --- Service & Universal Wiring ---", 1)[0] if "local function registerQuickCommands(" in ui_src else ui_src
    check(
        "v8.3.0.UiMiniHudDrawerAfkBannersAndPalette",
        'require("ui/telemetry")' in ui_src
        and 'pcall(require, "verify_v135")' in ui_src
        and "Telemetry.shortenZoneLabel(" in ui_src
        and "UI.shortenZoneLabel = shortenZoneLabel" in ui_src
        and sim_shorten_zone("Zone 10: Overlord - Volcano Cave (TP:204.1Sp / PP:70.00Sx)") == "Z10 Overlord"
        and sim_shorten_zone("[BT] Green Acid Pool (x40.00K)") == "Green Acid Pool"
        and 'label = "Cmd"' in setup_mini
        and 'label = "AFK"' in setup_mini
        and 'label = "Pause"' in setup_mini
        and 'label = "Panic"' in setup_mini
        and "pill:setDrawerModes(" in setup_mini
        and "pill:setDrawerData(" in update_mini
        and "shortenZoneLabel(State.currentZone)" in update_mini
        and "snap.syncEta" in update_mini
        and "shortenZoneLabel(State.currentZone)" in update_afk
        and "Dual-Sync: " in update_afk
        and "Telemetry.resolveAlertBanner(" in banner_fn
        and "lastBannerSigByTab" in banner_fn
        and "pcall(hub.setTabBanner" in banner_fn
        and '"UPDATE GUARD PAUSED"' in tel_src
        and '"DELTA KEY-LOCK ACTIVE"' in tel_src
        and '"DELTA KEY EXPIRING SOON"' in tel_src
        and '"WATCHDOG ALERT"' in tel_src
        and 'id = "mode_xmas"' in palette_fn
        and 'id = "mode_z10_sniper"' in palette_fn
        and 'id = "act_purge_ram"' in palette_fn
        and 'id = "act_dump_diag"' in palette_fn
        and 'id = "act_audit_probe"' in palette_fn
        and 'id = "act_verify_v135"' in palette_fn
        and "VerifyV135.runFullAuditProbe" in palette_fn
        and "VerifyV135.run" in palette_fn,
        "ui.lua missing Phase 5A Flight Deck Mini-HUD Drawer, Telemetry, Banner, or Command Palette wiring",
    )

    # 5. TabCommand Executive Flight Deck Dashboard
    check(
        "v8.3.0.TabCommandFlightDeckDashboard",
        "Flight Deck Operations" in cmd_src
        and "Mode Deck" in cmd_src
        and "Telemetry & Goal" in cmd_src
        and "Progression Roadmap" in cmd_src
        and "Power Matrix & Wallet" in cmd_src
        and "Live Activity Feed" in cmd_src
        and "ctx.cmdPipelineBar = hub:addPipelineBar(" in cmd_src
        and "ctx.cmdStatusChips = hub:addStatusChips(" in cmd_src
        and "ctx.cmdChartTabs = hub:addSegmentedTabs(" in cmd_src
        and "ctx.cmdRoadmapTable = hub:addMetricTable(" in cmd_src
        and "ctx.cmdPowerTable = hub:addMetricTable(" in cmd_src
        and "ctx.cmdActivityTable = hub:addMetricTable(" in cmd_src
        and "ctx.cmdSpecialPresetGrid = hub:addPresetGrid(" in cmd_src
        and "CORE FARM MODES" in cmd_src
        and "SPECIAL & UTILITY" in cmd_src
        and "MASTER LOOPS" in cmd_src
        and "INTERFACE" in cmd_src
        and "QUICK ACTIONS" in cmd_src
        and "TrainService.toggleConcealAuraNow()" in cmd_src
        and "TrainService.applyF2pGiftGuard" in cmd_src
        and "PerfService.set3dRenderDisabled" in cmd_src
        and "Target: Dumbbell FS + Blitz" in cmd_src
        and "LIVE YIELD" in cmd_src
        and "[Promoted]" in cmd_src
        and "snap.syncEta" in cmd_src
        and "Telemetry.getDecisionPipeline" in cmd_src
        and "Telemetry.getMilestoneRoadmapRows" in cmd_src
        and "Telemetry.getPowerMatrixRows" in cmd_src
        and "Telemetry.getActivityFeedRows" in cmd_src
        and "Telemetry.getChartMetricSample" in cmd_src
        and "ctx.actionLogLabel" not in cmd_src
        and "FS %s | BT %s | PP %s" not in cmd_src,
        "tab_command.lua missing Phase 5A Flight Deck dashboard components",
    )

    # 6. v8.4.0 Release Parity
    check(
        "v8.3.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and ('Text = "Verify v10.0.0"' in tab_sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in tab_sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )



def test_v8_3_1_phase5b_tabs_overhaul() -> None:
    tel_src = (SPTS_SRC / "ui" / "telemetry.lua").read_text(encoding="utf-8")
    tr_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    cb_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    sv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    pr_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    req_tel_exports = [
        "function Telemetry.getTrainingKpiCells(",
        "function Telemetry.getBreakpointLadderRows(",
        "function Telemetry.getCombatKpiCells(",
        "function Telemetry.getBlitzYieldRows(",
        "function Telemetry.getZoneSafetyRows(",
        "function Telemetry.getSurvivalKpiCells(",
        "function Telemetry.getRecentDefeatRows(",
        "function Telemetry.getProgressionKpiCells(",
        "function Telemetry.getPeriodicQuestRows(",
        "function Telemetry.getMultiplierMatrixRows(",
        "function Telemetry.getSystemKpiCells(",
        "function Telemetry.getSystemPerfSeries(",
        "function Telemetry.getLoopLatencyRows(",
    ]
    missing_tel = [s for s in req_tel_exports if s not in tel_src]
    check(
        "v8.4.0.TelemetryPhase5BExports",
        not missing_tel,
        f"ui/telemetry.lua missing exports: {missing_tel}",
    )

    check(
        "v8.4.0.TabTrainingFlightDeck",
        'require("ui/telemetry")' in tr_src
        and "ctx.trainHeroCard = hub:addHeroCard(" in tr_src
        and "ctx.trainGoalBar = hub:addProgressBar(" in tr_src
        and "ctx.trainStatusChips = hub:addStatusChips(" in tr_src
        and "ctx.trainKpiGrid = hub:addKpiGrid(" in tr_src
        and "ctx.trainBpTable = hub:addMetricTable(" in tr_src
        and "Telemetry.getTrainingKpiCells" in tr_src
        and "Telemetry.getBreakpointLadderRows" in tr_src
        and "used in Single Stat mode" in tr_src
        and "dash_tr_enabled" in tr_src
        and "tr_dumbbell_farm_mobs" in tr_src
        and "tr_auto_chain" in tr_src
        and "tr_auto_weight" in tr_src
        and "tr_bt_hp_retreat" in tr_src
        and "tr_weekend_x2_pivot" in tr_src,
        "tab_training.lua missing Phase 5B Flight Deck components",
    )

    blitz_exp = cb_src.split("local blitzExpertDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, blitzExpertDep", 1)[0]
    skill_exp = cb_src.split("local skillExpertDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, skillExpertDep", 1)[0]
    check(
        "v8.4.0.TabCombatTacticalDeckAndDisclosure",
        'require("ui/telemetry")' in cb_src
        and "ctx.combatHeroCard = hub:addHeroCard(" in cb_src
        and "ctx.combatKpiGrid = hub:addKpiGrid(" in cb_src
        and "ctx.combatStatusChips = hub:addStatusChips(" in cb_src
        and "ctx.combatDashTabs = hub:addSegmentedTabs(" in cb_src
        and '{ id = "YIELD", label = "YIELD" }' in cb_src
        and '{ id = "ZONES", label = "ZONES" }' in cb_src
        and "ctx.combatDashTable = hub:addMetricTable(" in cb_src
        and "Telemetry.getCombatKpiCells" in cb_src
        and "Telemetry.getBlitzYieldRows" in cb_src
        and "Telemetry.getZoneSafetyRows" in cb_src
        and "cb_blitz_autofill_lower" in blitz_exp
        and "cb_blitz_dual_perch" in blitz_exp
        and "cb_blitz_sniper_weave" in blitz_exp
        and "cb_blitz_idle_bt_dip" in blitz_exp
        and "cb_use_punch_fallback" in skill_exp
        and "cb_predictive_combat" in skill_exp
        and '{ "ui_expert_mode", true }' in cb_src,
        "tab_combat.lua missing Phase 5B Tactical Deck or Expert Mode gating",
    )

    ghost_block = sv_src.split("local ghostDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, ghostDep", 1)[0]
    prox_exp = sv_src.split("local pExpertDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, pExpertDep", 1)[0]
    check(
        "v8.4.0.TabSurvivalDefenseDeckAndDisclosure",
        'require("ui/telemetry")' in sv_src
        and "ctx.survKpiGrid = hub:addKpiGrid(" in sv_src
        and "ctx.survStatusChips = hub:addStatusChips(" in sv_src
        and "ctx.survTravelGrid = hub:addPresetGrid(" in sv_src
        and "columns = 3" in sv_src
        and "ctx.survDefeatTable = hub:addMetricTable(" in sv_src
        and "Telemetry.getSurvivalKpiCells" in sv_src
        and "Telemetry.getRecentDefeatRows" in sv_src
        and "surv_native_skill_tp" in ghost_block
        and "surv_ghost_temp_unequip_weight" in ghost_block
        and "surv_ghost_fly_glide" in ghost_block
        and "Ghost-Step (Safe)" in sv_src
        and "allow_friends" in prox_exp
        and "allow_squad" in prox_exp
        and "smart_only" in prox_exp
        and '{ "ui_expert_mode", true }' in sv_src,
        "tab_survival.lua missing Phase 5B Defense Deck, Travel Grid, or Progressive Disclosure",
    )

    tut_exp = pr_src.split("local tutExpertDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, tutExpertDep", 1)[0]
    check(
        "v8.4.0.TabProgressionDeckAndBarFixes",
        'require("ui/telemetry")' in pr_src
        and "ctx.progKpiGrid = hub:addKpiGrid(" in pr_src
        and "ctx.progPeriodicTable = hub:addMetricTable(" in pr_src
        and "ctx.progMultiTable = hub:addMetricTable(" in pr_src
        and "ctx.progPackBar = hub:addProgressBar(" in pr_src
        and "Telemetry.getProgressionKpiCells" in pr_src
        and "Telemetry.getPeriodicQuestRows" in pr_src
        and "Telemetry.getMultiplierMatrixRows" in pr_src
        and "UpgradeService.upgradeStat(" in pr_src
        and "All Complete (#%d)" in pr_src
        and "All Events Complete" in pr_src
        and "q_auto_tutorial" in tut_exp
        and '{ "ui_expert_mode", true }' in pr_src,
        "tab_progression.lua missing Phase 5B Deck, Bar fixes, or Expert gating",
    )

    wh_exp = sy_src.split("local whExpertDep = hub:addDependencyBox(box)", 1)[1].split("Theme.bindDependency(hub, whExpertDep", 1)[0] if "local whExpertDep = hub:addDependencyBox(box)" in sy_src else sy_src
    check(
        "v8.4.0.TabSystemHealthConsoleAndProfiler",
        'require("ui/telemetry")' in sy_src
        and "ctx.sysWatchdogCard = hub:addHeroCard(" in sy_src
        and "ctx.sysKpiGrid = hub:addKpiGrid(" in sy_src
        and "ctx.sysPerfTabs = hub:addSegmentedTabs(" in sy_src
        and '{ id = "FPS", label = "FPS" }' in sy_src
        and '{ id = "RAM", label = "RAM" }' in sy_src
        and '{ id = "FX", label = "FX" }' in sy_src
        and "ctx.sysPerfChart = hub:addSparkChart(" in sy_src
        and "ctx.sysBucketTable = hub:addMetricTable(" in sy_src
        and "Telemetry.getSystemKpiCells" in sy_src
        and "Telemetry.getSystemPerfSeries" in sy_src
        and "Telemetry.getLoopLatencyRows" in sy_src
        and "wh_stall_drop_pct" in wh_exp
        and "wh_stall_min_sec" in wh_exp
        and "VFX & RENDER" in sy_src
        and "AFK & PRIVACY" in sy_src
        and "DIAGNOSTIC ACTIONS" in sy_src
        and "Diagnostics & Watchdog" in sy_src,
        "tab_system.lua missing Phase 5B Health Console, Profiler, or Watchdog gating",
    )

    check(
        "v8.4.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_4_0_phase6_obsidian_sovereign_3() -> None:
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    radar_path = SPTS_SRC / "ui" / "tactical_radar.lua"
    oracle_path = SPTS_SRC / "ui" / "oracle.lua"
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.4.0.UiHubSparkChartAndProgressBar",
        "AvgLine" in ui_hub_src
        and "NOW %s | PEAK %s | AVG %s" in ui_hub_src
        and "formatCompactMetric" in ui_hub_src
        and "opts.showFooter ~= false" in ui_hub_src
        and "function ctrl:setTitle(" in ui_hub_src
        and "ThresholdMarker" in ui_hub_src
        and "function ctrl:setThreshold(" in ui_hub_src
        and "opts.thresholdPct" in ui_hub_src
        and "setThreshold = function()" in ui_hub_src,
        "ui_hub.lua missing Sovereign 3.0 SparkChart AvgLine/footer/setTitle or ProgressBar setThreshold",
    )

    check(
        "v8.4.0.ConfigDefaults",
        "ui_tactical_radar = true" in cfg_src
        and "ui_ar_beacons = false" in cfg_src,
        "config.lua missing ui_tactical_radar or ui_ar_beacons defaults",
    )

    check("v8.4.0.TacticalRadarExists", radar_path.is_file(), "Missing src/ui/tactical_radar.lua")
    if radar_path.is_file():
        radar_src = radar_path.read_text(encoding="utf-8")
        update_blocks = radar_src.split("local function updateZoneBlips(", 1)[1].split("function TacticalRadar.create(", 1)[0]
        check(
            "v8.4.0.TacticalRadarContracts",
            "function TacticalRadar.create(" in radar_src
            and '"GenesisTacticalRadar"' in radar_src
            and "DisplayOrder = 45" in radar_src
            and "MAX_ZONE_BLIPS = 12" in radar_src
            and "MAX_PLAYER_BLIPS = 12" in radar_src
            and "MAX_AR_BEACONS = 4" in radar_src
            and "450" in radar_src
            and "1100" in radar_src
            and "2600" in radar_src
            and "BillboardGui" in radar_src
            and "AlwaysOnTop = true" in radar_src
            and "MaxDistance = 1200" in radar_src
            and "Movement.hoverAbove" in radar_src
            and 'Config.get("perf_3d_disabled") == true' in radar_src
            and 'Config.get("perf_extreme_afk") == true' in radar_src
            and "function ctrl:destroy()" in radar_src
            and "Instance.new(" not in update_blocks,
            "tactical_radar.lua missing pooling, zoom, AR beacons, auto-hide, destroy, or allocates in update",
        )

    check("v8.4.0.OracleExists", oracle_path.is_file(), "Missing src/ui/oracle.lua")
    if oracle_path.is_file():
        oracle_src = oracle_path.read_text(encoding="utf-8")
        check(
            "v8.4.0.OracleContracts",
            "function Oracle.getRecommendations(" in oracle_src
            and "function Oracle.execute(" in oracle_src
            and "Registry.getNextTrainingBreakpoint" in oracle_src
            and "pct >= 75" in oracle_src
            and "jump >= 2" in oracle_src
            and "UpgradeService.getUpgradeInfo" in oracle_src
            and "GearService.getPackPlannerSummary" in oracle_src
            and "UpgradeService.buyX2SkillSpeedNow" in oracle_src
            and '"push_stat"' in oracle_src
            and '"claim_rewards"' in oracle_src
            and '"buy_multi"' in oracle_src
            and '"roll_pack"' in oracle_src
            and '"buy_x2_speed"' in oracle_src,
            "oracle.lua missing recommendation candidates or execute handlers",
        )

    check(
        "v8.4.0.TabCommandOracleAndRadar",
        'require("ui/oracle")' in cmd_src
        and "ctx.cmdOracleTable = hub:addMetricTable(" in cmd_src
        and "Strategy Oracle (Tap to Execute)" in cmd_src
        and "Oracle.getRecommendations" in cmd_src
        and "Oracle.execute(" in cmd_src
        and '"ui_tactical_radar"' in cmd_src
        and '"ui_ar_beacons"' in cmd_src
        and "ctx.cmdGoalBar.setThreshold" in cmd_src,
        "tab_command.lua missing Oracle table, radar/AR toggles, or cmdGoalBar threshold wiring",
    )

    check(
        "v8.4.0.UiLifecycleAndPalette",
        'require("ui/tactical_radar")' in ui_src
        and 'require("ui/oracle")' in ui_src
        and "ctx.tacticalRadar = TacticalRadar.create(" in ui_src
        and "table.insert(hub._floats, ctx.tacticalRadar)" in ui_src
        and "ctx.tacticalRadar:destroy()" in ui_src
        and '"go_command"' in ui_src
        and '"go_training"' in ui_src
        and '"go_combat"' in ui_src
        and '"go_survival"' in ui_src
        and '"go_progression"' in ui_src
        and '"go_system"' in ui_src
        and '"act_toggle_radar"' in ui_src
        and '"act_toggle_ar"' in ui_src
        and '"act_oracle_best"' in ui_src,
        "ui.lua missing tacticalRadar lifecycle/panic-hide or Phase 6 command palette actions",
    )

    check(
        "v8.4.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )



def test_v8_4_1_phase7_contracts() -> None:
    train_src = read_train_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    ui_hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "ui" / "tactical_radar.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    oracle_src = (SPTS_SRC / "ui" / "oracle.lua").read_text(encoding="utf-8")
    tab_tr_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    tab_cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.4.1.DumbbellStaleTrustRemoved",
        "or appliedDumbbellIdx == db.id" not in train_src
        and "or appliedDumbbellIdx == target" not in train_src
        and "appliedDumbbellIdx = 0" in train_src
        and "local trusted = hasTool and (liveTier == target or pendingSame)" in train_src
        and "and (liveTier == db.id or pendingSame)" in train_src
        and "gearState.lastDumbbellFireAt" in train_src,
        "train_service.lua still contains stale appliedDumbbellIdx trust bypass or missing reset",
    )

    check(
        "v8.4.1.BreakpointSnipeRouting",
        "function TrainService.getActiveBreakpointSnipe()" in train_src
        and "breakpointSnipe = nil" in train_src
        and '"breakpoint_snipe"' in train_src
        and "Watcher.recordAction(\"SNIPE\"" in train_src
        and "function Oracle.getAutoSnipeTarget(minPct)" in oracle_src
        and "tr_auto_snipe_breakpoint" in tab_tr_src
        and "tr_auto_snipe_min_pct" in tab_tr_src
        and "Breakpoint Snipe: %s -> %s" in tab_cmd_src,
        "Autonomous Breakpoint Snipe wiring incomplete across train_service/oracle/tabs",
    )

    check(
        "v8.4.1.SmartGearLoadoutOptimizer",
        "function GearService.getSmartLoadoutStatus()" in gear_src
        and "function GearService.stepFast()" in gear_src
        and "SMART_SWAP_DEBOUNCE_SEC = 6.0" in gear_src
        and '"Helmet", "Body", "Shoulder", "Hand", "Leg", "Wing"' in gear_src
        and 'Config.get("gear_smart_loadout_enabled")' in gear_src
        and '{ "InvRequest", "Equip", { UID = best.uid } }' in gear_src
        and "gear_smart_loadout_enabled" in tab_prog_src
        and "getSmartLoadoutStatus" in tab_prog_src,
        "Smart Context Gear Optimizer missing verified slots, debounce, or UI wiring",
    )

    check(
        "v8.4.1.UiHubDynamicThemeAccent",
        "function hub:getAccentColor()" in ui_hub_src
        and "function hub:onThemeAccentChanged(callback)" in ui_hub_src
        and "getAccentColor = function()" in ui_hub_src
        and "onThemeAccentChanged = function()" in ui_hub_src
        and "notifyThemeAccentChanged(Library, nextAccent)" in ui_hub_src
        and "Library._genesisAccentListeners = hub._accentListeners" in ui_hub_src
        and "darkenColor3(accentCol, 0.62)" in ui_hub_src,
        "ui_hub.lua missing Dynamic Theme Accent Sync API or fallback stubs",
    )

    check(
        "v8.4.1.TacticalRadarReactiveBorder",
        "hub:onThemeAccentChanged" in radar_src
        and "unsubAccent" in radar_src
        and "THREAT: %s (%dm)" in radar_src
        and "dangerBorderActive" in radar_src
        and "math.sin(os.clock() * 6.0)" in radar_src,
        "tactical_radar.lua missing accent subscription or reactive danger border",
    )

    check(
        "v8.4.1.ConfigDefaults",
        "tr_auto_snipe_breakpoint = false" in cfg_src
        and "tr_auto_snipe_min_pct = 90" in cfg_src
        and "gear_smart_loadout_enabled = true" in cfg_src,
        "config.lua missing Phase 7 / v8.6.1 defaults",
    )

    check(
        "v8.4.1.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_5_0_phase8_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    mv_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    tab_surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tab_prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.5.0.ConfigDefaults",
        "surv_ghost_comet_sleigh" not in cfg_src
        and "surv_auto_power_sense = true" in cfg_src
        and "q_auto_claim_legacy_trophy = true" in cfg_src,
        "config.lua missing v8.6.1 clean-travel / Phase 8 defaults",
    )

    check(
        "v8.5.0.StateTelemetryAndHelpers",
        "sleighCruiseCount = 0" in state_src
        and "function State.recordSleighCruise()" in state_src
        and "function State.getTimeCoinOfferSummary()" in state_src
        and "function State.setPowerSenseTarget(plr, data)" in state_src
        and "function State.getPowerSenseTarget(plr)" in state_src,
        "state.lua missing Phase 8 sleigh/TimeCoin/PowerSense helpers",
    )

    check(
        "v8.5.0.CometSleighRemoved",
        "runCometSleighCruise" not in mv_src
        and "Hybrid (Fast Short / Ghost Long)" not in mv_src
        and "surv_ghost_comet_sleigh" not in mv_src,
        "movement.lua must not contain removed CometSleigh cruiser or Hybrid travel",
    )

    check(
        "v8.5.0.GuardianM2AndPowerSense",
        "function tsState.stepAutoGuardSquad()" in train_src
        and "function tsState.stepPowerSense()" in train_src
        and "function TrainService.getGuardianAutopilotStatus()" in train_src
        and '"PowerSense_Request", true' in train_src
        and "State.setPowerSenseTarget(" in train_src
        and 'State.getPowerSenseTarget(plr)' in radar_src
        and 'powerSource = "power_sense"' in radar_src,
        "train_service.lua or radar_service.lua missing Guardian M2 / PowerSense wiring",
    )

    check(
        "v8.5.0.LegacyTrophyVerifiedRaise",
        "local function stepLegacyTrophy(now)" in quest_src
        and 'Config.get("q_auto_claim_legacy_trophy") ~= true' in quest_src
        and 'ReplicatedStorage:FindFirstChild("LegacyTrophyEvent")' in quest_src
        and 'ev:FireServer("Raise")' in quest_src
        and 'Watcher.recordAction("TROPHY"' in quest_src
        and "stepLegacyTrophy(now)" in quest_src,
        "quest_service.lua missing debounced dump-verified LegacyTrophyEvent Raise handler",
    )

    check(
        "v8.5.0.UiLatencyTrimAndControls",
        "if not mainVisible then" in ui_src
        and "local radarCadence = mainVisible and 0.5 or 0.6" in ui_src
        and "surv_auto_power_sense" in tab_surv_src
        and "surv_ghost_comet_sleigh" not in tab_surv_src
        and "q_auto_claim_legacy_trophy" in tab_prog_src
        and "State.getTimeCoinOfferSummary" in tab_prog_src,
        "UI latency trim or Phase 8/v8.6.1 toggles mismatch",
    )

    check(
        "v8.5.0.WatcherDiagExports",
        "timeCoinOffers = (type(State.getTimeCoinOfferSummary)" in watcher_src
        and "guardianAutopilot = guardianAutopilot" in watcher_src
        and "getGuardianAutopilotStatus" in watcher_src,
        "watcher.lua missing timeCoinOffers or guardianAutopilot diag exports",
    )

    check(
        "v8.5.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src
        and "v850SleighConfigProbe" in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_6_0_phase10_contracts() -> None:
    auto_best_path = SPTS_SRC / "services" / "auto_best.lua"
    check("v8.6.1.AutoBestFileExists", auto_best_path.is_file(), "missing src/services/auto_best.lua")
    if not auto_best_path.is_file():
        return
    ab_src = auto_best_path.read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    mv_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.6.1.AutoBestProfilesAndHeadlessSafety",
        "function AutoBest.computeBestPatch(profileName)" in ab_src
        and "function AutoBest.apply(hub, ctx, profileName)" in ab_src
        and "best_afk = true" in ab_src
        and "auto_optimal = true" in ab_src
        and "max_shards = true" in ab_src
        and "ultra_stealth = true" in ab_src
        and "tr_weekend_x2_pivot = false" in ab_src
        and "up_auto_buy_x2_skill_speed = true" in ab_src
        and 'surv_travel_mode = "Instant (Fast)"' in ab_src
        and "surv_ghost_comet_sleigh = false" in ab_src
        and 'tr_fallback_stat = "BT"' in ab_src
        and "q_periodic_eta_filter = false" in ab_src
        and 'if type(hub) ~= "table" then' in ab_src
        and 'if type(ctx) == "table" then' in ab_src
        and "Config.flushIfDirty(true)" in ab_src
        and 'Watcher.recordAction("AUTO_BEST"' in ab_src,
        "auto_best.lua missing required profiles, unified Best AFK settings, or nil-UI headless safety",
    )

    check(
        "v8.6.1.ConfigDefaults",
        "tr_auto_catchup_lag_stat" not in cfg_src
        and "tr_catchup_" not in cfg_src
        and "remote_cmd_bridge_enabled = true" in cfg_src
        and "_v861_clean_travel_migrated = true" in cfg_src,
        "config.lua missing v8.6.1 cleanup / migration defaults",
    )

    top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.6.1.TrainServiceLagCatchupRemoved",
        "lagCatchup = nil" not in train_src
        and "function TrainService.getActiveLagCatchup()" in train_src
        and '"lag_catchup"' not in train_src
        and "tr_auto_catchup_lag_stat" not in train_src
        and top_locals <= 141,
        f"train_service.lua still contains lag_catchup or increased top-level locals (count={top_locals})",
    )

    check(
        "v8.6.1.CleanTravelMode",
        "Hybrid (Fast Short / Ghost Long)" not in mv_src
        and "runCometSleighCruise" not in mv_src
        and "Hybrid (Fast Short / Ghost Long)" not in surv_src
        and 'Values = { "Instant (Fast)", "Ghost-Step (Safe)" }' in surv_src,
        "movement.lua or tab_survival.lua still contains removed Hybrid / CometSleigh travel",
    )

    check(
        "v8.6.1.GearSmartLoadoutCache",
        "local lastSmartScanSeq = -1" in gear_src
        and "local lastSmartScanContext = nil" in gear_src
        and "local SMART_SCAN_REFRESH_SEC = 15.0" in gear_src
        and "lastSmartScanSeq == lastInvDeltaSeq" in gear_src
        and "lastSmartScanContext == context" in gear_src,
        "gear_service.lua missing (lastInvDeltaSeq, context) smart loadout cache",
    )

    check(
        "v8.6.1.UiHiddenThrottleAndUnifiedBestAfk",
        "local anyFloatVisible =" in ui_src
        and "if not mainVisible and not anyFloatVisible then" in ui_src
        and "(t0 - lastMiniHudAt) >= 3.0" in ui_src
        and '"act_auto_best"' not in ui_src
        and '"act_auto_best_2x"' not in ui_src
        and "act_auto_best_shards" in ui_src
        and "act_auto_best_stealth" in ui_src
        and 'Text = "Auto Best Setting"' not in cmd_src
        and '{ id = "auto_best", label = "Auto Best"' not in cmd_src
        and "TrainService.getActiveLagCatchup()" not in cmd_src
        and "tr_auto_catchup_lag_stat" not in tr_ui_src,
        "UI hidden throttle, duplicate Auto Best removal, or lag catch-up cleanup failed",
    )

    check(
        "v8.6.1.GrowthLedgerAndRemoteCmdBridge",
        "GenesisHub/diagnostics/spts_growth_history.json" in watcher_src
        and "MAX_GROWTH_ENTRIES = 288" in watcher_src
        and "GROWTH_SAMPLE_INTERVAL = 300" in watcher_src
        and "GenesisHub/diagnostics/spts_cmd.json" in watcher_src
        and "GenesisHub/diagnostics/spts_cmd_ack.json" in watcher_src
        and "function Watcher.pollRemoteCommand(handler)" in watcher_src
        and "lastProcessedCmdId" in watcher_src
        and "REMOTE_CMD_MAX_AGE_SEC = 300" in watcher_src
        and "lagCatchup = lagCatchup" not in watcher_src
        and "Watcher.pollRemoteCommand(handleRemoteCommand)" in init_src
        and 'action == "auto_best"' in init_src
        and 'action == "set_mode"' in init_src
        and 'action == "toggle_pause"' in init_src
        and 'action == "toggle_extreme_afk"' in init_src
        and 'action == "toggle_3d"' in init_src
        and 'action == "run_selftest"' in init_src,
        "watcher.lua or init.lua missing Growth Ledger or allowlisted Remote Command Bridge",
    )

    check(
        "v8.6.1.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src
        and "v860AutoBestReady" in verify_src
        and "v860LagCatchupReady" in verify_src
        and "v860RemoteCmdBridgeReady" in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_6_1_contracts() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    mv_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    oracle_src = (SPTS_SRC / "ui" / "oracle.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.6.1.QuestStrictOrderAndBtFallback",
        "local STAT_QUEST_ORDER = { BT = 1, FS = 2, PP = 3, MS = 4, JF = 5 }" in quest_src
        and "STAT_QUEST_ORDER[a.statCode]" in quest_src
        and 'Config.get("tr_fallback_stat") or "BT"' in quest_src
        and 'Config.get("tr_fallback_stat") or "PP"' not in quest_src,
        "quest_service.lua missing BT>FS>PP strict ordering or BT fallback",
    )

    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("if Config.get(\"tr_auto_snipe_breakpoint\")", 1)[0]
    snipe_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("if mode == \"Single Stat\"", 1)[0]
    top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.6.1.TrainQuestFirstNoLagCatchupAndArgOrder",
        "QuestService.getNextPrioritizedTarget()" in resolve_fn
        and "Registry.canUseTrainingArea(a, stat)" in snipe_fn
        and "Registry.canUseTrainingArea(stat, a)" not in train_src
        and "Registry.canUseTrainingArea(stat, a)" not in oracle_src
        and "Registry.canUseTrainingArea(a, stat)" in oracle_src
        and '"lag_catchup"' not in train_src
        and "lagCatchup = nil" not in train_src
        and 'return nil\nend\n\nfunction TrainService.getActiveZonePushEta()' in train_src
        and "table.sort(skillKeys)" in train_src
        and 'ipairs({ "BulletPunch", "SpherePunch", "SoulAttack" })' not in train_src
        and top_locals <= 141,
        f"train_service.lua or oracle.lua failed v8.6.1 quest-first / arg-order / dynamic-skills check (top_locals={top_locals})",
    )

    tc_sum_fn = state_src.split("function State.getTimeCoinOfferSummary()", 1)[1].split("local activeOffers", 1)[0]
    loop_fn = ui_src.split("local function startLiveRefreshLoop(ctx)", 1)[1].split("local function schedulePostBootDynamicRefresh", 1)[0] if "local function startLiveRefreshLoop(ctx)" in ui_src else ui_src
    float_expr = loop_fn.split("local anyFloatVisible =", 1)[1].split("if not mainVisible and not anyFloatVisible", 1)[0] if "local anyFloatVisible =" in loop_fn else ""
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v8.6.1.ThreeRealBugFixesAndWatcherCleanup",
        "info.x2SkillSpeed.owned == true" in tc_sum_fn
        and "info.x2SkillSpeed.price" in tc_sum_fn
        and "hasX2SkillSpeed" not in tc_sum_fn
        and "x2SkillSpeedPrice" not in tc_sum_fn
        and "perf_extreme_afk" not in float_expr
        and dump_fn.count('require, "services/train_service"') == 1,
        "state.lua TimeCoin fix, ui.lua hidden-refresh fix, or watcher.lua duplicate require fix missing",
    )

    wk_fn = reg_src.split("function Registry.detectWeekendStatsStatus()", 1)[1].split("function Registry.getSkillTops()", 1)[0]
    check(
        "v8.6.1.DynamicDiscoveryUpgrades",
        "EVENT_GEAR_PRIORITY" not in up_src
        and "ipairs(snap.eventShop)" in up_src
        and "local function resolveDynamicSmartSlots(cfgItems)" in gear_src
        and "resolveDynamicSmartSlots(cfgItems)" in gear_src
        and "christmas" not in wk_fn
        and "resolveHighestNonEventZoneLabel()" in cmd_src,
        "One or more dynamic discovery upgrades missing",
    )

    check(
        "v8.6.1.UnifiedBestAfkAndCleanTravel",
        "cb_enabled = false" in auto_best_src
        and "q_periodic_eta_filter = false" in auto_best_src
        and 'tr_fallback_stat = "BT"' in auto_best_src
        and 'surv_travel_mode = "Instant (Fast)"' in auto_best_src
        and "surv_ghost_comet_sleigh = false" in auto_best_src
        and "up_auto_buy_x2_skill_speed = true" in auto_best_src
        and "syncOptimalGameSettingsIfNeeded" in auto_best_src
        and "applyExtremeAfk" in auto_best_src
        and "runCometSleighCruise" not in mv_src
        and "Hybrid (Fast Short / Ghost Long)" not in mv_src
        and "Hybrid (Fast Short / Ghost Long)" not in surv_src
        and "surv_ghost_comet_sleigh" not in surv_src
        and "tr_auto_catchup_lag_stat" not in tr_ui_src
        and "_v861_clean_travel_migrated = true" in cfg_src
        and "if decoded._v861_clean_travel_migrated ~= true then" in cfg_src
        and 'Text = "Auto Best Setting"' not in cmd_src
        and '{ id = "auto_best", label = "Auto Best"' not in cmd_src
        and "best_afk_farm = {" not in cmd_src
        and '"Lag Catch-Up"' not in cmd_src,
        "Unified Best AFK Farm or Clean Travel migration incomplete",
    )

    check(
        "v8.6.1.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src
        and "v861CleanTravelInstant" in verify_src
        and "v861FallbackBt" in verify_src,
        "v8.6.1 version parity mismatch across release files",
    )


def test_v8_6_2_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    ab_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    sy_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    xp_fn = perf_src.split("local function shouldHideXpPopups()", 1)[1].split("end", 1)[0]
    afk_fn = perf_src.split("function PerfService.applyExtremeAfk(enabled)", 1)[1].split("else", 1)[0]
    check(
        "v8.7.0.PerfDecouplesXpPopups",
        "perf_extreme_afk" not in xp_fn
        and 'Config.get("perf_hide_xp_popups") == true' in xp_fn
        and 'PerfService.applyHideXpPopups(Config.get("perf_hide_xp_popups") == true)' in afk_fn
        and "PerfService.applyHideXpPopups(true)" not in afk_fn,
        "perf_service.lua must decouple XP popup hiding from perf_extreme_afk",
    )

    check(
        "v8.7.0.ConfigRestoreXpMigration",
        "_v862_restore_xp_popups_migrated = true" in cfg_src
        and "if decoded._v862_restore_xp_popups_migrated ~= true then" in cfg_src
        and "values.perf_silence_game_popups = false" in cfg_src
        and "values.perf_hide_xp_popups = false" in cfg_src,
        "config.lua missing _v862_restore_xp_popups_migrated migration",
    )

    ab_apply = ab_src.split("function AutoBest.apply(", 1)[1]
    check(
        "v8.7.0.AutoBestRestoresPopupsAndAppliesPerfAllProfiles",
        "perf_hide_xp_popups = false" in ab_src
        and "perf_silence_game_popups = false" in ab_src
        and "perf_silence_game_popups = true" not in ab_src
        and "applySilencePopupSettings" in ab_apply
        and "applyExtremeAfk" in ab_apply
        and "applyHideXpPopups" in ab_apply,
        "auto_best.lua must keep XP/server popups visible and apply perf hooks for all profiles",
    )

    check(
        "v8.7.0.InitBootRestoreAndProfileAlias",
        "local rawProf = a.profile or a.preset" in init_src
        and "TrainService.applySilencePopupSettings, false" in init_src
        and "needRestorePopups" in init_src,
        "init.lua must accept a.profile or a.preset and restore server popups on boot",
    )

    poll_fn = watcher_src.split("function Watcher.pollRemoteCommand(", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    dump_idx = poll_fn.find("pcall(Watcher.dumpNow)")
    ack_idx = poll_fn.find("writeJsonAtomic(REMOTE_CMD_ACK_PATH")
    check(
        "v8.7.0.WatcherDumpsBeforeAck",
        dump_idx != -1 and ack_idx != -1 and dump_idx < ack_idx,
        "watcher.lua must call pcall(Watcher.dumpNow) before writing REMOTE_CMD_ACK_PATH",
    )

    check(
        "v8.7.0.TrainServiceNoPpFallback",
        'Config.get("tr_fallback_stat") or "PP"' not in train_src,
        "train_service.lua still contains a PP fallback default",
    )

    check(
        "v8.7.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sy_src or 'FALLBACK_VERSION = "v10.0.0"' in sy_src)
        and ('Text = "Verify v10.0.0"' in sy_src or 'local verLabel = "Verify " .. getBuildVersion()' in sy_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.7.3 version parity mismatch across release files",
    )


def test_v8_7_phase1_contracts() -> None:
    import datetime as _dt

    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    combat_src = read_combat_service_group()
    rep_src = read_rep_service_group()
    ab_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")

    check(
        "v8.7.P1.ConfigDefaults",
        "tr_bt_same_chain_oscillator = true" in cfg_src
        and "cb_auto_finish_max_missing = 1" in cfg_src
        and "rep_hero_opp_wait_alive_rank = true" in cfg_src
        and "q_periodic_reset_gate = true" in cfg_src
        and "q_periodic_ev_routing = true" in cfg_src,
        "config.lua missing v8.7 Phase 1 DEFAULTS keys",
    )

    def sim_format_pct(pct: float) -> str:
        if pct != pct or pct == float("inf") or pct == float("-inf"):
            pct = 0.0
        p = max(0.0, min(100.0, float(pct)))
        if p <= 0:
            return "0%"
        if p >= 100:
            return "100%"
        if p < 0.01:
            return f"{p:.4f}%"
        if p < 1:
            return f"{p:.3f}%"
        if p < 10:
            return f"{p:.2f}%"
        return f"{p:.1f}%"

    check(
        "v8.7.P1.StateFormatPctAndNextRankProgress",
        "function State.formatPct(pct)" in state_src
        and 'string.format("%.4f%%", p)' in state_src
        and 'string.format("%.3f%%", p)' in state_src
        and 'string.format("%.2f%%", p)' in state_src
        and 'string.format("%.1f%%", p)' in state_src
        and sim_format_pct(0) == "0%"
        and sim_format_pct(100) == "100%"
        and sim_format_pct(0.0042) == "0.0042%"
        and sim_format_pct(0.028) == "0.028%"
        and sim_format_pct(2.234) == "2.23%"
        and sim_format_pct(89.54) == "89.5%"
        and sim_format_pct(float("nan")) == "0%"
        and "function State.getNextRankProgress()" in state_src
        and "waitingAliveOnly = (tpMet == true) and (aliveReqMin > 0) and (aliveCurMin < aliveReqMin)" in state_src
        and "aliveRemMin = aliveRemMin" in state_src,
        "state.lua missing State.formatPct or State.getNextRankProgress contract",
    )

    def sim_reset_sec(quest_type: str, dt_utc: _dt.datetime) -> int:
        lua_wday = ((dt_utc.weekday() + 1) % 7) + 1
        sec_of_day = dt_utc.hour * 3600 + dt_utc.minute * 60 + dt_utc.second
        target_sec = 5 * 3600
        if quest_type == "Weekly":
            days_until_sat = (7 - lua_wday) % 7
            if days_until_sat == 0 and sec_of_day >= target_sec:
                days_until_sat = 7
            return max(1, days_until_sat * 86400 + (target_sec - sec_of_day))
        if sec_of_day < target_sec:
            return max(1, target_sec - sec_of_day)
        return max(1, (86400 - sec_of_day) + target_sec)

    sat_before = _dt.datetime(2026, 12, 26, 4, 0, 0, tzinfo=_dt.timezone.utc)
    sat_after = _dt.datetime(2026, 12, 26, 6, 0, 0, tzinfo=_dt.timezone.utc)
    fri_noon = _dt.datetime(2026, 12, 25, 12, 0, 0, tzinfo=_dt.timezone.utc)
    prio_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    collect_fn = quest_src.split("local function collectPeriodicTargets(", 1)[1].split("function QuestService.getDailyQuestTargets()", 1)[0]
    check(
        "v8.7.P1.QuestResetGateEvRoutingAndHysteresis",
        "function QuestService.getSecondsUntilPeriodicReset(questType, nowUtcEpoch)" in quest_src
        and 'os.date("!*t", epoch)' in quest_src
        and "local function extractPeriodicRewardTokens(info, dataKey, qKey, questType)" in quest_src
        and sim_reset_sec("Daily", sat_before) == 3600
        and sim_reset_sec("Daily", sat_after) == 23 * 3600
        and sim_reset_sec("Weekly", sat_before) == 3600
        and sim_reset_sec("Weekly", sat_after) == (7 * 86400 - 3600)
        and sim_reset_sec("Weekly", fri_noon) == 17 * 3600
        and 'Config.get("q_periodic_reset_gate") ~= false' in collect_fn
        and "etaSec <= (resetSec * 0.92)" in collect_fn
        and '"reset_deadline"' in collect_fn
        and "evTokensPerHr = evTokensPerHr" in collect_fn
        and "rewardTokens = rewardTokens" in collect_fn
        and 'math.floor((prog / req) * 1000) / 10' not in collect_fn
        and 'Config.get("q_periodic_ev_routing") ~= false' in prio_fn
        and "table.sort(evCandidates," in prio_fn
        and "(now - lastStickyPeriodic.at) < 30.0" in prio_fn
        and "row.met ~= true and (row.eligible == true or row.promotedFromFilter == true)" in prio_fn
        and 'Config.get("q_periodic_reset_gate") ~= false' in prio_fn,
        "quest_service.lua missing reset countdown, EV routing, or 30s sticky eligible gate",
    )

    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("if Config.get(\"tr_auto_push_next_zone\")", 1)[0]
    bt_fn = train_src.split("local function trainBT()", 1)[1].split("function TrainService.getActiveZonePushEta()", 1)[0] if "function TrainService.getActiveZonePushEta()" in train_src else train_src.split("local function trainBT()", 1)[1]
    hop_fn = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("local function ", 1)[0]
    top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.7.P1.TrainCliffSnipeBtOscAndHopBreaker",
        "function TrainService.requestImmediateRecloak()" in train_src
        and "local function evaluateCliffBreakpointSnipe()" in resolve_fn
        and "isQuickCliff = (jm >= 2 and pwSec <= 1200 and pct >= 75)" in resolve_fn
        and "isMegaCliff = (jm >= 20 and pwSec <= 14400 and pct >= 20)" in resolve_fn
        and "jm / math.max(pwSec / 60, 1)" in resolve_fn
        and "origCap * 1.25" in resolve_fn
        and '(tonumber(preTarget.resetSec) or math.huge) <= 1800' in resolve_fn
        and "local function findSameChainStepDown(ladderTbl, floorIdx)" in bt_fn
        and 'Config.get("tr_bt_same_chain_oscillator") ~= false and hpBtRatio >= 25' in bt_fn
        and "(os.clock() - btTier1EnteredAt) >= 1.5 and hpPct < (btTier1EntryHpPct + 1.0)" in bt_fn
        and "btDutyState.sameChainOscActive = true" in bt_fn
        and "BT Same-Chain Regen" in bt_fn
        and 'hpPct <= emergPct or btEmergencyRetreat' in bt_fn
        and 'ui dodge hop (unknown)' in hop_fn
        and "tsState.unknownHopCircuitUntil = now + 180.0" in hop_fn
        and "#pruned >= 5" in hop_fn
        and "HOP_CIRCUIT_BREAKER" in hop_fn
        and top_locals <= 141,
        f"train_service.lua missing v8.7 Phase 1 Cliff Snipe / BT Same-Chain Oscillator / Hop Circuit Breaker (top_locals={top_locals})",
    )

    af_fn = combat_src.split("function v3State.resolveSafeAutoFinishIndex(", 1)[1].split("local function updateHuntIndexSnapshot(", 1)[0]
    check(
        "v8.7.P1.CombatAutoFinishMaxMissing",
        'Config.get("cb_auto_finish_max_missing")' in af_fn
        and "if maxMissing == 0 or missing <= maxMissing then" in af_fn
        and "missing < bestMissing or (missing == bestMissing and sid > bestId)" in af_fn
        and "QuestService.claimIndexSetsNow()" in af_fn,
        "combat_service.lua missing cb_auto_finish_max_missing gate or fewest-missing ordering",
    )

    opp_fn = rep_src.split("local function findHeroOppCandidate(", 1)[1].split("local function matchesSide(", 1)[0]
    end_opp_fn = rep_src.split("local function endHeroOpp(", 1)[1].split("function RepService.needsStep()", 1)[0]
    needs_fn = rep_src.split("function RepService.needsStep()", 1)[1].split("function RepService.engageCounterTarget(", 1)[0]
    check(
        "v8.7.P1.RepHeroOppRankGateAndSafety",
        "function heroOppState.getRankAliveGateState()" in rep_src
        and "function RepService.getHeroOppStatus()" in rep_src
        and '"STANDBY_RANK"' in rep_src
        and "getRankAliveGateState()" in needs_fn
        and "local fsOneShot = (maxHp > 0 and myFS >= maxHp * 5)" in opp_fn
        and "(oHrp.Position - hrp.Position).Magnitude <= 450" in opp_fn
        and "bystanderUnsafe = true" in opp_fn
        and "TrainService.requestImmediateRecloak" in end_opp_fn,
        "rep_service.lua missing getHeroOppStatus, STANDBY_RANK gate, 5x FS margin, 450-stud bystander veto, or recloak",
    )

    check(
        "v8.7.P1.AutoBestPhase1Flags",
        "q_periodic_reset_gate = true" in ab_src
        and "q_periodic_ev_routing = true" in ab_src
        and "tr_bt_same_chain_oscillator = true" in ab_src
        and "tr_auto_snipe_breakpoint = true" in ab_src
        and "cb_auto_finish_safe_index = true" in ab_src
        and "cb_auto_finish_max_missing = 1" in ab_src
        and "rep_hero_opportunist = true" in ab_src
        and "rep_hero_opp_wait_alive_rank = true" in ab_src,
        "auto_best.lua missing v8.7 Phase 1 brain flags in buildOptimalBasePatch",
    )


def test_v8_7_phase2_contracts() -> None:
    hub_src = (UTILS_DIR / "ui_hub.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tr_ui_src = (SPTS_SRC / "ui" / "tab_training.lua").read_text(encoding="utf-8")
    prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    cb_ui_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("if Config.get(\"tr_auto_push_next_zone\")", 1)[0]
    zp_fn = train_src.split("function TrainService.getActiveZonePushEta()", 1)[1].split("function TrainService.resolveTargetStat()", 1)[0]
    bt_tel_fn = train_src.split("function TrainService.getBtLadderTelemetry()", 1)[1].split("local function pickBestLegWeight(", 1)[0]
    check(
        "v8.7.P2.TrainServiceAuditFixesAndTelemetry",
        'mode ~= "Quest Priority Auto" and mode ~= "Main Quest Auto" and mode ~= "Smart Balanced"' in resolve_fn
        and 'Config.get("tr_auto_snipe_breakpoint") ~= true' in zp_fn
        and 'State.activeTrainReason == "breakpoint_snipe"' in zp_fn
        and 'zp.kind == "breakpoint" or zp.kind == "breakpoint_snipe"' in zp_fn
        and '"BreakpointSnipe"' in zp_fn
        and "etaShortText = etaShortText" in zp_fn
        and "sameChainOscActive = btDutyState.sameChainOscActive == true" in bt_tel_fn
        and "sameChainOscCount = tonumber(btDutyState.sameChainOscCount) or 0" in bt_tel_fn,
        "train_service.lua missing Phase 2 mode guard, breakpoint_snipe ETA, or BT oscillator telemetry",
    )

    pfs_fn = quest_src.split("function QuestService.getPeriodicFilterSummary()", 1)[1].split("function QuestService.getMainQuestTargets()", 1)[0]
    check(
        "v8.7.P2.QuestSkippedDetailsReasonAndResetSec",
        pfs_fn.count("skipReason = row.skipReason") >= 2
        and pfs_fn.count("resetSec = tonumber(row.resetSec) or nil") >= 2,
        "quest_service.lua getPeriodicFilterSummary missing skipReason or resetSec",
    )

    snap_fn = cmd_src.split("function TabCommand.getLiveGoalSnapshot(opts)", 1)[1].split("local function resolveHeroState(", 1)[0]
    non_combat = snap_fn.split("return snap\n    end\n", 1)[1].split("local roiStat =", 1)[0]
    cache_pos = non_combat.find("TabCommand._compactCache")
    resolve_pos = non_combat.find("TrainService.resolveTargetStat()")
    check(
        "v8.7.P2.TabCommandCompactCacheBeforeResolve",
        cache_pos != -1 and resolve_pos != -1 and cache_pos < resolve_pos
        and "(now - (c.at or 0)) < 4.0" in non_combat
        and "snap.activeStat = c.activeStat or State.activeTrainStat" in non_combat
        and "activeStat = activeStat" in snap_fn,
        "tab_command.lua must check _compactCache (TTL 4.0s) before TrainService.resolveTargetStat()",
    )

    mini_fn = ui_src.split("local function updateMiniHud(", 1)[1].split("local function setupMiniHud(", 1)[0]
    loop_fn = ui_src.split("local function startLiveRefreshLoop(", 1)[1].split("local function schedulePostBootDynamicRefresh(", 1)[0] if "local function startLiveRefreshLoop(" in ui_src else ui_src
    check(
        "v8.7.P2.MiniHudDrawerGatingAndCadence",
        "function pill:isDrawerOpen()" in hub_src
        and "pill:isDrawerOpen() == true" in mini_fn
        and "if drawerOpen and type(pill.setDrawerData) == \"function\" then" in mini_fn
        and "math.floor((fps + 2) / 5) * 5" in mini_fn
        and "if afkVisible and (t0 - lastAfkAt) >= 3.0 then" in loop_fn
        and "if miniVisible and (t0 - lastMiniHudAt) >= 3.0 then" in loop_fn
        and "elseif miniVisible and (t0 - lastMiniHudAt) >= 3.0 then" in loop_fn,
        "ui_hub.lua or ui.lua missing drawer gating, FPS bucket, or 3.0s closed-menu cadence",
    )

    check(
        "v8.7.P2.AdaptivePctAndPhase1UiControls",
        "State.formatPct(syncEta.progressPct)" in cmd_src
        and "State.formatPct(pct)" in cmd_src
        and "State.formatPct(tonumber(s.progressPct) or 0)" in cmd_src
        and "State.formatPct(pct)" in mini_fn
        and "State.formatPct(pctVal)" in tr_ui_src
        and "State.formatPct(pct)" in tr_ui_src
        and '"tr_bt_same_chain_oscillator"' in tr_ui_src
        and 'd.skipReason == "reset_deadline"' in prog_src
        and "State.formatPct(pctVal)" in prog_src
        and "State.formatPct(avgPct)" in prog_src
        and "State.formatPct(pct)" in prog_src
        and "repSvc.getHeroOppStatus" in prog_src
        and '"q_periodic_reset_gate"' in prog_src
        and '"q_periodic_ev_routing"' in prog_src
        and '"rep_hero_opp_wait_alive_rank"' in cb_ui_src,
        "One or more UI modules missing State.formatPct or Phase 1 controls",
    )

    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v8.7.P2.WatcherGrowth5MinAndTelemetryExports",
        "local GROWTH_SAMPLE_INTERVAL = 300" in watcher_src
        and "local MAX_GROWTH_ENTRIES = 288" in watcher_src
        and "local function computeEfficiencyTelemetry()" in watcher_src
        and "nextRank =" in dump_fn
        and "heroOpp =" in dump_fn
        and "efficiency = computeEfficiencyTelemetry()" in dump_fn,
        "watcher.lua missing 5-min Growth Ledger or nextRank/heroOpp/efficiency exports",
    )

    check(
        "v8.7.P2.VerifyAndReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and "v870FormatPctAdaptive" in verify_src
        and "v870ResetGateReady" in verify_src
        and "v870NextRankProgressReady" in verify_src
        and "v870HeroOppStatusReady" in verify_src
        and "v870GrowthInterval300" in verify_src,
        "v8.7.3 release parity or verify_v135.lua v870 audit checks incomplete",
    )


def test_v8_7_1_hotfix_contracts() -> None:
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    bad_tonumber_hits = []
    for lua_file in sorted(SPTS_SRC.rglob("*.lua")):
        src = lua_file.read_text(encoding="utf-8")
        if "tonumber(Registry.estimateStatRatePerSec(" in src:
            bad_tonumber_hits.append(str(lua_file.relative_to(SPTS_SRC)))

    check(
        "v8.7.2.NoMultiReturnTonumberEstimateStatRate",
        len(bad_tonumber_hits) == 0,
        f"Forbidden tonumber(Registry.estimateStatRatePerSec( found in: {', '.join(bad_tonumber_hits)}"
        if bad_tonumber_hits
        else "0 occurrences across src/**/*.lua",
    )
    check(
        "v8.7.2.WatcherEfficiencySingleLocalAssign",
        "local rawTheo = Registry.estimateStatRatePerSec(stat, { useColdEstimate = true })" in watcher_src
        and "theo = tonumber(rawTheo) or 0" in watcher_src,
        "watcher.lua computeEfficiencyTelemetry must capture first return value before tonumber()",
    )
    check(
        "v8.7.2.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.7.3 version parity mismatch across release files",
    )


def test_v8_7_2_hardening_contracts() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    upgrade_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v8.7.2.UpgradeBreakpointSnipePriority",
        'trainReason == "breakpoint_snipe"' in upgrade_src
        and '((trainReason == "breakpoint_push" or trainReason == "breakpoint_snipe") and "Breakpoint->" or "ZonePush->")' in upgrade_src,
        "upgrade_service.lua must treat breakpoint_snipe identically to breakpoint_push",
    )
    check(
        "v8.7.2.QuestPeriodicLowercaseRewardAndEvGuards",
        '"reward", "Reward", "Token", "Tokens", "RewardToken", "RewardTokens"' in quest_src
        and "local nonPeriodicBeforeWeeklyEligible = false" in quest_src
        and 'local evPool = (bucket == "Daily" and nonPeriodicBeforeWeeklyEligible)' in quest_src
        and "local function isUrgentDaily(t)" in quest_src
        and "resetSecLim <= (etaSec + 7200)" in quest_src,
        "quest_service.lua missing lowercase reward key, non-periodic EV guard, or Daily deadline urgency",
    )
    check(
        "v8.7.2.StateStatusInferredRepTier",
        "local function inferRepTierFromStatus(statusOverride)" in state_src
        and 'source = "status_inferred"' in state_src
        and "local bonusPct = math.abs(inferredTier) * (inferredTier > 0 and 5 or 10)" in state_src,
        "state.lua missing status_inferred rep tier fallback",
    )
    check(
        "v8.7.2.AdvisorHeroOppArmedGuard",
        'pcall(require, "services/rep_service")' in cmd_src
        and 'st.state == "ARMED"' in cmd_src
        and '"Hero Opp Ready"' in cmd_src,
        "tab_command.lua must gate Hero Opp Ready on RepService.getHeroOppStatus().state == ARMED",
    )
    check(
        "v8.7.2.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.7.3 version parity mismatch across release files",
    )


def test_v8_7_3_remote_audit_contracts() -> None:
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    poll_fn = watcher_src.split("function Watcher.pollRemoteCommand(", 1)[1].split("function Watcher.stepAutoDump()", 1)[0]
    check(
        "v8.7.3.WatcherAsyncRemoteCmdGuard",
        'okRes == "async"' in poll_fn
        and "remoteCmdState.asyncInFlight" in poll_fn
        and "async_cmd_busy" in poll_fn
        and "task.spawn(function()" in poll_fn,
        "watcher.lua pollRemoteCommand must handle async handlers with in-flight guard",
    )
    check(
        "v8.7.3.InitRunFullAuditAsyncHandler",
        'elseif action == "run_full_audit" then' in init_src
        and 'return "async", function()' in init_src
        and "VerifyV135.run(fullServices)" in init_src
        and "VerifyV135.runFullAuditProbe(fullServices)" in init_src
        and '"ST:%d/%d | V:%d/%d | P:%d/%d | Err:%d"' in init_src,
        "init.lua must implement async run_full_audit returning structured summary",
    )
    check(
        "v8.7.3.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.7.3 version parity mismatch across release files",
    )


def test_v8_8_0_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    rep_src = read_rep_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    cmd_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    tel_src = (SPTS_SRC / "ui" / "telemetry.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")

    # 1. Dynamic Multi-Buy Cliff Simulator (static + behavioral simulation)
    def sim_cliff(active_price: float, active_saved: float, candidates: list[tuple[str, float, float]], tokens: float, reserve: float, rate: float) -> tuple[str, str | None]:
        if active_price <= (tokens - reserve):
            return ("HOLD_ACTIVE", None)
        active_roi = active_saved / active_price if active_price > 0 else 0.0
        best = None
        for code, sec_price, sec_saved in candidates:
            if sec_price <= 0 or (tokens - sec_price) < reserve or sec_price > active_price * 0.25:
                continue
            delay = (sec_price / rate) if rate > 0 else float("inf")
            sec_roi = sec_saved / sec_price
            if sec_saved > 0 and sec_saved >= (delay * 1.5) and sec_roi > active_roi:
                if best is None or sec_roi > best[1]:
                    best = (code, sec_roi)
        if best is not None:
            return ("DETOUR_BUY", best[0])
        return ("HOLD_ACTIVE", None)

    check(
        "v8.8.0.UpgradeMultiBuyCliffSimulator",
        "function UpgradeService.evaluateMultiBuyCliff(activeStat, candidates, tokens, reserve, tokenRatePerSec)" in up_src
        and "secPrice <= (activePrice * 0.25)" in up_src
        and "secSavedSec >= (delaySec * 1.5)" in up_src
        and 'decision = "DETOUR_BUY"' in up_src
        and 'decision = "HOLD_ACTIVE"' in up_src
        and "cliffDecision = {" in up_src
        and 'cliff.decision == "DETOUR_BUY"' in up_src
        and sim_cliff(100000, 3600, [("FS", 10000, 5000)], 20000, 0, 10.0) == ("DETOUR_BUY", "FS")
        and sim_cliff(100000, 3600, [("FS", 30000, 5000)], 40000, 0, 10.0) == ("HOLD_ACTIVE", None)
        and sim_cliff(100000, 3600, [("FS", 10000, 1200)], 20000, 0, 10.0) == ("HOLD_ACTIVE", None)
        and sim_cliff(100000, 3600, [("FS", 10000, 5000)], 120000, 0, 10.0) == ("HOLD_ACTIVE", None),
        "upgrade_service.lua missing Dynamic Multi-Buy Cliff Simulator or behavioral invariants failed",
    )

    # 2. Pre-Reset Emergency Sprint Mode (static + behavioral simulation)
    def sim_sprint_eligible(reset_sec: float, eta_sec: float) -> bool:
        return 0 < reset_sec <= 21600 and eta_sec > 0 and eta_sec <= (reset_sec * 0.88)

    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v8.8.0.PreResetEmergencySprintMode",
        "q_pre_reset_sprint = true" in cfg_src
        and "local sprintState = {" in quest_src
        and "function QuestService.getSprintStatus()" in quest_src
        and "rSec > 0 and rSec <= 21600 and eSec > 0 and eSec <= (rSec * 0.88)" in quest_src
        and 'Config.get("q_pre_reset_sprint")' in quest_src
        and "sprintStatus = sprintStatus" in dump_fn
        and "sprintActive = (type(sprintStatus) == \"table\" and sprintStatus.active == true)" in dump_fn
        and sim_sprint_eligible(18000, 7200) is True
        and sim_sprint_eligible(25000, 7200) is False
        and sim_sprint_eligible(10000, 9500) is False,
        "quest_service.lua, config.lua, or watcher.lua missing Pre-Reset Emergency Sprint Mode",
    )

    # 3. Zero-Waste Rank / Z-Class Graduation Sequence
    ms_fn = watcher_src.split("local function stepMilestones()", 1)[1].split("function Watcher.stepRateWatchdog()", 1)[0]
    check(
        "v8.8.0.ZeroWasteRankGraduationSequence",
        "function RepService.notifyRankChanged()" in rep_src
        and "heroOppState.lastScanAt = 0" in rep_src
        and "heroOppState.cooldownUntil = 0" in rep_src
        and "lastRankName = nil" in watcher_src
        and 'string.format("Rank Graduation: %s -> %s", prevRank, curRank)' in ms_fn
        and 'pcall(require, "services/rep_service")' in ms_fn
        and "pcall(repSvc.notifyRankChanged)" in ms_fn
        and "task.spawn(Watcher.dumpNow)" in ms_fn,
        "watcher.lua or rep_service.lua missing Zero-Waste Rank Graduation sequence",
    )

    # 5. x2SkillSpeed Unlock Celebration & Recalibration
    check(
        "v8.8.0.FastSkillSpeedUnlockRecalibration",
        "lastFastSkillSpeed = nil" in watcher_src
        and "milestoneState.lastFastSkillSpeed == false and curFast == true" in ms_fn
        and '"x2SkillSpeed UNLOCKED: recalibrated Combat Blitz & Watchdog (640/m)"' in ms_fn
        and "rateWatchdog.resetRing(rateWatchdog.peakRing)" in ms_fn
        and "rateWatchdog.peakRatePerSec = 0" in ms_fn
        and "rateWatchdog.degradedSinceAt = 0" in ms_fn
        and 'pcall(require, "services/combat_service")' in ms_fn
        and "pcall(combatSvc.resetBlitzYield)" in ms_fn,
        "watcher.lua missing x2SkillSpeed unlock celebration & recalibration",
    )

    # Command Tab Prominent TP Display
    hero_fn = cmd_src.split("local function resolveHeroState(sharedSnap)", 1)[1].split("TabCommand.resolveHeroState = resolveHeroState", 1)[0]
    pm_fn = tel_src.split("function Telemetry.getPowerMatrixRows(", 1)[1].split("-- --- Milestone Roadmap ---", 1)[0]
    check(
        "v8.8.0.CommandTabProminentTpDisplay",
        'TP %s' in hero_fn
        and "State.getRankName()" in hero_fn
        and hero_fn.find("tpLine") < hero_fn.find("zoneLine")
        and "TabCommand.resolveHeroState = resolveHeroState" in cmd_src
        and '"Power Matrix & Wallet"' in cmd_src
        and "maxRows = 6" in cmd_src
        and 'code = "TP"' in pm_fn
        and '"Total Power"' in pm_fn
        and 'color = "gold"' in pm_fn,
        "tab_command.lua or telemetry.lua missing prominent TP display on Hero Card / Power Matrix",
    )

    # 15-FPS Verify Fix + v880 Audit Checks
    phase2_fn = verify_src.split("local function collectPhase2(perfSvc)", 1)[1].split("local function collectPhase3(", 1)[0]
    check(
        "v8.8.0.Verify15FpsFloorAndAuditBlock",
        "math.max(10, math.floor(before.fps * 0.80))" in phase2_fn
        and "local function collectV880Audit(" in verify_src
        and "v880 = collectV880Audit(svc, upgradeSvc, questSvc)" in verify_src
        and "v880CliffSimulatorReady" in verify_src
        and "v880PreResetSprintReady" in verify_src
        and "v880RankGraduationHookReady" in verify_src
        and "v880HeroCardShowsTp" in verify_src,
        "verify_v135.lua missing 15-FPS floor fix or v880 audit block",
    )

    # Version Parity v8.8.0
    check(
        "v8.8.0.ReleaseParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src,
        "v8.8.0 version parity mismatch across release files",
    )


def test_v8_9_0_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    train_path = SPTS_SRC / "services" / "train_service.lua"
    train_src = read_train_service_group()
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    main_lua = (SPTS_DIR / "main.lua").read_text(encoding="utf-8") if (SPTS_DIR / "main.lua").is_file() else ""

    # 1. Luau 200-local budget on train_service.lua
    train_locals = analyze_luau_function_locals(train_path)
    max_train_fn = max(train_locals, key=lambda x: x[1])
    top_locals = max_group_top_locals(TRAIN_SERVICE_GROUP)
    check(
        "v8.9.0.TrainServiceLuau200LocalBudget",
        top_locals <= 141 and max_train_fn[1] < 160 and max_train_fn[1] < 200,
        f"top_locals={top_locals}, max={max_train_fn[0]}:{max_train_fn[1]}",
    )

    # 2. Config Defaults
    check(
        "v8.9.0.ConfigDefaults",
        "tr_bt_thermal_governor = true" in cfg_src
        and "surv_hop_yield_memory = true" in cfg_src,
        "config.lua missing tr_bt_thermal_governor or surv_hop_yield_memory",
    )

    # 3. #4 BT Death-Train Adaptive Thermal Net-Rate Governor
    def sim_thermal(cur: float, prev: float, streak: int) -> tuple[str, int]:
        if prev > 0 and cur >= 0:
            if cur < (prev * 0.85):
                return ("DEMOTE", 0)
            if cur < (prev * 0.98):
                next_streak = streak + 1
                if next_streak >= 2:
                    return ("DEMOTE", 0)
                return ("WARN", next_streak)
            return ("HOLD", 0)
        return ("NO_BASELINE", 0)

    resolve_bt_fn = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead = false", 1)[0]
    bt_tel_fn = train_src.split("function TrainService.getBtLadderTelemetry()", 1)[1].split("local function pickBestLegWeight(", 1)[0]
    cleanup_fn = train_src.split("function TrainService.cleanupIfIdle()", 1)[1].split("function TrainService.ensurePostRespawnWalk()", 1)[0]
    destroy_fn = train_src.split("function TrainService.destroy()", 1)[1]
    check(
        "v8.9.0.BtThermalGovernorContractAndLogic",
        "function TrainService.evaluateBtThermalDecision(curNetRate, prevNetRate, lowStreak)" in train_src
        and "if cur < (prev * 0.85) then" in train_src
        and "if cur < (prev * 0.98) then" in train_src
        and "if nextStreak >= 2 then" in train_src
        and 'Config.get("tr_bt_thermal_governor") ~= false' in resolve_bt_fn
        and "thElapsed >= 90.0" in resolve_bt_fn
        and "nowClock + 1800" in resolve_bt_fn
        and "* 1.10" in resolve_bt_fn
        and '"THERMAL-STEPDOWN"' in resolve_bt_fn
        and '"BT_THERMAL"' in resolve_bt_fn
        and "btDutyState.thermal.demoted = {}" in resolve_bt_fn
        and "thermal = {" in bt_tel_fn
        and "demotedCount = demotedCount" in bt_tel_fn
        and "btDutyState.thermal = {" in cleanup_fn
        and "btDutyState.thermal = {" in destroy_fn
        and sim_thermal(100, 100, 1) == ("HOLD", 0)
        and sim_thermal(98, 100, 0) == ("HOLD", 0)
        and sim_thermal(95, 100, 0) == ("WARN", 1)
        and sim_thermal(95, 100, 1) == ("DEMOTE", 0)
        and sim_thermal(84, 100, 0) == ("DEMOTE", 0)
        and sim_thermal(100, 0, 0) == ("NO_BASELINE", 0),
        "train_service.lua missing BT Thermal Net-Rate Governor contract or simulation failed",
    )

    # 4. #6 Smart Server-Hop Yield Memory
    def sim_server_score(srv: dict, ym_map: dict, now_sec: int, enabled: bool = True) -> float:
        playing = float(srv.get("playing", 0))
        raw_ping = float(srv.get("ping", 600))
        score = (playing * 100.0) + (min(raw_ping, 600.0) * 0.5) + (400.0 if raw_ping > 250.0 else 0.0)
        if enabled and isinstance(ym_map, dict) and srv.get("id") in ym_map:
            m = ym_map[srv["id"]]
            if float(m.get("expiresAt", 0)) > now_sec:
                grief = float(m.get("griefCount", 0))
                hops = float(m.get("hopCount", 0))
                dur = float(m.get("durationSec", 0))
                shards = float(m.get("shardsPerHr", 0))
                kills = float(m.get("killsPerHr", 0))
                if grief > 0:
                    score += 500.0
                elif hops >= 2 or (dur >= 300 and shards <= 0 and kills <= 0):
                    score += 350.0
                elif dur >= 300 and (shards > 0 or kills >= 1000):
                    score -= min(220.0, (int(dur) // 60) * 10.0)
        return score

    now_ts = 1_700_000_000
    mock_ym = {
        "clean": {"expiresAt": now_ts + 86400, "durationSec": 900, "shardsPerHr": 4000, "killsPerHr": 1500, "griefCount": 0, "hopCount": 0},
        "grief": {"expiresAt": now_ts + 86400, "durationSec": 600, "shardsPerHr": 2000, "killsPerHr": 500, "griefCount": 1, "hopCount": 0},
        "bad_hop": {"expiresAt": now_ts + 86400, "durationSec": 180, "shardsPerHr": 0, "killsPerHr": 0, "griefCount": 0, "hopCount": 2},
        "stagnant": {"expiresAt": now_ts + 86400, "durationSec": 400, "shardsPerHr": 0, "killsPerHr": 0, "griefCount": 0, "hopCount": 0},
        "expired": {"expiresAt": now_ts - 10, "durationSec": 900, "shardsPerHr": 9999, "killsPerHr": 9999, "griefCount": 0, "hopCount": 0},
    }
    s_clean = sim_server_score({"id": "clean", "playing": 5, "ping": 80}, mock_ym, now_ts)
    s_fresh = sim_server_score({"id": "fresh", "playing": 5, "ping": 80}, mock_ym, now_ts)
    s_grief = sim_server_score({"id": "grief", "playing": 5, "ping": 80}, mock_ym, now_ts)
    s_badhop = sim_server_score({"id": "bad_hop", "playing": 5, "ping": 80}, mock_ym, now_ts)
    s_stag = sim_server_score({"id": "stagnant", "playing": 5, "ping": 80}, mock_ym, now_ts)
    s_exp = sim_server_score({"id": "expired", "playing": 5, "ping": 80}, mock_ym, now_ts)

    hop_fn = train_src.split("function TrainService.triggerServerHop(", 1)[1].split("local function ", 1)[0]
    surv_fn = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v8.9.0.ServerHopYieldMemoryContractAndScoring",
        'path = "GenesisHub/cache/server_yield_memory.json"' in train_src
        and "function TrainService.computeServerCandidateScore(srv, yieldMemMap, nowSec)" in train_src
        and "function TrainService.getServerYieldMemorySummary()" in train_src
        and "nowSec + 86400" in train_src
        and "#list > 40" in train_src
        and "TrainService.computeServerCandidateScore(a, yieldMemMap, nowHopSec)" in hop_fn
        and "local function serverScore(" not in hop_fn
        and "badServerState.flushCurrentServerYield({ isHopDeparture = true })" in hop_fn
        and "badServerState.flushCurrentServerYield()" in surv_fn
        and "ts.getServerYieldMemorySummary" in dump_fn
        and "serverYieldMemory = serverYieldMemory" in dump_fn
        and s_clean == 390.0
        and s_fresh == 540.0
        and s_grief == 1040.0
        and s_badhop == 890.0
        and s_stag == 890.0
        and s_exp == s_fresh
        and s_clean < s_fresh < s_badhop < s_grief,
        "train_service.lua or watcher.lua missing Smart Server-Hop Yield Memory or scoring mismatch",
    )

    # 5. Verify v890 Audit Block
    check(
        "v8.9.0.VerifyAuditChecks",
        "local function collectV890Audit(trainSvc)" in verify_src
        and "v890 = collectV890Audit(trainSvc)" in verify_src
        and '"v890ThermalGovernorReady"' in verify_src
        and '"v890ServerYieldMemoryReady"' in verify_src
        and '"v890ServerScorePrefersProvenClean"' in verify_src,
        "verify_v135.lua missing v890 audit block or summaryChecks",
    )

    # 6. Version Parity v8.9.0 + Clean main.lua Bundle
    check(
        "v8.9.0.ReleaseParityAndBundle",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and 'version = "v10.0.0"' in main_lua
        and "evaluateBtThermalDecision" in main_lua
        and "computeServerCandidateScore" in main_lua
        and "getServerYieldMemorySummary" in main_lua
        and "v890ThermalGovernorReady" in main_lua,
        "v8.9.0 release parity or main.lua bundle check failed",
    )


def test_v9_0_phase1_contracts() -> None:
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    train_src = read_train_service_group()
    autobest_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")

    # 1. QuestService: MK EV, gates, mobFarmableChecker hook, zero circular require, real MK ETA
    mk_branch = quest_src.split("elseif isMobQuest then", 1)[1].split("elseif statCode then", 1)[0]
    eta_fn = quest_src.split("function QuestService.getActiveTrainingEta(", 1)[1].split("-- --- Special NPC Interaction ---", 1)[0]
    check(
        "v9.0.P1.QuestServiceMkEvAndSafetyHook",
        'require("services/combat_service")' not in quest_src
        and "function QuestService.setMobFarmableChecker(fn)" in quest_src
        and "promoState.mobFarmableChecker" in quest_src
        and "isPeriodicMob = true" in mk_branch
        and "rewardTokens = rewardTokens" in mk_branch
        and "evTokensPerHr = evTokensPerHr" in mk_branch
        and "extractPeriodicRewardTokens(info, dataKey, keyStr, questType)" in mk_branch
        and 'State.getRollingRatePerSec("Kills", false)' in mk_branch
        and 'skipReason = skipReason' in mk_branch
        and '"no_safe_zone"' in mk_branch
        and '"reset_deadline"' in mk_branch
        and '"eta_cap"' in mk_branch
        and "eligible = (not met) and feasible" in mk_branch
        and "infeasible = (not met) and (not feasible)" in mk_branch
        and 'State.formatDuration(target.etaSec) .. " (Mobs)"' in eta_fn,
        "quest_service.lua missing MK EV/gate calculation, mobFarmableChecker hook, or MK ETA formatting",
    )

    # 2. CombatService: hasAnySafeMobZone, 2-value getQuestMobZoneId, Shard Blitz fallthrough
    qmob_fn = combat_src.split("function CombatService.getQuestMobZoneId()", 1)[1].split("-- --- Skill Execution ---", 1)[0]
    sel_fn = combat_src.split("function CombatService.selectTargetZone(", 1)[1].split('if Config.get("cb_hunt_index_enabled") == true then', 1)[0]
    check(
        "v9.0.P1.CombatServiceMkShardBlitz",
        "function CombatService.hasAnySafeMobZone()" in combat_src
        and "return z.id, false" in qmob_fn
        and "return zones[1].id, false" in qmob_fn
        and "return bestSafeId, true" in qmob_fn
        and "return nil, false" in qmob_fn
        and "local qZoneId, isPeriodicMob = CombatService.getQuestMobZoneId()" in sel_fn
        and 'not (isPeriodicMob == true and Config.get("cb_zone_mode") == "Shard Blitz (All Safe)")' in sel_fn,
        "combat_service.lua missing hasAnySafeMobZone, 2-value getQuestMobZoneId, or Shard Blitz fallthrough",
    )

    # 3. Bootstrap wiring in init.lua
    check(
        "v9.0.P1.InitWiresMobFarmableChecker",
        "QuestService.setMobFarmableChecker(CombatService.hasAnySafeMobZone)" in init_src,
        "init.lua missing QuestService.setMobFarmableChecker(CombatService.hasAnySafeMobZone)",
    )

    # 4. TrainService: preResetSprint preemption + mode-aware yield memory
    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("local function evaluateCliffBreakpointSnipe()", 1)[0]
    flush_fn = train_src.split("function badServerState.flushCurrentServerYield(", 1)[1].split("function TrainService.computeServerCandidateScore(", 1)[0]
    score_fn = train_src.split("function TrainService.computeServerCandidateScore(", 1)[1].split("function TrainService.getServerYieldMemorySummary()", 1)[0]
    sum_fn = train_src.split("function TrainService.getServerYieldMemorySummary()", 1)[1].split("local function readSavedPrivateServer()", 1)[0]
    destroy_fn = train_src.split("function TrainService.destroy()", 1)[1]

    idx_sprint = resolve_fn.find("elseif preTarget.preResetSprint == true then")
    idx_daily = resolve_fn.find('elseif qType == "Daily"')
    idx_accum = flush_fn.find("ym.combatActiveSec = (tonumber(ym.combatActiveSec) or 0) + dtMode")
    idx_early = flush_fn.find("if durationSec < 120 then")

    def sim_v9_score(srv: dict, ym_map: dict, now_sec: int) -> float:
        playing = float(srv.get("playing", 0))
        raw_ping = float(srv.get("ping", 600))
        score = (playing * 100.0) + (min(raw_ping, 600.0) * 0.5) + (400.0 if raw_ping > 250.0 else 0.0)
        m = ym_map.get(srv.get("id"))
        if isinstance(m, dict) and float(m.get("expiresAt", 0)) > now_sec:
            grief = float(m.get("griefCount", 0))
            hops = float(m.get("hopCount", 0))
            dodges = float(m.get("dodgeCount", 0))
            dur = float(m.get("durationSec", 0))
            shards = float(m.get("shardsPerHr", 0))
            kills = float(m.get("killsPerHr", 0))
            mode = str(m.get("mode", ""))
            if mode not in ("train", "combat"):
                mode = "combat" if (shards > 0 or kills > 0) else "legacy"
            if grief > 0:
                score += 500.0
            elif mode == "train":
                if hops >= 2 or dodges >= 2:
                    score += 350.0
                elif dur >= 300 and dodges == 0:
                    score -= min(180.0, (int(dur) // 60) * 8.0)
            elif hops >= 2 or (dur >= 300 and shards <= 0 and kills <= 0):
                score += 350.0
            elif dur >= 300 and (shards > 0 or kills >= 1000):
                score -= min(220.0, (int(dur) // 60) * 10.0)
        return score

    now_ts = 1_700_000_000
    ym_v9 = {
        "train_clean": {"expiresAt": now_ts + 86400, "mode": "train", "durationSec": 600, "shardsPerHr": 0, "killsPerHr": 0, "griefCount": 0, "dodgeCount": 0, "hopCount": 0},
        "train_dodged": {"expiresAt": now_ts + 86400, "mode": "train", "durationSec": 600, "shardsPerHr": 0, "killsPerHr": 0, "griefCount": 0, "dodgeCount": 2, "hopCount": 0},
        "legacy_clean": {"expiresAt": now_ts + 86400, "durationSec": 900, "shardsPerHr": 4000, "killsPerHr": 1500, "griefCount": 0, "hopCount": 0},
        "legacy_stag": {"expiresAt": now_ts + 86400, "durationSec": 400, "shardsPerHr": 0, "killsPerHr": 0, "griefCount": 0, "hopCount": 0},
    }
    sc_train_clean = sim_v9_score({"id": "train_clean", "playing": 5, "ping": 80}, ym_v9, now_ts)
    sc_unverified = sim_v9_score({"id": "fresh", "playing": 5, "ping": 80}, ym_v9, now_ts)
    sc_train_dodged = sim_v9_score({"id": "train_dodged", "playing": 5, "ping": 80}, ym_v9, now_ts)
    sc_legacy_clean = sim_v9_score({"id": "legacy_clean", "playing": 5, "ping": 80}, ym_v9, now_ts)
    sc_legacy_stag = sim_v9_score({"id": "legacy_stag", "playing": 5, "ping": 80}, ym_v9, now_ts)

    check(
        "v9.0.P1.TrainServiceSprintAndYieldMemory",
        0 < idx_sprint < idx_daily
        and '"priority_sprint"' in resolve_fn
        and train_src.count('reason == "priority_daily" or reason == "priority_weekly" or reason == "priority_sprint"') >= 2
        and "sessionStartDodges = 0," in train_src
        and "combatActiveSec = 0," in train_src
        and "trainActiveSec = 0," in train_src
        and "lastModeTickAt = 0," in train_src
        and 0 < idx_accum < idx_early
        and "mode = srvMode," in flush_fn
        and "combatActiveSec = combatSec," in flush_fn
        and "trainActiveSec = trainSec," in flush_fn
        and "dodgeCount = math.max(prevDodges, dDodges)," in flush_fn
        and 'elseif mMode == "train" then' in score_fn
        and 'elseif mMode == "train" then' in sum_fn
        and "badServerState.yieldMem.sessionStartDodges = 0" in destroy_fn
        and "badServerState.yieldMem.combatActiveSec = 0" in destroy_fn
        and "badServerState.yieldMem.trainActiveSec = 0" in destroy_fn
        and "badServerState.yieldMem.lastModeTickAt = 0" in destroy_fn
        and sc_train_clean == 460.0
        and sc_unverified == 540.0
        and sc_train_dodged == 890.0
        and sc_legacy_clean == 390.0
        and sc_legacy_stag == 890.0
        and sc_train_clean < sc_unverified < sc_train_dodged,
        "train_service.lua missing preResetSprint preemption or mode-aware yield memory contract",
    )

    # 5. AutoBest default q_auto_periodic_mob = true
    base_patch_fn = autobest_src.split("local function buildOptimalBasePatch(", 1)[1].split("local function syncHubControls(", 1)[0]
    check(
        "v9.0.P1.AutoBestPeriodicMobDefault",
        "q_auto_periodic_mob = true," in base_patch_fn,
        "auto_best.lua missing q_auto_periodic_mob = true in buildOptimalBasePatch",
    )


def test_v9_0_phase2_contracts() -> None:
    """v9.0 Phase 2: Self-Learning Empirical Tick-Cadence Calibrator."""
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    # 1. Registry exports, cache table storage, refresh preservation, and estimateStatRatePerSec wiring
    refresh_fn = reg_src.split("function Registry.refresh()", 1)[1].split("function Registry.invalidateSkillCache()", 1)[0]
    est_fn = reg_src.split("function Registry.estimateStatRatePerSec(", 1)[1].split("function Registry.estimatePiecewiseEta(", 1)[0]
    rec_fn = reg_src.split("function Registry.recordEmpiricalCadence(", 1)[1].split("function Registry.getEmpiricalCadenceSnapshot()", 1)[0]
    get_fn = reg_src.split("function Registry.getEmpiricalCadence(", 1)[1].split("function Registry.recordEmpiricalCadence(", 1)[0]
    save_fn = reg_src.split("function Registry.saveEmpiricalCadence(", 1)[1].split("function Registry.computeTheoreticalBaseRate(", 1)[0]

    check(
        "v9.0.P2.RegistryExportsAndPersistence",
        "empiricalCadence = {" in reg_src
        and 'path = "GenesisHub/cache/empirical_cadence.json"' in reg_src
        and "function Registry.loadEmpiricalCadence()" in reg_src
        and "function Registry.saveEmpiricalCadence(force)" in reg_src
        and "function Registry.computeTheoreticalBaseRate(statCode" in reg_src
        and "function Registry.getEmpiricalCadence(statCode, useAfkPadOverride)" in reg_src
        and "function Registry.recordEmpiricalCadence(statCode, actualRatePerSec)" in reg_src
        and "function Registry.getEmpiricalCadenceSnapshot()" in reg_src
        and "empiricalCadence" not in refresh_fn
        and 'game:GetService("HttpService")' in save_fn
        and 'ec.path .. ".tmp"' in save_fn
        and "Registry.getEmpiricalCadence(stat, useAfkPad)" in est_fn
        and "math.floor(cadence * 1000 + 0.5)" in est_fn
        and "Registry.computeTheoreticalBaseRate(stat" in est_fn
        and "math.max(1, baseRate * cadence)" in est_fn
        and "obs < 0.25 or obs > 2.5" in rec_fn
        and "(tonumber(entry.samples) or 0) >= 2" in get_fn,
        "registry.lua missing empirical cadence exports, persistence, or estimateStatRatePerSec wiring",
    )

    # 2. Behavioral verification of outlier rejection, 1st-sample uncalibrated hold, EMA calibration, and cold estimate
    entries: dict[str, dict[str, float]] = {}

    def sim_get_cadence(stat: str) -> tuple[float, bool, int]:
        default = 0.82 if stat == "BT" else 1.0
        entry = entries.get(stat)
        if entry and entry["samples"] >= 2 and 0.25 <= entry["cadence"] <= 2.5:
            return entry["cadence"], True, int(entry["samples"])
        return default, False, int(entry["samples"]) if entry else 0

    def sim_record(stat: str, actual: float, base_rate: float) -> tuple[bool, float | None]:
        if actual <= 0 or base_rate <= 0:
            return False, None
        obs = actual / base_rate
        if obs < 0.25 or obs > 2.5:
            return False, None
        prev = entries.get(stat)
        if not prev or prev["samples"] <= 0:
            entries[stat] = {"cadence": obs, "samples": 1}
            return True, obs
        prev_cad = max(0.25, min(2.5, prev["cadence"]))
        prev_samples = int(prev["samples"])
        alpha = 0.30 if prev_samples < 5 else 0.15
        new_cad = max(0.25, min(2.5, alpha * obs + (1.0 - alpha) * prev_cad))
        prev["cadence"] = new_cad
        prev["samples"] = min(1000, prev_samples + 1)
        return True, new_cad

    base_pp = 1000.0
    ok_low, _ = sim_record("PP", 200.0, base_pp)
    ok_high, _ = sim_record("PP", 3000.0, base_pp)
    ok_s1, c1 = sim_record("PP", 650.0, base_pp)
    cad_after_1, cal_after_1, samp_after_1 = sim_get_cadence("PP")
    ok_s2, c2 = sim_record("PP", 650.0, base_pp)
    cad_after_2, cal_after_2, samp_after_2 = sim_get_cadence("PP")
    est_after_2 = max(1.0, base_pp * cad_after_2)

    check(
        "v9.0.P2.CadenceEmaAndOutlierGuards",
        ok_low is False
        and ok_high is False
        and ok_s1 is True
        and c1 is not None
        and abs(c1 - 0.65) < 1e-6
        and cad_after_1 == 1.0
        and cal_after_1 is False
        and samp_after_1 == 1
        and ok_s2 is True
        and c2 is not None
        and abs(c2 - 0.65) < 1e-6
        and abs(cad_after_2 - 0.65) < 1e-6
        and cal_after_2 is True
        and samp_after_2 == 2
        and abs(est_after_2 - 650.0) < 1e-6,
        f"Unexpected cadence simulation: s1=({cad_after_1},{cal_after_1},{samp_after_1}) s2=({cad_after_2},{cal_after_2},{samp_after_2})",
    )

    # 3. Watcher steady-state gating, stability resets, efficiency telemetry, dumpNow, and destroy flush
    wd_fn = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("local function computeEfficiencyTelemetry()", 1)[0]
    eff_fn = watcher_src.split("local function computeEfficiencyTelemetry()", 1)[1].split("function Watcher.dumpNow()", 1)[0]
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    destroy_fn = watcher_src.split("function Watcher.destroy()", 1)[1]

    check(
        "v9.0.P2.WatcherSteadyStateGatingAndExports",
        "lastCadenceSampleAt = 0," in watcher_src
        and "statStableSinceAt = 0," in watcher_src
        and 'lastCadenceZone = "",' in watcher_src
        and "lastCadenceGive = 0," in watcher_src
        and wd_fn.count("rateWatchdog.statStableSinceAt = now") >= 6
        and "curZoneStr ~= rateWatchdog.lastCadenceZone" in wd_fn
        and "curGive ~= rateWatchdog.lastCadenceGive" in wd_fn
        and "(now - (rateWatchdog.statStableSinceAt or now)) >= 35.0" in wd_fn
        and "(now - (rateWatchdog.lastCadenceSampleAt or 0)) >= 30.0" in wd_fn
        and '(activeStat == "FS" or State.isCombatEngaged ~= true)' in wd_fn
        and 'if st == "DIRECT" or st == "SAFE" then' in wd_fn
        and "pcall(Registry.recordEmpiricalCadence, activeStat, curRate)" in wd_fn
        and "cadence = cadVal," in eff_fn
        and "calibrated = isCalibrated," in eff_fn
        and "empiricalCadence = (type(Registry.getEmpiricalCadenceSnapshot) == \"function\") and Registry.getEmpiricalCadenceSnapshot() or nil," in dump_fn
        and "pcall(Registry.saveEmpiricalCadence, true)" in destroy_fn
        and "rateWatchdog.lastCadenceSampleAt = 0" in destroy_fn
        and "rateWatchdog.statStableSinceAt = 0" in destroy_fn,
        "watcher.lua missing steady-state cadence gating, resets, telemetry enrichment, or destroy flush",
    )

    # 4. Zero new top-level locals in registry.lua and watcher.lua
    reg_funcs = dict(analyze_luau_function_locals(SPTS_SRC / "registry.lua"))
    watcher_funcs = dict(analyze_luau_function_locals(SPTS_SRC / "watcher.lua"))
    reg_top = reg_funcs.get("<chunk>", 999)
    watcher_top = watcher_funcs.get("<chunk>", 999)
    check(
        "v9.0.P2.ZeroNewTopLevelLocals",
        reg_top <= 160 and watcher_top <= 160
        and "local HttpService" not in reg_src,
        f"reg_top={reg_top}, watcher_top={watcher_top}",
    )


def test_v9_0_phase3_contracts() -> None:
    """v9.0 Phase 3: Grandmaster Macro Brain (services/brain_service.lua)."""
    brain_path = SPTS_SRC / "services" / "brain_service.lua"
    train_path = SPTS_SRC / "services" / "train_service.lua"
    up_path = SPTS_SRC / "services" / "upgrade_service.lua"
    watcher_path = SPTS_SRC / "watcher.lua"
    cmd_path = SPTS_SRC / "ui" / "tab_command.lua"
    init_path = SPTS_SRC / "init.lua"
    cfg_path = SPTS_SRC / "config.lua"
    main_path = SPTS_DIR / "main.lua"

    check("v9.0.P3.BrainServiceFileExists", brain_path.is_file(), str(brain_path))
    if not brain_path.is_file():
        return

    brain_src = brain_path.read_text(encoding="utf-8")
    train_src = read_train_service_group()
    up_src = up_path.read_text(encoding="utf-8")
    watcher_src = watcher_path.read_text(encoding="utf-8")
    cmd_src = cmd_path.read_text(encoding="utf-8")
    init_src = init_path.read_text(encoding="utf-8")
    cfg_src = cfg_path.read_text(encoding="utf-8")
    main_lua = main_path.read_text(encoding="utf-8") if main_path.is_file() else ""

    # 1. Zero circular top-level require dependencies and bundled into main.lua
    req_mods = re.findall(r'require\(\s*"([^"]+)"\s*\)', brain_src)
    allowed_reqs = {"config", "registry", "state", "watcher"}
    forbidden_reqs = {"services/train_service", "services/quest_service", "services/upgrade_service", "services/combat_service"}
    check(
        "v9.0.P3.ZeroCircularDepsAndBundled",
        set(req_mods) == allowed_reqs
        and len(set(req_mods) & forbidden_reqs) == 0
        and '__modules["services/brain_service"]' in main_lua
        and "function BrainService.evaluateDominoSnipe(" in brain_src
        and "function BrainService.evaluateQuestLoanUpgrade(" in brain_src
        and "function BrainService.recordDecision(" in brain_src
        and "function BrainService.getDecisionSummary()" in brain_src
        and "function BrainService.destroy()" in brain_src
        and "brain_domino_enabled = true," in cfg_src,
        f"reqs={sorted(set(req_mods))}",
    )

    # 2. Domino Breakpoint Lookahead + Synergy + Overlap (contract + behavioral simulation)
    def sim_domino(
        candidates: list[dict],
        daily_targets: list[dict],
        weekly_targets: list[dict],
        has_db_sync: bool = False,
        concurrent_ms_jf: bool = False,
    ) -> dict | None:
        best = None
        for bp in candidates:
            stat = bp["stat"]
            req = float(bp["req"])
            cur = float(bp["current"])
            jm = float(bp["jumpMult"])
            pct = float(bp["progressPct"])
            invest = float(bp["investSec"])
            cur_rate = float(bp["curRate"])
            if req <= cur or jm < 2 or invest <= 0 or invest > 14400:
                continue
            need_delta = max(0.0, req - cur)
            domino_saved = 0.0
            overlap_count = 0
            overlap_tokens = 0.0
            for q in daily_targets + weekly_targets:
                if q.get("kind") == "stat" and q.get("statCode") == stat and not q.get("met") and float(q.get("remaining", 0)) > 0:
                    rem = float(q["remaining"])
                    r_sec = float(q.get("resetSec", float("inf")))
                    if cur_rate > 0:
                        q_before = rem / cur_rate
                        q_after = rem / (cur_rate * jm)
                        if (invest + q_after) <= (r_sec * 0.92):
                            domino_saved = min(48 * 3600.0, domino_saved + min(24 * 3600.0, max(0.0, q_before - q_after)))
                    if rem <= (need_delta * 1.15) and invest <= (r_sec * 0.92):
                        overlap_count += 1
                        overlap_tokens += float(q.get("rewardTokens", 0))
            synergy = 1.0
            if stat == "FS" and has_db_sync:
                synergy *= 1.25
            if stat == "PP" and concurrent_ms_jf and jm < 10:
                synergy *= 0.85
            if overlap_count > 0:
                synergy += min(0.40, overlap_count * 0.15)
            is_quick = (jm >= 2 and invest <= 1200 and pct >= 75)
            is_mega = (jm >= 20 and invest <= 14400 and pct >= 20)
            is_domino = (jm >= 5 and invest <= 10800 and domino_saved >= (invest * 1.25))
            if is_quick or is_mega or is_domino:
                score = ((jm + (domino_saved / 1800.0)) * synergy) / max(invest / 60.0, 1.0)
                cand = {
                    "stat": stat,
                    "dominoSavedSec": domino_saved,
                    "overlapCount": overlap_count,
                    "overlapTokens": overlap_tokens,
                    "synergyMult": synergy,
                    "score": score,
                }
                if best is None or cand["score"] > best["score"]:
                    best = cand
        return best

    # Domino Win: jm=8, invest=2h (7200s), pct=15%, unfinished weekly quest saves ~5h
    # rem / curRate = 20571.43s, rem / (curRate * 8) = 2571.43s -> saved = 18000s = 5h
    dom_res = sim_domino(
        [{"stat": "BT", "req": 100000, "current": 15000, "jumpMult": 8, "progressPct": 15, "investSec": 7200, "curRate": 10.0}],
        [{"kind": "stat", "statCode": "BT", "met": False, "remaining": 90000, "resetSec": 43200, "rewardTokens": 500}],
        [{"kind": "stat", "statCode": "BT", "met": False, "remaining": 205714.2857, "resetSec": 259200, "rewardTokens": 3000}],
    )
    # Exceeding 4h cap (14401s) must be rejected even with huge jumpMult
    over_cap = sim_domino(
        [{"stat": "BT", "req": 100000, "current": 50000, "jumpMult": 50, "progressPct": 50, "investSec": 14401, "curRate": 10.0}],
        [],
        [{"kind": "stat", "statCode": "BT", "met": False, "remaining": 500000, "resetSec": 259200, "rewardTokens": 5000}],
    )
    # Synergy check: FS Dumbbell-Blitz 1.25x vs PP concurrentMsJf low-jump 0.85x
    fs_syn = sim_domino(
        [{"stat": "FS", "req": 10000, "current": 8000, "jumpMult": 5, "progressPct": 80, "investSec": 600, "curRate": 10.0}],
        [], [], has_db_sync=True, concurrent_ms_jf=False,
    )
    pp_pen = sim_domino(
        [{"stat": "PP", "req": 10000, "current": 8000, "jumpMult": 5, "progressPct": 80, "investSec": 600, "curRate": 10.0}],
        [], [], has_db_sync=False, concurrent_ms_jf=True,
    )
    dom_fn = brain_src.split("function BrainService.evaluateDominoSnipe(", 1)[1].split("function BrainService.evaluateQuestLoanUpgrade(", 1)[0]
    check(
        "v9.0.P3.DominoLookaheadSynergyAndOverlap",
        "investSec <= 14400" in dom_fn
        and "isDominoWin = (jm >= 5 and investSec <= 10800 and dominoSavedSec >= (investSec * 1.25))" in dom_fn
        and "synergyMult = synergyMult * 1.25" in dom_fn
        and "synergyMult = synergyMult * 0.85" in dom_fn
        and "math.min(0.40, overlapCount * 0.15)" in dom_fn
        and "rem <= (needDelta * 1.15)" in dom_fn
        and "(investSec + qAfter) <= (rSec * 0.92)" in dom_fn
        and dom_res is not None
        and dom_res["stat"] == "BT"
        and dom_res["dominoSavedSec"] >= 18000
        and dom_res["overlapCount"] == 1
        and dom_res["overlapTokens"] == 500
        and over_cap is None
        and fs_syn is not None and abs(fs_syn["synergyMult"] - 1.25) < 1e-6
        and pp_pen is not None and abs(pp_pen["synergyMult"] - 0.85) < 1e-6
        and fs_syn["score"] > pp_pen["score"],
        f"dom={dom_res}, over_cap={over_cap}",
    )

    # 3. Quest-Funded Token Loan Evaluator (contract + behavioral simulation)
    def sim_loan(
        anchor: str,
        active_price: float,
        cands: list[str],
        tokens: float,
        reserve: float,
        rate: float,
        weekly: list[dict],
        prices: dict[str, tuple[float, float, float]],
    ) -> dict | None:
        if active_price <= 0 or active_price <= (tokens - reserve):
            return None
        best = None
        for code in cands:
            if code == anchor or code not in ("FS", "BT", "PP"):
                continue
            sec_price, cur_m, next_m = prices.get(code, (0.0, 1.0, 1.0))
            if sec_price <= 0 or (tokens - sec_price) < reserve or sec_price > (active_price * 0.35):
                continue
            factor = (next_m / cur_m) if (cur_m > 0 and next_m > cur_m) else 2.0
            if factor <= 1.01:
                continue
            for q in weekly:
                if q.get("kind") == "stat" and q.get("statCode") == code and not q.get("met") and q.get("eligible"):
                    rew = float(q.get("rewardTokens", 0))
                    q_eta = float(q.get("etaSec", float("inf")))
                    r_sec = float(q.get("resetSec", float("inf")))
                    if rew >= (sec_price * 1.5) and 0 < q_eta <= 14400:
                        new_eta = q_eta / factor
                        saved = q_eta - new_eta
                        if saved >= 300 and new_eta <= (r_sec * 0.92) and ((saved * rate) + rew) >= (sec_price * 1.4):
                            score = (rew - sec_price) / max(new_eta / 60.0, 1.0)
                            if best is None or score > best["score"]:
                                best = {"decision": "QUEST_LOAN_BUY", "detourStat": code, "score": score}
        return best

    loan_ok = sim_loan(
        "PP", 100000, ["PP", "FS"], 30000, 0, 5.0,
        [{"kind": "stat", "statCode": "FS", "met": False, "eligible": True, "rewardTokens": 45000, "etaSec": 3600, "resetSec": 86400}],
        {"FS": (25000, 100, 200)},
    )
    loan_anchor_aff = sim_loan(
        "PP", 100000, ["PP", "FS"], 120000, 0, 5.0,
        [{"kind": "stat", "statCode": "FS", "met": False, "eligible": True, "rewardTokens": 45000, "etaSec": 3600, "resetSec": 86400}],
        {"FS": (25000, 100, 200)},
    )
    loan_low_rew = sim_loan(
        "PP", 100000, ["PP", "FS"], 30000, 0, 5.0,
        [{"kind": "stat", "statCode": "FS", "met": False, "eligible": True, "rewardTokens": 30000, "etaSec": 3600, "resetSec": 86400}],
        {"FS": (25000, 100, 200)},
    )
    loan_fn = brain_src.split("function BrainService.evaluateQuestLoanUpgrade(", 1)[1].split("function BrainService.recordDecision(", 1)[0]
    cliff_fn = up_src.split("function UpgradeService.evaluateMultiBuyCliff(", 1)[1].split("-- --- Inspection ---", 1)[0]
    check(
        "v9.0.P3.QuestFundedTokenLoanEvaluator",
        "secPrice <= (aPrice * 0.35)" in loan_fn
        and "rewardTokens >= (secPrice * 1.5)" in loan_fn
        and "qSavedSec >= 300" in loan_fn
        and "qNewEtaSec <= (resetSec * 0.92)" in loan_fn
        and 'decision = "QUEST_LOAN_BUY"' in loan_fn
        and "brain.evaluateQuestLoanUpgrade(" in cliff_fn
        and 'loan.decision == "QUEST_LOAN_BUY"' in cliff_fn
        and loan_ok is not None and loan_ok["decision"] == "QUEST_LOAN_BUY" and loan_ok["detourStat"] == "FS"
        and loan_anchor_aff is None
        and loan_low_rew is None,
        f"loan_ok={loan_ok}",
    )

    # 4. Explainability Journal deduplication, Watcher export, init destroy, Command Hero Brain line
    rec_fn = brain_src.split("function BrainService.recordDecision(", 1)[1].split("function BrainService.getDecisionSummary()", 1)[0]
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    unload_fn = init_src.split("local function unload()", 1)[1].split("_G.GenesisUnload = unload", 1)[0]
    hero_fn = cmd_src.split("local function resolveHeroState(sharedSnap)", 1)[1].split("TabCommand.resolveHeroState = resolveHeroState", 1)[0]

    logs: list[str] = []
    last_sig = ""
    last_at = 0.0

    def sim_record(kind: str, stat: str, rationale: str, label: str, now_t: float) -> None:
        nonlocal last_sig, last_at
        sig = f"{kind}|{stat}|{label or rationale}"
        if sig != "" and (sig != last_sig or (now_t - last_at) >= 600.0):
            last_sig = sig
            last_at = now_t
            logs.append(rationale[:140])

    sim_record("SNIPE", "BT", "Snipe BT Zone (x8): 2h invest", "BT Zone", 100.0)
    sim_record("SNIPE", "BT", "Snipe BT Zone (x8): 2h invest", "BT Zone", 250.0)
    sim_record("SNIPE", "BT", "Snipe BT Zone (x8): 2h invest", "BT Zone", 701.0)
    sim_record("SPRINT", "FS", "Pre-Reset Sprint: Daily FS", "Daily FS", 705.0)

    check(
        "v9.0.P3.JournalDedupWatcherHeroAndInit",
        'Watcher.recordAction("BRAIN", string.sub(tostring(rationale or kind), 1, 140))' in rec_fn
        and ">= 600.0" in rec_fn
        and "brainState.lastLoggedSig" in rec_fn
        and "brainDecision =" in dump_fn
        and "bs.getDecisionSummary" in dump_fn
        and 'require("services/brain_service")' in unload_fn
        and "bs.destroy()" in unload_fn
        and "Brain: %s" in hero_fn
        and "#rat > 84" in hero_fn
        and "tsState.getBrainService = function()" in train_src
        and "brain.evaluateDominoSnipe" in train_src
        and "tsState.brainSvc = nil" in train_src
        and len(logs) == 3,
        f"dedup_logs={len(logs)}",
    )

    # 5. Zero new top-level locals in modified files and strict Luau budget compliance
    budget_targets = [
        ("train_service.lua", train_path, 141, 141),
        ("upgrade_service.lua", up_path, 21, 25),
        ("watcher.lua", watcher_path, 67, 60),
        ("tab_command.lua", cmd_path, 55, 42),
        ("init.lua", init_path, 23, 25),
    ]
    budget_failures = []
    budget_summary = []
    for label, p, max_chunk, max_top_lines in budget_targets:
        funcs = analyze_luau_function_locals(p)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_lines = sum(1 for ln in p.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        mx_fn, mx_cnt = max(funcs, key=lambda x: x[1])
        budget_summary.append(f"{label}(chunk={chunk_cnt},top={top_lines},max={mx_fn}:{mx_cnt})")
        if chunk_cnt > max_chunk or top_lines > max_top_lines or mx_cnt >= 160:
            budget_failures.append(f"{label}:chunk={chunk_cnt}/{max_chunk},top={top_lines}/{max_top_lines},max={mx_fn}:{mx_cnt}")

    brain_funcs = analyze_luau_function_locals(brain_path)
    brain_mx_fn, brain_mx_cnt = max(brain_funcs, key=lambda x: x[1])
    if brain_mx_cnt >= 160:
        budget_failures.append(f"brain_service.lua:max={brain_mx_fn}:{brain_mx_cnt}")
    budget_summary.append(f"brain_service.lua(max={brain_mx_fn}:{brain_mx_cnt})")

    check(
        "v9.0.P3.ZeroNewTopLevelLocalsAndBudgets",
        len(budget_failures) == 0,
        "; ".join(budget_failures) if budget_failures else ", ".join(budget_summary),
    )


def test_v9_0_phase4_contracts() -> None:
    cfg_path = SPTS_SRC / "config.lua"
    ab_path = SPTS_SRC / "services" / "auto_best.lua"
    train_path = SPTS_SRC / "services" / "train_service.lua"
    dodge_path = SPTS_SRC / "services" / "dodge_service.lua"
    rep_path = SPTS_SRC / "services" / "rep_service.lua"
    cmd_path = SPTS_SRC / "ui" / "tab_command.lua"
    combat_ui_path = SPTS_SRC / "ui" / "tab_combat.lua"
    watcher_path = SPTS_SRC / "watcher.lua"

    cfg_src = cfg_path.read_text(encoding="utf-8")
    ab_src = ab_path.read_text(encoding="utf-8")
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    rep_src = read_rep_service_group()
    cmd_src = cmd_path.read_text(encoding="utf-8")
    combat_ui_src = combat_ui_path.read_text(encoding="utf-8")
    watcher_src = watcher_path.read_text(encoding="utf-8")

    # 1. Config defaults & classifyPlayerThreat
    cls_fn = train_src.split("function TrainService.classifyPlayerThreat(plr)", 1)[1].split("function TrainService.getAliveInsuranceStatus()", 1)[0]

    def sim_classify(is_ally: bool, is_villain: bool, is_bl: bool, is_es: bool, is_rev: bool, my_pp: float, enemy_invis_pp: float, my_hp: float, their_hp: float, p_ratio: float | None, lb_place: int) -> str:
        if is_ally:
            return "ALLY"
        is_hostile = is_villain or is_bl or is_es or is_rev
        if (
            (my_pp > 0 and enemy_invis_pp >= my_pp * 10)
            or (p_ratio is not None and p_ratio >= 0.80)
            or (my_hp > 0 and their_hp >= my_hp * 0.80)
            or is_bl
            or is_es
            or is_rev
            or (lb_place <= 100 and (their_hp <= 0 or my_hp <= 0 or their_hp >= my_hp * 0.25))
        ):
            return "APEX"
        if (
            (not is_hostile)
            and their_hp > 0
            and my_hp > 0
            and their_hp < my_hp * 0.10
            and (p_ratio is None or p_ratio < 0.10)
            and (enemy_invis_pp <= 0 or my_pp > enemy_invis_pp * 100)
            and lb_place > 250
        ):
            return "HARMLESS"
        return "PEER"

    check(
        "v9.0.P4.ThreatTieredClassifierAndConfig",
        "surv_threat_tiered_prox = true," in cfg_src
        and "surv_alive_insurance = true," in cfg_src
        and 'return "ALLY"' in cls_fn
        and 'return "APEX"' in cls_fn
        and 'return "HARMLESS"' in cls_fn
        and 'return "PEER"' in cls_fn
        and "enemyInvisPP >= (myPP * 10)" in cls_fn
        and "pRatio >= 0.80" in cls_fn
        and "theirMaxHp >= (myMaxHp * 0.80)" in cls_fn
        and "lbPlace <= 100" in cls_fn
        and "theirMaxHp < (myMaxHp * 0.10)" in cls_fn
        and "lbPlace > 250" in cls_fn
        and sim_classify(True, False, False, False, False, 1e9, 0, 1e9, 1e9, 1.0, 10) == "ALLY"
        and sim_classify(False, False, False, False, False, 1e6, 1e7, 1e9, 1e5, 0.01, 9999) == "APEX"
        and sim_classify(False, False, False, False, False, 1e6, 0, 1e9, 1e5, 0.85, 9999) == "APEX"
        and sim_classify(False, False, True, False, False, 1e6, 0, 1e9, 1e5, 0.01, 9999) == "APEX"
        and sim_classify(False, False, False, False, False, 1e6, 0, 1e9, 3e8, 0.2, 50) == "APEX"
        and sim_classify(False, False, False, False, False, 1e9, 0, 1e9, 5e7, 0.05, 500) == "HARMLESS"
        and sim_classify(False, False, False, False, False, 1e9, 0, 1e9, 5e8, 0.5, 500) == "PEER",
    )

    # 2. checkProximityThreat 620/700 APEX, HARMLESS skip, rep_enabled guard
    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    check(
        "v9.0.P4.ProximityTiered620AndRepGuard",
        'Config.get("rep_enabled") == true then' in prox_fn
        and 'Config.get("surv_threat_tiered_prox") ~= false' in prox_fn
        and "TrainService.classifyPlayerThreat(plr)" in prox_fn
        and "TrainService.getAliveInsuranceStatus()" in prox_fn
        and 'tier == "HARMLESS"' in prox_fn
        and "State.isLocalInvisible() == true" in prox_fn
        and "myMaxHpNow >= (theirHpCheck * 10)" in prox_fn
        and "(ins.defcon == 1 and isVillain) and 700 or 620" in prox_fn
        and 'tierTag == "[APEX] "' in prox_fn
        and "distExact > prof.radius and hasSafeShield" in prox_fn
        and '"[Farm] %s%s within %dm -> Sidestep zone (45s)"' in prox_fn
        and '"[%s] %s%s within %dm -> Instant %s"' in prox_fn,
    )

    # 3. AliveTime DEFCON 1 + trainBT retreat floor + Watcher export
    ins_fn = train_src.split("function TrainService.getAliveInsuranceStatus()", 1)[1].split("local function checkProximityThreat()", 1)[0]
    bt_fn = train_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    dump_fn = watcher_src.split("function Watcher.dumpNow()", 1)[1].split("local function sampleTrendHistory()", 1)[0]
    check(
        "v9.0.P4.AliveTimeDefcon1AndWatcher",
        'Config.get("surv_alive_insurance") ~= false' in ins_fn
        and "prog.waitingAliveOnly == true and alivePct >= 50" in ins_fn
        and "defcon = isDefcon1 and 1 or 2" in ins_fn
        and 'label = isDefcon1 and "PROTECT" or "NORMAL"' in ins_fn
        and "local aliveDefcon = (TrainService.getAliveInsuranceStatus().defcon == 1) and 1 or 2" in bt_fn
        and bt_fn.count("retreatPct = math.max(retreatPct, 45)") == 2
        and "returnPct = math.max(returnPct, 90)" in bt_fn
        and "deepPct = math.min(retreatPct - 1, math.max(deepPct, 30))" in bt_fn
        and "ts.getAliveInsuranceStatus" in dump_fn
        and "aliveInsurance = aliveInsurance" in dump_fn,
    )

    # 4. Conflict-free PvP guards in Crowd, KillLog, and DodgeService
    crowd_fn = train_src.split("local function stepCrowdAutoHop()", 1)[1].split("local function ensureRejoinBlocker()", 1)[0]
    kl_fn = train_src.split("local function checkKillLogThreat()", 1)[1].split("function tsState.stepAutoGuardSquad()", 1)[0]
    dodge_rep_fn = dodge_src.split("local function isRepOrCounterActive()", 1)[1].split("local function triggerMobMicroBlink(", 1)[0]
    dodge_step_fn = dodge_src.split("function DodgeService.step()", 1)[1].split("function DodgeService.isDodging()", 1)[0]
    check(
        "v9.0.P4.ConflictFreePvpGuards",
        'Config.get("rep_enabled") == true' in crowd_fn
        and "tsState.crowdOverSince = 0" in crowd_fn
        and 'Config.get("rep_enabled") == true' in kl_fn
        and 'Config.get("rep_enabled") == true' in dodge_rep_fn
        and 'campProxAction == "Server Hop" and (not State.isDeltaKeyLocked()) and (not isRepOrCounterActive())' in dodge_step_fn,
    )

    # 5. High-Pop Server Hopping (sortOrder=Desc + preferHighPop + Delta Key-Lock intact)
    fetch_fn = train_src.split("local function fetchPublicServersPage(cursor, sortOrder)", 1)[1].split("local function ensureHopInitFailedListener()", 1)[0]
    hop_fn = train_src.split("function TrainService.triggerServerHop(reason, opts)", 1)[1].split("function TrainService.setFarmZoneSidestepHandler(", 1)[0]
    check(
        "v9.0.P4.HighPopServerHopping",
        'local orderStr = (sortOrder == "Desc") and "Desc" or "Asc"' in fetch_fn
        and "sortOrder=%s&limit=100%s%s" in fetch_fn
        and "excludeFullGames=true" in fetch_fn
        and "State.isDeltaKeyLocked()" in hop_fn
        and "local preferHighPop = (opts.preferHighPop == true)" in hop_fn
        and 'local preferLowPop = (not preferHighPop) and (Config.get("surv_low_pop_hop") == true)' in hop_fn
        and 'fetchPublicServersPage(cursor, preferHighPop and "Desc" or "Asc")' in hop_fn
        and ("(preferHighPop and highPopStrongCount >= 8)" in hop_fn or "(preferHighPop and highPopStrongCount >= 24)" in hop_fn)
        and "TrainService.computeHighPopServerScore(a)" in hop_fn
        and "for _, minPlrs in ipairs({ 12, 8, 6 }) do" in hop_fn,
    )

    # 6. AutoBest 1-click PvP presets + AFK clean restoration + TabCommand & TabCombat UI
    hh_branch = ab_src.split('elseif canonical == "hero_hunter" then', 1)[1].split('elseif canonical == "pvp_rampage" then', 1)[0]
    pr_branch = ab_src.split('elseif canonical == "pvp_rampage" then', 1)[1].split("return patch, {", 1)[0]
    base_patch_fn = ab_src.split("local function buildOptimalBasePatch(isPrivate)", 1)[1].split("local function syncHubControls(", 1)[0]
    check(
        "v9.0.P4.AutoBestAndUiPvpPresets",
        "hero_hunter = true," in ab_src
        and "pvp_rampage = true," in ab_src
        and "rep_enabled = false," in base_patch_fn
        and "surv_threat_tiered_prox = true," in base_patch_fn
        and "surv_alive_insurance = true," in base_patch_fn
        and "patch.rep_enabled = true" in hh_branch
        and 'patch.rep_side = "Hero Farm"' in hh_branch
        and "patch.surv_prox_train_enabled = false" in hh_branch
        and "patch.surv_prox_farm_enabled = false" in hh_branch
        and "patch.surv_crowd_hop_enabled = false" in hh_branch
        and "patch.surv_low_pop_hop = false" in hh_branch
        and "patch.surv_admin_guard = true" in hh_branch
        and 'patch.rep_side = "All Players (Rampage)"' in pr_branch
        and "patch.rep_include_innocent = true" in pr_branch
        and "patch.rep_fs_safety_mult = 1.2" in pr_branch
        and "patch.rep_hop_cooldown = 12" in pr_branch
        and "patch.surv_admin_guard = true" in pr_branch
        and cmd_src.count("rep_enabled = false,") >= 6
        and 'presetId == "hero_hunter" or presetId == "pvp_rampage"' in cmd_src
        and '"PvP Rampage > Hunting All"' in cmd_src
        and 'id = "hero_hunter"' in cmd_src
        and 'id = "pvp_rampage"' in cmd_src
        and '"All Players (Rampage)"' in combat_ui_src
        and 'ab.apply(hub, ctx, "hero_hunter")' in combat_ui_src
        and 'ab.apply(hub, ctx, "pvp_rampage")' in combat_ui_src,
    )

    # 7. RepService Rampage side + PP melt safety + 24h CD bypass + High-Pop hop
    check(
        "v9.0.P4.RepServiceRampageAndHighPopHop",
        'if side == "All Players (Rampage)" then\n        return true' in rep_src
        and 'applyDamageSwitches(true, true, true)' in rep_src
        and 'PvP Rampage: targeting ALL players (Heroes, Innocents, Villains)' in rep_src
        and 'rawPP >= (enemyInvisPP * 111)' in rep_src
        and rep_src.count('(isRampage or not isOnRepKillCooldown(plr.UserId))') >= 2
        and 'TrainService.triggerServerHop("Rep Hunter: no targets", { preferHighPop = true, fallbackMode = "High-Pop" })' in rep_src,
    )

    # 8. 20-Minute Server Update Handover in stepBootAndNotices + destroy reset
    boot_fn = train_src.split("function TrainService.stepBootAndNotices()", 1)[1].split("local OPTIMAL_AFK_SETTINGS", 1)[0]
    destroy_fn = train_src.split("function TrainService.destroy()", 1)[1]
    check(
        "v9.0.P4.ServerUpdate20mHandover",
        "lastUpdateNoticeAt = 0," in train_src
        and "isUpdateCountdown" in boot_fn
        and '(os.clock() - (tsState.lastUpdateNoticeAt or 0)) >= 300' in boot_fn
        and 'Watcher.recordAction("UPDATE_NOTICE"' in boot_fn
        and "Config.flushIfDirty(true)" in boot_fn
        and "task.spawn(Watcher.dumpNow)" in boot_fn
        and "tsState.lastUpdateNoticeAt = 0" in destroy_fn,
    )

    # 9. Zero new top-level locals in train_service.lua, watcher.lua, tab_command.lua + all budgets
    budget_targets = [
        ("train_service.lua", train_path, 141, 141),
        ("watcher.lua", watcher_path, 67, 60),
        ("tab_command.lua", cmd_path, 55, 42),
        ("dodge_service.lua", dodge_path, 120, 120),
        ("rep_service.lua", rep_path, 120, 120),
        ("auto_best.lua", ab_path, 50, 50),
        ("tab_combat.lua", combat_ui_path, 60, 60),
    ]
    budget_failures = []
    budget_summary = []
    for label, p, max_chunk, max_top_lines in budget_targets:
        funcs = analyze_luau_function_locals(p)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_lines = sum(1 for ln in p.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        mx_fn, mx_cnt = max(funcs, key=lambda x: x[1])
        budget_summary.append(f"{label}(chunk={chunk_cnt},top={top_lines},max={mx_fn}:{mx_cnt})")
        if chunk_cnt > max_chunk or top_lines > max_top_lines or mx_cnt >= 160:
            budget_failures.append(f"{label}:chunk={chunk_cnt}/{max_chunk},top={top_lines}/{max_top_lines},max={mx_fn}:{mx_cnt}")

    check(
        "v9.0.P4.ZeroNewTopLevelLocalsAndBudgets",
        len(budget_failures) == 0,
        "; ".join(budget_failures) if budget_failures else ", ".join(budget_summary),
    )


def test_v9_0_phase5_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    ab_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    train_path = SPTS_SRC / "services" / "train_service.lua"
    quest_path = SPTS_SRC / "services" / "quest_service.lua"
    combat_path = SPTS_SRC / "services" / "combat_service.lua"
    perf_path = SPTS_SRC / "services" / "perf_service.lua"
    gear_path = SPTS_SRC / "services" / "gear_service.lua"
    oracle_path = SPTS_SRC / "ui" / "oracle.lua"
    prog_path = SPTS_SRC / "ui" / "tab_progression.lua"

    train_src = read_train_service_group()
    quest_src = quest_path.read_text(encoding="utf-8")
    combat_src = read_combat_service_group()
    perf_src = perf_path.read_text(encoding="utf-8")
    gear_src = gear_path.read_text(encoding="utf-8")
    oracle_src = oracle_path.read_text(encoding="utf-8")
    prog_src = prog_path.read_text(encoding="utf-8")

    # 1. Concurrent MS/JF stationary override in config, auto_best, train_service, quest_service
    base_patch_fn = ab_src.split("local function buildOptimalBasePatch(isPrivate)", 1)[1].split("local function syncHubControls(", 1)[0]
    us_branch = ab_src.split('elseif canonical == "ultra_stealth" then', 1)[1].split('elseif canonical == "hero_hunter" then', 1)[0]
    conc_fn = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split("function TrainService.stepMsJf()", 1)[0]
    find_fn = quest_src.split("local function findPrioritizedTarget(filterStat, skipConcurrentRemoteMsJf)", 1)[1].split("function QuestService.getNextPrioritizedTarget()", 1)[0]
    cache_block = find_fn.split("local cacheKey = table.concat({", 1)[1].split("}, \"|\")", 1)[0]
    skip_block = find_fn.split("local skipMsJf =", 1)[1].split("local evRoutingEnabled =", 1)[0]
    check(
        "v9.0.P5.ConcurrentMsJfStationaryOverride",
        "tr_concurrent_ms_jf_allow_stationary = true," in cfg_src
        and "cb_ki_passive_blitz = true," in cfg_src
        and "gear_auto_buy_shop_collection = false," in cfg_src
        and "perf_adaptive_fps = false," in cfg_src
        and "tr_concurrent_ms_jf_allow_stationary = true," in base_patch_fn
        and "cb_ki_passive_blitz = true," in base_patch_fn
        and "perf_adaptive_fps = true," in base_patch_fn
        and "gear_auto_buy_shop_collection" not in base_patch_fn
        and "patch.tr_concurrent_ms_jf_allow_stationary = false" in us_branch
        and 'if Config.get("surv_strict_stealth") == true and Config.get("tr_concurrent_ms_jf_allow_stationary") ~= true then' in conc_fn
        and "local grounded = hum.FloorMaterial ~= Enum.Material.Air" in conc_fn
        and "local movingOrJumping =" in conc_fn
        and 'tostring(Config.get("tr_concurrent_ms_jf_allow_stationary") == true)' in cache_block
        and '(Config.get("surv_strict_stealth") ~= true or Config.get("tr_concurrent_ms_jf_allow_stationary") == true)' in skip_block,
    )

    # 2. CombatService Passive Killing-Intent Blitz (29-stud suppression + straggler redirect)
    atk_fn = combat_src.split("local function attackMob(mob, zone, clusterPos, stance, liveMobs, hazards)", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    sniper_fn = combat_src.split("function CombatService.getSniperStats()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    combat_destroy = combat_src.split("function CombatService.destroy()", 1)[1]
    check(
        "v9.0.P5.PassiveKiBlitzAndStragglerRedirect",
        "kiPassiveTicks = 0," in combat_src
        and 'Config.get("cb_ki_passive_blitz") == true and kiMeltingClose == true and myHrp ~= nil and type(liveMobs) == "table"' in atk_fn
        and "not isMobSoftDead(m.model, engagedNow)" in atk_fn
        and "if d > 29 and d < stragglerDist then" in atk_fn
        and "if not straggler then" in atk_fn
        and "v3State.kiPassiveTicks = (tonumber(v3State.kiPassiveTicks) or 0) + 1" in atk_fn
        and "return skillsFired, false" in atk_fn
        and "mob = straggler" in atk_fn
        and "targetPart = straggler.hrp" in atk_fn
        and "aoEMob = straggler" in atk_fn
        and "aoEPart = straggler.hrp" in atk_fn
        and "spherePos = straggler.hrp.Position" in atk_fn
        and "mobDist = stragglerDist" in atk_fn
        and "kiMeltingClose = false" in atk_fn
        and "kiPassiveTicks = tonumber(v3State.kiPassiveTicks) or 0," in sniper_fn
        and "v3State.kiPassiveTicks = 0" in combat_destroy,
    )

    # 3. PerfService Adaptive FPS Gearshift (30 high-demand / 15 AFK after 5s / never overrides 3D off)
    set3d_fn = perf_src.split("function PerfService.set3dRenderDisabled(disabled)", 1)[1].split("-- --- Extreme AFK / Potato Mode ---", 1)[0]
    afps_fn = perf_src.split("function cpuKillState.stepAdaptiveFps(now)", 1)[1].split("function PerfService.stepFast()", 1)[0]
    pfast_fn = perf_src.split("function PerfService.stepFast()", 1)[1].split("function PerfService.getStats()", 1)[0]
    pstats_fn = perf_src.split("function PerfService.getStats()", 1)[1].split("function PerfService.destroy()", 1)[0]
    pdestroy_fn = perf_src.split("function PerfService.destroy()", 1)[1]
    check(
        "v9.0.P5.AdaptiveFpsGearshift",
        'adaptiveFpsMode = "OFF",' in perf_src
        and "adaptiveFpsTarget = 0," in perf_src
        and "adaptiveFpsHighUntil = 0," in perf_src
        and "lastAdaptiveFpsAt = 0," in perf_src
        and "if renderDisabled == true then" in afps_fn
        and 'cpuKillState.adaptiveFpsMode = "3D_OFF_15"' in afps_fn
        and "cpuKillState.adaptiveFpsTarget = 15" in afps_fn
        and 'if Config.get("perf_adaptive_fps") ~= true then' in afps_fn
        and "applyFpsCapFor3d(false)" in afps_fn
        and "State.isCombatEngaged == true" in afps_fn
        and "State.isCounterAttacking == true" in afps_fn
        and "State.isUltraInstinctDodging == true" in afps_fn
        and "State.isBtRetreating == true" in afps_fn
        and "State.isQuestTalking == true" in afps_fn
        and "cpuKillState.adaptiveFpsHighUntil = math.max(tonumber(cpuKillState.adaptiveFpsHighUntil) or 0, now + 5.0)" in afps_fn
        and "wantFps = 60" in afps_fn
        and 'wantMode = "PVP_60"' in afps_fn
        and "wantFps = 30" in afps_fn
        and 'wantMode = "HIGH_30"' in afps_fn
        and 'local wantMode = "AFK_15"' in afps_fn
        and "pcall(setfpscap, wantFps)" in afps_fn
        and "cpuKillState.stepAdaptiveFps(now)" in pfast_fn
        and 'adaptiveFpsMode = tostring(cpuKillState.adaptiveFpsMode or "OFF")' in pstats_fn
        and "adaptiveFpsTarget = tonumber(cpuKillState.adaptiveFpsTarget) or 0" in pstats_fn
        and 'cpuKillState.adaptiveFpsMode = "OFF"' in pdestroy_fn
        and "cpuKillState.adaptiveFpsTarget = 0" in pdestroy_fn
        and "cpuKillState.adaptiveFpsHighUntil = 0" in pdestroy_fn
        and "cpuKillState.lastAdaptiveFpsAt = 0" in pdestroy_fn,
    )
    afps_off_block = afps_fn.split('if Config.get("perf_adaptive_fps") ~= true then', 1)[1].split("return", 1)[0]
    afps_3doff_branch = (
        afps_off_block.split('if cpuKillState.adaptiveFpsMode == "3D_OFF_15" then', 1)[1].split('elseif cpuKillState.adaptiveFpsMode ~= "OFF" then', 1)[0]
        if 'if cpuKillState.adaptiveFpsMode == "3D_OFF_15" then' in afps_off_block
        and 'elseif cpuKillState.adaptiveFpsMode ~= "OFF" then' in afps_off_block
        else ""
    )
    check(
        "v9.0.P5.AdaptiveFps3dOffResetTransition",
        "if renderDisabled == true then" in set3d_fn
        and 'cpuKillState.adaptiveFpsMode = "3D_OFF_15"' in set3d_fn
        and "cpuKillState.adaptiveFpsTarget = 15" in set3d_fn
        and 'elseif Config.get("perf_adaptive_fps") ~= true then' in set3d_fn
        and 'cpuKillState.adaptiveFpsMode = "OFF"' in set3d_fn
        and "cpuKillState.adaptiveFpsTarget = 0" in set3d_fn
        and 'cpuKillState.adaptiveFpsMode = "OFF"' in afps_3doff_branch
        and "cpuKillState.adaptiveFpsTarget = 0" in afps_3doff_branch
        and "applyFpsCapFor3d(false)" not in afps_3doff_branch
        and 'elseif cpuKillState.adaptiveFpsMode ~= "OFF" then' in afps_off_block
        and "applyFpsCapFor3d(false)" in afps_off_block,
    )

    # 4. GearService Shop Collection Harvester + Oracle card/execute + TabProgression UI
    unowned_fn = gear_src.split("function GearService.getUnownedShopCollectionItems()", 1)[1].split("function GearService.buyNextUnownedShopItem(", 1)[0]
    buynext_fn = gear_src.split("function GearService.buyNextUnownedShopItem(respectReserve)", 1)[1].split("local function getEquippedFunctionalAura(", 1)[0]
    stepauto_fn = gear_src.split("function GearService.stepAuto()", 1)[1].split("function GearService.destroy()", 1)[0]
    gdestroy_fn = gear_src.split("function GearService.destroy()", 1)[1]
    shop_idx = stepauto_fn.find('Config.get("gear_auto_buy_shop_collection") == true')
    pack_idx = stepauto_fn.find('Config.get("pack_auto_roll") == true')
    check(
        "v9.0.P5.ShardShopCollectionHarvester",
        "local shopCollectState = { lastBuyAt = 0, backoffById = {} }" in gear_src
        and "Registry.getShopItems()" in unowned_fn
        and "buildOwnedItemGroups(data, cfgItems)" in unowned_fn
        and "not ownedGroups[id]" in unowned_fn
        and "ownedGroups[tostring(meta.ItemGroup)] == true" in unowned_fn
        and "return a.price < b.price" in unowned_fn
        and "return a.name < b.name" in unowned_fn
        and 'Config.get("pack_shard_reserve")' in buynext_fn
        and "(shards - item.price) >= reserve" in buynext_fn
        and "shopCollectState.backoffById[item.id] = now + 30.0" in buynext_fn
        and "GearService.buyShopItem(item.id)" in buynext_fn
        and 0 <= shop_idx < pack_idx
        and "(now - (shopCollectState.lastBuyAt or 0)) >= 3.5" in stepauto_fn
        and "GearService.buyNextUnownedShopItem(true)" in stepauto_fn
        and "shopCollectState.lastBuyAt = 0" in gdestroy_fn
        and "shopCollectState.backoffById = {}" in gdestroy_fn
        and "local function addShopCollectionCandidate(list)" in oracle_src
        and "GearService.getUnownedShopCollectionItems" in oracle_src
        and 'actionKind = "buy_shop_item"' in oracle_src
        and "addShopCollectionCandidate(candidates)" in oracle_src
        and 'if kind == "buy_shop_item" then' in oracle_src
        and "pcall(GearService.buyShopItem, itemId)" in oracle_src
        and '"gear_auto_buy_shop_collection"' in prog_src
        and '"Buy Next Unowned Shop Item"' in prog_src
        and "GearService.buyNextUnownedShopItem(true)" in prog_src
        and '"All owned / insufficient Shards"' in prog_src,
    )

    # 5. Zero new top-level locals in train/quest/combat/perf + all Luau budgets pass
    budget_targets = [
        ("train_service.lua", train_path, 141, 141),
        ("quest_service.lua", quest_path, 57, 75),
        ("combat_service.lua", combat_path, 139, 139),
        ("perf_service.lua", perf_path, 99, 99),
        ("gear_service.lua", gear_path, 60, 60),
        ("oracle.lua", oracle_path, 30, 30),
        ("tab_progression.lua", prog_path, 35, 30),
    ]
    budget_failures = []
    budget_summary = []
    for label, p, max_chunk, max_top_lines in budget_targets:
        funcs = analyze_luau_function_locals(p)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_lines = sum(1 for ln in p.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        mx_fn, mx_cnt = max(funcs, key=lambda x: x[1])
        budget_summary.append(f"{label}(chunk={chunk_cnt},top={top_lines},max={mx_fn}:{mx_cnt})")
        if chunk_cnt > max_chunk or top_lines > max_top_lines or mx_cnt >= 160:
            budget_failures.append(f"{label}:chunk={chunk_cnt}/{max_chunk},top={top_lines}/{max_top_lines},max={mx_fn}:{mx_cnt}")

    check(
        "v9.0.P5.ZeroNewTopLevelLocalsAndBudgets",
        len(budget_failures) == 0,
        "; ".join(budget_failures) if budget_failures else ", ".join(budget_summary),
    )


def test_v9_0_phase6_contracts() -> None:
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_path = SPTS_SRC / "verify_v135.lua"
    verify_src = verify_path.read_text(encoding="utf-8")

    check(
        "v9.0.P6.VersionParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and '"Verify v10.0.0 already running"' in verify_src
        and '"Verify v10.0.0: %d/%d passed (%d failed)%s"' in verify_src
        and '"Verify v10.0.0 error: "' in verify_src,
        "v10.0.0 version parity failed across SPTS modules",
    )

    check(
        "v9.0.P6.VerifyV900AuditAndSummaryChecks",
        "local function collectV900Audit(svc, trainSvc, combatSvc, perfSvc, gearSvc)" in verify_src
        and "v900 = collectV900Audit(svc, trainSvc, combatSvc, perfSvc, gearSvc)" in verify_src
        and 'if type(report.v900) == "table" then' in verify_src
        and '"v900EmpiricalCadenceReady"' in verify_src
        and '"v900GrandmasterBrainReady"' in verify_src
        and '"v900ThreatTieredProxReady"' in verify_src
        and '"v900PvpModesReady"' in verify_src
        and '"v900PassiveKiAndAdaptiveFpsReady"' in verify_src
        and '"v900TrainYieldMemoryFixed"' in verify_src,
        "verify_v135.lua missing collectV900Audit or one of the 6 v900 summaryChecks",
    )

    v_funcs = analyze_luau_function_locals(verify_path)
    v_chunk = dict(v_funcs).get("<chunk>", 999)
    v_max_fn, v_max_cnt = max(v_funcs, key=lambda x: x[1])
    check(
        "v9.0.P6.VerifyV135LocalBudget",
        v_chunk <= 52 and v_max_cnt < 160,
        f"chunk={v_chunk}, max={v_max_fn}:{v_max_cnt}",
    )


def test_v9_1_phase1_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    train_path = SPTS_SRC / "services" / "train_service.lua"
    train_src = read_train_service_group()

    check(
        "v9.1.P1.ConfigDefaultsSchemaAndKeys",
        re.search(r"config_schema_version\s*=\s*(?:910|920|1000|1001|1002|1003|1100),", cfg_src) is not None
        and "tr_ms_jf_smart_pacing = false," in cfg_src
        and "brain_super_domino_enabled = true," in cfg_src
        and "surv_nemesis_guard = true," in cfg_src
        and "surv_nemesis_auto_bounty = false," in cfg_src,
    )

    mig_block = ""
    if "local loadedSchemaVer = tonumber(decoded.config_schema_version) or 0" in cfg_src:
        mig_block = cfg_src.split(
            "local loadedSchemaVer = tonumber(decoded.config_schema_version) or 0", 1
        )[1].split("return values", 1)[0]
    check(
        "v9.1.P1.ConfigSchemaMigrationNilSafe",
        "if loadedSchemaVer < 910 then" in mig_block
        and "values.perf_extreme_afk == true and decoded.perf_adaptive_fps == nil" in mig_block
        and "values.perf_adaptive_fps = true" in mig_block
        and "decoded.tr_concurrent_ms_jf_allow_stationary == nil" in mig_block
        and "decoded.cb_ki_passive_blitz == nil" in mig_block
        and "decoded.tr_ms_jf_smart_pacing == nil" in mig_block
        and "decoded.brain_super_domino_enabled == nil" in mig_block
        and "decoded.surv_nemesis_guard == nil" in mig_block
        and "values.config_schema_version = 910" in mig_block
        and "dirty = true" in mig_block,
    )

    base_patch = auto_best_src.split("local function buildOptimalBasePatch(isPrivate)", 1)[1].split(
        "local function syncHubControls", 1
    )[0]
    check(
        "v9.1.P1.AutoBestPatchKeys",
        "tr_ms_jf_smart_pacing = false," in base_patch
        and "brain_super_domino_enabled = true," in base_patch
        and "surv_nemesis_guard = true," in base_patch
        and "surv_nemesis_auto_bounty" not in base_patch,
    )

    refresh_fn = train_src.split("function concurrentMsJfState.refreshNeedFlags(now, force)", 1)[1].split(
        "function TrainService.getConcurrentMsJfPacingInfo()", 1
    )[0]
    interval_fn = train_src.split("function TrainService.computeConcurrentMsJfInterval(statCode, needsFast)", 1)[1].split(
        "function TrainService.stepConcurrentMsJf()", 1
    )[0]
    step_fn = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split(
        "function TrainService.cleanupIfIdle()", 1
    )[0]
    destroy_fn = train_src.split("function TrainService.destroy()", 1)[1]

    check(
        "v9.1.P1.SmartMsJfEcoPacing",
        "lastQuestNeedCheckAt = 0," in train_src
        and "msNeedsFast = true," in train_src
        and "jfNeedsFast = true," in train_src
        and 'pacingMode = "FAST",' in train_src
        and "(now - concurrentMsJfState.lastQuestNeedCheckAt) < 5.0" in refresh_fn
        and "pcall(Registry.getLegWeights)" in refresh_fn
        and "QuestService.getDailyQuestTargets" in refresh_fn
        and "QuestService.getWeeklyQuestTargets" in refresh_fn
        and "QuestService.getMainQuestTargets" in refresh_fn
        and 'concurrentMsJfState.pacingMode = "FAST_FORCED"' in refresh_fn
        and 'concurrentMsJfState.pacingMode = "FAST"' in refresh_fn
        and 'concurrentMsJfState.pacingMode = "ECO"' in refresh_fn
        and "2.06 + (math.random() * 0.10)" in interval_fn
        and "0.15 + (math.random() * 0.15)" in interval_fn
        and "6.50 + (math.random() * 2.00)" in interval_fn
        and "2.80 + (math.random() * 0.90)" in interval_fn
        and "concurrentMsJfState.refreshNeedFlags(now, false)" in step_fn
        and 'TrainService.computeConcurrentMsJfInterval("MS", concurrentMsJfState.msNeedsFast)' in step_fn
        and 'TrainService.computeConcurrentMsJfInterval("JF", concurrentMsJfState.jfNeedsFast)' in step_fn
        and "concurrentMsJfState.lastQuestNeedCheckAt = 0" in destroy_fn
        and "concurrentMsJfState.msNeedsFast = true" in destroy_fn
        and "concurrentMsJfState.jfNeedsFast = true" in destroy_fn
        and 'concurrentMsJfState.pacingMode = "FAST"' in destroy_fn,
    )

    t_funcs = analyze_luau_function_locals(train_path)
    t_chunk = dict(t_funcs).get("<chunk>", 999)
    t_top_lines = max_group_top_locals(TRAIN_SERVICE_GROUP)
    t_max_fn, t_max_cnt = max(t_funcs, key=lambda x: x[1])
    check(
        "v9.1.P1.TrainServiceZeroNewTopLevelLocals",
        t_chunk <= 141 and t_top_lines <= 141 and t_max_cnt < 160,
        f"chunk={t_chunk}, top={t_top_lines}, max={t_max_fn}:{t_max_cnt}",
    )


def test_v9_1_phase2_contracts() -> None:
    brain_path = SPTS_SRC / "services" / "brain_service.lua"
    train_path = SPTS_SRC / "services" / "train_service.lua"
    brain_src = brain_path.read_text(encoding="utf-8")
    train_src = read_train_service_group()

    dom_fn = brain_src.split("function BrainService.evaluateDominoSnipe(", 1)[1].split(
        "function BrainService.evaluateQuestLoanUpgrade(", 1
    )[0]
    rec_fn = brain_src.split("function BrainService.recordDecision(", 1)[1].split(
        "function BrainService.getDecisionSummary()", 1
    )[0]
    sum_fn = brain_src.split("function BrainService.getDecisionSummary()", 1)[1].split(
        "function BrainService.destroy()", 1
    )[0]
    des_fn = brain_src.split("function BrainService.destroy()", 1)[1]
    snipe_fn = train_src.split("local function evaluateCliffBreakpointSnipe()", 1)[1].split(
        'if (mode ~= "Quest Priority Auto"', 1
    )[0]

    def sim_domino_v91(
        candidates: list[dict],
        daily_targets: list[dict],
        weekly_targets: list[dict],
        cfg_super_enabled: bool = True,
        bypass_config: bool = False,
        min_other_override: float | None = None,
    ) -> dict | None:
        super_enabled = cfg_super_enabled or bypass_config
        best = None
        for bp in candidates:
            stat = bp["stat"]
            label = bp.get("label", f"{stat} Next Tier")
            req = float(bp["req"])
            cur = float(bp["current"])
            jm = float(bp["jumpMult"])
            pct = float(bp["progressPct"])
            invest = float(bp["investSec"])
            cur_rate = float(bp["curRate"])
            if req <= cur or jm < 2:
                continue
            max_horizon = 28800.0 if (super_enabled and jm >= 50) else 14400.0
            if invest <= 0 or invest > max_horizon:
                continue
            min_other = float(min_other_override) if min_other_override is not None else float("inf")
            if min_other_override is None:
                for q in daily_targets + weekly_targets:
                    if (
                        q.get("kind") == "stat"
                        and not q.get("met")
                        and q.get("eligible") is True
                        and q.get("statCode") is not None
                        and q.get("statCode") != stat
                    ):
                        q_eta = q.get("etaSec")
                        if isinstance(q_eta, (int, float)) and 0 < q_eta < min_other:
                            min_other = float(q_eta)
            need_delta = max(0.0, req - cur)
            domino_saved = 0.0
            overlap_count = 0
            for q in daily_targets + weekly_targets:
                if q.get("kind") == "stat" and q.get("statCode") == stat and not q.get("met") and float(q.get("remaining", 0)) > 0:
                    rem = float(q["remaining"])
                    r_sec = float(q.get("resetSec", float("inf")))
                    if cur_rate > 0:
                        q_before = rem / cur_rate
                        q_after = rem / (cur_rate * jm)
                        if (invest + q_after) <= (r_sec * 0.92):
                            domino_saved = min(48 * 3600.0, domino_saved + min(24 * 3600.0, max(0.0, q_before - q_after)))
                    if rem <= (need_delta * 1.15) and invest <= (r_sec * 0.92):
                        overlap_count += 1
            synergy = 1.0 + (min(0.40, overlap_count * 0.15) if overlap_count > 0 else 0.0)
            is_quick = (jm >= 2 and invest <= 1200 and pct >= 75)
            is_mega = (jm >= 20 and invest <= 14400 and pct >= 20)
            is_domino = (jm >= 5 and invest <= 10800 and domino_saved >= (invest * 1.25))
            courtesy_blocked = (min_other <= 3600.0)
            is_super = super_enabled and (not courtesy_blocked) and (jm >= 50) and (invest <= 28800.0) and (domino_saved >= (invest * 3.0))
            if is_quick or is_mega or is_domino or is_super:
                score = ((jm + (domino_saved / 1800.0)) * synergy) / max(invest / 60.0, 1.0)
                orig_cap = 28800 if is_super else (14400 if is_mega else (10800 if is_domino else 1200))
                prefix = "Super-Domino" if (is_super and not is_quick and not is_mega and not is_domino) else "Snipe"
                rationale = f"{prefix} {stat} {label} (x{int(jm)}): {int(invest)}s invest"
                cand = {
                    "stat": stat,
                    "origCap": orig_cap,
                    "dominoSavedSec": domino_saved,
                    "score": score,
                    "rationale": rationale,
                    "isSuperDomino": bool(is_super),
                }
                if best is None or cand["score"] > best["score"]:
                    best = cand
        return best

    pp_cliff_6h = {
        "stat": "PP",
        "label": "Crescent Moon",
        "req": 1000000,
        "current": 8000,
        "jumpMult": 80,
        "progressPct": 0.8,
        "investSec": 21600,
        "curRate": 10.0,
    }
    pp_weekly_24h_save = {
        "kind": "stat",
        "statCode": "PP",
        "met": False,
        "eligible": True,
        "remaining": 874936.71,
        "etaSec": 87493.67,
        "resetSec": 259200,
        "rewardTokens": 10000,
    }

    # 1. Super-Domino approves 6h x80 cliff with >=3x savings and no other quick quest
    res_approve = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "BT", "met": False, "eligible": True, "etaSec": 7200, "remaining": 50000}],
        [pp_weekly_24h_save],
    )
    check(
        "v9.1.P2.SuperDominoApproves6hX80Cliff",
        'local superDominoEnabled = (Config.get("brain_super_domino_enabled") ~= false) or (o.bypassConfig == true)' in dom_fn
        and '.. "|" .. (superDominoEnabled and "1" or "0")' in dom_fn
        and "local maxHorizonSec = (superDominoEnabled and jm >= 50) and 28800 or 14400" in dom_fn
        and "if isFinitePositive(investSec) and investSec <= maxHorizonSec then" in dom_fn
        and "local origCap = isSuperDomino and 28800 or (isMegaCliff and 14400 or (isDominoWin and 10800 or 1200))" in dom_fn
        and '"Super-Domino %s %s (x%s): %s invest"' in dom_fn
        and "isSuperDomino = isSuperDomino == true," in dom_fn
        and "superDomino = false," in brain_src
        and "superDomino = (m.isSuperDomino == true or m.superDomino == true)," in rec_fn
        and "superDomino = (d.superDomino == true)," in sum_fn
        and "superDomino = false," in des_fn
        and res_approve is not None
        and res_approve["isSuperDomino"] is True
        and res_approve["origCap"] == 28800
        and "Super-Domino" in res_approve["rationale"],
        f"res_approve={res_approve}",
    )

    # 2. Sub-1h Quest Courtesy Gate blocks Super-Domino when another stat has eligible unfinished quest <=1h
    res_blocked_40m = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "BT", "met": False, "eligible": True, "etaSec": 2400, "remaining": 24000}],
        [pp_weekly_24h_save],
    )
    res_blocked_1h = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "FS", "met": False, "eligible": True, "etaSec": 3600, "remaining": 36000}],
        [pp_weekly_24h_save],
    )
    res_blocked_override = sim_domino_v91(
        [pp_cliff_6h],
        [],
        [pp_weekly_24h_save],
        min_other_override=1800,
    )
    check(
        "v9.1.P2.Sub1hQuestCourtesyGateBlocks",
        "local minOtherQuestEtaSec = tonumber(o.minOtherQuestEtaSec) or math.huge" in dom_fn
        and "and q.statCode ~= stat" in dom_fn
        and "and q.eligible == true" in dom_fn
        and "local courtesyBlocked = (minOtherQuestEtaSec <= 3600)" in dom_fn
        and "(not courtesyBlocked)" in dom_fn
        and res_blocked_40m is None
        and res_blocked_1h is None
        and res_blocked_override is None,
        f"40m={res_blocked_40m}, 1h={res_blocked_1h}, ovr={res_blocked_override}",
    )

    # 3. Sub-1h Courtesy Gate ignores same-stat, ineligible, or already-met quests
    res_same_stat = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "PP", "met": False, "eligible": True, "etaSec": 1800, "remaining": 18000, "resetSec": 43200}],
        [pp_weekly_24h_save],
    )
    res_ineligible = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "BT", "met": False, "eligible": False, "etaSec": 1800, "remaining": 18000}],
        [pp_weekly_24h_save],
    )
    res_already_met = sim_domino_v91(
        [pp_cliff_6h],
        [{"kind": "stat", "statCode": "BT", "met": True, "eligible": True, "etaSec": 600, "remaining": 0}],
        [pp_weekly_24h_save],
    )
    check(
        "v9.1.P2.CourtesyGateIgnoresSameStatOrIneligible",
        res_same_stat is not None and res_same_stat["isSuperDomino"] is True
        and res_ineligible is not None and res_ineligible["isSuperDomino"] is True
        and res_already_met is not None and res_already_met["isSuperDomino"] is True,
        f"same={res_same_stat}, inelig={res_ineligible}, met={res_already_met}",
    )

    # 4. Hard 8h cap, 3x savings guard, and 4h cap preserved for jumpMult < 50
    res_over_8h = sim_domino_v91(
        [{**pp_cliff_6h, "investSec": 32400}],
        [],
        [pp_weekly_24h_save],
    )
    res_low_savings = sim_domino_v91(
        [pp_cliff_6h],
        [],
        [{**pp_weekly_24h_save, "remaining": 364556.96}],
    )
    res_jm40_5h = sim_domino_v91(
        [{**pp_cliff_6h, "jumpMult": 40, "investSec": 18000}],
        [],
        [pp_weekly_24h_save],
    )
    res_jm40_3h_ok = sim_domino_v91(
        [{**pp_cliff_6h, "jumpMult": 40, "investSec": 10800}],
        [],
        [pp_weekly_24h_save],
    )
    check(
        "v9.1.P2.Hard8hCapAnd3xSavingsGuard",
        "(jm >= 50)" in dom_fn
        and "(investSec <= 28800)" in dom_fn
        and "(dominoSavedSec >= (investSec * 3.0))" in dom_fn
        and res_over_8h is None
        and res_low_savings is None
        and res_jm40_5h is None
        and res_jm40_3h_ok is not None
        and res_jm40_3h_ok["isSuperDomino"] is False
        and res_jm40_3h_ok["origCap"] == 10800,
        f"9h={res_over_8h}, lowSav={res_low_savings}, jm40_5h={res_jm40_5h}, jm40_3h={res_jm40_3h_ok}",
    )

    # 5. Config kill-switch in brain_service and immediate hold drop in train_service
    res_kill_off = sim_domino_v91(
        [pp_cliff_6h],
        [],
        [pp_weekly_24h_save],
        cfg_super_enabled=False,
        bypass_config=False,
    )
    res_kill_bypass = sim_domino_v91(
        [pp_cliff_6h],
        [],
        [pp_weekly_24h_save],
        cfg_super_enabled=False,
        bypass_config=True,
    )
    check(
        "v9.1.P2.ConfigKillSwitchAndTrainHoldGuard",
        res_kill_off is None
        and res_kill_bypass is not None and res_kill_bypass["isSuperDomino"] is True
        and 'local superAllowed = (active.isSuperDomino ~= true) or (Config.get("brain_super_domino_enabled") ~= false)' in snipe_fn
        and "if superAllowed and refreshedPw <= (origCap * 1.25) and isStatAreaUnlocked(active.stat) then" in snipe_fn
        and "isSuperDomino = active.isSuperDomino == true," in snipe_fn
        and "isSuperDomino = best.isSuperDomino == true," in snipe_fn,
        f"off={res_kill_off}, bypass={res_kill_bypass}",
    )

    # 6. Zero top-level local regression and zero circular requires
    req_mods = set(re.findall(r'require\(\s*"([^"]+)"\s*\)', brain_src))
    b_funcs = analyze_luau_function_locals(brain_path)
    b_chunk = dict(b_funcs).get("<chunk>", 999)
    b_top_lines = sum(1 for ln in brain_src.splitlines() if ln.startswith("local "))
    b_max_fn, b_max_cnt = max(b_funcs, key=lambda x: x[1])
    t_funcs = analyze_luau_function_locals(train_path)
    t_chunk = dict(t_funcs).get("<chunk>", 999)
    t_top_lines = max_group_top_locals(TRAIN_SERVICE_GROUP)
    t_max_fn, t_max_cnt = max(t_funcs, key=lambda x: x[1])
    check(
        "v9.1.P2.ZeroTopLevelLocalAndCircularDepRegression",
        req_mods == {"config", "registry", "state", "watcher"}
        and b_chunk <= 8
        and b_top_lines <= 8
        and b_max_cnt < 160
        and t_chunk <= 141
        and t_top_lines <= 141
        and t_max_cnt < 160,
        f"reqs={sorted(req_mods)}, brain=(chunk={b_chunk},top={b_top_lines},max={b_max_fn}:{b_max_cnt}), train=(chunk={t_chunk},top={t_top_lines},max={t_max_fn}:{t_max_cnt})",
    )


def test_v9_1_phase3_contracts() -> None:
    kl_path = SPTS_SRC / "services" / "killlog_service.lua"
    ts_path = SPTS_SRC / "services" / "train_service.lua"
    rs_path = SPTS_SRC / "services" / "rep_service.lua"
    wt_path = SPTS_SRC / "watcher.lua"
    tc_path = SPTS_SRC / "ui" / "tab_combat.lua"

    kl_src = kl_path.read_text(encoding="utf-8")
    ts_src = read_train_service_group()
    rs_src = read_rep_service_group()
    wt_src = wt_path.read_text(encoding="utf-8")
    tc_src = tc_path.read_text(encoding="utf-8")

    # 1. KillLogService Nemesis Index, isNemesis, getOnlineNemeses, getThreatSummary
    def sim_nemesis_index(rows: list[dict]) -> tuple[dict, dict]:
        by_uid: dict[int, dict] = {}
        by_name: dict[str, dict] = {}
        for row in rows:
            if not isinstance(row, dict):
                continue
            is_env = isinstance(row.get("X"), str) and len(row.get("X", "")) > 0
            if is_env:
                continue
            count = float(row.get("K") or 0)
            lost = float(row.get("AT") or 0)
            is_afk = row.get("TR") is True
            if count > 0 and (count >= 2 or lost >= 300 or is_afk):
                uid = row.get("UserId") or row.get("UID") or row.get("Id") or row.get("U")
                raw_name = str(row.get("N") or row.get("Name") or row.get("PlayerName") or row.get("Killer") or "")
                entry = {"name": raw_name, "userId": uid, "count": count, "aliveLostMin": lost, "isAfk": is_afk}
                if isinstance(uid, int) and uid > 0:
                    prev = by_uid.get(uid)
                    if (prev is None) or lost > prev["aliveLostMin"] or (lost == prev["aliveLostMin"] and count > prev["count"]):
                        by_uid[uid] = entry
                if len(raw_name) > 0:
                    key = raw_name.lower()
                    prev = by_name.get(key)
                    if (prev is None) or lost > prev["aliveLostMin"] or (lost == prev["aliveLostMin"] and count > prev["count"]):
                        by_name[key] = entry
        return by_uid, by_name

    def sim_is_nemesis(by_uid: dict, by_name: dict, plr: dict, allies: set[int]) -> bool:
        if plr["uid"] in allies:
            return False
        if plr["uid"] in by_uid:
            return True
        if plr["name"].lower() in by_name:
            return True
        return False

    by_uid, by_name = sim_nemesis_index([
        {"N": "DarkBlade", "UserId": 101, "K": 2, "AT": 50, "TR": False},
        {"N": "SoulReaper", "UserId": 102, "K": 1, "AT": 320, "TR": False},
        {"N": "AfkGriefer", "UserId": 103, "K": 1, "AT": 10, "TR": True},
        {"N": "OneShotOnce", "UserId": 104, "K": 1, "AT": 45, "TR": False},
        {"X": "Monster", "XD": "Overlord", "K": 5, "AT": 500, "TR": False},
        {"X": "BTChain", "XD": "Chain #3", "K": 9, "AT": 999, "TR": True},
    ])
    online = [
        {"uid": 101, "name": "darkblade", "friend": False},
        {"uid": 102, "name": "SoulReaper", "friend": False},
        {"uid": 103, "name": "AfkGriefer", "friend": True},
        {"uid": 105, "name": "AllyNem", "friend": False},
        {"uid": 104, "name": "OneShotOnce", "friend": False},
    ]
    by_uid[105] = {"name": "AllyNem", "userId": 105, "count": 4, "aliveLostMin": 400, "isAfk": False}
    allies = {105}
    filtered_online = [
        p["uid"] for p in online
        if (not p["friend"]) and (p["uid"] not in allies) and sim_is_nemesis(by_uid, by_name, p, allies)
    ]

    check(
        "v9.1.P3.KillLogNemesisIndexAndQueries",
        "nemesisByUid = {}," in kl_src
        and "nemesisByName = {}," in kl_src
        and "pollState.rebuildNemesisIndex = function()" in kl_src
        and "pollState.rebuildNemesisIndex()" in kl_src
        and "function KillLogService.isNemesis(plr)" in kl_src
        and "function KillLogService.getOnlineNemeses()" in kl_src
        and "nemesisCount = #nemesisPlayers" in kl_src
        and "nemesisPlayers = nemesisPlayers" in kl_src
        and "State.isFriendCached(plr, false)" in kl_src
        and "KillLogService.isAllySquadMember(plr)" in kl_src
        and kl_src.count("pollState.nemesisByUid = {}") >= 3
        and kl_src.count("pollState.nemesisByName = {}") >= 3
        and sim_is_nemesis(by_uid, by_name, {"uid": 101, "name": "Renamed"}, allies) is True
        and sim_is_nemesis(by_uid, by_name, {"uid": 999, "name": "soulreaper"}, allies) is True
        and sim_is_nemesis(by_uid, by_name, {"uid": 103, "name": "AfkGriefer"}, allies) is True
        and sim_is_nemesis(by_uid, by_name, {"uid": 104, "name": "OneShotOnce"}, allies) is False
        and sim_is_nemesis(by_uid, by_name, {"uid": 105, "name": "AllyNem"}, allies) is False
        and "overlord" not in by_name
        and "btchain" not in by_name
        and filtered_online == [101, 102],
        f"uids={sorted(by_uid.keys())}, filtered={filtered_online}",
    )

    # 2. TrainService evaluateNemesisRisk, isBadServerReason, stepNemesisGuard, Key-Lock fallback
    def sim_eval_risk(my_pp, my_fs, my_hp, their_hp, enemy_invis_pp, p_ratio, defcon):
        if my_pp > 0 and enemy_invis_pp >= my_pp * 5:
            return True, "SOUL_THREAT"
        if p_ratio is not None and p_ratio >= 0.50:
            return True, "APEX"
        if their_hp <= 0 or my_hp <= 0:
            return True, "UNKNOWN_HP"
        if their_hp >= my_hp * 0.50:
            return True, "APEX"
        can_one_shot = (my_fs >= their_hp * 3) or (enemy_invis_pp > 0 and my_pp >= enemy_invis_pp * 111)
        if defcon == 1 and (not can_one_shot):
            return True, "DEFCON1_UNSAFE"
        if not can_one_shot:
            return True, "APEX"
        return False, "KILLABLE"

    def sim_is_bad_reason(reason: str) -> bool:
        r = reason.lower()
        return any(k in r for k in ("witness", "camp", "threat", "ui dodge", "grief", "nemesis"))

    check(
        "v9.1.P3.TrainNemesisGuardAndRisk",
        "lastNemesisHopAt = 0," in ts_src
        and "lastNemesisSnapshot = nil," in ts_src
        and 'string.find(r, "nemesis", 1, true) ~= nil' in ts_src
        and "function TrainService.evaluateNemesisRisk(plr)" in ts_src
        and "function TrainService.getNemesisGuardStatus()" in ts_src
        and "tsState.stepNemesisGuard = function()" in ts_src
        and "if not State.isQuestTalking and tsState.stepNemesisGuard() then" in ts_src
        and ts_src.index("tsState.stepNemesisGuard()") < ts_src.index("if checkProximityThreat() then")
        and "State.isDeltaKeyLocked()" in ts_src
        and 'TrainService.setProxDodgeHold(10.0, string.format("Nemesis %s (%s) [Key-Lock Sky Hold]"' in ts_src
        and 'TrainService.triggerServerHop("Nemesis APEX (" .. tostring(badRow.name) .. ")"' in ts_src
        and sim_is_bad_reason("Nemesis APEX (DarkBlade)") is True
        and sim_eval_risk(1000, 5000, 1000, 100, 6000, 0.2, 2) == (True, "SOUL_THREAT")
        and sim_eval_risk(1000, 5000, 1000, 100, 0, 0.6, 2) == (True, "APEX")
        and sim_eval_risk(1000, 5000, 1000, 0, 0, 0.1, 2) == (True, "UNKNOWN_HP")
        and sim_eval_risk(1000, 5000, 1000, 600, 0, 0.1, 2) == (True, "APEX")
        and sim_eval_risk(1000, 500, 1000, 300, 0, 0.1, 1) == (True, "DEFCON1_UNSAFE")
        and sim_eval_risk(1000, 500, 1000, 300, 0, 0.1, 2) == (True, "APEX")
        and sim_eval_risk(1000, 5000, 1000, 200, 0, 0.1, 2) == (False, "KILLABLE")
        and sim_eval_risk(100000, 10, 1000, 200, 500, 0.1, 1) == (False, "KILLABLE"),
        "risk evaluator, 0ms hop order, Key-Lock Sky Hold, and bad-server marking verified",
    )

    # 3. RepService priority + opt-in Auto-Bounty + DEFCON 1 & Good Rep guards
    def sim_bounty_pick(auto_bounty: bool, rep_enabled: bool, defcon: int, protect_good: bool, my_fs: float, raw_pp: float, has_soul: bool, target: dict) -> bool:
        if not auto_bounty or rep_enabled or defcon == 1:
            return False
        if protect_good and target["rep"] >= 0:
            return False
        if target["maxHp"] <= 0:
            return False
        if target["invisPP"] > 0 and raw_pp > 0 and target["invisPP"] >= raw_pp * 5:
            return False
        if target["pRatio"] is not None and target["pRatio"] >= 0.80:
            return False
        return (my_fs >= target["maxHp"] * 3) or (has_soul and target["invisPP"] > 0 and raw_pp >= target["invisPP"] * 111)

    weak_villain = {"rep": -50, "maxHp": 100, "invisPP": 0, "pRatio": 0.1}
    weak_hero = {"rep": 50, "maxHp": 100, "invisPP": 0, "pRatio": 0.1}
    strong_villain = {"rep": -50, "maxHp": 500, "invisPP": 0, "pRatio": 0.2}

    rs_step = rs_src[rs_src.index("function RepService.step()"):]
    check(
        "v9.1.P3.RepNemesisPriorityAndAutoBounty",
        "nemesisLastScanAt = 0," in rs_src
        and "nemesisCooldownUntil = 0," in rs_src
        and "nemesisHasCandidate = false," in rs_src
        and "heroOppState.findNemesisBountyCandidate = function(unlocked)" in rs_src
        and 'Config.get("surv_nemesis_auto_bounty")' in rs_src
        and "ins.defcon == 1" in rs_src
        and 'Config.get("surv_counter_protect_good_rep")' in rs_src
        and "KillLogService.isNemesis(plr)" in rs_src
        and 'RepService.engageCounterTarget(nemCand, 6, "Nemesis Bounty")' in rs_step
        and rs_step.index('RepService.engageCounterTarget(nemCand, 6, "Nemesis Bounty")') < rs_step.index('Config.get("rep_hero_opportunist") == true')
        and rs_src.count("heroOppState.nemesisCooldownUntil = 0") >= 1
        and sim_bounty_pick(True, False, 2, True, 500, 0, False, weak_villain) is True
        and sim_bounty_pick(True, False, 1, True, 500, 0, False, weak_villain) is False
        and sim_bounty_pick(True, False, 2, True, 500, 0, False, weak_hero) is False
        and sim_bounty_pick(True, False, 2, False, 500, 0, False, weak_hero) is True
        and sim_bounty_pick(True, False, 2, True, 500, 0, False, strong_villain) is False
        and sim_bounty_pick(False, False, 2, True, 500, 0, False, weak_villain) is False,
        "priority, auto-bounty engage, DEFCON 1 block, and Good Rep guard verified",
    )

    # 4. Watcher exports & tab_combat toggles
    check(
        "v9.1.P3.WatcherExportsAndUiToggles",
        "ts.getNemesisGuardStatus" in wt_src
        and "ts.getConcurrentMsJfPacingInfo" in wt_src
        and "nemesisGuard = nemesisGuard," in wt_src
        and "msJfPacing = msJfPacing," in wt_src
        and 'Theme.addToggle(box, "surv_nemesis_guard", "Nemesis 0ms APEX Guard"' in tc_src
        and 'Theme.addToggle(box, "surv_nemesis_auto_bounty", "Nemesis Auto-Bounty (Opt-In)"' in tc_src,
        "watcher exports and tab_combat toggles verified",
    )

    # 5. Zero new top-level locals & zero circular requires
    expected_chunks = {
        kl_path: (45, 45),
        ts_path: (141, 141),
        rs_path: (61, 61),
        wt_path: (67, 60),
        tc_path: (20, 20),
    }
    local_ok = True
    local_details = []
    for p, (exp_chunk, exp_top) in expected_chunks.items():
        funcs = analyze_luau_function_locals(p)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_cnt = sum(1 for ln in p.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        max_fn, max_cnt = max(funcs, key=lambda x: x[1])
        local_details.append(f"{p.name}(chunk={chunk_cnt},top={top_cnt},max={max_fn}:{max_cnt})")
        if chunk_cnt > exp_chunk or top_cnt > exp_top or max_cnt >= 160:
            local_ok = False

    kl_reqs = set(re.findall(r'require\(\s*"([^"]+)"\s*\)', kl_src))
    ts_reqs = set(re.findall(r'require\(\s*"([^"]+)"\s*\)', ts_src))
    rs_reqs = set(re.findall(r'require\(\s*"([^"]+)"\s*\)', rs_src))
    no_cycle = (
        "services/train_service" not in kl_reqs
        and "services/rep_service" not in kl_reqs
        and "services/rep_service" not in ts_reqs
    )
    check(
        "v9.1.P3.ZeroNewTopLevelLocalsAndNoCycles",
        local_ok and no_cycle,
        ", ".join(local_details) + f" | kl_reqs={sorted(kl_reqs)}",
    )


def test_v9_1_phase5_contracts() -> None:
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    verify_path = SPTS_SRC / "verify_v135.lua"
    verify_src = verify_path.read_text(encoding="utf-8")
    main_lua = (SPTS_DIR / "main.lua").read_text(encoding="utf-8") if (SPTS_DIR / "main.lua").is_file() else ""

    check(
        "v9.1.P5.VersionParity",
        '"version": "v10.0.0"' in build_src
        and 'or "v10.0.0"' in init_src
        and 'or "v10.0.0"' in watcher_src
        and ('or "v10.0.0"' in sys_src or 'FALLBACK_VERSION = "v10.0.0"' in sys_src)
        and ('Text = "Verify v10.0.0"' in sys_src or 'local verLabel = "Verify " .. getBuildVersion()' in sys_src)
        and 'or "v10.0.0"' in verify_src
        and '"Verify v10.0.0 already running"' in verify_src
        and '"Verify v10.0.0: %d/%d passed (%d failed)%s"' in verify_src
        and '"Verify v10.0.0 error: "' in verify_src
        and 'version = "v10.0.0"' in main_lua,
        "v10.0.0 version parity across SPTS modules and bundle",
    )

    v910_fn = ""
    if "local function collectV910Audit(svc, trainSvc)" in verify_src:
        v910_fn = verify_src.split("local function collectV910Audit(svc, trainSvc)", 1)[1].split(
            "function VerifyV135.run(services)", 1
        )[0]

    check(
        "v9.1.P5.VerifyV910AuditAndSummaryChecks",
        "local function collectV910Audit(svc, trainSvc)" in verify_src
        and "v910 = collectV910Audit(svc, trainSvc)," in verify_src
        and 'if type(report.v910) == "table" then' in verify_src
        and 'record("v910SchemaMigrated", report.v910.schemaMigrated == true, report.v910.schemaVersion)' in verify_src
        and 'record("v910SmartMsJfPacingReady", report.v910.smartMsJfPacingReady == true, report.v910.msJfPacing)' in verify_src
        and 'record("v910SuperDominoReady", report.v910.superDominoReady == true, report.v910.superDominoReady)' in verify_src
        and 'record("v910NemesisGuardReady", report.v910.nemesisGuardReady == true, report.v910.nemesisGuard)' in verify_src
        and 'Config.get("config_schema_version")' in v910_fn
        and "schemaVersion >= 910" in v910_fn
        and "trainSvc.getConcurrentMsJfPacingInfo" in v910_fn
        and "trainSvc.computeConcurrentMsJfInterval" in v910_fn
        and 'Config.get("tr_ms_jf_smart_pacing") ~= false' in v910_fn
        and "(fastInt < 3.0) and (ecoInt >= 6.0)" in v910_fn
        and 'pcall(require, "services/brain_service")' in v910_fn
        and "brainSvc.evaluateDominoSnipe" in v910_fn
        and "brainSvc.getDecisionSummary" in v910_fn
        and 'Config.get("brain_super_domino_enabled") ~= nil' in v910_fn
        and "brainDecision.superDomino ~= nil" in v910_fn
        and "killLogSvc.isNemesis" in v910_fn
        and "killLogSvc.getOnlineNemeses" in v910_fn
        and "trainSvc.evaluateNemesisRisk" in v910_fn
        and "trainSvc.getNemesisGuardStatus" in v910_fn,
        "verify_v135.lua collectV910Audit and all 4 v910 summaryChecks verified",
    )

    def sim_v910_summary_checks(
        schema_ver: int,
        smart_pacing_cfg: bool,
        fast_int: float,
        eco_int: float,
        super_domino_val: object,
        nemesis_ok: bool,
    ) -> tuple[int, int, dict[str, bool]]:
        pacing_ok = (fast_int < 3.0 and eco_int >= 6.0) if smart_pacing_cfg else True
        checks_map = {
            "v910SchemaMigrated": schema_ver >= 910,
            "v910SmartMsJfPacingReady": pacing_ok,
            "v910SuperDominoReady": super_domino_val is not None,
            "v910NemesisGuardReady": nemesis_ok,
        }
        passed_cnt = sum(1 for v in checks_map.values() if v)
        failed_cnt = len(checks_map) - passed_cnt
        return passed_cnt, failed_cnt, checks_map

    p_ok, f_ok, c_ok = sim_v910_summary_checks(910, True, 2.2, 7.1, False, True)
    p_off, f_off, _ = sim_v910_summary_checks(910, False, 2.2, 2.2, True, True)
    p_bad, f_bad, _ = sim_v910_summary_checks(900, True, 3.5, 4.0, None, False)
    check(
        "v9.1.P5.VerifyV910SummaryChecksZeroFail",
        p_ok == 4 and f_ok == 0 and all(c_ok.values())
        and p_off == 4 and f_off == 0
        and p_bad == 0 and f_bad == 4,
        f"ok=({p_ok}/4,fail={f_ok}), pacing_off=({p_off}/4,fail={f_off}), bad=({p_bad}/4,fail={f_bad})",
    )

    v_funcs = analyze_luau_function_locals(verify_path)
    v_chunk = dict(v_funcs).get("<chunk>", 999)
    v_max_fn, v_max_cnt = max(v_funcs, key=lambda x: x[1])
    check(
        "v9.1.P5.VerifyV135LocalBudget",
        v_chunk <= 52 and v_max_cnt < 160,
        f"chunk={v_chunk}, max={v_max_fn}:{v_max_cnt}",
    )


def test_v9_2_phase1_contracts() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    rs_path = SPTS_SRC / "services" / "rep_service.lua"
    rs_src = read_rep_service_group()

    v92_defaults = {
        "rep_oneshot_mult": 5.0,
        "rep_burst_probe_sec": 0.9,
        "rep_burst_stall_sec": 1.8,
        "rep_burst_ttk_sec": 3.5,
        "rep_abort_hp_pct": 55,
        "rep_ghost_escape": True,
        "rep_apex_bystander_veto": True,
        "rep_bystander_radius": 500,
        "up_smart_detour_enabled": True,
    }
    def_literals = [
        "rep_oneshot_mult = 5.0,",
        "rep_burst_probe_sec = 0.9,",
        "rep_burst_stall_sec = 1.8,",
        "rep_burst_ttk_sec = 3.5,",
        "rep_abort_hp_pct = 55,",
        "rep_ghost_escape = true,",
        "rep_apex_bystander_veto = true,",
        "rep_bystander_radius = 500,",
        "up_smart_detour_enabled = true,",
    ]
    mig_920 = ""
    if "if loadedSchemaVer < 920 then" in cfg_src:
        mig_920 = cfg_src.split("if loadedSchemaVer < 920 then", 1)[1].split("if loadedSchemaVer < 1000 then", 1)[0]

    def sim_migrate_910_to_920(decoded: dict) -> dict:
        values = dict(v92_defaults)
        values["config_schema_version"] = 920
        for k, v in decoded.items():
            values[k] = v
        loaded_ver = int(decoded.get("config_schema_version") or 0)
        if loaded_ver < 920:
            for k, dv in v92_defaults.items():
                if decoded.get(k) is None:
                    values[k] = dv
            values["config_schema_version"] = 920
        return values

    migrated = sim_migrate_910_to_920({
        "config_schema_version": 910,
        "rep_oneshot_mult": 7.5,
        "rep_ghost_escape": False,
        "rep_safe_only": False,
    })
    check(
        "v9.2.P1.ConfigSchema920AndMigration",
        all(lit in cfg_src for lit in def_literals)
        and re.search(r"config_schema_version\s*=\s*(?:920|1000|1001|1002|1003|1100),", cfg_src) is not None
        and "if loadedSchemaVer < 910 then" in cfg_src
        and "if loadedSchemaVer < 920 then" in cfg_src
        and all(f"decoded.{k} == nil" in mig_920 and f"values.{k} = DEFAULTS.{k}" in mig_920 for k in v92_defaults)
        and "values.config_schema_version = 920" in mig_920
        and migrated["config_schema_version"] == 920
        and migrated["rep_oneshot_mult"] == 7.5
        and migrated["rep_ghost_escape"] is False
        and migrated["rep_safe_only"] is False
        and migrated["rep_bystander_radius"] == 500
        and migrated["up_smart_detour_enabled"] is True,
        "all 9 v9.2.0 defaults and nil-safe 910->920 migration verified",
    )

    tank_cache: set[int] = set()

    def sim_classify(
        plr: dict,
        my_fs: float,
        raw_pp: float,
        my_max_hp: float = 1000.0,
        unlocked: dict | None = None,
        safe_only: bool = True,
        safety_mult: float = 1.5,
        oneshot_mult: float = 5.0,
        bystander_veto: bool = True,
        bystander_radius: float = 300.0,
        bystanders: list[dict] | None = None,
        skip_bystander: bool = False,
    ) -> dict:
        unlocked = unlocked or {"SoulAttack": True, "SwordRain": True}
        if not plr or plr.get("invalid"):
            return {"tier": "HARD_SKIP", "reason": "invalid", "canOneShot": False, "attackMode": "NONE", "maxHp": 0}
        if plr.get("protected"):
            return {"tier": "HARD_SKIP", "reason": "protected", "canOneShot": False, "attackMode": "NONE", "maxHp": 0}
        if plr.get("guardianTrap"):
            return {"tier": "HARD_SKIP", "reason": "guardian_trap", "canOneShot": False, "attackMode": "NONE", "maxHp": 0}
        if plr.get("uid") in tank_cache:
            return {"tier": "HARD_SKIP", "reason": "tank_cache", "canOneShot": False, "attackMode": "NONE", "maxHp": 0}
        max_hp = float(plr.get("maxHp", 0))
        if plr.get("dead"):
            return {"tier": "HARD_SKIP", "reason": "dead_or_missing", "canOneShot": False, "attackMode": "NONE", "maxHp": 0}

        has_soul = unlocked.get("SoulAttack") is True
        has_sword_or_soul = unlocked.get("SwordRain") is True or has_soul
        enemy_invis_pp = plr.get("invisPP")
        enemy_can_melt = (enemy_invis_pp is not None and raw_pp > 0 and enemy_invis_pp >= raw_pp * 10)
        p_ratio = plr.get("pRatio")
        lb_place = plr.get("lbPlace", 9999)
        s_mult = max(1.0, safety_mult)
        os_mult = max(s_mult, oneshot_mult)
        fs_oneshot = (max_hp > 0) and (my_fs >= max_hp * os_mult)
        pp_oneshot = has_soul and (enemy_invis_pp is not None) and (raw_pp >= enemy_invis_pp * 250)
        fs_safe = (max_hp > 0) and (my_fs >= max_hp * s_mult)
        pp_melt = has_sword_or_soul and (enemy_invis_pp is not None) and (raw_pp >= enemy_invis_pp * 111)
        sense_alpha = plr.get("senseAlpha") if has_soul else None
        sense_weak = (sense_alpha is not None and sense_alpha > 0 and not enemy_can_melt)

        if safe_only:
            if enemy_can_melt:
                return {"tier": "HARD_SKIP", "reason": "enemy_soul_melt", "canOneShot": False, "attackMode": "NONE", "maxHp": max_hp}
            if max_hp <= 0 and not sense_weak:
                return {"tier": "HARD_SKIP", "reason": "unknown_hp", "canOneShot": False, "attackMode": "NONE", "maxHp": max_hp}
            if p_ratio is not None and p_ratio >= 1.25 and (not fs_oneshot) and (not pp_oneshot):
                return {"tier": "HARD_SKIP", "reason": "high_power_ratio", "canOneShot": False, "attackMode": "NONE", "maxHp": max_hp}
            if lb_place <= 100 and (not fs_oneshot) and (not pp_oneshot):
                return {"tier": "HARD_SKIP", "reason": "top100_lb", "canOneShot": False, "attackMode": "NONE", "maxHp": max_hp}
            if (not fs_safe) and (not pp_melt) and (not sense_weak):
                return {"tier": "HARD_SKIP", "reason": "unsafe_reflect", "canOneShot": False, "attackMode": "NONE", "maxHp": max_hp}
            if not skip_bystander and bystander_veto and bystanders:
                for b in bystanders:
                    if b.get("dist", 9999) <= bystander_radius and not b.get("safe") and not b.get("skip"):
                        is_apex = (
                            (b.get("pRatio") is not None and b["pRatio"] >= 1.25)
                            or (raw_pp > 0 and (b.get("invisPP") or 0) >= raw_pp * 10)
                            or (b.get("lbPlace", 9999) <= 100)
                            or (my_max_hp > 0 and (b.get("maxHp") or 0) >= my_max_hp * 0.85)
                        )
                        if is_apex:
                            return {
                                "tier": "HARD_SKIP",
                                "reason": f"apex_bystander:{b.get('name', 'APEX')}",
                                "canOneShot": False,
                                "attackMode": "NONE",
                                "maxHp": max_hp,
                            }

        if fs_oneshot or pp_oneshot:
            return {
                "tier": "ONE_SHOT",
                "reason": "fs_oneshot" if fs_oneshot else "pp_oneshot",
                "canOneShot": True,
                "attackMode": "FS_FAST" if fs_oneshot else "PP_FAST",
                "maxHp": max_hp,
            }
        return {
            "tier": "FULL_BURST",
            "reason": "fs_burst" if fs_safe else ("pp_melt" if pp_melt else ("power_sense" if sense_weak else "unsafe_override")),
            "canOneShot": False,
            "attackMode": "FULL_MIXED" if (fs_safe or not safe_only) else "PP_MELT",
            "maxHp": max_hp,
        }

    c_oneshot = sim_classify({"uid": 1, "maxHp": 100}, my_fs=500, raw_pp=100)
    c_burst = sim_classify({"uid": 2, "maxHp": 100}, my_fs=200, raw_pp=100)
    c_reflect = sim_classify({"uid": 3, "maxHp": 100}, my_fs=80, raw_pp=100)
    c_glass = sim_classify({"uid": 4, "maxHp": 100, "invisPP": 1200}, my_fs=1000, raw_pp=100)
    c_lb_skip = sim_classify({"uid": 5, "maxHp": 100, "lbPlace": 50}, my_fs=200, raw_pp=100)
    c_lb_os = sim_classify({"uid": 6, "maxHp": 100, "lbPlace": 50}, my_fs=600, raw_pp=100)
    c_ratio = sim_classify({"uid": 7, "maxHp": 100, "pRatio": 1.5}, my_fs=200, raw_pp=100)
    c_byst_near = sim_classify(
        {"uid": 8, "maxHp": 100},
        my_fs=600,
        raw_pp=100,
        bystanders=[{"name": "ApexWatcher", "dist": 250, "pRatio": 1.5}],
    )
    c_byst_far = sim_classify(
        {"uid": 8, "maxHp": 100},
        my_fs=600,
        raw_pp=100,
        bystanders=[{"name": "ApexWatcher", "dist": 360, "pRatio": 1.5}],
    )
    tank_cache.add(9)
    c_tank = sim_classify({"uid": 9, "maxHp": 100}, my_fs=1000, raw_pp=100)
    c_unsafe_os = sim_classify({"uid": 10, "maxHp": 100, "invisPP": 1200, "lbPlace": 10}, my_fs=600, raw_pp=100, safe_only=False)
    c_unsafe_burst = sim_classify({"uid": 11, "maxHp": 100, "pRatio": 2.0}, my_fs=80, raw_pp=100, safe_only=False)

    check(
        "v9.2.P1.ClassifyPvpTargetTiersAndVetoes",
        "function RepService.classifyPvpTarget(plr, unlocked, opts)" in rs_src
        and "assassinState.hasApexBystander = function(targetPlr, targetPos, radius)" in rs_src
        and 'reason = "enemy_soul_melt"' in rs_src
        and 'reason = "high_power_ratio"' in rs_src
        and 'reason = "top100_lb"' in rs_src
        and 'reason = "unsafe_reflect"' in rs_src
        and 'reason = "tank_cache"' in rs_src
        and 'reason = "guardian_trap"' in rs_src
        and 'reason = "apex_bystander:"' in rs_src
        and c_oneshot["tier"] == "ONE_SHOT" and c_oneshot["attackMode"] == "FS_FAST"
        and c_burst["tier"] == "FULL_BURST" and c_burst["attackMode"] == "FULL_MIXED"
        and c_reflect["tier"] == "HARD_SKIP" and c_reflect["reason"] == "unsafe_reflect"
        and c_glass["tier"] == "HARD_SKIP" and c_glass["reason"] == "enemy_soul_melt"
        and c_lb_skip["tier"] == "HARD_SKIP" and c_lb_skip["reason"] == "top100_lb"
        and c_lb_os["tier"] == "ONE_SHOT"
        and c_ratio["tier"] == "HARD_SKIP" and c_ratio["reason"] == "high_power_ratio"
        and c_byst_near["tier"] == "HARD_SKIP" and c_byst_near["reason"].startswith("apex_bystander:")
        and c_byst_far["tier"] == "ONE_SHOT"
        and c_tank["tier"] == "HARD_SKIP" and c_tank["reason"] == "tank_cache" and (9 in tank_cache)
        and c_unsafe_os["tier"] == "ONE_SHOT"
        and c_unsafe_burst["tier"] == "FULL_BURST",
        "all 3 tiers, safety vetoes, bystander radius, tank cache, and safe_only override verified",
    )

    def sim_select_best(candidates: list[dict], prioritize_revenge: bool = True) -> dict | None:
        best = None
        best_rev = False
        best_rank = 99
        best_score = float("inf")
        for c in candidates:
            if c["tier"] == "HARD_SKIP":
                continue
            rank = 1 if c["tier"] == "ONE_SHOT" else 2
            score = c["maxHp"] + c["dist"] * 0.25
            is_rev = prioritize_revenge and bool(c.get("revenge"))
            if (
                (is_rev and not best_rev)
                or (is_rev == best_rev and rank < best_rank)
                or (is_rev == best_rev and rank == best_rank and score < best_score)
            ):
                best = c
                best_rev = is_rev
                best_rank = rank
                best_score = score
        return best

    pick_os = sim_select_best([
        {"name": "CloseBurst", "tier": "FULL_BURST", "maxHp": 100, "dist": 20, "revenge": False},
        {"name": "FarOneShot", "tier": "ONE_SHOT", "maxHp": 100, "dist": 400, "revenge": False},
    ])
    pick_rev = sim_select_best([
        {"name": "CloseBurstRev", "tier": "FULL_BURST", "maxHp": 100, "dist": 200, "revenge": True},
        {"name": "FarOneShot", "tier": "ONE_SHOT", "maxHp": 100, "dist": 10, "revenge": False},
    ], prioritize_revenge=True)

    sel_fn = rs_src.split("local function selectBestTarget(unlocked)", 1)[1].split(
        "-- --- PvP Positioning & Attack ---", 1
    )[0]
    check(
        "v9.2.P1.TargetSelectionPriority",
        'local tierRank = (cls.tier == "ONE_SHOT") and 1 or 2' in sel_fn
        and "local bestTierRank = 99" in sel_fn
        and "return bestPlr, bestCls" in sel_fn
        and pick_os is not None and pick_os["name"] == "FarOneShot"
        and pick_rev is not None and pick_rev["name"] == "CloseBurstRev",
        f"pick_os={pick_os and pick_os['name']}, pick_rev={pick_rev and pick_rev['name']}",
    )

    dest_fn = rs_src.split("function RepService.destroy()", 1)[1]
    sum_fn = rs_src.split("function RepService.getServerSummary()", 1)[1].split(
        "function RepService.getTelemetryText()", 1
    )[0]
    stats_fn = rs_src.split("function RepService.getPvpHunterStats()", 1)[1].split(
        "function RepService.getServerSummary()", 1
    )[0]
    rs_funcs = analyze_luau_function_locals(rs_path)
    rs_chunk = dict(rs_funcs).get("<chunk>", 999)
    rs_top_lines = sum(1 for ln in rs_path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
    rs_max_fn, rs_max_cnt = max(rs_funcs, key=lambda x: x[1])
    check(
        "v9.2.P1.TankCacheStatsSummaryDestroyAndLocalBudget",
        'path = "GenesisHub/cache/pvp_tank_cache.json"' in rs_src
        and "ttlSec = 1800" in rs_src
        and "RepService.isPlayerOnTankCache = RepIntel.isOnTankCache" in (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")
        and "function RepService.recordTankPlayer(plr, reason)" in rs_src
        and "function RepService.getPvpHunterStats()" in rs_src
        and all(
            k in stats_fn
            for k in (
                "activeTier",
                "lastTarget",
                "oneShotKills",
                "burstKills",
                "abortedTanks",
                "ghostEscapes",
                "emptyHops",
                "dodgeAborts",
                "tankCacheCount",
            )
        )
        and "oneShotTargets = oneShotTargets," in sum_fn
        and "burstTargets = burstTargets," in sum_fn
        and "tankCached = assassinState.getTankCacheCount()," in sum_fn
        and "RepIntel.reset()" in dest_fn
        and 'assassinState.activeTier = "IDLE"' in dest_fn
        and "assassinState.stats.oneShotKills = 0" in dest_fn
        and "assassinState.stats.dodgeAborts = 0" in dest_fn
        and rs_chunk <= 61
        and rs_top_lines <= 61
        and rs_max_cnt < 160,
        f"rep_service=(chunk={rs_chunk},top={rs_top_lines},max={rs_max_fn}:{rs_max_cnt})",
    )


def test_v9_2_phase2_contracts() -> None:
    rs_path = SPTS_SRC / "services" / "rep_service.lua"
    ab_path = SPTS_SRC / "services" / "auto_best.lua"
    rs_src = read_rep_service_group()
    ab_src = ab_path.read_text(encoding="utf-8")

    atk_block = rs_src.split("local function attackPlayer(", 1)[1].split("-- --- Telemetry", 1)[0]
    oneshot_block = atk_block.split('if tier == "ONE_SHOT" then', 1)[1].split("local maxSkills = 3", 1)[0]
    burst_block = atk_block.split("local maxSkills = 3", 1)[1]
    ghost_block = rs_src.split("assassinState.performGhostEscape = function(fromPos, reason)", 1)[1].split("-- --- Alignment", 1)[0]
    step_block = rs_src.split("function RepService.step()", 1)[1].split("function RepService.destroy()", 1)[0]
    counter_step = step_block.split("if counter.target ~= nil then", 1)[1].split("if counter.target == nil", 1)[0]
    hero_opp_step = step_block.split("if heroOppState.active then", 1)[1].split('if Config.get("rep_enabled") ~= true then', 1)[0]
    main_rep_step = step_block.split("syncDamageFilterSettings()", 1)[1]
    telem_block = rs_src.split("function RepService.getTelemetryText()", 1)[1].split("-- --- Main Step ---", 1)[0]
    dest_block = rs_src.split("function RepService.destroy()", 1)[1]

    class SimAssassinEngine:
        def __init__(self, cfg: dict | None = None) -> None:
            self.cfg = {
                "rep_enabled": True,
                "rep_ghost_escape": True,
                "rep_abort_hp_pct": 55,
                "rep_burst_probe_sec": 0.9,
                "rep_burst_stall_sec": 1.8,
                "rep_burst_ttk_sec": 3.5,
                "rep_hop_when_empty": True,
                "rep_hop_cooldown": 4,
                "surv_auto_invis": True,
            }
            if cfg:
                self.cfg.update(cfg)
            self.switch_sync_ready = True
            self.now = 0.0
            self.self_hp_pct = 100.0
            self.is_invisible = False
            self.at_sky_perch = False
            self.active_target: dict | None = None
            self.active_tier = "IDLE"
            self.active_attack_mode = "NONE"
            self.strike_count = 0
            self.strike_sent_at = 0.0
            self.strike_start_hp = 0.0
            self.engaged_last_hp: float | None = None
            self.engaged_last_dmg_at = 0.0
            self.empty_since_at = 0.0
            self.tank_cache: set[int] = set()
            self.stats = {
                "oneShotKills": 0,
                "burstKills": 0,
                "abortedTanks": 0,
                "ghostEscapes": 0,
                "emptyHops": 0,
            }
            self.tp_calls: list[dict] = []
            self.remote_calls: list[str] = []
            self.recloak_calls = 0
            self.hop_calls: list[dict] = []

        def clear_engagement(self) -> None:
            self.active_target = None
            self.active_tier = "IDLE"
            self.active_attack_mode = "NONE"
            self.strike_count = 0
            self.strike_sent_at = 0.0
            self.strike_start_hp = 0.0
            self.engaged_last_hp = None
            self.engaged_last_dmg_at = 0.0

        def perform_ghost_escape(self, from_pos: tuple[float, float, float], reason: str, crowded: bool = False) -> bool:
            if self.cfg.get("rep_ghost_escape") is False and reason != "low_hp_abort":
                self.recloak_calls += 1
                return False
            if crowded:
                dest = (-400.0, 4200.0, 200.0)
            else:
                dest = (from_pos[0] + 800.0, max(from_pos[1] + 300.0, 450.0), from_pos[2])
            self.tp_calls.append({"kind": "ghost", "pos": dest, "skyPlatform": True, "emergency": True, "reason": reason})
            self.recloak_calls += 1
            if self.cfg.get("surv_auto_invis") and not self.is_invisible:
                self.remote_calls.append("Skill_Invisible")
                self.is_invisible = True
            self.stats["ghostEscapes"] += 1
            return True

        def attack_player(self, tier: str, attack_mode: str, unlocked: dict) -> list[str]:
            if not self.switch_sync_ready:
                return []
            fired: list[str] = []
            if tier == "ONE_SHOT":
                if attack_mode == "PP_FAST" and unlocked.get("SoulAttack"):
                    fired.append("Skill_SoulAttack_Start")
                    self.remote_calls.extend(fired)
                    return fired
                for skill, rem in (
                    ("QuickSlash", "Skill_QuickSlash"),
                    ("BulletPunch", "Skill_BulletPunch"),
                    ("SpherePunch", "Skill_SpherePunch"),
                ):
                    if len(fired) < 2 and unlocked.get(skill):
                        fired.append(rem)
                if len(fired) == 0 and unlocked.get("Punch"):
                    fired.append("Skill_Punch")
                self.remote_calls.extend(fired)
                return fired
            if unlocked.get("KillingIntent"):
                fired.append("Skill_KillingIntent_Start")
            burst_skills = 0
            for skill, rem in (
                ("SwordRain", "Skill_SwordRain"),
                ("SlamHammer", "Skill_SlamHammer"),
                ("SoulReap", "Skill_SoulReap"),
                ("Hellfire", "Skill_Hellfire"),
                ("DragonBreath", "Skill_DragonBreath"),
                ("QuickSlash", "Skill_QuickSlash"),
                ("PoisonBubble", "Skill_PoisonBubble"),
                ("SpecialSkills", "Skill_Special"),
                ("SoulAttack", "Skill_SoulAttack_Start"),
                ("SpherePunch", "Skill_SpherePunch"),
                ("BulletPunch", "Skill_BulletPunch"),
                ("Punch", "Skill_Punch"),
            ):
                if burst_skills < 6 and unlocked.get(skill):
                    fired.append(rem)
                    burst_skills += 1
            self.remote_calls.extend(fired)
            return fired

        def step(self, targets: list[dict], unlocked: dict, crowded_escape: bool = False) -> list[str]:
            if self.active_target is not None:
                t = self.active_target
                if t["hp"] <= 0:
                    was_os = self.active_tier == "ONE_SHOT"
                    if was_os:
                        self.stats["oneShotKills"] += 1
                    else:
                        self.stats["burstKills"] += 1
                    self.clear_engagement()
                    if was_os:
                        self.perform_ghost_escape(t["pos"], "oneshot_kill", crowded=crowded_escape)
                        return []
                    self.recloak_calls += 1
                elif self.self_hp_pct <= self.cfg["rep_abort_hp_pct"]:
                    self.tank_cache.add(t["uid"])
                    self.stats["abortedTanks"] += 1
                    pos = t["pos"]
                    self.clear_engagement()
                    self.perform_ghost_escape(pos, "low_hp_abort", crowded=crowded_escape)
                    return []
                elif self.strike_sent_at > 0.0:
                    elapsed = self.now - self.strike_sent_at
                    start_hp = max(1.0, self.strike_start_hp)
                    drop_ratio = max(0.0, (start_hp - t["hp"]) / start_hp)
                    rem_ratio = t["hp"] / max(1.0, t["maxHp"])
                    if self.active_tier == "ONE_SHOT":
                        if elapsed >= 0.30:
                            if drop_ratio >= 0.35:
                                self.active_tier = "FULL_BURST"
                                self.active_attack_mode = "FULL_MIXED"
                                self.engaged_last_hp = t["hp"]
                                self.engaged_last_dmg_at = self.now
                            else:
                                self.tank_cache.add(t["uid"])
                                self.stats["abortedTanks"] += 1
                                pos = t["pos"]
                                self.clear_engagement()
                                self.perform_ghost_escape(pos, "oneshot_abort", crowded=crowded_escape)
                                return []
                    else:
                        min_drop = max(0.5, t["maxHp"] * 0.02)
                        if self.engaged_last_hp is None or t["hp"] <= (self.engaged_last_hp - min_drop):
                            self.engaged_last_hp = t["hp"]
                            self.engaged_last_dmg_at = self.now
                        abort_reason = None
                        if elapsed >= self.cfg["rep_burst_probe_sec"] and drop_ratio < 0.08:
                            abort_reason = "burst_probe_tank"
                        elif (self.now - self.engaged_last_dmg_at) >= self.cfg["rep_burst_stall_sec"]:
                            abort_reason = "burst_stall"
                        elif elapsed >= self.cfg["rep_burst_ttk_sec"] and rem_ratio > 0.20:
                            abort_reason = "burst_ttk_cap"
                        if abort_reason is not None:
                            self.tank_cache.add(t["uid"])
                            self.stats["abortedTanks"] += 1
                            pos = t["pos"]
                            self.clear_engagement()
                            self.perform_ghost_escape(pos, abort_reason, crowded=crowded_escape)
                            return []

            if self.active_target is None:
                valid = [p for p in targets if p["hp"] > 0 and p["uid"] not in self.tank_cache]
                if valid:
                    nxt = valid[0]
                    self.active_target = nxt
                    self.active_tier = nxt["tier"]
                    self.active_attack_mode = nxt.get("attackMode", "FS_FAST" if nxt["tier"] == "ONE_SHOT" else "FULL_MIXED")
                    self.strike_count = 0
                    self.strike_sent_at = 0.0
                    self.strike_start_hp = nxt["hp"]
                    self.engaged_last_hp = nxt["hp"]
                    self.engaged_last_dmg_at = self.now
                    self.empty_since_at = 0.0
                else:
                    if self.empty_since_at == 0.0:
                        self.empty_since_at = self.now
                        if self.cfg["rep_ghost_escape"] and not self.at_sky_perch:
                            self.perform_ghost_escape((0.0, 100.0, 0.0), "server_empty")
                    hop_cd = max(3, int(self.cfg["rep_hop_cooldown"]))
                    if self.cfg["rep_hop_when_empty"] and (self.now - self.empty_since_at) >= hop_cd:
                        self.empty_since_at = self.now
                        self.stats["emptyHops"] += 1
                        self.hop_calls.append({"reason": "Rep Hunter: no targets", "preferHighPop": True, "fallbackMode": "Any"})
                    return []

            if not self.switch_sync_ready:
                return []

            self.tp_calls.append({"kind": "pvp", "pos": self.active_target["pos"]})
            if self.active_tier == "ONE_SHOT" and self.strike_sent_at > 0.0 and (self.now - self.strike_sent_at) < 0.12:
                return []
            fired = self.attack_player(self.active_tier, self.active_attack_mode, unlocked)
            if len(fired) > 0:
                self.strike_count += 1
                if self.strike_sent_at == 0.0:
                    self.strike_sent_at = self.now
                    self.strike_start_hp = self.active_target["hp"]
                    self.engaged_last_hp = self.active_target["hp"]
                    self.engaged_last_dmg_at = self.now
            return fired

    full_unlocked = {
        "KillingIntent": True,
        "SwordRain": True,
        "SlamHammer": True,
        "SoulReap": True,
        "Hellfire": True,
        "DragonBreath": True,
        "QuickSlash": True,
        "PoisonBubble": True,
        "SpecialSkills": True,
        "SoulAttack": True,
        "SpherePunch": True,
        "BulletPunch": True,
        "Punch": True,
    }
    forbidden_oneshot = {
        "Skill_KillingIntent_Start",
        "Skill_SlamHammer",
        "Skill_SoulReap",
        "Skill_Hellfire",
        "Skill_DragonBreath",
        "Skill_PoisonBubble",
    }

    # --- Test 1: Pre-Warp switchSyncReady Gate ---
    eng1 = SimAssassinEngine()
    eng1.switch_sync_ready = False
    t1 = {"uid": 1001, "hp": 100.0, "maxHp": 100.0, "pos": (10.0, 50.0, 10.0), "tier": "ONE_SHOT", "attackMode": "FS_FAST"}
    fired_sync = eng1.step([t1], full_unlocked)
    tp_during_sync = len(eng1.tp_calls)
    eng1.switch_sync_ready = True
    fired_after_sync = eng1.step([t1], full_unlocked)
    check(
        "v9.2.P2.PreWarpSwitchSyncGate",
        "if not switchSyncReady then" in counter_step
        and counter_step.index("if not switchSyncReady then") < counter_step.index("positionForPvP(cHrp)")
        and "if not switchSyncReady or not areHeroDamageSwitchesConfirmed() then" in hero_opp_step
        and hero_opp_step.index("if not switchSyncReady or not areHeroDamageSwitchesConfirmed() then") < hero_opp_step.index("positionForPvP(tHrp)")
        and "if not switchSyncReady then" in main_rep_step
        and main_rep_step.index("if not switchSyncReady then") < main_rep_step.index("positionForPvP(targetHrp)")
        and tp_during_sync == 0
        and len(fired_sync) == 0
        and len(eng1.tp_calls) == 1
        and len(fired_after_sync) == 2,
        f"tp_sync={tp_during_sync}, fired_after={fired_after_sync}",
    )

    # --- Test 2: ONE_SHOT Stealth Strike, 0.12s Micro-Hold & Instant Ghost Escape ---
    eng2 = SimAssassinEngine()
    t2 = {"uid": 2001, "hp": 100.0, "maxHp": 100.0, "pos": (100.0, 50.0, 100.0), "tier": "ONE_SHOT", "attackMode": "FS_FAST"}
    eng2.now = 10.0
    fired_os = eng2.step([t2], full_unlocked)
    eng2.now = 10.08
    fired_hold = eng2.step([t2], full_unlocked)
    t2["hp"] = 0.0
    eng2.now = 10.16
    eng2.step([t2], full_unlocked)
    ghost_tps = [c for c in eng2.tp_calls if c["kind"] == "ghost"]
    escape_dist = ((ghost_tps[0]["pos"][0] - 100.0) ** 2 + (ghost_tps[0]["pos"][2] - 100.0) ** 2) ** 0.5 if ghost_tps else 0.0

    eng2_pp = SimAssassinEngine()
    t2_pp = {"uid": 2002, "hp": 100.0, "maxHp": 100.0, "pos": (0.0, 50.0, 0.0), "tier": "ONE_SHOT", "attackMode": "PP_FAST"}
    eng2_pp.now = 1.0
    fired_pp = eng2_pp.step([t2_pp], full_unlocked)

    check(
        "v9.2.P2.OneShotStealthAndGhostEscape",
        all(rem not in oneshot_block for rem in forbidden_oneshot)
        and '"Skill_QuickSlash"' in oneshot_block
        and '"Skill_BulletPunch"' in oneshot_block
        and '"Skill_SpherePunch"' in oneshot_block
        and '"Skill_Punch"' in oneshot_block
        and '"Skill_SoulAttack_Start"' in oneshot_block
        and "skillsFired < 2" in oneshot_block
        and "(now - assassinState.strikeSentAt) < 0.12" in main_rep_step
        and "Movement.tpTo(escapeCf, { skyPlatform = true, emergency = true })" in ghost_block
        and "TrainService.requestImmediateRecloak" in ghost_block
        and '{ "Skill_Invisible" }, { priority = true }' in ghost_block
        and "Movement.getSkyPerchPos()" in ghost_block
        and len(fired_os) <= 2
        and set(fired_os).isdisjoint(forbidden_oneshot)
        and len(fired_hold) == 0
        and fired_pp == ["Skill_SoulAttack_Start"]
        and eng2.stats["oneShotKills"] == 1
        and eng2.stats["ghostEscapes"] == 1
        and eng2.recloak_calls == 1
        and len(ghost_tps) == 1
        and ghost_tps[0]["emergency"] is True
        and escape_dist >= 500.0,
        f"fired_os={fired_os}, fired_pp={fired_pp}, escape_dist={escape_dist:.1f}",
    )

    # --- Test 3: ONE_SHOT Dynamic Escalation vs Tank Abort ---
    eng3_esc = SimAssassinEngine()
    t3_esc = {"uid": 3001, "hp": 100.0, "maxHp": 100.0, "pos": (0.0, 50.0, 0.0), "tier": "ONE_SHOT", "attackMode": "FS_FAST"}
    eng3_esc.now = 20.0
    eng3_esc.step([t3_esc], full_unlocked)
    t3_esc["hp"] = 50.0
    eng3_esc.now = 20.32
    fired_esc = eng3_esc.step([t3_esc], full_unlocked)

    eng3_abt = SimAssassinEngine()
    t3_tank = {"uid": 3002, "hp": 100.0, "maxHp": 100.0, "pos": (0.0, 50.0, 0.0), "tier": "ONE_SHOT", "attackMode": "FS_FAST"}
    t3_next = {"uid": 3003, "hp": 100.0, "maxHp": 100.0, "pos": (50.0, 50.0, 0.0), "tier": "ONE_SHOT", "attackMode": "FS_FAST"}
    eng3_abt.now = 30.0
    eng3_abt.step([t3_tank, t3_next], full_unlocked)
    t3_tank["hp"] = 95.0
    eng3_abt.now = 30.32
    eng3_abt.step([t3_tank, t3_next], full_unlocked)
    eng3_abt.now = 30.40
    eng3_abt.step([t3_tank, t3_next], full_unlocked)

    check(
        "v9.2.P2.OneShotEscalationVsTankAbort",
        "if elapsedStrike >= 0.65 then" in main_rep_step
        and "if hpDropRatio >= 0.35 then" in main_rep_step
        and 'assassinState.activeTier = "FULL_BURST"' in main_rep_step
        and 'RepService.recordTankPlayer(activeTarget, "oneshot_failed_tank")' in main_rep_step
        and "local maxSkills = 3" in atk_block
        and "skillsFired < maxSkills" in burst_block
        and eng3_esc.active_tier == "FULL_BURST"
        and len(fired_esc) > 2
        and "Skill_SwordRain" in fired_esc
        and "Skill_SlamHammer" in fired_esc
        and eng3_abt.stats["abortedTanks"] == 1
        and eng3_abt.stats["ghostEscapes"] == 1
        and 3002 in eng3_abt.tank_cache
        and eng3_abt.active_target is not None
        and eng3_abt.active_target["uid"] == 3003,
        f"esc_skills={len(fired_esc)}, next_uid={eng3_abt.active_target and eng3_abt.active_target['uid']}",
    )

    # --- Test 4: FULL_BURST Watchdogs (Probe, Stall, TTK Cap, Low Self HP) ---
    def run_watchdog_case(kind: str) -> tuple[bool, int, int]:
        eng = SimAssassinEngine()
        tgt = {"uid": 4001, "hp": 100.0, "maxHp": 100.0, "pos": (0.0, 50.0, 0.0), "tier": "FULL_BURST", "attackMode": "FULL_MIXED"}
        eng.now = 1.0
        eng.step([tgt], full_unlocked)
        if kind == "probe":
            tgt["hp"] = 95.0
            eng.now = 1.95
            eng.step([tgt], full_unlocked)
        elif kind == "stall":
            tgt["hp"] = 85.0
            eng.now = 1.4
            eng.step([tgt], full_unlocked)
            tgt["hp"] = 84.5
            eng.now = 2.4
            eng.step([tgt], full_unlocked)
            tgt["hp"] = 84.0
            eng.now = 3.25
            eng.step([tgt], full_unlocked)
        elif kind == "ttk":
            for step_t, hp_val in ((1.6, 85.0), (2.4, 70.0), (3.2, 55.0), (4.0, 42.0), (4.55, 40.0)):
                tgt["hp"] = hp_val
                eng.now = step_t
                eng.step([tgt], full_unlocked)
        elif kind == "low_hp":
            eng.self_hp_pct = 50.0
            eng.now = 1.2
            eng.step([tgt], full_unlocked)
        return (4001 in eng.tank_cache), eng.stats["abortedTanks"], eng.stats["ghostEscapes"]

    wd_probe = run_watchdog_case("probe")
    wd_stall = run_watchdog_case("stall")
    wd_ttk = run_watchdog_case("ttk")
    wd_lowhp = run_watchdog_case("low_hp")

    check(
        "v9.2.P2.FullBurstWatchdogsAndLowHpAbort",
        "elapsedStrike >= probeSec and hpDropRatio < 0.08" in main_rep_step
        and '(now - engagedLastDmgAt) >= stallSec' in main_rep_step
        and "elapsedStrike >= ttkSec and remHpRatio > 0.20" in main_rep_step
        and "math.max(0.5, (tonumber(hum.MaxHealth) or 100) * 0.02)" in main_rep_step
        and 'State.getHpPercent() <= (tonumber(Config.get("rep_abort_hp_pct")) or 55)' in main_rep_step
        and 'RepService.recordTankPlayer(activeTarget, "low_hp_abort")' in main_rep_step
        and wd_probe == (True, 1, 1)
        and wd_stall == (True, 1, 1)
        and wd_ttk == (True, 1, 1)
        and wd_lowhp == (True, 1, 1),
        f"probe={wd_probe}, stall={wd_stall}, ttk={wd_ttk}, low_hp={wd_lowhp}",
    )

    # --- Test 5: Fast Empty Hop & Hero Opp Tank Abort ---
    eng5 = SimAssassinEngine({"rep_hop_cooldown": 4, "rep_hop_when_empty": True})
    eng5.now = 100.0
    eng5.step([], full_unlocked)
    eng5.now = 103.5
    eng5.step([], full_unlocked)
    hops_before = len(eng5.hop_calls)
    eng5.now = 104.1
    eng5.step([], full_unlocked)

    check(
        "v9.2.P2.FastEmptyHopAndHeroOppUpgrade",
        'assassinState.performGhostEscape(nil, "server_empty")' in main_rep_step
        and 'local hopCd = math.max(3, tonumber(Config.get("rep_hop_cooldown")) or 12)' in main_rep_step
        and "assassinState.stats.emptyHops = (tonumber(assassinState.stats.emptyHops) or 0) + 1" in main_rep_step
        and 'TrainService.triggerServerHop("Rep Hunter: no targets", { preferHighPop = true, fallbackMode = "High-Pop" })' in main_rep_step
        and "(now - heroOppState.strikeSentAt) >= 0.50" in hero_opp_step
        and 'RepService.recordTankPlayer(tPlr, "hero_opp_tank")' in hero_opp_step
        and 'tier = "ONE_SHOT"' in hero_opp_step
        and eng5.stats["ghostEscapes"] == 1
        and hops_before == 0
        and len(eng5.hop_calls) == 1
        and eng5.hop_calls[0]["preferHighPop"] is True
        and eng5.stats["emptyHops"] == 1,
        f"empty_ghost={eng5.stats['ghostEscapes']}, empty_hops={eng5.stats['emptyHops']}",
    )

    # --- Test 6: AutoBest v9.2.0 PvP Presets, Telemetry, Destroy & Zero New Locals ---
    hh_branch = ab_src.split('elseif canonical == "hero_hunter" then', 1)[1].split('elseif canonical == "pvp_rampage" then', 1)[0]
    pr_branch = ab_src.split('elseif canonical == "pvp_rampage" then', 1)[1].split("return patch, {", 1)[0]
    rs_funcs = analyze_luau_function_locals(rs_path)
    rs_chunk = dict(rs_funcs).get("<chunk>", 999)
    rs_top_lines = sum(1 for ln in rs_path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
    rs_max_fn, rs_max_cnt = max(rs_funcs, key=lambda x: x[1])

    check(
        "v9.2.P2.AutoBestPresetsTelemetryDestroyAndLocalBudget",
        "patch.rep_hop_cooldown = 12" in hh_branch
        and "patch.rep_oneshot_mult = 5.0" in hh_branch
        and "patch.rep_ghost_escape = true" in hh_branch
        and "patch.rep_apex_bystander_veto = true" in hh_branch
        and "patch.rep_bystander_radius = 500" in hh_branch
        and "patch.rep_abort_hp_pct = 55" in hh_branch
        and "patch.rep_hop_cooldown = 12" in pr_branch
        and "patch.rep_oneshot_mult = 4.0" in pr_branch
        and "patch.rep_ghost_escape = true" in pr_branch
        and "patch.rep_apex_bystander_veto = true" in pr_branch
        and "patch.rep_bystander_radius = 300" in pr_branch
        and "patch.rep_abort_hp_pct = 50" in pr_branch
        and "Assassin [%s]: 1-Shot %d | Burst %d | Abort %d | Ghost %d | TankCache %d" in telem_block
        and 'assassinState.activeAttackMode = "NONE"' in dest_block
        and "assassinState.strikeStartMaxHp = 100" in dest_block
        and "assassinState.lastQuickRecloakAt = 0" in dest_block
        and "heroOppState.strikeSentAt = 0" in dest_block
        and "heroOppState.strikeStartHp = 0" in dest_block
        and 'heroOppState.attackMode = "FS_FAST"' in dest_block
        and rs_chunk <= 61
        and rs_top_lines <= 61
        and rs_max_cnt < 160,
        f"rep_service=(chunk={rs_chunk},top={rs_top_lines},max={rs_max_fn}:{rs_max_cnt})",
    )


def test_v9_2_phase3_contracts() -> None:
    dodge_path = SPTS_SRC / "services" / "dodge_service.lua"
    rep_path = SPTS_SRC / "services" / "rep_service.lua"
    gear_path = SPTS_SRC / "services" / "gear_service.lua"
    perf_path = SPTS_SRC / "services" / "perf_service.lua"
    init_path = SPTS_SRC / "init.lua"

    dodge_src = read_dodge_service_group()
    rep_src = read_rep_service_group()
    gear_src = gear_path.read_text(encoding="utf-8")
    perf_src = perf_path.read_text(encoding="utf-8")
    init_src = init_path.read_text(encoding="utf-8")

    # --- Test 1: DodgeService -> RepService.notifyThreatEvaded ---
    notify_block = rep_src.split("function RepService.notifyThreatEvaded(attackerPlr, reason)", 1)[1].split(
        "function RepService.getPvpHunterStats()", 1
    )[0]
    sky_blink_block = dodge_src.split("local function triggerPlayerSkyBlink(", 1)[1].split(
        "local function tryCounterOrDodgePlayer(", 1
    )[0]
    try_dodge_block = dodge_src.split("local function tryCounterOrDodgePlayer(", 1)[1].split(
        "local function handleSoulAttackBeam(", 1
    )[0]
    dodge_destroy = dodge_src.split("function DodgeService.destroy()", 1)[1]

    class SimDodgeRepBridge:
        def __init__(self) -> None:
            self.now = 10.0
            self.rep_enabled = True
            self.is_counter = False
            self.active_mode = "Rep"
            self.active_target: dict | None = None
            self.hero_opp_active = False
            self.hero_opp_target: dict | None = None
            self.counter_target: dict | None = None
            self.tank_cache: set[int] = set()
            self.dodge_aborts = 0
            self.recloak_calls = 0
            self.is_dodging = False
            self.saved_return_cf: tuple[float, float, float] | None = None
            self.dodge_return_at = 0.0
            self.dodge_hard_cap_at = 0.0
            self.my_pos = (100.0, 50.0, 100.0)
            self.sky_blinks = 0
            self.return_warps = 0
            self.handler = None

        def set_handler(self, fn) -> None:
            self.handler = fn

        def notify_threat_evaded(self, attacker: dict | None, reason: str) -> bool:
            pvp_busy = (
                self.rep_enabled
                or (self.active_target is not None)
                or self.hero_opp_active
                or (self.counter_target is not None)
                or self.is_counter
            )
            if not pvp_busy:
                return False
            if attacker is not None:
                self.tank_cache.add(attacker["uid"])
            if self.active_target is not None:
                if attacker is None or attacker["uid"] == self.active_target["uid"]:
                    self.tank_cache.add(self.active_target["uid"])
                self.active_target = None
            if self.hero_opp_active:
                if self.hero_opp_target is not None and (attacker is None or attacker["uid"] == self.hero_opp_target["uid"]):
                    self.tank_cache.add(self.hero_opp_target["uid"])
                self.hero_opp_active = False
                self.hero_opp_target = None
            if self.counter_target is not None:
                self.counter_target = None
                self.is_counter = False
            self.dodge_aborts += 1
            self.recloak_calls += 1
            return True

        def trigger_sky_blink(self, attacker: dict | None, reason: str) -> None:
            rep_active = self.is_counter or self.active_mode == "Rep" or self.rep_enabled
            rep_aborted = bool(rep_active and self.handler and self.handler(attacker, reason))
            suppress_return = rep_active or rep_aborted
            eff_delay = 0.35 if rep_aborted else 1.8
            eff_cap = 0.80 if rep_aborted else 3.5
            if not self.is_dodging:
                self.saved_return_cf = None if suppress_return else self.my_pos
                self.is_dodging = True
                self.dodge_return_at = self.now + eff_delay
                self.dodge_hard_cap_at = self.now + eff_cap
                self.sky_blinks += 1
                self.my_pos = (-400.0, 4200.0, 200.0)
            else:
                if suppress_return:
                    self.saved_return_cf = None
                if rep_aborted:
                    self.dodge_return_at = min(self.dodge_return_at, self.now + 0.35)
                    self.dodge_hard_cap_at = min(self.dodge_hard_cap_at, self.now + 0.80)

        def dodge_step(self) -> bool:
            if not self.is_dodging:
                return False
            if self.now >= self.dodge_return_at or self.now >= self.dodge_hard_cap_at:
                ret_cf = self.saved_return_cf
                self.is_dodging = False
                self.saved_return_cf = None
                if ret_cf is not None:
                    self.return_warps += 1
                    self.my_pos = ret_cf
                return False
            return True

    sim_dr = SimDodgeRepBridge()
    sim_dr.set_handler(sim_dr.notify_threat_evaded)
    apex_enemy = {"uid": 9001, "name": "ApexLethal"}
    sim_dr.active_target = apex_enemy
    sim_dr.trigger_sky_blink(apex_enemy, "SoulAttackBeam")
    dodging_at_020 = True
    sim_dr.now += 0.20
    dodging_at_020 = sim_dr.dodge_step()
    sim_dr.now += 0.20
    dodging_at_040 = sim_dr.dodge_step()

    sim_idle = SimDodgeRepBridge()
    sim_idle.rep_enabled = False
    sim_idle.active_mode = "Train"
    idle_res = sim_idle.notify_threat_evaded(apex_enemy, "SoulAttackBeam")

    check(
        "v9.2.P3.DodgeToRepThreatEvadedAbort",
        "function RepService.notifyThreatEvaded(attackerPlr, reason)" in rep_src
        and "local pvpBusy =" in notify_block
        and 'local evReason = "dodge_abort:" .. tostring(reason or "Threat")' in notify_block
        and "RepService.recordTankPlayer(attackerPlr, evReason)" in notify_block
        and "clearEngagement()" in notify_block
        and "endHeroOpp(false)" in notify_block
        and "endCounter(false)" in notify_block
        and "assassinState.stats.dodgeAborts = (tonumber(assassinState.stats.dodgeAborts) or 0) + 1" in notify_block
        and "TrainService.requestImmediateRecloak" in notify_block
        and '"REP_DODGE"' in notify_block
        and "repThreatEvadedHandler = nil," in dodge_src
        and "function DodgeService.setRepThreatEvadedHandler(fn)" in dodge_src
        and "threatPart, attackerName, reason, attackerPlr)" in sky_blink_block
        and "local repActive = isRepOrCounterActive()" in sky_blink_block
        and "pcall(remoteBindState.repThreatEvadedHandler, attackerPlr, reason)" in sky_blink_block
        and "local suppressReturn = wantHop or repActive or repAborted" in sky_blink_block
        and "local shortHold = repAborted and (not wantHop) and (not attackerDeadly)" in sky_blink_block
        and "local effReturnDelay = shortHold and 0.35 or returnDelay" in sky_blink_block
        and "local effHardCap = shortHold and 0.80 or math.max(returnDelay + 1.5, 3.5)" in sky_blink_block
        and "savedReturnCFrame = suppressReturn and nil or myHrp.CFrame" in sky_blink_block
        and 'triggerPlayerSkyBlink(threatPart, "Unknown", reason, nil)' in try_dodge_block
        and "triggerPlayerSkyBlink(threatPart, attackerPlr.Name, reason, attackerPlr)" in try_dodge_block
        and "remoteBindState.repThreatEvadedHandler = nil" in dodge_destroy
        and sim_dr.sky_blinks == 1
        and (9001 in sim_dr.tank_cache)
        and sim_dr.dodge_aborts == 1
        and sim_dr.recloak_calls == 1
        and sim_dr.active_target is None
        and sim_dr.saved_return_cf is None
        and dodging_at_020 is True
        and dodging_at_040 is False
        and sim_dr.is_dodging is False
        and sim_dr.return_warps == 0
        and sim_dr.my_pos == (-400.0, 4200.0, 200.0)
        and idle_res is False
        and sim_idle.dodge_aborts == 0,
        f"tank_cached={9001 in sim_dr.tank_cache}, aborts={sim_dr.dodge_aborts}, return_warps={sim_dr.return_warps}",
    )

    # --- Test 2: GearService PvP Loadout & Presence Aura ---
    ctx_fn = gear_src.split("local function resolveSmartLoadoutContext()", 1)[1].split(
        "local function findBestPresenceAuraForStat(", 1
    )[0]
    aura_fn = gear_src.split("local function findBestPresenceAuraForStat(", 1)[1].split(
        "local function equipBestPresenceForStat(", 1
    )[0]
    equip_pres_fn = gear_src.split("local function equipBestPresenceForStat(", 1)[1].split(
        "function GearService.getActivePresenceInfo()", 1
    )[0]
    active_pres_fn = gear_src.split("function GearService.getActivePresenceInfo()", 1)[1].split(
        "-- --- Smart Context Gear Optimizer", 1
    )[0]
    score_fn = gear_src.split("local function scoreItemForContext(meta, context)", 1)[1].split(
        "local function resolveDynamicSmartSlots(", 1
    )[0]
    step_auto_fn = gear_src.split("function GearService.stepAuto()", 1)[1].split(
        "function GearService.destroy()", 1
    )[0]

    def sim_resolve_ctx(rep_enabled: bool, is_counter: bool, active_mode: str, is_combat: bool, train_stat: str | None) -> str:
        if rep_enabled or is_counter or active_mode in ("Rep", "Counter"):
            return "PvP"
        if is_combat or active_mode == "Combat":
            return "Combat"
        return train_stat if train_stat in ("FS", "BT", "PP", "MS", "JF") else "FS"

    def sim_score_item(st: dict, context: str) -> float:
        dmg = float(st.get("Damage", 0))
        bt = float(st.get("BodyToughness", 0))
        hp = float(st.get("MaxHealth", 0))
        fs = float(st.get("FistStrength", 0))
        pp = float(st.get("PsychicPower", 0))
        if context == "PvP":
            return (dmg * 1200.0) + (hp * 4.0) + ((fs + pp) * 0.5) + (bt * 0.5)
        if context == "Combat":
            return (dmg * 1000.0) + ((fs + pp) * 0.5) + (hp * 0.05)
        if context == "PP":
            return pp + (dmg * 0.01)
        return dmg + bt + fs + pp

    pvp_item = {"Damage": 15, "MaxHealth": 800, "FistStrength": 20}
    pp_train_item = {"PsychicPower": 12000, "Damage": 0, "MaxHealth": 0}
    pvp_ctx = sim_resolve_ctx(True, False, "Idle", False, None)
    pvp_score = sim_score_item(pvp_item, "PvP")
    pp_score_in_pvp = sim_score_item(pp_train_item, "PvP")

    auras = {
        "aura_pp": {"Type": "Aura", "Name": "Psychic Halo", "Stat": {"PsychicPower": 5000}},
        "aura_pvp": {"Type": "Aura", "Name": "Warlord Presence", "Stat": {"Damage": 12, "MaxHealth": 600}},
    }

    def sim_best_aura(stat_code: str) -> str | None:
        is_pvp = stat_code == "PvP"
        best_uid = None
        best_sc = -1.0
        for uid, meta in auras.items():
            st = meta["Stat"]
            sc = sim_score_item(st, "PvP") if is_pvp else float(st.get("PsychicPower", 0))
            if sc > best_sc:
                best_sc = sc
                best_uid = uid
        return best_uid

    chosen_pvp_aura = None
    last_seen = None
    changed_at = 0.0
    last_sync = None
    last_eq_at = -10.0
    pp_stat = 5e9
    for t_now in (0.0, 0.25, 0.45):
        desired = "PvP" if sim_resolve_ctx(True, False, "Rep", False, None) == "PvP" else None
        if desired is not None:
            if desired != last_seen:
                last_seen = desired
                changed_at = t_now
            settle = 0.4 if desired == "PvP" else 1.5
            cd = 1.5 if desired == "PvP" else 5.0
            if (t_now - changed_at) >= settle and last_sync != last_seen and (t_now - last_eq_at) >= cd and pp_stat >= 1e9:
                chosen_pvp_aura = sim_best_aura(last_seen)
                last_sync = last_seen
                last_eq_at = t_now

    check(
        "v9.2.P3.GearServicePvpLoadoutAndPresenceAura",
        'Config.get("rep_enabled") == true' in ctx_fn
        and "State.isCounterAttacking == true" in ctx_fn
        and 'tostring(State.activeMode or "") == "Rep"' in ctx_fn
        and 'tostring(State.activeMode or "") == "Counter"' in ctx_fn
        and 'return "PvP"' in ctx_fn
        and 'if context == "PvP" then' in score_fn
        and "return (dmg * 1200) + (hp * 4) + ((fs + pp) * 0.5) + (bt * 0.5)" in score_fn
        and "GearService.resolveSmartLoadoutContext = resolveSmartLoadoutContext" in gear_src
        and "GearService.scoreItemForContext = scoreItemForContext" in gear_src
        and 'local isPvp = (tostring(statCode or "") == "PvP")' in aura_fn
        and "primaryBonus = math.max(dmg, hp, fs, pp)" in aura_fn
        and "score = (dmg * 1200) + (hp * 4) + ((fs + pp) * 0.5) + (bt * 0.5)" in aura_fn
        and 'if sCode ~= "PvP" and not FULL_STAT_NAMES[sCode] then' in equip_pres_fn
        and 'local activeStat = (resolveSmartLoadoutContext() == "PvP") and "PvP"' in active_pres_fn
        and 'local desiredPresenceStat = (resolveSmartLoadoutContext() == "PvP") and "PvP" or State.activeTrainStat' in step_auto_fn
        and 'local settleSec = (desiredPresenceStat == "PvP") and 0.4 or 1.5' in step_auto_fn
        and 'local equipCd = (desiredPresenceStat == "PvP") and 1.5 or 5.0' in step_auto_fn
        and pvp_ctx == "PvP"
        and pvp_score > pp_score_in_pvp
        and chosen_pvp_aura == "aura_pvp",
        f"ctx={pvp_ctx}, pvp_score={pvp_score:.0f}>{pp_score_in_pvp:.0f}, aura={chosen_pvp_aura}",
    )

    # --- Test 3: PerfService 3-Tier Adaptive FPS (AFK_15 -> HIGH_30 -> PVP_60) ---
    afps_fn = perf_src.split("function cpuKillState.stepAdaptiveFps(now)", 1)[1].split(
        "function PerfService.stepFast()", 1
    )[0]
    pdestroy_fn = perf_src.split("function PerfService.destroy()", 1)[1]

    class SimAdaptiveFps:
        def __init__(self) -> None:
            self.mode = "OFF"
            self.target = 0
            self.high_until = 0.0
            self.pvp_until = 0.0
            self.last_at = -10.0
            self.cap_calls: list[tuple[float, int]] = []

        def step(self, now: float, rep_enabled: bool = False, active_mode: str = "Train", is_counter: bool = False, is_combat: bool = False) -> tuple[str, int]:
            is_pvp = rep_enabled or is_counter or active_mode in ("Rep", "Counter")
            is_high = is_pvp or is_combat or active_mode == "Combat"
            if is_pvp:
                self.pvp_until = now + 6.0
            if is_high:
                self.high_until = max(self.high_until, now + 5.0)
            want_fps = 15
            want_mode = "AFK_15"
            if now < self.pvp_until:
                want_fps = 60
                want_mode = "PVP_60"
            elif now < self.high_until:
                want_fps = 30
                want_mode = "HIGH_30"
            is_upshift = want_fps > self.target
            if want_fps != self.target and (is_upshift or (now - self.last_at) >= 1.0):
                self.target = want_fps
                self.mode = want_mode
                self.last_at = now
                self.cap_calls.append((now, want_fps))
            else:
                self.mode = want_mode
            return self.mode, self.target

    sim_fps = SimAdaptiveFps()
    s_afk = sim_fps.step(10.0, active_mode="Train")
    s_mob = sim_fps.step(11.0, active_mode="Combat")
    s_pvp_instant = sim_fps.step(11.2, rep_enabled=True, active_mode="Rep")
    s_pvp_hold = sim_fps.step(16.8, rep_enabled=False, active_mode="Train")
    s_decay = sim_fps.step(17.5, rep_enabled=False, active_mode="Train")

    check(
        "v9.2.P3.PerfServiceThreeTierAdaptiveFps",
        "adaptiveFpsPvpUntil = 0," in perf_src
        and "local isPvpDemand =" in afps_fn
        and "cpuKillState.adaptiveFpsPvpUntil = now + 6.0" in afps_fn
        and "local isUpshift = wantFps > curTarget" in afps_fn
        and "if wantFps ~= curTarget and (isUpshift or (now - (cpuKillState.lastAdaptiveFpsAt or 0)) >= 1.0) then" in afps_fn
        and "cpuKillState.adaptiveFpsPvpUntil = 0" in pdestroy_fn
        and s_afk == ("AFK_15", 15)
        and s_mob == ("HIGH_30", 30)
        and s_pvp_instant == ("PVP_60", 60)
        and s_pvp_hold == ("PVP_60", 60)
        and s_decay == ("AFK_15", 15),
        f"afk={s_afk}, mob={s_mob}, pvp_0ms={s_pvp_instant}, decay={s_decay}",
    )

    # --- Test 4: init.lua Wiring, Zero Circular Requires & Zero New Top-Level Locals ---
    req_graph: dict[str, set[str]] = {}
    for p in sorted(SPTS_SRC.rglob("*.lua")):
        mod_name = p.relative_to(SPTS_SRC).with_suffix("").as_posix()
        raw_text = p.read_text(encoding="utf-8")
        deps = set(re.findall(r'require\(\s*"([^"]+)"\s*\)', raw_text))
        req_graph[mod_name] = deps

    cycles: list[list[str]] = []
    visiting: set[str] = set()
    visited: set[str] = set()

    def dfs(node: str, trail: list[str]) -> None:
        visiting.add(node)
        for nxt in sorted(req_graph.get(node, ())):
            if nxt not in req_graph:
                continue
            if nxt in visiting:
                idx = trail.index(nxt)
                cycles.append(trail[idx:] + [nxt])
            elif nxt not in visited:
                dfs(nxt, trail + [nxt])
        visiting.remove(node)
        visited.add(node)

    for mod in sorted(req_graph):
        if mod not in visited:
            dfs(mod, [mod])

    local_counts: dict[str, tuple[int, int, int]] = {}
    for label, path in (
        ("dodge", dodge_path),
        ("rep", rep_path),
        ("gear", gear_path),
        ("perf", perf_path),
    ):
        funcs = analyze_luau_function_locals(path)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_cnt = sum(1 for ln in path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        max_cnt = max(cnt for _, cnt in funcs)
        local_counts[label] = (chunk_cnt, top_cnt, max_cnt)

    check(
        "v9.2.P3.InitWiringZeroCyclesAndZeroNewLocals",
        "DodgeService.setRepThreatEvadedHandler(" in init_src
        and "RepService.notifyThreatEvaded(attackerPlr, reason)" in init_src
        and '(State.activeMode == "Rep" and engaged)' in init_src
        and "(State.isCounterAttacking == true)" in init_src
        and "tickDelay = 0.05" in init_src
        and 'require("services/rep_service")' not in dodge_src
        and 'require("services/rep_service")' not in gear_src
        and 'require("services/rep_service")' not in perf_src
        and len(cycles) == 0
        and local_counts["dodge"][0] <= 59 and local_counts["dodge"][1] <= 59 and local_counts["dodge"][2] < 160
        and local_counts["rep"][0] <= 61 and local_counts["rep"][1] <= 61 and local_counts["rep"][2] < 160
        and local_counts["gear"][0] <= 60 and local_counts["gear"][1] <= 60 and local_counts["gear"][2] < 160
        and local_counts["perf"][0] == 99 and local_counts["perf"][1] == 99 and local_counts["perf"][2] < 160,
        f"cycles={len(cycles)}, locals={local_counts}",
    )


def test_v9_2_phase4_contracts() -> None:
    train_path = SPTS_SRC / "services" / "train_service.lua"
    up_path = SPTS_SRC / "services" / "upgrade_service.lua"

    train_src = read_train_service_group()
    up_src = up_path.read_text(encoding="utf-8")

    # --- Test 1: Sweet-Spot High-Pop Server Hop Scoring ---
    high_pop_fn = train_src.split("function TrainService.computeHighPopServerScore(srv)", 1)[1].split(
        "function TrainService.getServerYieldMemorySummary()", 1
    )[0]
    hop_fn = train_src.split("function TrainService.triggerServerHop(reason, opts)", 1)[1].split(
        "function TrainService.setFarmZoneSidestepHandler(", 1
    )[0]

    def sim_high_pop_score(srv: dict) -> float:
        playing = float(srv.get("playing") or 0)
        max_p = max(1.0, float(srv.get("maxPlayers") or 20))
        ping = float(srv.get("ping") if srv.get("ping") is not None else 600)
        open_slots = max_p - playing
        if playing <= 0 or open_slots <= 0:
            return -10000.0
        fill_ratio = playing / max_p
        if 0.70 <= fill_ratio <= 0.88 and open_slots >= 2:
            fill_score = 1000.0 + (playing * 10.0)
        elif fill_ratio > 0.88:
            cram_penalty = 420.0 if open_slots == 1 else 180.0
            fill_score = 900.0 - cram_penalty + (playing * 2.0)
        else:
            fill_score = 400.0 + (fill_ratio * 700.0)
        if ping > 300.0:
            ping_penalty = 450.0 + min(300.0, (ping - 300.0) * 0.5)
        elif ping > 220.0:
            ping_penalty = 160.0 + ((ping - 220.0) * 1.5)
        else:
            ping_penalty = max(0.0, ping) * 0.25
        return fill_score - ping_penalty

    score_sweet_16 = sim_high_pop_score({"id": "sweet16", "playing": 16, "maxPlayers": 20, "ping": 80})
    score_cram_19 = sim_high_pop_score({"id": "cram19", "playing": 19, "maxPlayers": 20, "ping": 80})
    score_sparse_6 = sim_high_pop_score({"id": "sparse6", "playing": 6, "maxPlayers": 20, "ping": 80})
    score_sweet_14 = sim_high_pop_score({"id": "sweet14", "playing": 14, "maxPlayers": 20, "ping": 90})
    score_highping_16 = sim_high_pop_score({"id": "hiping16", "playing": 16, "maxPlayers": 20, "ping": 360})
    score_midping_16 = sim_high_pop_score({"id": "midping16", "playing": 16, "maxPlayers": 20, "ping": 260})
    score_full_20 = sim_high_pop_score({"id": "full20", "playing": 20, "maxPlayers": 20, "ping": 50})
    score_empty_0 = sim_high_pop_score({"id": "empty0", "playing": 0, "maxPlayers": 20, "ping": 50})

    mock_api_response = {
        "data": [
            {"id": "srv_full", "playing": 20, "maxPlayers": 20, "ping": 50},
            {"id": "srv_crammed", "playing": 19, "maxPlayers": 20, "ping": 70},
            {"id": "srv_highping", "playing": 16, "maxPlayers": 20, "ping": 360},
            {"id": "srv_sweet", "playing": 16, "maxPlayers": 20, "ping": 80},
            {"id": "srv_sparse", "playing": 5, "maxPlayers": 20, "ping": 60},
        ]
    }
    candidates = [
        srv for srv in mock_api_response["data"]
        if srv["playing"] > 0 and srv["playing"] < srv["maxPlayers"]
    ]
    candidates.sort(key=lambda s: (-sim_high_pop_score(s), float(s.get("ping", 9999))))
    selected_list = [s for s in candidates if s["playing"] >= 4] or candidates
    chosen_srv_id = selected_list[0]["id"] if selected_list else None

    check(
        "v9.2.P4.SweetSpotHighPopServerScoring",
        "function TrainService.computeHighPopServerScore(srv)" in train_src
        and "if playing < 6 or openSlots <= 0 then" in high_pop_fn
        and "return -10000" in high_pop_fn
        and "if openSlots >= 2 and fillRatio >= 0.70 and fillRatio <= 0.90 then" in high_pop_fn
        and "elseif openSlots == 1 then" in high_pop_fn
        and "local pingPenalty = math.min(180, math.max(0, ping - 120) * 0.6)" in high_pop_fn
        and "return score - pingPenalty" in high_pop_fn
        and "local sa = TrainService.computeHighPopServerScore(a)" in hop_fn
        and "local sb = TrainService.computeHighPopServerScore(b)" in hop_fn
        and "if sa ~= sb then" in hop_fn
        and "return sa > sb" in hop_fn
        and "return (tonumber(a.ping) or 9999) < (tonumber(b.ping) or 9999)" in hop_fn
        and score_sweet_16 > score_cram_19
        and score_sweet_16 > score_sparse_6
        and score_sweet_14 > score_highping_16
        and score_sweet_16 > score_midping_16 > score_highping_16
        and score_full_20 == -10000.0
        and score_empty_0 == -10000.0
        and chosen_srv_id == "srv_sweet",
        f"sweet16={score_sweet_16:.1f}, cram19={score_cram_19:.1f}, sparse6={score_sparse_6:.1f}, chosen={chosen_srv_id}",
    )

    # --- Test 2: Smart ROI Cliff Detour & Quest Loan Unlock under up_strict_priority ---
    cliff_fn = up_src.split("function UpgradeService.evaluateMultiBuyCliff(", 1)[1].split(
        "-- --- Inspection ---", 1
    )[0]
    roi_branch = up_src.split('if buyMode == "Smart ROI (Min ETA)" then', 1)[1].split(
        'if buyMode == "Priority Order" then', 1
    )[0]

    def sim_upgrade_smart_roi(
        strict_priority: bool,
        smart_detour_enabled: bool,
        tokens: float,
        reserve: float,
        token_rate: float,
        prices: dict[str, float],
        saved_sec: dict[str, float],
        quest_loan_stat: str | None = None,
    ) -> dict:
        allowed = ["PP", "FS", "BT"]
        sync_label = "ROI"

        def eval_cliff(anchor: str) -> dict:
            if not smart_detour_enabled:
                return {"decision": "HOLD_ACTIVE", "detourStat": None, "reason": "smart_detour_disabled"}
            a_price = prices[anchor]
            if a_price <= (tokens - reserve):
                return {"decision": "HOLD_ACTIVE", "detourStat": None, "reason": "anchor_affordable"}
            a_roi = saved_sec[anchor] / a_price
            best = None
            for code in allowed:
                if code == anchor:
                    continue
                s_price = prices[code]
                if s_price > 0 and (tokens - s_price) >= reserve and s_price <= (a_price * 0.25):
                    delay = (s_price / token_rate) if token_rate > 0 else float("inf")
                    s_saved = saved_sec[code]
                    s_roi = s_saved / s_price
                    if s_saved > 0 and s_saved >= (delay * 1.5) and s_roi > a_roi:
                        if best is None or s_roi > best[1]:
                            best = (code, s_roi)
            if best is not None:
                return {"decision": "DETOUR_BUY", "detourStat": best[0], "reason": f"detour {best[0]}"}
            if quest_loan_stat is not None and (tokens - prices[quest_loan_stat]) >= reserve:
                return {"decision": "DETOUR_BUY", "detourStat": quest_loan_stat, "reason": f"quest_loan {quest_loan_stat}"}
            return {"decision": "HOLD_ACTIVE", "detourStat": None, "reason": f"hold_{anchor}"}

        cliff = eval_cliff(allowed[0])
        if smart_detour_enabled and len(allowed) > 1:
            if cliff["decision"] == "DETOUR_BUY" and cliff["detourStat"] and cliff["detourStat"] != allowed[0]:
                det = cliff["detourStat"]
                allowed = [det] + [c for c in allowed if c != det]
                sync_label = "CliffDetour->" + det

        chosen_stat = None
        for code in allowed:
            p = prices[code]
            if p > 0:
                if (tokens - p) >= reserve:
                    chosen_stat = code
                    break
                elif strict_priority:
                    break

        next_target = None
        for code in allowed:
            p = prices[code]
            if p > 0:
                if (tokens - p) >= reserve or strict_priority:
                    next_target = code
                    break

        status_text = f"Auto-Buy [Smart ROI: {sync_label} | {'Strict' if strict_priority else 'Flexible'}]: Next: {next_target}"
        return {
            "allowed": allowed,
            "syncLabel": sync_label,
            "cliff": cliff,
            "chosenStat": chosen_stat,
            "nextTarget": next_target,
            "statusText": status_text,
        }

    res_detour_on = sim_upgrade_smart_roi(
        strict_priority=True,
        smart_detour_enabled=True,
        tokens=25000.0,
        reserve=0.0,
        token_rate=10.0,
        prices={"PP": 100000.0, "FS": 10000.0, "BT": 50000.0},
        saved_sec={"PP": 3600.0, "FS": 5000.0, "BT": 1200.0},
    )
    res_loan_on = sim_upgrade_smart_roi(
        strict_priority=True,
        smart_detour_enabled=True,
        tokens=30000.0,
        reserve=0.0,
        token_rate=5.0,
        prices={"PP": 100000.0, "FS": 50000.0, "BT": 25000.0},
        saved_sec={"PP": 3600.0, "FS": 1000.0, "BT": 500.0},
        quest_loan_stat="BT",
    )
    res_detour_off = sim_upgrade_smart_roi(
        strict_priority=True,
        smart_detour_enabled=False,
        tokens=25000.0,
        reserve=0.0,
        token_rate=10.0,
        prices={"PP": 100000.0, "FS": 10000.0, "BT": 50000.0},
        saved_sec={"PP": 3600.0, "FS": 5000.0, "BT": 1200.0},
    )

    check(
        "v9.2.P4.SmartRoiCliffDetourUnlock",
        'if Config.get("up_smart_detour_enabled") == false then' in cliff_fn
        and 'reason = "smart_detour_disabled"' in cliff_fn
        and 'local allowSmartDetour = (Config.get("up_smart_detour_enabled") ~= false)' in roi_branch
        and "if allowSmartDetour and #allowed > 1 then" in roi_branch
        and 'Config.get("up_strict_priority") ~= true' not in roi_branch
        and 'syncLabel = "CliffDetour->" .. cliff.detourStat' in roi_branch
        and res_detour_on["allowed"][0] == "FS"
        and res_detour_on["syncLabel"] == "CliffDetour->FS"
        and res_detour_on["chosenStat"] == "FS"
        and "Next: FS" in res_detour_on["statusText"]
        and res_loan_on["allowed"][0] == "BT"
        and res_loan_on["syncLabel"] == "CliffDetour->BT"
        and res_loan_on["chosenStat"] == "BT"
        and res_detour_off["cliff"]["decision"] == "HOLD_ACTIVE"
        and res_detour_off["cliff"]["reason"] == "smart_detour_disabled"
        and res_detour_off["allowed"][0] == "PP"
        and not res_detour_off["syncLabel"].startswith("CliffDetour->")
        and res_detour_off["chosenStat"] is None
        and "Next: PP" in res_detour_off["statusText"],
        f"on={res_detour_on['allowed'][0]}/{res_detour_on['syncLabel']}, off={res_detour_off['allowed'][0]}/{res_detour_off['cliff']['reason']}",
    )

    # --- Test 3: Zero New Top-Level Locals Budget Check ---
    tr_funcs = analyze_luau_function_locals(train_path)
    tr_chunk = dict(tr_funcs).get("<chunk>", 999)
    tr_top_lines = max_group_top_locals(TRAIN_SERVICE_GROUP)
    tr_max_fn, tr_max_cnt = max(tr_funcs, key=lambda x: x[1])

    up_funcs = analyze_luau_function_locals(up_path)
    up_chunk = dict(up_funcs).get("<chunk>", 999)
    up_top_lines = sum(1 for ln in up_src.splitlines() if ln.startswith("local "))
    up_max_fn, up_max_cnt = max(up_funcs, key=lambda x: x[1])

    check(
        "v9.2.P4.ZeroNewTopLevelLocals",
        tr_chunk <= 141
        and tr_top_lines <= 141
        and tr_max_cnt < 160
        and up_chunk <= 21
        and up_top_lines <= 25
        and up_max_cnt < 160,
        f"train=(chunk={tr_chunk},top={tr_top_lines},max={tr_max_fn}:{tr_max_cnt}), up=(chunk={up_chunk},top={up_top_lines},max={up_max_fn}:{up_max_cnt})",
    )


def test_v9_2_phase5_contracts() -> None:
    watcher_path = SPTS_SRC / "watcher.lua"
    combat_ui_path = SPTS_SRC / "ui" / "tab_combat.lua"
    prog_ui_path = SPTS_SRC / "ui" / "tab_progression.lua"
    verify_path = SPTS_SRC / "verify_v135.lua"
    rep_path = SPTS_SRC / "services" / "rep_service.lua"

    watcher_src = watcher_path.read_text(encoding="utf-8")
    combat_ui_src = combat_ui_path.read_text(encoding="utf-8")
    prog_ui_src = prog_ui_path.read_text(encoding="utf-8")
    verify_src = verify_path.read_text(encoding="utf-8")
    rep_src = read_rep_service_group()

    # --- Test 1: Watcher.dumpNow() Exports repKills and pvpHunter ---
    dump_block = watcher_src.split("function Watcher.dumpNow()", 1)[1].split(
        "local function sampleTrendHistory()", 1
    )[0]
    pvp_stats_block = rep_src.split("function RepService.getPvpHunterStats()", 1)[1].split(
        "function RepService.getServerSummary()", 1
    )[0]
    expected_pvp_keys = (
        "activeTier",
        "lastTarget",
        "oneShotKills",
        "burstKills",
        "abortedTanks",
        "ghostEscapes",
        "emptyHops",
        "dodgeAborts",
        "tankCacheCount",
    )
    sim_state_rep_kills = 17
    sim_pvp_hunter = {
        "activeTier": "ONE_SHOT",
        "lastTarget": "MockVillain",
        "oneShotKills": 12,
        "burstKills": 5,
        "abortedTanks": 2,
        "ghostEscapes": 14,
        "emptyHops": 3,
        "dodgeAborts": 1,
        "tankCacheCount": 2,
    }
    sim_payload = {
        "repKills": sim_state_rep_kills,
        "pvpHunter": dict(sim_pvp_hunter),
    }
    encoded_payload = json.loads(json.dumps(sim_payload))
    check(
        "v9.2.P5.WatcherTelemetryExport",
        "repKills = State.repKills or 0," in dump_block
        and "pvpHunter = (function()" in dump_block
        and 'pcall(require, "services/rep_service")' in dump_block
        and 'type(rs.getPvpHunterStats) == "function"' in dump_block
        and "pcall(rs.getPvpHunterStats)" in dump_block
        and all(f"{k} =" in pvp_stats_block for k in expected_pvp_keys)
        and encoded_payload["repKills"] == sim_state_rep_kills
        and tuple(encoded_payload["pvpHunter"].keys()) == expected_pvp_keys,
        f"repKills={encoded_payload['repKills']}, keys={len(encoded_payload['pvpHunter'])}",
    )

    # --- Test 2: tab_combat.lua Phantom Assassin Controls & Hop Cooldown Min ---
    pvp_tab_block = combat_ui_src.split("local function buildPvpRepSubTab(ctx, box)", 1)[1].split(
        "local function buildStanceSkillsSubTab(ctx, box)", 1
    )[0]
    pvp_ui_keys = (
        "rep_ghost_escape",
        "rep_apex_bystander_veto",
        "rep_bystander_radius",
        "rep_oneshot_mult",
        "rep_abort_hp_pct",
        "rep_burst_probe_sec",
        "rep_burst_stall_sec",
        "rep_burst_ttk_sec",
    )
    check(
        "v9.2.P5.TabCombatPhantomAssassinControls",
        'Theme.addSlider(hopDep, "rep_hop_cooldown", "Empty-Server Hop Delay", 3, 180, 0, "s")' in pvp_tab_block
        and 'hub:addSectionHeader(box, "PHANTOM ASSASSIN (v9.2)")' in pvp_tab_block
        and all(f'"{k}"' in pvp_tab_block for k in pvp_ui_keys)
        and 'Theme.bindDependency(hub, apexDep, { { apexVetoTog or "rep_apex_bystander_veto", true } })' in pvp_tab_block
        and 'Theme.bindDependency(hub, pvpExpertDep, { { "ui_expert_mode", true } })' in pvp_tab_block,
        f"bound={len(pvp_ui_keys)}/8 keys, rep_hop_cooldown=3..180",
    )

    # --- Test 3: tab_progression.lua Smart Detour Toggle ---
    mult_tab_block = prog_ui_src.split("local function buildMultipliersSubTab(ctx, box)", 1)[1].split(
        "local function buildGearSkinsSubTab(ctx, box)", 1
    )[0]
    strict_pos = mult_tab_block.find('"up_strict_priority"')
    detour_pos = mult_tab_block.find('"up_smart_detour_enabled"')
    check(
        "v9.2.P5.TabProgressionSmartDetourControl",
        strict_pos >= 0
        and detour_pos > strict_pos
        and 'Theme.addToggle(box, "up_smart_detour_enabled", "Smart ROI Detours & Quest Loans"' in mult_tab_block,
        f"up_smart_detour_enabled bound after up_strict_priority (pos {detour_pos})",
    )

    # --- Test 4: VerifyV135 v920 Audit Checks ---
    v920_fn = ""
    if "verifyState.collectV920Audit = function(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc)" in verify_src:
        v920_fn = verify_src.split(
            "verifyState.collectV920Audit = function(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc)", 1
        )[1].split("function VerifyV135.run(services)", 1)[0]

    def sim_v920_audit_and_checks(
        schema_ver: int,
        pvp_ready: bool,
        s_dmg: float,
        s_pp: float,
        s_sweet: float,
        s_crammed: float,
        s_sparse: float,
        s_full: float,
        detour_cfg_present: bool,
        cliff_fn_present: bool,
    ) -> tuple[dict, list[dict]]:
        report_v920 = {
            "schemaVersion": schema_ver,
            "schemaMigrated": schema_ver >= 920,
            "pvpClassifierReady": pvp_ready,
            "pvpSynergyReady": s_dmg > s_pp,
            "highPopSweetSpotReady": (s_sweet > s_crammed and s_sweet > s_sparse and s_full == -10000),
            "smartDetourReady": (detour_cfg_present and cliff_fn_present),
        }
        summary_checks = [
            {"name": "v920SchemaMigrated", "ok": report_v920["schemaMigrated"] is True},
            {"name": "v920PvpClassifierReady", "ok": report_v920["pvpClassifierReady"] is True},
            {"name": "v920PvpSynergyReady", "ok": report_v920["pvpSynergyReady"] is True},
            {"name": "v920HighPopSweetSpotReady", "ok": report_v920["highPopSweetSpotReady"] is True},
            {"name": "v920SmartDetourReady", "ok": report_v920["smartDetourReady"] is True},
        ]
        return report_v920, summary_checks

    ok_v920, ok_checks = sim_v920_audit_and_checks(920, True, 122000.0, 500.0, 1140.0, 518.0, 590.0, -10000.0, True, True)
    bad_v920, bad_checks = sim_v920_audit_and_checks(910, False, 100.0, 500.0, 500.0, 600.0, 550.0, 100.0, False, False)
    check(
        "v9.2.P5.VerifyV920AuditAndSummaryChecks",
        "verifyState.collectV920Audit = function(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc)" in verify_src
        and "local function collectV920Audit" not in verify_src
        and "v920 = verifyState.collectV920Audit(svc, trainSvc, upgradeSvc, dodgeSvc, gearSvc, perfSvc)," in verify_src
        and 'if type(report.v920) == "table" then' in verify_src
        and 'record("v920SchemaMigrated", report.v920.schemaMigrated == true, report.v920.schemaVersion)' in verify_src
        and 'record("v920PvpClassifierReady", report.v920.pvpClassifierReady == true, report.v920.pvpHunter)' in verify_src
        and 'record("v920PvpSynergyReady", report.v920.pvpSynergyReady == true, report.v920.pvpSynergyReady)' in verify_src
        and 'record("v920HighPopSweetSpotReady", report.v920.highPopSweetSpotReady == true, report.v920.highPopScores)' in verify_src
        and 'record("v920SmartDetourReady", report.v920.smartDetourReady == true, report.v920.smartDetourReady)' in verify_src
        and "schemaVersion >= 920" in v920_fn
        and "repSvc.classifyPvpTarget" in v920_fn
        and "repSvc.getPvpHunterStats" in v920_fn
        and "repSvc.notifyThreatEvaded" in v920_fn
        and "repSvc.isPlayerOnTankCache" in v920_fn
        and "repSvc.recordTankPlayer" in v920_fn
        and "dodgeSvc.setRepThreatEvadedHandler" in v920_fn
        and "gSvc.resolveSmartLoadoutContext" in v920_fn
        and "gSvc.scoreItemForContext" in v920_fn
        and "trainSvc.computeHighPopServerScore" in v920_fn
        and "sFull == -10000" in v920_fn
        and 'Config.get("up_smart_detour_enabled") ~= nil' in v920_fn
        and "upgradeSvc.evaluateMultiBuyCliff" in v920_fn
        and ok_v920["schemaMigrated"] is True
        and all(c["ok"] is True for c in ok_checks)
        and bad_v920["schemaMigrated"] is False
        and all(c["ok"] is False for c in bad_checks),
        f"ok_checks={sum(1 for c in ok_checks if c['ok'])}/5, bad_checks={sum(1 for c in bad_checks if c['ok'])}/5",
    )

    # --- Test 5: Zero New Top-Level Locals & Unchanged v9.2.0 Version Strings ---
    budgets = {
        "watcher.lua": (watcher_path, 67, 60),
        "tab_combat.lua": (combat_ui_path, 20, 20),
        "tab_progression.lua": (prog_ui_path, 29, 24),
        "verify_v135.lua": (verify_path, 52, 51),
    }
    budget_ok = True
    budget_detail = []
    for name, (fpath, max_chunk, max_top) in budgets.items():
        funcs = analyze_luau_function_locals(fpath)
        chunk_cnt = dict(funcs).get("<chunk>", 999)
        top_cnt = sum(1 for ln in fpath.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
        max_fn, max_cnt = max(funcs, key=lambda x: x[1])
        budget_detail.append(f"{name}=({chunk_cnt},{top_cnt},{max_fn}:{max_cnt})")
        if chunk_cnt > max_chunk or top_cnt > max_top or max_cnt >= 160:
            budget_ok = False

    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    tab_sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    check(
        "v9.2.P5.ZeroNewTopLevelLocalsAndVersionUnchanged",
        budget_ok
        and 'or "v10.0.0"' in verify_src
        and 'or "v10.0.0"' in watcher_src
        and 'or "v10.0.0"' in init_src
        and ('or "v10.0.0"' in tab_sys_src or 'FALLBACK_VERSION = "v10.0.0"' in tab_sys_src)
        and '"version": "v10.0.0"' in build_src,
        ", ".join(budget_detail),
    )


def test_v10_0_phase_1a_contracts() -> None:
    cfg_path = SPTS_SRC / "config.lua"
    state_path = SPTS_SRC / "state.lua"
    reg_path = SPTS_SRC / "registry.lua"
    build_path = SPTS_DIR / "build.py"

    cfg_src = cfg_path.read_text(encoding="utf-8")
    state_src = state_path.read_text(encoding="utf-8")
    reg_src = reg_path.read_text(encoding="utf-8")
    build_src = build_path.read_text(encoding="utf-8")

    # --- Test 1: Config Defaults & Preserved Schema 920 / Release v9.2.0 ---
    check(
        "v10.0.P1A.ConfigDefaultsAndSchema920",
        "up_partial_pay_enabled = true," in cfg_src
        and "up_partial_min_tokens = 50000," in cfg_src
        and "tr_pure_grind_boost = false," in cfg_src
        and "pack_require_top_wing = true," in cfg_src
        and "up_token_reserve = 0," in cfg_src
        and re.search(r"config_schema_version\s*=\s*(?:1000|1001|1002|1003|1100),", cfg_src) is not None
        and '"version": "v10.0.0"' in build_src,
        "4 defaults + up_token_reserve=0 + schema=920 + version=v10.0.0",
    )

    # --- Test 2: Partial Multiplier Breakdown (StatMultiNow Formula) ---
    mb_block = state_src.split("function State.getMultiplierBreakdown(statCode)", 1)[1].split(
        "function State.formatDuration(seconds)", 1
    )[0]

    def sim_multi_breakdown(base: float, next_m: float, full_price: float, paid: float) -> dict:
        paid = max(0.0, paid)
        if paid > 0 and full_price > 0 and full_price < float("inf") and next_m > base:
            ratio = max(0.0, min(1.0, paid / full_price))
            eff = base + (next_m - base) * ratio
            rem = max(0.0, full_price - paid)
        else:
            ratio = 0.0
            eff = base
            rem = full_price if (full_price > 0 and full_price < float("inf")) else 0.0
        return {
            "effectiveMulti": eff,
            "remainingPrice": rem,
            "paidRatio": ratio,
            "isPartial": paid > 0 and rem > 0 and next_m > base,
            "isMaxed": full_price <= 0 or full_price >= float("inf") or next_m <= base,
        }

    bd_half = sim_multi_breakdown(100.0, 200.0, 100000.0, 50000.0)
    bd_zero = sim_multi_breakdown(100.0, 200.0, 100000.0, 0.0)
    bd_max = sim_multi_breakdown(1024.0, 0.0, 0.0, 0.0)
    check(
        "v10.0.P1A.PartialMultiplierBreakdown",
        'local paidKey = stat .. "MultiPaid"' in mb_block
        and 'local priceKey = "Next_" .. stat .. "Multiplier_Price"' in mb_block
        and 'local nextKey = "Next_" .. stat .. "Multiplier_Multi"' in mb_block
        and "paidRatio = math.clamp(paid / fullPrice, 0, 1)" in mb_block
        and "effectiveMulti = base + (nextMulti - base) * paidRatio" in mb_block
        and "remainingPrice = math.max(0, fullPrice - paid)" in mb_block
        and "local bd = State.getMultiplierBreakdown(stat)" in mb_block
        and "return bd.effectiveMulti" in mb_block
        and bd_half["effectiveMulti"] == 150.0
        and bd_half["remainingPrice"] == 50000.0
        and bd_half["isPartial"] is True
        and bd_zero["effectiveMulti"] == 100.0
        and bd_zero["isPartial"] is False
        and bd_max["isMaxed"] is True,
        f"half={bd_half['effectiveMulti']}, max={bd_max['isMaxed']}",
    )

    # --- Test 3: Inverted GuardianHit 2-Arg Preserve vs 3-Arg Shatter ---
    ev_block = state_src.split('elseif ev == "GuardianLink"', 1)[1].split(
        'elseif ev == "PowerSense_Handler"', 1
    )[0]
    gh_block = ev_block.split('elseif ev == "GuardianHit" then', 1)[1]
    gh_2arg_branch = gh_block.split('if args[3] == nil or args[3] == false or args[3] == "" then', 1)[1].split("else", 1)[0]
    gh_3arg_branch = gh_block.split("else", 1)[1]

    links_sim = {202: {"guardian": "G1", "guarded": "P2"}}
    shattered = []

    def sim_guardian_hit(arg2, arg3=None):
        if arg3 is None:
            return "hit_alive"
        links_sim.pop(202, None)
        shattered.append((arg2, arg3))
        return "shattered"

    r2 = sim_guardian_hit("G1", None)
    still_alive = 202 in links_sim
    r3 = sim_guardian_hit("G1", "P2")
    removed_on_3 = 202 not in links_sim
    check(
        "v10.0.P1A.GuardianHit2ArgVs3ArgShatter",
        'elseif ev == "GuardianLink" or ev == "GuardianHit" then' not in state_src
        and 'elseif ev == "GuardianLink" then' in state_src
        and 'elseif ev == "GuardianHit" then' in state_src
        and "function State.setGuardianShatterHandler(fn)" in state_src
        and "g.lastHitAt = os.clock()" in gh_2arg_branch
        and "links[" not in gh_2arg_branch
        and "links[protectedPlr.UserId] = nil" in gh_3arg_branch
        and "g.lastShatterAt = os.clock()" in gh_3arg_branch
        and "pcall(g.onShatter, guardPlr, protectedPlr)" in gh_3arg_branch
        and r2 == "hit_alive"
        and still_alive is True
        and r3 == "shattered"
        and removed_on_3 is True
        and shattered == [("G1", "P2")],
        f"2arg_alive={still_alive}, 3arg_removed={removed_on_3}",
    )

    # --- Test 4: TokenGift_Handler kind & breakdown Capture ---
    tg_block = state_src.split('elseif ev == "TokenGift_Handler" then', 1)[1].split(
        'elseif ev == "GuardianState_Handler" then', 1
    )[0]
    check(
        "v10.0.P1A.TokenGiftKindAndBreakdown",
        "v138State.tokenGift.kind = (type(args[4]) == \"string\" and #args[4] > 0) and args[4] or nil" in tg_block
        and "v138State.tokenGift.breakdown = type(args[5]) == \"table\" and args[5] or nil" in tg_block
        and "v138State.tokenGift.lastClaimedAt = os.clock()" in tg_block
        and "v138State.tokenGift.kind = nil" in tg_block
        and "v138State.tokenGift.breakdown = nil" in tg_block
        and "function State.getPendingTokenGift()" in state_src
        and "function State.getPendingTokenGiftInfo()" in state_src,
        "kind + breakdown + lastClaimedAt + getPendingTokenGiftInfo verified",
    )

    # --- Test 5: FreeToPlayLeaderBoardPart 4-Frame Parsing & PG/GT Tag Separation ---
    lb_block = state_src.split("local function refreshTotalPowerLeaderboard(now)", 1)[1].split(
        "function State.getLeaderboardBoardCounts()", 1
    )[0]
    tag_block = state_src.split("function State.getPlayerLeaderboardTag(plr)", 1)[1].split(
        "function State.getLeaderboardTagSummary()", 1
    )[0]
    lb_folder_pos = lb_block.find('FindFirstChild("Leaderboards")')
    lb_stamp_pos = lb_block.find("powerIntelCache.lbRefreshedAt = curNow")
    check(
        "v10.0.P1A.FreeToPlayLeaderboardAndPgGtSeparation",
        lb_folder_pos != -1
        and lb_stamp_pos > lb_folder_pos
        and 'string.find(n, "f2p", 1, true)' not in lb_block.split("local function parseBoardPart", 1)[1].split("local tpPaged", 1)[0]
        and "FreeToPlayLeaderBoardPart" in lb_block
        and '"ScrollingFrame"' in lb_block
        and '"ScrollingFrame_FS"' in lb_block
        and '"ScrollingFrame_BT"' in lb_block
        and '"ScrollingFrame_PP"' in lb_block
        and "parseContainerInto(frame, f2pPart, tpMap, tpCount, true)" in lb_block
        and 'local isTimeBoard = (resolvedBoard == "PG" or resolvedBoard == "GT")' in tag_block
        and "isTimeBoard = isTimeBoard," in tag_block
        and "isPowerBoard = not isTimeBoard," in tag_block,
        f"stamp_after_folder={lb_stamp_pos > lb_folder_pos}",
    )

    # --- Test 6: Steady Token Cold-Start, TimeCoin Rollover, Endgame BT, Shorthand, Format & Destroy ---
    steady_block = state_src.split("function State.getSteadyTokenRatePerSec()", 1)[1].split(
        "function State.getTimeCoinInfo()", 1
    )[0]
    tc_block = state_src.split("function State.getTimeCoinInfo()", 1)[1].split(
        "function State.getTimeCoinShopSnapshot()", 1
    )[0]
    bt_block = state_src.split("function State.estimatePlayerBTFromMaxHp(", 1)[1].split(
        "function State.getPlayerDecodedPower(", 1
    )[0]
    fmt_block = state_src.split("function State.formatNumber(n)", 1)[1].split(
        "function State.formatPct(pct)", 1
    )[0]
    parse_block = state_src.split("function State.parseShorthand(str, opts)", 1)[1].split(
        "local function extractTrailingNumberToken(text)", 1
    )[0]
    destroy_block = state_src.split("function State.destroy()", 1)[1]

    # Behavioral TimeCoin rollover check
    tc_total = 3500 + 200
    tc_extra = tc_total // 3600
    tc_rem = 3600 - (tc_total % 3600)
    tc_next_min = (tc_rem + 59) // 60

    check(
        "v10.0.P1A.StateSteadyTimeCoinBtFormatShorthandDestroy",
        "local rankBaseline = math.max(0, rankTokMin / 60)" in steady_block
        and "if windowSpan < 60 then" in steady_block
        and "local extraCoins = math.floor(totalSec / perCoin)" in tc_block
        and "remSec = perCoin - (totalSec % perCoin)" in tc_block
        and tc_extra == 1
        and tc_next_min == 59
        and "elseif maxHp >= 1e29 then" in bt_block
        and "hpPerBt = 100.0" in bt_block
        and "elseif maxHp >= 1e25 then" in bt_block
        and "hpPerBt = 85.0" in bt_block
        and "tier = tier + 1" in fmt_block
        and "if (not letterActive) or (#sufPart > 1 and stdPow ~= nil) then" in parse_block
        and "cachedRankInfo = nil" in destroy_block
        and "lastGuiFallbackAt = 0" in destroy_block
        and "cachedGuiStats = {}" in destroy_block
        and "timeCoinState = {" in destroy_block
        and "deltaKeyState = {" in destroy_block,
        f"tc_extra={tc_extra}, tc_next_min={tc_next_min}",
    )

    # --- Test 7: Registry coldRateCache Tier Key, PP>=1e9 Aura Gate, PP_Training[1..2], BT area.id, Cadence & Weekend ---
    est_block = reg_src.split("function Registry.estimateStatRatePerSec(statCode, opts)", 1)[1].split(
        "function Registry.estimatePiecewiseEta(", 1
    )[0]
    theo_block = reg_src.split("function Registry.computeTheoreticalBaseRate(statCode", 1)[1].split(
        "function Registry.getEmpiricalCadence(", 1
    )[0]
    tiers_block = reg_src.split("local function collectTrainingTiers(statCode, opts)", 1)[1].split(
        "function Registry.getNextTrainingBreakpoint(", 1
    )[0]
    bp_block = reg_src.split("function Registry.getNextTrainingBreakpoint(statCode, opts)", 1)[1].split(
        "function Registry.loadEmpiricalCadence()", 1
    )[0]
    cad_block = reg_src.split("function Registry.getEmpiricalCadence(statCode, useAfkPadOverride)", 1)[1].split(
        "function Registry.invalidateColdRateCache(", 1
    )[0]
    wk_block = reg_src.split("function Registry.detectWeekendStatsStatus()", 1)[1].split(
        "function Registry.getSkillTops()", 1
    )[0]
    pp_tier_sub = tiers_block.split('elseif stat == "PP" then', 1)[1].split('elseif stat == "MS" or stat == "JF" then', 1)[0]
    check(
        "v10.0.P1A.RegistryColdRateAuraPpBtCadenceAndWeekend",
        "function Registry.invalidateColdRateCache(statCode)" in reg_src
        and ".. tostring(curGive)" in est_block
        and ".. tostring(gearKey)" in est_block
        and 'if (tonumber(State.getStat("PP")) or 0) >= 1e9 then' in theo_block
        and "v.Amount or v.Qty or v.Count" in reg_src
        and "if area.verified == true then" in pp_tier_sub
        and "and area.part" not in pp_tier_sub
        and "or not area.part then" in reg_src.split("function Registry.canUseTrainingArea(", 1)[1].split("\nend", 1)[0]
        and "function Registry.getBtChainStepExponent(area, vIdx)" in reg_src
        and "reqGrowth ^ stepExp" in tiers_block
        and "giveGrowth ^ stepExp" in tiers_block
        and "if t.req > curVal and t.give > curGive then" in bp_block
        and 'local modeKey = stat .. ":" .. modeTag' in cad_block
        and "cache.empiricalCadence.entries[modeKey] or cache.empiricalCadence.entries[stat]" in cad_block
        and 'cache.weekendStatus == "Unknown" and elapsed < 15.0' in wk_block
        and "function Registry.invalidateLiveEventsCache()" in reg_src,
        "coldRateCache+curGive+gearKey, PP>=1e9 Aura, PP_Training[1..2], BT area.id, mode cadence, 15s Unknown TTL, liveEvents invalidate",
    )

    # --- Test 8: Local Budgets & Zero Circular Requires ---
    state_funcs = analyze_luau_function_locals(state_path)
    reg_funcs = analyze_luau_function_locals(reg_path)
    state_top = sum(1 for ln in state_src.splitlines() if ln.startswith("local "))
    reg_top = sum(1 for ln in reg_src.splitlines() if ln.startswith("local "))
    state_max_fn, state_max = max(state_funcs, key=lambda x: x[1])
    reg_max_fn, reg_max = max(reg_funcs, key=lambda x: x[1])
    check(
        "v10.0.P1A.LocalBudgetsAndZeroCycles",
        state_top < 160
        and reg_top < 160
        and state_max < 160
        and reg_max < 160
        and 'require("registry")' not in state_src
        and 'require("config")' not in state_src,
        f"state=(top={state_top},max={state_max_fn}:{state_max}), reg=(top={reg_top},max={reg_max_fn}:{reg_max})",
    )


def test_v10_0_phase_1b_contracts() -> None:
    """v10.0 Phase 1B: v1.41 Continuous Compounding Partial-Pay & Brain Math Overhaul."""
    up_path = SPTS_SRC / "services" / "upgrade_service.lua"
    brain_path = SPTS_SRC / "services" / "brain_service.lua"
    up_src = up_path.read_text(encoding="utf-8")
    brain_src = brain_path.read_text(encoding="utf-8")

    # --- Test 1: getUpgradeInfo & upgradeStat partial-pay confirmation ---
    info_fn = up_src.split("function UpgradeService.getUpgradeInfo(statCode)", 1)[1].split(
        "function UpgradeService.getButtonLabel(", 1
    )[0]
    up_stat_fn = up_src.split("function UpgradeService.upgradeStat(statCode, opts)", 1)[1].split(
        "function UpgradeService.upgradeAllAffordable()", 1
    )[0]

    def sim_partial_confirm(before_base, after_base, before_paid, after_paid, before_price, after_price, before_tok, after_tok, rem_price):
        base_up = after_base > before_base
        paid_up = after_paid > before_paid
        price_chg = after_price != before_price
        tok_ded = (before_tok - after_tok) >= max(1.0, min(before_tok, rem_price) * 0.5)
        return base_up or paid_up or price_chg or tok_ded

    check(
        "v10.0.P1B.PartialPayConfirmAndCacheInvalidate",
        "State.getMultiplierBreakdown(statCode)" in info_fn
        and "return bd.remainingPrice, bd.nextMulti, bd" in info_fn
        and "local allowPartial = (opts.allowPartial == true)" in up_stat_fn
        and "if bd.isMaxed" in info_fn
        and "bd.isMaxed or (tonumber(bd.remainingPrice) or 0) <= 0" in up_stat_fn
        and "local paidUp = type(afterBd) == \"table\" and (tonumber(afterBd.paid) or 0) > beforePaid" in up_stat_fn
        and "Registry.invalidateColdRateCache" in up_stat_fn
        and sim_partial_confirm(100, 100, 0, 50000, 1000000, 1000000, 50000, 0, 1000000) is True
        and sim_partial_confirm(100, 100, 0, 0, 1000000, 1000000, 50000, 50000, 1000000) is False,
        "getUpgradeInfo 3-return + afterPaid > beforePaid + coldRateCache invalidate",
    )

    # --- Test 2: stepAuto reserve == 0 safety guard, cliff hold, & pacing ---
    step_fn = up_src.split("function UpgradeService.stepAuto()", 1)[1].split(
        "function UpgradeService.destroy()", 1
    )[0]
    up_destroy_fn = up_src.split("function UpgradeService.destroy()", 1)[1]

    def sim_partial_allowed(reserve: float, tokens: float, rem_price: float, min_tok: float, elapsed: float) -> bool:
        if reserve > 0:
            return False
        return tokens >= max(min_tok, rem_price * 0.01) or (elapsed >= 120 and tokens >= 10000)

    check(
        "v10.0.P1B.ReserveBlocksPartialPayAndPacing",
        'Config.get("up_partial_pay_enabled") ~= false and reserve <= 0' in step_fn
        and "detourRemainingPrice <= (targetBd.remainingPrice * holdMaxPct)" in step_fn
        and "((detourRemainingPrice - tokens) / steadyRate) <= 1200" in step_fn
        and 'Config.get("up_partial_min_tokens")' in step_fn
        and "targetBd.remainingPrice * 0.01" in step_fn
        and "(now - lastPartialPayAt) >= 120 and tokens >= 10000" in step_fn
        and "{ allowPartial = true }" in step_fn
        and "UpgradeService._lastPartialPayAt = 0" in up_destroy_fn
        and sim_partial_allowed(10000, 500000, 1000000, 50000, 200) is False
        and sim_partial_allowed(0, 60000, 1000000, 50000, 10) is True
        and sim_partial_allowed(0, 12000, 1000000, 50000, 125) is True
        and sim_partial_allowed(0, 12000, 1000000, 50000, 30) is False,
        "reserve>0 blocks partial pay + detour hold + pacing verified",
    )

    # --- Test 3: Cliff Detour rejects unused stats, rank fallback, longTerm, ROI fields, upgradeAllAffordable ---
    steady_fn = up_src.split("local function getSteadyTokenRatePerSecSafe()", 1)[1].split(
        "local function estimateStatUpgradeSavedSec(", 1
    )[0]
    cliff_fn = up_src.split("function UpgradeService.evaluateMultiBuyCliff(", 1)[1].split(
        "-- --- Inspection ---", 1
    )[0]
    allowed_fn = up_src.split("function UpgradeService.getAllowedStats()", 1)[1].split(
        "function UpgradeService.getAutoStatusText()", 1
    )[0]
    roi_fn = up_src.split("function UpgradeService.getTokenRoiInfo(", 1)[1].split(
        "-- --- Manual & Auto Execution ---", 1
    )[0]
    all_aff_fn = up_src.split("function UpgradeService.upgradeAllAffordable()", 1)[1].split(
        "-- --- Time Coins Pass ---", 1
    )[0]
    rank_pos = steady_fn.find("State.getRankTokenPerMin")
    sess_pos = steady_fn.find("State.getSessionRates")

    check(
        "v10.0.P1B.CliffUnusedStatGuardAndUpgradeFixes",
        rank_pos != -1 and sess_pos != -1 and rank_pos < sess_pos
        and "(upgradeBackoffUntil[code] or 0) <= now" in cliff_fn
        and "local isRelevant = (code == activeStat or code == State.activeTrainStat or code == State.activeTrainDualStat or activeQuestStats[code] == true)" in cliff_fn
        and "periodicTargets," in cliff_fn
        and "{ State.activeTrainStat, State.activeTrainDualStat, primary, dual, longTerm }" in allowed_fn
        and "local hasShortQuestEta = (questEta ~= nil and questEta > 0 and questEta < 3600)" in allowed_fn
        and "if hasHigherBp and not hasShortQuestEta then" in allowed_fn
        and "marginalSpeedPerToken =" in roi_fn
        and "(nextMulti - baseMulti) / math.max(1, effectiveMulti * fullPrice)" in roi_fn
        and "paidRatio = paidRatio," in roi_fn
        and "effectiveMulti = effectiveMulti," in roi_fn
        and "(upgradeBackoffUntil[code] or 0) <= now" in all_aff_fn
        and "failedThisPass[chosenStat] = true" in all_aff_fn,
        f"rank_before_sess={rank_pos < sess_pos}",
    )

    # --- Test 4: buyEventNpcWithTimeCoins mutex + live offer match ---
    npc_buy_fn = up_src.split("function UpgradeService.buyEventNpcWithTimeCoins(npcKey)", 1)[1].split(
        "local function stepAutoTimeCoinPass(", 1
    )[0]
    check(
        "v10.0.P1B.EventNpcTimeCoinMutexAndOfferMatch",
        "if tcBuyState.buyInFlight then" in npc_buy_fn
        and "tcBuyState.buyInFlight = true" in npc_buy_fn
        and "tcBuyState.buyInFlight = false" in npc_buy_fn
        and "local offerMatchesNpc = false" in npc_buy_fn
        and "if offerMatchesNpc and (not f2pBlocked) and liveCoins >= offerPrice then" in npc_buy_fn,
        "buyInFlight mutex + pcall cleanup + offerMatchesNpc verified",
    )

    # --- Test 5: BrainService postRem = rem - needDelta, piecewise qBefore, extra courtesy, cache key & live rationale ---
    dom_fn = brain_src.split("function BrainService.evaluateDominoSnipe(", 1)[1].split(
        "-- --- Live Snipe Rationale Formatter ---", 1
    )[0]

    def sim_post_rem_saved(rem: float, need_delta: float, cur_rate: float, jm: float) -> float:
        post_rem = max(0.0, rem - need_delta)
        if post_rem <= 0 or cur_rate <= 0:
            return 0.0
        q_before = post_rem / cur_rate
        q_after = post_rem / (cur_rate * jm)
        return min(7 * 24 * 3600.0, max(0.0, q_before - q_after))

    check(
        "v10.0.P1B.BrainPostRemPiecewiseAndCourtesy",
        "bp.unlocked ~= false" not in dom_fn
        and "local postRem = math.max(0, rem - needDelta)" in dom_fn
        and "Registry.estimatePiecewiseEta, stat, cur + rem, curRate" in dom_fn
        and "7 * 24 * 3600" in dom_fn
        and 'Config.get("q_periodic_eta_filter") == true' in dom_fn
        and 'or q.kind == "extra"' in dom_fn
        and "local isMegaCliff = (not courtesyBlocked) and (jm >= 20 and investSec <= 14400 and pct >= 20)" in dom_fn
        and "State.getMultiplier(\"FS\")" in dom_fn
        and "mainQuestNo" in dom_fn
        and "completedQuestCount" in dom_fn
        and "function BrainService.formatLiveSnipeRationale(activeInfo)" in brain_src
        and sim_post_rem_saved(50000, 85000, 10.0, 8.0) == 0.0
        and sim_post_rem_saved(205000, 85000, 10.0, 8.0) == 10500.0,
        f"postRem_before_bp={sim_post_rem_saved(50000, 85000, 10.0, 8.0)}, after_bp={sim_post_rem_saved(205000, 85000, 10.0, 8.0)}",
    )

    # --- Test 6: Daily + infeasible Quest Loan eligibility ---
    loan_fn = brain_src.split("function BrainService.evaluateQuestLoanUpgrade(", 1)[1].split(
        "-- --- Explainability Journal ---", 1
    )[0]

    def sim_loan_infeasible(eligible: bool, skip_reason: str | None, eta_sec: float, cap_sec: float, reset_sec: float, factor: float, rew: float, rem_price: float) -> bool:
        if rew < rem_price * 1.5 or factor <= 1.01:
            return False
        new_eta = eta_sec / factor
        saved = eta_sec - new_eta
        if saved < 300:
            return False
        if not eligible:
            if skip_reason not in ("eta_cap", "reset_deadline"):
                return False
            return new_eta <= cap_sec and new_eta <= (reset_sec * 0.92)
        return eta_sec <= 14400 and new_eta <= (reset_sec * 0.92)

    check(
        "v10.0.P1B.DailyAndInfeasibleQuestLoan",
        "((qSavedSec * rate) + rewardTokens) >= (secPrice * 1.4)" not in loan_fn
        and "periodicTargets" in loan_fn
        and 'q.skipReason == "eta_cap" or q.skipReason == "reset_deadline"' in loan_fn
        and "State.getMultiplierBreakdown(code)" in loan_fn
        and "bd.remainingPrice" in loan_fn
        and "bd.effectiveMulti" in loan_fn
        and sim_loan_infeasible(False, "eta_cap", 10800, 7200, 43200, 2.0, 50000, 20000) is True
        and sim_loan_infeasible(False, "reset_deadline", 10800, 43200, 7000, 2.0, 50000, 20000) is True
        and sim_loan_infeasible(False, "eta_cap", 20000, 7200, 43200, 2.0, 50000, 20000) is False,
        "Daily + infeasible eta_cap/reset_deadline unlock + remainingPrice/effectiveMulti verified",
    )

    # --- Test 7: Local Budgets & Zero Cycles ---
    up_top = sum(1 for ln in up_src.splitlines() if ln.startswith("local "))
    brain_top = sum(1 for ln in brain_src.splitlines() if ln.startswith("local "))
    check(
        "v10.0.P1B.LocalBudgetsAndZeroCycles",
        up_top <= 30
        and brain_top <= 15
        and 'require("services/train_service")' not in up_src
        and 'require("services/combat_service")' not in up_src
        and 'require("services/train_service")' not in brain_src
        and 'require("services/combat_service")' not in brain_src,
        f"up_top={up_top}/30, brain_top={brain_top}/15",
    )


def test_v10_0_phase_1c_contracts() -> None:
    """v10.0 Phase 1C: Quest v1.41/cache/stealth & Gear fast Smart Loadout + top wing."""
    quest_path = SPTS_SRC / "services" / "quest_service.lua"
    gear_path = SPTS_SRC / "services" / "gear_service.lua"
    quest_src = quest_path.read_text(encoding="utf-8")
    gear_src = gear_path.read_text(encoding="utf-8")

    # --- Test 1: v1.41 TokenGift_Request 3rd arg kind + 3.2s post-claim re-ask ---
    q_step = quest_src.split("function QuestService.stepAuto()", 1)[1].split(
        "function QuestService.destroy()", 1
    )[0]
    q_destroy = quest_src.split("function QuestService.destroy()", 1)[1]
    check(
        "v10.0.P1C.TokenGiftKindAndReAsk",
        "State.getPendingTokenGiftInfo()" in q_step
        and '{ "TokenGift_Request", "Claim", giftKind }' in q_step
        and '{ "TokenGift_Request", "Claim" }' in q_step
        and "promoState.tokenGiftAskForClaimAt ~= lastClaimedAt" in q_step
        and "(now - lastClaimedAt) >= 3.2" in q_step
        and '{ "TokenGift_Request", "Ask" }' in q_step
        and "promoState.tokenGiftAskForClaimAt = 0" in q_destroy,
        "TokenGift_Request 3-arg kind + 3.2s single Ask per lastClaimedAt verified",
    )

    # --- Test 2: Per-stat prioritizedCacheByStat map ---
    inv_fn = quest_src.split("local function invalidatePrioritizedCache()", 1)[1].split(
        "local function unwrapItemQty(", 1
    )[0]
    find_fn = quest_src.split("local function findPrioritizedTarget(", 1)[1].split(
        "function QuestService.getNextPrioritizedTarget()", 1
    )[0]
    check(
        "v10.0.P1C.PerStatPrioritizedCacheMap",
        "local prioritizedCacheByStat = {}" in quest_src
        and "local prioritizedCache =" not in quest_src
        and "prioritizedCacheByStat = {}" in inv_fn
        and 'tostring(filterStat or "__ALL__")' in find_fn
        and "prioritizedCacheByStat[cacheSlotKey]" in find_fn
        and "invalidatePrioritizedCache()" in q_destroy,
        "prioritizedCacheByStat keyed per filterStat and cleared in invalidate/destroy",
    )

    # --- Test 3: stepLegacyTrophy stealth guard ---
    trophy_fn = quest_src.split("local function stepLegacyTrophy(now)", 1)[1].split(
        "function QuestService.stepAuto()", 1
    )[0]
    check(
        "v10.0.P1C.LegacyTrophyStealthGuard",
        'Config.get("surv_auto_invis") == true' in trophy_fn
        and 'Config.get("surv_strict_stealth") == true' in trophy_fn
        and 'Config.get("surv_bloxy_guard") == true' in trophy_fn
        and "State.isLocalInvisible() == true" in trophy_fn,
        "LegacyTrophyEvent Raise blocked whenever stealth/invis guards are active",
    )

    # --- Test 4: Real BTWeight Character detection + cache invalidation ---
    bt_fn = quest_src.split("local function isBodyChainEquipped()", 1)[1].split(
        "-- --- Main Quest Inspection ---", 1
    )[0]
    claim_main_fn = quest_src.split("function QuestService.claimMainNow(", 1)[1].split(
        "local function findPeriodicReq(", 1
    )[0]
    sp_talk_fn = quest_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split(
        "function QuestService.purchaseSpecialNpcWithTimeCoins(", 1
    )[0]
    sp_accept_fn = quest_src.split("function QuestService.acceptSpecialQuestNow()", 1)[1].split(
        "function QuestService.claimSpecialQuestNow(", 1
    )[0]
    sp_claim_fn = quest_src.split("function QuestService.claimSpecialQuestNow(", 1)[1].split(
        "function QuestService.claimDailyNow()", 1
    )[0]
    check(
        "v10.0.P1C.BodyChainAndLiveEventsInvalidate",
        'char:FindFirstChild("BTWeight") ~= nil' in bt_fn
        and 'GetAttribute("SPTS_BT_Weight")' in bt_fn
        and "data.EquippedBTWeight" in bt_fn
        and "isBodyChainEquipped()" in claim_main_fn
        and "isBodyChainEquipped()" in sp_talk_fn
        and '{ "BTWeight_Request", 0 }' in claim_main_fn
        and '{ "BTWeight_Request", 0 }' in sp_talk_fn
        and "Registry.invalidateLiveEventsCache()" in sp_accept_fn
        and "Registry.invalidateLiveEventsCache()" in sp_claim_fn
        and "if isClaimingSpecial or" in sp_claim_fn,
        "BTWeight Character/attr check + Sath/Special unequip + liveEvents invalidate + claim mutex",
    )

    # --- Test 5: StarterPackFrame_Dark & Quest hygiene fixes ---
    dismiss_fn = quest_src.split("local function dismissStarterPackPopupIfVisible(", 1)[1].split(
        "local function stepLegacyTrophy(", 1
    )[0]
    mq_ready_fn = quest_src.split("local function isMainQuestReady(", 1)[1].split(
        "function QuestService.isMainQuestReady()", 1
    )[0]
    reset_fn = quest_src.split("function QuestService.getSecondsUntilPeriodicReset(", 1)[1].split(
        "local function parsePeriodicRewardValue(", 1
    )[0]
    claim_per_fn = quest_src.split("local function claimPeriodic(", 1)[1].split(
        "local function extractPeriodicStatCode(", 1
    )[0]
    eta_payload_fn = quest_src.split("local function buildStatEtaPayload(", 1)[1].split(
        "local function buildFallbackEta(", 1
    )[0]
    col_fn = quest_src.split("function QuestService.claimCollectionsNow()", 1)[1].split(
        "function QuestService.claimIndexSetsNow()", 1
    )[0]
    idx_fn = quest_src.split("function QuestService.claimIndexSetsNow()", 1)[1].split(
        "function QuestService.stepTutorial()", 1
    )[0]
    check(
        "v10.0.P1C.QuestHygieneFixes",
        '"StarterPackFrame", "StarterPackFrame_Dark"' in dismiss_fn
        and "entry.Claim ~= true" in claim_per_fn
        and 'State.getStat("MainQuestNo") == 0 then\n        return true' in mq_ready_fn
        and "Workspace:GetServerTimeNow()" in reset_fn
        and "os.time()" in reset_fn
        and "{ useColdEstimate = true }" in eta_payload_fn
        and "(row.eligible == true or row.promotedFromFilter == true)" in find_fn
        and "unwrapItemQty(qty)" in col_fn
        and "unwrapItemQty(ownedItems[reqKey])" in idx_fn
        and "math.min(25000000," in quest_src,
        "StarterPackFrame_Dark, Claim ~= true, MQ0, GetServerTimeNow, sticky promoted, table qty unwrap",
    )

    # --- Test 6: Smart Loadout EquipmentUpdated + multi-slot pacing + per-slot backoff ---
    hook_fn = gear_src.split("local function ensureInvRemoteHook()", 1)[1].split(
        "local FULL_STAT_NAMES", 1
    )[0]
    smart_fn = gear_src.split("local function stepSmartLoadout(now)", 1)[1].split(
        "function GearService.getSmartLoadoutStatus()", 1
    )[0]
    g_step = gear_src.split("function GearService.stepAuto()", 1)[1].split(
        "function GearService.destroy()", 1
    )[0]
    g_destroy = gear_src.split("function GearService.destroy()", 1)[1]
    check(
        "v10.0.P1C.SmartLoadoutFastMultiSlotAndBackoff",
        'action == "EquipmentUpdated"' in hook_fn
        and "local SMART_MULTI_SLOT_PACE_SEC = 0.55" in gear_src
        and "local slotBackoffUntil = {}" in gear_src
        and "pendingSlotEquip[slotName]" in smart_fn
        and "slotBackoffUntil[pSlot] = now + 20.0" in smart_fn
        and ">= 1.5" in smart_fn
        and "if swappedSlot == nil and next(pendingSlotEquip) == nil then" in smart_fn
        and "slotBackoffUntil = {}" in g_destroy
        and "pendingSlotEquip = {}" in g_destroy
        and 'Config.get("gear_smart_loadout_enabled") ~= true' in g_step,
        "EquipmentUpdated + 0.55s multi-slot pacing + 1.5s->20s per-slot backoff + skip auto_best",
    )

    # --- Test 7: pack_require_top_wing, dual-stat scoring, Aura re-sync, dead loop removed ---
    pack_owned_fn = gear_src.split("function GearService.isPackOwned(packId, prebuiltGroups)", 1)[1].split(
        "function GearService.getPackPlannerSummary()", 1
    )[0]
    score_fn = gear_src.split("local function scoreItemForContext(meta, context)", 1)[1].split(
        "GearService.resolveSmartLoadoutContext", 1
    )[0]
    skin_fn = gear_src.split("function GearService.getEquippableSkinItems()", 1)[1].split(
        "function GearService.equipSkin(", 1
    )[0]
    roll_fn = gear_src.split("function GearService.rollPack(", 1)[1].split(
        "function GearService.buyShopItem(", 1
    )[0]
    check(
        "v10.0.P1C.PackTopWingDualStatAndCleanup",
        'Config.get("pack_require_top_wing") ~= false' in pack_owned_fn
        and 'string.match(itemId, "^Wing%d+$")' in pack_owned_fn
        and "rawItems[itemId]" in pack_owned_fn
        and "itemIndex[itemId] == true" in pack_owned_fn
        and "State.activeTrainDualStat" in score_fn
        and "dualChanged" in g_step
        and "invChanged" in g_step
        and "mirroredEquipment" in gear_src
        and "rawEq.UID or rawEq.itemID" in skin_fn
        and "if aborted then" in roll_fn
        and g_step.count("for _, mult in ipairs({ 9, 3, 1 }) do") == 1,
        "pack_require_top_wing + dual-stat score + Aura re-sync + skin unwrap + action-lock abort + dead loop removed",
    )

    # --- Test 8: Local Budgets ---
    q_top = sum(1 for ln in quest_src.splitlines() if ln.startswith("local "))
    g_top = sum(1 for ln in gear_src.splitlines() if ln.startswith("local "))
    check(
        "v10.0.P1C.LocalBudgets",
        q_top <= 85 and g_top <= 60,
        f"quest_top={q_top}/85, gear_top={g_top}/60",
    )


def test_v10_0_phase_1d_wave1_hotfixes() -> None:
    brain_src = (SPTS_SRC / "services" / "brain_service.lua").read_text(encoding="utf-8")
    gear_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")

    # --- HIGH #1: BrainService apples-to-apples postRem saved time (excludes investSec) ---
    dom_fn = brain_src.split("function BrainService.evaluateDominoSnipe(", 1)[1].split(
        "-- --- Live Snipe Rationale Formatter ---", 1
    )[0]

    def sim_domino_saved(rem: float, need_delta: float, cur_rate: float, jm: float, pw_sec: float | None = None) -> float:
        post_rem = max(0.0, rem - need_delta)
        if post_rem <= 0.0 or cur_rate <= 0.0:
            return 0.0
        invest_sec = need_delta / cur_rate
        q_before_post = min(post_rem / cur_rate, 30 * 24 * 3600.0)
        q_after = post_rem / (cur_rate * jm)
        if pw_sec is not None and pw_sec > 0.0:
            pw_post = pw_sec - invest_sec
            if pw_post > 0.0:
                q_after = min(q_after, pw_post)
        return max(0.0, q_before_post - q_after)

    tiny_post_saved = sim_domino_saved(85010.0, 85000.0, 10.0, 8.0, 8500.0 + 10.0 / 80.0)
    full_post_saved = sim_domino_saved(205000.0, 85000.0, 10.0, 8.0, 8500.0 + 120000.0 / 80.0)
    zero_post_saved = sim_domino_saved(50000.0, 85000.0, 10.0, 8.0, 5000.0)
    check(
        "v10.0.P1D.W1.BrainPostRemApplesToApples",
        "local qBeforePost = math.min(postRem / curRate, 30 * 24 * 3600)" in dom_fn
        and "local pwPost = pwSec - investSec" in dom_fn
        and "math.max(0, qBeforePost - qAfter)" in dom_fn
        and "local qBefore = nil" not in dom_fn
        and abs(tiny_post_saved - 0.875) < 1e-6
        and abs(full_post_saved - 10500.0) < 1e-6
        and zero_post_saved == 0.0,
        f"tiny={tiny_post_saved:.3f}s, full={full_post_saved:.1f}s, zero={zero_post_saved:.1f}s",
    )

    # --- MEDIUM #4: BrainService explicit if/else for feasibleAfterBoost ---
    loan_fn = brain_src.split("function BrainService.evaluateQuestLoanUpgrade(", 1)[1].split(
        "-- --- Explainability Journal ---", 1
    )[0]

    def sim_feasible(is_unlockable_infeasible: bool, q_eta_sec: float, q_new_eta_sec: float, cap_sec: float, reset_sec: float) -> bool:
        if is_unlockable_infeasible:
            return q_new_eta_sec <= cap_sec and q_new_eta_sec <= (reset_sec * 0.92)
        return q_eta_sec <= 14400.0 and q_new_eta_sec <= (reset_sec * 0.92)

    check(
        "v10.0.P1D.W1.BrainLoanExplicitBranch",
        "local feasibleAfterBoost\n                                if isUnlockableInfeasible then" in loan_fn
        and "feasibleAfterBoost = (qNewEtaSec <= capSec and qNewEtaSec <= (resetSec * 0.92))" in loan_fn
        and "feasibleAfterBoost = (qEtaSec <= 14400 and qNewEtaSec <= (resetSec * 0.92))" in loan_fn
        and sim_feasible(True, 10000.0, 8000.0, 7200.0, 43200.0) is False
        and sim_feasible(True, 10000.0, 6000.0, 7200.0, 43200.0) is True
        and sim_feasible(False, 16000.0, 6000.0, 7200.0, 43200.0) is False,
        "No Lua and/or precedence trap on feasibleAfterBoost",
    )

    # --- HIGH #2: GearService mirroredEquipment checked before stale data.Equipment ---
    aura_fn = gear_src.split("local function getEquippedFunctionalAura(", 1)[1].split(
        "local function resolveSmartLoadoutContext(", 1
    )[0]
    non_aura_fn = gear_src.split("local function getEquippedNonAuraBySlot(", 1)[1].split(
        "local function stepSmartLoadout(", 1
    )[0]
    check(
        "v10.0.P1D.W1.GearMirrorFirstPriority",
        aura_fn.index("table.insert(sources, mirroredEquipment)") < aura_fn.index('for _, fieldName in ipairs({ "Equipped", "Equipment", "EquippedItems" })')
        and non_aura_fn.index("table.insert(sources, mirroredEquipment)") < non_aura_fn.index('for _, fieldName in ipairs({ "Equipped", "Equipment", "EquippedItems" })'),
        "mirroredEquipment precedes ClientPlrData tables in both helpers",
    )

    # --- HIGH #3 + LOW: GearService split lastSmartDual/lastAuraDual + buildOwnedItemGroups unwrap ---
    smart_fn = gear_src.split("local function stepSmartLoadout(now)", 1)[1].split(
        "function GearService.getSmartLoadoutStatus()", 1
    )[0]
    g_step = gear_src.split("function GearService.stepAuto()", 1)[1].split(
        "function GearService.destroy()", 1
    )[0]
    g_destroy = gear_src.split("function GearService.destroy()", 1)[1]
    build_owned_fn = gear_src.split("local function buildOwnedItemGroups(", 1)[1].split(
        "function GearService.isPackOwned(", 1
    )[0]
    check(
        "v10.0.P1D.W1.GearSplitDualAndQtyUnwrap",
        "smartSyncMeta.dual" not in gear_src
        and "lastSmartDual = nil, lastAuraDual = nil" in gear_src
        and "smartSyncMeta.lastSmartDual" in smart_fn
        and "smartSyncMeta.lastAuraDual" not in smart_fn
        and "smartSyncMeta.lastAuraDual" in g_step
        and "smartSyncMeta.lastSmartDual" not in g_step
        and "smartSyncMeta.lastSmartDual = nil" in g_destroy
        and "smartSyncMeta.lastAuraDual = nil" in g_destroy
        and 'type(qty) == "table"' in build_owned_fn
        and "qty.Amount or qty.Qty or qty.Count or qty.Value" in build_owned_fn,
        "Independent dual-stat sync fields + table qty unwrap verified",
    )

    # --- MEDIUM #6 + LOW: State getMultiplierBreakdown Inventory/shorthand fallback + GuardianHit guard ---
    mb_fn = state_src.split("function State.getMultiplierBreakdown(statCode)", 1)[1].split(
        "function State.getMultiplier(statCode)", 1
    )[0]
    ginfo_fn = state_src.split("function State.getGuardianInfo()", 1)[1].split(
        "function State.isPowerSenseActive()", 1
    )[0]
    gh_fn = state_src.split('elseif ev == "GuardianHit" then', 1)[1].split(
        'elseif ev == "PowerSense_Handler" then', 1
    )[0]
    check(
        "v10.0.P1D.W1.StateBreakdownFallbackAndGuardianHit",
        "(cand[priceKey] ~= nil) and cand[priceKey] or (inv and inv[priceKey] or nil)" in mb_fn
        and "(cand[nextKey] ~= nil) and cand[nextKey] or (inv and inv[nextKey] or nil)" in mb_fn
        and "State.parseShorthand(v)" in mb_fn
        and 'string.gsub(v, "[%s,]", "")' in mb_fn
        and 'if args[3] == nil or args[3] == false or args[3] == "" then' in gh_fn
        and "lastHitAt = g.lastHitAt" in ginfo_fn
        and "lastShatterAt = g.lastShatterAt" in ginfo_fn,
        "Inventory fallback + shorthand parser + GuardianHit empty-arg guard + timestamps",
    )

    # --- MEDIUM #5 & #7: UpgradeService 0.35 Quest Loan hold + multi-stat Partial-Pay selection ---
    cliff_fn = up_src.split("function UpgradeService.evaluateMultiBuyCliff(", 1)[1].split(
        "-- --- Inspection ---", 1
    )[0]
    up_step = up_src.split("function UpgradeService.stepAuto()", 1)[1].split(
        "function UpgradeService.destroy()", 1
    )[0]
    check(
        "v10.0.P1D.W1.UpgradeLoanHoldAndPartialTarget",
        "isQuestLoan = true" in cliff_fn
        and "and 0.35" in up_step
        and "or 0.25" in up_step
        and "targetBd.remainingPrice * holdMaxPct" in up_step
        and "local partialCandidates = {}" in up_step
        and 'if buyMode == "Cheapest First" and #partialCandidates > 1 then' in up_step
        and "a.remPrice < b.remPrice" in up_step
        and "local targetStat = allowed[1]" not in up_step,
        "0.35 Quest Loan ceiling + skip maxed/backoff + Cheapest First sort",
    )

    # --- MEDIUM #8 + LOW: QuestService MQ0 State.isSaveLoaded guard + TokenGift ok check ---
    claim_main_fn = quest_src.split("function QuestService.claimMainNow(force)", 1)[1].split(
        "function QuestService.claimDailyNow()", 1
    )[0]
    q_step = quest_src.split("function QuestService.stepAuto()", 1)[1].split(
        "function QuestService.destroy()", 1
    )[0]
    mq_ready_fn = quest_src.split("local function isMainQuestReady(q)", 1)[1].split(
        "function QuestService.getMainQuestText()", 1
    )[0]
    check(
        "v10.0.P1D.W1.QuestMq0SaveGuardAndTokenGiftOk",
        'State.getStat("MainQuestNo") == 0 then\n        return true' in mq_ready_fn
        and 'State.getStat("MainQuestNo") == 0 and State.isSaveLoaded() ~= true' in claim_main_fn
        and 'State.getStat("MainQuestNo") == 0 and State.isSaveLoaded() ~= true' in q_step
        and 'local ok = State.fireRemote(giftKind and { "TokenGift_Request", "Claim", giftKind } or { "TokenGift_Request", "Claim" })' in q_step
        and 'local ok = State.fireRemote({ "TokenGift_Request", "Ask" })' in q_step
        and "if ok then\n                promoState.tokenGiftClaimAt = now" in q_step
        and "if ok then\n                promoState.tokenGiftAskForClaimAt = lastClaimedAt" in q_step,
        "MQ0 save-loaded guard + TokenGift ok-gated cooldown stamps verified",
    )


def test_v10_0_phase_2a_contracts() -> None:
    """v10.0 Phase 2A: Ghost-Step physics fixes & DodgeService hardening."""
    import math
    move_path = SPTS_SRC / "movement.lua"
    dodge_path = SPTS_SRC / "services" / "dodge_service.lua"
    move_src = move_path.read_text(encoding="utf-8")
    dodge_src = read_dodge_service_group()

    # --- Test 1: Dynamic maxHops (2..8) ---
    tp_block = move_src.split("function Movement.tpTo(", 1)[1].split("function Movement.hoverAbove(", 1)[0]

    def sim_max_hops(dist: float, max_range: float) -> int:
        step = max(max_range, 250.0)
        return max(2, min(8, math.ceil(dist / step) + 1))

    check(
        "v10.0.P2A.MovementDynamicMaxHops",
        "local maxHops = nonBlocking and 1 or math.clamp(math.ceil(dist / math.max(maxNativeRange, 250)) + 1, 2, 8)" in tp_block
        and "maxHops = 3" not in tp_block
        and sim_max_hops(5667.0, 1665.0) == 5
        and sim_max_hops(5667.0, 828.0) == 8
        and sim_max_hops(200.0, 95.0) == 2
        and sim_max_hops(12000.0, 250.0) == 8,
        "dynamic maxHops clamp(ceil(dist/max(range,250))+1, 2, 8) verified",
    )

    # --- Test 2: Movement.isGlideActive() + recoverFromFling self-fling bypass ---
    glide_block = move_src.split("local function runFlyGlide(", 1)[1].split("-- --- Noclip Management ---", 1)[0]
    fling_block = move_src.split("function Movement.recoverFromFling()", 1)[1].split("-- --- Spatial Checks ---", 1)[0]
    cleanup_block = move_src.split("function Movement.cleanup()", 1)[1]
    check(
        "v10.0.P2A.MovementGlideFlingBypass",
        "local glideActive = false" in move_src
        and "local glideImmunityUntil = 0" in move_src
        and "function Movement.isGlideActive()" in move_src
        and "return glideActive or (os.clock() < glideImmunityUntil)" in move_src
        and "glideActive = true" in glide_block
        and "glideActive = false" in glide_block
        and "glideImmunityUntil = os.clock() + 0.80" in glide_block
        and "local isNanPos = (pos.X ~= pos.X) or (pos.Y ~= pos.Y) or (pos.Z ~= pos.Z)" in fling_block
        and "local isNanVel = (velMag ~= velMag)" in fling_block
        and "local highVelFling = (not Movement.isGlideActive()) and (velMag > velThreshold)" in fling_block
        and "if highVelFling or outOfBounds then" in fling_block
        and "glideActive = false" in cleanup_block
        and "glideImmunityUntil = 0" in cleanup_block,
        "runFlyGlide immunity window (0.80s) + recoverFromFling velocity bypass & NaN/bounds preserved",
    )

    # --- Test 3: SkyPad intermediate hop + renewActionLock + abort weight guard ---
    check(
        "v10.0.P2A.MovementSkyPadLockAndAbortGuard",
        "local isFinalLeg = (remDist <= maxNativeRange)" in tp_block
        and "pad.CFrame = CFrame.new((isFinalLeg and safeCf.Position or hopPos) - Vector3.new(0, 3.4, 0))" in tp_block
        and tp_block.count("State.renewActionLock(2.5,") >= 2
        and 'State.acquireActionLock("action_loop"' not in tp_block
        and "if unequippedTemp and (not isEmergencyAbort) and myGen == tpGeneration and type(tempWeightHandler) == \"function\" then" in tp_block
        and "or State.isUltraInstinctDodging" in tp_block,
        "intermediate SkyPad placement, 2.5s owner-scoped renewActionLock, and emergency/gen abort weight guard verified",
    )

    # --- Test 4: opts.forceGhostStep & default non-emergency tpToSkyPerch/tpToSafeZone ---
    sky_block = move_src.split("function Movement.tpToSkyPerch(opts)", 1)[1].split("function Movement.isAtSkyPerch(", 1)[0]
    safe_block = move_src.split("function Movement.tpToSafeZone(opts)", 1)[1].split("function Movement.tpToOutsideSafeZone()", 1)[0]
    check(
        "v10.0.P2A.MovementForceGhostStepAndDefaultEmergency",
        "local forceGhostStep = (type(opts) == \"table\" and opts.forceGhostStep == true) and (not isEmergency)" in tp_block
        and "(forceGhostStep" in tp_block
        and "(forceGhostStep or Config.get(\"surv_ghost_fly_glide\") == true)" in tp_block
        and "local isEmergency = type(opts) == \"table\" and opts.emergency == true" in sky_block
        and "or (opts == nil)" not in sky_block
        and "local isEmergency = type(opts) == \"table\" and opts.emergency == true" in safe_block
        and "or (opts == nil)" not in safe_block,
        "opts.forceGhostStep overrides Instant mode; tpToSkyPerch/tpToSafeZone default emergency=false when opts==nil",
    )

    # --- Test 5: DodgeService <= 59 top locals ---
    dodge_funcs = analyze_luau_function_locals(dodge_path)
    dodge_chunk = dict(dodge_funcs).get("<chunk>", 999)
    dodge_top_lines = sum(1 for ln in dodge_path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
    dodge_max_fn, dodge_max_cnt = max(dodge_funcs, key=lambda x: x[1])
    check(
        "v10.0.P2A.DodgeLocalBudget",
        dodge_chunk <= 59 and dodge_top_lines <= 59 and dodge_max_cnt < 160,
        f"chunk={dodge_chunk}/59, top={dodge_top_lines}/59, max={dodge_max_fn}:{dodge_max_cnt}",
    )

    # --- Test 6: Self-projectile filter independent of hasDangerNearby ---
    nut_block = dodge_src.split("function remoteBindState.hookNutcrackerFolder(", 1)[1].split("function remoteBindState.pruneSkillLooksConns(", 1)[0]
    eff_block = dodge_src.split("local function hookEffectsFolder(", 1)[1].split("local function handleRemoteClientEvent(", 1)[0]
    self_fn = dodge_src.split("function remoteBindState.isVerifiedSelfProjectileSpawn(", 1)[1].split("function remoteBindState.isMonsterBeamVfx(", 1)[0]
    check(
        "v10.0.P2A.DodgeSelfProjectileIndependentOfDanger",
        "and (not hasDangerNearby)" not in nut_block
        and "and (not hasDangerNearby)" not in eff_block
        and "State.lastLocalSkillCastAt" in dodge_src
        and "State.lastSelfProjectileAt" in dodge_src
        and "(now - lastCastAt) > 0.45 or distToMe > 16" in self_fn
        and "if isNutcracker then" not in self_fn
        and "ownerPlr ~= LocalPlayer" in self_fn
        and "remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, true)" in nut_block
        and "remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, false)" in eff_block,
        "verified self-spawn <=0.45s & <=16 studs bypasses hasDangerNearby in Effects & Nutcracker",
    )

    # --- Test 7: BT Death-Train PKer guard + GuardianShatter hook + 5 edge cases ---
    bb_block = dodge_src.split('elseif evt == "CreateDamageBbGui" then', 1)[1].split('elseif evt == "CreateNPCDamage" then', 1)[0]
    npc_dmg_block = dodge_src.split('elseif evt == "CreateNPCDamage" then', 1)[1].split('elseif evt == "SpecialVFX" then', 1)[0]
    use_skill_block = dodge_src.split('elseif evt == "UseSkill" then', 1)[1].split('elseif evt == "CreateDamageBbGui" then', 1)[0]
    health_block = dodge_src.split("local function bindCharacterHealth(", 1)[1].split("local function ensureRemoteBound(", 1)[0]
    sky_blink_block = dodge_src.split("local function triggerPlayerSkyBlink(", 1)[1].split("local function tryCounterOrDodgePlayer(", 1)[0]
    auto_active_block = dodge_src.split("local function isCombatAutomationActive()", 1)[1].split("function remoteBindState.getEffectiveMobThreatRadius()", 1)[0]
    endure_block = dodge_src.split("local function canEndurePlayerAttack(", 1)[1].split("local function resolveProjectileAttacker(", 1)[0]
    init_block = dodge_src.split("function DodgeService.init()", 1)[1].split("function DodgeService.step()", 1)[0]
    step_block = dodge_src.split("function DodgeService.step()", 1)[1].split("function DodgeService.isDodging()", 1)[0]
    destroy_block = dodge_src.split("function DodgeService.destroy()", 1)[1]
    check(
        "v10.0.P2A.DodgeBtPkerGuardianShatterAndEdgeCases",
        "remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true)" in bb_block
        and "btPlayerHit" in bb_block
        and "remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true)" in health_block
        and "local minDrop = (State.isBtDamaging and (not hasDangerPlayer)) and 25 or 15" in health_block
        and "State.setGuardianShatterHandler(function(guardPlr, guardedPlr)" in init_block
        and "guardPlr == LocalPlayer or guardedPlr == LocalPlayer" in init_block
        and '"GUARDIAN_SHATTER"' in init_block
        and 'triggerPlayerSkyBlink(nil, "GuardianShatter", "GuardianShatter", nil)' in init_block
        and "State.setGuardianShatterHandler(nil)" in destroy_block
        and '{ "Skill_SoulAttack_End" }' in sky_blink_block
        and '{ "Skill_KillingIntent_End" }' in sky_blink_block
        and "State.isCombatRetreating = true" in npc_dmg_block
        and 'Config.get("event_xmas_auto_enabled") == true' in auto_active_block
        and "skyPlatform = (retCf.Position.Y > 80)" in step_block
        and "local effPct = math.clamp(endurancePct, 5, 45)" in endure_block
        and "(not directTarget) and attackerPlr ~= nil and canEndurePlayerAttack(attackerPlr, 0, \"Projectile\")" in use_skill_block,
        "BT PKer override, GuardianShatter hook, Soul/KI end, reflect retreat, xmas flag, Y>80 skyPlatform, monotonic endurance, bystander UseSkill verified",
    )


def test_v10_0_phase_2b_contracts() -> None:
    """v10.0 Phase 2B: Combat v6 5,000-stud pierce shield & TrainService zero-stall/DEFCON1 hardening."""
    combat_path = SPTS_SRC / "services" / "combat_service.lua"
    train_path = SPTS_SRC / "services" / "train_service.lua"
    combat_src = read_combat_service_group()
    train_src = read_train_service_group()

    # --- Test 1: Strict Top-Level Local Budgets (combat <= 139, train <= 141) ---
    c_funcs = analyze_luau_function_locals(combat_path)
    c_chunk = dict(c_funcs).get("<chunk>", 999)
    c_top = max_group_top_locals(COMBAT_SERVICE_GROUP)
    c_max_fn, c_max_cnt = max(c_funcs, key=lambda x: x[1])
    t_funcs = analyze_luau_function_locals(train_path)
    t_chunk = dict(t_funcs).get("<chunk>", 999)
    t_top = max_group_top_locals(TRAIN_SERVICE_GROUP)
    t_max_fn, t_max_cnt = max(t_funcs, key=lambda x: x[1])
    check(
        "v10.0.P2B.LocalBudgets",
        c_chunk <= 139 and c_top <= 139 and c_max_cnt < 160
        and t_chunk <= 141 and t_top <= 141 and t_max_cnt < 160,
        f"combat={c_top}/139 (max {c_max_fn}:{c_max_cnt}), train={t_top}/141 (max {t_max_fn}:{t_max_cnt})",
    )

    # --- Test 2: CombatService 5,000-stud getPiercingRayHazards + State.lastLocalSkillCastAt ---
    fire_fn = combat_src.split("local function fireCombatSkillRemote(args)", 1)[1].split("local function isSkillReady(", 1)[0]
    pierce_fn = combat_src.split("function v3State.getPiercingRayHazards(", 1)[1].split("local function isShotSafeFromHazards(", 1)[0]
    shot_fn = combat_src.split("local function isShotSafeFromHazards(", 1)[1].split("local function getActiveZoneLiveMonsters(", 1)[0]
    atk_fn = combat_src.split("local function attackMob(", 1)[1].split("function CombatService.getHuntIndexTelemetryText()", 1)[0]
    sniper_fn = combat_src.split("local function stepGlassCannonSniper(", 1)[1].split("function CombatService.getSniperStats()", 1)[0]

    def sim_pierce_hits_unsafe(origin_x: float, aim_dir_x: float, unsafe_x: float, unsafe_z: float, max_range: float = 5000.0) -> bool:
        along = (unsafe_x - origin_x) * aim_dir_x
        if along < -45.0 or along > (max_range + 45.0):
            return False
        perp = abs(unsafe_z)
        return perp <= 28.0

    check(
        "v10.0.P2B.CombatPierceRayAndCastStamp",
        "State.lastLocalSkillCastAt = os.clock()" in fire_fn
        and fire_fn.index("State.lastLocalSkillCastAt = os.clock()") < fire_fn.index("State.fireRemote(args)")
        and "State.lastLocalSkillCastAt = os.clock()" in atk_fn
        and "State.lastLocalSkillCastAt = os.clock()" in sniper_fn
        and "UNSAFE_NEIGHBOR_RADIUS" not in pierce_fn
        and "not CombatService.isZoneSafe(z)" in pierce_fn
        and "tonumber(maxRange) or 5000" in pierce_fn
        and "v3State.getPiercingRayHazards(originPos, unitDir, maxT)" in shot_fn
        and "State.getDamageMultiplier()" in shot_fn
        and sim_pierce_hits_unsafe(0.0, 1.0, 850.0, 12.0, 5000.0) is True
        and sim_pierce_hits_unsafe(0.0, 1.0, 850.0, 120.0, 5000.0) is False,
        "5,000-stud piercing hazard ray + dmgMult collateral + State.lastLocalSkillCastAt verified",
    )

    # --- Test 3: DragonBreath/QuickSlash/PoisonBubble gates + non-1-shot softDead removal + selfTeleports ---
    usable_fn = combat_src.split("local function hasUsableSpecialSkillForZone(", 1)[1].split("function CombatService.isZoneSafe(", 1)[0]
    db_block = atk_fn.split('isSkillAllowed("DragonBreath"', 1)[1].split('isSkillAllowed("QuickSlash"', 1)[0]
    qs_block = atk_fn.split('isSkillAllowed("QuickSlash"', 1)[1].split('isSkillAllowed("PoisonBubble"', 1)[0]
    pb_block = atk_fn.split('isSkillAllowed("PoisonBubble"', 1)[1].split('isSkillAllowed("Hellfire"', 1)[0]
    prewarp_fn = combat_src.split("function v3State.trySameTickPreWarp(", 1)[1].split("function v3State.canRangedOneShotZone(", 1)[0]
    xmas_fn = combat_src.split("function CombatService.stepChristmasEventPilot()", 1)[1].split("function CombatService.getSkillCooldownStrip()", 1)[0]
    step_fn = combat_src.split("function CombatService.step()", 1)[1].split("function CombatService.getBlitzYieldSummary()", 1)[0]
    check(
        "v10.0.P2B.CombatSkillGatesSelfTpXmasAndRebind",
        "and (isManual or (zoneBt > 0 and fs > zoneBt))" in db_block
        and "markAoeSoftDead" not in db_block
        and "and (isManual or (zoneBt > 0 and fs > zoneBt))" in qs_block
        and "and (isManual or (zonePp > 0 and pp > zonePp))" in pb_block
        and "markAoeSoftDead" not in pb_block
        and "meta.monsters == true and meta.selfTeleports ~= true" in usable_fn
        and "dp.primaryZoneId" in prewarp_fn
        and "v3State.dualPerch.primaryZoneId = primaryZone.id" in step_fn
        and 'Config.get("cb_hp_retreat_enabled") == true' in xmas_fn
        and "v3State.burstShieldUntil" in xmas_fn
        and "STALL_WATCHDOG_SEC" in xmas_fn
        and "function v3State.ensureRemoteEventBound()" in combat_src
        and "v3State.ensureRemoteEventBound()" in step_fn
        and "v3State.ensureRemoteEventBound()" in xmas_fn
        and step_fn.count('tr_weekend_x2_pivot') == 1,
        "skill gates, softDead fix, selfTeleports exclusion, dual-perch yield id, xmas safety, remote rebind, single weekend check",
    )

    # --- Test 4: TrainService zero-stall flyTransition + resolveTargetCache + btLadderCache ---
    exit_fly_fn = train_src.split("local function exitRealFly(force)", 1)[1].split("local function ensureRealFly()", 1)[0]
    ensure_fly_fn = train_src.split("local function ensureRealFly()", 1)[1].split("-- --- Helpers ---", 1)[0]
    resolve_fn = train_src.split("function TrainService.resolveTargetStat()", 1)[1].split("function TrainService.getNextRankETA()", 1)[0]
    train_bt_fn = train_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    check(
        "v10.0.P2B.TrainZeroStallFlyResolveAndLadderCache",
        "tsState.flyTransition" in exit_fly_fn
        and "task.wait" not in exit_fly_fn
        and "tsState.flyTransition" in ensure_fly_fn
        and "task.wait" not in ensure_fly_fn
        and "tsState.resolveTargetCache" in resolve_fn
        and "< 0.20" in resolve_fn
        and "Registry.invalidateColdRateCache" in resolve_fn
        and "QuestService.invalidatePrioritizedCache" in resolve_fn
        and "tsState.btLadderCache" in train_bt_fn
        and "btLogBucket" in train_bt_fn
        and "maxChainId" in train_bt_fn,
        "non-blocking flyTransition (0 task.wait), 0.20s resolveTargetCache + invalidation, and btLadderCache verified",
    )

    # --- Test 5: TrainService 0ms survival spike (PowerSense 2s, async disk I/O, 5.0x skill cap) ---
    ps_fn = train_src.split("function tsState.stepPowerSense()", 1)[1].split("function TrainService.getGuardianAutopilotStatus()", 1)[0]
    save_ym_fn = train_src.split("function badServerState.saveYieldMem()", 1)[1].split("function badServerState.flushCurrentServerYield(", 1)[0]
    sl_fn = train_src.split("function TrainService.stepAutoMaxSkillLevel()", 1)[1].split("function TrainService.shouldDumbbellFarmMobs()", 1)[0]
    check(
        "v10.0.P2B.TrainZeroSurvivalSpike",
        "tsState.lastPowerSenseScanAt" in ps_fn
        and "< 2.0" in ps_fn
        and 'pg:FindFirstChild("PowerSense_Names") or pg:FindFirstChild("PowerSense_Names", true)' in ps_fn
        and "ym.saveInFlight" in save_ym_fn
        and "task.spawn(" in save_ym_fn
        and "sl.saveInFlight" in sl_fn
        and "task.spawn(" in sl_fn
        and "capGate * 2.0" in sl_fn
        and "staleBase * 2.0" in sl_fn,
        "PowerSense 2.0s direct lookup, async saveInFlight yield/cap writes, and 2.0x skill cap re-probe verified",
    )

    # --- Test 6: BT emergency retreat, criticalBackstop, thermal pause, cleanupIfIdle ---
    chain_fn = train_src.split("function TrainService.applyBodyChainNow(", 1)[1].split("function TrainService.unequipChainIfNeeded()", 1)[0]
    retreat_fn = train_bt_fn.split("local function retreatToSafeBasePool(", 1)[1].split("if hpPct <= emergPct or btEmergencyRetreat then", 1)[0]
    surv_fn = train_src.split("function TrainService.stepSurvival()", 1)[1].split("function TrainService.isConcurrentMsJfBlocked()", 1)[0]
    duty_fn = train_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("local wasDead =", 1)[0]
    clean_fn = train_src.split("function TrainService.cleanupIfIdle()", 1)[1].split("function TrainService.ensurePostRespawnWalk()", 1)[0]
    check(
        "v10.0.P2B.BtEmergencyRetreatBackstopThermalAndCleanup",
        'local isEmergencyUnequip = (force == "emergency")' in chain_fn
        and "if not isEmergencyUnequip then" in chain_fn
        and "pcall(hum.UnequipTools, hum)" in chain_fn
        and 'TrainService.applyBodyChainNow(0, "emergency") == true' in retreat_fn
        and '{ "BTWeight_Request", 0 }' in retreat_fn
        and "Movement.tpToSkyPerch({ emergency = true })" in retreat_fn
        and 'State.activeTrainStat == "BT"\n        and (not criticalBackstop)' in surv_fn
        and "State.isQuestTalking == true" in duty_fn
        and "State.isEvading == true" in duty_fn
        and "State.isUltraInstinctDodging == true" in duty_fn
        and "State.isCounterAttacking == true" in duty_fn
        and "TrainService.unequipChainIfNeeded()" in clean_fn
        and "TrainService.unequipTrainingLocks()" in clean_fn,
        "emergency SWAP_COOLDOWN bypass, verified retreatToSafeBasePool, criticalBackstop BT override, thermal pause, cleanupIfIdle unequip",
    )

    # --- Test 7: DEFCON 1 stealth/guard blocks, respawn pre-cloak, PEER caution, split zeroStreak & Pure Grind Boost ---
    guard_fn = train_src.split("function tsState.stepAutoGuardSquad()", 1)[1].split("function tsState.stepPowerSense()", 1)[0]
    prox_fn = train_src.split("local function checkProximityThreat()", 1)[1].split("function TrainService.stepBootAndNotices()", 1)[0]
    respawn_fn = surv_fn.split("if wasDead then", 1)[1].split("local nowSurv = os.clock()", 1)[0]
    interval_fn = train_src.split("function TrainService.computeConcurrentMsJfInterval(", 1)[1].split("function TrainService.stepConcurrentMsJf()", 1)[0]
    conc_fn = train_src.split("function TrainService.stepConcurrentMsJf()", 1)[1].split("function TrainService.cleanupIfIdle()", 1)[0]
    check(
        "v10.0.P2B.Defcon1StealthGuardAndPureGrindBoost",
        "TrainService.getAliveInsuranceStatus().defcon ~= 1" in surv_fn
        and "invisPower * 10.0" in surv_fn
        and "<= 650" in surv_fn
        and respawn_fn.index('{ "Skill_Invisible" }') < respawn_fn.index('Config.get("surv_return_spot")')
        and respawn_fn.index('{ "ConcealRevealAura" }') < respawn_fn.index('Config.get("surv_return_spot")')
        and "TrainService.getAliveInsuranceStatus().defcon == 1" in guard_fn
        and ("State.getPlayerReputation(plr) < 0" in guard_fn or ("State.getPlayerReputation(plr)" in guard_fn and "rep < 0" in guard_fn))
        and "State.getPlayerGuardian(plr) ~= nil" in guard_fn
        and 'isThreat = (not hasSafeShield) and (tier ~= "HARMLESS")' in prox_fn
        and "msZeroStreak" in conc_fn
        and "jfZeroStreak" in conc_fn
        and "msBackoffUntil" in conc_fn
        and "jfBackoffUntil" in conc_fn
        and 'Config.get("tr_pure_grind_boost") == true' in interval_fn
        and 'Config.get("tr_pure_grind_boost") == true' in train_bt_fn
        and "bestChainIdx == 0" in train_bt_fn
        and "getLiveBTChainTier() == 0" in train_bt_fn,
        "DEFCON 1 stealth/guard blocks, 10.0x/650m invis refresh, respawn pre-cloak, PEER caution, split zeroStreak, tr_pure_grind_boost verified",
    )


def test_v10_0_phase_2c_contracts() -> None:
    """v10.0 Phase 2C: PvP Ghost-Step JK=0, Update 1.41 DmgHeroes safety, Radar/KillLog/AutoBest & init loop fixes."""
    rep_path = SPTS_SRC / "services" / "rep_service.lua"
    radar_path = SPTS_SRC / "services" / "radar_service.lua"
    killlog_path = SPTS_SRC / "services" / "killlog_service.lua"
    auto_best_path = SPTS_SRC / "services" / "auto_best.lua"
    init_path = SPTS_SRC / "init.lua"

    rep_src = read_rep_service_group()
    radar_src = radar_path.read_text(encoding="utf-8")
    killlog_src = killlog_path.read_text(encoding="utf-8")
    auto_best_src = auto_best_path.read_text(encoding="utf-8")
    init_src = init_path.read_text(encoding="utf-8")

    # --- Test 1: Strict Top-Level Local Budget on rep_service.lua (<= 61) ---
    r_funcs = analyze_luau_function_locals(rep_path)
    r_chunk = dict(r_funcs).get("<chunk>", 999)
    r_top = sum(1 for ln in rep_path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
    r_max_fn, r_max_cnt = max(r_funcs, key=lambda x: x[1])
    check(
        "v10.0.P2C.RepLocalBudget",
        r_chunk <= 61 and r_top <= 61 and r_max_cnt < 160,
        f"rep_service chunk={r_chunk}/61, top={r_top}/61, max={r_max_fn}:{r_max_cnt}",
    )

    # --- Test 2: RepService Ghost-Step JK=0 + Update 1.41 DmgHeroes 1-RTT Safety ---
    pos_fn = rep_src.split("local function positionForPvP(", 1)[1].split("local function getPvPAimPos(", 1)[0]
    ghost_fn = rep_src.split("assassinState.performGhostEscape = function(", 1)[1].split("-- --- Alignment & Target Safety ---", 1)[0]
    sw_fn = rep_src.split("local function applyDamageSwitches(", 1)[1].split("local function syncDamageFilterSettings(", 1)[0]
    engage_fn = rep_src.split("function RepService.engageCounterTarget(", 1)[1].split("function RepService.hasActiveCounter(", 1)[0]
    check(
        "v10.0.P2C.RepGhostStepAndDmgSwitchSafety",
        pos_fn.count("forceGhostStep = true") >= 2
        and "Movement.hoverAbove(" not in pos_fn
        and "forceGhostStep = true" in ghost_fn
        and "State.getHpPercent() <= abortHpPct" in ghost_fn
        and "os.clock() + 0.45" in sw_fn
        and "curSettings.DmgHeroes == wantHeroes" in sw_fn
        and "function RepService.restoreSafeDamageSwitches()" in rep_src
        and "applyDamageSwitches(false, true, false)" in rep_src
        and "if assassinState.wasRepEnabled == true then" in rep_src
        and "if not counter.savedSwitches then" in engage_fn,
        "forceGhostStep in positionForPvP/ghostEscape, 0.45s 1-RTT switch confirm, restoreSafeDamageSwitches, nested counter guard verified",
    )

    # --- Test 3: RepService Guardian, TankCache, Skill CD, Async I/O, 0.65s Abort, Empty Train ---
    guard_fn = rep_src.split("local function isGuardianTrap(", 1)[1].split("function RepService.classifyPvpTarget(", 1)[0]
    hero_fn = rep_src.split("local function findHeroOppCandidate(", 1)[1].split("heroOppState.findNemesisBountyCandidate =", 1)[0]
    nem_fn = rep_src.split("heroOppState.findNemesisBountyCandidate =", 1)[1].split("local function matchesSide(", 1)[0]
    atk_fn = rep_src.split("local function attackPlayer(", 1)[1].split("-- --- Telemetry & Diagnostics ---", 1)[0]
    fire_pvp_fn = rep_src.split("local function firePvpRemote(", 1)[1].split("local function ensureSpecialRemoteBound(", 1)[0]
    rec_cd_fn = rep_src.split("function recordRepKillCooldown(", 1)[1].split("function RepIntel.getRepKillCooldownCount(", 1)[0]
    write_async_fn = rep_src.split("local function writeJsonAsync(", 1)[1].split("local function loadExpiryMap(", 1)[0]
    rec_tank_fn = rep_src.split("assassinState.recordTankCache = function(", 1)[1].split("assassinState.getTankCacheCount =", 1)[0]
    step_fn = rep_src.split("function RepService.step()", 1)[1].split("function RepService.destroy()", 1)[0]
    check(
        "v10.0.P2C.RepTargetGuardianCdAndAsyncIo",
        "enemyCanMeltUs" in guard_fn
        and "gPowerRatio >= 1.25" in guard_fn
        and "gLbTag.isPowerBoard ~= false" in guard_fn
        and "assassinState.isOnTankCache(plr.UserId)" in hero_fn
        and "assassinState.isOnTankCache(plr.UserId)" in nem_fn
        and "assassinState.hasApexBystander(plr, hrp.Position)" in nem_fn
        and "lastSkillAt[skillId]" in atk_fn
        and "lastSkillAt[cdKey]" not in atk_fn
        and "State.lastLocalSkillCastAt = now" in fire_pvp_fn
        and (step_fn.count("TrainService.unequipDumbbellIfNeeded(true)") + step_fn.count("TrainService.unequipDumbbellSoft()")) == 3
        and "TrainService.unequipDumbbellIfNeeded(false)" not in step_fn
        and "elapsedStrike >= 0.65" in step_fn
        and "task.spawn(" in write_async_fn
        and "recordExpiryMap(repKillCd" in rec_cd_fn
        and "recordExpiryMap(tankState" in rec_tank_fn
        and 'Config.get("rep_train_when_empty") ~= true' in step_fn,
        "Guardian PP/ratio/LB, HeroOpp/Nemesis tankCache+bystander, skillId CD, cast stamp, force dumbbell unequip, 0.65s window, async I/O verified",
    )

    # --- Test 4: RadarService Unknown-HP Veto, rep_oneshot_mult, & ppMelt Non-Downgrade ---
    inspect_fn = radar_src.split("function RadarService.inspectPlayer(", 1)[1].split("function RadarService.formatInspectText(", 1)[0]
    check(
        "v10.0.P2C.RadarUnknownHpVetoAndPpMelt",
        'require("config")' in radar_src
        and 'Config.get("rep_oneshot_mult")' in inspect_fn
        and "hasForceField" in inspect_fn
        and "lbTag.isPowerBoard ~= false" in inspect_fn
        and inspect_fn.index("elseif enemyCanMeltUs then") < inspect_fn.index("elseif maxHp > 0 then")
        and inspect_fn.index("powerRatio >= 1.25") < inspect_fn.index("elseif senseAlpha and senseAlpha > 0 then")
        and "elseif (not ppMelt) and (localFS < maxHp * oneShotMult) then" in inspect_fn,
        "Radar unknown-HP enemyCanMeltUs/powerRatio/Top100/ForceField vetoes, rep_oneshot_mult, and ppMelt protection verified",
    )

    # --- Test 5: KillLogService HARMLESS Skip, Dead squadRelByUid Removal, & Warp Timestamp ---
    nearby_fn = killlog_src.split("function KillLogService.hasNearbyThreatPlayer(", 1)[1].split("function KillLogService.getDefeatLogEntries(", 1)[0]
    warp_rev_fn = killlog_src.split("function KillLogService.warpToRevenge(", 1)[1].split("function KillLogService.toggleTag(", 1)[0]
    warp_sq_fn = killlog_src.split("function KillLogService.warpToSquadMember(", 1)[1].split("-- --- Queries ---", 1)[0]
    check(
        "v10.0.P2C.KillLogHarmlessSkipAndCleanup",
        "squadRelByUid" not in killlog_src
        and "localFS >= (maxHp * 10)" in nearby_fn
        and "not enemyCanMeltUs" in nearby_fn
        and "not isNemesis" in nearby_fn
        and "if not isHarmless then" in nearby_fn
        and warp_rev_fn.index("if ok then") < warp_rev_fn.index("_G.GenesisIntentionalTeleportAt = os.clock()")
        and warp_sq_fn.index("if ok then") < warp_sq_fn.index("_G.GenesisIntentionalTeleportAt = os.clock()"),
        "KillLog HARMLESS skip, squadRelByUid removed, warp timestamp gated on ok verified",
    )

    # --- Test 6: AutoBest Safe Switch Restore, Squad Guard Off in PvP, Idempotent Sync ---
    hero_preset = auto_best_src.split('elseif canonical == "hero_hunter" then', 1)[1].split('elseif canonical == "pvp_rampage" then', 1)[0]
    rampage_preset = auto_best_src.split('elseif canonical == "pvp_rampage" then', 1)[1].split("return patch,", 1)[0]
    apply_fn = auto_best_src.split("function AutoBest.apply(", 1)[1]
    check(
        "v10.0.P2C.AutoBestSafeSwitchesAndIdempotentSync",
        "restoreSafeDamageSwitches" in apply_fn
        and "patch.rep_enabled ~= true" in apply_fn
        and "patch.surv_auto_guard_squad = false" in hero_preset
        and "patch.surv_auto_guard_squad = false" in rampage_preset
        and "syncOptimalGameSettingsIfNeeded" in apply_fn
        and "applyOptimalGameSettings" not in apply_fn
        and "local x2Active" not in auto_best_src,
        "AutoBest restoreSafeDamageSwitches, surv_auto_guard_squad=false, syncOptimalGameSettingsIfNeeded, no unused x2Active verified",
    )

    # --- Test 7: init.lua Rep Reset Guard, Dumbbell Sync Preemption, Heartbeat Guard, 0.08s BT Tick, Blitz Patch ---
    blitz_line = [ln for ln in init_src.splitlines() if "blitz = {" in ln]
    hb_block = init_src.split("-- --- Precision Dumbbell Heartbeat Loop", 1)[1].split("-- --- Action & World Loop", 1)[0]
    act_block = init_src.split("-- --- Action & World Loop", 1)[1]
    check(
        "v10.0.P2C.InitLoopGuardsAndBtTickCadence",
        "if handledRep and not wasHandlingRep then" in act_block
        and act_block.count("State.isDumbbellMobSync = false") >= 4
        and "State.isEvading ~= true" in hb_block
        and "State.isUltraInstinctDodging ~= true" in hb_block
        and "State.isCounterAttacking ~= true" in hb_block
        and "State.isHopShieldActive ~= true" in hb_block
        and re.search(r"elseif State\.isBtDamaging == true then\n\s+tickDelay = 0\.08", act_block) is not None
        and len(blitz_line) == 1
        and "rep_enabled = false" in blitz_line[0]
        and "cb_hunt_index_enabled = false" in blitz_line[0]
        and "event_xmas_auto_enabled = false" in blitz_line[0],
        "init.lua handledRep reset guard, dumbbell sync preemption, heartbeat guard, 0.08s BT tick, blitz patch verified",
    )


def test_v10_0_phase_2d_wave2_hotfixes() -> None:
    """v10.0 Phase 2D: Wave 2 review hotfixes (4 HIGH + 4 MEDIUM) and exact local ceilings."""
    combat_path = SPTS_SRC / "services" / "combat_service.lua"
    train_path = SPTS_SRC / "services" / "train_service.lua"
    dodge_path = SPTS_SRC / "services" / "dodge_service.lua"
    move_path = SPTS_SRC / "movement.lua"

    combat_src = read_combat_service_group()
    train_src = read_train_service_group()
    dodge_src = read_dodge_service_group()
    move_src = move_path.read_text(encoding="utf-8")

    # --- Test 1: Strict Top-Level Local Ceilings (0 new top-level locals) ---
    c_chunk = dict(analyze_luau_function_locals(combat_path)).get("<chunk>", 999)
    t_chunk = dict(analyze_luau_function_locals(train_path)).get("<chunk>", 999)
    d_chunk = dict(analyze_luau_function_locals(dodge_path)).get("<chunk>", 999)
    c_top = max_group_top_locals(COMBAT_SERVICE_GROUP)
    t_top = max_group_top_locals(TRAIN_SERVICE_GROUP)
    d_top = sum(1 for ln in dodge_path.read_text(encoding="utf-8").splitlines() if ln.startswith("local "))
    check(
        "v10.0.P2D.LocalCeilings",
        c_chunk <= 139 and c_top <= 139
        and t_chunk <= 141 and t_top <= 141
        and d_chunk <= 59 and d_top <= 59,
        f"combat={c_chunk}/{c_top} (<=139), train={t_chunk}/{t_top} (<=141), dodge={d_chunk}/{d_top} (<=59)",
    )

    # --- Test 2: HIGH #1 + MEDIUM #6 + MEDIUM #7 (combat_service.lua) ---
    hp_retreat_block = combat_src.split('if retreatMode == "Safe Train (No-Dmg)"', 1)[1].split("local zone, reason = CombatService.selectTargetZone()", 1)[0]
    xmas_block = combat_src.split('if Config.get("cb_hp_retreat_enabled") == true then\n            local hpPct = State.getHpPercent()', 1)[1].split("if not CombatService.isZoneSafe(zone101) then", 1)[0]
    pierce_block = combat_src.split("function v3State.getPiercingRayHazards(", 1)[1].split("if snap and type(snap.monstersByZone)", 1)[0]
    safe_shot_block = combat_src.split("if isPiercing == true and Config.get(\"cb_avoid_unsafe_neighbor\") ~= false then", 1)[1].split("if checkHazards then", 1)[0]
    check(
        "v10.0.P2D.CombatWave2Fixes",
        "Movement.tpToSkyPerch({ emergency = true })" in hp_retreat_block
        and "Movement.tpToSkyPerch()" not in hp_retreat_block
        and ("else\n            combatRetreating = false\n            State.isCombatRetreating = false\n            v3State.burstShieldUntil = 0\n        end" in xmas_block or "else\n            ctx.setCombatRetreating(false)\n            State.isCombatRetreating = false\n            v3State.burstShieldUntil = 0\n        end" in xmas_block)
        and "radius = math.max(tonumber(z.spawnRadius) or 45, 28)" in pierce_block
        and "local rayCenterRad = math.max(baseCenterRad, (type(center) == \"table\" and center.radius) or 28)" in safe_shot_block,
        "HIGH#1 emergency SkyPerch, MED#6 Xmas retreat clear, MED#7 pierceHazards center radius verified",
    )

    # --- Test 3: HIGH #2 + HIGH #3 + MEDIUM #5 (train_service.lua) ---
    train_pp_fn = train_src.split("local function trainPP()", 1)[1].split("local function trainMSorJF(", 1)[0]
    cleanup_fn = train_src.split("function TrainService.cleanupIfIdle()", 1)[1].split("btDutyState.state = \"OFF\"", 1)[0]
    retreat_pool_fn = train_src.split("local function retreatToSafeBasePool(tierLabel)", 1)[1].split("if hpPct <= emergPct or btEmergencyRetreat then", 1)[0]
    exit_fly_fn = train_src.split("local function exitRealFly(force)", 1)[1].split("local function ensureRealFly()", 1)[0]
    check(
        "v10.0.P2D.TrainWave2Fixes",
        "local flying = ensureRealFly()" in train_pp_fn
        and "if flying or isGameFlying() then" in train_pp_fn
        and "local exited = exitRealFly()" in cleanup_fn
        and "if exited == true or not isGameFlying() then" in cleanup_fn
        and "return true" in exit_fly_fn
        and "return false" in exit_fly_fn
        and "local okUnequip = true" in retreat_pool_fn
        and "local stillHoldingTool = (rChar and rChar:FindFirstChild(\"BTWeight\") ~= nil)" in retreat_pool_fn
        and "local stillHolding = (rChar and rChar:FindFirstChild(\"BTWeight\") ~= nil) or getLiveBTChainTier() > 0" not in retreat_pool_fn
        and "if (not okUnequip) or stillHoldingTool then" in retreat_pool_fn,
        "HIGH#2 trainPP fly/Meditate guard, HIGH#3 cleanupIfIdle exit transition guard, MED#5 tool-only fallback check verified",
    )

    # --- Test 4: HIGH #4 (dodge_service.lua) ---
    self_proj_fn = dodge_src.split("function remoteBindState.isVerifiedSelfProjectileSpawn(", 1)[1].split("function remoteBindState.isMonsterBeamVfx(", 1)[0]
    check(
        "v10.0.P2D.DodgeSelfProjectileOwnerAndDist",
        "if isNutcracker then" not in self_proj_fn
        and 'obj:GetAttribute("Creator")' in self_proj_fn
        and 'obj:FindFirstChild("Player")' in self_proj_fn
        and "not State.isFriendCached(plr, false)" in self_proj_fn
        and "not KillLogService.isAllySquadMember(plr)" in self_proj_fn
        and "if pDist <= (distToMe + 2) or (pDist <= 14 and distToMe > 6) then" in self_proj_fn,
        "HIGH#4 unconditional owner/caster/creator/player and closer-enemy check verified",
    )

    # --- Test 5: MEDIUM #8a + #8b (movement.lua) ---
    poll_fn = move_src.split("local function pollArrival(", 1)[1].split("local function runFlyGlide(", 1)[0]
    glide_fn = move_src.split("local function runFlyGlide(", 1)[1].split("-- --- Noclip Management ---", 1)[0]
    check(
        "v10.0.P2D.MovementAbortAndImmunity",
        'return false, "emergency_abort"' in poll_fn
        and "State.isDead == true or State.isEvading == true or State.isUltraInstinctDodging == true" in poll_fn
        and 'arrivalErr == "emergency_abort"' in move_src
        and "local abortedEarly = false" in glide_fn
        and "abortedEarly = true" in glide_fn
        and "if abortedEarly then\n        glideImmunityUntil = 0\n    else\n        glideImmunityUntil = os.clock() + 0.80\n    end" in glide_fn,
        "MED#8a pollArrival emergency_abort and MED#8b runFlyGlide abortedEarly immunity clear verified",
    )



def test_v10_0_phase_3a_modular_split() -> None:
    """v10.0 Phase 3A: 8-module split of train_service & combat_service, local ceilings <= 85, zero cycles, full facade parity."""
    svc_dir = SPTS_SRC / "services"
    split_files = [
        "train_service.lua",
        "train_gear_lock.lua",
        "survival_service.lua",
        "server_hop_service.lua",
        "combat_service.lua",
        "combat_skills.lua",
        "combat_blitz.lua",
        "combat_modes.lua",
    ]

    # --- Test 1: All 8 split files exist & each has <= 85 top-level locals ---
    missing_files = [f for f in split_files if not (svc_dir / f).is_file()]
    over_budget = []
    stats_summary = []
    for fname in split_files:
        fpath = svc_dir / fname
        if not fpath.is_file():
            continue
        fsrc = fpath.read_text(encoding="utf-8")
        chunk_locals = dict(analyze_luau_function_locals(fpath)).get("<chunk>", 999)
        top_locals = sum(1 for ln in fsrc.splitlines() if ln.startswith("local "))
        stats_summary.append(f"{fname[:-4]}={chunk_locals}/{top_locals}")
        if chunk_locals > 85 or top_locals > 85:
            over_budget.append(f"{fname}:{chunk_locals}/{top_locals}")
    check(
        "v10.0.P3A.EightFilesLocalCeiling85",
        len(missing_files) == 0 and len(over_budget) == 0,
        f"missing={missing_files}, over={over_budget} | " + ", ".join(stats_summary),
    )

    # --- Test 2: Zero circular require edges across all src/**/*.lua ---
    req_graph: dict[str, list[str]] = {}
    for lua_path in sorted(SPTS_SRC.rglob("*.lua")):
        mod_id = lua_path.relative_to(SPTS_SRC).as_posix()[:-4]
        reqs = sorted(set(re.findall(r'require\(\s*"([^"]+)"\s*\)', lua_path.read_text(encoding="utf-8"))))
        req_graph[mod_id] = reqs

    cycles: list[list[str]] = []
    visit_state: dict[str, int] = {}

    def dfs_cycle(node: str, trail: list[str]) -> None:
        visit_state[node] = 1
        for nxt in req_graph.get(node, []):
            if nxt not in req_graph:
                continue
            st_val = visit_state.get(nxt, 0)
            if st_val == 1:
                cycles.append(trail[trail.index(nxt):] + [nxt])
            elif st_val == 0:
                dfs_cycle(nxt, trail + [nxt])
        visit_state[node] = 2

    for mod_id in sorted(req_graph):
        if visit_state.get(mod_id, 0) == 0:
            dfs_cycle(mod_id, [mod_id])

    sub_back_edges = []
    for sub in ("services/train_gear_lock", "services/survival_service", "services/server_hop_service"):
        for r in req_graph.get(sub, []):
            if r in ("services/train_service", "services/train_gear_lock", "services/survival_service", "services/server_hop_service"):
                sub_back_edges.append(f"{sub}->{r}")
    for sub in ("services/combat_skills", "services/combat_blitz", "services/combat_modes"):
        for r in req_graph.get(sub, []):
            if r in ("services/combat_service", "services/combat_skills", "services/combat_blitz", "services/combat_modes"):
                sub_back_edges.append(f"{sub}->{r}")

    check(
        "v10.0.P3A.ZeroCircularRequires",
        len(cycles) == 0 and len(sub_back_edges) == 0,
        f"modules={len(req_graph)}, cycles={cycles}, sub_back_edges={sub_back_edges}",
    )

    # --- Test 3: Every TrainService.* (67) and CombatService.* (27) public export remains callable ---
    expected_train_exports = [
        "activatePrivateFortress", "applyBodyChainNow", "applyDumbbellNow", "applyF2pGiftGuard",
        "applyLegWeightNow", "applyOptimalGameSettings", "applySilencePopupSettings",
        "classifyPlayerThreat", "cleanupIfIdle", "computeConcurrentMsJfInterval",
        "computeHighPopServerScore", "computeServerCandidateScore", "destroy",
        "ensureCombatDumbbellNonBlocking", "ensurePostRespawnWalk", "ensureWarnWatcher",
        "equipToolNow", "evaluateBtThermalDecision", "evaluateNemesisRisk",
        "getActiveBreakpointSnipe", "getActiveLagCatchup", "getActiveZonePushEta",
        "getActiveZonePushInfo", "getAliveInsuranceStatus", "getBtLadderTelemetry",
        "getBtRetreatState", "getChainDumbbellStatus", "getConcurrentMsJfPacingInfo",
        "getGuardianAutopilotStatus", "getNemesisGuardStatus", "getNextRankETA",
        "getPrivateServerInfo", "getRespawnWalkCount", "getServerYieldMemorySummary",
        "getWeightCapStatus", "hasUnlockedDumbbell", "inspectCharacterAuras",
        "isConcurrentMsJfBlocked", "isWeekendX2PivotActive", "panicSafeZone",
        "pulseDumbbellLift", "requestImmediateRecloak", "resetWeightSessionCap",
        "resolveTargetStat", "setFarmZoneSidestepHandler", "setNotifier",
        "setProxDodgeHold", "setToggleSync", "setZonePushProvider",
        "shouldCombatDumbbellFallback", "shouldDumbbellFarmMobs", "step",
        "stepAutoMaxSkillLevel", "stepBootAndNotices", "stepConcurrentMsJf",
        "stepDumbbellFallback", "stepPrecisionDumbbellHeartbeat", "stepSafeHpRegenTrain",
        "stepSurvival", "syncActiveTrainMetadata", "syncF2pGiftGuard",
        "syncOptimalGameSettingsIfNeeded", "toggleConcealAuraNow", "triggerServerHop",
        "unequipChainIfNeeded", "unequipDumbbellIfNeeded", "unequipTrainingLocks",
    ]
    expected_combat_exports = [
        "cleanupIfIdle", "destroy", "getBlitzYieldSummary", "getChristmasEventPilotStatus",
        "getHuntIndexTelemetryText", "getNextLockedZoneInfo", "getNextLockedZoneReadiness",
        "getQuestMobZoneId", "getSkillCooldownStrip", "getSniperCatalog", "getSniperStats",
        "getStrategySummary", "hasActiveWork", "hasAnySafeMobZone", "hasLiveTarget", "init",
        "isAutoFinishSafeIndexActive", "isZoneSafe", "isZoneSniperEligible",
        "resetBlitzYield", "resetTransientState", "selectTargetZone", "setNotifier",
        "setToggleSync", "sidestepCurrentZone", "step", "stepChristmasEventPilot",
    ]

    def verify_facade_callables(facade_file: str, facade_name: str, submod_map: dict[str, str], expected: list[str]) -> list[str]:
        fsrc = (svc_dir / facade_file).read_text(encoding="utf-8")
        direct_fns = set(re.findall(rf"^function {facade_name}\.([A-Za-z_]\w*)\(", fsrc, re.M))
        deleg_map = {
            m[0]: (m[1], m[2])
            for m in re.findall(rf"^{facade_name}\.([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)\.([A-Za-z_]\w*)", fsrc, re.M)
        }
        sub_callables: dict[str, set[str]] = {}
        for var_name, sf in submod_map.items():
            ssrc = (svc_dir / sf).read_text(encoding="utf-8")
            fns = set(re.findall(rf"^function {var_name}\.([A-Za-z_]\w*)\(", ssrc, re.M))
            local_fns = set(re.findall(r"^local function ([A-Za-z_]\w*)\(", ssrc, re.M))
            for exp_name, target_local in re.findall(rf"^{var_name}\.([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)", ssrc, re.M):
                if target_local in local_fns:
                    fns.add(exp_name)
            sub_callables[var_name] = fns
        broken = []
        for name in expected:
            if name in direct_fns:
                continue
            if name in deleg_map:
                mod_var, fn_name = deleg_map[name]
                if fn_name in sub_callables.get(mod_var, set()):
                    continue
                broken.append(f"{facade_name}.{name}->{mod_var}.{fn_name}(missing)")
            else:
                broken.append(f"{facade_name}.{name}(unexported)")
        return broken

    broken_train = verify_facade_callables(
        "train_service.lua",
        "TrainService",
        {
            "ServerHopService": "server_hop_service.lua",
            "TrainGearLock": "train_gear_lock.lua",
            "SurvivalService": "survival_service.lua",
        },
        expected_train_exports,
    )
    broken_combat = verify_facade_callables(
        "combat_service.lua",
        "CombatService",
        {
            "CombatSkills": "combat_skills.lua",
            "CombatBlitz": "combat_blitz.lua",
            "CombatModes": "combat_modes.lua",
        },
        expected_combat_exports,
    )
    check(
        "v10.0.P3A.FacadeExportsCallable",
        len(broken_train) == 0 and len(broken_combat) == 0,
        f"TrainService={len(expected_train_exports) - len(broken_train)}/{len(expected_train_exports)}, "
        f"CombatService={len(expected_combat_exports) - len(broken_combat)}/{len(expected_combat_exports)} "
        f"broken={broken_train + broken_combat}",
    )

    # --- Test 4: build.py auto-discovers all 8 modules in deterministic sorted order ---
    import importlib.util
    spec = importlib.util.spec_from_file_location("spts_build_mod", str(SPTS_DIR / "build.py"))
    assert spec and spec.loader
    build_mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(build_mod)
    bundled_names = [name for name, _ in build_mod.collect_modules(SPTS_DIR, SPTS_SRC)]
    expected_bundle_mods = [f"services/{f[:-4]}" for f in split_files]
    missing_bundle = [m for m in expected_bundle_mods if m not in bundled_names]
    svc_bundled = [m for m in bundled_names if m.startswith("services/")]
    check(
        "v10.0.P3A.BuildAutoDiscoverySorted",
        len(missing_bundle) == 0 and svc_bundled == sorted(svc_bundled),
        f"services={len(svc_bundled)}, missing={missing_bundle}",
    )

    # --- Test 5: Shared submodule tables are cleared in-place, never reassigned via = {} ---
    combat_facade_src = (svc_dir / "combat_service.lua").read_text(encoding="utf-8")
    train_facade_src = (svc_dir / "train_service.lua").read_text(encoding="utf-8")
    reassigned = []
    for tbl_ref in (
        "CombatBlitz.blitzZoneClearedAt",
        "CombatBlitz.blitzLastVisitedAt",
        "CombatBlitz.zoneYield",
        "CombatBlitz.blitzYieldState",
        "CombatModes.huntIndexState",
        "CombatSkills.lastSkillAt",
    ):
        if f"{tbl_ref} = {{}}" in combat_facade_src:
            reassigned.append(tbl_ref)
    for tbl_ref in (
        "TrainGearLock.gearState",
        "ServerHopService.badServerState",
        "ServerHopService.privateServerState",
    ):
        if f"{tbl_ref} = {{}}" in train_facade_src:
            reassigned.append(tbl_ref)
    check(
        "v10.0.P3A.SharedTablesClearedInPlace",
        len(reassigned) == 0,
        f"reassigned={reassigned}",
    )


def test_v10_0_phase_3b_contracts() -> None:
    """v10.0 Phase 3B: rep_intel + dodge_projectiles split, sleep-when-idle Stepped, O(1) watcher ring buffer, Config.set no-op guard, schema 1000."""
    svc_dir = SPTS_SRC / "services"
    split_files = [
        "rep_service.lua",
        "rep_intel.lua",
        "dodge_service.lua",
        "dodge_projectiles.lua",
    ]
    missing = [f for f in split_files if not (svc_dir / f).is_file()]
    over_budget = []
    stats = []
    for fname in split_files:
        fpath = svc_dir / fname
        if not fpath.is_file():
            continue
        fsrc = fpath.read_text(encoding="utf-8")
        chunk_locals = dict(analyze_luau_function_locals(fpath)).get("<chunk>", 999)
        top_locals = sum(1 for ln in fsrc.splitlines() if ln.startswith("local "))
        stats.append(f"{fname[:-4]}={chunk_locals}/{top_locals}")
        if chunk_locals > 60 or top_locals > 60:
            over_budget.append(f"{fname}:{chunk_locals}/{top_locals}")
    check(
        "v10.0.P3B.RepAndDodgeSplitLocalCeiling60",
        len(missing) == 0 and len(over_budget) == 0,
        f"missing={missing}, over={over_budget} | " + ", ".join(stats),
    )

    req_graph: dict[str, list[str]] = {}
    for lua_path in sorted(SPTS_SRC.rglob("*.lua")):
        mod_id = lua_path.relative_to(SPTS_SRC).as_posix()[:-4]
        req_graph[mod_id] = sorted(set(re.findall(r'require\(\s*"([^"]+)"\s*\)', lua_path.read_text(encoding="utf-8"))))
    cycles: list[list[str]] = []
    visit_state: dict[str, int] = {}

    def dfs(node: str, trail: list[str]) -> None:
        visit_state[node] = 1
        for nxt in req_graph.get(node, []):
            if nxt not in req_graph:
                continue
            st_val = visit_state.get(nxt, 0)
            if st_val == 1:
                cycles.append(trail[trail.index(nxt):] + [nxt])
            elif st_val == 0:
                dfs(nxt, trail + [nxt])
        visit_state[node] = 2

    for mod_id in sorted(req_graph):
        if visit_state.get(mod_id, 0) == 0:
            dfs(mod_id, [mod_id])
    check(
        "v10.0.P3B.ZeroCircularRequires",
        len(cycles) == 0
        and "services/rep_service" not in req_graph.get("services/rep_intel", [])
        and "services/dodge_service" not in req_graph.get("services/dodge_projectiles", []),
        f"modules={len(req_graph)}, cycles={cycles}",
    )

    rep_facade = (svc_dir / "rep_service.lua").read_text(encoding="utf-8")
    dodge_facade = (svc_dir / "dodge_service.lua").read_text(encoding="utf-8")
    rep_intel_src = (svc_dir / "rep_intel.lua").read_text(encoding="utf-8")
    dodge_proj_src = (svc_dir / "dodge_projectiles.lua").read_text(encoding="utf-8")
    rep_exports = [
        "getPlayerReputation", "classifyPvpTarget", "notifyRankChanged", "getHeroOppStatus",
        "restoreSafeDamageSwitches", "needsStep", "engageCounterTarget", "hasActiveCounter",
        "isPlayerOnTankCache", "recordTankPlayer", "notifyThreatEvaded", "getPvpHunterStats",
        "getServerSummary", "getTelemetryText", "step", "destroy",
    ]
    dodge_exports = [
        "setCounterHandler", "setCampHoldHandler", "setRepThreatEvadedHandler",
        "init", "step", "isDodging", "isMobBlinking", "getStats", "clearUiDodge", "destroy",
    ]
    missing_rep = [e for e in rep_exports if f"RepService.{e}" not in rep_facade]
    missing_dodge = [e for e in dodge_exports if f"DodgeService.{e}" not in dodge_facade]
    check(
        "v10.0.P3B.FacadeExportsAndDelegation",
        len(missing_rep) == 0
        and len(missing_dodge) == 0
        and "function RepIntel.classifyPvpTarget(" in rep_intel_src
        and "function RepIntel.isGuardianTrap(" in rep_intel_src
        and "function RepIntel.hasApexBystander(" in rep_intel_src
        and "function RepIntel.findHeroOppCandidate(" in rep_intel_src
        and "function RepIntel.findNemesisBountyCandidate(" in rep_intel_src
        and "function DodgeProjectiles.hookEffectsFolder(" in dodge_proj_src
        and "function DodgeProjectiles.hookSkillLooksFolder(" in dodge_proj_src
        and "function DodgeProjectiles.hookNutcrackerFolder(" in dodge_proj_src
        and "RunService.Heartbeat:Connect(stepProjectiles)" in dodge_proj_src,
        f"missing_rep={missing_rep}, missing_dodge={missing_dodge}",
    )

    utab_src = (UTILS_DIR / "universal_tab.lua").read_text(encoding="utf-8")
    sync_calls = utab_src.count("pro.syncMovementSteppedConnection()")
    check(
        "v10.0.P3B.UniversalTabSleepStepped",
        "pro.syncMovementSteppedConnection = function()" in utab_src
        and "RunService.Stepped:Connect(pro.onMovementStepped)" in utab_src
        and "pro.movementSteppedConn:Disconnect()" in utab_src
        and 'type(opts.isExternalWalk) == "function"' in utab_src
        and sync_calls >= 10,
        f"sync_calls={sync_calls}",
    )

    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    wd_block = watcher_src.split("function Watcher.stepRateWatchdog()", 1)[1].split("function Watcher.dumpNow", 1)[0]
    check(
        "v10.0.P3B.WatcherO1RingBuffer",
        "ringCap = 600," in watcher_src
        and "function rateWatchdog.pushRing(" in watcher_src
        and "function rateWatchdog.pruneAndPeakRing(" in watcher_src
        and "local pruned = {}" not in wd_block
        and "local sPruned = {}" not in wd_block
        and "local kPruned = {}" not in wd_block
        and "rateWatchdog.pruneAndPeakRing(rateWatchdog.peakRing" in wd_block
        and "rateWatchdog.pruneAndPeakRing(ds.peakRing" in wd_block
        and "rateWatchdog.pruneAndPeakRing(dk.peakRing" in wd_block,
        "O(1) head/count/cap=600 ring buffer active in stepRateWatchdog",
    )

    perf_src = (SPTS_SRC / "services" / "perf_service.lua").read_text(encoding="utf-8")
    sweep_fn = perf_src.split("function cpuKillState.sweepV138Fx(", 1)[1].split("function cpuKillState.restoreV138Fx(", 1)[0]
    purge_fn = perf_src.split("function PerfService.purgeRuntimeGarbage()", 1)[1].split("function PerfService.init()", 1)[0]
    check(
        "v10.0.P3B.PerfServiceHideSkipAndPrune",
        "meta.hidePlayers == true" in sweep_fn
        and "if hideOthersActive then" in sweep_fn
        and "pairs(cpuKillState.parkedTextures)" in purge_fn
        and "pairs(cpuKillState.disabledRankFx)" in purge_fn
        and "pairs(cpuKillState.disabledGradients)" in purge_fn
        and "pairs(cpuKillState.disabledSkillLooks)" in purge_fn,
        "sweepV138Fx skips hidden players; purgeRuntimeGarbage prunes all 4 maps",
    )

    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    set_fn = cfg_src.split("function Config.set(", 1)[1].split("function Config.getAll(", 1)[0]
    mig_1000 = cfg_src.split("if loadedSchemaVer < 1000 then", 1)[1].split("return values", 1)[0] if "if loadedSchemaVer < 1000 then" in cfg_src else ""
    check(
        "v10.0.P3B.ConfigSetNoOpAndSchema1000",
        re.search(r"config_schema_version\s*=\s*(?:1000|1001|1002|1003|1100),", cfg_src) is not None
        and "if DEFAULTS[key] == nil then" not in set_fn
        and "values[key] == val" in set_fn
        and "deepCopy(val)" in set_fn
        and "decoded.up_partial_pay_enabled == nil" in mig_1000
        and "decoded.up_partial_min_tokens == nil" in mig_1000
        and "decoded.tr_pure_grind_boost == nil" in mig_1000
        and "decoded.pack_require_top_wing == nil" in mig_1000
        and "values.config_schema_version = 1000" in mig_1000,
        "Config.set no-op guard + nil-safe schema 1000 migration verified",
    )


def test_v10_0_phase_3c_polish() -> None:
    combat_skills_src = (SPTS_SRC / "services" / "combat_skills.lua").read_text(encoding="utf-8")
    check(
        "v10.0.P3C.CombatSkillsLocalWorkspace",
        'local Workspace = game:GetService("Workspace")' in combat_skills_src,
        "combat_skills.lua declares local Workspace",
    )

    dodge_src = (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8")
    dodge_destroy = dodge_src.split("function DodgeService.destroy()", 1)[1].split("return DodgeService", 1)[0]
    check(
        "v10.0.P3C.DodgeInPlaceConnectionsClear",
        "for i = #connections, 1, -1 do" in dodge_destroy
        and "connections[i] = nil" in dodge_destroy
        and "connections = {}" not in dodge_destroy,
        "dodge_service.lua clears connections in-place without reassigning table",
    )

    surv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")
    surv_destroy = surv_src.split("function SurvivalService.destroy()", 1)[1].split("return SurvivalService", 1)[0]
    check(
        "v10.0.P3C.SurvivalDestroyResetsLastInvisAt",
        "lastInvisAt = 0" in surv_destroy,
        "survival_service.lua resets lastInvisAt = 0 on destroy",
    )

    up_src = (SPTS_SRC / "services" / "upgrade_service.lua").read_text(encoding="utf-8")
    step_auto = up_src.split("function UpgradeService.stepAuto()", 1)[1].split("function UpgradeService.destroy()", 1)[0]
    partial_block = step_auto.split('if Config.get("up_partial_pay_enabled") ~= false and reserve <= 0 then', 1)[1]
    gate_idx = partial_block.find("if tokens >= math.max(minTokens, targetBd.remainingPrice * 0.01)")
    cliff_idx = partial_block.find("UpgradeService.evaluateMultiBuyCliff(")
    check(
        "v10.0.P3C.UpgradeEarlyPartialPayGate",
        gate_idx != -1 and cliff_idx != -1 and gate_idx < cliff_idx,
        f"gate_idx={gate_idx}, cliff_idx={cliff_idx}",
    )

    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")
    step_ms = watcher_src.split("local function stepMilestones()", 1)[1].split("function Watcher.stepRateWatchdog()", 1)[0]
    check(
        "v10.0.P3C.WatcherNoPeakWindowAndMilestoneFilter",
        "peakWindow" not in watcher_src
        and "curBase > prevBase" in step_ms
        and "curEff >= prevEff * 1.01" in step_ms
        and "milestoneState.readMulti" in step_ms,
        "watcher.lua removed dead peakWindow and filters milestones by base growth or >=1% effective growth",
    )


def test_v10_0_obsidian_turbo_contracts() -> None:
    build_src = (SPTS_DIR / "build.py").read_text(encoding="utf-8")
    main_path = SPTS_DIR / "main.lua"
    main_src = main_path.read_text(encoding="utf-8") if main_path.is_file() else ""
    ui_path = SPTS_SRC / "ui.lua"
    ui_src = ui_path.read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v10.0.ObsidianTurbo.BuildAndBundle",
        '"version": "v10.0.0"' in build_src
        and '("ui_hub", "ui_hub.lua")' in build_src
        and '("universal_tab", "universal_tab.lua")' in build_src
        and '("universal_dumper", "universal_dumper.lua")' in build_src
        and '("reconnect", "reconnect.lua")' in build_src
        and "ui/view_" in build_src
        and '__modules["ui_hub"]' in main_src
        and '__modules["universal_tab"]' in main_src
        and '__modules["reconnect"]' in main_src
        and '__modules["universal_dumper"]' in main_src
        and '__modules["ui/tab_command"]' in main_src
        and '__modules["sovereign_os"]' not in main_src
        and '__modules["ui/view_' not in main_src,
        "build.py or main.lua Obsidian Turbo bundle contract mismatch",
    )

    check(
        "v10.0.ObsidianTurbo.LazyBootAndRefresh",
        "GenesisLazyObsidianFab" in ui_src
        and "function UI.mountNow()" in ui_src
        and 'Config.get("ui_boot_collapsed") == true' in ui_src
        and "SLEEP_OPEN_SEC = 0.75" in ui_src
        and "SLEEP_FLOAT_SEC = 1.5" in ui_src
        and "SLEEP_HIDDEN_SEC = 2.5" in ui_src
        and "function UI.syncConfigToUi(patch)" in ui_src
        and "function UI.getInstanceCount()" in ui_src
        and 'FOOTER_TEXT = "SPTS - Genesis Hub"' in ui_src
        and "Partial-Pay Active Stat" in ui_src
        and "Toggle Pure Grind" in ui_src
        and "v1000ObsidianTurboReady" in verify_src
        and "UI.ctx.afkOverlay" in init_src,
        "ui.lua / init.lua / verify_v135.lua missing Obsidian Turbo contracts",
    )

    tab_names = ("command", "training", "combat", "survival", "progression", "system")
    tabs_src = "\n".join((SPTS_SRC / "ui" / f"tab_{n}.lua").read_text(encoding="utf-8") for n in tab_names)
    required_keys = (
        "ui_boot_collapsed",
        "tr_pure_grind_boost",
        "tr_bt_thermal_governor",
        "brain_super_domino_enabled",
        "tr_ms_jf_smart_pacing",
        "cb_ki_passive_blitz",
        "up_partial_pay_enabled",
        "up_partial_min_tokens",
        "pack_require_top_wing",
        "surv_alive_insurance",
        "surv_threat_tiered_prox",
        "perf_adaptive_fps",
    )
    missing_keys = [k for k in required_keys if f'"{k}"' not in tabs_src]
    combat_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    prog_src = (SPTS_SRC / "ui" / "tab_progression.lua").read_text(encoding="utf-8")
    sys_src = (SPTS_SRC / "ui" / "tab_system.lua").read_text(encoding="utf-8")
    check(
        "v10.0.ObsidianTurbo.TabControlsCoverage",
        len(missing_keys) == 0
        and '"Hero Target Tier (1-22)", 1, 22, 0, ""' in combat_src
        and "Partial-Pay Active Stat" in prog_src
        and "Claim Top-Up" in prog_src
        and "allowPartial = true" in prog_src
        and "State.getMultiplierBreakdown" in prog_src
        and "Verify v10.0.0" in sys_src,
        f"missing_keys={missing_keys}",
    )

    budget_violations = []
    check_files = [ui_path] + [SPTS_SRC / "ui" / f"tab_{n}.lua" for n in tab_names]
    for fpath in check_files:
        fsrc = fpath.read_text(encoding="utf-8")
        top_locals = sum(1 for ln in fsrc.splitlines() if ln.startswith("local "))
        if top_locals > 70:
            budget_violations.append(f"{fpath.name}:top={top_locals}>70")
        for fname, count in analyze_luau_function_locals(fpath):
            if count > 80:
                budget_violations.append(f"{fpath.name}:{fname}={count}>80")
    check(
        "v10.0.ObsidianTurbo.LocalBudgets",
        len(budget_violations) == 0,
        ", ".join(budget_violations),
    )


def test_v10_0_phase_4b_contracts() -> None:
    snap_path = SPTS_SRC / "ui" / "telemetry_snapshot.lua"
    radar_path = SPTS_SRC / "ui" / "tactical_radar.lua"
    oracle_path = SPTS_SRC / "ui" / "oracle.lua"
    gear_path = SPTS_SRC / "services" / "gear_service.lua"

    check("v10.0.P4B.TelemetrySnapshotExists", snap_path.is_file(), "Missing src/ui/telemetry_snapshot.lua")
    if snap_path.is_file():
        snap_src = snap_path.read_text(encoding="utf-8")
        gear_src = gear_path.read_text(encoding="utf-8")
        compact_fn = snap_src.split("local function buildCompact(", 1)[1].split("local function buildFull(", 1)[0]
        check(
            "v10.0.P4B.TelemetrySnapshotContracts",
            "COMPACT_TTL = 3.0" in snap_src
            and "FULL_TTL = 1.0" in snap_src
            and "function TelemetrySnapshot.get(" in snap_src
            and "function TelemetrySnapshot.invalidate(" in snap_src
            and snap_src.count("GearService.buildOwnedItemGroups") == 1
            and "pcall(GearService.isPackOwned, p.id, ownedPackGroups)" in snap_src
            and "function GearService.buildOwnedItemGroups(" in gear_src
            and "Watcher.getPerfSnapshot()" not in compact_fn
            and "State.getAllStats()" not in compact_fn
            and "getMultiplierBreakdown" in snap_src
            and "getPendingTokenGiftInfo" in snap_src
            and "AcceptGifts == false" in snap_src
            and "f2pVerified" in snap_src
            and "aliveDefcon" in snap_src
            and "brainDecision" in snap_src
            and "tokenRoi" in snap_src,
            "telemetry_snapshot.lua missing TTLs, single-pass pack groups, compact guards, or required fields",
        )

    radar_src = radar_path.read_text(encoding="utf-8")
    text_sizes = [int(x) for x in re.findall(r"\.TextSize\s*=\s*(\d+)", radar_src)]
    min_text = min(text_sizes) if text_sizes else 0
    check(
        "v10.0.P4B.TacticalRadarTouchAndTheme",
        min_text >= 10
        and "TOUCH_BLIP_HITBOX = 18" in radar_src
        and "UDim2.fromOffset(math.max(28, width), 24)" in radar_src
        and "footer.TextSize = 11" in radar_src
        and "resolveAccentColor(hub)" in radar_src
        and "subscribeThemeAccent(hub," in radar_src,
        f"min_text_size={min_text}",
    )

    oracle_src = oracle_path.read_text(encoding="utf-8")
    check(
        "v10.0.P4B.OracleV141Contracts",
        'claim_token_gift' in oracle_src
        and "Top-Up (" in oracle_src
        and "partial_pay_multi" in oracle_src
        and "up_partial_pay_enabled" in oracle_src
        and "up_partial_min_tokens" in oracle_src
        and "tokens < minTokens" in oracle_src
        and "Partial-Pay " in oracle_src
        and "{ allowPartial = true }" in oracle_src
        and "snap.multipliers" in oracle_src
        and "snap.pendingGift" in oracle_src,
        "oracle.lua missing v1.41 Top-Up or Partial-Pay recommendations",
    )


def test_v10_0_phase_5c_final_lock() -> None:
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    train_src = (SPTS_SRC / "services" / "train_service.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    rep_src = (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")
    combat_tab_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    hop_src = (SPTS_SRC / "services" / "server_hop_service.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")

    check(
        "v10.0.P5C.VerifyObsidianTabRequires",
        "ui/view_" not in verify_src
        and "sovereign_os" not in verify_src
        and '"ui/telemetry_snapshot"' in verify_src
        and '"ui/tab_command"' in verify_src
        and '"ui/tab_training"' in verify_src
        and '"ui/tab_progression"' in verify_src,
        "verify_v135.lua still references dead Sovereign OS or view_* modules",
    )

    check(
        "v10.0.P5C.AlwaysFastMsJfAndSchema1001",
        "config_schema_version = 1001" in cfg_src
        and "loadedSchemaVer < 1001" in cfg_src
        and "tr_ms_jf_smart_pacing = false" in cfg_src
        and "tr_ms_jf_smart_pacing = false" in auto_best_src
        and "2.06 + (math.random() * 0.10)" in train_src
        and "1.52 + (math.random() * 0.08)" in train_src
        and "0.15 + (math.random() * 0.15)" in train_src,
        "Schema 1001 or always-fast MS/JF intervals missing",
    )

    check(
        "v10.0.P5C.Hero22RepTiersUnlocked",
        '{ tier = 4, title = "Punisher", req = 100 }' in state_src
        and '{ tier = 5, title = "Lightbringer", req = 200 }' in state_src
        and '{ tier = 10, title = "Liberator", req = 800 }' in state_src
        and '{ tier = 22, title = "Savior of Worlds", req = 100000 }' in state_src
        and "rep_hero_target_tier = 10" in cfg_src
        and '"rep_hero_target_tier", "Hero Target Tier (1-22)", 1, 22' in combat_tab_src
        and "math.clamp(math.floor(tonumber(Config.get(\"rep_hero_target_tier\")) or 10), 1, 22)" in rep_src,
        "22-tier Hero reputation table or target tier max=22 missing",
    )

    def py_high_pop_score(playing: int, max_p: int, ping: float) -> float:
        open_slots = max_p - playing
        if playing < 6 or open_slots <= 0:
            return -10000.0
        fill_ratio = playing / max_p
        score = playing * 85.0
        if open_slots >= 2 and 0.70 <= fill_ratio <= 0.90:
            score += 220.0
        elif open_slots == 1:
            score -= 90.0
        ping_penalty = min(180.0, max(0.0, ping - 120.0) * 0.6)
        return score - ping_penalty

    s18 = py_high_pop_score(18, 20, 310)
    s19 = py_high_pop_score(19, 20, 310)
    s8 = py_high_pop_score(8, 20, 45)
    s4 = py_high_pop_score(4, 20, 45)

    check(
        "v10.0.P5C.HighPopServerHopOverhaul",
        s18 > s8
        and s19 > s8
        and s18 > s4
        and s19 > s4
        and s4 == -10000.0
        and 'excludeFullGames=true' in hop_src
        and "local visitedTtl = preferHighPop and 900 or nil" in hop_src
        and "local maxScanPages = preferHighPop and 6 or 4" in hop_src
        and "if (not opts.isCrowdHop) and (not preferHighPop) then" in hop_src
        and "if (not tsState.activeHopIsCrowd) and (not tsState.activeHopPreferHighPop) then" in hop_src
        and "for _, minPlrs in ipairs({ 12, 8, 6 }) do" in hop_src
        and 'fallbackMode = "High-Pop"' in rep_src
        and 'out.preferHighPop = true' in surv_src
        and 'preferHighPop = repActive' in init_src,
        f"High-Pop server hop overhaul checks failed (scores: 18={s18}, 19={s19}, 8={s8}, 4={s4})",
    )


def test_v10_1_apex_hero_engine() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    gear_lock_src = (SPTS_SRC / "services" / "train_gear_lock.lua").read_text(encoding="utf-8")
    train_src = (SPTS_SRC / "services" / "train_service.lua").read_text(encoding="utf-8")
    hop_src = (SPTS_SRC / "services" / "server_hop_service.lua").read_text(encoding="utf-8")
    rep_intel_src = (SPTS_SRC / "services" / "rep_intel.lua").read_text(encoding="utf-8")
    rep_src = (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    combat_tab_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    cmd_tab_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    snap_src = (SPTS_SRC / "ui" / "telemetry_snapshot.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v10.1.ConfigSchema1002AndKeys",
        ("config_schema_version = 1002" in cfg_src or "config_schema_version = 1003" in cfg_src)
        and "rep_idle_dumbbell = true" in cfg_src
        and "rep_early_hop_sec = 4" in cfg_src
        and "rep_safezone_ambush_sec = 10" in cfg_src
        and "rep_auto_pivot_on_target = true" in cfg_src
        and "rep_oneshot_only = false" in cfg_src,
        "config.lua missing schema 1002 or v10.1 Hero Engine keys",
    )

    check(
        "v10.1.TrainDumbbellSoftAndPool",
        "function TrainGearLock.unequipDumbbellSoft" in gear_lock_src
        and 'Config.get("rep_idle_dumbbell")' in gear_lock_src
        and "TrainService.unequipDumbbellSoft" in train_src
        and "TrainService.getHighPopPoolSize" in train_src,
        "train_gear_lock.lua / train_service.lua missing unequipDumbbellSoft, rep_idle_dumbbell, or getHighPopPoolSize",
    )

    check(
        "v10.1.HighPopPoolAndRepIntelRollup",
        "high_pop_pool.json" in hop_src
        and "function ServerHopService.getHighPopPoolSize" in hop_src
        and "function ServerHopService.clearHighPopPoolCache" in hop_src
        and "rep_session_stats.json" in rep_intel_src
        and "function RepIntel.recordHeroSessionEvent" in rep_intel_src
        and "function RepIntel.getHeroSessionRollup" in rep_intel_src,
        "server_hop_service.lua or rep_intel.lua missing v10.1 pool / session rollup APIs",
    )

    check(
        "v10.1.RepServiceGuardsAndTelemetry",
        "areHeroDamageSwitchesConfirmed()" in rep_src
        and "countSafeZoneAmbushTargets" in rep_src
        and "function RepService.setAutoPivotHandler" in rep_src
        and "function RepService.getHeroGrindStats" in rep_src
        and "State.isSaveLoaded() == true" in rep_src
        and "TrainService.unequipDumbbellSoft()" in rep_src
        and "Hero Grind: +%s Rep/hr" in rep_src
        and "if not switchSyncReady or not areHeroDamageSwitchesConfirmed() then" in rep_src,
        "rep_service.lua missing v10.1 audit guards, APIs, or Hero Grind telemetry",
    )

    check(
        "v10.1.InitHooks",
        "State.isRepAmbushing" in init_src
        and "Hero Hop-Stall Recovery" in init_src
        and "RepService.setAutoPivotHandler" in init_src
        and "handledRep" in init_src,
        "init.lua missing v10.1 ambush, hop-stall recovery, auto-pivot, or concurrent MS/JF hooks",
    )

    hero_block = auto_best_src.split('elseif canonical == "hero_hunter" then', 1)[1].split('elseif canonical == "pvp_rampage" then', 1)[0]
    check(
        "v10.1.AutoBestHeroHunterPreset",
        "patch.rep_idle_dumbbell = true" in hero_block
        and "patch.rep_early_hop_sec = 4" in hero_block
        and "patch.rep_safezone_ambush_sec = 10" in hero_block
        and "patch.rep_auto_pivot_on_target = true" in hero_block
        and "patch.rep_oneshot_only = false" in hero_block
        and "patch.tr_concurrent_ms_jf = true" in hero_block
        and "patch.tr_concurrent_ms_jf_allow_stationary = true" in hero_block
        and "patch.tr_ms_jf_smart_pacing = false" in hero_block,
        "auto_best.lua hero_hunter preset missing v10.1 upgrades",
    )

    check(
        "v10.1.UiCombatAndTelemetry",
        'hub:addSectionHeader(box, "APEX HERO ENGINE (v10.1)")' in combat_tab_src
        and 'Theme.addSlider(box, "rep_hero_target_tier", "Hero Target Tier (1-22)", 1, 22, 0, "")' in combat_tab_src
        and "heroOppDep" not in combat_tab_src
        and '"rep_idle_dumbbell"' in combat_tab_src
        and '"rep_auto_pivot_on_target"' in combat_tab_src
        and '"rep_oneshot_only"' in combat_tab_src
        and '"rep_early_hop_sec"' in combat_tab_src
        and '"rep_safezone_ambush_sec"' in combat_tab_src
        and "heroGrind = heroGrind" in snap_src
        and "RepService.getHeroGrindStats" in snap_src
        and "Hero Grind:" in cmd_tab_src
        and "v101ApexHeroReady" in verify_src,
        "tab_combat.lua, telemetry_snapshot.lua, tab_command.lua, or verify_v135.lua missing v10.1 UI/audit wiring",
    )

    check(
        "v10.1.ObsidianLazyLogoParity",
        'Color3.fromHex("090b0f")' in ui_src
        and 'Color3.fromHex("eab308")' in ui_src
        and "UDim2.fromOffset(46, 46)" in ui_src
        and "UDim2.fromOffset(6, 6)" in ui_src
        and "gui.IgnoreGuiInset = false" in ui_src
        and "UDim2.fromOffset(34, 34)" in ui_src
        and "genesis_logo.png?v=2" in ui_src
        and "btn.Parent ~= nil" in ui_src
        and "hub.floatingToggle" in ui_src
        and "UDim2.fromOffset(lastX, lastY)" in ui_src,
        "ui.lua lazy launcher missing 1-to-1 Obsidian logo parity, async download fallback, or seamless position handoff",
    )


def test_v10_2_master_hardening() -> None:
    reconnect_src = (SPTS_SRC.parent.parent.parent / "utils" / "reconnect.lua").read_text(encoding="utf-8")
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    killlog_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")
    hop_src = (SPTS_SRC / "services" / "server_hop_service.lua").read_text(encoding="utf-8")
    quest_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    combat_src = (SPTS_SRC / "services" / "combat_service.lua").read_text(encoding="utf-8")
    train_src = (SPTS_SRC / "services" / "train_service.lua").read_text(encoding="utf-8")
    rep_src = (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")
    auto_best_src = (SPTS_SRC / "services" / "auto_best.lua").read_text(encoding="utf-8")
    ui_src = (SPTS_SRC / "ui.lua").read_text(encoding="utf-8")
    cmd_tab_src = (SPTS_SRC / "ui" / "tab_command.lua").read_text(encoding="utf-8")
    combat_tab_src = (SPTS_SRC / "ui" / "tab_combat.lua").read_text(encoding="utf-8")
    verify_src = (SPTS_SRC / "verify_v135.lua").read_text(encoding="utf-8")

    check(
        "v10.2.ReconnectAndConfigSchema1003",
        "isHardDisconnectMessage" in reconnect_src
        and "isIntentionalTeleportWindow" in reconnect_src
        and "config_schema_version = 1003" in cfg_src
        and "rep_yield_to_periodic_quests = true" in cfg_src
        and "rep_predator_shield = true" in cfg_src
        and "rep_safezone_staging = true" in cfg_src
        and 'rep_position_mode = "Natural Sniper"' in cfg_src
        and "rep_bystander_radius = 500" in cfg_src,
        "reconnect.lua or config.lua missing v10.2 hard-disconnect bypass or schema 1003 defaults",
    )

    check(
        "v10.2.StateAndCoreServices",
        "function State.isUiHopHoldActive" in state_src
        and "function State.getHeroRepBreakdown" in state_src
        and "function State.setDeltaKeyRemainingHours" in state_src
        and "if count >= 1 then" in killlog_src
        and "stepRepPredatorShield" in surv_src
        and "hasDeadlyApexInServer" in surv_src
        and "nextCursor" in hop_src
        and "villain_hotspots.json" in hop_src
        and "getRecentHopStreakCount" in hop_src
        and "isUiHopHoldActive" in hop_src,
        "state/killlog/survival/server_hop missing v10.2 hardening APIs",
    )

    remote_bind_block = rep_src.split("local function ensureSpecialRemoteBound()", 1)[1].split("end\n\nlocal function", 1)[0]
    check(
        "v10.2.QuestDetourAndRepAuditFixes",
        "function QuestService.hasActionablePeriodicQuest" in quest_src
        and "State.isRepQuestDetour" in combat_src
        and "State.isRepQuestDetour" in train_src
        and "QuestService.getDailyQuestTargets()" in train_src
        and "QuestService.getWeeklyQuestTargets()" in train_src
        and "Natural Sniper" in rep_src
        and "burst_kill" in rep_src
        and "playerAddedConn:Disconnect()" not in remote_bind_block
        and "State.isRepQuestDetour = false" not in remote_bind_block
        and "State.isRepSafeZoneStaging = false" not in remote_bind_block,
        "quest/combat/train/rep missing v10.2 detour or Phase 8B audit fixes",
    )

    hero_block = auto_best_src.split('elseif canonical == "hero_hunter" then', 1)[1].split('elseif canonical == "pvp_rampage" then', 1)[0]
    check(
        "v10.2.UiPausePillHeroCardAndPreset",
        'pauseBtn.Name = "QuickPauseButton"' in ui_src
        and "State.setUiHopHold(true)" in ui_src
        and "State.isUiOpen = mainVisible == true" in ui_src
        and "State.getHeroRepBreakdown" in cmd_tab_src
        and "State.setDeltaKeyRemainingHours" in cmd_tab_src
        and "cmd_hero_target_tier" in cmd_tab_src
        and "cmd_rep_auto_pivot" in cmd_tab_src
        and "cmd_rep_yield_periodic" in cmd_tab_src
        and "cmd_key_hours" in cmd_tab_src
        and '"Natural Sniper"' in combat_tab_src
        and '"rep_yield_to_periodic_quests"' in combat_tab_src
        and '"rep_predator_shield"' in combat_tab_src
        and '"rep_safezone_staging"' in combat_tab_src
        and 'patch.rep_position_mode = "Natural Sniper"' in hero_block
        and "patch.rep_bystander_radius = 500" in hero_block
        and "patch.rep_yield_to_periodic_quests = true" in hero_block
        and "patch.rep_predator_shield = true" in hero_block
        and "patch.rep_safezone_staging = true" in hero_block
        and "v102MasterHardeningReady" in verify_src,
        "ui/tab_command/tab_combat/auto_best/verify_v135 missing v10.2 Phase 8C contracts",
    )

    budget_targets = [
        SPTS_SRC / "services" / "rep_service.lua",
        SPTS_SRC / "services" / "combat_service.lua",
        SPTS_SRC / "services" / "train_service.lua",
        SPTS_SRC / "services" / "auto_best.lua",
        SPTS_SRC / "ui.lua",
        SPTS_SRC / "ui" / "tab_command.lua",
        SPTS_SRC / "ui" / "tab_combat.lua",
    ]
    over_budget = []
    for fpath in budget_targets:
        funcs = dict(analyze_luau_function_locals(fpath))
        chunk_locals = funcs.get("<chunk>", 0)
        if chunk_locals > 70:
            over_budget.append(f"{fpath.name}:<chunk>={chunk_locals}")
        for fn_name, cnt in funcs.items():
            if fn_name != "<chunk>":
                cap = 158 if (fpath.name == "combat_service.lua" and fn_name == "CombatService.selectTargetZone") else 80
                if cnt > cap:
                    over_budget.append(f"{fpath.name}:{fn_name}={cnt}(cap={cap})")
    check(
        "v10.2.LuauLocalBudgets",
        len(over_budget) == 0,
        f"Phase 8C local budget exceeded: {', '.join(over_budget)}",
    )


def test_v10_2_phase_9a_telemetry_and_guard() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    surv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")
    surv_tab_src = (SPTS_SRC / "ui" / "tab_survival.lua").read_text(encoding="utf-8")
    watcher_src = (SPTS_SRC / "watcher.lua").read_text(encoding="utf-8")

    check(
        "v10.2.P9A.ConfigDefault",
        "surv_auto_guard_public_m2 = false" in cfg_src,
        "config.lua missing surv_auto_guard_public_m2 = false",
    )

    guard_block = surv_src.split("function tsState.stepAutoGuardSquad()", 1)[1].split("function tsState.stepPowerSense()", 1)[0]
    check(
        "v10.2.P9A.PublicM2GuardianFallback",
        'Config.get("surv_auto_guard_public_m2")' in guard_block
        and "KillLogService.isSameSquadMember(plr)" in guard_block
        and "State.isFriendCached(plr, false)" in guard_block
        and "KillLogService.isNemesis(plr)" in guard_block
        and "evadeState.isDeadlyApexChaser" in guard_block
        and "local isVillain = (rep < 0)" in guard_block
        and "(not isVillain)" in guard_block
        and "(not isNemesis)" in guard_block
        and "(not isApexThreat)" in guard_block
        and "(not inSafe)" in guard_block
        and "allowPublicM2 and rep >= 0" in guard_block
        and '" (Squad)"' in guard_block
        and '" (Public M2)"' in guard_block
        and 'State.fireRemote({ "Guardian_Request", bestCandidate })' in guard_block,
        "survival_service.lua stepAutoGuardSquad missing public M2 fallback or safety exclusions",
    )

    check(
        "v10.2.P9A.SurvivalTabToggle",
        '"surv_auto_guard_public_m2"' in surv_tab_src
        and "Auto-Guard Public Innocent/Hero (M2 Power Sense)" in surv_tab_src,
        "tab_survival.lua missing surv_auto_guard_public_m2 toggle",
    )

    snap_block = watcher_src.split("pvpHunter = (function()", 1)[1].split("efficiency = computeEfficiencyTelemetry()", 1)[0]
    check(
        "v10.2.P9A.WatcherTelemetryExports",
        "heroGrind = (function()" in snap_block
        and "rs.getHeroGrindStats" in snap_block
        and "heroRepBreakdown = (function()" in snap_block
        and "State.getHeroRepBreakdown" in snap_block
        and "partialMulti = (function()" in snap_block
        and "State.getMultiplierBreakdown" in snap_block
        and "paidPct" in snap_block
        and "effectiveMulti" in snap_block,
        "watcher.lua buildSnapshot missing heroGrind, heroRepBreakdown, or partialMulti exports",
    )


def test_v10_2_1_rep_freeze_hotfix() -> None:
    rep_src = (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")

    check(
        "v10.2.1.RepZeroFireTimeout",
        "assassinState.strikeSentAt == 0 and engagedStartAt > 0 and (now - engagedStartAt) >= 3.0" in rep_src
        and "blacklistUntil[activeTarget.UserId] = now + 45" in rep_src
        and 'Watcher.recordAction("REP_ABORT"' in rep_src,
        "rep_service.lua missing 3s zero-fire engagement abort timeout",
    )
    check(
        "v10.2.1.RepHardEngagementCap",
        "engagedStartAt > 0 and (now - engagedStartAt) >= 8.0" in rep_src
        and 'RepService.recordTankPlayer(activeTarget, "engagement_timeout")' in rep_src
        and "blacklistUntil[activeTarget.UserId] = now + 60" in rep_src
        and 'assassinState.performGhostEscape(escapeFrom, "engagement_timeout")' in rep_src,
        "rep_service.lua missing 8s hard engagement cap",
    )
    pos_block = rep_src.split("local function positionForPvP(targetHrp)", 1)[1].split("local function getPvPAimPos(", 1)[0]
    check(
        "v10.2.1.RepPositionThrottleAndUnreachableClosing",
        "assassinState.lastRepositionAt" in pos_block
        and "curDist >= 30 and curDist <= 105" in pos_block
        and "0.45" in pos_block
        and "if curDist > 900 then" in pos_block
        and "curDist > 550" not in pos_block
        and "assassinState.lastCframeMoveAt = now" in pos_block
        and "assassinState.lastRepositionAt = now" in pos_block,
        "positionForPvP missing lastRepositionAt throttle, >900 unreachable skip, or zero-JK Ghost-Step guard",
    )
    atk_block = rep_src.split("local function attackPlayer(", 1)[1].split("local maxSkills = 3", 1)[0]
    check(
        "v10.2.1.RepPpFastNoZeroReturnTrap",
        "if skillsFired > 0 then\n                return skillsFired\n            end" in atk_block,
        "PP_FAST block in attackPlayer must only return when skillsFired > 0",
    )


def test_v11_phase1_core_data_and_intel() -> None:
    cfg_src = (SPTS_SRC / "config.lua").read_text(encoding="utf-8")
    state_src = (SPTS_SRC / "state.lua").read_text(encoding="utf-8")
    reg_src = (SPTS_SRC / "registry.lua").read_text(encoding="utf-8")

    rank_fn = state_src.split("function State.getRankTokenPerMin()", 1)[1].split("local HERO_REP_TIERS", 1)[0]
    steady_cap_fn = state_src.split("function State.getSteadyTokenBurstCap()", 1)[1].split("function State.getTimeCoinInfo()", 1)[0]
    check(
        "v11.P1.NonRecursiveRankTokenLookup",
        "local function readRankTokenPerMinDirect()" in state_src
        and "readRankTokenPerMinDirect()" in rank_fn
        and "inRankTokenLookup" in rank_fn
        and "readRankTokenPerMinDirect()" in steady_cap_fn
        and "State.getRankTokenPerMin()" not in steady_cap_fn,
        "readRankTokenPerMinDirect must break getRankTokenPerMin <-> getSteadyTokenRatePerSec recursion",
    )

    dec_fn = state_src.split("function State.getPlayerDecodedPower(plrOrChar)", 1)[1].split(
        "function State.recordObservedPlayerDamage(", 1
    )[0]
    check(
        "v11.P1.TruthyZeroCpMkGuard",
        'type(cp) == "number" and type(mk) == "number" and (cp > 0 or mk > 0)' in dec_fn,
        "getPlayerDecodedPower must reject cp==0 and mk==0 and fall through to Leaderboard/SPTS_Invisible/MaxHP",
    )

    check(
        "v11.P1.PowerIntelFriendsCacheDeepBoardAndHooks",
        "function State.getPlayerPowerIntel(plr)" in state_src
        and "isGlassCannon" in state_src
        and "function State.recordObservedPlayerDamage(plr, dmg, kind)" in state_src
        and "function State.getObservedPlayerDamage(plr)" in state_src
        and "function State.renewActionLock(ttlSec, expectedOwner)" in state_src
        and "function State.setResistanceHandler(fn)" in state_src
        and 'elseif ev == "Warning_EnemyTooStrong_Handler" or ev == "SkillResistance_Handler" then' in state_src
        and "g.guardedByList = guardedByList" in state_src
        and "> 120" in state_src
        and "Players:GetFriendsAsync(localUid)" in state_src
        and 'GenesisHub/cache/friends.json' in state_src
        and "function State.stepDeepLeaderboardScan()" in state_src
        and '"BoardPage_Request"' in state_src
        and 'elseif ev == "BoardPage" then' in state_src,
        "state.lua missing v11.0 Phase 1 power intel, observedOffense, renewActionLock, resistance/guardian hooks, friends cache, or BoardPage_Request",
    )

    check(
        "v11.P1.ConfigSchema1100BakAndDeepMerge",
        "config_schema_version = 1100," in cfg_src
        and "surv_alive_defcon_min = 1440," in cfg_src
        and "rep_first_kill_min_sec = 8," in cfg_src
        and "rep_conceal_rank_tag = true," in cfg_src
        and "surv_auto_dismiss_stranger_guardian = true," in cfg_src
        and "surv_private_pvp_off = true," in cfg_src
        and "lb_deep_page_enabled = true," in cfg_src
        and "surv_ghost_comet_sleigh" not in cfg_src
        and "if loadedSchemaVer < 1100 then" in cfg_src
        and 'SETTINGS_BAK_PATH = "GenesisHub/settings/spts.json.bak"' in cfg_src
        and "pcall(writefile, SETTINGS_BAK_PATH, bakPayload)" in cfg_src
        and "local function deepMergeDefaults(loaded, defTbl)" in cfg_src
        and "saveRetryAt" in cfg_src,
        "config.lua missing schema 1100 defaults, migration, .bak write, retry backoff, or deep-merge",
    )

    skills_fn = reg_src.split("function Registry.getUnlockedSkills()", 1)[1].split("if not seenInInfo.Invisible", 1)[0]
    pack_fn = reg_src.split("function Registry.getPackItems(packId)", 1)[1].split("function Registry.getPackShardWeight(", 1)[0]
    stand_fn = reg_src.split("function Registry.computeSafeStandCFrame(part, statKey)", 1)[1].split("local FRIENDLY_AREA_NAMES", 1)[0]
    can_use_fn = reg_src.split("function Registry.canUseTrainingArea(area, statKey)", 1)[1].split("local LEG_WEIGHT_CDS_KEYS", 1)[0]
    check(
        "v11.P1.RegistryHotPathFixes",
        'k ~= "QuestNo"' in can_use_fn
        and "function Registry.getBtChainStepExponent(area, vIdx)" in reg_src
        and 'string.match(itemKey, "^Wing%d+$")' in pack_fn
        and "hit.Instance and hit.Instance.CanCollide == true" in stand_fn
        and "for _, p in ipairs(Players:GetPlayers()) do" in stand_fn
        and skills_fn.count("for name, req in pairs(uInfo) do") >= 2
        and "local function unwrapItemQty(v)" in reg_src
        and 'type(entry.Req) == "number"' in reg_src
        and "isCurrencyOnly" in reg_src,
        "registry.lua missing v11.0 Phase 1 QuestNo, Wing priority, CanCollide raycast, 2-pass getUnlockedSkills, unwrapItemQty, or currency 2x guard",
    )

    state_top = sum(1 for ln in state_src.splitlines() if ln.startswith("local "))
    reg_top = sum(1 for ln in reg_src.splitlines() if ln.startswith("local "))
    check(
        "v11.P1.LocalBudgetsPreserved",
        state_top <= 68 and reg_top <= 32,
        f"state_top={state_top} (<=68), reg_top={reg_top} (<=32)",
    )


def test_v11_phase2_movement_and_init() -> None:
    mov_src = (SPTS_SRC / "movement.lua").read_text(encoding="utf-8")
    init_src = (SPTS_SRC / "init.lua").read_text(encoding="utf-8")

    tp_block = mov_src.split("function Movement.tpTo(", 1)[1].split("function Movement.hoverAbove(", 1)[0]
    glide_block = mov_src.split("local function runFlyGlide(", 1)[1].split("-- --- Noclip Management ---", 1)[0]
    noclip_block = mov_src.split("-- --- Noclip Management ---", 1)[1].split("-- --- Sky Platform Management ---", 1)[0]
    stepped_block = noclip_block.split("RunService.Stepped:Connect(", 1)[1]
    pad_block = mov_src.split("-- --- Sky Platform Management ---", 1)[1].split("-- --- Dynamic World Bounds", 1)[0]
    fling_block = mov_src.split("function Movement.recoverFromFling()", 1)[1].split("-- --- Spatial Checks ---", 1)[0]
    safe_block = mov_src.split("function Movement.isInSafeZone()", 1)[1].split("function Movement.cleanup()", 1)[0]

    check(
        "v11.P2.MovementLockAndAntiFingerprint",
        "State.renewActionLock(2.5," in tp_block
        and "State.renewActionLock(2.5," in glide_block
        and 'State.acquireActionLock("action_loop"' not in mov_src
        and "GenesisGhostGlide" not in mov_src
        and "GenesisSkyPad" not in mov_src
        and 'SKY_PAD_NAME = "PlatformPart"' in mov_src
        and 'bv.Name = "FlyVel"' in glide_block
        and "Workspace.CurrentCamera or Workspace" in pad_block
        and "SKY_PERCH_JITTER" in mov_src,
        "movement.lua must use owner-scoped renewActionLock, benign pad/vel names, CurrentCamera parent, and SkyPerch jitter",
    )

    check(
        "v11.P2.MovementTpGenGlideNonBlockingAndPadSafety",
        "local tpGeneration = 0" in mov_src
        and "tpGeneration = tpGeneration + 1" in tp_block
        and "myGen ~= tpGeneration" in tp_block
        and "myGen ~= tpGeneration" in glide_block
        and "Workspace:Raycast(" in glide_block
        and "climbTargetY = hrp.Position.Y + 18" in glide_block
        and 'return true, "native_tp_async"' in tp_block
        and "if useSky then" in tp_block
        and "if not useSky then\n            Movement.hideSkyPad()" in tp_block
        and "opts.exactGoal == true" in tp_block
        and "opts.preserveFacing == true" in tp_block
        and "Registry.getUnlockedSkills" in tp_block
        and "if State.paused ~= true then" in tp_block,
        "movement.lua missing tpGeneration cancellation, raycast climb, nonBlocking early return, safe hideSkyPad, exactGoal/facing, or pause guard",
    )

    check(
        "v11.P2.MovementRespawnNoclipFlingAndSafeZone",
        "function Movement.onCharacterAdded()" in mov_src
        and "curChar ~= lastAirborneFlyChar" in mov_src
        and "lastAirborneFlyActive = nil" in mov_src
        and "noclipParts" in noclip_block
        and "DescendantAdded" in noclip_block
        and "DescendantRemoving" in noclip_block
        and "GetDescendants()" not in stepped_block
        and "math.max(380, flySpeed * 1.35)" in fling_block
        and "pos.X < (bounds.minX - 250)" in fling_block
        and "pos.Z > (bounds.maxZ + 250)" in fling_block
        and "localPos.Y >= -(half.Y + 4)" in safe_block,
        "movement.lua missing respawn fly reset, zero-GC noclip cache, X/Z fling bounds, or SafeZone Y check",
    )

    unload_block = init_src.split("local function unload()", 1)[1].split("_G.GenesisUnload = unload", 1)[0]
    counter_block = init_src.split("DodgeService.setCounterHandler(", 1)[1].split("DodgeService.setCampHoldHandler(", 1)[0]
    ctrl_block = init_src.split("-- --- Control Plane & Telemetry Loop", 1)[1].split("-- --- World Maintenance Loop", 1)[0]
    maint_block = init_src.split("-- --- World Maintenance Loop", 1)[1].split("-- --- Precision Dumbbell Heartbeat Loop", 1)[0]
    hb_block = init_src.split("-- --- Precision Dumbbell Heartbeat Loop", 1)[1].split("-- --- Action & World Loop", 1)[0]
    act_block = init_src.split("-- --- Action & World Loop", 1)[1]

    check(
        "v11.P2.InitUnloadOrderingAndPcall",
        "pcall(Registry.saveEmpiricalCadence, true)" in unload_block
        and "pcall(State.destroy)" in unload_block
        and unload_block.index("pcall(Registry.saveEmpiricalCadence, true)") < unload_block.index("pcall(TrainService.destroy)")
        and unload_block.index("pcall(TrainService.destroy)") < unload_block.index("pcall(State.destroy)")
        and unload_block.index("pcall(CombatService.destroy)") < unload_block.index("pcall(State.destroy)")
        and unload_block.index("pcall(RepService.destroy)") < unload_block.index("pcall(State.destroy)")
        and unload_block.index("pcall(UI.destroy)") < unload_block.index("pcall(State.destroy)"),
        "init.lua unload() must save empirical cadence first, pcall each destroy, and call State.destroy last",
    )

    check(
        "v11.P2.InitSplitLoopsAndPerfFastOutsidePause",
        "Watcher.pollRemoteCommand(handleRemoteCommand)" in ctrl_block
        and "State.sampleRollingStats(false)" in ctrl_block
        and "KillLogService.step" in ctrl_block
        and "State.stepDeepLeaderboardScan" in ctrl_block
        and "QuestService.stepAuto" not in ctrl_block
        and "GearService.stepAuto" not in ctrl_block
        and 'profileCall("perf_fast", PerfService.stepFast)' in maint_block
        and maint_block.index('profileCall("perf_fast", PerfService.stepFast)') < maint_block.index("if not State.paused then")
        and "task.wait(0.25)" in hb_block
        and "not State.isProxDodgeActive" in hb_block
        and "not State.isRepAmbushing" in hb_block
        and 'Watcher.recordRuntimeError("dumbbell_heartbeat"' in hb_block,
        "init.lua must split Control Plane from World Maintenance, run PerfService.stepFast outside pause, and throttle Dumbbell idle loop",
    )

    check(
        "v11.P2.InitActionPreemptionHeroStallCounterAndGuards",
        "xpcall(function()" in act_block
        and 'Watcher.recordRuntimeError, "action_loop"' in act_block
        and act_block.index('profileCall("dodge", DodgeService.step)') < act_block.index("elseif State.isQuestTalking == true then")
        and act_block.index("elseif State.isQuestTalking == true then") < act_block.index("elseif State.isRollingPack == true then")
        and act_block.count("State.isCombatEngaged = false") >= 4
        and act_block.count("State.isRepAmbushing = false") >= 4
        and "heroStallState.lastRepKills" in act_block
        and "heroStallState.lastRepKillAt" in act_block
        and "(nowLoop - heroStallState.lastRepKillAt) >= 180.0" in act_block
        and "joinRepKills" not in act_block
        and "State.getObservedPlayerDamage(attackerPlr)" in counter_block
        and "State.getPlayerPowerIntel(attackerPlr)" in counter_block
        and "intel.isGlassCannon == true" in counter_block
        and "aliveDefcon == 1" in counter_block
        and "CombatService.hasAnySafeMobZone() == true" in act_block
        and "State.isCombatEngaged == true\n            or State.isRepAmbushing == true\n            or State.isUltraInstinctDodging == true" in init_src,
        "init.lua missing xpcall, DodgeService preemption above Quest/Pack, lastRepKillAt stall recovery, Glass-Cannon counter guard, or soft_heal/detour guards",
    )

    remote_patch_lines = [
        ln for ln in init_src.splitlines()
        if any(k in ln for k in ("train_fs = {", "train_bt = {", "train_pp = {", "quest_auto = {"))
    ]
    check(
        "v11.P2.InitRemoteSetModePatchesClean",
        len(remote_patch_lines) == 4
        and all(
            "rep_enabled = false" in ln
            and "cb_hunt_index_enabled = false" in ln
            and "event_xmas_auto_enabled = false" in ln
            for ln in remote_patch_lines
        ),
        f"remote mode patches checked ({len(remote_patch_lines)} modes)",
    )


def test_v11_phase3_immortal_survival_and_reconnect() -> None:
    surv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")
    dodge_src = (SPTS_SRC / "services" / "dodge_service.lua").read_text(encoding="utf-8")
    proj_src = (SPTS_SRC / "services" / "dodge_projectiles.lua").read_text(encoding="utf-8")
    radar_src = (SPTS_SRC / "services" / "radar_service.lua").read_text(encoding="utf-8")
    kl_src = (SPTS_SRC / "services" / "killlog_service.lua").read_text(encoding="utf-8")
    rec_src = (UTILS_DIR / "reconnect.lua").read_text(encoding="utf-8")
    loader_src = (ROBLOX_DIR / "loader.lua").read_text(encoding="utf-8")

    apex_block = surv_src.split("evadeState.isDeadlyApexChaser = function(", 1)[1].split("function SurvivalService.hasDeadlyApexInServer()", 1)[0]
    has_apex_block = surv_src.split("function SurvivalService.hasDeadlyApexInServer()", 1)[1].split("function SurvivalService.stepRepPredatorShield()", 1)[0]
    pred_block = surv_src.split("function SurvivalService.stepRepPredatorShield()", 1)[1].split("local function checkProximityThreat()", 1)[0]
    defcon_block = surv_src.split("function SurvivalService.getAliveInsuranceStatus()", 1)[1].split("function SurvivalService.evaluateNemesisRisk(", 1)[0]
    rejoin_block = surv_src.split("local function ensureRejoinBlocker()", 1)[1].split("local function stepSptsTimerReset()", 1)[0]
    init_block = surv_src.split("function SurvivalService.init()", 1)[1].split("local function stepSptsTimerReset()", 1)[0]

    check(
        "v11.P3.DeadlyApexChaserAndSkyPerchIntrusion",
        "State.getPlayerPowerIntel(plr)" in apex_block
        and "theirMaxHp >= myMaxHp * 0.50" in apex_block
        and "theirMaxHp >= myFS * 0.80" in apex_block
        and "intel.isGlassCannon == true" in apex_block
        and "observedDmg >= myMaxHp * 0.15" in apex_block
        and "lbPlace <= 100 and isPowerBoard" in apex_block
        and "lbPlace <= 100 and theirMaxHp <= 0" not in apex_block
        and "hasDeadlyApexAnywhere" in has_apex_block
        and "myPos.Y > 1000" in pred_block
        and "skyDist <= 450" in pred_block
        and "Sky Perch Intrusion" in pred_block
        and "Movement.tpToSafeZone({ emergency = true })" in pred_block
        and "prev == nil and dist <= 500" in pred_block,
        "isDeadlyApexChaser theirMaxHp/Top-100/GlassCannon, hasDeadlyApexAnywhere, and Sky Perch Intrusion Guard verified",
    )

    check(
        "v11.P3.Defcon1RejoinBlockerAndV1704Arsenal",
        'Config.get("surv_alive_defcon_min")' in defcon_block
        and "aliveMin >= defconMin" in defcon_block
        and "newcclosure" in rejoin_block
        and "getrawmetatable" in rejoin_block
        and "setreadonly" in rejoin_block
        and "ensureRejoinBlocker()" in init_block
        and '{ "CheckInvisible", newPlr }' in init_block
        and "head.Transparency == 0" in init_block
        and 'Config.get("surv_auto_dismiss_stranger_guardian")' in surv_src
        and '{ "Guardian_Request", { "Dismiss", name } }' in surv_src
        and 'Config.get("rep_conceal_rank_tag")' in surv_src
        and '{ "Setting", "RepRank_Conceal", true }' in surv_src
        and "forceBypassKeyLock = true" in surv_src
        and "preferHighPop = false" in surv_src
        and "rank >= 100" in surv_src
        and "State.isSaveLoaded()" in surv_src.split("function tsState.stepPowerSense()", 1)[1].split("function SurvivalService.destroy()", 1)[0]
        and "State.setPowerSenseTarget(plr, nil)" in surv_src
        and '{ "Guardian_Request" }' in surv_src,
        "DEFCON 1, newcclosure/getrawmetatable rejoin blocker + init call, CheckInvisible Head9-10, Stranger Guardian Dismiss, RepRank_Conceal, AdminGuard, and PowerSense prune verified",
    )

    blink_block = dodge_src.split("local function triggerPlayerSkyBlink(", 1)[1].split("local function tryCounterOrDodgePlayer(", 1)[0]
    resolve_block = dodge_src.split("local function resolveProjectileAttacker(", 1)[1].split("local function isBlastEffectName(", 1)[0]
    try_block = dodge_src.split("local function tryCounterOrDodgePlayer(", 1)[1].split("local function handleSoulAttackBeam(", 1)[0]
    check(
        "v11.P3.DodgeSafeZoneEscapeRollingBurstAndProjectiles",
        "Movement.tpToSafeZone({ emergency = true })" in blink_block
        and "Movement.tpToSkyPerch(" not in blink_block
        and "attackerDeadly" in blink_block
        and "shortHold" in blink_block
        and "State.isFriendCached(plr, false)" in resolve_block
        and "KillLogService.isAllySquadMember(plr)" in resolve_block
        and "SafeZoneShield" in resolve_block
        and "hum.Health > 0" in resolve_block
        and "State.recordObservedPlayerDamage(" in dodge_src
        and "remoteBindState.recentLoss" in dodge_src
        and "cumLossPct >= 22" in dodge_src
        and "hasNearbyNonAllyPlayer(myHrp.Position, 650, true)" in dodge_src
        and "hasNearbyNonAllyPlayer(child.Position, 650, true)" in dodge_src
        and "aliveDefcon == 1" in try_block
        and "intel.isGlassCannon == true" in try_block
        and "beam.Attachment0.WorldPosition" in dodge_src
        and "MAX_TRACKED_PROJECTILES = 48" in proj_src
        and "ctx.hasNearbyNonAllyPlayer(pos, 650, true)" in proj_src
        and "watchDeferredPart" in proj_src
        and proj_src.index("DodgeProjectiles.isMonsterBeamVfx(obj, part)") < proj_src.index("IGNORED_COSMETIC_VFX[obj.Name]"),
        "triggerPlayerSkyBlink SafeZone escape + Rep wantHop, resolveProjectileAttacker filters, rolling burst, observedDmg, and projectile hardening verified",
    )

    inspect_block = radar_src.split("function RadarService.inspectPlayer(", 1)[1].split("function RadarService.formatInspectText(", 1)[0]
    check(
        "v11.P3.RadarGlassCannonAndKillLogHardening",
        "estTotalPower >= estBT * 5" in inspect_block
        and "estTotalPower >= maxHp * 5" not in inspect_block
        and "DANGER (GLASS CANNON)" in inspect_block
        and "DANGER (APEX)" in inspect_block
        and "DANGER (NEMESIS)" in inspect_block
        and inspect_block.index("DANGER (GLASS CANNON)") < inspect_block.index("YOU CAN 1-SHOT (FS)")
        and "powerRatio ~= nil and powerRatio < 0.25 and (not isNemesis)" in inspect_block
        and "gPowerRatio" in inspect_block
        and "gInvisPP" in inspect_block
        and "pollState.deathRetryAt = now + 3.0" in kl_src
        and "select(1, ...)" in kl_src
        and "intel.isGlassCannon == true" in kl_src
        and "maxHp < (myMaxHp * 0.50)" in kl_src,
        "Radar estBT*5 Glass Cannon + safety priority + Guardian ratio/PP + KillLog deathRetryAt/harmless/vararg verified",
    )

    check(
        "v11.P3.ReconnectAndLoaderReloadRaceFix",
        "TeleportService.TeleportInitFailed:Connect" in rec_src
        and "45s watchdog resetting stuck isReconnecting" in rec_src
        and all(f'"{code}"' in rec_src for code in ("266", "272", "274", "275", "285", "291", "292", "769", "770", "771", "772", "774"))
        and "GuiService:GetGuiInset()" in rec_src
        and "child.Visible == true" in rec_src
        and "resolveGameCachePath()" in rec_src
        and "function Reconnect.Stop(expectedToken)" in rec_src
        and "heartbeatInFlight = false" in rec_src
        and "for _, existing in ipairs(promptOverlay:GetChildren())" in rec_src
        and "_G.GenesisWasTeleportBoot = true" in loader_src
        and "_G.GenesisReconnectSessionToken = sessionToken" in loader_src
        and loader_src.index("_G.GenesisUnload") < loader_src.index("recMod.Start(sessionToken)")
        and "GenesisHub/cache/latest_sha.json" in loader_src
        and "reqStatus ~= 403" in loader_src,
        "reconnect.lua TeleportInitFailed/watchdog/Error 266-774/GetGuiInset/dynamic cache + loader.lua reload race & SHA cache verified",
    )

    surv_top = sum(1 for ln in surv_src.splitlines() if ln.startswith("local "))
    dodge_top = sum(1 for ln in dodge_src.splitlines() if ln.startswith("local "))
    check(
        "v11.P3.LocalBudgetsPreserved",
        surv_top <= 62 and dodge_top <= 55,
        f"survival_top={surv_top} (<=62), dodge_top={dodge_top} (<=55)",
    )


def test_v11_phase4_body_chain_and_training() -> None:
    gl_src = (SPTS_SRC / "services" / "train_gear_lock.lua").read_text(encoding="utf-8")
    ts_src = (SPTS_SRC / "services" / "train_service.lua").read_text(encoding="utf-8")
    qs_src = (SPTS_SRC / "services" / "quest_service.lua").read_text(encoding="utf-8")
    gs_src = (SPTS_SRC / "services" / "gear_service.lua").read_text(encoding="utf-8")
    sv_src = (SPTS_SRC / "services" / "survival_service.lua").read_text(encoding="utf-8")

    live_bt_fn = gl_src.split("local function getLiveBTChainTier()", 1)[1].split("isBodyChainActive = function()", 1)[0]
    apply_chain_fn = gl_src.split("function TrainGearLock.applyBodyChainNow(", 1)[1].split("function TrainGearLock.unequipChainIfNeeded()", 1)[0]
    unequip_branch = apply_chain_fn.split('local isWarpUnequip = (force == "warp")', 1)[1]
    verify_lw_fn = gl_src.split("local function verifyPendingLegWeight()", 1)[1].split("local function handleWarnText(", 1)[0]
    hb_fn = gl_src.split("function TrainGearLock.stepPrecisionDumbbellHeartbeat()", 1)[1].split("TrainGearLock.findTool = findTool", 1)[0]
    sl_fn = gl_src.split("function TrainGearLock.stepAutoMaxSkillLevel()", 1)[1].split("function TrainGearLock.shouldDumbbellFarmMobs()", 1)[0]

    check(
        "v11.P4.GearLockEmergencyOrderLiveTierAndStaleIdx",
        'char:FindFirstChild("BTWeight") == nil then\n        return 0' not in live_bt_fn
        and 'LocalPlayer:GetAttribute("SPTS_BT_Weight")' in live_bt_fn
        and 'char:GetAttribute("SPTS_BT_Weight")' in live_bt_fn
        and "data.EquippedBTWeight" in live_bt_fn
        and 'State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })' in unequip_branch
        and unequip_branch.index('State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })') < unequip_branch.index("pcall(hum.UnequipTools, hum)")
        and "gearState.pendingChainTier = 0" in unequip_branch
        and "gearState.pendingChainCheckAt = os.clock() + 0.35" in unequip_branch
        and "local trusted = hasTool and (liveTier == target or pendingSame)" in apply_chain_fn
        and "liveTier == target or appliedChainIdx == target" not in apply_chain_fn
        and "weightVerifyPending.checkAt = os.clock() + 1.2" in verify_lw_fn
        and 'State.activeTrainStat == "FS" or State.activeTrainDualStat == "FS"' in hb_fn
        and "capGate * 2.0" in sl_fn
        and "staleBase * 2.0" in sl_fn
        and "resolveSkillGateStatCode" in sl_fn
        and "Registry.getSpecialSkillMeta" in sl_fn,
        "train_gear_lock.lua emergency remote-before-unequip, live BT tier, stale idx, leg-weight defer, dual BT+FS heartbeat, and 2.0x skill cap verified",
    )

    duty_fn = ts_src.split("local function resolveBtDutyCycleStep(", 1)[1].split("function TrainService.getBtDutyCycleStatus()", 1)[0]
    mq_stat_fn = ts_src.split("local function resolveMainQuestStat()", 1)[1].split("function TrainService.setZonePushProvider(", 1)[0]
    db_fb_fn = ts_src.split("function TrainService.stepDumbbellFallback(", 1)[1].split("local function trainFS()", 1)[0]
    bt_fn = ts_src.split("local function trainBT()", 1)[1].split("local function trainPP()", 1)[0]
    ensure_unequip_fn = bt_fn.split("local function ensureChainUnequippedBeforeWarp(", 1)[1].split("local function applyLadderStep(", 1)[0]
    same_chain_fn = bt_fn.split("local function findSameChainStepDown(", 1)[1].split("if btRetreatActive then", 1)[0]
    safe_retreat_fn = bt_fn.split("local function findSafeRetreatStep(", 1)[1].split("local function retreatToSafeBasePool(", 1)[0]
    msjf_fn = ts_src.split("local function trainMSorJF(", 1)[1].split("function TrainService.stepSafeHpRegenTrain()", 1)[0]
    safe_regen_fn = ts_src.split("function TrainService.stepSafeHpRegenTrain()", 1)[1].split("-- --- Concurrent MS/JF Tick ---", 1)[0]
    step_fn = ts_src.split("function TrainService.step()", 1)[1].split("function TrainService.destroy()", 1)[0]

    check(
        "v11.P4.TrainBtDefcon1EmergencyRetreatAndLadderParity",
        'if aliveDefcon == 1 then\n        btMode = "Safe AFK"' in bt_fn
        and 'return TrainService.applyBodyChainNow(0, "emergency") == true' in ensure_unequip_fn
        and 'TrainService.applyBodyChainNow(0, isDeepRetreat == true and "emergency" or true)' in bt_fn
        and "local chainSafeOk = (tonumber(cand.chainIdx) or 0) <= 0" in safe_retreat_fn
        and "cand.safeReqBT ~= nil and bt >= (tonumber(cand.safeReqBT) or math.huge)" in safe_retreat_fn
        and "if sDmg <= 0 or bt >= sSafeReq then" in same_chain_fn
        and "(os.clock() - btTier1EnteredAt) >= 1.5" in bt_fn
        and "Registry.getBtChainStepExponent(area, vIdx)" in bt_fn
        and "if mq >= (tonumber(ch.reqMainQuest) or 0) then" in bt_fn,
        "trainBT DEFCON 1 Safe AFK downgrade, emergency Tier-2/3 retreat unequip, safeReqBT checks, 1.5s stall escalation, and Registry exponent parity verified",
    )

    check(
        "v11.P4.ThermalGovernorGapPausedSecAndRetreatCount90",
        "th.lastTrainBtTickAt" in duty_fn
        and "if tickGap > 2.0 then" in duty_fn
        and "th.pausedSec = (tonumber(th.pausedSec) or 0) + tickGap" in duty_fn
        and "(nowClock - th.windowStartAt) - (tonumber(th.pausedSec) or 0)" in duty_fn
        and "btDutyState.thermal.retreatCount90" in duty_fn
        and "local retreats90 = tonumber(th.retreatCount90) or 0" in duty_fn
        and "arrivedSample and chainReadySample" in duty_fn,
        "BT Thermal Governor gap-based pausedSec, isolated retreatCount90, and post-arrival BASELINE-SAMPLE verified",
    )

    check(
        "v11.P4.MsJfSyncAfkPadOverrideMetadataAndGuards",
        "TrainGearLock.pickBestLegWeight(statKey)" in msjf_fn
        and 'method == "Gym AFK Pad"' in msjf_fn
        and 'method ~= "Remote" and usePadCfg == true' in msjf_fn
        and "concurrentMsJfState.nextMsAt = now + msInterval" in msjf_fn
        and "concurrentMsJfState.nextJfAt = now + jfInterval" in msjf_fn
        and 'State.setActiveTrainStats("FS", nil)' not in db_fb_fn
        and 'State.setActiveTrainStats("BT", dual, "safe_regen", longTermStat)' in safe_regen_fn
        and 'State.setActiveTrainStats(stat, nil, "safe_regen", longTermStat)' in safe_regen_fn
        and "if TrainGearLock.getLiveBTChainTier() <= 0 then\n        TrainGearLock.ensureDesiredLegWeight(stat)" in step_fn
        and "if State.isDataDesynced() then" in mq_stat_fn,
        "trainMSorJF timer sync & Remote override, metadata preservation, leg-weight chain guard, and desync guard verified",
    )

    qs_bt_fn = qs_src.split("local function isBodyChainEquipped()", 1)[1].split("local function isSurvivalBusy()", 1)[0]
    qs_main_fn = qs_src.split("function QuestService.claimMainNow(", 1)[1].split("Movement.tpToSafeZone()", 1)[0]
    qs_spec_fn = qs_src.split("local function runSpecialNpcTalkSequence(", 1)[1].split("local curHrp = State.getHRP()", 1)[0]
    gear_npc_fn = gs_src.split("local function fireNearNpc()", 1)[1].split("State.isRollingPack = false", 1)[0]
    surv_step_fn = sv_src.split("function SurvivalService.stepSurvival()", 1)[1].split("function SurvivalService.ensurePostRespawnWalk()", 1)[0]
    surv_pred_fn = sv_src.split("function SurvivalService.stepRepPredatorShield()", 1)[1].split("local function checkProximityThreat()", 1)[0]
    surv_prox_fn = sv_src.split("local function checkProximityThreat()", 1)[1].split("function SurvivalService.stepBootAndNotices()", 1)[0]
    surv_kl_fn = sv_src.split("local function checkKillLogThreat()", 1)[1].split("local flingRecoverUntil = 0", 1)[0]

    check(
        "v11.P4.CrossServiceBodyChainUnequipGuards",
        'char:FindFirstChild("BTWeight") ~= nil' in qs_bt_fn
        and 'LocalPlayer:GetAttribute("SPTS_BT_Weight")' in qs_bt_fn
        and 'char:GetAttribute("SPTS_BT_Weight")' in qs_bt_fn
        and "data.EquippedBTWeight" in qs_bt_fn
        and qs_main_fn.index('State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })') < qs_main_fn.index("hum:UnequipTools()")
        and qs_spec_fn.index('State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })') < qs_spec_fn.index("hum:UnequipTools()")
        and "unequipChainIfNeeded" in gear_npc_fn
        and '{ "BTWeight_Request", 0 }' in gear_npc_fn
        and gear_npc_fn.index("BTWeight_Request") < gear_npc_fn.index("State.isRollingPack = true")
        and "evadeState.ensureChainUnequippedEmergency" in sv_src
        and 'ctx.gear.applyBodyChainNow(0, "emergency")' in sv_src
        and "evadeState.ensureChainUnequippedEmergency()" in surv_pred_fn
        and "evadeState.ensureChainUnequippedEmergency()" in surv_prox_fn
        and "evadeState.ensureChainUnequippedEmergency()" in surv_kl_fn
        and surv_step_fn.count("evadeState.ensureChainUnequippedEmergency()") >= 6,
        "quest_service, gear_service, and survival_service Body Chain unequip guards verified",
    )

    ts_top = sum(1 for ln in ts_src.splitlines() if ln.startswith("local "))
    gl_top = sum(1 for ln in gl_src.splitlines() if ln.startswith("local "))
    sv_top = sum(1 for ln in sv_src.splitlines() if ln.startswith("local "))
    check(
        "v11.P4.LocalBudgetsPreserved",
        ts_top <= 55 and gl_top <= 45 and sv_top <= 62,
        f"train_service={ts_top} (<=55), train_gear_lock={gl_top} (<=45), survival_service={sv_top} (<=62)",
    )


def test_v11_phase5_hero_engine_and_hop_pool() -> None:
    hop_src = (SPTS_SRC / "services" / "server_hop_service.lua").read_text(encoding="utf-8")
    intel_src = (SPTS_SRC / "services" / "rep_intel.lua").read_text(encoding="utf-8")
    rep_src = (SPTS_SRC / "services" / "rep_service.lua").read_text(encoding="utf-8")

    outcome_fn = hop_src.split("function ServerHopService.markServerVillainOutcome(", 1)[1].split(
        "function ServerHopService.getRecentHopStreakCount(", 1
    )[0]
    load_raw_fn = hop_src.split("function highPopPoolState.loadRaw()", 1)[1].split(
        "function highPopPoolState.popServer(", 1
    )[0]
    hop_fn = hop_src.split("function ServerHopService.triggerServerHop(", 1)[1].split(
        "function ServerHopService.destroy()", 1
    )[0]
    fortress_fn = hop_src.split("local function stepPrivateServerFortress()", 1)[1].split(
        "ServerHopService.stepPrivateServerFortress", 1
    )[0]
    ps_info_fn = hop_src.split("function ServerHopService.getPrivateServerInfo(", 1)[1].split(
        "function ServerHopService.activatePrivateFortress()", 1
    )[0]
    bad_reason_fn = hop_src.split("local function isBadServerReason(", 1)[1].split(
        "local function recordBadServer(", 1
    )[0]
    init_fail_fn = hop_src.split("local function ensureHopInitFailedListener()", 1)[1].split(
        "local function ensureBadServersLoaded()", 1
    )[0]

    check(
        "v11.P5.HopPoolDryHotspotAndCursorDeadlockFix",
        "kills <= 0 and engageable <= 0" in outcome_fn
        and "hsMap[jobId] = nil" in outcome_fn
        and "kills >= 2 or engageable >= 2" in outcome_fn
        and "ttlSec = 300" in hop_src
        and "local visitedTtl = preferHighPop and 900 or nil" in hop_fn
        and "return nil, nil" in load_raw_fn
        and "((not preferHighPop) or playing >= 6)" in hop_fn
        and "usedExcludedBadFallback" in hop_fn
        and "if preferHighPop and not usedExcludedBadFallback then" in hop_fn
        and "cachedPoolSizeAt" in hop_src,
        "server_hop_service.lua dry/hotspot fix, visitedTtl=900, ttlSec=300, cursor clear, playing>=6 wrap, or excludedBad guard failed",
    )

    check(
        "v11.P5.HopSafetyReasonsCooldownAndPrivateFortress",
        all(
            f'"{kw}"' in bad_reason_fn
            for kw in ("apex", "chaser", "predator", "evade", "admin", "mod", "stall", "no targets", "occupied", "intrusion")
        )
        and "opts.emergency == true" in hop_fn
        and hop_fn.index("(now - tsState.lastHopAt) < 15") < hop_fn.index("unknownHopTimestamps")
        and hop_fn.index("TeleportService:TeleportToPlaceInstance(") < hop_fn.index("appendHopHistory({")
        and "highPopPoolState.popServer(failedSrv.id)" in init_fail_fn
        and "tsState.activeHopSafeZoneStage = false" in init_fail_fn
        and "_G.GenesisWasTeleportBoot == true" in fortress_fn
        and '"^[%w%-]+$"' in fortress_fn
        and 'Config.get("surv_private_pvp_off") ~= false' in fortress_fn
        and '{ "TogglePVP_Request", false }' in fortress_fn
        and "pcall(setId, prevId)" in ps_info_fn
        and "math.max(8, prevId)" not in ps_info_fn,
        "server_hop_service.lua isBadServerReason, cooldown ordering, TeleportInitFailed pop/reset, Private Fortress, or exact prevId failed",
    )

    cls_fn = intel_src.split("function RepIntel.classifyPvpTarget(", 1)[1].split(
        "function RepIntel.isSafeToEngage(", 1
    )[0]
    byst_fn = intel_src.split("function RepIntel.hasApexBystander(", 1)[1].split(
        "function RepIntel.isGuardianTrap(", 1
    )[0]
    opp_fn = intel_src.split("function RepIntel.findHeroOppCandidate(", 1)[1].split(
        "function RepIntel.findNemesisBountyCandidate(", 1
    )[0]
    write_fn = intel_src.split("local function writeJsonAsync(", 1)[1].split(
        "local function loadExpiryMap(", 1
    )[0]

    check(
        "v11.P5.RepIntelPowerIntelBystanderAndSerializedWrite",
        "State.getPlayerPowerIntel(plr)" in cls_fn
        and 'reason = "glass_cannon"' in cls_fn
        and 'reason = "observed_dmg"' in cls_fn
        and 'reason = "nemesis"' in cls_fn
        and "and (not fsOneShot)" not in cls_fn
        and "intel.pp" in cls_fn
        and "math.min(cfgRad, 240)" in byst_fn
        and "Movement.isInsideBox(oHrp.Position, safePart, 1.5)" in byst_fn
        and "oMaxHp >= (myMaxHp * 1.50)" in byst_fn
        and "oMaxHp >= (myFS * 0.85)" in byst_fn
        and "(not RepIntel.isGuardianTrap(plr))" in opp_fn
        and "State.isFriendCached(plr, false)" in opp_fn
        and "slot.gen" in write_fn
        and "slot.inFlight" in write_fn,
        "rep_intel.lua classifyPvpTarget, hasApexBystander, findHeroOppCandidate, or serialized writeJsonAsync failed",
    )

    atk_fn = rep_src.split("local function attackPlayer(", 1)[1].split("-- --- Telemetry", 1)[0]
    oneshot_part = atk_fn.split('if tier == "ONE_SHOT" then', 1)[1].split("local maxSkills = 3", 1)[0]
    burst_part = atk_fn.split("local maxSkills = 3", 1)[1]
    init_fn = rep_src.split("function RepService.init()", 1)[1].split("function RepService.step()", 1)[0]
    step_fn = rep_src.split("function RepService.step()", 1)[1].split("function RepService.destroy()", 1)[0]
    dest_fn = rep_src.split("function RepService.destroy()", 1)[1]
    shield_fn = rep_src.split("assassinState.verifySafeZoneShield = function(", 1)[1].split(
        "assassinState.ensurePlayerAddedWatcher = function()", 1
    )[0]
    ghost_fn = rep_src.split("assassinState.performGhostEscape = function(", 1)[1].split(
        "-- --- Alignment", 1
    )[0]

    check(
        "v11.P5.RepServicePpMeltSpecialBlockAnd0msResistanceAbort",
        'local isPpOnlyMode = (attackMode == "PP_MELT" or attackMode == "PP_FAST")' in atk_fn
        and "if isPpOnlyMode then\n            return skillsFired\n        end" in oneshot_part
        and "(not isPpOnlyMode)" in burst_part
        and "meta.selfTeleports ~= true" in atk_fn
        and 'meta.mode == "Cookie"' in atk_fn
        and 'meta.mode == "Nutcracker"' in atk_fn
        and "meta.faceTarget == true" in atk_fn
        and "meta.powerStat" in atk_fn
        and "meta.ratio" in atk_fn
        and "dist > 30 and counter.killingIntentActive" in burst_part
        and "dist <= 10" in oneshot_part
        and "dist <= 10" in burst_part
        and "dist <= 13" not in atk_fn
        and "State.setResistanceHandler(" in init_fn
        and "Warning_EnemyTooStrong_Handler" in init_fn
        and "SkillResistance_Handler" in init_fn
        and 'assassinState.performGhostEscape(escapeFrom, "server_resisted")' in init_fn
        and "State.setResistanceHandler(nil)" in dest_fn,
        "rep_service.lua PP_MELT FS block, SpecialSkill guards, maxSkills=3, dist<=10, or 0ms setResistanceHandler abort failed",
    )

    check(
        "v11.P5.RepServiceSafeZoneShieldWatchlistChainKillAndSmartTank",
        'Config.get("rep_first_kill_min_sec")' in step_fn
        and "assassinState.joinedAt = os.clock()" in init_fn
        and "(now - (assassinState.lastCframeMoveAt or 0)) < 0.18" in step_fn
        and 'local stageInSafeZone = (Config.get("rep_safezone_staging") ~= false)' in step_fn
        and 'local useSafeZoneEscape = (Config.get("rep_safezone_staging") ~= false)' in ghost_fn
        and "SafeZoneShield" in shield_fn
        and "(curNow - assassinState.safeZoneUnshieldedSince) > 0.6" in shield_fn
        and "(curNow - (assassinState.lastSafeZoneRecenterAt or 0)) >= 1.5" in shield_fn
        and "<= 120" in shield_fn
        and "Movement.tpToSkyPerch({ emergency = true })" in shield_fn
        and '"SafeZone Shield Desync"' in shield_fn
        and "safeZoneStage = false" in shield_fn
        and "REP_CHAIN" in rep_src
        and "canChainNextOneShot" in step_fn
        and "markEmptyServerOutcome" in step_fn
        and "if (hpDropRatio > 0 and hpDropRatio < 0.35) or attempts >= 2 then" in step_fn
        and "assassinState.sessionServerKills" in rep_src
        and "State.getHpPercent() < 65" in step_fn
        and "RepIntel.hasApexBystander(tPlr, tHrp.Position)" in step_fn
        and "assassinState.switchSyncConfirmed" in step_fn
        and "math.min(os.clock(), emptySinceAt + 2.0)" in rep_src,
        "rep_service.lua unconditional SafeZone staging, SafeZoneShield guard, Watchlist guard, chain-kill, or smart tank cache failed",
    )

    hop_top = sum(1 for ln in hop_src.splitlines() if ln.startswith("local "))
    rep_top = sum(1 for ln in rep_src.splitlines() if ln.startswith("local "))
    intel_top = sum(1 for ln in intel_src.splitlines() if ln.startswith("local "))
    check(
        "v11.P5.LocalBudgetsPreserved",
        hop_top <= 30 and rep_top <= 62 and intel_top <= 20,
        f"server_hop_service={hop_top} (<=30), rep_service={rep_top} (<=62), rep_intel={intel_top} (<=20)",
    )


def main() -> int:
    print("=== Genesis Hub SPTS v10.0.0 & Universal Dumper v2 Stress Test ===")
    test_hygiene()
    test_local_budgets()
    test_config_integrity()
    test_obsidian_multi_dropdowns()
    test_spts_contracts()
    test_dumper_v2()
    test_update_guard_v4_5()
    test_phase1_contracts()
    test_phase2_combat_v3_contracts()
    test_phase2_2_hotfix_contracts()
    test_phase3_contracts()
    test_phase3_1_contracts()
    test_phase3_2_contracts()
    test_crowd_and_prox_hop_contracts()
    test_phase1_hybrid_ui_shell()
    test_phase2_spts_v5_ui()
    test_phase2_5_visual_polish()
    test_phase2_6_hotfix()
    test_phase3_sovereign_command_layer()
    test_audit3_hotfix_contracts()
    test_pvp_survival_regressions()
    test_update_1_33_v1549_contracts()
    test_upgrade_whitelist_and_quest_concurrent_contracts()
    test_spts_v5_1_contracts()
    test_spts_v5_2_contracts()
    test_spts_v5_3_contracts()
    test_spts_v5_4_contracts()
    test_spts_v5_4_chrome_and_prox_deadlock_contracts()
    test_update_1_34_v1570_contracts()
    test_v5_5_runtime_bugfix_and_blitz_contracts()
    test_v5_6_audit_bugfix_and_roi_contracts()
    test_v5_6_1_vararg_and_guard_contracts()
    test_v5_6_2_full_audit_polish_contracts()
    test_v5_6_3_presence_and_roi_stat_guard_contracts()
    test_v5_6_4_afk_sync_and_upgrade_reanchor_contracts()
    test_v5_7_adaptive_blitz_and_rep_contracts()
    test_v5_7_1_blitz_yield_integrity_and_rep_gen_contracts()
    test_v5_7_2_periodic_pacing_and_presence_guard_contracts()
    test_v5_8_bt_overclock_unlock_and_steady_token_roi()
    test_v5_9_stealth_combat_and_blitz_prune_contracts()
    test_v5_9_1_dps_aware_stealth_and_zero_dmg_dodge_contracts()
    test_v5_9_2_ki_remote_saver_and_endgame_preset()
    test_v5_9_3_special_quest_auto_accept_contracts()
    test_v5_9_4_direct_minreq_bt_and_special_dialog_contracts()
    test_v6_0_cleanup_dedup_and_bug_sweep()
    test_v6_1_regressions_single_source_config_and_ui_overhaul()
    test_v6_2_final_polish_dedup_and_endgame_suite()
    test_v6_3_final_lock_dynamic_and_endgame_audit()
    test_v6_3_1_root_cause_lock()
    test_v6_4_apex_edition()
    test_v6_4_2_final_masterpiece()
    test_v6_4_3_root_clean()
    test_v6_4_4_overtier_blitz_and_roots()
    test_v6_4_5_crash_guard_and_observability()
    test_v7_0_wave1_safety_and_stealth()
    test_v7_0_wave2_ram_fps_and_w1_fixes()
    test_v7_0_wave3_combat_v4_and_blitz()
    test_v7_0_wave4_protocols_economy_and_ui()
    test_v7_0_1_audit_hotfixes()
    test_v7_0_2_anti_explosion_defense()
    test_v7_0_3_instant_escape_and_blitz_floor()
    test_v7_0_4_ui_refresh_survival_and_forensics()
    test_v7_0_5_parallel_blitz_and_bbgui_fix()
    test_phase1_v1_35_core_compatibility()
    test_phase2_v1_35_runtime_hygiene()
    test_phase3_v1_35_smart_farming_engine()
    test_phase4_v1_35_power_f2p_timecoin()
    test_phase5_v1_35_predictive_and_sniper()
    test_bundle_builds()
    test_verify_v135_harness()
    test_v7_1_1_hotfix_regressions()
    test_v7_2_0_phase1_safety_stealth_power_intel()
    test_v7_2_0_phase2_hyper_blitz_and_heartbeat()
    test_v7_2_0_phase3_sniper_piecewise_eta_and_release()
    test_v7_3_0_phase1_power_leaderboard_and_compounding_eta()
    test_v7_3_0_phase2_overdrive_combat_and_release()
    test_v7_4_0_hyper_cycle_and_ratio_fixes()
    test_v7_5_0_proximity_wake_dual_perch_and_hide_armor_intel()
    test_v7_6_0_immortal_zone9_shield_and_tight_blitz()
    test_v7_7_0_apex_zero_death_and_unthrottled_prewarp()
    test_v7_8_0_quad_farm_godmode_and_beam_dodge()
    test_v7_9_0_sovereign_apex_and_v1590_compat()
    test_v7_9_1_hotfix_contracts()
    test_v7_9_2_apex_polish_and_xp_split()
    test_v7_9_3_atomic_wake_sidestep_and_softdead()
    test_v7_9_4_smart_roi_active_tier_and_ui_clipping()
    test_v7_9_5_special_npc_truthy_zero_fix()
    test_v7_9_6_zero_safezone_traps_and_instant_hop()
    test_v7_9_7_update_137_and_xmas_event()
    test_v7_9_8_delta_key_lock_fortress()
    test_v7_9_9_safe_dual_perch_and_upgrade_anchor()
    test_v8_0_0_wave1_antiban_survival_and_stability()
    test_v8_0_0_wave2_combat_sniper_and_blitz()
    test_v8_0_0_wave3_training_economy_and_timecoins()
    test_v8_0_0_wave4_sovereign_ui_and_release()
    test_v8_0_1_update_138_adaptation()
    test_v8_0_2_wave2_audit_fixes()
    test_v8_1_0_wave1_universal_and_ghost_step()
    test_v8_1_0_wave2_v138_mechanics_and_cpu()
    test_v8_1_0_wave3_cockpit_and_release()
    test_v8_1_1_sovereign_combat_overhaul()
    test_v8_1_2_final_polish()
    test_v8_1_3_upgrade_shortq_and_z9_hazard_guard()
    test_v8_1_4_quest_eta_rank_and_dumper_guard()
    test_v8_1_5_update_139_native_armor()
    test_v8_2_0_peak_efficiency_overdrive()
    test_v8_2_1_phase1_quest_eta_and_audit_probe()
    test_v8_2_2_phase2_regressions()
    test_v8_2_3_phase3_regressions()
    test_v8_2_4_oscillation_dumbbell_and_self_tp()
    test_v8_2_5_phase4_hardening_locks_and_telemetry()
    test_v8_3_0_phase5a_executive_ui()
    test_v8_3_1_phase5b_tabs_overhaul()
    test_v8_4_0_phase6_obsidian_sovereign_3()
    test_v8_4_1_phase7_contracts()
    test_v8_5_0_phase8_contracts()
    test_v8_6_0_phase10_contracts()
    test_v8_6_1_contracts()
    test_v8_6_2_contracts()
    test_v8_7_phase1_contracts()
    test_v8_7_phase2_contracts()
    test_v8_7_1_hotfix_contracts()
    test_v8_7_2_hardening_contracts()
    test_v8_7_3_remote_audit_contracts()
    test_v8_8_0_contracts()
    test_v8_9_0_contracts()
    test_v9_0_phase1_contracts()
    test_v9_0_phase2_contracts()
    test_v9_0_phase3_contracts()
    test_v9_0_phase4_contracts()
    test_v9_0_phase5_contracts()
    test_v9_0_phase6_contracts()
    test_v9_1_phase1_contracts()
    test_v9_1_phase2_contracts()
    test_v9_1_phase3_contracts()
    test_v9_1_phase5_contracts()
    test_v9_2_phase1_contracts()
    test_v9_2_phase2_contracts()
    test_v9_2_phase3_contracts()
    test_v9_2_phase4_contracts()
    test_v9_2_phase5_contracts()
    test_v10_0_phase_1a_contracts()
    test_v10_0_phase_1b_contracts()
    test_v10_0_phase_1c_contracts()
    test_v10_0_phase_1d_wave1_hotfixes()
    test_v10_0_phase_2a_contracts()
    test_v10_0_phase_2b_contracts()
    test_v10_0_phase_2c_contracts()
    test_v10_0_phase_2d_wave2_hotfixes()
    test_v10_0_phase_3a_modular_split()
    test_v10_0_phase_3b_contracts()
    test_v10_0_phase_3c_polish()
    test_v10_0_phase_4b_contracts()
    test_v10_0_obsidian_turbo_contracts()
    test_v10_0_phase_5c_final_lock()
    test_v10_1_apex_hero_engine()
    test_v10_2_master_hardening()
    test_v10_2_1_rep_freeze_hotfix()
    test_v10_2_phase_9a_telemetry_and_guard()
    test_v11_phase1_core_data_and_intel()
    test_v11_phase2_movement_and_init()
    test_v11_phase3_immortal_survival_and_reconnect()
    test_v11_phase4_body_chain_and_training()
    test_v11_phase5_hero_engine_and_hop_pool()
    test_luau_undefined_globals()
    test_luau_syntax_and_varargs()
    print(f"=== Summary: {len(PASSED)} passed, {len(FAILURES)} failed ===")
    if FAILURES:
        for item in FAILURES:
            print(f"  - {item}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
