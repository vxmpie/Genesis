-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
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
        local activeLabel = formatCompactActivity(doing, mode)

        local status = "idle"
        if State.paused == true or State.updateGuardPaused == true then
            status = "paused"
        elseif State.isEvading == true or State.isCombatRetreating == true then
            status = "retreat"
        elseif mode == "Combat" or string.sub(mode, 1, 5) == "Train" then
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
                label = "Cmd",
                onClick = function()
                    if type(hub.toggleCommandPalette) == "function" then
                        hub:toggleCommandPalette()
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
    return hub:createAfkOverlay({
        title = "GENESIS HUB",
        onWake = function()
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
end

local function updateAfkOverlay(ctx, perf)
    local ov = ctx.afkOverlay
    if not ov or type(ov.isVisible) ~= "function" or not ov:isVisible() then
        return
    end
    pcall(function()
        local mode = tostring(State.activeMode or "Idle")
        local doing = tostring(State.doing or "Idle")
        local statusTag, statusState = "ACTIVE", "active"
        if State.paused == true or State.updateGuardPaused == true then
            statusTag, statusState = "PAUSED", "paused"
        elseif State.isEvading == true or State.isCombatRetreating == true then
            statusTag, statusState = "RETREAT", "retreat"
        elseif mode == "Combat" or string.find(doing, "Blitz", 1, true) then
            statusTag, statusState = "BLITZ", "blitz"
        end
        local activeStat = select(1, TrainService.resolveTargetStat())
        local okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
        local goalLabel = "Active Goal"
        local pct, etaText = 0, "?"
        local rateText = "--"
        if mode == "Combat" then
            local shardSec = tonumber(State.getRollingRatePerSec("Shards")) or 0
            local shardHr = (Theme.isFiniteNum(shardSec) and shardSec > 0) and (shardSec * 3600) or 0
            rateText = string.format("+%s Shards/hr", State.formatNumber(shardHr))
            goalLabel = "Combat: " .. tostring(State.currentZone or "Mob Farm")
            pct = tonumber(State.getHpPercent()) or 0
            etaText = "Live"
        elseif okEta and type(eta) == "table" and eta.stat then
            local cur = tonumber(eta.current) or 0
            local req = math.max(1, tonumber(eta.req) or 1)
            pct = math.clamp((cur / req) * 100, 0, 100)
            etaText = tostring(eta.etaText or "?")
            goalLabel = string.format("%s (%s)", tostring(eta.questLabel or "Quest"), tostring(eta.stat))
            local rateHr = math.max(0, (tonumber(eta.ratePerSec) or 0) * 3600)
            rateText = string.format("+%s/hr", State.formatNumber(rateHr))
        else
            local statKey = tostring(activeStat or "FS")
            local rSec = tonumber(State.getRollingRatePerSec(statKey)) or 0
            local rHr = (Theme.isFiniteNum(rSec) and rSec > 0) and (rSec * 3600) or 0
            rateText = string.format("%s +%s/hr", statKey, State.formatNumber(rHr))
        end
        local gains = State.getSessionGains() or {}
        local gainsText = string.format(
            "Kills +%s | Shards +%s\nTP +%s",
            State.formatNumber(tonumber(gains.Kills) or 0),
            State.formatNumber(tonumber(gains.Shards) or 0),
            State.formatNumber(tonumber(gains.TP) or 0)
        )
        local rawHp = tonumber(State.getHpPercent())
        local hpPct = Theme.isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
        local fps = math.floor(tonumber(perf and perf.fps) or 0)
        local ram = math.floor(tonumber(perf and perf.ramMB) or 0)
        local sysText = string.format(
            "HP %d%% | Deaths %d\nHops %d | %d FPS | %dMB",
            hpPct,
            tonumber(State.deaths) or 0,
            tonumber(State.hopCount) or 0,
            fps,
            ram
        )
        ov:update({
            statusTag = statusTag,
            statusState = statusState,
            mode = (doing ~= "" and doing ~= "Idle") and doing or mode,
            zoneLine = string.format("Zone: %s | Target: %s", tostring(State.currentZone or "None"), tostring(State.combatTarget or "None")),
            trace = "Trace: " .. TabCommand.resolveDecisionTrace(),
            goalLabel = goalLabel,
            progressPct = pct,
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
        { id = "mode_best_afk", title = "Mode: Best AFK Farm", subtitle = "Optimal endgame AFK farm, stealth, overclock & ROI", category = "Mode", keywords = "best afk farm preset optimal endgame", run = function() TabCommand.applyPreset(hub, ctx, "best_afk_farm") end },
        { id = "mode_quest", title = "Mode: Quest Pilot", subtitle = "Auto-route training to main quest priority", category = "Mode", keywords = "quest pilot auto train", run = function() TabCommand.applyPreset(hub, ctx, "quest_pilot") end },
        { id = "mode_blitz", title = "Mode: Shard Blitz", subtitle = "Sweep all safe mob zones with dumbbell", category = "Mode", keywords = "shard blitz mob combat", run = function() TabCommand.applyPreset(hub, ctx, "shard_blitz") end },
        { id = "mode_bt", title = "Mode: BT Death-Train", subtitle = "High-risk BT chain ladder training", category = "Mode", keywords = "bt death train body toughness", run = function() TabCommand.applyPreset(hub, ctx, "bt_death") end },
        { id = "mode_index", title = "Mode: Hunt Index", subtitle = "Auto-hunt lowest incomplete index set", category = "Mode", keywords = "hunt index collection", run = function() TabCommand.applyPreset(hub, ctx, "hunt_index") end },
        { id = "mode_potato", title = "Mode: Potato Stealth", subtitle = "Extreme AFK, VFX nuke, invis & anti-rejoin", category = "Mode", keywords = "potato stealth afk low fps", run = function() TabCommand.applyPreset(hub, ctx, "potato_stealth") end },
        { id = "act_pause", title = "Pause / Resume All", subtitle = "Toggle automation loops", category = "Action", keywords = "pause resume stop start", run = function() togglePauseAll(hub) end },
        { id = "act_panic", title = "Panic SafeZone", subtitle = "Warp to SafeZone and pause all", category = "Action", keywords = "panic safezone flee evade", run = function() TrainService.panicSafeZone(); Config.set("pause_all", true); State.setPaused(true) end },
        { id = "act_hop", title = "Low-Pop Server Hop", subtitle = "Hop to a smaller public server", category = "Action", keywords = "server hop low pop", run = function() TrainService.triggerServerHop("Command Palette Hop") end },
        { id = "act_afk", title = "Toggle OLED AFK Screen", subtitle = "Show or hide ultra-low overhead overlay", category = "Action", keywords = "oled afk overlay 3d screen", run = function() if ctx.afkOverlay then ctx.afkOverlay:setVisible(not ctx.afkOverlay:isVisible()) end end },
        { id = "act_claim_main", title = "Claim Sath Main Quest", subtitle = "Attempt to claim main quest reward", category = "Action", keywords = "claim sath main quest", run = function() QuestService.claimMainNow(true) end },
        { id = "act_claim_dw", title = "Claim Daily & Weekly", subtitle = "Claim ready DLQ and WLQ rewards", category = "Action", keywords = "claim daily weekly quest dlq wlq", run = function() QuestService.claimDailyNow(); QuestService.claimWeeklyNow() end },
        { id = "act_equip_best", title = "Equip Best Gear", subtitle = "Auto-equip highest multiplier gear", category = "Action", keywords = "equip best gear wing armor", run = function() GearService.equipBestNow() end },
        { id = "act_selftest", title = "Run Live Self-Test", subtitle = "Execute Watcher diagnostics suite", category = "Action", keywords = "self test diagnostics debug", run = function() Watcher.runSelfTest({ State = State, Registry = Registry, Config = Config, TrainService = TrainService, CombatService = CombatService, RepService = RepService, QuestService = QuestService, UpgradeService = UpgradeService, GearService = GearService, KillLogService = KillLogService, RadarService = RadarService, PerfService = PerfService, getChromeDiagnostics = function() return hub:getChromeDiagnostics() end }) end },
        { id = "act_refresh", title = "Refresh Discovery", subtitle = "Re-scan live SPTS modules & Workspace", category = "Action", keywords = "refresh discovery rescan registry", run = function() Registry.refresh(); State.requestDataRefresh() end },
        { id = "tp_safe", title = "TP: SafeZone", subtitle = "Teleport inside SafeZone shield", category = "Teleport", keywords = "tp teleport safezone", run = function() Movement.tpToSafeZone() end },
        { id = "tp_sky", title = "TP: Sky Perch", subtitle = "In-bounds high-altitude evade perch", category = "Teleport", keywords = "tp teleport sky perch", run = function() Movement.tpToSkyPerch() end },
        { id = "tp_outside", title = "TP: Outside SafeZone", subtitle = "Step outside for Rank/Token ticks", category = "Teleport", keywords = "tp teleport outside safezone", run = function() Movement.tpToOutsideSafeZone() end },
        { id = "tp_frost", title = "TP: Frost Wraith", subtitle = "Warp to Frost Wraith event NPC", category = "Teleport", keywords = "tp teleport frost wraith npc", run = function() QuestService.tpToSpecialNpc("FrostWraith") end },
        { id = "tp_demon", title = "TP: Demon Broker", subtitle = "Warp to Demon Broker event NPC", category = "Teleport", keywords = "tp teleport demon broker npc", run = function() QuestService.tpToSpecialNpc("DemonBroker") end },
    }
    pcall(function()
        for _, statKey in ipairs({ "FS", "BT", "PP" }) do
            local bestArea = nil
            for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
                if area.part and Registry.canUseTrainingArea(area, statKey) then
                    bestArea = area
                end
            end
            if bestArea then
                table.insert(cmds, {
                    id = "tp_top_" .. string.lower(statKey),
                    title = "TP: Top " .. statKey .. " Area",
                    subtitle = tostring(bestArea.label or bestArea.name or statKey),
                    category = "Teleport",
                    keywords = "tp teleport top " .. string.lower(statKey) .. " " .. tostring(bestArea.name or ""),
                    run = function()
                        local cf, useSky = Registry.computeSafeStandCFrame(bestArea.part, statKey)
                        if cf then
                            Movement.tpTo(cf, { skyPlatform = useSky })
                        end
                    end,
                })
            end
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

local function patchObsidianAutoloadSteps(hub, targetSteps)
    local autoloadPath = "GenesisHub/settings/SPTS/autoload.txt"
    if type(isfile) ~= "function" or type(readfile) ~= "function" or not isfile(autoloadPath) then
        return
    end
    local okName, rawName = pcall(readfile, autoloadPath)
    local profileName = (okName and type(rawName) == "string") and rawName:match("^%s*(.-)%s*$") or ""
    if profileName == "" or profileName == "none" then
        return
    end
    local profilePath = "GenesisHub/settings/SPTS/" .. profileName .. ".json"
    if not isfile(profilePath) then
        return
    end
    local patched = false
    if type(writefile) == "function" then
        local okJson, rawJson = pcall(readfile, profilePath)
        if okJson and type(rawJson) == "string" and #rawJson > 0 then
            local okDec, decoded = pcall(function()
                return game:GetService("HttpService"):JSONDecode(rawJson)
            end)
            if okDec and type(decoded) == "table" and type(decoded.objects) == "table" then
                local found = false
                if type(decoded.objects.tr_bt_chain_overclock_steps) == "table" then
                    decoded.objects.tr_bt_chain_overclock_steps.value = targetSteps
                    found = true
                elseif decoded.objects.tr_bt_chain_overclock_steps ~= nil then
                    decoded.objects.tr_bt_chain_overclock_steps = targetSteps
                    found = true
                else
                    for _, item in ipairs(decoded.objects) do
                        if type(item) == "table" and item.idx == "tr_bt_chain_overclock_steps" then
                            item.value = targetSteps
                            found = true
                        end
                    end
                end
                if found then
                    local okEnc, encoded = pcall(function()
                        return game:GetService("HttpService"):JSONEncode(decoded)
                    end)
                    if okEnc and type(encoded) == "string" then
                        local okWrite = pcall(writefile, profilePath, encoded)
                        patched = okWrite == true
                    end
                end
            end
        end
    end
    if (not patched) and hub and hub.SaveManager and type(hub.SaveManager.Save) == "function" then
        pcall(function()
            hub.SaveManager:Save(profileName)
        end)
    end
end

local function syncAutoloadMigrations(hub)
    if Config.get("_v582_climber_steps_synced") == true then
        return
    end
    task.delay(1.0, function()
        if not (UI.running and State.running) then
            return
        end
        if Config.get("_v582_climber_steps_synced") == true then
            return
        end
        local curSteps = tonumber(Config.get("tr_bt_chain_overclock_steps"))
        local optSteps = (hub and hub.Options and hub.Options.tr_bt_chain_overclock_steps)
            and tonumber(hub.Options.tr_bt_chain_overclock_steps.Value)
            or nil
        if curSteps == 1 or curSteps == 2 or optSteps == 1 or optSteps == 2 then
            Config.set("tr_bt_chain_overclock_steps", 4)
            if hub and hub.Options and hub.Options.tr_bt_chain_overclock_steps and hub.Options.tr_bt_chain_overclock_steps.SetValue then
                pcall(function()
                    hub.Options.tr_bt_chain_overclock_steps:SetValue(4)
                end)
            end
            patchObsidianAutoloadSteps(hub, 4)
        end
        Config.set("_v582_climber_steps_synced", true)
        Config.flushIfDirty(true)
    end)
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
        local lastAfkAt = 0
        while UI.running and State.running do
            local mainVisible = ctx.hub and type(ctx.hub.isVisible) == "function" and ctx.hub:isVisible() == true
            local miniVisible = ctx.miniHudPill ~= nil and Config.get("ui_mini_hud") == true
            local afkVisible = ctx.afkOverlay and type(ctx.afkOverlay.isVisible) == "function" and ctx.afkOverlay:isVisible() == true
            if mainVisible or miniVisible or afkVisible then
                local t0 = os.clock()
                local perf = Watcher.getPerfSnapshot()
                if miniVisible then
                    updateMiniHud(ctx, perf)
                end
                if mainVisible then
                    refreshActiveTab(ctx, lastRefreshAt)
                end
                if afkVisible and (t0 - lastAfkAt) >= 2.0 then
                    lastAfkAt = t0
                    updateAfkOverlay(ctx, perf)
                end
                Watcher.recordTiming("ui_refresh", os.clock() - t0)
            end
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
        afkOverlay = setupAfkOverlay(hub),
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
        syncAutoloadMigrations(hub)
    end)
    splash:finish()
    if not okTabs then
        Watcher.recordAction("UI_ERR", "UI.init: " .. tostring(tabsErr))
    end

    registerQuickCommands(hub, ctx)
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
