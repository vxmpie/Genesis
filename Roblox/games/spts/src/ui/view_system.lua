-- --- Services ---
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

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
local UniversalDumper = require("universal_dumper")
local Telemetry = require("ui/telemetry")
local TelemetrySnapshot = require("ui/telemetry_snapshot")
local Theme = require("ui/theme")
local okVerify, VerifyV135 = pcall(require, "verify_v135")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Constants ---
local FALLBACK_VERSION = "v10.0.0"
local REPO_SLUG = "vxmpie/Genesis"
local REPO_BRANCH = "main"
local FPS_PRESETS = { "15", "30", "60", "120", "Unlimited" }
local THEME_PRESETS = { "Obsidian Gold", "Emerald Tactical", "Crimson Apex", "Cyber Cyan" }
local KEYBIND_NAMES = { "RightShift", "Insert", "RightControl", "F4", "F6", "F8", "End" }

-- --- Module ---
local ViewSystem = {}

-- --- Helpers ---
local function getBuildVersion()
    return (okBi and type(BuildInfo) == "table" and type(BuildInfo.version) == "string" and BuildInfo.version) or FALLBACK_VERSION
end

local function notifyUser(ctx, title, text, dur, accent)
    local host = (type(ctx) == "table") and (ctx.os or ctx.kernel) or nil
    if host and type(host.notify) == "function" then
        pcall(host.notify, host, title, text, dur or 2.5, accent or "accent")
    end
end

local function applyFpsCapRaw(val)
    local capStr = tostring(val or "60")
    local capNum = (capStr == "Unlimited") and 0 or (tonumber(capStr) or 60)
    if type(setfpscap) == "function" then
        pcall(setfpscap, capNum <= 0 and 0 or capNum)
    end
    return capStr
end

local function buildVerifyServices(ctx)
    local host = type(ctx) == "table" and (ctx.os or ctx.kernel) or nil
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
        universalAlive = type(ctx) == "table" and ctx.universalCtrl ~= nil or false,
        sovereignOs = host,
        getInstanceCount = host and function() return host:getInstanceCount() end or nil,
        getChromeDiagnostics = function()
            return {
                engine = "SovereignOS",
                footer = "SPTS - Genesis Hub",
                instances = host and host:getInstanceCount() or 0,
                deckVisible = host and host:isDeckVisible() or false,
            }
        end,
    }
end

local function runGitHubHotReload(ctx)
    local repo = (okBi and type(BuildInfo) == "table" and BuildInfo.repo) or REPO_SLUG
    local branch = (okBi and type(BuildInfo) == "table" and BuildInfo.branch) or REPO_BRANCH
    local commitUrl = string.format("https://api.github.com/repos/%s/commits/%s", repo, branch)
    local okMeta, metaRaw = pcall(function()
        return game:HttpGet(commitUrl)
    end)
    if not okMeta or type(metaRaw) ~= "string" or #metaRaw == 0 then
        return false, "Failed to fetch commit SHA"
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(metaRaw)
    end)
    local sha = (okDec and type(decoded) == "table" and type(decoded.sha) == "string") and decoded.sha or nil
    if not sha or #sha < 7 then
        return false, "Invalid commit SHA response"
    end
    local rawUrl = string.format("https://raw.githubusercontent.com/%s/%s/Roblox/games/spts/main.lua", repo, sha)
    local okSrc, src = pcall(function()
        return game:HttpGet(rawUrl)
    end)
    if not okSrc or type(src) ~= "string" or not string.find(src, "GENESIS SPTS BUNDLE", 1, true) then
        return false, "Bundle download failed or invalid"
    end
    local loaderFn, loadErr = loadstring(src)
    if type(loaderFn) ~= "function" then
        return false, "Compile error: " .. tostring(loadErr)
    end
    Config.flushIfDirty(true)
    notifyUser(ctx, "Hot-Reload", "Reloading SHA " .. string.sub(sha, 1, 7) .. "...", 2.5, "gold")
    task.defer(function()
        if type(_G.GenesisUnload) == "function" then
            pcall(_G.GenesisUnload)
        end
        task.wait(0.1)
        pcall(loaderFn)
    end)
    return true, string.sub(sha, 1, 7)
end

