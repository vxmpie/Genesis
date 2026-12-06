-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local WebhookService = require("services/webhook_service")
local PerfService = require("services/perf_service")

-- ================= STORE SERVICE =================
local StoreService = {}
local LocalPlayer = Players.LocalPlayer
local itemCooldowns = {}
local telemetryCooldowns = {}
local telemetryCooldownCount = 0
local storeIdSetCache = {}
local cachedCatalogSig = nil
local cachedCatalogRef = nil
local cachedCatalogLen = -1
local cachedCatalogFirstName = nil
local cachedCatalogLastName = nil
local notifier = nil
local tourRunning = false
local remoteBuyBlocked = false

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

local function ensureCatalogData()
    if type(Catalog) ~= "table" or type(StoresData) ~= "table" then
        Shared = Shared or ReplicatedStorage:FindFirstChild("Shared")
        DataFolder = DataFolder or (Shared and Shared:FindFirstChild("Data"))
        if type(StoresData) ~= "table" then
            StoresData = safeRequire(DataFolder and DataFolder:FindFirstChild("Stores"))
        end
        if type(Catalog) ~= "table" then
            Catalog = safeRequire(DataFolder and DataFolder:FindFirstChild("Catalog"))
        end
    end
end

local PREFERRED_STORE_ORDER = { "computer", "decor", "furniture", "kitchen", "minimart", "home" }
local DEFAULT_STORE_LABELS = {
    computer = "Toko Komputer (computer)",
    decor = "Galeri Dekorasi (decor)",
    furniture = "Mebel Jati (furniture)",
    kitchen = "Toko Alat Kafe (kitchen)",
    minimart = "Minimart 24 (minimart)",
    home = "Rumah Idaman (home)",
}

StoreService.MODES = { "Off", "Buy All", "Smart Filter" }
StoreService.RARITY_THRESHOLDS = { "Any (Common+)", "Rare+", "Very Rare+", "Exclusive Only" }

local STORE_ORDER = {}
local STORE_MODE_KEYS = {}
local STORE_INDEX = {}
local seenStores = {}

local function registerStoreId(sid)
    if type(sid) ~= "string" or #sid == 0 or seenStores[sid] then
        return
    end
    seenStores[sid] = true
    table.insert(STORE_ORDER, sid)
    STORE_MODE_KEYS[sid] = "s_mode_" .. sid
    STORE_INDEX[sid] = #STORE_ORDER
end

for _, sid in ipairs(PREFERRED_STORE_ORDER) do
    if type(StoresData) ~= "table" or StoresData[sid] ~= nil then
        registerStoreId(sid)
    end
end

if type(StoresData) == "table" then
    local extraStores = {}
    for sid, def in pairs(StoresData) do
        if type(sid) == "string" and type(def) == "table" and not seenStores[sid] then
            table.insert(extraStores, sid)
        end
    end
    table.sort(extraStores)
    for _, sid in ipairs(extraStores) do
        registerStoreId(sid)
    end
end

if #STORE_ORDER == 0 then
    for _, sid in ipairs(PREFERRED_STORE_ORDER) do
        registerStoreId(sid)
    end
end

StoreService.STORE_ORDER = STORE_ORDER

local RARITY_LABELS = {
    biasa = "Common",
    langka = "Rare",
    sangat_langka = "Very Rare",
    eksklusif = "Exclusive",
    mahakarya = "Mahakarya",
}

local RARITY_RANKS = {
    biasa = 1,
    Common = 1,
    langka = 2,
    Rare = 2,
    sangat_langka = 3,
    ["Very Rare"] = 3,
    eksklusif = 4,
    Exclusive = 4,
    mahakarya = 5,
    Mahakarya = 5,
}

local THRESHOLD_RANKS = {
    ["Any (Common+)"] = 1,
    ["Rare+"] = 2,
    ["Very Rare+"] = 3,
    ["Exclusive Only"] = 4,
}

