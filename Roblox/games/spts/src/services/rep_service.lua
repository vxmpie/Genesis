-- --- Services ---
local Players = game:GetService("Players")

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local RepIntel = require("services/rep_intel")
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
RepIntel.bind({
    blacklistUntil = blacklistUntil,
})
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
    startRep = 0,
    attackMode = "FS_FAST",
}
local assassinState = {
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
    autoPivotHandler = nil,
    pivotedTier = nil,
    lastSwitchResyncAt = 0,
    engagedStartRep = 0,
    lastAmbushCount = 0,
    idleDumbbellActive = false,
    hopState = "IDLE",
    approachReadyAt = 0,
    lastRepositionAt = 0,
    lastCframeMoveAt = 0,
    sniperOffset = nil,
    sniperOffsetTarget = nil,
    playerAddedConn = nil,
    joinedAt = os.clock(),
    resistanceBound = false,
    safeZoneUnshieldedSince = 0,
    lastSafeZoneRecenterAt = 0,
    sessionServerKills = 0,
    switchSyncConfirmed = true,
    failedAttempts = {},
    stats = {
        oneShotKills = 0,
        burstKills = 0,
        abortedTanks = 0,
        ghostEscapes = 0,
        emptyHops = 0,
        dodgeAborts = 0,
    },
}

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

assassinState.countServerVillains = function()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local total = 0
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local skipP = (skipFriends and State.isFriendCached(plr, false))
                or (skipAllies and KillLogService.isAllySquadMember(plr))
            if (not skipP) and State.getPlayerReputation(plr) < 0 then
                total = total + 1
            end
        end
    end
    return total
end

assassinState.countEngageableTargets = function(unlocked)
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local oneShotOnly = Config.get("rep_oneshot_only") == true
    local isRampage = (tostring(Config.get("rep_side") or "") == "All Players (Rampage)")
    local count = 0
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil)
                and (isRampage or not RepIntel.isOnRepKillCooldown(plr.UserId))
                and (not RepIntel.isOnTankCache(plr.UserId))
                and (not skipFriends or not State.isFriendCached(plr, true))
                and (not isAlly)
            then
                local rep = State.getPlayerReputation(plr)
                local side = tostring(Config.get("rep_side") or "Villain Farm")
                local sideOk = (side == "All Players (Rampage)")
                    or (side == "Hero Farm" and rep < 0)
                    or (side ~= "Hero Farm" and ((Config.get("rep_include_innocent") == false) and rep > 0 or rep >= 0))
                if sideOk and not RepIntel.isProtectedTarget(plr) then
                    local cls = RepIntel.classifyPvpTarget(plr, unlocked)
                    if cls.tier == "ONE_SHOT" or (not oneShotOnly and cls.tier == "FULL_BURST") then
                        count = count + 1
                    end
                end
            end
        end
    end
    return count
end

assassinState.verifySafeZoneShield = function(now)
    local curNow = tonumber(now) or os.clock()
    if State.isDead == true or not Movement.isInSafeZone() then
        assassinState.safeZoneUnshieldedSince = 0
        return true
    end
    local myChar = State.getCharacter()
    local hasShield = (myChar ~= nil and (myChar:FindFirstChild("SafeZoneShield") ~= nil or myChar:FindFirstChildOfClass("ForceField") ~= nil)) == true
    if hasShield then
        assassinState.safeZoneUnshieldedSince = 0
        return true
    end
    if assassinState.safeZoneUnshieldedSince == 0 then
        assassinState.safeZoneUnshieldedSince = curNow
    end
    local myHrp = State.getHRP()
    local nearThreat = false
    if myHrp then
        local skipFriends = Config.get("rep_skip_friends") ~= false
        local skipAllies = Config.get("rep_skip_allies") ~= false
        for _, other in ipairs(Players:GetPlayers()) do
            if other ~= LocalPlayer then
                local skipO = (skipFriends and State.isFriendCached(other, false))
                    or (skipAllies and KillLogService.isAllySquadMember(other))
                if not skipO then
                    local oChar = other.Character
                    local oHum = oChar and oChar:FindFirstChildOfClass("Humanoid")
                    local oHrp = oChar and oChar:FindFirstChild("HumanoidRootPart")
                    if oHum and oHrp and oHum.Health > 0 and (oHrp.Position - myHrp.Position).Magnitude <= 120 then
                        nearThreat = true
                        break
                    end
                end
            end
        end
    end
    if nearThreat then
        assassinState.safeZoneUnshieldedSince = 0
        State.isRepSafeZoneStaging = false
        Movement.tpToSkyPerch({ emergency = true })
        Watcher.recordAction("REP_SHIELD", "SafeZoneShield desync with nearby player (<=120m); escaping to Sky Perch + hopping")
        TrainService.triggerServerHop("SafeZone Shield Desync", { emergency = true, safeZoneStage = false })
        return false
    end
    if (curNow - assassinState.safeZoneUnshieldedSince) > 0.6 and (curNow - (assassinState.lastSafeZoneRecenterAt or 0)) >= 1.5 then
        assassinState.lastSafeZoneRecenterAt = curNow
        Movement.tpToSafeZone({ emergency = true })
    end
    return true
end

assassinState.ensurePlayerAddedWatcher = function()
    if assassinState.playerAddedConn ~= nil then
        return
    end
    local function maybeExtendEmptyWait(plr)
        if not plr or plr == LocalPlayer or plr.Parent ~= Players then
            return
        end
        if emptySinceAt <= 0 or Config.get("rep_enabled") ~= true then
            return
        end
        local skipFriends = Config.get("rep_skip_friends") ~= false
        local skipAllies = Config.get("rep_skip_allies") ~= false
        if (skipFriends and State.isFriendCached(plr, false))
            or (skipAllies and KillLogService.isAllySquadMember(plr))
            or RepIntel.isOnTankCache(plr.UserId)
        then
            return
        end
        local side = tostring(Config.get("rep_side") or "Villain Farm")
        if side ~= "All Players (Rampage)" and RepIntel.isOnRepKillCooldown(plr.UserId) then
            return
        end
        local rep = State.getPlayerReputation(plr)
        local sideMatch = (side == "All Players (Rampage)")
            or (side == "Hero Farm" and rep < 0)
            or (side ~= "Hero Farm" and ((Config.get("rep_include_innocent") == false) and rep > 0 or rep >= 0))
        if not sideMatch then
            return
        end
        local intel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(plr) or nil
        if type(intel) == "table" then
            if intel.isGlassCannon == true
                or (tonumber(intel.observedDmg) or 0) > 0
                or (intel.powerRatio ~= nil and intel.powerRatio >= 1.25)
                or (intel.lbPlace ~= nil and tonumber(intel.lbPlace) <= 100 and intel.isPowerBoard ~= false)
            then
                return
            end
        end
        emptySinceAt = math.min(os.clock(), emptySinceAt + 2.0)
    end
    local ok, conn = pcall(function()
        return Players.PlayerAdded:Connect(function(plr)
            if not plr or plr == LocalPlayer then
                return
            end
            if emptySinceAt > 0 and Config.get("rep_enabled") == true then
                maybeExtendEmptyWait(plr)
                task.delay(0.4, function()
                    maybeExtendEmptyWait(plr)
                end)
            end
        end)
    end)
    if ok and conn then
        assassinState.playerAddedConn = conn
    end
