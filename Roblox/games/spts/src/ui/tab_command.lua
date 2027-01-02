-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local AutoBest = require("services/auto_best")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")
local Oracle = require("ui/oracle")

-- --- Module ---
local TabCommand = {
    _compactCache = {},
}

-- --- Helpers ---
local function stripZoneDetail(zoneStr)
    return Telemetry.shortenZoneLabel(zoneStr)
end

local function buildSyncEtaSnapshot()
    local stat = tostring(State.activeTrainStat or "FS")
    local okEta, eta = pcall(QuestService.getActiveTrainingEta, stat)
    if not okEta or type(eta) ~= "table" or not eta.stat then
        return nil
    end
    local cur = tonumber(eta.current) or 0
    local req = tonumber(eta.req) or 0
    local pct = (req > 0) and math.clamp((cur / req) * 100, 0, 100) or 0
    local qLabel = tostring(eta.questLabel or eta.stat or stat)
    local parenKey = string.match(qLabel, "%(([^%)]+)%)")
    local num = string.match(qLabel, "#(%d+)")
    local qKey = parenKey or (num and (tostring(eta.stat) .. num) or tostring(eta.stat))
    return {
        questLabel = qLabel,
        questKey = qKey,
        stat = tostring(eta.stat),
        progressPct = pct,
        etaShortText = tostring(eta.etaShortText or eta.etaText or "?"),
        ratePerSec = tonumber(eta.ratePerSec) or 0,
    }
end

local function applyConfigPatch(hub, patch, ctx)
    local prevSup = ctx and ctx.suppressDynamicCallback
    if ctx then
        ctx.suppressDynamicCallback = true
    end
    pcall(function()
        for k, v in pairs(patch) do
            Config.set(k, v)
            if type(v) == "boolean" then
                local tog = hub and hub.Toggles and hub.Toggles[k]
                if tog and type(tog.SetValue) == "function" then
                    pcall(tog.SetValue, tog, v)
                end
            elseif type(v) == "number" then
                local opt = hub and hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    pcall(opt.SetValue, opt, v)
                end
            elseif k == "cb_hunt_index_target" then
                local opt = hub and hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    local zoneNum = tonumber(string.match(tostring(v), "Zone (%d+)"))
                    local targetOpt = zoneNum and Theme.findOptionByPattern(ctx and ctx.huntIndexTargetOpts, zoneNum, "Zone (%d+)") or "Auto Lowest"
                    pcall(opt.SetValue, opt, targetOpt or tostring(v))
                end
            else
                local opt = hub and hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    pcall(opt.SetValue, opt, tostring(v))
                end
            end
        end
        if hub and hub.Toggles then
            if patch.tr_enabled ~= nil and hub.Toggles.dash_tr_enabled and type(hub.Toggles.dash_tr_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_tr_enabled.SetValue, hub.Toggles.dash_tr_enabled, patch.tr_enabled == true)
            end
            if patch.cb_enabled ~= nil and hub.Toggles.dash_cb_enabled and type(hub.Toggles.dash_cb_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_cb_enabled.SetValue, hub.Toggles.dash_cb_enabled, patch.cb_enabled == true)
            end
        end
    end)
    if ctx then
        ctx.suppressDynamicCallback = prevSup == true
    end
    if patch.pause_all ~= nil then
        State.setPaused(patch.pause_all == true or State.updateGuardPaused == true)
    end
    Config.flushIfDirty(true)
end

local function resolveDecisionTraceBase()
    if State.updateGuardPaused == true then
        return "Update Guard Paused"
    end
    if State.paused == true then
        return "Paused (Manual)"
    end
    if State.isEvading == true or State.isCombatRetreating == true then
        return "Evading / HP Retreat"
    end
    if State.isQuestTalking == true then
        return "Quest Dialogue Active"
    end
    if State.isRollingPack == true then
        return "Rolling Gear Pack"
    end
    if Config.get("event_xmas_auto_enabled") == true then
        local pilot = CombatService.getChristmasEventPilotStatus()
        return "Event Pilot > " .. tostring((type(pilot) == "table" and pilot.trace) or "Christmas Krampus")
    end
    local mode = tostring(State.activeMode or "Idle")
    local doing = tostring(State.doing or "")
    if mode == "Evade" then
        return "Evading / Instant Hop"
    end
    if mode == "Rep" or Config.get("rep_enabled") == true then
        return (tostring(Config.get("rep_side") or "") == "All Players (Rampage)")
            and "PvP Rampage > Hunting All"
            or ("PvP Rep > " .. tostring(Config.get("rep_side") or "Hunt"))
    end
    if State.isDumbbellMobSync == true then
        return string.find(doing, "Blitz", 1, true)
            and "Auto-Sync: FS Dumbbell + Shard Blitz"
            or "Auto-Sync: FS Dumbbell + Mob Farm"
    end
    if mode == "Combat" then
        if Config.get("cb_hunt_index_enabled") == true then
            return "Combat Priority > Hunt Index"
        end
        if CombatService.isAutoFinishSafeIndexActive() == true then
            return "Combat Priority > Auto-Finish Safe Index"
        end
        local zm = tostring(Config.get("cb_zone_mode") or "Combat")
        if string.find(zm, "Blitz", 1, true) or string.find(doing, "Blitz", 1, true) then
            return "Combat Priority > Shard Blitz"
        end
        return "Combat Priority > " .. tostring(State.currentZone or "Mob Farm")
    end
    if string.sub(mode, 1, 5) == "Train" then
        if type(TrainService.getActiveBreakpointSnipe) == "function" then
            local snipe = TrainService.getActiveBreakpointSnipe()
            if type(snipe) == "table" and snipe.stat then
                return string.format("Breakpoint Snipe: %s -> %s", tostring(snipe.stat), tostring(snipe.label or (snipe.stat .. " Next Tier")))
            end
        end
        if State.activeTrainReason == "zone_push" then
            local zp = TrainService.getActiveZonePushInfo()
            if type(zp) == "table" then
                return string.format("Zone-Push > Zone %s (%s %d%%)", tostring(zp.zoneId), tostring(zp.stat), tonumber(zp.pct) or 0)
            end
        end
        local trMode = tostring(Config.get("tr_mode") or "Manual")
        local stat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
        if string.find(trMode, "Quest", 1, true) then
            local btMode = tostring(Config.get("tr_bt_mode") or "")
            if stat == "BT" and string.find(btMode, "Death", 1, true) then
                return "Quest Priority > BT Death-Train"
            end
            return "Quest Priority > " .. stat .. " Ladder"
        end
        return "Manual Training > " .. stat
    end
    if Config.get("tr_enabled") ~= true and Config.get("cb_enabled") ~= true and Config.get("cb_hunt_index_enabled") ~= true then
        return "Idle (No Active Loops)"
    end
    return "Standby / Routing"
end

function TabCommand.resolveDecisionTrace()
    local trace = resolveDecisionTraceBase()
    if State.isDeltaKeyLocked() == true then
        trace = trace .. " | KEY-LOCK"
    end
    return trace
end

local function resolveAnchoredRoiStat(activeStat)
    local _, _, trainReason, longTerm = State.getRecentTrainStats(20)
    if (trainReason == "priority_daily" or trainReason == "priority_weekly")
        and type(longTerm) == "string"
        and longTerm ~= ""
    then
        return longTerm
    end
    return activeStat
end

local function formatPendingPeriodicTags(sum)
    if type(sum) ~= "table" then
        return ""
    end
    local parts = {}
    local skipped = tonumber(sum.totalSkipped) or 0
    if skipped > 0 then
        table.insert(parts, string.format("D:%d / W:%d skipped", tonumber(sum.dailySkipped) or 0, tonumber(sum.weeklySkipped) or 0))
    end
    local alivePending = tonumber(sum.alivePending) or 0
    if alivePending > 0 then
        table.insert(parts, string.format("AL:%d pending", alivePending))
    end
    local mobPending = tonumber(sum.disabledMobPending) or 0
    if mobPending > 0 then
        table.insert(parts, string.format("MK:%d off", mobPending))
    end
    return table.concat(parts, " | ")
end

local function fetchPeriodicSummarySafe(eta)
    if type(eta) == "table" and type(eta.periodicFilter) == "table" then
        return eta.periodicFilter
    end
    local okSum, sum = pcall(QuestService.getPeriodicFilterSummary)
    if okSum and type(sum) == "table" then
        return sum
    end
    return nil
end

