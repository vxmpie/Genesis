-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")

-- ================= MODULES =================
local Config = require("config")
local State = require("state")

-- ================= WEBHOOK SERVICE =================
local WebhookService = {}
local sentStockKeys = {}
local sentByteKeys = {}
local lastSummarySentAt = 0

local COLOR_GOLD = 15048717
local COLOR_PURPLE = 11032055

local RARITY_LABELS = {
    biasa = "Common",
    langka = "Rare",
    sangat_langka = "Very Rare",
    eksklusif = "Exclusive",
    mahakarya = "Mahakarya",
}

local function getHttpRequestFn()
    if type(request) == "function" then
        return request
    end
    if type(http_request) == "function" then
        return http_request
    end
    if type(syn) == "table" and type(syn.request) == "function" then
        return syn.request
    end
    if type(http) == "table" and type(http.request) == "function" then
        return http.request
    end
    return nil
end

local function getWebhookUrl()
    local url = tostring(Config.get("wh_url") or "")
    url = string.gsub(url, "^%s+", "")
    url = string.gsub(url, "%s+$", "")
    if #url < 12 then
        return nil
    end
    if not (string.sub(url, 1, 8) == "https://" or string.sub(url, 1, 7) == "http://") then
        return nil
    end
    return url
end

local function getRarityLabel(itemDef)
    if type(itemDef) ~= "table" or itemDef.rarity == nil then
        return "Common"
    end
    return RARITY_LABELS[itemDef.rarity] or tostring(itemDef.rarity)
end

local function postEmbed(embed)
    local url = getWebhookUrl()
    local reqFn = getHttpRequestFn()
    if not url or not reqFn then
        return false, not url and "Missing or invalid Webhook URL" or "Executor HTTP request unavailable"
    end

    local okEnc, body = pcall(function()
        return HttpService:JSONEncode({
            username = "Genesis Hub - Warnetopia",
            embeds = { embed },
        })
    end)
    if not okEnc or type(body) ~= "string" then
        return false, "Failed to encode payload"
    end

    task.spawn(function()
        pcall(reqFn, {
            Url = url,
            Method = "POST",
            Headers = {
                ["Content-Type"] = "application/json",
            },
            Body = body,
        })
    end)
    return true
end

-- ================= PUBLIC API =================
local MAX_SENT_STOCK_KEYS = 200
local STOCK_KEY_TTL_SEC = 1800

local function pruneSentStockKeys(now)
    local count = 0
    local oldestKey = nil
    local oldestTs = math.huge
    for k, ts in pairs(sentStockKeys) do
        if type(ts) ~= "number" or (now - ts) > STOCK_KEY_TTL_SEC then
            sentStockKeys[k] = nil
        else
            count = count + 1
            if ts < oldestTs then
                oldestTs = ts
                oldestKey = k
            end
        end
    end
    while count >= MAX_SENT_STOCK_KEYS and oldestKey ~= nil do
        sentStockKeys[oldestKey] = nil
        count = count - 1
        oldestKey = nil
        oldestTs = math.huge
        for k, ts in pairs(sentStockKeys) do
            if ts < oldestTs then
                oldestTs = ts
                oldestKey = k
            end
        end
    end
end

function WebhookService.notifyStock(storeId, itemDef, qty, price, restockKey)
    if Config.get("wh_stock") ~= true then
        return false
    end
    local now = os.clock()
    local itemId = (type(itemDef) == "table" and itemDef.id) or "unknown"
    local dedupKey = tostring(restockKey or "0") .. ":" .. tostring(storeId) .. ":" .. tostring(itemId)
    local prevTs = sentStockKeys[dedupKey]
    if prevTs and (now - prevTs) <= STOCK_KEY_TTL_SEC then
        return false
    end
    pruneSentStockKeys(now)
    sentStockKeys[dedupKey] = now

    local itemName = (type(itemDef) == "table" and itemDef.name) or tostring(itemId)
    local rarityLabel = getRarityLabel(itemDef)
    return postEmbed({
        title = "Rare Stock Spotted",
        color = COLOR_PURPLE,
        fields = {
            { name = "Item", value = tostring(itemName), inline = true },
            { name = "Rarity", value = rarityLabel, inline = true },
            { name = "Store", value = tostring(storeId), inline = true },
            { name = "Qty", value = tostring(qty or 1), inline = true },
            { name = "Price", value = State.formatMoney(price or 0), inline = true },
            { name = "Cash", value = State.formatMoney(State.getMoney()), inline = true },
        },
        footer = { text = "Genesis Hub - Warnetopia" },
    })
