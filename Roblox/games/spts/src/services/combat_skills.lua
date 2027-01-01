-- --- Services ---
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local DodgeService = require("services/dodge_service")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local MAX_SKILLS_PER_TICK = 6
local COMBAT_REMOTE_CAP_PER_SEC = 18
local SPECIAL_GLOBAL_SPACING_SEC = 0.35
local UNSAFE_NEIGHBOR_RADIUS = 300
local ZONE_CLEAR_RADIUS = 110

-- --- Module ---
local CombatSkills = {}
local ctx = nil
local v3State = nil
local tracker = nil

local soulAttacking = false
local killingIntentActive = false
local soulTargetModel = nil
local lastSoulRefreshAt = 0
local punchHand = "Left"
local lastSkillAt = {}

CombatSkills.SPECIAL_GLOBAL_SPACING_SEC = SPECIAL_GLOBAL_SPACING_SEC
CombatSkills.lastSkillAt = lastSkillAt

-- --- Skill Execution, Hazards & Soft-Dead Prediction ---
local function pruneRemoteWindow(now)
    local win = v3State.remoteWindow
    local cutoff = now - 1.0
    local writeIdx = 1
    for i = 1, #win do
        if win[i] > cutoff then
            win[writeIdx] = win[i]
            writeIdx = writeIdx + 1
        end
    end
    for i = writeIdx, #win do
        win[i] = nil
    end
end

local function canSpendCombatRemote()
    local now = os.clock()
    pruneRemoteWindow(now)
    return #v3State.remoteWindow < COMBAT_REMOTE_CAP_PER_SEC
end

local function recordCombatRemote()
    local now = os.clock()
    pruneRemoteWindow(now)
    table.insert(v3State.remoteWindow, now)
end

local function fireCombatSkillRemote(args)
    if not canSpendCombatRemote() then
        return false
    end
    recordCombatRemote()
    State.lastLocalSkillCastAt = os.clock()
    State.fireRemote(args)
    return true
end

local function isSkillReady(skillName)
    local last = lastSkillAt[skillName] or 0
    return (os.clock() - last) >= Registry.getSkillCooldown(skillName)
end

local function markSkillUsed(skillName)
    lastSkillAt[skillName] = os.clock()
end


local function endSoulAttack()
    State.isSoulAttacking = false
    if soulAttacking then
        soulAttacking = false
        soulTargetModel = nil
        lastSoulRefreshAt = 0
        State.fireRemote({ "Skill_SoulAttack_End" })
    end
end

local function endKillingIntent()
    State.isKillingIntentActive = false
    if killingIntentActive then
        killingIntentActive = false
        State.fireRemote({ "Skill_KillingIntent_End" })
    end
end


local function pruneSoftDead(now)
    local map = v3State.softDeadUntil
    if type(map) ~= "table" then
        v3State.softDeadUntil = {}
        return
    end
    for model, untilAt in pairs(map) do
        if not model or not model.Parent or now >= untilAt then
            map[model] = nil
        end
    end
end

local function isMobSoftDead(mobModel, now)
    if Config.get("cb_predictive_combat") ~= true or not mobModel then
        return false
    end
    local untilAt = v3State.softDeadUntil[mobModel]
    return untilAt ~= nil and now < untilAt
end

local function markSoftDead(mobModel, now, lockSec)
    if Config.get("cb_predictive_combat") ~= true or not mobModel then
        return
    end
    v3State.softDeadUntil[mobModel] = (now or os.clock()) + (tonumber(lockSec) or v3State.softDeadLockSec or 0.65)
end

local function markAoeSoftDead(liveMobs, centerPos, radius, now)
    if Config.get("cb_predictive_combat") ~= true or type(liveMobs) ~= "table" or not centerPos then
        return
    end
    local r = tonumber(radius) or 20
    local t = now or os.clock()
    local lockSec = v3State.softDeadLockSec or 0.65
    for _, m in ipairs(liveMobs) do
        if m and m.model and m.hrp and m.hrp.Parent and (m.hrp.Position - centerPos).Magnitude <= r then
            v3State.softDeadUntil[m.model] = t + lockSec
        end
    end
end

local function filterPreferNonSoftDead(mobs, now)
    if Config.get("cb_predictive_combat") ~= true or type(mobs) ~= "table" or #mobs == 0 then
        return mobs
    end
    local fresh = {}
    for _, m in ipairs(mobs) do
        if m and not isMobSoftDead(m.model, now) then
            table.insert(fresh, m)
        end
    end
    if #fresh > 0 then
        return fresh
    end
    return mobs
end


local function isUnsafeOtherZoneId(zoneId, targetZoneId, zones)
    if zoneId == nil or zoneId == 0 or zoneId == targetZoneId then
        return false
    end
    for _, z in ipairs(zones) do
        if z.id == zoneId then
            return not CombatSkills.isZoneSafe(z)
        end
    end
    return false
end

local function getNearestHazardDir(fromPos, hazards)
    if not fromPos or not hazards or not hazards.hasHazard then
        return nil
    end
    local bestDist = math.huge
    local bestDir = nil
    for _, p in ipairs(hazards.mobs) do
        local flat = Vector3.new(p.X - fromPos.X, 0, p.Z - fromPos.Z)
        local d = flat.Magnitude
        if d > 0.05 and d < bestDist then
            bestDist = d
            bestDir = flat / d
        end
    end
    for _, p in ipairs(hazards.centers) do
        local flat = Vector3.new(p.X - fromPos.X, 0, p.Z - fromPos.Z)
        local d = flat.Magnitude
        if d > 0.05 and d < bestDist then
            bestDist = d
            bestDir = flat / d
        end
    end
    return bestDir
end

local function getUnsafeNeighborHazards(zone)
    local snap = v3State.tickSnapshot
    if snap and zone and zone.id ~= nil and snap.hazardCache[zone.id] ~= nil then
        return snap.hazardCache[zone.id]
    end
    local out = {
        hasHazard = false,
        centers = {},
        mobs = {},
        nearestVec = nil,
    }
    if not zone or not zone.position then
        return out
    end
    local zones = (snap and snap.zones) or Registry.getMonsterZones()
    local unsafeZoneIds = {}
    for _, otherZone in ipairs(zones) do
        if otherZone.id ~= zone.id and otherZone.position and not CombatSkills.isZoneSafe(otherZone) then
            if (otherZone.position - zone.position).Magnitude <= UNSAFE_NEIGHBOR_RADIUS then
                out.hasHazard = true
                unsafeZoneIds[otherZone.id] = true
                table.insert(out.centers, otherZone.position)
            end
        end
    end
    if out.hasHazard then
        if snap then
            for unsafeId in pairs(unsafeZoneIds) do
                local bucket = snap.monstersByZone[unsafeId]
                if bucket then
                    for _, m in ipairs(bucket) do
                        if m.hrp and m.hrp.Parent and (m.hrp.Position - zone.position).Magnitude <= (UNSAFE_NEIGHBOR_RADIUS + 60) then
                            table.insert(out.mobs, m.hrp.Position)
                        end
                    end
                end
            end
        else
            local monstersFolder = Workspace:FindFirstChild("Monsters")
            if monstersFolder then
                for _, mobModel in ipairs(monstersFolder:GetChildren()) do
                    local hum = mobModel:FindFirstChildOfClass("Humanoid")
                    local hrp = mobModel:FindFirstChild("HumanoidRootPart") or mobModel.PrimaryPart
                    if hum and hrp and hum.Health > 0 then
                        local bestZ = nil
                        local bestZDist = math.huge
                        for _, z in ipairs(zones) do
                            if z.position then
                                local d = (hrp.Position - z.position).Magnitude
                                if d < bestZDist then
                                    bestZDist = d
                                    bestZ = z
                                end
                            end
                        end
                        if bestZ and unsafeZoneIds[bestZ.id] and (hrp.Position - zone.position).Magnitude <= (UNSAFE_NEIGHBOR_RADIUS + 60) then
                            table.insert(out.mobs, hrp.Position)
                        end
                    end
                end
            end
        end
        out.nearestVec = getNearestHazardDir(zone.position, out)
    end
    if snap and zone.id ~= nil then
        snap.hazardCache[zone.id] = out
    end
    return out
end

local function isPointSafeFromHazards(pointPos, splashRadius, hazards)
    if not hazards or not hazards.hasHazard or Config.get("cb_avoid_unsafe_neighbor") ~= true or not pointPos then
        return true
    end
    for _, mobPos in ipairs(hazards.mobs) do
        if (mobPos - pointPos).Magnitude <= splashRadius then
            return false
        end
    end
    if #hazards.mobs == 0 then
        local centerRadius = math.max(splashRadius, 24)
        for _, centerPos in ipairs(hazards.centers) do
            if (centerPos - pointPos).Magnitude <= centerRadius then
                return false
            end
        end
    end
    return true
end

local function distPointToSegment(p, segA, segB)
    local segVec = segB - segA
    local segLenSq = segVec:Dot(segVec)
    if segLenSq <= 0.0001 then
        return (p - segA).Magnitude
    end
    local t = math.clamp((p - segA):Dot(segVec) / segLenSq, 0, 1)
    return (p - (segA + segVec * t)).Magnitude
