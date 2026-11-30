-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local StarterGui = game:GetService("StarterGui")

-- ================= MODULE =================
local Config = require("config")
local State = require("state")

local UI = {
    window = nil,
    fallbackGui = nil,
}

local WINDUI_URL = "https://github.com/Footagesus/WindUI/releases/latest/download/main.lua"

local function notify(title, text)
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = title or "GENESIS",
            Text = text or "",
            Duration = 3,
        })
    end)
end

local function createFallbackUi(onUnload)
    local parentGui = CoreGui
    if gethui then
        local ok, hui = pcall(gethui)
        if ok and hui then
            parentGui = hui
        end
    end

    local old = parentGui:FindFirstChild("GenesisWarnetopiaFallback")
    if old then
        old:Destroy()
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisWarnetopiaFallback"
    gui.ResetOnSpawn = false
    gui.Parent = parentGui

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 220, 0, 84)
    frame.Position = UDim2.new(1, -236, 0, 16)
    frame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -16, 0, 24)
    label.Position = UDim2.new(0, 8, 0, 8)
    label.BackgroundTransparency = 1
    label.Text = "GENESIS WARNETOPIA"
    label.TextColor3 = Color3.fromRGB(235, 240, 250)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 12
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = frame

    local unloadBtn = Instance.new("TextButton")
    unloadBtn.Size = UDim2.new(1, -16, 0, 30)
    unloadBtn.Position = UDim2.new(0, 8, 1, -38)
    unloadBtn.BackgroundColor3 = Color3.fromRGB(172, 52, 52)
    unloadBtn.Text = "Unload Genesis"
    unloadBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    unloadBtn.Font = Enum.Font.GothamBold
    unloadBtn.TextSize = 12
    unloadBtn.Parent = frame

    local btnCorner = Instance.new("UICorner")
    btnCorner.CornerRadius = UDim.new(0, 6)
    btnCorner.Parent = unloadBtn

    unloadBtn.MouseButton1Click:Connect(function()
        if onUnload then
            onUnload()
        end
    end)

    UI.fallbackGui = gui
end

local function addToggle(tab, title, desc, key)
    tab:Toggle({
        Title = title,
        Desc = desc,
        Default = Config.get(key),
        Callback = function(val)
            Config.set(key, val)
        end,
    })
end

