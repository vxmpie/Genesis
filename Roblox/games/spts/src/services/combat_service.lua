-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")

-- --- Constants ---
local ZONE_SWITCH_COOLDOWN = 0.45
local BLITZ_ZONE_SWITCH_COOLDOWN = 0.15
local MAX_SKILLS_PER_TICK = 3
local POPUP_PRE_FIRE_WAIT = 0.06
local POPUP_POST_FIRE_WAIT = 0.08
local FS_ONESHOT_CHECK_SEC = 1.25

-- --- Module ---
local CombatService = {}

local LocalPlayer = Players.LocalPlayer
local notifier = nil
local pendingFsOneShot = nil
local activeMob = nil
local activeHuntZoneId = nil
local currentZoneId = nil
local sweepZoneId = nil
local lastZoneSwitchAt = 0
local zoneSwitchJitter = 0
local toggleSyncFn = nil
local lastSimRadiusAt = 0
local soulAttacking = false
local soulTargetModel = nil
local lastSoulRefreshAt = 0
local lastIndexClaimAt = 0
local punchHand = "Left"
local lastSkillAt = {}
local huntIndexState = {
    status = "Idle",
    targetId = nil,
    targetName = "-",
    owned = 0,
    total = 0,
    completedSets = 0,
    totalSets = 0,
}

-- --- Helpers ---
local function getSkillCooldown(skillName)
    local data = State.getClientData()
    local inv = type(data) == "table" and type(data.Inventory) == "table" and data.Inventory or nil
    local hasFast = (inv and inv.x2SkillSpeed == true) or (type(data) == "table" and data.x2SkillSpeed == true)
    local mult = hasFast and 0.5 or 1.0
    local base = {
        SwordRain = 2.05,
        SlamHammer = 1.05,
        DragonBreath = 1.6,
        QuickSlash = 1.2,
        PoisonBubble = 1.8,
        Special = 2.0,
        SoulAttack = 1.2,
        SpherePunch = 1.6,
        BulletPunch = 1.1,
        Punch = 0.45,
    }
    return (base[skillName] or 1.0) * mult
end

local function isSkillReady(skillName)
    local last = lastSkillAt[skillName] or 0
    return (os.clock() - last) >= getSkillCooldown(skillName)
end

local function markSkillUsed(skillName)
    lastSkillAt[skillName] = os.clock()
end

function CombatService.setToggleSync(fn)
    toggleSyncFn = fn
end

function CombatService.setNotifier(fn)
    notifier = fn
end

local function setConfigAndSync(key, val)
    Config.set(key, val)
    if type(toggleSyncFn) == "function" then
        pcall(toggleSyncFn, key, val)
    end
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