local mahakaryaIngredients = {}
local mahakaryaReqQty = {}
if type(CatalogMahakarya) == "table" then
    local qtyByDiff = type(GameConfig) == "table" and type(GameConfig.MAHAKARYA) == "table" and GameConfig.MAHAKARYA.qty or nil
    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" and type(entry.recipe) == "table" then
            local req = (type(qtyByDiff) == "table" and tonumber(qtyByDiff[entry.diff])) or 1
            for _, ingredientId in ipairs(entry.recipe) do
                if type(ingredientId) == "string" then
                    mahakaryaIngredients[ingredientId] = true
                    if req > (mahakaryaReqQty[ingredientId] or 0) then
                        mahakaryaReqQty[ingredientId] = req
                    end
                end
            end
        end
    end
end

-- ================= HELPERS =================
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

local function isHomeShopOpen(snap)
    if type(GameConfig) == "table" and type(GameConfig.homeShopOpen) == "function" then
        local ok, open = pcall(GameConfig.homeShopOpen, snap and snap.zones)
        if ok and not open then
            return false
        end
    end
    return true
end

local function isStoreAccessible(snap, storeId)
    local mode = getStoreMode(storeId)
    if mode == "Off" then
        return false, "Off"
    end
    if storeId == "home" and not isHomeShopOpen(snap) then
        return false, "Off"
    end
    return true, mode
end

local function resolveItemDef(itemId)
    ensureCatalogData()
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

local function getItemRarityRank(itemDef)
    if type(itemDef) ~= "table" or itemDef.rarity == nil then
        return 1
    end
    return RARITY_RANKS[itemDef.rarity] or 1
end

local function getMinRarityRank(threshold)
    return THRESHOLD_RANKS[threshold] or 2
end

local function formatCatalogChoice(itemDef, fallbackId)
    local id = (type(itemDef) == "table" and itemDef.id) or fallbackId
    local name = (type(itemDef) == "table" and itemDef.name) or id
    local tierLabel = getItemTierLabel(itemDef)
    local rarityLabel = getItemRarityLabel(itemDef)
    local meta = tierLabel and (tierLabel .. "/" .. rarityLabel) or rarityLabel
    return string.format("%s (%s) [%s]", tostring(name), meta, tostring(id))
end

local function extractIdSet(raw)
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

local function getStoreIdSet(prefix, storeId)
    local cfgKey = prefix .. tostring(storeId)
    local raw = Config.get(cfgKey)
    local keys = {}
    if type(raw) == "table" then
        for k, v in pairs(raw) do
            if type(k) == "string" and v == true then
                table.insert(keys, k)
            elseif type(k) == "number" and type(v) == "string" then
                table.insert(keys, v)
            end
        end
    end
    table.sort(keys)
    local sig = table.concat(keys, "|")

    local cached = storeIdSetCache[cfgKey]
    if cached and cached.raw == raw and cached.sig == sig then
        return cached.set
    end

    local set = extractIdSet(raw)
    storeIdSetCache[cfgKey] = {
        raw = raw,
        sig = sig,
        set = set,
    }
    return set
end

local function getStoreCategorySet(storeId)
    ensureCatalogData()
    local catSet = {}
    local storeDef = type(StoresData) == "table" and StoresData[storeId] or nil
    local cats = type(storeDef) == "table" and storeDef.cats or nil
    if type(cats) == "table" then
        for k, v in pairs(cats) do
            if type(v) == "string" then
                catSet[string.lower(v)] = true
            elseif type(k) == "string" and v == true then
                catSet[string.lower(k)] = true
            end
        end
    end
    return catSet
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
        if last == nil then
            telemetryCooldownCount = telemetryCooldownCount + 1
        end
        telemetryCooldowns[key] = now
        if telemetryCooldownCount > 64 then
            local remaining = 0
            for k, ts in pairs(telemetryCooldowns) do
                if (now - ts) > 120 then
                    telemetryCooldowns[k] = nil
                else
                    remaining = remaining + 1
                end
            end
            telemetryCooldownCount = remaining
        end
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

local function parseLiveEntry(label)
    if type(label) ~= "string" then
        return nil, nil
    end
    local storeId = string.match(label, "^%[([^%]]+)%]")
    local itemId = string.match(label, "%[([^%]]+)%]$")
    if storeId and itemId and STORE_MODE_KEYS[storeId] then
        return storeId, itemId
    end
    return nil, nil
end

