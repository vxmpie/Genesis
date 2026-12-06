-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

-- ================= CUSTOMER SERVICE =================
local CustomerService = {}
local LocalPlayer = Players.LocalPlayer
local carriedFood = nil
local carriedAt = 0
local cachedWorldScale = nil

local function getWorldScale()
    if cachedWorldScale ~= nil then
        return cachedWorldScale
    end
    local scale = 1
    local shared = ReplicatedStorage:FindFirstChild("Shared")
    local cfgInst = shared and shared:FindFirstChild("Config")
    if cfgInst then
        local ok, cfgMod = pcall(require, cfgInst)
        if ok and type(cfgMod) == "table" and tonumber(cfgMod.S) then
            scale = tonumber(cfgMod.S)
        end
    end
    cachedWorldScale = scale
    return scale
end

local function syncCustomerRootFromAt(person)
    if not person or not person:IsA("Model") then
        return
    end
    local atStr = person:GetAttribute("At")
    if type(atStr) ~= "string" or #atStr == 0 then
        return
    end
    local xs, ys, zs = string.match(atStr, "([%-%d%.]+),([%-%d%.]+),([%-%d%.]+)")
    local x, y, z = tonumber(xs), tonumber(ys), tonumber(zs)
    if not (x and y and z) then
        return
    end
    local root = person:FindFirstChild("Root") or person.PrimaryPart
    if not root or not root:IsA("BasePart") then
        return
    end
    local targetPos = Vector3.new(x, y + 0.9 * getWorldScale(), z)
    if (root.Position - targetPos).Magnitude > 4 then
        pcall(function()
            root.CFrame = CFrame.new(targetPos)
        end)
    end
end

local FOOD_TO_APPLIANCE = {
    snack = "snack_rack",
    noodle = "stove",
    rice = "stove",
    coffee = "coffee_machine",
    tea = "fridge",
    soda = "fridge",
}

local function loadDynamicAppliances()
    local shared = ReplicatedStorage:FindFirstChild("Shared")
    local dataFolder = shared and shared:FindFirstChild("Data")
    local catalogInst = dataFolder and dataFolder:FindFirstChild("Catalog")
    if not catalogInst then
        return
    end
    local ok, catalog = pcall(require, catalogInst)
    if not ok or type(catalog) ~= "table" or type(catalog.ITEMS) ~= "table" then
        return
    end
    for _, item in ipairs(catalog.ITEMS) do
        if type(item) == "table" and type(item.id) == "string" and item.makes ~= nil then
            if type(item.makes) == "string" then
                FOOD_TO_APPLIANCE[item.makes] = item.id
            elseif type(item.makes) == "table" then
                for k, v in pairs(item.makes) do
                    if type(v) == "string" then
                        FOOD_TO_APPLIANCE[v] = item.id
                    elseif type(k) == "string" and v == true then
                        FOOD_TO_APPLIANCE[k] = item.id
                    end
                end
            end
        end
    end
end

loadDynamicAppliances()

local FOOD_KEYWORDS = {
    snack = { "snack" },
    noodle = { "mie", "noodle" },
    rice = { "nasi", "rice" },
    coffee = { "kopi", "coffee" },
    tea = { "teh", "tea" },
    soda = { "soda" },
}

local function matchesAny(text, keywords)
    if type(text) ~= "string" or #text == 0 then
        return false
    end
    local lower = string.lower(text)
    for _, kw in ipairs(keywords) do
        if string.find(lower, kw, 1, true) then
            return true
        end
    end
    return false
end

local function handleAssignData(assignData)
    if State.paused or not Config.get("f_serve") then
        return
    end
    if type(assignData) ~= "table" or assignData.id == nil then
        return
    end
    if type(assignData.options) == "table" and #assignData.options > 0 then
        if State.send("assign", { id = assignData.id, desk = "auto" }, 0.15) then
            State.lastAssign = nil
            task.defer(State.dismissAssignModal)
            State.setDoing("Checked in " .. tostring(assignData.name or "customer"))
        end
    end
end

-- ================= FOOD ORDER STATE MACHINE =================
local function isHoldingFood(foodId)
    local keywords = FOOD_KEYWORDS[foodId] or { tostring(foodId) }

    if LocalPlayer then
        for _, attrName in ipairs({ "Holding", "HeldFood", "Food", "Carry", "Tray" }) do
            local attr = LocalPlayer:GetAttribute(attrName)
            if type(attr) == "string" and (string.lower(attr) == string.lower(foodId) or matchesAny(attr, keywords)) then
                return true
            end
        end
    end

    local char = LocalPlayer and LocalPlayer.Character
    if char then
        for _, child in ipairs(char:GetChildren()) do
            if child:IsA("Tool") and matchesAny(child.Name, keywords) then
                return true
            end
        end
        local holdAttr = char:GetAttribute("Holding") or char:GetAttribute("Food") or char:GetAttribute("Carry")
        if type(holdAttr) == "string" and (string.lower(holdAttr) == string.lower(foodId) or matchesAny(holdAttr, keywords)) then
            return true
        end
    end

    if carriedFood == foodId and (os.clock() - carriedAt) < 15 then
        return true
    end
    return false
