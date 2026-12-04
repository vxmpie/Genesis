-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

-- ================= TOWN SERVICE =================
local TownService = {}
local LocalPlayer = Players.LocalPlayer
local collectCooldowns = {}
local collectCooldownCount = 0
local cachedClientLife = nil
local cachedClientLifeAt = 0
local cachedClientLifeChildCount = -1
local cachedClientLifeFolder = nil

local function invalidateClientLifeCache()
    cachedClientLife = nil
    cachedClientLifeAt = 0
    cachedClientLifeChildCount = -1
    cachedClientLifeFolder = nil
end

local function setCollectCooldown(cdKey, now)
    if collectCooldowns[cdKey] == nil then
        collectCooldownCount = collectCooldownCount + 1
    end
    collectCooldowns[cdKey] = now
    if collectCooldownCount > 64 then
        local remaining = 0
        for k, ts in pairs(collectCooldowns) do
            if (now - ts) > 60 then
                collectCooldowns[k] = nil
            else
                remaining = remaining + 1
            end
        end
        collectCooldownCount = remaining
    end
end

local Shared = ReplicatedStorage:FindFirstChild("Shared")
local DataFolder = Shared and Shared:FindFirstChild("Data")

local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, mod = pcall(require, inst)
    return ok and mod or nil
end

local SharedConfig = safeRequire(Shared and Shared:FindFirstChild("Config"))
local LifeData = safeRequire(DataFolder and DataFolder:FindFirstChild("Life"))
local LifeSpots = safeRequire(DataFolder and DataFolder:FindFirstChild("LifeSpots"))

local function getScale()
    if type(SharedConfig) == "table" and type(SharedConfig.S) == "number" then
        return SharedConfig.S
    end
    return 3.5
end

local function getRootPart()
    local char = LocalPlayer and LocalPlayer.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function spotToWorld(spotTable, idx)
    if type(spotTable) ~= "table" or type(idx) ~= "number" then
        return nil
    end
    local spot = spotTable[idx + 1] or spotTable[idx]
    if type(spot) ~= "table" or not spot.x or not spot.z then
        return nil
    end
    local scale = getScale()
    local y = type(spot.y) == "number" and (spot.y * scale) or 3
    return Vector3.new(spot.x * scale, y, spot.z * scale)
end

local function getHideSpots()
    return (type(LifeSpots) == "table" and LifeSpots.HIDE_SPOTS)
        or (type(LifeData) == "table" and LifeData.HIDE_SPOTS)
        or nil
end

-- ================= CLIENTLIFE SCANNER =================
local function classifyClientLifeModel(model, prompt)
    local parts = {
        string.lower(tostring(model and model.Name or "")),
        string.lower(tostring(prompt and prompt.Name or "")),
        string.lower(tostring(prompt and prompt.ActionText or "")),
        string.lower(tostring(prompt and prompt.ObjectText or "")),
    }
    local combined = table.concat(parts, " ")
    local attrType = string.lower(tostring(
        (prompt and (prompt:GetAttribute("Kind") or prompt:GetAttribute("Type")))
        or (model and (model:GetAttribute("Kind") or model:GetAttribute("Type")))
        or ""
    ))

    if attrType == "cat" or string.find(combined, "cat", 1, true) or string.find(combined, "kucing", 1, true) then
        return "cat"
    end
    if attrType == "card" or string.find(combined, "card", 1, true) or string.find(combined, "kartu", 1, true) then
        return "card"
    end
    if attrType == "gift" or string.find(combined, "gift", 1, true) or string.find(combined, "hadiah", 1, true) then
        return "gift"
    end
    return nil
end

