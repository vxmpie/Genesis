-- --- Services ---
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")

-- --- Constants ---
local SKY_PAD_NAME = "GenesisSkyPad"
local SKY_PAD_SIZE = Vector3.new(14, 1, 14)
local BOUNDS_CACHE_TTL = 30.0
local BASE_WORLD_BOUNDS = {
    minX = -3800,
    maxX = 1800,
    minY = -100,
    maxY = 15750,
    minZ = -3300,
    maxZ = 2300,
}
local FALLBACK_SKY_PERCH_POS = Vector3.new(-400, 4200, 200)

-- --- Module ---
local Movement = {}
local skyPad = nil
local noclipEnabled = false
local noclipConn = nil
local noclipOriginalCollide = {}
local cachedBounds = nil
local cachedBoundsAt = 0
local lastNativeSkillTpAt = 0
local airborneFlySyncHandler = nil
local lastAirborneFlyActive = false

local function getSafeFloorY()
    local fpdh = tonumber(Workspace.FallenPartsDestroyHeight)
    if not fpdh or fpdh ~= fpdh then
        fpdh = -500
    end
    return fpdh + 25
end

local function notifyAirborneFlySync(active)
    local want = active == true
    if want == lastAirborneFlyActive then
        return
    end
    lastAirborneFlyActive = want
    if type(airborneFlySyncHandler) == "function" then
        pcall(airborneFlySyncHandler, want)
    end
end

local function computeMaxNativeSkillTpRange(ms)
    local baseRange = 0
    if ms >= 10e6 then
        baseRange = 1850
    elseif ms >= 1e6 then
        baseRange = 920
    elseif ms >= 100e3 then
        baseRange = 95
    else
        return 0
    end
    local eqW = 0
    local okW, wVal = pcall(State.getServerMovementStats)
    if okW and type(wVal) == "number" then
        eqW = wVal
    end
    local weightScale = 1.0
    if eqW > 0 then
        weightScale = math.max(0.25, 1.0 / (1.0 + (eqW * 0.25)))
    end
    return baseRange * weightScale * 0.90
end

function Movement.setAirborneFlySyncHandler(fn)
    airborneFlySyncHandler = type(fn) == "function" and fn or nil
    lastAirborneFlyActive = false
end

-- --- Noclip Management ---
function Movement.setNoclip(enabled)
    local want = enabled == true
    if want then
        if noclipEnabled and noclipConn then
            return
        end
        noclipEnabled = true
        if not noclipConn then
            noclipConn = RunService.Stepped:Connect(function()
                if not noclipEnabled then
                    return
                end
                local char = State.getCharacter()
                if not char then
                    return
                end
                for part in pairs(noclipOriginalCollide) do
                    if not part or not part.Parent or not part:IsDescendantOf(char) then
                        noclipOriginalCollide[part] = nil
                    end
                end
                for _, inst in ipairs(char:GetDescendants()) do
                    if inst:IsA("BasePart") then
                        if noclipOriginalCollide[inst] == nil then
                            noclipOriginalCollide[inst] = inst.CanCollide
                        end
                        if inst.CanCollide then
                            inst.CanCollide = false
                        end
                    end
                end
            end)
        end
        return
    end

    noclipEnabled = false
    if noclipConn then
        pcall(function()
            noclipConn:Disconnect()
        end)
        noclipConn = nil
    end
    for part, wasCollide in pairs(noclipOriginalCollide) do
        if part and part.Parent and part:IsA("BasePart") then
            pcall(function()
                part.CanCollide = wasCollide
            end)
        end
    end
    noclipOriginalCollide = {}
end

-- --- Sky Platform Management ---
local function ensureSkyPad()
    if skyPad then
        skyPad.CanCollide = true
        if skyPad.Parent ~= Workspace then
            skyPad.Parent = Workspace
        end
        return skyPad
    end
    local existing = Workspace:FindFirstChild(SKY_PAD_NAME)
    if existing and existing:IsA("BasePart") then
        skyPad = existing
        skyPad.CanCollide = true
        return skyPad
    end
    local part = Instance.new("Part")
    part.Name = SKY_PAD_NAME
    part.Size = SKY_PAD_SIZE
    part.Anchored = true
    part.CanCollide = true
    part.Transparency = 1
    part.TopSurface = Enum.SurfaceType.Smooth
    part.BottomSurface = Enum.SurfaceType.Smooth
    part.Parent = Workspace
    skyPad = part
    return skyPad
end

function Movement.hideSkyPad()
    if skyPad then
        pcall(function()
            skyPad.CanCollide = false
            skyPad.Parent = nil
        end)
    end
    notifyAirborneFlySync(false)
end

