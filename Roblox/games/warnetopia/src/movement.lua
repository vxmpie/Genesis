-- ================= SERVICES =================
local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local State = require("state")

-- ================= MOVEMENT ENGINE =================
local Movement = {
    MODES = {
        "Walk (Pathfind)",
        "Safe Slide (Noclip)",
        "TP & Wait",
    },
}

local LocalPlayer = Players.LocalPlayer
local moveBusy = false
local spotCache = {}
local storeDoorCache = {}

local SLIDE_SPEED = 60
local TP_SETTLE_SEC = 0.30

local function getCharacterParts()
    local char = LocalPlayer and LocalPlayer.Character
    if not char then
        return nil, nil, nil
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")
    return char, hum, root
end

local function toVector3(target)
    if typeof(target) == "Vector3" then
        return target
    end
    if typeof(target) == "CFrame" then
        return target.Position
    end
    return nil
end

local function isAborted()
    return (not State.running) or State.paused
end

local function acquireLock(timeoutSec)
    local deadline = os.clock() + (tonumber(timeoutSec) or 5.0)
    while moveBusy and os.clock() < deadline do
        if isAborted() then
            return false
        end
        task.wait(0.05)
    end
    if moveBusy or isAborted() then
        return false
    end
    moveBusy = true
    return true
end

local function releaseLock()
    moveBusy = false
end

local function saveAndDisableCollision(char)
    local saved = {}
    if not char then
        return saved
    end
    for _, part in ipairs(char:GetDescendants()) do
        if part:IsA("BasePart") then
            saved[part] = part.CanCollide
            part.CanCollide = false
        end
    end
    return saved
end

local function restoreCollision(saved)
    if Config.get("p_noclip") then
        return
    end
    for part, origCollide in pairs(saved) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide = origCollide
            end)
        end
    end
end

local function zeroVelocity(root)
    if root and root.Parent then
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    end
end

-- ================= TRAVEL MODES =================
local function travelTpWait(targetPos, arriveDist)
    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return false, "missing HumanoidRootPart"
    end

    local dest = Vector3.new(targetPos.X, targetPos.Y + 1.5, targetPos.Z)
    local targetCf = CFrame.new(dest)
    local pinConn = nil

    local ok, err = pcall(function()
        root.Anchored = false
        zeroVelocity(root)
        root.CFrame = targetCf

        pinConn = RunService.Heartbeat:Connect(function()
            local _, _, curRoot = getCharacterParts()
            if curRoot and curRoot.Parent then
                curRoot.CFrame = targetCf
                zeroVelocity(curRoot)
            end
        end)

        task.wait(TP_SETTLE_SEC)
    end)

    if pinConn then
        pcall(function()
            pinConn:Disconnect()
        end)
    end

    local _, _, endRoot = getCharacterParts()
    if endRoot and endRoot.Parent then
        zeroVelocity(endRoot)
    end

    if not ok then
        return false, tostring(err)
    end
    if not endRoot then
        return false, "lost HumanoidRootPart"
    end
    return (endRoot.Position - targetPos).Magnitude <= math.max(arriveDist + 3, 8)
end

