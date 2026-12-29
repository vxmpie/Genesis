-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local TeleportService = game:GetService("TeleportService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

-- ================= CONSTANTS =================
local OBSIDIAN_BASE = "https://raw.githubusercontent.com/deividcomsono/Obsidian/main/"
local LIBRARY_URL = OBSIDIAN_BASE .. "Library.lua"
local THEME_MANAGER_URL = OBSIDIAN_BASE .. "addons/ThemeManager.lua"
local SAVE_MANAGER_URL = OBSIDIAN_BASE .. "addons/SaveManager.lua"
local LOADER_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/loader.lua"
local LOADER_CDN_URL = "https://cdn.jsdelivr.net/gh/vxmpie/Genesis@main/Roblox/loader.lua"
local LOADER_CACHE_PATH = "GenesisHub/cache/loader.lua"
local LOGO_DIR = "GenesisHub/assets"
local LOGO_PATH = "GenesisHub/assets/genesis_logo_v2.png"
local LOGO_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/assets/genesis_logo.png?v=2"
local AUTOSTART_FILE = "GenesisHub/autostart.json"

local DEFAULT_FONT_ENUM = Enum.Font.GothamMedium
local DEFAULT_FONT_NAME = "GothamMedium"

local OBSIDIAN_SOVEREIGN_HEX = {
    FontColor = "f1f5f9",
    MainColor = "141821",
    AccentColor = "eab308",
    BackgroundColor = "090b0f",
    OutlineColor = "252b3b",
    BackgroundImage = "",
    FontFace = DEFAULT_FONT_NAME,
}

local GENESIS_GOLD_HEX = {
    FontColor = "f3f3f5",
    MainColor = "17171b",
    AccentColor = "e5a00d",
    BackgroundColor = "0d0d0f",
    OutlineColor = "2c2820",
    BackgroundImage = "",
    FontFace = DEFAULT_FONT_NAME,
}

local GENESIS_THEMES = {
    {
        name = "Obsidian Sovereign",
        idx = 0,
        hex = OBSIDIAN_SOVEREIGN_HEX,
    },
    {
        name = "Genesis Gold",
        idx = 1,
        hex = GENESIS_GOLD_HEX,
    },
    {
        name = "Obsidian Cyan",
        idx = 2,
        hex = {
            FontColor = "f1f5f9",
            MainColor = "121922",
            AccentColor = "06b6d4",
            BackgroundColor = "0a0e14",
            OutlineColor = "1e2d3d",
            BackgroundImage = "",
            FontFace = DEFAULT_FONT_NAME,
        },
    },
    {
        name = "Emerald Noir",
        idx = 3,
        hex = {
            FontColor = "ecfdf5",
            MainColor = "111c18",
            AccentColor = "10b981",
            BackgroundColor = "090f0d",
            OutlineColor = "1e322b",
            BackgroundImage = "",
            FontFace = DEFAULT_FONT_NAME,
        },
    },
    {
        name = "Crimson Carbon",
        idx = 4,
        hex = {
            FontColor = "fff1f2",
            MainColor = "1b1215",
            AccentColor = "f43f5e",
            BackgroundColor = "100a0c",
            OutlineColor = "331d23",
            BackgroundImage = "",
            FontFace = DEFAULT_FONT_NAME,
        },
    },
}

local DEFAULT_ACCENT_HEX = "F5B82E"
local activeThemeAccent = Color3.fromHex(DEFAULT_ACCENT_HEX)

local function darkenColor3(col, factor)
    local f = math.clamp(tonumber(factor) or 0.62, 0, 1)
    return Color3.new(col.R * f, col.G * f, col.B * f)
end

local function getThemeAccent(Library)
    if type(Library) == "table" and type(Library.Scheme) == "table" then
        local ac = Library.Scheme.AccentColor
        if typeof(ac) == "Color3" then
            return ac
        end
        if type(ac) == "string" then
            local ok, col = pcall(Color3.fromHex, ac)
            if ok and col then
                return col
            end
        end
    end
    return Color3.fromHex(DEFAULT_ACCENT_HEX)
end

local function notifyThemeAccentChanged(Library, accentCol)
    local listeners = type(Library) == "table" and Library._genesisAccentListeners or nil
    if type(listeners) ~= "table" then
        return
    end
    for _, fn in ipairs(listeners) do
        if type(fn) == "function" then
            pcall(fn, accentCol)
        end
    end
end

local SEMANTIC_HEX = {
    gold = "F5B82E",
    retreat = "F5B82E",
    active = "34D399",
    success = "34D399",
    green = "34D399",
    blitz = "38BDF8",
    info = "38BDF8",
    cyan = "38BDF8",
    danger = "F87171",
    paused = "F87171",
    error = "F87171",
    red = "F87171",
    idle = "64748B",
    muted = "64748B",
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
    if setThreadIdentity(8) then
        return 8
    end
    if (not cur or cur < 7) and setThreadIdentity(7) then
        return 7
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
            local code = table.concat({
                "_G.GenesisFromTeleport=true;",
                "local src;",
                "local ok,res=pcall(game.HttpGet,game,'" .. LOADER_URL .. "?t='..tostring(os.time()));",
                "if ok and type(res)=='string' and #res>200 then src=res else ",
                "local ok2,res2=pcall(game.HttpGet,game,'" .. LOADER_CDN_URL .. "?t='..tostring(os.time()));",
                "if ok2 and type(res2)=='string' and #res2>200 then src=res2 elseif type(isfile)=='function' and type(readfile)=='function' and isfile('" .. LOADER_CACHE_PATH .. "') then ",
                "local ok3,res3=pcall(readfile,'" .. LOADER_CACHE_PATH .. "');if ok3 and type(res3)=='string' and #res3>200 then src=res3 end end end;",
                "if src then local fn=loadstring(src);if fn then pcall(fn) end end",
            })
            qot(code)
        end)
    end
end

local function resolveMainFrame(Library)
    if type(Library) ~= "table" then
        return nil
    end
    if type(Library.Window) == "table" and typeof(Library.Window.MainFrame) == "Instance" and Library.Window.MainFrame:IsA("GuiObject") then
        return Library.Window.MainFrame
    end
    if typeof(Library.MainFrame) == "Instance" and Library.MainFrame:IsA("GuiObject") then
        return Library.MainFrame
    end
    if typeof(Library.ScreenGui) == "Instance" then
        local direct = Library.ScreenGui:FindFirstChild("Main")
        if direct and direct:IsA("GuiObject") then
            return direct
        end
        local deep = Library.ScreenGui:FindFirstChild("Main", true)
        if deep and deep:IsA("GuiObject") then
            return deep
        end
        local bestObj = nil
        local bestArea = 0
        for _, child in ipairs(Library.ScreenGui:GetChildren()) do
            if child:IsA("Frame") or child:IsA("TextButton") or child:IsA("CanvasGroup") then
                local area = child.AbsoluteSize.X * child.AbsoluteSize.Y
                if area > bestArea then
                    bestArea = area
                    bestObj = child
                end
            end
        end
        if bestObj then
            return bestObj
        end
    end
    return nil
end

local function applyMainFrameRim(Library)
    local mainFrame = resolveMainFrame(Library)
    if not mainFrame then
        return
    end

    pcall(function()
        elevateIdentity()
        for _, child in ipairs(mainFrame:GetChildren()) do
            if child:IsA("UIStroke") then
                if child.Name == "GenesisShadowStroke" or child.Name == "GenesisGoldRim" then
                    child:Destroy()
                else
                    child.Transparency = 1
                end
            end
        end

        local rimFrame = mainFrame:FindFirstChild("GenesisGoldRimFrame")
        if not rimFrame or not rimFrame:IsA("Frame") then
            if rimFrame then
                rimFrame:Destroy()
            end
            rimFrame = Instance.new("Frame")
            rimFrame.Name = "GenesisGoldRimFrame"
            rimFrame.Parent = mainFrame
        end
        rimFrame.Size = UDim2.new(1, -4, 1, -4)
        rimFrame.Position = UDim2.fromOffset(2, 2)
        rimFrame.BackgroundTransparency = 1
        rimFrame.BorderSizePixel = 0
        rimFrame.Active = false
        rimFrame.Visible = true
        rimFrame.ZIndex = 999

        local corner = rimFrame:FindFirstChildOfClass("UICorner")
        if not corner then
            corner = Instance.new("UICorner")
            corner.Parent = rimFrame
        end
        corner.CornerRadius = UDim.new(0, 8)

        local rim = rimFrame:FindFirstChild("GenesisGoldRim")
        if not rim or not rim:IsA("UIStroke") then
            if rim then
                rim:Destroy()
            end
            rim = Instance.new("UIStroke")
            rim.Name = "GenesisGoldRim"
            rim.Parent = rimFrame
        end
        rim.Enabled = true
        rim.Thickness = 2
        rim.Color = Color3.new(1, 1, 1)
        rim.Transparency = 0
        rim.ApplyStrokeMode = Enum.ApplyStrokeMode.Border

        local grad = rim:FindFirstChild("GenesisGoldGradient")
        if not grad or not grad:IsA("UIGradient") then
            if grad then
                grad:Destroy()
            end
            grad = Instance.new("UIGradient")
            grad.Name = "GenesisGoldGradient"
            grad.Parent = rim
        end
        local accentCol = getThemeAccent(Library)
        local darkAccent = darkenColor3(accentCol, 0.62)
        grad.Rotation = 35
        grad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, accentCol),
            ColorSequenceKeypoint.new(0.5, darkAccent),
            ColorSequenceKeypoint.new(1, accentCol),
        })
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
        stroke.Color = activeThemeAccent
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
            outline.Color = Color3.fromHex("222633")
        end

        local top = holder:FindFirstChild("GroupboxTop") or holder:FindFirstChild("Top") or holder:FindFirstChild("Header")
        if top and top:IsA("GuiObject") then
            top.BackgroundColor3 = Color3.fromHex("161923")
            top.BackgroundTransparency = 0
            if not top:FindFirstChild("GenesisAccentBar") then
                local bar = Instance.new("Frame")
                bar.Name = "GenesisAccentBar"
                bar.Size = UDim2.fromOffset(3, 16)
                bar.BackgroundColor3 = activeThemeAccent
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

local function stripRichTextTrim(str)
    local plain = string.gsub(tostring(str or ""), "<[^>]+>", "")
    return string.match(plain, "^%s*(.-)%s*$") or ""
end

local function findWindowTitleLabel(mainFrame, titleText)
    if not mainFrame then
        return nil
    end
    local wanted = stripRichTextTrim(titleText or "")
    local mainTopY = mainFrame.AbsolutePosition.Y
    local hasLayout = mainFrame.AbsoluteSize.Y > 0
    local fallbackCandidate = nil
    for _, inst in ipairs(mainFrame:GetDescendants()) do
        if inst:IsA("TextLabel") then
            if inst:GetAttribute("GenesisWindowTitle") == true then
                return inst
            end
            local inHeader = (not hasLayout) or ((inst.AbsolutePosition.Y - mainTopY) <= 80)
            if inHeader then
                local stripped = stripRichTextTrim(inst.Text)
                if wanted ~= "" and (inst.Text == wanted or stripped == wanted) then
                    return inst
                end
                local p = inst.Parent
                if p and p:IsA("Frame") and p:FindFirstChildOfClass("UIListLayout") then
                    local gp = p.Parent
                    if gp and gp.Parent == mainFrame and not fallbackCandidate then
                        fallbackCandidate = inst
                    end
                end
            end
        end
    end
    return fallbackCandidate
end

local function ensureHeaderCmdButton(Library, mainFrame, titleInst)
    if not Library or not mainFrame or type(Library._genesisOnCmdClick) ~= "function" then
        return
    end
    local existing = Library._genesisCmdButton
    if existing and existing.Parent then
        existing.TextColor3 = activeThemeAccent
        local exStroke = existing:FindFirstChildOfClass("UIStroke")
        if exStroke then
            exStroke.Color = activeThemeAccent
        end
        return
    end
    local header = (titleInst and titleInst.Parent) or mainFrame:FindFirstChild("Topbar") or mainFrame
    if not header then
        return
    end
    local found = header:FindFirstChild("GenesisHeaderCmdBtn")
    if found then
        Library._genesisCmdButton = found
        return
    end
    local btn = Instance.new("TextButton")
    btn.Name = "GenesisHeaderCmdBtn"
    btn.Size = UDim2.fromOffset(0, 20)
    btn.AutomaticSize = Enum.AutomaticSize.X
    btn.BackgroundColor3 = Color3.fromHex("161923")
    btn.BorderSizePixel = 0
    btn.AutoButtonColor = false
    btn.Font = Enum.Font.GothamBold
    btn.TextSize = 10
    btn.TextColor3 = activeThemeAccent
    btn.Text = "Cmd"
    btn.ZIndex = 10
    if header:FindFirstChildOfClass("UIListLayout") then
        btn.LayoutOrder = 90
    else
        btn.AnchorPoint = Vector2.new(1, 0.5)
        btn.Position = UDim2.new(1, -78, 0.5, 0)
    end
    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 7)
    pad.PaddingRight = UDim.new(0, 7)
    pad.Parent = btn
    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 5)
    corner.Parent = btn
    local stroke = Instance.new("UIStroke")
    stroke.Color = activeThemeAccent
    stroke.Thickness = 1
    stroke.Transparency = 0.4
    stroke.Parent = btn
    btn.Parent = header
    btn.MouseButton1Click:Connect(function()
        local cb = Library._genesisOnCmdClick
        if type(cb) == "function" then
            pcall(cb)
        end
    end)
    Library._genesisCmdButton = btn
end

local function fixWindowHeaderTitle(Library, titleText)
    local mainFrame = resolveMainFrame(Library)
    if not mainFrame then
        return
    end
    local wanted = stripRichTextTrim(titleText or (Library and Library._genesisTitle) or "")
    if wanted == "" then
        return
    end
    if Library._genesisFixingTitle then
        return
    end
    Library._genesisFixingTitle = true
    pcall(function()
        elevateIdentity()
        local inst = Library._genesisTitleLabel
        if not inst or not inst.Parent then
            inst = findWindowTitleLabel(mainFrame, wanted)
            Library._genesisTitleLabel = inst
        end
        if not inst then
            return
        end
        ensureHeaderCmdButton(Library, mainFrame, inst)
        inst:SetAttribute("GenesisWindowTitle", true)
        inst.Text = wanted
        inst.TextSize = 14
        inst.TextScaled = false
        inst.TextTruncate = Enum.TextTruncate.None
        inst.TextWrapped = false
        inst.AutomaticSize = Enum.AutomaticSize.X
        inst.Size = UDim2.new(0, 0, 1, 0)
        inst.FontFace = Font.fromEnum(DEFAULT_FONT_ENUM)
        for _, child in ipairs(inst:GetChildren()) do
            if child:IsA("UISizeConstraint") then
                child.MaxSize = Vector2.new(math.huge, math.huge)
            elseif child:IsA("UIFlexItem") then
                child.FlexMode = Enum.UIFlexMode.None
            end
        end
        local cur = inst.Parent
        local depth = 0
        while cur and cur ~= mainFrame and depth < 4 do
            if cur:IsA("GuiObject") then
                cur.ClipsDescendants = false
            end
            cur = cur.Parent
            depth = depth + 1
        end
        if inst:GetAttribute("GenesisTitleHooked") ~= true then
            inst:SetAttribute("GenesisTitleHooked", true)
            local function scheduleRefix()
                if Library._genesisTitleRefixPending or Library._genesisFixingTitle then
                    return
                end
                Library._genesisTitleRefixPending = true
                task.defer(function()
                    Library._genesisTitleRefixPending = false
                    fixWindowHeaderTitle(Library, Library._genesisTitle or wanted)
                end)
            end
            inst:GetPropertyChangedSignal("Size"):Connect(scheduleRefix)
            inst:GetPropertyChangedSignal("TextTruncate"):Connect(scheduleRefix)
            if inst.Parent and inst.Parent:IsA("GuiObject") then
                inst.Parent:GetPropertyChangedSignal("AbsoluteSize"):Connect(scheduleRefix)
            end
        end
    end)
    Library._genesisFixingTitle = false
end

local function applyGenesisChrome(Library, titleText, floatingToggle)
    if type(Library) ~= "table" then
        return
    end
    local resolvedTitle = titleText or Library._genesisTitle or "Genesis Hub"
    local resolvedFloat = floatingToggle or Library._genesisFloatingToggle
    Library._genesisTitle = resolvedTitle
    if resolvedFloat ~= nil then
        Library._genesisFloatingToggle = resolvedFloat
    end
    local nextAccent = getThemeAccent(Library)
    local accentChanged = (Library._genesisLastAccent == nil)
        or (math.abs(Library._genesisLastAccent.R - nextAccent.R) > 0.002)
        or (math.abs(Library._genesisLastAccent.G - nextAccent.G) > 0.002)
        or (math.abs(Library._genesisLastAccent.B - nextAccent.B) > 0.002)
    activeThemeAccent = nextAccent
    Library._genesisLastAccent = nextAccent
    applyMainFrameRim(Library)
    fixWindowHeaderTitle(Library, resolvedTitle)
    styleFloatingToggle(resolvedFloat)
    pcall(function()
        local sg = Library.ScreenGui
        if sg then
            for _, d in ipairs(sg:GetDescendants()) do
                if (d.Name == "GenesisTabUnderline" or d.Name == "GenesisAccentBar") and d:IsA("GuiObject") then
                    d.BackgroundColor3 = nextAccent
                end
            end
        end
        if Library._genesisCmdButton and Library._genesisCmdButton.Parent then
            Library._genesisCmdButton.TextColor3 = nextAccent
            local cmdStroke = Library._genesisCmdButton:FindFirstChildOfClass("UIStroke")
            if cmdStroke then
                cmdStroke.Color = nextAccent
            end
        end
    end)
    if accentChanged then
        notifyThemeAccentChanged(Library, nextAccent)
    end
end

local function hookLibraryChromeMethods(Library)
    if type(Library) ~= "table" then
        return
    end
    if type(Library.UpdateColorsUsingRegistry) == "function" and not Library._genesisRegistryHooked then
        Library._genesisRegistryHooked = true
        local origRegistry = Library.UpdateColorsUsingRegistry
        Library.UpdateColorsUsingRegistry = function(self, ...)
            local res = table.pack(origRegistry(self, ...))
            applyGenesisChrome(Library)
            return table.unpack(res, 1, res.n)
        end
    end
    if type(Library.SetDPIScale) == "function" and not Library._genesisDpiHooked then
        Library._genesisDpiHooked = true
        local origDpi = Library.SetDPIScale
        Library.SetDPIScale = function(self, ...)
            local res = table.pack(origDpi(self, ...))
            applyGenesisChrome(Library)
            return table.unpack(res, 1, res.n)
        end
    end
    if type(Library.Toggle) == "function" and not Library._genesisToggleHooked then
        Library._genesisToggleHooked = true
        local origToggle = Library.Toggle
        Library.Toggle = function(self, ...)
            local res = table.pack(origToggle(self, ...))
            if Library.Toggled ~= false then
                applyGenesisChrome(Library)
            end
            return table.unpack(res, 1, res.n)
        end
    end
    local win = Library.Window
    if type(win) == "table" and not win._genesisChromeHooked then
        win._genesisChromeHooked = true
        for _, methodName in ipairs({ "SetSidebarWidth", "ChangeTitle", "RefreshTitleSize" }) do
            if type(win[methodName]) == "function" then
                local origFn = win[methodName]
                win[methodName] = function(self, ...)
                    local res = table.pack(origFn(self, ...))
                    if methodName == "ChangeTitle" and type(select(1, ...)) == "string" then
                        Library._genesisTitle = select(1, ...)
                    end
                    fixWindowHeaderTitle(Library, Library._genesisTitle)
                    return table.unpack(res, 1, res.n)
                end
            end
        end
    end
end

local function escapeLuaPattern(str)
    return (string.gsub(str, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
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
        out = string.gsub(out, escapeLuaPattern(lp.Name), function()
            return "Player"
        end)
    end
    if lp.DisplayName and #lp.DisplayName > 0 and lp.DisplayName ~= lp.Name then
        out = string.gsub(out, escapeLuaPattern(lp.DisplayName), function()
            return "Player"
        end)
    end
    return out
end

local function applyDefaultScheme(Library)
    if type(Library) ~= "table" or type(Library.Scheme) ~= "table" then
        return
    end
    Library.Scheme.BackgroundColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.BackgroundColor)
    Library.Scheme.MainColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.MainColor)
    Library.Scheme.OutlineColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.OutlineColor)
    Library.Scheme.AccentColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.AccentColor)
    Library.Scheme.FontColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.FontColor)
    Library.Scheme.BackgroundImage = ""
    Library.Scheme.Font = Font.fromEnum(DEFAULT_FONT_ENUM)
end

local function isMonospaceFont(fontFace, fontEnum)
    if typeof(fontFace) == "Font" and type(fontFace.Family) == "string" then
        local fam = string.lower(fontFace.Family)
        if string.find(fam, "inconsolata", 1, true)
            or string.find(fam, "roboto mono", 1, true)
            or string.find(fam, "robotomono", 1, true)
            or string.find(fam, "code", 1, true)
            or string.find(fam, "ubuntu", 1, true)
            or string.find(fam, "arcade", 1, true)
        then
            return true
        end
    end
    if typeof(fontEnum) == "EnumItem" and fontEnum == Enum.Font.Code then
        return true
    end
    return false
end

local function sweepScreenGuiFonts(Library)
    if type(Library) ~= "table" or not Library.ScreenGui then
        return
    end
    elevateIdentity()
    local targetFont = Font.fromEnum(DEFAULT_FONT_ENUM)
    local okDesc, descs = pcall(function()
        return Library.ScreenGui:GetDescendants()
    end)
    if not okDesc or type(descs) ~= "table" then
        return
    end
    for _, inst in ipairs(descs) do
        if inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
            local okF, ff = pcall(function()
                return inst.FontFace
            end)
            local okE, fe = pcall(function()
                return inst.Font
            end)
            if (okF and isMonospaceFont(ff, okE and fe or nil)) or (okE and fe == Enum.Font.Code) then
                pcall(function()
                    inst.FontFace = targetFont
                end)
            end
        end
    end
end