local function iterSelectedLabels(selectedMap)
    local labels = {}
    if type(selectedMap) ~= "table" then
        return labels
    end
    for k, v in pairs(selectedMap) do
        if type(k) == "string" and v == true then
            table.insert(labels, k)
        elseif type(k) == "number" and type(v) == "string" then
            table.insert(labels, v)
        end
    end
    return labels
end

local function getOwnedQty(itemId)
    local snap = State.snap
    local inv = type(snap) == "table" and type(snap.inventory) == "table" and snap.inventory or nil
    if not inv then
        return 0
    end
    return tonumber(inv[itemId]) or 0
end

local function getMahakaryaCap(itemId)
    local cfgCap = math.max(1, tonumber(Config.get("s_mk_max_qty")) or 3)
    local recipeReq = mahakaryaReqQty[itemId] or 0
    if recipeReq > 0 then
        return math.min(recipeReq, cfgCap)
    end
    return cfgCap
end

-- ================= FILTER EVALUATION =================
function StoreService.evaluateItem(storeId, itemId, itemDef)
    local mode = getStoreMode(storeId)
    if mode == "Off" then
        return false, "Off"
    end

    local blacklistSet = getStoreIdSet("s_blacklist_", storeId)
    if blacklistSet[itemId] == true then
        if Config.get("s_mk_" .. tostring(storeId)) == true
            and mahakaryaIngredients[itemId] == true
            and getOwnedQty(itemId) < getMahakaryaCap(itemId)
        then
            return true, "Mahakarya"
        end
        return false, "Blacklist"
    end

    if mode == "Buy All" then
        return true, "Buy All"
    end

    local whitelistSet = getStoreIdSet("s_whitelist_", storeId)
    if whitelistSet[itemId] == true then
        return true, "Whitelist"
    end

    if Config.get("s_mk_" .. tostring(storeId)) == true and mahakaryaIngredients[itemId] == true then
        local owned = getOwnedQty(itemId)
        local cap = getMahakaryaCap(itemId)
        if owned < cap then
            return true, "Mahakarya"
        end
    end

    local rank = getItemRarityRank(itemDef)
    local minRank = getMinRarityRank(Config.get("s_rarity_" .. tostring(storeId)))

    if storeId == "computer" then
        local tierSet = Config.get("s_tiers_computer")
        local hasSelectedTier = false
        if type(tierSet) == "table" then
            for _, v in pairs(tierSet) do
                if v == true then
                    hasSelectedTier = true
                    break
                end
            end
        end
        if hasSelectedTier then
            local tierLabel = getItemTierLabel(itemDef)
            if tierLabel ~= nil and tierSet[tierLabel] == true and rank >= minRank then
                return true, "Tier " .. tierLabel .. "/" .. getItemRarityLabel(itemDef)
            end
            return false, "Filter"
        end
    end

    if rank >= minRank then
        return true, getItemRarityLabel(itemDef)
    end

    return false, "Filter"
end

-- ================= STORE TOUR RUNNER =================
local function recordUnitPurchase(storeId, entry)
    local itemName = tostring(entry.def.name or entry.id)
    State.recordBuy(1)
    local rank = getItemRarityRank(entry.def)
    if rank >= 2 then
        State.recordSnipe(itemName)
    end
    if Config.get("wh_buy") == true and rank >= getMinRarityRank(Config.get("wh_min_rarity")) then
        WebhookService.notifyBuy(storeId, entry.def, 1, entry.price)
    end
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
end

