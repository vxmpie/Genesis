-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")

-- --- Module ---
local TabTraining = {}

-- --- Helpers ---
local function formatPeriodicPendingSuffix(sum)
    if type(sum) ~= "table" then
        return ""
    end
    local parts = {}
    local skipped = tonumber(sum.totalSkipped) or 0
    if skipped > 0 then
        table.insert(parts, string.format("ETA-Filtered (D:%d / W:%d)", tonumber(sum.dailySkipped) or 0, tonumber(sum.weeklySkipped) or 0))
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

function TabTraining.formatQuestEtaLine()
    local activeStat = select(1, TrainService.resolveTargetStat())
    local okZp, zpEta = pcall(TrainService.getActiveZonePushEta)
    local okEta, eta = false, nil
    if okZp and type(zpEta) == "table" then
        okEta, eta = true, zpEta
    else
        okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
    end
    if not okEta then
        return "Quest Goal: ETA Error (" .. Theme.escapeRichText(tostring(eta)) .. ")"
    end
    if type(eta) == "table" and eta.metadataLoading == true then
        return "Quest Goal: Loading Quest Data..."
    end
    if type(eta) ~= "table" then
        local okSum, sum = pcall(QuestService.getPeriodicFilterSummary)
        if okSum and type(sum) == "table" then
            if sum.metadataLoading == true then
                return "Quest Goal: Loading Quest Data..."
            end
            local pendingTxt = formatPeriodicPendingSuffix(sum)
            if #pendingTxt > 0 then
                return "Quest Goal: " .. pendingTxt
            end
        end
        return "Quest Goal: All active prioritized goals met"
    end
    local qType = Theme.escapeRichText(eta.questLabel or eta.questType or "Quest")
    if not eta.stat then
        return string.format("Quest Goal: [%s] %s", qType, Theme.escapeRichText(eta.etaText or "Mob Kills"))
    end
    local rateHr = (tonumber(eta.ratePerSec) or 0) * 3600
    local pctVal = (tonumber(eta.req) or 0) > 0 and ((tonumber(eta.current) or 0) / tonumber(eta.req) * 100) or 0
    local line = string.format(
        "Quest Goal: [%s] %s %s / %s (%s) | Rate: %s/h | ETA: %s",
        qType,
        Theme.escapeRichText(eta.stat),
        State.formatNumber(eta.current),
        State.formatNumber(eta.req),
        State.formatPct(pctVal),
        State.formatNumber(rateHr),
        Theme.escapeRichText(eta.etaText or "Calculating...")
    )
    if eta.questType == "Breakpoint" or eta.questType == "TargetQueue" then
        local pSum = type(eta.periodicFilter) == "table" and eta.periodicFilter or nil
        if not pSum then
            local okSum, sum = pcall(QuestService.getPeriodicFilterSummary)
            pSum = (okSum and type(sum) == "table") and sum or nil
        end
        local pendingTxt = formatPeriodicPendingSuffix(pSum)
        if #pendingTxt > 0 then
            line = line .. " | " .. pendingTxt
        end
    end
    return line
end

