-- --- Services ---
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local KillLogService = require("services/killlog_service")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local IGNORED_MOB_ACTIONS = {
    Idle = true,
    Walk = true,
    Wandering = true,
    NPCHitAnim = true,
}

local IGNORED_SPECIAL_VFX = {
    GateFree = true,
    GateRepel = true,
    BurnKill = true,
    ReapKill = true,
    GateKill = true,
    GiftFree = true,
    CookieFree = true,
    BiteFree = true,
    Score = true,
    Crash = true,
    Stop = true,
}

local SPECIAL_HIT_SUBTAGS = {
    Gate = true,
    GatePull = true,
    GateHit = true,
    ReapAppear = true,
    ReapHit = true,
    Burn = true,
    Awaken = true,
    Hit = true,
    Meteor = true,
    InfernalChain = true,
    HellfrostReap = true,
    HellfireChain = true,
}

local BLAST_NAME_PATTERNS = {
    "spts_ahp",
    "sphere",
    "orb",
    "vfx",
    "meteor",
    "fire",
    "blast",
    "ball",
    "energy",
    "bullet",
    "shock",
    "beam",
    "explos",
    "bomb",
    "slash",
    "flame",
    "ice",
    "chain",
    "reap",
    "gate",
    "hammer",
    "sword",
    "energysphere",
    "sphereburst",
}

local IGNORED_COSMETIC_VFX = {
    LaserBeam = true,
    DashAfterimage = true,
    SwordModel = true,
    EffectEmit = true,
}

-- --- State ---
local DodgeService = {}
local initialized = false
local connections = {}
local mobConns = {}
local heartbeatConn = nil
local charHealthConn = nil
local charDescConn = nil
local counterHandler = nil
local campHoldHandler = nil
local remoteBindState = {
    remote = nil,
    conn = nil,
    nutcrackerConn = nil,
    lastEventLogAt = {},
    lastMobName = "None",
    lastNpcBeamAt = 0,
    lastNpcBeamStartPos = nil,
    lastNpcBeamDir = nil,
    lastNpcBeamNpc = nil,
    skillLooksConns = {},
    repThreatEvadedHandler = nil,
}
local trackedProjectiles = {}

local lastMobBlinkAt = 0
local mobBlinkUntil = 0
local savedReturnCFrame = nil
local dodgeReturnAt = 0
local dodgeHardCapAt = 0
local trackedThreatPart = nil
local lastReason = "None"
local lastHealth = nil

-- --- Helpers ---
local function isCombatAutomationActive()
    return State.isCombatEngaged == true
        or ((not State.isCombatRetreating) and (
            Config.get("cb_enabled") == true
            or Config.get("cb_hunt_index_enabled") == true
            or Config.get("event_xmas_auto_enabled") == true
            or State.isDumbbellMobSync == true
        ))
end

function remoteBindState.getEffectiveMobThreatRadius()
    local hoverH = tonumber(Config.get("cb_hover_height")) or 26
    if isCombatAutomationActive() then
        return math.max(250, hoverH + 220)
    end
    return math.max(60, hoverH + 28)
end

local function disconnectList(list)
    for _, conn in ipairs(list) do
        pcall(function()
            conn:Disconnect()
        end)
    end
end

local function getInstancePos(inst)
    if not inst or not inst.Parent then
        return nil
    end
    if inst:IsA("BasePart") then
        return inst.Position
    end
    if inst:IsA("Model") then
        local hrp = inst:FindFirstChild("HumanoidRootPart") or inst.PrimaryPart
        if hrp and hrp:IsA("BasePart") then
            return hrp.Position
        end
        local part = inst:FindFirstChildWhichIsA("BasePart", true)
        return part and part.Position or nil
    end
    return nil
end

local function resolvePlayerFromObj(obj)
    if typeof(obj) ~= "Instance" then
        return nil
    end
    if obj:IsA("Player") then
        return obj
    elseif obj:IsA("Model") then
        return Players:GetPlayerFromCharacter(obj)
    elseif obj:IsA("BasePart") then
        local m = obj:FindFirstAncestorOfClass("Model")
        return m and Players:GetPlayerFromCharacter(m) or nil
    end
    return nil
end

local function canEndurePlayerAttack(attackerPlr, projSizeMag, reason)
    if attackerPlr == LocalPlayer then
        return true
    end
    if attackerPlr ~= nil then
        if State.isFriendCached(attackerPlr, false) or KillLogService.isAllySquadMember(attackerPlr) then
            return true
        end
        if KillLogService.isBlackListed(attackerPlr)
            or KillLogService.isEnemySquadMember(attackerPlr)
            or KillLogService.isRevengeTarget(attackerPlr)
            or State.getPlayerReputation(attackerPlr) < 0
        then
            return false
        end
    end
    if attackerPlr == nil then
        return false
    end
    local sz = tonumber(projSizeMag) or 0
    if sz >= 4 then
        return false
    end
    if reason == "SoulAttackBeam"
        or reason == "GatePull"
        or reason == "ReapAppear"
        or reason == "AmbushBurst"
        or reason == "BurstDamage"
        or reason ~= "Projectile"
    then
        return false
    end
    local myMaxHp = State.getEffectiveMaxHp()
    local rawBtHp = (tonumber(State.getStat("BT")) or 0) * 10
    local baselineHp = (myMaxHp > 0) and myMaxHp or rawBtHp
    local theirMaxHp = State.getPlayerRealMaxHp(attackerPlr)
    if theirMaxHp <= 0 or baselineHp <= 0 then
        return false
    end
    local endurancePct = tonumber(Config.get("surv_ui_endurance_pct")) or 25
    local effPct = math.clamp(endurancePct, 5, 45)
    if theirMaxHp >= baselineHp * (effPct / 100) then
        return false
    end
    local pRatio = State.getPlayerPowerRatio(attackerPlr)
    if pRatio ~= nil and pRatio >= (effPct / 100) then
        return false
    end
    local invisAttr = attackerPlr:GetAttribute("SPTS_Invisible")
    local myRawPP = tonumber(State.getStat("PP")) or 0
    if type(invisAttr) == "number" and myRawPP > 0 and invisAttr >= (myRawPP * 10) then
        return false
    end
    return true
end

local function resolveProjectileAttacker(originPos, dirUnit)
    local myHrp = State.getHRP()
    local bestPlr = nil
    local bestScore = math.huge
    local expectedOrigin = dirUnit and (originPos - dirUnit * 15) or originPos
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character then
            local hrp = plr.Character:FindFirstChild("HumanoidRootPart")
            if hrp then
                local distOrigin = (hrp.Position - expectedOrigin).Magnitude
                local distMe = myHrp and (hrp.Position - myHrp.Position).Magnitude or distOrigin
                local dirOk = true
                if dirUnit then
                    local delta = originPos - hrp.Position
                    local dMag = delta.Magnitude
                    dirOk = dMag <= 20 or (dMag > 0.001 and delta.Unit:Dot(dirUnit) >= 0.45)
                end
                if distMe <= 620 and dirOk and distOrigin < bestScore then
                    bestScore = distOrigin
                    bestPlr = plr
                end
            end
        end
    end
    return bestPlr
end

local function isBlastEffectName(name)
    if type(name) ~= "string" or #name == 0 then
        return false
    end
    local low = string.lower(name)
    for _, pat in ipairs(BLAST_NAME_PATTERNS) do
        if string.find(low, pat, 1, true) ~= nil then
            return true
        end
    end
    return false
end

local function hasNearbyNonAllyPlayer(pos, maxDist, requireOutsideSafe)
    local limit = tonumber(maxDist) or 650
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer
            and plr.Character
            and not State.isFriendCached(plr, false)
            and not KillLogService.isAllySquadMember(plr)
        then
            local pChar = plr.Character
            local pInSafe = requireOutsideSafe == true
                and (pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil)
            local pHum = pChar:FindFirstChildOfClass("Humanoid")
            local pHrp = pChar:FindFirstChild("HumanoidRootPart")
            if (not pInSafe) and pHum and pHum.Health > 0 and pHrp and (pHrp.Position - pos).Magnitude <= limit then
                return true
            end
        end
    end
    return false
end

function remoteBindState.hasNearbyDangerousPlayer(pos, maxDist, requireOutsideSafe)
    if not pos then
        return false
    end
    local limit = tonumber(maxDist) or 650
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer
            and plr.Character
            and not State.isFriendCached(plr, false)
            and not KillLogService.isAllySquadMember(plr)
        then
            local pChar = plr.Character
            local pInSafe = requireOutsideSafe == true
                and (pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil)
            local pHum = pChar:FindFirstChildOfClass("Humanoid")
            local pHrp = pChar:FindFirstChild("HumanoidRootPart")
            if (not pInSafe) and pHum and pHum.Health > 0 and pHrp and (pHrp.Position - pos).Magnitude <= limit then
                if not canEndurePlayerAttack(plr, 0, "Projectile") then
                    return true
                end
            end
        end
    end
    return false
end

function remoteBindState.isSelfSkillEffectName(name)
    if type(name) ~= "string" or #name == 0 then
        return false
    end
    if name == "Orb"
        or name == "Sphere"
        or name == "SphereBurst"
        or name == "VFX"
        or name == "Look"
        or name == "SkillLooks"
        or name == "SwordModel"
        or name == "ShockwaveRing"
        or name == "SlashTimeStop"
        or name == "SlashSkill"
        or name == "PosionOrb"
        or name == "FireAtk"
        or name == "Afterimage"
        or name == "GroundCrack"
        or name == "EffectEmit"
        or name == "Impact"
        or name == "Wind"
        or name == "Blast_Sound"
        or name == "Shell"
        or name == "Ghost"
        or name == "Nutcracker"
        or name == "Bitten"
        or name == "NutFire"
    then
        return true
    end
    if string.match(name, "^EnergySphere%d+$") ~= nil then
        return true
    end
    return string.sub(name, 1, 14) == "HellfrostReap_"
        or string.sub(name, 1, 11) == "Nutcracker_"
