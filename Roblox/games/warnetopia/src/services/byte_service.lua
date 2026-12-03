-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

local ByteService = {}
local notifier = nil
local slotBackoff = {}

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
local GameConfig = safeRequire(Shared and Shared:FindFirstChild("GameConfig"))

local MK_BY_ID = {}
if type(CatalogMahakarya) == "table" then
    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" and entry.id then
            MK_BY_ID[entry.id] = entry
        end
    end
end

local function formatDuration(sec)
    local s = math.max(0, math.floor(tonumber(sec) or 0))
    local h = s // 3600
    local m = (s % 3600) // 60
    local r = s % 60
    if h > 0 then
        return string.format("%dh %02dm", h, m)
    end
    return string.format("%02d:%02d", m, r)
end

local function getItemName(itemId)
    if type(Catalog) == "table" and type(Catalog.BY_ID) == "table" and Catalog.BY_ID[itemId] then
        return tostring(Catalog.BY_ID[itemId].name or itemId)
    end
    if MK_BY_ID[itemId] then
        return tostring(MK_BY_ID[itemId].name or itemId)
    end
    return tostring(itemId)
end

-- ================= PRESENCE & TRAVEL =================
local function isBytePresent(snap, now)
    local byte = type(snap) == "table" and type(snap.byte) == "table" and snap.byte or nil
    if byte and byte.here == true then
        local byteEnds = ReplicatedStorage:GetAttribute("ByteEnds")
        if type(byteEnds) == "number" and byteEnds > now then
            return true, byteEnds - now
        end
        local summonLeft = tonumber(byte.summonLeft) or 0
        if summonLeft > 0 then
            return true, summonLeft
        end
        if type(GameConfig) == "table" and type(GameConfig.byteWindow) == "function" then
            local ok, startTs, endTs = pcall(GameConfig.byteWindow, now)
            if ok and type(startTs) == "number" and type(endTs) == "number" and now >= startTs and now < endTs then
                return true, endTs - now
            end
        end
        return true, 0
    end

    if byte and type(byte.next) == "number" and byte.next > now then
        return false, byte.next - now
    end
    if type(GameConfig) == "table" and type(GameConfig.byteWindow) == "function" then
        local ok, startTs = pcall(GameConfig.byteWindow, now)
        if ok and type(startTs) == "number" and startTs > now then
            return false, startTs - now
        end
    end
    return false, 0
end

local function getInstancePos(inst)
    if not inst then
        return nil
    end
    if inst:IsA("BasePart") then
        return inst.Position
    end
    if inst:IsA("Model") then
        if inst.PrimaryPart then
            return inst.PrimaryPart.Position
        end
        local ok, pivot = pcall(function()
            return inst:GetPivot()
        end)
        if ok and typeof(pivot) == "CFrame" then
            return pivot.Position
        end
        local part = inst:FindFirstChildWhichIsA("BasePart", true)
        if part then
            return part.Position
        end
    end
    return nil
end

local function findProfessorBytePos()
    local npc = Workspace:FindFirstChild("ProfessorByte")
    if not npc then
        local map = Workspace:FindFirstChild("Map")
        local town = map and map:FindFirstChild("Town")
        npc = town and town:FindFirstChild("ProfessorByte")
    end
    return getInstancePos(npc)
end

local function getPlayerPos()
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    return root and root.Position or nil
end

local function travelToProfessorByte()
    local pos = findProfessorBytePos()
    if not pos then
        return false, false
    end
    local playerPos = getPlayerPos()
    if playerPos and (playerPos - pos).Magnitude <= 12 then
        return true, false
    end
    local reached = Movement.goTo(pos, Config.get("m_town"), 8, 25)
    return reached == true, true
end