local function canSwitchZone()
    local cd = (Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") and BLITZ_ZONE_SWITCH_COOLDOWN or ZONE_SWITCH_COOLDOWN
    return (os.clock() - lastZoneSwitchAt) >= (cd + zoneSwitchJitter)
end

local function markZoneSwitched(newZoneId)
    lastZoneSwitchAt = os.clock()
    zoneSwitchJitter = (Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") and 0 or (0.05 + (math.random() * 0.10))
    if currentZoneId ~= nil and currentZoneId ~= newZoneId then
        endSoulAttack()
        pendingFsOneShot = nil
        activeMob = nil
    end
    currentZoneId = newZoneId
end

local function positionNearTarget(pos)
    local mode = tostring(Config.get("cb_position_mode") or "Underground Hide")
    if mode == "Underground Hide" then
        local depth = tonumber(Config.get("cb_underground_depth")) or 16
        return Movement.undergroundBelow(pos, depth), CFrame.new(pos - Vector3.new(0, depth, 0))
    elseif mode == "Melee Dip" then
        Movement.setNoclip(false)
        local cf = CFrame.new(pos + Vector3.new(0, 3, 4))
        return Movement.tpTo(cf, { skyPlatform = true }), cf
    end
    local height = tonumber(Config.get("cb_hover_height")) or 26
    return Movement.hoverAbove(pos, height), CFrame.new(pos + Vector3.new(0, height, 0))
end

-- --- Quest Mob Requirement Detection ---
local function isNonMobQuestText(txt)
    local words = { "player", "hero", "villain", "innocent", "playtime", "alive", "minute", "hour", "pvp", "reputation" }
    for _, w in ipairs(words) do
        if string.find(txt, w, 1, true) then
            return true
        end
    end
    return false
end

local function isMobQuestHintText(txt)
    local words = { "mob", "npc", "monster", "bandit", "criminal", "boss", "slay", "defeat", "kill", "hunt" }
    for _, w in ipairs(words) do
        if string.find(txt, w, 1, true) then
            return true
        end
    end
    return false
end

function CombatService.getQuestMobZoneId()
    local qInfo = Registry.getQuestInfo()
    local nextNo = State.getStat("MainQuestNo") + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(q) ~= "table" then
        return nil
    end
    local reqs = Registry.parseMainQuestReqs(q)
    if #reqs == 0 then
        return nil
    end
    local zones = Registry.getMonsterZones()
    for _, r in ipairs(reqs) do
        if r.kind == "extra" and not r.met then
            local kLower = string.lower(tostring(r.key or ""))
            local hLower = string.lower(tostring(r.headerTxt or ""))
            local combined = kLower .. " " .. hLower
            for _, z in ipairs(zones) do
                local zLower = string.lower(tostring(z.name or ""))
                if (#zLower > 0) and (string.find(zLower, kLower, 1, true) or string.find(kLower, zLower, 1, true) or string.find(hLower, zLower, 1, true)) then
                    return z.id
                end
            end
            if #zones > 0 and (not isNonMobQuestText(combined)) and isMobQuestHintText(combined) then
                return zones[1].id
            end
        end
    end
    return nil
end

function CombatService.isZoneSafe(zone)
    if type(zone) ~= "table" then
        return false
    end
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local unlocked = Registry.getUnlockedSkills()
    local posMode = tostring(Config.get("cb_position_mode") or "Underground Hide")
    local safePP = unlocked.SoulAttack and (zone.pp > 0) and (pp >= zone.pp * 10)
    local hasUsableFS = unlocked.SlamHammer
        or unlocked.SpherePunch
        or unlocked.BulletPunch
        or (posMode == "Melee Dip" and unlocked.Punch)
    local safeFS = (zone.bt > 0) and (fs >= zone.bt) and hasUsableFS
    return safePP or safeFS
end

function CombatService.hasActiveWork()
    if Config.get("cb_enabled") == true or Config.get("cb_hunt_index_enabled") == true then
        return true
    end
    if Config.get("tr_enabled") == true
        and Config.get("tr_mode") == "Main Quest Auto"
        and Config.get("cb_quest_override") == true
        and CombatService.getQuestMobZoneId() ~= nil
    then
        return true
    end
    return false
end

-- --- Hunt Index Controller ---
local function findZoneById(zones, id)
    for _, z in ipairs(zones) do
        if z.id == id then
            return z
        end
    end
    return nil
end

local function updateHuntIndexSnapshot(entry, completedSets, totalSets, statusText)
    huntIndexState.targetId = entry and entry.id or nil
    huntIndexState.targetName = entry and entry.name or "-"
    huntIndexState.owned = entry and entry.owned or 0
    huntIndexState.total = entry and entry.total or 0
    huntIndexState.completedSets = completedSets
    huntIndexState.totalSets = totalSets
    huntIndexState.status = statusText
end

local function resolveHuntIndexTarget(zones)
    local sets = Registry.getHuntIndexStatus()
    local totalSets = #sets
    local completedSets = 0
    for _, s in ipairs(sets) do
        if s.complete then
            completedSets = completedSets + 1
        end
    end

    if totalSets == 0 then
        updateHuntIndexSnapshot(nil, 0, 0, "No Set_INFO found")
        return nil, "index_no_sets"
    end

    local targetCfg = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
    local targetEntry = nil
    if targetCfg == "Auto Lowest" then
        if activeHuntZoneId == nil then
            for _, s in ipairs(sets) do
                if not s.complete then
                    activeHuntZoneId = s.id
                    break
                end
            end
        end
        if activeHuntZoneId ~= nil then
            for _, s in ipairs(sets) do
                if s.id == activeHuntZoneId then
                    targetEntry = s
                    break
                end
            end
        end
    else
        local parsedId = tonumber(string.match(targetCfg, "Zone (%d+)")) or tonumber(targetCfg) or 1
        activeHuntZoneId = parsedId
        for _, s in ipairs(sets) do
            if s.id == parsedId then
                targetEntry = s
                break
            end
        end
    end

    local afterMode = tostring(Config.get("cb_hunt_index_after") or "Continue Next Index")

    if not targetEntry then
        if targetCfg == "Auto Lowest" then
            if afterMode == "Switch to Training" then
                setConfigAndSync("cb_hunt_index_enabled", false)
                setConfigAndSync("cb_enabled", false)
                setConfigAndSync("tr_enabled", true)
                activeHuntZoneId = nil
                updateHuntIndexSnapshot(nil, completedSets, totalSets, "All Complete -> Training")
                Watcher.recordAction("INDEX", "All Hunt Index sets complete -> Switched to Auto-Train")
                return nil, "index_switched_train"
            end
            setConfigAndSync("cb_hunt_index_enabled", false)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(nil, completedSets, totalSets, "All Complete")
            Watcher.recordAction("INDEX", "All Hunt Index sets complete")
            return nil, "index_all_done"
        end
        updateHuntIndexSnapshot(nil, completedSets, totalSets, "Target set not found")
        return nil, "index_no_sets"
    end

    if targetEntry.total > 0 and targetEntry.owned >= targetEntry.total and not targetEntry.claimed then
        if (os.clock() - lastIndexClaimAt) >= 1.5 then
            lastIndexClaimAt = os.clock()
            QuestService.claimIndexSetsNow()
        end
        updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Claiming Set Reward")
        return nil, "index_claiming"
    end

    if targetEntry.complete then
        if afterMode == "Continue Next Index" then
            local nextEntry = nil
            for _, s in ipairs(sets) do
                if s.id > targetEntry.id and not s.complete then
                    nextEntry = s
                    break
                end
            end
            if not nextEntry then
                for _, s in ipairs(sets) do
                    if not s.complete then
                        nextEntry = s
                        break
                    end
                end
            end
            if not nextEntry then
                setConfigAndSync("cb_hunt_index_enabled", false)
                activeHuntZoneId = nil
                updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "All Complete")
                Watcher.recordAction("INDEX", "All Hunt Index sets complete")
                return nil, "index_all_done"
            end
            if targetCfg ~= "Auto Lowest" then
                Config.set("cb_hunt_index_target", "Zone " .. tostring(nextEntry.id))
            end
            activeHuntZoneId = nextEntry.id
            local nextZone = findZoneById(zones, nextEntry.id)
            if nextZone and not CombatService.isZoneSafe(nextZone) then
                updateHuntIndexSnapshot(nextEntry, completedSets, totalSets, "Training for next index")
                return nextZone, "index_train_wait"
            end
            updateHuntIndexSnapshot(nextEntry, completedSets, totalSets, "Farming")
            return nextZone, "index_farm"
        elseif afterMode == "Switch to Training" then
            setConfigAndSync("cb_hunt_index_enabled", false)
            setConfigAndSync("cb_enabled", false)
            setConfigAndSync("tr_enabled", true)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Complete -> Switched to Training")
            Watcher.recordAction("INDEX", "Set complete -> Switched to Auto-Train")
            return nil, "index_switched_train"
        end

        setConfigAndSync("cb_hunt_index_enabled", false)
        setConfigAndSync("cb_enabled", false)
        activeHuntZoneId = nil
        updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Complete (Stopped)")
        Watcher.recordAction("INDEX", "Set complete -> Stopped")
        return nil, "index_stopped"
    end

    local zone = findZoneById(zones, targetEntry.id)
    if zone and not CombatService.isZoneSafe(zone) then
        if afterMode == "Continue Next Index" then
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Training for next index")
            return zone, "index_train_wait"
        elseif afterMode == "Switch to Training" then
            setConfigAndSync("cb_hunt_index_enabled", false)
            setConfigAndSync("cb_enabled", false)
            setConfigAndSync("tr_enabled", true)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Unsafe Zone -> Switched to Training")
            Watcher.recordAction("INDEX", "Target zone unsafe -> Switched to Auto-Train")
            return nil, "index_switched_train"
        else
            setConfigAndSync("cb_hunt_index_enabled", false)
            setConfigAndSync("cb_enabled", false)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Target zone unsafe (Stopped)")
            Watcher.recordAction("INDEX", "Target zone unsafe -> Stopped")
            return nil, "index_unsafe_stopped"
        end
    end
    updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Farming")
    return zone, "index_farm"
end

-- --- Zone Selection ---
function CombatService.selectTargetZone()
    local zones = Registry.getMonsterZones()
    if #zones == 0 then
        return nil, "no_zones"
    end

    if Config.get("cb_quest_override") == true then
        local qZoneId = CombatService.getQuestMobZoneId()
        if qZoneId then
            local qz = findZoneById(zones, qZoneId)
            if qz then
                return qz, "quest"
            end
        end
    end

    if Config.get("cb_hunt_index_enabled") == true then
        return resolveHuntIndexTarget(zones)
    else
        activeHuntZoneId = nil
    end

    if Config.get("cb_zone_mode") == "Manual" then
        local manualId = tonumber(Config.get("cb_manual_zone")) or 1
        local mz = findZoneById(zones, manualId)
        if mz then
            return mz, "manual"
        end
        return zones[1], "manual_fallback"
    end

    if Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" then
        local minZone = math.max(1, tonumber(Config.get("cb_sweep_min_zone")) or 1)
        local highestSafe = nil
        for i = #zones, 1, -1 do
            local z = zones[i]
            if CombatService.isZoneSafe(z) then
                if not highestSafe then
                    highestSafe = z
                end
                if z.id >= minZone and #Registry.getLiveMonsters(z.id) > 0 then
                    return z, "shard_blitz"
                end
            end
        end
        if not highestSafe then
            return nil, "low_stats"
        end
        return highestSafe, "shard_blitz_idle"
    end

    local best = nil
    for i = #zones, 1, -1 do
        local z = zones[i]
        if CombatService.isZoneSafe(z) then
            best = z
            break
        end
    end
    if not best then
        return nil, "low_stats"
    end
    return best, "auto_safe"
end

-- --- Skill Execution ---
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

local function canUseUndergroundSkillInZone(zone, unlocked, isManual, fs, pp)
    if type(zone) ~= "table" or type(unlocked) ~= "table" then
        return false
    end
    if isSkillAllowed("SoulAttack", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 10)) then
        return true
    end
    if isSkillAllowed("SwordRain", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 100)) then
        return true
    end
    if isSkillAllowed("SlamHammer", unlocked) and (isManual or (zone.bt > 0 and fs >= zone.bt * 100)) then
        return true
    end
    if isSkillAllowed("DragonBreath", unlocked)
        or isSkillAllowed("QuickSlash", unlocked)
        or isSkillAllowed("PoisonBubble", unlocked)
        or isSkillAllowed("SpecialSkills", unlocked)
    then
        return true
    end
    return false
