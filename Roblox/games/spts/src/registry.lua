-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local State = require("state")

-- --- Module ---
local Registry = {}
local LocalPlayer = Players.LocalPlayer

local cachedModules = {}
local requireRetryAt = {}
local lastTrainingReqAt = 0
local cache = {
    training = {},
    trainingVerified = {},
    legWeights = nil,
    legWeightReqs = {},
    dumbbells = nil,
    chains = nil,
    monsterZones = nil,
    packs = nil,
    shopItems = nil,
    npcs = nil,
    afkPads = nil,
    skills = nil,
    skillsAt = 0,
    skillsKey = nil,
    weekendStatus = nil,
    weekendStatusAt = 0,
    liveEvents = nil,
    liveEventsAt = 0,
    coldRateCache = {},
    bestAuraPctCache = { at = 0, byStat = {} },
    empiricalCadence = {
        path = "GenesisHub/cache/empirical_cadence.json",
        loaded = false,
        dirty = false,
        lastSaveAt = 0,
        entries = {},
    },
}

-- --- Safe Native Module Loader ---
local function getThreadIdentity()
    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
    if type(getter) == "function" then
        local okId, id = pcall(getter)
        if okId and type(id) == "number" then
            return id
        end
    end
    return nil
end

local function restoreThreadIdentity(prevId)
    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
    if type(setter) ~= "function" then
        return
    end
    local target = math.max(prevId or 8, 8)
    if pcall(setter, target) then
        return
    end
    if prevId and prevId ~= target and pcall(setter, prevId) then
        return
    end
    pcall(setter, 8)
end

local function safeRequire(key, finderFn)
    if cachedModules[key] ~= nil then
        return cachedModules[key]
    end
    if requireRetryAt[key] and os.clock() < requireRetryAt[key] then
        return nil
    end
    local ok, inst = pcall(finderFn)
    if not ok or not inst then
        requireRetryAt[key] = os.clock() + 5
        return nil
    end
    local prevId = getThreadIdentity()
    local okReq, mod = pcall(require, inst)
    restoreThreadIdentity(prevId)
    if okReq and type(mod) == "table" then
        requireRetryAt[key] = nil
        cachedModules[key] = mod
        return mod
    end
    requireRetryAt[key] = os.clock() + 5
    return nil
end

function Registry.getCDS()
    return safeRequire("CDS", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return mods and mods:FindFirstChild("ClientDataStorage_Module")
    end)
end

function Registry.getItemConfig()
    return safeRequire("ItemConfig", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return (mods and mods:FindFirstChild("ItemConfig"))
            or ReplicatedStorage:FindFirstChild("ItemConfig", true)
    end)
end

function Registry.getItemShopConfig()
    return safeRequire("ItemShopConfig", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return (mods and mods:FindFirstChild("ItemShopConfig"))
            or ReplicatedStorage:FindFirstChild("ItemShopConfig", true)
    end)
end

function Registry.getSpecialSkillConfig()
    return safeRequire("SpecialSkillConfig", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return (mods and mods:FindFirstChild("SpecialSkillConfig"))
            or ReplicatedStorage:FindFirstChild("SpecialSkillConfig", true)
    end)
end

function Registry.getSpecialQuestConfig()
    return safeRequire("SpecialQuestConfig", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return (mods and mods:FindFirstChild("SpecialQuestConfig"))
            or ReplicatedStorage:FindFirstChild("SpecialQuestConfig", true)
    end)
end

function Registry.getSpecialLiveLock()
    return safeRequire("SpecialLiveLock", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        local ss = mods and mods:FindFirstChild("SpecialSkill")
        return (ss and ss:FindFirstChild("SpecialLiveLock"))
            or ReplicatedStorage:FindFirstChild("SpecialLiveLock", true)
    end)
end

function Registry.getSpecialSets()
    return safeRequire("SpecialSets", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        local ss = mods and mods:FindFirstChild("SpecialSkill")
        return (ss and ss:FindFirstChild("SpecialSets"))
            or ReplicatedStorage:FindFirstChild("SpecialSets", true)
    end)
end

function Registry.getSpecialNpcConfig()
    return safeRequire("SpecialNpcConfig", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        local sn = mods and mods:FindFirstChild("SpecialNpc")
        return (sn and sn:FindFirstChild("SpecialNpcConfig"))
            or ReplicatedStorage:FindFirstChild("SpecialNpcConfig", true)
    end)
end

function Registry.getEventHub()
    return safeRequire("EventHub", function()
        local mods = ReplicatedStorage:FindFirstChild("Modules")
        return (mods and mods:FindFirstChild("EventHub"))
            or ReplicatedStorage:FindFirstChild("EventHub", true)
    end)
end

function Registry.getRemoteController()
    return safeRequire("RemoteController", function()
        local ps = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
        local ls = ps and ps:FindFirstChild("LocalScript")
        return (ls and ls:FindFirstChild("ClientRemoteController_Module"))
            or (ps and ps:FindFirstChild("ClientRemoteController_Module", true))
    end)
end

-- --- Initialization & Refresh ---
function Registry.ensurePopulated()
    local cds = Registry.getCDS()
    local rc = Registry.getRemoteController()
    Registry.getSpecialSkillConfig()
    Registry.getItemConfig()
    Registry.getItemShopConfig()
    Registry.getSpecialQuestConfig()
    Registry.getSpecialLiveLock()
    Registry.getSpecialSets()
    Registry.getSpecialNpcConfig()
    if not cds or not cds.FS_Training then
        State.fireRemote({ "RequestTrainingData" })
    end
    local hasQuestInfo = (type(cds) == "table" and type(cds.Quest_INFO) == "table")
        or (type(rc) == "table" and type(rc.Quest_INFO) == "table")
    local hasPeriodicInfo = (type(cds) == "table" and type(cds.DailyandWeekliQuest_INFO) == "table")
    if not hasPeriodicInfo and cds and cds.FS_Training then
        State.fireRemote({ "RequestTrainingData" })
    end
    if not hasQuestInfo or not hasPeriodicInfo then
        State.fireRemote({ "RequestQuestInfo" })
    end
end

function Registry.getQuestDataStatus()
    local cds = Registry.getCDS()
    local rc = Registry.getRemoteController()
    local questInfoLoaded = (type(cds) == "table" and type(cds.Quest_INFO) == "table" and next(cds.Quest_INFO) ~= nil)
        or (type(rc) == "table" and type(rc.Quest_INFO) == "table" and next(rc.Quest_INFO) ~= nil)
    local periodicInfoLoaded = (type(cds) == "table" and type(cds.DailyandWeekliQuest_INFO) == "table" and next(cds.DailyandWeekliQuest_INFO) ~= nil)
    local data = State.getClientData()
    local clientDataLoaded = (type(data) == "table" and type(data.QuestData) == "table")
    return {
        questInfoLoaded = questInfoLoaded == true,
        periodicInfoLoaded = periodicInfoLoaded == true,
        clientDataLoaded = clientDataLoaded == true,
    }
end

function Registry.refresh()
    requireRetryAt = {}
    cache.training = {}
    cache.trainingVerified = {}
    cache.legWeights = nil
    cache.legWeightReqs = {}
    cache.dumbbells = nil
    cache.chains = nil
    cache.monsterZones = nil
    cache.packs = nil
    cache.shopItems = nil
    cache.npcs = nil
    cache.afkPads = nil
    cache.weekendStatus = nil
    cache.weekendStatusAt = 0
    cache.liveEvents = nil
    cache.liveEventsAt = 0
    cache.coldRateCache = {}
    cache.bestAuraPctCache = { at = 0, byStat = {} }
    Registry.invalidateSkillCache()
    Registry.ensurePopulated()
end

function Registry.invalidateSkillCache()
    cache.skills = nil
    cache.skillsAt = 0
    cache.skillsKey = nil
end

-- --- Safe Stand CFrame Calculator ---
local function unwrapItemQty(v)
    if type(v) == "table" then
        return tonumber(v.Amount or v.Qty or v.Count or v.amount or v.qty or v.count) or 0
    end
    return tonumber(v) or 0
end

function Registry.computeSafeStandCFrame(part, statKey)
    if not part or not part:IsA("BasePart") then
        return nil, false
    end
    local pos = part.Position
    local size = part.Size
    local nameLower = string.lower(part.Name)
    local parent = part.Parent

    if statKey == "FS" and parent then
        local innerStar = nil
        for _, sib in ipairs(parent:GetChildren()) do
            if sib:IsA("BasePart") and sib ~= part and sib.CanCollide then
                local dist = (sib.Position - pos).Magnitude
                if dist < math.max(size.X, size.Y, size.Z) * 0.6 then
                    innerStar = sib
                    break
                end
            end
        end
        if innerStar or string.find(nameLower, "star", 1, true) then
            local refPart = innerStar or part
            local radius = math.max(refPart.Size.Y * 0.5, 2)
            local targetY = math.min(refPart.Position.Y + radius + 3.5, pos.Y + (size.Y * 0.5) - 2.0)
            return CFrame.new(pos.X, targetY, pos.Z), true
        end
    end

    if statKey == "BT" then
        if string.find(nameLower, "tornado", 1, true) or pos.Y > 650 then
            return CFrame.new(pos.X, pos.Y, pos.Z), true
        end
        local rayParams = RaycastParams.new()
        rayParams.FilterType = Enum.RaycastFilterType.Exclude
        local ignore = { part }
        local char = State.getCharacter()
        if char then
            table.insert(ignore, char)
        end
        for _, p in ipairs(Players:GetPlayers()) do
            local pChar = p.Character
            if pChar and pChar ~= char then
                table.insert(ignore, pChar)
            end
        end
        rayParams.FilterDescendantsInstances = ignore
        local origin = Vector3.new(pos.X, pos.Y + (size.Y * 0.45), pos.Z)
        local hit = Workspace:Raycast(origin, Vector3.new(0, -(size.Y + 25), 0), rayParams)
        if hit and hit.Instance and hit.Instance.CanCollide == true and hit.Position.Y >= (pos.Y - size.Y * 0.5) and hit.Position.Y <= (pos.Y + size.Y * 0.5) then
            return CFrame.new(pos.X, hit.Position.Y + 3.0, pos.Z), false
        end
        return CFrame.new(pos.X, pos.Y, pos.Z), true
    end

    if statKey == "PP" then
        local floorY = pos.Y - (size.Y * 0.5) + 3.0
        local maxY = pos.Y + (size.Y * 0.5) - 1.5
        local standY = math.min(floorY, maxY)
        return CFrame.new(pos.X, standY, pos.Z), true
    end

    return CFrame.new(pos.X, pos.Y + 2.5, pos.Z), (not part.CanCollide)
end

-- --- Known Friendly Names & Verified Leg Weight Thresholds ---
local FRIENDLY_AREA_NAMES = {
    FS = {
        [1] = "Open Air Punch",
        [2] = "The Rock",
        [3] = "The Crystal",
        [4] = "Blue Sky Orb",
        [5] = "Green Sky Orb",
        [6] = "Red Sky Orb",
    },
    BT = {
        [1] = "Ice Bath",
        [2] = "Fire Pit",
        [3] = "Iceberg",
        [4] = "Tornado",
        [5] = "Volcano",
        [6] = "Hellfire Pit",
        [7] = "Green Acid Pool",
        [8] = "Red Acid Pool",
    },
    PP = {
        [1] = "Meditate",
        [2] = "Air Meditate",
        [3] = "First Lawn",
        [4] = "Second Lawn",
        [5] = "Bridge",
        [6] = "Waterfall",
        [7] = "Spirit Lantern",
        [8] = "Yin Yang Lawn",
        [9] = "Life Tree",
        [10] = "Mind Moai",
        [11] = "Spirit Gate",
        [12] = "Crescent Moon",
    },
}

local LEG_WEIGHT_REQS = {
    [1] = { ms = 100, jf = 500 },
    [2] = { ms = 5000, jf = 10000 },
    [3] = { ms = 10000, jf = 20000 },
    [4] = { ms = 50000, jf = 50000 },
    [5] = { ms = 250000, jf = 250000 },
    [6] = { ms = 1000000, jf = 1000000 },
    [7] = { ms = 5000000, jf = 5000000 },
    [8] = { ms = 25000000, jf = 25000000 },
    [9] = { ms = 100000000, jf = 100000000 },
}

local STAT_FIELD_TO_CODE = {
    FistStrength = "FS",
    BodyToughness = "BT",
    PsychicPower = "PP",
    MovementSpeed = "MS",
    JumpForce = "JF",
    FS = "FS",
    BT = "BT",
    PP = "PP",
    MS = "MS",
    JF = "JF",
}

local QUEST_META_KEYS = {
    HeaderTxt = true,
    Header = true,
    Title = true,
    Desc = true,
    Description = true,
    Reward = true,
    MainQuest = true,
    QuestNo = true,
    No = true,
}

-- --- Training Areas Discovery ---
local function extractReqStat(reqTbl, statKey)
    if type(reqTbl) ~= "table" then
        return 0, 0
    end
    local statFieldMap = {
        FS = "FistStrength",
        BT = "BodyToughness",
        PP = "PsychicPower",
        MS = "MovementSpeed",
        JF = "JumpForce",
    }
    local field = statFieldMap[statKey]
    local statReq = tonumber(reqTbl[field] or reqTbl[statKey]) or 0
    local mqReq = tonumber(reqTbl.MainQuest or reqTbl.QuestNo) or 0
    return statReq, mqReq
end

local function formatAreaLabel(statKey, baseName, statReq, give)
    local meta = {}
    if statReq > 0 then
        table.insert(meta, State.formatNumber(statReq))
    end
    if give > 0 then
        table.insert(meta, "x" .. State.formatNumber(give))
    end
    if #meta > 0 then
        return string.format("[%s] %s (%s)", statKey, baseName, table.concat(meta, ", "))
    end
    return string.format("[%s] %s", statKey, baseName)
end

local function isNearAnyPosition(pos, positions, radius)
    for _, existing in ipairs(positions) do
        if (pos - existing).Magnitude <= radius then
            return true
        end
    end
    return false
end

