-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local ByteService = require("services/byte_service")
local PerfService = require("services/perf_service")
local SellService = require("services/sell_service")
local StoreService = require("services/store_service")
local TownService = require("services/town_service")
local UpgradeService = require("services/upgrade_service")
local WebhookService = require("services/webhook_service")
local UIHub = require("ui_hub")
local UniversalDumper = require("universal_dumper")
local UniversalTab = require("universal_tab")
local okBi, BuildInfo = pcall(require, "build_info")

local UI = {
    hub = nil,
    universalCtrl = nil,
    running = false,
}

local QUICK_TRAVEL_OPTIONS = {
    "Computer Store",
    "Furniture Store",
    "Decor Store",
    "Kitchen Store",
    "Minimart",
    "Home Store",
    "Professor Byte",
    "My Cafe",
    "Floor 3 Home",
}

local QUICK_TRAVEL_MAP = {
    ["Computer Store"] = "computer",
    ["Furniture Store"] = "furniture",
    ["Decor Store"] = "decor",
    ["Kitchen Store"] = "kitchen",
    ["Minimart"] = "minimart",
    ["Home Store"] = "home",
    ["Professor Byte"] = "byte",
    ["My Cafe"] = "cafe",
    ["Floor 3 Home"] = "floor3",
}

-- ================= HELPERS =================
local function enableRichText(label)
    if type(label) == "table" and label.TextLabel and typeof(label.TextLabel) == "Instance" then
        pcall(function()
            label.TextLabel.RichText = true
        end)
    end
    return label
end

local function copyText(str)
    local fn = setclipboard or toclipboard or (syn and syn.write_clipboard)
    if type(fn) == "function" then
        local ok = pcall(fn, tostring(str))
        return ok
    end
    return false
end

local function cleanMultiMap(val)
    local clean = {}
    if type(val) ~= "table" then
        return clean
    end
    for k, v in pairs(val) do
        if type(k) == "string" and v == true then
            clean[k] = true
        elseif type(k) == "number" and type(v) == "string" then
            clean[v] = true
        end
    end
    return clean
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

local function addSlider(groupbox, idx, text, minVal, maxVal, suffix)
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
        Rounding = 0,
        Suffix = suffix or "",
        Compact = false,
        Callback = function(val)
            Config.set(idx, tonumber(val) or minVal)
        end,
    })
end

local function formatTownRichText()
    local townText = TownService.getSummaryText()
    local byteText = ByteService.getSummaryText()
    local shopListText = StoreService.getMahakaryaShoppingText()
    return string.format(
        '<font color="#F5B82E"><b>Town</b></font>\n%s\n\n<font color="#C084FC"><b>Professor Byte</b></font>\n%s\n\n<font color="#60A5FA"><b>Mahakarya Shopping List</b></font>\n%s',
        tostring(townText or ""),
        tostring(byteText or ""),
        tostring(shopListText or "")
    )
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

local function computeShelfSig(snap, view)
    local shops = type(snap) == "table" and snap.shops or nil
    local shelvesTbl = type(shops) == "table" and shops.shelves or nil
    local shelfCount = 0
    if type(shelvesTbl) == "table" then
        for _, storeShelf in pairs(shelvesTbl) do
            if type(storeShelf) == "table" then
                for _, qty in pairs(storeShelf) do
                    if type(qty) == "number" and qty > 0 then
                        shelfCount = shelfCount + 1
                    end
                end
            end
        end
    end
    return tostring(view)
        .. "|" .. tostring(shops and math.floor(tonumber(shops.next) or 0))
        .. "|" .. tostring(shelfCount)
end

local function getSellFilterSig()
    local tiers = Config.get("sell_tiers") or {}
    local cats = Config.get("sell_cats") or {}
    return string.format(
        "%s%s%s%s|%s%s%s%s|%s|%s|%s",
        tiers.T1 and "1" or "0",
        tiers.T2 and "1" or "0",
        tiers.T3 and "1" or "0",
        tiers.T4 and "1" or "0",
        cats.furniture and "1" or "0",
        cats.decor and "1" or "0",
        cats.kitchen and "1" or "0",
        cats.home and "1" or "0",
        tostring(Config.get("sell_protect_rare") == true),
        tostring(Config.get("sell_protect_mk") == true),
        tostring(tonumber(Config.get("sell_keep_qty")) or 0)
    )
end

local function buildDiagSummaryString()
    local perf = Watcher.getPerfSnapshot()
    local pStats = PerfService.getStats()
    local logs = Watcher.getLogs()
    local byteEntries = {}
    for _, e in ipairs(logs) do
        if type(e) == "table" and type(e.name) == "string" and string.sub(e.name, 1, 5) == "byte_" then
            table.insert(byteEntries, string.format("[%s] %s (%s)", tostring(e.time), e.name, tostring(e.detail)))
        end
    end
    local summary = {
        version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v33",
        fps = perf.fps,
        avgFrameMs = perf.avgFrameMs,
        instanceCount = perf.instanceCount,
        robloxMemMb = perf.robloxMemMb,
        luaHeapKb = perf.luaHeapKb,
        perfFlags = pStats,
        recentByte = byteEntries,
    }
    local okEnc, encoded = pcall(function()
        return HttpService:JSONEncode(summary)
    end)
    if okEnc and type(encoded) == "string" then
        return encoded
    end
    return string.format(
        "FPS: %.1f | Instances: %s | RAM: %s MB | Nuked NPCs: %d",
        perf.fps or 0,
        tostring(perf.instanceCount or "n/a"),
        tostring(perf.robloxMemMb or "n/a"),
        pStats.nukedNpcCount or 0
    )
end