end

function remoteBindState.getLastLocalSkillCastAt()
    return math.max(
        tonumber(State.lastLocalSkillCastAt) or 0,
        tonumber(State.lastSelfProjectileAt) or 0
    )
end

function remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, isNutcracker)
    local lastCastAt = remoteBindState.getLastLocalSkillCastAt()
    if (now - lastCastAt) > 0.45 or distToMe > 16 then
        return false
    end
    local ownerAttr = (obj and (obj:GetAttribute("Owner") or obj:GetAttribute("Caster") or obj:GetAttribute("Creator") or obj:GetAttribute("Player")))
        or (part and (part:GetAttribute("Owner") or part:GetAttribute("Caster") or part:GetAttribute("Creator") or part:GetAttribute("Player")))
    if ownerAttr ~= nil then
        local ownerPlr = resolvePlayerFromObj(ownerAttr)
        if ownerPlr == nil and type(ownerAttr) == "string" and #ownerAttr > 0 then
            ownerPlr = Players:FindFirstChild(ownerAttr)
        elseif ownerPlr == nil and type(ownerAttr) == "number" then
            local okP, p = pcall(Players.GetPlayerByUserId, Players, ownerAttr)
            ownerPlr = okP and p or nil
        end
        if ownerPlr ~= nil and ownerPlr ~= LocalPlayer then
            return false
        end
    end
    local ownerVal = (obj and (obj:FindFirstChild("Owner") or obj:FindFirstChild("Caster") or obj:FindFirstChild("Creator") or obj:FindFirstChild("Player")))
        or (part and (part:FindFirstChild("Owner") or part:FindFirstChild("Caster") or part:FindFirstChild("Creator") or part:FindFirstChild("Player")))
    if ownerVal and ownerVal:IsA("ValueBase") then
        local val = ownerVal.Value
        local ownerPlr = resolvePlayerFromObj(val)
        if ownerPlr == nil and type(val) == "string" and #val > 0 then
            ownerPlr = Players:FindFirstChild(val)
        elseif ownerPlr == nil and type(val) == "number" then
            local okP, p = pcall(Players.GetPlayerByUserId, Players, val)
            ownerPlr = okP and p or nil
        end
        if ownerPlr ~= nil and ownerPlr ~= LocalPlayer then
            return false
        end
    end
    local partPos = part and part.Position or nil
    if partPos then
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer
                and not State.isFriendCached(plr, false)
                and not KillLogService.isAllySquadMember(plr)
                and plr.Character
            then
                local pHrp = plr.Character:FindFirstChild("HumanoidRootPart")
                if pHrp then
                    local pDist = (pHrp.Position - partPos).Magnitude
                    if pDist < distToMe or (pDist <= 14 and distToMe > 6) then
                        return false
                    end
                end
            end
        end
    end
    return true
end

function remoteBindState.isMonsterBeamVfx(obj, part)
    local objName = obj and tostring(obj.Name or "") or ""
    local partName = part and tostring(part.Name or "") or ""
    local objLow = string.lower(objName)
    local partLow = string.lower(partName)
    if string.find(objLow, "monsterbeam", 1, true) ~= nil
        or string.find(partLow, "monsterbeam", 1, true) ~= nil
        or objName == "LaserBeam"
        or partName == "LaserBeam"
    then
        return true, remoteBindState.lastNpcBeamNpc
    end
    local isLookObj = (objName == "Look") or (partName == "Look")
    if not isLookObj and obj and obj.Parent and obj.Parent.Name == "SkillLooks" then
        isLookObj = true
    end
    if not isLookObj then
        return false, nil
    end
    if (os.clock() - (tonumber(remoteBindState.lastNpcBeamAt) or 0)) > 0.60 then
        return false, nil
    end
    local startPos = remoteBindState.lastNpcBeamStartPos
    local vfxPos = (part and part.Position) or (obj and getInstancePos(obj)) or nil
    if typeof(startPos) == "Vector3" and typeof(vfxPos) == "Vector3" then
        local delta = vfxPos - startPos
        local distStart = delta.Magnitude
        if distStart <= 45 then
            return true, remoteBindState.lastNpcBeamNpc
        end
        local dir = remoteBindState.lastNpcBeamDir
        if typeof(dir) == "Vector3" and dir.Magnitude > 0.01 then
            local proj = delta:Dot(dir)
            if proj >= -10 and proj <= 350 then
                local closest = startPos + dir * math.max(0, proj)
                if (vfxPos - closest).Magnitude <= 24 then
                    return true, remoteBindState.lastNpcBeamNpc
                end
            end
        end
        return false, nil
    end
    return true, remoteBindState.lastNpcBeamNpc
end

local function isNearLiveMob(pos, maxDist)
    local monsters = Workspace:FindFirstChild("Monsters")
    if not monsters then
        return false, nil, nil
    end
    for _, mob in ipairs(monsters:GetChildren()) do
        local hum = mob:FindFirstChildOfClass("Humanoid")
        local hrp = mob:FindFirstChild("HumanoidRootPart")
        if hum and hum.Health > 0 and hrp and (hrp.Position - pos).Magnitude <= maxDist then
            return true, hrp.Position, mob
        end
    end
    return false, nil, nil
end

local function isZeroDamageMob(mob)
    local mobPos = getInstancePos(mob)
    if not mobPos then
        return false
    end
    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        return false
    end
    local bestZone = nil
    local bestDist = 280
    for _, z in ipairs(zones) do
        if z and z.position then
            local d = (z.position - mobPos).Magnitude
            if d <= bestDist then
                bestDist = d
                bestZone = z
            end
        end
    end
    if not bestZone then
        return false
    end
    local zoneFs = tonumber(bestZone.fs) or 0
    if zoneFs <= 0 then
        return false
    end
    local rh = tonumber(bestZone.rh)
    if not rh or rh < 1 then
        rh = 5
    end
    local safeMult = math.max(10, rh * 2.0)
    return State.getStat("BT") > (zoneFs * safeMult)
end

local function hasNearbyDamagingMob(pos, maxDist)
    local monsters = Workspace:FindFirstChild("Monsters")
    if not monsters then
        return false, nil
    end
    local bestName = nil
    local bestD = maxDist
    for _, mob in ipairs(monsters:GetChildren()) do
        local hum = mob:FindFirstChildOfClass("Humanoid")
        local hrp = mob:FindFirstChild("HumanoidRootPart")
        if hum and hum.Health > 0 and hrp then
            local d = (hrp.Position - pos).Magnitude
            if d <= bestD and not isZeroDamageMob(mob) then
                bestD = d
                bestName = mob.Name
            end
        end
    end
    return bestName ~= nil, bestName
end

local function readPartVelocity(obj, part, prevPos, dt, cachedBv, cachedLv)
    local vel = part.AssemblyLinearVelocity
    if vel and vel.Magnitude >= 1 then
        return vel
    end
    local bv = cachedBv
    if bv then
        if bv.Parent then
            return bv.Velocity
        end
    elseif bv == nil and obj then
        local foundBv = part:FindFirstChildOfClass("BodyVelocity") or obj:FindFirstChildOfClass("BodyVelocity")
        if foundBv then
            return foundBv.Velocity
        end
    end
    local lv = cachedLv
    if lv then
        if lv.Parent then
            return lv.VectorVelocity
        end
    elseif lv == nil and obj then
        local foundLv = part:FindFirstChildOfClass("LinearVelocity") or obj:FindFirstChildOfClass("LinearVelocity")
        if foundLv then
            return foundLv.VectorVelocity
        end
    end
    if prevPos and dt > 0.001 then
        return (part.Position - prevPos) / dt
    end
    return Vector3.new(0, 0, 0)
end

-- --- Dodge Triggers ---
function DodgeService.setCounterHandler(fn)
    counterHandler = fn
end

function DodgeService.setCampHoldHandler(fn)
    campHoldHandler = type(fn) == "function" and fn or nil
end

function DodgeService.setRepThreatEvadedHandler(fn)
    remoteBindState.repThreatEvadedHandler = type(fn) == "function" and fn or nil
end

local function isRepOrCounterActive()
    return State.isCounterAttacking == true or State.activeMode == "Rep" or Config.get("rep_enabled") == true
end

