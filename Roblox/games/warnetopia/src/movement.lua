-- ================= SERVICES =================
local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

-- ================= MOVEMENT ENGINE =================
local Movement = {
    MODES = {
        "Walk (Pathfind)",
        "Safe Slide (Noclip)",
        "TP & Wait",
    },
    RETURN_DESTS = {
        "Cafe Door",
        "Floor 1",
        "Floor 2",
        "Floor 3 (Home)",
        "Custom Spot",
    },
}

local layoutModuleCache = nil
local function getLayoutModule()
    if layoutModuleCache ~= nil then
        return layoutModuleCache or nil
    end
    local shared = ReplicatedStorage:FindFirstChild("Shared")
    local layoutInst = shared and shared:FindFirstChild("Layout")
    if layoutInst and layoutInst:IsA("ModuleScript") then
        local ok, mod = pcall(require, layoutInst)
        if ok and type(mod) == "table" then
            layoutModuleCache = mod
            return mod
        end
    end
    layoutModuleCache = false
    return nil
end

local function standUpIfSeated(hum)
    if not hum then
        return
    end
    if hum.Sit or hum.SeatPart ~= nil then
        pcall(function()
            hum.Sit = false
            hum:ChangeState(Enum.HumanoidStateType.GettingUp)
        end)
        task.wait(0.20)
    end
end

local function getFloorFromY(y)
    if type(y) ~= "number" then
        return 1
    end
    if y >= 20 then
        return 3
    end
    if y >= 9 then
        return 2
    end
    return 1
end

local function findStairBetween(Layout, f1, f2)
    if type(Layout) ~= "table" or type(Layout.STAIRS) ~= "table" then
        return nil
    end
    local lo = math.min(f1, f2)
    local hi = math.max(f1, f2)
    for _, st in pairs(Layout.STAIRS) do
        if type(st) == "table" then
            local sf = st.fromFloor or st.from or st.floor
            local stf = st.toFloor or st.to
            if (sf == lo and stf == hi) or (sf == hi and stf == lo) then
                return st
            end
        end
    end
    return Layout.STAIRS[lo]
end

local function appendStairLegs(legs, lotId, fromFloor, toFloor)
    if not lotId or fromFloor == toFloor then
        return
    end
    local Layout = getLayoutModule()
    if not Layout or type(Layout.stairWalk) ~= "function" or type(Layout.lotPoint) ~= "function" then
        return
    end
    local step = fromFloor < toFloor and 1 or -1
    local goingUp = step == 1
    local f = fromFloor
    while f ~= toFloor do
        local nextF = f + step
        local stair = findStairBetween(Layout, f, nextF)
        if stair then
            local entry = goingUp and stair.foot or stair.top
            if entry then
                local ex = type(entry) == "table" and (entry.x or entry.X) or (typeof(entry) == "Vector3" and entry.X)
                local ez = type(entry) == "table" and (entry.z or entry.Z) or (typeof(entry) == "Vector3" and entry.Z)
                local entryY = (type(Layout.floorY) == "function" and Layout.floorY(f) or ((f - 1) * 3.2)) + 0.5
                if ex and ez then
                    local okEntry, worldEntry = pcall(Layout.lotPoint, lotId, ex, entryY, ez)
                    if okEntry and typeof(worldEntry) == "Vector3" then
                        table.insert(legs, { goal = worldEntry, tol = 2.5, isFinal = false, direct = false })
                    end
                end
            end
            local okPts, pts = pcall(Layout.stairWalk, stair, goingUp)
            if okPts and type(pts) == "table" then
                for _, pt in ipairs(pts) do
                    local px = type(pt) == "table" and (pt.x or pt.X) or (typeof(pt) == "Vector3" and pt.X)
                    local py = type(pt) == "table" and (pt.y or pt.Y) or (typeof(pt) == "Vector3" and pt.Y)
                    local pz = type(pt) == "table" and (pt.z or pt.Z) or (typeof(pt) == "Vector3" and pt.Z)
                    if px and py and pz then
                        local okWp, worldPt = pcall(Layout.lotPoint, lotId, px, py + 0.5, pz)
                        if okWp and typeof(worldPt) == "Vector3" then
                            table.insert(legs, { goal = worldPt, tol = 2.5, isFinal = false, direct = true, descending = (not goingUp) })
                        end
                    end
                end
            end
        end
        f = nextF
    end
end

local LocalPlayer = Players.LocalPlayer
local moveBusy = false
local walkingPath = false
local descendingActive = false
local lastJumpAt = 0
local spotCache = {}
local storeDoorCache = {}

