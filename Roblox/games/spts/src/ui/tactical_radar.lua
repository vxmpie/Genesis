-- --- Services ---
local CoreGui = game:GetService("CoreGui")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local CombatService = require("services/combat_service")
local KillLogService = require("services/killlog_service")
local RadarService = require("services/radar_service")

-- --- Constants ---
local TacticalRadar = {}

local COLOR_BG = Color3.fromHex("090B0F")
local COLOR_SCOPE = Color3.fromHex("0D1119")
local COLOR_CARD = Color3.fromHex("141821")
local COLOR_BORDER = Color3.fromHex("252B3B")
local COLOR_GRID = Color3.fromHex("1E2433")
local COLOR_GOLD = Color3.fromHex("F5B82E")
local COLOR_ACTIVE = Color3.fromHex("34D399")
local COLOR_BLITZ = Color3.fromHex("38BDF8")
local COLOR_DANGER = Color3.fromHex("F87171")
local COLOR_MUTED = Color3.fromHex("94A3B8")
local COLOR_TEXT = Color3.fromHex("F1F5F9")

local SCOPE_SIZE = 178
local SCOPE_HALF = SCOPE_SIZE * 0.5
local BLIP_PAD = 11
local MAX_ZONE_BLIPS = 12
local MAX_PLAYER_BLIPS = 12
local MAX_AR_BEACONS = 4
local TOUCH_BLIP_HITBOX = 18

local ZOOM_LEVELS = {
    { label = "1x", range = 450, text = "450m" },
    { label = "2x", range = 1100, text = "1.1km" },
    { label = "4x", range = 2600, text = "2.6km" },
}

-- --- Helpers ---
local function resolveGuiParent()
    if type(gethui) == "function" then
        local ok, g = pcall(gethui)
        if ok and g then
            return g
        end
    end
    local okCore = pcall(function()
        return CoreGui:GetChildren()
    end)
    if okCore then
        return CoreGui
    end
    local lp = Players.LocalPlayer
    return lp and lp:FindFirstChildOfClass("PlayerGui") or nil
end

local function ensureIdentity(hub)
    if hub and type(hub.ensureIdentity) == "function" then
        pcall(hub.ensureIdentity, hub)
    end
end

local function resolveAccentColor(hub)
    if type(hub) == "table" and type(hub.getAccentColor) == "function" then
        local ok, col = pcall(hub.getAccentColor, hub)
        if ok and typeof(col) == "Color3" then
            return col
        end
    end
    return COLOR_GOLD
end

local function subscribeThemeAccent(hub, callback)
    if type(hub) ~= "table" or type(hub.onThemeAccentChanged) ~= "function" then
        return nil
    end
    local ok, sub = pcall(function()
        return hub:onThemeAccentChanged(callback)
    end)
    if not ok then
        return nil
    end
    if type(sub) == "function" then
        return sub
    end
    if type(sub) == "table" and type(sub.Disconnect) == "function" then
        return function()
            pcall(sub.Disconnect, sub)
        end
    end
    if typeof(sub) == "RBXScriptConnection" then
        return function()
            pcall(function()
                sub:Disconnect()
            end)
        end
    end
    return nil
end

local function makeCorner(parent, radiusScale, radiusOffset)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(radiusScale or 0, radiusOffset or 0)
    c.Parent = parent
    return c
end

