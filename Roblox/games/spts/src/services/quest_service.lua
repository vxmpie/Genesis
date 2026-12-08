-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local QuestService = {}

local lastMainAttemptAt = 0
local lastDailyAttemptAt = 0
local lastCollectionAttemptAt = 0
local lastIndexAttemptAt = 0

-- --- Main Quest Inspection ---
local function getNextMainQuest()
    local qInfo = Registry.getQuestInfo()
    local curNo = State.getStat("MainQuestNo")
    local nextNo = curNo + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    return nextNo, q
end

local function isMainQuestReady(q)
    if type(q) ~= "table" or type(q.Req) ~= "table" then
        return false
    end
    local data = State.getClientData()
    local mq = data and data.QuestData and data.QuestData.MainQuest or nil
    local statFieldMap = {
        FistStrength = "FS",
        BodyToughness = "BT",
        PsychicPower = "PP",
        MovementSpeed = "MS",
        JumpForce = "JF",
    }
    for reqKey, reqVal in pairs(q.Req) do
        if type(reqVal) == "number" and reqVal > 0 then
            local statCode = statFieldMap[reqKey]
            if statCode then
                if State.getStat(statCode) < reqVal then
                    return false
                end
            else
                local cur = (type(mq) == "table" and tonumber(mq[reqKey])) or 0
                if cur < reqVal then
                    return false
                end
            end
        end
    end
    return true
end

function QuestService.getMainQuestSummary()
    local nextNo, q = getNextMainQuest()
    if not q then
        return string.format("Main Quest #%d (Complete / Loading)", State.getStat("MainQuestNo"))
    end
    local parts = {}
    if type(q.Req) == "table" then
        for k, v in pairs(q.Req) do
            if type(v) == "number" and v > 0 then
                table.insert(parts, string.format("%s: %s", tostring(k), State.formatNumber(v)))
            end
        end
    end
    local readyStr = isMainQuestReady(q) and " [READY]" or ""
    return string.format("Quest #%d%s (%s)", nextNo, readyStr, table.concat(parts, ", "))
end

-- --- Manual & Auto Claimers ---
function QuestService.claimMainNow(force)
    local nextNo, q = getNextMainQuest()
    if (not force) and (not isMainQuestReady(q)) then
        return false
    end
    local hrp = State.getHRP()
    local prevCf = hrp and hrp.CFrame or nil
    local sathNpc = nil
    for _, npc in ipairs(Registry.getNPCs()) do
        if string.find(string.lower(npc.name), "sath", 1, true) then
            sathNpc = npc
            break
        end
    end
    if sathNpc and prevCf then
        Movement.tpTo(CFrame.new(sathNpc.position + Vector3.new(0, 3, 4)), { skyPlatform = false })
        task.wait(0.15)
    end
    State.fireRemote({ "QuestTalkStart" })
    task.wait(0.1)
    State.fireRemote({ "QuestTalkEnd", "Sathopian" })
    if prevCf then
        task.wait(0.1)
        Movement.tpTo(prevCf, { skyPlatform = true })
    end
    Watcher.recordAction("QUEST", "Claimed Sath Main Quest #" .. tostring(nextNo))
    return true
end

local function claimPeriodic(remoteTag, dataKey)
    local data = State.getClientData()
    local qd = data and data.QuestData or nil
    local bag = type(qd) == "table" and qd[dataKey] or nil
    if type(bag) ~= "table" then
        return 0
    end
    local info = Registry.getDailyWeeklyInfo()
    local claimed = 0
    for qKey, entry in pairs(bag) do
        if type(entry) == "table" and entry.Claim == false then
            local prog = tonumber(entry.Progress or entry.Cur or entry.Value) or 0
            local req = tonumber(entry.Req or entry.Max or entry.Goal) or 0
            if req <= 0 and type(info) == "table" then
                local meta = info[qKey] or info[tostring(qKey)]
                if type(meta) == "table" then
                    req = tonumber(meta.Req or meta.Goal or meta.Max) or 0
                end
            end
            if req > 0 and prog >= req then
                State.fireRemote({ remoteTag, qKey, "Claim" })
                claimed = claimed + 1
            end
        end
    end
    if claimed > 0 then
        Watcher.recordAction("QUEST", string.format("Claimed %d %s quest(s)", claimed, remoteTag))
    end
    return claimed
