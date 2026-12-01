-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local TeleportService = game:GetService("TeleportService")

-- ================= CONSTANTS =================
local OBSIDIAN_BASE = "https://raw.githubusercontent.com/deividcomsono/Obsidian/main/"
local LIBRARY_URL = OBSIDIAN_BASE .. "Library.lua"
local THEME_MANAGER_URL = OBSIDIAN_BASE .. "addons/ThemeManager.lua"
local SAVE_MANAGER_URL = OBSIDIAN_BASE .. "addons/SaveManager.lua"

local GENESIS_GOLD_HEX = {
    FontColor = "f3f3f5",
    MainColor = "17171b",
    AccentColor = "e5a00d",
    BackgroundColor = "0d0d0f",
    OutlineColor = "2c2820",
    BackgroundImage = "",
}

local UI_SCALES = {
    ["75%"] = 75,
    ["85%"] = 85,
    ["100%"] = 100,
    ["115%"] = 115,
    ["125%"] = 125,
}

-- ================= MODULE =================
local UIHub = {}

local function elevateIdentity()
    pcall(function()
        if setthreadidentity then
            setthreadidentity(4)
        end
    end)
end

local function safeCall(fn, ...)
    elevateIdentity()
    local results = table.pack(pcall(fn, ...))
    if not results[1] then
        return nil, results[2]
    end
    return table.unpack(results, 2, results.n)
end

local function safeLoadUrl(url)
    local ok, body = pcall(function()
        return game:HttpGet(url)
    end)
    if not ok or type(body) ~= "string" or #body == 0 then
        return nil
    end
    local fn, loadErr = loadstring(body)
    if not fn then
        return nil, loadErr
    end
    return safeCall(fn)
end

local function applyGenesisGoldScheme(Library)
    if type(Library) ~= "table" or type(Library.Scheme) ~= "table" then
        return
    end
    Library.Scheme.BackgroundColor = Color3.fromHex(GENESIS_GOLD_HEX.BackgroundColor)
    Library.Scheme.MainColor = Color3.fromHex(GENESIS_GOLD_HEX.MainColor)
    Library.Scheme.OutlineColor = Color3.fromHex(GENESIS_GOLD_HEX.OutlineColor)
    Library.Scheme.AccentColor = Color3.fromHex(GENESIS_GOLD_HEX.AccentColor)
    Library.Scheme.FontColor = Color3.fromHex(GENESIS_GOLD_HEX.FontColor)
    Library.Scheme.BackgroundImage = ""
end

local function buildFallbackGui(titleText, onUnload)
    local parentGui = CoreGui
    if gethui then
        local ok, hui = pcall(gethui)
        if ok and hui then
            parentGui = hui
        end
    end

    local old = parentGui:FindFirstChild("GenesisHubFallback")
    if old then
        old:Destroy()
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisHubFallback"
    gui.ResetOnSpawn = false
    gui.Parent = parentGui

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 230, 0, 88)
    frame.Position = UDim2.new(1, -246, 0, 16)
    frame.BackgroundColor3 = Color3.fromHex(GENESIS_GOLD_HEX.MainColor)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromHex(GENESIS_GOLD_HEX.AccentColor)
    stroke.Thickness = 1
    stroke.Parent = frame

    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -16, 0, 26)
    label.Position = UDim2.new(0, 8, 0, 8)
    label.BackgroundTransparency = 1
    label.Text = titleText or "GENESIS HUB"
    label.TextColor3 = Color3.fromHex(GENESIS_GOLD_HEX.FontColor)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 12
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = frame

    local unloadBtn = Instance.new("TextButton")
    unloadBtn.Size = UDim2.new(1, -16, 0, 32)
    unloadBtn.Position = UDim2.new(0, 8, 1, -40)
    unloadBtn.BackgroundColor3 = Color3.fromHex(GENESIS_GOLD_HEX.AccentColor)
    unloadBtn.Text = "Unload Genesis"
    unloadBtn.TextColor3 = Color3.fromHex(GENESIS_GOLD_HEX.BackgroundColor)
    unloadBtn.Font = Enum.Font.GothamBold
    unloadBtn.TextSize = 12
    unloadBtn.Parent = frame

    local btnCorner = Instance.new("UICorner")
    btnCorner.CornerRadius = UDim.new(0, 6)
    btnCorner.Parent = unloadBtn

    unloadBtn.MouseButton1Click:Connect(function()
        if type(onUnload) == "function" then
            onUnload()
        elseif type(_G.GenesisUnload) == "function" then
            _G.GenesisUnload()
        end
    end)

    return gui
