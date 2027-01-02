-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local SWAP_COOLDOWN = 2.25
local WEIGHT_VERIFY_DELAY = 0.55
local WEIGHT_REFIRE_COOLDOWN = 1.5

-- --- Module ---
local TrainGearLock = {}
local ctx = nil
local tsState = nil
local v7State = nil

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
local lastDumbbellLiftAt = 0

TrainGearLock.gearState = gearState

function TrainGearLock.bind(newCtx)
    ctx = newCtx
    tsState = newCtx and newCtx.tsState or tsState
    v7State = newCtx and newCtx.v7State or v7State
end

function TrainGearLock.getAppliedChainIdx()
    return appliedChainIdx
end

function TrainGearLock.setAppliedChainIdx(val)
    appliedChainIdx = tonumber(val) or 0
end

function TrainGearLock.resetOnRespawn()
    appliedWeightIdx = -1
    if tsState then
        tsState.lastWeightFireAt = 0
    end
    appliedChainIdx = -1
    appliedDumbbellIdx = -1
    gearState.lastDumbbellFireAt = 0
    gearState.combatEquipAt = 0
    gearState.chainEquipAt = 0
    gearState.dumbbellEquipAt = 0
    weightVerifyPending = nil
end

-- --- Weight / Chain / Dumbbell Controls & Auto Skill LVL ---
function TrainGearLock.getWeightCapStatus()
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

function TrainGearLock.equipToolNow(toolName)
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

function TrainGearLock.unequipTrainingLocks()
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

function TrainGearLock.resetWeightSessionCap()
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
    TrainGearLock.applyLegWeightNow(steppedDown)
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
        weightVerifyPending.checkAt = os.clock() + 1.2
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

function TrainGearLock.ensureWarnWatcher()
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
function TrainGearLock.applyLegWeightNow(idx, verifyOpts)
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
    local btTool = char and char:FindFirstChild("BTWeight") or nil
    if char then
        local hasChild, suffixTier = detectCharacterWeightChild(char, "SPTS_BT_Weight")
        if hasChild then
            if suffixTier and suffixTier > 0 then
                return suffixTier
            end
            if appliedChainIdx > 0 then
                return appliedChainIdx
            end
            return 1
        end
    end
    local lpAttr = LocalPlayer and tonumber(LocalPlayer:GetAttribute("SPTS_BT_Weight")) or 0
    if lpAttr > 0 then
        return lpAttr
    end
    local charAttr = char and tonumber(char:GetAttribute("SPTS_BT_Weight")) or 0
    if charAttr > 0 then
        return charAttr
    end
    local toolAttr = btTool and tonumber(btTool:GetAttribute("SPTS_BT_Weight")) or 0
    if toolAttr > 0 then
        return toolAttr
    end
    local data = State.getClientData()
    local dataTier = type(data) == "table" and (tonumber(data.EquippedBTWeight or data.BTWeight) or 0) or 0
    if dataTier > 0 then
        return dataTier
    end
    return 0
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

function TrainGearLock.getChainDumbbellStatus()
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

local verifyPendingChain

function TrainGearLock.applyDumbbellNow(idx, force)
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
            TrainGearLock.unequipChainIfNeeded()
            return false
        end
        gearState.chainWarpUnequipAt = 0
        local swapWait = (gearState.chainUnequippedAt > 0 and (now - gearState.chainUnequippedAt) < 10.0) and 0.65 or SWAP_COOLDOWN
        if (now - State.lastSwapAt) < swapWait then
            return false
        end
        if not hasTool then
            TrainGearLock.equipToolNow("Fist Training2")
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

function TrainGearLock.unequipDumbbellIfNeeded(force)
    local char = State.getCharacter()
    local hasToolOut = char and char:FindFirstChild("Fist Training2") ~= nil
    if getLiveDumbbellTier() > 0 or appliedDumbbellIdx > 0 or hasToolOut then
        return TrainGearLock.applyDumbbellNow(0, force == true)
    end
    return true
end

function TrainGearLock.unequipDumbbellSoft()
    local alive, char, _, hum = isCharAlive()
    if alive and char and hum and char:FindFirstChild("Fist Training2") ~= nil then
        pcall(hum.UnequipTools, hum)
    end
    return true
end