function UI.init(onUnload)
    local ok, WindUI = pcall(function()
        return loadstring(game:HttpGet(WINDUI_URL))()
    end)

    if not ok or type(WindUI) ~= "table" then
        createFallbackUi(onUnload)
        notify("GENESIS", "WindUI unavailable, running headless with fallback controls")
        return
    end

    local win = WindUI:CreateWindow({
        Title = "Genesis | Warnetopia",
        Author = "Genesis Suite",
        Folder = "GenesisWarnetopia",
        Size = UDim2.fromOffset(520, 380),
        Transparent = true,
        Theme = "Dark",
        SideBarWidth = 140,
    })
    UI.window = win

    local cafeTab = win:Tab({ Title = "Cafe" })
    addToggle(cafeTab, "Auto Open Shop", "Keep internet cafe open automatically", "f_open")
    addToggle(cafeTab, "Auto Day Continue", "Dismiss end-of-day summary modal", "f_day")
    addToggle(cafeTab, "Auto Fair Pricing", "Apply fair pricing across stations", "f_price")
    addToggle(cafeTab, "Auto Offline Claim", "Claim offline earnings when available", "f_offline")
    addToggle(cafeTab, "Auto Skip Tutorial", "Skip tutorial prompts automatically", "f_tut")
    addToggle(cafeTab, "Auto Group Claim", "Attempt group reward claim", "f_group")
    addToggle(cafeTab, "Auto Repair", "Trigger nearby repair prompts", "f_repair")
    addToggle(cafeTab, "Auto Clean", "Trigger nearby clean and trash prompts", "f_clean")

    local custTab = win:Tab({ Title = "Customers" })
    addToggle(custTab, "Auto Serve & Assign", "Serve queued customers and auto-assign desks", "f_serve")
    addToggle(custTab, "Auto Kitchen & Food", "Trigger cooking and food serving prompts", "f_food")
    addToggle(custTab, "Auto Missions", "Accept, buy quest items, and hand in quests", "f_mission")

    local upgTab = win:Tab({ Title = "Upgrades" })
    addToggle(upgTab, "Auto Buy Rooms", "Purchase unlocked cafe zones within budget", "u_rooms")
    addToggle(upgTab, "Auto Internet Plan", "Upgrade internet plans within budget", "u_net")
    addToggle(upgTab, "Auto Game Licenses", "Unlock new game licenses within budget", "u_games")
    addToggle(upgTab, "Auto Hire Staff", "Hire available staff within budget", "u_staff")
    addToggle(upgTab, "Auto Buy Stock & Gear", "Purchase minimart, PC, and furniture stock", "u_stock")
    addToggle(upgTab, "Auto Buy Kitchen", "Purchase kitchen appliances within budget", "u_kitchen")
    addToggle(upgTab, "Auto Place Builder", "Place owned inventory items using PlaceLogic", "u_build")
    addToggle(upgTab, "Collect Town Cards", "Collect town cards automatically", "t_cards")
    addToggle(upgTab, "Collect Town Gifts", "Collect town gifts automatically", "t_gifts")
    addToggle(upgTab, "Catch Town Cat", "Catch town cat when spawned", "t_cat")

    upgTab:Dropdown({
        Title = "Upgrade Quality Tier",
        Values = { "Best I Can Afford", "Budget", "Max Tier" },
        Value = Config.get("u_quality"),
        Callback = function(val)
            Config.set("u_quality", val)
        end,
    })

    upgTab:Input({
        Title = "Keep Money Reserve",
        Placeholder = "0",
        Value = tostring(Config.get("u_keep") or 0),
        Callback = function(val)
            Config.set("u_keep", tonumber(val) or 0)
        end,
    })

    local playerTab = win:Tab({ Title = "Player" })
    addToggle(playerTab, "Anti-AFK", "Prevent idle kick via VirtualUser", "p_afk")
    addToggle(playerTab, "Custom WalkSpeed", "Override character walk speed", "p_speed")
    playerTab:Slider({
        Title = "WalkSpeed",
        Step = 1,
        Value = { Min = 16, Max = 80, Default = Config.get("p_speed_v") or 24 },
        Callback = function(val)
            Config.set("p_speed_v", tonumber(val) or 24)
        end,
    })
    addToggle(playerTab, "Infinite Jump", "Allow mid-air jumping", "p_infjump")
    addToggle(playerTab, "Safe Noclip", "Disable part collision while moving", "p_noclip")
    addToggle(playerTab, "Low GFX Optimizer", "Disable shadows and particles", "p_lowgfx")

    local cfgTab = win:Tab({ Title = "Settings" })
    cfgTab:Button({
        Title = "Save Config",
        Callback = function()
            if Config.save() then
                notify("GENESIS", "Config saved")
            end
        end,
    })
    cfgTab:Button({
        Title = "Load Config",
        Callback = function()
            if Config.load() then
                notify("GENESIS", "Config loaded")
            end
        end,
    })
    cfgTab:Button({
        Title = "Reset Config",
        Callback = function()
            Config.reset()
            notify("GENESIS", "Config reset to defaults")
        end,
    })
    cfgTab:Button({
        Title = "Unload Genesis",
        Callback = function()
            if onUnload then
                onUnload()
            end
        end,
    })

    notify("GENESIS", "Warnetopia suite loaded (Money: " .. tostring(State.getMoney()) .. ")")
end

function UI.destroy()
    if UI.window and UI.window.Destroy then
        pcall(function()
            UI.window:Destroy()
        end)
    end
    if UI.fallbackGui then
        pcall(function()
            UI.fallbackGui:Destroy()
        end)
    end
    UI.window = nil
    UI.fallbackGui = nil
end

return UI
