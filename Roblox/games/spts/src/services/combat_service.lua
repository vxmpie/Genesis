-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local DodgeService = require("services/dodge_service")
local KillLogService = require("services/killlog_service")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")
local CombatSkills = require("services/combat_skills")
local CombatBlitz = require("services/combat_blitz")
local CombatModes = require("services/combat_modes")

-- --- Constants ---
local ZONE_SWITCH_COOLDOWN = 0.45
local STALL_WATCHDOG_SEC = 4.5
local STALL_BLACKLIST_SEC = 10.0
local ZONE_CLEAR_RADIUS = 110
local PLAYER_NEAR_MOB_RADIUS = 85
local EMPTY_CONFIRM_SEC = 0.40
local STALL_CLOSEIN_SEC = 2.2

-- --- Module ---
local CombatService = {}
local LocalPlayer = Players.LocalPlayer
local notifier = nil
local toggleSyncFn = nil
local combatRetreating = false
local orbitPhase = 0
local lastOrbitAt = 0
local activeMob = nil
local currentZoneId = nil
local sweepZoneId = nil
local lastZoneSwitchAt = 0
local zoneSwitchJitter = 0
local zoneVisitState = {
    zoneId = nil,
    startKills = 0,
}
local zoneArrivedAt = 0
local zoneClearedAt = {}
local sidesteppedZones = {}
local weekendHuntDeferredLogged = false
local v3State = {
    emptyConfirmSinceAt = 0,
    remoteWindow = {},
    specialCdUntil = {},
    lastSpecialCastAt = 0,
    lastSpecialKey = nil,
    remoteConn = nil,
    closeInActive = false,
    kiPassiveTicks = 0,
    recentEngagedMobs = {},
    countedDeaths = {},
    lastHpPct = nil,
    lastHpAt = 0,
    burstShieldUntil = 0,
    hazardStallSinceAt = 0,
    tickSnapshot = nil,
    dualPerch = {
        pairKey = nil,
        zoneA = nil,
        zoneB = nil,
        midpoint = nil,
        emptySinceA = 0,
        emptySinceB = 0,
        activeMidpoint = false,
        primaryZoneId = nil,
        waveStartAt = 0,
        waveWasMidpoint = false,
        unsupported = {},
        unsupportedStrikes = {},
    },
    dualPerchBench = {},
    zoneRespawnSec = {},
    zoneContaminatedByDip = {},
    zoneWasEmptyAt = {},
    spawnAnticipationCount = 0,
    wakeProbeZoneId = nil,
    wakeProbeStartedAt = 0,
    wakeProbeCount = 0,
    lastWakeProbedAt = {},
    lastGlobalWakeAt = 0,
    slamReflectBlockedCount = 0,
    skySiegeActive = false,
    skySiegeZoneId = nil,
    SKY_SIEGE_ALT = 135,
    skySiegeCooldownPerchAlt = 210,
    skySiegeOrbitAngle = 0,
    skySiegeOrbitRadius = 48,
    idleBtDipActive = false,
    idleBtDipStartedAt = 0,
    idleBtDipCount = 0,
    idleBtDipSec = 0,
    idleBtAreaLabel = nil,
    emptyWakeFailedAt = {},
    lastSphereSuppressed = false,
    lastIdleAnticipateZoneId = nil,
    lastIdleAnticipateAt = 0,
    dualWaveStartAt = 0,
    dualWavePairKey = nil,
    dualWaveWasMidpoint = false,
    lastBlitzSafeZones = {},
    preWarpHoldUntil = {},
    preWarpCount = 0,
    preWarpBypassSwitch = false,
    pendingPreWarpYield = nil,
    softDeadLockSec = 0.65,
    softDeadUntil = {},
    sniper = {
        activeZoneId = nil,
        phase = "Idle",
        skillId = nil,
        lastStrikeAt = 0,
        lastStrikeRetreatAt = 0,
        lastInvisAt = 0,
        probeStartedAt = 0,
        strikes = 0,
        retreats = 0,
    },
    xmasPilot = {
        active = false,
        status = "Idle",
        trace = "Christmas Krampus",
        kills = 0,
        killsReq = 0,
        armorOwned = 0,
        armorTotal = 5,
        lastClaimAt = 0,
        lastQuestCheckAt = 0,
        lastIndexClaimAt = 0,
    },
    safeAutoFinishCache = {
        at = 0,
        zone = nil,
        entry = nil,
    },
}
local tracker = {
    initialized = false,
    conns = {},
    mobConns = {},
    lastDeathAt = {},
    respawnIntervals = {},
    waveRespawnIntervals = {},
    zoneWaveSize = {},
    stallModel = nil,
    stallLastHp = nil,
    stallLastDmgAt = 0,
    blacklistUntil = {},
}

-- --- Facade Re-Exports ---
CombatService.isZoneSafe = CombatSkills.isZoneSafe
CombatService.hasAnySafeMobZone = CombatSkills.hasAnySafeMobZone
CombatService.getSkillCooldownStrip = CombatSkills.getSkillCooldownStrip

CombatService.getBlitzYieldSummary = CombatBlitz.getBlitzYieldSummary
CombatService.resetBlitzYield = CombatBlitz.resetBlitzYield

CombatService.isZoneSniperEligible = CombatModes.isZoneSniperEligible
CombatService.isAutoFinishSafeIndexActive = CombatModes.isAutoFinishSafeIndexActive
CombatService.getHuntIndexTelemetryText = CombatModes.getHuntIndexTelemetryText
CombatService.getNextLockedZoneInfo = CombatModes.getNextLockedZoneInfo
CombatService.getNextLockedZoneReadiness = CombatModes.getNextLockedZoneReadiness
CombatService.getSniperStats = CombatModes.getSniperStats
CombatService.getSniperCatalog = CombatModes.getSniperCatalog
CombatService.getChristmasEventPilotStatus = CombatModes.getChristmasEventPilotStatus
CombatService.stepChristmasEventPilot = CombatModes.stepChristmasEventPilot

-- --- Helpers ---
local function isStreamingEnabled()
    return Workspace.StreamingEnabled == true
end

local function getAdaptiveStreamGrace()
    if not isStreamingEnabled() then
        return 0
    end
    local ok, pingMs = pcall(function()
        return Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
    end)
    if ok and type(pingMs) == "number" and pingMs > 0 then
        return math.clamp((pingMs / 1000) * 1.5 + 0.25, 0.35, 1.25)
    end
    return CombatBlitz.BLITZ_STREAM_GRACE
end

local function getEffectiveEmptyConfirmSec(zoneId)
    if zoneVisitState.zoneId ~= zoneId then
        return (not isStreamingEnabled()) and 0.22 or EMPTY_CONFIRM_SEC
    end
    local killsHere = (tonumber(State.mobKills) or 0) - (zoneVisitState.startKills or 0)
    local waveSize = tracker.zoneWaveSize[zoneId] or 0
    if killsHere > 0 and waveSize > 0 and killsHere >= waveSize then
        return 0.05
    end
    if killsHere > 0 then
        return 0.12
    end
    return (not isStreamingEnabled()) and 0.22 or EMPTY_CONFIRM_SEC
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


local function resetZoneVisitState()
    zoneVisitState.zoneId = nil
    zoneVisitState.startKills = 0
end


function CombatService.resetTransientState()
    CombatSkills.endSoulAttack()
    CombatSkills.endKillingIntent()
    CombatBlitz.resetBlitzYieldSnapshot()
    resetZoneVisitState()
    v3State.pendingPreWarpYield = nil
    v3State.preWarpBypassSwitch = false
end


function CombatService.cleanupIfIdle()
    CombatSkills.endSoulAttack()
    CombatSkills.endKillingIntent()
    Movement.setNoclip(false)
    State.isCombatEngaged = false
    State.isSoulAttacking = false
    State.isCombatRetreating = false
    combatRetreating = false
    State.combatStance = "Idle"
    activeMob = nil
    currentZoneId = nil
    sweepZoneId = nil
    tracker.stallModel = nil
    v3State.closeInActive = false
    v3State.emptyConfirmSinceAt = 0
    v3State.lastHpPct = nil
    v3State.lastHpAt = 0
    v3State.burstShieldUntil = 0
    v3State.hazardStallSinceAt = 0
    v3State.softDeadUntil = {}
    v3State.preWarpHoldUntil = {}
    v3State.zoneWasEmptyAt = {}
    v3State.zoneContaminatedByDip = {}
    v3State.lastSphereSuppressed = false
    v3State.lastIdleAnticipateZoneId = nil
    v3State.lastIdleAnticipateAt = 0
    v3State.wakeProbeZoneId = nil
    v3State.wakeProbeStartedAt = 0
    v3State.lastGlobalWakeAt = 0
    v3State.skySiegeActive = false
    v3State.skySiegeZoneId = nil
    v3State.skySiegeOrbitAngle = 0
    if v3State.idleBtDipActive and (v3State.idleBtDipStartedAt or 0) > 0 then
        v3State.idleBtDipSec = (tonumber(v3State.idleBtDipSec) or 0) + math.max(0, os.clock() - v3State.idleBtDipStartedAt)
    end
    v3State.idleBtDipActive = false
    v3State.idleBtDipStartedAt = 0
    v3State.idleBtAreaLabel = nil
    v3State.dualWaveStartAt = 0
    v3State.dualWavePairKey = nil
    v3State.dualWaveWasMidpoint = false
    v3State.dualPerch.activeMidpoint = false
    v3State.dualPerch.primaryZoneId = nil
    v3State.dualPerch.waveStartAt = 0
    v3State.dualPerch.waveWasMidpoint = false
    v3State.clearDualPerchEmpty()
    v3State.sniper.activeZoneId = nil
    v3State.sniper.phase = "Idle"
    v3State.sniper.skillId = nil
    zoneArrivedAt = 0
    zoneClearedAt = {}
    for k in pairs(CombatBlitz.blitzZoneClearedAt) do CombatBlitz.blitzZoneClearedAt[k] = nil end
    CombatBlitz.setLastBlitzPrunedCount(0)
    CombatBlitz.resetBlitzYieldSnapshot()
    resetZoneVisitState()
    tracker.lastDeathAt = {}
    State.setCombatTarget("None")
end


function CombatService.hasLiveTarget()
    return activeMob ~= nil and activeMob.humanoid ~= nil and activeMob.humanoid.Health > 0
end

local function canSwitchZone(now)
    local cd = (Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") and CombatBlitz.BLITZ_ZONE_SWITCH_COOLDOWN or ZONE_SWITCH_COOLDOWN
    return ((now or os.clock()) - lastZoneSwitchAt) >= (cd + zoneSwitchJitter)
end

local function hasNonAllyPlayerInServer()
    local myHrp = State.getHRP()
    if not myHrp then
        return false
    end
    local myPos = myHrp.Position
    local allowFriends = Config.get("surv_prox_farm_allow_friends") == true
    local allowSquad = Config.get("surv_prox_farm_allow_squad") == true
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer
            and not (allowFriends and State.isFriendCached(plr, false))
            and not (allowSquad and KillLogService.isAllySquadMember(plr))
        then
            local pChar = plr.Character
            local pHrp = pChar and pChar:FindFirstChild("HumanoidRootPart")
            if pChar and pHrp and pChar:FindFirstChild("SafeZoneShield") == nil then
                if (pHrp.Position - myPos).Magnitude <= 450 then
                    return true
                end
            end
        end
    end
    return false
end

local function maintainCombatDumbbell()
    if Config.get("cb_hold_dumbbell") == true or State.isDumbbellMobSync == true then
        TrainService.unequipChainIfNeeded()
        TrainService.ensureCombatDumbbellNonBlocking()
        if State.isDumbbellMobSync == true then
            TrainService.syncActiveTrainMetadata("FS", nil)
        elseif Config.get("cb_hold_dumbbell") == true and TrainService.hasUnlockedDumbbell() == true then
            State.setActiveTrainStats("FS", nil, "combat_dumbbell", nil)
        end
    else
        TrainService.unequipDumbbellIfNeeded(false)
    end
end

local function markZoneSwitched(newZoneId)
    lastZoneSwitchAt = os.clock()
    if Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" then
        zoneSwitchJitter = (Config.get("cb_stealth_mode") == true and hasNonAllyPlayerInServer())
            and (0.25 + (math.random() * 0.40))
            or 0
    else
        zoneSwitchJitter = 0.05 + (math.random() * 0.10)
    end
    if currentZoneId ~= nil and currentZoneId ~= newZoneId then
        tracker.lastDeathAt[currentZoneId] = nil
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        activeMob = nil
        tracker.stallModel = nil
    end
    if currentZoneId ~= newZoneId then
        CombatBlitz.setBlitzZoneEnteredAt(os.clock())
        v3State.emptyConfirmSinceAt = 0
        v3State.closeInActive = false
        if newZoneId ~= nil then
            CombatBlitz.blitzLastVisitedAt[newZoneId] = os.clock()
            CombatBlitz.blitzZoneClearedAt[newZoneId] = nil
            zoneClearedAt[newZoneId] = nil
        end
        CombatBlitz.resetBlitzYieldSnapshot()
        zoneVisitState.zoneId = newZoneId
        zoneVisitState.startKills = tonumber(State.mobKills) or 0
    end
    zoneArrivedAt = 0
    currentZoneId = newZoneId
end


-- --- Event-Driven Respawn Tracker ---
local function resolveMobZoneId(mob)
    local hrp = mob and (mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart)
    if not hrp then
        return nil
    end
    local zones = Registry.getMonsterZones()
    local bestId = nil
    local bestDist = math.huge
    for _, z in ipairs(zones) do
        local d = (hrp.Position - z.position).Magnitude
        if d < bestDist then
            bestDist = d
            bestId = z.id
        end
    end
    return bestId
end


local function pruneBlacklist(now)
    for model, untilAt in pairs(tracker.blacklistUntil) do
        if not model or not model.Parent or now >= untilAt then
            tracker.blacklistUntil[model] = nil
        end
    end
    CombatSkills.pruneSoftDead(now)
end

local function beginTickSnapshot()
    local now = os.clock()
    pruneBlacklist(now)
    local zones = Registry.getMonsterZones()
    local snap = {
        now = now,
        zones = zones,
        fs = State.getStat("FS"),
        bt = State.getStat("BT"),
        pp = State.getStat("PP"),
        dmgMult = State.getDamageMultiplier(),
        myMaxHp = State.getEffectiveMaxHp(),
        unlocked = Registry.getUnlockedSkills() or {},
        players = Players:GetPlayers(),
        witnessCache = {},
        safeCache = {},
        hazardCache = {},
        monstersByZone = {},
        allLiveMobs = {},
    }
    local monstersFolder = Workspace:FindFirstChild("Monsters")
    if monstersFolder and #zones > 0 then
        for _, mob in ipairs(monstersFolder:GetChildren()) do
            if not (tracker.blacklistUntil[mob] and now < tracker.blacklistUntil[mob]) then
                local hum = mob:FindFirstChildOfClass("Humanoid")
                local hrp = mob:FindFirstChild("HumanoidRootPart") or mob.PrimaryPart
                local isAlive = hum and hrp and hum.Health > 0
                if isAlive and (tracker.stallModel == mob or tracker.blacklistUntil[mob] ~= nil) then
                    local okState, humState = pcall(hum.GetState, hum)
                    if okState and humState == Enum.HumanoidStateType.Dead then
                        isAlive = false
                    end
                end
                if isAlive then
                    local matchedZone = nil
                    local bestDist = math.huge
                    local mPos = hrp.Position
                    for _, z in ipairs(zones) do
                        if z.position then
                            local d = (mPos - z.position).Magnitude
                            if d < bestDist then
                                bestDist = d
                                matchedZone = z
                            end
                        end
                    end
                    local zId = matchedZone and matchedZone.id or 0
                    local entry = {
                        model = mob,
                        humanoid = hum,
                        hrp = hrp,
                        displayName = tostring(hum.DisplayName ~= "" and hum.DisplayName or mob.Name),
                        health = hum.Health,
                        maxHealth = hum.MaxHealth,
                        zoneId = zId,
                        distToZone = bestDist,
                    }
                    table.insert(snap.allLiveMobs, entry)
                    local bucket = snap.monstersByZone[zId]
                    if not bucket then
                        bucket = {}
                        snap.monstersByZone[zId] = bucket
                    end
                    table.insert(bucket, entry)
                end
            end
        end
    end
    v3State.tickSnapshot = snap
    return snap
end

local function endTickSnapshot()
    v3State.tickSnapshot = nil
end

local function getFilteredLiveMonsters(zoneId)
    local snap = v3State.tickSnapshot
    if snap then
        local bucket = snap.monstersByZone[zoneId]
        return bucket or {}
    end
    local now = os.clock()
    pruneBlacklist(now)
    local raw = Registry.getLiveMonsters(zoneId)
    local out = {}
    for _, m in ipairs(raw) do
        if not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model]) then
            table.insert(out, m)
        end
    end
    return out
