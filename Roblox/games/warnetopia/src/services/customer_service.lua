-- ================= SERVICES =================
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")
local State = require("state")

local CustomerService = {}
local LocalPlayer = Players.LocalPlayer
local promptCooldowns = {}

local function getRootPart()
    local char = LocalPlayer and LocalPlayer.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function matchesKeyword(text, keywords)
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

local function triggerKitchenPrompts()
    if not fireproximityprompt then
        return
    end
    local root = getRootPart()
    if not root then
        return
    end

    local keywords = { "cook", "serve", "food", "drink", "masak", "saji", "antar", "warung", "mie", "kopi" }
    local now = os.clock()
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("ProximityPrompt") and inst.Enabled then
            local last = promptCooldowns[inst]
            if not last or (now - last) >= 1.25 then
                local textMatch = matchesKeyword(inst.ActionText, keywords)
                    or matchesKeyword(inst.ObjectText, keywords)
                if textMatch then
                    local parent = inst.Parent
                    local pos = nil
                    if parent and parent:IsA("BasePart") then
                        pos = parent.Position
                    elseif parent and parent:IsA("Attachment") then
                        pos = parent.WorldPosition
                    end
                    if pos and (pos - root.Position).Magnitude <= math.max(18, inst.MaxActivationDistance + 8) then
                        promptCooldowns[inst] = now
                        pcall(fireproximityprompt, inst)
                        State.setDoing("Serving food order")
                    end
                end
            end
        end
    end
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

    local assignData = State.lastAssign
    if type(assignData) == "table" and assignData.id ~= nil then
        if type(assignData.options) == "table" and #assignData.options > 0 then
            if State.send("assign", { id = assignData.id, desk = "auto" }, 0.45) then
                State.lastAssign = nil
                State.dismissAssignModal()
                task.delay(0.05, State.dismissAssignModal)
                State.setDoing("Checked in " .. tostring(assignData.name or "customer"))
            end
        end
    end
end

local function stepMissions(snap)
    local life = snap.life
    if type(life) ~= "table" then
        return
    end

    if type(life.offers) == "table" and not life.active then
        for _, offer in ipairs(life.offers) do
            if type(offer) == "table" and offer.id ~= nil then
                if State.send("accept", { id = offer.id }, 3) then
                    State.setDoing("Accepted town mission")
                    break
                end
            end
        end
    end

    if type(life.active) == "table" then
        local active = life.active
        local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
        if active.needItem and not active.hasItem and State.canAfford(active.cost or 0, reserve) then
            if State.send("questBuy", { item = active.needItem }, 3) then
                State.setDoing("Bought mission item")
            end
        end
        if active.ready and active.npcId ~= nil then
            if State.send("handIn", { id = active.npcId }, 2) then
                State.setDoing("Handed in mission")
            end
        end
    end
end

function CustomerService.step()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if Config.get("f_serve") then
        stepServeCustomers(snap)
    end

    if Config.get("f_food") then
        triggerKitchenPrompts()
    end

    if Config.get("f_mission") then
        stepMissions(snap)
    end
end

function CustomerService.destroy()
    promptCooldowns = {}
end

return CustomerService
