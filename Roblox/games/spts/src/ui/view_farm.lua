-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local AutoBest = require("services/auto_best")
local CombatService = require("services/combat_service")
local QuestService = require("services/quest_service")
local RepService = require("services/rep_service")
local TrainService = require("services/train_service")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local Theme = require("ui/theme")

-- --- Module ---
local ViewFarm = {}

-- --- Helpers ---
local function notifyUser(ctx, title, text, dur, accent)
    local host = (type(ctx) == "table") and (ctx.os or ctx.kernel) or nil
    if host and type(host.notify) == "function" then
        pcall(host.notify, host, title, text, dur or 2.5, accent or "accent")
    end
end

local function buildAreaOptions(statKey)
    local list = { "(Auto)" }
    local ok, areas = pcall(Registry.getTrainingAreas, statKey)
    if ok and type(areas) == "table" then
        for _, area in ipairs(areas) do
            if type(area) == "table" and area.label then
                table.insert(list, tostring(area.label))
            end
        end
    end
    return list
end

local function buildManualZoneOptions()
    local list = {}
    local ok, zones = pcall(Registry.getMonsterZones)
    if ok and type(zones) == "table" then
        for _, z in ipairs(zones) do
            if type(z) == "table" and z.label then
                table.insert(list, tostring(z.label))
            end
        end
    end
    if #list == 0 then
        table.insert(list, "Zone 1")
    end
    return list
end

local function buildHuntTargetOptions()
    local opts = { "Auto Lowest" }
    local ok, zones = pcall(Registry.getMonsterZones)
    if ok and type(zones) == "table" and #zones > 0 then
        for _, z in ipairs(zones) do
            table.insert(opts, string.format("Zone %d: %s", tonumber(z.id) or 0, tostring(z.monsterName or z.name or "")))
        end
    else
        for i = 1, 10 do
            table.insert(opts, "Zone " .. tostring(i))
        end
    end
    return opts
end

local function buildLoadoutOptions(getter, formatter)
    local list = { "0 - None" }
    local ok, items = pcall(getter)
    if ok and type(items) == "table" then
        for _, item in ipairs(items) do
            if type(item) == "table" and item.id ~= nil then
                table.insert(list, formatter(item))
            end
        end
    end
    return list
end

-- --- Sub-View Refreshers ---
local function refreshTrainingSubView(v, snap, ctx)
    local stat = tostring(snap.activeStat or State.activeTrainStat or Config.get("tr_stat") or "FS")
    local rates = type(snap.rates) == "table" and snap.rates or {}
    local rateHr = (tonumber(rates[stat]) or 0) * 3600
    local hpPct = tonumber(snap.hpPct) or 100
    local hpCol = (hpPct >= 60) and Theme.GREEN or ((hpPct >= 30) and Theme.GOLD or Theme.RED)

    if v.trainHero then
        local tag, stState, accent = "IDLE", "idle", "muted"
        if State.isDumbbellMobSync == true then
            tag, stState, accent = "SYNC", "blitz", "cyan"
        elseif Config.get("tr_enabled") == true then
            if stat == "BT" and string.find(tostring(Config.get("tr_bt_mode") or ""), "Death", 1, true) then
                tag, stState, accent = "DEATH-TRAIN", "warn", "amber"
            else
                tag, stState, accent = "ACTIVE", "active", "active"
            end
        end
        v.trainHero:setTitle("Training " .. stat)
        v.trainHero:setStatus(tag, stState)
        v.trainHero:setAccent(accent)
        v.trainHero:setMetrics(string.format(
            'Zone: %s | Rate: +%s/hr\n<font color="%s">HP %d%%</font> | Mode: %s',
            Theme.escapeRichText(tostring(snap.currentZoneShort or "None")),
            State.formatNumber(rateHr),
            hpCol,
            hpPct,
            Theme.escapeRichText(tostring(Config.get("tr_mode") or "Quest Priority Auto"))
        ))
    end

    if v.trainGoalBar then
        local goal = type(snap.goal) == "table" and snap.goal or {}
        local pct = math.clamp(tonumber(goal.pct) or 0, 0, 100)
        v.trainGoalBar:setProgress(
            pct,
            tostring(goal.label or ("Training " .. stat)),
            string.format("%d%% | ETA %s", math.floor(pct + 0.5), tostring(goal.etaText or "--")),
            "gold"
        )
    end

    if v.trainKpi then
        local okKpi, cells = pcall(Telemetry.getTrainingKpiCells)
        if okKpi and type(cells) == "table" then
            v.trainKpi:setCells(cells)
        end
    end

    if v.bpTable then
        local okBp, rows = pcall(Telemetry.getBreakpointLadderRows, stat)
        if okBp and type(rows) == "table" then
            for _, r in ipairs(rows) do
                local code = tostring(r.code or r.left or "")
                if code == "FS" or code == "BT" or code == "PP" then
                    r.onTap = function()
                        Config.set("tr_stat", code)
                        if v.singleStatDd and type(v.singleStatDd.setValue) == "function" then
                            v.singleStatDd:setValue(code, true)
                        end
                        TelemetrySnapshot.invalidate()
                        notifyUser(ctx, "Training", "Target Stat set to " .. code, 2, "gold")
                    end
                end
            end
            v.bpTable:setRows(rows)
        end
    end