local function scanClientLife()
    local clientLife = Workspace:FindFirstChild("ClientLife")
    if not clientLife then
        invalidateClientLifeCache()
        return { gift = {}, card = {}, cat = {}, questMarkerPos = nil, npcs = {} }
    end

    local now = os.clock()
    local children = clientLife:GetChildren()
    local childCount = #children
    if cachedClientLife ~= nil
        and cachedClientLifeFolder == clientLife
        and cachedClientLifeChildCount == childCount
        and (now - cachedClientLifeAt) < 1.0
    then
        return cachedClientLife
    end

    local results = { gift = {}, card = {}, cat = {}, questMarkerPos = nil, npcs = {} }
    local marker = clientLife:FindFirstChild("QuestMarker")
    if marker then
        results.questMarkerPos = Movement.getInstancePosition(marker)
    end

    for _, child in ipairs(children) do
        if child.Name ~= "QuestMarker" then
            local foundPrompt = nil
            for _, desc in ipairs(child:GetDescendants()) do
                if desc:IsA("ProximityPrompt") and desc.Enabled then
                    foundPrompt = desc
                    break
                end
            end

            local pos = (foundPrompt and Movement.getPromptPosition(foundPrompt))
                or Movement.getInstancePosition(child)
            local kind = classifyClientLifeModel(child, foundPrompt)
            local attrId = (foundPrompt and (foundPrompt:GetAttribute("Id") or foundPrompt:GetAttribute("GiftId") or foundPrompt:GetAttribute("CardId")))
                or child:GetAttribute("Id")
                or child:GetAttribute("GiftId")
                or child:GetAttribute("CardId")

            if kind and pos then
                table.insert(results[kind], {
                    model = child,
                    prompt = foundPrompt,
                    id = attrId,
                    pos = pos,
                    name = child.Name,
                })
            elseif pos then
                results.npcs[child.Name] = {
                    model = child,
                    prompt = foundPrompt,
                    pos = pos,
                }
            end
        end
    end

    cachedClientLife = results
    cachedClientLifeAt = now
    cachedClientLifeChildCount = childCount
    cachedClientLifeFolder = clientLife
    return results
end

local function resolveClosestSnapId(pos, entries, idField, usedIds)
    if not pos or type(entries) ~= "table" then
        return nil
    end
    local hideSpots = getHideSpots()
    local bestId = nil
    local bestDist = 999999

    for _, entry in ipairs(entries) do
        if type(entry) == "table" and entry[idField] ~= nil and not usedIds[entry[idField]] then
            local spotPos = spotToWorld(hideSpots, entry.spot)
            if spotPos then
                local d = (spotPos - pos).Magnitude
                if d < bestDist then
                    bestDist = d
                    bestId = entry[idField]
                end
            elseif bestId == nil then
                bestId = entry[idField]
            end
        end
    end

    if bestId ~= nil then
        usedIds[bestId] = true
    end
    return bestId
end

local function buildCollectTargets(kind, entries, idField, scanned, now)
    local root = getRootPart()
    local rootPos = root and root.Position or Vector3.zero
    local targets = {}
    local usedIds = {}

    local clList = scanned and scanned[kind] or {}
    for idx, cl in ipairs(clList) do
        if cl.id ~= nil then
            usedIds[cl.id] = true
        end
        local matchedId = cl.id or resolveClosestSnapId(cl.pos, entries, idField, usedIds)
        local cdKey = kind .. ":" .. tostring(matchedId or cl.name or idx)
        local last = collectCooldowns[cdKey]
        if not last or (now - last) >= 2.0 then
            table.insert(targets, {
                id = matchedId,
                cdKey = cdKey,
                pos = cl.pos,
                prompt = cl.prompt,
                dist = (cl.pos - rootPos).Magnitude,
            })
        end
    end

    if type(entries) == "table" then
        local hideSpots = getHideSpots()
        for _, entry in ipairs(entries) do
            if type(entry) == "table" and entry[idField] ~= nil and not usedIds[entry[idField]] then
                local idVal = entry[idField]
                local cdKey = kind .. ":" .. tostring(idVal)
                local last = collectCooldowns[cdKey]
                if not last or (now - last) >= 2.0 then
                    local pos = spotToWorld(hideSpots, entry.spot)
                    if pos then
                        table.insert(targets, {
                            id = idVal,
                            cdKey = cdKey,
                            pos = pos,
                            prompt = nil,
                            dist = (pos - rootPos).Magnitude,
                        })
                    end
                end
            end
        end
    end

    table.sort(targets, function(a, b)
        return a.dist < b.dist
    end)
    return targets
