-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local ByteService = require("services/byte_service")
local SellService = require("services/sell_service")
local StoreService = require("services/store_service")
local TownService = require("services/town_service")
local UpgradeService = require("services/upgrade_service")
local PlayerService = require("services/player_service")
local UIHub = require("ui_hub")

local UI = {
    hub = nil,
    running = false,
}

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

function UI.init(onUnload)
    local hub = UIHub.create({
        title = "GENESIS",
        footer = "Warnetopia - Genesis Hub",
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        onUnload = onUnload,
    })
    UI.hub = hub

    local function notifyFn(title, text, duration, icon)
        hub:notify(title, text, duration, icon)
    end
    StoreService.setNotifier(notifyFn)
    ByteService.setNotifier(notifyFn)
    SellService.setNotifier(notifyFn)

    if hub.isFallback then
        hub:notify("GENESIS", "Obsidian unavailable, running headless with fallback controls", 4)
        return
    end

    UI.running = true

    local cafeTab = hub:addTab("Cafe", "zap")
    local custBox = hub:addLeftGroupbox(cafeTab, "Customers", "users")
    addToggle(custBox, "f_open", "Auto Open Cafe", "Keep internet cafe open automatically")
    addToggle(custBox, "f_serve", "Instant Check-In", "Serve queue and auto-assign desks with zero modal flash", function(val)
        State.setAssignSuppress(val)
    end)
    addToggle(custBox, "f_day", "Auto Next Day", "Dismiss end-of-day report automatically with zero flash", function(val)
        State.setDayReportSuppress(val)
    end)
    addToggle(custBox, "f_price", "No-Walkout Prices", "Apply fair prices across all stations")

    local workBox = hub:addLeftGroupbox(cafeTab, "Work", "wrench")
    addToggle(workBox, "f_clean", "Auto Clean Trash", "Lot-scoped trash cleanup using Cafe movement mode")
    addToggle(workBox, "f_repair", "Auto Repair PCs", "Lot-scoped PC repair using Cafe movement mode")
    addToggle(workBox, "f_food", "Auto Food Orders", "Lot-scoped state machine cooking and serving snap.orders")

    local statusBox = hub:addRightGroupbox(cafeTab, "Status", "activity")
    addToggle(statusBox, "pause_all", "Pause All", "Pause all automated Cafe, Grow, Store, and Town loops", function(val)
        State.setPaused(val)
    end)
    if statusBox and type(statusBox.AddDivider) == "function" then
        statusBox:AddDivider()
    end
    local statusLabel = statusBox and statusBox:AddLabel({
        Text = State.getStatusSummary(),
        DoesWrap = true,
    })

    local extrasBox = hub:addRightGroupbox(cafeTab, "Extras", "gift")
    addToggle(extrasBox, "f_offline", "Claim Offline Cash", "Claim offline cash earnings when available")
    addToggle(extrasBox, "f_tut", "Skip Tutorial", "Skip tutorial prompts automatically")
    addToggle(extrasBox, "f_group", "Claim Group Reward", "Attempt group reward claim when eligible")
    if extrasBox and type(extrasBox.AddDivider) == "function" then
        extrasBox:AddDivider("Quests")
    end
    addToggle(extrasBox, "q_accept", "Auto Accept Quests", "Accept available town quests automatically")
    addToggle(extrasBox, "q_complete", "Auto Complete Quests", "Buy items, catch cat, deliver, and hand in quests")

    local growTab = hub:addTab("Grow", "trending-up")
    local buildBox = hub:addLeftGroupbox(growTab, "Build", "cpu")
    addToggle(buildBox, "u_build", "Auto Build PCs", "Place owned floor items via PlaceLogic")

    local expandBox = hub:addLeftGroupbox(growTab, "Expand", "layers")
    addToggle(expandBox, "u_staff", "Auto Hire Staff", "Hire available staff slots within budget")
    addToggle(expandBox, "u_net", "Auto Internet Upgrade", "Upgrade internet plan within budget")
    addToggle(expandBox, "u_rooms", "Auto Buy Rooms", "Unlock adjacent cafe zones within budget")
    addToggle(expandBox, "u_games", "Auto Game Licenses", "Purchase game licenses within budget")

    local sellBox = hub:addLeftGroupbox(growTab, "Bulk Sell (Inventory)", "trash-2")
    addToggle(sellBox, "sell_auto", "Auto Bulk Sell", "Automatically sell matching inventory stacks safely")
    hub:addDropdown(sellBox, "sell_tiers", {
        Text = "Sell Gear Tiers (PC / Console)",
        Values = { "T1", "T2", "T3", "T4" },
        Default = Config.get("sell_tiers") or { T1 = true },
        Multi = true,
        Callback = function(val)
            Config.set("sell_tiers", type(val) == "table" and val or {})
        end,
    })
    hub:addDropdown(sellBox, "sell_cats", {
        Text = "Sell Categories",
        Values = { "furniture", "decor", "kitchen", "home" },
        Default = Config.get("sell_cats") or {},
        Multi = true,
        Callback = function(val)
            Config.set("sell_cats", type(val) == "table" and val or {})
        end,
    })
    addToggle(sellBox, "sell_protect_rare", "Protect Rare / Town Items", "Never sell Rare, Very Rare, Exclusive, Mahakarya, or town items")
    addToggle(sellBox, "sell_protect_mk", "Protect Mahakarya Ingredients", "Never sell items required by Mahakarya recipes")
    addSlider(sellBox, "sell_keep_qty", "Keep Min Qty", 0, 20, " pcs")
    if sellBox and type(sellBox.AddDivider) == "function" then
        sellBox:AddDivider()
    end
    local sellPreviewLabel = sellBox and sellBox:AddLabel({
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

    local kitchenBox = hub:addRightGroupbox(growTab, "Kitchen", "coffee")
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

    local budgetBox = hub:addRightGroupbox(growTab, "Budget", "wallet")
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
    local billLabel = budgetBox and budgetBox:AddLabel({
        Text = "Tomorrow Bill Reserve: " .. State.formatMoney(State.getTomorrowBill(State.snap)),
        DoesWrap = true,
    })

    local storesTab = hub:addTab("Stores", "shopping-bag")
    local storeAutoBox = hub:addLeftGroupbox(storesTab, "Store Automation", "store")
    addToggle(storeAutoBox, "s_enabled", "Master Auto-Buy", "Store Tour Runner buying matching 5-min stock using Stores movement mode")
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

    local rulesBox = hub:addLeftGroupbox(storesTab, "Store Rules", "sliders-horizontal")
    local STORE_DEFS = {
        { id = "computer", label = "Toko Komputer (computer)" },
        { id = "decor", label = "Galeri Dekorasi (decor)" },
        { id = "furniture", label = "Mebel Jati (furniture)" },
        { id = "kitchen", label = "Toko Alat Kafe (kitchen)" },
        { id = "minimart", label = "Minimart 24 (minimart)" },
        { id = "home", label = "Rumah Idaman (home)" },
    }
    local storeLabels = {}
    for _, def in ipairs(STORE_DEFS) do
        table.insert(storeLabels, def.label)
    end
    local editStoreDropdown = hub:addDropdown(rulesBox, "s_edit_store", {
        Text = "Configure Store",
        Values = storeLabels,
        Default = Config.get("s_edit_store") or "Toko Komputer (computer)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("s_edit_store", val)
            end
        end,
    })
    local editStoreOpt = (hub.Options and hub.Options.s_edit_store) or editStoreDropdown

    for _, def in ipairs(STORE_DEFS) do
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
                hub:addDropdown(dep, "s_tiers_computer", {
                    Text = "PC Tiers",
                    Values = { "T1", "T2", "T3", "T4" },
                    Default = Config.get("s_tiers_computer") or { T4 = true },
                    Multi = true,
                    Callback = function(val)
                        Config.set("s_tiers_computer", type(val) == "table" and val or {})
                    end,
                })
            end
            addToggle(dep, mkKey, "Buy Mahakarya Ingredients", "Always buy Mahakarya recipe ingredients in Smart Filter mode")
            hub:addDropdown(dep, blKey, {
                Text = "Blacklist (Skip)",
                Values = storeChoices,
                Default = Config.get(blKey) or {},
                Multi = true,
                Searchable = true,
                Callback = function(val)
                    Config.set(blKey, type(val) == "table" and val or {})
                end,
            })
            hub:addDropdown(dep, wlKey, {
                Text = "Whitelist (Always Buy)",
                Values = storeChoices,
                Default = Config.get(wlKey) or {},
                Multi = true,
                Searchable = true,
                Callback = function(val)
                    Config.set(wlKey, type(val) == "table" and val or {})
                end,
            })

            if editStoreOpt and type(dep.SetupDependencies) == "function" then
                dep:SetupDependencies({ { editStoreOpt, def.label } })
            end
        end
    end

    local liveDashBox = hub:addRightGroupbox(storesTab, "Live Shelf Dashboard", "activity")
    local selectedLiveEntries = {}
    local initialLiveChoices, lastLiveShelfSig = StoreService.getLiveShelfChoices(Config.get("s_dash_view"))
    local storeStatusLabel = nil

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

    local function refreshLiveShelf()
        local view = Config.get("s_dash_view") or "All Stores"
        if storeStatusLabel and type(storeStatusLabel.SetText) == "function" then
            pcall(storeStatusLabel.SetText, storeStatusLabel, StoreService.getLiveDashboardText(view))
        end
        local choices, sig = StoreService.getLiveShelfChoices(view)
        if sig ~= lastLiveShelfSig then
            lastLiveShelfSig = sig
            local opt = hub.Options and hub.Options.s_live_picker
            if opt and type(opt.SetValues) == "function" then
                pcall(opt.SetValues, opt, choices)
            end
        end
    end

    hub:addDropdown(liveDashBox, "s_dash_view", {
        Text = "View Store",
        Values = { "All Stores", "computer", "decor", "furniture", "kitchen", "minimart", "home" },
        Default = Config.get("s_dash_view") or "All Stores",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("s_dash_view", val)
                refreshLiveShelf()
            end
        end,
    })
    hub:addDropdown(liveDashBox, "s_live_picker", {
        Text = "Live Shelf Quick Picker",
        Values = initialLiveChoices,
        Default = {},
        Multi = true,
        Searchable = true,
        Callback = function(val)
            selectedLiveEntries = type(val) == "table" and val or {}
        end,
    })
    if liveDashBox then
        liveDashBox:AddButton({
            Text = "Buy Selected Now",
            Func = function()
                local count = StoreService.buySpecificEntries(selectedLiveEntries)
                hub:notify(
                    "Live Shelf",
                    count > 0 and ("Bought " .. tostring(count) .. " selected item(s)") or "No selected live items could be bought",
                    3,
                    "shopping-bag"
                )
                refreshLiveShelf()
            end,
        })
        liveDashBox:AddButton({
            Text = "Blacklist Selected",
            Func = function()
                local affected = StoreService.addEntriesToStoreList(selectedLiveEntries, "s_blacklist_")
                local updatedStores = syncStoreListOptions(affected, "s_blacklist_")
                hub:notify(
                    "Live Shelf",
                    updatedStores > 0 and ("Added selected items to Blacklist (" .. tostring(updatedStores) .. " store(s))") or "Select live items first",
                    3,
                    "ban"
                )
                refreshLiveShelf()
            end,
        })
        liveDashBox:AddButton({
            Text = "Whitelist Selected",
            Func = function()
                local affected = StoreService.addEntriesToStoreList(selectedLiveEntries, "s_whitelist_")
                local updatedStores = syncStoreListOptions(affected, "s_whitelist_")
                hub:notify(
                    "Live Shelf",
                    updatedStores > 0 and ("Added selected items to Whitelist (" .. tostring(updatedStores) .. " store(s))") or "Select live items first",
                    3,
                    "check"
                )
                refreshLiveShelf()
            end,
        })
        if type(liveDashBox.AddDivider) == "function" then
            liveDashBox:AddDivider()
        end
        storeStatusLabel = liveDashBox:AddLabel({
            Text = StoreService.getLiveDashboardText(Config.get("s_dash_view")),
            DoesWrap = true,
        })
    end

    local townTab = hub:addTab("Town", "map")
    local collectBox = hub:addLeftGroupbox(townTab, "Collect", "sparkles")
    addToggle(collectBox, "t_gifts", "Collect Hidden Gifts", "Travel to ClientLife Gift models and collect via prompt + remote")
    addToggle(collectBox, "t_cards", "Collect Rare Cards", "Travel to ClientLife Card models and collect via prompt + remote")
    addToggle(collectBox, "t_cat", "Auto Catch Cat", "Travel to lost town cat and catch via prompt + remote")

    local byteBox = hub:addLeftGroupbox(townTab, "Professor Byte", "cpu")
    addToggle(byteBox, "b_claim", "Auto Claim Mahakarya", "Claim finished Professor Byte craft orders")
    addToggle(byteBox, "b_craft", "Auto Craft Mahakarya", "Craft available Mahakarya offers within budget reserve")
    addToggle(byteBox, "b_resume", "Auto Resume Summon", "Resume banked Professor Byte summon time when away")
    if byteBox then
        if type(byteBox.AddDivider) == "function" then
            byteBox:AddDivider()
        end
        byteBox:AddButton({
            Text = "Claim Ready Order",
            Func = function()
                if not ByteService.claimNow() then
                    hub:notify("Professor Byte", "No completed craft order ready to claim", 3, "info")
                end
            end,
        })
        byteBox:AddButton({
            Text = "Craft Available Offer",
            Func = function()
                if not ByteService.craftAvailable() then
                    hub:notify("Professor Byte", "No craftable offer meets recipe and reserve", 3, "info")
                end
            end,
        })
    end

    local townStatusBox = hub:addRightGroupbox(townTab, "Town Status", "radar")
    local townStatusLabel = townStatusBox and townStatusBox:AddLabel({
        Text = TownService.getSummaryText(),
        DoesWrap = true,
    })

    local byteStatusBox = hub:addRightGroupbox(townTab, "Byte Offers", "gem")
    local byteStatusLabel = byteStatusBox and byteStatusBox:AddLabel({
        Text = ByteService.getSummaryText(),
        DoesWrap = true,
    })

    local playerTab = hub:addTab("Player", "user")
    local moveBox = hub:addLeftGroupbox(playerTab, "Movement", "gauge")
    local speedToggle = addToggle(moveBox, "p_speed", "Speed", "Override character WalkSpeed")
    local speedDep = hub:addDependencyBox(moveBox)
    addSlider(speedDep or moveBox, "p_speed_v", "WalkSpeed", 16, 60, " ws")
    if speedDep and speedToggle and type(speedDep.SetupDependencies) == "function" then
        speedDep:SetupDependencies({ { speedToggle, true } })
    end

    local flyToggle = addToggle(moveBox, "p_fly", "Fly", "Camera-relative flight (WASD / thumbstick)")
    local flyDep = hub:addDependencyBox(moveBox)
    addSlider(flyDep or moveBox, "p_fly_v", "FlySpeed", 20, 120, " spd")
    if flyDep and flyToggle and type(flyDep.SetupDependencies) == "function" then
        flyDep:SetupDependencies({ { flyToggle, true } })
    end

    if moveBox and type(moveBox.AddDivider) == "function" then
        moveBox:AddDivider()
    end
    addToggle(moveBox, "p_noclip", "Noclip", "Disable character collision safely")
    addToggle(moveBox, "p_infjump", "Infinite Jump", "Allow jumping in mid-air")
    addToggle(moveBox, "p_afk", "Anti-AFK", "Prevent idle kick via VirtualUser")

    local travelBox = hub:addLeftGroupbox(playerTab, "Travel / Movement Method", "navigation")
    hub:addDropdown(travelBox, "m_cafe", {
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
    hub:addDropdown(travelBox, "m_stores", {
        Text = "Store Tour Mode",
        Values = Movement.MODES,
        Default = Config.get("m_stores") or "Safe Slide (Noclip)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_stores", val)
            end
        end,
    })
    hub:addDropdown(travelBox, "m_town", {
        Text = "Town & Quests Mode",
        Values = Movement.MODES,
        Default = Config.get("m_town") or "Safe Slide (Noclip)",
        Multi = false,
        Callback = function(val)
            if type(val) == "string" then
                Config.set("m_town", val)
            end
        end,
    })
    addToggle(travelBox, "m_return_cafe", "Return to Cafe", "Return to your cafe lot after Store Tour or Town collection")
    addSlider(travelBox, "m_walk_speed", "Pathfind Walk Speed", 16, 60, " ws")

    local lagBox = hub:addRightGroupbox(playerTab, "Lag Reducer", "cpu")
    addToggle(lagBox, "p_lowgfx", "Low Graphics", "Disable shadows, fog, and particles")
    addToggle(lagBox, "p_render3d", "Turn Off 3D (AFK)", "Disable 3D world rendering to save CPU/GPU", function()
        PlayerService.applyRender3d()
    end)

    local playersBox = hub:addRightGroupbox(playerTab, "Players", "users")
    local selectedPlayer = nil
    local playerNames = PlayerService.getPlayerNames()
    local playerDropdown = hub:addDropdown(playersBox, "PlayerTarget", {
        Text = "Player",
        Values = playerNames,
        Default = playerNames[1],
        Multi = false,
        Searchable = true,
        Callback = function(val)
            selectedPlayer = val
        end,
    })
    if playersBox then
        playersBox:AddButton({
            Text = "Teleport",
            Func = function()
                if selectedPlayer then
                    PlayerService.teleportTo(selectedPlayer)
                end
            end,
        })
        playersBox:AddButton({
            Text = "Refresh",
            Func = function()
                local updated = PlayerService.getPlayerNames()
                if playerDropdown and type(playerDropdown.SetValues) == "function" then
                    pcall(function()
                        playerDropdown:SetValues(updated)
                        playerDropdown:SetValue(updated[1])
                    end)
                end
            end,
        })
    end

    local settingsTab = hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        onUnload = onUnload,
    })

    local diagFeedLabel = nil
    if settingsTab then
        local diagBox = hub:addLeftGroupbox(settingsTab, "Diagnostics & Watcher", "terminal")
        if diagBox then
            diagBox:AddButton({
                Text = "Dump Live Diagnostics",
                Func = function()
                    local ok, info = Watcher.dumpDiagnostics(State.snap)
                    hub:notify(
                        "Diagnostics",
                        ok and ("Saved " .. tostring(info)) or ("Dump failed: " .. tostring(info)),
                        4,
                        ok and "check" or "alert-triangle"
                    )
                end,
            })
            if type(diagBox.AddDivider) == "function" then
                diagBox:AddDivider("Action / Toast Feed")
            end
            diagFeedLabel = diagBox:AddLabel({
                Text = Watcher.getFeedText(10),
                DoesWrap = true,
            })
        end
    end

    task.spawn(function()
        while UI.running and State.running do
            if statusLabel and type(statusLabel.SetText) == "function" then
                pcall(statusLabel.SetText, statusLabel, State.getStatusSummary())
            end
            if billLabel and type(billLabel.SetText) == "function" then
                local bill = State.getTomorrowBill(State.snap)
                local keep = tonumber(Config.get("u_keep")) or 0
                pcall(
                    billLabel.SetText,
                    billLabel,
                    string.format(
                        "Tomorrow Bill: %s\nTotal Protected Reserve: %s",
                        State.formatMoney(bill),
                        State.formatMoney(bill + keep)
                    )
                )
            end
            refreshLiveShelf()
            if sellPreviewLabel and type(sellPreviewLabel.SetText) == "function" then
                pcall(sellPreviewLabel.SetText, sellPreviewLabel, SellService.getPreviewText())
            end
            if townStatusLabel and type(townStatusLabel.SetText) == "function" then
                pcall(townStatusLabel.SetText, townStatusLabel, TownService.getSummaryText())
            end
            if byteStatusLabel and type(byteStatusLabel.SetText) == "function" then
                pcall(byteStatusLabel.SetText, byteStatusLabel, ByteService.getSummaryText())
            end
            if diagFeedLabel and type(diagFeedLabel.SetText) == "function" then
                pcall(diagFeedLabel.SetText, diagFeedLabel, Watcher.getFeedText(10))
            end
            task.wait(1)
        end
    end)

    hub:notify("GENESIS", "Warnetopia v10 loaded (Cash: " .. State.formatMoney(State.getMoney()) .. ")", 4, "zap")
end

function UI.destroy()
    UI.running = false
    StoreService.setNotifier(nil)
    ByteService.setNotifier(nil)
    SellService.setNotifier(nil)
    if UI.hub and type(UI.hub.destroy) == "function" then
        pcall(function()
            UI.hub:destroy()
        end)
    end
    UI.hub = nil
end

return UI
