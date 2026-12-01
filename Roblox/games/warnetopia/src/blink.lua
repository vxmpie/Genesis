-- ================= SERVICES =================
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- ================= BLINK MODULE =================
local Blink = {}

local LocalPlayer = Players.LocalPlayer
local blinkBusy = false
local storeDoorCache = {}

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

function Blink.getPromptPosition(prompt)
    if not prompt then
        return nil
    end
    local parent = prompt.Parent
    if not parent then
        return nil
    end
    if parent:IsA("BasePart") then
        return parent.Position
    end
    if parent:IsA("Attachment") then
        return parent.WorldPosition
    end
    if parent:IsA("Model") then
        if parent.PrimaryPart then
            return parent.PrimaryPart.Position
        end
        local part = parent:FindFirstChildWhichIsA("BasePart")
        if part then
            return part.Position
        end
    end
    return nil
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

function Blink.findStoreDoor(storeId)
    if type(storeId) ~= "string" or #storeId == 0 then
        return nil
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

function Blink.at(targetCFrame, actionFn, settleSec)
    if type(actionFn) ~= "function" then
        return false, "missing actionFn"
    end

    local targetCf = toCFrame(targetCFrame)
    if not targetCf then
        return false, "invalid targetCFrame"
    end

    local deadline = os.clock() + 0.5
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
    local settle = math.clamp(tonumber(settleSec) or 0.08, 0.02, 0.11)

    local actionOk, actionResult = false, nil
    local outerOk, outerErr = pcall(function()
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
        root.CFrame = targetCf
        task.wait(settle)
        actionOk, actionResult = pcall(actionFn)
        task.wait(0.02)
    end)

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

function Blink.clearCache()
    storeDoorCache = {}
end

return Blink
