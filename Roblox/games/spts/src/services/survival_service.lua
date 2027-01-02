-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)

-- --- Modules ---
local Config = require("config")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local LocalPlayer = Players.LocalPlayer
local INVIS_COOLDOWN = 6.0
local INVIS_REFRESH_COOLDOWN = 120.0
local AURA_COOLDOWN = 2.5
local AURA_BACKOFF_STEPS = { 3.5, 7.0, 15.0 }
local AURA_HIDDEN_RESET_SEC = 10.0
local SAFEZONE_EXIT_DEBOUNCE = 2.0
local PROX_DODGE_HOLD_SEC = 5.0

-- --- Module ---
local SurvivalService = {}
local ctx = nil
local tsState = nil

local function buildHopOpts(baseOpts)
    local out = {}
    if type(baseOpts) == "table" then
        for k, v in pairs(baseOpts) do
            out[k] = v
        end
    end
    if out.preferHighPop == nil and Config.get("rep_enabled") == true then
        out.preferHighPop = true
        out.fallbackMode = "High-Pop"
    end
    return out
end

local lastInvisAt = 0
local lastInvisRefreshAt = 0
local lastAuraAt = 0
local auraConcealAttempts = 0
local auraBackoffUntil = 0
local auraHiddenSince = 0
local lastAuraChar = nil
local lastExitSafeZoneAt = 0
local lastRespawnAt = 0
local proxDodgeUntil = 0
local proxWaitStartedAt = 0
local proxLoopCount = 0
local proxLoopWindowStart = 0
local rejoinBlockerInstalled = false
local cachedResetTimerConn = nil
local lastAuraCheckAt = 0
local evadeState = {
    reason = nil,
    killLogUntil = 0,
    lowHpUntil = 0,
}
evadeState.ensureChainUnequippedEmergency = function()
    if not (ctx and ctx.gear) then
        return true
    end
    local char = State.getCharacter()
    local hasTool = char ~= nil and char:FindFirstChild("BTWeight") ~= nil
    if ctx.gear.getLiveBTChainTier() > 0 or ctx.gear.getAppliedChainIdx() > 0 or hasTool then
        return ctx.gear.applyBodyChainNow(0, "emergency") == true
    end
    return true
end
local farmZoneSidestepHandler = nil
local wasDead = false
local lastInputPingAt = 0
local staffCache = {}
local staffPending = {}

function SurvivalService.resetProxDodgeOnHopFail()
    proxDodgeUntil = 0
    State.isProxDodgeActive = false
    proxWaitStartedAt = 0
end

-- --- Survival, Proximity Defense, Boot Notices & Stealth ---
function SurvivalService.requestImmediateRecloak()
    lastInvisAt = 0
end

function SurvivalService.setProxDodgeHold(durationSec, reason)
    evadeState.ensureChainUnequippedEmergency()
    local dur = math.clamp(tonumber(durationSec) or 10.0, 2.0, 60.0)
    local now = os.clock()
    proxDodgeUntil = math.max(proxDodgeUntil, now + dur)
    State.isProxDodgeActive = true
    if proxWaitStartedAt <= 0 then
        proxWaitStartedAt = now
    end
    if reason then
        Watcher.recordAction("PROX", tostring(reason))
    end
end


function SurvivalService.setFarmZoneSidestepHandler(fn)
    farmZoneSidestepHandler = type(fn) == "function" and fn or nil
end

function SurvivalService.panicSafeZone()
    evadeState.ensureChainUnequippedEmergency()
    Config.set("pause_all", true)
    State.setPaused(true)
    Movement.tpToSafeZone({ emergency = true })
    State.setDoing("Panic SafeZone (Paused)", "Panic")
    Watcher.recordAction("PANIC", "Emergency Panic SafeZone triggered")
    ctx.notify("Panic SafeZone", "Automation paused & warped to SafeZone", 3, "shield")
end

function SurvivalService.classifyPlayerThreat(plr)
    if (not plr) or plr == LocalPlayer or State.isFriendCached(plr, false) or KillLogService.isAllySquadMember(plr) then
        return "ALLY"
    end
    local isVillain = (State.getPlayerReputation(plr) < 0)
    local isBlackListed = KillLogService.isBlackListed(plr)
    local isEnemySquad = KillLogService.isEnemySquadMember(plr)
    local isRevenge = KillLogService.isRevengeTarget(plr)
    local isHostile = isVillain or isBlackListed or isEnemySquad or isRevenge
    local myPP = tonumber(State.getStat("PP")) or 0
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local theirMaxHp = State.getPlayerRealMaxHp(plr.Character or plr)
    local rawInvis = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(rawInvis) == "number" and rawInvis > 0) and rawInvis or 0
    local pRatio = State.getPlayerPowerRatio(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local lbPlace = (type(lbTag) == "table" and tonumber(lbTag.place)) or 9999
    local intel = (type(State.getPlayerPowerIntel) == "function") and State.getPlayerPowerIntel(plr) or nil
    local isNemesis = (type(KillLogService.isNemesis) == "function") and (select(1, KillLogService.isNemesis(plr)) == true) or false
    local observedDmg = (type(intel) == "table" and tonumber(intel.observedDmg)) or 0
    local isGlassCannon = (type(intel) == "table" and intel.isGlassCannon == true)

    if (myPP > 0 and enemyInvisPP >= (myPP * 10))
        or (pRatio ~= nil and pRatio >= 0.80)
        or (myMaxHp > 0 and theirMaxHp >= (myMaxHp * 0.80))
        or isBlackListed
        or isEnemySquad
        or isRevenge
        or isNemesis
        or isGlassCannon
        or (observedDmg > 0 and myMaxHp > 0 and observedDmg >= (myMaxHp * 0.15))
        or (lbPlace <= 100 and (theirMaxHp <= 0 or myMaxHp <= 0 or theirMaxHp >= (myMaxHp * 0.25)))
    then
        return "APEX"
    end
    if (not isHostile)
        and (not isNemesis)
        and (not isGlassCannon)
        and observedDmg <= 0
        and theirMaxHp > 0
        and myMaxHp > 0
        and theirMaxHp < (myMaxHp * 0.10)
        and (pRatio == nil or pRatio < 0.10)
        and (enemyInvisPP <= 0 or myPP > (enemyInvisPP * 100))
        and lbPlace > 250
    then
        return "HARMLESS"
    end
    return "PEER"
end

function SurvivalService.getAliveInsuranceStatus()
    local enabled = (Config.get("surv_alive_insurance") ~= false)
    local prog = (type(State.getNextRankProgress) == "function") and State.getNextRankProgress() or nil
    local alivePct = (type(prog) == "table" and tonumber(prog.alivePct)) or 0
    local aliveMin = tonumber(State.getStat("AliveTime")) or 0
    local defconMin = tonumber(Config.get("surv_alive_defcon_min")) or 1440
    local waitingRank = (type(prog) == "table" and prog.waitingAliveOnly == true) and tostring(prog.nickname or "") or nil
    local isDefcon1 = enabled and (
        (type(prog) == "table" and prog.waitingAliveOnly == true and alivePct >= 50)
        or (aliveMin >= defconMin)
    )
    return {
        enabled = enabled,
        defcon = isDefcon1 and 1 or 2,
        label = isDefcon1 and "PROTECT" or "NORMAL",
        alivePct = math.floor(alivePct * 10 + 0.5) / 10,
        aliveMin = aliveMin,
        waitingRank = waitingRank,
    }
end

function SurvivalService.evaluateNemesisRisk(plr)
    if not plr then
        return true, "UNKNOWN_HP"
    end
    local myPP = tonumber(State.getStat("PP")) or 0
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local theirMaxHp = tonumber(State.getPlayerRealMaxHp(plr.Character or plr)) or 0
    local rawInvis = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(rawInvis) == "number" and rawInvis > 0) and rawInvis or 0
    local pRatio = State.getPlayerPowerRatio(plr)
    local ins = SurvivalService.getAliveInsuranceStatus()
    local isDefcon1 = (type(ins) == "table" and ins.defcon == 1)

    if myPP > 0 and enemyInvisPP >= (myPP * 5) then
        return true, "SOUL_THREAT"
    end
    if pRatio ~= nil and pRatio >= 0.50 then
        return true, "APEX"
    end
    if theirMaxHp <= 0 or myMaxHp <= 0 then
        return true, "UNKNOWN_HP"
    end
    if theirMaxHp >= (myMaxHp * 0.50) then
        return true, "APEX"
    end
    local canOneShot = (myFS >= (theirMaxHp * 3)) or (enemyInvisPP > 0 and myPP >= (enemyInvisPP * 111))
    if isDefcon1 and (not canOneShot) then
        return true, "DEFCON1_UNSAFE"
    end
    if not canOneShot then
        return true, "APEX"
    end
    return false, "KILLABLE"
end

function SurvivalService.getNemesisGuardStatus()
    local snap = type(tsState.lastNemesisSnapshot) == "table" and tsState.lastNemesisSnapshot or nil
    return {
        guardEnabled = Config.get("surv_nemesis_guard") ~= false,
        autoBountyEnabled = Config.get("surv_nemesis_auto_bounty") == true,
        onlineCount = snap and (tonumber(snap.onlineCount) or 0) or 0,
        names = snap and snap.names or {},
        lastAction = snap and tostring(snap.lastAction or "NONE") or "NONE",
    }
end

evadeState.isDeadlyApexChaser = function(plr, myPP, safePart, allowInSafe)
    if (not plr) or plr == LocalPlayer or plr.Parent ~= Players then
        return false, nil
    end
    if State.isFriendCached(plr, false) or KillLogService.isAllySquadMember(plr) then
        return false, nil
    end
    local char = plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if (not char) or (not hum) or (not hrp) or hum.Health <= 0 then
        return false, nil
    end
    local inSafe = char:FindFirstChild("SafeZoneShield") ~= nil
        or char:FindFirstChildOfClass("ForceField") ~= nil
        or (safePart ~= nil and Movement.isInsideBox(hrp.Position, safePart, 1.5))
    if inSafe and allowInSafe ~= true then
        return false, nil
    end
    local intel = State.getPlayerPowerIntel(plr)
    local myMaxHp = tonumber(State.getEffectiveMaxHp()) or 0
    local myFS = (tonumber(State.getStat("FS")) or 0) * (tonumber(State.getDamageMultiplier()) or 1)
    local rawInvis = plr:GetAttribute("SPTS_Invisible")
    local enemyInvisPP = (type(intel) == "table" and tonumber(intel.invisPP))
        or ((type(rawInvis) == "number" and rawInvis > 0) and rawInvis or 0)
    local enemyCanMeltUs = (myPP > 0 and enemyInvisPP >= (myPP * 10))
    local pRatio = (type(intel) == "table" and intel.powerRatio) or State.getPlayerPowerRatio(plr)
    local lbTag = State.getPlayerLeaderboardTag(plr)
    local lbPlace = (type(intel) == "table" and tonumber(intel.lbPlace))
        or (type(lbTag) == "table" and tonumber(lbTag.place))
        or 9999
    local isPowerBoard = (type(intel) == "table" and intel.lbPlace ~= nil) and (intel.isPowerBoard ~= false)
        or (type(lbTag) == "table" and lbTag.isPowerBoard ~= false)
    local theirMaxHp = State.getPlayerRealMaxHp(hum)
    local observedDmg = (type(intel) == "table" and tonumber(intel.observedDmg)) or 0
    local isDeadly = (select(1, KillLogService.isNemesis(plr)) == true)
        or KillLogService.isBlackListed(plr)
        or KillLogService.isEnemySquadMember(plr)
        or (myMaxHp > 0 and observedDmg >= myMaxHp * 0.15)
        or (type(intel) == "table" and intel.isGlassCannon == true)
        or (myMaxHp > 0 and theirMaxHp >= myMaxHp * 0.50)
        or (myFS > 0 and theirMaxHp >= myFS * 0.80)
        or enemyCanMeltUs == true
        or (pRatio ~= nil and pRatio >= 0.60)
        or (myPP > 0 and enemyInvisPP >= myPP)
        or (lbPlace <= 100 and isPowerBoard)
    return isDeadly, hrp