function Registry.getTrainingAreas(statKey)
    if cache.trainingVerified[statKey] == true and cache.training[statKey] and #cache.training[statKey] > 0 then
        return cache.training[statKey]
    end
    local list = {}
    local seenParts = {}
    local cdsPositions = {}
    local cds = Registry.getCDS()
    local tblKey = statKey .. "_Training"
    local rawTbl = cds and cds[tblKey] or nil
    local friendlyMap = FRIENDLY_AREA_NAMES[statKey] or {}
    local loadedCdsCount = 0

    if type(rawTbl) ~= "table" or next(rawTbl) == nil then
        local now = os.clock()
        if (now - lastTrainingReqAt) >= 3 then
            lastTrainingReqAt = now
            State.fireRemote({ "RequestTrainingData" })
        end
    end

    if type(rawTbl) == "table" then
        for idx, entry in pairs(rawTbl) do
            if type(entry) == "table" then
                local req = type(entry.Req) == "table" and entry.Req or {}
                local part = req.BeInPart
                if typeof(part) == "Instance" and part:IsA("BasePart") then
                    seenParts[part] = true
                    table.insert(cdsPositions, part.Position)
                else
                    part = nil
                end
                local statReq, mqReq = extractReqStat(req, statKey)
                local give = tonumber(entry.Give or entry.GiveMulti or entry.Multi) or 0
                local dmg = tonumber(entry.Damage or entry.Dmg) or 0
                local numIdx = tonumber(idx) or 0
                local baseName = tostring(entry.Name or entry.name or entry.AreaName or friendlyMap[numIdx] or (part and part.Name) or (statKey .. " #" .. tostring(idx)))
                local label = formatAreaLabel(statKey, baseName, statReq, give)
                loadedCdsCount = loadedCdsCount + 1
                table.insert(list, {
                    id = numIdx,
                    rawKey = idx,
                    stat = statKey,
                    name = baseName,
                    label = label,
                    part = part,
                    reqStat = statReq,
                    reqMainQuest = mqReq,
                    reqs = req,
                    give = give,
                    damage = dmg,
                    afk = entry.AFK == true,
                    verified = true,
                    raw = entry,
                })
            end
        end
    end

    local map = Workspace:FindFirstChild("Map")
    local collisions = map and map:FindFirstChild("Training_Collisions")
    if collisions then
        local folderHints = {
            FS = { "FS", "Fist", "Star" },
            BT = { "BT", "Body" },
            PP = { "PP", "Psychic" },
        }
        local hints = folderHints[statKey] or {}
        for _, child in ipairs(collisions:GetChildren()) do
            local matched = false
            local cname = string.lower(child.Name)
            for _, h in ipairs(hints) do
                if string.find(cname, string.lower(h), 1, true) then
                    matched = true
                    break
                end
            end
            if matched then
                for _, desc in ipairs(child:GetDescendants()) do
                    if desc:IsA("BasePart")
                        and not desc.CanCollide
                        and not seenParts[desc]
                        and not isNearAnyPosition(desc.Position, cdsPositions, 15)
                        and string.find(string.lower(desc.Name), "training", 1, true)
                    then
                        seenParts[desc] = true
                        table.insert(cdsPositions, desc.Position)
                        local baseName = child.Name .. " - " .. desc.Name
                        table.insert(list, {
                            id = #list + 1,
                            rawKey = desc.Name,
                            stat = statKey,
                            name = baseName,
                            label = formatAreaLabel(statKey, baseName, 0, 0),
                            part = desc,
                            reqStat = math.huge,
                            reqMainQuest = 0,
                            reqs = nil,
                            give = 0,
                            damage = 0,
                            afk = true,
                            verified = false,
                            raw = nil,
                        })
                    end
                end
            end
        end
    end

    table.sort(list, function(a, b)
        if a.give ~= b.give then
            return a.give < b.give
        end
        if a.reqStat ~= b.reqStat then
            return a.reqStat < b.reqStat
        end
        return a.id < b.id
    end)

    cache.training[statKey] = list
    if loadedCdsCount > 0 then
        cache.trainingVerified[statKey] = true
    end
    return list
end

function Registry.canUseTrainingArea(area, statKey)
    if type(area) ~= "table" or area.verified ~= true or not area.part then
        return false
    end
    if State.getStat("MainQuestNo") < (tonumber(area.reqMainQuest) or 0) then
        return false
    end
    if State.getStat(statKey) < (tonumber(area.reqStat) or 0) then
        return false
    end
    if type(area.reqs) == "table" then
        local clientData = State.getClientData() or (_G and _G.ClientPlrData)
        for k, v in pairs(area.reqs) do
            if k ~= "BeInPart" and k ~= "MainQuest" and k ~= "QuestNo" and type(v) == "number" then
                local statCode = STAT_FIELD_TO_CODE[k]
                local cur = nil
                if statCode then
                    cur = State.getStat(statCode)
                elseif type(clientData) == "table" then
                    cur = tonumber(clientData[k])
                end
                if (cur or 0) < v then
                    return false
                end
            end
        end
    end
    return true
end

-- --- Leg Weights, Dumbbells & Body Chains ---
local LEG_WEIGHT_CDS_KEYS = {
    "Weight_INFO",
    "LegWeights",
    "Weight_Training",
    "EquipWeight_INFO",
    "MS_Weight",
}

local function extractLegWeightReqsFromCds()
    local cds = Registry.getCDS()
    if type(cds) ~= "table" then
        return nil
    end
    for _, key in ipairs(LEG_WEIGHT_CDS_KEYS) do
        local rawTbl = cds[key]
        if type(rawTbl) == "table" and next(rawTbl) ~= nil then
            for idx, entry in pairs(rawTbl) do
                local numIdx = tonumber(idx)
                if numIdx and numIdx >= 1 and type(entry) == "table" then
                    local reqTbl = type(entry.Req) == "table" and entry.Req or entry
                    local msReq = tonumber(reqTbl.MovementSpeed or reqTbl.MS or entry.ReqMS or entry.Req or entry.ReqStat) or 0
                    local jfReq = tonumber(reqTbl.JumpForce or reqTbl.JF or entry.ReqJF or entry.Req or entry.ReqStat) or 0
                    if msReq > 0 or jfReq > 0 then
                        cache.legWeightReqs[numIdx] = {
                            ms = msReq > 0 and msReq or jfReq,
                            jf = jfReq > 0 and jfReq or msReq,
                        }
                    end
                end
            end
            return rawTbl
        end
    end
    return nil
end

local function isMassOnlyWeightLabel(low)
    local hasMass = string.find(low, "lb", 1, true) ~= nil
        or string.find(low, "kg", 1, true) ~= nil
        or string.find(low, "ton", 1, true) ~= nil
    if not hasMass then
        return false
    end
    local hasReqCue = string.find(low, "req", 1, true) ~= nil
        or string.find(low, "need", 1, true) ~= nil
        or string.find(low, "ms", 1, true) ~= nil
        or string.find(low, "jf", 1, true) ~= nil
        or string.find(low, "speed", 1, true) ~= nil
        or string.find(low, "jump", 1, true) ~= nil
    return not hasReqCue
end

function Registry.getLegWeightReq(tier)
    local t = tonumber(tier) or 0
    if t <= 0 then
        return 0, 0
    end
    local dyn = cache.legWeightReqs[t]
    if type(dyn) == "table" and ((tonumber(dyn.ms) or 0) > 0 or (tonumber(dyn.jf) or 0) > 0) then
        local ms = tonumber(dyn.ms) or tonumber(dyn.jf) or 0
        local jf = tonumber(dyn.jf) or tonumber(dyn.ms) or 0
        return ms, jf
    end
    local known = LEG_WEIGHT_REQS[t]
    if known then
        return known.ms, known.jf
    end
    local extra = 100000000 * (5 ^ math.max(1, t - 9))
    return extra, extra
end