-- --- Native Tools Runtime (Sleep-When-Idle Stepped) ---
local function createToolsController(ctx)
    local tools = {
        fpsCap = "60",
        hidePlayers = false,
        lowGfx = false,
        autoRejoin = Config.get("surv_auto_rejoin") == true,
        antiSit = false,
        promptReach = false,
        promptReachMult = 2.0,
        noclip = false,
        speedEnabled = false,
        walkSpeed = 60,
        jumpEnabled = false,
        jumpPower = 100,
        steppedConn = nil,
        sitConn = nil,
        promptConn = nil,
        promptOrig = setmetatable({}, { __mode = "k" }),
        noclipOrig = setmetatable({}, { __mode = "k" }),
        origWalkSpeed = 16,
        origJumpPower = 50,
        destroyed = false,
    }

    local function applyHidePlayers(enabled)
        tools.hidePlayers = (enabled == true)
        local lp = Players.LocalPlayer
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= lp and plr.Character then
                for _, inst in ipairs(plr.Character:GetDescendants()) do
                    if inst:IsA("BasePart") or inst:IsA("Decal") then
                        if tools.hidePlayers then
                            pcall(function() inst.LocalTransparencyModifier = 1 end)
                        else
                            pcall(function() inst.LocalTransparencyModifier = 0 end)
                        end
                    end
                end
            end
        end
    end

    local function applyLowGfx(enabled)
        tools.lowGfx = (enabled == true)
        pcall(function()
            local lighting = game:GetService("Lighting")
            lighting.GlobalShadows = not tools.lowGfx
        end)
    end

    local function needsStepped()
        return (not tools.destroyed) and (tools.noclip or tools.speedEnabled or tools.jumpEnabled)
    end

    local function restoreNoclipParts()
        for part, orig in pairs(tools.noclipOrig) do
            if part and part.Parent then
                pcall(function() part.CanCollide = orig end)
            end
            tools.noclipOrig[part] = nil
        end
    end

    local function onStepped()
        local lp = Players.LocalPlayer
        local char = lp and lp.Character or nil
        if not char then
            return
        end
        if tools.noclip then
            for _, inst in ipairs(char:GetDescendants()) do
                if inst:IsA("BasePart") then
                    if tools.noclipOrig[inst] == nil then
                        tools.noclipOrig[inst] = inst.CanCollide
                    end
                    inst.CanCollide = false
                end
            end
        end
        local hum = char:FindFirstChildOfClass("Humanoid")
        if hum then
            if tools.speedEnabled then
                hum.WalkSpeed = tools.walkSpeed
            end
            if tools.jumpEnabled then
                hum.UseJumpPower = true
                hum.JumpPower = tools.jumpPower
            end
        end
    end

    function tools.syncMovementSteppedConnection()
        if needsStepped() then
            if tools.steppedConn == nil then
                tools.steppedConn = RunService.Stepped:Connect(onStepped)
            end
        else
            if tools.steppedConn ~= nil then
                pcall(function() tools.steppedConn:Disconnect() end)
                tools.steppedConn = nil
            end
            if not tools.noclip then
                restoreNoclipParts()
            end
        end
    end

    function tools.setSpeedEnabled(enabled, val)
        local lp = Players.LocalPlayer
        local hum = lp and lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
        if val ~= nil then
            tools.walkSpeed = math.clamp(tonumber(val) or 60, 16, 200)
        end
        if enabled == true and not tools.speedEnabled and hum and hum.WalkSpeed > 0 then
            tools.origWalkSpeed = hum.WalkSpeed
        end
        tools.speedEnabled = (enabled == true)
        if not tools.speedEnabled and hum then
            pcall(function() hum.WalkSpeed = tools.origWalkSpeed end)
        end
        tools.syncMovementSteppedConnection()
    end

    function tools.setJumpEnabled(enabled, val)
        local lp = Players.LocalPlayer
        local hum = lp and lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
        if val ~= nil then
            tools.jumpPower = math.clamp(tonumber(val) or 100, 50, 250)
        end
        if enabled == true and not tools.jumpEnabled and hum and hum.JumpPower > 0 then
            tools.origJumpPower = hum.JumpPower
        end
        tools.jumpEnabled = (enabled == true)
        if not tools.jumpEnabled and hum then
            pcall(function() hum.JumpPower = tools.origJumpPower end)
        end
        tools.syncMovementSteppedConnection()
    end

    function tools.setNoclip(enabled)
        tools.noclip = (enabled == true)
        tools.syncMovementSteppedConnection()
    end

    function tools.setAntiSit(enabled)
        tools.antiSit = (enabled == true)
        if tools.sitConn then
            pcall(function() tools.sitConn:Disconnect() end)
            tools.sitConn = nil
        end
        if tools.antiSit then
            local lp = Players.LocalPlayer
            local function bindHum()
                local hum = lp and lp.Character and lp.Character:FindFirstChildOfClass("Humanoid")
                if not hum then
                    return
                end
                hum:SetStateEnabled(Enum.HumanoidStateType.Seated, false)
                if hum.Sit then
                    hum.Sit = false
                end
                tools.sitConn = hum.Seated:Connect(function(active)
                    if tools.antiSit and active then
                        hum.Sit = false
                    end
                end)
            end
            bindHum()
        end
    end

    function tools.setPromptReach(enabled, mult)
        tools.promptReach = (enabled == true)
        if mult ~= nil then
            tools.promptReachMult = math.clamp(tonumber(mult) or 2.0, 1.0, 4.0)
        end
        if tools.promptConn then
            pcall(function() tools.promptConn:Disconnect() end)
            tools.promptConn = nil
        end
        local function patchPrompt(inst)
            if not inst or not inst:IsA("ProximityPrompt") then
                return
            end
            if tools.promptReach then
                if tools.promptOrig[inst] == nil then
                    tools.promptOrig[inst] = inst.MaxActivationDistance
                end
                inst.MaxActivationDistance = tools.promptOrig[inst] * tools.promptReachMult
            elseif tools.promptOrig[inst] ~= nil then
                inst.MaxActivationDistance = tools.promptOrig[inst]
                tools.promptOrig[inst] = nil
            end
        end
        for _, inst in ipairs(Workspace:GetDescendants()) do
            if inst:IsA("ProximityPrompt") then
                patchPrompt(inst)
            end
        end
        if tools.promptReach and ProximityPromptService then
            tools.promptConn = ProximityPromptService.PromptShown:Connect(function(prompt)
                patchPrompt(prompt)
            end)
        end
    end

    function tools.setFpsCap(capVal)
        tools.fpsCap = applyFpsCapRaw(capVal)
        return tools.fpsCap
    end

    function tools.setHidePlayers(enabled)
        applyHidePlayers(enabled)
    end

    function tools.setLowGfx(enabled)
        applyLowGfx(enabled)
    end

    function tools.setAutoRejoin(enabled)
        tools.autoRejoin = (enabled == true)
        if type(_G.GenesisReconnectSetEnabled) == "function" then
            pcall(_G.GenesisReconnectSetEnabled, tools.autoRejoin)
        end
    end

    function tools.getPerfMeta()
        return {
            fpsCap = tools.fpsCap,
            hidePlayers = tools.hidePlayers,
            lowGfx = tools.lowGfx,
            autoRejoin = tools.autoRejoin,
            steppedActive = tools.steppedConn ~= nil,
        }
    end

    function tools.isNoclipActive()
        return tools.noclip == true
    end

    function tools.destroy()
        tools.destroyed = true
        tools.noclip = false
        tools.speedEnabled = false
        tools.jumpEnabled = false
        tools.syncMovementSteppedConnection()
        if tools.sitConn then
            pcall(function() tools.sitConn:Disconnect() end)
            tools.sitConn = nil
        end
        if tools.promptConn then
            pcall(function() tools.promptConn:Disconnect() end)
            tools.promptConn = nil
        end
        if tools.promptReach then
            tools.setPromptReach(false)
        end
        if tools.hidePlayers then
            applyHidePlayers(false)
        end
    end

    if type(ctx) == "table" then
        ctx.universalCtrl = tools
    end
    return tools
