-- ================= SERVICES & ENVIRONMENT =================
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer

local SPY_OUTPUT_FILE = "warnetopia_spy.json"
local DECOMPILE_OUTPUT_FILE = "warnetopia_decompile.json"
local AUTO_FLUSH_INTERVAL = 60
local MAX_DEPTH = 4
local MAX_TABLE_ENTRIES = 50
local MAX_STRING_LEN = 512
local MAX_SAMPLES_PER_REMOTE = 8
local MAX_CALLS_PER_SEC = 30
local MAX_TOTAL_LOGGED = 600

-- ================= UTILITIES =================
local function notify(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = title or "GENESIS SPY",
            Text = text or "",
            Duration = duration or 4,
        })
    end)
    print(string.format("[GENESIS SPY] %s: %s", tostring(title), tostring(text)))
end

local function safeFullName(inst)
    local ok, res = pcall(function()
        return inst:GetFullName()
    end)
    return ok and res or tostring(inst)
end

local function serializeValue(val, depth, visited)
    depth = depth or 0
    visited = visited or {}

    local t = typeof(val)
    if t == "nil" or t == "boolean" then
        return val
    elseif t == "number" then
        if val ~= val then
            return "NaN"
        elseif val == math.huge then
            return "Inf"
        elseif val == -math.huge then
            return "-Inf"
        end
        return val
    elseif t == "string" then
        if #val > MAX_STRING_LEN then
            return string.sub(val, 1, MAX_STRING_LEN) .. "...[truncated]"
        end
        return val
    elseif t == "Instance" then
        return {
            __type = "Instance",
            ClassName = val.ClassName,
            Name = val.Name,
            Path = safeFullName(val),
        }
    elseif t == "Vector3" then
        return { __type = "Vector3", x = val.X, y = val.Y, z = val.Z }
    elseif t == "Vector2" then
        return { __type = "Vector2", x = val.X, y = val.Y }
    elseif t == "CFrame" then
        local p = val.Position
        return { __type = "CFrame", x = p.X, y = p.Y, z = p.Z }
    elseif t == "Color3" then
        return { __type = "Color3", r = val.R, g = val.G, b = val.B }
    elseif t == "EnumItem" then
        return { __type = "EnumItem", Value = tostring(val) }
    elseif t == "UDim2" then
        return { __type = "UDim2", Value = tostring(val) }
    elseif t == "table" then
        if depth >= MAX_DEPTH then
            return "[MaxDepth]"
        end
        if visited[val] then
            return "[Cycle]"
        end
        visited[val] = true

        local out = {}
        local count = 0
        for k, v in pairs(val) do
            count = count + 1
            if count > MAX_TABLE_ENTRIES then
                out["__truncated"] = true
                break
            end
            local keyStr = tostring(k)
            out[keyStr] = serializeValue(v, depth + 1, visited)
        end

        visited[val] = nil
        return out
    else
        return string.format("[%s] %s", t, tostring(val))
    end
end

local function serializeArgs(...)
    local n = select("#", ...)
    local args = {}
    for i = 1, n do
        args[i] = serializeValue(select(i, ...), 0, {})
    end
    return args
end

local function saveJson(filename, tbl)
    if not writefile then
        return false
    end
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode(tbl)
    end)
    if not ok or not encoded then
        return false
    end
    local writeOk = pcall(function()
        writefile(filename, encoded)
    end)
    return writeOk
end

-- ================= REMOTE SPY STATE & FLUSH =================
local spyStopped = false
local totalSeen = 0
local totalLogged = 0
local remoteStats = {}
local rateWindowStart = os.clock()
local rateWindowCount = 0

local function buildSpySnapshot()
    return {
        placeId = game.PlaceId,
        gameId = game.GameId,
        capturedAt = os.time(),
        stopped = spyStopped,
        totalSeen = totalSeen,
        totalLogged = totalLogged,
        remotes = remoteStats,
    }
end