end

local function isShotSafeFromHazards(originPos, aimPos, splashRadius, hazards, isPiercing)
    if not aimPos then
        return true
    end
    local checkHazards = hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
    if checkHazards and not isPointSafeFromHazards(aimPos, splashRadius, hazards) then
        return false
    end
    local segB = nil
    if originPos then
        local dir = aimPos - originPos
        local dist = dir.Magnitude
        if dist > 0.01 then
            local unitDir = dir / dist
            local horizDist = Vector3.new(dir.X, 0, dir.Z).Magnitude
            local maxT
            if isPiercing == true then
                maxT = 5000
                if unitDir.Y < -0.05 then
                    local groundT = (aimPos.Y - 10 - originPos.Y) / unitDir.Y
                    if groundT > dist and groundT < maxT then
                        maxT = groundT
                    end
                end
            else
                maxT = (horizDist <= 8 and originPos.Y >= aimPos.Y + 14) and (dist + 6) or (dist + 180)
                if unitDir.Y < -0.01 then
                    local groundT = (aimPos.Y - 10 - originPos.Y) / unitDir.Y
                    if groundT > dist and groundT < maxT then
                        maxT = groundT
                    end
                end
            end
            segB = originPos + unitDir * maxT
            if isPiercing == true and Config.get("cb_avoid_unsafe_neighbor") ~= false then
                local pierceHazards = v3State.getPiercingRayHazards(originPos, unitDir, maxT)
                if pierceHazards and pierceHazards.hasHazard then
                    local rayMobRad = math.max(tonumber(splashRadius) or 10, 14)
                    for _, mobPos in ipairs(pierceHazards.mobs) do
                        if distPointToSegment(mobPos, originPos, segB) <= rayMobRad then
                            return false
                        end
                    end
                    local baseCenterRad = math.max(tonumber(splashRadius) or 10, 28)
                    for _, center in ipairs(pierceHazards.centers) do
                        local centerPos = type(center) == "table" and center.pos or center
                        local rayCenterRad = math.max(baseCenterRad, (type(center) == "table" and center.radius) or 28)
                        if centerPos and distPointToSegment(centerPos, originPos, segB) <= rayCenterRad then
                            return false
                        end
                    end
                end
            end
            if checkHazards then
                for _, mobPos in ipairs(hazards.mobs) do
                    if distPointToSegment(mobPos, originPos, segB) <= splashRadius then
                        return false
                    end
                end
                if #hazards.mobs == 0 then
                    local centerRadius = math.max(splashRadius, 24)
                    for _, centerPos in ipairs(hazards.centers) do
                        if distPointToSegment(centerPos, originPos, segB) <= centerRadius then
                            return false
                        end
                    end
                end
            end
        end
    end
    local dmgMult = (v3State.tickSnapshot and v3State.tickSnapshot.dmgMult) or State.getDamageMultiplier()
    local myFs = (tonumber(State.getStat("FS")) or 0) * (tonumber(dmgMult) or 1)
    local pierceRad = math.max(tonumber(splashRadius) or 0, 12)
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character then
            local pChar = plr.Character
            local pHum = pChar:FindFirstChildOfClass("Humanoid")
            local pHrp = pChar:FindFirstChild("HumanoidRootPart")
            local inSafe = pChar:FindFirstChild("SafeZoneShield") ~= nil or pChar:FindFirstChildOfClass("ForceField") ~= nil
            if pHum and pHum.Health > 0 and pHrp and not inSafe then
                local theirMaxHp = State.getPlayerRealMaxHp(plr)
                if theirMaxHp <= 0 or theirMaxHp > myFs * 5 then
                    local pPos = pHrp.Position
                    if (splashRadius or 0) > 0 and (pPos - aimPos).Magnitude <= splashRadius then
                        return false
                    end
                    if isPiercing == true and segB ~= nil and distPointToSegment(pPos, originPos, segB) <= pierceRad then
                        return false
                    end
                end
            end
        end
    end
    return true
end


local function isSkillAllowed(skillName, unlocked)
    if skillName == "SpecialSkills" then
        if type(unlocked.SpecialSkills) ~= "table" or #unlocked.SpecialSkills == 0 then
            return false
        end
    elseif not unlocked[skillName] then
        return false
    end
    if Config.get("cb_skill_mode") == "Manual" then
        local map = Config.get("cb_manual_skills")
        return type(map) == "table" and map[skillName] == true
    end
    return true
end

local function hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)
    if type(zone) ~= "table" or type(unlocked) ~= "table" or not isSkillAllowed("SpecialSkills", unlocked) then
        return false, false
    end
    local fs = (v3State.tickSnapshot and v3State.tickSnapshot.fs) or State.getStat("FS")
    local bt = (v3State.tickSnapshot and v3State.tickSnapshot.bt) or State.getStat("BT")
    local usable = false
    local canOneShot = false
    for _, skillId in ipairs(unlocked.SpecialSkills) do
        local meta = Registry.getSpecialSkillMeta(skillId)
        if meta.monsters == true and meta.selfTeleports ~= true then
            local pStat = tostring(meta.powerStat or "PP")
            local pVersus = tostring(meta.powerVersus or "PP")
            local myStat = (pStat == "FS") and fs or ((pStat == "BT") and bt or pp)
            local zoneReq = (pVersus == "BT") and (tonumber(zone.bt) or 0)
                or ((pVersus == "FS") and (tonumber(zone.fs) or 0) or (tonumber(zone.pp) or 0))
            local ratio = tonumber(meta.monsterRatio) or 100
            if isManual or zoneReq <= 0 or myStat > (zoneReq * ratio) then
                usable = true
                if meta.isDot ~= true
                    and (meta.mode == "Reap" or meta.mode == "Gift" or meta.mode == "Nutcracker" or meta.mode == "Cookie")
                then
                    local fullRatio = tonumber(meta.fullKillRatio) or ratio
                    if zoneReq > 0 and myStat > (zoneReq * fullRatio) then
                        canOneShot = true
                        break
                    end
                end
            end
        end
    end
    return usable, canOneShot
end

function CombatSkills.isZoneSafe(zone)
    if type(zone) ~= "table" then
        return false
    end
    local snap = v3State.tickSnapshot
    if snap and zone.id ~= nil and snap.safeCache[zone.id] ~= nil then
        return snap.safeCache[zone.id]
    end
    local fs = snap and snap.fs or State.getStat("FS")
    local bt = snap and snap.bt or State.getStat("BT")
    local pp = snap and snap.pp or State.getStat("PP")
    local dmgMult = snap and snap.dmgMult or State.getDamageMultiplier()
    local unlocked = snap and snap.unlocked or Registry.getUnlockedSkills()
    local hasUsableFS = unlocked.SlamHammer
        or unlocked.SpherePunch
        or unlocked.BulletPunch
        or unlocked.Punch
    local zoneBt = (zone.bt > 0) and zone.bt or zone.tp
    local zoneFs = tonumber(zone.fs) or 0
    local zonePp = tonumber(zone.pp) or 0
    local zoneHp = tonumber(zone.hp) or 0
    local hasSpecialZoneSkill, canSpecialMelt = hasUsableSpecialSkillForZone(zone, unlocked, false, pp)
    local canSwordRain = unlocked.SwordRain and zonePp > 0 and pp > zonePp
    local canSlam = unlocked.SlamHammer and zoneFs > 0 and fs > zoneFs
    local canOneHitPP = (unlocked.SoulAttack and zonePp > 0 and (pp * dmgMult) >= (zonePp * 111))
        or canSwordRain
        or canSpecialMelt
    local canOneHitFS = ((zoneHp > 0 and (fs * dmgMult) >= zoneHp)
        or (canSlam and zoneHp > 0 and zoneHp <= fs * 0.8 * 4 * dmgMult)) and hasUsableFS
    local protectAlive = Config.get("cb_protect_alive_time") ~= false
    local canPP = canSwordRain
        or (unlocked.SoulAttack and (zonePp > 0) and (pp >= zonePp * 10))
        or hasSpecialZoneSkill
    local fsDamageOk = ((zoneBt > 0) and (fs > zoneBt)) or canSlam
    local safePP
    local safeFS
    if zoneFs > 0 then
        local mobDmg
        if bt > zoneFs * 10 then
            mobDmg = 0
        elseif bt >= zoneFs and bt >= 1000 then
            mobDmg = (zoneFs * zoneFs) / math.max(bt, 1)
        else
            mobDmg = zoneFs
        end
        local myMaxHp = snap and snap.myMaxHp or State.getEffectiveMaxHp()
        local hitsToDie = (mobDmg <= 0) and math.huge or (myMaxHp / mobDmg)
        local rh = tonumber(zone.rh)
        if not rh or rh < 1 then
            rh = 5
        end
        local strongestHitsToDie = (hitsToDie == math.huge) and math.huge or (hitsToDie / (rh * 1.2))
        if protectAlive then
            safePP = canPP and (hitsToDie > 20) and (strongestHitsToDie >= 4)
            safeFS = fsDamageOk and (hitsToDie > 20) and (strongestHitsToDie >= 4) and hasUsableFS
        else
            local minHitsPP = canOneHitPP and 6 or 12
            local minHitsFS = canOneHitFS and 6 or 15
            local minStrongPP = canOneHitPP and 2 or 3
            local minStrongFS = canOneHitFS and 2 or 3
            safePP = canPP and (hitsToDie >= minHitsPP) and (strongestHitsToDie >= minStrongPP)
            safeFS = fsDamageOk and (hitsToDie >= minHitsFS) and (strongestHitsToDie >= minStrongFS) and hasUsableFS
        end
    else
        safePP = canPP
        safeFS = fsDamageOk and (bt >= zoneBt * 0.4) and hasUsableFS
    end
    if safeFS and (not canOneHitFS) and zoneHp > 0 and (zoneHp / math.max(fs * dmgMult, 1)) > 10 then
        safeFS = false
    end
    local isSafe = safePP or safeFS
    if snap and zone.id ~= nil then
        snap.safeCache[zone.id] = isSafe
    end
    return isSafe
