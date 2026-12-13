-- --- Modules ---
local Config = require("config")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
local TrainService = require("services/train_service")
local UIHub = require("ui_hub")
local UniversalDumper = require("universal_dumper")
local UniversalTab = require("universal_tab")
local Theme = require("ui/theme")
local TabCommand = require("ui/tab_command")
local TabTraining = require("ui/tab_training")
local TabCombat = require("ui/tab_combat")
local TabSurvival = require("ui/tab_survival")
local TabProgression = require("ui/tab_progression")
local TabSystem = require("ui/tab_system")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Module ---
local UI = {
    hub = nil,
    universalCtrl = nil,
    tabChangedUnsub = nil,
    running = false,
}

local TAB_REFRESHERS = {
    Command = TabCommand.refresh,
    Training = TabTraining.refresh,
    Combat = TabCombat.refresh,
    Survival = TabSurvival.refresh,
    Progression = TabProgression.refresh,
    System = TabSystem.refresh,
}

-- --- Mini-HUD Helpers ---
local function updateMiniHud(ctx, perf)
    local pill = ctx.miniHudPill
    if not pill or Config.get("ui_mini_hud") ~= true then
        return
    end
    pcall(function()
        local fps = math.floor(tonumber(perf and perf.fps) or 0)
        local rawHp = tonumber(State.getHpPercent())
        local hpPct = Theme.isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
        local mode = tostring(State.activeMode or "Idle")
        local doing = tostring(State.doing or "Idle")
        local activeLabel = (doing ~= "" and doing ~= "Idle") and doing or mode

        local status = "idle"
        if State.paused == true or State.updateGuardPaused == true then
            status = "paused"
        elseif State.isEvading == true or State.isCombatRetreating == true then
            status = "retreat"
        elseif mode == "Combat" or mode == "Training" then
            status = "active"
        end
        if type(pill.setStatus) == "function" then
            pill:setStatus(status)
        end

        local line1 = string.format("%s | HP %d%% | %d FPS", activeLabel, hpPct, fps)
        local line2 = ""
        local pct = nil

        if mode == "Combat" then
            local gains = State.getSessionGains() or {}
            local elapsed = math.max(1, tonumber(gains.elapsedSec) or 1)
            local killHr = ((tonumber(gains.Kills) or 0) / elapsed) * 3600
            local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
            local shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or 0
            local zone = tostring(State.currentZone or "None")
            line2 = string.format("%s Kills/hr | +%s Shards/hr | %s", State.formatNumber(killHr), State.formatNumber(shardHr), zone)
            pct = hpPct
            if Config.get("cb_hunt_index_enabled") == true then
                local okIdx, idxTxt = pcall(CombatService.getHuntIndexTelemetryText)
                if okIdx and type(idxTxt) == "string" then
                    local done, total = string.match(idxTxt, "(%d+)/(%d+)")
                    if done and total and tonumber(total) > 0 then
                        pct = math.clamp((tonumber(done) / tonumber(total)) * 100, 0, 100)
                    end
                end
            end
        else
            local activeStat = select(1, TrainService.resolveTargetStat())
            local okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
            if okEta and type(eta) == "table" and eta.stat then
                local cur = tonumber(eta.current) or 0
                local req = math.max(1, tonumber(eta.req) or 1)
                local qPct = math.clamp((cur / req) * 100, 0, 100)
                local rateHr = math.max(0, (tonumber(eta.ratePerSec) or 0) * 3600)
                line2 = string.format(
                    "%s (%.0f%%) | +%s/hr | ETA %s",
                    tostring(eta.stat),
                    qPct,
                    State.formatNumber(rateHr),
                    tostring(eta.etaText or "?")
                )
                pct = qPct
            else
                local statKey = tostring(activeStat or "FS")
                local rateSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
                local rateHr = (Theme.isFiniteNum(rateSec) and rateSec > 0) and (rateSec * 3600) or 0
                line2 = string.format("%s | +%s/hr | %s", statKey, State.formatNumber(rateHr), tostring(State.currentZone or "Idle"))
            end
        end

        if type(pill.setText) == "function" then
            pill:setText(line1, line2)
        end
        if type(pill.setProgress) == "function" then
            pill:setProgress(pct)
        end
    end)
end

local function setupMiniHud(hub)
    local pill = hub:addDraggablePill("GENESIS SPTS | Booting...", "activity")
    if not pill then
        return nil
    end
    pill:setVisible(Config.get("ui_mini_hud") == true)
    if type(pill.setQuickActions) == "function" then
        pill:setQuickActions({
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
    return pill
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
        end
    end
    PerfService.setToggleSync(makeToggleSync())
    CombatService.setToggleSync(makeToggleSync())
    TrainService.setToggleSync(makeToggleSync())

    Watcher.setPerfMetaProvider(function()
        return {
            uiVisible = type(hub.isVisible) == "function" and hub:isVisible() or false,
            perf = PerfService.getStats(),
        }
    end)
end

local function attachUniversalTab(hub)
    local okUniv, univCtrl = pcall(function()
        return UniversalTab.attach(hub, {
            dumper = UniversalDumper,
            buildInfo = (okBi and type(BuildInfo) == "table") and BuildInfo or nil,
            onTiming = Watcher.recordTiming,
            fallbackWebhookUrl = function()
                return tostring(Config.get("wh_url") or "")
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
        PerfService.setUniversalController(univCtrl)
    end
end

local function attachSettingsTab(hub, onUnload)
    local settingsTab = hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "SPTS",
        description = "Themes, SaveManager Profiles, Autoload, Keybinds & Diagnostics",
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

local function refreshActiveTab(ctx, lastRefreshAt)
    local hub = ctx.hub
    if not hub or type(hub.isVisible) ~= "function" or not hub:isVisible() then
        return
    end
    local activeTab = (type(hub.getActiveTabName) == "function" and hub:getActiveTabName()) or "Command"
    local now = os.clock()
    local refresher = TAB_REFRESHERS[activeTab]
    if type(refresher) == "function" then
        pcall(refresher, ctx, now, lastRefreshAt)
    end
    syncCoreToggles(hub)
end

local function startLiveRefreshLoop(ctx)
    local lastRefreshAt = {}
    if ctx.hub and type(ctx.hub.onTabChanged) == "function" then
        UI.tabChangedUnsub = ctx.hub:onTabChanged(function()
            lastRefreshAt = {}
            refreshActiveTab(ctx, lastRefreshAt)
        end)
    end
    task.spawn(function()
        while UI.running and State.running do
            local t0 = os.clock()
            local perf = Watcher.getPerfSnapshot()
            updateMiniHud(ctx, perf)
            refreshActiveTab(ctx, lastRefreshAt)
            Watcher.recordTiming("ui_refresh", os.clock() - t0)
            task.wait(1.0)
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
        miniHudPill = setupMiniHud(hub),
        setLabelIfChanged = function(key, lbl, txt)
            if not lbl or type(lbl.SetText) ~= "function" or lastTexts[key] == txt then
                return
            end
            lastTexts[key] = txt
            pcall(lbl.SetText, lbl, txt)
        end,
    }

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
        attachUniversalTab(hub)

        splash:setStep(5, "Attaching Settings & SaveManager...")
        attachSettingsTab(hub, onUnload)
    end)
    splash:finish()
    if not okTabs then
        Watcher.recordAction("UI_ERR", "UI.init: " .. tostring(tabsErr))
    end

    hub:selectTab(ctx.commandTab)
    startLiveRefreshLoop(ctx)
end

function UI.destroy()
    UI.running = false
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
