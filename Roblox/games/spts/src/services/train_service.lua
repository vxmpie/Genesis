-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportService = game:GetService("TeleportService")
local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local SWAP_COOLDOWN = 2.25
local INVIS_COOLDOWN = 6.0
local INVIS_REFRESH_COOLDOWN = 120.0
local AURA_COOLDOWN = 2.5
local AURA_BACKOFF_STEPS = { 3.5, 7.0, 15.0 }
local AURA_HIDDEN_RESET_SEC = 10.0
local SAFEZONE_EXIT_DEBOUNCE = 2.0
local REMOTE_MS_JF_COOLDOWN = 2.05
local PROX_DODGE_HOLD_SEC = 5.0
local WEIGHT_VERIFY_DELAY = 0.55
local WEIGHT_REFIRE_COOLDOWN = 1.5

-- --- Module ---
local TrainService = {}

local notifier = nil
local toggleSyncFn = nil
local lastInvisAt = 0
local lastInvisRefreshAt = 0
local lastAuraAt = 0
local auraConcealAttempts = 0
local auraBackoffUntil = 0
local auraHiddenSince = 0
local lastAuraChar = nil
local lastExitSafeZoneAt = 0
local lastMsJfAt = 0
local lastConcurrentMsJfAt = 0
local concurrentMsJfState = {
    lastMs = nil,
    lastJf = nil,
    msZeroStreak = 0,
    jfZeroStreak = 0,
    msBackoffUntil = 0,
    jfBackoffUntil = 0,
    backoffUntil = 0,
    modeKey = "",
    nextMsAt = 0,
    nextJfAt = 0,
    lastQuestNeedCheckAt = 0,
    msNeedsFast = true,
    jfNeedsFast = true,
    pacingMode = "FAST",
}
local badServerState = {
    path = "GenesisHub/recent_bad_servers.json",
    loaded = false,
    entries = {},
    yieldMem = {
        path = "GenesisHub/cache/server_yield_memory.json",
        loaded = false,
        entries = {},
        sessionStartAt = 0,
        sessionStartShards = 0,
        sessionStartKills = 0,
        sessionStartGrief = 0,
        sessionStartDodges = 0,
        combatActiveSec = 0,
        trainActiveSec = 0,
        lastModeTickAt = 0,
        lastFlushAt = 0,
        saveInFlight = false,
    },
}
local privateServerState = {
    path = "GenesisHub/private_server.json",
    rejoinAttempted = false,
    lastFortressAt = 0,
    lastSavedCode = "",
    cachedInfo = nil,
    cachedAt = 0,
}
local tsState = {
    lastRespawnFireAt = 0,
    lastThreatAlertAt = 0,
    lastThreatEvadeAt = 0,
    lastThreatHopAt = 0,
    lastIntroSkipAt = 0,
    lastRestartClaimAt = 0,
    lastUpdateNoticeAt = 0,
    lastHopAt = 0,
    hopScanCooldownUntil = 0,
    crowdOverSince = 0,
    activeHopCandidates = nil,
    activeHopIndex = 0,
    activeHopCreatedAt = 0,
    activeHopIsCrowd = false,
    activeHopFallbackAttempted = false,
    activeHopFallbackJobId = "",
    activeHopFallbackUntil = 0,
    hopInitFailedConn = nil,
    lastFlyAttemptAt = 0,
    lastFlyExitAt = 0,
    lastSptsTimerResetAt = 0,
    lastRejoinBlockLogAt = 0,
    rejoinBlockSuppressedCount = 0,
    lastWarpLogAt = 0,
    lastWarpStatKey = "",
    lastCrowdScanAt = 0,
    btWarpSuppressedCount = 0,
    adminAlertedUserIds = {},
    warnConn = nil,
    btFlyManaged = false,
    nextInputPingAt = 0,
    lastWeightFireAt = 0,
    proxLastThreatPlr = nil,
    cachedAuraVisible = false,
    lastF2pGuardAt = 0,
    lastF2pGuardApplied = nil,
    respawnWalkedChar = nil,
    respawnWalkUntil = 0,
    respawnWalkCount = 0,
    lastKeyLockLogAt = 0,
    staffAddedConn = nil,
    staffRetryAt = {},
    flySyncManaged = false,
    lastSyncedFlyVal = nil,
    lastGuardSquadCheckAt = 0,
    lastGuardSquadFireAt = 0,
    lastPowerSenseScanAt = 0,
    flyTransition = nil,
    resolveTargetCache = nil,
    btLadderCache = nil,
    breakpointSnipe = nil,
    brainSvc = nil,
    unknownHopTimestamps = {},
    unknownHopCircuitUntil = 0,
    lastNemesisHopAt = 0,
    lastNemesisSnapshot = nil,
}

tsState.getBrainService = function()
    if tsState.brainSvc ~= nil then
        return tsState.brainSvc or nil
    end
    local okB, bs = pcall(require, "services/brain_service")
    if okB and type(bs) == "table" then
        tsState.brainSvc = bs
        return bs
    end
    tsState.brainSvc = false
    return nil
end
local isHopping = false
local hopShieldUntil = 0
local lastRespawnAt = 0
local proxDodgeUntil = 0
local proxWaitStartedAt = 0
local proxLoopCount = 0
local proxLoopWindowStart = 0
local appliedWeightIdx = -1
local appliedChainIdx = -1
local appliedDumbbellIdx = -1
local gearState = {
    lastDumbbellFireAt = 0,
    combatEquipAt = 0,
    chainEquipAt = 0,
    chainWarpUnequipAt = 0,
    chainUnequippedAt = 0,
    dumbbellEquipAt = 0,
    pendingDumbbellTier = 0,
    pendingDumbbellCheckAt = 0,
    dumbbellBackoffTier = 0,
    dumbbellBackoffUntil = 0,
    dumbbellFailCount = 0,
    pendingChainTier = 0,
    pendingChainCheckAt = 0,
    chainBackoffTier = 0,
    chainBackoffUntil = 0,
    chainFailCount = 0,
}
local sessionMaxWeightTier = nil
local sessionCapStatLevel = 0
local weightVerifyPending = nil
local rejoinBlockerInstalled = false
local cachedResetTimerConn = nil
local lastAuraCheckAt = 0
local currentDeathTrainActive = false
local btRetreatActive = false
local btDeepRetreat = false
local btEmergencyRetreat = false
local btTier1EnteredAt = 0
local btTier1EntryHpPct = 100
local btTier2EnteredAt = 0
local btTier2EntryHpPct = 100
local BT_WARP_LOG_COOLDOWN = 90.0

local evadeState = {
    reason = nil,
    killLogUntil = 0,
    lowHpUntil = 0,
}
local zonePushState = {
    provider = nil,
    activeInfo = nil,
}
local farmZoneSidestepHandler = nil
local v7State = {
    weekendPivotActive = false,
    skillLvl = {
        lastFireAt = 0,
        attempts = {},
        pendingLog = {},
        cachePath = "GenesisHub/cache/skill_lvl_caps.json",
        cacheLoaded = false,
        saveInFlight = false,
        caps = {},
    },
}

local function resetBtRetreatState()
    btRetreatActive = false
    State.isBtRetreating = false
    btDeepRetreat = false
    btEmergencyRetreat = false
    btTier1EnteredAt = 0
    btTier1EntryHpPct = 100
    btTier2EnteredAt = 0
    btTier2EntryHpPct = 100
end

local btDutyState = {
    state = "OFF",
    currentStepLabel = "None",
    nextStepLabel = "None",
    selfHealStepLabel = "None",
    activeWindowStartAt = 0,
    activeWindowStartBT = 0,
    activeStepKey = nil,
    activeNetRatePerSec = 0,
    retreatCount = 0,
    retreatWindowStartAt = 0,
    wasRetreating = false,
    stepRates = {},
    gatedSteps = {},
    baseStepIdx = 0,
    lastBtMulti = 0,
    nextStepMinReqBT = 0,
    sameChainOscActive = false,
    sameChainOscCount = 0,
    sameChainStepKey = nil,
    thermal = {
        windowStartAt = 0,
        windowStartBT = 0,
        lastTickAt = 0,
        stepKey = nil,
        lastNetRate = 0,
        lastDecision = "IDLE",
        lowStreak = 0,
        demoted = {},
    },
}

function TrainService.evaluateBtThermalDecision(curNetRate, prevNetRate, lowStreak)
    local cur = tonumber(curNetRate) or 0
    local prev = tonumber(prevNetRate) or 0
    local streak = tonumber(lowStreak) or 0
    if prev > 0 and cur >= 0 then
        if cur < (prev * 0.85) then
            return "DEMOTE", 0
        end
        if cur < (prev * 0.98) then
            local nextStreak = streak + 1
            if nextStreak >= 2 then
                return "DEMOTE", 0
            end
            return "WARN", nextStreak
        end
        return "HOLD", 0
    end
    return "NO_BASELINE", 0
end

local function formatBtStepLabel(step)
    if not step or not step.area then
        return "None"
    end
    local areaLbl = tostring(step.area.label or step.areaIdx or "?")
    if (tonumber(step.chainIdx) or 0) > 0 then
        return string.format("%s + C#%d", areaLbl, tonumber(step.chainIdx))
    end
    return areaLbl
end

local function clearBtDutyActiveWindow()
    btDutyState.activeWindowStartAt = 0
    btDutyState.activeWindowStartBT = 0
    btDutyState.activeStepKey = nil
    btDutyState.activeNetRatePerSec = 0
    btDutyState.retreatCount = 0
    btDutyState.retreatWindowStartAt = 0
end

local function resolveBtDutyCycleStep(ladder, bestStepIdx, bt, btMode, isRetreating)
    if type(ladder) ~= "table" or #ladder == 0 or bestStepIdx <= 0 or not ladder[bestStepIdx] then
        btDutyState.state = "OFF"
        btDutyState.wasRetreating = false
        btDutyState.baselineSampleKey = nil
        btDutyState.baselineSampleUntil = 0
        clearBtDutyActiveWindow()
        btDutyState.thermal.windowStartAt = 0
        btDutyState.thermal.windowStartBT = 0
        btDutyState.thermal.stepKey = nil
        btDutyState.thermal.lowStreak = 0
        btDutyState.thermal.lastDecision = "IDLE"
        btDutyState.currentStepLabel = "None"
        State.activeBtStepLabel = "None"
        btDutyState.nextStepLabel = "None"
        btDutyState.selfHealStepLabel = "None"
        btDutyState.nextStepMinReqBT = 0
        return bestStepIdx
    end

    local function setNextStepNeed(chosenIdx)
        local nextStep = ladder[chosenIdx + 1]
        local nextMinReq = nextStep and (tonumber(nextStep.minReqBT) or tonumber(nextStep.reqBT) or 0) or 0
        btDutyState.nextStepMinReqBT = (nextMinReq > 0 and bt < nextMinReq) and nextMinReq or 0
    end

    local nowClock = os.clock()
    local baseStep = ladder[bestStepIdx]
    local baseKey = string.format("%d:%d", baseStep.chainIdx, baseStep.areaIdx)

    local curBtMulti = tonumber(State.getMultiplier("BT")) or 0
    if btDutyState.baseStepIdx ~= bestStepIdx or (curBtMulti > 0 and btDutyState.lastBtMulti > 0 and curBtMulti > btDutyState.lastBtMulti) then
        if curBtMulti > 0 and btDutyState.lastBtMulti > 0 and curBtMulti > btDutyState.lastBtMulti then
            btDutyState.gatedSteps = {}
            btDutyState.stepRates = {}
            btDutyState.thermal.demoted = {}
            btDutyState.thermal.lastDecision = "IDLE"
        end
        btDutyState.thermal.windowStartAt = 0
        btDutyState.thermal.windowStartBT = 0
        btDutyState.thermal.stepKey = nil
        btDutyState.thermal.lowStreak = 0
        btDutyState.baselineSampleKey = nil
        btDutyState.baselineSampleUntil = 0
        clearBtDutyActiveWindow()
        btDutyState.baseStepIdx = bestStepIdx
    end
    if curBtMulti > 0 then
        btDutyState.lastBtMulti = curBtMulti
    end

    if btMode ~= "Death-Train" then
        btDutyState.state = "SAFE"
        btDutyState.wasRetreating = false
        btDutyState.baselineSampleKey = nil
        btDutyState.baselineSampleUntil = 0
        clearBtDutyActiveWindow()
        btDutyState.thermal.windowStartAt = 0
        btDutyState.thermal.windowStartBT = 0
        btDutyState.thermal.stepKey = nil
        btDutyState.thermal.lowStreak = 0
        btDutyState.thermal.lastDecision = "IDLE"
        btDutyState.currentStepLabel = formatBtStepLabel(baseStep)
        State.activeBtStepLabel = btDutyState.currentStepLabel
        btDutyState.nextStepLabel = formatBtStepLabel(ladder[bestStepIdx + 1])
        btDutyState.selfHealStepLabel = formatBtStepLabel(ladder[math.max(1, bestStepIdx - 1)])
        setNextStepNeed(bestStepIdx)
        return bestStepIdx
    end

    if isRetreating then
        if not btDutyState.wasRetreating then
            btDutyState.wasRetreating = true
            if btDutyState.retreatWindowStartAt == 0 or (nowClock - btDutyState.retreatWindowStartAt) > 120.0 then
                btDutyState.retreatWindowStartAt = nowClock
                btDutyState.retreatCount = 1
            else
                btDutyState.retreatCount = btDutyState.retreatCount + 1
            end
        end
    else
        btDutyState.wasRetreating = false
    end

    local baseGated = btDutyState.gatedSteps[baseKey]
    if baseGated and bt >= baseGated.btAtGate * (tonumber(baseGated.unlockMult) or 1.15) then
        btDutyState.gatedSteps[baseKey] = nil
        baseGated = nil
    end

    local thermalEnabled = (Config.get("tr_bt_thermal_governor") ~= false)
    local th = btDutyState.thermal
    local thDemoted = thermalEnabled and th.demoted[baseKey] or nil
    if thDemoted and (nowClock >= (tonumber(thDemoted.untilAt) or 0) or bt >= ((tonumber(thDemoted.btAtDemote) or 0) * 1.10)) then
        th.demoted[baseKey] = nil
        thDemoted = nil
    end

    if (not baseGated) and (not thDemoted) and btDutyState.baselineSampleKey and nowClock < (btDutyState.baselineSampleUntil or 0) and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
        local prevStep = ladder[bestStepIdx - 1]
        local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
        if btDutyState.baselineSampleKey == prevKey then
            if btDutyState.activeStepKey ~= prevKey or btDutyState.activeWindowStartAt <= 0 then
                btDutyState.activeStepKey = prevKey
                btDutyState.activeWindowStartAt = nowClock
                btDutyState.activeWindowStartBT = bt
            else
                local sElapsed = nowClock - btDutyState.activeWindowStartAt
                if sElapsed >= 3.0 then
                    local dSample = bt - btDutyState.activeWindowStartBT
                    if dSample > 0 then
                        btDutyState.stepRates[prevKey] = dSample / sElapsed
                        btDutyState.activeNetRatePerSec = dSample / sElapsed
                    end
                end
            end
            btDutyState.state = "BASELINE-SAMPLE"
            btDutyState.currentStepLabel = formatBtStepLabel(prevStep)
            State.activeBtStepLabel = btDutyState.currentStepLabel
            btDutyState.nextStepLabel = formatBtStepLabel(baseStep)
            btDutyState.selfHealStepLabel = btDutyState.currentStepLabel
            setNextStepNeed(bestStepIdx - 1)
            return bestStepIdx - 1
        end
    elseif btDutyState.baselineSampleKey and nowClock >= (btDutyState.baselineSampleUntil or 0) then
        btDutyState.baselineSampleKey = nil
        btDutyState.baselineSampleUntil = 0
    end

    if (not baseGated) and (not thDemoted) and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
        if btDutyState.activeStepKey ~= baseKey or btDutyState.activeWindowStartAt <= 0 then
            btDutyState.activeStepKey = baseKey
            btDutyState.activeWindowStartAt = nowClock
            btDutyState.activeWindowStartBT = bt
            btDutyState.retreatCount = 0
            btDutyState.retreatWindowStartAt = 0
        else
            local elapsed = nowClock - btDutyState.activeWindowStartAt
            local retreatBurst = (btDutyState.retreatCount >= 2)
                and (btDutyState.retreatWindowStartAt > 0)
                and ((nowClock - btDutyState.retreatWindowStartAt) <= 120.0)
            if elapsed >= 60.0 or (retreatBurst and elapsed >= 10.0) then
                local netRate = (bt - btDutyState.activeWindowStartBT) / math.max(1.0, elapsed)
                btDutyState.activeNetRatePerSec = netRate
                local prevStep = ladder[bestStepIdx - 1]
                local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
                local prevRate = tonumber(btDutyState.stepRates[prevKey]) or 0
                if retreatBurst and prevRate <= 0 and btDutyState.baselineSampleKey ~= prevKey then
                    btDutyState.baselineSampleKey = prevKey
                    btDutyState.baselineSampleUntil = nowClock + 15.0
                    btDutyState.activeStepKey = prevKey
                    btDutyState.activeWindowStartAt = nowClock
                    btDutyState.activeWindowStartBT = bt
                    btDutyState.state = "BASELINE-SAMPLE"
                    local prevLabel = formatBtStepLabel(prevStep)
                    btDutyState.currentStepLabel = prevLabel
                    State.activeBtStepLabel = prevLabel
                    btDutyState.nextStepLabel = formatBtStepLabel(baseStep)
                    btDutyState.selfHealStepLabel = prevLabel
                    setNextStepNeed(bestStepIdx - 1)
                    Watcher.recordAction("BT_DUTY", string.format("Cold prevRate for %s during retreat burst; sampling baseline for 15s", prevLabel))
                    return bestStepIdx - 1
                elseif retreatBurst and (netRate <= 0 or (prevRate > 0 and netRate < (prevRate * 1.03))) then
                    btDutyState.gatedSteps[baseKey] = { btAtGate = bt, unlockMult = 1.15 }
                    baseGated = btDutyState.gatedSteps[baseKey]
                    clearBtDutyActiveWindow()
                    Watcher.recordAction("BT_DUTY", string.format("Step %s duty-gated (net=%s/s, retreats=%d), stepping -1 to %s", formatBtStepLabel(baseStep), State.formatNumber(netRate), btDutyState.retreatCount, formatBtStepLabel(prevStep)))
                else
                    btDutyState.stepRates[baseKey] = math.max(0, netRate)
                    btDutyState.activeWindowStartAt = nowClock
                    btDutyState.activeWindowStartBT = bt
                    btDutyState.retreatCount = 0
                    btDutyState.retreatWindowStartAt = 0
                end
            elseif elapsed >= 10.0 then
                local curRate = (bt - btDutyState.activeWindowStartBT) / elapsed
                btDutyState.activeNetRatePerSec = curRate
                if curRate > 0 then
                    btDutyState.stepRates[baseKey] = curRate
                end
            end
        end

        if (not baseGated) and thermalEnabled then
            local thermalPaused = (State.isQuestTalking == true)
                or (State.isEvading == true)
                or (State.isUltraInstinctDodging == true)
                or (State.isCounterAttacking == true)
            if thermalPaused then
                if (th.lastTickAt or 0) > 0 and th.windowStartAt > 0 then
                    th.windowStartAt = th.windowStartAt + math.max(0, nowClock - th.lastTickAt)
                end
                th.lastTickAt = nowClock
            elseif th.stepKey ~= baseKey or th.windowStartAt <= 0 then
                th.stepKey = baseKey
                th.windowStartAt = nowClock
                th.windowStartBT = bt
                th.lastTickAt = nowClock
                th.lowStreak = 0
            else
                th.lastTickAt = nowClock
                local thElapsed = nowClock - th.windowStartAt
                if thElapsed >= 90.0 then
                    local netRate90 = (bt - th.windowStartBT) / math.max(1.0, thElapsed)
                    th.lastNetRate = netRate90
                    btDutyState.stepRates[baseKey] = math.max(0, netRate90)
                    local prevStep = ladder[bestStepIdx - 1]
                    local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
                    local prevNetRate = tonumber(btDutyState.stepRates[prevKey]) or 0
                    if prevNetRate <= 0 and (btDutyState.sameChainOscActive == true or btDutyState.retreatCount >= 1) and btDutyState.baselineSampleKey ~= prevKey then
                        btDutyState.baselineSampleKey = prevKey
                        btDutyState.baselineSampleUntil = nowClock + 15.0
                        btDutyState.activeStepKey = prevKey
                        btDutyState.activeWindowStartAt = nowClock
                        btDutyState.activeWindowStartBT = bt
                        btDutyState.state = "BASELINE-SAMPLE"
                        th.lastDecision = "BASELINE-SAMPLE"
                        th.windowStartAt = 0
                        th.windowStartBT = 0
                        th.stepKey = nil
                        local prevLabel = formatBtStepLabel(prevStep)
                        btDutyState.currentStepLabel = prevLabel
                        State.activeBtStepLabel = prevLabel
                        btDutyState.nextStepLabel = formatBtStepLabel(baseStep)
                        btDutyState.selfHealStepLabel = prevLabel
                        setNextStepNeed(bestStepIdx - 1)
                        Watcher.recordAction("BT_THERMAL", string.format("Cold prevNetRate for %s; sampling baseline for 15s", prevLabel))
                        return bestStepIdx - 1
                    else
                        local decision, nextStreak = TrainService.evaluateBtThermalDecision(netRate90, prevNetRate, th.lowStreak)
                        th.lowStreak = nextStreak
                        if decision == "DEMOTE" then
                            th.demoted[baseKey] = { untilAt = nowClock + 1800, btAtDemote = bt }
                            thDemoted = th.demoted[baseKey]
                            th.lastDecision = "THERMAL-STEPDOWN"
                            th.windowStartAt = 0
                            th.windowStartBT = 0
                            th.stepKey = nil
                            clearBtDutyActiveWindow()
                            Watcher.recordAction(
                                "BT_THERMAL",
                                string.format(
                                    "Thermal demote %s (90s net=%s/s vs prev=%s/s), stepping -1 to %s for 30m",
                                    formatBtStepLabel(baseStep),
                                    State.formatNumber(netRate90),
                                    State.formatNumber(prevNetRate),
                                    formatBtStepLabel(prevStep)
                                )
                            )
                        else
                            th.lastDecision = decision
                            th.windowStartAt = nowClock
                            th.windowStartBT = bt
                        end
                    end
                end
            end
        end
    end

    if (baseGated or thDemoted) and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
        local downIdx = bestStepIdx - 1
        local downStep = ladder[downIdx]
        local downKey = string.format("%d:%d", downStep.chainIdx, downStep.areaIdx)
        if btDutyState.activeStepKey ~= downKey or btDutyState.activeWindowStartAt <= 0 then
            btDutyState.activeStepKey = downKey
            btDutyState.activeWindowStartAt = nowClock
            btDutyState.activeWindowStartBT = bt
        elseif (nowClock - btDutyState.activeWindowStartAt) >= 10.0 then
            local dDown = bt - btDutyState.activeWindowStartBT
            if dDown > 0 then
                btDutyState.stepRates[downKey] = dDown / (nowClock - btDutyState.activeWindowStartAt)
            end
        end
        btDutyState.state = baseGated and "DUTY-STEPDOWN" or "THERMAL-STEPDOWN"
        btDutyState.currentStepLabel = formatBtStepLabel(downStep)
        State.activeBtStepLabel = btDutyState.currentStepLabel
        btDutyState.nextStepLabel = formatBtStepLabel(baseStep)
        btDutyState.selfHealStepLabel = formatBtStepLabel(downStep)
        setNextStepNeed(downIdx)
        return downIdx
    end

    btDutyState.state = "DIRECT"
    btDutyState.currentStepLabel = formatBtStepLabel(baseStep)
    State.activeBtStepLabel = btDutyState.currentStepLabel
    btDutyState.nextStepLabel = formatBtStepLabel(ladder[bestStepIdx + 1])
    btDutyState.selfHealStepLabel = formatBtStepLabel(ladder[math.max(1, bestStepIdx - 1)])
    setNextStepNeed(bestStepIdx)
    return bestStepIdx
end
local wasDead = false
local lastDumbbellLiftAt = 0
local lastInputPingAt = 0
local staffCache = {}
local staffPending = {}

function TrainService.setToggleSync(fn)
    toggleSyncFn = fn
end

local function isGameFlying()
    if type(getrenv) == "function" then
        local ok, renv = pcall(getrenv)
        if ok and type(renv) == "table" and type(renv._G) == "table" then
            return renv._G.Flying == true
        end
    end
    return _G.Flying == true
end

local function fireJumpRequest()
    local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChild("PlayerGui")
    local tg = pg and pg:FindFirstChild("TouchGui")
    local tcf = tg and tg:FindFirstChild("TouchControlFrame")
    local jumpBtn = tcf and tcf:FindFirstChild("JumpButton")
    if jumpBtn and type(firesignal) == "function" then
        local ok = pcall(firesignal, jumpBtn.MouseButton1Down)
        if ok then
            return true
        end
    end
    local okVim, vim = pcall(function()
        return game:GetService("VirtualInputManager")
    end)
    if okVim and vim then
        local ok = pcall(function()
            vim:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
            task.wait(0.05)
            vim:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
        end)
        if ok then
            return true
        end
    end
    return false
end

local function exitRealFly(force)
    local hrp = State.getHRP()
    if hrp then
        local bp = hrp:FindFirstChild("GenesisBTFlyHover")
        if bp then
            bp:Destroy()
        end
    end
    if not ((force == true or tsState.btFlyManaged) and isGameFlying()) then
        if type(tsState.flyTransition) == "table" and tsState.flyTransition.mode == "exit" then
            tsState.flyTransition = nil
        end
        tsState.btFlyManaged = false
        return true
    end
    local now = os.clock()
    local ft = tsState.flyTransition
    if type(ft) ~= "table" or ft.mode ~= "exit" then
        if (now - tsState.lastFlyExitAt) < 0.50 then
            return false
        end
        tsState.lastFlyExitAt = now
        local char = State.getCharacter()
        local hum = State.getHumanoid()
        if not char or not hum then
            tsState.btFlyManaged = false
            return true
        end
        if char:FindFirstChild("Meditate") then
            pcall(function()
                hum:UnequipTools()
            end)
            tsState.flyTransition = { mode = "exit", phase = "jump", nextAt = now + 0.08 }
            return false
        end
        fireJumpRequest()
        tsState.flyTransition = { mode = "exit", phase = "done", nextAt = now + 0.10 }
        return false
    end
    if now < (ft.nextAt or 0) then
        return false
    end
    if ft.phase == "jump" then
        fireJumpRequest()
        ft.phase = "done"
        ft.nextAt = now + 0.10
        return false
    end
    tsState.flyTransition = nil
    tsState.btFlyManaged = false
    return true
end

local function ensureRealFly()
    if isGameFlying() then
        tsState.flyTransition = nil
        tsState.btFlyManaged = true
        return true
    end
    local now = os.clock()
    local char = State.getCharacter()
    local hum = State.getHumanoid()
    local hrp = State.getHRP()
    if not char or not hum then
        tsState.flyTransition = nil
        return false
    end
    local ft = tsState.flyTransition
    if type(ft) ~= "table" or ft.mode ~= "enter" then
        if (now - tsState.lastFlyAttemptAt) < 1.5 then
            return false
        end
        tsState.lastFlyAttemptAt = now
        if char:FindFirstChild("Meditate") then
            pcall(function()
                hum:UnequipTools()
            end)
            tsState.flyTransition = { mode = "enter", phase = "lift", nextAt = now + 0.08 }
            return false
        end
        if hrp and hum.FloorMaterial ~= Enum.Material.Air then
            hrp.CFrame = hrp.CFrame + Vector3.new(0, 3, 0)
        end
        pcall(function()
            hum:ChangeState(Enum.HumanoidStateType.Freefall)
        end)
        tsState.flyTransition = { mode = "enter", phase = "jump1", nextAt = now + 0.06 }
        return false
    end
    if now < (ft.nextAt or 0) then
        return false
    end
    if ft.phase == "lift" then
        if hrp and hum.FloorMaterial ~= Enum.Material.Air then
            hrp.CFrame = hrp.CFrame + Vector3.new(0, 3, 0)
        end
        pcall(function()
            hum:ChangeState(Enum.HumanoidStateType.Freefall)
        end)
        ft.phase = "jump1"
        ft.nextAt = now + 0.06
        return false
    elseif ft.phase == "jump1" then
        local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChild("PlayerGui")
        local tg = pg and pg:FindFirstChild("TouchGui")
        local tcf = tg and tg:FindFirstChild("TouchControlFrame")
        local jumpBtn = tcf and tcf:FindFirstChild("JumpButton")
        if jumpBtn and type(firesignal) == "function" then
            fireJumpRequest()
            ft.phase = "verify"
            ft.nextAt = now + 0.10
        else
            pcall(function()
                hum.Jump = true
            end)
            fireJumpRequest()
            ft.phase = "jump2"
            ft.nextAt = now + 0.15
        end
        return false
    elseif ft.phase == "jump2" then
        pcall(function()
            hum.Jump = true
        end)
        fireJumpRequest()
        ft.phase = "verify"
        ft.nextAt = now + 0.12
        return false
    end
    tsState.flyTransition = nil
    if isGameFlying() then
        tsState.btFlyManaged = true
        return true
    end
    return false
end

-- --- Helpers ---
local function notify(title, msg, dur, icon)
    if type(notifier) == "function" then
        pcall(notifier, title, msg, dur or 3, icon)
    end
end

function TrainService.setNotifier(fn)
    notifier = fn
end

function TrainService.getWeightCapStatus()
    local liveW, ws, jp = State.getServerMovementStats()
    if sessionMaxWeightTier ~= nil then
        return string.format("Cap: Tier %d | Live W%d (WS:%d JP:%d)", sessionMaxWeightTier, liveW, math.floor(ws), math.floor(jp))
    end
    return string.format("Live W%d (WS:%d JP:%d) | No cap", liveW, math.floor(ws), math.floor(jp))
end

local function findTool(toolName)
    local char = State.getCharacter()
    if char then
        local eq = char:FindFirstChild(toolName)
        if eq and eq:IsA("Tool") then
            return eq, true
        end
    end
    local bp = LocalPlayer and LocalPlayer:FindFirstChild("Backpack")
    if bp then
        local t = bp:FindFirstChild(toolName)
        if t and t:IsA("Tool") then
            return t, false
        end
    end
    return nil, false
end

local function isBloxyToolName(name)
    local lower = string.lower(tostring(name or ""))
    return string.find(lower, "trophy", 1, true) ~= nil or string.find(lower, "bloxy", 1, true) ~= nil
end

function TrainService.equipToolNow(toolName)
    if Config.get("surv_bloxy_guard") == true and Config.get("surv_auto_invis") == true and isBloxyToolName(toolName) then
        return false
    end
    local tool, equipped = findTool(toolName)
    if not tool then
        return false
    end
    if equipped then
        return true
    end
    local hum = State.getHumanoid()
    if not hum then
        return false
    end
    local ok = pcall(function()
        hum:EquipTool(tool)
    end)
    if ok and toolName == "Meditate" then
        State.fireRemote({ "Meditation_Request", true })
    end
    return ok