end

local function canUseFSProjectileInZone(zone, unlocked, isManual, fs)
    if type(zone) ~= "table" or type(unlocked) ~= "table" then
        return false
    end
    local hasProj = isSkillAllowed("SpherePunch", unlocked) or isSkillAllowed("BulletPunch", unlocked)
    if not hasProj then
        return false
    end
    return isManual or (zone.bt > 0 and fs >= zone.bt * 0.5)
end

local function tryFireSoulAttack(mob, unlocked, isManual, pp, zone)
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
    if hrp and mob and mob.hrp and (hrp.Position - mob.hrp.Position).Magnitude > maxRange then
        return false
    end
    if soulAttacking and soulTargetModel == mob.model and (os.clock() - lastSoulRefreshAt) < 4.0 then
        return false
    end
    State.fireRemote({ "Skill_SoulAttack_NPC", mob.hrp })
    soulAttacking = true
    State.isSoulAttacking = true
    soulTargetModel = mob.model
    lastSoulRefreshAt = os.clock()
    markSkillUsed("SoulAttack")
    return true
end

local function fireFSProjectileWithPopUp(skillName, targetPos, mob, zone, isUnderground, armOneShotGuard)
    if isUnderground then
        local hoverHeight = tonumber(Config.get("cb_hover_height")) or 26
        local popHeight = math.max(16, math.min(24, hoverHeight))
        local underDepth = tonumber(Config.get("cb_underground_depth")) or 16
        local popPos = targetPos + Vector3.new(0, popHeight, 0)
        local flatLook = Vector3.new(targetPos.X, popPos.Y, targetPos.Z)
        local popCf = (flatLook - popPos).Magnitude > 0.1 and CFrame.lookAt(popPos, flatLook) or CFrame.new(popPos)
        Movement.setNoclip(false)
        Movement.tpTo(popCf, { skyPlatform = true })
        task.wait(POPUP_PRE_FIRE_WAIT)
        pcall(function()
            if skillName == "SpherePunch" then
                State.fireRemote({ "Skill_SpherePunch", targetPos })
            else
                punchHand = (punchHand == "Left") and "Right" or "Left"
                State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
            end
        end)
        task.wait(POPUP_POST_FIRE_WAIT)
        Movement.undergroundBelow(targetPos, underDepth)
    else
        if skillName == "SpherePunch" then
            State.fireRemote({ "Skill_SpherePunch", targetPos })
        else
            punchHand = (punchHand == "Left") and "Right" or "Left"
            State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
        end
    end
    markSkillUsed(skillName)
    local isBlitz = Config.get("cb_zone_mode") == "Shard Blitz (All Safe)"
    local overgearedFs = zone and zone.bt > 0 and State.getStat("FS") >= (zone.bt * 5)
    if armOneShotGuard and (not isBlitz) and (not overgearedFs) and Config.get("cb_fs_oneshot_guard") == true and mob and mob.model then
        pendingFsOneShot = {
            mobModel = mob.model,
            humanoid = mob.humanoid,
            zoneId = zone and zone.id or nil,
            zoneLabel = zone and zone.label or "",
            mobName = mob.displayName or "Mob",
            firedAt = os.clock(),
            checkAt = os.clock() + FS_ONESHOT_CHECK_SEC,
        }
    end