function TabCommand.getLiveGoalSnapshot(opts)
    local isCompact = type(opts) == "table" and opts.compact == true
    local mode = tostring(State.activeMode or "Idle")
    local doing = tostring(State.doing or "Idle")
    local tag, statusState, accent
    if State.updateGuardPaused == true then
        tag, statusState, accent = "UPDATE PAUSE", "paused", "danger"
    elseif State.paused == true then
        tag, statusState, accent = "PAUSED", "paused", "danger"
    elseif State.isEvading == true or State.isCombatRetreating == true then
        tag, statusState, accent = "RETREAT", "retreat", "gold"
    elseif mode == "Evade" then
        tag, statusState, accent = "EVADE", "retreat", "gold"
    elseif mode == "Combat" or string.find(doing, "Blitz", 1, true) then
        tag, statusState, accent = "BLITZ", "blitz", "blitz"
    elseif mode == "Idle" and Config.get("tr_enabled") ~= true and Config.get("cb_enabled") ~= true and Config.get("cb_hunt_index_enabled") ~= true then
        tag, statusState, accent = "IDLE", "idle", "active"
    else
        tag, statusState, accent = "ACTIVE", "active", "active"
    end

    local rawHp = tonumber(State.getHpPercent())
    local hpPct = Theme.isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
    local stats = (not isCompact) and (State.getAllStats() or {}) or {}
    local dk = (type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil
    local antiBan = (not isCompact and type(State.getAntiBanTelemetry) == "function") and State.getAntiBanTelemetry() or nil
    local rankTokMin = (not isCompact and type(State.getRankTokenPerMin) == "function") and (tonumber(State.getRankTokenPerMin()) or 0) or 0
    local pendingTokenGift = (not isCompact and type(State.getPendingTokenGift) == "function") and (tonumber(State.getPendingTokenGift()) or 0) or 0
    local weekendStatus = "Normal"
    if not isCompact then
        pcall(function()
            local evSnap = Registry.getLiveEventsSnapshot()
            if type(evSnap) == "table" and type(evSnap.weekendStatus) == "string" then
                weekendStatus = evSnap.weekendStatus
            end
        end)
    end
    local snap = {
        mode = mode,
        doing = doing,
        statusTag = tag,
        statusState = statusState,
        accent = accent,
        hpPct = hpPct,
        isCombat = (mode == "Combat"),
        goalLabel = "Active Goal",
        progressPct = 0,
        etaText = "?",
        rateText = "--",
        valText = "",
        sampleVal = 0,
        readout = "",
        metricKey = "",
        barColor = "active",
        killHr = 0,
        shardHr = 0,
        activeStat = nil,
        eta = nil,
        roiStat = nil,
        roiInfo = nil,
        roiLoaded = false,
        stats = stats,
        deltaKey = dk,
        antiBan = antiBan,
        rankTokMin = rankTokMin,
        pendingTokenGift = pendingTokenGift,
        weekendStatus = weekendStatus,
        nextBreakpoint = nil,
    }

    if snap.isCombat then
        local zoneLabel = tostring(State.currentZone or "Mob Farm")
        zoneLabel = string.gsub(zoneLabel, " %([^)]*%)$", "")
        zoneLabel = string.gsub(zoneLabel, " %- .*$", "")
        snap.goalLabel = "Combat: " .. zoneLabel
        snap.progressPct = hpPct
        snap.valText = string.format("HP %d%%", hpPct)
        snap.etaText = "Live"
        snap.barColor = "blitz"
        if Config.get("cb_hunt_index_enabled") == true then
            local okIdx, idxTxt = pcall(CombatService.getHuntIndexTelemetryText)
            if okIdx and type(idxTxt) == "string" then
                local done, total = string.match(idxTxt, "(%d+)/(%d+)")
                if done and total and tonumber(total) > 0 then
                    snap.progressPct = math.clamp((tonumber(done) / tonumber(total)) * 100, 0, 100)
                    snap.goalLabel = "Hunt Index"
                    snap.valText = string.format("%s/%s Sets", done, total)
                end
            end
        end
        local gains = State.getSessionGains() or {}
        local elapsed = math.max(1, tonumber(gains.elapsedSec) or 1)
        snap.killHr = ((tonumber(gains.Kills) or 0) / elapsed) * 3600
        local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
        snap.shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or 0
        snap.rateText = string.format("+%s Shards/hr", State.formatNumber(snap.shardHr))
        if State.isDumbbellMobSync == true then
            local nowSync = os.clock()
            local syncEta = nil
            if isCompact then
                local c = TabCommand._compactCache
                local cKey = "sync|" .. tostring(State.activeTrainStat) .. "|" .. tostring(State.currentZone)
                if type(c) == "table" and c.key == cKey and (nowSync - (c.at or 0)) < 3.0 then
                    syncEta = c.syncEta
                else
                    syncEta = buildSyncEtaSnapshot()
                    TabCommand._compactCache = {
                        key = cKey,
                        at = nowSync,
                        syncEta = syncEta,
                    }
                end
            else
                syncEta = buildSyncEtaSnapshot()
            end
            if type(syncEta) == "table" then
                snap.syncEta = syncEta
                snap.goalLabel = "Blitz + " .. tostring(syncEta.questLabel)
                snap.progressPct = syncEta.progressPct
                snap.valText = string.format("%s | ETA %s", State.formatPct(syncEta.progressPct), tostring(syncEta.etaShortText))
                snap.etaText = tostring(syncEta.etaShortText)
            end
        end
        if snap.shardHr > 0 then
            snap.sampleVal = snap.shardHr
            snap.readout = snap.rateText
            snap.metricKey = "combat:Shards"
        else
            snap.sampleVal = snap.killHr
            snap.readout = string.format("%s Kills/hr", State.formatNumber(snap.killHr))
            snap.metricKey = "combat:Kills"
        end
        if isCompact then
            snap.activeStat = State.activeTrainStat
            return snap
        end
        local activeStat = select(1, TrainService.resolveTargetStat())
        snap.activeStat = activeStat
        local roiStat = resolveAnchoredRoiStat(activeStat)
        snap.roiStat = roiStat
        local okRoiEta, roiEta = pcall(QuestService.getActiveTrainingEta, roiStat)
        snap.eta = (okRoiEta and type(roiEta) == "table") and roiEta or nil
        snap.etaError = (not okRoiEta) and tostring(roiEta) or nil
        local okRoi, roiInfo = pcall(UpgradeService.getTokenRoiInfo, roiStat, snap.eta)
        snap.roiInfo = (okRoi and type(roiInfo) == "table") and roiInfo or nil
        snap.roiLoaded = true
        if activeStat and type(Registry.getNextTrainingBreakpoint) == "function" then
            local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, activeStat)
            if okBp and type(bp) == "table" then
                snap.nextBreakpoint = bp
            end
        end
        return snap
    end

    if isCompact then
        local now = os.clock()
        local cacheKey = tostring(State.activeTrainStat) .. "|" .. tostring(mode) .. "|" .. tostring(State.activeTrainReason) .. "|" .. tostring(State.currentZone)
        local c = TabCommand._compactCache
        if type(c) == "table" and c.key == cacheKey and (now - (c.at or 0)) < 4.0 then
            snap.activeStat = c.activeStat or State.activeTrainStat
            snap.goalLabel = c.goalLabel
            snap.progressPct = c.progressPct
            snap.etaText = c.etaText
            snap.rateText = c.rateText
            snap.valText = c.valText
            snap.sampleVal = c.sampleVal
            snap.readout = c.readout
            snap.metricKey = c.metricKey
            snap.barColor = c.barColor
            return snap
        end
    end
    local activeStat = select(1, TrainService.resolveTargetStat())
    snap.activeStat = activeStat
    local roiStat = (not isCompact) and resolveAnchoredRoiStat(activeStat) or nil
    snap.roiStat = roiStat
    if not isCompact and activeStat and type(Registry.getNextTrainingBreakpoint) == "function" then
        local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, activeStat)
        if okBp and type(bp) == "table" then
            snap.nextBreakpoint = bp
        end
    end
    local okZp, zpEta = pcall(TrainService.getActiveZonePushEta)
    local okEta, eta = false, nil
    if okZp and type(zpEta) == "table" then
        okEta, eta = true, zpEta
    else
        okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
    end
    snap.eta = (okEta and type(eta) == "table") and eta or nil
    snap.etaError = (not okEta) and tostring(eta) or nil
    if not isCompact then
        local roiEta = snap.eta
        if roiStat ~= activeStat then
            local okRoiEta, fetchedRoiEta = pcall(QuestService.getActiveTrainingEta, roiStat)
            roiEta = (okRoiEta and type(fetchedRoiEta) == "table") and fetchedRoiEta or nil
        end
        local okRoi, roiInfo = pcall(UpgradeService.getTokenRoiInfo, roiStat, roiEta)
        snap.roiInfo = (okRoi and type(roiInfo) == "table") and roiInfo or nil
        snap.roiLoaded = true
    end
    if okEta and type(eta) == "table" and eta.metadataLoading == true then
        local statKey = tostring(activeStat or "FS")
        local rateSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
        local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
        snap.progressPct = 0
        snap.goalLabel = "Loading Quest Data..."
        snap.etaText = "Loading..."
        snap.valText = "Loading Quest Data..."
        snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
        snap.sampleVal = rateHr
        snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
        snap.metricKey = "loading:" .. statKey
        snap.barColor = "gold"
    elseif okEta and type(eta) == "table" and eta.stat then
        local cur = tonumber(eta.current) or 0
        local req = tonumber(eta.req) or 0
        local pct = req > 0 and math.clamp((cur / req) * 100, 0, 100) or 100
        local rateHr = math.max(0, (tonumber(eta.ratePerSec) or 0) * 3600)
        local shortEta = tostring(eta.etaShortText or eta.etaText or "?")
        snap.progressPct = pct
        snap.etaText = shortEta
        snap.goalLabel = string.format("%s (%s)", tostring(eta.questLabel or "Quest"), tostring(eta.stat))
        snap.rateText = string.format("+%s/hr", State.formatNumber(rateHr))
        snap.valText = string.format("%s | ETA %s", State.formatPct(pct), shortEta)
        if not isCompact and tostring(roiStat) == tostring(eta.stat) and type(snap.roiInfo) == "table" then
            local effSec = tonumber(snap.roiInfo.effectiveEtaSec)
            local baseSec = tonumber(eta.etaSec)
            if effSec and effSec > 0 and baseSec and effSec < (baseSec - 60) then
                snap.valText = snap.valText .. string.format(" (Eff %s)", State.formatDuration(effSec))
            end
        end
        snap.sampleVal = rateHr
        snap.readout = snap.rateText
        snap.metricKey = "train:" .. tostring(eta.stat)
        snap.barColor = "gold"
    elseif okEta and type(eta) == "table" then
        local cur = tonumber(eta.current) or 0
        local req = tonumber(eta.req) or 0
        local statKey = tostring(activeStat or "FS")
        local rateSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
        local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
        snap.goalLabel = tostring(eta.questLabel or eta.questType or "Quest")
        snap.progressPct = (req > 0) and math.clamp((cur / req) * 100, 0, 100) or 0
        snap.etaText = tostring(eta.etaText or "Extra Goal")
        snap.valText = tostring(eta.etaText or "Extra Goal")
        snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
        snap.sampleVal = rateHr
        snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
        snap.barColor = "gold"
        snap.metricKey = "quest_extra:" .. snap.goalLabel
    elseif not okEta then
        local statKey = tostring(activeStat or "FS")
        local rateSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
        local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
        snap.progressPct = 0
        snap.goalLabel = "ETA Error"
        snap.etaText = "ETA Error"
        snap.valText = "ETA Error"
        snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
        snap.sampleVal = rateHr
        snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
        snap.metricKey = "eta_error:" .. statKey
        snap.barColor = "danger"
    else
        local statKey = tostring(activeStat or "FS")
        local rateSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
        local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
        local sum = fetchPeriodicSummarySafe(nil)
        local skipped = (sum and tonumber(sum.totalSkipped)) or 0
        local alivePending = (sum and tonumber(sum.alivePending)) or 0
        local mobPending = (sum and tonumber(sum.disabledMobPending)) or 0
        local metaLoading = (sum and sum.metadataLoading == true)
        if metaLoading then
            snap.progressPct = 0
            snap.goalLabel = "Loading Quest Data..."
            snap.etaText = "Loading..."
            snap.valText = "Loading Quest Data..."
            snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
            snap.sampleVal = rateHr
            snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
            snap.metricKey = "loading:" .. statKey
            snap.barColor = "gold"
        elseif skipped > 0 or alivePending > 0 or mobPending > 0 then
            local fallbackStat = tostring(Config.get("tr_fallback_stat") or statKey)
            local tagText = formatPendingPeriodicTags(sum)
            snap.progressPct = 100
            snap.goalLabel = (skipped > 0)
                and ("ETA-Filtered -> " .. fallbackStat .. " Fallback")
                or (fallbackStat .. " Fallback (Pending)")
            snap.valText = tagText
            snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
            snap.sampleVal = rateHr
            snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
            snap.metricKey = "filtered_fallback:" .. statKey
            snap.barColor = "gold"
        else
            snap.progressPct = 100
            snap.goalLabel = "Quest Goals Met"
            snap.valText = statKey .. " Fallback"
            snap.rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rateHr))
            snap.sampleVal = rateHr
            snap.readout = string.format("+%s/hr", State.formatNumber(rateHr))
            snap.metricKey = "fallback:" .. statKey
            snap.barColor = "active"
        end
    end
    if isCompact then
        TabCommand._compactCache = {
            key = tostring(State.activeTrainStat) .. "|" .. tostring(mode) .. "|" .. tostring(State.activeTrainReason) .. "|" .. tostring(State.currentZone),
            at = os.clock(),
            activeStat = activeStat,
            goalLabel = snap.goalLabel,
            progressPct = snap.progressPct,
            etaText = snap.etaText,
            rateText = snap.rateText,
            valText = snap.valText,
            sampleVal = snap.sampleVal,
            readout = snap.readout,
            metricKey = snap.metricKey,
            barColor = snap.barColor,
        }
    end
    return snap
end

