-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")
local Config = require("config")
local State = require("state")

local TownService = {}
local LocalPlayer = Players.LocalPlayer
local collectCooldowns = {}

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

local function getInstancePosition(inst)
    return Blink.getInstancePosition(inst)
end

local function classifyClientLifePrompt(prompt, ancestor)
    local parts = {
        string.lower(tostring(prompt.Name or "")),
        string.lower(tostring(prompt.ActionText or "")),
        string.lower(tostring(prompt.ObjectText or "")),
        string.lower(tostring(ancestor and ancestor.Name or "")),
    }
    local combined = table.concat(parts, " ")
    local attrType = string.lower(tostring(
        prompt:GetAttribute("Kind")
        or prompt:GetAttribute("Type")
        or (ancestor and (ancestor:GetAttribute("Kind") or ancestor:GetAttribute("Type")))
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

local function scanClientLifePrompts()
    local results = { gift = {}, card = {}, cat = {} }
    local clientLife = Workspace:FindFirstChild("ClientLife")
    if not clientLife then
        return results
    end

    for _, inst in ipairs(clientLife:GetDescendants()) do
        if inst:IsA("ProximityPrompt") and inst.Enabled then
            local ancestor = inst.Parent
            while ancestor and ancestor.Parent ~= clientLife and ancestor ~= clientLife do
                ancestor = ancestor.Parent
            end
            if ancestor == clientLife then
                ancestor = inst.Parent
            end

            local kind = classifyClientLifePrompt(inst, ancestor)
            if kind then
                local attrId = inst:GetAttribute("Id")
                    or inst:GetAttribute("GiftId")
                    or inst:GetAttribute("CardId")
                    or (ancestor and (ancestor:GetAttribute("Id") or ancestor:GetAttribute("GiftId") or ancestor:GetAttribute("CardId")))
                local pos = Blink.getPromptPosition(inst) or getInstancePosition(ancestor)
                table.insert(results[kind], {
                    prompt = inst,
                    ancestor = ancestor,
                    id = attrId,
                    pos = pos,
                    name = ancestor and ancestor.Name or inst.Name,
                })
            end
        end
    end

    return results
end

local function findClientLifeEntry(kind, idValue, scanned)
    if scanned and scanned[kind] then
        local targetStr = idValue ~= nil and tostring(idValue) or nil
        for _, entry in ipairs(scanned[kind]) do
            if kind == "cat" then
                return entry
            elseif targetStr then
                local nameLower = string.lower(tostring(entry.name or ""))
                if (entry.id ~= nil and tostring(entry.id) == targetStr) or string.find(nameLower, string.lower(targetStr), 1, true) then
                    return entry
                end
            end
        end
    end
    return nil
end

local function findClientLifePosition(kind, idValue)
    local clientLife = Workspace:FindFirstChild("ClientLife")
    if not clientLife then
        return nil
    end
    local targetStr = idValue ~= nil and tostring(idValue) or nil
    for _, child in ipairs(clientLife:GetChildren()) do
        local nameLower = string.lower(child.Name)
        local attrId = child:GetAttribute("Id") or child:GetAttribute("GiftId") or child:GetAttribute("CardId")
        if kind == "cat" then
            if string.find(nameLower, "cat", 1, true) or child:GetAttribute("Type") == "cat" then
                local pos = getInstancePosition(child)
                if pos then
                    return pos
                end
            end
        elseif targetStr and (tostring(attrId) == targetStr or string.find(nameLower, string.lower(targetStr), 1, true)) then
            local pos = getInstancePosition(child)
            if pos then
                return pos
            end
        end
    end
    return nil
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

local function resolveGiftPosition(entry)
    local clientPos = findClientLifePosition("gift", entry.id)
    if clientPos then
        return clientPos
    end
    local hideSpots = (type(LifeSpots) == "table" and LifeSpots.HIDE_SPOTS)
        or (type(LifeData) == "table" and LifeData.HIDE_SPOTS)
    return spotToWorld(hideSpots, entry.spot)
end

local function resolveCardPosition(entry)
    local clientPos = findClientLifePosition("card", entry.card)
    if clientPos then
        return clientPos
    end
    local hideSpots = (type(LifeSpots) == "table" and LifeSpots.HIDE_SPOTS)
        or (type(LifeData) == "table" and LifeData.HIDE_SPOTS)
    return spotToWorld(hideSpots, entry.spot)
end

local function resolveCatPosition(life)
    local clientPos = findClientLifePosition("cat", nil)
    if clientPos then
        return clientPos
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
    return spotToWorld(catSpots, catSpot)
end

local function firePromptIfPresent(prompt)
    if not prompt or not prompt.Parent or not prompt.Enabled then
        return false
    end
    local origHold, origLos = 0, true
    pcall(function()
        origHold = prompt.HoldDuration
        origLos = prompt.RequiresLineOfSight
        prompt.HoldDuration = 0
        prompt.RequiresLineOfSight = false
    end)

    local fired = false
    if type(fireproximityprompt) == "function" then
        fired = pcall(fireproximityprompt, prompt)
    end
    if not fired then
        fired = pcall(function()
            prompt:InputHoldBegin()
            task.wait(0.05)
            prompt:InputHoldEnd()
        end)
    end

    pcall(function()
        if prompt and prompt.Parent then
            prompt.HoldDuration = origHold
            prompt.RequiresLineOfSight = origLos
        end
    end)
    return fired
end

local function collectDualPath(targetPos, prompt, actionName, payload, cooldownSec)
    local root = getRootPart()
    local withinRange = targetPos and root and (root.Position - targetPos).Magnitude <= 12

    local function runBoth()
        local remoteOk = false
        if actionName and payload ~= nil then
            remoteOk = State.send(actionName, payload, cooldownSec)
        end
        local promptOk = firePromptIfPresent(prompt)
        return remoteOk or promptOk
    end

    if withinRange or not targetPos then
        return runBoth()
    end

    local ok, res = Blink.at(CFrame.new(targetPos + Vector3.new(0, 2, 0)), runBoth, 0.30, 0.20)
    return (ok == true) and (res == true)
end

local function sendWithProximity(targetPos, actionName, payload, cooldownSec)
    local root = getRootPart()
    if targetPos and (not root or (root.Position - targetPos).Magnitude > 12) then
        local sent = false
        Blink.at(CFrame.new(targetPos + Vector3.new(0, 2, 0)), function()
            sent = State.send(actionName, payload, cooldownSec)
        end, 0.30, 0.20)
        return sent
    end
    return State.send(actionName, payload, cooldownSec)
end

local function hasLostCat(life)
    if life.cat == true or type(life.cat) == "table" then
        return true
    end
    if type(life.active) == "table" and life.active.type == "cat" and life.active.stage == "find" then
        return true
    end
    return false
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

local function getNpcPosition(spotIdx)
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

local function stepQuests(snap, life, scanned)
    if Config.get("q_accept") and not life.active and type(life.offers) == "table" then
        for _, offer in ipairs(life.offers) do
            if type(offer) == "table" and offer.id ~= nil then
                if State.send("accept", { id = offer.id }, 2.0) then
                    State.setDoing("Accepted quest: " .. tostring(offer.name or offer.id))
                    return
                end
            end
        end
    end

    if not Config.get("q_complete") or type(life.active) ~= "table" then
        return
    end

    local active = life.active
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)

    if active.type == "fetch" and active.stage == "buy" and active.item then
        local cost = tonumber(active.cost) or getQuestItemPrice(active.item)
        if State.canAfford(cost, reserve) then
            local warungId = findWarungIdForItem(active)
            local warungSpot = warungId and Blink.findSpot("warung", warungId) or nil
            local warungPos = getInstancePosition(warungSpot)
            if sendWithProximity(warungPos, "questBuy", { item = active.item }, 2.0) then
                State.setDoing("Bought quest item: " .. tostring(active.item))
                return
            end
        end
    end

    if active.type == "cat" and active.stage == "find" then
        local catEntry = findClientLifeEntry("cat", nil, scanned)
        local catPos = (catEntry and catEntry.pos) or resolveCatPosition(life)
        if collectDualPath(catPos, catEntry and catEntry.prompt, "catchCat", {}, 2.0) then
            State.setDoing("Caught quest cat")
            return
        end
    end

    if active.type == "deliver" and active.stage ~= "return" and active.door ~= nil then
        local prompt = findDeliverPrompt(active.door + 7)
        if prompt and prompt.Enabled then
            local cdKey = "deliver:" .. tostring(active.id or active.door)
            local now = os.clock()
            if not collectCooldowns[cdKey] or (now - collectCooldowns[cdKey]) >= 2.0 then
                collectCooldowns[cdKey] = now
                if Blink.triggerPrompt(prompt, 0.35) then
                    State.setDoing("Delivered quest parcel")
                    return
                end
            end
        end
    end

    if (active.stage == "return" or active.ready == true) and active.id ~= nil then
        local npcPos = getNpcPosition(active.spot)
        local root = getRootPart()
        local needBlink = npcPos ~= nil and (not root or (root.Position - npcPos).Magnitude > 14)
        local sent = false
        if needBlink and npcPos then
            Blink.at(CFrame.new(npcPos), function()
                sent = State.send("handIn", { id = active.id }, 2.0)
            end, 0.30, 0.20)
        else
            sent = State.send("handIn", { id = active.id }, 2.0)
        end
        if sent then
            State.setDoing("Handed in quest: " .. tostring(active.name or active.id))
        end
    end
end

local function buildDualPathTargets(kind, entries, idField, resolver, scanned, now)
    local root = getRootPart()
    local rootPos = root and root.Position or Vector3.zero
    local targets = {}
    local seenPrompts = {}

    if type(entries) == "table" then
        for _, entry in ipairs(entries) do
            if type(entry) == "table" and entry[idField] ~= nil then
                local idVal = entry[idField]
                local cdKey = kind .. ":" .. tostring(idVal)
                local last = collectCooldowns[cdKey]
                if not last or (now - last) >= 1.5 then
                    local clientEntry = findClientLifeEntry(kind, idVal, scanned)
                    if clientEntry and clientEntry.prompt then
                        seenPrompts[clientEntry.prompt] = true
                    end
                    local pos = (clientEntry and clientEntry.pos) or resolver(entry)
                    local dist = pos and (pos - rootPos).Magnitude or 999999
                    table.insert(targets, {
                        id = idVal,
                        cdKey = cdKey,
                        pos = pos,
                        prompt = clientEntry and clientEntry.prompt or nil,
                        dist = dist,
                    })
                end
            end
        end
    end

    if scanned and type(scanned[kind]) == "table" then
        for idx, clientEntry in ipairs(scanned[kind]) do
            if clientEntry.prompt and not seenPrompts[clientEntry.prompt] then
                local idVal = clientEntry.id
                local cdKey = kind .. ":cl:" .. tostring(idVal or clientEntry.name or idx)
                local last = collectCooldowns[cdKey]
                if not last or (now - last) >= 1.5 then
                    local pos = clientEntry.pos
                    local dist = pos and (pos - rootPos).Magnitude or 999999
                    table.insert(targets, {
                        id = idVal,
                        cdKey = cdKey,
                        pos = pos,
                        prompt = clientEntry.prompt,
                        dist = dist,
                    })
                end
            end
        end
    end

    table.sort(targets, function(a, b)
        return a.dist < b.dist
    end)
    return targets
end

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

function TownService.step()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return
    end

    local life = snap.life
    local now = os.clock()
    local scanned = scanClientLifePrompts()

    if Config.get("t_gifts") then
        local targets = buildDualPathTargets("gift", life.gifts, "id", resolveGiftPosition, scanned, now)
        for _, target in ipairs(targets) do
            local payload = target.id ~= nil and { id = target.id } or nil
            if collectDualPath(target.pos, target.prompt, payload and "gift" or nil, payload, 0.5) then
                collectCooldowns[target.cdKey] = now
                State.setDoing("Collected town gift #" .. tostring(target.id or "prompt"))
                return
            end
        end
    end

    if Config.get("t_cards") then
        local targets = buildDualPathTargets("card", life.cardsOut, "card", resolveCardPosition, scanned, now)
        for _, target in ipairs(targets) do
            local payload = target.id ~= nil and { id = target.id } or nil
            if collectDualPath(target.pos, target.prompt, payload and "card" or nil, payload, 0.5) then
                collectCooldowns[target.cdKey] = now
                State.setDoing("Collected rare card " .. tostring(target.id or "prompt"))
                return
            end
        end
    end

    if Config.get("t_cat") then
        local catEntry = findClientLifeEntry("cat", nil, scanned)
        if hasLostCat(life) or catEntry then
            local catPos = (catEntry and catEntry.pos) or resolveCatPosition(life)
            local cdKey = "cat:town"
            local last = collectCooldowns[cdKey]
            if not last or (now - last) >= 2.0 then
                if collectDualPath(catPos, catEntry and catEntry.prompt, "catchCat", {}, 2.0) then
                    collectCooldowns[cdKey] = now
                    State.setDoing("Caught lost town cat")
                end
            end
        end
    end

    stepQuests(snap, life, scanned)
end

function TownService.destroy()
    collectCooldowns = {}
end

return TownService