end

local function tryFireFSProjectiles(targetPos, unlocked, isManual, fs, zone, skipBlocked, mob, isUnderground, maxCount)
    if skipBlocked then
        return 0
    end
    local limit = maxCount or 1
    if limit <= 0 then
        return 0
    end
    local canSphere = isSkillAllowed("SpherePunch", unlocked) and isSkillReady("SpherePunch")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 0.5))
    local canBullet = isSkillAllowed("BulletPunch", unlocked) and isSkillReady("BulletPunch")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 0.5))
    if not canSphere and not canBullet then
        return 0
    end
    if isUnderground and canSphere and canBullet and limit >= 2 then
        local hoverHeight = tonumber(Config.get("cb_hover_height")) or 26
        local popHeight = math.max(16, math.min(24, hoverHeight))
        local underDepth = tonumber(Config.get("cb_underground_depth")) or 16
        local popPos = targetPos + Vector3.new(0, popHeight, 0)
        local flatLook = Vector3.new(targetPos.X, popPos.Y, targetPos.Z)
        local popCf = (flatLook - popPos).Magnitude > 0.1 and CFrame.lookAt(popPos, flatLook) or CFrame.new(popPos)
        Movement.setNoclip(false)
        Movement.tpTo(popCf, { skyPlatform = true })
        task.wait(POPUP_PRE_FIRE_WAIT)
        pcall(function()
            State.fireRemote({ "Skill_SpherePunch", targetPos })
            punchHand = (punchHand == "Left") and "Right" or "Left"
            State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
        end)
        task.wait(POPUP_POST_FIRE_WAIT)
        Movement.undergroundBelow(targetPos, underDepth)
        markSkillUsed("SpherePunch")
        markSkillUsed("BulletPunch")
        local isBlitz = Config.get("cb_zone_mode") == "Shard Blitz (All Safe)"
        local overgearedFs = zone and zone.bt > 0 and fs >= (zone.bt * 5)
        if (not isBlitz) and (not overgearedFs) and Config.get("cb_fs_oneshot_guard") == true and mob and mob.model then
            pendingFsOneShot = {
                mobModel = mob.model,
                humanoid = mob.humanoid,
                zoneId = zone and zone.id or nil,
                zoneLabel = zone and zone.label or "",
                mobName = mob.displayName or "Mob",
                firedAt = os.clock(),
                checkAt = os.clock() + FS_ONESHOT_CHECK_SEC,
            }
        end
        return 2
    end
    local fired = 0
    if canSphere and fired < limit then
        fireFSProjectileWithPopUp("SpherePunch", targetPos, mob, zone, isUnderground, isUnderground)
        fired = fired + 1
    end
    if canBullet and fired < limit then
        fireFSProjectileWithPopUp("BulletPunch", targetPos, mob, zone, isUnderground, isUnderground)
        fired = fired + 1
    end
    return fired