local SLIDE_SPEED = 60
local TP_SETTLE_SEC = 0.30
local MAIN_ROAD_Z = -24
local CORRIDOR_DIST_THRESHOLD = 70
local SOUTH_FACADE_Z = -0.88
local NORTH_FACADE_Z = -48.83
local FACADE_Z_TOL = 3.5
local SIDEWALK_OFFSET = 4.5
local PATH_AGENT_PARAMS = {
    AgentRadius = 1.5,
    AgentHeight = 5,
    AgentCanJump = true,
    AgentCanClimb = false,
    WaypointSpacing = 4,
}
local PATH_AGENT_PARAMS_NARROW = {
    AgentRadius = 1.1,
    AgentHeight = 5,
    AgentCanJump = true,
    AgentCanClimb = false,
    WaypointSpacing = 4,
}
local SIDEWALK_OFFSETS = {
    Vector3.new(4, 0, 0),
    Vector3.new(-4, 0, 0),
    Vector3.new(0, 0, 4),
    Vector3.new(0, 0, -4),
    Vector3.new(4, 0, 4),
    Vector3.new(4, 0, -4),
    Vector3.new(-4, 0, 4),
    Vector3.new(-4, 0, -4),
    Vector3.new(8, 0, 0),
    Vector3.new(-8, 0, 0),
    Vector3.new(0, 0, 8),
    Vector3.new(0, 0, -8),
    Vector3.new(8, 0, 8),
    Vector3.new(8, 0, -8),
    Vector3.new(-8, 0, 8),
    Vector3.new(-8, 0, -8),
}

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
    if _G.GenesisUniversalNoclip == true then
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
    local _, hum, root = getCharacterParts()
    if not root or not root.Parent then
        return false, "missing HumanoidRootPart"
    end
    standUpIfSeated(hum)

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
    standUpIfSeated(hum)

    local dest = Vector3.new(targetPos.X, math.max(targetPos.Y, 2.5), targetPos.Z)
    local trackedChar = char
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

            if curChar ~= trackedChar then
                trackedChar = curChar
                for _, part in ipairs(curChar:GetDescendants()) do
                    if part:IsA("BasePart") then
                        if savedCollide[part] == nil then
                            savedCollide[part] = part.CanCollide
                        end
                        part.CanCollide = false
                    end
                end
            else
                for part in pairs(savedCollide) do
                    if part and part.Parent and part.CanCollide then
                        part.CanCollide = false
                    end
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

    local _, settleHum, settleRoot = getCharacterParts()
    if settleRoot and settleRoot.Parent then
        zeroVelocity(settleRoot)
    end
    restoreCollision(savedCollide)
    if settleHum and settleHum.Parent then
        pcall(function()
            settleHum:ChangeState(Enum.HumanoidStateType.Running)
        end)
    end

    if arrived then
        task.wait(0.12)
        return true
    end
    if not ok then
        return false, tostring(err)
    end
    return false, isAborted() and "aborted" or "slide timeout"
end

local function flatDistance(a, b)
    local dx = a.X - b.X
    local dz = a.Z - b.Z
    return math.sqrt(dx * dx + dz * dz)
end

local function safeJump(hum)
    if not hum or not hum.Parent then
        return false
    end
    local now = os.clock()
    if (now - lastJumpAt) < 1.1 then
        return false
    end
    if hum.FloorMaterial == Enum.Material.Air then
        return false
    end
    local state = hum:GetState()
    if state == Enum.HumanoidStateType.Jumping or state == Enum.HumanoidStateType.Freefall then
        return false
    end
    lastJumpAt = now
    hum.Jump = true
    return true
end

local function buildRaycastExcludes(includeLotPeople)
    local excludes = {}
    local char = LocalPlayer and LocalPlayer.Character
    if char then
        table.insert(excludes, char)
    end
    local traffic = Workspace:FindFirstChild("ClientTraffic")
    if traffic then
        table.insert(excludes, traffic)
    end
    local life = Workspace:FindFirstChild("ClientLife")
    if life then
        table.insert(excludes, life)
    end
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character then
            table.insert(excludes, plr.Character)
        end
    end
    if includeLotPeople then
        local lot = Movement.getMyLotFolder()
        local people = lot and lot:FindFirstChild("People")
        if people then
            table.insert(excludes, people)
        end
    end
    return excludes
end

local function snapGroundY(x, z, refY)
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = buildRaycastExcludes(false)
    rayParams.RespectCanCollide = true
    local hit = Workspace:Raycast(Vector3.new(x, refY + 3.5, z), Vector3.new(0, -9, 0), rayParams)
    if hit and hit.Position then
        return hit.Position.Y
    end
    return refY
end

local function snapRoadY(x, z)
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = buildRaycastExcludes(false)
    rayParams.RespectCanCollide = true
    local hit = Workspace:Raycast(Vector3.new(x, 8, z), Vector3.new(0, -16, 0), rayParams)
    if hit and hit.Position then
        return hit.Position.Y
    end
    return 0
end

local function hasClearLineOfSight(fromPos, toPos)
    if flatDistance(fromPos, toPos) > 12 or math.abs(fromPos.Y - toPos.Y) > 1.0 then
        return false
    end
    local dirXZ = Vector3.new(toPos.X - fromPos.X, 0, toPos.Z - fromPos.Z)
    if dirXZ.Magnitude < 0.1 then
        return true
    end
    local baseY = snapGroundY(fromPos.X, fromPos.Z, fromPos.Y)
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = buildRaycastExcludes(true)
    rayParams.RespectCanCollide = true
    if Workspace:Raycast(Vector3.new(fromPos.X, baseY + 0.35, fromPos.Z), dirXZ, rayParams) then
        return false
    end
    if Workspace:Raycast(Vector3.new(fromPos.X, baseY + 0.9, fromPos.Z), dirXZ, rayParams) then
        return false
    end
    local unitXZ = dirXZ.Unit
    local perpXZ = Vector3.new(-unitXZ.Z, 0, unitXZ.X) * 1.2
    if Workspace:Raycast(Vector3.new(fromPos.X + perpXZ.X, baseY + 1.8, fromPos.Z + perpXZ.Z), dirXZ, rayParams) then
        return false
    end
    if Workspace:Raycast(Vector3.new(fromPos.X - perpXZ.X, baseY + 1.8, fromPos.Z - perpXZ.Z), dirXZ, rayParams) then
        return false
    end
    return true
end

