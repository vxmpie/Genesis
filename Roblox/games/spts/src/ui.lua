-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")
local CombatService = require("services/combat_service")
local GearService = require("services/gear_service")
local PerfService = require("services/perf_service")
local QuestService = require("services/quest_service")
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

-- --- Helpers ---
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

local function addToggle(groupbox, idx, text, tooltip, onChange)
    if not groupbox then
        return nil
    end
    return groupbox:AddToggle(idx, {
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

local function addSlider(groupbox, idx, text, minVal, maxVal, rounding, suffix)
    if not groupbox then
        return nil
    end
    local def = tonumber(Config.get(idx)) or minVal
    def = math.clamp(def, minVal, maxVal)
    return groupbox:AddSlider(idx, {
        Text = text,
        Default = def,
        Min = minVal,
        Max = maxVal,
        Rounding = rounding or 0,
        Suffix = suffix or "",
        Compact = false,
        Callback = function(val)
            Config.set(idx, tonumber(val) or minVal)
        end,
    })
end

local function buildDynamicTrainingZoneValues()
    local vals = { "Auto" }
    for _, statKey in ipairs({ "FS", "BT", "PP" }) do
        for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
            table.insert(vals, area.label)
        end
    end
    return vals
end

local function buildTravelCatalog()
    local labels = {}
    local map = {}
    local function addEntry(label, fn)
        table.insert(labels, label)
        map[label] = fn
    end

    addEntry("SafeZone", function()
        Movement.tpToSafeZone()
    end)
    addEntry("High Sky (Y=25000)", function()
        Movement.tpToHighSky()
    end)

    for _, npc in ipairs(Registry.getNPCs()) do
        local pos = npc.position
        addEntry("NPC: " .. npc.name, function()
            Movement.tpTo(CFrame.new(pos + Vector3.new(0, 3, 4)), { skyPlatform = false })
        end)
    end

    for _, statKey in ipairs({ "FS", "BT", "PP" }) do
        for _, area in ipairs(Registry.getTrainingAreas(statKey)) do
            if area.part then
                local partRef = area.part
                local sk = statKey
                addEntry(string.format("[%s] %s", statKey, area.label), function()
                    local cf, useSky = Registry.computeSafeStandCFrame(partRef, sk)
                    if cf then
                        Movement.tpTo(cf, { skyPlatform = useSky })
                    end
                end)
            end
        end
    end

    for _, z in ipairs(Registry.getMonsterZones()) do
        local zPos = z.position
        addEntry("Mob: " .. z.label, function()
            Movement.hoverAbove(zPos, tonumber(Config.get("cb_hover_height")) or 26)
        end)
    end

    for _, statKey in ipairs({ "MS", "JF" }) do
        local pads = Registry.getAfkPads(statKey)
        if pads[1] then
            local pPos = pads[1].Position
            addEntry("Gym AFK: " .. statKey, function()
                Movement.tpTo(CFrame.new(pPos + Vector3.new(0, 3.2, 0)), { skyPlatform = false })
            end)
        end
    end

    return labels, map
end

-- --- Tab Builders ---
local function buildOverviewTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Overview", "activity")
    ctx.overviewTab = tab

    local left = tab:AddLeftGroupbox("Live Player Telemetry")
    ctx.statsLabel = enableRichText(left:AddLabel("Loading stats...", true))
    ctx.ratesLabel = enableRichText(left:AddLabel("Calculating rates...", true))

    local right = tab:AddRightGroupbox("Control & Diagnostics")
    ctx.statusLabel = enableRichText(right:AddLabel("Status: Idle", true))

    addToggle(right, "pause_all", "Master Pause All", "Pauses all training, combat, and auto-claim loops", function(val)
        State.setPaused(val)
    end)

    addToggle(right, "ui_mini_hud", "Show Mini HUD Pill", "Draggable live status pill", function(val)
        if ctx.miniHudPill then
            ctx.miniHudPill:setVisible(val)
        end
    end)

    right:AddButton({
        Text = "Refresh Game Registry",
        Func = function()
            Registry.refresh()
            local c = Registry.getDiscoveredCounts()
            hub:notify(
                "Registry Refreshed",
                string.format("FS:%d BT:%d PP:%d Mobs:%d Packs:%d", c.fsAreas, c.btAreas, c.ppAreas, c.monsterZones, c.packs),
                4,
                "refresh-cw"
            )
        end,
    })

    right:AddButton({
        Text = "Dump Diagnostics (spts_diag.json)",
        Func = function()
            local ok, pathOrErr = Watcher.dumpNow()
            if ok then
                hub:notify("Diagnostics", "Saved " .. tostring(pathOrErr), 3, "check")
            else
                hub:notify("Diagnostics Error", tostring(pathOrErr), 4, "alert-triangle")
            end
        end,
    })

    right:AddButton({
        Text = "Reset Session Baseline",
        Func = function()
            State.captureBaseline()
            hub:notify("Session", "Session gain/hr baseline reset", 3, "refresh-cw")
        end,
    })
end

local function buildTrainTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Training", "dumbbell")

    local left = tab:AddLeftGroupbox("Auto Training Engine")
    addToggle(left, "tr_enabled", "Enable Auto Train", "Runs selected training mode automatically")

    left:AddDropdown("tr_mode", {
        Text = "Training Mode",
        Values = { "Single Stat", "Smart Balanced", "Main Quest Auto", "Target Queue" },
        Default = Config.get("tr_mode"),
        Callback = function(val)
            Config.set("tr_mode", val)
        end,
    })

    left:AddDropdown("tr_stat", {
        Text = "Single Stat Target",
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Default = Config.get("tr_stat"),
        Callback = function(val)
            Config.set("tr_stat", val)
        end,
    })

    left:AddDropdown("tr_zone_mode", {
        Text = "Zone Selection",
        Values = { "Auto Best", "Manual" },
        Default = Config.get("tr_zone_mode"),
        Callback = function(val)
            Config.set("tr_zone_mode", val)
        end,
    })

    local zoneVals = buildDynamicTrainingZoneValues()
    left:AddDropdown("tr_manual_zone", {
        Text = "Manual Training Area",
        Values = zoneVals,
        Default = Config.get("tr_manual_zone") ~= "" and Config.get("tr_manual_zone") or "Auto",
        Callback = function(val)
            Config.set("tr_manual_zone", val == "Auto" and "" or val)
        end,
    })

    left:AddDropdown("tr_bt_mode", {
        Text = "BT Pool Mode",
        Values = { "Safe AFK", "Death-Train" },
        Default = Config.get("tr_bt_mode"),
        Callback = function(val)
            Config.set("tr_bt_mode", val)
        end,
    })

    addSlider(left, "tr_bt_safety_mult", "BT Safe AFK Multiplier", 1.5, 5.0, 1, "x")
    addToggle(left, "tr_dual_bt_fs", "Dual-Train FS + BT", "Hold Dumbbell while soaking in BT pool")
    addToggle(left, "tr_concurrent_ms_jf", "Concurrent MS/JF Tick", "Fire MS/JF remotes while training other stats")

    left:AddDropdown("tr_ms_jf_method", {
        Text = "MS / JF Method",
        Values = { "Remote", "Gym AFK" },
        Default = Config.get("tr_ms_jf_method"),
        Callback = function(val)
            Config.set("tr_ms_jf_method", val)
        end,
    })

    local right = tab:AddRightGroupbox("Weights, Chains, Dumbbells & Queue")
    addToggle(right, "tr_auto_weight", "Auto Best Leg Weight")
    addSlider(right, "tr_manual_weight", "Manual Leg Weight Tier", 0, math.max(9, #Registry.getLegWeights()), 0, "")
    right:AddButton({
        Text = "Apply Manual Leg Weight Now",
        Func = function()
            TrainService.applyLegWeightNow(Config.get("tr_manual_weight"))
            hub:notify("Training", "Applied Leg Weight tier " .. tostring(Config.get("tr_manual_weight")), 2)
        end,
    })

    addToggle(right, "tr_auto_dumbbell", "Auto Best Dumbbell")
    addSlider(right, "tr_manual_dumbbell", "Manual Dumbbell Tier", 0, math.max(7, #Registry.getDumbbells()), 0, "")
    right:AddButton({
        Text = "Apply Manual Dumbbell Now",
        Func = function()
            TrainService.applyDumbbellNow(Config.get("tr_manual_dumbbell"))
        end,
    })

    addToggle(right, "tr_auto_chain", "Auto Best Body Chain")
    addSlider(right, "tr_manual_chain", "Manual Body Chain Tier", 0, math.max(4, #Registry.getBodyChains()), 0, "")
    right:AddButton({
        Text = "Apply Manual Chain Now",
        Func = function()
            TrainService.applyBodyChainNow(Config.get("tr_manual_chain"))
        end,
    })

    for _, item in ipairs({
        { key = "tr_target_fs", text = "Target Queue FS" },
        { key = "tr_target_bt", text = "Target Queue BT" },
        { key = "tr_target_pp", text = "Target Queue PP" },
        { key = "tr_target_ms", text = "Target Queue MS" },
        { key = "tr_target_jf", text = "Target Queue JF" },
    }) do
        right:AddInput(item.key, {
            Text = item.text,
            Default = tostring(Config.get(item.key) or "1B"),
            Placeholder = "e.g. 1B, 500T, 1Qa",
            Finished = true,
            Callback = function(val)
                Config.set(item.key, tostring(val or ""))
            end,
        })
    end
end

local function buildCombatTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Combat & Survival", "swords")

    local left = tab:AddLeftGroupbox("Mob / Gang Auto-Farm")
    addToggle(left, "cb_enabled", "Enable Auto Mob Farm", "Hovers safely above mobs and rotates skills")
    addToggle(left, "cb_quest_override", "Quest Mob Override", "Prioritizes Sath Main Quest kill targets")
    addToggle(left, "cb_pause_train_when_mob", "Pause Training During Combat")

    left:AddDropdown("cb_zone_mode", {
        Text = "Monster Zone Mode",
        Values = { "Auto Best Safe", "Manual" },
        Default = Config.get("cb_zone_mode"),
        Callback = function(val)
            Config.set("cb_zone_mode", val)
        end,
    })

    local zoneLabels = {}
    local zoneIdByLabel = {}
    for _, z in ipairs(Registry.getMonsterZones()) do
        table.insert(zoneLabels, z.label)
        zoneIdByLabel[z.label] = z.id
    end
    if #zoneLabels == 0 then
        table.insert(zoneLabels, "Zone 1")
        zoneIdByLabel["Zone 1"] = 1
    end

    left:AddDropdown("cb_manual_zone_dd", {
        Text = "Manual Monster Zone",
        Values = zoneLabels,
        Default = zoneLabels[1],
        Callback = function(val)
            Config.set("cb_manual_zone", zoneIdByLabel[val] or 1)
        end,
    })

    left:AddDropdown("cb_skill_mode", {
        Text = "Skill Rotation Mode",
        Values = { "Auto Smart", "Manual" },
        Default = Config.get("cb_skill_mode"),
        Callback = function(val)
            Config.set("cb_skill_mode", val)
        end,
    })

    left:AddDropdown("cb_manual_skills", {
        Text = "Manual Skills",
        Values = { "SwordRain", "SlamHammer", "SoulAttack", "SpherePunch", "BulletPunch", "Punch" },
        Multi = true,
        Default = Config.get("cb_manual_skills"),
        Callback = function(val)
            if type(val) == "table" then
                Config.set("cb_manual_skills", val)
            end
        end,
    })

    addSlider(left, "cb_hover_height", "Safe Hover Height", 12, 60, 0, " studs")
    addToggle(left, "cb_use_punch_fallback", "Allow Punch Dip Fallback")

    local right = tab:AddRightGroupbox("Respawn & Anti-PvP Survival")
    addToggle(right, "surv_auto_respawn", "Auto Respawn on Death")
    addToggle(right, "surv_return_spot", "Return to Farm Spot After Respawn")
    addToggle(right, "surv_auto_invis", "Auto Invisibility (PP >= 100)")
    addToggle(right, "surv_low_hp_evade", "Low-HP Anti-PvP Evade")
    addSlider(right, "surv_low_hp_pct", "Evade HP Threshold", 10, 75, 0, "%")

    right:AddDropdown("surv_evade_dest", {
        Text = "Evade Destination",
        Values = { "High Sky", "SafeZone" },
        Default = Config.get("surv_evade_dest"),
        Callback = function(val)
            Config.set("surv_evade_dest", val)
        end,
    })

    addToggle(right, "surv_hop_on_grief", "Anti-Grief Server Hop")
    addSlider(right, "surv_grief_deaths", "Grief Deaths Trigger", 2, 10, 0, "")
    addSlider(right, "surv_grief_window", "Grief Window", 30, 300, 0, "s")

    right:AddButton({
        Text = "Manual Evade to High Sky",
        Func = function()
            Movement.tpToHighSky()
            hub:notify("Survival", "Teleported to High Sky", 2)
        end,
    })
    right:AddButton({
        Text = "Manual Teleport to SafeZone",
        Func = function()
            Movement.tpToSafeZone()
            hub:notify("Survival", "Teleported to SafeZone", 2)
        end,
    })
end

local function buildQuestsTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Quests & Upgrades", "scroll-text")

    local left = tab:AddLeftGroupbox("Quests, Collection & Hunt Index")
    ctx.questLabel = enableRichText(left:AddLabel("Main Quest: Loading...", true))

    addToggle(left, "q_auto_main", "Auto Claim Sath Main Quest")
    addToggle(left, "q_auto_daily", "Auto Claim Daily Quests")
    addToggle(left, "q_auto_weekly", "Auto Claim Weekly Quests")
    addToggle(left, "q_auto_collection", "Auto Claim Collection Rewards")
    addToggle(left, "q_auto_index", "Auto Claim Hunt Index Sets")

    left:AddButton({
        Text = "Claim Sath Main Quest Now",
        Func = function()
            QuestService.claimMainNow(true)
            hub:notify("Quests", "Triggered Sath Main Quest claim", 2, "check")
        end,
    })
    left:AddButton({
        Text = "Claim Daily & Weekly Now",
        Func = function()
            local c = QuestService.claimDailyNow() + QuestService.claimWeeklyNow()
            hub:notify("Quests", "Claimed " .. tostring(c) .. " daily/weekly quest(s)", 2, "check")
        end,
    })
    left:AddButton({
        Text = "Claim Collection & Index Sets Now",
        Func = function()
            local c = QuestService.claimCollectionsNow() + QuestService.claimIndexSetsNow()
            hub:notify("Quests", "Claimed " .. tostring(c) .. " collection/index reward(s)", 2, "sparkles")
        end,
    })

    local right = tab:AddRightGroupbox("Stat Multiplier Upgrades")
    addToggle(right, "up_auto_multi", "Auto Upgrade Cheapest Multiplier")

    right:AddDropdown("up_multi_stats", {
        Text = "Auto Upgrade Stats",
        Values = { "FS", "BT", "PP", "MS", "JF" },
        Multi = true,
        Default = Config.get("up_multi_stats"),
        Callback = function(val)
            if type(val) == "table" then
                Config.set("up_multi_stats", val)
            end
        end,
    })

    right:AddInput("up_token_reserve", {
        Text = "Token Reserve",
        Default = tostring(Config.get("up_token_reserve") or 0),
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("up_token_reserve", tonumber(val) or 0)
        end,
    })

    for _, code in ipairs({ "FS", "BT", "PP", "MS", "JF" }) do
        right:AddButton({
            Text = "Upgrade " .. code .. " Multiplier",
            Func = function()
                local ok, err = UpgradeService.upgradeStat(code)
                if ok then
                    hub:notify("Upgrade", "Upgraded " .. code .. " multiplier", 2, "zap")
                else
                    hub:notify("Upgrade", tostring(err or "Cannot upgrade " .. code), 2, "alert-triangle")
                end
            end,
        })
    end

    right:AddButton({
        Text = "Upgrade All Affordable Now",
        Func = function()
            local n = UpgradeService.upgradeAllAffordable()
            hub:notify("Upgrade", "Purchased " .. tostring(n) .. " multiplier(s)", 3, "zap")
        end,
    })
end

local function buildGearTravelTab(ctx)
    local hub = ctx.hub
    local tab = hub:addTab("Gear, Packs & Travel", "shopping-bag")

    local left = tab:AddLeftGroupbox("Equipment & Shard Collector Packs")
    addToggle(left, "gear_auto_best", "Auto Equip Best on New Drop")
    left:AddButton({
        Text = "Equip Best Equipment Now",
        Func = function()
            GearService.equipBestNow()
            hub:notify("Gear", "Equipped best equipment", 2, "check")
        end,
    })
    left:AddButton({
        Text = "Unequip All Equipment",
        Func = function()
            GearService.unequipAllNow()
            hub:notify("Gear", "Unequipped all equipment", 2)
        end,
    })

    local packLabels = {}
    local packIdByLabel = {}
    for _, p in ipairs(Registry.getPacks()) do
        table.insert(packLabels, p.label)
        packIdByLabel[p.label] = p.id
    end
    if #packLabels == 0 then
        table.insert(packLabels, "#1 Pack")
        packIdByLabel["#1 Pack"] = 1
    end

    left:AddDropdown("pack_select_dd", {
        Text = "Shard Pack",
        Values = packLabels,
        Default = packLabels[1],
        Callback = function(val)
            Config.set("pack_id", packIdByLabel[val] or 1)
        end,
    })

    left:AddDropdown("pack_roll_count_dd", {
        Text = "Auto Roll Count",
        Values = { "1", "3", "9" },
        Default = tostring(Config.get("pack_roll_count") or 1),
        Callback = function(val)
            Config.set("pack_roll_count", tonumber(val) or 1)
        end,
    })

    left:AddInput("pack_shard_reserve", {
        Text = "Shard Reserve",
        Default = tostring(Config.get("pack_shard_reserve") or 1000),
        Numeric = true,
        Finished = true,
        Callback = function(val)
            Config.set("pack_shard_reserve", tonumber(val) or 0)
        end,
    })

    addToggle(left, "pack_auto_roll", "Auto Roll Selected Pack")

    for _, count in ipairs({ 1, 3, 9 }) do
        left:AddButton({
            Text = "Manual Roll Pack x" .. tostring(count),
            Func = function()
                GearService.rollPack(Config.get("pack_id"), count)
                hub:notify("Shard Pack", "Rolled Pack #" .. tostring(Config.get("pack_id")) .. " x" .. tostring(count), 2, "sparkles")
            end,
        })
    end

    local right = tab:AddRightGroupbox("Exclusive Shop & Quick Travel")
    local shopLabels = {}
    local shopIdByLabel = {}
    for _, item in ipairs(Registry.getShopItems()) do
        table.insert(shopLabels, item.label)
        shopIdByLabel[item.label] = item.id
    end
    if #shopLabels == 0 then
        table.insert(shopLabels, "No Shop Items Discovered")
    end
    local selectedShopId = shopIdByLabel[shopLabels[1]]

    right:AddDropdown("shop_item_dd", {
        Text = "Exclusive Shop Item",
        Values = shopLabels,
        Default = shopLabels[1],
        Callback = function(val)
            selectedShopId = shopIdByLabel[val]
        end,
    })
    right:AddButton({
        Text = "Buy Selected Shop Item",
        Func = function()
            if selectedShopId then
                GearService.buyShopItem(selectedShopId)
                hub:notify("Shop", "Requested purchase for " .. tostring(selectedShopId), 2, "shopping-bag")
            end
        end,
    })

    local travelLabels, travelMap = buildTravelCatalog()
    local selectedTravel = travelLabels[1]
    right:AddDropdown("quick_travel_dd", {
        Text = "Quick Teleport Destination",
        Values = travelLabels,
        Default = selectedTravel,
        Callback = function(val)
            selectedTravel = val
        end,
    })
    right:AddButton({
        Text = "Teleport Now",
        Func = function()
            local fn = travelMap[selectedTravel]
            if type(fn) == "function" then
                fn()
                hub:notify("Travel", "Teleported to " .. tostring(selectedTravel), 2)
            end
        end,
    })
end

local function buildPerfWebhookTab(ctx, onUnload)
    local hub = ctx.hub
    local tab = hub:addTab("Perf & Webhook", "cpu")

    local left = tab:AddLeftGroupbox("Performance & 24/7 AFK")
    addToggle(left, "perf_vfx_nuke", "VFX & Effects Nuker", "Destroys Workspace.Effects on spawn", function(val)
        PerfService.applyVfxNuke(val)
    end)
    addToggle(left, "perf_hide_drop_vfx", "Suppress DropVFX / XP Popups", "Hides lootdrop animations", function(val)
        PerfService.applyHideDropVfx(val)
    end)
    addToggle(left, "perf_extreme_afk", "Extreme AFK / Potato Mode", "Disables shadows/post-FX, hides players, nukes VFX", function(val)
        PerfService.applyExtremeAfk(val)
    end)
    addToggle(left, "perf_3d_disabled", "Disable 3D Rendering", "Cuts GPU usage to near zero while AFK", function(val)
        PerfService.set3dRenderDisabled(val)
    end)
    left:AddButton({
        Text = "Restore 3D Rendering",
        Func = function()
            Config.set("perf_3d_disabled", false)
            PerfService.set3dRenderDisabled(false)
            hub:notify("Performance", "3D rendering restored", 2, "check")
        end,
    })

    addToggle(left, "perf_auto_save", "Auto-Save Settings (spts.json)")
    left:AddButton({
        Text = "Save Settings Now",
        Func = function()
            Config.save()
            hub:notify("Config", "Saved GenesisHub/settings/spts.json", 2, "check")
        end,
    })
    left:AddButton({
        Text = "Reset Settings to Defaults",
        Func = function()
            Config.reset()
            hub:notify("Config", "Settings reset to defaults", 3, "refresh-cw")
        end,
    })
    left:AddButton({
        Text = "Unload Genesis Hub",
        Func = function()
            if type(onUnload) == "function" then
                onUnload()
            end
        end,
    })

    local right = tab:AddRightGroupbox("Discord Webhook Telemetry")
    addToggle(right, "wh_enabled", "Enable Hourly Summary Webhook")
    addToggle(right, "wh_rare_drop", "Notify on Rank Up / New Drops")
    right:AddInput("wh_url", {
        Text = "Discord Webhook URL",
        Default = tostring(Config.get("wh_url") or ""),
        Placeholder = "https://discord.com/api/webhooks/...",
        Finished = true,
        Callback = function(val)
            Config.set("wh_url", tostring(val or ""))
        end,
    })
    addSlider(right, "wh_interval_min", "Summary Interval", 5, 180, 0, " min")
    right:AddButton({
        Text = "Send Test Webhook",
        Func = function()
            local ok, err = WebhookService.sendTest()
            hub:notify("Webhook", ok and "Test webhook sent" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    })
    right:AddButton({
        Text = "Send Summary Now",
        Func = function()
            local ok, err = WebhookService.sendSummaryNow(Watcher.getPerfSnapshot().fps)
            hub:notify("Webhook", ok and "Summary sent" or tostring(err), 3, ok and "check" or "alert-triangle")
        end,
    })
end

-- --- Live Telemetry Refresh Loop ---
local function startLiveRefreshLoops(ctx)
    task.spawn(function()
        while UI.running and State.running do
            local stats = State.getAllStats()
            local rates = State.getSessionRates()
            local perf = Watcher.getPerfSnapshot()

            if ctx.miniHudPill and Config.get("ui_mini_hud") == true then
                ctx.miniHudPill:setText(string.format(
                    "FPS %d | %s | %s",
                    perf.fps,
                    State.activeMode,
                    State.currentZone
                ))
            end

            if ctx.statsLabel and isLabelVisible(ctx.statsLabel) then
                local statsText = string.format(
                    '<font color="#F5B82E"><b>Stats</b></font>\nFS: %s | BT: %s | PP: %s\nMS: %s | JF: %s\nTP: %s | Rank: %s\nTokens: %s | Shards: %s | MQ #%d',
                    State.formatNumber(stats.FS), State.formatNumber(stats.BT), State.formatNumber(stats.PP),
                    State.formatNumber(stats.MS), State.formatNumber(stats.JF),
                    State.formatNumber(stats.TP), tostring(stats.Rank),
                    State.formatNumber(stats.Tokens), State.formatNumber(stats.Shards), stats.MainQuestNo
                )
                ctx.setLabelIfChanged("stats", ctx.statsLabel, statsText)
            end

            if ctx.ratesLabel and isLabelVisible(ctx.ratesLabel) then
                local ratesText = string.format(
                    '<font color="#4ADE80"><b>Session Gains/hr</b></font>\nFS: +%s | BT: +%s | PP: +%s\nMS: +%s | JF: +%s\nTokens: +%s | Shards: +%s\nKills: %d (%.1f/hr) | Deaths: %d',
                    State.formatNumber(rates.FS), State.formatNumber(rates.BT), State.formatNumber(rates.PP),
                    State.formatNumber(rates.MS), State.formatNumber(rates.JF),
                    State.formatNumber(rates.Tokens), State.formatNumber(rates.Shards),
                    State.mobKills, rates.Kills, State.deaths
                )
                ctx.setLabelIfChanged("rates", ctx.ratesLabel, ratesText)
            end

            if ctx.statusLabel and isLabelVisible(ctx.statusLabel) then
                local statusText = string.format(
                    '<font color="#60A5FA"><b>Live Status</b></font>\nDoing: %s\nZone: %s\nTarget: %s\nFPS: %d | RAM: %.1f MB',
                    State.doing, State.currentZone, State.combatTarget, perf.fps, perf.ramMB
                )
                ctx.setLabelIfChanged("status", ctx.statusLabel, statusText)
            end

            if ctx.questLabel and isLabelVisible(ctx.questLabel) then
                ctx.setLabelIfChanged("quest", ctx.questLabel, QuestService.getMainQuestSummary())
            end

            task.wait(1.2)
        end
    end)
end

-- --- Lifecycle ---
function UI.init(onUnload)
    local hub = UIHub.create({
        title = "GENESIS",
        footer = "SPTS v1 - Genesis Hub",
        folder = "GenesisHub",
        subFolder = "SPTS",
        onUnload = onUnload,
        onBeforeTeleport = function()
            Config.flushIfDirty(true)
        end,
    })
    UI.hub = hub

    local function notifyFn(title, text, duration, icon)
        hub:notify(title, text, duration, icon)
    end
    TrainService.setNotifier(notifyFn)
    PerfService.setNotifier(notifyFn)

    if hub.isFallback then
        hub:notify("GENESIS", "Obsidian unavailable, running headless", 4)
        return
    end

    UI.running = true

    local splash = UIHub.createLoading(hub, {
        Title = "GENESIS SPTS",
        Icon = "zap",
        TotalSteps = 4,
    })
    splash:setStep(1, "Loading Universal Core...")

    local okUniv, univResult = pcall(function()
        return UniversalTab.attach(hub, {
            dumper = UniversalDumper,
            buildInfo = (okBi and type(BuildInfo) == "table") and BuildInfo or nil,
            onTiming = Watcher.recordTiming,
            getAfkText = function()
                local s = State.getAllStats()
                return string.format(
                    "GENESIS SPTS AFK\nTP: %s | Tokens: %s | Shards: %s\n%s",
                    State.formatNumber(s.TP), State.formatNumber(s.Tokens), State.formatNumber(s.Shards), State.doing
                )
            end,
        })
    end)
    if okUniv then
        UI.universalCtrl = univResult
        PerfService.setUniversalController(univResult)
    end

    PerfService.setToggleSync(function(key, val)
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
        miniHudPill = hub:addDraggablePill("FPS -- | SPTS Ready", "activity"),
        setLabelIfChanged = function(key, labelObj, nextText)
            if not labelObj or type(labelObj.SetText) ~= "function" then
                return
            end
            if lastTexts[key] == nextText then
                return
            end
            lastTexts[key] = nextText
            pcall(labelObj.SetText, labelObj, nextText)
        end,
    }
    if ctx.miniHudPill then
        ctx.miniHudPill:setVisible(Config.get("ui_mini_hud") == true)
    end

    splash:setStep(2, "Building Overview & Training...")
    buildOverviewTab(ctx)
    buildTrainTab(ctx)

    splash:setStep(3, "Building Combat, Quests & Gear...")
    buildCombatTab(ctx)
    buildQuestsTab(ctx)
    buildGearTravelTab(ctx)

    splash:setStep(4, "Finalizing Performance & HUD...")
    buildPerfWebhookTab(ctx, onUnload)
    splash:finish()

    hub:selectTab(ctx.overviewTab)
    startLiveRefreshLoops(ctx)
end

function UI.destroy()
    UI.running = false
    TrainService.setNotifier(nil)
    PerfService.setNotifier(nil)
    PerfService.setUniversalController(nil)
    PerfService.setToggleSync(nil)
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