local function triggerMobMicroBlink(threatPos, reason, isPenetrating)
    if State.paused or State.isQuestTalking then
        return
    end
    if Config.get("cb_mob_auto_dodge") ~= true then
        return
    end
    if not isCombatAutomationActive() or State.isDead or State.isUltraInstinctDodging then
        return
    end
    if Movement.isInSafeZone() then
        return
    end
    local now = os.clock()
    if (now - lastMobBlinkAt) < 0.25 then
        return
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return
    end
    lastMobBlinkAt = now
    mobBlinkUntil = now + (isPenetrating and 0.55 or 0.40)
    lastReason = tostring(reason or "MobAttack")
    State.recordMobDodge()

    local evadePos
    if reason == "MobBeam" or isPenetrating == true then
        local myPos = myHrp.Position
        local tx = threatPos and threatPos.X or myPos.X
        local ty = threatPos and threatPos.Y or myPos.Y
        local tz = threatPos and threatPos.Z or myPos.Z
        local dx = myPos.X - tx
        local dz = myPos.Z - tz
        local horizMag = math.sqrt(dx * dx + dz * dz)
        local dodgeCount = tonumber(State.mobDodgeCount) or 0
        local sign = (dodgeCount % 2 == 0) and 1 or -1
        local perp
        if horizMag < 1 then
            local rv = myHrp.CFrame.RightVector
            local flatR = Vector3.new(rv.X, 0, rv.Z)
            if flatR.Magnitude >= 0.05 then
                perp = flatR.Unit * sign
            else
                perp = Vector3.new(sign, 0, 0)
            end
        else
            perp = Vector3.new(-dz, 0, dx).Unit * sign
        end
        local targetY = math.max(myPos.Y + 20, ty + 210)
        evadePos = Vector3.new(myPos.X + perp.X * 36, targetY, myPos.Z + perp.Z * 36)
    elseif threatPos and (myHrp.Position.Y - threatPos.Y) >= 14 then
        local maxHoverY = math.max(threatPos.Y + 54, myHrp.Position.Y + 28)
        local nextY = math.min(myHrp.Position.Y + 22, maxHoverY)
        if nextY <= myHrp.Position.Y + 2 then
            evadePos = myHrp.Position + Vector3.new(14, 0, 0)
        else
            evadePos = Vector3.new(myHrp.Position.X, nextY, myHrp.Position.Z)
        end
    else
        local toThreat = threatPos and Vector3.new(threatPos.X - myHrp.Position.X, 0, threatPos.Z - myHrp.Position.Z) or Vector3.new(1, 0, 0)
        if toThreat.Magnitude < 0.05 then
            toThreat = Vector3.new(1, 0, 0)
        else
            toThreat = toThreat.Unit
        end
        local perp = Vector3.new(-toThreat.Z, 0, toThreat.X)
        local maxHoverY = threatPos and math.max(threatPos.Y + 54, myHrp.Position.Y + 28) or (myHrp.Position.Y + 28)
        evadePos = myHrp.Position + perp * 14 + Vector3.new(0, 16, 0)
        if evadePos.Y > maxHoverY then
            evadePos = Vector3.new(evadePos.X, maxHoverY, evadePos.Z)
        end
    end
    local lookTarget = threatPos and Vector3.new(threatPos.X, evadePos.Y, threatPos.Z) or (evadePos + myHrp.CFrame.LookVector)
    local evadeCf = (evadePos - lookTarget).Magnitude > 0.05
        and CFrame.lookAt(evadePos, lookTarget)
        or CFrame.new(evadePos)
    if type(Movement.clampToWorldBounds) == "function" then
        evadeCf = Movement.clampToWorldBounds(evadeCf)
    end
    Movement.tpTo(evadeCf, { skyPlatform = true, emergency = true })
end

local function triggerPlayerSkyBlink(threatPart, attackerName, reason, attackerPlr)
    if State.paused or State.isQuestTalking then
        return
    end
    if Config.get("surv_ui_dodge") ~= true or State.isDead then
        return
    end
    if Movement.isInSafeZone() then
        return
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return
    end
    if State.isSoulAttacking then
        State.isSoulAttacking = false
        State.fireRemote({ "Skill_SoulAttack_End" }, { priority = true })
    end
    if State.isKillingIntentActive then
        State.isKillingIntentActive = false
        State.fireRemote({ "Skill_KillingIntent_End" }, { priority = true })
    end
    local now = os.clock()
    local returnDelay = math.clamp(tonumber(Config.get("surv_ui_return_delay")) or 1.8, 0.5, 5.0)
    lastReason = string.format("%s:%s", tostring(attackerName or "Unknown"), tostring(reason or "Attack"))

    local repActive = isRepOrCounterActive()
    local repAborted = false
    if repActive and type(remoteBindState.repThreatEvadedHandler) == "function" then
        local okEv, resEv = pcall(remoteBindState.repThreatEvadedHandler, attackerPlr, reason)
        repAborted = (okEv and resEv == true)
    end

    local isFarm = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
    local proxAction = tostring(Config.get(isFarm and "surv_prox_farm_action" or "surv_prox_train_action") or "")
    local isKnownAttacker = type(attackerName) == "string" and #attackerName > 0 and attackerName ~= "Unknown"
    local hasPlayerThreat = isKnownAttacker or remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 750, true)
    local wantHop = hasPlayerThreat
        and (not repActive)
        and (proxAction == "Server Hop")
        and (not State.isDeltaKeyLocked())
    if wantHop then
        State.uiDodgeHopRequested = true
        State.uiDodgeHopReason = "UI Dodge Hop (" .. tostring(attackerName or "Unknown") .. ")"
    end

    local suppressReturn = wantHop or repActive or repAborted
    local effReturnDelay = repAborted and 0.35 or returnDelay
    local effHardCap = repAborted and 0.80 or math.max(returnDelay + 1.5, 3.5)

    if not State.isUltraInstinctDodging then
        savedReturnCFrame = suppressReturn and nil or myHrp.CFrame
        State.isUltraInstinctDodging = true
        dodgeReturnAt = now + effReturnDelay
        dodgeHardCapAt = now + effHardCap
        trackedThreatPart = threatPart
        State.recordUiDodge()
        Watcher.recordAction("UI_DODGE", lastReason)
        if type(Watcher.recordCombatEvent) == "function" then
            Watcher.recordCombatEvent("UI_DODGE", {
                reason = lastReason,
                attacker = tostring(attackerName or "Unknown"),
                wantHop = wantHop == true,
            })
        end
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
    else
        if threatPart then
            trackedThreatPart = threatPart
        end
        if suppressReturn then
            savedReturnCFrame = nil
        end
        if wantHop then
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
        end
        dodgeReturnAt = math.min(dodgeHardCapAt, math.max(dodgeReturnAt, now + returnDelay * 0.5))
        if repAborted then
            dodgeReturnAt = math.min(dodgeReturnAt, now + 0.35)
            dodgeHardCapAt = math.min(dodgeHardCapAt, now + 0.80)
        end
    end
end

local function tryCounterOrDodgePlayer(attackerPlr, threatPart, reason, projSizeMag)
    if State.paused or State.isQuestTalking then
        return false
    end
    if State.isDead or Movement.isInSafeZone() then
        return false
    end
    if attackerPlr == LocalPlayer then
        return false
    end
    if attackerPlr == nil then
        if Config.get("surv_ui_dodge") == true then
            if reason == "Projectile" or reason == "ExplosionAoE" or reason == "Nutcracker:FX" then
                local myHrp = State.getHRP()
                if not (myHrp ~= nil and remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true) == true) then
                    return false
                end
            end
            triggerPlayerSkyBlink(threatPart, "Unknown", reason, nil)
            return true
        end
        return false
    end
    if State.isFriendCached(attackerPlr, false) or KillLogService.isAllySquadMember(attackerPlr) then
        return false
    end
    local protectGoodRep = Config.get("surv_counter_protect_good_rep") ~= false
    local skipCounterForGoodRep = protectGoodRep and (State.getPlayerReputation(attackerPlr) >= 0)
    if not skipCounterForGoodRep and Config.get("surv_auto_counter") == true and type(counterHandler) == "function" then
        local okC, countered = pcall(counterHandler, attackerPlr, reason)
        if okC and countered == true then
            lastReason = string.format("Counter:%s:%s", attackerPlr.Name, tostring(reason or "Attack"))
            return true
        end
    end
    if Config.get("surv_ui_dodge") == true and not canEndurePlayerAttack(attackerPlr, projSizeMag, reason) then
        triggerPlayerSkyBlink(threatPart, attackerPlr.Name, reason, attackerPlr)
        return true
    end
    return false
end

local function handleSoulAttackBeam(inst, deferred)
    if State.paused or State.isQuestTalking then
        return
    end
    if not inst or not inst.Parent or string.sub(inst.Name, 1, 14) ~= "SoulAttackBeam" then
        return
    end
    if State.isDead or Movement.isInSafeZone() then
        return
    end
    local myChar = State.getCharacter()
    local myHrp = State.getHRP()
    if not myChar or not myHrp then
        return
    end
    local targetsMe = inst:IsDescendantOf(myChar)
    local attackerPlr = nil
    local beam = inst:IsA("Beam") and inst or inst:FindFirstChildWhichIsA("Beam", true)
    if beam then
        local a0 = beam.Attachment0
        local a1 = beam.Attachment1
        if a0 == nil or a1 == nil then
            local attempt = type(deferred) == "number" and deferred or (deferred == true and 1 or 0)
            if attempt < 3 then
                task.defer(handleSoulAttackBeam, inst, attempt + 1)
            end
            return
        end
        local m0 = a0:FindFirstAncestorOfClass("Model")
        local m1 = a1:FindFirstAncestorOfClass("Model")
        local monsters = Workspace:FindFirstChild("Monsters")
        if m0 == myChar or a0:IsDescendantOf(myChar) then
            targetsMe = true
            if monsters and m1 and m1:IsDescendantOf(monsters) then
                return
            end
            attackerPlr = m1 and Players:GetPlayerFromCharacter(m1) or nil
            if not attackerPlr then
                return
            end
        elseif m1 == myChar or a1:IsDescendantOf(myChar) then
            targetsMe = true
            if monsters and m0 and m0:IsDescendantOf(monsters) then
                return
            end
            attackerPlr = m0 and Players:GetPlayerFromCharacter(m0) or nil
            if not attackerPlr then
                return
            end
        end
    end
    local beamPos = getInstancePos(inst)
    if not targetsMe and beamPos and (not State.isSoulAttacking) and (beamPos - myHrp.Position).Magnitude <= 16 then
        targetsMe = true
    end
    if not targetsMe then
        return
    end
    if not attackerPlr then
        if State.isSoulAttacking == true then
            return
        end
        attackerPlr = resolveProjectileAttacker(beamPos or myHrp.Position, nil)
    end
    if attackerPlr == LocalPlayer then
        return
    end
    tryCounterOrDodgePlayer(attackerPlr, inst:IsA("BasePart") and inst or nil, "SoulAttackBeam", 0)
end

