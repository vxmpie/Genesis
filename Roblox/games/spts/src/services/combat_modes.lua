-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local QuestService = require("services/quest_service")
local Registry = require("registry")
local State = require("state")
local TrainService = require("services/train_service")
local Watcher = require("watcher")

-- --- Constants ---
local STALL_WATCHDOG_SEC = 4.5
local STALL_BLACKLIST_SEC = 10.0

-- --- Module ---
local CombatModes = {}
local ctx = nil
local v3State = nil
local tracker = nil

local activeHuntZoneId = nil
local lastIndexClaimAt = 0
local huntIndexState = {
    status = "Idle",
    targetId = nil,
    targetName = "-",
    owned = 0,
    total = 0,
    completedSets = 0,
    totalSets = 0,
}


CombatModes.huntIndexState = huntIndexState

function CombatModes.getActiveHuntZoneId()
    return activeHuntZoneId
end

function CombatModes.setActiveHuntZoneId(v)
    activeHuntZoneId = v
end

-- --- Glass-Cannon Sniper, Hunt Index & Christmas Event Pilot ---
local function findBestSniperSkill(zone, unlocked, pp)
    if Config.get("cb_glass_cannon_sniper") ~= true then
        return nil, nil
    end
    return v3State.findBestRangedKillSkill(zone, unlocked, pp, { forSniper = true, now = os.clock() })
end

function CombatModes.isZoneSniperEligible(zone, readOnly)
    if Config.get("cb_glass_cannon_sniper") ~= true or type(zone) ~= "table" then
        return false
    end
    if ctx.skills.isZoneSafe(zone) then
        return false
    end
    if not readOnly and (ctx.getCombatRetreating() == true or State.getHpPercent() < 85) then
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

function CombatModes.isAutoFinishSafeIndexActive()
    if Config.get("cb_auto_finish_safe_index") == true
        and Config.get("tr_enabled") == true
        and Config.get("cb_enabled") ~= true
        and Config.get("cb_hunt_index_enabled") ~= true
    then
        return select(1, v3State.resolveSafeAutoFinishIndex(nil, true)) ~= nil
    end
    return false
end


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
                ctx.setConfigAndSync("cb_hunt_index_enabled", false)
                ctx.setConfigAndSync("cb_enabled", false)
                ctx.setConfigAndSync("tr_enabled", true)
                activeHuntZoneId = nil
                updateHuntIndexSnapshot(nil, completedSets, totalSets, "All Complete -> Training")
                Watcher.recordAction("INDEX", "All Hunt Index sets complete -> Switched to Auto-Train")
                return nil, "index_switched_train"
            end
            ctx.setConfigAndSync("cb_hunt_index_enabled", false)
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
                ctx.setConfigAndSync("cb_hunt_index_enabled", false)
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
                (Config.get("cb_hunt_index_safe_only") == true and not ctx.skills.isZoneSafe(nextZone))
                or (Config.get("cb_hunt_index_safe_only") ~= true and not ctx.isZoneSelectable(nextZone, readOnly))
            ) then
                updateHuntIndexSnapshot(nextEntry, completedSets, totalSets, "Training for next index")
                return nextZone, "index_train_wait"
            end
            updateHuntIndexSnapshot(nextEntry, completedSets, totalSets, "Farming")
            return nextZone, "index_farm"
        elseif afterMode == "Switch to Training" then
            ctx.setConfigAndSync("cb_hunt_index_enabled", false)
            ctx.setConfigAndSync("cb_enabled", false)
            ctx.setConfigAndSync("tr_enabled", true)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Complete -> Switched to Training")
            Watcher.recordAction("INDEX", "Set complete -> Switched to Auto-Train")
            return nil, "index_switched_train"
        end

        ctx.setConfigAndSync("cb_hunt_index_enabled", false)
        ctx.setConfigAndSync("cb_enabled", false)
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
            ctx.setConfigAndSync("cb_hunt_index_enabled", false)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Zone not found (Stopped)")
            Watcher.recordAction("INDEX", "Set_INFO entry has no MonsterSpawns zone -> Stopped")
            return nil, "index_no_zone"
        end
    end
    if zone and (
        (Config.get("cb_hunt_index_safe_only") == true and not ctx.skills.isZoneSafe(zone))
        or (Config.get("cb_hunt_index_safe_only") ~= true and not ctx.isZoneSelectable(zone, readOnly))
    ) then
        if afterMode == "Continue Next Index" then
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Training for next index")
            return zone, "index_train_wait"
        elseif afterMode == "Switch to Training" then
            ctx.setConfigAndSync("cb_hunt_index_enabled", false)
            ctx.setConfigAndSync("cb_enabled", false)
            ctx.setConfigAndSync("tr_enabled", true)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Unsafe Zone -> Switched to Training")
            Watcher.recordAction("INDEX", "Target zone unsafe -> Switched to Auto-Train")
            return nil, "index_switched_train"
        else
            ctx.setConfigAndSync("cb_hunt_index_enabled", false)
            ctx.setConfigAndSync("cb_enabled", false)
            activeHuntZoneId = nil
            updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Target zone unsafe (Stopped)")
            Watcher.recordAction("INDEX", "Target zone unsafe -> Stopped")
            return nil, "index_unsafe_stopped"
        end
    end
    updateHuntIndexSnapshot(targetEntry, completedSets, totalSets, "Farming")
    return zone, "index_farm"