local function waitForOrderState(expectOrder, timeoutSec)
    local deadline = os.clock() + (tonumber(timeoutSec) or 2.0)
    while os.clock() < deadline do
        if (not State.running) or State.paused then
            return false
        end
        local snap = State.snap
        local order = (type(snap) == "table" and type(snap.byte) == "table") and snap.byte.order or nil
        if (order ~= nil) == expectOrder then
            return true
        end
        task.wait(0.1)
    end
    local snap = State.snap
    local order = (type(snap) == "table" and type(snap.byte) == "table") and snap.byte.order or nil
    return (order ~= nil) == expectOrder
end

local function evaluateOffer(snap, byte, slot, itemId, reserve)
    local mk = MK_BY_ID[itemId]
    if type(mk) ~= "table" then
        return false, "Unknown"
    end
    if type(byte.used) == "table" and byte.used[tostring(slot)] == true then
        return false, "Crafted"
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    if type(mahakarya) ~= "table" then
        return false, "No Config"
    end

    local reqQty = (type(mahakarya.qty) == "table" and tonumber(mahakarya.qty[mk.diff])) or 1
    local fee = (type(mahakarya.fee) == "table" and tonumber(mahakarya.fee[mk.diff])) or 0
    local inv = type(snap.inventory) == "table" and snap.inventory or {}

    local missing = {}
    if type(mk.recipe) == "table" then
        for _, ingId in ipairs(mk.recipe) do
            local have = tonumber(inv[ingId]) or 0
            if have < reqQty then
                table.insert(missing, string.format("%s %d/%d", getItemName(ingId), have, reqQty))
            end
        end
    end

    if #missing > 0 then
        return false, "Need " .. table.concat(missing, ", "), fee, mk
    end
    if not State.canAfford(fee, reserve) then
        return false, "Fee " .. State.formatMoney(fee), fee, mk
    end
    return true, "Ready (" .. State.formatMoney(fee) .. ")", fee, mk
end

function ByteService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

function ByteService.claimNow()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end
    local order = snap.byte.order
    if type(order) ~= "table" or order.t1 == nil then
        return false
    end
    local now = Workspace:GetServerTimeNow()
    if now < (tonumber(order.t1) or 0) then
        return false
    end

    local inRange = travelToProfessorByte()
    if not inRange then
        return false
    end

    local curSnap = State.snap
    if type(curSnap) ~= "table" or type(curSnap.byte) ~= "table" or curSnap.byte.here ~= true or type(curSnap.byte.order) ~= "table" then
        return false
    end

    local confirmed = false
    if State.send("byteClaim", {}, 1.5) then
        confirmed = waitForOrderState(false, 2.0)
        if confirmed then
            local itemName = getItemName(order.item)
            State.setDoing("Claimed Mahakarya: " .. itemName)
            if notifier then
                pcall(notifier, "Professor Byte", "Claimed " .. itemName, 4, "sparkles")
            end
        end
    end

    return confirmed
end

function ByteService.craftAvailable()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end

    local byte = snap.byte
    if byte.order ~= nil then
        return false
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
    if State.getLevel() < minLevel then
        return false
    end

    local nowClock = os.clock()
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    for slot, itemId in ipairs(byte.offers or {}) do
        local backoffUntil = slotBackoff[slot]
        if not (backoffUntil and nowClock < backoffUntil) then
            local ok, _, fee, mk = evaluateOffer(snap, byte, slot, itemId, reserve)
            if ok and mk then
                local inRange, traveled = travelToProfessorByte()
                if not inRange then
                    return false
                end

                local curSnap = State.snap
                if type(curSnap) ~= "table" or type(curSnap.byte) ~= "table" or curSnap.byte.here ~= true or curSnap.byte.order ~= nil then
                    return false
                end

                local confirmed = false
                if State.send("byteCraft", { slot = slot, id = itemId }, 1.5) then
                    confirmed = waitForOrderState(true, 2.0)
                    if confirmed then
                        slotBackoff[slot] = nil
                        local itemName = tostring(mk.name or itemId)
                        State.setDoing(string.format("Crafting %s (%s)", itemName, State.formatMoney(fee)))
                        if notifier then
                            pcall(notifier, "Professor Byte", "Started craft: " .. itemName, 4, "wrench")
                        end
                    else
                        slotBackoff[slot] = os.clock() + 10
                    end
                end

                return confirmed
            end
        end
    end
    return false
