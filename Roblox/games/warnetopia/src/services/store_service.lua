-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")
local Config = require("config")
local State = require("state")

local StoreService = {}
local LocalPlayer = Players.LocalPlayer
local itemCooldowns = {}
local notifier = nil

local Shared = ReplicatedStorage:FindFirstChild("Shared")
local DataFolder = Shared and Shared:FindFirstChild("Data")

local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, mod = pcall(require, inst)
    return ok and mod or nil
end

local StoresData = safeRequire(DataFolder and DataFolder:FindFirstChild("Stores"))
local Catalog = safeRequire(DataFolder and DataFolder:FindFirstChild("Catalog"))
local CatalogMahakarya = safeRequire(DataFolder and DataFolder:FindFirstChild("CatalogMahakarya"))
local LifeData = safeRequire(DataFolder and DataFolder:FindFirstChild("Life"))
local GameConfig = safeRequire(Shared and Shared:FindFirstChild("GameConfig"))

local STORE_CONFIG_KEYS = {
    computer = "s_computer",
    furniture = "s_furniture",
    decor = "s_decor",
    kitchen = "s_kitchen",
    minimart = "s_minimart",
    home = "s_home",
}

local STORE_ORDER = { "computer", "furniture", "decor", "kitchen", "minimart", "home" }

local mahakaryaIngredients = {}
if type(CatalogMahakarya) == "table" then
    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" and type(entry.recipe) == "table" then
            for _, ingredientId in ipairs(entry.recipe) do
                if type(ingredientId) == "string" then
                    mahakaryaIngredients[ingredientId] = true
                end
            end
        end
    end
end

local function clockNow()
    if not LocalPlayer then
        return 0
    end
    local base = LocalPlayer:GetAttribute("ClockBase") or 470
    local t0 = LocalPlayer:GetAttribute("ClockT0") or 0
    local rate = LocalPlayer:GetAttribute("ClockRate") or 0
    local current = base + (Workspace:GetServerTimeNow() - t0) * rate
    return math.min(1440, current)
end

local function getStoreDiscount(snap, storeId)
    local storeDef = type(StoresData) == "table" and StoresData[storeId] or nil
    local discount = (type(storeDef) == "table" and tonumber(storeDef.discount)) or 0.1
    local kind = "base"

    local life = type(snap.life) == "table" and snap.life or nil
    if life then
        local couponDiscount = (type(LifeData) == "table" and tonumber(LifeData.COUPON_DISCOUNT)) or 0.25
        if type(life.coupons) == "table" and (tonumber(life.coupons[storeId]) or 0) > 0 and couponDiscount > discount then
            discount = couponDiscount
            kind = "coupon"
        end

        if type(life.flash) == "table" and life.flash.store == storeId then
            local nowClock = clockNow()
            local flashFrom = tonumber(life.flash.from) or 0
            local flashTo = tonumber(life.flash.to) or 0
            local flashDisc = (type(LifeData) == "table" and type(LifeData.FLASH) == "table" and tonumber(LifeData.FLASH.discount)) or discount
            if nowClock >= flashFrom and nowClock < flashTo and flashDisc > discount then
                discount = flashDisc
                kind = "flash"
            end
        end
    end

    return discount, kind
end

local function isStoreAccessible(snap, storeId)
    local cfgKey = STORE_CONFIG_KEYS[storeId]
    if not cfgKey or not Config.get(cfgKey) then
        return false
    end
    if storeId == "home" then
        if type(GameConfig) == "table" and type(GameConfig.homeShopOpen) == "function" then
            local ok, open = pcall(GameConfig.homeShopOpen, snap.zones)
            if ok and not open then
                return false
            end
        end
    end
    return true
end

local function getWhitelistIdSet()
    local raw = Config.get("s_whitelist")
    local set = {}
    if type(raw) ~= "table" then
        return set
    end
    for k, v in pairs(raw) do
        local candidate = nil
        if type(k) == "string" and v == true then
            candidate = k
        elseif type(k) == "number" and type(v) == "string" then
            candidate = v
        end
        if candidate then
            local extracted = string.match(candidate, "%[([^%]]+)%]$")
            set[extracted or candidate] = true
        end
    end
    return set
end

local function matchesFilter(itemId, itemDef, mode, whitelistSet)
    if mode == "All Discounted" then
        return true
    elseif mode == "Mahakarya Ingredients" then
        return mahakaryaIngredients[itemId] == true
    elseif mode == "Whitelist Only" then
        return whitelistSet[itemId] == true
    end

    if itemDef.town == true then
        return true
    end
    if itemDef.rarity ~= nil and itemDef.rarity ~= "biasa" then
        return true
    end
    return false
end

local function resolveItemDef(itemId)
    if type(Catalog) == "table" and type(Catalog.BY_ID) == "table" then
        return Catalog.BY_ID[itemId]
    end
    return nil
end

local function isNotableItem(itemId, itemDef)
    if type(itemDef) ~= "table" then
        return false
    end
    return (itemDef.town == true)
        or (itemDef.rarity ~= nil and itemDef.rarity ~= "biasa")
        or (mahakaryaIngredients[itemId] == true)