local function enforceTypographyLock(Library, force)
    if type(Library) ~= "table" then
        return
    end
    elevateIdentity()
    pcall(function()
        local scheme = Library.Scheme
        local targetFont = Font.fromEnum(DEFAULT_FONT_ENUM)
        local shouldReset = force == true
        if not shouldReset and type(scheme) == "table" and scheme.Font ~= nil then
            local f = scheme.Font
            if typeof(f) == "EnumItem" then
                shouldReset = true
            elseif typeof(f) == "Font" and isMonospaceFont(f, nil) then
                shouldReset = true
            end
        elseif not shouldReset and (type(scheme) ~= "table" or scheme.Font == nil) then
            shouldReset = true
        end

        if shouldReset then
            if type(scheme) == "table" then
                scheme.Font = targetFont
            end
            if type(Library.SetFont) == "function" then
                Library:SetFont(targetFont)
            end
        end

        if Library.Options and Library.Options.FontFace and type(Library.Options.FontFace.SetValue) == "function" then
            if shouldReset or tostring(Library.Options.FontFace.Value or "") == "Code" then
                pcall(Library.Options.FontFace.SetValue, Library.Options.FontFace, DEFAULT_FONT_NAME)
            end
        end

        sweepScreenGuiFonts(Library)
    end)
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
    frame.BackgroundColor3 = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.MainColor)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.AccentColor)
    stroke.Thickness = 1
    stroke.Parent = frame

    local label = Instance.new("TextLabel")
    label.Size = UDim2.new(1, -16, 0, 26)
    label.Position = UDim2.new(0, 8, 0, 8)
    label.BackgroundTransparency = 1
    label.Text = titleText or "GENESIS HUB"
    label.TextColor3 = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.FontColor)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 12
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = frame

    local unloadBtn = Instance.new("TextButton")
    unloadBtn.Size = UDim2.new(1, -16, 0, 32)
    unloadBtn.Position = UDim2.new(0, 8, 1, -40)
    unloadBtn.BackgroundColor3 = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.AccentColor)
    unloadBtn.Text = "Unload Genesis"
    unloadBtn.TextColor3 = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.BackgroundColor)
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
    _G.GenesisIntentionalTeleportAt = os.clock()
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
            _G.GenesisIntentionalTeleportAt = os.clock()
            pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, pick, lp)
            end)
            return
        end
    end

    if notifyFn then
        notifyFn("GENESIS", "No open server found, attempting standard teleport", 3)
    end
    _G.GenesisIntentionalTeleportAt = os.clock()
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
            _G.GenesisIntentionalTeleportAt = os.clock()
            pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, bestId, lp)
            end)
            return
        end
    end

    if notifyFn then
        notifyFn("GENESIS", "No low-player server found, attempting standard teleport", 3)
    end
    _G.GenesisIntentionalTeleportAt = os.clock()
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

local function hardenTabboxSubTabHeader(subTab, tabbox)
    if type(subTab) ~= "table" then
        return
    end
    local btnHolder = subTab.ButtonHolder
    local underline = nil
    if btnHolder and typeof(btnHolder) == "Instance" and btnHolder:IsA("GuiObject") then
        pcall(function()
            btnHolder.ClipsDescendants = true
            local pad = btnHolder:FindFirstChild("GenesisTabHeaderPad")
            if not pad then
                pad = Instance.new("UIPadding")
                pad.Name = "GenesisTabHeaderPad"
                pad.Parent = btnHolder
            end
            pad.PaddingLeft = UDim.new(0, 4)
            pad.PaddingRight = UDim.new(0, 4)

            for _, desc in ipairs(btnHolder:GetDescendants()) do
                if desc:IsA("Frame") then
                    desc.ClipsDescendants = true
                    if desc.AutomaticSize == Enum.AutomaticSize.X then
                        desc.AutomaticSize = Enum.AutomaticSize.None
                        desc.Size = UDim2.new(1, 0, 0, 18)
                    end
                elseif desc:IsA("TextLabel") then
                    desc.AutomaticSize = Enum.AutomaticSize.None
                    desc.Size = UDim2.new(1, 0, 0, 18)
                    desc.TextTruncate = Enum.TextTruncate.AtEnd
                    desc.TextWrapped = false
                    desc.TextScaled = false
                    desc.TextSize = 12
                    desc.Font = DEFAULT_FONT_ENUM
                    desc.TextXAlignment = Enum.TextXAlignment.Center
                end
            end

            underline = btnHolder:FindFirstChild("GenesisTabUnderline")
            if not underline then
                underline = Instance.new("Frame")
                underline.Name = "GenesisTabUnderline"
                underline.AnchorPoint = Vector2.new(0.5, 1)
                underline.Position = UDim2.new(0.5, 0, 1, 0)
                underline.Size = UDim2.new(0.75, 0, 0, 2)
                underline.BackgroundColor3 = activeThemeAccent
                underline.BorderSizePixel = 0
                underline.ZIndex = (btnHolder.ZIndex or 1) + 2
                local uc = Instance.new("UICorner")
                uc.CornerRadius = UDim.new(0, 2)
                uc.Parent = underline
                underline.Parent = btnHolder
            end
            underline.Visible = (tabbox and tabbox.ActiveTab == subTab) or false
        end)
    end

    if type(subTab.Show) == "function" and not subTab._genesisHeaderHooked then
        subTab._genesisHeaderHooked = true
        local origShow = subTab.Show
        subTab.Show = function(selfSub, ...)
            local res = table.pack(origShow(selfSub, ...))
            pcall(function()
                if underline and underline.Parent then
                    underline.Visible = true
                end
            end)
            return table.unpack(res, 1, res.n)
        end
    end
    if type(subTab.Hide) == "function" and not subTab._genesisHideHooked then
        subTab._genesisHideHooked = true
        local origHide = subTab.Hide
        subTab.Hide = function(selfSub, ...)
            local res = table.pack(origHide(selfSub, ...))
            pcall(function()
                if underline and underline.Parent then
                    underline.Visible = false
                end
            end)
            return table.unpack(res, 1, res.n)
        end
    end
end

local function wrapTabboxHardening(tb)
    if type(tb) ~= "table" or type(tb.AddTab) ~= "function" or tb._genesisAddTabWrapped then
        return tb
    end
    tb._genesisAddTabWrapped = true
    local origAddTab = tb.AddTab
    tb.AddTab = function(selfTb, subName, iconName, maxHeight)
        local subTab = origAddTab(selfTb, subName, iconName, maxHeight)
        if subTab then
            hardenTabboxSubTabHeader(subTab, selfTb)
        end
        return subTab
    end
    return tb
end

local function addTabbox(tab, side, name)
    if not tab then
        return nil
    end
    local tb = nil
    if type(tab.AddTabbox) == "function" then
        tb = safeCall(tab.AddTabbox, tab, {
            Side = side == "Right" and 2 or 1,
            Name = name,
        })
    else
        local method = side == "Right" and tab.AddRightTabbox or tab.AddLeftTabbox
        if type(method) == "function" then
            tb = safeCall(method, tab, name)
        end
    end
    if tb then
        return wrapTabboxHardening(tb)
    end
    local fallbackBox = addGroupbox(tab, side == "Right" and 2 or 1, name, nil, false, false)
    if fallbackBox and type(fallbackBox.AddTab) ~= "function" then
        fallbackBox.AddTab = function(self)
            return self
        end
    end
    return fallbackBox
end

-- ================= CUSTOM VISUAL WIDGET KIT =================
local function resolveSemanticColor(colorOrState, fallbackHex)
    if typeof(colorOrState) == "Color3" then
        return colorOrState
    end
    if type(colorOrState) == "string" then
        local key = string.lower(colorOrState)
        if key == "gold" or key == "accent" then
            return activeThemeAccent
        end
        local hex = SEMANTIC_HEX[key]
        if hex then
            return Color3.fromHex(hex)
        end
        local ok, col = pcall(Color3.fromHex, colorOrState)
        if ok and col then
            return col
        end
    end
    return fallbackHex and Color3.fromHex(fallbackHex) or activeThemeAccent
end

local function sanitizeFiniteNumber(val, defaultVal)
    local num = tonumber(val)
    if type(num) ~= "number" or num ~= num or math.abs(num) == math.huge then
        return defaultVal or 0
    end
    return num
end

local function resolveGroupContainer(box)
    elevateIdentity()
    if type(box) ~= "table" then
        return nil
    end
    local container = box.Container
    if container and typeof(container) == "Instance" and container:IsA("GuiObject") then
        return container
    end
    return nil
end

local function resizeGroupContainer(box)
    elevateIdentity()
    if type(box) ~= "table" then
        return
    end
    pcall(function()
        if type(box.Resize) == "function" then
            box:Resize()
        end
        if box.Tabbox and type(box.Tabbox.Resize) == "function" then
            box.Tabbox:Resize()
        end
    end)
end

local function createFallbackLabel(box, text)
    if type(box) ~= "table" or type(box.AddLabel) ~= "function" then
        return nil
    end
    return safeCall(box.AddLabel, box, tostring(text or ""), true)
end

local function setFallbackLabelText(lbl, text)
    if not lbl then
        return
    end
    pcall(function()
        if type(lbl.SetText) == "function" then
            lbl:SetText(tostring(text or ""))
        elseif lbl.TextLabel and typeof(lbl.TextLabel) == "Instance" then
            lbl.TextLabel.Text = tostring(text or "")
        end
    end)
end