local function resolveHeroState(sharedSnap)
    local snap = sharedSnap or TabCommand.getLiveGoalSnapshot()
    local mode, doing = snap.mode, snap.doing
    local tag, state, accent = snap.statusTag, snap.statusState, snap.accent
    local hpPct = snap.hpPct

    local stats = (type(snap.stats) == "table" and snap.stats.TP ~= nil) and snap.stats or (State.getAllStats() or {})
    local tpStr = State.formatNumber(tonumber(stats.TP) or 0)
    local rankStr = Theme.escapeRichText(tostring(stats.Rank or State.getRankName() or "Unknown"))
    local tpLine = string.format('<font color="#F5B82E"><b>TP %s</b></font> <font color="#38BDF8"><b>| %s</b></font>', tpStr, rankStr)

    local zoneParts = {}
    local curZone = stripZoneDetail(State.currentZone)
    local curTarget = tostring(State.combatTarget or "")
    if #curZone > 0 and curZone ~= "None" then
        table.insert(zoneParts, "Zone: " .. Theme.escapeRichText(curZone))
    end
    if State.isDumbbellMobSync == true then
        table.insert(zoneParts, "Target: Dumbbell FS + Blitz")
    elseif #curTarget > 0 and curTarget ~= "None" then
        table.insert(zoneParts, "Target: " .. Theme.escapeRichText(curTarget))
    end
    local zoneLine = #zoneParts > 0
        and table.concat(zoneParts, " | ")
        or '<font color="#94A3B8">Zone: Idle</font>'

    local hpColor = hpPct >= 60 and Theme.GREEN or (hpPct >= 30 and Theme.GOLD or Theme.RED)
    local deaths = tonumber(State.deaths) or 0
    local dodges = (tonumber(State.proxDodgeCount) or 0)
        + (tonumber(State.uiDodgeCount) or 0)
        + (tonumber(State.mobDodgeCount) or 0)
    local traceTxt = Theme.escapeRichText(TabCommand.resolveDecisionTrace())
    local dk = snap.deltaKey or ((type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil)
    local dkLine = ""
    if type(dk) == "table" then
        if dk.locked == true then
            dkLine = ' | <font color="#EF4444"><b>' .. Theme.escapeRichText(dk.shortText or "KEY-LOCK") .. '</b></font>'
        elseif dk.state == "WARNING" then
            local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
            dkLine = string.format(' | <font color="#F59E0B"><b>WARN %dm</b></font>', wm)
        elseif dk.state == "ARMED" then
            dkLine = ' | <font color="#34D399"><b>Key: ' .. Theme.escapeRichText(dk.shortText or "OK") .. '</b></font>'
        end
    end

    local metrics = string.format(
        "%s\n%s\n<font color=\"%s\">HP %d%%</font> | Deaths %d | Dodges %d%s\n<font color=\"#F5B82E\">Trace: %s</font>",
        tpLine,
        zoneLine,
        hpColor,
        hpPct,
        deaths,
        dodges,
        dkLine,
        traceTxt
    )
    local okB, bs = pcall(require, "services/brain_service")
    if okB and type(bs) == "table" and type(bs.getDecisionSummary) == "function" then
        local okBd, bd = pcall(bs.getDecisionSummary)
        if okBd and type(bd) == "table" and type(bd.rationale) == "string" and #bd.rationale > 0 and bd.kind ~= "IDLE" then
            local rat = bd.rationale
            if #rat > 84 then
                rat = string.sub(rat, 1, 81) .. "..."
            end
            metrics = metrics .. string.format('\n<font color="#38BDF8">Brain: %s</font>', Theme.escapeRichText(rat))
        end
    end
    local heroTitle = mode
    if string.find(doing, "Blitz", 1, true) then
        heroTitle = "Shard Blitz"
    elseif string.sub(mode, 1, 5) == "Train" and string.match(doing, "^Training%s+%w+%s*%(") then
        local statTag = string.match(doing, "^Training%s+(%w+)") or tostring(snap.activeStat or "Stat")
        if statTag == "BT" and string.find(doing, "Death%-Train") then
            heroTitle = "Training BT (Death-Train)"
        else
            heroTitle = "Training " .. statTag
        end
    elseif doing ~= "" and doing ~= "Idle" and doing ~= mode then
        heroTitle = doing
    end
    return {
        title = heroTitle,
        tag = tag,
        state = state,
        accent = accent,
        metrics = metrics,
    }
end

TabCommand.resolveHeroState = resolveHeroState

function TabCommand.resolveNextBestAction(snap)
    local s = type(snap) == "table" and snap or {}
    local dk = type(s.deltaKey) == "table" and s.deltaKey or {}
    if dk.locked == true then
        return "KEY-LOCK ACTIVE", "Renew Delta key now", "danger"
    end
    if dk.state == "WARNING" then
        local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
        return string.format("Key Warn %dm", wm), "Prepare key renewal", "gold"
    end
    local giftAmt = tonumber(s.pendingTokenGift) or 0
    if giftAmt > 0 then
        return "Claim 4x Gift", "+" .. State.formatNumber(giftAmt) .. " Tokens ready", "active"
    end
    if tostring(s.weekendStatus or "") == "Active (x2)" and type(s.nextBreakpoint) == "table" then
        local bpLabel = tostring(s.nextBreakpoint.label or s.nextBreakpoint.stat or "Next Zone")
        return "x2 Pivot: " .. tostring(s.activeStat or "Train"), bpLabel, "blitz"
    end
    local evSnap = nil
    pcall(function()
        evSnap = Registry.getLiveEventsSnapshot()
    end)
    if type(evSnap) == "table" and type(evSnap.quests) == "table" then
        for _, q in ipairs(evSnap.quests) do
            if type(q) == "table" and q.claimed ~= true then
                if q.readyToClaim == true then
                    return "Claim Special", tostring(q.name or q.id or "Event"), "active"
                end
                if tostring(q.id or "") == "FrostWraithQuest" and (tonumber(q.readinessPct) or 0) >= 85 then
                    return "FrostWraith Ready", string.format("%.0f%% ready", tonumber(q.readinessPct) or 0), "blitz"
                end
            end
        end
    end
    if Config.get("rep_hero_opportunist") == true then
        local okR, repSvc = pcall(require, "services/rep_service")
        if okR and type(repSvc) == "table" and type(repSvc.getHeroOppStatus) == "function" then
            local okSt, st = pcall(repSvc.getHeroOppStatus)
            if okSt and type(st) == "table" and st.state == "ARMED" then
                return "Hero Opp Ready", "Watch villains (+5%/t)", "info"
            end
        end
    end
    if type(s.goalLabel) == "string"
        and #s.goalLabel > 0
        and s.goalLabel ~= "Quest Goals Met"
        and s.goalLabel ~= "Loading Quest Data..."
        and not string.find(s.goalLabel, "ETA-Filtered", 1, true)
        and s.goalLabel ~= "ETA Error"
    then
        return tostring(s.goalLabel), string.format("%s | ETA %s", State.formatPct(tonumber(s.progressPct) or 0), tostring(s.etaText or "?")), "gold"
    end
    return "Farm " .. tostring(s.activeStat or "Best"), tostring(s.rateText or "Active"), "active"
end

local function isAuraHiddenSafe()
    local data = State.getClientData()
    if type(data) == "table" and type(data.Settings) == "table" and data.Settings.AuraConcealed == true then
        return true
    end
    if type(TrainService.inspectCharacterAuras) == "function" then
        local ok, info = pcall(TrainService.inspectCharacterAuras)
        if ok and type(info) == "table" then
            return info.visible ~= true
        end
    end
    return Config.get("surv_auto_conceal_aura") == true
end

local function syncToggleAndConfig(hub, key, nextVal)
    Config.set(key, nextVal == true)
    local tog = hub and hub.Toggles and hub.Toggles[key]
    if tog and type(tog.SetValue) == "function" then
        pcall(tog.SetValue, tog, nextVal == true)
    end
end

local function updateStatusChips(ctx, _sharedSnap)
    if not ctx or not ctx.cmdStatusChips or type(ctx.cmdStatusChips.setChips) ~= "function" then
        return
    end
    local hub = ctx.hub
    local invisOn = type(State.isLocalInvisible) == "function" and State.isLocalInvisible() == true
    local auraHidden = isAuraHiddenSafe()
    local f2pSafe = Config.get("surv_f2p_guard") == true
    local syncOn = Config.get("tr_dumbbell_farm_mobs") == true
    local strictStealth = Config.get("surv_strict_stealth") == true
    local renderOff = Config.get("perf_3d_disabled") == true
    pcall(ctx.cmdStatusChips.setChips, ctx.cmdStatusChips, {
        {
            label = "INVIS",
            value = invisOn and "ON" or "OFF",
            color = invisOn and "active" or "muted",
            onTap = function()
                local nextVal = not (Config.get("surv_auto_invis") == true)
                syncToggleAndConfig(hub, "surv_auto_invis", nextVal)
                if hub and type(hub.notify) == "function" then
                    hub:notify("Stealth", "Auto-Invis: " .. (nextVal and "ON" or "OFF"), 2, "shield")
                end
            end,
        },
        {
            label = "AURA",
            value = auraHidden and "HID" or "VIS",
            color = auraHidden and "active" or "gold",
            onTap = function()
                local ok = TrainService.toggleConcealAuraNow()
                if hub and type(hub.notify) == "function" then
                    hub:notify("Aura", ok and "Toggled aura visibility" or "Aura toggle failed", 2, ok and "check" or "alert-triangle")
                end
            end,
        },
        {
            label = "F2P",
            value = f2pSafe and "SAFE" or "OPEN",
            color = f2pSafe and "active" or "danger",
            onTap = function()
                local nextVal = not (Config.get("surv_f2p_guard") == true)
                syncToggleAndConfig(hub, "surv_f2p_guard", nextVal)
                if type(TrainService.applyF2pGiftGuard) == "function" then
                    pcall(TrainService.applyF2pGiftGuard, nextVal)
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("F2P Guard", nextVal and "Gift block enabled" or "Gifts allowed", 2, "shield")
                end
            end,
        },
        {
            label = "SYNC",
            value = (State.isDumbbellMobSync == true) and "DB+MOB" or (syncOn and "ARMED" or "OFF"),
            color = (State.isDumbbellMobSync == true) and "blitz" or (syncOn and "active" or "muted"),
            onTap = function()
                local nextVal = not (Config.get("tr_dumbbell_farm_mobs") == true)
                syncToggleAndConfig(hub, "tr_dumbbell_farm_mobs", nextVal)
                if hub and type(hub.notify) == "function" then
                    hub:notify("Dual-Sync", "Dumbbell Mob Sync: " .. (nextVal and "ON" or "OFF"), 2, "zap")
                end
            end,
        },
        {
            label = "STEALTH",
            value = strictStealth and "STRICT" or "STD",
            color = strictStealth and "active" or "muted",
            onTap = function()
                local nextVal = not (Config.get("surv_strict_stealth") == true)
                syncToggleAndConfig(hub, "surv_strict_stealth", nextVal)
                if hub and type(hub.notify) == "function" then
                    hub:notify("Stealth", "Strict Stealth: " .. (nextVal and "ON" or "OFF"), 2, "shield")
                end
            end,
        },
        {
            label = "3D",
            value = renderOff and "OFF" or "ON",
            color = renderOff and "gold" or "active",
            onTap = function()
                local nextVal = not (Config.get("perf_3d_disabled") == true)
                syncToggleAndConfig(hub, "perf_3d_disabled", nextVal)
                if type(PerfService.set3dRenderDisabled) == "function" then
                    pcall(PerfService.set3dRenderDisabled, nextVal)
                end
                if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
                    ctx.afkOverlay:setVisible(nextVal)
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("Render", nextVal and "3D Disabled (AFK Overlay)" or "3D Restored", 2, "cpu")
                end
            end,
        },
    })
end

local function updatePipelineBar(ctx, sharedSnap)
    if not ctx or not ctx.cmdPipelineBar or type(ctx.cmdPipelineBar.setStages) ~= "function" then
        return
    end
    local ok, stages = pcall(Telemetry.getDecisionPipeline, sharedSnap)
    if ok and type(stages) == "table" then
        if type(TrainService.getActiveBreakpointSnipe) == "function" then
            local snipe = TrainService.getActiveBreakpointSnipe()
            if type(snipe) == "table" and snipe.stat and stages[#stages] then
                stages[#stages].text = string.format("Breakpoint Snipe: %s -> %s", tostring(snipe.stat), tostring(snipe.label or snipe.stat))
                stages[#stages].color = "gold"
            end
        end
        pcall(ctx.cmdPipelineBar.setStages, ctx.cmdPipelineBar, stages)
    end
end

local function updateRoadmapTable(ctx, sharedSnap)
    if not ctx or not ctx.cmdRoadmapTable or type(ctx.cmdRoadmapTable.setRows) ~= "function" then
        return
    end
    local ok, rows = pcall(Telemetry.getMilestoneRoadmapRows, sharedSnap)
    if ok and type(rows) == "table" then
        pcall(ctx.cmdRoadmapTable.setRows, ctx.cmdRoadmapTable, rows)
    end
end

local function applyChartSample(ctx, sharedSnap, forceSeries, now, lastRefreshAt)
    if not ctx or not ctx.cmdSparkChart then
        return
    end
    local metricId = (ctx.cmdChartTabs and type(ctx.cmdChartTabs.getActive) == "function" and ctx.cmdChartTabs:getActive())
        or ctx.cmdChartMetricId
        or "AUTO"
    local sample = Telemetry.getChartMetricSample(metricId, sharedSnap)
    if type(sample) ~= "table" then
        return
    end
    pcall(ctx.cmdSparkChart.setColor, ctx.cmdSparkChart, sample.color or "gold")
    if type(ctx.cmdSparkChart.setTitle) == "function" and sample.title then
        pcall(ctx.cmdSparkChart.setTitle, ctx.cmdSparkChart, sample.title)
    end
    local key = tostring(metricId) .. ":" .. tostring(sharedSnap and sharedSnap.metricKey or "")
    if forceSeries or ctx.cmdSparkMetricKey ~= key then
        ctx.cmdSparkMetricKey = key
        if lastRefreshAt then
            lastRefreshAt["cmdSparkPush"] = now or os.clock()
        end
        pcall(ctx.cmdSparkChart.setSeries, ctx.cmdSparkChart, sample.series or { sample.value or 0 }, sample.readout or "0")
    elseif lastRefreshAt and ((now or os.clock()) - (lastRefreshAt["cmdSparkPush"] or 0)) >= 2.0 then
        lastRefreshAt["cmdSparkPush"] = now or os.clock()
        pcall(ctx.cmdSparkChart.push, ctx.cmdSparkChart, sample.value or 0, sample.readout or "0")
    end
end

local function updateKpiGrid(ctx, sharedSnap)
    if not ctx or not ctx.cmdKpiGrid or type(ctx.cmdKpiGrid.setCells) ~= "function" then
        return
    end
    local snap = sharedSnap or TabCommand.getLiveGoalSnapshot()
    local dk = type(snap.deltaKey) == "table" and snap.deltaKey or {}
    local dkVal = tostring(dk.shortText or "Untracked")
    local dkState = tostring(dk.state or "UNTRACKED")
    local dkColor = "muted"
    if dk.locked == true then
        dkColor = "danger"
    elseif dkState == "WARNING" then
        dkColor = "gold"
    elseif dkState == "ARMED" then
        dkColor = "active"
    end
    local dkSub = string.format("[%s]", dkState)

    local isInstantTravel = tostring(Config.get("surv_travel_mode") or "Instant (Fast)") == "Instant (Fast)"
    local travelTag = "Instant (0ms)"
    if Config.get("cb_glass_cannon_sniper") == true then
        travelTag = "Sniper: Sky Perch"
    elseif not isInstantTravel then
        local ab = type(snap.antiBan) == "table" and snap.antiBan or {}
        travelTag = string.format("Ghost %.0f%%", tonumber(ab.ghostRatioPct) or 100)
    end
    local cell2
    if snap.isCombat then
        local yieldSub = string.format("+%s Shd/hr | %s", State.formatNumber(snap.shardHr), travelTag)
        cell2 = {
            label = "LIVE YIELD",
            value = State.formatNumber(snap.killHr) .. " K/hr",
            sub = yieldSub,
            color = "blitz",
        }
    else
        local actStat = tostring(snap.activeStat or State.activeTrainStat or "FS")
        local rateSec = tonumber(State.getRollingRatePerSec(actStat)) or 0
        local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
        cell2 = {
            label = "LIVE YIELD",
            value = string.format("%s +%s/hr", actStat, State.formatNumber(rateHr)),
            sub = travelTag,
            color = isInstantTravel and "active" or "gold",
        }
    end

    local s = type(snap.stats) == "table" and snap.stats or {}
    local tokMin = tonumber(snap.rankTokMin) or 0
    local ecoSub = string.format("+%s/m | %s Shd", State.formatNumber(tokMin), State.formatNumber(s.Shards))

    local advTitle, advSub, advCol = TabCommand.resolveNextBestAction(snap)

    pcall(ctx.cmdKpiGrid.setCells, ctx.cmdKpiGrid, {
        { label = "DELTA KEY", value = dkVal, sub = dkSub, color = dkColor },
        cell2,
        { label = "ECONOMY", value = State.formatNumber(s.Tokens) .. " Tok", sub = ecoSub, color = "gold" },
        { label = "ADVISOR", value = advTitle, sub = advSub, color = advCol },
    })
end

function TabCommand.formatQuestEtaRichText(sharedSnap)
    local eta = nil
    local etaErr = nil
    if type(sharedSnap) == "table" and sharedSnap.roiLoaded == true then
        eta = sharedSnap.eta
        etaErr = sharedSnap.etaError
    else
        local activeStat = (type(sharedSnap) == "table" and sharedSnap.activeStat) or select(1, TrainService.resolveTargetStat())
        local okZp, zpEta = pcall(TrainService.getActiveZonePushEta)
        if okZp and type(zpEta) == "table" then
            eta = zpEta
        else
            local okEta, fetchedEta = pcall(QuestService.getActiveTrainingEta, activeStat)
            if okEta then
                eta = (type(fetchedEta) == "table") and fetchedEta or nil
            else
                etaErr = tostring(fetchedEta)
            end
        end
    end
    local lines = {}
    if type(eta) == "table" and eta.metadataLoading == true then
        table.insert(lines, '<font color="#F5B82E"><b>Loading Quest Data...</b></font>')
    elseif type(eta) == "table" then
        local qLabel = Theme.escapeRichText(eta.questLabel or eta.questType or "Quest")
        local pSumHeader = fetchPeriodicSummarySafe(eta)
        local promotedTag = ""
        if type(pSumHeader) == "table"
            and type(pSumHeader.promotedDailyKey) == "string"
            and #pSumHeader.promotedDailyKey > 0
            and (
                tostring(eta.questLabel or "") == pSumHeader.promotedDailyKey
                or string.find(tostring(eta.questLabel or ""), "(" .. pSumHeader.promotedDailyKey .. ")", 1, true)
            )
        then
            promotedTag = ' <font color="#34D399"><b>[Promoted]</b></font>'
        end
        local cur = tonumber(eta.current) or 0
        local req = tonumber(eta.req) or 0
        local pct = req > 0 and math.clamp((cur / req) * 100, 0, 100) or 100
        if eta.stat then
            table.insert(lines, string.format(
                '<font color="#60A5FA"><b>%s (%s)</b></font>%s: %s / %s (%s)',
                qLabel,
                Theme.escapeRichText(eta.stat),
                promotedTag,
                State.formatNumber(cur),
                State.formatNumber(req),
                State.formatPct(pct)
            ))
            local rawRate = (tonumber(eta.ratePerSec) or 0) * 3600
            local rateHr = Theme.isFiniteNum(rawRate) and math.max(0, rawRate) or 0
            local shortEta = eta.etaShortText or eta.etaText or "Calculating..."
            table.insert(lines, string.format(
                '<font color="#F5B82E"><b>Live (45s): +%s/hr | ETA: %s</b></font>',
                State.formatNumber(rateHr),
                Theme.escapeRichText(shortEta)
            ))
            if (tonumber(eta.jumpCount) or 0) > 0 and type(eta.nextJumpLabel) == "string" and #eta.nextJumpLabel > 0 then
                local jumpReqNum = tonumber(eta.nextJumpReq)
                if jumpReqNum and jumpReqNum > 0 then
                    table.insert(lines, string.format(
                        '<font color="#94A3B8">Next x%s: %s @ %s</font>',
                        State.formatNumber(tonumber(eta.nextJumpMult) or 1),
                        Theme.escapeRichText(eta.nextJumpLabel),
                        State.formatNumber(jumpReqNum)
                    ))
                else
                    table.insert(lines, string.format(
                        '<font color="#94A3B8">Next x%s: %s</font>',
                        State.formatNumber(tonumber(eta.nextJumpMult) or 1),
                        Theme.escapeRichText(eta.nextJumpLabel)
                    ))
                end
            end
            if eta.questType == "Breakpoint" or eta.questType == "TargetQueue" then
                local pSum = fetchPeriodicSummarySafe(eta)
                local pendingTxt = formatPendingPeriodicTags(pSum)
                if #pendingTxt > 0 then
                    table.insert(lines, string.format('<font color="#F5B82E">Periodic: %s</font>', Theme.escapeRichText(pendingTxt)))
                end
            end
        else
            table.insert(lines, string.format('<font color="#60A5FA"><b>%s</b></font>', qLabel))
            table.insert(lines, string.format('<font color="#F5B82E"><b>Goal: %s</b></font>', Theme.escapeRichText(eta.etaText or "Mob Kills")))
        end
    elseif etaErr then
        table.insert(lines, string.format('<font color="#F87171"><b>ETA Error: %s</b></font>', Theme.escapeRichText(etaErr)))
    else
        local sum = fetchPeriodicSummarySafe(nil)
        local skipped = (sum and tonumber(sum.totalSkipped)) or 0
        local alivePending = (sum and tonumber(sum.alivePending)) or 0
        local mobPending = (sum and tonumber(sum.disabledMobPending)) or 0
        if sum and sum.metadataLoading == true then
            table.insert(lines, '<font color="#F5B82E"><b>Loading Quest Data...</b></font>')
        elseif skipped > 0 or alivePending > 0 or mobPending > 0 then
            local fallbackStat = tostring(Config.get("tr_fallback_stat") or "BT")
            local pendingTxt = formatPendingPeriodicTags(sum)
            table.insert(lines, string.format(
                '<font color="#F5B82E"><b>ETA-Filtered -&gt; %s Fallback (%s)</b></font>',
                Theme.escapeRichText(fallbackStat),
                Theme.escapeRichText(pendingTxt)
            ))
        else
            table.insert(lines, '<font color="#34D399"><b>All prioritized quest goals met</b></font>')
        end
    end

    local okReady, isReady = pcall(QuestService.isMainQuestReady)
    if okReady and isReady == true then
        table.insert(lines, '<font color="#34D399"><b>Main Quest: [READY TO CLAIM]</b></font>')
    else
        local okMq, mqTargets = pcall(QuestService.getMainQuestTargets)
        local remParts = {}
        if okMq and type(mqTargets) == "table" then
            for _, t in ipairs(mqTargets) do
                if t.met ~= true then
                    table.insert(remParts, string.format(
                        "%s %s/%s",
                        Theme.escapeRichText(t.statCode or t.name or "?"),
                        State.formatNumber(t.current),
                        State.formatNumber(t.req)
                    ))
                end
            end
        end
        if #remParts > 0 then
            table.insert(lines, "Main: " .. table.concat(remParts, " | "))
        else
            local okQds, qds = pcall(Registry.getQuestDataStatus)
            if okQds and type(qds) == "table" and qds.questInfoLoaded == true then
                table.insert(lines, string.format('<font color="#34D399">Main: All Complete (#%s)</font>', tostring(State.getStat("MainQuestNo"))))
            else
                table.insert(lines, '<font color="#94A3B8">Main: Loading...</font>')
            end
        end
    end

    if Config.get("rep_enabled") == true and tostring(Config.get("rep_side") or "") == "Hero Farm" then
        local hs = (type(sharedSnap) == "table" and type(sharedSnap.heroGrind) == "table") and sharedSnap.heroGrind or nil
        if hs == nil then
            local okRep, repSvc = pcall(require, "services/rep_service")
            if okRep and type(repSvc) == "table" and type(repSvc.getHeroGrindStats) == "function" then
                local okHs, fetched = pcall(repSvc.getHeroGrindStats)
                if okHs and type(fetched) == "table" then
                    hs = fetched
                end
            end
        end
        if type(hs) == "table" then
            table.insert(lines, string.format(
                '<font color="#38BDF8"><b>Hero Grind:</b></font> +%s Rep/hr | %d kills (1h) | ETA T%d: %s | Pool: %d | %s',
                State.formatNumber(tonumber(hs.repPerHr) or 0),
                tonumber(hs.kills1h) or 0,
                tonumber(hs.targetTier) or 10,
                Theme.escapeRichText(tostring(hs.etaText or "--")),
                tonumber(hs.poolSize) or 0,
                Theme.escapeRichText(tostring(hs.hopState or "IDLE"))
            ))
        end
    end

    return table.concat(lines, "\n")
end

local function formatWalletReadinessLine()
    local upText = "Up: MAX"
    local okAllowed, allowed = pcall(UpgradeService.getAllowedStats)
    if okAllowed and type(allowed) == "table" then
        local tokens = tonumber(State.getStat("Tokens")) or 0
        for _, code in ipairs(allowed) do
            local price, nextMulti = UpgradeService.getUpgradeInfo(code)
            if price > 0 then
                if tokens >= price then
                    upText = string.format("Up: %s x%s [READY]", tostring(code), State.formatNumber(nextMulti))
                else
                    upText = string.format("Up: %s (%s/%s)", tostring(code), State.formatNumber(tokens), State.formatNumber(price))
                end
                break
            end
        end
    end

    local packText = "Pack: --"
    local packs = Registry.getPacks()
    if type(packs) == "table" and #packs > 0 then
        local packId = tonumber(Config.get("pack_id")) or 1
        local targetPack = nil
        for _, p in ipairs(packs) do
            if p.id == packId then
                targetPack = p
                break
            end
        end
        if targetPack and GearService.isPackOwned(targetPack.id) then
            for _, p in ipairs(packs) do
                if not GearService.isPackOwned(p.id) then
                    targetPack = p
                    break
                end
            end
        end
        targetPack = targetPack or packs[1]
        if targetPack then
            if GearService.isPackOwned(targetPack.id) then
                packText = string.format("Pack #%d [OWNED]", targetPack.id)
            else
                local shards = tonumber(State.getStat("Shards")) or 0
                local price = tonumber(targetPack.price) or 0
                if price > 0 and shards >= price then
                    packText = string.format("Pack #%d [READY]", targetPack.id)
                elseif price > 0 then
                    packText = string.format("Pack #%d (%s/%s)", targetPack.id, State.formatNumber(shards), State.formatNumber(price))
                end
            end
        end
    end
    return upText .. " | " .. packText
end

function TabCommand.formatCharacterRichText(sharedSnap)
    local s = (type(sharedSnap) == "table" and type(sharedSnap.stats) == "table") and sharedSnap.stats or (State.getAllStats() or {})
    local rawDmg = tonumber(State.getDamageMultiplier())
    local dmgMult = Theme.isFiniteNum(rawDmg) and rawDmg or 1
    local tc = State.getTimeCoinInfo() or {}
    local tcLine = "Time Coins: Syncing..."
    if tc.loaded then
        local x2 = type(tc.x2SkillSpeed) == "table" and tc.x2SkillSpeed or nil
        local x2Tag = ""
        if x2 then
            if x2.owned == true then
                x2Tag = " | x2SkillSpeed: OWNED"
            elseif (tonumber(x2.price) or 0) > 0 then
                if x2.affordable == true then
                    x2Tag = string.format(" | x2SkillSpeed: READY (%s TC)", State.formatNumber(x2.price))
                else
                    x2Tag = string.format(" | x2SkillSpeed: %s TC (-%s)", State.formatNumber(x2.price), State.formatNumber(x2.shortfall or 0))
                end
            end
        end
        tcLine = string.format(
            "Time Coins: %s (+%d/hr, next ~%dm)%s",
            State.formatNumber(tc.coins),
            tonumber(tc.coinsPerHour) or 0,
            tonumber(tc.nextCoinMin) or 0,
            x2Tag
        )
    end
    local readinessLine = formatWalletReadinessLine()
    local roiInfo = nil
    if type(sharedSnap) == "table" and sharedSnap.roiLoaded == true then
        roiInfo = sharedSnap.roiInfo
    else
        local activeStat = select(1, TrainService.resolveTargetStat())
        local roiStat = resolveAnchoredRoiStat(activeStat)
        local okZp, zpEta = pcall(TrainService.getActiveZonePushEta)
        local okEta, activeEta = false, nil
        if okZp and type(zpEta) == "table" then
            okEta, activeEta = true, zpEta
        else
            okEta, activeEta = pcall(QuestService.getActiveTrainingEta, activeStat)
        end
        local okRoiEta, roiEta = okEta, activeEta
        if roiStat ~= activeStat then
            okRoiEta, roiEta = pcall(QuestService.getActiveTrainingEta, roiStat)
        end
        local okRoi, fetchedRoi = pcall(UpgradeService.getTokenRoiInfo, roiStat, okRoiEta and roiEta or nil)
        roiInfo = (okRoi and type(fetchedRoi) == "table") and fetchedRoi or nil
    end
    local roiLine = (type(roiInfo) == "table" and roiInfo.summaryText) or "Token ROI: N/A"
    return string.format(
        '<font color="#94A3B8"><b>POWER &amp; RANK</b></font>\n<font color="#F5B82E"><b>TP %s | %s | DMG x%s</b></font>\n\n<font color="#94A3B8"><b>WALLET &amp; ROI</b></font>\nTokens %s | Shards %s\n%s\n%s\n%s\n\n<font color="#94A3B8"><b>BOOSTS</b></font>\n<font color="#94A3B8">%s | %s</font>',
        State.formatNumber(s.TP),
        Theme.escapeRichText(s.Rank or "Unknown"),
        State.formatNumber(dmgMult),
        State.formatNumber(s.Tokens),
        State.formatNumber(s.Shards),
        Theme.escapeRichText(tcLine),
        Theme.escapeRichText(readinessLine),
        Theme.escapeRichText(roiLine),
        Theme.escapeRichText(Theme.getActiveBoostsText()),
        Theme.escapeRichText(Theme.getPassiveBonusText())
    )
end

function TabCommand.formatSessionEventRichText()
    local gains = State.getSessionGains() or {}
    local rawElapsed = tonumber(gains.elapsedSec)
    local elapsedSec = (Theme.isFiniteNum(rawElapsed) and rawElapsed > 0) and rawElapsed or 1
    local hours = elapsedSec / 3600
    local uptime = State.formatDuration(elapsedSec)
    local activeStat = State.activeTrainStat
    local gainParts = {}
    for _, k in ipairs({ "FS", "BT", "PP", "MS", "JF", "Tokens", "Shards" }) do
        local g = tonumber(gains[k])
        if Theme.isFiniteNum(g) and g > 0 then
            local avgHr = g / hours
            local avgStr = Theme.isFiniteNum(avgHr) and State.formatNumber(avgHr) or "0"
            local entry = string.format("%s: +%s (Avg %s/hr)", k, State.formatNumber(g), avgStr)
            if activeStat == k then
                local liveSec = tonumber(State.getRollingRatePerSec(k))
                local liveHr = (Theme.isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
                if Theme.isFiniteNum(liveHr) and liveHr > 0 then
                    entry = entry .. string.format(" | Live: +%s/hr", State.formatNumber(liveHr))
                end
            end
            table.insert(gainParts, Theme.escapeRichText(entry))
        end
    end
    local totalKills = tonumber(gains.Kills)
    if Theme.isFiniteNum(totalKills) and totalKills > 0 then
        local killAvg = totalKills / hours
        local killAvgStr = Theme.isFiniteNum(killAvg) and string.format("%.1f", killAvg) or "0.0"
        table.insert(gainParts, Theme.escapeRichText(string.format("Kills: +%d (Avg %s/hr)", math.floor(totalKills), killAvgStr)))
    end
    local gainsLine = #gainParts > 0
        and table.concat(gainParts, "\n")
        or '<font color="#94A3B8">No gains yet</font>'

    local snap = Registry.getLiveEventsSnapshot() or {}
    local evList = snap.activeEvents or {}
    local evTag = #evList > 0
        and string.format("Event: %s (LIVE)", Theme.escapeRichText(table.concat(evList, ", ")))
        or "Event: None"
    local qParts = {}
    for _, q in ipairs(snap.quests or {}) do
        local pct = tonumber(q.readinessPct) or 0
        local status = QuestService.getSpecialQuestStatus(q)
        local qName = Theme.escapeRichText(q.name or q.id)
        if status == "[DONE]" then
            table.insert(qParts, string.format("%s [DONE]", qName))
        elseif status == "[READY]" then
            table.insert(qParts, string.format('<font color="#34D399">%s %.1f%% [READY]</font>', qName, pct))
        else
            table.insert(qParts, string.format("%s %.1f%% %s", qName, pct, status))
        end
    end
    local evLine = #qParts > 0 and (evTag .. " | " .. table.concat(qParts, ", ")) or evTag

    return string.format(
        '<font color="#60A5FA"><b>Session Summary (Since Reset)</b></font> | Uptime: <b>%s</b>\n%s\n%s',
        Theme.escapeRichText(uptime),
        gainsLine,
        evLine
    )
end

function TabCommand.formatActivityHeaderRichText()
    local perf = Watcher.getPerfSnapshot() or {}
    local fps = math.floor(tonumber(perf.fps) or 0)
    local ram = math.floor(tonumber(perf.ramMB) or 0)
    local elapsedMin = math.max(1 / 60, (os.clock() - (State.startedAt or os.clock())) / 60)
    local remRate = math.floor((tonumber(State.remoteCount) or 0) / elapsedMin)
    local ver = tonumber(game.PlaceVersion) or 0
    return string.format(
        '<font color="#60A5FA"><b>FPS %d | RAM %d MB | Remotes %d/m | v%d</b></font>',
        fps,
        ram,
        remRate,
        ver
    )
end

local function updatePowerTable(ctx, sharedSnap)
    if not ctx or not ctx.cmdPowerTable or type(ctx.cmdPowerTable.setRows) ~= "function" then
        return
    end
    local snap = sharedSnap or {}
    local selectedStat = (ctx.cmdChartTabs and type(ctx.cmdChartTabs.getActive) == "function" and ctx.cmdChartTabs:getActive()) or ""
    local ok, rows = pcall(Telemetry.getPowerMatrixRows, snap.activeStat or State.activeTrainStat, selectedStat, snap.isCombat == true)
    if not ok or type(rows) ~= "table" then
        return
    end
    for _, r in ipairs(rows) do
        local statCode = tostring(r.code or r.left or "")
        if statCode == "FS" or statCode == "BT" then
            r.onTap = function()
                ctx.cmdChartMetricId = statCode
                if ctx.cmdChartTabs and type(ctx.cmdChartTabs.setActive) == "function" then
                    ctx.cmdChartTabs:setActive(statCode)
                end
                applyChartSample(ctx, TabCommand.getLiveGoalSnapshot(), true, os.clock(), nil)
            end
        end
    end
    pcall(ctx.cmdPowerTable.setRows, ctx.cmdPowerTable, rows)
end

local function updateActivityTable(ctx)
    if not ctx or not ctx.cmdActivityTable or type(ctx.cmdActivityTable.setRows) ~= "function" then
        return
    end
    local ok, rows = pcall(Telemetry.getActivityFeedRows, 6)
    if ok and type(rows) == "table" then
        pcall(ctx.cmdActivityTable.setRows, ctx.cmdActivityTable, rows)
    end
end

-- --- Section Builders ---
local function buildHeroAndControls(ctx, tab)
    local hub = ctx.hub
    local opsBox = hub:addLeftGroupbox(tab, "Flight Deck Operations", "activity")
    local initSnap = TabCommand.getLiveGoalSnapshot()
    local heroInit = resolveHeroState(initSnap)
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdHeroCard = hub:addHeroCard(opsBox, {
        title = heroInit.title,
        statusTag = heroInit.tag,
        statusState = heroInit.state,
        accent = heroInit.accent,
        metrics = heroInit.metrics,
    })
    ctx.cmdPipelineBar = hub:addPipelineBar(opsBox, { maxStages = 4, height = 24 })
    updatePipelineBar(ctx, initSnap)
    ctx.cmdStatusChips = hub:addStatusChips(opsBox, { maxChips = 6, columns = 3, chipHeight = 24 })
    updateStatusChips(ctx, initSnap)
    ctx.cmdKpiGrid = hub:addKpiGrid(opsBox, {})
    updateKpiGrid(ctx, initSnap)

    local ctrlBox = hub:addLeftGroupbox(tab, "Quick Controls", "sliders")
    hub:addSectionHeader(ctrlBox, "MASTER LOOPS")
    local pauseTog = Theme.addToggle(ctrlBox, "pause_all", "Pause All", "Pause all training, combat, quest, and upgrade loops", function(val)
        State.setPaused(val == true or State.updateGuardPaused == true)
    end)
    if pauseTog and type(pauseTog.AddKeyPicker) == "function" then
        pcall(function()
            pauseTog:AddKeyPicker("PauseAllKey", {
                Default = "P",
                SyncToggleState = true,
                Mode = "Toggle",
                Text = "Pause All",
            })
        end)
    end

    ctrlBox:AddToggle("dash_tr_enabled", {
        Text = "Auto-Train",
        Default = Config.get("tr_enabled") == true,
        Tooltip = "Synced toggle for Auto-Train",
        Callback = function(val)
            Config.set("tr_enabled", val == true)
            local mainTog = hub.Toggles and hub.Toggles.tr_enabled
            if mainTog and mainTog.Value ~= (val == true) and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, val == true)
            end
        end,
    })

    ctrlBox:AddToggle("dash_cb_enabled", {
        Text = "Auto-Combat",
        Default = Config.get("cb_enabled") == true,
        Tooltip = "Synced toggle for Auto-Mob Farm",
        Callback = function(val)
            Config.set("cb_enabled", val == true)
            local mainTog = hub.Toggles and hub.Toggles.cb_enabled
            if mainTog and mainTog.Value ~= (val == true) and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, val == true)
            end
        end,
    })

    hub:addSectionHeader(ctrlBox, "INTERFACE")
    Theme.addToggle(ctrlBox, "ui_mini_hud", "Floating Mini HUD Pill", "Show compact floating tactical Mini-HUD bar", function(val)
        if ctx.miniHudPill and type(ctx.miniHudPill.setVisible) == "function" then
            ctx.miniHudPill:setVisible(val)
        end
    end)

    Theme.addToggle(ctrlBox, "ui_tactical_radar", "2D Tactical Radar", "Show floating spatial minimap with clickable monster zones and threat ring", function(val)
        if ctx.tacticalRadar and type(ctx.tacticalRadar.setVisible) == "function" then
            ctx.tacticalRadar:setVisible(val)
        end
    end)

    Theme.addToggle(ctrlBox, "ui_ar_beacons", "3D World AR Beacons", "Show floating 3D zone status and respawn beacons in Workspace", function(val)
        if ctx.tacticalRadar and type(ctx.tacticalRadar.setArEnabled) == "function" then
            ctx.tacticalRadar:setArEnabled(val)
        end
    end)

    Theme.addToggle(ctrlBox, "ui_expert_mode", "Expert Mode (All Tuning)", "Show advanced low-level sliders and tuning knobs across tabs")

    hub:addSectionHeader(ctrlBox, "QUICK ACTIONS")
    local _, panicBtn = hub:addPairedButtons(ctrlBox, {
        Text = "Reset",
        Tooltip = "Reset session baseline counters and telemetry",
        Func = function()
            State.captureBaseline()
            CombatService.resetBlitzYield()
            State.mobKills = 0
            State.repKills = 0
            State.counterKills = 0
            State.deaths = 0
            State.hopCount = 0
            State.griefDeaths = 0
            State.proxDodgeCount = 0
            State.uiDodgeCount = 0
            State.mobDodgeCount = 0
            State.remoteCount = 0
            ctx.setLabelIfChanged("cmdChar", ctx.cmdCharLabel, TabCommand.formatCharacterRichText())
            ctx.setLabelIfChanged("cmdSession", ctx.cmdSessionLabel, TabCommand.formatSessionEventRichText())
            hub:notify("Session", "Session baseline reset", 2, "refresh-cw")
        end,
    }, {
        Text = "Panic",
        Tooltip = "Panic teleport to SafeZone and pause all loops",
        Risky = true,
        Func = function()
            TrainService.panicSafeZone()
            local tog = hub.Toggles and hub.Toggles.pause_all
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, true)
            end
        end,
    })
    if panicBtn and type(panicBtn.AddKeyPicker) == "function" then
        pcall(function()
            panicBtn:AddKeyPicker("PanicSafeKey", {
                Default = "Backquote",
                Mode = "Toggle",
                Text = "Panic SafeZone",
                Callback = function()
                    TrainService.panicSafeZone()
                    local tog = hub.Toggles and hub.Toggles.pause_all
                    if tog and type(tog.SetValue) == "function" then
                        pcall(tog.SetValue, tog, true)
                    end
                end,
            })
        end)
    end

    hub:addPairedButtons(ctrlBox, {
        Text = "Refresh",
        Tooltip = "Refresh Discovery: re-scan live SPTS modules and Workspace",
        Func = function()
            Registry.refresh()
            Movement.invalidateBoundsCache()
            State.requestDataRefresh()
            if type(ctx.dynamicRefreshers) == "table" then
                for _, fn in ipairs(ctx.dynamicRefreshers) do
                    pcall(fn)
                end
            end
            hub:notify("Discovery", "Re-scanned live SPTS modules and Workspace", 3, "refresh-cw")
        end,
    }, {
        Text = "AFK HUD",
        Tooltip = "Toggle OLED AFK Command Screen overlay",
        Func = function()
            if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
                local nextVis = not ctx.afkOverlay:isVisible()
                ctx.afkOverlay:setVisible(nextVis)
            end
        end,
    })

    hub:addSectionHeader(ctrlBox, "HERO & DELTA KEY")
    ctrlBox:AddSlider("cmd_hero_target_tier", {
        Text = "Hero Target Tier (1-22)",
        Default = math.clamp(math.floor(tonumber(Config.get("rep_hero_target_tier")) or 10), 1, 22),
        Min = 1,
        Max = 22,
        Rounding = 0,
        Suffix = "",
        Compact = true,
        Callback = function(val)
            local tier = math.clamp(math.floor(tonumber(val) or 10 + 0.5), 1, 22)
            Config.set("rep_hero_target_tier", tier)
            local mainOpt = hub.Options and hub.Options.rep_hero_target_tier
            if mainOpt and tonumber(mainOpt.Value) ~= tier and type(mainOpt.SetValue) == "function" then
                pcall(mainOpt.SetValue, mainOpt, tier)
            end
        end,
    })
    ctrlBox:AddToggle("cmd_rep_auto_pivot", {
        Text = "Auto-Pivot at Target Tier",
        Default = Config.get("rep_auto_pivot_on_target") == true,
        Tooltip = "Synced toggle for Auto-Pivot to Best AFK when Hero Rep target tier is reached",
        Callback = function(val)
            local flag = val == true
            Config.set("rep_auto_pivot_on_target", flag)
            local mainTog = hub.Toggles and hub.Toggles.rep_auto_pivot_on_target
            if mainTog and mainTog.Value ~= flag and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, flag)
            end
        end,
    })
    ctrlBox:AddToggle("cmd_rep_yield_periodic", {
        Text = "Yield Hero to Periodic Quests",
        Default = Config.get("rep_yield_to_periodic_quests") ~= false,
        Tooltip = "Synced toggle to detour Hero Farm for actionable Daily and Weekly quests",
        Callback = function(val)
            local flag = val == true
            Config.set("rep_yield_to_periodic_quests", flag)
            local mainTog = hub.Toggles and hub.Toggles.rep_yield_to_periodic_quests
            if mainTog and mainTog.Value ~= flag and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, flag)
            end
        end,
    })

    hub:addPairedButtons(ctrlBox, {
        Text = "Reset Key",
        Tooltip = "Mark Delta key renewed now (saves 24h timer to delta_key_state.json)",
        Func = function()
            local ok, status = State.resetDeltaKeyTimer(86400, "manual_reset")
            local freshSnap = TabCommand.getLiveGoalSnapshot()
            updateKpiGrid(ctx, freshSnap)
            hub:notify(
                "Delta Key Armor",
                ok and ("Reset 24h timer (" .. tostring(status and status.shortText or "24h left") .. ")") or "Failed to write delta_key_state.json",
                3,
                ok and "shield" or "alert-triangle"
            )
        end,
    }, {
        Text = "Sync Key",
        Tooltip = "Reload delta_key_state.json from disk (synced by PC Watchdog ADB)",
        Func = function()
            local status = State.getDeltaKeyStatus(true)
            local freshSnap = TabCommand.getLiveGoalSnapshot()
            updateKpiGrid(ctx, freshSnap)
            hub:notify(
                "Delta Key Armor",
                string.format("[%s] %s (%s)", tostring(status.state), tostring(status.shortText), tostring(status.source)),
                3,
                status.locked and "alert-triangle" or "check"
            )
        end,
    })

    ctrlBox:AddInput("cmd_key_hours", {
        Default = "24",
        Numeric = true,
        Finished = false,
        Text = "Set Key Remaining Hours",
        Tooltip = "Remaining Delta Key duration in hours (0.1 to 168)",
        Placeholder = "e.g. 24",
    })
    hub:addPairedButtons(ctrlBox, {
        Text = "Apply Hours",
        Tooltip = "Set Delta Key remaining hours from the input box above",
        Func = function()
            local raw = hub.Options and hub.Options.cmd_key_hours and hub.Options.cmd_key_hours.Value
            local hrs = tonumber(raw)
            if not hrs or hrs <= 0 then
                hub:notify("Delta Key Armor", "Enter a valid number of hours (> 0)", 3, "alert-triangle")
                return
            end
            local ok, status = State.setDeltaKeyRemainingHours(hrs)
            local freshSnap = TabCommand.getLiveGoalSnapshot()
            updateKpiGrid(ctx, freshSnap)
            hub:notify(
                "Delta Key Armor",
                ok and ("Key hours set (" .. tostring(status and status.shortText or (tostring(hrs) .. "h")) .. ")") or "Failed to write delta_key_state.json",
                3,
                ok and "shield" or "alert-triangle"
            )
        end,
    }, {
        Text = "Preset 12h",
        Tooltip = "Quick-set Delta Key remaining timer to 12 hours",
        Func = function()
            local ok, status = State.setDeltaKeyRemainingHours(12)
            if hub.Options and hub.Options.cmd_key_hours and type(hub.Options.cmd_key_hours.SetValue) == "function" then
                pcall(hub.Options.cmd_key_hours.SetValue, hub.Options.cmd_key_hours, "12")
            end
            local freshSnap = TabCommand.getLiveGoalSnapshot()
            updateKpiGrid(ctx, freshSnap)
            hub:notify(
                "Delta Key Armor",
                ok and ("Key preset 12h (" .. tostring(status and status.shortText or "12h left") .. ")") or "Failed to write delta_key_state.json",
                3,
                ok and "shield" or "alert-triangle"
            )
        end,
    })