end

function SurvivalService.hasDeadlyApexInServer()
    local now = os.clock()
    local cache = tsState and tsState.deadlyApexCache or nil
    if type(cache) == "table" and (now - (cache.at or 0)) < 1.5 then
        return (cache.found == true or cache.hasDeadlyApexAnywhere == true), cache.name
    end
    local myPP = tonumber(State.getStat("PP")) or 0
    local safePart = Registry.getSafeZonePart()
    local found = false
    local hasDeadlyApexAnywhere = false
    local apexName = nil
    for _, plr in ipairs(Players:GetPlayers()) do
        local isDeadlyExposed = evadeState.isDeadlyApexChaser(plr, myPP, safePart, false)
        if isDeadlyExposed then
            found = true
            hasDeadlyApexAnywhere = true
            apexName = plr.Name
            break
        end
        local isDeadlyAny = evadeState.isDeadlyApexChaser(plr, myPP, safePart, true)
        if isDeadlyAny then
            hasDeadlyApexAnywhere = true
            apexName = apexName or plr.Name
        end
    end
    if tsState then
        tsState.deadlyApexCache = {
            at = now,
            found = found,
            hasDeadlyApexAnywhere = hasDeadlyApexAnywhere,
            name = apexName,
        }
    end
    return (found or hasDeadlyApexAnywhere), apexName
end

function SurvivalService.stepRepPredatorShield()
    if State.isDead == true or Movement.isInSafeZone() then
        return false
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return false
    end
    local now = os.clock()
    local myPos = myHrp.Position
    if myPos.Y > 1000 then
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer
                and (not State.isFriendCached(plr, false))
                and (not KillLogService.isAllySquadMember(plr))
            then
                local pChar = plr.Character
                local pHum = pChar and pChar:FindFirstChildOfClass("Humanoid")
                local pHrp = pChar and pChar:FindFirstChild("HumanoidRootPart")
                if pHum and pHum.Health > 0 and pHrp then
                    local skyDist = (pHrp.Position - myPos).Magnitude
                    if skyDist <= 450 then
                        evadeState.ensureChainUnequippedEmergency()
                        Movement.tpToSafeZone({ emergency = true })
                        Watcher.recordAction(
                            "PREDATOR_SHIELD",
                            string.format("Sky Perch Intrusion: %s at %dm (Y=%.0f) -> SafeZone + Hop", plr.Name, math.floor(skyDist), myPos.Y)
                        )
                        State.setDoing("Sky Perch Intrusion: " .. plr.Name, "Evade")
                        ctx.hop.triggerServerHop("Sky Perch Intrusion (" .. plr.Name .. ")", buildHopOpts({
                            emergency = true,
                            safeZoneStage = true,
                            fallbackMode = "Any Low-Pop",
                        }))
                        return true
                    end
                end
            end
        end
    end
    if Config.get("rep_enabled") ~= true or Config.get("rep_predator_shield") == false then
        return false
    end
    local myPP = tonumber(State.getStat("PP")) or 0
    local safePart = Registry.getSafeZonePart()
    tsState.predatorChaserTrack = tsState.predatorChaserTrack or {}
    local chaserTrack = tsState.predatorChaserTrack
    local seenUids = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local uid = plr.UserId
            seenUids[uid] = true
            local isDeadly, hrp = evadeState.isDeadlyApexChaser(plr, myPP, safePart, false)
            if isDeadly and hrp then
                local dist = (hrp.Position - myPos).Magnitude
                local prev = chaserTrack[uid]
                local closingSpeed = 0
                if type(prev) == "table" and prev.pos ~= nil and prev.at ~= nil then
                    local dt = now - prev.at
                    if dt >= 0.05 and dt <= 3.0 then
                        local prevDist = (prev.pos - (prev.myPos or myPos)).Magnitude
                        closingSpeed = (prevDist - dist) / dt
                    end
                end
                local firstSeenClose = (prev == nil and dist <= 500)
                chaserTrack[uid] = {
                    pos = hrp.Position,
                    myPos = myPos,
                    at = now,
                }
                if dist <= 450 or firstSeenClose or (dist <= 700 and closingSpeed >= 60) then
                    evadeState.ensureChainUnequippedEmergency()
                    Movement.tpToSafeZone({ emergency = true })
                    Watcher.recordAction(
                        "PREDATOR_SHIELD",
                        string.format("APEX Chaser %s at %dm (v=%.0f) -> SafeZone + Hop", plr.Name, math.floor(dist), closingSpeed)
                    )
                    State.setDoing("Predator Shield: Evading " .. plr.Name, "Evade")
                    ctx.hop.triggerServerHop("APEX Chaser Evade: " .. plr.Name, {
                        preferHighPop = true,
                        fallbackMode = "High-Pop",
                        emergency = true,
                        safeZoneStage = true,
                    })
                    return true
                end
            else
                chaserTrack[uid] = nil
            end
        end
    end
    for uid in pairs(chaserTrack) do
        if not seenUids[uid] then
            chaserTrack[uid] = nil
        end
    end
    return false
end

local function checkProximityThreat()
    if Movement.isInSafeZone() then
        return false
    end
    if State.isCounterAttacking == true or State.activeMode == "Rep" or Config.get("rep_enabled") == true then
        return false
    end
    local myHrp = State.getHRP()
    if not myHrp then
        return false
    end
    local isFarming = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
    local prof = isFarming and {
        tag = "Farm",
        enabled = Config.get("surv_prox_farm_enabled") == true,
        radius = tonumber(Config.get("surv_prox_farm_radius")) or 120,
        action = tostring(Config.get("surv_prox_farm_action") or "Server Hop"),
        allowFriends = Config.get("surv_prox_farm_allow_friends") == true,
        allowSquad = Config.get("surv_prox_farm_allow_squad") == true,
        smartOnly = Config.get("surv_prox_farm_smart_only") == true,
    } or {
        tag = "Train",
        enabled = Config.get("surv_prox_train_enabled") == true,
        radius = tonumber(Config.get("surv_prox_train_radius")) or 80,
        action = tostring(Config.get("surv_prox_train_action") or "SafeZone"),
        allowFriends = Config.get("surv_prox_train_allow_friends") == true,
        allowSquad = Config.get("surv_prox_train_allow_squad") == true,
        smartOnly = Config.get("surv_prox_train_smart_only") == true,
    }
    if not prof.enabled then
        return false
    end
    if prof.action == "High Sky" or prof.action == "SafeZone" then
        prof.action = "Sky Perch (In-Bounds)"
    end
    local tieredEnabled = (Config.get("surv_threat_tiered_prox") ~= false)
    local ins = SurvivalService.getAliveInsuranceStatus()
    local myMaxHpNow = State.getEffectiveMaxHp()
    local myMaxHp = prof.smartOnly and myMaxHpNow or 0
    local stealthActive = isFarming and Config.get("cb_stealth_mode") == true
    local witnessRadius = tonumber(Config.get("cb_stealth_witness_radius")) or 450
    local villainRadius = stealthActive
        and math.max(prof.radius, math.min(witnessRadius, 450))
        or prof.radius
    local stealthWarnRadius = stealthActive
        and math.max(prof.radius, math.min(witnessRadius, 320))
        or prof.radius
    for _, plr in ipairs(Players:GetPlayers()) do
        local skipPlr = (plr == LocalPlayer)
            or (prof.allowFriends and State.isFriendCached(plr, false))
            or (prof.allowSquad and KillLogService.isAllySquadMember(plr))
        if not skipPlr then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp then
                local tierTag = ""
                local tier = nil
                local skipTier = false
                if tieredEnabled then
                    tier = SurvivalService.classifyPlayerThreat(plr)
                    if tier == "ALLY" then
                        skipTier = true
                    elseif tier == "HARMLESS" then
                        local theirHpCheck = State.getPlayerRealMaxHp(char)
                        if State.isLocalInvisible() == true or (myMaxHpNow > 0 and theirHpCheck > 0 and myMaxHpNow >= (theirHpCheck * 10)) then
                            skipTier = true
                        end
                    end
                    if not skipTier then
                        tierTag = "[" .. tier .. "] "
                    end
                end
                if not skipTier then
                    local distExact = (hrp.Position - myHrp.Position).Magnitude
                    local hasSafeShield = char:FindFirstChild("SafeZoneShield") ~= nil or char:FindFirstChildOfClass("ForceField") ~= nil
                    local isVillain = (State.getPlayerReputation(plr) < 0)
                        and (not State.isFriendCached(plr, false))
                        and (not KillLogService.isAllySquadMember(plr))
                    local isHostile = isVillain
                        or KillLogService.isBlackListed(plr)
                        or KillLogService.isEnemySquadMember(plr)
                        or KillLogService.isRevengeTarget(plr)
                    local effRadius = isVillain and villainRadius or ((stealthActive and not hasSafeShield) and stealthWarnRadius or prof.radius)
                    if tieredEnabled and tier == "APEX" then
                        effRadius = (ins.defcon == 1 and isVillain) and 700 or 620
                    end
                    if distExact <= effRadius then
                        local isThreat = true
                        if tieredEnabled and tierTag == "[APEX] " then
                            if distExact > prof.radius and hasSafeShield then
                                isThreat = false
                            else
                                isThreat = true
                            end
                        else
                            local theirMaxHp = 0
                            if prof.smartOnly or (stealthActive and not isVillain and not hasSafeShield and distExact > prof.radius) then
                                theirMaxHp = State.getPlayerRealMaxHp(char)
                            end
                            local enemyInvisPP = plr:GetAttribute("SPTS_Invisible")
                            local myRawPP = tonumber(State.getStat("PP")) or 0
                            local soulThreat = type(enemyInvisPP) == "number" and myRawPP > 0 and enemyInvisPP >= (myRawPP * 10)
                            if soulThreat then
                                isThreat = true
                            elseif distExact > prof.radius and (not isVillain) then
                                isThreat = (not hasSafeShield) and (theirMaxHp <= 0 or myMaxHp <= 0 or theirMaxHp >= (myMaxHp * 0.5) or (State.getPlayerPowerRatio(plr) or 0) >= 0.5)
                            elseif prof.smartOnly then
                                if not isHostile then
                                    local pRatio = State.getPlayerPowerRatio(plr)
                                    if theirMaxHp <= 0 and pRatio == nil then
                                        isThreat = (not hasSafeShield) and (tier ~= "HARMLESS")
                                    elseif isFarming and (not hasSafeShield) and distExact <= 100 then
                                        isThreat = true
                                    elseif theirMaxHp <= 0 or myMaxHp <= 0 then
                                        isThreat = true
                                    else
                                        isThreat = (theirMaxHp >= (myMaxHp * 0.5)) or ((pRatio or 0) >= 0.5)
                                    end
                                end
                            end
                        end
                        if isThreat then
                            local dist = math.floor(distExact)
                            local now = os.clock()
                            local skipZoneSidestep = isHostile
                                or (prof.action == "Server Hop" and (not hasSafeShield) and (distExact <= 120 or proxLoopCount >= 1))
                            if isFarming == true
                                and Config.get("surv_prox_farm_zone_sidestep") == true
                                and (not skipZoneSidestep)
                                and type(farmZoneSidestepHandler) == "function"
                            then
                                local okSide, sidestepped = pcall(farmZoneSidestepHandler, 45)
                                if okSide and sidestepped == true then
                                    Watcher.recordAction("PROX", string.format("[Farm] %s%s within %dm -> Sidestep zone (45s)", tierTag, plr.Name, dist))
                                    State.setDoing("Zone Sidestep (" .. plr.Name .. ")", "Combat")
                                    return false
                                end
                            end
                            if (now - proxLoopWindowStart) > 90 then
                                proxLoopWindowStart = now
                                proxLoopCount = 0
                            end
                            proxLoopCount = proxLoopCount + 1
                            tsState.proxLastThreatPlr = plr
                            State.recordProxDodge()
                            evadeState.ensureChainUnequippedEmergency()
                            if prof.action == "Server Hop" then
                                Watcher.recordAction("PROX", string.format("[%s] %s%s within %dm -> Instant %s", prof.tag, tierTag, plr.Name, dist, prof.action))
                                local hopped = ctx.hop.triggerServerHop("Witness Hop (" .. plr.Name .. ")", buildHopOpts({
                                    isCrowdHop = false,
                                    fallbackMode = "Any Low-Pop",
                                    emergency = ins.defcon == 1,
                                    safeZoneStage = ins.defcon == 1,
                                }))
                                if hopped == true then
                                    proxDodgeUntil = 0
                                    proxWaitStartedAt = 0
                                else
                                    if ins.defcon == 1 then
                                        if not Movement.isInSafeZone() then
                                            Movement.tpToSafeZone({ emergency = true })
                                        end
                                    elseif not Movement.isAtSkyPerch(80) then
                                        Movement.tpToSkyPerch({ emergency = true })
                                    end
                                    proxDodgeUntil = os.clock() + 4.0
                                    if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                                end
                            else
                                if ins.defcon == 1 then
                                    Watcher.recordAction("PROX", string.format("[%s] %s%s within %dm -> SafeZone (DEFCON 1)", prof.tag, tierTag, plr.Name, dist))
                                    Movement.tpToSafeZone({ emergency = true })
                                else
                                    Watcher.recordAction("PROX", string.format("[%s] %s%s within %dm -> Sky Perch (In-Bounds)", prof.tag, tierTag, plr.Name, dist))
                                    Movement.tpToSkyPerch({ emergency = true })
                                end
                                proxDodgeUntil = os.clock() + PROX_DODGE_HOLD_SEC
                                if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                            end
                            State.setDoing("Proximity Dodge [" .. prof.tag .. "] (" .. plr.Name .. ")", "Evade")
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

