-- --- Services ---
local UserInputService = game:GetService("UserInputService")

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
local SovereignOS = require("sovereign_os")
local Oracle = require("ui/oracle")
local TacticalRadar = require("ui/tactical_radar")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local ViewCommand = require("ui/view_command")
local ViewDefense = require("ui/view_defense")
local ViewEconomy = require("ui/view_economy")
local ViewFarm = require("ui/view_farm")
local ViewSystem = require("ui/view_system")
local okVerify, VerifyV135 = pcall(require, "verify_v135")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Constants ---
local FOOTER_TEXT = "SPTS - Genesis Hub"
local FALLBACK_VERSION = "v10.0.0"
local HEADLESS_TICK_SEC = 3.0
local ACTIVE_TICK_SEC = 1.0

local WORKSPACE_REFRESHERS = {
    command = ViewCommand.refresh,
    farm = ViewFarm.refresh,
    defense = ViewDefense.refresh,
    economy = ViewEconomy.refresh,
    system = ViewSystem.refresh,
}

-- --- Module ---
local UI = {
    os = nil,
    hub = nil,
    ctx = nil,
    universalCtrl = nil,
    running = false,
    _keyConn = nil,
    _wsUnsub = nil,
    _bannerState = {},
    _toggleKey = Enum.KeyCode.RightShift,
    _panicKey = Enum.KeyCode.End,
    refreshStats = {
        count = 0,
        lastAt = 0,
        lastMs = 0,
        avgMs = 0,
        totalMs = 0,
        lastErr = nil,
    },
}

-- --- Health & Diagnostics ---
function UI.getRefreshHealth()
    local s = UI.refreshStats
    local lastAge = (s.lastAt and s.lastAt > 0) and (math.floor((os.clock() - s.lastAt) * 100) / 100) or -1
    return {
        running = UI.running == true,
        count = tonumber(s.count) or 0,
        lastAgeSec = lastAge,
        lastMs = math.floor((tonumber(s.lastMs) or 0) * 100) / 100,
        avgMs = math.floor((tonumber(s.avgMs) or 0) * 100) / 100,
        lastErr = s.lastErr,
        deckVisible = (UI.os ~= nil and UI.os:isDeckVisible() == true) or false,
    }
end

function UI.getInstanceCount()
    if UI.os and type(UI.os.getInstanceCount) == "function" then
        return UI.os:getInstanceCount()
    end
    return 0
end

local function getBuildVersion()
    return (okBi and type(BuildInfo) == "table" and type(BuildInfo.version) == "string" and BuildInfo.version) or FALLBACK_VERSION
end

local function notify(title, text, dur, accent)
    if UI.os and type(UI.os.notify) == "function" then
        pcall(UI.os.notify, UI.os, title, text, dur or 2.5, accent or "accent")
    end
end

local function togglePauseAll()
    local nextVal = not (Config.get("pause_all") == true)
    Config.set("pause_all", nextVal)
    State.setPaused(nextVal or State.updateGuardPaused == true)
    TelemetrySnapshot.invalidate()
    notify("Genesis", nextVal and "Paused all loops" or "Resumed automation", 2, nextVal and "danger" or "active")
    return nextVal
end

local function triggerPanic()
    TrainService.panicSafeZone()
    Config.set("pause_all", true)
    State.setPaused(true)
    TelemetrySnapshot.invalidate()
    notify("Panic", "SafeZone warp & all loops paused", 3, "danger")
end

-- --- Compact Headless Updaters ---
local function resolveStatusStyle(snap)
    if State.updateGuardPaused == true then
        return "UPDATE PAUSE", "danger"
    end
    if snap.isPaused == true then
        return "PAUSED", "danger"
    end
    if State.isEvading == true or State.isCombatRetreating == true then
        return "EVADE", "amber"
    end
    if snap.isCombatEngaged == true then
        return "BLITZ", "cyan"
    end
    return "ACTIVE", "active"
end

