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
local WebhookService = require("services/webhook_service")
local UIHub = require("ui_hub")
local UniversalDumper = require("universal_dumper")
local UniversalTab = require("universal_tab")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Module ---
local UI = {
    hub = nil,
    universalCtrl = nil,
    running = false,
}

-- --- UI Helpers ---
local function enableRichText(label)
    if type(label) == "table" and label.TextLabel and typeof(label.TextLabel) == "Instance" then
        pcall(function()
            label.TextLabel.RichText = true
        end)
    end
    return label
end

local function isLabelVisible(labelObj)
    local tl = type(labelObj) == "table" and labelObj.TextLabel or nil
    if not tl or typeof(tl) ~= "Instance" or not tl:IsA("GuiObject") then
        return false
    end
    local cur = tl
    while cur and not cur:IsA("ScreenGui") do
        if cur:IsA("GuiObject") and not cur.Visible then
            return false
        end
        cur = cur.Parent
    end
    return true
end

local function cleanMultiMap(val)
    local out = {}
    if type(val) ~= "table" then
        return out
    end
    for k, v in pairs(val) do
        if type(k) == "string" and v == true then
            out[k] = true
        elseif type(k) == "number" and type(v) == "string" then
            out[v] = true
        end
    end
    return out
end

local function multiMapToArray(map)
    local arr = {}
    if type(map) ~= "table" then
        return arr
    end
    for k, v in pairs(map) do
        if type(k) == "string" and v == true then
            table.insert(arr, k)
        elseif type(k) == "number" and type(v) == "string" then
            table.insert(arr, v)
        end
    end
    table.sort(arr)
    return arr
end

local function findOptionByPattern(opts, targetId, pattern)
    if type(opts) ~= "table" or #opts == 0 then
        return nil
    end
    local want = tonumber(targetId)
    if want ~= nil then
        for _, opt in ipairs(opts) do
            local matched = tonumber(string.match(tostring(opt), pattern))
            if matched == want then
                return opt
            end
        end
    end
    return opts[1]
end

local function copyText(str)
    local fn = setclipboard or toclipboard or (Clipboard and Clipboard.set)
    if type(fn) ~= "function" then
        return false
    end
    return pcall(fn, tostring(str or ""))
end

local toggleSyncGuard = false

local function syncMutuallyExclusiveToggles(hub, activeKey, conflictKeys)
    if toggleSyncGuard then
        return
    end
    toggleSyncGuard = true
    for _, k in ipairs(conflictKeys) do
        Config.set(k, false)
        local t = hub and hub.Toggles and hub.Toggles[k]
        if t and type(t.SetValue) == "function" then
            pcall(t.SetValue, t, false)
        end
    end
    toggleSyncGuard = false
end

local function addToggle(box, idx, text, tooltip, onChange)
    if not box then
        return nil
    end
    return box:AddToggle(idx, {
        Text = text,
        Default = Config.get(idx) == true,
        Tooltip = tooltip,
        Callback = function(val)
            Config.set(idx, val == true)
            if onChange then
                onChange(val == true)
            end
        end,
    })
end

local function addSlider(box, idx, text, minVal, maxVal, rounding, suffix, onChange, tooltip)
    if not box then
        return nil
    end
    local def = math.clamp(tonumber(Config.get(idx)) or minVal, minVal, maxVal)
    return box:AddSlider(idx, {
        Text = text,
        Default = def,
        Min = minVal,
        Max = maxVal,
        Rounding = rounding or 0,
        Suffix = suffix or "",
        Compact = false,
        Tooltip = tooltip,
        Callback = function(val)
            local num = tonumber(val) or minVal
            Config.set(idx, num)
            if onChange then
                onChange(num)
            end
        end,
    })
end

local function escapeRichText(str)
    local s = tostring(str or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    return s
end

local function formatQuestEtaLine()
    local okEta, eta = pcall(QuestService.getActiveTrainingEta)
    if not okEta or type(eta) ~= "table" then
        return "Quest Goal: All active prioritized goals met"
    end
    local qType = escapeRichText(eta.questLabel or eta.questType or "Quest")
    if not eta.stat then
        return string.format("Quest Goal: [%s] %s", qType, escapeRichText(eta.etaText or "Mob Kills"))
    end
    local rateHr = (tonumber(eta.ratePerSec) or 0) * 3600
    return string.format(
        "Quest Goal: [%s] %s %s / %s | Rate: %s/h | ETA: %s",
        qType,
        escapeRichText(eta.stat),
        State.formatNumber(eta.current),
        State.formatNumber(eta.req),
        State.formatNumber(rateHr),
        escapeRichText(eta.etaText or "Calculating...")
    )
end

local function isFiniteNum(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function formatDashStatusRichText()
    local statusPill
    if State.updateGuardPaused == true then
        statusPill = '<font color="#F87171"><b>[UPDATE PAUSE]</b></font>'
    elseif State.paused == true then
        statusPill = '<font color="#F87171"><b>[PAUSED]</b></font>'
    elseif State.isEvading == true or State.isCombatRetreating == true then
        statusPill = '<font color="#F87171"><b>[RETREATING]</b></font>'
    else
        statusPill = '<font color="#4ADE80"><b>[ACTIVE]</b></font>'
    end

    local doing = escapeRichText(State.doing or "Idle")
    local zoneParts = {}
    local curZone = tostring(State.currentZone or "")
    local curTarget = tostring(State.combatTarget or "")
    if #curZone > 0 and curZone ~= "None" then
        table.insert(zoneParts, "Zone: " .. escapeRichText(curZone))
    end
    if #curTarget > 0 and curTarget ~= "None" then
        table.insert(zoneParts, "Target: " .. escapeRichText(curTarget))
    end
    local zoneLine = #zoneParts > 0
        and table.concat(zoneParts, " | ")
        or '<font color="#9CA3AF">Zone: Idle</font>'

    local rawHp = tonumber(State.getHpPercent())
    local hpPct = isFiniteNum(rawHp) and math.clamp(math.floor(rawHp + 0.5), 0, 100) or 100
    local hpColor = hpPct >= 60 and "#4ADE80" or (hpPct >= 30 and "#F5B82E" or "#F87171")
    local deaths = tonumber(State.deaths) or 0
    local dodges = (tonumber(State.proxDodgeCount) or 0)
        + (tonumber(State.uiDodgeCount) or 0)
        + (tonumber(State.mobDodgeCount) or 0)
    local healthLine = string.format(
        '<font color="%s">HP %d%%</font> | Deaths %d | Dodges %d',
        hpColor,
        hpPct,
        deaths,
        dodges
    )

    return string.format("%s %s\n%s\n%s", statusPill, doing, zoneLine, healthLine)
end

local function formatDashQuestEtaRichText()
    local activeStat = select(1, TrainService.resolveTargetStat())
    local okEta, eta = pcall(QuestService.getActiveTrainingEta, activeStat)
    local lines = {}
    if okEta and type(eta) == "table" then
        local qLabel = escapeRichText(eta.questLabel or eta.questType or "Quest")
        local cur = tonumber(eta.current) or 0
        local req = tonumber(eta.req) or 0
        local pct = req > 0 and math.clamp((cur / req) * 100, 0, 100) or 100
        if eta.stat then
            table.insert(lines, string.format(
                '<font color="#60A5FA"><b>%s (%s)</b></font>: %s / %s (%.1f%%)',
                qLabel,
                escapeRichText(eta.stat),
                State.formatNumber(cur),
                State.formatNumber(req),
                pct
            ))
            local rawRate = (tonumber(eta.ratePerSec) or 0) * 3600
            local rateHr = isFiniteNum(rawRate) and math.max(0, rawRate) or 0
            table.insert(lines, string.format(
                '<font color="#F5B82E"><b>Live (45s): +%s/hr | ETA: %s</b></font>',
                State.formatNumber(rateHr),
                escapeRichText(eta.etaText or "Calculating...")
            ))
        else
            table.insert(lines, string.format('<font color="#60A5FA"><b>%s</b></font>', qLabel))
            table.insert(lines, string.format('<font color="#F5B82E"><b>Goal: %s</b></font>', escapeRichText(eta.etaText or "Mob Kills")))
        end
    else
        table.insert(lines, '<font color="#4ADE80"><b>All prioritized quest goals met</b></font>')
    end

    local okReady, isReady = pcall(QuestService.isMainQuestReady)
    if okReady and isReady == true then
        table.insert(lines, '<font color="#4ADE80"><b>Main Quest: [READY TO CLAIM]</b></font>')
    else
        local okMq, mqTargets = pcall(QuestService.getMainQuestTargets)
        local remParts = {}
        if okMq and type(mqTargets) == "table" then
            for _, t in ipairs(mqTargets) do
                if t.met ~= true then
                    table.insert(remParts, string.format(
                        "%s %s/%s",
                        escapeRichText(t.statCode or t.name or "?"),
                        State.formatNumber(t.current),
                        State.formatNumber(t.req)
                    ))
                end
            end
        end
        if #remParts > 0 then
            table.insert(lines, "Main: " .. table.concat(remParts, " | "))
        else
            table.insert(lines, '<font color="#9CA3AF">Main: Complete / Loading</font>')
        end
    end

    return table.concat(lines, "\n")
end

local function formatDashCharacterRichText()
    local s = State.getAllStats() or {}
    local rawDmg = tonumber(State.getDamageMultiplier())
    local dmgMult = isFiniteNum(rawDmg) and rawDmg or 1
    local tc = State.getTimeCoinInfo() or {}
    local tcLine = tc.loaded
        and string.format(
            "Time Coins: %s (+%d/hr, next ~%dm)",
            State.formatNumber(tc.coins),
            tonumber(tc.coinsPerHour) or 0,
            tonumber(tc.nextCoinMin) or 0
        )
        or "Time Coins: Syncing..."
    return string.format(
        '<font color="#F5B82E"><b>TP %s | %s | DMG x%s</b></font>\nFS: %s | BT: %s | PP: %s\nMS: %s | JF: %s\nTokens: %s | Shards: %s\n%s',
        State.formatNumber(s.TP),
        escapeRichText(s.Rank or "Unknown"),
        State.formatNumber(dmgMult),
        State.formatNumber(s.FS),
        State.formatNumber(s.BT),
        State.formatNumber(s.PP),
        State.formatNumber(s.MS),
        State.formatNumber(s.JF),
        State.formatNumber(s.Tokens),
        State.formatNumber(s.Shards),
        escapeRichText(tcLine)
    )
end

local function formatDashSessionEventRichText()
    local gains = State.getSessionGains() or {}
    local rawElapsed = tonumber(gains.elapsedSec)
    local elapsedSec = (isFiniteNum(rawElapsed) and rawElapsed > 0) and rawElapsed or 1
    local hours = elapsedSec / 3600
    local uptime = State.formatDuration(elapsedSec)
    local activeStat = State.activeTrainStat
    local gainParts = {}
    for _, k in ipairs({ "FS", "BT", "PP", "MS", "JF", "Tokens", "Shards" }) do
        local g = tonumber(gains[k])
        if isFiniteNum(g) and g > 0 then
            local avgHr = g / hours
            local avgStr = isFiniteNum(avgHr) and State.formatNumber(avgHr) or "0"
            local entry = string.format("%s: +%s (Avg %s/hr)", k, State.formatNumber(g), avgStr)
            if activeStat == k then
                local liveSec = tonumber(State.getRollingRatePerSec(k))
                local liveHr = (isFiniteNum(liveSec) and liveSec > 0) and (liveSec * 3600) or 0
                if isFiniteNum(liveHr) and liveHr > 0 then
                    entry = entry .. string.format(" | Live: +%s/hr", State.formatNumber(liveHr))
                end
            end
            table.insert(gainParts, escapeRichText(entry))
        end
    end
    local totalKills = tonumber(gains.Kills)
    if isFiniteNum(totalKills) and totalKills > 0 then
        local killAvg = totalKills / hours
        local killAvgStr = isFiniteNum(killAvg) and string.format("%.1f", killAvg) or "0.0"
        table.insert(gainParts, escapeRichText(string.format("Kills: +%d (Avg %s/hr)", math.floor(totalKills), killAvgStr)))
    end
    local gainsLine = #gainParts > 0
        and table.concat(gainParts, "\n")
        or '<font color="#9CA3AF">No gains yet</font>'

    local snap = Registry.getLiveEventsSnapshot() or {}
    local evList = snap.activeEvents or {}
    local evTag = #evList > 0
        and string.format("Event: %s (LIVE)", escapeRichText(table.concat(evList, ", ")))
        or "Event: None"
    local qParts = {}
    for _, q in ipairs(snap.quests or {}) do
        local pct = tonumber(q.readinessPct) or 0
        if q.done == true then
            table.insert(qParts, string.format("%s [DONE]", escapeRichText(q.name or q.id)))
        elseif q.allMet == true then
            table.insert(qParts, string.format('<font color="#4ADE80">%s %.1f%% [READY]</font>', escapeRichText(q.name or q.id), pct))
        else
            table.insert(qParts, string.format("%s %.1f%% [Locked]", escapeRichText(q.name or q.id), pct))
        end
    end
    local evLine = #qParts > 0 and (evTag .. " | " .. table.concat(qParts, ", ")) or evTag

    return string.format(
        '<font color="#60A5FA"><b>Session Summary (Since Reset)</b></font> | Uptime: <b>%s</b>\n%s\n%s',
        escapeRichText(uptime),
        gainsLine,
        evLine
    )
end

local function formatDashSystemRichText()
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

local function formatAutoStartRichText()
    local st = State.getAutoStartStatus()
    if st.activeForSPTS then
        return string.format('<font color="#4ADE80"><b>24/7 Auto-Start:</b> %s (%s)</font>', escapeRichText(st.mode), escapeRichText(st.detail))
    end
    return string.format('<font color="#F87171"><b>24/7 Auto-Start:</b> %s (%s)</font>', escapeRichText(st.mode), escapeRichText(st.detail))
end

local function formatRankProgressRichText()
    local s = State.getAllStats()
    local aliveMin = math.floor((tonumber(s.AliveTime) or 0) / 60)
    local sq = State.getSquadPointsInfo()
    local zoneState = Movement.isInSafeZone() and '<font color="#F87171">In SafeZone (Paused)</font>' or '<font color="#4ADE80">Outside SafeZone (Active)</font>'
    return string.format(
        '<font color="#C084FC"><b>Rank, Squad &amp; Alive-Time</b></font>\nCurrent Rank: %s (#%d)\nAlive Time: %d min | Total Power: %s\nSquad: %s | Ticks: %s\n%s',
        escapeRichText(s.Rank),
        State.getRankNumber(),
        aliveMin,
        State.formatNumber(s.TP),
        escapeRichText(sq.gangName),
        zoneState,
        escapeRichText(TrainService.getNextRankETA())
    )
end

-- --- Tab 2: Dashboard ---
local function buildDashStatusBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addLeftGroupbox(tab, "Live Status & Quick Controls", "activity")
    ctx.dashStatusLabel = enableRichText(box:AddLabel({
        Text = formatDashStatusRichText(),
        DoesWrap = true,
    }))
    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end

    local pauseTog = addToggle(box, "pause_all", "Pause All", "Pause all training, combat, quest, and upgrade loops", function(val)
        State.setPaused(val == true or State.updateGuardPaused == true)
    end)
    if pauseTog and type(pauseTog.AddKeyPicker) == "function" then
        pcall(function()
            pauseTog:AddKeyPicker("PauseAllKey", {
                Default = "P",
                SyncToggleState = true,
                Mode = "Toggle",
                Text = "Pause All",
            })
        end)
    end

    box:AddToggle("dash_tr_enabled", {
        Text = "Auto-Train",
        Default = Config.get("tr_enabled") == true,
        Tooltip = "Synced toggle for Auto-Train",
        Callback = function(val)
            Config.set("tr_enabled", val == true)
            local mainTog = hub.Toggles and hub.Toggles.tr_enabled
            if mainTog and mainTog.Value ~= (val == true) and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, val == true)
            end
        end,
    })

    box:AddToggle("dash_cb_enabled", {
        Text = "Auto-Combat",
        Default = Config.get("cb_enabled") == true,
        Tooltip = "Synced toggle for Auto-Mob Farm",
        Callback = function(val)
            Config.set("cb_enabled", val == true)
            local mainTog = hub.Toggles and hub.Toggles.cb_enabled
            if mainTog and mainTog.Value ~= (val == true) and type(mainTog.SetValue) == "function" then
                pcall(mainTog.SetValue, mainTog, val == true)
            end
        end,
    })

    addToggle(box, "ui_mini_hud", "Floating Mini HUD Pill", "Show compact floating FPS, mode, and zone pill", function(val)
        if ctx.miniHudPill and type(ctx.miniHudPill.setVisible) == "function" then
            ctx.miniHudPill:setVisible(val)
        end
    end)

    local panicBtn = hub:addPairedButtons(box, {
        Text = "Reset Session",
        Func = function()
            State.captureBaseline()
            State.mobKills = 0
            State.repKills = 0
            State.counterKills = 0
            State.deaths = 0
            ctx.setLabelIfChanged("dashChar", ctx.dashCharLabel, formatDashCharacterRichText())
            ctx.setLabelIfChanged("dashSession", ctx.dashSessionLabel, formatDashSessionEventRichText())
            hub:notify("Session", "Session baseline reset", 2, "refresh-cw")
        end,
    }, {
        Text = "Panic SafeZone",
        Risky = true,
        Func = function()
            TrainService.panicSafeZone()
            local tog = hub.Toggles and hub.Toggles.pause_all
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, true)
            end
        end,
    })
    if panicBtn and type(panicBtn.AddKeyPicker) == "function" then
        pcall(function()
            panicBtn:AddKeyPicker("PanicSafeKey", {
                Default = "Backquote",
                Mode = "Toggle",
                Text = "Panic SafeZone",
                Callback = function()
                    TrainService.panicSafeZone()
                    local tog = hub.Toggles and hub.Toggles.pause_all
                    if tog and type(tog.SetValue) == "function" then
                        pcall(tog.SetValue, tog, true)
                    end
                end,
            })
        end)
    end

    hub:addPairedButtons(box, {
        Text = "Override Update Pause",
        Func = function()
            State.setUpdateGuardPaused(false, nil)
            State.setPaused(Config.get("pause_all") == true)
            ctx.setLabelIfChanged("dashStatus", ctx.dashStatusLabel, formatDashStatusRichText())
            Watcher.recordAction("UPDATE_GUARD_OVERRIDE", "User overrode Update Guard pause")
            hub:notify("Update Guard", "Update Guard pause overridden; automation resumed per Pause All toggle.", 4, "play")
        end,
    }, {
        Text = "Refresh Discovery",
        Func = function()
            Registry.refresh()
            State.requestDataRefresh()
            if type(ctx.dynamicRefreshers) == "table" then
                for _, fn in ipairs(ctx.dynamicRefreshers) do
                    pcall(fn)
                end
            end
            hub:notify("Discovery", "Re-scanned live SPTS modules and Workspace", 3, "refresh-cw")
        end,
    })
