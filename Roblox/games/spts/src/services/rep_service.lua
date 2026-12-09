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
local emptySinceAt = 0
local soulAttacking = false
local punchHand = "Left"
local lastSkillAt = {}
local blacklistUntil = {}
local friendCache = {}
local friendPending = {}

-- --- Helpers ---
local function isFriendCached(plr)
    if not plr or not LocalPlayer then
        return false
    end
    local uid = plr.UserId
    if friendCache[uid] ~= nil then
        return friendCache[uid]
    end
    if not friendPending[uid] then
        friendPending[uid] = true
        task.spawn(function()
            local ok, res = pcall(function()
                return LocalPlayer:IsFriendsWith(uid)
            end)
            friendCache[uid] = (ok and res == true) or false
            friendPending[uid] = nil
        end)
    end
    return false
end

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

local function isSafeToEngage(hum, unlocked)
    if Config.get("rep_safe_only") ~= true then
        return true
    end
    local maxHp = tonumber(hum.MaxHealth) or 100
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local myFS = State.getStat("FS")
    local myPP = State.getStat("PP")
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

local function syncDamageFilterSettings()
    local side = tostring(Config.get("rep_side") or "Villain Farm")
    local includeInnocent = Config.get("rep_include_innocent") ~= false
    local key = side .. ":" .. tostring(includeInnocent)
    if lastSettingKey == key then
        return
    end
    lastSettingKey = key
    if side == "Hero Farm" then
        State.fireRemote({ "Setting", "OnlyDmgVillain", true })
        State.fireRemote({ "Setting", "OnlyDmgHero", false })
        Watcher.recordAction("REP", "Enabled OnlyDmgVillain protection for Hero Farm")
    else
        State.fireRemote({ "Setting", "OnlyDmgVillain", false })
        State.fireRemote({ "Setting", "OnlyDmgHero", not includeInnocent })
        Watcher.recordAction("REP", includeInnocent and "Villain Farm: targeting Innocents & Heroes" or "Villain Farm: targeting Heroes only")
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
    activeTarget = nil
    engagedUserId = nil
    engagedStartAt = 0
    engagedLastHp = nil
    engagedLastDmgAt = 0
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
            if (not blUntil or now >= blUntil) and (not skipFriends or not isFriendCached(plr)) and (not isAlly) then
                local rep = RepService.getPlayerReputation(plr)
                if matchesSide(rep) and not isProtectedTarget(plr) then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    local hrp = char and char:FindFirstChild("HumanoidRootPart")
                    if hum and hrp and isSafeToEngage(hum, unlocked) then
                        local dist = myHrp and (hrp.Position - myHrp.Position).Magnitude or 0
                        local score = hum.MaxHealth + (dist * 0.25)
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
    Movement.tpTo(CFrame.new(behindCf.Position, targetHrp.Position), { skyPlatform = true })
end

local function attackPlayer(targetPlr, targetHrp, unlocked)
    local targetPos = targetHrp.Position
    local myHrp = State.getHRP()
    local dist = myHrp and (targetPos - myHrp.Position).Magnitude or 999
    local pp = State.getStat("PP")
    local soulRange = math.min(500, pp / 10000)

    if unlocked.SwordRain and isSkillReady("SwordRain") then
        State.fireRemote({ "Skill_SwordRain", targetPlr })
        markSkillUsed("SwordRain")
        return
    end

    if unlocked.SlamHammer and isSkillReady("SlamHammer") then
        State.fireRemote({ "Skill_SlamHammer", targetPlr })
        markSkillUsed("SlamHammer")
        return
    end

    if unlocked.DragonBreath and isSkillReady("DragonBreath") then
        State.fireRemote({ "Skill_DragonBreath", targetPlr })
        markSkillUsed("DragonBreath")
        return
    end

    if unlocked.QuickSlash and isSkillReady("QuickSlash") then
        State.fireRemote({ "Skill_QuickSlash", targetPlr })
        markSkillUsed("QuickSlash")
        return
    end

    if unlocked.PoisonBubble and isSkillReady("PoisonBubble") then
        State.fireRemote({ "Skill_PoisonBubble", targetPlr })
        markSkillUsed("PoisonBubble")
        return
    end

    if type(unlocked.SpecialSkills) == "table" then
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            local cdKey = "Special_" .. tostring(skillId)
            if (os.clock() - (lastSkillAt[cdKey] or 0)) >= getSkillCooldown("Special") then
                State.fireRemote({ "Skill_Special", skillId, targetPlr })
                lastSkillAt[cdKey] = os.clock()
                return
            end
        end
    end

    if unlocked.SoulAttack and soulRange >= 15 and dist <= soulRange and isSkillReady("SoulAttack") then
        State.fireRemote({ "Skill_SoulAttack_Start", targetPlr })
        soulAttacking = true
        markSkillUsed("SoulAttack")
        return
    end

    if unlocked.SpherePunch and isSkillReady("SpherePunch") then
        State.fireRemote({ "Skill_SpherePunch", targetPos })
        markSkillUsed("SpherePunch")
        return
    end

    if unlocked.BulletPunch and isSkillReady("BulletPunch") then
        punchHand = (punchHand == "Left") and "Right" or "Left"
        State.fireRemote({ "Skill_BulletPunch", punchHand, targetPos })
        markSkillUsed("BulletPunch")
        return
    end

    if unlocked.Punch and isSkillReady("Punch") then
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
            if (not blUntil or now >= blUntil) and (not skipFriends or not isFriendCached(plr)) then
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
    if Config.get("rep_enabled") ~= true then
        if activeTarget or soulAttacking then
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

    local unlocked = Registry.getUnlockedSkills()
    local now = os.clock()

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

    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    positionForPvP(targetHrp)
    State.setCombatTarget(string.format("[PvP] %s (%s/%s)", activeTarget.Name, State.formatNumber(targetHum.Health), State.formatNumber(targetHum.MaxHealth)))
    State.setDoing("Rep Hunter: " .. activeTarget.Name, "Rep")
    attackPlayer(activeTarget, targetHrp, unlocked)
    return true
end

function RepService.destroy()
    clearEngagement()
    lastSettingKey = nil
    emptySinceAt = 0
    blacklistUntil = {}
    friendCache = {}
    friendPending = {}
end

return RepService
