-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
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
local tempWeightHandler = nil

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

local function computeMaxNativeSkillTpRange(ms, overrideWeight)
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
    if type(overrideWeight) == "number" then
        eqW = overrideWeight
    else
        local okW, wVal = pcall(State.getServerMovementStats)
        if okW and type(wVal) == "number" then
            eqW = wVal
        end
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

function Movement.setTempWeightHandler(fn)
    tempWeightHandler = type(fn) == "function" and fn or nil
end

function Movement.isEmergencyCall(opts)
    return type(opts) == "table" and opts.emergency == true
end

local function rawCframeSnap(hrp, safeCf)
    pcall(function()
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
        hrp.CFrame = safeCf
    end)
end

local function pollArrival(targetPos, maxWaitSec, tol)
    local deadline = os.clock() + (tonumber(maxWaitSec) or 0.32)
    local arrivalTol = tonumber(tol) or 22
    while true do
        local curHrp = State.getHRP()
        if curHrp and (curHrp.Position - targetPos).Magnitude <= arrivalTol then
            return true, curHrp
        end
        if os.clock() >= deadline then
            return false, curHrp
        end
        task.wait(0.04)
    end
end

local function runCometSleighCruise(targetPos)
    if State.isDead or State.paused or State.isEvading or State.isCombatRetreating then
        return false
    end
    local lp = Players.LocalPlayer
    local char = State.getCharacter()
    local hum = State.getHumanoid()
    local hrp = State.getHRP()
    if not lp or not char or not hum or not hrp or hum.Health <= 0 then
        return false
    end
    local bp = lp:FindFirstChildOfClass("Backpack")
    local tool = char:FindFirstChild("CometSleigh") or (bp and bp:FindFirstChild("CometSleigh"))
    if not tool or not tool:IsA("Tool") then
        return false
    end

    local airSpeed = 180
    local speedTol = 1.3
    local maxAltAboveSpawn = 15000
    local stateMinInterval = 0.15
    local santaFolder = ReplicatedStorage:FindFirstChild("SantaSleigh")
    local cfgMod = santaFolder and santaFolder:FindFirstChild("Config")
    if cfgMod and cfgMod:IsA("ModuleScript") then
        local okCfg, cfg = pcall(require, cfgMod)
        if okCfg and type(cfg) == "table" then
            airSpeed = math.max(40, tonumber(cfg.AirSpeed) or airSpeed)
            speedTol = math.max(1.0, tonumber(cfg.ServerSpeedTolerance) or speedTol)
            maxAltAboveSpawn = math.max(500, tonumber(cfg.MaxAltitudeAboveSpawn) or maxAltAboveSpawn)
            stateMinInterval = math.max(0.15, tonumber(cfg.StateMinInterval) or stateMinInterval)
        end
    end
    local sz = Registry.getSafeZonePart()
    local baseSpawnY = (sz and sz:IsA("BasePart")) and sz.Position.Y or 0
    if targetPos.Y > (baseSpawnY + maxAltAboveSpawn) then
        return false
    end

    local stateEvent = santaFolder and santaFolder:FindFirstChild("StateEvent")
    local hasStateEvent = stateEvent ~= nil and stateEvent:IsA("RemoteEvent")
    local cruiseSpeed = math.min(airSpeed * 0.92, airSpeed * speedTol * 0.92)
    local wasEquipped = tool.Parent == char
    if not wasEquipped then
        local okEq = pcall(function()
            hum:EquipTool(tool)
        end)
        if not okEq then
            return false
        end
        task.wait(0.08)
    end
    if tool.Parent ~= char then
        return false
    end

    local vehicle = tool:FindFirstChild("Vehicle")
    local sleighLv = vehicle and vehicle:FindFirstChild("SleighLinearVelocity", true) or nil
    local fallbackBv = nil
    if not sleighLv then
        pcall(function()
            fallbackBv = Instance.new("BodyVelocity")
            fallbackBv.Name = "GenesisSleighCruise"
            fallbackBv.MaxForce = Vector3.new(4e5, 4e5, 4e5)
            fallbackBv.P = 5000
            fallbackBv.Velocity = Vector3.zero
            fallbackBv.Parent = hrp
        end)
    end

    local startAt = os.clock()
    local lastStateFireAt = 0
    local arrived = false
    local startDist = (hrp.Position - targetPos).Magnitude
    pcall(function()
        while (os.clock() - startAt) < 2.6 do
            if State.isDead or State.paused or State.isEvading or State.isCombatRetreating then
                break
            end
            local curHrp = State.getHRP()
            local curHum = State.getHumanoid()
            if not curHrp or not curHum or curHum.Health <= 0 or tool.Parent ~= char then
                break
            end
            local delta = targetPos - curHrp.Position
            local rem = delta.Magnitude
            if rem <= 20 then
                arrived = true
                break
            end
            local now = os.clock()
            if hasStateEvent and (now - lastStateFireAt) >= stateMinInterval then
                lastStateFireAt = now
                stateEvent:FireServer("AirRun")
            end
            local vel = (delta / rem) * cruiseSpeed
            if sleighLv and sleighLv:IsA("LinearVelocity") then
                sleighLv.VectorVelocity = vel
            elseif fallbackBv then
                fallbackBv.Velocity = vel
            end
            task.wait(0.04)
        end
    end)

    pcall(function()
        if sleighLv and sleighLv:IsA("LinearVelocity") then
            sleighLv.VectorVelocity = Vector3.zero
        end
        if fallbackBv then
            fallbackBv.Velocity = Vector3.zero
            fallbackBv:Destroy()
        end
        if hasStateEvent then
            local waitRem = stateMinInterval - (os.clock() - lastStateFireAt)
            if waitRem > 0 and waitRem <= 0.2 then
                task.wait(waitRem)
            end
            stateEvent:FireServer("AirHover")
        end
    end)
    if not wasEquipped then
        pcall(function()
            hum:UnequipTools()
        end)
    end

    local endHrp = State.getHRP()
    local endDist = endHrp and (endHrp.Position - targetPos).Magnitude or startDist
    if endDist <= 24 then
        arrived = true
    end
    if arrived or endDist < (startDist - 24) then
        if type(State.recordSleighCruise) == "function" then
            State.recordSleighCruise()
        end
        return arrived
    end
    return false
