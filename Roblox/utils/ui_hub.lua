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
local LOGO_PATH = "GenesisHub/assets/genesis_logo_v2.png"
local LOGO_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/assets/genesis_logo.png?v=2"
local AUTOSTART_FILE = "GenesisHub/autostart.json"

local GENESIS_GOLD_HEX = {
    FontColor = "f3f3f5",
    MainColor = "17171b",
    AccentColor = "e5a00d",
    BackgroundColor = "0d0d0f",
    OutlineColor = "2c2820",
    BackgroundImage = "",
}

local GENESIS_THEMES = {
    {
        name = "Genesis Gold",
        idx = 0,
        hex = GENESIS_GOLD_HEX,
    },
    {
        name = "Obsidian Cyan",
        idx = 1,
        hex = {
            FontColor = "f1f5f9",
            MainColor = "121922",
            AccentColor = "06b6d4",
            BackgroundColor = "0a0e14",
            OutlineColor = "1e2d3d",
            BackgroundImage = "",
        },
    },
    {
        name = "Emerald Noir",
        idx = 2,
        hex = {
            FontColor = "ecfdf5",
            MainColor = "111c18",
            AccentColor = "10b981",
            BackgroundColor = "090f0d",
            OutlineColor = "1e322b",
            BackgroundImage = "",
        },
    },
    {
        name = "Crimson Carbon",
        idx = 3,
        hex = {
            FontColor = "fff1f2",
            MainColor = "1b1215",
            AccentColor = "f43f5e",
            BackgroundColor = "100a0c",
            OutlineColor = "331d23",
            BackgroundImage = "",
        },
    },
}

local ICON_SEMANTIC_COLORS = {
    check = "4ADE80",
    sparkles = "4ADE80",
    coins = "F5B82E",
    download = "F5B82E",
    ["refresh-cw"] = "F5B82E",
    zap = "F5B82E",
    ["shopping-bag"] = "F5B82E",
    ["alert-triangle"] = "F87171",
    ["shield-alert"] = "F87171",
    ["trash-2"] = "F87171",
    ban = "F87171",
    cpu = "C084FC",
    bell = "C084FC",
    radio = "C084FC",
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

local function getThreadIdentity()
    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
    if type(getter) == "function" then
        local ok, id = pcall(getter)
        if ok and type(id) == "number" then
            return id
        end
    end
    return nil
end

local function setThreadIdentity(level)
    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
    if type(setter) ~= "function" then
        return false
    end
    local ok = pcall(setter, level)
    return ok == true
end

local function elevateIdentity()
    local cur = getThreadIdentity()
    if cur and cur >= 8 then
        return cur
    end
    for _, target in ipairs({ 8, 7, 4 }) do
        if setThreadIdentity(target) then
            return target
        end
    end
    return cur
end

UIHub.ensureIdentity = elevateIdentity

local function safeCall(fn, ...)
    elevateIdentity()
    local results = table.pack(pcall(fn, ...))
    if not results[1] then
        return nil, results[2]
    end
    return table.unpack(results, 2, results.n)
end

local function ensureDir(path)
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, path)
end