end

function CombatModes.getHuntIndexTelemetryText()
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

function CombatModes.getNextLockedZoneInfo()
    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        return nil
    end
    local highestSafeId = 0
    for _, z in ipairs(zones) do
        local zid = tonumber(z.id) or 0
        if z.isEventZone ~= true and zid < 100 and ctx.skills.isZoneSafe(z) and zid > highestSafeId then
            highestSafeId = zid
        end
    end
    local nextZone = nil
    for _, z in ipairs(zones) do
        local zid = tonumber(z.id) or 0
        if z.isEventZone ~= true and zid < 100 and zid > highestSafeId and not ctx.skills.isZoneSafe(z) then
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
    local hasSpecialZoneSkill = ctx.skills.hasUsableSpecialSkillForZone(nextZone, unlocked, false, pp)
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

function CombatModes.getNextLockedZoneReadiness()
    local zones = Registry.getMonsterZones()
    if type(zones) ~= "table" or #zones == 0 then
        return "Monster Zones Loading..."
    end
    local info = CombatModes.getNextLockedZoneInfo()
    if not info then
        return "All Monster Zones Safe!"
    end
    return info.summary
end


local function stepGlassCannonSniper(zone, sniperSkillId, meta, liveMobs, hazards)
    ctx.skills.endSoulAttack()
    ctx.skills.endKillingIntent()
    Movement.setNoclip(false)
    local now = os.clock()
    local sniper = v3State.sniper
    sniper.activeZoneId = zone and zone.id or nil
    sniper.skillId = sniperSkillId
    State.isCombatEngaged = true
    State.combatStance = "Glass-Cannon Sniper"
    ctx.maintainCombatDumbbell()

    local hpPct = State.getHpPercent()
    if hpPct < 85 then
        sniper.phase = "Bailout"
        ctx.setCombatRetreating(true)
        State.isCombatRetreating = true
        if not Movement.isAtSkyPerch(80) then
            Movement.tpToSkyPerch({ emergency = true })
        end
        State.setCombatTarget("Sniper Bailout Sky Perch")
        State.setDoing(string.format("Sniper: Bailout HP %.0f%% < 85%%", hpPct), "Combat")
        Watcher.recordAction("SNIPER", string.format("Safety bailout on Zone %s (HP %.0f%% < 85%%)", tostring(zone and zone.id), hpPct))
        return true
    end

    if not ctx.isLocalInvisible() then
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
        and ctx.hasVisualWitness(zone.position, Config.get("cb_stealth_witness_radius"))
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

    local mobs = liveMobs or ctx.getActiveZoneLiveMonsters(zone)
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

    local freshMobs = ctx.skills.filterPreferNonSoftDead(mobs, now)
    local allSoftDead = true
    for _, m in ipairs(mobs) do
        if m and m.model and not ctx.skills.isMobSoftDead(m.model, now) then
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
    local targetMob = ctx.pickBestSafeMob(freshMobs, State.getHRP(), now, hazards, hasUnsafeNeighbor)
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
    local rawDir = (hazards and hazards.hasHazard and (ctx.skills.getNearestHazardDir(targetMob.hrp.Position, hazards) or hazards.nearestVec)) or nil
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
        fired = ctx.skills.fireCombatSkillRemote({ "Skill_SwordRain", targetMob.hrp })
        if fired then
            State.lastSelfProjectileAt = now
            ctx.skills.markSkillUsed("SwordRain")
            ctx.skills.markAoeSoftDead(mobs, targetMob.hrp.Position, 20, now)
            v3State.recentEngagedMobs[targetMob.model] = now
            sniper.lastStrikeAt = now
            sniper.strikes = (sniper.strikes or 0) + 1
            ctx.skills.markSoftDead(targetMob.model, now)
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
        fired = ctx.skills.fireCombatSkillRemote({ "Skill_Special", sniperSkillId, aimArg })
        if fired then
            State.lastSelfProjectileAt = now
            ctx.skills.lastSkillAt[cdKey] = now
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
                    ctx.skills.markAoeSoftDead(mobs, targetMob.hrp.Position, 20, now)
                else
                    ctx.skills.markSoftDead(targetMob.model, now, lockSec)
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

