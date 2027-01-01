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
local MAX_REMOTES_PER_SEC = 12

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
local switchSyncReady = true
local emptySinceAt = 0
local soulAttacking = false
local punchHand = "Left"
local lastSkillAt = {}
local lastSpecialCastAt = 0
local blacklistUntil = {}
local repKillCd = {
    path = "GenesisHub/cache/rep_kill_cooldowns.json",
    ttl = 86400,
    loaded = false,
    map = {},
}
local function loadRepKillCooldowns()
    if repKillCd.loaded then
        return
    end
    repKillCd.loaded = true
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return
    end
    pcall(function()
        local okEx, exists = pcall(isfile, repKillCd.path)
        if not okEx or not exists then
            return
        end
        local okRd, raw = pcall(readfile, repKillCd.path)
        if not okRd or type(raw) ~= "string" or #raw == 0 then
            return
        end
        local decoded = game:GetService("HttpService"):JSONDecode(raw)
        if type(decoded) == "table" then
            local nowSec = os.time()
            for uid, exp in pairs(decoded) do
                local expNum = tonumber(exp)
                if expNum and expNum > nowSec then
                    repKillCd.map[tostring(uid)] = expNum
                end
            end
        end
    end)
end
local function isOnRepKillCooldown(userId)
    loadRepKillCooldowns()
    local key = tostring(userId or "")
    local exp = tonumber(repKillCd.map[key])
    if not exp then
        return false
    end
    if os.time() >= exp then
        repKillCd.map[key] = nil
        return false
    end
    return true
end
local function recordRepKillCooldown(userId)
    loadRepKillCooldowns()
    local nowSec = os.time()
    local clean = {}
    for uid, exp in pairs(repKillCd.map) do
        local expNum = tonumber(exp)
        if expNum and expNum > nowSec then
            clean[tostring(uid)] = expNum
        end
    end
    clean[tostring(userId or "")] = nowSec + repKillCd.ttl
    repKillCd.map = clean
    if type(writefile) ~= "function" then
        return
    end
    task.spawn(function()
        pcall(function()
            if type(makefolder) == "function" then
                if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                    makefolder("GenesisHub")
                end
                if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                    makefolder("GenesisHub/cache")
                end
            end
            writefile(repKillCd.path, game:GetService("HttpService"):JSONEncode(clean))
        end)
    end)
end
local pvpNetState = {
    remoteHistory = {},
    specialCdUntil = {},
    lastSpecialKey = nil,
    boundRemote = nil,
    remoteConn = nil,
}
local counter = {
    target = nil,
    expiresAt = 0,
    returnCf = nil,
    reason = nil,
    soulTargetPlr = nil,
    lastSoulRefreshAt = 0,
    killingIntentActive = false,
}
local heroOppState = {
    active = false,
    target = nil,
    startedAt = 0,
    lastScanAt = 0,
    cooldownUntil = 0,
    returnCf = nil,
    savedSwitches = nil,
    hasCandidate = false,
    nemesisLastScanAt = 0,
    nemesisCooldownUntil = 0,
    nemesisHasCandidate = false,
    strikeSentAt = 0,
    strikeStartHp = 0,
    attackMode = "FS_FAST",
}
local assassinState = {
    tankCachePath = "GenesisHub/cache/pvp_tank_cache.json",
    tankCacheTtlSec = 1800,
    tankCacheLoaded = false,
    tankCache = {},
    activeTier = "IDLE",
    activeAttackMode = "NONE",
    lastTargetName = "None",
    strikeCount = 0,
    strikeSentAt = 0,
    strikeStartHp = 0,
    strikeStartMaxHp = 100,
    lastQuickRecloakAt = 0,
    pendingEscape = false,
    escapeReason = nil,
    wasRepEnabled = false,
    stats = {
        oneShotKills = 0,
        burstKills = 0,
        abortedTanks = 0,
        ghostEscapes = 0,
        emptyHops = 0,
        dodgeAborts = 0,
    },
}

assassinState.loadTankCache = function()
    if assassinState.tankCacheLoaded == true then
        return
    end
    assassinState.tankCacheLoaded = true
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return
    end
    pcall(function()
        local okEx, exists = pcall(isfile, assassinState.tankCachePath)
        if not okEx or not exists then
            return
        end
        local okRd, raw = pcall(readfile, assassinState.tankCachePath)
        if not okRd or type(raw) ~= "string" or #raw == 0 then
            return
        end
        local decoded = game:GetService("HttpService"):JSONDecode(raw)
        if type(decoded) == "table" then
            local nowSec = os.time()
            for uid, exp in pairs(decoded) do
                local expNum = tonumber(exp)
                if expNum and expNum > nowSec then
                    assassinState.tankCache[tostring(uid)] = expNum
                end
            end
        end
    end)
end

assassinState.isOnTankCache = function(userId)
    assassinState.loadTankCache()
    local key = tostring(userId or "")
    local exp = tonumber(assassinState.tankCache[key])
    if not exp then
        return false
    end
    if os.time() >= exp then
        assassinState.tankCache[key] = nil
        return false
    end
    return true
end

assassinState.recordTankCache = function(userId, _reason)
    assassinState.loadTankCache()
    local nowSec = os.time()
    local clean = {}
    for uid, exp in pairs(assassinState.tankCache) do
        local expNum = tonumber(exp)
        if expNum and expNum > nowSec then
            clean[tostring(uid)] = expNum
        end
    end
    clean[tostring(userId or "")] = nowSec + assassinState.tankCacheTtlSec
    assassinState.tankCache = clean
    if type(writefile) ~= "function" then
        return
    end
    task.spawn(function()
        pcall(function()
            if type(makefolder) == "function" then
                if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
                    makefolder("GenesisHub")
                end
                if type(isfolder) ~= "function" or not isfolder("GenesisHub/cache") then
                    makefolder("GenesisHub/cache")
                end
            end
            writefile(assassinState.tankCachePath, game:GetService("HttpService"):JSONEncode(clean))
        end)
    end)
end

assassinState.getTankCacheCount = function()
    assassinState.loadTankCache()
    local nowSec = os.time()
    local count = 0
    for _, exp in pairs(assassinState.tankCache) do
        if (tonumber(exp) or 0) > nowSec then
            count = count + 1
        end
    end
    return count
end

assassinState.hasApexBystander = function(targetPlr, targetPos, radius)
    if Config.get("rep_apex_bystander_veto") == false or typeof(targetPos) ~= "Vector3" then
        return false, nil
    end
    local rad = tonumber(radius) or tonumber(Config.get("rep_bystander_radius")) or 300
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local rawPP = tonumber(State.getStat("PP")) or 0
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    for _, other in ipairs(Players:GetPlayers()) do
        if other ~= LocalPlayer and other ~= targetPlr then
            local skipO = (skipFriends and State.isFriendCached(other, false))
                or (skipAllies and KillLogService.isAllySquadMember(other))
            if not skipO then
                local oChar = other.Character
                local oHum = oChar and oChar:FindFirstChildOfClass("Humanoid")
                local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                local oSafe = oChar ~= nil and (oChar:FindFirstChild("SafeZoneShield") ~= nil or oChar:FindFirstChildOfClass("ForceField") ~= nil)
                if oChar and oHum and oHrp and oHum.Health > 0 and (not oSafe) and (oHrp.Position - targetPos).Magnitude <= rad then
                    local oRatio = State.getPlayerPowerRatio(other)
                    local oInvis = tonumber(other:GetAttribute("SPTS_Invisible")) or 0
                    local oLb = State.getPlayerLeaderboardTag(other)
                    local oMaxHp = State.getPlayerRealMaxHp(oHum)
                    if (oRatio ~= nil and oRatio >= 1.25)
                        or (rawPP > 0 and oInvis >= (rawPP * 10))
                        or (oLb ~= nil and (tonumber(oLb.place) or 9999) <= 100)
                        or (myMaxHp > 0 and oMaxHp >= (myMaxHp * 0.85))
                    then
                        return true, other
                    end
                end
            end
        end
    end
    return false, nil
end

-- --- Helpers ---
local function isSkillReady(skillName)
    local last = lastSkillAt[skillName] or 0
    return (os.clock() - last) >= Registry.getSkillCooldown(skillName)
end

local function markSkillUsed(skillName)
    lastSkillAt[skillName] = os.clock()
end