end


local function getActiveZoneLiveMonsters(zone)
    local snap = v3State.tickSnapshot
    local hrp = State.getHRP()
    local myPos = (hrp and hrp.Parent) and hrp.Position or nil
    local zRadius = (type(zone) == "table" and tonumber(zone.spawnRadius)) or ZONE_CLEAR_RADIUS
    if snap then
        local out = {}
        local zones = snap.zones
        local targetId = zone and zone.id or nil
        local targetPos = zone and zone.position or nil
        for _, m in ipairs(snap.allLiveMobs) do
            if not CombatSkills.isUnsafeOtherZoneId(m.zoneId, targetId, zones) then
                local mPos = m.hrp.Position
                local inZone = (targetId ~= nil) and (m.zoneId == targetId)
                local nearZone = (targetPos ~= nil) and ((mPos - targetPos).Magnitude <= zRadius)
                local nearPlayer = (myPos ~= nil) and ((mPos - myPos).Magnitude <= PLAYER_NEAR_MOB_RADIUS)
                if inZone or nearZone or nearPlayer then
                    table.insert(out, m)
                end
            end
        end
        return out
    end
    local now = os.clock()
    pruneBlacklist(now)
    local zones = Registry.getMonsterZones()
    local raw = Registry.getLiveMonstersInZoneOrRadius(zone, zRadius, myPos, PLAYER_NEAR_MOB_RADIUS)
    local out = {}
    for _, m in ipairs(raw) do
        if not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
            and not CombatSkills.isUnsafeOtherZoneId(m.zoneId, zone.id, zones)
        then
            table.insert(out, m)
        end
    end
    return out
end

local function getZoneLiveMonstersByRadius(zone)
    local snap = v3State.tickSnapshot
    local zRadius = (type(zone) == "table" and tonumber(zone.spawnRadius)) or ZONE_CLEAR_RADIUS
    if snap then
        local out = {}
        local zones = snap.zones
        local targetId = zone and zone.id or nil
        local targetPos = zone and zone.position or nil
        for _, m in ipairs(snap.allLiveMobs) do
            if not CombatSkills.isUnsafeOtherZoneId(m.zoneId, targetId, zones) then
                local inZone = (targetId ~= nil) and (m.zoneId == targetId)
                local nearZone = (targetPos ~= nil) and ((m.hrp.Position - targetPos).Magnitude <= zRadius)
                if inZone or nearZone then
                    table.insert(out, m)
                end
            end
        end
        return out
    end
    local now = os.clock()
    pruneBlacklist(now)
    local zones = Registry.getMonsterZones()
    local raw = Registry.getLiveMonstersInZoneOrRadius(zone, zRadius, nil, 0)
    local out = {}
    for _, m in ipairs(raw) do
        if not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
            and not CombatSkills.isUnsafeOtherZoneId(m.zoneId, zone.id, zones)
        then
            table.insert(out, m)
        end
    end
    return out
end

local function attachMobDied(mob, hum, knownZoneId)
    local conns = tracker.mobConns[mob]
    if not conns or not hum then
        return
    end
    table.insert(conns, hum.Died:Connect(function()
        local nowDied = os.clock()
        local zid = knownZoneId or resolveMobZoneId(mob)
        if zid and currentZoneId == zid then
            tracker.lastDeathAt[zid] = nowDied
        end
        local engagedAt = v3State.recentEngagedMobs[mob]
        if engagedAt and (nowDied - engagedAt) <= 5.0 and not v3State.countedDeaths[mob] then
            v3State.countedDeaths[mob] = true
            State.recordKill()
            Watcher.recordAction("KILL", "Defeated " .. tostring(hum.DisplayName ~= "" and hum.DisplayName or mob.Name))
        end
    end))
end

local function hookTrackedMob(mob)
    if not mob or tracker.mobConns[mob] then
        return
    end
    local function recordRespawnInterval(zid, tNow)
        if not zid then
            return
        end
        local refClearedAt = CombatBlitz.blitzZoneClearedAt[zid] or zoneClearedAt[zid]
        if not refClearedAt then
            return
        end
        local elapsed = tNow - refClearedAt
        if elapsed >= 2.0 and elapsed <= 15.0 then
            local prev = tracker.respawnIntervals[zid]
            local updated = prev and (0.4 * elapsed + 0.6 * prev) or elapsed
            tracker.respawnIntervals[zid] = math.clamp(updated, 2.0, 12.0)
        end
        CombatBlitz.blitzZoneClearedAt[zid] = nil
        zoneClearedAt[zid] = nil
        tracker.lastDeathAt[zid] = nil
    end
    local now = os.clock()
    local zoneId = resolveMobZoneId(mob)
    if zoneId then
        recordRespawnInterval(zoneId, now)
        CombatBlitz.blitzZoneClearedAt[zoneId] = nil
    end
    local conns = {}
    table.insert(conns, mob.AncestryChanged:Connect(function(_, parent)
        if not parent and tracker.mobConns[mob] then
            for _, c in ipairs(tracker.mobConns[mob]) do
                pcall(function()
                    c:Disconnect()
                end)
            end
            tracker.mobConns[mob] = nil
            v3State.recentEngagedMobs[mob] = nil
            v3State.countedDeaths[mob] = nil
            v3State.softDeadUntil[mob] = nil
        end
    end))
    tracker.mobConns[mob] = conns

    local hum = mob:FindFirstChildOfClass("Humanoid")
    if hum then
        attachMobDied(mob, hum, zoneId)
    end
    if not zoneId or not hum then
        task.spawn(function()
            if not zoneId then
                local hrp = mob:FindFirstChild("HumanoidRootPart") or mob:WaitForChild("HumanoidRootPart", 3)
                if hrp and mob.Parent and tracker.mobConns[mob] then
                    zoneId = resolveMobZoneId(mob)
                    if zoneId then
                        recordRespawnInterval(zoneId, os.clock())
                        CombatBlitz.blitzZoneClearedAt[zoneId] = nil
                    end
                end
            end
            if not hum and mob.Parent and tracker.mobConns[mob] then
                local wHum = mob:FindFirstChildOfClass("Humanoid") or mob:WaitForChild("Humanoid", 3)
                if wHum and mob.Parent and tracker.mobConns[mob] then
                    attachMobDied(mob, wHum, zoneId)
                end
            end
        end)
    end
end

local function hookTrackedMonstersFolder(monsters)
    for _, mob in ipairs(monsters:GetChildren()) do
        hookTrackedMob(mob)
    end
    table.insert(tracker.conns, monsters.ChildAdded:Connect(function(mob)
        hookTrackedMob(mob)
    end))
end

function v3State.ensureRemoteEventBound()
    if v3State.remoteConn ~= nil then
        return true
    end
    local remoteEvent = ReplicatedStorage:FindFirstChild("RemoteEvent")
    if remoteEvent and remoteEvent:IsA("RemoteEvent") then
        v3State.remoteConn = remoteEvent.OnClientEvent:Connect(function(arg1, arg2, arg3, arg4)
            local p1, p2, p3, p4 = arg1, arg2, arg3, arg4
            if type(arg1) == "table" then
                p1, p2, p3, p4 = arg1[1], arg1[2], arg1[3], arg1[4]
            end
            if p1 == "SpecialCastOk" then
                local cdKey = tostring(p3 or "SpecialSkillAt")
                local cdSec = tonumber(p4) or 0
                if cdSec > 0 then
                    v3State.specialCdUntil[cdKey] = os.clock() + cdSec + 0.04
                end
            elseif p1 == "SpecialCooldownWarn" then
                local warnKey = v3State.lastSpecialKey
                if warnKey then
                    local cur = v3State.specialCdUntil[warnKey] or os.clock()
                    v3State.specialCdUntil[warnKey] = math.max(cur, os.clock()) + 0.35
                end
            end
        end)
        return true
    end
    return false
end

