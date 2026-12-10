-- --- Services ---
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Registry = require("registry")
local State = require("state")

-- --- Constants ---
local SKY_PAD_NAME = "GenesisSkyPad"
local SKY_PAD_SIZE = Vector3.new(14, 1, 14)
local WORLD_BOUNDS = {
    minX = -3800,
    maxX = 1800,
    minY = 200,
    maxY = 15750,
    minZ = -3300,
    maxZ = 2300,
}
local SKY_PERCH_POS = Vector3.new(-400, 4200, 200)

-- --- Module ---
local Movement = {}
local skyPad = nil
local noclipEnabled = false
local noclipConn = nil
local noclipOriginalCollide = {}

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
end

function Movement.clampToWorldBounds(cf, allowLowY)
    if typeof(cf) ~= "CFrame" then
        return cf
    end
    local pos = cf.Position
    local minY = allowLowY and 120 or WORLD_BOUNDS.minY
    local cx = math.clamp(pos.X, WORLD_BOUNDS.minX, WORLD_BOUNDS.maxX)
    local cy = math.clamp(pos.Y, minY, WORLD_BOUNDS.maxY)
    local cz = math.clamp(pos.Z, WORLD_BOUNDS.minZ, WORLD_BOUNDS.maxZ)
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
    else
        Movement.hideSkyPad()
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

function Movement.undergroundBelow(pos, _depth)
    return Movement.hoverAbove(pos, 26)
end

function Movement.tpToSkyPerch()
    Movement.setNoclip(false)
    return Movement.tpTo(CFrame.new(SKY_PERCH_POS), { skyPlatform = true })
end

Movement.tpToHighSky = Movement.tpToSkyPerch

function Movement.isAtSkyPerch(tol)
    local hrp = State.getHRP()
    if not hrp then
        return false
    end
    return (hrp.Position - SKY_PERCH_POS).Magnitude <= (tonumber(tol) or 80)
end

function Movement.tpToSafeZone()
    Movement.setNoclip(false)
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        return Movement.tpTo(CFrame.new(sz.Position + Vector3.new(0, 4, 0)), { skyPlatform = false })
    end
    return Movement.tpToSkyPerch()
end

function Movement.tpToOutsideSafeZone()
    Movement.setNoclip(false)
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        local offsetX = (sz.Size.X * 0.5) + 18
        local targetPos = sz.Position + Vector3.new(offsetX, 6, 0)
        return Movement.tpTo(CFrame.new(targetPos), { skyPlatform = true })
    end
    return Movement.tpToSkyPerch()
end

function Movement.recoverFromFling()
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if not hrp or not hum or hum.Health <= 0 then
        return false
    end
    if hrp.AssemblyLinearVelocity.Magnitude > 300 or hrp.Position.Y > 16000 or hrp.Position.Y < 100 then
        pcall(function()
            hrp.AssemblyLinearVelocity = Vector3.zero
            hrp.AssemblyAngularVelocity = Vector3.zero
            hum.PlatformStand = false
            hum:ChangeState(Enum.HumanoidStateType.GettingUp)
        end)
        Movement.tpToSafeZone()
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

function Movement.isInSafeZone()
    local char = State.getCharacter()
    if char and char:FindFirstChild("SafeZoneShield") then
        return true
    end
    local hrp = State.getHRP()
    local sz = Registry.getSafeZonePart()
    if hrp and sz then
        return Movement.isInsideBox(hrp.Position, sz, 2)
    end
    return false
end

function Movement.cleanup()
    Movement.setNoclip(false)
    if skyPad then
        pcall(function()
            skyPad:Destroy()
        end)
        skyPad = nil
    end
end

Movement.destroy = Movement.cleanup

return Movement
