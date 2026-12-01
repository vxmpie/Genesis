-- ================= SERVICES =================
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")
local Config = require("config")
local State = require("state")

local CustomerService = {}
local LocalPlayer = Players.LocalPlayer
local promptCooldowns = {}

local FOOD_KEYWORDS = {
    "cook",
    "food",
    "drink",
    "deliver",
    "make",
    "masak",
    "saji",
    "antar",
    "buat",
    "menyiapkan",
    "pesan",
    "warung",
    "mie",
    "kopi",
    "bakso",
    "teh",
    "jeruk",
    "nasi",
}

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

local function triggerKitchenPrompts()
    if not fireproximityprompt then
        return
    end
    local root = getRootPart()
    if not root then
        return
    end

    local now = os.clock()
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")

    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("ProximityPrompt") and inst.Enabled and Blink.isPromptOnMyLot(inst) then
            local last = promptCooldowns[inst]
            if not last or (now - last) >= 1.25 then
                local textMatch = matchesKeyword(inst.ActionText, FOOD_KEYWORDS)
                    or matchesKeyword(inst.ObjectText, FOOD_KEYWORDS)
                if textMatch then
                    local pos = Blink.getPromptPosition(inst)
                    if pos then
                        local dist = (pos - root.Position).Magnitude
                        local lotId = inst:GetAttribute("LotId")
                        local onLotOrNear = (myLotId ~= nil and lotId == myLotId) or (dist <= 80)
                        if onLotOrNear then
                            local maxAct = tonumber(inst.MaxActivationDistance) or 10
                            if dist <= maxAct then
                                promptCooldowns[inst] = now
                                pcall(fireproximityprompt, inst)
                                State.setDoing("Serving food order")
                            else
                                promptCooldowns[inst] = now
                                local ok = Blink.at(CFrame.new(pos + Vector3.new(0, 2, 0)), function()
                                    fireproximityprompt(inst)
                                end)
                                if ok then
                                    State.setDoing("Serving food order")
                                end
                                return
                            end
                        end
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

    handleAssignData(State.lastAssign)
end

function CustomerService.init()
    State.setAssignHandler(handleAssignData)
    State.setAssignSuppress(Config.get("f_serve") == true)
end

function CustomerService.step()
    local serveEnabled = Config.get("f_serve") == true
    State.setAssignSuppress(serveEnabled)

    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end

    if serveEnabled then
        stepServeCustomers(snap)
    end

    if Config.get("f_food") then
        triggerKitchenPrompts()
    end
end

function CustomerService.destroy()
    promptCooldowns = {}
    State.setAssignHandler(nil)
    State.setAssignSuppress(false)
end

return CustomerService