-- --- Projectile Heartbeat ---
local function stepProjectiles(dt)
    pcall(function()
        local now = os.clock()
        local myHrp = State.getHRP()
        for i = #trackedProjectiles, 1, -1 do
            local entry = trackedProjectiles[i]
            if not entry.obj.Parent or not entry.part.Parent or (now - entry.bornAt) > 3.0 or entry.triggered then
                table.remove(trackedProjectiles, i)
            elseif myHrp then
                local pos = entry.part.Position
                local vel = readPartVelocity(entry.obj, entry.part, entry.prevPos, dt, entry.bv, entry.lv)
                entry.prevPos = pos
                local speed = vel.Magnitude
                local toMe = myHrp.Position - pos
                local dist = toMe.Magnitude
                if dist > 0.01 and speed >= 8 then
                    local dir = vel.Unit
                    local dot = dir:Dot(toMe.Unit)
                    if dot > 0.60 then
                        local projDist = toMe:Dot(dir)
                        local eta = projDist / speed
                        local closestPt = pos + dir * projDist
                        local cpa = (myHrp.Position - closestPt).Magnitude
                        local sz = entry.part.Size
                        local radius = math.max(sz.X, sz.Y, sz.Z) * 0.5
                        local cpaMargin = entry.fromMob and 12 or 32
                        if eta >= 0 and eta <= 1.2 and cpa <= (radius + cpaMargin) then
                            entry.triggered = true
                            if entry.fromMob then
                                if not (entry.mobModel and isZeroDamageMob(entry.mobModel)) then
                                    remoteBindState.lastMobName = entry.mobModel and tostring(entry.mobModel.Name) or "ProjectileMob"
                                    triggerMobMicroBlink(pos, "MobProjectile", false)
                                end
                            elseif Config.get("surv_ui_dodge") == true or Config.get("surv_auto_counter") == true then
                                local attacker = resolveProjectileAttacker(pos, dir)
                                tryCounterOrDodgePlayer(attacker, entry.part, "Projectile", sz.Magnitude)
                            end
                        end
                    end
                elseif (not entry.fromMob) and (now - entry.bornAt) <= 1.5 then
                    local sz = entry.part.Size
                    local radius = math.max(sz.X, sz.Y, sz.Z) * 0.5
                    local expanding = sz.Magnitude > ((entry.initSizeMag or 0) + 1.5)
                    if dist <= math.max(radius + 28, 42)
                        and (expanding or dist <= 24)
                        and hasNearbyNonAllyPlayer(pos, 650)
                    then
                        if Config.get("surv_ui_dodge") == true or Config.get("surv_auto_counter") == true then
                            entry.triggered = true
                            local attacker = resolveProjectileAttacker(pos, nil)
                            tryCounterOrDodgePlayer(attacker, entry.part, "ExplosionAoE", sz.Magnitude)
                        end
                    end
                end
            end
        end
    end)

    if #trackedProjectiles == 0 and heartbeatConn then
        heartbeatConn:Disconnect()
        heartbeatConn = nil
    end
end

local function ensureHeartbeat()
    if heartbeatConn then
        return
    end
    heartbeatConn = RunService.Heartbeat:Connect(stepProjectiles)
end

-- --- Event Hooks ---
local function hookMob(mob)
    if not mob or mobConns[mob] then
        return
    end
    local attrConn = mob:GetAttributeChangedSignal("CurrentAction"):Connect(function()
        if Config.get("cb_mob_auto_dodge") ~= true or not isCombatAutomationActive() then
            return
        end
        local action = mob:GetAttribute("CurrentAction")
        if type(action) ~= "string" or #action == 0 or IGNORED_MOB_ACTIONS[action] then
            return
        end
        local animNameLower = string.lower(action)
        local isPunchAction = string.find(animNameLower, "punch", 1, true) ~= nil
        local mobHum = mob:FindFirstChildOfClass("Humanoid")
        local mobHrp = mob:FindFirstChild("HumanoidRootPart")
        local myHrp = State.getHRP()
        if not (mobHum and mobHum.Health > 0 and mobHrp and myHrp) then
            return
        end
        if isZeroDamageMob(mob) then
            return
        end
        if isPunchAction then
            if (myHrp.Position.Y - mobHrp.Position.Y) >= 16
                or (mobHrp.Position - myHrp.Position).Magnitude > 22
            then
                return
            end
        end
        local maxRange = remoteBindState.getEffectiveMobThreatRadius()
        if (mobHrp.Position - myHrp.Position).Magnitude <= maxRange then
            if type(Watcher.recordCombatEvent) == "function" then
                local nowLog = os.clock()
                local logMap = remoteBindState.lastEventLogAt or {}
                remoteBindState.lastEventLogAt = logMap
                if (nowLog - (logMap.MobAction or 0)) >= 0.25 then
                    logMap.MobAction = nowLog
                    Watcher.recordCombatEvent("MobAction", {
                        attacker = mob.Name,
                        skill = action,
                        dist = math.floor((mobHrp.Position - myHrp.Position).Magnitude * 10) / 10,
                        hpPct = math.floor((State.getHpPercent() or 0) * 10) / 10,
                    })
                end
            end
            remoteBindState.lastMobName = tostring(mob.Name)
            triggerMobMicroBlink(mobHrp.Position, "MobAction:" .. action, false)
        end
    end)
    local clawConn = mob:GetAttributeChangedSignal("ClawAim"):Connect(function()
        if Config.get("cb_mob_auto_dodge") ~= true or not isCombatAutomationActive() then
            return
        end
        local clawAim = mob:GetAttribute("ClawAim")
        if clawAim == nil or clawAim == false or clawAim == "" then
            return
        end
        local mobHum = mob:FindFirstChildOfClass("Humanoid")
        local mobHrp = mob:FindFirstChild("HumanoidRootPart")
        local myHrp = State.getHRP()
        if not (mobHum and mobHum.Health > 0 and mobHrp and myHrp) then
            return
        end
        if isZeroDamageMob(mob) then
            return
        end
        local maxRange = remoteBindState.getEffectiveMobThreatRadius()
        if (mobHrp.Position - myHrp.Position).Magnitude <= maxRange then
            remoteBindState.lastMobName = tostring(mob.Name)
            triggerMobMicroBlink(mobHrp.Position, "ClawAim:" .. tostring(mob.Name), true)
        end
    end)
    local ancConn = mob.AncestryChanged:Connect(function(_, parent)
        if not parent and mobConns[mob] then
            disconnectList(mobConns[mob])
            mobConns[mob] = nil
        end
    end)
    mobConns[mob] = { attrConn, clawConn, ancConn }
end

local function hookMonstersFolder(monsters)
    for _, mob in ipairs(monsters:GetChildren()) do
        hookMob(mob)
    end
    table.insert(connections, monsters.ChildAdded:Connect(function(mob)
        hookMob(mob)
    end))
end

function remoteBindState.hookNutcrackerFolder(folder)
    if remoteBindState.nutcrackerConn then
        pcall(function()
            remoteBindState.nutcrackerConn:Disconnect()
        end)
        remoteBindState.nutcrackerConn = nil
    end
    if not folder then
        return
    end
    local okConn, conn = pcall(function()
        return folder.ChildAdded:Connect(function(obj)
            if Config.get("surv_ui_dodge") ~= true and Config.get("surv_auto_counter") ~= true then
                return
            end
            local myHrp = State.getHRP()
            if not myHrp then
                return
            end
            local part = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart", true)
            if not part then
                return
            end
            local now = os.clock()
            local distToMe = (part.Position - myHrp.Position).Magnitude
            local cachedBv = part:FindFirstChildOfClass("BodyVelocity") or obj:FindFirstChildOfClass("BodyVelocity") or false
            local cachedLv = part:FindFirstChildOfClass("LinearVelocity") or obj:FindFirstChildOfClass("LinearVelocity") or false
            local vel = readPartVelocity(obj, part, nil, 0, cachedBv, cachedLv)
            local toMe = myHrp.Position - part.Position
            local movingAway = vel.Magnitude >= 8 and toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) < -0.2
            local approachingMe = vel.Magnitude >= 8 and toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) > 0.2
            local hasDangerNearby = remoteBindState.hasNearbyDangerousPlayer(part.Position, 650, true)
            if remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, true) then
                return
            end
            if not hasDangerNearby then
                if (now - remoteBindState.getLastLocalSkillCastAt()) <= 1.5
                    and (isCombatAutomationActive()
                        or distToMe <= 24
                        or select(1, isNearLiveMob(part.Position, 55))
                        or movingAway
                        or remoteBindState.isSelfSkillEffectName(obj.Name)
                        or remoteBindState.isSelfSkillEffectName(part.Name))
                then
                    return
                end
            end
            if distToMe <= 24 and hasDangerNearby then
                local attacker = resolveProjectileAttacker(part.Position, nil)
                if attacker == LocalPlayer then
                    return
                end
                if (attacker ~= nil and attacker ~= LocalPlayer) or approachingMe then
                    tryCounterOrDodgePlayer(attacker, part, "Nutcracker:FX", part.Size.Magnitude)
                    return
                end
            end
            table.insert(trackedProjectiles, {
                obj = obj,
                part = part,
                bv = cachedBv,
                lv = cachedLv,
                prevPos = part.Position,
                initSizeMag = part.Size.Magnitude,
                bornAt = now,
                fromMob = false,
                mobPos = nil,
                mobModel = nil,
                triggered = false,
            })
            ensureHeartbeat()
        end)
    end)
    if okConn and conn then
        remoteBindState.nutcrackerConn = conn
    end
end

function remoteBindState.pruneSkillLooksConns()
    for f, entry in pairs(remoteBindState.skillLooksConns) do
        if (not f) or (not f.Parent) then
            if type(entry) == "table" then
                if entry.childConn then
                    pcall(function()
                        entry.childConn:Disconnect()
                    end)
                end
                if entry.ancestryConn then
                    pcall(function()
                        entry.ancestryConn:Disconnect()
                    end)
                end
            elseif entry then
                pcall(function()
                    entry:Disconnect()
                end)
            end
            remoteBindState.skillLooksConns[f] = nil
        end
    end
end