function CombatService.init()
    if tracker.initialized then
        v3State.ensureRemoteEventBound()
        return
    end
    tracker.initialized = true
    local monsters = Workspace:FindFirstChild("Monsters")
    if monsters then
        hookTrackedMonstersFolder(monsters)
    end
    table.insert(tracker.conns, Workspace.ChildAdded:Connect(function(child)
        if child.Name == "Monsters" then
            hookTrackedMonstersFolder(child)
        end
    end))
    v3State.ensureRemoteEventBound()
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
    local zones = Registry.getMonsterZones()
    local qInfo = Registry.getQuestInfo()
    local nextNo = State.getStat("MainQuestNo") + 1
    local q = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(q) == "table" then
        local reqs = Registry.parseMainQuestReqs(q)
        if #reqs > 0 then
            for _, r in ipairs(reqs) do
                if r.kind == "extra" and not r.met then
                    local kLower = string.lower(tostring(r.key or ""))
                    local hLower = string.lower(tostring(r.headerTxt or ""))
                    local combined = kLower .. " " .. hLower
                    for _, z in ipairs(zones) do
                        local zLower = string.lower(tostring(z.name or ""))
                        if (#zLower > 0) and (string.find(zLower, kLower, 1, true) or string.find(kLower, zLower, 1, true) or string.find(hLower, zLower, 1, true)) then
                            return z.id, false
                        end
                    end
                    if #zones > 0 and (not isNonMobQuestText(combined)) and isMobQuestHintText(combined) then
                        return zones[1].id, false
                    end
                end
            end
        end
    end
    if Config.get("q_auto_periodic_mob") == true and type(QuestService) == "table" and type(QuestService.getNextPrioritizedTarget) == "function" then
        local pt = QuestService.getNextPrioritizedTarget()
        if type(pt) == "table" and pt.kind == "extra" and (pt.questType == "Daily" or pt.questType == "Weekly") and pt.eligible == true then
            local bestSafeId = nil
            for _, z in ipairs(zones) do
                if z.isEventZone ~= true and CombatService.isZoneSafe(z) == true then
                    if (not bestSafeId) or (tonumber(z.id) or 0) > bestSafeId then
                        bestSafeId = tonumber(z.id)
                    end
                end
            end
            if bestSafeId then
                return bestSafeId, true
            end
        end
    end
    return nil, false
end


local function isLocalInvisible()
    return State.isLocalInvisible()
end


local function isZoneSelectable(zone, readOnly)
    if CombatService.isZoneSafe(zone) then
        return true
    end
    return CombatService.isZoneSniperEligible(zone, readOnly)
end

function CombatService.hasActiveWork()
    if Config.get("cb_enabled") == true or Config.get("cb_hunt_index_enabled") == true or State.isDumbbellMobSync == true then
        return true
    end
    if Config.get("cb_auto_finish_safe_index") == true
        and Config.get("tr_enabled") == true
        and Config.get("cb_enabled") ~= true
        and Config.get("cb_hunt_index_enabled") ~= true
    then
        if select(1, v3State.resolveSafeAutoFinishIndex(nil, true)) ~= nil then
            return true
        end
    end
    local trMode = Config.get("tr_mode")
    if State.isRepQuestDetour == true
        or (Config.get("tr_enabled") == true
            and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
            and Config.get("cb_quest_override") == true)
    then
        local qZoneId = CombatService.getQuestMobZoneId()
        if qZoneId then
            local zones = Registry.getMonsterZones()
            for _, z in ipairs(zones) do
                if z.id == qZoneId and CombatService.isZoneSafe(z) then
                    return true
                end
            end
        end
    end
    return false
end


-- --- Zone Selection ---
local function isZoneSidestepped(zoneId, now)
    local exp = sidesteppedZones[zoneId]
    if not exp then
        return false
    end
    if now >= exp then
        sidesteppedZones[zoneId] = nil
        return false
    end
    return true
end

local function hasVisualWitness(originPos, radius)
    if originPos == nil then
        return false, nil
    end
    local r = tonumber(radius) or tonumber(Config.get("cb_stealth_witness_radius")) or 450
    if r <= 0 then
        return false, nil
    end
    local snap = v3State.tickSnapshot
    local cacheKey = nil
    if snap and snap.witnessCache then
        cacheKey = string.format("%.0f_%.0f_%.0f_%.0f", originPos.X, originPos.Y, originPos.Z, r)
        local cached = snap.witnessCache[cacheKey]
        if cached ~= nil then
            return cached.found, cached.plr
        end
    end
    local allowFriends = Config.get("surv_prox_farm_allow_friends") == true
    local allowSquad = Config.get("surv_prox_farm_allow_squad") == true
    local nearestPlr = nil
    local nearestDist = r
    local playerList = (snap and snap.players) or Players:GetPlayers()
    for _, plr in ipairs(playerList) do
        if plr ~= LocalPlayer
            and not (allowFriends and State.isFriendCached(plr, false))
            and not (allowSquad and KillLogService.isAllySquadMember(plr))
        then
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp and hrp.Parent then
                local dist = (hrp.Position - originPos).Magnitude
                if dist <= nearestDist then
                    nearestDist = dist
                    nearestPlr = plr
                end
            end
        end
    end
    local found = (nearestPlr ~= nil)
    if snap and snap.witnessCache and cacheKey then
        snap.witnessCache[cacheKey] = { found = found, plr = nearestPlr }
    end
    return found, nearestPlr
end


function CombatService.selectTargetZone(readOnly)
    local snap = v3State.tickSnapshot
    local zones = (snap and snap.zones) or Registry.getMonsterZones()
    if #zones == 0 then
        return nil, "no_zones"
    end

    local trMode = Config.get("tr_mode")
    if State.isRepQuestDetour == true
        or (Config.get("tr_enabled") == true
            and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
            and Config.get("cb_quest_override") == true)
    then
        local qZoneId, isPeriodicMob = CombatService.getQuestMobZoneId()
        if qZoneId then
            local qz = CombatModes.findZoneById(zones, qZoneId)
            if qz and CombatService.isZoneSafe(qz) then
                if State.isRepQuestDetour == true
                    or not (isPeriodicMob == true and Config.get("cb_zone_mode") == "Shard Blitz (All Safe)")
                then
                    return qz, "quest"
                end
            end
        end
    end

    if Config.get("cb_hunt_index_enabled") == true then
        return CombatModes.resolveHuntIndexTarget(zones, readOnly)
    elseif not readOnly then
        CombatModes.setActiveHuntZoneId(nil)
    end

    if Config.get("cb_auto_finish_safe_index") == true
        and Config.get("tr_enabled") == true
        and Config.get("cb_enabled") ~= true
    then
        local afZone, _, afEntry = v3State.resolveSafeAutoFinishIndex(zones, readOnly)
        if afZone ~= nil then
            if not readOnly then
                local afSets = Registry.getHuntIndexStatus()
                local afDone = 0
                for _, s in ipairs(afSets) do
                    if s.complete then
                        afDone = afDone + 1
                    end
                end
                CombatModes.updateHuntIndexSnapshot(afEntry, afDone, #afSets, "Auto-Finish Safe")
            end
            return afZone, "index_farm"
        elseif not readOnly and CombatModes.huntIndexState.status == "Auto-Finish Safe" then
            CombatModes.huntIndexState.status = "Idle"
        end
    end

    if Config.get("cb_zone_mode") == "Manual" then
        local manualId = tonumber(Config.get("cb_manual_zone")) or 1
        local mz = CombatModes.findZoneById(zones, manualId)
        if mz then
            return mz, "manual"
        end
        return zones[1], "manual_fallback"
    end

    if Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" then
        local now = os.clock()
        local minZone = math.max(1, tonumber(Config.get("cb_sweep_min_zone")) or 1)
        local safeZones = {}
        for i = #zones, 1, -1 do
            local z = zones[i]
            if z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and z.id >= minZone and (CombatService.isZoneSafe(z) or (Config.get("cb_blitz_sniper_weave") == true and CombatService.isZoneSniperEligible(z, readOnly))) and not isZoneSidestepped(z.id, now) then
                table.insert(safeZones, z)
            end
        end
        if #safeZones == 0 then
            if not readOnly then
                CombatBlitz.setLastBlitzPrunedCount(0)
            end
            return nil, "low_stats"
        end
        local prunedCount = 0
        safeZones, prunedCount = CombatBlitz.pruneBlitzSafeZones(safeZones)
        if not readOnly then
            CombatBlitz.setLastBlitzPrunedCount(prunedCount)
            v3State.lastBlitzSafeZones = safeZones
        end
        local hrp = State.getHRP()
        local currentZone = (currentZoneId ~= nil) and CombatModes.findZoneById(zones, currentZoneId) or nil
        if currentZone and (not CombatService.isZoneSafe(currentZone)) and CombatService.isZoneSniperEligible(currentZone, readOnly) then
            local curUnlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
            local curPp = (snap and snap.pp) or State.getStat("PP")
            local curSkillId, curMeta = CombatModes.findBestSniperSkill(currentZone, curUnlocked, curPp)
            if not v3State.isSniperSkillReady(curSkillId, curMeta, now) then
                local sniperExitOk = false
                if (now - (v3State.sniper.lastStrikeRetreatAt or 0)) >= 1.8 then
                    for _, z in ipairs(safeZones) do
                        if CombatService.isZoneSafe(z) and v3State.hasFreshLiveMobsInZone(z, now) then
                            sniperExitOk = true
                            break
                        end
                    end
                    local globalWakeReady = (now - (v3State.lastGlobalWakeAt or 0)) >= 0.85
                    if (not sniperExitOk) and v3State.sniper.phase == "CooldownPerch" and globalWakeReady and (canSwitchZone(now) or v3State.preWarpBypassSwitch == true) then
                        for _, z in ipairs(safeZones) do
                            if CombatService.isZoneSafe(z) and (not isZoneSidestepped(z.id, now)) then
                                local yEntry = CombatBlitz.zoneYield[z.id]
                                local samples = (yEntry and tonumber(yEntry.samples)) or 0
                                local respawnSec = v3State.getWakeRespawnSec(z.id)
                                local lastProbed = tonumber(v3State.lastWakeProbedAt[z.id]) or 0
                                local failedAt = tonumber(v3State.emptyWakeFailedAt[z.id]) or 0
                                local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                                local clearedAt = tonumber(CombatBlitz.blitzZoneClearedAt[z.id]) or 0
                                local normalCadence = math.max(respawnSec - 0.5, 6.3)
                                local wakeReady = emptyBackoffOk and (
                                    (samples < 3 and (lastProbed == 0 or (now - lastProbed) >= respawnSec))
                                    or ((lastProbed == 0 or (now - lastProbed) >= normalCadence)
                                        and ((clearedAt > 0 and (now - clearedAt) >= math.max(respawnSec - 0.6, 6.2))
                                            or clearedAt == 0))
                                )
                                if wakeReady then
                                    sniperExitOk = true
                                    break
                                end
                            end
                        end
                    end
                end
                if sniperExitOk then
                    currentZone = nil
                end
            end
        end
        if currentZone and (CombatService.isZoneSafe(currentZone) or (Config.get("cb_blitz_sniper_weave") == true and CombatService.isZoneSniperEligible(currentZone, readOnly))) and not isZoneSidestepped(currentZone.id, now) and CombatBlitz.blitzZoneClearedAt[currentZone.id] == nil and v3State.wakeProbeZoneId ~= currentZone.id then
            local curMobs = getActiveZoneLiveMonsters(currentZone)
            if #curMobs > 0 then
                local dp = v3State.dualPerch
                local neighborStillFresh = false
                if dp and dp.activeMidpoint and dp.pairKey and dp.zoneA and dp.zoneB then
                    local neighbor = (currentZone.id == dp.zoneA.id) and dp.zoneB
                        or ((currentZone.id == dp.zoneB.id) and dp.zoneA or nil)
                    if neighbor and v3State.hasFreshLiveMobsInZone(neighbor, now) then
                        neighborStillFresh = true
                    end
                end
                local preWarpTargetFound = false
                if (not neighborStillFresh) and v3State.areAllMobsSoftDead(curMobs, now) then
                    for _, z in ipairs(safeZones) do
                        local isSniperCand = (not CombatService.isZoneSafe(z)) and CombatService.isZoneSniperEligible(z, readOnly)
                        local candReady = true
                        if isSniperCand then
                            local sId, sMeta = CombatModes.findBestSniperSkill(z, (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}, (snap and snap.pp) or State.getStat("PP"))
                            candReady = (State.getHpPercent() >= 85) and v3State.isSniperSkillReady(sId, sMeta, now)
                        end
                        if candReady and z.id ~= currentZone.id and v3State.hasFreshLiveMobsInZone(z, now) then
                            preWarpTargetFound = true
                            break
                        end
                    end
                end
                if preWarpTargetFound then
                    if not readOnly then
                        v3State.preWarpBypassSwitch = true
                        v3State.preWarpHoldUntil[currentZone.id] = now + 0.85
                        v3State.emptyConfirmSinceAt = 0
                        CombatBlitz.blitzZoneClearedAt[currentZone.id] = now
                        CombatBlitz.blitzLastVisitedAt[currentZone.id] = now
                        if dp and dp.activeMidpoint and dp.zoneA and dp.zoneB then
                            v3State.preWarpHoldUntil[dp.zoneA.id] = now + 0.85
                            v3State.preWarpHoldUntil[dp.zoneB.id] = now + 0.85
                            CombatBlitz.blitzZoneClearedAt[dp.zoneA.id] = now
                            CombatBlitz.blitzZoneClearedAt[dp.zoneB.id] = now
                            CombatBlitz.blitzLastVisitedAt[dp.zoneA.id] = now
                            CombatBlitz.blitzLastVisitedAt[dp.zoneB.id] = now
                        end
                        local killsHere = (tonumber(State.mobKills) or 0) - CombatBlitz.blitzYieldState.startKills
                        v3State.stashOrRecordPreWarpYield(currentZone.id, killsHere, now, dp and dp.activeMidpoint == true, dp)
                        if v3State.dualWavePairKey and (v3State.dualWaveStartAt or 0) > 0 then
                            v3State.recordDualPerchWave(v3State.dualWavePairKey, v3State.dualWaveWasMidpoint == true, math.clamp(now - v3State.dualWaveStartAt, 0.1, 30.0), now)
                            v3State.dualWaveStartAt = 0
                            v3State.dualWavePairKey = nil
                            v3State.dualWaveWasMidpoint = false
                        end
                        resetZoneVisitState()
                        v3State.preWarpCount = (tonumber(v3State.preWarpCount) or 0) + 1
                    end
                else
                    if not isStreamingEnabled() and Config.get("cb_blitz_adaptive_yield") == true and canSwitchZone() then
                        local curYield = CombatBlitz.zoneYield[currentZone.id]
                        if curYield and (curYield.samples or 0) >= 2 and (curYield.emaShardsPerSec or 0) > 0 then
                            local bestInterrupt = nil
                            local curEma = curYield.emaShardsPerSec or 0
                            local bestInterruptEma = curEma * 1.75
                            for _, z in ipairs(safeZones) do
                                if z.id ~= currentZone.id and z.id >= currentZone.id then
                                    local zYield = CombatBlitz.zoneYield[z.id]
                                    if zYield and (zYield.samples or 0) >= 2
                                        and (zYield.emaShardsPerSec or 0) > (curEma * 1.75)
                                        and (zYield.emaShardsPerSec or 0) >= bestInterruptEma
                                    then
                                        if v3State.hasFreshLiveMobsInZone(z, now) then
                                            bestInterrupt = z
                                            bestInterruptEma = zYield.emaShardsPerSec
                                        end
                                    end
                                end
                            end
                            if bestInterrupt then
                                if not readOnly then
                                    v3State.emptyConfirmSinceAt = 0
                                end
                                return bestInterrupt, "shard_blitz"
                            end
                        end
                    end
                    if not readOnly then
                        v3State.emptyConfirmSinceAt = 0
                    end
                    return currentZone, "shard_blitz"
                end
            else
                if isStreamingEnabled() then
                    local distToCurrent = (hrp and hrp.Parent) and (hrp.Position - currentZone.position).Magnitude or math.huge
                    if distToCurrent > 140 and (now - CombatBlitz.getBlitzZoneEnteredAt()) < 3.0 then
                        return currentZone, "shard_blitz"
                    end
                    if zoneArrivedAt == 0 or (now - zoneArrivedAt) < getAdaptiveStreamGrace() then
                        return currentZone, "shard_blitz"
                    end
                end
                if v3State.emptyConfirmSinceAt == 0 then
                    if not readOnly then
                        v3State.emptyConfirmSinceAt = now
                    end
                    return currentZone, "shard_blitz"
                end
                if (now - v3State.emptyConfirmSinceAt) < getEffectiveEmptyConfirmSec(currentZone.id) then
                    return currentZone, "shard_blitz"
                end
                if not readOnly then
                    v3State.emptyConfirmSinceAt = 0
                    CombatBlitz.recordBlitzZoneYield(currentZoneId, now)
                    if v3State.dualPerch and v3State.dualPerch.activeMidpoint and v3State.dualPerch.zoneA and v3State.dualPerch.zoneB then
                        CombatBlitz.blitzZoneClearedAt[v3State.dualPerch.zoneA.id] = now
                        CombatBlitz.blitzZoneClearedAt[v3State.dualPerch.zoneB.id] = now
                        CombatBlitz.blitzLastVisitedAt[v3State.dualPerch.zoneA.id] = now
                        CombatBlitz.blitzLastVisitedAt[v3State.dualPerch.zoneB.id] = now
                    end
                    if v3State.dualWavePairKey and (v3State.dualWaveStartAt or 0) > 0 then
                        v3State.recordDualPerchWave(v3State.dualWavePairKey, v3State.dualWaveWasMidpoint == true, math.clamp(now - v3State.dualWaveStartAt, 0.1, 30.0), now)
                        v3State.dualWaveStartAt = 0
                        v3State.dualWavePairKey = nil
                        v3State.dualWaveWasMidpoint = false
                    end
                    resetZoneVisitState()
                    CombatBlitz.blitzZoneClearedAt[currentZoneId] = now
                    CombatBlitz.blitzLastVisitedAt[currentZoneId] = now
                end
            end
        end

        local adaptiveYield = (Config.get("cb_blitz_adaptive_yield") == true)
        local blitzUnlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
        local blitzPp = (snap and snap.pp) or State.getStat("PP")
        local bestHuntWeave = nil
        local bestLive = nil
        local bestLiveVisitedAt = math.huge
        for _, z in ipairs(safeZones) do
            local isSniperOnly = (not CombatService.isZoneSafe(z)) and CombatService.isZoneSniperEligible(z, readOnly)
            local sniperWeaveReady = true
            if isSniperOnly then
                local sSkillId, sMeta = CombatModes.findBestSniperSkill(z, blitzUnlocked, blitzPp)
                sniperWeaveReady = (State.getHpPercent() >= 85) and v3State.isSniperSkillReady(sSkillId, sMeta, now)
            end
            if sniperWeaveReady and (z.id ~= currentZoneId or #safeZones == 1) and v3State.hasFreshLiveMobsInZone(z, now) then
                if isSniperOnly and v3State.isHuntSetIncomplete(z.id) then
                    if (not bestHuntWeave) or (tonumber(z.id) or 0) > (tonumber(bestHuntWeave.id) or 0) then
                        bestHuntWeave = z
                    end
                end
                if not readOnly and CombatBlitz.blitzZoneClearedAt[z.id] then
                    local elapsed = now - CombatBlitz.blitzZoneClearedAt[z.id]
                    local contaminated = v3State.zoneContaminatedByDip[z.id] == true
                    v3State.zoneContaminatedByDip[z.id] = nil
                    if not contaminated and elapsed >= 3.0 and elapsed <= 14.5 then
                        local prev = tracker.waveRespawnIntervals[z.id]
                        tracker.waveRespawnIntervals[z.id] = prev and (prev * 0.7 + elapsed * 0.3) or elapsed
                    end
                    CombatBlitz.blitzZoneClearedAt[z.id] = nil
                    v3State.emptyWakeFailedAt[z.id] = nil
                end
                local better, ts = CombatBlitz.isBetterBlitzZone(z, bestLive, bestLiveVisitedAt, adaptiveYield)
                if better then
                    bestLiveVisitedAt = ts
                    bestLive = z
                end
            end
        end
        if bestHuntWeave then
            if not readOnly then
                v3State.wakeProbeZoneId = nil
                v3State.wakeProbeStartedAt = 0
            end
            return bestHuntWeave, "shard_blitz"
        end
        if bestLive then
            if not readOnly then
                if (bestLive.id == v3State.wakeProbeZoneId and (now - (v3State.wakeProbeStartedAt or 0)) <= 0.15)
                    or (v3State.wakeProbeZoneId == nil and v3State.zoneRespawnSec[bestLive.id] ~= nil)
                then
                    v3State.zoneRespawnSec[bestLive.id] = math.max(7.0, v3State.getWakeRespawnSec(bestLive.id) - 0.6)
                end
                v3State.wakeProbeZoneId = nil
                v3State.wakeProbeStartedAt = 0
            end
            return bestLive, "shard_blitz"
        end

        if v3State.wakeProbeZoneId ~= nil then
            if (now - (v3State.wakeProbeStartedAt or 0)) < 0.45 then
                local heldWake = CombatModes.findZoneById(safeZones, v3State.wakeProbeZoneId)
                if heldWake and CombatService.isZoneSafe(heldWake) then
                    if not readOnly then
                        v3State.clearDualPerchEmpty()
                    end
                    return heldWake, "shard_blitz_wake"
                end
            elseif not readOnly then
                local failedZid = v3State.wakeProbeZoneId
                v3State.emptyWakeFailedAt[failedZid] = now
                v3State.zoneRespawnSec[failedZid] = math.min(11.5, v3State.getWakeRespawnSec(failedZid) + 0.5)
                v3State.wakeProbeZoneId = nil
                v3State.wakeProbeStartedAt = 0
            end
        end

        local globalWakeReady = (now - (v3State.lastGlobalWakeAt or 0)) >= 0.85
        local bestDiscovery = nil
        local bestDiscoveryId = -1
        if globalWakeReady then
            for _, z in ipairs(safeZones) do
                if z and CombatService.isZoneSafe(z) then
                    local yEntry = CombatBlitz.zoneYield[z.id]
                    local samples = (yEntry and tonumber(yEntry.samples)) or 0
                    local respawnSec = v3State.getWakeRespawnSec(z.id)
                    local lastProbed = tonumber(v3State.lastWakeProbedAt[z.id]) or 0
                    local failedAt = tonumber(v3State.emptyWakeFailedAt[z.id]) or 0
                    local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                    if samples < 3 and emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= respawnSec) then
                        if (tonumber(z.id) or 0) > bestDiscoveryId then
                            bestDiscoveryId = tonumber(z.id) or 0
                            bestDiscovery = z
                        end
                    end
                end
            end
        end

        local bestReady = nil
        local bestReadyEma = -1
        local bestReadyId = -1
        if globalWakeReady and (not bestDiscovery) then
            for _, z in ipairs(safeZones) do
                if z and CombatService.isZoneSafe(z) then
                    local clearedAt = tonumber(CombatBlitz.blitzZoneClearedAt[z.id]) or 0
                    local respawnSec = v3State.getWakeRespawnSec(z.id)
                    local lastProbed = tonumber(v3State.lastWakeProbedAt[z.id]) or 0
                    local failedAt = tonumber(v3State.emptyWakeFailedAt[z.id]) or 0
                    local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                    local normalCadence = math.max(respawnSec - 0.5, 6.3)
                    local notTooSoon = emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= normalCadence)
                    local readyByClear = (clearedAt > 0 and (now - clearedAt) >= math.max(respawnSec - 0.6, 6.2))
                    local readyByProbe = (clearedAt == 0 and emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= normalCadence))
                    if notTooSoon and (readyByClear or readyByProbe) then
                        local yEntry = CombatBlitz.zoneYield[z.id]
                        local ema = (yEntry and (yEntry.samples or 0) > 0 and (yEntry.emaShardsPerSec or 0) > 0) and yEntry.emaShardsPerSec or 0
                        local zid = tonumber(z.id) or 0
                        if ema > bestReadyEma or (math.abs(ema - bestReadyEma) <= 1e-9 and zid > bestReadyId) then
                            bestReadyEma = ema
                            bestReadyId = zid
                            bestReady = z
                        end
                    end
                end
            end
        end

        local wakePick = bestDiscovery or bestReady
        if wakePick then
            if not readOnly and (canSwitchZone(now) or v3State.preWarpBypassSwitch == true) then
                v3State.wakeProbeZoneId = wakePick.id
                v3State.wakeProbeStartedAt = now
                v3State.lastWakeProbedAt[wakePick.id] = now
                v3State.lastGlobalWakeAt = now
                v3State.wakeProbeCount = (tonumber(v3State.wakeProbeCount) or 0) + 1
                v3State.clearDualPerchEmpty()
            end
            return wakePick, "shard_blitz_wake"
        end

        if Config.get("cb_blitz_autofill_lower") == true and minZone > 1 then
            for i = #zones, 1, -1 do
                local z = zones[i]
                if z.id < minZone and CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, now) and #getZoneLiveMonstersByRadius(z) > 0 then
                    return z, "shard_blitz_fill"
                end
            end
            if isStreamingEnabled() then
                local bestLower = nil
                local bestLowerId = -1
                local bestLowerVisitedAt = math.huge
                for i = #zones, 1, -1 do
                    local z = zones[i]
                    if z.id < minZone and CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, now) then
                        local zoneCd = tracker.respawnIntervals[z.id] or CombatBlitz.BLITZ_RESPAWN_COOLDOWN
                        local awayFromZone = hrp ~= nil and (hrp.Position - z.position).Magnitude > 140
                        local clearedAt = CombatBlitz.blitzZoneClearedAt[z.id]
                        if (z.id ~= currentZoneId or awayFromZone)
                            and (clearedAt == nil or (now - clearedAt) >= zoneCd)
                        then
                            local ts = CombatBlitz.blitzLastVisitedAt[z.id] or 0
                            if z.id > bestLowerId or (z.id == bestLowerId and ts < bestLowerVisitedAt) then
                                bestLowerId = z.id
                                bestLowerVisitedAt = ts
                                bestLower = z
                            end
                        end
                    end
                end
                if bestLower then
                    return bestLower, "shard_blitz_fill"
                end
            end
        end

        local bestAntSampled = nil
        local bestAntEma = -1
        local bestAntEmaId = -1
        local bestAntEmaTime = math.huge
        local bestAntUnsampled = nil
        local bestAntUnsampledId = -1
        local bestAntUnsampledTime = math.huge
        local bestTopSampled = nil
        local bestTopEma = -1
        local bestTopEmaId = -1
        local bestTopUnsampled = nil
        local bestTopUnsampledId = -1
        for i = 1, #safeZones do
            local z = safeZones[i]
            if z and CombatService.isZoneSafe(z) then
                local yEntry = CombatBlitz.zoneYield[z.id]
                local ema = (yEntry and (yEntry.samples or 0) > 0 and (yEntry.emaShardsPerSec or 0) > 0) and yEntry.emaShardsPerSec or 0
                local zid = tonumber(z.id) or 0
                if ema > 0 then
                    if ema > bestTopEma or (math.abs(ema - bestTopEma) <= 1e-9 and zid > bestTopEmaId) then
                        bestTopEma = ema
                        bestTopEmaId = zid
                        bestTopSampled = z
                    end
                elseif zid > bestTopUnsampledId then
                    bestTopUnsampledId = zid
                    bestTopUnsampled = z
                end
                local clearedAt = tonumber(CombatBlitz.blitzZoneClearedAt[z.id]) or 0
                local respawnSec = v3State.getWakeRespawnSec(z.id)
                local timeUntilSpawn = (clearedAt + respawnSec) - now
                if clearedAt > 0 and timeUntilSpawn >= -0.5 and timeUntilSpawn <= 2.5 then
                    if ema > 0 then
                        if ema > bestAntEma or (math.abs(ema - bestAntEma) <= 1e-9 and zid > bestAntEmaId) then
                            bestAntEma = ema
                            bestAntEmaId = zid
                            bestAntSampled = z
                            bestAntEmaTime = timeUntilSpawn
                        end
                    elseif zid > bestAntUnsampledId then
                        bestAntUnsampledId = zid
                        bestAntUnsampled = z
                        bestAntUnsampledTime = timeUntilSpawn
                    end
                end
            end
        end
        local bestAnticipated = bestAntSampled or bestAntUnsampled
        local bestAntTime = bestAntSampled and bestAntEmaTime or bestAntUnsampledTime
        local bestTop = bestTopSampled or bestTopUnsampled
        local idlePick = bestAnticipated or bestTop or safeZones[#safeZones]
        if idlePick
            and v3State.lastIdleAnticipateZoneId ~= nil
            and v3State.lastIdleAnticipateZoneId ~= idlePick.id
            and (now - (v3State.lastIdleAnticipateAt or 0)) < 2.0
        then
            local heldZone = CombatModes.findZoneById(safeZones, v3State.lastIdleAnticipateZoneId)
            if heldZone then
                local heldEntry = CombatBlitz.zoneYield[heldZone.id]
                local heldEma = (heldEntry and (heldEntry.samples or 0) > 0 and (heldEntry.emaShardsPerSec or 0) > 0) and heldEntry.emaShardsPerSec or 0
                local newStrictlyBetter = false
                if bestAnticipated ~= nil and bestAntTime <= 1.0 then
                    if bestAntSampled ~= nil and heldEma > 0 then
                        newStrictlyBetter = (bestAntEma > heldEma)
                    elseif bestAntSampled ~= nil and heldEma == 0 then
                        newStrictlyBetter = true
                    elseif bestAntSampled == nil and heldEma == 0 then
                        newStrictlyBetter = (bestAntUnsampledId > (tonumber(heldZone.id) or 0))
                    end
                end
                if not newStrictlyBetter then
                    idlePick = heldZone
                end
            end
        end
        if not readOnly then
            v3State.clearDualPerchEmpty()
            if idlePick and idlePick.id ~= v3State.lastIdleAnticipateZoneId then
                v3State.spawnAnticipationCount = (tonumber(v3State.spawnAnticipationCount) or 0) + 1
                v3State.lastIdleAnticipateZoneId = idlePick.id
                v3State.lastIdleAnticipateAt = now
            end
        end
        return idlePick, "shard_blitz_idle"
    end

    local nowAuto = os.clock()
    local best = nil
    for i = #zones, 1, -1 do
        local z = zones[i]
        if z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, nowAuto) then
            best = z
            break
        end
    end
    if not best then
        return nil, "low_stats"
    end
    return best, "auto_safe"