end

function TrainService.unequipTrainingLocks()
    local char = State.getCharacter()
    local hum = State.getHumanoid()
    if not char or not hum then
        return
    end
    local med = char:FindFirstChild("Meditate")
    local push = char:FindFirstChild("Push Up")
    if med then
        State.fireRemote({ "Meditation_Request", false })
        pcall(function()
            hum:UnequipTools()
        end)
    elseif push then
        pcall(function()
            hum:UnequipTools()
        end)
    end
end

-- --- WarnTxt & Live Server Weight Guard ---
local isBodyChainActive

local function isLegWeightCheckBlocked()
    if (isBodyChainActive and isBodyChainActive() == true) or State.isDead == true then
        return true
    end
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if (not hrp) or hrp.Anchored == true or (hum and hum.Sit == true) then
        return true
    end
    return false
end

function TrainService.resetWeightSessionCap()
    sessionMaxWeightTier = nil
    sessionCapStatLevel = 0
    tsState.weightCapTargetStat = nil
    weightVerifyPending = nil
end

local function stepDownWeight(currentTier, reason, targetStat)
    local reqMS, reqJF = Registry.getLegWeightReq(currentTier)
    if reason == "WarnTxt 'too heavy'"
        and reqMS and reqJF
        and State.getStat("MS") >= reqMS * 2
        and State.getStat("JF") >= reqJF * 2
    then
        return
    end
    local steppedDown = math.max(0, (tonumber(currentTier) or 1) - 1)
    sessionMaxWeightTier = steppedDown
    local effStat = tostring(targetStat or State.activeTrainStat or "")
    if effStat == "MS" then
        sessionCapStatLevel = State.getStat("MS")
        tsState.weightCapTargetStat = "MS"
    elseif effStat == "JF" then
        sessionCapStatLevel = State.getStat("JF")
        tsState.weightCapTargetStat = "JF"
    else
        sessionCapStatLevel = math.max(State.getStat("MS"), State.getStat("JF"))
        tsState.weightCapTargetStat = nil
    end
    weightVerifyPending = nil
    appliedWeightIdx = -1
    tsState.lastWeightFireAt = 0
    TrainService.applyLegWeightNow(steppedDown)
    Watcher.recordAction("WEIGHT", string.format("%s -> stepped down to Tier %d", tostring(reason), steppedDown))
end

local function verifyPendingLegWeight()
    if not weightVerifyPending then
        return
    end
    local liveWeight, ws, jp = State.getServerMovementStats()
    if liveWeight == weightVerifyPending.tier then
        appliedWeightIdx = liveWeight
    end
    if isLegWeightCheckBlocked() then
        return
    end
    if os.clock() < weightVerifyPending.checkAt then
        return
    end
    local pending = weightVerifyPending
    weightVerifyPending = nil
    appliedWeightIdx = liveWeight
    local tooHeavyMS = pending.needMS and ws <= 9
    local tooHeavyJF = pending.needJF and jp <= 9
    if tooHeavyMS or tooHeavyJF then
        local activeTier = liveWeight > 0 and liveWeight or pending.tier
        local capStat = (tooHeavyMS and not tooHeavyJF) and "MS" or ((tooHeavyJF and not tooHeavyMS) and "JF" or nil)
        stepDownWeight(activeTier, string.format("Server WS=%d/JP=%d <= 9", math.floor(ws), math.floor(jp)), capStat)
    elseif pending.tier > 0 and liveWeight ~= pending.tier then
        local capStat = (pending.needMS and not pending.needJF) and "MS" or ((pending.needJF and not pending.needMS) and "JF" or nil)
        stepDownWeight(
            pending.tier,
            string.format("Server rejected Leg Weight Tier %d (live=%d)", pending.tier, math.floor(tonumber(liveWeight) or 0)),
            capStat
        )
    end
end

local function handleWarnText(txt)
    if type(txt) ~= "string" or #txt == 0 then
        return
    end
    if isLegWeightCheckBlocked() then
        return
    end
    if string.find(string.lower(txt), "too heavy", 1, true) then
        local now = os.clock()
        local isLegWeightWindow = (weightVerifyPending ~= nil)
            or (tsState.lastWeightFireAt > 0 and (now - tsState.lastWeightFireAt) <= 1.5)
        local isEquippingOtherGear = (gearState.dumbbellEquipAt > 0 and (now - gearState.dumbbellEquipAt) <= 1.5)
            or (gearState.chainEquipAt > 0 and (now - gearState.chainEquipAt) <= 1.5)
            or (gearState.lastDumbbellFireAt > 0 and (now - gearState.lastDumbbellFireAt) <= 1.5)
        if (not isLegWeightWindow) or isEquippingOtherGear then
            return
        end
        local liveWeight = select(1, State.getServerMovementStats())
        local activeTier = (weightVerifyPending and weightVerifyPending.tier)
            or (liveWeight > 0 and liveWeight or appliedWeightIdx)
        if activeTier > 0 then
            stepDownWeight(activeTier, "WarnTxt 'too heavy'")
        end
    end
end

function TrainService.ensureWarnWatcher()
    if type(tsState.ensureStaffPrewarm) == "function" then
        tsState.ensureStaffPrewarm()
    end
    if type(tsState.syncAirborneFly) == "function" then
        Movement.setAirborneFlySyncHandler(tsState.syncAirborneFly)
    end
    if type(tsState.tempWeightSwitch) ~= "function" then
        tsState.tempWeightSwitch = function(targetTier)
            local target = math.max(0, math.floor(tonumber(targetTier) or 0))
            local curWeight = select(1, State.getServerMovementStats())
            if curWeight == target then
                return true
            end
            return State.fireRemote({ "EquipWeight_Request", target }, { priority = true })
        end
    end
    Movement.setTempWeightHandler(tsState.tempWeightSwitch)
    if tsState.warnConn then
        return
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local warnLbl = sg and sg:FindFirstChild("WarnTxt")
    if warnLbl and warnLbl:IsA("TextLabel") then
        tsState.warnConn = warnLbl:GetPropertyChangedSignal("Text"):Connect(function()
            handleWarnText(warnLbl.Text)
        end)
    end
end

-- --- Weight / Chain / Dumbbell Controls ---
function TrainService.applyLegWeightNow(idx, verifyOpts)
    local target = tonumber(idx) or 0
    local liveWeight, ws, jp = State.getServerMovementStats()
    if liveWeight >= 0 and appliedWeightIdx == -1 then
        appliedWeightIdx = liveWeight
    end
    local forceZeroUnequip = target == 0
        and ((ws and ws <= 9) or (jp and jp <= 9) or verifyOpts == true or (type(verifyOpts) == "table" and verifyOpts.force == true))
    if (not forceZeroUnequip) and liveWeight == target then
        appliedWeightIdx = liveWeight
        weightVerifyPending = nil
        return true
    end
    local now = os.clock()
    if liveWeight ~= target and (now - tsState.lastWeightFireAt) < WEIGHT_REFIRE_COOLDOWN then
        return false
    end
    local ok = State.fireRemote({ "EquipWeight_Request", target })
    if ok then
        tsState.lastWeightFireAt = now
        if target > 0 then
            local opts = type(verifyOpts) == "table" and verifyOpts or {}
            weightVerifyPending = {
                tier = target,
                checkAt = os.clock() + WEIGHT_VERIFY_DELAY,
                needMS = opts.needMS == true,
                needJF = opts.needJF == true,
            }
        else
            appliedWeightIdx = 0
            weightVerifyPending = nil
        end
        Watcher.recordAction("WEIGHT", "Requested Leg Weight tier " .. tostring(target))
    end
    return ok
end

local function isCharAlive()
    local char = State.getCharacter()
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if (not char) or (not hrp) or (not hum) or hum.Health <= 0 then
        return false, nil, nil, nil
    end
    local okState, state = pcall(hum.GetState, hum)
    if okState and state == Enum.HumanoidStateType.Dead then
        return false, nil, nil, nil
    end
    return true, char, hrp, hum
end

local function hideWeightFrame(frameName)
    pcall(function()
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        local sg = pg and pg:FindFirstChild("ScreenGui")
        local frame = sg and sg:FindFirstChild(frameName)
        if frame and frame:IsA("GuiObject") then
            frame.Visible = false
        end
    end)
end

local function detectCharacterWeightChild(char, prefix)
    if not char then
        return false, nil
    end
    for _, child in ipairs(char:GetChildren()) do
        if string.find(child.Name, prefix, 1, true) ~= nil then
            return true, tonumber(string.match(child.Name, "(%d+)$"))
        end
    end
    return false, nil
end

local function getLiveBTChainTier()
    local char = State.getCharacter()
    if (not char) or char:FindFirstChild("BTWeight") == nil then
        return 0
    end
    local hasChild, suffixTier = detectCharacterWeightChild(char, "SPTS_BT_Weight")
    if hasChild then
        if suffixTier and suffixTier > 0 then
            return suffixTier
        end
        if appliedChainIdx > 0 then
            return appliedChainIdx
        end
    end
    local attr = LocalPlayer and LocalPlayer:GetAttribute("SPTS_BT_Weight")
    if attr == nil then
        attr = char:GetAttribute("SPTS_BT_Weight")
    end
    if attr ~= nil then
        return tonumber(attr) or 0
    end
    local data = State.getClientData()
    return type(data) == "table" and (tonumber(data.EquippedBTWeight or data.BTWeight) or 0) or 0
end

tsState.syncAirborneFly = function(active)
    local want = active == true
    local edgeChanged = (tsState.lastSyncedFlyVal ~= want)
    if want then
        local skills = Registry.getUnlockedSkills()
        if skills.Fly == true and getLiveBTChainTier() == 0 and appliedChainIdx <= 0 and not isGameFlying() then
            tsState.flySyncManaged = true
            tsState.lastSyncedFlyVal = true
            if edgeChanged then
                State.fireRemote({ "Update_Flying_Status", true }, { priority = true })
            else
                State.fireRemoteThrottled("sky_fly_sync_on", 1.0, { "Update_Flying_Status", true })
            end
        end
    elseif tsState.flySyncManaged == true then
        tsState.flySyncManaged = false
        tsState.lastSyncedFlyVal = false
        if edgeChanged then
            State.fireRemote({ "Update_Flying_Status", false }, { priority = true })
        else
            State.fireRemoteThrottled("sky_fly_sync_off", 1.0, { "Update_Flying_Status", false })
        end
    end
end

isBodyChainActive = function()
    local char = State.getCharacter()
    return getLiveBTChainTier() > 0 or appliedChainIdx > 0 or (char ~= nil and char:FindFirstChild("BTWeight") ~= nil)
end

local function getLiveDumbbellTier()
    local char = State.getCharacter()
    if (not char) or char:FindFirstChild("Fist Training2") == nil then
        appliedDumbbellIdx = 0
        if os.clock() >= (gearState.pendingDumbbellCheckAt or 0) then
            gearState.dumbbellEquipAt = 0
        end
        return 0
    end
    local hasChild, suffixTier = detectCharacterWeightChild(char, "SPTS_Dumbell_Weight")
    if not hasChild then
        hasChild, suffixTier = detectCharacterWeightChild(char, "SPTS_Dumbbell_Weight")
    end
    if hasChild then
        if suffixTier and suffixTier > 0 then
            return suffixTier
        end
        if appliedDumbbellIdx > 0 then
            return appliedDumbbellIdx
        end
    end
    local attr = LocalPlayer and LocalPlayer:GetAttribute("SPTS_Dumbell_Weight")
    if attr == nil then
        attr = char:GetAttribute("SPTS_Dumbell_Weight")
    end
    if attr ~= nil then
        return tonumber(attr) or 0
    end
    local data = State.getClientData()
    local rawTier = type(data) == "table" and (tonumber(data.EquippedFSWeight or data.FSWeight) or 0) or 0
    if rawTier == 0 and os.clock() >= (gearState.pendingDumbbellCheckAt or 0) then
        appliedDumbbellIdx = 0
        gearState.dumbbellEquipAt = 0
    end
    return rawTier
end

local function formatGearTier(tier, items)
    if tier <= 0 then
        return "None"
    end
    for _, item in ipairs(items) do
        if item.id == tier and item.label and item.label ~= "" then
            return string.format("#%d (%s)", tier, tostring(item.label))
        end
    end
    return "#" .. tostring(tier)
end

function TrainService.getChainDumbbellStatus()
    local char = State.getCharacter()
    local chainTier = getLiveBTChainTier()
    if chainTier <= 0 and char and char:FindFirstChild("BTWeight") ~= nil and appliedChainIdx > 0 then
        chainTier = appliedChainIdx
    end
    local dbTier = getLiveDumbbellTier()
    if dbTier <= 0 and char and char:FindFirstChild("Fist Training2") ~= nil
        and gearState.pendingDumbbellTier > 0
        and os.clock() < (gearState.pendingDumbbellCheckAt or 0)
    then
        dbTier = gearState.pendingDumbbellTier
    end
    return string.format(
        "Live Chain: %s | Dumbbell: %s",
        formatGearTier(chainTier, Registry.getBodyChains()),
        formatGearTier(dbTier, Registry.getDumbbells())
    )
end

local function verifyPendingDumbbell(now)
    local pending = gearState.pendingDumbbellTier
    if pending <= 0 or now < gearState.pendingDumbbellCheckAt then
        return
    end
    gearState.pendingDumbbellTier = 0
    gearState.pendingDumbbellCheckAt = 0
    local liveTier = getLiveDumbbellTier()
    if liveTier == pending then
        gearState.dumbbellFailCount = 0
        gearState.dumbbellBackoffTier = 0
        gearState.dumbbellBackoffUntil = 0
        hideWeightFrame("FistUpgradeFrame")
    else
        gearState.dumbbellFailCount = (gearState.dumbbellFailCount or 0) + 1
        local isPostChainRace = (gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 3.0)
        local backoffSec = isPostChainRace and 1.5 or math.max(10.0, 10.0 * math.min(3, gearState.dumbbellFailCount))
        gearState.dumbbellBackoffTier = pending
        gearState.dumbbellBackoffUntil = now + backoffSec
        appliedDumbbellIdx = liveTier
        Watcher.recordAction("DUMBBELL", string.format("Silent reject tier %d after 0.75s (live=%d), backing off %.1fs", pending, liveTier, backoffSec))
    end
end

local function verifyPendingChain(now)
    local pending = gearState.pendingChainTier
    if pending <= 0 or now < gearState.pendingChainCheckAt then
        return
    end
    gearState.pendingChainTier = 0
    gearState.pendingChainCheckAt = 0
    local liveTier = getLiveBTChainTier()
    if liveTier == pending then
        gearState.chainFailCount = 0
        gearState.chainBackoffTier = 0
        gearState.chainBackoffUntil = 0
        hideWeightFrame("BTWeightFrame")
    else
        gearState.chainFailCount = (gearState.chainFailCount or 0) + 1
        local backoffSec = math.max(10.0, 10.0 * math.min(3, gearState.chainFailCount))
        gearState.chainBackoffTier = pending
        gearState.chainBackoffUntil = now + backoffSec
        appliedChainIdx = liveTier
        Watcher.recordAction("CHAIN", string.format("Silent reject tier %d after 0.75s (live=%d), backing off %.0fs", pending, liveTier, backoffSec))
    end
end

function TrainService.applyDumbbellNow(idx, force)
    local target = tonumber(idx) or 0
    local alive, char, _, hum = isCharAlive()
    if target > 0 then
        if (not alive) or findTool("Fist Training2") == nil then
            return false
        end
        local now = os.clock()
        verifyPendingDumbbell(now)
        local liveTier = getLiveDumbbellTier()
        local hasTool = char:FindFirstChild("Fist Training2") ~= nil
        local pendingSame = gearState.pendingDumbbellTier == target and now < (gearState.pendingDumbbellCheckAt or 0)
        if (not hasTool) or (liveTier == 0 and not pendingSame) then
            appliedDumbbellIdx = 0
            if not pendingSame then
                gearState.dumbbellEquipAt = 0
            end
        end
        local trusted = hasTool and (liveTier == target or pendingSame)
        if trusted then
            if pendingSame then
                hideWeightFrame("FistUpgradeFrame")
                return true
            end
            appliedDumbbellIdx = target
            hideWeightFrame("FistUpgradeFrame")
            return true
        end
        if gearState.dumbbellBackoffTier == target and now < gearState.dumbbellBackoffUntil then
            return false
        end
        if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or char:FindFirstChild("BTWeight") ~= nil then
            TrainService.unequipChainIfNeeded()
            return false
        end
        gearState.chainWarpUnequipAt = 0
        local swapWait = (gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 10.0) and 0.65 or SWAP_COOLDOWN
        if (now - State.lastSwapAt) < swapWait then
            return false
        end
        if not hasTool then
            TrainService.equipToolNow("Fist Training2")
            gearState.dumbbellEquipAt = now
            return false
        end
        if gearState.dumbbellEquipAt > 0 and (now - gearState.dumbbellEquipAt) < 0.08 then
            return false
        end
        if getLiveDumbbellTier() ~= target and (now - (gearState.lastDumbbellFireAt or 0)) >= swapWait then
            local ok = State.fireRemote({ "FistWeight_Request", target })
            if not ok then
                return false
            end
            local tNow = os.clock()
            State.lastSwapAt = tNow
            gearState.lastDumbbellFireAt = tNow
            appliedDumbbellIdx = target
            gearState.pendingDumbbellTier = target
            gearState.pendingDumbbellCheckAt = tNow + 0.75
            gearState.dumbbellEquipAt = 0
            hideWeightFrame("FistUpgradeFrame")
            Watcher.recordAction("DUMBBELL", "Requested Dumbbell tier " .. tostring(target))
            return true
        end
        gearState.dumbbellEquipAt = 0
        return false
    end

    local minWait = force and 0.50 or SWAP_COOLDOWN
    if (os.clock() - State.lastSwapAt) < minWait then
        return false
    end
    local liveTier = getLiveDumbbellTier()
    local firedOk = true
    if liveTier > 0 or appliedDumbbellIdx > 0 then
        firedOk = State.fireRemote({ "FistWeight_Request", 0 }) == true
        if firedOk then
            State.lastSwapAt = os.clock()
            Watcher.recordAction("DUMBBELL", "Unequipped Dumbbell")
        end
    end
    if char and hum and char:FindFirstChild("Fist Training2") ~= nil then
        pcall(hum.UnequipTools, hum)
    end
    if firedOk or liveTier == 0 then
        appliedDumbbellIdx = 0
        gearState.lastDumbbellFireAt = 0
        gearState.dumbbellEquipAt = 0
        gearState.pendingDumbbellTier = 0
        gearState.pendingDumbbellCheckAt = 0
        gearState.dumbbellBackoffTier = 0
        gearState.dumbbellBackoffUntil = 0
        gearState.dumbbellFailCount = 0
    end
    hideWeightFrame("FistUpgradeFrame")
    return firedOk or liveTier == 0
end

function TrainService.unequipDumbbellIfNeeded(force)
    local char = State.getCharacter()
    local hasToolOut = char and char:FindFirstChild("Fist Training2") ~= nil
    if getLiveDumbbellTier() > 0 or appliedDumbbellIdx > 0 or hasToolOut then
        return TrainService.applyDumbbellNow(0, force == true)
    end
    return true
end

function TrainService.applyBodyChainNow(idx, force)
    local target = tonumber(idx) or 0
    local alive, char, _, hum = isCharAlive()
    if target > 0 then
        if (not alive) or findTool("BTWeight") == nil then
            return false
        end
        local now = os.clock()
        verifyPendingChain(now)
        local liveTier = getLiveBTChainTier()
        if char:FindFirstChild("BTWeight") ~= nil and (liveTier == target or appliedChainIdx == target) then
            if gearState.pendingChainTier == target and now < gearState.pendingChainCheckAt then
                hideWeightFrame("BTWeightFrame")
                return true
            end
            appliedChainIdx = target
            hideWeightFrame("BTWeightFrame")
            return true
        end
        if gearState.chainBackoffTier == target and now < gearState.chainBackoffUntil then
            return false
        end
        local swapWait = (gearState.chainWarpUnequipAt > 0 and (now - gearState.chainWarpUnequipAt) < 10.0) and 0.55 or SWAP_COOLDOWN
        if (now - State.lastSwapAt) < swapWait then
            return false
        end
        if char:FindFirstChild("BTWeight") == nil then
            if tsState.flySyncManaged == true then
                tsState.syncAirborneFly(false)
            end
            TrainService.equipToolNow("BTWeight")
            gearState.chainEquipAt = now
            return false
        end
        if gearState.chainEquipAt > 0 and (now - gearState.chainEquipAt) < 0.08 then
            return false
        end
        if getLiveBTChainTier() ~= target then
            local ok = State.fireRemote({ "BTWeight_Request", target })
            if not ok then
                return false
            end
            local tNow = os.clock()
            State.lastSwapAt = tNow
            gearState.chainWarpUnequipAt = 0
            appliedChainIdx = target
            gearState.pendingChainTier = target
            gearState.pendingChainCheckAt = tNow + 0.75
            gearState.chainEquipAt = 0
            hideWeightFrame("BTWeightFrame")
            Watcher.recordAction("CHAIN", "Requested Body Chain tier " .. tostring(target))
            return true
        end
        gearState.chainEquipAt = 0
        return false
    end

    local isWarpUnequip = (force == "warp")
    local isEmergencyUnequip = (force == "emergency")
    if force == true then
        gearState.chainWarpUnequipAt = 0
    elseif isEmergencyUnequip then
        gearState.chainWarpUnequipAt = 0
    end
    if not isEmergencyUnequip then
        local minWait = (force == true or isWarpUnequip) and 0.50 or SWAP_COOLDOWN
        if (os.clock() - State.lastSwapAt) < minWait then
            return false
        end
    elseif char and hum then
        pcall(hum.UnequipTools, hum)
    end
    local liveTier = getLiveBTChainTier()
    local firedOk = true
    local firedRemote = false
    if liveTier > 0 or appliedChainIdx > 0 or isEmergencyUnequip then
        firedOk = State.fireRemote({ "BTWeight_Request", 0 }) == true
        if firedOk then
            local tNow = os.clock()
            State.lastSwapAt = tNow
            gearState.chainUnequippedAt = tNow
            firedRemote = true
            if isWarpUnequip then
                gearState.chainWarpUnequipAt = tNow
            end
            Watcher.recordAction("CHAIN", isEmergencyUnequip and "Emergency unequipped Body Chain" or "Unequipped Body Chain")
        end
    end
    if char and hum and char:FindFirstChild("BTWeight") ~= nil and (((not isWarpUnequip) or (not firedRemote)) or isEmergencyUnequip) then
        pcall(hum.UnequipTools, hum)
    end
    if firedOk or liveTier == 0 then
        appliedChainIdx = 0
        gearState.chainEquipAt = 0
        gearState.pendingChainTier = 0
        gearState.pendingChainCheckAt = 0
        gearState.chainBackoffTier = 0
        gearState.chainBackoffUntil = 0
        gearState.chainFailCount = 0
    end
    hideWeightFrame("BTWeightFrame")
    return firedOk or liveTier == 0
end

function TrainService.unequipChainIfNeeded()
    local char = State.getCharacter()
    local hasToolOut = char and char:FindFirstChild("BTWeight") ~= nil
    if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or hasToolOut then
        return TrainService.applyBodyChainNow(0, true)
    end
    return true
end

function TrainService.getBtRetreatState()
    return {
        active = btRetreatActive,
        deep = btDeepRetreat,
        emergency = btEmergencyRetreat,
        appliedChainIdx = appliedChainIdx,
        liveChainTier = getLiveBTChainTier(),
    }
end