local function travelSafeSlide(targetPos, arriveDist, timeoutSec)
    local char, hum, root = getCharacterParts()
    if not char or not root or not root.Parent then
        return false, "missing HumanoidRootPart"
    end

    local dest = Vector3.new(targetPos.X, math.max(targetPos.Y + 1.0, 2.5), targetPos.Z)
    local savedCollide = saveAndDisableCollision(char)
    local deadline = os.clock() + timeoutSec
    local arrived = false
    local done = false
    local conn = nil

    local ok, err = pcall(function()
        root.Anchored = false
        if hum and hum.Sit then
            hum.Sit = false
        end

        conn = RunService.Heartbeat:Connect(function(dt)
            if done then
                return
            end
            if isAborted() or os.clock() >= deadline then
                done = true
                return
            end

            local curChar, curHum, curRoot = getCharacterParts()
            if not curChar or not curRoot or not curRoot.Parent then
                done = true
                return
            end

            for _, part in ipairs(curChar:GetDescendants()) do
                if part:IsA("BasePart") and part.CanCollide then
                    if savedCollide[part] == nil then
                        savedCollide[part] = true
                    end
                    part.CanCollide = false
                end
            end

            if curHum and curHum.Sit then
                curHum.Sit = false
            end

            local curPos = curRoot.Position
            local delta = dest - curPos
            local dist = delta.Magnitude
            if dist <= arriveDist or (curPos - targetPos).Magnitude <= arriveDist then
                zeroVelocity(curRoot)
                arrived = true
                done = true
                return
            end

            local stepDist = math.min(dist, SLIDE_SPEED * math.clamp(dt, 0.005, 0.05))
            local nextPos = curPos + (delta.Unit * stepDist)
            local lookAt = Vector3.new(dest.X, nextPos.Y, dest.Z)
            if (lookAt - nextPos).Magnitude > 0.1 then
                curRoot.CFrame = CFrame.lookAt(nextPos, lookAt)
            else
                curRoot.CFrame = CFrame.new(nextPos)
            end
            zeroVelocity(curRoot)
        end)

        while not done do
            task.wait(0.03)
        end
    end)

    if conn then
        pcall(function()
            conn:Disconnect()
        end)
    end

    local _, _, settleRoot = getCharacterParts()
    if settleRoot and settleRoot.Parent then
        zeroVelocity(settleRoot)
    end
    restoreCollision(savedCollide)

    if arrived then
        task.wait(0.12)
        return true
    end
    if not ok then
        return false, tostring(err)
    end
    return false, isAborted() and "aborted" or "slide timeout"
end