local function buildPilotSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "AUTOMATION")
    Theme.addToggle(box, "tr_enabled", "Enable Auto-Train", "Automatically warp, equip tools, and train stats")
    local savedMode = tostring(Config.get("tr_mode") or "Quest Priority Auto")
    if savedMode == "Main Quest Auto" then
        savedMode = "Quest Priority Auto"
    end
    local modeDd = box:AddDropdown("tr_mode", {
        Values = { "Quest Priority Auto", "Main Quest Only", "Single Stat", "Smart Balanced", "Target Queue" },
        Default = savedMode,
        Text = "Training Mode",
        Tooltip = "Quest Priority Auto follows Daily > Main > Weekly > Special; Main Quest Only follows Sath Main Quest; Single Stat uses Single Stat Target",
        Callback = function(val)
            Config.set("tr_mode", tostring(val))
        end,
    })
    ctx.trainEtaLabel = Theme.enableRichText(box:AddLabel({
        Text = TabTraining.formatQuestEtaLine(),
        DoesWrap = true,
    }))
    local zpTog = Theme.addToggle(box, "tr_auto_push_next_zone", "Auto-Push Next Monster Zone", "Temporarily train the missing BT/PP/FS stat when Next Locked Zone reaches readiness threshold, then auto-resume farming")
    local zpDep = hub:addDependencyBox(box)
    Theme.addSlider(zpDep, "tr_zone_push_min_pct", "Zone-Push Min Readiness", 50, 99, 0, "%")
    Theme.bindDependency(hub, zpDep, { { zpTog or "tr_auto_push_next_zone", true }, { "ui_expert_mode", true } })
    local snipeTog = Theme.addToggle(box, "tr_auto_snipe_breakpoint", "Auto-Snipe Breakpoint (>=2x)", "Automatically prioritize FS/BT/PP when nearing a >=2x training breakpoint, then resume normal routine")
    local snipeDep = hub:addDependencyBox(box)
    Theme.addSlider(snipeDep, "tr_auto_snipe_min_pct", "Breakpoint Snipe Min %", 75, 99, 0, "%")
    Theme.bindDependency(hub, snipeDep, { { snipeTog or "tr_auto_snipe_breakpoint", true }, { "ui_expert_mode", true } })
    Theme.addToggle(box, "tr_weekend_x2_pivot", "Weekend x2 Auto-Pivot", "Pause Shard Blitz/Dumbbell-Mob-Sync during Weekend x2 to maximize 2x stat gains, then resume on weekdays")
    Theme.addToggle(box, "tr_pure_grind_boost", "Pure Grind Boost (Skip Detours)", "Skip side detours and focus purely on active stat gain")
    Theme.addToggle(box, "brain_super_domino_enabled", "Brain Super-Domino", "Enable jump-scaled Super-Domino lookahead in BrainService")
    hub:addSectionHeader(box, "TARGETS")
    box:AddDropdown("tr_fallback_stat", {
        Values = { "PP", "BT", "FS", "MS", "JF" },
        Default = Config.get("tr_fallback_stat"),
        Text = "Fallback Stat (Quest Modes)",
        Tooltip = "Used by Quest Priority Auto and Main Quest Only once active quest goals are met",
        Callback = function(val)
            Config.set("tr_fallback_stat", tostring(val))
        end,
    })

    local singleDep = hub:addDependencyBox(box)
    singleDep:AddDropdown("tr_stat", {
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Default = Config.get("tr_stat"),
        Text = "Single Stat Target",
        Callback = function(val)
            Config.set("tr_stat", tostring(val))
        end,
    })
    Theme.bindDependency(hub, singleDep, { { modeDd or "tr_mode", "Single Stat" } })

    local queueDep = hub:addDependencyBox(box)
    for _, item in ipairs({
        { key = "tr_target_fs", label = "Target FS (e.g. 1B)" },
        { key = "tr_target_bt", label = "Target BT (e.g. 1B)" },
        { key = "tr_target_pp", label = "Target PP (e.g. 1B)" },
        { key = "tr_target_ms", label = "Target MS (e.g. 1M)" },
        { key = "tr_target_jf", label = "Target JF (e.g. 1M)" },
    }) do
        queueDep:AddInput(item.key, {
            Default = tostring(Config.get(item.key) or ""),
            Text = item.label,
            Finished = true,
            Callback = function(val)
                Config.set(item.key, tostring(val))
            end,
        })
    end
    Theme.bindDependency(hub, queueDep, { { modeDd or "tr_mode", "Target Queue" } })
end