end

-- --- Sub-View Refreshers ---
local function refreshHealthSubView(v)
    if v.watchdogHero then
        local h = Watcher.getRateHealth() or {}
        local errTotal, errBuckets = Watcher.getRuntimeErrorTotal()
        local status = tostring(h.status or "OK")
        local stState, accent = "active", "active"
        if status == "STALLED" then
            stState, accent = "danger", "danger"
        elseif status == "DEGRADED" then
            stState, accent = "warn", "gold"
        end
        v.watchdogHero:setTitle("Watchdog Monitor")
        v.watchdogHero:setStatus(status, stState)
        v.watchdogHero:setAccent(accent)
        v.watchdogHero:setMetrics(string.format(
            "Stat: %s %.1f%% (%ds) | Errors: %d (%d bkt)\nReason: %s",
            Theme.escapeRichText(tostring(h.stat or "-")),
            tonumber(h.ratioPct) or 0,
            tonumber(h.stalledSec) or 0,
            tonumber(errTotal) or 0,
            tonumber(errBuckets) or 0,
            Theme.escapeRichText(tostring(h.reason or "Healthy"))
        ))
    end
    if v.sysKpi then
        local okKpi, cells = pcall(Telemetry.getSystemKpiCells)
        if okKpi and type(cells) == "table" then
            v.sysKpi:setCells(cells)
        end
    end
    if v.perfChart then
        local metricId = (v.perfTabs and v.perfTabs:getActive()) or "FPS"
        local ok, sample = pcall(Telemetry.getSystemPerfSeries, metricId)
        if ok and type(sample) == "table" then
            v.perfChart:setColor(sample.color or "active")
            if sample.title then
                v.perfChart:setTitle(sample.title)
            end
            v.perfChart:setSeries(sample.series or { sample.value or 0 }, sample.readout or "0")
        end
    end
    if v.latencyTable then
        local okB, rows = pcall(Telemetry.getLoopLatencyRows, 6)
        if okB and type(rows) == "table" then
            v.latencyTable:setRows(rows)
        end
    end
