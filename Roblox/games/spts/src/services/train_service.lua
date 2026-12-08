-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local TeleportService = game:GetService("TeleportService")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local SWAP_COOLDOWN = 2.25
local INVIS_COOLDOWN = 6.0
local REMOTE_MS_JF_COOLDOWN = 0.35

-- --- Module ---
local TrainService = {}

local notifier = nil
local lastInvisAt = 0
local lastMsJfAt = 0
local lastRespawnFireAt = 0
local lastHopAt = 0
local appliedWeightIdx = -1
local appliedChainIdx = -1
local appliedDumbbellIdx = -1
local currentDeathTrainActive = false
local wasDead = false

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

function TrainService.equipToolNow(toolName)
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

-- --- Weight / Chain / Dumbbell Controls ---
function TrainService.applyLegWeightNow(idx)
    local target = tonumber(idx) or 0
    if appliedWeightIdx == target then
        return true
    end
    local ok = State.fireRemote({ "EquipWeight_Request", target })
    if ok then
        appliedWeightIdx = target
        Watcher.recordAction("WEIGHT", "Equipped Leg Weight tier " .. tostring(target))
    end
    return ok
end

function TrainService.applyDumbbellNow(idx)
    local target = tonumber(idx) or 0
    if appliedDumbbellIdx == target then
        return true
    end
    if (os.clock() - State.lastSwapAt) < SWAP_COOLDOWN then
        return false
    end
    local ok = State.fireRemote({ "FistWeight_Request", target })
    if ok then
        appliedDumbbellIdx = target
        State.lastSwapAt = os.clock()
        Watcher.recordAction("DUMBBELL", "Equipped Dumbbell tier " .. tostring(target))
    end
    return ok
end

function TrainService.applyBodyChainNow(idx)
    local target = tonumber(idx) or 0
    if appliedChainIdx == target then
        return true
    end
    if (os.clock() - State.lastSwapAt) < SWAP_COOLDOWN then
        return false
    end
    local ok = State.fireRemote({ "BTWeight_Request", target })
    if ok then
        appliedChainIdx = target
        State.lastSwapAt = os.clock()
        Watcher.recordAction("CHAIN", "Equipped Body Chain tier " .. tostring(target))
    end
    return ok
end

local function pickBestLegWeight()
    if Config.get("tr_auto_weight") ~= true then
        return tonumber(Config.get("tr_manual_weight")) or 0
    end
    local ms = State.getStat("MS")
    local jf = State.getStat("JF")
    local minStat = math.min(ms, jf)
    local weights = Registry.getLegWeights()
    local best = 0
    for _, w in ipairs(weights) do
        if w.reqStat <= 0 or minStat >= w.reqStat then
            if w.id > best then
                best = w.id
            end
        end
    end
    return best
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
    local best = nil
    for _, d in ipairs(Registry.getDumbbells()) do
        if fs >= d.reqStat then
            if (not best) or (d.give >= best.give) then
                best = d
            end
        end
    end
    return best
end

-- --- Target Stat Resolver ---
local function resolveMainQuestStat()
    local qInfo = Registry.getQuestInfo()
    local nextNo = State.getStat("MainQuestNo") + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(q) ~= "table" or type(q.Req) ~= "table" then
        return nil
    end
    local map = {
        { field = "FistStrength", stat = "FS" },
        { field = "BodyToughness", stat = "BT" },
        { field = "PsychicPower", stat = "PP" },
        { field = "MovementSpeed", stat = "MS" },
        { field = "JumpForce", stat = "JF" },
    }
    for _, item in ipairs(map) do
        local reqVal = tonumber(q.Req[item.field])
        if reqVal and reqVal > 0 and State.getStat(item.stat) < reqVal then
            return item.stat
        end
    end
    return nil
end

function TrainService.resolveTargetStat()
    local mode = tostring(Config.get("tr_mode") or "Single Stat")
    if mode == "Single Stat" then
        return tostring(Config.get("tr_stat") or "FS")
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
        return lowestStat
    elseif mode == "Main Quest Auto" then
        return resolveMainQuestStat() or tostring(Config.get("tr_stat") or "FS")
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
                return item.stat
            end
        end
        return nil
    end
    return "FS"