end

function CombatSkills.hasAnySafeMobZone()
    local zones = (v3State.tickSnapshot and v3State.tickSnapshot.zones) or Registry.getMonsterZones()
    if type(zones) ~= "table" then
        return false
    end
    for _, z in ipairs(zones) do
        if type(z) == "table" and z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and CombatSkills.isZoneSafe(z) == true then
            return true
        end
    end
    return false
end


local function canUseRangedSkillInZone(zone, unlocked, isManual, fs, pp)
    if type(zone) ~= "table" or type(unlocked) ~= "table" then
        return false
    end
    local zoneFs = tonumber(zone.fs) or 0
    if isSkillAllowed("SoulAttack", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 10)) then
        return true
    end
    if isSkillAllowed("SwordRain", unlocked) and (isManual or (zone.pp > 0 and pp > zone.pp)) then
        return true
    end
    if isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneFs > 0 and fs > zoneFs)) then
        return true
    end
    local zoneBt = (zone.bt > 0) and zone.bt or (tonumber(zone.tp) or 0)
    if (isSkillAllowed("DragonBreath", unlocked) and (isManual or (zoneBt > 0 and fs > zoneBt)))
        or (isSkillAllowed("QuickSlash", unlocked) and (isManual or (zoneBt > 0 and fs > zoneBt)))
        or (isSkillAllowed("PoisonBubble", unlocked) and (isManual or (zone.pp > 0 and pp > zone.pp)))
        or hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)
    then
        return true
    end
    return false
end

local function canUseSoulAttackInZone(zone, unlocked, isManual, pp)
    if type(zone) ~= "table" or type(unlocked) ~= "table" then
        return false
    end
    return isSkillAllowed("SoulAttack", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 10))
end

local function shouldSuppressSpherePunch(zone, unlocked, isManual, fs, pp)
    if Config.get("cb_stealth_mode") ~= true then
        return false
    end
    local nearWitness = zone and zone.position and ctx.hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
    if nearWitness ~= true then
        return false
    end
    local zoneBt = (zone and zone.bt > 0) and zone.bt or (zone and zone.tp or 0)
    local zoneFs = tonumber(zone and zone.fs) or 0
    local hasQuieterSkill =
        (isSkillAllowed("SwordRain", unlocked) and (isManual or (zone and zone.pp > 0 and pp > zone.pp)))
        or canUseSoulAttackInZone(zone, unlocked, isManual, pp)
        or (isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneFs > 0 and fs > zoneFs)))
        or (isSkillAllowed("BulletPunch", unlocked) and (isManual or (zoneBt > 0 and fs > zoneBt)))
        or hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)
    return hasQuieterSkill == true
end

local function resolveEffectiveStance(zone, unlocked, isManual, fs, pp)
    if v3State.isSkySiegeZone(zone, State.getStat("BT")) then
        return "Hover Above"
    end
    local configured = tostring(Config.get("cb_position_mode") or "Auto Smart (Hover / FS Orbit)")
    if configured == "Auto Smart (PP Hide / FS Orbit)" then
        configured = "Auto Smart (Hover / FS Orbit)"
    elseif configured == "Underground Hide" then
        configured = "Hover Above"
    end
    if configured == "Auto Smart (Hover / FS Orbit)" then
        if Config.get("cb_avoid_unsafe_neighbor") == true and getUnsafeNeighborHazards(zone).hasHazard then
            return "Hover Above"
        end
        local zoneBt = (zone and zone.bt > 0) and zone.bt or (zone and zone.tp or 0)
        local zoneFs = (zone and tonumber(zone.fs)) or 0
        local rh = tonumber(zone and zone.rh)
        if not rh or rh < 1 then
            rh = 5
        end
        local safeMult = math.max(10, rh * 2.0)
        local bt = State.getStat("BT")
        local canTankFast = (zoneBt <= 0) or (bt >= zoneBt * 5)
        local hpHealthy = State.getHpPercent() >= 75
        if Config.get("cb_stealth_mode") == true
            and hpHealthy
            and (zoneFs <= 0 or bt > zoneFs * safeMult)
        then
            return "FS Orbit (Close)"
        end
        local hasFSSpecial = false
        if isSkillAllowed("SpecialSkills", unlocked) and type(unlocked.SpecialSkills) == "table" then
            for _, skillId in ipairs(unlocked.SpecialSkills) do
                local meta = Registry.getSpecialSkillMeta(skillId)
                if type(meta) == "table" and meta.monsters ~= false and tostring(meta.powerStat or "PP") == "FS" then
                    hasFSSpecial = true
                    break
                end
            end
        end
        local hasFSBurst = isSkillAllowed("SpherePunch", unlocked)
            or isSkillAllowed("BulletPunch", unlocked)
            or isSkillAllowed("SlamHammer", unlocked)
            or isSkillAllowed("QuickSlash", unlocked)
            or hasFSSpecial
            or isSkillAllowed("Punch", unlocked)
        local fsOneShotFast = hasFSBurst and (zoneBt <= 0 or fs >= zoneBt * 2)
        local rangedUsable = canUseRangedSkillInZone(zone, unlocked, isManual, fs, pp)
        local ppDominant = rangedUsable and (pp >= fs * 1.5 or (isSkillAllowed("SwordRain", unlocked) and pp >= fs))
        if canTankFast and hpHealthy and fsOneShotFast
            and (fs >= pp * 2 or not canUseSoulAttackInZone(zone, unlocked, isManual, pp))
            and not ppDominant
        then
            return "FS Orbit (Close)"
        end
        if rangedUsable then
            return "Hover Above"
        end
        if isSkillAllowed("BulletPunch", unlocked) and not canTankFast then
            return "Bullet Kite (Far)"
        end
        return "FS Orbit (Close)"
    end
    return configured
end


local function getSkillLevel(skillName)
    local data = State.getClientData()
    if type(data) ~= "table" then
        return 1
    end
    local lvlTbl = data.Skill_LVL or data.SkillLVL or data.Skill_LVLs
    if type(lvlTbl) == "table" then
        local lv = tonumber(lvlTbl[skillName])
        if lv and lv >= 1 then
            return math.floor(lv)
        end
    end
    return 1
end

local function getBulletAimPos(mob)
    if not mob or not mob.hrp or not mob.hrp.Parent then
        return nil
    end
    local basePos = mob.hrp.Position
    if v3State.closeInActive then
        return basePos
    end
    local vel = mob.hrp.AssemblyLinearVelocity
    if vel then
        local horiz = Vector3.new(vel.X, 0, vel.Z) * 0.08
        if horiz.Magnitude > 4 then
            horiz = horiz.Unit * 4
        end
        return basePos + horiz
    end
    return basePos
end

local function getPiercingBulletAimPos(myPos, primaryMob, liveMobs)
    local fallbackPos = getBulletAimPos(primaryMob)
    if not myPos or type(liveMobs) ~= "table" or #liveMobs < 2 then
        return fallbackPos
    end
    local cylRadius = (getSkillLevel("BulletPunch") >= 6) and 6.5 or 4.5
    local maxDist = 5000
    local now = os.clock()
    local living = {}
    for _, m in ipairs(liveMobs) do
        if m and m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0
            and not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
        then
            table.insert(living, m)
        end
    end
    if #living < 2 then
        return fallbackPos
    end
    local bestMob = nil
    local bestCount = 0
    local bestHitsPrimary = false
    for _, cand in ipairs(living) do
        local cVec = cand.hrp.Position - myPos
        local cDist = cVec.Magnitude
        if cDist > 0.05 and cDist <= maxDist then
            local dir = cVec / cDist
            local count = 0
            local hitsPrimary = false
            for _, other in ipairs(living) do
                local oVec = other.hrp.Position - myPos
                local t = oVec:Dot(dir)
                if t > 0 and t <= maxDist then
                    local perp = (oVec - dir * t).Magnitude
                    if perp <= cylRadius then
                        count = count + 1
                        if primaryMob and other.model == primaryMob.model then
                            hitsPrimary = true
                        end
                    end
                end
            end
            if count > bestCount or (count == bestCount and hitsPrimary and not bestHitsPrimary) then
                bestCount = count
                bestMob = cand
                bestHitsPrimary = hitsPrimary
            end
        end
    end
    if bestMob and bestCount >= 2 then
        return getBulletAimPos(bestMob)
    end
    return fallbackPos
