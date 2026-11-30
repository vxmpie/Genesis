-- ================= SERVICES =================
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ================= MODULE =================
local Config = require("config")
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
local GameConfig = safeRequire(Shared and Shared:FindFirstChild("GameConfig"))
local PlaceLogic = safeRequire(Shared and Shared:FindFirstChild("PlaceLogic"))

local function stepRooms(snap, keep)
    if type(snap.zones) ~= "table" or type(GameConfig) ~= "table" then
        return
    end
    local zones = GameConfig.ZONES or GameConfig.ROOMS
    if type(zones) ~= "table" then
        return
    end
    for _, zone in ipairs(zones) do
        local id = type(zone) == "table" and zone.id or nil
        local cost = type(zone) == "table" and (zone.cost or zone.price) or 0
        if id and not snap.zones[id] and State.canAfford(cost, keep) then
            if State.send("buyRoom", { zone = id }, 2) then
                return
            end
        end
    end
end

local function stepInternet(snap, keep)
    if type(GameConfig) ~= "table" then
        return
    end
    local plans = GameConfig.PLANS or GameConfig.INTERNET
    if type(plans) ~= "table" then
        return
    end
    local currentPlan = snap.plan
    for _, plan in ipairs(plans) do
        if type(plan) == "table" and plan.id and plan.id ~= currentPlan then
            local cost = plan.cost or plan.price or 0
            if State.canAfford(cost, keep) then
                if State.send("plan", { id = plan.id }, 2) then
                    return
                end
            end
        end
    end
end

local function stepLicenses(snap, keep)
    if type(GameConfig) ~= "table" then
        return
    end
    local licenses = GameConfig.LICENSES or GameConfig.GAMES
    if type(licenses) ~= "table" then
        return
    end
    local owned = snap.licenses or {}
    for _, lic in ipairs(licenses) do
        if type(lic) == "table" and lic.id and not owned[lic.id] then
            local cost = lic.cost or lic.price or 0
            if State.canAfford(cost, keep) then
                if State.send("license", { id = lic.id }, 2) then
                    return
                end
            end
        end
    end
end

local function stepStaff(snap, keep)
    if type(GameConfig) ~= "table" then
        return
    end
    local staffList = GameConfig.STAFF
    if type(staffList) ~= "table" then
        return
    end
    local hired = snap.staff or {}
    for _, member in ipairs(staffList) do
        if type(member) == "table" and member.id and not hired[member.id] then
            local cost = member.hireCost or member.cost or 0
            if State.canAfford(cost, keep) then
                if State.send("hire", { role = member.id }, 3) then
                    return
                end
            end
        end
    end
end

local function stepShops(snap, keep)
    local shops = snap.shops
    if type(shops) ~= "table" or type(shops.shelves) ~= "table" then
        return
    end
    local wantStock = Config.get("u_stock")
    local wantKitchen = Config.get("u_kitchen")
    if not wantStock and not wantKitchen then
        return
    end

    for storeId, shelf in pairs(shops.shelves) do
        local isKitchen = (storeId == "kitchen")
        local isMinimart = (storeId == "minimart")
        local allowed = (wantStock and (isMinimart or storeId == "computer" or storeId == "furniture"))
            or (wantKitchen and isKitchen)

        if allowed and type(shelf) == "table" then
            for _, offer in ipairs(shelf) do
                if type(offer) == "table" and offer.id and (offer.stock == nil or offer.stock > 0) then
                    local cost = offer.price or offer.cost or 0
                    if State.canAfford(cost, keep) then
                        if State.send("storeBuy", { store = storeId, item = offer.id }, 1.2) then
                            return
                        end
                    end
                end
            end
        end
    end
end

local function stepBuild(snap)
    if type(PlaceLogic) ~= "table" or type(Catalog) ~= "table" then
        return
    end
    local inv = snap.inventory
    if type(inv) ~= "table" then
        return
    end

    for itemId, count in pairs(inv) do
        if type(count) == "number" and count > 0 then
            local itemDef = Catalog[itemId]
            if type(itemDef) == "table" and PlaceLogic.floor then
                for x = -20, 20, 4 do
                    for z = -20, 20, 4 do
                        local pose = { x = x, y = 0, z = z, r = 0 }
                        local ok, valid = pcall(PlaceLogic.validate, snap, itemId, pose)
                        if ok and valid then
                            if State.send("place", { item = itemId, pose = pose }, 3) then
                                return
                            end
                        end
                    end
                end
            end
        end
    end
end

local function stepTown(snap)
    local life = snap.life
    if type(life) ~= "table" then
        return
    end

    if Config.get("t_cards") and type(life.cards) == "table" then
        for _, card in ipairs(life.cards) do
            local id = type(card) == "table" and (card.id or card.card) or card
            if id ~= nil and State.send("card", { id = id }, 2) then
                return
            end
        end
    end

    if Config.get("t_gifts") and type(life.gifts) == "table" then
        for _, gift in ipairs(life.gifts) do
            local id = type(gift) == "table" and gift.id or gift
            if id ~= nil and State.send("gift", { id = id }, 2) then
                return
            end
        end
    end

    if Config.get("t_cat") and life.cat then
        State.send("catchCat", {}, 3)
    end
end

function UpgradeService.step()
    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    local keep = Config.get("u_keep") or 0

    if Config.get("u_rooms") then
        stepRooms(snap, keep)
    end
    if Config.get("u_net") then
        stepInternet(snap, keep)
    end
    if Config.get("u_games") then
        stepLicenses(snap, keep)
    end
    if Config.get("u_staff") then
        stepStaff(snap, keep)
    end
    if Config.get("u_stock") or Config.get("u_kitchen") then
        stepShops(snap, keep)
    end
    if Config.get("u_build") then
        stepBuild(snap)
    end
    if Config.get("t_cards") or Config.get("t_gifts") or Config.get("t_cat") then
        stepTown(snap)
    end
end

function UpgradeService.destroy()
end

return UpgradeService