local function buyBatchAtStore(storeId, batchItems, now, travelMode)
    if #batchItems == 0 then
        return 0, false, 0
    end

    local boughtCount = 0
    local actualSpent = 0
    local firstBuy = true
    local probedRemoteSuccess = false

    if Config.get("s_remote_buy") == true and not remoteBuyBlocked then
        local firstEntry = batchItems[1]
        local qtyBefore = getLiveShelfQty(storeId, firstEntry.id)
        if qtyBefore > 0 then
            firstBuy = false
            if State.send("storeBuy", { store = storeId, item = firstEntry.id }, 0.05) then
                itemCooldowns[firstEntry.cdKey] = os.clock()
                if waitForShelfDecrement(storeId, firstEntry.id, qtyBefore, 1.2) then
                    probedRemoteSuccess = true
                    boughtCount = boughtCount + 1
                    actualSpent = actualSpent + firstEntry.price
                    recordUnitPurchase(storeId, firstEntry)
                else
                    remoteBuyBlocked = true
                    logStoreTelemetry("store_skip", storeId, "remote_buy_blocked_fallback", os.clock(), 0)
                end
            else
                remoteBuyBlocked = true
                logStoreTelemetry("store_skip", storeId, "remote_buy_blocked_fallback", os.clock(), 0)
            end
        end
    end

    if not probedRemoteSuccess then
        local door = Movement.findSpot("store", storeId) or Movement.findStoreDoor(storeId)
        local doorPos = Movement.getInstancePosition(door)
        if not doorPos then
            logStoreTelemetry("store_skip", storeId, "missing spot", now, 10)
            return 0, false, 0
        end

        State.setDoing("Traveling to store: " .. tostring(storeId))
        local arrived, moveErr = Movement.goTo(doorPos, travelMode, 8, 20)
        if not arrived then
            logStoreTelemetry("store_skip", storeId, "travel failed:" .. tostring(moveErr), now, 5)
            return 0, false, 0
        end
    end

    for itemIdx, entry in ipairs(batchItems) do
        if not State.running or State.paused then
            break
        end

        local startUnit = (probedRemoteSuccess and itemIdx == 1) and 2 or 1
        for _ = startUnit, entry.buyCount do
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
                    actualSpent = actualSpent + entry.price
                    recordUnitPurchase(storeId, entry)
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

    return boughtCount, true, actualSpent
end

local function runStoreTour(ignoreCooldown, specificMap)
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
    local level = State.getLevel()
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local travelMode = Config.get("m_stores")
    local now = os.clock()
    local runningSpend = 0
    local totalBought = 0

    local ok = pcall(function()
        for _, storeId in ipairs(STORE_ORDER) do
            if not State.running or State.paused or (not ignoreCooldown and not Config.get("s_enabled")) then
                break
            end

            local shelf = shelves[storeId]
            local wantedIds = specificMap and specificMap[storeId] or nil
            local shouldVisit = false
            if specificMap then
                shouldVisit = type(wantedIds) == "table" and (storeId ~= "home" or isHomeShopOpen(snap))
            else
                shouldVisit = isStoreAccessible(snap, storeId)
            end

            if type(shelf) == "table" and shouldVisit then
                local discount = getStoreDiscount(snap, storeId)
                local batchItems = {}
                local reservedForStore = 0
                local skippedFilter, skippedAfford, skippedReq = 0, 0, 0

                for itemId, qty in pairs(shelf) do
                    if type(qty) == "number" and qty > 0 then
                        local itemDef = resolveItemDef(itemId)
                        if type(itemDef) == "table" and not itemDef.retired then
                            local plusBlocked = (itemDef.plus == true and not snap.plus)
                            local reqLevel = tonumber(itemDef.level) or 1
                            local allowed = false
                            local matchReason = nil
                            if specificMap then
                                allowed = wantedIds[itemId] == true
                                matchReason = "Specific"
                            else
                                allowed, matchReason = StoreService.evaluateItem(storeId, itemId, itemDef)
                            end

                            if plusBlocked or level < reqLevel then
                                skippedReq = skippedReq + 1
                            elseif not allowed then
                                skippedFilter = skippedFilter + 1
                            else
                                local maxUnits = qty
                                if matchReason == "Mahakarya" then
                                    local need = math.max(0, getMahakaryaCap(itemId) - getOwnedQty(itemId))
                                    maxUnits = math.min(maxUnits, need)
                                end
                                local basePrice = tonumber(itemDef.price) or 0
                                local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                                local cdKey = storeId .. ":" .. tostring(itemId)
                                local lastBuy = itemCooldowns[cdKey]
                                local cdOk = ignoreCooldown or (not lastBuy or (now - lastBuy) >= 1.5)
                                if cdOk and maxUnits > 0 then
                                    local affordableUnits = 0
                                    for _ = 1, maxUnits do
                                        if State.canAfford(runningSpend + finalPrice, reserve) then
                                            runningSpend = runningSpend + finalPrice
                                            affordableUnits = affordableUnits + 1
                                        else
                                            break
                                        end
                                    end
                                    if affordableUnits > 0 then
                                        reservedForStore = reservedForStore + (affordableUnits * finalPrice)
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
                    local bought, _, actualSpent = buyBatchAtStore(storeId, batchItems, now, travelMode)
                    runningSpend = runningSpend - reservedForStore + (actualSpent or 0)
                    totalBought = totalBought + bought
                elseif not specificMap and (skippedAfford > 0 or skippedFilter > 0 or skippedReq > 0) then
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
    end)

    tourRunning = false
    if not ok then
        return totalBought
    end
    return totalBought