function remoteBindState.hookSkillLooksFolder(folder)
    if not folder or not folder:IsA("Folder") then
        return
    end
    remoteBindState.pruneSkillLooksConns()
    if remoteBindState.skillLooksConns[folder] then
        return
    end
    local childConn = folder.ChildAdded:Connect(function(sub)
        if not sub or not sub.Parent then
            return
        end
        local subPart = sub:IsA("BasePart") and sub or sub:FindFirstChildWhichIsA("BasePart", true)
        local isBeam, beamMob = remoteBindState.isMonsterBeamVfx(sub, subPart)
        if isBeam then
            if beamMob and isZeroDamageMob(beamMob) then
                return
            end
            if subPart then
                table.insert(trackedProjectiles, {
                    obj = sub,
                    part = subPart,
                    bv = false,
                    lv = false,
                    prevPos = subPart.Position,
                    initSizeMag = subPart.Size.Magnitude,
                    bornAt = os.clock(),
                    fromMob = true,
                    mobPos = beamMob and getInstancePos(beamMob) or nil,
                    mobModel = beamMob,
                    triggered = false,
                })
                ensureHeartbeat()
            end
        end
    end)
    local ancestryConn = nil
    local function cleanupFolderConn()
        if childConn then
            pcall(function()
                childConn:Disconnect()
            end)
            childConn = nil
        end
        if ancestryConn then
            pcall(function()
                ancestryConn:Disconnect()
            end)
            ancestryConn = nil
        end
        remoteBindState.skillLooksConns[folder] = nil
    end
    ancestryConn = folder.AncestryChanged:Connect(function(_, parent)
        if parent == nil or folder.Parent == nil then
            cleanupFolderConn()
        end
    end)
    remoteBindState.skillLooksConns[folder] = {
        childConn = childConn,
        ancestryConn = ancestryConn,
    }
end

local function hookEffectsFolder(effects)
    local existingSkillLooks = effects:FindFirstChild("SkillLooks")
    if existingSkillLooks then
        remoteBindState.hookSkillLooksFolder(existingSkillLooks)
    end
    table.insert(connections, effects.ChildAdded:Connect(function(obj)
        if Config.get("cb_mob_auto_dodge") ~= true
            and Config.get("surv_ui_dodge") ~= true
            and Config.get("surv_auto_counter") ~= true
        then
            return
        end
        if string.sub(obj.Name, 1, 14) == "SoulAttackBeam" then
            handleSoulAttackBeam(obj)
            return
        end
        if IGNORED_COSMETIC_VFX[obj.Name] then
            return
        end
        if obj.Name == "SkillLooks" and obj:IsA("Folder") then
            remoteBindState.hookSkillLooksFolder(obj)
            return
        end
        local myHrp = State.getHRP()
        if not myHrp then
            return
        end
        local expInst = obj:IsA("Explosion") and obj or obj:FindFirstChildWhichIsA("Explosion", true)
        local part = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart", true)
        if not part then
            if expInst then
                local expPos = expInst.Position
                if (expPos - myHrp.Position).Magnitude <= 48
                    and not select(1, isNearLiveMob(expPos, 18))
                    and remoteBindState.hasNearbyDangerousPlayer(expPos, 650, true)
                then
                    tryCounterOrDodgePlayer(resolveProjectileAttacker(expPos, nil), nil, "ExplosionAoE", tonumber(expInst.BlastRadius) or 0)
                end
            end
            return
        end
        local distToMe = (part.Position - myHrp.Position).Magnitude
        local now = os.clock()
        local isMobBeamVfx, beamMobModel = remoteBindState.isMonsterBeamVfx(obj, part)
        if isMobBeamVfx then
            local nearBeamMob, nearBeamMobPos, nearBeamMobModel = isNearLiveMob(part.Position, 24)
            local ownerMob = beamMobModel or nearBeamMobModel
            if ownerMob and isZeroDamageMob(ownerMob) then
                return
            end
            table.insert(trackedProjectiles, {
                obj = obj,
                part = part,
                bv = false,
                lv = false,
                prevPos = part.Position,
                initSizeMag = part.Size.Magnitude,
                bornAt = now,
                fromMob = true,
                mobPos = nearBeamMob and nearBeamMobPos or (ownerMob and getInstancePos(ownerMob) or nil),
                mobModel = ownerMob,
                triggered = false,
            })
            ensureHeartbeat()
            return
        end
        local cachedBv = part:FindFirstChildOfClass("BodyVelocity") or obj:FindFirstChildOfClass("BodyVelocity") or false
        local cachedLv = part:FindFirstChildOfClass("LinearVelocity") or obj:FindFirstChildOfClass("LinearVelocity") or false
        local vel = readPartVelocity(obj, part, nil, 0, cachedBv, cachedLv)
        local toMe = myHrp.Position - part.Position
        local hasDangerNearby = remoteBindState.hasNearbyDangerousPlayer(part.Position, 650, true)
        local movingAwayFromMe = vel.Magnitude >= 8
            and toMe.Magnitude > 0.01
            and vel.Unit:Dot(toMe.Unit) < -0.2
        if remoteBindState.isVerifiedSelfProjectileSpawn(obj, part, distToMe, now, false) then
            return
        end
        if not hasDangerNearby then
            if (now - remoteBindState.getLastLocalSkillCastAt()) <= 1.5
                and (isCombatAutomationActive()
                    or distToMe <= 24
                    or select(1, isNearLiveMob(part.Position, 55))
                    or movingAwayFromMe
                    or remoteBindState.isSelfSkillEffectName(obj.Name)
                    or remoteBindState.isSelfSkillEffectName(part.Name))
            then
                return
            end
        end
        if (not hasDangerNearby) and distToMe <= 12 and vel.Magnitude >= 8 then
            if toMe.Magnitude > 0.01 and vel.Unit:Dot(toMe.Unit) <= 0.1 then
                return
            end
        end
        local fromMob, mobPos, mobModel = isNearLiveMob(part.Position, 18)
        local isBlastPart = (expInst ~= nil) or isBlastEffectName(obj.Name) or isBlastEffectName(part.Name)
        if isBlastPart
            and distToMe <= 48
            and (not fromMob)
            and hasDangerNearby
        then
            local attacker = resolveProjectileAttacker(part.Position, nil)
            tryCounterOrDodgePlayer(attacker, part, "ExplosionAoE", part.Size.Magnitude)
            return
        end
        table.insert(trackedProjectiles, {
            obj = obj,
            part = part,
            bv = cachedBv,
            lv = cachedLv,
            prevPos = part.Position,
            initSizeMag = part.Size.Magnitude,
            bornAt = now,
            fromMob = fromMob,
            mobPos = mobPos,
            mobModel = mobModel,
            triggered = false,
        })
        ensureHeartbeat()
    end))
end

