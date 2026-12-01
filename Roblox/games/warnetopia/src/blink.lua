-- ================= SERVICES =================
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- ================= BLINK MODULE =================
local Blink = {}

local LocalPlayer = Players.LocalPlayer
local blinkBusy = false
local storeDoorCache = {}
local spotCache = {}

local function getRootPart()
    local char = LocalPlayer and LocalPlayer.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function toCFrame(target)
    if typeof(target) == "CFrame" then
        return target
    end
    if typeof(target) == "Vector3" then
        return CFrame.new(target)
    end
    return nil
end

function Blink.isBusy()
    return blinkBusy
end

function Blink.getInstancePosition(inst)
    if not inst then
        return nil
    end
    if inst:IsA("BasePart") then
        return inst.Position
    end
    if inst:IsA("Attachment") then
        return inst.WorldPosition
    end
    if inst:IsA("Model") then
        local ok, pivot = pcall(function()
            return inst:GetPivot()
        end)
        if ok and typeof(pivot) == "CFrame" then
            return pivot.Position
        end
        if inst.PrimaryPart then
            return inst.PrimaryPart.Position
        end
        local part = inst:FindFirstChildWhichIsA("BasePart")
        if part then
            return part.Position
        end
    end
    return nil
end

function Blink.getPromptPosition(prompt)
    if not prompt then
        return nil
    end
    return Blink.getInstancePosition(prompt.Parent)
end

function Blink.isPromptOnMyLot(prompt)
    if not prompt then
        return false
    end
    if prompt:GetAttribute("Visitor") == true then
        return false
    end
    local lotId = prompt:GetAttribute("LotId")
    if lotId == nil then
        return true
    end
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
    return myLotId ~= nil and lotId == myLotId
end

function Blink.findSpot(kind, id)
    if type(kind) ~= "string" or #kind == 0 or id == nil then
        return nil
    end

    local cacheKey = kind .. ":" .. tostring(id)
    local cached = spotCache[cacheKey]
    if cached and cached.Parent and cached:IsDescendantOf(Workspace) then
        return cached
    end
    spotCache[cacheKey] = nil

    local map = Workspace:FindFirstChild("Map")
    local town = map and map:FindFirstChild("Town")
    local spots = town and town:FindFirstChild("Spots")
    if not spots then
        return nil
    end

    for _, child in ipairs(spots:GetChildren()) do
        if child:GetAttribute("Kind") == kind and child:GetAttribute("Id") == id then
            spotCache[cacheKey] = child
            return child
        end
    end

    return nil
end

function Blink.findStoreDoor(storeId)
    if type(storeId) ~= "string" or #storeId == 0 then
        return nil
    end

    local spot = Blink.findSpot("store", storeId)
    if spot then
        return spot
    end

    local cached = storeDoorCache[storeId]
    if cached and cached.Parent and cached:IsDescendantOf(Workspace) then
        return cached
    end
    storeDoorCache[storeId] = nil

    local map = Workspace:FindFirstChild("Map")
    local town = map and map:FindFirstChild("Town")
    local spots = town and town:FindFirstChild("Spots")
    if spots then
        for _, inst in ipairs(spots:GetChildren()) do
            if inst.Name == "StoreDoor" and inst:IsA("BasePart") and inst:GetAttribute("Id") == storeId then
                storeDoorCache[storeId] = inst
                return inst
            end
        end
    end

    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst.Name == "StoreDoor" and inst:IsA("BasePart") and inst:GetAttribute("Id") == storeId then
            storeDoorCache[storeId] = inst
            return inst
        end
    end

    return nil
end

function Blink.at(targetCFrame, actionFn, settleSec, postSec)
    if type(actionFn) ~= "function" then
        return false, "missing actionFn"
    end

    local targetCf = toCFrame(targetCFrame)
    if not targetCf then
        return false, "invalid targetCFrame"
    end

    local deadline = os.clock() + 3.0
    while blinkBusy and os.clock() < deadline do
        task.wait()
    end
    if blinkBusy then
        return false, "blink mutex timeout"
    end

    local root = getRootPart()
    if not root or not root.Parent then
        return false, "missing HumanoidRootPart"
    end

    blinkBusy = true
    local savedCFrame = root.CFrame
    local settle = math.clamp(tonumber(settleSec) or 0.30, 0.05, 1.5)
    local post = math.clamp(tonumber(postSec) or 0.22, 0.05, 2.5)
    local pinConn = nil

    local actionOk, actionResult = false, nil
    local outerOk, outerErr = pcall(function()
        root.Anchored = false
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
        root.CFrame = targetCf

        pinConn = RunService.Heartbeat:Connect(function()
            local currentRoot = getRootPart()
            if currentRoot and currentRoot.Parent then
                currentRoot.CFrame = targetCf
                currentRoot.AssemblyLinearVelocity = Vector3.zero
                currentRoot.AssemblyAngularVelocity = Vector3.zero
            end
        end)

        task.wait(settle)
        actionOk, actionResult = pcall(actionFn)
        task.wait(post)
    end)

    if pinConn then
        pcall(function()
            pinConn:Disconnect()
        end)
        pinConn = nil
    end

    pcall(function()
        local currentRoot = getRootPart()
        if currentRoot and currentRoot.Parent then
            currentRoot.AssemblyLinearVelocity = Vector3.zero
            currentRoot.AssemblyAngularVelocity = Vector3.zero
            currentRoot.CFrame = savedCFrame
        end
    end)

    blinkBusy = false
    if not outerOk then
        return false, outerErr
    end
    return actionOk, actionResult
end

local function firePromptDirect(prompt)
    if type(fireproximityprompt) == "function" then
        local ok = pcall(fireproximityprompt, prompt)
        if ok then
            return true
        end
    end
    local ok = pcall(function()
        prompt:InputHoldBegin()
        task.wait(0.05)
        prompt:InputHoldEnd()
    end)
    return ok
end

function Blink.triggerPrompt(prompt, extraPostSec)
    if not prompt or not prompt.Parent or not prompt.Enabled then
        return false
    end

    local pos = Blink.getPromptPosition(prompt)
    local root = getRootPart()
    if not pos or not root then
        return false
    end

    local origHold, origLos = 0, true
    pcall(function()
        origHold = prompt.HoldDuration
        origLos = prompt.RequiresLineOfSight
        prompt.HoldDuration = 0
        prompt.RequiresLineOfSight = false
    end)

    local fired = false
    local dist = (pos - root.Position).Magnitude
    local maxAct = tonumber(prompt.MaxActivationDistance) or 10
    if dist <= maxAct then
        fired = firePromptDirect(prompt)
    else
        local post = math.max(0.35, tonumber(extraPostSec) or 0)
        local ok, res = Blink.at(CFrame.new(pos + Vector3.new(0, 2, 0)), function()
            return firePromptDirect(prompt)
        end, 0.28, post)
        fired = (ok == true) and (res ~= false)
    end

    pcall(function()
        if prompt and prompt.Parent then
            prompt.HoldDuration = origHold
            prompt.RequiresLineOfSight = origLos
        end
    end)

    return fired
end

function Blink.clearCache()
    storeDoorCache = {}
    spotCache = {}
end

return Blink