local function makeStroke(parent, color, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Color = color
    s.Thickness = thickness or 1
    s.Transparency = transparency or 0
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = parent
    return s
end

local function formatShortRate(num)
    local n = tonumber(num) or 0
    if n <= 0 then
        return ""
    end
    return State.formatNumber(n) .. "/h"
end

local function shortenZoneTag(zone)
    local raw = tostring((zone and (zone.monsterName or zone.name or zone.areaName)) or "Mob")
    raw = string.gsub(raw, "%s+%-.*$", "")
    raw = string.gsub(raw, "%s*%([^)]*%)$", "")
    local first = string.match(raw, "^(%S+)") or raw
    if #first > 10 then
        first = string.sub(first, 1, 10)
    end
    return first
end

local function isPerfSuppressed(hub)
    if hub and hub.panicHidden == true then
        return true
    end
    return Config.get("perf_3d_disabled") == true or Config.get("perf_extreme_afk") == true
end

local function classifyPlayer(plr)
    if not plr or not plr.Parent then
        return COLOR_MUTED, "Unknown"
    end
    if State.isFriendCached(plr, false) then
        return COLOR_ACTIVE, "Friend"
    end
    if KillLogService.isSameSquadMember(plr) then
        return COLOR_ACTIVE, "Squad"
    end
    if KillLogService.isAllySquadMember(plr) then
        return COLOR_ACTIVE, "Ally"
    end
    if KillLogService.isBlackListed(plr) then
        return COLOR_DANGER, "Blacklist"
    end
    if KillLogService.isEnemySquadMember(plr) then
        return COLOR_DANGER, "Enemy"
    end
    if KillLogService.isRevengeTarget(plr) then
        return COLOR_DANGER, "Revenge"
    end
    if plr:GetAttribute("IsModerator") == true then
        return COLOR_DANGER, "Mod"
    end
    local ls = plr:FindFirstChild("leaderstats")
    local st = ls and ls:FindFirstChild("Status")
    local statusStr = st and tostring(st.Value) or "Neutral"
    if statusStr == "Villain" or string.find(statusStr, "Villain", 1, true) then
        return COLOR_DANGER, "Villain"
    end
    return COLOR_MUTED, statusStr
end

local function getActiveZoneId()
    local zStr = tostring(State.currentZone or "")
    local idNum = tonumber(string.match(zStr, "Zone%s+(%d+)"))
    if idNum then
        return idNum
    end
    return tonumber(string.match(zStr, "^Z(%d+)"))
end

local function projectToScope(dx, dz, range)
    local usable = SCOPE_HALF - BLIP_PAD
    local inv = (range > 0) and (usable / range) or 0
    local px = dx * inv
    local pz = dz * inv
    local distPx = math.sqrt((px * px) + (pz * pz))
    local clamped = false
    if distPx > usable then
        local scale = usable / distPx
        px = px * scale
        pz = pz * scale
        clamped = true
    end
    return math.floor(SCOPE_HALF + px + 0.5), math.floor(SCOPE_HALF + pz + 0.5), clamped
end

local function attachHeaderDrag(header, root, conns)
    local dragging = false
    local dragStart = nil
    local startPos = nil

    table.insert(conns, header.InputBegan:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = root.Position
        end
    end))

    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if not dragging or not dragStart or not startPos then
            return
        end
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseMovement or t == Enum.UserInputType.Touch then
            local delta = input.Position - dragStart
            root.Position = UDim2.new(
                startPos.X.Scale,
                startPos.X.Offset + delta.X,
                startPos.Y.Scale,
                startPos.Y.Offset + delta.Y
            )
        end
    end))

    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            dragging = false
        end
    end))
end