local function safeLoadUrl(url, cacheKey)
    local cachePath = (type(cacheKey) == "string" and #cacheKey > 0) and ("GenesisHub/cache/" .. cacheKey .. ".lua") or nil
    local lastErr = nil

    for attempt = 1, 3 do
        local reqUrl = url
        if attempt > 1 then
            local sep = string.find(url, "?", 1, true) and "&" or "?"
            reqUrl = url .. sep .. "t=" .. tostring(os.time()) .. "_" .. tostring(attempt)
        end
        local ok, body = pcall(function()
            return game:HttpGet(reqUrl)
        end)
        if ok and type(body) == "string" and #body > 64 then
            local fn, loadErr = loadstring(body)
            if type(fn) == "function" then
                if cachePath and type(writefile) == "function" then
                    ensureDir("GenesisHub")
                    ensureDir("GenesisHub/cache")
                    pcall(writefile, cachePath, body)
                end
                return safeCall(fn)
            end
            lastErr = loadErr
        else
            lastErr = body
        end
        if attempt < 3 then
            task.wait(attempt == 1 and 0.4 or 0.9)
        end
    end

    if cachePath and type(isfile) == "function" and type(readfile) == "function" then
        local okExists, exists = pcall(isfile, cachePath)
        if okExists and exists == true then
            local okRead, cachedBody = pcall(readfile, cachePath)
            if okRead and type(cachedBody) == "string" and #cachedBody > 64 then
                local fn, loadErr = loadstring(cachedBody)
                if type(fn) == "function" then
                    return safeCall(fn)
                end
                lastErr = loadErr
            end
        end
    end

    return nil, lastErr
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

local function applyMainFrameRim(Library)
    if type(Library) ~= "table" or not Library.ScreenGui then
        return
    end
    local mainFrame = Library.ScreenGui:FindFirstChild("Main")
    if not mainFrame or not mainFrame:IsA("GuiObject") then
        return
    end

    pcall(function()
        local rim = mainFrame:FindFirstChild("GenesisGoldRim")
        if not rim then
            for _, child in ipairs(mainFrame:GetChildren()) do
                if child:IsA("UIStroke") and child.Name ~= "GenesisShadowStroke" then
                    rim = child
                    break
                end
            end
        end
        if not rim then
            rim = Instance.new("UIStroke")
            rim.Name = "GenesisGoldRim"
            rim.Parent = mainFrame
        end
        rim.Thickness = 2
        rim.Color = Color3.new(1, 1, 1)
        rim.Transparency = 0
        rim.ApplyStrokeMode = Enum.ApplyStrokeMode.Border

        local grad = rim:FindFirstChild("GenesisGoldGradient")
        if not grad then
            grad = Instance.new("UIGradient")
            grad.Name = "GenesisGoldGradient"
            grad.Parent = rim
        end
        grad.Rotation = 35
        grad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromHex("F5B82E")),
            ColorSequenceKeypoint.new(0.5, Color3.fromHex("B3770E")),
            ColorSequenceKeypoint.new(1, Color3.fromHex("F5B82E")),
        })

        local shadow = mainFrame:FindFirstChild("GenesisShadowStroke")
        if shadow then
            shadow:Destroy()
        end
    end)
end

local function styleFloatingToggle(floatingToggle)
    if not floatingToggle then
        return
    end
    local target = nil
    if typeof(floatingToggle) == "Instance" and floatingToggle:IsA("GuiObject") then
        target = floatingToggle
    elseif type(floatingToggle) == "table" then
        target = floatingToggle.Button or floatingToggle.Holder or floatingToggle.Frame
    end
    if not target or not target:IsA("GuiObject") then
        return
    end
    pcall(function()
        local corner = target:FindFirstChildOfClass("UICorner")
        if not corner then
            corner = Instance.new("UICorner")
            corner.Parent = target
        end
        corner.CornerRadius = UDim.new(0, 8)

        local stroke = target:FindFirstChild("GenesisFloatStroke") or target:FindFirstChildOfClass("UIStroke")
        if not stroke then
            stroke = Instance.new("UIStroke")
            stroke.Name = "GenesisFloatStroke"
            stroke.Parent = target
        end
        stroke.Thickness = 1.8
        stroke.Color = Color3.fromHex("E5A00D")
        stroke.Transparency = 0
        stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    end)
end

local function styleGroupbox(groupbox)
    if type(groupbox) ~= "table" then
        return
    end
    local holder = groupbox.Holder or groupbox.BoxHolder
    if not holder or typeof(holder) ~= "Instance" or not holder:IsA("GuiObject") then
        return
    end
    pcall(function()
        local outline = holder:FindFirstChild("OutlineStroke") or holder:FindFirstChildOfClass("UIStroke")
        if outline and outline:IsA("UIStroke") then
            outline.Thickness = 1
            outline.Color = Color3.fromHex("2B2720")
        end

        local top = holder:FindFirstChild("GroupboxTop") or holder:FindFirstChild("Top") or holder:FindFirstChild("Header")
        if top and top:IsA("GuiObject") then
            top.BackgroundColor3 = Color3.fromHex("1D1C22")
            top.BackgroundTransparency = 0
            if not top:FindFirstChild("GenesisAccentBar") then
                local bar = Instance.new("Frame")
                bar.Name = "GenesisAccentBar"
                bar.Size = UDim2.fromOffset(3, 16)
                bar.BackgroundColor3 = Color3.fromHex("E5A00D")
                bar.BorderSizePixel = 0
                if top:FindFirstChildOfClass("UIListLayout") then
                    bar.LayoutOrder = -100
                else
                    bar.AnchorPoint = Vector2.new(0, 0.5)
                    bar.Position = UDim2.new(0, 4, 0.5, 0)
                end
                local corner = Instance.new("UICorner")
                corner.CornerRadius = UDim.new(0, 2)
                corner.Parent = bar
                bar.Parent = top
            end
        end
    end)