end

local function rejoinServer()
    local lp = Players.LocalPlayer
    if not lp then
        return
    end
    pcall(function()
        if #Players:GetPlayers() <= 1 then
            lp:Kick("\nRejoining server...")
            task.wait(0.25)
            TeleportService:Teleport(game.PlaceId, lp)
        else
            TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, lp)
        end
    end)
end

local function hopServer(notifyFn)
    local lp = Players.LocalPlayer
    if not lp then
        return
    end
    local ok, result = pcall(function()
        local url = string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100",
            game.PlaceId
        )
        return HttpService:JSONDecode(game:HttpGet(url))
    end)

    if ok and type(result) == "table" and type(result.data) == "table" then
        local candidates = {}
        for _, srv in ipairs(result.data) do
            if type(srv) == "table" and srv.id and srv.id ~= game.JobId then
                local playing = tonumber(srv.playing) or 0
                local maxPlayers = tonumber(srv.maxPlayers) or 0
                if playing < maxPlayers then
                    table.insert(candidates, srv.id)
                end
            end
        end

        if #candidates > 0 then
            local pick = candidates[math.random(1, #candidates)]
            pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, pick, lp)
            end)
            return
        end
    end

    if notifyFn then
        notifyFn("GENESIS", "No open server found, attempting standard teleport", 3)
    end
    pcall(function()
        TeleportService:Teleport(game.PlaceId, lp)
    end)
end

function UIHub.notify(hub, title, text, duration)
    if hub and hub.Library and type(hub.Library.Notify) == "function" then
        local ok = pcall(function()
            hub.Library:Notify({
                Title = tostring(title or "GENESIS"),
                Description = tostring(text or ""),
                Time = duration or 3,
            })
        end)
        if ok then
            return
        end
    end
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = tostring(title or "GENESIS"),
            Text = tostring(text or ""),
            Duration = duration or 3,
        })
    end)
end

