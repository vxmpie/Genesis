-- --- Services ---
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local ServerHopService = require("services/server_hop_service")
local TrainGearLock = require("services/train_gear_lock")
local SurvivalService = require("services/survival_service")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local REMOTE_MS_JF_COOLDOWN = 2.05
local BT_WARP_LOG_COOLDOWN = 90.0

-- --- Module ---
local TrainService = {}

local notifier = nil
local toggleSyncFn = nil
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
local currentDeathTrainActive = false
local btRetreatActive = false
local btDeepRetreat = false
local btEmergencyRetreat = false
local btTier1EnteredAt = 0
local btTier1EntryHpPct = 100
local btTier2EnteredAt = 0
local btTier2EntryHpPct = 100
local zonePushState = {
    provider = nil,
    activeInfo = nil,
}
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


-- --- BT Duty Cycle & Thermal Governor ---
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
        lastTrainBtTickAt = 0,
        pausedSec = 0,
        retreatCount90 = 0,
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
        btDutyState.thermal.lastTrainBtTickAt = 0
        btDutyState.thermal.pausedSec = 0
        btDutyState.thermal.retreatCount90 = 0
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
        btDutyState.thermal.pausedSec = 0
        btDutyState.thermal.retreatCount90 = 0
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
        btDutyState.thermal.lastTrainBtTickAt = 0
        btDutyState.thermal.pausedSec = 0
        btDutyState.thermal.retreatCount90 = 0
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
            btDutyState.thermal.retreatCount90 = (tonumber(btDutyState.thermal.retreatCount90) or 0) + 1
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
            local hrpSample = State.getHRP()
            local arrivedSample = prevStep.area ~= nil
                and prevStep.area.part ~= nil
                and hrpSample ~= nil
                and Movement.isInsideBox(hrpSample.Position, prevStep.area.part, -0.5)
            local chainReadySample = (tonumber(prevStep.chainIdx) or 0) <= 0
                or (TrainGearLock.getLiveBTChainTier() == prevStep.chainIdx)
            if arrivedSample and chainReadySample then
                if btDutyState.activeStepKey ~= prevKey or btDutyState.activeWindowStartAt <= 0 then
                    btDutyState.activeStepKey = prevKey
                    btDutyState.activeWindowStartAt = nowClock
                    btDutyState.activeWindowStartBT = bt
                    btDutyState.baselineSampleUntil = nowClock + 15.0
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
            else
                btDutyState.activeStepKey = prevKey
                btDutyState.activeWindowStartAt = 0
                btDutyState.activeWindowStartBT = bt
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
                    btDutyState.activeWindowStartAt = 0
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
                or (State.isRollingPack == true)
            if (th.lastTrainBtTickAt or 0) > 0 and th.windowStartAt > 0 then
                local tickGap = nowClock - th.lastTrainBtTickAt
                if tickGap > 2.0 then
                    th.pausedSec = (tonumber(th.pausedSec) or 0) + tickGap
                    th.lastTickAt = nowClock
                end
            end
            th.lastTrainBtTickAt = nowClock
            if thermalPaused then
                if (th.lastTickAt or 0) > 0 and th.windowStartAt > 0 then
                    th.pausedSec = (tonumber(th.pausedSec) or 0) + math.max(0, nowClock - th.lastTickAt)
                end
                th.lastTickAt = nowClock
            elseif th.stepKey ~= baseKey or th.windowStartAt <= 0 then
                th.stepKey = baseKey
                th.windowStartAt = nowClock
                th.windowStartBT = bt
                th.lastTickAt = nowClock
                th.pausedSec = 0
                th.retreatCount90 = 0
                th.lowStreak = 0
            else
                th.lastTickAt = nowClock
                local thElapsed = math.max(0, (nowClock - th.windowStartAt) - (tonumber(th.pausedSec) or 0))
                if thElapsed >= 90.0 then
                    local netRate90 = (bt - th.windowStartBT) / math.max(1.0, thElapsed)
                    th.lastNetRate = netRate90
                    btDutyState.stepRates[baseKey] = math.max(0, netRate90)
                    local prevStep = ladder[bestStepIdx - 1]
                    local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
                    local prevNetRate = tonumber(btDutyState.stepRates[prevKey]) or 0
                    local retreats90 = tonumber(th.retreatCount90) or 0
                    if prevNetRate <= 0 and (btDutyState.sameChainOscActive == true or retreats90 >= 1) and btDutyState.baselineSampleKey ~= prevKey then
                        btDutyState.baselineSampleKey = prevKey
                        btDutyState.baselineSampleUntil = nowClock + 15.0
                        btDutyState.activeStepKey = prevKey
                        btDutyState.activeWindowStartAt = 0
                        btDutyState.activeWindowStartBT = bt
                        btDutyState.state = "BASELINE-SAMPLE"
                        th.lastDecision = "BASELINE-SAMPLE"
                        th.windowStartAt = 0
                        th.windowStartBT = 0
                        th.pausedSec = 0
                        th.retreatCount90 = 0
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
                            th.pausedSec = 0
                            th.retreatCount90 = 0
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
                            th.pausedSec = 0
                            th.retreatCount90 = 0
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