local function flushSpy()
    local ok = saveJson(SPY_OUTPUT_FILE, buildSpySnapshot())
    if ok then
        print(string.format("[GENESIS SPY] Flushed %s (seen=%d, logged=%d)", SPY_OUTPUT_FILE, totalSeen, totalLogged))
    end
    return ok
end

-- ================= NAMECALL HOOK =================
if hookmetamethod and newcclosure and getnamecallmethod then
    local oldNamecall
    oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
        if spyStopped then
            return oldNamecall(self, ...)
        end

        local method = getnamecallmethod()
        if method ~= "FireServer" and method ~= "InvokeServer" then
            return oldNamecall(self, ...)
        end

        if typeof(self) ~= "Instance" then
            return oldNamecall(self, ...)
        end

        local isRemoteEvent = (method == "FireServer" and self:IsA("RemoteEvent"))
        local isRemoteFunc = (method == "InvokeServer" and self:IsA("RemoteFunction"))
        if not isRemoteEvent and not isRemoteFunc then
            return oldNamecall(self, ...)
        end

        totalSeen = totalSeen + 1

        local path = safeFullName(self)
        local key = path .. "|" .. method
        local entry = remoteStats[key]
        if not entry then
            entry = {
                name = self.Name,
                className = self.ClassName,
                method = method,
                path = path,
                count = 0,
                samples = {},
            }
            remoteStats[key] = entry
        end
        entry.count = entry.count + 1

        local now = os.clock()
        if now - rateWindowStart >= 1 then
            rateWindowStart = now
            rateWindowCount = 0
        end

        if totalLogged < MAX_TOTAL_LOGGED and #entry.samples < MAX_SAMPLES_PER_REMOTE and rateWindowCount < MAX_CALLS_PER_SEC then
            rateWindowCount = rateWindowCount + 1
            totalLogged = totalLogged + 1
            local isExec = false
            if checkcaller then
                isExec = checkcaller()
            end
            table.insert(entry.samples, {
                t = math.floor(now * 1000) / 1000,
                isExecutor = isExec,
                args = serializeArgs(...),
            })
        end

        return oldNamecall(self, ...)
    end))
    notify("GENESIS SPY", "Namecall hook active", 3)
else
    notify("GENESIS SPY", "hookmetamethod unavailable in executor", 5)
end