local function buildHeroCard(box, opts)
    opts = type(opts) == "table" and opts or {}
    local container = resolveGroupContainer(box)
    if not container then
        local titleVal = tostring(opts.title or "STATUS")
        local tagVal = tostring(opts.statusTag or "ACTIVE")
        local metricsVal = tostring(opts.metrics or "")
        local lbl = createFallbackLabel(box, string.format("<b>%s</b> [%s]\n%s", titleVal, tagVal, metricsVal))
        local ctrl = {}
        local function sync()
            setFallbackLabelText(lbl, string.format("<b>%s</b> [%s]\n%s", titleVal, tagVal, metricsVal))
        end
        function ctrl:setTitle(t)
            titleVal = tostring(t or "")
            sync()
        end
        function ctrl:setStatus(tag)
            tagVal = tostring(tag or "IDLE")
            sync()
        end
        function ctrl:setMetrics(rich)
            metricsVal = tostring(rich or "")
            sync()
        end
        function ctrl:setAccent()
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    local card = Instance.new("Frame")
    card.Name = "GenesisHeroCard"
    card.Size = UDim2.new(1, 0, 0, 0)
    card.AutomaticSize = Enum.AutomaticSize.Y
    card.BackgroundColor3 = Color3.fromHex("0E1017")
    card.BorderSizePixel = 0
    card.ClipsDescendants = true
    card.Parent = container

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 6)
    corner.Parent = card

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromHex("222633")
    stroke.Thickness = 1
    stroke.Parent = card

    local accentBar = Instance.new("Frame")
    accentBar.Name = "AccentBar"
    accentBar.Size = UDim2.new(0, 3, 1, 0)
    accentBar.Position = UDim2.fromOffset(0, 0)
    accentBar.BackgroundColor3 = resolveSemanticColor(opts.accent or "gold", "F5B82E")
    accentBar.BorderSizePixel = 0
    accentBar.Parent = card

    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -6, 0, 0)
    body.Position = UDim2.fromOffset(6, 0)
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.BackgroundTransparency = 1
    body.Parent = card

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 8)
    pad.PaddingBottom = UDim.new(0, 8)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    pad.Parent = body

    local bodyLayout = Instance.new("UIListLayout")
    bodyLayout.Padding = UDim.new(0, 5)
    bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
    bodyLayout.Parent = body

    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 20)
    header.BackgroundTransparency = 1
    header.LayoutOrder = 1
    header.Parent = body

    local titleLabel = Instance.new("TextLabel")
    titleLabel.Size = UDim2.new(1, -86, 1, 0)
    titleLabel.BackgroundTransparency = 1
    titleLabel.Font = Enum.Font.GothamBold
    titleLabel.TextSize = 13
    titleLabel.TextColor3 = Color3.fromHex("F1F5F9")
    titleLabel.TextXAlignment = Enum.TextXAlignment.Left
    titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
    titleLabel.Text = tostring(opts.title or "GENESIS STATUS")
    titleLabel.Parent = header

    local pillFrame = Instance.new("Frame")
    pillFrame.Size = UDim2.fromOffset(82, 18)
    pillFrame.Position = UDim2.new(1, 0, 0.5, 0)
    pillFrame.AnchorPoint = Vector2.new(1, 0.5)
    pillFrame.BackgroundColor3 = Color3.fromHex("1A1D27")
    pillFrame.BorderSizePixel = 0
    pillFrame.Parent = header

    local pillCorner = Instance.new("UICorner")
    pillCorner.CornerRadius = UDim.new(0, 4)
    pillCorner.Parent = pillFrame

    local pillStroke = Instance.new("UIStroke")
    pillStroke.Thickness = 1
    pillStroke.Transparency = 0.35
    pillStroke.Parent = pillFrame

    local statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.fromScale(1, 1)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Font = Enum.Font.GothamBold
    statusLabel.TextSize = 10
    statusLabel.TextXAlignment = Enum.TextXAlignment.Center
    statusLabel.Parent = pillFrame

    local metricsLabel = Instance.new("TextLabel")
    metricsLabel.Size = UDim2.new(1, 0, 0, 0)
    metricsLabel.AutomaticSize = Enum.AutomaticSize.Y
    metricsLabel.BackgroundTransparency = 1
    metricsLabel.Font = Enum.Font.Gotham
    metricsLabel.TextSize = 12
    metricsLabel.TextColor3 = Color3.fromHex("CBD5E1")
    metricsLabel.TextXAlignment = Enum.TextXAlignment.Left
    metricsLabel.TextYAlignment = Enum.TextYAlignment.Top
    metricsLabel.TextWrapped = true
    metricsLabel.RichText = true
    metricsLabel.LayoutOrder = 2
    metricsLabel.Text = tostring(opts.metrics or "")
    metricsLabel.Parent = body

    local function applyStatus(tag, state)
        local cleanTag = tostring(tag or "IDLE")
        if string.sub(cleanTag, 1, 1) ~= "[" then
            cleanTag = "[" .. cleanTag .. "]"
        end
        local col = resolveSemanticColor(state or "active", "34D399")
        statusLabel.Text = cleanTag
        statusLabel.TextColor3 = col
        pillStroke.Color = col
    end

    applyStatus(opts.statusTag or "ACTIVE", opts.statusState or "active")
    resizeGroupContainer(box)

    local lastTitleSig = tostring(opts.title or "GENESIS STATUS")
    local lastStatusSig = tostring(opts.statusTag or "ACTIVE") .. "|" .. tostring(opts.statusState or "active")
    local lastAccentSig = tostring(opts.accent or "gold")
    local lastMetricsSig = tostring(opts.metrics or "")
    local ctrl = {}
    function ctrl:setTitle(text)
        local sig = tostring(text or "")
        if sig == lastTitleSig then
            return
        end
        lastTitleSig = sig
        elevateIdentity()
        pcall(function()
            titleLabel.Text = sig
        end)
    end
    function ctrl:setStatus(tag, state)
        local sig = tostring(tag or "IDLE") .. "|" .. tostring(state or "active")
        if sig == lastStatusSig then
            return
        end
        lastStatusSig = sig
        elevateIdentity()
        pcall(function()
            applyStatus(tag, state)
        end)
    end
    function ctrl:setMetrics(richText)
        local sig = tostring(richText or "")
        if sig == lastMetricsSig then
            return
        end
        lastMetricsSig = sig
        elevateIdentity()
        pcall(function()
            metricsLabel.Text = sig
            resizeGroupContainer(box)
        end)
    end
    function ctrl:setAccent(colorOrState)
        local sig = tostring(colorOrState or "F5B82E")
        if sig == lastAccentSig then
            return
        end
        lastAccentSig = sig
        elevateIdentity()
        pcall(function()
            accentBar.BackgroundColor3 = resolveSemanticColor(colorOrState, "F5B82E")
        end)
    end
    function ctrl:destroy()
        pcall(function()
            if card and card.Parent then
                card:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildProgressBar(box, opts)
    opts = type(opts) == "table" and opts or {}
    local container = resolveGroupContainer(box)
    if not container then
        local lText = tostring(opts.label or "Progress")
        local rText = tostring(opts.valueText or "0%")
        local lbl = createFallbackLabel(box, string.format("%s: %s", lText, rText))
        local ctrl = {}
        function ctrl:setProgress(pct, leftText, rightText)
            if leftText ~= nil then
                lText = tostring(leftText)
            end
            if rightText ~= nil then
                rText = tostring(rightText)
            else
                rText = string.format("%.0f%%", math.clamp(sanitizeFiniteNumber(pct, 0), 0, 100))
            end
            setFallbackLabelText(lbl, string.format("%s: %s", lText, rText))
        end
        function ctrl:setThreshold()
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    local root = Instance.new("Frame")
    root.Name = "GenesisProgressBar"
    root.Size = UDim2.new(1, 0, 0, 38)
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = container

    local rootCorner = Instance.new("UICorner")
    rootCorner.CornerRadius = UDim.new(0, 6)
    rootCorner.Parent = root

    local rootStroke = Instance.new("UIStroke")
    rootStroke.Color = Color3.fromHex("222633")
    rootStroke.Thickness = 1
    rootStroke.Parent = root

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingBottom = UDim.new(0, 6)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    pad.Parent = root

    local leftLabel = Instance.new("TextLabel")
    leftLabel.Size = UDim2.new(0.54, -4, 0, 14)
    leftLabel.BackgroundTransparency = 1
    leftLabel.Font = Enum.Font.GothamBold
    leftLabel.TextSize = 11
    leftLabel.TextColor3 = Color3.fromHex("E2E8F0")
    leftLabel.TextXAlignment = Enum.TextXAlignment.Left
    leftLabel.TextTruncate = Enum.TextTruncate.AtEnd
    leftLabel.TextWrapped = false
    leftLabel.ClipsDescendants = true
    leftLabel.Text = tostring(opts.label or "Progress")
    leftLabel.Parent = root

    local rightLabel = Instance.new("TextLabel")
    rightLabel.Size = UDim2.new(0.46, 0, 0, 14)
    rightLabel.Position = UDim2.new(0.54, 0, 0, 0)
    rightLabel.BackgroundTransparency = 1
    rightLabel.Font = Enum.Font.Gotham
    rightLabel.TextSize = 11
    rightLabel.TextColor3 = Color3.fromHex("94A3B8")
    rightLabel.TextXAlignment = Enum.TextXAlignment.Right
    rightLabel.TextTruncate = Enum.TextTruncate.AtEnd
    rightLabel.TextWrapped = false
    rightLabel.ClipsDescendants = true
    rightLabel.Text = tostring(opts.valueText or "0%")
    rightLabel.Parent = root

    local track = Instance.new("Frame")
    track.Size = UDim2.new(1, 0, 0, 7)
    track.Position = UDim2.new(0, 0, 1, -7)
    track.BackgroundColor3 = Color3.fromHex("1A1D27")
    track.BorderSizePixel = 0
    track.ClipsDescendants = true
    track.Parent = root

    local trackCorner = Instance.new("UICorner")
    trackCorner.CornerRadius = UDim.new(0, 4)
    trackCorner.Parent = track

    local fill = Instance.new("Frame")
    fill.Size = UDim2.new(0, 0, 1, 0)
    fill.BackgroundColor3 = Color3.new(1, 1, 1)
    fill.BorderSizePixel = 0
    fill.Parent = track

    local fillCorner = Instance.new("UICorner")
    fillCorner.CornerRadius = UDim.new(0, 4)
    fillCorner.Parent = fill

    local fillGrad = Instance.new("UIGradient")
    fillGrad.Parent = fill

    local thresholdMarker = Instance.new("Frame")
    thresholdMarker.Name = "ThresholdMarker"
    thresholdMarker.AnchorPoint = Vector2.new(0.5, 0.5)
    thresholdMarker.Size = UDim2.new(0, 2, 1, 0)
    thresholdMarker.Position = UDim2.new(0, 0, 0.5, 0)
    thresholdMarker.BackgroundColor3 = resolveSemanticColor(opts.thresholdColor or "danger", "F87171")
    thresholdMarker.BorderSizePixel = 0
    thresholdMarker.ZIndex = 4
    thresholdMarker.Visible = false
    thresholdMarker.Parent = track

    local function applyThreshold(pct, colorOrState)
        if pct == nil then
            thresholdMarker.Visible = false
            return
        end
        local num = tonumber(pct)
        if not num or num ~= num or num == math.huge or num == -math.huge or num <= 0 or num >= 100 then
            thresholdMarker.Visible = false
            return
        end
        thresholdMarker.Position = UDim2.new(math.clamp(num / 100, 0.01, 0.99), 0, 0.5, 0)
        if colorOrState ~= nil then
            thresholdMarker.BackgroundColor3 = resolveSemanticColor(colorOrState, "F87171")
        end
        thresholdMarker.Visible = true
    end

    local function applyBarColor(state)
        local base = resolveSemanticColor(state or "gold", "F5B82E")
        local hi = base:Lerp(Color3.new(1, 1, 1), 0.22)
        fillGrad.Color = ColorSequence.new({
            ColorSequenceKeypoint.new(0, base),
            ColorSequenceKeypoint.new(1, hi),
        })
    end

    applyBarColor(opts.state or "gold")
    if opts.thresholdPct ~= nil then
        applyThreshold(opts.thresholdPct, opts.thresholdColor)
    end
    local initFrac = math.clamp(sanitizeFiniteNumber(opts.progress, 0) / 100, 0, 1)
    fill.Size = UDim2.new(initFrac, 0, 1, 0)
    resizeGroupContainer(box)

    local tweenInfo = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
    local lastPct = math.clamp(sanitizeFiniteNumber(opts.progress, 0), 0, 100)
    local lastLeft = tostring(opts.label or "Progress")
    local lastRight = tostring(opts.valueText or "0%")
    local lastState = opts.state or "gold"
    local lastThreshSig = tostring(opts.thresholdPct) .. "|" .. tostring(opts.thresholdColor)
    local activeTween = nil
    local ctrl = {}
    function ctrl:setThreshold(pct, colorOrState)
        local sig = tostring(pct) .. "|" .. tostring(colorOrState)
        if sig == lastThreshSig then
            return
        end
        lastThreshSig = sig
        elevateIdentity()
        pcall(applyThreshold, pct, colorOrState)
    end
    function ctrl:setProgress(pct, leftText, rightText, state)
        local clamped = math.clamp(sanitizeFiniteNumber(pct, 0), 0, 100)
        local nextLeft = (leftText ~= nil) and tostring(leftText) or lastLeft
        local nextRight = (rightText ~= nil) and tostring(rightText) or lastRight
        local nextState = (state ~= nil) and state or lastState
        local pctChanged = math.abs(clamped - lastPct) > 0.05
        if (not pctChanged) and nextLeft == lastLeft and nextRight == lastRight and nextState == lastState then
            return
        end
        elevateIdentity()
        pcall(function()
            if nextLeft ~= lastLeft then
                lastLeft = nextLeft
                leftLabel.Text = nextLeft
            end
            if nextRight ~= lastRight then
                lastRight = nextRight
                rightLabel.Text = nextRight
            end
            if nextState ~= lastState then
                lastState = nextState
                applyBarColor(nextState)
            end
            if pctChanged then
                lastPct = clamped
                if activeTween then
                    pcall(function()
                        activeTween:Cancel()
                        activeTween:Destroy()
                    end)
                    activeTween = nil
                end
                local tw = TweenService:Create(fill, tweenInfo, {
                    Size = UDim2.new(clamped / 100, 0, 1, 0),
                })
                activeTween = tw
                tw.Completed:Once(function()
                    pcall(function()
                        tw:Destroy()
                    end)
                    if activeTween == tw then
                        activeTween = nil
                    end
                end)
                tw:Play()
            end
        end)
    end
    function ctrl:destroy()
        pcall(function()
            if activeTween then
                pcall(function()
                    activeTween:Cancel()
                    activeTween:Destroy()
                end)
                activeTween = nil
            end
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local COMPACT_SUFFIXES = { "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc" }

local function formatCompactMetric(val)
    local n = sanitizeFiniteNumber(val, 0)
    if n < 0 then
        return "-" .. formatCompactMetric(-n)
    end
    if n < 1000 then
        if n == math.floor(n) then
            return tostring(math.floor(n))
        end
        return string.format("%.1f", n)
    end
    local idx = 0
    while n >= 1000 and idx < #COMPACT_SUFFIXES do
        n = n / 1000
        idx = idx + 1
    end
    local suf = COMPACT_SUFFIXES[idx] or ""
    if n >= 100 then
        return string.format("%.0f%s", n, suf)
    end
    if n >= 10 then
        return string.format("%.1f%s", n, suf)
    end
    return string.format("%.2f%s", n, suf)
end

local function buildSparkChart(box, opts)
    opts = type(opts) == "table" and opts or {}
    local barCount = math.clamp(math.floor(sanitizeFiniteNumber(opts.bars, 14)), 4, 32)
    local showFooter = opts.showFooter ~= false
    local container = resolveGroupContainer(box)
    if not container then
        local titleVal = tostring(opts.title or "Telemetry")
        local readVal = tostring(opts.readout or "--")
        local lbl = createFallbackLabel(box, string.format("%s: %s", titleVal, readVal))
        local ctrl = {}
        function ctrl:push(_, readoutText)
            if readoutText ~= nil then
                readVal = tostring(readoutText)
            end
            setFallbackLabelText(lbl, string.format("%s: %s", titleVal, readVal))
        end
        function ctrl:setSeries(_, readoutText)
            if readoutText ~= nil then
                readVal = tostring(readoutText)
            end
            setFallbackLabelText(lbl, string.format("%s: %s", titleVal, readVal))
        end
        function ctrl:setTitle(text)
            if text ~= nil then
                titleVal = tostring(text)
                setFallbackLabelText(lbl, string.format("%s: %s", titleVal, readVal))
            end
        end
        function ctrl:setColor()
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    local chartHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.height, 42)), 24, 96)
    local footerH = showFooter and 13 or 0
    local root = Instance.new("Frame")
    root.Name = "GenesisSparkChart"
    root.Size = UDim2.new(1, 0, 0, chartHeight + 30 + footerH)
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = container

    local rootCorner = Instance.new("UICorner")
    rootCorner.CornerRadius = UDim.new(0, 6)
    rootCorner.Parent = root

    local rootStroke = Instance.new("UIStroke")
    rootStroke.Color = Color3.fromHex("222633")
    rootStroke.Thickness = 1
    rootStroke.Parent = root

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingBottom = UDim.new(0, 6)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    pad.Parent = root

    local titleLabel = Instance.new("TextLabel")
    titleLabel.Size = UDim2.new(0.44, 0, 0, 14)
    titleLabel.BackgroundTransparency = 1
    titleLabel.Font = Enum.Font.GothamBold
    titleLabel.TextSize = 11
    titleLabel.TextColor3 = Color3.fromHex("E2E8F0")
    titleLabel.TextXAlignment = Enum.TextXAlignment.Left
    titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
    titleLabel.Text = tostring(opts.title or "Telemetry")
    titleLabel.Parent = root

    local readoutLabel = Instance.new("TextLabel")
    readoutLabel.Size = UDim2.new(0.56, 0, 0, 14)
    readoutLabel.Position = UDim2.new(0.44, 0, 0, 0)
    readoutLabel.BackgroundTransparency = 1
    readoutLabel.Font = Enum.Font.GothamBold
    readoutLabel.TextSize = 11
    readoutLabel.TextColor3 = resolveSemanticColor(opts.color or "gold", "F5B82E")
    readoutLabel.TextXAlignment = Enum.TextXAlignment.Right
    readoutLabel.TextTruncate = Enum.TextTruncate.AtEnd
    readoutLabel.Text = tostring(opts.readout or "--")
    readoutLabel.Parent = root

    local plotArea = Instance.new("Frame")
    plotArea.Size = UDim2.new(1, 0, 0, chartHeight)
    plotArea.Position = UDim2.new(0, 0, 1, -(chartHeight + footerH))
    plotArea.BackgroundTransparency = 1
    plotArea.Parent = root

    local avgLine = Instance.new("Frame")
    avgLine.Name = "AvgLine"
    avgLine.AnchorPoint = Vector2.new(0, 1)
    avgLine.Size = UDim2.new(1, 0, 0, 1)
    avgLine.Position = UDim2.new(0, 0, 0.5, 0)
    avgLine.BackgroundColor3 = Color3.fromHex("94A3B8")
    avgLine.BackgroundTransparency = 0.65
    avgLine.BorderSizePixel = 0
    avgLine.ZIndex = 3
    avgLine.Visible = false
    avgLine.Parent = plotArea

    local footerLabel = nil
    if showFooter then
        footerLabel = Instance.new("TextLabel")
        footerLabel.Name = "TelemetryFooter"
        footerLabel.Size = UDim2.new(1, 0, 0, 13)
        footerLabel.Position = UDim2.new(0, 0, 1, -13)
        footerLabel.BackgroundTransparency = 1
        footerLabel.Font = Enum.Font.GothamMedium
        footerLabel.TextSize = 9
        footerLabel.TextColor3 = Color3.fromHex("94A3B8")
        footerLabel.TextXAlignment = Enum.TextXAlignment.Left
        footerLabel.TextTruncate = Enum.TextTruncate.AtEnd
        footerLabel.Text = "NOW -- | PEAK -- | AVG --"
        footerLabel.Parent = root
    end

    local barColor = resolveSemanticColor(opts.color or "gold", "F5B82E")
    local bars = table.create(barCount)
    local values = table.create(barCount)
    for i = 1, barCount do
        values[i] = 0
        local bar = Instance.new("Frame")
        bar.AnchorPoint = Vector2.new(0, 1)
        bar.Position = UDim2.new((i - 1) / barCount, 1, 1, 0)
        bar.Size = UDim2.new(1 / barCount, -2, 0.06, 0)
        bar.BackgroundColor3 = barColor
        bar.BackgroundTransparency = 0.25
        bar.BorderSizePixel = 0
        bar.Parent = plotArea

        local bc = Instance.new("UICorner")
        bc.CornerRadius = UDim.new(0, 2)
        bc.Parent = bar
        bars[i] = bar
    end

    local lastFooter = ""
    local function redrawBars()
        local maxVal = 0
        local sumVal = 0
        local nzCount = 0
        for i = 1, barCount do
            local v = values[i]
            if v > maxVal then
                maxVal = v
            end
            if v > 0 then
                sumVal = sumVal + v
                nzCount = nzCount + 1
            end
        end
        local avgVal = (nzCount > 0) and (sumVal / nzCount) or 0
        if maxVal > 0 then
            avgLine.Position = UDim2.new(0, 0, 1 - math.clamp(avgVal / maxVal, 0.06, 0.98), 0)
            avgLine.Visible = true
        else
            avgLine.Visible = false
        end
        for i = 1, barCount do
            local ratio = 0.06
            if maxVal > 0 then
                ratio = math.clamp(values[i] / maxVal, 0.06, 1)
            end
            bars[i].Size = UDim2.new(1 / barCount, -2, ratio, 0)
            bars[i].BackgroundTransparency = (i == barCount) and 0 or 0.3
        end
        if footerLabel then
            local fText = string.format(
                "NOW %s | PEAK %s | AVG %s",
                formatCompactMetric(values[barCount]),
                formatCompactMetric(maxVal),
                formatCompactMetric(avgVal)
            )
            if fText ~= lastFooter then
                lastFooter = fText
                footerLabel.Text = fText
            end
        end
    end

    resizeGroupContainer(box)

    local ctrl = {}
    function ctrl:push(val, readoutText)
        elevateIdentity()
        pcall(function()
            local cleanVal = math.max(0, sanitizeFiniteNumber(val, 0))
            for i = 1, barCount - 1 do
                values[i] = values[i + 1]
            end
            values[barCount] = cleanVal
            if readoutText ~= nil then
                readoutLabel.Text = tostring(readoutText)
            end
            redrawBars()
        end)
    end
    function ctrl:setSeries(series, readoutText)
        elevateIdentity()
        pcall(function()
            local list = type(series) == "table" and series or {}
            local len = #list
            local offset = math.max(0, len - barCount)
            for i = 1, barCount do
                local srcIdx = i + offset - math.max(0, barCount - len)
                if srcIdx >= 1 and srcIdx <= len then
                    values[i] = math.max(0, sanitizeFiniteNumber(list[srcIdx], 0))
                else
                    values[i] = 0
                end
            end
            if readoutText ~= nil then
                readoutLabel.Text = tostring(readoutText)
            end
            redrawBars()
        end)
    end
    local lastTitleText = tostring(opts.title or "Telemetry")
    function ctrl:setTitle(text)
        local nextTitle = tostring(text or "")
        if nextTitle == "" or nextTitle == lastTitleText then
            return
        end
        lastTitleText = nextTitle
        elevateIdentity()
        pcall(function()
            titleLabel.Text = nextTitle
        end)
    end
    local lastColorKey = tostring(opts.color or "gold")
    function ctrl:setColor(colorOrState)
        local key = tostring(colorOrState or "gold")
        if key == lastColorKey then
            return
        end
        lastColorKey = key
        elevateIdentity()
        pcall(function()
            barColor = resolveSemanticColor(colorOrState, "F5B82E")
            readoutLabel.TextColor3 = barColor
            for i = 1, barCount do
                bars[i].BackgroundColor3 = barColor
            end
        end)
    end
    function ctrl:destroy()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildPresetGrid(box, presets, opts)
    presets = type(presets) == "table" and presets or {}
    opts = type(opts) == "table" and opts or {}
    local cols = math.clamp(math.floor(sanitizeFiniteNumber(opts.columns or presets.columns, 2)), 1, 4)
    local container = resolveGroupContainer(box)
    if not container then
        local firstBtn = nil
        for _, item in ipairs(presets) do
            if type(item) == "table" and type(box) == "table" and type(box.AddButton) == "function" then
                firstBtn = safeCall(box.AddButton, box, {
                    Text = tostring(item.label or item.id or "Preset"),
                    Func = function()
                        if type(item.onClick) == "function" then
                            item.onClick(item.id)
                        end
                    end,
                })
            end
        end
        local ctrl = {}
        function ctrl:setActive()
        end
        function ctrl:destroy()
            firstBtn = nil
        end
        return ctrl
    end

    local rowHeight = 30
    local rowGap = 6
    local colGap = 6
    local validPresets = {}
    for _, preset in ipairs(presets) do
        if type(preset) == "table" then
            table.insert(validPresets, preset)
        end
    end
    local totalCount = #validPresets
    local rowCount = math.max(1, math.ceil(totalCount / cols))
    local totalHeight = (rowCount * rowHeight) + ((rowCount - 1) * rowGap)

    local gridFrame = Instance.new("Frame")
    gridFrame.Name = "GenesisPresetGrid"
    gridFrame.Size = UDim2.new(1, 0, 0, totalHeight)
    gridFrame.BackgroundTransparency = 1
    gridFrame.Parent = container

    local activeId = opts.activeId
    local itemsById = {}
    local conns = {}
    local defaultBorder = Color3.fromHex("222633")
    local activeBorder = Color3.fromHex("F5B82E")
    local idleBg = Color3.fromHex("12141B")
    local hoverBg = Color3.fromHex("1A1D27")

    local function updateActiveBorders()
        for id, entry in pairs(itemsById) do
            local isSel = (activeId ~= nil and id == activeId)
            entry.stroke.Color = isSel and activeBorder or entry.baseBorder
            entry.stroke.Thickness = isSel and 1.6 or 1
        end
    end

    for idx, preset in ipairs(validPresets) do
        local id = preset.id ~= nil and preset.id or tostring(idx)
        local rowIdx = math.floor((idx - 1) / cols)
        local colIdx = (idx - 1) % cols
        local itemsInRow = math.min(cols, totalCount - (rowIdx * cols))
        local widthScale = 1 / itemsInRow
        local padAdjust = (itemsInRow > 1) and (-colGap * (itemsInRow - 1) / itemsInRow) or 0
        local xOffset = (itemsInRow > 1) and (colIdx * (colGap / itemsInRow)) or 0
        local yOffset = rowIdx * (rowHeight + rowGap)

        local btn = Instance.new("TextButton")
        btn.Name = "Preset_" .. tostring(id)
        btn.Size = UDim2.new(widthScale, math.floor(padAdjust), 0, rowHeight)
        btn.Position = UDim2.new(colIdx * widthScale, math.floor(xOffset), 0, yOffset)
        btn.BackgroundColor3 = idleBg
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 11
        btn.TextColor3 = Color3.fromHex("F1F5F9")
        btn.TextTruncate = Enum.TextTruncate.AtEnd
        btn.Text = tostring(preset.label or id)
        btn.Parent = gridFrame

        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, 6)
        c.Parent = btn

        local s = Instance.new("UIStroke")
        local accentCol = preset.accent and resolveSemanticColor(preset.accent, "222633") or defaultBorder
        s.Color = accentCol
        s.Thickness = 1
        s.Parent = btn

        itemsById[id] = { button = btn, stroke = s, baseBorder = accentCol }

        table.insert(conns, btn.MouseEnter:Connect(function()
            btn.BackgroundColor3 = hoverBg
        end))
        table.insert(conns, btn.MouseLeave:Connect(function()
            btn.BackgroundColor3 = idleBg
        end))
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            activeId = id
            updateActiveBorders()
            if type(preset.onClick) == "function" then
                pcall(preset.onClick, id)
            end
        end))
    end

    updateActiveBorders()
    resizeGroupContainer(box)

    local ctrl = {}
    function ctrl:setActive(id)
        elevateIdentity()
        pcall(function()
            activeId = id
            updateActiveBorders()
        end)
    end
    function ctrl:destroy()
        for _, conn in ipairs(conns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        conns = {}
        pcall(function()
            if gridFrame and gridFrame.Parent then
                gridFrame:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

-- ================= POOLED THREAT LIST & SKILL CD STRIP =================
local function buildThreatList(box, opts)
    opts = type(opts) == "table" and opts or {}
    local maxRows = math.clamp(math.floor(sanitizeFiniteNumber(opts.maxRows, 5)), 1, 8)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "Threats: None")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setRows(rows)
            local list = type(rows) == "table" and rows or {}
            local parts = {}
            for i = 1, math.min(maxRows, #list) do
                local r = list[i]
                if type(r) == "table" then
                    table.insert(parts, string.format("%s %s %s %s", tostring(r.tag or ""), tostring(r.name or "?"), tostring(r.verdict or ""), tostring(r.distText or "")))
                end
            end
            local text = (#parts > 0) and table.concat(parts, "\n") or "Threats: None"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    local root = Instance.new("Frame")
    root.Name = "GenesisThreatList"
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.Parent = container

    local rootCorner = Instance.new("UICorner")
    rootCorner.CornerRadius = UDim.new(0, 6)
    rootCorner.Parent = root

    local rootStroke = Instance.new("UIStroke")
    rootStroke.Color = Color3.fromHex("222633")
    rootStroke.Thickness = 1
    rootStroke.Parent = root

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 5)
    pad.PaddingBottom = UDim.new(0, 5)
    pad.PaddingLeft = UDim.new(0, 6)
    pad.PaddingRight = UDim.new(0, 6)
    pad.Parent = root

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 3)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = root

    local emptyLbl = Instance.new("TextLabel")
    emptyLbl.Size = UDim2.new(1, 0, 0, 18)
    emptyLbl.BackgroundTransparency = 1
    emptyLbl.Font = Enum.Font.Gotham
    emptyLbl.TextSize = 11
    emptyLbl.TextColor3 = Color3.fromHex("64748B")
    emptyLbl.TextXAlignment = Enum.TextXAlignment.Left
    emptyLbl.Text = "No nearby players"
    emptyLbl.LayoutOrder = 0
    emptyLbl.Parent = root

    local slots = table.create(maxRows)
    local callbacks = table.create(maxRows)
    local conns = {}

    for i = 1, maxRows do
        local btn = Instance.new("TextButton")
        btn.Name = "ThreatRow_" .. tostring(i)
        btn.Size = UDim2.new(1, 0, 0, 22)
        btn.BackgroundColor3 = Color3.fromHex("121520")
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Text = ""
        btn.Visible = false
        btn.LayoutOrder = i
        btn.Parent = root

        local rc = Instance.new("UICorner")
        rc.CornerRadius = UDim.new(0, 4)
        rc.Parent = btn

        local bar = Instance.new("Frame")
        bar.Size = UDim2.new(0, 2, 1, -6)
        bar.Position = UDim2.fromOffset(0, 3)
        bar.BackgroundColor3 = Color3.fromHex("64748B")
        bar.BorderSizePixel = 0
        bar.Parent = btn

        local nameLbl = Instance.new("TextLabel")
        nameLbl.Size = UDim2.new(0.66, -8, 1, 0)
        nameLbl.Position = UDim2.fromOffset(7, 0)
        nameLbl.BackgroundTransparency = 1
        nameLbl.Font = Enum.Font.GothamMedium
        nameLbl.TextSize = 11
        nameLbl.TextColor3 = Color3.fromHex("F1F5F9")
        nameLbl.TextXAlignment = Enum.TextXAlignment.Left
        nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
        nameLbl.Parent = btn

        local metaLbl = Instance.new("TextLabel")
        metaLbl.Size = UDim2.new(0.34, -4, 1, 0)
        metaLbl.Position = UDim2.new(0.66, 0, 0, 0)
        metaLbl.BackgroundTransparency = 1
        metaLbl.Font = Enum.Font.GothamBold
        metaLbl.TextSize = 10
        metaLbl.TextColor3 = Color3.fromHex("94A3B8")
        metaLbl.TextXAlignment = Enum.TextXAlignment.Right
        metaLbl.TextTruncate = Enum.TextTruncate.AtEnd
        metaLbl.Parent = btn

        slots[i] = { btn = btn, bar = bar, name = nameLbl, meta = metaLbl }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local cb = callbacks[i]
            if type(cb) == "function" then
                pcall(cb)
            end
        end))
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local ctrl = {}
    function ctrl:setRows(rows)
        local list = type(rows) == "table" and rows or {}
        local count = math.min(maxRows, #list)
        local sigParts = { tostring(count) }
        for i = 1, count do
            local r = list[i]
            if type(r) == "table" then
                table.insert(sigParts, tostring(r.name or "") .. "|" .. tostring(r.tag or "") .. "|" .. tostring(r.verdict or "") .. "|" .. tostring(r.distText or "") .. "|" .. tostring(r.color or ""))
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            for i = 1, count do
                local r = list[i]
                callbacks[i] = type(r) == "table" and r.onTap or nil
            end
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            emptyLbl.Visible = (count == 0)
            for i = 1, maxRows do
                local slot = slots[i]
                local r = (i <= count) and list[i] or nil
                if type(r) == "table" then
                    local col = resolveSemanticColor(r.color or "muted", "94A3B8")
                    local tagStr = tostring(r.tag or "")
                    local prefix = (#tagStr > 0) and (tagStr .. " ") or ""
                    slot.name.Text = prefix .. tostring(r.name or "?")
                    local vStr = tostring(r.verdict or "")
                    local dStr = tostring(r.distText or "")
                    slot.meta.Text = (#vStr > 0 and #dStr > 0) and (vStr .. " " .. dStr) or (vStr .. dStr)
                    slot.meta.TextColor3 = col
                    slot.bar.BackgroundColor3 = col
                    callbacks[i] = r.onTap
                    slot.btn.Visible = true
                else
                    callbacks[i] = nil
                    slot.btn.Visible = false
                end
            end
            resizeGroupContainer(box)
        end)
    end
    function ctrl:destroy()
        for _, c in ipairs(conns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        conns = {}
        callbacks = {}
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildSkillCdStrip(box, opts)
    opts = type(opts) == "table" and opts or {}
    local maxSkills = math.clamp(math.floor(sanitizeFiniteNumber(opts.maxSkills, 6)), 1, 6)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "Skills: Ready")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setSkills(items)
            local list = type(items) == "table" and items or {}
            local parts = {}
            for i = 1, math.min(maxSkills, #list) do
                local it = list[i]
                if type(it) == "table" then
                    table.insert(parts, string.format("%s:%s", tostring(it.label or "?"), tostring(it.cdText or "RDY")))
                end
            end
            local text = (#parts > 0) and table.concat(parts, " | ") or "Skills: Idle"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    local root = Instance.new("Frame")
    root.Name = "GenesisSkillCdStrip"
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundTransparency = 1
    root.Parent = container

    local grid = Instance.new("UIGridLayout")
    grid.CellSize = UDim2.new(1 / 3, -4, 0, 26)
    grid.CellPadding = UDim2.fromOffset(4, 4)
    grid.SortOrder = Enum.SortOrder.LayoutOrder
    grid.Parent = root

    local pills = table.create(maxSkills)
    for i = 1, maxSkills do
        local cell = Instance.new("Frame")
        cell.Name = "SkillPill_" .. tostring(i)
        cell.BackgroundColor3 = Color3.fromHex("10131C")
        cell.BorderSizePixel = 0
        cell.Visible = false
        cell.LayoutOrder = i
        cell.Parent = root

        local cc = Instance.new("UICorner")
        cc.CornerRadius = UDim.new(0, 5)
        cc.Parent = cell

        local cs = Instance.new("UIStroke")
        cs.Color = Color3.fromHex("222633")
        cs.Thickness = 1
        cs.Parent = cell

        local nm = Instance.new("TextLabel")
        nm.Size = UDim2.new(0.58, -4, 1, 0)
        nm.Position = UDim2.fromOffset(5, 0)
        nm.BackgroundTransparency = 1
        nm.Font = Enum.Font.GothamBold
        nm.TextSize = 10
        nm.TextColor3 = Color3.fromHex("E2E8F0")
        nm.TextXAlignment = Enum.TextXAlignment.Left
        nm.TextTruncate = Enum.TextTruncate.AtEnd
        nm.Parent = cell

        local cd = Instance.new("TextLabel")
        cd.Size = UDim2.new(0.42, -4, 1, 0)
        cd.Position = UDim2.new(0.58, 0, 0, 0)
        cd.BackgroundTransparency = 1
        cd.Font = Enum.Font.GothamBold
        cd.TextSize = 10
        cd.TextColor3 = Color3.fromHex("34D399")
        cd.TextXAlignment = Enum.TextXAlignment.Right
        cd.Parent = cell

        pills[i] = { frame = cell, stroke = cs, name = nm, cd = cd }
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local ctrl = {}
    function ctrl:setSkills(items)
        local list = type(items) == "table" and items or {}
        local count = math.min(maxSkills, #list)
        local sigParts = { tostring(count) }
        for i = 1, count do
            local it = list[i]
            if type(it) == "table" then
                table.insert(sigParts, tostring(it.label or "") .. "|" .. tostring(it.cdText or "") .. "|" .. tostring(it.ready == true) .. "|" .. tostring(it.color or ""))
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            for i = 1, maxSkills do
                local p = pills[i]
                local it = (i <= count) and list[i] or nil
                if type(it) == "table" then
                    local ready = it.ready == true
                    local col = resolveSemanticColor(it.color or (ready and "active" or "muted"), ready and "34D399" or "64748B")
                    p.name.Text = tostring(it.label or "?")
                    p.cd.Text = tostring(it.cdText or (ready and "RDY" or "--"))
                    p.cd.TextColor3 = col
                    p.stroke.Color = ready and col or Color3.fromHex("222633")
                    p.frame.Visible = true
                else
                    p.frame.Visible = false
                end
            end
            resizeGroupContainer(box)
        end)
    end
    function ctrl:destroy()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildKpiGrid(box, opts)
    opts = type(opts) == "table" and opts or {}
    local rowHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.rowHeight, 46)), 38, 72)
    local gapPx = math.clamp(math.floor(sanitizeFiniteNumber(opts.gap, 4)), 2, 10)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "KPI: Loading...")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setCells(cells)
            local list = type(cells) == "table" and cells or {}
            local parts = {}
            for i = 1, 4 do
                local c = list[i]
                if type(c) == "table" then
                    table.insert(parts, string.format("%s: %s (%s)", tostring(c.label or "-"), tostring(c.value or "--"), tostring(c.sub or "")))
                end
            end
            local text = (#parts > 0) and table.concat(parts, " | ") or "KPI: Idle"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    elevateIdentity()
    local root = Instance.new("Frame")
    root.Name = "GenesisKpiGrid"
    root.Size = UDim2.new(1, 0, 0, (rowHeight * 2) + gapPx)
    root.BackgroundTransparency = 1
    root.BorderSizePixel = 0
    root.Parent = container

    local rootLayout = Instance.new("UIListLayout")
    rootLayout.FillDirection = Enum.FillDirection.Vertical
    rootLayout.Padding = UDim.new(0, gapPx)
    rootLayout.SortOrder = Enum.SortOrder.LayoutOrder
    rootLayout.Parent = root

    local fontFace = Font.fromEnum(DEFAULT_FONT_ENUM)
    local cards = table.create(4)
    local halfOffset = math.ceil(gapPx / 2)
    for rowIdx = 1, 2 do
        local row = Instance.new("Frame")
        row.Name = "KpiRow_" .. tostring(rowIdx)
        row.Size = UDim2.new(1, 0, 0, rowHeight)
        row.BackgroundTransparency = 1
        row.LayoutOrder = rowIdx
        row.Parent = root

        for colIdx = 1, 2 do
            local idx = ((rowIdx - 1) * 2) + colIdx
            local card = Instance.new("Frame")
            card.Name = "KpiCell_" .. tostring(idx)
            card.Size = UDim2.new(0.5, -halfOffset, 1, 0)
            card.Position = (colIdx == 1) and UDim2.fromOffset(0, 0) or UDim2.new(0.5, gapPx - halfOffset, 0, 0)
            card.BackgroundColor3 = Color3.fromHex("0F131C")
            card.BorderSizePixel = 0
            card.ClipsDescendants = true
            card.Parent = row

            local cc = Instance.new("UICorner")
            cc.CornerRadius = UDim.new(0, 5)
            cc.Parent = card

            local cs = Instance.new("UIStroke")
            cs.Color = Color3.fromHex("252B3B")
            cs.Thickness = 1
            cs.Parent = card

            local bar = Instance.new("Frame")
            bar.Name = "AccentBar"
            bar.Size = UDim2.new(0, 2, 1, 0)
            bar.Position = UDim2.fromOffset(0, 0)
            bar.BackgroundColor3 = resolveSemanticColor("gold", "F5B82E")
            bar.BorderSizePixel = 0
            bar.Parent = card

            local lbl = Instance.new("TextLabel")
            lbl.Size = UDim2.new(1, -12, 0, 11)
            lbl.Position = UDim2.fromOffset(8, 3)
            lbl.BackgroundTransparency = 1
            lbl.FontFace = fontFace
            lbl.TextSize = 10
            lbl.TextColor3 = Color3.fromHex("94A3B8")
            lbl.TextXAlignment = Enum.TextXAlignment.Left
            lbl.TextTruncate = Enum.TextTruncate.AtEnd
            lbl.TextWrapped = false
            lbl.Text = "-"
            lbl.Parent = card

            local val = Instance.new("TextLabel")
            val.Size = UDim2.new(1, -12, 0, 16)
            val.Position = UDim2.fromOffset(8, 14)
            val.BackgroundTransparency = 1
            val.FontFace = fontFace
            val.TextSize = 13
            val.TextColor3 = Color3.fromHex("F1F5F9")
            val.TextXAlignment = Enum.TextXAlignment.Left
            val.TextTruncate = Enum.TextTruncate.AtEnd
            val.TextWrapped = false
            val.Text = "--"
            val.Parent = card

            local sub = Instance.new("TextLabel")
            sub.Size = UDim2.new(1, -12, 0, 12)
            sub.Position = UDim2.fromOffset(8, 30)
            sub.BackgroundTransparency = 1
            sub.FontFace = fontFace
            sub.TextSize = 10
            sub.TextColor3 = Color3.fromHex("64748B")
            sub.TextXAlignment = Enum.TextXAlignment.Left
            sub.TextTruncate = Enum.TextTruncate.AtEnd
            sub.TextWrapped = false
            sub.Text = ""
            sub.Parent = card

            cards[idx] = { frame = card, bar = bar, label = lbl, value = val, sub = sub }
        end
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local ctrl = {}
    function ctrl:setCells(cells)
        local list = type(cells) == "table" and cells or {}
        local sigParts = {}
        for i = 1, 4 do
            local c = list[i]
            if type(c) == "table" then
                sigParts[i] = tostring(c.label or "") .. "|" .. tostring(c.value or "") .. "|" .. tostring(c.sub or "") .. "|" .. tostring(c.color or "")
            else
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            for i = 1, 4 do
                local slot = cards[i]
                local c = list[i]
                if type(c) == "table" then
                    local col = resolveSemanticColor(c.color or "gold", "F5B82E")
                    slot.label.Text = string.upper(tostring(c.label or ""))
                    slot.value.Text = tostring(c.value or "--")
                    slot.value.TextColor3 = col
                    slot.sub.Text = tostring(c.sub or "")
                    slot.bar.BackgroundColor3 = col
                    slot.frame.Visible = true
                else
                    slot.frame.Visible = false
                end
            end
        end)
    end
    function ctrl:destroy()
        elevateIdentity()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildStatusChips(box, opts)
    opts = type(opts) == "table" and opts or {}
    local maxChips = math.clamp(math.floor(sanitizeFiniteNumber(opts.maxChips, 6)), 1, 18)
    local columns = math.clamp(math.floor(sanitizeFiniteNumber(opts.columns, 3)), 1, 6)
    local chipHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.chipHeight, 24)), 18, 36)
    local gapPx = math.clamp(math.floor(sanitizeFiniteNumber(opts.gap, 4)), 2, 10)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "STATUS: Loading...")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setChips(items)
            local list = type(items) == "table" and items or {}
            local parts = {}
            local count = math.min(#list, maxChips)
            for i = 1, count do
                local item = list[i]
                if type(item) == "table" then
                    local lab = string.upper(tostring(item.label or ""))
                    local val = tostring(item.value or "")
                    if val ~= "" then
                        table.insert(parts, lab .. ": " .. val)
                    elseif lab ~= "" then
                        table.insert(parts, lab)
                    end
                end
            end
            local text = (#parts > 0) and table.concat(parts, " | ") or "STATUS: --"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    elevateIdentity()
    local root = Instance.new("Frame")
    root.Name = "GenesisStatusChips"
    local initRows = math.max(1, math.ceil(maxChips / columns))
    root.Size = UDim2.new(1, 0, 0, (initRows * chipHeight) + ((initRows - 1) * gapPx))
    root.BackgroundTransparency = 1
    root.BorderSizePixel = 0
    root.Parent = container

    local rowFrames = table.create(initRows)
    local chips = table.create(maxChips)
    local chipCallbacks = table.create(maxChips)
    local conns = {}
    local boldFont = Font.fromEnum(Enum.Font.GothamBold)
    local colGap = gapPx
    local colFrac = 1 / columns
    local padRight = math.floor(((columns - 1) * colGap) / columns)

    for r = 1, initRows do
        local row = Instance.new("Frame")
        row.Name = "ChipRow_" .. tostring(r)
        row.Size = UDim2.new(1, 0, 0, chipHeight)
        row.Position = UDim2.fromOffset(0, (r - 1) * (chipHeight + gapPx))
        row.BackgroundTransparency = 1
        row.BorderSizePixel = 0
        row.Parent = root
        rowFrames[r] = row

        for c = 1, columns do
            local idx = ((r - 1) * columns) + c
            if idx <= maxChips then
                local pill = Instance.new("TextButton")
                pill.Name = "Chip_" .. tostring(idx)
                pill.Size = UDim2.new(colFrac, -padRight, 1, 0)
                pill.Position = UDim2.new((c - 1) * colFrac, (c - 1) * (colGap - padRight), 0, 0)
                pill.BackgroundColor3 = Color3.fromHex("0E1017")
                pill.BorderSizePixel = 0
                pill.AutoButtonColor = false
                pill.ClipsDescendants = true
                pill.FontFace = boldFont
                pill.TextSize = 9
                pill.TextColor3 = Color3.fromHex("94A3B8")
                pill.TextXAlignment = Enum.TextXAlignment.Center
                pill.TextTruncate = Enum.TextTruncate.AtEnd
                pill.TextWrapped = false
                pill.Text = "--"
                pill.Visible = true
                pill.Parent = row

                local corner = Instance.new("UICorner")
                corner.CornerRadius = UDim.new(0, 5)
                corner.Parent = pill

                local stroke = Instance.new("UIStroke")
                stroke.Color = Color3.fromHex("252B3B")
                stroke.Thickness = 1
                stroke.Transparency = 0.25
                stroke.Parent = pill

                local pad = Instance.new("UIPadding")
                pad.PaddingLeft = UDim.new(0, 4)
                pad.PaddingRight = UDim.new(0, 4)
                pad.Parent = pill

                table.insert(conns, pill.MouseEnter:Connect(function()
                    if type(chipCallbacks[idx]) == "function" then
                        pill.BackgroundColor3 = Color3.fromHex("1A1D27")
                    end
                end))
                table.insert(conns, pill.MouseLeave:Connect(function()
                    pill.BackgroundColor3 = Color3.fromHex("0E1017")
                end))
                table.insert(conns, pill.MouseButton1Click:Connect(function()
                    elevateIdentity()
                    local cb = chipCallbacks[idx]
                    if type(cb) == "function" then
                        pcall(cb)
                    end
                end))

                chips[idx] = { frame = pill, stroke = stroke }
            end
        end
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local lastVisibleCount = maxChips
    local ctrl = {}
    function ctrl:setChips(items)
        local list = type(items) == "table" and items or {}
        local sigParts = table.create(maxChips)
        local visCount = 0
        for i = 1, maxChips do
            local item = list[i]
            if type(item) == "table" then
                visCount = visCount + 1
                chipCallbacks[i] = item.onTap
                sigParts[i] = tostring(item.label or "") .. "|" .. tostring(item.value or "") .. "|" .. tostring(item.color or "")
            else
                chipCallbacks[i] = nil
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            for i = 1, maxChips do
                local slot = chips[i]
                local item = list[i]
                if type(item) == "table" then
                    local lab = string.upper(tostring(item.label or ""))
                    local val = tostring(item.value or "")
                    local col = resolveSemanticColor(item.color or "muted", "94A3B8")
                    slot.frame.Text = (val ~= "") and (lab .. ": " .. val) or lab
                    slot.frame.TextColor3 = col
                    slot.stroke.Color = col
                    slot.stroke.Transparency = (item.color == nil or item.color == "muted" or item.color == "idle") and 0.45 or 0.25
                    slot.frame.Visible = true
                else
                    slot.frame.Visible = false
                end
            end
            local neededRows = (visCount > 0) and math.ceil(visCount / columns) or 0
            for r = 1, initRows do
                rowFrames[r].Visible = r <= neededRows
            end
            if visCount ~= lastVisibleCount then
                lastVisibleCount = visCount
                local targetH = (neededRows > 0) and ((neededRows * chipHeight) + ((neededRows - 1) * gapPx)) or 0
                root.Size = UDim2.new(1, 0, 0, targetH)
                resizeGroupContainer(box)
            end
        end)
    end
    function ctrl:destroy()
        for _, conn in ipairs(conns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        conns = {}
        chipCallbacks = {}
        elevateIdentity()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildMetricTable(box, opts)
    opts = type(opts) == "table" and opts or {}
    local maxRows = math.clamp(math.floor(sanitizeFiniteNumber(opts.maxRows, 6)), 1, 20)
    local rowHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.rowHeight, 30)), 20, 48)
    local showBars = opts.showBars ~= false
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "METRICS: Loading...")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setRows(rows)
            local list = type(rows) == "table" and rows or {}
            local lines = {}
            local count = math.min(#list, maxRows)
            for i = 1, count do
                local r = list[i]
                if type(r) == "table" then
                    local line = string.format("%s | %s | %s", tostring(r.left or ""), tostring(r.mid or ""), tostring(r.right or ""))
                    if type(r.sub) == "string" and r.sub ~= "" then
                        line = line .. " (" .. r.sub .. ")"
                    end
                    table.insert(lines, line)
                end
            end
            local text = (#lines > 0) and table.concat(lines, "\n") or "No entries"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    elevateIdentity()
    local root = Instance.new("Frame")
    root.Name = "GenesisMetricTable"
    root.Size = UDim2.new(1, 0, 0, (maxRows * rowHeight) + 6)
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = container

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 6)
    corner.Parent = root

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromHex("222633")
    stroke.Thickness = 1
    stroke.Parent = root

    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 6)
    pad.PaddingRight = UDim.new(0, 6)
    pad.PaddingTop = UDim.new(0, 3)
    pad.PaddingBottom = UDim.new(0, 3)
    pad.Parent = root

    local listLayout = Instance.new("UIListLayout")
    listLayout.FillDirection = Enum.FillDirection.Vertical
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Padding = UDim.new(0, 0)
    listLayout.Parent = root

    local medFont = Font.fromEnum(DEFAULT_FONT_ENUM)
    local boldFont = Font.fromEnum(Enum.Font.GothamBold)
    local rowSlots = table.create(maxRows)
    local rowCallbacks = table.create(maxRows)
    local conns = {}

    for i = 1, maxRows do
        local row = Instance.new("TextButton")
        row.Name = "MetricRow_" .. tostring(i)
        row.Size = UDim2.new(1, 0, 0, rowHeight)
        row.BackgroundColor3 = Color3.fromHex("0E1017")
        row.BackgroundTransparency = 1
        row.BorderSizePixel = 0
        row.AutoButtonColor = false
        row.Text = ""
        row.LayoutOrder = i
        row.ClipsDescendants = true
        row.Visible = false
        row.Parent = root

        local activeStripe = Instance.new("Frame")
        activeStripe.Name = "ActiveStripe"
        activeStripe.Size = UDim2.new(0, 2, 1, -6)
        activeStripe.Position = UDim2.fromOffset(0, 3)
        activeStripe.BackgroundColor3 = resolveSemanticColor("gold", "F5B82E")
        activeStripe.BorderSizePixel = 0
        activeStripe.Visible = false
        activeStripe.Parent = row

        local divider = Instance.new("Frame")
        divider.Name = "Divider"
        divider.Size = UDim2.new(1, 0, 0, 1)
        divider.Position = UDim2.new(0, 0, 1, -1)
        divider.BackgroundColor3 = Color3.fromHex("1E2433")
        divider.BorderSizePixel = 0
        divider.Visible = i < maxRows
        divider.Parent = row

        local topH = (rowHeight >= 26) and 13 or math.max(12, rowHeight - 4)
        local topY = (rowHeight >= 26) and 2 or math.floor((rowHeight - topH) / 2)

        local leftLbl = Instance.new("TextLabel")
        leftLbl.Size = UDim2.new(0.24, -4, 0, topH)
        leftLbl.Position = UDim2.fromOffset(5, topY)
        leftLbl.BackgroundTransparency = 1
        leftLbl.FontFace = boldFont
        leftLbl.TextSize = 10
        leftLbl.TextColor3 = Color3.fromHex("F1F5F9")
        leftLbl.TextXAlignment = Enum.TextXAlignment.Left
        leftLbl.TextTruncate = Enum.TextTruncate.AtEnd
        leftLbl.TextWrapped = false
        leftLbl.Text = ""
        leftLbl.Parent = row

        local midLbl = Instance.new("TextLabel")
        midLbl.Size = UDim2.new(0.46, -6, 0, topH)
        midLbl.Position = UDim2.new(0.24, 3, 0, topY)
        midLbl.BackgroundTransparency = 1
        midLbl.FontFace = medFont
        midLbl.TextSize = 10
        midLbl.TextColor3 = Color3.fromHex("CBD5E1")
        midLbl.TextXAlignment = Enum.TextXAlignment.Left
        midLbl.TextTruncate = Enum.TextTruncate.AtEnd
        midLbl.TextWrapped = false
        midLbl.Text = ""
        midLbl.Parent = row

        local rightLbl = Instance.new("TextLabel")
        rightLbl.Size = UDim2.new(0.30, -2, 0, topH)
        rightLbl.Position = UDim2.new(0.70, 0, 0, topY)
        rightLbl.BackgroundTransparency = 1
        rightLbl.FontFace = medFont
        rightLbl.TextSize = 10
        rightLbl.TextColor3 = Color3.fromHex("94A3B8")
        rightLbl.TextXAlignment = Enum.TextXAlignment.Right
        rightLbl.TextTruncate = Enum.TextTruncate.AtEnd
        rightLbl.TextWrapped = false
        rightLbl.Text = ""
        rightLbl.Parent = row

        local subLbl = Instance.new("TextLabel")
        subLbl.Size = UDim2.new(1, -6, 0, 10)
        subLbl.Position = UDim2.fromOffset(5, topY + topH)
        subLbl.BackgroundTransparency = 1
        subLbl.FontFace = medFont
        subLbl.TextSize = 9
        subLbl.TextColor3 = Color3.fromHex("94A3B8")
        subLbl.TextXAlignment = Enum.TextXAlignment.Left
        subLbl.TextTruncate = Enum.TextTruncate.AtEnd
        subLbl.TextWrapped = false
        subLbl.Text = ""
        subLbl.Visible = false
        subLbl.Parent = row

        local barTrack = Instance.new("Frame")
        barTrack.Name = "BarTrack"
        barTrack.Size = UDim2.new(1, -6, 0, 3)
        barTrack.Position = UDim2.new(0, 5, 1, -4)
        barTrack.BackgroundColor3 = Color3.fromHex("1E2433")
        barTrack.BorderSizePixel = 0
        barTrack.Visible = false
        barTrack.Parent = row

        local trackCorner = Instance.new("UICorner")
        trackCorner.CornerRadius = UDim.new(1, 0)
        trackCorner.Parent = barTrack

        local barFill = Instance.new("Frame")
        barFill.Name = "BarFill"
        barFill.Size = UDim2.new(0, 0, 1, 0)
        barFill.BackgroundColor3 = resolveSemanticColor("gold", "F5B82E")
        barFill.BorderSizePixel = 0
        barFill.Parent = barTrack

        local fillCorner = Instance.new("UICorner")
        fillCorner.CornerRadius = UDim.new(1, 0)
        fillCorner.Parent = barFill

        table.insert(conns, row.MouseEnter:Connect(function()
            if type(rowCallbacks[i]) == "function" then
                row.BackgroundColor3 = Color3.fromHex("1A1D27")
                row.BackgroundTransparency = 0
            end
        end))
        table.insert(conns, row.MouseLeave:Connect(function()
            row.BackgroundTransparency = 1
        end))
        table.insert(conns, row.MouseButton1Click:Connect(function()
            elevateIdentity()
            local cb = rowCallbacks[i]
            if type(cb) == "function" then
                pcall(cb)
            end
        end))

        rowSlots[i] = {
            frame = row,
            stripe = activeStripe,
            divider = divider,
            left = leftLbl,
            mid = midLbl,
            right = rightLbl,
            sub = subLbl,
            track = barTrack,
            fill = barFill,
        }
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local lastVisibleCount = 0
    local ctrl = {}
    function ctrl:setRows(rows)
        local list = type(rows) == "table" and rows or {}
        local visCount = math.min(#list, maxRows)
        local sigParts = table.create(maxRows)
        for i = 1, maxRows do
            local r = list[i]
            if type(r) == "table" then
                rowCallbacks[i] = r.onTap
                sigParts[i] = table.concat({
                    tostring(r.left or ""),
                    tostring(r.mid or ""),
                    tostring(r.right or ""),
                    tostring(r.sub or ""),
                    tostring(r.pct or ""),
                    tostring(r.color or ""),
                    r.active == true and "1" or "0",
                }, "|")
            else
                rowCallbacks[i] = nil
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            local activeCount = 0
            for i = 1, maxRows do
                local slot = rowSlots[i]
                local r = list[i]
                if type(r) == "table" then
                    activeCount = activeCount + 1
                    local hasColor = type(r.color) == "string" and r.color ~= ""
                    local col = hasColor and resolveSemanticColor(r.color, "F1F5F9") or Color3.fromHex("F1F5F9")
                    slot.left.Text = tostring(r.left or "")
                    slot.left.TextColor3 = col
                    slot.mid.Text = tostring(r.mid or "")
                    slot.right.Text = tostring(r.right or "")
                    local subStr = tostring(r.sub or "")
                    local hasSub = (rowHeight >= 26) and subStr ~= ""
                    slot.sub.Text = subStr
                    slot.sub.Visible = hasSub
                    slot.stripe.Visible = (r.active == true)
                    slot.stripe.BackgroundColor3 = hasColor and col or resolveSemanticColor("gold", "F5B82E")
                    local rawPct = tonumber(r.pct)
                    local validPct = showBars and type(rawPct) == "number" and rawPct == rawPct and math.abs(rawPct) ~= math.huge
                    if validPct then
                        local clamped = math.clamp(rawPct, 0, 100)
                        slot.track.Visible = true
                        slot.fill.Size = UDim2.new(clamped / 100, 0, 1, 0)
                        slot.fill.BackgroundColor3 = hasColor and col or resolveSemanticColor("gold", "F5B82E")
                    else
                        slot.track.Visible = false
                    end
                    slot.divider.Visible = (i < visCount)
                    slot.frame.Visible = true
                else
                    slot.frame.Visible = false
                end
            end
            if activeCount ~= lastVisibleCount then
                lastVisibleCount = activeCount
                local targetH = (activeCount > 0) and ((activeCount * rowHeight) + 6) or 0
                root.Size = UDim2.new(1, 0, 0, targetH)
                root.Visible = activeCount > 0
                resizeGroupContainer(box)
            end
        end)
    end
    function ctrl:destroy()
        for _, conn in ipairs(conns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        conns = {}
        rowCallbacks = {}
        elevateIdentity()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildSegmentedTabs(box, items, opts)
    opts = type(opts) == "table" and opts or {}
    local list = type(items) == "table" and items or {}
    local count = math.clamp(#list, 1, 6)
    local barHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.height, 24)), 20, 34)
    local gapPx = math.clamp(math.floor(sanitizeFiniteNumber(opts.gap, 3)), 2, 8)
    local onSelect = opts.onSelect
    local activeId = opts.activeId or (type(list[1]) == "table" and list[1].id or nil)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "VIEW: " .. tostring(activeId or "--"))
        local ctrl = {}
        function ctrl:setActive(id)
            activeId = id
            setFallbackLabelText(lbl, "VIEW: " .. tostring(activeId or "--"))
        end
        function ctrl:getActive()
            return activeId
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    elevateIdentity()
    local root = Instance.new("Frame")
    root.Name = "GenesisSegmentedTabs"
    root.Size = UDim2.new(1, 0, 0, barHeight)
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = container

    local rc = Instance.new("UICorner")
    rc.CornerRadius = UDim.new(0, 5)
    rc.Parent = root

    local rs = Instance.new("UIStroke")
    rs.Color = Color3.fromHex("222633")
    rs.Thickness = 1
    rs.Parent = root

    local rPad = Instance.new("UIPadding")
    rPad.PaddingLeft = UDim.new(0, 2)
    rPad.PaddingRight = UDim.new(0, 2)
    rPad.PaddingTop = UDim.new(0, 2)
    rPad.PaddingBottom = UDim.new(0, 2)
    rPad.Parent = root

    local slots = table.create(count)
    local conns = {}
    local boldFont = Font.fromEnum(Enum.Font.GothamBold)
    local frac = 1 / count
    local padRight = math.floor(((count - 1) * gapPx) / count)

    local function paintActive()
        local gold = resolveSemanticColor("gold", "F5B82E")
        for i = 1, count do
            local slot = slots[i]
            local isAct = (slot.id == activeId)
            slot.btn.BackgroundColor3 = isAct and Color3.fromHex("1C2232") or Color3.fromHex("0E1017")
            slot.btn.BackgroundTransparency = isAct and 0 or 1
            slot.btn.TextColor3 = isAct and gold or Color3.fromHex("94A3B8")
            slot.stroke.Color = isAct and gold or Color3.fromHex("252B3B")
            slot.stroke.Transparency = isAct and 0.15 or 1
        end
    end

    for i = 1, count do
        local spec = type(list[i]) == "table" and list[i] or { id = tostring(i), label = tostring(i) }
        local segId = spec.id
        local btn = Instance.new("TextButton")
        btn.Name = "Seg_" .. tostring(segId)
        btn.Size = UDim2.new(frac, -padRight, 1, 0)
        btn.Position = UDim2.new((i - 1) * frac, (i - 1) * (gapPx - padRight), 0, 0)
        btn.BackgroundColor3 = Color3.fromHex("0E1017")
        btn.BackgroundTransparency = 1
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.FontFace = boldFont
        btn.TextSize = 9
        btn.TextColor3 = Color3.fromHex("94A3B8")
        btn.TextTruncate = Enum.TextTruncate.AtEnd
        btn.TextWrapped = false
        btn.Text = tostring(spec.label or segId)
        btn.Parent = root

        local bc = Instance.new("UICorner")
        bc.CornerRadius = UDim.new(0, 4)
        bc.Parent = btn

        local bs = Instance.new("UIStroke")
        bs.Color = Color3.fromHex("252B3B")
        bs.Thickness = 1
        bs.Transparency = 1
        bs.Parent = btn

        table.insert(conns, btn.MouseButton1Click:Connect(function()
            elevateIdentity()
            if activeId ~= segId then
                activeId = segId
                paintActive()
            end
            if type(onSelect) == "function" then
                pcall(onSelect, segId)
            end
        end))

        slots[i] = { id = segId, btn = btn, stroke = bs }
    end

    paintActive()
    resizeGroupContainer(box)
    local ctrl = {}
    function ctrl:setActive(id)
        if activeId == id then
            return
        end
        activeId = id
        elevateIdentity()
        pcall(paintActive)
    end
    function ctrl:getActive()
        return activeId
    end
    function ctrl:destroy()
        for _, conn in ipairs(conns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        conns = {}
        elevateIdentity()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

local function buildPipelineBar(box, opts)
    opts = type(opts) == "table" and opts or {}
    local maxStages = math.clamp(math.floor(sanitizeFiniteNumber(opts.maxStages, 4)), 1, 6)
    local barHeight = math.clamp(math.floor(sanitizeFiniteNumber(opts.height, 24)), 20, 34)
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, "FLOW: Loading...")
        local lastSig = ""
        local ctrl = {}
        function ctrl:setStages(stages)
            local list = type(stages) == "table" and stages or {}
            local parts = {}
            local count = math.min(#list, maxStages)
            for i = 1, count do
                local st = list[i]
                if type(st) == "table" then
                    table.insert(parts, string.format("%s: %s", string.upper(tostring(st.tag or "")), tostring(st.value or "--")))
                end
            end
            local text = (#parts > 0) and table.concat(parts, " > ") or "FLOW: Idle"
            if text == lastSig then
                return
            end
            lastSig = text
            setFallbackLabelText(lbl, text)
        end
        function ctrl:destroy()
            lbl = nil
        end
        return ctrl
    end

    elevateIdentity()
    local root = Instance.new("Frame")
    root.Name = "GenesisPipelineBar"
    root.Size = UDim2.new(1, 0, 0, barHeight)
    root.BackgroundColor3 = Color3.fromHex("0E1017")
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = container

    local rc = Instance.new("UICorner")
    rc.CornerRadius = UDim.new(0, 5)
    rc.Parent = root

    local rs = Instance.new("UIStroke")
    rs.Color = Color3.fromHex("222633")
    rs.Thickness = 1
    rs.Parent = root

    local rPad = Instance.new("UIPadding")
    rPad.PaddingLeft = UDim.new(0, 5)
    rPad.PaddingRight = UDim.new(0, 5)
    rPad.Parent = root

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Horizontal
    layout.VerticalAlignment = Enum.VerticalAlignment.Center
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Padding = UDim.new(0, 2)
    layout.Parent = root

    local boldFont = Font.fromEnum(Enum.Font.GothamBold)
    local chevW = 8
    local stageSlots = table.create(maxStages)
    local stagePct = 1 / maxStages
    local chevDeduction = math.ceil(((maxStages - 1) * (chevW + 4)) / maxStages)

    for i = 1, maxStages do
        local stLbl = Instance.new("TextLabel")
        stLbl.Name = "Stage_" .. tostring(i)
        stLbl.Size = UDim2.new(stagePct, -chevDeduction, 1, 0)
        stLbl.BackgroundTransparency = 1
        stLbl.FontFace = boldFont
        stLbl.TextSize = 9
        stLbl.TextColor3 = Color3.fromHex("94A3B8")
        stLbl.TextXAlignment = Enum.TextXAlignment.Center
        stLbl.TextTruncate = Enum.TextTruncate.AtEnd
        stLbl.TextWrapped = false
        stLbl.LayoutOrder = (i * 2) - 1
        stLbl.Text = "--"
        stLbl.Parent = root

        local chev = nil
        if i < maxStages then
            chev = Instance.new("TextLabel")
            chev.Name = "Chev_" .. tostring(i)
            chev.Size = UDim2.new(0, chevW, 1, 0)
            chev.BackgroundTransparency = 1
            chev.FontFace = boldFont
            chev.TextSize = 9
            chev.TextColor3 = Color3.fromHex("475569")
            chev.TextXAlignment = Enum.TextXAlignment.Center
            chev.LayoutOrder = i * 2
            chev.Text = ">"
            chev.Parent = root
        end

        stageSlots[i] = { label = stLbl, chev = chev }
    end

    resizeGroupContainer(box)
    local lastSig = "__init__"
    local ctrl = {}
    function ctrl:setStages(stages)
        local list = type(stages) == "table" and stages or {}
        local count = math.min(#list, maxStages)
        local sigParts = table.create(maxStages)
        for i = 1, maxStages do
            local st = list[i]
            if type(st) == "table" then
                sigParts[i] = tostring(st.tag or "") .. "|" .. tostring(st.value or "") .. "|" .. tostring(st.color or "")
            else
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        elevateIdentity()
        pcall(function()
            for i = 1, maxStages do
                local slot = stageSlots[i]
                local st = list[i]
                if type(st) == "table" then
                    local col = resolveSemanticColor(st.color or "muted", "94A3B8")
                    local tag = string.upper(tostring(st.tag or ""))
                    local val = tostring(st.value or "--")
                    slot.label.Text = (tag ~= "") and (tag .. ": " .. val) or val
                    slot.label.TextColor3 = col
                    slot.label.Visible = true
                    if slot.chev then
                        slot.chev.Visible = i < count
                    end
                else
                    slot.label.Visible = false
                    if slot.chev then
                        slot.chev.Visible = false
                    end
                end
            end
        end)
    end
    function ctrl:destroy()
        elevateIdentity()
        pcall(function()
            if root and root.Parent then
                root:Destroy()
            end
            resizeGroupContainer(box)
        end)
    end
    return ctrl
end

-- ================= TACTICAL MINI-HUD BAR =================
local function attachMiniHudDrawer(bar, content, actionsFrame, barSizeLimit, getMaxW, conns, pill)
    local COLLAPSED_H = 44
    local DRAWER_H = 114
    local expanded = false

    local toggleBtn = Instance.new("TextButton")
    toggleBtn.Name = "DrawerToggleBtn"
    toggleBtn.Size = UDim2.fromOffset(22, 30)
    toggleBtn.BackgroundColor3 = Color3.fromHex("161923")
    toggleBtn.BorderSizePixel = 0
    toggleBtn.AutoButtonColor = false
    toggleBtn.Font = Enum.Font.GothamBold
    toggleBtn.TextSize = 10
    toggleBtn.TextColor3 = Color3.fromHex("F5B82E")
    toggleBtn.Text = "v"
    toggleBtn.LayoutOrder = 5
    toggleBtn.Parent = content

    local tCorner = Instance.new("UICorner")
    tCorner.CornerRadius = UDim.new(0, 5)
    tCorner.Parent = toggleBtn

    local tStroke = Instance.new("UIStroke")
    tStroke.Color = Color3.fromHex("252B3B")
    tStroke.Thickness = 1
    tStroke.Parent = toggleBtn

    local drawer = Instance.new("Frame")
    drawer.Name = "MiniHudDrawer"
    drawer.Size = UDim2.new(1, 0, 0, DRAWER_H)
    drawer.Position = UDim2.fromOffset(0, COLLAPSED_H)
    drawer.BackgroundColor3 = Color3.fromHex("0E1017")
    drawer.BorderSizePixel = 0
    drawer.ClipsDescendants = true
    drawer.Visible = false
    drawer.Parent = bar

    local topBorder = Instance.new("Frame")
    topBorder.Size = UDim2.new(1, 0, 0, 1)
    topBorder.BackgroundColor3 = Color3.fromHex("222633")
    topBorder.BorderSizePixel = 0
    topBorder.Parent = drawer

    local dPad = Instance.new("UIPadding")
    dPad.PaddingLeft = UDim.new(0, 10)
    dPad.PaddingRight = UDim.new(0, 10)
    dPad.PaddingTop = UDim.new(0, 6)
    dPad.PaddingBottom = UDim.new(0, 6)
    dPad.Parent = drawer

    local boldFont = Font.fromEnum(Enum.Font.GothamBold)
    local medFont = Font.fromEnum(DEFAULT_FONT_ENUM)

    local goalLbl = Instance.new("TextLabel")
    goalLbl.Size = UDim2.new(1, 0, 0, 13)
    goalLbl.Position = UDim2.fromOffset(0, 0)
    goalLbl.BackgroundTransparency = 1
    goalLbl.FontFace = boldFont
    goalLbl.TextSize = 10
    goalLbl.TextColor3 = Color3.fromHex("F5B82E")
    goalLbl.TextXAlignment = Enum.TextXAlignment.Left
    goalLbl.TextTruncate = Enum.TextTruncate.AtEnd
    goalLbl.Text = "Goal: --"
    goalLbl.Parent = drawer

    local dTrack = Instance.new("Frame")
    dTrack.Size = UDim2.new(1, 0, 0, 3)
    dTrack.Position = UDim2.fromOffset(0, 15)
    dTrack.BackgroundColor3 = Color3.fromHex("1E2433")
    dTrack.BorderSizePixel = 0
    dTrack.Parent = drawer
    local dFill = Instance.new("Frame")
    dFill.Size = UDim2.new(0, 0, 1, 0)
    dFill.BackgroundColor3 = Color3.fromHex("F5B82E")
    dFill.BorderSizePixel = 0
    dFill.Parent = dTrack

    local kpiRow = Instance.new("Frame")
    kpiRow.Size = UDim2.new(1, 0, 0, 14)
    kpiRow.Position = UDim2.fromOffset(0, 21)
    kpiRow.BackgroundTransparency = 1
    kpiRow.Parent = drawer
    local kpiLabels = table.create(3)
    for k = 1, 3 do
        local kl = Instance.new("TextLabel")
        kl.Size = UDim2.new(1 / 3, -2, 1, 0)
        kl.Position = UDim2.new((k - 1) / 3, 0, 0, 0)
        kl.BackgroundTransparency = 1
        kl.FontFace = medFont
        kl.TextSize = 9
        kl.TextColor3 = Color3.fromHex("CBD5E1")
        kl.TextXAlignment = (k == 1) and Enum.TextXAlignment.Left or ((k == 3) and Enum.TextXAlignment.Right or Enum.TextXAlignment.Center)
        kl.TextTruncate = Enum.TextTruncate.AtEnd
        kl.Text = "--"
        kl.Parent = kpiRow
        kpiLabels[k] = kl
    end

    local pipeLbl = Instance.new("TextLabel")
    pipeLbl.Size = UDim2.new(1, 0, 0, 12)
    pipeLbl.Position = UDim2.fromOffset(0, 37)
    pipeLbl.BackgroundTransparency = 1
    pipeLbl.FontFace = medFont
    pipeLbl.TextSize = 9
    pipeLbl.TextColor3 = Color3.fromHex("94A3B8")
    pipeLbl.TextXAlignment = Enum.TextXAlignment.Left
    pipeLbl.TextTruncate = Enum.TextTruncate.AtEnd
    pipeLbl.Text = "SURV: -- > GOAL: --"
    pipeLbl.Parent = drawer

    local modeGrid = Instance.new("Frame")
    modeGrid.Size = UDim2.new(1, 0, 0, 48)
    modeGrid.Position = UDim2.fromOffset(0, 52)
    modeGrid.BackgroundTransparency = 1
    modeGrid.Parent = drawer

    local modeSlots = table.create(4)
    local modeCallbacks = table.create(4)
    for m = 1, 4 do
        local rowIdx = math.floor((m - 1) / 2)
        local colIdx = (m - 1) % 2
        local btn = Instance.new("TextButton")
        btn.Name = "DrawerMode_" .. tostring(m)
        btn.Size = UDim2.new(0.5, -2, 0, 22)
        btn.Position = UDim2.new(colIdx * 0.5, colIdx * 2, 0, rowIdx * 26)
        btn.BackgroundColor3 = Color3.fromHex("141821")
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.FontFace = boldFont
        btn.TextSize = 9
        btn.TextColor3 = Color3.fromHex("F1F5F9")
        btn.TextTruncate = Enum.TextTruncate.AtEnd
        btn.Text = ""
        btn.Visible = false
        btn.Parent = modeGrid

        local mc = Instance.new("UICorner")
        mc.CornerRadius = UDim.new(0, 4)
        mc.Parent = btn
        local ms = Instance.new("UIStroke")
        ms.Color = Color3.fromHex("252B3B")
        ms.Thickness = 1
        ms.Parent = btn

        table.insert(conns, btn.MouseButton1Click:Connect(function()
            elevateIdentity()
            local cb = modeCallbacks[m]
            if type(cb) == "function" then
                pcall(cb)
            end
        end))
        modeSlots[m] = { button = btn, stroke = ms }
    end

    local function syncDrawerHeight()
        local maxW = getMaxW()
        local targetH = expanded and (COLLAPSED_H + DRAWER_H) or COLLAPSED_H
        barSizeLimit.MaxSize = Vector2.new(maxW, targetH + 4)
        bar.Size = UDim2.fromOffset(0, targetH)
        drawer.Visible = expanded
        toggleBtn.Text = expanded and "^" or "v"
        content.Size = UDim2.new(0, 0, 0, COLLAPSED_H - 3)
    end

    table.insert(conns, toggleBtn.MouseButton1Click:Connect(function()
        elevateIdentity()
        expanded = not expanded
        pcall(syncDrawerHeight)
    end))

    function pill:isDrawerOpen()
        return expanded == true
    end

    local lastDrawerSig = "__init__"
    function pill:setDrawerModes(modes)
        elevateIdentity()
        pcall(function()
            local list = type(modes) == "table" and modes or {}
            for m = 1, 4 do
                local spec = list[m]
                local slot = modeSlots[m]
                if type(spec) == "table" then
                    slot.button.Text = tostring(spec.label or "Mode")
                    slot.stroke.Color = spec.accent and resolveSemanticColor(spec.accent, "252B3B") or Color3.fromHex("252B3B")
                    modeCallbacks[m] = spec.onClick
                    slot.button.Visible = true
                else
                    slot.button.Visible = false
                    modeCallbacks[m] = nil
                end
            end
        end)
    end

    function pill:setDrawerData(data)
        local d = type(data) == "table" and data or {}
        local sig = table.concat({
            tostring(d.goalText or ""),
            tostring(d.progressPct or ""),
            tostring(d.kpi1 or ""),
            tostring(d.kpi2 or ""),
            tostring(d.kpi3 or ""),
            tostring(d.pipelineText or ""),
        }, "|")
        if sig == lastDrawerSig then
            return
        end
        lastDrawerSig = sig
        elevateIdentity()
        pcall(function()
            goalLbl.Text = tostring(d.goalText or "Goal: --")
            local pNum = tonumber(d.progressPct)
            local pct = (type(pNum) == "number" and pNum == pNum and math.abs(pNum) ~= math.huge) and math.clamp(pNum, 0, 100) or 0
            dFill.Size = UDim2.new(pct / 100, 0, 1, 0)
            kpiLabels[1].Text = tostring(d.kpi1 or "--")
            kpiLabels[2].Text = tostring(d.kpi2 or "--")
            kpiLabels[3].Text = tostring(d.kpi3 or "--")
            pipeLbl.Text = tostring(d.pipelineText or "")
        end)
    end

    return syncDrawerHeight
end

local function buildMiniHudPill(hub, text, _icon)
    local parentGui = CoreGui
    if type(gethui) == "function" then
        local okHui, hui = pcall(gethui)
        if okHui and hui then
            parentGui = hui
        end
    end

    local old = parentGui:FindFirstChild("GenesisMiniHud")
    if old then
        pcall(function()
            old:Destroy()
        end)
    end

    elevateIdentity()
    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisMiniHud"
    gui.DisplayOrder = 50
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Parent = parentGui

    local bar = Instance.new("Frame")
    bar.Name = "MiniHudBar"
    bar.Size = UDim2.fromOffset(0, 44)
    bar.AutomaticSize = Enum.AutomaticSize.X
    bar.AnchorPoint = Vector2.new(0.5, 0)
    bar.Position = UDim2.new(0.5, 0, 0, 10)
    bar.BackgroundColor3 = Color3.fromHex("0B0C10")
    bar.BorderSizePixel = 0
    bar.Active = true
    bar.ClipsDescendants = true
    bar.Parent = gui

    local barSizeLimit = Instance.new("UISizeConstraint")
    barSizeLimit.MinSize = Vector2.new(180, 44)
    local function getMiniHudMaxW()
        local ws = game:GetService("Workspace")
        local cam = ws and ws.CurrentCamera
        local vpX = (cam and cam.ViewportSize and cam.ViewportSize.X) or 960
        return math.max(260, math.floor(vpX - 24))
    end
    local function updateMiniHudMaxWidth()
        barSizeLimit.MaxSize = Vector2.new(getMiniHudMaxW(), math.max(48, barSizeLimit.MaxSize.Y))
    end
    updateMiniHudMaxWidth()
    barSizeLimit.Parent = bar

    local barCorner = Instance.new("UICorner")
    barCorner.CornerRadius = UDim.new(0, 8)
    barCorner.Parent = bar

    local barStroke = Instance.new("UIStroke")
    barStroke.Color = Color3.fromHex("222633")
    barStroke.Thickness = 1.4
    barStroke.Parent = bar

    local content = Instance.new("Frame")
    content.Size = UDim2.new(0, 0, 1, -3)
    content.AutomaticSize = Enum.AutomaticSize.X
    content.BackgroundTransparency = 1
    content.Parent = bar

    local pad = Instance.new("UIPadding")
    pad.PaddingLeft = UDim.new(0, 10)
    pad.PaddingRight = UDim.new(0, 10)
    pad.Parent = content

    local rowLayout = Instance.new("UIListLayout")
    rowLayout.FillDirection = Enum.FillDirection.Horizontal
    rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
    rowLayout.Padding = UDim.new(0, 8)
    rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
    rowLayout.Parent = content

    local statusDot = Instance.new("Frame")
    statusDot.Size = UDim2.fromOffset(8, 8)
    statusDot.BackgroundColor3 = Color3.fromHex("34D399")
    statusDot.BorderSizePixel = 0
    statusDot.LayoutOrder = 1
    statusDot.Parent = content
    local dotCorner = Instance.new("UICorner")
    dotCorner.CornerRadius = UDim.new(1, 0)
    dotCorner.Parent = statusDot

    local logoAsset = resolveGenesisLogo()
    if type(logoAsset) == "string" and logoAsset ~= "zap" then
        local logoImg = Instance.new("ImageLabel")
        logoImg.Size = UDim2.fromOffset(18, 18)
        logoImg.BackgroundTransparency = 1
        logoImg.Image = logoAsset
        logoImg.ScaleType = Enum.ScaleType.Fit
        logoImg.LayoutOrder = 2
        logoImg.Parent = content
    end

    local textCol = Instance.new("Frame")
    textCol.Size = UDim2.new(0, 0, 1, 0)
    textCol.AutomaticSize = Enum.AutomaticSize.X
    textCol.BackgroundTransparency = 1
    textCol.LayoutOrder = 3
    textCol.Parent = content

    local textLayout = Instance.new("UIListLayout")
    textLayout.FillDirection = Enum.FillDirection.Vertical
    textLayout.VerticalAlignment = Enum.VerticalAlignment.Center
    textLayout.Padding = UDim.new(0, 1)
    textLayout.SortOrder = Enum.SortOrder.LayoutOrder
    textLayout.Parent = textCol

    local line1Label = Instance.new("TextLabel")
    line1Label.Size = UDim2.fromOffset(0, 15)
    line1Label.AutomaticSize = Enum.AutomaticSize.X
    line1Label.BackgroundTransparency = 1
    line1Label.Font = Enum.Font.GothamBold
    line1Label.TextSize = 12
    line1Label.TextColor3 = Color3.fromHex("F1F5F9")
    line1Label.TextXAlignment = Enum.TextXAlignment.Left
    line1Label.RichText = true
    line1Label.LayoutOrder = 1
    line1Label.Text = tostring(text or "GENESIS")
    line1Label.Parent = textCol

    local line2Label = Instance.new("TextLabel")
    line2Label.Size = UDim2.fromOffset(0, 13)
    line2Label.AutomaticSize = Enum.AutomaticSize.X
    line2Label.BackgroundTransparency = 1
    line2Label.Font = Enum.Font.Gotham
    line2Label.TextSize = 10
    line2Label.TextColor3 = Color3.fromHex("94A3B8")
    line2Label.TextXAlignment = Enum.TextXAlignment.Left
    line2Label.RichText = true
    line2Label.LayoutOrder = 2
    line2Label.Visible = false
    line2Label.Text = ""
    line2Label.Parent = textCol

    local actionsFrame = Instance.new("Frame")
    actionsFrame.Size = UDim2.fromOffset(0, 30)
    actionsFrame.AutomaticSize = Enum.AutomaticSize.X
    actionsFrame.BackgroundTransparency = 1
    actionsFrame.Visible = false
    actionsFrame.LayoutOrder = 4
    actionsFrame.Parent = content

    local actionsLayout = Instance.new("UIListLayout")
    actionsLayout.FillDirection = Enum.FillDirection.Horizontal
    actionsLayout.VerticalAlignment = Enum.VerticalAlignment.Center
    actionsLayout.Padding = UDim.new(0, 6)
    actionsLayout.SortOrder = Enum.SortOrder.LayoutOrder
    actionsLayout.Parent = actionsFrame

    local MAX_QUICK_ACTIONS = 4
    local CONFIRM_WINDOW_SEC = 1.8
    local actionSlots = table.create(MAX_QUICK_ACTIONS)
    local actionCallbacks = table.create(MAX_QUICK_ACTIONS)
    local actionConfirmFlags = table.create(MAX_QUICK_ACTIONS)
    local actionBaseLabels = table.create(MAX_QUICK_ACTIONS)
    local actionBaseColors = table.create(MAX_QUICK_ACTIONS)
    local actionArmedTokens = table.create(MAX_QUICK_ACTIONS)
    local conns = {}
    local camConn = nil
    pcall(function()
        local ws = game:GetService("Workspace")
        local cam = ws and ws.CurrentCamera
        if cam then
            camConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(updateMiniHudMaxWidth)
            table.insert(conns, camConn)
        end
    end)

    for i = 1, MAX_QUICK_ACTIONS do
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.fromOffset(0, 30)
        btn.AutomaticSize = Enum.AutomaticSize.X
        btn.BackgroundColor3 = Color3.fromHex("161923")
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Font = Enum.Font.GothamBold
        btn.TextSize = 10
        btn.TextColor3 = Color3.fromHex("F1F5F9")
        btn.Visible = false
        btn.LayoutOrder = i
        btn.Parent = actionsFrame

        local bPad = Instance.new("UIPadding")
        bPad.PaddingLeft = UDim.new(0, 8)
        bPad.PaddingRight = UDim.new(0, 8)
        bPad.Parent = btn

        local bCorner = Instance.new("UICorner")
        bCorner.CornerRadius = UDim.new(0, 5)
        bCorner.Parent = btn

        local bStroke = Instance.new("UIStroke")
        bStroke.Color = Color3.fromHex("222633")
        bStroke.Thickness = 1
        bStroke.Parent = btn

        actionSlots[i] = { button = btn, stroke = bStroke }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            elevateIdentity()
            local cb = actionCallbacks[i]
            if type(cb) ~= "function" then
                return
            end
            if actionConfirmFlags[i] == true then
                local armedTok = actionArmedTokens[i]
                if armedTok == nil then
                    local tok = os.clock()
                    actionArmedTokens[i] = tok
                    btn.Text = "Sure?"
                    bStroke.Color = resolveSemanticColor("gold", "F5B82E")
                    task.delay(CONFIRM_WINDOW_SEC, function()
                        if actionArmedTokens[i] == tok then
                            actionArmedTokens[i] = nil
                            elevateIdentity()
                            pcall(function()
                                btn.Text = tostring(actionBaseLabels[i] or "Act")
                                bStroke.Color = actionBaseColors[i] or Color3.fromHex("222633")
                            end)
                        end
                    end)
                    return
                end
                actionArmedTokens[i] = nil
                btn.Text = tostring(actionBaseLabels[i] or "Act")
                bStroke.Color = actionBaseColors[i] or Color3.fromHex("222633")
            end
            pcall(cb)
        end))
    end

    local progTrack = Instance.new("Frame")
    progTrack.Size = UDim2.new(1, 0, 0, 3)
    progTrack.Position = UDim2.new(0, 0, 1, -3)
    progTrack.BackgroundColor3 = Color3.fromHex("1A1D27")
    progTrack.BorderSizePixel = 0
    progTrack.Visible = false
    progTrack.Parent = bar

    local progFill = Instance.new("Frame")
    progFill.Size = UDim2.new(0, 0, 1, 0)
    progFill.BackgroundColor3 = Color3.new(1, 1, 1)
    progFill.BorderSizePixel = 0
    progFill.Parent = progTrack

    local progGrad = Instance.new("UIGradient")
    progGrad.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromHex("F5B82E")),
        ColorSequenceKeypoint.new(1, Color3.fromHex("FDE68A")),
    })
    progGrad.Parent = progFill

    local dragging = false
    local dragMoved = false
    local dragStartPos = nil
    local barStartPos = nil

    table.insert(conns, bar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragMoved = false
            dragStartPos = input.Position
            barStartPos = bar.Position
        end
    end))

    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if not dragging then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
            local delta = input.Position - dragStartPos
            if math.abs(delta.X) >= 6 or math.abs(delta.Y) >= 6 then
                dragMoved = true
            end
            bar.Position = UDim2.new(
                barStartPos.X.Scale,
                barStartPos.X.Offset + delta.X,
                barStartPos.Y.Scale,
                barStartPos.Y.Offset + delta.Y
            )
        end
    end))

    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        if not dragging then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
            if not dragMoved and hub and hub.Library and type(hub.Library.Toggle) == "function" then
                pcall(function()
                    hub.Library:Toggle()
                end)
            end
        end
    end))

    local pill = {
        raw = bar,
        screenGui = gui,
    }
    local syncDrawerHeight = attachMiniHudDrawer(bar, content, actionsFrame, barSizeLimit, getMiniHudMaxW, conns, pill)
    syncDrawerHeight()
    function pill:setText(line1, line2)
        elevateIdentity()
        pcall(function()
            line1Label.Text = tostring(line1 or "")
            if type(line2) == "string" and #line2 > 0 then
                line2Label.Text = line2
                line2Label.Visible = true
            else
                line2Label.Text = ""
                line2Label.Visible = false
            end
        end)
    end
    function pill:setStatus(state)
        elevateIdentity()
        pcall(function()
            local col = resolveSemanticColor(state or "idle", "64748B")
            statusDot.BackgroundColor3 = col
            barStroke.Color = col:Lerp(Color3.fromHex("222633"), 0.55)
        end)
    end
    function pill:setProgress(pct)
        elevateIdentity()
        pcall(function()
            if pct == nil then
                progTrack.Visible = false
                return
            end
            local num = tonumber(pct)
            if type(num) ~= "number" or num ~= num or math.abs(num) == math.huge then
                progTrack.Visible = false
                return
            end
            local clamped = math.clamp(num, 0, 100)
            progTrack.Visible = true
            progFill.Size = UDim2.new(clamped / 100, 0, 1, 0)
        end)
    end
    function pill:setQuickActions(actions)
        elevateIdentity()
        pcall(function()
            local list = type(actions) == "table" and actions or {}
            local anyVisible = false
            for i = 1, MAX_QUICK_ACTIONS do
                local spec = list[i]
                local slot = actionSlots[i]
                if type(spec) == "table" then
                    local baseLbl = tostring(spec.label or "Act")
                    local col = spec.accent and resolveSemanticColor(spec.accent, "222633") or Color3.fromHex("222633")
                    actionBaseLabels[i] = baseLbl
                    actionBaseColors[i] = col
                    actionConfirmFlags[i] = spec.confirm == true
                    actionArmedTokens[i] = nil
                    slot.button.Text = baseLbl
                    slot.stroke.Color = col
                    actionCallbacks[i] = spec.onClick
                    slot.button.Visible = true
                    anyVisible = true
                else
                    slot.button.Visible = false
                    actionCallbacks[i] = nil
                    actionConfirmFlags[i] = false
                    actionArmedTokens[i] = nil
                end
            end
            actionsFrame.Visible = anyVisible
        end)
    end
    function pill:setVisible(vis)
        elevateIdentity()
        pcall(function()
            local want = vis == true
            bar.Visible = want
        end)
    end
    function pill:destroy()
        for _, conn in ipairs(conns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        conns = {}
        pcall(function()
            if gui and gui.Parent then
                gui:Destroy()
            end
        end)
    end
    return pill
end

-- ================= OLED AFK COMMAND SCREEN =================
local function getOverlayParentGui()
    local parentGui = CoreGui
    if type(gethui) == "function" then
        local okHui, hui = pcall(gethui)
        if okHui and hui then
            parentGui = hui
        end
    end
    return parentGui
end

local function buildAfkOverlay(hub, opts)
    opts = type(opts) == "table" and opts or {}
    local parentGui = getOverlayParentGui()
    local old = parentGui:FindFirstChild("GenesisAfkOverlay")
    if old then
        pcall(function()
            old:Destroy()
        end)
    end

    elevateIdentity()
    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisAfkOverlay"
    gui.DisplayOrder = 40
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = parentGui

    local bg = Instance.new("Frame")
    bg.Name = "MatteBackdrop"
    bg.Size = UDim2.fromScale(1, 1)
    bg.BackgroundColor3 = Color3.fromHex("050608")
    bg.BorderSizePixel = 0
    bg.Parent = gui

    local card = Instance.new("Frame")
    card.Name = "SovereignCard"
    card.Size = UDim2.new(0.92, 0, 0, 0)
    card.AutomaticSize = Enum.AutomaticSize.Y
    card.AnchorPoint = Vector2.new(0.5, 0.5)
    card.Position = UDim2.fromScale(0.5, 0.5)
    card.BackgroundColor3 = Color3.fromHex("0B0D14")
    card.BorderSizePixel = 0
    card.ClipsDescendants = true
    card.Parent = bg

    local cardLimit = Instance.new("UISizeConstraint")
    cardLimit.MinSize = Vector2.new(280, 220)
    cardLimit.MaxSize = Vector2.new(520, 480)
    cardLimit.Parent = card

    local cardLayout = Instance.new("UIListLayout")
    cardLayout.FillDirection = Enum.FillDirection.Vertical
    cardLayout.SortOrder = Enum.SortOrder.LayoutOrder
    cardLayout.Parent = card

    local cardCorner = Instance.new("UICorner")
    cardCorner.CornerRadius = UDim.new(0, 12)
    cardCorner.Parent = card

    local cardStroke = Instance.new("UIStroke")
    cardStroke.Color = Color3.fromHex("252B3B")
    cardStroke.Thickness = 1
    cardStroke.Parent = card

    local goldAccent = Instance.new("Frame")
    goldAccent.Name = "AccentLine"
    goldAccent.Size = UDim2.new(1, 0, 0, 2)
    goldAccent.BackgroundColor3 = Color3.fromHex("F5B82E")
    goldAccent.BorderSizePixel = 0
    goldAccent.LayoutOrder = 1
    goldAccent.Parent = card

    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, 0, 0, 0)
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.BackgroundTransparency = 1
    body.LayoutOrder = 2
    body.Parent = card

    local bodyLayout = Instance.new("UIListLayout")
    bodyLayout.FillDirection = Enum.FillDirection.Vertical
    bodyLayout.Padding = UDim.new(0, 6)
    bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
    bodyLayout.Parent = body

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 16)
    pad.PaddingBottom = UDim.new(0, 16)
    pad.PaddingLeft = UDim.new(0, 20)
    pad.PaddingRight = UDim.new(0, 20)
    pad.Parent = body

    local topRow = Instance.new("Frame")
    topRow.Size = UDim2.new(1, 0, 0, 28)
    topRow.BackgroundTransparency = 1
    topRow.LayoutOrder = 1
    topRow.Parent = body

    local logoAsset = resolveGenesisLogo()
    local titleOffset = 0
    if type(logoAsset) == "string" and logoAsset ~= "zap" then
        local logoImg = Instance.new("ImageLabel")
        logoImg.Size = UDim2.fromOffset(22, 22)
        logoImg.AnchorPoint = Vector2.new(0, 0.5)
        logoImg.Position = UDim2.new(0, 0, 0.5, 0)
        logoImg.BackgroundTransparency = 1
        logoImg.Image = logoAsset
        logoImg.ScaleType = Enum.ScaleType.Fit
        logoImg.Parent = topRow
        titleOffset = 30
    end

    local brandLabel = Instance.new("TextLabel")
    brandLabel.Size = UDim2.new(1, -(titleOffset + 98), 1, 0)
    brandLabel.Position = UDim2.fromOffset(titleOffset, 0)
    brandLabel.BackgroundTransparency = 1
    brandLabel.Font = Enum.Font.GothamBold
    brandLabel.TextSize = 15
    brandLabel.TextColor3 = Color3.fromHex("F1F5F9")
    brandLabel.TextXAlignment = Enum.TextXAlignment.Left
    brandLabel.TextTruncate = Enum.TextTruncate.AtEnd
    brandLabel.Text = tostring(opts.title or "GENESIS HUB")
    brandLabel.Parent = topRow

    local keyBadgeFrame = Instance.new("Frame")
    keyBadgeFrame.Size = UDim2.fromOffset(0, 22)
    keyBadgeFrame.AutomaticSize = Enum.AutomaticSize.X
    keyBadgeFrame.AnchorPoint = Vector2.new(1, 0.5)
    keyBadgeFrame.Position = UDim2.new(1, -98, 0.5, 0)
    keyBadgeFrame.BackgroundColor3 = Color3.fromHex("151924")
    keyBadgeFrame.BorderSizePixel = 0
    keyBadgeFrame.Visible = false
    keyBadgeFrame.Parent = topRow
    local keyBadgePad = Instance.new("UIPadding")
    keyBadgePad.PaddingLeft = UDim.new(0, 6)
    keyBadgePad.PaddingRight = UDim.new(0, 6)
    keyBadgePad.Parent = keyBadgeFrame
    local keyBadgeCorner = Instance.new("UICorner")
    keyBadgeCorner.CornerRadius = UDim.new(0, 5)
    keyBadgeCorner.Parent = keyBadgeFrame
    local keyBadgeStroke = Instance.new("UIStroke")
    keyBadgeStroke.Color = Color3.fromHex("34D399")
    keyBadgeStroke.Thickness = 1
    keyBadgeStroke.Transparency = 0.25
    keyBadgeStroke.Parent = keyBadgeFrame
    local keyBadgeLabel = Instance.new("TextLabel")
    keyBadgeLabel.Size = UDim2.fromOffset(0, 22)
    keyBadgeLabel.AutomaticSize = Enum.AutomaticSize.X
    keyBadgeLabel.BackgroundTransparency = 1
    keyBadgeLabel.Font = Enum.Font.GothamBold
    keyBadgeLabel.TextSize = 10
    keyBadgeLabel.TextColor3 = Color3.fromHex("34D399")
    keyBadgeLabel.Text = ""
    keyBadgeLabel.Parent = keyBadgeFrame

    local badgeFrame = Instance.new("Frame")
    badgeFrame.Size = UDim2.fromOffset(92, 22)
    badgeFrame.AnchorPoint = Vector2.new(1, 0.5)
    badgeFrame.Position = UDim2.new(1, 0, 0.5, 0)
    badgeFrame.BackgroundColor3 = Color3.fromHex("151924")
    badgeFrame.BorderSizePixel = 0
    badgeFrame.Parent = topRow
    local badgeCorner = Instance.new("UICorner")
    badgeCorner.CornerRadius = UDim.new(0, 5)
    badgeCorner.Parent = badgeFrame
    local badgeStroke = Instance.new("UIStroke")
    badgeStroke.Color = Color3.fromHex("34D399")
    badgeStroke.Thickness = 1
    badgeStroke.Transparency = 0.25
    badgeStroke.Parent = badgeFrame
    local badgeLabel = Instance.new("TextLabel")
    badgeLabel.Size = UDim2.fromScale(1, 1)
    badgeLabel.BackgroundTransparency = 1
    badgeLabel.Font = Enum.Font.GothamBold
    badgeLabel.TextSize = 10
    badgeLabel.TextColor3 = Color3.fromHex("34D399")
    badgeLabel.Text = "[ACTIVE]"
    badgeLabel.Parent = badgeFrame

    local modeLabel = Instance.new("TextLabel")
    modeLabel.Size = UDim2.new(1, 0, 0, 24)
    modeLabel.BackgroundTransparency = 1
    modeLabel.Font = Enum.Font.GothamBold
    modeLabel.TextSize = 19
    modeLabel.TextColor3 = Color3.fromHex("F8FAFC")
    modeLabel.TextXAlignment = Enum.TextXAlignment.Left
    modeLabel.TextTruncate = Enum.TextTruncate.AtEnd
    modeLabel.LayoutOrder = 2
    modeLabel.Text = "Idle"
    modeLabel.Parent = body

    local subLineLabel = Instance.new("TextLabel")
    subLineLabel.Size = UDim2.new(1, 0, 0, 16)
    subLineLabel.BackgroundTransparency = 1
    subLineLabel.Font = Enum.Font.Gotham
    subLineLabel.TextSize = 12
    subLineLabel.TextColor3 = Color3.fromHex("94A3B8")
    subLineLabel.TextXAlignment = Enum.TextXAlignment.Left
    subLineLabel.TextTruncate = Enum.TextTruncate.AtEnd
    subLineLabel.LayoutOrder = 3
    subLineLabel.Text = "Zone: None"
    subLineLabel.Parent = body

    local traceLabel = Instance.new("TextLabel")
    traceLabel.Size = UDim2.new(1, 0, 0, 16)
    traceLabel.BackgroundTransparency = 1
    traceLabel.Font = Enum.Font.GothamMedium
    traceLabel.TextSize = 11
    traceLabel.TextColor3 = Color3.fromHex("F5B82E")
    traceLabel.TextXAlignment = Enum.TextXAlignment.Left
    traceLabel.TextTruncate = Enum.TextTruncate.AtEnd
    traceLabel.LayoutOrder = 4
    traceLabel.Text = "Trace: Waiting"
    traceLabel.Parent = body

    local progBox = Instance.new("Frame")
    progBox.Size = UDim2.new(1, 0, 0, 34)
    progBox.BackgroundTransparency = 1
    progBox.ClipsDescendants = true
    progBox.LayoutOrder = 5
    progBox.Parent = body

    local goalLeftLabel = Instance.new("TextLabel")
    goalLeftLabel.Size = UDim2.new(0.54, -4, 0, 16)
    goalLeftLabel.BackgroundTransparency = 1
    goalLeftLabel.Font = Enum.Font.GothamBold
    goalLeftLabel.TextSize = 11
    goalLeftLabel.TextColor3 = Color3.fromHex("CBD5E1")
    goalLeftLabel.TextXAlignment = Enum.TextXAlignment.Left
    goalLeftLabel.TextTruncate = Enum.TextTruncate.AtEnd
    goalLeftLabel.TextWrapped = false
    goalLeftLabel.ClipsDescendants = true
    goalLeftLabel.Text = "Active Goal"
    goalLeftLabel.Parent = progBox

    local goalRightLabel = Instance.new("TextLabel")
    goalRightLabel.Size = UDim2.new(0.46, 0, 0, 16)
    goalRightLabel.Position = UDim2.new(0.54, 0, 0, 0)
    goalRightLabel.BackgroundTransparency = 1
    goalRightLabel.Font = Enum.Font.GothamMedium
    goalRightLabel.TextSize = 11
    goalRightLabel.TextColor3 = Color3.fromHex("94A3B8")
    goalRightLabel.TextXAlignment = Enum.TextXAlignment.Right
    goalRightLabel.TextTruncate = Enum.TextTruncate.AtEnd
    goalRightLabel.TextWrapped = false
    goalRightLabel.ClipsDescendants = true
    goalRightLabel.Text = "0% | ETA ?"
    goalRightLabel.Parent = progBox

    local track = Instance.new("Frame")
    track.Size = UDim2.new(1, 0, 0, 9)
    track.Position = UDim2.fromOffset(0, 20)
    track.BackgroundColor3 = Color3.fromHex("161B26")
    track.BorderSizePixel = 0
    track.ClipsDescendants = true
    track.Parent = progBox
    local trackCorner = Instance.new("UICorner")
    trackCorner.CornerRadius = UDim.new(0, 5)
    trackCorner.Parent = track

    local fill = Instance.new("Frame")
    fill.Size = UDim2.new(0, 0, 1, 0)
    fill.BackgroundColor3 = Color3.new(1, 1, 1)
    fill.BorderSizePixel = 0
    fill.Parent = track
    local fillCorner = Instance.new("UICorner")
    fillCorner.CornerRadius = UDim.new(0, 5)
    fillCorner.Parent = fill
    local fillGrad = Instance.new("UIGradient")
    fillGrad.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromHex("F5B82E")),
        ColorSequenceKeypoint.new(1, Color3.fromHex("34D399")),
    })
    fillGrad.Parent = fill

    local kpiRow = Instance.new("Frame")
    kpiRow.Size = UDim2.new(1, 0, 0, 0)
    kpiRow.AutomaticSize = Enum.AutomaticSize.Y
    kpiRow.BackgroundTransparency = 1
    kpiRow.LayoutOrder = 6
    kpiRow.Parent = body

    local function makeKpiCol(titleStr, colIdx)
        local box = Instance.new("Frame")
        box.Size = UDim2.new(1 / 3, -6, 0, 0)
        box.AutomaticSize = Enum.AutomaticSize.Y
        box.Position = UDim2.new((colIdx - 1) / 3, (colIdx - 1) * 3, 0, 0)
        box.BackgroundColor3 = Color3.fromHex("10131C")
        box.BorderSizePixel = 0
        box.Parent = kpiRow
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, 6)
        c.Parent = box
        local s = Instance.new("UIStroke")
        s.Color = Color3.fromHex("1E2433")
        s.Thickness = 1
        s.Parent = box
        local p = Instance.new("UIPadding")
        p.PaddingTop = UDim.new(0, 6)
        p.PaddingBottom = UDim.new(0, 6)
        p.PaddingLeft = UDim.new(0, 6)
        p.PaddingRight = UDim.new(0, 6)
        p.Parent = box
        local lay = Instance.new("UIListLayout")
        lay.FillDirection = Enum.FillDirection.Vertical
        lay.Padding = UDim.new(0, 2)
        lay.SortOrder = Enum.SortOrder.LayoutOrder
        lay.Parent = box
        local t = Instance.new("TextLabel")
        t.Size = UDim2.new(1, 0, 0, 14)
        t.BackgroundTransparency = 1
        t.Font = Enum.Font.GothamBold
        t.TextSize = 10
        t.TextColor3 = Color3.fromHex("64748B")
        t.TextXAlignment = Enum.TextXAlignment.Left
        t.LayoutOrder = 1
        t.Text = titleStr
        t.Parent = box
        local v = Instance.new("TextLabel")
        v.Size = UDim2.new(1, 0, 0, 0)
        v.AutomaticSize = Enum.AutomaticSize.Y
        v.BackgroundTransparency = 1
        v.Font = Enum.Font.GothamMedium
        v.TextSize = 11
        v.TextColor3 = Color3.fromHex("E2E8F0")
        v.TextXAlignment = Enum.TextXAlignment.Left
        v.TextYAlignment = Enum.TextYAlignment.Top
        v.TextWrapped = true
        v.LayoutOrder = 2
        v.Text = "--"
        v.Parent = box
        return v
    end

    local kpiRateVal = makeKpiCol("LIVE RATE", 1)
    local kpiGainVal = makeKpiCol("SESSION GAINS", 2)
    local kpiSysVal = makeKpiCol("HEALTH / SYSTEM", 3)

    local btnBar = Instance.new("Frame")
    btnBar.Size = UDim2.new(1, 0, 0, 36)
    btnBar.BackgroundTransparency = 1
    btnBar.LayoutOrder = 7
    btnBar.Parent = body

    local wakeBtn = Instance.new("TextButton")
    wakeBtn.Size = UDim2.new(0.58, -5, 1, 0)
    wakeBtn.BackgroundColor3 = Color3.fromHex("F5B82E")
    wakeBtn.BorderSizePixel = 0
    wakeBtn.AutoButtonColor = false
    wakeBtn.Font = Enum.Font.GothamBold
    wakeBtn.TextSize = 12
    wakeBtn.TextColor3 = Color3.fromHex("090B0F")
    wakeBtn.Text = "Wake 3D / Close Overlay"
    wakeBtn.Parent = btnBar
    local wakeCorner = Instance.new("UICorner")
    wakeCorner.CornerRadius = UDim.new(0, 7)
    wakeCorner.Parent = wakeBtn

    local pauseBtn = Instance.new("TextButton")
    pauseBtn.Size = UDim2.new(0.42, -5, 1, 0)
    pauseBtn.Position = UDim2.new(0.58, 5, 0, 0)
    pauseBtn.BackgroundColor3 = Color3.fromHex("161B26")
    pauseBtn.BorderSizePixel = 0
    pauseBtn.AutoButtonColor = false
    pauseBtn.Font = Enum.Font.GothamBold
    pauseBtn.TextSize = 12
    pauseBtn.TextColor3 = Color3.fromHex("F1F5F9")
    pauseBtn.Text = "Pause / Resume"
    pauseBtn.Parent = btnBar
    local pauseCorner = Instance.new("UICorner")
    pauseCorner.CornerRadius = UDim.new(0, 7)
    pauseCorner.Parent = pauseBtn
    local pauseStroke = Instance.new("UIStroke")
    pauseStroke.Color = Color3.fromHex("2A3142")
    pauseStroke.Thickness = 1
    pauseStroke.Parent = pauseBtn

    local lastKeyBadgeSig = ""
    local conns = {}
    local ctrl = {
        screenGui = gui,
    }
    function ctrl:setKeyBadge(text, color)
        local txt = tostring(text or "")
        local sig = txt .. "|" .. tostring(color or "")
        if sig == lastKeyBadgeSig then
            return
        end
        lastKeyBadgeSig = sig
        elevateIdentity()
        pcall(function()
            if #txt == 0 then
                keyBadgeFrame.Visible = false
                keyBadgeLabel.Text = ""
                brandLabel.Size = UDim2.new(1, -(titleOffset + 98), 1, 0)
                return
            end
            local col = resolveSemanticColor(color or "active", "34D399")
            keyBadgeLabel.Text = txt
            keyBadgeLabel.TextColor3 = col
            keyBadgeStroke.Color = col
            keyBadgeFrame.Visible = true
            brandLabel.Size = UDim2.new(1, -(titleOffset + 180), 1, 0)
        end)
    end
    function ctrl:setVisible(vis)
        elevateIdentity()
        pcall(function()
            gui.Enabled = vis == true
        end)
    end
    function ctrl:isVisible()
        elevateIdentity()
        local ok, vis = pcall(function()
            return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
        end)
        return ok and vis == true
    end
    function ctrl:update(data)
        if type(data) ~= "table" then
            return
        end
        elevateIdentity()
        pcall(function()
            local statusState = tostring(data.statusState or "active")
            local statusTag = tostring(data.statusTag or "ACTIVE")
            if string.sub(statusTag, 1, 1) ~= "[" then
                statusTag = "[" .. statusTag .. "]"
            end
            local col = resolveSemanticColor(statusState, "34D399")
            badgeLabel.Text = statusTag
            badgeLabel.TextColor3 = col
            badgeStroke.Color = col
            goldAccent.BackgroundColor3 = col

            if data.mode ~= nil then
                modeLabel.Text = tostring(data.mode)
            end
            if data.zoneLine ~= nil then
                subLineLabel.Text = tostring(data.zoneLine)
            end
            if data.trace ~= nil then
                traceLabel.Text = tostring(data.trace)
            end
            if data.goalLabel ~= nil then
                goalLeftLabel.Text = tostring(data.goalLabel)
            end
            local pct = math.clamp(sanitizeFiniteNumber(data.progressPct, 0), 0, 100)
            local etaStr = tostring(data.etaText or "?")
            goalRightLabel.Text = string.format("%.0f%% | ETA %s", pct, etaStr)
            fill.Size = UDim2.new(pct / 100, 0, 1, 0)

            if data.rateText ~= nil then
                kpiRateVal.Text = tostring(data.rateText)
            end
            if data.gainsText ~= nil then
                kpiGainVal.Text = tostring(data.gainsText)
            end
            if data.sysText ~= nil then
                kpiSysVal.Text = tostring(data.sysText)
            end
            if data.isPaused ~= nil then
                pauseBtn.Text = data.isPaused == true and "Resume Loops" or "Pause Loops"
            end
        end)
    end
    function ctrl:destroy()
        for _, c in ipairs(conns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        conns = {}
        pcall(function()
            if gui and gui.Parent then
                gui:Destroy()
            end
        end)
    end

    table.insert(conns, wakeBtn.MouseButton1Click:Connect(function()
        ctrl:setVisible(false)
        if type(opts.onWake) == "function" then
            pcall(opts.onWake)
        end
    end))
    table.insert(conns, pauseBtn.MouseButton1Click:Connect(function()
        if type(opts.onTogglePause) == "function" then
            pcall(opts.onTogglePause)
        end
    end))

    return ctrl
end

-- ================= QUICK COMMAND PALETTE =================
local function buildCommandPalette(hub, opts)
    opts = type(opts) == "table" and opts or {}
    local parentGui = getOverlayParentGui()
    local old = parentGui:FindFirstChild("GenesisCommandPalette")
    if old then
        pcall(function()
            old:Destroy()
        end)
    end

    elevateIdentity()
    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisCommandPalette"
    gui.DisplayOrder = 950
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = parentGui

    local backdrop = Instance.new("TextButton")
    backdrop.Name = "Backdrop"
    backdrop.Size = UDim2.fromScale(1, 1)
    backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
    backdrop.BackgroundTransparency = 0.55
    backdrop.Text = ""
    backdrop.AutoButtonColor = false
    backdrop.Parent = gui

    local modal = Instance.new("Frame")
    modal.Name = "PaletteModal"
    modal.Size = UDim2.new(0.92, 0, 0.72, 0)
    modal.AnchorPoint = Vector2.new(0.5, 0.5)
    modal.Position = UDim2.fromScale(0.5, 0.45)
    modal.BackgroundColor3 = Color3.fromHex("0C0F17")
    modal.BorderSizePixel = 0
    modal.ClipsDescendants = true
    modal.Parent = gui

    local modalLimit = Instance.new("UISizeConstraint")
    modalLimit.MinSize = Vector2.new(280, 240)
    modalLimit.MaxSize = Vector2.new(440, 380)
    modalLimit.Parent = modal

    local mCorner = Instance.new("UICorner")
    mCorner.CornerRadius = UDim.new(0, 10)
    mCorner.Parent = modal

    local mStroke = Instance.new("UIStroke")
    mStroke.Color = Color3.fromHex("F5B82E")
    mStroke.Thickness = 1
    mStroke.Transparency = 0.35
    mStroke.Parent = modal

    local searchBox = Instance.new("TextBox")
    searchBox.Name = "SearchInput"
    searchBox.Size = UDim2.new(1, -24, 0, 34)
    searchBox.Position = UDim2.fromOffset(12, 12)
    searchBox.BackgroundColor3 = Color3.fromHex("141824")
    searchBox.BorderSizePixel = 0
    searchBox.ClearTextOnFocus = false
    searchBox.Font = Enum.Font.GothamMedium
    searchBox.TextSize = 13
    searchBox.TextColor3 = Color3.fromHex("F8FAFC")
    searchBox.PlaceholderText = "Type a command, mode, or teleport... (Esc to close)"
    searchBox.PlaceholderColor3 = Color3.fromHex("64748B")
    searchBox.TextXAlignment = Enum.TextXAlignment.Left
    searchBox.Text = ""
    searchBox.Parent = modal

    local sPad = Instance.new("UIPadding")
    sPad.PaddingLeft = UDim.new(0, 10)
    sPad.PaddingRight = UDim.new(0, 10)
    sPad.Parent = searchBox
    local sCorner = Instance.new("UICorner")
    sCorner.CornerRadius = UDim.new(0, 7)
    sCorner.Parent = searchBox
    local sStroke = Instance.new("UIStroke")
    sStroke.Color = Color3.fromHex("252B3B")
    sStroke.Thickness = 1
    sStroke.Parent = searchBox

    local MAX_ROWS = 32
    local rows = table.create(MAX_ROWS)
    local rowCmds = table.create(MAX_ROWS)
    local registered = {}
    local conns = {}

    local listFrame = Instance.new("ScrollingFrame")
    listFrame.Name = "Results"
    listFrame.Size = UDim2.new(1, -24, 1, -68)
    listFrame.Position = UDim2.fromOffset(12, 56)
    listFrame.BackgroundTransparency = 1
    listFrame.BorderSizePixel = 0
    listFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
    listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    listFrame.ScrollingDirection = Enum.ScrollingDirection.Y
    listFrame.ScrollBarThickness = 4
    listFrame.ScrollBarImageColor3 = Color3.fromHex("F5B82E")
    listFrame.Parent = modal

    local listLayout = Instance.new("UIListLayout")
    listLayout.FillDirection = Enum.FillDirection.Vertical
    listLayout.Padding = UDim.new(0, 3)
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Parent = listFrame

    local function setOpen(openState)
        elevateIdentity()
        gui.Enabled = openState == true
        if openState == true then
            searchBox.Text = ""
            if UserInputService.TouchEnabled ~= true then
                pcall(function()
                    searchBox:CaptureFocus()
                end)
            end
        end
    end

    local function runCommand(cmd)
        if type(cmd) ~= "table" or type(cmd.run) ~= "function" then
            return
        end
        setOpen(false)
        local ok, err = pcall(cmd.run)
        if ok then
            if hub and type(hub.notify) == "function" then
                hub:notify("Command", tostring(cmd.title or cmd.id or "Executed"), 2, "zap")
            end
        elseif hub and type(hub.notify) == "function" then
            hub:notify("Command Error", tostring(err), 4, "alert-triangle")
        end
    end

    for i = 1, MAX_ROWS do
        local btn = Instance.new("TextButton")
        btn.Name = "Row_" .. tostring(i)
        btn.Size = UDim2.new(1, -6, 0, 32)
        btn.LayoutOrder = i
        btn.BackgroundColor3 = Color3.fromHex("111520")
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Text = ""
        btn.Visible = false
        btn.Parent = listFrame

        local rCorner = Instance.new("UICorner")
        rCorner.CornerRadius = UDim.new(0, 6)
        rCorner.Parent = btn

        local titleLbl = Instance.new("TextLabel")
        titleLbl.Size = UDim2.new(1, -92, 0, 16)
        titleLbl.Position = UDim2.fromOffset(10, 2)
        titleLbl.BackgroundTransparency = 1
        titleLbl.Font = Enum.Font.GothamBold
        titleLbl.TextSize = 12
        titleLbl.TextColor3 = Color3.fromHex("F1F5F9")
        titleLbl.TextXAlignment = Enum.TextXAlignment.Left
        titleLbl.TextTruncate = Enum.TextTruncate.AtEnd
        titleLbl.Parent = btn

        local subLbl = Instance.new("TextLabel")
        subLbl.Size = UDim2.new(1, -92, 0, 12)
        subLbl.Position = UDim2.fromOffset(10, 17)
        subLbl.BackgroundTransparency = 1
        subLbl.Font = Enum.Font.Gotham
        subLbl.TextSize = 10
        subLbl.TextColor3 = Color3.fromHex("64748B")
        subLbl.TextXAlignment = Enum.TextXAlignment.Left
        subLbl.TextTruncate = Enum.TextTruncate.AtEnd
        subLbl.Parent = btn

        local catLbl = Instance.new("TextLabel")
        catLbl.Size = UDim2.fromOffset(74, 18)
        catLbl.AnchorPoint = Vector2.new(1, 0.5)
        catLbl.Position = UDim2.new(1, -8, 0.5, 0)
        catLbl.BackgroundColor3 = Color3.fromHex("1A2030")
        catLbl.BorderSizePixel = 0
        catLbl.Font = Enum.Font.GothamBold
        catLbl.TextSize = 9
        catLbl.TextColor3 = Color3.fromHex("F5B82E")
        catLbl.Parent = btn
        local cc = Instance.new("UICorner")
        cc.CornerRadius = UDim.new(0, 4)
        cc.Parent = catLbl

        rows[i] = { btn = btn, title = titleLbl, sub = subLbl, cat = catLbl }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local cmd = rowCmds[i]
            if cmd then
                runCommand(cmd)
            end
        end))
    end

    local function applyFilter(query)
        elevateIdentity()
        local q = string.lower(tostring(query or ""))
        local matched = 0
        for _, cmd in ipairs(registered) do
            local hay = string.lower(
                tostring(cmd.title or "") .. " "
                .. tostring(cmd.category or "") .. " "
                .. tostring(cmd.keywords or "")
            )
            if #q == 0 or string.find(hay, q, 1, true) ~= nil then
                matched = matched + 1
                if matched <= MAX_ROWS then
                    local slot = rows[matched]
                    rowCmds[matched] = cmd
                    slot.title.Text = tostring(cmd.title or cmd.id or "")
                    slot.sub.Text = tostring(cmd.subtitle or "")
                    slot.cat.Text = string.upper(tostring(cmd.category or "CMD"))
                    slot.btn.Visible = true
                else
                    break
                end
            end
        end
        for i = matched + 1, MAX_ROWS do
            rowCmds[i] = nil
            rows[i].btn.Visible = false
        end
    end

    table.insert(conns, searchBox:GetPropertyChangedSignal("Text"):Connect(function()
        applyFilter(searchBox.Text)
    end))
    table.insert(conns, searchBox.FocusLost:Connect(function(enterPressed)
        if enterPressed and rowCmds[1] then
            runCommand(rowCmds[1])
        end
    end))
    table.insert(conns, backdrop.MouseButton1Click:Connect(function()
        setOpen(false)
    end))

    local cmdKey = opts.commandKey or Enum.KeyCode.K
    table.insert(conns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if input.KeyCode == Enum.KeyCode.Escape and gui.Enabled then
            setOpen(false)
            return
        end
        if gameProcessed then
            return
        end
        if input.KeyCode == cmdKey and UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then
            local nextState = not gui.Enabled
            setOpen(nextState)
            if nextState then
                applyFilter("")
            end
        end
    end))

    local ctrl = {
        screenGui = gui,
    }
    function ctrl:setCommands(list)
        registered = {}
        if type(list) == "table" then
            for _, cmd in ipairs(list) do
                if type(cmd) == "table" and type(cmd.run) == "function" then
                    table.insert(registered, cmd)
                end
            end
        end
        if gui.Enabled then
            applyFilter(searchBox.Text)
        end
    end
    function ctrl:toggle(forceState)
        local nextState = (forceState ~= nil) and (forceState == true) or (not gui.Enabled)
        setOpen(nextState)
        if nextState then
            applyFilter("")
        end
        return nextState
    end
    function ctrl:isOpen()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
    end
    function ctrl:destroy()
        for _, c in ipairs(conns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        conns = {}
        pcall(function()
            if gui and gui.Parent then
                gui:Destroy()
            end
        end)
    end
    return ctrl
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

local function buildSectionHeader(box, title)
    local cleanTitle = string.upper(tostring(title or ""))
    local container = resolveGroupContainer(box)
    if not container then
        local lbl = createFallbackLabel(box, string.format('<font color="#94A3B8" size="11"><b>%s</b></font>', cleanTitle))
        if type(lbl) == "table" and lbl.TextLabel and typeof(lbl.TextLabel) == "Instance" then
            pcall(function()
                lbl.TextLabel.RichText = true
            end)
        end
        return lbl
    end

    local row = Instance.new("Frame")
    row.Name = "GenesisSectionHeader"
    row.Size = UDim2.new(1, 0, 0, 20)
    row.BackgroundTransparency = 1
    row.BorderSizePixel = 0
    row.Parent = container

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 4)
    pad.PaddingBottom = UDim.new(0, 2)
    pad.Parent = row

    local lbl = Instance.new("TextLabel")
    lbl.Name = "Title"
    lbl.Size = UDim2.new(1, 0, 1, -1)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.GothamBold
    lbl.TextSize = 11
    lbl.TextColor3 = Color3.fromHex("94A3B8")
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.TextYAlignment = Enum.TextYAlignment.Bottom
    lbl.TextTruncate = Enum.TextTruncate.AtEnd
    lbl.TextWrapped = false
    lbl.Text = cleanTitle
    lbl.Parent = row

    local hairline = Instance.new("Frame")
    hairline.Name = "Hairline"
    hairline.AnchorPoint = Vector2.new(0, 1)
    hairline.Position = UDim2.new(0, 0, 1, 0)
    hairline.Size = UDim2.new(1, 0, 0, 1)
    hairline.BackgroundColor3 = Color3.fromHex("252B3B")
    hairline.BorderSizePixel = 0
    hairline.Parent = row

    resizeGroupContainer(box)
    return {
        frame = row,
        label = lbl,
        destroy = function()
            pcall(function()
                if row and row.Parent then
                    row:Destroy()
                end
                resizeGroupContainer(box)
            end)
        end,
    }
