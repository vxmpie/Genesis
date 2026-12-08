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
local cache = {
    training = {},
    legWeights = nil,
    dumbbells = nil,
    chains = nil,
    monsterZones = nil,
    packs = nil,
    shopItems = nil,
    npcs = nil,
    afkPads = nil,
}

-- --- Safe Native Module Loader ---
local function safeRequire(key, finderFn)
    if cachedModules[key] ~= nil then
        return cachedModules[key] or nil
    end
    local ok, inst = pcall(finderFn)
    if not ok or not inst then
        return nil
    end
    local okReq, mod = pcall(require, inst)
    if okReq and type(mod) == "table" then
        cachedModules[key] = mod
        return mod
    end
    cachedModules[key] = false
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
    if not cds or not cds.FS_Training then
        State.fireRemote({ "RequestTrainingData" })
    end
    if not rc or not rc.Quest_INFO then
        State.fireRemote({ "RequestQuestInfo" })
    end
end

function Registry.refresh()
    cache.training = {}
    cache.legWeights = nil
    cache.dumbbells = nil
    cache.chains = nil
    cache.monsterZones = nil
    cache.packs = nil
    cache.shopItems = nil
    cache.npcs = nil
    cache.afkPads = nil
    Registry.ensurePopulated()
end

-- --- Safe Stand CFrame Calculator ---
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
        rayParams.FilterDescendantsInstances = ignore
        local origin = Vector3.new(pos.X, pos.Y + (size.Y * 0.45), pos.Z)
        local hit = Workspace:Raycast(origin, Vector3.new(0, -(size.Y + 25), 0), rayParams)
        if hit and hit.Position.Y >= (pos.Y - size.Y * 0.5) and hit.Position.Y <= (pos.Y + size.Y * 0.5) then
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

