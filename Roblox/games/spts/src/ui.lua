-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local AutoBest = require("services/auto_best")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local KillLogService = require("services/killlog_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local RadarService = require("services/radar_service")
local RepService = require("services/rep_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local UIHub = require("ui_hub")
local UniversalDumper = require("universal_dumper")
local UniversalTab = require("universal_tab")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")
local Oracle = require("ui/oracle")
local TacticalRadar = require("ui/tactical_radar")
local TabCommand = require("ui/tab_command")
local TabTraining = require("ui/tab_training")
local TabCombat = require("ui/tab_combat")
local TabSurvival = require("ui/tab_survival")
local TabProgression = require("ui/tab_progression")
local TabSystem = require("ui/tab_system")
local okVerify, VerifyV135 = pcall(require, "verify_v135")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Module ---
local UI = {
    hub = nil,
    ctx = nil,
    universalCtrl = nil,
    tabChangedUnsub = nil,
    running = false,
    refreshStats = {
        count = 0,
        lastAt = 0,
        lastErr = nil,
    },
}

function UI.getRefreshHealth()
    local stats = UI.refreshStats or { count = 0, lastAt = 0, lastErr = nil }
    local lastAgeSec = (stats.lastAt and stats.lastAt > 0) and (math.floor((os.clock() - stats.lastAt) * 100) / 100) or -1
    return {
        running = UI.running == true,
        count = tonumber(stats.count) or 0,
        lastAgeSec = lastAgeSec,
        lastErr = stats.lastErr,
    }
end

local TAB_REFRESHERS = {
    Command = TabCommand.refresh,
    Training = TabTraining.refresh,
    Combat = TabCombat.refresh,
    Survival = TabSurvival.refresh,
    Progression = TabProgression.refresh,
    System = TabSystem.refresh,
}

-- --- Mini-HUD Helpers ---
local function shortenZoneLabel(zoneStr)
    return Telemetry.shortenZoneLabel(zoneStr)
end

UI.shortenZoneLabel = shortenZoneLabel

local function formatCompactActivity(doing, mode)
    local raw = (doing ~= "" and doing ~= "Idle") and doing or mode
    raw = string.gsub(raw, "^Training%s+", "")
    raw = string.gsub(raw, "%s*%[([A-Z]+)%]", "")
    raw = string.gsub(raw, "%s*%(x%d+%)", "")
    raw = string.gsub(raw, "%s*%(", ": ")
    raw = string.gsub(raw, "%)", "")
    raw = string.gsub(raw, "%s+", " ")
    raw = string.gsub(raw, "^%s+", "")
    raw = string.gsub(raw, "%s+$", "")
    if #raw > 28 then
        raw = string.sub(raw, 1, 28)
    end
    return raw ~= "" and raw or mode
end

local function updateMiniHud(ctx, perf, sharedSnap)
    local pill = ctx.miniHudPill
    if not pill or Config.get("ui_mini_hud") ~= true then
        return
    end
    pcall(function()
        local fps = math.floor(tonumber(perf and perf.fps) or 0)
        local snap = sharedSnap or TabCommand.getLiveGoalSnapshot()
        local activeLabel = formatCompactActivity(snap.doing, snap.mode)

        local dk = (type(snap.deltaKey) == "table") and snap.deltaKey or ((type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil)
        local dkTag = ""
        if type(dk) == "table" then
            if dk.locked == true then
                dkTag = " | KEY-LOCK"
            elseif dk.state == "WARNING" then
                local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
                dkTag = string.format(" | WARN %dm", wm)
            elseif dk.tracked == true and type(dk.shortText) == "string" and #dk.shortText > 0 then
                dkTag = " | Key " .. string.gsub(dk.shortText, "%s+left$", "")
            end
        end

        local line1 = string.format("%s | HP %d%% | %d FPS%s", activeLabel, snap.hpPct, fps, dkTag)
        local shortZone = shortenZoneLabel(State.currentZone)
        local line2
        local pct = snap.progressPct
        local syncEta = (snap.isCombat and State.isDumbbellMobSync == true and type(snap.syncEta) == "table" and snap.syncEta.etaShortText) and snap.syncEta or nil
        if syncEta then
            local qCode = tostring(syncEta.questKey or "")
            if qCode == "" then
                local st = tostring(syncEta.stat or "FS")
                local num = string.match(tostring(syncEta.questLabel or ""), "#(%d+)")
                qCode = num and (st .. num) or st
            end
            line2 = string.format(
                "%s/h | +%s Shd | %s %s",
                State.formatNumber(snap.killHr),
                State.formatNumber(snap.shardHr),
                qCode,
                tostring(syncEta.etaShortText)
            )
            pct = tonumber(syncEta.progressPct) or pct
        elseif snap.isCombat then
            line2 = string.format("%s Kills/hr | +%s Shards/hr | %s", State.formatNumber(snap.killHr), State.formatNumber(snap.shardHr), shortZone)
        elseif type(snap.goalLabel) == "string"
            and #snap.goalLabel > 0
            and snap.goalLabel ~= "Quest Goals Met"
            and not string.find(snap.goalLabel, "ETA-Filtered", 1, true)
            and snap.goalLabel ~= "ETA Error"
        then
            line2 = string.format("%s (%.0f%%) | %s | ETA %s", tostring(snap.activeStat or "FS"), pct, snap.rateText, snap.etaText)
        else
            line2 = string.format("%s | %s", snap.rateText, shortZone)
            pct = nil
        end

        local hudSig = tostring(snap.statusState) .. "|" .. line1 .. "|" .. line2 .. "|" .. tostring(pct)
        if ctx.lastMiniHudSig == hudSig then
            return
        end
        ctx.lastMiniHudSig = hudSig

        if type(pill.setStatus) == "function" then
            pill:setStatus(snap.statusState)
        end
        if type(pill.setText) == "function" then
            pill:setText(line1, line2)
        end
        if type(pill.setProgress) == "function" then
            pill:setProgress(pct)
        end
        if type(pill.setDrawerData) == "function" then
            local actStat = tostring((syncEta and syncEta.stat) or snap.activeStat or State.activeTrainStat or "FS")
            local statSec = tonumber(State.getRollingRatePerSec(actStat)) or 0
            local statHr = (Theme.isFiniteNum(statSec) and statSec > 0) and (statSec * 3600) or 0
            local pipeParts = {}
            local stages = Telemetry.getDecisionPipeline(snap)
            for _, st in ipairs(stages) do
                table.insert(pipeParts, tostring(st.tag or "") .. ":" .. tostring(st.value or "--"))
            end
            pill:setDrawerData({
                goalText = string.format("%s | %s", tostring(snap.goalLabel or "Active Goal"), tostring(snap.valText or "")),
                progressPct = pct or 0,
                kpi1 = string.format("K %s/h", State.formatNumber(snap.killHr)),
                kpi2 = string.format("S +%s/h", State.formatNumber(snap.shardHr)),
                kpi3 = string.format("%s +%s/h", actStat, State.formatNumber(statHr)),
                pipelineText = table.concat(pipeParts, " > "),
            })
        end
    end)
end

local function setupMiniHud(hub, ctx)
    local pill = hub:addDraggablePill("GENESIS SPTS | Booting...", "activity")
    if not pill then
        return nil
    end
    pill:setVisible(Config.get("ui_mini_hud") == true)
    if type(pill.setQuickActions) == "function" then
        pill:setQuickActions({
            {
                label = "Cmd",
                onClick = function()
                    if type(hub.toggleCommandPalette) == "function" then
                        hub:toggleCommandPalette()
                    end
                end,
            },
            {
                label = "AFK",
                onClick = function()
                    local curCtx = UI.ctx
                    if curCtx and curCtx.afkOverlay and type(curCtx.afkOverlay.setVisible) == "function" then
                        local nextVis = not curCtx.afkOverlay:isVisible()
                        curCtx.afkOverlay:setVisible(nextVis)
                    end
                end,
            },
            {
                label = "Pause",
                onClick = function()
                    local nextVal = not (Config.get("pause_all") == true)
                    Config.set("pause_all", nextVal)
                    State.setPaused(nextVal or State.updateGuardPaused == true)
                    local tog = hub.Toggles and hub.Toggles.pause_all
                    if tog and type(tog.SetValue) == "function" then
                        pcall(tog.SetValue, tog, nextVal)
                    end
                    hub:notify("Genesis", nextVal and "Paused all loops" or "Resumed automation", 2, nextVal and "pause" or "play")
                end,
            },
            {
                label = "Panic",
                accent = "danger",
                confirm = true,
                onClick = function()
                    TrainService.panicSafeZone()
                    Config.set("pause_all", true)
                    State.setPaused(true)
                    local tog = hub.Toggles and hub.Toggles.pause_all
                    if tog and type(tog.SetValue) == "function" then
                        pcall(tog.SetValue, tog, true)
                    end
                end,
            },
        })
    end
    if type(pill.setDrawerModes) == "function" then
        pill:setDrawerModes({
            {
                label = "Best AFK",
                accent = "gold",
                onClick = function()
                    TabCommand.applyPreset(hub, ctx or UI.ctx, "best_afk_farm")
                end,
            },
            {
                label = "Quest",
                accent = "active",
                onClick = function()
                    TabCommand.applyPreset(hub, ctx or UI.ctx, "quest_pilot")
                end,
            },
            {
                label = "Blitz",
                accent = "blitz",
                onClick = function()
                    TabCommand.applyPreset(hub, ctx or UI.ctx, "shard_blitz")
                end,
            },
            {
                label = "BT Death",
                accent = "gold",
                onClick = function()
                    TabCommand.applyPreset(hub, ctx or UI.ctx, "bt_death")
                end,
            },
        })
    end
    return pill
end

-- --- OLED AFK Overlay & Quick Command Palette ---
local function togglePauseAll(hub)
    local nextVal = not (Config.get("pause_all") == true)
    Config.set("pause_all", nextVal)
    State.setPaused(nextVal or State.updateGuardPaused == true)
    local tog = hub.Toggles and hub.Toggles.pause_all
    if tog and type(tog.SetValue) == "function" then
        pcall(tog.SetValue, tog, nextVal)
    end
    return nextVal
end

local function setupAfkOverlay(hub)
    if type(hub.createAfkOverlay) ~= "function" then
        return nil
    end
    local ov
    ov = hub:createAfkOverlay({
        title = "GENESIS HUB",
        onWake = function()
            if ov then
                ov:setVisible(false)
            end
            Config.set("perf_3d_disabled", false)
            PerfService.set3dRenderDisabled(false)
            local tog = hub.Toggles and hub.Toggles.perf_3d_disabled
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, false)
            end
            hub:notify("Render", "3D Rendering restored", 2, "check")
        end,
        onTogglePause = function()
            local nextVal = togglePauseAll(hub)
            hub:notify("Genesis", nextVal and "Paused all loops" or "Resumed automation", 2, nextVal and "pause" or "play")
        end,
    })
    if ov and Config.get("perf_3d_disabled") == true then
        ov:setVisible(true)
    end
    return ov
end

local function updateAfkOverlay(ctx, perf, sharedSnap)
    local ov = ctx.afkOverlay
    if not ov or type(ov.isVisible) ~= "function" or not ov:isVisible() then
        return
    end
    pcall(function()
        local snap = sharedSnap or TabCommand.getLiveGoalSnapshot()
        local gains = State.getSessionGains() or {}
        local gainsText = string.format(
            "Kills +%s | Shards +%s\nTP +%s",
            State.formatNumber(tonumber(gains.Kills) or 0),
            State.formatNumber(tonumber(gains.Shards) or 0),
            State.formatNumber(tonumber(gains.TP) or 0)
        )
        local fps = math.floor(tonumber(perf and perf.fps) or 0)
        local ram = math.floor(tonumber(perf and perf.ramMB) or 0)
        local sysText = string.format(
            "HP %d%% | Deaths %d\nHops %d | %d FPS | %dMB",
            snap.hpPct,
            tonumber(State.deaths) or 0,
            tonumber(State.hopCount) or 0,
            fps,
            ram
        )
        if type(ov.setKeyBadge) == "function" then
            local dk = (type(State.getDeltaKeyStatus) == "function") and State.getDeltaKeyStatus(false) or nil
            if type(dk) == "table" then
                if dk.locked == true then
                    ov:setKeyBadge("KEY-LOCK", "danger")
                elseif dk.state == "WARNING" then
                    local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
                    ov:setKeyBadge(string.format("WARN %dm", wm), "gold")
                elseif dk.state == "ARMED" then
                    if type(dk.shortText) == "string" and #dk.shortText > 0 then
                        ov:setKeyBadge("KEY " .. string.gsub(dk.shortText, "%s+left$", ""), "active")
                    else
                        ov:setKeyBadge("KEY OK", "active")
                    end
                else
                    ov:setKeyBadge("", "muted")
                end
            end
        end
        local goalLabel = snap.goalLabel
        local progressPct = snap.progressPct
        local etaText = snap.etaText
        local rateText = snap.rateText
        if State.isDumbbellMobSync == true then
            local sStat = (type(snap.syncEta) == "table" and snap.syncEta.stat) or tostring(State.activeTrainStat or "FS")
            local statSec = tonumber(State.getRollingRatePerSec(sStat)) or 0
            local statHr = (Theme.isFiniteNum(statSec) and statSec > 0) and (statSec * 3600) or 0
            rateText = string.format(
                "%s/h | +%s Shd/h | %s +%s/h",
                State.formatNumber(snap.killHr),
                State.formatNumber(snap.shardHr),
                tostring(sStat),
                State.formatNumber(statHr)
            )
            if type(snap.syncEta) == "table" then
                goalLabel = "Dual-Sync: " .. tostring(snap.syncEta.questLabel or sStat)
                progressPct = tonumber(snap.syncEta.progressPct) or progressPct
                etaText = tostring(snap.syncEta.etaShortText or etaText)
            end
        end
        local shortZone = shortenZoneLabel(State.currentZone)
        local targetText = (State.isDumbbellMobSync == true) and "Dumbbell FS + Blitz" or tostring(State.combatTarget or "None")
        ov:update({
            statusTag = snap.statusTag,
            statusState = snap.statusState,
            mode = (snap.doing ~= "" and snap.doing ~= "Idle") and snap.doing or snap.mode,
            zoneLine = string.format("Zone: %s | Target: %s", shortZone, targetText),
            trace = "Trace: " .. TabCommand.resolveDecisionTrace(),
            goalLabel = goalLabel,
            progressPct = progressPct,
            etaText = etaText,
            rateText = rateText,
            gainsText = gainsText,
            sysText = sysText,
            isPaused = State.paused == true or State.updateGuardPaused == true,
        })
    end)
end

local function registerQuickCommands(hub, ctx)
    if type(hub.registerCommands) ~= "function" then
        return 0
    end
    local cmds = {
        { id = "mode_best_afk", title = "Mode: Best AFK Farm", subtitle = "Optimal endgame AFK farm, stealth, Death-Train & ROI", category = "Mode", keywords = "best afk farm preset optimal endgame", run = function() TabCommand.applyPreset(hub, ctx, "best_afk_farm") end },
        { id = "mode_quest", title = "Mode: Quest Pilot", subtitle = "Auto-route training to main quest priority", category = "Mode", keywords = "quest pilot auto train", run = function() TabCommand.applyPreset(hub, ctx, "quest_pilot") end },
        { id = "mode_blitz", title = "Mode: Shard Blitz", subtitle = "Sweep all safe mob zones with dumbbell", category = "Mode", keywords = "shard blitz mob combat", run = function() TabCommand.applyPreset(hub, ctx, "shard_blitz") end },
        { id = "mode_bt", title = "Mode: BT Death-Train", subtitle = "High-risk BT chain ladder training", category = "Mode", keywords = "bt death train body toughness", run = function() TabCommand.applyPreset(hub, ctx, "bt_death") end },
        { id = "mode_index", title = "Mode: Hunt Index", subtitle = "Auto-hunt lowest incomplete index set", category = "Mode", keywords = "hunt index collection", run = function() TabCommand.applyPreset(hub, ctx, "hunt_index") end },
        { id = "mode_xmas", title = "Mode: Christmas Event", subtitle = "Auto-farm Christmas Krampus event & armor", category = "Mode", keywords = "christmas xmas event krampus armor", run = function() TabCommand.applyPreset(hub, ctx, "christmas_event") end },
        { id = "mode_z10_sniper", title = "Mode: Zone 10 Sniper", subtitle = "Glass-cannon Zone 10 sky perch sniper", category = "Mode", keywords = "zone 10 z10 sniper overlord", run = function() TabCommand.applyPreset(hub, ctx, "zone10_sniper") end },
        { id = "mode_potato", title = "Mode: Potato Stealth", subtitle = "Extreme AFK, VFX nuke, invis & anti-rejoin", category = "Mode", keywords = "potato stealth afk low fps", run = function() TabCommand.applyPreset(hub, ctx, "potato_stealth") end },
        { id = "act_pause", title = "Pause / Resume All", subtitle = "Toggle automation loops", category = "Action", keywords = "pause resume stop start", run = function() togglePauseAll(hub) end },
        { id = "act_panic", title = "Panic SafeZone", subtitle = "Warp to SafeZone and pause all", category = "Action", keywords = "panic safezone flee evade", run = function() TrainService.panicSafeZone(); Config.set("pause_all", true); State.setPaused(true); local tog = hub.Toggles and hub.Toggles.pause_all; if tog and type(tog.SetValue) == "function" then pcall(tog.SetValue, tog, true) end end },
        { id = "act_hop", title = "Low-Pop Server Hop", subtitle = "Hop to a smaller public server", category = "Action", keywords = "server hop low pop", run = function() TrainService.triggerServerHop("Command Palette Hop") end },
        { id = "act_afk", title = "Toggle OLED AFK Screen", subtitle = "Show or hide ultra-low overhead overlay", category = "Action", keywords = "oled afk overlay 3d screen", run = function() if ctx.afkOverlay then ctx.afkOverlay:setVisible(not ctx.afkOverlay:isVisible()) end end },
        { id = "act_claim_main", title = "Claim Sath Main Quest", subtitle = "Attempt to claim main quest reward", category = "Action", keywords = "claim sath main quest", run = function() QuestService.claimMainNow(true) end },
        { id = "act_claim_dw", title = "Claim Daily & Weekly", subtitle = "Claim ready DLQ and WLQ rewards", category = "Action", keywords = "claim daily weekly quest dlq wlq", run = function() QuestService.claimDailyNow(); QuestService.claimWeeklyNow() end },
        { id = "act_equip_best", title = "Equip Best Gear", subtitle = "Auto-equip highest multiplier gear", category = "Action", keywords = "equip best gear wing armor", run = function() GearService.equipBestNow() end },
        { id = "act_purge_ram", title = "Purge Runtime RAM", subtitle = "Clean VFX/caches and report freed memory", category = "Action", keywords = "purge ram memory gc clean", run = function() local res = PerfService.purgeRuntimeGarbage(); hub:notify("Memory", string.format("Purged %d items (freed %.1f MB)", res.cleaned or 0, res.freedMb or 0), 3, "cpu") end },
        { id = "act_dump_diag", title = "Dump Diagnostics Snapshot", subtitle = "Write live SPTS diagnostics JSON to disk", category = "Action", keywords = "dump diagnostics snapshot json", run = function() Watcher.dumpNow(); hub:notify("Diagnostics", "Saved diagnostics snapshot", 2, "check") end },
        { id = "act_audit_probe", title = "Run Full Audit Probe", subtitle = "Read-only live audit probe (~3.5s)", category = "Action", keywords = "audit probe live diagnostics", run = function() if not okVerify or type(VerifyV135) ~= "table" then hub:notify("Audit Probe", "verify_v135 unavailable", 3, "alert-triangle"); return end; hub:notify("Full Audit Probe", "Running read-only live audit probe...", 3, "cpu"); task.spawn(function() local okCall, ok, summary = pcall(VerifyV135.runFullAuditProbe, { State = State, Registry = Registry, Config = Config, TrainService = TrainService, CombatService = CombatService, RepService = RepService, QuestService = QuestService, UpgradeService = UpgradeService, GearService = GearService, KillLogService = KillLogService, RadarService = RadarService, PerfService = PerfService }); if not okCall then hub:notify("Full Audit Probe", tostring(ok), 5, "alert-triangle") else hub:notify("Full Audit Probe", tostring(summary), 5, ok and "check" or "alert-triangle") end end) end },
        { id = "act_verify_v135", title = "Run Verify Suite", subtitle = "Non-destructive automated verification suite", category = "Action", keywords = "verify suite test check", run = function() if not okVerify or type(VerifyV135) ~= "table" then hub:notify("Verify Suite", "verify_v135 unavailable", 3, "alert-triangle"); return end; hub:notify("Verify Suite", "Running automated verification suite...", 3, "cpu"); task.spawn(function() local okCall, ok, summary = pcall(VerifyV135.run, { State = State, Registry = Registry, Config = Config, TrainService = TrainService, CombatService = CombatService, RepService = RepService, QuestService = QuestService, UpgradeService = UpgradeService, GearService = GearService, KillLogService = KillLogService, RadarService = RadarService, PerfService = PerfService, universalAlive = ctx.universalCtrl ~= nil, kpiGridReady = ctx.cmdKpiGrid ~= nil, getChromeDiagnostics = function() return hub:getChromeDiagnostics() end }); if not okCall then hub:notify("Verify Suite", tostring(ok), 5, "alert-triangle") else hub:notify("Verify Suite", tostring(summary), 5, ok and "check" or "alert-triangle") end end) end },
        { id = "act_selftest", title = "Run Live Self-Test", subtitle = "Execute Watcher diagnostics suite", category = "Action", keywords = "self test diagnostics debug", run = function() Watcher.runSelfTest({ State = State, Registry = Registry, Config = Config, TrainService = TrainService, CombatService = CombatService, RepService = RepService, QuestService = QuestService, UpgradeService = UpgradeService, GearService = GearService, KillLogService = KillLogService, RadarService = RadarService, PerfService = PerfService, getChromeDiagnostics = function() return hub:getChromeDiagnostics() end }) end },
        { id = "act_refresh", title = "Refresh Discovery", subtitle = "Re-scan live SPTS modules & Workspace", category = "Action", keywords = "refresh discovery rescan registry", run = function() Registry.refresh(); Movement.invalidateBoundsCache(); State.requestDataRefresh(); if type(ctx.dynamicRefreshers) == "table" then ctx.suppressDynamicCallback = true; for _, fn in ipairs(ctx.dynamicRefreshers) do pcall(fn) end; ctx.suppressDynamicCallback = false end end },
        { id = "tp_safe", title = "TP: SafeZone", subtitle = "Teleport inside SafeZone shield", category = "Teleport", keywords = "tp teleport safezone", run = function() Movement.tpToSafeZone() end },
        { id = "tp_sky", title = "TP: Sky Perch", subtitle = "In-bounds high-altitude evade perch", category = "Teleport", keywords = "tp teleport sky perch", run = function() Movement.tpToSkyPerch() end },
        { id = "tp_outside", title = "TP: Outside SafeZone", subtitle = "Step outside for Rank/Token ticks", category = "Teleport", keywords = "tp teleport outside safezone", run = function() Movement.tpToOutsideSafeZone() end },
        { id = "go_command", title = "Go: Command Tab", subtitle = "Switch to Command Flight Deck", category = "Navigate", keywords = "go tab command dashboard home", run = function() if ctx.commandTab then hub:selectTab(ctx.commandTab) end end },
        { id = "go_training", title = "Go: Training Tab", subtitle = "Switch to Training Flight Deck", category = "Navigate", keywords = "go tab training fs bt pp", run = function() if ctx.trainingTab then hub:selectTab(ctx.trainingTab) end end },
        { id = "go_combat", title = "Go: Combat Tab", subtitle = "Switch to Combat Tactical Deck", category = "Navigate", keywords = "go tab combat mob blitz pvp", run = function() if ctx.combatTab then hub:selectTab(ctx.combatTab) end end },
        { id = "go_survival", title = "Go: Survival Tab", subtitle = "Switch to Survival Defense Deck", category = "Navigate", keywords = "go tab survival dodge radar", run = function() if ctx.survivalTab then hub:selectTab(ctx.survivalTab) end end },
        { id = "go_progression", title = "Go: Progression Tab", subtitle = "Switch to Progression & Economy", category = "Navigate", keywords = "go tab progression quest upgrade pack", run = function() if ctx.progressionTab then hub:selectTab(ctx.progressionTab) end end },
        { id = "go_system", title = "Go: System Tab", subtitle = "Switch to System Health Console", category = "Navigate", keywords = "go tab system perf diag watchdog", run = function() if ctx.systemTab then hub:selectTab(ctx.systemTab) end end },
        { id = "act_toggle_radar", title = "Toggle 2D Tactical Radar", subtitle = "Show or hide floating spatial minimap", category = "Action", keywords = "radar minimap spatial toggle zone", run = function() local nextVal = not (Config.get("ui_tactical_radar") == true); Config.set("ui_tactical_radar", nextVal); local tog = hub.Toggles and hub.Toggles.ui_tactical_radar; if tog and type(tog.SetValue) == "function" then pcall(tog.SetValue, tog, nextVal) end; if ctx.tacticalRadar and type(ctx.tacticalRadar.setVisible) == "function" then ctx.tacticalRadar:setVisible(nextVal) end; hub:notify("Radar", nextVal and "2D Tactical Radar ON" or "2D Tactical Radar OFF", 2, "compass") end },
        { id = "act_toggle_ar", title = "Toggle 3D World AR Beacons", subtitle = "Show or hide floating 3D zone beacons", category = "Action", keywords = "ar beacons 3d world billboard toggle", run = function() local nextVal = not (Config.get("ui_ar_beacons") == true); Config.set("ui_ar_beacons", nextVal); local tog = hub.Toggles and hub.Toggles.ui_ar_beacons; if tog and type(tog.SetValue) == "function" then pcall(tog.SetValue, tog, nextVal) end; if ctx.tacticalRadar and type(ctx.tacticalRadar.setArEnabled) == "function" then ctx.tacticalRadar:setArEnabled(nextVal) end; hub:notify("AR Beacons", nextVal and "3D World AR Beacons ON" or "3D World AR Beacons OFF", 2, "compass") end },
        { id = "act_auto_best", title = "Auto Best Setting (Optimal)", subtitle = "Apply adaptive optimal profile with Dumbbell+Blitz sync", category = "Action", keywords = "auto best setting optimal optimizer phase 10", run = function() local res = AutoBest.apply(hub, ctx, "auto_optimal"); hub:notify("Auto Best", tostring(res.summary or "Applied"), 4, res.ok and "check" or "alert-triangle") end },
        { id = "act_auto_best_shards", title = "Auto Best: Max Shards", subtitle = "Focus on Shard Blitz + Dumbbell Sync without lag catch-up", category = "Action", keywords = "auto best max shards blitz", run = function() local res = AutoBest.apply(hub, ctx, "max_shards"); hub:notify("Auto Best", tostring(res.summary or "Applied"), 4, res.ok and "check" or "alert-triangle") end },
        { id = "act_auto_best_2x", title = "Auto Best: Pure 2x Grind", subtitle = "Enable Weekend/XMAS x2 stat pivot and pause Blitz", category = "Action", keywords = "auto best pure 2x grind xmas weekend", run = function() local res = AutoBest.apply(hub, ctx, "pure_2x_grind"); hub:notify("Auto Best", tostring(res.summary or "Applied"), 4, res.ok and "check" or "alert-triangle") end },
        { id = "act_auto_best_stealth", title = "Auto Best: Ultra Stealth", subtitle = "Ghost-Step travel, Extreme AFK, and strict stealth", category = "Action", keywords = "auto best ultra stealth ghost afk", run = function() local res = AutoBest.apply(hub, ctx, "ultra_stealth"); hub:notify("Auto Best", tostring(res.summary or "Applied"), 4, res.ok and "check" or "alert-triangle") end },
        { id = "act_oracle_best", title = "Execute Top Oracle Recommendation", subtitle = "Run highest-leverage Strategy Oracle move", category = "Action", keywords = "oracle best recommend execute strategy", run = function() local recs = Oracle.getRecommendations(TabCommand.getLiveGoalSnapshot(), ctx); if type(recs) == "table" and recs[1] then local okExec, msg = Oracle.execute(recs[1], hub, ctx); hub:notify("Oracle", tostring(msg or (okExec and "Executed" or "Skipped")), 3, okExec and "check" or "alert-triangle") else hub:notify("Oracle", "No actionable recommendation right now", 2, "info") end end },
    }
    pcall(function()
        local snap = Registry.getLiveEventsSnapshot()
        for _, npc in ipairs(type(snap) == "table" and snap.npcs or {}) do
            if type(npc) == "table" and type(npc.key) == "string" and #npc.key > 0 then
                local npcKey = npc.key
                local npcName = tostring(npc.name or npcKey)
                table.insert(cmds, {
                    id = "tp_event_" .. string.lower(npcKey),
                    title = "TP: " .. npcName,
                    subtitle = "Warp to " .. npcName .. " (" .. tostring(npc.kind or "Event NPC") .. ")",
                    category = "Teleport",
                    keywords = "tp teleport event npc " .. string.lower(npcName) .. " " .. string.lower(npcKey),
                    run = function()
                        QuestService.tpToSpecialNpc(npcKey)
                    end,
                })
            end
        end
    end)
    pcall(function()
        for _, statKey in ipairs({ "FS", "BT", "PP" }) do
            local sKey = statKey
            table.insert(cmds, {
                id = "tp_top_" .. string.lower(sKey),
                title = "TP: Top " .. sKey .. " Area",
                subtitle = "Warp to highest unlocked " .. sKey .. " training zone",
                category = "Teleport",
                keywords = "tp teleport top " .. string.lower(sKey) .. " area train",
                run = function()
                    local bestArea = nil
                    for _, area in ipairs(Registry.getTrainingAreas(sKey)) do
                        if area.part and Registry.canUseTrainingArea(area, sKey) then
                            bestArea = area
                        end
                    end
                    if bestArea then
                        local cf, useSky = Registry.computeSafeStandCFrame(bestArea.part, sKey)
                        if cf then
                            Movement.tpTo(cf, { skyPlatform = useSky })
                        end
                    else
                        hub:notify("Teleport", "No unlocked " .. sKey .. " area found", 3, "alert-triangle")
                    end
                end,
            })
        end
    end)
    hub:registerCommands(cmds)
    return #cmds
end

-- --- Service & Universal Wiring ---
local function bindServices(hub)
    local function notifyFn(title, text, dur, icon)
        hub:notify(title, text, dur, icon)
    end
    TrainService.setNotifier(notifyFn)
    PerfService.setNotifier(notifyFn)
    CombatService.setNotifier(notifyFn)

    local function makeToggleSync()
        return function(key, val)
            local tog = hub.Toggles and hub.Toggles[key]
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, val == true)
            end
            if key == "tr_enabled" and hub.Toggles and hub.Toggles.dash_tr_enabled and type(hub.Toggles.dash_tr_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_tr_enabled.SetValue, hub.Toggles.dash_tr_enabled, val == true)
            elseif key == "cb_enabled" and hub.Toggles and hub.Toggles.dash_cb_enabled and type(hub.Toggles.dash_cb_enabled.SetValue) == "function" then
                pcall(hub.Toggles.dash_cb_enabled.SetValue, hub.Toggles.dash_cb_enabled, val == true)
            end
        end
    end
    PerfService.setToggleSync(makeToggleSync())
    CombatService.setToggleSync(makeToggleSync())
    TrainService.setToggleSync(makeToggleSync())

    Watcher.setPerfMetaProvider(function()
        return {
            uiVisible = type(hub.isVisible) == "function" and hub:isVisible() or false,
            uiRefresh = UI.getRefreshHealth(),
            universalAlive = UI.universalCtrl ~= nil,
            perf = PerfService.getStats(),
        }
    end)
end

local function attachUniversalTab(hub, ctx)
    local okUniv, univCtrl = pcall(function()
        return UniversalTab.attach(hub, {
            dumper = UniversalDumper,
            buildInfo = (okBi and type(BuildInfo) == "table") and BuildInfo or nil,
            onTiming = Watcher.recordTiming,
            compactForGameHub = true,
            skipTimerResetPulse = true,
            getFps = function()
                local perf = Watcher.getPerfSnapshot()
                return tonumber(perf and perf.fps) or 0
            end,
            getDeltaKeyStatus = function(force)
                return State.getDeltaKeyStatus(force == true)
            end,
            onResetDeltaKey = function()
                return State.resetDeltaKeyTimer(86400, "manual_reset")
            end,
            onSyncDeltaKey = function()
                return State.getDeltaKeyStatus(true)
            end,
            onUpdateDetected = function(ev)
                if type(ev) == "table" and ev.autoPause == false then
                    Watcher.recordAction(
                        "UPDATE_GUARD",
                        string.format(
                            "PlaceVersion changed v%s -> v%s, automation continued (Auto-Pause off)",
                            tostring(ev.prevVersion or "?"),
                            tostring(ev.newVersion or "?")
                        )
                    )
                    hub:notify(
                        "Update Guard",
                        string.format(
                            "Game updated v%s -> v%s. Auto-dump running (if enabled), training continuing.",
                            tostring(ev.prevVersion or "?"),
                            tostring(ev.newVersion or "?")
                        ),
                        8,
                        "alert-triangle"
                    )
                    return
                end
                State.setUpdateGuardPaused(true, ev)
                Watcher.recordAction(
                    "UPDATE_GUARD",
                    string.format("PlaceVersion changed v%s -> v%s", tostring(ev and ev.prevVersion or "?"), tostring(ev and ev.newVersion or "?"))
                )
                hub:notify(
                    "UPDATE GUARD",
                    string.format(
                        "Game updated v%s -> v%s! Farm paused & auto-dumping...",
                        tostring(ev and ev.prevVersion or "?"),
                        tostring(ev and ev.newVersion or "?")
                    ),
                    10,
                    "alert-triangle"
                )
            end,
            onOverrideUpdatePause = function()
                State.setUpdateGuardPaused(false, nil)
                State.setPaused(Config.get("pause_all") == true)
                Watcher.recordAction("UPDATE_GUARD_OVERRIDE", "User overrode Update Guard pause")
                hub:notify("Update Guard", "Update Guard pause overridden.", 4, "play")
            end,
            getAfkText = function()
                local s = State.getAllStats()
                return string.format("GENESIS SPTS AFK\nTP: %s | Tokens: %s | Shards: %s", State.formatNumber(s.TP), State.formatNumber(s.Tokens), State.formatNumber(s.Shards))
            end,
        })
    end)
    if okUniv then
        UI.universalCtrl = univCtrl
        if type(ctx) == "table" then
            ctx.universalCtrl = univCtrl
        end
        PerfService.setUniversalController(univCtrl)
        if univCtrl and type(univCtrl.setAutoRejoin) == "function" then
            pcall(univCtrl.setAutoRejoin, Config.get("surv_auto_rejoin") == true)
        end
    else
        Watcher.recordAction("UI_ERR", "UniversalTab: " .. tostring(univCtrl))
        Watcher.recordRuntimeError("universal_tab", univCtrl)
        pcall(hub.notify, hub, "Universal Tab Error", tostring(univCtrl), 6, "alert-triangle")
    end
end

local function syncUiToConfig(hub, ctx, cfgTable)
    if not hub or type(cfgTable) ~= "table" then
        return
    end
    local prevSup = ctx and ctx.suppressDynamicCallback
    if ctx then
        ctx.suppressDynamicCallback = true
    end
    local okSync, syncErr = pcall(function()
        for k, v in pairs(cfgTable) do
            if type(v) == "boolean" then
                local tog = hub.Toggles and hub.Toggles[k]
                if tog and type(tog.SetValue) == "function" then
                    pcall(tog.SetValue, tog, v)
                end
            elseif k == "up_multi_stats" or k == "cb_manual_skills" then
                local opt = hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    pcall(opt.SetValue, opt, Theme.cleanMultiMap(v))
                end
            elseif k == "tr_manual_zone_fs" or k == "tr_manual_zone_bt" or k == "tr_manual_zone_pp" then
                local opt = hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    local str = tostring(v or "")
                    pcall(opt.SetValue, opt, (#str > 0) and str or "(Auto)")
                end
            elseif type(v) == "number" or type(v) == "string" then
                local opt = hub.Options and hub.Options[k]
                if opt and type(opt.SetValue) == "function" then
                    if opt.Type == "Input" then
                        pcall(opt.SetValue, opt, tostring(v))
                    else
                        pcall(opt.SetValue, opt, v)
                    end
                end
            end
        end
        if hub.Options then
            local ddSpecs = {
                { id = "cb_manual_zone_dd", opts = ctx and ctx.combatZoneOpts, val = cfgTable.cb_manual_zone, pat = "Zone (%d+)" },
                { id = "tr_manual_weight_dd", opts = ctx and ctx.legWeightOpts, val = cfgTable.tr_manual_weight, pat = "^(%d+)" },
                { id = "tr_manual_db_dd", opts = ctx and ctx.dumbbellOpts, val = cfgTable.tr_manual_dumbbell, pat = "^(%d+)" },
                { id = "tr_manual_chain_dd", opts = ctx and ctx.chainOpts, val = cfgTable.tr_manual_chain, pat = "^(%d+)" },
                { id = "pack_select_dd", opts = ctx and ctx.packOpts, val = cfgTable.pack_id, pat = "^#(%d+)" },
            }
            for _, spec in ipairs(ddSpecs) do
                local dd = hub.Options[spec.id]
                local matched = Theme.findOptionByPattern(spec.opts, spec.val, spec.pat)
                if dd and matched and type(dd.SetValue) == "function" then
                    pcall(dd.SetValue, dd, matched)
                end
            end
            local rollDd = hub.Options.pack_roll_count_dd
            if rollDd and type(rollDd.SetValue) == "function" then
                pcall(rollDd.SetValue, rollDd, tostring(cfgTable.pack_roll_count or 1))
            end
            local idxDd = hub.Options.cb_hunt_index_target
            if idxDd and type(idxDd.SetValue) == "function" then
                local savedIdx = tostring(cfgTable.cb_hunt_index_target or "Auto Lowest")
                local zoneNum = tonumber(string.match(savedIdx, "Zone (%d+)"))
                local targetOpt = zoneNum and Theme.findOptionByPattern(ctx and ctx.huntIndexTargetOpts, zoneNum, "Zone (%d+)") or "Auto Lowest"
                pcall(idxDd.SetValue, idxDd, targetOpt)
            end
        end
        if hub.Toggles then
            local dashTr = hub.Toggles.dash_tr_enabled
            if dashTr and type(dashTr.SetValue) == "function" then
                pcall(dashTr.SetValue, dashTr, cfgTable.tr_enabled == true)
            end
            local dashCb = hub.Toggles.dash_cb_enabled
            if dashCb and type(dashCb.SetValue) == "function" then
                pcall(dashCb.SetValue, dashCb, cfgTable.cb_enabled == true)
            end
        end
        if cfgTable.perf_3d_disabled == false and ctx and ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
            pcall(ctx.afkOverlay.setVisible, ctx.afkOverlay, false)
        end
        if UI.universalCtrl and type(UI.universalCtrl.setAutoRejoin) == "function" then
            pcall(UI.universalCtrl.setAutoRejoin, cfgTable.surv_auto_rejoin == true)
        end
    end)
    if ctx then
        ctx.suppressDynamicCallback = prevSup == true
    end
    if not okSync then
        Watcher.recordRuntimeError("syncUiToConfig", syncErr)
    end
end

local function attachSettingsTab(hub, ctx, onUnload)
    local saveIgnoreIndexes = {}
    local seenIgnore = {}
    local function addIgnore(idx)
        if type(idx) == "string" and #idx > 0 and not seenIgnore[idx] then
            seenIgnore[idx] = true
            table.insert(saveIgnoreIndexes, idx)
        end
    end
    for k in pairs(Config.getAll()) do
        addIgnore(k)
    end
    for _, proxyKey in ipairs({
        "dash_tr_enabled",
        "dash_cb_enabled",
        "cb_manual_zone_dd",
        "tr_manual_weight_dd",
        "tr_manual_db_dd",
        "tr_manual_chain_dd",
        "pack_select_dd",
        "pack_roll_count_dd",
        "radar_player_dd",
        "quick_tp_dd",
        "event_npc_dd",
        "shop_item_dd",
        "gear_skin_select_dd",
        "special_skill_mode_dd",
        "u_wp_name",
        "u_wp_select",
        "u_job_id",
        "u_remote_spy",
        "u_panic_hide",
        "radar_spectate",
        "u_update_guard_enabled",
        "u_update_guard_autodump",
        "u_update_guard_autopause",
        "u_fps_cap_slider",
        "u_hide_players",
        "up_show_prio_ui",
        "gear_show_skins_ui",
        "event_show_xmas_shop",
        "surv_show_boot_ui",
    }) do
        addIgnore(proxyKey)
    end

    local function enforceSptsAuthority()
        if UI.universalCtrl and type(UI.universalCtrl.setAutoRejoin) == "function" then
            pcall(UI.universalCtrl.setAutoRejoin, Config.get("surv_auto_rejoin") == true)
        end
        if UI.universalCtrl and type(UI.universalCtrl.setHidePlayers) == "function" then
            pcall(UI.universalCtrl.setHidePlayers, Config.get("perf_extreme_afk") == true)
        end
        local pStats = (type(PerfService.getStats) == "function") and PerfService.getStats() or nil
        if Config.get("perf_3d_disabled") ~= true
            and (type(pStats) == "table" and (pStats.renderDisabled == true or pStats.fpsCapManagedBy3d == true))
            and UI.universalCtrl
            and type(UI.universalCtrl.setFpsCap) == "function"
        then
            local meta = type(UI.universalCtrl.getPerfMeta) == "function" and UI.universalCtrl.getPerfMeta() or nil
            local targetCap = (type(meta) == "table" and meta.fpsCap ~= nil and tostring(meta.fpsCap) ~= "15") and tostring(meta.fpsCap) or "60"
            pcall(UI.universalCtrl.setFpsCap, targetCap)
            if type(setfpscap) == "function" then
                local capNum = (targetCap == "Unlimited") and 0 or (tonumber(targetCap) or 60)
                pcall(setfpscap, capNum <= 0 and 0 or capNum)
            end
        end
        PerfService.setUniversalController(UI.universalCtrl)
    end

    local settingsTab = hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "SPTS",
        disableSaveManager = false,
        loadAutoload = false,
        saveIgnoreIndexes = saveIgnoreIndexes,
        onAfterConfigLoad = enforceSptsAuthority,
        description = "Themes, SPTS Auto-Save Config, Keybinds & Server",
        onUnload = onUnload,
        onBeforeTeleport = function()
            Config.flushIfDirty(true)
        end,
    })

    if settingsTab and settingsTab._menuGroup then
        pcall(function()
            settingsTab._menuGroup:AddToggle("ui_keybind_menu", {
                Text = "Show Keybind Menu",
                Default = false,
                Tooltip = "Display clickable floating keybind list",
                Callback = function(val)
                    hub:setKeybindMenuVisible(val == true)
                end,
            })
        end)
    end

    if settingsTab then
        local cfgBox = hub:addLeftGroupbox(settingsTab, "SPTS Config (Auto-Save)", "save")
        if cfgBox then
            cfgBox:AddLabel({
                Text = "Gameplay settings auto-save to spts.json. Use Configuration (SaveManager) for Universal, Keybind & UI profiles.",
                DoesWrap = true,
            })
            Theme.addToggle(cfgBox, "perf_auto_save", "Auto-Save spts.json", "Automatically save GenesisHub/settings/spts.json on changes")
            hub:addPairedButtons(cfgBox, {
                Text = "Save Now",
                Tooltip = "Write current SPTS settings to GenesisHub/settings/spts.json",
                Func = function()
                    local ok = Config.save()
                    hub:notify("SPTS Config", ok and "Saved spts.json" or "Save failed", 2, ok and "check" or "alert-triangle")
                end,
            }, {
                Text = "Reset Defaults",
                Tooltip = "Reset all SPTS gameplay settings to default values",
                Risky = true,
                Func = function()
                    hub:confirmAction(
                        "Reset SPTS Config",
                        "Reset all SPTS gameplay settings to defaults?",
                        function()
                            Config.reset()
                            local defaults = Config.getAll()
                            syncUiToConfig(hub, ctx, defaults)
                            if ctx and ctx.cmdPresetGrid and type(ctx.cmdPresetGrid.setActive) == "function" then
                                pcall(ctx.cmdPresetGrid.setActive, ctx.cmdPresetGrid, nil)
                            end
                            State.setPaused(State.updateGuardPaused == true)
                            hub:notify("SPTS Config", "Reset to defaults & synced UI live", 3, "refresh-cw")
                        end,
                        "alert-triangle"
                    )
                end,
            })
        end
    end

    if type(hub.loadAutoloadConfig) == "function" then
        hub:loadAutoloadConfig()
    elseif hub.SaveManager and type(hub.SaveManager.LoadAutoloadConfig) == "function" then
        pcall(hub.SaveManager.LoadAutoloadConfig, hub.SaveManager)
        enforceSptsAuthority()
    else
        enforceSptsAuthority()
    end
end

-- --- Active-Tab-Gated Refresh Loop ---
local function syncCoreToggles(hub)
    if not hub or not hub.Toggles then
        return
    end
    for _, syncKey in ipairs({ "pause_all", "cb_hunt_index_enabled", "cb_enabled", "tr_enabled" }) do
        local tog = hub.Toggles[syncKey]
        local cfgVal = Config.get(syncKey) == true
        if tog and tog.Value ~= cfgVal and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, cfgVal)
        end
    end
    for _, pair in ipairs({
        { cfg = "tr_enabled", id = "dash_tr_enabled" },
        { cfg = "cb_enabled", id = "dash_cb_enabled" },
    }) do
        local tog = hub.Toggles[pair.id]
        local cfgVal = Config.get(pair.cfg) == true
        if tog and tog.Value ~= cfgVal and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, cfgVal)
        end
    end