-- ================= SECTION BUILDERS =================
local function buildWarnetTab(ctx)
    local hub = ctx.hub
    local warnetTab = hub:addTab("Warnet", "monitor", "Cafe Operations, Live Finance & Extreme FPS Booster")
    ctx.warnetTab = warnetTab

    local custBox = hub:addLeftGroupbox(warnetTab, "Reception", "zap")
    addToggle(custBox, "f_open", "Auto Open Cafe", "Keep internet cafe open automatically")
    addToggle(custBox, "f_serve", "Instant Check-In", "Serve queue and auto-assign desks with zero modal flash", function(val)
        State.setAssignSuppress(val)
    end)
    addToggle(custBox, "f_day", "Auto Next Day", "Dismiss end-of-day report automatically with zero flash", function(val)
        State.setDayReportSuppress(val)
    end)
    addToggle(custBox, "f_price", "No-Walkout Prices", "Apply fair prices across all stations")

    local hygieneBox = hub:addLeftGroupbox(warnetTab, "Floor Care", "sparkles")
    addToggle(hygieneBox, "f_clean", "Auto Clean Trash", "Lot-scoped trash cleanup using Cafe movement mode")
    addToggle(hygieneBox, "f_repair", "Auto Repair PCs", "Lot-scoped PC repair using Cafe movement mode")
    addToggle(hygieneBox, "f_food", "Auto Food Orders", "Lot-scoped state machine cooking and serving snap.orders")

    local extrasBox = hub:addLeftGroupbox(warnetTab, "Rewards", "gift")
    addToggle(extrasBox, "f_offline", "Claim Offline Cash", "Claim offline cash earnings when available")
    addToggle(extrasBox, "f_tut", "Skip Tutorial", "Skip tutorial prompts automatically")
    addToggle(extrasBox, "f_group", "Claim Group Reward", "Attempt group reward claim when eligible")

    local telemetryBox = hub:addRightGroupbox(warnetTab, "Live Status", "activity", false, true)
    local pauseToggle = addToggle(telemetryBox, "pause_all", "Pause All", "Pause all automated Cafe, Grow, Store, and Town loops", function(val)
        State.setPaused(val)
    end)
    if pauseToggle and type(pauseToggle.AddKeyPicker) == "function" then
        pcall(function()
            pauseToggle:AddKeyPicker("PauseAllKeybind", {
                Default = "P",
                SyncToggleState = true,
                Mode = "Toggle",
                Text = "Pause All",
            })
        end)
    end
    addToggle(telemetryBox, "ui_mini_hud", "Floating Mini HUD", "Show compact floating FPS, Cash/hr, Byte, and Shop timer pill", function(val)
        if ctx.miniHudPill and type(ctx.miniHudPill.setVisible) == "function" then
            ctx.miniHudPill:setVisible(val)
        end
    end)
    if telemetryBox and type(telemetryBox.AddDivider) == "function" then
        telemetryBox:AddDivider()
    end
    ctx.telemetryLabel = telemetryBox and enableRichText(telemetryBox:AddLabel({
        Text = State.getTelemetryRichText(hub.privacyMode),
        DoesWrap = true,
    }))
    if telemetryBox and type(telemetryBox.AddDivider) == "function" then
        telemetryBox:AddDivider()
    end
    ctx.financeLabel = telemetryBox and enableRichText(telemetryBox:AddLabel({
        Text = State.getFinanceRichText(hub.privacyMode),
        DoesWrap = true,
    }))
    if telemetryBox then
        hub:addPairedButtons(telemetryBox, {
            Text = "Save Game",
            Func = function()
                local ok = PerfService.saveNow(true)
                hub:notify("Auto-Save", ok and "Saved Warnetopia game state" or "Save cooldown active", 3, ok and "check" or "clock")
            end,
        }, {
            Text = "Reset Stats",
            Risky = true,
            Func = function()
                hub:showConfirmDialog(
                    "GenesisResetStats",
                    "Reset Session Stats",
                    "Reset session profit, cash/hr, snipes, and quest counters?",
                    function()
                        State.resetSessionStats()
                        if ctx.telemetryLabel and type(ctx.telemetryLabel.SetText) == "function" then
                            pcall(ctx.telemetryLabel.SetText, ctx.telemetryLabel, State.getTelemetryRichText(hub.privacyMode))
                        end
                        if ctx.financeLabel and type(ctx.financeLabel.SetText) == "function" then
                            pcall(ctx.financeLabel.SetText, ctx.financeLabel, State.getFinanceRichText(hub.privacyMode))
                        end
                        hub:notify("Live Status", "Reset session stats", 2, "refresh-cw")
                    end,
                    "refresh-cw"
                )
            end,
        })
    end

    local perfBox = hub:addRightGroupbox(warnetTab, "FPS & NPC Nuker", "cpu")
    local extremeToggle = addToggle(
        perfBox,
        "p_extreme_afk",
        "1-Click Extreme AFK / Potato Mode",
        "Enable all NPC/FX nukers, Hide Players, Low GFX, No Weather, 15 FPS, and 3D Render Off",
        function(val)
            PerfService.setExtremeAfk(val)
        end
    )
    if extremeToggle and type(extremeToggle.AddKeyPicker) == "function" then
        pcall(function()
            extremeToggle:AddKeyPicker("ExtremeAfkKeybind", {
                Default = "F8",
                SyncToggleState = true,
                Mode = "Toggle",
                Text = "Extreme AFK Mode",
            })
        end)
    end

    local qolTarget = perfBox
    if extremeToggle and type(extremeToggle.AddSettings) == "function" then
        local okSet, settingsHolder = pcall(function()
            return extremeToggle:AddSettings("QoL & Auto-Save")
        end)
        if okSet and settingsHolder then
            qolTarget = settingsHolder
        end
    end

    addToggle(perfBox, "p_hide_npcs", "Smart NPC Nuker (Hide Cafe NPCs)", "Continuously strip cafe NPC visuals & PeopleAnimator while keeping f_food & Root intact", function(val)
        PerfService.setHideNpcs(val)
    end)
    addToggle(perfBox, "p_hide_traffic", "Hide Street Traffic & Walkers", "Hide ClientTraffic scooters & walkers without breaking UI.Traffic references", function(val)
        PerfService.setHideTraffic(val)
    end)
    addToggle(perfBox, "p_hide_other_lots", "Hide Other Players' Cafes (Lots)", "Hide neighbor lots and untag their visual loops (restorable)", function(val)
        PerfService.setHideOtherLots(val)
    end)
    addToggle(perfBox, "p_kill_fx_loops", "Kill Game FX Loops", "Untag Spin, Rgb, ScreenAnim, PatienceBubble, HomeFx, and disable lamp lights", function(val)
        PerfService.setKillFxLoops(val)
    end)

    if qolTarget == perfBox and perfBox and type(perfBox.AddDivider) == "function" then
        perfBox:AddDivider("Auto-Save & QoL")
    end
    addToggle(qolTarget, "f_autosave", "Auto-Save Game", "Periodically trigger Warnetopia saveNow in background")
    addSlider(qolTarget, "f_autosave_min", "Auto-Save Interval", 1, 30, " min")
    addToggle(qolTarget, "f_clean_popups", "Auto-Dismiss Popups", "Acknowledge price news, index, and admin gift notifications during AFK")
    addToggle(qolTarget, "f_alert_chime", "Alert Chime (Rare / Byte)", "Play local sound chime on Rare stock spots, Prof. Byte arrival, and MK claims")
end

