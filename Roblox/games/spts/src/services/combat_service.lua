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

-- --- Constants ---
local ZONE_SWITCH_COOLDOWN = 0.45
local BLITZ_ZONE_SWITCH_COOLDOWN = 0.15
local BLITZ_RESPAWN_COOLDOWN = 6.5
local BLITZ_STREAM_GRACE = 0.35
local MAX_SKILLS_PER_TICK = 6
local STALL_WATCHDOG_SEC = 4.5
local STALL_BLACKLIST_SEC = 10.0
local ZONE_CLEAR_RADIUS = 110
local PLAYER_NEAR_MOB_RADIUS = 85
local EMPTY_CONFIRM_SEC = 0.40
local STALL_CLOSEIN_SEC = 2.2
local COMBAT_REMOTE_CAP_PER_SEC = 18
local SPECIAL_GLOBAL_SPACING_SEC = 0.35
local UNSAFE_NEIGHBOR_RADIUS = 300

-- --- Module ---
local CombatService = {}

local LocalPlayer = Players.LocalPlayer
local notifier = nil
local combatRetreating = false
local orbitPhase = 0
local lastOrbitAt = 0
local activeMob = nil
local activeHuntZoneId = nil
local currentZoneId = nil
local sweepZoneId = nil
local lastZoneSwitchAt = 0
local zoneSwitchJitter = 0
local blitzZoneClearedAt = {}
local blitzLastVisitedAt = {}
local blitzZoneEnteredAt = 0
local zoneYield = {}
local blitzYieldState = {
    zoneId = nil,
    startShards = 0,
    startAt = 0,
    startKills = 0,
}
local zoneVisitState = {
    zoneId = nil,
    startKills = 0,
}
local zoneArrivedAt = 0
local zoneClearedAt = {}
local sidesteppedZones = {}
local lastBlitzPrunedCount = 0
local toggleSyncFn = nil
local soulAttacking = false
local killingIntentActive = false
local soulTargetModel = nil
local lastSoulRefreshAt = 0
local lastIndexClaimAt = 0
local weekendHuntDeferredLogged = false
local punchHand = "Left"
local lastSkillAt = {}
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
    return BLITZ_STREAM_GRACE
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

local function endKillingIntent()
    State.isKillingIntentActive = false
    if killingIntentActive then
        killingIntentActive = false
        State.fireRemote({ "Skill_KillingIntent_End" })
    end
end

local function resetZoneVisitState()
    zoneVisitState.zoneId = nil
    zoneVisitState.startKills = 0
end

local function resetBlitzYieldSnapshot()
    blitzYieldState.zoneId = nil
    blitzYieldState.startShards = 0
    blitzYieldState.startAt = 0
    blitzYieldState.startKills = 0
end

function CombatService.resetTransientState()
    endSoulAttack()
    endKillingIntent()
    resetBlitzYieldSnapshot()
    resetZoneVisitState()
    v3State.pendingPreWarpYield = nil
    v3State.preWarpBypassSwitch = false
end

local function snapshotBlitzZoneArrival(zoneId, now)
    if Config.get("cb_zone_mode") ~= "Shard Blitz (All Safe)" then
        return
    end
    if not zoneId then
        return
    end
    if blitzYieldState.startAt == 0 then
        blitzYieldState.zoneId = zoneId
        blitzYieldState.startShards = State.getStat("Shards")
        blitzYieldState.startAt = now or os.clock()
        blitzYieldState.startKills = tonumber(State.mobKills) or 0
    end
end

local function recordBlitzZoneYield(zoneId, now)
    if not zoneId or blitzYieldState.startAt == 0 or blitzYieldState.zoneId ~= zoneId then
        resetBlitzYieldSnapshot()
        return
    end
    if State.isRollingPack == true then
        resetBlitzYieldSnapshot()
        return
    end
    local killsDelta = (tonumber(State.mobKills) or 0) - blitzYieldState.startKills
    if killsDelta <= 0 then
        resetBlitzYieldSnapshot()
        return
    end
    local curShards = State.getStat("Shards")
    if curShards < blitzYieldState.startShards then
        resetBlitzYieldSnapshot()
        return
    end
    local dt = math.min(60, math.max(0.25, (now or os.clock()) - blitzYieldState.startAt))
    if killsDelta == 1 and (tracker.zoneWaveSize[zoneId] or 1) >= 2 and dt >= 2.5 then
        resetBlitzYieldSnapshot()
        return
    end
    local dShards = math.max(0, curShards - blitzYieldState.startShards)
    local sampleNow = now or os.clock()
    local dp = v3State.dualPerch
    if dp and dp.activeMidpoint == true and dp.zoneA and dp.zoneB then
        local wA = math.max(1, tonumber(dp.zoneA.shards) or 1)
        local wB = math.max(1, tonumber(dp.zoneB.shards) or 1)
        local wSum = wA + wB
        local pairTargets = {
            { id = dp.zoneA.id, share = wA / wSum },
            { id = dp.zoneB.id, share = wB / wSum },
        }
        for _, t in ipairs(pairTargets) do
            local shareShards = dShards * t.share
            local shareRate = shareShards / dt
            local pEntry = zoneYield[t.id]
            if not pEntry then
                pEntry = {
                    samples = 0,
                    emaShardsPerSec = 0,
                    emaClearSec = 0,
                    emaWaveShards = 0,
                    totalShards = 0,
                    totalSec = 0,
                    lastSampleAt = sampleNow,
                }
                zoneYield[t.id] = pEntry
            end
            if pEntry.samples == 0 then
                pEntry.emaShardsPerSec = shareRate
                pEntry.emaClearSec = dt
                pEntry.emaWaveShards = shareShards
            else
                local emaAlpha = (pEntry.samples < 3) and 0.30 or 0.15
                local emaKeep = 1.0 - emaAlpha
                pEntry.emaShardsPerSec = (emaAlpha * shareRate) + (emaKeep * pEntry.emaShardsPerSec)
                pEntry.emaClearSec = (emaAlpha * dt) + (emaKeep * (pEntry.emaClearSec or dt))
                pEntry.emaWaveShards = (emaAlpha * shareShards) + (emaKeep * (pEntry.emaWaveShards or shareShards))
            end
            pEntry.samples = pEntry.samples + 1
            pEntry.totalShards = pEntry.totalShards + shareShards
            pEntry.totalSec = pEntry.totalSec + dt
            pEntry.lastSampleAt = sampleNow
        end
        resetBlitzYieldSnapshot()
        return
    end
    local instRate = dShards / dt
    local entry = zoneYield[zoneId]
    if not entry then
        entry = {
            samples = 0,
            emaShardsPerSec = 0,
            emaClearSec = 0,
            emaWaveShards = 0,
            totalShards = 0,
            totalSec = 0,
            lastSampleAt = sampleNow,
        }
        zoneYield[zoneId] = entry
    end
    if entry.samples == 0 then
        entry.emaShardsPerSec = instRate
        entry.emaClearSec = dt
        entry.emaWaveShards = dShards
    else
        local emaAlpha = (entry.samples < 3) and 0.30 or 0.15
        local emaKeep = 1.0 - emaAlpha
        entry.emaShardsPerSec = (emaAlpha * instRate) + (emaKeep * entry.emaShardsPerSec)
        entry.emaClearSec = (emaAlpha * dt) + (emaKeep * (entry.emaClearSec or dt))
        entry.emaWaveShards = (emaAlpha * dShards) + (emaKeep * (entry.emaWaveShards or dShards))
    end
    entry.samples = entry.samples + 1
    entry.totalShards = entry.totalShards + dShards
    entry.totalSec = entry.totalSec + dt
    entry.lastSampleAt = sampleNow
    resetBlitzYieldSnapshot()
end

function v3State.creditZoneYieldSample(zoneId, dShards, dt, sampleNow)
    if not zoneId or dShards <= 0 or dt <= 0 then
        return
    end
    local instRate = dShards / dt
    local entry = zoneYield[zoneId]
    if not entry then
        entry = {
            samples = 0,
            emaShardsPerSec = 0,
            emaClearSec = 0,
            emaWaveShards = 0,
            totalShards = 0,
            totalSec = 0,
            lastSampleAt = sampleNow,
        }
        zoneYield[zoneId] = entry
    end
    if entry.samples == 0 then
        entry.emaShardsPerSec = instRate
        entry.emaClearSec = dt
        entry.emaWaveShards = dShards
    else
        local emaAlpha = (entry.samples < 3) and 0.30 or 0.15
        local emaKeep = 1.0 - emaAlpha
        entry.emaShardsPerSec = (emaAlpha * instRate) + (emaKeep * entry.emaShardsPerSec)
        entry.emaClearSec = (emaAlpha * dt) + (emaKeep * (entry.emaClearSec or dt))
        entry.emaWaveShards = (emaAlpha * dShards) + (emaKeep * (entry.emaWaveShards or dShards))
    end
    entry.samples = entry.samples + 1
    entry.totalShards = entry.totalShards + dShards
    entry.totalSec = entry.totalSec + dt
    entry.lastSampleAt = sampleNow
end

function v3State.stashOrRecordPreWarpYield(zoneId, killsHere, now, isDual, dp)
    local curShards = tonumber(State.getStat("Shards")) or 0
    local startShards = tonumber(blitzYieldState.startShards) or curShards
    if blitzYieldState.zoneId == zoneId and killsHere > 0 and curShards > startShards then
        v3State.pendingPreWarpYield = nil
        recordBlitzZoneYield(zoneId, now)
        return
    end
    if blitzYieldState.zoneId == zoneId and blitzYieldState.startAt > 0 and State.isRollingPack ~= true then
        v3State.pendingPreWarpYield = {
            zoneId = zoneId,
            startShards = startShards,
            arrivedAt = tonumber(blitzYieldState.startAt) or now,
            expiresAt = now + 1.4,
            dualPair = (isDual and dp and dp.zoneA and dp.zoneB) and {
                zoneAId = dp.zoneA.id,
                zoneAShards = math.max(1, tonumber(dp.zoneA.shards) or 1),
                zoneBId = dp.zoneB.id,
                zoneBShards = math.max(1, tonumber(dp.zoneB.shards) or 1),
            } or nil,
        }
    end
    resetBlitzYieldSnapshot()
end

function v3State.flushPendingPreWarpYield(now)
    local p = v3State.pendingPreWarpYield
    if not p then
        return
    end
    if State.isRollingPack == true then
        v3State.pendingPreWarpYield = nil
        return
    end
    local t = now or os.clock()
    local curShards = tonumber(State.getStat("Shards")) or 0
    if curShards < p.startShards then
        v3State.pendingPreWarpYield = nil
        return
    end
    local dShards = curShards - p.startShards
    if dShards > 0 then
        local dt = math.min(60, math.max(0.25, t - p.arrivedAt))
        if p.dualPair then
            local wSum = p.dualPair.zoneAShards + p.dualPair.zoneBShards
            v3State.creditZoneYieldSample(p.dualPair.zoneAId, dShards * (p.dualPair.zoneAShards / wSum), dt, t)
            v3State.creditZoneYieldSample(p.dualPair.zoneBId, dShards * (p.dualPair.zoneBShards / wSum), dt, t)
        else
            v3State.creditZoneYieldSample(p.zoneId, dShards, dt, t)
        end
        if blitzYieldState.startAt > 0 and blitzYieldState.startShards == p.startShards then
            blitzYieldState.startShards = curShards
        end
        v3State.pendingPreWarpYield = nil
        return
    end
    if t >= p.expiresAt then
        v3State.pendingPreWarpYield = nil
    end
end

function v3State.clearDualPerchEmpty()
    if v3State.dualPerch then
        v3State.dualPerch.emptySinceA = 0
        v3State.dualPerch.emptySinceB = 0
    end
end

function CombatService.cleanupIfIdle()
    endSoulAttack()
    endKillingIntent()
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
    blitzZoneClearedAt = {}
    lastBlitzPrunedCount = 0
    resetBlitzYieldSnapshot()
    resetZoneVisitState()
    tracker.lastDeathAt = {}
    State.setCombatTarget("None")
end

local function isBetterBlitzZone(z, bestZ, bestTs, adaptiveYield)
    local ts = blitzLastVisitedAt[z.id] or 0
    if bestZ == nil then
        return true, ts
    end
    if not adaptiveYield then
        return (z.id > bestZ.id or (z.id == bestZ.id and ts < bestTs)), ts
    end
    local sA = (zoneYield[z.id] and zoneYield[z.id].samples) or 0
    local sB = (zoneYield[bestZ.id] and zoneYield[bestZ.id].samples) or 0
    local unsampledA = (sA == 0)
    local unsampledB = (sB == 0)
    if unsampledA ~= unsampledB then
        return unsampledA, ts
    end
    if unsampledA then
        return (z.id > bestZ.id or (z.id == bestZ.id and ts < bestTs)), ts
    end
    local emaA = (zoneYield[z.id] and zoneYield[z.id].emaShardsPerSec) or 0
    local emaB = (zoneYield[bestZ.id] and zoneYield[bestZ.id].emaShardsPerSec) or 0
    if math.abs(emaA - emaB) > 1e-6 then
        return (emaA > emaB), ts
    end
    if z.id ~= bestZ.id then
        return (z.id > bestZ.id), ts
    end
    return (ts < bestTs), ts