end

local function getLifeListCount(listKey)
    local snap = State.snap
    local life = type(snap) == "table" and snap.life or nil
    local list = type(life) == "table" and life[listKey] or nil
    return type(list) == "table" and #list or 0
end

local function waitForListDecrease(listKey, countBefore, timeoutSec)
    local deadline = os.clock() + (timeoutSec or 2.0)
    while os.clock() < deadline and State.running and not State.paused do
        if getLifeListCount(listKey) < countBefore then
            return true
        end
        task.wait(0.12)
    end
    return getLifeListCount(listKey) < countBefore
end

local function runCollectTour(kind, listKey, actionName, targets, travelMode, toggleKey)
    if #targets == 0 then
        return false
    end

    local traveled = false
    for _, target in ipairs(targets) do
        if not State.running or State.paused or (toggleKey and not Config.get(toggleKey)) then
            break
        end
        travelMode = Config.get("m_town")
        if target.pos then
            State.setDoing("Traveling to town " .. kind)
            local arrived = Movement.goTo(target.pos, travelMode, 7, 20)
            if arrived then
                traveled = true
                local countBefore = getLifeListCount(listKey)
                setCollectCooldown(target.cdKey, os.clock())
                invalidateClientLifeCache()

                if target.prompt and target.prompt.Parent and target.prompt.Enabled then
                    Movement.firePromptDirect(target.prompt)
                end
                if target.id ~= nil then
                    State.send(actionName, { id = target.id }, 0.35)
                end

                State.setDoing("Collected town " .. kind .. " #" .. tostring(target.id or "model"))
                if countBefore > 0 then
                    waitForListDecrease(listKey, countBefore, 2.0)
                else
                    task.wait(0.35)
                end
            end
        end
    end

    return traveled
end

-- ================= QUEST RUNNER =================
local function hasLostCat(life)
    if life.cat == true or type(life.cat) == "table" then
        return true
    end
    if type(life.active) == "table" and life.active.type == "cat" and life.active.stage == "find" then
        return true
    end
    return false
end

local function resolveCatPosition(life, scanned)
    if scanned and type(scanned.cat) == "table" and #scanned.cat > 0 then
        return scanned.cat[1].pos, scanned.cat[1].prompt
    end
    local catSpot = nil
    if type(life.active) == "table" and type(life.active.catSpot) == "number" then
        catSpot = life.active.catSpot
    elseif type(life.catSpot) == "number" then
        catSpot = life.catSpot
    elseif type(life.cat) == "table" and type(life.cat.spot) == "number" then
        catSpot = life.cat.spot
    end
    local catSpots = (type(LifeSpots) == "table" and LifeSpots.CAT_SPOTS)
        or (type(LifeData) == "table" and LifeData.CAT_SPOTS)
    return spotToWorld(catSpots, catSpot), nil
end

local function findWarungIdForItem(active)
    if type(active) == "table" and active.warung ~= nil then
        return active.warung
    end
    local itemId = type(active) == "table" and active.item or nil
    if itemId == nil or type(LifeData) ~= "table" or type(LifeData.WARUNGS) ~= "table" then
        return nil
    end
    for warungId, warung in pairs(LifeData.WARUNGS) do
        if type(warung) == "table" and type(warung.items) == "table" then
            for _, entry in ipairs(warung.items) do
                if type(entry) == "table" and entry.id == itemId then
                    return warung.id or warungId
                end
            end
        end
    end
    return nil
end