end

local function resolveTabObject(ctx, tabName)
    if tabName == "Command" then
        return ctx.commandTab
    elseif tabName == "Training" then
        return ctx.trainingTab
    elseif tabName == "Combat" then
        return ctx.combatTab
    elseif tabName == "Survival" then
        return ctx.survivalTab
    elseif tabName == "Progression" then
        return ctx.progressionTab
    elseif tabName == "System" then
        return ctx.systemTab
    end
    return nil
end

local function resolveActiveBannerState(sharedSnap)
    local b = Telemetry.resolveAlertBanner(sharedSnap)
    return b.visible == true, tostring(b.title or ""), tostring(b.text or "")
end

local function syncActiveTabBanner(ctx, activeTab, sharedSnap)
    local hub = ctx.hub
    if not hub or type(hub.setTabBanner) ~= "function" then
        return
    end
    local tabObj = resolveTabObject(ctx, activeTab)
    if not tabObj then
        return
    end
    if type(ctx.lastBannerSigByTab) ~= "table" then
        ctx.lastBannerSigByTab = {}
    end
    local vis, title, text = resolveActiveBannerState(sharedSnap)
    local sig = (vis and "1" or "0") .. "|" .. tostring(title) .. "|" .. tostring(text)
    if ctx.lastBannerSigByTab[activeTab] == sig then
        return
    end
    ctx.lastBannerSigByTab[activeTab] = sig
    pcall(hub.setTabBanner, hub, tabObj, vis, title, text)