end

-- --- Training Execution Per Stat ---
local function findManualArea(statKey)
    local manualName = tostring(Config.get("tr_manual_zone") or "")
    if #manualName == 0 then
        return nil
    end
    for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
        if area.label == manualName then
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
        Watcher.recordAction("WARP", string.format("%s -> %s", statKey, area.label))
    end
    return ok
end

function TrainService.warpToTrainingArea(statKey, label)
    for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
        if area.label == label and area.part then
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

local function trainFS()
    currentDeathTrainActive = false
    local fs = State.getStat("FS")
    local mq = State.getStat("MainQuestNo")
    local areas = Registry.getTrainingAreas("FS")
    local bestArea = nil

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("FS")
    else
        for _, area in ipairs(areas) do
            if area.part and fs >= area.reqStat and mq >= area.reqMainQuest then
                if (not bestArea) or (area.give >= bestArea.give) then
                    bestArea = area
                end
            end
        end
    end

    local hasDumbbellTool = findTool("Fist Training2") ~= nil
    local bestDumbbell = hasDumbbellTool and pickBestDumbbell() or nil
    local useDumbbell = false
    if bestDumbbell and Config.get("tr_zone_mode") ~= "Manual" then
        if (not bestArea) or (bestDumbbell.give > bestArea.give) then
            useDumbbell = true
        end
    elseif bestDumbbell and Config.get("tr_auto_dumbbell") ~= true and (tonumber(Config.get("tr_manual_dumbbell")) or 0) > 0 then
        useDumbbell = true
    end

    if useDumbbell and bestDumbbell then
        TrainService.applyDumbbellNow(bestDumbbell.id)
        TrainService.equipToolNow("Fist Training2")
        State.setCurrentZone(bestDumbbell.label)
        State.setDoing("Training FS (" .. bestDumbbell.label .. ")", "Train FS")
        local hrp = State.getHRP()
        if hrp then
            State.setFarmAnchor(hrp.CFrame, "FS", "Fist Training2", bestDumbbell.label)
        end
        return
    end

    if bestArea then
        ensureInsideArea(bestArea, "FS")
        TrainService.equipToolNow("Fist Training")
        State.setDoing("Training FS (" .. bestArea.label .. ")", "Train FS")
        if State.lastFarmAnchor then
            State.lastFarmAnchor.toolName = "Fist Training"
        end
    else
        TrainService.equipToolNow("Fist Training")
        State.setCurrentZone("Open Air (FS)")
        State.setDoing("Training FS (Fist Training)", "Train FS")
    end
end