local function getQuestItemPrice(itemId)
    if type(LifeData) ~= "table" or type(LifeData.WARUNGS) ~= "table" then
        return 0
    end
    for _, warung in pairs(LifeData.WARUNGS) do
        if type(warung) == "table" and type(warung.items) == "table" then
            for _, entry in ipairs(warung.items) do
                if type(entry) == "table" and entry.id == itemId then
                    return tonumber(entry.price) or 0
                end
            end
        end
    end
    return 0
end

local function getNpcPosition(active, scanned)
    if type(active) == "table" and active.name and scanned and type(scanned.npcs) == "table" then
        local npc = scanned.npcs[active.name]
        if npc and npc.pos then
            return npc.pos
        end
    end
    local spotIdx = type(active) == "table" and active.spot or nil
    if type(LifeData) ~= "table" or type(LifeData.GIVER_SPOTS) ~= "table" or type(spotIdx) ~= "number" then
        return nil
    end
    local spot = LifeData.GIVER_SPOTS[spotIdx + 1]
    if type(spot) ~= "table" or not spot.x or not spot.z then
        return nil
    end
    local scale = getScale()
    return Vector3.new(spot.x * scale, 3, spot.z * scale)
end

local function findDeliverPrompt(houseNum)
    local map = Workspace:FindFirstChild("Map")
    local town = map and map:FindFirstChild("Town")
    local spots = town and town:FindFirstChild("Spots")
    if not spots then
        return nil
    end
    for _, child in ipairs(spots:GetChildren()) do
        local prompt = child:FindFirstChild("Prompt")
        if prompt and prompt:IsA("ProximityPrompt") and prompt:GetAttribute("House") == houseNum then
            return prompt
        end
    end
    return nil
end

local function waitForQuestStageChange(prevId, prevStage, timeoutSec)
    local deadline = os.clock() + (timeoutSec or 2.0)
    while os.clock() < deadline and State.running and not State.paused do
        local snap = State.snap
        local active = type(snap) == "table" and type(snap.life) == "table" and snap.life.active or nil
        if type(active) ~= "table" then
            return true, true
        end
        if active.id ~= prevId or active.stage ~= prevStage then
            return true, false
        end
        task.wait(0.12)
    end
    local snap = State.snap
    local active = type(snap) == "table" and type(snap.life) == "table" and snap.life.active or nil
    return (type(active) ~= "table" or active.id ~= prevId or active.stage ~= prevStage), (type(active) ~= "table")
end

local function stepQuestAccept(life)
    if Config.get("q_accept") and not life.active and type(life.offers) == "table" then
        for _, offer in ipairs(life.offers) do
            if type(offer) == "table" and offer.id ~= nil then
                if State.send("accept", { id = offer.id }, 2.0) then
                    State.setDoing("Accepted quest: " .. tostring(offer.name or offer.id))
                    return true
                end
            end
        end
    end
    return false
end

