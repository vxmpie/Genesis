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
    local mult = (type(data) == "table" and data.x2SkillSpeed == true) and 0.5 or 1.0
    local base = {
        SwordRain = 3.5,
        SlamHammer = 3.5,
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

-- --- Quest Mob Requirement Detection ---
function CombatService.getQuestMobZoneId()
    local qInfo = Registry.getQuestInfo()
    local nextNo = State.getStat("MainQuestNo") + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(q) ~= "table" or type(q.Req) ~= "table" then
        return nil
    end
    local data = State.getClientData()
    local mq = data and data.QuestData and data.QuestData.MainQuest or nil
    local zones = Registry.getMonsterZones()

    for reqKey, reqVal in pairs(q.Req) do
        local kLower = string.lower(tostring(reqKey))
        if type(reqVal) == "number" and reqVal > 0
            and kLower ~= "fiststrength"
            and kLower ~= "bodytoughness"
            and kLower ~= "psychicpower"
            and kLower ~= "movementspeed"
            and kLower ~= "jumpforce"
            and kLower ~= "mainquest"
        then
            local cur = (type(mq) == "table" and tonumber(mq[reqKey])) or 0
            if cur < reqVal then
                for _, z in ipairs(zones) do
                    if string.find(string.lower(z.name), kLower, 1, true) then
                        return z.id
                    end
                end
                if #zones > 0 then
                    return zones[1].id
                end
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
        return nil
    end

    if Config.get("cb_quest_override") == true then
        local qZoneId = CombatService.getQuestMobZoneId()
        if qZoneId then
            for _, z in ipairs(zones) do
                if z.id == qZoneId then
                    return z
                end
            end
        end
    end

    if Config.get("cb_zone_mode") == "Manual" then
        local manualId = tonumber(Config.get("cb_manual_zone")) or 1
        for _, z in ipairs(zones) do
            if z.id == manualId then
                return z
            end
        end
        return zones[1]
    end

    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local best = zones[1]
    for i = #zones, 1, -1 do
        local z = zones[i]
        local safePP = (z.pp > 0) and (pp >= z.pp * 10)
        local safeFS = (z.bt > 0) and (fs >= z.bt)
        if safePP or safeFS then
            best = z
            break
        end
    end
    return best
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
        return
    end

    local zone = CombatService.selectTargetZone()
    if not zone then
        State.setDoing("Combat: No monster zones discovered", "Combat")
        return
    end

    TrainService.unequipTrainingLocks()
    local hoverHeight = tonumber(Config.get("cb_hover_height")) or 26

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
        Movement.hoverAbove(zone.position, hoverHeight)
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Waiting for respawn")
        State.setDoing("Combat: Waiting in " .. zone.label, "Combat")
        return
    end

    Movement.hoverAbove(activeMob.hrp.Position, hoverHeight)
    State.setCurrentZone(zone.label)
    State.setCombatTarget(string.format("%s (%s/%s)", activeMob.displayName, State.formatNumber(activeMob.health), State.formatNumber(activeMob.maxHealth)))
    State.setDoing("Farming " .. activeMob.displayName .. " (" .. zone.label .. ")", "Combat")
    State.setFarmAnchor(CFrame.new(zone.position + Vector3.new(0, hoverHeight, 0)), "Combat", nil, zone.label)

    attackMob(activeMob, zone)
end

function CombatService.destroy()
    endSoulAttack()
    activeMob = nil
end

return CombatService
