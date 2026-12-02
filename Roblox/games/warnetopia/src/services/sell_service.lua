-- ================= SERVICES =================
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ================= MODULES =================
local Config = require("config")
local State = require("state")

-- ================= SELL SERVICE =================
local SellService = {}
local notifier = nil
local isSelling = false
local lastAutoSellAt = 0

local Shared = ReplicatedStorage:FindFirstChild("Shared")
local DataFolder = Shared and Shared:FindFirstChild("Data")

local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, mod = pcall(require, inst)
    return ok and mod or nil
end

local Catalog = safeRequire(DataFolder and DataFolder:FindFirstChild("Catalog"))
local CatalogMahakarya = safeRequire(DataFolder and DataFolder:FindFirstChild("CatalogMahakarya"))

local PROTECTED_RARITIES = {
    langka = true,
    sangat_langka = true,
    eksklusif = true,
    mahakarya = true,
}

local CATEGORY_ALIASES = {
    furniture = "furniture",
    mebel = "furniture",
    decor = "decor",
    decoration = "decor",
    dekor = "decor",
    kitchen = "kitchen",
    kafe = "kitchen",
    cafe = "kitchen",
    home = "home",
    rumah = "home",
}

local mahakaryaProtected = {}
if type(CatalogMahakarya) == "table" then
    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" then
            if type(entry.id) == "string" then
                mahakaryaProtected[entry.id] = true
            end
            if type(entry.recipe) == "table" then
                for _, ingredientId in ipairs(entry.recipe) do
                    if type(ingredientId) == "string" then
                        mahakaryaProtected[ingredientId] = true
                    end
                end
            end
        end
    end
end

-- ================= HELPERS =================
local function resolveItemDef(itemId)
    if type(Catalog) == "table" and type(Catalog.BY_ID) == "table" then
        return Catalog.BY_ID[itemId]
    end
    return nil
end

local function getItemTierLabel(itemDef)
    if type(itemDef) ~= "table" then
        return nil
    end
    local tierNum = tonumber(itemDef.tier)
    if not tierNum and itemDef.like then
        local baseDef = resolveItemDef(itemDef.like)
        if type(baseDef) == "table" then
            tierNum = tonumber(baseDef.tier)
        end
    end
    if not tierNum then
        return nil
    end
    tierNum = math.clamp(math.round(tierNum), 1, 4)
    return "T" .. tostring(tierNum)
end

local function getItemCategory(itemDef)
    if type(itemDef) ~= "table" then
        return nil
    end
    for _, field in ipairs({ itemDef.cat, itemDef.category, itemDef.store }) do
        if type(field) == "string" then
            local mapped = CATEGORY_ALIASES[string.lower(field)]
            if mapped then
                return mapped
            end
        end
    end
    return nil
end

local function getUnitSellValue(itemId, itemDef)
    if type(Catalog) == "table" and type(Catalog.sellValue) == "function" then
        local okDef, valDef = pcall(Catalog.sellValue, itemDef)
        if okDef and type(valDef) == "number" and valDef > 0 then
            return valDef
        end
        local okId, valId = pcall(Catalog.sellValue, itemId)
        if okId and type(valId) == "number" and valId > 0 then
            return valId
        end
    end
    local price = type(itemDef) == "table" and tonumber(itemDef.price) or 0
    if price > 0 then
        return math.floor(price * 0.5)
    end
    return 0
end

local function isProtectedItem(itemId, itemDef)
    if type(itemDef) ~= "table" or itemDef.unsellable == true then
        return true
    end

    if Config.get("sell_protect_rare") ~= false then
        if itemDef.town == true or itemDef.rarity == "mahakarya" then
            return true
        end
        if type(itemDef.rarity) == "string" then
            local rarityLower = string.lower(itemDef.rarity)
            if PROTECTED_RARITIES[rarityLower] or rarityLower ~= "biasa" then
                return true
            end
        end
    end

    if Config.get("sell_protect_mk") ~= false then
        if mahakaryaProtected[itemId] == true then
            return true
        end
    end

    return false