end

local function pickBestClusterPos(mobs, radius)
    if type(mobs) ~= "table" or #mobs == 0 then
        return nil
    end
    local r = tonumber(radius) or 20
    local bestCount = 0
    local bestSum = nil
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
            if count > bestCount then
                bestCount = count
                bestSum = sum
            end
        end
    end
    if bestCount > 0 and bestSum then
        return bestSum / bestCount
    end
    return nil
end

local function bringZoneMobs(zone, mobs)
    if Config.get("cb_bring_mobs") ~= true or type(mobs) ~= "table" or #mobs == 0 then
        return nil
    end
    if type(sethiddenproperty) == "function" and LocalPlayer and (os.clock() - lastSimRadiusAt) >= 2.0 then
        lastSimRadiusAt = os.clock()
        pcall(sethiddenproperty, LocalPlayer, "SimulationRadius", math.huge)
    end
    local clusterPos = Vector3.new(zone.position.X, zone.position.Y, zone.position.Z)
    for _, m in ipairs(mobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            pcall(function()
                m.hrp.CanCollide = false
                m.hrp.AssemblyLinearVelocity = Vector3.zero
                m.hrp.AssemblyAngularVelocity = Vector3.zero
                m.hrp.CFrame = CFrame.new(clusterPos)
            end)
        end
    end
    return clusterPos
end

local function attackMob(mob, zone, clusterPos)
    local unlocked = Registry.getUnlockedSkills()
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local targetPart = mob.hrp
    local targetPos = clusterPos or targetPart.Position
    local isManual = Config.get("cb_skill_mode") == "Manual"
    local posMode = tostring(Config.get("cb_position_mode") or "Underground Hide")
    local isUnderground = posMode == "Underground Hide"
    if isManual and soulAttacking and not isSkillAllowed("SoulAttack", unlocked) then
        endSoulAttack()
    end
    local bringActive = Config.get("cb_bring_mobs") == true
    local hasUndergroundDamage = canUseUndergroundSkillInZone(zone, unlocked, isManual, fs, pp)
    local skipBlocked = isUnderground and hasUndergroundDamage
    local favorFS = (not isManual) and ((fs >= pp * 2) or (fs > 0 and pp <= 0))
    if isUnderground and favorFS and zone.bt > 0 and fs >= zone.bt * 0.5
        and (isSkillAllowed("SpherePunch", unlocked) or isSkillAllowed("BulletPunch", unlocked))
    then
        skipBlocked = false
    end

    local skillsFired = 0

    if (bringActive or clusterPos ~= nil)
        and (not skipBlocked)
        and isSkillAllowed("SpherePunch", unlocked)
        and isSkillReady("SpherePunch")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 0.5))
    then
        fireFSProjectileWithPopUp("SpherePunch", targetPos, mob, zone, isUnderground, isUnderground)
        skillsFired = skillsFired + 1
        if skillsFired >= MAX_SKILLS_PER_TICK then
            return
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("SwordRain", unlocked) and isSkillReady("SwordRain")
        and (isManual or (zone.pp > 0 and pp >= zone.pp * 100))
    then
        State.fireRemote({ "Skill_SwordRain", targetPart })
        markSkillUsed("SwordRain")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("SlamHammer", unlocked) and isSkillReady("SlamHammer")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 100))
    then
        State.fireRemote({ "Skill_SlamHammer", targetPart })
        markSkillUsed("SlamHammer")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("DragonBreath", unlocked) and isSkillReady("DragonBreath")
    then
        State.fireRemote({ "Skill_DragonBreath", targetPart })
        markSkillUsed("DragonBreath")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("QuickSlash", unlocked) and isSkillReady("QuickSlash")
    then
        State.fireRemote({ "Skill_QuickSlash", targetPart })
        markSkillUsed("QuickSlash")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("PoisonBubble", unlocked) and isSkillReady("PoisonBubble")
    then
        State.fireRemote({ "Skill_PoisonBubble", targetPart })
        markSkillUsed("PoisonBubble")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and isSkillAllowed("SpecialSkills", unlocked) then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if skillsFired >= MAX_SKILLS_PER_TICK then
                break
            end
            local cdKey = "Special_" .. tostring(skillId)
            local last = lastSkillAt[cdKey] or 0
            if (os.clock() - last) >= getSkillCooldown("Special") then
                State.fireRemote({ "Skill_Special", skillId, targetPart })
                lastSkillAt[cdKey] = os.clock()
                skillsFired = skillsFired + 1
            end
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK then
        if favorFS then
            skillsFired = skillsFired + tryFireFSProjectiles(targetPos, unlocked, isManual, fs, zone, skipBlocked, mob, isUnderground, MAX_SKILLS_PER_TICK - skillsFired)
            if skillsFired < MAX_SKILLS_PER_TICK and tryFireSoulAttack(mob, unlocked, isManual, pp, zone) then
                skillsFired = skillsFired + 1
            end
        else
            if tryFireSoulAttack(mob, unlocked, isManual, pp, zone) then
                skillsFired = skillsFired + 1
            end
            if skillsFired < MAX_SKILLS_PER_TICK then
                skillsFired = skillsFired + tryFireFSProjectiles(targetPos, unlocked, isManual, fs, zone, skipBlocked, mob, isUnderground, MAX_SKILLS_PER_TICK - skillsFired)
            end
        end
    end

    if skillsFired == 0
        and posMode == "Melee Dip"
        and (not soulAttacking)
        and Config.get("cb_use_punch_fallback") == true
        and isSkillAllowed("Punch", unlocked)
        and isSkillReady("Punch")
    then
        local hrp = State.getHRP()
        if hrp then
            Movement.tpTo(CFrame.new(targetPos + Vector3.new(0, 4, 3)), { skyPlatform = true })
        end
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_Punch", punchHand })
        markSkillUsed("Punch")
    end