end

function CombatService.sidestepCurrentZone(durationSec)
    local dur = math.max(5, tonumber(durationSec) or 45)
    local now = os.clock()
    local hrp = State.getHRP()
    local myPos = (hrp and hrp.Parent) and hrp.Position or nil
    local zones = Registry.getMonsterZones()
    local zId = nil
    if currentZoneId ~= nil then
        local curZ = CombatModes.findZoneById(zones, currentZoneId)
        if myPos and curZ and curZ.position and (curZ.position - myPos).Magnitude <= 350 then
            zId = currentZoneId
        end
    end
    if zId == nil and myPos and type(zones) == "table" then
        local bestDist = 350
        for _, z in ipairs(zones) do
            if z and z.position and not isZoneSidestepped(z.id, now) then
                local d = (z.position - myPos).Magnitude
                if d <= bestDist then
                    bestDist = d
                    zId = z.id
                end
            end
        end
    end
    if zId == nil then
        return false
    end
    sidesteppedZones[zId] = now + dur
    local nextZone = CombatService.selectTargetZone(true)
    if nextZone and myPos and nextZone.position and (nextZone.position - myPos).Magnitude <= 350 then
        local farAlt = nil
        for i = #zones, 1, -1 do
            local cand = zones[i]
            if cand and cand.id ~= zId and cand.position
                and ((tonumber(zId) or 0) >= 100 or (cand.isEventZone ~= true and (tonumber(cand.id) or 0) < 100))
                and CombatService.isZoneSafe(cand)
                and not isZoneSidestepped(cand.id, now)
                and (cand.position - myPos).Magnitude > 350
            then
                farAlt = cand
                break
            end
        end
        if farAlt then
            nextZone = farAlt
        end
    end
    if nextZone and nextZone.id ~= zId then
        currentZoneId = nextZone.id
        activeMob = nil
        tracker.stallModel = nil
        v3State.wakeProbeZoneId = nil
        v3State.wakeProbeStartedAt = 0
        v3State.emptyConfirmSinceAt = 0
        v3State.clearDualPerchEmpty()
        CombatBlitz.resetBlitzYieldSnapshot()
        resetZoneVisitState()
        State.setCurrentZone(nextZone.label)
        if nextZone.position then
            local curBt = State.getStat("BT")
            local destCf
            if v3State.isSkySiegeZone(nextZone, curBt) and curBt < (tonumber(nextZone.fs) or 0) then
                destCf = CFrame.new(v3State.getSkySiegeOrbitPos(nextZone.position, now, v3State.skySiegeCooldownPerchAlt))
            else
                local hoverH = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
                destCf = CFrame.new(nextZone.position + Vector3.new(0, hoverH, 0))
            end
            if type(Movement.clampToWorldBounds) == "function" then
                destCf = Movement.clampToWorldBounds(destCf)
            end
            Movement.tpTo(destCf, { skyPlatform = true })
        end
        Watcher.recordAction("COMBAT", string.format("Sidestepped Zone %s (%ds) -> Zone %s", tostring(zId), dur, tostring(nextZone.id)))
        return true
    end
    sidesteppedZones[zId] = nil
    return false
end


local function positionNearTarget(pos, mob, stance, hazards, forceSkySiege, forceSkyPerch)
    local skySiege = (forceSkySiege == true) or (v3State.skySiegeActive == true)
    local mode = skySiege and "Hover Above" or (stance or tostring(Config.get("cb_position_mode") or "Auto Smart (Hover / FS Orbit)"))
    if mode == "Auto Smart (PP Hide / FS Orbit)" then
        mode = "Auto Smart (Hover / FS Orbit)"
    elseif mode == "Underground Hide" then
        mode = "Hover Above"
    end
    if DodgeService.isMobBlinking() then
        return true, nil
    end
    if (not skySiege) and v3State.closeInActive and mob and not (hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true) then
        mode = "FS Orbit (Close)"
    end
    local mobPos = (mob and mob.hrp and mob.hrp.Parent and mob.hrp.Position) or pos
    if (not skySiege) and mob ~= nil and mode == "FS Orbit (Close)" then
        local now = os.clock()
        local dt = math.min(0.5, math.max(0.01, now - lastOrbitAt))
        lastOrbitAt = now
        orbitPhase = orbitPhase + dt * 2.6
        local lookVec = (mob and mob.hrp and mob.hrp.Parent and mob.hrp.CFrame.LookVector) or Vector3.new(0, 0, -1)
        local flatLook = Vector3.new(lookVec.X, 0, lookVec.Z)
        local baseAngle = flatLook.Magnitude > 0.05 and math.atan2(-flatLook.Z, -flatLook.X) or orbitPhase
        local angle = baseAngle + math.sin(orbitPhase) * math.rad(60)
        local standPos = Vector3.new(mobPos.X + math.cos(angle) * 5.5, mobPos.Y + 0.5, mobPos.Z + math.sin(angle) * 5.5)
        local lookAt = Vector3.new(mobPos.X, standPos.Y, mobPos.Z)
        local cf = (lookAt - standPos).Magnitude > 0.05 and CFrame.lookAt(standPos, lookAt) or CFrame.new(standPos)
        Movement.setNoclip(false)
        return Movement.tpTo(cf, { skyPlatform = true }), cf
    elseif mode == "Bullet Kite (Far)" then
        local now = os.clock()
        local dt = math.min(0.5, math.max(0.01, now - lastOrbitAt))
        lastOrbitAt = now
        orbitPhase = orbitPhase + dt * 1.8
        local standPos = Vector3.new(mobPos.X + math.cos(orbitPhase) * 24, mobPos.Y + 4, mobPos.Z + math.sin(orbitPhase) * 24)
        local lookAt = Vector3.new(mobPos.X, standPos.Y, mobPos.Z)
        local cf = (lookAt - standPos).Magnitude > 0.05 and CFrame.lookAt(standPos, lookAt) or CFrame.new(standPos)
        Movement.setNoclip(false)
        return Movement.tpTo(cf, { skyPlatform = true }), cf
    elseif (not skySiege) and mob ~= nil and mode == "Melee Dip" then
        Movement.setNoclip(false)
        local standPos = mobPos + Vector3.new(0, 3, 4)
        local lookAt = Vector3.new(mobPos.X, standPos.Y, mobPos.Z)
        local cf = (lookAt - standPos).Magnitude > 0.05 and CFrame.lookAt(standPos, lookAt) or CFrame.new(standPos)
        return Movement.tpTo(cf, { skyPlatform = true }), cf
    end
    local height = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
    Movement.setNoclip(false)
    local standPos
    if skySiege then
        local orbitCenter = Vector3.new(pos.X, math.max(pos.Y, mobPos.Y), pos.Z)
        local overrideAlt = (forceSkyPerch == true) and v3State.skySiegeCooldownPerchAlt or nil
        standPos = v3State.getSkySiegeOrbitPos(orbitCenter, os.clock(), overrideAlt)
    else
        standPos = pos + Vector3.new(0, height, 0)
    end
    if (not skySiege) and hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true then
        local hazDir = CombatSkills.getNearestHazardDir(pos, hazards) or hazards.nearestVec
        if hazDir then
            local away = Vector3.new(-hazDir.X, 0, -hazDir.Z)
            if away.Magnitude > 0.05 then
                standPos = standPos + (away.Unit * 20)
            end
        end
    end
    local cf = CFrame.new(standPos)
    if type(Movement.clampToWorldBounds) == "function" then
        cf = Movement.clampToWorldBounds(cf)
    end
    return Movement.tpTo(cf, { skyPlatform = true }), cf
