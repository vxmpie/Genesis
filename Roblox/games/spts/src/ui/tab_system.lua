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
local WebhookService = require("services/webhook_service")
local Theme = require("ui/theme")

-- --- Module ---
local TabSystem = {}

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

function TabSystem.formatAutoStartRichText()
    local st = State.getAutoStartStatus()
    if st.activeForSPTS then
        return string.format('<font color="#34D399"><b>24/7 Auto-Start:</b> %s (%s)</font>', Theme.escapeRichText(st.mode), Theme.escapeRichText(st.detail))
    end
    return string.format('<font color="#F87171"><b>24/7 Auto-Start:</b> %s (%s)</font>', Theme.escapeRichText(st.mode), Theme.escapeRichText(st.detail))
end

-- --- Sub-Builders ---
local function buildPerfAfkBox(ctx, tab)
    local hub = ctx.hub
    local perfBox = hub:addLeftGroupbox(tab, "Performance & AFK", "cpu")
    Theme.addToggle(perfBox, "perf_vfx_nuke", "SPTS Effects Cleaner", "Clear Workspace.Effects visual beams on spawn", function(val)
        PerfService.applyVfxNuke(val)
    end)
    Theme.addToggle(perfBox, "perf_hide_drop_vfx", "Hide DropVFX & XP", "Clear Workspace DropVFX clones and hide real XP frames", function(val)
        PerfService.applyHideDropVfx(val)
    end)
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
    Theme.addToggle(perfBox, "perf_auto_save", "Auto-Save spts.json", "Automatically save GenesisHub/settings/spts.json on changes")

    hub:addPairedButtons(perfBox, {
        Text = "Wake 3D",
        Tooltip = "Restore 3D viewport rendering and close OLED AFK screen",
        Func = function()
            Config.set("perf_3d_disabled", false)
            PerfService.set3dRenderDisabled(false)
            if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
                ctx.afkOverlay:setVisible(false)
            end
            local tog = hub.Toggles and hub.Toggles.perf_3d_disabled
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, false)
            end
            hub:notify("Render", "3D Rendering restored", 2, "check")
        end,
    }, {
        Text = "AFK Screen",
        Tooltip = "Toggle OLED AFK Command Screen overlay manually",
        Func = function()
            if ctx.afkOverlay and type(ctx.afkOverlay.setVisible) == "function" then
                local nextVis = not ctx.afkOverlay:isVisible()
                ctx.afkOverlay:setVisible(nextVis)
            end
        end,
    })
end