local function trainBT()
    local bt = State.getStat("BT")
    local mq = State.getStat("MainQuestNo")
    local btMode = tostring(Config.get("tr_bt_mode") or "Safe AFK")
    local safetyMult = tonumber(Config.get("tr_bt_safety_mult")) or 2.5
    local areas = Registry.getTrainingAreas("BT")
    local chains = Registry.getBodyChains()

    local bestArea = nil
    local bestChainIdx = 0
    local bestYield = -1
    local isDeath = false

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("BT")
        bestChainIdx = (Config.get("tr_auto_chain") ~= true) and (tonumber(Config.get("tr_manual_chain")) or 0) or 0
    else
        for idx, area in ipairs(areas) do
            if area.part and mq >= area.reqMainQuest then
                local safeReq = math.max(area.reqStat, area.damage * safetyMult)
                local deathReq = (area.damage > 0) and (area.damage / 10) or area.reqStat
                if bt >= safeReq then
                    if area.give > bestYield then
                        bestYield = area.give
                        bestArea = area
                        bestChainIdx = 0
                        isDeath = false
                    end
                elseif btMode == "Death-Train" and bt >= deathReq then
                    if area.give > bestYield then
                        bestYield = area.give
                        bestArea = area
                        bestChainIdx = 0
                        isDeath = true
                    end
                end
            end
        end

        if Config.get("tr_auto_chain") == true and #chains > 0 then
            for _, ch in ipairs(chains) do
                for areaIdx, area in ipairs(areas) do
                    if area.part and mq >= area.reqMainQuest then
                        local chainReq = (ch.areaStartBT or ch.reqStat or 0) * (2.65 ^ math.max(0, areaIdx - 1))
                        local chainYield = (ch.give or 1) * (2 ^ math.max(0, areaIdx - 1))
                        if chainReq > 0 and bt >= chainReq and chainYield > bestYield then
                            bestYield = chainYield
                            bestArea = area
                            bestChainIdx = ch.id
                            isDeath = false
                        end
                    end
                end
            end
        elseif Config.get("tr_auto_chain") ~= true then
            bestChainIdx = tonumber(Config.get("tr_manual_chain")) or 0
        end
    end

    currentDeathTrainActive = isDeath

    if bestChainIdx > 0 then
        TrainService.applyBodyChainNow(bestChainIdx)
    elseif appliedChainIdx > 0 and Config.get("tr_auto_chain") == true then
        TrainService.applyBodyChainNow(0)
    end

    if bestArea then
        ensureInsideArea(bestArea, "BT")
        if Config.get("tr_dual_bt_fs") == true and findTool("Fist Training2") then
            local db = pickBestDumbbell()
            if db then
                TrainService.applyDumbbellNow(db.id)
            end
            TrainService.equipToolNow("Fist Training2")
            State.setDoing("Dual-Train BT+FS (" .. bestArea.label .. ")", "Train BT+FS")
        else
            State.setDoing(
                string.format("Training BT (%s%s)", bestArea.label, bestChainIdx > 0 and (" + Chain #" .. tostring(bestChainIdx)) or ""),
                "Train BT"
            )
        end
    else
        TrainService.equipToolNow("Push Up")
        State.setCurrentZone("Open Air (Push Up)")
        State.setDoing("Training BT (Push Up)", "Train BT")
    end
end

local function trainPP()
    currentDeathTrainActive = false
    local pp = State.getStat("PP")
    local mq = State.getStat("MainQuestNo")
    local areas = Registry.getTrainingAreas("PP")
    local bestArea = nil

    if Config.get("tr_zone_mode") == "Manual" then
        bestArea = findManualArea("PP")
    else
        for _, area in ipairs(areas) do
            if area.part and pp >= area.reqStat and mq >= area.reqMainQuest then
                if (not bestArea) or (area.give >= bestArea.give) then
                    bestArea = area
                end
            end
        end
    end

    if bestArea then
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
            State.fireRemote({ "Update_Flying_Status", true })
        end
        TrainService.equipToolNow("Meditate")
        State.setCurrentZone(skills.Fly and "Mid-Air Fly PP" or "Meditate")
        State.setDoing("Training PP (Meditate)", "Train PP")
    end
end

local function trainMSorJF(statKey)
    currentDeathTrainActive = false
    local bestWeight = pickBestLegWeight()
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight)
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
            return
        end
    end

    local now = os.clock()
    if (now - lastMsJfAt) >= REMOTE_MS_JF_COOLDOWN then
        lastMsJfAt = now
        if statKey == "MS" then
            State.fireRemote({ "Add_MS_Request" })
        else
            State.fireRemote({ "Add_JF_Request" })
        end
    end
    State.setCurrentZone("Remote " .. statKey .. " (W" .. tostring(bestWeight) .. ")")
    State.setDoing("Training " .. statKey .. " (Remote)", "Train " .. statKey)
end

-- --- Survival, Respawn Recovery & Anti-Grief ---
local function triggerServerHop()
    if (os.clock() - lastHopAt) < 15 then
        return
    end
    lastHopAt = os.clock()
    Watcher.recordAction("HOP", "Anti-Grief server hop triggered")
    notify("Anti-Grief", "Grief threshold reached. Server hopping...", 4, "shield-alert")
    pcall(function()
        local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=50",
            game.PlaceId
        )
        local raw = game:HttpGet(url)
        local decoded = HttpService:JSONDecode(raw)
        if type(decoded) == "table" and type(decoded.data) == "table" then
            for _, srv in ipairs(decoded.data) do
                if srv.id and srv.id ~= game.JobId and (srv.playing or 0) < (srv.maxPlayers or 20) then
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, srv.id, LocalPlayer)
                    return
                end
            end
        end
        TeleportService:Teleport(game.PlaceId, LocalPlayer)
    end)