-- --- UI Construction ---
local function buildShell(parent)
    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "GenesisTacticalRadar"
    screenGui.DisplayOrder = 45
    screenGui.IgnoreGuiInset = true
    screenGui.ResetOnSpawn = false
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    screenGui.Enabled = false
    screenGui.Parent = parent

    local root = Instance.new("Frame")
    root.Name = "RadarRoot"
    root.Size = UDim2.fromOffset(196, 232)
    root.Position = UDim2.new(1, -210, 0, 62)
    root.BackgroundColor3 = COLOR_BG
    root.BorderSizePixel = 0
    root.Active = true
    root.ClipsDescendants = true
    root.Parent = screenGui
    makeCorner(root, 0, 8)
    local rootStroke = makeStroke(root, COLOR_BORDER, 1.4, 0)

    local topAccent = Instance.new("Frame")
    topAccent.Name = "TopAccent"
    topAccent.Size = UDim2.new(1, 0, 0, 2)
    topAccent.BackgroundColor3 = COLOR_GOLD
    topAccent.BorderSizePixel = 0
    topAccent.ZIndex = 4
    topAccent.Parent = root

    local header = Instance.new("Frame")
    header.Name = "Header"
    header.Size = UDim2.new(1, 0, 0, 28)
    header.Position = UDim2.fromOffset(0, 2)
    header.BackgroundColor3 = COLOR_CARD
    header.BorderSizePixel = 0
    header.Active = true
    header.Parent = root

    local titleLbl = Instance.new("TextLabel")
    titleLbl.Size = UDim2.fromOffset(40, 24)
    titleLbl.Position = UDim2.fromOffset(8, 2)
    titleLbl.BackgroundTransparency = 1
    titleLbl.Font = Enum.Font.GothamBold
    titleLbl.TextSize = 10
    titleLbl.TextColor3 = COLOR_GOLD
    titleLbl.TextXAlignment = Enum.TextXAlignment.Left
    titleLbl.Text = "RADAR"
    titleLbl.Parent = header

    local rangeLbl = Instance.new("TextLabel")
    rangeLbl.Size = UDim2.fromOffset(40, 24)
    rangeLbl.Position = UDim2.fromOffset(49, 2)
    rangeLbl.BackgroundTransparency = 1
    rangeLbl.Font = Enum.Font.GothamMedium
    rangeLbl.TextSize = 10
    rangeLbl.TextColor3 = COLOR_MUTED
    rangeLbl.TextXAlignment = Enum.TextXAlignment.Left
    rangeLbl.Text = ZOOM_LEVELS[2].text
    rangeLbl.Parent = header

    local function makeMicroBtn(name, text, xOffset, width)
        local b = Instance.new("TextButton")
        b.Name = name
        b.Size = UDim2.fromOffset(math.max(28, width), 24)
        b.Position = UDim2.new(1, xOffset, 0, 2)
        b.BackgroundColor3 = COLOR_BG
        b.BorderSizePixel = 0
        b.AutoButtonColor = false
        b.Font = Enum.Font.GothamBold
        b.TextSize = 10
        b.TextColor3 = COLOR_TEXT
        b.Text = text
        b.Parent = header
        makeCorner(b, 0, 4)
        local st = makeStroke(b, COLOR_BORDER, 1, 0)
        return b, st
    end

    local zoomBtn = makeMicroBtn("ZoomBtn", ZOOM_LEVELS[2].label, -100, 30)
    local arBtn, arStroke = makeMicroBtn("ArBtn", "AR", -66, 30)
    local closeBtn = makeMicroBtn("CloseBtn", "X", -32, 28)
    closeBtn.TextColor3 = COLOR_DANGER

    local scope = Instance.new("Frame")
    scope.Name = "Scope"
    scope.Size = UDim2.fromOffset(SCOPE_SIZE, SCOPE_SIZE)
    scope.Position = UDim2.fromOffset(9, 34)
    scope.BackgroundColor3 = COLOR_SCOPE
    scope.BorderSizePixel = 0
    scope.ClipsDescendants = true
    scope.Parent = root
    makeCorner(scope, 0, 6)
    makeStroke(scope, COLOR_GRID, 1, 0)

    local crossH = Instance.new("Frame")
    crossH.Size = UDim2.new(1, 0, 0, 1)
    crossH.Position = UDim2.new(0, 0, 0.5, 0)
    crossH.BackgroundColor3 = COLOR_GRID
    crossH.BorderSizePixel = 0
    crossH.ZIndex = 1
    crossH.Parent = scope

    local crossV = Instance.new("Frame")
    crossV.Size = UDim2.new(0, 1, 1, 0)
    crossV.Position = UDim2.new(0.5, 0, 0, 0)
    crossV.BackgroundColor3 = COLOR_GRID
    crossV.BorderSizePixel = 0
    crossV.ZIndex = 1
    crossV.Parent = scope

    for _, frac in ipairs({ 0.45, 0.85 }) do
        local ring = Instance.new("Frame")
        local d = math.floor(SCOPE_SIZE * frac)
        ring.AnchorPoint = Vector2.new(0.5, 0.5)
        ring.Size = UDim2.fromOffset(d, d)
        ring.Position = UDim2.fromScale(0.5, 0.5)
        ring.BackgroundTransparency = 1
        ring.BorderSizePixel = 0
        ring.ZIndex = 1
        ring.Parent = scope
        makeCorner(ring, 1, 0)
        makeStroke(ring, COLOR_MUTED, 1, 0.72)
    end

    local northLbl = Instance.new("TextLabel")
    northLbl.Size = UDim2.fromOffset(16, 12)
    northLbl.AnchorPoint = Vector2.new(0.5, 0)
    northLbl.Position = UDim2.new(0.5, 0, 0, 2)
    northLbl.BackgroundTransparency = 1
    northLbl.Font = Enum.Font.GothamBold
    northLbl.TextSize = 10
    northLbl.TextColor3 = COLOR_MUTED
    northLbl.Text = "N"
    northLbl.ZIndex = 2
    northLbl.Parent = scope

    local threatRing = Instance.new("Frame")
    threatRing.Name = "ThreatRing"
    threatRing.AnchorPoint = Vector2.new(0.5, 0.5)
    threatRing.Size = UDim2.fromOffset(36, 36)
    threatRing.Position = UDim2.fromScale(0.5, 0.5)
    threatRing.BackgroundColor3 = COLOR_DANGER
    threatRing.BackgroundTransparency = 0.92
    threatRing.BorderSizePixel = 0
    threatRing.Visible = false
    threatRing.ZIndex = 2
    threatRing.Parent = scope
    makeCorner(threatRing, 1, 0)
    makeStroke(threatRing, COLOR_DANGER, 1, 0.35)

    local meDot = Instance.new("Frame")
    meDot.Name = "LocalPlayerDot"
    meDot.AnchorPoint = Vector2.new(0.5, 0.5)
    meDot.Size = UDim2.fromOffset(7, 7)
    meDot.Position = UDim2.fromScale(0.5, 0.5)
    meDot.BackgroundColor3 = COLOR_GOLD
    meDot.BorderSizePixel = 0
    meDot.Rotation = 45
    meDot.ZIndex = 6
    meDot.Parent = scope

    local footer = Instance.new("TextLabel")
    footer.Name = "Footer"
    footer.Size = UDim2.new(1, -16, 0, 16)
    footer.Position = UDim2.fromOffset(8, 214)
    footer.BackgroundTransparency = 1
    footer.Font = Enum.Font.GothamMedium
    footer.TextSize = 11
    footer.TextColor3 = COLOR_MUTED
    footer.TextXAlignment = Enum.TextXAlignment.Left
    footer.TextTruncate = Enum.TextTruncate.AtEnd
    footer.Text = "Standby | Plrs: 0 | Safe"
    footer.Parent = root

    return {
        screenGui = screenGui,
        root = root,
        rootStroke = rootStroke,
        topAccent = topAccent,
        titleLbl = titleLbl,
        meDot = meDot,
        header = header,
        rangeLbl = rangeLbl,
        zoomBtn = zoomBtn,
        arBtn = arBtn,
        arStroke = arStroke,
        closeBtn = closeBtn,
        scope = scope,
        threatRing = threatRing,
        footer = footer,
    }