-- --- 24/7 Boot, IntroGui, RestartNotice & Server AFK Settings ---
function SurvivalService.stepBootAndNotices()
    SurvivalService.ensurePostRespawnWalk()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return false
    end

    local restartGui = pg:FindFirstChild("RestartNoticeGui")
    if restartGui and restartGui:IsA("ScreenGui") and restartGui.Enabled and Config.get("surv_auto_dismiss_restart") == true then
        local okBtn = restartGui:FindFirstChild("Ok_TxtBtn", true)
        local btnTxtLower = (okBtn and okBtn:IsA("TextButton")) and string.lower(tostring(okBtn.Text or "")) or ""
        local isWaitText = string.find(btnTxtLower, "wait", 1, true) ~= nil
            or string.find(btnTxtLower, "loading", 1, true) ~= nil
        local isUpdateCountdown = false
        if not isWaitText then
            for _, desc in ipairs(restartGui:GetDescendants()) do
                if desc:IsA("TextLabel") then
                    local t = string.lower(tostring(desc.Text or ""))
                    if string.find(t, "wait", 1, true) ~= nil
                        and (string.find(t, "load", 1, true) ~= nil
                            or string.find(t, "save", 1, true) ~= nil
                            or string.find(t, "data", 1, true) ~= nil)
                    then
                        isWaitText = true
                        break
                    end
                    local hasUpdateWord = string.find(t, "update", 1, true) ~= nil
                        or string.find(t, "restart", 1, true) ~= nil
                        or string.find(t, "restarting", 1, true) ~= nil
                    local hasTimeWord = string.find(t, "minute", 1, true) ~= nil
                        or string.find(t, "min", 1, true) ~= nil
                        or string.find(t, "sec", 1, true) ~= nil
                        or string.find(t, "soon", 1, true) ~= nil
                        or string.find(t, "server", 1, true) ~= nil
                    if hasUpdateWord and hasTimeWord then
                        isUpdateCountdown = true
                    end
                end
            end
        end
        if isUpdateCountdown and (not isWaitText) and (os.clock() - (tsState.lastUpdateNoticeAt or 0)) >= 300 then
            tsState.lastUpdateNoticeAt = os.clock()
            Watcher.recordAction("UPDATE_NOTICE", "Server update countdown detected: flushing config & diag")
            Config.flushIfDirty(true)
            task.spawn(Watcher.dumpNow)
        end
        if (not State.isSaveLoaded()) or okBtn == nil or okBtn.Visible ~= true or isWaitText then
            State.setDoing("Waiting for Save Data...", "Boot")
            return true
        end
        local now = os.clock()
        if (now - tsState.lastRestartClaimAt) >= 2.0 then
            tsState.lastRestartClaimAt = now
            local function clickRestartBtn(btn)
                if not btn or not btn:IsA("GuiButton") then
                    return false
                end
                local fired = false
                if type(getconnections) == "function" then
                    local okC, conns = pcall(getconnections, btn.Activated)
                    if okC and type(conns) == "table" and #conns > 0 then
                        for _, conn in ipairs(conns) do
                            local okF = pcall(function()
                                conn:Fire()
                            end)
                            if okF then
                                fired = true
                            end
                        end
                    end
                end
                if not fired and type(firesignal) == "function" then
                    local okS = pcall(firesignal, btn.Activated)
                    if okS then
                        fired = true
                    end
                end
                return fired
            end
            local function fireRestartClaim()
                pcall(function()
                    local ev = ReplicatedStorage:FindFirstChild("RestartNoticeEvent")
                    if ev and ev:IsA("RemoteEvent") then
                        ev:FireServer("Claim")
                    end
                end)
                Watcher.recordAction("BOOT", "Claimed RestartNoticeEvent reward")
            end
            if okBtn and okBtn:IsA("TextButton") and string.lower(tostring(okBtn.Text or "")) == "claim" then
                if not clickRestartBtn(okBtn) then
                    fireRestartClaim()
                end
                pcall(function()
                    restartGui.Enabled = false
                end)
                Watcher.recordAction("BOOT", "Dismissed RestartNoticeGui")
            else
                clickRestartBtn(okBtn)
                task.delay(0.25, function()
                    if not restartGui or not restartGui.Parent then
                        return
                    end
                    local postBtn = restartGui:FindFirstChild("Ok_TxtBtn", true)
                    if postBtn and postBtn:IsA("TextButton") and string.lower(tostring(postBtn.Text or "")) == "claim" then
                        if not clickRestartBtn(postBtn) then
                            fireRestartClaim()
                        end
                    end
                    if restartGui.Enabled then
                        pcall(function()
                            restartGui.Enabled = false
                        end)
                        Watcher.recordAction("BOOT", "Dismissed RestartNoticeGui")
                    end
                end)
            end
        end
    end

    local introGui = pg:FindFirstChild("IntroGui")
    if introGui and introGui:IsA("ScreenGui") and introGui.Enabled and Config.get("surv_auto_skip_intro") == true then
        if not State.isSaveLoaded() then
            State.setDoing("Waiting for Save Data...", "Boot")
            return true
        end
        pcall(function()
            introGui.Enabled = false
        end)
        local screenGui = pg:FindFirstChild("ScreenGui")
        if screenGui and screenGui:IsA("ScreenGui") then
            pcall(function()
                screenGui.Enabled = true
            end)
        end
        local now = os.clock()
        if (now - tsState.lastIntroSkipAt) >= 2.0 then
            tsState.lastIntroSkipAt = now
            State.fireRemote({ "Respawn" })
            State.setDoing("Skipping IntroGui (Respawning)...", "Boot")
            Watcher.recordAction("BOOT", "Auto-skipped IntroGui & fired Respawn")
        end
        return true
    end

    return false
end

local OPTIMAL_AFK_SETTINGS = {
    { "BGMusic", false },
    { "SFX", false },
    { "HideTutorial", true },
    { "ShortXpText", true },
    { "ToggleFlight", true },
    { "ToggleWaterRun", true },
    { "Hide_AdvSkill_EFX", true },
    { "HideOtherAuras", true },
    { "HideActiveSquadFx", true },
    { "HideStrongSquadFx", true },
}

function SurvivalService.applyOptimalGameSettings()
    local total = #OPTIMAL_AFK_SETTINGS
    task.spawn(function()
        local sent = 0
        for idx, pair in ipairs(OPTIMAL_AFK_SETTINGS) do
            if State.fireRemote({ "Setting", pair[1], pair[2] }) then
                sent = sent + 1
            end
            if idx < total then
                task.wait(0.25)
            end
        end
        Watcher.recordAction("PERF", string.format("Applied %d SPTS server AFK settings", sent))
    end)
    return total
end

function SurvivalService.syncOptimalGameSettingsIfNeeded()
    local data = State.getClientData()
    local curSettings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if not curSettings then
        return 0
    end
    local pending = {}
    for _, pair in ipairs(OPTIMAL_AFK_SETTINGS) do
        if curSettings[pair[1]] ~= nil and curSettings[pair[1]] ~= pair[2] then
            table.insert(pending, pair)
        end
    end
    local sent = 0
    for idx, pair in ipairs(pending) do
        if State.fireRemote({ "Setting", pair[1], pair[2] }) then
            sent = sent + 1
        end
        if idx < #pending then
            task.wait(0.35)
        end
    end
    if sent > 0 then
        Watcher.recordAction("PERF", string.format("Synced %d SPTS server AFK settings", sent))
    end
    return sent
end

local SILENCE_POPUP_SERVER_SETTINGS = {
    { "DmgToOpp", false },
    { "DmgToSelf", false },
    { "FSXpTxt", false },
    { "BTXpTxt", false },
    { "PPXpTxt", false },
    { "MSXpTxt", false },
    { "JFXpTxt", false },
    { "Show_TAR_BbGui", false },
}

function SurvivalService.applySilencePopupSettings(silenceEnabled)
    local silence = silenceEnabled == true
    local data = State.getClientData()
    local curSettings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
    if not curSettings then
        return 0
    end
    local pending = {}
    for _, pair in ipairs(SILENCE_POPUP_SERVER_SETTINGS) do
        local key = pair[1]
        local targetVal = silence and pair[2] or (not pair[2])
        if curSettings[key] ~= nil and curSettings[key] ~= targetVal then
            table.insert(pending, { key, targetVal })
        end
    end
    local total = #pending
    if total == 0 then
        return 0
    end
    task.spawn(function()
        local sent = 0
        for idx, pair in ipairs(pending) do
            if State.fireRemote({ "Setting", pair[1], pair[2] }) then
                sent = sent + 1
            end
            if idx < total then
                task.wait(0.25)
            end
        end
        Watcher.recordAction("PERF", string.format("%s %d server popup settings", silence and "Silenced" or "Restored", sent))
    end)
    return total
end

