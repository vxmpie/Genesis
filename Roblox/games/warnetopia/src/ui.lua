-- ================= MODULES =================
local Config = require("config")
local State = require("state")
local StoreService = require("services/store_service")
local TownService = require("services/town_service")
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
        title = "Genesis | Warnetopia",
        footer = "Warnetopia v2 | Genesis Gold",
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        onUnload = onUnload,
    })
    UI.hub = hub

    if hub.isFallback then
        hub:notify("GENESIS", "Obsidian unavailable, running headless with fallback controls", 4)
        return
    end

    UI.running = true

    local cafeTab = hub:addTab("Cafe", "zap")
    local custBox = hub:addLeftGroupbox(cafeTab, "Customers", "users")
    addToggle(custBox, "f_open", "Auto Open Cafe", "Keep internet cafe open automatically")
    addToggle(custBox, "f_serve", "Instant Check-In", "Serve queue, auto-assign desks, and dismiss modal")
    addToggle(custBox, "f_day", "Auto Next Day", "Dismiss end-of-day report automatically")
    addToggle(custBox, "f_price", "No-Walkout Prices", "Apply fair prices across all stations")

    local workBox = hub:addLeftGroupbox(cafeTab, "Work", "wrench")
    addToggle(workBox, "f_clean", "Auto Clean Trash", "Trigger nearby clean and trash prompts")
    addToggle(workBox, "f_repair", "Auto Repair PCs", "Trigger nearby repair prompts")
    addToggle(workBox, "f_food", "Auto Food Orders", "Trigger nearby cooking and serving prompts")

    local statusBox = hub:addRightGroupbox(cafeTab, "Status", "activity")
    addToggle(statusBox, "pause_all", "Pause All", "Pause all automated Cafe, Grow, Store, and Town loops", function(val)
        State.setPaused(val)
    end)
    local statusLabel = statusBox and statusBox:AddLabel({
        Text = State.getStatusSummary(),
        DoesWrap = true,
    })

    local extrasBox = hub:addRightGroupbox(cafeTab, "Extras", "gift")
    addToggle(extrasBox, "f_offline", "Claim Offline Cash", "Claim offline cash earnings when available")
    addToggle(extrasBox, "f_mission", "Auto Missions", "Accept, buy quest items, and hand in quests")
    addToggle(extrasBox, "f_tut", "Skip Tutorial", "Skip tutorial prompts automatically")
    addToggle(extrasBox, "f_group", "Claim Group Reward", "Attempt group reward claim when eligible")

    local growTab = hub:addTab("Grow", "trending-up")
    local buildBox = hub:addLeftGroupbox(growTab, "Build", "cpu")
    addToggle(buildBox, "u_build", "Auto Build PCs", "Place owned floor items via PlaceLogic")

    local expandBox = hub:addLeftGroupbox(growTab, "Expand", "layers")
    addToggle(expandBox, "u_staff", "Auto Hire Staff", "Hire available staff slots within budget")
    addToggle(expandBox, "u_net", "Auto Internet Upgrade", "Upgrade internet plan within budget")
    addToggle(expandBox, "u_rooms", "Auto Buy Rooms", "Unlock adjacent cafe zones within budget")
    addToggle(expandBox, "u_games", "Auto Game Licenses", "Purchase game licenses within budget")

    local kitchenBox = hub:addRightGroupbox(growTab, "Kitchen", "coffee")
    addToggle(kitchenBox, "u_kitchen", "Auto Kitchen", "Buy missing kitchen appliances within budget")
    addToggle(kitchenBox, "u_stock", "Auto Food Stock", "Restock low cafe food inventory automatically")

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
    local storeTogglesBox = hub:addLeftGroupbox(storesTab, "Auto-Buy Stores", "store")
    addToggle(storeTogglesBox, "s_enabled", "Master Auto-Buy", "Enable rotating 5-minute store auto-buyer")
    addToggle(storeTogglesBox, "s_computer", "Toko Komputer (computer)", "Buy from PC & console store")
    addToggle(storeTogglesBox, "s_furniture", "Mebel Jati (furniture)", "Buy from furniture store")
    addToggle(storeTogglesBox, "s_decor", "Galeri Dekorasi (decor)", "Buy from decor & exclusive store")
    addToggle(storeTogglesBox, "s_kitchen", "Toko Alat Kafe (kitchen)", "Buy from kitchen store")
    addToggle(storeTogglesBox, "s_minimart", "Minimart 24 (minimart)", "Buy from minimart food stock store")
    addToggle(storeTogglesBox, "s_home", "Rumah Idaman (home)", "Buy from home store when floor 3 is unlocked")

    local filterBox = hub:addRightGroupbox(storesTab, "Smart Filter", "filter")
    hub:addDropdown(filterBox, "s_mode", {
        Text = "Filter Mode",
        Values = {
            "Rare / Town-Exclusive Only",
            "Mahakarya Ingredients",
            "Whitelist Only",
            "All Discounted",
        },
        Default = Config.get("s_mode") or "Rare / Town-Exclusive Only",
        Multi = false,
        Callback = function(val)
            Config.set("s_mode", val)
        end,
    })
    hub:addDropdown(filterBox, "s_whitelist", {
        Text = "Item Whitelist",
        Values = StoreService.getWhitelistChoices(),
        Default = Config.get("s_whitelist") or {},
        Multi = true,
        Searchable = true,
        Callback = function(val)
            Config.set("s_whitelist", type(val) == "table" and val or {})
        end,
    })
    local storeStatusLabel = filterBox and filterBox:AddLabel({
        Text = StoreService.getSummaryText(),
        DoesWrap = true,
    })

    local townTab = hub:addTab("Town", "map")
    local collectBox = hub:addLeftGroupbox(townTab, "Collect", "sparkles")
    addToggle(collectBox, "t_gifts", "Collect Hidden Gifts", "Collect town gifts via pure remote")
    addToggle(collectBox, "t_cards", "Collect Rare Cards", "Collect town rare cards via pure remote")
    addToggle(collectBox, "t_cat", "Auto Catch Cat", "Catch lost town cat via pure remote")

    local townStatusBox = hub:addRightGroupbox(townTab, "Town Status", "radar")
    local townStatusLabel = townStatusBox and townStatusBox:AddLabel({
        Text = TownService.getSummaryText(),
        DoesWrap = true,
    })

    local playerTab = hub:addTab("Player", "user")
    local moveBox = hub:addLeftGroupbox(playerTab, "Movement", "gauge")
    addToggle(moveBox, "p_speed", "Speed", "Override character WalkSpeed")
    addSlider(moveBox, "p_speed_v", "WalkSpeed", 16, 60, " ws")
    addToggle(moveBox, "p_fly", "Fly", "Camera-relative flight (WASD / thumbstick)")
    addSlider(moveBox, "p_fly_v", "FlySpeed", 20, 120, " spd")
    addToggle(moveBox, "p_noclip", "Noclip", "Disable character collision safely")
    addToggle(moveBox, "p_infjump", "Infinite Jump", "Allow jumping in mid-air")
    addToggle(moveBox, "p_afk", "Anti-AFK", "Prevent idle kick via VirtualUser")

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

    hub:attachSettingsTab({
        folder = "GenesisHub",
        subFolder = "Warnetopia",
        onUnload = onUnload,
    })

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
            if storeStatusLabel and type(storeStatusLabel.SetText) == "function" then
                pcall(storeStatusLabel.SetText, storeStatusLabel, StoreService.getSummaryText())
            end
            if townStatusLabel and type(townStatusLabel.SetText) == "function" then
                pcall(townStatusLabel.SetText, townStatusLabel, TownService.getSummaryText())
            end
            task.wait(0.75)
        end
    end)

    hub:notify("GENESIS", "Warnetopia v2 loaded (Cash: " .. State.formatMoney(State.getMoney()) .. ")", 4)
end

function UI.destroy()
    UI.running = false
    if UI.hub and type(UI.hub.destroy) == "function" then
        pcall(function()
            UI.hub:destroy()
        end)
    end
    UI.hub = nil
end

return UI