local function buildTravelTab(ctx)
    local hub = ctx.hub
    local travelTab = hub:addTab("Travel", "navigation", "Pathfinding, Quick-Travel Hub & Idle Home Spot")

    local routeBox = hub:addLeftGroupbox(travelTab, "Route Modes", "navigation")
    hub:addDropdown(routeBox, "m_cafe", {
        Text = "Cafe Tasks Mode",
        Values = Movement.MODES,
        Default = Config.get("m_cafe") or "Walk (Pathfind)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_cafe", val)
            end
        end,
    })
    hub:addDropdown(routeBox, "m_stores", {
        Text = "Store Tour Mode",
        Values = Movement.MODES,
        Default = Config.get("m_stores") or "Walk (Pathfind)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_stores", val)
            end
        end,
    })
    hub:addDropdown(routeBox, "m_town", {
        Text = "Town & Quests Mode",
        Values = Movement.MODES,
        Default = Config.get("m_town") or "Walk (Pathfind)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_town", val)
            end
        end,
    })
    addSlider(routeBox, "m_walk_speed", "Pathfind Walk Speed", 16, 60, " ws")

    local qtBox = hub:addLeftGroupbox(travelTab, "Quick-Travel Hub", "compass")
    local selectedQt = QUICK_TRAVEL_OPTIONS[1]
    hub:addDropdown(qtBox, "qt_dest", {
        Text = "Destination",
        Values = QUICK_TRAVEL_OPTIONS,
        Default = selectedQt,
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                selectedQt = val
            end
        end,
    })
    if qtBox then
        hub:addPairedButtons(qtBox, {
            Text = "Go Now",
            Func = function()
                local key = QUICK_TRAVEL_MAP[selectedQt] or "computer"
                PerfService.quickTravel(key, false)
            end,
        }, {
            Text = "VIP Instant TP",
            Func = function()
                local key = QUICK_TRAVEL_MAP[selectedQt] or "computer"
                PerfService.quickTravel(key, true)
            end,
        })
    end

    local homeSpotBox = hub:addRightGroupbox(travelTab, "Home & Idle Spot", "home")
    addToggle(homeSpotBox, "m_return_cafe", "Return to Cafe", "Return to your selected spot once outdoor tasks finish")
    hub:addDropdown(homeSpotBox, "m_return_dest", {
        Text = "Return Destination",
        Values = Movement.RETURN_DESTS,
        Default = Config.get("m_return_dest") or "Floor 3 (Home)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_return_dest", val)
            end
        end,
    })

    local function formatCustomSpotText()
        local custom = Config.get("m_return_custom")
        if type(custom) == "table" and tonumber(custom.x) and tonumber(custom.y) and tonumber(custom.z) then
            return string.format("Custom Spot: Floor %d (%.1f, %.1f, %.1f)", tonumber(custom.floor) or 1, custom.x, custom.y, custom.z)
        end
        return "Custom Spot: Not Set"
    end

    local customSpotLabel = homeSpotBox and homeSpotBox:AddLabel({
        Text = formatCustomSpotText(),
        DoesWrap = true,
    })

    if homeSpotBox then
        hub:addPairedButtons(homeSpotBox, {
            Text = "Set Current Spot",
            Func = function()
                local lp = Players.LocalPlayer
                local char = lp and lp.Character
                local root = char and char:FindFirstChild("HumanoidRootPart")
                if not root then
                    hub:notify("Home Spot", "Character HumanoidRootPart not found", 3, "alert-triangle")
                    return
                end
                local pos = root.Position
                local floorNum = Movement.getCurrentFloor()
                Config.set("m_return_custom", {
                    x = math.round(pos.X * 10) / 10,
                    y = math.round(pos.Y * 10) / 10,
                    z = math.round(pos.Z * 10) / 10,
                    floor = floorNum,
                })
                Config.set("m_return_dest", "Custom Spot")
                if customSpotLabel and type(customSpotLabel.SetText) == "function" then
                    pcall(customSpotLabel.SetText, customSpotLabel, formatCustomSpotText())
                end
                hub:notify("Home Spot", "Saved Custom Spot on Floor " .. tostring(floorNum), 3, "check")
            end,
        }, {
            Text = "Clear Spot",
            Func = function()
                Config.set("m_return_custom", nil)
                if customSpotLabel and type(customSpotLabel.SetText) == "function" then
                    pcall(customSpotLabel.SetText, customSpotLabel, formatCustomSpotText())
                end
                hub:notify("Home Spot", "Cleared Custom Spot", 3, "trash-2")
            end,
        })
    end
    addToggle(homeSpotBox, "m_return_interact", "Auto-Sit / Interact Nearby", "Sit on nearest unoccupied chair or interact nearby after arriving")
    addToggle(homeSpotBox, "m_return_lock", "Lock Spot Inside Cafe", "Pull back to selected spot even when idle inside your cafe")
    if homeSpotBox then
        homeSpotBox:AddButton({
            Text = "Go to Spot Now",
            Func = function()
                task.spawn(function()
                    local ok, reason = Movement.goToReturnSpot(Config.get("m_cafe"), true)
                    if not ok and reason then
                        hub:notify("Home Spot", "Travel ended: " .. tostring(reason), 3, "info")
                    end
                end)
            end,
        })
    end
end

local function buildUpgradeTab(ctx)
    local hub = ctx.hub
    local upgradeTab = hub:addTab("Upgrade", "trending-up", "Expansion, Cash Guard, Kitchen & Safe Bulk Sell")

    local expandBox = hub:addLeftGroupbox(upgradeTab, "Expansion", "trending-up")
    addToggle(expandBox, "u_staff", "Auto Hire Staff", "Hire available staff slots within budget")
    addToggle(expandBox, "u_net", "Auto Internet Upgrade", "Upgrade internet plan within budget")
    addToggle(expandBox, "u_rooms", "Auto Buy Rooms", "Unlock adjacent cafe zones within budget")
    addToggle(expandBox, "u_games", "Auto Game Licenses", "Purchase game licenses within budget")

    local budgetBox = hub:addLeftGroupbox(upgradeTab, "Cash Guard", "wallet")
    if budgetBox then
        budgetBox:AddInput("u_keep", {
            Default = tostring(Config.get("u_keep") or 0),
            Numeric = true,
            Finished = true,
            Text = "Keep Cash Reserve",
            Placeholder = "0",
            Callback = function(val)
                Config.set("u_keep", math.max(0, tonumber(val) or 0))
            end,
        })
    end
    ctx.billLabel = budgetBox and budgetBox:AddLabel({
        Text = "Tomorrow Bill Reserve: " .. State.formatMoney(State.getTomorrowBill(State.snap)),
        DoesWrap = true,
    })

    local upgradeRightTabbox = hub:addRightTabbox(upgradeTab, "Kitchen & Sell")
    local kitchenBox = (upgradeRightTabbox and upgradeRightTabbox:AddTab("Kitchen")) or hub:addRightGroupbox(upgradeTab, "Kitchen", "coffee")
    addToggle(kitchenBox, "u_kitchen", "Auto Kitchen", "Buy missing kitchen appliances within budget")
    local stockToggle = addToggle(kitchenBox, "u_stock", "Auto Food Stock", "Restock low cafe food inventory using live stock counts")
    local stockDep = hub:addDependencyBox(kitchenBox)
    if stockDep then
        addSlider(stockDep, "u_stock_min", "Min Food Stock", 1, 25, " pcs")
        if stockToggle and type(stockDep.SetupDependencies) == "function" then
            stockDep:SetupDependencies({ { stockToggle, true } })
        end
    end
    if kitchenBox then
        kitchenBox:AddButton({
            Text = "Restock Food Now (PC)",
            Func = function()
                local count = UpgradeService.restockFoodNow()
                hub:notify("Kitchen", count > 0 and ("Restocked " .. tostring(count) .. " food item(s)") or "All food stocks meet minimum or reserve limit", 3, "coffee")
            end,
        })
    end

    local sellBox = (upgradeRightTabbox and upgradeRightTabbox:AddTab("Sell")) or hub:addRightGroupbox(upgradeTab, "Sell", "coins")
    addToggle(sellBox, "sell_auto", "Auto Bulk Sell", "Automatically sell matching inventory stacks safely")
    hub:addDropdown(sellBox, "sell_tiers", {
        Text = "Sell Gear Tiers (PC / Console)",
        Values = { "T1", "T2", "T3", "T4" },
        Default = Config.get("sell_tiers") or { T1 = true },
        Multi = true,
        Callback = function(val)
            Config.set("sell_tiers", cleanMultiMap(val))
        end,
    })
    hub:addDropdown(sellBox, "sell_cats", {
        Text = "Sell Categories",
        Values = { "furniture", "decor", "kitchen", "home" },
        Default = Config.get("sell_cats") or {},
        Multi = true,
        Callback = function(val)
            Config.set("sell_cats", cleanMultiMap(val))
        end,
    })
    addToggle(sellBox, "sell_protect_rare", "Protect Rare / Town Items", "Never sell Rare, Very Rare, Exclusive, Mahakarya, or town items")
    addToggle(sellBox, "sell_protect_mk", "Protect Mahakarya Ingredients", "Never sell items required by Mahakarya recipes")
    addSlider(sellBox, "sell_keep_qty", "Keep Min Qty", 0, 20, " pcs")
    if sellBox and type(sellBox.AddDivider) == "function" then
        sellBox:AddDivider()
    end
    ctx.sellPreviewLabel = sellBox and sellBox:AddLabel({
        Text = SellService.getPreviewText(),
        DoesWrap = true,
    })
    if sellBox then
        sellBox:AddButton({
            Text = "Sell Matching Now",
            Risky = true,
            Func = function()
                local count = SellService.sellNow()
                if count <= 0 then
                    hub:notify("Bulk Sell", "No matching sellable items in inventory", 3, "info")
                end
            end,
        })
    end