-- ================= CONTROL UI =================
local function createControlUi()
    local parentGui = CoreGui
    if gethui then
        local ok, hui = pcall(gethui)
        if ok and hui then
            parentGui = hui
        end
    end

    local existing = parentGui:FindFirstChild("GenesisSpyGui")
    if existing then
        existing:Destroy()
    end

    local gui = Instance.new("ScreenGui")
    gui.Name = "GenesisSpyGui"
    gui.ResetOnSpawn = false
    gui.Parent = parentGui

    local frame = Instance.new("Frame")
    frame.Name = "Panel"
    frame.Size = UDim2.new(0, 220, 0, 96)
    frame.Position = UDim2.new(1, -236, 0, 16)
    frame.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -16, 0, 24)
    title.Position = UDim2.new(0, 8, 0, 6)
    title.BackgroundTransparency = 1
    title.Text = "GENESIS SPY: ACTIVE"
    title.TextColor3 = Color3.fromRGB(235, 240, 250)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 12
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = frame

    local statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.new(1, -16, 0, 20)
    statusLabel.Position = UDim2.new(0, 8, 0, 30)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "Seen: 0 | Logged: 0"
    statusLabel.TextColor3 = Color3.fromRGB(165, 175, 195)
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.TextSize = 11
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left
    statusLabel.Parent = frame

    local flushBtn = Instance.new("TextButton")
    flushBtn.Size = UDim2.new(0.46, 0, 0, 28)
    flushBtn.Position = UDim2.new(0, 8, 1, -36)
    flushBtn.BackgroundColor3 = Color3.fromRGB(48, 92, 168)
    flushBtn.Text = "Flush"
    flushBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    flushBtn.Font = Enum.Font.GothamBold
    flushBtn.TextSize = 11
    flushBtn.Parent = frame

    local flushCorner = Instance.new("UICorner")
    flushCorner.CornerRadius = UDim.new(0, 6)
    flushCorner.Parent = flushBtn

    local stopBtn = Instance.new("TextButton")
    stopBtn.Size = UDim2.new(0.46, 0, 0, 28)
    stopBtn.Position = UDim2.new(0.54, -8, 1, -36)
    stopBtn.BackgroundColor3 = Color3.fromRGB(172, 52, 52)
    stopBtn.Text = "Stop & Flush"
    stopBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
    stopBtn.Font = Enum.Font.GothamBold
    stopBtn.TextSize = 11
    stopBtn.Parent = frame

    local stopCorner = Instance.new("UICorner")
    stopCorner.CornerRadius = UDim.new(0, 6)
    stopCorner.Parent = stopBtn

    flushBtn.MouseButton1Click:Connect(function()
        flushSpy()
        notify("GENESIS SPY", "Flushed " .. SPY_OUTPUT_FILE, 2)
    end)

    stopBtn.MouseButton1Click:Connect(function()
        spyStopped = true
        flushSpy()
        title.Text = "GENESIS SPY: STOPPED"
        notify("GENESIS SPY", "Stopped and flushed " .. SPY_OUTPUT_FILE, 4)
    end)

    task.spawn(function()
        while not spyStopped and gui.Parent do
            statusLabel.Text = string.format("Seen: %d | Logged: %d", totalSeen, totalLogged)
            task.wait(1)
        end
        if gui.Parent then
            statusLabel.Text = string.format("Seen: %d | Logged: %d", totalSeen, totalLogged)
        end
    end)
end

pcall(createControlUi)

-- ================= AUTO FLUSH LOOP =================
task.spawn(function()
    while not spyStopped do
        task.wait(AUTO_FLUSH_INTERVAL)
        if not spyStopped then
            flushSpy()
        end
    end
end)

-- ================= CLIENT DECOMPILER PASS =================
task.spawn(function()
    if not decompile then
        notify("GENESIS DECOMPILE", "decompile() unavailable in executor", 5)
        saveJson(DECOMPILE_OUTPUT_FILE, {
            placeId = game.PlaceId,
            error = "decompile() unavailable",
            scripts = {},
        })
        return
    end

    local roots = { ReplicatedStorage }
    if LocalPlayer then
        local playerScripts = LocalPlayer:FindFirstChild("PlayerScripts")
        if playerScripts then
            table.insert(roots, playerScripts)
        end
    end

    local results = {}
    local scanned = 0
    local succeeded = 0

    for _, root in ipairs(roots) do
        local descendants = root:GetDescendants()
        for _, inst in ipairs(descendants) do
            if inst:IsA("ModuleScript") or inst:IsA("LocalScript") then
                scanned = scanned + 1
                local ok, src = pcall(decompile, inst)
                table.insert(results, {
                    name = inst.Name,
                    className = inst.ClassName,
                    path = safeFullName(inst),
                    ok = ok and type(src) == "string",
                    source = (ok and type(src) == "string") and src or tostring(src),
                })
                if ok and type(src) == "string" then
                    succeeded = succeeded + 1
                end
                if scanned % 10 == 0 then
                    task.wait()
                end
            end
        end
    end

    local saved = saveJson(DECOMPILE_OUTPUT_FILE, {
        placeId = game.PlaceId,
        gameId = game.GameId,
        scanned = scanned,
        succeeded = succeeded,
        scripts = results,
    })

    if saved then
        notify("GENESIS DECOMPILE", string.format("Saved %d/%d scripts to %s", succeeded, scanned, DECOMPILE_OUTPUT_FILE), 5)
    else
        notify("GENESIS DECOMPILE", "Failed to save " .. DECOMPILE_OUTPUT_FILE, 5)
    end
end)