end

local function refreshCombatRadarTable(v)
    if not v.combatRadarTable then
        return
    end
    local seg = (v.combatRadarTabs and v.combatRadarTabs:getActive()) or "YIELD"
    local ok, rows = pcall((seg == "ZONES") and Telemetry.getZoneSafetyRows or Telemetry.getBlitzYieldRows, 6)
    if ok and type(rows) == "table" then
        v.combatRadarTable:setRows(rows)
    end
end

local function refreshCombatSubView(v, snap)
    local rates = type(snap.rates) == "table" and snap.rates or {}
    local hpPct = tonumber(snap.hpPct) or 100
    local hpCol = (hpPct >= 60) and Theme.GREEN or ((hpPct >= 30) and Theme.GOLD or Theme.RED)

    if v.combatHero then
        local mode = tostring(Config.get("cb_zone_mode") or "Auto Best Safe")
        local title, tag, stState, accent = "Combat Standby", "IDLE", "idle", "muted"
        if State.isDumbbellMobSync == true then
            title, tag, stState, accent = "Dumbbell + Blitz", "SYNC", "blitz", "cyan"
        elseif Config.get("cb_hunt_index_enabled") == true then
            title, tag, stState, accent = "Hunt Index Pilot", "INDEX", "warn", "gold"
        elseif Config.get("cb_enabled") == true then
            if string.find(mode, "Blitz", 1, true) then
                title, tag, stState, accent = "Shard Blitz", "BLITZ", "blitz", "cyan"
            else
                title, tag, stState, accent = "Auto Mob Farm", "ACTIVE", "active", "active"
            end
        end
        v.combatHero:setTitle(title)
        v.combatHero:setStatus(tag, stState)
        v.combatHero:setAccent(accent)
        v.combatHero:setMetrics(string.format(
            'Zone: %s | Stance: %s\n%s K/hr | +%s Shd/hr | <font color="%s">HP %d%%</font>',
            Theme.escapeRichText(tostring(snap.currentZoneShort or "None")),
            Theme.escapeRichText(tostring(Config.get("cb_position_mode") or "Auto Smart")),
            State.formatNumber(tonumber(rates.killHr) or 0),
            State.formatNumber(tonumber(rates.shardHr) or 0),
            hpCol,
            hpPct
        ))
    end

    if v.combatKpi then
        local okKpi, cells = pcall(Telemetry.getCombatKpiCells)
        if okKpi and type(cells) == "table" then
            v.combatKpi:setCells(cells)
        end
    end

    refreshCombatRadarTable(v)

    if v.huntIndexBar then
        local okIdx, idxTxt = pcall(CombatService.getHuntIndexTelemetryText)
        if okIdx and type(idxTxt) == "string" then
            local done, total = string.match(idxTxt, "(%d+)/(%d+)")
            if done and total and tonumber(total) > 0 then
                local pct = math.clamp((tonumber(done) / tonumber(total)) * 100, 0, 100)
                v.huntIndexBar:setProgress(pct, "Hunt Index Sets", string.format("%s/%s Sets", done, total), "gold")
            end
        end
    end
end

local function refreshSkillsSubView(v)
    if v.skillCdStrip then
        local okCd, items = pcall(CombatService.getSkillCooldownStrip)
        if okCd and type(items) == "table" then
            v.skillCdStrip:setSkills(items)
        end
    end
    if v.strategyPara then
        local okSt, txt = pcall(CombatService.getStrategySummary)
        if okSt and type(txt) == "string" then
            v.strategyPara:setText(txt)
        end
    end
end