end


-- --- Telemetry ---
function CombatService.getStrategySummary()
    local unlocked = Registry.getUnlockedSkills() or {}
    local fs = tonumber(State.getStat("FS")) or 0
    local pp = tonumber(State.getStat("PP")) or 0
    local mode = tostring(Config.get("cb_skill_mode") or "Auto Smart")
    local priority = "Balanced"
    if mode ~= "Manual" then
        if pp >= fs * 2 then
            priority = "PP Priority"
        elseif fs >= pp * 2 then
            priority = "FS Priority"
        end
    end

    local targetZone = nil
    if Config.get("cb_hunt_index_enabled") == true and CombatModes.getActiveHuntZoneId() ~= nil then
        targetZone = CombatModes.findZoneById(Registry.getMonsterZones(), CombatModes.getActiveHuntZoneId())
    else
        targetZone = CombatService.selectTargetZone(true)
    end
    local posMode = CombatSkills.resolveEffectiveStance(targetZone, unlocked, mode == "Manual", fs, pp)
    local sphereHidden = targetZone ~= nil and CombatSkills.shouldSuppressSpherePunch(targetZone, unlocked, mode == "Manual", fs, pp)
    local stanceTag = (posMode == "FS Orbit (Close)") and "FS Orbit"
        or ((posMode == "Bullet Kite (Far)") and "Bullet Kite" or posMode)

    local shortNames = {
        SwordRain = "SwordRain",
        SlamHammer = "Slam",
        DragonBreath = "Dragon",
        QuickSlash = "Slash",
        PoisonBubble = "Poison",
        Hellfire = "Hellfire",
        SoulAttack = "Soul",
        SpherePunch = "Sphere",
        BulletPunch = "Bullet",
    }
    local activeNames = {}
    local checks = { "SwordRain", "SlamHammer", "DragonBreath", "QuickSlash", "PoisonBubble", "Hellfire", "SoulAttack", "SpherePunch", "BulletPunch" }
    for _, name in ipairs(checks) do
        if CombatSkills.isSkillAllowed(name, unlocked) then
            if name == "SpherePunch" and sphereHidden == true then
                table.insert(activeNames, "Sphere (Hidden)")
            else
                table.insert(activeNames, shortNames[name] or name)
            end
        end
    end
    if CombatSkills.isSkillAllowed("SpecialSkills", unlocked) then
        table.insert(activeNames, string.format("Special(%d)", #unlocked.SpecialSkills))
    end

    local skillList = #activeNames > 0 and table.concat(activeNames, ", ") or "Punch only (quest-locked)"
    local stealthState = (Config.get("cb_stealth_mode") == true) and "ON" or "OFF"
    local retreatTag = Config.get("cb_hp_retreat_enabled") == true
        and string.format("Retreat: %d%% -&gt; %d%%", tonumber(Config.get("cb_hp_retreat_pct")) or 25, tonumber(Config.get("cb_hp_return_pct")) or 95)
        or "Retreat: OFF"

    local tags = {}
    if Config.get("cb_predictive_combat") == true then
        table.insert(tags, "[Predictive]")
    end
    if Config.get("cb_glass_cannon_sniper") == true then
        table.insert(tags, "[Sniper]")
    end
    local tagSuffix = (#tags > 0) and (" " .. table.concat(tags, " ")) or ""
    local blocks = {}
    local engineLines = {
        '<font color="#94A3B8"><b>COMBAT ENGINE</b></font>' .. tagSuffix,
        string.format('<font color="#F5B82E"><b>%s | %s | %s</b></font>', mode, priority, stanceTag),
        string.format("Stealth: %s | %s", stealthState, retreatTag),
        string.format('<font color="#94A3B8">Skills: %s</font>', skillList),
    }
    if Config.get("cb_zone_mode") == "Auto Best Safe" and Config.get("cb_multi_zone_sweep") == true then
        local minZone = tonumber(Config.get("cb_sweep_min_zone")) or 1
        if minZone > 1 and targetZone and minZone >= targetZone.id then
            table.insert(
                engineLines,
                '<font color="#F59E0B">Sweep blocked: Min Zone (' .. tostring(minZone) .. ") &gt;= Primary Zone (" .. tostring(targetZone.id) .. ") - lower Sweep Min Zone to 1</font>"
            )
        end
    end
    table.insert(blocks, table.concat(engineLines, "\n"))

    if Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" then
        local blitzRows = CombatService.getBlitzYieldSummary()
        local pruneSuffix = (CombatBlitz.getLastBlitzPrunedCount() > 0) and string.format(" (%d pruned)", CombatBlitz.getLastBlitzPrunedCount()) or ""
        if #blitzRows > 0 then
            table.sort(blitzRows, function(a, b)
                if a.shardsPerHr ~= b.shardsPerHr then
                    return a.shardsPerHr > b.shardsPerHr
                end
                return a.zoneId > b.zoneId
            end)
            local blitzLines = { '<font color="#94A3B8"><b>BLITZ YIELD (SHARDS/HR)</b></font>' }
            local topParts = {}
            for i = 1, math.min(2, #blitzRows) do
                local row = blitzRows[i]
                table.insert(topParts, string.format("Z%s: %s/hr", tostring(row.zoneId), State.formatNumber(row.shardsPerHr)))
            end
            table.insert(blitzLines, '<font color="#38BDF8"><b>' .. table.concat(topParts, "  |  ") .. "</b></font>" .. (#blitzRows <= 2 and pruneSuffix or ""))
            if #blitzRows > 2 then
                local nextParts = {}
                for i = 3, math.min(4, #blitzRows) do
                    local row = blitzRows[i]
                    table.insert(nextParts, string.format("Z%s: %s/hr", tostring(row.zoneId), State.formatNumber(row.shardsPerHr)))
                end
                table.insert(blitzLines, '<font color="#CBD5E1">' .. table.concat(nextParts, "  |  ") .. pruneSuffix .. "</font>")
            end
            table.insert(blocks, table.concat(blitzLines, "\n"))
        elseif CombatBlitz.getLastBlitzPrunedCount() > 0 then
            table.insert(
                blocks,
                '<font color="#94A3B8"><b>BLITZ YIELD (SHARDS/HR)</b></font>\n'
                    .. string.format('<font color="#CBD5E1">%d low-yield zone(s) pruned</font>', CombatBlitz.getLastBlitzPrunedCount())
            )
        end
    end

    local function pctColor(p)
        if p >= 100 then
            return "#34D399"
        elseif p >= 80 then
            return "#F5B82E"
        end
        return "#F87171"
    end

    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        table.insert(blocks, '<font color="#94A3B8"><b>NEXT ZONE READINESS</b></font>\n<font color="#94A3B8">Monster Zones Loading...</font>')
    else
        local info = CombatService.getNextLockedZoneInfo()
        if not info then
            table.insert(blocks, '<font color="#94A3B8"><b>NEXT ZONE READINESS</b></font>\n<font color="#34D399"><b>ALL MONSTER ZONES SAFE!</b></font>')
        else
            local tankLine = (info.reqBT > 0)
                and string.format('Tank: <font color="%s"><b>%d%%</b></font> (BT %s/%s)', pctColor(info.tankPct), info.tankPct, State.formatNumber(info.bt), State.formatNumber(info.reqBT))
                or string.format('Tank: <font color="%s"><b>%d%%</b></font>', pctColor(info.tankPct), info.tankPct)
            local dpsLine = (info.dpsReq > 0)
                and string.format('DPS: <font color="%s"><b>%d%%</b></font> (%s %s/%s)', pctColor(info.dpsPct), info.dpsPct, tostring(info.dpsStat), State.formatNumber(info.dpsCur), State.formatNumber(info.dpsReq))
                or string.format('DPS: <font color="%s"><b>%d%%</b></font>', pctColor(info.dpsPct), info.dpsPct)
            local needText = "Almost Ready"
            if info.tankPct < 100 and info.dpsPct < 100 then
                needText = "BT + " .. tostring(info.dpsStat)
            elseif info.tankPct < 100 then
                needText = "BT"
            elseif info.dpsPct < 100 then
                needText = tostring(info.dpsStat)
            end
            local readyLines = {
                string.format('<font color="#94A3B8"><b>NEXT ZONE READINESS (ZONE %d)</b></font>', tonumber(info.zoneId) or 0),
                tankLine,
                dpsLine,
                string.format('<font color="#94A3B8">Need: %s</font>', needText),
            }
            table.insert(blocks, table.concat(readyLines, "\n"))
        end
    end

    return table.concat(blocks, "\n\n")
end


-- --- Main Step ---
local function pickBestSafeMob(mobs, hrp, nowPick, hazards, hasUnsafeNeighbor)
    local bestSafe = nil
    local bestSafeDist = math.huge
    local bestFallback = nil
    local bestFallbackDist = math.huge
    local bestSafeFresh = nil
    local bestSafeFreshDist = math.huge
    local bestFallbackFresh = nil
    local bestFallbackFreshDist = math.huge
    for _, m in ipairs(mobs) do
        if not (tracker.blacklistUntil[m.model] and nowPick < tracker.blacklistUntil[m.model]) then
            local d = hrp and (m.hrp.Position - hrp.Position).Magnitude or m.distToZone
            local isFresh = not CombatSkills.isMobSoftDead(m.model, nowPick)
            if d < bestFallbackDist then
                bestFallbackDist = d
                bestFallback = m
            end
            if isFresh and d < bestFallbackFreshDist then
                bestFallbackFreshDist = d
                bestFallbackFresh = m
            end
            if hasUnsafeNeighbor and hazards and m.hrp then
                local farFromHazard = true
                for _, hMobPos in ipairs(hazards.mobs) do
                    if (m.hrp.Position - hMobPos).Magnitude <= 32 then
                        farFromHazard = false
                        break
                    end
                end
                if farFromHazard then
                    if d < bestSafeDist then
                        bestSafeDist = d
                        bestSafe = m
                    end
                    if isFresh and d < bestSafeFreshDist then
                        bestSafeFreshDist = d
                        bestSafeFresh = m
                    end
                end
            end
        end
    end
    return bestSafeFresh or bestFallbackFresh or bestSafe or bestFallback
end

-- --- Sub-Module Context Binding ---
local subCtx = {
    v3State = v3State,
    tracker = tracker,
    zoneVisitState = zoneVisitState,
    skills = CombatSkills,
    blitz = CombatBlitz,
    modes = CombatModes,
    notify = function(title, msg, dur, icon)
        if type(notifier) == "function" then
            pcall(notifier, title, msg, dur, icon)
        end
    end,
    getCombatRetreating = function() return combatRetreating end,
    setCombatRetreating = function(v) combatRetreating = v == true end,
    getActiveMob = function() return activeMob end,
    setActiveMob = function(v) activeMob = v end,
    getCurrentZoneId = function() return currentZoneId end,
    setCurrentZoneId = function(v) currentZoneId = v end,
    getZoneArrivedAt = function() return zoneArrivedAt end,
    setZoneArrivedAt = function(v) zoneArrivedAt = tonumber(v) or 0 end,
    isStreamingEnabled = isStreamingEnabled,
    isZoneSidestepped = isZoneSidestepped,
    resetZoneVisitState = resetZoneVisitState,
    hasVisualWitness = hasVisualWitness,
    isLocalInvisible = isLocalInvisible,
    isZoneSelectable = isZoneSelectable,
    maintainCombatDumbbell = maintainCombatDumbbell,
    setConfigAndSync = setConfigAndSync,
    beginTickSnapshot = beginTickSnapshot,
    endTickSnapshot = endTickSnapshot,
    getActiveZoneLiveMonsters = getActiveZoneLiveMonsters,
    getZoneLiveMonstersByRadius = getZoneLiveMonstersByRadius,
    pickBestSafeMob = pickBestSafeMob,
    positionNearTarget = positionNearTarget,
    cleanupIfIdle = CombatService.cleanupIfIdle,
}
CombatSkills.bind(subCtx)
CombatBlitz.bind(subCtx)
CombatModes.bind(subCtx)

function CombatService.step()
    if not CombatService.hasActiveWork() then
        endTickSnapshot()
        CombatService.cleanupIfIdle()
        currentZoneId = nil
        sweepZoneId = nil
        for k in pairs(CombatBlitz.blitzZoneClearedAt) do CombatBlitz.blitzZoneClearedAt[k] = nil end
        for k in pairs(CombatBlitz.blitzLastVisitedAt) do CombatBlitz.blitzLastVisitedAt[k] = nil end
        CombatBlitz.setBlitzZoneEnteredAt(0)
        zoneArrivedAt = 0
        zoneClearedAt = {}
        weekendHuntDeferredLogged = false
        v3State.pendingPreWarpYield = nil
        v3State.preWarpBypassSwitch = false
        return false
    end

    local snap = beginTickSnapshot()
    local stepOk, stepRes = pcall(function()
    if v3State.remoteConn == nil then
        v3State.ensureRemoteEventBound()
    end
    v3State.flushPendingPreWarpYield(os.clock())

    if Config.get("tr_enabled") == true
        and Config.get("cb_enabled") ~= true
        and State.isDumbbellMobSync ~= true
    then
        local weekendActive = (type(TrainService.isWeekendX2PivotActive) == "function" and TrainService.isWeekendX2PivotActive()) == true
        if (not weekendActive) and Config.get("tr_weekend_x2_pivot") == true and type(Registry.getLiveEventsSnapshot) == "function" then
            local snap = Registry.getLiveEventsSnapshot()
            if snap and snap.weekendStatus == "Active (x2)" then
                weekendActive = true
            end
        end
        if weekendActive then
            if Config.get("cb_hunt_index_enabled") == true and not weekendHuntDeferredLogged then
                weekendHuntDeferredLogged = true
                Watcher.recordAction("INDEX", "Deferred Hunt Index: Weekend x2 Stats active (protecting training)")
            end
            CombatService.cleanupIfIdle()
            return false
        end
    end
    weekendHuntDeferredLogged = false

    if Config.get("cb_hp_retreat_enabled") == true then
        local hpPct = State.getHpPercent()
        local nowHp = os.clock()
        local retreatPct = tonumber(Config.get("cb_hp_retreat_pct")) or 25
        local returnPct = math.max(retreatPct + 10, tonumber(Config.get("cb_hp_return_pct")) or 95)
        if v3State.lastHpPct ~= nil and (nowHp - (v3State.lastHpAt or 0)) <= 2.0 and (v3State.lastHpPct - hpPct) >= 25 and hpPct <= math.max(retreatPct, 65) then
            v3State.burstShieldUntil = nowHp + 3.0
            if not combatRetreating then
                combatRetreating = true
                Watcher.recordAction("HP_RETREAT", string.format("Burst drop %.0f%% -> %.0f%% (SafeZone shield)", v3State.lastHpPct, hpPct))
            end
        end
        if v3State.lastHpPct == nil or hpPct > v3State.lastHpPct or (nowHp - (v3State.lastHpAt or 0)) > 2.0 then
            v3State.lastHpPct = hpPct
            v3State.lastHpAt = nowHp
        end
        if not combatRetreating and hpPct <= retreatPct then
            combatRetreating = true
            Watcher.recordAction("HP_RETREAT", string.format("Combat HP %.0f%% <= %d%%", hpPct, retreatPct))
        elseif combatRetreating and hpPct >= returnPct and nowHp >= (v3State.burstShieldUntil or 0) then
            combatRetreating = false
            TrainService.unequipTrainingLocks()
            Watcher.recordAction("HP_RETURN", string.format("Combat HP %.0f%% >= %d%%", hpPct, returnPct))
        end
        State.isCombatRetreating = combatRetreating
        if combatRetreating then
            CombatSkills.endSoulAttack()
            CombatSkills.endKillingIntent()
            Movement.setNoclip(false)
            State.isCombatEngaged = false
            State.combatStance = "Idle"
            activeMob = nil
            tracker.stallModel = nil
            zoneArrivedAt = 0
            CombatBlitz.resetBlitzYieldSnapshot()
            resetZoneVisitState()
            local retreatMode = tostring(Config.get("cb_hp_retreat_mode") or "Safe Train (No-Dmg)")
            local emergencyPct = (retreatPct >= 25)
                and math.clamp(math.min(retreatPct - 5, math.max(30, retreatPct - 15)), 20, 45)
                or math.max(15, retreatPct - 5)
            local safeTrainFloor = Movement.isInSafeZone() and math.min(returnPct - 5, emergencyPct + 10) or emergencyPct
            if retreatMode == "Safe Train (No-Dmg)" and hpPct > safeTrainFloor and nowHp >= (v3State.burstShieldUntil or 0) then
                local trained, label = TrainService.stepSafeHpRegenTrain()
                if trained then
                    State.setCombatTarget(string.format("HP Retreat: %s (%.0f%%/%d%%)", tostring(label or "Safe Train"), hpPct, returnPct))
                    return true
                end
            end
            if not Movement.isAtSkyPerch(80) then
                Movement.tpToSkyPerch({ emergency = true })
            end
            State.setCombatTarget((hpPct <= emergencyPct or nowHp < (v3State.burstShieldUntil or 0)) and "Emergency Sky Perch" or "Sky Perch Regen")
            State.setDoing(string.format("Combat: Sky Perch Regen (HP %.0f%%/%d%%)", hpPct, returnPct), "Combat")
            return true
        end
    else
        combatRetreating = false
        State.isCombatRetreating = false
        v3State.burstShieldUntil = 0
    end

    local zone, reason = CombatService.selectTargetZone()
    local bypassSwitch = (reason == "pre_warp") or (v3State.preWarpBypassSwitch == true)
    v3State.preWarpBypassSwitch = false
    if reason == "index_train_wait" and zone then
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        State.combatStance = "Idle"
        activeMob = nil
        tracker.stallModel = nil
        if currentZoneId ~= nil then
            tracker.lastDeathAt[currentZoneId] = nil
        end
        currentZoneId = nil
        sweepZoneId = nil
        CombatBlitz.setBlitzZoneEnteredAt(0)
        CombatBlitz.resetBlitzYieldSnapshot()
        resetZoneVisitState()
        local zName = tostring(zone.monsterName or zone.name or ("Zone " .. tostring(zone.id)))
        State.setCombatTarget("Training for " .. zName)
        State.setDoing("Hunt Index: Training for " .. zName .. " (Zone " .. tostring(zone.id) .. ")", "Train")
        if Config.get("tr_enabled") ~= true then
            setConfigAndSync("tr_enabled", true)
            Watcher.recordAction("INDEX", "Auto-enabled Auto-Train for Hunt Index wait")
        end
        TrainService.step()
        return true
    end

    if not zone then
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        State.combatStance = "Idle"
        activeMob = nil
        tracker.stallModel = nil
        if currentZoneId ~= nil then
            tracker.lastDeathAt[currentZoneId] = nil
        end
        currentZoneId = nil
        sweepZoneId = nil
        for k in pairs(CombatBlitz.blitzZoneClearedAt) do CombatBlitz.blitzZoneClearedAt[k] = nil end
        for k in pairs(CombatBlitz.blitzLastVisitedAt) do CombatBlitz.blitzLastVisitedAt[k] = nil end
        CombatBlitz.setBlitzZoneEnteredAt(0)
        zoneArrivedAt = 0
        zoneClearedAt = {}
        CombatBlitz.resetBlitzYieldSnapshot()
        resetZoneVisitState()
        State.setCombatTarget("None")
        if State.isDumbbellMobSync == true or (Config.get("tr_enabled") ~= true and TrainService.shouldCombatDumbbellFallback()) then
            TrainService.stepDumbbellFallback(false)
            return true
        end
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

    if reason == "shard_blitz_idle" and (State.isDumbbellMobSync == true or (Config.get("tr_enabled") ~= true and TrainService.shouldCombatDumbbellFallback())) then
        if currentZoneId ~= zone.id then
            local prevClearedAt = CombatBlitz.blitzZoneClearedAt[zone.id]
            markZoneSwitched(zone.id)
            if prevClearedAt ~= nil then
                CombatBlitz.blitzZoneClearedAt[zone.id] = prevClearedAt
            end
        end
        v3State.clearDualPerchEmpty()
        if Config.get("cb_stealth_mode") == true
            and Config.get("cb_stealth_witness_sidestep") == true
            and zone and zone.position
        then
            local witnessRadius = tonumber(Config.get("cb_stealth_witness_radius")) or 450
            if hasVisualWitness(zone.position, witnessRadius) and CombatService.sidestepCurrentZone(45) then
                CombatSkills.endSoulAttack()
                CombatSkills.endKillingIntent()
                activeMob = nil
                tracker.stallModel = nil
                return true
            end
        end
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        State.combatStance = "Idle"
        activeMob = nil
        tracker.stallModel = nil
        v3State.emptyConfirmSinceAt = 0
        zoneArrivedAt = 0
        CombatBlitz.resetBlitzYieldSnapshot()
        resetZoneVisitState()
        maintainCombatDumbbell()
        local nowIdle = os.clock()
        local nextSpawnIn = nil
        for _, kz in ipairs(v3State.lastBlitzSafeZones or {}) do
            if kz and kz.id then
                local clr = tonumber(CombatBlitz.blitzZoneClearedAt[kz.id]) or 0
                if clr > 0 then
                    local eta = (clr + v3State.getWakeRespawnSec(kz.id)) - nowIdle
                    if nextSpawnIn == nil or eta < nextSpawnIn then
                        nextSpawnIn = eta
                    end
                end
            end
        end
        local minBtHold = v3State.idleBtDipActive and 1.2 or 2.2
        local canDipBt = Config.get("cb_blitz_idle_bt_dip") == true
            and nextSpawnIn ~= nil
            and nextSpawnIn >= minBtHold
            and State.getHpPercent() >= 95
            and (not State.isEvading)
            and (not State.isUltraInstinctDodging)
            and (Config.get("tr_enabled") == true or State.isDumbbellMobSync == true)
        local btSpot = canDipBt and v3State.resolveBestZeroDmgBtSpot() or nil
        if btSpot and v3State.isBtSpotSafeFromPlayers(btSpot.pos) then
            if not v3State.idleBtDipActive then
                v3State.idleBtDipActive = true
                v3State.idleBtDipStartedAt = nowIdle
                v3State.idleBtDipCount = (tonumber(v3State.idleBtDipCount) or 0) + 1
            end
            for _, kz in ipairs(v3State.lastBlitzSafeZones or {}) do
                if kz and kz.id then
                    v3State.zoneContaminatedByDip[kz.id] = true
                end
            end
            v3State.idleBtAreaLabel = btSpot.label
            v3State.skySiegeActive = false
            v3State.skySiegeZoneId = nil
            Movement.tpTo(btSpot.cframe, { skyPlatform = false })
            State.setCurrentZone(btSpot.label)
            State.setCombatTarget("Idle BT+FS Dip")
            State.setDoing("Blitz Idle BT+FS: " .. tostring(btSpot.label), "Combat")
            return true
        end
        v3State.exitIdleBtDip(nowIdle)
        local waitStance = CombatSkills.resolveEffectiveStance(zone, (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}, Config.get("cb_skill_mode") == "Manual", (snap and snap.fs) or State.getStat("FS"), (snap and snap.pp) or State.getStat("PP"))
        local idleBt = tonumber(State.getStat("BT")) or 0
        if v3State.isSkySiegeZone(zone, idleBt) then
            v3State.skySiegeActive = true
            v3State.skySiegeZoneId = zone.id
            local idlePerchAlt = (idleBt < (tonumber(zone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil
            Movement.tpTo(CFrame.new(v3State.getSkySiegeOrbitPos(zone.position, nowIdle, idlePerchAlt)), { skyPlatform = true })
        else
            v3State.skySiegeActive = false
            v3State.skySiegeZoneId = nil
            positionNearTarget(zone.position, nil, waitStance, CombatSkills.getUnsafeNeighborHazards(zone))
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Blitz Wait (Dumbbell FS)")
        State.setDoing("Combat: Blitz Wait in " .. zone.label, "Combat")
        return true
    end

    local mobs = nil
    local primaryMobs = nil
    local isBlitzMode = (reason == "shard_blitz" or reason == "shard_blitz_fill" or reason == "shard_blitz_idle" or reason == "shard_blitz_wake")
    if isBlitzMode then
        sweepZoneId = nil
        if currentZoneId ~= nil and currentZoneId ~= zone.id then
            if bypassSwitch or canSwitchZone() then
                markZoneSwitched(zone.id)
            else
                local zones = (snap and snap.zones) or Registry.getMonsterZones()
                local heldZone = CombatModes.findZoneById(zones, currentZoneId)
                if heldZone then
                    zone = heldZone
                end
            end
        end
    elseif Config.get("cb_multi_zone_sweep") == true and reason ~= "quest" and reason ~= "index_farm" then
        local zones = (snap and snap.zones) or Registry.getMonsterZones()
        primaryMobs = getFilteredLiveMonsters(zone.id)
        if #primaryMobs > 0 then
            if sweepZoneId ~= nil then
                if canSwitchZone() then
                    sweepZoneId = nil
                    markZoneSwitched(zone.id)
                    mobs = primaryMobs
                else
                    local heldZone = CombatModes.findZoneById(zones, sweepZoneId)
                    if heldZone then
                        zone = heldZone
                    end
                end
            end
        else
            local minZone = math.max(1, tonumber(Config.get("cb_sweep_min_zone")) or 1)
            local keepSweep = false
            if sweepZoneId ~= nil then
                local sweepMobs = getFilteredLiveMonsters(sweepZoneId)
                if #sweepMobs > 0 then
                    local sz = CombatModes.findZoneById(zones, sweepZoneId)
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
                    if z.id < zone.id and z.id >= minZone and CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, os.clock()) then
                        local zm = getFilteredLiveMonsters(z.id)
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
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        activeMob = nil
        v3State.closeInActive = false
        local dpCur = v3State.dualPerch
        if dpCur and dpCur.zoneA and dpCur.zoneB and zone.id ~= dpCur.zoneA.id and zone.id ~= dpCur.zoneB.id then
            v3State.clearDualPerchEmpty()
            dpCur.activeMidpoint = false
        end
    end
    if currentZoneId ~= zone.id then
        CombatBlitz.setBlitzZoneEnteredAt(os.clock())
        v3State.emptyConfirmSinceAt = 0
        zoneArrivedAt = 0
        CombatBlitz.resetBlitzYieldSnapshot()
        zoneVisitState.zoneId = zone.id
        zoneVisitState.startKills = tonumber(State.mobKills) or 0
    end
    currentZoneId = zone.id

    if Config.get("cb_stealth_mode") == true
        and Config.get("cb_stealth_witness_sidestep") == true
        and zone and zone.position
    then
        local witnessRadius = tonumber(Config.get("cb_stealth_witness_radius")) or 450
        local witnessed = hasVisualWitness(zone.position, witnessRadius)
        if witnessed and CombatService.sidestepCurrentZone(45) then
            CombatSkills.endSoulAttack()
            CombatSkills.endKillingIntent()
            activeMob = nil
            tracker.stallModel = nil
            return true
        end
    end

    local hazards = CombatSkills.getUnsafeNeighborHazards(zone)
    local isSniperZone = (not CombatService.isZoneSafe(zone)) and CombatService.isZoneSniperEligible(zone, false)
    if isSniperZone then
        local sUnlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
        local sPp = (snap and snap.pp) or State.getStat("PP")
        local sniperSkillId, sniperMeta = CombatModes.findBestSniperSkill(zone, sUnlocked, sPp)
        if sniperSkillId and sniperMeta then
            local sLiveMobs = mobs or getActiveZoneLiveMonsters(zone)
            return CombatModes.stepGlassCannonSniper(zone, sniperSkillId, sniperMeta, sLiveMobs, hazards)
        end
    else
        v3State.sniper.activeZoneId = nil
        v3State.sniper.phase = "Idle"
        v3State.sniper.skillId = nil
    end
    local hasUnsafeNeighbor = hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
    local zoneBtGate = (zone.bt > 0) and zone.bt or zone.tp
    v3State.skySiegeActive = v3State.isSkySiegeZone(zone, State.getStat("BT"))
    v3State.skySiegeZoneId = v3State.skySiegeActive and zone.id or nil
    local allowCloseIn = (not hasUnsafeNeighbor) and (not v3State.skySiegeActive) and (zoneBtGate <= 0 or State.getStat("BT") >= zoneBtGate * 5)

    if activeMob then
        local nowStall = os.clock()
        if (not activeMob.model) or (not activeMob.model.Parent)
            or (not activeMob.humanoid) or (not activeMob.hrp) or (not activeMob.hrp.Parent)
            or activeMob.humanoid.Health <= 0
        then
            local isDead = activeMob.humanoid and (
                activeMob.humanoid.Health <= 0
                or activeMob.humanoid:GetState() == Enum.HumanoidStateType.Dead
            )
            if isDead and activeMob.model and not v3State.countedDeaths[activeMob.model] then
                v3State.countedDeaths[activeMob.model] = true
                State.recordKill()
                Watcher.recordAction("KILL", "Defeated " .. tostring(activeMob.displayName))
            end
            CombatSkills.endSoulAttack()
            activeMob = nil
            tracker.stallModel = nil
            v3State.closeInActive = false
            v3State.hazardStallSinceAt = 0
        else
            local curHp = activeMob.humanoid.Health
            local myChar = State.getCharacter()
            if myChar and myChar:FindFirstChildOfClass("ForceField") then
                tracker.stallLastDmgAt = nowStall
                v3State.closeInActive = false
            elseif tracker.stallModel ~= activeMob.model then
                tracker.stallModel = activeMob.model
                tracker.stallLastHp = curHp
                tracker.stallLastDmgAt = nowStall
                v3State.closeInActive = false
                v3State.hazardStallSinceAt = 0
            elseif curHp < ((tracker.stallLastHp or curHp) - 0.5) then
                tracker.stallLastHp = curHp
                tracker.stallLastDmgAt = nowStall
                v3State.closeInActive = false
                v3State.hazardStallSinceAt = 0
            elseif (nowStall - tracker.stallLastDmgAt) >= STALL_WATCHDOG_SEC then
                tracker.blacklistUntil[activeMob.model] = nowStall + STALL_BLACKLIST_SEC
                Watcher.recordAction("COMBAT", "Stall watchdog blacklisted " .. tostring(activeMob.displayName) .. " (10s)")
                CombatSkills.endSoulAttack()
                activeMob = nil
                tracker.stallModel = nil
                v3State.closeInActive = false
                v3State.hazardStallSinceAt = 0
            elseif (nowStall - tracker.stallLastDmgAt) >= STALL_CLOSEIN_SEC then
                v3State.closeInActive = allowCloseIn
            end
        end
    end

    if not activeMob then
        mobs = mobs or getActiveZoneLiveMonsters(zone)
        activeMob = pickBestSafeMob(mobs, State.getHRP(), os.clock(), hazards, hasUnsafeNeighbor)
    end

    local unlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
    local isManual = Config.get("cb_skill_mode") == "Manual"
    local fs = (snap and snap.fs) or State.getStat("FS")
    local bt = (snap and snap.bt) or State.getStat("BT")
    local pp = (snap and snap.pp) or State.getStat("PP")
    local stance = CombatSkills.resolveEffectiveStance(zone, unlocked, isManual, fs, pp)

    if not activeMob then
        local holdSkyPerch = v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0))
        CombatSkills.endSoulAttack()
        CombatSkills.endKillingIntent()
        State.isCombatEngaged = false
        State.combatStance = "Idle"
        if reason == "shard_blitz_wake" then
            v3State.exitIdleBtDip(os.clock())
            v3State.clearDualPerchEmpty()
            v3State.emptyConfirmSinceAt = 0
            zoneArrivedAt = 0
            maintainCombatDumbbell()
            local wakeCf
            if v3State.isSkySiegeZone(zone, bt) then
                local wakePerchAlt = (bt < (tonumber(zone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil
                wakeCf = CFrame.new(v3State.getSkySiegeOrbitPos(zone.position, os.clock(), wakePerchAlt))
            else
                local wakeHover = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
                local wakeStandPos = zone.position + Vector3.new(0, wakeHover, 0)
                local hz = CombatSkills.getUnsafeNeighborHazards(zone)
                if hz and hz.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true then
                    local hazDir = CombatSkills.getNearestHazardDir(zone.position, hz) or hz.nearestVec
                    if hazDir then
                        local away = Vector3.new(-hazDir.X, 0, -hazDir.Z)
                        if away.Magnitude > 0.05 then
                            wakeStandPos = wakeStandPos + (away.Unit * 20)
                        end
                    end
                end
                wakeCf = CFrame.new(wakeStandPos)
            end
            if type(Movement.clampToWorldBounds) == "function" then
                wakeCf = Movement.clampToWorldBounds(wakeCf)
            end
            Movement.tpTo(wakeCf, { skyPlatform = true })
            State.setCurrentZone(zone.label)
            State.setCombatTarget("Blitz Wake")
            State.setDoing("Blitz Wake: " .. zone.label, "Combat")
            return true
        end
        local now = os.clock()
        local hrp = State.getHRP()
        local distToZone = hrp and (hrp.Position - zone.position).Magnitude or math.huge
        local respawnCd = tracker.respawnIntervals[zone.id] or CombatBlitz.BLITZ_RESPAWN_COOLDOWN
        if zoneClearedAt[zone.id] ~= nil and (now - zoneClearedAt[zone.id]) >= respawnCd then
            zoneClearedAt[zone.id] = nil
        end
        if isBlitzMode and (reason == "shard_blitz" or reason == "shard_blitz_fill") and CombatBlitz.blitzZoneClearedAt[zone.id] ~= nil then
            if (now - CombatBlitz.blitzZoneClearedAt[zone.id]) >= respawnCd then
                CombatBlitz.blitzZoneClearedAt[zone.id] = nil
                v3State.emptyWakeFailedAt[zone.id] = nil
                zoneClearedAt[zone.id] = nil
            end
        end
        local isZoneConfirmedCooling = (zoneClearedAt[zone.id] ~= nil) and ((now - zoneClearedAt[zone.id]) < respawnCd)
        if reason ~= "shard_blitz_idle" and not isZoneConfirmedCooling then
            maintainCombatDumbbell()
            if (isStreamingEnabled() or not isBlitzMode) and distToZone > 140 then
                positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                v3State.emptyConfirmSinceAt = 0
                zoneArrivedAt = 0
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Streaming " .. tostring(zone.name))
                State.setDoing("Combat: Probing " .. zone.label, "Combat")
                return true
            end
            if zoneArrivedAt == 0 then
                zoneArrivedAt = now
                CombatBlitz.snapshotBlitzZoneArrival(zone.id, now)
            end
            if isStreamingEnabled() then
                local streamGrace = getAdaptiveStreamGrace()
                if (now - zoneArrivedAt) < streamGrace then
                    positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                    v3State.emptyConfirmSinceAt = 0
                    State.setCurrentZone(zone.label)
                    State.setCombatTarget("Streaming " .. tostring(zone.name))
                    State.setDoing("Combat: Probing " .. zone.label, "Combat")
                    return true
                end
            end
            if v3State.emptyConfirmSinceAt == 0 then
                v3State.emptyConfirmSinceAt = now
                positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Confirming clear")
                State.setDoing("Combat: Confirming " .. zone.label, "Combat")
                return true
            end
            if (now - v3State.emptyConfirmSinceAt) < getEffectiveEmptyConfirmSec(zone.id) then
                positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Confirming clear")
                State.setDoing("Combat: Confirming " .. zone.label, "Combat")
                return true
            end
            zoneClearedAt[zone.id] = now
            if isBlitzMode then
                CombatBlitz.recordBlitzZoneYield(zone.id, now)
                CombatBlitz.blitzZoneClearedAt[zone.id] = now
                CombatBlitz.blitzLastVisitedAt[zone.id] = now
                v3State.zoneWasEmptyAt[zone.id] = now
                if v3State.dualWavePairKey and (v3State.dualWaveStartAt or 0) > 0 then
                    v3State.recordDualPerchWave(v3State.dualWavePairKey, v3State.dualWaveWasMidpoint == true, math.clamp(now - v3State.dualWaveStartAt, 0.1, 30.0), now)
                    v3State.dualWaveStartAt = 0
                    v3State.dualWavePairKey = nil
                    v3State.dualWaveWasMidpoint = false
                    if v3State.dualPerch then
                        v3State.dualPerch.waveStartAt = 0
                    end
                elseif v3State.dualPerch and v3State.dualPerch.pairKey and (v3State.dualPerch.waveStartAt or 0) > 0 then
                    v3State.recordDualPerchWave(v3State.dualPerch.pairKey, v3State.dualPerch.waveWasMidpoint == true, math.clamp(now - v3State.dualPerch.waveStartAt, 0.1, 30.0), now)
                    v3State.dualPerch.waveStartAt = 0
                end
                if v3State.dualPerch and v3State.dualPerch.activeMidpoint and v3State.dualPerch.zoneA and v3State.dualPerch.zoneB then
                    CombatBlitz.blitzZoneClearedAt[v3State.dualPerch.zoneA.id] = now
                    CombatBlitz.blitzZoneClearedAt[v3State.dualPerch.zoneB.id] = now
                    CombatBlitz.blitzLastVisitedAt[v3State.dualPerch.zoneA.id] = now
                    CombatBlitz.blitzLastVisitedAt[v3State.dualPerch.zoneB.id] = now
                end
            end
            resetZoneVisitState()
            v3State.emptyConfirmSinceAt = 0
            zoneArrivedAt = 0
            if isBlitzMode then
                return true
            end
            isZoneConfirmedCooling = true
        end
        if reason == "shard_blitz_idle" or isZoneConfirmedCooling then
            v3State.clearDualPerchEmpty()
            if State.isDumbbellMobSync == true or (Config.get("tr_enabled") ~= true and TrainService.shouldCombatDumbbellFallback()) then
                Movement.setNoclip(false)
                zoneArrivedAt = 0
                if isBlitzMode or (not isStreamingEnabled()) then
                    maintainCombatDumbbell()
                    positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                    State.setCurrentZone(zone.label)
                    State.setCombatTarget("Respawning (Dumbbell FS)")
                    State.setDoing("Combat: Waiting in " .. zone.label, "Combat")
                    return true
                end
                State.setCombatTarget("Respawning (Dumbbell FS)")
                TrainService.stepDumbbellFallback(false)
                return true
            end
            if Config.get("cb_train_during_respawn") == true and Config.get("tr_enabled") == true then
                if isBlitzMode and reason == "shard_blitz_idle" and Config.get("cb_blitz_idle_bt_dip") ~= true then
                    local idleStat = select(1, TrainService.resolveTargetStat())
                    if idleStat == "FS" and TrainService.hasUnlockedDumbbell() then
                        Movement.setNoclip(false)
                        zoneArrivedAt = 0
                        maintainCombatDumbbell()
                        positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
                        State.setCurrentZone(zone.label)
                        State.setCombatTarget("Respawning (Dumbbell FS)")
                        State.setDoing("Blitz Idle: Dumbbell FS (" .. zone.label .. ")", "Combat")
                        return true
                    end
                else
                    Movement.setNoclip(false)
                    zoneArrivedAt = 0
                    State.setCombatTarget("Respawning (Training)")
                    TrainService.step()
                    return true
                end
            end
        end
        maintainCombatDumbbell()
        positionNearTarget(zone.position, nil, stance, hazards, nil, holdSkyPerch)
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Waiting for respawn")
        State.setDoing((reason == "shard_blitz_idle" and "Blitz Pre-Pos: " or "Combat: Waiting in ") .. zone.label, "Combat")
        return true
    end

    zoneClearedAt[zone.id] = nil
    if CombatBlitz.blitzZoneClearedAt[zone.id] or v3State.zoneWasEmptyAt[zone.id] then
        local emptyAt = v3State.zoneWasEmptyAt[zone.id] or CombatBlitz.blitzZoneClearedAt[zone.id]
        local elapsed = os.clock() - emptyAt
        local contaminated = v3State.zoneContaminatedByDip[zone.id] == true
        v3State.zoneContaminatedByDip[zone.id] = nil
        if (not contaminated) and elapsed >= 3.0 and elapsed <= 14.5 then
            local prev = tracker.waveRespawnIntervals[zone.id]
            tracker.waveRespawnIntervals[zone.id] = prev and (prev * 0.7 + elapsed * 0.3) or elapsed
            local prevResp = v3State.zoneRespawnSec[zone.id] or 10.0
            v3State.zoneRespawnSec[zone.id] = math.clamp(prevResp * 0.75 + elapsed * 0.25, 6.0, 11.5)
        end
        v3State.zoneWasEmptyAt[zone.id] = nil
    end
    v3State.exitIdleBtDip(os.clock())
    CombatBlitz.blitzZoneClearedAt[zone.id] = nil
    v3State.emptyWakeFailedAt[zone.id] = nil
    if zoneVisitState.zoneId ~= zone.id then
        zoneVisitState.zoneId = zone.id
        zoneVisitState.startKills = tonumber(State.mobKills) or 0
    end
    if zoneArrivedAt == 0 then
        CombatBlitz.snapshotBlitzZoneArrival(zone.id, os.clock())
    end
    zoneArrivedAt = os.clock()
    v3State.emptyConfirmSinceAt = 0

    State.isCombatEngaged = true
    State.combatStance = stance
    v3State.lastIdleAnticipateZoneId = nil
    v3State.wakeProbeZoneId = nil
    v3State.wakeProbeStartedAt = 0
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    maintainCombatDumbbell()

    local liveMobs = mobs or getActiveZoneLiveMonsters(zone)
    if #liveMobs > (tracker.zoneWaveSize[zone.id] or 0) then
        tracker.zoneWaveSize[zone.id] = #liveMobs
    end
    local primaryZone = zone
    local activeDualPair = isBlitzMode and reason == "shard_blitz"
        and CombatBlitz.resolveDualPerchCandidate(v3State.lastBlitzSafeZones, primaryZone, unlocked, isManual, fs, pp)
        or nil
    local useMidpointPerch = false
    if activeDualPair then
        local dp = v3State.dualPerch
        local nowDp = os.clock()
        if dp.pairKey ~= activeDualPair.pairKey then
            dp.pairKey = activeDualPair.pairKey
            dp.zoneA = activeDualPair.zoneA
            dp.zoneB = activeDualPair.zoneB
            dp.midpoint = activeDualPair.midpoint
            dp.emptySinceA = 0
            dp.emptySinceB = 0
        else
            dp.midpoint = activeDualPair.midpoint
        end
        local mobsA = getZoneLiveMonstersByRadius(activeDualPair.zoneA)
        local mobsB = getZoneLiveMonstersByRadius(activeDualPair.zoneB)
        local timeoutA = math.max(tonumber(v3State.zoneRespawnSec[activeDualPair.zoneA.id]) or 10.5, 12.0) + 4.0
        local timeoutB = math.max(tonumber(v3State.zoneRespawnSec[activeDualPair.zoneB.id]) or 10.5, 12.0) + 4.0
        if type(dp.unsupportedStrikes) ~= "table" then
            dp.unsupportedStrikes = {}
        end
        if #mobsA > 0 and #mobsB > 0 then
            dp.emptySinceA = 0
            dp.emptySinceB = 0
            dp.unsupportedStrikes[activeDualPair.pairKey] = 0
        elseif dp.activeMidpoint == true then
            if #mobsA == 0 and #mobsB > 0 then
                if dp.emptySinceA == 0 then
                    dp.emptySinceA = nowDp
                elseif (nowDp - dp.emptySinceA) > timeoutA then
                    local strikes = (tonumber(dp.unsupportedStrikes[activeDualPair.pairKey]) or 0) + 1
                    dp.unsupportedStrikes[activeDualPair.pairKey] = strikes
                    dp.emptySinceA = 0
                    dp.emptySinceB = 0
                    if strikes >= 3 then
                        dp.unsupported[activeDualPair.pairKey] = true
                        dp.pairKey = nil
                        Watcher.recordAction("BLITZ", "Dual-perch fallback: " .. activeDualPair.pairKey .. " (3/3 timeouts at midpoint)")
                        activeDualPair = nil
                    else
                        Watcher.recordAction("BLITZ", string.format("Dual-perch strike %d/3: %s", strikes, activeDualPair.pairKey))
                    end
                end
            else
                dp.emptySinceA = 0
            end
            if activeDualPair then
                if #mobsB == 0 and #mobsA > 0 then
                    if dp.emptySinceB == 0 then
                        dp.emptySinceB = nowDp
                    elseif (nowDp - dp.emptySinceB) > timeoutB then
                        local strikes = (tonumber(dp.unsupportedStrikes[activeDualPair.pairKey]) or 0) + 1
                        dp.unsupportedStrikes[activeDualPair.pairKey] = strikes
                        dp.emptySinceA = 0
                        dp.emptySinceB = 0
                        if strikes >= 3 then
                            dp.unsupported[activeDualPair.pairKey] = true
                            dp.pairKey = nil
                            Watcher.recordAction("BLITZ", "Dual-perch fallback: " .. activeDualPair.pairKey .. " (3/3 timeouts at midpoint)")
                            activeDualPair = nil
                        else
                            Watcher.recordAction("BLITZ", string.format("Dual-perch strike %d/3: %s", strikes, activeDualPair.pairKey))
                        end
                    end
                else
                    dp.emptySinceB = 0
                end
            end
        else
            dp.emptySinceA = 0
            dp.emptySinceB = 0
        end
        if activeDualPair then
            local neighborZone = (primaryZone.id == activeDualPair.zoneA.id) and activeDualPair.zoneB or activeDualPair.zoneA
            local neighborMobs = (primaryZone.id == activeDualPair.zoneA.id) and mobsB or mobsA
            local merged = {}
            local seen = {}
            for _, m in ipairs(liveMobs) do
                if m and m.model and not seen[m.model] then
                    seen[m.model] = true
                    table.insert(merged, m)
                end
            end
            for _, m in ipairs(neighborMobs) do
                if m and m.model and not seen[m.model] then
                    seen[m.model] = true
                    table.insert(merged, m)
                end
            end
            liveMobs = merged
            local pickedMerged = pickBestSafeMob(liveMobs, State.getHRP(), os.clock(), hazards, hasUnsafeNeighbor)
            if pickedMerged then
                activeMob = pickedMerged
            end
            if activeMob and activeMob.zoneId == neighborZone.id then
                zone = neighborZone
                hazards = CombatSkills.getUnsafeNeighborHazards(zone)
                hasUnsafeNeighbor = hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
                v3State.skySiegeActive = v3State.isSkySiegeZone(zone, bt)
                v3State.skySiegeZoneId = v3State.skySiegeActive and zone.id or nil
                stance = CombatSkills.resolveEffectiveStance(zone, unlocked, isManual, fs, pp)
            end
            local dmgMultDual = (v3State.tickSnapshot and v3State.tickSnapshot.dmgMult) or State.getDamageMultiplier()
            local rangedOneShotPair = v3State.canRangedOneShotZone(activeDualPair.zoneA, unlocked, isManual, fs, pp, dmgMultDual)
                and v3State.canRangedOneShotZone(activeDualPair.zoneB, unlocked, isManual, fs, pp, dmgMultDual)
            local kiA = CombatSkills.shouldSnapKiCluster(CombatSkills.pickKiClusterPos(mobsA, 26), CombatSkills.resolveEffectiveStance(activeDualPair.zoneA, unlocked, isManual, fs, pp), activeDualPair.zoneA, unlocked, pp, CombatSkills.getUnsafeNeighborHazards(activeDualPair.zoneA))
            local kiB = CombatSkills.shouldSnapKiCluster(CombatSkills.pickKiClusterPos(mobsB, 26), CombatSkills.resolveEffectiveStance(activeDualPair.zoneB, unlocked, isManual, fs, pp), activeDualPair.zoneB, unlocked, pp, CombatSkills.getUnsafeNeighborHazards(activeDualPair.zoneB))
            local slamA = (not v3State.isSkySiegeZone(activeDualPair.zoneA, State.getStat("BT"))) and CombatSkills.isSkillAllowed("SlamHammer", unlocked) and (tonumber(activeDualPair.zoneA.fs) or 0) > 0 and fs > (tonumber(activeDualPair.zoneA.fs) or 0)
            local slamB = (not v3State.isSkySiegeZone(activeDualPair.zoneB, State.getStat("BT"))) and CombatSkills.isSkillAllowed("SlamHammer", unlocked) and (tonumber(activeDualPair.zoneB.fs) or 0) > 0 and fs > (tonumber(activeDualPair.zoneB.fs) or 0)
            local midpointAllowed = v3State.isDualMidpointAllowed(activeDualPair.pairKey, activeDualPair.zoneA, activeDualPair.zoneB, unlocked, nowDp)
            useMidpointPerch = midpointAllowed and (not kiA) and (not kiB) and (rangedOneShotPair or ((not slamA) and (not slamB)))
            v3State.dualPerch.activeMidpoint = (activeDualPair ~= nil and useMidpointPerch == true)
            v3State.dualPerch.primaryZoneId = primaryZone.id
            if (v3State.dualPerch.waveStartAt or 0) == 0 then
                v3State.dualPerch.waveStartAt = nowDp
                v3State.dualPerch.waveWasMidpoint = v3State.dualPerch.activeMidpoint
            end
            if (v3State.dualWaveStartAt or 0) == 0 then
                v3State.dualWaveStartAt = nowDp
                v3State.dualWavePairKey = activeDualPair.pairKey
                v3State.dualWaveWasMidpoint = useMidpointPerch == true
            end
        else
            v3State.dualPerch.activeMidpoint = false
        end
    else
        v3State.dualPerch.pairKey = nil
        v3State.dualPerch.emptySinceA = 0
        v3State.dualPerch.emptySinceB = 0
        v3State.dualPerch.activeMidpoint = false
    end
    local clusterPos = CombatSkills.pickBestClusterPos(liveMobs, 30)
    local kiClusterPos = CombatSkills.pickKiClusterPos(getActiveZoneLiveMonsters(primaryZone), 26)
    local primaryStance = CombatSkills.resolveEffectiveStance(primaryZone, unlocked, isManual, fs, pp)

    local aimPos = activeMob.hrp.Position
    local anchorCf = nil
    if activeDualPair and useMidpointPerch and activeDualPair.midpoint and not DodgeService.isMobBlinking() then
        Movement.setNoclip(false)
        anchorCf = CFrame.new(activeDualPair.midpoint)
        Movement.tpTo(anchorCf, { skyPlatform = true })
    elseif CombatSkills.shouldSnapKiCluster(kiClusterPos, primaryStance, primaryZone, unlocked, pp, CombatSkills.getUnsafeNeighborHazards(primaryZone)) then
        if not DodgeService.isMobBlinking() then
            Movement.setNoclip(false)
            anchorCf = CFrame.new(kiClusterPos + Vector3.new(0, 1.5, 0))
            Movement.tpTo(anchorCf, { skyPlatform = true })
        end
    elseif activeDualPair and not useMidpointPerch and zone and zone.position then
        local anchorTargetPos = (activeMob.hrp and activeMob.hrp.Position) or zone.position
        _, anchorCf = positionNearTarget(anchorTargetPos, activeMob, stance, hazards, nil, v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0)) and (not v3State.hasAnyRangedKillSkillReady(zone, unlocked, pp, os.clock())) or false)
    else
        _, anchorCf = positionNearTarget(aimPos, activeMob, stance, hazards, nil, v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0)) and (not v3State.hasAnyRangedKillSkillReady(zone, unlocked, pp, os.clock())) or false)
    end
    local liveHp = (activeMob.humanoid and activeMob.humanoid.Health) or activeMob.health or 0
    local liveMaxHp = (activeMob.humanoid and activeMob.humanoid.MaxHealth) or activeMob.maxHealth or 0
    State.setCurrentZone(zone.label)
    State.setCombatTarget(string.format("%s (%s/%s)", activeMob.displayName, State.formatNumber(liveHp), State.formatNumber(liveMaxHp)))
    State.setDoing(
        (State.isDumbbellMobSync == true and "Dumbbell FS+Mobs: " or "Farming ") .. activeMob.displayName .. " (" .. zone.label .. ")",
        "Combat"
    )
    if anchorCf then
        State.setFarmAnchor(anchorCf, "Combat", nil, zone.label)
    end

    local skillsFired, hazardVetoed = CombatSkills.attackMob(activeMob, zone, clusterPos, stance, liveMobs, hazards)
    if skillsFired > 0 and v3State.trySameTickPreWarp(zone, liveMobs, os.clock()) then
        return true
    end
    if v3State.skySiegeActive == true and (bt < (tonumber(zone.fs) or 0)) and not DodgeService.isMobBlinking() then
        local snapPos = Vector3.new(aimPos.X, math.max(aimPos.Y, zone.position.Y), aimPos.Z)
        Movement.tpTo(CFrame.new(v3State.getSkySiegeOrbitPos(snapPos, os.clock(), v3State.skySiegeCooldownPerchAlt)), { skyPlatform = true })
    end
    if skillsFired == 0 and hazardVetoed == true then
        local nowHaz = os.clock()
        if v3State.hazardStallSinceAt == 0 then
            v3State.hazardStallSinceAt = nowHaz
        elseif (nowHaz - v3State.hazardStallSinceAt) >= 0.45 then
            tracker.blacklistUntil[activeMob.model] = nowHaz + 8.0
            Watcher.recordAction("COMBAT", "Skipped unsafe-edge mob " .. tostring(activeMob.displayName))
            CombatSkills.endSoulAttack()
            activeMob = nil
            tracker.stallModel = nil
            v3State.closeInActive = false
            v3State.hazardStallSinceAt = 0
        end
    else
        v3State.hazardStallSinceAt = 0
    end
    return true
    end)
    endTickSnapshot()
    if not stepOk then
        error(stepRes, 0)
    end
    return stepRes
end


function CombatService.destroy()
    CombatSkills.destroy()
    CombatBlitz.destroy()
    CombatModes.destroy()
    CombatSkills.endSoulAttack()
    CombatSkills.endKillingIntent()
    Movement.setNoclip(false)
    State.isCombatEngaged = false
    State.combatStance = "Idle"
    combatRetreating = false
    State.isCombatRetreating = false
    State.isSoulAttacking = false
    activeMob = nil
    currentZoneId = nil
    sweepZoneId = nil
    resetZoneVisitState()
    zoneArrivedAt = 0
    zoneClearedAt = {}
    for _, c in ipairs(tracker.conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    tracker.conns = {}
    for _, list in pairs(tracker.mobConns) do
        for _, c in ipairs(list) do
            pcall(function()
                c:Disconnect()
            end)
        end
    end
    tracker.mobConns = {}
    tracker.initialized = false
    tracker.lastDeathAt = {}
    tracker.respawnIntervals = {}
    tracker.waveRespawnIntervals = {}
    tracker.zoneWaveSize = {}
    tracker.stallModel = nil
    tracker.stallLastHp = nil
    tracker.stallLastDmgAt = 0
    tracker.blacklistUntil = {}
    if v3State.remoteConn then
        pcall(function()
            v3State.remoteConn:Disconnect()
        end)
        v3State.remoteConn = nil
    end
    v3State.emptyConfirmSinceAt = 0
    v3State.remoteWindow = {}
    v3State.specialCdUntil = {}
    v3State.lastSpecialCastAt = 0
    v3State.lastSpecialKey = nil
    v3State.closeInActive = false
    v3State.kiPassiveTicks = 0
    v3State.recentEngagedMobs = {}
    v3State.countedDeaths = {}
    v3State.lastHpPct = nil
    v3State.lastHpAt = 0
    v3State.burstShieldUntil = 0
    v3State.hazardStallSinceAt = 0
    v3State.tickSnapshot = nil
    v3State.lastBlitzSafeZones = {}
    v3State.preWarpHoldUntil = {}
    v3State.preWarpCount = 0
    v3State.spawnAnticipationCount = 0
    v3State.wakeProbeZoneId = nil
    v3State.wakeProbeStartedAt = 0
    v3State.wakeProbeCount = 0
    v3State.lastWakeProbedAt = {}
    v3State.lastGlobalWakeAt = 0
    v3State.slamReflectBlockedCount = 0
    v3State.skySiegeActive = false
    v3State.skySiegeZoneId = nil
    v3State.skySiegeOrbitAngle = 0
    v3State.idleBtDipActive = false
    v3State.idleBtDipStartedAt = 0
    v3State.idleBtDipCount = 0
    v3State.idleBtDipSec = 0
    v3State.idleBtAreaLabel = nil
    v3State.emptyWakeFailedAt = {}
    v3State.lastSphereSuppressed = false
    v3State.lastIdleAnticipateZoneId = nil
    v3State.lastIdleAnticipateAt = 0
    v3State.dualWaveStartAt = 0
    v3State.dualWavePairKey = nil
    v3State.dualWaveWasMidpoint = false
    v3State.dualPerchBench = {}
    v3State.zoneRespawnSec = {}
    v3State.zoneContaminatedByDip = {}
    v3State.zoneWasEmptyAt = {}
    v3State.softDeadUntil = {}
    v3State.preWarpBypassSwitch = false
    v3State.pendingPreWarpYield = nil
    v3State.sniper = {
        activeZoneId = nil,
        phase = "Idle",
        skillId = nil,
        lastStrikeAt = 0,
        lastStrikeRetreatAt = 0,
        lastInvisAt = 0,
        probeStartedAt = 0,
        strikes = 0,
        retreats = 0,
    }
    v3State.xmasPilot = {
        active = false,
        status = "Idle",
        trace = "Christmas Krampus",
        kills = 0,
        killsReq = 0,
        armorOwned = 0,
        armorTotal = 5,
        lastClaimAt = 0,
        lastQuestCheckAt = 0,
        lastIndexClaimAt = 0,
    }
    v3State.safeAutoFinishCache = {
        at = 0,
        zone = nil,
        entry = nil,
    }
    v3State.dualPerch = {
        pairKey = nil,
        zoneA = nil,
        zoneB = nil,
        midpoint = nil,
        emptySinceA = 0,
        emptySinceB = 0,
        activeMidpoint = false,
        primaryZoneId = nil,
        waveStartAt = 0,
        waveWasMidpoint = false,
        unsupported = {},
        unsupportedStrikes = {},
    }
    sidesteppedZones = {}
    toggleSyncFn = nil
    notifier = nil
end

return CombatService
