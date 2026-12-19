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
    recentEngagedMobs = {},
    countedDeaths = {},
    lastHpPct = nil,
    lastHpAt = 0,
    burstShieldUntil = 0,
    hazardStallSinceAt = 0,
}
local tracker = {
    initialized = false,
    conns = {},
    mobConns = {},
    lastDeathAt = {},
    respawnIntervals = {},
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
        return EMPTY_CONFIRM_SEC
    end
    local killsHere = (tonumber(State.mobKills) or 0) - (zoneVisitState.startKills or 0)
    local waveSize = tracker.zoneWaveSize[zoneId] or 0
    if killsHere > 0 and waveSize > 0 and killsHere >= waveSize then
        return 0.05
    end
    if killsHere > 0 then
        return 0.12
    end
    return EMPTY_CONFIRM_SEC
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
    local dt = math.min(60, math.max(1.0, (now or os.clock()) - blitzYieldState.startAt))
    local dShards = math.max(0, curShards - blitzYieldState.startShards)
    local instRate = dShards / dt
    local entry = zoneYield[zoneId]
    if not entry then
        entry = {
            samples = 0,
            emaShardsPerSec = 0,
            emaClearSec = 0,
            totalShards = 0,
            totalSec = 0,
        }
        zoneYield[zoneId] = entry
    end
    if entry.samples == 0 then
        entry.emaShardsPerSec = instRate
        entry.emaClearSec = dt
    else
        entry.emaShardsPerSec = (0.35 * instRate) + (0.65 * entry.emaShardsPerSec)
        entry.emaClearSec = (0.35 * dt) + (0.65 * (entry.emaClearSec or dt))
    end
    entry.samples = entry.samples + 1
    entry.totalShards = entry.totalShards + dShards
    entry.totalSec = entry.totalSec + dt
    resetBlitzYieldSnapshot()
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

local function canSwitchZone()
    local cd = (Config.get("cb_zone_mode") == "Shard Blitz (All Safe)") and BLITZ_ZONE_SWITCH_COOLDOWN or ZONE_SWITCH_COOLDOWN
    return (os.clock() - lastZoneSwitchAt) >= (cd + zoneSwitchJitter)
end

local function hasNonAllyPlayerInServer()
    local allowFriends = Config.get("surv_prox_farm_allow_friends") == true
    local allowSquad = Config.get("surv_prox_farm_allow_squad") == true
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer
            and not (allowFriends and State.isFriendCached(plr, false))
            and not (allowSquad and KillLogService.isAllySquadMember(plr))
        then
            return true
        end
    end
    return false
end

local function maintainCombatDumbbell()
    if Config.get("cb_hold_dumbbell") == true or State.isDumbbellMobSync == true then
        TrainService.ensureCombatDumbbellNonBlocking()
        if State.isDumbbellMobSync == true then
            TrainService.syncActiveTrainMetadata("FS", nil)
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

local function pruneBlacklist(now)
    for model, untilAt in pairs(tracker.blacklistUntil) do
        if not model or not model.Parent or now >= untilAt then
            tracker.blacklistUntil[model] = nil
        end
    end
end

local function getFilteredLiveMonsters(zoneId)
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
    local out = {
        hasHazard = false,
        centers = {},
        mobs = {},
        nearestVec = nil,
    }
    if not zone or not zone.position then
        return out
    end
    local zones = Registry.getMonsterZones()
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
        out.nearestVec = getNearestHazardDir(zone.position, out)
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

local function isShotSafeFromHazards(originPos, aimPos, splashRadius, hazards)
    if not hazards or not hazards.hasHazard or Config.get("cb_avoid_unsafe_neighbor") ~= true then
        return true
    end
    if not aimPos then
        return true
    end
    if not isPointSafeFromHazards(aimPos, splashRadius, hazards) then
        return false
    end
    if originPos then
        local dir = aimPos - originPos
        local dist = dir.Magnitude
        if dist > 0.01 then
            local unitDir = dir / dist
            local horizDist = Vector3.new(dir.X, 0, dir.Z).Magnitude
            local maxT = (horizDist <= 8 and originPos.Y >= aimPos.Y + 14) and (dist + 6) or (dist + 180)
            if unitDir.Y < -0.01 then
                local groundT = (aimPos.Y - 10 - originPos.Y) / unitDir.Y
                if groundT > dist and groundT < maxT then
                    maxT = groundT
                end
            end
            local segB = originPos + unitDir * maxT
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
    return true
end

local function getActiveZoneLiveMonsters(zone)
    local now = os.clock()
    pruneBlacklist(now)
    local hrp = State.getHRP()
    local myPos = (hrp and hrp.Parent) and hrp.Position or nil
    local zones = Registry.getMonsterZones()
    local raw = Registry.getLiveMonstersInZoneOrRadius(zone, ZONE_CLEAR_RADIUS, myPos, PLAYER_NEAR_MOB_RADIUS)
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
    local now = os.clock()
    pruneBlacklist(now)
    local zones = Registry.getMonsterZones()
    local raw = Registry.getLiveMonstersInZoneOrRadius(zone, ZONE_CLEAR_RADIUS, nil, 0)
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

function CombatService.init()
    if tracker.initialized then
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
    end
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
    local zonePp = tonumber(zone.pp) or 0
    local usable = false
    local canOneShot = false
    for _, skillId in ipairs(unlocked.SpecialSkills) do
        local meta = Registry.getSpecialSkillMeta(skillId)
        if meta.monsters == true then
            local ratio = tonumber(meta.monsterRatio) or 100
            if isManual or zonePp <= 0 or pp > (zonePp * ratio) then
                usable = true
                if meta.mode == "Reap" or meta.mode == "Burn" then
                    canOneShot = true
                    break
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
    local fs = State.getStat("FS")
    local bt = State.getStat("BT")
    local pp = State.getStat("PP")
    local dmgMult = State.getDamageMultiplier()
    local unlocked = Registry.getUnlockedSkills()
    local hasUsableFS = unlocked.SlamHammer
        or unlocked.SpherePunch
        or unlocked.BulletPunch
        or unlocked.Punch
    local zoneBt = (zone.bt > 0) and zone.bt or zone.tp
    local zoneFs = tonumber(zone.fs) or 0
    local zonePp = tonumber(zone.pp) or 0
    local zoneHp = tonumber(zone.hp) or 0
    local hasSpecialZoneSkill, canSpecialMelt = hasUsableSpecialSkillForZone(zone, unlocked, false, pp)
    local canOneHitPP = (unlocked.SoulAttack and zonePp > 0 and (pp * dmgMult) >= (zonePp * 111))
        or (unlocked.SwordRain and zonePp > 0 and (pp * dmgMult) >= (zonePp * 25))
        or canSpecialMelt
    local canOneHitFS = ((zoneHp > 0 and (fs * dmgMult) >= zoneHp)
        or (unlocked.SlamHammer and zoneBt > 0 and zoneHp > 0 and fs > zoneBt and zoneHp <= fs * 0.8 * 4 * dmgMult)) and hasUsableFS
    local protectAlive = Config.get("cb_protect_alive_time") ~= false
    local canPP = (unlocked.SoulAttack and (zonePp > 0) and (pp >= zonePp * 10)) or hasSpecialZoneSkill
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
        local myMaxHp = State.getEffectiveMaxHp()
        local hitsToDie = (mobDmg <= 0) and math.huge or (myMaxHp / mobDmg)
        local rh = tonumber(zone.rh)
        if not rh or rh < 1 then
            rh = 5
        end
        local strongestHitsToDie = (hitsToDie == math.huge) and math.huge or (hitsToDie / (rh * 1.2))
        if protectAlive then
            safePP = canPP and (hitsToDie > 20) and (strongestHitsToDie >= 4)
            safeFS = (zoneBt > 0) and (fs >= zoneBt) and (hitsToDie > 20) and (strongestHitsToDie >= 4) and hasUsableFS
        else
            local minHitsPP = canOneHitPP and 6 or 12
            local minHitsFS = canOneHitFS and 6 or 15
            local minStrongPP = canOneHitPP and 2 or 3
            local minStrongFS = canOneHitFS and 2 or 3
            safePP = canPP and (hitsToDie >= minHitsPP) and (strongestHitsToDie >= minStrongPP)
            safeFS = (zoneBt > 0) and (fs >= zoneBt) and (hitsToDie >= minHitsFS) and (strongestHitsToDie >= minStrongFS) and hasUsableFS
        end
    else
        safePP = canPP
        safeFS = (zoneBt > 0) and (fs >= zoneBt) and (bt >= zoneBt * 0.4) and hasUsableFS
    end
    if safeFS and (not canOneHitFS) and zoneHp > 0 and (zoneHp / math.max(fs * dmgMult, 1)) > 10 then
        safeFS = false
    end
    return safePP or safeFS
end

function CombatService.hasActiveWork()
    if Config.get("cb_enabled") == true or Config.get("cb_hunt_index_enabled") == true or State.isDumbbellMobSync == true then
        return true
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
    local allowFriends = Config.get("surv_prox_farm_allow_friends") == true
    local allowSquad = Config.get("surv_prox_farm_allow_squad") == true
    local nearestPlr = nil
    local nearestDist = r
    for _, plr in ipairs(Players:GetPlayers()) do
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
    if nearestPlr ~= nil then
        return true, nearestPlr
    end
    return false, nil
end

local function pruneBlitzSafeZones(safeZones)
    if Config.get("cb_blitz_adaptive_yield") ~= true or Config.get("cb_blitz_prune_low_yield") ~= true then
        return safeZones, 0
    end
    if #safeZones <= 2 then
        return safeZones, 0
    end
    local topZoneEma = 0
    local topZoneId = nil
    local sampled = {}
    for _, z in ipairs(safeZones) do
        local entry = zoneYield[z.id]
        if entry and (entry.samples or 0) >= 3 then
            table.insert(sampled, { zone = z, entry = entry })
            if (entry.emaShardsPerSec or 0) > topZoneEma then
                topZoneEma = entry.emaShardsPerSec
                topZoneId = z.id
            end
        end
    end
    if topZoneEma <= 0 then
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
    local topZoneRespawnCd = (topZoneId and tracker.respawnIntervals[topZoneId]) or BLITZ_RESPAWN_COOLDOWN
    local cycleDur = 0
    local neededCount = 0
    for _, item in ipairs(sampled) do
        cycleDur = cycleDur + (item.entry.emaClearSec or 2.0) + 0.6
        neededCount = neededCount + 1
        if cycleDur >= topZoneRespawnCd then
            break
        end
    end
    local minKeep = math.clamp(neededCount, 2, 3)

    local threshold = topZoneEma * 0.25
    local pruned = {}
    local dropped = {}
    local prunedCount = 0
    for _, z in ipairs(safeZones) do
        local entry = zoneYield[z.id]
        if entry and (entry.samples or 0) >= 3 and (entry.emaShardsPerSec or 0) < threshold then
            prunedCount = prunedCount + 1
            table.insert(dropped, z)
        else
            table.insert(pruned, z)
        end
    end
    if #pruned < minKeep and #dropped > 0 then
        table.sort(dropped, function(a, b)
            local ea = zoneYield[a.id]
            local eb = zoneYield[b.id]
            local emaA = (ea and ea.emaShardsPerSec) or -1
            local emaB = (eb and eb.emaShardsPerSec) or -1
            if emaA ~= emaB then
                return emaA > emaB
            end
            return (tonumber(a.id) or 0) > (tonumber(b.id) or 0)
        end)
        for _, z in ipairs(dropped) do
            if #pruned >= minKeep then
                break
            end
            table.insert(pruned, z)
            prunedCount = math.max(0, prunedCount - 1)
        end
    end
    return pruned, prunedCount
end

function CombatService.selectTargetZone(readOnly)
    local zones = Registry.getMonsterZones()
    if #zones == 0 then
        return nil, "no_zones"
    end

    local trMode = Config.get("tr_mode")
    if Config.get("tr_enabled") == true
        and (trMode == "Main Quest Auto" or trMode == "Quest Priority Auto" or trMode == "Main Quest Only")
        and Config.get("cb_quest_override") == true
    then
        local qZoneId = CombatService.getQuestMobZoneId()
        if qZoneId then
            local qz = findZoneById(zones, qZoneId)
            if qz and CombatService.isZoneSafe(qz) then
                return qz, "quest"
            end
        end
    end

    if Config.get("cb_hunt_index_enabled") == true then
        return resolveHuntIndexTarget(zones, readOnly)
    elseif not readOnly then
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
        local now = os.clock()
        local minZone = math.max(1, tonumber(Config.get("cb_sweep_min_zone")) or 1)
        local safeZones = {}
        for i = #zones, 1, -1 do
            local z = zones[i]
            if z.id >= minZone and CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, now) then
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
        end
        local hrp = State.getHRP()
        local currentZone = (currentZoneId ~= nil) and findZoneById(zones, currentZoneId) or nil
        if currentZone and CombatService.isZoneSafe(currentZone) and not isZoneSidestepped(currentZone.id, now) and blitzZoneClearedAt[currentZone.id] == nil then
            if #getActiveZoneLiveMonsters(currentZone) > 0 then
                if not isStreamingEnabled() and Config.get("cb_blitz_adaptive_yield") == true and canSwitchZone() then
                    local curYield = zoneYield[currentZone.id]
                    if curYield and (curYield.samples or 0) >= 2 and (curYield.emaShardsPerSec or 0) > 0 then
                        local bestInterrupt = nil
                        local bestInterruptEma = curYield.emaShardsPerSec * 2.0
                        for _, z in ipairs(safeZones) do
                            if z.id ~= currentZone.id then
                                local zYield = zoneYield[z.id]
                                if zYield and (zYield.samples or 0) >= 2 and (zYield.emaShardsPerSec or 0) >= bestInterruptEma then
                                    if #getZoneLiveMonstersByRadius(z) > 0 then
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
                resetZoneVisitState()
                blitzZoneClearedAt[currentZoneId] = now
                blitzLastVisitedAt[currentZoneId] = now
            end
        end

        local adaptiveYield = (Config.get("cb_blitz_adaptive_yield") == true)
        local bestLive = nil
        local bestLiveVisitedAt = math.huge
        for _, z in ipairs(safeZones) do
            if (z.id ~= currentZoneId or #safeZones == 1) and #getZoneLiveMonstersByRadius(z) > 0 then
                local better, ts = isBetterBlitzZone(z, bestLive, bestLiveVisitedAt, adaptiveYield)
                if better then
                    bestLiveVisitedAt = ts
                    bestLive = z
                end
            end
        end
        if bestLive then
            return bestLive, "shard_blitz"
        end

        if isStreamingEnabled() then
            local bestReady = nil
            local bestClearedAt = math.huge
            for _, z in ipairs(safeZones) do
                local zoneCd = tracker.respawnIntervals[z.id] or BLITZ_RESPAWN_COOLDOWN
                local awayFromZone = hrp ~= nil and (hrp.Position - z.position).Magnitude > 140
                local clearedAt = blitzZoneClearedAt[z.id]
                if (z.id ~= currentZoneId or #safeZones == 1 or awayFromZone)
                    and (clearedAt == nil or (now - clearedAt) >= zoneCd)
                then
                    local better, ts = isBetterBlitzZone(z, bestReady, bestClearedAt, adaptiveYield)
                    if better then
                        bestClearedAt = ts
                        bestReady = z
                    end
                end
            end
            if bestReady then
                return bestReady, "shard_blitz"
            end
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

        local oldestZone = safeZones[1]
        local oldestCleared = blitzZoneClearedAt[oldestZone.id] or 0
        for i = 2, #safeZones do
            local z = safeZones[i]
            local clearedAt = blitzZoneClearedAt[z.id] or 0
            if clearedAt < oldestCleared then
                oldestCleared = clearedAt
                oldestZone = z
            end
        end
        return oldestZone, "shard_blitz_idle"
    end

    local nowAuto = os.clock()
    local best = nil
    for i = #zones, 1, -1 do
        local z = zones[i]
        if CombatService.isZoneSafe(z) and not isZoneSidestepped(z.id, nowAuto) then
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
    local zId = currentZoneId
    if zId == nil then
        local z = CombatService.selectTargetZone(true)
        zId = z and z.id or nil
    end
    if zId == nil then
        return false
    end
    sidesteppedZones[zId] = now + dur
    local nextZone = CombatService.selectTargetZone(true)
    if nextZone and nextZone.id ~= zId then
        if currentZoneId == zId then
            currentZoneId = nil
        end
        resetBlitzYieldSnapshot()
        resetZoneVisitState()
        v3State.emptyConfirmSinceAt = 0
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
    local zoneBt = (zone.bt > 0) and zone.bt or zone.tp
    if isSkillAllowed("SoulAttack", unlocked) and (isManual or (zone.pp > 0 and pp >= zone.pp * 10)) then
        return true
    end
    if isSkillAllowed("SwordRain", unlocked) and (isManual or (zone.pp > 0 and pp > zone.pp)) then
        return true
    end
    if isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneBt > 0 and fs >= zoneBt * 1)) then
        return true
    end
    if isSkillAllowed("DragonBreath", unlocked)
        or isSkillAllowed("QuickSlash", unlocked)
        or isSkillAllowed("PoisonBubble", unlocked)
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
    if #Players:GetPlayers() <= 1 then
        return false
    end
    local nearWitness = zone and zone.position and hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
    local dmgMult = State.getDamageMultiplier()
    local zoneBt = (zone and zone.bt > 0) and zone.bt or (zone and zone.tp or 0)
    local zonePp = tonumber(zone and zone.pp) or 0
    local zoneHp = tonumber(zone and zone.hp) or 0
    local _, canSpecialMelt = hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)
    local canQuietOneHit =
        (isSkillAllowed("SoulAttack", unlocked) and zonePp > 0 and (pp * dmgMult) >= (zonePp * 111))
        or (isSkillAllowed("SwordRain", unlocked) and zonePp > 0 and (pp * dmgMult) >= (zonePp * 25))
        or (isSkillAllowed("SlamHammer", unlocked) and zoneBt > 0 and zoneHp > 0 and fs > zoneBt and zoneHp <= fs * 0.8 * 4 * dmgMult)
        or canSpecialMelt
    local hasQuieterSkill =
        (isSkillAllowed("SwordRain", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)))
        or canUseSoulAttackInZone(zone, unlocked, isManual, pp)
        or (isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneBt > 0 and fs >= zoneBt * 1)))
        or (isSkillAllowed("BulletPunch", unlocked) and (isManual or (zoneBt > 0 and fs >= zoneBt * 0.5)))
        or hasUsableSpecialSkillForZone(zone, unlocked, isManual, pp)
    return hasQuieterSkill and (nearWitness or canQuietOneHit)