end

local function findDeliverPromptForCustomer(lotFolder, customerName)
    local people = lotFolder:FindFirstChild("People")
    local person = people and people:FindFirstChild(tostring(customerName))
    if not person then
        return nil
    end

    local rootPart = person:FindFirstChild("Root")
    if rootPart then
        for _, child in ipairs(rootPart:GetChildren()) do
            if child:IsA("ProximityPrompt") and child.Enabled then
                local actionLower = string.lower(child.ActionText or "")
                if string.find(actionLower, "antar", 1, true) or string.find(actionLower, "deliver", 1, true) then
                    return child
                end
            end
        end
    end

    for _, desc in ipairs(person:GetDescendants()) do
        if desc:IsA("ProximityPrompt") and desc.Enabled then
            local actionLower = string.lower(desc.ActionText or "")
            if string.find(actionLower, "antar", 1, true) or string.find(actionLower, "deliver", 1, true) then
                return desc
            end
        end
    end

    return nil
end

local function isOrderStillPresent(order)
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.orders) ~= "table" then
        return false
    end
    for _, cur in ipairs(snap.orders) do
        if type(cur) == "table" and cur.name == order.name and cur.food == order.food then
            if order.num == nil or cur.num == order.num then
                return true
            end
        end
    end
    return false
end

local function findAppliancePrompts(lotFolder, foodId)
    local objects = lotFolder:FindFirstChild("Objects")
    if not objects then
        return nil, nil, false
    end

    local applianceName = FOOD_TO_APPLIANCE[foodId]
    if not applianceName then
        return nil, nil, false
    end

    local keywords = FOOD_KEYWORDS[foodId] or { tostring(foodId) }
    local root = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    local rootPos = root and root.Position

    local matchedList = {}
    local fallbackList = {}

    for _, obj in ipairs(objects:GetChildren()) do
        if obj.Name == applianceName then
            local cookPrompt = nil
            local switchPrompt = nil

            for _, desc in ipairs(obj:GetDescendants()) do
                if desc:IsA("ProximityPrompt") and desc.Enabled then
                    local nameLower = string.lower(desc.Name)
                    local actionLower = string.lower(desc.ActionText or "")
                    if nameLower == "switch" or string.find(actionLower, "ganti", 1, true) then
                        switchPrompt = desc
                    elseif nameLower == "cook" or string.find(actionLower, "buat", 1, true) then
                        cookPrompt = desc
                    end
                end
            end

            if cookPrompt then
                local actionLower = string.lower(cookPrompt.ActionText or "")
                local outOfStock = string.find(actionLower, "habis", 1, true) ~= nil
                if not outOfStock then
                    local pos = Movement.getPromptPosition(cookPrompt)
                    local dist = (pos and rootPos) and (pos - rootPos).Magnitude or 999999
                    local entry = { cook = cookPrompt, switch = switchPrompt, dist = dist }
                    if matchesAny(cookPrompt.ActionText, keywords) then
                        table.insert(matchedList, entry)
                    elseif switchPrompt then
                        table.insert(fallbackList, entry)
                    end
                end
            end
        end
    end

    table.sort(matchedList, function(a, b)
        return a.dist < b.dist
    end)
    if #matchedList > 0 then
        return matchedList[1].cook, matchedList[1].switch, true
    end

    table.sort(fallbackList, function(a, b)
        return a.dist < b.dist
    end)
    if #fallbackList > 0 then
        return fallbackList[1].cook, fallbackList[1].switch, false
    end

    return nil, nil, false
end