end

-- ================= CATALOG & LIVE SHELF API =================
local function isBuyableCatalogItem(item)
    return type(item) == "table"
        and item.id ~= nil
        and not item.retired
        and item.place ~= "fixed"
        and item.rarity ~= "mahakarya"
        and item.secret ~= true
        and item.vip ~= true
end

function StoreService.getCatalogSignature()
    ensureCatalogData()
    if type(Catalog) ~= "table" or type(Catalog.ITEMS) ~= "table" then
        return "empty"
    end
    local items = Catalog.ITEMS
    local itemCount = #items
    local firstName = type(items[1]) == "table" and items[1].name or nil
    local lastName = itemCount > 0 and type(items[itemCount]) == "table" and items[itemCount].name or nil
    if cachedCatalogSig ~= nil
        and cachedCatalogRef == items
        and cachedCatalogLen == itemCount
        and cachedCatalogFirstName == firstName
        and cachedCatalogLastName == lastName
    then
        return cachedCatalogSig
    end

    local parts = {}
    for _, item in ipairs(items) do
        if isBuyableCatalogItem(item) then
            table.insert(parts, tostring(item.id) .. "=" .. tostring(item.name or ""))
        end
    end
    cachedCatalogRef = items
    cachedCatalogLen = itemCount
    cachedCatalogFirstName = firstName
    cachedCatalogLastName = lastName
    cachedCatalogSig = tostring(#parts) .. "|" .. table.concat(parts, ";")
    return cachedCatalogSig
end

function StoreService.getStoreChoices(storeId)
    ensureCatalogData()
    local choices = {}
    if type(Catalog) ~= "table" or type(Catalog.ITEMS) ~= "table" then
        return choices
    end

    local catSet = getStoreCategorySet(storeId)
    if next(catSet) == nil then
        return choices
    end

    for _, item in ipairs(Catalog.ITEMS) do
        if isBuyableCatalogItem(item) then
            local itemCat = item.cat or item.category or item.store
            if type(itemCat) == "string" and catSet[string.lower(itemCat)] == true then
                table.insert(choices, formatCatalogChoice(item, item.id))
            end
        end
    end
    table.sort(choices)
    return choices
end

function StoreService.getLiveShelfItems(filterStoreId)
    local items = {}
    local snap = State.snap
    local shelves = type(snap) == "table" and type(snap.shops) == "table" and snap.shops.shelves or nil
    if type(shelves) ~= "table" then
        return items
    end

    local targetStores = STORE_ORDER
    if type(filterStoreId) == "string" and filterStoreId ~= "" and filterStoreId ~= "All Stores" then
        targetStores = { filterStoreId }
    end

    for _, storeId in ipairs(targetStores) do
        local shelf = shelves[storeId]
        if type(shelf) == "table" then
            local discount, kind = getStoreDiscount(snap, storeId)
            for itemId, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    local itemDef = resolveItemDef(itemId)
                    local basePrice = (type(itemDef) == "table" and tonumber(itemDef.price)) or 0
                    local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                    local shouldBuy, reason = StoreService.evaluateItem(storeId, itemId, itemDef)
                    table.insert(items, {
                        storeId = storeId,
                        itemId = itemId,
                        name = (type(itemDef) == "table" and itemDef.name) or tostring(itemId),
                        def = itemDef,
                        qty = qty,
                        price = finalPrice,
                        discount = discount,
                        discountKind = kind,
                        tier = getItemTierLabel(itemDef),
                        rarity = getItemRarityLabel(itemDef),
                        shouldBuy = shouldBuy,
                        reason = reason,
                    })
                end
            end
        end
    end

    table.sort(items, function(a, b)
        local ia = STORE_INDEX[a.storeId] or 99
        local ib = STORE_INDEX[b.storeId] or 99
        if ia ~= ib then
            return ia < ib
        end
        if a.name ~= b.name then
            return a.name < b.name
        end
        return tostring(a.itemId) < tostring(b.itemId)
    end)

    return items
end

function StoreService.getLiveDashboardText(filterStoreId, precomputedItems)
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" then
        return '<font color="#F5B82E">Restock Timer: --:--</font>\nWaiting for shop snapshot...'
    end

    local nextSec = math.max(0, math.ceil(tonumber(snap.shops.next) or 0))
    local timerStr = string.format("%02d:%02d", nextSec // 60, nextSec % 60)
    local viewLabel = (type(filterStoreId) == "string" and filterStoreId ~= "") and filterStoreId or "All Stores"

    local lines = {
        string.format('<font color="#F5B82E"><b>Restock: %s</b></font> | View: %s', timerStr, viewLabel),
    }

    local items = type(precomputedItems) == "table" and precomputedItems or StoreService.getLiveShelfItems(viewLabel)
    if #items == 0 then
        table.insert(lines, '<font color="#9CA3AF">Live Stock: Empty</font>')
        return table.concat(lines, "\n")
    end

    local buyCount = 0
    for _, item in ipairs(items) do
        if item.shouldBuy then
            buyCount = buyCount + 1
        end
    end
    table.insert(lines, string.format('Live: %d | Matching: <font color="#4ADE80"><b>%d</b></font>', #items, buyCount))

    local limit = math.min(#items, 20)
    for i = 1, limit do
        local item = items[i]
        local statusTag = item.shouldBuy
            and '<font color="#4ADE80">[BUY]</font>'
            or ('<font color="#9CA3AF">[SKIP:' .. tostring(item.reason) .. ']</font>')
        local discTag = item.discountKind ~= "base"
            and (" " .. item.discountKind .. " " .. tostring(math.round(item.discount * 100)) .. "%")
            or ""
        table.insert(
            lines,
            string.format(
                "%s [%s%s] %s x%d (%s)",
                statusTag,
                item.storeId,
                discTag,
                item.name,
                item.qty,
                State.formatMoney(item.price)
            )
        )
    end
    if #items > limit then
        table.insert(lines, string.format("... +%d more items", #items - limit))
    end

    return table.concat(lines, "\n")
end

function StoreService.getLiveShelfChoices(filterStoreId, precomputedItems)
    local viewLabel = (type(filterStoreId) == "string" and filterStoreId ~= "") and filterStoreId or "All Stores"
    local items = type(precomputedItems) == "table" and precomputedItems or StoreService.getLiveShelfItems(viewLabel)
    local choices = {}
    for _, item in ipairs(items) do
        table.insert(
            choices,
            string.format("[%s] %s (%s) x%d [%s]", item.storeId, item.name, item.rarity, item.qty, item.itemId)
        )
    end
    local signature = viewLabel .. "|" .. (#choices > 0 and table.concat(choices, ";") or "empty")
    return choices, signature
end

function StoreService.buySpecificEntries(selectedMap)
    local labels = iterSelectedLabels(selectedMap)
    if #labels == 0 then
        return 0
    end

    local wantedByStore = {}
    local count = 0
    for _, label in ipairs(labels) do
        local storeId, itemId = parseLiveEntry(label)
        if storeId and itemId then
            wantedByStore[storeId] = wantedByStore[storeId] or {}
            wantedByStore[storeId][itemId] = true
            count = count + 1
        end
    end
    if count == 0 then
        return 0
    end

    return runStoreTour(true, wantedByStore)
end

function StoreService.addEntriesToStoreList(selectedMap, listPrefix)
    local affected = {}
    if listPrefix ~= "s_blacklist_" and listPrefix ~= "s_whitelist_" then
        return affected
    end

    local labels = iterSelectedLabels(selectedMap)
    for _, label in ipairs(labels) do
        local storeId, itemId = parseLiveEntry(label)
        if storeId and itemId then
            local cfgKey = listPrefix .. storeId
            local updated = affected[storeId]
            if not updated then
                updated = {}
                local existing = Config.get(cfgKey)
                if type(existing) == "table" then
                    for k, v in pairs(existing) do
                        updated[k] = v
                    end
                end
                affected[storeId] = updated
            end
            local itemDef = resolveItemDef(itemId)
            local choiceKey = formatCatalogChoice(itemDef, itemId)
            updated[choiceKey] = true
        end
    end

    for storeId, updated in pairs(affected) do
        Config.set(listPrefix .. storeId, updated)
    end

    return affected
end

function StoreService.clearStoreList(storeId, listPrefix)
    if (listPrefix ~= "s_blacklist_" and listPrefix ~= "s_whitelist_") or type(storeId) ~= "string" then
        return {}
    end
    local empty = {}
    Config.set(listPrefix .. storeId, empty)
    return empty
end

function StoreService.clearComputerTiers()
    local empty = {}
    Config.set("s_tiers_computer", empty)
    return empty
end

local function resolveItemStoreId(itemDef)
    if type(itemDef) ~= "table" then
        return "town"
    end
    local itemCat = itemDef.cat or itemDef.category or itemDef.store
    if type(itemCat) == "string" then
        local lowerCat = string.lower(itemCat)
        for _, storeId in ipairs(STORE_ORDER) do
            if getStoreCategorySet(storeId)[lowerCat] == true then
                return storeId
            end
        end
    end
    return "town"
end

function StoreService.getMahakaryaShoppingText()
    ensureCatalogData()
    if type(CatalogMahakarya) ~= "table" or #CatalogMahakarya == 0 then
        return '<font color="#9CA3AF">Mahakarya catalog unavailable</font>'
    end

    local snap = State.snap
    local activeOfferIds = {}
    if type(snap) == "table" and type(snap.byte) == "table" and type(snap.byte.offers) == "table" then
        for _, offerId in ipairs(snap.byte.offers) do
            activeOfferIds[offerId] = true
        end
    end

    local qtyByDiff = type(GameConfig) == "table" and type(GameConfig.MAHAKARYA) == "table" and GameConfig.MAHAKARYA.qty or nil
    local byIngredient = {}

    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" and type(entry.recipe) == "table" then
            local isActive = activeOfferIds[entry.id] == true
            local req = (type(qtyByDiff) == "table" and tonumber(qtyByDiff[entry.diff])) or 1
            for _, ingId in ipairs(entry.recipe) do
                if type(ingId) == "string" then
                    local existing = byIngredient[ingId]
                    if not existing then
                        byIngredient[ingId] = {
                            id = ingId,
                            req = req,
                            isActive = isActive,
                        }
                    else
                        if isActive then
                            existing.isActive = true
                        end
                        if req > existing.req then
                            existing.req = req
                        end
                    end
                end
            end
        end
    end

    local missing = {}
    for ingId, info in pairs(byIngredient) do
        local have = getOwnedQty(ingId)
        if have < info.req then
            local itemDef = resolveItemDef(ingId)
            local name = (type(itemDef) == "table" and itemDef.name) or ingId
            local storeId = resolveItemStoreId(itemDef)
            local liveQty = getLiveShelfQty(storeId, ingId)
            table.insert(missing, {
                id = ingId,
                name = tostring(name),
                have = have,
                req = info.req,
                isActive = info.isActive,
                storeId = storeId,
                liveQty = liveQty,
            })
        end
    end

    if #missing == 0 then
        return '<font color="#4ADE80">All Mahakarya ingredients stocked</font>'
    end

    table.sort(missing, function(a, b)
        if a.isActive ~= b.isActive then
            return a.isActive
        end
        local aLive = a.liveQty > 0
        local bLive = b.liveQty > 0
        if aLive ~= bLive then
            return aLive
        end
        return a.name:lower() < b.name:lower()
    end)

    local lines = {}
    local limit = math.min(#missing, 8)
    for i = 1, limit do
        local m = missing[i]
        local offerTag = m.isActive and '<font color="#C084FC">[OFFER]</font> ' or ""
        local liveTag = m.liveQty > 0
            and string.format(' <font color="#4ADE80"><b>[LIVE x%d]</b></font>', m.liveQty)
            or ""
        table.insert(
            lines,
            string.format("%s%s %d/%d (%s)%s", offerTag, m.name, m.have, m.req, m.storeId, liveTag)
        )
    end
    if #missing > limit then
        table.insert(lines, string.format('<font color="#9CA3AF">... +%d more needed</font>', #missing - limit))
    end
    return table.concat(lines, "\n")
end

function StoreService.getStoreDefs()
    local defs = {}
    for _, storeId in ipairs(STORE_ORDER) do
        local storeDef = type(StoresData) == "table" and StoresData[storeId] or nil
        local label = DEFAULT_STORE_LABELS[storeId]
        if not label then
            local displayName = (type(storeDef) == "table" and (storeDef.name or storeDef.title)) or storeId
            label = string.format("%s (%s)", tostring(displayName), storeId)
        end
        table.insert(defs, {
            id = storeId,
            label = label,
        })
    end
    return defs
end

function StoreService.hasPendingWork()
    if State.paused or not Config.get("s_enabled") then
        return false
    end
    if tourRunning then
        return true
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" or type(snap.shops.shelves) ~= "table" then
        return false
    end

    local shelves = snap.shops.shelves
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
                        if not plusBlocked and level >= reqLevel then
                            local allowed, matchReason = StoreService.evaluateItem(storeId, itemId, itemDef)
                            if allowed then
                                local maxUnits = qty
                                if matchReason == "Mahakarya" then
                                    local need = math.max(0, getMahakaryaCap(itemId) - getOwnedQty(itemId))
                                    maxUnits = math.min(maxUnits, need)
                                end
                                local cdKey = storeId .. ":" .. tostring(itemId)
                                local lastBuy = itemCooldowns[cdKey]
                                if maxUnits > 0 and (not lastBuy or (now - lastBuy) >= 1.5) then
                                    local basePrice = tonumber(itemDef.price) or 0
                                    local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                                    if State.canAfford(finalPrice, reserve) then
                                        return true
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return false
end

-- ================= PUBLIC API =================
function StoreService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

function StoreService.getSummaryText()
    return StoreService.getLiveDashboardText(Config.get("s_dash_view"))
end

function StoreService.buyMatchingNow()
    return runStoreTour(true, nil)
end

function StoreService.buyAllNow()
    return StoreService.buyMatchingNow()
end

local lastChimedRestockKey = nil

local function scanWebhookStock()
    local wantWebhook = Config.get("wh_stock") == true
    local wantChime = Config.get("f_alert_chime") == true
    if not wantWebhook and not wantChime then
        return
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" or type(snap.shops.shelves) ~= "table" then
        return
    end
    local minRank = getMinRarityRank(Config.get("wh_min_rarity"))
    local nextSec = tonumber(snap.shops.next) or 0
    local restockKey = tostring(math.floor((Workspace:GetServerTimeNow() + nextSec) / 30))
    local shelves = snap.shops.shelves
    local spottedRare = false

    for _, storeId in ipairs(STORE_ORDER) do
        local shelf = shelves[storeId]
        if type(shelf) == "table" then
            local discount = getStoreDiscount(snap, storeId)
            for itemId, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    local itemDef = resolveItemDef(itemId)
                    if type(itemDef) == "table" and getItemRarityRank(itemDef) >= minRank then
                        spottedRare = true
                        if wantWebhook then
                            local basePrice = tonumber(itemDef.price) or 0
                            local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                            WebhookService.notifyStock(storeId, itemDef, qty, finalPrice, restockKey)
                        end
                    end
                end
            end
        end
    end

    if spottedRare and wantChime and lastChimedRestockKey ~= restockKey then
        lastChimedRestockKey = restockKey
        pcall(PerfService.playChime, "rare")
    end
end

function StoreService.stepWebhook()
    if State.paused then
        return
    end
    scanWebhookStock()
end

function StoreService.step()
    if State.paused then
        return
    end
    scanWebhookStock()
    if not Config.get("s_enabled") then
        return
    end
    runStoreTour(false, nil)
end

function StoreService.destroy()
    itemCooldowns = {}
    telemetryCooldowns = {}
    telemetryCooldownCount = 0
    storeIdSetCache = {}
    cachedCatalogSig = nil
    cachedCatalogRef = nil
    cachedCatalogLen = -1
    cachedCatalogFirstName = nil
    cachedCatalogLastName = nil
    tourRunning = false
    remoteBuyBlocked = false
    lastChimedRestockKey = nil
    notifier = nil
    WebhookService.destroy()
end

return StoreService