end

local function tryFireSoulAttack(mob, unlocked, isManual, pp, zone, liveMobs)
    if not (mob and mob.hrp and mob.hrp.Parent) then
        return false
    end
    if not (isSkillAllowed("SoulAttack", unlocked) and isSkillReady("SoulAttack")) then
        return false
    end
    if not (isManual or (zone.pp > 0 and pp >= zone.pp * 10)) then
        return false
    end
    local char = State.getCharacter()
    if char and char:FindFirstChildOfClass("ForceField") then
        return false
    end
    local hrp = State.getHRP()
    local maxRange = math.min(500, pp / 10000)
    local targetMob = mob
    local now = os.clock()
    if soulAttacking and soulTargetModel == mob.model and (now - lastSoulRefreshAt) < 4.0 then
        local altMob = nil
        if type(liveMobs) == "table" and #liveMobs > 1 then
            for _, m in ipairs(liveMobs) do
                if m and m.model ~= soulTargetModel
                    and m.hrp and m.hrp.Parent
                    and m.humanoid and m.humanoid.Health > 0
                    and not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
                    and (not hrp or (hrp.Position - m.hrp.Position).Magnitude <= maxRange)
                then
                    altMob = m
                    break
                end
            end
        end
        if not altMob then
            return false
        end
        targetMob = altMob
    end
    if hrp and targetMob and targetMob.hrp and (hrp.Position - targetMob.hrp.Position).Magnitude > maxRange then
        return false
    end
    if not fireCombatSkillRemote({ "Skill_SoulAttack_NPC", targetMob.hrp }) then
        return false
    end
    soulAttacking = true
    State.isSoulAttacking = true
    soulTargetModel = targetMob.model
    lastSoulRefreshAt = now
    markSkillUsed("SoulAttack")
    local snapSoul = v3State.tickSnapshot
    local dmgMultSoul = (snapSoul and snapSoul.dmgMult) or State.getDamageMultiplier()
    if zone and (tonumber(zone.pp) or 0) > 0 and (pp * dmgMultSoul) >= ((tonumber(zone.pp) or 0) * 111) then
        markSoftDead(targetMob.model, now)
    end
    return true
end

local function fireFSProjectile(skillName, aimPos)
    local ok = false
    if skillName == "SpherePunch" then
        ok = fireCombatSkillRemote({ "Skill_SpherePunch", aimPos })
    else
        local nextHand = (punchHand == "Left") and "Right" or "Left"
        ok = fireCombatSkillRemote({ "Skill_BulletPunch", nextHand, aimPos })
        if ok then
            punchHand = nextHand
        end
    end
    if ok then
        State.lastSelfProjectileAt = os.clock()
        markSkillUsed(skillName)
    end
    return ok
end

local function tryFireFSProjectiles(spherePos, bulletPos, unlocked, isManual, fs, zone, mob, posMode, maxCount, hazards, liveMobs)
    local limit = maxCount or 1
    if limit <= 0 then
        return 0, false
    end
    local myHrp = State.getHRP()
    local myPos = (myHrp and myHrp.Parent) and myHrp.Position or nil
    local mobDist = (myPos and mob and mob.hrp and mob.hrp.Parent) and (myPos - mob.hrp.Position).Magnitude or 0
    local allowSphereRange = (posMode ~= "Bullet Kite (Far)") or (mobDist <= 14)
    local zoneBt = (zone.bt > 0) and zone.bt or zone.tp
    local suppressSphere = shouldSuppressSpherePunch(zone, unlocked, isManual, fs, State.getStat("PP"))
    local sphereReady = (not suppressSphere)
        and allowSphereRange
        and isSkillAllowed("SpherePunch", unlocked) and isSkillReady("SpherePunch")
        and (isManual or (zoneBt > 0 and fs > zoneBt))
    local bulletReady = bulletPos ~= nil
        and isSkillAllowed("BulletPunch", unlocked) and isSkillReady("BulletPunch")
        and (isManual or (zoneBt > 0 and fs > zoneBt))
    local canSphere = sphereReady and isShotSafeFromHazards(myPos, spherePos, 28, hazards)
    local canBullet = bulletReady and isShotSafeFromHazards(myPos, bulletPos, 10, hazards, true)
    if not canSphere and not canBullet then
        return 0, (sphereReady or bulletReady)
    end
    local fired = 0
    local snapProj = v3State.tickSnapshot
    local dmgMultProj = (snapProj and snapProj.dmgMult) or State.getDamageMultiplier()
    local zoneHpProj = tonumber(zone and zone.hp) or 0
    local canOneShotFsProj = (zoneHpProj > 0 and (fs * dmgMultProj) >= zoneHpProj)
    if canSphere and fired < limit then
        if fireFSProjectile("SpherePunch", spherePos) then
            if canOneShotFsProj then
                markAoeSoftDead(liveMobs, spherePos, 28, os.clock())
            end
            fired = fired + 1
        end
    end
    if canBullet and fired < limit then
        if fireFSProjectile("BulletPunch", bulletPos) then
            if canOneShotFsProj and mob and mob.model then
                markSoftDead(mob.model, os.clock())
            end
            fired = fired + 1
        end
    end
    return fired, false
end

local function pickBestClusterPos(mobs, radius)
    if type(mobs) ~= "table" or #mobs == 0 then
        return nil
    end
    local pool = filterPreferNonSoftDead(mobs, os.clock())
    local r = tonumber(radius) or 20
    local bestCount = 0
    local bestSum = nil
    for _, m in ipairs(pool) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            local p = m.hrp.Position
            local count = 0
            local sum = Vector3.zero
            for _, other in ipairs(pool) do
                if other.hrp and other.hrp.Parent and other.humanoid and other.humanoid.Health > 0 then
                    if (other.hrp.Position - p).Magnitude <= r then
                        count = count + 1
                        sum = sum + other.hrp.Position
                    end
                end
            end
            if count > bestCount then
                bestCount = count
                bestSum = sum
            end
        end
    end
    if bestCount >= 2 and bestSum then
        local centroid = bestSum / bestCount
        for _, m in ipairs(pool) do
            if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
                if (m.hrp.Position - centroid).Magnitude <= 6 then
                    return centroid
                end
            end
        end
    end
    return nil
end