local function buildBtLadderSubTab(ctx, box)
    local hub = ctx.hub
    local btModeDd = box:AddDropdown("tr_bt_mode", {
        Values = { "Safe AFK", "Death-Train" },
        Default = Config.get("tr_bt_mode"),
        Text = "BT Training Mode",
        Callback = function(val)
            Config.set("tr_bt_mode", tostring(val))
        end,
    })
    local btSafeDep = hub:addDependencyBox(box)
    Theme.addSlider(btSafeDep, "tr_bt_safety_mult", "BT Safe Multiplier", 1.5, 5.0, 1, "x")
    Theme.bindDependency(hub, btSafeDep, { { btModeDd or "tr_bt_mode", "Safe AFK" } })
    ctx.btLadderStatusLabel = box:AddLabel({
        Text = "BT Ladder: Idle",
        DoesWrap = true,
    })
    local retreatTog = Theme.addToggle(box, "tr_bt_hp_retreat", "BT Low-HP Step-Down", "Pure-ladder 3-tier BT protection: 1-step down, 2-step down, and lowest verified BT pool")
    local retreatDep = hub:addDependencyBox(box)
    Theme.addSlider(retreatDep, "tr_bt_hp_retreat_pct", "Retreat Below HP %", 5, 90, 0, "%")
    Theme.addSlider(retreatDep, "tr_bt_hp_return_pct", "Return Above HP %", 10, 100, 0, "%")
    Theme.addToggle(retreatDep, "tr_bt_same_chain_oscillator", "Same-Chain Pool Oscillator", "Step down 1 BT pool on the same chain before dropping chain tier (0s swap penalty)")
    Theme.addToggle(retreatDep, "tr_bt_thermal_governor", "BT Thermal Governor", "Auto-demote BT zone/chain when sustained yield drops below baseline")
    Theme.bindDependency(hub, retreatDep, { { retreatTog or "tr_bt_hp_retreat", true } })
    local retreatExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(retreatExpertDep, "tr_bt_hp_deep_retreat_pct", "Tier-2 Step-Down HP %", 5, 85, 0, "%")
    Theme.addSlider(retreatExpertDep, "tr_bt_hp_emergency_pct", "Tier-3 Base Pool HP %", 5, 50, 0, "%")
    Theme.bindDependency(hub, retreatExpertDep, { { retreatTog or "tr_bt_hp_retreat", true }, { "ui_expert_mode", true } })
end

local function buildDualAuxSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "FS DUMBBELL + MOBS")
    Theme.addToggle(box, "tr_dumbbell_farm_mobs", "Auto Farm Mobs (Dumbbell FS)", "Train FS via Dumbbell while simultaneously farming mobs for Shards & Drops (used when Auto-Train is ON and targeting FS)")
    box:AddDropdown("tr_dumbbell_fallback_spot", {
        Values = { "Best Safe BT Zone (BT+FS)", "Sky Perch (In-Bounds)", "Outside SafeZone" },
        Default = Config.get("tr_dumbbell_fallback_spot"),
        Text = "Dumbbell Fallback Spot",
        Tooltip = "Where to lift Dumbbell when mob zones are empty, on Shard Blitz cooldown, or unsafe",
        Callback = function(val)
            Config.set("tr_dumbbell_fallback_spot", tostring(val))
        end,
    })
    hub:addSectionHeader(box, "BT DUAL-TRAIN")
    Theme.addToggle(box, "tr_dual_bt_fs", "Dual-Train FS + BT", "Hold best Dumbbell while soaking in BT pool (auto-disables Body Chain)", function(val)
        if val then
            Theme.syncMutuallyExclusiveToggles(hub, "tr_dual_bt_fs", { "tr_auto_chain" })
            TrainService.unequipChainIfNeeded()
        end
    end)
    Theme.addToggle(box, "tr_dual_bt_pp_fly", "Dual-Train BT + Fly Meditate", "When no Dumbbell is owned, activate Fly + Meditate inside BT zone for x10 PP + BT (auto-disables Body Chain)", function(val)
        if val then
            Theme.syncMutuallyExclusiveToggles(hub, "tr_dual_bt_pp_fly", { "tr_auto_chain" })
            TrainService.unequipChainIfNeeded()
        end
    end)
    hub:addSectionHeader(box, "CONCURRENT MS / JF")
    Theme.addToggle(box, "tr_concurrent_ms_jf", "Concurrent MS/JF Remote", "Fire Add_MS/Add_JF while training outside SafeZone")
    Theme.addToggle(box, "tr_ms_jf_use_afk_pad", "Use AFK Gym Pad (1.5s MS / 0.5s JF)", "Use gym AFK pad cadence for faster MS/JF training when applicable")
    Theme.addToggle(box, "tr_ms_jf_smart_pacing", "Smart MS/JF Pacing (OFF = Always-Fast)", "Keep OFF for always-fast MS/JF cadence; turn ON for eco pacing")
    box:AddDropdown("tr_ms_jf_method", {
        Values = { "Remote", "Gym AFK" },
        Default = Config.get("tr_ms_jf_method"),
        Text = "MS/JF Method",
        Callback = function(val)
            Config.set("tr_ms_jf_method", tostring(val))
        end,
    })