-- --- Dynamic World Bounds & Sky Perch ---
local function expandBoundsWithPos(bounds, pos)
    if typeof(pos) ~= "Vector3" then
        return
    end
    if pos.X - 500 < bounds.minX then
        bounds.minX = pos.X - 500
    end
    if pos.X + 500 > bounds.maxX then
        bounds.maxX = pos.X + 500
    end
    if pos.Z - 500 < bounds.minZ then
        bounds.minZ = pos.Z - 500
    end
    if pos.Z + 500 > bounds.maxZ then
        bounds.maxZ = pos.Z + 500
    end
    if pos.Y + 500 > bounds.maxY then
        bounds.maxY = pos.Y + 500
    end
    local floorY = getSafeFloorY()
    if pos.Y >= floorY and (pos.Y - 20) < bounds.minY then
        bounds.minY = math.max(floorY, pos.Y - 20)
    end
end

function Movement.invalidateBoundsCache()
    cachedBounds = nil
    cachedBoundsAt = 0
end

function Movement.getWorldBounds()
    local now = os.clock()
    if cachedBounds and (now - cachedBoundsAt) < BOUNDS_CACHE_TTL then
        return cachedBounds
    end
    local bounds = {
        minX = BASE_WORLD_BOUNDS.minX,
        maxX = BASE_WORLD_BOUNDS.maxX,
        minY = BASE_WORLD_BOUNDS.minY,
        maxY = BASE_WORLD_BOUNDS.maxY,
        minZ = BASE_WORLD_BOUNDS.minZ,
        maxZ = BASE_WORLD_BOUNDS.maxZ,
    }
    pcall(function()
        local sz = Registry.getSafeZonePart()
        if sz and sz:IsA("BasePart") then
            expandBoundsWithPos(bounds, sz.Position)
        end
        for _, statKey in ipairs({ "FS", "BT", "PP" }) do
            for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
                if area and area.part and area.part:IsA("BasePart") then
                    expandBoundsWithPos(bounds, area.part.Position)
                end
            end
        end
        for _, z in ipairs(Registry.getMonsterZones()) do
            if z and typeof(z.position) == "Vector3" then
                expandBoundsWithPos(bounds, z.position)
            end
        end
        for _, npc in ipairs(Registry.getNPCs()) do
            if npc and typeof(npc.position) == "Vector3" then
                expandBoundsWithPos(bounds, npc.position)
            end
        end
    end)
    cachedBounds = bounds
    cachedBoundsAt = now
    return bounds
end

function Movement.getSkyPerchPos()
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        local bounds = Movement.getWorldBounds()
        local y = math.min(bounds.maxY - 500, math.max(4200, sz.Position.Y + 3800))
        return Vector3.new(sz.Position.X, y, sz.Position.Z)
    end
    return FALLBACK_SKY_PERCH_POS
end

function Movement.clampToWorldBounds(cf, allowLowY)
    if typeof(cf) ~= "CFrame" then
        return cf
    end
    local pos = cf.Position
    local bounds = Movement.getWorldBounds()
    local floorY = getSafeFloorY()
    local minY = math.max(floorY, allowLowY and floorY or bounds.minY)
    local cx = math.clamp(pos.X, bounds.minX, bounds.maxX)
    local cy = math.clamp(pos.Y, minY, bounds.maxY)
    local cz = math.clamp(pos.Z, bounds.minZ, bounds.maxZ)
    return (cf - pos) + Vector3.new(cx, cy, cz)
end

-- --- Core Teleport & Hover ---
function Movement.tpTo(targetCFrame, opts)
    if typeof(targetCFrame) ~= "CFrame" then
        return false
    end
    local hrp = State.getHRP()
    if not hrp then
        return false
    end
    local allowLowY = type(opts) == "table" and opts.allowLowY == true
    local safeCf = Movement.clampToWorldBounds(targetCFrame, allowLowY)
    local useSky = type(opts) == "table" and opts.skyPlatform == true
    if useSky then
        local pad = ensureSkyPad()
        pad.CFrame = CFrame.new(safeCf.Position - Vector3.new(0, 3.4, 0))
        notifyAirborneFlySync(true)
    else
        Movement.hideSkyPad()
    end

    local dist = (hrp.Position - safeCf.Position).Magnitude
    local now = os.clock()
    local ms = State.getStat("MS")
    local maxNativeRange = computeMaxNativeSkillTpRange(ms)
    local nativeCd = State.hasFastSkillSpeed() and 0.45 or 0.95
    local canNativeTp = Config.get("surv_native_skill_tp") == true
        and type(opts) == "table"
        and opts.allowNativeSkillTp == true
        and dist >= 80
        and maxNativeRange > 0
        and dist <= maxNativeRange
        and ms >= 100e3
        and State.getStat("MainQuestNo") >= 9
        and not State.isSoulAttacking
        and not State.isKillingIntentActive
        and (now - lastNativeSkillTpAt) >= nativeCd

    if canNativeTp then
        lastNativeSkillTpAt = now
        local tpPayload = useSky
            and { "Skill_Teleport", safeCf.Position, true }
            or { "Skill_Teleport", safeCf.Position }
        State.fireRemote(tpPayload, { priority = true })
        if opts.nonBlocking ~= true then
            task.wait(0.06)
        end
        local curHrp = State.getHRP()
        if curHrp and (curHrp.Position - safeCf.Position).Magnitude > 18 then
            pcall(function()
                curHrp.AssemblyLinearVelocity = Vector3.zero
                curHrp.AssemblyAngularVelocity = Vector3.zero
                curHrp.CFrame = safeCf
            end)
        end
        return true
    end

    pcall(function()
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
        hrp.CFrame = safeCf
    end)
    return true