local function isEmitterActive(inst)
    if inst:IsA("ParticleEmitter") then
        return inst.Enabled == true and (tonumber(inst.Rate) or 0) > 0
    end
    if inst:IsA("Beam") or inst:IsA("PointLight") or inst:IsA("Trail") then
        return inst.Enabled == true
    end
    return false
end

local function isAuraObjectName(name)
    if type(name) ~= "string" then
        return false
    end
    if name == "Aura1" or name == "Aura2" or name == "Aura3" then
        return true
    end
    return string.match(name, "^SPTS_.*_AURA$") ~= nil
end

function SurvivalService.inspectCharacterAuras()
    local char = State.getCharacter()
    local result = {
        visible = false,
        count = 0,
        activeNames = {},
        attemptsThisLife = auraConcealAttempts,
        details = {},
    }
    if not char then
        return result
    end
    local auraMap = {}
    local auraOrder = {}
    local function registerAura(inst, isActive)
        local entry = auraMap[inst]
        if not entry then
            entry = {
                name = inst.Name,
                class = inst.ClassName,
                active = isActive == true,
            }
            auraMap[inst] = entry
            table.insert(auraOrder, inst)
        elseif isActive then
            entry.active = true
        end
    end
    for _, desc in ipairs(char:GetDescendants()) do
        local active = isEmitterActive(desc)
        if isAuraObjectName(desc.Name) then
            registerAura(desc, active)
        end
        if active then
            local anc = desc.Parent
            while anc and anc ~= char do
                if isAuraObjectName(anc.Name) then
                    registerAura(anc, true)
                    break
                end
                anc = anc.Parent
            end
        end
    end
    for _, inst in ipairs(auraOrder) do
        local entry = auraMap[inst]
        result.count = result.count + 1
        table.insert(result.details, entry)
        if entry.active then
            result.visible = true
            table.insert(result.activeNames, entry.name)
        end
    end
    return result
end

local function isAuraCurrentlyVisible()
    local data = State.getClientData()
    if type(data) == "table" and type(data.Settings) == "table" and data.Settings.AuraConcealed == true then
        return false
    end
    local info = SurvivalService.inspectCharacterAuras()
    return info.visible == true
end

function SurvivalService.toggleConcealAuraNow()
    lastAuraAt = os.clock()
    local ok = State.fireRemote({ "ConcealRevealAura" })
    if ok then
        Watcher.recordAction("SURV", "Toggled character aura manually")
    end
    return ok
end

local function enforceBloxyStealthGuard()
    if Config.get("surv_bloxy_guard") ~= true or Config.get("surv_auto_invis") ~= true then
        return
    end
    local char = State.getCharacter()
    local hum = State.getHumanoid()
    if not char or not hum then
        return
    end
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("Tool") and ctx.gear.isBloxyToolName(child.Name) then
            pcall(function()
                hum:UnequipTools()
            end)
            Watcher.recordAction("SURV", "Unequipped Bloxy Trophy for stealth")
            return
        end
    end
end

local function isAnyAutomationActive()
    return Config.get("tr_enabled") == true
        or Config.get("cb_enabled") == true
        or Config.get("cb_hunt_index_enabled") == true
        or Config.get("rep_enabled") == true
        or Config.get("q_auto_main") == true
end

local function stepHumanInputPing()
    if Config.get("surv_human_input_ping") ~= true or State.paused or not isAnyAutomationActive() then
        return
    end
    local now = os.clock()
    if now >= tsState.nextInputPingAt and (now - lastInputPingAt) >= 7.5 then
        lastInputPingAt = now
        tsState.nextInputPingAt = now + math.random(14, 32) + math.random() * 0.9
        State.fireRemote({ "InputPing" })
    end
end

local function isStaffCached(plr)
    if not plr or plr == LocalPlayer then
        return false, nil
    end
    local uid = plr.UserId
    if game.CreatorType == Enum.CreatorType.User and uid == game.CreatorId then
        return true, "CreatorId"
    end
    if plr:GetAttribute("IsModerator") == true then
        return true, "IsModerator"
    end
    if plr:GetAttribute("IsAdmin") == true
        or plr:GetAttribute("Admin") == true
        or plr:GetAttribute("Staff") == true
        or plr:GetAttribute("Developer") == true
    then
        return true, "StaffAttribute"
    end
    local char = plr.Character
    if char and char:FindFirstChild("CST_Admin_FF") ~= nil then
        return true, "CST_Admin_FF"
    end
    local cached = staffCache[uid]
    if cached ~= nil then
        return cached == true, cached == true and "GroupRank" or nil
    end
    if game.CreatorType == Enum.CreatorType.Group and not staffPending[uid] then
        local retryAt = tsState.staffRetryAt[uid]
        if retryAt and os.clock() < retryAt then
            return false, nil
        end
        staffPending[uid] = true
        task.spawn(function()
            local okRank, rank = pcall(function()
                return plr:GetRankInGroup(game.CreatorId)
            end)
            local isStaff = (okRank and type(rank) == "number" and rank >= 100) == true
            local okRole = false
            if not isStaff then
                local role = nil
                okRole, role = pcall(function()
                    return plr:GetRoleInGroup(game.CreatorId)
                end)
                if okRole and type(role) == "string" and #role > 0 then
                    local staffTokens = {
                        mod = true,
                        moderator = true,
                        admin = true,
                        administrator = true,
                        staff = true,
                        dev = true,
                        developer = true,
                        owner = true,
                        tester = true,
                        headmod = true,
                        headadmin = true,
                        helper = true,
                        trial = true,
                        founder = true,
                        manager = true,
                        gm = true,
                    }
                    local rLow = string.lower(role)
                    for token in string.gmatch(rLow, "[%a]+") do
                        if staffTokens[token] == true then
                            isStaff = true
                            break
                        end
                    end
                end
            end
            if okRank or okRole then
                staffCache[uid] = isStaff
                tsState.staffRetryAt[uid] = nil
            else
                tsState.staffRetryAt[uid] = os.clock() + 30.0
            end
            staffPending[uid] = nil
        end)
    end
    return false, nil
end

local function checkAdminGuard()
    if Config.get("surv_admin_guard") ~= true then
        return false
    end
    tsState.ensureStaffPrewarm()
    for _, plr in ipairs(Players:GetPlayers()) do
        local isStaff, reason = isStaffCached(plr)
        if isStaff then
            local uid = plr.UserId
            if not tsState.adminAlertedUserIds[uid] then
                tsState.adminAlertedUserIds[uid] = true
                Watcher.recordAction("ADMIN", string.format("Detected staff/admin: %s (%s)", plr.Name, tostring(reason or "Staff")))
                ctx.notify("ADMIN GUARD", string.format("Detected %s (%s)", plr.Name, tostring(reason or "Staff")), 6, "shield-alert")
            end
            local action = tostring(Config.get("surv_admin_action") or "Pause & Alert")
            if action == "Server Hop" then
                ctx.hop.triggerServerHop("Admin/Mod detected: " .. plr.Name, buildHopOpts({
                    isCrowdHop = false,
                    emergency = true,
                    preferHighPop = false,
                    forceBypassKeyLock = true,
                    safeZoneStage = true,
                }))
            else
                Config.set("pause_all", true)
                State.setPaused(true)
                if ctx and type(ctx.syncToggle) == "function" then
                    ctx.syncToggle("pause_all", true)
                end
                State.setDoing("Admin Guard Paused (" .. plr.Name .. ")", "Paused")
            end
            return true
        end
    end
    return false
end

local function stepCrowdAutoHop()
    if Config.get("rep_enabled") == true then
        tsState.crowdOverSince = 0
        return false
    end
    if State.isDeltaKeyLocked() then
        tsState.crowdOverSince = 0
        return false
    end
    if Config.get("surv_crowd_hop_enabled") ~= true then
        tsState.crowdOverSince = 0
        return false
    end
    local count = #Players:GetPlayers()
    local maxPlayersCap = tonumber(Config.get("surv_hop_max_players")) or 10
    if count <= maxPlayersCap then
        tsState.crowdOverSince = 0
        return false
    end
    local now = os.clock()
    if tsState.crowdOverSince == 0 then
        tsState.crowdOverSince = now
    end
    if State.paused or State.isDead or (now - lastRespawnAt) < 10 then
        return false
    end
    local graceSec = tonumber(Config.get("surv_crowd_hop_grace")) or 20
    if (now - tsState.crowdOverSince) >= graceSec and now >= tsState.hopScanCooldownUntil and (now - tsState.lastHopAt) >= 15 then
        tsState.crowdOverSince = 0
        return ctx.hop.triggerServerHop("Crowd Auto-Hop (" .. count .. "/" .. maxPlayersCap .. " plrs)", buildHopOpts({ isCrowdHop = true }))
    end
    return false
end

local function ensureRejoinBlocker()
    _G.GenesisSptsRejoinGuard = {
        shouldBlock = function()
            return State.running and (Config.get("surv_block_game_rejoin") == true or State.isDeltaKeyLocked() == true)
        end,
        onBlocked = function()
            local now = os.clock()
            if (now - (tsState and tsState.lastRejoinBlockLogAt or 0)) >= 600 then
                local sup = tsState and tsState.rejoinBlockSuppressedCount or 0
                if tsState then
                    tsState.lastRejoinBlockLogAt = now
                    tsState.rejoinBlockSuppressedCount = 0
                end
                local suffix = sup > 0 and string.format(" (x%d suppressed)", sup) or ""
                Watcher.recordAction("AFK", "Blocked SPTS 15m Rejoin_Request" .. suffix)
            elseif tsState then
                tsState.rejoinBlockSuppressedCount = (tsState.rejoinBlockSuppressedCount or 0) + 1
            end
        end,
    }
    if _G.GenesisSptsRejoinHookInstalled == true then
        State.rejoinHookActive = true
        rejoinBlockerInstalled = true
        return
    end
    if rejoinBlockerInstalled and State.rejoinHookActive == true then
        return
    end
    local now = os.clock()
    if tsState and (tsState.lastRejoinHookAttemptAt or 0) > 0 and (now - tsState.lastRejoinHookAttemptAt) < 30.0 then
        return
    end
    if tsState then
        tsState.lastRejoinHookAttemptAt = now
    end
    if type(getnamecallmethod) ~= "function" or type(checkcaller) ~= "function" then
        State.rejoinHookActive = false
        Watcher.recordAction("AFK", "Rejoin blocker unavailable (missing getnamecallmethod/checkcaller)")
        return
    end
    local wrapClosure = type(newcclosure) == "function" and newcclosure or function(f)
        return f
    end
    local okHook = false
    local lastErr = nil
    if type(hookmetamethod) == "function" then
        local okH, errH = pcall(function()
            local oldNamecall
            oldNamecall = hookmetamethod(game, "__namecall", wrapClosure(function(self, ...)
                local guard = _G.GenesisSptsRejoinGuard
                if not checkcaller() and getnamecallmethod() == "FireServer" and type(guard) == "table" and type(guard.shouldBlock) == "function" and guard.shouldBlock() then
                    local arg1 = ...
                    if type(arg1) == "table" and arg1[1] == "Rejoin_Request" then
                        if type(guard.onBlocked) == "function" then
                            guard.onBlocked()
                        end
                        return nil
                    end
                end
                return oldNamecall(self, ...)
            end))
        end)
        okHook = (okH == true)
        lastErr = errH
    end
    if (not okHook) and type(getrawmetatable) == "function" and type(setreadonly) == "function" then
        local okMt, errMt = pcall(function()
            local mt = getrawmetatable(game)
            if type(mt) ~= "table" or type(mt.__namecall) ~= "function" then
                error("metatable __namecall unavailable")
            end
            local oldNamecall = mt.__namecall
            setreadonly(mt, false)
            mt.__namecall = wrapClosure(function(self, ...)
                local guard = _G.GenesisSptsRejoinGuard
                if not checkcaller() and getnamecallmethod() == "FireServer" and type(guard) == "table" and type(guard.shouldBlock) == "function" and guard.shouldBlock() then
                    local arg1 = ...
                    if type(arg1) == "table" and arg1[1] == "Rejoin_Request" then
                        if type(guard.onBlocked) == "function" then
                            guard.onBlocked()
                        end
                        return nil
                    end
                end
                return oldNamecall(self, ...)
            end)
            setreadonly(mt, true)
        end)
        okHook = (okMt == true)
        if not okHook then
            lastErr = errMt or lastErr
        end
    end
    if okHook then
        _G.GenesisSptsRejoinHookInstalled = true
        State.rejoinHookActive = true
        rejoinBlockerInstalled = true
    else
        State.rejoinHookActive = false
        rejoinBlockerInstalled = false
        Watcher.recordAction("AFK", "Rejoin blocker hook failed (30s retry): " .. tostring(lastErr or "unsupported"))
    end