function CombatModes.getSniperStats()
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

function CombatModes.getSniperCatalog()
    local zones = Registry.getMonsterZones() or {}
    local unlocked = Registry.getUnlockedSkills() or {}
    local curPp = tonumber(State.getStat("PP")) or 0
    local specialList = type(unlocked.SpecialSkills) == "table" and unlocked.SpecialSkills or {}
    local rows = {}
    for _, z in ipairs(zones) do
        if z.isEventZone ~= true and (tonumber(z.id) or 0) < 100 and not ctx.skills.isZoneSafe(z) then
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
                eligible = CombatModes.isZoneSniperEligible(z, true),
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


function CombatModes.getChristmasEventPilotStatus()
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

function CombatModes.stepChristmasEventPilot()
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
            ctx.setConfigAndSync("event_xmas_auto_enabled", false)
            ctx.cleanupIfIdle()
            Watcher.recordAction("EVENT", "Christmas Event Pilot stopped: Krampus Quest locked (49 TC) and armor farming disabled/complete")
            if ctx and type(ctx.notify) == "function" then
                ctx.notify( "Christmas Event", "Krampus Quest locked (49 TC); armor farming disabled/complete", 4, "alert-triangle")
            end
            return false
        end
        xp.active = false
        xp.status = "Complete"
        xp.trace = "Complete (Returned)"
        ctx.setConfigAndSync("event_xmas_auto_enabled", false)
        ctx.cleanupIfIdle()
        Watcher.recordAction("EVENT", "Christmas Event Pilot complete! Returning to Frost Wraith / Training")
        if ctx and type(ctx.notify) == "function" then
            ctx.notify("Christmas Event", "Krampus tasks complete! Returned to Frost Wraith / Training", 4, "check")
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
    local snap = ctx.beginTickSnapshot()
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
                if not ctx.getCombatRetreating() then
                    ctx.setCombatRetreating(true)
                    Watcher.recordAction("HP_RETREAT", string.format("Xmas burst drop %.0f%% -> %.0f%% (Sky Perch shield)", v3State.lastHpPct, hpPct))
                end
            end
            if v3State.lastHpPct == nil or hpPct > v3State.lastHpPct or (nowHp - (v3State.lastHpAt or 0)) > 2.0 then
                v3State.lastHpPct = hpPct
                v3State.lastHpAt = nowHp
            end
            if not ctx.getCombatRetreating() and hpPct <= retreatPct then
                ctx.setCombatRetreating(true)
                Watcher.recordAction("HP_RETREAT", string.format("Xmas HP %.0f%% <= %d%%", hpPct, retreatPct))
            elseif ctx.getCombatRetreating() and hpPct >= returnPct and nowHp >= (v3State.burstShieldUntil or 0) then
                ctx.setCombatRetreating(false)
                Watcher.recordAction("HP_RETURN", string.format("Xmas HP %.0f%% >= %d%%", hpPct, returnPct))
            end
            State.isCombatRetreating = ctx.getCombatRetreating()
            if ctx.getCombatRetreating() then
                ctx.skills.endSoulAttack()
                ctx.skills.endKillingIntent()
                Movement.setNoclip(false)
                State.isCombatEngaged = false
                State.combatStance = "Idle"
                ctx.setActiveMob(nil)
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
            ctx.setCombatRetreating(false)
            State.isCombatRetreating = false
            v3State.burstShieldUntil = 0
        end
        if not ctx.skills.isZoneSafe(zone101) then
            zone101Unsafe = true
            xp.status = "Zone 101 Unsafe"
            xp.trace = "Zone 101 Unsafe (Yielding)"
            State.setDoing("Christmas Event: Zone 101 unsafe (training?)", "Combat")
            return
        end
        if ctx.getCurrentZoneId() ~= 101 then
            ctx.skills.endSoulAttack()
            ctx.skills.endKillingIntent()
            ctx.setActiveMob(nil)
            tracker.stallModel = nil
            ctx.setCurrentZoneId(101)
            ctx.setZoneArrivedAt(0)
            v3State.emptyConfirmSinceAt = 0
        end
        local unlocked = (snap and snap.unlocked) or Registry.getUnlockedSkills() or {}
        local isManual = Config.get("cb_skill_mode") == "Manual"
        local fs = (snap and snap.fs) or State.getStat("FS")
        local bt = (snap and snap.bt) or State.getStat("BT")
        local pp = (snap and snap.pp) or State.getStat("PP")
        local stance = ctx.skills.resolveEffectiveStance(zone101, unlocked, isManual, fs, pp)
        local hazards = ctx.skills.getUnsafeNeighborHazards(zone101)
        local mobs = ctx.getActiveZoneLiveMonsters(zone101)
        local mob = ctx.pickBestSafeMob(mobs, State.getHRP(), now, hazards, hazards.hasHazard and Config.get("cb_avoid_unsafe_neighbor") == true)
        if not mob then
            ctx.skills.endSoulAttack()
            ctx.skills.endKillingIntent()
            State.isCombatEngaged = false
            State.combatStance = "Idle"
            tracker.stallModel = nil
            ctx.positionNearTarget(zone101.position, nil, stance, hazards, false, false)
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
            ctx.skills.endSoulAttack()
            ctx.setActiveMob(nil)
            tracker.stallModel = nil
            return
        end
        ctx.setActiveMob(mob)
        State.isCombatEngaged = true
        State.combatStance = stance
        TrainService.unequipTrainingLocks()
        TrainService.unequipChainIfNeeded()
        ctx.maintainCombatDumbbell()
        local clusterPos = ctx.skills.pickBestClusterPos(mobs, 30)
        ctx.positionNearTarget(mob.hrp.Position, mob, stance, hazards, false, false)
        local liveHp = (mob.humanoid and mob.humanoid.Health) or mob.health or 0
        local liveMaxHp = (mob.humanoid and mob.humanoid.MaxHealth) or mob.maxHealth or 0
        State.setCurrentZone(zone101.label)
        State.setCombatTarget(string.format("%s (%s/%s)", tostring(mob.displayName), State.formatNumber(liveHp), State.formatNumber(liveMaxHp)))
        State.setDoing("Christmas Event: Krampus (" .. summary .. ")", "Combat")
        ctx.skills.attackMob(mob, zone101, clusterPos, stance, mobs, hazards)
    end)
    ctx.endTickSnapshot()
    if zone101Unsafe then
        ctx.cleanupIfIdle()
        return false
    end
    if not okRun then
        Watcher.recordRuntimeError("xmas_pilot", errRun)
    end
    return true
