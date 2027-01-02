-- --- Services ---
local CoreGui = game:GetService("CoreGui")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

-- --- Design Tokens & Theme Presets ---
local TOKENS = {
    BASE = Color3.fromHex("090B0F"),
    SURFACE = Color3.fromHex("12151E"),
    ELEVATED = Color3.fromHex("1A1F2C"),
    BORDER = Color3.fromHex("252B3B"),
    GOLD = Color3.fromHex("F5B82E"),
    GREEN = Color3.fromHex("34D399"),
    AMBER = Color3.fromHex("FBBF24"),
    ORANGE = Color3.fromHex("F97316"),
    RED = Color3.fromHex("F87171"),
    CYAN = Color3.fromHex("38BDF8"),
    TEXT = Color3.fromHex("F1F5F9"),
    MUTED = Color3.fromHex("94A3B8"),
    DIM = Color3.fromHex("64748B"),
    OLED_BG = Color3.fromHex("050608"),
    FONT_MED = Font.fromEnum(Enum.Font.GothamMedium),
    FONT_BOLD = Font.fromEnum(Enum.Font.GothamBold),
    MIN_TEXT_SIZE = 11,
    BADGE_TEXT_SIZE = 10,
    MIN_TAP_H = 36,
    PRIMARY_TAP_H = 40,
    SLIDER_HIT_H = 40,
    DEFAULT_FOOTER = "SPTS - Genesis Hub",
}

local ACCENT_PRESETS = {
    { name = "Obsidian Gold", color = Color3.fromHex("F5B82E") },
    { name = "Emerald Tactical", color = Color3.fromHex("34D399") },
    { name = "Crimson Apex", color = Color3.fromHex("F87171") },
    { name = "Cyber Cyan", color = Color3.fromHex("38BDF8") },
}

local ACCENT_BY_NAME = {}
for _, preset in ipairs(ACCENT_PRESETS) do
    ACCENT_BY_NAME[string.lower(preset.name)] = preset.color
end

local SEMANTIC_COLORS = {
    green = TOKENS.GREEN,
    active = TOKENS.GREEN,
    success = TOKENS.GREEN,
    ok = TOKENS.GREEN,
    amber = TOKENS.AMBER,
    warn = TOKENS.AMBER,
    warning = TOKENS.AMBER,
    retreat = TOKENS.AMBER,
    orange = TOKENS.ORANGE,
    partial = TOKENS.ORANGE,
    red = TOKENS.RED,
    danger = TOKENS.RED,
    error = TOKENS.RED,
    paused = TOKENS.RED,
    cyan = TOKENS.CYAN,
    info = TOKENS.CYAN,
    blitz = TOKENS.CYAN,
    muted = TOKENS.MUTED,
    idle = TOKENS.DIM,
    text = TOKENS.TEXT,
}

local COMPACT_SUFFIXES = { "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc" }
local LOGO_CANDIDATES = {
    "GenesisHub/assets/genesis_logo.png",
    "GenesisHub/assets/genesis_logo_v2.png",
}

-- --- Identity, Parent & Core Helpers ---
local H = {}

function H.getThreadIdentity()
    local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
    if type(getter) == "function" then
        local ok, id = pcall(getter)
        if ok and type(id) == "number" then
            return id
        end
    end
    return nil
end

function H.setThreadIdentity(level)
    local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
    if type(setter) ~= "function" then
        return false
    end
    local ok = pcall(setter, level)
    return ok == true
end

function H.elevateIdentity()
    local cur = H.getThreadIdentity()
    if cur and cur >= 8 then
        return cur
    end
    if H.setThreadIdentity(8) then
        return 8
    end
    if (not cur or cur < 7) and H.setThreadIdentity(7) then
        return 7
    end
    return cur
end

function H.getUiRoot()
    H.elevateIdentity()
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then
            return hui
        end
    end
    if CoreGui then
        local okProbe = pcall(function()
            return CoreGui.Name
        end)
        if okProbe then
            return CoreGui
        end
    end
    local lp = Players.LocalPlayer
    if lp then
        local pg = lp:FindFirstChildOfClass("PlayerGui")
        if pg then
            return pg
        end
    end
    return CoreGui
end

function H.resolveLogoAsset()
    if type(getcustomasset) ~= "function" or type(isfile) ~= "function" then
        return nil
    end
    for _, path in ipairs(LOGO_CANDIDATES) do
        local okExists, exists = pcall(isfile, path)
        if okExists and exists == true then
            local okAsset, asset = pcall(getcustomasset, path)
            if okAsset and type(asset) == "string" and #asset > 0 then
                return asset
            end
        end
    end
    return nil
end

function H.sanitizeNumber(val, fallback)
    local n = tonumber(val)
    if type(n) ~= "number" or n ~= n or math.abs(n) == math.huge then
        return fallback or 0
    end
    return n
end

function H.resolveColor(colorOrState, accentCol, fallback)
    if typeof(colorOrState) == "Color3" then
        return colorOrState
    end
    if type(colorOrState) == "string" then
        local key = string.lower(colorOrState)
        if key == "gold" or key == "accent" or key == "primary" then
            return accentCol or TOKENS.GOLD
        end
        if SEMANTIC_COLORS[key] then
            return SEMANTIC_COLORS[key]
        end
        if ACCENT_BY_NAME[key] then
            return ACCENT_BY_NAME[key]
        end
        local clean = string.gsub(colorOrState, "^#", "")
        if #clean == 6 then
            local ok, col = pcall(Color3.fromHex, clean)
            if ok and col then
                return col
            end
        end
    end
    return fallback or accentCol or TOKENS.GOLD
end

function H.darken(col, factor)
    local f = math.clamp(H.sanitizeNumber(factor, 0.55), 0, 1)
    return Color3.new(col.R * f, col.G * f, col.B * f)
end

function H.formatCompact(val)
    local n = H.sanitizeNumber(val, 0)
    if n < 0 then
        return "-" .. H.formatCompact(-n)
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

function H.getViewportSize()
    local cam = Workspace and Workspace.CurrentCamera
    if cam and cam.ViewportSize and cam.ViewportSize.X > 0 and cam.ViewportSize.Y > 0 then
        return cam.ViewportSize
    end
    return Vector2.new(960, 540)
end

function H.countTree(root)
    if not root or typeof(root) ~= "Instance" or not root.Parent then
        return 0
    end
    local total = 0
    local stack = { root }
    local top = 1
    while top > 0 do
        local cur = stack[top]
        stack[top] = nil
        top = top - 1
        total = total + 1
        local children = cur:GetChildren()
        for i = 1, #children do
            top = top + 1
            stack[top] = children[i]
        end
    end
    return total
end

function H.disconnectAll(conns)
    if type(conns) ~= "table" then
        return
    end
    for i = #conns, 1, -1 do
        local c = conns[i]
        conns[i] = nil
        if c then
            pcall(function()
                c:Disconnect()
            end)
        end
    end
end

function H.safeDestroy(inst)
    if inst and typeof(inst) == "Instance" then
        pcall(function()
            if inst.Parent then
                inst:Destroy()
            end
        end)
    end
end

function H.destroyOldGui(root, name)
    if not root or type(name) ~= "string" then
        return
    end
    pcall(function()
        local old = root:FindFirstChild(name)
        if old then
            old:Destroy()
        end
    end)
end

function H.corner(parent, px)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, px or 6)
    c.Parent = parent
    return c
end