end

function QuestService.claimDailyNow()
    return claimPeriodic("DLQ", "DailyQuest")
end

function QuestService.claimWeeklyNow()
    return claimPeriodic("WLQ", "WeeklyQuest")
end

function QuestService.claimCollectionsNow()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 0
    end
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or nil
    local owned = type(data.Items) == "table" and data.Items or {}
    local unlocks = type(data.UnlocksLog) == "table" and data.UnlocksLog.ItemIndex or {}
    local claimed = 0

    if type(cfgItems) == "table" then
        for itemKey, meta in pairs(cfgItems) do
            if owned[itemKey] ~= nil and (type(unlocks) ~= "table" or unlocks[itemKey] ~= true) then
                if type(meta) == "table" and meta.ItemGroup then
                    State.fireRemote({ "Claim_Collection_Reward", tostring(meta.ItemGroup), tostring(itemKey) })
                else
                    State.fireRemote({ "Claim_Collection_Reward", tostring(itemKey) })
                end
                claimed = claimed + 1
            end
        end
    end
    if claimed > 0 then
        Watcher.recordAction("COLLECTION", string.format("Claimed %d collection reward(s)", claimed))
    end
    return claimed
end

function QuestService.claimIndexSetsNow()
    local data = State.getClientData()
    local setInfo = Registry.getSetInfo()
    if type(data) ~= "table" or type(setInfo) ~= "table" then
        return 0
    end
    local claimedSets = type(data.UnlocksLog) == "table" and data.UnlocksLog.SetItemLog or {}
    local ownedItems = type(data.Items) == "table" and data.Items or {}
    local claimed = 0

    for setId, meta in pairs(setInfo) do
        local already = type(claimedSets) == "table" and (claimedSets[setId] == true or claimedSets[tostring(setId)] == true)
        if not already and type(meta) == "table" then
            local reqItems = meta.Items or meta.SetItems or meta.Req
            if type(reqItems) == "table" then
                local allOwned = true
                local count = 0
                for _, reqKey in pairs(reqItems) do
                    count = count + 1
                    if ownedItems[reqKey] == nil then
                        allOwned = false
                        break
                    end
                end
                if count > 0 and allOwned then
                    State.fireRemote({ "Claim_SetItem_Reward", setId })
                    claimed = claimed + 1
                end
            end
        end
    end
    if claimed > 0 then
        Watcher.recordAction("INDEX", string.format("Claimed %d Hunt Index set(s)", claimed))
    end
    return claimed
end

-- --- Auto Step ---
function QuestService.stepAuto()
    local now = os.clock()
    if Config.get("q_auto_main") == true and (now - lastMainAttemptAt) >= 4.0 then
        local _, q = getNextMainQuest()
        if isMainQuestReady(q) then
            lastMainAttemptAt = now
            QuestService.claimMainNow(false)
        end
    end
    if (now - lastDailyAttemptAt) >= 8.0 then
        lastDailyAttemptAt = now
        if Config.get("q_auto_daily") == true then
            QuestService.claimDailyNow()
        end
        if Config.get("q_auto_weekly") == true then
            QuestService.claimWeeklyNow()
        end
    end
    if Config.get("q_auto_collection") == true and (now - lastCollectionAttemptAt) >= 12.0 then
        lastCollectionAttemptAt = now
        QuestService.claimCollectionsNow()
    end
    if Config.get("q_auto_index") == true and (now - lastIndexAttemptAt) >= 15.0 then
        lastIndexAttemptAt = now
        QuestService.claimIndexSetsNow()
    end
end

function QuestService.destroy()
end

return QuestService
