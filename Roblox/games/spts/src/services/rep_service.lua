-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local STALL_BLACKLIST_SEC = 4.5
local BLACKLIST_DURATION_SEC = 120.0
local MAX_SKILLS_PER_TICK = 3

local STATUS_REP_FALLBACK = {
    innocent = 0,
    protector = 10,
    guardian = 100,
    superhero = 1000,
    hero = 100,
    lawbreaker = -10,
    criminal = -100,
    supervillain = -1000,
    devilish = -5000,
    villain = -100,
}

-- --- Module ---
local RepService = {}

local activeTarget = nil
local engagedUserId = nil
local engagedStartAt = 0
local engagedLastHp = nil
local engagedLastDmgAt = 0
local lastDeathCount = 0
local lastSettingKey = nil
local switchSyncGen = 0
local emptySinceAt = 0
local soulAttacking = false
local punchHand = "Left"
local lastSkillAt = {}
local lastSpecialCastAt = 0
local blacklistUntil = {}
local counter = {
    target = nil,
    expiresAt = 0,
    returnCf = nil,
    reason = nil,
    soulTargetPlr = nil,
    lastSoulRefreshAt = 0,
    killingIntentActive = false,
}

-- --- Helpers ---
local function getSkillCooldown(skillName)
    local mult = State.hasFastSkillSpeed() and 0.5 or 1.0
    local base = {
        SwordRain = 1.05,
        SlamHammer = 1.05,
        DragonBreath = 1.6,
        QuickSlash = 1.2,
        PoisonBubble = 1.8,
        Special = 2.0,
        SoulAttack = 0.52,
        SpherePunch = 0.78,
        BulletPunch = 0.52,
        Punch = 0.52,
        SoulReap = 1.05,
        Hellfire = 1.05,
        KillingIntent = 0.25,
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
    State.isSoulAttacking = false
    if soulAttacking then
        soulAttacking = false
        counter.soulTargetPlr = nil
        counter.lastSoulRefreshAt = 0
        State.fireRemote({ "Skill_SoulAttack_End" })
    end
end

local function endKillingIntent()
    State.isKillingIntentActive = false
    if counter.killingIntentActive then
        counter.killingIntentActive = false
        State.fireRemote({ "Skill_KillingIntent_End" })
    end
end

-- --- Alignment & Target Safety ---
function RepService.getPlayerReputation(plr)
    if not plr then
        return 0
    end
    local okAttr, attr = pcall(function()
        return plr:GetAttribute("Reputation")
    end)
    if okAttr and type(attr) == "number" then
        return attr
    end
    local ls = plr:FindFirstChild("leaderstats")
    local st = ls and ls:FindFirstChild("Status")
    if st then
        local txt = string.lower(tostring(st.Value or ""))
        if STATUS_REP_FALLBACK[txt] ~= nil then
            return STATUS_REP_FALLBACK[txt]
        end
        if string.find(txt, "villain", 1, true) or string.find(txt, "criminal", 1, true) or string.find(txt, "lawbreaker", 1, true) or string.find(txt, "devil", 1, true) then
            return -100
        end
        if string.find(txt, "hero", 1, true) or string.find(txt, "guard", 1, true) or string.find(txt, "protect", 1, true) then
            return 100
        end
    end
    return 0
end

local function isProtectedTarget(plr)
    local char = plr and plr.Character
    if not char then
        return true
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local hrp = char:FindFirstChild("HumanoidRootPart")
    if not hum or not hrp or hum.Health <= 0 then
        return true
    end
    if char:FindFirstChild("SafeZoneShield") or char:FindFirstChildOfClass("ForceField") then
        return true
    end
    local safePart = Registry.getSafeZonePart()
    if safePart and Movement.isInsideBox(hrp.Position, safePart, 1.5) then
        return true
    end
    return false
end

local function getPlayerRealMaxHp(hum)
    if not hum then
        return 100
    end
    local maxHpVal = hum:FindFirstChild("MaxHP", true)
    if maxHpVal and maxHpVal:IsA("ValueBase") then
        local v = tonumber(maxHpVal.Value)
        if v and v > 0 then
            return v
        end
    end
    local raw = tonumber(hum.MaxHealth)
    if raw and raw > 0 then
        return raw
    end
    return 100
end

local function formatTargetHp(hum)
    local hp = hum and tonumber(hum.Health) or 0
    local humMax = (hum and tonumber(hum.MaxHealth) and hum.MaxHealth > 0) and hum.MaxHealth or 1
    local pct = math.clamp(math.floor((hp / humMax) * 100 + 0.5), 0, 100)
    return string.format("%d%% / %s", pct, State.formatNumber(getPlayerRealMaxHp(hum)))
end

local function isSafeToEngage(hum, unlocked)
    if Config.get("rep_safe_only") ~= true then
        return true
    end
    local maxHp = getPlayerRealMaxHp(hum)
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local mult = State.getDamageMultiplier()
    local myFS = State.getStat("FS") * mult
    local myPP = State.getStat("PP") * mult
    if myFS >= (maxHp * safetyMult) then
        return true
    end
    if unlocked.SoulAttack and myPP >= (maxHp * 2.0) then
        return true
    end
    return false
end

local function matchesSide(rep)
    local side = tostring(Config.get("rep_side") or "Villain Farm")
    if side == "Hero Farm" then
        return rep < 0
    end
    if Config.get("rep_include_innocent") == false then
        return rep > 0
    end
    return rep >= 0
end

local function applyDamageSwitches(dmgHeroes, dmgVillains, dmgInnocents)
    switchSyncGen = switchSyncGen + 1
    local myGen = switchSyncGen
    local data = State.getClientData()
    local settings = type(data) == "table" and data.Settings or nil
    local desired = {
        { "DmgHeroes", dmgHeroes == true },
        { "DmgVillains", dmgVillains == true },
        { "DmgInnocents", dmgInnocents == true },
    }
    local pending = {}
    for _, item in ipairs(desired) do
        local key = item[1]
        local val = item[2]
        if type(settings) ~= "table" or settings[key] ~= val then
            table.insert(pending, item)
        end
    end
    if #pending == 0 then
        return
    end
    task.spawn(function()
        for i, item in ipairs(pending) do
            if myGen ~= switchSyncGen then
                return
            end
            State.fireRemote({ "Setting", item[1], item[2] })
            if i < #pending then
                task.wait(0.25)
                if myGen ~= switchSyncGen then
                    return
                end
            end
        end
    end)
end

local function syncDamageFilterSettings()
    local side = tostring(Config.get("rep_side") or "Villain Farm")
    local includeInnocent = Config.get("rep_include_innocent") ~= false
    local key = side .. ":" .. tostring(includeInnocent)
    if lastSettingKey == key then
        return
    end
    lastSettingKey = key
    if side == "Hero Farm" then
        applyDamageSwitches(false, true, false)
        Watcher.recordAction("REP", "Enabled DmgVillains only for Hero Farm")
    elseif includeInnocent then
        applyDamageSwitches(true, false, true)
        Watcher.recordAction("REP", "Villain Farm: targeting Innocents & Heroes")
    else
        applyDamageSwitches(true, false, false)
        Watcher.recordAction("REP", "Villain Farm: targeting Heroes only")
    end
end

local function blacklistPlayer(plr, reason)
    if not plr then
        return
    end
    blacklistUntil[plr.UserId] = os.clock() + BLACKLIST_DURATION_SEC
    Watcher.recordAction("REP", string.format("Blacklisted %s (%s) for %ds", plr.Name, tostring(reason), math.floor(BLACKLIST_DURATION_SEC)))
end

local function clearEngagement()
    endSoulAttack()
    endKillingIntent()
    State.isCombatEngaged = false
    activeTarget = nil
    engagedUserId = nil
    engagedStartAt = 0
    engagedLastHp = nil
    engagedLastDmgAt = 0
    State.setCombatTarget("None")
end

local function endCounter(restorePos)
    endSoulAttack()
    endKillingIntent()
    State.isCounterAttacking = false
    State.isCombatEngaged = false
    State.setCombatTarget("None")
    lastSettingKey = nil
    if activeTarget ~= nil then
        engagedLastDmgAt = os.clock()
    end
    local retCf = counter.returnCf
    counter.target = nil
    counter.expiresAt = 0
    counter.returnCf = nil
    counter.reason = nil
    if Config.get("rep_enabled") ~= true and type(counter.savedSwitches) == "table" then
        applyDamageSwitches(
            counter.savedSwitches.DmgHeroes,
            counter.savedSwitches.DmgVillains,
            counter.savedSwitches.DmgInnocents
        )
    end
    counter.savedSwitches = nil
    if restorePos and retCf and not State.isDead then
        Movement.tpTo(retCf, { skyPlatform = true })
    end
end

function RepService.needsStep()
    return Config.get("rep_enabled") == true
        or counter.target ~= nil
        or State.isCounterAttacking == true
        or activeTarget ~= nil
end

function RepService.engageCounterTarget(attackerPlr, timeoutSec, reason)
    if not attackerPlr or attackerPlr == LocalPlayer or not attackerPlr.Parent then
        return false
    end
    if isProtectedTarget(attackerPlr) or State.isDead then
        return false
    end
    local protectGoodRep = Config.get("surv_counter_protect_good_rep") ~= false
    if protectGoodRep and RepService.getPlayerReputation(attackerPlr) >= 0 then
        return false
    end
    local myHrp = State.getHRP()
    if not counter.returnCf and myHrp then
        counter.returnCf = myHrp.CFrame
    end
    local data = State.getClientData()
    local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    counter.savedSwitches = {
        DmgHeroes = (settings and settings.DmgHeroes ~= nil) and (settings.DmgHeroes == true) or true,
        DmgVillains = (settings and settings.DmgVillains ~= nil) and (settings.DmgVillains == true) or true,
        DmgInnocents = (settings and settings.DmgInnocents ~= nil) and (settings.DmgInnocents == true) or true,
    }
    local dur = math.clamp(tonumber(timeoutSec) or tonumber(Config.get("surv_auto_counter_timeout")) or 6, 3, 12)
    counter.target = attackerPlr
    counter.expiresAt = os.clock() + dur
    counter.reason = tostring(reason or "Attack")
    State.isCounterAttacking = true
    lastSettingKey = "Counter"
    if protectGoodRep then
        applyDamageSwitches(false, true, false)
    else
        applyDamageSwitches(true, true, true)
    end
    Watcher.recordAction("COUNTER", string.format("Auto-Counter %s (%s, %ds)", attackerPlr.Name, counter.reason, math.floor(dur)))
    return true
end

function RepService.hasActiveCounter()
    return counter.target ~= nil and os.clock() < counter.expiresAt
end

local function selectBestTarget(unlocked)
    local myHrp = State.getHRP()
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local prioritizeRevenge = Config.get("rep_prioritize_revenge") == true
    local bestPlr = nil
    local bestScore = math.huge
    local bestIsRevenge = false

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil) and (not skipFriends or not State.isFriendCached(plr, true)) and (not isAlly) then
                local rep = RepService.getPlayerReputation(plr)
                if matchesSide(rep) and not isProtectedTarget(plr) then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    local hrp = char and char:FindFirstChild("HumanoidRootPart")
                    if hum and hrp and isSafeToEngage(hum, unlocked) then
                        local dist = myHrp and (hrp.Position - myHrp.Position).Magnitude or 0
                        local score = getPlayerRealMaxHp(hum) + (dist * 0.25)
                        local isRev = prioritizeRevenge and KillLogService.isRevengeTarget(plr)
                        if (isRev and not bestIsRevenge) or (isRev == bestIsRevenge and score < bestScore) then
                            bestIsRevenge = isRev
                            bestScore = score
                            bestPlr = plr
                        end
                    end
                end
            end
        end
    end
    return bestPlr