local function shouldJumpForWaypoint(rootPos, wpPos)
    if (wpPos.Y - rootPos.Y) > 0.55 then
        return true
    end
    local dirXZ = Vector3.new(wpPos.X - rootPos.X, 0, wpPos.Z - rootPos.Z)
    if dirXZ.Magnitude < 0.1 then
        return false
    end
    local baseY = snapGroundY(rootPos.X, rootPos.Z, rootPos.Y)
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = buildRaycastExcludes(true)
    rayParams.RespectCanCollide = true
    local hit = Workspace:Raycast(
        Vector3.new(rootPos.X, baseY + 0.5, rootPos.Z),
        dirXZ.Unit * 3.5,
        rayParams
    )
    return hit ~= nil
end

local function findClearEscapePoint(rootPos, goalPos)
    local baseY = snapGroundY(rootPos.X, rootPos.Z, rootPos.Y)
    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = buildRaycastExcludes(true)
    rayParams.RespectCanCollide = true
    local toGoal = Vector3.new(goalPos.X - rootPos.X, 0, goalPos.Z - rootPos.Z)
    local goalDir = toGoal.Magnitude > 0.1 and toGoal.Unit or Vector3.new(0, 0, -1)

    local bestPoint = nil
    local bestScore = -math.huge
    for step = 0, 7 do
        local angle = step * (math.pi / 4)
        local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
        local hitMid = Workspace:Raycast(Vector3.new(rootPos.X, baseY + 1.5, rootPos.Z), dir * 10, rayParams)
        local hitLow = Workspace:Raycast(Vector3.new(rootPos.X, baseY + 0.5, rootPos.Z), dir * 10, rayParams)
        local clearDist = 10
        if hitMid then
            clearDist = math.min(clearDist, hitMid.Distance)
        end
        if hitLow then
            clearDist = math.min(clearDist, hitLow.Distance)
        end
        if clearDist >= 4.5 then
            local walkDist = clearDist < 6 and (clearDist - 1.0) or math.clamp(clearDist - 1.5, 6, 10)
            local score = clearDist + (dir:Dot(goalDir) * 1.5)
            if score > bestScore then
                bestScore = score
                local px = rootPos.X + dir.X * walkDist
                local pz = rootPos.Z + dir.Z * walkDist
                bestPoint = Vector3.new(px, snapGroundY(px, pz, rootPos.Y), pz)
            end
        end
    end
    return bestPoint
end