end

local function refreshDiagSubView(v)
    if v.diagPara then
        local perf = Watcher.getPerfSnapshot() or {}
        local h = Watcher.getRateHealth() or {}
        local errTotal, errBuckets = Watcher.getRuntimeErrorTotal()
        v.diagPara:setText(string.format(
            "Build: %s | FPS: %d | RAM: %d MB | Watchdog: %s\nRuntime Errors: %d (%d buckets) | PlaceVersion: %d",
            getBuildVersion(),
            math.floor(tonumber(perf.fps) or 0),
            math.floor(tonumber(perf.ramMB) or 0),
            tostring(h.status or "OK"),
            tonumber(errTotal) or 0,
            tonumber(errBuckets) or 0,
            tonumber(game.PlaceVersion) or 0
        ))
    end
end

-- --- Sub-View Builders ---
local function mountHealthPanel(v, p, ctx, tools)
    local heroCard = p:addCard("Health & Watchdog", {})
    v.watchdogHero = heroCard:addHeroCard({
        title = "Watchdog Monitor",
        statusTag = "OK",
        statusState = "active",
        accent = "active",
        metrics = "Stat: - | Errors: 0",
    })
    v.sysKpi = heroCard:addKpiGrid({})

    local chartCard = p:addCard("Telemetry SparkChart", {})
    v.perfTabs = chartCard:addSegmentedTabs({
        { id = "FPS", label = "FPS" },
        { id = "RAM", label = "RAM" },
        { id = "FX", label = "FX" },
    }, {
        activeId = "FPS",
        onChange = function() refreshHealthSubView(v) end,
    })
    v.perfChart = chartCard:addSparkChart({
        title = "FPS History",
        readout = "0 FPS",
        bars = 14,
        height = 46,
        color = "active",
    })

    local latCard = p:addCard("Loop Latency Profiler", {})
    v.latencyTable = latCard:addMetricTable({ maxRows = 6, rowHeight = 36, showBars = true })

    local perfCard = p:addCard("Performance & AFK Controls", {})
    perfCard:addToggle("perf_adaptive_fps", { label = "Adaptive FPS Governor" })
    perfCard:addToggle("perf_extreme_afk", {
        label = "Extreme AFK Mode",
        onChange = function(val) PerfService.applyExtremeAfk(val) end,
    })
    perfCard:addToggle("perf_3d_disabled", {
        label = "Disable 3D Rendering",
        onChange = function(val)
            PerfService.set3dRenderDisabled(val)
            local host = ctx and (ctx.os or ctx.kernel) or nil
            if host and host.afk and type(host.afk.setVisible) == "function" then
                host.afk:setVisible(val == true)
            end
        end,
    })
    perfCard:addToggle("perf_vfx_nuke", {
        label = "SPTS Effects Cleaner (VFX Nuke)",
        onChange = function(val) PerfService.applyVfxNuke(val) end,
    })
    perfCard:addToggle("perf_hide_drop_vfx", {
        label = "Hide 3D DropVFX",
        onChange = function(val) PerfService.applyHideDropVfx(val) end,
    })
    perfCard:addToggle("perf_hide_xp_popups", {
        label = "Hide XP Popups",
        onChange = function(val) PerfService.applyHideXpPopups(val) end,
    })
    perfCard:addToggle("perf_silence_game_popups", {
        label = "Silence Game Popups (Server)",
        onChange = function(val)
            pcall(TrainService.applySilencePopupSettings, val)
        end,
    })
    perfCard:addToggle("perf_streamer_privacy", {
        label = "Streamer Privacy Mode",
        onChange = function(val) PerfService.applyStreamerPrivacy(val) end,
    })
    perfCard:addToggle("u_hide_players", {
        label = "Hide Other Players",
        default = false,
        configKey = "",
        onChange = function(val) tools.setHidePlayers(val) end,
    })
    local fpsSlider = perfCard:addSlider("u_fps_cap_slider", {
        label = "FPS Cap",
        min = 0,
        max = 240,
        step = 5,
        default = 60,
        configKey = "",
        onChange = function(val)
            tools.setFpsCap(val == 0 and "Unlimited" or tostring(val))
        end,
    })
    perfCard:addPresetGrid({
        { id = "fps_15", label = "15 FPS", accent = "muted", onClick = function() tools.setFpsCap("15") fpsSlider:setValue(15, true) end },
        { id = "fps_30", label = "30 FPS", accent = "info", onClick = function() tools.setFpsCap("30") fpsSlider:setValue(30, true) end },
        { id = "fps_60", label = "60 FPS", accent = "active", onClick = function() tools.setFpsCap("60") fpsSlider:setValue(60, true) end },
        { id = "fps_unlim", label = "Unlimited", accent = "gold", onClick = function() tools.setFpsCap("Unlimited") fpsSlider:setValue(0, true) end },
    }, { columns = 4, rowHeight = 36 })
    perfCard:addPairedButtons({
        label = "Force GC / Purge RAM",
        variant = "primary",
        onClick = function()
            local res = PerfService.purgeRuntimeGarbage()
            notifyUser(ctx, "Memory", string.format("Purged %d items (freed %.1f MB)", res.cleaned or 0, res.freedMb or 0), 3, "active")
        end,
    }, {
        label = "Apply Server AFK",
        variant = "secondary",
        onClick = function()
            local sent = tonumber(TrainService.applyOptimalGameSettings()) or 0
            notifyUser(ctx, "AFK Settings", string.format("Applied %d setting(s)", sent), 2.5, sent > 0 and "active" or "amber")
        end,
    })