end

assassinState.performGhostEscape = function(fromPos, reason)
    endSoulAttack()
    endKillingIntent()
    if State.isDead == true then
        return false
    end
    if Config.get("rep_ghost_escape") == false and reason ~= "low_hp_abort" and reason ~= "server_resisted" then
        if type(TrainService.requestImmediateRecloak) == "function" then
            pcall(TrainService.requestImmediateRecloak)
        end
        return false
    end
    local aliveStatus = (type(TrainService.getAliveInsuranceStatus) == "function")
        and TrainService.getAliveInsuranceStatus() or nil
    local aliveDefcon = (type(aliveStatus) == "table" and tonumber(aliveStatus.defcon)) or 0
    local useSafeZoneEscape = (Config.get("rep_safezone_staging") ~= false)
        or ((type(TrainService.hasDeadlyApexInServer) == "function") and (TrainService.hasDeadlyApexInServer() == true))
        or (aliveDefcon == 1)
    if useSafeZoneEscape then
        Movement.tpToSafeZone({ emergency = true })
        State.isRepSafeZoneStaging = true
        assassinState.verifySafeZoneShield(os.clock())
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
        Watcher.recordAction("REP_GHOST", "SafeZone Escape (" .. tostring(reason or "done") .. ")")
        return true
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
        local dy = math.random(260, 420)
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
RepService.classifyPvpTarget = RepIntel.classifyPvpTarget

local function formatTargetHp(hum)
    local hp = hum and tonumber(hum.Health) or 0
    local humMax = (hum and tonumber(hum.MaxHealth) and hum.MaxHealth > 0) and hum.MaxHealth or 1
    local pct = math.clamp(math.floor((hp / humMax) * 100 + 0.5), 0, 100)
    local realMax = State.getPlayerRealMaxHp(hum)
    return string.format("%d%% / %s", pct, State.formatNumber(realMax > 0 and realMax or 100))
end

local function isHeroOppTierEligible()
    local targetTier = math.clamp(math.floor(tonumber(Config.get("rep_hero_target_tier")) or 10), 1, 22)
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
    local targetTier = math.clamp(math.floor(tonumber(Config.get("rep_hero_target_tier")) or 10), 1, 22)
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
        assassinState.switchSyncConfirmed = true
        return
    end
    switchSyncReady = false
    assassinState.switchSyncConfirmed = false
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
        local confirmed = false
        local confirmDeadline = os.clock() + 0.45
        while myGen == switchSyncGen and os.clock() < confirmDeadline do
            local curData = State.getClientData()
            local curSettings = type(curData) == "table" and curData.Settings or nil
            if type(curSettings) == "table"
                and curSettings.DmgHeroes == wantHeroes
                and curSettings.DmgVillains == wantVillains
                and curSettings.DmgInnocents == wantInnocents
            then
                confirmed = true
                break
            end
            task.wait(0.05)
        end
        if myGen == switchSyncGen then
            assassinState.switchSyncConfirmed = confirmed
            switchSyncReady = true
        end
    end)
end

function RepService.restoreSafeDamageSwitches()
    lastSettingKey = nil
    applyDamageSwitches(false, true, false)
end

function RepService.setAutoPivotHandler(fn)
    assassinState.autoPivotHandler = (type(fn) == "function") and fn or nil
end

local function areHeroDamageSwitchesConfirmed()
    local data = State.getClientData()
    local settings = type(data) == "table" and data.Settings or nil
    return type(settings) == "table"
        and settings.DmgHeroes == false
        and settings.DmgInnocents == false
        and settings.DmgVillains == true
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
    State.isRepAmbushing = false
    activeTarget = nil
    engagedUserId = nil
    engagedStartAt = 0
    engagedLastHp = nil
    engagedLastDmgAt = 0
    assassinState.engagedStartRep = 0
    assassinState.idleDumbbellActive = false
    assassinState.activeTier = "IDLE"
    assassinState.activeAttackMode = "NONE"
    assassinState.strikeCount = 0
    assassinState.strikeSentAt = 0
    assassinState.strikeStartHp = 0
    assassinState.strikeStartMaxHp = 100
    assassinState.pendingEscape = false
    assassinState.escapeReason = nil
    assassinState.approachReadyAt = 0
    assassinState.lastRepositionAt = 0
    assassinState.sniperOffset = nil
    assassinState.sniperOffsetTarget = nil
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
                heroOppState.hasCandidate = RepIntel.findHeroOppCandidate(Registry.getUnlockedSkills()) ~= nil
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
                heroOppState.nemesisHasCandidate = (RepIntel.findNemesisBountyCandidate(Registry.getUnlockedSkills()) ~= nil)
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
    if RepIntel.isProtectedTarget(attackerPlr) or State.isDead then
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
    local safePart = Registry.getSafeZonePart()
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local prioritizeRevenge = Config.get("rep_prioritize_revenge") == true
    local oneShotOnly = Config.get("rep_oneshot_only") == true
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
            if (not blUntil or now >= blUntil) and (isRampage or not RepIntel.isOnRepKillCooldown(plr.UserId)) and (not skipFriends or not State.isFriendCached(plr, true)) and (not isAlly) then
                local rep = RepService.getPlayerReputation(plr)
                if matchesSide(rep) and not RepIntel.isProtectedTarget(plr) then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    local hrp = char and char:FindFirstChild("HumanoidRootPart")
                    if hum and hrp then
                        local cls = RepService.classifyPvpTarget(plr, unlocked)
                        if cls.tier ~= "HARD_SKIP" and (not oneShotOnly or cls.tier == "ONE_SHOT") then
                            local tierRank = (cls.tier == "ONE_SHOT") and 1 or 2
                            local dist = myHrp and (hrp.Position - myHrp.Position).Magnitude or 0
                            local realMax = State.getPlayerRealMaxHp(hum)
                            local safePenalty = (safePart and (hrp.Position - safePart.Position).Magnitude <= 60) and 250 or 0
                            local repBonus = 0
                            if rep <= -1000 then
                                repBonus = -math.min(600, 300 + (math.abs(rep) * 0.1))
                            elseif rep <= -100 then
                                repBonus = -120
                            end
                            local score = (realMax > 0 and realMax or 100) + (dist * 0.25) + safePenalty + repBonus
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