local function consumeRemoteBudget()
    local now = os.clock()
    local hist = pvpNetState.remoteHistory
    for i = #hist, 1, -1 do
        if (now - hist[i]) >= 1.0 then
            table.remove(hist, i)
        end
    end
    if #hist >= MAX_REMOTES_PER_SEC then
        return false
    end
    table.insert(hist, now)
    return true
end

local function firePvpRemote(payload, markProjectile)
    if not consumeRemoteBudget() then
        return false
    end
    local now = os.clock()
    State.lastLocalSkillCastAt = now
    if markProjectile then
        State.lastSelfProjectileAt = now
    end
    return State.fireRemote(payload)
end

local function ensureSpecialRemoteBound()
    local remote = State.getRemote()
    if not remote or not remote:IsA("RemoteEvent") then
        return
    end
    if pvpNetState.boundRemote == remote and pvpNetState.remoteConn then
        return
    end
    if pvpNetState.remoteConn then
        pcall(function()
            pvpNetState.remoteConn:Disconnect()
        end)
        pvpNetState.remoteConn = nil
    end
    pvpNetState.boundRemote = remote
    local ok, conn = pcall(function()
        return remote.OnClientEvent:Connect(function(arg1, arg2, arg3, arg4)
            local p1, p3, p4 = arg1, arg3, arg4
            if type(arg1) == "table" then
                p1, p3, p4 = arg1[1], arg1[3], arg1[4]
            end
            if p1 == "SpecialCastOk" then
                local cdKey = tostring(p3 or "SpecialSkillAt")
                local cdSec = tonumber(p4) or 0
                if cdSec > 0 then
                    pvpNetState.specialCdUntil[cdKey] = os.clock() + cdSec + 0.04
                end
            elseif p1 == "SpecialCooldownWarn" then
                local warnKey = pvpNetState.lastSpecialKey
                if warnKey then
                    local cur = pvpNetState.specialCdUntil[warnKey] or os.clock()
                    pvpNetState.specialCdUntil[warnKey] = math.max(cur, os.clock()) + 0.35
                end
            end
        end)
    end)
    if ok and conn then
        pvpNetState.remoteConn = conn
    end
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

assassinState.performGhostEscape = function(fromPos, reason)
    endSoulAttack()
    endKillingIntent()
    if State.isDead == true then
        return false
    end
    if Config.get("rep_ghost_escape") == false and reason ~= "low_hp_abort" then
        if type(TrainService.requestImmediateRecloak) == "function" then
            pcall(TrainService.requestImmediateRecloak)
        end
        return false
    end
    local origin = nil
    if typeof(fromPos) == "Vector3" then
        origin = fromPos
    else
        local myHrp = State.getHRP()
        origin = myHrp and myHrp.Position or Vector3.new(0, 300, 0)
    end
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local escapeCf = nil
    for _ = 1, 4 do
        local angle = math.random() * math.pi * 2
        local dist = math.random(650, 1150)
        local dy = math.random(220, 380)
        local candPos = Vector3.new(
            origin.X + math.cos(angle) * dist,
            math.max(origin.Y + dy, 450),
            origin.Z + math.sin(angle) * dist
        )
        local clampedCf = (type(Movement.clampToWorldBounds) == "function")
            and Movement.clampToWorldBounds(CFrame.new(candPos))
            or CFrame.new(candPos)
        local clear = true
        for _, other in ipairs(Players:GetPlayers()) do
            if other ~= LocalPlayer then
                local skipO = (skipFriends and State.isFriendCached(other, false))
                    or (skipAllies and KillLogService.isAllySquadMember(other))
                if not skipO then
                    local oChar = other.Character
                    local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                    if oHrp and (oHrp.Position - clampedCf.Position).Magnitude <= 350 then
                        clear = false
                        break
                    end
                end
            end
        end
        if clear then
            escapeCf = clampedCf
            break
        end
    end
    if not escapeCf then
        escapeCf = CFrame.new(Movement.getSkyPerchPos())
    end
    local abortHpPct = tonumber(Config.get("rep_abort_hp_pct")) or 55
    if State.getHpPercent() <= abortHpPct then
        Movement.tpTo(escapeCf, { skyPlatform = true, emergency = true })
    else
        Movement.tpTo(escapeCf, { skyPlatform = true, forceGhostStep = true })
    end
    if type(TrainService.requestImmediateRecloak) == "function" then
        pcall(TrainService.requestImmediateRecloak)
    end
    if Config.get("surv_auto_invis") == true and not State.isLocalInvisible() then
        local unlocked = Registry.getUnlockedSkills()
        if type(unlocked) == "table"
            and unlocked.Invisible == true
            and (os.clock() - (assassinState.lastQuickRecloakAt or 0)) >= 1.0
        then
            assassinState.lastQuickRecloakAt = os.clock()
            State.fireRemote({ "Skill_Invisible" }, { priority = true })
        end
    end
    assassinState.stats.ghostEscapes = (tonumber(assassinState.stats.ghostEscapes) or 0) + 1
    Watcher.recordAction("REP_GHOST", "Ghost Escape (" .. tostring(reason or "done") .. ")")
    return true
end

-- --- Alignment & Target Safety ---
RepService.getPlayerReputation = State.getPlayerReputation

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

local function formatTargetHp(hum)
    local hp = hum and tonumber(hum.Health) or 0
    local humMax = (hum and tonumber(hum.MaxHealth) and hum.MaxHealth > 0) and hum.MaxHealth or 1
    local pct = math.clamp(math.floor((hp / humMax) * 100 + 0.5), 0, 100)
    local realMax = State.getPlayerRealMaxHp(hum)
    return string.format("%d%% / %s", pct, State.formatNumber(realMax > 0 and realMax or 100))
end

local function isGuardianTrap(plr)
    if not plr then
        return false
    end
    local guardianPlr = State.getPlayerGuardian(plr)
    if not guardianPlr or guardianPlr == LocalPlayer then
        return false
    end
    local gChar = guardianPlr.Character
    local gHum = gChar and gChar:FindFirstChildOfClass("Humanoid")
    if not gHum or gHum.Health <= 0 then
        return false
    end
    local rawPP = tonumber(State.getStat("PP")) or 0
    local gInvisAttr = guardianPlr:GetAttribute("SPTS_Invisible")
    local gInvisPP = (type(gInvisAttr) == "number" and gInvisAttr > 0) and gInvisAttr or nil
    local enemyCanMeltUs = (gInvisPP ~= nil and rawPP > 0 and gInvisPP >= (rawPP * 10))
    if enemyCanMeltUs then
        return true
    end
    local gPowerRatio = State.getPlayerPowerRatio(guardianPlr)
    if gPowerRatio ~= nil and gPowerRatio >= 1.25 then
        return true
    end
    local gLbTag = State.getPlayerLeaderboardTag(guardianPlr)
    if type(gLbTag) == "table" and gLbTag.isPowerBoard ~= false and (tonumber(gLbTag.place) or 9999) <= 100 then
        return true
    end
    local gMaxHp = State.getPlayerRealMaxHp(gHum)
    if gMaxHp <= 0 then
        return true
    end
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    return myFS < (gMaxHp * safetyMult)
end