end


CombatModes.findBestSniperSkill = findBestSniperSkill
CombatModes.findZoneById = findZoneById
CombatModes.updateHuntIndexSnapshot = updateHuntIndexSnapshot
CombatModes.resolveHuntIndexTarget = resolveHuntIndexTarget
CombatModes.stepGlassCannonSniper = stepGlassCannonSniper

function CombatModes.bind(newCtx)
    ctx = newCtx
    v3State = newCtx and newCtx.v3State or v3State
    tracker = newCtx and newCtx.tracker or tracker
    if not v3State then
        return
    end
    function v3State.isSniperSkillReady(skillId, meta, now)
        if not skillId or type(meta) ~= "table" then
            return false
        end
        local t = now or os.clock()
        if meta.isSwordRain == true then
            return ctx.skills.isSkillReady("SwordRain")
        end
        local speedMult = State.hasFastSkillSpeed() and 0.5 or 1.0
        local cdKey = "Special_" .. tostring(skillId)
        local srvKey = tostring(meta.cdKey or "SpecialSkillAt")
        local lastCast = ctx.skills.lastSkillAt[cdKey] or 0
        local cdSec = (tonumber(meta.cooldown) or 3.0) * speedMult
        local srvUntil = v3State.specialCdUntil[srvKey] or 0
        return (t - lastCast) >= cdSec and t >= srvUntil and (t - v3State.lastSpecialCastAt) >= ctx.skills.SPECIAL_GLOBAL_SPACING_SEC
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
                        if z and ctx.skills.isZoneSafe(z) == true then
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
end

function CombatModes.destroy()
    activeHuntZoneId = nil
    lastIndexClaimAt = 0
    huntIndexState.status = "Idle"
    huntIndexState.targetId = nil
    huntIndexState.targetName = "-"
    huntIndexState.owned = 0
    huntIndexState.total = 0
    huntIndexState.completedSets = 0
    huntIndexState.totalSets = 0
end

return CombatModes