local function stepQuests(snap, life, scanned, travelMode)
    if not Config.get("q_complete") or type(life.active) ~= "table" then
        return
    end

    local active = life.active
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local markerPos = scanned and scanned.questMarkerPos or nil

    if active.type == "fetch" and active.stage == "buy" and active.item then
        local cost = tonumber(active.cost) or getQuestItemPrice(active.item)
        if State.canAfford(cost, reserve) then
            local warungId = findWarungIdForItem(active)
            local warungSpot = warungId and Movement.findSpot("warung", warungId) or nil
            local targetPos = markerPos or Movement.getInstancePosition(warungSpot)
            if targetPos then
                State.setDoing("Traveling to buy quest item: " .. tostring(active.item))
                if Movement.goTo(targetPos, travelMode, 8, 20) then
                    if State.send("questBuy", { item = active.item }, 1.5) then
                        State.setDoing("Bought quest item: " .. tostring(active.item))
                        waitForQuestStageChange(active.id, active.stage, 2.0)
                    end
                end
            end
        end
        return
    end

    if active.type == "cat" and active.stage == "find" then
        local catPos, catPrompt = resolveCatPosition(life, scanned)
        local targetPos = markerPos or catPos
        if targetPos then
            State.setDoing("Traveling to catch quest cat")
            if Movement.goTo(targetPos, travelMode, 7, 20) then
                if catPrompt and catPrompt.Parent and catPrompt.Enabled then
                    Movement.firePromptDirect(catPrompt)
                end
                State.send("catchCat", {}, 1.5)
                State.setDoing("Caught quest cat")
                waitForQuestStageChange(active.id, active.stage, 2.0)
            end
        end
        return
    end

    local doorNum = tonumber(active.door)
    if active.type == "deliver" and active.stage ~= "return" and doorNum ~= nil then
        local prompt = findDeliverPrompt(doorNum + 7)
        local targetPos = markerPos or (prompt and Movement.getPromptPosition(prompt))
        if targetPos then
            State.setDoing("Traveling to deliver quest parcel")
            if Movement.goTo(targetPos, travelMode, 8, 20) then
                local freshPrompt = prompt or findDeliverPrompt(doorNum + 7)
                if freshPrompt and freshPrompt.Enabled then
                    Movement.firePromptDirect(freshPrompt)
                    State.setDoing("Delivered quest parcel")
                    waitForQuestStageChange(active.id, active.stage, 2.0)
                end
            end
        end
        return
    end

    if (active.stage == "return" or active.ready == true) and active.id ~= nil then
        local targetPos = markerPos or getNpcPosition(active, scanned)
        if targetPos then
            State.setDoing("Returning quest to " .. tostring(active.name or "NPC"))
            if Movement.goTo(targetPos, travelMode, 8, 20) then
                if State.send("handIn", { id = active.id }, 1.5) then
                    State.setDoing("Handed in quest: " .. tostring(active.name or active.id))
                    local _, completed = waitForQuestStageChange(active.id, active.stage, 2.0)
                    if completed then
                        State.recordQuest()
                    end
                end
            end
        end
    end
end