function TrainGearLock.applyBodyChainNow(idx, force)
    local target = tonumber(idx) or 0
    local alive, char, _, hum = isCharAlive()
    if target > 0 then
        if (not alive) or findTool("BTWeight") == nil then
            return false
        end
        local now = os.clock()
        verifyPendingChain(now)
        local liveTier = getLiveBTChainTier()
        local hasTool = char:FindFirstChild("BTWeight") ~= nil
        local pendingSame = gearState.pendingChainTier == target and now < (gearState.pendingChainCheckAt or 0)
        if (not hasTool) or (liveTier == 0 and not pendingSame) then
            appliedChainIdx = 0
            if not pendingSame then
                gearState.chainEquipAt = 0
            end
        end
        local trusted = hasTool and (liveTier == target or pendingSame)
        if trusted then
            if pendingSame then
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
            TrainGearLock.equipToolNow("BTWeight")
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
    end
    local liveTier = getLiveBTChainTier()
    local firedOk = true
    local firedRemote = false
    if liveTier > 0 or appliedChainIdx > 0 or isEmergencyUnequip then
        if isEmergencyUnequip then
            firedOk = State.fireRemote({ "BTWeight_Request", 0 }, { priority = true }) == true
        else
            firedOk = State.fireRemote({ "BTWeight_Request", 0 }) == true
        end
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
    if char and hum and (isEmergencyUnequip or (char:FindFirstChild("BTWeight") ~= nil and ((not isWarpUnequip) or (not firedRemote)))) then
        pcall(hum.UnequipTools, hum)
    end
    if isEmergencyUnequip then
        if firedOk or liveTier == 0 then
            appliedChainIdx = 0
            gearState.chainEquipAt = 0
            gearState.pendingChainTier = 0
            gearState.pendingChainCheckAt = os.clock() + 0.35
            gearState.chainBackoffTier = 0
            gearState.chainBackoffUntil = 0
            gearState.chainFailCount = 0
            task.delay(0.36, function()
                if State.running then
                    verifyPendingChain(os.clock())
                end
            end)
            hideWeightFrame("BTWeightFrame")
            return true
        end
        appliedChainIdx = liveTier
        hideWeightFrame("BTWeightFrame")
        return false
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

verifyPendingChain = function(now)
    local checkAt = tonumber(gearState.pendingChainCheckAt) or 0
    if checkAt <= 0 or now < checkAt then
        return
    end
    local pending = tonumber(gearState.pendingChainTier) or 0
    gearState.pendingChainTier = 0
    gearState.pendingChainCheckAt = 0
    local liveTier = getLiveBTChainTier()
    if pending <= 0 then
        if liveTier > 0 then
            local okRefire = State.fireRemote({ "BTWeight_Request", 0 }, { priority = true }) == true
            if okRefire then
                State.lastSwapAt = now
                gearState.chainUnequippedAt = now
                appliedChainIdx = 0
                Watcher.recordAction("CHAIN", string.format("Re-fired emergency Body Chain unequip (live=%d)", liveTier))
            else
                appliedChainIdx = liveTier
            end
        end
        return
    end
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

function TrainGearLock.unequipChainIfNeeded()
    local char = State.getCharacter()
    local hasToolOut = char and char:FindFirstChild("BTWeight") ~= nil
    if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or hasToolOut then
        return TrainGearLock.applyBodyChainNow(0, true)
    end
    return true
end


local function pickBestLegWeight(targetStat)
    if Config.get("tr_auto_weight") ~= true then
        return tonumber(Config.get("tr_manual_weight")) or 0
    end
    TrainGearLock.ensureWarnWatcher()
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
        TrainGearLock.applyLegWeightNow(bestWeight, {
            needMS = (targetStat ~= "JF"),
            needJF = (targetStat ~= "MS"),
        })
    elseif Config.get("tr_auto_weight") ~= true and (tonumber(Config.get("tr_manual_weight")) or 0) == 0 then
        local liveWeight = select(1, State.getServerMovementStats())
        if liveWeight > 0 then
            TrainGearLock.applyLegWeightNow(0)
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

function TrainGearLock.ensureCombatDumbbellNonBlocking()
    local alive, char = isCharAlive()
    if (not alive) or findTool("Fist Training2") == nil then
        return false
    end
    local now = os.clock()
    if getLiveBTChainTier() > 0 or appliedChainIdx > 0 or char:FindFirstChild("BTWeight") ~= nil then
        TrainGearLock.unequipChainIfNeeded()
        return false
    end
    local tool = char:FindFirstChild("Fist Training2")
    if not tool then
        appliedDumbbellIdx = 0
        if now >= (gearState.pendingDumbbellCheckAt or 0) then
            gearState.dumbbellEquipAt = 0
        end
        if TrainGearLock.equipToolNow("Fist Training2") then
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

function TrainGearLock.hasUnlockedDumbbell()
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


local SKILL_LVL_MAX = {
    BulletPunch = 10,
    SpherePunch = 21,
    SoulAttack = 20,
}