end

function Movement.hoverAbove(pos, height)
    if typeof(pos) ~= "Vector3" then
        return false
    end
    Movement.setNoclip(false)
    local h = tonumber(height) or 26
    local hoverPos = pos + Vector3.new(0, h, 0)
    return Movement.tpTo(CFrame.new(hoverPos), { skyPlatform = true })
end

function Movement.tpToSkyPerch()
    Movement.setNoclip(false)
    return Movement.tpTo(CFrame.new(Movement.getSkyPerchPos()), { skyPlatform = true })
end

function Movement.isAtSkyPerch(tol)
    local hrp = State.getHRP()
    if not hrp then
        return false
    end
    return (hrp.Position - Movement.getSkyPerchPos()).Magnitude <= (tonumber(tol) or 80)
end

function Movement.tpToSafeZone()
    Movement.setNoclip(false)
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        return Movement.tpTo(CFrame.new(sz.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false })
    end
    return Movement.tpToSkyPerch()
end

function Movement.tpToOutsideSafeZone()
    Movement.setNoclip(false)
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        local offsetX = (sz.Size.X * 0.5) + 18
        local targetPos = sz.Position + Vector3.new(offsetX, 6, 0)
        return Movement.tpTo(CFrame.new(targetPos), { skyPlatform = true, allowNativeSkillTp = true })
    end
    return Movement.tpToSkyPerch()
end

function Movement.recoverFromFling()
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if not hrp or not hum or hum.Health <= 0 then
        return false
    end
    local bounds = Movement.getWorldBounds()
    local floorY = getSafeFloorY()
    if hrp.AssemblyLinearVelocity.Magnitude > 300
        or hrp.Position.Y > (bounds.maxY + 250)
        or hrp.Position.Y < math.max(floorY, math.min(100, bounds.minY - 100))
    then
        pcall(function()
            hrp.AssemblyLinearVelocity = Vector3.zero
            hrp.AssemblyAngularVelocity = Vector3.zero
            hum.PlatformStand = false
            hum:ChangeState(Enum.HumanoidStateType.GettingUp)
        end)
        Movement.tpToSkyPerch()
        return true
    end
    return false
end

-- --- Spatial Checks ---
function Movement.isInsideBox(pos, part, margin)
    if typeof(pos) ~= "Vector3" or not part or not part:IsA("BasePart") then
        return false
    end
    local m = tonumber(margin) or 0
    local localPos = part.CFrame:PointToObjectSpace(pos)
    local half = part.Size * 0.5
    return math.abs(localPos.X) <= (half.X + m)
        and math.abs(localPos.Y) <= (half.Y + m)
        and math.abs(localPos.Z) <= (half.Z + m)
end

function Movement.hasSafeZoneShield()
    local char = State.getCharacter()
    return char ~= nil and char:FindFirstChild("SafeZoneShield") ~= nil
end

function Movement.isInSafeZone()
    if Movement.hasSafeZoneShield() then
        return true
    end
    local hrp = State.getHRP()
    local sz = Registry.getSafeZonePart()
    if hrp and sz and sz:IsA("BasePart") then
        local localPos = sz.CFrame:PointToObjectSpace(hrp.Position)
        local half = sz.Size * 0.5
        return math.abs(localPos.X) <= (half.X + 2)
            and math.abs(localPos.Z) <= (half.Z + 2)
            and localPos.Y >= -4
            and localPos.Y <= math.max(half.Y + 12, 16)
    end
    return false
end

function Movement.cleanup()
    Movement.setNoclip(false)
    Movement.invalidateBoundsCache()
    lastNativeSkillTpAt = 0
    notifyAirborneFlySync(false)
    airborneFlySyncHandler = nil
    if skyPad then
        pcall(function()
            skyPad:Destroy()
        end)
        skyPad = nil
    end
end

Movement.destroy = Movement.cleanup

return Movement
