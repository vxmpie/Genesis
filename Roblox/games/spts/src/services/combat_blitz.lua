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
local BLITZ_ZONE_SWITCH_COOLDOWN = 0.15
local BLITZ_RESPAWN_COOLDOWN = 6.5
local BLITZ_STREAM_GRACE = 0.35

-- --- Module ---
local CombatBlitz = {}
local ctx = nil
local v3State = nil
local tracker = nil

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
local lastBlitzPrunedCount = 0

CombatBlitz.BLITZ_ZONE_SWITCH_COOLDOWN = BLITZ_ZONE_SWITCH_COOLDOWN
CombatBlitz.BLITZ_RESPAWN_COOLDOWN = BLITZ_RESPAWN_COOLDOWN
CombatBlitz.BLITZ_STREAM_GRACE = BLITZ_STREAM_GRACE
CombatBlitz.blitzZoneClearedAt = blitzZoneClearedAt
CombatBlitz.blitzLastVisitedAt = blitzLastVisitedAt
CombatBlitz.zoneYield = zoneYield
CombatBlitz.blitzYieldState = blitzYieldState

function CombatBlitz.getBlitzZoneEnteredAt()
    return blitzZoneEnteredAt
end

function CombatBlitz.setBlitzZoneEnteredAt(v)
    blitzZoneEnteredAt = tonumber(v) or 0
end

function CombatBlitz.getLastBlitzPrunedCount()
    return lastBlitzPrunedCount
end

function CombatBlitz.setLastBlitzPrunedCount(v)
    lastBlitzPrunedCount = tonumber(v) or 0
end

-- --- Shard Blitz Yield, Pruning, Dual-Perch & Pre-Warp ---
local function resetBlitzYieldSnapshot()
    blitzYieldState.zoneId = nil
    blitzYieldState.startShards = 0
    blitzYieldState.startAt = 0
    blitzYieldState.startKills = 0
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
        if (not ctx.skills.isZoneSafe(z)) and ctx.modes.isZoneSniperEligible(z, true) and v3State.isHuntSetIncomplete(z.id) then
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


local function hasLongRangePerchSkill(zone, unlocked, isManual, fs, pp)
    local zoneFs = tonumber(zone and zone.fs) or 0
    local zoneBt = (zone and zone.bt > 0) and zone.bt or (zone and zone.tp or 0)
    local zonePp = tonumber(zone and zone.pp) or 0
    return (ctx.skills.isSkillAllowed("SwordRain", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)))
        or (ctx.skills.isSkillAllowed("SlamHammer", unlocked) and (isManual or (zoneFs > 0 and fs > zoneFs)))
        or (ctx.skills.isSkillAllowed("BulletPunch", unlocked) and (isManual or (zoneBt > 0 and fs > zoneBt)))
        or (ctx.skills.isSkillAllowed("Hellfire", unlocked) and (isManual or (zonePp > 0 and pp > zonePp)))
        or ctx.skills.canUseSoulAttackInZone(zone, unlocked, isManual, pp)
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
        if zA and zA.position and ctx.skills.isZoneSafe(zA) then
            for j = i + 1, #safeZones do
                local zB = safeZones[j]
                if zB and zB.position and ctx.skills.isZoneSafe(zB) and (zA.id == activeZone.id or zB.id == activeZone.id) then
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
                            local hazA = ctx.skills.getUnsafeNeighborHazards(zA)
                            local hazB = ctx.skills.getUnsafeNeighborHazards(zB)
                            local midSafe = ctx.skills.isPointSafeFromHazards(mid, 60, hazA) and ctx.skills.isPointSafeFromHazards(mid, 60, hazB)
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


function CombatBlitz.getBlitzYieldSummary()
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


function CombatBlitz.resetBlitzYield()
    for k in pairs(zoneYield) do zoneYield[k] = nil end
    lastBlitzPrunedCount = 0
    resetBlitzYieldSnapshot()
    ctx.resetZoneVisitState()
end


CombatBlitz.resetBlitzYieldSnapshot = resetBlitzYieldSnapshot
CombatBlitz.snapshotBlitzZoneArrival = snapshotBlitzZoneArrival
CombatBlitz.recordBlitzZoneYield = recordBlitzZoneYield
CombatBlitz.isBetterBlitzZone = isBetterBlitzZone
CombatBlitz.pruneBlitzSafeZones = pruneBlitzSafeZones
CombatBlitz.resolveDualPerchCandidate = resolveDualPerchCandidate

function CombatBlitz.bind(newCtx)
    ctx = newCtx
    v3State = newCtx and newCtx.v3State or v3State
    tracker = newCtx and newCtx.tracker or tracker
    if not v3State then
        return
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

    function v3State.hasFreshLiveMobsInZone(zone, now)
        if not zone then
            return false
        end
        local holdUntil = v3State.preWarpHoldUntil[zone.id]
        if holdUntil ~= nil and now < holdUntil then
            return false
        end
        local mobs = ctx.getZoneLiveMonstersByRadius(zone)
        if #mobs == 0 then
            return false
        end
        for _, m in ipairs(mobs) do
            if m and not ctx.skills.isMobSoftDead(m.model, now) then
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
        if (not ctx.skills.isSkillAllowed("SlamHammer", unlocked)) and (not ctx.skills.isSkillAllowed("KillingIntent", unlocked)) then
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
            or ctx.isStreamingEnabled()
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
            for _, m in ipairs(ctx.getZoneLiveMonstersByRadius(dp.zoneA)) do
                if m and m.model and not seen[m.model] then
                    seen[m.model] = true
                    table.insert(combined, m)
                end
            end
            for _, m in ipairs(ctx.getZoneLiveMonstersByRadius(dp.zoneB)) do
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
            if cand and (not excluded) and ctx.skills.isZoneSafe(cand) and not ctx.isZoneSidestepped(cand.id, now) then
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
                if cand and (not excluded) and ctx.skills.isZoneSafe(cand) and not ctx.isZoneSidestepped(cand.id, now) then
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
        local killsHere = (ctx.zoneVisitState.zoneId == yieldZoneId) and math.max(0, curKills - (ctx.zoneVisitState.startKills or curKills)) or 0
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
        ctx.resetZoneVisitState()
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
        ctx.setCurrentZoneId(nextZone.id)
        ctx.setZoneArrivedAt(0)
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
            local hz = ctx.skills.getUnsafeNeighborHazards(nextZone)
            if hz and hz.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true then
                local hazDir = ctx.skills.getNearestHazardDir(nextZone.position, hz) or hz.nearestVec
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
end

function CombatBlitz.destroy()
    for k in pairs(blitzZoneClearedAt) do blitzZoneClearedAt[k] = nil end
    for k in pairs(blitzLastVisitedAt) do blitzLastVisitedAt[k] = nil end
    for k in pairs(zoneYield) do zoneYield[k] = nil end
    blitzZoneEnteredAt = 0
    lastBlitzPrunedCount = 0
    resetBlitzYieldSnapshot()
end

return CombatBlitz
