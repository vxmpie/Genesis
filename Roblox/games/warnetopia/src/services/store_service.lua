-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")

-- ================= STORE SERVICE =================
local StoreService = {}
local LocalPlayer = Players.LocalPlayer
local itemCooldowns = {}
local telemetryCooldowns = {}
local notifier = nil
local tourRunning = false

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

local STORE_MODE_KEYS = {
    computer = "s_mode_computer",
    furniture = "s_mode_furniture",
    decor = "s_mode_decor",
    kitchen = "s_mode_kitchen",
    minimart = "s_mode_minimart",
    home = "s_mode_home",
}

StoreService.MODES = { "Off", "Buy All", "Smart Filter" }

local STORE_ORDER = { "computer", "furniture", "decor", "kitchen", "minimart", "home" }

local RARITY_LABELS = {
    biasa = "Common",
    langka = "Rare",
    sangat_langka = "Very Rare",
    eksklusif = "Exclusive",
}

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

local function getStoreMode(storeId)
    local cfgKey = STORE_MODE_KEYS[storeId]
    if not cfgKey then
        return "Off"
    end
    local val = Config.get(cfgKey)
    if val == "Buy All" or val == "Smart Filter" then
        return val
    end
    return "Off"
end

local function isStoreAccessible(snap, storeId)
    local mode = getStoreMode(storeId)
    if mode == "Off" then
        return false, "Off"
    end
    if storeId == "home" then
        if type(GameConfig) == "table" and type(GameConfig.homeShopOpen) == "function" then
            local ok, open = pcall(GameConfig.homeShopOpen, snap.zones)
            if ok and not open then
                return false, "Off"
            end
        end
    end
    return true, mode
end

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

local function getItemRarityLabel(itemDef)
    if type(itemDef) ~= "table" or itemDef.rarity == nil then
        return "Common"
    end
    return RARITY_LABELS[itemDef.rarity] or "Common"
end

local function getWhitelistIdSet()
    local raw = Config.get("s_whitelist")
    local set = {}
    local count = 0
    if type(raw) ~= "table" then
        return set, 0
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
            count = count + 1
        end
    end
    return set, count
end

local function matchesFilter(itemId, itemDef, whitelistSet, whitelistCount)
    if whitelistCount > 0 and whitelistSet[itemId] == true then
        return true
    end

    local tierSet = Config.get("s_tiers")
    if type(tierSet) == "table" then
        local tierLabel = getItemTierLabel(itemDef)
        if tierLabel ~= nil and tierSet[tierLabel] == true then
            return true
        end
    end

    local raritySet = Config.get("s_rarities")
    if type(raritySet) == "table" then
        local rarityLabel = getItemRarityLabel(itemDef)
        if raritySet[rarityLabel] == true then
            return true
        end
    end

    if Config.get("s_mahakarya_only") == true and mahakaryaIngredients[itemId] == true then
        return true
    end

    return false
end

local function isNotableItem(itemId, itemDef)
    if type(itemDef) ~= "table" then
        return false
    end
    return (itemDef.town == true)
        or (itemDef.rarity ~= nil and itemDef.rarity ~= "biasa")
        or (mahakaryaIngredients[itemId] == true)
end

local function logStoreTelemetry(eventName, storeId, detail, now, throttleSec)
    local interval = throttleSec or 10
    if interval > 0 then
        local key = eventName .. ":" .. tostring(storeId) .. ":" .. tostring(detail)
        local last = telemetryCooldowns[key]
        if last and (now - last) < interval then
            return
        end
        telemetryCooldowns[key] = now
    end
    Watcher.recordAction(eventName, { store = storeId, detail = detail })
end

local function getLiveShelfQty(storeId, itemId)
    local snap = State.snap
    local shelves = type(snap) == "table" and type(snap.shops) == "table" and snap.shops.shelves or nil
    local shelf = type(shelves) == "table" and shelves[storeId] or nil
    if type(shelf) ~= "table" then
        return 0
    end
    return tonumber(shelf[itemId]) or 0
end

local function waitForShelfDecrement(storeId, itemId, qtyBefore, timeoutSec)
    local deadline = os.clock() + (timeoutSec or 1.2)
    while os.clock() < deadline and State.running and not State.paused do
        if getLiveShelfQty(storeId, itemId) < qtyBefore then
            return true
        end
        task.wait(0.1)
    end
    return getLiveShelfQty(storeId, itemId) < qtyBefore
end

