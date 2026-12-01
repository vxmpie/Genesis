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
local LOADER_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/loader.lua"
local LOGO_DIR = "GenesisHub/assets"
local LOGO_PATH = "GenesisHub/assets/genesis_logo.png"
local LOGO_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/assets/genesis_logo.png"
local AUTOSTART_FILE = "GenesisHub/autostart.json"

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

local function ensureDir(path)
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, path)
end

local function resolveGenesisLogo()
    if type(getcustomasset) ~= "function" then
        return "zap"
    end

    ensureDir("GenesisHub")
    ensureDir(LOGO_DIR)

    local hasFile = false
    if type(isfile) == "function" then
        local okExists, exists = pcall(isfile, LOGO_PATH)
        hasFile = okExists and exists == true
    end

    if not hasFile and type(writefile) == "function" then
        local okGet, bytes = pcall(function()
            return game:HttpGet(LOGO_URL)
        end)
        if okGet and type(bytes) == "string" and #bytes > 64 then
            local okWrite = pcall(writefile, LOGO_PATH, bytes)
            if okWrite then
                hasFile = true
            end
        end
    end

    if not hasFile then
        return "zap"
    end

    local okAsset, assetId = pcall(getcustomasset, LOGO_PATH)
    if okAsset and type(assetId) == "string" and #assetId > 0 then
        return assetId
    end
    return "zap"
end

local function readAutoStartMode()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return "Off"
    end
    local okExists, exists = pcall(isfile, AUTOSTART_FILE)
    if not okExists or not exists then
        return "Off"
    end
    local okRead, raw = pcall(readfile, AUTOSTART_FILE)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return "Off"
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        return "Off"
    end
    if decoded.mode == "This Game" or decoded.mode == "All Games" then
        return decoded.mode
    end
    return "Off"
end

local function writeAutoStartMode(mode)
    local cleanMode = (mode == "This Game" or mode == "All Games") and mode or "Off"
    if type(writefile) == "function" then
        ensureDir("GenesisHub")
        local okEnc, encoded = pcall(function()
            return HttpService:JSONEncode({
                mode = cleanMode,
                placeId = game.PlaceId,
            })
        end)
        if okEnc and type(encoded) == "string" then
            pcall(writefile, AUTOSTART_FILE, encoded)
        end
    end

    if cleanMode ~= "Off" and not _G.GenesisTeleportQueued then
        pcall(function()
            local qot = queue_on_teleport
                or (syn and syn.queue_on_teleport)
                or (fluxus and fluxus.queue_on_teleport)
            if type(qot) ~= "function" then
                return
            end
            _G.GenesisTeleportQueued = true
            local code = '_G.GenesisFromTeleport=true;loadstring(game:HttpGet("'
                .. LOADER_URL
                .. '?t="..tostring(os.time())))()'
            qot(code)
        end)
    end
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

local function addGroupbox(tab, side, name, icon, collapsed)
    if not tab then
        return nil
    end
    if type(tab.AddGroupbox) == "function" then
        return safeCall(tab.AddGroupbox, tab, {
            Side = side,
            Name = name,
            IconName = icon,
            Collapsed = collapsed == true,
        })
    end
    local method = side == 2 and tab.AddRightGroupbox or tab.AddLeftGroupbox
    if type(method) == "function" then
        return safeCall(method, tab, name, icon, true, collapsed == true, false)
    end
    return nil
end

local function addTabbox(tab, side, name)
    if not tab then
        return nil
    end
    if type(tab.AddTabbox) == "function" then
        return safeCall(tab.AddTabbox, tab, {
            Side = side,
            Name = name,
        })
    end
    local method = side == "Right" and tab.AddRightTabbox or tab.AddLeftTabbox
    if type(method) == "function" then
        return safeCall(method, tab, name)
    end
    return nil
end