local function countSafeZoneAmbushTargets(unlocked)
    local now = os.clock()
    local skipFriends = Config.get("rep_skip_friends") ~= false
    local skipAllies = Config.get("rep_skip_allies") ~= false
    local oneShotOnly = Config.get("rep_oneshot_only") == true
    local isRampage = (tostring(Config.get("rep_side") or "") == "All Players (Rampage)")
    local count = 0
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local blUntil = blacklistUntil[plr.UserId]
            local isAlly = skipAllies and KillLogService.isAllySquadMember(plr)
            if (not blUntil or now >= blUntil)
                and (isRampage or not RepIntel.isOnRepKillCooldown(plr.UserId))
                and (not RepIntel.isOnTankCache(plr.UserId))
                and (not skipFriends or not State.isFriendCached(plr, true))
                and (not isAlly)
            then
                local rep = RepService.getPlayerReputation(plr)
                if matchesSide(rep) and RepIntel.isProtectedTarget(plr) then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    if (not char) or (not hum) or hum.Health <= 0 then
                        local intel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(plr) or nil
                        local isApexDead = (type(intel) == "table" and (
                            intel.isGlassCannon == true
                            or (tonumber(intel.observedDmg) or 0) > 0
                            or (intel.powerRatio ~= nil and intel.powerRatio >= 1.25)
                            or (intel.lbPlace ~= nil and tonumber(intel.lbPlace) <= 100 and intel.isPowerBoard ~= false)
                        )) or ((type(KillLogService.isNemesis) == "function") and (select(1, KillLogService.isNemesis(plr)) == true))
                            or RepIntel.isGuardianTrap(plr)
                        if not isApexDead then
                            count = count + 1
                        end
                    else
                        local cls = RepService.classifyPvpTarget(plr, unlocked, {
                            ignoreProtected = true,
                            skipBystanderCheck = true,
                        })
                        if cls.tier == "ONE_SHOT" or (not oneShotOnly and cls.tier == "FULL_BURST") then
                            count = count + 1
                        end
                    end
                end
            end
        end
    end
    return count
end