end

local function mountDiagPanel(v, p, ctx)
    local diagCard = p:addCard("Diagnostics & Verification", {})
    v.diagPara = diagCard:addParagraph("Build: " .. getBuildVersion(), { color = "text" })

    local verLabel = "Verify " .. getBuildVersion()
    diagCard:addPairedButtons({
        label = verLabel,
        variant = "primary",
        onClick = function()
            if not okVerify or type(VerifyV135) ~= "table" then
                notifyUser(ctx, verLabel, "verify_v135 unavailable", 3, "danger")
                return
            end
            notifyUser(ctx, verLabel, "Running verification suite...", 2.5, "info")
            task.spawn(function()
                local okCall, ok, summary = pcall(VerifyV135.run, buildVerifyServices(ctx))
                if not okCall then
                    notifyUser(ctx, verLabel, tostring(ok), 4, "danger")
                else
                    notifyUser(ctx, verLabel, tostring(summary), 4.5, ok and "active" or "amber")
                end
            end)
        end,
    }, {
        label = "Full Audit Probe",
        variant = "secondary",
        onClick = function()
            if not okVerify or type(VerifyV135) ~= "table" then
                notifyUser(ctx, "Audit Probe", "verify_v135 unavailable", 3, "danger")
                return
            end
            notifyUser(ctx, "Audit Probe", "Running read-only live probe...", 2.5, "info")
            task.spawn(function()
                local okCall, ok, summary = pcall(VerifyV135.runFullAuditProbe, buildVerifyServices(ctx))
                if not okCall then
                    notifyUser(ctx, "Audit Probe", tostring(ok), 4, "danger")
                else
                    notifyUser(ctx, "Audit Probe", tostring(summary), 4.5, ok and "active" or "amber")
                end
            end)
        end,
    })
    diagCard:addPairedButtons({
        label = "Dump Diag",
        variant = "secondary",
        onClick = function()
            local ok, res = Watcher.dumpNow()
            notifyUser(ctx, "Diagnostics", ok and ("Saved " .. tostring(res)) or tostring(res), 2.5, ok and "active" or "danger")
        end,
    }, {
        label = "Run Self-Test",
        variant = "secondary",
        onClick = function()
            local okCall, ok, summary = pcall(Watcher.runSelfTest, buildVerifyServices(ctx))
            notifyUser(ctx, "Self-Test", okCall and tostring(summary) or tostring(ok), 3.5, (okCall and ok) and "active" or "amber")
        end,
    })
    diagCard:addButton({
        label = "Copy Diag",
        variant = "secondary",
        onClick = function()
            local s = State.getAllStats() or {}
            local c = Registry.getDiscoveredCounts() or {}
            local summary = string.format(
                "SPTS %s | Rank=%s | TP=%s | Tokens=%s | Shards=%s | MQ=#%d | FS(%d) BT(%d) PP(%d) Mobs(%d)",
                getBuildVersion(),
                tostring(s.Rank),
                State.formatNumber(tonumber(s.TP) or 0),
                State.formatNumber(tonumber(s.Tokens) or 0),
                State.formatNumber(tonumber(s.Shards) or 0),
                tonumber(s.MainQuestNo) or 0,
                tonumber(c.fsAreas) or 0,
                tonumber(c.btAreas) or 0,
                tonumber(c.ppAreas) or 0,
                tonumber(c.monsterZones) or 0
            )
            local ok = Theme.copyText(summary)
            notifyUser(ctx, "Diagnostics", ok and "Copied summary" or "Clipboard unavailable", 2.5, ok and "active" or "amber")
        end,
    })

    local wdAcc = diagCard:addAccordion("Watchdog & Remote Bridge", true)
    wdAcc:addToggle("wh_auto_recover", { label = "Self-Healing Stall Watchdog" })
    wdAcc:addSlider("wh_stall_drop_pct", {
        label = "Stall Drop Threshold",
        min = 10,
        max = 95,
        step = 5,
        suffix = "%",
        visibleWhen = function() return Config.get("wh_auto_recover") == true end,
    })
    wdAcc:addSlider("wh_stall_min_sec", {
        label = "Stall Min Duration",
        min = 60,
        max = 1200,
        step = 30,
        suffix = "s",
        visibleWhen = function() return Config.get("wh_auto_recover") == true end,
    })
    wdAcc:addToggle("remote_cmd_bridge_enabled", { label = "Enable Remote Command Bridge" })