-- --- Fly & Notification Helpers ---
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


tsState.syncAirborneFly = function(active)
    local want = active == true
    local edgeChanged = (tsState.lastSyncedFlyVal ~= want)
    if want then
        local skills = Registry.getUnlockedSkills()
        if skills.Fly == true and TrainGearLock.getLiveBTChainTier() == 0 and TrainGearLock.getAppliedChainIdx() <= 0 and not isGameFlying() then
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


-- --- Sub-Module Context Binding & Facade Re-Exports ---
local subCtx = {
    tsState = tsState,
    v7State = v7State,
    notify = notify,
    syncToggle = function(key, val)
        if type(toggleSyncFn) == "function" then
            pcall(toggleSyncFn, key, val)
        end
    end,
    isDeathTrainActive = function()
        return currentDeathTrainActive == true
    end,
    resetBtRetreatState = resetBtRetreatState,
    resolveTargetStat = function()
        return TrainService.resolveTargetStat()
    end,
    hop = ServerHopService,
    gear = TrainGearLock,
    survival = SurvivalService,
}
ServerHopService.bind(subCtx)
TrainGearLock.bind(subCtx)
SurvivalService.bind(subCtx)

TrainService.getWeightCapStatus = TrainGearLock.getWeightCapStatus
TrainService.equipToolNow = TrainGearLock.equipToolNow
TrainService.unequipTrainingLocks = TrainGearLock.unequipTrainingLocks
TrainService.resetWeightSessionCap = TrainGearLock.resetWeightSessionCap
TrainService.ensureWarnWatcher = TrainGearLock.ensureWarnWatcher
TrainService.applyLegWeightNow = TrainGearLock.applyLegWeightNow
TrainService.getChainDumbbellStatus = TrainGearLock.getChainDumbbellStatus
TrainService.applyDumbbellNow = TrainGearLock.applyDumbbellNow
TrainService.unequipDumbbellIfNeeded = TrainGearLock.unequipDumbbellIfNeeded
TrainService.unequipDumbbellSoft = TrainGearLock.unequipDumbbellSoft
TrainService.applyBodyChainNow = TrainGearLock.applyBodyChainNow
TrainService.unequipChainIfNeeded = TrainGearLock.unequipChainIfNeeded
TrainService.ensureCombatDumbbellNonBlocking = TrainGearLock.ensureCombatDumbbellNonBlocking
TrainService.hasUnlockedDumbbell = TrainGearLock.hasUnlockedDumbbell
TrainService.stepAutoMaxSkillLevel = TrainGearLock.stepAutoMaxSkillLevel
TrainService.shouldDumbbellFarmMobs = TrainGearLock.shouldDumbbellFarmMobs
TrainService.shouldCombatDumbbellFallback = TrainGearLock.shouldCombatDumbbellFallback
TrainService.pulseDumbbellLift = TrainGearLock.pulseDumbbellLift
TrainService.stepPrecisionDumbbellHeartbeat = TrainGearLock.stepPrecisionDumbbellHeartbeat