end

local function refreshActiveTab(ctx, lastRefreshAt, sharedSnap)
    local hub = ctx.hub
    if not hub or type(hub.isVisible) ~= "function" or not hub:isVisible() then
        return
    end
    local activeTab = (type(hub.getActiveTabName) == "function" and hub:getActiveTabName()) or "Command"
    local now = os.clock()
    local refresher = TAB_REFRESHERS[activeTab]
    if type(refresher) == "function" then
        pcall(refresher, ctx, now, lastRefreshAt, sharedSnap)
    end
    syncActiveTabBanner(ctx, activeTab, sharedSnap)
    syncCoreToggles(hub)
end

local function startLiveRefreshLoop(ctx)
    local lastRefreshAt = {}
    UI.refreshStats = {
        count = 0,
        lastAt = 0,
        lastErr = nil,
    }
    if ctx.hub and type(ctx.hub.onTabChanged) == "function" then
        UI.tabChangedUnsub = ctx.hub:onTabChanged(function()
            lastRefreshAt = {}
            local mainVisible = ctx.hub and type(ctx.hub.isVisible) == "function" and ctx.hub:isVisible() == true
            local activeTab = (mainVisible and type(ctx.hub.getActiveTabName) == "function" and ctx.hub:getActiveTabName()) or ""
            KillLogService.setUiActive(mainVisible and activeTab == "Survival")
            pcall(refreshActiveTab, ctx, lastRefreshAt, nil)
        end)
    end
    UI.refreshThread = task.spawn(function()
        local lastAfkAt = 0
        local lastMiniHudAt = 0
        local lastMainLoopAt = 0
        local lastRadarAt = 0
        while UI.running and State.running do
            local okTick, tickErr = xpcall(function()
                local t0 = os.clock()
                local radarActive = ctx.tacticalRadar ~= nil
                    and (Config.get("ui_tactical_radar") == true or Config.get("ui_ar_beacons") == true)
                    and Config.get("perf_3d_disabled") ~= true
                    and Config.get("perf_extreme_afk") ~= true
                local mainVisible = ctx.hub and type(ctx.hub.isVisible) == "function" and ctx.hub:isVisible() == true
                local radarCadence = mainVisible and 0.5 or 0.6
                if ctx.tacticalRadar and (t0 - lastRadarAt) >= radarCadence then
                    lastRadarAt = t0
                    if radarActive then
                        pcall(ctx.tacticalRadar.update, ctx.tacticalRadar)
                    elseif ctx.tacticalRadar.screenGui and ctx.tacticalRadar.screenGui.Enabled then
                        pcall(ctx.tacticalRadar.update, ctx.tacticalRadar)
                    end
                end
                if (t0 - lastMainLoopAt) < 1.0 then
                    return
                end
                lastMainLoopAt = t0
                if ctx.hub and type(ctx.hub.ensureIdentity) == "function" then
                    ctx.hub:ensureIdentity()
                end
                local activeTab = (mainVisible and type(ctx.hub.getActiveTabName) == "function" and ctx.hub:getActiveTabName()) or ""
                KillLogService.setUiActive(mainVisible and activeTab == "Survival")
                local miniVisible = ctx.miniHudPill ~= nil and Config.get("ui_mini_hud") == true
                local afkVisible = ctx.afkOverlay and type(ctx.afkOverlay.isVisible) == "function" and ctx.afkOverlay:isVisible() == true
                local anyFloatVisible = (Config.get("ui_mini_hud") == true)
                    or (Config.get("ui_tactical_radar") == true)
                    or (Config.get("ui_ar_beacons") == true)
                    or (Config.get("perf_extreme_afk") == true)
                    or (afkVisible == true)
                if not mainVisible and not anyFloatVisible then
                    return
                end
                if mainVisible or miniVisible or afkVisible then
                    if not mainVisible then
                        if afkVisible and (t0 - lastAfkAt) >= 2.0 then
                            lastAfkAt = t0
                            local perf = Watcher.getPerfSnapshot()
                            local okSnap, liveSnap = pcall(TabCommand.getLiveGoalSnapshot, { compact = true })
                            local sharedSnap = okSnap and liveSnap or nil
                            updateAfkOverlay(ctx, perf, sharedSnap)
                            if miniVisible and (t0 - lastMiniHudAt) >= 2.0 then
                                lastMiniHudAt = t0
                                updateMiniHud(ctx, perf, sharedSnap)
                            end
                            Watcher.recordTiming("ui_refresh", os.clock() - t0)
                        elseif miniVisible and (t0 - lastMiniHudAt) >= 2.0 then
                            lastMiniHudAt = t0
                            local perf = Watcher.getPerfSnapshot()
                            local okSnap, liveSnap = pcall(TabCommand.getLiveGoalSnapshot, { compact = true })
                            local sharedSnap = okSnap and liveSnap or nil
                            updateMiniHud(ctx, perf, sharedSnap)
                            Watcher.recordTiming("ui_refresh", os.clock() - t0)
                        end
                        return
                    end
                    local perf = Watcher.getPerfSnapshot()
                    local okSnap, liveSnap = pcall(TabCommand.getLiveGoalSnapshot)
                    local sharedSnap = okSnap and liveSnap or nil
                    if miniVisible then
                        lastMiniHudAt = t0
                        updateMiniHud(ctx, perf, sharedSnap)
                    end
                    refreshActiveTab(ctx, lastRefreshAt, sharedSnap)
                    if afkVisible and (t0 - lastAfkAt) >= 2.0 then
                        lastAfkAt = t0
                        updateAfkOverlay(ctx, perf, sharedSnap)
                    end
                    Watcher.recordTiming("ui_refresh", os.clock() - t0)
                end
            end, function(err)
                return tostring(err)
            end)
            if okTick then
                UI.refreshStats.count = (UI.refreshStats.count or 0) + 1
                UI.refreshStats.lastAt = os.clock()
            else
                UI.refreshStats.lastErr = tostring(tickErr)
                Watcher.recordRuntimeError("ui_refresh", tickErr)
            end
            task.wait(0.5)
        end
    end)