local function travelWalkPathfind(targetPos, arriveDist, timeoutSec)
    local _, hum, root = getCharacterParts()
    if not hum or not root or not root.Parent then
        return false, "missing Humanoid"
    end

    local dist = (root.Position - targetPos).Magnitude
    local walkTimeout = math.clamp((dist / 10) + 12, 18, 65)
    local deadline = os.clock() + walkTimeout
    local retries = 0
    local maxRetries = 5

    while os.clock() < deadline and not isAborted() do
        local _, curHum, curRoot = getCharacterParts()
        if not curHum or not curRoot or not curRoot.Parent then
            return false, "lost Humanoid"
        end
        if curHum.Sit then
            curHum.Sit = false
        end

        if (curRoot.Position - targetPos).Magnitude <= arriveDist then
            curHum:MoveTo(curRoot.Position)
            return true
        end

        local path = PathfindingService:CreatePath({
            AgentRadius = 2,
            AgentHeight = 5,
            AgentCanJump = true,
        })

        local computeOk = pcall(function()
            path:ComputeAsync(curRoot.Position, targetPos)
        end)

        if computeOk and path.Status == Enum.PathStatus.Success then
            local waypoints = path:GetWaypoints()
            local recompute = false

            for idx = 2, #waypoints do
                if os.clock() >= deadline or isAborted() then
                    return false, isAborted() and "aborted" or "walk timeout"
                end

                local _, stepHum, stepRoot = getCharacterParts()
                if not stepHum or not stepRoot then
                    return false, "lost Humanoid"
                end
                if (stepRoot.Position - targetPos).Magnitude <= arriveDist then
                    stepHum:MoveTo(stepRoot.Position)
                    return true
                end

                local wp = waypoints[idx]
                if wp.Action == Enum.PathWaypointAction.Jump then
                    stepHum.Jump = true
                end
                stepHum:MoveTo(wp.Position)

                local wpDeadline = math.min(deadline, os.clock() + 2.5)
                local lastCheckPos = stepRoot.Position
                local lastCheckAt = os.clock()
                local stuckCount = 0

                while os.clock() < wpDeadline and not isAborted() do
                    local _, loopHum, loopRoot = getCharacterParts()
                    if not loopHum or not loopRoot then
                        return false, "lost Humanoid"
                    end
                    if (loopRoot.Position - targetPos).Magnitude <= arriveDist then
                        loopHum:MoveTo(loopRoot.Position)
                        return true
                    end

                    local flatWp = Vector3.new(wp.Position.X - loopRoot.Position.X, 0, wp.Position.Z - loopRoot.Position.Z)
                    if flatWp.Magnitude <= 2.5 then
                        break
                    end

                    local now = os.clock()
                    if (now - lastCheckAt) >= 0.65 then
                        local moved = (loopRoot.Position - lastCheckPos).Magnitude
                        lastCheckPos = loopRoot.Position
                        lastCheckAt = now
                        if moved < 0.75 then
                            stuckCount = stuckCount + 1
                            loopHum.Jump = true
                            loopHum:MoveTo(wp.Position)
                            if stuckCount >= 2 then
                                local toWp = Vector3.new(wp.Position.X - loopRoot.Position.X, 0, wp.Position.Z - loopRoot.Position.Z)
                                local dir = toWp.Magnitude > 0.1 and toWp.Unit or loopRoot.CFrame.LookVector
                                local sideSign = (retries % 2 == 0) and 1 or -1
                                local sideVec = Vector3.new(-dir.Z * sideSign, 0, dir.X * sideSign)
                                loopHum.Jump = true
                                loopHum:MoveTo(loopRoot.Position + sideVec * 3)
                                task.wait(0.35)
                                recompute = true
                                break
                            end
                        end
                    end
                    task.wait(0.08)
                end

                if recompute then
                    break
                end
            end

            if not recompute then
                local _, endHum, endRoot = getCharacterParts()
                if endRoot and (endRoot.Position - targetPos).Magnitude <= arriveDist + 2 then
                    if endHum then
                        endHum:MoveTo(endRoot.Position)
                    end
                    return true
                end
            end
        else
            curHum:MoveTo(targetPos)
            local directDeadline = math.min(deadline, os.clock() + 1.5)
            while os.clock() < directDeadline and not isAborted() do
                local _, loopHum, loopRoot = getCharacterParts()
                if not loopHum or not loopRoot then
                    return false, "lost Humanoid"
                end
                if (loopRoot.Position - targetPos).Magnitude <= arriveDist then
                    loopHum:MoveTo(loopRoot.Position)
                    return true
                end
                task.wait(0.1)
            end
        end

        retries = retries + 1
        if retries > maxRetries then
            local _, finalHum, finalRoot = getCharacterParts()
            if finalRoot and (finalRoot.Position - targetPos).Magnitude <= arriveDist + 2 then
                if finalHum then
                    finalHum:MoveTo(finalRoot.Position)
                end
                return true
            end
            return false, "walk pathfind failed"
        end
        task.wait(0.1)
    end

    return false, isAborted() and "aborted" or "walk timeout"
end

local function goToUnlocked(targetPos, mode, arriveDist, timeoutSec)
    local pos = toVector3(targetPos)
    if not pos then
        return false, "invalid target position"
    end

    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return false, "missing HumanoidRootPart"
    end

    local distTol = math.max(2, tonumber(arriveDist) or 6)
    if (root.Position - pos).Magnitude <= distTol then
        return true
    end

    local timeout = math.clamp(tonumber(timeoutSec) or 15, 2, 45)
    local travelMode = mode or "Safe Slide (Noclip)"

    if travelMode == "Walk (Pathfind)" then
        return travelWalkPathfind(pos, distTol, timeout)
    end
    if travelMode == "TP & Wait" then
        return travelTpWait(pos, distTol)
    end
    return travelSafeSlide(pos, distTol, timeout)
end

-- ================= PUBLIC API =================
function Movement.isBusy()
    return moveBusy
end

function Movement.getInstancePosition(inst)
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

function Movement.getPromptPosition(prompt)
    if not prompt then
        return nil
    end
    return Movement.getInstancePosition(prompt.Parent)
end