end

local function applyComboWickStyling(Library, Window, floatingToggle)
    applyMainFrameRim(Library)
    styleFloatingToggle(floatingToggle)
end

local function maskPlayerStrings(str)
    if type(str) ~= "string" then
        return str
    end
    local lp = Players.LocalPlayer
    if not lp then
        return str
    end
    local out = str
    if lp.Name and #lp.Name > 0 then
        out = string.gsub(out, lp.Name, "Player")
    end
    if lp.DisplayName and #lp.DisplayName > 0 and lp.DisplayName ~= lp.Name then
        out = string.gsub(out, lp.DisplayName, "Player")
    end
    return out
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

local function hopLowPlayerServer(notifyFn)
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
        local bestId = nil
        local bestCount = math.huge
        for _, srv in ipairs(result.data) do
            if type(srv) == "table" and srv.id and srv.id ~= game.JobId then
                local playing = tonumber(srv.playing) or 0
                local maxPlayers = tonumber(srv.maxPlayers) or 0
                if playing < maxPlayers and playing < bestCount then
                    bestCount = playing
                    bestId = srv.id
                end
            end
        end

        if bestId then
            if notifyFn then
                notifyFn("GENESIS", string.format("Hopping to low-pop server (%d players)...", bestCount), 3)
            end
            pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, bestId, lp)
            end)
            return
        end
    end

    if notifyFn then
        notifyFn("GENESIS", "No low-player server found, attempting standard teleport", 3)
    end
    pcall(function()
        TeleportService:Teleport(game.PlaceId, lp)
    end)
end

local function addGroupbox(tab, side, name, icon, collapsed, disableCollapsing)
    if not tab then
        return nil
    end
    local box = nil
    if type(tab.AddGroupbox) == "function" then
        box = safeCall(tab.AddGroupbox, tab, {
            Side = side,
            Name = name,
            IconName = icon,
            Collapsed = collapsed == true,
            DisableCollapsing = disableCollapsing == true,
        })
    else
        local method = side == 2 and tab.AddRightGroupbox or tab.AddLeftGroupbox
        if type(method) == "function" then
            box = safeCall(method, tab, name, icon, disableCollapsing ~= true, collapsed == true, false)
        end
    end
    if box then
        styleGroupbox(box)
    end
    return box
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

local function resolveIconColor(icon)
    if type(icon) ~= "string" then
        return nil
    end
    local hex = ICON_SEMANTIC_COLORS[icon]
    if not hex then
        return nil
    end
    local ok, col = pcall(Color3.fromHex, hex)
    return ok and col or nil
end

function UIHub.notify(hub, title, text, duration, icon)
    if hub and hub.Library and type(hub.Library.Notify) == "function" then
        local payload = {
            Title = tostring(title or "GENESIS"),
            Description = tostring(text or ""),
            Time = duration or 3,
            Closable = true,
        }
        if icon ~= nil then
            payload.BigIcon = icon
            payload.Icon = icon
            local col = resolveIconColor(icon)
            if col then
                payload.IconColor = col
            end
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

function UIHub.createLoading(hubOrLibrary, opts)
    local lib = nil
    local cfg = opts
    if type(hubOrLibrary) == "table" then
        if type(hubOrLibrary.Library) == "table" then
            lib = hubOrLibrary.Library
        elseif type(hubOrLibrary.CreateLoading) == "function" then
            lib = hubOrLibrary
        elseif cfg == nil then
            cfg = hubOrLibrary
        end
    end
    cfg = type(cfg) == "table" and cfg or {}

    local noop = {
        setStep = function()
        end,
        finish = function()
        end,
    }
    if not lib or type(lib.CreateLoading) ~= "function" then
        return noop
    end

    local okCreate, loader = pcall(function()
        elevateIdentity()
        return lib:CreateLoading({
            Title = tostring(cfg.Title or cfg.title or "GENESIS HUB"),
            Icon = cfg.Icon or cfg.icon or "zap",
            TotalSteps = tonumber(cfg.TotalSteps or cfg.totalSteps) or 4,
            AutoResizeHeight = true,
            AlwaysOnTop = true,
        })
    end)
    if not okCreate or type(loader) ~= "table" then
        return noop
    end

    local finished = false
    local wrapper
    wrapper = {
        raw = loader,
        setStep = function(_, stepNum, message)
            if finished then
                return
            end
            pcall(function()
                if type(loader.SetStep) == "function" then
                    loader:SetStep(stepNum, tostring(message or ""))
                elseif type(loader.UpdateStep) == "function" then
                    loader:UpdateStep(stepNum, tostring(message or ""))
                elseif type(loader.NextStep) == "function" then
                    loader:NextStep(tostring(message or ""))
                end
            end)
        end,
        finish = function()
            if finished then
                return
            end
            finished = true
            if type(hubOrLibrary) == "table" and hubOrLibrary._activeSplash == wrapper then
                hubOrLibrary._activeSplash = nil
            end
            pcall(function()
                if type(loader.Finish) == "function" then
                    loader:Finish()
                elseif type(loader.Close) == "function" then
                    loader:Close()
                elseif type(loader.Destroy) == "function" then
                    loader:Destroy()
                end
            end)
        end,
    }
    if type(hubOrLibrary) == "table" and hubOrLibrary.Library then
        hubOrLibrary._activeSplash = wrapper
    end
    return wrapper