end

local function createBlipPools(scope, guiParent, conns, hub)
    local zonePool = table.create(MAX_ZONE_BLIPS)
    local playerPool = table.create(MAX_PLAYER_BLIPS)
    local arPool = table.create(MAX_AR_BEACONS)

    for i = 1, MAX_ZONE_BLIPS do
        local btn = Instance.new("TextButton")
        btn.Name = "ZoneBlip_" .. tostring(i)
        btn.AnchorPoint = Vector2.new(0.5, 0.5)
        btn.Size = UDim2.fromOffset(TOUCH_BLIP_HITBOX, TOUCH_BLIP_HITBOX)
        btn.BackgroundTransparency = 1
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Text = ""
        btn.Visible = false
        btn.ZIndex = 4
        btn.Parent = scope

        local dot = Instance.new("Frame")
        dot.Name = "Dot"
        dot.AnchorPoint = Vector2.new(0.5, 0.5)
        dot.Position = UDim2.fromScale(0.5, 0.5)
        dot.Size = UDim2.fromOffset(9, 9)
        dot.BackgroundColor3 = COLOR_ACTIVE
        dot.BorderSizePixel = 0
        dot.ZIndex = 4
        dot.Parent = btn
        makeCorner(dot, 1, 0)
        makeStroke(dot, COLOR_BG, 1, 0.2)

        local tag = Instance.new("TextLabel")
        tag.Name = "Tag"
        tag.Size = UDim2.fromOffset(30, 12)
        tag.AnchorPoint = Vector2.new(0.5, 0)
        tag.Position = UDim2.new(0.5, 0, 0.5, 6)
        tag.BackgroundTransparency = 1
        tag.Font = Enum.Font.GothamBold
        tag.TextSize = 10
        tag.TextColor3 = COLOR_TEXT
        tag.Text = ""
        tag.ZIndex = 4
        tag.Parent = btn

        local slot = { btn = btn, dot = dot, tag = tag, zone = nil }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local z = slot.zone
            if not z or not z.position then
                return
            end
            local h = tonumber(Config.get("cb_hover_height")) or 26
            pcall(Movement.hoverAbove, z.position, h)
            local zName = "Z" .. tostring(z.id) .. " " .. shortenZoneTag(z)
            if hub and type(hub.notify) == "function" then
                pcall(hub.notify, hub, "Radar Warp", "Radar Warp: " .. zName, 2, "crosshair")
            end
        end))
        zonePool[i] = slot
    end

    for i = 1, MAX_PLAYER_BLIPS do
        local btn = Instance.new("TextButton")
        btn.Name = "PlayerBlip_" .. tostring(i)
        btn.AnchorPoint = Vector2.new(0.5, 0.5)
        btn.Size = UDim2.fromOffset(TOUCH_BLIP_HITBOX, TOUCH_BLIP_HITBOX)
        btn.BackgroundTransparency = 1
        btn.BorderSizePixel = 0
        btn.AutoButtonColor = false
        btn.Text = ""
        btn.Visible = false
        btn.ZIndex = 5
        btn.Parent = scope

        local dot = Instance.new("Frame")
        dot.Name = "Dot"
        dot.AnchorPoint = Vector2.new(0.5, 0.5)
        dot.Position = UDim2.fromScale(0.5, 0.5)
        dot.Size = UDim2.fromOffset(7, 7)
        dot.BackgroundColor3 = COLOR_MUTED
        dot.BorderSizePixel = 0
        dot.ZIndex = 5
        dot.Parent = btn
        makeCorner(dot, 1, 0)
        makeStroke(dot, COLOR_BG, 1, 0.25)

        local slot = { btn = btn, dot = dot, info = nil }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local info = slot.info
            if not info then
                return
            end
            local msg = string.format("%s | %dm | %s", tostring(info.name), tonumber(info.dist) or 0, tostring(info.verdict))
            if hub and type(hub.notify) == "function" then
                pcall(hub.notify, hub, "Radar", msg, 3, "radio")
            end
        end))
        playerPool[i] = slot
    end

    for i = 1, MAX_AR_BEACONS do
        local bb = Instance.new("BillboardGui")
        bb.Name = "GenesisArBeacon_" .. tostring(i)
        bb.AlwaysOnTop = true
        bb.MaxDistance = 1200
        bb.StudsOffset = Vector3.new(0, 18, 0)
        bb.Size = UDim2.fromOffset(176, 22)
        bb.Enabled = false
        bb.ResetOnSpawn = false
        bb.Parent = guiParent

        local pill = Instance.new("Frame")
        pill.Size = UDim2.fromScale(1, 1)
        pill.BackgroundColor3 = COLOR_BG
        pill.BackgroundTransparency = 0.12
        pill.BorderSizePixel = 0
        pill.Parent = bb
        makeCorner(pill, 0, 5)
        local stroke = makeStroke(pill, COLOR_ACTIVE, 1, 0.15)

        local lbl = Instance.new("TextLabel")
        lbl.Size = UDim2.new(1, -10, 1, 0)
        lbl.Position = UDim2.fromOffset(5, 0)
        lbl.BackgroundTransparency = 1
        lbl.Font = Enum.Font.GothamBold
        lbl.TextSize = 10
        lbl.TextColor3 = COLOR_TEXT
        lbl.TextTruncate = Enum.TextTruncate.AtEnd
        lbl.Text = ""
        lbl.Parent = pill

        arPool[i] = { gui = bb, stroke = stroke, label = lbl, lastSig = "" }
    end

    return zonePool, playerPool, arPool