end

local function resolveHighestNonEventZoneLabel()
    local bestId = -1
    if type(Registry.getMonsterZones) == "function" then
        local okZ, zones = pcall(Registry.getMonsterZones)
        if okZ and type(zones) == "table" then
            for _, z in ipairs(zones) do
                if type(z) == "table" and z.isEventZone ~= true then
                    local id = tonumber(z.id) or -1
                    if id > bestId then
                        bestId = id
                    end
                end
            end
        end
    end
    if bestId > 0 then
        return "Zone " .. tostring(bestId)
    end
    return "Zone 10"
end

local PRESET_PATCHES = {
    quest_pilot = {
        label = "Quest Pilot",
        icon = "zap",
        patch = {
            pause_all = false,
            rep_enabled = false,
            tr_enabled = true,
            cb_enabled = false,
            cb_hunt_index_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            tr_mode = "Quest Priority Auto",
            tr_bt_mode = "Safe AFK",
            tr_bt_hp_retreat = true,
            cb_quest_override = true,
            q_auto_main = true,
            q_auto_daily = true,
            q_auto_weekly = true,
            up_auto_multi = true,
            up_buy_mode = "Match Active Training",
        },
    },
    shard_blitz = {
        label = "Shard Blitz",
        icon = "swords",
        patch = {
            pause_all = false,
            rep_enabled = false,
            cb_enabled = true,
            tr_enabled = false,
            cb_hunt_index_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            cb_zone_mode = "Shard Blitz (All Safe)",
            cb_prioritize_mob_over_train = true,
            cb_hold_dumbbell = true,
            tr_dumbbell_farm_mobs = true,
            cb_mob_auto_dodge = true,
            cb_stealth_mode = true,
            cb_stealth_witness_sidestep = true,
            cb_use_killing_intent = true,
            cb_blitz_adaptive_yield = true,
            cb_blitz_prune_low_yield = true,
        },
    },
    bt_death = {
        label = "BT Death-Train",
        icon = "shield",
        patch = {
            pause_all = false,
            rep_enabled = false,
            tr_enabled = true,
            cb_enabled = false,
            cb_hunt_index_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            tr_mode = "Single Stat",
            tr_stat = "BT",
            tr_bt_mode = "Death-Train",
            tr_bt_hp_retreat = true,
            tr_auto_chain = true,
            tr_dual_bt_fs = false,
            tr_dual_bt_pp_fly = false,
        },
    },
    hunt_index = {
        label = "Hunt Index",
        icon = "trophy",
        patch = {
            pause_all = false,
            rep_enabled = false,
            tr_enabled = false,
            cb_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            cb_hunt_index_enabled = true,
            cb_hunt_index_target = "Auto Lowest",
            cb_hunt_index_after = "Continue Next Index",
            q_auto_index = true,
        },
    },
    christmas_event = {
        label = "Christmas Event",
        icon = "flame",
        patch = {
            pause_all = false,
            rep_enabled = false,
            tr_enabled = false,
            cb_enabled = false,
            cb_hunt_index_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = true,
            event_xmas_farm_armor = true,
        },
    },
    zone10_sniper = {
        label = "Zone 10 Sniper",
        icon = "crosshair",
        patch = {
            pause_all = false,
            rep_enabled = false,
            tr_enabled = false,
            cb_enabled = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            cb_hunt_index_enabled = true,
            cb_hunt_index_target = "Zone 10",
            cb_glass_cannon_sniper = true,
            cb_mob_auto_dodge = true,
            surv_auto_invis = true,
        },
    },
    potato_stealth = {
        label = "Potato Stealth",
        icon = "cpu",
        overlay = true,
        extra = function()
            pcall(TrainService.applyOptimalGameSettings)
        end,
        patch = {
            perf_extreme_afk = true,
            perf_vfx_nuke = true,
            perf_hide_drop_vfx = true,
            cb_stealth_mode = true,
            surv_auto_invis = true,
            surv_auto_conceal_aura = true,
            surv_human_input_ping = true,
            surv_block_game_rejoin = true,
            surv_auto_rejoin = true,
            surv_crowd_hop_enabled = true,
        },
    },
}