end

local function mountUniversalPanel(v, p, ctx, tools)
    local guardCard = p:addCard("Update Guard & Hot-Reload", {})
    guardCard:addToggle("u_update_guard_autopause", {
        label = "Update Guard Auto-Pause",
        default = true,
        configKey = "",
        onChange = function(val)
            pcall(UniversalDumper.setGuardSettings, { autoPause = (val == true) })
        end,
    })
    guardCard:addPairedButtons({
        label = "Run Full Dump",
        variant = "secondary",
        onClick = function()
            if UniversalDumper.isDumping() then
                notifyUser(ctx, "Dumper", "Dump already in progress", 2, "amber")
                return
            end
            notifyUser(ctx, "Dumper", "Starting full game dump...", 2.5, "info")
            task.spawn(function()
                local ok, res = pcall(UniversalDumper.runFullDump, function() end, {})
                notifyUser(ctx, "Dumper", ok and ("Dump complete: " .. tostring(res)) or tostring(res), 4, ok and "active" or "danger")
            end)
        end,
    }, {
        label = "GitHub Hot-Reload",
        variant = "primary",
        onClick = function()
            notifyUser(ctx, "Hot-Reload", "Checking latest SHA on GitHub...", 2, "info")
            task.spawn(function()
                local ok, msg = runGitHubHotReload(ctx)
                if not ok then
                    notifyUser(ctx, "Hot-Reload", tostring(msg), 3.5, "danger")
                end
            end)
        end,
    })

    local hopCard = p:addCard("Server Hop (Delta Key-Lock Safe)", {})
    hopCard:addParagraph("All hops route strictly through ServerHopService / TrainService.triggerServerHop so Delta Key-Lock is never bypassed.", { color = "muted" })
    hopCard:addToggle("surv_auto_rejoin", {
        label = "Auto-Rejoin on Disconnect",
        onChange = function(val) tools.setAutoRejoin(val) end,
    })
    hopCard:addPairedButtons({
        label = "Server Hop",
        variant = "secondary",
        onClick = function()
            TrainService.triggerServerHop("Manual System Hop", { isCrowdHop = false, fallbackMode = "Any" })
        end,
    }, {
        label = "Low-Pop Hop",
        variant = "primary",
        onClick = function()
            TrainService.triggerServerHop("Manual Low-Pop Hop", { isCrowdHop = false, fallbackMode = "Any Low-Pop" })
        end,
    })

    local moveCard = p:addCard("Lean Utilities (Sleep-When-Idle Stepped)", {})
    moveCard:addToggle("u_antisit", {
        label = "Anti-Sit",
        default = false,
        configKey = "",
        onChange = function(val) tools.setAntiSit(val) end,
    })
    moveCard:addToggle("u_prompt_reach", {
        label = "Extended Prompt Reach",
        default = false,
        configKey = "",
        onChange = function(val) tools.setPromptReach(val, tools.promptReachMult) end,
    })
    moveCard:addSlider("u_prompt_reach_mult", {
        label = "Prompt Reach Multiplier",
        min = 1.0,
        max = 4.0,
        step = 0.5,
        decimals = 1,
        suffix = "x",
        default = 2.0,
        configKey = "",
        visibleWhen = function() return tools.promptReach == true end,
        onChange = function(val) tools.setPromptReach(tools.promptReach, val) end,
    })
    moveCard:addToggle("u_noclip", {
        label = "Noclip (Stepped Sleep)",
        default = false,
        configKey = "",
        onChange = function(val) tools.setNoclip(val) end,
    })
    moveCard:addToggle("u_speed_enabled", {
        label = "WalkSpeed Override",
        default = false,
        configKey = "",
        onChange = function(val) tools.setSpeedEnabled(val, tools.walkSpeed) end,
    })
    moveCard:addSlider("u_speed_val", {
        label = "WalkSpeed",
        min = 16,
        max = 200,
        step = 2,
        default = 60,
        configKey = "",
        visibleWhen = function() return tools.speedEnabled == true end,
        onChange = function(val) tools.setSpeedEnabled(tools.speedEnabled, val) end,
    })
    moveCard:addToggle("u_jump_enabled", {
        label = "JumpPower Override",
        default = false,
        configKey = "",
        onChange = function(val) tools.setJumpEnabled(val, tools.jumpPower) end,
    })
    moveCard:addSlider("u_jump_val", {
        label = "JumpPower",
        min = 50,
        max = 250,
        step = 5,
        default = 100,
        configKey = "",
        visibleWhen = function() return tools.jumpEnabled == true end,
        onChange = function(val) tools.setJumpEnabled(tools.jumpEnabled, val) end,
    })