end

-- --- PvP Positioning & Attack ---
local function positionForPvP(targetHrp)
    local mode = tostring(Config.get("rep_position_mode") or "Stick Behind")
    if mode == "Hover Above" then
        local height = tonumber(Config.get("cb_hover_height")) or 26
        Movement.hoverAbove(targetHrp.Position, height)
        return
    end
    local behindCf = targetHrp.CFrame * CFrame.new(0, 0, 3.2)
    Movement.setNoclip(false)
    Movement.tpTo(CFrame.new(behindCf.Position, targetHrp.Position), { skyPlatform = true })
end

local function getPvPAimPos(targetHrp)
    local basePos = targetHrp.Position
    local vel = targetHrp.AssemblyLinearVelocity
    if vel then
        local lead = Vector3.new(vel.X, 0, vel.Z) * 0.08
        if lead.Magnitude > 5 then
            lead = lead.Unit * 5
        end
        return basePos + lead
    end
    return basePos
end

local function attackPlayer(targetPlr, targetHrp, unlocked)
    local targetPos = getPvPAimPos(targetHrp)
    local myChar = State.getCharacter()
    local myHrp = State.getHRP()
    local dist = myHrp and (targetHrp.Position - myHrp.Position).Magnitude or 999
    local pp = State.getStat("PP")
    local soulRange = math.min(500, pp / 10000)
    local hasForceField = myChar ~= nil and myChar:FindFirstChildOfClass("ForceField") ~= nil
    if hasForceField then
        return
    end
    local skillsFired = 0

    if unlocked.KillingIntent
        and pp >= 1e8
        and dist <= 30
        and (not hasForceField)
        and myChar
        and myChar:FindFirstChild("KillingIntentPart") == nil
        and isSkillReady("KillingIntent")
    then
        State.fireRemote({ "Skill_KillingIntent_Start" })
        counter.killingIntentActive = true
        State.isKillingIntentActive = true
        markSkillUsed("KillingIntent")
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.SwordRain and isSkillReady("SwordRain") then
        State.fireRemote({ "Skill_SwordRain", targetPlr })
        markSkillUsed("SwordRain")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.SlamHammer and isSkillReady("SlamHammer") then
        State.fireRemote({ "Skill_SlamHammer", targetPlr })
        markSkillUsed("SlamHammer")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.SoulReap and isSkillReady("SoulReap") then
        State.fireRemote({ "Skill_SoulReap", targetPlr })
        markSkillUsed("SoulReap")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.Hellfire and isSkillReady("Hellfire") then
        State.fireRemote({ "Skill_Hellfire", targetPlr })
        markSkillUsed("Hellfire")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.DragonBreath and isSkillReady("DragonBreath") then
        State.fireRemote({ "Skill_DragonBreath", targetPlr })
        markSkillUsed("DragonBreath")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.QuickSlash and isSkillReady("QuickSlash") then
        State.fireRemote({ "Skill_QuickSlash", targetPlr })
        markSkillUsed("QuickSlash")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.PoisonBubble and isSkillReady("PoisonBubble") then
        State.fireRemote({ "Skill_PoisonBubble", targetPlr })
        markSkillUsed("PoisonBubble")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and type(unlocked.SpecialSkills) == "table" then
        local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if skillsFired >= MAX_SKILLS_PER_TICK then
                break
            end
            local nowSpecial = os.clock()
            if (nowSpecial - lastSpecialCastAt) < 0.35 then
                break
            end
            local meta = Registry.getSpecialSkillMeta(skillId)
            local cdKey = meta.cdKey or ("Special_" .. tostring(skillId))
            local cdSec = (meta.cooldown or Registry.getSpecialSkillCooldown(skillId)) * speedMult
            if (nowSpecial - (lastSkillAt[cdKey] or 0)) >= cdSec then
                local targetArg = (meta.aimPoint == true) and targetPos or targetPlr
                State.fireRemote({ "Skill_Special", skillId, targetArg })
                lastSkillAt[cdKey] = nowSpecial
                lastSpecialCastAt = nowSpecial
                skillsFired = skillsFired + 1
            end
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and unlocked.SoulAttack
        and (not hasForceField)
        and soulRange >= 15
        and dist <= soulRange
        and isSkillReady("SoulAttack")
    then
        local now = os.clock()
        if (not soulAttacking) or counter.soulTargetPlr ~= targetPlr or (now - counter.lastSoulRefreshAt) >= 4.0 then
            State.fireRemote({ "Skill_SoulAttack_Start", targetPlr })
            soulAttacking = true
            State.isSoulAttacking = true
            counter.soulTargetPlr = targetPlr
            counter.lastSoulRefreshAt = now
            markSkillUsed("SoulAttack")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.SpherePunch and isSkillReady("SpherePunch") then
        State.lastSelfProjectileAt = os.clock()
        State.fireRemote({ "Skill_SpherePunch", targetPos })
        markSkillUsed("SpherePunch")
        skillsFired = skillsFired + 1
    end

    if skillsFired < MAX_SKILLS_PER_TICK and unlocked.BulletPunch and isSkillReady("BulletPunch") then
        State.lastSelfProjectileAt = os.clock()
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
        markSkillUsed("BulletPunch")
        skillsFired = skillsFired + 1
    end

    local isHoverStance = tostring(Config.get("rep_position_mode") or "Auto") == "Hover Above"
        or State.combatStance == "Hover Above"
    if skillsFired < MAX_SKILLS_PER_TICK
        and unlocked.Punch
        and (not isHoverStance)
        and (not soulAttacking)
        and (not State.isSoulAttacking)
        and isSkillReady("Punch")
    then
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_Punch", punchHand })
        markSkillUsed("Punch")
    end
