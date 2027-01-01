-- --- Services ---
local Players = game:GetService("Players")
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
local glideActive = false
local glideImmunityUntil = 0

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

function Movement.isGlideActive()
    return glideActive or (os.clock() < glideImmunityUntil)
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
        if State.isDead == true or State.isEvading == true or State.isUltraInstinctDodging == true then
            return false, "emergency_abort"
        end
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

local function runFlyGlide(targetPos, restoreAirborne)
    local hrp = State.getHRP()
    local hum = State.getHumanoid()
    if not hrp or not hum or hum.Health <= 0 then
        return false
    end
    local clientData = State.getClientData()
    local serverFlySpeed = (type(clientData) == "table" and tonumber(clientData.FlySpeed)) or 300
    local glideSpeed = math.min(690, math.max(120, serverFlySpeed * 0.96))
    glideActive = true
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
        glideActive = false
        glideImmunityUntil = os.clock() + 0.80
        notifyAirborneFlySync(restoreAirborne)
        return false
    end
    local startAt = os.clock()
    local arrived = false
    local abortedEarly = false
    pcall(function()
        while (os.clock() - startAt) < 1.85 do
            if State.isDead or State.isEvading or State.isUltraInstinctDodging then
                abortedEarly = true
                break
            end
            if State.paused or State.isCombatRetreating then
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
    glideActive = false
    if abortedEarly then
        glideImmunityUntil = 0
    else
        glideImmunityUntil = os.clock() + 0.80
    end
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
    local dist = (hrp.Position - safeCf.Position).Magnitude
    local isEmergency = Movement.isEmergencyCall(opts)
    local forceGhostStep = (type(opts) == "table" and opts.forceGhostStep == true) and (not isEmergency)
    local travelMode = tostring(Config.get("surv_travel_mode") or "Instant (Fast)")
    local useGhostStep = (forceGhostStep
        or ((travelMode == "Ghost-Step (Safe)") and Config.get("surv_native_skill_tp") == true))
        and (type(opts) ~= "table" or opts.allowNativeSkillTp ~= false)

    if useSky then
        local pad = ensureSkyPad()
        if isEmergency or (not useGhostStep) or dist < 80 then
            pad.CFrame = CFrame.new(safeCf.Position - Vector3.new(0, 3.4, 0))
        end
        notifyAirborneFlySync(true)
    else
        Movement.hideSkyPad()
    end

    if isEmergency then
        rawCframeSnap(hrp, safeCf)
        State.recordTravelMetric("emergency_cframe", dist)
        return true
    end

    local nonBlocking = type(opts) == "table" and opts.nonBlocking == true
    local ghostAttempted = false

    if useGhostStep then
        local emergencyAborted = false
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
                        if State.isDead or State.isEvading or State.isUltraInstinctDodging then
                            emergencyAborted = true
                            break
                        end
                        if State.paused then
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

            if (not emergencyAborted) and maxNativeRange > 0 then
                ghostAttempted = true
                local maxHops = nonBlocking and 1 or math.clamp(math.ceil(dist / math.max(maxNativeRange, 250)) + 1, 2, 8)
                pcall(function()
                    for hop = 1, maxHops do
                        if State.isDead or State.isEvading or State.isUltraInstinctDodging then
                            emergencyAborted = true
                            break
                        end
                        if State.paused then
                            break
                        end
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
                                if State.isDead or State.isEvading or State.isUltraInstinctDodging then
                                    emergencyAborted = true
                                    aborted = true
                                    break
                                end
                                if State.paused then
                                    aborted = true
                                    break
                                end
                                State.acquireActionLock("action_loop", 2.5)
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
                        local isFinalLeg = (remDist <= maxNativeRange)
                        local hopPos = isFinalLeg
                            and safeCf.Position
                            or (curHrp.Position + (safeCf.Position - curHrp.Position).Unit * hopDist)
                        if useSky then
                            local pad = ensureSkyPad()
                            pad.CFrame = CFrame.new((isFinalLeg and safeCf.Position or hopPos) - Vector3.new(0, 3.4, 0))
                        end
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
                        State.acquireActionLock("action_loop", 2.5)
                        local arrived, arrivalErr = pollArrival(hopPos, 0.32, 22)
                        if arrivalErr == "emergency_abort" then
                            break
                        end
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

            local isEmergencyAbort = emergencyAborted
                or State.isDead
                or State.isEvading
                or State.isUltraInstinctDodging
            if unequippedTemp and (not isEmergencyAbort) and type(tempWeightHandler) == "function" then
                pcall(tempWeightHandler, prevW)
            end
            if isEmergencyAbort then
                return false
            end

            if useSky then
                local pad = ensureSkyPad()
                pad.CFrame = CFrame.new(safeCf.Position - Vector3.new(0, 3.4, 0))
            end

            local postTpHrp = State.getHRP()
            if postTpHrp and (postTpHrp.Position - safeCf.Position).Magnitude <= 22 then
                return true
            end
        end

        if State.isDead or State.isEvading or State.isUltraInstinctDodging then
            return false
        end

        local curHrp = State.getHRP()
        local remDist = curHrp and (curHrp.Position - safeCf.Position).Magnitude or dist
        if (not nonBlocking)
            and remDist >= 35
            and remDist <= 1150
            and (forceGhostStep or Config.get("surv_ghost_fly_glide") == true)
            and Registry.getUnlockedSkills().Fly == true
            and (type(opts) ~= "table" or opts.allowFlyGlide ~= false)
        then
            ghostAttempted = true
            if useSky then
                local pad = ensureSkyPad()
                pad.CFrame = CFrame.new(safeCf.Position - Vector3.new(0, 3.4, 0))
            end
            local glideOk = runFlyGlide(safeCf.Position, useSky)
            if State.isDead or State.isEvading or State.isUltraInstinctDodging then
                return false
            end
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

    if State.isDead or State.isEvading or State.isUltraInstinctDodging then
        return false
    end

    if useSky then
        local pad = ensureSkyPad()
        pad.CFrame = CFrame.new(safeCf.Position - Vector3.new(0, 3.4, 0))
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
    local isEmergency = type(opts) == "table" and opts.emergency == true
    local forceGhost = type(opts) == "table" and opts.forceGhostStep == true
    return Movement.tpTo(CFrame.new(Movement.getSkyPerchPos()), {
        skyPlatform = true,
        emergency = isEmergency,
        forceGhostStep = forceGhost,
    })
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
    local isEmergency = type(opts) == "table" and opts.emergency == true
    local forceGhost = type(opts) == "table" and opts.forceGhostStep == true
    local sz = Registry.getSafeZonePart()
    if sz and sz:IsA("BasePart") then
        return Movement.tpTo(CFrame.new(sz.Position + Vector3.new(0, 3.2, 0)), {
            skyPlatform = false,
            emergency = isEmergency,
            forceGhostStep = forceGhost,
        })
    end
    return Movement.tpToSkyPerch({ emergency = isEmergency, forceGhostStep = forceGhost })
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
    local pos = hrp.Position
    local velMag = hrp.AssemblyLinearVelocity.Magnitude
    local isNanPos = (pos.X ~= pos.X) or (pos.Y ~= pos.Y) or (pos.Z ~= pos.Z)
    local isNanVel = (velMag ~= velMag)
    local outOfBounds = isNanPos
        or isNanVel
        or pos.Y > (bounds.maxY + 250)
        or pos.Y < math.max(floorY, math.min(100, bounds.minY - 100))
    local highVelFling = (not Movement.isGlideActive()) and (velMag > 300)
    if highVelFling or outOfBounds then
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
    glideActive = false
    glideImmunityUntil = 0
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
