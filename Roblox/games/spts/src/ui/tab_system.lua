-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local KillLogService = require("services/killlog_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local RadarService = require("services/radar_service")
local RepService = require("services/rep_service")
local TrainService = require("services/train_service")
local UpgradeService = require("services/upgrade_service")
local VerifyV135 = require("verify_v135")
local Theme = require("ui/theme")
local Telemetry = require("ui/telemetry")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Module ---
local TabSystem = {}

local function getBuildVersion()
    return (okBi and type(BuildInfo) == "table" and type(BuildInfo.version) == "string" and BuildInfo.version) or "v10.0.0"
end

function TabSystem.formatHealthRichText()
    local h = Watcher.getRateHealth() or {}
    local dk = type(h.dualKills) == "table" and h.dualKills or {}
    local errTotal, errBuckets = Watcher.getRuntimeErrorTotal()
    local perfStats = PerfService.getStats() or {}
    local status = tostring(h.status or "OK")
    local col = (status == "STALLED") and "#F87171" or ((status == "DEGRADED") and "#F5B82E" or "#34D399")
    local rejoinHookTxt = (State.rejoinHookActive == true) and "Active" or "Fallback"
    local strictTxt = (Config.get("surv_strict_stealth") == true) and "ON" or "OFF"
    return string.format(
        '<font color="%s"><b>Watchdog: %s</b></font> | %s %.1f%% (%ds)\nKills: %s/s of %s/s peak (%.1f%%, %ds)\nReason: %s\nDrop %d%% / Min %ds | Runtime Errors: %d (%d buckets) | VFX Nuked: %d\nRejoin Hook: %s | Strict Stealth: %s',
        col,
        Theme.escapeRichText(status),
        Theme.escapeRichText(tostring(h.stat or "-")),
        tonumber(h.ratioPct) or 0,
        tonumber(h.stalledSec) or 0,
        State.formatNumber(tonumber(dk.currentRatePerSec) or 0),
        State.formatNumber(tonumber(dk.peakRatePerSec) or 0),
        tonumber(dk.ratioPct) or 0,
        tonumber(dk.stalledSec) or 0,
        Theme.escapeRichText(tostring(h.reason or "Healthy")),
        tonumber(Config.get("wh_stall_drop_pct")) or 60,
        tonumber(Config.get("wh_stall_min_sec")) or 300,
        tonumber(errTotal) or 0,
        tonumber(errBuckets) or 0,
        tonumber(perfStats.nukedCount) or 0,
        rejoinHookTxt,
        strictTxt
    )
end

-- --- Formatters ---
function TabSystem.formatSystemRichText()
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

-- --- Console Helpers ---
local function updateWatchdogCard(ctx)
    if not ctx or not ctx.sysWatchdogCard then
        return
    end
    local h = Watcher.getRateHealth() or {}
    local errTotal, errBuckets = Watcher.getRuntimeErrorTotal()
    local status = tostring(h.status or "OK")
    local stState, accent = "active", "active"
    if status == "STALLED" then
        stState, accent = "danger", "danger"
    elseif status == "DEGRADED" then
        stState, accent = "gold", "gold"
    end
    local metrics = string.format(
        "Stat: %s %.1f%% (%ds) | Errors: %d (%d bkt)\nReason: %s",
        Theme.escapeRichText(tostring(h.stat or "-")),
        tonumber(h.ratioPct) or 0,
        tonumber(h.stalledSec) or 0,
        tonumber(errTotal) or 0,
        tonumber(errBuckets) or 0,
        Theme.escapeRichText(tostring(h.reason or "Healthy"))
    )
    pcall(function()
        ctx.sysWatchdogCard:setTitle("Watchdog Monitor")
        ctx.sysWatchdogCard:setStatus(status, stState)
        ctx.sysWatchdogCard:setAccent(accent)
        ctx.sysWatchdogCard:setMetrics(metrics)
    end)
end

local function updateSysPerfChart(ctx)
    if not ctx or not ctx.sysPerfChart then
        return
    end
    local metricId = (ctx.sysPerfTabs and type(ctx.sysPerfTabs.getActive) == "function" and ctx.sysPerfTabs:getActive())
        or ctx.sysPerfTabId
        or "FPS"
    local ok, sample = pcall(Telemetry.getSystemPerfSeries, metricId)
    if not ok or type(sample) ~= "table" then
        return
    end
    pcall(ctx.sysPerfChart.setColor, ctx.sysPerfChart, sample.color or "active")
    if type(ctx.sysPerfChart.setTitle) == "function" and sample.title then
        pcall(ctx.sysPerfChart.setTitle, ctx.sysPerfChart, sample.title)
    end
    pcall(ctx.sysPerfChart.setSeries, ctx.sysPerfChart, sample.series or { sample.value or 0 }, sample.readout or "0")
end

-- --- Sub-Builders ---
local function buildHealthConsoleBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addLeftGroupbox(tab, "System Health Console", "activity")
    ctx.sysWatchdogCard = hub:addHeroCard(box, {
        title = "Watchdog Monitor",
        statusTag = "OK",
        statusState = "active",
        accent = "active",
        metrics = "Stat: - | Errors: 0",
    })
    ctx.sysKpiGrid = hub:addKpiGrid(box, {})
    local okKpi, cells = pcall(Telemetry.getSystemKpiCells)
    if okKpi and type(cells) == "table" then
        pcall(ctx.sysKpiGrid.setCells, ctx.sysKpiGrid, cells)
    end
    ctx.sysPerfTabId = "FPS"
    ctx.sysPerfTabs = hub:addSegmentedTabs(box, {
        { id = "FPS", label = "FPS" },
        { id = "RAM", label = "RAM" },
        { id = "FX", label = "FX" },
    }, {
        height = 24,
        activeId = "FPS",
        onSelect = function(segId)
            ctx.sysPerfTabId = segId
            updateSysPerfChart(ctx)
        end,
    })
    ctx.sysPerfChart = hub:addSparkChart(box, {
        title = "FPS History",
        readout = "0 FPS",
        bars = 14,
        height = 42,
        color = "active",
    })
    updateWatchdogCard(ctx)
    updateSysPerfChart(ctx)
end

local function buildPerfAfkBox(ctx, tab)
    local hub = ctx.hub
    local perfBox = hub:addLeftGroupbox(tab, "Performance & AFK", "cpu")
    hub:addSectionHeader(perfBox, "VFX & RENDER")
    Theme.addToggle(perfBox, "perf_vfx_nuke", "SPTS Effects Cleaner", "Clear Workspace.Effects visual beams on spawn", function(val)
        PerfService.applyVfxNuke(val)
    end)
    Theme.addToggle(perfBox, "perf_hide_drop_vfx", "Hide 3D DropVFX", "Suppress Workspace 3D DropVFX loot clones and low-HP flash", function(val)
        PerfService.applyHideDropVfx(val)
    end)
    Theme.addToggle(perfBox, "perf_hide_xp_popups", "Hide XP Popups", "Hide floating +FS/+BT/+PP training tick popups on screen (OFF by default)", function(val)
        PerfService.applyHideXpPopups(val)
    end)
    Theme.addToggle(perfBox, "perf_silence_game_popups", "Silence Game Popups (Server)", "Opt-in toggle to silence server-side damage/XP popups and rank FX (never auto-applied by AFK presets)", function(val)
        local okSil, sent = pcall(TrainService.applySilencePopupSettings, val)
        if okSil and (tonumber(sent) or (sent == true and 1) or 0) > 0 then
            hub:notify("Popups", val and "Server popups silenced" or "Server popups restored", 2, "check")
        elseif not okSil then
            hub:notify("Popups", "Failed to apply popup settings", 3, "alert-triangle")
        end
    end)
    hub:addSectionHeader(perfBox, "AFK & PRIVACY")
    Theme.addToggle(perfBox, "perf_extreme_afk", "Extreme AFK Mode", "Combine effects cleaner, low lighting, and Hide Other Players", function(val)
        PerfService.applyExtremeAfk(val)
    end)
    Theme.addToggle(perfBox, "perf_3d_disabled", "Disable 3D Rendering", "Turn off 3D viewport rendering for ultra-low GPU/RAM usage", function(val)
        PerfService.set3dRenderDisabled(val)
        if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
            ctx.afkOverlay:setVisible(val == true)
        end
    end)
    Theme.addToggle(perfBox, "perf_streamer_privacy", "Streamer Privacy Mode", "Hide overhead name tag and PlayerList while recording", function(val)
        PerfService.applyStreamerPrivacy(val)
    end)
    Theme.addToggle(perfBox, "perf_adaptive_fps", "Adaptive FPS Governor", "Dynamically tune FPS cap based on combat, AFK, and thermal state")
    Theme.addToggle(perfBox, "ui_boot_collapsed", "Start Collapsed (Defer Obsidian UI on Reload)", "Skip building Obsidian UI on reload until floating G icon or RightShift is tapped")

    hub:addPairedButtons(perfBox, {
        Text = "AFK Screen",
        Tooltip = "Toggle OLED AFK Command Screen overlay manually",
        Func = function()
            if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
                local nextVis = not ctx.afkOverlay:isVisible()
                ctx.afkOverlay:setVisible(nextVis)
            end
        end,
    }, {
        Text = "AFK Settings",
        Tooltip = "Apply optimal SPTS server-side AFK and FX settings",
        Func = function()
            local sent = tonumber(TrainService.applyOptimalGameSettings()) or 0
            hub:notify("AFK Settings", string.format("Applied %d server AFK settings", sent), 3, sent > 0 and "check" or "alert-triangle")
        end,
    })
end

local function buildLatencyProfilerBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addRightGroupbox(tab, "Loop Latency Profiler", "bar-chart-2")
    ctx.sysBucketTable = hub:addMetricTable(box, { maxRows = 6, rowHeight = 24, showBars = true })
    local ok, rows = pcall(Telemetry.getLoopLatencyRows, 6)
    if ok and type(rows) == "table" then
        pcall(ctx.sysBucketTable.setRows, ctx.sysBucketTable, rows)
    end
end

local function buildDiagnosticsSubTab(ctx, box)
    local hub = ctx.hub
    ctx.dashSystemLabel = Theme.enableRichText(box:AddLabel({
        Text = TabSystem.formatSystemRichText(),
        DoesWrap = true,
    }))

    local whTog = Theme.addToggle(box, "wh_auto_recover", "Self-Healing Stall Watchdog", "Auto Soft-Heal on 5m stall, then escalate to Low-Pop Server Hop if still stalled 3m later")
    local whExpertDep = hub:addDependencyBox(box)
    Theme.addSlider(whExpertDep, "wh_stall_drop_pct", "Stall Drop Threshold", 10, 95, 0, "%", nil, "Rate ratio vs 10m peak below which the watchdog starts counting a stall")
    Theme.addSlider(whExpertDep, "wh_stall_min_sec", "Stall Min Duration", 60, 1200, 0, "s", nil, "Seconds of sustained drop before Soft-Heal triggers")
    Theme.bindDependency(hub, whExpertDep, { { whTog or "wh_auto_recover", true }, { "ui_expert_mode", true } })
    ctx.sysHealthLabel = Theme.enableRichText(box:AddLabel({
        Text = TabSystem.formatHealthRichText(),
        DoesWrap = true,
    }))

    hub:addSectionHeader(box, "DIAGNOSTIC ACTIONS")
    hub:addPairedButtons(box, {
        Text = "Self-Test",
        Tooltip = "Run live SPTS diagnostics self-test",
        Func = function()
            local okCall, ok, summary = pcall(Watcher.runSelfTest, {
                State = State,
                Registry = Registry,
                Config = Config,
                TrainService = TrainService,
                CombatService = CombatService,
                RepService = RepService,
                QuestService = QuestService,
                UpgradeService = UpgradeService,
                GearService = GearService,
                KillLogService = KillLogService,
                RadarService = RadarService,
                PerfService = PerfService,
                getChromeDiagnostics = function()
                    return hub:getChromeDiagnostics()
                end,
            })
            if not okCall then
                Watcher.recordAction("SELFTEST_ERR", tostring(ok))
                hub:notify("Self-Test Error", tostring(ok), 5, "alert-triangle")
                return
            end
            hub:notify("Self-Test", tostring(summary), 4, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Dump Diag",
        Tooltip = "Dump diagnostics JSON snapshot to disk",
        Func = function()
            local ok, res = Watcher.dumpNow()
            hub:notify("Diagnostics", ok and ("Saved " .. tostring(res)) or ("Failed: " .. tostring(res)), 3, ok and "check" or "alert-triangle")
        end,
    })

    hub:addPairedButtons(box, {
        Text = "Copy Diag",
        Tooltip = "Copy diagnostic summary to clipboard",
        Func = function()
            local s = State.getAllStats()
            local c = Registry.getDiscoveredCounts()
            local summary = string.format(
                "SPTS " .. getBuildVersion() .. " | Rank=%s | TP=%s | Tokens=%s | Shards=%s | MQ=#%d | FS(%d) BT(%d) PP(%d) Mobs(%d) W(%d) DB(%d) CH(%d) Packs(%d) Shop(%d)",
                tostring(s.Rank), State.formatNumber(s.TP), State.formatNumber(s.Tokens), State.formatNumber(s.Shards),
                tonumber(s.MainQuestNo) or 0, c.fsAreas, c.btAreas, c.ppAreas, c.monsterZones, c.legWeights, c.dumbbells, c.chains, c.packs, c.shopItems
            )
            local ok = Theme.copyText(summary)
            hub:notify("Diagnostics", ok and "Copied summary to clipboard" or "Clipboard unavailable", 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Purge RAM",
        Tooltip = "Purge runtime VFX/caches and report real memory delta",
        Func = function()
            local res = PerfService.purgeRuntimeGarbage()
            hub:notify(
                "Memory",
                string.format("Purged %d items (%.1f -> %.1f MB, freed %.1f MB)", res.cleaned or 0, res.beforeMb or 0, res.afterMb or 0, res.freedMb or 0),
                3,
                "cpu"
            )
        end,
    })

    box:AddButton({
        Text = "Verify v10.0.0",
        Tooltip = "Run automated non-destructive v10.0.0 verification probe (~8s)",
        Func = function()
            hub:notify("Verify v10.0.0", "Running automated v10.0.0 verification probe (~8s)...", 3, "cpu")
            task.spawn(function()
                local okCall, ok, summary = pcall(VerifyV135.run, {
                    State = State,
                    Registry = Registry,
                    Config = Config,
                    TrainService = TrainService,
                    CombatService = CombatService,
                    RepService = RepService,
                    QuestService = QuestService,
                    UpgradeService = UpgradeService,
                    GearService = GearService,
                    KillLogService = KillLogService,
                    RadarService = RadarService,
                    PerfService = PerfService,
                    universalAlive = ctx.universalCtrl ~= nil,
                    kpiGridReady = ctx.cmdKpiGrid ~= nil,
                    getChromeDiagnostics = function()
                        return hub:getChromeDiagnostics()
                    end,
                })
                if not okCall then
                    Watcher.recordAction("VERIFY_V135_ERR", tostring(ok))
                    hub:notify("Verify v10.0.0", tostring(ok), 5, "alert-triangle")
                    return
                end
                hub:notify("Verify v10.0.0", tostring(summary), 5, ok and "check" or "alert-triangle")
            end)
        end,
    })
    box:AddButton({
        Text = "Full Audit Probe",
        Tooltip = "Run read-only live audit probe (~3.5s) and save GenesisHub/diagnostics/spts_audit_probe.json",
        Func = function()
            hub:notify("Full Audit Probe", "Running read-only live audit probe (~3.5s)...", 3, "cpu")
            task.spawn(function()
                local okCall, ok, summary = pcall(VerifyV135.runFullAuditProbe, {
                    State = State,
                    Registry = Registry,
                    Config = Config,
                    TrainService = TrainService,
                    CombatService = CombatService,
                    RepService = RepService,
                    QuestService = QuestService,
                    UpgradeService = UpgradeService,
                    GearService = GearService,
                    KillLogService = KillLogService,
                    RadarService = RadarService,
                    PerfService = PerfService,
                })
                if not okCall then
                    Watcher.recordAction("AUDIT_PROBE_ERR", tostring(ok))
                    hub:notify("Full Audit Probe", tostring(ok), 5, "alert-triangle")
                    return
                end
                hub:notify("Full Audit Probe", tostring(summary), 5, ok and "check" or "alert-triangle")
            end)
        end,
    })
end

-- --- Public API ---
function TabSystem.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("System", "cpu")
    ctx.systemTab = tab

    Theme.safeSection(hub, Watcher, "System/HealthConsole", function()
        buildHealthConsoleBox(ctx, tab)
    end)
    Theme.safeSection(hub, Watcher, "System/PerfAfk", function()
        buildPerfAfkBox(ctx, tab)
    end)
    Theme.safeSection(hub, Watcher, "System/LatencyProfiler", function()
        buildLatencyProfilerBox(ctx, tab)
    end)

    local diagBox = hub:addRightGroupbox(tab, "Diagnostics & Watchdog", "terminal")

    Theme.safeSection(hub, Watcher, "System/Debug", function()
        buildDiagnosticsSubTab(ctx, diagBox)
    end)
end

function TabSystem.refresh(ctx, now, lastRefreshAt)
    if (now - (lastRefreshAt["sysTier2"] or 0)) >= 2.0 then
        lastRefreshAt["sysTier2"] = now
        updateWatchdogCard(ctx)
        if ctx.sysKpiGrid and type(ctx.sysKpiGrid.setCells) == "function" then
            local okKpi, cells = pcall(Telemetry.getSystemKpiCells)
            if okKpi and type(cells) == "table" then
                pcall(ctx.sysKpiGrid.setCells, ctx.sysKpiGrid, cells)
            end
        end
        updateSysPerfChart(ctx)
        if ctx.sysBucketTable and type(ctx.sysBucketTable.setRows) == "function" then
            local okB, rows = pcall(Telemetry.getLoopLatencyRows, 6)
            if okB and type(rows) == "table" then
                pcall(ctx.sysBucketTable.setRows, ctx.sysBucketTable, rows)
            end
        end
        if ctx.dashSystemLabel and Theme.isLabelVisible(ctx.dashSystemLabel) then
            local ok, txt = pcall(TabSystem.formatSystemRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("dashSystem", ctx.dashSystemLabel, txt)
            end
        end
        if ctx.sysHealthLabel and Theme.isLabelVisible(ctx.sysHealthLabel) then
            local okH, txtH = pcall(TabSystem.formatHealthRichText)
            if okH and type(txtH) == "string" then
                ctx.setLabelIfChanged("sysHealth", ctx.sysHealthLabel, txtH)
            end
        end
    end
end

return TabSystem