end

function WebhookService.notifyBuy(storeId, itemDef, qty, price)
    if Config.get("wh_buy") ~= true then
        return false
    end
    local itemId = (type(itemDef) == "table" and itemDef.id) or "unknown"
    local itemName = (type(itemDef) == "table" and itemDef.name) or tostring(itemId)
    local rarityLabel = getRarityLabel(itemDef)
    return postEmbed({
        title = "Rare Store Purchase",
        color = COLOR_GOLD,
        fields = {
            { name = "Item", value = tostring(itemName), inline = true },
            { name = "Rarity", value = rarityLabel, inline = true },
            { name = "Store", value = tostring(storeId), inline = true },
            { name = "Qty", value = tostring(qty or 1), inline = true },
            { name = "Price", value = State.formatMoney(price or 0), inline = true },
            { name = "Remaining Cash", value = State.formatMoney(State.getMoney()), inline = true },
        },
        footer = { text = "Genesis Hub - Warnetopia" },
    })
end

function WebhookService.notifyByte(title, fields, dedupKey, color)
    if Config.get("wh_byte") ~= true then
        return false
    end
    if dedupKey ~= nil then
        local key = tostring(dedupKey)
        if sentByteKeys[key] then
            return false
        end
        sentByteKeys[key] = true
    end
    return postEmbed({
        title = tostring(title or "Professor Byte"),
        color = tonumber(color) or COLOR_PURPLE,
        fields = type(fields) == "table" and fields or {},
        footer = { text = "Genesis Hub - Warnetopia" },
    })
end

function WebhookService.notifySessionSummary(fields)
    return postEmbed({
        title = "Hourly Session Profit Report",
        color = COLOR_GOLD,
        fields = type(fields) == "table" and fields or {},
        footer = { text = "Genesis Hub - Warnetopia" },
    })
end

function WebhookService.sendSessionSummaryNow(fps)
    local fields = State.getSessionSummaryFields(fps)
    local ok, err = WebhookService.notifySessionSummary(fields)
    if ok then
        lastSummarySentAt = os.clock()
    end
    return ok, err
end

function WebhookService.stepSummary(fps)
    if Config.get("wh_summary") ~= true then
        return false
    end
    local now = os.clock()
    if lastSummarySentAt == 0 then
        lastSummarySentAt = now
        return false
    end
    local intervalSec = math.clamp(tonumber(Config.get("wh_summary_min")) or 60, 10, 360) * 60
    if (now - lastSummarySentAt) < intervalSec then
        return false
    end
    lastSummarySentAt = now
    local fields = State.getSessionSummaryFields(fps)
    return WebhookService.notifySessionSummary(fields)
end

function WebhookService.sendTest()
    return postEmbed({
        title = "Genesis Webhook Test",
        description = "Discord Webhook connection is active for Warnetopia.",
        color = COLOR_GOLD,
        fields = {
            { name = "Cash", value = State.formatMoney(State.getMoney()), inline = true },
            { name = "Level", value = tostring(State.getLevel()), inline = true },
        },
        footer = { text = "Genesis Hub - Warnetopia" },
    })
end

function WebhookService.destroy()
    sentStockKeys = {}
    sentByteKeys = {}
    lastSummarySentAt = 0
end

return WebhookService