local function detectActiveBasePreset()
    if Config.get("event_xmas_auto_enabled") == true then
        return "christmas_event"
    end
    if Config.get("rep_enabled") == true then
        return (tostring(Config.get("rep_side") or "") == "All Players (Rampage)") and "pvp_rampage" or "hero_hunter"
    end
    if Config.get("cb_hunt_index_enabled") == true then
        if Config.get("cb_glass_cannon_sniper") == true then
            return "zone10_sniper"
        end
        return "hunt_index"
    end
    if Config.get("cb_enabled") == true and Config.get("tr_enabled") ~= true then
        return "shard_blitz"
    end
    if Config.get("tr_enabled") == true then
        if tostring(Config.get("tr_mode") or "") == "Single Stat"
            and tostring(Config.get("tr_stat") or "") == "BT"
            and tostring(Config.get("tr_bt_mode") or "") == "Death-Train"
        then
            return "bt_death"
        end
        if tostring(Config.get("tr_mode") or "") == "Quest Priority Auto" then
            if tostring(Config.get("tr_bt_mode") or "") == "Death-Train" then
                return "best_afk_farm"
            end
            return "quest_pilot"
        end
    end
    return nil
end

function TabCommand.applyPreset(hub, ctx, presetId)
    if presetId == "best_afk_farm" or presetId == "auto_best" then
        local res = AutoBest.apply(hub, ctx, "best_afk")
        if ctx then
            if ctx.cmdPresetGrid and type(ctx.cmdPresetGrid.setActive) == "function" then
                ctx.cmdPresetGrid:setActive("best_afk_farm")
            end
            if ctx.cmdSpecialPresetGrid and type(ctx.cmdSpecialPresetGrid.setActive) == "function" then
                ctx.cmdSpecialPresetGrid:setActive(nil)
            end
        end
        if hub and type(hub.notify) == "function" then
            hub:notify("Best AFK Farm", tostring(res.summary or "Applied"), 4, res.ok and "check" or "alert-triangle")
        end
        return res.ok == true
    end
    if presetId == "hero_hunter" or presetId == "pvp_rampage" then
        local res = AutoBest.apply(hub, ctx, presetId)
        if ctx then
            if ctx.cmdPresetGrid and type(ctx.cmdPresetGrid.setActive) == "function" then
                ctx.cmdPresetGrid:setActive(nil)
            end
            if ctx.cmdSpecialPresetGrid and type(ctx.cmdSpecialPresetGrid.setActive) == "function" then
                ctx.cmdSpecialPresetGrid:setActive(presetId)
            end
        end
        if hub and type(hub.notify) == "function" then
            hub:notify("PvP Mode", tostring(res.summary or "Active"), 4, res.ok and "crosshair" or "alert-triangle")
        end
        return res.ok == true
    end
    local def = PRESET_PATCHES[presetId]
    if not def then
        return false
    end
    local patch = def.patch
    if presetId == "zone10_sniper" then
        patch = {}
        for k, v in pairs(def.patch) do
            patch[k] = v
        end
        patch.cb_hunt_index_target = resolveHighestNonEventZoneLabel()
    end
    applyConfigPatch(hub, patch, ctx)
    if type(def.extra) == "function" then
        def.extra()
    end
    if ctx and def.overlay ~= true then
        local isCore = (presetId == "best_afk_farm" or presetId == "quest_pilot" or presetId == "shard_blitz" or presetId == "bt_death")
        if ctx.cmdPresetGrid and type(ctx.cmdPresetGrid.setActive) == "function" then
            ctx.cmdPresetGrid:setActive(isCore and presetId or nil)
        end
        if ctx.cmdSpecialPresetGrid and type(ctx.cmdSpecialPresetGrid.setActive) == "function" then
            ctx.cmdSpecialPresetGrid:setActive((not isCore) and presetId or nil)
        end
    end
    Watcher.recordAction("PRESET", (def.overlay == true and "Applied Overlay " or "Activated ") .. def.label)
    if hub and type(hub.notify) == "function" then
        hub:notify("Preset", (def.overlay == true and "Overlay: " or "Mode: ") .. def.label .. " applied", 2, def.icon)
    end
    return true