end

-- --- Update Helpers ---
local function updateZoneBlips(zonePool, myPos, range, activeZoneId)
    local zones = Registry.getMonsterZones() or {}
    local idx = 0
    local primaryZone = nil
    local arCandidates = {}

    for _, z in ipairs(zones) do
        if type(z) == "table" and z.position and z.centerPart then
            local safe = false
            local sniper = false
            pcall(function()
                safe = CombatService.isZoneSafe(z) == true
            end)
            if not safe then
                pcall(function()
                    sniper = CombatService.isZoneSniperEligible(z, true) == true
                end)
            end
            local isActive = (activeZoneId ~= nil and z.id == activeZoneId)
            if isActive then
                primaryZone = z
            end
            local color = COLOR_DANGER
            if isActive then
                color = COLOR_BLITZ
            elseif safe then
                color = COLOR_ACTIVE
            elseif sniper then
                color = COLOR_GOLD
            end

            if isActive or safe or sniper then
                table.insert(arCandidates, { zone = z, active = isActive, safe = safe, color = color })
            end

            if idx < MAX_ZONE_BLIPS then
                idx = idx + 1
                local slot = zonePool[idx]
                local dx = z.position.X - myPos.X
                local dz = z.position.Z - myPos.Z
                local px, pz, clamped = projectToScope(dx, dz, range)
                slot.zone = z
                slot.btn.Position = UDim2.fromOffset(px, pz)
                slot.dot.BackgroundColor3 = color
                slot.dot.BackgroundTransparency = clamped and 0.35 or 0
                slot.dot.Size = isActive and UDim2.fromOffset(11, 11) or UDim2.fromOffset(9, 9)
                slot.tag.Text = "Z" .. tostring(z.id)
                slot.tag.TextColor3 = isActive and COLOR_BLITZ or COLOR_TEXT
                slot.btn.Visible = true
            end
        end
    end

    for i = idx + 1, MAX_ZONE_BLIPS do
        local slot = zonePool[i]
        slot.zone = nil
        slot.btn.Visible = false
    end

    return primaryZone, arCandidates
end