end

local function runFlyGlide(targetPos, restoreAirborne)
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if not hrp or not hum or hum.Health <= 0 then
        return false
    end
    local clientData = State.getClientData()
    local serverFlySpeed = (type(clientData) == "table" and tonumber(clientData.FlySpeed)) or 300
    local glideSpeed = math.min(690, math.max(120, serverFlySpeed * 0.96))
    notifyAirborneFlySync(true)
    local bv = nil
    local okMake = pcall(function()
        bv = Instance.new("BodyVelocity")
        bv.Name = "GenesisGhostGlide"
        bv.MaxForce = Vector3.new(1e5, 1e5, 1e5)
        bv.P = 5000
        bv.Velocity = Vector3.zero
        bv.Parent = hrp
    end)
    if not okMake or not bv then
        notifyAirborneFlySync(restoreAirborne)
        return false
    end
    local startAt = os.clock()
    local arrived = false
    pcall(function()
        while (os.clock() - startAt) < 1.85 do
            if State.isDead or State.paused or State.isEvading or State.isCombatRetreating then
                break
            end
            local curHrp = State.getHRP()
            local curHum = State.getHumanoid()
            if not curHrp or not curHum or curHum.Health <= 0 then
                break
            end
            local delta = targetPos - curHrp.Position
            local rem = delta.Magnitude
            if rem <= 16 then
                arrived = true
                break
            end
            bv.Velocity = (delta / rem) * glideSpeed
            task.wait(0.04)
        end
    end)
    pcall(function()
        bv.Velocity = Vector3.zero
        bv:Destroy()
    end)
    notifyAirborneFlySync(restoreAirborne)
    local endHrp = State.getHRP()
    if endHrp and (endHrp.Position - targetPos).Magnitude <= 22 then
        arrived = true
    end
    return arrived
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
    local isEmergency = Movement.isEmergencyCall(opts)
    if isEmergency then
        rawCframeSnap(hrp, safeCf)
        State.recordTravelMetric("emergency_cframe", dist)
        return true
    end

    local travelMode = tostring(Config.get("surv_travel_mode") or "Instant (Fast)")
    local isHybridTravel = (travelMode == "Hybrid (Fast Short / Ghost Long)")
    local useGhostStep = (travelMode == "Ghost-Step (Safe)" or (isHybridTravel and dist > 350))
        and Config.get("surv_native_skill_tp") == true
        and (type(opts) ~= "table" or opts.allowNativeSkillTp ~= false)
    local nonBlocking = type(opts) == "table" and opts.nonBlocking == true
    local ghostAttempted = false

    if useGhostStep then
        local ms = State.getStat("MS")
        local nativeCd = State.hasFastSkillSpeed() and 0.50 or 1.00
        local unlockedNativeTp = ms >= 100e3
            and State.getStat("MainQuestNo") >= 9
            and not State.isSoulAttacking
            and not State.isKillingIntentActive

        if unlockedNativeTp and dist >= 80 then
            local eqW = 0
            local okW, wVal = pcall(State.getServerMovementStats)
            if okW and type(wVal) == "number" then
                eqW = wVal
            end
            local maxNativeRange = computeMaxNativeSkillTpRange(ms, eqW)
            local unequippedTemp = false
            local prevW = eqW
            if (not nonBlocking)
                and dist > maxNativeRange
                and eqW > 0
                and Config.get("surv_ghost_temp_unequip_weight") == true
                and type(tempWeightHandler) == "function"
            then
                local okTmp = pcall(tempWeightHandler, 0)
                if okTmp then
                    unequippedTemp = true
                    local liveW = eqW
                    local polled = 0
                    while polled < 0.36 do
                        if State.isDead or State.paused or State.isEvading then
                            break
                        end
                        task.wait(0.04)
                        polled = polled + 0.04
                        local okPoll, wPoll = pcall(State.getServerMovementStats)
                        if okPoll and type(wPoll) == "number" then
                            liveW = wPoll
                            if liveW == 0 then
                                break
                            end
                        end
                    end
                    maxNativeRange = computeMaxNativeSkillTpRange(ms, liveW)
                end
            end

            if maxNativeRange > 0 then
                ghostAttempted = true
                local maxHops = nonBlocking and 1 or 2
                if (not nonBlocking) and dist > 2600 and (not State.isCombatEngaged) then
                    maxHops = 3
                end
                pcall(function()
                    for hop = 1, maxHops do
                        local curHrp = State.getHRP()
                        if not curHrp then
                            break
                        end
                        local remDist = (curHrp.Position - safeCf.Position).Magnitude
                        if remDist <= 22 then
                            break
                        end
                        local cdRem = nativeCd - (os.clock() - lastNativeSkillTpAt)
                        if cdRem > 0 then
                            if nonBlocking then
                                break
                            end
                            if remDist < 300 and cdRem > 0.25 then
                                break
                            end
                            if cdRem > 1.05 then
                                break
                            end
                            local waitLeft = cdRem
                            local aborted = false
                            while waitLeft > 0 do
                                if State.isDead or State.paused or State.isEvading then
                                    aborted = true
                                    break
                                end
                                local slice = math.min(0.05, waitLeft)
                                task.wait(slice)
                                waitLeft = waitLeft - slice
                            end
                            if aborted then
                                break
                            end
                            curHrp = State.getHRP()
                            if not curHrp then
                                break
                            end
                            remDist = (curHrp.Position - safeCf.Position).Magnitude
                            if remDist <= 22 then
                                break
                            end
                        end
                        local hopDist = math.min(remDist, maxNativeRange)
                        if hopDist <= 0 then
                            break
                        end
                        local hopPos = (remDist <= maxNativeRange)
                            and safeCf.Position
                            or (curHrp.Position + (safeCf.Position - curHrp.Position).Unit * hopDist)
                        local beforePos = curHrp.Position
                        local beforeRem = (beforePos - safeCf.Position).Magnitude
                        lastNativeSkillTpAt = os.clock()
                        local tpPayload = useSky
                            and { "Skill_Teleport", hopPos, true }
                            or { "Skill_Teleport", hopPos }
                        State.fireRemote(tpPayload, { priority = true })
                        if nonBlocking then
                            State.recordTravelMetric("native_tp", hopDist)
                            break
                        end
                        local arrived = pollArrival(hopPos, 0.32, 22)
                        if arrived then
                            State.recordTravelMetric("native_tp", hopDist)
                        else
                            local checkHrp = State.getHRP()
                            local afterRem = checkHrp and (checkHrp.Position - safeCf.Position).Magnitude or beforeRem
                            local progressed = beforeRem - afterRem
                            if progressed >= math.min(60, hopDist * 0.45) then
                                State.recordTravelMetric("native_tp", progressed)
                            else
                                break
                            end
                        end
                    end
                end)
            end

            if unequippedTemp and type(tempWeightHandler) == "function" then
                pcall(tempWeightHandler, prevW)
            end

            local postTpHrp = State.getHRP()
            if postTpHrp and (postTpHrp.Position - safeCf.Position).Magnitude <= 22 then
                return true
            end
        end

        local curHrp = State.getHRP()
        local remDist = curHrp and (curHrp.Position - safeCf.Position).Magnitude or dist
        if (not nonBlocking)
            and remDist >= 45
            and Config.get("surv_ghost_comet_sleigh") == true
            and (not State.isDead)
            and (not State.isEvading)
            and (not State.isCombatRetreating)
        then
            ghostAttempted = true
            local sleighOk = runCometSleighCruise(safeCf.Position)
            local afterSleighHrp = State.getHRP()
            local afterSleighDist = afterSleighHrp and (afterSleighHrp.Position - safeCf.Position).Magnitude or remDist
            if sleighOk or afterSleighDist <= 24 then
                return true
            end
            remDist = afterSleighDist
        end
        if (not nonBlocking)
            and remDist >= 35
            and remDist <= 1150
            and Config.get("surv_ghost_fly_glide") == true
            and Registry.getUnlockedSkills().Fly == true
            and (type(opts) ~= "table" or opts.allowFlyGlide ~= false)
        then
            ghostAttempted = true
            local glideOk = runFlyGlide(safeCf.Position, useSky)
            local afterHrp = State.getHRP()
            local afterDist = afterHrp and (afterHrp.Position - safeCf.Position).Magnitude or remDist
            if glideOk or afterDist < (remDist - 12) then
                State.recordTravelMetric("fly_glide", math.max(0, remDist - afterDist))
            end
            if afterHrp and afterDist <= 22 then
                return true
            end
        end
    end

    local finalHrp = State.getHRP()
    if not finalHrp then
        return false
    end
    local finalDist = (finalHrp.Position - safeCf.Position).Magnitude
    if ghostAttempted and finalDist <= 22 then
        return true
    end
    if finalDist > 0.5 then
        rawCframeSnap(finalHrp, safeCf)
        if finalDist >= 18 then
            State.recordTravelMetric("raw_cframe", finalDist)
        end
    end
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

function Movement.tpToSkyPerch(opts)
    Movement.setNoclip(false)
    local isEmergency = (type(opts) == "table" and opts.emergency == true) or (opts == nil)
    return Movement.tpTo(CFrame.new(Movement.getSkyPerchPos()), { skyPlatform = true, emergency = isEmergency })
end

function Movement.isAtSkyPerch(tol)
    local hrp = State.getHRP()
    if not hrp then
        return false
    end
    return (hrp.Position - Movement.getSkyPerchPos()).Magnitude <= (tonumber(tol) or 80)
end

function Movement.tpToSafeZone(opts)
    Movement.setNoclip(false)
    local isEmergency = (type(opts) == "table" and opts.emergency == true) or (opts == nil)
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        return Movement.tpTo(CFrame.new(sz.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false, emergency = isEmergency })
    end
    return Movement.tpToSkyPerch({ emergency = isEmergency })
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
        Movement.tpToSkyPerch({ emergency = true })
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
    tempWeightHandler = nil
    if skyPad then
        pcall(function()
            skyPad:Destroy()
        end)
        skyPad = nil
    end
end

Movement.destroy = Movement.cleanup

return Movement