end

function ByteService.resumeSummon()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" then
        return false
    end
    local byte = snap.byte
    local queued = tonumber(byte.summon) or 0
    local left = tonumber(byte.summonLeft) or 0
    local now = Workspace:GetServerTimeNow()
    local present = isBytePresent(snap, now)

    if queued > 0 and left <= 0 and not byte.summonOn and not present then
        if State.send("byteSummonResume", {}, 5.0) then
            State.setDoing("Resumed Professor Byte summon")
            return true
        end
    end
    return false
end

function ByteService.getSummaryText()
    local snap = State.snap
    if type(snap) ~= "table" then
        return "Waiting for snapshot..."
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
    local now = Workspace:GetServerTimeNow()
    local present, delta = isBytePresent(snap, now)
    local presenceLine
    if present then
        presenceLine = delta > 0
            and ("Professor Byte: Present (" .. formatDuration(delta) .. " left)")
            or "Professor Byte: Present"
    else
        presenceLine = delta > 0
            and ("Professor Byte: Away (Next in " .. formatDuration(delta) .. ")")
            or "Professor Byte: Away"
    end

    local lines = { presenceLine }
    if State.getLevel() < minLevel then
        table.insert(lines, string.format("Unlocks at Level %d", minLevel))
        return table.concat(lines, "\n")
    end

    local byte = type(snap.byte) == "table" and snap.byte or nil
    if not byte then
        table.insert(lines, "Byte Data: Unavailable")
        return table.concat(lines, "\n")
    end

    if type(byte.order) == "table" then
        local orderName = getItemName(byte.order.item)
        local rem = (tonumber(byte.order.t1) or 0) - now
        if rem <= 0 then
            table.insert(lines, "Order: READY -> " .. orderName)
        else
            table.insert(lines, string.format("Order: %s (%s)", orderName, formatDuration(rem)))
        end
    else
        table.insert(lines, "Order: Idle")
    end

    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local offers = byte.offers or {}
    if #offers == 0 then
        table.insert(lines, "Offers: None")
    else
        for slot, itemId in ipairs(offers) do
            local _, statusStr, _, mk = evaluateOffer(snap, byte, slot, itemId, reserve)
            local name = (mk and mk.name) or getItemName(itemId)
            table.insert(lines, string.format("[%d] %s: %s", slot, tostring(name), statusStr))
        end
    end

    return table.concat(lines, "\n")
end

function ByteService.hasPendingWork()
    if State.paused then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end
    local byte = snap.byte
    local now = Workspace:GetServerTimeNow()

    if Config.get("b_claim") and type(byte.order) == "table" and byte.order.t1 ~= nil then
        if now >= (tonumber(byte.order.t1) or 0) then
            return true
        end
    end

    if Config.get("b_craft") and byte.order == nil then
        local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
        local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
        if State.getLevel() >= minLevel then
            local nowClock = os.clock()
            local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
            for slot, itemId in ipairs(byte.offers or {}) do
                local backoffUntil = slotBackoff[slot]
                if not (backoffUntil and nowClock < backoffUntil) then
                    local ok = evaluateOffer(snap, byte, slot, itemId, reserve)
                    if ok then
                        return true
                    end
                end
            end
        end
    end

    return false
end

function ByteService.step()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" then
        return
    end

    if Config.get("b_claim") and ByteService.claimNow() then
        return
    end
    if Config.get("b_resume") and ByteService.resumeSummon() then
        return
    end
    if Config.get("b_craft") then
        ByteService.craftAvailable()
    end
end

function ByteService.destroy()
    notifier = nil
    slotBackoff = {}
end

return ByteService