local function handleRemoteClientEvent(...)
    if State.paused or State.isQuestTalking then
        return
    end
    local args = { ... }
    if type(args[1]) == "table" then
        args = args[1]
    end
    local evt = args[1]
    local myChar = State.getCharacter()
    local myHrp = State.getHRP()
    if not myChar or not myHrp then
        return
    end
    if evt == "CreateNPCBeam_Client" and type(args[2]) == "table" then
        local data = args[2]
        local startPos = data.startPosition
        local dir = data.direction
        local maxDist = tonumber(data.maxDistance) or 60
        remoteBindState.lastNpcBeamAt = os.clock()
        remoteBindState.lastNpcBeamStartPos = typeof(startPos) == "Vector3" and startPos or nil
        remoteBindState.lastNpcBeamDir = (typeof(dir) == "Vector3" and dir.Magnitude > 0.01) and dir.Unit or nil
        remoteBindState.lastNpcBeamNpc = typeof(data.npc) == "Instance" and data.npc or nil
        if typeof(startPos) == "Vector3" and typeof(dir) == "Vector3" and dir.Magnitude > 0.01 then
            local seg = dir.Unit * maxDist
            local lenSq = seg:Dot(seg)
            local t = lenSq > 0 and math.clamp((myHrp.Position - startPos):Dot(seg) / lenSq, 0, 1) or 0
            local closest = startPos + seg * t
            if (myHrp.Position - closest).Magnitude <= 16 then
                if type(Watcher.recordCombatEvent) == "function" then
                    local nowLog = os.clock()
                    local logMap = remoteBindState.lastEventLogAt or {}
                    remoteBindState.lastEventLogAt = logMap
                    if (nowLog - (logMap.CreateNPCBeam_Client or 0)) >= 0.25 then
                        logMap.CreateNPCBeam_Client = nowLog
                        Watcher.recordCombatEvent("CreateNPCBeam_Client", {
                            attacker = typeof(data.npc) == "Instance" and data.npc.Name or tostring(data.npc or "NPC"),
                            dist = math.floor((myHrp.Position - startPos).Magnitude * 10) / 10,
                            hpPct = math.floor((State.getHpPercent() or 0) * 10) / 10,
                        })
                    end
                end
                local nearMob, _, mobModel = isNearLiveMob(startPos, 24)
                if nearMob and mobModel and isZeroDamageMob(mobModel) then
                    return
                end
                remoteBindState.lastMobName = typeof(data.npc) == "Instance" and data.npc.Name or tostring(data.npc or (mobModel and mobModel.Name) or "NPC")
                triggerMobMicroBlink(startPos, "MobBeam", true)
            end
        end
    elseif evt == "UseSkill" then
        local directTarget = args[4] == myChar or args[4] == myHrp or (typeof(args[4]) == "Instance" and args[4]:IsDescendantOf(myChar))
        local targetMatch = directTarget
        if not targetMatch then
            local pos = nil
            if typeof(args[5]) == "CFrame" then
                pos = args[5].Position
            elseif typeof(args[5]) == "Vector3" then
                pos = args[5]
            end
            if pos and (pos - myHrp.Position).Magnitude <= 50 then
                targetMatch = true
            end
        end
        local attackerObj = args[3]
        local monsters = Workspace:FindFirstChild("Monsters")
        local isMobAttacker = typeof(attackerObj) == "Instance" and monsters and attackerObj:IsDescendantOf(monsters)
        local attackerPlr = (not isMobAttacker) and resolvePlayerFromObj(attackerObj) or nil
        if (not targetMatch) and attackerPlr and attackerPlr ~= LocalPlayer
            and not State.isFriendCached(attackerPlr, false)
            and not KillLogService.isAllySquadMember(attackerPlr)
            and typeof(args[4]) == "Instance"
        then
            local tPos = getInstancePos(args[4])
            if tPos and (tPos - myHrp.Position).Magnitude <= 45 then
                targetMatch = true
            end
        end
        if targetMatch then
            if type(Watcher.recordCombatEvent) == "function" then
                Watcher.recordCombatEvent("UseSkill", {
                    skill = tostring(args[2] or "Skill"),
                    isMob = isMobAttacker == true,
                    attacker = attackerPlr and attackerPlr.Name or tostring(attackerObj or "nil"),
                })
            end
            if isMobAttacker then
                local mobModel = attackerObj
                while mobModel and mobModel.Parent ~= monsters do
                    mobModel = mobModel.Parent
                end
                if mobModel and isZeroDamageMob(mobModel) then
                    return
                end
                remoteBindState.lastMobName = mobModel and tostring(mobModel.Name) or tostring(attackerObj or "Mob")
                triggerMobMicroBlink(getInstancePos(attackerObj) or myHrp.Position, "MobSkill", true)
            elseif attackerPlr ~= LocalPlayer then
                if (not directTarget) and attackerPlr ~= nil and canEndurePlayerAttack(attackerPlr, 0, "Projectile") then
                    return
                end
                tryCounterOrDodgePlayer(attackerPlr, nil, tostring(args[2] or "Skill"), 0)
            end
        end
    elseif evt == "CreateDamageBbGui" then
        local dmgAmount = tonumber(args[2]) or 0
        local dmgTarget = args[3]
        local iconId = tonumber(args[4]) or 0
        local hitsMe = (dmgTarget == LocalPlayer)
            or (dmgTarget == myChar)
            or (resolvePlayerFromObj(dmgTarget) == LocalPlayer)
        if hitsMe then
            if type(Watcher.recordCombatEvent) == "function" then
                Watcher.recordCombatEvent("CreateDamageBbGui", {
                    amount = dmgAmount,
                    iconId = iconId,
                    isBtDamaging = State.isBtDamaging == true,
                })
            end
            local hoverMobRad = remoteBindState.getEffectiveMobThreatRadius()
            local maxHp = State.getEffectiveMaxHp()
            local isSignificant
            if dmgAmount > 0 and maxHp > 0 then
                isSignificant = dmgAmount >= (maxHp * 0.10)
            else
                isSignificant = (iconId == 2429890961 or iconId == 2429890438)
            end
            local nearMob, nearMobName = hasNearbyDamagingMob(myHrp.Position, hoverMobRad)
            local recentNpcDmg = (os.clock() - (tonumber(remoteBindState.lastNpcDamageAt) or 0)) <= 3.0
            local nearExposedPlayer = hasNearbyNonAllyPlayer(myHrp.Position, 650, true)
            local nearClosePlayer = hasNearbyNonAllyPlayer(myHrp.Position, 300, true)
            local likelyPlayerHit = nearClosePlayer
                or (nearExposedPlayer and ((not nearMob and not recentNpcDmg) or (maxHp > 0 and dmgAmount >= (maxHp * 0.18))))
            local hasDangerPlayer = remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true)
            local btPlayerHit = (State.isBtDamaging == true)
                and hasDangerPlayer
                and likelyPlayerHit
                and ((maxHp > 0 and dmgAmount >= (maxHp * 0.15)) or (dmgAmount <= 0 and (iconId == 2429890961 or iconId == 2429890438)))
            if ((not State.isBtDamaging) and isSignificant) or btPlayerHit then
                if likelyPlayerHit then
                    local attacker = resolveProjectileAttacker(myHrp.Position, nil)
                    if attacker ~= LocalPlayer then
                        tryCounterOrDodgePlayer(attacker, nil, "BurstDamage", 0)
                    end
                elseif (not State.isBtDamaging) and (nearMob or recentNpcDmg) then
                    remoteBindState.lastMobName = tostring(nearMobName or "Mob")
                    triggerMobMicroBlink(myHrp.Position, "MobDamageBbGui", false)
                end
            end
        end
    elseif evt == "CreateNPCDamage" then
        local info = args[2]
        if type(info) == "table" then
            remoteBindState.lastNpcDamageAt = os.clock()
        end
        if type(info) == "table" and info.reflect == true then
            local dmgAmt = tonumber(info.damage or info.Damage or info.amount or info.Amount or info.dmg) or 0
            local maxHp = State.getEffectiveMaxHp()
            if type(Watcher.recordCombatEvent) == "function" then
                Watcher.recordCombatEvent("ReflectDamage", {
                    amount = dmgAmt,
                    pct = (maxHp > 0 and dmgAmt > 0) and (math.floor((dmgAmt / maxHp) * 1000) / 10) or 0,
                    target = tostring(info.npc or info.name or info.target or ""),
                })
            end
            if maxHp > 0 and dmgAmt > maxHp * 0.15 then
                if State.getHpPercent() <= 35 then
                    State.isCombatRetreating = true
                    Movement.tpToSkyPerch({ emergency = true })
                else
                    triggerMobMicroBlink(myHrp.Position, "ReflectDamage", true)
                end
            end
        elseif type(info) == "table" then
            if type(Watcher.recordCombatEvent) == "function" then
                local nowLog = os.clock()
                local logMap = remoteBindState.lastEventLogAt or {}
                remoteBindState.lastEventLogAt = logMap
                if (nowLog - (logMap.CreateNPCDamage or 0)) >= 0.25 then
                    logMap.CreateNPCDamage = nowLog
                    local dmgAmt = tonumber(info.damage or info.Damage or info.amount or info.Amount or info.dmg) or 0
                    local mobPos = typeof(info.model) == "Instance" and getInstancePos(info.model) or nil
                    local distVal = mobPos and (math.floor((myHrp.Position - mobPos).Magnitude * 10) / 10) or -1
                    Watcher.recordCombatEvent("CreateNPCDamage", {
                        attacker = typeof(info.model) == "Instance" and info.model.Name or tostring(info.npc or info.name or "NPC"),
                        amount = dmgAmt,
                        dist = distVal,
                        hpPct = math.floor((State.getHpPercent() or 0) * 10) / 10,
                    })
                end
            end
        end
    elseif evt == "SpecialVFX" then
        local vfxTag = tostring(args[2] or "")
        local subTag = tostring(args[3] or "")
        if IGNORED_SPECIAL_VFX[vfxTag] or IGNORED_SPECIAL_VFX[subTag] then
            return
        end
        local subLow = string.lower(subTag)
        if subLow == "end" or subLow == "stop" or subLow == "clear"
            or subLow == "remove" or subLow == "despawn" or subLow == "cleanup"
            or string.find(subLow, "despawn", 1, true) ~= nil
            or string.find(subLow, "cleanup", 1, true) ~= nil
        then
            return
        end

        local monstersFolder = Workspace:FindFirstChild("Monsters")
        local casterObj = args[4]
        local targetObj = args[5]
        if typeof(casterObj) == "Instance" then
            if casterObj == myChar or casterObj == LocalPlayer or casterObj:IsDescendantOf(myChar) then
                return
            end
            if monstersFolder and (casterObj == monstersFolder or casterObj:IsDescendantOf(monstersFolder)) then
                return
            end
        end
        if typeof(targetObj) == "Instance" and monstersFolder and (targetObj == monstersFolder or targetObj:IsDescendantOf(monstersFolder)) then
            return
        end

        local casterPlr = resolvePlayerFromObj(casterObj)
        if casterPlr == LocalPlayer then
            return
        end
        if subTag == "Cast" then
            if casterPlr
                and casterPlr ~= LocalPlayer
                and not State.isFriendCached(casterPlr, false)
                and not KillLogService.isAllySquadMember(casterPlr)
            then
                local casterPos = getInstancePos(casterPlr.Character or casterObj)
                if casterPos then
                    local dist = (casterPos - myHrp.Position).Magnitude
                    if dist <= 650 then
                        local isThreatHistory = KillLogService.isBlackListed(casterPlr)
                            or KillLogService.isEnemySquadMember(casterPlr)
                            or KillLogService.isRevengeTarget(casterPlr)
                        local aimedAtMe = false
                        local casterHrp = casterPlr.Character and casterPlr.Character:FindFirstChild("HumanoidRootPart")
                        if casterHrp and casterHrp:IsA("BasePart") then
                            local toMe = myHrp.Position - casterHrp.Position
                            local mag = toMe.Magnitude
                            if mag > 0.01 then
                                local toMeUnit = toMe / mag
                                if casterHrp.CFrame.LookVector:Dot(toMeUnit) >= 0.819 then
                                    aimedAtMe = true
                                end
                            end
                        end
                        if dist <= 240 or isThreatHistory or aimedAtMe then
                            if type(Watcher.recordCombatEvent) == "function" then
                                Watcher.recordCombatEvent("SpecialVFX", {
                                    tag = vfxTag,
                                    sub = subTag,
                                    caster = casterPlr.Name,
                                    dist = math.floor(dist),
                                })
                            end
                            tryCounterOrDodgePlayer(casterPlr, nil, "SpecialCast:" .. vfxTag, 0)
                        end
                    end
                end
            end
            return
        end
        if vfxTag == "Nutcracker" and subTag == "Fly" then
            local payload = (type(args[6]) == "table" and args[6])
                or (type(args[5]) == "table" and args[5])
                or nil
            local isHostileNut = (casterPlr == nil)
                or (not State.isFriendCached(casterPlr, false) and not KillLogService.isAllySquadMember(casterPlr))
            if payload and isHostileNut then
                local fromRaw = payload.From
                local fromPos = (typeof(fromRaw) == "CFrame" and fromRaw.Position)
                    or (typeof(fromRaw) == "Vector3" and fromRaw)
                    or nil
                local dir = payload.Dir
                local reach = tonumber(payload.Reach) or 120
                if fromPos and typeof(dir) == "Vector3" and dir.Magnitude > 0.01 and reach > 0 then
                    if casterPlr == nil
                        and (os.clock() - (State.lastSelfProjectileAt or 0)) <= 0.85
                        and (fromPos - myHrp.Position).Magnitude <= 16
                    then
                        return
                    end
                    local seg = dir.Unit * reach
                    local lenSq = seg:Dot(seg)
                    local t = lenSq > 0 and math.clamp((myHrp.Position - fromPos):Dot(seg) / lenSq, 0, 1) or 0
                    local closest = fromPos + seg * t
                    if (myHrp.Position - closest).Magnitude <= 24 then
                        local attackerPlr = casterPlr or resolveProjectileAttacker(fromPos, dir.Unit)
                        if attackerPlr ~= LocalPlayer then
                            if type(Watcher.recordCombatEvent) == "function" then
                                Watcher.recordCombatEvent("SpecialVFX", {
                                    tag = vfxTag,
                                    sub = subTag,
                                    caster = attackerPlr and attackerPlr.Name or tostring(casterObj or "nil"),
                                    speed = tonumber(payload.Speed) or 0,
                                })
                            end
                            tryCounterOrDodgePlayer(attackerPlr, nil, "Nutcracker:Fly", 0)
                        end
                    end
                end
            end
            return
        end
        local targetMatchesMe = typeof(targetObj) == "Instance"
            and (targetObj == myChar or targetObj == LocalPlayer or targetObj:IsDescendantOf(myChar))

        if (vfxTag == "HellfireChain" or vfxTag == "Gate") and subTag == "Gate" then
            if casterPlr and casterPlr ~= LocalPlayer
                and not State.isFriendCached(casterPlr, false)
                and not KillLogService.isAllySquadMember(casterPlr) then
                local payload = (type(args[6]) == "table" and typeof(args[6].Floor) == "Vector3" and args[6])
                    or (type(args[5]) == "table" and typeof(args[5].Floor) == "Vector3" and args[5])
                    or nil
                local floorPos = payload and payload.Floor or nil
                if typeof(floorPos) == "Vector3" and myHrp then
                    local radius = (payload and tonumber(payload.Radius)) or 30
                    if (floorPos - myHrp.Position).Magnitude <= (radius + 6) then
                        if type(Watcher.recordCombatEvent) == "function" then
                            Watcher.recordCombatEvent("SpecialVFX", {
                                tag = vfxTag,
                                sub = subTag,
                                caster = casterPlr.Name,
                                radius = radius,
                            })
                        end
                        tryCounterOrDodgePlayer(casterPlr, nil, "HellGate", 0)
                    end
                end
            end
            return
        end
        local isPullOrReap = (SPECIAL_HIT_SUBTAGS[vfxTag] == true or SPECIAL_HIT_SUBTAGS[subTag] == true)
        if isPullOrReap then
            if targetMatchesMe then
                local reasonName = SPECIAL_HIT_SUBTAGS[subTag] and subTag or vfxTag
                local attackerPlr = casterPlr
                if not attackerPlr then
                    attackerPlr = resolveProjectileAttacker(myHrp.Position, nil)
                end
                if type(Watcher.recordCombatEvent) == "function" then
                    Watcher.recordCombatEvent("SpecialVFX", {
                        tag = vfxTag,
                        sub = subTag,
                        caster = attackerPlr and attackerPlr.Name or tostring(casterObj or "nil"),
                    })
                end
                if attackerPlr ~= LocalPlayer then
                    tryCounterOrDodgePlayer(attackerPlr, nil, reasonName, 0)
                end
            end
            return
        end

        local isHostileCaster = (casterPlr ~= nil)
            and (not State.isFriendCached(casterPlr, false))
            and (not KillLogService.isAllySquadMember(casterPlr))
        if targetMatchesMe and (casterPlr == nil or isHostileCaster) then
            local attackerPlr = casterPlr or resolveProjectileAttacker(myHrp.Position, nil)
            if attackerPlr ~= LocalPlayer then
                tryCounterOrDodgePlayer(attackerPlr, nil, "SpecialVFX:" .. vfxTag, 0)
            end
            return
        end
        if isHostileCaster then
            local aoeHit = false
            for i = 5, 7 do
                local payload = args[i]
                if type(payload) == "table" then
                    local rawAt = payload.At
                    local atPos = (typeof(rawAt) == "CFrame" and rawAt.Position)
                        or (typeof(rawAt) == "Vector3" and rawAt)
                        or nil
                    local vPos = payload.Floor or payload.Position or payload.Pos or payload.TargetPos or payload.Center or payload.Origin or atPos
                    if typeof(vPos) == "Vector3" then
                        local rad = (tonumber(payload.Radius or payload.Range or payload.AoE) or 30) + 6
                        if (vPos - myHrp.Position).Magnitude <= rad then
                            aoeHit = true
                            break
                        end
                    end
                end
            end
            if aoeHit then
                tryCounterOrDodgePlayer(casterPlr, nil, "SpecialVFX:" .. vfxTag, 0)
            end
        end
    end