end

function SurvivalService.init()
    ensureRejoinBlocker()
    if tsState then
        tsState.survivalInitialized = true
        if not tsState.invisBroadcastConn then
            local okConn, conn = pcall(function()
                return Players.PlayerAdded:Connect(function(newPlr)
                    if not newPlr or newPlr == LocalPlayer then
                        return
                    end
                    task.delay(3.0, function()
                        if not State.running or not newPlr or newPlr.Parent ~= Players then
                            return
                        end
                        if State.isLocalInvisible() then
                            local myChar = State.getCharacter()
                            local head = myChar and myChar:FindFirstChild("Head")
                            if head and head:IsA("BasePart") and head.Transparency == 0 then
                                State.fireRemote({ "CheckInvisible", newPlr })
                            end
                        end
                    end)
                end)
            end)
            if okConn and conn then
                tsState.invisBroadcastConn = conn
            end
        end
    end
end

local function stepSptsTimerReset()
    local now = os.clock()
    if (now - tsState.lastSptsTimerResetAt) < 60 then
        return
    end
    tsState.lastSptsTimerResetAt = now
    task.spawn(function()
        if State.rejoinHookActive ~= true and VirtualInputManager then
            local okVim = pcall(function()
                VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.F15, false, game)
                task.wait(0.05)
                VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.F15, false, game)
            end)
            if okVim then
                lastInputPingAt = os.clock()
            end
        end
        if cachedResetTimerConn and cachedResetTimerConn.Connected and type(cachedResetTimerConn.Function) == "function" then
            pcall(cachedResetTimerConn.Function)
            return
        end
        cachedResetTimerConn = nil
        if type(getconnections) == "function" then
            pcall(function()
                for _, conn in ipairs(getconnections(UserInputService.InputBegan)) do
                    local fn = conn and conn.Function
                    if type(fn) == "function" and type(debug) == "table" and type(debug.info) == "function" then
                        local okName, fnName = pcall(debug.info, fn, "n")
                        if okName and fnName == "resetTimer" then
                            cachedResetTimerConn = conn
                            pcall(fn)
                            break
                        end
                    end
                end
            end)
        end
    end)
end

local function checkKillLogThreat()
    if Config.get("rep_enabled") == true then
        return false
    end
    local summary = KillLogService.getThreatSummary()
    local totalThreats = (summary.blackListCount or 0) + (summary.enemyCount or 0) + (summary.revengeCount or 0)
    if totalThreats <= 0 then
        return false
    end

    local action = tostring(Config.get("surv_threat_alert_action") or "Alert Only")
    if action == "Server Hop" and State.isDeltaKeyLocked() then
        action = "Evade"
    end
    local now = os.clock()
    local detail = string.format(
        "BL=%d Enemy=%d Revenge=%d",
        summary.blackListCount or 0,
        summary.enemyCount or 0,
        summary.revengeCount or 0
    )

    if action == "Server Hop" then
        if (now - tsState.lastThreatHopAt) >= 15.0 then
            tsState.lastThreatHopAt = now
            evadeState.ensureChainUnequippedEmergency()
            Watcher.recordAction("THREAT", "KillLog threat hop: " .. detail)
            ctx.notify("Threat Alert", "Server hopping (" .. detail .. ")", 4)
            ctx.hop.triggerServerHop("KillLog Threat", buildHopOpts({ isCrowdHop = false }))
            return true
        end
    elseif action == "Evade" then
        if not State.isEvading and (now - tsState.lastThreatEvadeAt) >= 12.0 then
            tsState.lastThreatEvadeAt = now
            evadeState.ensureChainUnequippedEmergency()
            evadeState.reason = "KillLogThreat"
            evadeState.killLogUntil = now + 8.0
            State.isEvading = true
            Movement.tpToSkyPerch({ emergency = true })
            State.setDoing("Evading KillLog Threat", "Evade")
            Watcher.recordAction("THREAT", "KillLog threat evade: " .. detail)
            ctx.notify("Threat Alert", "Evading (" .. detail .. ")", 4)
            return true
        end
    else
        if (now - tsState.lastThreatAlertAt) >= 20.0 then
            tsState.lastThreatAlertAt = now
            Watcher.recordAction("THREAT", "KillLog threat in server: " .. detail)
            ctx.notify("Threat Alert", detail, 4)
        end
    end
    return false
end

local flingRecoverUntil = 0

local function stepFlingRecovery()
    if Movement.recoverFromFling() then
        Watcher.recordAction("SURV", "World-Edge / Fling recovered -> Sky Perch")
        flingRecoverUntil = os.clock() + 1.5
        State.setDoing("Recovered from Fling -> Sky Perch", "Surv")
        return true
    end
    if flingRecoverUntil > os.clock() then
        State.setDoing("World-Edge Recovery Hold", "Surv")
        return true
    end
    return false
end

function SurvivalService.applyF2pGiftGuard(enabled)
    local blockGifts = enabled == true
    local acceptVal = not blockGifts
    local ok = State.fireRemote({ "Setting", "AcceptGifts", acceptVal })
    if ok then
        tsState.lastF2pGuardAt = os.clock()
        tsState.lastF2pGuardApplied = blockGifts
        Watcher.recordAction("SAFETY", blockGifts and "F2P Guard ON: AcceptGifts = false" or "F2P Guard OFF: AcceptGifts = true")
    end
    return ok
end

function SurvivalService.syncF2pGiftGuard()
    if Config.get("surv_f2p_guard") ~= true or not State.isSaveLoaded() then
        return false
    end
    local data = State.getClientData()
    local settings = (type(data) == "table" and type(data.Settings) == "table") and data.Settings or nil
    local acceptGifts = nil
    if type(settings) == "table" then
        acceptGifts = settings.AcceptGifts
    end
    if acceptGifts == false then
        tsState.lastF2pGuardApplied = true
        return false
    end
    local now = os.clock()
    if (now - (tsState.lastF2pGuardAt or 0)) < 15.0 then
        return false
    end
    tsState.lastF2pGuardAt = now
    local ok = State.fireRemote({ "Setting", "AcceptGifts", false })
    if ok then
        tsState.lastF2pGuardApplied = true
        Watcher.recordAction("SAFETY", "F2P Guard enforced: AcceptGifts = false")
    end
    return ok
end

function SurvivalService.getGuardianAutopilotStatus()
    local gInfo = State.getGuardianInfo()
    local psInfo = State.getPowerSenseInfo()
    local gap = tsState.guardianAutopilot or {}
    return {
        unlocked = gInfo ~= nil and (gInfo.unlocked == true or (tonumber(gInfo.mission1Pts) or 0) >= (tonumber(gInfo.mission1Goal) or 500)),
        active = gap.active == true,
        status = tostring(gap.status or "Idle"),
        targetName = gap.targetName,
        mission1Pts = gInfo and (tonumber(gInfo.mission1Pts) or 0) or 0,
        mission1Goal = gInfo and (tonumber(gInfo.mission1Goal) or 500) or 500,
        mission2Min = gInfo and (tonumber(gInfo.mission2Min) or 0) or 0,
        mission2Goal = gInfo and (tonumber(gInfo.mission2Goal) or 300) or 300,
        powerSenseUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true,
        powerSenseActive = psInfo ~= nil and psInfo.active == true,
        powerSenseTargets = psInfo and (tonumber(psInfo.count) or 0) or 0,
    }
end