end

-- --- Telemetry & Diagnostics ---
function RepService.getServerSummary()
    local unlocked = Registry.getUnlockedSkills()
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local heroes, innocents, villains, valid = 0, 0, 0, 0
    local blacklisted = 0

    for _, untilAt in pairs(blacklistUntil) do
        if untilAt > now then
            blacklisted = blacklisted + 1
        end
    end

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local rep = RepService.getPlayerReputation(plr)
            if rep > 0 then
                heroes = heroes + 1
            elseif rep < 0 then
                villains = villains + 1
            else
                innocents = innocents + 1
            end
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil) and (not skipFriends or not State.isFriendCached(plr, true)) and not isAlly then
                if matchesSide(rep) and not isProtectedTarget(plr) then
                    local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
                    if hum and isSafeToEngage(hum, unlocked) then
                        valid = valid + 1
                    end
                end
            end
        end
    end

    return {
        heroes = heroes,
        innocents = innocents,
        villains = villains,
        validTargets = valid,
        blacklisted = blacklisted,
        activeTarget = activeTarget and activeTarget.Name or "None",
    }
end

function RepService.getTelemetryText()
    local rep = State.getStat("Reputation")
    local status = tostring(State.getStat("Status") or "Innocent")
    local s = RepService.getServerSummary()
    return string.format(
        "Rep: %s (%s) | Session Kills: %d\nServer: %d Hero / %d Inno / %d Villain | Valid: %d | Target: %s",
        State.formatNumber(rep),
        status,
        State.repKills or 0,
        s.heroes,
        s.innocents,
        s.villains,
        s.validTargets,
        s.activeTarget
    )