end

function CombatService.hasLiveTarget()
    return activeMob ~= nil and activeMob.humanoid ~= nil and activeMob.humanoid.Health > 0
end

local function canSwitchZone(now)
    local cd = (Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") and BLITZ_ZONE_SWITCH_COOLDOWN or ZONE_SWITCH_COOLDOWN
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
        endSoulAttack()
        endKillingIntent()
        activeMob = nil
        tracker.stallModel = nil
    end
    if currentZoneId ~= newZoneId then
        blitzZoneEnteredAt = os.clock()
        v3State.emptyConfirmSinceAt = 0
        v3State.closeInActive = false
        if newZoneId ~= nil then
            blitzLastVisitedAt[newZoneId] = os.clock()
            blitzZoneClearedAt[newZoneId] = nil
            zoneClearedAt[newZoneId] = nil
        end
        resetBlitzYieldSnapshot()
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

local function pruneBlacklist(now)
    for model, untilAt in pairs(tracker.blacklistUntil) do
        if not model or not model.Parent or now >= untilAt then
            tracker.blacklistUntil[model] = nil
        end
    end
    pruneSoftDead(now)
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

local function isUnsafeOtherZoneId(zoneId, targetZoneId, zones)
    if zoneId == nil or zoneId == 0 or zoneId == targetZoneId then
        return false
    end
    for _, z in ipairs(zones) do
        if z.id == zoneId then
            return not CombatService.isZoneSafe(z)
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
        if otherZone.id ~= zone.id and otherZone.position and not CombatService.isZoneSafe(otherZone) then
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
        if z and z.position and not CombatService.isZoneSafe(z) then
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
            if not isUnsafeOtherZoneId(m.zoneId, targetId, zones) then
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
            and not isUnsafeOtherZoneId(m.zoneId, zone.id, zones)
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
            if not isUnsafeOtherZoneId(m.zoneId, targetId, zones) then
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
            and not isUnsafeOtherZoneId(m.zoneId, zone.id, zones)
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
        local refClearedAt = blitzZoneClearedAt[zid] or zoneClearedAt[zid]
        if not refClearedAt then
            return
        end
        local elapsed = tNow - refClearedAt
        if elapsed >= 2.0 and elapsed <= 15.0 then
            local prev = tracker.respawnIntervals[zid]
            local updated = prev and (0.4 * elapsed + 0.6 * prev) or elapsed
            tracker.respawnIntervals[zid] = math.clamp(updated, 2.0, 12.0)
        end
        blitzZoneClearedAt[zid] = nil
        zoneClearedAt[zid] = nil
        tracker.lastDeathAt[zid] = nil
    end
    local now = os.clock()
    local zoneId = resolveMobZoneId(mob)
    if zoneId then
        recordRespawnInterval(zoneId, now)
        blitzZoneClearedAt[zoneId] = nil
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
                        blitzZoneClearedAt[zoneId] = nil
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

function CombatService.isZoneSafe(zone)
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

function CombatService.hasAnySafeMobZone()
    local zones = (v3State.tickSnapshot and v3State.tickSnapshot.zones) or Registry.getMonsterZones()
    if type(zones) ~= "table" then
        return false
    end
    for _, z in ipairs(zones) do
        if type(z) == "table" and z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and CombatService.isZoneSafe(z) == true then
            return true
        end
    end
    return false
end

local function isLocalInvisible()
    return State.isLocalInvisible()
end

function v3State.findBestRangedKillSkill(zone, unlocked, pp, opts)
    if type(zone) ~= "table" or type(unlocked) ~= "table" then
        return nil, nil
    end
    local forSniper = type(opts) == "table" and opts.forSniper == true
    local now = (type(opts) == "table" and tonumber(opts.now)) or os.clock()
    local zonePp = tonumber(zone.pp) or 0
    local zoneSafe = (not forSniper) or (CombatService.isZoneSafe(zone) == true)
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

local function findBestSniperSkill(zone, unlocked, pp)
    if Config.get("cb_glass_cannon_sniper") ~= true then
        return nil, nil
    end
    return v3State.findBestRangedKillSkill(zone, unlocked, pp, { forSniper = true, now = os.clock() })
end

function v3State.isSniperSkillReady(skillId, meta, now)
    if not skillId or type(meta) ~= "table" then
        return false
    end
    local t = now or os.clock()
    if meta.isSwordRain == true then
        return isSkillReady("SwordRain")
    end
    local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
    local cdKey = "Special_" .. tostring(skillId)
    local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
    local lastCast = lastSkillAt[cdKey] or 0
    local cdSec = (tonumber(meta.cooldown) or 3.0) * speedMult
    local srvUntil = v3State.specialCdUntil[srvKey] or 0
    return (t - lastCast) >= cdSec and t >= srvUntil and (t - v3State.lastSpecialCastAt) >= SPECIAL_GLOBAL_SPACING_SEC
end

function v3State.isHuntSetIncomplete(zoneId)
    local zid = tonumber(zoneId)
    if not zid then
        return false
    end
    local snap = v3State.tickSnapshot
    local sets = nil
    if snap then
        if snap.huntSets == nil then
            snap.huntSets = Registry.getHuntIndexStatus() or false
        end
        sets = snap.huntSets ~= false and snap.huntSets or nil
    else
        sets = Registry.getHuntIndexStatus()
    end
    if type(sets) ~= "table" then
        return false
    end
    for _, s in ipairs(sets) do
        if tonumber(s.id) == zid and s.complete ~= true then
            return true
        end
    end
    return false
end

function CombatService.isZoneSniperEligible(zone, readOnly)
    if Config.get("cb_glass_cannon_sniper") ~= true or type(zone) ~= "table" then
        return false
    end
    if CombatService.isZoneSafe(zone) then
        return false
    end
    if not readOnly and (combatRetreating == true or State.getHpPercent() < 85) then
        return false
    end
    local snap = v3State.tickSnapshot
    local unlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
    local pp = (snap and snap.pp) or State.getStat("PP")
    local hasInvis = (unlocked.Invisible == true) or (unlocked.Invisibility == true) or (pp >= 1e5)
    if not hasInvis then
        return false
    end
    local skillId = findBestSniperSkill(zone, unlocked, pp)
    return skillId ~= nil
end

local function isZoneSelectable(zone, readOnly)
    if CombatService.isZoneSafe(zone) then
        return true
    end
    return CombatService.isZoneSniperEligible(zone, readOnly)
end

function CombatService.isAutoFinishSafeIndexActive()
    if Config.get("cb_auto_finish_safe_index") == true
        and Config.get("tr_enabled") == true
        and Config.get("cb_enabled") ~= true
        and Config.get("cb_hunt_index_enabled") ~= true
    then
        return select(1, v3State.resolveSafeAutoFinishIndex(nil, true)) ~= nil
    end
    return false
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
    if Config.get("tr_enabled") == true
        and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
        and Config.get("cb_quest_override") == true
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

-- --- Hunt Index Controller ---
local function findZoneById(zones, id)
    for _, z in ipairs(zones) do
        if z.id == id then
            return z
        end
    end
    return nil
end

function v3State.resolveSafeAutoFinishIndex(zones, readOnly)
    if Config.get("cb_auto_finish_safe_index") ~= true
        or Config.get("tr_enabled") ~= true
        or Config.get("cb_enabled") == true
        or Config.get("cb_hunt_index_enabled") == true
    then
        return nil, nil, nil
    end
    if Config.get("tr_weekend_x2_pivot") == true
        and type(Registry.detectWeekendStatsStatus) == "function"
        and Registry.detectWeekendStatsStatus() == "Active (x2)"
    then
        return nil, nil, nil
    end
    local now = os.clock()
    local cache = v3State.safeAutoFinishCache
    if readOnly and type(cache) == "table" and (cache.at or 0) > 0 and (now - cache.at) < 5.0 then
        return cache.zone, (cache.zone ~= nil) and "auto_finish_index" or nil, cache.entry
    end
    local maxMissing = tonumber(Config.get("cb_auto_finish_max_missing"))
    if maxMissing == nil then
        maxMissing = 1
    elseif maxMissing < 0 then
        maxMissing = 0
    end
    local zoneList = (type(zones) == "table") and zones or Registry.getMonsterZones()
    local sets = Registry.getHuntIndexStatus()
    local bestEntry = nil
    local bestZone = nil
    local bestMissing = math.huge
    local claimCandidate = nil
    for _, s in ipairs(sets) do
        if type(s) == "table"
            and s.isEventSet ~= true
            and (tonumber(s.id) or 0) < 100
            and s.complete ~= true
        then
            if (tonumber(s.total) or 0) > 0 and (tonumber(s.owned) or 0) >= (tonumber(s.total) or 0) and not s.claimed then
                if claimCandidate == nil then
                    claimCandidate = s
                end
            else
                local missing = math.max(0, (tonumber(s.total) or 0) - (tonumber(s.owned) or 0))
                if maxMissing == 0 or missing <= maxMissing then
                    local z = findZoneById(zoneList, s.id)
                    if z and CombatService.isZoneSafe(z) == true then
                        local sid = tonumber(s.id) or 0
                        local bestId = bestEntry and (tonumber(bestEntry.id) or 0) or -1
                        if bestEntry == nil or missing < bestMissing or (missing == bestMissing and sid > bestId) then
                            bestEntry = s
                            bestZone = z
                            bestMissing = missing
                        end
                    end
                end
            end
        end
    end
    if claimCandidate ~= nil and not readOnly and (now - lastIndexClaimAt) >= 1.5 then
        lastIndexClaimAt = now
        QuestService.claimIndexSetsNow()
    end
    v3State.safeAutoFinishCache = {
        at = now,
        zone = bestZone,
        entry = bestEntry,
    }
    if bestZone ~= nil then
        return bestZone, "auto_finish_index", bestEntry
    end
    return nil, nil, nil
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

local function resolveHuntIndexTarget(zones, readOnly)
    local sets = Registry.getHuntIndexStatus()
    local totalSets = #sets
    local completedSets = 0
    for _, s in ipairs(sets) do
        if s.complete then
            completedSets = completedSets + 1
        end
    end

    if totalSets == 0 then
        if not readOnly then
            updateHuntIndexSnapshot(nil, 0, 0, "No Set_INFO found")
        end
        return nil, "index_no_sets"
    end

    local targetCfg = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
    local targetEntry = nil
    local resolvedId = activeHuntZoneId
    if targetCfg == "Auto Lowest" then
        if resolvedId == nil then
            for _, s in ipairs(sets) do
                if not s.complete and findZoneById(zones, s.id) ~= nil then
                    resolvedId = s.id
                    if not readOnly then
                        activeHuntZoneId = s.id
                    end
                    break
                end
            end
        end
        if resolvedId ~= nil then
            for _, s in ipairs(sets) do
                if s.id == resolvedId then
                    targetEntry = s
                    break
                end
            end
        end
    else
        local parsedId = tonumber(string.match(targetCfg, "Zone (%d+)")) or tonumber(targetCfg) or 1
        if not readOnly then
            activeHuntZoneId = parsedId
        end
        for _, s in ipairs(sets) do
            if s.id == parsedId then
                targetEntry = s
                break
            end
        end
    end

    if readOnly then
        if not targetEntry then
            return nil, "index_no_sets"
        end
        return findZoneById(zones, targetEntry.id), "index_farm"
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
                if s.id > targetEntry.id and not s.complete and findZoneById(zones, s.id) ~= nil then
                    nextEntry = s
                    break
                end
            end
            if not nextEntry then
                for _, s in ipairs(sets) do
                    if not s.complete and findZoneById(zones, s.id) ~= nil then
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
            if nextZone and (
                (Config.get("cb_hunt_index_safe_only") == true and not CombatService.isZoneSafe(nextZone))
                or (Config.get("cb_hunt_index_safe_only") ~= true and not isZoneSelectable(nextZone, readOnly))
            ) then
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
    if not zone then
        if afterMode == "Continue Next Index" then
            local nextEntry = nil
            for _, s in ipairs(sets) do
                if s.id > targetEntry.id and not s.complete and findZoneById(zones, s.id) ~= nil then
                    nextEntry = s
                    break
                end
            end
            if nextEntry then
                if targetCfg ~= "Auto Lowest" then
                    Config.set("cb_hunt_index_target", "Zone " .. tostring(nextEntry.id))
                end
                activeHuntZoneId = nextEntry.id
                zone = findZoneById(zones, nextEntry.id)
                targetEntry = nextEntry
            end
        end
        if not zone then
            setConfigAndSync("cb_hunt_index_enabled", false)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Zone not found (Stopped)")
            Watcher.recordAction("INDEX", "Set_INFO entry has no MonsterSpawns zone -> Stopped")
            return nil, "index_no_zone"
        end
    end
    if zone and (
        (Config.get("cb_hunt_index_safe_only") == true and not CombatService.isZoneSafe(zone))
        or (Config.get("cb_hunt_index_safe_only") ~= true and not isZoneSelectable(zone, readOnly))
    ) then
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

local function pruneBlitzSafeZones(safeZones)
    if Config.get("cb_blitz_adaptive_yield") ~= true or Config.get("cb_blitz_prune_low_yield") ~= true then
        return safeZones, 0
    end
    if #safeZones <= 2 then
        return safeZones, 0
    end
    local now = os.clock()
    local topZoneId = 0
    for _, z in ipairs(safeZones) do
        local zid = tonumber(z.id) or 0
        if zid > topZoneId then
            topZoneId = zid
        end
    end
    local RELATIVE_YIELD_FLOOR = 0.35
    local NEGLIGIBLE_YIELD_FLOOR = 0.05
    local sampled = {}
    local unsampled = {}
    for _, z in ipairs(safeZones) do
        local zid = tonumber(z.id) or 0
        if (not CombatService.isZoneSafe(z)) and CombatService.isZoneSniperEligible(z, true) and v3State.isHuntSetIncomplete(z.id) then
            table.insert(unsampled, z)
        else
            local minSamples = (zid >= (topZoneId - 1)) and 5 or 3
            local entry = zoneYield[z.id]
            if entry and (entry.samples or 0) >= minSamples and (entry.emaShardsPerSec or 0) > 0 then
                table.insert(sampled, { zone = z, entry = entry })
            else
                table.insert(unsampled, z)
            end
        end
    end
    if #sampled == 0 then
        return safeZones, 0
    end
    table.sort(sampled, function(a, b)
        local emaA = a.entry.emaShardsPerSec or 0
        local emaB = b.entry.emaShardsPerSec or 0
        if emaA ~= emaB then
            return emaA > emaB
        end
        return (tonumber(a.zone.id) or 0) > (tonumber(b.zone.id) or 0)
    end)

    local topRate = sampled[1].entry.emaShardsPerSec or 0
    local yieldFloor = topRate * RELATIVE_YIELD_FLOOR
    local negligibleFloor = topRate * NEGLIGIBLE_YIELD_FLOOR

    local function netRate(items)
        local sumShardRate = 0
        local sumDuty = 0
        local sumClearSec = 0
        local maxRespawnCd = 0
        for _, it in ipairs(items) do
            local clearSec = math.max(0.5, tonumber(it.entry.emaClearSec) or 2.0)
            local waveShards = tonumber(it.entry.emaWaveShards) or ((it.entry.emaShardsPerSec or 0) * clearSec)
            local cycleCost = clearSec + 0.45
            sumClearSec = sumClearSec + cycleCost
            local measuredWave = tonumber(tracker.waveRespawnIntervals[it.zone.id])
            local fallbackCd = (tonumber(tracker.respawnIntervals[it.zone.id]) or BLITZ_RESPAWN_COOLDOWN) + 2.5
            local effCd = measuredWave and math.clamp(measuredWave, 4.0, 14.0) or math.clamp(fallbackCd, 6.5, 11.5)
            local safeCd = math.max(effCd, 1.0)
            sumDuty = sumDuty + (cycleCost / safeCd)
            sumShardRate = sumShardRate + (waveShards / safeCd)
            if effCd > maxRespawnCd then
                maxRespawnCd = effCd
            end
        end
        local effRate = (sumDuty > 1.0) and (sumShardRate / sumDuty) or sumShardRate
        return effRate, sumClearSec, maxRespawnCd, sumDuty
    end

    local selected = { sampled[1] }
    local selectedRate, selectedClearSec, selectedMaxCd, selectedDuty = netRate(selected)
    local pruned = { sampled[1].zone }
    local prunedCount = 0
    for i = 2, #sampled do
        local cand = sampled[i]
        local candId = tonumber(cand.zone.id) or 0
        local candRate = cand.entry.emaShardsPerSec or 0
        local dueForReprobe = (candId >= (topZoneId - 2)) and ((now - (cand.entry.lastSampleAt or 0)) >= 180)
        local hasIdleCapacity = (selectedDuty < 0.88)
        local passesFloor = false
        if candId <= (topZoneId - 5) then
            passesFloor = (candRate >= yieldFloor)
        elseif hasIdleCapacity then
            passesFloor = (candRate >= negligibleFloor)
        else
            passesFloor = (candRate >= yieldFloor)
        end
        if not passesFloor then
            if dueForReprobe then
                table.insert(pruned, cand.zone)
            else
                prunedCount = prunedCount + 1
            end
        else
            local trial = {}
            for _, s in ipairs(selected) do
                table.insert(trial, s)
            end
            table.insert(trial, cand)
            local trialRate, trialClearSec, trialMaxCd, trialDuty = netRate(trial)
            local minGainMult = hasIdleCapacity and 1.015 or 1.02
            if dueForReprobe or trialRate > selectedRate * minGainMult then
                selected = trial
                selectedRate = trialRate
                selectedClearSec = trialClearSec
                selectedMaxCd = trialMaxCd
                selectedDuty = trialDuty
                table.insert(pruned, cand.zone)
            else
                prunedCount = prunedCount + 1
            end
        end
    end
    for _, z in ipairs(unsampled) do
        table.insert(pruned, z)
    end
    return pruned, prunedCount
end

function CombatService.selectTargetZone(readOnly)
    local snap = v3State.tickSnapshot
    local zones = (snap and snap.zones) or Registry.getMonsterZones()
    if #zones == 0 then
        return nil, "no_zones"
    end

    local trMode = Config.get("tr_mode")
    if Config.get("tr_enabled") == true
        and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
        and Config.get("cb_quest_override") == true
    then
        local qZoneId, isPeriodicMob = CombatService.getQuestMobZoneId()
        if qZoneId then
            local qz = findZoneById(zones, qZoneId)
            if qz and CombatService.isZoneSafe(qz) then
                if not (isPeriodicMob == true and Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") then
                    return qz, "quest"
                end
            end
        end
    end

    if Config.get("cb_hunt_index_enabled") == true then
        return resolveHuntIndexTarget(zones, readOnly)
    elseif not readOnly then
        activeHuntZoneId = nil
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
                updateHuntIndexSnapshot(afEntry, afDone, #afSets, "Auto-Finish Safe")
            end
            return afZone, "index_farm"
        elseif not readOnly and huntIndexState.status == "Auto-Finish Safe" then
            huntIndexState.status = "Idle"
        end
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
                lastBlitzPrunedCount = 0
            end
            return nil, "low_stats"
        end
        local prunedCount = 0
        safeZones, prunedCount = pruneBlitzSafeZones(safeZones)
        if not readOnly then
            lastBlitzPrunedCount = prunedCount
            v3State.lastBlitzSafeZones = safeZones
        end
        local hrp = State.getHRP()
        local currentZone = (currentZoneId ~= nil) and findZoneById(zones, currentZoneId) or nil
        if currentZone and (not CombatService.isZoneSafe(currentZone)) and CombatService.isZoneSniperEligible(currentZone, readOnly) then
            local curUnlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
            local curPp = (snap and snap.pp) or State.getStat("PP")
            local curSkillId, curMeta = findBestSniperSkill(currentZone, curUnlocked, curPp)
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
                                local yEntry = zoneYield[z.id]
                                local samples = (yEntry and tonumber(yEntry.samples)) or 0
                                local respawnSec = v3State.getWakeRespawnSec(z.id)
                                local lastProbed = tonumber(v3State.lastWakeProbedAt[z.id]) or 0
                                local failedAt = tonumber(v3State.emptyWakeFailedAt[z.id]) or 0
                                local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                                local clearedAt = tonumber(blitzZoneClearedAt[z.id]) or 0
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
        if currentZone and (CombatService.isZoneSafe(currentZone) or (Config.get("cb_blitz_sniper_weave") == true and CombatService.isZoneSniperEligible(currentZone, readOnly))) and not isZoneSidestepped(currentZone.id, now) and blitzZoneClearedAt[currentZone.id] == nil and v3State.wakeProbeZoneId ~= currentZone.id then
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
                            local sId, sMeta = findBestSniperSkill(z, (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}, (snap and snap.pp) or State.getStat("PP"))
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
                        blitzZoneClearedAt[currentZone.id] = now
                        blitzLastVisitedAt[currentZone.id] = now
                        if dp and dp.activeMidpoint and dp.zoneA and dp.zoneB then
                            v3State.preWarpHoldUntil[dp.zoneA.id] = now + 0.85
                            v3State.preWarpHoldUntil[dp.zoneB.id] = now + 0.85
                            blitzZoneClearedAt[dp.zoneA.id] = now
                            blitzZoneClearedAt[dp.zoneB.id] = now
                            blitzLastVisitedAt[dp.zoneA.id] = now
                            blitzLastVisitedAt[dp.zoneB.id] = now
                        end
                        local killsHere = (tonumber(State.mobKills) or 0) - blitzYieldState.startKills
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
                        local curYield = zoneYield[currentZone.id]
                        if curYield and (curYield.samples or 0) >= 2 and (curYield.emaShardsPerSec or 0) > 0 then
                            local bestInterrupt = nil
                            local curEma = curYield.emaShardsPerSec or 0
                            local bestInterruptEma = curEma * 1.75
                            for _, z in ipairs(safeZones) do
                                if z.id ~= currentZone.id and z.id >= currentZone.id then
                                    local zYield = zoneYield[z.id]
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
                    if distToCurrent > 140 and (now - blitzZoneEnteredAt) < 3.0 then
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
                    recordBlitzZoneYield(currentZoneId, now)
                    if v3State.dualPerch and v3State.dualPerch.activeMidpoint and v3State.dualPerch.zoneA and v3State.dualPerch.zoneB then
                        blitzZoneClearedAt[v3State.dualPerch.zoneA.id] = now
                        blitzZoneClearedAt[v3State.dualPerch.zoneB.id] = now
                        blitzLastVisitedAt[v3State.dualPerch.zoneA.id] = now
                        blitzLastVisitedAt[v3State.dualPerch.zoneB.id] = now
                    end
                    if v3State.dualWavePairKey and (v3State.dualWaveStartAt or 0) > 0 then
                        v3State.recordDualPerchWave(v3State.dualWavePairKey, v3State.dualWaveWasMidpoint == true, math.clamp(now - v3State.dualWaveStartAt, 0.1, 30.0), now)
                        v3State.dualWaveStartAt = 0
                        v3State.dualWavePairKey = nil
                        v3State.dualWaveWasMidpoint = false
                    end
                    resetZoneVisitState()
                    blitzZoneClearedAt[currentZoneId] = now
                    blitzLastVisitedAt[currentZoneId] = now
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
                local sSkillId, sMeta = findBestSniperSkill(z, blitzUnlocked, blitzPp)
                sniperWeaveReady = (State.getHpPercent() >= 85) and v3State.isSniperSkillReady(sSkillId, sMeta, now)
            end
            if sniperWeaveReady and (z.id ~= currentZoneId or #safeZones == 1) and v3State.hasFreshLiveMobsInZone(z, now) then
                if isSniperOnly and v3State.isHuntSetIncomplete(z.id) then
                    if (not bestHuntWeave) or (tonumber(z.id) or 0) > (tonumber(bestHuntWeave.id) or 0) then
                        bestHuntWeave = z
                    end
                end
                if not readOnly and blitzZoneClearedAt[z.id] then
                    local elapsed = now - blitzZoneClearedAt[z.id]
                    local contaminated = v3State.zoneContaminatedByDip[z.id] == true
                    v3State.zoneContaminatedByDip[z.id] = nil
                    if not contaminated and elapsed >= 3.0 and elapsed <= 14.5 then
                        local prev = tracker.waveRespawnIntervals[z.id]
                        tracker.waveRespawnIntervals[z.id] = prev and (prev * 0.7 + elapsed * 0.3) or elapsed
                    end
                    blitzZoneClearedAt[z.id] = nil
                    v3State.emptyWakeFailedAt[z.id] = nil
                end
                local better, ts = isBetterBlitzZone(z, bestLive, bestLiveVisitedAt, adaptiveYield)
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
                local heldWake = findZoneById(safeZones, v3State.wakeProbeZoneId)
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
                    local yEntry = zoneYield[z.id]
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
                    local clearedAt = tonumber(blitzZoneClearedAt[z.id]) or 0
                    local respawnSec = v3State.getWakeRespawnSec(z.id)
                    local lastProbed = tonumber(v3State.lastWakeProbedAt[z.id]) or 0
                    local failedAt = tonumber(v3State.emptyWakeFailedAt[z.id]) or 0
                    local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                    local normalCadence = math.max(respawnSec - 0.5, 6.3)
                    local notTooSoon = emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= normalCadence)
                    local readyByClear = (clearedAt > 0 and (now - clearedAt) >= math.max(respawnSec - 0.6, 6.2))
                    local readyByProbe = (clearedAt == 0 and emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= normalCadence))
                    if notTooSoon and (readyByClear or readyByProbe) then
                        local yEntry = zoneYield[z.id]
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
                        local zoneCd = tracker.respawnIntervals[z.id] or BLITZ_RESPAWN_COOLDOWN
                        local awayFromZone = hrp ~= nil and (hrp.Position - z.position).Magnitude > 140
                        local clearedAt = blitzZoneClearedAt[z.id]
                        if (z.id ~= currentZoneId or awayFromZone)
                            and (clearedAt == nil or (now - clearedAt) >= zoneCd)
                        then
                            local ts = blitzLastVisitedAt[z.id] or 0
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
                local yEntry = zoneYield[z.id]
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
                local clearedAt = tonumber(blitzZoneClearedAt[z.id]) or 0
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
            local heldZone = findZoneById(safeZones, v3State.lastIdleAnticipateZoneId)
            if heldZone then
                local heldEntry = zoneYield[heldZone.id]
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
        local curZ = findZoneById(zones, currentZoneId)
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
        resetBlitzYieldSnapshot()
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
    local nearWitness = zone and zone.position and hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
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

function v3State.getWakeRespawnSec(zoneId)
    return math.clamp(tonumber(v3State.zoneRespawnSec[zoneId]) or tonumber(tracker.waveRespawnIntervals[zoneId]) or 9.0, 6.8, 11.5)
end

function v3State.isSkySiegeZone(zone, bt)
    if not zone then
        return false
    end
    local zoneFs = tonumber(zone.fs) or 0
    local curBt = tonumber(bt) or tonumber(State.getStat("BT")) or 0
    local rh = tonumber(zone.rh)
    if not rh or rh < 1 then
        rh = 5
    end
    local safeMult = math.max(10, rh * 2.0)
    return zoneFs > 0 and curBt <= (zoneFs * safeMult)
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

function v3State.getSkySiegeOrbitPos(centerPos, now, overrideAlt)
    local t = tonumber(now) or os.clock()
    local alt = tonumber(overrideAlt) or tonumber(v3State.SKY_SIEGE_ALT) or 135
    local radius = tonumber(v3State.skySiegeOrbitRadius) or 48
    local angle = (t * 2.2) % (math.pi * 2)
    v3State.skySiegeOrbitAngle = angle
    local rawPos = Vector3.new(
        centerPos.X + math.cos(angle) * radius,
        centerPos.Y + alt,
        centerPos.Z + math.sin(angle) * radius
    )
    if type(Movement.clampToWorldBounds) == "function" then
        local clampedCf = Movement.clampToWorldBounds(CFrame.new(rawPos))
        return clampedCf.Position
    end
    return rawPos
end

function v3State.exitIdleBtDip(now)
    if v3State.idleBtDipActive then
        local t = tonumber(now) or os.clock()
        if (v3State.idleBtDipStartedAt or 0) > 0 then
            v3State.idleBtDipSec = (tonumber(v3State.idleBtDipSec) or 0) + math.max(0, t - v3State.idleBtDipStartedAt)
        end
        v3State.idleBtDipActive = false
        v3State.idleBtDipStartedAt = 0
        v3State.idleBtAreaLabel = nil
    end
end

function v3State.resolveBestZeroDmgBtSpot()
    local areas = Registry.getTrainingAreas("BT")
    if type(areas) ~= "table" or #areas == 0 then
        return nil
    end
    local bt = tonumber(State.getStat("BT")) or 0
    local mq = tonumber(State.getStat("MainQuestNo")) or 0
    local best = nil
    local bestGive = -1
    for _, area in ipairs(areas) do
        if type(area) == "table" and area.verified == true and area.part then
            local req = tonumber(area.reqStat) or tonumber(area.req) or 0
            local reqMq = tonumber(area.reqMainQuest) or tonumber(area.reqMq) or 0
            local dmg = tonumber(area.damage) or tonumber(area.dmg) or 0
            local give = tonumber(area.give) or 0
            local unlocked = (bt >= req) and (mq >= reqMq)
            if unlocked and type(Registry.canUseTrainingArea) == "function" then
                unlocked = Registry.canUseTrainingArea(area, "BT")
            end
            local zeroDmgSafe = (dmg <= 0) or (bt >= (dmg * 10))
            if unlocked and zeroDmgSafe and give >= bestGive then
                bestGive = give
                best = area
            end
        end
    end
    if not best or not best.part then
        return nil
    end
    local pos = best.part.Position
    local cf = best.part.CFrame
    if type(Movement.clampToWorldBounds) == "function" then
        cf = Movement.clampToWorldBounds(cf)
        pos = cf.Position
    end
    return {
        area = best,
        label = tostring(best.label or best.name or "BT Zone"),
        pos = pos,
        cframe = cf,
        give = bestGive,
    }
end

function v3State.isBtSpotSafeFromPlayers(spotPos)
    if not spotPos then
        return false
    end
    if Config.get("surv_prox_farm_enabled") ~= true and Config.get("surv_prox_train_enabled") ~= true then
        return true
    end
    local lp = Players.LocalPlayer
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp and plr.Character then
            local isFriend = (type(State.isFriendCached) == "function" and State.isFriendCached(plr, false)) == true
            local isAlly = (type(KillLogService.isAllySquadMember) == "function" and KillLogService.isAllySquadMember(plr)) == true
            if (not isFriend) and (not isAlly) then
                local pHrp = plr.Character:FindFirstChild("HumanoidRootPart")
                local pHum = plr.Character:FindFirstChildOfClass("Humanoid")
                if pHum and pHum.Health > 0 and pHrp and (pHrp.Position - spotPos).Magnitude <= 160 then
                    return false
                end
            end
        end
    end
    return true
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
        local hazDir = getNearestHazardDir(pos, hazards) or hazards.nearestVec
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
        and hasVisualWitness(myHrp.Position, Config.get("cb_stealth_witness_radius"))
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

    local statusStr = (enabled or (Config.get("cb_auto_finish_safe_index") == true and huntIndexState.status == "Auto-Finish Safe"))
        and tostring(huntIndexState.status or "Farming")
        or "Idle"
    return string.format(
        "<b>Hunt Index:</b> %d/%d Sets | <b>State:</b> %s\n<b>Target:</b> %s",
        completedSets,
        totalSets,
        statusStr,
        targetStr
    )
end

function CombatService.getNextLockedZoneInfo()
    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        return nil
    end
    local highestSafeId = 0
    for _, z in ipairs(zones) do
        local zid = tonumber(z.id) or 0
        if z.isEventZone ~= true and zid < 100 and CombatService.isZoneSafe(z) and zid > highestSafeId then
            highestSafeId = zid
        end
    end
    local nextZone = nil
    for _, z in ipairs(zones) do
        local zid = tonumber(z.id) or 0
        if z.isEventZone ~= true and zid < 100 and zid > highestSafeId and not CombatService.isZoneSafe(z) then
            if not nextZone or zid < (tonumber(nextZone.id) or math.huge) then
                nextZone = z
            end
        end
    end
    if not nextZone then
        return nil
    end

    local fs = tonumber(State.getStat("FS")) or 0
    local bt = tonumber(State.getStat("BT")) or 0
    local pp = tonumber(State.getStat("PP")) or 0
    local dmgMult = State.getDamageMultiplier()
    local zoneFs = tonumber(nextZone.fs) or 0
    local zoneBt = (tonumber(nextZone.bt) or 0) > 0 and tonumber(nextZone.bt) or (tonumber(nextZone.tp) or 0)
    local zonePp = tonumber(nextZone.pp) or 0
    local zoneHp = tonumber(nextZone.hp) or 0
    local protectAlive = Config.get("cb_protect_alive_time") ~= false
    local reqHits = protectAlive and 20 or 12
    local reqStrong = protectAlive and 4 or 3
    local rh = tonumber(nextZone.rh)
    if not rh or rh < 1 then
        rh = 5
    end
    local minHits = math.max(reqHits, reqStrong * rh * 1.2)
    local hpBtRatio = math.max(10, State.getEffectiveMaxHp() / math.max(bt, 1))

    local reqBT = 0
    local tankPct = 100
    if zoneFs > 0 then
        if minHits <= hpBtRatio then
            reqBT = (zoneFs * minHits) / hpBtRatio
        else
            reqBT = math.min(zoneFs * 10, zoneFs * math.sqrt(minHits / hpBtRatio))
        end
        reqBT = math.min(zoneFs * 10, reqBT * 1.015)
        tankPct = (bt > zoneFs * 10 or reqBT <= 0) and 100 or math.clamp(math.floor((bt / reqBT) * 100), 0, 100)
    elseif zoneBt > 0 then
        reqBT = zoneBt * 0.4
        tankPct = math.clamp(math.floor((bt / reqBT) * 100), 0, 100)
    end

    local unlocked = Registry.getUnlockedSkills() or {}
    local hasSpecialZoneSkill = hasUsableSpecialSkillForZone(nextZone, unlocked, false, pp)
    local hasSwordRain = (unlocked.SwordRain == true and zonePp > 0)
    local canUsePp = hasSwordRain or (unlocked.SoulAttack == true and zonePp > 0) or hasSpecialZoneSkill
    local reqPP = 0
    if hasSwordRain then
        reqPP = zonePp
    elseif canUsePp and zonePp > 0 then
        reqPP = zonePp * 10
    end
    local reqFS = (zoneBt > 0) and math.max(zoneBt, (zoneHp > 0) and (zoneHp / (10 * math.max(dmgMult, 1))) or 0) or 0
    local ppPct = (reqPP > 0) and math.clamp(math.floor((pp / reqPP) * 100), 0, 100) or 0
    local fsPct = (reqFS > 0) and math.clamp(math.floor((fs / reqFS) * 100), 0, 100) or 0

    local dpsStat = "PP"
    local dpsCur = pp
    local dpsReq = reqPP
    local dpsPct = ppPct
    if fsPct > ppPct or (reqPP <= 0 and reqFS > 0) then
        dpsStat = "FS"
        dpsCur = fs
        dpsReq = reqFS
        dpsPct = fsPct
    end

    local tankPart = (reqBT > 0)
        and string.format("Tank %d%% (BT %s/%s)", tankPct, State.formatNumber(bt), State.formatNumber(reqBT))
        or string.format("Tank %d%%", tankPct)
    local dpsPart = (dpsReq > 0)
        and string.format("DPS %d%% (%s %s/%s)", dpsPct, dpsStat, State.formatNumber(dpsCur), State.formatNumber(dpsReq))
        or string.format("DPS %d%%", dpsPct)

    local needHint = "(Almost Ready)"
    if tankPct < 100 and dpsPct < 100 then
        needHint = "(Need BT + " .. dpsStat .. ")"
    elseif tankPct < 100 then
        needHint = "(Need BT)"
    elseif dpsPct < 100 then
        needHint = "(Need " .. dpsStat .. ")"
    end
    local zoneId = tonumber(nextZone.id) or 0
    local summaryStr = string.format("Next Locked (Zone %d): %s | %s %s", zoneId, tankPart, dpsPart, needHint)
    return {
        zone = nextZone,
        zoneId = zoneId,
        tankPct = tankPct,
        dpsPct = dpsPct,
        minPct = math.min(tankPct, dpsPct),
        bt = bt,
        reqBT = reqBT,
        dpsStat = dpsStat,
        dpsCur = dpsCur,
        dpsReq = dpsReq,
        needStat = (tankPct < 100 and "BT" or (dpsPct < 100 and dpsStat or nil)),
        summary = summaryStr,
    }
end

function CombatService.getNextLockedZoneReadiness()
    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        return "Monster Zones Loading..."
    end
    local info = CombatService.getNextLockedZoneInfo()
    if not info then
        return "All Monster Zones Safe!"
    end
    return info.summary
end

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
    if Config.get("cb_hunt_index_enabled") == true and activeHuntZoneId ~= nil then
        targetZone = findZoneById(Registry.getMonsterZones(), activeHuntZoneId)
    else
        targetZone = CombatService.selectTargetZone(true)
    end
    local posMode = resolveEffectiveStance(targetZone, unlocked, mode == "Manual", fs, pp)
    local sphereHidden = targetZone ~= nil and shouldSuppressSpherePunch(targetZone, unlocked, mode == "Manual", fs, pp)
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
        if isSkillAllowed(name, unlocked) then
            if name == "SpherePunch" and sphereHidden == true then
                table.insert(activeNames, "Sphere (Hidden)")
            else
                table.insert(activeNames, shortNames[name] or name)
            end
        end
    end
    if isSkillAllowed("SpecialSkills", unlocked) then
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
        local pruneSuffix = (lastBlitzPrunedCount > 0) and string.format(" (%d pruned)", lastBlitzPrunedCount) or ""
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
        elseif lastBlitzPrunedCount > 0 then
            table.insert(
                blocks,
                '<font color="#94A3B8"><b>BLITZ YIELD (SHARDS/HR)</b></font>\n'
                    .. string.format('<font color="#CBD5E1">%d low-yield zone(s) pruned</font>', lastBlitzPrunedCount)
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
        and hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
    then
        return false
    end
    return isPointSafeFromHazards(clusterPos, 30, hazards)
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
            local isFresh = not isMobSoftDead(m.model, nowPick)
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

function v3State.areAllMobsSoftDead(mobs, now)
    if Config.get("cb_predictive_combat") ~= true or isStreamingEnabled() then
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

function v3State.hasFreshLiveMobsInZone(zone, now)
    if not zone then
        return false
    end
    local holdUntil = v3State.preWarpHoldUntil[zone.id]
    if holdUntil ~= nil and now < holdUntil then
        return false
    end
    local mobs = getZoneLiveMonstersByRadius(zone)
    if #mobs == 0 then
        return false
    end
    for _, m in ipairs(mobs) do
        if m and not isMobSoftDead(m.model, now) then
            return true
        end
    end
    return false
end

function v3State.isDualMidpointAllowed(pairKey, zoneA, zoneB, unlocked, now)
    local bench = v3State.dualPerchBench[pairKey]
    if bench and bench.midpointDisabledUntil and now < bench.midpointDisabledUntil then
        return false
    end
    if State.hasFastSkillSpeed() == true then
        return true
    end
    local curPp = tonumber(State.getStat("PP")) or 0
    local _, metaA = v3State.findBestRangedKillSkill(zoneA, unlocked, curPp, { forSniper = false })
    local _, metaB = v3State.findBestRangedKillSkill(zoneB, unlocked, curPp, { forSniper = false })
    local longA = type(metaA) == "table" and (tonumber(metaA.clickRange) or 0) >= 200
    local longB = type(metaB) == "table" and (tonumber(metaB.clickRange) or 0) >= 200
    if longA and longB then
        return true
    end
    if (not isSkillAllowed("SlamHammer", unlocked)) and (not isSkillAllowed("KillingIntent", unlocked)) then
        return true
    end
    return false
end

function v3State.recordDualPerchWave(pairKey, wasMidpoint, elapsedSec, now)
    if not pairKey or type(elapsedSec) ~= "number" or elapsedSec <= 0.1 or elapsedSec > 30 then
        return
    end
    local bench = v3State.dualPerchBench[pairKey]
    if not bench then
        bench = {
            midpointSecSum = 0,
            midpointCount = 0,
            seqSecSum = 0,
            seqCount = 0,
            midpointDisabledUntil = 0,
        }
        v3State.dualPerchBench[pairKey] = bench
    end
    if wasMidpoint then
        bench.midpointSecSum = bench.midpointSecSum + elapsedSec
        bench.midpointCount = bench.midpointCount + 1
    else
        bench.seqSecSum = bench.seqSecSum + elapsedSec
        bench.seqCount = bench.seqCount + 1
    end
    if bench.midpointCount >= 3 then
        local midAvg = bench.midpointSecSum / bench.midpointCount
        local seqAvg = (bench.seqCount >= 3) and (bench.seqSecSum / bench.seqCount) or nil
        if midAvg > 2.2 or (seqAvg ~= nil and midAvg > (seqAvg * 1.05)) then
            bench.midpointDisabledUntil = now + 300
        end
    end
end

function v3State.trySameTickPreWarp(zone, liveMobs, now)
    if Config.get("cb_zone_mode") ~= "Shard Blitz (All Safe)"
        or Config.get("cb_predictive_combat") ~= true
        or isStreamingEnabled()
        or (v3State.sniper and v3State.sniper.activeZoneId == (zone and zone.id))
    then
        return false
    end
    local dp = v3State.dualPerch
    local isDualActive = (dp and dp.activeMidpoint == true and dp.zoneA and dp.zoneB) == true
    local checkMobs = liveMobs
    if isDualActive then
        local combined = {}
        local seen = {}
        for _, m in ipairs(getZoneLiveMonstersByRadius(dp.zoneA)) do
            if m and m.model and not seen[m.model] then
                seen[m.model] = true
                table.insert(combined, m)
            end
        end
        for _, m in ipairs(getZoneLiveMonstersByRadius(dp.zoneB)) do
            if m and m.model and not seen[m.model] then
                seen[m.model] = true
                table.insert(combined, m)
            end
        end
        if #combined == 0 then
            return false
        end
        checkMobs = combined
    end
    if not zone or not v3State.areAllMobsSoftDead(checkMobs, now) then
        return false
    end
    local candidates = v3State.lastBlitzSafeZones
    if type(candidates) ~= "table" or #candidates == 0 then
        return false
    end
    local nextZone = nil
    local nextLiveEma = -1
    local nextLiveId = -1
    local nextUnsampledId = -1
    local nextUnsampled = nil
    for _, cand in ipairs(candidates) do
        local excluded = (cand and cand.id == zone.id)
            or (isDualActive and cand and (cand.id == dp.zoneA.id or cand.id == dp.zoneB.id))
        if cand and (not excluded) and CombatService.isZoneSafe(cand) and not isZoneSidestepped(cand.id, now) then
            if v3State.hasFreshLiveMobsInZone(cand, now) then
                local yEntry = zoneYield[cand.id]
                local ema = (yEntry and (yEntry.samples or 0) > 0 and (yEntry.emaShardsPerSec or 0) > 0) and yEntry.emaShardsPerSec or 0
                local cid = tonumber(cand.id) or 0
                if ema > 0 then
                    if ema > nextLiveEma or (math.abs(ema - nextLiveEma) <= 1e-9 and cid > nextLiveId) then
                        nextLiveEma = ema
                        nextLiveId = cid
                        nextZone = cand
                    end
                elseif cid > nextUnsampledId then
                    nextUnsampledId = cid
                    nextUnsampled = cand
                end
            end
        end
    end
    local preWarpIsWake = false
    if not nextZone then
        nextZone = nextUnsampled
    end
    if not nextZone then
        local wakeDisc = nil
        local wakeDiscId = -1
        local wakeReady = nil
        local wakeReadyEma = -1
        local wakeReadyId = -1
        for _, cand in ipairs(candidates) do
            local excluded = (cand and cand.id == zone.id)
                or (isDualActive and cand and (cand.id == dp.zoneA.id or cand.id == dp.zoneB.id))
            if cand and (not excluded) and CombatService.isZoneSafe(cand) and not isZoneSidestepped(cand.id, now) then
                local yEntry = zoneYield[cand.id]
                local samples = (yEntry and tonumber(yEntry.samples)) or 0
                local lastProbed = tonumber(v3State.lastWakeProbedAt[cand.id]) or 0
                local failedAt = tonumber(v3State.emptyWakeFailedAt[cand.id]) or 0
                local emptyBackoffOk = (failedAt == 0 or (now - failedAt) >= 3.0)
                local clearedAt = tonumber(blitzZoneClearedAt[cand.id]) or 0
                local respawnSec = v3State.getWakeRespawnSec(cand.id)
                local normalCadence = math.max(respawnSec - 0.5, 6.3)
                local cid = tonumber(cand.id) or 0
                if samples < 3 and emptyBackoffOk and (lastProbed == 0 or (now - lastProbed) >= normalCadence) then
                    if cid > wakeDiscId then
                        wakeDiscId = cid
                        wakeDisc = cand
                    end
                elseif emptyBackoffOk
                    and (lastProbed == 0 or (now - lastProbed) >= normalCadence)
                    and ((clearedAt > 0 and (now - clearedAt) >= math.max(respawnSec - 0.6, 6.2)) or (clearedAt == 0 and (lastProbed == 0 or (now - lastProbed) >= normalCadence)))
                then
                    local ema = (yEntry and samples > 0 and (yEntry.emaShardsPerSec or 0) > 0) and yEntry.emaShardsPerSec or 0
                    if ema > wakeReadyEma or (math.abs(ema - wakeReadyEma) <= 1e-9 and cid > wakeReadyId) then
                        wakeReadyEma = ema
                        wakeReadyId = cid
                        wakeReady = cand
                    end
                end
            end
        end
        local wakeTarget = wakeDisc or wakeReady
        if wakeTarget then
            nextZone = wakeTarget
            preWarpIsWake = true
        end
    end
    if not nextZone or not nextZone.position then
        return false
    end
    if isDualActive then
        v3State.preWarpHoldUntil[dp.zoneA.id] = now + 0.85
        v3State.preWarpHoldUntil[dp.zoneB.id] = now + 0.85
        blitzZoneClearedAt[dp.zoneA.id] = now
        blitzZoneClearedAt[dp.zoneB.id] = now
        blitzLastVisitedAt[dp.zoneA.id] = now
        blitzLastVisitedAt[dp.zoneB.id] = now
        v3State.zoneWasEmptyAt[dp.zoneA.id] = now
        v3State.zoneWasEmptyAt[dp.zoneB.id] = now
    else
        v3State.preWarpHoldUntil[zone.id] = now + 0.85
        blitzZoneClearedAt[zone.id] = now
        blitzLastVisitedAt[zone.id] = now
        v3State.zoneWasEmptyAt[zone.id] = now
    end
    v3State.emptyConfirmSinceAt = 0
    v3State.clearDualPerchEmpty()
    local curKills = tonumber(State.mobKills) or 0
    local yieldZoneId = (isDualActive and dp and dp.primaryZoneId)
        or (isDualActive and (blitzYieldState.zoneId == dp.zoneA.id or blitzYieldState.zoneId == dp.zoneB.id) and blitzYieldState.zoneId)
        or (zone and zone.id)
    local killsHere = (zoneVisitState.zoneId == yieldZoneId) and math.max(0, curKills - (zoneVisitState.startKills or curKills)) or 0
    v3State.stashOrRecordPreWarpYield(yieldZoneId, killsHere, now, isDualActive, dp)
    if v3State.dualWavePairKey and (v3State.dualWaveStartAt or 0) > 0 then
        v3State.recordDualPerchWave(v3State.dualWavePairKey, v3State.dualWaveWasMidpoint == true, math.clamp(now - v3State.dualWaveStartAt, 0.1, 30.0), now)
        v3State.dualWaveStartAt = 0
        v3State.dualWavePairKey = nil
        v3State.dualWaveWasMidpoint = false
        if dp then
            dp.waveStartAt = 0
        end
    end
    resetZoneVisitState()
    v3State.preWarpCount = (tonumber(v3State.preWarpCount) or 0) + 1
    if preWarpIsWake then
        v3State.wakeProbeZoneId = nextZone.id
        v3State.wakeProbeStartedAt = now
        v3State.lastWakeProbedAt[nextZone.id] = now
        v3State.lastGlobalWakeAt = now
        v3State.wakeProbeCount = (tonumber(v3State.wakeProbeCount) or 0) + 1
    else
        v3State.wakeProbeZoneId = nil
        v3State.wakeProbeStartedAt = 0
    end
    currentZoneId = nextZone.id
    zoneArrivedAt = 0
    State.setCurrentZone(nextZone.label)
    State.lastPreWarpAt = now
    State.lastPreWarpFromZone = zone and zone.label or nil
    local targetCf
    local nextBt = tonumber(State.getStat("BT")) or 0
    if v3State.isSkySiegeZone(nextZone, nextBt) then
        local perchAlt = (nextBt < (tonumber(nextZone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil
        targetCf = CFrame.new(v3State.getSkySiegeOrbitPos(nextZone.position, now, perchAlt))
    else
        local hoverH = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
        local standPos = nextZone.position + Vector3.new(0, hoverH, 0)
        local hz = getUnsafeNeighborHazards(nextZone)
        if hz and hz.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true then
            local hazDir = getNearestHazardDir(nextZone.position, hz) or hz.nearestVec
            if hazDir then
                local away = Vector3.new(-hazDir.X, 0, -hazDir.Z)
                if away.Magnitude > 0.05 then
                    standPos = standPos + (away.Unit * 20)
                end
            end
        end
        targetCf = CFrame.new(standPos)
    end
    if type(Movement.clampToWorldBounds) == "function" then
        targetCf = Movement.clampToWorldBounds(targetCf)
    end
    Movement.tpTo(targetCf, { skyPlatform = true })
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

local function hasLongRangePerchSkill(zone, unlocked, isManual, fs, pp)
    local zoneFs = tonumber(zone and zone.fs) or 0
    local zoneBt = (zone and zone.bt > 0) and zone.bt or (zone and zone.tp or 0)
    local zonePp = tonumber(zone and zone.pp) or 0
    return (isSkillAllowed("SwordRain", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)))
        or (isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneFs > 0 and fs > zoneFs)))
        or (isSkillAllowed("BulletPunch", unlocked) and (isManual or (zoneBt > 0 and fs > zoneBt)))
        or (isSkillAllowed("Hellfire", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)))
        or canUseSoulAttackInZone(zone, unlocked, isManual, pp)
end

local function resolveDualPerchCandidate(safeZones, activeZone, unlocked, isManual, fs, pp)
    if Config.get("cb_blitz_dual_perch") ~= true or Config.get("cb_zone_mode") ~= "Shard Blitz (All Safe)" then
        return nil
    end
    if type(safeZones) ~= "table" or #safeZones < 2 or not activeZone or not activeZone.position then
        return nil
    end
    local dp = v3State.dualPerch
    local best = nil
    local bestScore = -1
    for i = 1, #safeZones do
        local zA = safeZones[i]
        if zA and zA.position and CombatService.isZoneSafe(zA) then
            for j = i + 1, #safeZones do
                local zB = safeZones[j]
                if zB and zB.position and CombatService.isZoneSafe(zB) and (zA.id == activeZone.id or zB.id == activeZone.id) then
                    local dist = (zA.position - zB.position).Magnitude
                    if dist <= 260 then
                        local idLo = math.min(zA.id, zB.id)
                        local idHi = math.max(zA.id, zB.id)
                        local pairKey = string.format("Z%d_Z%d", idLo, idHi)
                        if not dp.unsupported[pairKey]
                            and hasLongRangePerchSkill(zA, unlocked, isManual, fs, pp)
                            and hasLongRangePerchSkill(zB, unlocked, isManual, fs, pp)
                        then
                            local height = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
                            local mid = (zA.position + zB.position) * 0.5 + Vector3.new(0, height, 0)
                            if type(Movement.clampToWorldBounds) == "function" then
                                mid = Movement.clampToWorldBounds(CFrame.new(mid)).Position
                            end
                            local hazA = getUnsafeNeighborHazards(zA)
                            local hazB = getUnsafeNeighborHazards(zB)
                            local midSafe = isPointSafeFromHazards(mid, 60, hazA) and isPointSafeFromHazards(mid, 60, hazB)
                            if midSafe then
                                local emaA = (zoneYield[zA.id] and zoneYield[zA.id].emaShardsPerSec) or 0
                                local emaB = (zoneYield[zB.id] and zoneYield[zB.id].emaShardsPerSec) or 0
                                local score = (emaA + emaB) + (idHi * 0.001)
                                if score > bestScore then
                                    bestScore = score
                                    best = {
                                        pairKey = pairKey,
                                        zoneA = zA,
                                        zoneB = zB,
                                        midpoint = mid,
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

local function stepGlassCannonSniper(zone, sniperSkillId, meta, liveMobs, hazards)
    endSoulAttack()
    endKillingIntent()
    Movement.setNoclip(false)
    local now = os.clock()
    local sniper = v3State.sniper
    sniper.activeZoneId = zone and zone.id or nil
    sniper.skillId = sniperSkillId
    State.isCombatEngaged = true
    State.combatStance = "Glass-Cannon Sniper"
    maintainCombatDumbbell()

    local hpPct = State.getHpPercent()
    if hpPct < 85 then
        sniper.phase = "Bailout"
        combatRetreating = true
        State.isCombatRetreating = true
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCombatTarget("Sniper Bailout Sky Perch")
        State.setDoing(string.format("Sniper: Bailout HP %.0f%% < 85%%", hpPct), "Combat")
        Watcher.recordAction("SNIPER", string.format("Safety bailout on Zone %s (HP %.0f%% < 85%%)", tostring(zone and zone.id), hpPct))
        return true
    end

    if not isLocalInvisible() then
        sniper.phase = "Cloaking"
        local invisCadence = State.hasFastSkillSpeed() and 0.65 or 0.90
        if (now - (sniper.lastInvisAt or 0)) >= invisCadence then
            sniper.lastInvisAt = now
            State.fireRemote({ "Skill_Invisible" })
        end
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Sniper Cloaking")
        State.setDoing("Sniper: Cloaking for " .. zone.label, "Combat")
        return true
    end

    if Config.get("cb_stealth_mode") == true
        and zone and zone.position
        and hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
    then
        sniper.phase = "WitnessHold"
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Sniper Witness Hold")
        State.setDoing("Sniper: Holding perch (witness in " .. zone.label .. ")", "Combat")
        return true
    end

    if not v3State.isSniperSkillReady(sniperSkillId, meta, now) then
        sniper.phase = "CooldownPerch"
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Sniper Cooldown Perch")
        State.setDoing("Sniper: Cooldown perch (" .. zone.label .. ")", "Combat")
        return true
    end

    local mobs = liveMobs or getActiveZoneLiveMonsters(zone)
    if #mobs == 0 then
        if zone and zone.position then
            if (sniper.probeStartedAt or 0) == 0 then
                sniper.probeStartedAt = now
            end
            if (now - (sniper.probeStartedAt or 0)) <= 0.55 then
                sniper.phase = "Probing"
                local probePos = zone.position + Vector3.new(0, 185, 0)
                if type(Movement.clampToWorldBounds) == "function" then
                    probePos = Movement.clampToWorldBounds(CFrame.new(probePos)).Position
                end
                Movement.tpTo(CFrame.new(probePos), { skyPlatform = true })
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Sniper Probing " .. tostring(zone.name))
                State.setDoing("Sniper: Probing " .. zone.label, "Combat")
                return true
            end
            if (now - (sniper.probeStartedAt or 0)) >= 4.5 then
                sniper.probeStartedAt = now
            end
        end
        sniper.phase = "WaitRespawn"
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Sniper Wait Respawn")
        State.setDoing("Sniper: Waiting in " .. zone.label, "Combat")
        return true
    end
    sniper.probeStartedAt = 0

    local freshMobs = filterPreferNonSoftDead(mobs, now)
    local allSoftDead = true
    for _, m in ipairs(mobs) do
        if m and m.model and not isMobSoftDead(m.model, now) then
            allSoftDead = false
            break
        end
    end
    if allSoftDead then
        sniper.phase = "CooldownPerch"
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Sniper Confirming Kill")
        State.setDoing("Sniper: Confirming kill (" .. zone.label .. ")", "Combat")
        return true
    end

    local hasUnsafeNeighbor = hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
    local targetMob = pickBestSafeMob(freshMobs, State.getHRP(), now, hazards, hasUnsafeNeighbor)
    if not targetMob or not targetMob.hrp or not targetMob.hrp.Parent then
        sniper.phase = "WaitRespawn"
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        return true
    end

    local clickRange = tonumber(meta.clickRange) or 180
    local maxHoriz = math.min(math.max(40, clickRange - 20), 560)
    local perchAlt = math.min(clickRange * 0.78, 460)
    local standOffset = Vector3.new(0, math.min(perchAlt, (meta.isSwordRain == true) and 460 or 260), 0)
    local rawDir = (hazards and hazards.hasHazard and (getNearestHazardDir(targetMob.hrp.Position, hazards) or hazards.nearestVec)) or nil
    local lateral = rawDir and Vector3.new(-rawDir.X, 0, -rawDir.Z) or Vector3.new(1, 0, 0)
    if lateral.Magnitude < 0.05 then
        lateral = Vector3.new(1, 0, 0)
    else
        lateral = lateral.Unit
    end
    local horizDist = math.min(math.max(40, maxHoriz * 0.35), 220)
    local vantagePos = targetMob.hrp.Position + lateral * horizDist + standOffset
    if (vantagePos - targetMob.hrp.Position).Magnitude > maxHoriz then
        local dirVec = (vantagePos - targetMob.hrp.Position).Unit
        vantagePos = targetMob.hrp.Position + dirVec * maxHoriz
    end
    if type(Movement.clampToWorldBounds) == "function" then
        vantagePos = Movement.clampToWorldBounds(CFrame.new(vantagePos)).Position
    end
    Movement.tpTo(CFrame.new(vantagePos), { skyPlatform = true })
    local fired = false
    if meta.isSwordRain == true then
        State.lastLocalSkillCastAt = os.clock()
        fired = fireCombatSkillRemote({ "Skill_SwordRain", targetMob.hrp })
        if fired then
            State.lastSelfProjectileAt = now
            markSkillUsed("SwordRain")
            markAoeSoftDead(mobs, targetMob.hrp.Position, 20, now)
            v3State.recentEngagedMobs[targetMob.model] = now
            sniper.lastStrikeAt = now
            sniper.strikes = (sniper.strikes or 0) + 1
            markSoftDead(targetMob.model, now)
        end
    else
        local cdKey = "Special_" .. tostring(sniperSkillId)
        local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
        local myHrp = State.getHRP()
        if meta.faceTarget == true and myHrp and myHrp.Parent then
            local lookAt = Vector3.new(targetMob.hrp.Position.X, myHrp.Position.Y, targetMob.hrp.Position.Z)
            if (lookAt - myHrp.Position).Magnitude > 0.1 then
                myHrp.CFrame = CFrame.lookAt(myHrp.Position, lookAt)
            end
        end
        local rawSpeed = tonumber(meta.projectileSpeed)
        local aimArg
        local lockSec = nil
        if meta.mode == "Cookie" then
            aimArg = nil
        elseif meta.mode == "Nutcracker" or (rawSpeed and rawSpeed > 0) then
            local dist = myHrp and (myHrp.Position - targetMob.hrp.Position).Magnitude or 0
            local projSpeed = (rawSpeed and rawSpeed > 0) and rawSpeed or 110
            local rawStart = tonumber(meta.startAfter)
            local startAfter = (rawStart and rawStart > 0) and rawStart or 0.31
            local travelSec = math.clamp(startAfter + (dist / projSpeed), 0.1, 2.0)
            local okVel, rawVel = pcall(function()
                return targetMob.hrp.AssemblyLinearVelocity
            end)
            local horizVel = (okVel and typeof(rawVel) == "Vector3")
                and Vector3.new(rawVel.X, 0, rawVel.Z)
                or Vector3.zero
            aimArg = targetMob.hrp.Position + (horizVel * travelSec)
            lockSec = math.clamp(travelSec + 0.35, 0.65, 2.1)
        elseif meta.aimPoint == true then
            aimArg = targetMob.hrp.Position
        else
            aimArg = targetMob.hrp
        end
        State.lastLocalSkillCastAt = os.clock()
        fired = fireCombatSkillRemote({ "Skill_Special", sniperSkillId, aimArg })
        if fired then
            State.lastSelfProjectileAt = now
            lastSkillAt[cdKey] = now
            v3State.lastSpecialCastAt = now
            v3State.lastSpecialKey = srvKey
            v3State.recentEngagedMobs[targetMob.model] = now
            sniper.lastStrikeAt = now
            sniper.strikes = (sniper.strikes or 0) + 1
            local pStat = tostring(meta.powerStat or "PP")
            local pVersus = tostring(meta.powerVersus or "PP")
            local myStat = (pStat == "FS") and State.getStat("FS") or ((pStat == "BT") and State.getStat("BT") or State.getStat("PP"))
            local zoneReq = (pVersus == "BT") and (tonumber(zone.bt) or 0)
                or ((pVersus == "FS") and (tonumber(zone.fs) or 0) or (tonumber(zone.pp) or 0))
            local fullKillRatio = tonumber(meta.fullKillRatio or meta.monsterRatio) or 100
            local canOneShotSpecial = (meta.isDot ~= true)
                and (zoneReq > 0 and myStat > zoneReq * fullKillRatio)
            if canOneShotSpecial then
                if meta.isAoe == true then
                    markAoeSoftDead(mobs, targetMob.hrp.Position, 20, now)
                else
                    markSoftDead(targetMob.model, now, lockSec)
                end
            end
        end
    end
    if not Movement.isAtSkyPerch(80) then
        Movement.tpToSkyPerch({ emergency = true })
    end
    if fired then
        sniper.lastStrikeRetreatAt = now
    end
    sniper.retreats = (sniper.retreats or 0) + 1
    sniper.phase = "Retreated"
    State.setCurrentZone(zone.label)
    State.setCombatTarget("Sniper: " .. tostring(targetMob.displayName))
    State.setDoing("Sniper: " .. tostring(targetMob.displayName) .. " (" .. zone.label .. ")", "Combat")
    return true
end

function CombatService.getSniperStats()
    local now = os.clock()
    local softDeadCount = 0
    if type(v3State.softDeadUntil) == "table" then
        for model, untilAt in pairs(v3State.softDeadUntil) do
            if model and model.Parent and now < untilAt then
                softDeadCount = softDeadCount + 1
            end
        end
    end
    local s = v3State.sniper or {}
    return {
        active = s.activeZoneId ~= nil and s.phase ~= "Idle",
        phase = tostring(s.phase or "Idle"),
        skillId = s.skillId,
        activeZoneId = s.activeZoneId,
        strikes = tonumber(s.strikes) or 0,
        retreats = tonumber(s.retreats) or 0,
        softDeadCount = softDeadCount,
        preWarpCount = tonumber(v3State.preWarpCount) or 0,
        wakeProbeCount = tonumber(v3State.wakeProbeCount) or 0,
        spawnAnticipationCount = tonumber(v3State.spawnAnticipationCount) or 0,
        dualPerchPair = v3State.dualPerch and v3State.dualPerch.pairKey or nil,
        dualPerchMidpoint = (v3State.dualPerch and v3State.dualPerch.activeMidpoint == true) or false,
        dualPerchBench = v3State.dualPerchBench,
        dualPerchUnsupported = v3State.dualPerch and v3State.dualPerch.unsupported or {},
        sphereSuppressed = v3State.lastSphereSuppressed == true,
        kiPassiveTicks = tonumber(v3State.kiPassiveTicks) or 0,
        skySiegeActive = v3State.skySiegeActive == true,
        skySiegeZoneId = v3State.skySiegeZoneId,
        skySiegeAlt = tonumber(v3State.SKY_SIEGE_ALT) or 135,
        skySiegeCooldownPerchAlt = tonumber(v3State.skySiegeCooldownPerchAlt) or 210,
        skySiegeOrbitRadius = tonumber(v3State.skySiegeOrbitRadius) or 48,
        idleBtDipEnabled = Config.get("cb_blitz_idle_bt_dip") == true,
        idleBtDipActive = v3State.idleBtDipActive == true,
        idleBtDipCount = tonumber(v3State.idleBtDipCount) or 0,
        idleBtDipSec = tonumber(v3State.idleBtDipSec) or 0,
        slamReflectBlockedCount = tonumber(v3State.slamReflectBlockedCount) or 0,
    }
end

function CombatService.getSniperCatalog()
    local zones = Registry.getMonsterZones() or {}
    local unlocked = Registry.getUnlockedSkills() or {}
    local curPp = tonumber(State.getStat("PP")) or 0
    local specialList = type(unlocked.SpecialSkills) == "table" and unlocked.SpecialSkills or {}
    local rows = {}
    for _, z in ipairs(zones) do
        if z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and not CombatService.isZoneSafe(z) then
            local zonePp = tonumber(z.pp) or 0
            local skillId, meta = findBestSniperSkill(z, unlocked, curPp)
            local kind = nil
            if skillId then
                kind = (type(meta) == "table" and meta.isSwordRain == true) and "SwordRain" or "SpecialSkill"
            end
            table.insert(rows, {
                zoneId = z.id,
                label = z.label or tostring(z.name or z.id),
                zonePp = zonePp,
                curPp = curPp,
                ppPct = (zonePp > 0) and math.min(999, (curPp / zonePp) * 100) or 0,
                bestSkillId = skillId,
                kind = kind,
                clickRange = type(meta) == "table" and tonumber(meta.clickRange) or nil,
                monsterRatio = type(meta) == "table" and tonumber(meta.monsterRatio) or nil,
                powerStat = type(meta) == "table" and tostring(meta.powerStat or "PP") or nil,
                powerVersus = type(meta) == "table" and tostring(meta.powerVersus or "PP") or nil,
                eligible = CombatService.isZoneSniperEligible(z, true),
                huntSetIncomplete = v3State.isHuntSetIncomplete(z.id),
            })
        end
    end
    return {
        swordRainUnlocked = unlocked.SwordRain == true,
        specialCount = #specialList,
        zones = rows,
    }
end

function CombatService.step()
    if not CombatService.hasActiveWork() then
        endTickSnapshot()
        CombatService.cleanupIfIdle()
        currentZoneId = nil
        sweepZoneId = nil
        blitzZoneClearedAt = {}
        blitzLastVisitedAt = {}
        blitzZoneEnteredAt = 0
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
            endSoulAttack()
            endKillingIntent()
            Movement.setNoclip(false)
            State.isCombatEngaged = false
            State.combatStance = "Idle"
            activeMob = nil
            tracker.stallModel = nil
            zoneArrivedAt = 0
            resetBlitzYieldSnapshot()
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
        endSoulAttack()
        endKillingIntent()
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
        blitzZoneEnteredAt = 0
        resetBlitzYieldSnapshot()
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
        endSoulAttack()
        endKillingIntent()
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
        blitzZoneClearedAt = {}
        blitzLastVisitedAt = {}
        blitzZoneEnteredAt = 0
        zoneArrivedAt = 0
        zoneClearedAt = {}
        resetBlitzYieldSnapshot()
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
            local prevClearedAt = blitzZoneClearedAt[zone.id]
            markZoneSwitched(zone.id)
            if prevClearedAt ~= nil then
                blitzZoneClearedAt[zone.id] = prevClearedAt
            end
        end
        v3State.clearDualPerchEmpty()
        if Config.get("cb_stealth_mode") == true
            and Config.get("cb_stealth_witness_sidestep") == true
            and zone and zone.position
        then
            local witnessRadius = tonumber(Config.get("cb_stealth_witness_radius")) or 450
            if hasVisualWitness(zone.position, witnessRadius) and CombatService.sidestepCurrentZone(45) then
                endSoulAttack()
                endKillingIntent()
                activeMob = nil
                tracker.stallModel = nil
                return true
            end
        end
        endSoulAttack()
        endKillingIntent()
        Movement.setNoclip(false)
        State.isCombatEngaged = false
        State.combatStance = "Idle"
        activeMob = nil
        tracker.stallModel = nil
        v3State.emptyConfirmSinceAt = 0
        zoneArrivedAt = 0
        resetBlitzYieldSnapshot()
        resetZoneVisitState()
        maintainCombatDumbbell()
        local nowIdle = os.clock()
        local nextSpawnIn = nil
        for _, kz in ipairs(v3State.lastBlitzSafeZones or {}) do
            if kz and kz.id then
                local clr = tonumber(blitzZoneClearedAt[kz.id]) or 0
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
        local waitStance = resolveEffectiveStance(zone, (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}, Config.get("cb_skill_mode") == "Manual", (snap and snap.fs) or State.getStat("FS"), (snap and snap.pp) or State.getStat("PP"))
        local idleBt = tonumber(State.getStat("BT")) or 0
        if v3State.isSkySiegeZone(zone, idleBt) then
            v3State.skySiegeActive = true
            v3State.skySiegeZoneId = zone.id
            local idlePerchAlt = (idleBt < (tonumber(zone.fs) or 0)) and v3State.skySiegeCooldownPerchAlt or nil
            Movement.tpTo(CFrame.new(v3State.getSkySiegeOrbitPos(zone.position, nowIdle, idlePerchAlt)), { skyPlatform = true })
        else
            v3State.skySiegeActive = false
            v3State.skySiegeZoneId = nil
            positionNearTarget(zone.position, nil, waitStance, getUnsafeNeighborHazards(zone))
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
                local heldZone = findZoneById(zones, currentZoneId)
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
                local sweepMobs = getFilteredLiveMonsters(sweepZoneId)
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
        endSoulAttack()
        endKillingIntent()
        activeMob = nil
        v3State.closeInActive = false
        local dpCur = v3State.dualPerch
        if dpCur and dpCur.zoneA and dpCur.zoneB and zone.id ~= dpCur.zoneA.id and zone.id ~= dpCur.zoneB.id then
            v3State.clearDualPerchEmpty()
            dpCur.activeMidpoint = false
        end
    end
    if currentZoneId ~= zone.id then
        blitzZoneEnteredAt = os.clock()
        v3State.emptyConfirmSinceAt = 0
        zoneArrivedAt = 0
        resetBlitzYieldSnapshot()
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
            endSoulAttack()
            endKillingIntent()
            activeMob = nil
            tracker.stallModel = nil
            return true
        end
    end

    local hazards = getUnsafeNeighborHazards(zone)
    local isSniperZone = (not CombatService.isZoneSafe(zone)) and CombatService.isZoneSniperEligible(zone, false)
    if isSniperZone then
        local sUnlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
        local sPp = (snap and snap.pp) or State.getStat("PP")
        local sniperSkillId, sniperMeta = findBestSniperSkill(zone, sUnlocked, sPp)
        if sniperSkillId and sniperMeta then
            local sLiveMobs = mobs or getActiveZoneLiveMonsters(zone)
            return stepGlassCannonSniper(zone, sniperSkillId, sniperMeta, sLiveMobs, hazards)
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
            endSoulAttack()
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
                endSoulAttack()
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
    local stance = resolveEffectiveStance(zone, unlocked, isManual, fs, pp)

    if not activeMob then
        local holdSkyPerch = v3State.skySiegeActive and (bt < (tonumber(zone.fs) or 0))
        endSoulAttack()
        endKillingIntent()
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
                local hz = getUnsafeNeighborHazards(zone)
                if hz and hz.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true then
                    local hazDir = getNearestHazardDir(zone.position, hz) or hz.nearestVec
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
        local respawnCd = tracker.respawnIntervals[zone.id] or BLITZ_RESPAWN_COOLDOWN
        if zoneClearedAt[zone.id] ~= nil and (now - zoneClearedAt[zone.id]) >= respawnCd then
            zoneClearedAt[zone.id] = nil
        end
        if isBlitzMode and (reason == "shard_blitz" or reason == "shard_blitz_fill") and blitzZoneClearedAt[zone.id] ~= nil then
            if (now - blitzZoneClearedAt[zone.id]) >= respawnCd then
                blitzZoneClearedAt[zone.id] = nil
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
                snapshotBlitzZoneArrival(zone.id, now)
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
                recordBlitzZoneYield(zone.id, now)
                blitzZoneClearedAt[zone.id] = now
                blitzLastVisitedAt[zone.id] = now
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
                    blitzZoneClearedAt[v3State.dualPerch.zoneA.id] = now
                    blitzZoneClearedAt[v3State.dualPerch.zoneB.id] = now
                    blitzLastVisitedAt[v3State.dualPerch.zoneA.id] = now
                    blitzLastVisitedAt[v3State.dualPerch.zoneB.id] = now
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
    if blitzZoneClearedAt[zone.id] or v3State.zoneWasEmptyAt[zone.id] then
        local emptyAt = v3State.zoneWasEmptyAt[zone.id] or blitzZoneClearedAt[zone.id]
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
    blitzZoneClearedAt[zone.id] = nil
    v3State.emptyWakeFailedAt[zone.id] = nil
    if zoneVisitState.zoneId ~= zone.id then
        zoneVisitState.zoneId = zone.id
        zoneVisitState.startKills = tonumber(State.mobKills) or 0
    end
    if zoneArrivedAt == 0 then
        snapshotBlitzZoneArrival(zone.id, os.clock())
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
        and resolveDualPerchCandidate(v3State.lastBlitzSafeZones, primaryZone, unlocked, isManual, fs, pp)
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
                hazards = getUnsafeNeighborHazards(zone)
                hasUnsafeNeighbor = hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
                v3State.skySiegeActive = v3State.isSkySiegeZone(zone, bt)
                v3State.skySiegeZoneId = v3State.skySiegeActive and zone.id or nil
                stance = resolveEffectiveStance(zone, unlocked, isManual, fs, pp)
            end
            local dmgMultDual = (v3State.tickSnapshot and v3State.tickSnapshot.dmgMult) or State.getDamageMultiplier()
            local rangedOneShotPair = v3State.canRangedOneShotZone(activeDualPair.zoneA, unlocked, isManual, fs, pp, dmgMultDual)
                and v3State.canRangedOneShotZone(activeDualPair.zoneB, unlocked, isManual, fs, pp, dmgMultDual)
            local kiA = shouldSnapKiCluster(pickKiClusterPos(mobsA, 26), resolveEffectiveStance(activeDualPair.zoneA, unlocked, isManual, fs, pp), activeDualPair.zoneA, unlocked, pp, getUnsafeNeighborHazards(activeDualPair.zoneA))
            local kiB = shouldSnapKiCluster(pickKiClusterPos(mobsB, 26), resolveEffectiveStance(activeDualPair.zoneB, unlocked, isManual, fs, pp), activeDualPair.zoneB, unlocked, pp, getUnsafeNeighborHazards(activeDualPair.zoneB))
            local slamA = (not v3State.isSkySiegeZone(activeDualPair.zoneA, State.getStat("BT"))) and isSkillAllowed("SlamHammer", unlocked) and (tonumber(activeDualPair.zoneA.fs) or 0) > 0 and fs > (tonumber(activeDualPair.zoneA.fs) or 0)
            local slamB = (not v3State.isSkySiegeZone(activeDualPair.zoneB, State.getStat("BT"))) and isSkillAllowed("SlamHammer", unlocked) and (tonumber(activeDualPair.zoneB.fs) or 0) > 0 and fs > (tonumber(activeDualPair.zoneB.fs) or 0)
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
    local clusterPos = pickBestClusterPos(liveMobs, 30)
    local kiClusterPos = pickKiClusterPos(getActiveZoneLiveMonsters(primaryZone), 26)
    local primaryStance = resolveEffectiveStance(primaryZone, unlocked, isManual, fs, pp)

    local aimPos = activeMob.hrp.Position
    local anchorCf = nil
    if activeDualPair and useMidpointPerch and activeDualPair.midpoint and not DodgeService.isMobBlinking() then
        Movement.setNoclip(false)
        anchorCf = CFrame.new(activeDualPair.midpoint)
        Movement.tpTo(anchorCf, { skyPlatform = true })
    elseif shouldSnapKiCluster(kiClusterPos, primaryStance, primaryZone, unlocked, pp, getUnsafeNeighborHazards(primaryZone)) then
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

    local skillsFired, hazardVetoed = attackMob(activeMob, zone, clusterPos, stance, liveMobs, hazards)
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
            endSoulAttack()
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

function CombatService.getBlitzYieldSummary()
    local summary = {}
    for zId, entry in pairs(zoneYield) do
        if type(entry) == "table" and (entry.samples or 0) > 0 then
            table.insert(summary, {
                zoneId = zId,
                samples = entry.samples,
                shardsPerHr = math.floor((entry.emaShardsPerSec or 0) * 3600 + 0.5),
                waveRespawnSec = tracker.waveRespawnIntervals[zId] and (math.floor(tracker.waveRespawnIntervals[zId] * 10) / 10) or nil,
            })
        end
    end
    table.sort(summary, function(a, b)
        return a.zoneId < b.zoneId
    end)
    return summary
end

function CombatService.getChristmasEventPilotStatus()
    local xp = v3State.xmasPilot or {}
    return {
        active = xp.active == true,
        status = tostring(xp.status or "Idle"),
        trace = tostring(xp.trace or "Christmas Krampus"),
        kills = tonumber(xp.kills) or 0,
        killsReq = tonumber(xp.killsReq) or 0,
        armorOwned = tonumber(xp.armorOwned) or 0,
        armorTotal = tonumber(xp.armorTotal) or 5,
    }
end

function CombatService.stepChristmasEventPilot()
    local xp = v3State.xmasPilot
    if not xp then
        xp = { active = false, status = "Idle", trace = "Christmas Krampus", kills = 0, killsReq = 0, armorOwned = 0, armorTotal = 5, lastClaimAt = 0, lastQuestCheckAt = 0, lastIndexClaimAt = 0 }
        v3State.xmasPilot = xp
    end
    if Config.get("event_xmas_auto_enabled") ~= true then
        xp.active = false
        xp.status = "Idle"
        return false
    end

    local now = os.clock()
    local evSnap = Registry.getLiveEventsSnapshot() or {}
    local krampusQuest = nil
    for _, q in ipairs(evSnap.quests or {}) do
        if q.id == "Xmas2026Step3Quest" or string.find(string.lower(tostring(q.name or "")), "krampus", 1, true) then
            krampusQuest = q
            break
        end
    end

    local kills = 0
    local killsReq = 0
    if krampusQuest and type(krampusQuest.goals) == "table" then
        for _, g in ipairs(krampusQuest.goals) do
            if g.kind == "Monster" or string.upper(tostring(g.monster or "")) == "KRAMPUS" then
                kills = tonumber(g.current) or 0
                killsReq = tonumber(g.req) or 0
                break
            end
        end
    end

    local set101 = nil
    for _, s in ipairs(Registry.getHuntIndexStatus() or {}) do
        if tonumber(s.id) == 101 then
            set101 = s
            break
        end
    end
    local armorOwned = set101 and (tonumber(set101.owned) or 0) or 0
    local armorTotal = set101 and (tonumber(set101.total) or 5) or 5
    local armorClaimed = set101 and set101.claimed == true or false

    xp.active = true
    xp.kills = kills
    xp.killsReq = killsReq
    xp.armorOwned = armorOwned
    xp.armorTotal = armorTotal

    if krampusQuest and krampusQuest.started == true and krampusQuest.claimed ~= true and (krampusQuest.readyToClaim == true or krampusQuest.allMet == true) then
        if (now - (xp.lastClaimAt or 0)) >= 5.0 then
            xp.lastClaimAt = now
            pcall(QuestService.claimSpecialQuestNow, krampusQuest.id)
        end
        xp.status = "Claiming Krampus Quest"
        xp.trace = "Claiming Nutcracker / Tokens"
        State.setDoing("Christmas Event: Claiming Krampus Quest", "Combat")
        return true
    end

    if set101 and armorTotal > 0 and armorOwned >= armorTotal and not armorClaimed then
        if (now - (xp.lastIndexClaimAt or 0)) >= 2.0 then
            xp.lastIndexClaimAt = now
            pcall(QuestService.claimIndexSetsNow)
            pcall(QuestService.claimCollectionsNow)
        end
        xp.status = string.format("Claiming Set 101 (%d/%d)", armorOwned, armorTotal)
        xp.trace = "Claiming Krampus Armor Set 101"
        State.setDoing("Christmas Event: Claiming Set 101", "Combat")
        return true
    end

    local needKills = (krampusQuest ~= nil and krampusQuest.started == true and krampusQuest.claimed ~= true and krampusQuest.readyToClaim ~= true and krampusQuest.allMet ~= true and (killsReq == 0 or kills < killsReq))
    local needArmor = (Config.get("event_xmas_farm_armor") == true and set101 ~= nil and (not armorClaimed or armorOwned < armorTotal))

    if (not needKills) and (not needArmor) then
        if krampusQuest ~= nil and krampusQuest.started ~= true and krampusQuest.claimed ~= true then
            xp.active = false
            xp.status = "Locked (49 TC)"
            xp.trace = "Krampus Quest Locked (49 TC)"
            setConfigAndSync("event_xmas_auto_enabled", false)
            CombatService.cleanupIfIdle()
            Watcher.recordAction("EVENT", "Christmas Event Pilot stopped: Krampus Quest locked (49 TC) and armor farming disabled/complete")
            if type(notifier) == "function" then
                pcall(notifier, "Christmas Event", "Krampus Quest locked (49 TC); armor farming disabled/complete", 4, "alert-triangle")
            end
            return false
        end
        xp.active = false
        xp.status = "Complete"
        xp.trace = "Complete (Returned)"
        setConfigAndSync("event_xmas_auto_enabled", false)
        CombatService.cleanupIfIdle()
        Watcher.recordAction("EVENT", "Christmas Event Pilot complete! Returning to Frost Wraith / Training")
        if type(notifier) == "function" then
            pcall(notifier, "Christmas Event", "Krampus tasks complete! Returned to Frost Wraith / Training", 4, "check")
        end
        return false
    end

    local zones = Registry.getMonsterZones() or {}
    local zone101 = findZoneById(zones, 101)
    if not zone101 then
        xp.status = "Waiting for Zone 101"
        xp.trace = "Zone 101 not found"
        State.setDoing("Christmas Event: Waiting for Zone 101", "Combat")
        return false
    end

    local parts = {}
    if needKills then
        table.insert(parts, string.format("Kills %d/%d", kills, killsReq))
    end
    if needArmor then
        table.insert(parts, string.format("Armor %d/%d", armorOwned, armorTotal))
    end
    local summary = table.concat(parts, " | ")
    xp.status = summary
    xp.trace = "Krampus (" .. summary .. ")"

    local zone101Unsafe = false
    local snap = beginTickSnapshot()
    local okRun, errRun = pcall(function()
        if v3State.remoteConn == nil then
            v3State.ensureRemoteEventBound()
        end
        if Config.get("cb_hp_retreat_enabled") == true then
            local hpPct = State.getHpPercent()
            local nowHp = os.clock()
            local retreatPct = tonumber(Config.get("cb_hp_retreat_pct")) or 25
            local returnPct = math.max(retreatPct + 10, tonumber(Config.get("cb_hp_return_pct")) or 95)
            if v3State.lastHpPct ~= nil and (nowHp - (v3State.lastHpAt or 0)) <= 2.0 and (v3State.lastHpPct - hpPct) >= 25 and hpPct <= math.max(retreatPct, 65) then
                v3State.burstShieldUntil = nowHp + 3.0
                if not combatRetreating then
                    combatRetreating = true
                    Watcher.recordAction("HP_RETREAT", string.format("Xmas burst drop %.0f%% -> %.0f%% (Sky Perch shield)", v3State.lastHpPct, hpPct))
                end
            end
            if v3State.lastHpPct == nil or hpPct > v3State.lastHpPct or (nowHp - (v3State.lastHpAt or 0)) > 2.0 then
                v3State.lastHpPct = hpPct
                v3State.lastHpAt = nowHp
            end
            if not combatRetreating and hpPct <= retreatPct then
                combatRetreating = true
                Watcher.recordAction("HP_RETREAT", string.format("Xmas HP %.0f%% <= %d%%", hpPct, retreatPct))
            elseif combatRetreating and hpPct >= returnPct and nowHp >= (v3State.burstShieldUntil or 0) then
                combatRetreating = false
                Watcher.recordAction("HP_RETURN", string.format("Xmas HP %.0f%% >= %d%%", hpPct, returnPct))
            end
            State.isCombatRetreating = combatRetreating
            if combatRetreating then
                endSoulAttack()
                endKillingIntent()
                Movement.setNoclip(false)
                State.isCombatEngaged = false
                State.combatStance = "Idle"
                activeMob = nil
                tracker.stallModel = nil
                if not Movement.isAtSkyPerch(80) then
                    Movement.tpToSkyPerch({ emergency = true })
                end
                xp.status = string.format("HP Retreat %.0f%%/%d%%", hpPct, returnPct)
                xp.trace = "Krampus HP Retreat (Sky Perch)"
                State.setCombatTarget("Xmas Sky Perch Regen")
                State.setDoing(string.format("Christmas Event: Sky Perch Regen (HP %.0f%%/%d%%)", hpPct, returnPct), "Combat")
                return
            end
        else
            combatRetreating = false
            State.isCombatRetreating = false
            v3State.burstShieldUntil = 0
        end
        if not CombatService.isZoneSafe(zone101) then
            zone101Unsafe = true
            xp.status = "Zone 101 Unsafe"
            xp.trace = "Zone 101 Unsafe (Yielding)"
            State.setDoing("Christmas Event: Zone 101 unsafe (training?)", "Combat")
            return
        end
        if currentZoneId ~= 101 then
            endSoulAttack()
            endKillingIntent()
            activeMob = nil
            tracker.stallModel = nil
            currentZoneId = 101
            zoneArrivedAt = 0
            v3State.emptyConfirmSinceAt = 0
        end
        local unlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
        local isManual = Config.get("cb_skill_mode") == "Manual"
        local fs = (snap and snap.fs) or State.getStat("FS")
        local bt = (snap and snap.bt) or State.getStat("BT")
        local pp = (snap and snap.pp) or State.getStat("PP")
        local stance = resolveEffectiveStance(zone101, unlocked, isManual, fs, pp)
        local hazards = getUnsafeNeighborHazards(zone101)
        local mobs = getActiveZoneLiveMonsters(zone101)
        local mob = pickBestSafeMob(mobs, State.getHRP(), now, hazards, hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true)
        if not mob then
            endSoulAttack()
            endKillingIntent()
            State.isCombatEngaged = false
            State.combatStance = "Idle"
            tracker.stallModel = nil
            positionNearTarget(zone101.position, nil, stance, hazards, false, false)
            State.setCurrentZone(zone101.label)
            State.setCombatTarget("Krampus Respawn")
            State.setDoing("Christmas Event: Krampus (" .. summary .. ")", "Combat")
            return
        end
        local nowStall = os.clock()
        local curHp = (mob.humanoid and mob.humanoid.Health) or mob.health or 0
        local myChar = State.getCharacter()
        if myChar and myChar:FindFirstChildOfClass("ForceField") then
            tracker.stallLastDmgAt = nowStall
        elseif tracker.stallModel ~= mob.model then
            tracker.stallModel = mob.model
            tracker.stallLastHp = curHp
            tracker.stallLastDmgAt = nowStall
        elseif curHp < ((tracker.stallLastHp or curHp) - 0.5) then
            tracker.stallLastHp = curHp
            tracker.stallLastDmgAt = nowStall
        elseif (nowStall - tracker.stallLastDmgAt) >= STALL_WATCHDOG_SEC then
            tracker.blacklistUntil[mob.model] = nowStall + STALL_BLACKLIST_SEC
            Watcher.recordAction("COMBAT", "Xmas stall watchdog blacklisted " .. tostring(mob.displayName) .. " (10s)")
            endSoulAttack()
            activeMob = nil
            tracker.stallModel = nil
            return
        end
        activeMob = mob
        State.isCombatEngaged = true
        State.combatStance = stance
        TrainService.unequipTrainingLocks()
        TrainService.unequipChainIfNeeded()
        maintainCombatDumbbell()
        local clusterPos = pickBestClusterPos(mobs, 30)
        positionNearTarget(mob.hrp.Position, mob, stance, hazards, false, false)
        local liveHp = (mob.humanoid and mob.humanoid.Health) or mob.health or 0
        local liveMaxHp = (mob.humanoid and mob.humanoid.MaxHealth) or mob.maxHealth or 0
        State.setCurrentZone(zone101.label)
        State.setCombatTarget(string.format("%s (%s/%s)", tostring(mob.displayName), State.formatNumber(liveHp), State.formatNumber(liveMaxHp)))
        State.setDoing("Christmas Event: Krampus (" .. summary .. ")", "Combat")
        attackMob(mob, zone101, clusterPos, stance, mobs, hazards)
    end)
    endTickSnapshot()
    if zone101Unsafe then
        CombatService.cleanupIfIdle()
        return false
    end
    if not okRun then
        Watcher.recordRuntimeError("xmas_pilot", errRun)
    end
    return true
end

function CombatService.getSkillCooldownStrip()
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

function CombatService.resetBlitzYield()
    zoneYield = {}
    lastBlitzPrunedCount = 0
    resetBlitzYieldSnapshot()
    resetZoneVisitState()
end

function CombatService.destroy()
    endSoulAttack()
    endKillingIntent()
    Movement.setNoclip(false)
    State.isCombatEngaged = false
    State.combatStance = "Idle"
    combatRetreating = false
    State.isCombatRetreating = false
    State.isSoulAttacking = false
    activeMob = nil
    activeHuntZoneId = nil
    currentZoneId = nil
    sweepZoneId = nil
    blitzZoneClearedAt = {}
    blitzLastVisitedAt = {}
    zoneYield = {}
    lastBlitzPrunedCount = 0
    resetBlitzYieldSnapshot()
    resetZoneVisitState()
    blitzZoneEnteredAt = 0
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