function Registry.getTrainingAreas(statKey)
    if cache.training[statKey] and #cache.training[statKey] > 0 then
        return cache.training[statKey]
    end
    local list = {}
    local seenParts = {}
    local cds = Registry.getCDS()
    local tblKey = statKey .. "_Training"
    local rawTbl = cds and cds[tblKey] or nil

    if type(rawTbl) == "table" then
        for idx, entry in pairs(rawTbl) do
            if type(entry) == "table" then
                local req = type(entry.Req) == "table" and entry.Req or {}
                local part = req.BeInPart
                if typeof(part) == "Instance" and part:IsA("BasePart") then
                    seenParts[part] = true
                else
                    part = nil
                end
                local statReq, mqReq = extractReqStat(req, statKey)
                local give = tonumber(entry.Give or entry.GiveMulti or entry.Multi) or 0
                local dmg = tonumber(entry.Damage or entry.Dmg) or 0
                local numIdx = tonumber(idx) or 0
                local label = tostring(entry.Name or entry.AreaName or (part and part.Name) or (statKey .. " #" .. tostring(idx)))
                table.insert(list, {
                    id = numIdx,
                    rawKey = idx,
                    stat = statKey,
                    label = label,
                    part = part,
                    reqStat = statReq,
                    reqMainQuest = mqReq,
                    give = give,
                    damage = dmg,
                    afk = entry.AFK == true,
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
                    if desc:IsA("BasePart") and not seenParts[desc] and string.find(string.lower(desc.Name), "training", 1, true) then
                        seenParts[desc] = true
                        table.insert(list, {
                            id = #list + 1,
                            rawKey = desc.Name,
                            stat = statKey,
                            label = child.Name .. " - " .. desc.Name,
                            part = desc,
                            reqStat = 0,
                            reqMainQuest = 0,
                            give = #list + 1,
                            damage = 0,
                            afk = true,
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
    return list
end

-- --- Leg Weights, Dumbbells & Body Chains ---
function Registry.getLegWeights()
    if cache.legWeights and #cache.legWeights > 0 then
        return cache.legWeights
    end
    local list = {}
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local wf = sg and sg:FindFirstChild("WeightFrame")
    if wf then
        for _, child in ipairs(wf:GetDescendants()) do
            if child:IsA("TextButton") or child:IsA("ImageButton") then
                local tierNum = tonumber(string.match(child.Name, "%d+"))
                if tierNum and tierNum >= 1 then
                    local txt = child:IsA("TextButton") and (child.Text or "") or ""
                    local reqNum = 0
                    for _, sub in ipairs(child:GetDescendants()) do
                        if sub:IsA("TextLabel") and sub.Text and #sub.Text > 0 then
                            local parsed = State.parseShorthand(string.match(sub.Text, "([%d%.]+[A-Za-z]*)") or "")
                            if parsed > reqNum then
                                reqNum = parsed
                            end
                            if #txt == 0 then
                                txt = sub.Text
                            end
                        end
                    end
                    local idx = tierNum - 1
                    if idx >= 1 then
                        table.insert(list, {
                            id = idx,
                            label = (#txt > 0) and txt or ("Weight Tier " .. tostring(idx)),
                            reqStat = reqNum,
                            button = child,
                        })
                    end
                end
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
                if n and child.Text and #child.Text > 0 then
                    labelMap[n] = child.Text
                end
            end
        end
    end

    if type(rawTbl) == "table" then
        for idx, entry in pairs(rawTbl) do
            local numIdx = tonumber(idx)
            if numIdx and type(entry) == "table" then
                local req = tonumber(entry.Req or entry.ReqStat or entry.FistStrength or entry.BodyToughness or entry.AreaStartBT) or 0
                if type(entry.Req) == "table" then
                    req = tonumber(entry.Req.FistStrength or entry.Req.BodyToughness) or req
                end
                local give = tonumber(entry.Give or entry.GiveMulti or entry.Multi) or 0
                local areaStartBT = tonumber(entry.AreaStartBT) or req
                local label = tostring(entry.Name or labelMap[numIdx] or (prefix .. " #" .. tostring(numIdx)))
                table.insert(list, {
                    id = numIdx,
                    label = label,
                    reqStat = req,
                    areaStartBT = areaStartBT,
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

    if spawns then
        for _, zoneFolder in ipairs(spawns:GetChildren()) do
            local id = tonumber(zoneFolder.Name)
            local center = zoneFolder:FindFirstChild("CenterPart")
            if id and center and center:IsA("BasePart") then
                local info = type(areaInfo) == "table" and (areaInfo[id] or areaInfo[tostring(id)]) or nil
                local bt = tonumber(center:GetAttribute("BT")) or (type(info) == "table" and tonumber(info.BT)) or 0
                local pp = tonumber(center:GetAttribute("PP")) or (type(info) == "table" and tonumber(info.PP)) or 0
                local tp = tonumber(center:GetAttribute("TP")) or (type(info) == "table" and tonumber(info.TP)) or 0
                local zoneName = (type(info) == "table" and (info.Name or info.NPCName)) or ("Zone " .. tostring(id))
                table.insert(list, {
                    id = id,
                    name = tostring(zoneName),
                    label = string.format("Zone %d: %s", id, tostring(zoneName)),
                    centerPart = center,
                    position = center.Position,
                    bt = bt,
                    pp = pp,
                    tp = tp,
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
        if hum and hrp and hum.Health > 0 then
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

-- --- Skills, Quests, Packs, Shop & World Landmarks ---
function Registry.getUnlockedSkills()
    local unlocked = {
        Punch = true,
        SpherePunch = false,
        BulletPunch = false,
        SoulAttack = false,
        SlamHammer = false,
        SwordRain = false,
        Invisible = false,
        Fly = false,
    }
    local mq = State.getStat("MainQuestNo")
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local sCfg = Registry.getSpecialSkillConfig()

    if mq >= 4 and pp >= 100 then
        unlocked.Invisible = true
    end
    if mq >= 10 then
        unlocked.Fly = true
    end
    if fs >= 10000 then
        unlocked.SpherePunch = true
    end
    if fs >= 1000000 then
        unlocked.BulletPunch = true
    end
    if pp >= 1000000 then
        unlocked.SoulAttack = true
    end

    local cds = Registry.getCDS()
    local uInfo = cds and cds.Unlocked_INFO or nil
    if type(uInfo) == "table" then
        for name, req in pairs(uInfo) do
            if type(req) == "table" then
                local okMq = (not req.MainQuest) or (mq >= (tonumber(req.MainQuest) or 0))
                local okFs = (not req.FistStrength) or (fs >= (tonumber(req.FistStrength) or 0))
                local okPp = (not req.PsychicPower) or (pp >= (tonumber(req.PsychicPower) or 0))
                if okMq and okFs and okPp then
                    local lname = string.lower(tostring(name))
                    if string.find(lname, "sphere", 1, true) then
                        unlocked.SpherePunch = true
                    elseif string.find(lname, "bullet", 1, true) then
                        unlocked.BulletPunch = true
                    elseif string.find(lname, "soul", 1, true) then
                        unlocked.SoulAttack = true
                    elseif string.find(lname, "slam", 1, true) or string.find(lname, "hammer", 1, true) then
                        unlocked.SlamHammer = true
                    elseif string.find(lname, "sword", 1, true) or string.find(lname, "rain", 1, true) then
                        unlocked.SwordRain = true
                    elseif string.find(lname, "invis", 1, true) then
                        unlocked.Invisible = true
                    elseif string.find(lname, "fly", 1, true) then
                        unlocked.Fly = true
                    end
                end
            end
        end
    end

    if type(sCfg) == "table" and type(sCfg.IsReleased) == "function" then
        local okSlam, resSlam = pcall(sCfg.IsReleased, "SlamHammer")
        if okSlam and resSlam and mq >= 30 then
            unlocked.SlamHammer = true
        end
        local okRain, resRain = pcall(sCfg.IsReleased, "SwordRain")
        if okRain and resRain and mq >= 35 then
            unlocked.SwordRain = true
        end
    end

    return unlocked
end

function Registry.getQuestInfo()
    local rc = Registry.getRemoteController()
    return rc and rc.Quest_INFO or nil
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
                local price = 0
                if type(prices) == "table" then
                    price = tonumber(prices[numId] or prices[tostring(numId)]) or 0
                elseif type(prices) == "number" then
                    price = prices
                end
                table.insert(list, {
                    id = numId,
                    name = tostring(name),
                    price = price,
                    label = string.format("#%d %s (%s Shards)", numId, tostring(name), State.formatNumber(price)),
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

function Registry.getShopItems()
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
                local itemId = tostring(entry.ItemID or entry.Id or id)
                local price = tonumber(entry.Price or entry.ShardPrice or entry.Cost) or 0
                local name = tostring(entry.Name or entry.DisplayName or itemId)
                table.insert(list, {
                    id = itemId,
                    name = name,
                    price = price,
                    label = string.format("%s (%s Shards)", name, State.formatNumber(price)),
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
    for _, desc in ipairs(container:GetDescendants()) do
        if desc:IsA("BasePart") then
            table.insert(pads, desc)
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