end

-- --- Main Step ---
function RepService.step()
    local unlocked = Registry.getUnlockedSkills()
    local now = os.clock()

    if counter.target ~= nil then
        local cTarget = counter.target
        local cChar = cTarget.Character
        local cHum = cChar and cChar:FindFirstChildOfClass("Humanoid")
        local cHrp = cChar and cChar:FindFirstChild("HumanoidRootPart")
        if State.isDead or now >= counter.expiresAt then
            endCounter(true)
            return false
        elseif State.getHpPercent() <= 30 then
            endCounter(false)
            if Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)" then
                Movement.tpToSkyPerch()
            else
                Movement.tpToSafeZone()
            end
            return true
        elseif (not cTarget.Parent) or (not cChar) or (not cHum) or cHum.Health <= 0 then
            if cHum and cHum.Health <= 0 then
                State.counterKills = (State.counterKills or 0) + 1
                Watcher.recordAction("COUNTER", "Eliminated PKer " .. cTarget.Name)
            end
            endCounter(true)
            return false
        elseif isProtectedTarget(cTarget) or not cHrp then
            endCounter(true)
            return false
        end

        State.isCombatEngaged = true
        State.isCounterAttacking = true
        TrainService.unequipTrainingLocks()
        TrainService.unequipChainIfNeeded()
        TrainService.unequipDumbbellIfNeeded(false)
        positionForPvP(cHrp)
        State.setCombatTarget(string.format("[COUNTER] %s (%s)", cTarget.Name, formatTargetHp(cHum)))
        State.setDoing("Counter-Attack: " .. cTarget.Name, "Counter")
        attackPlayer(cTarget, cHrp, unlocked)
        return true
    end

    if Config.get("rep_enabled") ~= true then
        if activeTarget or soulAttacking or counter.killingIntentActive then
            clearEngagement()
        end
        emptySinceAt = 0
        return false
    end

    syncDamageFilterSettings()

    if State.deaths > lastDeathCount then
        lastDeathCount = State.deaths
        if activeTarget then
            blacklistPlayer(activeTarget, "killed us")
            clearEngagement()
        end
    end

    if activeTarget then
        local char = activeTarget.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if (not activeTarget.Parent) or (not char) or (not hum) or hum.Health <= 0 then
            if hum and hum.Health <= 0 then
                State.recordRepKill()
                Watcher.recordAction("REP", "Eliminated " .. activeTarget.Name)
            end
            clearEngagement()
        elseif isProtectedTarget(activeTarget) or not matchesSide(RepService.getPlayerReputation(activeTarget)) then
            clearEngagement()
        else
            if engagedLastHp == nil or hum.Health < (engagedLastHp - 0.5) then
                engagedLastHp = hum.Health
                engagedLastDmgAt = now
            elseif (now - engagedLastDmgAt) >= STALL_BLACKLIST_SEC then
                blacklistPlayer(activeTarget, "no damage > 4.5s")
                clearEngagement()
            end
        end
    end

    if not activeTarget then
        local nextPlr = selectBestTarget(unlocked)
        if nextPlr then
            activeTarget = nextPlr
            engagedUserId = nextPlr.UserId
            engagedStartAt = now
            engagedLastDmgAt = now
            local hum = nextPlr.Character and nextPlr.Character:FindFirstChildOfClass("Humanoid")
            engagedLastHp = hum and hum.Health or nil
            emptySinceAt = 0
        else
            if emptySinceAt == 0 then
                emptySinceAt = now
            end
            local hopCd = tonumber(Config.get("rep_hop_cooldown")) or 45
            if Config.get("rep_hop_when_empty") == true and (now - emptySinceAt) >= hopCd then
                emptySinceAt = now
                TrainService.triggerServerHop("Rep Hunter: no targets")
                return true
            end
            if Config.get("rep_train_when_empty") == true then
                return false
            end
            State.setDoing("Rep Hunter: Waiting for targets", "Rep")
            return true
        end
    end

    local targetChar = activeTarget.Character
    local targetHrp = targetChar and targetChar:FindFirstChild("HumanoidRootPart")
    local targetHum = targetChar and targetChar:FindFirstChildOfClass("Humanoid")
    if not targetHrp or not targetHum then
        clearEngagement()
        return false
    end

    State.isCombatEngaged = true
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    TrainService.unequipDumbbellIfNeeded(false)
    positionForPvP(targetHrp)
    State.setCombatTarget(string.format("[PvP] %s (%s)", activeTarget.Name, formatTargetHp(targetHum)))
    State.setDoing("Rep Hunter: " .. activeTarget.Name, "Rep")
    attackPlayer(activeTarget, targetHrp, unlocked)
    return true
end

function RepService.destroy()
    switchSyncGen = switchSyncGen + 1
    endCounter(false)
    clearEngagement()
    lastSettingKey = nil
    emptySinceAt = 0
    blacklistUntil = {}
end

return RepService