end

function UIHub.addPairedButtons(container, primarySpec, secondarySpec)
    if not container or type(container.AddButton) ~= "function" then
        return nil, nil
    end
    local t1 = type(primarySpec) == "table" and tostring(primarySpec.Text or "") or ""
    local t2 = type(secondarySpec) == "table" and tostring(secondarySpec.Text or "") or ""
    local primaryBtn = safeCall(container.AddButton, container, primarySpec)
    local secondaryBtn = nil
    if #t1 <= 11 and #t2 <= 11 and primaryBtn and type(primaryBtn.AddButton) == "function" then
        secondaryBtn = safeCall(primaryBtn.AddButton, primaryBtn, secondarySpec)
    end
    if not secondaryBtn then
        secondaryBtn = safeCall(container.AddButton, container, secondarySpec)
    end
    return primaryBtn, secondaryBtn
end

local function invokeBeforeTeleport(fn)
    if type(fn) == "function" then
        pcall(fn)
    end
end

local activeConfirmModal = nil

local function closeActiveConfirmModal()
    if activeConfirmModal then
        pcall(function()
            activeConfirmModal:Destroy()
        end)
        activeConfirmModal = nil
    end
end

local function showWindowConfirmDialog(window, id, title, description, onConfirm, icon)
    closeActiveConfirmModal()
    local Library = window and window._genesisLibrary
    local scheme = (type(Library) == "table" and type(Library.Scheme) == "table") and Library.Scheme or nil
    local bgColor = (scheme and scheme.MainColor) or Color3.fromHex(GENESIS_GOLD_HEX.MainColor)
    local outlineColor = (scheme and scheme.OutlineColor) or Color3.fromHex(GENESIS_GOLD_HEX.OutlineColor)
    local fontColor = (scheme and scheme.FontColor) or Color3.fromHex(GENESIS_GOLD_HEX.FontColor)
    local accentColor = (scheme and scheme.AccentColor) or Color3.fromHex(GENESIS_GOLD_HEX.AccentColor)

    local parentGui = CoreGui
    if type(gethui) == "function" then
        local okHui, hui = pcall(gethui)
        if okHui and hui then
            parentGui = hui
        end
    end

    local okModal = pcall(function()
        elevateIdentity()
        local modalGui = Instance.new("ScreenGui")
        modalGui.Name = "GenesisConfirmModal_" .. tostring(id or "Confirm")
        modalGui.DisplayOrder = 999
        modalGui.IgnoreGuiInset = true
        modalGui.ResetOnSpawn = false
        modalGui.Parent = parentGui
        activeConfirmModal = modalGui

        local backdrop = Instance.new("TextButton")
        backdrop.Name = "Backdrop"
        backdrop.Size = UDim2.fromScale(1, 1)
        backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
        backdrop.BackgroundTransparency = 0.45
        backdrop.Text = ""
        backdrop.AutoButtonColor = false
        backdrop.Parent = modalGui

        local card = Instance.new("Frame")
        card.Name = "Card"
        card.Size = UDim2.fromOffset(320, 148)
        card.Position = UDim2.fromScale(0.5, 0.5)
        card.AnchorPoint = Vector2.new(0.5, 0.5)
        card.BackgroundColor3 = bgColor
        card.BorderSizePixel = 0
        card.Parent = modalGui

        local cardCorner = Instance.new("UICorner")
        cardCorner.CornerRadius = UDim.new(0, 10)
        cardCorner.Parent = card

        local cardStroke = Instance.new("UIStroke")
        cardStroke.Color = accentColor
        cardStroke.Thickness = 1.5
        cardStroke.Parent = card

        local titleLbl = Instance.new("TextLabel")
        titleLbl.Size = UDim2.new(1, -28, 0, 26)
        titleLbl.Position = UDim2.fromOffset(14, 12)
        titleLbl.BackgroundTransparency = 1
        titleLbl.Font = Enum.Font.GothamBold
        titleLbl.TextSize = 15
        titleLbl.TextColor3 = fontColor
        titleLbl.TextXAlignment = Enum.TextXAlignment.Left
        titleLbl.Text = tostring(title or "Confirm Action")
        titleLbl.Parent = card

        local descLbl = Instance.new("TextLabel")
        descLbl.Size = UDim2.new(1, -28, 0, 46)
        descLbl.Position = UDim2.fromOffset(14, 42)
        descLbl.BackgroundTransparency = 1
        descLbl.Font = Enum.Font.Gotham
        descLbl.TextSize = 13
        descLbl.TextColor3 = Color3.fromHex("D1D5DB")
        descLbl.TextXAlignment = Enum.TextXAlignment.Left
        descLbl.TextYAlignment = Enum.TextYAlignment.Top
        descLbl.TextWrapped = true
        descLbl.Text = tostring(description or "Are you sure?")
        descLbl.Parent = card

        local cancelBtn = Instance.new("TextButton")
        cancelBtn.Size = UDim2.new(0.5, -20, 0, 34)
        cancelBtn.Position = UDim2.new(0, 14, 1, -46)
        cancelBtn.BackgroundColor3 = outlineColor
        cancelBtn.Font = Enum.Font.GothamBold
        cancelBtn.TextSize = 13
        cancelBtn.TextColor3 = fontColor
        cancelBtn.Text = "Cancel"
        cancelBtn.Parent = card
        local cCorner = Instance.new("UICorner")
        cCorner.CornerRadius = UDim.new(0, 7)
        cCorner.Parent = cancelBtn

        local confirmBtn = Instance.new("TextButton")
        confirmBtn.Size = UDim2.new(0.5, -20, 0, 34)
        confirmBtn.Position = UDim2.new(0.5, 6, 1, -46)
        confirmBtn.BackgroundColor3 = Color3.fromHex("DC2626")
        confirmBtn.Font = Enum.Font.GothamBold
        confirmBtn.TextSize = 13
        confirmBtn.TextColor3 = Color3.new(1, 1, 1)
        confirmBtn.Text = "Confirm"
        confirmBtn.Parent = card
        local okCorner = Instance.new("UICorner")
        okCorner.CornerRadius = UDim.new(0, 7)
        okCorner.Parent = confirmBtn

        backdrop.MouseButton1Click:Connect(function()
            closeActiveConfirmModal()
        end)
        cancelBtn.MouseButton1Click:Connect(function()
            closeActiveConfirmModal()
        end)
        confirmBtn.MouseButton1Click:Connect(function()
            closeActiveConfirmModal()
            if type(onConfirm) == "function" then
                onConfirm()
            end
        end)
    end)

    if okModal then
        return true
    end
    closeActiveConfirmModal()
    if type(onConfirm) == "function" then
        onConfirm()
    end
    return false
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

    local settingsTab = nil
    if type(opts.description) == "string" and #opts.description > 0 then
        settingsTab = safeCall(window.AddTab, window, {
            Name = "Settings",
            Icon = "settings",
            Description = opts.description,
        })
    end
    if not settingsTab then
        settingsTab = safeCall(window.AddTab, window, "Settings", "settings")
    end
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
                showWindowConfirmDialog(
                    window,
                    "GenesisUnloadConfirm",
                    "Unload Genesis Hub",
                    "Stop all active loops and close the Genesis Hub UI?",
                    function()
                        if type(opts.onUnload) == "function" then
                            opts.onUnload()
                        elseif type(_G.GenesisUnload) == "function" then
                            _G.GenesisUnload()
                        end
                    end,
                    "alert-triangle"
                )
            end,
        })
        settingsTab._menuGroup = menuGroup
    end

    local serverGroup = addGroupbox(settingsTab, 1, "Server", "server", false)
    if serverGroup then
        safeCall(serverGroup.AddButton, serverGroup, {
            Text = "Rejoin",
            Func = function()
                invokeBeforeTeleport(opts.onBeforeTeleport)
                rejoinServer()
            end,
        })
        safeCall(serverGroup.AddButton, serverGroup, {
            Text = "Server Hop",
            Func = function()
                invokeBeforeTeleport(opts.onBeforeTeleport)
                hopServer(function(t, d, sec)
                    if Library and type(Library.Notify) == "function" then
                        pcall(function()
                            Library:Notify({ Title = t, Description = d, Time = sec, BigIcon = "refresh-cw", Icon = "refresh-cw", Closable = true })
                        end)
                    end
                end)
            end,
        })
        safeCall(serverGroup.AddButton, serverGroup, {
            Text = "Low-Player Server Hop",
            Func = function()
                invokeBeforeTeleport(opts.onBeforeTeleport)
                hopLowPlayerServer(function(t, d, sec)
                    if Library and type(Library.Notify) == "function" then
                        pcall(function()
                            Library:Notify({ Title = t, Description = d, Time = sec, BigIcon = "users", Icon = "users", Closable = true })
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
            SaveManager:SetIgnoreIndexes({ "MenuKeybind", "UIScale", "GenesisAutoStart" })
            SaveManager:SetFolder(folder)
            if subFolder and #subFolder > 0 then
                SaveManager:SetSubFolder(subFolder)
            end
            SaveManager:BuildConfigSection(settingsTab)
        end)
    end

    if ThemeManager and Library then
        local rightTabbox = addTabbox(settingsTab, "Right", "Themes")
        settingsTab._rightTabbox = rightTabbox
        local themeGroup = (rightTabbox and rightTabbox:AddTab("Themes")) or addGroupbox(settingsTab, 2, "Themes", "palette", false)
        pcall(function()
            elevateIdentity()
            ThemeManager:SetLibrary(Library)
            ThemeManager:SetFolder(folder)
            if type(ThemeManager.BuiltInThemes) == "table" then
                for _, themeDef in ipairs(GENESIS_THEMES) do
                    ThemeManager.BuiltInThemes[themeDef.name] = { themeDef.idx, themeDef.hex }
                end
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
            if type(ThemeManager.UpdateTheme) == "function" and not ThemeManager._genesisRimHooked then
                ThemeManager._genesisRimHooked = true
                local origUpdate = ThemeManager.UpdateTheme
                ThemeManager.UpdateTheme = function(self, ...)
                    local res = table.pack(origUpdate(self, ...))
                    applyMainFrameRim(Library)
                    return table.unpack(res, 1, res.n)
                end
            end
            if type(ThemeManager.ApplyTheme) == "function" and not ThemeManager._genesisApplyHooked then
                ThemeManager._genesisApplyHooked = true
                local origApply = ThemeManager.ApplyTheme
                ThemeManager.ApplyTheme = function(self, ...)
                    local res = table.pack(origApply(self, ...))
                    applyMainFrameRim(Library)
                    return table.unpack(res, 1, res.n)
                end
            end
            pcall(function()
                ThemeManager:LoadDefault()
            end)
            applyMainFrameRim(Library)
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
        attachSettingsTab = function()
            return nil
        end,
        selectTab = function()
            return false
        end,
        setPrivacyMode = function()
        end,
        setPanicHidden = function()
        end,
        ensureIdentity = function()
            return elevateIdentity()
        end,
        createLoading = function()
            return {
                setStep = function()
                end,
                finish = function()
                end,
            }
        end,
        addDraggablePill = function()
            return nil
        end,
        setTabBanner = function()
            return false
        end,
        showConfirmDialog = function(_, _, _, _, onConfirm)
            if type(onConfirm) == "function" then
                onConfirm()
            end
            return false
        end,
        setKeybindMenuVisible = function()
            return false
        end,
        addPairedButtons = function()
            return nil, nil
        end,
        isVisible = function(self)
            return self.fallbackGui ~= nil and self.fallbackGui.Parent ~= nil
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
    local Library = safeLoadUrl(LIBRARY_URL, "obsidian_library")
    if type(Library) ~= "table" then
        return makeFallbackHub(buildFallbackGui(opts.title, opts.onUnload), nil)
    end

    applyGenesisGoldScheme(Library)

    local ThemeManager = safeLoadUrl(THEME_MANAGER_URL, "obsidian_theme")
    local SaveManager = safeLoadUrl(SAVE_MANAGER_URL, "obsidian_save")

    local logoAsset = opts.icon or resolveGenesisLogo()
    local floatingAsset = opts.floatingIcon or logoAsset

    local Window = safeCall(Library.CreateWindow, Library, {
        Title = opts.title or "Genesis Hub",
        Footer = opts.footer or "Genesis Suite",
        Icon = logoAsset,
        Font = Enum.Font.Gotham,
        CornerRadius = 10,
        EnableSidebarResize = true,
        TabSwipeFrom = "auto",
        TabTransitionTime = 0.20,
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
            Padding = 5,
            CornerRadius = 7,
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
            IconSize = 34,
            ExcludeScaling = true,
            Callback = function()
                if type(Library.Toggle) == "function" then
                    Library:Toggle()
                end
            end,
        })
    end

    Window._genesisLibrary = Library
    Window._genesisThemeManager = ThemeManager
    Window._genesisSaveManager = SaveManager

    applyComboWickStyling(Library, Window, floatingToggle)

    local origTitle = opts.title or "Genesis Hub"
    local origFooter = opts.footer or "Genesis Suite"

    local hub = {
        isFallback = false,
        Library = Library,
        ThemeManager = ThemeManager,
        SaveManager = SaveManager,
        Window = Window,
        Options = Library.Options,
        Toggles = Library.Toggles,
        floatingToggle = floatingToggle,
        _floats = {},
        mainFrame = Library.ScreenGui and Library.ScreenGui:FindFirstChild("Main") or nil,
        privacyMode = false,
        panicHidden = false,
    }

    function hub:ensureIdentity()
        return elevateIdentity()
    end

    function hub:createLoading(loadOpts)
        return UIHub.createLoading(self, loadOpts)
    end

    function hub:addTab(name, icon, description)
        if type(description) == "string" and #description > 0 then
            local tab = safeCall(self.Window.AddTab, self.Window, {
                Name = name,
                Icon = icon,
                Description = description,
            })
            if tab then
                return tab
            end
        end
        return safeCall(self.Window.AddTab, self.Window, name, icon)
    end

    function hub:addDraggablePill(text, icon)
        if not self.Library or type(self.Library.AddDraggableLabel) ~= "function" then
            return nil
        end
        local raw = safeCall(self.Library.AddDraggableLabel, self.Library, {
            Text = tostring(text or "GENESIS"),
            Icon = icon or "activity",
        })
        if not raw then
            return nil
        end
        local pill = {
            raw = raw,
        }
        function pill:setText(nextText)
            pcall(function()
                if type(raw.SetText) == "function" then
                    raw:SetText(tostring(nextText or ""))
                elseif raw.Label and typeof(raw.Label) == "Instance" and raw.Label:IsA("TextLabel") then
                    raw.Label.Text = tostring(nextText or "")
                elseif raw.TextLabel and typeof(raw.TextLabel) == "Instance" and raw.TextLabel:IsA("TextLabel") then
                    raw.TextLabel.Text = tostring(nextText or "")
                end
            end)
        end
        function pill:setVisible(vis)
            pcall(function()
                local want = vis == true
                if type(raw.SetVisible) == "function" then
                    raw:SetVisible(want)
                elseif typeof(raw) == "Instance" and raw:IsA("GuiObject") then
                    raw.Visible = want
                elseif type(raw) == "table" then
                    local frame = raw.Holder or raw.Frame or raw.Button or raw.Label
                    if frame and typeof(frame) == "Instance" and frame:IsA("GuiObject") then
                        frame.Visible = want
                    end
                end
            end)
        end
        function pill:destroy()
            pcall(function()
                if type(raw.Destroy) == "function" then
                    raw:Destroy()
                elseif typeof(raw) == "Instance" then
                    raw:Destroy()
                elseif type(raw) == "table" then
                    local frame = raw.Holder or raw.Frame or raw.Button
                    if frame and typeof(frame) == "Instance" then
                        frame:Destroy()
                    end
                end
            end)
        end
        table.insert(self._floats, pill)
        return pill
    end

    function hub:setTabBanner(tab, visible, title, text)
        if not tab or type(tab.UpdateWarningBox) ~= "function" then
            return false
        end
        local ok = pcall(function()
            elevateIdentity()
            tab:UpdateWarningBox({
                Visible = visible == true,
                Title = tostring(title or ""),
                Text = tostring(text or ""),
                IsNormal = true,
            })
        end)
        return ok
    end

    function hub:showConfirmDialog(id, title, description, onConfirm, icon)
        return showWindowConfirmDialog(self.Window, id, title, description, onConfirm, icon)
    end

    function hub:setKeybindMenuVisible(visible)
        if not self.Library then
            return false
        end
        local ok = pcall(function()
            self.Library.ShowToggleFrameInKeybinds = true
            if self.Library.KeybindFrame then
                self.Library.KeybindFrame.Visible = visible == true
            end
        end)
        return ok
    end

    function hub:addPairedButtons(container, primarySpec, secondarySpec)
        return UIHub.addPairedButtons(container, primarySpec, secondarySpec)
    end

    function hub:addSubTab(tab, name, icon)
        if not tab or type(tab.AddSubTab) ~= "function" then
            return nil
        end
        return safeCall(tab.AddSubTab, tab, name, icon)
    end

    function hub:addLeftGroupbox(tab, name, icon, collapsed, disableCollapsing)
        return addGroupbox(tab, 1, name, icon, collapsed, disableCollapsing)
    end

    function hub:addRightGroupbox(tab, name, icon, collapsed, disableCollapsing)
        return addGroupbox(tab, 2, name, icon, collapsed, disableCollapsing)
    end

    function hub:selectTab(tab)
        if not tab then
            return false
        end
        local ok = pcall(function()
            elevateIdentity()
            if type(tab.Show) == "function" then
                tab:Show()
                return
            end
            if type(tab.ShowTab) == "function" then
                tab:ShowTab()
                return
            end
            if type(self.Window.SelectTab) == "function" then
                self.Window:SelectTab(tab)
                return
            end
            if type(self.Window.ShowTab) == "function" then
                self.Window:ShowTab(tab)
                return
            end
            local btn = tab.Button or tab.TabButton
            if btn and type(firesignal) == "function" then
                if btn.MouseButton1Click then
                    firesignal(btn.MouseButton1Click)
                elseif btn.Activated then
                    firesignal(btn.Activated)
                end
            end
        end)
        return ok
    end

    function hub:setPrivacyMode(enabled)
        self.privacyMode = enabled == true
        pcall(function()
            local nextTitle = self.privacyMode and maskPlayerStrings(origTitle) or origTitle
            local nextFooter = self.privacyMode and maskPlayerStrings(origFooter) or origFooter
            if type(self.Window.SetTitle) == "function" then
                self.Window:SetTitle(nextTitle)
            end
            if type(self.Window.SetFooter) == "function" then
                self.Window:SetFooter(nextFooter)
            end
        end)
    end

    function hub:setPanicHidden(hidden)
        self.panicHidden = hidden == true
        pcall(function()
            local screenGui = self.Library and self.Library.ScreenGui
            if not screenGui then
                return
            end
            local mainFrame = screenGui:FindFirstChild("Main")
            if mainFrame and mainFrame:IsA("GuiObject") then
                mainFrame.Visible = not self.panicHidden
            end
            local floats = screenGui:FindFirstChild("Floats")
            if floats and floats:IsA("GuiObject") then
                floats.Visible = not self.panicHidden
            end
            if self.floatingToggle then
                local btn = (typeof(self.floatingToggle) == "Instance" and self.floatingToggle)
                    or (type(self.floatingToggle) == "table" and (self.floatingToggle.Button or self.floatingToggle.Holder))
                if btn and typeof(btn) == "Instance" and btn:IsA("GuiObject") then
                    btn.Visible = not self.panicHidden
                end
            end
        end)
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

    function hub:notify(title, text, duration, icon)
        UIHub.notify(self, title, text, duration, icon)
    end

    function hub:isVisible()
        if self.Library == nil or self.Library.Unloaded or self.panicHidden then
            return false
        end
        if self.Library.Toggled == false then
            return false
        end
        local mf = self.mainFrame
        if (not mf or not mf.Parent) and self.Library.ScreenGui then
            mf = self.Library.ScreenGui:FindFirstChild("Main")
            self.mainFrame = mf
        end
        if mf and mf:IsA("GuiObject") and mf.Visible == false then
            return false
        end
        return true
    end

    function hub:destroy()
        if self._activeSplash and type(self._activeSplash.finish) == "function" then
            pcall(function()
                self._activeSplash:finish()
            end)
            self._activeSplash = nil
        end
        if type(self._floats) == "table" then
            for _, fl in ipairs(self._floats) do
                pcall(function()
                    if type(fl.destroy) == "function" then
                        fl:destroy()
                    elseif type(fl.Destroy) == "function" then
                        fl:Destroy()
                    end
                end)
            end
            self._floats = {}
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
