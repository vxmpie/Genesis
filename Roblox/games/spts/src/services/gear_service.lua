-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local GearService = {}

local LocalPlayer = Players.LocalPlayer
local lastInvCount = -1
local lastRollAt = 0
local lastEquipBestAt = 0
local rareDropCallback = nil

-- --- Helpers ---
local function countInventoryItems()
    local data = State.getClientData()
    local items = type(data) == "table" and data.Items or nil
    if type(items) ~= "table" then
        return 0
    end
    local count = 0
    for k, v in pairs(items) do
        if k ~= "Shard" and k ~= "Shards" and v ~= nil then
            count = count + 1
        end
    end
    return count
end

local function hideClaimPopupIfEnabled()
    if Config.get("pack_suppress_popup") ~= true then
        return
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local frame = sg and sg:FindFirstChild("Claim_Item_Frame")
    if frame and frame:IsA("GuiObject") and frame.Visible then
        pcall(function()
            frame.Visible = false
        end)
    end
end

function GearService.setRareDropCallback(fn)
    rareDropCallback = fn
end

-- --- Equipment Controls ---
function GearService.equipBestNow()
    local ok = State.fireRemote({ "InvRequest", "EquipBestEquipment_Request" })
    if ok then
        lastEquipBestAt = os.clock()
        Watcher.recordAction("GEAR", "Equipped best equipment")
    end
    return ok
end

function GearService.unequipAllNow()
    local ok = State.fireRemote({ "InvRequest", "UnequipAllEquipment_Request" })
    if ok then
        Watcher.recordAction("GEAR", "Unequipped all equipment")
    end
    return ok
end

function GearService.equipItem(uid)
    if not uid then
        return false
    end
    local ok = State.fireRemote({ "InvRequest", "Equip", { UID = uid } })
    if ok then
        Watcher.recordAction("GEAR", "Equipped item UID " .. tostring(uid))
    end
    return ok
end

-- --- Shard Packs & Shop ---
function GearService.rollPack(packId, count)
    local idNum = tonumber(packId) or 1
    local mult = tonumber(count) or 1
    if mult ~= 1 and mult ~= 3 and mult ~= 9 then
        mult = 1
    end
    local ok = State.fireRemote({
        "Craft_Request",
        {
            craftID = tostring(idNum),
            Type = "",
            MultipleRoll = mult,
        },
    })
    if ok then
        lastRollAt = os.clock()
        Watcher.recordAction("PACK", string.format("Rolled Pack #%d x%d", idNum, mult))
        task.delay(0.25, hideClaimPopupIfEnabled)
    end
    return ok
end

function GearService.buyShopItem(itemId)
    if not itemId or tostring(itemId) == "" then
        return false
    end
    local ok = State.fireRemote({ "ShopRequest", "BuyShard", { ItemID = tostring(itemId) } })
    if ok then
        Watcher.recordAction("SHOP", "Purchased Shop item " .. tostring(itemId))
    end
    return ok
end

-- --- Auto Step ---
function GearService.stepAuto()
    local now = os.clock()
    hideClaimPopupIfEnabled()

    local curInvCount = countInventoryItems()
    if lastInvCount >= 0 and curInvCount > lastInvCount then
        if type(rareDropCallback) == "function" then
            pcall(rareDropCallback, curInvCount - lastInvCount)
        end
        if Config.get("gear_auto_best") == true and (now - lastEquipBestAt) >= 3.0 then
            GearService.equipBestNow()
        end
    end
    lastInvCount = curInvCount

    if Config.get("pack_auto_roll") == true and (now - lastRollAt) >= 2.0 then
        local packId = tonumber(Config.get("pack_id")) or 1
        local rollCount = tonumber(Config.get("pack_roll_count")) or 1
        local reserve = tonumber(Config.get("pack_shard_reserve")) or 1000
        local shards = State.getStat("Shards")
        local packPrice = 0
        for _, p in ipairs(Registry.getPacks()) do
            if p.id == packId then
                packPrice = p.price
                break
            end
        end
        local totalCost = packPrice * rollCount
        if packPrice > 0 and (shards - totalCost) >= reserve then
            GearService.rollPack(packId, rollCount)
        end
    end
end

function GearService.destroy()
    rareDropCallback = nil
end

return GearService