end

local function buildShopsTab(ctx)
    local hub = ctx.hub
    local storesTab = hub:addTab("Shops", "shopping-bag", "Auto-Buy Tour, Live Shelf & Discord Webhooks")

    local storeAutoBox = hub:addLeftGroupbox(storesTab, "Auto-Buy", "shopping-bag")
    addToggle(storeAutoBox, "s_enabled", "Master Auto-Buy", "Store Tour Runner buying matching 5-min stock using Stores movement mode")
    addToggle(storeAutoBox, "s_remote_buy", "Try Remote Buy (No Walk)", "Attempt instant remote storeBuy before walking; auto-falls back if server enforces distance")
    addSlider(storeAutoBox, "s_mk_max_qty", "Max Mahakarya Qty", 1, 3, " pcs")
    if storeAutoBox then
        storeAutoBox:AddButton({
            Text = "Buy Matching Now",
            Func = function()
                local count = StoreService.buyMatchingNow()
                hub:notify(
                    "Stores",
                    count > 0 and ("Bought " .. tostring(count) .. " item(s)") or "No matching affordable stock in active stores",
                    3,
                    "shopping-bag"
                )
            end,
        })
    end

    local rulesBox = hub:addLeftGroupbox(storesTab, "Store Rules", "sliders")
    local storeDefs = StoreService.getStoreDefs()
    local storeLabels = {}
    local viewStoreValues = { "All Stores" }
    for _, def in ipairs(storeDefs) do
        table.insert(storeLabels, def.label)
        table.insert(viewStoreValues, def.id)
    end
    local editStoreDropdown = hub:addDropdown(rulesBox, "s_edit_store", {
        Text = "Configure Store",
        Values = storeLabels,
        Default = Config.get("s_edit_store") or storeLabels[1] or "Toko Komputer (computer)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("s_edit_store", val)
            end
        end,
    })
    local editStoreOpt = (hub.Options and hub.Options.s_edit_store) or editStoreDropdown
    ctx.storeListRefs = {}
    ctx.lastCatalogSig = StoreService.getCatalogSignature()

    for _, def in ipairs(storeDefs) do
        local dep = hub:addDependencyBox(rulesBox)
        if dep then
            local modeKey = "s_mode_" .. def.id
            local rarityKey = "s_rarity_" .. def.id
            local mkKey = "s_mk_" .. def.id
            local blKey = "s_blacklist_" .. def.id
            local wlKey = "s_whitelist_" .. def.id
            local storeChoices = StoreService.getStoreChoices(def.id)

            hub:addDropdown(dep, modeKey, {
                Text = "Mode",
                Values = StoreService.MODES,
                Default = Config.get(modeKey) or "Off",
                Multi = false,
                Callback = function(val)
                    if type(val) == "string" then
                        Config.set(modeKey, val)
                    end
                end,
            })
            hub:addDropdown(dep, rarityKey, {
                Text = "Min Rarity",
                Values = StoreService.RARITY_THRESHOLDS,
                Default = Config.get(rarityKey) or "Rare+",
                Multi = false,
                Callback = function(val)
                    if type(val) == "string" then
                        Config.set(rarityKey, val)
                    end
                end,
            })
            if def.id == "computer" then
                local tierDropdown = hub:addDropdown(dep, "s_tiers_computer", {
                    Text = "PC Tiers",
                    Values = { "T1", "T2", "T3", "T4" },
                    Default = cleanMultiMap(Config.get("s_tiers_computer")),
                    Multi = true,
                    AllowNull = true,
                    Callback = function(val)
                        Config.set("s_tiers_computer", cleanMultiMap(val))
                    end,
                })
                dep:AddButton({
                    Text = "Clear Tiers",
                    Func = function()
                        local empty = StoreService.clearComputerTiers()
                        local opt = (hub.Options and hub.Options.s_tiers_computer) or tierDropdown
                        if opt and type(opt.SetValue) == "function" then
                            pcall(opt.SetValue, opt, empty)
                        end
                        hub:notify("Store Rules", "Cleared PC Tiers (All Tiers allowed)", 2, "trash-2")
                    end,
                })
            end
            addToggle(dep, mkKey, "Buy Mahakarya Ingredients", "Buy needed Mahakarya recipe ingredients up to recipe cap (overrides Blacklist)")
            local blDropdown = hub:addDropdown(dep, blKey, {
                Text = "Blacklist (Skip)",
                Values = storeChoices,
                Default = cleanMultiMap(Config.get(blKey)),
                Multi = true,
                Searchable = true,
                Callback = function(val)
                    Config.set(blKey, cleanMultiMap(val))
                end,
            })
            local wlDropdown = hub:addDropdown(dep, wlKey, {
                Text = "Whitelist (Always Buy)",
                Values = storeChoices,
                Default = cleanMultiMap(Config.get(wlKey)),
                Multi = true,
                Searchable = true,
                Callback = function(val)
                    Config.set(wlKey, cleanMultiMap(val))
                end,
            })
            table.insert(ctx.storeListRefs, {
                storeId = def.id,
                blKey = blKey,
                wlKey = wlKey,
                blDropdown = blDropdown,
                wlDropdown = wlDropdown,
            })
            hub:addPairedButtons(dep, {
                Text = "Clear Blacklist",
                Risky = true,
                Func = function()
                    hub:showConfirmDialog(
                        "GenesisClearBL_" .. def.id,
                        "Clear Blacklist",
                        "Remove all blacklisted items for " .. def.id .. "?",
                        function()
                            local empty = StoreService.clearStoreList(def.id, "s_blacklist_")
                            local opt = (hub.Options and hub.Options[blKey]) or blDropdown
                            if opt and type(opt.SetValue) == "function" then
                                pcall(opt.SetValue, opt, empty)
                            end
                            hub:notify("Store Rules", "Cleared Blacklist for " .. def.id, 2, "trash-2")
                        end,
                        "trash-2"
                    )
                end,
            }, {
                Text = "Clear Whitelist",
                Risky = true,
                Func = function()
                    hub:showConfirmDialog(
                        "GenesisClearWL_" .. def.id,
                        "Clear Whitelist",
                        "Remove all whitelisted items for " .. def.id .. "?",
                        function()
                            local empty = StoreService.clearStoreList(def.id, "s_whitelist_")
                            local opt = (hub.Options and hub.Options[wlKey]) or wlDropdown
                            if opt and type(opt.SetValue) == "function" then
                                pcall(opt.SetValue, opt, empty)
                            end
                            hub:notify("Store Rules", "Cleared Whitelist for " .. def.id, 2, "trash-2")
                        end,
                        "trash-2"
                    )
                end,
            })

            if editStoreOpt and type(dep.SetupDependencies) == "function" then
                dep:SetupDependencies({ { editStoreOpt, def.label } })
            end
        end
    end

    local storeRightTabbox = hub:addRightTabbox(storesTab, "Shelf & Alerts")
    local liveDashTab = storeRightTabbox and storeRightTabbox:AddTab("Shelf")
    local webhookTab = storeRightTabbox and storeRightTabbox:AddTab("Webhook")

    local selectedLiveEntries = {}
    local initialLiveChoices, lastLiveShelfSig = StoreService.getLiveShelfChoices(Config.get("s_dash_view"))
    ctx.lastLiveShelfSig = lastLiveShelfSig
    ctx.lastShelfSig = nil
    ctx.lastShelfRefreshAt = 0

    local function syncStoreListOptions(affected, listPrefix)
        local storeCount = 0
        for storeId, updatedTable in pairs(affected) do
            storeCount = storeCount + 1
            local optKey = listPrefix .. storeId
            local opt = hub.Options and hub.Options[optKey]
            if opt and type(opt.SetValue) == "function" then
                pcall(opt.SetValue, opt, updatedTable)
            end
        end
        return storeCount
    end

    ctx.refreshLiveShelf = function()
        local view = Config.get("s_dash_view") or "All Stores"
        ctx.lastShelfSig = computeShelfSig(State.snap, view)
        ctx.lastShelfRefreshAt = os.clock()
        local items = StoreService.getLiveShelfItems(view)
        ctx.setLabelIfChanged("storeStatus", ctx.storeStatusLabel, StoreService.getLiveDashboardText(view, items))
        local choices, sig = StoreService.getLiveShelfChoices(view, items)
        if sig ~= ctx.lastLiveShelfSig then
            ctx.lastLiveShelfSig = sig
            local opt = hub.Options and hub.Options.s_live_picker
            if opt and type(opt.SetValues) == "function" then
                pcall(opt.SetValues, opt, choices)
            end
        end
    end

    if liveDashTab then
        hub:addDropdown(liveDashTab, "s_dash_view", {
            Text = "View Store",
            Values = viewStoreValues,
            Default = Config.get("s_dash_view") or "All Stores",
            Multi = false,
            Callback = function(val)
                if type(val) == "string" then
                    Config.set("s_dash_view", val)
                    ctx.refreshLiveShelf()
                end
            end,
        })
        hub:addDropdown(liveDashTab, "s_live_picker", {
            Text = "Live Shelf Quick Picker",
            Values = initialLiveChoices,
            Default = {},
            Multi = true,
            Searchable = true,
            Callback = function(val)
                selectedLiveEntries = type(val) == "table" and val or {}
            end,
        })
        liveDashTab:AddButton({
            Text = "Buy Selected",
            Func = function()
                local count = StoreService.buySpecificEntries(selectedLiveEntries)
                hub:notify(
                    "Live Shelf",
                    count > 0 and ("Bought " .. tostring(count) .. " selected item(s)") or "No selected live items could be bought",
                    3,
                    "shopping-bag"
                )
                ctx.refreshLiveShelf()
            end,
        })
        hub:addPairedButtons(liveDashTab, {
            Text = "Blacklist",
            Func = function()
                local affected = StoreService.addEntriesToStoreList(selectedLiveEntries, "s_blacklist_")
                local updatedStores = syncStoreListOptions(affected, "s_blacklist_")
                hub:notify(
                    "Live Shelf",
                    updatedStores > 0 and ("Added selected items to Blacklist (" .. tostring(updatedStores) .. " store(s))") or "Select live items first",
                    3,
                    "ban"
                )
                ctx.refreshLiveShelf()
            end,
        }, {
            Text = "Whitelist",
            Func = function()
                local affected = StoreService.addEntriesToStoreList(selectedLiveEntries, "s_whitelist_")
                local updatedStores = syncStoreListOptions(affected, "s_whitelist_")
                hub:notify(
                    "Live Shelf",
                    updatedStores > 0 and ("Added selected items to Whitelist (" .. tostring(updatedStores) .. " store(s))") or "Select live items first",
                    3,
                    "check"
                )
                ctx.refreshLiveShelf()
            end,
        })
        if type(liveDashTab.AddDivider) == "function" then
            liveDashTab:AddDivider()
        end
        ctx.storeStatusLabel = enableRichText(liveDashTab:AddLabel({
            Text = StoreService.getLiveDashboardText(Config.get("s_dash_view")),
            DoesWrap = true,
        }))
    end

    if webhookTab then
        webhookTab:AddInput("wh_url", {
            Default = tostring(Config.get("wh_url") or ""),
            Finished = true,
            Text = "Webhook URL",
            Placeholder = "https://discord.com/api/webhooks/...",
            Callback = function(val)
                Config.set("wh_url", tostring(val or ""))
            end,
        })
        addToggle(webhookTab, "wh_stock", "Notify Rare Stock", "Send Discord alert once per restock when matching rare items appear")
        addToggle(webhookTab, "wh_buy", "Notify Rare Buys", "Send Discord alert when Store Automation buys a matching rare item")
        addToggle(webhookTab, "wh_byte", "Notify Prof. Byte", "Send Discord alert for Professor Byte arrival, crafts, and claims")
        hub:addDropdown(webhookTab, "wh_min_rarity", {
            Text = "Min Rarity",
            Values = StoreService.RARITY_THRESHOLDS,
            Default = Config.get("wh_min_rarity") or "Very Rare+",
            Multi = false,
            Callback = function(val)
                if type(val) == "string" then
                    Config.set("wh_min_rarity", val)
                end
            end,
        })
        if type(webhookTab.AddDivider) == "function" then
            webhookTab:AddDivider("Session Report")
        end
        addToggle(webhookTab, "wh_summary", "Hourly Profit Report", "Send periodic Discord session profit and FPS summary")
        addSlider(webhookTab, "wh_summary_min", "Report Interval", 15, 180, " min")
        hub:addPairedButtons(webhookTab, {
            Text = "Test Webhook",
            Func = function()
                local ok, err = WebhookService.sendTest()
                hub:notify(
                    "Webhook Alerts",
                    ok and "Sent test Discord embed" or tostring(err or "Webhook failed"),
                    3,
                    ok and "check" or "alert-triangle"
                )
            end,
        }, {
            Text = "Send Report Now",
            Func = function()
                local ok, err = WebhookService.sendSessionSummaryNow(Watcher.getPerfSnapshot().fps)
                hub:notify(
                    "Session Report",
                    ok and "Sent session profit report to Discord" or tostring(err or "Report failed"),
                    3,
                    ok and "check" or "alert-triangle"
                )
            end,
        })
    end