end

local function stylePairedButtonVisuals(btn)
    elevateIdentity()
    if type(btn) ~= "table" then
        return
    end
    pcall(function()
        if btn.Base and typeof(btn.Base) == "Instance" and btn.Base:IsA("GuiObject") then
            btn.Base.ClipsDescendants = true
            local pad = btn.Base:FindFirstChildOfClass("UIPadding")
            if pad then
                pad.PaddingLeft = UDim.new(0, 3)
                pad.PaddingRight = UDim.new(0, 3)
            end
        end
        if btn.Content and typeof(btn.Content) == "Instance" and btn.Content:IsA("GuiObject") then
            btn.Content.ClipsDescendants = true
            local cpad = btn.Content:FindFirstChildOfClass("UIPadding")
            if cpad then
                cpad.PaddingLeft = UDim.new(0, 2)
                cpad.PaddingRight = UDim.new(0, 2)
            end
        end
        local fontFace = Font.fromEnum(DEFAULT_FONT_ENUM)
        if btn.Label and typeof(btn.Label) == "Instance" and btn.Label:IsA("TextLabel") then
            btn.Label.Size = UDim2.new(1, -4, 1, 0)
            btn.Label.TextTruncate = Enum.TextTruncate.AtEnd
            btn.Label.TextWrapped = false
            btn.Label.TextScaled = false
            btn.Label.TextSize = 11
            btn.Label.FontFace = fontFace
        end
        local roots = { btn.Base, btn.Content, btn.Button, btn.Holder, btn.Frame }
        for i = 1, 5 do
            local root = roots[i]
            if typeof(root) == "Instance" then
                for _, desc in ipairs(root:GetDescendants()) do
                    if desc:IsA("TextLabel") then
                        desc.Size = UDim2.new(1, -4, 1, 0)
                        desc.TextTruncate = Enum.TextTruncate.AtEnd
                        desc.TextWrapped = false
                        desc.TextScaled = false
                        desc.TextSize = 11
                        desc.FontFace = fontFace
                    end
                end
            end
        end
    end)