end

local function mountConfigPanel(v, p, ctx)
    local host = type(ctx) == "table" and (ctx.os or ctx.kernel) or nil
    local cfgCard = p:addCard("SPTS Config (spts.json)", {})
    cfgCard:addToggle("perf_auto_save", { label = "Auto-Save spts.json" })
    cfgCard:addToggle("ui_boot_collapsed", { label = "Start Collapsed (Headless Boot)" })
    cfgCard:addToggle("ui_mini_hud", {
        label = "Show Mini-HUD Pill",
        onChange = function(val)
            if host and host.miniHud and type(host.miniHud.setVisible) == "function" then
                host.miniHud:setVisible(val == true)
            end
        end,
    })
    cfgCard:addToggle("ui_expert_mode", { label = "Expert Mode" })
    local jsonBuf = ""
    cfgCard:addInput("cfg_json_io", {
        label = "JSON Export / Import Buffer",
        placeholder = "Paste JSON here to import...",
        configKey = "",
        onChange = function(val)
            jsonBuf = tostring(val or "")
        end,
    })
    cfgCard:addPairedButtons({
        label = "Export JSON",
        variant = "secondary",
        onClick = function()
            local okEnc, encoded = pcall(function()
                return HttpService:JSONEncode(Config.getAll())
            end)
            if okEnc and type(encoded) == "string" then
                jsonBuf = encoded
                local okCopy = Theme.copyText(encoded)
                notifyUser(ctx, "Config", okCopy and "Exported JSON to clipboard" or "Encoded JSON (clipboard N/A)", 2.5, "active")
            else
                notifyUser(ctx, "Config", "Export failed", 2.5, "danger")
            end
        end,
    }, {
        label = "Import JSON",
        variant = "secondary",
        onClick = function()
            local raw = jsonBuf
            if #raw == 0 then
                local clipFn = (type(_G.getclipboard) == "function") and _G.getclipboard or nil
                if clipFn then
                    local okC, clip = pcall(clipFn)
                    if okC and type(clip) == "string" then
                        raw = clip
                    end
                end
            end
            if #raw == 0 then
                notifyUser(ctx, "Config", "No JSON in buffer or clipboard", 2.5, "amber")
                return
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if not okDec or type(decoded) ~= "table" then
                notifyUser(ctx, "Config", "Invalid JSON payload", 2.5, "danger")
                return
            end
            for k, val in pairs(decoded) do
                Config.set(k, val)
            end
            Config.flushIfDirty(true)
            TelemetrySnapshot.invalidate()
            notifyUser(ctx, "Config", "Imported spts.json values", 3, "active")
        end,
    })
    cfgCard:addButton({
        label = "Reset Defaults",
        variant = "danger",
        onClick = function()
            local doReset = function()
                Config.reset()
                TelemetrySnapshot.invalidate()
                notifyUser(ctx, "Config", "Reset spts.json to defaults", 3, "amber")
            end
            if host and type(host.confirmAction) == "function" then
                host:confirmAction("Reset Defaults", "Reset all SPTS settings in spts.json to default values?", doReset)
            else
                doReset()
            end
        end,
    })

    local themeCard = p:addCard("Sovereign OS Theme & Keybinds", {})
    themeCard:addDropdown("sovereign_theme_accent", {
        label = "Theme Accent",
        options = THEME_PRESETS,
        default = "Obsidian Gold",
        configKey = "",
        onChange = function(val)
            if host and type(host.setThemeAccent) == "function" then
                host:setThemeAccent(tostring(val))
                notifyUser(ctx, "Theme", "Accent set to " .. tostring(val), 2, "gold")
            end
        end,
    })
    themeCard:addDropdown("sovereign_toggle_key", {
        label = "Toggle Deck Keybind",
        options = KEYBIND_NAMES,
        default = "RightShift",
        configKey = "",
        onChange = function(val)
            local kc = Enum.KeyCode[tostring(val)]
            if kc and type(ctx) == "table" and type(ctx.setToggleKeybind) == "function" then
                ctx.setToggleKeybind(kc)
                notifyUser(ctx, "Keybind", "Toggle Deck: " .. tostring(val), 2, "info")
            end
        end,
    })
    themeCard:addDropdown("sovereign_panic_key", {
        label = "Panic Keybind",
        options = KEYBIND_NAMES,
        default = "End",
        configKey = "",
        onChange = function(val)
            local kc = Enum.KeyCode[tostring(val)]
            if kc and type(ctx) == "table" and type(ctx.setPanicKeybind) == "function" then
                ctx.setPanicKeybind(kc)
                notifyUser(ctx, "Keybind", "Panic Hide/Pause: " .. tostring(val), 2, "danger")
            end
        end,
    })