local function pickKiClusterPos(mobs, radius)
    if type(mobs) ~= "table" or #mobs < 2 then
        return nil
    end
    local r = tonumber(radius) or 26
    local bestCount = 0
    local bestCentroid = nil
    for _, m in ipairs(mobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            local p = m.hrp.Position
            local count = 0
            local sum = Vector3.zero
            for _, other in ipairs(mobs) do
                if other.hrp and other.hrp.Parent and other.humanoid and other.humanoid.Health > 0 then
                    if (other.hrp.Position - p).Magnitude <= r then
                        count = count + 1
                        sum = sum + other.hrp.Position
                    end
                end
            end
            if count >= 2 then
                local centroid = sum / count
                local covered = 0
                for _, other in ipairs(mobs) do
                    if other.hrp and other.hrp.Parent and other.humanoid and other.humanoid.Health > 0 then
                        if (other.hrp.Position - centroid).Magnitude <= r then
                            covered = covered + 1
                        end
                    end
                end
                if covered >= 2 and covered > bestCount then
                    bestCount = covered
                    bestCentroid = centroid
                end
            end
        end
    end
    return bestCentroid
end

local function pickClusterMob(liveMobs, clusterPos, fallbackMob)
    if not clusterPos or type(liveMobs) ~= "table" then
        return fallbackMob
    end
    local best = fallbackMob
    local bestDist = math.huge
    for _, m in ipairs(liveMobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            local d = (m.hrp.Position - clusterPos).Magnitude
            if d < bestDist then
                bestDist = d
                best = m
            end
        end
    end
    return best
end

local function pickDensestClusterMob(mobs, radius)
    if type(mobs) ~= "table" or #mobs == 0 then
        return nil
    end
    local pool = filterPreferNonSoftDead(mobs, os.clock())
    local r = tonumber(radius) or 30
    local bestMob = nil
    local bestCount = -1
    for _, m in ipairs(pool) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            local p = m.hrp.Position
            local count = 0
            for _, other in ipairs(pool) do
                if other.hrp and other.hrp.Parent and other.humanoid and other.humanoid.Health > 0 then
                    if (other.hrp.Position - p).Magnitude <= r then
                        count = count + 1
                    end
                end
            end
            if count > bestCount then
                bestCount = count
                bestMob = m
            end
        end
    end
    return bestMob
end

local function pickSplitMob(liveMobs, primaryMob, castIndex)
    if type(liveMobs) ~= "table" or #liveMobs <= 1 then
        return primaryMob
    end
    local living = {}
    local fresh = {}
    local now = os.clock()
    for _, m in ipairs(liveMobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0
            and not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
        then
            table.insert(living, m)
            if not isMobSoftDead(m.model, now) then
                table.insert(fresh, m)
            end
        end
    end
    local pool = (#fresh > 0) and fresh or living
    if #pool <= 1 then
        return pool[1] or primaryMob
    end
    local idx = ((tonumber(castIndex) or 0) % #pool) + 1
    return pool[idx] or primaryMob
end

local function updateKillingIntent(unlocked, pp, zonePp, myHrp, liveMobs, hazards, canFireRemote)
    if Config.get("cb_stealth_mode") == true
        and myHrp ~= nil
        and ctx.hasVisualWitness(myHrp.Position, Config.get("cb_stealth_witness_radius"))
    then
        endKillingIntent()
        return 0
    end
    local myChar = State.getCharacter()
    local shouldRun = false
    if Config.get("cb_use_killing_intent") == true
        and unlocked.KillingIntent == true
        and pp >= 1e8
        and zonePp > 0
        and pp > zonePp * 1000
        and myHrp ~= nil
        and myChar ~= nil
        and not Movement.isInSafeZone()
        and myChar:FindFirstChildOfClass("ForceField") == nil
        and isPointSafeFromHazards(myHrp.Position, 30, hazards)
        and type(liveMobs) == "table"
    then
        for _, lm in ipairs(liveMobs) do
            if lm and lm.hrp and lm.hrp.Parent and lm.humanoid and lm.humanoid.Health > 0 then
                if (lm.hrp.Position - myHrp.Position).Magnitude <= 29 then
                    shouldRun = true
                    break
                end
            end
        end
    end
    if shouldRun then
        if canFireRemote and myChar:FindFirstChild("KillingIntentPart") == nil and isSkillReady("KillingIntent") then
            if fireCombatSkillRemote({ "Skill_KillingIntent_Start" }) then
                markSkillUsed("KillingIntent")
                killingIntentActive = true
                State.isKillingIntentActive = true
                return 1
            end
        elseif myChar:FindFirstChild("KillingIntentPart") ~= nil then
            killingIntentActive = true
            State.isKillingIntentActive = true
        end
    else
        endKillingIntent()
    end
    return 0
end

local function attackMob(mob, zone, clusterPos, stance, liveMobs, hazards)
    local myChar = State.getCharacter()
    if myChar and myChar:FindFirstChildOfClass("ForceField") then
        return 0, false
    end
    if Config.get("surv_travel_mode") ~= "Instant (Fast)" then
        local antiBan = State.getAntiBanTelemetry()
        local lastRawAt = tonumber(antiBan and antiBan.lastRawCframeAt) or 0
        if lastRawAt > 0 and (os.clock() - lastRawAt) < 0.18 then
            return 0, false
        end
    end
    local engagedNow = os.clock()
    if Config.get("cb_predictive_combat") == true and type(liveMobs) == "table" and #liveMobs > 0 then
        local hasFresh = false
        for _, m in ipairs(liveMobs) do
            if m and m.model and not isMobSoftDead(m.model, engagedNow) then
                hasFresh = true
                break
            end
        end
        if not hasFresh then
            return 0, false
        end
    end
    if mob and mob.model then
        v3State.recentEngagedMobs[mob.model] = engagedNow
    end
    if type(liveMobs) == "table" then
        for _, m in ipairs(liveMobs) do
            if m and m.model then
                v3State.recentEngagedMobs[m.model] = engagedNow
            end
        end
    end
    local snap = v3State.tickSnapshot
    local unlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills()
    local fs = (snap and snap.fs) or State.getStat("FS")
    local pp = (snap and snap.pp) or State.getStat("PP")
    local isManual = Config.get("cb_skill_mode") == "Manual"
    local posMode = stance or resolveEffectiveStance(zone, unlocked, isManual, fs, pp)
    if isManual and soulAttacking and not isSkillAllowed("SoulAttack", unlocked) then
        endSoulAttack()
    end

    local aoEMob = (clusterPos and pickClusterMob(liveMobs, clusterPos, mob))
        or pickDensestClusterMob(liveMobs, 30)
        or mob
    local aoEPart = (aoEMob and aoEMob.hrp) or mob.hrp
    local zoneBt = (zone.bt > 0) and zone.bt or zone.tp
    local zoneFs = tonumber(zone.fs) or 0
    local bt = (v3State.tickSnapshot and v3State.tickSnapshot.bt) or State.getStat("BT")
    local dmgMult = (v3State.tickSnapshot and v3State.tickSnapshot.dmgMult) or State.getDamageMultiplier()
    local zoneHp = tonumber(zone.hp) or 0
    local zonePp = tonumber(zone.pp) or 0
    local skySiege = v3State.isSkySiegeZone(zone, bt)
    if skySiege then
        posMode = "Hover Above"
    end
    local canOneShotSwordRain = (zonePp > 0 and zonePp == zonePp and pp == pp and pp ~= math.huge and pp > zonePp)
    local canOneShotSoul = (zonePp > 0 and (pp * dmgMult) >= (zonePp * 111))
    local canOneShotSlam = (zoneFs > 0 and fs > zoneFs and zoneHp > 0 and zoneHp <= fs * 0.8 * 4 * dmgMult)
    local canOneShotFS = (zoneHp > 0 and (fs * dmgMult) >= zoneHp)
    local highDpsSplit = canOneShotFS
        or (zoneBt > 0 and fs >= zoneBt * 2)
        or (zonePp > 0 and pp >= zonePp * 10)
    local splitCastIdx = 0

    local function nextTargetMob()
        if highDpsSplit and type(liveMobs) == "table" and #liveMobs > 1 then
            local picked = pickSplitMob(liveMobs, mob, splitCastIdx)
            splitCastIdx = splitCastIdx + 1
            return picked
        end
        return mob
    end

    local targetPart = mob.hrp
    local spherePos = clusterPos or aoEPart.Position
    local favorFS = (not isManual) and ((fs >= pp * 1.25) or (fs > 0 and pp <= 0))

    local skillsFired = 0
    local hazardVetoed = false
    local myHrp = State.getHRP()
    local mobDist = (myHrp and targetPart and targetPart.Parent) and (myHrp.Position - targetPart.Position).Magnitude or 0
    if skySiege then
        endKillingIntent()
    else
        skillsFired = skillsFired + updateKillingIntent(unlocked, pp, zonePp, myHrp, liveMobs, hazards, skillsFired < MAX_SKILLS_PER_TICK)
    end
    local kiMeltingClose = (not skySiege) and (killingIntentActive == true) and (mobDist > 0) and (mobDist <= 28)
    if Config.get("cb_ki_passive_blitz") == true and kiMeltingClose == true and myHrp ~= nil and type(liveMobs) == "table" then
        local straggler = nil
        local stragglerDist = math.huge
        for _, m in ipairs(liveMobs) do
            if m and m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 and not isMobSoftDead(m.model, engagedNow) then
                local d = (m.hrp.Position - myHrp.Position).Magnitude
                if d > 29 and d < stragglerDist then
                    straggler = m
                    stragglerDist = d
                end
            end
        end
        if not straggler then
            v3State.kiPassiveTicks = (tonumber(v3State.kiPassiveTicks) or 0) + 1
            return skillsFired, false
        end
        mob = straggler
        targetPart = straggler.hrp
        aoEMob = straggler
        aoEPart = straggler.hrp
        spherePos = straggler.hrp.Position
        mobDist = stragglerDist
        kiMeltingClose = false
    end
    local allowSphereRange = (posMode ~= "Bullet Kite (Far)") or (mobDist <= 14)
    local suppressSphere = shouldSuppressSpherePunch(zone, unlocked, isManual, fs, pp)
    v3State.lastSphereSuppressed = (suppressSphere == true)

    if (not suppressSphere)
        and (clusterPos ~= nil)
        and allowSphereRange
        and isSkillAllowed("SpherePunch", unlocked)
        and isSkillReady("SpherePunch")
        and (isManual or (zoneBt > 0 and fs > zoneBt))
    then
        if isShotSafeFromHazards(myHrp and myHrp.Position, spherePos, 28, hazards) then
            if fireFSProjectile("SpherePunch", spherePos) then
                if canOneShotFS then
                    markAoeSoftDead(liveMobs, spherePos, 28, os.clock())
                end
                skillsFired = skillsFired + 1
                if skillsFired >= MAX_SKILLS_PER_TICK then
                    return skillsFired, false
                end
            end
        else
            hazardVetoed = true
        end
    end

    local aoESafe = isPointSafeFromHazards(aoEPart.Position, 18, hazards)
    if not aoESafe then
        hazardVetoed = true
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("SwordRain", unlocked) and isSkillReady("SwordRain")
        and (isManual or (zonePp > 0 and zonePp == zonePp and pp == pp and pp ~= math.huge and pp > zonePp))
    then
        State.lastLocalSkillCastAt = os.clock()
        if fireCombatSkillRemote({ "Skill_SwordRain", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("SwordRain")
            if canOneShotSwordRain then
                markAoeSoftDead(liveMobs, aoEPart.Position, 28, os.clock())
            end
            skillsFired = skillsFired + 1
        end
    end

    local slamUnsafeLeap = hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
        and (not isPointSafeFromHazards(aoEPart.Position, 32, hazards))
    local slamReflectRisk = (zoneBt > 0 and fs <= zoneBt)
    local slamSuppressedForPerch = (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true)
    if slamReflectRisk and isSkillAllowed("SlamHammer", unlocked) and (not slamSuppressedForPerch) and (not slamUnsafeLeap) then
        v3State.slamReflectBlockedCount = (tonumber(v3State.slamReflectBlockedCount) or 0) + 1
    end
    if aoESafe
        and (not skySiege)
        and (not slamUnsafeLeap)
        and (not slamSuppressedForPerch)
        and (not slamReflectRisk)
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("SlamHammer", unlocked) and isSkillReady("SlamHammer")
        and (isManual or (zoneFs > 0 and fs > zoneFs))
    then
        State.lastLocalSkillCastAt = os.clock()
        if fireCombatSkillRemote({ "Skill_SlamHammer", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("SlamHammer")
            if canOneShotSlam then
                markAoeSoftDead(liveMobs, aoEPart.Position, 28, os.clock())
            end
            skillsFired = skillsFired + 1
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("DragonBreath", unlocked) and isSkillReady("DragonBreath")
        and (isManual or (zoneBt > 0 and fs > zoneBt))
    then
        State.lastLocalSkillCastAt = os.clock()
        if fireCombatSkillRemote({ "Skill_DragonBreath", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("DragonBreath")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("QuickSlash", unlocked) and isSkillReady("QuickSlash")
        and (isManual or (zoneBt > 0 and fs > zoneBt))
    then
        local stMob = nextTargetMob()
        if stMob and stMob.hrp then
            State.lastLocalSkillCastAt = os.clock()
            if fireCombatSkillRemote({ "Skill_QuickSlash", stMob.hrp }) then
                State.lastSelfProjectileAt = os.clock()
                markSkillUsed("QuickSlash")
                if canOneShotFS then
                    markSoftDead(stMob.model, os.clock())
                end
                skillsFired = skillsFired + 1
            end
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("PoisonBubble", unlocked) and isSkillReady("PoisonBubble")
        and (isManual or (zonePp > 0 and pp > zonePp))
    then
        State.lastLocalSkillCastAt = os.clock()
        if fireCombatSkillRemote({ "Skill_PoisonBubble", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("PoisonBubble")
            skillsFired = skillsFired + 1
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("Hellfire", unlocked)
        and (isManual or (zonePp > 0 and pp > zonePp))
        and isSkillReady("Hellfire")
    then
        State.lastLocalSkillCastAt = os.clock()
        if fireCombatSkillRemote({ "Skill_Hellfire", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("Hellfire")
            if canOneShotSwordRain or canOneShotSoul then
                markAoeSoftDead(liveMobs, aoEPart.Position, 22, os.clock())
            end
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK and isSkillAllowed("SpecialSkills", unlocked) then
        local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
        local nowSp = os.clock()
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if skillsFired >= MAX_SKILLS_PER_TICK then
                break
            end
            if (nowSp - v3State.lastSpecialCastAt) < SPECIAL_GLOBAL_SPACING_SEC then
                break
            end
            local meta = Registry.getSpecialSkillMeta(skillId)
            local monsterRatio = tonumber(meta.monsterRatio) or 100
            local pStat = tostring(meta.powerStat or "PP")
            local pVersus = tostring(meta.powerVersus or "PP")
            local myStat = (pStat == "FS") and fs or ((pStat == "BT") and bt or pp)
            local zoneReq = (pVersus == "BT") and (tonumber(zone.bt) or 0)
                or ((pVersus == "FS") and (tonumber(zone.fs) or 0) or (tonumber(zone.pp) or 0))
            local canTargetMonster = (meta.monsters ~= false) and (isManual or (zoneReq <= 0) or (myStat > zoneReq * monsterRatio))
            local isAoe = (meta.isAoe == true)
            local skillPart = isAoe and aoEPart or targetPart
            local hazardOk = (not isAoe) or aoESafe
            local clickRange = tonumber(meta.clickRange) or 200
            local inRange = (myHrp ~= nil and skillPart ~= nil and skillPart.Parent ~= nil)
                and ((myHrp.Position - skillPart.Position).Magnitude <= clickRange)
            local selfTpBlocked = (meta.selfTeleports == true)
            if (not selfTpBlocked) and canTargetMonster and hazardOk and inRange then
                local cdKey = "Special_" .. tostring(skillId)
                local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
                local last = lastSkillAt[cdKey] or 0
                local cdSec = (tonumber(meta.cooldown) or 3.0) * speedMult
                local srvUntil = v3State.specialCdUntil[srvKey] or 0
                if (nowSp - last) >= cdSec and nowSp >= srvUntil then
                    if meta.faceTarget == true and myHrp and myHrp.Parent and skillPart and skillPart.Parent then
                        local lookAt = Vector3.new(skillPart.Position.X, myHrp.Position.Y, skillPart.Position.Z)
                        if (lookAt - myHrp.Position).Magnitude > 0.1 then
                            myHrp.CFrame = CFrame.lookAt(myHrp.Position, lookAt)
                        end
                    end
                    local aimArg
                    local nutcrackerLockSec = nil
                    if meta.mode == "Cookie" then
                        aimArg = nil
                    elseif meta.mode == "Nutcracker" then
                        local dist = (myHrp.Position - skillPart.Position).Magnitude
                        local rawSpeed = tonumber(meta.projectileSpeed)
                        local projSpeed = (rawSpeed and rawSpeed > 0) and rawSpeed or 110
                        local rawStart = tonumber(meta.startAfter)
                        local startAfter = (rawStart and rawStart > 0) and rawStart or 0.31
                        local travelSec = math.clamp(startAfter + (dist / projSpeed), 0.1, 2.0)
                        local okVel, rawVel = pcall(function()
                            return skillPart.AssemblyLinearVelocity
                        end)
                        local horizVel = (okVel and typeof(rawVel) == "Vector3")
                            and Vector3.new(rawVel.X, 0, rawVel.Z)
                            or Vector3.zero
                        aimArg = skillPart.Position + (horizVel * travelSec)
                        nutcrackerLockSec = math.clamp(travelSec + 0.35, 0.65, 2.1)
                    elseif meta.aimPoint == true then
                        aimArg = skillPart.Position
                    else
                        aimArg = skillPart
                    end
                    State.lastLocalSkillCastAt = os.clock()
                    if fireCombatSkillRemote({ "Skill_Special", skillId, aimArg }) then
                        State.lastSelfProjectileAt = nowSp
                        lastSkillAt[cdKey] = nowSp
                        v3State.lastSpecialCastAt = nowSp
                        v3State.lastSpecialKey = srvKey
                        local fullKillRatio = tonumber(meta.fullKillRatio) or monsterRatio
                        local canOneShotSpecial = (meta.isDot ~= true)
                            and (zoneReq > 0 and myStat > zoneReq * fullKillRatio)
                        if canOneShotSpecial then
                            if meta.mode == "Nutcracker" then
                                if Config.get("cb_predictive_combat") == true and mob and mob.model then
                                    v3State.softDeadUntil[mob.model] = nowSp + (nutcrackerLockSec or 0.95)
                                end
                            elseif isAoe then
                                markAoeSoftDead(liveMobs, skillPart.Position, 20, nowSp)
                            else
                                markSoftDead(mob.model, nowSp)
                            end
                        end
                        skillsFired = skillsFired + 1
                    end
                end
            end
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK then
        local stMob = nextTargetMob()
        local myPos = (myHrp and myHrp.Parent) and myHrp.Position or nil
        local bulletPos = getPiercingBulletAimPos(myPos, stMob or mob, liveMobs) or (stMob and stMob.hrp and stMob.hrp.Position) or targetPart.Position
        if favorFS then
            local firedProj, projVeto = tryFireFSProjectiles(spherePos, bulletPos, unlocked, isManual, fs, zone, stMob or mob, posMode, MAX_SKILLS_PER_TICK - skillsFired, hazards, liveMobs)
            skillsFired = skillsFired + firedProj
            if projVeto then
                hazardVetoed = true
            end
            if (not kiMeltingClose) and skillsFired < MAX_SKILLS_PER_TICK then
                local soulMob = nextTargetMob()
                if soulMob and tryFireSoulAttack(soulMob, unlocked, isManual, pp, zone, liveMobs) then
                    skillsFired = skillsFired + 1
                end
            end
        else
            if (not kiMeltingClose) and stMob and tryFireSoulAttack(stMob, unlocked, isManual, pp, zone, liveMobs) then
                skillsFired = skillsFired + 1
            end
            if skillsFired < MAX_SKILLS_PER_TICK then
                local projMob = nextTargetMob()
                local projBullet = getPiercingBulletAimPos(myPos, projMob or mob, liveMobs) or bulletPos
                local firedProj, projVeto = tryFireFSProjectiles(spherePos, projBullet, unlocked, isManual, fs, zone, projMob or mob, posMode, MAX_SKILLS_PER_TICK - skillsFired, hazards, liveMobs)
                skillsFired = skillsFired + firedProj
                if projVeto then
                    hazardVetoed = true
                end
            end
        end
    end

    if (not skySiege)
        and (not kiMeltingClose)
        and not (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true)
        and skillsFired < MAX_SKILLS_PER_TICK
        and (posMode == "FS Orbit (Close)" or posMode == "Melee Dip")
        and (not soulAttacking)
        and (Config.get("cb_use_punch_fallback") == true or posMode == "FS Orbit (Close)")
        and isSkillAllowed("Punch", unlocked)
        and isSkillReady("Punch")
    then
        if posMode == "Melee Dip" and skillsFired == 0 and (not DodgeService.isMobBlinking()) and myHrp then
            Movement.tpTo(CFrame.new(targetPart.Position + Vector3.new(0, 4, 3)), { skyPlatform = true })
            myHrp = State.getHRP()
            mobDist = (myHrp and targetPart and targetPart.Parent) and (myHrp.Position - targetPart.Position).Magnitude or 999
        end
        if mobDist <= 13 then
            local nextHand = (punchHand == "Left") and "Right" or "Left"
            State.lastLocalSkillCastAt = os.clock()
            if fireCombatSkillRemote({ "Skill_Punch", nextHand }) then
                punchHand = nextHand
                markSkillUsed("Punch")
                skillsFired = skillsFired + 1
            end
        else
            if skillsFired == 0 then
                State.recordPunchReachBlocked()
            end
        end
    end
    return skillsFired, (skillsFired == 0 and hazardVetoed)
end


local function shouldSnapKiCluster(clusterPos, stance, zone, unlocked, pp, hazards)
    if clusterPos == nil or stance ~= "FS Orbit (Close)" then
        return false
    end
    local zoneFs = tonumber(zone and zone.fs) or 0
    local rh = tonumber(zone and zone.rh)
    if not rh or rh < 1 then
        rh = 5
    end
    local safeMult = math.max(10, rh * 2.0)
    if zoneFs > 0 and State.getStat("BT") <= zoneFs * safeMult then
        return false
    end
    local zonePp = tonumber(zone and zone.pp) or 0
    if Config.get("cb_use_killing_intent") ~= true
        or unlocked.KillingIntent ~= true
        or pp < 1e8
        or zonePp <= 0
        or pp <= zonePp * 1000
    then
        return false
    end
    if Config.get("cb_stealth_mode") == true
        and zone and zone.position
        and ctx.hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
    then
        return false
    end
    return isPointSafeFromHazards(clusterPos, 30, hazards)
end


function CombatSkills.getSkillCooldownStrip()
    local now = os.clock()
    local unlocked = Registry.getUnlockedSkills() or {}
    local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
    local items = {}

    local function pushSkill(key, label, activeFlag, customCd, customLast)
        if #items >= 6 then
            return
        end
        local last = tonumber(customLast) or tonumber(lastSkillAt[key]) or 0
        local cdSec = tonumber(customCd) or Registry.getSkillCooldown(key)
        local rem = math.max(0, (last + cdSec) - now)
        local ready = rem <= 0.05
        local cdText = activeFlag and "ACT" or (ready and "RDY" or string.format("%.1fs", rem))
        local color = activeFlag and "blitz" or (ready and "active" or "muted")
        table.insert(items, {
            label = label,
            ready = ready or activeFlag,
            cdText = cdText,
            color = color,
        })
    end

    if unlocked.SwordRain == true then
        pushSkill("SwordRain", "SwRain", false)
    end
    if unlocked.SlamHammer == true then
        pushSkill("SlamHammer", "Slam", false)
    end
    if unlocked.DragonBreath == true then
        pushSkill("DragonBreath", "Breath", false)
    end
    if unlocked.QuickSlash == true then
        pushSkill("QuickSlash", "QSlash", false)
    end
    if unlocked.PoisonBubble == true then
        pushSkill("PoisonBubble", "Poison", false)
    end
    if unlocked.SoulAttack == true then
        pushSkill("SoulAttack", "Soul", State.isSoulAttacking == true)
    end
    if unlocked.KillingIntent == true then
        pushSkill("KillingIntent", "KI", State.isKillingIntentActive == true)
    end
    if unlocked.Hellfire == true then
        pushSkill("Hellfire", "Hellf", false)
    end
    if unlocked.SpherePunch == true then
        pushSkill("SpherePunch", "Sphere", false)
    end
    if unlocked.BulletPunch == true then
        pushSkill("BulletPunch", "Bullet", false)
    end
    if #items < 6 and type(unlocked.SpecialSkills) == "table" then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if #items >= 6 then
                break
            end
            local meta = Registry.getSpecialSkillMeta(skillId) or {}
            local cdKey = "Special_" .. tostring(skillId)
            local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
            local cdSec = (tonumber(meta.cooldown) or 3.0) * speedMult
            local srvUntil = (type(v3State.specialCdUntil) == "table" and tonumber(v3State.specialCdUntil[srvKey])) or 0
            local lastLocal = tonumber(lastSkillAt[cdKey]) or 0
            local rem = math.max(0, math.max(lastLocal + cdSec, srvUntil) - now)
            local shortLbl = string.sub(tostring(skillId), 1, 6)
            pushSkill(cdKey, shortLbl, false, rem, now)
        end
    end
    return items
end


CombatSkills.fireCombatSkillRemote = fireCombatSkillRemote
CombatSkills.isSkillReady = isSkillReady
CombatSkills.markSkillUsed = markSkillUsed
CombatSkills.endSoulAttack = endSoulAttack
CombatSkills.endKillingIntent = endKillingIntent
CombatSkills.pruneSoftDead = pruneSoftDead
CombatSkills.isMobSoftDead = isMobSoftDead
CombatSkills.markSoftDead = markSoftDead
CombatSkills.markAoeSoftDead = markAoeSoftDead
CombatSkills.filterPreferNonSoftDead = filterPreferNonSoftDead
CombatSkills.isUnsafeOtherZoneId = isUnsafeOtherZoneId
CombatSkills.getNearestHazardDir = getNearestHazardDir
CombatSkills.getUnsafeNeighborHazards = getUnsafeNeighborHazards
CombatSkills.isPointSafeFromHazards = isPointSafeFromHazards
CombatSkills.isShotSafeFromHazards = isShotSafeFromHazards
CombatSkills.isSkillAllowed = isSkillAllowed
CombatSkills.hasUsableSpecialSkillForZone = hasUsableSpecialSkillForZone
CombatSkills.canUseSoulAttackInZone = canUseSoulAttackInZone
CombatSkills.shouldSuppressSpherePunch = shouldSuppressSpherePunch
CombatSkills.resolveEffectiveStance = resolveEffectiveStance
CombatSkills.pickBestClusterPos = pickBestClusterPos
CombatSkills.pickKiClusterPos = pickKiClusterPos
CombatSkills.attackMob = attackMob
CombatSkills.shouldSnapKiCluster = shouldSnapKiCluster

function CombatSkills.bind(newCtx)
    ctx = newCtx
    v3State = newCtx and newCtx.v3State or v3State
    tracker = newCtx and newCtx.tracker or tracker
    if not v3State then
        return
    end
    function v3State.getPiercingRayHazards(originPos, aimDir, maxRange)
        local out = {
            hasHazard = false,
            centers = {},
            mobs = {},
        }
        if not originPos or not aimDir then
            return out
        end
        local dirMag = aimDir.Magnitude
        if dirMag <= 0.0001 then
            return out
        end
        local unitDir = aimDir / dirMag
        local rangeLimit = tonumber(maxRange) or 5000
        local segB = originPos + unitDir * rangeLimit
        local snap = v3State.tickSnapshot
        local zones = (snap and snap.zones) or Registry.getMonsterZones()
        local unsafeZoneIds = {}
        for _, z in ipairs(zones) do
            if z and z.position and not CombatSkills.isZoneSafe(z) then
                unsafeZoneIds[z.id] = true
                local zRad = math.max(tonumber(z.spawnRadius) or ZONE_CLEAR_RADIUS, 45)
                local along = (z.position - originPos):Dot(unitDir)
                if along >= -zRad and along <= (rangeLimit + zRad) then
                    if distPointToSegment(z.position, originPos, segB) <= (zRad + 30) then
                        out.hasHazard = true
                        table.insert(out.centers, {
                            pos = z.position,
                            radius = math.max(tonumber(z.spawnRadius) or 45, 28),
                        })
                    end
                end
            end
        end
        if snap and type(snap.monstersByZone) == "table" then
            for unsafeId in pairs(unsafeZoneIds) do
                local bucket = snap.monstersByZone[unsafeId]
                if bucket then
                    for _, m in ipairs(bucket) do
                        if m and m.hrp and m.hrp.Parent then
                            local mPos = m.hrp.Position
                            local along = (mPos - originPos):Dot(unitDir)
                            if along >= -30 and along <= (rangeLimit + 30) then
                                if distPointToSegment(mPos, originPos, segB) <= 45 then
                                    out.hasHazard = true
                                    table.insert(out.mobs, mPos)
                                end
                            end
                        end
                    end
                end
            end
        else
            local monstersFolder = Workspace:FindFirstChild("Monsters")
            if monstersFolder then
                for _, mobModel in ipairs(monstersFolder:GetChildren()) do
                    local hum = mobModel:FindFirstChildOfClass("Humanoid")
                    local hrp = mobModel:FindFirstChild("HumanoidRootPart") or mobModel.PrimaryPart
                    if hum and hrp and hum.Health > 0 then
                        local mPos = hrp.Position
                        local along = (mPos - originPos):Dot(unitDir)
                        if along >= -30 and along <= (rangeLimit + 30) and distPointToSegment(mPos, originPos, segB) <= 45 then
                            local bestZ = nil
                            local bestZDist = math.huge
                            for _, z in ipairs(zones) do
                                if z and z.position then
                                    local d = (mPos - z.position).Magnitude
                                    if d < bestZDist then
                                        bestZDist = d
                                        bestZ = z
                                    end
                                end
                            end
                            if bestZ and unsafeZoneIds[bestZ.id] then
                                out.hasHazard = true
                                table.insert(out.mobs, mPos)
                            end
                        end
                    end
                end
            end
        end
        return out
    end

    function v3State.findBestRangedKillSkill(zone, unlocked, pp, opts)
        if type(zone) ~= "table" or type(unlocked) ~= "table" then
            return nil, nil
        end
        local forSniper = type(opts) == "table" and opts.forSniper == true
        local now = (type(opts) == "table" and tonumber(opts.now)) or os.clock()
        local zonePp = tonumber(zone.pp) or 0
        local zoneSafe = (not forSniper) or (CombatSkills.isZoneSafe(zone) == true)
        local fs = (v3State.tickSnapshot and v3State.tickSnapshot.fs) or State.getStat("FS")
        local bt = (v3State.tickSnapshot and v3State.tickSnapshot.bt) or State.getStat("BT")
        local candidates = {}

        if isSkillAllowed("SpecialSkills", unlocked) and type(unlocked.SpecialSkills) == "table" then
            for _, skillId in ipairs(unlocked.SpecialSkills) do
                local meta = Registry.getSpecialSkillMeta(skillId)
                if type(meta) == "table" and meta.monsters ~= false then
                    if not (forSniper and (not zoneSafe) and meta.selfTeleports == true) then
                        local clickRange = tonumber(meta.clickRange) or 0
                        local monsterRatio = tonumber(meta.monsterRatio) or 100
                        local fullKillRatio = tonumber(meta.fullKillRatio) or monsterRatio
                        local pStat = tostring(meta.powerStat or "PP")
                        local pVersus = tostring(meta.powerVersus or "PP")
                        local myStat = (pStat == "FS") and fs or ((pStat == "BT") and bt or pp)
                        local zoneReq = (pVersus == "BT") and (tonumber(zone.bt) or 0)
                            or ((pVersus == "FS") and (tonumber(zone.fs) or 0) or zonePp)
                        if clickRange >= 200 and zoneReq > 0 and myStat > (zoneReq * monsterRatio) then
                            table.insert(candidates, {
                                skillId = skillId,
                                meta = meta,
                                isInstantOneShot = (meta.isDot ~= true) and (myStat > (zoneReq * fullKillRatio)),
                                isReady = v3State.isSniperSkillReady(skillId, meta, now),
                                clickRange = clickRange,
                                cooldown = tonumber(meta.cooldown) or 3.0,
                            })
                        end
                    end
                end
            end
        end

        if isSkillAllowed("SwordRain", unlocked) and zonePp > 0 and pp > zonePp then
            local srMeta = {
                isSwordRain = true,
                mode = "SwordRain",
                clickRange = 560,
                monsterRatio = 1,
                fullKillRatio = 1,
                isDot = false,
                selfTeleports = false,
                cooldown = Registry.getSkillCooldown("SwordRain"),
                aimPoint = false,
                monsters = true,
                powerStat = "PP",
                powerVersus = "PP",
            }
            table.insert(candidates, {
                skillId = "SwordRain",
                meta = srMeta,
                isInstantOneShot = true,
                isReady = v3State.isSniperSkillReady("SwordRain", srMeta, now),
                clickRange = 560,
                cooldown = srMeta.cooldown,
            })
        end

        if #candidates == 0 then
            return nil, nil
        end

        table.sort(candidates, function(a, b)
            if a.isInstantOneShot ~= b.isInstantOneShot then
                return a.isInstantOneShot
            end
            if a.isReady ~= b.isReady then
                return a.isReady
            end
            if a.clickRange ~= b.clickRange then
                return a.clickRange > b.clickRange
            end
            return a.cooldown < b.cooldown
        end)

        return candidates[1].skillId, candidates[1].meta
    end

    function v3State.hasAnyRangedKillSkillReady(zone, unlocked, pp, now)
        if type(unlocked) ~= "table" then
            return false
        end
        local t = tonumber(now) or os.clock()
        local curPp = tonumber(pp) or tonumber(State.getStat("PP")) or 0
        local zonePp = zone and (tonumber(zone.pp) or 0) or 0
        local hasEligibleNonSoul = false
        if isSkillAllowed("SwordRain", unlocked) and (zonePp <= 0 or curPp > zonePp) then
            hasEligibleNonSoul = true
            if isSkillReady("SwordRain") then
                return true
            end
        end
        if isSkillAllowed("SpecialSkills", unlocked) and type(unlocked.SpecialSkills) == "table" then
            local curFs = (v3State.tickSnapshot and v3State.tickSnapshot.fs) or tonumber(State.getStat("FS")) or 0
            local curBt = (v3State.tickSnapshot and v3State.tickSnapshot.bt) or tonumber(State.getStat("BT")) or 0
            for _, skillId in ipairs(unlocked.SpecialSkills) do
                local meta = Registry.getSpecialSkillMeta(skillId)
                if type(meta) == "table" and meta.monsters ~= false then
                    local monsterRatio = tonumber(meta.monsterRatio) or 100
                    local pStat = tostring(meta.powerStat or "PP")
                    local pVersus = tostring(meta.powerVersus or "PP")
                    local myStat = (pStat == "FS") and curFs or ((pStat == "BT") and curBt or curPp)
                    local zoneReq = zone and (
                        (pVersus == "BT") and (tonumber(zone.bt) or 0)
                        or ((pVersus == "FS") and (tonumber(zone.fs) or 0) or (tonumber(zone.pp) or 0))
                    ) or 0
                    local clickRange = tonumber(meta.clickRange) or 0
                    if clickRange >= 170 and (zoneReq <= 0 or myStat > (zoneReq * monsterRatio)) then
                        hasEligibleNonSoul = true
                        if v3State.isSniperSkillReady(skillId, meta, t) then
                            return true
                        end
                    end
                end
            end
        end
        if not hasEligibleNonSoul and isSkillAllowed("SoulAttack", unlocked) and (zonePp <= 0 or curPp >= zonePp * 10) and isSkillReady("SoulAttack") then
            return true
        end
        return false
    end

    function v3State.areAllMobsSoftDead(mobs, now)
        if Config.get("cb_predictive_combat") ~= true or ctx.isStreamingEnabled() then
            return false
        end
        if type(mobs) ~= "table" or #mobs == 0 then
            return false
        end
        for _, m in ipairs(mobs) do
            if not m or not isMobSoftDead(m.model, now) then
                return false
            end
        end
        return true
    end

    function v3State.canRangedOneShotZone(zone, unlocked, isManual, fs, pp, dmgMult)
        if not zone then
            return false
        end
        local zonePp = tonumber(zone.pp) or 0
        local zoneHp = tonumber(zone.hp) or 0
        local mult = tonumber(dmgMult) or 1
        if isSkillAllowed("SwordRain", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)) then
            return true
        end
        if isSkillAllowed("SoulAttack", unlocked)
            and zonePp > 0
            and (pp * mult) >= (zonePp * 111)
            and math.min(500, pp / 10000) >= 150
        then
            return true
        end
        if isSkillAllowed("BulletPunch", unlocked) and zoneHp > 0 and (fs * mult) >= zoneHp then
            return true
        end
        if select(2, hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)) == true then
            return true
        end
        return false
    end
end

function CombatSkills.destroy()
    endSoulAttack()
    endKillingIntent()
    soulAttacking = false
    killingIntentActive = false
    soulTargetModel = nil
    lastSoulRefreshAt = 0
    punchHand = "Left"
    for k in pairs(lastSkillAt) do
        lastSkillAt[k] = nil
    end
end

return CombatSkills