function Registry.getLegWeights()
    if cache.legWeights and #cache.legWeights > 0 then
        return cache.legWeights
    end
    local list = {}
    local seenIds = {}
    local cdsWeightTbl = extractLegWeightReqsFromCds()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local wf = sg and sg:FindFirstChild("WeightFrame")
    if wf then
        for _, child in ipairs(wf:GetDescendants()) do
            if child:IsA("TextButton") or child:IsA("ImageButton") then
                local tierNum = tonumber(string.match(child.Name, "%d+"))
                if tierNum and tierNum >= 2 then
                    local idx = tierNum - 1
                    if not seenIds[idx] then
                        seenIds[idx] = true
                        local txt = child:IsA("TextButton") and (child.Text or "") or ""
                        local parsedMS = 0
                        local parsedJF = 0
                        local parsedBoth = 0
                        for _, sub in ipairs(child:GetDescendants()) do
                            if sub:IsA("TextLabel") and sub.Text and #sub.Text > 0 then
                                local low = string.lower(sub.Text)
                                local hasMs = string.find(low, "ms", 1, true) ~= nil or string.find(low, "speed", 1, true) ~= nil
                                local hasJf = string.find(low, "jf", 1, true) ~= nil or string.find(low, "jump", 1, true) ~= nil
                                local hasReq = string.find(low, "req", 1, true) ~= nil or string.find(low, "need", 1, true) ~= nil
                                if (hasMs or hasJf or hasReq) and not isMassOnlyWeightLabel(low) then
                                    local stripped = string.gsub(sub.Text, "[%d%.]+%s*[A-Za-z]*%s*[Ll][Bb][Ss]?", "")
                                    stripped = string.gsub(stripped, "[%d%.]+%s*[A-Za-z]*%s*[Kk][Gg][Ss]?", "")
                                    stripped = string.gsub(stripped, "[%d%.]+%s*[A-Za-z]*%s*[Tt][Oo][Nn][Ss]?", "")
                                    local token = string.match(stripped, "[Rr][Ee][Qq][^%d]*([%d%.]+[A-Za-z]*)")
                                        or string.match(stripped, "[Nn][Ee][Ee][Dd][^%d]*([%d%.]+[A-Za-z]*)")
                                        or string.match(stripped, "([%d%.]+[A-Za-z]*)%s*[Mm][Ss]")
                                        or string.match(stripped, "([%d%.]+[A-Za-z]*)%s*[Jj][Ff]")
                                        or string.match(stripped, "([%d%.]+[A-Za-z]*)%s*[Ss][Pp][Ee][Ee][Dd]")
                                        or string.match(stripped, "([%d%.]+[A-Za-z]*)%s*[Jj][Uu][Mm][Pp]")
                                        or string.match(stripped, "([%d%.]+[A-Za-z]*)")
                                    local parsed = State.parseShorthand(token or "")
                                    if parsed > 0 then
                                        if hasMs and not hasJf then
                                            if parsed > parsedMS then
                                                parsedMS = parsed
                                            end
                                        elseif hasJf and not hasMs then
                                            if parsed > parsedJF then
                                                parsedJF = parsed
                                            end
                                        elseif parsed > parsedBoth then
                                            parsedBoth = parsed
                                        end
                                    end
                                end
                                if #txt == 0 then
                                    txt = sub.Text
                                end
                            end
                        end
                        if cache.legWeightReqs[idx] == nil and (parsedMS > 0 or parsedJF > 0 or parsedBoth > 0) then
                            local msVal = parsedMS > 0 and parsedMS or (parsedBoth > 0 and parsedBoth or parsedJF)
                            local jfVal = parsedJF > 0 and parsedJF or (parsedBoth > 0 and parsedBoth or parsedMS)
                            cache.legWeightReqs[idx] = { ms = msVal, jf = jfVal }
                        end
                        local reqMS, reqJF = Registry.getLegWeightReq(idx)
                        table.insert(list, {
                            id = idx,
                            label = (#txt > 0) and txt or ("Weight Tier " .. tostring(idx)),
                            reqMS = reqMS,
                            reqJF = reqJF,
                            reqStat = math.max(reqMS, reqJF),
                            button = child,
                        })
                    end
                end
            end
        end
    end
    if type(cdsWeightTbl) == "table" then
        for idx, entry in pairs(cdsWeightTbl) do
            local numIdx = tonumber(idx)
            if numIdx and numIdx >= 1 and not seenIds[numIdx] and type(entry) == "table" then
                seenIds[numIdx] = true
                local reqMS, reqJF = Registry.getLegWeightReq(numIdx)
                local lbl = tostring(entry.Name or entry.Label or ("Weight Tier " .. tostring(numIdx)))
                table.insert(list, {
                    id = numIdx,
                    label = lbl,
                    reqMS = reqMS,
                    reqJF = reqJF,
                    reqStat = math.max(reqMS, reqJF),
                    button = nil,
                })
            end
        end
    end
    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    cache.legWeights = list
    return list
end

local function readWeightTable(cdsKey, frameName, prefix)
    local list = {}
    local cds = Registry.getCDS()
    local rawTbl = cds and cds[cdsKey] or nil
    local labelMap = {}

    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local frame = sg and sg:FindFirstChild(frameName)
    if frame then
        for _, child in ipairs(frame:GetDescendants()) do
            if child:IsA("TextButton") then
                local n = tonumber(string.match(child.Name, "%d+"))
                if n and n >= 2 and child.Text and #child.Text > 0 then
                    labelMap[n - 1] = child.Text
                end
            end
        end
    end

    if type(rawTbl) == "table" then
        for idx, entry in pairs(rawTbl) do
            local numIdx = tonumber(idx)
            if numIdx and type(entry) == "table" then
                local rawReqNum = (type(entry.Req) == "number") and entry.Req or nil
                local req = tonumber(rawReqNum or entry.ReqStat or entry.FistStrength or entry.BodyToughness or entry.AreaStartBT) or 0
                if type(entry.Req) == "table" then
                    req = tonumber(entry.Req.FistStrength or entry.Req.BodyToughness) or req
                end
                local give = tonumber(entry.Give or entry.GiveMulti or entry.Multi) or 0
                local reqMulti = tonumber(entry.ReqMulti) or 0
                local areaStartBT = tonumber(entry.AreaStartBT) or req
                local reqGrowth = tonumber(entry.ReqGrowth) or 2.65
                local giveGrowth = tonumber(entry.GiveGrowth) or 2
                local reqMainQuest = (type(entry.Req) == "table" and tonumber(entry.Req.MainQuest)) or 0
                local label = tostring(entry.Name or labelMap[numIdx] or (prefix .. " #" .. tostring(numIdx)))
                table.insert(list, {
                    id = numIdx,
                    label = label,
                    reqStat = req,
                    reqMulti = reqMulti,
                    areaStartBT = areaStartBT,
                    reqGrowth = reqGrowth,
                    giveGrowth = giveGrowth,
                    reqMainQuest = reqMainQuest,
                    give = give,
                    raw = entry,
                })
            end
        end
    end

    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    return list
end

function Registry.getDumbbells()
    if cache.dumbbells and #cache.dumbbells > 0 then
        return cache.dumbbells
    end
    cache.dumbbells = readWeightTable("FS_Weight", "FistUpgradeFrame", "Dumbbell")
    return cache.dumbbells
end

function Registry.getBodyChains()
    if cache.chains and #cache.chains > 0 then
        return cache.chains
    end
    cache.chains = readWeightTable("BT_Weight", "BTWeightFrame", "Chain")
    return cache.chains
end

-- --- Monster Zones & Live Monsters ---
function Registry.getMonsterZones()
    if cache.monsterZones and #cache.monsterZones > 0 then
        return cache.monsterZones
    end
    local list = {}
    local spawns = Workspace:FindFirstChild("MonsterSpawns")
    local cds = Registry.getCDS()
    local areaInfo = cds and cds.NPC_Area_INFO or {}
    local setInfo = cds and cds.Set_INFO or {}
    local evHub = Registry.getEventHub()
    local evSets = type(evHub) == "table" and type(evHub.Sets) == "table" and evHub.Sets or nil

    if spawns then
        for _, zoneFolder in ipairs(spawns:GetChildren()) do
            local id = tonumber(zoneFolder.Name)
            local center = zoneFolder:FindFirstChild("CenterPart")
            if id and center and center:IsA("BasePart") then
                local info = type(areaInfo) == "table" and (areaInfo[id] or areaInfo[tostring(id)]) or nil
                local sInfo = type(setInfo) == "table" and (setInfo[id] or setInfo[tostring(id)]) or nil
                local evSet = evSets and (evSets[id] or evSets[tostring(id)]) or nil
                local bt = tonumber(center:GetAttribute("BT")) or (type(info) == "table" and tonumber(info.BT)) or 0
                local pp = tonumber(center:GetAttribute("PP")) or (type(info) == "table" and tonumber(info.PP)) or 0
                local tp = tonumber(center:GetAttribute("TP")) or (type(info) == "table" and tonumber(info.TP)) or 0
                local fs = tonumber(center:GetAttribute("FS")) or (type(info) == "table" and tonumber(info.FS)) or 0
                local hp = tonumber(center:GetAttribute("HP")) or (type(info) == "table" and tonumber(info.HP)) or 0
                local rawRh = tonumber(center:GetAttribute("RH"))
                local rh = (rawRh and rawRh >= 1) and rawRh or 5
                local areaName = (type(info) == "table" and (info.Name or info.NPCName)) or (type(evSet) == "table" and evSet.Location) or ("Zone " .. tostring(id))
                local monsterName = (type(sInfo) == "table" and (sInfo.Name or sInfo.Title)) or (type(evSet) == "table" and evSet.Name) or areaName
                local isEventZone = (evSet ~= nil) or (id >= 100)
                local eventName = (type(evSet) == "table" and evSet.Event) and tostring(evSet.Event) or nil
                local displayName = (tostring(monsterName) ~= tostring(areaName))
                    and (tostring(monsterName) .. " - " .. tostring(areaName))
                    or tostring(monsterName)
                local statTag = ""
                if tp > 0 then
                    statTag = string.format(" (TP:%s / PP:%s)", State.formatNumber(tp), State.formatNumber(pp))
                elseif bt > 0 or pp > 0 then
                    statTag = string.format(" (BT:%s / PP:%s)", State.formatNumber(bt), State.formatNumber(pp))
                end
                local maxSpawnDist = 0
                for _, spawnChild in ipairs(zoneFolder:GetChildren()) do
                    if spawnChild ~= center and spawnChild:IsA("BasePart") then
                        local d = (spawnChild.Position - center.Position).Magnitude
                        if d > maxSpawnDist then
                            maxSpawnDist = d
                        end
                    elseif spawnChild ~= center and spawnChild:IsA("Model") then
                        local sp = spawnChild.PrimaryPart or spawnChild:FindFirstChildWhichIsA("BasePart", true)
                        if sp then
                            local d = (sp.Position - center.Position).Magnitude
                            if d > maxSpawnDist then
                                maxSpawnDist = d
                            end
                        end
                    end
                end
                local spawnRadius = math.max(110, maxSpawnDist + 45)
                table.insert(list, {
                    id = id,
                    name = tostring(monsterName),
                    monsterName = tostring(monsterName),
                    areaName = tostring(areaName),
                    label = string.format("Zone %d: %s%s", id, displayName, statTag),
                    centerPart = center,
                    position = center.Position,
                    spawnRadius = spawnRadius,
                    bt = bt,
                    pp = pp,
                    tp = tp,
                    fs = fs,
                    hp = hp,
                    rh = rh,
                    isEventZone = isEventZone,
                    eventName = eventName,
                    folder = zoneFolder,
                })
            end
        end
    end

    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    cache.monsterZones = list
    return list
end

function Registry.getHuntIndexStatus()
    local cds = Registry.getCDS()
    local setInfo = cds and cds.Set_INFO or nil
    local evHub = Registry.getEventHub()
    local evSets = type(evHub) == "table" and type(evHub.Sets) == "table" and evHub.Sets or nil
    if type(setInfo) ~= "table" and type(evSets) ~= "table" then
        return {}
    end
    local areaInfo = cds and cds.NPC_Area_INFO or {}
    local data = State.getClientData()
    local claimedSets = type(data) == "table" and type(data.UnlocksLog) == "table" and data.UnlocksLog.SetItemLog or {}
    local ownedItems = type(data) == "table" and type(data.Items) == "table" and data.Items or {}

    local list = {}
    local seenIds = {}

    local function pushSetEntry(rawId, meta, isEventSet)
        local id = tonumber(rawId)
        if not id or seenIds[id] or type(meta) ~= "table" then
            return
        end
        if isEventSet and meta.Show == false then
            return
        end
        seenIds[id] = true
        local aInfo = type(areaInfo) == "table" and (areaInfo[id] or areaInfo[tostring(id)]) or nil
        local areaName = (type(aInfo) == "table" and (aInfo.Name or aInfo.NPCName)) or meta.Location or ("Zone " .. tostring(id))
        local setName = tostring(meta.Name or meta.Title or areaName)
        local reqItems = meta.SetItems or meta.Items or meta.Req
        local total = 0
        local owned = 0
        local missingPieces = {}
        if type(reqItems) == "table" then
            for _, reqKey in pairs(reqItems) do
                total = total + 1
                if unwrapItemQty(ownedItems[reqKey]) > 0 then
                    owned = owned + 1
                else
                    table.insert(missingPieces, tostring(reqKey))
                end
            end
        end
        local claimed = type(claimedSets) == "table"
            and (claimedSets[tostring(id)] == true or claimedSets[id] == true)
            or false
        table.insert(list, {
            id = id,
            name = setName,
            areaName = tostring(areaName),
            owned = owned,
            total = total,
            claimed = claimed,
            complete = claimed,
            missingPieces = missingPieces,
            isEventSet = isEventSet == true,
            eventName = isEventSet and tostring(meta.Event or "") or nil,
        })
    end

    if type(setInfo) == "table" then
        for rawId, meta in pairs(setInfo) do
            pushSetEntry(rawId, meta, false)
        end
    end
    if type(evSets) == "table" then
        for rawId, meta in pairs(evSets) do
            pushSetEntry(rawId, meta, true)
        end
    end

    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    return list
end

function Registry.getLiveMonsters(zoneId)
    local monstersFolder = Workspace:FindFirstChild("Monsters")
    if not monstersFolder then
        return {}
    end
    local zones = Registry.getMonsterZones()
    local targetZone = nil
    if zoneId then
        for _, z in ipairs(zones) do
            if z.id == zoneId then
                targetZone = z
                break
            end
        end
    end

    local results = {}
    for _, mob in ipairs(monstersFolder:GetChildren()) do
        local hum = mob:FindFirstChildOfClass("Humanoid")
        local hrp = mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart
        local okState, humState = false, nil
        if hum then
            okState, humState = pcall(hum.GetState, hum)
        end
        if hum and hrp and hum.Health > 0 and (not okState or humState ~= Enum.HumanoidStateType.Dead) then
            local matchedZone = nil
            local bestDist = math.huge
            for _, z in ipairs(zones) do
                local d = (hrp.Position - z.position).Magnitude
                if d < bestDist then
                    bestDist = d
                    matchedZone = z
                end
            end
            if (not targetZone) or (matchedZone and matchedZone.id == targetZone.id) then
                table.insert(results, {
                    model = mob,
                    humanoid = hum,
                    hrp = hrp,
                    displayName = tostring(hum.DisplayName ~= "" and hum.DisplayName or mob.Name),
                    health = hum.Health,
                    maxHealth = hum.MaxHealth,
                    zoneId = matchedZone and matchedZone.id or 0,
                    distToZone = bestDist,
                })
            end
        end
    end
    return results
end

function Registry.getLiveMonstersInZoneOrRadius(zone, zoneRadius, playerPos, playerRadius)
    local monstersFolder = Workspace:FindFirstChild("Monsters")
    if not monstersFolder then
        return {}
    end
    local zones = Registry.getMonsterZones()
    local zRadius = tonumber(zoneRadius) or (type(zone) == "table" and tonumber(zone.spawnRadius)) or 110
    local pRadius = tonumber(playerRadius) or 85
    local zRadius2 = zRadius * zRadius
    local pRadius2 = pRadius * pRadius
    local preFilterR = math.max(zRadius, 250)
    local preFilterR2 = preFilterR * preFilterR
    local targetId = type(zone) == "table" and zone.id or nil
    local targetPos = type(zone) == "table" and zone.position or nil

    local results = {}
    for _, mob in ipairs(monstersFolder:GetChildren()) do
        local hrp = mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart
        if hrp then
            local mPos = hrp.Position
            local nearZone = false
            local withinPreFilter = (targetPos == nil)
            if targetPos ~= nil then
                local dx = mPos.X - targetPos.X
                local dy = mPos.Y - targetPos.Y
                local dz = mPos.Z - targetPos.Z
                local dist2 = dx * dx + dy * dy + dz * dz
                nearZone = dist2 <= zRadius2
                withinPreFilter = dist2 <= preFilterR2
            end
            local nearPlayer = false
            if playerPos ~= nil then
                local pdx = mPos.X - playerPos.X
                local pdy = mPos.Y - playerPos.Y
                local pdz = mPos.Z - playerPos.Z
                nearPlayer = (pdx * pdx + pdy * pdy + pdz * pdz) <= pRadius2
            end
            if withinPreFilter or nearZone or nearPlayer then
                local hum = mob:FindFirstChildOfClass("Humanoid")
                if hum and hum.Health > 0 then
                    local okState, humState = pcall(hum.GetState, hum)
                    if (not okState) or humState ~= Enum.HumanoidStateType.Dead then
                        local matchedZone = nil
                        local bestDist2 = math.huge
                        for _, z in ipairs(zones) do
                            local zp = z.position
                            local zx = mPos.X - zp.X
                            local zy = mPos.Y - zp.Y
                            local zz = mPos.Z - zp.Z
                            local d2 = zx * zx + zy * zy + zz * zz
                            if d2 < bestDist2 then
                                bestDist2 = d2
                                matchedZone = z
                            end
                        end
                        local inZone = (targetId ~= nil) and (matchedZone ~= nil) and (matchedZone.id == targetId)
                        if inZone or nearZone or nearPlayer then
                            table.insert(results, {
                                model = mob,
                                humanoid = hum,
                                hrp = hrp,
                                displayName = tostring(hum.DisplayName ~= "" and hum.DisplayName or mob.Name),
                                health = hum.Health,
                                maxHealth = hum.MaxHealth,
                                zoneId = matchedZone and matchedZone.id or 0,
                                distToZone = bestDist2 < math.huge and math.sqrt(bestDist2) or math.huge,
                            })
                        end
                    end
                end
            end
        end
    end
    return results
end

-- --- Skills, Quests, Packs, Shop & World Landmarks ---
function Registry.getUnlockedSkills()
    local mq = State.getStat("MainQuestNo")
    local fs = State.getStat("FS")
    local bt = State.getStat("BT")
    local pp = State.getStat("PP")
    local ms = State.getStat("MS")
    local jf = State.getStat("JF")
    local data = State.getClientData()
    local inv = type(data) == "table" and type(data.Inventory) == "table" and data.Inventory or nil
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local grimQuest = qd and type(qd.GrimQuest) == "table" and qd.GrimQuest or nil
    local grimNo = grimQuest and (tonumber(grimQuest.No) or 0) or 0
    local hasGhostRider = (inv ~= nil and inv.GhostRiderPass == true)
    local function statBucket(v)
        return (v >= 1) and math.floor(math.log10(v)) or 0
    end
    local now = os.clock()
    local cacheKey = string.format(
        "%d|%d|%d|%d|%d|%d|%d|%s|%s",
        mq,
        statBucket(fs),
        statBucket(bt),
        statBucket(pp),
        statBucket(ms),
        statBucket(jf),
        grimNo,
        tostring(hasGhostRider),
        tostring(inv ~= nil)
    )
    if cache.skills ~= nil and cache.skillsKey == cacheKey and (now - (cache.skillsAt or 0)) < 1.0 then
        return cache.skills
    end

    local unlocked = {
        Punch = true,
        SpherePunch = false,
        BulletPunch = false,
        SoulAttack = false,
        SoulReap = false,
        Hellfire = false,
        SlamHammer = false,
        SwordRain = false,
        DragonBreath = false,
        QuickSlash = false,
        PoisonBubble = false,
        SpecialSkills = {},
        Invisible = false,
        Fly = false,
        Teleport = false,
        AuraToggle = false,
        KillingIntent = false,
    }
    local sCfg = Registry.getSpecialSkillConfig()
    local seenInInfo = {}
    local exactMatched = {}

    local EXACT_SKILL_MAP = {
        auratoggle = "AuraToggle",
        killingintentaura = "KillingIntent",
        killingintent = "KillingIntent",
        spherepunch = "SpherePunch",
        bulletpunch = "BulletPunch",
        soulreap = "SoulReap",
        hellfire = "Hellfire",
        soulattack = "SoulAttack",
        slamhammer = "SlamHammer",
        swordrain = "SwordRain",
        dragonbreath = "DragonBreath",
        quickslash = "QuickSlash",
        poisonbubble = "PoisonBubble",
        invisibility = "Invisible",
        invisible = "Invisible",
        fly = "Fly",
        teleport = "Teleport",
    }

    local cds = Registry.getCDS()
    local uInfo = cds and cds.Unlocked_INFO or nil
    if type(uInfo) == "table" then
        local function evalSkillReq(req)
            local qReq = tonumber(req.QuestNo or req.MainQuest) or 0
            local okMq = (qReq <= 0) or (mq >= qReq)
            local okFs = (not req.FistStrength) or (fs >= (tonumber(req.FistStrength) or 0))
            local okBt = (not req.BodyToughness) or (bt >= (tonumber(req.BodyToughness) or 0))
            local okPp = (not req.PsychicPower) or (pp >= (tonumber(req.PsychicPower) or 0))
            local okMs = (not req.MovementSpeed) or (ms >= (tonumber(req.MovementSpeed) or 0))
            local okJf = (not req.JumpForce) or (jf >= (tonumber(req.JumpForce) or 0))
            return okMq and okFs and okBt and okPp and okMs and okJf
        end
        for name, req in pairs(uInfo) do
            if type(req) == "table" then
                local lname = string.lower(tostring(name))
                local exactKey = EXACT_SKILL_MAP[lname]
                if exactKey ~= nil then
                    local isMet = evalSkillReq(req)
                    exactMatched[exactKey] = true
                    seenInInfo[exactKey] = true
                    unlocked[exactKey] = (unlocked[exactKey] == true) or isMet
                end
            end
        end
        for name, req in pairs(uInfo) do
            if type(req) == "table" then
                local cat = req.catagory or req.category
                local lname = string.lower(tostring(name))
                local exactKey = EXACT_SKILL_MAP[lname]
                if exactKey == nil and lname ~= "hideaura" and (cat == nil or tostring(cat) == "Skill") then
                    local targetKey = nil
                    if string.find(lname, "sphere", 1, true) then
                        targetKey = "SpherePunch"
                    elseif string.find(lname, "bullet", 1, true) then
                        targetKey = "BulletPunch"
                    elseif string.find(lname, "soul", 1, true) then
                        targetKey = "SoulAttack"
                    elseif string.find(lname, "slam", 1, true) or string.find(lname, "hammer", 1, true) then
                        targetKey = "SlamHammer"
                    elseif string.find(lname, "sword", 1, true) or string.find(lname, "rain", 1, true) then
                        targetKey = "SwordRain"
                    elseif string.find(lname, "dragon", 1, true) then
                        targetKey = "DragonBreath"
                    elseif string.find(lname, "quickslash", 1, true) or string.find(lname, "slash", 1, true) then
                        targetKey = "QuickSlash"
                    elseif string.find(lname, "poison", 1, true) or string.find(lname, "bubble", 1, true) then
                        targetKey = "PoisonBubble"
                    elseif string.find(lname, "invis", 1, true) then
                        targetKey = "Invisible"
                    elseif string.find(lname, "fly", 1, true) then
                        targetKey = "Fly"
                    elseif string.find(lname, "teleport", 1, true) then
                        targetKey = "Teleport"
                    elseif string.find(lname, "killing", 1, true) or string.find(lname, "intent", 1, true) then
                        targetKey = "KillingIntent"
                    elseif string.find(lname, "auratoggle", 1, true) or string.find(lname, "conceal", 1, true) then
                        targetKey = "AuraToggle"
                    end
                    if targetKey and not exactMatched[targetKey] then
                        local isMet = evalSkillReq(req)
                        seenInInfo[targetKey] = true
                        unlocked[targetKey] = (unlocked[targetKey] == true) or isMet
                    end
                end
            end
        end
    end

    if not seenInInfo.Invisible and mq >= 4 and pp >= 100 then
        unlocked.Invisible = true
    end
    if not seenInInfo.Fly and jf >= 10000 and pp >= 50 then
        unlocked.Fly = true
    end
    if not seenInInfo.Teleport and ms >= 10000 then
        unlocked.Teleport = true
    end
    if not seenInInfo.SpherePunch and fs >= 1000 then
        unlocked.SpherePunch = true
    end
    if not seenInInfo.BulletPunch and fs >= 100000 then
        unlocked.BulletPunch = true
    end
    if not seenInInfo.SoulAttack and pp >= 100000 then
        unlocked.SoulAttack = true
    end
    if not seenInInfo.AuraToggle and mq >= 13 then
        unlocked.AuraToggle = true
    end
    if not seenInInfo.SlamHammer and mq >= 25 then
        unlocked.SlamHammer = true
    end
    if not seenInInfo.SwordRain and mq >= 26 then
        unlocked.SwordRain = true
    end
    if not seenInInfo.KillingIntent and mq >= 30 then
        unlocked.KillingIntent = true
    end
    if not unlocked.KillingIntent and pp >= 100000000 then
        local kiInfo = type(uInfo) == "table" and uInfo.KillingIntentAura or nil
        local kiQuest = type(kiInfo) == "table" and tonumber(kiInfo.QuestNo) or 30
        if mq >= kiQuest then
            unlocked.KillingIntent = true
        end
    end
    if not seenInInfo.DragonBreath and mq >= 40 then
        unlocked.DragonBreath = true
    end
    if not seenInInfo.QuickSlash and mq >= 40 then
        unlocked.QuickSlash = true
    end
    if not seenInInfo.PoisonBubble and mq >= 40 then
        unlocked.PoisonBubble = true
    end

    unlocked.SoulReap = grimNo >= 2
    unlocked.Hellfire = hasGhostRider

    if type(sCfg) == "table" and type(sCfg.Skills) == "table" and inv then
        for skillId, entry in pairs(sCfg.Skills) do
            if not (type(entry) == "table" and entry.PoolProblem ~= nil) then
                local released = true
                if type(sCfg.IsReleased) == "function" then
                    local okRel, resRel = pcall(sCfg.IsReleased, skillId)
                    released = okRel and resRel == true
                end
                if released and inv[skillId] == true then
                    table.insert(unlocked.SpecialSkills, tostring(skillId))
                    unlocked[tostring(skillId)] = true
                end
            end
        end
        table.sort(unlocked.SpecialSkills)
    end

    cache.skills = unlocked
    cache.skillsAt = now
    cache.skillsKey = cacheKey
    return unlocked
end

function Registry.getSpecialSkillMeta(skillId)
    local idStr = tostring(skillId)
    local meta = {
        aim = false,
        aimPoint = false,
        faceTarget = false,
        mode = "",
        cooldown = 3.0,
        cdKey = "SpecialSkillAt",
        monsters = true,
        monsterRatio = 100,
        fullKillRatio = 100,
        ratio = 1000,
        clickRange = 200,
        maxTargets = 1,
        isAoe = false,
        selfTeleports = false,
        isDot = false,
        projectileSpeed = 0,
        startAfter = 0,
        powerStat = "PP",
        powerVersus = "PP",
    }
    local sCfg = Registry.getSpecialSkillConfig()
    if type(sCfg) ~= "table" then
        return meta
    end
    local skills = type(sCfg.Skills) == "table" and sCfg.Skills or sCfg
    local entry = skills[skillId] or skills[idStr]
    if type(entry) == "table" then
        meta.aim = entry.Aim == true
        meta.aimPoint = entry.AimPoint == true
        meta.faceTarget = entry.FaceTarget == true
    end

    local modes = nil
    if type(sCfg.GetModes) == "function" then
        local okModes, resModes = pcall(sCfg.GetModes, skillId)
        if okModes and type(resModes) == "table" then
            modes = resModes
        end
    end
    if not modes and type(entry) == "table" and type(entry.Modes) == "table" then
        modes = entry.Modes
    end

    local matchedMode = ""
    if type(modes) == "table" then
        local data = State.getClientData()
        local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
        local activeMode = settings and settings[idStr .. "Mode"] or nil
        if type(activeMode) == "string" and #activeMode > 0 then
            for k, v in pairs(modes) do
                if v == activeMode or (k == activeMode and v == true) then
                    matchedMode = activeMode
                    break
                end
            end
        end
        if matchedMode == "" and type(modes[1]) == "string" and #modes[1] > 0 then
            matchedMode = modes[1]
        end
        if matchedMode == "" then
            for _, modeName in ipairs({ "Burn", "Reap", "Chain", "Meteor", "PP", "FS", "Gift", "Nutcracker", "Cookie" }) do
                for k, v in pairs(modes) do
                    if v == modeName or (k == modeName and v == true) then
                        matchedMode = modeName
                        break
                    end
                end
                if matchedMode ~= "" then
                    break
                end
            end
        end
        if matchedMode == "" then
            for k, v in pairs(modes) do
                if type(v) == "string" and #v > 0 then
                    matchedMode = v
                    break
                elseif type(k) == "string" and v == true then
                    matchedMode = k
                    break
                end
            end
        end
    end

    local base = {}
    local override = {}
    if matchedMode ~= "" then
        meta.mode = matchedMode
        if type(sCfg.Limits) == "table" and type(sCfg.Limits[matchedMode]) == "table" then
            base = sCfg.Limits[matchedMode]
        end
        if type(entry) == "table" then
            if type(entry[matchedMode]) == "table" then
                override = entry[matchedMode]
            elseif type(entry.Limits) == "table" and type(entry.Limits[matchedMode]) == "table" then
                override = entry.Limits[matchedMode]
            end
        end
    end

    if override.Aim ~= nil then
        meta.aim = override.Aim == true
    elseif base.Aim ~= nil then
        meta.aim = base.Aim == true
    end
    if override.AimPoint ~= nil then
        meta.aimPoint = override.AimPoint == true
    elseif base.AimPoint ~= nil then
        meta.aimPoint = base.AimPoint == true
    end
    if override.FaceTarget ~= nil then
        meta.faceTarget = override.FaceTarget == true
    elseif base.FaceTarget ~= nil then
        meta.faceTarget = base.FaceTarget == true
    end
    if override.Monsters ~= nil then
        meta.monsters = override.Monsters ~= false
    elseif base.Monsters ~= nil then
        meta.monsters = base.Monsters ~= false
    end

    meta.monsterRatio = tonumber(override.MonsterRatio or override.MonsterKillRatio or base.MonsterRatio or base.MonsterKillRatio)
        or ((matchedMode == "Burn" or matchedMode == "Reap") and 1 or 100)
    meta.fullKillRatio = tonumber(override.KillRatio or override.FullAtRatio or base.KillRatio or base.FullAtRatio or meta.monsterRatio)
        or (tonumber(meta.monsterRatio) or 100)
    meta.ratio = tonumber(override.Ratio or override.KillRatio or override.FullAtRatio or base.Ratio or base.KillRatio or base.FullAtRatio) or 1000
    meta.clickRange = tonumber(override.ClickRange or override.Range or base.ClickRange or base.Range) or 200
    meta.maxTargets = tonumber(override.MaxTargets or base.MaxTargets) or 1
    meta.isAoe = (matchedMode == "Meteor" or matchedMode == "Chain" or matchedMode == "PP" or matchedMode == "FS" or matchedMode == "Cookie") or (meta.maxTargets > 1)
    meta.selfTeleports = (matchedMode == "Reap")
    meta.isDot = (matchedMode == "Burn")
    meta.projectileSpeed = tonumber(override.Speed or base.Speed) or 0
    meta.startAfter = tonumber(override.StartAfter or base.StartAfter) or 0
    local defaultPowerStat = (matchedMode == "FS") and "FS" or "PP"
    local defaultPowerVersus = (matchedMode == "FS") and "BT" or "PP"
    meta.powerStat = tostring((type(override) == "table" and override.PowerStat) or (type(base) == "table" and base.PowerStat) or (type(entry) == "table" and entry.PowerStat) or defaultPowerStat)
    meta.powerVersus = tostring((type(override) == "table" and override.PowerVersus) or (type(base) == "table" and base.PowerVersus) or (type(entry) == "table" and entry.PowerVersus) or defaultPowerVersus)

    local cdVal = type(override.Cooldown) == "number" and override.Cooldown
        or (type(base.Cooldown) == "number" and base.Cooldown or nil)
    if cdVal then
        meta.cooldown = cdVal
        meta.cdKey = "SpecialSkillAt_" .. idStr
        return meta
    end

    if type(entry) == "table" and tonumber(entry.Cooldown) then
        meta.cooldown = tonumber(entry.Cooldown)
    elseif tonumber(sCfg.Cooldown) then
        meta.cooldown = tonumber(sCfg.Cooldown)
    end
    return meta
end

local SKILL_BASE_COOLDOWNS = {
    SwordRain = 1.05,
    SlamHammer = 1.05,
    DragonBreath = 1.02,
    QuickSlash = 1.02,
    PoisonBubble = 1.02,
    Hellfire = 1.05,
    SoulReap = 1.05,
    KillingIntent = 0.20,
    Special = 2.0,
    SoulAttack = 1.00,
    SpherePunch = 1.00,
    BulletPunch = 0.505,
    Punch = 0.505,
}

function Registry.getSkillCooldown(skillName)
    local mult = State.hasFastSkillSpeed() and 0.5 or 1.0
    return (SKILL_BASE_COOLDOWNS[skillName] or 1.0) * mult
end

function Registry.getSpecialSkillCooldown(skillId)
    return Registry.getSpecialSkillMeta(skillId).cooldown
end

function Registry.getQuestInfo()
    local cds = Registry.getCDS()
    if type(cds) == "table" and type(cds.Quest_INFO) == "table" then
        return cds.Quest_INFO
    end
    local rc = Registry.getRemoteController()
    return rc and rc.Quest_INFO or nil
end

function Registry.parseMainQuestReqs(q)
    local out = {}
    if type(q) ~= "table" or type(q.Req) ~= "table" then
        return out
    end
    local data = State.getClientData()
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local extraQuest = (qd and type(qd.ExtraQuest) == "table") and qd.ExtraQuest or nil
    local mainQuest = (qd and type(qd.MainQuest) == "table") and qd.MainQuest or nil

    local function parseEntry(tbl)
        if type(tbl) ~= "table" then
            return
        end
        local headerTxt = type(tbl.HeaderTxt) == "string" and tbl.HeaderTxt or ""
        for k, v in pairs(tbl) do
            if type(k) == "string" and not QUEST_META_KEYS[k] and type(v) == "number" and v > 0 then
                local statCode = STAT_FIELD_TO_CODE[k]
                if statCode then
                    local cur = (type(data) == "table" and tonumber(data[k])) or State.getStat(statCode) or 0
                    table.insert(out, {
                        kind = "stat",
                        key = k,
                        statCode = statCode,
                        headerTxt = headerTxt,
                        req = v,
                        current = cur,
                        met = cur >= v,
                    })
                else
                    local cur = (extraQuest and tonumber(extraQuest[k]))
                        or (mainQuest and tonumber(mainQuest[k]))
                        or 0
                    table.insert(out, {
                        kind = "extra",
                        key = k,
                        statCode = nil,
                        headerTxt = headerTxt,
                        req = v,
                        current = cur,
                        met = cur >= v,
                    })
                end
            end
        end
    end

    local hasSubTables = false
    for _, v in pairs(q.Req) do
        if type(v) == "table" then
            hasSubTables = true
            break
        end
    end

    if hasSubTables then
        for i = 1, #q.Req do
            parseEntry(q.Req[i])
        end
        for k, v in pairs(q.Req) do
            if type(k) ~= "number" and type(v) == "table" then
                parseEntry(v)
            end
        end
    else
        parseEntry(q.Req)
    end

    return out
end

function Registry.getDailyWeeklyInfo()
    local cds = Registry.getCDS()
    return cds and cds.DailyandWeekliQuest_INFO or nil
end

function Registry.getSetInfo()
    local cds = Registry.getCDS()
    return cds and cds.Set_INFO or nil
end

function Registry.getPacks()
    if cache.packs and #cache.packs > 0 then
        return cache.packs
    end
    local list = {}
    local cds = Registry.getCDS()
    local names = cds and cds.Lootbox_Name or nil
    local prices = cds and cds.RollRNGPrice or nil
    if type(names) == "table" then
        for id, name in pairs(names) do
            local numId = tonumber(id)
            if numId then
                local rawName = (type(name) == "table" and (name.Name or name.Title)) or tostring(name)
                local price = 0
                if type(prices) == "table" then
                    price = tonumber(prices[numId] or prices[tostring(numId)]) or 0
                elseif type(prices) == "number" then
                    price = prices
                end
                table.insert(list, {
                    id = numId,
                    name = tostring(rawName),
                    price = price,
                    label = string.format("#%d %s (%s Shards)", numId, tostring(rawName), State.formatNumber(price)),
                })
            end
        end
    end
    table.sort(list, function(a, b)
        return a.id < b.id
    end)
    cache.packs = list
    return list
end

function Registry.getPackItems(packId)
    local out = {}
    local cds = Registry.getCDS()
    local lootInfo = cds and cds.Lootbox_INFO or nil
    if type(lootInfo) ~= "table" then
        return out
    end
    local idNum = tonumber(packId) or packId
    local rawPack = lootInfo[idNum] or lootInfo[tostring(idNum)]
    if type(rawPack) ~= "table" then
        return out
    end
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or nil
    local seen = {}
    local PACK_META_KEYS = {
        Name = true,
        Price = true,
        Cost = true,
        Type = true,
        Rarity = true,
        Desc = true,
        Description = true,
        Icon = true,
        Image = true,
        Id = true,
        Order = true,
    }

    local function collectKey(itemKey, rawChance)
        if type(itemKey) ~= "string" or #itemKey == 0 then
            return
        end
        if itemKey == "Shard" or itemKey == "Shards" or PACK_META_KEYS[itemKey] then
            return
        end
        if type(cfgItems) == "table" and cfgItems[itemKey] == nil then
            return
        end
        local meta = type(cfgItems) == "table" and cfgItems[itemKey] or nil
        local isWing = type(meta) == "table" and meta.Type == "Wing" and meta.ItemGroup ~= nil and tostring(meta.ItemGroup) ~= ""
        local groupKey = isWing and tostring(meta.ItemGroup) or itemKey
        local chanceVal = tonumber(rawChance) or 0
        if not seen[groupKey] then
            seen[groupKey] = #out + 1
            table.insert(out, {
                key = itemKey,
                groupKey = groupKey,
                isWing = isWing,
                chance = chanceVal,
            })
        else
            local existing = out[seen[groupKey]]
            if existing then
                if isWing and string.match(itemKey, "^Wing%d+$") and not string.match(tostring(existing.key or ""), "^Wing%d+$") then
                    existing.key = itemKey
                end
                if chanceVal > 0 then
                    existing.chance = (tonumber(existing.chance) or 0) + chanceVal
                end
            end
        end
    end

    for k, v in pairs(rawPack) do
        if type(v) == "string" then
            collectKey(v, 0)
        elseif type(v) == "table" then
            local rawChance = v.chance or v.Chance or v.weight or v.Weight
            local cand = v.itemName or v.ItemName or v.Item or v.Name or v.ID or v[1]
            if type(cand) == "string" then
                collectKey(cand, rawChance)
            elseif type(k) == "string" and not tonumber(k) then
                collectKey(k, rawChance)
            end
        elseif type(k) == "string" and not tonumber(k) then
            collectKey(k, type(v) == "number" and v or 0)
        end
    end
    return out
end

function Registry.getPackShardWeight(packId)
    local cds = Registry.getCDS()
    local lootInfo = cds and cds.Lootbox_INFO or nil
    if type(lootInfo) ~= "table" then
        return 0
    end
    local idNum = tonumber(packId) or packId
    local rawPack = lootInfo[idNum] or lootInfo[tostring(idNum)]
    if type(rawPack) ~= "table" then
        return 0
    end
    local total = 0
    for k, v in pairs(rawPack) do
        if k == "Shard" or k == "Shards" then
            if type(v) == "number" then
                total = total + math.max(0, v)
            elseif type(v) == "table" then
                total = total + math.max(0, tonumber(v.chance or v.Chance or v.weight or v.Weight) or 0)
            end
        elseif type(v) == "table" then
            local cand = v.itemName or v.ItemName or v.Item or v.Name or v.ID or v[1]
            if cand == "Shard" or cand == "Shards" then
                total = total + math.max(0, tonumber(v.chance or v.Chance or v.weight or v.Weight) or 0)
            end
        end
    end
    return total
end

function Registry.getShopItems()
    if cache.shopItems and #cache.shopItems > 0 then
        return cache.shopItems
    end
    local list = {}
    local shopCfg = Registry.getItemShopConfig()
    local raw = nil
    if type(shopCfg) == "table" then
        if type(shopCfg.GetAllShopItems) == "function" then
            local ok, res = pcall(shopCfg.GetAllShopItems)
            if ok and type(res) == "table" then
                raw = res
            end
        elseif type(shopCfg.Items) == "table" then
            raw = shopCfg.Items
        end
    end
    if type(raw) == "table" then
        for id, entry in pairs(raw) do
            if type(entry) == "table" then
                local info = type(entry.Info) == "table" and entry.Info or entry
                local itemId = tostring(entry.ItemID or entry.Id or info.ItemID or info.Id or id)
                local price = tonumber(info.ShardPrice or info.Price or info.Cost or entry.ShardPrice or entry.Price or entry.Cost) or 0
                local name = tostring(info.Name or info.DisplayName or entry.Name or entry.DisplayName or itemId)
                local itemType = tostring(info.Type or entry.Type or "")
                local rarity = tostring(info.Rarity or entry.Rarity or "")
                local tag = (#rarity > 0) and ("[" .. rarity .. "] ") or ""
                table.insert(list, {
                    id = itemId,
                    name = name,
                    price = price,
                    itemType = itemType,
                    rarity = rarity,
                    label = string.format("%s%s (%s Shards)", tag, name, State.formatNumber(price)),
                    raw = entry,
                })
            end
        end
    end
    table.sort(list, function(a, b)
        if a.price ~= b.price then
            return a.price < b.price
        end
        return a.name < b.name
    end)
    cache.shopItems = list
    return list
end

function Registry.getNPCs()
    if cache.npcs and #cache.npcs > 0 then
        return cache.npcs
    end
    local list = {}
    local map = Workspace:FindFirstChild("Map")
    local npcFolder = map and map:FindFirstChild("QuestNPC")
    if npcFolder then
        for _, npc in ipairs(npcFolder:GetChildren()) do
            local part = npc:IsA("BasePart") and npc
                or npc:FindFirstChild("HumanoidRootPart")
                or npc:FindFirstChildWhichIsA("BasePart", true)
            if part then
                table.insert(list, {
                    name = npc.Name,
                    part = part,
                    position = part.Position,
                })
            end
        end
    end
    table.sort(list, function(a, b)
        return a.name < b.name
    end)
    cache.npcs = list
    return list
end

function Registry.getAfkPads(statKey)
    local map = Workspace:FindFirstChild("Map")
    if not map then
        return {}
    end
    local folderName = (statKey == "JF") and "AFK_JS" or "AFK_MS"
    local container = map:FindFirstChild(folderName)
    if not container then
        return {}
    end
    local pads = {}
    for _, child in ipairs(container:GetChildren()) do
        if child:IsA("BasePart") then
            table.insert(pads, child)
        end
    end
    if container:IsA("BasePart") then
        table.insert(pads, container)
    end
    return pads
end

function Registry.getSafeZonePart()
    local map = Workspace:FindFirstChild("Map")
    local dec = map and map:FindFirstChild("Decorations")
    return dec and dec:FindFirstChild("SafeZoneEffectPart") or nil
end

function Registry.findSpecialNpcModel(npcKey)
    if type(npcKey) ~= "string" or #npcKey == 0 then
        return nil, nil
    end
    local specialNpcs = Workspace:FindFirstChild("SpecialNpcs")
    local target = (specialNpcs and specialNpcs:FindFirstChild(npcKey)) or Workspace:FindFirstChild(npcKey, true)
    if target then
        local part = target:IsA("BasePart") and target
            or target:FindFirstChild("HumanoidRootPart")
            or target:FindFirstChildWhichIsA("BasePart", true)
        if part then
            return target, part
        end
    end
    return nil, nil
end

function Registry.detectWeekendStatsStatus()
    local now = os.clock()
    local elapsed = now - (cache.weekendStatusAt or 0)
    if cache.weekendStatus ~= nil and ((cache.weekendStatus == "Unknown" and elapsed < 15.0) or (cache.weekendStatus ~= "Unknown" and elapsed < 300.0)) then
        return cache.weekendStatus
    end
    local result = "Unknown"
    local attrs = {
        Workspace:GetAttribute("WeekendEvent"),
        Workspace:GetAttribute("Weekend2x"),
        ReplicatedStorage:GetAttribute("WeekendEvent"),
        ReplicatedStorage:GetAttribute("Weekend2x"),
    }
    for _, v in ipairs(attrs) do
        if v == true then
            result = "Active (x2)"
            break
        elseif v == false then
            result = "Inactive"
            break
        end
    end
    if result == "Unknown" then
        local evMulti = tonumber(ReplicatedStorage:GetAttribute("EventBuyMulti")) or 1
        if evMulti >= 2 then
            result = "Active (x2)"
        end
    end
    if result == "Unknown" then
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        local sg = pg and pg:FindFirstChild("ScreenGui")
        if sg then
            local mf = sg:FindFirstChild("MenuFrame")
            local sf = mf and mf:FindFirstChild("SpecialFrame")
            local eht = sf and sf:FindFirstChild("EventHeaderTxt")
            local title = eht and eht:FindFirstChild("Title")
            if title and title:IsA("TextLabel") then
                local lowTitle = string.lower(tostring(title.Text or ""))
                local has2x = string.find(lowTitle, "2x", 1, true) ~= nil or string.find(lowTitle, "x2", 1, true) ~= nil
                local isCurrencyOnly = (string.find(lowTitle, "shard", 1, true) ~= nil
                    or string.find(lowTitle, "token", 1, true) ~= nil
                    or string.find(lowTitle, "coin", 1, true) ~= nil)
                    and string.find(lowTitle, "stat", 1, true) == nil
                    and string.find(lowTitle, "train", 1, true) == nil
                    and string.find(lowTitle, "xmas", 1, true) == nil
                    and string.find(lowTitle, "weekend", 1, true) == nil
                if has2x and not isCurrencyOnly then
                    result = "Active (x2)"
                end
            end
        end
        if sg and result == "Unknown" then
            for _, child in ipairs(sg:GetChildren()) do
                if child:IsA("TextLabel") and child.Visible == true and type(child.Text) == "string" then
                    local low = string.lower(child.Text)
                    if string.find(low, "weekend", 1, true) and (string.find(low, "2x", 1, true) or string.find(low, "x2", 1, true)) then
                        result = "Active (x2)"
                        break
                    end
                end
            end
        end
    end
    cache.weekendStatus = result
    cache.weekendStatusAt = now
    return result
end

function Registry.getSkillTops()
    local fallback = {
        BulletPunch = 10,
        SpherePunch = 21,
        SoulAttack = 20,
    }
    local cds = Registry.getCDS()
    if type(cds) == "table" and type(cds.SkillTops) == "table" then
        local out = {}
        for k, v in pairs(cds.SkillTops) do
            local n = tonumber(v)
            if n and n > 0 then
                out[k] = math.floor(n)
            end
        end
        if next(out) ~= nil then
            return out
        end
    end
    return fallback
end

function Registry.getLiveEventsSnapshot()
    local now = os.clock()
    if cache.liveEvents ~= nil and (now - (cache.liveEventsAt or 0)) < 5.0 then
        return cache.liveEvents
    end
    local liveLock = Registry.getSpecialLiveLock()
    local setsMod = Registry.getSpecialSets()
    local npcCfg = Registry.getSpecialNpcConfig()
    local sqCfg = Registry.getSpecialQuestConfig()
    local evHub = Registry.getEventHub()
    local evShopCfg = type(evHub) == "table" and type(evHub.Shop) == "table" and evHub.Shop or {}
    local allZones = Registry.getMonsterZones()
    local data = State.getClientData()
    local qd = type(data) == "table" and type(data.QuestData) == "table" and data.QuestData or nil
    local sqData = qd and type(qd.SpecialQuest) == "table" and qd.SpecialQuest or {}
    local ownedItems = type(data) == "table" and type(data.Items) == "table" and data.Items or {}
    local inv = type(data) == "table" and type(data.Inventory) == "table" and data.Inventory or {}

    local function findOwningSet(bucketName, entryId)
        if type(setsMod) ~= "table" or type(setsMod.Sets) ~= "table" then
            return nil, nil
        end
        if type(setsMod.Owner) == "function" then
            local okOw, setKey = pcall(setsMod.Owner, bucketName, entryId)
            if okOw and setKey ~= nil and type(setsMod.Sets[setKey]) == "table" then
                return setKey, setsMod.Sets[setKey]
            end
        end
        for setKey, setTbl in pairs(setsMod.Sets) do
            if type(setTbl) == "table" and type(setTbl[bucketName]) == "table" and setTbl[bucketName][entryId] ~= nil then
                return setKey, setTbl
            end
        end
        return nil, nil
    end

    local function resolveMonsterZoneId(monKey, monName)
        local keyLow = string.lower(tostring(monKey or ""))
        local nameLow = string.lower(tostring(monName or ""))
        for _, z in ipairs(allZones) do
            local zNameLow = string.lower(tostring(z.monsterName or z.name or ""))
            if #zNameLow > 0 and (zNameLow == keyLow or zNameLow == nameLow or (keyLow ~= "" and string.find(zNameLow, keyLow, 1, true)) or (nameLow ~= "" and string.find(zNameLow, nameLow, 1, true))) then
                return z.id
            end
        end
        return nil
    end

    local activeEvents = {}
    if type(liveLock) == "table" and type(liveLock.Events) == "table" then
        for evName, isLive in pairs(liveLock.Events) do
            if isLive == true then
                table.insert(activeEvents, tostring(evName))
            end
        end
        table.sort(activeEvents)
    end

    local activeSets = {}
    if type(setsMod) == "table" and type(setsMod.Sets) == "table" then
        for setName, setTbl in pairs(setsMod.Sets) do
            if type(setTbl) == "table" and setTbl.Released == true then
                local evName = tostring(setTbl.Event or "")
                local evLive = (evName == "") or (type(liveLock) == "table" and type(liveLock.Events) == "table" and liveLock.Events[evName] == true)
                if evLive then
                    table.insert(activeSets, {
                        name = tostring(setName),
                        event = evName,
                    })
                end
            end
        end
        table.sort(activeSets, function(a, b)
            return a.name < b.name
        end)
    end

    local npcs = {}
    local rawNpcs = type(npcCfg) == "table" and type(npcCfg.Npcs) == "table" and npcCfg.Npcs or {}
    for npcKey, meta in pairs(rawNpcs) do
        if type(meta) == "table" then
            local released = true
            if type(npcCfg.IsReleased) == "function" then
                local okR, resR = pcall(npcCfg.IsReleased, npcKey)
                released = okR and resR == true
            end
            if released then
                table.insert(npcs, {
                    key = tostring(npcKey),
                    name = tostring(meta.Name or npcKey),
                    kind = tostring(meta.Kind or "NPC"),
                    questId = meta.Quest and tostring(meta.Quest) or nil,
                    talkDistance = tonumber(meta.TalkDistance) or tonumber(npcCfg.TalkRange) or 25,
                })
            end
        end
    end
    table.sort(npcs, function(a, b)
        return a.key < b.key
    end)

    local quests = {}
    local rawQuests = type(sqCfg) == "table" and type(sqCfg.Quests) == "table" and sqCfg.Quests or {}
    for qId, qMeta in pairs(rawQuests) do
        if type(qMeta) == "table" and type(qMeta.Goals) == "table" then
            local released = true
            if type(sqCfg.IsReleased) == "function" then
                local okR, resR = pcall(sqCfg.IsReleased, qId)
                released = okR and resR == true
            end
            if released then
                local _, ownerSet = findOwningSet("Quests", qId)
                local price = type(ownerSet) == "table" and (tonumber(ownerSet.Price) or 0) or 0
                local devProduct = type(ownerSet) == "table" and (tonumber(ownerSet.DevProduct) or 0) or 0
                local isPaid = (price > 0) or (devProduct > 0)
                local evName = type(ownerSet) == "table" and tostring(ownerSet.Event or "") or ""
                local ownerNpcKey = nil
                if type(ownerSet) == "table" and type(ownerSet.Npcs) == "table" then
                    for nk in pairs(ownerSet.Npcs) do
                        ownerNpcKey = tostring(nk)
                        break
                    end
                end
                local qEntry = type(sqData[qId]) == "table" and sqData[qId] or {}
                local no = tonumber(qEntry.No) or 0
                local started = (no == 1)
                local readyToClaim = (no == 1 and qEntry.Done == true)
                local claimed = (no >= 2)
                local done = claimed
                local goals = {}
                local minPct = 100
                local rawMinPct = 100
                local hasStatGoal = false
                local allMet = true
                for _, g in ipairs(qMeta.Goals) do
                    if type(g) == "table" and g.Type == "Stat" and g.Stat then
                        hasStatGoal = true
                        local statCode = STAT_FIELD_TO_CODE[g.Stat] or tostring(g.Stat)
                        local req = tonumber(g.Amount) or 0
                        local rawCur = State.getStat(statCode)
                        local rawPct = (req > 0) and math.min(100, (rawCur / req) * 100) or 100
                        if rawPct < rawMinPct then
                            rawMinPct = rawPct
                        end
                        local cur = rawCur
                        local pct
                        local met
                        if g.FromStart == true and not started then
                            cur = 0
                            pct = 0
                            met = false
                        else
                            if g.FromStart == true and type(qEntry.Start) == "table" then
                                cur = math.max(0, rawCur - (tonumber(qEntry.Start[g.Stat]) or 0))
                            end
                            pct = (req > 0) and math.min(100, (cur / req) * 100) or 100
                            met = (req <= 0) or (cur >= req)
                        end
                        if not met then
                            allMet = false
                        end
                        if pct < minPct then
                            minPct = pct
                        end
                        table.insert(goals, {
                            statField = tostring(g.Stat),
                            statCode = statCode,
                            kind = "Stat",
                            current = cur,
                            req = req,
                            pct = pct,
                            met = met,
                            fromStart = g.FromStart == true,
                        })
                    elseif type(g) == "table" then
                        local req = tonumber(g.Amount or g.Req) or 0
                        if req > 0 or g.Type ~= nil then
                            local goalKey = g.Monster or g.Key or g.Stat or g.Type
                            local rawCur = 0
                            if g.Type == "Monster" and g.Monster ~= nil then
                                if type(qEntry.Defeats) == "table" then
                                    rawCur = tonumber(qEntry.Defeats[tostring(g.Monster)]) or 0
                                end
                            elseif goalKey ~= nil and qEntry[goalKey] ~= nil then
                                rawCur = tonumber(qEntry[goalKey]) or 0
                            elseif qEntry.Progress ~= nil then
                                rawCur = tonumber(qEntry.Progress) or 0
                            end
                            local cur = (g.FromStart == true and not started) and 0 or rawCur
                            local pct = (req > 0) and math.min(100, (cur / req) * 100) or (started and 100 or 0)
                            local met = (req <= 0) and started or (cur >= req)
                            if not met then
                                allMet = false
                            end
                            if pct < minPct then
                                minPct = pct
                            end
                            local monStr = g.Monster and tostring(g.Monster) or nil
                            local monName = tostring(g.Name or g.Monster or "")
                            local zId = (g.Type == "Monster") and resolveMonsterZoneId(monStr, monName) or nil
                            table.insert(goals, {
                                statField = tostring(goalKey or g.Type or "Extra"),
                                statCode = nil,
                                kind = tostring(g.Type or "Extra"),
                                monster = monStr,
                                monsterName = (#monName > 0) and monName or nil,
                                zoneId = zId,
                                current = cur,
                                req = req,
                                pct = pct,
                                met = met,
                                fromStart = g.FromStart == true,
                            })
                        end
                    end
                end
                if #goals == 0 then
                    minPct = 0
                    rawMinPct = 0
                    allMet = false
                elseif not hasStatGoal then
                    rawMinPct = minPct
                end
                table.insert(quests, {
                    id = tostring(qId),
                    name = tostring(qMeta.Name or qId),
                    no = no,
                    done = done,
                    claimed = claimed,
                    readyToClaim = readyToClaim,
                    started = started,
                    allMet = allMet or readyToClaim,
                    readinessPct = (readyToClaim or claimed) and 100 or (math.floor(minPct * 100) / 100),
                    statReadinessPct = (readyToClaim or claimed) and 100 or (math.floor(rawMinPct * 100) / 100),
                    goals = goals,
                    reward = qMeta.Reward,
                    price = price,
                    devProduct = devProduct,
                    isPaid = isPaid,
                    event = evName,
                    npcKey = ownerNpcKey,
                })
            end
        end
    end
    table.sort(quests, function(a, b)
        return a.id < b.id
    end)

    local eventShop = {}
    local seenShopNpc = {}
    local function pushShopItem(npcKey, ownerSet, shopMeta, npcMeta)
        local keyStr = tostring(npcKey or "")
        if #keyStr == 0 or seenShopNpc[keyStr] then
            return
        end
        if type(ownerSet) ~= "table" or ownerSet.Released == false then
            return
        end
        local setEv = tostring(ownerSet.Event or "")
        if setEv ~= "" and type(liveLock) == "table" and type(liveLock.Events) == "table" and liveLock.Events[setEv] ~= true then
            return
        end
        if shopMeta == nil and type(evHub) == "table" and type(evHub.Event) == "string" and #evHub.Event > 0 and setEv ~= evHub.Event then
            return
        end
        local price = tonumber(ownerSet.Price) or 0
        local devProduct = tonumber(ownerSet.DevProduct) or 0
        if price <= 0 and devProduct <= 0 then
            return
        end
        seenShopNpc[keyStr] = true
        local qId = (type(npcMeta) == "table" and npcMeta.Quest) and tostring(npcMeta.Quest) or nil
        if (not qId) and type(ownerSet.Quests) == "table" then
            for k in pairs(ownerSet.Quests) do
                qId = tostring(k)
                break
            end
        end
        local owned = false
        local started = false
        if qId then
            local qEntry = type(sqData[qId]) == "table" and sqData[qId] or {}
            local no = tonumber(qEntry.No) or 0
            started = (no == 1)
            owned = (no >= 2)
        end
        if not owned and type(ownerSet.ItemSets) == "table" then
            local foundAny = false
            local allOwned = true
            for _, iset in pairs(ownerSet.ItemSets) do
                if type(iset) == "table" then
                    if iset.InventoryItem then
                        foundAny = true
                        local ik = tostring(iset.InventoryItem)
                        if not (unwrapItemQty(ownedItems[ik]) > 0 or inv[ik] == true) then
                            allOwned = false
                        end
                    end
                    if type(iset.InventoryItems) == "table" then
                        for _, rawIk in pairs(iset.InventoryItems) do
                            foundAny = true
                            local ik = tostring(rawIk)
                            if not (unwrapItemQty(ownedItems[ik]) > 0 or inv[ik] == true) then
                                allOwned = false
                            end
                        end
                    end
                end
            end
            if foundAny and allOwned then
                owned = true
            end
        end
        if not owned and type(ownerSet.Skills) == "table" then
            for skId in pairs(ownerSet.Skills) do
                if inv[tostring(skId)] == true then
                    owned = true
                    break
                end
            end
        end
        local name = (type(shopMeta) == "table" and shopMeta.Name)
            or (type(npcMeta) == "table" and npcMeta.Name)
            or keyStr
        local line = (type(shopMeta) == "table" and shopMeta.Line) or ""
        local goalsText = (type(shopMeta) == "table" and shopMeta.Goals) or ""
        if qId and type(goalsText) == "string" and string.find(goalsText, "{goals}", 1, true) then
            local qMeta = rawQuests[qId]
            local gParts = {}
            if type(qMeta) == "table" and type(qMeta.Goals) == "table" then
                for _, g in ipairs(qMeta.Goals) do
                    if type(g) == "table" then
                        if g.Type == "Monster" then
                            table.insert(gParts, 1, tostring(g.Amount or 0) .. " " .. tostring(g.Name or g.Monster or "Mob") .. " kills")
                        elseif g.Type == "Stat" and g.Stat then
                            table.insert(gParts, State.formatNumber(g.Amount) .. " " .. tostring(STAT_FIELD_TO_CODE[g.Stat] or g.Stat))
                        end
                    end
                end
            end
            goalsText = string.gsub(goalsText, "{goals}", table.concat(gParts, ", "))
        end
        local kind = qId and "Quest"
            or ((type(ownerSet.Skills) == "table" and next(ownerSet.Skills) ~= nil) and "Skill" or "Cosmetic")
        table.insert(eventShop, {
            npcKey = keyStr,
            name = tostring(name),
            line = tostring(line),
            goalsText = tostring(goalsText),
            kind = kind,
            price = price,
            devProduct = devProduct,
            event = tostring(ownerSet.Event or ""),
            owned = owned,
            started = started,
            questId = qId,
        })
    end

    if type(setsMod) == "table" and type(setsMod.Sets) == "table" then
        for npcKey, shopMeta in pairs(evShopCfg) do
            local _, ownerSet = findOwningSet("Npcs", npcKey)
            local npcMeta = (type(ownerSet) == "table" and type(ownerSet.Npcs) == "table" and ownerSet.Npcs[npcKey]) or rawNpcs[npcKey]
            pushShopItem(npcKey, ownerSet, shopMeta, npcMeta)
        end
        for _, setTbl in pairs(setsMod.Sets) do
            if type(setTbl) == "table" and type(setTbl.Npcs) == "table" then
                for npcKey, npcMeta in pairs(setTbl.Npcs) do
                    pushShopItem(npcKey, setTbl, evShopCfg[npcKey], npcMeta)
                end
            end
        end
    end
    table.sort(eventShop, function(a, b)
        if a.price ~= b.price then
            return a.price < b.price
        end
        return a.name < b.name
    end)

    local snap = {
        activeEvents = activeEvents,
        activeSets = activeSets,
        npcs = npcs,
        quests = quests,
        eventShop = eventShop,
        weekendStatus = Registry.detectWeekendStatsStatus(),
    }
    cache.liveEvents = snap
    cache.liveEventsAt = now
    return snap
end

function Registry.invalidateLiveEventsCache()
    cache.liveEvents = nil
    cache.liveEventsAt = 0
end

-- --- Step-Function Training Breakpoints ---
local function resolveBtModeOptions(opts)
    local btMode = (type(opts) == "table" and opts.btMode ~= nil) and tostring(opts.btMode) or nil
    local safetyMult = (type(opts) == "table" and tonumber(opts.btSafetyMult)) or nil
    if btMode == nil or safetyMult == nil then
        pcall(function()
            local cfg = require("config")
            if type(cfg) == "table" and type(cfg.get) == "function" then
                if btMode == nil then
                    btMode = tostring(cfg.get("tr_bt_mode") or "Safe AFK")
                end
                if safetyMult == nil then
                    safetyMult = tonumber(cfg.get("tr_bt_safety_mult")) or 2.5
                end
            end
        end)
    end
    return btMode or "Safe AFK", safetyMult or 2.5
end

function Registry.getBtChainStepExponent(area, vIdx)
    local rawId = type(area) == "table" and tonumber(area.id) or nil
    local areaId = (rawId and rawId >= 1) and math.floor(rawId) or (tonumber(vIdx) or 1)
    return math.max(0, areaId - 1)
end

local function collectTrainingTiers(statCode, opts)
    local stat = tostring(statCode or "")
    local mq = tonumber(State.getStat("MainQuestNo")) or 0
    local tiers = {}

    local function hasTrainingTool(toolName)
        local char = State.getCharacter()
        if char and char:FindFirstChild(toolName) then
            return true, true
        end
        local bp = LocalPlayer and LocalPlayer:FindFirstChild("Backpack")
        if bp and bp:FindFirstChild(toolName) then
            return true, false
        end
        return false, false
    end

    local autoDumbbell = true
    local autoChain = true
    pcall(function()
        local cfg = require("config")
        if type(cfg) == "table" and type(cfg.get) == "function" then
            autoDumbbell = cfg.get("tr_auto_dumbbell") ~= false
            autoChain = cfg.get("tr_auto_chain") ~= false
        end
    end)

    local function pushTier(req, give, reqMq, label)
        local r = tonumber(req) or 0
        local g = tonumber(give) or 0
        local m = tonumber(reqMq) or 0
        if g <= 0 or mq < m then
            return
        end
        table.insert(tiers, {
            req = r,
            give = g,
            reqMq = m,
            label = tostring(label or stat),
        })
    end

    if stat == "FS" then
        local areas = Registry.getTrainingAreas("FS")
        for _, area in ipairs(areas) do
            if area.verified == true and area.part then
                pushTier(area.reqStat, area.give, area.reqMainQuest, area.name or area.label)
            end
        end
        local hasDbTool, holdingDb = hasTrainingTool("Fist Training2")
        if holdingDb or (autoDumbbell and hasDbTool) then
            local dumbbells = Registry.getDumbbells()
            for _, db in ipairs(dumbbells) do
                pushTier(db.reqStat, db.give, db.reqMainQuest, db.label)
            end
        end
    elseif stat == "BT" then
        local btMode, safetyMult = resolveBtModeOptions(opts)
        local isDeathMode = (btMode == "Death-Train")
        local areas = Registry.getTrainingAreas("BT")
        local verifiedAreas = {}
        for _, area in ipairs(areas) do
            if area.verified == true and area.part then
                local aReq = tonumber(area.reqStat) or 0
                local aDmg = tonumber(area.damage) or 0
                local safeReq = math.max(aReq, aDmg * safetyMult)
                local deathReq = math.max(aReq, (aDmg > 0) and (aDmg / 10) or aReq)
                pushTier(isDeathMode and deathReq or safeReq, area.give, area.reqMainQuest, area.name or area.label)
                if mq >= (tonumber(area.reqMainQuest) or 0) then
                    table.insert(verifiedAreas, area)
                end
            end
        end
        local hasChainTool, holdingChain = hasTrainingTool("BTWeight")
        if holdingChain or (autoChain and hasChainTool) then
            local chains = Registry.getBodyChains()
            for _, ch in ipairs(chains) do
                local reqMulti = tonumber(ch.reqMulti) or 0
                local areaStart = tonumber(ch.areaStartBT) or 0
                local baseReq = isDeathMode
                    and ((areaStart > 0) and areaStart or ((reqMulti > 0) and reqMulti or (tonumber(ch.reqStat) or 0)))
                    or ((reqMulti > 0) and reqMulti or ((areaStart > 0) and areaStart or (tonumber(ch.reqStat) or 0)))
                local reqGrowth = tonumber(ch.reqGrowth) or 2.65
                local chGive = math.max(1, tonumber(ch.give) or 1)
                local giveGrowth = tonumber(ch.giveGrowth) or 2
                local chReqMq = tonumber(ch.reqMainQuest) or 0
                if #verifiedAreas > 0 then
                    for vIdx, area in ipairs(verifiedAreas) do
                        local stepExp = Registry.getBtChainStepExponent(area, vIdx)
                        local stepReq = baseReq * (reqGrowth ^ stepExp)
                        local stepGive = chGive * (giveGrowth ^ stepExp)
                        local stepLabel = string.format("%s + %s", tostring(area.name or ("BT #" .. tostring(stepExp + 1))), tostring(ch.label or ("Chain #" .. tostring(ch.id))))
                        pushTier(stepReq, stepGive, math.max(chReqMq, tonumber(area.reqMainQuest) or 0), stepLabel)
                    end
                else
                    pushTier(baseReq, chGive, chReqMq, ch.label)
                end
            end
        end
    elseif stat == "PP" then
        local areas = Registry.getTrainingAreas("PP")
        for _, area in ipairs(areas) do
            if area.verified == true then
                pushTier(area.reqStat, area.give, area.reqMainQuest, area.name or area.label)
            end
        end
    elseif stat == "MS" or stat == "JF" then
        local weights = Registry.getLegWeights()
        for _, w in ipairs(weights) do
            local req = (stat == "MS") and (tonumber(w.reqMS) or tonumber(w.reqStat) or 0) or (tonumber(w.reqJF) or tonumber(w.reqStat) or 0)
            local tierId = tonumber(w.id) or 0
            local give = (tierId > 0) and (2 ^ tierId) or 1
            pushTier(req, give, 0, w.label)
        end
    else
        return nil
    end

    table.sort(tiers, function(a, b)
        if a.req ~= b.req then
            return a.req < b.req
        end
        return a.give > b.give
    end)
    return tiers
end

function Registry.getNextTrainingBreakpoint(statCode, opts)
    local stat = tostring(statCode or "")
    local tiers = collectTrainingTiers(stat, opts)
    if not tiers then
        return nil
    end
    local curVal = tonumber(State.getStat(stat)) or 0
    local curGive = 1
    for _, t in ipairs(tiers) do
        if curVal >= t.req and t.give > curGive then
            curGive = t.give
        end
    end

    local bestNext = nil
    for _, t in ipairs(tiers) do
        if t.req > curVal and t.give > curGive then
            if (not bestNext) or t.req < bestNext.req or (t.req == bestNext.req and t.give > bestNext.give) then
                bestNext = { req = t.req, give = t.give, label = t.label }
            end
        end
    end

    if not bestNext or bestNext.req <= curVal or bestNext.give <= curGive then
        return nil
    end

    local safeCurGive = math.max(curGive, 1)
    local btMode = (stat == "BT") and select(1, resolveBtModeOptions(opts)) or nil
    return {
        stat = stat,
        btMode = btMode,
        label = bestNext.label,
        req = bestNext.req,
        current = curVal,
        progressPct = math.clamp((curVal / bestNext.req) * 100, 0, 100),
        curGive = curGive,
        nextGive = bestNext.give,
        jumpMult = bestNext.give / safeCurGive,
    }
end

-- --- Empirical Tick-Cadence Calibrator ---
function Registry.loadEmpiricalCadence()
    local ec = cache.empiricalCadence
    if ec.loaded == true then
        return ec.entries
    end
    ec.loaded = true
    if type(isfile) == "function" and type(readfile) == "function" then
        local okEx, exists = pcall(isfile, ec.path)
        if okEx and exists then
            local okRead, raw = pcall(readfile, ec.path)
            if okRead and type(raw) == "string" and #raw > 0 then
                local okDec, decoded = pcall(function()
                    return game:GetService("HttpService"):JSONDecode(raw)
                end)
                if okDec and type(decoded) == "table" then
                    local validStats = { FS = true, BT = true, PP = true, MS = true, JF = true }
                    for key, v in pairs(decoded) do
                        local baseStat = (type(key) == "string") and (string.match(key, "^([A-Z]+):") or key) or nil
                        if baseStat and validStats[baseStat] and type(v) == "table" then
                            local cad = tonumber(v.cadence)
                            local samp = tonumber(v.samples)
                            if cad and cad == cad and cad ~= math.huge and cad ~= -math.huge and cad >= 0.25 and cad <= 2.5 and samp and samp == samp and samp >= 1 then
                                ec.entries[key] = {
                                    cadence = math.clamp(cad, 0.25, 2.5),
                                    samples = math.clamp(math.floor(samp), 1, 1000),
                                    updatedAt = tonumber(v.updatedAt) or 0,
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    return ec.entries
end

function Registry.saveEmpiricalCadence(force)
    local ec = cache.empiricalCadence
    if type(writefile) ~= "function" then
        return false
    end
    if force ~= true and (ec.dirty ~= true or (ec.lastSaveAt > 0 and (os.clock() - ec.lastSaveAt) < 60.0)) then
        return false
    end
    if ec.dirty ~= true and force == true and next(ec.entries) == nil then
        return false
    end
    if type(makefolder) == "function" then
        if type(isfolder) == "function" then
            local okDir1, exists1 = pcall(isfolder, "GenesisHub")
            if (not okDir1) or (not exists1) then
                pcall(makefolder, "GenesisHub")
            end
            local okDir2, exists2 = pcall(isfolder, "GenesisHub/cache")
            if (not okDir2) or (not exists2) then
                pcall(makefolder, "GenesisHub/cache")
            end
        else
            pcall(makefolder, "GenesisHub")
            pcall(makefolder, "GenesisHub/cache")
        end
    end
    local okEnc, json = pcall(function()
        return game:GetService("HttpService"):JSONEncode(ec.entries)
    end)
    if (not okEnc) or type(json) ~= "string" then
        return false
    end
    local tmpPath = ec.path .. ".tmp"
    local okTmp = pcall(writefile, tmpPath, json)
    local okWrite = pcall(writefile, ec.path, json)
    if okTmp and type(delfile) == "function" then
        pcall(delfile, tmpPath)
    end
    if okWrite then
        ec.dirty = false
        ec.lastSaveAt = os.clock()
        return true
    end
    return false
end

local function refreshBestAuraPctCache(now, data)
    if (cache.bestAuraPctCache.at or 0) > 0 and (now - cache.bestAuraPctCache.at) < 15.0 then
        return
    end
    local fullFieldMap = {
        FS = "FistStrength",
        BT = "BodyToughness",
        PP = "PsychicPower",
        MS = "MovementSpeed",
        JF = "JumpForce",
    }
    local byStat = { FS = 0, BT = 0, PP = 0, MS = 0, JF = 0 }
    local itemCfg = Registry.getItemConfig()
    local itemsMeta = type(itemCfg) == "table" and type(itemCfg.Items) == "table" and itemCfg.Items or nil
    if type(data) == "table" and type(data.Items) == "table" and itemsMeta then
        for itemId, qty in pairs(data.Items) do
            local qtyNum = unwrapItemQty(qty)
            if qtyNum > 0 then
                local meta = itemsMeta[itemId] or itemsMeta[tostring(itemId)]
                if type(meta) == "table" and meta.Type == "Aura" then
                    local bonusTbl = (type(meta.Stat) == "table" and meta.Stat)
                        or (type(meta.Stats) == "table" and meta.Stats)
                        or (type(meta.PassiveBonus) == "table" and meta.PassiveBonus)
                        or (type(meta.Bonus) == "table" and meta.Bonus)
                        or nil
                    if bonusTbl then
                        for sCode, sFull in pairs(fullFieldMap) do
                            local auraPct = tonumber(bonusTbl[sFull] or bonusTbl[sCode]) or 0
                            if auraPct > (byStat[sCode] or 0) then
                                byStat[sCode] = auraPct
                            end
                        end
                    end
                end
            end
        end
    end
    cache.bestAuraPctCache = { at = now, byStat = byStat }
end

function Registry.computeTheoreticalBaseRate(statCode, precomputed)
    local stat = tostring(statCode or "")
    local now = os.clock()
    local pre = type(precomputed) == "table" and precomputed or nil
    local mult = (pre and tonumber(pre.mult)) or math.max(1, tonumber(State.getMultiplier(stat)) or 1)
    local x2Mult = (pre and tonumber(pre.x2Mult)) or ((Registry.detectWeekendStatsStatus() == "Active (x2)") and 2 or 1)
    local useAfkPad = false
    if pre and pre.useAfkPad ~= nil then
        useAfkPad = pre.useAfkPad == true
    else
        pcall(function()
            local cfg = require("config")
            if type(cfg) == "table" and type(cfg.get) == "function" then
                useAfkPad = cfg.get("tr_ms_jf_use_afk_pad") == true
            end
        end)
    end
    local btMode, btSafetyMult = "Safe AFK", 2.5
    if stat == "BT" then
        if pre and pre.btMode ~= nil then
            btMode = pre.btMode
            btSafetyMult = tonumber(pre.btSafetyMult) or 2.5
        else
            btMode, btSafetyMult = resolveBtModeOptions(nil)
        end
    end
    local curGive = (pre and tonumber(pre.curGive)) or 1
    if not (pre and pre.curGive ~= nil) then
        local curVal = tonumber(State.getStat(stat)) or 0
        local tiers = (pre and type(pre.tiers) == "table") and pre.tiers or collectTrainingTiers(stat)
        if type(tiers) == "table" then
            for _, t in ipairs(tiers) do
                if curVal >= (tonumber(t.req) or 0) and (tonumber(t.give) or 0) > curGive then
                    curGive = tonumber(t.give) or curGive
                end
            end
        end
    end
    local gearMult = pre and tonumber(pre.gearMult) or nil
    if gearMult == nil then
        local fullFieldMap = {
            FS = "FistStrength",
            BT = "BodyToughness",
            PP = "PsychicPower",
            MS = "MovementSpeed",
            JF = "JumpForce",
        }
        local fullField = fullFieldMap[stat] or stat
        local passPct = 0
        local bestAuraPct = 0
        local data = State.getClientData()
        if type(data) == "table" then
            if type(data.PassiveBonus) == "table" then
                passPct = tonumber(data.PassiveBonus[fullField] or data.PassiveBonus[stat]) or 0
            end
            refreshBestAuraPctCache(now, data)
            if (tonumber(State.getStat("PP")) or 0) >= 1e9 then
                bestAuraPct = tonumber(cache.bestAuraPctCache.byStat[stat]) or 0
            end
        end
        gearMult = math.clamp(1.0 + math.max(0, passPct) / 100.0 + math.max(0, bestAuraPct) / 100.0, 1.0, 50.0)
    end
    local baseRate = math.max(1, curGive * mult * x2Mult * gearMult)
    return baseRate, curGive, {
        mult = mult,
        x2Mult = x2Mult,
        useAfkPad = useAfkPad,
        btMode = btMode,
        btSafetyMult = btSafetyMult,
        curGive = curGive,
        gearMult = gearMult,
    }
end

function Registry.getEmpiricalCadence(statCode, useAfkPadOverride)
    local stat = tostring(statCode or "")
    local useAfkPad = useAfkPadOverride
    if useAfkPad == nil and (stat == "MS" or stat == "JF") then
        useAfkPad = false
        pcall(function()
            local cfg = require("config")
            if type(cfg) == "table" and type(cfg.get) == "function" then
                useAfkPad = cfg.get("tr_ms_jf_use_afk_pad") == true
            end
        end)
    end
    local defaultCadence = 1.0
    local modeTag = "Default"
    if stat == "BT" then
        defaultCadence = 0.82
        modeTag = tostring(select(1, resolveBtModeOptions(nil)) or "Safe AFK")
    elseif stat == "MS" then
        defaultCadence = useAfkPad and 0.65 or 0.50
        modeTag = useAfkPad and "Pad" or "Remote"
    elseif stat == "JF" then
        defaultCadence = useAfkPad and 1.50 or 0.50
        modeTag = useAfkPad and "Pad" or "Remote"
    end
    local modeKey = stat .. ":" .. modeTag
    Registry.loadEmpiricalCadence()
    local entry = cache.empiricalCadence.entries[modeKey] or cache.empiricalCadence.entries[stat]
    if type(entry) == "table" and (tonumber(entry.samples) or 0) >= 2 then
        local cad = tonumber(entry.cadence)
        if cad and cad == cad and cad >= 0.25 and cad <= 2.5 then
            return cad, true, math.floor(tonumber(entry.samples) or 0)
        end
    end
    return defaultCadence, false, (type(entry) == "table" and math.floor(tonumber(entry.samples) or 0) or 0)
end

function Registry.recordEmpiricalCadence(statCode, actualRatePerSec)
    local stat = tostring(statCode or "")
    if stat ~= "FS" and stat ~= "BT" and stat ~= "PP" and stat ~= "MS" and stat ~= "JF" then
        return false, nil
    end
    local actual = tonumber(actualRatePerSec)
    if (not actual) or actual ~= actual or actual == math.huge or actual <= 0 then
        return false, nil
    end
    local baseRate, _, meta = Registry.computeTheoreticalBaseRate(stat)
    if (not baseRate) or baseRate <= 0 then
        return false, nil
    end
    local obs = actual / baseRate
    if obs ~= obs or obs == math.huge or obs < 0.25 or obs > 2.5 then
        return false, nil
    end
    local modeTag = "Default"
    if stat == "BT" then
        modeTag = tostring((type(meta) == "table" and meta.btMode) or select(1, resolveBtModeOptions(nil)) or "Safe AFK")
    elseif stat == "MS" or stat == "JF" then
        modeTag = (type(meta) == "table" and meta.useAfkPad == true) and "Pad" or "Remote"
    end
    local modeKey = stat .. ":" .. modeTag
    Registry.loadEmpiricalCadence()
    local prev = cache.empiricalCadence.entries[modeKey]
    if type(prev) ~= "table" or (tonumber(prev.samples) or 0) <= 0 then
        cache.empiricalCadence.entries[modeKey] = {
            cadence = obs,
            samples = 1,
            updatedAt = os.time(),
        }
        cache.empiricalCadence.dirty = true
        return true, obs
    end
    local prevCad = math.clamp(tonumber(prev.cadence) or obs, 0.25, 2.5)
    local prevSamples = math.max(1, math.floor(tonumber(prev.samples) or 1))
    local alpha = (prevSamples < 5) and 0.30 or 0.15
    local newCad = math.clamp((alpha * obs) + ((1.0 - alpha) * prevCad), 0.25, 2.5)
    local nextSamples = math.min(1000, prevSamples + 1)
    prev.cadence = newCad
    prev.samples = nextSamples
    prev.updatedAt = os.time()
    cache.empiricalCadence.dirty = true
    if nextSamples == 2 or (math.abs(newCad - prevCad) / math.max(prevCad, 0.01)) >= 0.03 then
        cache.coldRateCache[stat] = nil
    end
    Registry.saveEmpiricalCadence(false)
    return true, newCad
end

function Registry.getEmpiricalCadenceSnapshot()
    Registry.loadEmpiricalCadence()
    local out = {}
    for stat, entry in pairs(cache.empiricalCadence.entries) do
        if type(entry) == "table" then
            local cad = tonumber(entry.cadence) or 1.0
            local samp = math.floor(tonumber(entry.samples) or 0)
            out[stat] = {
                cadence = math.floor(cad * 1000 + 0.5) / 1000,
                samples = samp,
                calibrated = (samp >= 2),
            }
        end
    end
    return out
end

function Registry.invalidateColdRateCache(statCode)
    if statCode == nil then
        cache.coldRateCache = {}
    else
        cache.coldRateCache[tostring(statCode)] = nil
    end
end

function Registry.estimateStatRatePerSec(statCode, opts)
    local stat = tostring(statCode or "")
    local now = os.clock()
    local mult = math.max(1, tonumber(State.getMultiplier(stat)) or 1)
    local x2Mult = (Registry.detectWeekendStatsStatus() == "Active (x2)") and 2 or 1
    local useAfkPad = false
    pcall(function()
        local cfg = require("config")
        if type(cfg) == "table" and type(cfg.get) == "function" then
            useAfkPad = cfg.get("tr_ms_jf_use_afk_pad") == true
        end
    end)
    local btMode, btSafetyMult = "Safe AFK", 2.5
    if stat == "BT" then
        btMode, btSafetyMult = resolveBtModeOptions(nil)
    end
    local curVal = tonumber(State.getStat(stat)) or 0
    local curGive = 1
    local tiers = collectTrainingTiers(stat)
    if type(tiers) == "table" then
        for _, t in ipairs(tiers) do
            if curVal >= (tonumber(t.req) or 0) and (tonumber(t.give) or 0) > curGive then
                curGive = tonumber(t.give) or curGive
            end
        end
    end
    local fullFieldMap = {
        FS = "FistStrength",
        BT = "BodyToughness",
        PP = "PsychicPower",
        MS = "MovementSpeed",
        JF = "JumpForce",
    }
    local fullField = fullFieldMap[stat] or stat
    local passPct = 0
    local bestAuraPct = 0
    local data = State.getClientData()
    if type(data) == "table" then
        if type(data.PassiveBonus) == "table" then
            passPct = tonumber(data.PassiveBonus[fullField] or data.PassiveBonus[stat]) or 0
        end
        refreshBestAuraPctCache(now, data)
        if (tonumber(State.getStat("PP")) or 0) >= 1e9 and type(cache.bestAuraPctCache.byStat) == "table" then
            bestAuraPct = tonumber(cache.bestAuraPctCache.byStat[stat]) or 0
        end
    end
    local gearMult = math.clamp(1.0 + math.max(0, passPct) / 100.0 + math.max(0, bestAuraPct) / 100.0, 1.0, 50.0)
    local gearKey = math.floor(gearMult * 100 + 0.5)
    local cadence = Registry.getEmpiricalCadence(stat, useAfkPad)
    local cacheKey = tostring(mult)
        .. ":" .. tostring(x2Mult)
        .. ":" .. tostring(useAfkPad)
        .. ":" .. tostring(math.floor(cadence * 1000 + 0.5))
        .. ":" .. tostring(curGive)
        .. ":" .. tostring(gearKey)
    if stat == "BT" then
        cacheKey = cacheKey .. ":" .. tostring(btMode) .. ":" .. tostring(btSafetyMult)
    end
    local cachedEntry = cache.coldRateCache[stat]
    local estRate = nil
    if cachedEntry and cachedEntry.key == cacheKey and (now - cachedEntry.at) < 5.0 then
        estRate = cachedEntry.rate
    end
    if estRate == nil then
        local baseRate, resolvedGive, meta = Registry.computeTheoreticalBaseRate(stat, {
            mult = mult,
            x2Mult = x2Mult,
            useAfkPad = useAfkPad,
            btMode = btMode,
            btSafetyMult = btSafetyMult,
            curGive = curGive,
            tiers = tiers,
            gearMult = gearMult,
        })
        estRate = math.max(1, baseRate * cadence)
        local finalGearKey = math.floor(((type(meta) == "table" and tonumber(meta.gearMult)) or gearMult) * 100 + 0.5)
        local finalKey = tostring(mult)
            .. ":" .. tostring(x2Mult)
            .. ":" .. tostring(useAfkPad)
            .. ":" .. tostring(math.floor(cadence * 1000 + 0.5))
            .. ":" .. tostring(resolvedGive or curGive)
            .. ":" .. tostring(finalGearKey)
        if stat == "BT" then
            finalKey = finalKey .. ":" .. tostring(btMode) .. ":" .. tostring(btSafetyMult)
        end
        cache.coldRateCache[stat] = { at = now, key = finalKey, rate = estRate }
    end
    if type(opts) == "table" and opts.useColdEstimate == true then
        return estRate, "estimated"
    end
    local rolling = tonumber(State.getRollingRatePerSec(stat, true)) or 0
    if rolling > 0 and rolling >= (estRate * 0.20) then
        return rolling, "rolling"
    end
    return estRate, "estimated"
end

function Registry.estimatePiecewiseEta(statCode, targetVal, currentRatePerSec, opts)
    local stat = tostring(statCode or "")
    local curVal = tonumber(State.getStat(stat)) or 0
    local target = tonumber(targetVal) or 0
    local rate = tonumber(currentRatePerSec) or 0

    if target <= curVal then
        return 0, {
            linearEtaSec = 0,
            piecewiseEtaSec = 0,
            savedSec = 0,
            jumpCount = 0,
            jumps = {},
        }
    end
    if rate <= 0 then
        return nil, nil
    end

    local linearEtaSec = (target - curVal) / rate
    local tiers = collectTrainingTiers(stat, opts)
    if not tiers or #tiers == 0 then
        return linearEtaSec, {
            linearEtaSec = linearEtaSec,
            piecewiseEtaSec = linearEtaSec,
            savedSec = 0,
            jumpCount = 0,
            jumps = {},
        }
    end

    local curGive = 1
    for _, t in ipairs(tiers) do
        if curVal >= t.req and t.give > curGive then
            curGive = t.give
        end
    end

    local baseRatePerGive = rate / math.max(curGive, 1)
    local simVal = curVal
    local simGive = curGive
    local piecewiseSec = 0
    local jumps = {}

    for _, t in ipairs(tiers) do
        if t.req > simVal and t.req < target and t.give > simGive then
            piecewiseSec += (t.req - simVal) / (baseRatePerGive * simGive)
            table.insert(jumps, {
                label = t.label,
                req = t.req,
                fromGive = simGive,
                toGive = t.give,
                jumpMult = t.give / math.max(simGive, 1),
            })
            simVal = t.req
            simGive = t.give
        end
    end

    piecewiseSec += (target - simVal) / (baseRatePerGive * simGive)
    return piecewiseSec, {
        linearEtaSec = linearEtaSec,
        piecewiseEtaSec = piecewiseSec,
        savedSec = math.max(0, linearEtaSec - piecewiseSec),
        jumpCount = #jumps,
        jumps = jumps,
        nextJumpLabel = jumps[1] and jumps[1].label or nil,
        nextJumpMult = jumps[1] and jumps[1].jumpMult or nil,
        nextJumpReq = jumps[1] and jumps[1].req or nil,
    }
end

function Registry.estimatePiecewiseEtaWithBoost(statCode, targetVal, currentRatePerSec, boostDelaySec, boostFactor)
    local stat = tostring(statCode or "")
    local curVal = tonumber(State.getStat(stat)) or 0
    local target = tonumber(targetVal) or 0
    local rate = tonumber(currentRatePerSec) or 0
    local factor = tonumber(boostFactor) or 1

    if target <= curVal then
        return 0, {
            linearEtaSec = 0,
            baselineEtaSec = 0,
            compoundedEtaSec = 0,
            savedSec = 0,
            jumpCount = 0,
            jumps = {},
        }
    end
    if rate <= 0 then
        return nil, nil
    end
    if factor <= 1.001 or boostDelaySec == nil then
        return Registry.estimatePiecewiseEta(statCode, targetVal, currentRatePerSec)
    end

    local basePwSec, baseInfo = Registry.estimatePiecewiseEta(statCode, targetVal, currentRatePerSec)
    if basePwSec == nil or type(baseInfo) ~= "table" then
        return nil, nil
    end

    local linearEtaSec = baseInfo.linearEtaSec or ((target - curVal) / rate)
    local tiers = collectTrainingTiers(stat)
    local delayLeft = math.max(0, tonumber(boostDelaySec) or 0)
    if not tiers or #tiers == 0 then
        local compSec = 0
        if delayLeft <= 0 then
            compSec = linearEtaSec / factor
        elseif delayLeft < linearEtaSec then
            compSec = delayLeft + ((linearEtaSec - delayLeft) / factor)
        else
            compSec = linearEtaSec
        end
        return compSec, {
            baselineEtaSec = basePwSec,
            compoundedEtaSec = compSec,
            savedSec = math.max(0, basePwSec - compSec),
            linearEtaSec = linearEtaSec,
            jumpCount = 0,
            jumps = {},
        }
    end

    local curGive = 1
    for _, t in ipairs(tiers) do
        if curVal >= t.req and t.give > curGive then
            curGive = t.give
        end
    end

    local baseRatePerGive = rate / math.max(curGive, 1)
    local simVal = curVal
    local simGive = curGive
    local elapsed = 0
    local boostActive = (delayLeft <= 0)
    local speedMult = boostActive and factor or 1.0
    local jumps = {}

    for _, t in ipairs(tiers) do
        if t.req > simVal and t.req < target and t.give > simGive then
            if not boostActive then
                local segRate = baseRatePerGive * simGive
                local segTime = (t.req - simVal) / segRate
                if segTime <= delayLeft then
                    elapsed += segTime
                    delayLeft -= segTime
                    if delayLeft <= 0 then
                        boostActive = true
                        speedMult = factor
                    end
                else
                    simVal += segRate * delayLeft
                    elapsed += delayLeft
                    delayLeft = 0
                    boostActive = true
                    speedMult = factor
                    elapsed += (t.req - simVal) / (segRate * speedMult)
                end
            else
                elapsed += (t.req - simVal) / (baseRatePerGive * simGive * speedMult)
            end
            table.insert(jumps, {
                label = t.label,
                req = t.req,
                fromGive = simGive,
                toGive = t.give,
                jumpMult = t.give / math.max(simGive, 1),
            })
            simVal = t.req
            simGive = t.give
        end
    end

    if target > simVal then
        local segRate = baseRatePerGive * simGive
        if not boostActive then
            local segTime = (target - simVal) / segRate
            if segTime <= delayLeft then
                elapsed += segTime
            else
                simVal += segRate * delayLeft
                elapsed += delayLeft + ((target - simVal) / (segRate * factor))
            end
        else
            elapsed += (target - simVal) / (segRate * speedMult)
        end
    end

    return elapsed, {
        baselineEtaSec = basePwSec,
        compoundedEtaSec = elapsed,
        savedSec = math.max(0, basePwSec - elapsed),
        linearEtaSec = linearEtaSec,
        jumpCount = #jumps,
        jumps = jumps,
        nextJumpLabel = jumps[1] and jumps[1].label or nil,
        nextJumpMult = jumps[1] and jumps[1].jumpMult or nil,
        nextJumpReq = jumps[1] and jumps[1].req or nil,
    }
end

function Registry.getDiscoveredCounts()
    return {
        fsAreas = #Registry.getTrainingAreas("FS"),
        btAreas = #Registry.getTrainingAreas("BT"),
        ppAreas = #Registry.getTrainingAreas("PP"),
        monsterZones = #Registry.getMonsterZones(),
        legWeights = #Registry.getLegWeights(),
        dumbbells = #Registry.getDumbbells(),
        chains = #Registry.getBodyChains(),
        packs = #Registry.getPacks(),
        shopItems = #Registry.getShopItems(),
        npcs = #Registry.getNPCs(),
    }
end

return Registry