local function updatePlayerBlips(playerPool, myPos, range, proxRadius)
    local lp = Players.LocalPlayer
    local idx = 0
    local totalPlrs = 0
    local threatCount = 0
    local nearestProxThreat = nil
    local maxProx = tonumber(proxRadius) or 0

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp then
            totalPlrs = totalPlrs + 1
            local char = plr.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            if hrp then
                local color, label = classifyPlayer(plr)
                local dx = hrp.Position.X - myPos.X
                local dz = hrp.Position.Z - myPos.Z
                local dist = math.floor(math.sqrt((dx * dx) + (dz * dz)))
                if color == COLOR_DANGER then
                    threatCount = threatCount + 1
                    if maxProx > 0 and dist <= maxProx then
                        if (not nearestProxThreat) or dist < nearestProxThreat.dist then
                            nearestProxThreat = { name = plr.Name, dist = dist, label = label }
                        end
                    end
                end
                if idx < MAX_PLAYER_BLIPS then
                    idx = idx + 1
                    local slot = playerPool[idx]
                    local px, pz = projectToScope(dx, dz, range)
                    local verdict = label
                    if color == COLOR_DANGER and type(RadarService.inspectPlayer) == "function" then
                        local okInsp, insp = pcall(RadarService.inspectPlayer, plr)
                        if okInsp and type(insp) == "table" and type(insp.verdict) == "string" then
                            verdict = insp.verdict
                        end
                    end
                    slot.info = { name = plr.Name, dist = dist, verdict = verdict }
                    slot.btn.Position = UDim2.fromOffset(px, pz)
                    slot.dot.BackgroundColor3 = color
                    slot.btn.Visible = true
                end
            end
        end
    end

    for i = idx + 1, MAX_PLAYER_BLIPS do
        local slot = playerPool[i]
        slot.info = nil
        slot.btn.Visible = false
    end

    return totalPlrs, threatCount, nearestProxThreat
end