function Movement.getMyLotFolder()
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
    if myLotId == nil then
        return nil
    end
    local map = Workspace:FindFirstChild("Map")
    local lots = map and map:FindFirstChild("Lots")
    if not lots then
        return nil
    end
    return lots:FindFirstChild("Lot" .. tostring(myLotId))
end

function Movement.getMyLotCenter()
    local lot = Movement.getMyLotFolder()
    if not lot then
        return nil
    end

    local objects = lot:FindFirstChild("Objects")
    local opDesk = objects and objects:FindFirstChild("operator_desk")
    local deskPos = Movement.getInstancePosition(opDesk)
    if deskPos then
        return deskPos + Vector3.new(0, 1.5, 3)
    end

    local shell = lot:FindFirstChild("Shell")
    local openSign = shell and shell:FindFirstChild("OpenSign")
    local signPos = Movement.getInstancePosition(openSign)
    if signPos then
        return signPos + Vector3.new(0, 0, 8)
    end

    local ok, cf = pcall(function()
        if lot:IsA("Model") then
            return lot:GetPivot()
        end
        local firstPart = lot:FindFirstChildWhichIsA("BasePart", true)
        return firstPart and firstPart.CFrame or nil
    end)
    if ok and typeof(cf) == "CFrame" then
        return cf.Position + Vector3.new(0, 2, 0)
    end
    return nil
end

function Movement.isInsideMyLot()
    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return false
    end
    local lot = Movement.getMyLotFolder()
    if not lot then
        return false
    end
    local center = Movement.getMyLotCenter()
    if not center then
        return false
    end
    local dx = root.Position.X - center.X
    local dz = root.Position.Z - center.Z
    return (dx * dx + dz * dz) <= (45 * 45)
end

function Movement.findSpot(kind, id)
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

function Movement.findStoreDoor(storeId)
    if type(storeId) ~= "string" or #storeId == 0 then
        return nil
    end

    local spot = Movement.findSpot("store", storeId)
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

    return nil
end

function Movement.goTo(targetPos, mode, arriveDist, timeoutSec)
    if not acquireLock(5.0) then
        return false, "movement mutex timeout"
    end
    local ok, res = pcall(goToUnlocked, targetPos, mode, arriveDist, timeoutSec)
    releaseLock()
    if not ok then
        return false, tostring(res)
    end
    return res
end

function Movement.returnToCafe(mode)
    if Config.get("m_return_cafe") ~= true then
        return false
    end
    local center = Movement.getMyLotCenter()
    if not center then
        return false
    end
    return Movement.goTo(center, mode or Config.get("m_cafe"), 8, 15)
end

function Movement.firePromptDirect(prompt)
    if not prompt or not prompt.Parent or not prompt.Enabled then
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
    if type(fireproximityprompt) == "function" then
        fired = pcall(fireproximityprompt, prompt)
    end
    if not fired then
        fired = pcall(function()
            prompt:InputHoldBegin()
            task.wait(0.05)
            prompt:InputHoldEnd()
        end)
    end

    task.wait(0.35)

    pcall(function()
        if prompt and prompt.Parent then
            prompt.HoldDuration = origHold
            prompt.RequiresLineOfSight = origLos
        end
    end)

    return fired
end

function Movement.triggerPrompt(prompt, mode)
    if not prompt or not prompt.Parent or not prompt.Enabled then
        return false
    end

    local pos = Movement.getPromptPosition(prompt)
    if not pos then
        return false
    end

    if not acquireLock(5.0) then
        return false
    end

    local fired = false
    pcall(function()
        local maxAct = tonumber(prompt.MaxActivationDistance) or 7
        local arriveDist = math.max(3, maxAct - 1)
        local reached = goToUnlocked(pos, mode or Config.get("m_cafe"), arriveDist, 12)
        if reached and prompt and prompt.Parent and prompt.Enabled then
            fired = Movement.firePromptDirect(prompt)
        end
    end)

    releaseLock()
    return fired
end

function Movement.clearCache()
    spotCache = {}
    storeDoorCache = {}
end

return Movement
