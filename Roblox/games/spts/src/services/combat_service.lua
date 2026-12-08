-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")

-- --- Module ---
local CombatService = {}

local activeMob = nil
local soulAttacking = false
local punchHand = "Left"
local lastSkillAt = {}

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

local function endSoulAttack()
    if soulAttacking then
        soulAttacking = false
        State.fireRemote({ "Skill_SoulAttack_End" })
    end
end

local function positionNearTarget(pos)
    local mode = tostring(Config.get("cb_position_mode") or "Hover Above")
    if mode == "Underground Hide" then
        local depth = tonumber(Config.get("cb_underground_depth")) or 16
        return Movement.undergroundBelow(pos, depth), CFrame.new(pos - Vector3.new(0, depth, 0))
    elseif mode == "Melee Dip" then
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

function CombatService.hasActiveWork()
    if Config.get("cb_enabled") == true then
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

-- --- Zone Selection ---
function CombatService.selectTargetZone()
    local zones = Registry.getMonsterZones()
    if #zones == 0 then
        return nil, "no_zones"
    end

    if Config.get("cb_quest_override") == true then
        local qZoneId = CombatService.getQuestMobZoneId()
        if qZoneId then
            for _, z in ipairs(zones) do
                if z.id == qZoneId then
                    return z, "quest"
                end
            end
        end
    end

    if Config.get("cb_zone_mode") == "Manual" then
        local manualId = tonumber(Config.get("cb_manual_zone")) or 1
        for _, z in ipairs(zones) do
            if z.id == manualId then
                return z, "manual"
            end
        end
        return zones[1], "manual_fallback"
    end

    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local unlocked = Registry.getUnlockedSkills()
    local best = nil
    for i = #zones, 1, -1 do
        local z = zones[i]
        local safePP = unlocked.SoulAttack and (z.pp > 0) and (pp >= z.pp * 10)
        local safeFS = (z.bt > 0) and (fs >= z.bt)
        if safePP or safeFS then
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
    if not unlocked[skillName] then
        return false
    end
    if Config.get("cb_skill_mode") == "Manual" then
        local map = Config.get("cb_manual_skills")
        return type(map) == "table" and map[skillName] == true
    end
    return true
end

local function attackMob(mob, zone)
    local unlocked = Registry.getUnlockedSkills()
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local targetPart = mob.hrp
    local targetPos = targetPart.Position
    local isManual = Config.get("cb_skill_mode") == "Manual"

    if isSkillAllowed("SwordRain", unlocked) and isSkillReady("SwordRain")
        and (isManual or (zone.pp > 0 and pp >= zone.pp * 100))
    then
        State.fireRemote({ "Skill_SwordRain", targetPart })
        markSkillUsed("SwordRain")
        return
    end

    if isSkillAllowed("SlamHammer", unlocked) and isSkillReady("SlamHammer")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 100))
    then
        State.fireRemote({ "Skill_SlamHammer", targetPart })
        markSkillUsed("SlamHammer")
        return
    end

    if isSkillAllowed("DragonBreath", unlocked) and isSkillReady("DragonBreath") then
        State.fireRemote({ "Skill_DragonBreath", targetPart })
        markSkillUsed("DragonBreath")
        return
    end

    if isSkillAllowed("QuickSlash", unlocked) and isSkillReady("QuickSlash") then
        State.fireRemote({ "Skill_QuickSlash", targetPart })
        markSkillUsed("QuickSlash")
        return
    end

    if isSkillAllowed("PoisonBubble", unlocked) and isSkillReady("PoisonBubble") then
        State.fireRemote({ "Skill_PoisonBubble", targetPart })
        markSkillUsed("PoisonBubble")
        return
    end

    if type(unlocked.SpecialSkills) == "table" then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            local cdKey = "Special_" .. tostring(skillId)
            local last = lastSkillAt[cdKey] or 0
            if (os.clock() - last) >= getSkillCooldown("Special") then
                State.fireRemote({ "Skill_Special", skillId, targetPart })
                lastSkillAt[cdKey] = os.clock()
                return
            end
        end
    end

    if isSkillAllowed("SoulAttack", unlocked) and isSkillReady("SoulAttack")
        and (isManual or (zone.pp > 0 and pp >= zone.pp * 10))
    then
        State.fireRemote({ "Skill_SoulAttack_NPC", targetPart })
        soulAttacking = true
        markSkillUsed("SoulAttack")
        return
    end

    if isSkillAllowed("SpherePunch", unlocked) and isSkillReady("SpherePunch")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 0.5))
    then
        State.fireRemote({ "Skill_SpherePunch", targetPos })
        markSkillUsed("SpherePunch")
        return
    end

    if isSkillAllowed("BulletPunch", unlocked) and isSkillReady("BulletPunch")
        and (isManual or (zone.bt > 0 and fs >= zone.bt * 0.5))
    then
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
        markSkillUsed("BulletPunch")
        return
    end

    if Config.get("cb_use_punch_fallback") == true and isSkillAllowed("Punch", unlocked) and isSkillReady("Punch") then
        local hrp = State.getHRP()
        if hrp then
            Movement.tpTo(CFrame.new(targetPos + Vector3.new(0, 4, 3)), { skyPlatform = true })
        end
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_Punch", punchHand })
        markSkillUsed("Punch")
    end
end

-- --- Main Step ---
function CombatService.step()
    if not CombatService.hasActiveWork() then
        endSoulAttack()
        activeMob = nil
        State.setCombatTarget("None")
        return false
    end

    local zone, reason = CombatService.selectTargetZone()
    if not zone then
        endSoulAttack()
        activeMob = nil
        State.setCombatTarget("None")
        if reason == "low_stats" then
            State.setDoing("Combat: Stats too low for Zone 1", "Combat")
        else
            State.setDoing("Combat: No monster zones discovered", "Combat")
        end
        return false
    end

    if activeMob then
        if (not activeMob.model) or (not activeMob.model.Parent) or (not activeMob.humanoid) or activeMob.humanoid.Health <= 0 then
            State.recordKill()
            Watcher.recordAction("KILL", "Defeated " .. tostring(activeMob.displayName))
            endSoulAttack()
            activeMob = nil
        end
    end

    if not activeMob then
        local mobs = Registry.getLiveMonsters(zone.id)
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
        if Config.get("cb_train_during_respawn") == true and Config.get("tr_enabled") == true then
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

    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    local _, anchorCf = positionNearTarget(activeMob.hrp.Position)
    State.setCurrentZone(zone.label)
    State.setCombatTarget(string.format("%s (%s/%s)", activeMob.displayName, State.formatNumber(activeMob.health), State.formatNumber(activeMob.maxHealth)))
    State.setDoing("Farming " .. activeMob.displayName .. " (" .. zone.label .. ")", "Combat")
    if anchorCf then
        State.setFarmAnchor(anchorCf, "Combat", nil, zone.label)
    end

    attackMob(activeMob, zone)
    return true
end

function CombatService.destroy()
    endSoulAttack()
    activeMob = nil
end

return CombatService