local function stepFoodOrders(snap)
    if type(snap.orders) ~= "table" or #snap.orders == 0 then
        carriedFood = nil
        return
    end

    local lotFolder = Movement.getMyLotFolder()
    if not lotFolder then
        return
    end

    local stock = type(snap.stock) == "table" and snap.stock or {}
    local selectedOrder = nil
    local deliverPrompt = nil

    for _, order in ipairs(snap.orders) do
        if type(order) == "table" and order.name and order.food then
            local stockQty = tonumber(stock[order.food]) or 0
            if stockQty > 0 or isHoldingFood(order.food) then
                local prompt = findDeliverPromptForCustomer(lotFolder, order.name)
                if prompt then
                    selectedOrder = order
                    deliverPrompt = prompt
                    break
                end
            end
        end
    end

    if not selectedOrder or not deliverPrompt then
        return
    end

    local cafeMode = Config.get("m_cafe")
    local foodId = selectedOrder.food
    local keywords = FOOD_KEYWORDS[foodId] or { tostring(foodId) }

    if not isHoldingFood(foodId) then
        local cookPrompt, switchPrompt, isExactMenu = findAppliancePrompts(lotFolder, foodId)
        if not cookPrompt then
            return
        end

        if not isExactMenu and switchPrompt then
            State.setDoing("Switching appliance for " .. tostring(foodId))
            for _ = 1, 3 do
                if not switchPrompt or not switchPrompt.Parent or not switchPrompt.Enabled then
                    break
                end
                Movement.triggerPrompt(switchPrompt, cafeMode)
                if cookPrompt and cookPrompt.Parent and matchesAny(cookPrompt.ActionText, keywords) then
                    isExactMenu = true
                    break
                end
            end
        end

        if not isExactMenu and cookPrompt and not matchesAny(cookPrompt.ActionText, keywords) then
            return
        end

        State.setDoing("Cooking " .. tostring(foodId) .. " for " .. tostring(selectedOrder.name))
        if not Movement.triggerPrompt(cookPrompt, cafeMode) then
            return
        end
        carriedFood = foodId
        carriedAt = os.clock()
    end

    local freshDeliver = findDeliverPromptForCustomer(lotFolder, selectedOrder.name)
    if not freshDeliver then
        return
    end

    local deliverPerson = freshDeliver:FindFirstAncestorOfClass("Model")
    if deliverPerson then
        syncCustomerRootFromAt(deliverPerson)
    end

    State.setDoing("Delivering " .. tostring(foodId) .. " to " .. tostring(selectedOrder.name))
    Movement.triggerPrompt(freshDeliver, cafeMode)

    local deadline = os.clock() + 1.5
    while os.clock() < deadline and State.running and not State.paused do
        if not isOrderStillPresent(selectedOrder) then
            carriedFood = nil
            return
        end
        task.wait(0.15)
    end
    carriedFood = nil
end

local function stepServeCustomers(snap)
    if type(snap.queue) == "table" and #snap.queue > 0 then
        local first = snap.queue[1]
        if type(first) == "table" and first.id ~= nil then
            if State.send("serveQueued", { id = first.id }, 0.45) then
                State.setDoing("Serving queued customer")
            end
        end
    end

    handleAssignData(State.lastAssign)
end

-- ================= LIFECYCLE =================
function CustomerService.init()
    State.setAssignHandler(handleAssignData)
    State.setAssignSuppress(Config.get("f_serve") == true)
end

function CustomerService.hasPendingWork()
    if State.paused or not Config.get("f_food") then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.orders) ~= "table" or #snap.orders == 0 then
        return false
    end
    local lotFolder = Movement.getMyLotFolder()
    if not lotFolder then
        return false
    end
    local stock = type(snap.stock) == "table" and snap.stock or {}
    for _, order in ipairs(snap.orders) do
        if type(order) == "table" and order.name and order.food then
            local stockQty = tonumber(stock[order.food]) or 0
            if stockQty > 0 or isHoldingFood(order.food) then
                local deliverPrompt = findDeliverPromptForCustomer(lotFolder, order.name)
                if deliverPrompt then
                    if isHoldingFood(order.food) then
                        return true
                    end
                    local cookPrompt, switchPrompt, isExactMenu = findAppliancePrompts(lotFolder, order.food)
                    if cookPrompt then
                        local keywords = FOOD_KEYWORDS[order.food] or { tostring(order.food) }
                        if isExactMenu or switchPrompt or matchesAny(cookPrompt.ActionText, keywords) then
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

function CustomerService.stepFast()
    if State.paused then
        return
    end

    local serveEnabled = Config.get("f_serve") == true
    State.setAssignSuppress(serveEnabled)

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if serveEnabled then
        stepServeCustomers(snap)
    end
end

function CustomerService.stepWorld()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if Config.get("f_food") then
        stepFoodOrders(snap)
    end
end

function CustomerService.step()
    CustomerService.stepFast()
    CustomerService.stepWorld()
end

function CustomerService.destroy()
    carriedFood = nil
    carriedAt = 0
    State.setAssignHandler(nil)
    State.setAssignSuppress(false)
end

return CustomerService
