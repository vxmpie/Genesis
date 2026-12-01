-- ================= SERVICES =================
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

local UpgradeService = {}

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
local Content = safeRequire(DataFolder and DataFolder:FindFirstChild("Content"))
local GameConfig = safeRequire(Shared and Shared:FindFirstChild("GameConfig"))
local PlaceLogic = safeRequire(Shared and Shared:FindFirstChild("PlaceLogic"))

local function hasValue(list, target)
    if type(list) ~= "table" then
        return false
    end
    if list[target] == true then
        return true
    end
    for _, v in ipairs(list) do
        if v == target then
            return true
        end
    end
    return false
end

local function isFloorOpen(floorNum)
    if type(GameConfig) == "table" and type(GameConfig.floorOpen) == "function" then
        local ok, open = pcall(GameConfig.floorOpen, floorNum or 1)
        if ok then
            return open
        end
    end
    return true
end

local function stepRooms(snap, reserve)
    local zones = type(Content) == "table" and Content.ZONES or nil
    if type(zones) ~= "table" or type(snap.zones) ~= "table" then
        return
    end

    local level = State.getLevel()
    for _, zone in ipairs(zones) do
        if type(zone) == "table" and zone.id and not hasValue(snap.zones, zone.id) then
            local reqLevel = tonumber(zone.level) or 1
            local floorOk = isFloorOpen(zone.floor or 1)
            local needsOk = true
            if type(zone.needs) == "table" then
                for _, reqId in ipairs(zone.needs) do
                    if not hasValue(snap.zones, reqId) then
                        needsOk = false
                        break
                    end
                end
            end
            local adjOk = true
            if type(zone.adj) == "table" and #zone.adj > 0 then
                adjOk = false
                for _, adjId in ipairs(zone.adj) do
                    if hasValue(snap.zones, adjId) then
                        adjOk = true
                        break
                    end
                end
            end

            local price = tonumber(zone.price) or tonumber(zone.cost) or 0
            if level >= reqLevel and floorOk and needsOk and adjOk and State.canAfford(price, reserve) then
                if State.send("buyRoom", { zone = zone.id }, 2) then
                    State.setDoing("Bought room " .. tostring(zone.name or zone.id))
                    return
                end
            end
        end
    end
end

local function stepInternet(snap, reserve)
    local plans = type(Content) == "table" and Content.INTERNET_PLANS or nil
    if type(plans) ~= "table" then
        return
    end

    local currentId = snap.internet or snap.plan
    local currentCap = 0
    for _, plan in ipairs(plans) do
        if type(plan) == "table" and plan.id == currentId then
            currentCap = tonumber(plan.cap) or 0
            break
        end
    end

    local level = State.getLevel()
    for _, plan in ipairs(plans) do
        if type(plan) == "table" and plan.id and plan.id ~= currentId then
            local cap = tonumber(plan.cap) or 0
            local reqLevel = tonumber(plan.level) or 1
            local installCost = tonumber(plan.install) or tonumber(plan.cost) or 0
            if cap > currentCap and level >= reqLevel and isFloorOpen(plan.floor or 1) then
                if State.canAfford(installCost, reserve) then
                    if State.send("plan", { id = plan.id }, 2) then
                        State.setDoing("Upgraded internet to " .. tostring(plan.name or plan.id))
                        return
                    end
                end
            end
        end
    end
end

local function stepLicenses(snap, reserve)
    local games = type(Content) == "table" and Content.GAMES or nil
    if type(games) ~= "table" then
        return
    end

    local owned = snap.licenses or {}
    local level = State.getLevel()
    for _, lic in ipairs(games) do
        if type(lic) == "table" and lic.id and not lic.free and not hasValue(owned, lic.id) then
            local reqLevel = tonumber(lic.level) or 1
            local price = tonumber(lic.price) or tonumber(lic.cost) or 0
            if level >= reqLevel and State.canAfford(price, reserve) then
                if State.send("license", { id = lic.id }, 2) then
                    State.setDoing("Bought license " .. tostring(lic.name or lic.id))
                    return
                end
            end
        end
    end
end

local function stepStaff(snap, reserve)
    local staffRoles = type(Content) == "table" and Content.STAFF_ROLES or nil
    if type(staffRoles) ~= "table" then
        return
    end

    local hiredList = type(snap.staff) == "table" and snap.staff or {}
    local level = State.getLevel()

    for _, roleDef in ipairs(staffRoles) do
        if type(roleDef) == "table" and roleDef.id then
            local hiredCount = 0
            for _, member in ipairs(hiredList) do
                if type(member) == "table" and member.role == roleDef.id then
                    hiredCount = hiredCount + 1
                end
            end

            local slots = { { level = roleDef.level or 1 } }
            if type(Content.staffSlots) == "function" then
                local ok, computed = pcall(Content.staffSlots, roleDef, isFloorOpen)
                if ok and type(computed) == "table" then
                    slots = computed
                end
            end

            local nextSlot = slots[hiredCount + 1]
            if type(nextSlot) == "table" then
                local reqLevel = tonumber(nextSlot.level) or 1
                local zoneOk = (not nextSlot.zone) or hasValue(snap.zones, nextSlot.zone)
                local hireCost = tonumber(roleDef.hireCost) or 0
                if level >= reqLevel and zoneOk and State.canAfford(hireCost, reserve) then
                    if State.send("hire", { role = roleDef.id }, 3) then
                        State.setDoing("Hired " .. tostring(roleDef.name or roleDef.id))
                        return
                    end
                end
            end
        end
    end
end