end

local function resolveEffectiveStance(zone, unlocked, isManual, fs, pp)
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
        local bt = State.getStat("BT")
        local canTankFast = (zoneBt <= 0) or (bt >= zoneBt * 5)
        local hpHealthy = State.getHpPercent() >= 75
        if Config.get("cb_stealth_mode") == true
            and hpHealthy
            and (zoneFs <= 0 or bt > zoneFs * 10)
        then
            return "FS Orbit (Close)"
        end
        local hasFSBurst = isSkillAllowed("SpherePunch", unlocked)
            or isSkillAllowed("BulletPunch", unlocked)
            or isSkillAllowed("SlamHammer", unlocked)
            or isSkillAllowed("QuickSlash", unlocked)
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

local function positionNearTarget(pos, mob, stance, hazards)
    local mode = stance or tostring(Config.get("cb_position_mode") or "Auto Smart (Hover / FS Orbit)")
    if mode == "Auto Smart (PP Hide / FS Orbit)" then
        mode = "Auto Smart (Hover / FS Orbit)"
    elseif mode == "Underground Hide" then
        mode = "Hover Above"
    end
    if DodgeService.isMobBlinking() then
        return true, nil
    end
    if v3State.closeInActive and mob and not (hazards and hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true) then
        mode = "FS Orbit (Close)"
    end
    local mobPos = (mob and mob.hrp and mob.hrp.Parent and mob.hrp.Position) or pos
    if mode == "FS Orbit (Close)" then
        local now = os.clock()
        local dt = math.min(0.5, math.max(0.01, now - lastOrbitAt))
        lastOrbitAt = now
        orbitPhase = orbitPhase + dt * 2.6
        local lookVec = (mob and mob.hrp and mob.hrp.Parent and mob.hrp.CFrame.LookVector) or Vector3.new(0, 0, -1)
        local flatLook = Vector3.new(lookVec.X, 0, lookVec.Z)
        local baseAngle = flatLook.Magnitude > 0.05 and math.atan2(-flatLook.Z, -flatLook.X) or orbitPhase
        local angle = baseAngle + math.sin(orbitPhase) * math.rad(60)
        local standPos = Vector3.new(mobPos.X + math.cos(angle) * 6.5, mobPos.Y + 0.5, mobPos.Z + math.sin(angle) * 6.5)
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
    elseif mode == "Melee Dip" then
        Movement.setNoclip(false)
        local standPos = mobPos + Vector3.new(0, 3, 4)
        local lookAt = Vector3.new(mobPos.X, standPos.Y, mobPos.Z)
        local cf = (lookAt - standPos).Magnitude > 0.05 and CFrame.lookAt(standPos, lookAt) or CFrame.new(standPos)
        return Movement.tpTo(cf, { skyPlatform = true }), cf
    end
    local height = math.clamp(tonumber(Config.get("cb_hover_height")) or 26, 18, 48)
    Movement.setNoclip(false)
    local standPos = pos + Vector3.new(0, height, 0)
    local lookAt = Vector3.new(pos.X, standPos.Y, pos.Z)
    local cf = (lookAt - standPos).Magnitude > 0.05 and CFrame.lookAt(standPos, lookAt) or CFrame.new(standPos)
    return Movement.tpTo(cf, { skyPlatform = true }), cf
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