-- ================= PUBLIC API =================
function TownService.getSummaryText()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return "Hidden Gifts: 0\nRare Cards: 0\nLost Cat: None\nQuest: Idle"
    end

    local life = snap.life
    local giftCount = type(life.gifts) == "table" and #life.gifts or 0
    local cardCount = type(life.cardsOut) == "table" and #life.cardsOut or 0
    local catState = hasLostCat(life) and "Spawned" or "None"
    local questLine = "Quest: None"
    if type(life.active) == "table" then
        questLine = string.format(
            "Quest: %s (%s)",
            tostring(life.active.name or life.active.id or "Active"),
            tostring(life.active.stage or life.active.type or "in-progress")
        )
    elseif type(life.offers) == "table" and #life.offers > 0 then
        questLine = string.format("Quest Offers: %d", #life.offers)
    end

    return string.format(
        "Hidden Gifts: %d\nRare Cards: %d\nLost Cat: %s\n%s",
        giftCount,
        cardCount,
        catState,
        questLine
    )
end

function TownService.stepFast()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end

    stepQuestAccept(snap.life)
end

local function stepCollectibles(snap, life, scanned, travelMode, now)
    if Config.get("t_gifts") then
        local targets = buildCollectTargets("gift", life.gifts, "id", scanned, now)
        if #targets > 0 then
            runCollectTour("gift", "gifts", "gift", targets, travelMode, "t_gifts")
            return true
        end
    end

    if Config.get("t_cards") then
        local targets = buildCollectTargets("card", life.cardsOut, "card", scanned, now)
        if #targets > 0 then
            runCollectTour("card", "cardsOut", "card", targets, travelMode, "t_cards")
            return true
        end
    end

    if Config.get("t_cat") then
        local catPos, catPrompt = resolveCatPosition(life, scanned)
        if (hasLostCat(life) or catPrompt ~= nil) and catPos then
            local cdKey = "cat:town"
            local last = collectCooldowns[cdKey]
            if not last or (now - last) >= 2.5 then
                setCollectCooldown(cdKey, now)
                invalidateClientLifeCache()
                State.setDoing("Traveling to lost town cat")
                if Movement.goTo(catPos, travelMode, 7, 20) then
                    if catPrompt and catPrompt.Parent and catPrompt.Enabled then
                        Movement.firePromptDirect(catPrompt)
                    end
                    State.send("catchCat", {}, 1.5)
                    State.setDoing("Caught lost town cat")
                    task.wait(0.6)
                end
                return true
            end
        end
    end

    return false
end

function TownService.hasPendingQuests()
    if State.paused then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return false
    end
    local life = snap.life

    if Config.get("q_accept") and not life.active and type(life.offers) == "table" and #life.offers > 0 then
        return true
    end

    if Config.get("q_complete") and type(life.active) == "table" then
        local scanned = scanClientLife()
        local active = life.active
        local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
        if active.type == "fetch" and active.stage == "buy" and active.item then
            local cost = tonumber(active.cost) or getQuestItemPrice(active.item)
            if State.canAfford(cost, reserve) then
                return true
            end
        elseif active.type == "cat" and active.stage == "find" then
            local catPos = resolveCatPosition(life, scanned)
            if (scanned and scanned.questMarkerPos) or catPos then
                return true
            end
        elseif active.type == "deliver" and active.stage ~= "return" and active.door ~= nil then
            if (scanned and scanned.questMarkerPos) or findDeliverPrompt(active.door + 7) then
                return true
            end
        elseif (active.stage == "return" or active.ready == true) and active.id ~= nil then
            if (scanned and scanned.questMarkerPos) or getNpcPosition(active, scanned) then
                return true
            end
        end
    end

    return false
end

function TownService.hasPendingCollectibles()
    if State.paused then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return false
    end
    local life = snap.life
    local now = os.clock()
    local scanned = scanClientLife()

    if Config.get("t_gifts") and #buildCollectTargets("gift", life.gifts, "id", scanned, now) > 0 then
        return true
    end
    if Config.get("t_cards") and #buildCollectTargets("card", life.cardsOut, "card", scanned, now) > 0 then
        return true
    end
    if Config.get("t_cat") then
        local catPos, catPrompt = resolveCatPosition(life, scanned)
        if (hasLostCat(life) or catPrompt ~= nil) and catPos then
            local last = collectCooldowns["cat:town"]
            if not last or (now - last) >= 2.5 then
                return true
            end
        end
    end

    return false
end

function TownService.stepQuestsOnly()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end

    local life = snap.life
    if not life.active then
        if stepQuestAccept(life) then
            local deadline = os.clock() + 1.5
            while os.clock() < deadline and State.running and not State.paused do
                local freshSnap = State.snap
                if type(freshSnap) == "table" and type(freshSnap.life) == "table" and type(freshSnap.life.active) == "table" then
                    break
                end
                task.wait(0.05)
            end
        end
    end

    snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end
    life = snap.life
    local scanned = scanClientLife()
    local travelMode = Config.get("m_town")
    stepQuests(snap, life, scanned, travelMode)
end

function TownService.stepCollectiblesOnly()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end

    stepCollectibles(snap, snap.life, scanClientLife(), Config.get("m_town"), os.clock())
end

function TownService.stepWorld()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end

    local life = snap.life
    local now = os.clock()
    local scanned = scanClientLife()
    local travelMode = Config.get("m_town")

    if stepCollectibles(snap, life, scanned, travelMode, now) then
        return
    end

    stepQuests(snap, life, scanned, travelMode)
end

function TownService.hasPendingWork()
    return TownService.hasPendingQuests() or TownService.hasPendingCollectibles()
end

function TownService.step()
    TownService.stepFast()
    TownService.stepWorld()
end

function TownService.destroy()
    collectCooldowns = {}
    collectCooldownCount = 0
    invalidateClientLifeCache()
end

return TownService