end

local function buildTownTab(ctx)
    local hub = ctx.hub
    local townTab = hub:addTab("Town", "map", "Quests, Collectibles & Professor Byte Lab")

    local collectBox = hub:addLeftGroupbox(townTab, "Quests & Drops", "compass")
    addToggle(collectBox, "q_accept", "Auto Accept Quests", "Accept available town quests automatically")
    addToggle(collectBox, "q_complete", "Auto Complete Quests", "Buy items, catch cat, deliver, and hand in quests")
    if collectBox and type(collectBox.AddDivider) == "function" then
        collectBox:AddDivider("Collectibles")
    end
    addToggle(collectBox, "t_gifts", "Collect Hidden Gifts", "Travel to ClientLife Gift models and collect via prompt + remote")
    addToggle(collectBox, "t_cards", "Collect Rare Cards", "Travel to ClientLife Card models and collect via prompt + remote")
    addToggle(collectBox, "t_cat", "Auto Catch Cat", "Travel to lost town cat and catch via prompt + remote")

    local byteBox = hub:addLeftGroupbox(townTab, "Prof. Byte", "cpu")
    addToggle(byteBox, "b_claim", "Auto Claim Mahakarya", "Claim finished Professor Byte craft orders")
    addToggle(byteBox, "b_craft", "Auto Craft Mahakarya", "Craft available Mahakarya offers within budget reserve")
    addToggle(byteBox, "b_resume", "Auto Resume Summon", "Resume banked Professor Byte summon time when away")
    hub:addDropdown(byteBox, "b_priority", {
        Text = "Craft Priority",
        Values = ByteService.PRIORITY_MODES,
        Default = Config.get("b_priority") or "Tip% First, Then Others",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("b_priority", val)
            end
        end,
    })
    hub:addDropdown(byteBox, "b_priority_items", {
        Text = "Priority Items (First)",
        Values = ByteService.getCraftableItemOptions(),
        Default = Config.get("b_priority_items") or {},
        Multi = true,
        Searchable = true,
        Callback = function(val)
            Config.set("b_priority_items", cleanMultiMap(val))
        end,
    })
    if byteBox then
        if type(byteBox.AddDivider) == "function" then
            byteBox:AddDivider()
        end
        hub:addPairedButtons(byteBox, {
            Text = "Claim Ready Order",
            Func = function()
                if not ByteService.claimNow() then
                    hub:notify("Professor Byte", "No completed craft order ready to claim", 3, "info")
                end
            end,
        }, {
            Text = "Craft Available Offer",
            Func = function()
                if not ByteService.craftAvailable() then
                    hub:notify("Professor Byte", "No craftable offer meets recipe and reserve", 3, "info")
                end
            end,
        })
    end

    local townStatusBox = hub:addRightGroupbox(townTab, "Town Radar", "radio")
    ctx.townStatusLabel = townStatusBox and enableRichText(townStatusBox:AddLabel({
        Text = formatTownRichText(),
        DoesWrap = true,
    }))