local function updateMiniHud(ctx, snap)
    local host = ctx.os
    local pill = host and host.miniHud or nil
    if not pill or Config.get("ui_mini_hud") ~= true then
        return
    end
    local doing = tostring(snap.doing or snap.activeMode or "Idle")
    if #doing > 26 then
        doing = string.sub(doing, 1, 24) .. ".."
    end
    local dk = type(snap.deltaKey) == "table" and snap.deltaKey or nil
    local dkTag = ""
    if dk and dk.locked == true then
        dkTag = " | KEY-LOCK"
    elseif dk and dk.state == "WARNING" then
        dkTag = string.format(" | WARN %dm", math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60)))
    end
    local fps = math.floor(tonumber(snap.fps) or 0)
    local fpsBucket = math.floor((fps + 2) / 5) * 5
    local goal = type(snap.goal) == "table" and snap.goal or {}
    local pct = math.clamp(tonumber(goal.pct) or 0, 0, 100)
    local _, stState = resolveStatusStyle(snap)

    local line1 = string.format("%s | HP %d%% | %d FPS%s", doing, tonumber(snap.hpPct) or 100, fps, dkTag)
    local line2 = string.format("%s (%d%%) | %s", tostring(goal.label or snap.currentZoneShort or "Idle"), math.floor(pct + 0.5), tostring(goal.etaText or "--"))
    local sig = string.format("%s|%s|%d|%s|%d|%s", stState, doing, fpsBucket, dkTag, math.floor(pct + 0.5), tostring(goal.etaText or "--"))
    if ctx.lastMiniSig == sig then
        return
    end
    ctx.lastMiniSig = sig
    pcall(pill.setStatus, pill, stState)
    pcall(pill.setText, pill, line1, line2)
    pcall(pill.setProgress, pill, pct)
end

local function updateAfkOverlay(ctx, snap)
    local host = ctx.os
    local ov = host and host.afk or nil
    if not ov or not ov:isVisible() then
        return
    end
    local goal = type(snap.goal) == "table" and snap.goal or {}
    local stats = type(snap.stats) == "table" and snap.stats or {}
    local stTag, stState = resolveStatusStyle(snap)
    local dk = type(snap.deltaKey) == "table" and snap.deltaKey or nil
    if dk and type(ov.setKeyBadge) == "function" then
        if dk.locked == true then
            pcall(ov.setKeyBadge, ov, "KEY-LOCK", "danger")
        elseif dk.state == "WARNING" then
            pcall(ov.setKeyBadge, ov, string.format("WARN %dm", math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))), "gold")
        elseif dk.state == "ARMED" then
            pcall(ov.setKeyBadge, ov, "KEY OK", "active")
        else
            pcall(ov.setKeyBadge, ov, "", "muted")
        end
    end
    local sig = string.format(
        "%s|%s|%s|%d|%d|%s",
        stTag,
        tostring(snap.doing or ""),
        tostring(goal.label or ""),
        math.floor(tonumber(goal.pct) or 0),
        tonumber(snap.hpPct) or 100,
        tostring(snap.isPaused)
    )
    if ctx.lastAfkSig == sig then
        return
    end
    ctx.lastAfkSig = sig
    pcall(ov.setData, ov, {
        statusTag = stTag,
        statusState = stState,
        mode = tostring(snap.doing or snap.activeMode or "Idle"),
        zoneLine = "Zone: " .. tostring(snap.currentZoneShort or "None"),
        trace = string.format("TP %s | Tok %s | Shd %s", State.formatNumber(tonumber(stats.TP) or 0), State.formatNumber(tonumber(stats.Tokens) or 0), State.formatNumber(tonumber(stats.Shards) or 0)),
        goalLabel = tostring(goal.label or "Active Goal"),
        progressPct = math.clamp(tonumber(goal.pct) or 0, 0, 100),
        etaText = tostring(goal.etaText or "--"),
        rateText = tostring(snap.activeStat or "FS") .. " active",
        gainsText = "HP " .. tostring(tonumber(snap.hpPct) or 100) .. "%",
        sysText = tostring(math.floor(tonumber(snap.fps) or 0)) .. " FPS | " .. tostring(UI.getInstanceCount()) .. " inst",
        isPaused = snap.isPaused == true,
    })