local function refreshPvpSubView(v)
    if v.pvpHero then
        local okTel, telTxt = pcall(RepService.getTelemetryText)
        local body = (okTel and type(telTxt) == "string" and #telTxt > 0) and telTxt or "Rep: Loading..."
        local repOn = Config.get("rep_enabled") == true
        local side = tostring(Config.get("rep_side") or "Villain Farm")
        v.pvpHero:setTitle(repOn and ("PvP: " .. side) or "PvP / Rep Standby")
        v.pvpHero:setStatus(repOn and "HUNTING" or "STANDBY", repOn and "danger" or "idle")
        v.pvpHero:setAccent(repOn and "danger" or "muted")
        v.pvpHero:setBadge("PvP Ghost-Step: ACTIVE (JK = 0)", "active")
        v.pvpHero:setMetrics(Theme.escapeRichText(body))
    end
end

-- --- Sub-View Builders ---
local function mountTrainingPanel(v, p, ctx)
    local deckCard = p:addCard("Training Flight Deck", {})
    v.trainHero = deckCard:addHeroCard({
        title = "Training",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = "Zone: None | Rate: +0/hr",
    })
    v.trainGoalBar = deckCard:addProgressBar({
        label = "Active Goal",
        valueText = "0%",
        progress = 0,
        state = "gold",
    })
    v.trainKpi = deckCard:addKpiGrid({})
    deckCard:addSectionHeader("NEXT BREAKPOINTS (TAP STAT)")
    v.bpTable = deckCard:addMetricTable({ maxRows = 3, rowHeight = 38, showBars = true })

    local coreCard = p:addCard("Training & BT Controls", {})
    coreCard:addToggle("tr_enabled", { label = "Enable Auto-Train" })
    coreCard:addDropdown("tr_mode", {
        label = "Training Mode",
        options = { "Quest Priority Auto", "Main Quest Only", "Single Stat", "Smart Balanced", "Target Queue" },
        default = tostring(Config.get("tr_mode") or "Quest Priority Auto"),
    })
    coreCard:addDropdown("tr_fallback_stat", {
        label = "Fallback Stat",
        options = { "PP", "BT", "FS", "MS", "JF" },
        default = tostring(Config.get("tr_fallback_stat") or "BT"),
    })
    v.singleStatDd = coreCard:addDropdown("tr_stat", {
        label = "Single Stat Target",
        options = { "FS", "BT", "PP", "MS", "JF" },
        default = tostring(Config.get("tr_stat") or "FS"),
        visibleWhen = function() return Config.get("tr_mode") == "Single Stat" end,
    })
    for _, spec in ipairs({
        { key = "tr_target_fs", label = "Target FS (e.g. 1B)" },
        { key = "tr_target_bt", label = "Target BT (e.g. 1B)" },
        { key = "tr_target_pp", label = "Target PP (e.g. 1B)" },
        { key = "tr_target_ms", label = "Target MS (e.g. 1M)" },
        { key = "tr_target_jf", label = "Target JF (e.g. 1M)" },
    }) do
        coreCard:addInput(spec.key, {
            label = spec.label,
            placeholder = spec.label,
            visibleWhen = function() return Config.get("tr_mode") == "Target Queue" end,
        })
    end

    coreCard:addSectionHeader("BT LADDER")
    coreCard:addDropdown("tr_bt_mode", {
        label = "BT Training Mode",
        options = { "Safe AFK", "Death-Train" },
        default = tostring(Config.get("tr_bt_mode") or "Safe AFK"),
    })
    coreCard:addSlider("tr_bt_safety_mult", {
        label = "BT Safe Multiplier",
        min = 1.5,
        max = 5.0,
        step = 0.1,
        decimals = 1,
        suffix = "x",
        visibleWhen = function() return Config.get("tr_bt_mode") == "Safe AFK" end,
    })
    coreCard:addToggle("tr_bt_hp_retreat", { label = "BT Low-HP Step-Down" })
    coreCard:addSlider("tr_bt_hp_retreat_pct", {
        label = "Retreat Below HP %",
        min = 5,
        max = 90,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("tr_bt_hp_retreat") == true end,
    })
    coreCard:addSlider("tr_bt_hp_return_pct", {
        label = "Return Above HP %",
        min = 10,
        max = 100,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("tr_bt_hp_retreat") == true end,
    })

    local loadCard = p:addCard("Chain, Dumbbell & Leg Weight", {})
    loadCard:addToggle("tr_auto_chain", {
        label = "Auto Best Body Chain",
        onChange = function(val)
            if val == true then
                Config.set("tr_dual_bt_fs", false)
                Config.set("tr_dual_bt_pp_fly", false)
            end
        end,
    })
    local chOpts = buildLoadoutOptions(Registry.getBodyChains, function(c) return tostring(c.id) .. " - " .. tostring(c.label) end)
    loadCard:addDropdown("tr_manual_chain_dd", {
        label = "Manual Body Chain",
        options = chOpts,
        default = Theme.findOptionByPattern(chOpts, Config.get("tr_manual_chain"), "^(%d+)"),
        configKey = "",
        visibleWhen = function() return Config.get("tr_auto_chain") ~= true end,
        onChange = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_chain", id)
            TrainService.applyBodyChainNow(id)
        end,
    })

    loadCard:addToggle("tr_auto_dumbbell", { label = "Auto Best Dumbbell" })
    local dbOpts = buildLoadoutOptions(Registry.getDumbbells, function(d) return tostring(d.id) .. " - " .. tostring(d.label) end)
    loadCard:addDropdown("tr_manual_db_dd", {
        label = "Manual Dumbbell",
        options = dbOpts,
        default = Theme.findOptionByPattern(dbOpts, Config.get("tr_manual_dumbbell"), "^(%d+)"),
        configKey = "",
        visibleWhen = function() return Config.get("tr_auto_dumbbell") ~= true end,
        onChange = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_dumbbell", id)
            TrainService.applyDumbbellNow(id)
        end,
    })
    loadCard:addToggle("tr_dumbbell_farm_mobs", { label = "Auto Farm Mobs (Dumbbell FS)" })
    loadCard:addDropdown("tr_dumbbell_fallback_spot", {
        label = "Dumbbell Fallback Spot",
        options = { "Best Safe BT Zone (BT+FS)", "Sky Perch (In-Bounds)", "Outside SafeZone" },
        default = tostring(Config.get("tr_dumbbell_fallback_spot") or "Best Safe BT Zone (BT+FS)"),
    })

    loadCard:addToggle("tr_auto_weight", {
        label = "Auto Best Leg Weight",
        onChange = function() TrainService.resetWeightSessionCap() end,
    })
    local legOpts = buildLoadoutOptions(Registry.getLegWeights, function(w)
        return string.format("%d - %s (Req %s)", w.id, tostring(w.label), State.formatNumber(w.reqStat))
    end)
    loadCard:addDropdown("tr_manual_weight_dd", {
        label = "Manual Leg Weight",
        options = legOpts,
        default = Theme.findOptionByPattern(legOpts, Config.get("tr_manual_weight"), "^(%d+)"),
        configKey = "",
        visibleWhen = function() return Config.get("tr_auto_weight") ~= true end,
        onChange = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_weight", id)
            TrainService.applyLegWeightNow(id)
        end,
    })

    loadCard:addToggle("tr_dual_bt_fs", {
        label = "Dual-Train FS + BT",
        onChange = function(val)
            if val == true then
                Config.set("tr_auto_chain", false)
                TrainService.unequipChainIfNeeded()
            end
        end,
    })
    loadCard:addToggle("tr_dual_bt_pp_fly", {
        label = "Dual-Train BT + Fly Meditate",
        onChange = function(val)
            if val == true then
                Config.set("tr_auto_chain", false)
                TrainService.unequipChainIfNeeded()
            end
        end,
    })
    loadCard:addToggle("tr_concurrent_ms_jf", { label = "Concurrent MS/JF Remote" })
    loadCard:addToggle("tr_ms_jf_use_afk_pad", { label = "Use AFK Gym Pad (MS/JF)" })
    loadCard:addDropdown("tr_ms_jf_method", {
        label = "MS/JF Method",
        options = { "Remote", "Gym AFK" },
        default = tostring(Config.get("tr_ms_jf_method") or "Remote"),
    })

    local advAcc = p:addAccordion("Advanced Training & Brain Tuning", false)
    advAcc:addToggle("brain_domino_enabled", { label = "Brain Domino Sequencing" })
    advAcc:addToggle("brain_super_domino_enabled", { label = "Brain Super-Domino Chain" })
    advAcc:addToggle("tr_bt_thermal_governor", { label = "BT Thermal Governor" })
    advAcc:addToggle("tr_pure_grind_boost", { label = "Pure Grind Boost (Skip Detours)" })
    advAcc:addToggle("tr_ms_jf_smart_pacing", { label = "MS/JF Smart Pacing" })
    advAcc:addToggle("tr_concurrent_ms_jf_allow_stationary", { label = "Allow Stationary Concurrent MS/JF" })
    advAcc:addToggle("tr_auto_push_next_zone", { label = "Auto-Push Next Monster Zone" })
    advAcc:addSlider("tr_zone_push_min_pct", {
        label = "Zone-Push Min Readiness",
        min = 50,
        max = 99,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("tr_auto_push_next_zone") == true end,
    })
    advAcc:addToggle("tr_bt_same_chain_oscillator", { label = "Same-Chain Pool Oscillator" })
    advAcc:addToggle("tr_auto_snipe_breakpoint", { label = "Auto-Snipe Breakpoint (>=2x)" })
    advAcc:addToggle("tr_weekend_x2_pivot", { label = "Weekend x2 Auto-Pivot" })
    advAcc:addDropdown("tr_zone_mode", {
        label = "Zone Selection Mode",
        options = { "Auto Best", "Manual" },
        default = tostring(Config.get("tr_zone_mode") or "Auto Best"),
    })
    for _, spec in ipairs({
        { stat = "FS", key = "tr_manual_zone_fs", label = "Manual [FS] Area" },
        { stat = "BT", key = "tr_manual_zone_bt", label = "Manual [BT] Area" },
        { stat = "PP", key = "tr_manual_zone_pp", label = "Manual [PP] Area" },
    }) do
        local saved = tostring(Config.get(spec.key) or "")
        advAcc:addDropdown(spec.key, {
            label = spec.label,
            options = buildAreaOptions(spec.stat),
            default = (#saved > 0) and saved or "(Auto)",
            configKey = "",
            visibleWhen = function() return Config.get("tr_zone_mode") == "Manual" end,
            onChange = function(val)
                Config.set(spec.key, val == "(Auto)" and "" or tostring(val))
            end,
        })
    end
end

local function mountCombatPanel(v, p, ctx)
    local deckCard = p:addCard("Combat Tactical Deck", {})
    v.combatHero = deckCard:addHeroCard({
        title = "Combat Standby",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = "Zone: None | 0 K/hr",
    })
    v.combatKpi = deckCard:addKpiGrid({})

    local radarCard = p:addCard("Yield & Zone Safety Radar", {})
    v.combatRadarTabs = radarCard:addSegmentedTabs({
        { id = "YIELD", label = "YIELD" },
        { id = "ZONES", label = "ZONES" },
    }, {
        activeId = "YIELD",
        onChange = function() refreshCombatRadarTable(v) end,
    })
    v.combatRadarTable = radarCard:addMetricTable({ maxRows = 6, rowHeight = 36, showBars = true })

    local blitzCard = p:addCard("Shard Blitz & Mob Farm", {})
    blitzCard:addToggle("cb_enabled", { label = "Enable Auto-Mob Farm" })
    blitzCard:addDropdown("cb_zone_mode", {
        label = "Monster Zone Mode",
        options = { "Auto Best Safe", "Shard Blitz (All Safe)", "Manual" },
        default = tostring(Config.get("cb_zone_mode") or "Auto Best Safe"),
    })
    local zoneOpts = buildManualZoneOptions()
    blitzCard:addDropdown("cb_manual_zone_dd", {
        label = "Manual Monster Zone",
        options = zoneOpts,
        default = Theme.findOptionByPattern(zoneOpts, Config.get("cb_manual_zone"), "Zone (%d+)"),
        configKey = "",
        visibleWhen = function() return Config.get("cb_zone_mode") == "Manual" end,
        onChange = function(val)
            Config.set("cb_manual_zone", tonumber(string.match(tostring(val), "Zone (%d+)")) or 1)
        end,
    })
    blitzCard:addToggle("cb_blitz_adaptive_yield", {
        label = "Adaptive Yield Priority",
        visibleWhen = function() return Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" end,
    })
    blitzCard:addToggle("cb_blitz_prune_low_yield", {
        label = "Prune Low-Yield Zones",
        visibleWhen = function() return Config.get("cb_zone_mode") == "Shard Blitz (All Safe)" end,
    })
    blitzCard:addToggle("cb_ki_passive_blitz", { label = "KI Passive Blitz (Auto-AoE)" })
    blitzCard:addToggle("cb_blitz_sniper_weave", { label = "Weave Sniper Zones in Blitz (Risky)" })
    blitzCard:addToggle("cb_glass_cannon_sniper", { label = "Glass-Cannon Sniper (High-Risk)" })
    blitzCard:addToggle("cb_quest_override", { label = "Quest Mob Override" })
    blitzCard:addToggle("cb_prioritize_mob_over_train", { label = "Prioritize Mob Farm Over Train" })
    blitzCard:addToggle("cb_train_during_respawn", { label = "Train While Respawning" })

    local blitzAdv = blitzCard:addAccordion("Blitz Advanced", false)
    blitzAdv:addToggle("cb_blitz_autofill_lower", { label = "Blitz Auto-Fill Lower Zones" })
    blitzAdv:addToggle("cb_blitz_dual_perch", { label = "Dual-Zone Sniper Perch" })
    blitzAdv:addToggle("cb_blitz_idle_bt_dip", { label = "Blitz Idle BT+FS Dip" })
    blitzAdv:addToggle("cb_multi_zone_sweep", { label = "Multi-Zone Sweep" })
    blitzAdv:addSlider("cb_sweep_min_zone", { label = "Min Zone ID (1=All)", min = 1, max = 12, step = 1 })

    local idxCard = p:addCard("Hunt Index & Auto-Finish", {})
    v.huntIndexBar = idxCard:addProgressBar({
        label = "Hunt Index Sets",
        valueText = "0/10 Sets",
        progress = 0,
        state = "gold",
    })
    idxCard:addToggle("cb_hunt_index_enabled", { label = "Enable Auto Hunt Index" })
    idxCard:addToggle("cb_hunt_index_safe_only", { label = "Safe Zones Only (No Sniper)" })
    idxCard:addToggle("cb_auto_finish_safe_index", { label = "Auto-Finish Safe Incomplete Sets" })
    idxCard:addSlider("cb_auto_finish_max_missing", {
        label = "Auto-Finish Max Missing Pieces",
        min = 1,
        max = 5,
        step = 1,
        visibleWhen = function() return Config.get("cb_auto_finish_safe_index") == true end,
    })
    local targetOpts = buildHuntTargetOptions()
    local savedZoneId = tonumber(string.match(tostring(Config.get("cb_hunt_index_target") or "Auto Lowest"), "Zone (%d+)"))
    idxCard:addDropdown("cb_hunt_index_target", {
        label = "Target Hunt Index",
        options = targetOpts,
        default = savedZoneId and Theme.findOptionByPattern(targetOpts, savedZoneId, "Zone (%d+)") or "Auto Lowest",
        configKey = "",
        onChange = function(val)
            local id = tonumber(string.match(tostring(val), "Zone (%d+)"))
            Config.set("cb_hunt_index_target", id and ("Zone " .. tostring(id)) or "Auto Lowest")
        end,
    })
    idxCard:addDropdown("cb_hunt_index_after", {
        label = "After Set Complete",
        options = { "Continue Next Index", "Switch to Training", "Stop" },
        default = tostring(Config.get("cb_hunt_index_after") or "Continue Next Index"),
    })
    idxCard:addButton({
        label = "Start Hunt Index & Claim Ready",
        variant = "primary",
        onClick = function()
            Config.set("cb_hunt_index_enabled", true)
            local claimed = QuestService.claimIndexSetsNow()
            notifyUser(ctx, "Hunt Index", claimed > 0 and ("Claimed " .. tostring(claimed) .. " set(s) & started") or "Hunt Index started", 3, "gold")
        end,
    })
end

local function mountSkillsPanel(v, p)
    local cdCard = p:addCard("Live Skill Cooldowns", {})
    v.skillCdStrip = cdCard:addSkillCdStrip({ maxSkills = 6 })
    v.strategyPara = cdCard:addParagraph("Strategy: Auto Smart", { color = "muted" })

    local stCard = p:addCard("Stance, Stealth & Skill Controls", {})
    stCard:addDropdown("cb_position_mode", {
        label = "Positioning Mode",
        options = { "Auto Smart (Hover / FS Orbit)", "Hover Above", "FS Orbit (Close)", "Bullet Kite (Far)", "Melee Dip" },
        default = tostring(Config.get("cb_position_mode") or "Auto Smart (Hover / FS Orbit)"),
    })
    stCard:addSlider("cb_hover_height", { label = "Hover Height", min = 18, max = 48, step = 1, suffix = " studs" })
    stCard:addDropdown("cb_skill_mode", {
        label = "Skill Rotation Mode",
        options = { "Auto Smart", "Manual" },
        default = tostring(Config.get("cb_skill_mode") or "Auto Smart"),
    })
    stCard:addMultiDropdown("cb_manual_skills", {
        label = "Manual Skills",
        options = { "SwordRain", "SlamHammer", "DragonBreath", "QuickSlash", "PoisonBubble", "SpecialSkills", "Hellfire", "SoulAttack", "SpherePunch", "BulletPunch", "Punch" },
        visibleWhen = function() return Config.get("cb_skill_mode") == "Manual" end,
    })
    stCard:addToggle("cb_auto_max_skill_lvl", { label = "Auto Max Skill LVL" })
    stCard:addToggle("cb_use_killing_intent", { label = "Auto Killing Intent (PvE)" })
    stCard:addToggle("cb_hold_dumbbell", { label = "Hold Dumbbell While Farming" })
    stCard:addToggle("cb_avoid_unsafe_neighbor", { label = "Avoid Unsafe Neighbor Aggro" })
    stCard:addToggle("cb_mob_auto_dodge", { label = "Mob Attack Auto-Dodge" })
    stCard:addToggle("cb_protect_alive_time", { label = "Protect Alive Time (Skip Fast-Kill)" })
    stCard:addToggle("cb_stealth_mode", { label = "Stealth Combat (Anti-Report)" })
    stCard:addToggle("cb_stealth_witness_sidestep", {
        label = "Sidestep Witnessed Zone",
        visibleWhen = function() return Config.get("cb_stealth_mode") == true end,
    })
    stCard:addSlider("cb_stealth_witness_radius", {
        label = "Witness Sidestep Radius",
        min = 200,
        max = 700,
        step = 10,
        suffix = " studs",
        visibleWhen = function() return Config.get("cb_stealth_mode") == true end,
    })

    local hpAcc = stCard:addAccordion("HP Retreat & Skill Tuning", false)
    hpAcc:addToggle("cb_hp_retreat_enabled", { label = "Combat HP Retreat" })
    hpAcc:addDropdown("cb_hp_retreat_mode", {
        label = "While Regenerating HP",
        options = { "Safe Train (No-Dmg)", "Sky Perch (In-Bounds)" },
        default = tostring(Config.get("cb_hp_retreat_mode") or "Safe Train (No-Dmg)"),
        visibleWhen = function() return Config.get("cb_hp_retreat_enabled") == true end,
    })
    hpAcc:addSlider("cb_hp_retreat_pct", {
        label = "Retreat HP %",
        min = 5,
        max = 70,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("cb_hp_retreat_enabled") == true end,
    })
    hpAcc:addSlider("cb_hp_return_pct", {
        label = "Return HP %",
        min = 50,
        max = 100,
        step = 1,
        suffix = "%",
        visibleWhen = function() return Config.get("cb_hp_retreat_enabled") == true end,
    })
    hpAcc:addToggle("cb_use_punch_fallback", { label = "Punch Dip-In Fallback" })
    hpAcc:addToggle("cb_predictive_combat", { label = "Predictive Combat (0.65s Soft-Dead)" })
end

local function mountPvpPanel(v, p, ctx)
    local heroCard = p:addCard("Phantom Assassin Telemetry", {})
    v.pvpHero = heroCard:addHeroCard({
        title = "PvP / Rep Standby",
        statusTag = "STANDBY",
        statusState = "idle",
        accent = "muted",
        badge = "PvP Ghost-Step: ACTIVE (JK = 0)",
        badgeColor = "active",
        metrics = "Rep: Loading...",
    })
    heroCard:addPairedButtons({
        label = "Hero Hunter",
        variant = "primary",
        onClick = function()
            local host = ctx and (ctx.os or ctx.kernel) or nil
            local res = AutoBest.apply(host, ctx, "hero_hunter")
            notifyUser(ctx, "Hero Hunter", tostring((type(res) == "table" and res.summary) or "Active"), 3, "info")
            refreshPvpSubView(v)
        end,
    }, {
        label = "PvP Rampage",
        variant = "danger",
        onClick = function()
            local host = ctx and (ctx.os or ctx.kernel) or nil
            local res = AutoBest.apply(host, ctx, "pvp_rampage")
            notifyUser(ctx, "PvP Rampage", tostring((type(res) == "table" and res.summary) or "Active"), 3, "danger")
            refreshPvpSubView(v)
        end,
    })

    local repCard = p:addCard("Rep Hunter, Hero Opp & Nemesis", {})
    repCard:addToggle("rep_enabled", { label = "Enable Auto Rep Farm" })
    repCard:addDropdown("rep_side", {
        label = "Reputation Side",
        options = { "Villain Farm", "Hero Farm", "All Players (Rampage)" },
        default = tostring(Config.get("rep_side") or "Villain Farm"),
    })
    repCard:addToggle("rep_hero_opportunist", { label = "Hero Rep Opportunist (+5%/tier)" })
    repCard:addToggle("rep_hero_opp_wait_alive_rank", { label = "Hold Hero Opp During Rank AliveTime" })
    repCard:addSlider("rep_hero_target_tier", {
        label = "Hero Opp Target Tier",
        min = 1,
        max = 22,
        step = 1,
        visibleWhen = function() return Config.get("rep_hero_opportunist") == true end,
    })
    repCard:addToggle("surv_nemesis_auto_bounty", { label = "Nemesis Auto-Bounty (Opt-In)" })
    repCard:addToggle("rep_include_innocent", { label = "Include Innocents" })
    repCard:addToggle("rep_skip_friends", { label = "Skip Friends" })
    repCard:addToggle("rep_skip_allies", { label = "Skip Ally Squads" })
    repCard:addToggle("rep_prioritize_revenge", { label = "Prioritize Revenge" })
    repCard:addToggle("rep_safe_only", { label = "Anti-Reflect Safe Only" })
    repCard:addSlider("rep_fs_safety_mult", {
        label = "FS Safety Multiplier",
        min = 1.0,
        max = 5.0,
        step = 0.1,
        decimals = 1,
        suffix = "x",
        visibleWhen = function() return Config.get("rep_safe_only") == true end,
    })
    repCard:addDropdown("rep_position_mode", {
        label = "PvP Positioning Mode",
        options = { "Stick Behind", "Hover Above" },
        default = tostring(Config.get("rep_position_mode") or "Stick Behind"),
    })
    repCard:addToggle("rep_train_when_empty", { label = "Train When No Targets" })
    repCard:addToggle("rep_hop_when_empty", { label = "Auto-Hop When Empty" })
    repCard:addSlider("rep_hop_cooldown", {
        label = "Empty-Server Hop Delay",
        min = 3,
        max = 180,
        step = 1,
        suffix = "s",
        visibleWhen = function() return Config.get("rep_hop_when_empty") == true end,
    })

    local assCard = p:addCard("Phantom Assassin v9.2", {})
    assCard:addToggle("rep_ghost_escape", { label = "Ghost Escape After Kill / Abort" })
    assCard:addToggle("rep_apex_bystander_veto", { label = "APEX Bystander Veto" })
    assCard:addSlider("rep_bystander_radius", {
        label = "Bystander Veto Radius",
        min = 150,
        max = 600,
        step = 10,
        suffix = " studs",
        visibleWhen = function() return Config.get("rep_apex_bystander_veto") == true end,
    })
    assCard:addSlider("rep_oneshot_mult", { label = "1-Shot FS Multiplier", min = 2.0, max = 10.0, step = 0.5, decimals = 1, suffix = "x" })
    assCard:addSlider("rep_abort_hp_pct", { label = "PvP Abort HP Threshold", min = 20, max = 80, step = 1, suffix = "%" })

    local burstAcc = assCard:addAccordion("Burst Timing Tuning", false)
    burstAcc:addSlider("rep_burst_probe_sec", { label = "Burst Probe Timeout", min = 0.4, max = 2.5, step = 0.1, decimals = 1, suffix = "s" })
    burstAcc:addSlider("rep_burst_stall_sec", { label = "Burst Stall Timeout", min = 0.8, max = 4.5, step = 0.1, decimals = 1, suffix = "s" })
    burstAcc:addSlider("rep_burst_ttk_sec", { label = "Burst Max TTK Cap", min = 1.5, max = 8.0, step = 0.1, decimals = 1, suffix = "s" })
end

-- --- Public API ---
function ViewFarm.mount(ws, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local v = {}
    ctx.viewFarm = v

    v.tabs = ws:addSegmentedTabs({
        { id = "training", label = "Training & BT" },
        { id = "combat", label = "Mob Blitz" },
        { id = "skills", label = "Skills" },
        { id = "pvp", label = "PvP / Rep" },
    }, {
        activeId = "training",
        onChange = function()
            ViewFarm.refresh(TelemetrySnapshot.get(), ctx)
        end,
    })

    mountTrainingPanel(v, v.tabs:getPanel("training"), ctx)
    mountCombatPanel(v, v.tabs:getPanel("combat"), ctx)
    mountSkillsPanel(v, v.tabs:getPanel("skills"))
    mountPvpPanel(v, v.tabs:getPanel("pvp"), ctx)

    ViewFarm.refresh(TelemetrySnapshot.get({ force = true }), ctx)
    return v
end

function ViewFarm.refresh(snap, ctx)
    local v = type(ctx) == "table" and ctx.viewFarm or nil
    if not v or not v.tabs then
        return
    end
    local s = type(snap) == "table" and snap or TelemetrySnapshot.get()
    local activeSub = v.tabs:getActive()
    if activeSub == "training" then
        refreshTrainingSubView(v, s, ctx)
    elseif activeSub == "combat" then
        refreshCombatSubView(v, s)
    elseif activeSub == "skills" then
        refreshSkillsSubView(v)
    elseif activeSub == "pvp" then
        refreshPvpSubView(v)
    end
end

return ViewFarm
