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
    zeroStreak = 0,
    backoffUntil = 0,
    modeKey = "",
}
local lastRespawnFireAt = 0
local lastThreatAlertAt = 0
local lastThreatEvadeAt = 0
local lastThreatHopAt = 0
local lastIntroSkipAt = 0
local lastRestartClaimAt = 0
local lastHopAt = 0
local isHopping = false
local hopShieldUntil = 0
local hopScanCooldownUntil = 0
local crowdOverSince = 0
local lastRespawnAt = 0
local activeHopCandidates = nil
local activeHopIndex = 0
local hopInitFailedConn = nil
local proxDodgeUntil = 0
local proxWaitStartedAt = 0
local proxLoopCount = 0
local proxLoopWindowStart = 0
local proxLastThreatPlr = nil
local appliedWeightIdx = -1
local lastWeightFireAt = 0
local appliedChainIdx = -1
local appliedDumbbellIdx = -1
local gearState = {
    lastDumbbellFireAt = 0,
    combatEquipAt = 0,
    chainEquipAt = 0,
    dumbbellEquipAt = 0,
}
local sessionMaxWeightTier = nil
local sessionCapStatLevel = 0
local weightVerifyPending = nil
local rejoinBlockerInstalled = false
local cachedResetTimerConn = nil
local lastAuraCheckAt = 0
local cachedAuraVisible = false
local currentDeathTrainActive = false
local btRetreatActive = false
local btDeepRetreat = false
local btEmergencyRetreat = false
local btTier1EnteredAt = 0
local btTier1EntryHpPct = 100
local btTier2EnteredAt = 0
local btTier2EntryHpPct = 100
local lastWarpLogAt = 0
local lastWarpStatKey = ""
local btWarpSuppressedCount = 0
local BT_WARP_LOG_COOLDOWN = 90.0

local evadeState = {
    reason = nil,
    killLogUntil = 0,
}
local farmZoneSidestepHandler = nil

local function resetBtRetreatState()
    btRetreatActive = false
    btDeepRetreat = false
    btEmergencyRetreat = false
    btTier1EnteredAt = 0
    btTier1EntryHpPct = 100
    btTier2EnteredAt = 0
    btTier2EntryHpPct = 100
end

local btOverclockState = {
    state = "OFF",
    currentStepLabel = "None",
    nextStepLabel = "None",
    probeStartAt = 0,
    probeStartBT = 0,
    probeStartHpPct = 100,
    probeStepKey = nil,
    probeStepIdx = 0,
    probeRetreatAborts = {},
    baselineRatePerSec = 0,
    baselineStepKey = nil,
    baselineStartAt = 0,
    baselineStartBT = 0,
    returnedFromRetreatAt = 0,
    activeWindowStartAt = 0,
    activeWindowStartBT = 0,
    activeStepKey = nil,
    activeStepLabel = "None",
    activeNetRatePerSec = 0,
    activeRetreatCount = 0,
    activeRetreatWindowStartAt = 0,
    wasRetreating = false,
    gatedSteps = {},
    activeStepIdx = 0,
    baseStepIdx = 0,
    lastBtMulti = 0,
    waitReqNeededBT = 0,
    provenStepIdx = 0,
    provenStepKey = nil,
    provenRatePerSec = 0,
    provenStepRates = {},
    provenStableSinceAt = 0,
    lastClimbProbeAt = 0,
    selfHealStepIdx = 0,
    selfHealStepLabel = "None",
    lastTrainedStepIdx = 0,
}

local function resetProvenToBase(bestStepIdx, baseKey)
    btOverclockState.provenStepIdx = bestStepIdx
    btOverclockState.provenStepKey = baseKey
    btOverclockState.provenRatePerSec = 0
    btOverclockState.provenStableSinceAt = 0
    btOverclockState.lastClimbProbeAt = 0
    btOverclockState.selfHealStepIdx = bestStepIdx or 0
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

local function clearBtOverclockActiveWindow()
    btOverclockState.activeWindowStartAt = 0
    btOverclockState.activeWindowStartBT = 0
    btOverclockState.activeStepKey = nil
    btOverclockState.activeStepLabel = "None"
    btOverclockState.activeRetreatCount = 0
    btOverclockState.activeRetreatWindowStartAt = 0
end

local function evaluateBtOverclockDutyCycle(nowClock, bt, btBucket, ladder, bestStepIdx)
    if btOverclockState.state ~= "ACTIVE" or btOverclockState.activeWindowStartAt <= 0 or not btOverclockState.activeStepKey then
        return false
    end
    local windowElapsed = math.max(0, nowClock - btOverclockState.activeWindowStartAt)
    if windowElapsed >= 1.0 then
        btOverclockState.activeNetRatePerSec = (bt - btOverclockState.activeWindowStartBT) / windowElapsed
    end
    local retreatBurst = (btOverclockState.activeRetreatCount >= 2)
        and (btOverclockState.activeRetreatWindowStartAt > 0)
        and ((nowClock - btOverclockState.activeRetreatWindowStartAt) <= 120.0)
    if windowElapsed < 60.0 and not retreatBurst then
        return false
    end
    local safeElapsed = math.max(1.0, windowElapsed)
    local netRate = (bt - btOverclockState.activeWindowStartBT) / safeElapsed
    btOverclockState.activeNetRatePerSec = netRate
    local baseRate = tonumber(btOverclockState.baselineRatePerSec) or 0
    local floorRate = baseRate
    local activeIdx = tonumber(btOverclockState.activeStepIdx) or 0
    local baseIdx = tonumber(btOverclockState.baseStepIdx) or tonumber(bestStepIdx) or 0
    if type(ladder) == "table" and activeIdx > baseIdx then
        for idx = baseIdx, activeIdx - 1 do
            local st = ladder[idx]
            if st then
                local prevStepKey = string.format("%d:%d", st.chainIdx, st.areaIdx)
                local prevRate = tonumber(btOverclockState.provenStepRates and btOverclockState.provenStepRates[prevStepKey]) or 0
                if prevRate > floorRate then
                    floorRate = prevRate
                end
            end
        end
    end
    if floorRate > 0 and netRate < (floorRate * 1.03) then
        local gatedKey = btOverclockState.activeStepKey
        local gatedLabel = tostring(btOverclockState.activeStepLabel or gatedKey)
        btOverclockState.gatedSteps[gatedKey] = {
            btAtGate = bt,
            btBucket = btBucket,
            unlockMult = 1.15,
        }
        btOverclockState.probeStepKey = nil
        btOverclockState.state = "GATE-LOCKED"
        clearBtOverclockActiveWindow()
        Watcher.recordAction(
            "BT_OVERCLOCK",
            string.format(
                "Step %s duty-cycle gated (net=%s/s < floor*1.03=%s/s, retreats=%d), falling back",
                gatedLabel,
                State.formatNumber(netRate),
                State.formatNumber(floorRate * 1.03),
                btOverclockState.activeRetreatCount
            )
        )
        return true
    end
    if windowElapsed >= 60.0 then
        btOverclockState.activeWindowStartAt = nowClock
        btOverclockState.activeWindowStartBT = bt
        btOverclockState.activeRetreatCount = 0
        btOverclockState.activeRetreatWindowStartAt = 0
    end
    return false
end

local function stepDownProvenFromGate(ladder, bestStepIdx, bestChainIdx, baseKey, bt, nowClock)
    local curProven = tonumber(btOverclockState.provenStepIdx) or bestStepIdx
    for idx = curProven - 1, bestStepIdx + 1, -1 do
        local st = ladder[idx]
        if st and (st.chainIdx == bestChainIdx or (st.chainIdx == bestChainIdx + 1 and st.areaIdx == 1)) then
            local sKey = string.format("%d:%d", st.chainIdx, st.areaIdx)
            local gated = btOverclockState.gatedSteps[sKey]
            local unlockMult = (gated and tonumber(gated.unlockMult)) or 1.15
            if (not gated) or (bt >= gated.btAtGate * unlockMult) then
                btOverclockState.provenStepIdx = idx
                btOverclockState.provenStepKey = sKey
                btOverclockState.provenRatePerSec = tonumber(btOverclockState.provenStepRates[sKey])
                    or tonumber(btOverclockState.baselineRatePerSec)
                    or 0
                btOverclockState.provenStableSinceAt = nowClock
                btOverclockState.activeStepIdx = idx
                btOverclockState.state = "ACTIVE"
                btOverclockState.activeWindowStartAt = nowClock
                btOverclockState.activeWindowStartBT = bt
                btOverclockState.activeStepKey = sKey
                btOverclockState.activeStepLabel = formatBtStepLabel(st)
                btOverclockState.activeRetreatCount = 0
                btOverclockState.activeRetreatWindowStartAt = 0
                return idx
            end
        end
    end
    resetProvenToBase(bestStepIdx, baseKey)
    btOverclockState.activeStepIdx = bestStepIdx
    btOverclockState.state = "GATE-LOCKED"
    clearBtOverclockActiveWindow()
    return bestStepIdx
end