function TrainGearLock.stepAutoMaxSkillLevel()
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
    local cds = type(Registry.getCDS) == "function" and Registry.getCDS() or nil
    local uInfo = type(cds) == "table" and type(cds.Unlocked_INFO) == "table" and cds.Unlocked_INFO or nil
    local function resolveSkillGateStatCode(name)
        if type(uInfo) == "table" then
            local lowTarget = string.lower(tostring(name or ""))
            for k, req in pairs(uInfo) do
                if type(req) == "table" and string.lower(tostring(k)) == lowTarget then
                    local reqPP = tonumber(req.PsychicPower) or 0
                    local reqFS = tonumber(req.FistStrength) or 0
                    if reqPP > 0 and reqPP >= reqFS then
                        return "PP"
                    elseif reqFS > 0 then
                        return "FS"
                    end
                end
            end
        end
        if type(Registry.getSpecialSkillMeta) == "function" then
            local meta = Registry.getSpecialSkillMeta(name)
            if type(meta) == "table" then
                local sc = tostring(meta.powerStat or meta.stat or meta.statCode or meta.scaleStat or "")
                if sc == "PP" or sc == "PsychicPower" then
                    return "PP"
                elseif sc == "FS" or sc == "FistStrength" then
                    return "FS"
                end
            end
        end
        local lowName = string.lower(tostring(name or ""))
        if string.find(lowName, "soul", 1, true) ~= nil
            or string.find(lowName, "psychic", 1, true) ~= nil
            or string.find(lowName, "mind", 1, true) ~= nil
        then
            return "PP"
        end
        return "FS"
    end
    for _, skillName in ipairs(skillKeys) do
        local curLv = tonumber(lvlTbl[skillName]) or 1
        local maxLv = tonumber(tops[skillName]) or SKILL_LVL_MAX[skillName] or 10
        local prevLv = sl.lastLv[skillName]
        local gateStatCode = resolveSkillGateStatCode(skillName)
        local gateStat = tonumber(State.getStat(gateStatCode)) or 0
        local cap = sl.caps[skillName]
        local capLocked = false
        if type(cap) == "table" then
            local capLv = tonumber(cap.lv) or 0
            local capGate = tonumber(cap.gateStat) or 0
            if curLv > capLv or gateStat >= (capGate * 2.0) then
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
            local statLocked = staleBase ~= nil and gateStat < (staleBase * 2.0) and now < (backoff + 1800.0)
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

function TrainGearLock.shouldDumbbellFarmMobs()
    if Config.get("tr_enabled") ~= true or Config.get("tr_dumbbell_farm_mobs") ~= true then
        return false
    end
    local stat = select(1, ctx.resolveTargetStat())
    if stat ~= "FS" then
        return false
    end
    return TrainGearLock.hasUnlockedDumbbell() == true
end

function TrainGearLock.shouldCombatDumbbellFallback()
    if State.isDumbbellMobSync == true then
        return true
    end
    return Config.get("cb_enabled") == true
        and Config.get("cb_hold_dumbbell") == true
        and TrainGearLock.hasUnlockedDumbbell() == true
end

function TrainGearLock.pulseDumbbellLift()
    if findTool("Fist Training2") == nil then
        return false
    end
    local db = pickBestDumbbell()
    if db then
        TrainGearLock.applyDumbbellNow(db.id)
    end
    local char = LocalPlayer and LocalPlayer.Character
    local tool = char and char:FindFirstChild("Fist Training2")
    if not tool then
        TrainGearLock.equipToolNow("Fist Training2")
        tool = char and char:FindFirstChild("Fist Training2")
    end
    local now = os.clock()
    if tool and (now - lastDumbbellLiftAt) >= 0.95 then
        lastDumbbellLiftAt = now
        pcall(tool.Activate, tool)
    end
    return tool ~= nil
end

function TrainGearLock.stepPrecisionDumbbellHeartbeat()
    local now = os.clock()
    verifyPendingChain(now)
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
    local wantDumbbell = TrainGearLock.shouldCombatDumbbellFallback() == true
        or (Config.get("tr_enabled") == true
            and (State.activeTrainStat == "FS" or State.activeTrainDualStat == "FS")
            and TrainGearLock.hasUnlockedDumbbell() == true)
        or (Config.get("rep_enabled") == true
            and Config.get("rep_idle_dumbbell") ~= false
            and State.isCombatEngaged ~= true
            and TrainGearLock.hasUnlockedDumbbell() == true)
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


TrainGearLock.findTool = findTool
TrainGearLock.isBloxyToolName = isBloxyToolName
TrainGearLock.isBodyChainActive = isBodyChainActive
TrainGearLock.verifyPendingLegWeight = verifyPendingLegWeight
TrainGearLock.verifyPendingChain = verifyPendingChain
TrainGearLock.isCharAlive = isCharAlive
TrainGearLock.getLiveBTChainTier = getLiveBTChainTier
TrainGearLock.getLiveDumbbellTier = getLiveDumbbellTier
TrainGearLock.pickBestLegWeight = pickBestLegWeight
TrainGearLock.ensureDesiredLegWeight = ensureDesiredLegWeight
TrainGearLock.pickBestDumbbell = pickBestDumbbell

function TrainGearLock.destroy()
    if tsState and tsState.warnConn then
        pcall(function()
            tsState.warnConn:Disconnect()
        end)
        tsState.warnConn = nil
    end
    Movement.setTempWeightHandler(nil)
    if tsState then
        tsState.lastWeightFireAt = 0
    end
    gearState.chainUnequippedAt = 0
    if v7State then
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
    end
end

return TrainGearLock