end

local function buildZoneControlSubTab(ctx, box)
    local hub = ctx.hub
    local zoneModeDd = box:AddDropdown("tr_zone_mode", {
        Values = { "Auto Best", "Manual" },
        Default = Config.get("tr_zone_mode"),
        Text = "Zone Selection Mode",
        Callback = function(val)
            Config.set("tr_zone_mode", tostring(val))
        end,
    })
    local manualDep = hub:addDependencyBox(box)
    for _, spec in ipairs({
        { stat = "FS", key = "tr_manual_zone_fs", label = "Manual [FS] Area" },
        { stat = "BT", key = "tr_manual_zone_bt", label = "Manual [BT] Area" },
        { stat = "PP", key = "tr_manual_zone_pp", label = "Manual [PP] Area" },
    }) do
        local function buildAreaOpts()
            local list = { "(Auto)" }
            for _, area in ipairs(Registry.getTrainingAreas(spec.stat)) do
                table.insert(list, area.label)
            end
            return list
        end
        local opts = buildAreaOpts()
        local saved = tostring(Config.get(spec.key) or "")
        local dd = manualDep:AddDropdown(spec.key, {
            Values = opts,
            Default = (#saved > 0) and saved or "(Auto)",
            Text = spec.label,
            Callback = function(val)
                if ctx.suppressDynamicCallback then
                    return
                end
                Config.set(spec.key, val == "(Auto)" and "" or tostring(val))
            end,
        })
        if type(ctx.dynamicRefreshers) == "table" then
            table.insert(ctx.dynamicRefreshers, function()
                local fresh = buildAreaOpts()
                local target = dd or (ctx.hub and ctx.hub.Options and ctx.hub.Options[spec.key])
                if target and type(target.SetValues) == "function" then
                    pcall(target.SetValues, target, fresh)
                    local cur = tostring(Config.get(spec.key) or "")
                    pcall(target.SetValue, target, (#cur > 0) and cur or "(Auto)")
                end
            end)
        end
    end
    Theme.bindDependency(hub, manualDep, { { zoneModeDd or "tr_zone_mode", "Manual" } })
end

local function buildWeightsChainsSubTab(ctx, box)
    local hub = ctx.hub
    hub:addSectionHeader(box, "LEG WEIGHTS")
    ctx.weightCapLabel = box:AddLabel({
        Text = TrainService.getWeightCapStatus(),
        DoesWrap = true,
    })

    local autoWeightTog = Theme.addToggle(box, "tr_auto_weight", "Auto Best Leg Weight", "Checks MS & JF thresholds + WarnTxt auto step-down", function()
        TrainService.resetWeightSessionCap()
    end)
    local function buildLegOpts()
        local list = { "0 - None" }
        for _, w in ipairs(Registry.getLegWeights()) do
            table.insert(list, string.format("%d - %s (Req %s)", w.id, w.label, State.formatNumber(w.reqStat)))
        end
        return list
    end
    local legOpts = buildLegOpts()
    ctx.legWeightOpts = legOpts
    local weightDep = hub:addDependencyBox(box)
    local weightDd = weightDep:AddDropdown("tr_manual_weight_dd", {
        Values = legOpts,
        Default = Theme.findOptionByPattern(legOpts, Config.get("tr_manual_weight"), "^(%d+)"),
        Text = "Manual Leg Weight",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_weight", id)
            if Config.get("tr_auto_weight") ~= true then
                TrainService.applyLegWeightNow(id)
            end
        end,
    })
    weightDep:AddButton({
        Text = "Apply Manual Weight",
        Func = function()
            TrainService.resetWeightSessionCap()
            local id = tonumber(Config.get("tr_manual_weight")) or 0
            TrainService.applyLegWeightNow(id)
            hub:notify("Leg Weight", "Applied Leg Weight tier " .. tostring(id), 2, "check")
        end,
    })
    Theme.bindDependency(hub, weightDep, { { autoWeightTog or "tr_auto_weight", false } })

    hub:addSectionHeader(box, "DUMBBELL & CHAIN")

    ctx.chainDbStatusLabel = box:AddLabel({
        Text = TrainService.getChainDumbbellStatus(),
        DoesWrap = true,
    })

    local autoDbTog = Theme.addToggle(box, "tr_auto_dumbbell", "Auto Best Dumbbell", "Equip highest usable FS Dumbbell automatically")
    local function buildDbOpts()
        local list = { "0 - None" }
        for _, d in ipairs(Registry.getDumbbells()) do
            table.insert(list, tostring(d.id) .. " - " .. d.label)
        end
        return list
    end
    local dbOpts = buildDbOpts()
    ctx.dumbbellOpts = dbOpts
    local dbDep = hub:addDependencyBox(box)
    local dbDd = dbDep:AddDropdown("tr_manual_db_dd", {
        Values = dbOpts,
        Default = Theme.findOptionByPattern(dbOpts, Config.get("tr_manual_dumbbell"), "^(%d+)"),
        Text = "Manual Dumbbell",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_dumbbell", id)
            if Config.get("tr_auto_dumbbell") ~= true then
                TrainService.applyDumbbellNow(id)
            end
        end,
    })
    Theme.bindDependency(hub, dbDep, { { autoDbTog or "tr_auto_dumbbell", false } })

    local autoChainTog = Theme.addToggle(box, "tr_auto_chain", "Auto Best Body Chain", "Equip highest profitable BT Lock Chain automatically (auto-disables Dual-Train modes)", function(val)
        if val then
            Theme.syncMutuallyExclusiveToggles(hub, "tr_auto_chain", { "tr_dual_bt_pp_fly", "tr_dual_bt_fs" })
        end
    end)
    local function buildChainOpts()
        local list = { "0 - None" }
        for _, c in ipairs(Registry.getBodyChains()) do
            table.insert(list, tostring(c.id) .. " - " .. c.label)
        end
        return list
    end
    local chOpts = buildChainOpts()
    ctx.chainOpts = chOpts
    local chDep = hub:addDependencyBox(box)
    local chDd = chDep:AddDropdown("tr_manual_chain_dd", {
        Values = chOpts,
        Default = Theme.findOptionByPattern(chOpts, Config.get("tr_manual_chain"), "^(%d+)"),
        Text = "Manual Body Chain",
        Callback = function(val)
            if ctx.suppressDynamicCallback then
                return
            end
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_chain", id)
            if Config.get("tr_auto_chain") ~= true then
                TrainService.applyBodyChainNow(id)
            end
        end,
    })
    Theme.bindDependency(hub, chDep, { { autoChainTog or "tr_auto_chain", false } })

    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local freshW = buildLegOpts()
            ctx.legWeightOpts = freshW
            local ddW = weightDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.tr_manual_weight_dd)
            if ddW and type(ddW.SetValues) == "function" then
                pcall(ddW.SetValues, ddW, freshW)
                pcall(ddW.SetValue, ddW, Theme.findOptionByPattern(freshW, Config.get("tr_manual_weight"), "^(%d+)"))
            end
            local freshDb = buildDbOpts()
            ctx.dumbbellOpts = freshDb
            local ddDb = dbDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.tr_manual_db_dd)
            if ddDb and type(ddDb.SetValues) == "function" then
                pcall(ddDb.SetValues, ddDb, freshDb)
                pcall(ddDb.SetValue, ddDb, Theme.findOptionByPattern(freshDb, Config.get("tr_manual_dumbbell"), "^(%d+)"))
            end
            local freshCh = buildChainOpts()
            ctx.chainOpts = freshCh
            local ddCh = chDd or (ctx.hub and ctx.hub.Options and ctx.hub.Options.tr_manual_chain_dd)
            if ddCh and type(ddCh.SetValues) == "function" then
                pcall(ddCh.SetValues, ddCh, freshCh)
                pcall(ddCh.SetValue, ddCh, Theme.findOptionByPattern(freshCh, Config.get("tr_manual_chain"), "^(%d+)"))
            end
        end)
    end