function UIHub.attachSettingsTab(window, opts)
    opts = opts or {}
    local Library = opts.library or (window and window._genesisLibrary)
    local ThemeManager = opts.themeManager or (window and window._genesisThemeManager)
    local SaveManager = opts.saveManager or (window and window._genesisSaveManager)
    local folder = opts.folder or "GenesisHub"
    local subFolder = opts.subFolder

    if not window or type(window.AddTab) ~= "function" then
        return nil
    end

    local settingsTab = safeCall(window.AddTab, window, "Settings", "settings")
    if not settingsTab then
        return nil
    end

    local menuGroup = safeCall(settingsTab.AddLeftGroupbox, settingsTab, "Menu", "sliders", true, false, false)
    if menuGroup then
        local bindLabel = safeCall(menuGroup.AddLabel, menuGroup, "Menu Keybind")
        if bindLabel and type(bindLabel.AddKeyPicker) == "function" then
            safeCall(bindLabel.AddKeyPicker, bindLabel, "MenuKeybind", {
                Default = "RightShift",
                NoUI = true,
                Text = "Menu keybind",
            })
            if Library and Library.Options and Library.Options.MenuKeybind then
                Library.ToggleKeybind = Library.Options.MenuKeybind
            end
        end

        safeCall(menuGroup.AddDropdown, menuGroup, "UIScale", {
            Text = "UI Scale",
            Values = { "75%", "85%", "100%", "115%", "125%" },
            Default = "100%",
            Multi = false,
            Callback = function(val)
                local scale = UI_SCALES[val] or 100
                if Library and type(Library.SetDPIScale) == "function" then
                    pcall(function()
                        Library:SetDPIScale(scale)
                    end)
                end
            end,
        })

        safeCall(menuGroup.AddButton, menuGroup, {
            Text = "Unload",
            Risky = true,
            Func = function()
                if type(opts.onUnload) == "function" then
                    opts.onUnload()
                elseif type(_G.GenesisUnload) == "function" then
                    _G.GenesisUnload()
                end
            end,
        })
    end

    local serverGroup = safeCall(settingsTab.AddLeftGroupbox, settingsTab, "Server", "server", true, false, false)
    if serverGroup then
        safeCall(serverGroup.AddButton, serverGroup, {
            Text = "Rejoin",
            Func = function()
                rejoinServer()
            end,
        })
        safeCall(serverGroup.AddButton, serverGroup, {
            Text = "Server Hop",
            Func = function()
                hopServer(function(t, d, sec)
                    if Library and type(Library.Notify) == "function" then
                        pcall(function()
                            Library:Notify({ Title = t, Description = d, Time = sec })
                        end)
                    end
                end)
            end,
        })
    end

    if SaveManager and Library then
        pcall(function()
            elevateIdentity()
            SaveManager:SetLibrary(Library)
            SaveManager:IgnoreThemeSettings()
            SaveManager:SetIgnoreIndexes({ "MenuKeybind", "UIScale" })
            SaveManager:SetFolder(folder)
            if subFolder and #subFolder > 0 then
                SaveManager:SetSubFolder(subFolder)
            end
            SaveManager:BuildConfigSection(settingsTab)
        end)
    end

    if ThemeManager and Library then
        local themeGroup = safeCall(settingsTab.AddRightGroupbox, settingsTab, "Themes", "palette", true, false, false)
        pcall(function()
            elevateIdentity()
            ThemeManager:SetLibrary(Library)
            ThemeManager:SetFolder(folder)
            if type(ThemeManager.BuiltInThemes) == "table" then
                ThemeManager.BuiltInThemes["Genesis Gold"] = { 0, GENESIS_GOLD_HEX }
            end
            ThemeManager:SetDefaultTheme({
                BackgroundColor = Color3.fromHex(GENESIS_GOLD_HEX.BackgroundColor),
                MainColor = Color3.fromHex(GENESIS_GOLD_HEX.MainColor),
                OutlineColor = Color3.fromHex(GENESIS_GOLD_HEX.OutlineColor),
                AccentColor = Color3.fromHex(GENESIS_GOLD_HEX.AccentColor),
                FontColor = Color3.fromHex(GENESIS_GOLD_HEX.FontColor),
                BackgroundImage = "",
            })
            if themeGroup then
                ThemeManager:ApplyToGroupbox(themeGroup)
            else
                ThemeManager:ApplyToTab(settingsTab)
            end
            pcall(function()
                ThemeManager:LoadDefault()
            end)
        end)
    end

    if SaveManager then
        pcall(function()
            elevateIdentity()
            SaveManager:LoadAutoloadConfig()
        end)
    end

    return settingsTab
end