TrainService.computeServerCandidateScore = ServerHopService.computeServerCandidateScore
TrainService.computeHighPopServerScore = ServerHopService.computeHighPopServerScore
TrainService.getServerYieldMemorySummary = ServerHopService.getServerYieldMemorySummary
TrainService.getPrivateServerInfo = ServerHopService.getPrivateServerInfo
TrainService.activatePrivateFortress = ServerHopService.activatePrivateFortress
TrainService.getHighPopPoolSize = ServerHopService.getHighPopPoolSize
TrainService.clearHighPopPoolCache = ServerHopService.clearHighPopPoolCache
TrainService.markServerVillainOutcome = ServerHopService.markServerVillainOutcome
TrainService.getRecentHopStreakCount = ServerHopService.getRecentHopStreakCount
TrainService.triggerServerHop = ServerHopService.triggerServerHop

TrainService.requestImmediateRecloak = SurvivalService.requestImmediateRecloak
TrainService.hasDeadlyApexInServer = SurvivalService.hasDeadlyApexInServer
TrainService.stepRepPredatorShield = SurvivalService.stepRepPredatorShield
TrainService.setProxDodgeHold = SurvivalService.setProxDodgeHold
TrainService.setFarmZoneSidestepHandler = SurvivalService.setFarmZoneSidestepHandler
TrainService.panicSafeZone = SurvivalService.panicSafeZone
TrainService.classifyPlayerThreat = SurvivalService.classifyPlayerThreat
TrainService.getAliveInsuranceStatus = SurvivalService.getAliveInsuranceStatus
TrainService.evaluateNemesisRisk = SurvivalService.evaluateNemesisRisk
TrainService.getNemesisGuardStatus = SurvivalService.getNemesisGuardStatus
TrainService.stepBootAndNotices = SurvivalService.stepBootAndNotices
TrainService.applyOptimalGameSettings = SurvivalService.applyOptimalGameSettings
TrainService.syncOptimalGameSettingsIfNeeded = SurvivalService.syncOptimalGameSettingsIfNeeded
TrainService.applySilencePopupSettings = SurvivalService.applySilencePopupSettings
TrainService.inspectCharacterAuras = SurvivalService.inspectCharacterAuras
TrainService.toggleConcealAuraNow = SurvivalService.toggleConcealAuraNow
TrainService.applyF2pGiftGuard = SurvivalService.applyF2pGiftGuard
TrainService.syncF2pGiftGuard = SurvivalService.syncF2pGiftGuard
TrainService.getGuardianAutopilotStatus = SurvivalService.getGuardianAutopilotStatus
TrainService.stepSurvival = SurvivalService.stepSurvival
TrainService.ensurePostRespawnWalk = SurvivalService.ensurePostRespawnWalk
TrainService.getRespawnWalkCount = SurvivalService.getRespawnWalkCount