local function resolveBtOverclockStep(ladder, bestStepIdx, bestChainIdx, bt, btMode, isRetreating)
    if bestStepIdx <= 0 or not ladder[bestStepIdx] then
        btOverclockState.state = "OFF"
        btOverclockState.probeStepKey = nil
        btOverclockState.probeStepIdx = 0
        btOverclockState.wasRetreating = false
        clearBtOverclockActiveWindow()
        btOverclockState.provenStepRates = {}
        resetProvenToBase(0, nil)
        btOverclockState.currentStepLabel = "None"
        btOverclockState.nextStepLabel = "None"
        return bestStepIdx
    end

    local overclockEnabled = (btMode == "Death-Train")
        and (Config.get("tr_bt_chain_overclock") == true)
        and (Config.get("tr_zone_mode") ~= "Manual")
    local overclockSteps = math.clamp(math.floor(tonumber(Config.get("tr_bt_chain_overclock_steps")) or 4), 0, 6)
    local btBucket = math.floor(math.log10(math.max(1, bt)) * 4)
    local baseStep = ladder[bestStepIdx]
    local baseKey = string.format("%d:%d", baseStep.chainIdx, baseStep.areaIdx)
    local nowClock = os.clock()

    if btOverclockState.baseStepIdx ~= bestStepIdx then
        btOverclockState.baselineStartAt = 0
        btOverclockState.baselineStepKey = nil
        btOverclockState.baselineRatePerSec = 0
        if btOverclockState.state == "ACTIVE"
            and btOverclockState.provenStepIdx >= bestStepIdx
            and ladder[btOverclockState.provenStepIdx] ~= nil then
            btOverclockState.selfHealStepIdx = math.max(tonumber(btOverclockState.selfHealStepIdx) or 0, bestStepIdx)
            btOverclockState.baseStepIdx = bestStepIdx
        else
            btOverclockState.probeStepKey = nil
            btOverclockState.probeStepIdx = 0
            clearBtOverclockActiveWindow()
            btOverclockState.provenStepRates = {}
            resetProvenToBase(bestStepIdx, baseKey)
        end
    end

    local curBtMulti = tonumber(State.getMultiplier("BT")) or 0
    if curBtMulti > 0 and (btOverclockState.lastBtMulti or 0) > 0 and curBtMulti > btOverclockState.lastBtMulti then
        btOverclockState.gatedSteps = {}
        btOverclockState.probeRetreatAborts = {}
        btOverclockState.baselineStartAt = 0
        btOverclockState.baselineStepKey = nil
        btOverclockState.baselineRatePerSec = 0
        btOverclockState.probeStepKey = nil
        btOverclockState.probeStepIdx = 0
        clearBtOverclockActiveWindow()
        btOverclockState.provenStepRates = {}
        resetProvenToBase(bestStepIdx, baseKey)
    end
    if curBtMulti > 0 then
        btOverclockState.lastBtMulti = curBtMulti
    end

    if (not overclockEnabled) or overclockSteps <= 0 or bestChainIdx <= 0 then
        btOverclockState.probeStepKey = nil
        btOverclockState.probeStepIdx = 0
        clearBtOverclockActiveWindow()
        resetProvenToBase(bestStepIdx, baseKey)
        btOverclockState.state = "OFF"
        btOverclockState.waitReqNeededBT = 0
        btOverclockState.activeStepIdx = bestStepIdx
        btOverclockState.baseStepIdx = bestStepIdx
        btOverclockState.currentStepLabel = formatBtStepLabel(baseStep)
        btOverclockState.nextStepLabel = formatBtStepLabel(ladder[bestStepIdx + 1])
        return bestStepIdx
    end

    if btOverclockState.provenStepIdx < bestStepIdx or not ladder[btOverclockState.provenStepIdx] then
        resetProvenToBase(bestStepIdx, baseKey)
    end

    if isRetreating then
        if not btOverclockState.wasRetreating then
            btOverclockState.wasRetreating = true
            if btOverclockState.state == "ACTIVE" or btOverclockState.activeStepKey == baseKey then
                if btOverclockState.activeRetreatWindowStartAt == 0 or (nowClock - btOverclockState.activeRetreatWindowStartAt) > 120.0 then
                    btOverclockState.activeRetreatWindowStartAt = nowClock
                    btOverclockState.activeRetreatCount = 1
                else
                    btOverclockState.activeRetreatCount = btOverclockState.activeRetreatCount + 1
                end
            end
        end
        if btOverclockState.state == "PROBING" then
            local pKey = btOverclockState.probeStepKey
            if pKey then
                local probeElapsed = math.max(1.0, nowClock - (btOverclockState.probeStartAt or nowClock))
                local deltaBT = bt - (btOverclockState.probeStartBT or bt)
                local probeRate = deltaBT / probeElapsed
                local hpPct = State.getHpPercent()
                local hpDrop = (btOverclockState.probeStartHpPct or 100) - hpPct
                local emergPct = tonumber(Config.get("tr_bt_hp_emergency_pct")) or 15
                local provenRate = tonumber(btOverclockState.provenRatePerSec) or 0
                if deltaBT <= 0 or probeRate < (provenRate * 1.05) or hpPct <= emergPct then
                    local gatedLabel = formatBtStepLabel(ladder[btOverclockState.probeStepIdx])
                    if gatedLabel == "None" then
                        gatedLabel = tostring(btOverclockState.currentStepLabel or pKey)
                    end
                    btOverclockState.gatedSteps[pKey] = {
                        btAtGate = bt,
                        btBucket = btBucket,
                        unlockMult = (hpPct <= emergPct) and 1.30 or 1.15,
                    }
                    btOverclockState.probeStepKey = nil
                    btOverclockState.probeStepIdx = 0
                    clearBtOverclockActiveWindow()
                    btOverclockState.state = (btOverclockState.provenStepIdx > bestStepIdx) and "ACTIVE" or "GATE-LOCKED"
                    btOverclockState.activeStepIdx = btOverclockState.provenStepIdx
                    Watcher.recordAction(
                        "BT_OVERCLOCK",
                        string.format(
                            "Step %s probe-aborted, gating (dBT=%s, rate=%s/s, dHP=%.1f%%, hp=%.1f%%)",
                            gatedLabel,
                            State.formatNumber(deltaBT),
                            State.formatNumber(probeRate),
                            hpDrop,
                            hpPct
                        )
                    )
                else
                    local promotedIdx = btOverclockState.probeStepIdx
                    local promotedLabel = formatBtStepLabel(ladder[promotedIdx])
                    btOverclockState.provenStepIdx = promotedIdx
                    btOverclockState.provenStepKey = pKey
                    btOverclockState.provenRatePerSec = probeRate
                    btOverclockState.provenStepRates[pKey] = probeRate
                    btOverclockState.provenStableSinceAt = nowClock
                    btOverclockState.state = "ACTIVE"
                    btOverclockState.activeStepIdx = promotedIdx
                    btOverclockState.activeStepKey = pKey
                    btOverclockState.activeStepLabel = promotedLabel
                    btOverclockState.activeWindowStartAt = btOverclockState.probeStartAt
                    btOverclockState.activeWindowStartBT = btOverclockState.probeStartBT
                    btOverclockState.activeRetreatCount = 1
                    btOverclockState.activeRetreatWindowStartAt = nowClock
                    btOverclockState.probeStepKey = nil
                    btOverclockState.probeStepIdx = 0
                    Watcher.recordAction(
                        "BT_OVERCLOCK",
                        string.format(
                            "Death-Train promoted %s (%s/s, dHP=%.1f%%) -> healing at floor",
                            promotedLabel,
                            State.formatNumber(probeRate),
                            hpDrop
                        )
                    )
                end
            else
                btOverclockState.probeStepKey = nil
                btOverclockState.probeStepIdx = 0
                btOverclockState.state = (btOverclockState.provenStepIdx > bestStepIdx) and "ACTIVE" or "BASELINING"
            end
        elseif btOverclockState.state == "ACTIVE" then
            if evaluateBtOverclockDutyCycle(nowClock, bt, btBucket, ladder, bestStepIdx) then
                stepDownProvenFromGate(ladder, bestStepIdx, bestChainIdx, baseKey, bt, nowClock)
            end
        elseif btOverclockState.activeStepKey == baseKey and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
            local retreatBurst = (btOverclockState.activeRetreatCount >= 2)
                and (btOverclockState.activeRetreatWindowStartAt > 0)
                and ((nowClock - btOverclockState.activeRetreatWindowStartAt) <= 120.0)
            local winElapsed = (btOverclockState.activeWindowStartAt > 0) and (nowClock - btOverclockState.activeWindowStartAt) or 0
            if retreatBurst and winElapsed >= 10.0 then
                local netRate = (bt - btOverclockState.activeWindowStartBT) / math.max(1.0, winElapsed)
                local prevStep = ladder[bestStepIdx - 1]
                local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
                local prevRate = tonumber(btOverclockState.provenStepRates and btOverclockState.provenStepRates[prevKey]) or 0
                if netRate <= 0 or (prevRate > 0 and netRate < (prevRate * 1.03)) then
                    btOverclockState.gatedSteps[baseKey] = {
                        btAtGate = bt,
                        btBucket = btBucket,
                        unlockMult = 1.15,
                    }
                    clearBtOverclockActiveWindow()
                    Watcher.recordAction(
                        "BT_OVERCLOCK",
                        string.format(
                            "Step %s duty-cycle gated (net=%s/s, retreats=%d), stepping down -1 to %s",
                            formatBtStepLabel(baseStep),
                            State.formatNumber(netRate),
                            btOverclockState.activeRetreatCount,
                            formatBtStepLabel(prevStep)
                        )
                    )
                end
            end
        end
        local baseGated = btOverclockState.gatedSteps[baseKey]
        if baseGated and bt >= baseGated.btAtGate * (tonumber(baseGated.unlockMult) or 1.15) then
            btOverclockState.gatedSteps[baseKey] = nil
            baseGated = nil
        end
        if baseGated and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
            local downIdx = bestStepIdx - 1
            btOverclockState.selfHealStepIdx = downIdx
            btOverclockState.selfHealStepLabel = formatBtStepLabel(ladder[downIdx])
            btOverclockState.currentStepLabel = formatBtStepLabel(ladder[downIdx])
            btOverclockState.nextStepLabel = formatBtStepLabel(baseStep)
            btOverclockState.state = "GATE-LOCKED"
            return downIdx
        end
        local floorIdx = math.clamp(math.max(bestStepIdx, tonumber(btOverclockState.selfHealStepIdx) or bestStepIdx), 1, #ladder)
        btOverclockState.selfHealStepIdx = floorIdx
        btOverclockState.selfHealStepLabel = formatBtStepLabel(ladder[floorIdx])
        btOverclockState.currentStepLabel = formatBtStepLabel(baseStep)
        btOverclockState.nextStepLabel = formatBtStepLabel(ladder[bestStepIdx + 1])
        return bestStepIdx
    end
    if btOverclockState.wasRetreating then
        btOverclockState.wasRetreating = false
        btOverclockState.returnedFromRetreatAt = nowClock
        if btOverclockState.provenStepIdx == bestStepIdx then
            btOverclockState.baselineStartAt = nowClock
            btOverclockState.baselineStartBT = bt
            btOverclockState.baselineRatePerSec = 0
            btOverclockState.provenRatePerSec = 0
        else
            btOverclockState.provenStableSinceAt = nowClock
        end
    end

    local provenIdx = math.max(bestStepIdx, btOverclockState.provenStepIdx)
    local sinceRetreatReturn = nowClock - (btOverclockState.returnedFromRetreatAt or 0)
    if provenIdx == bestStepIdx then
        if btOverclockState.baselineStepKey ~= baseKey or btOverclockState.baselineStartAt <= 0 then
            btOverclockState.baselineStepKey = baseKey
            btOverclockState.baselineStartAt = nowClock
            btOverclockState.baselineStartBT = bt
            btOverclockState.baselineRatePerSec = 0
            btOverclockState.provenRatePerSec = 0
        elseif sinceRetreatReturn >= 4.0 and (nowClock - btOverclockState.baselineStartAt) >= 10.0 then
            local dBase = bt - btOverclockState.baselineStartBT
            if dBase > 0 then
                local bRate = dBase / (nowClock - btOverclockState.baselineStartAt)
                btOverclockState.baselineRatePerSec = bRate
                btOverclockState.provenRatePerSec = bRate
                btOverclockState.provenStepRates[baseKey] = bRate
            end
        end
    end

    local baselineElapsed = (btOverclockState.baselineStepKey == baseKey and btOverclockState.baselineStartAt > 0)
        and (nowClock - btOverclockState.baselineStartAt)
        or 0
    local baselineReady = (btOverclockState.baselineStepKey == baseKey)
        and (sinceRetreatReturn >= 4.0)
        and (baselineElapsed >= 10.0)
        and (btOverclockState.baselineRatePerSec > 0)
        and (btOverclockState.provenRatePerSec > 0)

    local nextClimbIdx = nil
    local nextClimbKey = nil
    local anyEligibleHigher = false
    local anyUnlockedHigher = false
    local anyGatedHigher = false
    local nextLockedMinReq = nil

    local sameChainBlocked = false
    local scannedCount = 0
    for idx = bestStepIdx + 1, #ladder do
        local st = ladder[idx]
        local isSameChainHigher = (st.chainIdx == bestChainIdx)
        local isNextChainEntry = (st.chainIdx == bestChainIdx + 1)
            and (st.areaIdx == 1)
            and ((tonumber(st.give) or 0) > (tonumber(baseStep.give) or 0))
        if (isSameChainHigher and not sameChainBlocked) or isNextChainEntry then
            scannedCount = scannedCount + 1
            if idx > provenIdx then
                anyEligibleHigher = true
                local minReq = tonumber(st.minReqBT) or tonumber(st.reqBT) or 0
                local unlocked = (bt >= minReq)
                if unlocked then
                    anyUnlockedHigher = true
                    local sKey = string.format("%d:%d", st.chainIdx, st.areaIdx)
                    local gated = btOverclockState.gatedSteps[sKey]
                    local unlockMult = (gated and tonumber(gated.unlockMult)) or 1.15
                    if gated and bt >= gated.btAtGate * unlockMult then
                        btOverclockState.gatedSteps[sKey] = nil
                        btOverclockState.probeRetreatAborts[sKey] = nil
                        gated = nil
                    end
                    if gated then
                        anyGatedHigher = true
                        if isSameChainHigher then
                            sameChainBlocked = true
                        end
                    elseif not nextClimbIdx then
                        nextClimbIdx = idx
                        nextClimbKey = sKey
                    end
                else
                    if (not nextLockedMinReq) or minReq < nextLockedMinReq then
                        nextLockedMinReq = minReq
                    end
                end
            end
            if scannedCount >= overclockSteps then
                break
            end
        end
    end

    local chosenIdx = provenIdx
    if btOverclockState.state == "PROBING" and btOverclockState.probeStepKey and btOverclockState.probeStepIdx > provenIdx and ladder[btOverclockState.probeStepIdx] then
        btOverclockState.waitReqNeededBT = 0
        chosenIdx = btOverclockState.probeStepIdx
        local chosenStep = ladder[chosenIdx]
        local chosenKey = btOverclockState.probeStepKey
        if (nowClock - btOverclockState.probeStartAt) >= 7.0 then
            local elapsed = math.max(1.0, nowClock - btOverclockState.probeStartAt)
            local deltaBT = bt - btOverclockState.probeStartBT
            local probeRate = deltaBT / elapsed
            local provenRate = tonumber(btOverclockState.provenRatePerSec) or 0
            if deltaBT <= 0 or (provenRate > 0 and probeRate < (provenRate * 1.03)) then
                btOverclockState.gatedSteps[chosenKey] = {
                    btAtGate = bt,
                    btBucket = btBucket,
                    unlockMult = 1.15,
                }
                btOverclockState.probeStepKey = nil
                btOverclockState.probeStepIdx = 0
                btOverclockState.lastClimbProbeAt = nowClock
                clearBtOverclockActiveWindow()
                chosenIdx = provenIdx
                btOverclockState.state = (provenIdx > bestStepIdx) and "ACTIVE" or "GATE-LOCKED"
                local reasonStr = (deltaBT <= 0)
                    and string.format("server-gated (dBT=%s)", State.formatNumber(deltaBT))
                    or string.format("slower than proven (%s/s < %s/s)", State.formatNumber(probeRate), State.formatNumber(provenRate * 1.03))
                Watcher.recordAction(
                    "BT_OVERCLOCK",
                    string.format("Step %s %s, falling back", formatBtStepLabel(chosenStep), reasonStr)
                )
            else
                btOverclockState.provenStepIdx = chosenIdx
                btOverclockState.provenStepKey = chosenKey
                btOverclockState.provenRatePerSec = probeRate
                btOverclockState.provenStepRates[chosenKey] = probeRate
                btOverclockState.provenStableSinceAt = nowClock
                btOverclockState.lastClimbProbeAt = nowClock
                btOverclockState.probeStepKey = nil
                btOverclockState.probeStepIdx = 0
                btOverclockState.state = "ACTIVE"
                btOverclockState.activeWindowStartAt = nowClock
                btOverclockState.activeWindowStartBT = bt
                btOverclockState.activeStepKey = chosenKey
                btOverclockState.activeStepLabel = formatBtStepLabel(chosenStep)
                btOverclockState.activeNetRatePerSec = probeRate
                btOverclockState.activeRetreatCount = 0
                btOverclockState.activeRetreatWindowStartAt = 0
                Watcher.recordAction(
                    "BT_OVERCLOCK",
                    string.format("Climbed +1 to %s (%s/s >= %s/s)", formatBtStepLabel(chosenStep), State.formatNumber(probeRate), State.formatNumber(provenRate * 1.03))
                )
            end
        end
    elseif provenIdx > bestStepIdx then
        btOverclockState.waitReqNeededBT = 0
        chosenIdx = provenIdx
        local provenStep = ladder[provenIdx]
        local provenKey = string.format("%d:%d", provenStep.chainIdx, provenStep.areaIdx)
        btOverclockState.state = "ACTIVE"
        if btOverclockState.activeStepKey ~= provenKey or btOverclockState.activeWindowStartAt <= 0 then
            btOverclockState.activeWindowStartAt = nowClock
            btOverclockState.activeWindowStartBT = bt
            btOverclockState.activeStepKey = provenKey
            btOverclockState.activeStepLabel = formatBtStepLabel(provenStep)
            btOverclockState.activeRetreatCount = 0
            btOverclockState.activeRetreatWindowStartAt = 0
        elseif evaluateBtOverclockDutyCycle(nowClock, bt, btBucket, ladder, bestStepIdx) then
            chosenIdx = stepDownProvenFromGate(ladder, bestStepIdx, bestChainIdx, baseKey, bt, nowClock)
        else
            local stableElapsed = (btOverclockState.provenStableSinceAt > 0) and (nowClock - btOverclockState.provenStableSinceAt) or 0
            local hpPct = State.getHpPercent()
            local curFloor = tonumber(btOverclockState.selfHealStepIdx) or bestStepIdx
            if provenIdx > curFloor and btOverclockState.activeRetreatCount == 0 and stableElapsed >= 10.0 and hpPct >= 92 then
                btOverclockState.selfHealStepIdx = provenIdx
                Watcher.recordAction(
                    "BT_OVERCLOCK",
                    "Self-heal floor promoted to " .. formatBtStepLabel(ladder[provenIdx])
                )
            end
            if nextClimbIdx and ladder[nextClimbIdx] and btOverclockState.activeRetreatCount == 0 and stableElapsed >= 12.0 and hpPct >= 92 then
                chosenIdx = nextClimbIdx
                btOverclockState.probeStepIdx = nextClimbIdx
                btOverclockState.probeStepKey = nextClimbKey
                btOverclockState.probeStartAt = nowClock
                btOverclockState.probeStartBT = bt
                btOverclockState.probeStartHpPct = hpPct
                btOverclockState.state = "PROBING"
                clearBtOverclockActiveWindow()
            end
        end
    else
        btOverclockState.probeStepKey = nil
        btOverclockState.probeStepIdx = 0
        local baseGated = btOverclockState.gatedSteps[baseKey]
        if baseGated and bt >= baseGated.btAtGate * (tonumber(baseGated.unlockMult) or 1.15) then
            btOverclockState.gatedSteps[baseKey] = nil
            baseGated = nil
        end
        if baseGated and bestStepIdx > 1 and ladder[bestStepIdx - 1] then
            clearBtOverclockActiveWindow()
            chosenIdx = bestStepIdx - 1
            local prevStep = ladder[chosenIdx]
            local prevKey = string.format("%d:%d", prevStep.chainIdx, prevStep.areaIdx)
            if btOverclockState.baselineStepKey == prevKey and btOverclockState.baselineStartAt > 0 and (nowClock - btOverclockState.baselineStartAt) >= 10.0 then
                local dPrev = bt - (btOverclockState.baselineStartBT or bt)
                if dPrev > 0 then
                    btOverclockState.provenStepRates[prevKey] = dPrev / (nowClock - btOverclockState.baselineStartAt)
                end
            elseif btOverclockState.baselineStepKey ~= prevKey or btOverclockState.baselineStartAt <= 0 then
                btOverclockState.baselineStepKey = prevKey
                btOverclockState.baselineStartAt = nowClock
                btOverclockState.baselineStartBT = bt
            end
            btOverclockState.state = "GATE-LOCKED"
            btOverclockState.waitReqNeededBT = 0
            btOverclockState.selfHealStepIdx = chosenIdx
            btOverclockState.selfHealStepLabel = formatBtStepLabel(prevStep)
            btOverclockState.lastTrainedStepIdx = chosenIdx
            btOverclockState.activeStepIdx = chosenIdx
            btOverclockState.baseStepIdx = bestStepIdx
            btOverclockState.currentStepLabel = formatBtStepLabel(prevStep)
            btOverclockState.nextStepLabel = formatBtStepLabel(baseStep)
            return chosenIdx
        end
        if nextClimbIdx and ladder[nextClimbIdx] then
            clearBtOverclockActiveWindow()
            btOverclockState.waitReqNeededBT = 0
            if baselineReady then
                local hpPct = State.getHpPercent()
                if hpPct < 92 then
                    chosenIdx = bestStepIdx
                    btOverclockState.state = "WAITING_HP"
                else
                    chosenIdx = nextClimbIdx
                    btOverclockState.probeStepIdx = nextClimbIdx
                    btOverclockState.probeStepKey = nextClimbKey
                    btOverclockState.probeStartAt = nowClock
                    btOverclockState.probeStartBT = bt
                    btOverclockState.probeStartHpPct = hpPct
                    btOverclockState.state = "PROBING"
                end
            else
                chosenIdx = bestStepIdx
                btOverclockState.state = "BASELINING"
            end
        elseif anyEligibleHigher then
            if btOverclockState.activeStepKey ~= baseKey or btOverclockState.activeWindowStartAt <= 0 then
                btOverclockState.activeWindowStartAt = nowClock
                btOverclockState.activeWindowStartBT = bt
                btOverclockState.activeStepKey = baseKey
                btOverclockState.activeStepLabel = formatBtStepLabel(baseStep)
                btOverclockState.activeRetreatCount = 0
                btOverclockState.activeRetreatWindowStartAt = 0
            end
            if not anyUnlockedHigher then
                btOverclockState.state = "WAIT-REQ"
                btOverclockState.waitReqNeededBT = nextLockedMinReq or 0
            elseif anyGatedHigher then
                btOverclockState.state = "GATE-LOCKED"
                btOverclockState.waitReqNeededBT = 0
            else
                btOverclockState.state = "BASELINING"
                btOverclockState.waitReqNeededBT = 0
            end
        else
            if btOverclockState.activeStepKey ~= baseKey or btOverclockState.activeWindowStartAt <= 0 then
                btOverclockState.activeWindowStartAt = nowClock
                btOverclockState.activeWindowStartBT = bt
                btOverclockState.activeStepKey = baseKey
                btOverclockState.activeStepLabel = formatBtStepLabel(baseStep)
                btOverclockState.activeRetreatCount = 0
                btOverclockState.activeRetreatWindowStartAt = 0
            end
            btOverclockState.state = "OFF"
            btOverclockState.waitReqNeededBT = 0
        end
    end

    local floorIdx = math.clamp(math.max(bestStepIdx, tonumber(btOverclockState.selfHealStepIdx) or bestStepIdx), 1, #ladder)
    btOverclockState.selfHealStepIdx = floorIdx
    btOverclockState.selfHealStepLabel = formatBtStepLabel(ladder[floorIdx])
    btOverclockState.lastTrainedStepIdx = chosenIdx
    btOverclockState.activeStepIdx = chosenIdx
    btOverclockState.baseStepIdx = bestStepIdx
    btOverclockState.currentStepLabel = formatBtStepLabel(ladder[chosenIdx])
    btOverclockState.nextStepLabel = formatBtStepLabel(ladder[chosenIdx + 1])
    return chosenIdx
end
local wasDead = false
local warnConn = nil
local lastFlyAttemptAt = 0
local lastFlyExitAt = 0
local lastDumbbellLiftAt = 0
local lastSptsTimerResetAt = 0
local lastRejoinBlockLogAt = 0
local btFlyManaged = false
local nextInputPingAt = 0
local lastInputPingAt = 0
local staffCache = {}
local staffPending = {}
local adminAlertedUserIds = {}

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
    if (force == true or btFlyManaged) and isGameFlying() then
        local now = os.clock()
        if (now - lastFlyExitAt) >= 0.50 then
            lastFlyExitAt = now
            local char = State.getCharacter()
            local hum = State.getHumanoid()
            if char and hum then
                if char:FindFirstChild("Meditate") then
                    pcall(function()
                        hum:UnequipTools()
                    end)
                    task.wait(0.08)
                end
                fireJumpRequest()
                task.wait(0.10)
            end
        end
    end
    btFlyManaged = false
end

local function ensureRealFly()
    if isGameFlying() then
        return true
    end
    local now = os.clock()
    if (now - lastFlyAttemptAt) < 1.5 then
        return false
    end
    lastFlyAttemptAt = now

    local char = State.getCharacter()
    local hum = State.getHumanoid()
    local hrp = State.getHRP()
    if not char or not hum then
        return false
    end

    if char:FindFirstChild("Meditate") then
        pcall(function()
            hum:UnequipTools()
        end)
        task.wait(0.08)
    end

    if hrp and hum.FloorMaterial ~= Enum.Material.Air then
        hrp.CFrame = hrp.CFrame + Vector3.new(0, 3, 0)
    end
    pcall(function()
        hum:ChangeState(Enum.HumanoidStateType.Freefall)
    end)
    task.wait(0.06)
    local pg = Players.LocalPlayer and Players.LocalPlayer:FindFirstChild("PlayerGui")
    local tg = pg and pg:FindFirstChild("TouchGui")
    local tcf = tg and tg:FindFirstChild("TouchControlFrame")
    local jumpBtn = tcf and tcf:FindFirstChild("JumpButton")
    if jumpBtn and type(firesignal) == "function" then
        fireJumpRequest()
        task.wait(0.10)
    else
        pcall(function()
            hum.Jump = true
        end)
        fireJumpRequest()
        task.wait(0.15)
        if not isGameFlying() then
            pcall(function()
                hum.Jump = true
            end)
            fireJumpRequest()
            task.wait(0.12)
        end
    end

    if isGameFlying() then
        btFlyManaged = true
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

function TrainService.isDeathTraining()
    return currentDeathTrainActive == true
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
    weightVerifyPending = nil
end

local function stepDownWeight(currentTier, reason)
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
    sessionCapStatLevel = math.min(State.getStat("MS"), State.getStat("JF"))
    weightVerifyPending = nil
    appliedWeightIdx = -1
    lastWeightFireAt = 0
    TrainService.applyLegWeightNow(steppedDown)
    Watcher.recordAction("WEIGHT", string.format("%s -> stepped down to Tier %d", tostring(reason), steppedDown))
end

local function verifyPendingLegWeight()
    if not weightVerifyPending then
        return
    end
    if isLegWeightCheckBlocked() then
        return
    end
    if os.clock() < weightVerifyPending.checkAt then
        return
    end
    local pending = weightVerifyPending
    weightVerifyPending = nil
    local liveWeight, ws, jp = State.getServerMovementStats()
    appliedWeightIdx = liveWeight
    local tooHeavyMS = pending.needMS and ws <= 9
    local tooHeavyJF = pending.needJF and jp <= 9
    if tooHeavyMS or tooHeavyJF then
        local activeTier = liveWeight > 0 and liveWeight or pending.tier
        stepDownWeight(activeTier, string.format("Server WS=%d/JP=%d <= 9", math.floor(ws), math.floor(jp)))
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
        local liveWeight = select(1, State.getServerMovementStats())
        local activeTier = liveWeight > 0 and liveWeight or appliedWeightIdx
        if activeTier > 0 then
            stepDownWeight(activeTier, "WarnTxt 'too heavy'")
        end
    end
end

function TrainService.ensureWarnWatcher()
    if warnConn then
        return
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local warnLbl = sg and sg:FindFirstChild("WarnTxt")
    if warnLbl and warnLbl:IsA("TextLabel") then
        warnConn = warnLbl:GetPropertyChangedSignal("Text"):Connect(function()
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
    if (not forceZeroUnequip) and appliedWeightIdx == target and liveWeight == target then
        return true
    end
    local now = os.clock()
    if liveWeight ~= target and (now - lastWeightFireAt) < WEIGHT_REFIRE_COOLDOWN then
        return false
    end
    local ok = State.fireRemote({ "EquipWeight_Request", target })
    if ok then
        appliedWeightIdx = target
        lastWeightFireAt = now
        if target > 0 and type(verifyOpts) == "table" then
            weightVerifyPending = {
                tier = target,
                checkAt = os.clock() + WEIGHT_VERIFY_DELAY,
                needMS = verifyOpts.needMS == true,
                needJF = verifyOpts.needJF == true,
            }
        else
            weightVerifyPending = nil
        end
        Watcher.recordAction("WEIGHT", "Equipped Leg Weight tier " .. tostring(target))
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

isBodyChainActive = function()
    local char = State.getCharacter()
    return getLiveBTChainTier() > 0 or appliedChainIdx > 0 or (char ~= nil and char:FindFirstChild("BTWeight") ~= nil)
end

local function getLiveDumbbellTier()
    local char = State.getCharacter()
    if (not char) or char:FindFirstChild("Fist Training2") == nil then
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
    return type(data) == "table" and (tonumber(data.EquippedFSWeight or data.FSWeight) or 0) or 0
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
    if dbTier <= 0 and char and char:FindFirstChild("Fist Training2") ~= nil and appliedDumbbellIdx > 0 then
        dbTier = appliedDumbbellIdx
    end
    return string.format(
        "Live Chain: %s | Dumbbell: %s",
        formatGearTier(chainTier, Registry.getBodyChains()),
        formatGearTier(dbTier, Registry.getDumbbells())
    )
end

function TrainService.applyDumbbellNow(idx, force)
    local target = tonumber(idx) or 0
    local alive, char, _, hum = isCharAlive()
    if target > 0 then
        if (not alive) or findTool("Fist Training2") == nil then
            return false
        end
        local now = os.clock()
        local liveTier = getLiveDumbbellTier()
        local hasWeightChild = detectCharacterWeightChild(char, "SPTS_Dumbell_Weight")
            or detectCharacterWeightChild(char, "SPTS_Dumbbell_Weight")
        if appliedDumbbellIdx == target
            and char:FindFirstChild("Fist Training2") ~= nil
            and (liveTier == target or hasWeightChild or (now - gearState.lastDumbbellFireAt) < 5.0)
        then
            hideWeightFrame("FistUpgradeFrame")
            return true
        end
        if (now - State.lastSwapAt) < SWAP_COOLDOWN then
            return false
        end
        if char:FindFirstChild("Fist Training2") == nil then
            TrainService.equipToolNow("Fist Training2")
            gearState.dumbbellEquipAt = now
            return false
        end
        if gearState.dumbbellEquipAt > 0 and (now - gearState.dumbbellEquipAt) < 0.08 then
            return false
        end
        if getLiveDumbbellTier() ~= target then
            local ok = State.fireRemote({ "FistWeight_Request", target })
            if not ok then
                return false
            end
            local tNow = os.clock()
            State.lastSwapAt = tNow
            gearState.lastDumbbellFireAt = tNow
            Watcher.recordAction("DUMBBELL", "Equipped Dumbbell tier " .. tostring(target))
        end
        gearState.dumbbellEquipAt = 0
        appliedDumbbellIdx = target
        hideWeightFrame("FistUpgradeFrame")
        return true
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
        local liveTier = getLiveBTChainTier()
        if char:FindFirstChild("BTWeight") ~= nil and (liveTier == target or (appliedChainIdx == target and liveTier == 0)) then
            appliedChainIdx = target
            hideWeightFrame("BTWeightFrame")
            return true
        end
        local now = os.clock()
        if (now - State.lastSwapAt) < SWAP_COOLDOWN then
            return false
        end
        if char:FindFirstChild("BTWeight") == nil then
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
            State.lastSwapAt = os.clock()
            Watcher.recordAction("CHAIN", "Equipped Body Chain tier " .. tostring(target))
        end
        gearState.chainEquipAt = 0
        appliedChainIdx = target
        hideWeightFrame("BTWeightFrame")
        return true
    end

    local minWait = force and 0.50 or SWAP_COOLDOWN
    if (os.clock() - State.lastSwapAt) < minWait then
        return false
    end
    local liveTier = getLiveBTChainTier()
    local firedOk = true
    if liveTier > 0 or appliedChainIdx > 0 then
        firedOk = State.fireRemote({ "BTWeight_Request", 0 }) == true
        if firedOk then
            State.lastSwapAt = os.clock()
            Watcher.recordAction("CHAIN", "Unequipped Body Chain")
        end
    end
    if char and hum and char:FindFirstChild("BTWeight") ~= nil then
        pcall(hum.UnequipTools, hum)
    end
    if firedOk or liveTier == 0 then
        appliedChainIdx = 0
        gearState.chainEquipAt = 0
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
    local baseRate = tonumber(btOverclockState.baselineRatePerSec) or 0
    local activeNetRate = tonumber(btOverclockState.activeNetRatePerSec) or 0
    local ocStateStr = tostring(btOverclockState.state or "OFF")
    if ocStateStr == "WAIT-REQ" and (tonumber(btOverclockState.waitReqNeededBT) or 0) > 0 then
        ocStateStr = string.format("WAIT-REQ (%s)", State.formatNumber(btOverclockState.waitReqNeededBT))
    end
    local text = string.format(
        "BT Ladder: %s | Next: %s | Overclock: %s | HP/BT: %.2fx",
        tostring(btOverclockState.currentStepLabel or "None"),
        tostring(btOverclockState.nextStepLabel or "None"),
        ocStateStr,
        ratio
    )
    return {
        currentStep = btOverclockState.currentStepLabel or "None",
        nextStep = btOverclockState.nextStepLabel or "None",
        selfHealStep = btOverclockState.selfHealStepLabel or "None",
        overclockState = btOverclockState.state or "OFF",
        baselineRatePerSec = baseRate,
        activeNetRatePerSec = activeNetRate,
        hpBtRatio = ratio,
        text = text,
    }
end

local function pickBestLegWeight()
    if Config.get("tr_auto_weight") ~= true then
        return tonumber(Config.get("tr_manual_weight")) or 0
    end
    TrainService.ensureWarnWatcher()
    local ms = State.getStat("MS")
    local jf = State.getStat("JF")
    local curMin = math.min(ms, jf)

    if sessionMaxWeightTier ~= nil and sessionCapStatLevel > 0 and curMin >= (sessionCapStatLevel * 1.20) then
        sessionMaxWeightTier = nil
        sessionCapStatLevel = 0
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

local function ensureDesiredLegWeight()
    local bestWeight = pickBestLegWeight()
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight, {
            needMS = true,
            needJF = true,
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

function TrainService.equipBestDumbbellForCombat()
    if findTool("Fist Training2") == nil then
        return false
    end
    local db = pickBestDumbbell()
    if db then
        return TrainService.applyDumbbellNow(db.id)
    end
    return TrainService.equipToolNow("Fist Training2")
end

function TrainService.ensureCombatDumbbellNonBlocking()
    local alive, char = isCharAlive()
    if (not alive) or findTool("Fist Training2") == nil then
        return false
    end
    local now = os.clock()
    local tool = char:FindFirstChild("Fist Training2")
    if not tool then
        if TrainService.equipToolNow("Fist Training2") then
            gearState.combatEquipAt = now
        end
        return false
    end
    if (now - gearState.combatEquipAt) >= 0.08 then
        local db = pickBestDumbbell()
        if db then
            local liveTier = getLiveDumbbellTier()
            local hasWeightChild = detectCharacterWeightChild(char, "SPTS_Dumbell_Weight")
                or detectCharacterWeightChild(char, "SPTS_Dumbbell_Weight")
            local trusted = appliedDumbbellIdx == db.id
                and char:FindFirstChild("Fist Training2") ~= nil
                and (liveTier == db.id or hasWeightChild or (now - gearState.lastDumbbellFireAt) < 5.0)
            if (not trusted) and liveTier ~= db.id and (now - State.lastSwapAt) >= SWAP_COOLDOWN then
                local ok = State.fireRemote({ "FistWeight_Request", db.id })
                if ok then
                    State.lastSwapAt = now
                    gearState.lastDumbbellFireAt = now
                    appliedDumbbellIdx = db.id
                    hideWeightFrame("FistUpgradeFrame")
                    Watcher.recordAction("DUMBBELL", "Equipped Dumbbell tier " .. tostring(db.id))
                end
            elseif trusted then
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
        return tostring(Config.get("tr_fallback_stat") or "PP"), "fallback"
    end
    local reqs = Registry.parseMainQuestReqs(q)
    if #reqs == 0 then
        return tostring(Config.get("tr_fallback_stat") or "PP"), "fallback"
    end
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
    return tostring(Config.get("tr_fallback_stat") or "PP"), "quest_ready"
end

function TrainService.resolveTargetStat()
    local mode = tostring(Config.get("tr_mode") or "Single Stat")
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
    elseif mode == "Main Quest Auto" or mode == "Quest Priority Auto" then
        if mode == "Quest Priority Auto" or Config.get("q_follow_priority_in_train") == true then
            local target = QuestService.getNextPrioritizedTarget()
            if target then
                if target.statCode then
                    return target.statCode, "priority_" .. string.lower(tostring(target.questType or "quest"))
                elseif target.kind == "extra" then
                    return nil, "quest_mob"
                end
            end
            if State.getStat("MainQuestNo") == 0 and Config.get("q_auto_main") == true and not State.isDataDesynced() then
                return nil, "quest_ready"
            end
            return tostring(Config.get("tr_fallback_stat") or "PP"), "quest_ready"
        end
        return resolveMainQuestStat()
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

-- --- Next Zone & Rank ETA ---
function TrainService.getNextZoneETA(statKey)
    local s = statKey or select(1, TrainService.resolveTargetStat()) or "PP"
    if s ~= "FS" and s ~= "BT" and s ~= "PP" then
        return string.format("Next %s Zone: N/A (Remote/Gym)", tostring(s))
    end
    local curVal = State.getStat(s)
    local rates = State.getSessionRates()
    local areas = Registry.getTrainingAreas(s)
    local nextArea = nil
    for _, area in ipairs(areas) do
        if area.verified == true and area.reqStat > curVal then
            if (not nextArea) or (area.reqStat < nextArea.reqStat) then
                nextArea = area
            end
        end
    end
    if not nextArea then
        return string.format("Next %s Zone: Max Unlocked", s)
    end
    local eta = State.computeETA(curVal, nextArea.reqStat, rates[s])
    return string.format("Next %s: %s (%s) | ETA: %s", s, nextArea.name or nextArea.label, State.formatNumber(nextArea.reqStat), eta)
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
        local remMin = math.max(0, math.ceil((aliveReq - curAlive) / 60))
        table.insert(parts, remMin <= 0 and "AliveTime Done" or ("Alive ~" .. tostring(remMin) .. "m"))
    end
    return string.format("Next Rank (%s): %s", nextRank.nickname, #parts > 0 and table.concat(parts, " | ") or "Ready")
end

-- --- Training Execution Per Stat ---
local function findManualArea(statKey)
    local perStatKey = "tr_manual_zone_" .. string.lower(statKey)
    local manualName = tostring(Config.get(perStatKey) or "")
    if #manualName == 0 then
        manualName = tostring(Config.get("tr_manual_zone") or "")
    end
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
    local ok = Movement.tpTo(cf, { skyPlatform = useSky })
    if ok then
        State.setCurrentZone(area.label)
        State.setFarmAnchor(cf, statKey, nil, area.label)
        local nowWarp = os.clock()
        if statKey == "BT" and lastWarpStatKey == "BT" and (nowWarp - lastWarpLogAt) < BT_WARP_LOG_COOLDOWN then
            btWarpSuppressedCount = btWarpSuppressedCount + 1
        else
            local suffix = ""
            if statKey == "BT" and btWarpSuppressedCount > 0 then
                suffix = string.format(" (x%d cycles)", btWarpSuppressedCount + 1)
                btWarpSuppressedCount = 0
            elseif statKey ~= "BT" then
                btWarpSuppressedCount = 0
            end
            lastWarpLogAt = nowWarp
            lastWarpStatKey = statKey
            Watcher.recordAction("WARP", string.format("%s -> %s%s", statKey, area.label, suffix))
        end
    end
    return ok
end

function TrainService.warpToTrainingArea(statKey, label)
    for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
        if (area.label == label or area.name == label) and area.part then
            local cf, useSky = Registry.computeSafeStandCFrame(area.part, statKey)
            if cf then
                Movement.tpTo(cf, { skyPlatform = useSky })
                State.setCurrentZone(area.label)
                return true
            end
        end
    end
    return false
end

local function pickLowestUnchainedBTArea(areas)
    local candidates = {}
    for _, area in ipairs(areas) do
        if area.verified == true and area.part then
            table.insert(candidates, area)
        end
    end
    if #candidates == 0 then
        return nil
    end
    table.sort(candidates, function(a, b)
        local ga = tonumber(a.give) or 0
        local gb = tonumber(b.give) or 0
        if ga ~= gb then
            return ga < gb
        end
        return (tonumber(a.reqStat) or 0) < (tonumber(b.reqStat) or 0)
    end)
    return candidates[1]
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
    if reason == "priority_daily" or reason == "priority_weekly" then
        longTermStat = QuestService.getUnderlyingLongTermStat()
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
        if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" then
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch()
            end
            TrainService.ensureCombatDumbbellNonBlocking()
            State.setCurrentZone("Sky Perch (FS Regen)")
            State.setDoing("Dumbbell FS: Sky Perch Regen", "Train FS")
        else
            Movement.tpToSafeZone()
            if State.isDumbbellMobSync == true or TrainService.shouldCombatDumbbellFallback() then
                TrainService.ensureCombatDumbbellNonBlocking()
            end
            State.setCurrentZone("SafeZone (FS Regen)")
            State.setDoing("Dumbbell FS: SafeZone Regen", "Train FS")
        end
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
            Movement.tpToSkyPerch()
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
            return
        end
        local desiredTier = tonumber(targetChainIdx) or 0
        local liveTier = getLiveBTChainTier()
        if desiredTier > 0 and desiredTier == liveTier then
            return
        end
        local hrp = State.getHRP()
        local inside = hrp and Movement.isInsideBox(hrp.Position, targetArea.part, -0.5)
        if (not inside) and (liveTier > 0 or appliedChainIdx > 0) then
            TrainService.applyBodyChainNow(0, true)
        end
    end

    local function applyLadderStep(step, isDeepRetreat)
        ensureChainUnequippedBeforeWarp(step.area, step.chainIdx, isDeepRetreat == true)
        ensureInsideArea(step.area, "BT")
        if step.chainIdx > 0 then
            TrainService.applyBodyChainNow(step.chainIdx)
        else
            TrainService.applyBodyChainNow(0, true)
        end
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

        for vIdx, area in ipairs(verifiedAreas) do
            local safeReq = math.max(area.reqStat, area.damage * safetyMult)
            local deathReq = math.max(area.reqStat, (area.damage > 0) and (area.damage / 10) or area.reqStat)
            local useDeath = (btMode == "Death-Train") and (bt < safeReq)
            table.insert(ladder, {
                chainIdx = 0,
                areaIdx = vIdx,
                area = area,
                reqBT = useDeath and deathReq or safeReq,
                give = tonumber(area.give) or 0,
                isDeath = useDeath,
            })
        end

        if Config.get("tr_auto_chain") == true and #chains > 0 and findTool("BTWeight") ~= nil then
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
                        isDeath = false,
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

        for idx, step in ipairs(ladder) do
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
                local hpPct = (hum.Health / hum.MaxHealth) * 100
                local retreatPct = tonumber(Config.get("tr_bt_hp_retreat_pct")) or 35
                local ocOn = (btMode == "Death-Train")
                    and (Config.get("tr_bt_chain_overclock") == true)
                    and ((tonumber(Config.get("tr_bt_chain_overclock_steps")) or 4) > 0)
                local minHyst = ocOn and 15 or 5
                local returnPct = math.max(retreatPct + minHyst, tonumber(Config.get("tr_bt_hp_return_pct")) or 85)
                if not btRetreatActive and hpPct <= retreatPct then
                    btRetreatActive = true
                elseif btRetreatActive and hpPct >= returnPct then
                    resetBtRetreatState()
                end
            end
        else
            resetBtRetreatState()
        end

        local activeTargetIdx = bestStepIdx
        if #ladder > 0 and bestStepIdx > 0 then
            local chosenIdx = resolveBtOverclockStep(ladder, bestStepIdx, bestChainIdx, bt, btMode, btRetreatActive)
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
            and not (Config.get("tr_dual_bt_fs") == true and findTool("Fist Training2") ~= nil)
            and (Config.get("tr_dual_bt_pp_fly") == true)
            and (findTool("Meditate") ~= nil)
            and (Registry.getUnlockedSkills().Fly == true)
        if not wantDualFlyBT then
            exitRealFly(true)
        end

            if btRetreatActive then
            TrainService.unequipDumbbellIfNeeded(false)
            local hum = State.getHumanoid()
            local hpPct = (hum and hum.MaxHealth > 0) and ((hum.Health / hum.MaxHealth) * 100) or 100
            local retreatPct = tonumber(Config.get("tr_bt_hp_retreat_pct")) or 35
            local deepPct = math.min(retreatPct - 1, tonumber(Config.get("tr_bt_hp_deep_retreat_pct")) or 25)
            local emergPct = math.min(deepPct - 1, tonumber(Config.get("tr_bt_hp_emergency_pct")) or 15)
            if (not btDeepRetreat) and (not btEmergencyRetreat) then
                if btTier1EnteredAt == 0 then
                    btTier1EnteredAt = os.clock()
                    btTier1EntryHpPct = hpPct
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
            local function retreatToSafeBasePool(tierLabel)
                if getLiveBTChainTier() > 0 or appliedChainIdx > 0 then
                    TrainService.applyBodyChainNow(0, true)
                end
                local baseArea = pickHighestSafeUnchainedBTArea(areas, bt)
                if baseArea then
                    ensureInsideArea(baseArea, "BT")
                    State.setDoing(tierLabel .. " (" .. baseArea.label .. ")", "Train BT")
                else
                    if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" then
                        if not Movement.isAtSkyPerch(80) then
                            Movement.tpToSkyPerch()
                        end
                        State.setCurrentZone("Sky Perch (BT Regen)")
                    else
                        Movement.tpToSafeZone()
                        State.setCurrentZone("SafeZone (BT Regen)")
                    end
                    State.setDoing(tierLabel .. " (Safe Regen)", "Train BT")
                end
            end
            local floorIdx = (activeTargetIdx > 0 and #ladder > 0)
                and math.clamp(math.max(activeTargetIdx, tonumber(btOverclockState.selfHealStepIdx) or activeTargetIdx), 1, #ladder)
                or 0
            if hpPct <= emergPct or btEmergencyRetreat then
                btEmergencyRetreat = true
                local emergStep = (floorIdx > 3) and ladder[floorIdx - 3] or nil
                local emergDmg = (emergStep and emergStep.area) and (tonumber(emergStep.area.damage) or 0) or 0
                if emergStep and emergStep.area and (not emergStep.isDeath) and (emergDmg <= 0 or bt >= (emergDmg * 10)) then
                    applyLadderStep(emergStep, true)
                    btOverclockState.currentStepLabel = formatBtStepLabel(emergStep)
                    State.setDoing(
                        string.format("BT Tier-3 Step-Down (%s + Chain #%s)", emergStep.area.label, tostring(emergStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btOverclockState.currentStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Tier-3 Base Regen")
                end
            elseif btDeepRetreat or (hpPct <= deepPct and (tonumber(btOverclockState.lastTrainedStepIdx) or 0) <= math.max(1, floorIdx - 1)) then
                btDeepRetreat = true
                local deepStep
                if floorIdx > bestStepIdx then
                    btOverclockState.selfHealStepIdx = math.max(bestStepIdx, floorIdx - 1)
                    btOverclockState.selfHealStepLabel = formatBtStepLabel(ladder[btOverclockState.selfHealStepIdx])
                    deepStep = (floorIdx > 1) and ladder[floorIdx - 1] or nil
                else
                    deepStep = (floorIdx > 2) and ladder[floorIdx - 2] or nil
                end
                if deepStep and deepStep.area then
                    applyLadderStep(deepStep, true)
                    btOverclockState.currentStepLabel = formatBtStepLabel(deepStep)
                    State.setDoing(
                        string.format("BT Tier-2 Step-Down (%s + Chain #%s)", deepStep.area.label, tostring(deepStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btOverclockState.currentStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Tier-2 Base Pool")
                end
            else
                local retreatStep
                local retreatedFromAboveFloor = (tonumber(btOverclockState.lastTrainedStepIdx) or 0) > floorIdx
                if floorIdx > 0 and (retreatedFromAboveFloor or (floorIdx > bestStepIdx and (tonumber(btOverclockState.lastTrainedStepIdx) or 0) == 0)) then
                    retreatStep = ladder[floorIdx]
                else
                    retreatStep = (floorIdx > 1) and ladder[floorIdx - 1] or nil
                end
                if retreatStep and retreatStep.area then
                    applyLadderStep(retreatStep, false)
                    btOverclockState.currentStepLabel = formatBtStepLabel(retreatStep)
                    State.setDoing(
                        string.format("BT Step-Down (%s + Chain #%s)", retreatStep.area.label, tostring(retreatStep.chainIdx)),
                        "Train BT"
                    )
                else
                    btOverclockState.currentStepLabel = "Safe Regen"
                    retreatToSafeBasePool("BT Base Regen")
                end
            end
        else
            ensureChainUnequippedBeforeWarp(bestArea, bestChainIdx, false)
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
            elseif Config.get("tr_dual_bt_fs") == true and findTool("Fist Training2") ~= nil then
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
            ensureRealFly()
        end
        TrainService.equipToolNow("Meditate")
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
    if method == "Gym AFK" then
        local pads = Registry.getAfkPads(statKey)
        local chosen = pads[1]
        if chosen then
            local hrp = State.getHRP()
            if hrp and (hrp.Position - chosen.Position).Magnitude > 6 then
                Movement.tpTo(CFrame.new(chosen.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false })
            end
            State.setCurrentZone("Gym " .. statKey .. " Pad")
            State.setDoing("Training " .. statKey .. " (Gym AFK)", "Train " .. statKey)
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
        stat = tostring(Config.get("tr_fallback_stat") or "PP")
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
                Movement.tpToSkyPerch()
            else
                Movement.tpToOutsideSafeZone()
            end
        end
        ensureDesiredLegWeight()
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

local function fetchPublicServersPage(cursor)
    local url = string.format(
        "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100%s",
        game.PlaceId,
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
    if hopInitFailedConn then
        return
    end
    local okConn, conn = pcall(function()
        return TeleportService.TeleportInitFailed:Connect(function(_, result, errMsg)
            if not activeHopCandidates or activeHopIndex <= 0 then
                return
            end
            local failedSrv = activeHopCandidates[activeHopIndex]
            if failedSrv and failedSrv.id then
                State.markServerVisited(failedSrv.id)
                Watcher.recordAction("HOP", "Teleport failed (" .. tostring(result) .. "), retrying next")
            end
            if activeHopIndex < math.min(#activeHopCandidates, 4) then
                activeHopIndex = activeHopIndex + 1
                local nextSrv = activeHopCandidates[activeHopIndex]
                if nextSrv and nextSrv.id then
                    State.markServerVisited(nextSrv.id)
                    hopShieldUntil = os.clock() + 14.0
                    _G.GenesisIntentionalTeleportAt = os.clock()
                    pcall(function()
                        TeleportService:TeleportToPlaceInstance(game.PlaceId, nextSrv.id, LocalPlayer)
                    end)
                    return
                end
            end
            activeHopCandidates = nil
            activeHopIndex = 0
            hopShieldUntil = 0
            if errMsg and #errMsg > 0 then
                Watcher.recordAction("HOP", "All hop candidates failed: " .. tostring(errMsg))
            end
        end)
    end)
    if okConn and conn then
        hopInitFailedConn = conn
    end
end

function TrainService.triggerServerHop(reason, opts)
    opts = type(opts) == "table" and opts or {}
    local now = os.clock()
    if isHopping or (now - lastHopAt) < 15 then
        return false
    end
    if opts.isCrowdHop and now < hopScanCooldownUntil then
        return false
    end
    lastHopAt = now
    isHopping = true
    local label = tostring(reason or "Server Hop")
    Watcher.recordAction("HOP", label .. " triggered")
    notify("Server Hop", label .. ": scanning servers...", 4, "shield-alert")
    if not State.isDead and not Movement.isInSafeZone() then
        Movement.tpToSafeZone()
    end

    task.spawn(function()
        local initiatedTeleport = false
        pcall(function()
            local preferLowPop = Config.get("surv_low_pop_hop") == true
            local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
            local fallbackMode = opts.fallbackMode or Config.get("surv_crowd_hop_fallback") or "Smart (Lower Only)"
            local currentPlayerCount = #Players:GetPlayers()

            local candidates = {}
            local cursor = nil
            for _ = 1, 4 do
                local decoded = fetchPublicServersPage(cursor)
                if not decoded or type(decoded.data) ~= "table" then
                    break
                end
                local foundUnderCap = false
                for _, srv in ipairs(decoded.data) do
                    local sid = srv.id
                    local playing = tonumber(srv.playing) or 0
                    local maxP = tonumber(srv.maxPlayers) or 20
                    if type(sid) == "string" and #sid > 0 and sid ~= game.JobId and not State.isServerVisited(sid) and playing > 0 and playing < maxP then
                        table.insert(candidates, {
                            id = sid,
                            playing = playing,
                            maxPlayers = maxP,
                            ping = tonumber(srv.ping) or 9999,
                        })
                        if playing <= maxPlayersCap then
                            foundUnderCap = true
                        end
                    end
                end
                cursor = decoded.nextPageCursor
                if not cursor or #tostring(cursor) == 0 or (preferLowPop and foundUnderCap) then
                    break
                end
            end

            table.sort(candidates, function(a, b)
                if a.playing ~= b.playing then
                    return a.playing < b.playing
                end
                return a.ping < b.ping
            end)

            local selectedList = {}
            if preferLowPop then
                for _, srv in ipairs(candidates) do
                    if srv.playing <= maxPlayersCap then
                        table.insert(selectedList, srv)
                    end
                end
                if #selectedList == 0 then
                    if fallbackMode == "Strict (<= Cap Only)" then
                        hopScanCooldownUntil = os.clock() + 60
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
                            hopScanCooldownUntil = os.clock() + 60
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
                activeHopCandidates = selectedList
                activeHopIndex = 1
                ensureHopInitFailedListener()
                initiatedTeleport = true
                hopShieldUntil = os.clock() + 14.0
                _G.GenesisIntentionalTeleportAt = os.clock()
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
                hopShieldUntil = os.clock() + 14.0
                State.recordHop()
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                return
            end

            hopScanCooldownUntil = os.clock() + 60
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
    Movement.tpToSafeZone()
    State.setDoing("Panic SafeZone (Paused)", "Panic")
    Watcher.recordAction("PANIC", "Emergency Panic SafeZone triggered")
    notify("Panic SafeZone", "Automation paused & warped to SafeZone", 3, "shield")
end

local function checkProximityThreat()
    if Movement.isInSafeZone() then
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
    if prof.action == "High Sky" then
        prof.action = "SafeZone"
    end
    local myMaxHp = prof.smartOnly and State.getEffectiveMaxHp() or 0
    for _, plr in ipairs(Players:GetPlayers()) do
        local skipPlr = (plr == LocalPlayer)
            or (prof.allowFriends and State.isFriendCached(plr, false))
            or (prof.allowSquad and KillLogService.isAllySquadMember(plr))
        if not skipPlr then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp and (hrp.Position - myHrp.Position).Magnitude <= prof.radius then
                local isHostile = KillLogService.isBlackListed(plr)
                    or KillLogService.isEnemySquadMember(plr)
                    or KillLogService.isRevengeTarget(plr)
                local isThreat = true
                if prof.smartOnly then
                    if not isHostile then
                        local theirHum = char:FindFirstChildOfClass("Humanoid")
                        local theirMaxHpVal = theirHum and theirHum:FindFirstChild("MaxHP", true)
                        local theirMaxHp = 0
                        if theirMaxHpVal and theirMaxHpVal:IsA("ValueBase") then
                            local parsed = tonumber(theirMaxHpVal.Value)
                            if parsed and parsed > 0 then
                                theirMaxHp = parsed
                            end
                        end
                        if theirMaxHp <= 0 or myMaxHp <= 0 then
                            isThreat = true
                        else
                            isThreat = theirMaxHp >= (myMaxHp * 0.5)
                        end
                    end
                end
                if isThreat then
                    local dist = math.floor((hrp.Position - myHrp.Position).Magnitude)
                    local now = os.clock()
                    if isFarming == true
                        and Config.get("surv_prox_farm_zone_sidestep") == true
                        and (not isHostile)
                        and type(farmZoneSidestepHandler) == "function"
                    then
                        local okSide, sidestepped = pcall(farmZoneSidestepHandler, 45)
                        if okSide and sidestepped == true then
                            Watcher.recordAction("PROX", string.format("[Farm] %s within %dm -> Sidestep zone (45s)", plr.Name, dist))
                            State.setDoing("Zone Sidestep (" .. plr.Name .. ")", "Combat")
                            return false
                        end
                    end
                    if (now - proxLoopWindowStart) > 90 then
                        proxLoopWindowStart = now
                        proxLoopCount = 0
                    end
                    proxLoopCount = proxLoopCount + 1
                    proxLastThreatPlr = plr
                    State.recordProxDodge()
                    local graceSec = math.max(0, tonumber(Config.get("surv_prox_hop_grace_sec")) or 30)
                    local sinceJoin = now - (tonumber(State.startedAt) or now)
                    local sinceHop = (lastHopAt > 0) and (now - lastHopAt) or sinceJoin
                    local inHopGrace = (sinceJoin < graceSec) or (sinceHop < graceSec)
                    if prof.action == "Server Hop" and inHopGrace and (not isHostile) then
                        local remGrace = math.max(1, math.ceil(graceSec - math.min(sinceJoin, sinceHop)))
                        Watcher.recordAction("PROX", string.format("[%s] %s within %dm -> SafeZone (Hop grace %ds)", prof.tag, plr.Name, dist, remGrace))
                        Movement.tpToSafeZone()
                        proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                    elseif prof.action == "Server Hop" then
                        Watcher.recordAction("PROX", string.format("[%s] %s within %dm -> %s", prof.tag, plr.Name, dist, prof.action))
                        Movement.tpToSafeZone()
                        proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                        local hopped = TrainService.triggerServerHop("Witness Hop (" .. plr.Name .. ")", {
                            isCrowdHop = true,
                            fallbackMode = "Smart (Lower Only)",
                        })
                        if not hopped then
                            Movement.tpToSafeZone()
                            proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                        end
                    elseif prof.action == "Sky Perch (In-Bounds)" then
                        Watcher.recordAction("PROX", string.format("[%s] %s within %dm -> %s", prof.tag, plr.Name, dist, prof.action))
                        Movement.tpToSkyPerch()
                        proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                    else
                        Watcher.recordAction("PROX", string.format("[%s] %s within %dm -> %s", prof.tag, plr.Name, dist, prof.action))
                        Movement.tpToSafeZone()
                        proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                    end
                    State.setDoing("Proximity Dodge [" .. prof.tag .. "] (" .. plr.Name .. ")", "Evade")
                    return true
                end
            end
        end
    end
    return false
end

-- --- 24/7 Boot, IntroGui, RestartNotice & Server AFK Settings ---
function TrainService.stepBootAndNotices()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return false
    end

    local restartGui = pg:FindFirstChild("RestartNoticeGui")
    if restartGui and restartGui:IsA("ScreenGui") and restartGui.Enabled and Config.get("surv_auto_dismiss_restart") == true then
        local now = os.clock()
        if (now - lastRestartClaimAt) >= 2.0 then
            lastRestartClaimAt = now
            local okBtn = restartGui:FindFirstChild("Ok_TxtBtn", true)
            if okBtn and okBtn:IsA("TextButton") and string.lower(tostring(okBtn.Text or "")) == "claim" then
                pcall(function()
                    local ev = ReplicatedStorage:FindFirstChild("RestartNoticeEvent")
                    if ev and ev:IsA("RemoteEvent") then
                        ev:FireServer("Claim")
                    end
                end)
                Watcher.recordAction("BOOT", "Claimed RestartNoticeEvent reward")
            end
            pcall(function()
                restartGui.Enabled = false
            end)
            Watcher.recordAction("BOOT", "Dismissed RestartNoticeGui")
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
        if (now - lastIntroSkipAt) >= 2.0 then
            lastIntroSkipAt = now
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
    local seen = {}
    for _, desc in ipairs(char:GetDescendants()) do
        if isAuraObjectName(desc.Name) then
            local active = false
            if isEmitterActive(desc) then
                active = true
            elseif desc:IsA("Attachment") or desc:IsA("Folder") or desc:IsA("Model") then
                for _, sub in ipairs(desc:GetDescendants()) do
                    if isEmitterActive(sub) then
                        active = true
                        break
                    end
                end
            end
            if not seen[desc] then
                seen[desc] = true
                result.count = result.count + 1
                table.insert(result.details, {
                    name = desc.Name,
                    class = desc.ClassName,
                    active = active,
                })
                if active then
                    result.visible = true
                    table.insert(result.activeNames, desc.Name)
                end
            end
        end
    end
    return result
end

local function isAuraCurrentlyVisible()
    local data = State.getClientData()
    if type(data) == "table" and type(data.Settings) == "table" and data.Settings.HideAura == true then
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
    if now >= nextInputPingAt and (now - lastInputPingAt) >= 6.0 then
        lastInputPingAt = now
        nextInputPingAt = now + math.random(14, 32) + math.random() * 0.9
        State.fireRemote({ "InputPing" })
    end
end

local function isStaffCached(plr)
    if not plr or plr == LocalPlayer then
        return false, nil
    end
    local uid = plr.UserId
    if uid == game.CreatorId then
        return true, "CreatorId"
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
        staffPending[uid] = true
        task.spawn(function()
            local ok, rank = pcall(function()
                return plr:GetRankInGroup(game.CreatorId)
            end)
            staffCache[uid] = (ok and type(rank) == "number" and rank >= 200) == true
            staffPending[uid] = nil
        end)
    end
    return false, nil
end

local function checkAdminGuard()
    if Config.get("surv_admin_guard") ~= true then
        return false
    end
    for _, plr in ipairs(Players:GetPlayers()) do
        local isStaff, reason = isStaffCached(plr)
        if isStaff then
            local uid = plr.UserId
            if not adminAlertedUserIds[uid] then
                adminAlertedUserIds[uid] = true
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
    if Config.get("surv_crowd_hop_enabled") ~= true then
        crowdOverSince = 0
        return false
    end
    local count = #Players:GetPlayers()
    local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
    if count <= maxPlayersCap then
        crowdOverSince = 0
        return false
    end
    local now = os.clock()
    if crowdOverSince == 0 then
        crowdOverSince = now
    end
    if State.paused or State.isDead or (now - lastRespawnAt) < 10 then
        return false
    end
    local graceSec = tonumber(Config.get("surv_crowd_hop_grace")) or 20
    if (now - crowdOverSince) >= graceSec and now >= hopScanCooldownUntil and (now - lastHopAt) >= 15 then
        crowdOverSince = 0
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
            return State.running and Config.get("surv_block_game_rejoin") == true
        end,
        onBlocked = function()
            local now = os.clock()
            if (now - lastRejoinBlockLogAt) >= 30 then
                lastRejoinBlockLogAt = now
                Watcher.recordAction("AFK", "Blocked SPTS 15m Rejoin_Request")
            end
        end,
    }
    if _G.GenesisSptsRejoinHookInstalled then
        return
    end
    if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" or type(checkcaller) ~= "function" then
        return
    end
    _G.GenesisSptsRejoinHookInstalled = true
    pcall(function()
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
end

local function stepSptsTimerReset()
    local now = os.clock()
    if (now - lastSptsTimerResetAt) < 60 then
        return
    end
    lastSptsTimerResetAt = now
    task.spawn(function()
        if VirtualInputManager then
            pcall(function()
                VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.F15, false, game)
                task.wait(0.05)
                VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.F15, false, game)
            end)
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
    local summary = KillLogService.getThreatSummary()
    local totalThreats = (summary.blackListCount or 0) + (summary.enemyCount or 0) + (summary.revengeCount or 0)
    if totalThreats <= 0 then
        return false
    end

    local action = tostring(Config.get("surv_threat_alert_action") or "Alert Only")
    local now = os.clock()
    local detail = string.format(
        "BL=%d Enemy=%d Revenge=%d",
        summary.blackListCount or 0,
        summary.enemyCount or 0,
        summary.revengeCount or 0
    )

    if action == "Server Hop" then
        if (now - lastThreatHopAt) >= 15.0 then
            lastThreatHopAt = now
            Watcher.recordAction("THREAT", "KillLog threat hop: " .. detail)
            notify("Threat Alert", "Server hopping (" .. detail .. ")", 4)
            TrainService.triggerServerHop("KillLog Threat")
            return true
        end
    elseif action == "Evade" then
        if not State.isEvading and (now - lastThreatEvadeAt) >= 12.0 then
            lastThreatEvadeAt = now
            evadeState.reason = "KillLogThreat"
            evadeState.killLogUntil = now + 12.0
            State.isEvading = true
            if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" then
                Movement.tpToSkyPerch()
            else
                Movement.tpToSafeZone()
            end
            State.setDoing("Evading KillLog Threat", "Evade")
            Watcher.recordAction("THREAT", "KillLog threat evade: " .. detail)
            notify("Threat Alert", "Evading (" .. detail .. ")", 4)
            return true
        end
    else
        if (now - lastThreatAlertAt) >= 20.0 then
            lastThreatAlertAt = now
            Watcher.recordAction("THREAT", "KillLog threat in server: " .. detail)
            notify("Threat Alert", detail, 4)
        end
    end
    return false
end

local flingRecoverUntil = 0

local function stepFlingRecovery()
    if Movement.recoverFromFling() then
        Watcher.recordAction("SURV", "World-Edge / Fling recovered -> SafeZone")
        flingRecoverUntil = os.clock() + 1.5
        State.setDoing("Recovered from Fling -> SafeZone", "Surv")
        return true
    end
    if flingRecoverUntil > os.clock() then
        State.setDoing("World-Edge Recovery Hold", "Surv")
        return true
    end
    return false
end

local function hasThreatNearPoint(centerPos, radius)
    if not centerPos then
        return false
    end
    local r = tonumber(radius) or 160
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character and not State.isFriendCached(plr, false) and not KillLogService.isAllySquadMember(plr) then
            local pChar = plr.Character
            local pHum = pChar:FindFirstChildOfClass("Humanoid")
            local pHrp = pChar:FindFirstChild("HumanoidRootPart")
            local inSafe = pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil
            if pHum and pHum.Health > 0 and not inSafe and pHrp and (pHrp.Position - centerPos).Magnitude <= r then
                return true
            end
        end
    end
    return false
end

function TrainService.stepSurvival()
    ensureRejoinBlocker()
    stepSptsTimerReset()
    verifyPendingLegWeight()
    if checkAdminGuard() then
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
            if (now - lastRespawnFireAt) >= 1.5 then
                lastRespawnFireAt = now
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
        proxLastThreatPlr = nil
        appliedWeightIdx = -1
        lastWeightFireAt = 0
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
        cachedAuraVisible = false
        lastAuraChar = State.getCharacter()
        if Config.get("surv_return_spot") == true and State.lastFarmAnchor and State.lastFarmAnchor.cframe then
            if not currentDeathTrainActive and hasThreatNearPoint(State.lastFarmAnchor.cframe.Position, 160) then
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone()
                end
                Watcher.recordAction("RESPAWN", "Skipped return spot (player nearby)")
            else
                Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true })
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
            cachedAuraVisible = false
        end
    end

    if isHopping == true or os.clock() < hopShieldUntil then
        if not Movement.isInSafeZone() then
            Movement.tpToSafeZone()
        end
        State.setDoing("Server Hopping (SafeZone Shield)", "Evade")
        return true
    end

    if State.uiDodgeHopRequested == true then
        local hopReason = tostring(State.uiDodgeHopReason or "UI Dodge Hop")
        State.uiDodgeHopRequested = false
        State.uiDodgeHopReason = nil
        Movement.tpToSafeZone()
        proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
        TrainService.triggerServerHop(hopReason, {
            isCrowdHop = false,
            fallbackMode = "Any Low-Pop",
        })
        return true
    end

    if proxDodgeUntil > 0 then
        local nowProx = os.clock()
        local isFarmHold = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
        if nowProx < proxDodgeUntil then
            local activeProxAction = tostring(Config.get(isFarmHold and "surv_prox_farm_action" or "surv_prox_train_action") or "")
            if activeProxAction ~= "Sky Perch (In-Bounds)" and not Movement.isInSafeZone() then
                Movement.tpToSafeZone()
            end
            State.setDoing("Proximity Dodge Hold", "Evade")
            return true
        end
        local allowFriendsHold = Config.get(isFarmHold and "surv_prox_farm_allow_friends" or "surv_prox_train_allow_friends") == true
        local allowSquadHold = Config.get(isFarmHold and "surv_prox_farm_allow_squad" or "surv_prox_train_allow_squad") == true
        if proxLastThreatPlr
            and proxLastThreatPlr.Parent == Players
            and not (allowFriendsHold and State.isFriendCached(proxLastThreatPlr, false))
            and not (allowSquadHold and KillLogService.isAllySquadMember(proxLastThreatPlr))
            and State.lastFarmAnchor
            and State.lastFarmAnchor.cframe
        then
            local tChar = proxLastThreatPlr.Character
            local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
            local proxRadius = tonumber(Config.get(isFarmHold and "surv_prox_farm_radius" or "surv_prox_train_radius")) or (isFarmHold and 120 or 80)
            if tHrp and (tHrp.Position - State.lastFarmAnchor.cframe.Position).Magnitude <= proxRadius then
                local waitedSec = nowProx - (proxWaitStartedAt > 0 and proxWaitStartedAt or nowProx)
                local graceSec = math.max(0, tonumber(Config.get("surv_prox_hop_grace_sec")) or 30)
                local sinceJoin = nowProx - (tonumber(State.startedAt) or nowProx)
                local sinceHop = (lastHopAt > 0) and (nowProx - lastHopAt) or sinceJoin
                local inHopGrace = (sinceJoin < graceSec) or (sinceHop < graceSec)
                if (waitedSec >= 12.0 or proxLoopCount >= 3) and (not inHopGrace) then
                    local camperName = proxLastThreatPlr.Name
                    proxLoopCount = 0
                    proxDodgeUntil = 0
                    proxWaitStartedAt = 0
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
                State.setDoing(string.format("Proximity Dodge Wait (%s, %ds)", proxLastThreatPlr.Name, math.floor(waitedSec)), "Evade")
                return true
            end
        end
        proxDodgeUntil = 0
        proxWaitStartedAt = 0
        proxLastThreatPlr = nil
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
    local combatOwnsHp = Config.get("cb_hp_retreat_enabled") == true
        and (State.isCombatEngaged == true
            or State.isCombatRetreating == true
            or Config.get("cb_enabled") == true
            or Config.get("cb_hunt_index_enabled") == true
            or State.isDumbbellMobSync == true)
        and (not criticalBackstop)
    if Config.get("surv_low_hp_evade") == true
        and not State.isQuestTalking
        and not currentDeathTrainActive
        and not btStepDownOwnsHp
        and not combatOwnsHp
        and evadeState.reason ~= "KillLogThreat"
    then
        local safeTrainRelease = Config.get("cb_hp_retreat_enabled") == true
            and Config.get("cb_hp_retreat_mode") == "Safe Train (No-Dmg)"
        if not State.isEvading and (hpPct <= lowHpThresh or criticalBackstop) then
            evadeState.reason = "LowHP"
            State.isEvading = true
            if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" and not criticalBackstop then
                Movement.tpToSkyPerch()
            else
                Movement.tpToSafeZone()
            end
            State.setDoing("Evading Low HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
            Watcher.recordAction("EVADE", "Low HP evade triggered at " .. tostring(math.floor(hpPct)) .. "%")
            return true
        elseif State.isEvading and evadeState.reason == "LowHP" then
            if safeTrainRelease and hpPct >= math.min(55, math.max(45, lowHpThresh + 15)) then
                evadeState.reason = nil
                State.isEvading = false
                Watcher.recordAction("EVADE", "LowHP handoff to Safe Train")
            elseif hpPct >= 90 then
                evadeState.reason = nil
                State.isEvading = false
                if State.lastFarmAnchor and State.lastFarmAnchor.cframe then
                    Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true })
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

    if checkProximityThreat() then
        return true
    end

    if not State.isQuestTalking and checkKillLogThreat() then
        return true
    end

    enforceBloxyStealthGuard()

    local skills = Registry.getUnlockedSkills()
    if Config.get("surv_auto_invis") == true
        and State.isSoulAttacking ~= true
        and State.isCombatEngaged ~= true
        and State.isKillingIntentActive ~= true
    then
        local nowInvis = os.clock()
        if skills.Invisible and (nowInvis - lastInvisAt) >= INVIS_COOLDOWN then
            local char = State.getCharacter()
            local head = char and char:FindFirstChild("Head")
            if head and head:IsA("BasePart") then
                if head.Transparency < 0.5 then
                    lastInvisAt = nowInvis
                    State.fireRemote({ "Skill_Invisible" })
                elseif (nowInvis - lastInvisRefreshAt) >= INVIS_REFRESH_COOLDOWN
                    and State.isEvading ~= true
                    and State.isCombatRetreating ~= true
                then
                    local invisPower = tonumber(LocalPlayer:GetAttribute("SPTS_Invisible")) or 0
                    local pp = State.getStat("PP")
                    if invisPower > 0 and pp >= (invisPower * 1.25) then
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
                                    if tHrp and (tHrp.Position - myHrp.Position).Magnitude <= 300 then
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
                            Watcher.recordAction("SURV", "Refreshed stealth power (PP >= 1.25x SPTS_Invisible)")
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
            cachedAuraVisible = isAuraCurrentlyVisible()
        end
        if cachedAuraVisible then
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
        concurrentMsJfState.zeroStreak = 0
        concurrentMsJfState.backoffUntil = 0
        concurrentMsJfState.lastMs = State.getStat("MS")
        concurrentMsJfState.lastJf = State.getStat("JF")
    end
    if now < concurrentMsJfState.backoffUntil then
        return
    end
    local lastAnyMsJfAt = math.max(lastConcurrentMsJfAt, lastMsJfAt)
    if (now - lastAnyMsJfAt) < REMOTE_MS_JF_COOLDOWN then
        return
    end
    lastConcurrentMsJfAt = now
    lastMsJfAt = now
    local curMs = State.getStat("MS")
    local curJf = State.getStat("JF")
    if concurrentMsJfState.lastMs ~= nil and concurrentMsJfState.lastJf ~= nil then
        if curMs <= concurrentMsJfState.lastMs and curJf <= concurrentMsJfState.lastJf then
            concurrentMsJfState.zeroStreak = concurrentMsJfState.zeroStreak + 1
            if concurrentMsJfState.zeroStreak >= 5 then
                concurrentMsJfState.backoffUntil = now + 30
                concurrentMsJfState.zeroStreak = 0
                concurrentMsJfState.lastMs = curMs
                concurrentMsJfState.lastJf = curJf
                return
            end
        else
            concurrentMsJfState.zeroStreak = 0
        end
    end
    concurrentMsJfState.lastMs = curMs
    concurrentMsJfState.lastJf = curJf
    verifyPendingLegWeight()
    local bestWeight = ensureDesiredLegWeight()
    State.fireRemote({ "Add_MS_Request" })
    State.fireRemote({ "Add_JF_Request" })
end

function TrainService.cleanupIfIdle()
    if btFlyManaged then
        exitRealFly()
    end
    State.isBtDamaging = false
    currentDeathTrainActive = false
    resetBtRetreatState()
    btOverclockState.state = "OFF"
    btOverclockState.probeStepKey = nil
    btOverclockState.probeStepIdx = 0
    btOverclockState.activeStepIdx = 0
    btOverclockState.baseStepIdx = 0
    clearBtOverclockActiveWindow()
    btOverclockState.provenStepRates = {}
    resetProvenToBase(0, nil)
    btOverclockState.selfHealStepIdx = 0
    btOverclockState.selfHealStepLabel = "None"
    btOverclockState.lastTrainedStepIdx = 0
    State.setActiveTrainStats(nil, nil)
end

-- --- Main Step ---
function TrainService.step()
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

    ensureDesiredLegWeight()

    local longTermStat = nil
    if reason == "priority_daily" or reason == "priority_weekly" then
        longTermStat = QuestService.getUnderlyingLongTermStat()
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
    if warnConn then
        pcall(function()
            warnConn:Disconnect()
        end)
        warnConn = nil
    end
    if hopInitFailedConn then
        pcall(function()
            hopInitFailedConn:Disconnect()
        end)
        hopInitFailedConn = nil
    end
    activeHopCandidates = nil
    activeHopIndex = 0
    crowdOverSince = 0
    isHopping = false
    hopShieldUntil = 0
    lastWeightFireAt = 0
    lastConcurrentMsJfAt = 0
    rejoinBlockerInstalled = false
    cachedResetTimerConn = nil
    lastAuraCheckAt = 0
    cachedAuraVisible = false
    notifier = nil
    toggleSyncFn = nil
    farmZoneSidestepHandler = nil
    if btFlyManaged then exitRealFly() end
    State.isBtDamaging = false
    currentDeathTrainActive = false
    resetBtRetreatState()
    btOverclockState.state = "OFF"
    btOverclockState.probeStepKey = nil
    btOverclockState.probeStepIdx = 0
    btOverclockState.activeStepIdx = 0
    btOverclockState.baseStepIdx = 0
    clearBtOverclockActiveWindow()
    btOverclockState.provenStepRates = {}
    resetProvenToBase(0, nil)
    btOverclockState.selfHealStepIdx = 0
    btOverclockState.selfHealStepLabel = "None"
    btOverclockState.lastTrainedStepIdx = 0
    proxDodgeUntil = 0
    proxWaitStartedAt = 0
    proxLoopCount = 0
    proxLoopWindowStart = 0
    proxLastThreatPlr = nil
    staffCache = {}
    staffPending = {}
    adminAlertedUserIds = {}
    nextInputPingAt = 0
    lastInputPingAt = 0
    lastFlyAttemptAt = 0
    lastFlyExitAt = 0
    lastInvisRefreshAt = 0
    State.setActiveTrainStats(nil, nil, nil, nil)
end

return TrainService