end

local function buildPresetSwitcher(ctx, tab)
    local hub = ctx.hub
    local presetBox = hub:addLeftGroupbox(tab, "Mode Deck", "zap")
    local activeBase = detectActiveBasePreset()
    local isCore = (activeBase == "best_afk_farm" or activeBase == "quest_pilot" or activeBase == "shard_blitz" or activeBase == "bt_death")
    hub:addSectionHeader(presetBox, "CORE FARM MODES")
    local corePresets = {
        { id = "best_afk_farm", label = "Best AFK Farm", accent = "gold", onClick = function() TabCommand.applyPreset(hub, ctx, "best_afk_farm") end },
        { id = "quest_pilot", label = "Quest Pilot", accent = "active", onClick = function() TabCommand.applyPreset(hub, ctx, "quest_pilot") end },
        { id = "shard_blitz", label = "Shard Blitz", accent = "blitz", onClick = function() TabCommand.applyPreset(hub, ctx, "shard_blitz") end },
        { id = "bt_death", label = "BT Death-Train", accent = "gold", onClick = function() TabCommand.applyPreset(hub, ctx, "bt_death") end },
    }
    ctx.cmdPresetGrid = hub:addPresetGrid(presetBox, corePresets, { columns = 2, activeId = isCore and activeBase or nil })

    hub:addSectionHeader(presetBox, "SPECIAL & UTILITY")
    local specialPresets = {
        { id = "hunt_index", label = "Hunt Index", accent = "gold", onClick = function() TabCommand.applyPreset(hub, ctx, "hunt_index") end },
        { id = "christmas_event", label = "Christmas Event", accent = "blitz", onClick = function() TabCommand.applyPreset(hub, ctx, "christmas_event") end },
        { id = "zone10_sniper", label = "Zone 10 Sniper", accent = "gold", onClick = function() TabCommand.applyPreset(hub, ctx, "zone10_sniper") end },
        { id = "potato_stealth", label = "Potato Stealth", accent = "muted", onClick = function() TabCommand.applyPreset(hub, ctx, "potato_stealth") end },
        { id = "hero_hunter", label = "Hero Hunter", accent = "info", onClick = function() TabCommand.applyPreset(hub, ctx, "hero_hunter") end },
        { id = "pvp_rampage", label = "PvP Rampage", accent = "danger", onClick = function() TabCommand.applyPreset(hub, ctx, "pvp_rampage") end },
    }
    ctx.cmdSpecialPresetGrid = hub:addPresetGrid(presetBox, specialPresets, { columns = 2, activeId = (not isCore) and activeBase or nil })