end

-- --- Alert Banner Priority (Update Guard > Key-Lock > Key Warn > Watchdog) ---
local function resolvePrioritizedAlert(snap)
    if State.updateGuardPaused == true then
        return true, "UPDATE GUARD PAUSED", "PlaceVersion changed. Automation paused for safety.", "danger"
    end
    local dk = type(snap) == "table" and snap.deltaKey or nil
    if type(dk) == "table" then
        if dk.locked == true then
            return true, "DELTA KEY-LOCK ACTIVE", "Delta key expired or locked. Renew key and tap Sync Key.", "danger"
        elseif dk.state == "WARNING" then
            local wm = math.max(0, math.floor((tonumber(dk.remainingSec) or 0) / 60))
            return true, "DELTA KEY EXPIRING SOON", string.format("Key expires in ~%dm. Renew before Key-Lock engages.", wm), "warn"
        end
    end
    local wd = (type(Watcher.getRateHealth) == "function") and Watcher.getRateHealth() or nil
    if type(wd) == "table" and (wd.status == "STALLED" or wd.status == "DEGRADED") then
        return true, "WATCHDOG ALERT", string.format("%s: %s", tostring(wd.status), tostring(wd.reason or "Yield dropped")), "warn"
    end
    return false, "", "", "info"
end

local function updateWorkspaceBanner(wsId, snap)
    local banner = UI._bannerState[wsId]
    if not banner or type(banner.setAlert) ~= "function" then
        return
    end
    local vis, title, body, level = resolvePrioritizedAlert(snap)
    pcall(banner.setAlert, banner, vis, title, body, level)
end