end

local function bindCharacterHealth(char)
    if charHealthConn then
        pcall(function()
            charHealthConn:Disconnect()
        end)
        charHealthConn = nil
    end
    if charDescConn then
        pcall(function()
            charDescConn:Disconnect()
        end)
        charDescConn = nil
    end
    lastHealth = nil
    if not char then
        return
    end
    charDescConn = char.DescendantAdded:Connect(function(desc)
        if string.sub(desc.Name, 1, 14) == "SoulAttackBeam" then
            handleSoulAttackBeam(desc)
        end
    end)
    local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
    if not hum or (LocalPlayer and LocalPlayer.Character ~= char) then
        return
    end
    lastHealth = hum.Health
    charHealthConn = hum.HealthChanged:Connect(function(newHp)
        local prevHp = lastHealth
        lastHealth = newHp
        if not prevHp or newHp <= 0 or newHp >= prevHp or hum.MaxHealth <= 0 then
            return
        end
        if State.paused or State.isQuestTalking then
            return
        end
        if (Config.get("surv_ui_dodge") ~= true and Config.get("surv_auto_counter") ~= true)
            or State.isDead or State.isUltraInstinctDodging or Movement.isInSafeZone()
        then
            return
        end
        local dropPct = ((prevHp - newHp) / hum.MaxHealth) * 100
        local hpPctNow = (newHp / hum.MaxHealth) * 100
        if dropPct >= 5 and type(Watcher.recordCombatEvent) == "function" then
            Watcher.recordCombatEvent("HealthChanged", {
                dropPct = math.floor(dropPct * 10) / 10,
                hpPct = math.floor(hpPctNow * 10) / 10,
                isBtDamaging = State.isBtDamaging == true,
            })
        end
        local myHrp = State.getHRP()
        if not myHrp then
            return
        end
        local hasDangerPlayer = remoteBindState.hasNearbyDangerousPlayer(myHrp.Position, 650, true)
        local minDrop = (State.isBtDamaging and (not hasDangerPlayer)) and 25 or 15
        if dropPct < minDrop then
            return
        end
        local hoverMobRad = remoteBindState.getEffectiveMobThreatRadius()
        local hasDmgMob, dmgMobName = hasNearbyDamagingMob(myHrp.Position, hoverMobRad)
        if hasDmgMob and (not hasNearbyNonAllyPlayer(myHrp.Position, 650)) then
            remoteBindState.lastMobName = tostring(dmgMobName or "Mob")
            if hpPctNow <= 35 then
                Movement.tpToSkyPerch({ emergency = true })
            else
                triggerMobMicroBlink(myHrp.Position, "MobBurst", false)
            end
            return
        end
        local nearestThreat = nil
        local bestDist = 650
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer and plr.Character and not State.isFriendCached(plr, false) and not KillLogService.isAllySquadMember(plr) then
                local pChar = plr.Character
                local pHum = pChar:FindFirstChildOfClass("Humanoid")
                local pHrp = pChar:FindFirstChild("HumanoidRootPart")
                local inSafe = pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil
                if pHum and pHum.Health > 0 and not inSafe and pHrp then
                    local d = (pHrp.Position - myHrp.Position).Magnitude
                    if d <= bestDist then
                        bestDist = d
                        nearestThreat = plr
                    end
                end
            end
        end
        local recentPreWarp = (tonumber(State.lastPreWarpAt) or 0) > 0
            and (os.clock() - (tonumber(State.lastPreWarpAt) or 0)) <= 2.5
        if recentPreWarp and (not nearestThreat) then
            local preWarpReason = "MobPreWarp:" .. tostring(State.lastPreWarpFromZone or "Combat")
            if type(Watcher.recordAction) == "function" then
                Watcher.recordAction("DODGE", preWarpReason)
            end
            if hpPctNow <= 35 then
                Movement.tpToSkyPerch({ emergency = true })
            else
                triggerMobMicroBlink(myHrp.Position, preWarpReason, false)
            end
            return
        end
        local recentNpcDmg = (os.clock() - (tonumber(remoteBindState.lastNpcDamageAt) or 0)) <= 3.0
        if recentNpcDmg and (not nearestThreat) then
            if hpPctNow <= 35 then
                Movement.tpToSkyPerch({ emergency = true })
            else
                triggerMobMicroBlink(myHrp.Position, "MobNpcBurst", false)
            end
            return
        end
        if nearestThreat or (dropPct >= 20 and not State.isBtDamaging) then
            tryCounterOrDodgePlayer(nearestThreat, nil, "AmbushBurst", 0)
        end
    end)