end

-- --- Public API ---
function ViewSystem.createToolsController(ctx)
    return createToolsController(ctx)
end

function ViewSystem.mount(ws, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local tools = ctx.universalCtrl or createToolsController(ctx)
    local v = { tools = tools }
    ctx.viewSystem = v

    v.tabs = ws:addSegmentedTabs({
        { id = "health", label = "Health & Perf" },
        { id = "diag", label = "Diagnostics" },
        { id = "universal", label = "Universal Tools" },
        { id = "config", label = "Config & Theme" },
    }, {
        activeId = "health",
        onChange = function()
            ViewSystem.refresh(TelemetrySnapshot.get(), ctx)
        end,
    })

    mountHealthPanel(v, v.tabs:getPanel("health"), ctx, tools)
    mountDiagPanel(v, v.tabs:getPanel("diag"), ctx)
    mountUniversalPanel(v, v.tabs:getPanel("universal"), ctx, tools)
    mountConfigPanel(v, v.tabs:getPanel("config"), ctx)

    ViewSystem.refresh(TelemetrySnapshot.get({ force = true }), ctx)
    return v
end

function ViewSystem.refresh(snap, ctx)
    local v = type(ctx) == "table" and ctx.viewSystem or nil
    if not v or not v.tabs then
        return
    end
    local activeSub = v.tabs:getActive()
    if activeSub == "health" then
        refreshHealthSubView(v)
    elseif activeSub == "diag" then
        refreshDiagSubView(v)
    end
end

return ViewSystem