local function tryFireSoulAttack(mob, unlocked, isManual, pp, zone)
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
    if hrp and mob and mob.hrp and (hrp.Position - mob.hrp.Position).Magnitude > maxRange then
        return false
    end
    if soulAttacking and soulTargetModel == mob.model and (os.clock() - lastSoulRefreshAt) < 4.0 then
        return false
    end
    if not fireCombatSkillRemote({ "Skill_SoulAttack_NPC", mob.hrp }) then
        return false
    end
    soulAttacking = true
    State.isSoulAttacking = true
    soulTargetModel = mob.model
    lastSoulRefreshAt = os.clock()
    markSkillUsed("SoulAttack")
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

local function tryFireFSProjectiles(spherePos, bulletPos, unlocked, isManual, fs, zone, mob, posMode, maxCount, hazards)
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
        and (isManual or (zoneBt > 0 and fs >= zoneBt * 0.5))
    local bulletReady = bulletPos ~= nil
        and isSkillAllowed("BulletPunch", unlocked) and isSkillReady("BulletPunch")
        and (isManual or (zoneBt > 0 and fs >= zoneBt * 0.5))
    local canSphere = sphereReady and isShotSafeFromHazards(myPos, spherePos, 28, hazards)
    local canBullet = bulletReady and isShotSafeFromHazards(myPos, bulletPos, 10, hazards)
    if not canSphere and not canBullet then
        return 0, (sphereReady or bulletReady)
    end
    local fired = 0
    if canSphere and fired < limit then
        if fireFSProjectile("SpherePunch", spherePos) then
            fired = fired + 1
        end
    end
    if canBullet and fired < limit then
        if fireFSProjectile("BulletPunch", bulletPos) then
            fired = fired + 1
        end
    end
    return fired, false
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
    if bestCount >= 2 and bestSum then
        local centroid = bestSum / bestCount
        for _, m in ipairs(mobs) do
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
    local r = tonumber(radius) or 30
    local bestMob = nil
    local bestCount = -1
    for _, m in ipairs(mobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0 then
            local p = m.hrp.Position
            local count = 0
            for _, other in ipairs(mobs) do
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
    local now = os.clock()
    for _, m in ipairs(liveMobs) do
        if m.hrp and m.hrp.Parent and m.humanoid and m.humanoid.Health > 0
            and not (tracker.blacklistUntil[m.model] and now < tracker.blacklistUntil[m.model])
        then
            table.insert(living, m)
        end
    end
    if #living <= 1 then
        return living[1] or primaryMob
    end
    local idx = ((tonumber(castIndex) or 0) % #living) + 1
    return living[idx] or primaryMob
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
    local engagedNow = os.clock()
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
    local unlocked = Registry.getUnlockedSkills()
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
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
    local dmgMult = State.getDamageMultiplier()
    local zoneHp = tonumber(zone.hp) or 0
    local zonePp = tonumber(zone.pp) or 0
    local highDpsSplit = (zoneHp > 0 and (fs * dmgMult) >= zoneHp)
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
    skillsFired = skillsFired + updateKillingIntent(unlocked, pp, zonePp, myHrp, liveMobs, hazards, skillsFired < MAX_SKILLS_PER_TICK)
    local kiMeltingClose = (killingIntentActive == true) and (mobDist > 0) and (mobDist <= 28)
    local allowSphereRange = (posMode ~= "Bullet Kite (Far)") or (mobDist <= 14)
    local suppressSphere = shouldSuppressSpherePunch(zone, unlocked, isManual, fs, pp)

    if (not suppressSphere)
        and (clusterPos ~= nil)
        and allowSphereRange
        and isSkillAllowed("SpherePunch", unlocked)
        and isSkillReady("SpherePunch")
        and (isManual or (zoneBt > 0 and fs >= zoneBt * 0.5))
    then
        if isShotSafeFromHazards(myHrp and myHrp.Position, spherePos, 28, hazards) then
            if fireFSProjectile("SpherePunch", spherePos) then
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
        and (isManual or (zone.pp > 0 and pp > zone.pp))
    then
        if fireCombatSkillRemote({ "Skill_SwordRain", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("SwordRain")
            skillsFired = skillsFired + 1
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("SlamHammer", unlocked) and isSkillReady("SlamHammer")
        and (isManual or (zoneBt > 0 and fs >= zoneBt * 1))
    then
        if fireCombatSkillRemote({ "Skill_SlamHammer", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("SlamHammer")
            skillsFired = skillsFired + 1
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("DragonBreath", unlocked) and isSkillReady("DragonBreath")
    then
        if fireCombatSkillRemote({ "Skill_DragonBreath", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("DragonBreath")
            skillsFired = skillsFired + 1
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("QuickSlash", unlocked) and isSkillReady("QuickSlash")
    then
        local stMob = nextTargetMob()
        if stMob and stMob.hrp then
            if fireCombatSkillRemote({ "Skill_QuickSlash", stMob.hrp }) then
                State.lastSelfProjectileAt = os.clock()
                markSkillUsed("QuickSlash")
                skillsFired = skillsFired + 1
            end
        end
    end

    if aoESafe
        and skillsFired < MAX_SKILLS_PER_TICK
        and isSkillAllowed("PoisonBubble", unlocked) and isSkillReady("PoisonBubble")
    then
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
        if fireCombatSkillRemote({ "Skill_Hellfire", aoEPart }) then
            State.lastSelfProjectileAt = os.clock()
            markSkillUsed("Hellfire")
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
            local canTargetMonster = (meta.monsters ~= false) and (isManual or (zonePp <= 0) or (pp > zonePp * monsterRatio))
            local isAoe = (meta.isAoe == true)
            local skillPart = isAoe and aoEPart or targetPart
            local hazardOk = (not isAoe) or aoESafe
            local clickRange = tonumber(meta.clickRange) or 200
            local inRange = (myHrp ~= nil and skillPart ~= nil and skillPart.Parent ~= nil)
                and ((myHrp.Position - skillPart.Position).Magnitude <= clickRange)
            if canTargetMonster and hazardOk and inRange then
                local cdKey = "Special_" .. tostring(skillId)
                local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
                local last = lastSkillAt[cdKey] or 0
                local cdSec = (tonumber(meta.cooldown) or 3.0) * speedMult
                local srvUntil = v3State.specialCdUntil[srvKey] or 0
                if (nowSp - last) >= cdSec and nowSp >= srvUntil then
                    local aimArg = (meta.aimPoint == true) and skillPart.Position or skillPart
                    if fireCombatSkillRemote({ "Skill_Special", skillId, aimArg }) then
                        State.lastSelfProjectileAt = nowSp
                        lastSkillAt[cdKey] = nowSp
                        v3State.lastSpecialCastAt = nowSp
                        v3State.lastSpecialKey = srvKey
                        skillsFired = skillsFired + 1
                    end
                end
            end
        end
    end

    if skillsFired < MAX_SKILLS_PER_TICK then
        local stMob = nextTargetMob()
        local bulletPos = (stMob and getBulletAimPos(stMob)) or (stMob and stMob.hrp and stMob.hrp.Position) or targetPart.Position
        if favorFS then
            local firedProj, projVeto = tryFireFSProjectiles(spherePos, bulletPos, unlocked, isManual, fs, zone, stMob or mob, posMode, MAX_SKILLS_PER_TICK - skillsFired, hazards)
            skillsFired = skillsFired + firedProj
            if projVeto then
                hazardVetoed = true
            end
            if (not kiMeltingClose) and skillsFired < MAX_SKILLS_PER_TICK then
                local soulMob = nextTargetMob()
                if soulMob and tryFireSoulAttack(soulMob, unlocked, isManual, pp, zone) then
                    skillsFired = skillsFired + 1
                end
            end
        else
            if (not kiMeltingClose) and stMob and tryFireSoulAttack(stMob, unlocked, isManual, pp, zone) then
                skillsFired = skillsFired + 1
            end
            if skillsFired < MAX_SKILLS_PER_TICK then
                local projMob = nextTargetMob()
                local projBullet = (projMob and getBulletAimPos(projMob)) or bulletPos
                local firedProj, projVeto = tryFireFSProjectiles(spherePos, projBullet, unlocked, isManual, fs, zone, projMob or mob, posMode, MAX_SKILLS_PER_TICK - skillsFired, hazards)
                skillsFired = skillsFired + firedProj
                if projVeto then
                    hazardVetoed = true
                end
            end
        end
    end

    if (not kiMeltingClose)
        and skillsFired < MAX_SKILLS_PER_TICK
        and (posMode == "FS Orbit (Close)" or posMode == "Melee Dip")
        and (not soulAttacking)
        and (Config.get("cb_use_punch_fallback") == true or posMode == "FS Orbit (Close)")
        and isSkillAllowed("Punch", unlocked)
        and isSkillReady("Punch")
    then
        if posMode == "Melee Dip" and skillsFired == 0 and (not DodgeService.isMobBlinking()) and myHrp then
            Movement.tpTo(CFrame.new(targetPart.Position + Vector3.new(0, 4, 3)), { skyPlatform = true })
        end
        local nextHand = (punchHand == "Left") and "Right" or "Left"
        if fireCombatSkillRemote({ "Skill_Punch", nextHand }) then
            punchHand = nextHand
            markSkillUsed("Punch")
            skillsFired = skillsFired + 1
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

    local statusStr = enabled and tostring(huntIndexState.status or "Farming") or "Idle"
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
        if CombatService.isZoneSafe(z) and (tonumber(z.id) or 0) > highestSafeId then
            highestSafeId = tonumber(z.id) or 0
        end
    end
    local nextZone = nil
    for _, z in ipairs(zones) do
        local zid = tonumber(z.id) or 0
        if zid > highestSafeId and not CombatService.isZoneSafe(z) then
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
    local canUsePp = (unlocked.SoulAttack == true and zonePp > 0) or hasSpecialZoneSkill
    local reqPP = (canUsePp and zonePp > 0) and (zonePp * 10) or 0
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

    local blocks = {}
    local engineLines = {
        '<font color="#94A3B8"><b>COMBAT ENGINE</b></font>',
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
    if zoneFs > 0 and State.getStat("BT") <= zoneFs * 10 then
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
    for _, m in ipairs(mobs) do
        if not (tracker.blacklistUntil[m.model] and nowPick < tracker.blacklistUntil[m.model]) then
            local d = hrp and (m.hrp.Position - hrp.Position).Magnitude or m.distToZone
            if d < bestFallbackDist then
                bestFallbackDist = d
                bestFallback = m
            end
            if hasUnsafeNeighbor and hazards and m.hrp then
                local farFromHazard = true
                for _, hMobPos in ipairs(hazards.mobs) do
                    if (m.hrp.Position - hMobPos).Magnitude <= 32 then
                        farFromHazard = false
                        break
                    end
                end
                if farFromHazard and d < bestSafeDist then
                    bestSafeDist = d
                    bestSafe = m
                end
            end
        end
    end
    return bestSafe or bestFallback
end

function CombatService.step()
    if not CombatService.hasActiveWork() then
        CombatService.cleanupIfIdle()
        currentZoneId = nil
        sweepZoneId = nil
        blitzZoneClearedAt = {}
        blitzLastVisitedAt = {}
        blitzZoneEnteredAt = 0
        zoneArrivedAt = 0
        zoneClearedAt = {}
        weekendHuntDeferredLogged = false
        return false
    end

    if Config.get("cb_hunt_index_enabled") == true
        and Config.get("cb_enabled") ~= true
        and Config.get("tr_enabled") == true
    then
        local snap = Registry.getLiveEventsSnapshot and Registry.getLiveEventsSnapshot() or nil
        if snap and snap.weekendStatus == "Active (x2)" then
            if not weekendHuntDeferredLogged then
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
            if retreatMode == "Sky Perch (In-Bounds)"
                or (retreatMode ~= "SafeZone" and hpPct > safeTrainFloor and nowHp >= (v3State.burstShieldUntil or 0) and Config.get("surv_evade_dest") == "Sky Perch (In-Bounds)")
            then
                Movement.tpToSkyPerch()
                State.setCombatTarget("Sky Perch Regen")
                State.setDoing(string.format("Combat: Sky Perch Regen (HP %.0f%%/%d%%)", hpPct, returnPct), "Combat")
            else
                Movement.tpToSafeZone()
                State.setCombatTarget((hpPct <= emergencyPct or nowHp < (v3State.burstShieldUntil or 0)) and "Emergency SafeZone" or "SafeZone Regen")
                State.setDoing(string.format("Combat: SafeZone Regen (HP %.0f%%/%d%%)", hpPct, returnPct), "Combat")
            end
            return true
        end
    else
        combatRetreating = false
        State.isCombatRetreating = false
        v3State.burstShieldUntil = 0
    end

    local zone, reason = CombatService.selectTargetZone()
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
        currentZoneId = zone.id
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
        local waitStance = resolveEffectiveStance(zone, Registry.getUnlockedSkills() or {}, Config.get("cb_skill_mode") == "Manual", State.getStat("FS"), State.getStat("PP"))
        positionNearTarget(zone.position, nil, waitStance)
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Blitz Wait (Dumbbell FS)")
        State.setDoing("Combat: Blitz Wait in " .. zone.label, "Combat")
        return true
    end

    local mobs = nil
    local primaryMobs = nil
    local isBlitzMode = (reason == "shard_blitz" or reason == "shard_blitz_fill" or reason == "shard_blitz_idle")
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
    local hasUnsafeNeighbor = hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true
    local zoneBtGate = (zone.bt > 0) and zone.bt or zone.tp
    local allowCloseIn = (not hasUnsafeNeighbor) and (zoneBtGate <= 0 or State.getStat("BT") >= zoneBtGate * 5)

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

    local unlocked = Registry.getUnlockedSkills() or {}
    local isManual = Config.get("cb_skill_mode") == "Manual"
    local fs = State.getStat("FS")
    local pp = State.getStat("PP")
    local stance = resolveEffectiveStance(zone, unlocked, isManual, fs, pp)

    if not activeMob then
        endSoulAttack()
        endKillingIntent()
        State.isCombatEngaged = false
        State.combatStance = "Idle"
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
                zoneClearedAt[zone.id] = nil
            end
        end
        local isZoneConfirmedCooling = (zoneClearedAt[zone.id] ~= nil) and ((now - zoneClearedAt[zone.id]) < respawnCd)
        if reason ~= "shard_blitz_idle" and not isZoneConfirmedCooling then
            maintainCombatDumbbell()
            if (isStreamingEnabled() or not isBlitzMode) and distToZone > 140 then
                positionNearTarget(zone.position, nil, stance)
                v3State.emptyConfirmSinceAt = 0
                zoneArrivedAt = 0
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Streaming " .. tostring(zone.name))
                State.setDoing("Combat: Probing " .. zone.label, "Combat")
                return true
            end
            local streamGrace = getAdaptiveStreamGrace()
            if zoneArrivedAt == 0 then
                zoneArrivedAt = now
                snapshotBlitzZoneArrival(zone.id, now)
            end
            if (now - zoneArrivedAt) < streamGrace then
                positionNearTarget(zone.position, nil, stance)
                v3State.emptyConfirmSinceAt = 0
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Streaming " .. tostring(zone.name))
                State.setDoing("Combat: Probing " .. zone.label, "Combat")
                return true
            end
            if v3State.emptyConfirmSinceAt == 0 then
                v3State.emptyConfirmSinceAt = now
                positionNearTarget(zone.position, nil, stance)
                State.setCurrentZone(zone.label)
                State.setCombatTarget("Confirming clear")
                State.setDoing("Combat: Confirming " .. zone.label, "Combat")
                return true
            end
            if (now - v3State.emptyConfirmSinceAt) < getEffectiveEmptyConfirmSec(zone.id) then
                positionNearTarget(zone.position, nil, stance)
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
            if State.isDumbbellMobSync == true or (Config.get("tr_enabled") ~= true and TrainService.shouldCombatDumbbellFallback()) then
                Movement.setNoclip(false)
                zoneArrivedAt = 0
                if isBlitzMode or (not isStreamingEnabled()) then
                    maintainCombatDumbbell()
                    positionNearTarget(zone.position, nil, stance)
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
                Movement.setNoclip(false)
                zoneArrivedAt = 0
                State.setCombatTarget("Respawning (Training)")
                TrainService.step()
                return true
            end
        end
        maintainCombatDumbbell()
        positionNearTarget(zone.position, nil, stance)
        State.setCurrentZone(zone.label)
        State.setCombatTarget("Waiting for respawn")
        State.setDoing("Combat: Waiting in " .. zone.label, "Combat")
        return true
    end

    zoneClearedAt[zone.id] = nil
    blitzZoneClearedAt[zone.id] = nil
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
    TrainService.unequipTrainingLocks()
    TrainService.unequipChainIfNeeded()
    maintainCombatDumbbell()

    local liveMobs = mobs or getActiveZoneLiveMonsters(zone)
    if #liveMobs > (tracker.zoneWaveSize[zone.id] or 0) then
        tracker.zoneWaveSize[zone.id] = #liveMobs
    end
    local clusterPos = pickBestClusterPos(liveMobs, 30)
    local kiClusterPos = pickKiClusterPos(liveMobs, 26)
    local aimPos = activeMob.hrp.Position
    local anchorCf = nil
    if shouldSnapKiCluster(kiClusterPos, stance, zone, unlocked, pp, hazards) then
        if not DodgeService.isMobBlinking() then
            Movement.setNoclip(false)
            anchorCf = CFrame.new(kiClusterPos + Vector3.new(0, 1.5, 0))
            Movement.tpTo(anchorCf, { skyPlatform = true })
        end
    else
        _, anchorCf = positionNearTarget(aimPos, activeMob, stance, hazards)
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
end

function CombatService.getBlitzYieldSummary()
    local summary = {}
    for zId, entry in pairs(zoneYield) do
        if type(entry) == "table" and (entry.samples or 0) > 0 then
            table.insert(summary, {
                zoneId = zId,
                samples = entry.samples,
                shardsPerHr = math.floor((entry.emaShardsPerSec or 0) * 3600 + 0.5),
            })
        end
    end
    table.sort(summary, function(a, b)
        return a.zoneId < b.zoneId
    end)
    return summary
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
    v3State.recentEngagedMobs = {}
    v3State.countedDeaths = {}
    v3State.lastHpPct = nil
    v3State.lastHpAt = 0
    v3State.burstShieldUntil = 0
    v3State.hazardStallSinceAt = 0
    sidesteppedZones = {}
    toggleSyncFn = nil
    notifier = nil
end

return CombatService
