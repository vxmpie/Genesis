-- --- Modules ---
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local STAT_CODES = { "FS", "BT", "PP", "MS", "JF" }

-- --- Module ---
local UpgradeService = {}

local lastUpgradeAt = 0

-- --- Inspection ---
function UpgradeService.getUpgradeInfo(statCode)
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 0, 0
    end
    local priceKey = "Next_" .. statCode .. "Multiplier_Price"
    local multiKey = "Next_" .. statCode .. "_Multi"
    local price = tonumber(data[priceKey]) or 0
    local nextMulti = tonumber(data[multiKey]) or 0
    return price, nextMulti
end

-- --- Manual & Auto Execution ---
function UpgradeService.upgradeStat(statCode)
    local price = UpgradeService.getUpgradeInfo(statCode)
    local tokens = State.getStat("Tokens")
    if price <= 0 or tokens < price then
        return false, "Insufficient tokens"
    end
    local ok = State.fireRemote({ "StatMultiplier", statCode })
    if ok then
        Watcher.recordAction("UPGRADE", string.format("Upgraded %s multiplier (%s Tokens)", statCode, State.formatNumber(price)))
    end
    return ok
end

function UpgradeService.upgradeAllAffordable()
    local reserve = tonumber(Config.get("up_token_reserve")) or 0
    local bought = 0
    for _ = 1, 10 do
        local tokens = State.getStat("Tokens")
        local bestStat = nil
        local bestPrice = math.huge
        for _, code in ipairs(STAT_CODES) do
            local price = UpgradeService.getUpgradeInfo(code)
            if price > 0 and (tokens - price) >= reserve and price < bestPrice then
                bestPrice = price
                bestStat = code
            end
        end
        if not bestStat then
            break
        end
        if UpgradeService.upgradeStat(bestStat) then
            bought = bought + 1
            task.wait(0.12)
        else
            break
        end
    end
    return bought
end

function UpgradeService.stepAuto()
    if Config.get("up_auto_multi") ~= true then
        return
    end
    local now = os.clock()
    if (now - lastUpgradeAt) < 1.2 then
        return
    end
    local enabledMap = Config.get("up_multi_stats")
    if type(enabledMap) ~= "table" then
        return
    end
    local tokens = State.getStat("Tokens")
    local reserve = tonumber(Config.get("up_token_reserve")) or 0
    local bestStat = nil
    local bestPrice = math.huge

    for _, code in ipairs(STAT_CODES) do
        if enabledMap[code] == true then
            local price = UpgradeService.getUpgradeInfo(code)
            if price > 0 and (tokens - price) >= reserve and price < bestPrice then
                bestPrice = price
                bestStat = code
            end
        end
    end

    if bestStat then
        lastUpgradeAt = now
        UpgradeService.upgradeStat(bestStat)
    end
end

function UpgradeService.destroy()
end

return UpgradeService
