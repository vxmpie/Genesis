-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local AutoBest = require("services/auto_best")
local CombatService = require("services/combat_service")
local PerfService = require("services/perf_service")
local TrainService = require("services/train_service")
local Oracle = require("ui/oracle")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local Theme = require("ui/theme")

-- --- Module ---
local ViewCommand = {}

-- --- Helpers ---
local function notifyUser(ctx, title, text, dur, accent)
    local host = (type(ctx) == "table") and (ctx.os or ctx.kernel) or nil
    if host and type(host.notify) == "function" then
        pcall(host.notify, host, title, text, dur or 2.5, accent or "accent")
    end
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
    return (bestId > 0) and ("Zone " .. tostring(bestId)) or "Zone 10"
end

local function applyPatch(patch)
    for k, v in pairs(patch) do
        Config.set(k, v)
    end
    if patch.pause_all ~= nil then
        State.setPaused(patch.pause_all == true or State.updateGuardPaused == true)
    end
    Config.flushIfDirty(true)
    TelemetrySnapshot.invalidate()
end

local function detectActiveModeId()
    if Config.get("event_xmas_auto_enabled") == true then
        return "xmas_pilot"
    end
    if Config.get("rep_enabled") == true then
        return (tostring(Config.get("rep_side") or "") == "All Players (Rampage)") and "pvp_rampage" or "hero_hunter"
    end
    if Config.get("cb_hunt_index_enabled") == true and Config.get("cb_glass_cannon_sniper") == true then
        return "z10_sniper"
    end
    if Config.get("tr_pure_grind_boost") == true and Config.get("tr_enabled") == true then
        return "pure_grind_boost"
    end
    if Config.get("cb_enabled") == true and Config.get("tr_enabled") ~= true then
        return "max_shards"
    end
    if Config.get("tr_enabled") == true then
        return "best_afk"
    end
    return nil
end

local function resolvePartialPaySummary(snap)
    local actStat = tostring((snap and snap.activeStat) or State.activeTrainStat or "FS")
    local multis = type(snap) == "table" and snap.multipliers or nil
    local bd = type(multis) == "table" and multis[actStat] or nil
    if type(bd) ~= "table" and type(multis) == "table" then
        for _, code in ipairs({ "PP", "BT", "FS" }) do
            if type(multis[code]) == "table" and (tonumber(multis[code].paidRatio) or 0) > 0 then
                bd = multis[code]
                actStat = code
                break
            end
        end
    end
    if type(bd) == "table" and bd.isPartial == true then
        local pct = math.clamp(math.floor(((tonumber(bd.paidRatio) or 0) * 100) + 0.5), 0, 99)
        return string.format("Partial %s %d%%", actStat, pct), "partial"
    end
    if type(bd) == "table" and bd.isMaxed == true then
        return string.format("%s Multi MAX", actStat), "active"
    end
    local tokMin = (type(snap) == "table" and type(snap.rates) == "table") and (tonumber(snap.rates.rankTokMin) or 0) or 0
    local shards = (type(snap) == "table" and type(snap.stats) == "table") and (tonumber(snap.stats.Shards) or 0) or 0
    return string.format("+%s/m | %s Shd", State.formatNumber(tokMin), State.formatNumber(shards)), "gold"
end