end

-- --- Telemetry ---
function CombatService.getHuntIndexTelemetryText()
    local sets = Registry.getHuntIndexStatus()
    local totalSets = #sets
    local completedSets = 0
    for _, s in ipairs(sets) do
        if s.complete then
            completedSets = completedSets + 1
        end
    end

    local enabled = Config.get("cb_hunt_index_enabled") == true
    local targetCfg = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
    local previewEntry = nil
    if targetCfg == "Auto Lowest" then
        for _, s in ipairs(sets) do
            if not s.complete then
                previewEntry = s
                break
            end
        end
    else
        local parsedId = tonumber(string.match(targetCfg, "Zone (%d+)")) or tonumber(targetCfg) or 1
        for _, s in ipairs(sets) do
            if s.id == parsedId then
                previewEntry = s
                break
            end
        end
    end

    local targetStr = "All Complete"
    if previewEntry then
        local stateTag = previewEntry.claimed and "Claimed" or string.format("%d/%d", previewEntry.owned, previewEntry.total)
        targetStr = string.format("Zone %d: %s (%s)", previewEntry.id, previewEntry.name, stateTag)
    elseif totalSets == 0 then
        targetStr = "Waiting for Set_INFO"
    end

    local statusStr = enabled and tostring(huntIndexState.status or "Farming") or "Idle"
    return string.format(
        "<b>Hunt Index:</b> %d/%d Sets | <b>State:</b> %s\n<b>Target:</b> %s",
        completedSets,
        totalSets,
        statusStr,
        targetStr
    )
end