-- --- PvP Positioning & Attack ---
local function positionForPvP(targetHrp)
    local mode = tostring(Config.get("rep_position_mode") or "Natural Sniper")
    local now = os.clock()
    local myHrp = State.getHRP()
    local curDist = myHrp and (targetHrp.Position - myHrp.Position).Magnitude or 9999
    if curDist > 900 then
        return false, "unreachable"
    end
    if mode == "Natural Sniper" then
        local safePart = Registry.getSafeZonePart()
        if assassinState.sniperOffset ~= nil and safePart ~= nil then
            if Movement.isInsideBox(targetHrp.Position + assassinState.sniperOffset, safePart, 4.0) then
                assassinState.sniperOffset = nil
            end
        end
        if curDist >= 30 and curDist <= 105 and (now - (assassinState.lastRepositionAt or 0)) < 0.45 and assassinState.sniperOffset ~= nil then
            return true
        end
        local targetKey = activeTarget or targetHrp
        if assassinState.sniperOffset == nil or assassinState.sniperOffsetTarget ~= targetKey then
            local skipFriends = Config.get("rep_skip_friends") ~= false
            local skipAllies = Config.get("rep_skip_allies") ~= false
            local bestOffset = nil
            local bestClearScore = -1
            for _ = 1, 4 do
                local angle = math.random() * math.pi * 2
                local dist = math.random(45, 82)
                local dy = math.random(22, 46)
                local off = Vector3.new(math.cos(angle) * dist, dy, math.sin(angle) * dist)
                local candPos = targetHrp.Position + off
                local inSafe = safePart ~= nil and Movement.isInsideBox(candPos, safePart, 4.0)
                if not inSafe then
                    local minWitnessDist = 9999
                    for _, other in ipairs(Players:GetPlayers()) do
                        if other ~= LocalPlayer and other ~= activeTarget then
                            local skipO = (skipFriends and State.isFriendCached(other, false))
                                or (skipAllies and KillLogService.isAllySquadMember(other))
                            if not skipO then
                                local oHrp = other.Character and other.Character:FindFirstChild("HumanoidRootPart")
                                if oHrp then
                                    local d = (oHrp.Position - candPos).Magnitude
                                    if d < minWitnessDist then
                                        minWitnessDist = d
                                    end
                                end
                            end
                        end
                    end
                    if minWitnessDist > bestClearScore then
                        bestClearScore = minWitnessDist
                        bestOffset = off
                    end
                end
            end
            assassinState.sniperOffset = bestOffset or Vector3.new(58, 32, 0)
            assassinState.sniperOffsetTarget = targetKey
        end
        local perchPos = targetHrp.Position + assassinState.sniperOffset
        local clampedCf = (type(Movement.clampToWorldBounds) == "function")
            and Movement.clampToWorldBounds(CFrame.new(perchPos))
            or CFrame.new(perchPos)
        Movement.setNoclip(false)
        Movement.tpTo(CFrame.new(clampedCf.Position, targetHrp.Position), { skyPlatform = true, forceGhostStep = true })
        assassinState.lastRepositionAt = now
        assassinState.lastCframeMoveAt = now
        return true
    end
    if mode == "Hover Above" then
        local height = tonumber(Config.get("cb_hover_height")) or 26
        Movement.setNoclip(false)
        Movement.tpTo(CFrame.new(targetHrp.Position + Vector3.new(0, height, 0)), { skyPlatform = true, forceGhostStep = true })
        assassinState.lastRepositionAt = now
        assassinState.lastCframeMoveAt = now
        return true
    end
    local behindCf = targetHrp.CFrame * CFrame.new(0, 0, 3.2)
    Movement.setNoclip(false)
    Movement.tpTo(CFrame.new(behindCf.Position, targetHrp.Position), { skyPlatform = true, forceGhostStep = true })
    assassinState.lastRepositionAt = now
    assassinState.lastCframeMoveAt = now
    return true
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
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local soulRange = math.min(500, pp / 10000)
    local hasForceField = myChar ~= nil and myChar:FindFirstChildOfClass("ForceField") ~= nil
    if hasForceField then
        return 0
    end
    local targetHum = targetPlr and targetPlr.Character and targetPlr.Character:FindFirstChildOfClass("Humanoid") or nil
    local targetMaxHp = targetHum and State.getPlayerRealMaxHp(targetHum) or 0
    local targetIntel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(targetPlr) or nil
    local targetInvis = tonumber(targetPlr and targetPlr:GetAttribute("SPTS_Invisible")) or 0
    local targetIntelPP = (type(targetIntel) == "table" and tonumber(targetIntel.pp)) or 0
    local targetKnownPP = math.max(targetInvis, targetIntelPP)
    local skillsFired = 0
    local tier = (type(tierOpts) == "table" and type(tierOpts.tier) == "string" and tierOpts.tier ~= "")
        and tierOpts.tier
        or "FULL_BURST"
    local attackMode = (type(tierOpts) == "table" and type(tierOpts.attackMode) == "string" and tierOpts.attackMode ~= "")
        and tierOpts.attackMode
        or "FULL_MIXED"
    local isPpOnlyMode = (attackMode == "PP_MELT" or attackMode == "PP_FAST")
    local posMode = tostring(Config.get("rep_position_mode") or "Natural Sniper")
    local isHoverStance = posMode == "Hover Above"
        or posMode == "Natural Sniper"
        or State.combatStance == "Hover Above"

    local function tryFireSpecialSkills(capSkills)
        if skillsFired >= capSkills or dist > 600 or type(unlocked.SpecialSkills) ~= "table" then
            return
        end
        local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
        for _, skillId in ipairs(unlocked.SpecialSkills) do
            if skillsFired >= capSkills then
                break
            end
            local nowSpecial = os.clock()
            if (nowSpecial - lastSpecialCastAt) < 0.35 then
                break
            end
            local meta = Registry.getSpecialSkillMeta(skillId)
            if meta.selfTeleports ~= true then
                local pStat = tostring(meta.powerStat or "PP")
                local reqRatio = tonumber(meta.ratio) or 1
                local statOk = true
                if pStat == "FS" then
                    if isPpOnlyMode then
                        statOk = false
                    elseif targetMaxHp > 0 and myFS < (targetMaxHp * math.max(1.5, math.min(reqRatio, 5))) then
                        statOk = false
                    end
                elseif pStat == "PP" then
                    if targetKnownPP > 0 and pp < (targetKnownPP * math.max(1, math.min(reqRatio, 111))) then
                        statOk = false
                    end
                end
                local maxRange = tonumber(meta.clickRange) or 600
                local cdKey = meta.cdKey or ("Special_" .. tostring(skillId))
                local cdSec = (meta.cooldown or Registry.getSpecialSkillCooldown(skillId)) * speedMult
                local serverUntil = pvpNetState.specialCdUntil[cdKey] or 0
                if statOk then
                    if dist <= maxRange and nowSpecial >= serverUntil and (nowSpecial - (lastSkillAt[skillId] or 0)) >= cdSec then
                        if meta.faceTarget == true and myHrp and myHrp.Parent and targetHrp and targetHrp.Parent then
                            local lookAt = Vector3.new(targetHrp.Position.X, myHrp.Position.Y, targetHrp.Position.Z)
                            if (lookAt - myHrp.Position).Magnitude > 0.1 then
                                myHrp.CFrame = CFrame.lookAt(myHrp.Position, lookAt)
                            end
                        end
                        local targetArg
                        if meta.mode == "Cookie" then
                            targetArg = nil
                        elseif meta.mode == "Nutcracker" then
                            local rawSpeed = tonumber(meta.projectileSpeed)
                            local projSpeed = (rawSpeed and rawSpeed > 0) and rawSpeed or 110
                            local rawStart = tonumber(meta.startAfter)
                            local startAfter = (rawStart and rawStart > 0) and rawStart or 0.31
                            local travelSec = math.clamp(startAfter + (dist / projSpeed), 0.1, 1.5)
                            local vel = targetHrp.AssemblyLinearVelocity
                            local lead = (typeof(vel) == "Vector3") and (Vector3.new(vel.X, 0, vel.Z) * travelSec) or Vector3.zero
                            if lead.Magnitude > 28 then
                                lead = lead.Unit * 28
                            end
                            targetArg = targetHrp.Position + lead
                        elseif meta.aimPoint == true then
                            targetArg = targetPos
                        else
                            targetArg = targetPlr
                        end
                        pvpNetState.lastSpecialKey = cdKey
                        if firePvpRemote({ "Skill_Special", skillId, targetArg }, true) then
                            lastSkillAt[skillId] = nowSpecial
                            lastSpecialCastAt = nowSpecial
                            skillsFired = skillsFired + 1
                        end
                    end
                end
            end
        end
    end

    if tier == "ONE_SHOT" then
        if isPpOnlyMode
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
            if skillsFired > 0 then
                return skillsFired
            end
        end

        if skillsFired < 2
            and dist <= 600
            and unlocked.SwordRain
            and isSkillReady("SwordRain")
            and (isPpOnlyMode or (targetKnownPP > 0 and pp > targetKnownPP))
        then
            if firePvpRemote({ "Skill_SwordRain", targetPlr }, true) then
                markSkillUsed("SwordRain")
                skillsFired = skillsFired + 1
            end
        end

        if skillsFired < 2 then
            tryFireSpecialSkills(2)
        end

        if isPpOnlyMode then
            return skillsFired
        end

        if skillsFired < 2 and dist <= 600 and unlocked.QuickSlash and isSkillReady("QuickSlash") then
            if firePvpRemote({ "Skill_QuickSlash", targetPlr }, true) then
                markSkillUsed("QuickSlash")
                skillsFired = skillsFired + 1
            end
        end

        if skillsFired < 2 and dist <= 600 and unlocked.BulletPunch and isSkillReady("BulletPunch") then
            local nextHand = (punchHand == "Left") and "Right" or "Left"
            if firePvpRemote({ "Skill_BulletPunch", nextHand, targetPos }, true) then
                punchHand = nextHand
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
            if dist <= 10 then
                local nextHand = (punchHand == "Left") and "Right" or "Left"
                if firePvpRemote({ "Skill_Punch", nextHand }, false) then
                    punchHand = nextHand
                    markSkillUsed("Punch")
                    skillsFired = skillsFired + 1
                end
            else
                State.recordPunchReachBlocked()
            end
        end

        return skillsFired
    end

    local maxSkills = 3

    if dist > 30 and counter.killingIntentActive then
        endKillingIntent()
    elseif unlocked.KillingIntent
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

    if (not isPpOnlyMode) and skillsFired < maxSkills and dist <= 600 and unlocked.SlamHammer and isSkillReady("SlamHammer") then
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

    if (not isPpOnlyMode) and skillsFired < maxSkills and dist <= 600 and unlocked.DragonBreath and isSkillReady("DragonBreath") then
        if firePvpRemote({ "Skill_DragonBreath", targetPlr }, true) then
            markSkillUsed("DragonBreath")
            skillsFired = skillsFired + 1
        end
    end

    if (not isPpOnlyMode) and skillsFired < maxSkills and dist <= 600 and unlocked.QuickSlash and isSkillReady("QuickSlash") then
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

    if skillsFired < maxSkills then
        tryFireSpecialSkills(maxSkills)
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

    if (not isPpOnlyMode) and skillsFired < maxSkills and dist <= 600 and unlocked.SpherePunch and isSkillReady("SpherePunch") then
        if firePvpRemote({ "Skill_SpherePunch", targetPos }, true) then
            markSkillUsed("SpherePunch")
            skillsFired = skillsFired + 1
        end
    end

    if (not isPpOnlyMode) and skillsFired < maxSkills and dist <= 600 and unlocked.BulletPunch and isSkillReady("BulletPunch") then
        local nextHand = (punchHand == "Left") and "Right" or "Left"
        if firePvpRemote({ "Skill_BulletPunch", nextHand, targetPos }, true) then
            punchHand = nextHand
            markSkillUsed("BulletPunch")
            skillsFired = skillsFired + 1
        end
    end

    if (not isPpOnlyMode)
        and skillsFired < maxSkills
        and unlocked.Punch
        and (not isHoverStance)
        and (not soulAttacking)
        and (not State.isSoulAttacking)
        and isSkillReady("Punch")
    then
        if dist <= 10 then
            local nextHand = (punchHand == "Left") and "Right" or "Left"
            if firePvpRemote({ "Skill_Punch", nextHand }, false) then
                punchHand = nextHand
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
RepService.isPlayerOnTankCache = RepIntel.isOnTankCache

function RepService.recordTankPlayer(plr, reason)
    if not plr then
        return
    end
    RepIntel.recordTankCache(plr.UserId, reason)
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
        tankCacheCount = tonumber(RepIntel.getTankCacheCount()) or 0,
    }
end