end

local function buildDashQuestBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addLeftGroupbox(tab, "Quest & Training ETA", "target")
    ctx.dashQuestLabel = enableRichText(box:AddLabel({
        Text = formatDashQuestEtaRichText(),
        DoesWrap = true,
    }))
end

local function buildDashCharacterBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addRightGroupbox(tab, "Character & Wallet", "user")
    ctx.dashCharLabel = enableRichText(box:AddLabel({
        Text = formatDashCharacterRichText(),
        DoesWrap = true,
    }))
end

local function buildDashSessionEventBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addRightGroupbox(tab, "Session Summary & Live Event", "bar-chart-2")
    ctx.dashSessionLabel = enableRichText(box:AddLabel({
        Text = formatDashSessionEventRichText(),
        DoesWrap = true,
    }))
end

local function buildDashSystemActivityBox(ctx, tab)
    local hub = ctx.hub
    local box = hub:addRightGroupbox(tab, "System & Recent Activity", "terminal")
    ctx.dashSystemLabel = enableRichText(box:AddLabel({
        Text = formatDashSystemRichText(),
        DoesWrap = true,
    }))
    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end
    ctx.actionLogLabel = box:AddLabel({
        Text = Watcher.getRecentActionsText(5),
        DoesWrap = true,
    })
    hub:addPairedButtons(box, {
        Text = "Run Live Self-Test",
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
            })
            if not okCall then
                Watcher.recordAction("SELFTEST_ERR", tostring(ok))
                hub:notify("Self-Test Error", tostring(ok), 5, "alert-triangle")
                return
            end
            hub:notify("Self-Test", tostring(summary), 4, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Dump Diagnostics",
        Func = function()
            local ok, res = Watcher.dumpNow()
            hub:notify("Diagnostics", ok and ("Saved " .. tostring(res)) or ("Failed: " .. tostring(res)), 3, ok and "check" or "alert-triangle")
        end,
    })
    if type(box.AddDivider) == "function" then
        box:AddDivider()
    end
    ctx.autoStartLabel = enableRichText(box:AddLabel({
        Text = formatAutoStartRichText(),
        DoesWrap = true,
    }))
    hub:addPairedButtons(box, {
        Text = "Auto-Start: SPTS",
        Func = function()
            local ok = State.setAutoStart("This Game")
            ctx.setLabelIfChanged("autoStart", ctx.autoStartLabel, formatAutoStartRichText())
            hub:notify("Auto-Start", ok and "Set autostart.json to SPTS" or "Failed to write autostart.json", 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Auto-Start: All Games",
        Func = function()
            local ok = State.setAutoStart("All Games")
            ctx.setLabelIfChanged("autoStart", ctx.autoStartLabel, formatAutoStartRichText())
            hub:notify("Auto-Start", ok and "Set autostart.json to All Games" or "Failed to write autostart.json", 3, ok and "check" or "alert-triangle")
        end,
    })
end

local function buildDashboardTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Dashboard", "activity")
    ctx.dashboardTab = tab

    buildDashStatusBox(ctx, tab)
    buildDashQuestBox(ctx, tab)
    buildDashCharacterBox(ctx, tab)
    buildDashSessionEventBox(ctx, tab)
    buildDashSystemActivityBox(ctx, tab)
end

-- --- Tab 3: Training ---
local function buildTrainingTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Training", "zap")

    local autoBox = hub:addLeftGroupbox(tab, "Auto Training & Quest Pilot", "zap")
    addToggle(autoBox, "tr_enabled", "Enable Auto-Train", "Automatically warp, equip tools, and train stats")
    autoBox:AddDropdown("tr_mode", {
        Values = { "Main Quest Auto", "Quest Priority Auto", "Single Stat", "Smart Balanced", "Target Queue" },
        Default = Config.get("tr_mode"),
        Text = "Training Mode",
        Tooltip = "Main Quest Auto / Quest Priority Auto follow prioritized quest stats; Single Stat uses Single Stat Target",
        Callback = function(val)
            Config.set("tr_mode", tostring(val))
        end,
    })
    addToggle(autoBox, "q_follow_priority_in_train", "Follow Quest Priority", "Follow Daily > Main > Weekly > Special priority order in Quest Auto modes")
    ctx.trainEtaLabel = enableRichText(autoBox:AddLabel({
        Text = formatQuestEtaLine(),
        DoesWrap = true,
    }))
    autoBox:AddDropdown("tr_stat", {
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Default = Config.get("tr_stat"),
        Text = "Single Stat Target",
        Callback = function(val)
            Config.set("tr_stat", tostring(val))
        end,
    })
    autoBox:AddDropdown("tr_fallback_stat", {
        Values = { "PP", "BT", "FS", "MS", "JF" },
        Default = Config.get("tr_fallback_stat"),
        Text = "Fallback Stat After Quests",
        Callback = function(val)
            Config.set("tr_fallback_stat", tostring(val))
        end,
    })

    autoBox:AddDropdown("tr_bt_mode", {
        Values = { "Safe AFK", "Death-Train" },
        Default = Config.get("tr_bt_mode"),
        Text = "BT Training Mode",
        Callback = function(val)
            Config.set("tr_bt_mode", tostring(val))
        end,
    })
    addSlider(autoBox, "tr_bt_safety_mult", "BT Safe Multiplier", 1.5, 5.0, 1, "x")
    addToggle(autoBox, "tr_bt_hp_retreat", "BT Low-HP Step-Down", "Pure-ladder 3-tier BT protection: 1-step down, 2-step down, and lowest verified BT pool")
    addSlider(autoBox, "tr_bt_hp_retreat_pct", "Retreat Below HP %", 5, 90, 0, "%")
    addSlider(autoBox, "tr_bt_hp_deep_retreat_pct", "Tier-2 Step-Down HP %", 5, 85, 0, "%")
    addSlider(autoBox, "tr_bt_hp_emergency_pct", "Tier-3 Base Pool HP %", 5, 50, 0, "%")
    addSlider(autoBox, "tr_bt_hp_return_pct", "Return Above HP %", 10, 100, 0, "%")
    addToggle(autoBox, "tr_dual_bt_fs", "Dual-Train FS + BT", "Hold best Dumbbell while soaking in BT pool (auto-disables Body Chain)", function(val)
        if val then
            syncMutuallyExclusiveToggles(hub, "tr_dual_bt_fs", { "tr_auto_chain" })
            TrainService.unequipChainIfNeeded()
        end
    end)
    addToggle(autoBox, "tr_dual_bt_pp_fly", "Dual-Train BT + Fly Meditate", "When no Dumbbell is owned, activate Fly + Meditate inside BT zone for x10 PP + BT (auto-disables Body Chain)", function(val)
        if val then
            syncMutuallyExclusiveToggles(hub, "tr_dual_bt_pp_fly", { "tr_auto_chain" })
            TrainService.unequipChainIfNeeded()
        end
    end)
    addToggle(autoBox, "tr_dumbbell_farm_mobs", "Auto Farm Mobs (Dumbbell FS)", "Train FS via Dumbbell while simultaneously farming mobs for Shards & Drops (used when Auto-Train is ON and targeting FS)")
    autoBox:AddDropdown("tr_dumbbell_fallback_spot", {
        Values = { "Best Safe BT Zone (BT+FS)", "Sky Perch (In-Bounds)", "Outside SafeZone" },
        Default = Config.get("tr_dumbbell_fallback_spot"),
        Text = "Dumbbell Fallback Spot",
        Tooltip = "Where to lift Dumbbell when mob zones are empty, on Shard Blitz cooldown, or unsafe",
        Callback = function(val)
            Config.set("tr_dumbbell_fallback_spot", tostring(val))
        end,
    })
    addToggle(autoBox, "tr_concurrent_ms_jf", "Concurrent MS/JF Remote", "Fire Add_MS/Add_JF while training outside SafeZone")
    autoBox:AddDropdown("tr_ms_jf_method", {
        Values = { "Remote", "Gym AFK" },
        Default = Config.get("tr_ms_jf_method"),
        Text = "MS/JF Method",
        Callback = function(val)
            Config.set("tr_ms_jf_method", tostring(val))
        end,
    })

    local zoneBox = hub:addRightGroupbox(tab, "Zone Selection (Auto / Manual)", "map-pin")
    zoneBox:AddDropdown("tr_zone_mode", {
        Values = { "Auto Best", "Manual" },
        Default = Config.get("tr_zone_mode"),
        Text = "Zone Selection Mode",
        Callback = function(val)
            Config.set("tr_zone_mode", tostring(val))
        end,
    })
    for _, spec in ipairs({
        { stat = "FS", key = "tr_manual_zone_fs", label = "Manual [FS] Area" },
        { stat = "BT", key = "tr_manual_zone_bt", label = "Manual [BT] Area" },
        { stat = "PP", key = "tr_manual_zone_pp", label = "Manual [PP] Area" },
    }) do
        local opts = { "(Auto)" }
        for _, area in ipairs(Registry.getTrainingAreas(spec.stat)) do
            table.insert(opts, area.label)
        end
        local saved = tostring(Config.get(spec.key) or "")
        zoneBox:AddDropdown(spec.key, {
            Values = opts,
            Default = (#saved > 0) and saved or "(Auto)",
            Text = spec.label,
            Callback = function(val)
                Config.set(spec.key, val == "(Auto)" and "" or tostring(val))
            end,
        })
    end

    local queueBox = hub:addRightGroupbox(tab, "Target Queue Goals", "target")
    for _, item in ipairs({
        { key = "tr_target_fs", label = "Target FS (e.g. 1B)" },
        { key = "tr_target_bt", label = "Target BT (e.g. 1B)" },
        { key = "tr_target_pp", label = "Target PP (e.g. 1B)" },
        { key = "tr_target_ms", label = "Target MS (e.g. 1M)" },
        { key = "tr_target_jf", label = "Target JF (e.g. 1M)" },
    }) do
        queueBox:AddInput(item.key, {
            Default = tostring(Config.get(item.key) or ""),
            Text = item.label,
            Finished = true,
            Callback = function(val)
                Config.set(item.key, tostring(val))
            end,
        })
    end
end

-- --- Tab 4: Weights & Gear ---
local function buildWeightsGearTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Weights & Gear", "layers")

    local wBox = hub:addLeftGroupbox(tab, "Leg Weights, Dumbbells & Chains", "layers")
    ctx.weightCapLabel = wBox:AddLabel({
        Text = TrainService.getWeightCapStatus(),
        DoesWrap = true,
    })

    addToggle(wBox, "tr_auto_weight", "Auto Best Leg Weight", "Checks MS & JF thresholds + WarnTxt auto step-down", function()
        TrainService.resetWeightSessionCap()
    end)
    local legOpts = { "0 - None" }
    for _, w in ipairs(Registry.getLegWeights()) do
        table.insert(legOpts, string.format("%d - %s (Req %s)", w.id, w.label, State.formatNumber(w.reqStat)))
    end
    wBox:AddDropdown("tr_manual_weight_dd", {
        Values = legOpts,
        Default = findOptionByPattern(legOpts, Config.get("tr_manual_weight"), "^(%d+)"),
        Text = "Manual Leg Weight",
        Callback = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_weight", id)
            if Config.get("tr_auto_weight") ~= true then
                TrainService.applyLegWeightNow(id)
            end
        end,
    })
    wBox:AddButton({
        Text = "Apply Manual Weight",
        Func = function()
            TrainService.resetWeightSessionCap()
            local id = tonumber(Config.get("tr_manual_weight")) or 0
            TrainService.applyLegWeightNow(id)
            hub:notify("Leg Weight", "Applied Leg Weight tier " .. tostring(id), 2, "check")
        end,
    })

    if type(wBox.AddDivider) == "function" then
        wBox:AddDivider()
    end

    ctx.chainDbStatusLabel = wBox:AddLabel({
        Text = TrainService.getChainDumbbellStatus(),
        DoesWrap = true,
    })

    addToggle(wBox, "tr_auto_dumbbell", "Auto Best Dumbbell", "Equip highest usable FS Dumbbell automatically")
    local dbOpts = { "0 - None" }
    for _, d in ipairs(Registry.getDumbbells()) do
        table.insert(dbOpts, tostring(d.id) .. " - " .. d.label)
    end
    wBox:AddDropdown("tr_manual_db_dd", {
        Values = dbOpts,
        Default = findOptionByPattern(dbOpts, Config.get("tr_manual_dumbbell"), "^(%d+)"),
        Text = "Manual Dumbbell",
        Callback = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_dumbbell", id)
            if Config.get("tr_auto_dumbbell") ~= true then
                TrainService.applyDumbbellNow(id)
            end
        end,
    })

    addToggle(wBox, "tr_auto_chain", "Auto Best Body Chain", "Equip highest profitable BT Lock Chain automatically (auto-disables Dual-Train modes)", function(val)
        if val then
            syncMutuallyExclusiveToggles(hub, "tr_auto_chain", { "tr_dual_bt_pp_fly", "tr_dual_bt_fs" })
        end
    end)
    local chOpts = { "0 - None" }
    for _, c in ipairs(Registry.getBodyChains()) do
        table.insert(chOpts, tostring(c.id) .. " - " .. c.label)
    end
    wBox:AddDropdown("tr_manual_chain_dd", {
        Values = chOpts,
        Default = findOptionByPattern(chOpts, Config.get("tr_manual_chain"), "^(%d+)"),
        Text = "Manual Body Chain",
        Callback = function(val)
            local id = tonumber(string.match(tostring(val), "^(%d+)")) or 0
            Config.set("tr_manual_chain", id)
            if Config.get("tr_auto_chain") ~= true then
                TrainService.applyBodyChainNow(id)
            end
        end,
    })

    local eqBox = hub:addRightGroupbox(tab, "Equipment Auto-Manager", "package")
    addToggle(eqBox, "gear_auto_best", "Auto Equip Best Gear", "Monitors data.Items (excluding Shard) and auto-equips best")
    addToggle(eqBox, "gear_auto_best_on_stat_switch", "Auto Equip Best on Stat Switch (Presence)", "Syncs 1.25 Presence gear 1.5s after training stat switches")
    hub:addPairedButtons(eqBox, {
        Text = "Equip Best Now",
        Func = function()
            GearService.equipBestNow()
            hub:notify("Gear", "Equipped best equipment", 2, "check")
        end,
    }, {
        Text = "Unequip All",
        Risky = true,
        Func = function()
            GearService.unequipAllNow()
            hub:notify("Gear", "Unequipped all equipment", 2, "trash-2")
        end,
    })

    local skinBox = hub:addRightGroupbox(tab, "Skin Slots (1.24)", "sparkles")
    local skinLookup = {}
    local function buildSkinOpts()
        local opts = {}
        skinLookup = {}
        for _, item in ipairs(GearService.getEquippableSkinItems()) do
            local opt = string.format("%s | %s [%s]", tostring(item.uid), item.name, item.slotName)
            skinLookup[opt] = {
                uid = tostring(item.uid),
                slotName = tostring(item.slotName),
            }
            table.insert(opts, opt)
        end
        if #opts == 0 then
            table.insert(opts, "(No Skins Found)")
        end
        return opts
    end
    local skinOpts = buildSkinOpts()
    local selectedSkinOpt = skinOpts[1]
    local skinDd = skinBox:AddDropdown("gear_skin_select_dd", {
        Values = skinOpts,
        Default = skinOpts[1],
        Text = "Select Skin Item",
        Callback = function(val)
            selectedSkinOpt = tostring(val)
        end,
    })
    hub:addPairedButtons(skinBox, {
        Text = "Equip Skin",
        Func = function()
            local entry = skinLookup[tostring(selectedSkinOpt)]
            if entry and entry.uid and #entry.uid > 0 then
                local ok = GearService.equipSkin(entry.uid)
                hub:notify("Skins", ok and ("Equipped skin " .. entry.uid) or "Equip skin failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    }, {
        Text = "Unequip Slot",
        Func = function()
            local entry = skinLookup[tostring(selectedSkinOpt)]
            if entry and entry.slotName and #entry.slotName > 0 then
                local ok = GearService.unequipSkin(entry.slotName)
                hub:notify("Skins", ok and ("Unequipped slot " .. entry.slotName) or "Unequip failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    })
    hub:addPairedButtons(skinBox, {
        Text = "Save Preset",
        Func = function()
            local count = GearService.saveSkinPreset()
            hub:notify("Skins", string.format("Saved %d skin slot(s)", count), 2, "save")
        end,
    }, {
        Text = "Apply Preset",
        Func = function()
            task.spawn(function()
                local count = GearService.applySkinPreset()
                hub:notify("Skins", string.format("Applied %d skin slot(s)", count), 2, "check")
            end)
        end,
    })
    skinBox:AddButton({
        Text = "Refresh Skins List",
        Func = function()
            local fresh = buildSkinOpts()
            selectedSkinOpt = fresh[1]
            if skinDd and type(skinDd.SetValues) == "function" then
                pcall(skinDd.SetValues, skinDd, fresh)
                pcall(skinDd.SetValue, skinDd, fresh[1])
            end
        end,
    })
    skinBox:AddButton({
        Text = "Unequip All Skins",
        Risky = true,
        Func = function()
            local ok = GearService.unequipAllSkinsNow()
            hub:notify("Skins", ok and "Unequipped all skins" or "Unequip all skins failed/throttled", 2, ok and "trash-2" or "alert-triangle")
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildSkinOpts()
            selectedSkinOpt = fresh[1]
            if skinDd and type(skinDd.SetValues) == "function" then
                pcall(skinDd.SetValues, skinDd, fresh)
                pcall(skinDd.SetValue, skinDd, fresh[1])
            end
        end)
    end
end

-- --- Tab 5: Combat & Mobs ---
local function buildHuntIndexBox(ctx, tab)
    local hub = ctx.hub
    local idxBox = hub:addRightGroupbox(tab, "Auto Complete Hunt Index", "trophy")
        or hub:addRightGroupbox(tab, "Auto Complete Hunt Index", "award")
    if not idxBox then
        return
    end
    local okIdx, idxInitText = pcall(CombatService.getHuntIndexTelemetryText)
    ctx.huntIndexLabel = enableRichText(idxBox:AddLabel({
        Text = (okIdx and type(idxInitText) == "string") and idxInitText or "<b>Hunt Index:</b> Ready",
        DoesWrap = true,
    }))
    addToggle(idxBox, "cb_hunt_index_enabled", "Enable Auto Hunt Index", "Farm Hunt Index sets until 5/5, auto-claim reward, and advance")

    local function buildHuntTargetOpts()
        local opts = { "Auto Lowest" }
        local zList = Registry.getMonsterZones()
        if #zList > 0 then
            for _, z in ipairs(zList) do
                table.insert(opts, string.format("Zone %d: %s", z.id, tostring(z.monsterName or z.name)))
            end
        else
            for i = 1, 10 do
                table.insert(opts, "Zone " .. tostring(i))
            end
        end
        return opts
    end
    local targetOpts = buildHuntTargetOpts()
    ctx.huntIndexTargetOpts = targetOpts
    local savedTarget = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
    local savedZoneId = tonumber(string.match(savedTarget, "Zone (%d+)"))
    idxBox:AddDropdown("cb_hunt_index_target", {
        Values = targetOpts,
        Default = findOptionByPattern(targetOpts, savedZoneId, "Zone (%d+)"),
        Text = "Target Hunt Index",
        Callback = function(val)
            local id = tonumber(string.match(tostring(val), "Zone (%d+)"))
            Config.set("cb_hunt_index_target", id and ("Zone " .. tostring(id)) or "Auto Lowest")
        end,
    })
    if type(ctx.dynamicRefreshers) == "table" then
        table.insert(ctx.dynamicRefreshers, function()
            local fresh = buildHuntTargetOpts()
            ctx.huntIndexTargetOpts = fresh
            local dd = ctx.hub and ctx.hub.Options and ctx.hub.Options.cb_hunt_index_target
            if dd and type(dd.SetValues) == "function" then
                pcall(dd.SetValues, dd, fresh)
            end
        end)
    end
    idxBox:AddDropdown("cb_hunt_index_after", {
        Values = { "Continue Next Index", "Switch to Training", "Stop" },
        Default = Config.get("cb_hunt_index_after"),
        Text = "After Set Complete",
        Callback = function(val)
            Config.set("cb_hunt_index_after", tostring(val))
        end,
    })
    idxBox:AddButton({
        Text = "Start Hunt Index Now",
        Func = function()
            Config.set("cb_hunt_index_enabled", true)
            local tog = hub.Toggles and hub.Toggles.cb_hunt_index_enabled
            if tog and type(tog.SetValue) == "function" then
                pcall(tog.SetValue, tog, true)
            end
            local claimed = QuestService.claimIndexSetsNow()
            local msg = claimed > 0
                and ("Claimed " .. tostring(claimed) .. " set(s) and started Hunt Index")
                or "Auto Hunt Index started"
            hub:notify("Hunt Index", msg, 3, "trophy")
        end,
    })
end

local function buildCombatTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Combat & Mobs", "swords")

    local function safeSection(name, fn)
        if type(hub.ensureIdentity) == "function" then
            hub:ensureIdentity()
        end
        local okSec, secErr = pcall(fn)
        if not okSec then
            Watcher.recordAction("UI_ERR", "Combat/" .. tostring(name) .. ": " .. tostring(secErr))
        end
    end

    safeSection("Mob / Gang Farm", function()
        local cbBox = hub:addLeftGroupbox(tab, "Mob / Gang Farm", "crosshair")
        addToggle(cbBox, "cb_enabled", "Enable Auto-Mob Farm", "Target monster zones and rotate unlocked skills")
        cbBox:AddDropdown("cb_zone_mode", {
            Values = { "Auto Best Safe", "Shard Blitz (All Safe)", "Manual" },
            Default = Config.get("cb_zone_mode"),
            Text = "Monster Zone Mode",
            Callback = function(val)
                Config.set("cb_zone_mode", tostring(val))
            end,
        })
        local zoneOpts = {}
        for _, z in ipairs(Registry.getMonsterZones()) do
            table.insert(zoneOpts, z.label)
        end
        if #zoneOpts == 0 then
            table.insert(zoneOpts, "Zone 1")
        end
        cbBox:AddDropdown("cb_manual_zone_dd", {
            Values = zoneOpts,
            Default = findOptionByPattern(zoneOpts, Config.get("cb_manual_zone"), "Zone (%d+)"),
            Text = "Manual Monster Zone",
            Callback = function(val)
                local id = tonumber(string.match(tostring(val), "Zone (%d+)")) or 1
                Config.set("cb_manual_zone", id)
            end,
        })
        addToggle(cbBox, "cb_quest_override", "Quest Mob Override", "Auto-target Sath quest mob zone when quest needs mob eliminations")
        addToggle(cbBox, "cb_train_during_respawn", "Train While Respawning", "Run Auto-Train while waiting for zone mobs to respawn")
        addToggle(cbBox, "cb_multi_zone_sweep", "Multi-Zone Sweep", "Sweep lower safe zones when primary zone is empty and snap back on respawn")
        addSlider(cbBox, "cb_sweep_min_zone", "Sweep Min Zone (1=All)", 1, 20, 0, "", nil, "Lowest zone ID to sweep down to (1 = sweep all lower safe zones)")
        addToggle(cbBox, "cb_blitz_autofill_lower", "Blitz Auto-Fill Lower Zones", "Farm lower safe zones when all primary Shard Blitz zones are on respawn cooldown")
        addToggle(cbBox, "cb_prioritize_mob_over_train", "Prioritize Mob Farm Over Train", "When both Auto-Train and Mob Farm are ON, farm mobs first and fall back to training during respawn or HP retreat")
    end)

    safeSection("Positioning & Skill Rotation", function()
        local posBox = hub:addRightGroupbox(tab, "Positioning & Skill Rotation", "sliders")
        posBox:AddDropdown("cb_position_mode", {
            Values = { "Auto Smart (Hover / FS Orbit)", "Hover Above", "FS Orbit (Close)", "Bullet Kite (Far)", "Melee Dip" },
            Default = Config.get("cb_position_mode"),
            Text = "Positioning Mode",
            Callback = function(val)
                Config.set("cb_position_mode", tostring(val))
            end,
        })
        addSlider(posBox, "cb_hover_height", "Hover Height", 18, 48, 0, " studs")
        posBox:AddDropdown("cb_skill_mode", {
            Values = { "Auto Smart", "Manual" },
            Default = Config.get("cb_skill_mode"),
            Text = "Skill Rotation Mode",
            Callback = function(val)
                Config.set("cb_skill_mode", tostring(val))
            end,
        })
        posBox:AddDropdown("cb_manual_skills", {
            Values = { "SwordRain", "SlamHammer", "DragonBreath", "QuickSlash", "PoisonBubble", "SpecialSkills", "SoulAttack", "SpherePunch", "BulletPunch", "Punch" },
            Default = multiMapToArray(Config.get("cb_manual_skills")),
            Multi = true,
            Text = "Manual Skills",
            Callback = function(val)
                Config.set("cb_manual_skills", cleanMultiMap(val))
            end,
        })
        addToggle(posBox, "cb_use_punch_fallback", "Punch Dip-In Fallback", "Dip in to punch if ranged skills are locked or on cooldown")
        addToggle(posBox, "cb_mob_auto_dodge", "Mob Attack Auto-Dodge", "Auto Micro-Blink 0.35s to dodge mob punches, laser beams, projectiles, and skills")
        addToggle(posBox, "cb_protect_alive_time", "Protect Alive Time (Skip Fast-Kill Zones)", "Skip zones where mobs can kill you in <= 20 hits (Update 1.26 orange warning / Alive Time reset)")
        addToggle(posBox, "cb_hp_retreat_enabled", "Combat HP Retreat", "Retreat to Auto-Train or SafeZone when HP drops below threshold, then return when recovered")
        addSlider(posBox, "cb_hp_retreat_pct", "Retreat HP Threshold", 5, 70, 0, "%")
        addSlider(posBox, "cb_hp_return_pct", "Return HP Threshold", 50, 100, 0, "%")
        addToggle(posBox, "cb_bring_mobs", "Bring / Stack Zone Mobs", "Server-owned NPCs do not replicate client CFrame pulls; Hover Above + Bring Mobs OFF is recommended for fastest SpherePunch AoE & Sweep")
        addToggle(posBox, "cb_hold_dumbbell", "Hold Dumbbell While Farming", "Equip your best Dumbbell (FS) while casting AoE skills on mobs, and lift at Dumbbell Fallback Spot during respawns or HP retreat")
        local okStrat, stratInitText = pcall(CombatService.getStrategySummary)
        if type(hub.ensureIdentity) == "function" then
            hub:ensureIdentity()
        end
        ctx.combatStrategyLabel = enableRichText(posBox:AddLabel({
            Text = (okStrat and type(stratInitText) == "string") and stratInitText or "<b>Strategy:</b> Auto Smart",
            DoesWrap = true,
        }))
    end)

    safeSection("Auto Complete Hunt Index", function()
        buildHuntIndexBox(ctx, tab)
    end)

    safeSection("Auto Reputation / PvP Hunter", function()
        local okRep, repVal = pcall(RepService.getTelemetryText)
        local repInitText = (okRep and type(repVal) == "string" and #repVal > 0) and repVal or "Rep: Loading..."
        if type(hub.ensureIdentity) == "function" then
            hub:ensureIdentity()
        end
        local repBox = hub:addLeftGroupbox(tab, "Auto Reputation / PvP Hunter", "skull")
        ctx.repLabel = repBox:AddLabel({
            Text = repInitText,
            DoesWrap = true,
        })
        addToggle(repBox, "rep_enabled", "Enable Auto Rep Farm", "Hunt Villain or Hero players automatically with safety checks")
        repBox:AddDropdown("rep_side", {
            Values = { "Villain Farm", "Hero Farm" },
            Default = Config.get("rep_side"),
            Text = "Reputation Side",
            Tooltip = "Villain Farm hunts Innocents/Heroes; Hero Farm hunts Villains with DmgVillains only",
            Callback = function(val)
                Config.set("rep_side", tostring(val))
            end,
        })
        addToggle(repBox, "rep_include_innocent", "Include Innocents", "Allow hunting Innocent players when in Villain Farm mode")
        addToggle(repBox, "rep_skip_friends", "Skip Friends", "Never attack players on your Roblox friends list")
        addToggle(repBox, "rep_skip_allies", "Skip Ally Squads", "Never attack Ally Squad members (Update 1.24)")
        addToggle(repBox, "rep_prioritize_revenge", "Prioritize Revenge", "Prefer KillLog Revenge / Squad Revenge targets first")
        addToggle(repBox, "rep_safe_only", "Anti-Reflect Safe Only", "Only engage players whose MaxHealth is safely below your FS/PP")
        addSlider(repBox, "rep_fs_safety_mult", "FS Safety Multiplier", 1.0, 5.0, 1, "x")
        repBox:AddDropdown("rep_position_mode", {
            Values = { "Stick Behind", "Hover Above" },
            Default = Config.get("rep_position_mode"),
            Text = "PvP Positioning Mode",
            Callback = function(val)
                Config.set("rep_position_mode", tostring(val))
            end,
        })
        addToggle(repBox, "rep_train_when_empty", "Train When No Targets", "Yield cleanly to Combat/Training when no valid PvP targets exist")
        addToggle(repBox, "rep_hop_when_empty", "Auto-Hop When Empty", "Server hop if no valid PvP targets appear before cooldown")
        addSlider(repBox, "rep_hop_cooldown", "Empty-Server Hop Delay", 15, 180, 0, "s")
    end)
end

-- --- Tab 6: Survival & PvP ---
local function buildSurvivalTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Survival & PvP", "shield-alert")

    local survBox = hub:addLeftGroupbox(tab, "Respawn, Stealth & HP Evade", "shield")
    addToggle(survBox, "surv_auto_skip_intro", "Auto-Skip IntroGui", "Auto-skip PLAY screen and respawn after rejoin once save loads")
    addToggle(survBox, "surv_auto_dismiss_restart", "Auto-Dismiss Restart", "Auto-dismiss RestartNoticeGui and claim reward if shown")
    addToggle(survBox, "surv_auto_respawn", "Auto Respawn", "Fire Respawn remote immediately when defeated")
    addToggle(survBox, "surv_return_spot", "Auto Return Farm Spot", "Warp back to last farm anchor and re-equip tool after respawn")
    addToggle(survBox, "surv_auto_invis", "Auto Invisibility", "Keep Skill_Invisible active when unlocked")
    addToggle(survBox, "surv_auto_conceal_aura", "Auto Conceal Aura", "Conceal visible SPTS_*_AURA and legacy Aura1/2/3 when unlocked (MQ #13+)")
    survBox:AddButton({
        Text = "Toggle Conceal Aura Now",
        Func = function()
            local ok = TrainService.toggleConcealAuraNow()
            hub:notify("Aura", ok and "Fired ConcealRevealAura" or "Failed to fire remote", 2, ok and "check" or "alert-triangle")
        end,
    })
    addToggle(survBox, "surv_bloxy_guard", "Bloxy Stealth Guard", "Prevent Bloxy Trophy from equipping while stealthed")
    addToggle(survBox, "surv_human_input_ping", "Humanized InputPing", "Send humanized InputPing every 14-32s while farming to match the new SPTS activity check")
    addToggle(survBox, "surv_block_game_rejoin", "Block SPTS 15m Auto-Rejoin", "Drop SPTS built-in 15-minute Rejoin_Request remote and keep activity timer reset")
    addToggle(survBox, "surv_keep_outside_safezone", "Keep Outside SafeZone", "Step outside SafeZone automatically for Rank/Token/Squad ticks")
    addToggle(survBox, "surv_low_hp_evade", "Low-HP Evade", "Evade to SafeZone or Sky Perch when HP drops below threshold")
    addSlider(survBox, "surv_low_hp_pct", "Evade HP Threshold", 10, 80, 0, "%")
    addToggle(survBox, "surv_ui_dodge", "Ultra Instinct Player Dodge", "Detect incoming player Spheres/Bullets/Skills, compute endurance vs MaxHealth, Sky Blink if lethal, and return after attack ends")
    addSlider(survBox, "surv_ui_endurance_pct", "UI Endurance Ratio", 10, 200, 0, "%")
    addSlider(survBox, "surv_ui_return_delay", "UI Sky Return Delay", 0.8, 4.0, 1, "s")
    addToggle(survBox, "surv_auto_counter", "Auto-Counter Weaker PKers", "Counter-attack PKers rated 1-Shot (FS) or Melt (PP) instead of fleeing")
    addToggle(survBox, "surv_counter_protect_good_rep", "Protect Good Rep in Auto-Counter", "Skip Auto-Counter on Innocent/Hero attackers to avoid Lawbreaker status in 1.25")
    addSlider(survBox, "surv_auto_counter_timeout", "Auto-Counter Max Chase (s)", 3, 12, 0, "s")
    survBox:AddDropdown("surv_evade_dest", {
        Values = { "SafeZone", "Sky Perch (In-Bounds)" },
        Default = Config.get("surv_evade_dest"),
        Text = "Evade Destination",
        Callback = function(val)
            Config.set("surv_evade_dest", tostring(val))
        end,
    })
    survBox:AddButton({
        Text = "Apply AFK Game Settings",
        Func = function()
            local sent = TrainService.applyOptimalGameSettings()
            hub:notify("AFK Settings", string.format("Applied %d server AFK settings", sent), 3, "check")
        end,
    })

    local proxBox = hub:addRightGroupbox(tab, "Proximity Auto-Dodge & Server Hop", "radar")
    addToggle(proxBox, "surv_admin_guard", "Admin / Mod Auto-Guard", "Detect staff or CST_Admin_FF in server and pause or hop automatically")
    proxBox:AddDropdown("surv_admin_action", {
        Values = { "Pause & Alert", "Server Hop" },
        Default = Config.get("surv_admin_action"),
        Text = "Admin Guard Action",
        Callback = function(val)
            Config.set("surv_admin_action", tostring(val))
        end,
    })
    for _, proxProf in ipairs({
        { title = "While Training", prefix = "surv_prox_train_", enableTip = "React when a player enters radius while training outside SafeZone" },
        { title = "While Farming Monsters", prefix = "surv_prox_farm_", enableTip = "React when a player enters radius while farming monsters" },
    }) do
        if type(proxBox.AddDivider) == "function" then
            proxBox:AddDivider()
        end
        proxBox:AddLabel({ Text = proxProf.title })
        addToggle(proxBox, proxProf.prefix .. "enabled", "Enable Proximity Response", proxProf.enableTip)
        addSlider(proxBox, proxProf.prefix .. "radius", "Proximity Radius", 40, 300, 0, " studs")
        proxBox:AddDropdown(proxProf.prefix .. "action", {
            Values = { "SafeZone", "Server Hop", "Sky Perch (In-Bounds)" },
            Default = Config.get(proxProf.prefix .. "action"),
            Text = "When Player In Radius",
            Tooltip = "SafeZone = teleport to safe zone; Server Hop = instantly hop to a lower-population server",
            Callback = function(val)
                Config.set(proxProf.prefix .. "action", tostring(val))
            end,
        })
        addToggle(proxBox, proxProf.prefix .. "allow_friends", "Allow Friends Nearby", "Ignore Roblox friends inside radius")
        addToggle(proxBox, proxProf.prefix .. "allow_squad", "Allow Squad Nearby", "Ignore ally squad members inside radius")
        addToggle(proxBox, proxProf.prefix .. "smart_only", "Only React To Stronger Players (>=50% MaxHP)", "Ignore players under 50% of your MaxHP; always react to BlackList/Enemy/Revenge")
    end
    addToggle(proxBox, "surv_low_pop_hop", "Prefer Low-Pop Hop", "Pick smallest unvisited public server under max player cap")
    proxBox:AddSlider("surv_hop_max_players", {
        Text = "Low-Pop Max Players",
        Default = math.clamp(tonumber(Config.get("surv_hop_max_players")) or 10, 1, 18),
        Min = 1,
        Max = 18,
        Rounding = 0,
        Suffix = " plrs",
        Compact = false,
        Tooltip = "Max players including yourself (e.g. 2 hops at 3+ players, 1 seeks solo)",
        Callback = function(val)
            Config.set("surv_hop_max_players", tonumber(val) or 10)
        end,
    })
    addToggle(proxBox, "surv_crowd_hop_enabled", "Auto-Hop When Crowded", "Auto-hop after grace period when server exceeds max player cap (skips combat & respawn)")
    addSlider(proxBox, "surv_crowd_hop_grace", "Crowd Grace Period", 5, 60, 0, "s")
    proxBox:AddDropdown("surv_crowd_hop_fallback", {
        Values = { "Smart (Lower Only)", "Strict (<= Cap Only)", "Always Lowest" },
        Default = Config.get("surv_crowd_hop_fallback"),
        Text = "Crowd Hop Fallback",
        Callback = function(val)
            Config.set("surv_crowd_hop_fallback", tostring(val))
        end,
    })
    addToggle(proxBox, "surv_hop_on_grief", "Anti-Grief Server Hop", "Server hop if defeated repeatedly outside BT Death-Train")
    addSlider(proxBox, "surv_grief_deaths", "Grief Limit", 2, 10, 0, "x")
    addSlider(proxBox, "surv_grief_window", "Grief Window", 30, 300, 0, "s")

    hub:addPairedButtons(proxBox, {
        Text = "Evade Sky Perch",
        Func = function()
            Movement.tpToSkyPerch()
            hub:notify("Survival", "Warped to Sky Perch (In-Bounds)", 2, "shield")
        end,
    }, {
        Text = "Low-Pop Hop Now",
        Func = function()
            TrainService.triggerServerHop("Manual Low-Pop Hop")
        end,
    })
end

-- --- Tab 7: Quests & Ranks ---
local function formatQuestPriorityRichText()
    local line = formatQuestEtaLine()
    local nextTarget = QuestService.getNextPrioritizedTarget()
    if not nextTarget then
        return '<font color="#4ADE80"><b>Quest Priority Router</b></font>\nActive Target: All eligible quests complete'
    end
    return string.format(
        '<font color="#F5B82E"><b>Quest Priority Router</b></font>\nActive: [%s] %s (%s)\n%s',
        escapeRichText(nextTarget.questType),
        escapeRichText(nextTarget.name),
        escapeRichText(nextTarget.statCode or "Mob"),
        line
    )
end

local function formatLiveEventsRichText()
    local snap = Registry.getLiveEventsSnapshot()
    local evList = snap.activeEvents or {}
    local evBanner = #evList > 0 and (table.concat(evList, ", ") .. " Event: LIVE") or "No Active Live Events"
    local lines = {
        string.format('<font color="#F87171"><b>%s</b></font>', escapeRichText(evBanner)),
        string.format("Weekend x2 Stats: %s", escapeRichText(snap.weekendStatus or "Unknown")),
    }
    local npcs = snap.npcs or {}
    if #npcs > 0 then
        local npcNames = {}
        for _, n in ipairs(npcs) do
            table.insert(npcNames, string.format("%s (%s)", n.name, n.kind))
        end
        table.insert(lines, "Event NPCs: " .. escapeRichText(table.concat(npcNames, ", ")))
    end
    local minReady = tonumber(Config.get("event_min_readiness_pct")) or 1
    for _, q in ipairs(snap.quests or {}) do
        local statusTxt = q.done and "Completed"
            or (q.allMet and "Ready to Claim" or ((q.readinessPct >= minReady) and "Eligible to Farm" or "Locked - Need More Power"))
        table.insert(lines, string.format(
            "<b>%s</b> [%s] (Readiness: %.2f%%)",
            escapeRichText(q.name),
            escapeRichText(statusTxt),
            tonumber(q.readinessPct) or 0
        ))
        for _, g in ipairs(q.goals or {}) do
            table.insert(lines, string.format(
                "  %s: %s / %s (%.2f%%)",
                escapeRichText(g.statCode),
                State.formatNumber(g.current),
                State.formatNumber(g.req),
                tonumber(g.pct) or 0
            ))
        end
    end
    return table.concat(lines, "\n")
end

local function buildQuestPriorityBox(ctx, tab)
    local hub = ctx.hub
    local prioBox = hub:addRightGroupbox(tab, "Quest Priority Router", "list-ordered")
    if not prioBox then
        return
    end
    ctx.questPriorityLabel = enableRichText(prioBox:AddLabel({
        Text = formatQuestPriorityRichText(),
        DoesWrap = true,
    }))
    local choices = { "Daily", "Main", "Weekly", "Special", "None" }
    for idx = 1, 4 do
        local key = "q_priority_" .. tostring(idx)
        prioBox:AddDropdown(key, {
            Values = choices,
            Default = Config.get(key),
            Text = "Quest Priority #" .. tostring(idx),
            Callback = function(val)
                Config.set(key, tostring(val))
                if ctx.questPriorityLabel then
                    ctx.setLabelIfChanged("questPriority", ctx.questPriorityLabel, formatQuestPriorityRichText())
                end
            end,
        })
    end
end

local function buildLiveEventsBox(ctx, tab)
    local hub = ctx.hub
    local evBox = hub:addRightGroupbox(tab, "Live Events & Special Skills", "flame")
    if not evBox then
        return
    end
    ctx.liveEventsLabel = enableRichText(evBox:AddLabel({
        Text = formatLiveEventsRichText(),
        DoesWrap = true,
    }))
    addToggle(evBox, "event_auto_farm_enabled", "Auto-Farm Event Quest (When Eligible)", "Allow Quest Priority Router to train Special Event goals once readiness meets minimum")
    addSlider(evBox, "event_min_readiness_pct", "Min Readiness % to Auto-Farm", 0, 100, 0, "%")
    addToggle(evBox, "event_auto_claim_enabled", "Auto-Claim Event Quest", "Automatically talk to Special NPC when all Event Quest goals are met")
    hub:addPairedButtons(evBox, {
        Text = "TP to Frost Wraith",
        Func = function()
            local ok, err = QuestService.tpToSpecialNpc("FrostWraith")
            hub:notify("Live Event", ok and "Warped to Frost Wraith" or tostring(err), 2, ok and "compass" or "alert-triangle")
        end,
    }, {
        Text = "TP to Demon Broker",
        Func = function()
            local ok, err = QuestService.tpToSpecialNpc("DemonBroker")
            hub:notify("Live Event", ok and "Warped to Demon Broker" or tostring(err), 2, ok and "compass" or "alert-triangle")
        end,
    })

    local skills = Registry.getUnlockedSkills()
    local specialList = type(skills) == "table" and skills.SpecialSkills or {}
    if type(specialList) == "table" and #specialList > 0 then
        local modeOpts = {}
        local modeLookup = {}
        local sCfg = Registry.getSpecialSkillConfig()
        for _, skillId in ipairs(specialList) do
            local modes = nil
            if type(sCfg) == "table" and type(sCfg.GetModes) == "function" then
                local okM, resM = pcall(sCfg.GetModes, skillId)
                if okM and type(resM) == "table" then
                    modes = resM
                end
            end
            if type(modes) == "table" then
                for k, v in pairs(modes) do
                    local mName = (type(v) == "string" and #v > 0 and v) or (type(k) == "string" and v == true and k) or nil
                    if mName then
                        local opt = string.format("%s: %s", tostring(skillId), tostring(mName))
                        table.insert(modeOpts, opt)
                        modeLookup[opt] = { skillId = tostring(skillId), mode = tostring(mName) }
                    end
                end
            end
        end
        table.sort(modeOpts)
        if #modeOpts > 0 then
            evBox:AddDropdown("special_skill_mode_dd", {
                Values = modeOpts,
                Default = modeOpts[1],
                Text = "Special Skill Mode",
                Callback = function(val)
                    local item = modeLookup[tostring(val)]
                    if item then
                        State.fireRemote({ "Setting", item.skillId .. "Mode", item.mode })
                    end
                end,
            })
        else
            evBox:AddLabel({
                Text = "Special Skill Mode: Unlocked (" .. tostring(#specialList) .. "), no modes exposed",
                DoesWrap = true,
            })
        end
    else
        evBox:AddLabel({
            Text = "Special Skill Mode: No Special Skills unlocked yet",
            DoesWrap = true,
        })
    end
end

local function buildQuestsRanksTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Quests & Ranks", "award")

    local qBox = hub:addLeftGroupbox(tab, "Sath Main Quest & Claims", "check-circle")
    ctx.questLabel = enableRichText(qBox:AddLabel({
        Text = QuestService.getDetailedMainQuestText(),
        DoesWrap = true,
    }))
    addToggle(qBox, "q_auto_main", "Auto Claim Main Quest", "Automatically turn in Sath Main Quest when every requirement is met")
    addToggle(qBox, "q_auto_tutorial", "Auto Complete Tutorial", "Complete safe unfinished TutorialRemote steps every 15s")
    addToggle(qBox, "q_auto_daily", "Auto Claim Daily Quests", "Claim completed Daily Quests automatically")
    addToggle(qBox, "q_auto_weekly", "Auto Claim Weekly Quests", "Claim completed Weekly Quests automatically")
    addToggle(qBox, "q_auto_collection", "Auto Claim Collections", "Claim newly discovered Item Collection rewards")
    addToggle(qBox, "q_auto_index", "Auto Claim Index Sets", "Claim completed 5-piece Hunt Index set rewards")

    hub:addPairedButtons(qBox, {
        Text = "Claim Main Now",
        Func = function()
            local ok = QuestService.claimMainNow(true)
            hub:notify("Quests", ok and "Claimed Sath Main Quest" or "Sath turn-in did not advance quest", 2, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Claim Daily/Weekly",
        Func = function()
            local c = QuestService.claimDailyNow() + QuestService.claimWeeklyNow()
            hub:notify("Quests", "Claimed " .. tostring(c) .. " periodic quest(s)", 2, "check")
        end,
    })

    hub:addPairedButtons(qBox, {
        Text = "Claim Collections",
        Func = function()
            local c = QuestService.claimCollectionsNow()
            hub:notify("Collection", "Claimed " .. tostring(c) .. " item reward(s)", 2, "sparkles")
        end,
    }, {
        Text = "Claim Index Sets",
        Func = function()
            local c = QuestService.claimIndexSetsNow()
            hub:notify("Hunt Index", "Claimed " .. tostring(c) .. " set reward(s)", 2, "sparkles")
        end,
    })

    local rankBox = hub:addRightGroupbox(tab, "Rank & Alive-Time Progress", "crown")
    ctx.rankLabel = enableRichText(rankBox:AddLabel({
        Text = formatRankProgressRichText(),
        DoesWrap = true,
    }))

    pcall(buildQuestPriorityBox, ctx, tab)
    pcall(buildLiveEventsBox, ctx, tab)
end

-- --- Tab 8: Upgrades & Shop ---
local function buildUpgradesShopTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Upgrades & Shop", "trending-up")

    local upBox = hub:addLeftGroupbox(tab, "Stat Multiplier Upgrades", "trending-up")
    addToggle(upBox, "up_auto_multi", "Auto Buy Multipliers", "Automatically upgrade stat multipliers using Tokens")
    ctx.upgradeStatusLabel = upBox:AddLabel({
        Text = UpgradeService.getAutoStatusText(),
        DoesWrap = true,
    })
    addToggle(upBox, "up_strict_priority", "Strict Priority Saving", "Save tokens for highest-priority enabled stat first")
    upBox:AddDropdown("up_buy_mode", {
        Values = { "Match Active Training", "Priority Order", "Cheapest First" },
        Default = Config.get("up_buy_mode"),
        Text = "Auto-Buy Mode",
        Callback = function(val)
            Config.set("up_buy_mode", tostring(val))
        end,
    })

    local prioChoices = { "PP", "BT", "FS", "MS", "JF", "None" }
    for idx = 1, 5 do
        local key = "up_priority_" .. tostring(idx)
        upBox:AddDropdown(key, {
            Values = prioChoices,
            Default = Config.get(key),
            Text = "Priority #" .. tostring(idx),
            Callback = function(val)
                Config.set(key, tostring(val))
            end,
        })
    end

    upBox:AddDropdown("up_multi_stats", {
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Default = multiMapToArray(Config.get("up_multi_stats")),
        Multi = true,
        Text = "Cheapest-Mode Stats",
        Callback = function(val)
            Config.set("up_multi_stats", cleanMultiMap(val))
        end,
    })
    upBox:AddInput("up_token_reserve", {
        Default = tostring(Config.get("up_token_reserve") or 0),
        Text = "Keep Tokens Buffer",
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("up_token_reserve", tonumber(val) or 0)
        end,
    })

    ctx.upgradeBtns = {}
    for _, code in ipairs({ "FS", "BT", "PP", "MS", "JF" }) do
        ctx.upgradeBtns[code] = upBox:AddButton({
            Text = UpgradeService.getButtonLabel(code),
            Func = function()
                local price = UpgradeService.getUpgradeInfo(code)
                local ok = UpgradeService.upgradeStat(code)
                hub:notify(
                    "Multiplier",
                    ok and ("Upgraded " .. code .. " (" .. State.formatNumber(price) .. " Tokens)") or ("Cannot upgrade " .. code .. " (need " .. State.formatNumber(price) .. ")"),
                    2,
                    ok and "check" or "alert-triangle"
                )
            end,
        })
    end
    upBox:AddButton({
        Text = "Upgrade Enabled Now",
        Func = function()
            local n = UpgradeService.upgradeAllAffordable()
            hub:notify("Multiplier", "Purchased " .. tostring(n) .. " multiplier upgrade(s)", 2, "coins")
        end,
    })

    local packBox = hub:addRightGroupbox(tab, "Shard Packs & Exclusive Shop", "shopping-bag")
    local packOpts = {}
    for _, p in ipairs(Registry.getPacks()) do
        table.insert(packOpts, p.label)
    end
    if #packOpts == 0 then
        table.insert(packOpts, "#1 Default Pack")
    end
    ctx.packOpts = packOpts
    packBox:AddDropdown("pack_select_dd", {
        Values = packOpts,
        Default = findOptionByPattern(packOpts, Config.get("pack_id"), "^#(%d+)"),
        Text = "Shard Collector Pack",
        Callback = function(val)
            local id = tonumber(string.match(tostring(val), "^#(%d+)")) or 1
            Config.set("pack_id", id)
        end,
    })
    packBox:AddDropdown("pack_roll_count_dd", {
        Values = { "1", "3", "9" },
        Default = tostring(Config.get("pack_roll_count") or 1),
        Text = "Roll Count",
        Callback = function(val)
            Config.set("pack_roll_count", tonumber(val) or 1)
        end,
    })
    addToggle(packBox, "pack_auto_roll", "Auto Roll Selected Pack", "Roll selected pack automatically while Shards exceed reserve")
    addToggle(packBox, "pack_suppress_popup", "Hide Roll Popup", "Automatically hide pack claim modal and CraftFrame during rolls")
    addToggle(packBox, "pack_stop_when_owned", "Stop When Pack 100% Owned", "Pause auto-roll once every non-Shard item in the selected pack is owned")
    addToggle(packBox, "pack_auto_advance", "Auto Advance Next Pack", "Automatically switch to the next unowned pack when current pack is complete")
    packBox:AddInput("pack_shard_reserve", {
        Default = tostring(Config.get("pack_shard_reserve") or 0),
        Text = "Shard Reserve Floor",
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("pack_shard_reserve", tonumber(val) or 0)
        end,
    })
    packBox:AddButton({
        Text = "Roll Selected Pack Now",
        Func = function()
            local id = tonumber(Config.get("pack_id")) or 1
            local cnt = tonumber(Config.get("pack_roll_count")) or 1
            GearService.rollPack(id, cnt)
            hub:notify("Shard Pack", string.format("Rolled Pack #%d x%d", id, cnt), 2, "sparkles")
        end,
    })

    if type(packBox.AddDivider) == "function" then
        packBox:AddDivider()
    end

    local shopItems = Registry.getShopItems()
    local shopOpts = {}
    local shopLookup = {}
    for _, it in ipairs(shopItems) do
        table.insert(shopOpts, it.label)
        shopLookup[it.label] = it.id
    end
    if #shopOpts == 0 then
        table.insert(shopOpts, "(No Shop Items Loaded)")
    end
    local selectedShopLabel = shopOpts[1]
    packBox:AddDropdown("shop_item_dd", {
        Values = shopOpts,
        Default = shopOpts[1],
        Text = "Exclusive Shop Item",
        Callback = function(val)
            selectedShopLabel = tostring(val)
        end,
    })
    packBox:AddButton({
        Text = "Buy Selected Shop Item",
        Func = function()
            local id = shopLookup[selectedShopLabel]
            if id then
                GearService.buyShopItem(id)
                hub:notify("Shop", "Requested purchase: " .. selectedShopLabel, 3, "shopping-bag")
            else
                hub:notify("Shop", "No valid shop item selected", 2, "alert-triangle")
            end
        end,
    })
end

-- --- Tab 9: Radar & Travel ---
local function buildRadarTravelTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Radar & Travel", "compass")

    local radarBox = hub:addLeftGroupbox(tab, "Player Radar & Threat Inspector", "radar")
    local function buildPlayerOpts()
        local list = RadarService.getPlayerList()
        local opts = {}
        for _, item in ipairs(list) do
            table.insert(opts, item.label)
        end
        if #opts == 0 then
            table.insert(opts, "(No Other Players)")
        end
        return opts
    end

    local plrOpts = buildPlayerOpts()
    ctx.selectedRadarPlayer = RadarService.findPlayerByName(plrOpts[1])
    local plrDd = radarBox:AddDropdown("radar_player_dd", {
        Values = plrOpts,
        Default = plrOpts[1],
        Text = "Select Player",
        Callback = function(val)
            ctx.selectedRadarPlayer = RadarService.findPlayerByName(tostring(val))
            if ctx.radarLabel then
                ctx.setLabelIfChanged("radar", ctx.radarLabel, RadarService.formatInspectText(ctx.selectedRadarPlayer))
            end
        end,
    })

    ctx.radarLabel = enableRichText(radarBox:AddLabel({
        Text = "Loading player info...",
        DoesWrap = true,
    }))
    task.defer(function()
        pcall(function()
            if ctx.radarLabel then
                ctx.setLabelIfChanged("radar", ctx.radarLabel, RadarService.formatInspectText(ctx.selectedRadarPlayer))
            end
        end)
    end)

    radarBox:AddToggle("radar_spectate", {
        Text = "Spectate Selected Player",
        Default = false,
        Tooltip = "Focus camera on selected player; toggle off to restore",
        Callback = function(val)
            if val == true and ctx.selectedRadarPlayer then
                RadarService.setSpectate(ctx.selectedRadarPlayer)
            else
                RadarService.stopSpectate()
            end
        end,
    })

    hub:addPairedButtons(radarBox, {
        Text = "TP to Player",
        Func = function()
            if ctx.selectedRadarPlayer and RadarService.tpToPlayer(ctx.selectedRadarPlayer) then
                hub:notify("Radar", "Teleported to " .. ctx.selectedRadarPlayer.Name, 2, "compass")
            else
                hub:notify("Radar", "Target player unavailable", 2, "alert-triangle")
            end
        end,
    }, {
        Text = "Refresh Players",
        Func = function()
            local fresh = buildPlayerOpts()
            if plrDd and type(plrDd.SetValues) == "function" then
                pcall(plrDd.SetValues, plrDd, fresh)
                pcall(plrDd.SetValue, plrDd, fresh[1])
            end
            ctx.selectedRadarPlayer = RadarService.findPlayerByName(fresh[1])
            if ctx.radarLabel then
                ctx.setLabelIfChanged("radar", ctx.radarLabel, RadarService.formatInspectText(ctx.selectedRadarPlayer))
            end
        end,
    })

    local klBox = hub:addLeftGroupbox(tab, "Defeat Log / Revenge / Squad (1.24)", "shield")
    ctx.killLogLabel = enableRichText(klBox:AddLabel({
        Text = KillLogService.getSummaryText(),
        DoesWrap = true,
    }))
    addToggle(klBox, "squad_prevent_ally_dmg", "Prevent Damage to Ally Squads", "Keep game AllyFriendlyFire setting enabled")
    klBox:AddDropdown("surv_threat_alert_action", {
        Values = { "Alert Only", "Evade", "Server Hop" },
        Default = Config.get("surv_threat_alert_action"),
        Text = "KillLog Threat Action",
        Tooltip = "Action when a Black List, Enemy Squad, or Revenge player is in server",
        Callback = function(val)
            Config.set("surv_threat_alert_action", tostring(val))
        end,
    })
    hub:addPairedButtons(klBox, {
        Text = "Refresh KillLog",
        Func = function()
            KillLogService.refresh()
            if ctx.killLogLabel then
                ctx.setLabelIfChanged("killlog", ctx.killLogLabel, KillLogService.getSummaryText())
            end
        end,
    }, {
        Text = "Warp Revenge",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.warpToRevenge(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Warped to " .. ctx.selectedRadarPlayer.Name) or "Warp failed/throttled", 2, ok and "compass" or "alert-triangle")
            end
        end,
    })
    hub:addPairedButtons(klBox, {
        Text = "Save BlackList",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.saveToBlackList(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("BlackListed " .. ctx.selectedRadarPlayer.Name) or "Save failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    }, {
        Text = "Remove BlackList",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.removeFromBlackList(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Removed " .. ctx.selectedRadarPlayer.Name) or "Remove failed/throttled", 2, ok and "check" or "alert-triangle")
            end
        end,
    })
    klBox:AddButton({
        Text = "Toggle Player Tag",
        Func = function()
            if ctx.selectedRadarPlayer then
                local ok = KillLogService.toggleTag(ctx.selectedRadarPlayer.UserId)
                hub:notify("KillLog", ok and ("Toggled tag for " .. ctx.selectedRadarPlayer.Name) or "Tag failed/throttled", 2, ok and "tag" or "alert-triangle")
            end
        end,
    })

    local tpBox = hub:addRightGroupbox(tab, "Quick-Teleport Hub", "map")
    local tpOpts = { "SafeZone", "Sky Perch (In-Bounds)", "Outside SafeZone" }
    local tpLookup = {}
    for _, statKey in ipairs({ "FS", "BT", "PP" }) do
        for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
            if area.part then
                table.insert(tpOpts, area.label)
                tpLookup[area.label] = { kind = "train", stat = statKey, area = area }
            end
        end
    end
    for _, z in ipairs(Registry.getMonsterZones()) do
        local lbl = "[Mob] " .. z.label
        table.insert(tpOpts, lbl)
        tpLookup[lbl] = { kind = "mob", zone = z }
    end
    for _, padStat in ipairs({ "MS", "JF" }) do
        local pads = Registry.getAfkPads(padStat)
        if pads[1] then
            local lbl = "[Gym] AFK " .. padStat .. " Pad"
            table.insert(tpOpts, lbl)
            tpLookup[lbl] = { kind = "pad", part = pads[1] }
        end
    end
    for _, npc in ipairs(Registry.getNPCs()) do
        local lbl = "[NPC] " .. npc.name
        table.insert(tpOpts, lbl)
        tpLookup[lbl] = { kind = "npc", npc = npc }
    end

    local selectedTp = tpOpts[1]
    tpBox:AddDropdown("quick_tp_dd", {
        Values = tpOpts,
        Default = tpOpts[1],
        Text = "Destination",
        Callback = function(val)
            selectedTp = tostring(val)
        end,
    })
    tpBox:AddButton({
        Text = "Teleport Now",
        Func = function()
            if selectedTp == "SafeZone" then
                Movement.tpToSafeZone()
            elseif selectedTp == "Sky Perch (In-Bounds)" then
                Movement.tpToSkyPerch()
            elseif selectedTp == "Outside SafeZone" then
                Movement.tpToOutsideSafeZone()
            else
                local entry = tpLookup[selectedTp]
                if entry and entry.kind == "train" then
                    local cf, useSky = Registry.computeSafeStandCFrame(entry.area.part, entry.stat)
                    if cf then
                        Movement.tpTo(cf, { skyPlatform = useSky })
                    end
                elseif entry and entry.kind == "mob" then
                    Movement.hoverAbove(entry.zone.position, tonumber(Config.get("cb_hover_height")) or 26)
                elseif entry and entry.kind == "pad" then
                    Movement.tpTo(CFrame.new(entry.part.Position + Vector3.new(0, 3.2, 0)), { skyPlatform = false })
                elseif entry and entry.kind == "npc" then
                    Movement.tpTo(CFrame.new(entry.npc.position + Vector3.new(0, 3, 4)), { skyPlatform = false })
                end
            end
            hub:notify("Travel", "Teleported to " .. selectedTp, 2, "compass")
        end,
    })
end

-- --- Tab 10: Perf & Webhook ---
local function buildPerfWebhookTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Perf & Webhook", "cpu")

    local perfBox = hub:addLeftGroupbox(tab, "AFK, FPS & Privacy", "cpu")
    addToggle(perfBox, "perf_vfx_nuke", "SPTS Effects Cleaner", "Clear Workspace.Effects visual beams on spawn", function(val)
        PerfService.applyVfxNuke(val)
    end)
    addToggle(perfBox, "perf_hide_drop_vfx", "Hide DropVFX & XP", "Clear Workspace DropVFX clones and hide real XP frames", function(val)
        PerfService.applyHideDropVfx(val)
    end)
    addToggle(perfBox, "perf_extreme_afk", "Extreme AFK Mode", "Combine effects cleaner, low lighting, and Hide Other Players", function(val)
        PerfService.applyExtremeAfk(val)
    end)
    addToggle(perfBox, "perf_3d_disabled", "Disable 3D Rendering", "Turn off 3D viewport rendering for ultra-low GPU/RAM usage", function(val)
        PerfService.set3dRenderDisabled(val)
    end)
    addToggle(perfBox, "perf_streamer_privacy", "Streamer Privacy Mode", "Hide overhead name tag and PlayerList while recording", function(val)
        PerfService.applyStreamerPrivacy(val)
    end)
    addToggle(perfBox, "perf_auto_save", "Auto-Save spts.json", "Automatically save GenesisHub/settings/spts.json on changes")

    perfBox:AddButton({
        Text = "Restore 3D Render",
        Func = function()
            Config.set("perf_3d_disabled", false)
            PerfService.set3dRenderDisabled(false)
            hub:notify("Render", "3D Rendering restored", 2, "check")
        end,
    })

    local whBox = hub:addRightGroupbox(tab, "Discord Webhook Telemetry", "bell")
    addToggle(whBox, "wh_enabled", "Scheduled Webhook", "Send periodic session stats embed to Discord")
    whBox:AddInput("wh_url", {
        Default = tostring(Config.get("wh_url") or ""),
        Text = "Discord Webhook URL",
        Finished = true,
        Callback = function(val)
            Config.set("wh_url", tostring(val))
        end,
    })
    addSlider(whBox, "wh_interval_min", "Summary Interval", 10, 180, 0, " min")
    addToggle(whBox, "wh_rare_drop", "Alert Rank & Gear Drops", "Send instant alert on Rank change or new gear drops")
    hub:addPairedButtons(whBox, {
        Text = "Send Test",
        Func = function()
            local ok, err = WebhookService.sendTest()
            hub:notify("Webhook", ok and "Test webhook queued" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    }, {
        Text = "Send Summary Now",
        Func = function()
            local ok, err = WebhookService.sendSummaryNow(Watcher.getPerfSnapshot().fps)
            hub:notify("Webhook", ok and "Summary embed queued" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    })
end

-- --- Tab 11: Settings (Native Obsidian SaveManager & ThemeManager) ---
local function buildSettingsTab(ctx, onUnload)
    local hub = ctx.hub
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

    if settingsTab then
        local diagBox = (settingsTab._rightTabbox and settingsTab._rightTabbox:AddTab("Debug"))
            or hub:addRightGroupbox(settingsTab, "Diagnostics & Watcher", "terminal")
        if diagBox then
            hub:addPairedButtons(diagBox, {
                Text = "Dump Diag JSON",
                Func = function()
                    local ok, res = Watcher.dumpNow()
                    hub:notify("Diagnostics", ok and ("Saved " .. tostring(res)) or ("Failed: " .. tostring(res)), 3, ok and "check" or "alert-triangle")
                end,
            }, {
                Text = "Copy Diag Summary",
                Func = function()
                    local s = State.getAllStats()
                    local c = Registry.getDiscoveredCounts()
                    local summary = string.format(
                        "SPTS v4 | Rank=%s | TP=%s | Tokens=%s | Shards=%s | MQ=#%d | FS(%d) BT(%d) PP(%d) Mobs(%d) W(%d) DB(%d) CH(%d) Packs(%d) Shop(%d)",
                        tostring(s.Rank), State.formatNumber(s.TP), State.formatNumber(s.Tokens), State.formatNumber(s.Shards),
                        tonumber(s.MainQuestNo) or 0, c.fsAreas, c.btAreas, c.ppAreas, c.monsterZones, c.legWeights, c.dumbbells, c.chains, c.packs, c.shopItems
                    )
                    local ok = copyText(summary)
                    hub:notify("Diagnostics", ok and "Copied summary to clipboard" or "Clipboard unavailable", 3, ok and "check" or "alert-triangle")
                end,
            })
            hub:addPairedButtons(diagBox, {
                Text = "Save spts.json Now",
                Func = function()
                    local ok = Config.save()
                    hub:notify("Config", ok and "Saved spts.json" or "Save failed", 2, ok and "check" or "alert-triangle")
                end,
            }, {
                Text = "Run Live Self-Test",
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
                    })
                    if not okCall then
                        Watcher.recordAction("SELFTEST_ERR", tostring(ok))
                        hub:notify("Self-Test Error", tostring(ok), 5, "alert-triangle")
                        return
                    end
                    hub:notify("Self-Test", tostring(summary), 4, ok and "check" or "alert-triangle")
                end,
            })
        end
    end
end

-- --- Live UI Refresh Loop ---
local function startLiveRefreshLoop(ctx)
    local lastRefreshAt = {}
    task.spawn(function()
        while UI.running and State.running do
            local t0 = os.clock()
            local perf = Watcher.getPerfSnapshot()
            if ctx.miniHudPill and Config.get("ui_mini_hud") == true then
                pcall(function()
                    local fpsVal = tonumber(perf and perf.fps) or 0
                    ctx.miniHudPill:setText(string.format("FPS %d | %s | %s", fpsVal, tostring(State.activeMode or "Idle"), tostring(State.currentZone or "None")))
                end)
            end
            if ctx.hub and type(ctx.hub.isVisible) == "function" and ctx.hub:isVisible() then
                local now = os.clock()
                local function safeRefresh(key, lbl, fn, minIntervalSec)
                    if not lbl or not isLabelVisible(lbl) then
                        return
                    end
                    local interval = minIntervalSec or 0
                    if interval > 0 then
                        if (now - (lastRefreshAt[key] or 0)) < interval then
                            return
                        end
                        lastRefreshAt[key] = now
                    end
                    local ok, txt = pcall(fn)
                    if ok and type(txt) == "string" then
                        ctx.setLabelIfChanged(key, lbl, txt)
                    end
                end
                safeRefresh("dashStatus", ctx.dashStatusLabel, formatDashStatusRichText, 0)
                safeRefresh("dashQuest", ctx.dashQuestLabel, formatDashQuestEtaRichText, 2.0)
                safeRefresh("dashChar", ctx.dashCharLabel, formatDashCharacterRichText, 0)
                safeRefresh("dashSession", ctx.dashSessionLabel, formatDashSessionEventRichText, 2.0)
                safeRefresh("dashSystem", ctx.dashSystemLabel, formatDashSystemRichText, 0)
                safeRefresh("autoStart", ctx.autoStartLabel, formatAutoStartRichText, 4.0)
                safeRefresh("actionLog", ctx.actionLogLabel, function()
                    return Watcher.getRecentActionsText(5)
                end, 0)
                safeRefresh("trainEta", ctx.trainEtaLabel, formatQuestEtaLine, 2.0)
                safeRefresh("weightCap", ctx.weightCapLabel, TrainService.getWeightCapStatus, 2.0)
                safeRefresh("chainDbStatus", ctx.chainDbStatusLabel, TrainService.getChainDumbbellStatus, 2.0)
                safeRefresh("quest", ctx.questLabel, QuestService.getDetailedMainQuestText, 2.0)
                safeRefresh("questPriority", ctx.questPriorityLabel, formatQuestPriorityRichText, 2.0)
                safeRefresh("liveEvents", ctx.liveEventsLabel, formatLiveEventsRichText, 2.0)
                safeRefresh("rank", ctx.rankLabel, formatRankProgressRichText, 2.0)
                safeRefresh("radar", ctx.radarLabel, function()
                    return RadarService.formatInspectText(ctx.selectedRadarPlayer)
                end, 2.0)
                safeRefresh("killlog", ctx.killLogLabel, KillLogService.getSummaryText, 2.0)
                safeRefresh("rep", ctx.repLabel, RepService.getTelemetryText, 2.0)
                safeRefresh("huntIndex", ctx.huntIndexLabel, CombatService.getHuntIndexTelemetryText, 2.5)
                safeRefresh("combatStrategy", ctx.combatStrategyLabel, CombatService.getStrategySummary, 2.0)
                safeRefresh("upgradeStatus", ctx.upgradeStatusLabel, UpgradeService.getAutoStatusText, 2.0)
                if ctx.hub and ctx.hub.Toggles then
                    for _, syncKey in ipairs({ "pause_all", "cb_hunt_index_enabled", "cb_enabled", "tr_enabled" }) do
                        local tog = ctx.hub.Toggles[syncKey]
                        local cfgVal = Config.get(syncKey) == true
                        if tog and tog.Value ~= cfgVal and type(tog.SetValue) == "function" then
                            pcall(tog.SetValue, tog, cfgVal)
                        end
                    end
                    for _, pair in ipairs({
                        { cfg = "tr_enabled", id = "dash_tr_enabled" },
                        { cfg = "cb_enabled", id = "dash_cb_enabled" },
                    }) do
                        local tog = ctx.hub.Toggles[pair.id]
                        local cfgVal = Config.get(pair.cfg) == true
                        if tog and tog.Value ~= cfgVal and type(tog.SetValue) == "function" then
                            pcall(tog.SetValue, tog, cfgVal)
                        end
                    end
                end
                if ctx.hub and ctx.hub.Options and type(ctx.packOpts) == "table" then
                    local dd = ctx.hub.Options.pack_select_dd
                    local targetOpt = findOptionByPattern(ctx.packOpts, Config.get("pack_id"), "^#(%d+)")
                    if dd and targetOpt and dd.Value ~= targetOpt and type(dd.SetValue) == "function" then
                        pcall(dd.SetValue, dd, targetOpt)
                    end
                end
                if ctx.hub and ctx.hub.Options and type(ctx.huntIndexTargetOpts) == "table" then
                    local idxDd = ctx.hub.Options.cb_hunt_index_target
                    local savedIdx = tostring(Config.get("cb_hunt_index_target") or "Auto Lowest")
                    local zoneNum = tonumber(string.match(savedIdx, "Zone (%d+)"))
                    local targetOpt = zoneNum and findOptionByPattern(ctx.huntIndexTargetOpts, zoneNum, "Zone (%d+)") or "Auto Lowest"
                    if idxDd and targetOpt and idxDd.Value ~= targetOpt and type(idxDd.SetValue) == "function" then
                        pcall(idxDd.SetValue, idxDd, targetOpt)
                    end
                end
                if type(ctx.upgradeBtns) == "table" and (now - (lastRefreshAt["upgradeBtns"] or 0)) >= 2.0 then
                    lastRefreshAt["upgradeBtns"] = now
                    for code, btn in pairs(ctx.upgradeBtns) do
                        if type(btn) == "table" and type(btn.SetText) == "function" then
                            local txt = UpgradeService.getButtonLabel(code)
                            if ctx.lastBtnTexts[code] ~= txt then
                                ctx.lastBtnTexts[code] = txt
                                pcall(btn.SetText, btn, txt)
                            end
                        end
                    end
                end
            end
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

    local function notifyFn(title, text, dur, icon)
        hub:notify(title, text, dur, icon)
    end
    TrainService.setNotifier(notifyFn)
    PerfService.setNotifier(notifyFn)
    CombatService.setNotifier(notifyFn)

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
    splash:setStep(1, "Loading Universal Core...")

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

    PerfService.setToggleSync(function(key, val)
        local tog = hub.Toggles and hub.Toggles[key]
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, val == true)
        end
    end)
    CombatService.setToggleSync(function(key, val)
        local tog = hub.Toggles and hub.Toggles[key]
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, val == true)
        end
    end)
    TrainService.setToggleSync(function(key, val)
        local tog = hub.Toggles and hub.Toggles[key]
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, val == true)
        end
    end)

    Watcher.setPerfMetaProvider(function()
        return {
            uiVisible = type(hub.isVisible) == "function" and hub:isVisible() or false,
            perf = PerfService.getStats(),
        }
    end)

    local lastTexts = {}
    local ctx = {
        hub = hub,
        lastBtnTexts = {},
        dynamicRefreshers = {},
        miniHudPill = hub:addDraggablePill("FPS -- | SPTS Ready", "activity"),
        setLabelIfChanged = function(key, lbl, txt)
            if not lbl or type(lbl.SetText) ~= "function" or lastTexts[key] == txt then
                return
            end
            lastTexts[key] = txt
            pcall(lbl.SetText, lbl, txt)
        end,
    }
    if ctx.miniHudPill then
        ctx.miniHudPill:setVisible(Config.get("ui_mini_hud") == true)
    end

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
        splash:setStep(2, "Building Dashboard, Training & Gear...")
        safeBuildTab("Dashboard", buildDashboardTab)
        safeBuildTab("Training", buildTrainingTab)
        safeBuildTab("Weights & Gear", buildWeightsGearTab)

        splash:setStep(3, "Building Combat, Survival & Quests...")
        safeBuildTab("Combat & Mobs", buildCombatTab)
        safeBuildTab("Survival & PvP", buildSurvivalTab)
        safeBuildTab("Quests & Ranks", buildQuestsRanksTab)

        splash:setStep(4, "Building Upgrades, Radar & Perf...")
        safeBuildTab("Upgrades & Shop", buildUpgradesShopTab)
        safeBuildTab("Radar & Travel", buildRadarTravelTab)
        safeBuildTab("Perf & Webhook", buildPerfWebhookTab)

        splash:setStep(5, "Attaching Settings & SaveManager...")
        safeBuildTab("Settings", function(c)
            buildSettingsTab(c, onUnload)
        end)
    end)
    splash:finish()
    if not okTabs then
        Watcher.recordAction("UI_ERR", "UI.init: " .. tostring(tabsErr))
    end

    hub:selectTab(ctx.dashboardTab)
    startLiveRefreshLoop(ctx)
end

function UI.destroy()
    UI.running = false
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