local function updateArBeacons(arPool, arCandidates, allowAr)
    if not allowAr then
        for i = 1, MAX_AR_BEACONS do
            local slot = arPool[i]
            if slot.gui.Enabled then
                slot.gui.Enabled = false
                slot.gui.Adornee = nil
                slot.lastSig = ""
            end
        end
        return
    end

    table.sort(arCandidates, function(a, b)
        if a.active ~= b.active then
            return a.active
        end
        if a.safe ~= b.safe then
            return a.safe
        end
        return a.zone.id > b.zone.id
    end)

    local yieldByZone = {}
    local okY, ySum = pcall(CombatService.getBlitzYieldSummary)
    if okY and type(ySum) == "table" then
        for _, entry in ipairs(ySum) do
            if type(entry) == "table" and entry.zoneId then
                yieldByZone[entry.zoneId] = entry
            end
        end
    end

    local used = 0
    for i = 1, math.min(MAX_AR_BEACONS, #arCandidates) do
        local item = arCandidates[i]
        local z = item.zone
        if z.centerPart and z.centerPart.Parent then
            used = used + 1
            local slot = arPool[used]
            local okM, liveMobs = pcall(Registry.getLiveMonsters, z.id)
            local liveCount = (okM and type(liveMobs) == "table") and #liveMobs or 0
            local yInfo = yieldByZone[z.id]
            local zTag = string.format("Z%d %s", z.id, string.upper(shortenZoneTag(z)))
            local text
            if liveCount > 0 then
                local rate = yInfo and formatShortRate(yInfo.shardsPerHr) or ""
                if rate ~= "" then
                    text = string.format("[%s] LIVE (%d) | %s", zTag, liveCount, rate)
                else
                    text = string.format("[%s] LIVE (%d)", zTag, liveCount)
                end
            else
                local resp = yInfo and tonumber(yInfo.waveRespawnSec) or nil
                if resp and resp > 0 then
                    text = string.format("[%s] RESPAWN ~%ds", zTag, math.max(1, math.floor(resp + 0.5)))
                else
                    text = string.format("[%s] RESPAWN ...", zTag)
                end
            end
            local sig = text .. "|" .. tostring(z.centerPart)
            if slot.lastSig ~= sig then
                slot.lastSig = sig
                slot.label.Text = text
                slot.stroke.Color = item.color
                slot.label.TextColor3 = liveCount > 0 and COLOR_TEXT or COLOR_MUTED
            end
            slot.gui.Adornee = z.centerPart
            slot.gui.Enabled = true
        end
    end

    for i = used + 1, MAX_AR_BEACONS do
        local slot = arPool[i]
        if slot.gui.Enabled then
            slot.gui.Enabled = false
            slot.gui.Adornee = nil
            slot.lastSig = ""
        end
    end
end

-- --- Factory ---
function TacticalRadar.create(hub, _opts)
    ensureIdentity(hub)
    local guiParent = resolveGuiParent()
    if not guiParent then
        return {
            screenGui = nil,
            update = function()
            end,
            setVisible = function()
            end,
            setArEnabled = function()
            end,
            setZoom = function()
            end,
            destroy = function()
            end,
        }
    end

    local existing = guiParent:FindFirstChild("GenesisTacticalRadar")
    if existing then
        pcall(function()
            existing:Destroy()
        end)
    end
    for i = 1, MAX_AR_BEACONS do
        local oldBb = guiParent:FindFirstChild("GenesisArBeacon_" .. tostring(i))
        if oldBb then
            pcall(function()
                oldBb:Destroy()
            end)
        end
    end

    local conns = {}
    local ui = buildShell(guiParent)
    local zonePool, playerPool, arPool = createBlipPools(ui.scope, guiParent, conns, hub)
    attachHeaderDrag(ui.header, ui.root, conns)

    local zoomIdx = 2
    local lastFooterSig = ""
    local destroyed = false
    local accentColor = resolveAccentColor(hub)
    local dangerBorderActive = false
    local unsubAccent = nil

    local function applyThemeAccent(col)
        if typeof(col) == "Color3" then
            accentColor = col
        end
        if ui.titleLbl then
            ui.titleLbl.TextColor3 = accentColor
        end
        if ui.meDot then
            ui.meDot.BackgroundColor3 = accentColor
        end
        if not dangerBorderActive then
            if ui.topAccent then
                ui.topAccent.BackgroundColor3 = accentColor
            end
            if ui.rootStroke then
                ui.rootStroke.Color = COLOR_BORDER
                ui.rootStroke.Transparency = 0
            end
        end
        local arOn = Config.get("ui_ar_beacons") == true
        if arOn then
            ui.arBtn.TextColor3 = accentColor
            ui.arStroke.Color = accentColor
        end
    end

    local function syncArButtonStyle()
        local arOn = Config.get("ui_ar_beacons") == true
        ui.arBtn.TextColor3 = arOn and accentColor or COLOR_MUTED
        ui.arStroke.Color = arOn and accentColor or COLOR_BORDER
    end

    local function syncZoomLabel()
        local lvl = ZOOM_LEVELS[zoomIdx] or ZOOM_LEVELS[2]
        ui.zoomBtn.Text = lvl.label
        ui.rangeLbl.Text = lvl.text
    end

    local function applyVisibility()
        local suppressed = isPerfSuppressed(hub)
        local wantRadar = (not suppressed) and (Config.get("ui_tactical_radar") == true)
        local wantAr = (not suppressed) and (Config.get("ui_ar_beacons") == true)
        if ui.screenGui.Enabled ~= wantRadar then
            ui.screenGui.Enabled = wantRadar
        end
        syncArButtonStyle()
        return wantRadar, wantAr
    end

    local function updateThreatRing(range)
        local isCombat = (State.isCombatEngaged == true) or (tostring(State.activeMode or "") == "Combat")
        local enabled = isCombat and (Config.get("surv_prox_farm_enabled") == true) or (not isCombat and Config.get("surv_prox_train_enabled") == true)
        local proxR = isCombat
            and (tonumber(Config.get("surv_prox_farm_radius")) or 160)
            or (tonumber(Config.get("surv_prox_train_radius")) or 140)
        if not enabled then
            ui.threatRing.Visible = false
            return 0
        end
        local diameter = math.clamp(math.floor((proxR / math.max(range, 1)) * SCOPE_SIZE), 12, SCOPE_SIZE)
        ui.threatRing.Size = UDim2.fromOffset(diameter, diameter)
        ui.threatRing.Visible = true
        return proxR
    end

    local ctrl = {
        screenGui = ui.screenGui,
    }

    function ctrl:setZoom(nextIdxOrRange)
        if destroyed then
            return
        end
        if type(nextIdxOrRange) == "number" then
            if nextIdxOrRange >= 1 and nextIdxOrRange <= #ZOOM_LEVELS then
                zoomIdx = math.floor(nextIdxOrRange)
            else
                for i, lvl in ipairs(ZOOM_LEVELS) do
                    if lvl.range >= nextIdxOrRange then
                        zoomIdx = i
                        break
                    end
                end
            end
        end
        ensureIdentity(hub)
        pcall(syncZoomLabel)
        self:update()
    end

    function ctrl:setVisible(flag)
        if destroyed then
            return
        end
        Config.set("ui_tactical_radar", flag == true)
        ensureIdentity(hub)
        pcall(applyVisibility)
        if flag == true then
            self:update()
        end
    end

    function ctrl:setArEnabled(flag)
        if destroyed then
            return
        end
        Config.set("ui_ar_beacons", flag == true)
        ensureIdentity(hub)
        local _, wantAr = applyVisibility()
        if not wantAr then
            pcall(updateArBeacons, arPool, {}, false)
        else
            self:update()
        end
    end

    function ctrl:update()
        if destroyed then
            return
        end
        ensureIdentity(hub)
        local wantRadar, wantAr = applyVisibility()
        if not wantRadar and not wantAr then
            updateArBeacons(arPool, {}, false)
            return
        end

        local myHrp = State.getHRP()
        if not myHrp then
            updateArBeacons(arPool, {}, false)
            return
        end
        local myPos = myHrp.Position
        local range = (ZOOM_LEVELS[zoomIdx] or ZOOM_LEVELS[2]).range
        local activeZoneId = getActiveZoneId()

        local proxRadius = updateThreatRing(range)
        local primaryZone, arCandidates = updateZoneBlips(zonePool, myPos, range, activeZoneId)
        local totalPlrs, threatCount, nearestProxThreat = updatePlayerBlips(playerPool, myPos, range, proxRadius)
        updateArBeacons(arPool, arCandidates, wantAr)

        if wantRadar then
            if nearestProxThreat then
                dangerBorderActive = true
                local pulse = 0.25 + (0.25 * math.sin(os.clock() * 6.0))
                if ui.rootStroke then
                    ui.rootStroke.Color = COLOR_DANGER
                    ui.rootStroke.Transparency = math.clamp(pulse, 0, 0.65)
                end
                if ui.topAccent then
                    ui.topAccent.BackgroundColor3 = COLOR_DANGER
                end
            elseif dangerBorderActive then
                dangerBorderActive = false
                if ui.rootStroke then
                    ui.rootStroke.Color = COLOR_BORDER
                    ui.rootStroke.Transparency = 0
                end
                if ui.topAccent then
                    ui.topAccent.BackgroundColor3 = accentColor
                end
            end

            local footerText
            if nearestProxThreat then
                footerText = string.format("THREAT: %s (%dm)", tostring(nearestProxThreat.name), tonumber(nearestProxThreat.dist) or 0)
            else
                local zLabel = primaryZone and ("Z" .. tostring(primaryZone.id) .. " " .. shortenZoneTag(primaryZone)) or "Roaming"
                local statusTag = (threatCount > 0) and ("Threat:" .. tostring(threatCount)) or "Safe"
                footerText = string.format("%s | Plrs: %d | %s", zLabel, totalPlrs, statusTag)
            end
            if footerText ~= lastFooterSig then
                lastFooterSig = footerText
                ui.footer.Text = footerText
                ui.footer.TextColor3 = (nearestProxThreat or threatCount > 0) and COLOR_DANGER or COLOR_MUTED
            end
        end
    end

    function ctrl:destroy()
        if destroyed then
            return
        end
        destroyed = true
        if type(unsubAccent) == "function" then
            pcall(unsubAccent)
            unsubAccent = nil
        end
        for _, c in ipairs(conns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        conns = {}
        for i = 1, MAX_AR_BEACONS do
            local slot = arPool[i]
            if slot and slot.gui then
                pcall(function()
                    slot.gui:Destroy()
                end)
            end
        end
        if ui.screenGui then
            pcall(function()
                ui.screenGui:Destroy()
            end)
        end
    end

    table.insert(conns, ui.zoomBtn.MouseButton1Click:Connect(function()
        zoomIdx = (zoomIdx % #ZOOM_LEVELS) + 1
        syncZoomLabel()
        ctrl:update()
    end))

    table.insert(conns, ui.arBtn.MouseButton1Click:Connect(function()
        local nextVal = not (Config.get("ui_ar_beacons") == true)
        ctrl:setArEnabled(nextVal)
        local tog = hub and hub.Toggles and hub.Toggles.ui_ar_beacons
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, nextVal)
        end
        if hub and type(hub.notify) == "function" then
            pcall(hub.notify, hub, "AR Beacons", nextVal and "3D World AR Beacons enabled" or "3D World AR Beacons disabled", 2, "compass")
        end
    end))

    table.insert(conns, ui.closeBtn.MouseButton1Click:Connect(function()
        ctrl:setVisible(false)
        local tog = hub and hub.Toggles and hub.Toggles.ui_tactical_radar
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, false)
        end
    end))

    unsubAccent = subscribeThemeAccent(hub, function(nextCol)
        if not destroyed then
            applyThemeAccent(nextCol)
        end
    end)
    applyThemeAccent(accentColor)
    syncZoomLabel()
    applyVisibility()
    return ctrl
end

return TacticalRadar
