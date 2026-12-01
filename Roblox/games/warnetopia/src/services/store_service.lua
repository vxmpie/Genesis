-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

local StoreService = {}
local LocalPlayer = Players.LocalPlayer
local itemCooldowns = {}
local telemetryCooldowns = {}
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

local function resolveItemDef(itemId)
    if type(Catalog) == "table" and type(Catalog.BY_ID) == "table" then
        return Catalog.BY_ID[itemId]
    end
    return nil
end

local function getItemTierLabel(itemDef)
    if type(itemDef) ~= "table" then
        return "T1"
    end
    local tierNum = tonumber(itemDef.tier)
    if not tierNum and itemDef.like then
        local baseDef = resolveItemDef(itemDef.like)
        if type(baseDef) == "table" then
            tierNum = tonumber(baseDef.tier)
        end
    end
    tierNum = math.clamp(math.round(tierNum or 1), 1, 4)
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

local function hasAnySelected(tbl)
    if type(tbl) ~= "table" then
        return false
    end
    for _, v in pairs(tbl) do
        if v == true then
            return true
        end
    end
    return false
end

local function matchesFilter(itemId, itemDef, whitelistSet, whitelistCount)
    if Config.get("s_select_all") == true then
        return true
    end

    if Config.get("s_mahakarya_only") == true and mahakaryaIngredients[itemId] ~= true then
        return false
    end

    if whitelistCount > 0 and not whitelistSet[itemId] then
        return false
    end

    local tierSet = Config.get("s_tiers")
    if hasAnySelected(tierSet) then
        local tierLabel = getItemTierLabel(itemDef)
        if tierSet[tierLabel] ~= true then
            return false
        end
    end

    local raritySet = Config.get("s_rarities")
    if hasAnySelected(raritySet) then
        local rarityLabel = getItemRarityLabel(itemDef)
        if raritySet[rarityLabel] ~= true then
            return false
        end
    end

    return true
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

local function buyBatchInStore(storeId, batchItems, now)
    if #batchItems == 0 then
        return 0
    end

    local door = Blink.findSpot("store", storeId) or Blink.findStoreDoor(storeId)
    local doorPos = Blink.getInstancePosition(door)
    if not doorPos then
        logStoreTelemetry("store_skip", storeId, "missing spot", now, 10)
    end

    local root = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    local needBlink = doorPos ~= nil and (not root or (root.Position - doorPos).Magnitude > 14)
    local boughtCount = 0

    local function executeBuys()
        for idx, entry in ipairs(batchItems) do
            if idx > 1 then
                task.wait(0.15)
            end
            if State.send("storeBuy", { store = storeId, item = entry.id }, 0.05) then
                itemCooldowns[entry.cdKey] = now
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
                logStoreTelemetry("store_skip", storeId, "send rejected:" .. tostring(entry.id), now, 5)
            end
        end
    end

    if needBlink and doorPos then
        local targetCf = CFrame.new(doorPos + Vector3.new(0, 2, 0))
        local blinkOk, blinkErr = Blink.at(targetCf, executeBuys, 0.35, 0.25)
        if not blinkOk then
            logStoreTelemetry("store_skip", storeId, "blink failed:" .. tostring(blinkErr), now, 5)
        end
    else
        executeBuys()
    end

    if boughtCount > 0 then
        logStoreTelemetry("store_buy", storeId, "bought=" .. tostring(boughtCount), now, 0)
    end

    return boughtCount
end

local function runStorePass(ignoreFilter, ignoreCooldown)
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.shops) ~= "table" then
        return 0
    end

    local shelves = snap.shops.shelves
    if type(shelves) ~= "table" then
        return 0
    end

    local whitelistSet, whitelistCount = getWhitelistIdSet()
    local level = State.getLevel()
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local now = os.clock()
    local runningSpend = 0
    local totalBought = 0

    for _, storeId in ipairs(STORE_ORDER) do
        local shelf = shelves[storeId]
        if type(shelf) == "table" and isStoreAccessible(snap, storeId) then
            local discount = getStoreDiscount(snap, storeId)
            local batchItems = {}
            local skippedFilter, skippedAfford, skippedReq = 0, 0, 0

            for itemId, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    local itemDef = resolveItemDef(itemId)
                    if type(itemDef) == "table" and not itemDef.retired then
                        local plusBlocked = (itemDef.plus == true and not snap.plus)
                        local reqLevel = tonumber(itemDef.level) or 1
                        local filterOk = ignoreFilter or matchesFilter(itemId, itemDef, whitelistSet, whitelistCount)
                        if plusBlocked or level < reqLevel then
                            skippedReq = skippedReq + 1
                        elseif not filterOk then
                            skippedFilter = skippedFilter + 1
                        else
                            local basePrice = tonumber(itemDef.price) or 0
                            local finalPrice = math.round(basePrice * (1 - discount) / 500) * 500
                            local cdKey = storeId .. ":" .. tostring(itemId)
                            local lastBuy = itemCooldowns[cdKey]
                            local cdOk = ignoreCooldown or (not lastBuy or (now - lastBuy) >= 1.0)
                            if cdOk then
                                if State.canAfford(runningSpend + finalPrice, reserve) then
                                    runningSpend = runningSpend + finalPrice
                                    table.insert(batchItems, {
                                        id = itemId,
                                        def = itemDef,
                                        price = finalPrice,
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
                totalBought = totalBought + buyBatchInStore(storeId, batchItems, now)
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

    return totalBought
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
            local tierLabel = getItemTierLabel(item)
            local rarityLabel = getItemRarityLabel(item)
            local label = string.format("%s (%s/%s) [%s]", tostring(item.name or item.id), tierLabel, rarityLabel, tostring(item.id))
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
    return runStorePass(true, true)
end

function StoreService.step()
    if State.paused or not Config.get("s_enabled") then
        return
    end
    runStorePass(false, false)
end

function StoreService.destroy()
    itemCooldowns = {}
    telemetryCooldowns = {}
    notifier = nil
end

return StoreService