-- --- BT Retreat & Weekend Telemetry ---
function TrainService.getBtRetreatState()
    return {
        active = btRetreatActive,
        deep = btDeepRetreat,
        emergency = btEmergencyRetreat,
        appliedChainIdx = TrainGearLock.getAppliedChainIdx(),
        liveChainTier = TrainGearLock.getLiveBTChainTier(),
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


-- --- Target Stat Resolver ---
local function resolveMainQuestStat()
    if State.isDataDesynced() then
        return nil
    end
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
        "%s|%s|%s|%s|%s|%s|%s",
        mode,
        tostring(Config.get("tr_enabled") == true),
        tostring(Config.get("tr_stat") or "FS"),
        tostring(Config.get("tr_fallback_stat") or "BT"),
        tostring(Config.get("tr_auto_snipe_breakpoint") == true),
        tostring(State.isEvading == true),
        tostring(State.isRepQuestDetour == true)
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
    if State.isRepQuestDetour == true then
        local qBuckets = {
            { enabled = Config.get("q_auto_daily") ~= false, list = QuestService.getDailyQuestTargets() },
            { enabled = Config.get("q_auto_weekly") ~= false, list = QuestService.getWeeklyQuestTargets() },
        }
        for _, bucket in ipairs(qBuckets) do
            if bucket.enabled and type(bucket.list) == "table" then
                for _, row in ipairs(bucket.list) do
                    if type(row) == "table" and row.eligible == true and row.met ~= true and row.kind ~= "alive" then
                        local keyLow = string.lower(tostring(row.questKey or row.name or ""))
                        local isIgnored = string.find(keyLow, "alive", 1, true) ~= nil
                            or string.find(keyLow, "playtime", 1, true) ~= nil
                            or string.find(keyLow, "pvp", 1, true) ~= nil
                            or string.find(keyLow, "killplayer", 1, true) ~= nil
                            or string.find(keyLow, "reputation", 1, true) ~= nil
                        if not isIgnored then
                            if (row.kind == "extra" or row.isPeriodicMob == true) and Config.get("q_auto_periodic_mob") ~= false then
                                zonePushState.activeInfo = nil
                                tsState.breakpointSnipe = nil
                                return nil, "quest_mob"
                            elseif row.kind == "stat" and type(row.statCode) == "string" and #row.statCode > 0 then
                                zonePushState.activeInfo = nil
                                tsState.breakpointSnipe = nil
                                return row.statCode, "rep_quest_detour"
                            end
                        end
                    end
                end
            end
        end
    end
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
        TrainService.syncActiveTrainMetadata("FS", nil)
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
    local aliveDefcon = (TrainService.getAliveInsuranceStatus().defcon == 1) and 1 or 2
    if aliveDefcon == 1 then
        btMode = "Safe AFK"
    end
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
        local liveTier = TrainGearLock.getLiveBTChainTier()
        if desiredTier > 0 and desiredTier == liveTier and forceUnequipForDeepRetreat ~= true then
            return true
        end
        local hrp = State.getHRP()
        local inside = hrp and Movement.isInsideBox(hrp.Position, targetArea.part, -0.5)
        if (not inside) and (liveTier > 0 or TrainGearLock.getAppliedChainIdx() > 0) then
            if forceUnequipForDeepRetreat == true then
                return TrainService.applyBodyChainNow(0, "emergency") == true
            end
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
            TrainService.applyBodyChainNow(0, isDeepRetreat == true and "emergency" or true)
        end
        return true
    end

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("BT")
        if Config.get("tr_auto_chain") == true and #chains > 0 and TrainGearLock.findTool("BTWeight") ~= nil then
            local bestChainGive = -1
            for _, ch in ipairs(chains) do
                local reqBt = math.max(ch.reqStat or 0, ch.areaStartBT or 0)
                if bt >= reqBt and mq >= (tonumber(ch.reqMainQuest) or 0) then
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
        local autoChainReady = (Config.get("tr_auto_chain") == true and #chains > 0 and TrainGearLock.findTool("BTWeight") ~= nil)
        local ladderCacheKey = string.format("%d|%d|%d|%s|%d|%.2f|%s", btLogBucket, mq, maxChainId, tostring(btMode), #verifiedAreas, safetyMult, autoChainReady and "1" or "0")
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
                    if mq >= (tonumber(ch.reqMainQuest) or 0) then
                        local reqMulti = tonumber(ch.reqMulti) or 0
                        local areaStart = tonumber(ch.areaStartBT) or 0
                        local baseReq = (reqMulti > 0) and reqMulti or ((areaStart > 0) and areaStart or (tonumber(ch.reqStat) or 0))
                        local minBaseReq = (areaStart > 0) and areaStart or baseReq
                        local reqGrowth = tonumber(ch.reqGrowth) or 2.65
                        local chGive = math.max(1, tonumber(ch.give) or 1)
                        local giveGrowth = tonumber(ch.giveGrowth) or 2
                        for vIdx, area in ipairs(verifiedAreas) do
                            local stepExp = Registry.getBtChainStepExponent(area, vIdx)
                            local minReqBT = minBaseReq * (reqGrowth ^ stepExp)
                            local safeReqBT = baseReq * (reqGrowth ^ stepExp)
                            table.insert(ladder, {
                                chainIdx = ch.id,
                                areaIdx = vIdx,
                                area = area,
                                minReqBT = minReqBT,
                                safeReqBT = safeReqBT,
                                reqBT = (btMode == "Death-Train") and minReqBT or safeReqBT,
                                give = chGive * (giveGrowth ^ stepExp),
                                isDeath = (btMode == "Death-Train" and bt < safeReqBT),
                            })
                        end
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
            and not ((Config.get("tr_dual_bt_fs") == true or Config.get("tr_pure_grind_boost") == true) and TrainGearLock.findTool("Fist Training2") ~= nil)
            and (Config.get("tr_dual_bt_pp_fly") == true)
            and (TrainGearLock.findTool("Meditate") ~= nil)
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
                    local sDmg = s.area and (tonumber(s.area.damage) or 0) or 0
                    local sSafeReq = tonumber(s.safeReqBT) or math.huge
                    if sDmg <= 0 or bt >= sSafeReq then
                        return s
                    end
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
                    if (os.clock() - btTier1EnteredAt) >= 1.5 and hpPct < (btTier1EntryHpPct + 1.0) then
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
                        local chainSafeOk = (tonumber(cand.chainIdx) or 0) <= 0
                            or (cand.safeReqBT ~= nil and bt >= (tonumber(cand.safeReqBT) or math.huge))
                        local safeReq = tonumber(cand.safeReqBT or cand.reqBT) or 0
                        if chainSafeOk and (not cand.isDeath) and bt >= safeReq and (cDmg <= 0 or bt >= (cDmg * 10)) then
                            return cand
                        end
                    end
                end
                return nil
            end
            local function retreatToSafeBasePool(tierLabel)
                local okUnequip = true
                local rChar = State.getCharacter()
                if TrainGearLock.getLiveBTChainTier() > 0 or TrainGearLock.getAppliedChainIdx() > 0 or (rChar and rChar:FindFirstChild("BTWeight") ~= nil) then
                    okUnequip = TrainService.applyBodyChainNow(0, "emergency") == true
                end
                rChar = State.getCharacter()
                local rHum = State.getHumanoid()
                local stillHoldingTool = (rChar and rChar:FindFirstChild("BTWeight") ~= nil)
                if (not okUnequip) or stillHoldingTool then
                    local firedFallback = State.fireRemote({ "BTWeight_Request", 0 }, { priority = true }) == true
                    if rHum then
                        pcall(rHum.UnequipTools, rHum)
                    end
                    if firedFallback and TrainGearLock.getLiveBTChainTier() == 0 then
                        TrainGearLock.setAppliedChainIdx(0)
                    end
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
            elseif (TrainGearLock.getLiveBTChainTier() > 0 or TrainGearLock.getAppliedChainIdx() > 0) and Config.get("tr_auto_chain") == true then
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
                and TrainGearLock.getLiveBTChainTier() == 0
                and TrainGearLock.findTool("Fist Training2") ~= nil
            then
                local db = TrainGearLock.pickBestDumbbell()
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
            elseif Config.get("tr_dual_bt_pp_fly") == true and TrainGearLock.findTool("Meditate") ~= nil then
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
    TrainGearLock.verifyPendingLegWeight()
    local bestWeight = TrainGearLock.pickBestLegWeight(statKey)
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight, {
            needMS = statKey == "MS",
            needJF = statKey == "JF",
        })
    end
    local method = tostring(Config.get("tr_ms_jf_method") or "Remote")
    local usePadCfg = Config.get("tr_ms_jf_use_afk_pad")
    local wantAfkPad = (method == "Gym AFK Pad" or method == "AFK Gym Pad" or method == "Gym AFK")
        or (method ~= "Remote" and usePadCfg == true)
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
            local msInterval = select(1, TrainService.computeConcurrentMsJfInterval("MS", true))
            concurrentMsJfState.nextMsAt = now + msInterval
        else
            State.fireRemote({ "Add_JF_Request" })
            local jfInterval = select(1, TrainService.computeConcurrentMsJfInterval("JF", true))
            concurrentMsJfState.nextJfAt = now + jfInterval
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
    local longTermStat = State.longTermTrainStat
    if reason == "priority_daily" or reason == "priority_weekly" or reason == "priority_sprint" then
        local ltStat, isRealQuest = QuestService.getUnderlyingLongTermStat()
        if isRealQuest == true then
            longTermStat = ltStat
        end
    end
    if (not stat) or reason == "quest_mob" then
        stat = tostring(Config.get("tr_fallback_stat") or "BT")
    end

    if stat == "PP" then
        State.setActiveTrainStats("PP", nil, "safe_regen", longTermStat)
        trainPP()
        return true, "Safe Train PP"
    elseif stat == "FS" then
        State.setActiveTrainStats("FS", nil, "safe_regen", longTermStat)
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
            State.setActiveTrainStats("BT", dual, "safe_regen", longTermStat)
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
            State.setActiveTrainStats("PP", nil, "safe_regen", longTermStat)
            trainPP()
            return true, "Safe Train PP"
        end
        State.setActiveTrainStats("FS", nil, "safe_regen", longTermStat)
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
        TrainGearLock.ensureDesiredLegWeight(stat)
        State.setActiveTrainStats(stat, nil, "safe_regen", longTermStat)
        State.setDoing("Safe Regen MS/JF", "Train " .. stat)
        return true, "Safe Train MS/JF"
    end

    return false, "fallback_safezone"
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
        local nearAfkPad = false
        if statCode == "MS"
            and tostring(Config.get("tr_ms_jf_method") or "Remote") ~= "Remote"
            and Config.get("tr_ms_jf_use_afk_pad") ~= false
        then
            local okPads, pads = pcall(Registry.getAfkPads, "MS")
            local hrp = State.getHRP()
            if okPads and type(pads) == "table" and hrp then
                for _, pad in ipairs(pads) do
                    if pad and pad.Position and (hrp.Position - pad.Position).Magnitude <= 14 then
                        nearAfkPad = true
                        break
                    end
                end
            end
        end
        if nearAfkPad then
            return 1.52 + (math.random() * 0.08), 0.15 + (math.random() * 0.15)
        end
        return 2.06 + (math.random() * 0.10), 0.15 + (math.random() * 0.15)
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
    TrainGearLock.verifyPendingLegWeight()
    TrainGearLock.ensureDesiredLegWeight(doMs and "MS" or (doJf and "JF" or nil))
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
        lastTrainBtTickAt = 0,
        pausedSec = 0,
        retreatCount90 = 0,
        stepKey = nil,
        lastNetRate = 0,
        lastDecision = "IDLE",
        lowStreak = 0,
        demoted = {},
    }
    zonePushState.activeInfo = nil
    State.setActiveTrainStats(nil, nil)
end


-- --- Main Step ---
function TrainService.step()
    TrainService.ensurePostRespawnWalk()
    if Config.get("tr_enabled") ~= true and State.isRepQuestDetour ~= true then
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

    if TrainGearLock.getLiveBTChainTier() <= 0 then
        TrainGearLock.ensureDesiredLegWeight(stat)
    end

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
    ServerHopService.destroy()
    TrainGearLock.destroy()
    SurvivalService.destroy()
    Movement.setAirborneFlySyncHandler(nil)
    tsState.flySyncManaged = false
    tsState.lastSyncedFlyVal = nil
    lastConcurrentMsJfAt = 0
    concurrentMsJfState.lastQuestNeedCheckAt = 0
    concurrentMsJfState.msZeroStreak = 0
    concurrentMsJfState.jfZeroStreak = 0
    concurrentMsJfState.msBackoffUntil = 0
    concurrentMsJfState.jfBackoffUntil = 0
    concurrentMsJfState.msNeedsFast = true
    concurrentMsJfState.jfNeedsFast = true
    concurrentMsJfState.pacingMode = "FAST"
    tsState.flyTransition = nil
    tsState.resolveTargetCache = nil
    tsState.btLadderCache = nil
    notifier = nil
    toggleSyncFn = nil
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
        lastTrainBtTickAt = 0,
        pausedSec = 0,
        retreatCount90 = 0,
        stepKey = nil,
        lastNetRate = 0,
        lastDecision = "IDLE",
        lowStreak = 0,
        demoted = {},
    }
    tsState.brainSvc = nil
    tsState.lastFlyAttemptAt = 0
    tsState.lastFlyExitAt = 0
    v7State.weekendPivotActive = false
    State.setActiveTrainStats(nil, nil, nil, nil)
end

return TrainService