function CombatService.getStrategySummary()
    local unlocked = Registry.getUnlockedSkills() or {}
    local fs = tonumber(State.getStat("FS")) or 0
    local pp = tonumber(State.getStat("PP")) or 0
    local mode = tostring(Config.get("cb_skill_mode") or "Auto Smart")
    local posMode = tostring(Config.get("cb_position_mode") or "Hover Above")
    local priority = "Balanced"
    if mode ~= "Manual" then
        if pp >= fs * 2 then
            priority = "PP Priority"
        elseif fs >= pp * 2 then
            priority = "FS Priority"
        end
    end

    local targetZone = nil
    if Config.get("cb_hunt_index_enabled") == true and activeHuntZoneId ~= nil then
        targetZone = findZoneById(Registry.getMonsterZones(), activeHuntZoneId)
    else
        targetZone = CombatService.selectTargetZone()
    end
    local hasUG = targetZone and canUseUndergroundSkillInZone(targetZone, unlocked, mode == "Manual", fs, pp) or false
    local usePopUp = (posMode == "Underground Hide") and (not hasUG) and canUseFSProjectileInZone(targetZone, unlocked, mode == "Manual", fs)

    local activeNames = {}
    local checks = { "SwordRain", "SlamHammer", "DragonBreath", "QuickSlash", "PoisonBubble", "SoulAttack", "SpherePunch", "BulletPunch" }
    local hasBlockedProjectile = false
    for _, name in ipairs(checks) do
        if isSkillAllowed(name, unlocked) then
            if posMode == "Underground Hide" and (name == "SpherePunch" or name == "BulletPunch") then
                if usePopUp then
                    table.insert(activeNames, name .. "(PopUp)")
                elseif hasUG then
                    table.insert(activeNames, name .. "(Skip:UG)")
                else
                    table.insert(activeNames, name .. "(Skip:UG)")
                    hasBlockedProjectile = true
                end
            else
                table.insert(activeNames, name)
            end
        end
    end
    if isSkillAllowed("SpecialSkills", unlocked) then
        table.insert(activeNames, string.format("Special(%d)", #unlocked.SpecialSkills))
    end

    local skillList = #activeNames > 0 and table.concat(activeNames, ", ") or "Punch only (quest-locked)"
    local summary = string.format("<b>Strategy:</b> %s (%s)\n<b>Active:</b> %s", mode, priority, skillList)
    if posMode == "Underground Hide" and hasBlockedProjectile then
        summary = summary .. '\n<font color="#F59E0B">Warning: Projectile skills blocked underground</font>'
    end
    if Config.get("cb_multi_zone_sweep") == true then
        local primaryZone = nil
        if Config.get("cb_hunt_index_enabled") == true then
            if activeHuntZoneId ~= nil then
                primaryZone = findZoneById(Registry.getMonsterZones(), activeHuntZoneId)
            end
        else
            primaryZone = CombatService.selectTargetZone()
        end
        local minZone = tonumber(Config.get("cb_sweep_min_zone")) or 1
        if primaryZone and minZone >= primaryZone.id then
            summary = summary .. '\n<font color="#F59E0B">' .. "Sweep blocked: Min Zone (" .. tostring(minZone) .. ") >= Primary Zone (" .. tostring(primaryZone.id) .. ") - lower Sweep Min Zone to 1" .. "</font>"
        end
    end
    return summary
end

-- --- Main Step ---
function CombatService.step()
    if not CombatService.hasActiveWork() then
        endSoulAttack()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        pendingFsOneShot = nil
        activeMob = nil
        currentZoneId = nil
        sweepZoneId = nil
        State.setCombatTarget("None")
        return false
    end

    local zone, reason = CombatService.selectTargetZone()
    if reason == "index_train_wait" and zone then
        endSoulAttack()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        pendingFsOneShot = nil
        activeMob = nil
        currentZoneId = nil
        sweepZoneId = nil
        local zName = tostring(zone.monsterName or zone.name or ("Zone " .. tostring(zone.id)))
        State.setCombatTarget("Training for " .. zName)
        State.setDoing("Hunt Index: Training for " .. zName .. " (Zone " .. tostring(zone.id) .. ")", "Train")
        TrainService.step()
        return true
    end

    if not zone then
        endSoulAttack()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        pendingFsOneShot = nil
        activeMob = nil
        currentZoneId = nil
        sweepZoneId = nil
        State.setCombatTarget("None")
        if reason == "low_stats" then
            State.setDoing("Combat: Stats too low for Zone 1", "Combat")
        elseif reason == "index_claiming" then
            State.setDoing("Hunt Index: Claiming set reward", "Combat")
        elseif reason == "index_all_done" then
            State.setDoing("Hunt Index: All sets complete", "Idle")
        elseif reason == "index_switched_train" then
            State.setDoing("Hunt Index: Switched to Auto-Train", "Train")
        elseif reason == "index_stopped" then
            State.setDoing("Hunt Index: Complete (Stopped)", "Idle")
        elseif reason == "index_unsafe_stopped" then
            State.setDoing("Target zone unsafe (Stopped)", "Idle")
        else
            State.setDoing("Combat: No monster zones discovered", "Combat")
        end
        return false
    end

    local mobs = nil
    local primaryMobs = nil
    local isBlitzMode = (reason == "shard_blitz" or reason == "shard_blitz_idle")
    if isBlitzMode then
        sweepZoneId = nil
        if currentZoneId ~= nil and currentZoneId ~= zone.id then
            if canSwitchZone() then
                markZoneSwitched(zone.id)
            else
                local zones = Registry.getMonsterZones()
                local heldZone = findZoneById(zones, currentZoneId)
                if heldZone then
                    zone = heldZone
                end
            end
        end
    elseif Config.get("cb_multi_zone_sweep") == true and reason ~= "quest" and reason ~= "index_farm" then
        local zones = Registry.getMonsterZones()
        primaryMobs = Registry.getLiveMonsters(zone.id)
        if #primaryMobs > 0 then
            if sweepZoneId ~= nil then
                if canSwitchZone() then
                    sweepZoneId = nil
                    markZoneSwitched(zone.id)
                    mobs = primaryMobs
                else
                    local heldZone = findZoneById(zones, sweepZoneId)
                    if heldZone then
                        zone = heldZone
                    end
                end
            end
        else
            local minZone = math.max(1, tonumber(Config.get("cb_sweep_min_zone")) or 1)
            local keepSweep = false
            if sweepZoneId ~= nil then
                local sweepMobs = Registry.getLiveMonsters(sweepZoneId)
                if #sweepMobs > 0 then
                    local sz = findZoneById(zones, sweepZoneId)
                    if sz then
                        zone = sz
                        mobs = sweepMobs
                        keepSweep = true
                    end
                end
            end
            if not keepSweep then
                local bestSweep = nil
                local bestSweepMobs = nil
                for i = #zones, 1, -1 do
                    local z = zones[i]
                    if z.id < zone.id and z.id >= minZone and CombatService.isZoneSafe(z) then
                        local zm = Registry.getLiveMonsters(z.id)
                        if #zm > 0 then
                            bestSweep = z
                            bestSweepMobs = zm
                            break
                        end
                    end
                end
                if bestSweep and canSwitchZone() then
                    sweepZoneId = bestSweep.id
                    markZoneSwitched(bestSweep.id)
                    zone = bestSweep
                    mobs = bestSweepMobs
                elseif not bestSweep then
                    sweepZoneId = nil
                end
            end
        end
    else
        sweepZoneId = nil
    end

    if currentZoneId ~= nil and currentZoneId ~= zone.id then
        endSoulAttack()
        activeMob = nil
    end
    currentZoneId = zone.id

    if activeMob then
        if (not activeMob.model) or (not activeMob.model.Parent) or (not activeMob.humanoid) or activeMob.humanoid.Health <= 0 then
            State.recordKill()
            Watcher.recordAction("KILL", "Defeated " .. tostring(activeMob.displayName))
            endSoulAttack()
            activeMob = nil
        end
    end

    if pendingFsOneShot then
        local pModel = pendingFsOneShot.mobModel
        local pHum = pendingFsOneShot.humanoid
        if (not pModel) or (not pModel.Parent) or (not pHum) or pHum.Health <= 0 then
            pendingFsOneShot = nil
        elseif os.clock() < pendingFsOneShot.checkAt then
            local waitPos = (activeMob and activeMob.hrp and activeMob.hrp.Parent and activeMob.hrp.Position)
                or (zone and zone.position)
            if waitPos then
                positionNearTarget(waitPos)
            end
            return true
        else
            local failMobName = tostring(pendingFsOneShot.mobName or "Mob")
            pendingFsOneShot = nil
            endSoulAttack()
            Movement.setNoclip(false)
            State.isCombatEngaged = false
            activeMob = nil
            setConfigAndSync("cb_enabled", false)
            setConfigAndSync("cb_hunt_index_enabled", false)
            setConfigAndSync("tr_enabled", true)
            Watcher.recordAction("SAFETY", "FS 1-shot failed on " .. failMobName .. " -> Switched to Auto-Train")
            State.setDoing("Safety: FS 1-shot failed -> Switched to Auto-Train", "Train")
            if type(notifier) == "function" then
                pcall(notifier, "SPTS Safety Guard", "FS 1-shot failed on " .. failMobName .. " -> Switched to Auto-Train", 5, "shield-alert")
            end
            return true
        end
    end

    if not activeMob then
        mobs = mobs or Registry.getLiveMonsters(zone.id)
        local hrp = State.getHRP()
        local bestMob = nil
        local bestDist = math.huge
        for _, m in ipairs(mobs) do
            local d = hrp and (m.hrp.Position - hrp.Position).Magnitude or m.distToZone
            if d < bestDist then
                bestDist = d
                bestMob = m
            end
        end
        activeMob = bestMob
    end

    if not activeMob then
        endSoulAttack()
        State.isCombatEngaged = false
        if Config.get("cb_train_during_respawn") == true and Config.get("tr_enabled") == true then
            Movement.setNoclip(false)
            State.setCombatTarget("Respawning (Training)")
            TrainService.step()
            return true
        end
        positionNearTarget(zone.position)
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Waiting for respawn")
        State.setDoing("Combat: Waiting in " .. zone.label, "Combat")
        return true
    end

    State.isCombatEngaged = true
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    if Config.get("cb_hold_dumbbell") == true then
        TrainService.equipBestDumbbellForCombat()
        TrainService.pulseDumbbellLift()
    end

    local liveMobs = mobs or Registry.getLiveMonsters(zone.id)
    local clusterPos = nil
    if Config.get("cb_bring_mobs") == true then
        clusterPos = bringZoneMobs(zone, liveMobs)
    else
        clusterPos = pickBestClusterPos(liveMobs, 20)
    end
    local aimPos = clusterPos or activeMob.hrp.Position
    local _, anchorCf = positionNearTarget(aimPos)
    local liveHp = (activeMob.humanoid and activeMob.humanoid.Health) or activeMob.health or 0
    local liveMaxHp = (activeMob.humanoid and activeMob.humanoid.MaxHealth) or activeMob.maxHealth or 0
    State.setCurrentZone(zone.label)
    State.setCombatTarget(string.format("%s (%s/%s)", activeMob.displayName, State.formatNumber(liveHp), State.formatNumber(liveMaxHp)))
    State.setDoing("Farming " .. activeMob.displayName .. " (" .. zone.label .. ")", "Combat")
    if anchorCf then
        State.setFarmAnchor(anchorCf, "Combat", nil, zone.label)
    end

    attackMob(activeMob, zone, clusterPos)
    return true
end

function CombatService.destroy()
    endSoulAttack()
    Movement.setNoclip(false)
    State.isCombatEngaged = false
    State.isSoulAttacking = false
    pendingFsOneShot = nil
    activeMob = nil
    activeHuntZoneId = nil
    currentZoneId = nil
    sweepZoneId = nil
    toggleSyncFn = nil
    notifier = nil
end

return CombatService