end

function UIHub.addPairedButtons(container, primarySpec, secondarySpec)
    elevateIdentity()
    if not container or type(container.AddButton) ~= "function" then
        return nil, nil
    end
    local primaryBtn = safeCall(container.AddButton, container, primarySpec)
    local secondaryBtn = nil
    if primaryBtn and type(primaryBtn.AddButton) == "function" then
        secondaryBtn = safeCall(primaryBtn.AddButton, primaryBtn, secondarySpec)
    end
    if not secondaryBtn then
        secondaryBtn = safeCall(container.AddButton, container, secondarySpec)
    end
    stylePairedButtonVisuals(primaryBtn)
    stylePairedButtonVisuals(secondaryBtn)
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
    local bgColor = (scheme and scheme.MainColor) or Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.MainColor)
    local outlineColor = (scheme and scheme.OutlineColor) or Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.OutlineColor)
    local fontColor = (scheme and scheme.FontColor) or Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.FontColor)
    local accentColor = (scheme and scheme.AccentColor) or Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.AccentColor)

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
    return false
end

function UIHub.attachSettingsTab(window, opts)
    opts = opts or {}
    local Library = opts.library or (window and window._genesisLibrary)
    local ThemeManager = opts.themeManager or (window and window._genesisThemeManager)
    local disableSaveManager = opts.disableSaveManager == true
    local SaveManager = (not disableSaveManager) and (opts.saveManager or (window and window._genesisSaveManager)) or nil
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
            Tooltip = "Keep Off if using Executor Auto-Execute (e.g. Delta autoexec) to prevent double-boot on server hop",
            Callback = function(val)
                if type(val) == "string" then
                    writeAutoStartMode(val)
                end
            end,
        })
    end

    if (not disableSaveManager) and SaveManager and Library then
        pcall(function()
            elevateIdentity()
            SaveManager:SetLibrary(Library)
            SaveManager:IgnoreThemeSettings()
            local mergedIgnore = {}
            local seenIgnore = {}
            local function addIgnore(idx)
                if type(idx) == "string" and #idx > 0 and not seenIgnore[idx] then
                    seenIgnore[idx] = true
                    table.insert(mergedIgnore, idx)
                end
            end
            for _, idx in ipairs({ "MenuKeybind", "UIScale", "GenesisAutoStart" }) do
                addIgnore(idx)
            end
            if type(opts.saveIgnoreIndexes) == "table" then
                for _, idx in ipairs(opts.saveIgnoreIndexes) do
                    addIgnore(idx)
                end
            end
            SaveManager:SetIgnoreIndexes(mergedIgnore)
            SaveManager:SetFolder(folder)
            if subFolder and #subFolder > 0 then
                SaveManager:SetSubFolder(subFolder)
            end
            SaveManager:BuildConfigSection(settingsTab)
            SaveManager._genesisOnAfterLoad = (type(opts.onAfterConfigLoad) == "function") and opts.onAfterConfigLoad or nil
            if type(SaveManager.Load) == "function" and not SaveManager._genesisLoadHooked then
                SaveManager._genesisLoadHooked = true
                local origLoad = SaveManager.Load
                SaveManager.Load = function(selfSm, ...)
                    local res = table.pack(origLoad(selfSm, ...))
                    if res[1] ~= false then
                        local cb = (type(selfSm) == "table" and selfSm._genesisOnAfterLoad) or SaveManager._genesisOnAfterLoad
                        if type(cb) == "function" then
                            pcall(cb, ...)
                        end
                    end
                    return table.unpack(res, 1, res.n)
                end
            end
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
                BackgroundColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.BackgroundColor),
                MainColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.MainColor),
                OutlineColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.OutlineColor),
                AccentColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.AccentColor),
                FontColor = Color3.fromHex(OBSIDIAN_SOVEREIGN_HEX.FontColor),
                BackgroundImage = "",
                FontFace = DEFAULT_FONT_NAME,
            })
            if themeGroup then
                ThemeManager:ApplyToGroupbox(themeGroup)
            else
                ThemeManager:ApplyToTab(settingsTab)
            end
            enforceTypographyLock(Library, false)
            if type(ThemeManager.UpdateTheme) == "function" and not ThemeManager._genesisRimHooked then
                ThemeManager._genesisRimHooked = true
                local origUpdate = ThemeManager.UpdateTheme
                ThemeManager.UpdateTheme = function(self, ...)
                    local res = table.pack(origUpdate(self, ...))
                    enforceTypographyLock(Library, false)
                    applyGenesisChrome(Library, Library._genesisTitle or opts.title or "GENESIS")
                    return table.unpack(res, 1, res.n)
                end
            end
            if type(ThemeManager.ApplyTheme) == "function" and not ThemeManager._genesisApplyHooked then
                ThemeManager._genesisApplyHooked = true
                local origApply = ThemeManager.ApplyTheme
                ThemeManager.ApplyTheme = function(self, ...)
                    local res = table.pack(origApply(self, ...))
                    enforceTypographyLock(Library, false)
                    applyGenesisChrome(Library, Library._genesisTitle or opts.title or "GENESIS")
                    return table.unpack(res, 1, res.n)
                end
            end
            pcall(function()
                ThemeManager:LoadDefault()
            end)
            enforceTypographyLock(Library, false)
            applyGenesisChrome(Library, Library._genesisTitle or opts.title or "GENESIS")
        end)
    end

    if (not disableSaveManager) and SaveManager and (opts.loadAutoload ~= false) then
        pcall(function()
            elevateIdentity()
            pcall(SaveManager.LoadAutoloadConfig, SaveManager)
        end)
        enforceTypographyLock(Library, false)
        applyGenesisChrome(Library, Library and Library._genesisTitle or opts.title or "GENESIS")
        if type(opts.onAfterConfigLoad) == "function" then
            pcall(opts.onAfterConfigLoad)
        end
    end

    if type(opts.onTabAdded) == "function" then
        pcall(opts.onTabAdded, settingsTab, "Settings")
    end

    return settingsTab