end

local function schedulePostBootDynamicRefresh(hub, ctx)
    UI.postBootThread = task.spawn(function()
        local deadline = os.clock() + 15.0
        while UI.running and State.running and not State.isSaveLoaded() and os.clock() < deadline do
            task.wait(0.5)
        end
        task.wait(2.5)
        if not UI.running or not State.running then
            return
        end
        local needsRefresh = (#(ctx.combatZoneOpts or {}) <= 1)
            or (#(ctx.packOpts or {}) <= 1)
            or (#(ctx.legWeightOpts or {}) <= 1)
            or (#(ctx.dumbbellOpts or {}) <= 1)
            or (#(ctx.chainOpts or {}) <= 1)
            or (type(ctx.eventNpcOpts) == "table" and ctx.eventNpcOpts[1] == "(No Live Event NPCs)")
            or (type(ctx.shopOpts) == "table" and ctx.shopOpts[1] == "(No Shop Items Loaded)")
        if needsRefresh then
            Registry.refresh()
            Movement.invalidateBoundsCache()
            if type(ctx.dynamicRefreshers) == "table" then
                ctx.suppressDynamicCallback = true
                for _, fn in ipairs(ctx.dynamicRefreshers) do
                    pcall(fn)
                end
                ctx.suppressDynamicCallback = false
            end
            registerQuickCommands(hub, ctx)
        end
    end)
end

-- --- Lifecycle ---
function UI.init(onUnload)
    local hub = UIHub.create({
        title = "GENESIS",
        footer = "SPTS - Genesis Hub",
        folder = "GenesisHub",
        subFolder = "SPTS",
        onUnload = onUnload,
        onBeforeTeleport = function()
            Config.flushIfDirty(true)
        end,
    })
    UI.hub = hub
    bindServices(hub)

    if hub.isFallback then
        if UniversalDumper and type(UniversalDumper.checkAndGuardUpdate) == "function" then
            pcall(function()
                UniversalDumper.checkAndGuardUpdate({
                    autoPause = true,
                    onUpdateDetected = function(ev)
                        State.setUpdateGuardPaused(true, ev)
                        Watcher.recordAction("UPDATE_GUARD", string.format("Fallback Update Guard v%s -> v%s", tostring(ev and ev.prevVersion or "?"), tostring(ev and ev.newVersion or "?")))
                    end,
                })
            end)
        end
        hub:notify("GENESIS", "Obsidian unavailable, running headless", 4)
        return
    end

    UI.running = true
    local splash = UIHub.createLoading(hub, {
        Title = "GENESIS SPTS",
        Icon = "zap",
        TotalSteps = 5,
    })

    local lastTexts = {}
    local ctx = {
        hub = hub,
        lastBtnTexts = {},
        dynamicRefreshers = {},
        afkOverlay = setupAfkOverlay(hub),
        setLabelIfChanged = function(key, lbl, txt)
            if not lbl or type(lbl.SetText) ~= "function" or lastTexts[key] == txt then
                return
            end
            lastTexts[key] = txt
            pcall(lbl.SetText, lbl, txt)
        end,
    }
    ctx.miniHudPill = setupMiniHud(hub, ctx)
    ctx.tacticalRadar = TacticalRadar.create(hub, { ctx = ctx })
    if ctx.tacticalRadar and type(hub._floats) == "table" then
        table.insert(hub._floats, ctx.tacticalRadar)
    end
    UI.ctx = ctx

    local function safeBuildTab(tabName, fn)
        if type(hub.ensureIdentity) == "function" then
            hub:ensureIdentity()
        end
        local okTab, tabErr = pcall(fn, ctx)
        if not okTab then
            Watcher.recordAction("UI_ERR", tostring(tabName) .. ": " .. tostring(tabErr))
            pcall(hub.notify, hub, "UI Error", tostring(tabName) .. ": " .. tostring(tabErr), 6, "alert-triangle")
        end
    end

    local okTabs, tabsErr = pcall(function()
        splash:setStep(1, "Building Command & Training...")
        safeBuildTab("Command", TabCommand.build)
        safeBuildTab("Training", TabTraining.build)

        splash:setStep(2, "Building Combat & Survival...")
        safeBuildTab("Combat", TabCombat.build)
        safeBuildTab("Survival", TabSurvival.build)

        splash:setStep(3, "Building Progression & System...")
        safeBuildTab("Progression", TabProgression.build)
        safeBuildTab("System", TabSystem.build)

        splash:setStep(4, "Loading Universal Core...")
        attachUniversalTab(hub, ctx)

        splash:setStep(5, "Attaching Settings & SPTS Config...")
        attachSettingsTab(hub, ctx, onUnload)
    end)
    splash:finish()
    if not okTabs then
        Watcher.recordAction("UI_ERR", "UI.init: " .. tostring(tabsErr))
    end

    registerQuickCommands(hub, ctx)
    hub:selectTab(ctx.commandTab)
    startLiveRefreshLoop(ctx)
    schedulePostBootDynamicRefresh(hub, ctx)
end

function UI.destroy()
    UI.running = false
    KillLogService.setUiActive(false)
    if UI.refreshThread then
        pcall(task.cancel, UI.refreshThread)
        UI.refreshThread = nil
    end
    if UI.postBootThread then
        pcall(task.cancel, UI.postBootThread)
        UI.postBootThread = nil
    end
    if UI.ctx and UI.ctx.tacticalRadar and type(UI.ctx.tacticalRadar.destroy) == "function" then
        pcall(function()
            UI.ctx.tacticalRadar:destroy()
        end)
        UI.ctx.tacticalRadar = nil
    end
    if UI.ctx and type(UI.ctx.radarConns) == "table" then
        for _, c in ipairs(UI.ctx.radarConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        UI.ctx.radarConns = nil
    end
    UI.ctx = nil
    if type(UI.tabChangedUnsub) == "function" then
        pcall(UI.tabChangedUnsub)
    end
    UI.tabChangedUnsub = nil
    TrainService.setNotifier(nil)
    PerfService.setNotifier(nil)
    CombatService.setNotifier(nil)
    PerfService.setUniversalController(nil)
    PerfService.setToggleSync(nil)
    CombatService.setToggleSync(nil)
    TrainService.setToggleSync(nil)
    if UI.universalCtrl and type(UI.universalCtrl.destroy) == "function" then
        pcall(function()
            UI.universalCtrl:destroy()
        end)
    end
    UI.universalCtrl = nil
    if UI.hub and type(UI.hub.destroy) == "function" then
        pcall(function()
            UI.hub:destroy()
        end)
    end
    UI.hub = nil
end

return UI