function RepService.getHeroGrindStats()
    local rollup = RepIntel.getHeroSessionRollup()
    local bonus = State.getReputationBonusInfo() or {}
    local curTier = tonumber(bonus.tier) or 0
    local targetTier = math.clamp(math.floor(tonumber(Config.get("rep_hero_target_tier")) or 10), 1, 22)
    local curRep = math.max(0, tonumber(State.getStat("Reputation")) or tonumber(State.getStat("Rep")) or 0)
    local targetEntry = (type(State.HERO_REP_TIERS) == "table") and State.HERO_REP_TIERS[targetTier] or nil
    local targetReq = targetEntry and (tonumber(targetEntry.req) or 0) or 0
    local repNeeded = math.max(0, targetReq - curRep)
    local repPerHr = tonumber(rollup and rollup.repPerHr) or 0
    local etaSec = (repNeeded > 0 and repPerHr > 0) and math.floor((repNeeded / repPerHr) * 3600 + 0.5) or 0
    local etaText = "--"
    if repNeeded <= 0 then
        etaText = "REACHED"
    elseif etaSec > 0 then
        etaText = State.formatDuration(etaSec)
    end
    local poolSize = (type(TrainService.getHighPopPoolSize) == "function") and (tonumber(TrainService.getHighPopPoolSize()) or 0) or 0
    return {
        kills1h = tonumber(rollup and rollup.kills1h) or 0,
        repPerHr = repPerHr,
        curTier = curTier,
        targetTier = targetTier,
        repNeeded = repNeeded,
        etaSec = etaSec,
        etaText = etaText,
        ambushCount = tonumber(assassinState.lastAmbushCount) or 0,
        idleDumbbellActive = assassinState.idleDumbbellActive == true,
        hopState = tostring(assassinState.hopState or "IDLE"),
        poolSize = poolSize,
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
    local cooldown24h = RepIntel.getRepKillCooldownCount()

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
            if (not blUntil or now >= blUntil) and (isRampage or not RepIntel.isOnRepKillCooldown(plr.UserId)) and (not skipFriends or not State.isFriendCached(plr, true)) and not isAlly then
                if matchesSide(rep) and not RepIntel.isProtectedTarget(plr) then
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
        tankCached = RepIntel.getTankCacheCount(),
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
    local text = string.format(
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
    local okHs, hs = pcall(RepService.getHeroGrindStats)
    if okHs and type(hs) == "table" then
        local dbTag = hs.idleDumbbellActive and " [Dumbbell]" or ""
        text = text .. string.format(
            "\nHero Grind: +%s Rep/hr | %d kills (1h) | ETA Tier %d: %s | Pool: %d | %s%s",
            State.formatNumber(tonumber(hs.repPerHr) or 0),
            tonumber(hs.kills1h) or 0,
            tonumber(hs.targetTier) or 10,
            tostring(hs.etaText or "--"),
            tonumber(hs.poolSize) or 0,
            tostring(hs.hopState or "IDLE"),
            dbTag
        )
    end
    return text
end

function RepService.isYieldingToPeriodicQuest()
    if Config.get("rep_enabled") ~= true or Config.get("rep_yield_to_periodic_quests") == false then
        return false
    end
    if type(QuestService.hasActionablePeriodicQuest) ~= "function" then
        return false
    end
    return select(1, QuestService.hasActionablePeriodicQuest()) == true
end

assassinState.canChainNextOneShot = function(unlocked)
    local aliveStatus = (type(TrainService.getAliveInsuranceStatus) == "function")
        and TrainService.getAliveInsuranceStatus() or nil
    local aliveDefcon = (type(aliveStatus) == "table" and tonumber(aliveStatus.defcon)) or 0
    local hasDeadlyApex = (type(TrainService.hasDeadlyApexInServer) == "function")
        and (TrainService.hasDeadlyApexInServer() == true)
    if State.getHpPercent() < 80 or aliveDefcon == 1 or hasDeadlyApex then
        return false
    end
    local chainPlr, chainCls = selectBestTarget(unlocked)
    if chainPlr and type(chainCls) == "table" and chainCls.tier == "ONE_SHOT" then
        Watcher.recordAction("REP_CHAIN", "Chain-Kill -> " .. chainPlr.Name)
        return true
    end
    return false
end

assassinState.nextProbeAttempts = function(uid, now)
    local rec = assassinState.failedAttempts[uid]
    local attempts = (type(rec) == "table" and (now - (tonumber(rec.lastAt) or 0)) <= 120) and ((tonumber(rec.count) or 0) + 1) or 1
    assassinState.failedAttempts[uid] = { count = attempts, lastAt = now }
    return attempts
end

assassinState.markEmptyServerOutcome = function(unlocked, ambushCount)
    local engageableNow = assassinState.countEngageableTargets(unlocked)
    local totalEngageable = engageableNow + (tonumber(ambushCount) or countSafeZoneAmbushTargets(unlocked))
    if type(TrainService.markServerVillainOutcome) == "function" then
        TrainService.markServerVillainOutcome(game.JobId, totalEngageable, assassinState.sessionServerKills)
    end
end

-- --- Lifecycle & Main Step ---
function RepService.init()
    assassinState.joinedAt = os.clock()
    assassinState.sessionServerKills = 0
    if type(State.setResistanceHandler) == "function" then
        assassinState.resistanceBound = true
        State.setResistanceHandler(function(ev, _payload)
            local evName = tostring(ev or "server_resisted")
            if evName ~= "Warning_EnemyTooStrong_Handler" and evName ~= "SkillResistance_Handler" then
                return
            end
            if activeTarget ~= nil then
                local tPlr = activeTarget
                local tChar = tPlr.Character
                local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
                local escapeFrom = tHrp and tHrp.Position or nil
                RepService.recordTankPlayer(tPlr, evName)
                assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                clearEngagement()
                assassinState.performGhostEscape(escapeFrom, "server_resisted")
                Watcher.recordAction("REP_ABORT", "0ms Server Tank Abort on " .. tostring(tPlr.Name) .. " (" .. evName .. ")")
            elseif heroOppState.active == true and heroOppState.target ~= nil then
                local tPlr = heroOppState.target
                RepService.recordTankPlayer(tPlr, evName)
                assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                endHeroOpp(true)
                Watcher.recordAction("REP_OPP", "0ms Server Tank Abort on " .. tostring(tPlr.Name) .. " (" .. evName .. ")")
            end
        end)
    end
end

function RepService.step()
    if not assassinState.resistanceBound and type(State.setResistanceHandler) == "function" then
        local prevJoined = assassinState.joinedAt
        RepService.init()
        if prevJoined and prevJoined > 0 then
            assassinState.joinedAt = prevJoined
        end
    end
    assassinState.ensurePlayerAddedWatcher()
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
        elseif RepIntel.isProtectedTarget(cTarget) or not cHrp then
            endCounter(true)
            return false
        end

        if not switchSyncReady then
            State.setDoing("Counter: Syncing switches...", "Counter")
            return true
        end
        if Config.get("surv_counter_protect_good_rep") ~= false and not assassinState.switchSyncConfirmed then
            if (now - (assassinState.lastSwitchResyncAt or 0)) >= 0.8 then
                assassinState.lastSwitchResyncAt = now
                applyDamageSwitches(false, true, false)
            end
            State.setDoing("Counter: Confirming safe switches...", "Counter")
            return true
        end

        State.isCombatEngaged = true
        State.isCounterAttacking = true
        TrainService.unequipTrainingLocks()
        TrainService.unequipChainIfNeeded()
        TrainService.unequipDumbbellIfNeeded(true)
        local posOk = positionForPvP(cHrp)
        if posOk == false then
            endCounter(true)
            return false
        end
        State.setCombatTarget(string.format("[COUNTER] %s (%s)", cTarget.Name, formatTargetHp(cHum)))
        State.setDoing("Counter-Attack: " .. cTarget.Name, "Counter")
        if (now - (assassinState.lastCframeMoveAt or 0)) < 0.18 then
            return true
        end
        attackPlayer(cTarget, cHrp, unlocked, { tier = "FULL_BURST", attackMode = "FULL_MIXED" })
        return true
    end

    if counter.target == nil
        and Config.get("rep_enabled") ~= true
        and Config.get("surv_nemesis_auto_bounty") == true
        and now >= (heroOppState.nemesisCooldownUntil or 0)
    then
        local nemCand = RepIntel.findNemesisBountyCandidate(unlocked)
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
            local firstKillMin = tonumber(Config.get("rep_first_kill_min_sec")) or 8
            if (tonumber(State.repKills) or 0) == 0 and (now - (assassinState.joinedAt or now)) < firstKillMin then
                return false
            end
            local cand = RepIntel.findHeroOppCandidate(unlocked)
            if cand then
                local oppCls = RepService.classifyPvpTarget(cand, unlocked, { skipBystanderCheck = true })
                if type(oppCls) ~= "table" or oppCls.tier == "HARD_SKIP" then
                    heroOppState.hasCandidate = false
                else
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
                    heroOppState.startRep = tonumber(State.getStat("Reputation")) or 0
                    heroOppState.attackMode = oppCls.attackMode or "FS_FAST"
                    heroOppState.active = true
                    lastSettingKey = "HeroOpp"
                    applyDamageSwitches(false, true, false)
                    Watcher.recordAction("REP_OPP", "Sniping villain " .. cand.Name .. " for Good Rep")
                end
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
            elseif State.getHpPercent() < 65 then
                Watcher.recordAction("REP_OPP", "Aborted Hero Opp (HP < 65%)")
                endHeroOpp(true)
                return true
            elseif (not tPlr) or (not tPlr.Parent) or (not tChar) or (not tHum) or tHum.Health <= 0 then
                if tPlr and tHum and tHum.Health <= 0 then
                    local heroRepDelta = math.max(1, (tonumber(State.getStat("Reputation")) or 0) - (tonumber(heroOppState.startRep) or 0))
                    RepIntel.recordHeroSessionEvent(heroRepDelta, true)
                    assassinState.stats.oneShotKills = (tonumber(assassinState.stats.oneShotKills) or 0) + 1
                    assassinState.sessionServerKills = (tonumber(assassinState.sessionServerKills) or 0) + 1
                    State.recordRepKill()
                    RepIntel.recordRepKillCooldown(tPlr.UserId)
                    Watcher.recordAction("REP_OPP", "Eliminated villain " .. tPlr.Name .. " (+Good Rep)")
                end
                endHeroOpp(true)
                return false
            elseif RepIntel.isProtectedTarget(tPlr) or RepIntel.isGuardianTrap(tPlr) or (not tHrp) or RepIntel.hasApexBystander(tPlr, tHrp.Position) then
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
            if not switchSyncReady or not areHeroDamageSwitchesConfirmed() then
                if switchSyncReady and (now - (assassinState.lastSwitchResyncAt or 0)) >= 0.8 then
                    assassinState.lastSwitchResyncAt = now
                    applyDamageSwitches(false, true, false)
                end
                State.setDoing("Hero Opp: Locking Hero switches...", "Rep")
                return true
            end
            State.isCombatEngaged = true
            TrainService.unequipTrainingLocks()
            TrainService.unequipChainIfNeeded()
            TrainService.unequipDumbbellSoft()
            local posOk = positionForPvP(tHrp)
            if posOk == false then
                blacklistUntil[tPlr.UserId] = now + 45
                endHeroOpp(true)
                return false
            end
            State.setCombatTarget(string.format("[HERO-OPP] %s (%s)", tPlr.Name, formatTargetHp(tHum)))
            State.setDoing("Hero Rep Snipe: " .. tPlr.Name, "Rep")
            if (now - (assassinState.lastCframeMoveAt or 0)) < 0.18 then
                return true
            end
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
        State.isRepAmbushing = false
        State.isRepQuestDetour = false
        State.isRepSafeZoneStaging = false
        assassinState.idleDumbbellActive = false
        assassinState.lastAmbushCount = 0
        assassinState.hopState = "IDLE"
        emptySinceAt = 0
        return false
    end

    if activeTarget == nil and RepService.isYieldingToPeriodicQuest() then
        if assassinState.wasRepEnabled == true then
            assassinState.wasRepEnabled = false
            RepService.restoreSafeDamageSwitches()
        end
        clearEngagement()
        State.isRepAmbushing = false
        State.isRepSafeZoneStaging = false
        assassinState.idleDumbbellActive = false
        assassinState.lastAmbushCount = 0
        assassinState.hopState = "QUEST_YIELD"
        emptySinceAt = 0
        State.isRepQuestDetour = true
        return false
    end
    State.isRepQuestDetour = false

    if tostring(Config.get("rep_side") or "") == "Hero Farm" and Config.get("rep_auto_pivot_on_target") == true and State.isSaveLoaded() == true then
        local targetTier = math.clamp(math.floor(tonumber(Config.get("rep_hero_target_tier")) or 10), 1, 22)
        if isHeroOppTierEligible() then
            assassinState.pivotedTier = nil
        elseif assassinState.pivotedTier ~= targetTier then
            local bonus = State.getReputationBonusInfo() or {}
            local curTier = tonumber(bonus.tier) or targetTier
            assassinState.pivotedTier = targetTier
            Config.set("rep_enabled", false)
            clearEngagement()
            RepService.restoreSafeDamageSwitches()
            assassinState.wasRepEnabled = false
            assassinState.lastAmbushCount = 0
            assassinState.hopState = "PIVOTED"
            Watcher.recordAction("REP_PIVOT", string.format("Reached Hero Tier %d/%d; auto-pivoting to Best AFK", curTier, targetTier))
            if type(assassinState.autoPivotHandler) == "function" then
                pcall(assassinState.autoPivotHandler, curTier, targetTier)
            end
            return true
        end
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
        local escapeFrom = hrp and hrp.Position or (State.getHRP() and State.getHRP().Position or nil)
        if (not activeTarget.Parent) or (not char) or (not hum) or hum.Health <= 0 then
            local wasOneShot = (assassinState.activeTier == "ONE_SHOT")
            local targetDied = hum and hum.Health <= 0
            if targetDied then
                State.recordRepKill()
                assassinState.sessionServerKills = (tonumber(assassinState.sessionServerKills) or 0) + 1
                RepIntel.recordRepKillCooldown(activeTarget.UserId)
                if tostring(Config.get("rep_side") or "") == "Hero Farm" then
                    local repDelta = math.max(1, (tonumber(State.getStat("Reputation")) or 0) - (tonumber(assassinState.engagedStartRep) or 0))
                    RepIntel.recordHeroSessionEvent(repDelta, true)
                end
                if wasOneShot then
                    assassinState.stats.oneShotKills = (tonumber(assassinState.stats.oneShotKills) or 0) + 1
                else
                    assassinState.stats.burstKills = (tonumber(assassinState.stats.burstKills) or 0) + 1
                end
                Watcher.recordAction("REP", string.format("Eliminated %s [%s] (24h CD)", activeTarget.Name, tostring(assassinState.activeTier)))
            end
            clearEngagement()
            local chainedNext = targetDied and assassinState.canChainNextOneShot(unlocked) or false
            if (not chainedNext) and (targetDied or wasOneShot) then
                assassinState.performGhostEscape(escapeFrom, wasOneShot and "oneshot_kill" or "burst_kill")
                return true
            elseif (not chainedNext) and type(TrainService.requestImmediateRecloak) == "function" then
                pcall(TrainService.requestImmediateRecloak)
            end
        elseif RepIntel.isProtectedTarget(activeTarget) or not matchesSide(RepService.getPlayerReputation(activeTarget)) then
            clearEngagement()
            assassinState.performGhostEscape(escapeFrom, "target_safe")
        elseif State.getHpPercent() <= (tonumber(Config.get("rep_abort_hp_pct")) or 55) then
            RepService.recordTankPlayer(activeTarget, "low_hp_abort")
            assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
            clearEngagement()
            assassinState.performGhostEscape(escapeFrom, "low_hp_abort")
            return true
        elseif assassinState.strikeSentAt == 0 and engagedStartAt > 0 and (now - engagedStartAt) >= 3.0 then
            blacklistUntil[activeTarget.UserId] = now + 45
            Watcher.recordAction("REP_ABORT", "Unreachable/0-fire target " .. activeTarget.Name .. " (3s timeout)")
            clearEngagement()
            return false
        elseif engagedStartAt > 0 and (now - engagedStartAt) >= 8.0 then
            RepService.recordTankPlayer(activeTarget, "engagement_timeout")
            blacklistUntil[activeTarget.UserId] = now + 60
            assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
            clearEngagement()
            assassinState.performGhostEscape(escapeFrom, "engagement_timeout")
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
                        assassinState.activeAttackMode = (assassinState.activeAttackMode == "PP_FAST" or assassinState.activeAttackMode == "PP_MELT")
                            and "PP_MELT"
                            or "FULL_MIXED"
                        engagedLastHp = hum.Health
                        engagedLastDmgAt = now
                        Watcher.recordAction("REP", "Escalated " .. activeTarget.Name .. " ONE_SHOT -> FULL_BURST")
                    else
                        local attempts = assassinState.nextProbeAttempts(activeTarget.UserId, now)
                        if (hpDropRatio > 0 and hpDropRatio < 0.35) or attempts >= 2 then
                            RepService.recordTankPlayer(activeTarget, "oneshot_failed_tank")
                            assassinState.failedAttempts[activeTarget.UserId] = nil
                        else
                            blacklistUntil[activeTarget.UserId] = now + 20
                            Watcher.recordAction("REP_ABORT", "Missed 1-shot probe on " .. activeTarget.Name .. " (retry in 20s)")
                        end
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
                    local attempts = assassinState.nextProbeAttempts(activeTarget.UserId, now)
                    if abortReason ~= "burst_probe_tank" or (hpDropRatio > 0 and hpDropRatio < 0.35) or attempts >= 2 then
                        RepService.recordTankPlayer(activeTarget, abortReason)
                        assassinState.failedAttempts[activeTarget.UserId] = nil
                    else
                        blacklistUntil[activeTarget.UserId] = now + 20
                    end
                    assassinState.stats.abortedTanks = (tonumber(assassinState.stats.abortedTanks) or 0) + 1
                    clearEngagement()
                    assassinState.performGhostEscape(escapeFrom, abortReason)
                    return true
                end
            end
        end
    end

    if not activeTarget then
        local firstKillMin = tonumber(Config.get("rep_first_kill_min_sec")) or 8
        if (tonumber(State.repKills) or 0) == 0 and (now - (assassinState.joinedAt or now)) < firstKillMin then
            State.isCombatEngaged = false
            if Config.get("rep_safezone_staging") ~= false then
                State.isRepSafeZoneStaging = true
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone()
                end
                if not assassinState.verifySafeZoneShield(now) then
                    return true
                end
            end
            assassinState.hopState = "STAGING"
            State.setDoing(string.format("Rep Staging: Watchlist Guard (%ds)", math.max(1, math.ceil(firstKillMin - (now - (assassinState.joinedAt or now))))), "Rep")
            return true
        end
        local nextPlr, nextCls = selectBestTarget(unlocked)
        if nextPlr then
            activeTarget = nextPlr
            engagedUserId = nextPlr.UserId
            engagedStartAt = now
            engagedLastDmgAt = now
            local hum = nextPlr.Character and nextPlr.Character:FindFirstChildOfClass("Humanoid")
            engagedLastHp = hum and hum.Health or nil
            emptySinceAt = 0
            State.isRepAmbushing = false
            State.isRepSafeZoneStaging = false
            assassinState.idleDumbbellActive = false
            assassinState.lastAmbushCount = 0
            assassinState.hopState = "ENGAGED"
            assassinState.engagedStartRep = tonumber(State.getStat("Reputation")) or 0
            assassinState.activeTier = (type(nextCls) == "table" and nextCls.tier) or "FULL_BURST"
            assassinState.activeAttackMode = (type(nextCls) == "table" and nextCls.attackMode) or "FULL_MIXED"
            assassinState.lastTargetName = nextPlr.Name
            assassinState.strikeCount = 0
            assassinState.strikeSentAt = 0
            assassinState.strikeStartHp = hum and hum.Health or 0
            assassinState.strikeStartMaxHp = hum and hum.MaxHealth or 100
            assassinState.approachReadyAt = now + 0.18
            assassinState.sniperOffset = nil
            assassinState.sniperOffsetTarget = nil
        else
            if emptySinceAt == 0 then
                emptySinceAt = now
                if Config.get("rep_train_when_empty") ~= true
                    and Config.get("rep_ghost_escape") ~= false
                then
                    if Config.get("rep_safezone_staging") ~= false then
                        if not Movement.isInSafeZone() then
                            assassinState.performGhostEscape(nil, "server_empty")
                        end
                    elseif not Movement.isAtSkyPerch(80) then
                        assassinState.performGhostEscape(nil, "server_empty")
                    end
                end
            end
            local hopCd = math.max(3, tonumber(Config.get("rep_hop_cooldown")) or 12)
            if Config.get("rep_train_when_empty") == true then
                State.isRepAmbushing = false
                State.isRepSafeZoneStaging = false
                assassinState.idleDumbbellActive = false
                assassinState.lastAmbushCount = 0
                assassinState.hopState = "TRAIN_EMPTY"
                if Config.get("rep_hop_when_empty") == true and (now - emptySinceAt) >= hopCd then
                    assassinState.markEmptyServerOutcome(unlocked, nil)
                    if TrainService.triggerServerHop("Rep Hunter: no targets", { preferHighPop = true, fallbackMode = "High-Pop" }) == true then
                        emptySinceAt = now
                        assassinState.stats.emptyHops = (tonumber(assassinState.stats.emptyHops) or 0) + 1
                    end
                    return true
                end
                return false
            end
            State.isCombatEngaged = false
            local stageInSafeZone = (Config.get("rep_safezone_staging") ~= false)
            if stageInSafeZone then
                State.isRepSafeZoneStaging = true
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone()
                end
                if not assassinState.verifySafeZoneShield(now) then
                    return true
                end
            else
                State.isRepSafeZoneStaging = false
            end
            if (Config.get("rep_idle_dumbbell") ~= false) and TrainService.hasUnlockedDumbbell() == true then
                TrainService.pulseDumbbellLift()
                assassinState.idleDumbbellActive = true
            else
                assassinState.idleDumbbellActive = false
            end
            local ambushCount = countSafeZoneAmbushTargets(unlocked)
            assassinState.lastAmbushCount = ambushCount
            State.isRepAmbushing = (ambushCount > 0)
            local earlyCd = (tonumber(Config.get("rep_early_hop_sec")) ~= nil) and math.clamp(tonumber(Config.get("rep_early_hop_sec")), 2, 20) or hopCd
            local ambushCd = math.clamp(tonumber(Config.get("rep_safezone_ambush_sec")) or 10, 4, 30)
            local effectiveHopCd = (ambushCount > 0) and ambushCd or earlyCd
            local hopStreak = (type(TrainService.getRecentHopStreakCount) == "function")
                and (tonumber(TrainService.getRecentHopStreakCount(300)) or 0)
                or 0
            local breatherCd = (hopStreak >= 8) and math.max(effectiveHopCd, 7) or effectiveHopCd
            assassinState.hopState = (hopStreak >= 8 and (now - emptySinceAt) >= effectiveHopCd) and "BREATHER"
                or ((ambushCount > 0) and "AMBUSH" or "EARLY_HOP")
            if Config.get("rep_hop_when_empty") == true and (now - emptySinceAt) >= breatherCd then
                assassinState.markEmptyServerOutcome(unlocked, ambushCount)
                if TrainService.triggerServerHop("Rep Hunter: no targets", { preferHighPop = true, fallbackMode = "High-Pop" }) == true then
                    emptySinceAt = now
                    assassinState.stats.emptyHops = (tonumber(assassinState.stats.emptyHops) or 0) + 1
                end
                return true
            end
            if hopStreak >= 8 and (now - emptySinceAt) >= effectiveHopCd then
                State.setDoing(string.format("Rep Breather (Anti-277 %ds)", math.max(1, math.ceil(breatherCd - (now - emptySinceAt)))), "Rep")
            elseif ambushCount > 0 then
                State.setDoing(string.format("Rep Ambush (Dumbbell): %d in SafeZone (%ds)", ambushCount, math.floor(ambushCd)), "Rep")
            else
                State.setDoing(string.format("Rep Scan (Dumbbell): Early Hop (%ds)", math.floor(earlyCd)), "Rep")
            end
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

    if tostring(Config.get("rep_side") or "") == "Hero Farm" and not areHeroDamageSwitchesConfirmed() then
        if (now - (assassinState.lastSwitchResyncAt or 0)) >= 0.8 then
            assassinState.lastSwitchResyncAt = now
            lastSettingKey = nil
            syncDamageFilterSettings()
        end
        State.setDoing("Rep Hunter: Locking Hero switches...", "Rep")
        return true
    end

    if not switchSyncReady then
        State.setDoing("Rep Hunter: Syncing PvP switches...", "Rep")
        return true
    end
    if Config.get("rep_include_innocent") == false and not assassinState.switchSyncConfirmed then
        if (now - (assassinState.lastSwitchResyncAt or 0)) >= 0.8 then
            assassinState.lastSwitchResyncAt = now
            lastSettingKey = nil
            syncDamageFilterSettings()
        end
        State.setDoing("Rep Hunter: Confirming PvP switches...", "Rep")
        return true
    end

    State.isCombatEngaged = true
    State.isRepAmbushing = false
    State.isRepSafeZoneStaging = false
    assassinState.idleDumbbellActive = false
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    TrainService.unequipDumbbellSoft()
    local posOk = positionForPvP(targetHrp)
    if posOk == false then
        blacklistUntil[activeTarget.UserId] = now + 45
        Watcher.recordAction("REP_ABORT", "Skipped unreachable target (>900m) " .. activeTarget.Name)
        clearEngagement()
        return false
    end
    State.setCombatTarget(string.format("[%s] %s (%s)", tostring(assassinState.activeTier), activeTarget.Name, formatTargetHp(targetHum)))
    State.setDoing(string.format("Rep [%s]: %s", tostring(assassinState.activeTier), activeTarget.Name), "Rep")
    if (now - (assassinState.lastCframeMoveAt or 0)) < 0.18 then
        return true
    end
    if assassinState.strikeSentAt == 0 and (tonumber(assassinState.approachReadyAt) or 0) > now then
        return true
    end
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
    assassinState.switchSyncConfirmed = true
    if type(State.setResistanceHandler) == "function" then
        State.setResistanceHandler(nil)
    end
    assassinState.resistanceBound = false
    if pvpNetState.remoteConn then
        pcall(function()
            pvpNetState.remoteConn:Disconnect()
        end)
        pvpNetState.remoteConn = nil
    end
    if assassinState.playerAddedConn then
        pcall(function()
            assassinState.playerAddedConn:Disconnect()
        end)
        assassinState.playerAddedConn = nil
    end
    State.isRepQuestDetour = false
    State.isRepSafeZoneStaging = false
    assassinState.safeZoneUnshieldedSince = 0
    assassinState.lastSafeZoneRecenterAt = 0
    assassinState.sessionServerKills = 0
    assassinState.lastCframeMoveAt = 0
    assassinState.failedAttempts = {}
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
    RepIntel.reset()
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
    assassinState.pivotedTier = nil
    assassinState.lastSwitchResyncAt = 0
    assassinState.engagedStartRep = 0
    assassinState.lastAmbushCount = 0
    assassinState.idleDumbbellActive = false
    assassinState.lastRepositionAt = 0
    assassinState.hopState = "IDLE"
    State.isRepAmbushing = false
    assassinState.stats.oneShotKills = 0
    assassinState.stats.burstKills = 0
    assassinState.stats.abortedTanks = 0
    assassinState.stats.ghostEscapes = 0
    assassinState.stats.emptyHops = 0
    assassinState.stats.dodgeAborts = 0
    lastSettingKey = nil
    emptySinceAt = 0
    for k in pairs(blacklistUntil) do
        blacklistUntil[k] = nil
    end
end

return RepService