end

local function buildSettingsTab(ctx, onUnload)
    local hub = ctx.hub
    local settingsTab = hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        description = "Themes, Configs, Keybinds & Live Diagnostics",
        onUnload = onUnload,
        onBeforeTeleport = function()
            PerfService.saveNow(true)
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

    local benchmarkRunning = false
    if settingsTab then
        local diagBox = (settingsTab._rightTabbox and settingsTab._rightTabbox:AddTab("Debug"))
            or hub:addRightGroupbox(settingsTab, "Diagnostics & Watcher", "terminal")
        if diagBox then
            hub:addPairedButtons(diagBox, {
                Text = "Dump Diagnostics",
                Func = function()
                    local ok, info = Watcher.dumpDiagnostics(State.snap)
                    hub:notify(
                        "Diagnostics",
                        ok and ("Saved " .. tostring(info)) or ("Dump failed: " .. tostring(info)),
                        4,
                        ok and "check" or "alert-triangle"
                    )
                end,
            }, {
                Text = "Copy Diag Summary",
                Func = function()
                    local ok = copyText(buildDiagSummaryString())
                    hub:notify(
                        "Diagnostics",
                        ok and "Copied diagnostic summary to clipboard" or "Clipboard unavailable",
                        3,
                        ok and "check" or "alert-triangle"
                    )
                end,
            })
            diagBox:AddButton({
                Text = "Run 8s FPS A/B Benchmark",
                Func = function()
                    if benchmarkRunning then
                        hub:notify("FPS Benchmark", "Benchmark already running...", 3, "clock")
                        return
                    end
                    benchmarkRunning = true
                    hub:notify("FPS Benchmark", "Running 4-phase 8s FPS A/B test...", 3, "activity")
                    task.spawn(function()
                        local RunService = game:GetService("RunService")
                        local origPaused = State.paused == true
                        local screenGui = hub.Library and hub.Library.ScreenGui or nil
                        local origGuiEnabled = (screenGui and typeof(screenGui) == "Instance") and screenGui.Enabled or true

                        local function measurePhase(durationSec)
                            local frames = 0
                            local conn = RunService.RenderStepped:Connect(function()
                                frames = frames + 1
                            end)
                            local tStart = os.clock()
                            task.wait(durationSec)
                            local elapsed = math.max(0.001, os.clock() - tStart)
                            if conn then
                                conn:Disconnect()
                            end
                            return math.round((frames / elapsed) * 10) / 10
                        end

                        local okBench, resultsOrErr = pcall(function()
                            local p1 = measurePhase(2.0)

                            State.setPaused(true)
                            local p2 = measurePhase(2.0)

                            if UI.universalCtrl and type(UI.universalCtrl.setSteppedPaused) == "function" then
                                UI.universalCtrl.setSteppedPaused(true)
                            end
                            local p3 = measurePhase(2.0)

                            if screenGui and typeof(screenGui) == "Instance" then
                                screenGui.Enabled = false
                            end
                            local p4 = measurePhase(2.0)

                            return {
                                baselineFps = p1,
                                loopsPausedFps = p2,
                                steppedPausedFps = p3,
                                uiDisabledFps = p4,
                                measuredAt = os.date("%Y-%m-%d %H:%M:%S"),
                            }
                        end)

                        if screenGui and typeof(screenGui) == "Instance" then
                            pcall(function()
                                screenGui.Enabled = origGuiEnabled
                            end)
                        end
                        if UI.universalCtrl and type(UI.universalCtrl.setSteppedPaused) == "function" then
                            pcall(UI.universalCtrl.setSteppedPaused, false)
                        end
                        State.setPaused(origPaused)
                        benchmarkRunning = false

                        if okBench and type(resultsOrErr) == "table" then
                            Watcher.setBenchmarkResults(resultsOrErr)
                            Watcher.dumpDiagnostics(State.snap)
                            hub:notify(
                                "FPS A/B Benchmark",
                                string.format(
                                    "P1 Base: %.1f | P2 Loops: %.1f | P3 Stepped: %.1f | P4 UI: %.1f",
                                    resultsOrErr.baselineFps or 0,
                                    resultsOrErr.loopsPausedFps or 0,
                                    resultsOrErr.steppedPausedFps or 0,
                                    resultsOrErr.uiDisabledFps or 0
                                ),
                                8,
                                "check"
                            )
                        else
                            hub:notify("FPS Benchmark", "Failed: " .. tostring(resultsOrErr), 5, "alert-triangle")
                        end
                    end)
                end,
            })
            if type(diagBox.AddDivider) == "function" then
                diagBox:AddDivider("Action / Toast Feed")
            end
            ctx.diagFeedLabel = diagBox:AddLabel({
                Text = Watcher.getFeedText(10),
                DoesWrap = true,
            })
        end
    end