end

local function ensureRemoteBound()
    local remote = State.getRemote()
    if not remote then
        return false
    end
    if remoteBindState.remote == remote and remoteBindState.conn then
        return true
    end
    if remoteBindState.conn then
        pcall(function()
            remoteBindState.conn:Disconnect()
        end)
        remoteBindState.conn = nil
    end
    remoteBindState.remote = remote
    local ok, conn = pcall(function()
        return remote.OnClientEvent:Connect(handleRemoteClientEvent)
    end)
    if ok and conn then
        remoteBindState.conn = conn
        return true
    end
    return false
end

-- --- Public API ---
function DodgeService.init()
    if initialized then
        return
    end
    initialized = true

    local monsters = Workspace:FindFirstChild("Monsters")
    if monsters then
        hookMonstersFolder(monsters)
    end
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        hookEffectsFolder(effects)
    end
    local wsSkillLooks = Workspace:FindFirstChild("SkillLooks")
    if wsSkillLooks then
        remoteBindState.hookSkillLooksFolder(wsSkillLooks)
    end
    local nutFx = Workspace:FindFirstChild("XMAS_Nutcracker_FX")
    if nutFx then
        remoteBindState.hookNutcrackerFolder(nutFx)
    end
    table.insert(connections, Workspace.ChildAdded:Connect(function(child)
        if child.Name == "Monsters" then
            hookMonstersFolder(child)
        elseif child.Name == "Effects" then
            hookEffectsFolder(child)
        elseif child.Name == "SkillLooks" then
            remoteBindState.hookSkillLooksFolder(child)
        elseif child.Name == "XMAS_Nutcracker_FX" then
            remoteBindState.hookNutcrackerFolder(child)
        elseif string.sub(child.Name, 1, 14) == "SoulAttackBeam" then
            handleSoulAttackBeam(child)
        elseif child:IsA("Explosion") then
            local myHrp = State.getHRP()
            if myHrp and (child.Position - myHrp.Position).Magnitude <= 55 and hasNearbyNonAllyPlayer(child.Position, 650) then
                local attacker = resolveProjectileAttacker(child.Position, nil)
                tryCounterOrDodgePlayer(attacker, nil, "ExplosionAoE", tonumber(child.BlastRadius) or 0)
            end
        end
    end))

    ensureRemoteBound()

    if type(State.setGuardianShatterHandler) == "function" then
        State.setGuardianShatterHandler(function(guardPlr, guardedPlr)
            if guardPlr == LocalPlayer or guardedPlr == LocalPlayer then
                local roleLabel = (guardPlr == LocalPlayer) and "Guardian" or "Guarded"
                local partner = (guardPlr == LocalPlayer) and guardedPlr or guardPlr
                local partnerName = (partner and partner.Name) or "Unknown"
                if type(Watcher.recordAction) == "function" then
                    Watcher.recordAction("GUARDIAN_SHATTER", roleLabel .. ":" .. partnerName)
                end
                if type(Watcher.recordCombatEvent) == "function" then
                    Watcher.recordCombatEvent("GUARDIAN_SHATTER", {
                        role = roleLabel,
                        partner = partnerName,
                    })
                end
                triggerPlayerSkyBlink(nil, "GuardianShatter", "GuardianShatter", nil)
            end
        end)
    end

    if LocalPlayer then
        if LocalPlayer.Character then
            bindCharacterHealth(LocalPlayer.Character)
        end
        table.insert(connections, LocalPlayer.CharacterAdded:Connect(bindCharacterHealth))
    end
end

function DodgeService.step()
    if not remoteBindState.conn then
        ensureRemoteBound()
    end
    if not State.isUltraInstinctDodging then
        return false
    end
    if State.isDead then
        State.isUltraInstinctDodging = false
        savedReturnCFrame = nil
        trackedThreatPart = nil
        return false
    end
    if State.uiDodgeHopRequested == true then
        if os.clock() >= dodgeHardCapAt then
            State.isUltraInstinctDodging = false
            savedReturnCFrame = nil
            trackedThreatPart = nil
            return false
        end
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        return true
    end
    local now = os.clock()
    if trackedThreatPart and trackedThreatPart.Parent and savedReturnCFrame then
        local partPos = getInstancePos(trackedThreatPart)
        if partPos and (partPos - savedReturnCFrame.Position).Magnitude <= 40 and now < dodgeHardCapAt then
            dodgeReturnAt = math.min(dodgeHardCapAt, math.max(dodgeReturnAt, now + 0.20))
        end
    end
    if now >= dodgeReturnAt or now >= dodgeHardCapAt then
        local retCf = savedReturnCFrame
        local campCheckRadius = 160
        local lr = tostring(lastReason or "")
        if string.find(lr, "SpecialVFX", 1, true)
            or string.find(lr, "SpecialCast", 1, true)
            or string.find(lr, "SoulBeam", 1, true)
            or string.find(lr, "SoulAttackBeam", 1, true)
            or string.find(lr, "Reap", 1, true)
            or string.find(lr, "Gift", 1, true)
            or string.find(lr, "Nutcracker", 1, true)
            or string.find(lr, "HellGate", 1, true)
        then
            campCheckRadius = 620
        end
        local threatStillCamping = retCf and select(1, KillLogService.hasNearbyThreatPlayer(retCf.Position, campCheckRadius)) or false
        if threatStillCamping then
            if now < dodgeHardCapAt then
                dodgeReturnAt = math.min(dodgeHardCapAt, now + 0.35)
                if not Movement.isAtSkyPerch(80) then
                    Movement.tpToSkyPerch({ emergency = true })
                end
                return true
            end
            State.isUltraInstinctDodging = false
            savedReturnCFrame = nil
            trackedThreatPart = nil
            local isFarmCamp = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
            local campProxAction = tostring(Config.get(isFarmCamp and "surv_prox_farm_action" or "surv_prox_train_action") or "Server Hop")
            if campProxAction == "Server Hop" and (not State.isDeltaKeyLocked()) and (not isRepOrCounterActive()) then
                State.uiDodgeHopRequested = true
                State.uiDodgeHopReason = "UI Dodge Spot Camped"
            else
                if not Movement.isAtSkyPerch(80) then
                    Movement.tpToSkyPerch({ emergency = true })
                end
                if type(campHoldHandler) == "function" then
                    pcall(campHoldHandler, 6.0, State.isDeltaKeyLocked() and "UI Dodge Key-Lock Sky Hold" or "UI Dodge Camp Hold")
                end
            end
            Watcher.recordAction("UI_DODGE", "Cancelled return (threat still camping)")
            return false
        end
        State.isUltraInstinctDodging = false
        savedReturnCFrame = nil
        trackedThreatPart = nil
        if retCf then
            Movement.tpTo(retCf, { skyPlatform = (retCf.Position.Y > 80), allowNativeSkillTp = true })
        end
        return false
    end
    return true
end

function DodgeService.isDodging()
    return State.isUltraInstinctDodging == true
end

function DodgeService.isMobBlinking()
    return os.clock() < mobBlinkUntil
end

function DodgeService.getStats()
    return {
        uiDodgeCount = State.uiDodgeCount,
        mobDodgeCount = State.mobDodgeCount,
        activeUiDodge = State.isUltraInstinctDodging == true,
        activeMobBlink = os.clock() < mobBlinkUntil,
        lastReason = lastReason,
        lastMobName = remoteBindState.lastMobName or "None",
    }
end

function DodgeService.clearUiDodge()
    State.isUltraInstinctDodging = false
    savedReturnCFrame = nil
    trackedThreatPart = nil
    dodgeReturnAt = 0
    dodgeHardCapAt = 0
end

function DodgeService.destroy()
    initialized = false
    disconnectList(connections)
    connections = {}
    for _, list in pairs(mobConns) do
        disconnectList(list)
    end
    mobConns = {}
    if heartbeatConn then
        pcall(function()
            heartbeatConn:Disconnect()
        end)
        heartbeatConn = nil
    end
    if charHealthConn then
        pcall(function()
            charHealthConn:Disconnect()
        end)
        charHealthConn = nil
    end
    if charDescConn then
        pcall(function()
            charDescConn:Disconnect()
        end)
        charDescConn = nil
    end
    counterHandler = nil
    campHoldHandler = nil
    remoteBindState.repThreatEvadedHandler = nil
    if type(State.setGuardianShatterHandler) == "function" then
        State.setGuardianShatterHandler(nil)
    end
    if remoteBindState.conn then
        pcall(function()
            remoteBindState.conn:Disconnect()
        end)
        remoteBindState.conn = nil
    end
    if remoteBindState.nutcrackerConn then
        pcall(function()
            remoteBindState.nutcrackerConn:Disconnect()
        end)
        remoteBindState.nutcrackerConn = nil
    end
    remoteBindState.remote = nil
    remoteBindState.lastMobName = "None"
    remoteBindState.lastNpcBeamAt = 0
    remoteBindState.lastNpcBeamStartPos = nil
    remoteBindState.lastNpcBeamDir = nil
    remoteBindState.lastNpcBeamNpc = nil
    for f, entry in pairs(remoteBindState.skillLooksConns) do
        if type(entry) == "table" then
            if entry.childConn then
                pcall(function()
                    entry.childConn:Disconnect()
                end)
            end
            if entry.ancestryConn then
                pcall(function()
                    entry.ancestryConn:Disconnect()
                end)
            end
        elseif entry then
            pcall(function()
                entry:Disconnect()
            end)
        end
        remoteBindState.skillLooksConns[f] = nil
    end
    remoteBindState.skillLooksConns = {}
    trackedProjectiles = {}
    State.isUltraInstinctDodging = false
    mobBlinkUntil = 0
    savedReturnCFrame = nil
    trackedThreatPart = nil
    lastHealth = nil
end

return DodgeService