local function stepKitchen(snap, reserve)
    if type(Catalog) ~= "table" or type(Catalog.ITEMS) ~= "table" then
        return
    end
    local foods = type(Content) == "table" and Content.FOODS or {}
    local hasApplianceById = {}
    if type(snap.menu) == "table" then
        for _, menuEntry in ipairs(snap.menu) do
            if type(menuEntry) == "table" and menuEntry.hasAppliance then
                local f = foods[menuEntry.id]
                if type(f) == "table" and f.appliance then
                    hasApplianceById[f.appliance] = true
                end
            end
        end
    end

    local inv = type(snap.inventory) == "table" and snap.inventory or {}
    local level = State.getLevel()
    for _, item in ipairs(Catalog.ITEMS) do
        if type(item) == "table" and item.cat == "cafe" and item.place ~= "fixed" and item.place ~= "stock" then
            if not item.secret and not item.retired and not item.vip and not (item.plus and not snap.plus) then
                local alreadyOwned = hasApplianceById[item.id] or ((tonumber(inv[item.id]) or 0) > 0)
                local reqLevel = tonumber(item.level) or 1
                local price = tonumber(item.price) or 0
                if not alreadyOwned and level >= reqLevel and State.canAfford(price, reserve) then
                    if State.send("buy", { id = item.id }, 1.5) then
                        State.setDoing("Bought kitchen " .. tostring(item.name or item.id))
                        return
                    end
                end
            end
        end
    end
end

local function stepFoodStock(snap, reserve, buyAllLow)
    if type(Catalog) ~= "table" or type(Catalog.ITEMS) ~= "table" then
        return 0
    end

    local level = State.getLevel()
    local minStock = math.max(1, tonumber(Config.get("u_stock_min")) or 5)
    local stockMap = type(snap.stock) == "table" and snap.stock or {}

    local hasFoodAppliance = {}
    if type(snap.menu) == "table" then
        for _, menuEntry in ipairs(snap.menu) do
            if type(menuEntry) == "table" and menuEntry.id and menuEntry.hasAppliance then
                hasFoodAppliance[menuEntry.id] = true
            end
        end
    end

    local bought = 0
    local runningSpend = 0
    for _, item in ipairs(Catalog.ITEMS) do
        if type(item) == "table" and item.place == "stock" and item.food then
            local foodId = item.food
            local available = hasFoodAppliance[foodId] or (stockMap[foodId] ~= nil)
            if available then
                local curStock = tonumber(stockMap[foodId]) or 0
                if curStock < minStock then
                    local reqLevel = tonumber(item.level) or 1
                    local price = tonumber(item.price) or 0
                    if level >= reqLevel and State.canAfford(runningSpend + price, reserve) then
                        if State.send("buy", { id = item.id }, buyAllLow and 0.10 or 0.50) then
                            runningSpend = runningSpend + price
                            bought = bought + 1
                            State.setDoing(string.format("Restocked %s (%d/%d)", tostring(item.name or foodId), curStock, minStock))
                            if not buyAllLow then
                                return bought
                            end
                        end
                    end
                end
            end
        end
    end
    return bought
end

function UpgradeService.restockFoodNow()
    local snap = State.snap
    if type(snap) ~= "table" then
        return 0
    end
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    return stepFoodStock(snap, reserve, true)
end

local function buildWorldState(snap)
    local owned = {}
    if type(snap.zones) == "table" then
        for _, zoneId in ipairs(snap.zones) do
            owned[zoneId] = true
        end
    end

    local lotFolder = Movement.getMyLotFolder()
    local objectsFolder = (lotFolder and lotFolder:FindFirstChild("Objects"))
        or Workspace:FindFirstChild("Objects")
        or Workspace:FindFirstChild("CafeObjects")
        or Workspace:FindFirstChild("Props")
    local objects = {}
    if objectsFolder and type(PlaceLogic.records) == "function" then
        local ok, recs = pcall(PlaceLogic.records, objectsFolder)
        if ok and type(recs) == "table" then
            objects = recs
        end
    end

    return {
        owned = owned,
        objects = objects,
    }
end

local function stepBuild(snap)
    if type(PlaceLogic) ~= "table" or type(Catalog) ~= "table" or type(Catalog.BY_ID) ~= "table" then
        return
    end
    local inv = snap.inventory
    if type(inv) ~= "table" then
        return
    end

    local world = buildWorldState(snap)
    for itemId, count in pairs(inv) do
        if type(count) == "number" and count > 0 then
            local itemDef = Catalog.BY_ID[itemId]
            if type(itemDef) == "table" and itemDef.place == "floor" and not itemDef.home and type(PlaceLogic.validate) == "function" then
                for x = 1, 19, 2 do
                    for z = 1, 12, 2 do
                        local pose = { x = x, z = z, r = 0 }
                        local ok, valid = pcall(PlaceLogic.validate, itemId, pose, world)
                        if ok and valid then
                            if State.send("place", { item = itemId, pose = pose }, 3) then
                                State.setDoing("Placed " .. tostring(itemDef.name or itemId))
                                return
                            end
                        end
                    end
                end
            end
        end
    end
end

function UpgradeService.step()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)

    if Config.get("u_rooms") then
        stepRooms(snap, reserve)
    end
    if Config.get("u_net") then
        stepInternet(snap, reserve)
    end
    if Config.get("u_games") then
        stepLicenses(snap, reserve)
    end
    if Config.get("u_staff") then
        stepStaff(snap, reserve)
    end
    if Config.get("u_kitchen") then
        stepKitchen(snap, reserve)
    end
    if Config.get("u_stock") then
        stepFoodStock(snap, reserve)
    end
    if Config.get("u_build") then
        stepBuild(snap)
    end
end

function UpgradeService.destroy()
end

return UpgradeService