function H.stroke(parent, color, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Color = color or TOKENS.BORDER
    s.Thickness = thickness or 1
    s.Transparency = transparency or 0
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = parent
    return s
end

function H.pad(parent, l, r, t, b)
    local p = Instance.new("UIPadding")
    p.PaddingLeft = UDim.new(0, l or 8)
    p.PaddingRight = UDim.new(0, r or l or 8)
    p.PaddingTop = UDim.new(0, t or 6)
    p.PaddingBottom = UDim.new(0, b or t or 6)
    p.Parent = parent
    return p
end

function H.label(parent, props)
    props = props or {}
    local lbl = Instance.new("TextLabel")
    lbl.Name = props.name or "Label"
    lbl.Size = props.size or UDim2.new(1, 0, 0, 18)
    if props.pos then
        lbl.Position = props.pos
    end
    if props.anchor then
        lbl.AnchorPoint = props.anchor
    end
    lbl.BackgroundTransparency = props.bgTrans ~= nil and props.bgTrans or 1
    if props.bg then
        lbl.BackgroundColor3 = props.bg
    end
    lbl.BorderSizePixel = 0
    lbl.FontFace = props.bold and TOKENS.FONT_BOLD or TOKENS.FONT_MED
    local floor = props.isBadge and TOKENS.BADGE_TEXT_SIZE or TOKENS.MIN_TEXT_SIZE
    lbl.TextSize = math.max(floor, math.floor(H.sanitizeNumber(props.textSize, 12)))
    lbl.TextColor3 = props.color or TOKENS.TEXT
    lbl.TextXAlignment = props.alignX or Enum.TextXAlignment.Left
    lbl.TextYAlignment = props.alignY or Enum.TextYAlignment.Center
    lbl.TextTruncate = props.truncate or Enum.TextTruncate.AtEnd
    lbl.TextWrapped = props.wrap == true
    lbl.RichText = props.rich == true
    lbl.Text = tostring(props.text or "")
    if props.autoY then
        lbl.AutomaticSize = Enum.AutomaticSize.Y
    end
    if props.order then
        lbl.LayoutOrder = props.order
    end
    if props.z then
        lbl.ZIndex = props.z
    end
    lbl.Parent = parent
    return lbl
end

function H.button(parent, props)
    props = props or {}
    local btn = Instance.new("TextButton")
    btn.Name = props.name or "Button"
    btn.Size = props.size or UDim2.new(1, 0, 0, TOKENS.MIN_TAP_H)
    if props.pos then
        btn.Position = props.pos
    end
    if props.anchor then
        btn.AnchorPoint = props.anchor
    end
    btn.BackgroundColor3 = props.bg or TOKENS.ELEVATED
    btn.BackgroundTransparency = props.bgTrans ~= nil and props.bgTrans or 0
    btn.BorderSizePixel = 0
    btn.AutoButtonColor = false
    btn.FontFace = props.bold ~= false and TOKENS.FONT_BOLD or TOKENS.FONT_MED
    local floor = props.isBadge and TOKENS.BADGE_TEXT_SIZE or TOKENS.MIN_TEXT_SIZE
    btn.TextSize = math.max(floor, math.floor(H.sanitizeNumber(props.textSize, 12)))
    btn.TextColor3 = props.color or TOKENS.TEXT
    btn.TextXAlignment = props.alignX or Enum.TextXAlignment.Center
    btn.TextTruncate = Enum.TextTruncate.AtEnd
    btn.TextWrapped = false
    btn.Text = tostring(props.text or "")
    if props.order then
        btn.LayoutOrder = props.order
    end
    if props.z then
        btn.ZIndex = props.z
    end
    btn.Parent = parent
    return btn
end

function H.copyArray(list)
    local out = {}
    if type(list) == "table" then
        for i = 1, #list do
            out[i] = list[i]
        end
    end
    return out
end

function H.normalizeArraySelection(raw, options)
    local out = {}
    local seen = {}
    if type(raw) ~= "table" then
        return out
    end
    if #raw > 0 then
        for i = 1, #raw do
            local v = raw[i]
            if v ~= nil and not seen[v] then
                seen[v] = true
                table.insert(out, v)
            end
        end
        return out
    end
    if type(options) == "table" and #options > 0 then
        for i = 1, #options do
            local opt = options[i]
            if raw[opt] == true and not seen[opt] then
                seen[opt] = true
                table.insert(out, opt)
            end
        end
    else
        for k, v in pairs(raw) do
            if v == true and not seen[k] then
                seen[k] = true
                table.insert(out, k)
            end
        end
    end
    return out
end

function H.arrayContains(arr, val)
    for i = 1, #arr do
        if arr[i] == val then
            return true
        end
    end
    return false
end

function H.arraysEqual(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    if #a ~= #b then
        return false
    end
    for i = 1, #a do
        if a[i] ~= b[i] then
            return false
        end
    end
    return true
end

function H.readConfigValue(kernel, opts, id, fallback)
    local cfg = (type(opts) == "table" and opts.config) or (kernel and kernel._config)
    local key = (type(opts) == "table" and opts.configKey) or id
    if type(cfg) == "table" and type(cfg.get) == "function" and type(key) == "string" and #key > 0 then
        local ok, val = pcall(cfg.get, key)
        if ok and val ~= nil then
            return val
        end
    end
    return fallback
end

function H.writeConfigValue(kernel, opts, id, val)
    local cfg = (type(opts) == "table" and opts.config) or (kernel and kernel._config)
    local key = (type(opts) == "table" and opts.configKey) or id
    if type(cfg) == "table" and type(cfg.set) == "function" and type(key) == "string" and #key > 0 then
        pcall(cfg.set, key, val)
    end
end

function H.registerVisibility(kernel, rootObj, opts)
    if not kernel or not rootObj or type(opts) ~= "table" or type(opts.visibleWhen) ~= "function" then
        return
    end
    local entry = { obj = rootObj, fn = opts.visibleWhen }
    table.insert(kernel._visibilityWatchers, entry)
    local ok, vis = pcall(opts.visibleWhen)
    rootObj.Visible = (ok and vis == true)
end

function H.registerAutoSearch(kernel, workspaceId, labelText, onFocus)
    if not kernel or type(labelText) ~= "string" or #labelText == 0 then
        return
    end
    if workspaceId then
        kernel:registerSearchItem(labelText, workspaceId, onFocus)
    end
end

-- --- Native Input Components ---
local Inputs = {}
local bindSectionApi

function Inputs.addSectionHeader(kernel, parent, title, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local row = Instance.new("Frame")
    row.Name = "SectionHeader"
    row.Size = UDim2.new(1, 0, 0, 26)
    row.BackgroundTransparency = 1
    row.Parent = parent

    local accent = Instance.new("Frame")
    accent.Size = UDim2.fromOffset(3, 14)
    accent.Position = UDim2.new(0, 0, 0.5, 0)
    accent.AnchorPoint = Vector2.new(0, 0.5)
    accent.BackgroundColor3 = kernel:getAccentColor()
    accent.BorderSizePixel = 0
    accent.Parent = row
    H.corner(accent, 2)
    table.insert(kernel._accentTargets, { inst = accent, prop = "BackgroundColor3" })

    local lbl = H.label(row, {
        name = "Title",
        size = UDim2.new(1, -10, 1, 0),
        pos = UDim2.fromOffset(10, 0),
        bold = true,
        textSize = 11,
        color = TOKENS.MUTED,
        text = string.upper(tostring(title or "")),
    })

    local line = Instance.new("Frame")
    line.Size = UDim2.new(1, 0, 0, 1)
    line.Position = UDim2.new(0, 0, 1, -1)
    line.BackgroundColor3 = TOKENS.BORDER
    line.BorderSizePixel = 0
    line.Parent = row

    H.registerVisibility(kernel, row, opts)
    local ctrl = { frame = row }
    function ctrl:setTitle(text)
        lbl.Text = string.upper(tostring(text or ""))
    end
    function ctrl:setVisible(v)
        row.Visible = v == true
    end
    function ctrl:destroy()
        H.safeDestroy(row)
    end
    return ctrl
end

function Inputs.addParagraph(kernel, parent, text, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local lbl = H.label(parent, {
        name = "Paragraph",
        size = UDim2.new(1, 0, 0, 0),
        autoY = true,
        wrap = true,
        rich = opts.richText ~= false,
        textSize = math.max(TOKENS.MIN_TEXT_SIZE, H.sanitizeNumber(opts.textSize, 11)),
        color = H.resolveColor(opts.color, kernel:getAccentColor(), TOKENS.MUTED),
        alignY = Enum.TextYAlignment.Top,
        text = tostring(text or ""),
    })
    H.registerVisibility(kernel, lbl, opts)
    local lastText = tostring(text or "")
    local ctrl = { frame = lbl }
    function ctrl:setText(nextText)
        local s = tostring(nextText or "")
        if s == lastText then
            return
        end
        lastText = s
        H.elevateIdentity()
        lbl.Text = s
    end
    function ctrl:setVisible(v)
        lbl.Visible = v == true
    end
    function ctrl:destroy()
        H.safeDestroy(lbl)
    end
    return ctrl
end

function Inputs.addToggle(kernel, parent, workspaceId, id, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or id or "Toggle")
    local initial = H.readConfigValue(kernel, opts, id, opts.default)
    if initial == nil then
        initial = opts.Default == true
    end
    local value = initial == true

    local row = H.button(parent, {
        name = "Toggle_" .. tostring(id or "item"),
        size = UDim2.new(1, 0, 0, 38),
        bg = TOKENS.ELEVATED,
        text = "",
    })
    H.corner(row, 7)
    local rowStroke = H.stroke(row, TOKENS.BORDER, 1)

    local lbl = H.label(row, {
        size = UDim2.new(1, -68, 1, 0),
        pos = UDim2.fromOffset(10, 0),
        textSize = 12,
        color = TOKENS.TEXT,
        text = labelText,
    })

    local pill = Instance.new("Frame")
    pill.Size = UDim2.fromOffset(44, 22)
    pill.Position = UDim2.new(1, -10, 0.5, 0)
    pill.AnchorPoint = Vector2.new(1, 0.5)
    pill.BackgroundColor3 = TOKENS.BASE
    pill.BorderSizePixel = 0
    pill.Parent = row
    H.corner(pill, 11)
    local pillStroke = H.stroke(pill, TOKENS.BORDER, 1)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(16, 16)
    knob.AnchorPoint = Vector2.new(0, 0.5)
    knob.BackgroundColor3 = TOKENS.TEXT
    knob.BorderSizePixel = 0
    knob.Parent = pill
    H.corner(knob, 8)

    local function paint()
        local acc = kernel:getAccentColor()
        pill.BackgroundColor3 = value and acc or TOKENS.BASE
        pillStroke.Color = value and acc or TOKENS.BORDER
        knob.Position = value and UDim2.new(1, -19, 0.5, 0) or UDim2.new(0, 3, 0.5, 0)
        knob.BackgroundColor3 = value and TOKENS.BASE or TOKENS.MUTED
        rowStroke.Color = value and H.darken(acc, 0.72) or TOKENS.BORDER
    end
    paint()

    local conns = {}
    local onChange = opts.onChange or opts.callback or opts.Callback
    local ctrl = { id = id, frame = row }

    function ctrl:getValue()
        return value
    end
    function ctrl:setValue(nextVal, silent)
        local boolVal = nextVal == true
        if boolVal == value then
            paint()
            return
        end
        value = boolVal
        H.elevateIdentity()
        paint()
        if silent ~= true then
            H.writeConfigValue(kernel, opts, id, value)
            if type(onChange) == "function" then
                pcall(onChange, value)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:setText(t)
        lbl.Text = tostring(t or "")
    end
    function ctrl:setVisible(v)
        row.Visible = v == true
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(row)
    end

    table.insert(conns, row.MouseButton1Click:Connect(function()
        ctrl:setValue(not value, false)
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paint()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    H.registerVisibility(kernel, row, opts)
    H.registerAutoSearch(kernel, workspaceId, labelText, function()
        ctrl:setValue(not value, false)
    end)
    kernel:registerControl(id, ctrl)
    return ctrl
end

function Inputs.addSlider(kernel, parent, workspaceId, id, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or id or "Slider")
    local minVal = H.sanitizeNumber(opts.min or opts.Min, 0)
    local maxVal = H.sanitizeNumber(opts.max or opts.Max, 100)
    if maxVal <= minVal then
        maxVal = minVal + 1
    end
    local step = H.sanitizeNumber(opts.step or opts.Step, 1)
    if step <= 0 then
        step = 1
    end
    local decimals = math.max(0, math.floor(H.sanitizeNumber(opts.decimals or opts.Rounding, (step < 1) and 2 or 0)))
    local suffix = tostring(opts.suffix or opts.Suffix or "")
    local rawInit = H.readConfigValue(kernel, opts, id, opts.default ~= nil and opts.default or opts.Default)
    local value = math.clamp(H.sanitizeNumber(rawInit, minVal), minVal, maxVal)

    local function snap(v)
        local clamped = math.clamp(H.sanitizeNumber(v, minVal), minVal, maxVal)
        local steps = math.floor(((clamped - minVal) / step) + 0.5)
        local snapped = math.clamp(minVal + (steps * step), minVal, maxVal)
        local pow = 10 ^ decimals
        return math.floor(snapped * pow + 0.5) / pow
    end
    value = snap(value)

    local card = Instance.new("Frame")
    card.Name = "Slider_" .. tostring(id or "item")
    card.Size = UDim2.new(1, 0, 0, 62)
    card.BackgroundColor3 = TOKENS.ELEVATED
    card.BorderSizePixel = 0
    card.Parent = parent
    H.corner(card, 7)
    H.stroke(card, TOKENS.BORDER, 1)

    local titleLbl = H.label(card, {
        size = UDim2.new(0.64, -10, 0, 18),
        pos = UDim2.fromOffset(10, 4),
        textSize = 11,
        color = TOKENS.TEXT,
        text = labelText,
    })

    local valLbl = H.label(card, {
        size = UDim2.new(0.36, -10, 0, 18),
        pos = UDim2.new(0.64, 0, 0, 4),
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        alignX = Enum.TextXAlignment.Right,
        text = "",
    })

    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -16, 0, TOKENS.SLIDER_HIT_H)
    row.Position = UDim2.fromOffset(8, 20)
    row.BackgroundTransparency = 1
    row.Parent = card

    local minusBtn = H.button(row, {
        name = "StepMinus",
        size = UDim2.fromOffset(TOKENS.MIN_TAP_H, TOKENS.MIN_TAP_H),
        pos = UDim2.new(0, 0, 0.5, 0),
        anchor = Vector2.new(0, 0.5),
        bg = TOKENS.SURFACE,
        textSize = 15,
        text = "-",
    })
    H.corner(minusBtn, 6)
    H.stroke(minusBtn, TOKENS.BORDER, 1)

    local plusBtn = H.button(row, {
        name = "StepPlus",
        size = UDim2.fromOffset(TOKENS.MIN_TAP_H, TOKENS.MIN_TAP_H),
        pos = UDim2.new(1, 0, 0.5, 0),
        anchor = Vector2.new(1, 0.5),
        bg = TOKENS.SURFACE,
        textSize = 15,
        text = "+",
    })
    H.corner(plusBtn, 6)
    H.stroke(plusBtn, TOKENS.BORDER, 1)

    local hitTrack = Instance.new("Frame")
    hitTrack.Name = "TrackHit"
    hitTrack.Size = UDim2.new(1, -(TOKENS.MIN_TAP_H * 2 + 16), 1, 0)
    hitTrack.Position = UDim2.fromOffset(TOKENS.MIN_TAP_H + 8, 0)
    hitTrack.BackgroundTransparency = 1
    hitTrack.Active = true
    hitTrack.Parent = row

    local rail = Instance.new("Frame")
    rail.Size = UDim2.new(1, 0, 0, 6)
    rail.Position = UDim2.fromScale(0, 0.5)
    rail.AnchorPoint = Vector2.new(0, 0.5)
    rail.BackgroundColor3 = TOKENS.BASE
    rail.BorderSizePixel = 0
    rail.Parent = hitTrack
    H.corner(rail, 3)

    local fill = Instance.new("Frame")
    fill.Size = UDim2.fromScale(0, 1)
    fill.BackgroundColor3 = kernel:getAccentColor()
    fill.BorderSizePixel = 0
    fill.Parent = rail
    H.corner(fill, 3)

    local thumb = Instance.new("Frame")
    thumb.Size = UDim2.fromOffset(16, 16)
    thumb.AnchorPoint = Vector2.new(0.5, 0.5)
    thumb.Position = UDim2.fromScale(0, 0.5)
    thumb.BackgroundColor3 = TOKENS.TEXT
    thumb.BorderSizePixel = 0
    thumb.ZIndex = 3
    thumb.Parent = rail
    H.corner(thumb, 8)
    local thumbStroke = H.stroke(thumb, kernel:getAccentColor(), 2)

    local fmt = decimals > 0 and ("%." .. tostring(decimals) .. "f%s") or ("%.0f%s")
    local function paint()
        local acc = kernel:getAccentColor()
        local frac = math.clamp((value - minVal) / (maxVal - minVal), 0, 1)
        fill.Size = UDim2.fromScale(frac, 1)
        fill.BackgroundColor3 = acc
        thumb.Position = UDim2.fromScale(frac, 0.5)
        thumbStroke.Color = acc
        valLbl.TextColor3 = acc
        valLbl.Text = string.format(fmt, value, suffix)
    end
    paint()

    local conns = {}
    local dragInput = nil
    local onChange = opts.onChange or opts.callback or opts.Callback
    local ctrl = { id = id, frame = card }

    function ctrl:getValue()
        return value
    end
    function ctrl:setValue(nextVal, silent)
        local snapped = snap(nextVal)
        if snapped == value then
            paint()
            return
        end
        value = snapped
        H.elevateIdentity()
        paint()
        if silent ~= true then
            H.writeConfigValue(kernel, opts, id, value)
            if type(onChange) == "function" then
                pcall(onChange, value)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:setTitle(t)
        titleLbl.Text = tostring(t or "")
    end
    function ctrl:setVisible(v)
        card.Visible = v == true
        if v ~= true then
            dragInput = nil
        end
    end
    function ctrl:destroy()
        dragInput = nil
        H.disconnectAll(conns)
        H.safeDestroy(card)
    end

    local function applyInputX(posX)
        local absPos = rail.AbsolutePosition.X
        local absW = rail.AbsoluteSize.X
        if absW <= 1 then
            return
        end
        local ratio = math.clamp((posX - absPos) / absW, 0, 1)
        ctrl:setValue(minVal + (ratio * (maxVal - minVal)), false)
    end

    table.insert(conns, hitTrack.InputBegan:Connect(function(input)
        if dragInput ~= nil then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
            applyInputX(input.Position.X)
        end
    end))
    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if dragInput == nil then
            return
        end
        if not card.Parent or not card.Visible or not kernel:isDeckVisible() then
            dragInput = nil
            return
        end
        local isMatchingMouse = (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
        local isMatchingTouch = (dragInput.UserInputType == Enum.UserInputType.Touch and input == dragInput)
        if isMatchingMouse or isMatchingTouch then
            applyInputX(input.Position.X)
        end
    end))
    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        if dragInput ~= nil and input == dragInput then
            dragInput = nil
        end
    end))
    table.insert(conns, minusBtn.MouseButton1Click:Connect(function()
        ctrl:setValue(value - step, false)
    end))
    table.insert(conns, plusBtn.MouseButton1Click:Connect(function()
        ctrl:setValue(value + step, false)
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paint()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    H.registerVisibility(kernel, card, opts)
    H.registerAutoSearch(kernel, workspaceId, labelText, nil)
    kernel:registerControl(id, ctrl)
    return ctrl
end

function Inputs.addDropdown(kernel, parent, workspaceId, id, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or id or "Select")
    local options = H.copyArray(opts.options or opts.Values or {})
    local rawInit = H.readConfigValue(kernel, opts, id, opts.default ~= nil and opts.default or opts.Default)
    local value = rawInit
    if value == nil and #options > 0 then
        value = options[1]
    end
    local isOpen = false

    local root = Instance.new("Frame")
    root.Name = "Dropdown_" .. tostring(id or "item")
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundTransparency = 1
    root.Parent = parent

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = root

    local header = H.button(root, {
        name = "Header",
        size = UDim2.new(1, 0, 0, TOKENS.PRIMARY_TAP_H),
        bg = TOKENS.ELEVATED,
        text = "",
        order = 1,
    })
    H.corner(header, 7)
    local hStroke = H.stroke(header, TOKENS.BORDER, 1)

    local lbl = H.label(header, {
        size = UDim2.new(0.48, -10, 1, 0),
        pos = UDim2.fromOffset(10, 0),
        textSize = 11,
        color = TOKENS.MUTED,
        text = labelText,
    })

    local valLbl = H.label(header, {
        size = UDim2.new(0.52, -26, 1, 0),
        pos = UDim2.new(0.48, 0, 0, 0),
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        alignX = Enum.TextXAlignment.Right,
        text = tostring(value or "--"),
    })

    local chev = H.label(header, {
        size = UDim2.fromOffset(18, TOKENS.PRIMARY_TAP_H),
        pos = UDim2.new(1, -22, 0, 0),
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        alignX = Enum.TextXAlignment.Center,
        text = "v",
    })

    local tray = Instance.new("Frame")
    tray.Name = "Tray"
    tray.Size = UDim2.new(1, 0, 0, 0)
    tray.AutomaticSize = Enum.AutomaticSize.Y
    tray.BackgroundColor3 = TOKENS.BASE
    tray.BorderSizePixel = 0
    tray.Visible = false
    tray.LayoutOrder = 2
    tray.Parent = root
    H.corner(tray, 7)
    H.stroke(tray, TOKENS.BORDER, 1)
    H.pad(tray, 6, 6, 6, 6)

    local trayLayout = Instance.new("UIListLayout")
    trayLayout.FillDirection = Enum.FillDirection.Vertical
    trayLayout.Padding = UDim.new(0, 4)
    trayLayout.SortOrder = Enum.SortOrder.LayoutOrder
    trayLayout.Parent = tray

    local conns = {}
    local rowConns = {}
    local rowButtons = {}
    local onChange = opts.onChange or opts.callback or opts.Callback
    local ctrl = { id = id, frame = root }

    local function paintHeader()
        local acc = kernel:getAccentColor()
        valLbl.Text = tostring(value ~= nil and value or "--")
        chev.Text = isOpen and "^" or "v"
        chev.TextColor3 = acc
        hStroke.Color = isOpen and acc or TOKENS.BORDER
        for _, entry in ipairs(rowButtons) do
            local sel = (entry.val == value)
            entry.btn.BackgroundColor3 = sel and TOKENS.ELEVATED or TOKENS.SURFACE
            entry.btn.TextColor3 = sel and acc or TOKENS.TEXT
            entry.stroke.Color = sel and acc or TOKENS.BORDER
        end
    end

    local function rebuildRows()
        H.disconnectAll(rowConns)
        for _, entry in ipairs(rowButtons) do
            H.safeDestroy(entry.btn)
        end
        rowButtons = {}
        for i, opt in ipairs(options) do
            local btn = H.button(tray, {
                name = "Opt_" .. tostring(i),
                size = UDim2.new(1, 0, 0, TOKENS.MIN_TAP_H),
                bg = TOKENS.SURFACE,
                textSize = 11,
                alignX = Enum.TextXAlignment.Left,
                text = tostring(opt),
                order = i,
            })
            H.corner(btn, 6)
            H.pad(btn, 10, 10, 0, 0)
            local st = H.stroke(btn, TOKENS.BORDER, 1)
            table.insert(rowButtons, { val = opt, btn = btn, stroke = st })
            table.insert(rowConns, btn.MouseButton1Click:Connect(function()
                isOpen = false
                tray.Visible = false
                ctrl:setValue(opt, false)
            end))
        end
        paintHeader()
    end
    rebuildRows()

    function ctrl:getValue()
        return value
    end
    function ctrl:setValue(nextVal, silent)
        if nextVal == value then
            paintHeader()
            return
        end
        value = nextVal
        H.elevateIdentity()
        paintHeader()
        if silent ~= true then
            H.writeConfigValue(kernel, opts, id, value)
            if type(onChange) == "function" then
                pcall(onChange, value)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:setOptions(nextList, nextSelected)
        options = H.copyArray(nextList)
        H.elevateIdentity()
        rebuildRows()
        if nextSelected ~= nil then
            self:setValue(nextSelected, true)
        end
    end
    function ctrl:setLabel(t)
        lbl.Text = tostring(t or "")
    end
    function ctrl:setVisible(v)
        root.Visible = v == true
        if v ~= true then
            isOpen = false
            tray.Visible = false
        end
    end
    function ctrl:destroy()
        H.disconnectAll(rowConns)
        H.disconnectAll(conns)
        H.safeDestroy(root)
    end

    table.insert(conns, header.MouseButton1Click:Connect(function()
        isOpen = not isOpen
        tray.Visible = isOpen
        paintHeader()
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paintHeader()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    H.registerVisibility(kernel, root, opts)
    H.registerAutoSearch(kernel, workspaceId, labelText, function()
        isOpen = true
        tray.Visible = true
        paintHeader()
    end)
    kernel:registerControl(id, ctrl)
    return ctrl
end

function Inputs.addMultiDropdown(kernel, parent, workspaceId, id, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or id or "Multi Select")
    local options = H.copyArray(opts.options or opts.Values or {})
    local rawInit = H.readConfigValue(kernel, opts, id, opts.default ~= nil and opts.default or opts.Default)
    local selected = H.normalizeArraySelection(rawInit, options)
    local isOpen = false

    local root = Instance.new("Frame")
    root.Name = "MultiDropdown_" .. tostring(id or "item")
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundTransparency = 1
    root.Parent = parent

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = root

    local header = H.button(root, {
        name = "Header",
        size = UDim2.new(1, 0, 0, TOKENS.PRIMARY_TAP_H),
        bg = TOKENS.ELEVATED,
        text = "",
        order = 1,
    })
    H.corner(header, 7)
    local hStroke = H.stroke(header, TOKENS.BORDER, 1)

    H.label(header, {
        size = UDim2.new(0.46, -10, 1, 0),
        pos = UDim2.fromOffset(10, 0),
        textSize = 11,
        color = TOKENS.MUTED,
        text = labelText,
    })

    local valLbl = H.label(header, {
        size = UDim2.new(0.54, -26, 1, 0),
        pos = UDim2.new(0.46, 0, 0, 0),
        bold = true,
        textSize = 11,
        color = TOKENS.TEXT,
        alignX = Enum.TextXAlignment.Right,
        text = "None",
    })

    local chev = H.label(header, {
        size = UDim2.fromOffset(18, TOKENS.PRIMARY_TAP_H),
        pos = UDim2.new(1, -22, 0, 0),
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        alignX = Enum.TextXAlignment.Center,
        text = "v",
    })

    local tray = Instance.new("Frame")
    tray.Name = "Tray"
    tray.Size = UDim2.new(1, 0, 0, 0)
    tray.AutomaticSize = Enum.AutomaticSize.Y
    tray.BackgroundColor3 = TOKENS.BASE
    tray.BorderSizePixel = 0
    tray.Visible = false
    tray.LayoutOrder = 2
    tray.Parent = root
    H.corner(tray, 7)
    H.stroke(tray, TOKENS.BORDER, 1)
    H.pad(tray, 6, 6, 6, 6)

    local trayLayout = Instance.new("UIListLayout")
    trayLayout.FillDirection = Enum.FillDirection.Vertical
    trayLayout.Padding = UDim.new(0, 4)
    trayLayout.SortOrder = Enum.SortOrder.LayoutOrder
    trayLayout.Parent = tray

    local conns = {}
    local rowConns = {}
    local rowButtons = {}
    local onChange = opts.onChange or opts.callback or opts.Callback
    local ctrl = { id = id, frame = root }

    local function formatSummary()
        if #selected == 0 then
            return "None"
        end
        if #selected <= 2 then
            local parts = {}
            for i = 1, #selected do
                parts[i] = tostring(selected[i])
            end
            return table.concat(parts, ", ")
        end
        return string.format("%d selected", #selected)
    end

    local function paint()
        local acc = kernel:getAccentColor()
        valLbl.Text = formatSummary()
        chev.Text = isOpen and "^" or "v"
        chev.TextColor3 = acc
        hStroke.Color = isOpen and acc or TOKENS.BORDER
        for _, entry in ipairs(rowButtons) do
            local checked = H.arrayContains(selected, entry.val)
            entry.btn.BackgroundColor3 = checked and TOKENS.ELEVATED or TOKENS.SURFACE
            entry.btn.TextColor3 = checked and acc or TOKENS.TEXT
            entry.stroke.Color = checked and acc or TOKENS.BORDER
            entry.btn.Text = (checked and "[x] " or "[ ] ") .. tostring(entry.val)
        end
    end

    local function rebuildRows()
        H.disconnectAll(rowConns)
        for _, entry in ipairs(rowButtons) do
            H.safeDestroy(entry.btn)
        end
        rowButtons = {}
        for i, opt in ipairs(options) do
            local btn = H.button(tray, {
                name = "MultiOpt_" .. tostring(i),
                size = UDim2.new(1, 0, 0, TOKENS.MIN_TAP_H),
                bg = TOKENS.SURFACE,
                textSize = 11,
                alignX = Enum.TextXAlignment.Left,
                text = "[ ] " .. tostring(opt),
                order = i,
            })
            H.corner(btn, 6)
            H.pad(btn, 10, 10, 0, 0)
            local st = H.stroke(btn, TOKENS.BORDER, 1)
            table.insert(rowButtons, { val = opt, btn = btn, stroke = st })
            table.insert(rowConns, btn.MouseButton1Click:Connect(function()
                local nextSel = H.copyArray(selected)
                local foundIdx = nil
                for idx = 1, #nextSel do
                    if nextSel[idx] == opt then
                        foundIdx = idx
                        break
                    end
                end
                if foundIdx then
                    table.remove(nextSel, foundIdx)
                else
                    table.insert(nextSel, opt)
                end
                ctrl:setValue(nextSel, false)
            end))
        end
        paint()
    end
    rebuildRows()

    function ctrl:getValue()
        return H.copyArray(selected)
    end
    function ctrl:setValue(nextVal, silent)
        local normalized = H.normalizeArraySelection(nextVal, options)
        if H.arraysEqual(normalized, selected) then
            paint()
            return
        end
        selected = normalized
        H.elevateIdentity()
        paint()
        if silent ~= true then
            local copy = H.copyArray(selected)
            H.writeConfigValue(kernel, opts, id, copy)
            if type(onChange) == "function" then
                pcall(onChange, copy)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:setOptions(nextList, nextSelected)
        options = H.copyArray(nextList)
        H.elevateIdentity()
        rebuildRows()
        if nextSelected ~= nil then
            self:setValue(nextSelected, true)
        end
    end
    function ctrl:setVisible(v)
        root.Visible = v == true
        if v ~= true then
            isOpen = false
            tray.Visible = false
        end
    end
    function ctrl:destroy()
        H.disconnectAll(rowConns)
        H.disconnectAll(conns)
        H.safeDestroy(root)
    end

    table.insert(conns, header.MouseButton1Click:Connect(function()
        isOpen = not isOpen
        tray.Visible = isOpen
        paint()
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paint()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    H.registerVisibility(kernel, root, opts)
    H.registerAutoSearch(kernel, workspaceId, labelText, function()
        isOpen = true
        tray.Visible = true
        paint()
    end)
    kernel:registerControl(id, ctrl)
    return ctrl
end

function Inputs.addInput(kernel, parent, workspaceId, id, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or "")
    local rawInit = H.readConfigValue(kernel, opts, id, opts.default ~= nil and opts.default or opts.Default)
    local value = tostring(rawInit ~= nil and rawInit or "")
    local hasLabel = #labelText > 0

    local card = Instance.new("Frame")
    card.Name = "Input_" .. tostring(id or "item")
    card.Size = UDim2.new(1, 0, 0, hasLabel and 62 or 42)
    card.BackgroundColor3 = TOKENS.ELEVATED
    card.BorderSizePixel = 0
    card.Parent = parent
    H.corner(card, 7)
    local cStroke = H.stroke(card, TOKENS.BORDER, 1)

    if hasLabel then
        H.label(card, {
            size = UDim2.new(1, -16, 0, 18),
            pos = UDim2.fromOffset(10, 3),
            textSize = 11,
            color = TOKENS.MUTED,
            text = labelText,
        })
    end

    local box = Instance.new("TextBox")
    box.Name = "TextBox"
    box.Size = UDim2.new(1, -16, 0, TOKENS.MIN_TAP_H)
    box.Position = UDim2.fromOffset(8, hasLabel and 22 or 3)
    box.BackgroundColor3 = TOKENS.BASE
    box.BorderSizePixel = 0
    box.ClearTextOnFocus = false
    box.FontFace = TOKENS.FONT_MED
    box.TextSize = 12
    box.TextColor3 = TOKENS.TEXT
    box.PlaceholderColor3 = TOKENS.DIM
    box.PlaceholderText = tostring(opts.placeholder or opts.Placeholder or "Enter value...")
    box.TextXAlignment = Enum.TextXAlignment.Left
    box.Text = value
    box.Parent = card
    H.corner(box, 6)
    H.pad(box, 8, 8, 0, 0)
    local bStroke = H.stroke(box, TOKENS.BORDER, 1)

    local conns = {}
    local onChange = opts.onChange or opts.callback or opts.Callback
    local ctrl = { id = id, frame = card }

    function ctrl:getValue()
        return value
    end
    function ctrl:setValue(nextVal, silent)
        local s = tostring(nextVal ~= nil and nextVal or "")
        if opts.numeric == true and #s > 0 then
            local n = tonumber(s)
            if n == nil then
                box.Text = value
                return
            end
        end
        if s == value then
            if box.Text ~= value then
                box.Text = value
            end
            return
        end
        value = s
        H.elevateIdentity()
        box.Text = value
        if silent ~= true then
            H.writeConfigValue(kernel, opts, id, value)
            if type(onChange) == "function" then
                pcall(onChange, value)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:setVisible(v)
        card.Visible = v == true
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(card)
    end

    table.insert(conns, box.Focused:Connect(function()
        local acc = kernel:getAccentColor()
        bStroke.Color = acc
        cStroke.Color = H.darken(acc, 0.72)
    end))
    table.insert(conns, box.FocusLost:Connect(function()
        bStroke.Color = TOKENS.BORDER
        cStroke.Color = TOKENS.BORDER
        ctrl:setValue(box.Text, false)
    end))

    H.registerVisibility(kernel, card, opts)
    if hasLabel then
        H.registerAutoSearch(kernel, workspaceId, labelText, nil)
    end
    kernel:registerControl(id, ctrl)
    return ctrl
end

function Inputs.addButton(kernel, parent, workspaceId, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local labelText = tostring(opts.label or opts.title or opts.Text or "Action")
    local variant = string.lower(tostring(opts.variant or "secondary"))
    local enabled = opts.enabled ~= false
    local height = math.max(TOKENS.MIN_TAP_H, math.floor(H.sanitizeNumber(opts.height, TOKENS.PRIMARY_TAP_H)))

    local btn = H.button(parent, {
        name = "Btn_" .. labelText,
        size = opts.size or UDim2.new(1, 0, 0, height),
        pos = opts.pos,
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        text = labelText,
    })
    H.corner(btn, 7)
    local st = H.stroke(btn, TOKENS.BORDER, 1)

    local accentSpec = opts.accent or (variant == "primary" and "accent") or (variant == "danger" and "danger") or nil
    local function paint()
        local acc = accentSpec and H.resolveColor(accentSpec, kernel:getAccentColor(), TOKENS.BORDER) or nil
        if variant == "primary" then
            local fillCol = acc or kernel:getAccentColor()
            btn.BackgroundColor3 = enabled and fillCol or TOKENS.SURFACE
            btn.TextColor3 = enabled and TOKENS.BASE or TOKENS.DIM
            st.Color = enabled and fillCol or TOKENS.BORDER
        elseif variant == "danger" then
            btn.BackgroundColor3 = enabled and Color3.fromHex("2A1519") or TOKENS.SURFACE
            btn.TextColor3 = enabled and TOKENS.RED or TOKENS.DIM
            st.Color = enabled and TOKENS.RED or TOKENS.BORDER
        else
            btn.BackgroundColor3 = enabled and TOKENS.ELEVATED or TOKENS.SURFACE
            btn.TextColor3 = enabled and (acc or TOKENS.TEXT) or TOKENS.DIM
            st.Color = enabled and (acc or TOKENS.BORDER) or TOKENS.BORDER
        end
    end
    paint()

    local conns = {}
    local onClick = opts.onClick or opts.callback or opts.Func
    table.insert(conns, btn.MouseButton1Click:Connect(function()
        if not enabled then
            return
        end
        H.elevateIdentity()
        if type(onClick) == "function" then
            pcall(onClick)
        end
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paint()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    H.registerVisibility(kernel, btn, opts)
    H.registerAutoSearch(kernel, workspaceId, labelText, function()
        if enabled and type(onClick) == "function" then
            pcall(onClick)
        end
    end)

    local ctrl = { frame = btn }
    function ctrl:setText(t)
        btn.Text = tostring(t or "")
    end
    function ctrl:setEnabled(b)
        enabled = b == true
        paint()
    end
    function ctrl:setAccent(colorOrState)
        accentSpec = colorOrState
        paint()
    end
    function ctrl:setVisible(v)
        btn.Visible = v == true
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(btn)
    end
    return ctrl
end

function Inputs.addPairedButtons(kernel, parent, workspaceId, leftOpts, rightOpts)
    H.elevateIdentity()
    local row = Instance.new("Frame")
    row.Name = "PairedButtons"
    row.Size = UDim2.new(1, 0, 0, TOKENS.PRIMARY_TAP_H)
    row.BackgroundTransparency = 1
    row.Parent = parent

    local lSpec = {}
    if type(leftOpts) == "table" then
        for k, v in pairs(leftOpts) do
            lSpec[k] = v
        end
    end
    lSpec.size = UDim2.new(0.5, -4, 1, 0)
    lSpec.pos = UDim2.fromOffset(0, 0)

    local rSpec = {}
    if type(rightOpts) == "table" then
        for k, v in pairs(rightOpts) do
            rSpec[k] = v
        end
    end
    rSpec.size = UDim2.new(0.5, -4, 1, 0)
    rSpec.pos = UDim2.new(0.5, 4, 0, 0)

    local leftCtrl = Inputs.addButton(kernel, row, workspaceId, lSpec)
    local rightCtrl = Inputs.addButton(kernel, row, workspaceId, rSpec)
    return leftCtrl, rightCtrl
end

function Inputs.addAccordion(kernel, parent, workspaceId, title, defaultOpen, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local isOpen = defaultOpen == true

    local root = Instance.new("Frame")
    root.Name = "Accordion_" .. tostring(title or "Section")
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundColor3 = TOKENS.SURFACE
    root.BorderSizePixel = 0
    root.Parent = parent
    H.corner(root, 8)
    local rStroke = H.stroke(root, TOKENS.BORDER, 1)

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 0)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = root

    local header = H.button(root, {
        name = "AccHeader",
        size = UDim2.new(1, 0, 0, 38),
        bg = TOKENS.ELEVATED,
        text = "",
        order = 1,
    })
    H.corner(header, 8)

    local titleLbl = H.label(header, {
        size = UDim2.new(1, -38, 1, 0),
        pos = UDim2.fromOffset(12, 0),
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        text = tostring(title or "Details"),
    })

    local chev = H.label(header, {
        size = UDim2.fromOffset(24, 38),
        pos = UDim2.new(1, -28, 0, 0),
        bold = true,
        textSize = 12,
        color = kernel:getAccentColor(),
        alignX = Enum.TextXAlignment.Center,
        text = isOpen and "v" or ">",
    })

    local body = Instance.new("Frame")
    body.Name = "AccBody"
    body.Size = UDim2.new(1, 0, 0, 0)
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.BackgroundTransparency = 1
    body.Visible = isOpen
    body.LayoutOrder = 2
    body.Parent = root
    H.pad(body, 8, 8, 8, 8)

    local bodyLayout = Instance.new("UIListLayout")
    bodyLayout.FillDirection = Enum.FillDirection.Vertical
    bodyLayout.Padding = UDim.new(0, 6)
    bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
    bodyLayout.Parent = body

    local bodyApi = bindSectionApi(kernel, body, workspaceId)
    bodyApi.frame = root

    local function paint()
        local acc = kernel:getAccentColor()
        body.Visible = isOpen
        chev.Text = isOpen and "v" or ">"
        chev.TextColor3 = isOpen and acc or TOKENS.MUTED
        rStroke.Color = isOpen and H.darken(acc, 0.65) or TOKENS.BORDER
    end
    paint()

    local conns = {}
    table.insert(conns, header.MouseButton1Click:Connect(function()
        isOpen = not isOpen
        paint()
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function()
        paint()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    function bodyApi:setOpen(state)
        isOpen = state == true
        paint()
    end
    function bodyApi:isOpen()
        return isOpen == true
    end
    function bodyApi:setTitle(t)
        titleLbl.Text = tostring(t or "")
    end
    function bodyApi:setVisible(v)
        root.Visible = v == true
    end
    local origDestroy = bodyApi.destroy
    function bodyApi:destroy()
        H.disconnectAll(conns)
        if type(origDestroy) == "function" then
            origDestroy(self)
        end
        H.safeDestroy(root)
    end

    H.registerVisibility(kernel, root, opts)
    return bodyApi
end

-- --- Pooled Zero-GC Visualizers ---
local Visuals = {}

function Visuals.addHeroCard(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()

    local card = Instance.new("Frame")
    card.Name = "HeroCard"
    card.Size = UDim2.new(1, 0, 0, 0)
    card.AutomaticSize = Enum.AutomaticSize.Y
    card.BackgroundColor3 = TOKENS.BASE
    card.BorderSizePixel = 0
    card.ClipsDescendants = true
    card.Parent = parent
    H.corner(card, 8)
    H.stroke(card, TOKENS.BORDER, 1)

    local accentBar = Instance.new("Frame")
    accentBar.Name = "AccentBar"
    accentBar.Size = UDim2.new(0, 3, 1, 0)
    accentBar.BackgroundColor3 = H.resolveColor(opts.accent or "accent", kernel:getAccentColor(), TOKENS.GOLD)
    accentBar.BorderSizePixel = 0
    accentBar.Parent = card

    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -6, 0, 0)
    body.Position = UDim2.fromOffset(6, 0)
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.BackgroundTransparency = 1
    body.Parent = card
    H.pad(body, 10, 10, 8, 8)

    local bLayout = Instance.new("UIListLayout")
    bLayout.FillDirection = Enum.FillDirection.Vertical
    bLayout.Padding = UDim.new(0, 4)
    bLayout.SortOrder = Enum.SortOrder.LayoutOrder
    bLayout.Parent = body

    local headerRow = Instance.new("Frame")
    headerRow.Size = UDim2.new(1, 0, 0, 22)
    headerRow.BackgroundTransparency = 1
    headerRow.LayoutOrder = 1
    headerRow.Parent = body

    local titleLbl = H.label(headerRow, {
        size = UDim2.new(1, -172, 1, 0),
        bold = true,
        textSize = 13,
        color = TOKENS.TEXT,
        text = tostring(opts.title or "GENESIS STATUS"),
    })

    local badgePill = H.label(headerRow, {
        name = "Badge",
        size = UDim2.fromOffset(78, 20),
        pos = UDim2.new(1, -88, 0.5, 0),
        anchor = Vector2.new(1, 0.5),
        bg = TOKENS.ELEVATED,
        bgTrans = 0,
        bold = true,
        isBadge = true,
        textSize = 10,
        color = kernel:getAccentColor(),
        alignX = Enum.TextXAlignment.Center,
        text = "",
    })
    H.corner(badgePill, 4)
    local badgeStroke = H.stroke(badgePill, kernel:getAccentColor(), 1, 0.35)
    badgePill.Visible = false

    local statusPill = H.label(headerRow, {
        name = "Status",
        size = UDim2.fromOffset(84, 20),
        pos = UDim2.new(1, 0, 0.5, 0),
        anchor = Vector2.new(1, 0.5),
        bg = TOKENS.ELEVATED,
        bgTrans = 0,
        bold = true,
        isBadge = true,
        textSize = 10,
        color = TOKENS.GREEN,
        alignX = Enum.TextXAlignment.Center,
        text = "[ACTIVE]",
    })
    H.corner(statusPill, 4)
    local statusStroke = H.stroke(statusPill, TOKENS.GREEN, 1, 0.35)

    local subLbl = H.label(body, {
        size = UDim2.new(1, 0, 0, 16),
        textSize = 11,
        color = TOKENS.MUTED,
        text = tostring(opts.subtitle or ""),
        order = 2,
    })
    subLbl.Visible = (type(opts.subtitle) == "string" and #opts.subtitle > 0)

    local metricsLbl = H.label(body, {
        size = UDim2.new(1, 0, 0, 0),
        autoY = true,
        wrap = true,
        rich = true,
        textSize = 11,
        color = Color3.fromHex("CBD5E1"),
        alignY = Enum.TextYAlignment.Top,
        text = tostring(opts.metrics or ""),
        order = 3,
    })

    local lastHeaderSig = ""
    local lastStatusSig = ""
    local lastMetricsSig = tostring(opts.metrics or "")
    local lastBadgeSig = ""
    local lastAccentSig = ""

    local ctrl = { frame = card }
    function ctrl:setHeader(title, subtitle)
        local tStr = tostring(title or "")
        local sStr = subtitle ~= nil and tostring(subtitle) or ""
        local sig = tStr .. "|" .. sStr
        if sig == lastHeaderSig then
            return
        end
        lastHeaderSig = sig
        H.elevateIdentity()
        titleLbl.Text = tStr
        subLbl.Text = sStr
        subLbl.Visible = (#sStr > 0)
    end
    function ctrl:setTitle(title)
        ctrl:setHeader(title, subLbl.Visible and subLbl.Text or nil)
    end
    function ctrl:setStatus(tag, state)
        local cleanTag = tostring(tag or "IDLE")
        if string.sub(cleanTag, 1, 1) ~= "[" then
            cleanTag = "[" .. cleanTag .. "]"
        end
        local sig = cleanTag .. "|" .. tostring(state or "active")
        if sig == lastStatusSig then
            return
        end
        lastStatusSig = sig
        H.elevateIdentity()
        local col = H.resolveColor(state or "active", kernel:getAccentColor(), TOKENS.GREEN)
        statusPill.Text = cleanTag
        statusPill.TextColor3 = col
        statusStroke.Color = col
    end
    function ctrl:setMetrics(richText)
        local sig = tostring(richText or "")
        if sig == lastMetricsSig then
            return
        end
        lastMetricsSig = sig
        H.elevateIdentity()
        metricsLbl.Text = sig
    end
    function ctrl:setBadge(text, color)
        local txt = tostring(text or "")
        local sig = txt .. "|" .. tostring(color or "")
        if sig == lastBadgeSig then
            return
        end
        lastBadgeSig = sig
        H.elevateIdentity()
        if #txt == 0 then
            badgePill.Visible = false
            titleLbl.Size = UDim2.new(1, -92, 1, 0)
            return
        end
        local col = H.resolveColor(color or "accent", kernel:getAccentColor(), TOKENS.GOLD)
        badgePill.Text = txt
        badgePill.TextColor3 = col
        badgeStroke.Color = col
        badgePill.Visible = true
        titleLbl.Size = UDim2.new(1, -172, 1, 0)
    end
    function ctrl:setAccent(colorOrState)
        local sig = tostring(colorOrState or "accent")
        if sig == lastAccentSig then
            return
        end
        lastAccentSig = sig
        H.elevateIdentity()
        accentBar.BackgroundColor3 = H.resolveColor(colorOrState, kernel:getAccentColor(), TOKENS.GOLD)
    end
    function ctrl:destroy()
        H.safeDestroy(card)
    end

    ctrl:setStatus(opts.statusTag or "ACTIVE", opts.statusState or "active")
    if type(opts.badge) == "string" and #opts.badge > 0 then
        ctrl:setBadge(opts.badge, opts.badgeColor)
    else
        titleLbl.Size = UDim2.new(1, -92, 1, 0)
    end
    H.registerVisibility(kernel, card, opts)
    return ctrl
end

function Visuals.addKpiGrid(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local rowH = math.clamp(math.floor(H.sanitizeNumber(opts.rowHeight, 56)), 48, 76)
    local gap = math.clamp(math.floor(H.sanitizeNumber(opts.gap, 6)), 4, 12)

    local root = Instance.new("Frame")
    root.Name = "KpiGrid"
    root.Size = UDim2.new(1, 0, 0, (rowH * 2) + gap)
    root.BackgroundTransparency = 1
    root.Parent = parent

    local slots = table.create(4)
    local halfGap = math.ceil(gap / 2)
    for r = 1, 2 do
        local yOff = (r - 1) * (rowH + gap)
        for c = 1, 2 do
            local idx = ((r - 1) * 2) + c
            local cell = Instance.new("Frame")
            cell.Name = "Kpi_" .. tostring(idx)
            cell.Size = UDim2.new(0.5, -halfGap, 0, rowH)
            cell.Position = (c == 1) and UDim2.fromOffset(0, yOff) or UDim2.new(0.5, gap - halfGap, 0, yOff)
            cell.BackgroundColor3 = TOKENS.BASE
            cell.BorderSizePixel = 0
            cell.ClipsDescendants = true
            cell.Parent = root
            H.corner(cell, 7)
            H.stroke(cell, TOKENS.BORDER, 1)

            local bar = Instance.new("Frame")
            bar.Size = UDim2.new(0, 3, 1, 0)
            bar.BackgroundColor3 = kernel:getAccentColor()
            bar.BorderSizePixel = 0
            bar.Parent = cell

            local lbl = H.label(cell, {
                size = UDim2.new(1, -14, 0, 14),
                pos = UDim2.fromOffset(9, 4),
                bold = true,
                isBadge = true,
                textSize = 10,
                color = TOKENS.MUTED,
                text = "-",
            })
            local val = H.label(cell, {
                size = UDim2.new(1, -14, 0, 20),
                pos = UDim2.fromOffset(9, 18),
                bold = true,
                textSize = 13,
                color = TOKENS.TEXT,
                text = "--",
            })
            local sub = H.label(cell, {
                size = UDim2.new(1, -14, 0, 14),
                pos = UDim2.fromOffset(9, 38),
                textSize = 11,
                color = TOKENS.DIM,
                text = "",
            })

            slots[idx] = { frame = cell, bar = bar, label = lbl, value = val, sub = sub }
        end
    end

    local lastSig = "__init__"
    local ctrl = { frame = root }
    function ctrl:setCells(cells)
        local list = type(cells) == "table" and cells or {}
        local sigParts = table.create(4)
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
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for i = 1, 4 do
            local slot = slots[i]
            local c = list[i]
            if type(c) == "table" then
                local col = H.resolveColor(c.color or "accent", acc, acc)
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
    end
    function ctrl:destroy()
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addProgressBar(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()

    local root = Instance.new("Frame")
    root.Name = "ProgressBar"
    root.Size = UDim2.new(1, 0, 0, 44)
    root.BackgroundColor3 = TOKENS.BASE
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = parent
    H.corner(root, 7)
    H.stroke(root, TOKENS.BORDER, 1)
    H.pad(root, 10, 10, 6, 8)

    local leftLbl = H.label(root, {
        size = UDim2.new(0.56, -4, 0, 16),
        bold = true,
        textSize = 11,
        color = TOKENS.TEXT,
        text = tostring(opts.label or "Progress"),
    })
    local rightLbl = H.label(root, {
        size = UDim2.new(0.44, 0, 0, 16),
        pos = UDim2.new(0.56, 0, 0, 0),
        textSize = 11,
        color = TOKENS.MUTED,
        alignX = Enum.TextXAlignment.Right,
        text = tostring(opts.valueText or "0%"),
    })

    local track = Instance.new("Frame")
    track.Name = "Track"
    track.Size = UDim2.new(1, 0, 0, 8)
    track.Position = UDim2.new(0, 0, 1, -8)
    track.BackgroundColor3 = TOKENS.ELEVATED
    track.BorderSizePixel = 0
    track.ClipsDescendants = true
    track.Parent = root
    H.corner(track, 4)

    local partialFill = Instance.new("Frame")
    partialFill.Name = "PartialFill"
    partialFill.Size = UDim2.fromScale(0, 1)
    partialFill.BackgroundColor3 = TOKENS.ORANGE
    partialFill.BorderSizePixel = 0
    partialFill.ZIndex = 2
    partialFill.Visible = false
    partialFill.Parent = track
    H.corner(partialFill, 4)

    local fill = Instance.new("Frame")
    fill.Name = "Fill"
    fill.Size = UDim2.fromScale(0, 1)
    fill.BackgroundColor3 = H.resolveColor(opts.state or "accent", kernel:getAccentColor(), TOKENS.GOLD)
    fill.BorderSizePixel = 0
    fill.ZIndex = 3
    fill.Parent = track
    H.corner(fill, 4)

    local thresholdMarker = Instance.new("Frame")
    thresholdMarker.Name = "ThresholdMarker"
    thresholdMarker.AnchorPoint = Vector2.new(0.5, 0.5)
    thresholdMarker.Size = UDim2.new(0, 2, 1, 0)
    thresholdMarker.Position = UDim2.new(0, 0, 0.5, 0)
    thresholdMarker.BackgroundColor3 = TOKENS.RED
    thresholdMarker.BorderSizePixel = 0
    thresholdMarker.ZIndex = 4
    thresholdMarker.Visible = false
    thresholdMarker.Parent = track

    local lastPct = -1
    local lastLeft = tostring(opts.label or "Progress")
    local lastRight = tostring(opts.valueText or "0%")
    local lastState = opts.state or "accent"
    local lastThreshSig = ""
    local lastPartialSig = ""

    local ctrl = { frame = root }
    function ctrl:setProgress(pct, leftText, rightText, state)
        local clamped = math.clamp(H.sanitizeNumber(pct, 0), 0, 100)
        local nextLeft = (leftText ~= nil) and tostring(leftText) or lastLeft
        local nextRight = (rightText ~= nil) and tostring(rightText) or lastRight
        local nextState = (state ~= nil) and state or lastState
        local pctChanged = math.abs(clamped - lastPct) > 0.05
        if (not pctChanged) and nextLeft == lastLeft and nextRight == lastRight and nextState == lastState then
            return
        end
        H.elevateIdentity()
        if nextLeft ~= lastLeft then
            lastLeft = nextLeft
            leftLbl.Text = nextLeft
        end
        if nextRight ~= lastRight then
            lastRight = nextRight
            rightLbl.Text = nextRight
        end
        if nextState ~= lastState then
            lastState = nextState
            fill.BackgroundColor3 = H.resolveColor(nextState, kernel:getAccentColor(), TOKENS.GOLD)
        end
        if pctChanged then
            lastPct = clamped
            fill.Size = UDim2.fromScale(clamped / 100, 1)
        end
    end
    function ctrl:setThreshold(pct, colorOrState)
        local sig = tostring(pct) .. "|" .. tostring(colorOrState)
        if sig == lastThreshSig then
            return
        end
        lastThreshSig = sig
        H.elevateIdentity()
        if pct == nil then
            thresholdMarker.Visible = false
            return
        end
        local num = tonumber(pct)
        if type(num) ~= "number" or num ~= num or math.abs(num) == math.huge or num <= 0 or num >= 100 then
            thresholdMarker.Visible = false
            return
        end
        thresholdMarker.Position = UDim2.new(math.clamp(num / 100, 0.01, 0.99), 0, 0.5, 0)
        if colorOrState ~= nil then
            thresholdMarker.BackgroundColor3 = H.resolveColor(colorOrState, kernel:getAccentColor(), TOKENS.RED)
        end
        thresholdMarker.Visible = true
    end
    function ctrl:setPartialFill(pct, colorOrState)
        local sig = tostring(pct) .. "|" .. tostring(colorOrState)
        if sig == lastPartialSig then
            return
        end
        lastPartialSig = sig
        H.elevateIdentity()
        if pct == nil then
            partialFill.Visible = false
            return
        end
        local clamped = math.clamp(H.sanitizeNumber(pct, 0), 0, 100)
        if clamped <= 0.05 then
            partialFill.Visible = false
            return
        end
        partialFill.Size = UDim2.fromScale(clamped / 100, 1)
        partialFill.BackgroundColor3 = H.resolveColor(colorOrState or "orange", kernel:getAccentColor(), TOKENS.ORANGE)
        partialFill.Visible = true
    end
    function ctrl:destroy()
        H.safeDestroy(root)
    end

    if opts.progress ~= nil then
        ctrl:setProgress(opts.progress, opts.label, opts.valueText, opts.state)
    end
    if opts.thresholdPct ~= nil then
        ctrl:setThreshold(opts.thresholdPct, opts.thresholdColor)
    end
    if opts.partialPct ~= nil then
        ctrl:setPartialFill(opts.partialPct, opts.partialColor)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addSparkChart(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local barCount = math.clamp(math.floor(H.sanitizeNumber(opts.bars, 14)), 4, 32)
    local chartH = math.clamp(math.floor(H.sanitizeNumber(opts.height, 44)), 28, 96)
    local showFooter = opts.showFooter ~= false
    local footerH = showFooter and 16 or 0

    local root = Instance.new("Frame")
    root.Name = "SparkChart"
    root.Size = UDim2.new(1, 0, 0, chartH + 34 + footerH)
    root.BackgroundColor3 = TOKENS.BASE
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = parent
    H.corner(root, 7)
    H.stroke(root, TOKENS.BORDER, 1)
    H.pad(root, 10, 10, 6, 6)

    local barColor = H.resolveColor(opts.color or "accent", kernel:getAccentColor(), TOKENS.GOLD)
    local titleLbl = H.label(root, {
        size = UDim2.new(0.46, 0, 0, 16),
        bold = true,
        textSize = 11,
        color = TOKENS.TEXT,
        text = tostring(opts.title or "Telemetry"),
    })
    local readLbl = H.label(root, {
        size = UDim2.new(0.54, 0, 0, 16),
        pos = UDim2.new(0.46, 0, 0, 0),
        bold = true,
        textSize = 11,
        color = barColor,
        alignX = Enum.TextXAlignment.Right,
        text = tostring(opts.readout or "--"),
    })

    local plot = Instance.new("Frame")
    plot.Size = UDim2.new(1, 0, 0, chartH)
    plot.Position = UDim2.new(0, 0, 1, -(chartH + footerH))
    plot.BackgroundTransparency = 1
    plot.Parent = root

    local avgLine = Instance.new("Frame")
    avgLine.Name = "AvgLine"
    avgLine.AnchorPoint = Vector2.new(0, 1)
    avgLine.Size = UDim2.new(1, 0, 0, 1)
    avgLine.Position = UDim2.new(0, 0, 0.5, 0)
    avgLine.BackgroundColor3 = TOKENS.MUTED
    avgLine.BackgroundTransparency = 0.6
    avgLine.BorderSizePixel = 0
    avgLine.ZIndex = 3
    avgLine.Visible = false
    avgLine.Parent = plot

    local footerLbl = nil
    if showFooter then
        footerLbl = H.label(root, {
            name = "Footer",
            size = UDim2.new(1, 0, 0, 14),
            pos = UDim2.new(0, 0, 1, -14),
            textSize = 11,
            color = TOKENS.MUTED,
            text = "NOW -- | PEAK -- | AVG --",
        })
    end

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
        bar.Parent = plot
        H.corner(bar, 2)
        bars[i] = bar
    end

    local lastFooter = ""
    local function redraw()
        local maxVal = 0
        local sumVal = 0
        local nz = 0
        for i = 1, barCount do
            local v = values[i]
            if v > maxVal then
                maxVal = v
            end
            if v > 0 then
                sumVal = sumVal + v
                nz = nz + 1
            end
        end
        local avgVal = (nz > 0) and (sumVal / nz) or 0
        if maxVal > 0 then
            avgLine.Position = UDim2.new(0, 0, 1 - math.clamp(avgVal / maxVal, 0.06, 0.98), 0)
            avgLine.Visible = true
        else
            avgLine.Visible = false
        end
        for i = 1, barCount do
            local ratio = (maxVal > 0) and math.clamp(values[i] / maxVal, 0.06, 1) or 0.06
            bars[i].Size = UDim2.new(1 / barCount, -2, ratio, 0)
            bars[i].BackgroundTransparency = (i == barCount) and 0 or 0.3
        end
        if footerLbl then
            local fText = string.format(
                "NOW %s | PEAK %s | AVG %s",
                H.formatCompact(values[barCount]),
                H.formatCompact(maxVal),
                H.formatCompact(avgVal)
            )
            if fText ~= lastFooter then
                lastFooter = fText
                footerLbl.Text = fText
            end
        end
    end

    local lastTitle = tostring(opts.title or "Telemetry")
    local lastColorKey = tostring(opts.color or "accent")
    local ctrl = { frame = root }
    function ctrl:push(val, readoutText)
        H.elevateIdentity()
        local clean = math.max(0, H.sanitizeNumber(val, 0))
        for i = 1, barCount - 1 do
            values[i] = values[i + 1]
        end
        values[barCount] = clean
        if readoutText ~= nil then
            readLbl.Text = tostring(readoutText)
        end
        redraw()
    end
    function ctrl:setSeries(series, readoutText)
        H.elevateIdentity()
        local list = type(series) == "table" and series or {}
        local len = #list
        local offset = math.max(0, len - barCount)
        for i = 1, barCount do
            local srcIdx = i + offset - math.max(0, barCount - len)
            values[i] = (srcIdx >= 1 and srcIdx <= len) and math.max(0, H.sanitizeNumber(list[srcIdx], 0)) or 0
        end
        if readoutText ~= nil then
            readLbl.Text = tostring(readoutText)
        end
        redraw()
    end
    function ctrl:setTitle(text)
        local s = tostring(text or "")
        if #s == 0 or s == lastTitle then
            return
        end
        lastTitle = s
        titleLbl.Text = s
    end
    function ctrl:setColor(colorOrState)
        local k = tostring(colorOrState or "accent")
        if k == lastColorKey then
            return
        end
        lastColorKey = k
        barColor = H.resolveColor(colorOrState, kernel:getAccentColor(), TOKENS.GOLD)
        readLbl.TextColor3 = barColor
        for i = 1, barCount do
            bars[i].BackgroundColor3 = barColor
        end
    end
    function ctrl:destroy()
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addStatusChips(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local maxChips = math.clamp(math.floor(H.sanitizeNumber(opts.maxChips, 6)), 1, 18)
    local cols = math.clamp(math.floor(H.sanitizeNumber(opts.columns, 3)), 1, 6)
    local chipH = math.clamp(math.floor(H.sanitizeNumber(opts.chipHeight, TOKENS.MIN_TAP_H)), TOKENS.MIN_TAP_H, 46)
    local gap = math.clamp(math.floor(H.sanitizeNumber(opts.gap, 6)), 4, 10)
    local initRows = math.max(1, math.ceil(maxChips / cols))

    local root = Instance.new("Frame")
    root.Name = "StatusChips"
    root.Size = UDim2.new(1, 0, 0, (initRows * chipH) + ((initRows - 1) * gap))
    root.BackgroundTransparency = 1
    root.Parent = parent

    local rowFrames = table.create(initRows)
    local chips = table.create(maxChips)
    local callbacks = table.create(maxChips)
    local conns = {}
    local colFrac = 1 / cols
    local padRight = math.floor(((cols - 1) * gap) / cols)

    for r = 1, initRows do
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, 0, 0, chipH)
        row.Position = UDim2.fromOffset(0, (r - 1) * (chipH + gap))
        row.BackgroundTransparency = 1
        row.Parent = root
        rowFrames[r] = row

        for c = 1, cols do
            local idx = ((r - 1) * cols) + c
            if idx <= maxChips then
                local pill = H.button(row, {
                    name = "Chip_" .. tostring(idx),
                    size = UDim2.new(colFrac, -padRight, 1, 0),
                    pos = UDim2.new((c - 1) * colFrac, (c - 1) * (gap - padRight), 0, 0),
                    bg = TOKENS.BASE,
                    bold = true,
                    textSize = 11,
                    color = TOKENS.MUTED,
                    text = "--",
                })
                H.corner(pill, 6)
                H.pad(pill, 6, 6, 0, 0)
                local st = H.stroke(pill, TOKENS.BORDER, 1, 0.25)

                table.insert(conns, pill.MouseButton1Click:Connect(function()
                    H.elevateIdentity()
                    local cb = callbacks[idx]
                    if type(cb) == "function" then
                        pcall(cb)
                    end
                end))
                chips[idx] = { btn = pill, stroke = st }
            end
        end
    end

    local lastSig = "__init__"
    local lastVisCount = maxChips
    local ctrl = { frame = root }
    function ctrl:setChips(items)
        local list = type(items) == "table" and items or {}
        local sigParts = table.create(maxChips)
        local visCount = 0
        for i = 1, maxChips do
            local item = list[i]
            if type(item) == "table" then
                visCount = visCount + 1
                callbacks[i] = item.onTap
                sigParts[i] = tostring(item.label or "") .. "|" .. tostring(item.value or "") .. "|" .. tostring(item.color or "")
            else
                callbacks[i] = nil
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for i = 1, maxChips do
            local slot = chips[i]
            local item = list[i]
            if type(item) == "table" then
                local lab = string.upper(tostring(item.label or ""))
                local val = tostring(item.value or "")
                local col = H.resolveColor(item.color or "muted", acc, TOKENS.MUTED)
                slot.btn.Text = (#val > 0) and (lab .. ": " .. val) or lab
                slot.btn.TextColor3 = col
                slot.stroke.Color = col
                slot.stroke.Transparency = (item.color == nil or item.color == "muted" or item.color == "idle") and 0.45 or 0.2
                slot.btn.Visible = true
            else
                slot.btn.Visible = false
            end
        end
        local neededRows = (visCount > 0) and math.ceil(visCount / cols) or 0
        for r = 1, initRows do
            rowFrames[r].Visible = r <= neededRows
        end
        if visCount ~= lastVisCount then
            lastVisCount = visCount
            local targetH = (neededRows > 0) and ((neededRows * chipH) + ((neededRows - 1) * gap)) or 0
            root.Size = UDim2.new(1, 0, 0, targetH)
        end
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        callbacks = {}
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addMetricTable(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local maxRows = math.clamp(math.floor(H.sanitizeNumber(opts.maxRows, 6)), 1, 20)
    local rowH = math.clamp(math.floor(H.sanitizeNumber(opts.rowHeight, 40)), TOKENS.MIN_TAP_H, 56)
    local showBars = opts.showBars ~= false

    local root = Instance.new("Frame")
    root.Name = "MetricTable"
    root.Size = UDim2.new(1, 0, 0, 0)
    root.BackgroundColor3 = TOKENS.BASE
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Visible = false
    root.Parent = parent
    H.corner(root, 7)
    H.stroke(root, TOKENS.BORDER, 1)
    H.pad(root, 6, 6, 4, 4)

    local listLayout = Instance.new("UIListLayout")
    listLayout.FillDirection = Enum.FillDirection.Vertical
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Padding = UDim.new(0, 0)
    listLayout.Parent = root

    local slots = table.create(maxRows)
    local callbacks = table.create(maxRows)
    local conns = {}

    for i = 1, maxRows do
        local row = H.button(root, {
            name = "MetricRow_" .. tostring(i),
            size = UDim2.new(1, 0, 0, rowH),
            bg = TOKENS.BASE,
            bgTrans = 1,
            text = "",
            order = i,
        })
        row.ClipsDescendants = true
        row.Visible = false

        local stripe = Instance.new("Frame")
        stripe.Name = "ActiveStripe"
        stripe.Size = UDim2.new(0, 3, 1, -8)
        stripe.Position = UDim2.fromOffset(0, 4)
        stripe.BackgroundColor3 = kernel:getAccentColor()
        stripe.BorderSizePixel = 0
        stripe.Visible = false
        stripe.Parent = row
        H.corner(stripe, 2)

        local divider = Instance.new("Frame")
        divider.Size = UDim2.new(1, 0, 0, 1)
        divider.Position = UDim2.new(0, 0, 1, -1)
        divider.BackgroundColor3 = TOKENS.ELEVATED
        divider.BorderSizePixel = 0
        divider.Visible = i < maxRows
        divider.Parent = row

        local leftLbl = H.label(row, {
            size = UDim2.new(0.26, -6, 0, 16),
            pos = UDim2.fromOffset(7, 3),
            bold = true,
            textSize = 11,
            color = TOKENS.TEXT,
            text = "",
        })
        local midLbl = H.label(row, {
            size = UDim2.new(0.44, -6, 0, 16),
            pos = UDim2.new(0.26, 3, 0, 3),
            textSize = 11,
            color = Color3.fromHex("CBD5E1"),
            text = "",
        })
        local rightLbl = H.label(row, {
            size = UDim2.new(0.30, -4, 0, 16),
            pos = UDim2.new(0.70, 0, 0, 3),
            textSize = 11,
            color = TOKENS.MUTED,
            alignX = Enum.TextXAlignment.Right,
            text = "",
        })
        local subLbl = H.label(row, {
            size = UDim2.new(1, -10, 0, 14),
            pos = UDim2.fromOffset(7, 19),
            textSize = 11,
            color = TOKENS.DIM,
            text = "",
        })
        subLbl.Visible = false

        local track = Instance.new("Frame")
        track.Size = UDim2.new(1, -10, 0, 3)
        track.Position = UDim2.new(0, 7, 1, -5)
        track.BackgroundColor3 = TOKENS.ELEVATED
        track.BorderSizePixel = 0
        track.Visible = false
        track.Parent = row
        H.corner(track, 2)

        local fill = Instance.new("Frame")
        fill.Size = UDim2.fromScale(0, 1)
        fill.BackgroundColor3 = kernel:getAccentColor()
        fill.BorderSizePixel = 0
        fill.Parent = track
        H.corner(fill, 2)

        table.insert(conns, row.MouseButton1Click:Connect(function()
            H.elevateIdentity()
            local cb = callbacks[i]
            if type(cb) == "function" then
                pcall(cb)
            end
        end))

        slots[i] = {
            frame = row,
            stripe = stripe,
            divider = divider,
            left = leftLbl,
            mid = midLbl,
            right = rightLbl,
            sub = subLbl,
            track = track,
            fill = fill,
        }
    end

    local lastSig = "__init__"
    local lastVisCount = -1
    local ctrl = { frame = root }
    function ctrl:setRows(rows)
        local list = type(rows) == "table" and rows or {}
        local visCount = math.min(#list, maxRows)
        local sigParts = table.create(maxRows)
        for i = 1, maxRows do
            local r = list[i]
            if type(r) == "table" then
                callbacks[i] = r.onTap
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
                callbacks[i] = nil
                sigParts[i] = ""
            end
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        local activeCount = 0
        for i = 1, maxRows do
            local slot = slots[i]
            local r = list[i]
            if type(r) == "table" then
                activeCount = activeCount + 1
                local hasCol = (type(r.color) == "string" and #r.color > 0) or typeof(r.color) == "Color3"
                local col = hasCol and H.resolveColor(r.color, acc, TOKENS.TEXT) or TOKENS.TEXT
                slot.left.Text = tostring(r.left or "")
                slot.left.TextColor3 = col
                slot.mid.Text = tostring(r.mid or "")
                slot.right.Text = tostring(r.right or "")
                local subStr = tostring(r.sub or "")
                slot.sub.Text = subStr
                slot.sub.Visible = (#subStr > 0)
                slot.stripe.Visible = (r.active == true) or hasCol
                slot.stripe.BackgroundColor3 = hasCol and col or acc
                local rawPct = tonumber(r.pct)
                local validPct = showBars and type(rawPct) == "number" and rawPct == rawPct and math.abs(rawPct) ~= math.huge
                if validPct then
                    local clamped = math.clamp(rawPct, 0, 100)
                    slot.track.Visible = true
                    slot.fill.Size = UDim2.fromScale(clamped / 100, 1)
                    slot.fill.BackgroundColor3 = hasCol and col or acc
                else
                    slot.track.Visible = false
                end
                slot.divider.Visible = (i < visCount)
                slot.frame.Visible = true
            else
                slot.frame.Visible = false
            end
        end
        if activeCount ~= lastVisCount then
            lastVisCount = activeCount
            local targetH = (activeCount > 0) and ((activeCount * rowH) + 8) or 0
            root.Size = UDim2.new(1, 0, 0, targetH)
            root.Visible = activeCount > 0
        end
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        callbacks = {}
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addPipelineBar(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local maxStages = math.clamp(math.floor(H.sanitizeNumber(opts.maxStages, 4)), 1, 6)
    local barH = math.clamp(math.floor(H.sanitizeNumber(opts.height, 30)), 26, 40)

    local root = Instance.new("Frame")
    root.Name = "PipelineBar"
    root.Size = UDim2.new(1, 0, 0, barH)
    root.BackgroundColor3 = TOKENS.BASE
    root.BorderSizePixel = 0
    root.ClipsDescendants = true
    root.Parent = parent
    H.corner(root, 6)
    H.stroke(root, TOKENS.BORDER, 1)
    H.pad(root, 6, 6, 0, 0)

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Horizontal
    layout.VerticalAlignment = Enum.VerticalAlignment.Center
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Padding = UDim.new(0, 2)
    layout.Parent = root

    local chevW = 10
    local stagePct = 1 / maxStages
    local chevDed = math.ceil(((maxStages - 1) * (chevW + 4)) / maxStages)
    local slots = table.create(maxStages)

    for i = 1, maxStages do
        local stLbl = H.label(root, {
            name = "Stage_" .. tostring(i),
            size = UDim2.new(stagePct, -chevDed, 1, 0),
            bold = true,
            textSize = 11,
            color = TOKENS.MUTED,
            alignX = Enum.TextXAlignment.Center,
            text = "--",
            order = (i * 2) - 1,
        })
        local chev = nil
        if i < maxStages then
            chev = H.label(root, {
                name = "Chev_" .. tostring(i),
                size = UDim2.new(0, chevW, 1, 0),
                bold = true,
                textSize = 11,
                color = TOKENS.DIM,
                alignX = Enum.TextXAlignment.Center,
                text = ">",
                order = i * 2,
            })
        end
        slots[i] = { label = stLbl, chev = chev }
    end

    local lastSig = "__init__"
    local ctrl = { frame = root }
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
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for i = 1, maxStages do
            local slot = slots[i]
            local st = list[i]
            if type(st) == "table" then
                local col = H.resolveColor(st.color or "muted", acc, TOKENS.MUTED)
                local tag = string.upper(tostring(st.tag or ""))
                local val = tostring(st.value or "--")
                slot.label.Text = (#tag > 0) and (tag .. ": " .. val) or val
                slot.label.TextColor3 = col
                slot.label.Visible = true
                if slot.chev then
                    slot.chev.Visible = (i < count)
                end
            else
                slot.label.Visible = false
                if slot.chev then
                    slot.chev.Visible = false
                end
            end
        end
    end
    function ctrl:destroy()
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addPresetGrid(kernel, parent, presetsOrOpts, maybeOpts)
    local presets = nil
    local opts = nil
    if type(maybeOpts) == "table" then
        presets = type(presetsOrOpts) == "table" and presetsOrOpts or {}
        opts = maybeOpts
    elseif type(presetsOrOpts) == "table" and type(presetsOrOpts.presets) == "table" then
        presets = presetsOrOpts.presets
        opts = presetsOrOpts
    else
        presets = type(presetsOrOpts) == "table" and presetsOrOpts or {}
        opts = {}
    end

    H.elevateIdentity()
    local cols = math.clamp(math.floor(H.sanitizeNumber(opts.columns or presets.columns, 2)), 1, 4)
    local rowH = math.clamp(math.floor(H.sanitizeNumber(opts.rowHeight, 38)), TOKENS.MIN_TAP_H, 48)
    local gap = 6
    local valid = {}
    for _, p in ipairs(presets) do
        if type(p) == "table" then
            table.insert(valid, p)
        end
    end
    local total = #valid
    local rowCount = math.max(1, math.ceil(total / cols))
    local totalH = (rowCount * rowH) + ((rowCount - 1) * gap)

    local root = Instance.new("Frame")
    root.Name = "PresetGrid"
    root.Size = UDim2.new(1, 0, 0, totalH)
    root.BackgroundTransparency = 1
    root.Parent = parent

    local activeId = opts.activeId
    local itemsById = {}
    local conns = {}

    local function paintActive()
        local acc = kernel:getAccentColor()
        for id, entry in pairs(itemsById) do
            local isSel = (activeId ~= nil and id == activeId)
            entry.stroke.Color = isSel and acc or entry.baseBorder
            entry.stroke.Thickness = isSel and 1.8 or 1
            entry.btn.BackgroundColor3 = isSel and TOKENS.ELEVATED or TOKENS.BASE
            entry.btn.TextColor3 = isSel and acc or TOKENS.TEXT
        end
    end

    for idx, preset in ipairs(valid) do
        local id = preset.id ~= nil and preset.id or tostring(idx)
        local rowIdx = math.floor((idx - 1) / cols)
        local colIdx = (idx - 1) % cols
        local itemsInRow = math.min(cols, total - (rowIdx * cols))
        local wScale = 1 / itemsInRow
        local padAdj = (itemsInRow > 1) and (-gap * (itemsInRow - 1) / itemsInRow) or 0
        local xOff = (itemsInRow > 1) and (colIdx * (gap / itemsInRow)) or 0
        local yOff = rowIdx * (rowH + gap)

        local btn = H.button(root, {
            name = "Preset_" .. tostring(id),
            size = UDim2.new(wScale, math.floor(padAdj), 0, rowH),
            pos = UDim2.new(colIdx * wScale, math.floor(xOff), 0, yOff),
            bg = TOKENS.BASE,
            bold = true,
            textSize = 11,
            color = TOKENS.TEXT,
            text = tostring(preset.label or id),
        })
        H.corner(btn, 7)
        local baseBorder = preset.accent and H.resolveColor(preset.accent, kernel:getAccentColor(), TOKENS.BORDER) or TOKENS.BORDER
        local st = H.stroke(btn, baseBorder, 1)

        itemsById[id] = { btn = btn, stroke = st, baseBorder = baseBorder }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            activeId = id
            paintActive()
            if type(preset.onClick) == "function" then
                pcall(preset.onClick, id)
            elseif type(opts.onSelect) == "function" then
                pcall(opts.onSelect, id)
            end
        end))
    end
    paintActive()

    local unsubAccent = kernel:onThemeAccentChanged(function()
        paintActive()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    local ctrl = { frame = root }
    function ctrl:setActive(id)
        activeId = id
        H.elevateIdentity()
        paintActive()
    end
    function ctrl:getActive()
        return activeId
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addSegmentedTabs(kernel, parent, workspaceId, itemsOrOpts, maybeOpts)
    local items = nil
    local opts = nil
    if type(maybeOpts) == "table" then
        items = type(itemsOrOpts) == "table" and itemsOrOpts or {}
        opts = maybeOpts
    elseif type(itemsOrOpts) == "table" and type(itemsOrOpts.items) == "table" then
        items = itemsOrOpts.items
        opts = itemsOrOpts
    else
        items = type(itemsOrOpts) == "table" and itemsOrOpts or {}
        opts = {}
    end

    H.elevateIdentity()
    local count = math.clamp(#items, 1, 6)
    local barH = math.clamp(math.floor(H.sanitizeNumber(opts.height, TOKENS.MIN_TAP_H + 6)), TOKENS.MIN_TAP_H + 6, 50)
    local gap = 4
    local activeId = opts.activeId or (type(items[1]) == "table" and items[1].id or nil)

    local wrapper = Instance.new("Frame")
    wrapper.Name = "SegmentedTabsHost"
    wrapper.Size = UDim2.new(1, 0, 0, 0)
    wrapper.AutomaticSize = Enum.AutomaticSize.Y
    wrapper.BackgroundTransparency = 1
    wrapper.Parent = parent

    local wrapLayout = Instance.new("UIListLayout")
    wrapLayout.FillDirection = Enum.FillDirection.Vertical
    wrapLayout.Padding = UDim.new(0, 6)
    wrapLayout.SortOrder = Enum.SortOrder.LayoutOrder
    wrapLayout.Parent = wrapper

    local bar = Instance.new("Frame")
    bar.Name = "SegBar"
    bar.Size = UDim2.new(1, 0, 0, barH)
    bar.BackgroundColor3 = TOKENS.BASE
    bar.BorderSizePixel = 0
    bar.LayoutOrder = 1
    bar.Parent = wrapper
    H.corner(bar, 7)
    H.stroke(bar, TOKENS.BORDER, 1)
    H.pad(bar, 3, 3, 3, 3)

    local panelsHost = Instance.new("Frame")
    panelsHost.Name = "SubViews"
    panelsHost.Size = UDim2.new(1, 0, 0, 0)
    panelsHost.AutomaticSize = Enum.AutomaticSize.Y
    panelsHost.BackgroundTransparency = 1
    panelsHost.Visible = false
    panelsHost.LayoutOrder = 2
    panelsHost.Parent = wrapper

    local slots = table.create(count)
    local panels = {}
    local listeners = {}
    local conns = {}
    if type(opts.onChange) == "function" then
        table.insert(listeners, opts.onChange)
    elseif type(opts.onSelect) == "function" then
        table.insert(listeners, opts.onSelect)
    end

    local ctrl = { frame = wrapper, activeId = activeId }

    local function syncPanels()
        local anyPanel = false
        for id, pEntry in pairs(panels) do
            anyPanel = true
            pEntry.frame.Visible = (id == activeId)
        end
        panelsHost.Visible = anyPanel
    end

    local function paintActive()
        local acc = kernel:getAccentColor()
        for i = 1, count do
            local slot = slots[i]
            local isAct = (slot.id == activeId)
            slot.btn.BackgroundColor3 = isAct and TOKENS.ELEVATED or TOKENS.BASE
            slot.btn.BackgroundTransparency = isAct and 0 or 1
            slot.btn.TextColor3 = isAct and acc or TOKENS.MUTED
            slot.stroke.Color = isAct and acc or TOKENS.BORDER
            slot.stroke.Transparency = isAct and 0.15 or 1
        end
        syncPanels()
    end

    local frac = 1 / count
    local padRight = math.floor(((count - 1) * gap) / count)
    for i = 1, count do
        local spec = type(items[i]) == "table" and items[i] or { id = tostring(i), label = tostring(i) }
        local segId = spec.id
        local btn = H.button(bar, {
            name = "Seg_" .. tostring(segId),
            size = UDim2.new(frac, -padRight, 1, 0),
            pos = UDim2.new((i - 1) * frac, (i - 1) * (gap - padRight), 0, 0),
            bg = TOKENS.BASE,
            bgTrans = 1,
            bold = true,
            textSize = 11,
            color = TOKENS.MUTED,
            text = tostring(spec.label or segId),
        })
        H.corner(btn, 5)
        local st = H.stroke(btn, TOKENS.BORDER, 1, 1)

        table.insert(conns, btn.MouseButton1Click:Connect(function()
            ctrl:setActive(segId, false)
        end))
        slots[i] = { id = segId, btn = btn, stroke = st }
    end

    function ctrl:setActive(id, silent)
        if activeId == id then
            paintActive()
            return
        end
        activeId = id
        ctrl.activeId = id
        H.elevateIdentity()
        paintActive()
        if silent ~= true then
            for _, fn in ipairs(listeners) do
                pcall(fn, id)
            end
            kernel:refreshVisibility()
        end
    end
    function ctrl:getActive()
        return activeId
    end
    function ctrl:onChange(fn)
        if type(fn) == "function" then
            table.insert(listeners, fn)
        end
        return ctrl
    end
    function ctrl:getPanel(id)
        if panels[id] then
            return panels[id].api
        end
        H.elevateIdentity()
        local pFrame = Instance.new("Frame")
        pFrame.Name = "SegPanel_" .. tostring(id)
        pFrame.Size = UDim2.new(1, 0, 0, 0)
        pFrame.AutomaticSize = Enum.AutomaticSize.Y
        pFrame.BackgroundTransparency = 1
        pFrame.Visible = (id == activeId)
        pFrame.Parent = panelsHost

        local pLayout = Instance.new("UIListLayout")
        pLayout.FillDirection = Enum.FillDirection.Vertical
        pLayout.Padding = UDim.new(0, 6)
        pLayout.SortOrder = Enum.SortOrder.LayoutOrder
        pLayout.Parent = pFrame

        local pApi = bindSectionApi(kernel, pFrame, workspaceId)
        panels[id] = { frame = pFrame, api = pApi }
        panelsHost.Visible = true
        return pApi
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        for _, pEntry in pairs(panels) do
            if type(pEntry.api.destroy) == "function" then
                pEntry.api:destroy()
            end
        end
        panels = {}
        H.safeDestroy(wrapper)
    end

    local unsubAccent = kernel:onThemeAccentChanged(function()
        paintActive()
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    paintActive()
    H.registerVisibility(kernel, wrapper, opts)
    return ctrl
end

function Visuals.addThreatList(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local maxRows = math.clamp(math.floor(H.sanitizeNumber(opts.maxRows, 5)), 1, 10)

    local root = Instance.new("Frame")
    root.Name = "ThreatList"
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundColor3 = TOKENS.BASE
    root.BorderSizePixel = 0
    root.Parent = parent
    H.corner(root, 7)
    H.stroke(root, TOKENS.BORDER, 1)
    H.pad(root, 6, 6, 6, 6)

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = root

    local emptyLbl = H.label(root, {
        size = UDim2.new(1, 0, 0, 24),
        textSize = 11,
        color = TOKENS.DIM,
        text = "No nearby threats",
        order = 0,
    })

    local slots = table.create(maxRows)
    local callbacks = table.create(maxRows)
    local conns = {}

    for i = 1, maxRows do
        local btn = H.button(root, {
            name = "ThreatRow_" .. tostring(i),
            size = UDim2.new(1, 0, 0, TOKENS.MIN_TAP_H),
            bg = TOKENS.SURFACE,
            text = "",
            order = i,
        })
        btn.Visible = false
        H.corner(btn, 6)

        local bar = Instance.new("Frame")
        bar.Size = UDim2.new(0, 3, 1, -8)
        bar.Position = UDim2.fromOffset(0, 4)
        bar.BackgroundColor3 = TOKENS.DIM
        bar.BorderSizePixel = 0
        bar.Parent = btn

        local nameLbl = H.label(btn, {
            size = UDim2.new(0.62, -10, 1, 0),
            pos = UDim2.fromOffset(9, 0),
            textSize = 11,
            color = TOKENS.TEXT,
            text = "",
        })
        local metaLbl = H.label(btn, {
            size = UDim2.new(0.38, -8, 1, 0),
            pos = UDim2.new(0.62, 0, 0, 0),
            bold = true,
            textSize = 11,
            color = TOKENS.MUTED,
            alignX = Enum.TextXAlignment.Right,
            text = "",
        })

        slots[i] = { btn = btn, bar = bar, name = nameLbl, meta = metaLbl }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local cb = callbacks[i]
            if type(cb) == "function" then
                pcall(cb)
            end
        end))
    end

    local lastSig = "__init__"
    local ctrl = { frame = root }
    function ctrl:setRows(rows)
        local list = type(rows) == "table" and rows or {}
        local count = math.min(maxRows, #list)
        local sigParts = { tostring(count) }
        for i = 1, count do
            local r = list[i]
            if type(r) == "table" then
                callbacks[i] = r.onTap
                table.insert(sigParts, tostring(r.name or "") .. "|" .. tostring(r.tag or "") .. "|" .. tostring(r.verdict or "") .. "|" .. tostring(r.distText or "") .. "|" .. tostring(r.color or ""))
            else
                callbacks[i] = nil
            end
        end
        for i = count + 1, maxRows do
            callbacks[i] = nil
        end
        local sig = table.concat(sigParts, ";")
        if sig == lastSig then
            return
        end
        lastSig = sig
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        emptyLbl.Visible = (count == 0)
        for i = 1, maxRows do
            local slot = slots[i]
            local r = (i <= count) and list[i] or nil
            if type(r) == "table" then
                local col = H.resolveColor(r.color or "muted", acc, TOKENS.MUTED)
                local tagStr = tostring(r.tag or "")
                slot.name.Text = (#tagStr > 0) and (tagStr .. " " .. tostring(r.name or "?")) or tostring(r.name or "?")
                local vStr = tostring(r.verdict or "")
                local dStr = tostring(r.distText or "")
                slot.meta.Text = (#vStr > 0 and #dStr > 0) and (vStr .. " " .. dStr) or (vStr .. dStr)
                slot.meta.TextColor3 = col
                slot.bar.BackgroundColor3 = col
                slot.btn.Visible = true
            else
                slot.btn.Visible = false
            end
        end
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        callbacks = {}
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addSkillCdStrip(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()
    local maxSkills = math.clamp(math.floor(H.sanitizeNumber(opts.maxSkills, 6)), 1, 9)
    local cols = 3
    local cellH = TOKENS.MIN_TAP_H
    local gap = 5
    local rows = math.max(1, math.ceil(maxSkills / cols))

    local root = Instance.new("Frame")
    root.Name = "SkillCdStrip"
    root.Size = UDim2.new(1, 0, 0, (rows * cellH) + ((rows - 1) * gap))
    root.BackgroundTransparency = 1
    root.Parent = parent

    local pills = table.create(maxSkills)
    local colFrac = 1 / cols
    local padRight = math.floor(((cols - 1) * gap) / cols)
    for i = 1, maxSkills do
        local rIdx = math.floor((i - 1) / cols)
        local cIdx = (i - 1) % cols
        local cell = Instance.new("Frame")
        cell.Name = "Skill_" .. tostring(i)
        cell.Size = UDim2.new(colFrac, -padRight, 0, cellH)
        cell.Position = UDim2.new(cIdx * colFrac, cIdx * (gap - padRight), 0, rIdx * (cellH + gap))
        cell.BackgroundColor3 = TOKENS.BASE
        cell.BorderSizePixel = 0
        cell.Visible = false
        cell.Parent = root
        H.corner(cell, 6)
        local st = H.stroke(cell, TOKENS.BORDER, 1)

        local nm = H.label(cell, {
            size = UDim2.new(0.58, -6, 1, 0),
            pos = UDim2.fromOffset(7, 0),
            bold = true,
            textSize = 11,
            color = TOKENS.TEXT,
            text = "",
        })
        local cd = H.label(cell, {
            size = UDim2.new(0.42, -6, 1, 0),
            pos = UDim2.new(0.58, 0, 0, 0),
            bold = true,
            textSize = 11,
            color = TOKENS.GREEN,
            alignX = Enum.TextXAlignment.Right,
            text = "",
        })
        pills[i] = { frame = cell, stroke = st, name = nm, cd = cd }
    end

    local lastSig = "__init__"
    local ctrl = { frame = root }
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
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for i = 1, maxSkills do
            local p = pills[i]
            local it = (i <= count) and list[i] or nil
            if type(it) == "table" then
                local ready = it.ready == true
                local col = H.resolveColor(it.color or (ready and "active" or "muted"), acc, ready and TOKENS.GREEN or TOKENS.DIM)
                p.name.Text = tostring(it.label or "?")
                p.cd.Text = tostring(it.cdText or (ready and "RDY" or "--"))
                p.cd.TextColor3 = col
                p.stroke.Color = ready and col or TOKENS.BORDER
                p.frame.Visible = true
            else
                p.frame.Visible = false
            end
        end
    end
    function ctrl:destroy()
        H.safeDestroy(root)
    end
    H.registerVisibility(kernel, root, opts)
    return ctrl
end

function Visuals.addAlertBanner(kernel, parent, opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()

    local root = Instance.new("Frame")
    root.Name = "AlertBanner"
    root.Size = UDim2.new(1, 0, 0, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    root.BackgroundColor3 = Color3.fromHex("1B1710")
    root.BorderSizePixel = 0
    root.Visible = opts.visible == true
    root.Parent = parent
    H.corner(root, 7)
    local stroke = H.stroke(root, TOKENS.AMBER, 1)

    local stripe = Instance.new("Frame")
    stripe.Size = UDim2.new(0, 3, 1, 0)
    stripe.BackgroundColor3 = TOKENS.AMBER
    stripe.BorderSizePixel = 0
    stripe.Parent = root

    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -6, 0, 0)
    body.Position = UDim2.fromOffset(6, 0)
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.BackgroundTransparency = 1
    body.Parent = root
    H.pad(body, 10, 10, 8, 8)

    local layout = Instance.new("UIListLayout")
    layout.FillDirection = Enum.FillDirection.Vertical
    layout.Padding = UDim.new(0, 4)
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Parent = body

    local titleLbl = H.label(body, {
        size = UDim2.new(1, 0, 0, 16),
        bold = true,
        textSize = 12,
        color = TOKENS.AMBER,
        text = tostring(opts.title or "Notice"),
        order = 1,
    })
    local bodyLbl = H.label(body, {
        size = UDim2.new(1, 0, 0, 0),
        autoY = true,
        wrap = true,
        textSize = 11,
        color = TOKENS.TEXT,
        text = tostring(opts.body or ""),
        order = 2,
    })
    local actBtn = H.button(body, {
        name = "AlertAction",
        size = UDim2.new(0, 140, 0, TOKENS.MIN_TAP_H),
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 11,
        color = TOKENS.AMBER,
        text = "Action",
        order = 3,
    })
    actBtn.Visible = false
    H.corner(actBtn, 6)
    local actStroke = H.stroke(actBtn, TOKENS.AMBER, 1)

    local actionCb = nil
    local conns = {}
    table.insert(conns, actBtn.MouseButton1Click:Connect(function()
        if type(actionCb) == "function" then
            H.elevateIdentity()
            pcall(actionCb)
        end
    end))

    local lastSig = "__init__"
    local ctrl = { frame = root }
    function ctrl:setAlert(visible, title, bodyText, level, actionLabel, onAction)
        actionCb = onAction
        local hasAction = (type(onAction) == "function") and "1" or "0"
        local sig = table.concat({
            visible == true and "1" or "0",
            tostring(title or ""),
            tostring(bodyText or ""),
            tostring(level or "warn"),
            tostring(actionLabel or ""),
            hasAction,
        }, "|")
        if sig == lastSig then
            return
        end
        lastSig = sig
        H.elevateIdentity()
        root.Visible = (visible == true)
        if visible ~= true then
            return
        end
        local col = H.resolveColor(level or "warn", kernel:getAccentColor(), TOKENS.AMBER)
        titleLbl.Text = tostring(title or "Notice")
        titleLbl.TextColor3 = col
        bodyLbl.Text = tostring(bodyText or "")
        bodyLbl.Visible = (#bodyLbl.Text > 0)
        stripe.BackgroundColor3 = col
        stroke.Color = col
        if type(actionLabel) == "string" and #actionLabel > 0 and type(onAction) == "function" then
            actBtn.Text = actionLabel
            actBtn.TextColor3 = col
            actStroke.Color = col
            actBtn.Visible = true
        else
            actBtn.Visible = false
        end
    end
    function ctrl:setVisible(v)
        lastSig = "__vis__"
        root.Visible = v == true
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        actionCb = nil
        H.safeDestroy(root)
    end
    return ctrl
end

-- --- Section & Workspace API Binder ---
bindSectionApi = function(kernel, container, workspaceId)
    local owned = {}
    local api = { container = container }

    local function track(ctrl)
        if type(ctrl) == "table" and type(ctrl.destroy) == "function" then
            table.insert(owned, ctrl)
        end
        return ctrl
    end

    function api:addCard(title, opts)
        opts = type(opts) == "table" and opts or {}
        H.elevateIdentity()
        local card = Instance.new("Frame")
        card.Name = "Card_" .. tostring(title or "Group")
        card.Size = UDim2.new(1, 0, 0, 0)
        card.AutomaticSize = Enum.AutomaticSize.Y
        card.BackgroundColor3 = TOKENS.SURFACE
        card.BorderSizePixel = 0
        card.Parent = container
        H.corner(card, 8)
        H.stroke(card, TOKENS.BORDER, 1)

        local cLayout = Instance.new("UIListLayout")
        cLayout.FillDirection = Enum.FillDirection.Vertical
        cLayout.Padding = UDim.new(0, 0)
        cLayout.SortOrder = Enum.SortOrder.LayoutOrder
        cLayout.Parent = card

        if type(title) == "string" and #title > 0 then
            local hdr = Instance.new("Frame")
            hdr.Size = UDim2.new(1, 0, 0, 32)
            hdr.BackgroundColor3 = TOKENS.ELEVATED
            hdr.BorderSizePixel = 0
            hdr.LayoutOrder = 1
            hdr.Parent = card
            H.corner(hdr, 8)

            local bar = Instance.new("Frame")
            bar.Size = UDim2.fromOffset(3, 16)
            bar.Position = UDim2.new(0, 8, 0.5, 0)
            bar.AnchorPoint = Vector2.new(0, 0.5)
            bar.BackgroundColor3 = kernel:getAccentColor()
            bar.BorderSizePixel = 0
            bar.Parent = hdr
            H.corner(bar, 2)
            table.insert(kernel._accentTargets, { inst = bar, prop = "BackgroundColor3" })

            H.label(hdr, {
                size = UDim2.new(1, -24, 1, 0),
                pos = UDim2.fromOffset(18, 0),
                bold = true,
                textSize = 12,
                color = TOKENS.TEXT,
                text = title,
            })
        end

        local body = Instance.new("Frame")
        body.Size = UDim2.new(1, 0, 0, 0)
        body.AutomaticSize = Enum.AutomaticSize.Y
        body.BackgroundTransparency = 1
        body.LayoutOrder = 2
        body.Parent = card
        H.pad(body, 10, 10, 8, 10)

        local bLayout = Instance.new("UIListLayout")
        bLayout.FillDirection = Enum.FillDirection.Vertical
        bLayout.Padding = UDim.new(0, 6)
        bLayout.SortOrder = Enum.SortOrder.LayoutOrder
        bLayout.Parent = body

        H.registerVisibility(kernel, card, opts)
        local subApi = bindSectionApi(kernel, body, workspaceId)
        subApi.frame = card
        track(subApi)
        return subApi
    end

    api.addSection = api.addCard

    function api:addColumns(count)
        local n = math.clamp(math.floor(H.sanitizeNumber(count, 2)), 1, 3)
        H.elevateIdentity()
        local row = Instance.new("Frame")
        row.Name = "Columns"
        row.Size = UDim2.new(1, 0, 0, 0)
        row.AutomaticSize = Enum.AutomaticSize.Y
        row.BackgroundTransparency = 1
        row.Parent = container

        local gap = 8
        local frac = 1 / n
        local padRight = math.floor(((n - 1) * gap) / n)
        local cols = table.create(n)
        for i = 1, n do
            local col = Instance.new("Frame")
            col.Name = "Col_" .. tostring(i)
            col.Size = UDim2.new(frac, -padRight, 0, 0)
            col.Position = UDim2.new((i - 1) * frac, (i - 1) * (gap - padRight), 0, 0)
            col.AutomaticSize = Enum.AutomaticSize.Y
            col.BackgroundTransparency = 1
            col.Parent = row

            local cLay = Instance.new("UIListLayout")
            cLay.FillDirection = Enum.FillDirection.Vertical
            cLay.Padding = UDim.new(0, 8)
            cLay.SortOrder = Enum.SortOrder.LayoutOrder
            cLay.Parent = col

            cols[i] = track(bindSectionApi(kernel, col, workspaceId))
        end
        return table.unpack(cols, 1, n)
    end

    function api:addToggle(id, opts)
        return track(Inputs.addToggle(kernel, container, workspaceId, id, opts))
    end
    function api:addSlider(id, opts)
        return track(Inputs.addSlider(kernel, container, workspaceId, id, opts))
    end
    function api:addDropdown(id, opts)
        return track(Inputs.addDropdown(kernel, container, workspaceId, id, opts))
    end
    function api:addMultiDropdown(id, opts)
        return track(Inputs.addMultiDropdown(kernel, container, workspaceId, id, opts))
    end
    function api:addInput(id, opts)
        return track(Inputs.addInput(kernel, container, workspaceId, id, opts))
    end
    function api:addButton(opts)
        return track(Inputs.addButton(kernel, container, workspaceId, opts))
    end
    function api:addPairedButtons(leftOpts, rightOpts)
        local l, r = Inputs.addPairedButtons(kernel, container, workspaceId, leftOpts, rightOpts)
        track(l)
        track(r)
        return l, r
    end
    function api:addAccordion(title, defaultOpen, opts)
        return track(Inputs.addAccordion(kernel, container, workspaceId, title, defaultOpen, opts))
    end
    function api:addSectionHeader(title, opts)
        return track(Inputs.addSectionHeader(kernel, container, title, opts))
    end
    function api:addParagraph(text, opts)
        return track(Inputs.addParagraph(kernel, container, text, opts))
    end
    function api:addHeroCard(opts)
        return track(Visuals.addHeroCard(kernel, container, opts))
    end
    function api:addKpiGrid(opts)
        return track(Visuals.addKpiGrid(kernel, container, opts))
    end
    function api:addProgressBar(opts)
        return track(Visuals.addProgressBar(kernel, container, opts))
    end
    function api:addSparkChart(opts)
        return track(Visuals.addSparkChart(kernel, container, opts))
    end
    function api:addStatusChips(opts)
        return track(Visuals.addStatusChips(kernel, container, opts))
    end
    function api:addMetricTable(opts)
        return track(Visuals.addMetricTable(kernel, container, opts))
    end
    function api:addPipelineBar(opts)
        return track(Visuals.addPipelineBar(kernel, container, opts))
    end
    function api:addPresetGrid(presetsOrOpts, maybeOpts)
        return track(Visuals.addPresetGrid(kernel, container, presetsOrOpts, maybeOpts))
    end
    function api:addSegmentedTabs(itemsOrOpts, maybeOpts)
        return track(Visuals.addSegmentedTabs(kernel, container, workspaceId, itemsOrOpts, maybeOpts))
    end
    function api:addThreatList(opts)
        return track(Visuals.addThreatList(kernel, container, opts))
    end
    function api:addSkillCdStrip(opts)
        return track(Visuals.addSkillCdStrip(kernel, container, opts))
    end
    function api:addAlertBanner(opts)
        return track(Visuals.addAlertBanner(kernel, container, opts))
    end
    function api:refreshVisibility()
        kernel:refreshVisibility()
    end
    function api:destroy()
        for i = #owned, 1, -1 do
            local item = owned[i]
            owned[i] = nil
            if type(item.destroy) == "function" then
                pcall(item.destroy, item)
            end
        end
    end

    return api
end

-- --- Headless Tactical Mini-HUD Pill + Quick Drawer (~35 Instances) ---
local MiniHud = {}

function MiniHud.build(kernel, opts)
    opts = type(opts) == "table" and opts or {}
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignMiniHud")
    H.elevateIdentity()

    local COLLAPSED_H = 48
    local DRAWER_H = 140
    local vp = H.getViewportSize()
    local barW = math.clamp(math.floor(vp.X - 16), 300, 520)

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignMiniHud"
    gui.DisplayOrder = 50
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Parent = uiRoot

    local bar = Instance.new("Frame")
    bar.Name = "MiniHudBar"
    bar.Size = UDim2.fromOffset(barW, COLLAPSED_H)
    bar.AnchorPoint = Vector2.new(0.5, 0)
    bar.Position = UDim2.new(0.5, 0, 0, 8)
    bar.BackgroundColor3 = TOKENS.BASE
    bar.BorderSizePixel = 0
    bar.Active = true
    bar.ClipsDescendants = true
    bar.Parent = gui
    H.corner(bar, 10)
    local barStroke = H.stroke(bar, TOKENS.BORDER, 1.4)

    local statusDot = Instance.new("Frame")
    statusDot.Name = "StatusDot"
    statusDot.Size = UDim2.fromOffset(8, 8)
    statusDot.Position = UDim2.fromOffset(10, 19)
    statusDot.BackgroundColor3 = TOKENS.GREEN
    statusDot.BorderSizePixel = 0
    statusDot.Parent = bar
    H.corner(statusDot, 4)

    local BTN_W = 48
    local BTN_GAP = 4
    local CHEV_W = 30
    local RIGHT_RESERVED = (4 * BTN_W) + (4 * BTN_GAP) + CHEV_W + 12
    local textW = math.max(24, barW - 28 - RIGHT_RESERVED)

    local line1Lbl = H.label(bar, {
        name = "Line1",
        size = UDim2.fromOffset(textW, 18),
        pos = UDim2.fromOffset(24, 5),
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        text = tostring(opts.title or "GENESIS"),
    })
    local line2Lbl = H.label(bar, {
        name = "Line2",
        size = UDim2.fromOffset(textW, 16),
        pos = UDim2.fromOffset(24, 24),
        textSize = 11,
        color = TOKENS.MUTED,
        text = "Headless AFK Ready",
    })

    local progTrack = Instance.new("Frame")
    progTrack.Name = "ProgTrack"
    progTrack.Size = UDim2.new(1, 0, 0, 3)
    progTrack.Position = UDim2.fromOffset(0, COLLAPSED_H - 3)
    progTrack.BackgroundColor3 = TOKENS.ELEVATED
    progTrack.BorderSizePixel = 0
    progTrack.Visible = false
    progTrack.Parent = bar

    local progFill = Instance.new("Frame")
    progFill.Name = "ProgFill"
    progFill.Size = UDim2.fromScale(0, 1)
    progFill.BackgroundColor3 = kernel:getAccentColor()
    progFill.BorderSizePixel = 0
    progFill.Parent = progTrack

    local conns = {}
    local expanded = false
    local quickSlots = table.create(4)
    local quickSpecs = {
        { label = "Deck", color = "accent", confirm = false, onClick = function()
            kernel:toggleDeck()
        end },
        { label = "AFK", color = "cyan", confirm = false, onClick = function()
            if type(kernel._callbacks.onToggleAfk) == "function" then
                pcall(kernel._callbacks.onToggleAfk)
            elseif kernel.afk then
                kernel.afk:setVisible(not kernel.afk:isVisible())
            end
        end },
        { label = "Pause", color = "amber", confirm = false, onClick = function()
            if type(kernel._callbacks.onTogglePause) == "function" then
                pcall(kernel._callbacks.onTogglePause)
            end
        end },
        { label = "Panic", color = "red", confirm = true, onClick = function()
            if type(kernel._callbacks.onPanic) == "function" then
                pcall(kernel._callbacks.onPanic)
            else
                kernel:setPanicHidden(true)
            end
        end },
    }
    local armedTokens = table.create(4)

    for i = 1, 4 do
        local spec = quickSpecs[i]
        local xFromRight = RIGHT_RESERVED - ((i - 1) * (BTN_W + BTN_GAP))
        local btn = H.button(bar, {
            name = "Quick_" .. spec.label,
            size = UDim2.fromOffset(BTN_W, TOKENS.MIN_TAP_H),
            pos = UDim2.new(1, -xFromRight, 0, 5),
            bg = TOKENS.ELEVATED,
            bold = true,
            textSize = 11,
            color = H.resolveColor(spec.color, kernel:getAccentColor(), TOKENS.TEXT),
            text = spec.label,
        })
        H.corner(btn, 6)
        quickSlots[i] = btn

        table.insert(conns, btn.MouseButton1Click:Connect(function()
            H.elevateIdentity()
            local curSpec = quickSpecs[i]
            if type(curSpec) ~= "table" or type(curSpec.onClick) ~= "function" then
                return
            end
            if curSpec.confirm == true then
                if armedTokens[i] == nil then
                    local tok = os.clock()
                    armedTokens[i] = tok
                    btn.Text = "Sure?"
                    btn.BackgroundColor3 = Color3.fromHex("3A181C")
                    btn.TextColor3 = TOKENS.AMBER
                    task.delay(1.8, function()
                        if armedTokens[i] == tok then
                            armedTokens[i] = nil
                            H.elevateIdentity()
                            pcall(function()
                                btn.Text = tostring(curSpec.label or "Panic")
                                btn.BackgroundColor3 = TOKENS.ELEVATED
                                btn.TextColor3 = H.resolveColor(curSpec.color, kernel:getAccentColor(), TOKENS.RED)
                            end)
                        end
                    end)
                    return
                end
                armedTokens[i] = nil
                btn.Text = tostring(curSpec.label or "Panic")
                btn.BackgroundColor3 = TOKENS.ELEVATED
                btn.TextColor3 = H.resolveColor(curSpec.color, kernel:getAccentColor(), TOKENS.RED)
            end
            pcall(curSpec.onClick)
        end))
    end

    local drawerBtn = H.button(bar, {
        name = "DrawerToggle",
        size = UDim2.fromOffset(CHEV_W, TOKENS.MIN_TAP_H),
        pos = UDim2.new(1, -(CHEV_W + 8), 0, 5),
        bg = TOKENS.SURFACE,
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        text = "v",
    })
    H.corner(drawerBtn, 6)

    local drawer = Instance.new("Frame")
    drawer.Name = "QuickDrawer"
    drawer.Size = UDim2.new(1, 0, 0, DRAWER_H)
    drawer.Position = UDim2.fromOffset(0, COLLAPSED_H)
    drawer.BackgroundColor3 = TOKENS.SURFACE
    drawer.BorderSizePixel = 0
    drawer.Active = true
    drawer.Visible = false
    drawer.Parent = bar

    local dDivider = Instance.new("Frame")
    dDivider.Size = UDim2.new(1, 0, 0, 1)
    dDivider.BackgroundColor3 = TOKENS.BORDER
    dDivider.BorderSizePixel = 0
    dDivider.Parent = drawer

    local dGoalLbl = H.label(drawer, {
        name = "DrawerGoal",
        size = UDim2.new(1, -20, 0, 16),
        pos = UDim2.fromOffset(10, 5),
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        text = "Goal: --",
    })

    local dTrack = Instance.new("Frame")
    dTrack.Size = UDim2.new(1, -20, 0, 4)
    dTrack.Position = UDim2.fromOffset(10, 23)
    dTrack.BackgroundColor3 = TOKENS.BASE
    dTrack.BorderSizePixel = 0
    dTrack.Parent = drawer

    local dFill = Instance.new("Frame")
    dFill.Size = UDim2.fromScale(0, 1)
    dFill.BackgroundColor3 = kernel:getAccentColor()
    dFill.BorderSizePixel = 0
    dFill.Parent = dTrack

    local dKpiLbl = H.label(drawer, {
        name = "DrawerKpi",
        size = UDim2.new(1, -20, 0, 16),
        pos = UDim2.fromOffset(10, 30),
        textSize = 11,
        color = TOKENS.TEXT,
        text = "-- | -- | --",
    })

    local dPipeLbl = H.label(drawer, {
        name = "DrawerPipe",
        size = UDim2.new(1, -20, 0, 15),
        pos = UDim2.fromOffset(10, 46),
        textSize = 11,
        color = TOKENS.MUTED,
        text = "FLOW: Idle",
    })

    local modeSlots = table.create(4)
    local modeCallbacks = table.create(4)
    for m = 1, 4 do
        local rIdx = math.floor((m - 1) / 2)
        local cIdx = (m - 1) % 2
        local mBtn = H.button(drawer, {
            name = "Mode_" .. tostring(m),
            size = UDim2.new(0.5, -13, 0, TOKENS.MIN_TAP_H),
            pos = UDim2.new(cIdx * 0.5, cIdx == 0 and 10 or 3, 0, 64 + (rIdx * 38)),
            bg = TOKENS.ELEVATED,
            bold = true,
            textSize = 11,
            color = TOKENS.TEXT,
            text = "",
        })
        mBtn.Visible = false
        H.corner(mBtn, 6)
        modeSlots[m] = mBtn
        table.insert(conns, mBtn.MouseButton1Click:Connect(function()
            local cb = modeCallbacks[m]
            if type(cb) == "function" then
                H.elevateIdentity()
                pcall(cb)
            end
        end))
    end

    local function syncLayout()
        local curVp = H.getViewportSize()
        local nextW = math.clamp(math.floor(curVp.X - 16), 300, 520)
        local nextH = expanded and (COLLAPSED_H + DRAWER_H) or COLLAPSED_H
        bar.Size = UDim2.fromOffset(nextW, nextH)
        local nextTextW = math.max(24, nextW - 28 - RIGHT_RESERVED)
        line1Lbl.Size = UDim2.fromOffset(nextTextW, 18)
        line2Lbl.Size = UDim2.fromOffset(nextTextW, 16)
        drawer.Visible = expanded
        drawerBtn.Text = expanded and "^" or "v"
    end

    table.insert(conns, drawerBtn.MouseButton1Click:Connect(function()
        H.elevateIdentity()
        expanded = not expanded
        syncLayout()
    end))

    local dragInput = nil
    local dragMoved = false
    local dragStart = nil
    local barStart = nil
    table.insert(conns, bar.InputBegan:Connect(function(input)
        if dragInput ~= nil then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
            dragMoved = false
            dragStart = input.Position
            barStart = bar.Position
        end
    end))
    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if dragInput == nil then
            return
        end
        if not bar.Parent or not bar.Visible or not gui.Enabled then
            dragInput = nil
            return
        end
        local isMatchingMouse = (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
        local isMatchingTouch = (dragInput.UserInputType == Enum.UserInputType.Touch and input == dragInput)
        if isMatchingMouse or isMatchingTouch then
            local d = input.Position - dragStart
            if math.abs(d.X) >= 6 or math.abs(d.Y) >= 6 then
                dragMoved = true
            end
            bar.Position = UDim2.new(barStart.X.Scale, barStart.X.Offset + d.X, barStart.Y.Scale, barStart.Y.Offset + d.Y)
        end
    end))
    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        if dragInput ~= nil and input == dragInput then
            local wasMoved = dragMoved
            dragInput = nil
            if not wasMoved and bar.Visible and gui.Enabled then
                kernel:toggleDeck()
            end
        end
    end))

    local cam = Workspace and Workspace.CurrentCamera
    if cam then
        table.insert(conns, cam:GetPropertyChangedSignal("ViewportSize"):Connect(syncLayout))
    end
    local unsubAccent = kernel:onThemeAccentChanged(function(acc)
        progFill.BackgroundColor3 = acc
        dFill.BackgroundColor3 = acc
        dGoalLbl.TextColor3 = acc
        drawerBtn.TextColor3 = acc
        if quickSpecs[1] and quickSpecs[1].color == "accent" then
            quickSlots[1].TextColor3 = acc
        end
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    local lastTextSig = ""
    local lastStatusSig = ""
    local lastProgPct = -1
    local lastDrawerSig = ""

    local pill = { screenGui = gui, raw = bar }
    function pill:setText(line1, line2)
        local l1 = tostring(line1 or "")
        local l2 = tostring(line2 or "")
        local sig = l1 .. "|" .. l2
        if sig == lastTextSig then
            return
        end
        lastTextSig = sig
        H.elevateIdentity()
        line1Lbl.Text = l1
        line2Lbl.Text = l2
        line2Lbl.Visible = (#l2 > 0)
    end
    function pill:setStatus(state)
        local sig = tostring(state or "idle")
        if sig == lastStatusSig then
            return
        end
        lastStatusSig = sig
        H.elevateIdentity()
        local col = H.resolveColor(state or "idle", kernel:getAccentColor(), TOKENS.DIM)
        statusDot.BackgroundColor3 = col
        barStroke.Color = col:Lerp(TOKENS.BORDER, 0.55)
    end
    function pill:setProgress(pct)
        if pct == nil then
            if lastProgPct ~= -1 then
                lastProgPct = -1
                progTrack.Visible = false
            end
            return
        end
        local clamped = math.clamp(H.sanitizeNumber(pct, 0), 0, 100)
        if math.abs(clamped - lastProgPct) <= 0.1 then
            return
        end
        lastProgPct = clamped
        H.elevateIdentity()
        progTrack.Visible = true
        progFill.Size = UDim2.fromScale(clamped / 100, 1)
    end
    function pill:setQuickActions(actions)
        if type(actions) ~= "table" then
            return
        end
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for i = 1, 4 do
            local sp = actions[i]
            if type(sp) == "table" then
                quickSpecs[i] = {
                    label = tostring(sp.label or quickSpecs[i].label),
                    color = sp.accent or sp.color or "text",
                    confirm = sp.confirm == true,
                    onClick = sp.onClick,
                }
                armedTokens[i] = nil
                quickSlots[i].Text = quickSpecs[i].label
                quickSlots[i].TextColor3 = H.resolveColor(quickSpecs[i].color, acc, TOKENS.TEXT)
                quickSlots[i].Visible = true
            end
        end
    end
    function pill:setDrawerModes(modes)
        local list = type(modes) == "table" and modes or {}
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        for m = 1, 4 do
            local sp = list[m]
            local btn = modeSlots[m]
            if type(sp) == "table" then
                btn.Text = tostring(sp.label or "Mode")
                btn.TextColor3 = H.resolveColor(sp.accent or "text", acc, TOKENS.TEXT)
                modeCallbacks[m] = sp.onClick
                btn.Visible = true
            else
                btn.Visible = false
                modeCallbacks[m] = nil
            end
        end
    end
    function pill:setDrawerData(data)
        local d = type(data) == "table" and data or {}
        local kpiLine = table.concat({
            tostring(d.kpi1 or "--"),
            tostring(d.kpi2 or "--"),
            tostring(d.kpi3 or "--"),
        }, "  |  ")
        local sig = table.concat({
            tostring(d.goalText or ""),
            tostring(d.progressPct or ""),
            kpiLine,
            tostring(d.pipelineText or ""),
        }, "|")
        if sig == lastDrawerSig then
            return
        end
        lastDrawerSig = sig
        H.elevateIdentity()
        dGoalLbl.Text = tostring(d.goalText or "Goal: --")
        local clamped = math.clamp(H.sanitizeNumber(d.progressPct, 0), 0, 100)
        dFill.Size = UDim2.fromScale(clamped / 100, 1)
        dKpiLbl.Text = kpiLine
        dPipeLbl.Text = tostring(d.pipelineText or "")
    end
    function pill:isDrawerOpen()
        return expanded == true
    end
    function pill:isVisible()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true and bar ~= nil and bar.Visible == true
    end
    function pill:setVisible(vis)
        H.elevateIdentity()
        bar.Visible = (vis == true)
        if type(kernel._syncLauncherVisibility) == "function" then
            kernel:_syncLauncherVisibility()
        end
    end
    function pill:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(gui)
    end
    return pill
end

-- --- Headless OLED AFK Command Screen (~20 Instances) ---
local AfkScreen = {}

function AfkScreen.build(kernel, opts)
    opts = type(opts) == "table" and opts or {}
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignAfk")
    H.elevateIdentity()

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignAfk"
    gui.DisplayOrder = 40
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = uiRoot

    local bg = Instance.new("Frame")
    bg.Name = "Backdrop"
    bg.Size = UDim2.fromScale(1, 1)
    bg.BackgroundColor3 = TOKENS.OLED_BG
    bg.BorderSizePixel = 0
    bg.Parent = gui

    local card = Instance.new("Frame")
    card.Name = "AfkCard"
    card.Size = UDim2.fromOffset(480, 290)
    card.AnchorPoint = Vector2.new(0.5, 0.5)
    card.Position = UDim2.fromScale(0.5, 0.5)
    card.BackgroundColor3 = TOKENS.BASE
    card.BorderSizePixel = 0
    card.ClipsDescendants = true
    card.Parent = bg
    H.corner(card, 12)
    H.stroke(card, TOKENS.BORDER, 1)

    local accentLine = Instance.new("Frame")
    accentLine.Size = UDim2.new(1, 0, 0, 3)
    accentLine.BackgroundColor3 = kernel:getAccentColor()
    accentLine.BorderSizePixel = 0
    accentLine.Parent = card

    local brandLbl = H.label(card, {
        size = UDim2.new(1, -200, 0, 24),
        pos = UDim2.fromOffset(18, 12),
        bold = true,
        textSize = 14,
        color = TOKENS.TEXT,
        text = tostring(opts.title or "GENESIS SOVEREIGN AFK"),
    })

    local keyBadge = H.label(card, {
        name = "KeyBadge",
        size = UDim2.fromOffset(82, 22),
        pos = UDim2.new(1, -110, 0, 13),
        anchor = Vector2.new(1, 0),
        bg = TOKENS.SURFACE,
        bgTrans = 0,
        bold = true,
        isBadge = true,
        textSize = 10,
        color = TOKENS.GREEN,
        alignX = Enum.TextXAlignment.Center,
        text = "",
    })
    keyBadge.Visible = false

    local statusBadge = H.label(card, {
        name = "StatusBadge",
        size = UDim2.fromOffset(86, 22),
        pos = UDim2.new(1, -18, 0, 13),
        anchor = Vector2.new(1, 0),
        bg = TOKENS.SURFACE,
        bgTrans = 0,
        bold = true,
        isBadge = true,
        textSize = 10,
        color = TOKENS.GREEN,
        alignX = Enum.TextXAlignment.Center,
        text = "[ACTIVE]",
    })

    local modeLbl = H.label(card, {
        size = UDim2.new(1, -36, 0, 26),
        pos = UDim2.fromOffset(18, 42),
        bold = true,
        textSize = 18,
        color = TOKENS.TEXT,
        text = "Standby",
    })

    local subLbl = H.label(card, {
        size = UDim2.new(1, -36, 0, 34),
        pos = UDim2.fromOffset(18, 70),
        textSize = 11,
        color = TOKENS.MUTED,
        wrap = true,
        alignY = Enum.TextYAlignment.Top,
        text = "Zone: None\nTrace: Waiting",
    })

    local goalLeft = H.label(card, {
        size = UDim2.new(0.58, -18, 0, 18),
        pos = UDim2.fromOffset(18, 112),
        bold = true,
        textSize = 11,
        color = TOKENS.TEXT,
        text = "Active Goal",
    })
    local goalRight = H.label(card, {
        size = UDim2.new(0.42, -18, 0, 18),
        pos = UDim2.new(0.58, 0, 0, 112),
        textSize = 11,
        color = TOKENS.MUTED,
        alignX = Enum.TextXAlignment.Right,
        text = "0% | ETA ?",
    })

    local track = Instance.new("Frame")
    track.Size = UDim2.new(1, -36, 0, 8)
    track.Position = UDim2.fromOffset(18, 134)
    track.BackgroundColor3 = TOKENS.ELEVATED
    track.BorderSizePixel = 0
    track.Parent = card

    local fill = Instance.new("Frame")
    fill.Size = UDim2.fromScale(0, 1)
    fill.BackgroundColor3 = kernel:getAccentColor()
    fill.BorderSizePixel = 0
    fill.Parent = track

    local kpiSummary = H.label(card, {
        name = "KpiSummary",
        size = UDim2.new(1, -36, 0, 74),
        pos = UDim2.fromOffset(18, 150),
        bg = TOKENS.SURFACE,
        bgTrans = 0,
        textSize = 11,
        color = TOKENS.TEXT,
        wrap = true,
        alignY = Enum.TextYAlignment.Top,
        text = "RATE: --\nGAINS: --\nSYSTEM: --",
    })

    local wakeBtn = H.button(card, {
        name = "WakeBtn",
        size = UDim2.new(0.58, -22, 0, 42),
        pos = UDim2.new(0, 18, 1, -56),
        bg = kernel:getAccentColor(),
        bold = true,
        textSize = 12,
        color = TOKENS.BASE,
        text = "Wake 3D / Close Overlay",
    })
    H.corner(wakeBtn, 8)

    local pauseBtn = H.button(card, {
        name = "PauseBtn",
        size = UDim2.new(0.42, -22, 0, 42),
        pos = UDim2.new(0.58, 4, 1, -56),
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        text = "Pause / Resume",
    })
    H.corner(pauseBtn, 8)

    local conns = {}
    local lastDataSig = ""
    local lastKeySig = ""
    local ctrl = { screenGui = gui }

    function ctrl:setVisible(vis)
        H.elevateIdentity()
        gui.Enabled = (vis == true)
        if type(kernel._syncLauncherVisibility) == "function" then
            kernel:_syncLauncherVisibility()
        end
    end
    function ctrl:isVisible()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
    end
    function ctrl:setKeyBadge(text, color)
        local txt = tostring(text or "")
        local sig = txt .. "|" .. tostring(color or "")
        if sig == lastKeySig then
            return
        end
        lastKeySig = sig
        H.elevateIdentity()
        if #txt == 0 then
            keyBadge.Visible = false
            brandLbl.Size = UDim2.new(1, -118, 0, 24)
            return
        end
        local col = H.resolveColor(color or "active", kernel:getAccentColor(), TOKENS.GREEN)
        keyBadge.Text = txt
        keyBadge.TextColor3 = col
        keyBadge.Visible = true
        brandLbl.Size = UDim2.new(1, -206, 0, 24)
    end
    function ctrl:setData(data)
        if type(data) ~= "table" then
            return
        end
        local pct = math.clamp(H.sanitizeNumber(data.progressPct, 0), 0, 100)
        local sig = table.concat({
            tostring(data.statusTag or ""),
            tostring(data.statusState or ""),
            tostring(data.mode or ""),
            tostring(data.zoneLine or ""),
            tostring(data.trace or ""),
            tostring(data.goalLabel or ""),
            string.format("%.1f", pct),
            tostring(data.etaText or ""),
            tostring(data.rateText or ""),
            tostring(data.gainsText or ""),
            tostring(data.sysText or ""),
            tostring(data.isPaused),
        }, "|")
        if sig == lastDataSig then
            return
        end
        lastDataSig = sig
        H.elevateIdentity()
        local acc = kernel:getAccentColor()
        local col = H.resolveColor(data.statusState or "active", acc, TOKENS.GREEN)
        local tag = tostring(data.statusTag or "ACTIVE")
        if string.sub(tag, 1, 1) ~= "[" then
            tag = "[" .. tag .. "]"
        end
        statusBadge.Text = tag
        statusBadge.TextColor3 = col
        accentLine.BackgroundColor3 = col
        if data.mode ~= nil then
            modeLbl.Text = tostring(data.mode)
        end
        subLbl.Text = tostring(data.zoneLine or "Zone: None") .. "\n" .. tostring(data.trace or "Trace: Waiting")
        if data.goalLabel ~= nil then
            goalLeft.Text = tostring(data.goalLabel)
        end
        goalRight.Text = string.format("%.0f%% | ETA %s", pct, tostring(data.etaText or "?"))
        fill.Size = UDim2.fromScale(pct / 100, 1)
        kpiSummary.Text = string.format(
            "RATE: %s\nGAINS: %s\nSYSTEM: %s",
            tostring(data.rateText or "--"),
            tostring(data.gainsText or "--"),
            tostring(data.sysText or "--")
        )
        if data.isPaused ~= nil then
            pauseBtn.Text = data.isPaused == true and "Resume Loops" or "Pause Loops"
        end
    end
    ctrl.update = ctrl.setData

    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(gui)
    end

    table.insert(conns, wakeBtn.MouseButton1Click:Connect(function()
        ctrl:setVisible(false)
        local cb = kernel._callbacks.onWake or opts.onWake
        if type(cb) == "function" then
            pcall(cb)
        end
    end))
    table.insert(conns, pauseBtn.MouseButton1Click:Connect(function()
        local cb = kernel._callbacks.onTogglePause or opts.onTogglePause
        if type(cb) == "function" then
            pcall(cb)
        end
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function(acc)
        wakeBtn.BackgroundColor3 = acc
        fill.BackgroundColor3 = acc
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    return ctrl
end

-- --- Floating Launcher Icon (4-5 Instances) ---
local Launcher = {}

function Launcher.build(kernel, opts)
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignFab")
    H.elevateIdentity()

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignFab"
    gui.DisplayOrder = 52
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = uiRoot

    local btn = Instance.new("TextButton")
    btn.Name = "FabButton"
    btn.Size = UDim2.fromOffset(42, 42)
    btn.Position = UDim2.new(0, 14, 0.5, -21)
    btn.BackgroundColor3 = TOKENS.SURFACE
    btn.AutoButtonColor = false
    btn.BorderSizePixel = 0
    btn.Active = true
    btn.Parent = gui
    H.corner(btn, 10)
    local btnStroke = H.stroke(btn, kernel:getAccentColor(), 1.5, 0.15)

    local asset = H.resolveLogoAsset()
    local hasLogo = (type(asset) == "string" and #asset > 0)
    if hasLogo then
        btn.Text = ""
        local logo = Instance.new("ImageLabel")
        logo.Name = "Logo"
        logo.Size = UDim2.fromOffset(26, 26)
        logo.AnchorPoint = Vector2.new(0.5, 0.5)
        logo.Position = UDim2.fromScale(0.5, 0.5)
        logo.BackgroundTransparency = 1
        logo.Image = asset
        logo.ScaleType = Enum.ScaleType.Fit
        logo.Parent = btn
    else
        btn.Text = "G"
        btn.FontFace = TOKENS.FONT_BOLD
        btn.TextSize = 18
        btn.TextColor3 = kernel:getAccentColor()
    end

    local function clampPos(x, y)
        local vp = H.getViewportSize()
        local maxX = math.max(6, vp.X - 48)
        local maxY = math.max(6, vp.Y - 48)
        return math.clamp(math.floor(x + 0.5), 6, maxX), math.clamp(math.floor(y + 0.5), 6, maxY)
    end

    local conns = {}
    local dragInput = nil
    local dragMoved = false
    local dragStart = nil
    local startAbsX = 0
    local startAbsY = 0

    table.insert(conns, btn.InputBegan:Connect(function(input)
        if dragInput ~= nil then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
            dragMoved = false
            dragStart = input.Position
            startAbsX = btn.AbsolutePosition.X
            startAbsY = btn.AbsolutePosition.Y
        end
    end))
    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if dragInput == nil then
            return
        end
        if not btn.Parent or not gui.Enabled then
            dragInput = nil
            return
        end
        local isMatchingMouse = (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
        local isMatchingTouch = (dragInput.UserInputType == Enum.UserInputType.Touch and input == dragInput)
        if isMatchingMouse or isMatchingTouch then
            local dx = input.Position.X - dragStart.X
            local dy = input.Position.Y - dragStart.Y
            if math.abs(dx) >= 6 or math.abs(dy) >= 6 then
                dragMoved = true
            end
            if dragMoved then
                local nextX, nextY = clampPos(startAbsX + dx, startAbsY + dy)
                btn.Position = UDim2.fromOffset(nextX, nextY)
            end
        end
    end))
    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        if dragInput ~= nil and input == dragInput then
            local wasMoved = dragMoved
            dragInput = nil
            if not wasMoved and gui.Enabled then
                kernel:toggleDeck()
            end
        end
    end))

    local cam = Workspace and Workspace.CurrentCamera
    if cam then
        table.insert(conns, cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
            local nextX, nextY = clampPos(btn.AbsolutePosition.X, btn.AbsolutePosition.Y)
            btn.Position = UDim2.fromOffset(nextX, nextY)
        end))
    end

    local unsubAccent = kernel:onThemeAccentChanged(function(acc)
        btnStroke.Color = acc
        if not hasLogo then
            btn.TextColor3 = acc
        end
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    local fab = { screenGui = gui }
    function fab:setVisible(vis)
        H.elevateIdentity()
        gui.Enabled = (vis == true)
    end
    function fab:isVisible()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
    end
    function fab:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(gui)
    end
    return fab
end

-- --- Lazy Overlays (Command Palette, Fail-Closed Confirm, Pooled Toast) ---
local Overlays = {}

function Overlays.buildCommandPalette(kernel)
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignPalette")
    H.elevateIdentity()

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignPalette"
    gui.DisplayOrder = 950
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = uiRoot

    local backdrop = H.button(gui, {
        name = "Backdrop",
        size = UDim2.fromScale(1, 1),
        bg = Color3.new(0, 0, 0),
        bgTrans = 0.55,
        text = "",
    })

    local modal = Instance.new("Frame")
    modal.Name = "PaletteModal"
    modal.Size = UDim2.new(0.92, 0, 0.76, 0)
    modal.AnchorPoint = Vector2.new(0.5, 0.5)
    modal.Position = UDim2.fromScale(0.5, 0.48)
    modal.BackgroundColor3 = TOKENS.BASE
    modal.BorderSizePixel = 0
    modal.ClipsDescendants = true
    modal.Parent = gui
    H.corner(modal, 10)
    local mStroke = H.stroke(modal, kernel:getAccentColor(), 1.2, 0.25)

    local lim = Instance.new("UISizeConstraint")
    lim.MinSize = Vector2.new(300, 260)
    lim.MaxSize = Vector2.new(480, 420)
    lim.Parent = modal

    local searchBox = Instance.new("TextBox")
    searchBox.Name = "SearchInput"
    searchBox.Size = UDim2.new(1, -24, 0, TOKENS.PRIMARY_TAP_H)
    searchBox.Position = UDim2.fromOffset(12, 12)
    searchBox.BackgroundColor3 = TOKENS.SURFACE
    searchBox.BorderSizePixel = 0
    searchBox.ClearTextOnFocus = false
    searchBox.FontFace = TOKENS.FONT_MED
    searchBox.TextSize = 12
    searchBox.TextColor3 = TOKENS.TEXT
    searchBox.PlaceholderText = "Search commands... (Esc to close)"
    searchBox.PlaceholderColor3 = TOKENS.DIM
    searchBox.TextXAlignment = Enum.TextXAlignment.Left
    searchBox.Text = ""
    searchBox.Parent = modal
    H.corner(searchBox, 7)
    H.pad(searchBox, 10, 10, 0, 0)
    H.stroke(searchBox, TOKENS.BORDER, 1)

    local listFrame = Instance.new("ScrollingFrame")
    listFrame.Name = "Results"
    listFrame.Size = UDim2.new(1, -24, 1, -72)
    listFrame.Position = UDim2.fromOffset(12, 60)
    listFrame.BackgroundTransparency = 1
    listFrame.BorderSizePixel = 0
    listFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
    listFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    listFrame.ScrollingDirection = Enum.ScrollingDirection.Y
    listFrame.ScrollBarThickness = 4
    listFrame.ScrollBarImageColor3 = kernel:getAccentColor()
    listFrame.Parent = modal

    local listLayout = Instance.new("UIListLayout")
    listLayout.FillDirection = Enum.FillDirection.Vertical
    listLayout.Padding = UDim.new(0, 4)
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Parent = listFrame

    local MAX_ROWS = 32
    local rows = table.create(MAX_ROWS)
    local rowCmds = table.create(MAX_ROWS)
    local conns = {}

    local function setOpen(openState)
        H.elevateIdentity()
        gui.Enabled = (openState == true)
        if openState == true then
            searchBox.Text = ""
            if UserInputService.TouchEnabled ~= true then
                pcall(function()
                    searchBox:CaptureFocus()
                end)
            end
        end
    end

    local function runCmd(cmd)
        if type(cmd) ~= "table" or type(cmd.run) ~= "function" then
            return
        end
        setOpen(false)
        local ok, err = pcall(cmd.run)
        if ok then
            kernel:notify("Command", tostring(cmd.title or cmd.id or "Done"), 2, "accent")
        else
            kernel:notify("Command Error", tostring(err), 4, "danger")
        end
    end

    for i = 1, MAX_ROWS do
        local btn = H.button(listFrame, {
            name = "CmdRow_" .. tostring(i),
            size = UDim2.new(1, -6, 0, TOKENS.PRIMARY_TAP_H),
            bg = TOKENS.SURFACE,
            text = "",
            order = i,
        })
        btn.Visible = false
        H.corner(btn, 6)

        local tLbl = H.label(btn, {
            size = UDim2.new(1, -92, 0, 18),
            pos = UDim2.fromOffset(10, 3),
            bold = true,
            textSize = 12,
            color = TOKENS.TEXT,
            text = "",
        })
        local sLbl = H.label(btn, {
            size = UDim2.new(1, -92, 0, 15),
            pos = UDim2.fromOffset(10, 21),
            textSize = 11,
            color = TOKENS.MUTED,
            text = "",
        })
        local cLbl = H.label(btn, {
            size = UDim2.fromOffset(74, 20),
            pos = UDim2.new(1, -8, 0.5, 0),
            anchor = Vector2.new(1, 0.5),
            bg = TOKENS.ELEVATED,
            bgTrans = 0,
            bold = true,
            isBadge = true,
            textSize = 10,
            color = kernel:getAccentColor(),
            alignX = Enum.TextXAlignment.Center,
            text = "CMD",
        })
        H.corner(cLbl, 4)

        rows[i] = { btn = btn, title = tLbl, sub = sLbl, cat = cLbl }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            local cmd = rowCmds[i]
            if cmd then
                runCmd(cmd)
            end
        end))
    end

    local function applyFilter(query)
        H.elevateIdentity()
        local q = string.lower(tostring(query or ""))
        local matched = 0
        for _, cmd in ipairs(kernel._commands) do
            local hay = string.lower(tostring(cmd.title or "") .. " " .. tostring(cmd.category or "") .. " " .. tostring(cmd.keywords or ""))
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
            runCmd(rowCmds[1])
        end
    end))
    table.insert(conns, backdrop.MouseButton1Click:Connect(function()
        setOpen(false)
    end))
    local unsubAccent = kernel:onThemeAccentChanged(function(acc)
        mStroke.Color = acc
        listFrame.ScrollBarImageColor3 = acc
        for i = 1, MAX_ROWS do
            rows[i].cat.TextColor3 = acc
        end
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    local ctrl = { screenGui = gui }
    function ctrl:open()
        setOpen(true)
        applyFilter("")
    end
    function ctrl:close()
        setOpen(false)
    end
    function ctrl:isOpen()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
    end
    function ctrl:refresh()
        if gui.Enabled then
            applyFilter(searchBox.Text)
        end
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(gui)
    end
    return ctrl
end

function Overlays.buildConfirmModal(kernel)
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignConfirm")
    H.elevateIdentity()

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignConfirm"
    gui.DisplayOrder = 960
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = false
    gui.Parent = uiRoot

    local backdrop = H.button(gui, {
        name = "Backdrop",
        size = UDim2.fromScale(1, 1),
        bg = Color3.new(0, 0, 0),
        bgTrans = 0.55,
        text = "",
    })

    local card = Instance.new("Frame")
    card.Name = "ConfirmCard"
    card.Size = UDim2.fromOffset(360, 178)
    card.AnchorPoint = Vector2.new(0.5, 0.5)
    card.Position = UDim2.fromScale(0.5, 0.5)
    card.BackgroundColor3 = TOKENS.BASE
    card.BorderSizePixel = 0
    card.Parent = gui
    H.corner(card, 10)
    H.stroke(card, TOKENS.RED, 1.3)

    local titleLbl = H.label(card, {
        size = UDim2.new(1, -28, 0, 22),
        pos = UDim2.fromOffset(14, 14),
        bold = true,
        textSize = 14,
        color = TOKENS.TEXT,
        text = "Confirm Action",
    })

    local bodyLbl = H.label(card, {
        size = UDim2.new(1, -28, 0, 72),
        pos = UDim2.fromOffset(14, 40),
        textSize = 12,
        color = TOKENS.MUTED,
        wrap = true,
        alignY = Enum.TextYAlignment.Top,
        text = "",
    })

    local cancelBtn = H.button(card, {
        name = "CancelBtn",
        size = UDim2.new(0.5, -18, 0, 42),
        pos = UDim2.new(0, 14, 1, -54),
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 12,
        color = TOKENS.TEXT,
        text = "Cancel",
    })
    H.corner(cancelBtn, 7)
    H.stroke(cancelBtn, TOKENS.BORDER, 1)

    local confirmBtn = H.button(card, {
        name = "ConfirmBtn",
        size = UDim2.new(0.5, -18, 0, 42),
        pos = UDim2.new(0.5, 4, 1, -54),
        bg = Color3.fromHex("3A151B"),
        bold = true,
        textSize = 12,
        color = TOKENS.RED,
        text = "Confirm",
    })
    H.corner(confirmBtn, 7)
    H.stroke(confirmBtn, TOKENS.RED, 1.2)

    local pendingConfirm = nil
    local pendingCancel = nil
    local conns = {}

    local function closeModal(runCancel)
        local cancelFn = pendingCancel
        pendingConfirm = nil
        pendingCancel = nil
        gui.Enabled = false
        if runCancel == true and type(cancelFn) == "function" then
            pcall(cancelFn)
        end
    end

    table.insert(conns, backdrop.MouseButton1Click:Connect(function()
        closeModal(true)
    end))
    table.insert(conns, cancelBtn.MouseButton1Click:Connect(function()
        closeModal(true)
    end))
    table.insert(conns, confirmBtn.MouseButton1Click:Connect(function()
        local fn = pendingConfirm
        pendingConfirm = nil
        pendingCancel = nil
        gui.Enabled = false
        if type(fn) == "function" then
            H.elevateIdentity()
            pcall(fn)
        end
    end))

    local ctrl = { screenGui = gui }
    function ctrl:show(title, body, onConfirm, onCancel)
        H.elevateIdentity()
        titleLbl.Text = tostring(title or "Confirm Action")
        bodyLbl.Text = tostring(body or "Proceed with this action?")
        pendingConfirm = onConfirm
        pendingCancel = onCancel
        gui.Enabled = true
    end
    function ctrl:close()
        closeModal(true)
    end
    function ctrl:isOpen()
        return gui ~= nil and gui.Parent ~= nil and gui.Enabled == true
    end
    function ctrl:destroy()
        H.disconnectAll(conns)
        pendingConfirm = nil
        pendingCancel = nil
        H.safeDestroy(gui)
    end
    return ctrl
end

function Overlays.buildToastHost(kernel)
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignToasts")
    H.elevateIdentity()

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignToasts"
    gui.DisplayOrder = 940
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Parent = uiRoot

    local holder = Instance.new("Frame")
    holder.Size = UDim2.fromOffset(300, 180)
    holder.AnchorPoint = Vector2.new(1, 1)
    holder.Position = UDim2.new(1, -14, 1, -14)
    holder.BackgroundTransparency = 1
    holder.Parent = gui

    local lay = Instance.new("UIListLayout")
    lay.FillDirection = Enum.FillDirection.Vertical
    lay.VerticalAlignment = Enum.VerticalAlignment.Bottom
    lay.Padding = UDim.new(0, 6)
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    lay.Parent = holder

    local MAX_TOASTS = 3
    local slots = table.create(MAX_TOASTS)
    for i = 1, MAX_TOASTS do
        local box = Instance.new("Frame")
        box.Size = UDim2.new(1, 0, 0, 50)
        box.BackgroundColor3 = TOKENS.BASE
        box.BorderSizePixel = 0
        box.Visible = false
        box.LayoutOrder = i
        box.Parent = holder
        H.corner(box, 7)
        local st = H.stroke(box, TOKENS.BORDER, 1)

        local tLbl = H.label(box, {
            size = UDim2.new(1, -16, 0, 18),
            pos = UDim2.fromOffset(10, 5),
            bold = true,
            textSize = 12,
            color = kernel:getAccentColor(),
            text = "",
        })
        local bLbl = H.label(box, {
            size = UDim2.new(1, -16, 0, 20),
            pos = UDim2.fromOffset(10, 24),
            textSize = 11,
            color = TOKENS.TEXT,
            text = "",
        })
        slots[i] = { frame = box, stroke = st, title = tLbl, body = bLbl, token = 0 }
    end

    local nextSlot = 1
    local ctrl = { screenGui = gui }
    function ctrl:push(title, body, duration, accent)
        H.elevateIdentity()
        local slot = slots[nextSlot]
        nextSlot = (nextSlot % MAX_TOASTS) + 1
        local tok = os.clock()
        slot.token = tok
        local col = H.resolveColor(accent or "accent", kernel:getAccentColor(), TOKENS.GOLD)
        slot.title.Text = tostring(title or "GENESIS")
        slot.title.TextColor3 = col
        slot.body.Text = tostring(body or "")
        slot.stroke.Color = col
        slot.frame.Visible = true
        task.delay(math.clamp(H.sanitizeNumber(duration, 3), 1, 10), function()
            if slot.token == tok then
                H.elevateIdentity()
                pcall(function()
                    slot.frame.Visible = false
                end)
            end
        end)
    end
    function ctrl:destroy()
        H.safeDestroy(gui)
    end
    return ctrl
end

-- --- Lazy Responsive Landscape Control Deck ---
local Deck = {}

function Deck.build(kernel, opts)
    opts = type(opts) == "table" and opts or {}
    local uiRoot = H.getUiRoot()
    H.destroyOldGui(uiRoot, "GenesisSovereignDeck")
    H.elevateIdentity()

    local vp = H.getViewportSize()
    local initW = math.clamp(math.floor(vp.X - 36), 440, 820)
    local initH = math.clamp(math.floor(vp.Y - 48), 300, 520)

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSovereignDeck"
    gui.DisplayOrder = 42
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.Enabled = true
    gui.Parent = uiRoot

    local win = Instance.new("Frame")
    win.Name = "DeckWindow"
    win.Size = UDim2.fromOffset(initW, initH)
    win.AnchorPoint = Vector2.new(0.5, 0.5)
    win.Position = UDim2.fromScale(0.5, 0.52)
    win.BackgroundColor3 = TOKENS.BASE
    win.BorderSizePixel = 0
    win.Active = true
    win.ClipsDescendants = true
    win.Parent = gui
    H.corner(win, 10)
    local winStroke = H.stroke(win, kernel:getAccentColor(), 1.5, 0.15)

    local sizeConstraint = Instance.new("UISizeConstraint")
    sizeConstraint.MinSize = Vector2.new(420, 280)
    sizeConstraint.MaxSize = Vector2.new(math.max(460, vp.X - 16), math.max(300, vp.Y - 16))
    sizeConstraint.Parent = win

    local HEADER_H = 44
    local FOOTER_H = TOKENS.MIN_TAP_H
    local RAIL_W = 128

    local header = Instance.new("Frame")
    header.Name = "DeckHeader"
    header.Size = UDim2.new(1, 0, 0, HEADER_H)
    header.BackgroundColor3 = TOKENS.SURFACE
    header.BorderSizePixel = 0
    header.Active = true
    header.Parent = win

    local headerLine = Instance.new("Frame")
    headerLine.Size = UDim2.new(1, 0, 0, 1)
    headerLine.Position = UDim2.new(0, 0, 1, -1)
    headerLine.BackgroundColor3 = TOKENS.BORDER
    headerLine.BorderSizePixel = 0
    headerLine.Parent = header

    local titleX = 12
    local logoAsset = H.resolveLogoAsset()
    if logoAsset then
        local logoImg = Instance.new("ImageLabel")
        logoImg.Name = "GenesisLogo"
        logoImg.Size = UDim2.fromOffset(24, 24)
        logoImg.Position = UDim2.new(0, 10, 0.5, 0)
        logoImg.AnchorPoint = Vector2.new(0, 0.5)
        logoImg.BackgroundTransparency = 1
        logoImg.Image = logoAsset
        logoImg.ScaleType = Enum.ScaleType.Fit
        logoImg.Parent = header
        titleX = 40
    end

    H.label(header, {
        name = "BrandTitle",
        size = UDim2.fromOffset(132, HEADER_H),
        pos = UDim2.fromOffset(titleX, 0),
        bold = true,
        textSize = 14,
        color = TOKENS.TEXT,
        text = tostring(opts.title or "GENESIS"),
    })

    local searchBox = Instance.new("TextBox")
    searchBox.Name = "GlobalSearch"
    searchBox.Size = UDim2.new(1, -(titleX + 240), 0, TOKENS.MIN_TAP_H)
    searchBox.Position = UDim2.new(0, titleX + 134, 0.5, 0)
    searchBox.AnchorPoint = Vector2.new(0, 0.5)
    searchBox.BackgroundColor3 = TOKENS.BASE
    searchBox.BorderSizePixel = 0
    searchBox.ClearTextOnFocus = false
    searchBox.FontFace = TOKENS.FONT_MED
    searchBox.TextSize = 11
    searchBox.TextColor3 = TOKENS.TEXT
    searchBox.PlaceholderColor3 = TOKENS.DIM
    searchBox.PlaceholderText = "Search controls & workspaces..."
    searchBox.TextXAlignment = Enum.TextXAlignment.Left
    searchBox.Text = ""
    searchBox.Parent = header
    H.corner(searchBox, 7)
    H.pad(searchBox, 8, 8, 0, 0)
    H.stroke(searchBox, TOKENS.BORDER, 1)

    local cmdBtn = H.button(header, {
        name = "HeaderCmdBtn",
        size = UDim2.fromOffset(48, TOKENS.MIN_TAP_H),
        pos = UDim2.new(1, -52, 0.5, 0),
        anchor = Vector2.new(1, 0.5),
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 11,
        color = kernel:getAccentColor(),
        text = "Cmd",
    })
    H.corner(cmdBtn, 6)
    local cmdStroke = H.stroke(cmdBtn, kernel:getAccentColor(), 1, 0.35)

    local closeBtn = H.button(header, {
        name = "HeaderCloseBtn",
        size = UDim2.fromOffset(TOKENS.MIN_TAP_H, TOKENS.MIN_TAP_H),
        pos = UDim2.new(1, -8, 0.5, 0),
        anchor = Vector2.new(1, 0.5),
        bg = TOKENS.ELEVATED,
        bold = true,
        textSize = 12,
        color = TOKENS.MUTED,
        text = "X",
    })
    H.corner(closeBtn, 6)
    H.stroke(closeBtn, TOKENS.BORDER, 1)

    local rail = Instance.new("ScrollingFrame")
    rail.Name = "WorkspaceRail"
    rail.Size = UDim2.new(0, RAIL_W, 1, -(HEADER_H + FOOTER_H))
    rail.Position = UDim2.fromOffset(0, HEADER_H)
    rail.BackgroundColor3 = TOKENS.SURFACE
    rail.BorderSizePixel = 0
    rail.CanvasSize = UDim2.new(0, 0, 0, 0)
    rail.AutomaticCanvasSize = Enum.AutomaticSize.Y
    rail.ScrollingDirection = Enum.ScrollingDirection.Y
    rail.ScrollBarThickness = 2
    rail.Parent = win
    H.pad(rail, 6, 6, 8, 8)

    local railLayout = Instance.new("UIListLayout")
    railLayout.FillDirection = Enum.FillDirection.Vertical
    railLayout.Padding = UDim.new(0, 6)
    railLayout.SortOrder = Enum.SortOrder.LayoutOrder
    railLayout.Parent = rail

    local railDivider = Instance.new("Frame")
    railDivider.Size = UDim2.new(0, 1, 1, -(HEADER_H + FOOTER_H))
    railDivider.Position = UDim2.fromOffset(RAIL_W, HEADER_H)
    railDivider.BackgroundColor3 = TOKENS.BORDER
    railDivider.BorderSizePixel = 0
    railDivider.Parent = win

    local viewport = Instance.new("ScrollingFrame")
    viewport.Name = "WorkspaceViewport"
    viewport.Size = UDim2.new(1, -(RAIL_W + 1), 1, -(HEADER_H + FOOTER_H))
    viewport.Position = UDim2.fromOffset(RAIL_W + 1, HEADER_H)
    viewport.BackgroundColor3 = TOKENS.BASE
    viewport.BorderSizePixel = 0
    viewport.CanvasSize = UDim2.new(0, 0, 0, 0)
    viewport.AutomaticCanvasSize = Enum.AutomaticSize.Y
    viewport.ScrollingDirection = Enum.ScrollingDirection.Y
    viewport.ScrollBarThickness = 4
    viewport.ScrollBarImageColor3 = kernel:getAccentColor()
    viewport.Parent = win
    H.pad(viewport, 10, 12, 10, 14)

    local footer = Instance.new("Frame")
    footer.Name = "DeckFooter"
    footer.Size = UDim2.new(1, 0, 0, FOOTER_H)
    footer.Position = UDim2.new(0, 0, 1, -FOOTER_H)
    footer.BackgroundColor3 = TOKENS.SURFACE
    footer.BorderSizePixel = 0
    footer.Parent = win

    local footerLine = Instance.new("Frame")
    footerLine.Size = UDim2.new(1, 0, 0, 1)
    footerLine.BackgroundColor3 = TOKENS.BORDER
    footerLine.BorderSizePixel = 0
    footerLine.Parent = footer

    H.label(footer, {
        name = "FooterText",
        size = UDim2.new(1, -44, 1, 0),
        pos = UDim2.fromOffset(12, 0),
        textSize = 11,
        color = TOKENS.MUTED,
        text = tostring(opts.footer or TOKENS.DEFAULT_FOOTER),
    })

    local resizeGrip = H.button(footer, {
        name = "ResizeGrip",
        size = UDim2.fromOffset(TOKENS.MIN_TAP_H, FOOTER_H),
        pos = UDim2.new(1, -TOKENS.MIN_TAP_H, 0, 0),
        bg = TOKENS.SURFACE,
        bgTrans = 1,
        bold = true,
        textSize = 11,
        color = TOKENS.DIM,
        text = "//",
    })

    local searchTrayLeft = math.min(titleX + 134, 150)
    local searchTray = Instance.new("Frame")
    searchTray.Name = "GlobalSearchResults"
    searchTray.Size = UDim2.new(1, -(searchTrayLeft + 12), 0, 0)
    searchTray.AutomaticSize = Enum.AutomaticSize.Y
    searchTray.Position = UDim2.fromOffset(searchTrayLeft, HEADER_H + 2)
    searchTray.BackgroundColor3 = TOKENS.SURFACE
    searchTray.BorderSizePixel = 0
    searchTray.Visible = false
    searchTray.ZIndex = 20
    searchTray.Parent = win
    local searchTrayConstraint = Instance.new("UISizeConstraint")
    searchTrayConstraint.MaxSize = Vector2.new(440, 420)
    searchTrayConstraint.Parent = searchTray
    H.corner(searchTray, 8)
    H.stroke(searchTray, kernel:getAccentColor(), 1, 0.25)
    H.pad(searchTray, 6, 6, 6, 6)

    local sTrayLay = Instance.new("UIListLayout")
    sTrayLay.FillDirection = Enum.FillDirection.Vertical
    sTrayLay.Padding = UDim.new(0, 4)
    sTrayLay.SortOrder = Enum.SortOrder.LayoutOrder
    sTrayLay.Parent = searchTray

    local MAX_SEARCH_ROWS = 8
    local searchSlots = table.create(MAX_SEARCH_ROWS)
    local searchItemsBound = table.create(MAX_SEARCH_ROWS)
    local conns = {}

    for i = 1, MAX_SEARCH_ROWS do
        local sBtn = H.button(searchTray, {
            name = "SearchRow_" .. tostring(i),
            size = UDim2.new(1, 0, 0, TOKENS.MIN_TAP_H),
            bg = TOKENS.ELEVATED,
            bold = false,
            textSize = 11,
            color = TOKENS.TEXT,
            alignX = Enum.TextXAlignment.Left,
            text = "",
            order = i,
            z = 21,
        })
        sBtn.Visible = false
        H.corner(sBtn, 6)
        H.pad(sBtn, 10, 10, 0, 0)
        searchSlots[i] = sBtn
        table.insert(conns, sBtn.MouseButton1Click:Connect(function()
            local item = searchItemsBound[i]
            searchBox.Text = ""
            searchTray.Visible = false
            if type(item) == "table" then
                if item.workspaceId then
                    kernel:selectWorkspace(item.workspaceId)
                end
                if type(item.callback) == "function" then
                    pcall(item.callback)
                end
            end
        end))
    end

    local function filterGlobalSearch(query)
        local q = string.lower(tostring(query or ""))
        if #q == 0 then
            searchTray.Visible = false
            return
        end
        local matched = 0
        for _, ws in ipairs(kernel._workspaces) do
            if string.find(string.lower(ws.title), q, 1, true) then
                matched = matched + 1
                if matched <= MAX_SEARCH_ROWS then
                    searchItemsBound[matched] = { workspaceId = ws.id }
                    searchSlots[matched].Text = "[Workspace] " .. ws.title
                    searchSlots[matched].Visible = true
                end
            end
        end
        for _, item in ipairs(kernel._searchItems) do
            if matched >= MAX_SEARCH_ROWS then
                break
            end
            if string.find(string.lower(item.label), q, 1, true) then
                matched = matched + 1
                searchItemsBound[matched] = item
                searchSlots[matched].Text = item.label
                searchSlots[matched].Visible = true
            end
        end
        for i = matched + 1, MAX_SEARCH_ROWS do
            searchItemsBound[i] = nil
            searchSlots[i].Visible = false
        end
        searchTray.Visible = (matched > 0)
    end

    table.insert(conns, searchBox:GetPropertyChangedSignal("Text"):Connect(function()
        filterGlobalSearch(searchBox.Text)
    end))
    table.insert(conns, cmdBtn.MouseButton1Click:Connect(function()
        kernel:openCommandPalette()
    end))
    table.insert(conns, closeBtn.MouseButton1Click:Connect(function()
        kernel:closeDeck()
    end))

    local dragInput = nil
    local dragStart = nil
    local winStart = nil
    local resizeInput = nil
    local resizeStart = nil
    local sizeStart = nil
    local resizePosStart = nil

    table.insert(conns, header.InputBegan:Connect(function(input)
        if dragInput ~= nil or resizeInput ~= nil then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
            dragStart = input.Position
            winStart = win.Position
        end
    end))
    table.insert(conns, resizeGrip.InputBegan:Connect(function(input)
        if resizeInput ~= nil or dragInput ~= nil then
            return
        end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            resizeInput = input
            resizeStart = input.Position
            sizeStart = win.AbsoluteSize
            resizePosStart = win.Position
        end
    end))
    table.insert(conns, UserInputService.InputChanged:Connect(function(input)
        if not gui.Enabled then
            dragInput = nil
            resizeInput = nil
            return
        end
        if dragInput ~= nil then
            local matchMouse = (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
            local matchTouch = (dragInput.UserInputType == Enum.UserInputType.Touch and input == dragInput)
            if matchMouse or matchTouch then
                local d = input.Position - dragStart
                win.Position = UDim2.new(winStart.X.Scale, winStart.X.Offset + d.X, winStart.Y.Scale, winStart.Y.Offset + d.Y)
            end
        elseif resizeInput ~= nil then
            local matchMouse = (resizeInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement)
            local matchTouch = (resizeInput.UserInputType == Enum.UserInputType.Touch and input == resizeInput)
            if matchMouse or matchTouch then
                local d = input.Position - resizeStart
                local curVp = H.getViewportSize()
                local nextW = math.clamp(math.floor(sizeStart.X + d.X), 420, math.max(460, curVp.X - 16))
                local nextH = math.clamp(math.floor(sizeStart.Y + d.Y), 280, math.max(300, curVp.Y - 16))
                local dx = nextW - sizeStart.X
                local dy = nextH - sizeStart.Y
                win.Size = UDim2.fromOffset(nextW, nextH)
                win.Position = UDim2.new(
                    resizePosStart.X.Scale,
                    resizePosStart.X.Offset + math.floor(dx * 0.5),
                    resizePosStart.Y.Scale,
                    resizePosStart.Y.Offset + math.floor(dy * 0.5)
                )
            end
        end
    end))
    table.insert(conns, UserInputService.InputEnded:Connect(function(input)
        if dragInput ~= nil and input == dragInput then
            dragInput = nil
        end
        if resizeInput ~= nil and input == resizeInput then
            resizeInput = nil
        end
    end))

    local cam = Workspace and Workspace.CurrentCamera
    if cam then
        table.insert(conns, cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
            local curVp = H.getViewportSize()
            sizeConstraint.MaxSize = Vector2.new(math.max(460, curVp.X - 16), math.max(300, curVp.Y - 16))
        end))
    end

    local navButtons = {}
    local deckCtrl = {
        screenGui = gui,
        viewport = viewport,
        navButtons = navButtons,
    }

    function deckCtrl:addNavButton(ws, orderIdx)
        if navButtons[ws.id] then
            return
        end
        H.elevateIdentity()
        local btn = H.button(rail, {
            name = "Nav_" .. tostring(ws.id),
            size = UDim2.new(1, 0, 0, 38),
            bg = TOKENS.BASE,
            bold = true,
            textSize = 11,
            color = TOKENS.MUTED,
            alignX = Enum.TextXAlignment.Left,
            text = ws.title,
            order = orderIdx,
        })
        H.corner(btn, 7)
        H.pad(btn, 12, 8, 0, 0)
        local st = H.stroke(btn, TOKENS.BORDER, 1, 0.5)

        local ind = Instance.new("Frame")
        ind.Name = "ActiveBar"
        ind.Size = UDim2.fromOffset(3, 20)
        ind.Position = UDim2.new(0, -10, 0.5, 0)
        ind.AnchorPoint = Vector2.new(0, 0.5)
        ind.BackgroundColor3 = kernel:getAccentColor()
        ind.BorderSizePixel = 0
        ind.Visible = false
        ind.Parent = btn
        H.corner(ind, 2)

        navButtons[ws.id] = { btn = btn, stroke = st, indicator = ind }
        table.insert(conns, btn.MouseButton1Click:Connect(function()
            kernel:selectWorkspace(ws.id)
        end))
    end

    function deckCtrl:paintNav(activeId)
        local acc = kernel:getAccentColor()
        for id, slot in pairs(navButtons) do
            local isAct = (id == activeId)
            slot.btn.BackgroundColor3 = isAct and TOKENS.ELEVATED or TOKENS.BASE
            slot.btn.TextColor3 = isAct and acc or TOKENS.MUTED
            slot.stroke.Color = isAct and acc or TOKENS.BORDER
            slot.stroke.Transparency = isAct and 0.25 or 0.65
            slot.indicator.BackgroundColor3 = acc
            slot.indicator.Visible = isAct
        end
    end

    local unsubAccent = kernel:onThemeAccentChanged(function(acc)
        winStroke.Color = acc
        cmdBtn.TextColor3 = acc
        cmdStroke.Color = acc
        viewport.ScrollBarImageColor3 = acc
        deckCtrl:paintNav(kernel._activeWorkspaceId)
    end)
    table.insert(conns, { Disconnect = unsubAccent })

    function deckCtrl:destroy()
        H.disconnectAll(conns)
        H.safeDestroy(gui)
    end

    for idx, ws in ipairs(kernel._workspaces) do
        deckCtrl:addNavButton(ws, idx)
    end

    return deckCtrl
end

-- --- Sovereign OS Kernel Public API ---
local SovereignOS = {
    TOKENS = TOKENS,
    ACCENT_PRESETS = ACCENT_PRESETS,
    elevateIdentity = H.elevateIdentity,
    getUiRoot = H.getUiRoot,
}

function SovereignOS.create(opts)
    opts = type(opts) == "table" and opts or {}
    H.elevateIdentity()

    local initAccent = H.resolveColor(opts.themeAccent or "Obsidian Gold", TOKENS.GOLD, TOKENS.GOLD)
    local kernel = {
        _opts = opts,
        _config = opts.config,
        _footer = tostring(opts.footer or TOKENS.DEFAULT_FOOTER),
        _title = tostring(opts.title or "GENESIS"),
        _toggleKey = opts.toggleKeybind or Enum.KeyCode.RightShift,
        _accent = initAccent,
        _accentListeners = {},
        _accentTargets = {},
        _visibilityWatchers = {},
        _controls = {},
        _workspaces = {},
        _workspaceById = {},
        _workspaceListeners = {},
        _activeWorkspaceId = nil,
        _commands = {},
        _searchItems = {},
        _callbacks = {
            onToggleAfk = opts.onToggleAfk,
            onTogglePause = opts.onTogglePause,
            onPanic = opts.onPanic,
            onWake = opts.onWake,
        },
        _deck = nil,
        _palette = nil,
        _confirm = nil,
        _toasts = nil,
        _panicHidden = false,
        _prePanicState = {},
        _globalConns = {},
        _destroyed = false,
    }

    local function buildControlProxy()
        return setmetatable({}, {
            __index = function(_, key)
                local c = kernel._controls[key]
                if not c then
                    return nil
                end
                return {
                    SetValue = function(_, val, silent)
                        kernel:setControlValue(key, val, silent ~= false)
                    end,
                    setValue = function(_, val, silent)
                        kernel:setControlValue(key, val, silent ~= false)
                    end,
                    GetValue = function()
                        return type(c.getValue) == "function" and c:getValue() or nil
                    end,
                }
            end,
        })
    end
    kernel.Toggles = buildControlProxy()
    kernel.Options = buildControlProxy()

    function kernel:registerControl(id, ctrl)
        if type(id) == "string" and #id > 0 and type(ctrl) == "table" then
            self._controls[id] = ctrl
        end
    end

    function kernel:setControlValue(id, val, silent)
        if type(id) ~= "string" or #id == 0 then
            return false
        end
        local ctrl = self._controls[id]
        if type(ctrl) == "table" and type(ctrl.setValue) == "function" then
            pcall(ctrl.setValue, ctrl, val, silent ~= false)
            return true
        end
        return false
    end

    function kernel:setToggleKeybind(keyCode)
        if keyCode ~= nil then
            self._toggleKey = keyCode
        end
    end

    function kernel:getChromeDiagnostics()
        return {
            titleFound = true,
            titleText = "GENESIS",
            titleTextFits = true,
            isFallback = false,
            footer = self._footer,
            instanceCount = self:getInstanceCount(),
            uiVisible = self:isDeckVisible(),
        }
    end

    function kernel:ensureIdentity()
        return H.elevateIdentity()
    end

    function kernel:getAccentColor()
        return self._accent
    end

    function kernel:getThemePresets()
        local names = {}
        for i, p in ipairs(ACCENT_PRESETS) do
            names[i] = p.name
        end
        return names
    end

    function kernel:onThemeAccentChanged(fn)
        if type(fn) ~= "function" then
            return function()
            end
        end
        table.insert(self._accentListeners, fn)
        return function()
            for i = #self._accentListeners, 1, -1 do
                if self._accentListeners[i] == fn then
                    table.remove(self._accentListeners, i)
                end
            end
        end
    end

    function kernel:setThemeAccent(presetOrColor)
        local nextCol = H.resolveColor(presetOrColor, TOKENS.GOLD, TOKENS.GOLD)
        if nextCol == self._accent then
            return nextCol
        end
        self._accent = nextCol
        H.elevateIdentity()
        for i = #self._accentTargets, 1, -1 do
            local t = self._accentTargets[i]
            if t and t.inst and t.inst.Parent then
                pcall(function()
                    t.inst[t.prop] = nextCol
                end)
            else
                table.remove(self._accentTargets, i)
            end
        end
        for _, fn in ipairs(self._accentListeners) do
            pcall(fn, nextCol)
        end
        return nextCol
    end

    function kernel:setQuickCallbacks(cbs)
        if type(cbs) ~= "table" then
            return
        end
        for k, v in pairs(cbs) do
            self._callbacks[k] = v
        end
    end

    function kernel:refreshVisibility()
        H.elevateIdentity()
        for i = #self._visibilityWatchers, 1, -1 do
            local entry = self._visibilityWatchers[i]
            if entry and entry.obj and entry.obj.Parent then
                local ok, vis = pcall(entry.fn)
                entry.obj.Visible = (ok and vis == true)
            else
                table.remove(self._visibilityWatchers, i)
            end
        end
    end

    function kernel:registerWorkspace(id, title, mountFn)
        if type(id) ~= "string" or #id == 0 or type(mountFn) ~= "function" then
            return false
        end
        if self._workspaceById[id] then
            self._workspaceById[id].title = tostring(title or id)
            self._workspaceById[id].mountFn = mountFn
            return true
        end
        local ws = {
            id = id,
            title = tostring(title or id),
            mountFn = mountFn,
            mounted = false,
            frame = nil,
            api = nil,
        }
        table.insert(self._workspaces, ws)
        self._workspaceById[id] = ws
        if self._deck then
            self._deck:addNavButton(ws, #self._workspaces)
        end
        return true
    end

    function kernel:onWorkspaceChanged(fn)
        if type(fn) ~= "function" then
            return function()
            end
        end
        table.insert(self._workspaceListeners, fn)
        return function()
            for i = #self._workspaceListeners, 1, -1 do
                if self._workspaceListeners[i] == fn then
                    table.remove(self._workspaceListeners, i)
                end
            end
        end
    end

    function kernel:selectWorkspace(id)
        local target = self._workspaceById[id]
        if not target then
            return false
        end
        if not self._deck then
            self._deck = Deck.build(self, self._opts)
        end
        H.elevateIdentity()
        if not target.mounted then
            local wsFrame = Instance.new("Frame")
            wsFrame.Name = "WS_" .. target.id
            wsFrame.Size = UDim2.new(1, 0, 0, 0)
            wsFrame.AutomaticSize = Enum.AutomaticSize.Y
            wsFrame.BackgroundTransparency = 1
            wsFrame.Visible = false
            wsFrame.Parent = self._deck.viewport

            local wsLayout = Instance.new("UIListLayout")
            wsLayout.FillDirection = Enum.FillDirection.Vertical
            wsLayout.Padding = UDim.new(0, 8)
            wsLayout.SortOrder = Enum.SortOrder.LayoutOrder
            wsLayout.Parent = wsFrame

            local wsApi = bindSectionApi(self, wsFrame, target.id)
            target.frame = wsFrame
            target.api = wsApi
            target.mounted = true
            local ok, err = pcall(target.mountFn, wsFrame, wsApi)
            if not ok then
                wsApi:addAlertBanner({ visible = true, title = "Workspace Mount Error", body = tostring(err) })
            end
        end
        for _, ws in ipairs(self._workspaces) do
            if ws.frame then
                ws.frame.Visible = (ws.id == target.id)
            end
        end
        local changed = (self._activeWorkspaceId ~= target.id)
        self._activeWorkspaceId = target.id
        self._deck.viewport.CanvasPosition = Vector2.new(0, 0)
        self._deck:paintNav(target.id)
        self:refreshVisibility()
        if changed then
            for _, fn in ipairs(self._workspaceListeners) do
                pcall(fn, target.id)
            end
        end
        return true
    end

    function kernel:_syncLauncherVisibility()
        if not self.launcher or type(self.launcher.setVisible) ~= "function" then
            return
        end
        local shouldShow = (not self._destroyed)
            and (not self._panicHidden)
            and (not self:isDeckVisible())
            and (not (self.miniHud and type(self.miniHud.isVisible) == "function" and self.miniHud:isVisible()))
            and (not (self.afk and type(self.afk.isVisible) == "function" and self.afk:isVisible()))
        self.launcher:setVisible(shouldShow)
    end

    function kernel:openDeck(workspaceId)
        if self._destroyed or self._panicHidden then
            return false
        end
        H.elevateIdentity()
        if not self._deck then
            self._deck = Deck.build(self, self._opts)
        end
        self._deck.screenGui.Enabled = true
        local targetId = workspaceId or self._activeWorkspaceId or (self._workspaces[1] and self._workspaces[1].id)
        if targetId then
            self:selectWorkspace(targetId)
        end
        self:_syncLauncherVisibility()
        return true
    end

    function kernel:closeDeck()
        if not self._deck then
            return false
        end
        H.elevateIdentity()
        self._deck.screenGui.Enabled = false
        self:_syncLauncherVisibility()
        return true
    end

    function kernel:toggleDeck()
        if self:isDeckVisible() then
            return self:closeDeck()
        end
        return self:openDeck()
    end

    function kernel:isDeckVisible()
        if self._panicHidden or not self._deck or not self._deck.screenGui or not self._deck.screenGui.Parent then
            return false
        end
        return self._deck.screenGui.Enabled == true
    end

    function kernel:getActiveWorkspaceId()
        return self._activeWorkspaceId
    end

    function kernel:registerCommands(list)
        self._commands = {}
        if type(list) == "table" then
            for _, cmd in ipairs(list) do
                if type(cmd) == "table" and type(cmd.run) == "function" then
                    table.insert(self._commands, cmd)
                end
            end
        end
        if self._palette then
            self._palette:refresh()
        end
    end

    function kernel:openCommandPalette()
        if self._destroyed or self._panicHidden then
            return false
        end
        if not self._palette then
            self._palette = Overlays.buildCommandPalette(self)
        end
        self._palette:open()
        return true
    end

    function kernel:closeCommandPalette()
        if self._palette then
            self._palette:close()
        end
    end

    function kernel:toggleCommandPalette(forceState)
        if self._destroyed or self._panicHidden then
            return false
        end
        if not self._palette then
            if forceState == false then
                return false
            end
            return self:openCommandPalette()
        end
        local want = (forceState ~= nil) and (forceState == true) or (not self._palette:isOpen())
        if want then
            self._palette:open()
        else
            self._palette:close()
        end
        return want
    end

    function kernel:confirmAction(title, body, onConfirm, onCancel)
        if self._destroyed or self._panicHidden then
            return false
        end
        if not self._confirm then
            self._confirm = Overlays.buildConfirmModal(self)
        end
        self._confirm:show(title, body, onConfirm, onCancel)
        return true
    end

    function kernel:registerSearchItem(label, workspaceId, callback)
        if type(label) ~= "string" or #label == 0 then
            return false
        end
        table.insert(self._searchItems, {
            label = label,
            workspaceId = workspaceId,
            callback = callback,
        })
        return true
    end

    function kernel:notify(title, text, duration, accent)
        if self._destroyed or self._panicHidden then
            return
        end
        if not self._toasts then
            self._toasts = Overlays.buildToastHost(self)
        end
        self._toasts:push(title, text, duration, accent)
    end

    function kernel:getInstanceCount()
        local total = 0
        if self.miniHud and self.miniHud.screenGui then
            total = total + H.countTree(self.miniHud.screenGui)
        end
        if self.afk and self.afk.screenGui then
            total = total + H.countTree(self.afk.screenGui)
        end
        if self.launcher and self.launcher.screenGui then
            total = total + H.countTree(self.launcher.screenGui)
        end
        if self._deck and self._deck.screenGui then
            total = total + H.countTree(self._deck.screenGui)
        end
        if self._palette and self._palette.screenGui then
            total = total + H.countTree(self._palette.screenGui)
        end
        if self._confirm and self._confirm.screenGui then
            total = total + H.countTree(self._confirm.screenGui)
        end
        if self._toasts and self._toasts.screenGui then
            total = total + H.countTree(self._toasts.screenGui)
        end
        return total
    end

    function kernel:setPanicHidden(hidden)
        local want = hidden == true
        if want == self._panicHidden then
            return
        end
        self._panicHidden = want
        H.elevateIdentity()
        local guis = {
            mini = self.miniHud and self.miniHud.screenGui or nil,
            afk = self.afk and self.afk.screenGui or nil,
            launcher = self.launcher and self.launcher.screenGui or nil,
            deck = self._deck and self._deck.screenGui or nil,
            palette = self._palette and self._palette.screenGui or nil,
            confirm = self._confirm and self._confirm.screenGui or nil,
            toasts = self._toasts and self._toasts.screenGui or nil,
        }
        if want then
            self._prePanicState = {}
            for k, g in pairs(guis) do
                if g and g.Parent then
                    self._prePanicState[k] = g.Enabled
                    g.Enabled = false
                end
            end
        else
            for k, g in pairs(guis) do
                if g and g.Parent and self._prePanicState[k] ~= nil then
                    g.Enabled = self._prePanicState[k] == true
                end
            end
            self._prePanicState = {}
        end
        self:_syncLauncherVisibility()
    end

    function kernel:destroy()
        if self._destroyed then
            return
        end
        self._destroyed = true
        H.disconnectAll(self._globalConns)
        for _, ws in ipairs(self._workspaces) do
            if ws.api and type(ws.api.destroy) == "function" then
                pcall(ws.api.destroy, ws.api)
            end
        end
        if self._deck then
            self._deck:destroy()
            self._deck = nil
        end
        if self._palette then
            self._palette:destroy()
            self._palette = nil
        end
        if self._confirm then
            self._confirm:destroy()
            self._confirm = nil
        end
        if self._toasts then
            self._toasts:destroy()
            self._toasts = nil
        end
        if self.miniHud then
            self.miniHud:destroy()
            self.miniHud = nil
        end
        if self.afk then
            self.afk:destroy()
            self.afk = nil
        end
        if self.launcher then
            self.launcher:destroy()
            self.launcher = nil
        end
        self._accentListeners = {}
        self._accentTargets = {}
        self._visibilityWatchers = {}
        self._controls = {}
        self._workspaceListeners = {}
        self._workspaces = {}
        self._workspaceById = {}
        self._commands = {}
        self._searchItems = {}
    end

    kernel.miniHud = MiniHud.build(kernel, opts)
    kernel.afk = AfkScreen.build(kernel, opts)
    kernel.launcher = Launcher.build(kernel, opts)

    local cmdKey = opts.commandKey or Enum.KeyCode.K
    table.insert(kernel._globalConns, UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if input.KeyCode == Enum.KeyCode.Escape then
            if kernel._confirm and kernel._confirm:isOpen() then
                kernel._confirm:close()
                return
            end
            if kernel._palette and kernel._palette:isOpen() then
                kernel._palette:close()
                return
            end
        end
        if gameProcessed or kernel._panicHidden then
            return
        end
        if input.KeyCode == cmdKey and UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then
            kernel:toggleCommandPalette()
        elseif input.KeyCode == kernel._toggleKey then
            kernel:toggleDeck()
        end
    end))

    kernel:_syncLauncherVisibility()

    return kernel
end

return SovereignOS