function UIHub.create(opts)
    opts = opts or {}
    local Library = safeLoadUrl(LIBRARY_URL)
    if type(Library) ~= "table" then
        local fallbackGui = buildFallbackGui(opts.title, opts.onUnload)
        return {
            isFallback = true,
            fallbackGui = fallbackGui,
            Library = nil,
            Window = nil,
            addTab = function()
                return nil
            end,
            addLeftGroupbox = function()
                return nil
            end,
            addRightGroupbox = function()
                return nil
            end,
            addDropdown = function()
                return nil
            end,
            attachSettingsTab = function()
                return nil
            end,
            notify = function(self, title, text, duration)
                UIHub.notify(self, title, text, duration)
            end,
            destroy = function(self)
                if self.fallbackGui then
                    pcall(function()
                        self.fallbackGui:Destroy()
                    end)
                    self.fallbackGui = nil
                end
            end,
        }
    end

    applyGenesisGoldScheme(Library)

    local ThemeManager = safeLoadUrl(THEME_MANAGER_URL)
    local SaveManager = safeLoadUrl(SAVE_MANAGER_URL)

    local Window = safeCall(Library.CreateWindow, Library, {
        Title = opts.title or "Genesis Hub",
        Footer = opts.footer or "Genesis Suite",
        Icon = opts.icon,
        DisableSearch = false,
        GlobalSearch = true,
        ShowMobileButtons = true,
        MobileButtonsSide = "Left",
        ShowCustomCursor = false,
        ToggleKeybind = opts.toggleKeybind or Enum.KeyCode.RightShift,
        Center = true,
        AutoShow = true,
        Resizable = true,
    })

    if not Window then
        local fallbackGui = buildFallbackGui(opts.title, opts.onUnload)
        return {
            isFallback = true,
            fallbackGui = fallbackGui,
            Library = Library,
            Window = nil,
            addTab = function()
                return nil
            end,
            addLeftGroupbox = function()
                return nil
            end,
            addRightGroupbox = function()
                return nil
            end,
            addDropdown = function()
                return nil
            end,
            attachSettingsTab = function()
                return nil
            end,
            notify = function(self, title, text, duration)
                UIHub.notify(self, title, text, duration)
            end,
            destroy = function(self)
                if self.fallbackGui then
                    pcall(function()
                        self.fallbackGui:Destroy()
                    end)
                    self.fallbackGui = nil
                end
            end,
        }
    end

    Window._genesisLibrary = Library
    Window._genesisThemeManager = ThemeManager
    Window._genesisSaveManager = SaveManager

    local hub = {
        isFallback = false,
        Library = Library,
        ThemeManager = ThemeManager,
        SaveManager = SaveManager,
        Window = Window,
        Options = Library.Options,
        Toggles = Library.Toggles,
    }

    function hub:addTab(name, icon)
        return safeCall(self.Window.AddTab, self.Window, name, icon)
    end

    function hub:addSubTab(tab, name, icon)
        if not tab or type(tab.AddSubTab) ~= "function" then
            return nil
        end
        return safeCall(tab.AddSubTab, tab, name, icon)
    end

    function hub:addLeftGroupbox(tab, name, icon, collapsed)
        if not tab then
            return nil
        end
        return safeCall(tab.AddLeftGroupbox, tab, name, icon, true, collapsed == true, false)
    end

    function hub:addRightGroupbox(tab, name, icon, collapsed)
        if not tab then
            return nil
        end
        return safeCall(tab.AddRightGroupbox, tab, name, icon, true, collapsed == true, false)
    end

    function hub:addDropdown(groupbox, idx, info)
        if not groupbox then
            return nil
        end
        return safeCall(groupbox.AddDropdown, groupbox, idx, info)
    end

    function hub:attachSettingsTab(settingsOpts)
        local merged = {}
        for k, v in pairs(opts) do
            merged[k] = v
        end
        if type(settingsOpts) == "table" then
            for k, v in pairs(settingsOpts) do
                merged[k] = v
            end
        end
        merged.library = self.Library
        merged.themeManager = self.ThemeManager
        merged.saveManager = self.SaveManager
        return UIHub.attachSettingsTab(self.Window, merged)
    end

    function hub:notify(title, text, duration)
        UIHub.notify(self, title, text, duration)
    end

    function hub:destroy()
        pcall(function()
            elevateIdentity()
            self.Library:Unload()
        end)
    end

    return hub
end

return UIHub