end

function TrainService.stepSurvival()
    local hum = State.getHumanoid()
    local isCurrentlyDead = State.isDead or (not hum) or (hum.Health <= 0)

    if isCurrentlyDead then
        if not wasDead then
            wasDead = true
            State.recordDeath(currentDeathTrainActive)
            Watcher.recordAction("DEATH", currentDeathTrainActive and "BT Death-Train cycle" or "Player died")
            if Config.get("surv_hop_on_grief") == true and not currentDeathTrainActive then
                local recent = State.getRecentGriefDeaths(Config.get("surv_grief_window"))
                if recent >= (tonumber(Config.get("surv_grief_deaths")) or 3) then
                    triggerServerHop()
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
        appliedWeightIdx = -1
        appliedChainIdx = -1
        appliedDumbbellIdx = -1
        if Config.get("surv_return_spot") == true and State.lastFarmAnchor and State.lastFarmAnchor.cframe then
            Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true })
            if State.lastFarmAnchor.toolName then
                TrainService.equipToolNow(State.lastFarmAnchor.toolName)
            end
            Watcher.recordAction("RESPAWN", "Returned to " .. tostring(State.lastFarmAnchor.zoneLabel))
        end
    end

    local hpPct = State.getHpPercent()
    if Config.get("surv_low_hp_evade") == true and not currentDeathTrainActive then
        local thresh = tonumber(Config.get("surv_low_hp_pct")) or 35
        if not State.isEvading and hpPct <= thresh then
            State.isEvading = true
            if Config.get("surv_evade_dest") == "SafeZone" then
                Movement.tpToSafeZone()
            else
                Movement.tpToHighSky()
            end
            State.setDoing("Evading Low HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
            Watcher.recordAction("EVADE", "Low HP evade triggered at " .. tostring(math.floor(hpPct)) .. "%")
            return true
        elseif State.isEvading then
            if hpPct >= 90 then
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
    else
        State.isEvading = false
    end

    if Config.get("surv_auto_invis") == true then
        local skills = Registry.getUnlockedSkills()
        if skills.Invisible and (os.clock() - lastInvisAt) >= INVIS_COOLDOWN then
            local char = State.getCharacter()
            local head = char and char:FindFirstChild("Head")
            if head and head:IsA("BasePart") and head.Transparency < 0.5 then
                lastInvisAt = os.clock()
                State.fireRemote({ "Skill_Invisible" })
            end
        end
    end

    return false
end

-- --- Concurrent MS/JF Tick ---
function TrainService.stepConcurrentMsJf()
    if Config.get("tr_concurrent_ms_jf") ~= true then
        return
    end
    if Movement.isInSafeZone() then
        return
    end
    local now = os.clock()
    if (now - lastMsJfAt) < REMOTE_MS_JF_COOLDOWN then
        return
    end
    lastMsJfAt = now
    local bestWeight = pickBestLegWeight()
    if bestWeight > 0 then
        TrainService.applyLegWeightNow(bestWeight)
    end
    State.fireRemote({ "Add_MS_Request" })
    State.fireRemote({ "Add_JF_Request" })
end

-- --- Main Step ---
function TrainService.step()
    if Config.get("tr_enabled") ~= true then
        currentDeathTrainActive = false
        return
    end
    local stat = TrainService.resolveTargetStat()
    if not stat then
        currentDeathTrainActive = false
        State.setDoing("Target Queue Complete", "Idle")
        return
    end

    if stat == "FS" then
        trainFS()
    elseif stat == "BT" then
        trainBT()
    elseif stat == "PP" then
        trainPP()
    elseif stat == "MS" or stat == "JF" then
        trainMSorJF(stat)
    end
end

function TrainService.destroy()
    notifier = nil
    currentDeathTrainActive = false
end

return TrainService