end

local function matchesSellRules(itemDef)
    local tierLabel = getItemTierLabel(itemDef)
    if tierLabel ~= nil then
        local sellTiers = Config.get("sell_tiers")
        return type(sellTiers) == "table" and sellTiers[tierLabel] == true
    end

    local cat = getItemCategory(itemDef)
    if cat ~= nil then
        local sellCats = Config.get("sell_cats")
        return type(sellCats) == "table" and sellCats[cat] == true
    end

    return false
end

local function collectSellCandidates(snap)
    local candidates = {}
    local totalUnits = 0
    local totalCash = 0

    if type(snap) ~= "table" or type(snap.inventory) ~= "table" then
        return candidates, 0, 0
    end

    local keepQty = math.max(0, math.floor(tonumber(Config.get("sell_keep_qty")) or 0))

    for itemId, rawQty in pairs(snap.inventory) do
        local qty = math.floor(tonumber(rawQty) or 0)
        local sellQty = qty - keepQty
        if sellQty > 0 then
            local itemDef = resolveItemDef(itemId)
            if itemDef and not isProtectedItem(itemId, itemDef) and matchesSellRules(itemDef) then
                local unitVal = getUnitSellValue(itemId, itemDef)
                if unitVal > 0 then
                    local stackCash = unitVal * sellQty
                    table.insert(candidates, {
                        id = itemId,
                        name = tostring(itemDef.name or itemId),
                        qty = sellQty,
                        unitVal = unitVal,
                        cash = stackCash,
                    })
                    totalUnits = totalUnits + sellQty
                    totalCash = totalCash + stackCash
                end
            end
        end
    end

    table.sort(candidates, function(a, b)
        return a.cash > b.cash
    end)

    return candidates, totalUnits, totalCash
end

-- ================= PUBLIC API =================
function SellService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

function SellService.getPreviewText()
    local candidates, totalUnits, totalCash = collectSellCandidates(State.snap)
    if totalUnits <= 0 then
        return "Matched: 0 items | Est. Cash: $0"
    end
    return string.format(
        "Matched: %d items (%d types) | Est. Cash: %s",
        totalUnits,
        #candidates,
        State.formatMoney(totalCash)
    )
end

function SellService.sellNow()
    if isSelling then
        return 0, 0
    end

    local candidates = collectSellCandidates(State.snap)
    if #candidates == 0 then
        return 0, 0
    end

    isSelling = true
    local soldUnits = 0
    local soldCash = 0

    pcall(function()
        for idx, entry in ipairs(candidates) do
            if not State.running then
                break
            end
            if idx > 1 then
                task.wait(0.18)
            end
            if State.send("sellBag", { id = entry.id, qty = entry.qty }, 0.12) then
                soldUnits = soldUnits + entry.qty
                soldCash = soldCash + entry.cash
                State.setDoing(string.format("Sold %s x%d", entry.name, entry.qty))
            end
        end
    end)

    isSelling = false

    if soldUnits > 0 and notifier then
        pcall(
            notifier,
            "Bulk Sell",
            string.format("Sold %d item(s) for ~%s", soldUnits, State.formatMoney(soldCash)),
            4,
            "trash-2"
        )
    end

    return soldUnits, soldCash
end

function SellService.step()
    if State.paused or isSelling or not Config.get("sell_auto") then
        return
    end

    local now = os.clock()
    if (now - lastAutoSellAt) < 2.5 then
        return
    end

    local candidates = collectSellCandidates(State.snap)
    if #candidates == 0 then
        return
    end

    local entry = candidates[1]
    if State.send("sellBag", { id = entry.id, qty = entry.qty }, 0.6) then
        lastAutoSellAt = now
        State.setDoing(string.format("Auto-sold %s x%d", entry.name, entry.qty))
    end
end

function SellService.destroy()
    isSelling = false
    lastAutoSellAt = 0
    notifier = nil
end

return SellService