-- ================= STORE TOUR RUNNER =================
local function buyBatchAtStore(storeId, batchItems, now, travelMode)
    if #batchItems == 0 then
        return 0, false
    end

    local door = Movement.findSpot("store", storeId) or Movement.findStoreDoor(storeId)
    local doorPos = Movement.getInstancePosition(door)
    if not doorPos then
        logStoreTelemetry("store_skip", storeId, "missing spot", now, 10)
        return 0, false
    end

    State.setDoing("Traveling to store: " .. tostring(storeId))
    local arrived, moveErr = Movement.goTo(doorPos, travelMode, 8, 20)
    if not arrived then
        logStoreTelemetry("store_skip", storeId, "travel failed:" .. tostring(moveErr), now, 5)
        return 0, false
    end

    local boughtCount = 0
    local firstBuy = true

    for _, entry in ipairs(batchItems) do
        if not State.running or State.paused then
            break
        end

        for _ = 1, entry.buyCount do
            if not State.running or State.paused then
                break
            end

            local qtyBefore = getLiveShelfQty(storeId, entry.id)
            if qtyBefore <= 0 then
                break
            end

            if not firstBuy then
                task.wait(0.25)
            end
            firstBuy = false

            if State.send("storeBuy", { store = storeId, item = entry.id }, 0.05) then
                itemCooldowns[entry.cdKey] = os.clock()
                local decremented = waitForShelfDecrement(storeId, entry.id, qtyBefore, 1.2)
                if decremented then
                    boughtCount = boughtCount + 1
                    local itemName = tostring(entry.def.name or entry.id)
                    State.setDoing(string.format("Bought %s (%s)", itemName, storeId))
                    if notifier and isNotableItem(entry.id, entry.def) then
                        pcall(
                            notifier,
                            "Store Snipe",
                            string.format("%s (%s) - %s", itemName, storeId, State.formatMoney(entry.price)),
                            4,
                            "shopping-bag"
                        )
                    end
                else
                    logStoreTelemetry("store_skip", storeId, "no decrement:" .. tostring(entry.id), os.clock(), 5)
                    break
                end
            else
                logStoreTelemetry("store_skip", storeId, "send rejected:" .. tostring(entry.id), os.clock(), 5)
                break
            end
        end
    end

    if boughtCount > 0 then
        logStoreTelemetry("store_buy", storeId, "bought=" .. tostring(boughtCount), os.clock(), 0)
    end

    return boughtCount, true
end

local function runStoreTour(ignoreFilter, ignoreCooldown)
    if tourRunning then
        return 0
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" then
        return 0
    end

    local shelves = snap.shops.shelves
    if type(shelves) ~= "table" then
        return 0
    end

    tourRunning = true
    local whitelistSet, whitelistCount = getWhitelistIdSet()
    local level = State.getLevel()
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local travelMode = Config.get("m_stores")
    local now = os.clock()
    local runningSpend = 0
    local totalBought = 0
    local visitedAnyStore = false

    local ok = pcall(function()
        for _, storeId in ipairs(STORE_ORDER) do
            if not State.running or State.paused then
                break
            end

            local shelf = shelves[storeId]
            local accessible, storeMode = isStoreAccessible(snap, storeId)
            if type(shelf) == "table" and accessible then
                local discount = getStoreDiscount(snap, storeId)
                local batchItems = {}
                local skippedFilter, skippedAfford, skippedReq = 0, 0, 0

                for itemId, qty in pairs(shelf) do
                    if type(qty) == "number" and qty > 0 then
                        local itemDef = resolveItemDef(itemId)
                        if type(itemDef) == "table" and not itemDef.retired then
                            local plusBlocked = (itemDef.plus == true and not snap.plus)
                            local reqLevel = tonumber(itemDef.level) or 1
                            local filterOk = ignoreFilter
                                or storeMode == "Buy All"
                                or matchesFilter(itemId, itemDef, whitelistSet, whitelistCount)
                            if plusBlocked or level < reqLevel then
                                skippedReq = skippedReq + 1
                            elseif not filterOk then
                                skippedFilter = skippedFilter + 1
                            else
                                local basePrice = tonumber(itemDef.price) or 0
                                local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                                local cdKey = storeId .. ":" .. tostring(itemId)
                                local lastBuy = itemCooldowns[cdKey]
                                local cdOk = ignoreCooldown or (not lastBuy or (now - lastBuy) >= 1.5)
                                if cdOk then
                                    local affordableUnits = 0
                                    for _ = 1, qty do
                                        if State.canAfford(runningSpend + finalPrice, reserve) then
                                            runningSpend = runningSpend + finalPrice
                                            affordableUnits = affordableUnits + 1
                                        else
                                            break
                                        end
                                    end
                                    if affordableUnits > 0 then
                                        table.insert(batchItems, {
                                            id = itemId,
                                            def = itemDef,
                                            price = finalPrice,
                                            buyCount = affordableUnits,
                                            cdKey = cdKey,
                                        })
                                    else
                                        skippedAfford = skippedAfford + 1
                                    end
                                end
                            end
                        end
                    end
                end

                if #batchItems > 0 then
                    local bought, visited = buyBatchAtStore(storeId, batchItems, now, travelMode)
                    totalBought = totalBought + bought
                    if visited then
                        visitedAnyStore = true
                    end
                elseif skippedAfford > 0 or skippedFilter > 0 or skippedReq > 0 then
                    logStoreTelemetry(
                        "store_skip",
                        storeId,
                        string.format("filter=%d afford=%d req=%d", skippedFilter, skippedAfford, skippedReq),
                        now,
                        15
                    )
                end
            end
        end

        if visitedAnyStore and State.running and not State.paused then
            State.setDoing("Returning to cafe after store tour")
            Movement.returnToCafe(travelMode)
        end
    end)

    tourRunning = false
    if not ok then
        return totalBought
    end
    return totalBought
end

-- ================= PUBLIC API =================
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
            local tierLabel = getItemTierLabel(item)
            local rarityLabel = getItemRarityLabel(item)
            local meta = tierLabel and (tierLabel .. "/" .. rarityLabel) or rarityLabel
            local label = string.format("%s (%s) [%s]", tostring(item.name or item.id), meta, tostring(item.id))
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
                    if isNotableItem(itemId, itemDef) then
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

function StoreService.buyAllNow()
    return runStoreTour(true, true)
end

function StoreService.step()
    if State.paused or not Config.get("s_enabled") then
        return
    end
    runStoreTour(false, false)
end

function StoreService.destroy()
    itemCooldowns = {}
    telemetryCooldowns = {}
    tourRunning = false
    notifier = nil
end

return StoreService