local function buildWebhookSubTab(ctx, box)
    local hub = ctx.hub
    Theme.addToggle(box, "wh_enabled", "Scheduled Webhook", "Send periodic session stats embed to Discord")
    box:AddInput("wh_url", {
        Default = tostring(Config.get("wh_url") or ""),
        Text = "Discord Webhook URL",
        Finished = true,
        Callback = function(val)
            Config.set("wh_url", tostring(val))
        end,
    })
    Theme.addSlider(box, "wh_interval_min", "Summary Interval", 10, 180, 0, " min")
    Theme.addToggle(box, "wh_rare_drop", "Alert Rank & Gear Drops", "Send instant alert on Rank change or new gear drops")
    Theme.addToggle(box, "wh_stall_alert_enabled", "Alert Rate Drop / Stall", "Send Discord alert if active training rate drops or stalls")
    Theme.addToggle(box, "wh_milestone_alert_enabled", "Alert Major Milestones", "Send Discord alert on training mode switches, quests, ranks, and multiplier upgrades")
    hub:addPairedButtons(box, {
        Text = "Send Test",
        Tooltip = "Send test webhook embed",
        Func = function()
            local ok, err = WebhookService.sendTest()
            hub:notify("Webhook", ok and "Test webhook queued" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Send Now",
        Tooltip = "Send session summary embed now",
        Func = function()
            local ok, err = WebhookService.sendSummaryNow(Watcher.getPerfSnapshot().fps)
            hub:notify("Webhook", ok and "Summary embed queued" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    })
end

local function buildDiagnosticsSubTab(ctx, box)
    local hub = ctx.hub
    ctx.dashSystemLabel = Theme.enableRichText(box:AddLabel({
        Text = TabSystem.formatSystemRichText(),
        DoesWrap = true,
    }))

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
                "SPTS v5 | Rank=%s | TP=%s | Tokens=%s | Shards=%s | MQ=#%d | FS(%d) BT(%d) PP(%d) Mobs(%d) W(%d) DB(%d) CH(%d) Packs(%d) Shop(%d)",
                tostring(s.Rank), State.formatNumber(s.TP), State.formatNumber(s.Tokens), State.formatNumber(s.Shards),
                tonumber(s.MainQuestNo) or 0, c.fsAreas, c.btAreas, c.ppAreas, c.monsterZones, c.legWeights, c.dumbbells, c.chains, c.packs, c.shopItems
            )
            local ok = Theme.copyText(summary)
            hub:notify("Diagnostics", ok and "Copied summary to clipboard" or "Clipboard unavailable", 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Save JSON",
        Tooltip = "Save GenesisHub/settings/spts.json now",
        Func = function()
            local ok = Config.save()
            hub:notify("Config", ok and "Saved spts.json" or "Save failed", 2, ok and "check" or "alert-triangle")
        end,
    })

    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end

    ctx.autoStartLabel = Theme.enableRichText(box:AddLabel({
        Text = TabSystem.formatAutoStartRichText(),
        DoesWrap = true,
    }))
    hub:addPairedButtons(box, {
        Text = "Auto: SPTS",
        Tooltip = "Set autostart.json to SPTS (This Game)",
        Func = function()
            local ok = State.setAutoStart("This Game")
            ctx.setLabelIfChanged("autoStart", ctx.autoStartLabel, TabSystem.formatAutoStartRichText())
            hub:notify("Auto-Start", ok and "Set autostart.json to SPTS" or "Failed to write autostart.json", 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Auto: All",
        Tooltip = "Set autostart.json to All Games",
        Func = function()
            local ok = State.setAutoStart("All Games")
            ctx.setLabelIfChanged("autoStart", ctx.autoStartLabel, TabSystem.formatAutoStartRichText())
            hub:notify("Auto-Start", ok and "Set autostart.json to All Games" or "Failed to write autostart.json", 3, ok and "check" or "alert-triangle")
        end,
    })
end

-- --- Public API ---
function TabSystem.build(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("System", "cpu")
    ctx.systemTab = tab

    Theme.safeSection(hub, Watcher, "System/PerfAfk", function()
        buildPerfAfkBox(ctx, tab)
    end)

    local rightTabbox = hub:addRightTabbox(tab, "Telemetry & Debug")
    local whBox = (rightTabbox and rightTabbox:AddTab("Webhook")) or hub:addRightGroupbox(tab, "Webhook", "bell")
    local diagBox = (rightTabbox and rightTabbox:AddTab("Debug")) or hub:addRightGroupbox(tab, "Debug", "terminal")

    Theme.safeSection(hub, Watcher, "System/Webhook", function()
        buildWebhookSubTab(ctx, whBox)
    end)
    Theme.safeSection(hub, Watcher, "System/Debug", function()
        buildDiagnosticsSubTab(ctx, diagBox)
    end)
end

function TabSystem.refresh(ctx, now, lastRefreshAt)
    if (now - (lastRefreshAt["sysTier2"] or 0)) >= 2.0 then
        lastRefreshAt["sysTier2"] = now
        if ctx.dashSystemLabel and Theme.isLabelVisible(ctx.dashSystemLabel) then
            local ok, txt = pcall(TabSystem.formatSystemRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("dashSystem", ctx.dashSystemLabel, txt)
            end
        end
    end

    if (now - (lastRefreshAt["sysTier3"] or 0)) >= 4.0 then
        lastRefreshAt["sysTier3"] = now
        if ctx.autoStartLabel and Theme.isLabelVisible(ctx.autoStartLabel) then
            local ok, txt = pcall(TabSystem.formatAutoStartRichText)
            if ok and type(txt) == "string" then
                ctx.setLabelIfChanged("autoStart", ctx.autoStartLabel, txt)
            end
        end
    end
end

return TabSystem