function SurvivalService.stepSurvival()
    _G.GenesisAutoRejoinEnabled = Config.get("surv_auto_rejoin") ~= false
    if tsState and tsState.survivalInitialized ~= true then
        SurvivalService.init()
    end
    ensureRejoinBlocker()
    stepSptsTimerReset()
    ctx.gear.verifyPendingLegWeight()
    SurvivalService.syncF2pGiftGuard()
    ctx.hop.badServerState.flushCurrentServerYield()
    if checkAdminGuard() then
        return true
    end
    local _, privateRejoining = ctx.hop.stepPrivateServerFortress()
    if privateRejoining then
        State.setDoing("Rejoining Private Server", "Private")
        return true
    end
    stepHumanInputPing()
    if stepFlingRecovery() then
        return true
    end
    local hum = State.getHumanoid()
    local currentDeathTrainActive = ctx.isDeathTrainActive()
    local isCurrentlyDead = State.isDead or (not hum) or (hum.Health <= 0)

    if isCurrentlyDead then
        State.isBtDamaging = false
        ctx.resetBtRetreatState()
        if not wasDead then
            wasDead = true
            State.recordDeath(currentDeathTrainActive)
            Watcher.recordAction("DEATH", currentDeathTrainActive and "BT Death-Train cycle" or "Player died")
            if (not currentDeathTrainActive) and type(Watcher.captureDeathReport) == "function" then
                pcall(Watcher.captureDeathReport, {
                    hpPct = State.getHpPercent(),
                    doing = State.doing,
                    currentZone = State.currentZone,
                })
            end
            if Config.get("surv_hop_on_grief") == true and not currentDeathTrainActive then
                local recent = State.getRecentGriefDeaths(Config.get("surv_grief_window"))
                if recent >= (tonumber(Config.get("surv_grief_deaths")) or 3) then
                    ctx.hop.triggerServerHop("Anti-Grief", buildHopOpts({ isCrowdHop = false }))
                    return true
                end
            end
        end

        if Config.get("surv_auto_respawn") == true then
            local now = os.clock()
            if (now - tsState.lastRespawnFireAt) >= 1.5 then
                tsState.lastRespawnFireAt = now
                State.fireRemote({ "Respawn" })
                State.setDoing("Respawning...", "Respawn")
            end
        end
        return true
    end

    if wasDead then
        wasDead = false
        lastRespawnAt = os.clock()
        proxDodgeUntil = 0
        proxWaitStartedAt = 0
        proxLoopCount = 0
        tsState.proxLastThreatPlr = nil
        ctx.gear.resetOnRespawn()
        auraConcealAttempts = 0
        auraBackoffUntil = 0
        auraHiddenSince = 0
        lastAuraAt = 0
        lastInvisAt = 0
        lastInvisRefreshAt = 0
        lastAuraCheckAt = 0
        tsState.cachedAuraVisible = false
        lastAuraChar = State.getCharacter()
        local respawnSkills = Registry.getUnlockedSkills()
        if Config.get("surv_auto_invis") == true and respawnSkills.Invisible and not State.isLocalInvisible() then
            lastInvisAt = os.clock()
            State.fireRemote({ "Skill_Invisible" }, { priority = true })
        end
        if Config.get("surv_auto_conceal_aura") == true and respawnSkills.AuraToggle and isAuraCurrentlyVisible() then
            lastAuraAt = os.clock()
            State.fireRemote({ "ConcealRevealAura" }, { priority = true })
            lastAuraCheckAt = 0
        end
        if Config.get("surv_return_spot") == true and State.lastFarmAnchor and State.lastFarmAnchor.cframe then
            if not currentDeathTrainActive and select(1, KillLogService.hasNearbyThreatPlayer(State.lastFarmAnchor.cframe.Position, 160)) then
                local isFarmRespawn = (State.isCombatEngaged == true) or (State.activeMode == "Combat")
                local respawnProxAction = tostring(Config.get(isFarmRespawn and "surv_prox_farm_action" or "surv_prox_train_action") or "Server Hop")
                if respawnProxAction == "Server Hop" then
                    local hopped = ctx.hop.triggerServerHop("Respawn Spot Occupied", buildHopOpts({
                        isCrowdHop = false,
                        fallbackMode = "Any Low-Pop",
                    }))
                    if hopped ~= true then
                        if not Movement.isAtSkyPerch(80) then
                            Movement.tpToSkyPerch({ emergency = true })
                        end
                        proxDodgeUntil = os.clock() + 4.0
                        if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                    end
                else
                    if not Movement.isAtSkyPerch(80) then
                        Movement.tpToSkyPerch({ emergency = true })
                    end
                    proxDodgeUntil = os.clock() + 4.0
                    if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
                end
                Watcher.recordAction("RESPAWN", "Skipped return spot (player nearby)")
            else
                Movement.tpTo(State.lastFarmAnchor.cframe, { skyPlatform = true, allowNativeSkillTp = true })
                if State.lastFarmAnchor.toolName then
                    ctx.gear.equipToolNow(State.lastFarmAnchor.toolName)
                end
                Watcher.recordAction("RESPAWN", "Returned to " .. tostring(State.lastFarmAnchor.zoneLabel))
            end
        end
    else
        local curChar = State.getCharacter()
        if curChar and curChar ~= lastAuraChar then
            lastAuraChar = curChar
            auraConcealAttempts = 0
            auraBackoffUntil = 0
            auraHiddenSince = 0
            lastAuraAt = 0
            lastInvisAt = 0
            lastInvisRefreshAt = 0
            lastAuraCheckAt = 0
            tsState.cachedAuraVisible = false
        end
    end

    local nowSurv = os.clock()
    local isHopping, hopShieldUntil = ctx.hop.getHopState()
    local activeHopHold = (nowSurv < hopShieldUntil) or (isHopping == true and tsState.activeHopIsCrowd ~= true)
    State.isHopShieldActive = activeHopHold
    State.isProxDodgeActive = proxDodgeUntil > 0 and nowSurv < proxDodgeUntil
    if activeHopHold then
        evadeState.ensureChainUnequippedEmergency()
        if tsState.activeHopSafeZoneStage == true or Config.get("rep_enabled") == true then
            if not Movement.isInSafeZone() then
                Movement.tpToSafeZone({ emergency = true })
            end
        elseif not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setDoing("Server Hopping (Instant)", "Evade")
        return true
    end
    if tsState.activeHopFallbackUntil and tsState.activeHopFallbackUntil > 0 and os.clock() >= tsState.activeHopFallbackUntil then
        tsState.activeHopFallbackUntil = 0
        tsState.activeHopFallbackAttempted = false
        ctx.hop.clearHopState()
        proxDodgeUntil = 0
        State.isProxDodgeActive = false
        proxWaitStartedAt = 0
        if tsState.activeHopFallbackJobId ~= "" and tostring(game.JobId or "") == tsState.activeHopFallbackJobId then
            Watcher.recordAction("HOP", "Hop did not complete within 6s, resuming farm")
        end
        tsState.activeHopFallbackJobId = ""
    end

    if State.uiDodgeHopRequested == true then
        evadeState.ensureChainUnequippedEmergency()
        local hopReason = tostring(State.uiDodgeHopReason or "UI Dodge Hop")
        State.uiDodgeHopRequested = false
        State.uiDodgeHopReason = nil
        if not Movement.isInSafeZone() then
            Movement.tpToSafeZone({ emergency = true })
        end
        local hopped = ctx.hop.triggerServerHop(hopReason, buildHopOpts({
            isCrowdHop = false,
            fallbackMode = "Any Low-Pop",
            emergency = true,
            safeZoneStage = true,
        }))
        if hopped == true then
            State.isUltraInstinctDodging = false
        else
            State.isUltraInstinctDodging = false
            if State.isDeltaKeyLocked() then
                proxDodgeUntil = os.clock() + 15.0
            else
                proxDodgeUntil = os.clock() + 4.0
            end
            State.isProxDodgeActive = true
            if proxWaitStartedAt <= 0 then proxWaitStartedAt = os.clock() end
        end
        return true
    end

    if proxDodgeUntil > 0 then
        evadeState.ensureChainUnequippedEmergency()
        local nowProx = os.clock()
        local isFarmHold = (State.isCombatEngaged == true) or (State.isCombatRetreating == true) or (State.activeMode == "Combat")
        local defconHold = SurvivalService.getAliveInsuranceStatus().defcon == 1
        if nowProx < proxDodgeUntil then
            if defconHold then
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone({ emergency = true })
                end
            elseif not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            State.setDoing("Proximity Dodge Hold", "Evade")
            return true
        end
        local allowFriendsHold = Config.get(isFarmHold and "surv_prox_farm_allow_friends" or "surv_prox_train_allow_friends") == true
        local allowSquadHold = Config.get(isFarmHold and "surv_prox_farm_allow_squad" or "surv_prox_train_allow_squad") == true
        if tsState.proxLastThreatPlr
            and tsState.proxLastThreatPlr.Parent == Players
            and not (allowFriendsHold and State.isFriendCached(tsState.proxLastThreatPlr, false))
            and not (allowSquadHold and KillLogService.isAllySquadMember(tsState.proxLastThreatPlr))
            and State.lastFarmAnchor
            and State.lastFarmAnchor.cframe
        then
            local tChar = tsState.proxLastThreatPlr.Character
            local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
            local proxRadius = tonumber(Config.get(isFarmHold and "surv_prox_farm_radius" or "surv_prox_train_radius")) or (isFarmHold and 120 or 80)
            if tHrp and (tHrp.Position - State.lastFarmAnchor.cframe.Position).Magnitude <= proxRadius then
                local waitedSec = nowProx - (proxWaitStartedAt > 0 and proxWaitStartedAt or nowProx)
                if waitedSec >= 10.0 or proxLoopCount >= 2 then
                    local camperName = tsState.proxLastThreatPlr.Name
                    if State.isDeltaKeyLocked() then
                        proxDodgeUntil = nowProx + 6.0
                        proxWaitStartedAt = nowProx
                        if defconHold then
                            if not Movement.isInSafeZone() then
                                Movement.tpToSafeZone({ emergency = true })
                            end
                        elseif not Movement.isAtSkyPerch(80) then
                            Movement.tpToSkyPerch({ emergency = true })
                        end
                        State.setDoing("Key-Lock Sky Hold (" .. camperName .. ")", "Evade")
                        return true
                    end
                    Watcher.recordAction("PROX", string.format("[CampHop] %s camped spot for %ds -> hopping Any Low-Pop", camperName, math.floor(waitedSec)))
                    local hopped = ctx.hop.triggerServerHop("Spot Camped (" .. camperName .. ")", buildHopOpts({
                        isCrowdHop = false,
                        fallbackMode = "Any Low-Pop",
                        emergency = true,
                        safeZoneStage = true,
                    }))
                    if hopped == true then
                        proxLoopCount = 0
                        proxDodgeUntil = 0
                        proxWaitStartedAt = 0
                        tsState.proxLastThreatPlr = nil
                    else
                        proxDodgeUntil = nowProx + 4.0
                        State.isProxDodgeActive = true
                    end
                    return true
                end
                if proxWaitStartedAt <= 0 then
                    proxWaitStartedAt = nowProx
                end
                proxDodgeUntil = nowProx + 2.5
                State.setDoing(string.format("Proximity Dodge Wait (%s, %ds)", tsState.proxLastThreatPlr.Name, math.floor(waitedSec)), "Evade")
                return true
            end
        end
        proxDodgeUntil = 0
        proxWaitStartedAt = 0
        tsState.proxLastThreatPlr = nil
    end

    if State.isEvading and evadeState.reason == "KillLogThreat" then
        evadeState.ensureChainUnequippedEmergency()
        if os.clock() < evadeState.killLogUntil then
            State.setDoing("Evading KillLog Threat", "Evade")
            return true
        end
        evadeState.reason = nil
        State.isEvading = false
    end

    local hpPct = State.getHpPercent()
    local lowHpThresh = tonumber(Config.get("surv_low_hp_pct")) or 35
    local criticalBackstop = hpPct <= math.min(25, lowHpThresh)
    local btStepDownOwnsHp = Config.get("tr_enabled") == true
        and Config.get("tr_bt_hp_retreat") == true
        and State.activeTrainStat == "BT"
        and (not criticalBackstop)
    local combatOwnsHp = Config.get("cb_hp_retreat_enabled") == true
        and (State.isCombatEngaged == true
            or State.isCombatRetreating == true
            or Config.get("cb_enabled") == true
            or Config.get("cb_hunt_index_enabled") == true
            or State.isDumbbellMobSync == true)
        and (not criticalBackstop)
    if Config.get("surv_low_hp_evade") == true
        and not State.isQuestTalking
        and (not currentDeathTrainActive or (criticalBackstop and Config.get("tr_bt_hp_retreat") == true))
        and not btStepDownOwnsHp
        and not combatOwnsHp
        and evadeState.reason ~= "KillLogThreat"
    then
        local safeTrainRelease = Config.get("cb_hp_retreat_enabled") == true
            and Config.get("cb_hp_retreat_mode") == "Safe Train (No-Dmg)"
        if not State.isEvading and (hpPct <= lowHpThresh or criticalBackstop) then
            evadeState.ensureChainUnequippedEmergency()
            evadeState.reason = "LowHP"
            evadeState.lowHpUntil = os.clock() + 12.0
            State.isEvading = true
            if SurvivalService.getAliveInsuranceStatus().defcon == 1 then
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone({ emergency = true })
                end
            elseif not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            State.setDoing("Evading Low HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
            Watcher.recordAction("EVADE", "Low HP evade triggered at " .. tostring(math.floor(hpPct)) .. "%")
            return true
        elseif State.isEvading and evadeState.reason == "LowHP" then
            evadeState.ensureChainUnequippedEmergency()
            if safeTrainRelease and hpPct >= math.min(55, math.max(45, lowHpThresh + 15)) then
                evadeState.reason = nil
                evadeState.lowHpUntil = 0
                State.isEvading = false
                Watcher.recordAction("EVADE", "LowHP handoff to Safe Train")
            elseif hpPct >= 90 or (os.clock() >= (evadeState.lowHpUntil or 0) and hpPct >= 75) then
                local anchor = State.lastFarmAnchor
                local threatAtAnchor = anchor and anchor.cframe and select(1, KillLogService.hasNearbyThreatPlayer(anchor.cframe.Position, 160)) or false
                if threatAtAnchor then
                    evadeState.lowHpUntil = os.clock() + 4.0
                    State.setDoing("LowHP Hold (Threat at spot)", "Evade")
                    return true
                end
                evadeState.reason = nil
                evadeState.lowHpUntil = 0
                State.isEvading = false
                if anchor and anchor.cframe then
                    Movement.tpTo(anchor.cframe, { skyPlatform = true, allowNativeSkillTp = true })
                end
                Watcher.recordAction("EVADE", "HP recovered, resuming farm")
            else
                if os.clock() >= (evadeState.lowHpUntil or 0) and hpPct < 75 then
                    evadeState.lowHpUntil = os.clock() + 4.0
                end
                State.setDoing("Recovering HP (" .. tostring(math.floor(hpPct)) .. "%)", "Evade")
                return true
            end
        end
    elseif evadeState.reason ~= "KillLogThreat" then
        evadeState.reason = nil
        State.isEvading = false
    end

    if not State.isQuestTalking and SurvivalService.stepRepPredatorShield() then
        return true
    end

    if not State.isQuestTalking and stepCrowdAutoHop() then
        return true
    end

    if not State.isQuestTalking and tsState.stepNemesisGuard() then
        return true
    end

    if checkProximityThreat() then
        return true
    end

    if not State.isQuestTalking and checkKillLogThreat() then
        return true
    end

    enforceBloxyStealthGuard()
    tsState.stepStrangerGuardianDismiss()
    tsState.stepRepRankConceal()
    tsState.stepAutoGuardSquad()
    tsState.stepPowerSense()
    ctx.gear.stepAutoMaxSkillLevel()

    local skills = Registry.getUnlockedSkills()
    if Config.get("surv_auto_invis") == true
        and State.isSoulAttacking ~= true
        and State.isCombatEngaged ~= true
        and State.isKillingIntentActive ~= true
    then
        local nowInvis = os.clock()
        if skills.Invisible and (nowInvis - lastInvisAt) >= INVIS_COOLDOWN then
            local char = State.getCharacter()
            if char then
                if not State.isLocalInvisible() then
                    lastInvisAt = nowInvis
                    State.fireRemote({ "Skill_Invisible" })
                elseif (nowInvis - lastInvisRefreshAt) >= INVIS_REFRESH_COOLDOWN
                    and State.isEvading ~= true
                    and State.isCombatRetreating ~= true
                    and SurvivalService.getAliveInsuranceStatus().defcon ~= 1
                then
                    local invisPower = tonumber(LocalPlayer:GetAttribute("SPTS_Invisible")) or 0
                    local pp = State.getStat("PP")
                    if invisPower > 0 and pp >= (invisPower * 10.0) then
                        local myHrp = State.getHRP()
                        local nearThreat = false
                        if myHrp then
                            for _, plr in ipairs(Players:GetPlayers()) do
                                if plr ~= LocalPlayer
                                    and (not State.isFriendCached(plr, false))
                                    and (not KillLogService.isAllySquadMember(plr))
                                then
                                    local tChar = plr.Character
                                    local tHrp = tChar and tChar:FindFirstChild("HumanoidRootPart")
                                    if tHrp and (tHrp.Position - myHrp.Position).Magnitude <= 650 then
                                        nearThreat = true
                                        break
                                    end
                                end
                            end
                        end
                        if not nearThreat then
                            local reCloakDelay = 1.6
                            lastInvisRefreshAt = nowInvis
                            lastInvisAt = nowInvis - (INVIS_COOLDOWN - reCloakDelay)
                            State.fireRemote({ "Skill_Invisible" })
                            Watcher.recordAction("SURV", "Refreshed stealth power (PP >= 10.0x SPTS_Invisible)")
                        end
                    end
                end
            end
        end
    end

    if Config.get("surv_auto_conceal_aura") == true then
        local nowAura = os.clock()
        if (nowAura - lastAuraCheckAt) >= 2.0 then
            lastAuraCheckAt = nowAura
            tsState.cachedAuraVisible = isAuraCurrentlyVisible()
        end
        if tsState.cachedAuraVisible then
            auraHiddenSince = 0
            if skills.AuraToggle and nowAura >= auraBackoffUntil and (nowAura - lastAuraAt) >= AURA_COOLDOWN then
                lastAuraAt = nowAura
                auraConcealAttempts = auraConcealAttempts + 1
                local stepIdx = math.min(auraConcealAttempts, #AURA_BACKOFF_STEPS)
                local delaySec = AURA_BACKOFF_STEPS[stepIdx]
                auraBackoffUntil = nowAura + delaySec
                State.fireRemote({ "ConcealRevealAura" })
                lastAuraCheckAt = 0
                Watcher.recordAction("SURV", string.format("Concealed visible SPTS aura (backoff %.1fs)", delaySec))
            end
        elseif auraConcealAttempts > 0 then
            if auraHiddenSince == 0 then
                auraHiddenSince = nowAura
            elseif (nowAura - auraHiddenSince) >= AURA_HIDDEN_RESET_SEC then
                auraConcealAttempts = 0
                auraBackoffUntil = 0
                auraHiddenSince = 0
            end
        end
    end

    if Config.get("surv_keep_outside_safezone") == true
        and (not State.isQuestTalking)
        and (not State.isEvading)
        and (not State.isCombatRetreating)
        and (State.isRepSafeZoneStaging ~= true)
        and (os.clock() - lastExitSafeZoneAt) >= SAFEZONE_EXIT_DEBOUNCE
        and Movement.isInSafeZone()
    then
        lastExitSafeZoneAt = os.clock()
        Movement.tpToOutsideSafeZone()
        Watcher.recordAction("SURV", "Stepped outside SafeZone for Rank/Token ticks")
    end

    return false
end


function SurvivalService.ensurePostRespawnWalk()
    local alive, char, _, hum = ctx.gear.isCharAlive()
    if not alive or not char or not hum then
        return false
    end
    if tsState.respawnWalkedChar == char then
        return false
    end
    tsState.respawnWalkedChar = char
    tsState.respawnWalkUntil = os.clock() + 0.35
    tsState.respawnWalkCount = (tonumber(tsState.respawnWalkCount) or 0) + 1
    task.spawn(function()
        pcall(function()
            if hum and hum.Parent and hum.Health > 0 then
                hum:Move(Vector3.new(1, 0, 0), false)
                task.wait(0.28)
                if hum and hum.Parent and hum.Health > 0 then
                    hum:Move(Vector3.new(0, 0, 0), false)
                end
            end
        end)
    end)
    return true
end

function SurvivalService.getRespawnWalkCount()
    return tonumber(tsState.respawnWalkCount) or 0
end


function SurvivalService.bind(newCtx)
    ctx = newCtx
    tsState = newCtx and newCtx.tsState or tsState
    if not tsState then
        return
    end
    tsState.stepNemesisGuard = function()
        if Config.get("surv_nemesis_guard") == false then
            tsState.lastNemesisSnapshot = { onlineCount = 0, names = {}, lastAction = "DISABLED" }
            return false
        end
        if Config.get("rep_enabled") == true or State.isCounterAttacking == true or Movement.isInSafeZone() then
            return false
        end
        if type(KillLogService.getOnlineNemeses) ~= "function" then
            return false
        end
        local okList, list = pcall(KillLogService.getOnlineNemeses)
        if (not okList) or type(list) ~= "table" or #list == 0 then
            tsState.lastNemesisSnapshot = { onlineCount = 0, names = {}, lastAction = "CLEAR" }
            return false
        end
        local names = {}
        local dangerous = false
        local badRow = nil
        local riskTag = nil
        for i, row in ipairs(list) do
            if i <= 5 then
                table.insert(names, tostring(row.name or (row.player and row.player.Name) or "?"))
            end
            if (not dangerous) and row.player then
                local isBad, tag = SurvivalService.evaluateNemesisRisk(row.player)
                if isBad then
                    dangerous = true
                    badRow = row
                    riskTag = tag
                end
            end
        end
        tsState.lastNemesisSnapshot = {
            onlineCount = #list,
            names = names,
            lastAction = dangerous and ("EVADE_" .. tostring(riskTag)) or "KILLABLE_WATCH",
        }
        if not dangerous or not badRow then
            return false
        end
        local now = os.clock()
        if (now - (tsState.lastNemesisHopAt or 0)) < 5.0 then
            return false
        end
        tsState.lastNemesisHopAt = now
        evadeState.ensureChainUnequippedEmergency()
        if State.isDeltaKeyLocked() then
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            SurvivalService.setProxDodgeHold(10.0, string.format("Nemesis %s (%s) [Key-Lock Sky Hold]", tostring(badRow.name), tostring(riskTag)))
            Watcher.recordAction("NEMESIS", string.format("APEX Nemesis %s (%s) detected -> Key-Lock Sky Hold", tostring(badRow.name), tostring(riskTag)))
            State.setDoing("Nemesis Sky Hold (" .. tostring(badRow.name) .. ")", "Evade")
            return true
        else
            Watcher.recordAction("NEMESIS", string.format("APEX Nemesis %s (%s, %dm lost) -> 0ms Server Hop", tostring(badRow.name), tostring(riskTag), math.floor(tonumber(badRow.aliveLostMin) or 0)))
            local hopped = ctx.hop.triggerServerHop("Nemesis APEX (" .. tostring(badRow.name) .. ")", buildHopOpts({
                isCrowdHop = false,
                fallbackMode = "Any Low-Pop",
                emergency = true,
                safeZoneStage = true,
            }))
            if hopped ~= true then
                if not Movement.isInSafeZone() then
                    Movement.tpToSafeZone({ emergency = true })
                end
                SurvivalService.setProxDodgeHold(6.0)
            end
            State.setDoing("Nemesis Hop (" .. tostring(badRow.name) .. ")", "Evade")
            return true
        end
    end

    tsState.ensureStaffPrewarm = function()
        if Config.get("surv_admin_guard") ~= true then
            return
        end
        if tsState.staffAddedConn then
            return
        end
        for _, p in ipairs(Players:GetPlayers()) do
            isStaffCached(p)
        end
        local okConn, conn = pcall(function()
            return Players.PlayerAdded:Connect(function(p)
                if Config.get("surv_admin_guard") == true then
                    isStaffCached(p)
                end
            end)
        end)
        if okConn and conn then
            tsState.staffAddedConn = conn
        end
    end

    function tsState.stepStrangerGuardianDismiss()
        if Config.get("surv_auto_dismiss_stranger_guardian") ~= true then
            return false
        end
        local now = os.clock()
        if (now - (tsState.lastStrangerDismissAt or 0)) < 10.0 then
            return false
        end
        local gInfo = State.getGuardianInfo()
        local list = type(gInfo) == "table" and gInfo.guardedByList or nil
        if type(list) ~= "table" or #list == 0 then
            return false
        end
        for _, rawName in ipairs(list) do
            local name = tostring(rawName or "")
            if #name > 0 and (not LocalPlayer or name ~= LocalPlayer.Name) then
                local guardPlr = Players:FindFirstChild(name)
                local isTrusted = guardPlr ~= nil and (State.isFriendCached(guardPlr, false) or KillLogService.isAllySquadMember(guardPlr))
                if not isTrusted then
                    tsState.lastStrangerDismissAt = now
                    State.fireRemote({ "Guardian_Request", { "Dismiss", name } })
                    Watcher.recordAction("GUARDIAN", "Auto-dismissed stranger guardian: " .. name)
                    return true
                end
            end
        end
        return false
    end

    function tsState.stepRepRankConceal()
        if not State.isSaveLoaded() then
            return false
        end
        local wantConceal = (Config.get("rep_enabled") == true)
            and (Config.get("rep_side") == "Hero Farm")
            and (Config.get("rep_conceal_rank_tag") ~= false)
        if not wantConceal then
            tsState.lastRepRankConceal = false
            return false
        end
        local data = State.getClientData()
        local settings = type(data) == "table" and type(data.Settings) == "table" and data.Settings or nil
        if settings and settings.RepRank_Conceal == true then
            tsState.lastRepRankConceal = true
            return false
        end
        if settings and settings.RepRank_Conceal == false then
            tsState.lastRepRankConceal = false
        end
        if tsState.lastRepRankConceal == true then
            return false
        end
        if State.fireRemoteThrottled("setting_rep_rank_conceal", 5.0, { "Setting", "RepRank_Conceal", true }) then
            tsState.lastRepRankConceal = true
            Watcher.recordAction("SURV", "Enabled RepRank_Conceal for Hero Farm")
            return true
        end
        return false
    end

    function tsState.stepAutoGuardSquad()
        local gInfo = State.getGuardianInfo()
        local unlocked = gInfo ~= nil and (gInfo.unlocked == true or (tonumber(gInfo.mission1Pts) or 0) >= (tonumber(gInfo.mission1Goal) or 500))
        local psUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true
        tsState.guardianAutopilot = tsState.guardianAutopilot or {
            active = false,
            status = "Idle",
            targetName = nil,
            mission1Pts = 0,
            mission2Min = 0,
            powerSenseUnlocked = false,
            powerSenseActive = false,
            powerSenseTargets = 0,
            lastPowerSenseFireAt = 0,
        }
        local gap = tsState.guardianAutopilot
        gap.mission1Pts = gInfo and (tonumber(gInfo.mission1Pts) or 0) or 0
        gap.mission2Min = gInfo and (tonumber(gInfo.mission2Min) or 0) or 0
        gap.powerSenseUnlocked = psUnlocked
        gap.targetName = gInfo and gInfo.guardingName or nil

        local inCombatOrDefcon = State.isCombatEngaged == true
            or State.isCombatRetreating == true
            or SurvivalService.getAliveInsuranceStatus().defcon == 1
        if inCombatOrDefcon and gInfo and gInfo.guardingName ~= nil then
            if State.fireRemoteThrottled("guardian_unlink", 5.0, { "Guardian_Request" }) then
                Watcher.recordAction("GUARDIAN", "Unlinked active guard (Combat/DEFCON 1): " .. tostring(gInfo.guardingName))
            end
            gap.active = false
            gap.status = "Unlinked (Combat/DEFCON 1)"
            return false
        end

        local allowSquad = Config.get("surv_auto_guard_squad") == true
        local allowPublicM2 = Config.get("surv_auto_guard_public_m2") == true
        if (not allowSquad) and (not allowPublicM2) then
            gap.active = false
            gap.status = psUnlocked and "M2 Done" or "Disabled"
            return false
        end
        if not unlocked then
            gap.active = false
            gap.status = string.format("M1 %d/%d", gap.mission1Pts, gInfo and (tonumber(gInfo.mission1Goal) or 500) or 500)
            return false
        end
        if psUnlocked then
            gap.active = false
            gap.status = "M2 Complete"
            return false
        end
        local now = os.clock()
        if (now - (tsState.lastGuardSquadCheckAt or 0)) < 5.0 then
            return false
        end
        tsState.lastGuardSquadCheckAt = now
        if State.isDead or State.isEvading or State.isCombatRetreating or State.isCombatEngaged or Movement.isInSafeZone() then
            gap.status = "Paused (Safe/Combat)"
            return false
        end
        if SurvivalService.getAliveInsuranceStatus().defcon == 1 then
            gap.active = false
            gap.status = "Paused (DEFCON 1)"
            return false
        end
        if gInfo and gInfo.guardingName ~= nil then
            gap.active = true
            gap.status = "Guarding " .. tostring(gInfo.guardingName)
            return false
        end
        if (now - (tsState.lastGuardSquadFireAt or 0)) < 15.0 then
            return false
        end
        local myHrp = State.getHRP()
        if not myHrp then
            return false
        end
        local safePart = Registry.getSafeZonePart()
        local myPP = tonumber(State.getStat("PP")) or 0
        local bestCandidate = nil
        local bestPriority = 99
        local bestDist = 56
        local bestIsSquad = false
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                local isSquad = KillLogService.isSameSquadMember(plr)
                local isFriend = (not isSquad) and State.isFriendCached(plr, false)
                local rep = tonumber(State.getPlayerReputation(plr)) or 0
                local isHostilePublic = KillLogService.isBlackListed(plr)
                    or KillLogService.isEnemySquadMember(plr)
                    or KillLogService.isRevengeTarget(plr)
                local candidatePriority = nil
                if isSquad then
                    candidatePriority = 1
                elseif isFriend then
                    candidatePriority = 2
                elseif allowPublicM2 and rep >= 0 and (not isHostilePublic) then
                    candidatePriority = 3
                end
                if candidatePriority ~= nil then
                    local char = plr.Character
                    local hum = char and char:FindFirstChildOfClass("Humanoid")
                    local hrp = char and char:FindFirstChild("HumanoidRootPart")
                    if hum and hum.Health > 0 and hrp then
                        local inSafe = (char:FindFirstChild("SafeZoneShield") ~= nil)
                            or (char:FindFirstChildOfClass("ForceField") ~= nil)
                            or (safePart ~= nil and Movement.isInsideBox(hrp.Position, safePart, 1.5))
                        local isVillain = (rep < 0)
                        local isNemesis = (type(KillLogService.isNemesis) == "function") and KillLogService.isNemesis(plr)
                        local isApexThreat = (type(evadeState.isDeadlyApexChaser) == "function") and select(1, evadeState.isDeadlyApexChaser(plr, myPP, safePart)) == true
                        local alreadyGuarded = (type(State.getPlayerGuardian) == "function" and State.getPlayerGuardian(plr) ~= nil)
                            or (plr:GetAttribute("GuardedBy") ~= nil and tostring(plr:GetAttribute("GuardedBy")) ~= "")
                            or (char:FindFirstChild("GuardianShield") ~= nil)
                        local dist = (hrp.Position - myHrp.Position).Magnitude
                        if (not inSafe) and (not isVillain) and (not isNemesis) and (not isApexThreat) and (not alreadyGuarded) and dist <= 56 then
                            if candidatePriority < bestPriority or (candidatePriority == bestPriority and dist < bestDist) then
                                bestPriority = candidatePriority
                                bestDist = dist
                                bestCandidate = plr
                                bestIsSquad = isSquad
                            end
                        end
                    end
                end
            end
        end
        if bestCandidate then
            tsState.lastGuardSquadFireAt = now
            local statusLabel = "Auto-guarding " .. bestCandidate.Name .. (bestIsSquad and " (Squad)" or " (Public M2)")
            gap.active = true
            gap.targetName = bestCandidate.Name
            gap.status = statusLabel
            State.fireRemote({ "Guardian_Request", bestCandidate })
            Watcher.recordAction("GUARDIAN", statusLabel)
            return true
        end
        gap.active = false
        gap.status = allowPublicM2 and "No Safe Target in 56m" or "No Squadmate in 56m"
        return false
    end

    function tsState.stepPowerSense()
        tsState.guardianAutopilot = tsState.guardianAutopilot or {
            active = false,
            status = "Idle",
            targetName = nil,
            mission1Pts = 0,
            mission2Min = 0,
            powerSenseUnlocked = false,
            powerSenseActive = false,
            powerSenseTargets = 0,
            lastPowerSenseFireAt = 0,
        }
        local gap = tsState.guardianAutopilot
        local gInfo = State.getGuardianInfo()
        local psInfo = State.getPowerSenseInfo()
        gap.powerSenseUnlocked = gInfo ~= nil and gInfo.powerSenseUnlocked == true
        gap.powerSenseActive = psInfo ~= nil and psInfo.active == true
        gap.powerSenseTargets = psInfo and (tonumber(psInfo.count) or 0) or 0

        if not State.isSaveLoaded() then
            return false
        end
        if Config.get("surv_auto_power_sense") ~= true then
            return false
        end
        if (not gap.powerSenseUnlocked) or State.isDead then
            return false
        end
        local now = os.clock()
        if (now - (tsState.lastPowerSenseScanAt or 0)) < 2.0 then
            return false
        end
        tsState.lastPowerSenseScanAt = now
        if (not gap.powerSenseActive) and (now - (gap.lastPowerSenseFireAt or 0)) >= 15.0 then
            gap.lastPowerSenseFireAt = now
            State.fireRemote({ "PowerSense_Request", true })
            Watcher.recordAction("POWER_SENSE", "Activated PowerSense auto-intel")
        end
        local lp = Players.LocalPlayer
        local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
        local psNames = pg and (pg:FindFirstChild("PowerSense_Names") or pg:FindFirstChild("PowerSense_Names", true))
        local seenTargets = {}
        if psNames then
            for _, child in ipairs(psNames:GetChildren()) do
                local isVisible = (child:IsA("BillboardGui") and child.Enabled ~= false)
                    or (child:IsA("GuiObject") and child.Visible ~= false)
                if isVisible then
                    local targetPlr = Players:FindFirstChild(child.Name)
                    if targetPlr and targetPlr ~= LocalPlayer then
                        seenTargets[targetPlr] = true
                        local rawAttr = tonumber(targetPlr:GetAttribute("PowerSenseAlpha") or child:GetAttribute("Alpha")) or 0.5
                        State.setPowerSenseTarget(targetPlr, {
                            alpha = math.clamp(rawAttr, 0.05, 1),
                            isWeaker = true,
                            updatedAt = now,
                            source = "power_sense",
                        })
                    end
                end
            end
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer and (not seenTargets[plr]) and State.getPowerSenseTarget(plr) ~= nil then
                State.setPowerSenseTarget(plr, nil)
            end
        end
        return true
    end

    SurvivalService.init()
end

function SurvivalService.destroy()
    if tsState and tsState.staffAddedConn then
        pcall(function()
            tsState.staffAddedConn:Disconnect()
        end)
        tsState.staffAddedConn = nil
    end
    if tsState and tsState.invisBroadcastConn then
        pcall(function()
            tsState.invisBroadcastConn:Disconnect()
        end)
        tsState.invisBroadcastConn = nil
    end
    if tsState then
        tsState.survivalInitialized = false
        tsState.lastRejoinHookAttemptAt = 0
        tsState.lastStrangerDismissAt = 0
        tsState.lastRepRankConceal = false
        tsState.staffRetryAt = {}
        tsState.rejoinBlockSuppressedCount = 0
        tsState.cachedAuraVisible = false
        tsState.lastPowerSenseScanAt = 0
        tsState.lastNemesisHopAt = 0
        tsState.lastNemesisSnapshot = nil
        tsState.proxLastThreatPlr = nil
        tsState.adminAlertedUserIds = {}
        tsState.nextInputPingAt = 0
        tsState.lastF2pGuardApplied = nil
        tsState.respawnWalkedChar = nil
        tsState.respawnWalkUntil = 0
        tsState.lastKeyLockLogAt = 0
        tsState.lastUpdateNoticeAt = 0
        tsState.predatorChaserTrack = {}
        tsState.deadlyApexCache = nil
    end
    rejoinBlockerInstalled = false
    cachedResetTimerConn = nil
    lastAuraCheckAt = 0
    lastInvisAt = 0
    farmZoneSidestepHandler = nil
    proxDodgeUntil = 0
    State.isProxDodgeActive = false
    proxWaitStartedAt = 0
    proxLoopCount = 0
    proxLoopWindowStart = 0
    staffCache = {}
    staffPending = {}
    lastInputPingAt = 0
    lastInvisRefreshAt = 0
end

return SurvivalService