function UIHub.notify(hub, title, text, duration, icon)
    if hub and hub.Library and type(hub.Library.Notify) == "function" then
        local payload = {
            Title = tostring(title or "GENESIS"),
            Description = tostring(text or ""),
            Time = duration or 3,
        }
        if icon ~= nil then
            payload.Icon = icon
        end
        local ok = pcall(function()
            hub.Library:Notify(payload)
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
    local watermarkLabel = opts.watermarkLabel or (window and window._genesisWatermarkLabel)
    local folder = opts.folder or "GenesisHub"
    local subFolder = opts.subFolder

    if not window or type(window.AddTab) ~= "function" then
        return nil
    end

    local settingsTab = safeCall(window.AddTab, window, "Settings", "settings")
    if not settingsTab then
        return nil
    end

    local menuGroup = addGroupbox(settingsTab, 1, "Menu", "sliders", false)
    if menuGroup then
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

        if watermarkLabel then
            safeCall(menuGroup.AddToggle, menuGroup, "UIWatermark", {
                Text = "Watermark HUD",
                Default = opts.watermarkVisible ~= false,
                Callback = function(val)
                    if type(watermarkLabel.SetVisible) == "function" then
                        pcall(watermarkLabel.SetVisible, watermarkLabel, val == true)
                    end
                    if type(opts.onWatermarkToggle) == "function" then
                        pcall(opts.onWatermarkToggle, val == true)
                    end
                end,
            })
        end

        if type(menuGroup.AddDivider) == "function" then
            safeCall(menuGroup.AddDivider, menuGroup)
        end

        local bindLabel = safeCall(menuGroup.AddLabel, menuGroup, "Menu bind")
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

    local serverGroup = addGroupbox(settingsTab, 1, "Server", "server", false)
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
                            Library:Notify({ Title = t, Description = d, Time = sec, Icon = "refresh-cw" })
                        end)
                    end
                end)
            end,
        })
    end

    local autoStartGroup = addGroupbox(settingsTab, 1, "Auto Start", "play", false)
    if autoStartGroup then
        safeCall(autoStartGroup.AddDropdown, autoStartGroup, "GenesisAutoStart", {
            Text = "Auto Start",
            Values = { "Off", "This Game", "All Games" },
            Default = readAutoStartMode(),
            Multi = false,
            Callback = function(val)
                if type(val) == "string" then
                    writeAutoStartMode(val)
                end
            end,
        })
    end

    if SaveManager and Library then
        pcall(function()
            elevateIdentity()
            SaveManager:SetLibrary(Library)
            SaveManager:IgnoreThemeSettings()
            SaveManager:SetIgnoreIndexes({ "MenuKeybind", "UIScale", "UIWatermark", "GenesisAutoStart" })
            SaveManager:SetFolder(folder)
            if subFolder and #subFolder > 0 then
                SaveManager:SetSubFolder(subFolder)
            end
            SaveManager:BuildConfigSection(settingsTab)
        end)
    end

    if ThemeManager and Library then
        local themeGroup = addGroupbox(settingsTab, 2, "Themes", "palette", false)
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