end

-- --- Flight Deck Helpers ---
local function syncToggleKey(hub, key, val)
    local flag = val == true
    Config.set(key, flag)
    local tog = hub and hub.Toggles and hub.Toggles[key]
    if tog and type(tog.SetValue) == "function" then
        pcall(tog.SetValue, tog, flag)
    end
end

local function updateTrainingHero(ctx)
    if not ctx or not ctx.trainHeroCard then
        return
    end
    local stat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local shortZone = Telemetry.shortenZoneLabel(State.currentZone)
    local liveSec = tonumber(State.getRollingRatePerSec(stat)) or 0
    local rateHr = (Theme.isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
    local rawHp = tonumber(State.getHpPercent())
    local hpPct = Theme.isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
    local hpCol = hpPct >= 60 and Theme.GREEN or (hpPct >= 30 and Theme.GOLD or Theme.RED)

    local tag, stState, accent = "IDLE", "idle", "muted"
    if State.isDumbbellMobSync == true then
        tag, stState, accent = "SYNC", "blitz", "blitz"
    elseif Config.get("tr_enabled") == true then
        local btMode = tostring(Config.get("tr_bt_mode") or "")
        if stat == "BT" and string.find(btMode, "Death", 1, true) then
            tag, stState, accent = "DEATH-TRAIN", "gold", "gold"
        else
            tag, stState, accent = "ACTIVE", "active", "active"
        end
    end
    local metrics = string.format(
        "Zone: %s | Rate: +%s/hr\n<font color=\"%s\">HP %d%%</font> | Mode: %s",
        Theme.escapeRichText(shortZone),
        State.formatNumber(rateHr),
        hpCol,
        hpPct,
        Theme.escapeRichText(tostring(Config.get("tr_mode") or "Quest Priority Auto"))
    )
    pcall(function()
        ctx.trainHeroCard:setTitle("Training " .. stat)
        ctx.trainHeroCard:setStatus(tag, stState)
        ctx.trainHeroCard:setAccent(accent)
        ctx.trainHeroCard:setMetrics(metrics)
    end)
end

local function updateTrainingGoalBar(ctx)
    if not ctx or not ctx.trainGoalBar then
        return
    end
    local stat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    local okZp, zpEta = pcall(TrainService.getActiveZonePushEta)
    local okEta, eta = false, nil
    if okZp and type(zpEta) == "table" then
        okEta, eta = true, zpEta
    else
        okEta, eta = pcall(QuestService.getActiveTrainingEta, stat)
    end
    if okEta and type(eta) == "table" and (tonumber(eta.req) or 0) > 0 then
        local pct = math.clamp(((tonumber(eta.current) or 0) / tonumber(eta.req)) * 100, 0, 100)
        local lbl = tostring(eta.questLabel or ("Goal " .. stat))
        local valTxt = string.format("%s | ETA %s", State.formatPct(pct), tostring(eta.etaShortText or eta.etaText or "?"))
        pcall(ctx.trainGoalBar.setProgress, ctx.trainGoalBar, pct, lbl, valTxt, "gold")
        return
    end
    local okBp, bp = pcall(Registry.getNextTrainingBreakpoint, stat)
    if okBp and type(bp) == "table" and (tonumber(bp.req) or 0) > 0 then
        local pct = math.clamp(tonumber(bp.progressPct) or 0, 0, 100)
        local liveSec = tonumber(State.getRollingRatePerSec(stat)) or 0
        local rem = math.max(0, (tonumber(bp.req) or 0) - (tonumber(bp.current) or 0))
        local etaTxt = (Theme.isFiniteNum(liveSec) and liveSec > 0) and State.formatDuration(rem / liveSec) or ("Need " .. State.formatNumber(rem))
        pcall(ctx.trainGoalBar.setProgress, ctx.trainGoalBar, pct, "Next BP: " .. tostring(bp.label or stat), string.format("%s | %s", State.formatPct(pct), etaTxt), "blitz")
    else
        pcall(ctx.trainGoalBar.setProgress, ctx.trainGoalBar, 100, "Training " .. stat, "Max Tier", "active")
    end
end

local function updateTrainingChips(ctx)
    if not ctx or not ctx.trainStatusChips or type(ctx.trainStatusChips.setChips) ~= "function" then
        return
    end
    local hub = ctx.hub
    local function makeChip(label, key, onText, offText, onCol, extraKey)
        local isOn = Config.get(key) == true
        return {
            label = label,
            value = isOn and onText or offText,
            color = isOn and (onCol or "active") or "muted",
            onTap = function()
                local nextVal = not (Config.get(key) == true)
                syncToggleKey(hub, key, nextVal)
                if extraKey then
                    local extTog = hub and hub.Toggles and hub.Toggles[extraKey]
                    if extTog and type(extTog.SetValue) == "function" then
                        pcall(extTog.SetValue, extTog, nextVal)
                    end
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("Training", label .. ": " .. (nextVal and onText or offText), 2, "zap")
                end
            end,
        }
    end
    pcall(ctx.trainStatusChips.setChips, ctx.trainStatusChips, {
        makeChip("TRAIN", "tr_enabled", "ON", "OFF", "active", "dash_tr_enabled"),
        makeChip("DB+MOB", "tr_dumbbell_farm_mobs", "ON", "OFF", "blitz"),
        makeChip("CHAIN", "tr_auto_chain", "ON", "OFF", "gold"),
        makeChip("WEIGHT", "tr_auto_weight", "ON", "OFF", "info"),
        makeChip("BT-RET", "tr_bt_hp_retreat", "ON", "OFF", "active"),
        makeChip("X2-PIV", "tr_weekend_x2_pivot", "ON", "OFF", "gold"),
    })
end

local function updateTrainingBreakpointTable(ctx)
    if not ctx or not ctx.trainBpTable or type(ctx.trainBpTable.setRows) ~= "function" then
        return
    end
    local hub = ctx.hub
    local ok, rows = pcall(Telemetry.getBreakpointLadderRows, State.activeTrainStat)
    if not ok or type(rows) ~= "table" then
        return
    end
    for _, r in ipairs(rows) do
        local statCode = tostring(r.code or r.left or "")
        if statCode == "FS" or statCode == "BT" or statCode == "PP" then
            r.onTap = function()
                Config.set("tr_stat", statCode)
                local dd = hub and hub.Options and hub.Options.tr_stat
                if dd and type(dd.SetValue) == "function" then
                    pcall(dd.SetValue, dd, statCode)
                end
                if hub and type(hub.notify) == "function" then
                    hub:notify("Training", "Training Target: " .. statCode .. " (used in Single Stat mode)", 2, "zap")
                end
            end
        end
    end
    pcall(ctx.trainBpTable.setRows, ctx.trainBpTable, rows)
end

local function buildTrainingDecks(ctx, tab)
    local hub = ctx.hub
    local deckLeft = hub:addLeftGroupbox(tab, "Training Flight Deck", "activity")
    ctx.trainHeroCard = hub:addHeroCard(deckLeft, {
        title = "Training",
        statusTag = "IDLE",
        statusState = "idle",
        accent = "muted",
        metrics = "Zone: None | Rate: +0/hr",
    })
    ctx.trainGoalBar = hub:addProgressBar(deckLeft, {
        label = "Active Goal",
        valueText = "0%",
        progress = 0,
        state = "gold",
    })
    ctx.trainStatusChips = hub:addStatusChips(deckLeft, { maxChips = 6, columns = 3, chipHeight = 24 })
    updateTrainingHero(ctx)
    updateTrainingGoalBar(ctx)
    updateTrainingChips(ctx)

    local deckRight = hub:addRightGroupbox(tab, "Breakpoint & Ladder Deck", "trending-up")
    ctx.trainKpiGrid = hub:addKpiGrid(deckRight, {})
    local okKpi, cells = pcall(Telemetry.getTrainingKpiCells)
    if okKpi and type(cells) == "table" then
        pcall(ctx.trainKpiGrid.setCells, ctx.trainKpiGrid, cells)
    end
    hub:addSectionHeader(deckRight, "NEXT BREAKPOINTS (TAP STAT)")
    ctx.trainBpTable = hub:addMetricTable(deckRight, { maxRows = 3, rowHeight = 28, showBars = true })
    updateTrainingBreakpointTable(ctx)
end

-- --- Public API ---
function TabTraining.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Training", "zap")
    ctx.trainingTab = tab

    Theme.safeSection(hub, Watcher, "Training/FlightDeck", function()
        buildTrainingDecks(ctx, tab)
    end)

    local leftTabbox = hub:addLeftTabbox(tab, "Training")
    local pilotBox = (leftTabbox and leftTabbox:AddTab("Pilot")) or hub:addLeftGroupbox(tab, "Pilot", "zap")
    local btBox = (leftTabbox and leftTabbox:AddTab("BT")) or hub:addLeftGroupbox(tab, "BT", "shield")
    local dualBox = (leftTabbox and leftTabbox:AddTab("Dual")) or hub:addLeftGroupbox(tab, "Dual", "layers")

    Theme.safeSection(hub, Watcher, "Training/Pilot", function()
        buildPilotSubTab(ctx, pilotBox)
    end)
    Theme.safeSection(hub, Watcher, "Training/BT", function()
        buildBtLadderSubTab(ctx, btBox)
    end)
    Theme.safeSection(hub, Watcher, "Training/Dual", function()
        buildDualAuxSubTab(ctx, dualBox)
    end)

    local rightTabbox = hub:addRightTabbox(tab, "Zones & Loadout")
    local zoneBox = (rightTabbox and rightTabbox:AddTab("Zones")) or hub:addRightGroupbox(tab, "Zones", "map-pin")
    local loadBox = (rightTabbox and rightTabbox:AddTab("Weights")) or hub:addRightGroupbox(tab, "Weights", "layers")

    Theme.safeSection(hub, Watcher, "Training/Zones", function()
        buildZoneControlSubTab(ctx, zoneBox)
    end)
    Theme.safeSection(hub, Watcher, "Training/Weights", function()
        buildWeightsChainsSubTab(ctx, loadBox)
    end)
end

function TabTraining.refresh(ctx, now, lastRefreshAt)
    if (now - (lastRefreshAt["trainTier2"] or 0)) < 2.0 then
        return
    end
    lastRefreshAt["trainTier2"] = now

    updateTrainingHero(ctx)
    updateTrainingGoalBar(ctx)
    updateTrainingChips(ctx)
    if ctx.trainKpiGrid and type(ctx.trainKpiGrid.setCells) == "function" then
        local okKpi, cells = pcall(Telemetry.getTrainingKpiCells)
        if okKpi and type(cells) == "table" then
            pcall(ctx.trainKpiGrid.setCells, ctx.trainKpiGrid, cells)
        end
    end
    updateTrainingBreakpointTable(ctx)

    if ctx.trainEtaLabel and Theme.isLabelVisible(ctx.trainEtaLabel) then
        local ok, txt = pcall(TabTraining.formatQuestEtaLine)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("trainEta", ctx.trainEtaLabel, txt)
        end
    end
    if ctx.weightCapLabel and Theme.isLabelVisible(ctx.weightCapLabel) then
        local ok, txt = pcall(TrainService.getWeightCapStatus)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("weightCap", ctx.weightCapLabel, txt)
        end
    end
    if ctx.chainDbStatusLabel and Theme.isLabelVisible(ctx.chainDbStatusLabel) then
        local ok, txt = pcall(TrainService.getChainDumbbellStatus)
        if ok and type(txt) == "string" then
            ctx.setLabelIfChanged("chainDbStatus", ctx.chainDbStatusLabel, txt)
        end
    end
    if ctx.btLadderStatusLabel and Theme.isLabelVisible(ctx.btLadderStatusLabel) then
        local ok, tel = pcall(TrainService.getBtLadderTelemetry)
        if ok and type(tel) == "table" and type(tel.text) == "string" then
            ctx.setLabelIfChanged("btLadderStatus", ctx.btLadderStatusLabel, tel.text)
        elseif ok and type(tel) == "string" then
            ctx.setLabelIfChanged("btLadderStatus", ctx.btLadderStatusLabel, tel)
        end
    end
end

return TabTraining
