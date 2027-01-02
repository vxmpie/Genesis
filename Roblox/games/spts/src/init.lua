-- --- Singleton Session Guard ---
_G.GenesisSessionToken = (_G.GenesisSessionToken or 0) + 1
local sessionToken = _G.GenesisSessionToken

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local AutoBest = require("services/auto_best")
local CombatService = require("services/combat_service")
local DodgeService = require("services/dodge_service")
local GearService = require("services/gear_service")
local KillLogService = require("services/killlog_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local RadarService = require("services/radar_service")
local RepService = require("services/rep_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local UI = require("ui")
local okVerify, VerifyV135 = pcall(require, "verify_v135")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Teardown ---
if type(_G.GenesisUnload) == "function" then
    pcall(_G.GenesisUnload)
end

local function unload()
    State.running = false
    pcall(Config.flushIfDirty, true)
    if type(Registry.saveEmpiricalCadence) == "function" then
        pcall(Registry.saveEmpiricalCadence, true)
    end
    pcall(TrainService.destroy)
    pcall(CombatService.destroy)
    pcall(DodgeService.destroy)
    pcall(RepService.destroy)
    pcall(QuestService.destroy)
    pcall(UpgradeService.destroy)
    pcall(GearService.destroy)
    pcall(KillLogService.destroy)
    pcall(RadarService.destroy)
    pcall(PerfService.destroy)
    pcall(function()
        local bs = require("services/brain_service")
        if type(bs) == "table" and type(bs.destroy) == "function" then
            bs.destroy()
        end
    end)
    pcall(Watcher.destroy)
    pcall(Movement.cleanup)
    pcall(UI.destroy)
    pcall(State.destroy)
    if type(_G.GenesisReconnectStop) == "function" then
        pcall(_G.GenesisReconnectStop, _G.GenesisReconnectSessionToken)
    end
    if _G.GenesisUnload == unload then
        _G.GenesisUnload = nil
    end
end

_G.GenesisUnload = unload

-- --- Bootstrap ---
State.init()
Watcher.init()
Registry.ensurePopulated()
State.setPaused(Config.get("pause_all") == true or State.updateGuardPaused == true)
PerfService.init()
KillLogService.init()
CombatService.init()
DodgeService.init()
DodgeService.setCounterHandler(function(attackerPlr, reason)
    if not attackerPlr then
        return false
    end
    local aliveStatus = type(TrainService.getAliveInsuranceStatus) == "function"
        and TrainService.getAliveInsuranceStatus() or nil
    local aliveDefcon = (type(aliveStatus) == "table" and tonumber(aliveStatus.defcon)) or 0
    if aliveDefcon == 1 then
        return false
    end
    local myMaxHp = 0
    if type(State.getPlayerRealMaxHp) == "function" then
        local lp = game:GetService("Players").LocalPlayer
        myMaxHp = tonumber(State.getPlayerRealMaxHp(lp)) or 0
    end
    if myMaxHp <= 0 then
        myMaxHp = (tonumber(State.getStat("BT")) or 0) * 10
    end
    local observedDmg = type(State.getObservedPlayerDamage) == "function"
        and (tonumber(State.getObservedPlayerDamage(attackerPlr)) or 0) or 0
    if myMaxHp > 0 and observedDmg >= myMaxHp * 0.20 then
        return false
    end
    local intel = type(State.getPlayerPowerIntel) == "function"
        and State.getPlayerPowerIntel(attackerPlr) or nil
    if type(intel) == "table" and intel.isGlassCannon == true then
        return false
    end
    local info = RadarService.inspectPlayer(attackerPlr)
    if type(info) == "table"
        and (info.verdict == "YOU CAN 1-SHOT (FS)" or info.verdict == "YOU CAN MELT (PP)")
    then
        return RepService.engageCounterTarget(attackerPlr, Config.get("surv_auto_counter_timeout"), reason)
    end
    return false
end)
DodgeService.setCampHoldHandler(function(durationSec, reason)
    if type(TrainService.setProxDodgeHold) == "function" then
        TrainService.setProxDodgeHold(durationSec, reason)
    end
end)
if type(DodgeService.setRepThreatEvadedHandler) == "function" then
    DodgeService.setRepThreatEvadedHandler(function(attackerPlr, reason)
        return RepService.notifyThreatEvaded(attackerPlr, reason)
    end)
end
if type(RepService.setAutoPivotHandler) == "function" then
    RepService.setAutoPivotHandler(function(curTier, targetTier)
        local res = AutoBest.apply(UI.hub, UI.ctx, "best_afk")
        Watcher.recordAction(
            "REP_PIVOT",
            string.format("Auto-Pivot Tier %s/%s -> best_afk (%s)", tostring(curTier), tostring(targetTier), tostring(type(res) == "table" and res.ok == true))
        )
        Config.flushIfDirty(true)
    end)
end
TrainService.ensureWarnWatcher()
TrainService.setFarmZoneSidestepHandler(CombatService.sidestepCurrentZone)
TrainService.setZonePushProvider(CombatService.getNextLockedZoneInfo)
QuestService.setMobFarmableChecker(CombatService.hasAnySafeMobZone)
Watcher.setRecoveryHandlers({
    onSoftHeal = function()
        if State.isCombatEngaged == true
            or State.isRepAmbushing == true
            or State.isUltraInstinctDodging == true
        then
            return
        end
        if not State.acquireActionLock("soft_heal", 4.0) then
            return
        end
        local okHeal, errHeal = pcall(function()
            Registry.refresh()
            Movement.invalidateBoundsCache()
            CombatService.cleanupIfIdle()
            TrainService.unequipTrainingLocks()
            TrainService.unequipDumbbellIfNeeded(true)
            TrainService.unequipChainIfNeeded()
            TrainService.resetWeightSessionCap()
        end)
        State.releaseActionLock("soft_heal")
        if not okHeal then
            Watcher.recordRuntimeError("soft_heal", errHeal)
        end
    end,
    onServerHop = function(reason)
        local repActive = Config.get("rep_enabled") == true
        pcall(function()
            TrainService.triggerServerHop(reason, {
                isCrowdHop = false,
                preferHighPop = repActive,
                fallbackMode = repActive and "High-Pop" or "Any Low-Pop",
            })
        end)
    end,
})

UI.init(unload)

if _G.GenesisSessionToken ~= sessionToken then
    pcall(unload)
    return
end

task.wait(0.35)

if _G.GenesisSessionToken ~= sessionToken or not State.running then
    pcall(unload)
    return
end

State.setPaused(Config.get("pause_all") == true or State.updateGuardPaused == true)
Watcher.recordAction("BOOT", "Genesis Hub SPTS " .. tostring((okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v10.0.0") .. " initialized")
Watcher.dumpNow()

task.spawn(function()
    local needOptimalSync = Config.get("perf_extreme_afk") == true
    local needRestorePopups = Config.get("perf_silence_game_popups") == false
    if not needOptimalSync and not needRestorePopups then
        return
    end
    local deadline = os.clock() + 15
    while State.running and _G.GenesisSessionToken == sessionToken and not State.isSaveLoaded() and os.clock() < deadline do
        task.wait(0.5)
    end
    if State.running and _G.GenesisSessionToken == sessionToken and State.isSaveLoaded() then
        if Config.get("perf_extreme_afk") == true then
            pcall(TrainService.syncOptimalGameSettingsIfNeeded)
        end
        if Config.get("perf_silence_game_popups") == false then
            pcall(TrainService.applySilencePopupSettings, false)
        end
    end
end)

local function syncPatchToUi(patch)
    if type(patch) ~= "table" then
        return
    end
    if type(UI.syncConfigToUi) == "function" then
        pcall(UI.syncConfigToUi, patch)
    end
    local hub = UI.hub
    local ctx = UI.ctx
    if type(hub) ~= "table" then
        return
    end
    local prevSup = type(ctx) == "table" and ctx.suppressDynamicCallback or false
    if type(ctx) == "table" then
        ctx.suppressDynamicCallback = true
    end
    pcall(function()
        for k, v in pairs(patch) do
            if type(hub.setControlValue) == "function" then
                pcall(hub.setControlValue, hub, k, v, true)
            elseif type(v) == "boolean" then
                local tog = hub.Toggles and hub.Toggles[k]
                if tog and type(tog.SetValue) == "function" then
                    pcall(tog.SetValue, tog, v)
                end
            elseif type(v) == "string" or type(v) == "number" then
                local opt = hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    pcall(opt.SetValue, opt, v)
                end
            end
        end
        if hub.Toggles then
            if patch.tr_enabled ~= nil and hub.Toggles.dash_tr_enabled and type(hub.Toggles.dash_tr_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_tr_enabled.SetValue, hub.Toggles.dash_tr_enabled, patch.tr_enabled == true)
            end
            if patch.cb_enabled ~= nil and hub.Toggles.dash_cb_enabled and type(hub.Toggles.dash_cb_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_cb_enabled.SetValue, hub.Toggles.dash_cb_enabled, patch.cb_enabled == true)
            end
        end
    end)
    if type(ctx) == "table" then
        ctx.suppressDynamicCallback = prevSup == true
    end
end

local REMOTE_SET_MODE_PATCHES = {
    blitz = { tr_enabled = false, cb_enabled = true, cb_zone_mode = "Shard Blitz (All Safe)", cb_prioritize_mob_over_train = true, rep_enabled = false, cb_hunt_index_enabled = false, event_xmas_auto_enabled = false },
    train_fs = { tr_enabled = true, cb_enabled = false, tr_mode = "Single Stat", tr_stat = "FS", rep_enabled = false, cb_hunt_index_enabled = false, event_xmas_auto_enabled = false },
    train_bt = { tr_enabled = true, cb_enabled = false, tr_mode = "Single Stat", tr_stat = "BT", rep_enabled = false, cb_hunt_index_enabled = false, event_xmas_auto_enabled = false },
    train_pp = { tr_enabled = true, cb_enabled = false, tr_mode = "Single Stat", tr_stat = "PP", rep_enabled = false, cb_hunt_index_enabled = false, event_xmas_auto_enabled = false },
    quest_auto = { tr_enabled = true, cb_enabled = false, tr_mode = "Quest Priority Auto", rep_enabled = false, cb_hunt_index_enabled = false, event_xmas_auto_enabled = false },
}

local function handleRemoteCommand(action, args)
    local a = type(args) == "table" and args or {}
    if action == "auto_best" then
        local rawProf = a.profile or a.preset
        local profile = (type(rawProf) == "string" and #rawProf > 0) and rawProf or "best_afk"
        local res = AutoBest.apply(UI.hub, UI.ctx, profile)
        return res.ok == true, tostring(res.summary or res.error or "auto_best")
    elseif action == "set_mode" then
        local modeKey = tostring(a.mode or "")
        local patch = REMOTE_SET_MODE_PATCHES[modeKey]
        if not patch then
            return false, "invalid_mode:" .. modeKey
        end
        for k, v in pairs(patch) do
            Config.set(k, v)
        end
        syncPatchToUi(patch)
        Config.flushIfDirty(true)
        return true, "mode=" .. modeKey
    elseif action == "toggle_pause" then
        local nextVal = (type(a.paused) == "boolean") and a.paused or (not (Config.get("pause_all") == true))
        Config.set("pause_all", nextVal)
        State.setPaused(nextVal or State.updateGuardPaused == true)
        syncPatchToUi({ pause_all = nextVal })
        Config.flushIfDirty(true)
        return true, "paused=" .. tostring(nextVal)
    elseif action == "toggle_extreme_afk" then
        local nextVal = (type(a.enabled) == "boolean") and a.enabled or (not (Config.get("perf_extreme_afk") == true))
        Config.set("perf_extreme_afk", nextVal)
        PerfService.applyExtremeAfk(nextVal)
        syncPatchToUi({ perf_extreme_afk = nextVal })
        Config.flushIfDirty(true)
        return true, "extreme_afk=" .. tostring(nextVal)
    elseif action == "toggle_3d" then
        local nextVal = (type(a.disabled) == "boolean") and a.disabled or (not (Config.get("perf_3d_disabled") == true))
        Config.set("perf_3d_disabled", nextVal)
        PerfService.set3dRenderDisabled(nextVal)
        syncPatchToUi({ perf_3d_disabled = nextVal })
        if UI.ctx and UI.ctx.afkOverlay and type(UI.ctx.afkOverlay.setVisible) == "function" then
            pcall(UI.ctx.afkOverlay.setVisible, UI.ctx.afkOverlay, nextVal == true)
        end
        Config.flushIfDirty(true)
        return true, "3d_disabled=" .. tostring(nextVal)
    elseif action == "run_selftest" then
        local okSt, summary = Watcher.runSelfTest({
            State = State,
            Registry = Registry,
            Config = Config,
            TrainService = TrainService,
            CombatService = CombatService,
            RepService = RepService,
            QuestService = QuestService,
            UpgradeService = UpgradeService,
            GearService = GearService,
            KillLogService = KillLogService,
            RadarService = RadarService,
            PerfService = PerfService,
            getChromeDiagnostics = (UI.hub and type(UI.hub.getChromeDiagnostics) == "function") and function()
                return UI.hub:getChromeDiagnostics()
            end or nil,
        })
        return okSt == true, tostring(summary or "selftest_done")
    elseif action == "run_full_audit" then
        if not okVerify or type(VerifyV135) ~= "table" then
            return false, "verify_v135_unavailable"
        end
        return "async", function()
            local fullServices = {
                State = State,
                Registry = Registry,
                Config = Config,
                TrainService = TrainService,
                CombatService = CombatService,
                RepService = RepService,
                QuestService = QuestService,
                UpgradeService = UpgradeService,
                GearService = GearService,
                KillLogService = KillLogService,
                RadarService = RadarService,
                PerfService = PerfService,
                DodgeService = DodgeService,
                universalAlive = (UI.universalCtrl ~= nil) or (UI._mounted ~= true),
                kpiGridReady = (UI.ctx and (UI.ctx.kpiGrid ~= nil or UI.ctx.cmdKpiGrid ~= nil)) or false,
                getInstanceCount = UI.getInstanceCount,
                getChromeDiagnostics = (UI.hub and type(UI.hub.getChromeDiagnostics) == "function") and function()
                    return UI.hub:getChromeDiagnostics()
                end or nil,
            }
            Config.flushIfDirty(true)
            local vOk, _vSum, vRep = VerifyV135.run(fullServices)
            local pOk, _pSum, pRep = VerifyV135.runFullAuditProbe(fullServices)
            pcall(Watcher.dumpNow)
            local stPass = (type(vRep) == "table" and type(vRep.health) == "table" and tonumber(vRep.health.passed)) or 0
            local stFail = (type(vRep) == "table" and type(vRep.health) == "table" and tonumber(vRep.health.failed)) or 0
            local vPass = (type(vRep) == "table" and tonumber(vRep.passed)) or 0
            local vFail = (type(vRep) == "table" and tonumber(vRep.failed)) or 0
            local pPass = (type(pRep) == "table" and tonumber(pRep.passed)) or 0
            local pFail = (type(pRep) == "table" and tonumber(pRep.failed)) or 0
            local rtErr = select(1, Watcher.getRuntimeErrorTotal())
            local summary = string.format(
                "ST:%d/%d | V:%d/%d | P:%d/%d | Err:%d",
                stPass,
                stPass + stFail,
                vPass,
                vPass + vFail,
                pPass,
                pPass + pFail,
                rtErr
            )
            return (vOk == true and pOk == true and rtErr == 0), summary
        end
    end
    return false, "action_not_allowlisted:" .. tostring(action)
end

local function profileCall(bucket, fn)
    local t0 = os.clock()
    local ok, res = pcall(fn)
    Watcher.recordTiming(bucket, os.clock() - t0)
    if not ok then
        Watcher.recordRuntimeError(bucket, res)
    end
    return ok, res
end

-- --- Control Plane & Telemetry Loop (0.35s, non-blocking) ---
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        profileCall("remote_cmd", function()
            Watcher.pollRemoteCommand(handleRemoteCommand)
        end)
        profileCall("rolling_stats", function()
            State.sampleRollingStats(false)
        end)
        profileCall("killlog_step", KillLogService.step)
        profileCall("watcher_dump", Watcher.stepAutoDump)
        profileCall("config_flush", function()
            Config.flushIfDirty(false)
        end)
        if type(State.stepDeepLeaderboardScan) == "function" then
            profileCall("deep_lb_scan", State.stepDeepLeaderboardScan)
        end
        task.wait(0.35)
    end
end)

-- --- World Maintenance Loop (0.50s) ---
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        profileCall("perf_fast", PerfService.stepFast)
        if not State.paused then
            if not State.isActionLockedByOther("quest_auto") then
                profileCall("quest_auto", function()
                    if State.acquireActionLock("quest_auto", 3.0) then
                        local okQ, errQ = pcall(QuestService.stepAuto)
                        State.releaseActionLock("quest_auto")
                        if not okQ then
                            error(errQ)
                        end
                    end
                end)
            end
            profileCall("upgrade_auto", UpgradeService.stepAuto)
            profileCall("gear_auto", GearService.stepAuto)
            profileCall("rate_watchdog", Watcher.stepRateWatchdog)
        end
        task.wait(0.50)
    end
end)

-- --- Precision Dumbbell Heartbeat Loop (0.04s active / 0.25s idle) ---
task.spawn(function()
    while State.running and _G.GenesisSessionToken == sessionToken do
        local dumbbellActive = (not State.paused)
            and State.isEvading ~= true
            and State.isUltraInstinctDodging ~= true
            and State.isCounterAttacking ~= true
            and State.isHopShieldActive ~= true
            and (not State.isProxDodgeActive)
            and (not State.isRepAmbushing)
            and (State.isDumbbellMobSync == true
                or TrainService.shouldCombatDumbbellFallback() == true
                or (Config.get("tr_enabled") == true
                    and State.activeTrainStat == "FS"
                    and TrainService.hasUnlockedDumbbell() == true)
                or (Config.get("rep_enabled") == true
                    and Config.get("rep_idle_dumbbell") ~= false
                    and State.isCombatEngaged ~= true
                    and TrainService.hasUnlockedDumbbell() == true))
        if dumbbellActive then
            local okHb, errHb = pcall(TrainService.stepPrecisionDumbbellHeartbeat)
            if not okHb then
                Watcher.recordRuntimeError("dumbbell_heartbeat", errHb)
            end
            task.wait(0.04)
        else
            task.wait(0.25)
        end
    end
end)

-- --- Action & World Loop (0.12s combat / 0.35s idle) ---
task.spawn(function()
    local wasHandlingRep = false
    local heroStallState = {
        jobId = tostring(game.JobId or ""),
        lastRepKills = tonumber(State.repKills) or 0,
        lastRepKillAt = os.clock(),
        lastCheckAt = 0,
    }
    while State.running and _G.GenesisSessionToken == sessionToken do
        local tickDelay = 0.35
        local okLoop, errLoop = xpcall(function()
            local okBoot, handledBoot = profileCall("boot_notices", TrainService.stepBootAndNotices)
            if not (okBoot and handledBoot == true) and not State.paused then
                local okSurv, handledSurv = profileCall("survival", TrainService.stepSurvival)
                if okSurv and handledSurv == true then
                    wasHandlingRep = false
                    State.isDumbbellMobSync = false
                    State.isCombatEngaged = false
                    State.isRepAmbushing = false
                    pcall(function()
                        CombatService.resetTransientState()
                    end)
                else
                    local okDodge, handledDodge = profileCall("dodge", DodgeService.step)
                    if okDodge and handledDodge == true then
                        wasHandlingRep = false
                        State.isDumbbellMobSync = false
                        State.isCombatEngaged = false
                        State.isRepAmbushing = false
                        pcall(function()
                            CombatService.resetTransientState()
                        end)
                    elseif State.isQuestTalking == true then
                        wasHandlingRep = false
                        State.isDumbbellMobSync = false
                        State.isCombatEngaged = false
                        State.isRepAmbushing = false
                        pcall(function()
                            CombatService.resetTransientState()
                        end)
                        State.setDoing("Quest: Talking to " .. tostring(State.questTalkTarget or "NPC"), "Quest")
                    elseif State.isRollingPack == true then
                        wasHandlingRep = false
                        State.isDumbbellMobSync = false
                        State.isCombatEngaged = false
                        State.isRepAmbushing = false
                        pcall(function()
                            CombatService.resetTransientState()
                        end)
                        State.setDoing("Gear: Rolling Pack", "Gear")
                    else
                        if not State.isActionLockedByOther("action_loop") and State.acquireActionLock("action_loop", 2.0) then
                            local okAct, errAct = pcall(function()
                                local handledRep = false
                                if RepService.needsStep() then
                                    local okRep, resRep = profileCall("rep_hunter", RepService.step)
                                    handledRep = okRep and resRep == true
                                    if handledRep and not wasHandlingRep then
                                        pcall(function()
                                            CombatService.resetTransientState()
                                        end)
                                    end
                                end
                                wasHandlingRep = handledRep
                                if handledRep then
                                    State.isDumbbellMobSync = false
                                    if State.isCombatEngaged ~= true then
                                        profileCall("concurrent_ms_jf", TrainService.stepConcurrentMsJf)
                                    end
                                elseif State.isRepQuestDetour == true then
                                    local qHas, qKind, qLabel = QuestService.hasActionablePeriodicQuest()
                                    if qHas ~= true then
                                        State.isRepQuestDetour = false
                                        State.isDumbbellMobSync = false
                                        CombatService.cleanupIfIdle()
                                        TrainService.cleanupIfIdle()
                                    else
                                        if qKind == "Mob" then
                                            if CombatService.hasAnySafeMobZone() == true then
                                                State.isDumbbellMobSync = true
                                                local okCb, handledCb = profileCall("combat", CombatService.step)
                                                if (not okCb) or (handledCb ~= true) then
                                                    State.setDoing("Quest Detour (Mob): " .. tostring(qLabel or ""), "Quest")
                                                end
                                            else
                                                State.isDumbbellMobSync = false
                                                State.isRepQuestDetour = false
                                                CombatService.cleanupIfIdle()
                                            end
                                        elseif qKind == "Stat" then
                                            State.isDumbbellMobSync = false
                                            CombatService.cleanupIfIdle()
                                            profileCall("train", TrainService.step)
                                        else
                                            State.isRepQuestDetour = false
                                            State.isDumbbellMobSync = false
                                            CombatService.cleanupIfIdle()
                                        end
                                        profileCall("concurrent_ms_jf", TrainService.stepConcurrentMsJf)
                                    end
                                else
                                    local handledXmas = false
                                    if Config.get("event_xmas_auto_enabled") == true then
                                        local okEv, evBusy = profileCall("combat", CombatService.stepChristmasEventPilot)
                                        handledXmas = okEv and evBusy == true
                                    end
                                    if handledXmas then
                                        State.isDumbbellMobSync = false
                                    else
                                        State.isDumbbellMobSync = TrainService.shouldDumbbellFarmMobs()
                                        local trMode = Config.get("tr_mode")
                                        local questOverrideActive = Config.get("tr_enabled") == true
                                            and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
                                            and Config.get("cb_quest_override") == true
                                            and CombatService.getQuestMobZoneId() ~= nil
                                        local autoFinishSafeIndexActive = CombatService.isAutoFinishSafeIndexActive() == true
                                        local mobTakesPriority = (Config.get("tr_enabled") ~= true)
                                            or (Config.get("cb_prioritize_mob_over_train") == true)
                                            or questOverrideActive
                                            or autoFinishSafeIndexActive
                                            or (State.isDumbbellMobSync == true)
                                        local runningCombat = CombatService.hasActiveWork() and mobTakesPriority
                                        if runningCombat then
                                            local okCb, handledCb = profileCall("combat", CombatService.step)
                                            if Config.get("tr_enabled") == true and ((not okCb) or (handledCb ~= true)) then
                                                profileCall("train", TrainService.step)
                                            end
                                        else
                                            CombatService.cleanupIfIdle()
                                            if Config.get("tr_enabled") == true then
                                                profileCall("train", TrainService.step)
                                            else
                                                if not TrainService.shouldCombatDumbbellFallback() then
                                                    TrainService.cleanupIfIdle()
                                                end
                                                State.setDoing("Idle", "Idle")
                                            end
                                        end
                                        profileCall("concurrent_ms_jf", TrainService.stepConcurrentMsJf)
                                    end
                                end
                            end)
                            State.releaseActionLock("action_loop")
                            if not okAct then
                                Watcher.recordRuntimeError("action_loop", errAct)
                            end
                        end
                    end
                end
            end
            local nowLoop = os.clock()
            local curJobId = tostring(game.JobId or "")
            local curRepKills = tonumber(State.repKills) or 0
            local deltaKeyLocked = (type(State.isDeltaKeyLocked) == "function" and State.isDeltaKeyLocked() == true)
            if curJobId ~= heroStallState.jobId then
                heroStallState.jobId = curJobId
                heroStallState.lastRepKills = curRepKills
                heroStallState.lastRepKillAt = nowLoop
            else
                if State.paused == true
                    or Config.get("rep_enabled") ~= true
                    or State.isRepQuestDetour == true
                    or deltaKeyLocked
                then
                    heroStallState.lastRepKills = curRepKills
                    heroStallState.lastRepKillAt = nowLoop
                elseif curRepKills > heroStallState.lastRepKills then
                    heroStallState.lastRepKills = curRepKills
                    heroStallState.lastRepKillAt = nowLoop
                end
                if (nowLoop - heroStallState.lastCheckAt) >= 5.0 then
                    heroStallState.lastCheckAt = nowLoop
                    if not State.paused
                        and Config.get("rep_enabled") == true
                        and Config.get("rep_hop_when_empty") == true
                        and State.isCombatEngaged ~= true
                        and State.isRepQuestDetour ~= true
                        and (not (type(State.isUiHopHoldActive) == "function" and State.isUiHopHoldActive() == true))
                        and (not deltaKeyLocked)
                        and (nowLoop - heroStallState.lastRepKillAt) >= 180.0
                    then
                        heroStallState.lastRepKillAt = nowLoop
                        if type(TrainService.clearHighPopPoolCache) == "function" then
                            pcall(TrainService.clearHighPopPoolCache)
                        end
                        pcall(function()
                            TrainService.triggerServerHop("Hero Hop-Stall Recovery (3m)", {
                                preferHighPop = true,
                                fallbackMode = "High-Pop",
                                forceRefreshPool = true,
                            })
                        end)
                    end
                end
            end
            local engaged = State.isCombatEngaged == true or State.isCounterAttacking == true
            local okLive, hasLiveTarget = pcall(function()
                return CombatService.hasLiveTarget()
            end)
            if (State.isCombatEngaged == true and okLive and hasLiveTarget == true)
                or (State.activeMode == "Rep" and engaged)
                or (State.isCounterAttacking == true)
            then
                tickDelay = 0.05
            elseif State.activeMode == "Combat" or engaged then
                tickDelay = State.hasFastSkillSpeed() and 0.06 or 0.08
            elseif State.isRepAmbushing == true then
                tickDelay = 0.12
            elseif State.isBtDamaging == true then
                tickDelay = 0.08
            end
        end, function(err)
            return tostring(err)
        end)
        if not okLoop then
            pcall(Watcher.recordRuntimeError, "action_loop", errLoop)
        end
        task.wait(tickDelay)
    end
end)
