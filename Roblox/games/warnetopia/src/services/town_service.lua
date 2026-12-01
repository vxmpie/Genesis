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

local function hasLostCat(life)
    if life.cat == true or type(life.cat) == "table" then
        return true
    end
    if type(life.active) == "table" and life.active.type == "cat" and life.active.stage == "find" then
        return true
    end
    return false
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

local function stepQuests(snap, life)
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
            if State.send("questBuy", { item = active.item }, 2.0) then
                State.setDoing("Bought quest item: " .. tostring(active.item))
                return
            end
        end
    end

    if active.type == "cat" and active.stage == "find" then
        if State.send("catchCat", {}, 2.0) then
            State.setDoing("Caught quest cat")
            return
        end
    end

    if active.type == "deliver" and active.stage ~= "return" and active.door ~= nil and fireproximityprompt then
        local prompt = findDeliverPrompt(active.door + 7)
        if prompt and prompt.Enabled then
            local cdKey = "deliver:" .. tostring(active.id or active.door)
            local now = os.clock()
            if not collectCooldowns[cdKey] or (now - collectCooldowns[cdKey]) >= 2.0 then
                local pos = Blink.getPromptPosition(prompt)
                local root = getRootPart()
                if pos and root then
                    local dist = (pos - root.Position).Magnitude
                    collectCooldowns[cdKey] = now
                    if dist <= (tonumber(prompt.MaxActivationDistance) or 10) then
                        pcall(fireproximityprompt, prompt)
                        State.setDoing("Delivered quest parcel")
                    else
                        Blink.at(CFrame.new(pos + Vector3.new(0, 2, 0)), function()
                            fireproximityprompt(prompt)
                        end)
                        State.setDoing("Delivered quest parcel")
                    end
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
            end)
        else
            sent = State.send("handIn", { id = active.id }, 2.0)
        end
        if sent then
            State.setDoing("Handed in quest: " .. tostring(active.name or active.id))
        end
    end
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

    if Config.get("t_gifts") and type(life.gifts) == "table" then
        for _, entry in ipairs(life.gifts) do
            local giftId = type(entry) == "table" and entry.id or nil
            if giftId ~= nil then
                local cdKey = "gift:" .. tostring(giftId)
                local last = collectCooldowns[cdKey]
                if not last or (now - last) >= 1.5 then
                    if State.send("gift", { id = giftId }, 0.5) then
                        collectCooldowns[cdKey] = now
                        State.setDoing("Collected town gift #" .. tostring(giftId))
                        return
                    end
                end
            end
        end
    end

    if Config.get("t_cards") and type(life.cardsOut) == "table" then
        for _, entry in ipairs(life.cardsOut) do
            local cardId = type(entry) == "table" and entry.card or nil
            if cardId ~= nil then
                local cdKey = "card:" .. tostring(cardId)
                local last = collectCooldowns[cdKey]
                if not last or (now - last) >= 1.5 then
                    if State.send("card", { id = cardId }, 0.5) then
                        collectCooldowns[cdKey] = now
                        State.setDoing("Collected rare card " .. tostring(cardId))
                        return
                    end
                end
            end
        end
    end

    if Config.get("t_cat") and hasLostCat(life) then
        if State.send("catchCat", {}, 2.0) then
            State.setDoing("Caught lost town cat")
        end
    end

    stepQuests(snap, life)
end

function TownService.destroy()
    collectCooldowns = {}
end

return TownService