function TrainService.getBtLadderTelemetry()
    local bt = math.max(1, tonumber(State.getStat("BT")) or 0)
    local effMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local ratio = effMaxHp / bt
    local btMode = tostring(Config.get("tr_bt_mode") or "Safe AFK")
    local btSafetyMult = tonumber(Config.get("tr_bt_safety_mult")) or 2.5
    local activeNetRate = tonumber(btDutyState.activeNetRatePerSec) or 0
    local modeStateStr = tostring(btDutyState.state or "OFF")
    local bp = (type(Registry.getNextTrainingBreakpoint) == "function")
        and Registry.getNextTrainingBreakpoint("BT", { btMode = btMode, btSafetyMult = btSafetyMult })
        or nil
    local nextStepStr = tostring(btDutyState.nextStepLabel or "None")
    local nextNeed = tonumber(btDutyState.nextStepMinReqBT) or 0
    if btMode ~= "Death-Train" and modeStateStr ~= "SAFE" and modeStateStr ~= "OFF" then
        modeStateStr = "SAFE"
    end
    if bp and (nextStepStr == "None" or (btMode ~= "Death-Train" and type(bp.label) == "string" and #bp.label > 0)) then
        nextStepStr = tostring(bp.label)
        nextNeed = tonumber(bp.req) or nextNeed
    end
    if nextStepStr ~= "None" and nextNeed > 0 then
        nextStepStr = string.format("%s (Need %s)", nextStepStr, State.formatNumber(nextNeed))
    end
    local text = string.format(
        "BT Ladder [%s]: %s | Next: %s | Mode: %s | HP/BT: %.2fx",
        btMode,
        tostring(btDutyState.currentStepLabel or "None"),
        nextStepStr,
        modeStateStr,
        ratio
    )
    local demotedCount = 0
    if type(btDutyState.thermal) == "table" and type(btDutyState.thermal.demoted) == "table" then
        for _ in pairs(btDutyState.thermal.demoted) do
            demotedCount = demotedCount + 1
        end
    end
    return {
        btMode = btMode,
        currentStep = btDutyState.currentStepLabel or "None",
        nextStep = btDutyState.nextStepLabel or "None",
        nextBreakpoint = bp,
        selfHealStep = btDutyState.selfHealStepLabel or "None",
        overclockState = modeStateStr,
        sameChainOscActive = btDutyState.sameChainOscActive == true,
        sameChainOscCount = tonumber(btDutyState.sameChainOscCount) or 0,
        activeNetRatePerSec = activeNetRate,
        hpBtRatio = ratio,
        thermal = {
            decision = tostring((btDutyState.thermal and btDutyState.thermal.lastDecision) or "IDLE"),
            lastNetRate = tonumber(btDutyState.thermal and btDutyState.thermal.lastNetRate) or 0,
            lowStreak = tonumber(btDutyState.thermal and btDutyState.thermal.lowStreak) or 0,
            demotedCount = demotedCount,
        },
        text = text,
    }
end

local function pickBestLegWeight(targetStat)
    if Config.get("tr_auto_weight") ~= true then
        return tonumber(Config.get("tr_manual_weight")) or 0
    end
    TrainService.ensureWarnWatcher()
    local ms = State.getStat("MS")
    local jf = State.getStat("JF")
    if sessionMaxWeightTier ~= nil and sessionCapStatLevel > 0 then
        local capStat = tsState.weightCapTargetStat
        local curCapVal
        if capStat == "MS" then
            curCapVal = ms
        elseif capStat == "JF" then
            curCapVal = jf
        else
            local effStat = tostring(targetStat or State.activeTrainStat or "")
            if effStat == "MS" then
                curCapVal = ms
            elseif effStat == "JF" then
                curCapVal = jf
            else
                curCapVal = math.max(ms, jf)
            end
        end
        if curCapVal >= (sessionCapStatLevel * 1.20) then
            sessionMaxWeightTier = nil
            sessionCapStatLevel = 0
            tsState.weightCapTargetStat = nil
        end
    end

    local weights = Registry.getLegWeights()
    local best = 0
    for _, w in ipairs(weights) do
        local reqMS = tonumber(w.reqMS) or tonumber(w.reqStat) or 0
        local reqJF = tonumber(w.reqJF) or tonumber(w.reqStat) or 0
        if ms >= reqMS and jf >= reqJF then
            if (sessionMaxWeightTier == nil or w.id <= sessionMaxWeightTier) and w.id > best then
                best = w.id
            end
        end
    end
    return best
end

local function ensureDesiredLegWeight(targetStat)
    local bestWeight = pickBestLegWeight(targetStat)
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight, {
            needMS = (targetStat ~= "JF"),
            needJF = (targetStat ~= "MS"),
        })
    elseif Config.get("tr_auto_weight") ~= true and (tonumber(Config.get("tr_manual_weight")) or 0) == 0 then
        local liveWeight = select(1, State.getServerMovementStats())
        if liveWeight > 0 then
            TrainService.applyLegWeightNow(0)
        end
    end
    return bestWeight
end

local function pickBestDumbbell()
    if Config.get("tr_auto_dumbbell") ~= true then
        local manualIdx = tonumber(Config.get("tr_manual_dumbbell")) or 0
        for _, d in ipairs(Registry.getDumbbells()) do
            if d.id == manualIdx then
                return d
            end
        end
        return nil
    end
    local fs = State.getStat("FS")
    local mq = State.getStat("MainQuestNo")
    local best = nil
    for _, d in ipairs(Registry.getDumbbells()) do
        if fs >= d.reqStat and mq >= (tonumber(d.reqMainQuest) or 0) then
            if (not best) or (d.give > best.give) or (d.give == best.give and d.id > best.id) then
                best = d
            end
        end
    end
    return best
end

function TrainService.ensureCombatDumbbellNonBlocking()
    local alive, char = isCharAlive()
    if (not alive) or findTool("Fist Training2") == nil then
        return false
    end
    local now = os.clock()
    if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or char:FindFirstChild("BTWeight") ~= nil then
        TrainService.unequipChainIfNeeded()
        return false
    end
    local tool = char:FindFirstChild("Fist Training2")
    if not tool then
        appliedDumbbellIdx = 0
        if now >= (gearState.pendingDumbbellCheckAt or 0) then
            gearState.dumbbellEquipAt = 0
        end
        if TrainService.equipToolNow("Fist Training2") then
            gearState.combatEquipAt = now
            gearState.dumbbellEquipAt = now
        end
        return false
    end
    if (now - gearState.combatEquipAt) >= 0.08 then
        verifyPendingDumbbell(now)
        local db = pickBestDumbbell()
        if db then
            local liveTier = getLiveDumbbellTier()
            local pendingSame = gearState.pendingDumbbellTier == db.id and now < (gearState.pendingDumbbellCheckAt or 0)
            if liveTier == 0 and not pendingSame then
                appliedDumbbellIdx = 0
                gearState.dumbbellEquipAt = 0
            end
            local trusted = char:FindFirstChild("Fist Training2") ~= nil
                and (liveTier == db.id or pendingSame)
            local backedOff = gearState.dumbbellBackoffTier == db.id and now < gearState.dumbbellBackoffUntil
            local swapWait = (gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 10.0) and 0.65 or SWAP_COOLDOWN
            local fireReady = (now - (gearState.lastDumbbellFireAt or 0)) >= swapWait
            if (not trusted) and (not pendingSame) and (not backedOff) and liveTier ~= db.id and (now - State.lastSwapAt) >= swapWait and fireReady then
                local ok = State.fireRemote({ "FistWeight_Request", db.id })
                if ok then
                    State.lastSwapAt = now
                    gearState.lastDumbbellFireAt = now
                    appliedDumbbellIdx = db.id
                    gearState.pendingDumbbellTier = db.id
                    gearState.pendingDumbbellCheckAt = now + 0.75
                    hideWeightFrame("FistUpgradeFrame")
                    Watcher.recordAction("DUMBBELL", "Requested Dumbbell tier " .. tostring(db.id))
                end
            elseif trusted then
                if liveTier == db.id then
                    appliedDumbbellIdx = db.id
                end
                hideWeightFrame("FistUpgradeFrame")
            end
        end
    end
    if (now - lastDumbbellLiftAt) >= 0.95 then
        lastDumbbellLiftAt = now
        pcall(tool.Activate, tool)
    end
    return true
end

function TrainService.hasUnlockedDumbbell()
    if Config.get("tr_zone_mode") == "Manual"
        and Config.get("tr_auto_dumbbell") ~= true
        and (tonumber(Config.get("tr_manual_dumbbell")) or 0) <= 0
    then
        return false
    end
    if findTool("Fist Training2") == nil then
        return false
    end
    return pickBestDumbbell() ~= nil
end

function TrainService.isWeekendX2PivotActive()
    if Config.get("tr_weekend_x2_pivot") ~= true or Config.get("tr_enabled") ~= true then
        if v7State.weekendPivotActive then
            v7State.weekendPivotActive = false
            Watcher.recordAction("WEEKEND", "Weekend x2 Auto-Pivot disabled (resumed normal farm)")
        end
        return false
    end
    local status = type(Registry.detectWeekendStatsStatus) == "function" and Registry.detectWeekendStatsStatus() or "Unknown"
    local active = (status == "Active (x2)")
    if active and not v7State.weekendPivotActive then
        v7State.weekendPivotActive = true
        Watcher.recordAction("WEEKEND", "Weekend x2 active: pausing standalone Blitz/Hunt (keeping Dumbbell-Mob-Sync active)")
    elseif (not active) and v7State.weekendPivotActive then
        v7State.weekendPivotActive = false
        Watcher.recordAction("WEEKEND", "Weekend x2 ended: restoring standalone Blitz/Hunt")
    end
    return active
end

local SKILL_LVL_MAX = {
    BulletPunch = 10,
    SpherePunch = 21,
    SoulAttack = 20,
}

function TrainService.stepAutoMaxSkillLevel()
    if Config.get("cb_auto_max_skill_lvl") ~= true then
        return false
    end
    if State.paused or not State.isSaveLoaded() then
        return false
    end
    local data = State.getClientData()
    local hasPass = type(data) == "table" and (
        (type(data.Inventory) == "table" and data.Inventory.Skill_LVL_Selector_Pass == true)
        or data.Skill_LVL_Selector_Pass == true
    )
    if not hasPass then
        return false
    end
    local now = os.clock()
    local sl = v7State.skillLvl
    if (now - sl.lastFireAt) < 1.5 then
        return false
    end
    local lvlTbl = data.Skill_LVL or data.SkillLVL or data.Skill_LVLs
    if type(lvlTbl) ~= "table" then
        return false
    end
    sl.lastLv = sl.lastLv or {}
    sl.stale = sl.stale or {}
    sl.backoffUntil = sl.backoffUntil or {}
    sl.staleStat = sl.staleStat or {}
    sl.pendingLog = sl.pendingLog or {}
    sl.caps = sl.caps or {}
    sl.cachePath = sl.cachePath or "GenesisHub/cache/skill_lvl_caps.json"
    if not sl.cacheLoaded then
        sl.cacheLoaded = true
        if type(isfile) == "function" and type(readfile) == "function" then
            pcall(function()
                local okEx, exists = pcall(isfile, sl.cachePath)
                if not okEx or not exists then
                    return
                end
                local okRd, raw = pcall(readfile, sl.cachePath)
                if not okRd or type(raw) ~= "string" or #raw == 0 then
                    return
                end
                local decoded = game:GetService("HttpService"):JSONDecode(raw)
                if type(decoded) == "table" then
                    for k, v in pairs(decoded) do
                        if type(k) == "string" and type(v) == "table" then
                            sl.caps[k] = v
                        end
                    end
                end
            end)
        end
    end
    local function saveCaps()
        if type(writefile) ~= "function" or sl.saveInFlight then
            return
        end
        sl.saveInFlight = true
        local snapshot = {}
        for k, v in pairs(sl.caps) do
            snapshot[k] = v
        end
        local outPath = sl.cachePath
        task.spawn(function()
            pcall(function()
                if type(makefolder) == "function" then
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                        makefolder("GenesisHub")
                    end
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                        makefolder("GenesisHub/cache")
                    end
                end
                writefile(outPath, HttpService:JSONEncode(snapshot))
            end)
            sl.saveInFlight = false
        end)
    end
    local tops = (type(Registry.getSkillTops) == "function" and Registry.getSkillTops()) or SKILL_LVL_MAX
    if type(tops) ~= "table" or next(tops) == nil then
        tops = SKILL_LVL_MAX
    end
    local skillKeys = {}
    for k in pairs(tops) do
        if type(k) == "string" and #k > 0 then
            table.insert(skillKeys, k)
        end
    end
    table.sort(skillKeys)
    for _, skillName in ipairs(skillKeys) do
        local curLv = tonumber(lvlTbl[skillName]) or 1
        local maxLv = tonumber(tops[skillName]) or SKILL_LVL_MAX[skillName] or 10
        local prevLv = sl.lastLv[skillName]
        local gateStat = string.find(string.lower(skillName), "soul", 1, true)
            and (tonumber(State.getStat("PP")) or 0)
            or (tonumber(State.getStat("FS")) or 0)
        local cap = sl.caps[skillName]
        local capLocked = false
        if type(cap) == "table" then
            local capLv = tonumber(cap.lv) or 0
            local capGate = tonumber(cap.gateStat) or 0
            if curLv > capLv or gateStat >= (capGate * 5.0) then
                sl.caps[skillName] = nil
                saveCaps()
            else
                capLocked = true
            end
        end
        if prevLv ~= nil and curLv > prevLv then
            local pending = sl.pendingLog[skillName]
            sl.pendingLog[skillName] = nil
            if type(pending) == "table" then
                local fromLv = tonumber(pending.fromLv) or prevLv
                local logMaxLv = tonumber(pending.maxLv) or maxLv
                Watcher.recordAction("SKILL", string.format("Auto Skill LVL: %s %d -> %d (max %d)", skillName, fromLv, curLv, logMaxLv))
            end
            sl.stale[skillName] = 0
            sl.backoffUntil[skillName] = 0
            sl.staleStat[skillName] = nil
        end
        if curLv >= maxLv then
            sl.stale[skillName] = 0
            sl.backoffUntil[skillName] = 0
            sl.staleStat[skillName] = nil
            sl.pendingLog[skillName] = nil
            sl.lastLv[skillName] = curLv
            if sl.caps[skillName] ~= nil then
                sl.caps[skillName] = nil
                saveCaps()
            end
        elseif not capLocked then
            local backoff = tonumber(sl.backoffUntil[skillName]) or 0
            local staleBase = sl.staleStat[skillName]
            local statLocked = staleBase ~= nil and gateStat < (staleBase * 5.0) and now < (backoff + 1800.0)
            if now >= backoff and not statLocked then
                if prevLv ~= nil and curLv <= prevLv then
                    local nextStale = (tonumber(sl.stale[skillName]) or 0) + 1
                    if nextStale >= 2 then
                        sl.stale[skillName] = 0
                        sl.backoffUntil[skillName] = now + 600.0
                        sl.staleStat[skillName] = gateStat
                        sl.lastLv[skillName] = curLv
                        sl.pendingLog[skillName] = nil
                        sl.caps[skillName] = { lv = curLv, gateStat = gateStat, updatedAt = os.time() }
                        saveCaps()
                        Watcher.recordAction("SKILL", string.format("Auto Skill LVL cap cached: %s @ LVL %d", skillName, curLv))
                    else
                        sl.stale[skillName] = nextStale
                        sl.lastFireAt = now
                        sl.lastLv[skillName] = curLv
                        local ok = State.fireRemote({ "ChangeSkillLVL_Request", skillName, "Next" })
                        if ok then
                            sl.pendingLog[skillName] = { fromLv = curLv, maxLv = maxLv }
                        end
                        return true
                    end
                else
                    sl.lastFireAt = now
                    sl.lastLv[skillName] = curLv
                    local ok = State.fireRemote({ "ChangeSkillLVL_Request", skillName, "Next" })
                    if ok then
                        sl.pendingLog[skillName] = { fromLv = curLv, maxLv = maxLv }
                    end
                    return true
                end
            end
        end
    end
    return false
end

function TrainService.shouldDumbbellFarmMobs()
    if Config.get("tr_enabled") ~= true or Config.get("tr_dumbbell_farm_mobs") ~= true then
        return false
    end
    local stat = select(1, TrainService.resolveTargetStat())
    if stat ~= "FS" then
        return false
    end
    return TrainService.hasUnlockedDumbbell() == true
end

function TrainService.shouldCombatDumbbellFallback()
    if State.isDumbbellMobSync == true then
        return true
    end
    return Config.get("cb_enabled") == true
        and Config.get("cb_hold_dumbbell") == true
        and TrainService.hasUnlockedDumbbell() == true
end

function TrainService.pulseDumbbellLift()
    if findTool("Fist Training2") == nil then
        return false
    end
    local db = pickBestDumbbell()
    if db then
        TrainService.applyDumbbellNow(db.id)
    end
    local char = LocalPlayer and LocalPlayer.Character
    local tool = char and char:FindFirstChild("Fist Training2")
    if not tool then
        TrainService.equipToolNow("Fist Training2")
        tool = char and char:FindFirstChild("Fist Training2")
    end
    local now = os.clock()
    if tool and (now - lastDumbbellLiftAt) >= 0.95 then
        lastDumbbellLiftAt = now
        pcall(tool.Activate, tool)
    end
    return tool ~= nil
end

function TrainService.stepPrecisionDumbbellHeartbeat()
    local now = os.clock()
    if (now - lastDumbbellLiftAt) < 0.95 then
        return false
    end
    if State.paused == true
        or State.isDead == true
        or State.isQuestTalking == true
        or State.isRollingPack == true
        or State.isBtDamaging == true
        or isBodyChainActive() == true
    then
        return false
    end
    local wantDumbbell = TrainService.shouldCombatDumbbellFallback() == true
        or (Config.get("tr_enabled") == true
            and State.activeTrainStat == "FS"
            and TrainService.hasUnlockedDumbbell() == true)
    if not wantDumbbell then
        return false
    end
    local alive, char = isCharAlive()
    if (not alive)
        or char:FindFirstChild("Meditate") ~= nil
        or char:FindFirstChild("Push Up") ~= nil
    then
        return false
    end
    local tool = char:FindFirstChild("Fist Training2")
    if tool == nil then
        return false
    end
    lastDumbbellLiftAt = now
    pcall(tool.Activate, tool)
    return true
end

-- --- Target Stat Resolver ---
local function resolveMainQuestStat()
    local curNo = State.getStat("MainQuestNo")
    if curNo == 0 and Config.get("q_auto_main") == true then
        return nil, "quest_ready"
    end
    local qInfo = Registry.getQuestInfo()
    local nextNo = curNo + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(q) ~= "table" then
        return tostring(Config.get("tr_fallback_stat") or "BT"), "fallback"
    end
    local reqs = Registry.parseMainQuestReqs(q)
    if #reqs == 0 then
        return tostring(Config.get("tr_fallback_stat") or "BT"), "fallback"
    end
    local statOrder = { BT = 1, FS = 2, PP = 3, MS = 4, JF = 5 }
    table.sort(reqs, function(a, b)
        if a.met ~= b.met then
            return a.met ~= true
        end
        local oa = statOrder[a.statCode] or 6
        local ob = statOrder[b.statCode] or 6
        if oa ~= ob then
            return oa < ob
        end
        return (tonumber(a.req) or 0) < (tonumber(b.req) or 0)
    end)
    local hasUnfinishedExtra = false
    for _, r in ipairs(reqs) do
        if not r.met then
            if r.kind == "stat" and r.statCode then
                return r.statCode, "quest_stat"
            elseif r.kind == "extra" then
                hasUnfinishedExtra = true
            end
        end
    end
    if hasUnfinishedExtra then
        return nil, "quest_mob"
    end
    return tostring(Config.get("tr_fallback_stat") or "BT"), "quest_ready"
end

function TrainService.setZonePushProvider(fn)
    zonePushState.provider = type(fn) == "function" and fn or nil
end

function TrainService.getActiveZonePushInfo()
    return zonePushState.activeInfo
end

function TrainService.getActiveBreakpointSnipe()
    return tsState.breakpointSnipe
end

function TrainService.getActiveLagCatchup()
    return nil
end

function TrainService.getActiveZonePushEta()
    local trMode = Config.get("tr_mode")
    if Config.get("tr_enabled") ~= true
        or (Config.get("tr_auto_push_next_zone") ~= true and Config.get("tr_auto_snipe_breakpoint") ~= true)
        or (trMode ~= "Quest Priority Auto" and trMode ~= "Main Quest Only" and trMode ~= "Main Quest Auto" and trMode ~= "Smart Balanced")
    then
        return nil
    end
    local zp = zonePushState.activeInfo
    if type(zp) ~= "table" and (State.activeTrainReason == "zone_push" or State.activeTrainReason == "breakpoint_push" or State.activeTrainReason == "breakpoint_snipe") then
        TrainService.resolveTargetStat()
        zp = zonePushState.activeInfo
    end
    if type(zp) ~= "table" or not zp.stat then
        return nil
    end
    local stat = tostring(zp.stat)
    local cur = tonumber(State.getStat(stat)) or tonumber(zp.current) or 0
    local req = tonumber(zp.req) or 0
    if req <= 0 then
        return nil
    end
    local remaining = math.max(0, req - cur)
    local ratePerSec = tonumber(State.getRollingRatePerSec(stat)) or 0
    if ratePerSec ~= ratePerSec or ratePerSec == math.huge or ratePerSec < 0 then
        ratePerSec = 0
    end
    local etaSec = (ratePerSec > 0) and (remaining / ratePerSec) or nil
    local linearEtaSec = etaSec
    local jumpCount = 0
    local nextJumpLabel = nil
    local nextJumpMult = nil
    if ratePerSec > 0 and type(Registry.estimatePiecewiseEta) == "function" then
        local pwSec, pwInfo = Registry.estimatePiecewiseEta(stat, req, ratePerSec)
        if pwSec and type(pwInfo) == "table" then
            etaSec = pwSec
            linearEtaSec = pwInfo.linearEtaSec
            jumpCount = tonumber(pwInfo.jumpCount) or 0
            nextJumpLabel = pwInfo.nextJumpLabel
            nextJumpMult = pwInfo.nextJumpMult
        end
    end
    local etaShortText = etaSec and State.formatDuration(etaSec) or "Calculating..."
    local etaText = etaShortText
    if etaSec and jumpCount > 0 and nextJumpLabel and nextJumpMult then
        local jTag = string.format(" (via %s x%.0f)", tostring(nextJumpLabel), nextJumpMult)
        if (#etaText + #jTag) <= 44 then
            etaText = etaText .. jTag
        end
    end
    if zp.kind == "breakpoint" or zp.kind == "breakpoint_snipe" then
        return {
            stat = stat,
            questType = (zp.kind == "breakpoint_snipe") and "BreakpointSnipe" or "BreakpointPush",
            questLabel = string.format("%s (x%.1f)", tostring(zp.label or (stat .. " Breakpoint")), tonumber(zp.jumpMult) or 1),
            current = cur,
            req = req,
            remaining = remaining,
            ratePerSec = ratePerSec,
            etaSec = etaSec,
            linearEtaSec = linearEtaSec,
            jumpCount = jumpCount,
            nextJumpLabel = nextJumpLabel,
            nextJumpMult = nextJumpMult,
            etaShortText = etaShortText,
            etaText = etaText,
        }
    end
    return {
        stat = stat,
        questType = "ZonePush",
        questLabel = "Zone " .. tostring(zp.zoneId) .. " Push",
        current = cur,
        req = req,
        remaining = remaining,
        ratePerSec = ratePerSec,
        etaSec = etaSec,
        linearEtaSec = linearEtaSec,
        jumpCount = jumpCount,
        nextJumpLabel = nextJumpLabel,
        nextJumpMult = nextJumpMult,
        etaShortText = etaShortText,
        etaText = etaText,
    }
end

function TrainService.resolveTargetStat()
    local nowCache = os.clock()
    local mode = tostring(Config.get("tr_mode") or "Single Stat")
    local cacheKey = string.format(
        "%s|%s|%s|%s|%s|%s",
        mode,
        tostring(Config.get("tr_enabled") == true),
        tostring(Config.get("tr_stat") or "FS"),
        tostring(Config.get("tr_fallback_stat") or "BT"),
        tostring(Config.get("tr_auto_snipe_breakpoint") == true),
        tostring(State.isEvading == true)
    )
    local cached = tsState.resolveTargetCache
    if type(cached) == "table" and cached.key == cacheKey and (nowCache - (cached.at or 0)) < 0.20 then
        return cached.stat, cached.reason
    end
    if type(cached) == "table" and cached.mode ~= mode then
        tsState.resolveTargetCache = nil
    end
    local function computeTargetStat()
    local function recordBrain(kind, stat, rationale, meta)
        local brain = tsState.getBrainService()
        if brain and type(brain.recordDecision) == "function" then
            pcall(brain.recordDecision, kind, stat, rationale, meta)
        end
    end
    local preTarget = nil
    if mode == "Quest Priority Auto" or mode == "Main Quest Auto" then
        preTarget = QuestService.getNextPrioritizedTarget()
        if preTarget then
            local qType = tostring(preTarget.questType or "")
            if qType == "Main" or qType == "Special" or preTarget.kind == "extra" then
                zonePushState.activeInfo = nil
                tsState.breakpointSnipe = nil
                if preTarget.statCode then
                    recordBrain(
                        "PRIORITY",
                        preTarget.statCode,
                        string.format("%s Quest: %s (%s)", qType, tostring(preTarget.name or preTarget.questKey or preTarget.statCode), preTarget.statCode),
                        { label = preTarget.name or qType }
                    )
                    return preTarget.statCode, "priority_" .. string.lower(qType)
                elseif preTarget.kind == "extra" then
                    local evVal = tonumber(preTarget.evTokensPerHr) or 0
                    local mobRat = evVal > 0
                        and string.format("%s Mob Quest: %s (%s Tok/hr)", qType, tostring(preTarget.name or preTarget.questKey or "MK"), State.formatNumber(evVal))
                        or string.format("%s Mob Quest: %s", qType, tostring(preTarget.name or preTarget.questKey or "MK"))
                    recordBrain("MOB_EV", "Mobs", mobRat, { label = preTarget.name or preTarget.questKey or "MK" })
                    return nil, "quest_mob"
                end
            elseif preTarget.preResetSprint == true then
                zonePushState.activeInfo = nil
                tsState.breakpointSnipe = nil
                if preTarget.statCode then
                    recordBrain(
                        "SPRINT",
                        preTarget.statCode,
                        string.format("Pre-Reset Sprint: %s (%s left)", tostring(preTarget.name or preTarget.statCode), State.formatDuration(tonumber(preTarget.resetSec) or 0)),
                        { label = preTarget.name or preTarget.questKey or "Sprint" }
                    )
                    return preTarget.statCode, "priority_sprint"
                elseif preTarget.kind == "extra" then
                    local evVal = tonumber(preTarget.evTokensPerHr) or 0
                    local spRat = evVal > 0
                        and string.format("Pre-Reset Mob Sprint: %s (%s Tok/hr)", tostring(preTarget.name or preTarget.questKey or "MK"), State.formatNumber(evVal))
                        or string.format("Pre-Reset Mob Sprint: %s", tostring(preTarget.name or preTarget.questKey or "MK"))
                    recordBrain("SPRINT", "Mobs", spRat, { label = preTarget.name or preTarget.questKey or "SprintMK" })
                    return nil, "quest_mob"
                end
            elseif qType == "Daily"
                and (tonumber(preTarget.resetSec) or math.huge) <= 1800
                and (tonumber(preTarget.etaSec) or math.huge) <= 1800
                and preTarget.statCode
            then
                zonePushState.activeInfo = nil
                tsState.breakpointSnipe = nil
                recordBrain(
                    "SPRINT",
                    preTarget.statCode,
                    string.format("Urgent Daily: %s (%s left)", tostring(preTarget.name or preTarget.statCode), State.formatDuration(tonumber(preTarget.resetSec) or 0)),
                    { label = preTarget.name or preTarget.questKey or "UrgentDaily" }
                )
                return preTarget.statCode, "priority_daily"
            end
        end
    end
    local function evaluateCliffBreakpointSnipe()
        if Config.get("tr_enabled") ~= true
            or State.paused == true
            or State.updateGuardPaused == true
            or State.isEvading == true
            or State.isCombatRetreating == true
            or State.isQuestTalking == true
            or State.isRollingPack == true
            or Config.get("event_xmas_auto_enabled") == true
        then
            tsState.breakpointSnipe = nil
            return nil
        end
        local function isStatAreaUnlocked(stat)
            if type(Registry.getTrainingAreas) ~= "function" then
                return true
            end
            local okAreas, areas = pcall(Registry.getTrainingAreas, stat)
            if not okAreas or type(areas) ~= "table" or #areas == 0 then
                return true
            end
            for _, a in ipairs(areas) do
                if type(a) == "table" and a.verified == true then
                    if type(Registry.canUseTrainingArea) ~= "function" or Registry.canUseTrainingArea(a, stat) then
                        return true
                    end
                end
            end
            return false
        end
        local function getPwEta(statName, reqVal)
            local estRate = 0
            if type(Registry.estimateStatRatePerSec) == "function" then
                local okRate, r = pcall(Registry.estimateStatRatePerSec, statName, { useColdEstimate = true })
                if okRate then
                    estRate = tonumber(r) or 0
                end
            end
            if estRate <= 0 then
                return math.huge
            end
            if type(Registry.estimatePiecewiseEta) == "function" then
                local okPw, pw = pcall(Registry.estimatePiecewiseEta, statName, reqVal, estRate)
                if okPw and type(pw) == "number" and pw >= 0 and pw == pw then
                    return pw
                end
            end
            local curVal = tonumber(State.getStat(statName)) or 0
            return math.max(0, (reqVal - curVal) / estRate)
        end
        if type(tsState.breakpointSnipe) == "table" then
            local active = tsState.breakpointSnipe
            local cur = tonumber(State.getStat(active.stat)) or 0
            local targetReq = tonumber(active.targetReq) or math.huge
            if cur >= targetReq then
                Watcher.recordAction("SNIPE", string.format("Reached %s breakpoint %s (%s)", tostring(active.stat), tostring(active.label), State.formatNumber(cur)))
                tsState.breakpointSnipe = nil
                tsState.resolveTargetCache = nil
                if type(Registry.invalidateColdRateCache) == "function" then
                    pcall(Registry.invalidateColdRateCache, active.stat)
                end
                if type(QuestService.invalidatePrioritizedCache) == "function" then
                    pcall(QuestService.invalidatePrioritizedCache)
                end
            else
                local refreshedPw = getPwEta(active.stat, targetReq)
                local origCap = tonumber(active.origCap) or 1200
                local superAllowed = (active.isSuperDomino ~= true) or (Config.get("brain_super_domino_enabled") ~= false)
                if superAllowed and refreshedPw <= (origCap * 1.25) and isStatAreaUnlocked(active.stat) then
                    active.etaSec = refreshedPw
                    active.pct = (targetReq > 0) and math.clamp((cur / targetReq) * 100, 0, 100) or (tonumber(active.pct) or 0)
                    zonePushState.activeInfo = {
                        kind = "breakpoint_snipe",
                        stat = active.stat,
                        label = active.label,
                        jumpMult = active.jumpMult,
                        pct = active.pct,
                        current = cur,
                        req = targetReq,
                        etaSec = refreshedPw,
                        rationale = active.rationale,
                        dominoSavedSec = active.dominoSavedSec,
                        overlapCount = active.overlapCount,
                        isSuperDomino = active.isSuperDomino == true,
                    }
                    recordBrain(
                        "SNIPE",
                        active.stat,
                        active.rationale or string.format("Hold Snipe %s %s (x%s)", tostring(active.stat), tostring(active.label), State.formatNumber(active.jumpMult or 1)),
                        active
                    )
                    return active.stat
                end
                tsState.breakpointSnipe = nil
            end
        end
        local best = nil
        local brain = (Config.get("brain_domino_enabled") ~= false) and tsState.getBrainService() or nil
        if brain and type(brain.evaluateDominoSnipe) == "function" then
            local okDom, domBest = pcall(brain.evaluateDominoSnipe, {
                getPwEta = getPwEta,
                isAreaUnlocked = isStatAreaUnlocked,
                dailyTargets = QuestService.getDailyQuestTargets(),
                weeklyTargets = QuestService.getWeeklyQuestTargets(),
                hasDumbbellMobSync = (Config.get("tr_dumbbell_farm_mobs") == true and TrainService.hasUnlockedDumbbell() == true),
                concurrentMsJf = (Config.get("tr_concurrent_ms_jf") == true),
            })
            if okDom and type(domBest) == "table" and domBest.stat then
                best = domBest
            end
        elseif type(Registry.getNextTrainingBreakpoint) == "function" then
            local bestScore = -1
            for _, stat in ipairs({ "FS", "BT", "PP" }) do
                local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
                if okBp and type(bp) == "table" and bp.unlocked ~= false then
                    local pct = tonumber(bp.progressPct) or 0
                    local jm = tonumber(bp.jumpMult) or 1
                    local req = tonumber(bp.req) or 0
                    local cur = tonumber(bp.current) or (tonumber(State.getStat(stat)) or 0)
                    if req > cur and isStatAreaUnlocked(stat) then
                        local pwSec = getPwEta(stat, req)
                        local isQuickCliff = (jm >= 2 and pwSec <= 1200 and pct >= 75)
                        local isMegaCliff = (jm >= 20 and pwSec <= 14400 and pct >= 20)
                        if isQuickCliff or isMegaCliff then
                            local score = jm / math.max(pwSec / 60, 1)
                            if score > bestScore then
                                bestScore = score
                                best = {
                                    stat = stat,
                                    targetReq = req,
                                    label = tostring(bp.label or (stat .. " Next Tier")),
                                    jumpMult = jm,
                                    pct = pct,
                                    etaSec = pwSec,
                                    origCap = isMegaCliff and 14400 or 1200,
                                }
                            end
                        end
                    end
                end
            end
        end
        tsState.breakpointSnipe = best
        if best and best.stat then
            zonePushState.activeInfo = {
                kind = "breakpoint_snipe",
                stat = best.stat,
                label = best.label,
                jumpMult = best.jumpMult,
                pct = best.pct,
                current = tonumber(State.getStat(best.stat)) or 0,
                req = best.targetReq,
                etaSec = best.etaSec,
                dominoSavedSec = best.dominoSavedSec,
                overlapCount = best.overlapCount,
                rationale = best.rationale,
                isSuperDomino = best.isSuperDomino == true,
            }
            recordBrain(
                "SNIPE",
                best.stat,
                best.rationale or string.format("Snipe %s %s (x%s): %s invest", tostring(best.stat), tostring(best.label), State.formatNumber(best.jumpMult or 1), State.formatDuration(best.etaSec or 0)),
                best
            )
            return best.stat
        end
        return nil
    end
    if (mode ~= "Quest Priority Auto" and mode ~= "Main Quest Auto" and mode ~= "Smart Balanced")
        or Config.get("tr_auto_snipe_breakpoint") ~= true
    then
        tsState.breakpointSnipe = nil
    else
        local snipeStat = evaluateCliffBreakpointSnipe()
        if snipeStat then
            return snipeStat, "breakpoint_snipe"
        end
    end
    if Config.get("tr_auto_push_next_zone") == true
        and (mode == "Quest Priority Auto" or mode == "Main Quest Only" or mode == "Main Quest Auto")
        and type(zonePushState.provider) == "function"
    then
        local okInfo, info = pcall(zonePushState.provider)
        local minPct = tonumber(Config.get("tr_zone_push_min_pct")) or 80
        if okInfo and type(info) == "table" and info.needStat ~= nil and (tonumber(info.minPct) or 0) >= minPct then
            zonePushState.activeInfo = {
                zoneId = info.zoneId,
                stat = info.needStat,
                pct = (info.needStat == "BT") and (tonumber(info.tankPct) or 0) or (tonumber(info.dpsPct) or 0),
                tankPct = info.tankPct,
                dpsPct = info.dpsPct,
                current = (info.needStat == "BT") and (tonumber(info.bt) or 0) or (tonumber(info.dpsCur) or 0),
                req = (info.needStat == "BT") and (tonumber(info.reqBT) or 0) or (tonumber(info.dpsReq) or 0),
            }
            return info.needStat, "zone_push"
        end
    end
    if Config.get("tr_auto_push_next_zone") == true
        and (mode == "Quest Priority Auto" or mode == "Main Quest Auto" or mode == "Main Quest Only" or mode == "Smart Balanced")
        and type(Registry.getNextTrainingBreakpoint) == "function"
    then
        local minPct = tonumber(Config.get("tr_zone_push_min_pct")) or 80
        local bestBp = nil
        local bestScore = -1
        for _, s in ipairs({ "FS", "BT", "PP" }) do
            local bp = Registry.getNextTrainingBreakpoint(s)
            if type(bp) == "table" then
                local jm = tonumber(bp.jumpMult) or 0
                local pct = tonumber(bp.progressPct) or 0
                local qualified = (jm >= 5 and pct >= math.max(70, minPct)) or (jm >= 10 and pct >= 65)
                if qualified then
                    local score = jm * pct
                    if score > bestScore then
                        bestScore = score
                        bestBp = bp
                    end
                end
            end
        end
        if bestBp then
            zonePushState.activeInfo = {
                kind = "breakpoint",
                stat = bestBp.stat,
                label = bestBp.label,
                jumpMult = bestBp.jumpMult,
                pct = bestBp.progressPct,
                current = bestBp.current,
                req = bestBp.req,
                curGive = bestBp.curGive,
                nextGive = bestBp.nextGive,
            }
            return bestBp.stat, "breakpoint_push"
        end
    end
    zonePushState.activeInfo = nil
    if mode == "Single Stat" then
        return tostring(Config.get("tr_stat") or "FS"), "single"
    elseif mode == "Smart Balanced" then
        local order = { "FS", "BT", "PP", "MS", "JF" }
        local lowestStat = "FS"
        local lowestVal = math.huge
        for _, s in ipairs(order) do
            local v = State.getStat(s)
            if v < lowestVal then
                lowestVal = v
                lowestStat = s
            end
        end
        return lowestStat, "balanced"
    elseif mode == "Main Quest Only" then
        return resolveMainQuestStat()
    elseif mode == "Main Quest Auto" or mode == "Quest Priority Auto" then
        local target = preTarget or QuestService.getNextPrioritizedTarget()
        if target then
            if target.statCode then
                local evVal = tonumber(target.evTokensPerHr) or 0
                local qRat = evVal > 0
                    and string.format("%s (%s): %s Tok/hr", tostring(target.name or target.questType or "Quest"), target.statCode, State.formatNumber(evVal))
                    or string.format("%s (%s)", tostring(target.name or target.questType or "Quest"), target.statCode)
                recordBrain("QUEST_EV", target.statCode, qRat, { label = target.name or target.questKey or target.statCode })
                return target.statCode, "priority_" .. string.lower(tostring(target.questType or "quest"))
            elseif target.kind == "extra" then
                local evVal = tonumber(target.evTokensPerHr) or 0
                local mobRat = evVal > 0
                    and string.format("%s Mob Quest: %s (%s Tok/hr)", tostring(target.questType or "Quest"), tostring(target.name or target.questKey or "MK"), State.formatNumber(evVal))
                    or string.format("%s Mob Quest: %s", tostring(target.questType or "Quest"), tostring(target.name or target.questKey or "MK"))
                recordBrain("MOB_EV", "Mobs", mobRat, { label = target.name or target.questKey or "MK" })
                return nil, "quest_mob"
            end
        end
        if State.getStat("MainQuestNo") == 0 and Config.get("q_auto_main") == true and not State.isDataDesynced() then
            return nil, "quest_ready"
        end
        local fbStat = tostring(Config.get("tr_fallback_stat") or "BT")
        recordBrain("FALLBACK", fbStat, "Quest goals met -> Fallback " .. fbStat, { label = "Fallback:" .. fbStat })
        return fbStat, "quest_ready"
    elseif mode == "Target Queue" then
        local queue = {
            { stat = "FS", key = "tr_target_fs" },
            { stat = "BT", key = "tr_target_bt" },
            { stat = "PP", key = "tr_target_pp" },
            { stat = "MS", key = "tr_target_ms" },
            { stat = "JF", key = "tr_target_jf" },
        }
        for _, item in ipairs(queue) do
            local target = State.parseShorthand(Config.get(item.key))
            if target > 0 and State.getStat(item.stat) < target then
                return item.stat, "queue"
            end
        end
        return nil, "queue_done"
    end
    return "FS", "default"
    end
    local resStat, resReason = computeTargetStat()
    tsState.resolveTargetCache = {
        at = os.clock(),
        key = cacheKey,
        mode = mode,
        stat = resStat,
        reason = resReason,
    }
    return resStat, resReason
end

function TrainService.getNextRankETA()
    local nextRank = State.getNextRankReqs()
    if not nextRank then
        return "Next Rank: Max / Unknown"
    end
    local req = nextRank.req
    if type(req) ~= "table" then
        return "Next Rank: " .. nextRank.nickname
    end
    local tpReq = tonumber(req.TotalPower or req.TP) or 0
    local aliveReq = tonumber(req.AliveTime) or 0
    local parts = {}
    if tpReq > 0 then
        local rates = State.getSessionRates()
        local tpRate = rates.FS + rates.BT + rates.PP + rates.MS + rates.JF
        local eta = State.computeETA(State.getStat("TP"), tpReq, tpRate)
        table.insert(parts, string.format("TP %s (%s)", State.formatNumber(tpReq), eta))
    end
    if aliveReq > 0 then
        local curAlive = State.getStat("AliveTime")
        local remMin = math.max(0, math.ceil(aliveReq - curAlive))
        table.insert(parts, remMin <= 0 and "AliveTime Done" or ("Alive ~" .. State.formatDuration(remMin * 60)))
    end
    return string.format("Next Rank (%s): %s", nextRank.nickname, #parts > 0 and table.concat(parts, " | ") or "Ready")
end

-- --- Training Execution Per Stat ---
local function findManualArea(statKey)
    local perStatKey = "tr_manual_zone_" .. string.lower(statKey)
    local manualName = tostring(Config.get(perStatKey) or "")
    if #manualName == 0 then
        return nil
    end
    for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
        if area.label == manualName or area.name == manualName then
            return area
        end
    end
    return nil
end

local function ensureInsideArea(area, statKey)
    if not area or not area.part then
        return false
    end
    local hrp = State.getHRP()
    if not hrp then
        return false
    end
    if Movement.isInsideBox(hrp.Position, area.part, -0.5) then
        State.setCurrentZone(area.label)
        State.setFarmAnchor(hrp.CFrame, statKey, State.lastFarmAnchor and State.lastFarmAnchor.toolName or nil, area.label)
        return true
    end
    local cf, useSky = Registry.computeSafeStandCFrame(area.part, statKey)
    if not cf then
        return false
    end
    local ok = Movement.tpTo(cf, { skyPlatform = useSky, allowNativeSkillTp = true })
    if ok then
        State.setCurrentZone(area.label)
        State.setFarmAnchor(cf, statKey, nil, area.label)
        local nowWarp = os.clock()
        if statKey == "BT" and tsState.lastWarpStatKey == "BT" and (nowWarp - tsState.lastWarpLogAt) < BT_WARP_LOG_COOLDOWN then
            tsState.btWarpSuppressedCount = tsState.btWarpSuppressedCount + 1
        else
            local suffix = ""
            if statKey == "BT" and tsState.btWarpSuppressedCount > 0 then
                suffix = string.format(" (x%d cycles)", tsState.btWarpSuppressedCount + 1)
                tsState.btWarpSuppressedCount = 0
            elseif statKey ~= "BT" then
                tsState.btWarpSuppressedCount = 0
            end
            tsState.lastWarpLogAt = nowWarp
            tsState.lastWarpStatKey = statKey
            Watcher.recordAction("WARP", string.format("%s -> %s%s", statKey, area.label, suffix))
        end
    end
    return ok
end

local function pickHighestSafeUnchainedBTArea(areas, bt)
    local best = nil
    local bestGive = -1
    for _, area in ipairs(areas) do
        if area.verified == true and area.part and Registry.canUseTrainingArea(area, "BT") then
            local dmg = tonumber(area.damage) or 0
            if dmg <= 0 or bt >= (dmg * 10) then
                local give = tonumber(area.give) or 0
                if give > bestGive then
                    bestGive = give
                    best = area
                end
            end
        end
    end
    return best
end

function TrainService.syncActiveTrainMetadata(primaryStat, dualStat)
    local _, reason = TrainService.resolveTargetStat()
    local longTermStat = nil
    if reason == "priority_daily" or reason == "priority_weekly" or reason == "priority_sprint" then
        local ltStat, isRealQuest = QuestService.getUnderlyingLongTermStat()
        if isRealQuest == true then
            longTermStat = ltStat
        end
    end
    State.setActiveTrainStats(primaryStat, dualStat, reason, longTermStat)
end

function TrainService.stepDumbbellFallback(isHpRetreat)
    TrainService.unequipTrainingLocks()
    State.isBtDamaging = false
    exitRealFly(true)
    currentDeathTrainActive = false
    TrainService.unequipChainIfNeeded()

    if isHpRetreat == true then
        State.setActiveTrainStats("FS", nil)
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        if State.isDumbbellMobSync == true or TrainService.shouldCombatDumbbellFallback() then
            TrainService.ensureCombatDumbbellNonBlocking()
        end
        State.setCurrentZone("Sky Perch (FS Regen)")
        State.setDoing("Dumbbell FS: Sky Perch Regen", "Train FS")
        return true
    end

    local spot = tostring(Config.get("tr_dumbbell_fallback_spot") or "Best Safe BT Zone (BT+FS)")
    if spot == "High Sky (Safe)" or spot == "High Sky" then
        spot = "Sky Perch (In-Bounds)"
    end
    if spot == "Best Safe BT Zone (BT+FS)" then
        local areas = Registry.getTrainingAreas("BT")
        local bt = State.getStat("BT")
        local safeBt = pickHighestSafeUnchainedBTArea(areas, bt)
        local safeDmg = safeBt and (tonumber(safeBt.damage) or 0) or 0
        if safeBt and safeBt.part and (safeDmg <= 0 or bt >= (safeDmg * 10)) then
            ensureInsideArea(safeBt, "BT")
            TrainService.ensureCombatDumbbellNonBlocking()
            TrainService.syncActiveTrainMetadata("FS", "BT")
            local desc = "Dumbbell @ " .. safeBt.label
            State.setCurrentZone(desc)
            State.setDoing("Dumbbell FS+BT (" .. safeBt.label .. ")", "Train FS+BT")
            local hrp = State.getHRP()
            if hrp then
                State.setFarmAnchor(hrp.CFrame, "FS", "Fist Training2", desc)
            end
            return true
        end
        spot = "Sky Perch (In-Bounds)"
    end

    if spot == "Sky Perch (In-Bounds)" then
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        TrainService.ensureCombatDumbbellNonBlocking()
        TrainService.syncActiveTrainMetadata("FS", nil)
        State.setCurrentZone("Sky Perch (Dumbbell FS)")
        State.setDoing("Dumbbell FS (Sky Perch)", "Train FS")
        local curHrp = State.getHRP()
        if curHrp then
            State.setFarmAnchor(curHrp.CFrame, "FS", "Fist Training2", "Sky Perch (Dumbbell FS)")
        end
        return true
    end

    if Movement.isInSafeZone() then
        Movement.tpToOutsideSafeZone()
    end
    TrainService.ensureCombatDumbbellNonBlocking()
    TrainService.syncActiveTrainMetadata("FS", nil)
    State.setCurrentZone("Outside SafeZone (Dumbbell FS)")
    State.setDoing("Dumbbell FS (Outside SafeZone)", "Train FS")
    local hrp = State.getHRP()
    if hrp then
        State.setFarmAnchor(hrp.CFrame, "FS", "Fist Training2", "Outside SafeZone (Dumbbell FS)")
    end
    return true
end

local function trainFS()
    TrainService.unequipTrainingLocks()
    State.isBtDamaging = false
    exitRealFly(true)
    currentDeathTrainActive = false
    TrainService.unequipChainIfNeeded()

    local isExplicitManualFs = Config.get("tr_zone_mode") == "Manual"
        and tostring(Config.get("tr_manual_zone_fs") or "") ~= ""
    if TrainService.hasUnlockedDumbbell() and not isExplicitManualFs then
        TrainService.stepDumbbellFallback(false)
        return
    end

    local useManualDumbbell = isExplicitManualFs and TrainService.hasUnlockedDumbbell()
    if not useManualDumbbell then
        TrainService.unequipDumbbellIfNeeded(false)
    end
    local areas = Registry.getTrainingAreas("FS")
    local bestArea = nil

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("FS")
    else
        for _, area in ipairs(areas) do
            if area.verified == true and Registry.canUseTrainingArea(area, "FS") then
                if (not bestArea) or (area.give >= bestArea.give) then
                    bestArea = area
                end
            end
        end
    end

    if bestArea then
        ensureInsideArea(bestArea, "FS")
        if useManualDumbbell then
            TrainService.ensureCombatDumbbellNonBlocking()
            TrainService.pulseDumbbellLift()
            State.setDoing("Training FS Dumbbell (" .. bestArea.label .. ")", "Train FS")
            if State.lastFarmAnchor then
                State.lastFarmAnchor.toolName = "Fist Training2"
            end
        else
            TrainService.equipToolNow("Fist Training")
            State.setDoing("Training FS (" .. bestArea.label .. ")", "Train FS")
            if State.lastFarmAnchor then
                State.lastFarmAnchor.toolName = "Fist Training"
            end
        end
    else
        if useManualDumbbell then
            TrainService.ensureCombatDumbbellNonBlocking()
            TrainService.pulseDumbbellLift()
            State.setCurrentZone("Open Air (Dumbbell FS)")
            State.setDoing("Training FS (Dumbbell)", "Train FS")
            local hrp = State.getHRP()
            if hrp then
                State.setFarmAnchor(hrp.CFrame, "FS", "Fist Training2", "Open Air (Dumbbell FS)")
            end
        else
            TrainService.equipToolNow("Fist Training")
            State.setCurrentZone("Open Air (FS)")
            State.setDoing("Training FS (Fist Training)", "Train FS")
            local hrp = State.getHRP()
            if hrp then
                State.setFarmAnchor(hrp.CFrame, "FS", "Fist Training", "Open Air (FS)")
            end
        end
    end
end

local function trainBT()
    if Config.get("tr_dual_bt_pp_fly") ~= true then
        TrainService.unequipTrainingLocks()
    end
    local bt = State.getStat("BT")
    local mq = State.getStat("MainQuestNo")
    local btMode = tostring(Config.get("tr_bt_mode") or "Safe AFK")
    local safetyMult = tonumber(Config.get("tr_bt_safety_mult")) or 2.5
    local areas = Registry.getTrainingAreas("BT")
    local chains = Registry.getBodyChains()

    local bestArea = nil
    local bestChainIdx = 0
    local isDeath = false
    local dualStat = nil
    local ladder = {}
    local bestStepIdx = 0

    local function ensureChainUnequippedBeforeWarp(targetArea, targetChainIdx, forceUnequipForDeepRetreat)
        if not targetArea or not targetArea.part then
            return true
        end
        local desiredTier = tonumber(targetChainIdx) or 0
        local liveTier = getLiveBTChainTier()
        if desiredTier > 0 and desiredTier == liveTier then
            return true
        end
        local hrp = State.getHRP()
        local inside = hrp and Movement.isInsideBox(hrp.Position, targetArea.part, -0.5)
        if (not inside) and (liveTier > 0 or appliedChainIdx > 0) then
            return TrainService.applyBodyChainNow(0, "warp") == true
        end
        return true
    end

    local function applyLadderStep(step, isDeepRetreat)
        if not ensureChainUnequippedBeforeWarp(step.area, step.chainIdx, isDeepRetreat == true) then
            return false
        end
        ensureInsideArea(step.area, "BT")
        if step.chainIdx > 0 then
            TrainService.applyBodyChainNow(step.chainIdx)
        else
            TrainService.applyBodyChainNow(0, true)
        end
        return true
    end

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("BT")
        if Config.get("tr_auto_chain") == true and #chains > 0 and findTool("BTWeight") ~= nil then
            local bestChainGive = -1
            for _, ch in ipairs(chains) do
                local reqBt = math.max(ch.reqStat or 0, ch.areaStartBT or 0)
                if bt >= reqBt then
                    local chGive = tonumber(ch.give) or 0
                    if chGive > bestChainGive or (chGive == bestChainGive and ch.id > bestChainIdx) then
                        bestChainGive = chGive
                        bestChainIdx = ch.id
                    end
                end
            end
        elseif Config.get("tr_auto_chain") ~= true then
            bestChainIdx = tonumber(Config.get("tr_manual_chain")) or 0
        end
    else
        local verifiedAreas = {}
        for _, area in ipairs(areas) do
            if area.verified == true and area.part and mq >= (tonumber(area.reqMainQuest) or 0) then
                table.insert(verifiedAreas, area)
            end
        end

        local btLogBucket = math.floor(math.log10(math.max(1, bt)) * 10)
        local maxChainId = (#chains > 0 and chains[#chains] and tonumber(chains[#chains].id)) or #chains
        local autoChainReady = (Config.get("tr_auto_chain") == true and #chains > 0 and findTool("BTWeight") ~= nil)
        local ladderCacheKey = string.format("%d|%d|%s|%d|%.2f|%s", btLogBucket, maxChainId, tostring(btMode), #verifiedAreas, safetyMult, autoChainReady and "1" or "0")
        local cachedLadder = tsState.btLadderCache
        local cacheValid = type(cachedLadder) == "table"
            and cachedLadder.key == ladderCacheKey
            and type(cachedLadder.ladder) == "table"
            and (#cachedLadder.ladder == 0 or (cachedLadder.ladder[1].area and cachedLadder.ladder[1].area.part and cachedLadder.ladder[1].area.part.Parent ~= nil))

        if cacheValid then
            ladder = cachedLadder.ladder
        else
            for vIdx, area in ipairs(verifiedAreas) do
                local safeReq = math.max(area.reqStat, area.damage * safetyMult)
                local deathReq = math.max(area.reqStat, (area.damage > 0) and (area.damage / 10) or area.reqStat)
                local useDeath = (btMode == "Death-Train") and (bt < safeReq)
                table.insert(ladder, {
                    chainIdx = 0,
                    areaIdx = vIdx,
                    area = area,
                    safeReqBT = safeReq,
                    reqBT = useDeath and deathReq or safeReq,
                    give = tonumber(area.give) or 0,
                    isDeath = useDeath,
                })
            end

            if autoChainReady then
                for _, ch in ipairs(chains) do
                    local reqMulti = tonumber(ch.reqMulti) or 0
                    local areaStart = tonumber(ch.areaStartBT) or 0
                    local baseReq = (reqMulti > 0) and reqMulti or ((areaStart > 0) and areaStart or (tonumber(ch.reqStat) or 0))
                    local minBaseReq = (areaStart > 0) and areaStart or baseReq
                    local reqGrowth = tonumber(ch.reqGrowth) or 2.65
                    local chGive = math.max(1, tonumber(ch.give) or 1)
                    local giveGrowth = tonumber(ch.giveGrowth) or 2
                    for vIdx, area in ipairs(verifiedAreas) do
                        local minReqBT = minBaseReq * (reqGrowth ^ math.max(0, vIdx - 1))
                        local safeReqBT = baseReq * (reqGrowth ^ math.max(0, vIdx - 1))
                        table.insert(ladder, {
                            chainIdx = ch.id,
                            areaIdx = vIdx,
                            area = area,
                            minReqBT = minReqBT,
                            safeReqBT = safeReqBT,
                            reqBT = (btMode == "Death-Train") and minReqBT or safeReqBT,
                            give = chGive * (giveGrowth ^ math.max(0, vIdx - 1)),
                            isDeath = (btMode == "Death-Train" and bt < safeReqBT),
                        })
                    end
                end
            end

            table.sort(ladder, function(a, b)
                if a.give ~= b.give then
                    return a.give < b.give
                end
                if a.chainIdx ~= b.chainIdx then
                    return a.chainIdx < b.chainIdx
                end
                return a.areaIdx < b.areaIdx
            end)

            tsState.btLadderCache = {
                key = ladderCacheKey,
                btLogBucket = btLogBucket,
                maxChainId = maxChainId,
                btMode = btMode,
                ladder = ladder,
            }
        end

        for idx, step in ipairs(ladder) do
            if btMode == "Death-Train" and step.safeReqBT ~= nil then
                step.isDeath = (bt < step.safeReqBT)
            end
            if bt >= step.reqBT then
                bestStepIdx = idx
            end
        end

        if bestStepIdx > 0 then
            local bestStep = ladder[bestStepIdx]
            bestArea = bestStep.area
            bestChainIdx = bestStep.chainIdx
            isDeath = bestStep.isDeath == true
        end

        if Config.get("tr_auto_chain") ~= true then
            bestChainIdx = tonumber(Config.get("tr_manual_chain")) or 0
        end
    end

    currentDeathTrainActive = isDeath
    local aliveDefcon = (TrainService.getAliveInsuranceStatus().defcon == 1) and 1 or 2

    if bestArea then
        State.isBtDamaging = (tonumber(bestArea.damage) or 0) > 0
        if Config.get("tr_bt_hp_retreat") == true then
            local hum = State.getHumanoid()
            if (not hum) or hum.Health <= 0 or hum.MaxHealth <= 0 then
                resetBtRetreatState()
            else
                local hpPct = State.getHpPercent()
                local retreatPct = tonumber(Config.get("tr_bt_hp_retreat_pct")) or 35
                local minHyst = (btMode == "Death-Train") and 10 or 5
                local returnPct = math.max(retreatPct + minHyst, tonumber(Config.get("tr_bt_hp_return_pct")) or 85)
                if aliveDefcon == 1 then
                    retreatPct = math.max(retreatPct, 45)
                    returnPct = math.max(returnPct, 90)
                end
                if not btRetreatActive and hpPct <= retreatPct then
                    btRetreatActive = true
                    State.isBtRetreating = true
                elseif btRetreatActive and hpPct >= returnPct then
                    resetBtRetreatState()
                end
            end
        else
            resetBtRetreatState()
        end

        local activeTargetIdx = bestStepIdx
        if #ladder > 0 and bestStepIdx > 0 then
            local chosenIdx = resolveBtDutyCycleStep(ladder, bestStepIdx, bt, btMode, btRetreatActive)
            activeTargetIdx = chosenIdx
            if not btRetreatActive and chosenIdx ~= bestStepIdx and ladder[chosenIdx] then
                local chosenStep = ladder[chosenIdx]
                bestArea = chosenStep.area
                bestChainIdx = chosenStep.chainIdx
                isDeath = chosenStep.isDeath == true
                currentDeathTrainActive = isDeath
            end
        end

        local wantDualFlyBT = (not btRetreatActive)
            and (bestArea ~= nil)
            and (bestChainIdx == 0)
            and not ((Config.get("tr_dual_bt_fs") == true or Config.get("tr_pure_grind_boost") == true) and findTool("Fist Training2") ~= nil)
            and (Config.get("tr_dual_bt_pp_fly") == true)
            and (findTool("Meditate") ~= nil)
            and (Registry.getUnlockedSkills().Fly == true)
        if not wantDualFlyBT then
            exitRealFly(true)
        end

    local function findSameChainStepDown(ladderTbl, floorIdx)
        local cur = ladderTbl[floorIdx]
        if cur and (tonumber(cur.chainIdx) or 0) > 0 and (tonumber(cur.areaIdx) or 0) > 1 then
            local targetAreaIdx = cur.areaIdx - 1
            for _, s in ipairs(ladderTbl) do
                if s.chainIdx == cur.chainIdx and s.areaIdx == targetAreaIdx then
                    return s
                end
            end
        end
        return nil
    end

            if btRetreatActive then
            TrainService.unequipDumbbellIfNeeded(false)
            local hpPct = State.getHpPercent()
            local retreatPct = tonumber(Config.get("tr_bt_hp_retreat_pct")) or 35
            if aliveDefcon == 1 then
                retreatPct = math.max(retreatPct, 45)
            end
            local deepPct = math.min(retreatPct - 1, tonumber(Config.get("tr_bt_hp_deep_retreat_pct")) or 25)
            if aliveDefcon == 1 then
                deepPct = math.min(retreatPct - 1, math.max(deepPct, 30))
            end
            local emergPct = math.min(deepPct - 1, tonumber(Config.get("tr_bt_hp_emergency_pct")) or 15)
            local floorIdx = activeTargetIdx
            local hpBtRatio = State.getEffectiveMaxHp() / math.max(bt, 1)
            local sameChainStep = (Config.get("tr_bt_same_chain_oscillator") ~= false and hpBtRatio >= 25)
                and findSameChainStepDown(ladder, floorIdx)
                or nil
            if (not btDeepRetreat) and (not btEmergencyRetreat) then
                if btTier1EnteredAt == 0 then
                    btTier1EnteredAt = os.clock()
                    btTier1EntryHpPct = hpPct
                elseif sameChainStep ~= nil and hpPct > emergPct and hpPct > deepPct then
                    if (os.clock() - btTier1EnteredAt) >= 3.0 and hpPct < (btTier1EntryHpPct + 1.0) then
                        btDeepRetreat = true
                        btDutyState.sameChainOscActive = false
                        btDutyState.sameChainStepKey = nil
                        Watcher.recordAction("BT_RETREAT", string.format("Same-chain regen stalled %.1f%% -> %.1f%%, escalating to Tier-2", btTier1EntryHpPct, hpPct))
                    end
                elseif (os.clock() - btTier1EnteredAt) >= 5.0 and hpPct < (btTier1EntryHpPct - 2.0) then
                    btDeepRetreat = true
                    Watcher.recordAction("BT_RETREAT", string.format("Tier-1 net-drain %.1f%% -> %.1f%%, escalating to Tier-2", btTier1EntryHpPct, hpPct))
                end
            else
                btTier1EnteredAt = 0
            end
            if btDeepRetreat and (not btEmergencyRetreat) then
                if btTier2EnteredAt == 0 then
                    btTier2EnteredAt = os.clock()
                    btTier2EntryHpPct = hpPct
                elseif (os.clock() - btTier2EnteredAt) >= 5.0 and hpPct < (btTier2EntryHpPct - 2.0) then
                    btEmergencyRetreat = true
                    Watcher.recordAction("BT_RETREAT", string.format("Tier-2 net-drain %.1f%% -> %.1f%%, escalating to Tier-3", btTier2EntryHpPct, hpPct))
                end
            else
                btTier2EnteredAt = 0
            end
            local function findSafeRetreatStep(startIdx)
                for idx = startIdx, 1, -1 do
                    local cand = ladder[idx]
                    if cand and cand.area then
                        local cDmg = tonumber(cand.area.damage) or 0
                        local safeReq = tonumber(cand.safeReqBT or cand.reqBT) or 0
                        if (not cand.isDeath) and bt >= safeReq and (cDmg <= 0 or bt >= (cDmg * 10)) then
                            return cand
                        end
                    end
                end
                return nil
            end
            local function retreatToSafeBasePool(tierLabel)
                local okUnequip = true
                local rChar = State.getCharacter()
                if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or (rChar and rChar:FindFirstChild("BTWeight") ~= nil) then
                    okUnequip = TrainService.applyBodyChainNow(0, "emergency") == true
                end
                rChar = State.getCharacter()
                local rHum = State.getHumanoid()
                local stillHoldingTool = (rChar and rChar:FindFirstChild("BTWeight") ~= nil)
                if (not okUnequip) or stillHoldingTool then
                    if rHum then
                        pcall(rHum.UnequipTools, rHum)
                    end
                    State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })
                    appliedChainIdx = 0
                    if not Movement.isAtSkyPerch(80) then
                        Movement.tpToSkyPerch({ emergency = true })
                    end
                    State.setCurrentZone("Sky Perch (BT Emergency)")
                    State.setDoing(tierLabel .. " (Emergency Sky Perch)", "Train BT")
                    return
                end
                local baseArea = pickHighestSafeUnchainedBTArea(areas, bt)
                if baseArea then
                    ensureInsideArea(baseArea, "BT")
                    State.setDoing(tierLabel .. " (" .. baseArea.label .. ")", "Train BT")
                else
                    if not Movement.isAtSkyPerch(80) then
                        Movement.tpToSkyPerch({ emergency = true })
                    end
                    State.setCurrentZone("Sky Perch (BT Regen)")
                    State.setDoing(tierLabel .. " (Sky Perch Regen)", "Train BT")
                end
            end
            if hpPct <= emergPct or btEmergencyRetreat then
                btEmergencyRetreat = true
                btDutyState.sameChainOscActive = false
                btDutyState.sameChainStepKey = nil
                local emergStep = (floorIdx > 3) and findSafeRetreatStep(floorIdx - 3) or nil
                local emergDmg = (emergStep and emergStep.area) and (tonumber(emergStep.area.damage) or 0) or 0
                if emergStep and emergStep.area and (not emergStep.isDeath) and (emergDmg <= 0 or bt >= (emergDmg * 10)) then
                    applyLadderStep(emergStep, true)
                    btDutyState.currentStepLabel = formatBtStepLabel(emergStep)
                    State.activeBtStepLabel = btDutyState.currentStepLabel
                    State.setDoing(
                        string.format("BT Tier-3 Step-Down (%s + Chain #%s)", emergStep.area.label, tostring(emergStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btDutyState.currentStepLabel = "Safe Regen"
                    State.activeBtStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Tier-3 Base Regen")
                end
            elseif btDeepRetreat or hpPct <= deepPct then
                btDeepRetreat = true
                btDutyState.sameChainOscActive = false
                btDutyState.sameChainStepKey = nil
                local deepStep = (floorIdx > 2) and findSafeRetreatStep(floorIdx - 2) or nil
                local deepDmg = (deepStep and deepStep.area) and (tonumber(deepStep.area.damage) or 0) or 0
                if deepStep and deepStep.area and (not deepStep.isDeath) and (deepDmg <= 0 or bt >= (deepDmg * 10)) then
                    applyLadderStep(deepStep, true)
                    btDutyState.currentStepLabel = formatBtStepLabel(deepStep)
                    State.activeBtStepLabel = btDutyState.currentStepLabel
                    State.setDoing(
                        string.format("BT Tier-2 Step-Down (%s + Chain #%s)", deepStep.area.label, tostring(deepStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btDutyState.currentStepLabel = "Safe Regen"
                    State.activeBtStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Tier-2 Base Pool")
                end
            elseif sameChainStep ~= nil then
                if not btDutyState.sameChainOscActive then
                    btDutyState.sameChainOscActive = true
                    btDutyState.sameChainOscCount = (tonumber(btDutyState.sameChainOscCount) or 0) + 1
                end
                btDutyState.sameChainStepKey = formatBtStepLabel(sameChainStep)
                applyLadderStep(sameChainStep, false)
                btDutyState.currentStepLabel = btDutyState.sameChainStepKey
                State.activeBtStepLabel = btDutyState.sameChainStepKey
                State.setDoing(
                    string.format("BT Same-Chain Regen (%s + Chain #%s)", sameChainStep.area.label, tostring(sameChainStep.chainIdx)),
                    "Train BT"
                )
            else
                btDutyState.sameChainOscActive = false
                btDutyState.sameChainStepKey = nil
                local retreatStep = (floorIdx > 1) and findSafeRetreatStep(floorIdx - 1) or nil
                local retreatDmg = (retreatStep and retreatStep.area) and (tonumber(retreatStep.area.damage) or 0) or 0
                if retreatStep and retreatStep.area and (not retreatStep.isDeath) and (retreatDmg <= 0 or bt >= (retreatDmg * 10)) then
                    applyLadderStep(retreatStep, false)
                    btDutyState.currentStepLabel = formatBtStepLabel(retreatStep)
                    State.activeBtStepLabel = btDutyState.currentStepLabel
                    State.setDoing(
                        string.format("BT Step-Down (%s + Chain #%s)", retreatStep.area.label, tostring(retreatStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btDutyState.currentStepLabel = "Safe Regen"
                    State.activeBtStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Base Regen")
                end
            end
        else
            btDutyState.sameChainOscActive = false
            btDutyState.sameChainStepKey = nil
            if not ensureChainUnequippedBeforeWarp(bestArea, bestChainIdx, false) then
                return nil
            end
            ensureInsideArea(bestArea, "BT")
            if bestChainIdx > 0 then
                TrainService.applyBodyChainNow(bestChainIdx)
            elseif (getLiveBTChainTier() > 0 or appliedChainIdx > 0) and Config.get("tr_auto_chain") == true then
                TrainService.applyBodyChainNow(0, true)
            end
            if bestChainIdx > 0 then
                TrainService.unequipDumbbellIfNeeded(false)
                State.setDoing(
                    string.format("Training BT (%s + Chain #%s)", bestArea.label, tostring(bestChainIdx)),
                    "Train BT"
                )
            elseif (Config.get("tr_dual_bt_fs") == true or Config.get("tr_pure_grind_boost") == true)
                and bestChainIdx == 0
                and getLiveBTChainTier() == 0
                and findTool("Fist Training2") ~= nil
            then
                local db = pickBestDumbbell()
                if db then
                    TrainService.applyDumbbellNow(db.id)
                end
                TrainService.equipToolNow("Fist Training2")
                TrainService.pulseDumbbellLift()
                State.setDoing("Dual-Train BT+FS (" .. bestArea.label .. ")", "Train BT+FS")
                if State.lastFarmAnchor then
                    State.lastFarmAnchor.toolName = "Fist Training2"
                end
                dualStat = "FS"
            elseif Config.get("tr_dual_bt_pp_fly") == true and findTool("Meditate") ~= nil then
                TrainService.unequipDumbbellIfNeeded(false)
                local skills = Registry.getUnlockedSkills()
                if skills.Fly == true then
                    local flying = ensureRealFly()
                    if flying or isGameFlying() then
                        TrainService.equipToolNow("Meditate")
                    end
                else
                    TrainService.equipToolNow("Meditate")
                end
                State.setDoing(
                    string.format("Dual-Train BT+PP%s (%s)", skills.Fly and " Fly x10" or "", bestArea.label),
                    "Train BT+PP"
                )
                if State.lastFarmAnchor then
                    State.lastFarmAnchor.toolName = "Meditate"
                end
                dualStat = "PP"
            else
                TrainService.unequipTrainingLocks()
                TrainService.unequipDumbbellIfNeeded(false)
                State.setDoing(string.format("Training BT (%s)", bestArea.label), "Train BT")
            end
        end
    else
        State.isBtDamaging = false
        exitRealFly(true)
        resetBtRetreatState()
        TrainService.unequipDumbbellIfNeeded(false)
        TrainService.equipToolNow("Push Up")
        State.setCurrentZone("Open Air (Push Up)")
        State.setDoing("Training BT (Push Up)", "Train BT")
        local hrp = State.getHRP()
        if hrp then
            State.setFarmAnchor(hrp.CFrame, "BT", "Push Up", "Open Air (Push Up)")
        end
    end
    return dualStat
end

local function trainPP()
    State.isBtDamaging = false
    currentDeathTrainActive = false
    TrainService.unequipChainIfNeeded()
    TrainService.unequipDumbbellIfNeeded(false)
    local pp = State.getStat("PP")
    local mq = State.getStat("MainQuestNo")
    local areas = Registry.getTrainingAreas("PP")
    local bestArea = nil

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("PP")
    else
        for _, area in ipairs(areas) do
            if area.verified == true and Registry.canUseTrainingArea(area, "PP") then
                local dmg = tonumber(area.damage) or 0
                if dmg <= 0 or State.getStat("BT") >= dmg * 2 then
                    if (not bestArea) or (area.give >= bestArea.give) then
                        bestArea = area
                    end
                end
            end
        end
    end

    if bestArea then
        exitRealFly(true)
        ensureInsideArea(bestArea, "PP")
        TrainService.equipToolNow("Meditate")
        State.setDoing("Training PP (" .. bestArea.label .. ")", "Train PP")
        if State.lastFarmAnchor then
            State.lastFarmAnchor.toolName = "Meditate"
        end
    else
        local skills = Registry.getUnlockedSkills()
        if skills.Fly then
            local hrp = State.getHRP()
            if hrp and hrp.Position.Y < 450 then
                Movement.tpTo(CFrame.new(hrp.Position.X, 500, hrp.Position.Z), { skyPlatform = true })
            end
            local flying = ensureRealFly()
            if flying or isGameFlying() then
                TrainService.equipToolNow("Meditate")
            end
        else
            TrainService.equipToolNow("Meditate")
        end
        State.setCurrentZone(skills.Fly and "Mid-Air Fly PP" or "Meditate")
        State.setDoing("Training PP (Meditate)", "Train PP")
        local hrp = State.getHRP()
        if hrp then
            State.setFarmAnchor(hrp.CFrame, "PP", "Meditate", State.currentZone)
        end
    end
end

local function trainMSorJF(statKey)
    exitRealFly(true)
    TrainService.unequipTrainingLocks()
    currentDeathTrainActive = false
    TrainService.unequipChainIfNeeded()
    TrainService.unequipDumbbellIfNeeded(false)
    verifyPendingLegWeight()
    local bestWeight = pickBestLegWeight()
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight, {
            needMS = statKey == "MS",
            needJF = statKey == "JF",
        })
    end
    local method = tostring(Config.get("tr_ms_jf_method") or "Remote")
    local usePadCfg = Config.get("tr_ms_jf_use_afk_pad")
    local wantAfkPad = (usePadCfg == true)
        or method == "AFK Gym Pad"
        or method == "Gym AFK"
        or (Config.get("surv_strict_stealth") == true and usePadCfg ~= false)
    if wantAfkPad then
        local pads = Registry.getAfkPads(statKey)
        local chosen = pads[1]
        if chosen then
            local hrp = State.getHRP()
            if hrp and (hrp.Position - chosen.Position).Magnitude > 6 then
                Movement.tpTo(CFrame.new(chosen.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false, allowNativeSkillTp = true })
            end
            State.setCurrentZone("Gym " .. statKey .. " Pad")
            State.setDoing("Training " .. statKey .. " (AFK Gym Pad)", "Train " .. statKey)
            State.setFarmAnchor(CFrame.new(chosen.Position + Vector3.new(0, 3.2, 0)), statKey, nil, "Gym " .. statKey .. " Pad")
            return
        end
    end

    local now = os.clock()
    if State.getStat("MainQuestNo") >= 2 and (now - lastMsJfAt) >= REMOTE_MS_JF_COOLDOWN then
        lastMsJfAt = now
        lastConcurrentMsJfAt = now
        if statKey == "MS" then
            State.fireRemote({ "Add_MS_Request" })
        else
            State.fireRemote({ "Add_JF_Request" })
        end
    end
    State.setCurrentZone("Remote " .. statKey .. " (W" .. tostring(bestWeight) .. ")")
    State.setDoing("Training " .. statKey .. " (Remote)", "Train " .. statKey)
    local hrp = State.getHRP()
    if hrp then
        State.setFarmAnchor(hrp.CFrame, statKey, nil, State.currentZone)
    end
end

function TrainService.stepSafeHpRegenTrain()
    State.isBtDamaging = false
    currentDeathTrainActive = false
    TrainService.unequipChainIfNeeded()

    if State.isDumbbellMobSync == true or TrainService.shouldCombatDumbbellFallback() then
        TrainService.stepDumbbellFallback(false)
        return true, "Dumbbell Safe Train"
    end

    local stat, reason = TrainService.resolveTargetStat()
    if (not stat) or reason == "quest_mob" then
        stat = tostring(Config.get("tr_fallback_stat") or "BT")
    end

    if stat == "PP" then
        State.setActiveTrainStats("PP", nil, "safe_regen", nil)
        trainPP()
        return true, "Safe Train PP"
    elseif stat == "FS" then
        State.setActiveTrainStats("FS", nil, "safe_regen", nil)
        trainFS()
        return true, "Safe Train FS"
    elseif stat == "BT" then
        local areas = Registry.getTrainingAreas("BT")
        local bt = State.getStat("BT")
        local safeBt = pickHighestSafeUnchainedBTArea(areas, bt)
        local safeDmg = safeBt and (tonumber(safeBt.damage) or 0) or 0
        if safeBt and safeBt.part and (safeDmg <= 0 or bt >= (safeDmg * 10)) then
            exitRealFly(true)
            ensureInsideArea(safeBt, "BT")
            local dual = nil
            if Config.get("tr_dual_bt_fs") == true and TrainService.hasUnlockedDumbbell() then
                TrainService.ensureCombatDumbbellNonBlocking()
                dual = "FS"
            else
                TrainService.unequipDumbbellIfNeeded(false)
            end
            State.setActiveTrainStats("BT", dual)
            State.setCurrentZone(safeBt.label)
            State.setDoing("Safe Regen BT (" .. safeBt.label .. ")", "Train BT")
            return true, "Safe Train BT"
        end
        local hasSafePp = false
        for _, area in ipairs(Registry.getTrainingAreas("PP")) do
            if area.verified == true and Registry.canUseTrainingArea(area, "PP") then
                local pDmg = tonumber(area.damage) or 0
                if pDmg <= 0 or bt >= (pDmg * 2) then
                    hasSafePp = true
                    break
                end
            end
        end
        if hasSafePp then
            State.setActiveTrainStats("PP", nil, "safe_regen", nil)
            trainPP()
            return true, "Safe Train PP"
        end
        State.setActiveTrainStats("FS", nil, "safe_regen", nil)
        trainFS()
        return true, "Safe Train FS"
    elseif stat == "MS" or stat == "JF" then
        if Movement.isInSafeZone() then
            if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" then
                Movement.tpToSkyPerch({ emergency = true })
            else
                Movement.tpToOutsideSafeZone()
            end
        end
        ensureDesiredLegWeight(stat)
        State.setActiveTrainStats(stat, nil)
        State.setDoing("Safe Regen MS/JF", "Train " .. stat)
        return true, "Safe Train MS/JF"
    end

    return false, "fallback_safezone"
end

-- --- Survival, Respawn Recovery, Proximity Dodge & Server Hop ---
local function appendHopHistory(entry)
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        local diagDir = "GenesisHub/diagnostics"
        local histFile = diagDir .. "/rejoin_history.json"
        if type(makefolder) == "function" then
            if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                makefolder("GenesisHub")
            end
            if type(isfolder) ~= "function" or not isfolder(diagDir) then
                makefolder(diagDir)
            end
        end
        local list = {}
        if type(isfile) == "function" and type(readfile) == "function" then
            local okEx, exists = pcall(isfile, histFile)
            if okEx and exists then
                local okRd, raw = pcall(readfile, histFile)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        list = decoded
                    end
                end
            end
        end
        local record = type(entry) == "table" and entry or {}
        record.timestamp = record.timestamp or os.time()
        record.placeId = record.placeId or game.PlaceId
        record.jobId = record.jobId or game.JobId
        record.players = record.players or #Players:GetPlayers()
        table.insert(list, record)
        while #list > 20 do
            table.remove(list, 1)
        end
        writefile(histFile, HttpService:JSONEncode(list))
    end)
end

local function fetchPublicServersPage(cursor, sortOrder)
    local orderStr = (sortOrder == "Desc") and "Desc" or "Asc"
    local url = string.format(
        "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100%s",
        game.PlaceId,
        orderStr,
        cursor and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
    )
    local req = (syn and syn.request) or (http and http.request) or http_request or request
    for attempt = 1, 2 do
        local rawBody = nil
        local statusCode = 200
        if type(req) == "function" then
            local okReq, resp = pcall(req, {
                Url = url,
                Method = "GET",
                Timeout = 6,
            })
            if okReq and type(resp) == "table" then
                statusCode = tonumber(resp.StatusCode or resp.status) or 200
                rawBody = resp.Body or resp.body
            else
                statusCode = 0
            end
        else
            local okGet, body = pcall(function()
                return game:HttpGet(url)
            end)
            if okGet and type(body) == "string" then
                rawBody = body
            else
                statusCode = 0
            end
        end
        if statusCode == 200 and type(rawBody) == "string" and #rawBody > 0 then
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(rawBody)
            end)
            if okDec and type(decoded) == "table" then
                return decoded
            end
        end
        if attempt == 1 and (statusCode == 429 or statusCode == 0 or statusCode >= 500) then
            task.wait(1.5)
        else
            break
        end
    end
    return nil
end

local function ensureHopInitFailedListener()
    if tsState.hopInitFailedConn then
        return
    end
    local okConn, conn = pcall(function()
        return TeleportService.TeleportInitFailed:Connect(function(_, result, errMsg)
            if (not tsState.activeHopCandidates or tsState.activeHopIndex <= 0) and not tsState.activeHopFallbackAttempted then
                return
            end
            if State.isDeltaKeyLocked() or (tsState.activeHopCreatedAt > 0 and (os.clock() - tsState.activeHopCreatedAt) > 15.0) then
                tsState.activeHopCandidates = nil
                tsState.activeHopIndex = 0
                tsState.activeHopCreatedAt = 0
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackUntil = 0
                tsState.activeHopFallbackJobId = ""
                hopShieldUntil = 0
                State.isHopShieldActive = false
                Watcher.recordAction("HOP", State.isDeltaKeyLocked() and "Aborted hop retry (Delta Key-Lock active)" or "Aborted stale hop retry (>15s TTL)")
                return
            end
            if tsState.activeHopFallbackAttempted then
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackUntil = 0
                tsState.activeHopFallbackJobId = ""
                tsState.activeHopCandidates = nil
                tsState.activeHopIndex = 0
                tsState.activeHopCreatedAt = 0
                hopShieldUntil = 0
                State.isHopShieldActive = false
                proxDodgeUntil = 0
                State.isProxDodgeActive = false
                proxWaitStartedAt = 0
                if not tsState.activeHopIsCrowd then
                    Watcher.recordAction("HOP", "Fallback hop failed, resuming farm")
                end
                return
            end
            local failedSrv = tsState.activeHopCandidates[tsState.activeHopIndex]
            if failedSrv and failedSrv.id then
                State.markServerVisited(failedSrv.id)
                Watcher.recordAction("HOP", "Teleport failed (" .. tostring(result) .. "), retrying next")
            end
            if tsState.activeHopIndex < math.min(#tsState.activeHopCandidates, 4) then
                tsState.activeHopIndex = tsState.activeHopIndex + 1
                local nextSrv = tsState.activeHopCandidates[tsState.activeHopIndex]
                if nextSrv and nextSrv.id then
                    State.markServerVisited(nextSrv.id)
                    hopShieldUntil = os.clock() + 6.0
                    State.isHopShieldActive = true
                    _G.GenesisIntentionalTeleportAt = os.clock()
                    pcall(function()
                        TeleportService:TeleportToPlaceInstance(game.PlaceId, nextSrv.id, LocalPlayer)
                    end)
                    return
                end
            end
            tsState.activeHopCandidates = nil
            tsState.activeHopIndex = 0
            tsState.activeHopCreatedAt = 0
            if not tsState.activeHopIsCrowd then
                tsState.activeHopFallbackAttempted = true
                tsState.activeHopFallbackJobId = tostring(game.JobId or "")
                tsState.activeHopFallbackUntil = os.clock() + 6.0
                hopShieldUntil = os.clock() + 6.0
                State.isHopShieldActive = true
                _G.GenesisIntentionalTeleportAt = os.clock()
                Watcher.recordAction("HOP", "Candidates exhausted, trying random fallback Teleport")
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                return
            end
            hopShieldUntil = 0
            State.isHopShieldActive = false
            if errMsg and #errMsg > 0 then
                Watcher.recordAction("HOP", "All hop candidates failed: " .. tostring(errMsg))
            end
        end)
    end)
    if okConn and conn then
        tsState.hopInitFailedConn = conn
    end
end

local function ensureBadServersLoaded()
    if badServerState.loaded then
        return badServerState.entries
    end
    badServerState.loaded = true
    badServerState.entries = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, badServerState.path)
            if okEx and exists then
                local okRd, raw = pcall(readfile, badServerState.path)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        badServerState.entries = decoded
                    end
                end
            end
        end)
    end
    return badServerState.entries
end

local function isBadServerReason(reason)
    local r = string.lower(tostring(reason or ""))
    return string.find(r, "witness", 1, true) ~= nil
        or string.find(r, "camp", 1, true) ~= nil
        or string.find(r, "threat", 1, true) ~= nil
        or string.find(r, "ui dodge", 1, true) ~= nil
        or string.find(r, "grief", 1, true) ~= nil
        or string.find(r, "nemesis", 1, true) ~= nil
end

local function recordBadServer(jobId, reason)
    if type(jobId) ~= "string" or #jobId == 0 then
        return
    end
    local entries = ensureBadServersLoaded()
    local nowSec = os.time()
    local kept = {}
    for _, item in ipairs(entries) do
        if type(item) == "table" and item.jobId ~= jobId and (tonumber(item.expiresAt) or 0) > nowSec then
            table.insert(kept, item)
        end
    end
    table.insert(kept, {
        jobId = jobId,
        reason = tostring(reason or "bad"),
        expiresAt = nowSec + 900,
    })
    while #kept > 20 do
        table.remove(kept, 1)
    end
    badServerState.entries = kept
    if type(writefile) == "function" then
        pcall(function()
            if type(makefolder) == "function" and (type(isfolder) ~= "function" or not isfolder("GenesisHub")) then
                makefolder("GenesisHub")
            end
            writefile(badServerState.path, HttpService:JSONEncode(kept))
        end)
    end
end

local function getBadServerExpiryMap()
    local entries = ensureBadServersLoaded()
    local nowSec = os.time()
    local map = {}
    for _, item in ipairs(entries) do
        if type(item) == "table" and type(item.jobId) == "string" then
            local exp = tonumber(item.expiresAt) or 0
            if exp > nowSec then
                map[item.jobId] = exp
            end
        end
    end
    return map
end

function badServerState.ensureYieldMemLoaded()
    local ym = badServerState.yieldMem
    if ym.loaded then
        return ym.entries
    end
    ym.loaded = true
    ym.entries = {}
    if type(isfile) == "function" and type(readfile) == "function" then
        pcall(function()
            local okEx, exists = pcall(isfile, ym.path)
            if okEx and exists then
                local okRd, raw = pcall(readfile, ym.path)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        local nowSec = os.time()
                        for k, item in pairs(decoded) do
                            if type(item) == "table" then
                                local sid = tostring(item.jobId or k or "")
                                local exp = tonumber(item.expiresAt) or 0
                                if #sid > 0 and exp > nowSec then
                                    item.jobId = sid
                                    ym.entries[sid] = item
                                end
                            end
                        end
                    end
                end
            end
        end)
    end
    return ym.entries
end

function badServerState.saveYieldMem()
    local ym = badServerState.yieldMem
    local nowSec = os.time()
    local list = {}
    for sid, item in pairs(ym.entries) do
        if type(item) == "table" and (tonumber(item.expiresAt) or 0) > nowSec then
            item.jobId = tostring(item.jobId or sid)
            table.insert(list, item)
        end
    end
    if #list > 40 then
        table.sort(list, function(a, b)
            return (tonumber(a.expiresAt) or 0) > (tonumber(b.expiresAt) or 0)
        end)
        while #list > 40 do
            table.remove(list)
        end
    end
    local kept = {}
    for _, item in ipairs(list) do
        kept[item.jobId] = item
    end
    ym.entries = kept
    if type(writefile) == "function" then
        if ym.saveInFlight then
            return
        end
        ym.saveInFlight = true
        local snapshot = kept
        local outPath = ym.path
        task.spawn(function()
            pcall(function()
                if type(makefolder) == "function" then
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                        pcall(makefolder, "GenesisHub")
                    end
                    if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                        pcall(makefolder, "GenesisHub/cache")
                    end
                end
                local okEnc, json = pcall(function()
                    return HttpService:JSONEncode(snapshot)
                end)
                if okEnc and type(json) == "string" then
                    local tmpPath = outPath .. ".tmp"
                    local okTmp = pcall(writefile, tmpPath, json)
                    pcall(writefile, outPath, json)
                    if okTmp and type(delfile) == "function" then
                        pcall(delfile, tmpPath)
                    end
                end
            end)
            ym.saveInFlight = false
        end)
    end
end

function badServerState.flushCurrentServerYield(opts)
    local ym = badServerState.yieldMem
    local nowClock = os.clock()
    local isDeparture = type(opts) == "table" and opts.isHopDeparture == true
    if ym.sessionStartAt <= 0 then
        ym.sessionStartAt = nowClock
        ym.sessionStartShards = tonumber(State.getStat("Shards")) or 0
        ym.sessionStartKills = tonumber(State.mobKills) or 0
        ym.sessionStartGrief = tonumber(State.griefDeaths) or 0
        ym.sessionStartDodges = (tonumber(State.proxDodgeCount) or 0) + (tonumber(State.uiDodgeCount) or 0)
        ym.combatActiveSec = 0
        ym.trainActiveSec = 0
        ym.lastModeTickAt = nowClock
        if not isDeparture then
            return false
        end
    end
    local dtMode = math.clamp(nowClock - (ym.lastModeTickAt > 0 and ym.lastModeTickAt or nowClock), 0, 15)
    ym.lastModeTickAt = nowClock
    if dtMode > 0 then
        if State.isCombatEngaged == true or State.activeMode == "Combat" or State.isDumbbellMobSync == true then
            ym.combatActiveSec = (tonumber(ym.combatActiveSec) or 0) + dtMode
        elseif State.activeTrainStat ~= nil or string.sub(tostring(State.activeMode or ""), 1, 5) == "Train" then
            ym.trainActiveSec = (tonumber(ym.trainActiveSec) or 0) + dtMode
        end
    end
    local durationSec = math.max(0, nowClock - ym.sessionStartAt)
    if not isDeparture then
        if durationSec < 120 then
            return false
        end
        if ym.lastFlushAt > 0 and (nowClock - ym.lastFlushAt) < 120 then
            return false
        end
    end
    local jobId = tostring(game.JobId or "")
    if #jobId == 0 then
        return false
    end
    badServerState.ensureYieldMemLoaded()
    local curShards = tonumber(State.getStat("Shards")) or 0
    local curKills = tonumber(State.mobKills) or 0
    local curGrief = tonumber(State.griefDeaths) or 0
    local curDodges = (tonumber(State.proxDodgeCount) or 0) + (tonumber(State.uiDodgeCount) or 0)
    local dShards = math.max(0, curShards - (tonumber(ym.sessionStartShards) or 0))
    local dKills = math.max(0, curKills - (tonumber(ym.sessionStartKills) or 0))
    local dGrief = math.max(0, curGrief - (tonumber(ym.sessionStartGrief) or 0))
    local dDodges = math.max(0, curDodges - (tonumber(ym.sessionStartDodges) or 0))
    local hours = math.max(1 / 3600, durationSec / 3600)
    local shardsPerHr = math.floor((dShards / hours) * 10) / 10
    local killsPerHr = math.floor((dKills / hours) * 10) / 10
    local prev = ym.entries[jobId]
    local prevHops = (type(prev) == "table" and tonumber(prev.hopCount)) or 0
    local prevGrief = (type(prev) == "table" and tonumber(prev.griefCount)) or 0
    local prevDodges = (type(prev) == "table" and tonumber(prev.dodgeCount)) or 0
    local combatSec = math.floor(tonumber(ym.combatActiveSec) or 0)
    local trainSec = math.floor(tonumber(ym.trainActiveSec) or 0)
    local srvMode = (combatSec >= trainSec and combatSec >= 60) and "combat" or "train"
    if (shardsPerHr > 0 or killsPerHr > 0) and combatSec == 0 and trainSec == 0 then
        srvMode = "combat"
    end
    local nowSec = os.time()
    ym.entries[jobId] = {
        jobId = jobId,
        mode = srvMode,
        combatActiveSec = combatSec,
        trainActiveSec = trainSec,
        dodgeCount = math.max(prevDodges, dDodges),
        shardsPerHr = shardsPerHr,
        killsPerHr = killsPerHr,
        durationSec = math.floor(durationSec),
        griefCount = math.max(prevGrief, dGrief),
        hopCount = isDeparture and (prevHops + 1) or prevHops,
        expiresAt = nowSec + 86400,
    }
    ym.lastFlushAt = nowClock
    badServerState.saveYieldMem()
    return true
end

function TrainService.computeServerCandidateScore(srv, yieldMemMap, nowSec)
    local playing = tonumber(srv and srv.playing) or 0
    local rawPing = tonumber(srv and srv.ping) or 600
    local score = (playing * 100) + (math.min(rawPing, 600) * 0.5) + (rawPing > 250 and 400 or 0)
    local nowTs = tonumber(nowSec) or os.time()
    if Config.get("surv_hop_yield_memory") ~= false
        and type(yieldMemMap) == "table"
        and type(srv) == "table"
        and srv.id ~= nil
    then
        local m = yieldMemMap[srv.id]
        if type(m) == "table" and (tonumber(m.expiresAt) or 0) > nowTs then
            local griefCount = tonumber(m.griefCount) or 0
            local hopCount = tonumber(m.hopCount) or 0
            local dodgeCount = tonumber(m.dodgeCount) or 0
            local durSec = tonumber(m.durationSec) or 0
            local shardsHr = tonumber(m.shardsPerHr) or 0
            local killsHr = tonumber(m.killsPerHr) or 0
            local mMode = tostring(m.mode or "")
            if mMode ~= "train" and mMode ~= "combat" then
                mMode = (shardsHr > 0 or killsHr > 0) and "combat" or "legacy"
            end
            if griefCount > 0 then
                score = score + 500
            elseif mMode == "train" then
                if hopCount >= 2 or dodgeCount >= 2 then
                    score = score + 350
                elseif durSec >= 300 and dodgeCount == 0 then
                    score = score - math.min(180, math.floor(durSec / 60) * 8)
                end
            elseif hopCount >= 2 or (durSec >= 300 and shardsHr <= 0 and killsHr <= 0) then
                score = score + 350
            elseif durSec >= 300 and (shardsHr > 0 or killsHr >= 1000) then
                score = score - math.min(220, math.floor(durSec / 60) * 10)
            end
        end
    end
    return score
end

function TrainService.computeHighPopServerScore(srv)
    local playing = tonumber(srv and srv.playing) or 0
    local maxP = math.max(1, tonumber(srv and srv.maxPlayers) or 20)
    local ping = tonumber(srv and srv.ping) or 600
    local openSlots = maxP - playing
    if playing <= 0 or openSlots <= 0 then
        return -10000
    end
    local fillRatio = playing / maxP
    local fillScore
    if fillRatio >= 0.70 and fillRatio <= 0.88 and openSlots >= 2 then
        fillScore = 1000 + (playing * 10)
    elseif fillRatio > 0.88 then
        local cramPenalty = (openSlots == 1) and 420 or 180
        fillScore = 900 - cramPenalty + (playing * 2)
    else
        fillScore = 400 + (fillRatio * 700)
    end
    local pingPenalty
    if ping > 300 then
        pingPenalty = 450 + math.min(300, (ping - 300) * 0.5)
    elseif ping > 220 then
        pingPenalty = 160 + ((ping - 220) * 1.5)
    else
        pingPenalty = math.max(0, ping) * 0.25
    end
    return fillScore - pingPenalty
end

function TrainService.getServerYieldMemorySummary()
    local entries = badServerState.ensureYieldMemLoaded()
    local nowSec = os.time()
    local trackedCount = 0
    local goodCount = 0
    local penalizedCount = 0
    for _, m in pairs(entries) do
        if type(m) == "table" and (tonumber(m.expiresAt) or 0) > nowSec then
            trackedCount = trackedCount + 1
            local griefCount = tonumber(m.griefCount) or 0
            local hopCount = tonumber(m.hopCount) or 0
            local dodgeCount = tonumber(m.dodgeCount) or 0
            local durSec = tonumber(m.durationSec) or 0
            local shardsHr = tonumber(m.shardsPerHr) or 0
            local killsHr = tonumber(m.killsPerHr) or 0
            local mMode = tostring(m.mode or "")
            if mMode ~= "train" and mMode ~= "combat" then
                mMode = (shardsHr > 0 or killsHr > 0) and "combat" or "legacy"
            end
            if griefCount > 0 then
                penalizedCount = penalizedCount + 1
            elseif mMode == "train" then
                if hopCount >= 2 or dodgeCount >= 2 then
                    penalizedCount = penalizedCount + 1
                elseif durSec >= 300 and dodgeCount == 0 then
                    goodCount = goodCount + 1
                end
            elseif hopCount >= 2 or (durSec >= 300 and shardsHr <= 0 and killsHr <= 0) then
                penalizedCount = penalizedCount + 1
            elseif durSec >= 300 and (shardsHr > 0 or killsHr >= 1000) then
                goodCount = goodCount + 1
            end
        end
    end
    local ym = badServerState.yieldMem
    local curDur = (ym.sessionStartAt > 0) and math.floor(math.max(0, os.clock() - ym.sessionStartAt)) or 0
    return {
        trackedCount = trackedCount,
        goodCount = goodCount,
        penalizedCount = penalizedCount,
        currentDurationSec = curDur,
    }
end

local function readSavedPrivateServer()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return nil
    end
    local ok, res = pcall(function()
        local okEx, exists = pcall(isfile, privateServerState.path)
        if not okEx or not exists then
            return nil
        end
        local raw = readfile(privateServerState.path)
        if type(raw) ~= "string" or #raw == 0 then
            return nil
        end
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) == "table" and type(decoded.JoinCode) == "string" and #decoded.JoinCode > 0 then
            return decoded
        end
        return nil
    end)
    return ok and res or nil
end

local function savePrivateServerCode(code)
    if type(code) ~= "string" or #code == 0 or code == privateServerState.lastSavedCode then
        return
    end
    privateServerState.lastSavedCode = code
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        if type(makefolder) == "function" and (type(isfolder) ~= "function" or not isfolder("GenesisHub")) then
            makefolder("GenesisHub")
        end
        writefile(privateServerState.path, HttpService:JSONEncode({
            JoinCode = code,
            savedAt = os.time(),
        }))
    end)
end

function TrainService.getPrivateServerInfo(forceRefresh)
    local now = os.clock()
    if (not forceRefresh) and privateServerState.cachedInfo and (now - privateServerState.cachedAt) < 5.0 then
        return privateServerState.cachedInfo
    end
    local info = {
        hasData = false,
        isReserved = false,
        serverType = "Public",
        joinCode = "",
        hostId = 0,
        isLocked = false,
        isOwner = (LocalPlayer and LocalPlayer:GetAttribute("ServerOwner") == true) or false,
    }
    local prevId = nil
    local getId = getthreadidentity or getidentity or (syn and syn.get_thread_identity)
    local setId = setthreadidentity or setidentity or (syn and syn.set_thread_identity)
    if type(getId) == "function" then
        local okId, idVal = pcall(getId)
        if okId and type(idVal) == "number" then
            prevId = idVal
        end
    end
    pcall(function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        local modInst = mods and mods:FindFirstChild("PrivateServer_Module") or nil
        if modInst and modInst:IsA("ModuleScript") then
                local okReq, psMod = pcall(require, modInst)
                if okReq and type(psMod) == "table" and type(psMod.VipServer_Data) == "table" then
                    local vip = psMod.VipServer_Data
                    info.hasData = true
                    info.serverType = tostring(vip.ServerType or "Public")
                    info.isReserved = info.serverType == "Reserved"
                    info.joinCode = type(vip.JoinCode) == "string" and vip.JoinCode or (vip.JoinCode ~= nil and tostring(vip.JoinCode) or "")
                    info.hostId = tonumber(vip.HostId) or 0
                    info.isLocked = vip.IsLocked == true
                end
        end
    end)
    if prevId ~= nil and type(setId) == "function" then
        pcall(setId, math.max(8, prevId))
    end
    if info.isReserved and #info.joinCode > 0 then
        savePrivateServerCode(info.joinCode)
    end
    privateServerState.cachedInfo = info
    privateServerState.cachedAt = now
    return info
end

function TrainService.activatePrivateFortress()
    local info = TrainService.getPrivateServerInfo(true)
    if not info.isReserved or not info.isOwner then
        return false, "not_reserved_owner"
    end
    local actions = 0
    if not info.isLocked then
        if State.fireRemote({ "PrivateServerRequest", "ToggleLock", nil }) then
            actions = actions + 1
        end
    end
    if State.fireRemote({ "TogglePVP_Request", false }) then
        actions = actions + 1
    end
    privateServerState.lastFortressAt = os.clock()
    Watcher.recordAction("PRIVATE", string.format("Private Fortress activated (code=%s, locked=%s)", info.joinCode, tostring(info.isLocked or actions > 0)))
    return true, info
end

local function stepPrivateServerFortress()
    local info = TrainService.getPrivateServerInfo()
    if info.isReserved then
        if Config.get("surv_private_auto_fortress") == true and info.isOwner then
            local now = os.clock()
            if (not info.isLocked or privateServerState.lastFortressAt == 0) and (now - privateServerState.lastFortressAt) >= 30 then
                TrainService.activatePrivateFortress()
            end
        end
        return info
    end
    if not privateServerState.rejoinAttempted
        and not State.isDeltaKeyLocked()
        and _G.GenesisFromTeleport == true
        and Config.get("surv_private_auto_rejoin") == true
        and State.isSaveLoaded()
        and (os.clock() - (tonumber(State.startedAt) or 0)) >= 6.0
        and (info.hasData == true or game.PrivateServerId == "")
    then
        privateServerState.rejoinAttempted = true
        local saved = readSavedPrivateServer()
        if saved then
            local ageSec = os.time() - (tonumber(saved.savedAt) or 0)
            if ageSec >= 0 and ageSec < 7200 and string.match(saved.JoinCode, "^%d%d%d%d%d%d$") then
                _G.GenesisIntentionalTeleportAt = os.clock()
                State.fireRemote({ "PrivateServerRequest", "Join", saved.JoinCode })
                Watcher.recordAction("PRIVATE", "Auto-rejoining Reserved Private Server " .. saved.JoinCode)
                return info, true
            end
        end
    end
    return info, false
end

function TrainService.requestImmediateRecloak()
    lastInvisAt = 0
end

function TrainService.setProxDodgeHold(durationSec, reason)
    local dur = math.clamp(tonumber(durationSec) or 10.0, 2.0, 60.0)
    local now = os.clock()
    proxDodgeUntil = math.max(proxDodgeUntil, now + dur)
    State.isProxDodgeActive = true
    if proxWaitStartedAt <= 0 then
        proxWaitStartedAt = now
    end
    if reason then
        Watcher.recordAction("PROX", tostring(reason))
    end
end

function TrainService.triggerServerHop(reason, opts)
    opts = type(opts) == "table" and opts or {}
    local label = tostring(reason or "Server Hop")
    local lowerLabel = string.lower(label)
    local isAdminHop = string.find(lowerLabel, "admin", 1, true) ~= nil
    local isManualHop = (opts.forceBypassKeyLock == true) or (string.find(lowerLabel, "manual", 1, true) ~= nil)
    if (not isAdminHop) and Config.get("surv_private_suppress_hops") == true then
        local psInfo = TrainService.getPrivateServerInfo()
        if psInfo.isReserved then
            Watcher.recordAction("HOP", "Suppressed in Reserved Private Server: " .. label)
            return false
        end
    end
    if (not isAdminHop) and (not isManualHop) and State.isDeltaKeyLocked() then
        local nowKl = os.clock()
        if (nowKl - (tsState.lastKeyLockLogAt or 0)) >= 30.0 then
            tsState.lastKeyLockLogAt = nowKl
            local dk = State.getDeltaKeyStatus(false)
            Watcher.recordAction("KEYLOCK", "Blocked hop (" .. label .. ") - Delta Key-Lock active (" .. tostring(dk.shortText) .. ")")
        end
        return false
    end
    local now = os.clock()
    local isUnknownUiHop = string.find(lowerLabel, "ui dodge hop (unknown)", 1, true) ~= nil
    if isUnknownUiHop then
        if now < (tsState.unknownHopCircuitUntil or 0) then
            if not State.isDead and not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            TrainService.setProxDodgeHold(10.0, "HOP_CIRCUIT_BREAKER: Sky Perch hold")
            return false
        end
        if not isHopping then
            tsState.unknownHopTimestamps = tsState.unknownHopTimestamps or {}
            local pruned = {}
            for _, ts in ipairs(tsState.unknownHopTimestamps) do
                if (now - ts) <= 300 then
                    table.insert(pruned, ts)
                end
            end
            table.insert(pruned, now)
            tsState.unknownHopTimestamps = pruned
            if #pruned >= 5 then
                tsState.unknownHopCircuitUntil = now + 180.0
                tsState.unknownHopTimestamps = {}
                Watcher.recordAction("HOP_CIRCUIT_BREAKER", "Blocked UI Dodge (Unknown) hop loop (>=5 in 5m); holding Sky Perch 180s")
                if not State.isDead and not Movement.isAtSkyPerch(80) then
                    Movement.tpToSkyPerch({ emergency = true })
                end
                TrainService.setProxDodgeHold(10.0)
                return false
            end
        end
    end
    if isHopping or (tsState.lastHopAt > 0 and (now - tsState.lastHopAt) < 15) then
        return false
    end
    if opts.isCrowdHop and now < tsState.hopScanCooldownUntil then
        return false
    end
    if isBadServerReason(label) then
        recordBadServer(game.JobId, label)
    end
    tsState.activeHopIsCrowd = opts.isCrowdHop == true
    if opts.isCrowdHop == true then
        tsState.lastCrowdScanAt = now
    end
    isHopping = true
    Watcher.recordAction("HOP", label .. " triggered")
    notify("Server Hop", label .. ": scanning servers...", 4, "shield-alert")
    if opts.isCrowdHop ~= true and not State.isDead and not Movement.isAtSkyPerch(80) then
        Movement.tpToSkyPerch({ emergency = true })
    end

    task.spawn(function()
        local initiatedTeleport = false
        pcall(function()
            local preferHighPop = (opts.preferHighPop == true)
            local preferLowPop = (not preferHighPop) and (Config.get("surv_low_pop_hop") == true)
            local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
            local fallbackMode = opts.fallbackMode or Config.get("surv_crowd_hop_fallback") or "Smart (Lower Only)"
            local currentPlayerCount = #Players:GetPlayers()

            local badMap = getBadServerExpiryMap()
            local excludedBad = {}
            local candidates = {}
            local cursor = nil
            for _ = 1, 4 do
                local decoded = fetchPublicServersPage(cursor, preferHighPop and "Desc" or "Asc")
                if not decoded or type(decoded.data) ~= "table" then
                    break
                end
                local foundUnderCap = false
                for _, srv in ipairs(decoded.data) do
                    local sid = srv.id
                    local playing = tonumber(srv.playing) or 0
                    local maxP = tonumber(srv.maxPlayers) or 20
                    if type(sid) == "string" and #sid > 0 and sid ~= game.JobId and not State.isServerVisited(sid) and playing > 0 and playing < maxP then
                        local item = {
                            id = sid,
                            playing = playing,
                            maxPlayers = maxP,
                            ping = tonumber(srv.ping) or 9999,
                            badExpiresAt = badMap[sid] or 0,
                        }
                        if item.badExpiresAt > 0 then
                            table.insert(excludedBad, item)
                        else
                            table.insert(candidates, item)
                            if playing <= maxPlayersCap then
                                foundUnderCap = true
                            end
                        end
                    end
                end
                cursor = decoded.nextPageCursor
                if not cursor or #tostring(cursor) == 0 or (preferLowPop and foundUnderCap) or (preferHighPop and #candidates >= 12) then
                    break
                end
            end

            if #candidates == 0 and #excludedBad > 0 then
                table.sort(excludedBad, function(a, b)
                    return a.badExpiresAt < b.badExpiresAt
                end)
                candidates = excludedBad
            end

            if preferHighPop then
                table.sort(candidates, function(a, b)
                    local sa = TrainService.computeHighPopServerScore(a)
                    local sb = TrainService.computeHighPopServerScore(b)
                    if sa ~= sb then
                        return sa > sb
                    end
                    return (tonumber(a.ping) or 9999) < (tonumber(b.ping) or 9999)
                end)
            else
                local yieldMemMap = badServerState.ensureYieldMemLoaded()
                local nowHopSec = os.time()
                table.sort(candidates, function(a, b)
                    local sa = TrainService.computeServerCandidateScore(a, yieldMemMap, nowHopSec)
                    local sb = TrainService.computeServerCandidateScore(b, yieldMemMap, nowHopSec)
                    if sa ~= sb then
                        return sa < sb
                    end
                    return a.playing < b.playing
                end)
            end

            local selectedList = {}
            if preferHighPop then
                for _, srv in ipairs(candidates) do
                    if srv.playing >= 4 then
                        table.insert(selectedList, srv)
                    end
                end
                if #selectedList == 0 then
                    selectedList = candidates
                end
            elseif preferLowPop then
                for _, srv in ipairs(candidates) do
                    if srv.playing <= maxPlayersCap then
                        table.insert(selectedList, srv)
                    end
                end
                if #selectedList == 0 then
                    if fallbackMode == "Strict (<= Cap Only)" then
                        tsState.hopScanCooldownUntil = os.clock() + 60
                        Watcher.recordAction("HOP", "Stay: no server <= " .. maxPlayersCap .. " plrs (Strict)")
                        notify("Server Hop", "No server <= " .. maxPlayersCap .. " plrs; staying (60s cooldown)", 3, "shield")
                        return
                    elseif fallbackMode == "Smart (Lower Only)" then
                        for _, srv in ipairs(candidates) do
                            if srv.playing < currentPlayerCount then
                                table.insert(selectedList, srv)
                            end
                        end
                        if #selectedList == 0 then
                            tsState.hopScanCooldownUntil = os.clock() + 60
                            Watcher.recordAction("HOP", "Stay: server (" .. currentPlayerCount .. " plrs) already lowest")
                            notify("Server Hop", "Current server (" .. currentPlayerCount .. " plrs) is already lowest", 3, "shield")
                            return
                        end
                    else
                        selectedList = candidates
                    end
                end
            else
                selectedList = candidates
            end

            if #selectedList > 0 then
                local best = selectedList[1]
                State.markServerVisited(best.id)
                appendHopHistory({
                    source = "SPTS_HOP",
                    reason = label,
                    targetJobId = best.id,
                    targetPlaying = best.playing,
                    currentPlaying = currentPlayerCount,
                })
                tsState.activeHopCandidates = selectedList
                tsState.activeHopIndex = 1
                tsState.activeHopCreatedAt = os.clock()
                tsState.activeHopIsCrowd = opts.isCrowdHop == true
                tsState.activeHopFallbackAttempted = false
                tsState.activeHopFallbackJobId = ""
                tsState.activeHopFallbackUntil = 0
                ensureHopInitFailedListener()
                initiatedTeleport = true
                tsState.lastHopAt = os.clock()
                hopShieldUntil = os.clock() + 6.0
                State.isHopShieldActive = true
                _G.GenesisIntentionalTeleportAt = os.clock()
                badServerState.flushCurrentServerYield({ isHopDeparture = true })
                State.recordHop()
                pcall(function()
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, best.id, LocalPlayer)
                end)
                return
            end

            if not opts.isCrowdHop then
                appendHopHistory({
                    source = "SPTS_HOP",
                    reason = label .. " (Empty API Fallback)",
                    targetJobId = "random",
                    targetPlaying = 0,
                    currentPlaying = currentPlayerCount,
                })
                _G.GenesisIntentionalTeleportAt = os.clock()
                initiatedTeleport = true
                tsState.lastHopAt = os.clock()
                tsState.activeHopIsCrowd = false
                tsState.activeHopFallbackAttempted = true
                tsState.activeHopFallbackJobId = tostring(game.JobId or "")
                tsState.activeHopFallbackUntil = os.clock() + 6.0
                ensureHopInitFailedListener()
                hopShieldUntil = os.clock() + 6.0
                tsState.activeHopCreatedAt = os.clock()
                State.isHopShieldActive = true
                State.recordHop()
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                return
            end

            tsState.hopScanCooldownUntil = os.clock() + 60
            Watcher.recordAction("HOP", "Stay: no valid servers from API")
        end)
        isHopping = false
        if not initiatedTeleport then
            hopShieldUntil = 0
        end
    end)
    return true
end

function TrainService.setFarmZoneSidestepHandler(fn)
    farmZoneSidestepHandler = type(fn) == "function" and fn or nil
end

function TrainService.panicSafeZone()
    Config.set("pause_all", true)
    State.setPaused(true)
    Movement.tpToSafeZone({ emergency = true })
    State.setDoing("Panic SafeZone (Paused)", "Panic")
    Watcher.recordAction("PANIC", "Emergency Panic SafeZone triggered")
    notify("Panic SafeZone", "Automation paused & warped to SafeZone", 3, "shield")
end

function TrainService.classifyPlayerThreat(plr)
    if (not plr) or plr == LocalPlayer or State.isFriendCached(plr, false) or KillLogService.isAllySquadMember(plr) then
        return "ALLY"
    end
    local isVillain = (State.getPlayerReputation(plr) < 0)
    local isBlackListed = KillLogService.isBlackListed(plr)
    local isEnemySquad = KillLogService.isEnemySquadMember(plr)
    local isRevenge = KillLogService.isRevengeTarget(plr)
    local isHostile = isVillain or isBlackListed or isEnemySquad or isRevenge
    local myPP = tonumber(State.getStat("PP")) or 0
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local theirMaxHp = State.getPlayerRealMaxHp(plr.Character or plr)
    local rawInvis = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(rawInvis) == "number" and rawInvis > 0) and rawInvis or 0
    local pRatio = State.getPlayerPowerRatio(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local lbPlace = (type(lbTag) == "table" and tonumber(lbTag.place)) or 9999

    if (myPP > 0 and enemyInvisPP >= (myPP * 10))
        or (pRatio ~= nil and pRatio >= 0.80)
        or (myMaxHp > 0 and theirMaxHp >= (myMaxHp * 0.80))
        or isBlackListed
        or isEnemySquad
        or isRevenge
        or (lbPlace <= 100 and (theirMaxHp <= 0 or myMaxHp <= 0 or theirMaxHp >= (myMaxHp * 0.25)))
    then
        return "APEX"
    end
    if (not isHostile)
        and theirMaxHp > 0
        and myMaxHp > 0
        and theirMaxHp < (myMaxHp * 0.10)
        and (pRatio == nil or pRatio < 0.10)
        and (enemyInvisPP <= 0 or myPP > (enemyInvisPP * 100))
        and lbPlace > 250
    then
        return "HARMLESS"
    end
    return "PEER"
end

function TrainService.getAliveInsuranceStatus()
    local enabled = (Config.get("surv_alive_insurance") ~= false)
    local prog = (type(State.getNextRankProgress) == "function") and State.getNextRankProgress() or nil
    local alivePct = (type(prog) == "table" and tonumber(prog.alivePct)) or 0
    local waitingRank = (type(prog) == "table" and prog.waitingAliveOnly == true) and tostring(prog.nickname or "") or nil
    local isDefcon1 = enabled and type(prog) == "table" and prog.waitingAliveOnly == true and alivePct >= 50
    return {
        enabled = enabled,
        defcon = isDefcon1 and 1 or 2,
        label = isDefcon1 and "PROTECT" or "NORMAL",
        alivePct = math.floor(alivePct * 10 + 0.5) / 10,
        waitingRank = waitingRank,
    }
end

function TrainService.evaluateNemesisRisk(plr)
    if not plr then
        return true, "UNKNOWN_HP"
    end
    local myPP = tonumber(State.getStat("PP")) or 0
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local theirMaxHp = tonumber(State.getPlayerRealMaxHp(plr.Character or plr)) or 0
    local rawInvis = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(rawInvis) == "number" and rawInvis > 0) and rawInvis or 0
    local pRatio = State.getPlayerPowerRatio(plr)
    local ins = TrainService.getAliveInsuranceStatus()
    local isDefcon1 = (type(ins) == "table" and ins.defcon == 1)

    if myPP > 0 and enemyInvisPP >= (myPP * 5) then
        return true, "SOUL_THREAT"
    end
    if pRatio ~= nil and pRatio >= 0.50 then
        return true, "APEX"
    end
    if theirMaxHp <= 0 or myMaxHp <= 0 then
        return true, "UNKNOWN_HP"
    end
    if theirMaxHp >= (myMaxHp * 0.50) then
        return true, "APEX"
    end
    local canOneShot = (myFS >= (theirMaxHp * 3)) or (enemyInvisPP > 0 and myPP >= (enemyInvisPP * 111))
    if isDefcon1 and (not canOneShot) then
        return true, "DEFCON1_UNSAFE"
    end
    if not canOneShot then
        return true, "APEX"
    end
    return false, "KILLABLE"
end

function TrainService.getNemesisGuardStatus()
    local snap = type(tsState.lastNemesisSnapshot) == "table" and tsState.lastNemesisSnapshot or nil
    return {
        guardEnabled = Config.get("surv_nemesis_guard") ~= false,
        autoBountyEnabled = Config.get("surv_nemesis_auto_bounty") == true,
        onlineCount = snap and (tonumber(snap.onlineCount) or 0) or 0,
        names = snap and snap.names or {},
        lastAction = snap and tostring(snap.lastAction or "NONE") or "NONE",
    }
end

tsState.stepNemesisGuard = function()
    if Config.get("surv_nemesis_guard") == false then
        tsState.lastNemesisSnapshot = { onlineCount = 0, names = {}, lastAction = "DISABLED" }
        return false
    end
    if Config.get("rep_enabled") == true or State.isCounterAttacking == true or Movement.isInSafeZone() then
        return false
    end
    if type(KillLogService.getOnlineNemeses) ~= "function" then
        return false
    end
    local okList, list = pcall(KillLogService.getOnlineNemeses)
    if (not okList) or type(list) ~= "table" or #list == 0 then
        tsState.lastNemesisSnapshot = { onlineCount = 0, names = {}, lastAction = "CLEAR" }
        return false
    end
    local names = {}
    local dangerous = false
    local badRow = nil
    local riskTag = nil
    for i, row in ipairs(list) do
        if i <= 5 then
            table.insert(names, tostring(row.name or (row.player and row.player.Name) or "?"))
        end
        if (not dangerous) and row.player then
            local isBad, tag = TrainService.evaluateNemesisRisk(row.player)
            if isBad then
                dangerous = true
                badRow = row
                riskTag = tag
            end
        end
    end
    tsState.lastNemesisSnapshot = {
        onlineCount = #list,
        names = names,
        lastAction = dangerous and ("EVADE_" .. tostring(riskTag)) or "KILLABLE_WATCH",
    }
    if not dangerous or not badRow then
        return false
    end
    local now = os.clock()
    if (now - (tsState.lastNemesisHopAt or 0)) < 5.0 then
        return false
    end
    tsState.lastNemesisHopAt = now
    if State.isDeltaKeyLocked() then
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        TrainService.setProxDodgeHold(10.0, string.format("Nemesis %s (%s) [Key-Lock Sky Hold]", tostring(badRow.name), tostring(riskTag)))
        Watcher.recordAction("NEMESIS", string.format("APEX Nemesis %s (%s) detected -> Key-Lock Sky Hold", tostring(badRow.name), tostring(riskTag)))
        State.setDoing("Nemesis Sky Hold (" .. tostring(badRow.name) .. ")", "Evade")
        return true
    else
        Watcher.recordAction("NEMESIS", string.format("APEX Nemesis %s (%s, %dm lost) -> 0ms Server Hop", tostring(badRow.name), tostring(riskTag), math.floor(tonumber(badRow.aliveLostMin) or 0)))
        local hopped = TrainService.triggerServerHop("Nemesis APEX (" .. tostring(badRow.name) .. ")", { isCrowdHop = false, fallbackMode = "Any Low-Pop" })
        if hopped ~= true then
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            TrainService.setProxDodgeHold(6.0)
        end
        State.setDoing("Nemesis Hop (" .. tostring(badRow.name) .. ")", "Evade")
        return true
    end
end

local function checkProximityThreat()
    if Movement.isInSafeZone() then
        return false
    end
    if State.isCounterAttacking == true or State.activeMode == "Rep" or Config.get("rep_enabled") == true then
        return false
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return false
    end
    local isFarming = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
    local prof = isFarming and {
        tag = "Farm",
        enabled = Config.get("surv_prox_farm_enabled") == true,
        radius = tonumber(Config.get("surv_prox_farm_radius")) or 120,
        action = tostring(Config.get("surv_prox_farm_action") or "Server Hop"),
        allowFriends = Config.get("surv_prox_farm_allow_friends") == true,
        allowSquad = Config.get("surv_prox_farm_allow_squad") == true,
        smartOnly = Config.get("surv_prox_farm_smart_only") == true,
    } or {
        tag = "Train",
        enabled = Config.get("surv_prox_train_enabled") == true,
        radius = tonumber(Config.get("surv_prox_train_radius")) or 80,
        action = tostring(Config.get("surv_prox_train_action") or "SafeZone"),
        allowFriends = Config.get("surv_prox_train_allow_friends") == true,
        allowSquad = Config.get("surv_prox_train_allow_squad") == true,
        smartOnly = Config.get("surv_prox_train_smart_only") == true,
    }
    if not prof.enabled then
        return false
    end
    if prof.action == "High Sky" or prof.action == "SafeZone" then
        prof.action = "Sky Perch (In-Bounds)"
    end
    local tieredEnabled = (Config.get("surv_threat_tiered_prox") ~= false)
    local ins = TrainService.getAliveInsuranceStatus()
    local myMaxHpNow = State.getEffectiveMaxHp()
    local myMaxHp = prof.smartOnly and myMaxHpNow or 0
    local stealthActive = isFarming and Config.get("cb_stealth_mode") == true
    local witnessRadius = tonumber(Config.get("cb_stealth_witness_radius")) or 450
    local villainRadius = stealthActive
        and math.max(prof.radius, math.min(witnessRadius, 450))
        or prof.radius
    local stealthWarnRadius = stealthActive
        and math.max(prof.radius, math.min(witnessRadius, 320))
        or prof.radius
    for _, plr in ipairs(Players:GetPlayers()) do
        local skipPlr = (plr == LocalPlayer)
            or (prof.allowFriends and State.isFriendCached(plr, false))
            or (prof.allowSquad and KillLogService.isAllySquadMember(plr))
        if not skipPlr then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp then
                local tierTag = ""
                local tier = nil
                local skipTier = false
                if tieredEnabled then
                    tier = TrainService.classifyPlayerThreat(plr)
                    if tier == "ALLY" then
                        skipTier = true
                    elseif tier == "HARMLESS" then
                        local theirHpCheck = State.getPlayerRealMaxHp(char)
                        if State.isLocalInvisible() == true or (myMaxHpNow > 0 and theirHpCheck > 0 and myMaxHpNow >= (theirHpCheck * 10)) then
                            skipTier = true
                        end
                    end
                    if not skipTier then
                        tierTag = "[" .. tier .. "] "
                    end
                end
                if not skipTier then
                    local distExact = (hrp.Position - myHrp.Position).Magnitude
                    local hasSafeShield = char:FindFirstChild("SafeZoneShield") ~= nil or char:FindFirstChildOfClass("ForceField") ~= nil
                    local isVillain = (State.getPlayerReputation(plr) < 0)
                        and (not State.isFriendCached(plr, false))
                        and (not KillLogService.isAllySquadMember(plr))
                    local isHostile = isVillain
                        or KillLogService.isBlackListed(plr)
                        or KillLogService.isEnemySquadMember(plr)
                        or KillLogService.isRevengeTarget(plr)
                    local effRadius = isVillain and villainRadius or ((stealthActive and not hasSafeShield) and stealthWarnRadius or prof.radius)
                    if tieredEnabled and tier == "APEX" then
                        effRadius = (ins.defcon == 1 and isVillain) and 700 or 620
                    end
                    if distExact <= effRadius then
                        local isThreat = true
                        if tieredEnabled and tierTag == "[APEX] " then
                            if distExact > prof.radius and hasSafeShield then
                                isThreat = false
                            else
                                isThreat = true
                            end
                        else
                            local theirMaxHp = 0
                            if prof.smartOnly or (stealthActive and not isVillain and not hasSafeShield and distExact > prof.radius) then
                                theirMaxHp = State.getPlayerRealMaxHp(char)
                            end
                            local enemyInvisPP = plr:GetAttribute("SPTS_Invisible")
                            local myRawPP = tonumber(State.getStat("PP")) or 0
                            local soulThreat = type(enemyInvisPP) == "number" and myRawPP > 0 and enemyInvisPP >= (myRawPP * 10)
                            if soulThreat then
                                isThreat = true
                            elseif distExact > prof.radius and (not isVillain) then
                                isThreat = (not hasSafeShield) and (theirMaxHp <= 0 or myMaxHp <= 0 or theirMaxHp >= (myMaxHp * 0.5) or (State.getPlayerPowerRatio(plr) or 0) >= 0.5)
                            elseif prof.smartOnly then
                                if not isHostile then
                                    local pRatio = State.getPlayerPowerRatio(plr)
                                    if theirMaxHp <= 0 and pRatio == nil then
                                        isThreat = (not hasSafeShield) and (tier ~= "HARMLESS")
                                    elseif isFarming and (not hasSafeShield) and distExact <= 100 then
                                        isThreat = true
                                    elseif theirMaxHp <= 0 or myMaxHp <= 0 then
                                        isThreat = true
                                    else
                                        isThreat = (theirMaxHp >= (myMaxHp * 0.5)) or ((pRatio or 0) >= 0.5)
                                    end
                                end
                            end
                        end
                        if isThreat then
                            local dist = math.floor(distExact)
                            local now = os.clock()
                            local skipZoneSidestep = isHostile
                                or (prof.action == "Server Hop" and (not hasSafeShield) and (distExact <= 120 or proxLoopCount >= 1))
                            if isFarming == true
                                and Config.get("surv_prox_farm_zone_sidestep") == true
                                and (not skipZoneSidestep)
                                and type(farmZoneSidestepHandler) == "function"
                            then
                                local okSide, sidestepped = pcall(farmZoneSidestepHandler, 45)
                                if okSide and sidestepped == true then
                                    Watcher.recordAction("PROX", string.format("[Farm] %s%s within %dm -> Sidestep zone (45s)", tierTag, plr.Name, dist))
                                    State.setDoing("Zone Sidestep (" .. plr.Name .. ")", "Combat")
                                    return false
                                end
                            end
                            if (now - proxLoopWindowStart) > 90 then
                                proxLoopWindowStart = now
                                proxLoopCount = 0
                            end
                            proxLoopCount = proxLoopCount + 1
                            tsState.proxLastThreatPlr = plr
                            State.recordProxDodge()
                            if prof.action == "Server Hop" then
                                Watcher.recordAction("PROX", string.format("[%s] %s%s within %dm -> Instant %s", prof.tag, tierTag, plr.Name, dist, prof.action))
                                local hopped = TrainService.triggerServerHop("Witness Hop (" .. plr.Name .. ")", {
                                    isCrowdHop = false,
                                    fallbackMode = "Any Low-Pop",
                                })
                                if hopped == true then
                                    proxDodgeUntil = 0
                                    proxWaitStartedAt = 0
                                else
                                    if not Movement.isAtSkyPerch(80) then
                                        Movement.tpToSkyPerch({ emergency = true })
                                    end
                                    proxDodgeUntil = os.clock() + 4.0
                                    if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                                end
                            else
                                Watcher.recordAction("PROX", string.format("[%s] %s%s within %dm -> Sky Perch (In-Bounds)", prof.tag, tierTag, plr.Name, dist))
                                Movement.tpToSkyPerch({ emergency = true })
                                proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                                if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                            end
                            State.setDoing("Proximity Dodge [" .. prof.tag .. "] (" .. plr.Name .. ")", "Evade")
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

-- --- 24/7 Boot, IntroGui, RestartNotice & Server AFK Settings ---
function TrainService.stepBootAndNotices()
    TrainService.ensurePostRespawnWalk()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return false
    end

    local restartGui = pg:FindFirstChild("RestartNoticeGui")
    if restartGui and restartGui:IsA("ScreenGui") and restartGui.Enabled and Config.get("surv_auto_dismiss_restart") == true then
        local okBtn = restartGui:FindFirstChild("Ok_TxtBtn", true)
        local btnTxtLower = (okBtn and okBtn:IsA("TextButton")) and string.lower(tostring(okBtn.Text or "")) or ""
        local isWaitText = string.find(btnTxtLower, "wait", 1, true) ~= nil
            or string.find(btnTxtLower, "loading", 1, true) ~= nil
        local isUpdateCountdown = false
        if not isWaitText then
            for _, desc in ipairs(restartGui:GetDescendants()) do
                if desc:IsA("TextLabel") then
                    local t = string.lower(tostring(desc.Text or ""))
                    if string.find(t, "wait", 1, true) ~= nil
                        and (string.find(t, "load", 1, true) ~= nil
                            or string.find(t, "save", 1, true) ~= nil
                            or string.find(t, "data", 1, true) ~= nil)
                    then
                        isWaitText = true
                        break
                    end
                    local hasUpdateWord = string.find(t, "update", 1, true) ~= nil
                        or string.find(t, "restart", 1, true) ~= nil
                        or string.find(t, "restarting", 1, true) ~= nil
                    local hasTimeWord = string.find(t, "minute", 1, true) ~= nil
                        or string.find(t, "min", 1, true) ~= nil
                        or string.find(t, "sec", 1, true) ~= nil
                        or string.find(t, "soon", 1, true) ~= nil
                        or string.find(t, "server", 1, true) ~= nil
                    if hasUpdateWord and hasTimeWord then
                        isUpdateCountdown = true
                    end
                end
            end
        end
        if isUpdateCountdown and (not isWaitText) and (os.clock() - (tsState.lastUpdateNoticeAt or 0)) >= 300 then
            tsState.lastUpdateNoticeAt = os.clock()
            Watcher.recordAction("UPDATE_NOTICE", "Server update countdown detected: flushing config & diag")
            Config.flushIfDirty(true)
            task.spawn(Watcher.dumpNow)
        end
        if (not State.isSaveLoaded()) or okBtn == nil or okBtn.Visible ~= true or isWaitText then
            State.setDoing("Waiting for Save Data...", "Boot")
            return true
        end
        local now = os.clock()
        if (now - tsState.lastRestartClaimAt) >= 2.0 then
            tsState.lastRestartClaimAt = now
            local function clickRestartBtn(btn)
                if not btn or not btn:IsA("GuiButton") then
                    return false
                end
                local fired = false
                if type(getconnections) == "function" then
                    local okC, conns = pcall(getconnections, btn.Activated)
                    if okC and type(conns) == "table" and #conns > 0 then
                        for _, conn in ipairs(conns) do
                            local okF = pcall(function()
                                conn:Fire()
                            end)
                            if okF then
                                fired = true
                            end
                        end
                    end
                end
                if not fired and type(firesignal) == "function" then
                    local okS = pcall(firesignal, btn.Activated)
                    if okS then
                        fired = true
                    end
                end
                return fired
            end
            local function fireRestartClaim()
                pcall(function()
                    local ev = ReplicatedStorage:FindFirstChild("RestartNoticeEvent")
                    if ev and ev:IsA("RemoteEvent") then
                        ev:FireServer("Claim")
                    end
                end)
                Watcher.recordAction("BOOT", "Claimed RestartNoticeEvent reward")
            end
            if okBtn and okBtn:IsA("TextButton") and string.lower(tostring(okBtn.Text or "")) == "claim" then
                if not clickRestartBtn(okBtn) then
                    fireRestartClaim()
                end
                pcall(function()
                    restartGui.Enabled = false
                end)
                Watcher.recordAction("BOOT", "Dismissed RestartNoticeGui")
            else
                clickRestartBtn(okBtn)
                task.delay(0.25, function()
                    if not restartGui or not restartGui.Parent then
                        return
                    end
                    local postBtn = restartGui:FindFirstChild("Ok_TxtBtn", true)
                    if postBtn and postBtn:IsA("TextButton") and string.lower(tostring(postBtn.Text or "")) == "claim" then
                        if not clickRestartBtn(postBtn) then
                            fireRestartClaim()
                        end
                    end
                    if restartGui.Enabled then
                        pcall(function()
                            restartGui.Enabled = false
                        end)
                        Watcher.recordAction("BOOT", "Dismissed RestartNoticeGui")
                    end
                end)
            end
        end
    end

    local introGui = pg:FindFirstChild("IntroGui")
    if introGui and introGui:IsA("ScreenGui") and introGui.Enabled and Config.get("surv_auto_skip_intro") == true then
        if not State.isSaveLoaded() then
            State.setDoing("Waiting for Save Data...", "Boot")
            return true
        end
        pcall(function()
            introGui.Enabled = false
        end)
        local screenGui = pg:FindFirstChild("ScreenGui")
        if screenGui and screenGui:IsA("ScreenGui") then
            pcall(function()
                screenGui.Enabled = true
            end)
        end
        local now = os.clock()
        if (now - tsState.lastIntroSkipAt) >= 2.0 then
            tsState.lastIntroSkipAt = now
            State.fireRemote({ "Respawn" })
            State.setDoing("Skipping IntroGui (Respawning)...", "Boot")
            Watcher.recordAction("BOOT", "Auto-skipped IntroGui & fired Respawn")
        end
        return true
    end

    return false
end

local OPTIMAL_AFK_SETTINGS = {
    { "BGMusic", false },
    { "SFX", false },
    { "HideTutorial", true },
    { "ShortXpText", true },
    { "ToggleFlight", true },
    { "ToggleWaterRun", true },
    { "Hide_AdvSkill_EFX", true },
    { "HideOtherAuras", true },
    { "HideActiveSquadFx", true },
    { "HideStrongSquadFx", true },
}

function TrainService.applyOptimalGameSettings()
    local total = #OPTIMAL_AFK_SETTINGS
    task.spawn(function()
        local sent = 0
        for idx, pair in ipairs(OPTIMAL_AFK_SETTINGS) do
            if State.fireRemote({ "Setting", pair[1], pair[2] }) then
                sent = sent + 1
            end
            if idx < total then
                task.wait(0.25)
            end
        end
        Watcher.recordAction("PERF", string.format("Applied %d SPTS server AFK settings", sent))
    end)
    return total
end

function TrainService.syncOptimalGameSettingsIfNeeded()
    local data = State.getClientData()
    local curSettings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if not curSettings then
        return 0
    end
    local pending = {}
    for _, pair in ipairs(OPTIMAL_AFK_SETTINGS) do
        if curSettings[pair[1]] ~= nil and curSettings[pair[1]] ~= pair[2] then
            table.insert(pending, pair)
        end
    end
    local sent = 0
    for idx, pair in ipairs(pending) do
        if State.fireRemote({ "Setting", pair[1], pair[2] }) then
            sent = sent + 1
        end
        if idx < #pending then
            task.wait(0.35)
        end
    end
    if sent > 0 then
        Watcher.recordAction("PERF", string.format("Synced %d SPTS server AFK settings", sent))
    end
    return sent
end

local SILENCE_POPUP_SERVER_SETTINGS = {
    { "DmgToOpp", false },
    { "DmgToSelf", false },
    { "FSXpTxt", false },
    { "BTXpTxt", false },
    { "PPXpTxt", false },
    { "MSXpTxt", false },
    { "JFXpTxt", false },
    { "Show_TAR_BbGui", false },
}

function TrainService.applySilencePopupSettings(silenceEnabled)
    local silence = silenceEnabled == true
    local data = State.getClientData()
    local curSettings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if not curSettings then
        return 0
    end
    local pending = {}
    for _, pair in ipairs(SILENCE_POPUP_SERVER_SETTINGS) do
        local key = pair[1]
        local targetVal = silence and pair[2] or (not pair[2])
        if curSettings[key] ~= nil and curSettings[key] ~= targetVal then
            table.insert(pending, { key, targetVal })
        end
    end
    local total = #pending
    if total == 0 then
        return 0
    end
    task.spawn(function()
        local sent = 0
        for idx, pair in ipairs(pending) do
            if State.fireRemote({ "Setting", pair[1], pair[2] }) then
                sent = sent + 1
            end
            if idx < total then
                task.wait(0.25)
            end
        end
        Watcher.recordAction("PERF", string.format("%s %d server popup settings", silence and "Silenced" or "Restored", sent))
    end)
    return total
end

local function isEmitterActive(inst)
    if inst:IsA("ParticleEmitter") then
        return inst.Enabled == true and (tonumber(inst.Rate) or 0) > 0
    end
    if inst:IsA("Beam") or inst:IsA("PointLight") or inst:IsA("Trail") then
        return inst.Enabled == true
    end
    return false
end

local function isAuraObjectName(name)
    if type(name) ~= "string" then
        return false
    end
    if name == "Aura1" or name == "Aura2" or name == "Aura3" then
        return true
    end
    return string.match(name, "^SPTS_.*_AURA$") ~= nil
end

function TrainService.inspectCharacterAuras()
    local char = State.getCharacter()
    local result = {
        visible = false,
        count = 0,
        activeNames = {},
        attemptsThisLife = auraConcealAttempts,
        details = {},
    }
    if not char then
        return result
    end
    local auraMap = {}
    local auraOrder = {}
    local function registerAura(inst, isActive)
        local entry = auraMap[inst]
        if not entry then
            entry = {
                name = inst.Name,
                class = inst.ClassName,
                active = isActive == true,
            }
            auraMap[inst] = entry
            table.insert(auraOrder, inst)
        elseif isActive then
            entry.active = true
        end
    end
    for _, desc in ipairs(char:GetDescendants()) do
        local active = isEmitterActive(desc)
        if isAuraObjectName(desc.Name) then
            registerAura(desc, active)
        end
        if active then
            local anc = desc.Parent
            while anc and anc ~= char do
                if isAuraObjectName(anc.Name) then
                    registerAura(anc, true)
                    break
                end
                anc = anc.Parent
            end
        end
    end
    for _, inst in ipairs(auraOrder) do
        local entry = auraMap[inst]
        result.count = result.count + 1
        table.insert(result.details, entry)
        if entry.active then
            result.visible = true
            table.insert(result.activeNames, entry.name)
        end
    end
    return result
end

local function isAuraCurrentlyVisible()
    local data = State.getClientData()
    if type(data) == "table" and type(data.Settings) == "table" and data.Settings.AuraConcealed == true then
        return false
    end
    local info = TrainService.inspectCharacterAuras()
    return info.visible == true
end

function TrainService.toggleConcealAuraNow()
    lastAuraAt = os.clock()
    local ok = State.fireRemote({ "ConcealRevealAura" })
    if ok then
        Watcher.recordAction("SURV", "Toggled character aura manually")
    end
    return ok
end

local function enforceBloxyStealthGuard()
    if Config.get("surv_bloxy_guard") ~= true or Config.get("surv_auto_invis") ~= true then
        return
    end
    local char = State.getCharacter()
    local hum = State.getHumanoid()
    if not char or not hum then
        return
    end
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("Tool") and isBloxyToolName(child.Name) then
            pcall(function()
                hum:UnequipTools()
            end)
            Watcher.recordAction("SURV", "Unequipped Bloxy Trophy for stealth")
            return
        end
    end
end

local function isAnyAutomationActive()
    return Config.get("tr_enabled") == true
        or Config.get("cb_enabled") == true
        or Config.get("cb_hunt_index_enabled") == true
        or Config.get("rep_enabled") == true
        or Config.get("q_auto_main") == true
end

local function stepHumanInputPing()
    if Config.get("surv_human_input_ping") ~= true or State.paused or not isAnyAutomationActive() then
        return
    end
    local now = os.clock()
    if now >= tsState.nextInputPingAt and (now - lastInputPingAt) >= 7.5 then
        lastInputPingAt = now
        tsState.nextInputPingAt = now + math.random(14, 32) + math.random() * 0.9
        State.fireRemote({ "InputPing" })
    end
end

local function isStaffCached(plr)
    if not plr or plr == LocalPlayer then
        return false, nil
    end
    local uid = plr.UserId
    if game.CreatorType == Enum.CreatorType.User and uid == game.CreatorId then
        return true, "CreatorId"
    end
    if plr:GetAttribute("IsModerator") == true then
        return true, "IsModerator"
    end
    local char = plr.Character
    if char and char:FindFirstChild("CST_Admin_FF") ~= nil then
        return true, "CST_Admin_FF"
    end
    local cached = staffCache[uid]
    if cached ~= nil then
        return cached == true, cached == true and "GroupRank" or nil
    end
    if game.CreatorType == Enum.CreatorType.Group and not staffPending[uid] then
        local retryAt = tsState.staffRetryAt[uid]
        if retryAt and os.clock() < retryAt then
            return false, nil
        end
        staffPending[uid] = true
        task.spawn(function()
            local okRank, rank = pcall(function()
                return plr:GetRankInGroup(game.CreatorId)
            end)
            local isStaff = (okRank and type(rank) == "number" and rank >= 150) == true
            local okRole = false
            if not isStaff then
                local role = nil
                okRole, role = pcall(function()
                    return plr:GetRoleInGroup(game.CreatorId)
                end)
                if okRole and type(role) == "string" and #role > 0 then
                    local staffTokens = {
                        mod = true,
                        moderator = true,
                        admin = true,
                        administrator = true,
                        staff = true,
                        dev = true,
                        developer = true,
                        owner = true,
                        tester = true,
                        headmod = true,
                        headadmin = true,
                    }
                    local rLow = string.lower(role)
                    for token in string.gmatch(rLow, "[%a]+") do
                        if staffTokens[token] == true then
                            isStaff = true
                            break
                        end
                    end
                end
            end
            if okRank or okRole then
                staffCache[uid] = isStaff
                tsState.staffRetryAt[uid] = nil
            else
                tsState.staffRetryAt[uid] = os.clock() + 30.0
            end
            staffPending[uid] = nil
        end)
    end
    return false, nil
end

tsState.ensureStaffPrewarm = function()
    if Config.get("surv_admin_guard") ~= true then
        return
    end
    if tsState.staffAddedConn then
        return
    end
    for _, p in ipairs(Players:GetPlayers()) do
        isStaffCached(p)
    end
    local okConn, conn = pcall(function()
        return Players.PlayerAdded:Connect(function(p)
            if Config.get("surv_admin_guard") == true then
                isStaffCached(p)
            end
        end)
    end)
    if okConn and conn then
        tsState.staffAddedConn = conn
    end
end

local function checkAdminGuard()
    if Config.get("surv_admin_guard") ~= true then
        return false
    end
    tsState.ensureStaffPrewarm()
    for _, plr in ipairs(Players:GetPlayers()) do
        local isStaff, reason = isStaffCached(plr)
        if isStaff then
            local uid = plr.UserId
            if not tsState.adminAlertedUserIds[uid] then
                tsState.adminAlertedUserIds[uid] = true
                Watcher.recordAction("ADMIN", string.format("Detected staff/admin: %s (%s)", plr.Name, tostring(reason or "Staff")))
                notify("ADMIN GUARD", string.format("Detected %s (%s)", plr.Name, tostring(reason or "Staff")), 6, "shield-alert")
            end
            local action = tostring(Config.get("surv_admin_action") or "Pause & Alert")
            if action == "Server Hop" then
                TrainService.triggerServerHop("Admin/Mod detected: " .. plr.Name)
            else
                Config.set("pause_all", true)
                State.setPaused(true)
                if type(toggleSyncFn) == "function" then
                    pcall(toggleSyncFn, "pause_all", true)
                end
                State.setDoing("Admin Guard Paused (" .. plr.Name .. ")", "Paused")
            end
            return true
        end
    end
    return false
end

local function stepCrowdAutoHop()
    if Config.get("rep_enabled") == true then
        tsState.crowdOverSince = 0
        return false
    end
    if State.isDeltaKeyLocked() then
        tsState.crowdOverSince = 0
        return false
    end
    if Config.get("surv_crowd_hop_enabled") ~= true then
        tsState.crowdOverSince = 0
        return false
    end
    local count = #Players:GetPlayers()
    local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
    if count <= maxPlayersCap then
        tsState.crowdOverSince = 0
        return false
    end
    local now = os.clock()
    if tsState.crowdOverSince == 0 then
        tsState.crowdOverSince = now
    end
    if State.paused or State.isDead or (now - lastRespawnAt) < 10 then
        return false
    end
    local graceSec = tonumber(Config.get("surv_crowd_hop_grace")) or 20
    if (now - tsState.crowdOverSince) >= graceSec and now >= tsState.hopScanCooldownUntil and (now - tsState.lastHopAt) >= 15 then
        tsState.crowdOverSince = 0
        return TrainService.triggerServerHop("Crowd Auto-Hop (" .. count .. "/" .. maxPlayersCap .. " plrs)", { isCrowdHop = true })
    end
    return false
end

local function ensureRejoinBlocker()
    if rejoinBlockerInstalled then
        return
    end
    rejoinBlockerInstalled = true
    _G.GenesisSptsRejoinGuard = {
        shouldBlock = function()
            return State.running and (Config.get("surv_block_game_rejoin") == true or State.isDeltaKeyLocked() == true)
        end,
        onBlocked = function()
            local now = os.clock()
            if (now - tsState.lastRejoinBlockLogAt) >= 600 then
                local sup = tsState.rejoinBlockSuppressedCount or 0
                tsState.lastRejoinBlockLogAt = now
                tsState.rejoinBlockSuppressedCount = 0
                local suffix = sup > 0 and string.format(" (x%d suppressed)", sup) or ""
                Watcher.recordAction("AFK", "Blocked SPTS 15m Rejoin_Request" .. suffix)
            else
                tsState.rejoinBlockSuppressedCount = (tsState.rejoinBlockSuppressedCount or 0) + 1
            end
        end,
    }
    if _G.GenesisSptsRejoinHookInstalled then
        State.rejoinHookActive = true
        return
    end
    if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" or type(checkcaller) ~= "function" then
        State.rejoinHookActive = false
        return
    end
    local okHook = pcall(function()
        local oldNamecall
        oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
            local guard = _G.GenesisSptsRejoinGuard
            if not checkcaller() and getnamecallmethod() == "FireServer" and type(guard) == "table" and type(guard.shouldBlock) == "function" and guard.shouldBlock() then
                local arg1 = ...
                if type(arg1) == "table" and arg1[1] == "Rejoin_Request" then
                    if type(guard.onBlocked) == "function" then
                        guard.onBlocked()
                    end
                    return nil
                end
            end
            return oldNamecall(self, ...)
        end)
    end)
    _G.GenesisSptsRejoinHookInstalled = okHook == true
    State.rejoinHookActive = okHook == true
end

local function stepSptsTimerReset()
    local now = os.clock()
    if (now - tsState.lastSptsTimerResetAt) < 60 then
        return
    end
    tsState.lastSptsTimerResetAt = now
    task.spawn(function()
        if State.rejoinHookActive ~= true and VirtualInputManager then
            local okVim = pcall(function()
                VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.F15, false, game)
                task.wait(0.05)
                VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.F15, false, game)
            end)
            if okVim then
                lastInputPingAt = os.clock()
            end
        end
        if cachedResetTimerConn and cachedResetTimerConn.Connected and type(cachedResetTimerConn.Function) == "function" then
            pcall(cachedResetTimerConn.Function)
            return
        end
        cachedResetTimerConn = nil
        if type(getconnections) == "function" then
            pcall(function()
                for _, conn in ipairs(getconnections(UserInputService.InputBegan)) do
                    local fn = conn and conn.Function
                    if type(fn) == "function" and type(debug) == "table" and type(debug.info) == "function" then
                        local okName, fnName = pcall(debug.info, fn, "n")
                        if okName and fnName == "resetTimer" then
                            cachedResetTimerConn = conn
                            pcall(fn)
                            break
                        end
                    end
                end
            end)
        end
    end)
end

local function checkKillLogThreat()
    if Config.get("rep_enabled") == true then
        return false
    end
    local summary = KillLogService.getThreatSummary()
    local totalThreats = (summary.blackListCount or 0) + (summary.enemyCount or 0) + (summary.revengeCount or 0)
    if totalThreats <= 0 then
        return false
    end

    local action = tostring(Config.get("surv_threat_alert_action") or "Alert Only")
    if action == "Server Hop" and State.isDeltaKeyLocked() then
        action = "Evade"
    end
    local now = os.clock()
    local detail = string.format(
        "BL=%d Enemy=%d Revenge=%d",
        summary.blackListCount or 0,
        summary.enemyCount or 0,
        summary.revengeCount or 0
    )

    if action == "Server Hop" then
        if (now - tsState.lastThreatHopAt) >= 15.0 then
            tsState.lastThreatHopAt = now
            Watcher.recordAction("THREAT", "KillLog threat hop: " .. detail)
            notify("Threat Alert", "Server hopping (" .. detail .. ")", 4)
            TrainService.triggerServerHop("KillLog Threat")
            return true
        end
    elseif action == "Evade" then
        if not State.isEvading and (now - tsState.lastThreatEvadeAt) >= 12.0 then
            tsState.lastThreatEvadeAt = now
            evadeState.reason = "KillLogThreat"
            evadeState.killLogUntil = now + 8.0
            State.isEvading = true
            Movement.tpToSkyPerch({ emergency = true })
            State.setDoing("Evading KillLog Threat", "Evade")
            Watcher.recordAction("THREAT", "KillLog threat evade: " .. detail)
            notify("Threat Alert", "Evading (" .. detail .. ")", 4)
            return true
        end
    else
        if (now - tsState.lastThreatAlertAt) >= 20.0 then
            tsState.lastThreatAlertAt = now
            Watcher.recordAction("THREAT", "KillLog threat in server: " .. detail)
            notify("Threat Alert", detail, 4)
        end
    end
    return false
end

local flingRecoverUntil = 0

local function stepFlingRecovery()
    if Movement.recoverFromFling() then
        Watcher.recordAction("SURV", "World-Edge / Fling recovered -> Sky Perch")
        flingRecoverUntil = os.clock() + 1.5
        State.setDoing("Recovered from Fling -> Sky Perch", "Surv")
        return true
    end
    if flingRecoverUntil > os.clock() then
        State.setDoing("World-Edge Recovery Hold", "Surv")
        return true
    end
    return false
end

function TrainService.applyF2pGiftGuard(enabled)
    local blockGifts = enabled == true
    local acceptVal = not blockGifts
    local ok = State.fireRemote({ "Setting", "AcceptGifts", acceptVal })
    if ok then
        tsState.lastF2pGuardAt = os.clock()
        tsState.lastF2pGuardApplied = blockGifts
        Watcher.recordAction("SAFETY", blockGifts and "F2P Guard ON: AcceptGifts = false" or "F2P Guard OFF: AcceptGifts = true")
    end
    return ok
end

function TrainService.syncF2pGiftGuard()
    if Config.get("surv_f2p_guard") ~= true or not State.isSaveLoaded() then
        return false
    end
    local data = State.getClientData()
    local settings = (type(data) == "table" and type(data.Settings) == "table") and data.Settings or nil
    local acceptGifts = nil
    if type(settings) == "table" then
        acceptGifts = settings.AcceptGifts
    end
    if acceptGifts == false then
        tsState.lastF2pGuardApplied = true
        return false
    end
    local now = os.clock()
    if (now - (tsState.lastF2pGuardAt or 0)) < 15.0 then
        return false
    end
    tsState.lastF2pGuardAt = now
    local ok = State.fireRemote({ "Setting", "AcceptGifts", false })
    if ok then
        tsState.lastF2pGuardApplied = true
        Watcher.recordAction("SAFETY", "F2P Guard enforced: AcceptGifts = false")
    end
    return ok
end

function tsState.stepAutoGuardSquad()
    local gInfo = State.getGuardianInfo()
    local unlocked = gInfo ~= nil and (gInfo.unlocked == true or (tonumber(gInfo.mission1Pts) or 0) >= (tonumber(gInfo.mission1Goal) or 500))
    local psUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true
    tsState.guardianAutopilot = tsState.guardianAutopilot or {
        active = false,
        status = "Idle",
        targetName = nil,
        mission1Pts = 0,
        mission2Min = 0,
        powerSenseUnlocked = false,
        powerSenseActive = false,
        powerSenseTargets = 0,
        lastPowerSenseFireAt = 0,
    }
    local gap = tsState.guardianAutopilot
    gap.mission1Pts = gInfo and (tonumber(gInfo.mission1Pts) or 0) or 0
    gap.mission2Min = gInfo and (tonumber(gInfo.mission2Min) or 0) or 0
    gap.powerSenseUnlocked = psUnlocked
    gap.targetName = gInfo and gInfo.guardingName or nil

    if Config.get("surv_auto_guard_squad") ~= true then
        gap.active = false
        gap.status = psUnlocked and "M2 Done" or "Disabled"
        return false
    end
    if not unlocked then
        gap.active = false
        gap.status = string.format("M1 %d/%d", gap.mission1Pts, gInfo and (tonumber(gInfo.mission1Goal) or 500) or 500)
        return false
    end
    if psUnlocked then
        gap.active = false
        gap.status = "M2 Complete"
        return false
    end
    local now = os.clock()
    if (now - (tsState.lastGuardSquadCheckAt or 0)) < 5.0 then
        return false
    end
    tsState.lastGuardSquadCheckAt = now
    if State.isDead or State.isEvading or State.isCombatRetreating or State.isCombatEngaged or Movement.isInSafeZone() then
        gap.status = "Paused (Safe/Combat)"
        return false
    end
    if TrainService.getAliveInsuranceStatus().defcon == 1 then
        gap.active = false
        gap.status = "Paused (DEFCON 1)"
        return false
    end
    if gInfo and gInfo.guardingName ~= nil then
        gap.active = true
        gap.status = "Guarding " .. tostring(gInfo.guardingName)
        return false
    end
    if (now - (tsState.lastGuardSquadFireAt or 0)) < 15.0 then
        return false
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return false
    end
    local safePart = Registry.getSafeZonePart()
    local bestCandidate = nil
    local bestDist = 56
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and KillLogService.isSameSquadMember(plr) then
            local char = plr.Character
            local hum = char and char:FindFirstChildOfClass("Humanoid")
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hum and hum.Health > 0 and hrp then
                local inSafe = (char:FindFirstChild("SafeZoneShield") ~= nil)
                    or (safePart ~= nil and Movement.isInsideBox(hrp.Position, safePart, 1.5))
                local isVillainSquad = (State.getPlayerReputation(plr) < 0)
                local alreadyGuarded = (type(State.getPlayerGuardian) == "function" and State.getPlayerGuardian(plr) ~= nil)
                    or (plr:GetAttribute("GuardedBy") ~= nil and tostring(plr:GetAttribute("GuardedBy")) ~= "")
                    or (char:FindFirstChild("GuardianShield") ~= nil)
                local dist = (hrp.Position - myHrp.Position).Magnitude
                if (not inSafe) and (not isVillainSquad) and (not alreadyGuarded) and dist <= bestDist then
                    bestDist = dist
                    bestCandidate = plr
                end
            end
        end
    end
    if bestCandidate then
        tsState.lastGuardSquadFireAt = now
        gap.active = true
        gap.targetName = bestCandidate.Name
        gap.status = "Linking " .. bestCandidate.Name
        State.fireRemote({ "Guardian_Request", bestCandidate })
        Watcher.recordAction("GUARDIAN", "Auto-guarding squadmate " .. bestCandidate.Name)
        return true
    end
    gap.active = false
    gap.status = "No Squadmate in 56m"
    return false
end

function tsState.stepPowerSense()
    tsState.guardianAutopilot = tsState.guardianAutopilot or {
        active = false,
        status = "Idle",
        targetName = nil,
        mission1Pts = 0,
        mission2Min = 0,
        powerSenseUnlocked = false,
        powerSenseActive = false,
        powerSenseTargets = 0,
        lastPowerSenseFireAt = 0,
    }
    local gap = tsState.guardianAutopilot
    local gInfo = State.getGuardianInfo()
    local psInfo = State.getPowerSenseInfo()
    gap.powerSenseUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true
    gap.powerSenseActive = psInfo ~= nil and psInfo.active == true
    gap.powerSenseTargets = psInfo and (tonumber(psInfo.count) or 0) or 0

    if Config.get("surv_auto_power_sense") ~= true then
        return false
    end
    if (not gap.powerSenseUnlocked) or State.isDead then
        return false
    end
    local now = os.clock()
    if (now - (tsState.lastPowerSenseScanAt or 0)) < 2.0 then
        return false
    end
    tsState.lastPowerSenseScanAt = now
    if (not gap.powerSenseActive) and (now - (gap.lastPowerSenseFireAt or 0)) >= 15.0 then
        gap.lastPowerSenseFireAt = now
        State.fireRemote({ "PowerSense_Request", true })
        Watcher.recordAction("POWER_SENSE", "Activated PowerSense auto-intel")
    end
    local lp = Players.LocalPlayer
    local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
    local psNames = pg and (pg:FindFirstChild("PowerSense_Names") or pg:FindFirstChild("PowerSense_Names", true))
    if psNames then
        for _, child in ipairs(psNames:GetChildren()) do
            if child:IsA("BillboardGui") or child:IsA("GuiObject") then
                local targetPlr = Players:FindFirstChild(child.Name)
                if targetPlr and targetPlr ~= LocalPlayer then
                    local rawAttr = tonumber(targetPlr:GetAttribute("PowerSenseAlpha") or child:GetAttribute("Alpha")) or 0.5
                    State.setPowerSenseTarget(targetPlr, {
                        alpha = math.clamp(rawAttr, 0.05, 1),
                        isWeaker = true,
                        updatedAt = now,
                        source = "power_sense",
                    })
                end
            end
        end
    end
    return true
end

function TrainService.getGuardianAutopilotStatus()
    local gInfo = State.getGuardianInfo()
    local psInfo = State.getPowerSenseInfo()
    local gap = tsState.guardianAutopilot or {}
    return {
        unlocked = gInfo ~= nil and (gInfo.unlocked == true or (tonumber(gInfo.mission1Pts) or 0) >= (tonumber(gInfo.mission1Goal) or 500)),
        active = gap.active == true,
        status = tostring(gap.status or "Idle"),
        targetName = gap.targetName,
        mission1Pts = gInfo and (tonumber(gInfo.mission1Pts) or 0) or 0,
        mission1Goal = gInfo and (tonumber(gInfo.mission1Goal) or 500) or 500,
        mission2Min = gInfo and (tonumber(gInfo.mission2Min) or 0) or 0,
        mission2Goal = gInfo and (tonumber(gInfo.mission2Goal) or 300) or 300,
        powerSenseUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true,
        powerSenseActive = psInfo ~= nil and psInfo.active == true,
        powerSenseTargets = psInfo and (tonumber(psInfo.count) or 0) or 0,
    }
end

function TrainService.stepSurvival()
    _G.GenesisAutoRejoinEnabled = Config.get("surv_auto_rejoin") ~= false
    ensureRejoinBlocker()
    stepSptsTimerReset()
    verifyPendingLegWeight()
    TrainService.syncF2pGiftGuard()
    badServerState.flushCurrentServerYield()
    if checkAdminGuard() then
        return true
    end
    local _, privateRejoining = stepPrivateServerFortress()
    if privateRejoining then
        State.setDoing("Rejoining Private Server", "Private")
        return true
    end
    stepHumanInputPing()
    if stepFlingRecovery() then
        return true
    end
    local hum = State.getHumanoid()
    local isCurrentlyDead = State.isDead or (not hum) or (hum.Health <= 0)

    if isCurrentlyDead then
        State.isBtDamaging = false
        resetBtRetreatState()
        if not wasDead then
            wasDead = true
            State.recordDeath(currentDeathTrainActive)
            Watcher.recordAction("DEATH", currentDeathTrainActive and "BT Death-Train cycle" or "Player died")
            if (not currentDeathTrainActive) and type(Watcher.captureDeathReport) == "function" then
                pcall(Watcher.captureDeathReport, {
                    hpPct = State.getHpPercent(),
                    doing = State.doing,
                    currentZone = State.currentZone,
                })
            end
            if Config.get("surv_hop_on_grief") == true and not currentDeathTrainActive then
                local recent = State.getRecentGriefDeaths(Config.get("surv_grief_window"))
                if recent >= (tonumber(Config.get("surv_grief_deaths")) or 3) then
                    TrainService.triggerServerHop("Anti-Grief")
                    return true
                end
            end
        end

        if Config.get("surv_auto_respawn") == true then
            local now = os.clock()
            if (now - tsState.lastRespawnFireAt) >= 1.5 then
                tsState.lastRespawnFireAt = now
                State.fireRemote({ "Respawn" })
                State.setDoing("Respawning...", "Respawn")
            end
        end
        return true
    end

    if wasDead then
        wasDead = false
        lastRespawnAt = os.clock()
        proxDodgeUntil = 0
        proxWaitStartedAt = 0
        proxLoopCount = 0
        tsState.proxLastThreatPlr = nil
        appliedWeightIdx = -1
        tsState.lastWeightFireAt = 0
        appliedChainIdx = -1
        appliedDumbbellIdx = -1
        gearState.lastDumbbellFireAt = 0
        gearState.combatEquipAt = 0
        gearState.chainEquipAt = 0
        gearState.dumbbellEquipAt = 0
        weightVerifyPending = nil
        auraConcealAttempts = 0
        auraBackoffUntil = 0
        auraHiddenSince = 0
        lastAuraAt = 0
        lastInvisAt = 0
        lastInvisRefreshAt = 0
        lastAuraCheckAt = 0
        tsState.cachedAuraVisible = false
        lastAuraChar = State.getCharacter()
        local respawnSkills = Registry.getUnlockedSkills()
        if Config.get("surv_auto_invis") == true and respawnSkills.Invisible and not State.isLocalInvisible() then
            lastInvisAt = os.clock()
            State.fireRemote({ "Skill_Invisible" }, { priority = true })
        end
        if Config.get("surv_auto_conceal_aura") == true and respawnSkills.AuraToggle and isAuraCurrentlyVisible() then
            lastAuraAt = os.clock()
            State.fireRemote({ "ConcealRevealAura" }, { priority = true })
            lastAuraCheckAt = 0
        end
        if Config.get("surv_return_spot") == true and State.lastFarmAnchor and State.lastFarmAnchor.cframe then
            if not currentDeathTrainActive and select(1, KillLogService.hasNearbyThreatPlayer(State.lastFarmAnchor.cframe.Position, 160)) then
                local isFarmRespawn = (State.isCombatEngaged == true) or (State.activeMode == "Combat")
                local respawnProxAction = tostring(Config.get(isFarmRespawn and "surv_prox_farm_action" or "surv_prox_train_action") or "Server Hop")
                if respawnProxAction == "Server Hop" then
                    local hopped = TrainService.triggerServerHop("Respawn Spot Occupied", {
                        isCrowdHop = false,
                        fallbackMode = "Any Low-Pop",
                    })
                    if hopped ~= true then
                        if not Movement.isAtSkyPerch(80) then
                            Movement.tpToSkyPerch({ emergency = true })
                        end
                        proxDodgeUntil = os.clock() + 4.0
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                    end
                else
                    if not Movement.isAtSkyPerch(80) then
                        Movement.tpToSkyPerch({ emergency = true })
                    end
                    proxDodgeUntil = os.clock() + 4.0
                    if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                end
                Watcher.recordAction("RESPAWN", "Skipped return spot (player nearby)")
            else
                Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true, allowNativeSkillTp = true })
                if State.lastFarmAnchor.toolName then
                    TrainService.equipToolNow(State.lastFarmAnchor.toolName)
                end
                Watcher.recordAction("RESPAWN", "Returned to " .. tostring(State.lastFarmAnchor.zoneLabel))
            end
        end
    else
        local curChar = State.getCharacter()
        if curChar and curChar ~= lastAuraChar then
            lastAuraChar = curChar
            auraConcealAttempts = 0
            auraBackoffUntil = 0
            auraHiddenSince = 0
            lastAuraAt = 0
            lastInvisAt = 0
            lastInvisRefreshAt = 0
            lastAuraCheckAt = 0
            tsState.cachedAuraVisible = false
        end
    end

    local nowSurv = os.clock()
    local activeHopHold = (nowSurv < hopShieldUntil) or (isHopping == true and tsState.activeHopIsCrowd ~= true)
    State.isHopShieldActive = activeHopHold
    State.isProxDodgeActive = proxDodgeUntil > 0 and nowSurv < proxDodgeUntil
    if activeHopHold then
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setDoing("Server Hopping (Instant)", "Evade")
        return true
    end
    if tsState.activeHopFallbackUntil and tsState.activeHopFallbackUntil > 0 and os.clock() >= tsState.activeHopFallbackUntil then
        tsState.activeHopFallbackUntil = 0
        tsState.activeHopFallbackAttempted = false
        hopShieldUntil = 0
        State.isHopShieldActive = false
        isHopping = false
        proxDodgeUntil = 0
        State.isProxDodgeActive = false
        proxWaitStartedAt = 0
        if tsState.activeHopFallbackJobId ~= "" and tostring(game.JobId or "") == tsState.activeHopFallbackJobId then
            Watcher.recordAction("HOP", "Hop did not complete within 6s, resuming farm")
        end
        tsState.activeHopFallbackJobId = ""
    end

    if State.uiDodgeHopRequested == true then
        local hopReason = tostring(State.uiDodgeHopReason or "UI Dodge Hop")
        State.uiDodgeHopRequested = false
        State.uiDodgeHopReason = nil
        State.isUltraInstinctDodging = false
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        local hopped = TrainService.triggerServerHop(hopReason, {
            isCrowdHop = false,
            fallbackMode = "Any Low-Pop",
        })
        if hopped ~= true then
            if State.isDeltaKeyLocked() then
                proxDodgeUntil = os.clock() + 15.0
            else
                proxDodgeUntil = os.clock() + 4.0
            end
            State.isProxDodgeActive = true
            if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
        end
        return true
    end

    if proxDodgeUntil > 0 then
        local nowProx = os.clock()
        local isFarmHold = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
        if nowProx < proxDodgeUntil then
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            State.setDoing("Proximity Dodge Hold", "Evade")
            return true
        end
        local allowFriendsHold = Config.get(isFarmHold and "surv_prox_farm_allow_friends" or "surv_prox_train_allow_friends") == true
        local allowSquadHold = Config.get(isFarmHold and "surv_prox_farm_allow_squad" or "surv_prox_train_allow_squad") == true
        if tsState.proxLastThreatPlr
            and tsState.proxLastThreatPlr.Parent == Players
            and not (allowFriendsHold and State.isFriendCached(tsState.proxLastThreatPlr, false))
            and not (allowSquadHold and KillLogService.isAllySquadMember(tsState.proxLastThreatPlr))
            and State.lastFarmAnchor
            and State.lastFarmAnchor.cframe
        then
            local tChar = tsState.proxLastThreatPlr.Character
            local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
            local proxRadius = tonumber(Config.get(isFarmHold and "surv_prox_farm_radius" or "surv_prox_train_radius")) or (isFarmHold and 120 or 80)
            if tHrp and (tHrp.Position - State.lastFarmAnchor.cframe.Position).Magnitude <= proxRadius then
                local waitedSec = nowProx - (proxWaitStartedAt > 0 and proxWaitStartedAt or nowProx)
                if waitedSec >= 10.0 or proxLoopCount >= 2 then
                    local camperName = tsState.proxLastThreatPlr.Name
                    if State.isDeltaKeyLocked() then
                        proxDodgeUntil = nowProx + 6.0
                        proxWaitStartedAt = nowProx
                        if not Movement.isAtSkyPerch(80) then
                            Movement.tpToSkyPerch({ emergency = true })
                        end
                        State.setDoing("Key-Lock Sky Hold (" .. camperName .. ")", "Evade")
                        return true
                    end
                    proxLoopCount = 0
                    proxDodgeUntil = 0
                    proxWaitStartedAt = 0
                    tsState.proxLastThreatPlr = nil
                    Watcher.recordAction("PROX", string.format("[CampHop] %s camped spot for %ds -> hopping Any Low-Pop", camperName, math.floor(waitedSec)))
                    TrainService.triggerServerHop("Spot Camped (" .. camperName .. ")", {
                        isCrowdHop = false,
                        fallbackMode = "Any Low-Pop",
                    })
                    return true
                end
                if proxWaitStartedAt <= 0 then
                    proxWaitStartedAt = nowProx
                end
                proxDodgeUntil = nowProx + 2.5
                State.setDoing(string.format("Proximity Dodge Wait (%s, %ds)", tsState.proxLastThreatPlr.Name, math.floor(waitedSec)), "Evade")
                return true
            end
        end
        proxDodgeUntil = 0
        proxWaitStartedAt = 0
        tsState.proxLastThreatPlr = nil
    end

    if State.isEvading and evadeState.reason == "KillLogThreat" then
        if os.clock() < evadeState.killLogUntil then
            State.setDoing("Evading KillLog Threat", "Evade")
            return true
        end
        evadeState.reason = nil
        State.isEvading = false
    end

    local hpPct = State.getHpPercent()
    local lowHpThresh = tonumber(Config.get("surv_low_hp_pct")) or 35
    local criticalBackstop = hpPct <= math.min(25, lowHpThresh)
    local btStepDownOwnsHp = Config.get("tr_enabled") == true
        and Config.get("tr_bt_hp_retreat") == true
        and State.activeTrainStat == "BT"
        and (not criticalBackstop)
    local combatOwnsHp = Config.get("cb_hp_retreat_enabled") == true
        and (State.isCombatEngaged == true
            or State.isCombatRetreating == true
            or Config.get("cb_enabled") == true
            or Config.get("cb_hunt_index_enabled") == true
            or State.isDumbbellMobSync == true)
        and (not criticalBackstop)
    if Config.get("surv_low_hp_evade") == true
        and not State.isQuestTalking
        and (not currentDeathTrainActive or (criticalBackstop and Config.get("tr_bt_hp_retreat") == true))
        and not btStepDownOwnsHp
        and not combatOwnsHp
        and evadeState.reason ~= "KillLogThreat"
    then
        local safeTrainRelease = Config.get("cb_hp_retreat_enabled") == true
            and Config.get("cb_hp_retreat_mode") == "Safe Train (No-Dmg)"
        if not State.isEvading and (hpPct <= lowHpThresh or criticalBackstop) then
            if criticalBackstop and (getLiveBTChainTier() > 0 or appliedChainIdx > 0 or (State.getCharacter() and State.getCharacter():FindFirstChild("BTWeight") ~= nil)) then
                TrainService.applyBodyChainNow(0, "emergency")
            end
            evadeState.reason = "LowHP"
            evadeState.lowHpUntil = os.clock() + 12.0
            State.isEvading = true
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            State.setDoing("Evading Low HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
            Watcher.recordAction("EVADE", "Low HP evade triggered at " .. tostring(math.floor(hpPct)) .. "%")
            return true
        elseif State.isEvading and evadeState.reason == "LowHP" then
            if safeTrainRelease and hpPct >= math.min(55, math.max(45, lowHpThresh + 15)) then
                evadeState.reason = nil
                evadeState.lowHpUntil = 0
                State.isEvading = false
                Watcher.recordAction("EVADE", "LowHP handoff to Safe Train")
            elseif hpPct >= 90 or os.clock() >= (evadeState.lowHpUntil or 0) then
                evadeState.reason = nil
                evadeState.lowHpUntil = 0
                State.isEvading = false
                if State.lastFarmAnchor and State.lastFarmAnchor.cframe then
                    Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true, allowNativeSkillTp = true })
                end
                Watcher.recordAction("EVADE", "HP recovered, resuming farm")
            else
                State.setDoing("Recovering HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
                return true
            end
        end
    elseif evadeState.reason ~= "KillLogThreat" then
        evadeState.reason = nil
        State.isEvading = false
    end

    if not State.isQuestTalking and stepCrowdAutoHop() then
        return true
    end

    if not State.isQuestTalking and tsState.stepNemesisGuard() then
        return true
    end

    if checkProximityThreat() then
        return true
    end

    if not State.isQuestTalking and checkKillLogThreat() then
        return true
    end

    enforceBloxyStealthGuard()
    tsState.stepAutoGuardSquad()
    tsState.stepPowerSense()
    TrainService.stepAutoMaxSkillLevel()

    local skills = Registry.getUnlockedSkills()
    if Config.get("surv_auto_invis") == true
        and State.isSoulAttacking ~= true
        and State.isCombatEngaged ~= true
        and State.isKillingIntentActive ~= true
    then
        local nowInvis = os.clock()
        if skills.Invisible and (nowInvis - lastInvisAt) >= INVIS_COOLDOWN then
            local char = State.getCharacter()
            if char then
                if not State.isLocalInvisible() then
                    lastInvisAt = nowInvis
                    State.fireRemote({ "Skill_Invisible" })
                elseif (nowInvis - lastInvisRefreshAt) >= INVIS_REFRESH_COOLDOWN
                    and State.isEvading ~= true
                    and State.isCombatRetreating ~= true
                    and TrainService.getAliveInsuranceStatus().defcon ~= 1
                then
                    local invisPower = tonumber(LocalPlayer:GetAttribute("SPTS_Invisible")) or 0
                    local pp = State.getStat("PP")
                    if invisPower > 0 and pp >= (invisPower * 10.0) then
                        local myHrp = State.getHRP()
                        local nearThreat = false
                        if myHrp then
                            for _, plr in ipairs(Players:GetPlayers()) do
                                if plr ~= LocalPlayer
                                    and (not State.isFriendCached(plr, false))
                                    and (not KillLogService.isAllySquadMember(plr))
                                then
                                    local tChar = plr.Character
                                    local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
                                    if tHrp and (tHrp.Position - myHrp.Position).Magnitude <= 650 then
                                        nearThreat = true
                                        break
                                    end
                                end
                            end
                        end
                        if not nearThreat then
                            local reCloakDelay = 1.6
                            lastInvisRefreshAt = nowInvis
                            lastInvisAt = nowInvis - (INVIS_COOLDOWN - reCloakDelay)
                            State.fireRemote({ "Skill_Invisible" })
                            Watcher.recordAction("SURV", "Refreshed stealth power (PP >= 10.0x SPTS_Invisible)")
                        end
                    end
                end
            end
        end
    end

    if Config.get("surv_auto_conceal_aura") == true then
        local nowAura = os.clock()
        if (nowAura - lastAuraCheckAt) >= 2.0 then
            lastAuraCheckAt = nowAura
            tsState.cachedAuraVisible = isAuraCurrentlyVisible()
        end
        if tsState.cachedAuraVisible then
            auraHiddenSince = 0
            if skills.AuraToggle and nowAura >= auraBackoffUntil and (nowAura - lastAuraAt) >= AURA_COOLDOWN then
                lastAuraAt = nowAura
                auraConcealAttempts = auraConcealAttempts + 1
                local stepIdx = math.min(auraConcealAttempts, #AURA_BACKOFF_STEPS)
                local delaySec = AURA_BACKOFF_STEPS[stepIdx]
                auraBackoffUntil = nowAura + delaySec
                State.fireRemote({ "ConcealRevealAura" })
                lastAuraCheckAt = 0
                Watcher.recordAction("SURV", string.format("Concealed visible SPTS aura (backoff %.1fs)", delaySec))
            end
        elseif auraConcealAttempts > 0 then
            if auraHiddenSince == 0 then
                auraHiddenSince = nowAura
            elseif (nowAura - auraHiddenSince) >= AURA_HIDDEN_RESET_SEC then
                auraConcealAttempts = 0
                auraBackoffUntil = 0
                auraHiddenSince = 0
            end
        end
    end

    if Config.get("surv_keep_outside_safezone") == true
        and (not State.isQuestTalking)
        and (not State.isEvading)
        and (not State.isCombatRetreating)
        and (os.clock() - lastExitSafeZoneAt) >= SAFEZONE_EXIT_DEBOUNCE
        and Movement.isInSafeZone()
    then
        lastExitSafeZoneAt = os.clock()
        Movement.tpToOutsideSafeZone()
        Watcher.recordAction("SURV", "Stepped outside SafeZone for Rank/Token ticks")
    end

    return false
end

-- --- Concurrent MS/JF Tick ---
function TrainService.isConcurrentMsJfBlocked()
    if State.activeTrainStat == "PP" then
        return true
    end
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    if char and char:FindFirstChild("Meditate") ~= nil then
        return true
    end
    return false
end

function concurrentMsJfState.refreshNeedFlags(now, force)
    if force ~= true and (concurrentMsJfState.lastQuestNeedCheckAt or 0) > 0 and (now - concurrentMsJfState.lastQuestNeedCheckAt) < 5.0 then
        return
    end
    concurrentMsJfState.lastQuestNeedCheckAt = now
    local msFast = false
    local jfFast = false
    local maxReqMs = 100000000
    local maxReqJf = 100000000
    local okW, weights = pcall(Registry.getLegWeights)
    if okW and type(weights) == "table" then
        for _, w in pairs(weights) do
            if type(w) == "table" then
                maxReqMs = math.max(maxReqMs, tonumber(w.reqMS) or tonumber(w.reqStat) or 0)
                maxReqJf = math.max(maxReqJf, tonumber(w.reqJF) or tonumber(w.reqStat) or 0)
            end
        end
    end
    if (tonumber(State.getStat("MS")) or 0) < maxReqMs then
        msFast = true
    end
    if (tonumber(State.getStat("JF")) or 0) < maxReqJf then
        jfFast = true
    end
    if (not msFast) or (not jfFast) then
        local getters = {
            QuestService.getDailyQuestTargets,
            QuestService.getWeeklyQuestTargets,
            QuestService.getMainQuestTargets,
        }
        for _, fn in ipairs(getters) do
            if type(fn) == "function" then
                local okL, list = pcall(fn)
                if okL and type(list) == "table" then
                    for _, t in ipairs(list) do
                        if type(t) == "table" and t.met ~= true then
                            if t.statCode == "MS" then
                                msFast = true
                            end
                            if t.statCode == "JF" then
                                jfFast = true
                            end
                        end
                    end
                end
            end
        end
    end
    concurrentMsJfState.msNeedsFast = msFast
    concurrentMsJfState.jfNeedsFast = jfFast
    if Config.get("tr_pure_grind_boost") == true or Config.get("tr_ms_jf_smart_pacing") == false then
        concurrentMsJfState.pacingMode = "FAST_FORCED"
    elseif msFast or jfFast then
        concurrentMsJfState.pacingMode = "FAST"
    else
        concurrentMsJfState.pacingMode = "ECO"
    end
end

function TrainService.getConcurrentMsJfPacingInfo()
    return {
        mode = tostring(concurrentMsJfState.pacingMode or "FAST"),
        msNeedsFast = concurrentMsJfState.msNeedsFast == true,
        jfNeedsFast = concurrentMsJfState.jfNeedsFast == true,
        smartPacingEnabled = Config.get("tr_ms_jf_smart_pacing") ~= false,
    }
end

function TrainService.computeConcurrentMsJfInterval(statCode, needsFast)
    local pureBoost = (Config.get("tr_pure_grind_boost") == true)
    local smartEnabled = (Config.get("tr_ms_jf_smart_pacing") ~= false)
    local useFast = pureBoost or (not smartEnabled) or (needsFast == true)
    if useFast then
        return 2.08 + (math.random() * 0.37), 0.35 + (math.random() * 0.45)
    else
        return 6.50 + (math.random() * 2.00), 2.80 + (math.random() * 0.90)
    end
end

function TrainService.stepConcurrentMsJf()
    if Config.get("tr_concurrent_ms_jf") ~= true then
        return
    end
    if State.getStat("MainQuestNo") < 2 then
        return
    end
    if Movement.isInSafeZone() then
        return
    end
    if TrainService.isConcurrentMsJfBlocked() then
        return
    end
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    if Config.get("surv_strict_stealth") == true and Config.get("tr_concurrent_ms_jf_allow_stationary") ~= true then
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        if not hum or not hrp then
            return
        end
        local grounded = hum.FloorMaterial ~= Enum.Material.Air
        local horizVel = Vector3.new(hrp.AssemblyLinearVelocity.X, 0, hrp.AssemblyLinearVelocity.Z).Magnitude
        local movingOrJumping = hum.MoveDirection.Magnitude > 0.05 or horizVel > 1.0 or hum.Jump == true
        if (not grounded) or (not movingOrJumping) then
            return
        end
    end
    local equippedTool = ""
    if char then
        local tool = char:FindFirstChildOfClass("Tool")
        if tool then
            equippedTool = tool.Name
        end
    end
    local modeKey = tostring(State.activeTrainStat or "") .. "|" .. equippedTool
    local now = os.clock()
    if modeKey ~= concurrentMsJfState.modeKey then
        concurrentMsJfState.modeKey = modeKey
        concurrentMsJfState.msZeroStreak = 0
        concurrentMsJfState.jfZeroStreak = 0
        concurrentMsJfState.msBackoffUntil = 0
        concurrentMsJfState.jfBackoffUntil = 0
        concurrentMsJfState.backoffUntil = 0
        concurrentMsJfState.lastMs = State.getStat("MS")
        concurrentMsJfState.lastJf = State.getStat("JF")
        concurrentMsJfState.nextMsAt = 0
        concurrentMsJfState.nextJfAt = 0
    end
    if now < concurrentMsJfState.backoffUntil then
        return
    end
    local doMs = now >= (concurrentMsJfState.nextMsAt or 0) and now >= (concurrentMsJfState.msBackoffUntil or 0)
    local doJf = now >= (concurrentMsJfState.nextJfAt or 0) and now >= (concurrentMsJfState.jfBackoffUntil or 0)
    if not doMs and not doJf then
        return
    end
    concurrentMsJfState.refreshNeedFlags(now, false)
    if doMs then
        local msInterval, staggerDelay = TrainService.computeConcurrentMsJfInterval("MS", concurrentMsJfState.msNeedsFast)
        concurrentMsJfState.nextMsAt = now + msInterval
        if (concurrentMsJfState.nextJfAt or 0) <= now then
            concurrentMsJfState.nextJfAt = now + staggerDelay
            doJf = false
        end
    elseif doJf then
        local jfInterval = select(1, TrainService.computeConcurrentMsJfInterval("JF", concurrentMsJfState.jfNeedsFast))
        concurrentMsJfState.nextJfAt = now + jfInterval
    end
    lastConcurrentMsJfAt = now
    lastMsJfAt = now
    local curMs = State.getStat("MS")
    local curJf = State.getStat("JF")
    if doMs then
        if concurrentMsJfState.lastMs ~= nil then
            if curMs <= concurrentMsJfState.lastMs then
                concurrentMsJfState.msZeroStreak = concurrentMsJfState.msZeroStreak + 1
            else
                concurrentMsJfState.msZeroStreak = 0
            end
        end
        concurrentMsJfState.lastMs = curMs
        if concurrentMsJfState.msZeroStreak >= 5 then
            concurrentMsJfState.msBackoffUntil = now + 30
            concurrentMsJfState.msZeroStreak = 0
            return
        end
    elseif doJf then
        if concurrentMsJfState.lastJf ~= nil then
            if curJf <= concurrentMsJfState.lastJf then
                concurrentMsJfState.jfZeroStreak = concurrentMsJfState.jfZeroStreak + 1
            else
                concurrentMsJfState.jfZeroStreak = 0
            end
        end
        concurrentMsJfState.lastJf = curJf
        if concurrentMsJfState.jfZeroStreak >= 5 then
            concurrentMsJfState.jfBackoffUntil = now + 30
            concurrentMsJfState.jfZeroStreak = 0
            return
        end
    end
    verifyPendingLegWeight()
    ensureDesiredLegWeight(doMs and "MS" or (doJf and "JF" or nil))
    if doMs then
        State.fireRemote({ "Add_MS_Request" })
    elseif doJf then
        State.fireRemote({ "Add_JF_Request" })
    end
end

function TrainService.cleanupIfIdle()
    TrainService.unequipChainIfNeeded()
    TrainService.unequipTrainingLocks()
    if tsState.btFlyManaged then
        local exited = exitRealFly()
        if exited == true or not isGameFlying() then
            tsState.flyTransition = nil
        end
    else
        tsState.flyTransition = nil
    end
    tsState.resolveTargetCache = nil
    tsState.btLadderCache = nil
    State.isBtDamaging = false
    currentDeathTrainActive = false
    resetBtRetreatState()
    btDutyState.state = "OFF"
    btDutyState.baseStepIdx = 0
    btDutyState.wasRetreating = false
    clearBtDutyActiveWindow()
    btDutyState.stepRates = {}
    btDutyState.currentStepLabel = "None"
    State.activeBtStepLabel = "None"
    btDutyState.nextStepLabel = "None"
    btDutyState.selfHealStepLabel = "None"
    btDutyState.nextStepMinReqBT = 0
    btDutyState.sameChainOscActive = false
    btDutyState.sameChainOscCount = 0
    btDutyState.sameChainStepKey = nil
    btDutyState.thermal = {
        windowStartAt = 0,
        windowStartBT = 0,
        lastTickAt = 0,
        stepKey = nil,
        lastNetRate = 0,
        lastDecision = "IDLE",
        lowStreak = 0,
        demoted = {},
    }
    zonePushState.activeInfo = nil
    State.setActiveTrainStats(nil, nil)
end

function TrainService.ensurePostRespawnWalk()
    local alive, char, _, hum = isCharAlive()
    if not alive or not char or not hum then
        return false
    end
    if tsState.respawnWalkedChar == char then
        return false
    end
    tsState.respawnWalkedChar = char
    tsState.respawnWalkUntil = os.clock() + 0.35
    tsState.respawnWalkCount = (tonumber(tsState.respawnWalkCount) or 0) + 1
    task.spawn(function()
        pcall(function()
            if hum and hum.Parent and hum.Health > 0 then
                hum:Move(Vector3.new(1, 0, 0), false)
                task.wait(0.28)
                if hum and hum.Parent and hum.Health > 0 then
                    hum:Move(Vector3.new(0, 0, 0), false)
                end
            end
        end)
    end)
    return true
end

function TrainService.getRespawnWalkCount()
    return tonumber(tsState.respawnWalkCount) or 0
end

-- --- Main Step ---
function TrainService.step()
    TrainService.ensurePostRespawnWalk()
    if Config.get("tr_enabled") ~= true then
        TrainService.cleanupIfIdle()
        return
    end
    local stat, reason = TrainService.resolveTargetStat()
    if not stat then
        TrainService.cleanupIfIdle()
        if reason == "quest_mob" then
            State.setDoing("Quest requires Mob Kills", "Combat")
        elseif reason == "quest_ready" then
            State.setDoing("Quest #1 Ready (Talk to Sath)", "Quest")
        else
            State.setDoing("Target Queue Complete", "Idle")
        end
        return
    end

    ensureDesiredLegWeight(stat)

    local longTermStat = nil
    if reason == "priority_daily" or reason == "priority_weekly" or reason == "priority_sprint" then
        local ltStat, isRealQuest = QuestService.getUnderlyingLongTermStat()
        if isRealQuest == true then
            longTermStat = ltStat
        end
    end

    if stat == "FS" then
        State.setActiveTrainStats("FS", nil, reason, longTermStat)
        trainFS()
    elseif stat == "BT" then
        local dualStat = trainBT()
        State.setActiveTrainStats("BT", dualStat, reason, longTermStat)
    elseif stat == "PP" then
        State.setActiveTrainStats("PP", nil, reason, longTermStat)
        trainPP()
    elseif stat == "MS" or stat == "JF" then
        State.setActiveTrainStats(stat, nil, reason, longTermStat)
        trainMSorJF(stat)
    else
        State.setActiveTrainStats(nil, nil, nil, nil)
    end
end

function TrainService.destroy()
    if tsState.warnConn then
        pcall(function()
            tsState.warnConn:Disconnect()
        end)
        tsState.warnConn = nil
    end
    if tsState.hopInitFailedConn then
        pcall(function()
            tsState.hopInitFailedConn:Disconnect()
        end)
        tsState.hopInitFailedConn = nil
    end
    if tsState.staffAddedConn then
        pcall(function()
            tsState.staffAddedConn:Disconnect()
        end)
        tsState.staffAddedConn = nil
    end
    Movement.setAirborneFlySyncHandler(nil)
    Movement.setTempWeightHandler(nil)
    tsState.flySyncManaged = false
    tsState.lastSyncedFlyVal = nil
    tsState.staffRetryAt = {}
    tsState.activeHopCandidates = nil
    tsState.activeHopIndex = 0
    tsState.activeHopCreatedAt = 0
    tsState.activeHopIsCrowd = false
    tsState.activeHopFallbackAttempted = false
    tsState.activeHopFallbackJobId = ""
    tsState.activeHopFallbackUntil = 0
    tsState.crowdOverSince = 0
    isHopping = false
    hopShieldUntil = 0
    State.isHopShieldActive = false
    tsState.lastWeightFireAt = 0
    tsState.rejoinBlockSuppressedCount = 0
    lastConcurrentMsJfAt = 0
    concurrentMsJfState.lastQuestNeedCheckAt = 0
    concurrentMsJfState.msZeroStreak = 0
    concurrentMsJfState.jfZeroStreak = 0
    concurrentMsJfState.msBackoffUntil = 0
    concurrentMsJfState.jfBackoffUntil = 0
    concurrentMsJfState.msNeedsFast = true
    concurrentMsJfState.jfNeedsFast = true
    concurrentMsJfState.pacingMode = "FAST"
    rejoinBlockerInstalled = false
    cachedResetTimerConn = nil
    lastAuraCheckAt = 0
    tsState.cachedAuraVisible = false
    tsState.flyTransition = nil
    tsState.resolveTargetCache = nil
    tsState.btLadderCache = nil
    tsState.lastPowerSenseScanAt = 0
    notifier = nil
    toggleSyncFn = nil
    farmZoneSidestepHandler = nil
    zonePushState.provider = nil
    zonePushState.activeInfo = nil
    if tsState.btFlyManaged then exitRealFly() end
    State.isBtDamaging = false
    currentDeathTrainActive = false
    resetBtRetreatState()
    btDutyState.state = "OFF"
    btDutyState.baseStepIdx = 0
    btDutyState.wasRetreating = false
    clearBtDutyActiveWindow()
    btDutyState.stepRates = {}
    btDutyState.currentStepLabel = "None"
    State.activeBtStepLabel = "None"
    btDutyState.nextStepLabel = "None"
    btDutyState.selfHealStepLabel = "None"
    btDutyState.nextStepMinReqBT = 0
    btDutyState.sameChainOscActive = false
    btDutyState.sameChainOscCount = 0
    btDutyState.sameChainStepKey = nil
    btDutyState.thermal = {
        windowStartAt = 0,
        windowStartBT = 0,
        lastTickAt = 0,
        stepKey = nil,
        lastNetRate = 0,
        lastDecision = "IDLE",
        lowStreak = 0,
        demoted = {},
    }
    badServerState.yieldMem.sessionStartAt = 0
    badServerState.yieldMem.sessionStartShards = 0
    badServerState.yieldMem.sessionStartKills = 0
    badServerState.yieldMem.sessionStartGrief = 0
    badServerState.yieldMem.sessionStartDodges = 0
    badServerState.yieldMem.combatActiveSec = 0
    badServerState.yieldMem.trainActiveSec = 0
    badServerState.yieldMem.lastModeTickAt = 0
    badServerState.yieldMem.lastFlushAt = 0
    badServerState.yieldMem.saveInFlight = false
    tsState.unknownHopTimestamps = {}
    tsState.unknownHopCircuitUntil = 0
    tsState.brainSvc = nil
    tsState.lastNemesisHopAt = 0
    tsState.lastNemesisSnapshot = nil
    proxDodgeUntil = 0
    State.isProxDodgeActive = false
    proxWaitStartedAt = 0
    proxLoopCount = 0
    proxLoopWindowStart = 0
    tsState.proxLastThreatPlr = nil
    staffCache = {}
    staffPending = {}
    tsState.adminAlertedUserIds = {}
    tsState.nextInputPingAt = 0
    lastInputPingAt = 0
    tsState.lastFlyAttemptAt = 0
    tsState.lastFlyExitAt = 0
    lastInvisRefreshAt = 0
    tsState.lastF2pGuardApplied = nil
    tsState.respawnWalkedChar = nil
    tsState.respawnWalkUntil = 0
    tsState.lastKeyLockLogAt = 0
    tsState.lastUpdateNoticeAt = 0
    gearState.chainUnequippedAt = 0
    v7State.weekendPivotActive = false
    v7State.skillLvl = {
        lastFireAt = 0,
        attempts = {},
        lastLv = {},
        stale = {},
        backoffUntil = {},
        pendingLog = {},
        cachePath = "GenesisHub/cache/skill_lvl_caps.json",
        cacheLoaded = false,
        saveInFlight = false,
        caps = {},
    }
    State.setActiveTrainStats(nil, nil, nil, nil)
end

return TrainService