-- --- Command Palette (20+ SPTS Commands) ---
local function registerCommands(host, ctx)
    local function verifyServices()
        return {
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
            sovereignOs = host,
            getInstanceCount = function() return host:getInstanceCount() end,
        }
    end

    local ver = getBuildVersion()
    local cmds = {
        { id = "mode_best_afk", title = "Mode: Best AFK Farm", subtitle = "Optimal endgame AFK farm preset", category = "Mode", keywords = "best afk farm", run = function() AutoBest.apply(host, ctx, "best_afk"); TelemetrySnapshot.invalidate() end },
        { id = "mode_max_shards", title = "Mode: Max Shards", subtitle = "Shard Blitz + Dumbbell Sync", category = "Mode", keywords = "max shards blitz", run = function() AutoBest.apply(host, ctx, "max_shards"); TelemetrySnapshot.invalidate() end },
        { id = "mode_hero_hunter", title = "Mode: Hero Hunter", subtitle = "PvP Hero Rep hunter mode", category = "Mode", keywords = "hero hunter pvp rep", run = function() AutoBest.apply(host, ctx, "hero_hunter"); TelemetrySnapshot.invalidate() end },
        { id = "mode_pvp_rampage", title = "Mode: PvP Rampage", subtitle = "All-player safe PvP hunter", category = "Mode", keywords = "pvp rampage", run = function() AutoBest.apply(host, ctx, "pvp_rampage"); TelemetrySnapshot.invalidate() end },
        { id = "mode_stealth", title = "Mode: Ultra Stealth", subtitle = "Ghost-Step + Extreme AFK stealth", category = "Mode", keywords = "ultra stealth ghost", run = function() AutoBest.apply(host, ctx, "ultra_stealth"); TelemetrySnapshot.invalidate() end },
        { id = "act_pure_grind", title = "Toggle Pure Grind", subtitle = "Toggle tr_pure_grind_boost (skip detours)", category = "Action", keywords = "pure grind boost skip detour", run = function() local nextVal = not (Config.get("tr_pure_grind_boost") == true); Config.set("tr_pure_grind_boost", nextVal); TelemetrySnapshot.invalidate(); notify("Pure Grind", nextVal and "ON" or "OFF", 2, nextVal and "active" or "muted") end },
        { id = "act_partial_pay", title = "Partial-Pay Active Stat", subtitle = "Spend Tokens on active training stat multiplier", category = "Action", keywords = "partial pay upgrade multiplier active", run = function() local st = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS"); local ok, kind = UpgradeService.upgradeStat(st, { allowPartial = true }); TelemetrySnapshot.invalidate(); notify("Partial-Pay", ok and (st .. " " .. tostring(kind or "ok")) or tostring(kind or "Skipped"), 2.5, ok and "active" or "amber") end },
        { id = "act_pause", title = "Pause / Resume All", subtitle = "Toggle all automation loops", category = "Action", keywords = "pause resume stop", run = togglePauseAll },
        { id = "act_panic", title = "Panic SafeZone", subtitle = "Warp SafeZone and pause loops", category = "Action", keywords = "panic safezone", run = triggerPanic },
        { id = "act_hop", title = "Low-Pop Server Hop", subtitle = "Delta Key-Lock safe server hop", category = "Action", keywords = "server hop low pop", run = function() TrainService.triggerServerHop("Command Palette Hop", { isCrowdHop = false, fallbackMode = "Any Low-Pop" }) end },
        { id = "act_toggle_deck", title = "Toggle / Minimize Deck", subtitle = "Hide or open Control Deck (keeps automation running)", category = "Action", keywords = "toggle minimize hide close deck icon", run = function() host:toggleDeck() end },
        { id = "act_afk", title = "Toggle OLED AFK Screen", subtitle = "Show or hide ultra-low overhead overlay", category = "Action", keywords = "oled afk screen", run = function() if host.afk then host.afk:setVisible(not host.afk:isVisible()) end end },
        { id = "act_3d", title = "Toggle 3D Rendering", subtitle = "Disable or restore 3D viewport", category = "Action", keywords = "3d render disable", run = function() local nextVal = not (Config.get("perf_3d_disabled") == true); Config.set("perf_3d_disabled", nextVal); PerfService.set3dRenderDisabled(nextVal); if host.afk then host.afk:setVisible(nextVal) end end },
        { id = "act_radar", title = "Toggle 2D Tactical Radar", subtitle = "Show or hide spatial radar overlay", category = "Action", keywords = "radar minimap", run = function() local nextVal = not (Config.get("ui_tactical_radar") == true); Config.set("ui_tactical_radar", nextVal); if ctx.tacticalRadar then ctx.tacticalRadar:setVisible(nextVal) end end },
        { id = "act_ar", title = "Toggle 3D AR Beacons", subtitle = "Show or hide world zone beacons", category = "Action", keywords = "ar beacons 3d", run = function() local nextVal = not (Config.get("ui_ar_beacons") == true); Config.set("ui_ar_beacons", nextVal); if ctx.tacticalRadar then ctx.tacticalRadar:setArEnabled(nextVal) end end },
        { id = "act_claim_main", title = "Claim Sath Main Quest", subtitle = "Attempt main quest turn-in", category = "Action", keywords = "claim sath main quest", run = function() QuestService.claimMainNow(true) end },
        { id = "act_claim_dw", title = "Claim Daily & Weekly", subtitle = "Claim ready periodic quests", category = "Action", keywords = "claim daily weekly", run = function() QuestService.claimDailyNow(); QuestService.claimWeeklyNow() end },
        { id = "act_equip_best", title = "Equip Best Gear", subtitle = "Equip highest-scoring loadout", category = "Action", keywords = "equip best gear", run = function() GearService.equipBestNow() end },
        { id = "act_purge_ram", title = "Purge Runtime RAM", subtitle = "Clean VFX caches and report freed MB", category = "Action", keywords = "purge ram gc memory", run = function() local res = PerfService.purgeRuntimeGarbage(); notify("Memory", string.format("Freed %.1f MB", res.freedMb or 0), 2.5, "active") end },
        { id = "act_dump_diag", title = "Dump Diagnostics", subtitle = "Save spts_diag.json snapshot", category = "Action", keywords = "dump diag snapshot", run = function() Watcher.dumpNow(); notify("Diagnostics", "Snapshot saved", 2, "active") end },
        { id = "act_verify", title = "Verify " .. ver, subtitle = "Run automated Sovereign OS verification suite", category = "Action", keywords = "verify suite test v10", run = function() if not okVerify or type(VerifyV135) ~= "table" then notify("Verify", "verify_v135 unavailable", 3, "danger"); return end; task.spawn(function() local okCall, ok, sum = pcall(VerifyV135.run, verifyServices()); notify("Verify " .. ver, okCall and tostring(sum) or tostring(ok), 4.5, (okCall and ok) and "active" or "amber") end) end },
        { id = "act_audit_probe", title = "Full Audit Probe", subtitle = "Read-only live audit probe (~3.5s)", category = "Action", keywords = "full audit probe", run = function() if not okVerify or type(VerifyV135) ~= "table" then notify("Audit Probe", "verify_v135 unavailable", 3, "danger"); return end; task.spawn(function() local okCall, ok, sum = pcall(VerifyV135.runFullAuditProbe, verifyServices()); notify("Audit Probe", okCall and tostring(sum) or tostring(ok), 4.5, (okCall and ok) and "active" or "amber") end) end },
        { id = "act_selftest", title = "Run Self-Test", subtitle = "Execute Watcher diagnostics suite", category = "Action", keywords = "self test selftest", run = function() local okCall, ok, sum = pcall(Watcher.runSelfTest, verifyServices()); notify("Self-Test", okCall and tostring(sum) or tostring(ok), 3.5, (okCall and ok) and "active" or "amber") end },
        { id = "act_oracle", title = "Execute Top Oracle Move", subtitle = "Run top Strategy Oracle recommendation", category = "Action", keywords = "oracle recommend", run = function() local recs = Oracle.getRecommendations(TelemetrySnapshot.get(), ctx); if type(recs) == "table" and recs[1] then local okE, msg = Oracle.execute(recs[1], host, ctx); notify("Oracle", tostring(msg or (okE and "Executed" or "Skipped")), 3, okE and "active" or "amber") end end },
        { id = "tp_safe", title = "TP: SafeZone", subtitle = "Teleport inside SafeZone", category = "Teleport", keywords = "tp safezone", run = function() Movement.tpToSafeZone() end },
        { id = "tp_sky", title = "TP: Sky Perch", subtitle = "In-bounds high-altitude perch", category = "Teleport", keywords = "tp sky perch", run = function() Movement.tpToSkyPerch() end },
        { id = "go_command", title = "Go: Command", subtitle = "Open Command workspace", category = "Navigate", keywords = "go command", run = function() host:openDeck("command") end },
        { id = "go_farm", title = "Go: Farm", subtitle = "Open Farm workspace", category = "Navigate", keywords = "go farm train combat", run = function() host:openDeck("farm") end },
        { id = "go_defense", title = "Go: Defense", subtitle = "Open Defense workspace", category = "Navigate", keywords = "go defense stealth radar", run = function() host:openDeck("defense") end },
        { id = "go_economy", title = "Go: Economy", subtitle = "Open Economy workspace", category = "Navigate", keywords = "go economy quest multi gear", run = function() host:openDeck("economy") end },
        { id = "go_system", title = "Go: System", subtitle = "Open System workspace", category = "Navigate", keywords = "go system perf diag config", run = function() host:openDeck("system") end },
    }
    host:registerCommands(cmds)
end

-- --- Refresh Loop ---
local function startRefreshLoop(host, ctx)
    task.spawn(function()
        while UI.running and UI.os == host do
            local t0 = os.clock()
            local ok, err = pcall(function()
                if host:isDeckVisible() then
                    local snap = TelemetrySnapshot.get({ compact = false })
                    updateMiniHud(ctx, snap)
                    updateAfkOverlay(ctx, snap)
                    local wsId = host:getActiveWorkspaceId()
                    if wsId then
                        updateWorkspaceBanner(wsId, snap)
                        local refresher = WORKSPACE_REFRESHERS[wsId]
                        if type(refresher) == "function" then
                            refresher(snap, ctx)
                        end
                    end
                else
                    local snap = TelemetrySnapshot.get({ compact = true })
                    updateMiniHud(ctx, snap)
                    updateAfkOverlay(ctx, snap)
                end
            end)
            local elapsedMs = (os.clock() - t0) * 1000
            local rs = UI.refreshStats
            rs.count = rs.count + 1
            rs.lastAt = os.clock()
            rs.lastMs = elapsedMs
            rs.totalMs = rs.totalMs + elapsedMs
            rs.avgMs = rs.totalMs / rs.count
            if not ok then
                rs.lastErr = tostring(err)
                Watcher.recordRuntimeError("ui_refresh", err)
            end
            task.wait(host:isDeckVisible() and ACTIVE_TICK_SEC or HEADLESS_TICK_SEC)
        end
    end)
end

-- --- Workspace Mounting Helper ---
local function wrapWorkspaceMount(wsId, mountFn, ctx)
    return function(_frame, wsApi)
        local banner = wsApi:addAlertBanner({ visible = false })
        UI._bannerState[wsId] = banner
        local ok, err = pcall(mountFn, wsApi, ctx)
        if not ok then
            Watcher.recordRuntimeError("ws_mount_" .. wsId, err)
            wsApi:addAlertBanner({ visible = true, title = "Mount Error: " .. wsId, body = tostring(err), level = "danger" })
        end
        updateWorkspaceBanner(wsId, TelemetrySnapshot.get({ compact = true }))
    end
end

-- --- Service Wiring ---
local function bindServices(host, tools)
    TrainService.setNotifier(notify)
    PerfService.setNotifier(notify)
    CombatService.setNotifier(notify)
    local function onServiceToggleSync()
        TelemetrySnapshot.invalidate()
    end
    PerfService.setToggleSync(onServiceToggleSync)
    CombatService.setToggleSync(onServiceToggleSync)
    TrainService.setToggleSync(onServiceToggleSync)
    PerfService.setUniversalController(tools)
    if tools and type(tools.setAutoRejoin) == "function" then
        pcall(tools.setAutoRejoin, Config.get("surv_auto_rejoin") == true)
    end

    Watcher.setPerfMetaProvider(function()
        return {
            uiVisible = host:isDeckVisible(),
            uiRefresh = UI.getRefreshHealth(),
            universalAlive = tools ~= nil,
            instances = host:getInstanceCount(),
            engine = "SovereignOS",
            footer = FOOTER_TEXT,
            perf = PerfService.getStats(),
        }
    end)
end

-- --- Public API ---
function UI.syncControl(key, val)
    if UI.os and type(UI.os.setControlValue) == "function" then
        return UI.os:setControlValue(key, val, true)
    end
    return false
end

function UI.syncConfigToUi(patch)
    if type(patch) ~= "table" or not UI.os or type(UI.os.setControlValue) ~= "function" then
        return
    end
    for k, v in pairs(patch) do
        UI.os:setControlValue(k, v, true)
    end
    if type(UI.os.refreshVisibility) == "function" then
        pcall(UI.os.refreshVisibility, UI.os)
    end
end

function UI.init(onUnload)
    UI.destroy()
    local host
    host = SovereignOS.create({
        title = "GENESIS HUB",
        footer = FOOTER_TEXT,
        config = Config,
        themeAccent = "Obsidian Gold",
        toggleKeybind = UI._toggleKey,
        onTogglePause = togglePauseAll,
        onPanic = triggerPanic,
        onToggleAfk = function()
            if host and host.afk then
                host.afk:setVisible(not host.afk:isVisible())
            end
        end,
        onWake = function()
            Config.set("perf_3d_disabled", false)
            PerfService.set3dRenderDisabled(false)
            if host and host.afk then
                host.afk:setVisible(false)
            end
            notify("Render", "3D Rendering restored", 2, "active")
        end,
    })

    local ctx = {
        os = host,
        kernel = host,
        onUnload = onUnload,
        lastMiniSig = "",
        lastAfkSig = "",
        setToggleKeybind = function(kc)
            if kc then
                UI._toggleKey = kc
                if host and type(host.setToggleKeybind) == "function" then
                    host:setToggleKeybind(kc)
                end
            end
        end,
        setPanicKeybind = function(kc)
            if kc then
                UI._panicKey = kc
            end
        end,
    }
    local tools = ViewSystem.createToolsController(ctx)

    UI.os = host
    UI.hub = host
    UI.ctx = ctx
    UI.universalCtrl = tools
    UI._bannerState = {}

    if host.miniHud and type(host.miniHud.setVisible) == "function" then
        host.miniHud:setVisible(Config.get("ui_mini_hud") == true)
    end
    if host.afk and Config.get("perf_3d_disabled") == true then
        host.afk:setVisible(true)
    end

    host:registerWorkspace("command", "Command", wrapWorkspaceMount("command", ViewCommand.mount, ctx))
    host:registerWorkspace("farm", "Farm", wrapWorkspaceMount("farm", ViewFarm.mount, ctx))
    host:registerWorkspace("defense", "Defense", wrapWorkspaceMount("defense", ViewDefense.mount, ctx))
    host:registerWorkspace("economy", "Economy", wrapWorkspaceMount("economy", ViewEconomy.mount, ctx))
    host:registerWorkspace("system", "System", wrapWorkspaceMount("system", ViewSystem.mount, ctx))

    if type(host._syncLauncherVisibility) == "function" then
        host:_syncLauncherVisibility()
    end
    if Config.get("ui_boot_collapsed") == false then
        host:openDeck("command")
    end

    UI._wsUnsub = host:onWorkspaceChanged(function(wsId)
        local snap = TelemetrySnapshot.get({ compact = false })
        updateWorkspaceBanner(wsId, snap)
        local refresher = WORKSPACE_REFRESHERS[wsId]
        if type(refresher) == "function" then
            pcall(refresher, snap, ctx)
        end
    end)

    registerCommands(host, ctx)
    bindServices(host, tools)

    local okRadar, radar = pcall(TacticalRadar.create, host, {})
    if okRadar and radar then
        ctx.tacticalRadar = radar
        if type(radar.setVisible) == "function" then
            pcall(radar.setVisible, Config.get("ui_tactical_radar") == true)
        end
        if type(radar.setArEnabled) == "function" then
            pcall(radar.setArEnabled, Config.get("ui_ar_beacons") == true)
        end
    end

    UI._keyConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if gameProcessed then
            return
        end
        if input.KeyCode == UI._panicKey then
            triggerPanic()
        end
    end)

    UI.running = true
    startRefreshLoop(host, ctx)
    return host
end

function UI.destroy()
    UI.running = false
    if UI._keyConn then
        pcall(function() UI._keyConn:Disconnect() end)
        UI._keyConn = nil
    end
    if UI._wsUnsub then
        pcall(UI._wsUnsub)
        UI._wsUnsub = nil
    end
    if UI.ctx and type(ViewDefense.destroy) == "function" then
        pcall(ViewDefense.destroy, UI.ctx)
    end
    if UI.ctx and UI.ctx.tacticalRadar and type(UI.ctx.tacticalRadar.destroy) == "function" then
        pcall(UI.ctx.tacticalRadar.destroy)
        UI.ctx.tacticalRadar = nil
    end
    if UI.universalCtrl and type(UI.universalCtrl.destroy) == "function" then
        pcall(UI.universalCtrl.destroy)
        UI.universalCtrl = nil
    end
    TelemetrySnapshot.destroy()
    if UI.os and type(UI.os.destroy) == "function" then
        pcall(UI.os.destroy, UI.os)
    end
    UI.os = nil
    UI.hub = nil
    UI.ctx = nil
    UI._bannerState = {}
end

return UI
