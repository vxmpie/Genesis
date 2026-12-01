-- ================= MODULE =================
local Config = require("config")
local State = require("state")

local TownService = {}
local collectCooldowns = {}

local function hasLostCat(life)
    if life.cat == true or type(life.cat) == "table" then
        return true
    end
    if type(life.active) == "table" and life.active.type == "cat" and life.active.stage == "find" then
        return true
    end
    return false
end

function TownService.getSummaryText()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.life) ~= "table" then
        return "Hidden Gifts: 0\nRare Cards: 0\nLost Cat: None"
    end

    local life = snap.life
    local giftCount = type(life.gifts) == "table" and #life.gifts or 0
    local cardCount = type(life.cardsOut) == "table" and #life.cardsOut or 0
    local catState = hasLostCat(life) and "Spawned" or "None"

    return string.format(
        "Hidden Gifts: %d\nRare Cards: %d\nLost Cat: %s",
        giftCount,
        cardCount,
        catState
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
end

function TownService.destroy()
    collectCooldowns = {}
end

return TownService