local function makeFallbackHub(fallbackGui, Library)
    return {
        isFallback = true,
        fallbackGui = fallbackGui,
        Library = Library,
        Window = nil,
        addTab = function()
            return nil
        end,
        addSubTab = function()
            return nil
        end,
        addLeftGroupbox = function()
            return nil
        end,
        addRightGroupbox = function()
            return nil
        end,
        addLeftTabbox = function()
            return nil
        end,
        addRightTabbox = function()
            return nil
        end,
        addDependencyBox = function()
            return nil
        end,
        addDropdown = function()
            return nil
        end,
        setWatermark = function()
        end,
        setWatermarkVisible = function()
        end,
        attachSettingsTab = function()
            return nil
        end,
        notify = function(self, title, text, duration, icon)
            UIHub.notify(self, title, text, duration, icon)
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

function UIHub.create(opts)
    opts = opts or {}
    local Library = safeLoadUrl(LIBRARY_URL)
    if type(Library) ~= "table" then
        return makeFallbackHub(buildFallbackGui(opts.title, opts.onUnload), nil)
    end

    applyGenesisGoldScheme(Library)

    local ThemeManager = safeLoadUrl(THEME_MANAGER_URL)
    local SaveManager = safeLoadUrl(SAVE_MANAGER_URL)

    local logoAsset = opts.icon or resolveGenesisLogo()
    local floatingAsset = opts.floatingIcon or logoAsset

    local Window = safeCall(Library.CreateWindow, Library, {
        Title = opts.title or "Genesis Hub",
        Footer = opts.footer or "Genesis Suite",
        Icon = logoAsset,
        CornerRadius = 8,
        Snapping = true,
        NotifySide = "Right",
        DisableSearch = false,
        GlobalSearch = true,
        ShowMobileButtons = false,
        ShowCustomCursor = false,
        ToggleKeybind = opts.toggleKeybind or Enum.KeyCode.RightShift,
        Center = true,
        AutoShow = true,
        Resizable = true,
        Animations = {
            ToggleWindow = true,
            TabSwitch = true,
            Groupbox = true,
            Dropdown = true,
            KeyPicker = true,
        },
        TabButtonsStyle = {
            Gap = 4,
            Padding = 4,
            CornerRadius = 6,
            Indicator = true,
            IndicatorWidth = 3,
            IndicatorHeight = 20,
        },
    })

    if not Window then
        return makeFallbackHub(buildFallbackGui(opts.title, opts.onUnload), Library)
    end

    local floatingToggle = nil
    if type(Library.AddDraggableImageButton) == "function" then
        floatingToggle = safeCall(Library.AddDraggableImageButton, Library, {
            Icon = floatingAsset,
            IconSize = 26,
            ExcludeScaling = true,
            Callback = function()
                if type(Library.Toggle) == "function" then
                    Library:Toggle()
                end
            end,
        })
    end

    local watermarkLabel = nil
    if type(Library.AddDraggableLabel) == "function" then
        watermarkLabel = safeCall(Library.AddDraggableLabel, Library, {
            Text = opts.watermark or (opts.title or "Genesis Hub"),
            Icon = opts.watermarkIcon or "zap",
            IconPosition = "left",
        })
        if watermarkLabel then
            if watermarkLabel.Label and floatingToggle then
                pcall(function()
                    watermarkLabel.Label.Position = UDim2.fromOffset(52, 6)
                end)
            end
            if type(watermarkLabel.SetVisible) == "function" then
                pcall(watermarkLabel.SetVisible, watermarkLabel, opts.watermarkVisible ~= false)
            end
        end
    end

    Window._genesisLibrary = Library
    Window._genesisThemeManager = ThemeManager
    Window._genesisSaveManager = SaveManager
    Window._genesisWatermarkLabel = watermarkLabel

    local hub = {
        isFallback = false,
        Library = Library,
        ThemeManager = ThemeManager,
        SaveManager = SaveManager,
        Window = Window,
        Options = Library.Options,
        Toggles = Library.Toggles,
        floatingToggle = floatingToggle,
        watermarkLabel = watermarkLabel,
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
        return addGroupbox(tab, 1, name, icon, collapsed)
    end

    function hub:addRightGroupbox(tab, name, icon, collapsed)
        return addGroupbox(tab, 2, name, icon, collapsed)
    end

    function hub:addLeftTabbox(tab, name)
        return addTabbox(tab, "Left", name)
    end

    function hub:addRightTabbox(tab, name)
        return addTabbox(tab, "Right", name)
    end

    function hub:addDependencyBox(groupbox)
        if not groupbox or type(groupbox.AddDependencyBox) ~= "function" then
            return nil
        end
        return safeCall(groupbox.AddDependencyBox, groupbox)
    end

    function hub:addDropdown(groupbox, idx, info)
        if not groupbox then
            return nil
        end
        return safeCall(groupbox.AddDropdown, groupbox, idx, info)
    end

    function hub:setWatermark(text)
        if self.watermarkLabel and type(self.watermarkLabel.SetText) == "function" then
            pcall(self.watermarkLabel.SetText, self.watermarkLabel, tostring(text or ""))
        end
    end

    function hub:setWatermarkVisible(visible)
        if self.watermarkLabel and type(self.watermarkLabel.SetVisible) == "function" then
            pcall(self.watermarkLabel.SetVisible, self.watermarkLabel, visible == true)
        end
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
        merged.watermarkLabel = self.watermarkLabel
        return UIHub.attachSettingsTab(self.Window, merged)
    end

    function hub:notify(title, text, duration, icon)
        UIHub.notify(self, title, text, duration, icon)
    end

    function hub:destroy()
        if self.watermarkLabel and type(self.watermarkLabel.Destroy) == "function" then
            pcall(self.watermarkLabel.Destroy, self.watermarkLabel)
        end
        if self.floatingToggle then
            pcall(function()
                if type(self.floatingToggle.Destroy) == "function" then
                    self.floatingToggle:Destroy()
                elseif self.floatingToggle.Button then
                    self.floatingToggle.Button:Destroy()
                end
            end)
        end
        pcall(function()
            elevateIdentity()
            self.Library:Unload()
        end)
    end

    return hub
end

return UIHub