local function resolveHeroData(snap)
    local stats = type(snap.stats) == "table" and snap.stats or {}
    local tpStr = State.formatNumber(tonumber(stats.TP) or 0)
    local rankStr = Theme.escapeRichText(tostring(stats.Rank or State.getRankName() or "Unknown"))
    local mode = tostring(snap.activeMode or "Idle")
    local doing = tostring(snap.doing or "Idle")
    local shortZone = Theme.escapeRichText(tostring(snap.currentZoneShort or "None"))
    local hpPct = tonumber(snap.hpPct) or 100
    local hpCol = (hpPct >= 60) and Theme.GREEN or ((hpPct >= 30) and Theme.GOLD or Theme.RED)

    local tag, stState, accent = "ACTIVE", "active", "active"
    if State.updateGuardPaused == true then
        tag, stState, accent = "UPDATE PAUSE", "paused", "danger"
    elseif snap.isPaused == true then
        tag, stState, accent = "PAUSED", "paused", "danger"
    elseif State.isEvading == true or State.isCombatRetreating == true or mode == "Evade" then
        tag, stState, accent = "EVADE", "retreat", "amber"
    elseif snap.isCombatEngaged == true or string.find(doing, "Blitz", 1, true) then
        tag, stState, accent = "BLITZ", "blitz", "cyan"
    elseif mode == "Idle" and Config.get("tr_enabled") ~= true and Config.get("cb_enabled") ~= true and Config.get("cb_hunt_index_enabled") ~= true then
        tag, stState, accent = "IDLE", "idle", "muted"
    end

    local rationale = "Standby / Routing"
    local bd = snap.brainDecision
    if type(bd) == "table" and type(bd.rationale) == "string" and #bd.rationale > 0 then
        rationale = bd.rationale
        if #rationale > 78 then
            rationale = string.sub(rationale, 1, 75) .. "..."
        end
    elseif doing ~= "" and doing ~= "Idle" then
        rationale = doing
    end

    local metrics = string.format(
        '<font color="#F5B82E"><b>TP %s</b></font> <font color="#38BDF8"><b>| %s</b></font>\nZone: %s | <font color="%s">HP %d%%</font> | FPS %d\n<font color="#94A3B8">Brain: %s</font>',
        tpStr,
        rankStr,
        shortZone,
        hpCol,
        hpPct,
        tonumber(snap.fps) or 0,
        Theme.escapeRichText(rationale)
    )
    local title = (doing ~= "" and doing ~= "Idle") and doing or mode
    return {
        title = title,
        tag = tag,
        state = stState,
        accent = accent,
        metrics = metrics,
    }
end