end

local function updateOracleTable(ctx, sharedSnap)
    if not ctx or not ctx.cmdOracleTable or type(ctx.cmdOracleTable.setRows) ~= "function" then
        return
    end
    local ok, recs = pcall(Oracle.getRecommendations, sharedSnap, ctx)
    if not ok or type(recs) ~= "table" then
        return
    end
    local hub = ctx.hub
    for _, r in ipairs(recs) do
        local rec = r
        rec.onTap = function()
            local okExec, msg = Oracle.execute(rec, hub, ctx)
            if hub and type(hub.notify) == "function" then
                hub:notify("Oracle", tostring(msg or (okExec and "Executed" or "Skipped")), 3, okExec and "check" or "alert-triangle")
            end
        end
    end
    pcall(ctx.cmdOracleTable.setRows, ctx.cmdOracleTable, recs)
end

local function syncGoalBarThreshold(ctx, snap)
    if not ctx or not ctx.cmdGoalBar or type(ctx.cmdGoalBar.setThreshold) ~= "function" then
        return
    end
    if snap and snap.isCombat and Config.get("cb_hp_retreat_enabled") == true then
        pcall(ctx.cmdGoalBar.setThreshold, ctx.cmdGoalBar, tonumber(Config.get("cb_hp_retreat_pct")) or 25, "danger")
    elseif snap and tostring(snap.activeStat or "") == "BT" and Config.get("tr_bt_hp_retreat") == true then
        pcall(ctx.cmdGoalBar.setThreshold, ctx.cmdGoalBar, tonumber(Config.get("tr_bt_hp_retreat_pct")) or 35, "gold")
    else
        pcall(ctx.cmdGoalBar.setThreshold, ctx.cmdGoalBar, nil)
    end