end

function StoreService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

function StoreService.getWhitelistChoices()
    local choices = {}
    if type(Catalog) ~= "table" or type(Catalog.ITEMS) ~= "table" then
        return choices
    end
    for _, item in ipairs(Catalog.ITEMS) do
        if type(item) == "table" and item.id and not item.retired and item.place ~= "fixed" then
            local label = string.format("%s [%s]", tostring(item.name or item.id), tostring(item.id))
            table.insert(choices, label)
        end
    end
    table.sort(choices)
    return choices
end

function StoreService.getSummaryText()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" then
        return "Restock Timer: --:--\nWaiting for shop snapshot..."
    end

    local nextSec = math.max(0, math.ceil(tonumber(snap.shops.next) or 0))
    local timerStr = string.format("%02d:%02d", nextSec // 60, nextSec % 60)

    local lines = {
        "Restock Timer: " .. timerStr,
    }

    local shelves = snap.shops.shelves
    if type(shelves) ~= "table" then
        table.insert(lines, "Shelves: Empty")
        return table.concat(lines, "\n")
    end

    local rareEntries = {}
    for _, storeId in ipairs(STORE_ORDER) do
        local shelf = shelves[storeId]
        if type(shelf) == "table" then
            local discount, kind = getStoreDiscount(snap, storeId)
            local tag = kind ~= "base" and (" (" .. kind .. " " .. tostring(math.round(discount * 100)) .. "%)") or ""
            for itemId, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    local itemDef = resolveItemDef(itemId)
                    local isNotable = false
                    if type(itemDef) == "table" then
                        isNotable = (itemDef.town == true)
                            or (itemDef.rarity ~= nil and itemDef.rarity ~= "biasa")
                            or (mahakaryaIngredients[itemId] == true)
                    end
                    if isNotable then
                        local itemName = (itemDef and itemDef.name) or itemId
                        table.insert(rareEntries, string.format("[%s%s] %s x%d", storeId, tag, itemName, qty))
                    end
                end
            end
        end
    end

    table.sort(rareEntries)
    if #rareEntries == 0 then
        table.insert(lines, "Rare / Ingredient Stock: None")
    else
        table.insert(lines, "Notable Stock (" .. tostring(#rareEntries) .. "):")
        local limit = math.min(#rareEntries, 8)
        for i = 1, limit do
            table.insert(lines, "- " .. rareEntries[i])
        end
        if #rareEntries > limit then
            table.insert(lines, string.format("... +%d more", #rareEntries - limit))
        end
    end

    return table.concat(lines, "\n")
end

function StoreService.step()
    if State.paused or not Config.get("s_enabled") then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" then
        return
    end

    local shelves = snap.shops.shelves
    if type(shelves) ~= "table" then
        return
    end

    local mode = Config.get("s_mode") or "Rare / Town-Exclusive Only"
    local whitelistSet = (mode == "Whitelist Only") and getWhitelistIdSet() or {}
    local level = State.getLevel()
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local now = os.clock()

    for _, storeId in ipairs(STORE_ORDER) do
        local shelf = shelves[storeId]
        if type(shelf) == "table" and isStoreAccessible(snap, storeId) then
            local discount = getStoreDiscount(snap, storeId)
            for itemId, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    local itemDef = resolveItemDef(itemId)
                    if type(itemDef) == "table" and not itemDef.retired then
                        local plusBlocked = (itemDef.plus == true and not snap.plus)
                        local reqLevel = tonumber(itemDef.level) or 1
                        if not plusBlocked and level >= reqLevel and matchesFilter(itemId, itemDef, mode, whitelistSet) then
                            local basePrice = tonumber(itemDef.price) or 0
                            local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                            local cdKey = storeId .. ":" .. tostring(itemId)
                            local lastBuy = itemCooldowns[cdKey]
                            if (not lastBuy or (now - lastBuy) >= 1.0) and State.canAfford(finalPrice, reserve) then
                                local door = Blink.findStoreDoor(storeId)
                                local sent = false
                                local root = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
                                local needBlink = door ~= nil and (not root or (root.Position - door.Position).Magnitude > 14)

                                if needBlink and door then
                                    local targetCf = CFrame.new(door.Position + Vector3.new(0, 2, 0))
                                    Blink.at(targetCf, function()
                                        sent = State.send("storeBuy", { store = storeId, item = itemId }, 0.35)
                                    end)
                                else
                                    sent = State.send("storeBuy", { store = storeId, item = itemId }, 0.35)
                                end

                                if sent then
                                    itemCooldowns[cdKey] = now
                                    local itemName = tostring(itemDef.name or itemId)
                                    State.setDoing(string.format("Bought %s (%s)", itemName, storeId))
                                    if notifier and isNotableItem(itemId, itemDef) then
                                        pcall(
                                            notifier,
                                            "Store Snipe",
                                            string.format("%s (%s) - %s", itemName, storeId, State.formatMoney(finalPrice)),
                                            4,
                                            "shopping-bag"
                                        )
                                    end
                                    return
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function StoreService.destroy()
    itemCooldowns = {}
    notifier = nil
end

return StoreService