end

local function makeFallbackHub(fallbackGui, Library)
    local function noopWidget()
        return {
            setTitle = function()
            end,
            setStatus = function()
            end,
            setMetrics = function()
            end,
            setAccent = function()
            end,
            setProgress = function()
            end,
            setThreshold = function()
            end,
            push = function()
            end,
            setSeries = function()
            end,
            setColor = function()
            end,
            setActive = function()
            end,
            setChips = function()
            end,
            setRows = function()
            end,
            getActive = function()
                return nil
            end,
            setStages = function()
            end,
            destroy = function()
            end,
        }
    end
    return {
        isFallback = true,
        fallbackGui = fallbackGui,
        Library = Library,
        Window = nil,
        getChromeDiagnostics = function()
            return {
                isFallback = true,
                mainFrameFound = false,
                mainFrameName = "",
                clipsDescendants = false,
                goldRimExists = false,
                goldRimVisible = false,
                titleFound = false,
                titleText = "",
                titleTextFits = false,
                titleAbsWidth = 0,
                titleParentWidth = 0,
            }
        end,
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
        addDependencyBox = function(_, container)
            return container
        end,
        getActiveTabName = function()
            return nil
        end,
        onTabChanged = function()
            return function()
            end
        end,
        addHeroCard = function()
            return noopWidget()
        end,
        addProgressBar = function()
            return noopWidget()
        end,
        addSparkChart = function()
            return noopWidget()
        end,
        addPresetGrid = function()
            return noopWidget()
        end,
        addStatusChips = function()
            return noopWidget()
        end,
        addMetricTable = function()
            return noopWidget()
        end,
        addSegmentedTabs = function()
            return noopWidget()
        end,
        addPipelineBar = function()
            return noopWidget()
        end,
        addDropdown = function()
            return nil
        end,
        loadAutoloadConfig = function()
            return false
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
        createAfkOverlay = function()
            return {
                setVisible = function()
                end,
                isVisible = function()
                    return false
                end,
                update = function()
                end,
                destroy = function()
                end,
            }
        end,
        registerCommands = function()
        end,
        toggleCommandPalette = function()
            return false
        end,
        getAccentColor = function()
            return Color3.fromHex(DEFAULT_ACCENT_HEX)
        end,
        onThemeAccentChanged = function()
            return function()
            end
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
        confirmAction = function(_, _, _, onConfirm)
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
        addSectionHeader = function()
            return nil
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

    applyDefaultScheme(Library)

    local ThemeManager = safeLoadUrl(THEME_MANAGER_URL, "obsidian_theme")
    local SaveManager = safeLoadUrl(SAVE_MANAGER_URL, "obsidian_save")

    local logoAsset = opts.icon or resolveGenesisLogo()
    local floatingAsset = opts.floatingIcon or logoAsset

    local Window = safeCall(Library.CreateWindow, Library, {
        Title = opts.title or "Genesis Hub",
        Footer = opts.footer or "Genesis Suite",
        Icon = logoAsset,
        IconSize = UDim2.fromOffset(22, 22),
        Font = Font.fromEnum(DEFAULT_FONT_ENUM),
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

    local origTitle = opts.title or "Genesis Hub"
    local origFooter = opts.footer or "Genesis Suite"

    Window._genesisLibrary = Library
    Window._genesisThemeManager = ThemeManager
    Window._genesisSaveManager = SaveManager
    Library._genesisTitle = origTitle
    Library._genesisFloatingToggle = floatingToggle

    hookLibraryChromeMethods(Library)
    applyGenesisChrome(Library, origTitle, floatingToggle)
    enforceTypographyLock(Library, true)
    task.defer(function()
        applyGenesisChrome(Library, origTitle, floatingToggle)
        enforceTypographyLock(Library, false)
    end)
    task.delay(0.3, function()
        applyGenesisChrome(Library, origTitle, floatingToggle)
        enforceTypographyLock(Library, false)
    end)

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
        _widgets = {},
        _tabChangedListeners = {},
        _accentListeners = {},
        _activeTabName = nil,
        mainFrame = Library.ScreenGui and Library.ScreenGui:FindFirstChild("Main") or nil,
        privacyMode = false,
        panicHidden = false,
    }

    local function notifyTabChanged(tabName, tabObj)
        if type(tabName) ~= "string" or #tabName == 0 then
            return
        end
        if hub._activeTabName == tabName then
            return
        end
        hub._activeTabName = tabName
        for _, cb in ipairs(hub._tabChangedListeners) do
            if type(cb) == "function" then
                pcall(cb, tabName, tabObj)
            end
        end
    end

    local function hookTabTracking(tab, name)
        if not tab or type(name) ~= "string" then
            return
        end
        tab._genesisTabName = name
        if hub._activeTabName == nil or Library.ActiveTab == tab then
            hub._activeTabName = name
        end
        if type(tab.Show) == "function" and not tab._genesisShowHooked then
            tab._genesisShowHooked = true
            local origShow = tab.Show
            tab.Show = function(selfTab, ...)
                local res = table.pack(origShow(selfTab, ...))
                notifyTabChanged(name, selfTab)
                return table.unpack(res, 1, res.n)
            end
        end
    end

    function hub:ensureIdentity()
        return elevateIdentity()
    end

    function hub:createLoading(loadOpts)
        return UIHub.createLoading(self, loadOpts)
    end

    function hub:addTab(name, icon, description)
        self:ensureIdentity()
        local tab = nil
        if type(description) == "string" and #description > 0 then
            tab = safeCall(self.Window.AddTab, self.Window, {
                Name = name,
                Icon = icon,
                Description = description,
            })
        end
        if not tab then
            tab = safeCall(self.Window.AddTab, self.Window, name, icon)
        end
        if tab then
            hookTabTracking(tab, tostring(name or ""))
        end
        return tab
    end

    function hub:getActiveTabName()
        elevateIdentity()
        local ok, name = pcall(function()
            local active = self.Library and self.Library.ActiveTab
            if type(active) == "table" then
                if type(active._genesisTabName) == "string" and #active._genesisTabName > 0 then
                    return active._genesisTabName
                end
                if type(active.Name) == "string" and #active.Name > 0 then
                    return active.Name
                end
            end
            return self._activeTabName
        end)
        if not ok then
            return false
        end
        return name
    end

    function hub:onTabChanged(callback)
        if type(callback) ~= "function" then
            return function()
            end
        end
        table.insert(self._tabChangedListeners, callback)
        return function()
            for i = #self._tabChangedListeners, 1, -1 do
                if self._tabChangedListeners[i] == callback then
                    table.remove(self._tabChangedListeners, i)
                end
            end
        end
    end

    Library._genesisAccentListeners = hub._accentListeners

    function hub:getAccentColor()
        return getThemeAccent(self.Library)
    end

    function hub:onThemeAccentChanged(callback)
        if type(callback) ~= "function" then
            return function()
            end
        end
        table.insert(self._accentListeners, callback)
        return function()
            for i = #self._accentListeners, 1, -1 do
                if self._accentListeners[i] == callback then
                    table.remove(self._accentListeners, i)
                end
            end
        end
    end

    function hub:addDraggablePill(text, icon)
        self:ensureIdentity()
        local pill = buildMiniHudPill(self, text, icon)
        if pill then
            table.insert(self._floats, pill)
        end
        return pill
    end

    function hub:createAfkOverlay(overlayOpts)
        self:ensureIdentity()
        local merged = type(overlayOpts) == "table" and overlayOpts or {}
        if merged.title == nil then
            merged.title = (opts.title or "GENESIS") .. " HUB"
        end
        local overlay = buildAfkOverlay(self, merged)
        if overlay then
            table.insert(self._floats, overlay)
        end
        return overlay
    end

    function hub:registerCommands(commandsList)
        self:ensureIdentity()
        if not self._commandPalette then
            self._commandPalette = buildCommandPalette(self, { commandKey = opts.commandKey })
            table.insert(self._floats, self._commandPalette)
        end
        self._commandPalette:setCommands(commandsList)
        if self.Library then
            self.Library._genesisOnCmdClick = function()
                self:toggleCommandPalette()
            end
            applyGenesisChrome(self.Library)
        end
        return self._commandPalette
    end

    function hub:toggleCommandPalette(forceState)
        self:ensureIdentity()
        if not self._commandPalette then
            self._commandPalette = buildCommandPalette(self, { commandKey = opts.commandKey })
            table.insert(self._floats, self._commandPalette)
        end
        if self.Library and not self.Library._genesisOnCmdClick then
            self.Library._genesisOnCmdClick = function()
                self:toggleCommandPalette()
            end
            applyGenesisChrome(self.Library)
        end
        return self._commandPalette:toggle(forceState)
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

    function hub:confirmAction(title, description, onConfirm, icon)
        return showWindowConfirmDialog(self.Window, "ConfirmAction", title, description, onConfirm, icon)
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
        self:ensureIdentity()
        return UIHub.addPairedButtons(container, primarySpec, secondarySpec)
    end

    function hub:addSectionHeader(box, title)
        self:ensureIdentity()
        local ctrl = buildSectionHeader(box, title)
        if type(ctrl) == "table" and type(ctrl.destroy) == "function" then
            table.insert(self._widgets, ctrl)
        end
        return ctrl
    end

    function hub:addSubTab(tab, name, icon)
        if not tab or type(tab.AddSubTab) ~= "function" then
            return nil
        end
        return safeCall(tab.AddSubTab, tab, name, icon)
    end

    function hub:addLeftGroupbox(tab, name, icon, collapsed, disableCollapsing)
        self:ensureIdentity()
        return addGroupbox(tab, 1, name, icon, collapsed, disableCollapsing)
    end

    function hub:addRightGroupbox(tab, name, icon, collapsed, disableCollapsing)
        self:ensureIdentity()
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
            if type(self._floats) == "table" then
                for _, fl in ipairs(self._floats) do
                    if fl and fl.screenGui and typeof(fl.screenGui) == "Instance" then
                        if self.panicHidden then
                            if fl._prePanicEnabled == nil then
                                fl._prePanicEnabled = fl.screenGui.Enabled
                            end
                            fl.screenGui.Enabled = false
                        else
                            fl.screenGui.Enabled = (fl._prePanicEnabled == true)
                            fl._prePanicEnabled = nil
                        end
                    end
                end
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
        self:ensureIdentity()
        return addTabbox(tab, "Left", name)
    end

    function hub:addRightTabbox(tab, name)
        self:ensureIdentity()
        return addTabbox(tab, "Right", name)
    end

    function hub:addDependencyBox(container)
        self:ensureIdentity()
        if not container then
            return nil
        end
        if type(container.AddDependencyBox) ~= "function" then
            return container
        end
        local dep = safeCall(container.AddDependencyBox, container)
        return dep or container
    end

    function hub:addHeroCard(box, cardOpts)
        self:ensureIdentity()
        local ctrl = buildHeroCard(box, cardOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addProgressBar(box, barOpts)
        self:ensureIdentity()
        local ctrl = buildProgressBar(box, barOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addSparkChart(box, chartOpts)
        self:ensureIdentity()
        local ctrl = buildSparkChart(box, chartOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addPresetGrid(box, presets, gridOpts)
        self:ensureIdentity()
        local ctrl = buildPresetGrid(box, presets, gridOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addThreatList(box, listOpts)
        self:ensureIdentity()
        local ctrl = buildThreatList(box, listOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addSkillCdStrip(box, stripOpts)
        self:ensureIdentity()
        local ctrl = buildSkillCdStrip(box, stripOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addKpiGrid(box, gridOpts)
        self:ensureIdentity()
        local ctrl = buildKpiGrid(box, gridOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addStatusChips(box, chipOpts)
        self:ensureIdentity()
        local ctrl = buildStatusChips(box, chipOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addMetricTable(box, tableOpts)
        self:ensureIdentity()
        local ctrl = buildMetricTable(box, tableOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addSegmentedTabs(box, items, segOpts)
        self:ensureIdentity()
        local ctrl = buildSegmentedTabs(box, items, segOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
    end

    function hub:addPipelineBar(box, pipeOpts)
        self:ensureIdentity()
        local ctrl = buildPipelineBar(box, pipeOpts)
        table.insert(self._widgets, ctrl)
        return ctrl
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
        merged.onTabAdded = function(tabObj, tabName)
            hookTabTracking(tabObj, tabName)
        end
        return UIHub.attachSettingsTab(self.Window, merged)
    end

    function hub:loadAutoloadConfig()
        if not self.SaveManager then
            return false
        end
        local ok = pcall(function()
            self:ensureIdentity()
            pcall(self.SaveManager.LoadAutoloadConfig, self.SaveManager)
        end)
        enforceTypographyLock(self.Library, false)
        applyGenesisChrome(self.Library, self.Library and self.Library._genesisTitle or origTitle)
        local cb = self.SaveManager._genesisOnAfterLoad
        if type(cb) == "function" then
            pcall(cb)
        end
        return ok
    end

    function hub:notify(title, text, duration, icon)
        UIHub.notify(self, title, text, duration, icon)
    end

    function hub:isVisible()
        elevateIdentity()
        local ok, vis = pcall(function()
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
        end)
        if not ok then
            return false
        end
        return vis == true
    end

    function hub:getChromeDiagnostics()
        local mainFrame = resolveMainFrame(self.Library)
        local rimFrame = mainFrame and mainFrame:FindFirstChild("GenesisGoldRimFrame") or nil
        local rimStroke = rimFrame and rimFrame:FindFirstChild("GenesisGoldRim") or nil
        local titleLabel = findWindowTitleLabel(mainFrame, self.Library and self.Library._genesisTitle)
        local parentObj = titleLabel and titleLabel.Parent
        return {
            isFallback = false,
            mainFrameFound = mainFrame ~= nil,
            mainFrameName = mainFrame and mainFrame.Name or "",
            clipsDescendants = mainFrame and mainFrame.ClipsDescendants == true or false,
            goldRimExists = rimStroke ~= nil and rimStroke:IsA("UIStroke"),
            goldRimVisible = (mainFrame ~= nil and mainFrame.Visible == true)
                and (rimFrame ~= nil and rimFrame:IsA("GuiObject") and rimFrame.Visible == true and rimFrame.AbsoluteSize.X > 0 and rimFrame.AbsoluteSize.Y > 0)
                and (rimStroke ~= nil and rimStroke:IsA("UIStroke") and rimStroke.Enabled ~= false and rimStroke.Transparency < 1),
            titleFound = titleLabel ~= nil,
            titleText = titleLabel and tostring(titleLabel.Text) or "",
            titleTextFits = titleLabel and (titleLabel.TextFits == true) or false,
            titleAbsWidth = titleLabel and (math.floor(titleLabel.AbsoluteSize.X * 10 + 0.5) / 10) or 0,
            titleParentWidth = (parentObj and parentObj:IsA("GuiObject"))
                and (math.floor(parentObj.AbsoluteSize.X * 10 + 0.5) / 10) or 0,
        }
    end

    function hub:destroy()
        pcall(closeActiveConfirmModal)
        if self._activeSplash and type(self._activeSplash.finish) == "function" then
            pcall(function()
                self._activeSplash:finish()
            end)
            self._activeSplash = nil
        end
        if type(self._widgets) == "table" then
            for _, w in ipairs(self._widgets) do
                pcall(function()
                    if type(w.destroy) == "function" then
                        w:destroy()
                    end
                end)
            end
            self._widgets = {}
        end
        if type(self._tabChangedListeners) == "table" then
            self._tabChangedListeners = {}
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