local function buildPipelineStages(snap)
    local pipeSnap = {
        deltaKey = snap.deltaKey,
        mode = snap.activeMode,
        activeStat = snap.activeStat,
        isCombat = snap.isCombatEngaged == true,
        eta = type(snap.goal) == "table" and snap.goal.rawEta or nil,
    }
    local ok, stages = pcall(Telemetry.getDecisionPipeline, pipeSnap)
    if not ok or type(stages) ~= "table" then
        stages = {
            { tag = "SURV", value = "OK", color = "active" },
            { tag = "GOAL", value = tostring(snap.activeStat or "FS"), color = "gold" },
            { tag = "ENGINE", value = tostring(snap.activeMode or "IDLE"), color = "muted" },
            { tag = "GEAR", value = "Base", color = "info" },
        }
    end
    if type(TrainService.getActiveBreakpointSnipe) == "function" then
        local okSn, snipe = pcall(TrainService.getActiveBreakpointSnipe)
        if okSn and type(snipe) == "table" and snipe.stat and stages[#stages] then
            stages[#stages].value = string.format("BP %s->%s", tostring(snipe.stat), tostring(snipe.label or snipe.stat))
            stages[#stages].color = "gold"
        end
    end
    return stages
end

local function buildKpiCells(snap)
    local rates = type(snap.rates) == "table" and snap.rates or {}
    local stats = type(snap.stats) == "table" and snap.stats or {}
    local goal = type(snap.goal) == "table" and snap.goal or {}
    local dk = type(snap.deltaKey) == "table" and snap.deltaKey or {}

    local yieldVal, yieldSub, yieldCol
    if snap.isCombatEngaged == true then
        yieldVal = State.formatNumber(tonumber(rates.killHr) or 0) .. " K/hr"
        yieldSub = "+" .. State.formatNumber(tonumber(rates.shardHr) or 0) .. " Shd/hr"
        yieldCol = "blitz"
    else
        local actStat = tostring(snap.activeStat or State.activeTrainStat or "FS")
        local rateHr = (tonumber(rates[actStat]) or 0) * 3600
        yieldVal = string.format("%s +%s/hr", actStat, State.formatNumber(rateHr))
        yieldSub = tostring(snap.currentZoneShort or "Idle")
        yieldCol = "active"
    end

    local goalLabel = tostring(goal.label or "Standby")
    if #goalLabel > 18 then
        goalLabel = string.sub(goalLabel, 1, 16) .. ".."
    end
    local goalPct = math.clamp(math.floor((tonumber(goal.pct) or 0) + 0.5), 0, 100)
    local goalSub = string.format("%d%% | ETA %s", goalPct, tostring(goal.etaText or "--"))

    local partialSub, partialCol = resolvePartialPaySummary(snap)

    local dkState = tostring(dk.state or "UNTRACKED")
    local dkShort = tostring(dk.shortText or "Untracked")
    local defconTag = (tonumber(snap.aliveDefcon) == 1) and "DEFCON 1" or "SHIELD OK"
    local shieldCol = "active"
    if dk.locked == true then
        defconTag = "KEY-LOCK"
        shieldCol = "danger"
    elseif tonumber(snap.aliveDefcon) == 1 or dkState == "WARNING" then
        shieldCol = "amber"
    elseif dkState == "UNTRACKED" then
        shieldCol = "muted"
    end

    return {
        { label = "LIVE YIELD", value = yieldVal, sub = yieldSub, color = yieldCol },
        { label = "ACTIVE GOAL", value = goalLabel, sub = goalSub, color = "gold" },
        { label = "TOKENS & PAY", value = State.formatNumber(tonumber(stats.Tokens) or 0) .. " Tok", sub = partialSub, color = partialCol },
        { label = "SHIELD & KEY", value = defconTag, sub = "Key: " .. dkShort, color = shieldCol },
    }
end

local function updateQuickStrip(v, ctx)
    if not v.quickChips then
        return
    end
    local trOn = Config.get("tr_enabled") == true
    local cbOn = Config.get("cb_enabled") == true
    local renderOff = Config.get("perf_3d_disabled") == true
    local radarOn = Config.get("ui_tactical_radar") == true
    local arOn = Config.get("ui_ar_beacons") == true
    local paused = (State.paused == true) or (Config.get("pause_all") == true)

    v.quickChips:setChips({
        {
            label = "Auto-Train",
            value = trOn and "ON" or "OFF",
            color = trOn and "active" or "muted",
            onTap = function()
                local nextVal = not (Config.get("tr_enabled") == true)
                Config.set("tr_enabled", nextVal)
                TelemetrySnapshot.invalidate()
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Command", "Auto-Train: " .. (nextVal and "ON" or "OFF"), 2, nextVal and "active" or "muted")
            end,
        },
        {
            label = "Auto-Combat",
            value = cbOn and "ON" or "OFF",
            color = cbOn and "blitz" or "muted",
            onTap = function()
                local nextVal = not (Config.get("cb_enabled") == true)
                Config.set("cb_enabled", nextVal)
                TelemetrySnapshot.invalidate()
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Command", "Auto-Combat: " .. (nextVal and "ON" or "OFF"), 2, nextVal and "blitz" or "muted")
            end,
        },
        {
            label = "3D Off / AFK",
            value = renderOff and "AFK" or "3D ON",
            color = renderOff and "gold" or "active",
            onTap = function()
                local nextVal = not (Config.get("perf_3d_disabled") == true)
                Config.set("perf_3d_disabled", nextVal)
                if type(PerfService.set3dRenderDisabled) == "function" then
                    pcall(PerfService.set3dRenderDisabled, nextVal)
                end
                local host = ctx and (ctx.os or ctx.kernel) or nil
                if host and host.afk and type(host.afk.setVisible) == "function" then
                    host.afk:setVisible(nextVal)
                end
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Render", nextVal and "3D Disabled (OLED AFK)" or "3D Restored", 2, "gold")
            end,
        },
        {
            label = "2D Radar",
            value = radarOn and "ON" or "OFF",
            color = radarOn and "info" or "muted",
            onTap = function()
                local nextVal = not (Config.get("ui_tactical_radar") == true)
                Config.set("ui_tactical_radar", nextVal)
                if ctx and ctx.tacticalRadar and type(ctx.tacticalRadar.setVisible) == "function" then
                    ctx.tacticalRadar:setVisible(nextVal)
                end
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Radar", "2D Tactical Radar: " .. (nextVal and "ON" or "OFF"), 2, "info")
            end,
        },
        {
            label = "AR Beacons",
            value = arOn and "ON" or "OFF",
            color = arOn and "info" or "muted",
            onTap = function()
                local nextVal = not (Config.get("ui_ar_beacons") == true)
                Config.set("ui_ar_beacons", nextVal)
                if ctx and ctx.tacticalRadar and type(ctx.tacticalRadar.setArEnabled) == "function" then
                    ctx.tacticalRadar:setArEnabled(nextVal)
                end
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Beacons", "3D AR Beacons: " .. (nextVal and "ON" or "OFF"), 2, "info")
            end,
        },
        {
            label = "Pause",
            value = paused and "PAUSED" or "RUN",
            color = paused and "danger" or "active",
            onTap = function()
                local nextVal = not (Config.get("pause_all") == true)
                Config.set("pause_all", nextVal)
                State.setPaused(nextVal or State.updateGuardPaused == true)
                TelemetrySnapshot.invalidate()
                updateQuickStrip(v, ctx)
                notifyUser(ctx, "Master", nextVal and "Automation PAUSED" or "Automation RESUMED", 2, nextVal and "danger" or "active")
            end,
        },
    })
end

local function refreshBottomSubView(v, snap, ctx, forceChart)
    local activeSub = (v.bottomTabs and v.bottomTabs:getActive()) or "oracle"
    if activeSub == "oracle" then
        if v.oracleTable then
            local ok, recs = pcall(Oracle.getRecommendations, snap, ctx)
            if ok and type(recs) == "table" then
                local host = ctx and (ctx.os or ctx.kernel) or nil
                for _, r in ipairs(recs) do
                    local rec = r
                    rec.onTap = function()
                        local okExec, msg = Oracle.execute(rec, host, ctx)
                        TelemetrySnapshot.invalidate()
                        notifyUser(ctx, "Oracle", tostring(msg or (okExec and "Executed" or "Skipped")), 3, okExec and "active" or "amber")
                    end
                end
                v.oracleTable:setRows(recs)
            end
        end
    elseif activeSub == "matrix" then
        if v.powerTable then
            local ok, rows = pcall(Telemetry.getPowerMatrixRows, snap.activeStat or State.activeTrainStat, v.chartMetric, snap.isCombatEngaged == true)
            if ok and type(rows) == "table" then
                for _, r in ipairs(rows) do
                    local code = tostring(r.code or r.left or "")
                    if code == "FS" or code == "BT" then
                        r.onTap = function()
                            v.chartMetric = code
                            if v.chartSeg then
                                v.chartSeg:setActive(code, true)
                            end
                            if v.bottomTabs then
                                v.bottomTabs:setActive("chart", false)
                            end
                        end
                    end
                end
                v.powerTable:setRows(rows)
            end
        end
    elseif activeSub == "feed" then
        if v.activityTable then
            local ok, rows = pcall(Telemetry.getActivityFeedRows, 6)
            if ok and type(rows) == "table" then
                v.activityTable:setRows(rows)
            end
        end
    elseif activeSub == "chart" then
        if v.sparkChart then
            local metricId = (v.chartSeg and v.chartSeg:getActive()) or v.chartMetric or "AUTO"
            local rates = type(snap.rates) == "table" and snap.rates or {}
            local actStat = tostring(snap.activeStat or State.activeTrainStat or "FS")
            local sampleVal = (snap.isCombatEngaged == true)
                and (tonumber(rates.shardHr) or tonumber(rates.killHr) or 0)
                or ((tonumber(rates[actStat]) or 0) * 3600)
            local chartSnap = {
                sampleVal = sampleVal,
                readout = (snap.isCombatEngaged == true)
                    and ("+" .. State.formatNumber(sampleVal) .. "/hr")
                    or (actStat .. " +" .. State.formatNumber(sampleVal) .. "/hr"),
                barColor = (snap.isCombatEngaged == true) and "blitz" or "gold",
                shardHr = tonumber(rates.shardHr) or 0,
                killHr = tonumber(rates.killHr) or 0,
            }
            local sample = Telemetry.getChartMetricSample(metricId, chartSnap)
            if type(sample) == "table" then
                v.sparkChart:setColor(sample.color or "gold")
                if sample.title then
                    v.sparkChart:setTitle(sample.title)
                end
                local key = tostring(metricId) .. ":" .. tostring(actStat)
                local now = os.clock()
                if forceChart or v.lastChartKey ~= key then
                    v.lastChartKey = key
                    v.lastChartPushAt = now
                    v.sparkChart:setSeries(sample.series or { sample.value or 0 }, sample.readout or "0")
                elseif (now - (v.lastChartPushAt or 0)) >= 2.0 then
                    v.lastChartPushAt = now
                    v.sparkChart:push(sample.value or 0, sample.readout or "0")
                end
            end
        end
    end
end

local function applyModePreset(v, ctx, presetId)
    local host = ctx and (ctx.os or ctx.kernel) or nil
    local label = presetId
    if presetId == "best_afk" or presetId == "max_shards" or presetId == "hero_hunter" or presetId == "pvp_rampage" or presetId == "ultra_stealth" then
        local res = AutoBest.apply(host, ctx, presetId)
        label = tostring((type(res) == "table" and res.summary) or presetId)
    elseif presetId == "pure_grind_boost" then
        applyPatch({
            pause_all = false,
            rep_enabled = false,
            cb_enabled = false,
            cb_hunt_index_enabled = false,
            event_xmas_auto_enabled = false,
            tr_enabled = true,
            tr_pure_grind_boost = true,
        })
        label = "Pure Grind Boost activated"
    elseif presetId == "z10_sniper" then
        applyPatch({
            pause_all = false,
            rep_enabled = false,
            tr_enabled = false,
            cb_enabled = false,
            event_xmas_auto_enabled = false,
            event_xmas_farm_armor = false,
            cb_hunt_index_enabled = true,
            cb_hunt_index_target = resolveHighestNonEventZoneLabel(),
            cb_glass_cannon_sniper = true,
            cb_mob_auto_dodge = true,
            surv_auto_invis = true,
        })
        label = "Z10 Sniper activated"
    elseif presetId == "xmas_pilot" then
        applyPatch({
            pause_all = false,
            rep_enabled = false,
            tr_enabled = false,
            cb_enabled = false,
            cb_hunt_index_enabled = false,
            cb_glass_cannon_sniper = false,
            event_xmas_auto_enabled = true,
            event_xmas_farm_armor = true,
        })
        label = "Xmas/Event Pilot activated"
    end

    local isCore = (presetId == "best_afk" or presetId == "max_shards" or presetId == "hero_hunter" or presetId == "pvp_rampage")
    if v.corePresetGrid then
        v.corePresetGrid:setActive(isCore and presetId or nil)
    end
    if v.specialPresetGrid then
        v.specialPresetGrid:setActive((not isCore) and presetId or nil)
    end
    TelemetrySnapshot.invalidate()
    Watcher.recordAction("PRESET", "Mode: " .. tostring(presetId))
    notifyUser(ctx, "Mode Switcher", label, 3, "gold")
    ViewCommand.refresh(TelemetrySnapshot.get({ force = true }), ctx)
end

-- --- Public API ---
function ViewCommand.mount(ws, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local v = {
        chartMetric = "AUTO",
        lastChartKey = "",
        lastChartPushAt = 0,
    }
    ctx.viewCommand = v

    local initSnap = TelemetrySnapshot.get({ force = true })
    local heroInit = resolveHeroData(initSnap)

    local heroCard = ws:addCard("Flight Deck", {})
    v.heroCard = heroCard:addHeroCard({
        title = heroInit.title,
        statusTag = heroInit.tag,
        statusState = heroInit.state,
        accent = heroInit.accent,
        metrics = heroInit.metrics,
    })
    v.pipelineBar = heroCard:addPipelineBar({ maxStages = 4, height = 30 })
    v.pipelineBar:setStages(buildPipelineStages(initSnap))
    v.kpiGrid = heroCard:addKpiGrid({})
    v.kpiGrid:setCells(buildKpiCells(initSnap))
    heroCard:addPairedButtons({
        label = "Reset Key (24h)",
        variant = "secondary",
        onClick = function()
            local ok, status = State.resetDeltaKeyTimer(86400, "manual_reset")
            TelemetrySnapshot.invalidate()
            ViewCommand.refresh(TelemetrySnapshot.get({ force = true }), ctx)
            notifyUser(ctx, "Delta Key", ok and ("Reset 24h (" .. tostring(status and status.shortText or "24h") .. ")") or "Reset failed", 3, ok and "active" or "danger")
        end,
    }, {
        label = "Sync Key",
        variant = "secondary",
        onClick = function()
            local status = State.getDeltaKeyStatus(true)
            TelemetrySnapshot.invalidate()
            ViewCommand.refresh(TelemetrySnapshot.get({ force = true }), ctx)
            notifyUser(ctx, "Delta Key", string.format("[%s] %s", tostring(status and status.state or "?"), tostring(status and status.shortText or "?")), 3, (status and status.locked) and "danger" or "active")
        end,
    })

    local activePreset = detectActiveModeId()
    local isCore = (activePreset == "best_afk" or activePreset == "max_shards" or activePreset == "hero_hunter" or activePreset == "pvp_rampage")

    local modeCard = ws:addCard("Mode Switcher", {})
    v.corePresetGrid = modeCard:addPresetGrid({
        { id = "best_afk", label = "Best AFK", accent = "gold", onClick = function() applyModePreset(v, ctx, "best_afk") end },
        { id = "max_shards", label = "Max Shards", accent = "blitz", onClick = function() applyModePreset(v, ctx, "max_shards") end },
        { id = "hero_hunter", label = "Hero Hunter", accent = "info", onClick = function() applyModePreset(v, ctx, "hero_hunter") end },
        { id = "pvp_rampage", label = "PvP Rampage", accent = "danger", onClick = function() applyModePreset(v, ctx, "pvp_rampage") end },
    }, { columns = 2, rowHeight = 38, activeId = isCore and activePreset or nil })

    local specialAcc = modeCard:addAccordion("Special Modes", false)
    v.specialPresetGrid = specialAcc:addPresetGrid({
        { id = "pure_grind_boost", label = "Pure Grind Boost", accent = "active", onClick = function() applyModePreset(v, ctx, "pure_grind_boost") end },
        { id = "ultra_stealth", label = "Ultra Stealth", accent = "info", onClick = function() applyModePreset(v, ctx, "ultra_stealth") end },
        { id = "z10_sniper", label = "Z10 Sniper", accent = "gold", onClick = function() applyModePreset(v, ctx, "z10_sniper") end },
        { id = "xmas_pilot", label = "Xmas/Event Pilot", accent = "blitz", onClick = function() applyModePreset(v, ctx, "xmas_pilot") end },
    }, { columns = 2, rowHeight = 38, activeId = (not isCore) and activePreset or nil })

    local stripCard = ws:addCard("Quick Actions", {})
    v.quickChips = stripCard:addStatusChips({ maxChips = 6, columns = 3, chipHeight = 36 })
    updateQuickStrip(v, ctx)

    local deckCard = ws:addCard("Tactical Deck", {})
    v.bottomTabs = deckCard:addSegmentedTabs({
        { id = "oracle", label = "Oracle" },
        { id = "matrix", label = "Power Matrix" },
        { id = "feed", label = "Activity" },
        { id = "chart", label = "SparkChart" },
    }, {
        activeId = "oracle",
        onChange = function()
            refreshBottomSubView(v, TelemetrySnapshot.get(), ctx, true)
        end,
    })

    local oraclePanel = v.bottomTabs:getPanel("oracle")
    v.oracleTable = oraclePanel:addMetricTable({ maxRows = 4, rowHeight = 38, showBars = true })

    local matrixPanel = v.bottomTabs:getPanel("matrix")
    v.powerTable = matrixPanel:addMetricTable({ maxRows = 6, rowHeight = 36, showBars = true })

    local feedPanel = v.bottomTabs:getPanel("feed")
    v.activityTable = feedPanel:addMetricTable({ maxRows = 6, rowHeight = 36, showBars = false })

    local chartPanel = v.bottomTabs:getPanel("chart")
    v.chartSeg = chartPanel:addSegmentedTabs({
        { id = "AUTO", label = "AUTO" },
        { id = "FS", label = "FS" },
        { id = "BT", label = "BT" },
        { id = "SHD", label = "SHD" },
        { id = "KILLS", label = "KILLS" },
        { id = "FPS", label = "FPS" },
    }, {
        activeId = "AUTO",
        onChange = function(segId)
            v.chartMetric = segId
            refreshBottomSubView(v, TelemetrySnapshot.get(), ctx, true)
        end,
    })
    v.sparkChart = chartPanel:addSparkChart({
        title = "Live Rate",
        readout = "0/hr",
        bars = 14,
        height = 48,
        color = "gold",
    })

    refreshBottomSubView(v, initSnap, ctx, true)
    return v
end

function ViewCommand.refresh(snap, ctx)
    local v = type(ctx) == "table" and ctx.viewCommand or nil
    if not v then
        return
    end
    local s = type(snap) == "table" and snap or TelemetrySnapshot.get()
    if v.heroCard then
        local h = resolveHeroData(s)
        v.heroCard:setTitle(h.title)
        v.heroCard:setStatus(h.tag, h.state)
        v.heroCard:setAccent(h.accent)
        v.heroCard:setMetrics(h.metrics)
    end
    if v.pipelineBar then
        v.pipelineBar:setStages(buildPipelineStages(s))
    end
    if v.kpiGrid then
        v.kpiGrid:setCells(buildKpiCells(s))
    end
    updateQuickStrip(v, ctx)
    refreshBottomSubView(v, s, ctx, false)
end

return ViewCommand