function RepService.classifyPvpTarget(plr, unlocked, opts)
    local o = type(opts) == "table" and opts or {}
    if (not plr) or plr == LocalPlayer or (not plr.Parent) then
        return { tier = "HARD_SKIP", reason = "invalid", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if isProtectedTarget(plr) then
        return { tier = "HARD_SKIP", reason = "protected", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if isGuardianTrap(plr) then
        return { tier = "HARD_SKIP", reason = "guardian_trap", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    if assassinState.isOnTankCache(plr.UserId) then
        return { tier = "HARD_SKIP", reason = "tank_cache", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end
    local char = plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if (not hum) or (not hrp) or hum.Health <= 0 then
        return { tier = "HARD_SKIP", reason = "dead_or_missing", canOneShot = false, attackMode = "NONE", maxHp = 0 }
    end

    local maxHp = State.getPlayerRealMaxHp(hum)
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local rawPP = tonumber(State.getStat("PP")) or 0
    local hasSoul = type(unlocked) == "table" and unlocked.SoulAttack == true
    local hasSwordOrSoul = type(unlocked) == "table" and (unlocked.SwordRain == true or unlocked.SoulAttack == true)
    local invisAttr = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
    local enemyCanMeltUs = (enemyInvisPP ~= nil and rawPP > 0 and enemyInvisPP >= (rawPP * 10))
    local pRatio = State.getPlayerPowerRatio(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local lbPlace = (type(lbTag) == "table" and tonumber(lbTag.place)) or 9999
    local safeOnly = (Config.get("rep_safe_only") == true)
    local safetyMult = math.max(1.0, tonumber(Config.get("rep_fs_safety_mult")) or 1.5)
    local oneShotMult = math.max(safetyMult, tonumber(Config.get("rep_oneshot_mult")) or 5.0)
    local fsOneShot = (maxHp > 0) and (myFS >= (maxHp * oneShotMult))
    local ppOneShot = hasSoul and (enemyInvisPP ~= nil) and (rawPP >= (enemyInvisPP * 250))
    local fsSafe = (maxHp > 0) and (myFS >= (maxHp * safetyMult))
    local ppMelt = hasSwordOrSoul and (enemyInvisPP ~= nil) and (rawPP >= (enemyInvisPP * 111))
    local senseAlpha = hasSoul and State.getPowerSenseAlpha(plr) or nil
    local senseWeak = (senseAlpha ~= nil and senseAlpha > 0 and not enemyCanMeltUs)

    if safeOnly then
        if enemyCanMeltUs then
            return { tier = "HARD_SKIP", reason = "enemy_soul_melt", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if maxHp <= 0 and (not senseWeak) then
            return { tier = "HARD_SKIP", reason = "unknown_hp", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if pRatio ~= nil and pRatio >= 1.25 and (not fsOneShot) and (not ppOneShot) then
            return { tier = "HARD_SKIP", reason = "high_power_ratio", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if lbPlace <= 100 and (not fsOneShot) and (not ppOneShot) then
            return { tier = "HARD_SKIP", reason = "top100_lb", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if (not fsSafe) and (not ppMelt) and (not senseWeak) then
            return { tier = "HARD_SKIP", reason = "unsafe_reflect", canOneShot = false, attackMode = "NONE", maxHp = maxHp }
        end
        if o.skipBystanderCheck ~= true then
            local hasApex, apexPlr = assassinState.hasApexBystander(plr, hrp.Position)
            if hasApex then
                return {
                    tier = "HARD_SKIP",
                    reason = "apex_bystander:" .. tostring(apexPlr and apexPlr.Name or "APEX"),
                    canOneShot = false,
                    attackMode = "NONE",
                    maxHp = maxHp,
                }
            end
        end
    end

    if fsOneShot or ppOneShot then
        return {
            tier = "ONE_SHOT",
            reason = fsOneShot and "fs_oneshot" or "pp_oneshot",
            canOneShot = true,
            attackMode = fsOneShot and "FS_FAST" or "PP_FAST",
            maxHp = maxHp,
        }
    end
    return {
        tier = "FULL_BURST",
        reason = fsSafe and "fs_burst" or (ppMelt and "pp_melt" or (senseWeak and "power_sense" or "unsafe_override")),
        canOneShot = false,
        attackMode = (fsSafe or not safeOnly) and "FULL_MIXED" or "PP_MELT",
        maxHp = maxHp,
    }
end

local function isSafeToEngage(hum, unlocked, plr)
    if plr ~= nil then
        local cls = RepService.classifyPvpTarget(plr, unlocked)
        return cls.tier ~= "HARD_SKIP"
    end
    if Config.get("rep_safe_only") ~= true then
        return true
    end
    local maxHp = State.getPlayerRealMaxHp(hum)
    if maxHp <= 0 then
        return false
    end
    local safetyMult = tonumber(Config.get("rep_fs_safety_mult")) or 1.5
    local mult = State.getDamageMultiplier()
    local myFS = State.getStat("FS") * mult
    if myFS >= (maxHp * safetyMult) then
        return true
    end
    return false
end

local function isHeroOppTierEligible()
    local targetTier = tonumber(Config.get("rep_hero_target_tier")) or 5
    local bonus = State.getReputationBonusInfo()
    local tier = tonumber(bonus and bonus.tier) or 0
    if tier > 0 then
        return tier < targetTier
    end
    local statusLow = string.lower(tostring(State.getStat("Status") or ""))
    local inferredTier = 0
    if string.find(statusLow, "legend", 1, true) then
        inferredTier = 5
    elseif string.find(statusLow, "superhero", 1, true) then
        inferredTier = 4
    elseif string.find(statusLow, "hero", 1, true) then
        inferredTier = 3
    elseif string.find(statusLow, "guardian", 1, true) then
        inferredTier = 2
    elseif string.find(statusLow, "protector", 1, true) then
        inferredTier = 1
    end
    if inferredTier > 0 then
        return inferredTier < targetTier
    end
    local rep = tonumber(State.getStat("Reputation")) or 0
    return rep >= 0
end

function heroOppState.getRankAliveGateState()
    if Config.get("rep_hero_opp_wait_alive_rank") == false then
        return false, nil, 0
    end
    local prog = (type(State.getNextRankProgress) == "function") and State.getNextRankProgress() or nil
    if type(prog) == "table" and prog.waitingAliveOnly == true then
        return true, prog.nickname, tonumber(prog.aliveRemMin) or 0
    end
    return false, nil, 0
end

function RepService.notifyRankChanged()
    heroOppState.lastScanAt = 0
    heroOppState.cooldownUntil = 0
    heroOppState.hasCandidate = false
end

function RepService.getHeroOppStatus()
    local enabled = Config.get("rep_hero_opportunist") == true
    local targetTier = tonumber(Config.get("rep_hero_target_tier")) or 5
    local bonus = State.getReputationBonusInfo() or {}
    local curTier = tonumber(bonus.tier) or 0
    local bonusPct = tonumber(bonus.bonusPct) or 0
    local rankBlocked, waitRank, aliveRemMin = heroOppState.getRankAliveGateState()
    local state = "ARMED"
    local reason = string.format("Watching villains (Tier %d/%d)", curTier, targetTier)
    if not enabled then
        state = "DISABLED"
        reason = "Toggle off"
    elseif not isHeroOppTierEligible() then
        state = "MAX_TIER"
        reason = string.format("Tier %d/%d (+%d%%)", curTier, targetTier, bonusPct)
    elseif heroOppState.active == true then
        state = "ACTIVE"
        reason = "Engaging " .. tostring(heroOppState.target and heroOppState.target.Name or "Villain")
    elseif rankBlocked == true then
        state = "STANDBY_RANK"
        reason = string.format("Wait %s (%dm Alive)", tostring(waitRank or "Rank"), math.ceil(aliveRemMin or 0))
    end
    return {
        enabled = enabled,
        state = state,
        tier = curTier,
        targetTier = targetTier,
        bonusPct = bonusPct,
        waitingRank = waitRank,
        aliveRemMin = aliveRemMin,
        reason = reason,
    }
end

local function findHeroOppCandidate(unlocked)
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    local rawPP = State.getStat("PP")
    local myMaxHp = State.getEffectiveMaxHp()
    local hasSoul = unlocked and unlocked.SoulAttack == true
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil)
                and (not assassinState.isOnTankCache(plr.UserId))
                and (not isOnRepKillCooldown(plr.UserId))
                and (not skipFriends or not State.isFriendCached(plr, true))
                and (not isAlly)
                and State.getPlayerGuardian(plr) == nil
                and RepService.getPlayerReputation(plr) < 0
                and not isProtectedTarget(plr)
            then
                local char = plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                if hum and hrp and hum.Health > 0 then
                    local maxHp = State.getPlayerRealMaxHp(hum)
                    local invisAttr = plr:GetAttribute("SPTS_Invisible")
                    local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
                    local enemyCanMeltUs = (enemyInvisPP ~= nil and rawPP > 0 and enemyInvisPP >= rawPP * 10)
                    local pRatio = State.getPlayerPowerRatio(plr)
                    local lbTag = State.getPlayerLeaderboardTag(plr)
                    local blockedByPower = (pRatio ~= nil and pRatio >= 1.25)
                    local blockedByLb = (lbTag ~= nil and (tonumber(lbTag.place) or 9999) <= 100 and not (maxHp > 0 and myFS >= maxHp * 3))
                    if (not enemyCanMeltUs) and (not blockedByPower) and (not blockedByLb) then
                        local fsOneShot = (maxHp > 0 and myFS >= maxHp * 5)
                        local ppMelt = hasSoul and (
                            (enemyInvisPP ~= nil and rawPP >= (enemyInvisPP * 111))
                            or ((State.getPowerSenseAlpha(plr) or 0) > 0 and not enemyCanMeltUs)
                        )
                        if fsOneShot or ppMelt then
                            local bystanderUnsafe = false
                            for _, other in ipairs(Players:GetPlayers()) do
                                if other ~= LocalPlayer and other ~= plr then
                                    local skipO = (skipFriends and State.isFriendCached(other, false))
                                        or (skipAllies and KillLogService.isAllySquadMember(other))
                                    if not skipO then
                                        local oChar = other.Character
                                        local oHum = oChar and oChar:FindFirstChildOfClass("Humanoid")
                                        local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                                        local oSafe = oChar ~= nil and (oChar:FindFirstChild("SafeZoneShield") ~= nil or oChar:FindFirstChildOfClass("ForceField") ~= nil)
                                        if oChar and oHum and oHrp and oHum.Health > 0 and (not oSafe) and (oHrp.Position - hrp.Position).Magnitude <= 450 then
                                            local oRatio = State.getPlayerPowerRatio(other)
                                            local oInvis = tonumber(other:GetAttribute("SPTS_Invisible")) or 0
                                            local oLb = State.getPlayerLeaderboardTag(other)
                                            local oMaxHp = State.getPlayerRealMaxHp(oHum)
                                            if (oRatio ~= nil and oRatio >= 0.5)
                                                or (rawPP > 0 and oInvis >= rawPP * 5)
                                                or (oLb ~= nil and (tonumber(oLb.place) or 9999) <= 100)
                                                or (oMaxHp <= 0)
                                                or (myMaxHp > 0 and oMaxHp >= myMaxHp * 0.5)
                                            then
                                                bystanderUnsafe = true
                                                break
                                            end
                                        end
                                    end
                                end
                            end
                            if not bystanderUnsafe then
                                return plr
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

heroOppState.findNemesisBountyCandidate = function(unlocked)
    if Config.get("surv_nemesis_auto_bounty") ~= true or Config.get("rep_enabled") == true then
        return nil
    end
    local ins = (type(TrainService.getAliveInsuranceStatus) == "function") and TrainService.getAliveInsuranceStatus() or nil
    if type(ins) == "table" and ins.defcon == 1 then
        return nil
    end
    if type(KillLogService.getOnlineNemeses) ~= "function" then
        return nil
    end
    local now = os.clock()
    local protectGoodRep = (Config.get("surv_counter_protect_good_rep") ~= false)
    local myFS = State.getStat("FS") * State.getDamageMultiplier()
    local rawPP = State.getStat("PP")
    local hasSoul = unlocked and unlocked.SoulAttack == true
    local list = KillLogService.getOnlineNemeses()
    if type(list) ~= "table" then
        return nil
    end
    for _, row in ipairs(list) do
        local plr = row.player
        if plr and plr.Parent and plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            if (not blUntil or now >= blUntil)
                and (not assassinState.isOnTankCache(plr.UserId))
                and (not isProtectedTarget(plr))
                and State.getPlayerGuardian(plr) == nil
                and (not protectGoodRep or RepService.getPlayerReputation(plr) < 0)
            then
                local char = plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                if hum and hrp and hum.Health > 0 then
                    local maxHp = State.getPlayerRealMaxHp(hum)
                    if maxHp > 0 then
                        local invisAttr = plr:GetAttribute("SPTS_Invisible")
                        local enemyInvisPP = (type(invisAttr) == "number" and invisAttr > 0) and invisAttr or nil
                        local pRatio = State.getPlayerPowerRatio(plr)
                        local enemyCanMeltUs = (enemyInvisPP ~= nil and rawPP > 0 and enemyInvisPP >= (rawPP * 5))
                        local tooStrong = (pRatio ~= nil and pRatio >= 0.80)
                        if (not enemyCanMeltUs) and (not tooStrong) then
                            local canOneShot = (myFS >= (maxHp * 3)) or (hasSoul and enemyInvisPP ~= nil and rawPP >= (enemyInvisPP * 111))
                            if canOneShot and (not assassinState.hasApexBystander(plr, hrp.Position)) then
                                return plr
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

local function matchesSide(rep)
    local side = tostring(Config.get("rep_side") or "Villain Farm")
    if side == "All Players (Rampage)" then
        return true
    end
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
    local wantHeroes = dmgHeroes == true
    local wantVillains = dmgVillains == true
    local wantInnocents = dmgInnocents == true
    local data = State.getClientData()
    local settings = type(data) == "table" and data.Settings or nil
    local desired = {
        { "DmgHeroes", wantHeroes },
        { "DmgVillains", wantVillains },
        { "DmgInnocents", wantInnocents },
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
        switchSyncReady = true
        return
    end
    switchSyncReady = false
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
        local confirmDeadline = os.clock() + 0.45
        while myGen == switchSyncGen and os.clock() < confirmDeadline do
            local curData = State.getClientData()
            local curSettings = type(curData) == "table" and curData.Settings or nil
            if type(curSettings) == "table"
                and curSettings.DmgHeroes == wantHeroes
                and curSettings.DmgVillains == wantVillains
                and curSettings.DmgInnocents == wantInnocents
            then
                break
            end
            task.wait(0.05)
        end
        if myGen == switchSyncGen then
            switchSyncReady = true
        end
    end)
end

function RepService.restoreSafeDamageSwitches()
    lastSettingKey = nil
    applyDamageSwitches(false, true, false)
end

local function syncDamageFilterSettings()
    local side = tostring(Config.get("rep_side") or "Villain Farm")
    local includeInnocent = Config.get("rep_include_innocent") ~= false
    local key = side .. ":" .. tostring(includeInnocent)
    if lastSettingKey == key then
        return
    end
    lastSettingKey = key
    if side == "All Players (Rampage)" then
        applyDamageSwitches(true, true, true)
        Watcher.recordAction("REP", "PvP Rampage: targeting ALL players (Heroes, Innocents, Villains)")
    elseif side == "Hero Farm" then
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
    assassinState.activeTier = "IDLE"
    assassinState.activeAttackMode = "NONE"
    assassinState.strikeCount = 0
    assassinState.strikeSentAt = 0
    assassinState.strikeStartHp = 0
    assassinState.strikeStartMaxHp = 100
    assassinState.pendingEscape = false
    assassinState.escapeReason = nil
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
        Movement.tpTo(retCf, { skyPlatform = true, forceGhostStep = true })
    end
    if type(TrainService.requestImmediateRecloak) == "function" then
        pcall(TrainService.requestImmediateRecloak)
    end
end

local function endHeroOpp(restorePos)
    endSoulAttack()
    endKillingIntent()
    State.isCombatEngaged = false
    State.setCombatTarget("None")
    lastSettingKey = nil
    local retCf = heroOppState.returnCf
    local saved = heroOppState.savedSwitches
    heroOppState.active = false
    heroOppState.target = nil
    heroOppState.startedAt = 0
    heroOppState.returnCf = nil
    heroOppState.savedSwitches = nil
    heroOppState.hasCandidate = false
    heroOppState.strikeSentAt = 0
    heroOppState.strikeStartHp = 0
    heroOppState.attackMode = "FS_FAST"
    heroOppState.cooldownUntil = os.clock() + 25.0
    if Config.get("rep_enabled") ~= true and type(saved) == "table" then
        applyDamageSwitches(saved.DmgHeroes, saved.DmgVillains, saved.DmgInnocents)
    end
    if restorePos and retCf and not State.isDead then
        Movement.tpTo(retCf, { skyPlatform = true, forceGhostStep = true })
    end
    if type(TrainService.requestImmediateRecloak) == "function" then
        pcall(TrainService.requestImmediateRecloak)
    end
end

function RepService.needsStep()
    if Config.get("rep_enabled") == true
        or assassinState.wasRepEnabled == true
        or counter.target ~= nil
        or State.isCounterAttacking == true
        or activeTarget ~= nil
        or heroOppState.active == true
    then
        return true
    end
    if Config.get("rep_enabled") ~= true
        and Config.get("rep_hero_opportunist") == true
        and State.isCombatEngaged ~= true
        and State.isEvading ~= true
        and State.isDead ~= true
        and State.isQuestTalking ~= true
        and State.isRollingPack ~= true
        and State.isBtRetreating ~= true
        and State.getHpPercent() >= 80
        and isHeroOppTierEligible()
        and not select(1, heroOppState.getRankAliveGateState())
    then
        local now = os.clock()
        if now >= heroOppState.cooldownUntil then
            if (now - heroOppState.lastScanAt) >= 5.0 then
                heroOppState.lastScanAt = now
                heroOppState.hasCandidate = findHeroOppCandidate(Registry.getUnlockedSkills()) ~= nil
            end
            if heroOppState.hasCandidate then
                return true
            end
        end
    end
    if Config.get("rep_enabled") ~= true
        and Config.get("surv_nemesis_auto_bounty") == true
        and State.isCombatEngaged ~= true
        and State.isEvading ~= true
        and State.isDead ~= true
        and State.isQuestTalking ~= true
        and State.isRollingPack ~= true
        and State.isBtRetreating ~= true
        and State.getHpPercent() >= 80
    then
        local now = os.clock()
        if now >= (heroOppState.nemesisCooldownUntil or 0) then
            if (now - (heroOppState.nemesisLastScanAt or 0)) >= 5.0 then
                heroOppState.nemesisLastScanAt = now
                heroOppState.nemesisHasCandidate = (heroOppState.findNemesisBountyCandidate(Registry.getUnlockedSkills()) ~= nil)
            end
            if heroOppState.nemesisHasCandidate == true then
                return true
            end
        end
    end
    return false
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
    if not counter.savedSwitches then
        local data = State.getClientData()
        local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
        local savedHeroes = false
        if settings and settings.DmgHeroes ~= nil then
            savedHeroes = settings.DmgHeroes == true
        end
        local savedVillains = true
        if settings and settings.DmgVillains ~= nil then
            savedVillains = settings.DmgVillains == true
        end
        local savedInnocents = false
        if settings and settings.DmgInnocents ~= nil then
            savedInnocents = settings.DmgInnocents == true
        end
        counter.savedSwitches = {
            DmgHeroes = savedHeroes,
            DmgVillains = savedVillains,
            DmgInnocents = savedInnocents,
        }
    end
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
    local isRampage = (tostring(Config.get("rep_side") or "") == "All Players (Rampage)")
    local bestPlr = nil
    local bestCls = nil
    local bestIsRevenge = false
    local bestTierRank = 99
    local bestScore = math.huge

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil) and (isRampage or not isOnRepKillCooldown(plr.UserId)) and (not skipFriends or not State.isFriendCached(plr, true)) and (not isAlly) then
                local rep = RepService.getPlayerReputation(plr)
                if matchesSide(rep) and not isProtectedTarget(plr) then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    local hrp = char and char:FindFirstChild("HumanoidRootPart")
                    if hum and hrp then
                        local cls = RepService.classifyPvpTarget(plr, unlocked)
                        if cls.tier ~= "HARD_SKIP" then
                            local tierRank = (cls.tier == "ONE_SHOT") and 1 or 2
                            local dist = myHrp and (hrp.Position - myHrp.Position).Magnitude or 0
                            local realMax = State.getPlayerRealMaxHp(hum)
                            local score = (realMax > 0 and realMax or 100) + (dist * 0.25)
                            local isRev = prioritizeRevenge and (KillLogService.isRevengeTarget(plr) or (type(KillLogService.isNemesis) == "function" and select(1, KillLogService.isNemesis(plr)) == true))
                            if (isRev and not bestIsRevenge)
                                or (isRev == bestIsRevenge and tierRank < bestTierRank)
                                or (isRev == bestIsRevenge and tierRank == bestTierRank and score < bestScore)
                            then
                                bestIsRevenge = isRev
                                bestTierRank = tierRank
                                bestScore = score
                                bestPlr = plr
                                bestCls = cls
                            end
                        end
                    end
                end
            end
        end
    end
    return bestPlr, bestCls
end

-- --- PvP Positioning & Attack ---
local function positionForPvP(targetHrp)
    local mode = tostring(Config.get("rep_position_mode") or "Stick Behind")
    if mode == "Hover Above" then
        local height = tonumber(Config.get("cb_hover_height")) or 26
        Movement.setNoclip(false)
        Movement.tpTo(CFrame.new(targetHrp.Position + Vector3.new(0, height, 0)), { skyPlatform = true, forceGhostStep = true })
        return
    end
    local behindCf = targetHrp.CFrame * CFrame.new(0, 0, 3.2)
    Movement.setNoclip(false)
    Movement.tpTo(CFrame.new(behindCf.Position, targetHrp.Position), { skyPlatform = true, forceGhostStep = true })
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

local function attackPlayer(targetPlr, targetHrp, unlocked, tierOpts)
    if not switchSyncReady then
        return 0
    end
    ensureSpecialRemoteBound()
    local targetPos = getPvPAimPos(targetHrp)
    local myChar = State.getCharacter()
    local myHrp = State.getHRP()
    local dist = myHrp and (targetHrp.Position - myHrp.Position).Magnitude or 999
    local pp = State.getStat("PP")
    local soulRange = math.min(500, pp / 10000)
    local hasForceField = myChar ~= nil and myChar:FindFirstChildOfClass("ForceField") ~= nil
    if hasForceField then
        return 0
    end
    local skillsFired = 0
    local tier = (type(tierOpts) == "table" and type(tierOpts.tier) == "string" and tierOpts.tier ~= "")
        and tierOpts.tier
        or "FULL_BURST"
    local attackMode = (type(tierOpts) == "table" and type(tierOpts.attackMode) == "string" and tierOpts.attackMode ~= "")
        and tierOpts.attackMode
        or "FULL_MIXED"
    local isHoverStance = tostring(Config.get("rep_position_mode") or "Auto") == "Hover Above"
        or State.combatStance == "Hover Above"

    if tier == "ONE_SHOT" then
        if attackMode == "PP_FAST"
            and unlocked.SoulAttack
            and soulRange >= 15
            and dist <= soulRange
            and isSkillReady("SoulAttack")
        then
            local now = os.clock()
            if (not soulAttacking) or counter.soulTargetPlr ~= targetPlr or (now - counter.lastSoulRefreshAt) >= 4.0 then
                if firePvpRemote({ "Skill_SoulAttack_Start", targetPlr }, true) then
                    soulAttacking = true
                    State.isSoulAttacking = true
                    counter.soulTargetPlr = targetPlr
                    counter.lastSoulRefreshAt = now
                    markSkillUsed("SoulAttack")
                    skillsFired = skillsFired + 1
                end
            end
            return skillsFired
        end

        if skillsFired < 2 and dist <= 600 and unlocked.QuickSlash and isSkillReady("QuickSlash") then
            if firePvpRemote({ "Skill_QuickSlash", targetPlr }, true) then
                markSkillUsed("QuickSlash")
                skillsFired = skillsFired + 1
            end
        end

        if skillsFired < 2 and dist <= 600 and unlocked.BulletPunch and isSkillReady("BulletPunch") then
            punchHand = (punchHand == "Left") and "Right" or "Left"
            if firePvpRemote({ "Skill_BulletPunch", punchHand, targetPos }, true) then
                markSkillUsed("BulletPunch")
                skillsFired = skillsFired + 1
            end
        end

        if skillsFired < 2 and dist <= 600 and unlocked.SpherePunch and isSkillReady("SpherePunch") then
            if firePvpRemote({ "Skill_SpherePunch", targetPos }, true) then
                markSkillUsed("SpherePunch")
                skillsFired = skillsFired + 1
            end
        end

        if skillsFired == 0
            and unlocked.Punch
            and (not isHoverStance)
            and isSkillReady("Punch")
        then
            if dist <= 13 then
                punchHand = (punchHand == "Left") and "Right" or "Left"
                if firePvpRemote({ "Skill_Punch", punchHand }, false) then
                    markSkillUsed("Punch")
                    skillsFired = skillsFired + 1
                end
            else
                State.recordPunchReachBlocked()
            end
        end

        return skillsFired
    end

    local maxSkills = 6

    if unlocked.KillingIntent
        and pp >= 1e8
        and dist <= 30
        and (not hasForceField)
        and myChar
        and myChar:FindFirstChild("KillingIntentPart") == nil
        and isSkillReady("KillingIntent")
    then
        if firePvpRemote({ "Skill_KillingIntent_Start" }, false) then
            counter.killingIntentActive = true
            State.isKillingIntentActive = true
            markSkillUsed("KillingIntent")
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.SwordRain and isSkillReady("SwordRain") then
        if firePvpRemote({ "Skill_SwordRain", targetPlr }, true) then
            markSkillUsed("SwordRain")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.SlamHammer and isSkillReady("SlamHammer") then
        if firePvpRemote({ "Skill_SlamHammer", targetPlr }, true) then
            markSkillUsed("SlamHammer")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.SoulReap and isSkillReady("SoulReap") then
        if firePvpRemote({ "Skill_SoulReap", targetPlr }, true) then
            markSkillUsed("SoulReap")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.Hellfire and isSkillReady("Hellfire") then
        if firePvpRemote({ "Skill_Hellfire", targetPlr }, true) then
            markSkillUsed("Hellfire")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.DragonBreath and isSkillReady("DragonBreath") then
        if firePvpRemote({ "Skill_DragonBreath", targetPlr }, true) then
            markSkillUsed("DragonBreath")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.QuickSlash and isSkillReady("QuickSlash") then
        if firePvpRemote({ "Skill_QuickSlash", targetPlr }, true) then
            markSkillUsed("QuickSlash")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.PoisonBubble and isSkillReady("PoisonBubble") then
        if firePvpRemote({ "Skill_PoisonBubble", targetPlr }, true) then
            markSkillUsed("PoisonBubble")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and type(unlocked.SpecialSkills) == "table" then
        local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if skillsFired >= maxSkills then
                break
            end
            local nowSpecial = os.clock()
            if (nowSpecial - lastSpecialCastAt) < 0.35 then
                break
            end
            local meta = Registry.getSpecialSkillMeta(skillId)
            local maxRange = tonumber(meta.clickRange) or 600
            local cdKey = meta.cdKey or ("Special_" .. tostring(skillId))
            local cdSec = (meta.cooldown or Registry.getSpecialSkillCooldown(skillId)) * speedMult
            local serverUntil = pvpNetState.specialCdUntil[cdKey] or 0
            if dist <= maxRange and nowSpecial >= serverUntil and (nowSpecial - (lastSkillAt[skillId] or 0)) >= cdSec then
                local targetArg = (meta.aimPoint == true) and targetPos or targetPlr
                pvpNetState.lastSpecialKey = cdKey
                if firePvpRemote({ "Skill_Special", skillId, targetArg }, true) then
                    lastSkillAt[skillId] = nowSpecial
                    lastSpecialCastAt = nowSpecial
                    skillsFired = skillsFired + 1
                end
            end
        end
    end

    if skillsFired < maxSkills
        and unlocked.SoulAttack
        and (not hasForceField)
        and soulRange >= 15
        and dist <= soulRange
        and isSkillReady("SoulAttack")
    then
        local now = os.clock()
        if (not soulAttacking) or counter.soulTargetPlr ~= targetPlr or (now - counter.lastSoulRefreshAt) >= 4.0 then
            if firePvpRemote({ "Skill_SoulAttack_Start", targetPlr }, true) then
                soulAttacking = true
                State.isSoulAttacking = true
                counter.soulTargetPlr = targetPlr
                counter.lastSoulRefreshAt = now
                markSkillUsed("SoulAttack")
                skillsFired = skillsFired + 1
            end
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.SpherePunch and isSkillReady("SpherePunch") then
        if firePvpRemote({ "Skill_SpherePunch", targetPos }, true) then
            markSkillUsed("SpherePunch")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills and dist <= 600 and unlocked.BulletPunch and isSkillReady("BulletPunch") then
        punchHand = (punchHand == "Left") and "Right" or "Left"
        if firePvpRemote({ "Skill_BulletPunch", punchHand, targetPos }, true) then
            markSkillUsed("BulletPunch")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < maxSkills
        and unlocked.Punch
        and (not isHoverStance)
        and (not soulAttacking)
        and (not State.isSoulAttacking)
        and isSkillReady("Punch")
    then
        if dist <= 13 then
            punchHand = (punchHand == "Left") and "Right" or "Left"
            if firePvpRemote({ "Skill_Punch", punchHand }, false) then
                markSkillUsed("Punch")
                skillsFired = skillsFired + 1
            end
        else
            State.recordPunchReachBlocked()
        end
    end

    return skillsFired
end

-- --- Telemetry & Diagnostics ---
function RepService.isPlayerOnTankCache(userId)
    return assassinState.isOnTankCache(userId)
end

function RepService.recordTankPlayer(plr, reason)
    if not plr then
        return
    end
    assassinState.recordTankCache(plr.UserId, reason)
    blacklistPlayer(plr, reason or "tank")
end

function RepService.notifyThreatEvaded(attackerPlr, reason)
    local pvpBusy = (Config.get("rep_enabled") == true)
        or (activeTarget ~= nil)
        or (heroOppState.active == true)
        or (counter.target ~= nil)
        or (State.isCounterAttacking == true)
    if not pvpBusy then
        return false
    end
    local evReason = "dodge_abort:" .. tostring(reason or "Threat")
    if attackerPlr ~= nil and attackerPlr ~= LocalPlayer then
        RepService.recordTankPlayer(attackerPlr, evReason)
    end
    if activeTarget ~= nil then
        if attackerPlr == nil or attackerPlr == activeTarget then
            RepService.recordTankPlayer(activeTarget, evReason)
        end
        clearEngagement()
    end
    if heroOppState.active == true then
        if heroOppState.target ~= nil and (attackerPlr == nil or attackerPlr == heroOppState.target) then
            RepService.recordTankPlayer(heroOppState.target, evReason)
        end
        endHeroOpp(false)
    end
    if counter.target ~= nil then
        endCounter(false)
    end
    assassinState.stats.dodgeAborts = (tonumber(assassinState.stats.dodgeAborts) or 0) + 1
    if type(TrainService.requestImmediateRecloak) == "function" then
        pcall(TrainService.requestImmediateRecloak)
    end
    Watcher.recordAction(
        "REP_DODGE",
        "Dodge aborted PvP threat (" .. tostring(attackerPlr and attackerPlr.Name or "Unknown") .. ": " .. tostring(reason or "Threat") .. ")"
    )
    return true
end

function RepService.getPvpHunterStats()
    local st = assassinState.stats
    return {
        activeTier = tostring(assassinState.activeTier or "IDLE"),
        lastTarget = tostring(assassinState.lastTargetName or "None"),
        oneShotKills = tonumber(st.oneShotKills) or 0,
        burstKills = tonumber(st.burstKills) or 0,
        abortedTanks = tonumber(st.abortedTanks) or 0,
        ghostEscapes = tonumber(st.ghostEscapes) or 0,
        emptyHops = tonumber(st.emptyHops) or 0,
        dodgeAborts = tonumber(st.dodgeAborts) or 0,
        tankCacheCount = tonumber(assassinState.getTankCacheCount()) or 0,
    }
end

function RepService.getServerSummary()
    local unlocked = Registry.getUnlockedSkills()
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local isRampage = (tostring(Config.get("rep_side") or "") == "All Players (Rampage)")
    local heroes, innocents, villains, valid = 0, 0, 0, 0
    local oneShotTargets, burstTargets = 0, 0
    local blacklisted = 0
    local cooldown24h = 0

    loadRepKillCooldowns()
    local nowSec = os.time()
    for uid, exp in pairs(repKillCd.map) do
        if (tonumber(exp) or 0) > nowSec then
            cooldown24h = cooldown24h + 1
        end
    end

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
            if (not blUntil or now >= blUntil) and (isRampage or not isOnRepKillCooldown(plr.UserId)) and (not skipFriends or not State.isFriendCached(plr, true)) and not isAlly then
                if matchesSide(rep) and not isProtectedTarget(plr) then
                    local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
                    if hum then
                        local cls = RepService.classifyPvpTarget(plr, unlocked)
                        if cls.tier == "ONE_SHOT" then
                            valid = valid + 1
                            oneShotTargets = oneShotTargets + 1
                        elseif cls.tier == "FULL_BURST" then
                            valid = valid + 1
                            burstTargets = burstTargets + 1
                        end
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
        oneShotTargets = oneShotTargets,
        burstTargets = burstTargets,
        tankCached = assassinState.getTankCacheCount(),
        blacklisted = blacklisted,
        cooldown24h = cooldown24h,
        activeTarget = activeTarget and activeTarget.Name or "None",
    }
end

function RepService.getTelemetryText()
    local rep = State.getStat("Reputation")
    local status = tostring(State.getStat("Status") or "Innocent")
    local s = RepService.getServerSummary()
    local st = RepService.getPvpHunterStats()
    return string.format(
        "Rep: %s (%s) | Session Kills: %d\nServer: %d Hero / %d Inno / %d Villain | Valid: %d | Target: %s\nAssassin [%s]: 1-Shot %d | Burst %d | Abort %d | Ghost %d | TankCache %d",
        State.formatNumber(rep),
        status,
        State.repKills or 0,
        s.heroes,
        s.innocents,
        s.villains,
        s.validTargets,
        s.activeTarget,
        st.activeTier,
        st.oneShotKills,
        st.burstKills,
        st.abortedTanks,
        st.ghostEscapes,
        st.tankCacheCount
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
            Movement.tpToSkyPerch({ emergency = true })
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

        if not switchSyncReady then
            State.setDoing("Counter: Syncing switches...", "Counter")
            return true
        end

        State.isCombatEngaged = true
        State.isCounterAttacking = true
        TrainService.unequipTrainingLocks()
        TrainService.unequipChainIfNeeded()
        TrainService.unequipDumbbellIfNeeded(true)
        positionForPvP(cHrp)
        State.setCombatTarget(string.format("[COUNTER] %s (%s)", cTarget.Name, formatTargetHp(cHum)))
        State.setDoing("Counter-Attack: " .. cTarget.Name, "Counter")
        attackPlayer(cTarget, cHrp, unlocked, { tier = "FULL_BURST", attackMode = "FULL_MIXED" })
        return true
    end

    if counter.target == nil
        and Config.get("rep_enabled") ~= true
        and Config.get("surv_nemesis_auto_bounty") == true
        and now >= (heroOppState.nemesisCooldownUntil or 0)
    then
        local nemCand = heroOppState.findNemesisBountyCandidate(unlocked)
        if nemCand ~= nil then
            heroOppState.nemesisCooldownUntil = now + 25.0
            heroOppState.nemesisHasCandidate = false
            if RepService.engageCounterTarget(nemCand, 6, "Nemesis Bounty") then
                Watcher.recordAction("NEMESIS", "Auto-Bounty engaging " .. nemCand.Name)
                return true
            end
        else
            heroOppState.nemesisHasCandidate = false
        end
    end

    if Config.get("rep_enabled") ~= true and (heroOppState.active == true or (Config.get("rep_hero_opportunist") == true and now >= heroOppState.cooldownUntil and isHeroOppTierEligible() and not select(1, heroOppState.getRankAliveGateState()))) then
        if not heroOppState.active then
            local cand = findHeroOppCandidate(unlocked)
            if cand then
                local oppCls = RepService.classifyPvpTarget(cand, unlocked, { skipBystanderCheck = true })
                local myHrp = State.getHRP()
                local data = State.getClientData()
                local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
                heroOppState.savedSwitches = {
                    DmgHeroes = settings and settings.DmgHeroes == true or false,
                    DmgVillains = (not settings or settings.DmgVillains == nil) and true or (settings.DmgVillains == true),
                    DmgInnocents = settings and settings.DmgInnocents == true or false,
                }
                heroOppState.returnCf = myHrp and myHrp.CFrame or nil
                heroOppState.target = cand
                heroOppState.startedAt = now
                heroOppState.strikeSentAt = 0
                heroOppState.strikeStartHp = 0
                heroOppState.attackMode = (type(oppCls) == "table" and oppCls.attackMode) or "FS_FAST"
                heroOppState.active = true
                lastSettingKey = "HeroOpp"
                applyDamageSwitches(false, true, false)
                Watcher.recordAction("REP_OPP", "Sniping villain " .. cand.Name .. " for Good Rep")
            else
                heroOppState.hasCandidate = false
            end
        end
        if heroOppState.active then
            local tPlr = heroOppState.target
            local tChar = tPlr and tPlr.Character
            local tHum = tChar and tChar:FindFirstChildOfClass("Humanoid")
            local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
            if State.isDead or (now - heroOppState.startedAt) >= 4.0 then
                endHeroOpp(true)
                return false
            elseif (not tPlr) or (not tPlr.Parent) or (not tChar) or (not tHum) or tHum.Health <= 0 then
                if tPlr and tHum and tHum.Health <= 0 then
                    assassinState.stats.oneShotKills = (tonumber(assassinState.stats.oneShotKills) or 0) + 1
                    State.recordRepKill()
                    recordRepKillCooldown(tPlr.UserId)
                    Watcher.recordAction("REP_OPP", "Eliminated villain " .. tPlr.Name .. " (+Good Rep)")
                end
                endHeroOpp(true)
                return false
            elseif isProtectedTarget(tPlr) or State.getPlayerGuardian(tPlr) ~= nil or (not tHrp) then
                endHeroOpp(true)
                return false
            end
            if heroOppState.strikeSentAt > 0 and (now - heroOppState.strikeSentAt) >= 0.50 then
                local startHp = math.max(1, tonumber(heroOppState.strikeStartHp) or tHum.MaxHealth or 1)
                local dropRatio = math.max(0, (startHp - tHum.Health) / startHp)
                if dropRatio < 0.20 then
                    RepService.recordTankPlayer(tPlr, "hero_opp_tank")
                    assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                    endHeroOpp(true)
                    return false
                end
            end
            if not switchSyncReady then
                State.setDoing("Hero Opp: Syncing switches...", "Rep")
                return true
            end
            State.isCombatEngaged = true
            TrainService.unequipTrainingLocks()
            TrainService.unequipChainIfNeeded()
            TrainService.unequipDumbbellIfNeeded(true)
            positionForPvP(tHrp)
            State.setCombatTarget(string.format("[HERO-OPP] %s (%s)", tPlr.Name, formatTargetHp(tHum)))
            State.setDoing("Hero Rep Snipe: " .. tPlr.Name, "Rep")
            local fired = attackPlayer(tPlr, tHrp, unlocked, {
                tier = "ONE_SHOT",
                attackMode = heroOppState.attackMode or "FS_FAST",
            })
            if (tonumber(fired) or 0) > 0 and heroOppState.strikeSentAt == 0 then
                heroOppState.strikeSentAt = now
                heroOppState.strikeStartHp = tHum.Health
            end
            return true
        end
    end

    if Config.get("rep_enabled") ~= true then
        if assassinState.wasRepEnabled == true then
            assassinState.wasRepEnabled = false
            RepService.restoreSafeDamageSwitches()
        end
        if activeTarget or soulAttacking or counter.killingIntentActive then
            clearEngagement()
        end
        emptySinceAt = 0
        return false
    end

    assassinState.wasRepEnabled = true
    syncDamageFilterSettings()

    if State.deaths > lastDeathCount then
        lastDeathCount = State.deaths
        if activeTarget then
            RepService.recordTankPlayer(activeTarget, "killed us")
            assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
            clearEngagement()
        end
    end

    if activeTarget then
        local char = activeTarget.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        if (not activeTarget.Parent) or (not char) or (not hum) or hum.Health <= 0 then
            local escapeFrom = hrp and hrp.Position or (State.getHRP() and State.getHRP().Position or nil)
            local wasOneShot = (assassinState.activeTier == "ONE_SHOT")
            if hum and hum.Health <= 0 then
                State.recordRepKill()
                recordRepKillCooldown(activeTarget.UserId)
                if wasOneShot then
                    assassinState.stats.oneShotKills = (tonumber(assassinState.stats.oneShotKills) or 0) + 1
                else
                    assassinState.stats.burstKills = (tonumber(assassinState.stats.burstKills) or 0) + 1
                end
                Watcher.recordAction("REP", string.format("Eliminated %s [%s] (24h CD)", activeTarget.Name, tostring(assassinState.activeTier)))
            end
            clearEngagement()
            if wasOneShot then
                assassinState.performGhostEscape(escapeFrom, "oneshot_kill")
                return true
            elseif type(TrainService.requestImmediateRecloak) == "function" then
                pcall(TrainService.requestImmediateRecloak)
            end
        elseif isProtectedTarget(activeTarget) or not matchesSide(RepService.getPlayerReputation(activeTarget)) then
            local escapeFrom = hrp and hrp.Position or nil
            clearEngagement()
            assassinState.performGhostEscape(escapeFrom, "target_safe")
        elseif State.getHpPercent() <= (tonumber(Config.get("rep_abort_hp_pct")) or 55) then
            local escapeFrom = hrp and hrp.Position or nil
            RepService.recordTankPlayer(activeTarget, "low_hp_abort")
            assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
            clearEngagement()
            assassinState.performGhostEscape(escapeFrom, "low_hp_abort")
            return true
        elseif assassinState.strikeSentAt > 0 then
            local elapsedStrike = now - assassinState.strikeSentAt
            local startHp = math.max(1, tonumber(assassinState.strikeStartHp) or hum.MaxHealth or 1)
            local hpDropRatio = math.max(0, (startHp - hum.Health) / startHp)
            local remHpRatio = hum.Health / math.max(1, tonumber(hum.MaxHealth) or startHp)
            if assassinState.activeTier == "ONE_SHOT" then
                if elapsedStrike >= 0.65 then
                    if hpDropRatio >= 0.35 then
                        assassinState.activeTier = "FULL_BURST"
                        assassinState.activeAttackMode = "FULL_MIXED"
                        engagedLastHp = hum.Health
                        engagedLastDmgAt = now
                        Watcher.recordAction("REP", "Escalated " .. activeTarget.Name .. " ONE_SHOT -> FULL_BURST")
                    else
                        local escapeFrom = hrp and hrp.Position or nil
                        RepService.recordTankPlayer(activeTarget, "oneshot_failed_tank")
                        assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                        clearEngagement()
                        assassinState.performGhostEscape(escapeFrom, "oneshot_abort")
                        return true
                    end
                end
            else
                local minDrop = math.max(0.5, (tonumber(hum.MaxHealth) or 100) * 0.02)
                if engagedLastHp == nil or hum.Health <= (engagedLastHp - minDrop) then
                    engagedLastHp = hum.Health
                    engagedLastDmgAt = now
                end
                local probeSec = math.max(0.3, tonumber(Config.get("rep_burst_probe_sec")) or 0.9)
                local stallSec = math.max(0.6, tonumber(Config.get("rep_burst_stall_sec")) or 1.8)
                local ttkSec = math.max(1.5, tonumber(Config.get("rep_burst_ttk_sec")) or 3.5)
                local abortReason = nil
                if elapsedStrike >= probeSec and hpDropRatio < 0.08 then
                    abortReason = "burst_probe_tank"
                elseif (now - engagedLastDmgAt) >= stallSec then
                    abortReason = "burst_stall"
                elseif elapsedStrike >= ttkSec and remHpRatio > 0.20 then
                    abortReason = "burst_ttk_cap"
                end
                if abortReason ~= nil then
                    local escapeFrom = hrp and hrp.Position or nil
                    RepService.recordTankPlayer(activeTarget, abortReason)
                    assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                    clearEngagement()
                    assassinState.performGhostEscape(escapeFrom, abortReason)
                    return true
                end
            end
        end
    end

    if not activeTarget then
        local nextPlr, nextCls = selectBestTarget(unlocked)
        if nextPlr then
            activeTarget = nextPlr
            engagedUserId = nextPlr.UserId
            engagedStartAt = now
            engagedLastDmgAt = now
            local hum = nextPlr.Character and nextPlr.Character:FindFirstChildOfClass("Humanoid")
            engagedLastHp = hum and hum.Health or nil
            emptySinceAt = 0
            assassinState.activeTier = (type(nextCls) == "table" and nextCls.tier) or "FULL_BURST"
            assassinState.activeAttackMode = (type(nextCls) == "table" and nextCls.attackMode) or "FULL_MIXED"
            assassinState.lastTargetName = nextPlr.Name
            assassinState.strikeCount = 0
            assassinState.strikeSentAt = 0
            assassinState.strikeStartHp = hum and hum.Health or 0
            assassinState.strikeStartMaxHp = hum and hum.MaxHealth or 100
        else
            if emptySinceAt == 0 then
                emptySinceAt = now
                if Config.get("rep_train_when_empty") ~= true
                    and Config.get("rep_ghost_escape") ~= false
                    and not Movement.isAtSkyPerch(80)
                then
                    assassinState.performGhostEscape(nil, "server_empty")
                end
            end
            local hopCd = math.max(3, tonumber(Config.get("rep_hop_cooldown")) or 45)
            if Config.get("rep_hop_when_empty") == true and (now - emptySinceAt) >= hopCd then
                emptySinceAt = now
                assassinState.stats.emptyHops = (tonumber(assassinState.stats.emptyHops) or 0) + 1
                TrainService.triggerServerHop("Rep Hunter: no targets", { preferHighPop = true, fallbackMode = "Any" })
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

    if not switchSyncReady then
        State.setDoing("Rep Hunter: Syncing PvP switches...", "Rep")
        return true
    end

    State.isCombatEngaged = true
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    TrainService.unequipDumbbellIfNeeded(true)
    positionForPvP(targetHrp)
    State.setCombatTarget(string.format("[%s] %s (%s)", tostring(assassinState.activeTier), activeTarget.Name, formatTargetHp(targetHum)))
    State.setDoing(string.format("Rep [%s]: %s", tostring(assassinState.activeTier), activeTarget.Name), "Rep")
    if assassinState.activeTier == "ONE_SHOT"
        and assassinState.strikeSentAt > 0
        and (now - assassinState.strikeSentAt) < 0.12
    then
        return true
    end
    local fired = attackPlayer(activeTarget, targetHrp, unlocked, {
        tier = assassinState.activeTier,
        attackMode = assassinState.activeAttackMode,
    })
    if (tonumber(fired) or 0) > 0 then
        assassinState.strikeCount = (assassinState.strikeCount or 0) + 1
        if assassinState.strikeSentAt == 0 then
            assassinState.strikeSentAt = now
            assassinState.strikeStartHp = targetHum.Health
            assassinState.strikeStartMaxHp = targetHum.MaxHealth
            engagedLastHp = targetHum.Health
            engagedLastDmgAt = now
        end
    end
    return true
end

function RepService.destroy()
    switchSyncGen = switchSyncGen + 1
    switchSyncReady = true
    if pvpNetState.remoteConn then
        pcall(function()
            pvpNetState.remoteConn:Disconnect()
        end)
        pvpNetState.remoteConn = nil
    end
    pvpNetState.boundRemote = nil
    pvpNetState.remoteHistory = {}
    pvpNetState.specialCdUntil = {}
    pvpNetState.lastSpecialKey = nil
    endCounter(false)
    if heroOppState.active then
        endHeroOpp(false)
    else
        heroOppState.target = nil
        heroOppState.returnCf = nil
        heroOppState.savedSwitches = nil
        heroOppState.hasCandidate = false
        heroOppState.cooldownUntil = 0
        heroOppState.lastScanAt = 0
    end
    heroOppState.strikeSentAt = 0
    heroOppState.strikeStartHp = 0
    heroOppState.attackMode = "FS_FAST"
    heroOppState.nemesisLastScanAt = 0
    heroOppState.nemesisCooldownUntil = 0
    heroOppState.nemesisHasCandidate = false
    clearEngagement()
    assassinState.tankCacheLoaded = false
    assassinState.tankCache = {}
    assassinState.activeTier = "IDLE"
    assassinState.activeAttackMode = "NONE"
    assassinState.lastTargetName = "None"
    assassinState.strikeCount = 0
    assassinState.strikeSentAt = 0
    assassinState.strikeStartHp = 0
    assassinState.strikeStartMaxHp = 100
    assassinState.lastQuickRecloakAt = 0
    assassinState.pendingEscape = false
    assassinState.escapeReason = nil
    assassinState.wasRepEnabled = false
    assassinState.stats.oneShotKills = 0
    assassinState.stats.burstKills = 0
    assassinState.stats.abortedTanks = 0
    assassinState.stats.ghostEscapes = 0
    assassinState.stats.emptyHops = 0
    assassinState.stats.dodgeAborts = 0
    lastSettingKey = nil
    emptySinceAt = 0
    blacklistUntil = {}
end

return RepService