end

function TabCommand.formatHeroRepCardRichText(sharedSnap)
    local bd = (type(State.getHeroRepBreakdown) == "function") and State.getHeroRepBreakdown() or nil
    local tier = (bd and tonumber(bd.tier)) or 0
    local maxTier = (bd and tonumber(bd.maxTier)) or 22
    local title = tostring((bd and bd.title) or "None")
    local bonusPct = (bd and tonumber(bd.bonusPct)) or 0
    local curRep = (bd and tonumber(bd.curRep)) or 0
    local nextTitle = bd and bd.nextTitle or nil
    local nextRepReq = bd and tonumber(bd.nextRepReq) or nil
    local repNeeded = (bd and tonumber(bd.repNeeded)) or 0
    local estKills = (bd and tonumber(bd.estKillsToNext)) or math.ceil(repNeeded)
    local nextBonusPct = (bd and tonumber(bd.nextBonusPct)) or bonusPct
    local hs = (type(sharedSnap) == "table" and type(sharedSnap.heroGrind) == "table") and sharedSnap.heroGrind or nil
    if hs == nil then
        local okRep, repSvc = pcall(require, "services/rep_service")
        if okRep and type(repSvc) == "table" and type(repSvc.getHeroGrindStats) == "function" then
            local okHs, fetched = pcall(repSvc.getHeroGrindStats)
            if okHs and type(fetched) == "table" then
                hs = fetched
            end
        end
    end
    local kills1h = (hs and tonumber(hs.kills1h)) or 0
    local sessionKills = tonumber(State.repKills) or 0
    local totalVillains = tonumber(State.getStat("VillainKilled")) or 0
    local etaText = tostring((hs and hs.etaText) or "--")
    local repPerHr = (hs and tonumber(hs.repPerHr)) or 0
    local lines = {
        string.format(
            '<font color="#38BDF8"><b>%s - Tier %d/%d | +%d%% Tokens/min</b></font>',
            Theme.escapeRichText(title),
            tier,
            maxTier,
            bonusPct
        ),
        string.format(
            'Kills: 1h: <b>%d</b> | Session: <b>%d</b> | Total Villains: <b>%s</b> | +%s/hr',
            kills1h,
            sessionKills,
            State.formatNumber(totalVillains),
            State.formatNumber(repPerHr)
        ),
    }
    if nextTitle and nextRepReq then
        table.insert(lines, string.format(
            '<font color="#F5B82E">Next:</font> %s/%s Rep | ~%d kills left -> <b>%s</b> +%d%% | ETA: %s',
            State.formatNumber(curRep),
            State.formatNumber(nextRepReq),
            estKills,
            Theme.escapeRichText(tostring(nextTitle)),
            nextBonusPct,
            Theme.escapeRichText(etaText)
        ))
    else
        table.insert(lines, string.format(
            '<font color="#34D399">MAX TIER REACHED:</font> %s Rep | +%d%% Tokens/min',
            State.formatNumber(curRep),
            bonusPct
        ))
    end
    table.insert(lines, '<font color="#94A3B8">T5 Lightbringer +25% | T10 Liberator +50% | T15 Morningstar +75% | T22 Savior of Worlds +110%</font>')
    return table.concat(lines, "\n")
end

local function buildGoalAndTelemetry(ctx, tab)
    local hub = ctx.hub
    local initSnap = TabCommand.getLiveGoalSnapshot()
    local goalBox = hub:addRightGroupbox(tab, "Telemetry & Goal", "target")
    ctx.cmdGoalBar = hub:addProgressBar(goalBox, {
        label = "Active Goal",
        valueText = "0%",
        progress = 0,
        state = "gold",
    })
    ctx.cmdChartMetricId = "AUTO"
    ctx.cmdChartTabs = hub:addSegmentedTabs(goalBox, {
        { id = "AUTO", label = "AUTO" },
        { id = "FS", label = "FS" },
        { id = "BT", label = "BT" },
        { id = "SHD", label = "SHD" },
        { id = "KILLS", label = "KILLS" },
        { id = "FPS", label = "FPS" },
    }, {
        height = 24,
        activeId = "AUTO",
        onSelect = function(segId)
            ctx.cmdChartMetricId = segId
            applyChartSample(ctx, TabCommand.getLiveGoalSnapshot(), true, os.clock(), nil)
        end,
    })
    ctx.cmdSparkChart = hub:addSparkChart(goalBox, {
        title = "Live Rate",
        readout = "0/hr",
        bars = 14,
        height = 42,
        color = "gold",
    })
    applyChartSample(ctx, initSnap, true, os.clock(), nil)
    local questInitText = TabCommand.formatQuestEtaRichText(initSnap)
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdQuestLabel = Theme.enableRichText(goalBox:AddLabel({
        Text = questInitText,
        DoesWrap = true,
    }))

    local heroRepBox = hub:addRightGroupbox(tab, "Hero Rep Progression (22-Tier)", "shield")
    local heroRepInitText = TabCommand.formatHeroRepCardRichText(initSnap)
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdHeroRepLabel = Theme.enableRichText(heroRepBox:AddLabel({
        Text = heroRepInitText,
        DoesWrap = true,
    }))

    local oracleBox = hub:addRightGroupbox(tab, "Strategy Oracle (Tap to Execute)", "sparkles")
    ctx.cmdOracleTable = hub:addMetricTable(oracleBox, { maxRows = 3, rowHeight = 30, showBars = true })
    updateOracleTable(ctx, initSnap)

    local roadBox = hub:addRightGroupbox(tab, "Progression Roadmap", "compass")
    ctx.cmdRoadmapTable = hub:addMetricTable(roadBox, { maxRows = 4, rowHeight = 30, showBars = true })
    updateRoadmapTable(ctx, initSnap)

    local charBox = hub:addRightGroupbox(tab, "Power Matrix & Wallet", "user")
    ctx.cmdPowerTable = hub:addMetricTable(charBox, { maxRows = 6, rowHeight = 28, showBars = true })
    updatePowerTable(ctx, initSnap)
    local charInitText = TabCommand.formatCharacterRichText(initSnap)
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdCharLabel = Theme.enableRichText(charBox:AddLabel({
        Text = charInitText,
        DoesWrap = true,
    }))

    local sessBox = hub:addRightGroupbox(tab, "Session Summary & Live Events", "bar-chart-2")
    local sessInitText = TabCommand.formatSessionEventRichText()
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdSessionLabel = Theme.enableRichText(sessBox:AddLabel({
        Text = sessInitText,
        DoesWrap = true,
    }))

    local actBox = hub:addRightGroupbox(tab, "Live Activity Feed", "terminal")
    local actHdrInitText = TabCommand.formatActivityHeaderRichText()
    if type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    ctx.cmdActivityHeaderLabel = Theme.enableRichText(actBox:AddLabel({
        Text = actHdrInitText,
        DoesWrap = true,
    }))
    if type(actBox.AddDivider) == "function" then
        actBox:AddDivider()
    end
    ctx.cmdActivityTable = hub:addMetricTable(actBox, { maxRows = 6, rowHeight = 24, showBars = false })
    updateActivityTable(ctx)
end

-- --- Public API ---
function TabCommand.build(ctx)
    local hub = ctx.hub
    if hub and type(hub.ensureIdentity) == "function" then
        hub:ensureIdentity()
    end
    local tab = hub:addTab("Command", "activity")
    ctx.commandTab = tab

    Theme.safeSection(hub, Watcher, "Command/HeroAndControls", function()
        buildHeroAndControls(ctx, tab)
    end)
    Theme.safeSection(hub, Watcher, "Command/Presets", function()
        buildPresetSwitcher(ctx, tab)
    end)
    Theme.safeSection(hub, Watcher, "Command/Telemetry", function()
        buildGoalAndTelemetry(ctx, tab)
    end)
end

function TabCommand.refresh(ctx, now, lastRefreshAt, sharedSnap)
    local snap = sharedSnap or TabCommand.getLiveGoalSnapshot()
    if ctx.cmdHeroCard then
        local h = resolveHeroState(snap)
        pcall(function()
            ctx.cmdHeroCard:setTitle(h.title)
            ctx.cmdHeroCard:setStatus(h.tag, h.state)
            ctx.cmdHeroCard:setAccent(h.accent)
            ctx.cmdHeroCard:setMetrics(h.metrics)
        end)
    end
    updatePipelineBar(ctx, snap)
    updateStatusChips(ctx, snap)
    updateKpiGrid(ctx, snap)

    if ctx.cmdGoalBar and ctx.cmdSparkChart then
        pcall(ctx.cmdGoalBar.setProgress, ctx.cmdGoalBar, snap.progressPct, snap.goalLabel, snap.valText, snap.barColor)
        syncGoalBarThreshold(ctx, snap)
        applyChartSample(ctx, snap, false, now, lastRefreshAt)
    end

    if ctx.cmdActivityHeaderLabel and Theme.isLabelVisible(ctx.cmdActivityHeaderLabel) then
        local ok, txt = pcall(TabCommand.formatActivityHeaderRichText)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("cmdActHdr", ctx.cmdActivityHeaderLabel, txt)
        end
    end
    updateActivityTable(ctx)

    if (now - (lastRefreshAt["cmdTier2"] or 0)) >= 2.0 then
        lastRefreshAt["cmdTier2"] = now
        updateOracleTable(ctx, snap)
        updateRoadmapTable(ctx, snap)
        updatePowerTable(ctx, snap)
        if ctx.cmdQuestLabel and Theme.isLabelVisible(ctx.cmdQuestLabel) then
            local ok, txt = pcall(TabCommand.formatQuestEtaRichText, snap)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("cmdQuest", ctx.cmdQuestLabel, txt)
            end
        end
        if ctx.cmdHeroRepLabel and Theme.isLabelVisible(ctx.cmdHeroRepLabel) then
            local ok, txt = pcall(TabCommand.formatHeroRepCardRichText, snap)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("cmdHeroRep", ctx.cmdHeroRepLabel, txt)
            end
        end
        if ctx.cmdCharLabel and Theme.isLabelVisible(ctx.cmdCharLabel) then
            local ok, txt = pcall(TabCommand.formatCharacterRichText, snap)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("cmdChar", ctx.cmdCharLabel, txt)
            end
        end
    end

    if (now - (lastRefreshAt["cmdTier3"] or 0)) >= 4.0 then
        lastRefreshAt["cmdTier3"] = now
        if ctx.cmdSessionLabel and Theme.isLabelVisible(ctx.cmdSessionLabel) then
            local ok, txt = pcall(TabCommand.formatSessionEventRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("cmdSession", ctx.cmdSessionLabel, txt)
            end
        end
    end
end

return TabCommand