end

-- ================= LIVE REFRESH LOOPS =================
local function startLiveRefreshLoops(ctx)
    local hub = ctx.hub

    local function refreshCatalogChoicesIfNeeded()
        local sig = StoreService.getCatalogSignature()
        if sig == ctx.lastCatalogSig then
            return
        end
        ctx.lastCatalogSig = sig
        for _, ref in ipairs(ctx.storeListRefs or {}) do
            local updatedChoices = StoreService.getStoreChoices(ref.storeId)
            local blOpt = (hub.Options and hub.Options[ref.blKey]) or ref.blDropdown
            if blOpt and type(blOpt.SetValues) == "function" then
                pcall(blOpt.SetValues, blOpt, updatedChoices)
            end
            local wlOpt = (hub.Options and hub.Options[ref.wlKey]) or ref.wlDropdown
            if wlOpt and type(wlOpt.SetValues) == "function" then
                pcall(wlOpt.SetValues, wlOpt, updatedChoices)
            end
        end
    end

    local function formatDiagFeedText()
        local snapPerf = Watcher.getPerfSnapshot()
        local pStats = PerfService.getStats()
        local memStr = snapPerf.robloxMemMb and string.format("%.0f MB", snapPerf.robloxMemMb) or "n/a"
        local instStr = snapPerf.instanceCount and tostring(snapPerf.instanceCount) or "n/a"
        local header = string.format(
            "FPS: %.1f | Inst: %s | Mem: %s | Nuked NPCs: %d",
            snapPerf.fps or 0,
            instStr,
            memStr,
            pStats.nukedNpcCount or 0
        )
        return header .. "\n" .. Watcher.getFeedText(10)
    end

    task.spawn(function()
        local lastPillText = nil
        while UI.running and State.running do
            if ctx.miniHudPill then
                local wantVisible = Config.get("ui_mini_hud") == true and not hub.panicHidden
                ctx.miniHudPill:setVisible(wantVisible)
                if wantVisible then
                    local curSnap = State.snap
                    local restockSec = (type(curSnap) == "table" and type(curSnap.shops) == "table")
                        and (tonumber(curSnap.shops.next) or 0)
                        or 0
                    local fps = Watcher.getPerfSnapshot().fps
                    local nextText = State.getMiniHudText(hub.privacyMode, fps, ByteService.getMiniStatusText(), restockSec)
                    if nextText ~= lastPillText then
                        lastPillText = nextText
                        ctx.miniHudPill:setText(nextText)
                    end
                end
            end
            task.wait(1.0)
        end
    end)

    task.spawn(function()
        local lastSellSig = nil
        local lastTownSig = nil
        local lastBillSig = nil
        local lastBannerKey = nil
        while UI.running and State.running do
            local visible = type(hub.isVisible) ~= "function" or hub:isVisible()
            if visible then
                local t0 = os.clock()
                local curSnap = State.snap

                if ctx.warnetTab then
                    local bannerKey = "none"
                    local bTitle, bText = "", ""
                    if State.paused then
                        bannerKey = "paused"
                        bTitle = "PAUSED"
                        bText = "All automation loops are currently paused."
                    elseif type(curSnap) == "table" and type(curSnap.byte) == "table" and curSnap.byte.here == true then
                        bannerKey = "byte"
                        bTitle = "PROFESSOR BYTE IS HERE!"
                        bText = "Auto-claim / craft active."
                    elseif type(curSnap) == "table" and State.getTomorrowBill(curSnap) > (tonumber(curSnap.money) or 0) then
                        bannerKey = "lowcash"
                        bTitle = "LOW CASH WARNING"
                        bText = "Current cash is below tomorrow's bill."
                    end
                    if bannerKey ~= lastBannerKey then
                        lastBannerKey = bannerKey
                        hub:setTabBanner(ctx.warnetTab, bannerKey ~= "none", bTitle, bText)
                    end
                end

                if ctx.telemetryLabel and isLabelVisible(ctx.telemetryLabel) then
                    ctx.setLabelIfChanged("telemetry", ctx.telemetryLabel, State.getTelemetryRichText(hub.privacyMode))
                end
                if ctx.financeLabel and isLabelVisible(ctx.financeLabel) then
                    ctx.setLabelIfChanged("finance", ctx.financeLabel, State.getFinanceRichText(hub.privacyMode))
                end
                if ctx.billLabel and isLabelVisible(ctx.billLabel) then
                    local keep = tonumber(Config.get("u_keep")) or 0
                    local bill = State.getTomorrowBill(curSnap)
                    local curBillSig = tostring(type(curSnap) == "table" and curSnap.day or 0)
                        .. "|" .. tostring(keep)
                        .. "|" .. tostring(bill)
                    if curBillSig ~= lastBillSig then
                        lastBillSig = curBillSig
                        ctx.setLabelIfChanged(
                            "bill",
                            ctx.billLabel,
                            string.format(
                                "Tomorrow Bill: %s\nTotal Protected Reserve: %s",
                                State.formatMoney(bill),
                                State.formatMoney(bill + keep)
                            )
                        )
                    end
                end
                refreshCatalogChoicesIfNeeded()
                if ctx.storeStatusLabel and isLabelVisible(ctx.storeStatusLabel) then
                    local curShelfView = Config.get("s_dash_view") or "All Stores"
                    local curShelfSig = computeShelfSig(curSnap, curShelfView)
                    if curShelfSig ~= ctx.lastShelfSig or (os.clock() - ctx.lastShelfRefreshAt) >= 5.0 then
                        ctx.refreshLiveShelf()
                    end
                end
                if ctx.sellPreviewLabel and isLabelVisible(ctx.sellPreviewLabel) then
                    local invCount = (type(curSnap) == "table" and type(curSnap.inv) == "table") and #curSnap.inv or 0
                    local moneyVal = (type(curSnap) == "table" and tonumber(curSnap.money)) or 0
                    local curSellSig = getSellFilterSig() .. "|" .. tostring(invCount) .. "|" .. tostring(moneyVal)
                    if curSellSig ~= lastSellSig then
                        lastSellSig = curSellSig
                        ctx.setLabelIfChanged("sellPreview", ctx.sellPreviewLabel, SellService.getPreviewText())
                    end
                end
                if ctx.townStatusLabel and isLabelVisible(ctx.townStatusLabel) then
                    local life = type(curSnap) == "table" and curSnap.life or nil
                    local byte = type(curSnap) == "table" and curSnap.byte or nil
                    local activeStr = (type(life) == "table" and type(life.active) == "table")
                        and (tostring(life.active.id) .. ":" .. tostring(life.active.stage))
                        or "none"
                    local shopNext = (type(curSnap) == "table" and type(curSnap.shops) == "table")
                        and math.floor(tonumber(curSnap.shops.next) or 0)
                        or 0
                    local invTotal = 0
                    if type(curSnap) == "table" and type(curSnap.inventory) == "table" then
                        for _, q in pairs(curSnap.inventory) do
                            if type(q) == "number" then
                                invTotal = invTotal + q
                            end
                        end
                    end
                    local curTownSig = tostring(type(life) == "table" and life.done)
                        .. "|" .. tostring(type(life) == "table" and type(life.gifts) == "table" and #life.gifts or 0)
                        .. "|" .. tostring(type(life) == "table" and type(life.cardsOut) == "table" and #life.cardsOut or 0)
                        .. "|" .. activeStr
                        .. "|" .. tostring(type(byte) == "table" and byte.here)
                        .. "|" .. tostring(type(byte) == "table" and byte.next)
                        .. "|" .. tostring(shopNext)
                        .. "|" .. tostring(invTotal)
                    if curTownSig ~= lastTownSig then
                        lastTownSig = curTownSig
                        ctx.setLabelIfChanged("townStatus", ctx.townStatusLabel, formatTownRichText())
                    end
                end
                if ctx.diagFeedLabel and isLabelVisible(ctx.diagFeedLabel) then
                    ctx.setLabelIfChanged("diagFeed", ctx.diagFeedLabel, formatDiagFeedText())
                end
                Watcher.recordTiming("ui_refresh", os.clock() - t0)
            end
            task.wait(2.5)
        end
    end)
end

-- ================= LIFECYCLE =================
function UI.init(onUnload)
    local hub = UIHub.create({
        title = "GENESIS",
        footer = "Warnetopia v33 - Genesis Hub",
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        onUnload = onUnload,
        onBeforeTeleport = function()
            PerfService.saveNow(true)
        end,
    })
    UI.hub = hub

    local function notifyFn(title, text, duration, icon)
        hub:notify(title, text, duration, icon)
    end
    StoreService.setNotifier(notifyFn)
    ByteService.setNotifier(notifyFn)
    SellService.setNotifier(notifyFn)
    PerfService.setNotifier(notifyFn)

    if hub.isFallback then
        hub:notify("GENESIS", "Obsidian unavailable, running headless with fallback controls", 4)
        return
    end

    UI.running = true

    local splash = UIHub.createLoading(hub, {
        Title = "GENESIS HUB v33",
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
                local snap = State.snap
                local cashStr = hub.privacyMode and "HIDDEN" or State.formatMoney(State.getMoney())
                local dayNum = (type(snap) == "table" and tonumber(snap.day)) or 1
                local queueCount = (type(snap) == "table" and type(snap.queue) == "table") and #snap.queue or 0
                return string.format("GENESIS AFK MODE\nCash: %s | Day: %d | Queue: %d", cashStr, dayNum, queueCount)
            end,
            isExternalWalk = function()
                return Movement.isWalkingPath(), Movement.getActiveWalkSpeed()
            end,
        })
    end)
    if okUniv then
        UI.universalCtrl = univResult
        PerfService.setUniversalController(univResult)
    else
        warn("[GENESIS] UniversalTab.attach failed:", univResult)
    end

    PerfService.setToggleSync(function(key, val)
        local tog = hub.Toggles and hub.Toggles[key]
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, val == true)
        end
    end)

    Watcher.setPerfMetaProvider(function()
        local mf = hub.mainFrame
        local gui = hub.Library and hub.Library.ScreenGui
        local obsidianGuiCount = nil
        if gui and typeof(gui) == "Instance" then
            local okCount, count = pcall(function()
                return #gui:GetDescendants()
            end)
            if okCount and type(count) == "number" then
                obsidianGuiCount = count
            end
        end
        return {
            uiVisible = type(hub.isVisible) == "function" and hub:isVisible() or false,
            mainFrameVisible = (mf and mf:IsA("GuiObject")) and mf.Visible or nil,
            libraryToggled = hub.Library and hub.Library.Toggled or nil,
            obsidianGuiCount = obsidianGuiCount,
            perf = PerfService.getStats(),
            universal = (UI.universalCtrl and type(UI.universalCtrl.getPerfMeta) == "function")
                and UI.universalCtrl.getPerfMeta()
                or nil,
        }
    end)

    local lastLabelTexts = {}
    local ctx = {
        hub = hub,
        miniHudPill = hub:addDraggablePill("FPS -- | Syncing...", "activity"),
        setLabelIfChanged = function(key, labelObj, nextText)
            if not labelObj or type(labelObj.SetText) ~= "function" then
                return
            end
            if lastLabelTexts[key] == nextText then
                return
            end
            lastLabelTexts[key] = nextText
            pcall(labelObj.SetText, labelObj, nextText)
        end,
    }
    if ctx.miniHudPill then
        ctx.miniHudPill:setVisible(Config.get("ui_mini_hud") == true)
    end

    splash:setStep(2, "Building Cafe & Travel...")
    buildWarnetTab(ctx)
    buildTravelTab(ctx)
    buildUpgradeTab(ctx)

    splash:setStep(3, "Building Stores & Town...")
    buildShopsTab(ctx)
    buildTownTab(ctx)

    splash:setStep(4, "Finalizing HUD...")
    buildSettingsTab(ctx, onUnload)
    splash:finish()

    hub:selectTab(ctx.warnetTab)
    startLiveRefreshLoops(ctx)
end

function UI.destroy()
    UI.running = false
    StoreService.setNotifier(nil)
    ByteService.setNotifier(nil)
    SellService.setNotifier(nil)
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