local function simplifyWaypoints(rawWaypoints)
    local count = #rawWaypoints
    if count <= 2 then
        local simple = {}
        for i = 1, count do
            local wp = rawWaypoints[i]
            table.insert(simple, { Position = wp.Position, Action = wp.Action, rawIndex = i })
        end
        return simple
    end
    local pruned = {
        { Position = rawWaypoints[1].Position, Action = rawWaypoints[1].Action, rawIndex = 1 },
    }
    for i = 2, count - 1 do
        local wp = rawWaypoints[i]
        local entry = { Position = wp.Position, Action = wp.Action, rawIndex = i }
        if wp.Action == Enum.PathWaypointAction.Jump then
            table.insert(pruned, entry)
        else
            local prevPos = pruned[#pruned].Position
            if flatDistance(prevPos, wp.Position) >= 18 then
                table.insert(pruned, entry)
            else
                local nextPos = rawWaypoints[i + 1].Position
                local v1 = Vector3.new(wp.Position.X - prevPos.X, 0, wp.Position.Z - prevPos.Z)
                local v2 = Vector3.new(nextPos.X - wp.Position.X, 0, nextPos.Z - wp.Position.Z)
                if v1.Magnitude > 0.05 and v2.Magnitude > 0.05 then
                    local dot = math.clamp(v1.Unit:Dot(v2.Unit), -1, 1)
                    if math.acos(dot) >= 0.10 then
                        table.insert(pruned, entry)
                    end
                else
                    table.insert(pruned, entry)
                end
            end
        end
    end
    local lastWp = rawWaypoints[count]
    table.insert(pruned, { Position = lastWp.Position, Action = lastWp.Action, rawIndex = count })
    return pruned
end

local function resolveWalkablePos(pos)
    local x = pos.X
    local z = pos.Z
    if math.abs(z - SOUTH_FACADE_Z) < FACADE_Z_TOL then
        z = z - SIDEWALK_OFFSET
    elseif math.abs(z - NORTH_FACADE_Z) < FACADE_Z_TOL then
        z = z + SIDEWALK_OFFSET
    end
    local groundY = snapGroundY(x, z, pos.Y)
    return Vector3.new(x, groundY, z)
end

local function tryDirectPath(agentParams, startPos, goalPos)
    local path = PathfindingService:CreatePath(agentParams)
    local computeOk = pcall(function()
        path:ComputeAsync(startPos, goalPos)
    end)
    if computeOk and path.Status == Enum.PathStatus.Success then
        return path
    end
    return nil
end

local function computePathWithOffsets(startPos, goalPos)
    local directPath = tryDirectPath(PATH_AGENT_PARAMS, startPos, goalPos)
    if directPath then
        return directPath
    end
    local narrowPath = tryDirectPath(PATH_AGENT_PARAMS_NARROW, startPos, goalPos)
    if narrowPath then
        return narrowPath
    end
    for _, offset in ipairs(SIDEWALK_OFFSETS) do
        local cx = goalPos.X + offset.X
        local cz = goalPos.Z + offset.Z
        local candidate = Vector3.new(cx, snapGroundY(cx, cz, goalPos.Y), cz)
        local altPath = tryDirectPath(PATH_AGENT_PARAMS, startPos, candidate)
        if altPath then
            return altPath
        end
    end
    for _, offset in ipairs(SIDEWALK_OFFSETS) do
        local cx = goalPos.X + offset.X
        local cz = goalPos.Z + offset.Z
        local candidate = Vector3.new(cx, snapGroundY(cx, cz, goalPos.Y), cz)
        local altNarrowPath = tryDirectPath(PATH_AGENT_PARAMS_NARROW, startPos, candidate)
        if altNarrowPath then
            return altNarrowPath
        end
    end
    return nil
end

local function hasReachedLeg(curPos, legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg)
    if (curPos - finalTargetPos).Magnitude <= finalArriveDist then
        return true
    end
    if isFinalLeg then
        return flatDistance(curPos, finalGoal) <= math.max(2.5, math.min(finalArriveDist, 3.5))
            and math.abs(curPos.Y - finalGoal.Y) <= 5.5
    end
    return flatDistance(curPos, legGoal) <= legArriveDist
        and math.abs(curPos.Y - legGoal.Y) <= 5.5
end

local function walkDirectLeg(legGoal, legArriveDist, deadline, isDescending, noJump)
    local directTimeout = noJump and 2.8 or 4.5
    local directDeadline = math.min(deadline, os.clock() + directTimeout)
    local _, initHum, initRoot = getCharacterParts()
    if not initHum or not initRoot or not initRoot.Parent then
        return false, "lost Humanoid"
    end
    local origSpeed = initHum.WalkSpeed
    descendingActive = (isDescending == true)
    if descendingActive and origSpeed > 16 then
        pcall(function()
            initHum.WalkSpeed = 16
        end)
    end

    local function restoreSpeed()
        local wasDescending = descendingActive
        descendingActive = false
        if wasDescending then
            local _, curHum = getCharacterParts()
            local targetHum = curHum or initHum
            if targetHum and targetHum.Parent then
                pcall(function()
                    targetHum.WalkSpeed = origSpeed
                end)
            end
        end
    end

    local lastCheckPos = initRoot.Position
    local lastCheckAt = os.clock()
    local stuckCount = 0
    local reached = false
    local ok, err = pcall(function()
        while os.clock() < directDeadline and not isAborted() do
            local _, curHum, curRoot = getCharacterParts()
            if not curHum or not curRoot or not curRoot.Parent then
                error("lost Humanoid")
            end
            if descendingActive and curHum.WalkSpeed > 16 then
                curHum.WalkSpeed = 16
            end
            if curHum.Sit then
                curHum.Sit = false
                curHum:ChangeState(Enum.HumanoidStateType.GettingUp)
            end
            local curPos = curRoot.Position
            if flatDistance(curPos, legGoal) <= legArriveDist and math.abs(curPos.Y - legGoal.Y) <= 4.0 then
                reached = true
                return
            end
            curHum:MoveTo(legGoal)

            local now = os.clock()
            if (now - lastCheckAt) >= 0.7 then
                if (curPos - lastCheckPos).Magnitude < 0.6 then
                    stuckCount = stuckCount + 1
                    local toGoal = Vector3.new(legGoal.X - curPos.X, 0, legGoal.Z - curPos.Z)
                    local dir = toGoal.Magnitude > 0.1 and toGoal.Unit or curRoot.CFrame.LookVector
                    local sideSign = (stuckCount % 2 == 1) and 1 or -1
                    local sideVec = Vector3.new(-dir.Z * sideSign, 0, dir.X * sideSign)
                    if not isDescending and not noJump then
                        safeJump(curHum)
                    end
                    curHum:MoveTo(curPos + sideVec * 3.5)
                    task.wait(0.20)
                    curHum:MoveTo(legGoal)
                end
                lastCheckPos = curPos
                lastCheckAt = now
            end
            task.wait(0.06)
        end
    end)

    restoreSpeed()

    if reached then
        return true
    end
    if not ok then
        return false, tostring(err)
    end
    if isAborted() then
        return false, "aborted"
    end
    return false, "direct_blocked"
end

local function walkSingleLeg(legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg, deadline)
    local retries = 0
    local maxRetries = 3
    local recoveries = 0
    local maxRecoveries = 3

    while os.clock() < deadline and not isAborted() do
        local _, curHum, curRoot = getCharacterParts()
        if not curHum or not curRoot or not curRoot.Parent then
            return false, "lost Humanoid"
        end
        if curHum.Sit then
            curHum.Sit = false
        end

        if hasReachedLeg(curRoot.Position, legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg) then
            if isFinalLeg then
                curHum:MoveTo(curRoot.Position)
            end
            return true
        end

        if isFinalLeg and flatDistance(curRoot.Position, legGoal) <= 12 and hasClearLineOfSight(curRoot.Position, legGoal) then
            curHum:MoveTo(legGoal)
            local losDeadline = math.min(deadline, os.clock() + 3.0)
            local lastCheckPos = curRoot.Position
            local lastCheckAt = os.clock()
            local losBlocked = false

            while os.clock() < losDeadline and not isAborted() do
                local _, loopHum, loopRoot = getCharacterParts()
                if not loopHum or not loopRoot then
                    return false, "lost Humanoid"
                end
                if loopHum.Sit then
                    loopHum.Sit = false
                    loopHum:ChangeState(Enum.HumanoidStateType.GettingUp)
                end
                if hasReachedLeg(loopRoot.Position, legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg) then
                    loopHum:MoveTo(loopRoot.Position)
                    return true
                end
                loopHum:MoveTo(legGoal)

                local now = os.clock()
                if (now - lastCheckAt) >= 0.65 then
                    local moved = flatDistance(loopRoot.Position, lastCheckPos)
                    lastCheckPos = loopRoot.Position
                    lastCheckAt = now
                    if moved < 0.75 then
                        losBlocked = true
                        break
                    end
                end
                task.wait(0.03)
            end

            if not losBlocked and isAborted() then
                return false, "aborted"
            end
        end

        local path = computePathWithOffsets(curRoot.Position, legGoal)
        if path then
            local waypoints = simplifyWaypoints(path:GetWaypoints())
            local recompute = false
            local currentRawIdx = waypoints[2] and waypoints[2].rawIndex or 2
            local blockedConn = path.Blocked:Connect(function(blockedIdx)
                if blockedIdx >= currentRawIdx and blockedIdx <= (currentRawIdx + 12) then
                    recompute = true
                end
            end)
            local function disconnectBlocked()
                if blockedConn then
                    pcall(function()
                        blockedConn:Disconnect()
                    end)
                    blockedConn = nil
                end
            end

            for idx = 2, #waypoints do
                local wp = waypoints[idx]
                currentRawIdx = wp.rawIndex or idx
                if os.clock() >= deadline or isAborted() then
                    disconnectBlocked()
                    return false, isAborted() and "aborted" or "walk timeout"
                end

                local _, stepHum, stepRoot = getCharacterParts()
                if not stepHum or not stepRoot then
                    disconnectBlocked()
                    return false, "lost Humanoid"
                end
                if hasReachedLeg(stepRoot.Position, legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg) then
                    if isFinalLeg then
                        stepHum:MoveTo(stepRoot.Position)
                    end
                    disconnectBlocked()
                    return true
                end

                if wp.Action == Enum.PathWaypointAction.Jump and shouldJumpForWaypoint(stepRoot.Position, wp.Position) then
                    safeJump(stepHum)
                end
                stepHum:MoveTo(wp.Position)

                local segDist = flatDistance(stepRoot.Position, wp.Position)
                local curSpd = math.max(10, stepHum.WalkSpeed)
                local wpTimeout = math.clamp((segDist / curSpd) * 1.8 + 1.5, 2.5, 8.0)
                local wpDeadline = math.min(deadline, os.clock() + wpTimeout)
                local lastMoveToAt = os.clock()
                local lastCheckPos = stepRoot.Position
                local lastCheckAt = os.clock()
                local stuckCount = 0

                while os.clock() < wpDeadline and not isAborted() and not recompute do
                    local _, loopHum, loopRoot = getCharacterParts()
                    if not loopHum or not loopRoot then
                        disconnectBlocked()
                        return false, "lost Humanoid"
                    end
                    if loopHum.Sit then
                        loopHum.Sit = false
                        loopHum:ChangeState(Enum.HumanoidStateType.GettingUp)
                    end
                    if hasReachedLeg(loopRoot.Position, legGoal, legArriveDist, finalTargetPos, finalGoal, finalArriveDist, isFinalLeg) then
                        if isFinalLeg then
                            loopHum:MoveTo(loopRoot.Position)
                        end
                        disconnectBlocked()
                        return true
                    end

                    local wpTol = math.clamp(loopHum.WalkSpeed * 0.14, 2.5, 6.0)
                    if flatDistance(wp.Position, loopRoot.Position) <= wpTol then
                        break
                    end

                    local now = os.clock()
                    if (now - lastMoveToAt) >= 1.5 then
                        loopHum:MoveTo(wp.Position)
                        lastMoveToAt = now
                    end
                    if (now - lastCheckAt) >= 0.45 then
                        local moved = flatDistance(loopRoot.Position, lastCheckPos)
                        lastCheckPos = loopRoot.Position
                        lastCheckAt = now
                        if moved < 0.6 then
                            stuckCount = stuckCount + 1
                            local toWp = Vector3.new(wp.Position.X - loopRoot.Position.X, 0, wp.Position.Z - loopRoot.Position.Z)
                            local dir = toWp.Magnitude > 0.1 and toWp.Unit or loopRoot.CFrame.LookVector
                            local sideSign = ((retries + stuckCount) % 2 == 0) and 1 or -1
                            local sideVec = Vector3.new(-dir.Z * sideSign, 0, dir.X * sideSign)
                            if stuckCount == 1 then
                                loopHum:MoveTo(loopRoot.Position + sideVec * 4)
                                task.wait(0.20)
                                loopHum:MoveTo(wp.Position)
                            else
                                safeJump(loopHum)
                                loopHum:MoveTo(loopRoot.Position + sideVec * 6 - dir * 1.5)
                                task.wait(0.35)
                                recompute = true
                                break
                            end
                        end
                    end
                    task.wait(0.03)
                end

                if recompute then
                    break
                end
            end

            disconnectBlocked()

            if not recompute then
                local _, endHum, endRoot = getCharacterParts()
                if endRoot then
                    if hasReachedLeg(endRoot.Position, legGoal, legArriveDist + 2, finalTargetPos, finalGoal, finalArriveDist + 2, isFinalLeg) then
                        if isFinalLeg and endHum then
                            endHum:MoveTo(endRoot.Position)
                        end
                        return true
                    end
                end
            end
        end

        retries = retries + 1
        if retries > maxRetries then
            local _, finalHum, finalRoot = getCharacterParts()
            if finalRoot and hasReachedLeg(finalRoot.Position, legGoal, legArriveDist + 2, finalTargetPos, finalGoal, finalArriveDist + 2, isFinalLeg) then
                if isFinalLeg and finalHum then
                    finalHum:MoveTo(finalRoot.Position)
                end
                return true
            end
            if finalRoot and finalHum and recoveries < maxRecoveries and os.clock() < deadline then
                local escapePos = findClearEscapePoint(finalRoot.Position, legGoal)
                if escapePos then
                    recoveries = recoveries + 1
                    Watcher.recordAction("pathfind_recover", {
                        dist = math.floor(flatDistance(finalRoot.Position, legGoal)),
                        leg = isFinalLeg and "final" or "mid",
                        attempt = recoveries,
                    })
                    local escapeDeadline = math.min(deadline, os.clock() + 1.0)
                    finalHum:MoveTo(escapePos)
                    while os.clock() < escapeDeadline and not isAborted() do
                        local _, escHum, escRoot = getCharacterParts()
                        if not escHum or not escRoot then
                            break
                        end
                        if flatDistance(escRoot.Position, escapePos) <= 2.5 then
                            break
                        end
                        escHum:MoveTo(escapePos)
                        task.wait(0.05)
                    end
                    retries = 0
                end
            end
            if retries > maxRetries then
                return false, "walk pathfind failed"
            end
        end
        task.wait(0.2)
    end

    return false, isAborted() and "aborted" or "walk timeout"
end

local function runWalkLegs(legs, finalTargetPos, finalGoal, arriveDist)
    local _, hum, root = getCharacterParts()
    if not hum or not root or not root.Parent then
        return false, "missing Humanoid"
    end

    walkingPath = true
    local ok, reached, reason = pcall(function()
        local totalDist = 0
        local prev = root.Position
        for _, leg in ipairs(legs) do
            totalDist = totalDist + flatDistance(prev, leg.goal)
            prev = leg.goal
        end

        local walkTimeout = math.clamp((totalDist / 10) + 15, 20, 90)
        local deadline = os.clock() + walkTimeout

        for _, leg in ipairs(legs) do
            local legOk, legErr
            if leg.direct == true then
                legOk, legErr = walkDirectLeg(leg.goal, leg.tol, deadline, leg.descending, leg.noJump)
                if not legOk and leg.fallbackToPathfind then
                    legOk, legErr = walkSingleLeg(leg.goal, leg.tol, finalTargetPos, finalGoal, arriveDist, leg.isFinal, deadline)
                end
            else
                legOk, legErr = walkSingleLeg(leg.goal, leg.tol, finalTargetPos, finalGoal, arriveDist, leg.isFinal, deadline)
            end
            if not legOk then
                return false, legErr
            end
        end

        return true
    end)
    descendingActive = false
    walkingPath = false

    if not ok then
        return false, tostring(reached)
    end
    return reached, reason
end

local function travelWalkPathfind(targetPos, arriveDist, timeoutSec, opts)
    local _, hum, root = getCharacterParts()
    if not hum or not root or not root.Parent then
        return false, "missing Humanoid"
    end
    standUpIfSeated(hum)

    local finalGoal = (type(opts) == "table" and opts.exactGoal == true)
        and Vector3.new(targetPos.X, snapGroundY(targetPos.X, targetPos.Z, targetPos.Y), targetPos.Z)
        or resolveWalkablePos(targetPos)
    local startPos = root.Position
    local horizDist = flatDistance(startPos, finalGoal)
    local legs = {}

    local outsideDoor, insideDoor, doorX, frontZ, inwardZ = Movement.getCafeDoorWaypoints()
    local exitingCafe = Movement.isInsideMyLot()
        and frontZ ~= nil and inwardZ ~= nil
        and ((targetPos.Z - frontZ) * inwardZ < -2)
        and insideDoor ~= nil and outsideDoor ~= nil and doorX ~= nil

    if exitingCafe then
        local curFloor = Movement.getCurrentFloor()
        local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
        if curFloor > 1 and myLotId then
            appendStairLegs(legs, myLotId, curFloor, 1)
        end
        local roadExit = Vector3.new(doorX, snapRoadY(doorX, MAIN_ROAD_Z), MAIN_ROAD_Z)
        table.insert(legs, { goal = insideDoor, tol = 3.5, isFinal = false })
        table.insert(legs, { goal = outsideDoor, tol = 3.5, isFinal = false, direct = true, noJump = true, fallbackToPathfind = true })
        table.insert(legs, { goal = roadExit, tol = 6, isFinal = false })
    elseif Movement.isInsideMyLot() then
        local curFloor = Movement.getCurrentFloor()
        local targetFloor = getFloorFromY(targetPos.Y)
        local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
        if curFloor ~= targetFloor and myLotId then
            appendStairLegs(legs, myLotId, curFloor, targetFloor)
        end
    end

    if horizDist > CORRIDOR_DIST_THRESHOLD and math.abs(finalGoal.X - startPos.X) > 45 then
        if not exitingCafe and math.abs(startPos.Z - MAIN_ROAD_Z) > 12 then
            local legStart = Vector3.new(startPos.X, snapRoadY(startPos.X, MAIN_ROAD_Z), MAIN_ROAD_Z)
            table.insert(legs, { goal = legStart, tol = 6, isFinal = false })
        end
        local legAlong = Vector3.new(finalGoal.X, snapRoadY(finalGoal.X, MAIN_ROAD_Z), MAIN_ROAD_Z)
        table.insert(legs, { goal = legAlong, tol = 6, isFinal = false })
    end
    table.insert(legs, { goal = finalGoal, tol = arriveDist, isFinal = true })

    return runWalkLegs(legs, targetPos, finalGoal, arriveDist)
end

local function goToUnlocked(targetPos, mode, arriveDist, timeoutSec, opts)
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
        return travelWalkPathfind(pos, distTol, timeout, opts)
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

function Movement.isWalkingPath()
    return walkingPath == true
end

function Movement.getActiveWalkSpeed()
    if descendingActive then
        return 16
    end
    return tonumber(Config.get("m_walk_speed")) or 36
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

local function getMyLotGeometry()
    local lot = Movement.getMyLotFolder()
    if not lot then
        return nil, nil, nil, nil, nil, nil
    end
    local objects = lot:FindFirstChild("Objects")
    local opDesk = objects and objects:FindFirstChild("operator_desk")
    local deskPos = Movement.getInstancePosition(opDesk)
    local shell = lot:FindFirstChild("Shell")
    local openSign = shell and shell:FindFirstChild("OpenSign")
    local signPos = Movement.getInstancePosition(openSign)
    local inwardZ = (deskPos and signPos)
        and ((deskPos.Z >= signPos.Z) and 1 or -1)
        or ((deskPos and deskPos.Z < -25) and -1 or 1)
    local frontZ = signPos and signPos.Z or (inwardZ == 1 and 0 or -49.7)
    local doorX = deskPos and (deskPos.X - 5.6 * inwardZ) or (signPos and (signPos.X - 4.1 * inwardZ) or nil)
    return lot, deskPos, signPos, inwardZ, frontZ, doorX
end

function Movement.getMyLotCenter()
    local lot, deskPos, signPos, inwardZ = getMyLotGeometry()
    if not lot then
        return nil
    end

    if deskPos then
        return deskPos + Vector3.new(0, 1.5, 3 * inwardZ)
    end

    if signPos then
        return signPos + Vector3.new(0, 0, 8 * inwardZ)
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

function Movement.getCafeDoorWaypoints()
    local lot, _, _, inwardZ, frontZ, doorX = getMyLotGeometry()
    if not lot or not doorX or not frontZ or not inwardZ then
        return nil, nil, nil, nil, nil
    end
    local outZ = frontZ - 4.0 * inwardZ
    local inZ = frontZ + 5.0 * inwardZ
    local outsideDoor = Vector3.new(doorX, snapGroundY(doorX, outZ, 3.2), outZ)
    local insideDoor = Vector3.new(doorX, snapGroundY(doorX, inZ, 3.2), inZ)
    return outsideDoor, insideDoor, doorX, frontZ, inwardZ
end

function Movement.getCurrentFloor()
    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return 1
    end
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
    local Layout = getLayoutModule()
    if myLotId ~= nil and Layout and type(Layout.toLot) == "function" and type(Layout.floorOfY) == "function" then
        local ok, lp = pcall(Layout.toLot, myLotId, root.Position)
        if ok and lp then
            local okF, fl = pcall(Layout.floorOfY, lp.Y)
            if okF and type(fl) == "number" then
                return fl
            end
        end
    end
    return getFloorFromY(root.Position.Y)
end

function Movement.isInsideMyLot()
    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return false
    end
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
    local Layout = getLayoutModule()
    if myLotId ~= nil and Layout and type(Layout.toLot) == "function" then
        local ok, lp = pcall(Layout.toLot, myLotId, root.Position)
        if ok and lp then
            return lp.X >= -0.5 and lp.X <= 20.5 and lp.Z >= 0.2 and lp.Z <= 13.5
        end
    end
    local lot, _, _, inwardZ, frontZ = getMyLotGeometry()
    if not lot or not frontZ or not inwardZ then
        return false
    end
    local center = Movement.getMyLotCenter()
    if not center then
        return false
    end
    return ((root.Position.Z - frontZ) * inwardZ) >= 1.5 and math.abs(root.Position.X - center.X) <= 60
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

function Movement.goTo(targetPos, mode, arriveDist, timeoutSec, opts)
    if not acquireLock(5.0) then
        return false, "movement mutex timeout"
    end
    local ok, res, reason = pcall(goToUnlocked, targetPos, mode, arriveDist, timeoutSec, opts)
    releaseLock()
    if not ok then
        return false, tostring(res)
    end
    return res, reason
end

local RETURN_INTERACT_EXCLUDES = {
    Cook = true,
    Switch = true,
    OpenSign = true,
    LikeSign = true,
    Visitor = true,
    operator_desk = true,
}

local function isExcludedReturnPrompt(prompt)
    local cur = prompt
    while cur and cur ~= Workspace do
        if RETURN_INTERACT_EXCLUDES[cur.Name] then
            return true
        end
        cur = cur.Parent
    end
    return false
end

function Movement.getReturnDestination()
    local destName = Config.get("m_return_dest") or "Floor 3 (Home)"
    local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
    local Layout = getLayoutModule()

    if destName == "Custom Spot" then
        local custom = Config.get("m_return_custom")
        if type(custom) == "table" and tonumber(custom.x) and tonumber(custom.y) and tonumber(custom.z) then
            local pos = Vector3.new(tonumber(custom.x), tonumber(custom.y), tonumber(custom.z))
            return pos, tonumber(custom.floor) or getFloorFromY(pos.Y)
        elseif typeof(custom) == "Vector3" then
            return custom, getFloorFromY(custom.Y)
        end
    end

    if destName == "Cafe Door" then
        local _, insideDoor = Movement.getCafeDoorWaypoints()
        if insideDoor then
            return insideDoor, 1
        end
    end

    local targetFloor = 1
    if destName == "Floor 2" then
        targetFloor = 2
    elseif destName == "Floor 3 (Home)" then
        targetFloor = 3
    end

    if myLotId ~= nil and Layout and type(Layout.lotPoint) == "function" then
        local gridY = (type(Layout.floorY) == "function" and Layout.floorY(targetFloor) or ((targetFloor - 1) * 3.2)) + 0.5
        local targetZ = (targetFloor == 3) and 8.5 or 6.5
        local ok, pt = pcall(Layout.lotPoint, myLotId, 10, gridY, targetZ)
        if ok and typeof(pt) == "Vector3" then
            return pt, targetFloor
        end
    end

    local center = Movement.getMyLotCenter()
    if center then
        if targetFloor == 1 then
            return center, 1
        end
        local fallbackY = (targetFloor == 3) and 25.6 or 14.4
        return Vector3.new(center.X, fallbackY, center.Z), targetFloor
    end
    return nil, 1
end

function Movement.isNearReturnSpot(tol)
    local _, _, root = getCharacterParts()
    if not root or not root.Parent then
        return false
    end
    local dest = Movement.getReturnDestination()
    if not dest then
        return false
    end
    local distTol = tonumber(tol) or 10
    return (root.Position - dest).Magnitude <= distTol and math.abs(root.Position.Y - dest.Y) <= 5
end

function Movement.interactNearReturnSpot()
    local _, hum, root = getCharacterParts()
    if not hum or not root or not root.Parent then
        return false
    end
    local lot = Movement.getMyLotFolder()
    local dest = Movement.getReturnDestination()
    if not lot or not dest then
        return false
    end

    local bestSeat = nil
    local bestSeatDist = math.huge
    local bestPrompt = nil
    local bestPromptDist = math.huge

    for _, desc in ipairs(lot:GetDescendants()) do
        if desc:IsA("Seat") and desc.Occupant == nil then
            local pos = desc.Position
            if math.abs(pos.Y - dest.Y) <= 5 then
                local d = (pos - dest).Magnitude
                if d <= 22 and d < bestSeatDist then
                    bestSeat = desc
                    bestSeatDist = d
                end
            end
        elseif desc:IsA("ProximityPrompt") and desc.Enabled and not isExcludedReturnPrompt(desc) then
            local pos = Movement.getPromptPosition(desc)
            if pos and math.abs(pos.Y - dest.Y) <= 5 then
                local d = (pos - dest).Magnitude
                if d <= 22 and d < bestPromptDist then
                    bestPrompt = desc
                    bestPromptDist = d
                end
            end
        end
    end

    if bestSeat then
        local seatPrompt = bestSeat:FindFirstChildOfClass("ProximityPrompt")
            or (bestSeat.Parent and bestSeat.Parent:FindFirstChildOfClass("ProximityPrompt"))
        Movement.goTo(bestSeat.Position, Config.get("m_cafe"), 4, 8)
        if seatPrompt and seatPrompt.Enabled then
            return Movement.firePromptDirect(seatPrompt)
        end
        pcall(function()
            bestSeat:Sit(hum)
        end)
        return true
    end

    if bestPrompt then
        local pPos = Movement.getPromptPosition(bestPrompt)
        if pPos then
            Movement.goTo(pPos, Config.get("m_cafe"), 4, 8)
        end
        return Movement.firePromptDirect(bestPrompt)
    end
    return false
end

function Movement.goToReturnSpot(mode, force)
    if not force and Config.get("m_return_cafe") ~= true then
        return false
    end
    local dest, targetFloor = Movement.getReturnDestination()
    if not dest then
        return false
    end

    local travelMode = mode or Config.get("m_cafe")
    local okMove, moveReason = false, nil

    if travelMode == "Walk (Pathfind)" then
        local myLotId = LocalPlayer and LocalPlayer:GetAttribute("LotId")
        local insideNow = Movement.isInsideMyLot()
        local outsideDoor, insideDoor, doorX = Movement.getCafeDoorWaypoints()
        if (not insideNow and outsideDoor and insideDoor and doorX) or insideNow then
            if not acquireLock(5.0) then
                return false, "movement mutex timeout"
            end
            local ok, res, reason = pcall(function()
                local _, hum, root = getCharacterParts()
                if not root or not root.Parent then
                    return false, "missing HumanoidRootPart"
                end
                standUpIfSeated(hum)
                local startPos = root.Position
                local finalGoal = resolveWalkablePos(dest)
                local legs = {}

                if not insideNow then
                    local roadEntry = Vector3.new(doorX, snapRoadY(doorX, MAIN_ROAD_Z), MAIN_ROAD_Z)
                    if flatDistance(startPos, roadEntry) > CORRIDOR_DIST_THRESHOLD and math.abs(doorX - startPos.X) > 45 then
                        if math.abs(startPos.Z - MAIN_ROAD_Z) > 12 then
                            local startRoad = Vector3.new(startPos.X, snapRoadY(startPos.X, MAIN_ROAD_Z), MAIN_ROAD_Z)
                            table.insert(legs, { goal = startRoad, tol = 6, isFinal = false })
                        end
                    end
                    table.insert(legs, { goal = roadEntry, tol = 6, isFinal = false })
                    table.insert(legs, { goal = outsideDoor, tol = 3.5, isFinal = false })
                    table.insert(legs, { goal = insideDoor, tol = 3.5, isFinal = false, direct = true, noJump = true, fallbackToPathfind = true })
                    if targetFloor > 1 and myLotId then
                        appendStairLegs(legs, myLotId, 1, targetFloor)
                    end
                else
                    local curFloor = Movement.getCurrentFloor()
                    if curFloor ~= targetFloor and myLotId then
                        appendStairLegs(legs, myLotId, curFloor, targetFloor)
                    end
                end

                table.insert(legs, { goal = finalGoal, tol = 6, isFinal = true })
                return runWalkLegs(legs, dest, finalGoal, 6)
            end)
            releaseLock()
            if not ok then
                return false, tostring(res)
            end
            okMove, moveReason = res, reason
        else
            okMove, moveReason = Movement.goTo(dest, travelMode, 6, 15)
        end
    else
        okMove, moveReason = Movement.goTo(dest, travelMode, 6, 15)
    end

    if okMove and Config.get("m_return_interact") == true then
        Movement.interactNearReturnSpot()
    end
    return okMove, moveReason
end

function Movement.returnToCafe(mode)
    return Movement.goToReturnSpot(mode)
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
