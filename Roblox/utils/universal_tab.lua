-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local GuiService = game:GetService("GuiService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local LogService = game:GetService("LogService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local Stats = game:GetService("Stats")
local TeleportService = game:GetService("TeleportService")
local UserInputService = game:GetService("UserInputService")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)
local VirtualUser = game:GetService("VirtualUser")
local Workspace = game:GetService("Workspace")

-- ================= CONSTANTS =================
local HUB_DIR = "GenesisHub"
local FPS_CAP_MAP = {
    ["Unlimited"] = 0,
    ["15"] = 15,
    ["30"] = 30,
    ["60"] = 60,
    ["120"] = 120,
    ["144"] = 144,
    ["240"] = 240,
}

-- ================= MODULE =================
local UniversalTab = {}
local LocalPlayer = Players.LocalPlayer
local liveNoclipActive = false

function UniversalTab.isNoclipActive()
    return liveNoclipActive == true
end

local function enableRichText(label)
    if type(label) == "table" and label.TextLabel and typeof(label.TextLabel) == "Instance" then
        pcall(function()
            label.TextLabel.RichText = true
        end)
    end
    return label
end

local function maskLocalName(str)
    if type(str) ~= "string" or not LocalPlayer then
        return str
    end
    local out = str
    if LocalPlayer.Name and #LocalPlayer.Name > 0 then
        local pat = (string.gsub(LocalPlayer.Name, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
        out = string.gsub(out, pat, function()
            return "Player"
        end)
    end
    if LocalPlayer.DisplayName and #LocalPlayer.DisplayName > 0 and LocalPlayer.DisplayName ~= LocalPlayer.Name then
        local pat = (string.gsub(LocalPlayer.DisplayName, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
        out = string.gsub(out, pat, function()
            return "Player"
        end)
    end
    return out
end

-- ================= ANTI-AFK & REJOIN DIAGNOSTICS =================
local function appendRejoinHistory(entry)
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        local diagDir = HUB_DIR .. "/diagnostics"
        local histFile = diagDir .. "/rejoin_history.json"
        if type(makefolder) == "function" then
            if type(isfolder) ~= "function" or not isfolder(HUB_DIR) then
                makefolder(HUB_DIR)
            end
            if type(isfolder) ~= "function" or not isfolder(diagDir) then
                makefolder(diagDir)
            end
        end
        local list = {}
        if type(isfile) == "function" and type(readfile) == "function" then
            local okEx, exists = pcall(isfile, histFile)
            if okEx and exists then
                local okRd, raw = pcall(readfile, histFile)
                if okRd and type(raw) == "string" and #raw > 0 then
                    local okDec, decoded = pcall(function()
                        return HttpService:JSONDecode(raw)
                    end)
                    if okDec and type(decoded) == "table" then
                        list = decoded
                    end
                end
            end
        end
        local record = type(entry) == "table" and entry or {}
        record.timestamp = record.timestamp or os.time()
        record.placeId = record.placeId or game.PlaceId
        record.jobId = record.jobId or game.JobId
        record.players = record.players or #Players:GetPlayers()
        table.insert(list, record)
        while #list > 20 do
            table.remove(list, 1)
        end
        writefile(histFile, HttpService:JSONEncode(list))
    end)
end

local function extractErrorPromptReason(prompt)
    local titleText = nil
    local msgText = nil
    pcall(function()
        for _, desc in ipairs(prompt:GetDescendants()) do
            if desc:IsA("TextLabel") and type(desc.Text) == "string" and #desc.Text > 0 then
                local n = desc.Name:lower()
                if n:find("errormessage") or n:find("message") then
                    msgText = desc.Text
                elseif n:find("title") and not titleText then
                    titleText = desc.Text
                end
            end
        end
    end)
    if titleText and msgText then
        return string.sub(titleText .. " - " .. msgText, 1, 220)
    elseif msgText then
        return string.sub(msgText, 1, 220)
    elseif titleText then
        return string.sub(titleText, 1, 220)
    end
    return prompt.Name
end

local function isIntentionalTeleportWindow()
    return (os.clock() - (tonumber(_G.GenesisIntentionalTeleportAt) or 0)) < 25
end

local function performAntiAfkPulse(nudgeCamera, skipTimerResetPulse)
    pcall(function()
        VirtualUser:CaptureController()
        local cam = Workspace.CurrentCamera
        local cf = cam and cam.CFrame or CFrame.new()
        VirtualUser:Button2Down(Vector2.new(0, 0), cf)
        task.wait(0.12)
        VirtualUser:Button2Up(Vector2.new(0, 0), cf)
        if nudgeCamera and cam then
            local origCf = cam.CFrame
            cam.CFrame = origCf * CFrame.Angles(0, 0.0001, 0)
            cam.CFrame = origCf
        end
    end)
    if skipTimerResetPulse == true then
        return
    end
    if VirtualInputManager then
        pcall(function()
            VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.F15, false, game)
            task.wait(0.05)
            VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.F15, false, game)
        end)
    end
    if type(getconnections) == "function" then
        pcall(function()
            for _, conn in ipairs(getconnections(UserInputService.InputBegan)) do
                local fn = conn and conn.Function
                if type(fn) == "function" and type(debug) == "table" and type(debug.info) == "function" then
                    local okName, fnName = pcall(debug.info, fn, "n")
                    if okName and fnName == "resetTimer" then
                        pcall(fn)
                    end
                end
            end
        end)
    end
end

local function disableCoreIdledConnections(keepConn)
    if type(getconnections) ~= "function" or not LocalPlayer then
        return
    end
    pcall(function()
        for _, conn in ipairs(getconnections(LocalPlayer.Idled)) do
            if conn ~= keepConn and type(conn.Disable) == "function" then
                pcall(function()
                    conn:Disable()
                end)
            end
        end
    end)
end

local function getUiContainer()
    if type(gethui) == "function" then
        local ok, hui = pcall(gethui)
        if ok and hui then
            return hui
        end
    end
    return CoreGui
end

local function copyText(str)
    local fn = setclipboard or toclipboard or (syn and syn.write_clipboard)
    if type(fn) == "function" then
        local ok = pcall(fn, tostring(str))
        return ok
    end
    return false
end

local function ensureHubDir()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR)
    end
end

local function getWaypointsPath()
    return HUB_DIR .. "/waypoints_" .. tostring(game.PlaceId) .. ".json"
end

local function loadWaypoints()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return {}
    end
    local path = getWaypointsPath()
    local okExists, exists = pcall(isfile, path)
    if not okExists or not exists then
        return {}
    end
    local okRead, raw = pcall(readfile, path)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return {}
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        return {}
    end
    return decoded
end

local function saveWaypoints(tbl)
    if type(writefile) ~= "function" then
        return false
    end
    ensureHubDir()
    local okEnc, encoded = pcall(function()
        return HttpService:JSONEncode(tbl)
    end)
    if not okEnc or type(encoded) ~= "string" then
        return false
    end
    return pcall(writefile, getWaypointsPath(), encoded)
end

local function getWaypointNames(tbl)
    local names = {}
    for name in pairs(tbl) do
        table.insert(names, name)
    end
    table.sort(names)
    return names
end

local function getOtherPlayerNames()
    local names = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            table.insert(names, plr.Name)
        end
    end
    table.sort(names)
    return names
end

local function newWeakKeyTable()
    return setmetatable({}, { __mode = "k" })
end

-- ================= V33 PRO PACK ENGINES =================
local function getServerPingMs()
    local ok, val = pcall(function()
        return Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
    end)
    if ok and type(val) == "number" then
        return math.floor(val + 0.5)
    end
    return 0
end

local function buildJoinScript(placeId, jobId)
    return string.format(
        'game:GetService("TeleportService"):TeleportToPlaceInstance(%d, "%s", game.Players.LocalPlayer)',
        tonumber(placeId) or 0,
        tostring(jobId or "")
    )
end

local function createHidePlayersEngine(state)
    local hiddenParts = newWeakKeyTable()
    local disabledFx = newWeakKeyTable()
    local charConns = {}

    local function hideDescendant(inst)
        if not inst or not inst.Parent then
            return
        end
        if inst:IsA("BasePart") then
            pcall(function()
                if hiddenParts[inst] == nil then
                    hiddenParts[inst] = {
                        canCollide = inst.CanCollide,
                        castShadow = inst.CastShadow,
                    }
                end
                inst.LocalTransparencyModifier = 1
                inst.CastShadow = false
                inst.CanCollide = false
            end)
        elseif inst:IsA("BillboardGui")
            or inst:IsA("SurfaceGui")
            or inst:IsA("ParticleEmitter")
            or inst:IsA("Highlight")
        then
            pcall(function()
                if disabledFx[inst] == nil then
                    disabledFx[inst] = inst.Enabled
                end
                inst.Enabled = false
            end)
        end
    end

    local descConns = {}

    local function disconnectDesc(plr)
        local dc = descConns[plr]
        if dc then
            pcall(function()
                dc:Disconnect()
            end)
            descConns[plr] = nil
        end
    end

    local function disconnectPlayer(plr)
        disconnectDesc(plr)
        local list = charConns[plr]
        if type(list) == "table" then
            for _, c in ipairs(list) do
                pcall(function()
                    c:Disconnect()
                end)
            end
        end
        charConns[plr] = nil
    end

    local function bindCharacter(plr, char)
        if not state.hidePlayers or not char or plr == LocalPlayer then
            return
        end
        disconnectDesc(plr)
        for _, desc in ipairs(char:GetDescendants()) do
            hideDescendant(desc)
        end
        descConns[plr] = char.DescendantAdded:Connect(function(desc)
            if state.hidePlayers then
                hideDescendant(desc)
            end
        end)
    end

    local function bindPlayer(plr)
        if not plr or plr == LocalPlayer then
            return
        end
        disconnectPlayer(plr)
        charConns[plr] = {}
        if plr.Character then
            bindCharacter(plr, plr.Character)
        end
        table.insert(charConns[plr], plr.CharacterAdded:Connect(function(newChar)
            if state.hidePlayers then
                task.defer(bindCharacter, plr, newChar)
            end
        end))
    end

    local function restoreAll()
        for plr in pairs(charConns) do
            disconnectPlayer(plr)
        end
        for part, orig in pairs(hiddenParts) do
            if part and part.Parent then
                pcall(function()
                    part.LocalTransparencyModifier = 0
                    if type(orig) == "table" then
                        part.CanCollide = orig.canCollide
                        part.CastShadow = orig.castShadow
                    end
                end)
            end
            hiddenParts[part] = nil
        end
        for fx, origEnabled in pairs(disabledFx) do
            if fx and fx.Parent then
                pcall(function()
                    fx.Enabled = origEnabled
                end)
            end
            disabledFx[fx] = nil
        end
    end

    return {
        apply = function(enabled)
            state.hidePlayers = enabled == true
            if state.hidePlayers then
                for _, plr in ipairs(Players:GetPlayers()) do
                    bindPlayer(plr)
                end
            else
                restoreAll()
            end
        end,
        onPlayerAdded = function(plr)
            if state.hidePlayers then
                bindPlayer(plr)
            end
        end,
        onPlayerRemoving = function(plr)
            disconnectPlayer(plr)
        end,
        destroy = function()
            state.hidePlayers = false
            restoreAll()
        end,
    }
end

local function createPlayerEspEngine(state)
    local entries = {}
    local loopGen = 0

    local function clearOne(plr)
        local entry = entries[plr]
        if not entry then
            return
        end
        pcall(function()
            if entry.highlight then
                entry.highlight:Destroy()
            end
        end)
        pcall(function()
            if entry.billboard then
                entry.billboard:Destroy()
            end
        end)
        entries[plr] = nil
    end

    local function clearAll()
        for plr in pairs(entries) do
            clearOne(plr)
        end
    end

    local function updateOne(plr, myPos)
        if not plr or plr == LocalPlayer then
            return
        end
        local char = plr.Character
        local head = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
        if not char or not head then
            clearOne(plr)
            return
        end

        local entry = entries[plr]
        if not entry or entry.char ~= char or not entry.highlight or not entry.highlight.Parent or not entry.billboard or not entry.billboard.Parent then
            clearOne(plr)
            local hl = Instance.new("Highlight")
            hl.Name = "GenesisPlayerEsp"
            hl.Adornee = char
            hl.FillColor = Color3.fromHex("E5A00D")
            hl.FillTransparency = 0.78
            hl.OutlineColor = Color3.new(1, 1, 1)
            hl.OutlineTransparency = 0.15
            hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            hl.Parent = getUiContainer()

            local bb = Instance.new("BillboardGui")
            bb.Name = "GenesisPlayerEspTag"
            bb.Adornee = head
            bb.Size = UDim2.fromOffset(140, 22)
            bb.StudsOffset = Vector3.new(0, 2.6, 0)
            bb.AlwaysOnTop = true
            bb.Parent = getUiContainer()

            local lbl = Instance.new("TextLabel")
            lbl.Size = UDim2.fromScale(1, 1)
            lbl.BackgroundTransparency = 1
            lbl.Font = Enum.Font.GothamBold
            lbl.TextSize = 12
            lbl.TextColor3 = Color3.fromHex("F3F3F5")
            lbl.TextStrokeTransparency = 0.35
            lbl.Parent = bb

            entry = {
                char = char,
                highlight = hl,
                billboard = bb,
                label = lbl,
            }
            entries[plr] = entry
        end

        local dist = myPos and math.floor((head.Position - myPos).Magnitude + 0.5) or 0
        local displayName = state.streamerMode and "Player" or (plr.DisplayName or plr.Name)
        pcall(function()
            entry.label.Text = string.format("%s [%dm]", tostring(displayName), dist)
        end)
    end

    local function stepAll()
        local myChar = LocalPlayer and LocalPlayer.Character
        local myRoot = myChar and myChar:FindFirstChild("HumanoidRootPart")
        local myPos = myRoot and myRoot.Position or nil
        local activeSet = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                activeSet[plr] = true
                updateOne(plr, myPos)
            end
        end
        for plr in pairs(entries) do
            if not activeSet[plr] then
                clearOne(plr)
            end
        end
    end

    return {
        setEnabled = function(enabled)
            state.playerEsp = enabled == true
            loopGen = loopGen + 1
            local myGen = loopGen
            if not state.playerEsp then
                clearAll()
                return
            end
            task.spawn(function()
                while state.running and state.playerEsp and loopGen == myGen do
                    pcall(stepAll)
                    task.wait(0.5)
                end
                if not state.playerEsp then
                    clearAll()
                end
            end)
        end,
        onPlayerRemoving = function(plr)
            clearOne(plr)
        end,
        destroy = function()
            state.playerEsp = false
            loopGen = loopGen + 1
            clearAll()
        end,
    }
end

local function createPromptReachEngine(state)
    local savedDist = newWeakKeyTable()

    local function applyOne(prompt)
        if not state.promptReach or not prompt or not prompt:IsA("ProximityPrompt") then
            return
        end
        pcall(function()
            if savedDist[prompt] == nil then
                savedDist[prompt] = prompt.MaxActivationDistance
            end
            local base = savedDist[prompt] or 10
            local mult = math.clamp(tonumber(state.promptReachMult) or 2.0, 1.0, 4.0)
            prompt.MaxActivationDistance = base * mult
        end)
    end

    local function sweepWorkspace()
        task.spawn(function()
            local descendants = Workspace:GetDescendants()
            for i = 1, #descendants do
                if not state.running or not state.promptReach then
                    return
                end
                local inst = descendants[i]
                if inst and inst:IsA("ProximityPrompt") then
                    applyOne(inst)
                end
                if (i % 500) == 0 then
                    task.wait()
                end
            end
        end)
    end

    local function restoreAll()
        for prompt, origDist in pairs(savedDist) do
            if prompt and prompt.Parent then
                pcall(function()
                    prompt.MaxActivationDistance = origDist
                end)
            end
            savedDist[prompt] = nil
        end
    end

    return {
        applyToPrompt = applyOne,
        setEnabled = function(enabled)
            state.promptReach = enabled == true
            if state.promptReach then
                sweepWorkspace()
            else
                restoreAll()
            end
        end,
        setMult = function(mult)
            state.promptReachMult = math.clamp(tonumber(mult) or 2.0, 1.0, 4.0)
            if state.promptReach then
                for prompt, origDist in pairs(savedDist) do
                    if prompt and prompt.Parent then
                        pcall(function()
                            prompt.MaxActivationDistance = (origDist or 10) * state.promptReachMult
                        end)
                    end
                end
            end
        end,
        destroy = function()
            state.promptReach = false
            restoreAll()
        end,
    }
end

-- ================= V3 PRO UPGRADE HELPERS =================
local CHAT_ALERT_KEYWORDS = {
    "mod", "admin", "ban", "banned", "report", "reported", "exploit", "exploiter", "hacker", "cheater", "record", "recording",
}

local function getMemoryUsageMb()
    local ok, mb = pcall(function()
        return Stats:GetTotalMemoryUsageMb()
    end)
    if ok and type(mb) == "number" then
        return mb
    end
    return 0
end

local function exportConsoleLogs(hub)
    if type(writefile) ~= "function" then
        hub:notify("Logs", "writefile unavailable", 3, "alert-triangle")
        return false
    end
    ensureHubDir()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR .. "/logs")
    end
    local okHist, history = pcall(function()
        return LogService:GetLogHistory()
    end)
    if not okHist or type(history) ~= "table" then
        hub:notify("Logs", "LogService history unavailable", 3, "alert-triangle")
        return false
    end
    local lines = {}
    for _, entry in ipairs(history) do
        local msg = tostring(entry.message or "")
        local msgType = tostring(entry.messageType or "Info")
        local ts = tonumber(entry.timestamp) or 0
        table.insert(lines, string.format("[%.1f][%s] %s", ts, msgType, msg))
    end
    local outPath = string.format("%s/logs/console_%d.txt", HUB_DIR, game.PlaceId)
    local okWrite = pcall(writefile, outPath, table.concat(lines, "\n"))
    hub:notify(
        "Console Logs",
        okWrite and string.format("Exported %d lines to %s", #lines, outPath) or "Failed to write console log",
        4,
        okWrite and "check" or "alert-triangle"
    )
    return okWrite
end

local function attachPerfExtras(hub, perfTab, state, applyFpsCap, compactMode)
    if not perfTab then
        return { destroy = function() end }
    end
    local gcGen = 0

    local function setNumericFps(val)
        local n = math.floor(tonumber(val) or 60)
        state.fpsCap = (n <= 0) and "Unlimited" or tostring(n)
        if type(setfpscap) == "function" then
            pcall(setfpscap, n <= 0 and 0 or n)
        else
            applyFpsCap()
        end
    end

    perfTab:AddSlider("u_fps_cap_slider", {
        Text = "FPS Cap Slider",
        Default = 60,
        Min = 10,
        Max = 240,
        Rounding = 0,
        Suffix = " fps",
        Callback = function(val)
            setNumericFps(val)
        end,
    })

    hub:addPairedButtons(perfTab, {
        Text = "15 FPS (AFK)",
        Func = function()
            setNumericFps(15)
            local sld = hub.Options and hub.Options.u_fps_cap_slider
            if sld and type(sld.SetValue) == "function" then
                pcall(sld.SetValue, sld, 15)
            end
            hub:notify("FPS Cap", "Capped to 15 FPS (AFK)", 2, "gauge")
        end,
    }, {
        Text = "60 FPS",
        Func = function()
            setNumericFps(60)
            local sld = hub.Options and hub.Options.u_fps_cap_slider
            if sld and type(sld.SetValue) == "function" then
                pcall(sld.SetValue, sld, 60)
            end
            hub:notify("FPS Cap", "Capped to 60 FPS", 2, "gauge")
        end,
    })

    perfTab:AddButton({
        Text = "Max / Uncap FPS",
        Func = function()
            setNumericFps(0)
            hub:notify("FPS Cap", "Uncapped FPS (Max)", 2, "gauge")
        end,
    })

    if not compactMode then
        perfTab:AddToggle("u_gc_cleaner", {
            Text = "GC Auto-Cleaner (45s)",
            Default = false,
            Tooltip = "Run gentle collectgarbage step every 45s for 24/7 AFK stability",
            Callback = function(val)
                state.gcCleaner = val == true
                gcGen = gcGen + 1
                local myGen = gcGen
                if not state.gcCleaner then
                    return
                end
                task.spawn(function()
                    while state.running and state.gcCleaner and gcGen == myGen do
                        task.wait(45)
                        if state.running and state.gcCleaner and gcGen == myGen then
                            local orig = _G.GenesisOriginalGfx
                            if type(orig) == "table" then
                                for _, key in ipairs({ "parts", "decals", "effects", "postEffects", "atmospheres" }) do
                                    local tbl = orig[key]
                                    if type(tbl) == "table" then
                                        for inst in pairs(tbl) do
                                            if not inst or not inst.Parent then
                                                tbl[inst] = nil
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end)
            end,
        })
    end

    return {
        destroy = function()
            state.gcCleaner = false
            gcGen = gcGen + 1
        end,
    }
end

local function attachAntiSit(safetyTab, state)
    if not safetyTab then
        return { destroy = function() end }
    end
    local charConn = nil
    local seatConn = nil

    local function clearSeatConn()
        if seatConn then
            pcall(function()
                seatConn:Disconnect()
            end)
            seatConn = nil
        end
    end

    local function applyToHum(hum, enabled)
        if not hum then
            return
        end
        pcall(function()
            hum:SetStateEnabled(Enum.HumanoidStateType.Seated, not enabled)
            if enabled and hum.Sit then
                hum.Sit = false
            end
        end)
    end

    local function bindChar(char)
        clearSeatConn()
        if not char or not state.antiSit then
            return
        end
        local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
        if not hum or not state.antiSit then
            return
        end
        applyToHum(hum, true)
        seatConn = hum.Seated:Connect(function(active)
            if state.antiSit and active then
                pcall(function()
                    hum.Sit = false
                end)
            end
        end)
    end

    local function setEnabled(enabled)
        state.antiSit = enabled == true
        clearSeatConn()
        if charConn then
            pcall(function()
                charConn:Disconnect()
            end)
            charConn = nil
        end
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if state.antiSit then
            if char then
                task.spawn(bindChar, char)
            end
            if LocalPlayer then
                charConn = LocalPlayer.CharacterAdded:Connect(function(newChar)
                    if state.antiSit then
                        task.spawn(bindChar, newChar)
                    end
                end)
            end
        else
            applyToHum(hum, false)
        end
    end

    safetyTab:AddToggle("u_antisit", {
        Text = "Anti-Sit",
        Default = false,
        Tooltip = "Prevent seats from trapping your character; cleanly restores on disable",
        Callback = function(val)
            setEnabled(val == true)
        end,
    })

    return {
        destroy = function()
            setEnabled(false)
        end,
    }
end

local function attachSmartHop(hub, serverTab, state)
    if not serverTab then
        return
    end
    local visitedJobIds = {}
    if game.JobId and #game.JobId > 0 then
        visitedJobIds[game.JobId] = true
    end
    local hopping = false

    local function fetchPublicServers(sortOrder, maxPages)
        local collected = {}
        local cursor = nil
        for _ = 1, (maxPages or 2) do
            local url = string.format(
                "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&limit=100%s",
                game.PlaceId,
                sortOrder or "Asc",
                cursor and ("&cursor=" .. HttpService:UrlEncode(cursor)) or ""
            )
            local ok, raw = pcall(function()
                return game:HttpGet(url)
            end)
            if not ok or type(raw) ~= "string" then
                break
            end
            local okDec, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if not okDec or type(decoded) ~= "table" or type(decoded.data) ~= "table" then
                break
            end
            for _, srv in ipairs(decoded.data) do
                table.insert(collected, srv)
            end
            cursor = decoded.nextPageCursor
            if not cursor or #tostring(cursor) == 0 then
                break
            end
        end
        return collected
    end

    local function hopByMode(mode)
        if hopping then
            hub:notify("Server Hop", "Hop already in progress...", 2, "clock")
            return
        end
        hopping = true
        hub:notify("Server Hop", "Searching for " .. mode .. " server...", 3, "server")
        task.spawn(function()
            local servers = fetchPublicServers("Asc", 2)
            local candidates = {}
            for _, srv in ipairs(servers) do
                local sid = srv.id
                local playing = tonumber(srv.playing) or 0
                local maxP = tonumber(srv.maxPlayers) or 20
                if sid and sid ~= game.JobId and not visitedJobIds[sid] and playing > 0 and playing < maxP then
                    table.insert(candidates, {
                        id = sid,
                        playing = playing,
                        ping = tonumber(srv.ping) or 9999,
                    })
                end
            end
            if #candidates == 0 then
                hopping = false
                hub:notify("Server Hop", "No unvisited servers found, teleporting randomly", 3, "alert-triangle")
                _G.GenesisIntentionalTeleportAt = os.clock()
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                return
            end
            if mode == "Lowest Ping" then
                table.sort(candidates, function(a, b)
                    if a.ping ~= b.ping then
                        return a.ping < b.ping
                    end
                    return a.playing < b.playing
                end)
            else
                table.sort(candidates, function(a, b)
                    if a.playing ~= b.playing then
                        return a.playing < b.playing
                    end
                    return a.ping < b.ping
                end)
            end
            local best = candidates[1]
            visitedJobIds[best.id] = true
            hub:notify(
                "Server Hop",
                string.format("Joining (%d plrs | %dms)", best.playing, best.ping),
                3,
                "server"
            )
            _G.GenesisIntentionalTeleportAt = os.clock()
            pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, best.id, LocalPlayer)
            end)
            task.wait(4)
            hopping = false
        end)
    end

    hub:addPairedButtons(serverTab, {
        Text = "Hop Lowest Players",
        Func = function()
            hopByMode("Lowest Players")
        end,
    }, {
        Text = "Hop Lowest Ping",
        Func = function()
            hopByMode("Lowest Ping")
        end,
    })
end

local function attachChatSpy(hub, protectTab, state)
    if not protectTab then
        return { destroy = function() end }
    end
    local chatConns = {}
    local recentLogs = {}
    local statusLabel = nil

    local function disconnectAll()
        for _, c in ipairs(chatConns) do
            pcall(function()
                c:Disconnect()
            end)
        end
        chatConns = {}
    end

    local function updateStatus()
        if statusLabel and type(statusLabel.SetText) == "function" then
            local lastMsg = recentLogs[#recentLogs] or "No alerts yet"
            pcall(statusLabel.SetText, statusLabel, "Chat Spy: " .. lastMsg)
        end
    end

    local function inspectMessage(senderName, text, isWhisper)
        if not state.chatSpy or type(text) ~= "string" or #text == 0 then
            return
        end
        local line = string.format("[%s] %s", tostring(senderName or "?"), string.sub(text, 1, 70))
        table.insert(recentLogs, line)
        if #recentLogs > 30 then
            table.remove(recentLogs, 1)
        end
        local lower = string.lower(text)
        local matchedKw = isWhisper and "whisper" or nil
        if not matchedKw then
            for _, kw in ipairs(CHAT_ALERT_KEYWORDS) do
                if string.find(lower, kw, 1, true) then
                    matchedKw = kw
                    break
                end
            end
        end
        if matchedKw then
            hub:notify("Chat Alert (" .. matchedKw .. ")", line, 5, "message-square")
            updateStatus()
        end
    end

    local function setEnabled(enabled)
        state.chatSpy = enabled == true
        disconnectAll()
        if not state.chatSpy then
            return
        end
        local okTcs, tcs = pcall(function()
            return game:GetService("TextChatService")
        end)
        if okTcs and tcs and tcs.MessageReceived then
            local okConn, conn = pcall(function()
                return tcs.MessageReceived:Connect(function(msg)
                    if not state.chatSpy or not msg then
                        return
                    end
                    local src = msg.TextSource
                    local sender = src and src.Name or "System"
                    if LocalPlayer and sender == LocalPlayer.Name then
                        return
                    end
                    local chName = msg.TextChannel and tostring(msg.TextChannel.Name) or ""
                    local isWhisper = string.find(string.lower(chName), "whisper", 1, true) ~= nil
                    inspectMessage(sender, msg.Text, isWhisper)
                end)
            end)
            if okConn and conn then
                table.insert(chatConns, conn)
                return
            end
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= LocalPlayer then
                table.insert(chatConns, plr.Chatted:Connect(function(msg)
                    inspectMessage(plr.Name, msg, string.sub(msg, 1, 2) == "/w")
                end))
            end
        end
        table.insert(chatConns, Players.PlayerAdded:Connect(function(plr)
            if state.chatSpy and plr ~= LocalPlayer then
                table.insert(chatConns, plr.Chatted:Connect(function(msg)
                    inspectMessage(plr.Name, msg, string.sub(msg, 1, 2) == "/w")
                end))
            end
        end))
    end

    protectTab:AddToggle("u_chat_spy", {
        Text = "Chat Spy & Mod Alerts",
        Default = false,
        Tooltip = "Monitor TextChatService for whispers and mod/ban/report keywords",
        Callback = function(val)
            setEnabled(val == true)
        end,
    })
    statusLabel = protectTab:AddLabel({
        Text = "Chat Spy: Idle",
        DoesWrap = true,
    })

    return {
        destroy = function()
            setEnabled(false)
            recentLogs = {}
        end,
    }
end

-- --- Update Guard UI & Attach Hook ---
local function resolveFallbackWebhook(opts)
    local fb = type(opts) == "table" and opts.fallbackWebhookUrl or nil
    if type(fb) == "function" then
        local ok, res = pcall(fb)
        if ok and type(res) == "string" then
            return res
        end
        return ""
    end
    return type(fb) == "string" and fb or ""
end

local function attachUpdateGuardControls(hub, inspBox, Dumper, opts)
    if not inspBox or not Dumper or type(Dumper.checkAndGuardUpdate) ~= "function" then
        return
    end

    local cfg = Dumper.loadGuardConfig and Dumper.loadGuardConfig() or {
        enabled = true,
        autoDump = true,
        autoPause = true,
        globalWebhookUrl = "",
    }
    local placeVer = tonumber(game.PlaceVersion) or 0

    if type(inspBox.AddDivider) == "function" then
        inspBox:AddDivider("Update Guard (Auto-Dump)")
    end

    local guardStatusLabel = nil
    local function armedText(enabled, autoPause)
        return string.format(
            "PlaceVersion v%d | Guard: %s",
            placeVer,
            enabled and ("Armed (Auto-Pause: " .. (autoPause and "On" or "Off") .. ")") or "Off"
        )
    end
    local function setGuardLabel(text)
        if guardStatusLabel and type(guardStatusLabel.SetText) == "function" then
            pcall(guardStatusLabel.SetText, guardStatusLabel, text)
        end
    end

    inspBox:AddToggle("u_update_guard_enabled", {
        Text = "Auto-Detect Game Updates",
        Default = cfg.enabled ~= false,
        Tooltip = "Monitor PlaceVersion changes and trigger Update Guard on boot",
        Callback = function(val)
            if Dumper.setGuardSettings then
                Dumper.setGuardSettings({ enabled = val == true })
            end
            local latest = Dumper.loadGuardConfig and Dumper.loadGuardConfig() or cfg
            setGuardLabel(armedText(val == true, latest.autoPause ~= false))
        end,
    })

    inspBox:AddToggle("u_update_guard_autodump", {
        Text = "Auto Full Dump on Update",
        Default = cfg.autoDump ~= false,
        Tooltip = "Automatically run versioned Dumper v3 and compute UpdateDiff.json when PlaceVersion changes",
        Callback = function(val)
            if Dumper.setGuardSettings then
                Dumper.setGuardSettings({ autoDump = val == true })
            end
        end,
    })

    inspBox:AddToggle("u_update_guard_autopause", {
        Text = "Auto-Pause on Update",
        Default = cfg.autoPause ~= false,
        Tooltip = "Pause automation when PlaceVersion changes (turn off to silently dump and keep farming)",
        Callback = function(val)
            if Dumper.setGuardSettings then
                Dumper.setGuardSettings({ autoPause = val == true })
            end
            local latest = Dumper.loadGuardConfig and Dumper.loadGuardConfig() or cfg
            setGuardLabel(armedText(latest.enabled ~= false, val == true))
        end,
    })

    local compactHub = type(opts) == "table" and opts.compactForGameHub == true

    if not compactHub then
        inspBox:AddInput("u_update_guard_webhook", {
            Text = "Global Update Webhook URL",
            Default = tostring(cfg.globalWebhookUrl or ""),
            Numeric = false,
            Finished = true,
            Placeholder = "https://discord.com/api/webhooks/...",
            Callback = function(val)
                if Dumper.setGuardSettings then
                    Dumper.setGuardSettings({ globalWebhookUrl = tostring(val or "") })
                end
            end,
        })
    end

    guardStatusLabel = inspBox:AddLabel({
        Text = armedText(cfg.enabled ~= false, cfg.autoPause ~= false),
        DoesWrap = true,
    })

    if not compactHub then
        inspBox:AddButton({
            Text = "Test Update Alert",
            Func = function()
                local latestCfg = Dumper.loadGuardConfig and Dumper.loadGuardConfig() or cfg
                local wh = (type(latestCfg.globalWebhookUrl) == "string" and #latestCfg.globalWebhookUrl >= 12)
                    and latestCfg.globalWebhookUrl
                    or resolveFallbackWebhook(opts)
                local info = Dumper.getGameInfo and Dumper.getGameInfo() or {
                    gameName = "Place_" .. tostring(game.PlaceId),
                    placeId = game.PlaceId,
                    placeVersion = placeVer,
                    updatedIso = "",
                }
                local okWh, msg = Dumper.sendUpdateWebhook(wh, info, {
                    prevVersion = math.max(0, placeVer - 1),
                    remotesAdded = 0,
                    remotesRemoved = 0,
                    modulesAdded = 0,
                    modulesRemoved = 0,
                    modulesChanged = 0,
                    scriptsAdded = 0,
                    scriptsRemoved = 0,
                    scriptsChanged = 0,
                }, "Test Alert (No Dump)")
                hub:notify("Update Guard", okWh and "Test update alert queued" or tostring(msg), 4, okWh and "check" or "alert-triangle")
            end,
        })
    end

    if type(opts) == "table" and type(opts.onOverrideUpdatePause) == "function" then
        inspBox:AddButton({
            Text = "Override Update Pause",
            Func = function()
                pcall(opts.onOverrideUpdatePause)
                setGuardLabel(string.format("PlaceVersion v%d | Guard: Overridden", placeVer))
            end,
        })
    end

    local okCheck, guardRes = pcall(function()
        return Dumper.checkAndGuardUpdate({
            fallbackWebhookUrl = opts and opts.fallbackWebhookUrl or nil,
            onUpdateDetected = opts and opts.onUpdateDetected or nil,
            onStatus = function(stepMsg)
                setGuardLabel(string.format("UPDATE v%d | %s", placeVer, tostring(stepMsg)))
            end,
            onDumpComplete = function(okDump, outOrErr)
                if okDump then
                    setGuardLabel(string.format("UPDATED v%d | Saved: %s", placeVer, tostring(outOrErr)))
                    hub:notify("Update Guard", "Auto-Dump v3 complete: " .. tostring(outOrErr), 6, "check")
                else
                    setGuardLabel(string.format("UPDATED v%d | Dump failed: %s", placeVer, tostring(outOrErr)))
                    hub:notify("Update Guard", "Auto-Dump failed: " .. tostring(outOrErr), 6, "alert-triangle")
                end
            end,
        })
    end)

    if okCheck and type(guardRes) == "table" then
        if guardRes.updated then
            setGuardLabel(string.format(
                "UPDATE DETECTED: v%s -> v%s | %s",
                tostring(guardRes.prevVersion),
                tostring(guardRes.placeVersion),
                guardRes.dumping and "Dumping..." or "Paused"
            ))
        elseif not guardRes.enabled then
            setGuardLabel(string.format("PlaceVersion v%d | Guard: Off", placeVer))
        else
            setGuardLabel(string.format("PlaceVersion v%d | Guard: Armed", placeVer))
        end
    end
end

local function ensureWeakTable(tbl)
    if type(tbl) ~= "table" then
        return newWeakKeyTable()
    end
    pcall(setmetatable, tbl, { __mode = "k" })
    for inst in pairs(tbl) do
        if not inst or not inst.Parent then
            tbl[inst] = nil
        end
    end
    return tbl
end

local function getHttpRequestFn()
    if type(request) == "function" then
        return request
    end
    if type(http_request) == "function" then
        return http_request
    end
    if type(syn) == "table" and type(syn.request) == "function" then
        return syn.request
    end
    if type(http) == "table" and type(http.request) == "function" then
        return http.request
    end
    return nil
end

local function fetchUrlText(url, headers)
    local reqFn = getHttpRequestFn()
    if reqFn then
        local ok, res = pcall(reqFn, {
            Url = url,
            Method = "GET",
            Headers = headers or {},
        })
        if ok and type(res) == "table" then
            local status = tonumber(res.StatusCode or res.Status) or 0
            local body = res.Body or res.body
            if type(body) == "string" and #body > 0 and (status == 0 or (status >= 200 and status < 300)) then
                return true, body
            end
            return false, "HTTP " .. tostring(status)
        end
    end
    local okGet, bodyGet = pcall(function()
        return game:HttpGet(url)
    end)
    if okGet and type(bodyGet) == "string" and #bodyGet > 0 then
        return true, bodyGet
    end
    return false, "HTTP request failed"
end

local function escapeRichText(str)
    local s = tostring(str or "")
    s = string.gsub(s, "&", "&amp;")
    s = string.gsub(s, "<", "&lt;")
    s = string.gsub(s, ">", "&gt;")
    return s
end

local function attachDeltaKeySection(hub, box, opts)
    if type(opts) ~= "table" or type(opts.getDeltaKeyStatus) ~= "function" or not box then
        return { refresh = function() end }
    end

    if type(box.AddDivider) == "function" then
        box:AddDivider("Delta Key Timer")
    end

    local dkLabel = box:AddLabel({
        Text = "Delta Key: Loading...",
        DoesWrap = true,
    })
    if type(dkLabel) == "table" and dkLabel.TextLabel and typeof(dkLabel.TextLabel) == "Instance" then
        pcall(function()
            dkLabel.TextLabel.RichText = true
        end)
    end

    local lastSig = ""
    local function render(force)
        local ok, dk = pcall(opts.getDeltaKeyStatus, force == true)
        if not ok or type(dk) ~= "table" then
            return nil
        end
        local st = tostring(dk.state or "UNTRACKED")
        local col = "#94A3B8"
        if st == "ARMED" then
            col = "#34D399"
        elseif st == "WARNING" then
            col = "#F59E0B"
        elseif st == "LOCKED" or st == "EXPIRED_LOCKED" then
            col = "#EF4444"
        end
        local bufMin = math.floor((tonumber(dk.lockBufferSec) or 1800) / 60)
        local src = tostring(dk.source or "untracked")
        local shortTxt = tostring(dk.shortText or "Untracked")
        local txt = string.format(
            '<font color="%s"><b>[%s]</b></font> %s | Lock %dm | %s',
            col,
            escapeRichText(st),
            escapeRichText(shortTxt),
            bufMin,
            escapeRichText(src)
        )
        if force == true or txt ~= lastSig then
            lastSig = txt
            if dkLabel and type(dkLabel.SetText) == "function" then
                pcall(dkLabel.SetText, dkLabel, txt)
            end
        end
        return dk
    end

    local resetBtn = {
        Text = "Reset Key",
        Tooltip = "Mark Delta key renewed now (saves 24h timer to delta_key_state.json)",
        Func = function()
            if type(opts.onResetDeltaKey) ~= "function" then
                return
            end
            local okCall, okRes, status = pcall(opts.onResetDeltaKey)
            render(true)
            local okFlag = okCall and okRes == true
            hub:notify(
                "Delta Key Timer",
                okFlag and ("Reset 24h timer (" .. tostring(type(status) == "table" and status.shortText or "24h left") .. ")") or "Failed to reset Delta key timer",
                3,
                okFlag and "shield" or "alert-triangle"
            )
        end,
    }
    local syncBtn = {
        Text = "Sync Key",
        Tooltip = "Reload delta_key_state.json from disk",
        Func = function()
            local dk = nil
            if type(opts.onSyncDeltaKey) == "function" then
                local okCall, res = pcall(opts.onSyncDeltaKey)
                if okCall and type(res) == "table" then
                    dk = res
                end
            end
            dk = render(true) or dk
            if type(dk) == "table" then
                hub:notify(
                    "Delta Key Timer",
                    string.format("[%s] %s (%s)", tostring(dk.state or "UNTRACKED"), tostring(dk.shortText or "Untracked"), tostring(dk.source or "untracked")),
                    3,
                    dk.locked and "alert-triangle" or "check"
                )
            end
        end,
    }
    if type(hub.addPairedButtons) == "function" then
        hub:addPairedButtons(box, resetBtn, syncBtn)
    else
        box:AddButton(resetBtn)
        box:AddButton(syncBtn)
    end

    render(false)
    return {
        refresh = function()
            render(false)
        end,
    }
end

local function isStaffPlayer(plr)
    if not plr or plr == LocalPlayer then
        return false, nil
    end
    if plr.UserId == game.CreatorId then
        return true, "Creator"
    end
    if game.CreatorType == Enum.CreatorType.Group and game.CreatorId > 0 then
        local ok, rank = pcall(function()
            return plr:GetRankInGroup(game.CreatorId)
        end)
        if ok and type(rank) == "number" and rank >= 100 then
            return true, "Rank " .. tostring(rank)
        end
    end
    return false, nil
end

function UniversalTab.attach(hub, opts)
    opts = opts or {}
    if not hub or hub.isFallback then
        return nil
    end

    local Dumper = opts.dumper
    if not Dumper then
        local okReq, mod = pcall(require, "universal_dumper")
        if okReq and type(mod) == "table" then
            Dumper = mod
        end
    end

    local buildInfo = type(opts.buildInfo) == "table" and opts.buildInfo or {
        app = "Universal",
        version = "dev",
        commit = "dev",
        builtAt = "local",
        repo = "vxmpie/Genesis",
        branch = "main",
        loaderUrl = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/loader.lua",
        changelog = {},
    }

    local state = {
        running = true,
        speed = false,
        speedVal = 24,
        jump = false,
        jumpVal = 65,
        fly = false,
        flyVal = 50,
        noclip = false,
        infJump = false,
        instantPrompt = false,
        promptReach = false,
        promptReachMult = 2.0,
        clickTp = false,
        antiAfk = true,
        antiVoid = false,
        antiFling = false,
        staffDetect = false,
        staffAutoLeave = false,
        autoRejoin = false,
        streamerMode = false,
        panicHide = false,
        lowGfx = false,
        noWeather = false,
        hidePlayers = false,
        playerEsp = false,
        render3dOff = false,
        fullbright = false,
        fpsCap = "60",
        fov = 70,
        unlockZoom = false,
        muteAudio = false,
        spectateTarget = nil,
        tpTarget = nil,
        joinJobId = "",
        waypointName = "",
        selectedWaypoint = nil,
    }

    local connections = {}
    local pro = {
        hidePlayers = createHidePlayersEngine(state),
        esp = createPlayerEspEngine(state),
        reach = createPromptReachEngine(state),
        telemetryLabel = nil,
        lastTelemetryText = nil,
        lastTelemetryAt = 0,
        fpsSample = 60,
        movementSteppedConn = nil,
        syncMovementSteppedConnection = nil,
        onMovementStepped = nil,
    }
    local noclipParts = newWeakKeyTable()
    local savedPromptHold = newWeakKeyTable()
    local noclipWasOn = false
    local staffKickTriggered = false
    local updateStatusText = "Not checked"
    local checkingUpdates = false
    local reloadingLatest = false
    local steppedPaused = false
    local lastAuxStepAt = 0
    local flyBodyVel = nil
    local flyBodyGyro = nil
    local defaultWalkSpeed = 16
    local defaultJumpPower = 50
    local defaultJumpHeight = 7.2
    local lastSafeCFrame = nil
    local detectedStaff = {}
    local staffStatusLabel = nil
    local localChar = nil
    local localHum = nil
    local localRoot = nil
    local localCharParts = newWeakKeyTable()
    local localCharConns = {}
    local spectateCharConn = nil
    local lastInfoText = nil
    local lastAfkText = nil
    local staticGameInfo = Dumper and Dumper.getGameInfo() or {
        gameName = "Roblox",
        placeId = game.PlaceId,
        gameId = game.GameId,
        jobId = game.JobId,
        executor = "Unknown",
        dumpDir = "GenesisHub/dumps",
    }

    local function disconnectLocalCharConns()
        for _, conn in ipairs(localCharConns) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        localCharConns = {}
    end

    local function bindLocalCharacter(char)
        disconnectLocalCharConns()
        localChar = char
        localHum = nil
        localRoot = nil
        localCharParts = newWeakKeyTable()
        noclipParts = newWeakKeyTable()
        if not char then
            return
        end

        localHum = char:FindFirstChildOfClass("Humanoid")
        localRoot = char:FindFirstChild("HumanoidRootPart")
        for _, desc in ipairs(char:GetDescendants()) do
            if desc:IsA("BasePart") then
                localCharParts[desc] = true
            end
        end

        table.insert(localCharConns, char.DescendantAdded:Connect(function(desc)
            if desc:IsA("BasePart") then
                localCharParts[desc] = true
                if desc.Name == "HumanoidRootPart" then
                    localRoot = desc
                end
            elseif desc:IsA("Humanoid") then
                localHum = desc
            end
        end))

        table.insert(localCharConns, char.DescendantRemoving:Connect(function(desc)
            if localCharParts[desc] then
                localCharParts[desc] = nil
            end
            if desc == localRoot then
                localRoot = nil
            elseif desc == localHum then
                localHum = nil
            end
        end))
    end

    local function captureCharacterDefaults(char)
        if not char then
            return
        end
        local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
        if not hum then
            return
        end
        if char == localChar then
            localHum = hum
            if not localRoot then
                localRoot = char:FindFirstChild("HumanoidRootPart")
            end
        end
        if not state.speed and hum.WalkSpeed and hum.WalkSpeed > 0 then
            defaultWalkSpeed = hum.WalkSpeed
        end
        if not state.jump then
            if hum.JumpPower and hum.JumpPower > 0 then
                defaultJumpPower = hum.JumpPower
            end
            if hum.JumpHeight and hum.JumpHeight > 0 then
                defaultJumpHeight = hum.JumpHeight
            end
        end
        if state.speed then
            hum.WalkSpeed = state.speedVal
        end
        if state.jump then
            if hum.UseJumpPower then
                hum.JumpPower = state.jumpVal
            else
                hum.JumpHeight = math.max(7.2, state.jumpVal * 0.144)
            end
        end
    end

    if LocalPlayer and LocalPlayer.Character then
        bindLocalCharacter(LocalPlayer.Character)
        captureCharacterDefaults(LocalPlayer.Character)
    end

    local function isExternalWalkActive()
        if type(opts.isExternalWalk) == "function" then
            local okExt, w, spd = pcall(opts.isExternalWalk)
            if okExt and w == true then
                return true, tonumber(spd) or 36
            end
        end
        return false, 16
    end

    local function restoreWalkSpeed()
        local extWalking = isExternalWalkActive()
        if extWalking then
            return
        end
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            pcall(function()
                hum.WalkSpeed = defaultWalkSpeed
            end)
        end
    end

    local function restoreJumpPower()
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            pcall(function()
                if hum.UseJumpPower then
                    hum.JumpPower = defaultJumpPower
                else
                    hum.JumpHeight = defaultJumpHeight
                end
            end)
        end
    end

    local function formatStaffStatusText()
        local names = {}
        for name, role in pairs(detectedStaff) do
            table.insert(names, string.format("%s (%s)", name, role))
        end
        table.sort(names)
        if #names == 0 then
            return '<font color="#4ADE80">Staff: None</font>'
        end
        return '<font color="#F87171"><b>STAFF DETECTED:</b> ' .. table.concat(names, ", ") .. "</font>"
    end

    local function updateStaffLabel()
        if staffStatusLabel and type(staffStatusLabel.SetText) == "function" then
            pcall(staffStatusLabel.SetText, staffStatusLabel, formatStaffStatusText())
        end
    end

    local function checkPlayerStaff(plr, notifyNow)
        if not state.staffDetect then
            return
        end
        local isStaff, role = isStaffPlayer(plr)
        if isStaff then
            local already = detectedStaff[plr.Name] ~= nil
            detectedStaff[plr.Name] = role or "Staff"
            updateStaffLabel()
            if notifyNow and not already then
                hub:notify(
                    "Staff Detector",
                    string.format("STAFF DETECTED: %s (%s)", plr.Name, tostring(role)),
                    6,
                    "shield-alert"
                )
            end
            if state.staffAutoLeave and LocalPlayer then
                staffKickTriggered = true
                _G.GenesisIntentionalLeave = true
                pcall(function()
                    LocalPlayer:Kick("\nGenesis Staff Detector: " .. plr.Name .. " (" .. tostring(role) .. ")")
                end)
            end
        end
    end

    local function scanAllStaff(notifyNow)
        detectedStaff = {}
        if state.staffDetect then
            for _, plr in ipairs(Players:GetPlayers()) do
                checkPlayerStaff(plr, notifyNow)
            end
        end
        updateStaffLabel()
    end

    local lowGfxApplied = false
    local origGfx = _G.GenesisOriginalGfx
    if type(origGfx) ~= "table" then
        origGfx = {
            lighting = nil,
            terrain = nil,
            quality = nil,
            postEffects = newWeakKeyTable(),
            parts = newWeakKeyTable(),
            decals = newWeakKeyTable(),
            effects = newWeakKeyTable(),
            atmospheres = newWeakKeyTable(),
            restoreGen = 0,
        }
        _G.GenesisOriginalGfx = origGfx
    else
        origGfx.postEffects = ensureWeakTable(origGfx.postEffects)
        origGfx.parts = ensureWeakTable(origGfx.parts)
        origGfx.decals = ensureWeakTable(origGfx.decals)
        origGfx.effects = ensureWeakTable(origGfx.effects)
        origGfx.atmospheres = ensureWeakTable(origGfx.atmospheres)
        if type(origGfx.restoreGen) ~= "number" then origGfx.restoreGen = 0 end
    end

    local savedMaxZoom = nil
    local savedFov = nil
    local mutedSounds = newWeakKeyTable()
    local muteConn = nil
    local afkOverlay = nil
    local afkOverlayLabel = nil
    local waypoints = loadWaypoints()

    -- ================= ENGINE HELPERS =================
    local function applyFpsCap()
        if type(setfpscap) ~= "function" then
            return
        end
        if state.render3dOff then
            pcall(setfpscap, 15)
            return
        end
        local cap = FPS_CAP_MAP[state.fpsCap]
        if cap == nil then
            cap = tonumber(state.fpsCap)
        end
        if cap ~= nil then
            pcall(setfpscap, cap <= 0 and 0 or cap)
        end
    end

    local function formatDefaultAfkText()
        return string.format(
            "GENESIS AFK MODE\n%s | PlaceId: %d | Players: %d",
            tostring(staticGameInfo.gameName),
            staticGameInfo.placeId,
            #Players:GetPlayers()
        )
    end

    local function getAfkText()
        if type(opts.getAfkText) == "function" then
            local ok, txt = pcall(opts.getAfkText)
            if ok and type(txt) == "string" and #txt > 0 then
                return txt
            end
        end
        return formatDefaultAfkText()
    end

    local function showAfkOverlay()
        if afkOverlay and afkOverlay.Parent then
            if afkOverlayLabel then
                afkOverlayLabel.Text = getAfkText()
            end
            return
        end

        local gui = Instance.new("ScreenGui")
        gui.Name = "GenesisAfkBlackscreen"
        gui.DisplayOrder = 1
        gui.IgnoreGuiInset = true
        gui.ResetOnSpawn = false

        local bg = Instance.new("Frame")
        bg.Size = UDim2.fromScale(1, 1)
        bg.Position = UDim2.fromScale(0, 0)
        bg.BackgroundColor3 = Color3.new(0, 0, 0)
        bg.BorderSizePixel = 0
        bg.Parent = gui

        local label = Instance.new("TextLabel")
        label.Size = UDim2.new(0.8, 0, 0, 96)
        label.Position = UDim2.fromScale(0.5, 0.5)
        label.AnchorPoint = Vector2.new(0.5, 0.5)
        label.BackgroundTransparency = 1
        label.Font = Enum.Font.Code
        label.TextSize = 18
        label.TextColor3 = Color3.fromRGB(229, 160, 13)
        label.Text = getAfkText()
        label.Parent = bg

        gui.Parent = getUiContainer()
        afkOverlay = gui
        afkOverlayLabel = label
    end

    local function destroyAfkOverlay()
        if afkOverlay then
            pcall(function()
                afkOverlay:Destroy()
            end)
            afkOverlay = nil
            afkOverlayLabel = nil
        end
        lastAfkText = nil
    end

    local function applyRender3d(turnOff)
        local want = turnOff == true
        if want and not state.render3dOff then
            if state.fpsCap ~= nil and tostring(state.fpsCap) ~= "15" then
                state.preRender3dFpsCap = state.fpsCap
            elseif state.preRender3dFpsCap == nil then
                state.preRender3dFpsCap = "60"
            end
        elseif (not want) and state.render3dOff then
            if state.preRender3dFpsCap ~= nil then
                state.fpsCap = state.preRender3dFpsCap
                state.preRender3dFpsCap = nil
            end
        end
        state.render3dOff = want
        pcall(function()
            RunService:Set3dRenderingEnabled(not state.render3dOff)
        end)
        if state.render3dOff then
            showAfkOverlay()
        else
            destroyAfkOverlay()
        end
        applyFpsCap()
    end

    local function captureAtmosphere(atm)
        if atm and atm:IsA("Atmosphere") and origGfx.atmospheres[atm] == nil then
            origGfx.atmospheres[atm] = {
                Density = atm.Density,
                Haze = atm.Haze,
                Glare = atm.Glare,
            }
        end
    end

    local function captureOriginalAtmospheres()
        pcall(function()
            for _, child in ipairs(Lighting:GetChildren()) do
                captureAtmosphere(child)
            end
        end)
    end

    local function clearAtmosphereFog()
        for _, child in ipairs(Lighting:GetChildren()) do
            if child:IsA("Atmosphere") then
                captureAtmosphere(child)
                child.Density = 0
                child.Haze = 0
                child.Glare = 0
            end
        end
    end

    local function captureOriginalLighting()
        if origGfx.lighting == nil then
            pcall(function()
                origGfx.lighting = {
                    Brightness = Lighting.Brightness,
                    ClockTime = Lighting.ClockTime,
                    FogEnd = Lighting.FogEnd,
                    FogStart = Lighting.FogStart,
                    GlobalShadows = Lighting.GlobalShadows,
                    Ambient = Lighting.Ambient,
                    OutdoorAmbient = Lighting.OutdoorAmbient,
                }
            end)
        end
        captureOriginalAtmospheres()
    end

    local function syncLightingState()
        pcall(function()
            local base = origGfx.lighting
            if base then
                Lighting.Brightness = base.Brightness
                Lighting.ClockTime = base.ClockTime
                Lighting.FogEnd = base.FogEnd
                Lighting.FogStart = base.FogStart
                Lighting.GlobalShadows = base.GlobalShadows
                Lighting.Ambient = base.Ambient
                Lighting.OutdoorAmbient = base.OutdoorAmbient
            end
            for atm, props in pairs(origGfx.atmospheres) do
                if atm and atm.Parent then
                    atm.Density = props.Density
                    atm.Haze = props.Haze
                    atm.Glare = props.Glare
                else
                    origGfx.atmospheres[atm] = nil
                end
            end
            if state.fullbright then
                Lighting.Brightness = 2
                Lighting.ClockTime = 14
                Lighting.GlobalShadows = false
                Lighting.Ambient = Color3.fromRGB(178, 178, 178)
                Lighting.OutdoorAmbient = Color3.fromRGB(178, 178, 178)
            end
            if state.lowGfx then
                Lighting.GlobalShadows = false
            end
            local noFog = state.lowGfx or state.fullbright
            if noFog then
                Lighting.FogStart = 9e9
                Lighting.FogEnd = 9e9
                clearAtmosphereFog()
            end
        end)
    end

    local function applyLowGfxToInstance(inst)
        if not inst then
            return
        end
        local cur = inst
        while cur and cur ~= Workspace do
            if (cur.Name == "Monsters" or cur.Name == "Effects") and cur.Parent == Workspace then
                return
            end
            if cur:IsA("Model") and Players:GetPlayerFromCharacter(cur) ~= nil then
                return
            end
            cur = cur.Parent
        end
        if inst:IsA("BasePart") then
            pcall(function()
                if inst.CastShadow == false and inst.Material == Enum.Material.Plastic and inst.Reflectance == 0 then
                    return
                end
                if origGfx.parts[inst] == nil then
                    origGfx.parts[inst] = {
                        CastShadow = inst.CastShadow,
                        Material = inst.Material,
                        Reflectance = inst.Reflectance,
                    }
                end
                inst.CastShadow = false
                inst.Material = Enum.Material.Plastic
                inst.Reflectance = 0
            end)
        elseif inst:IsA("Decal") or inst:IsA("Texture") then
            pcall(function()
                if origGfx.decals[inst] == nil then
                    origGfx.decals[inst] = inst.Transparency
                end
                inst.Transparency = 1
            end)
        elseif inst:IsA("ParticleEmitter")
            or inst:IsA("Trail")
            or inst:IsA("Beam")
            or inst:IsA("Sparkles")
            or inst:IsA("Smoke")
            or inst:IsA("Fire")
        then
            pcall(function()
                if origGfx.effects[inst] == nil then
                    origGfx.effects[inst] = inst.Enabled
                end
                inst.Enabled = false
            end)
        end
    end

    local function applyLowGfx()
        if lowGfxApplied then
            return
        end
        state.lowGfx = true
        lowGfxApplied = true
        origGfx.restoreGen = (origGfx.restoreGen or 0) + 1
        local gen = origGfx.restoreGen
        pcall(function()
            local terrain = Workspace:FindFirstChildOfClass("Terrain")
            if terrain then
                if origGfx.terrain == nil then
                    origGfx.terrain = {
                        WaterWaveSize = terrain.WaterWaveSize,
                        WaterWaveSpeed = terrain.WaterWaveSpeed,
                        WaterReflectance = terrain.WaterReflectance,
                        WaterTransparency = terrain.WaterTransparency,
                    }
                end
                terrain.WaterWaveSize = 0
                terrain.WaterWaveSpeed = 0
                terrain.WaterReflectance = 0
                terrain.WaterTransparency = 1
            end
        end)

        captureOriginalLighting()
        syncLightingState()

        pcall(function()
            for _, child in ipairs(Lighting:GetChildren()) do
                if child:IsA("PostEffect") then
                    if origGfx.postEffects[child] == nil then
                        origGfx.postEffects[child] = child.Enabled
                    end
                    child.Enabled = false
                end
            end
        end)

        pcall(function()
            if origGfx.quality == nil then
                origGfx.quality = settings().Rendering.QualityLevel
            end
            settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
        end)

        task.spawn(function()
            local descendants = Workspace:GetDescendants()
            for i = 1, #descendants do
                if not state.running or not lowGfxApplied or origGfx.restoreGen ~= gen then
                    return
                end
                applyLowGfxToInstance(descendants[i])
                if (i % 400) == 0 then
                    task.wait()
                end
            end
        end)
    end

    local function hasPendingLowGfxRestore()
        return next(origGfx.parts) ~= nil
            or next(origGfx.decals) ~= nil
            or next(origGfx.effects) ~= nil
            or next(origGfx.postEffects) ~= nil
    end

    local function restoreLowGfx(forUnload)
        if not lowGfxApplied and not hasPendingLowGfxRestore() then
            return
        end
        origGfx.restoreGen = (origGfx.restoreGen or 0) + 1
        local gen = origGfx.restoreGen
        state.lowGfx = false
        lowGfxApplied = false

        if origGfx.terrain then
            pcall(function()
                local terrain = Workspace:FindFirstChildOfClass("Terrain")
                if terrain then
                    terrain.WaterWaveSize = origGfx.terrain.WaterWaveSize
                    terrain.WaterWaveSpeed = origGfx.terrain.WaterWaveSpeed
                    terrain.WaterReflectance = origGfx.terrain.WaterReflectance
                    terrain.WaterTransparency = origGfx.terrain.WaterTransparency
                end
            end)
        end
        syncLightingState()
        if origGfx.quality ~= nil then
            pcall(function()
                settings().Rendering.QualityLevel = origGfx.quality
            end)
        end
        for inst, origEnabled in pairs(origGfx.postEffects) do
            if inst and inst.Parent then
                pcall(function()
                    inst.Enabled = origEnabled
                end)
            end
            origGfx.postEffects[inst] = nil
        end
        task.spawn(function()
            local processed = 0
            for inst, props in pairs(origGfx.parts) do
                if origGfx.restoreGen ~= gen then
                    return
                end
                if inst and inst.Parent then
                    pcall(function()
                        inst.CastShadow = props.CastShadow
                        inst.Material = props.Material
                        inst.Reflectance = props.Reflectance
                    end)
                end
                origGfx.parts[inst] = nil
                processed = processed + 1
                if (processed % 400) == 0 then
                    task.wait()
                end
            end
            for inst, origTransp in pairs(origGfx.decals) do
                if origGfx.restoreGen ~= gen then
                    return
                end
                if inst and inst.Parent then
                    pcall(function()
                        inst.Transparency = origTransp
                    end)
                end
                origGfx.decals[inst] = nil
                processed = processed + 1
                if (processed % 400) == 0 then
                    task.wait()
                end
            end
            for inst, origEnabled in pairs(origGfx.effects) do
                if origGfx.restoreGen ~= gen then
                    return
                end
                if inst and inst.Parent then
                    pcall(function()
                        inst.Enabled = origEnabled
                    end)
                end
                origGfx.effects[inst] = nil
                processed = processed + 1
                if (processed % 400) == 0 then
                    task.wait()
                end
            end
        end)
    end

    local function applyFullbright(enabled)
        state.fullbright = enabled == true
        if state.fullbright then
            captureOriginalLighting()
        end
        syncLightingState()
    end

    local function applyMuteAudio(enabled)
        state.muteAudio = enabled == true
        if state.muteAudio then
            local function muteOne(inst)
                if inst:IsA("Sound") then
                    pcall(function()
                        if mutedSounds[inst] == nil then
                            mutedSounds[inst] = inst.Volume
                        end
                        inst.Volume = 0
                    end)
                end
            end
            for _, inst in ipairs(Workspace:GetDescendants()) do
                muteOne(inst)
            end
            for _, inst in ipairs(SoundService:GetDescendants()) do
                muteOne(inst)
            end
            if not muteConn then
                muteConn = Workspace.DescendantAdded:Connect(function(inst)
                    if state.muteAudio then
                        muteOne(inst)
                    end
                end)
            end
        else
            if muteConn then
                pcall(function()
                    muteConn:Disconnect()
                end)
                muteConn = nil
            end
            for inst, vol in pairs(mutedSounds) do
                if inst and inst.Parent then
                    pcall(function()
                        inst.Volume = vol
                    end)
                end
            end
            mutedSounds = newWeakKeyTable()
        end
    end

    local function applyUnlockZoom(enabled)
        state.unlockZoom = enabled == true
        if not LocalPlayer then
            return
        end
        if state.unlockZoom then
            if savedMaxZoom == nil then
                savedMaxZoom = LocalPlayer.CameraMaxZoomDistance
            end
            pcall(function()
                LocalPlayer.CameraMaxZoomDistance = 10000
            end)
        elseif savedMaxZoom ~= nil then
            pcall(function()
                LocalPlayer.CameraMaxZoomDistance = savedMaxZoom
            end)
            savedMaxZoom = nil
        end
    end

    local function disconnectSpectateCharConn()
        if spectateCharConn then
            pcall(function()
                spectateCharConn:Disconnect()
            end)
            spectateCharConn = nil
        end
    end

    local function fixCamera()
        disconnectSpectateCharConn()
        state.spectateTarget = nil
        local cam = Workspace.CurrentCamera
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if cam then
            cam.CameraType = Enum.CameraType.Custom
            if hum then
                cam.CameraSubject = hum
            end
        end
    end

    local function spectatePlayer(playerName)
        disconnectSpectateCharConn()
        if type(playerName) ~= "string" or #playerName == 0 then
            fixCamera()
            return false
        end
        local target = Players:FindFirstChild(playerName)
        if not target then
            fixCamera()
            return false
        end

        state.spectateTarget = playerName
        spectateCharConn = target.CharacterAdded:Connect(function(newChar)
            task.spawn(function()
                local newHum = newChar:FindFirstChildOfClass("Humanoid") or newChar:WaitForChild("Humanoid", 5)
                if newHum and state.running and state.spectateTarget == playerName then
                    local cam = Workspace.CurrentCamera
                    if cam then
                        cam.CameraType = Enum.CameraType.Custom
                        cam.CameraSubject = newHum
                    end
                end
            end)
        end)

        local hum = target.Character and target.Character:FindFirstChildOfClass("Humanoid")
        local cam = Workspace.CurrentCamera
        if hum and cam then
            cam.CameraType = Enum.CameraType.Custom
            cam.CameraSubject = hum
            return true
        end
        return false
    end

    local function restoreNoclipParts()
        for part in pairs(noclipParts) do
            if part and part.Parent then
                pcall(function()
                    part.CanCollide = true
                end)
            end
        end
        noclipParts = newWeakKeyTable()
        noclipWasOn = false
    end

    local function restoreInstantPrompts()
        for prompt, origHold in pairs(savedPromptHold) do
            if prompt and prompt.Parent then
                pcall(function()
                    prompt.HoldDuration = origHold
                end)
            end
        end
        savedPromptHold = newWeakKeyTable()
    end

    local function formatUpdatesRichText()
        local appName = escapeRichText(buildInfo.app or "Universal")
        local verStr = escapeRichText(buildInfo.version or "dev")
        local commitStr = escapeRichText(buildInfo.commit or "dev")
        local builtAtStr = escapeRichText(buildInfo.builtAt or "local")
        local lines = {
            string.format('<font color="#F5B82E"><b>%s %s</b></font> (%s)', appName, verStr, commitStr),
            string.format('Built: %s | GitHub: %s', builtAtStr, updateStatusText),
        }
        local logList = type(buildInfo.changelog) == "table" and buildInfo.changelog or {}
        if #logList > 0 then
            table.insert(lines, '<font color="#9CA3AF">Recent Changes:</font>')
            local limit = math.min(#logList, 6)
            for i = 1, limit do
                local item = logList[i]
                if type(item) == "table" then
                    local h = escapeRichText(item.hash or "")
                    local d = escapeRichText(item.date or "")
                    local m = escapeRichText(item.message or "")
                    if #m > 58 then
                        m = string.sub(m, 1, 55) .. "..."
                    end
                    table.insert(lines, string.format('<font color="#60A5FA">%s</font> %s - %s', h, d, m))
                end
            end
        end
        return table.concat(lines, "\n")
    end

    local function clearFlyInstances()
        if flyBodyVel then
            pcall(function()
                flyBodyVel:Destroy()
            end)
            flyBodyVel = nil
        end
        if flyBodyGyro then
            pcall(function()
                flyBodyGyro:Destroy()
            end)
            flyBodyGyro = nil
        end
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum and hum.PlatformStand then
            hum.PlatformStand = false
        end
    end

    local function updateFly(hum, root)
        if not state.fly or not root or not hum then
            if flyBodyVel ~= nil or flyBodyGyro ~= nil then
                clearFlyInstances()
            end
            return
        end
        local cam = Workspace.CurrentCamera
        if not cam then
            return
        end

        if not flyBodyGyro or flyBodyGyro.Parent ~= root then
            clearFlyInstances()
            local gyro = Instance.new("BodyGyro")
            gyro.P = 9e4
            gyro.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
            gyro.CFrame = root.CFrame
            gyro.Parent = root
            flyBodyGyro = gyro

            local bv = Instance.new("BodyVelocity")
            bv.MaxForce = Vector3.new(9e9, 9e9, 9e9)
            bv.Velocity = Vector3.zero
            bv.Parent = root
            flyBodyVel = bv
        end

        hum.PlatformStand = true
        flyBodyGyro.CFrame = cam.CFrame

        local moveVec = Vector3.zero
        if UserInputService:IsKeyDown(Enum.KeyCode.W) then
            moveVec = moveVec + cam.CFrame.LookVector
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.S) then
            moveVec = moveVec - cam.CFrame.LookVector
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.A) then
            moveVec = moveVec - cam.CFrame.RightVector
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.D) then
            moveVec = moveVec + cam.CFrame.RightVector
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.Space) then
            moveVec = moveVec + Vector3.new(0, 1, 0)
        end
        if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then
            moveVec = moveVec - Vector3.new(0, 1, 0)
        end

        if moveVec.Magnitude < 0.05 and hum.MoveDirection.Magnitude > 0.05 then
            local flatForward = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
            local flatRight = Vector3.new(cam.CFrame.RightVector.X, 0, cam.CFrame.RightVector.Z)
            local forwardDot = flatForward.Magnitude > 0.01 and flatForward.Unit:Dot(hum.MoveDirection) or 0
            local rightDot = flatRight.Magnitude > 0.01 and flatRight.Unit:Dot(hum.MoveDirection) or 0
            moveVec = (cam.CFrame.LookVector * forwardDot) + (cam.CFrame.RightVector * rightDot)
        end

        if moveVec.Magnitude > 0.05 then
            flyBodyVel.Velocity = moveVec.Unit * state.flyVal
        else
            flyBodyVel.Velocity = Vector3.zero
        end
    end

    local function formatGameInfoText()
        local info = staticGameInfo
        local spy = Dumper and Dumper.getSpyStats() or { enabled = false, seen = 0, logged = 0, unique = 0, c2s = 0, s2c = 0 }
        local guardStat = (Dumper and Dumper.getGuardStatus) and Dumper.getGuardStatus() or nil
        local guardText = guardStat and (guardStat.enabled and "Armed" or "Off") or "N/A"
        local shortJob = state.streamerMode
            and "HIDDEN"
            or (#tostring(info.jobId) > 16 and (string.sub(tostring(info.jobId), 1, 16) .. "...") or tostring(info.jobId))
        local rawText = string.format(
            "Game: %s\nPlaceId: %d | GameId: %d | Ver: v%d (%s)\nJobId: %s | Players: %d\nExecutor: %s\nSpy: %s (C->S:%d | S->C:%d | Log:%d)\nDump Dir: %s",
            tostring(info.gameName),
            info.placeId,
            info.gameId,
            tonumber(info.placeVersion or game.PlaceVersion) or 0,
            guardText,
            shortJob,
            #Players:GetPlayers(),
            tostring(info.executor),
            spy.enabled and "ACTIVE" or "OFF",
            tonumber(spy.c2s) or 0,
            tonumber(spy.s2c) or 0,
            spy.logged,
            tostring(info.dumpDir)
        )
        return state.streamerMode and maskLocalName(rawText) or rawText
    end

    -- ================= UI CONSTRUCTION =================
    local uTab = hub:addTab("Universal", "globe", "Inspector, Movement, Visuals, Server & Safety")
    if not uTab then
        return nil
    end

    local inspBox = hub:addLeftGroupbox(uTab, "Game Inspector & Dumper", "database")
    local infoLabel = nil
    if inspBox then
        inspBox:AddButton({
            Text = "Run Full Game Dump",
            Func = function()
                if not Dumper then
                    hub:notify("Universal Dumper", "Dumper module unavailable", 4, "alert-triangle")
                    return
                end
                if Dumper.isDumping() then
                    hub:notify("Universal Dumper", "Dump is already running", 3, "info")
                    return
                end
                hub:notify("Universal Dumper", "Starting Root-of-Everything Dump v3...", 3, "database")
                task.spawn(function()
                    local ok, outOrErr = Dumper.runFullDump(function(stepMsg)
                        if infoLabel and type(infoLabel.SetText) == "function" then
                            pcall(infoLabel.SetText, infoLabel, "Dumper v3: " .. tostring(stepMsg))
                        end
                    end)
                    if infoLabel and type(infoLabel.SetText) == "function" then
                        pcall(infoLabel.SetText, infoLabel, formatGameInfoText())
                    end
                    hub:notify(
                        "Universal Dumper",
                        ok and ("Saved v3 dump to " .. tostring(outOrErr)) or ("Dump failed: " .. tostring(outOrErr)),
                        6,
                        ok and "check" or "alert-triangle"
                    )
                end)
            end,
        })

        inspBox:AddToggle("u_remote_spy", {
            Text = "Remote Spy (C->S + S->C)",
            Default = false,
            Tooltip = "Log outgoing FireServer/InvokeServer and incoming OnClientEvent safely without touching _G",
            Callback = function(val)
                if not Dumper then
                    return
                end
                local ok, msg = Dumper.setSpyEnabled(val == true)
                hub:notify("Remote Spy", msg, 3, ok and "radio" or "alert-triangle")
            end,
        })

        inspBox:AddButton({
            Text = "Flush Spy Log",
            Func = function()
                if not Dumper then
                    return
                end
                local ok, outPath = Dumper.flushSpy()
                hub:notify(
                    "Remote Spy",
                    ok and ("Saved " .. tostring(outPath)) or "Failed to write RemoteSpy.json",
                    4,
                    ok and "check" or "alert-triangle"
                )
            end,
        })

        if type(inspBox.AddDivider) == "function" then
            inspBox:AddDivider("Game Info")
        end
        infoLabel = inspBox:AddLabel({
            Text = formatGameInfoText(),
            DoesWrap = true,
        })

        pro.deltaKey = attachDeltaKeySection(hub, inspBox, opts)
        attachUpdateGuardControls(hub, inspBox, Dumper, opts)

        inspBox:AddButton({
            Text = "Copy PlaceId",
            Func = function()
                local ok = copyText(game.PlaceId)
                hub:notify("Clipboard", ok and ("Copied PlaceId: " .. tostring(game.PlaceId)) or "Clipboard unavailable", 2, "copy")
            end,
        })
        inspBox:AddButton({
            Text = "Copy GameId",
            Func = function()
                local ok = copyText(game.GameId)
                hub:notify("Clipboard", ok and ("Copied GameId: " .. tostring(game.GameId)) or "Clipboard unavailable", 2, "copy")
            end,
        })
        if opts.compactForGameHub ~= true then
            inspBox:AddButton({
                Text = "Copy JobId",
                Func = function()
                    local ok = copyText(game.JobId)
                    hub:notify("Clipboard", ok and "Copied JobId" or "Clipboard unavailable", 2, "copy")
                end,
            })
        end
        inspBox:AddButton({
            Text = "Export Console Logs",
            Func = function()
                exportConsoleLogs(hub)
            end,
        })
    end

    local moveTabbox = hub:addLeftTabbox(uTab, "Movement & Safety")
    local moveTab = moveTabbox and moveTabbox:AddTab("Move")
    local wpTab = moveTabbox and moveTabbox:AddTab("Points")
    local safetyTab = moveTabbox and moveTabbox:AddTab("Safety")

    if moveTab then
        local speedToggle = moveTab:AddToggle("u_speed", {
            Text = "Speed",
            Default = false,
            Callback = function(val)
                state.speed = val == true
                if not state.speed then
                    restoreWalkSpeed()
                end
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        local speedDep = hub:addDependencyBox(moveTab)
        if speedDep then
            speedDep:AddSlider("u_speed_v", {
                Text = "WalkSpeed",
                Default = 24,
                Min = 16,
                Max = 200,
                Rounding = 0,
                Suffix = " ws",
                Callback = function(val)
                    state.speedVal = tonumber(val) or 24
                end,
            })
            if speedToggle and type(speedDep.SetupDependencies) == "function" then
                speedDep:SetupDependencies({ { speedToggle, true } })
            end
        end

        local jumpToggle = moveTab:AddToggle("u_jump", {
            Text = "JumpPower",
            Default = false,
            Callback = function(val)
                state.jump = val == true
                if not state.jump then
                    restoreJumpPower()
                end
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        local jumpDep = hub:addDependencyBox(moveTab)
        if jumpDep then
            jumpDep:AddSlider("u_jump_v", {
                Text = "JumpPower",
                Default = 65,
                Min = 50,
                Max = 250,
                Rounding = 0,
                Suffix = " jp",
                Callback = function(val)
                    state.jumpVal = tonumber(val) or 65
                end,
            })
            if jumpToggle and type(jumpDep.SetupDependencies) == "function" then
                jumpDep:SetupDependencies({ { jumpToggle, true } })
            end
        end

        local flyToggle = moveTab:AddToggle("u_fly", {
            Text = "Fly",
            Default = false,
            Callback = function(val)
                state.fly = val == true
                if not state.fly then
                    clearFlyInstances()
                end
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        local flyDep = hub:addDependencyBox(moveTab)
        if flyDep then
            flyDep:AddSlider("u_fly_v", {
                Text = "FlySpeed",
                Default = 50,
                Min = 20,
                Max = 200,
                Rounding = 0,
                Suffix = " spd",
                Callback = function(val)
                    state.flyVal = tonumber(val) or 50
                end,
            })
            if flyToggle and type(flyDep.SetupDependencies) == "function" then
                flyDep:SetupDependencies({ { flyToggle, true } })
            end
        end

        moveTab:AddToggle("u_noclip", {
            Text = "Noclip",
            Default = false,
            Callback = function(val)
                state.noclip = val == true
                liveNoclipActive = state.noclip
                _G.GenesisUniversalNoclip = liveNoclipActive
                if not state.noclip then
                    restoreNoclipParts()
                end
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        moveTab:AddToggle("u_infjump", {
            Text = "Infinite Jump",
            Default = false,
            Callback = function(val)
                state.infJump = val == true
            end,
        })
        moveTab:AddToggle("u_instant_prompt", {
            Text = "Instant ProximityPrompt",
            Default = false,
            Tooltip = "Set HoldDuration to 0 on shown ProximityPrompts and restore when disabled",
            Callback = function(val)
                state.instantPrompt = val == true
                if not state.instantPrompt then
                    restoreInstantPrompts()
                end
            end,
        })
        local reachToggle = moveTab:AddToggle("u_prompt_reach", {
            Text = "Extended Prompt Reach",
            Default = false,
            Tooltip = "Scale ProximityPrompt MaxActivationDistance (1x-4x) and restore when disabled",
            Callback = function(val)
                pro.reach.setEnabled(val == true)
            end,
        })
        local reachDep = hub:addDependencyBox(moveTab)
        if reachDep then
            reachDep:AddSlider("u_prompt_reach_mult", {
                Text = "Reach Multiplier",
                Default = 2.0,
                Min = 1.0,
                Max = 4.0,
                Rounding = 1,
                Suffix = "x",
                Callback = function(val)
                    pro.reach.setMult(val)
                end,
            })
            if reachToggle and type(reachDep.SetupDependencies) == "function" then
                reachDep:SetupDependencies({ { reachToggle, true } })
            end
        end
        moveTab:AddToggle("u_click_tp", {
            Text = "Ctrl + Click TP",
            Default = false,
            Tooltip = "Hold Ctrl and left-click to teleport to cursor target (up to 500 studs)",
            Callback = function(val)
                state.clickTp = val == true
            end,
        })
        moveTab:AddToggle("u_antiafk", {
            Text = "Anti-AFK",
            Default = true,
            Callback = function(val)
                state.antiAfk = val == true
                if state.antiAfk then
                    disableCoreIdledConnections(pro.antiAfkConn)
                end
            end,
        })
        moveTab:AddButton({
            Text = "Refresh Character",
            Func = function()
                local char = LocalPlayer and LocalPlayer.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if hum then
                    hum.Health = 0
                    hub:notify("Movement", "Respawning character...", 2, "refresh-cw")
                end
            end,
        })
    end

    if wpTab then
        local wpNames = getWaypointNames(waypoints)
        state.selectedWaypoint = wpNames[1]
        wpTab:AddInput("u_wp_name", {
            Default = "",
            Text = "Waypoint Name",
            Placeholder = "e.g. Spawn / Farm",
            Callback = function(val)
                state.waypointName = tostring(val or "")
            end,
        })
        local wpDropdown = hub:addDropdown(wpTab, "u_wp_select", {
            Text = "Saved Waypoints",
            Values = wpNames,
            Default = wpNames[1],
            Multi = false,
            Callback = function(val)
                state.selectedWaypoint = val
            end,
        })

        local function refreshWpDropdown(preferName)
            local updated = getWaypointNames(waypoints)
            local pick = (preferName and waypoints[preferName]) and preferName or updated[1]
            state.selectedWaypoint = pick
            if wpDropdown and type(wpDropdown.SetValues) == "function" then
                pcall(wpDropdown.SetValues, wpDropdown, updated)
            end
            if wpDropdown and type(wpDropdown.SetValue) == "function" then
                pcall(wpDropdown.SetValue, wpDropdown, pick)
            end
        end

        wpTab:AddButton({
            Text = "Save Waypoint",
            Func = function()
                local root = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
                if not root then
                    hub:notify("Waypoints", "Character not ready", 2, "alert-triangle")
                    return
                end
                local name = string.gsub(state.waypointName or "", "^%s+", "")
                name = string.gsub(name, "%s+$", "")
                if #name == 0 then
                    name = "WP_" .. tostring(os.time() % 10000)
                end
                local p = root.Position
                waypoints[name] = {
                    x = math.floor(p.X * 100) / 100,
                    y = math.floor(p.Y * 100) / 100,
                    z = math.floor(p.Z * 100) / 100,
                }
                saveWaypoints(waypoints)
                refreshWpDropdown(name)
                hub:notify("Waypoints", "Saved waypoint: " .. name, 2, "map-pin")
            end,
        })
        wpTab:AddButton({
            Text = "TP to Waypoint",
            Func = function()
                local wp = state.selectedWaypoint and waypoints[state.selectedWaypoint]
                local root = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
                if wp and root then
                    root.CFrame = CFrame.new(tonumber(wp.x) or 0, (tonumber(wp.y) or 0) + 2, tonumber(wp.z) or 0)
                    hub:notify("Waypoints", "Teleported to " .. tostring(state.selectedWaypoint), 2, "navigation")
                else
                    hub:notify("Waypoints", "Select a saved waypoint first", 2, "info")
                end
            end,
        })
        wpTab:AddButton({
            Text = "Delete Waypoint",
            Risky = true,
            Func = function()
                local target = state.selectedWaypoint
                if target and waypoints[target] then
                    waypoints[target] = nil
                    saveWaypoints(waypoints)
                    refreshWpDropdown(nil)
                    hub:notify("Waypoints", "Deleted waypoint: " .. tostring(target), 2, "trash-2")
                end
            end,
        })
    end

    if safetyTab then
        safetyTab:AddToggle("u_antivoid", {
            Text = "Anti-Void",
            Default = false,
            Tooltip = "Automatically return to last grounded position if falling below Y = -80",
            Callback = function(val)
                state.antiVoid = val == true
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        safetyTab:AddToggle("u_antifling", {
            Text = "Anti-Fling",
            Default = false,
            Tooltip = "Clamp abnormal fling velocity and disable other players' collisions",
            Callback = function(val)
                state.antiFling = val == true
                if pro.syncMovementSteppedConnection then
                    pro.syncMovementSteppedConnection()
                end
            end,
        })
        pro.antiSit = attachAntiSit(safetyTab, state)
    end

    local updatesBox = hub:addRightGroupbox(uTab, "Updates & Changelog", "history")
    local updatesLabel = nil
    if updatesBox then
        updatesLabel = enableRichText(updatesBox:AddLabel({
            Text = formatUpdatesRichText(),
            DoesWrap = true,
        }))

        local function refreshUpdatesLabel()
            if updatesLabel and type(updatesLabel.SetText) == "function" then
                pcall(updatesLabel.SetText, updatesLabel, formatUpdatesRichText())
            end
        end

        hub:addPairedButtons(updatesBox, {
            Text = "Check GitHub Updates",
            Func = function()
                if checkingUpdates then
                    hub:notify("Updates", "Already checking GitHub...", 2, "clock")
                    return
                end
                checkingUpdates = true
                updateStatusText = '<font color="#F5B82E">Checking...</font>'
                refreshUpdatesLabel()
                task.spawn(function()
                    local repo = tostring(buildInfo.repo or "vxmpie/Genesis")
                    local branch = tostring(buildInfo.branch or "main")
                    local apiUrl = string.format("https://api.github.com/repos/%s/commits/%s", repo, branch)
                    local ok, bodyOrErr = fetchUrlText(apiUrl, { ["User-Agent"] = "GenesisHub" })
                    if ok then
                        local okDec, data = pcall(function()
                            return HttpService:JSONDecode(bodyOrErr)
                        end)
                        local fullSha = (okDec and type(data) == "table" and type(data.sha) == "string") and data.sha or nil
                        if fullSha and #fullSha >= 7 then
                            local remoteShort = string.sub(fullSha, 1, 7)
                            local localShort = string.sub(tostring(buildInfo.commit or "dev"), 1, 7)
                            if string.lower(remoteShort) == string.lower(localShort) then
                                updateStatusText = string.format('<font color="#4ADE80">Up to date (%s)</font>', remoteShort)
                                hub:notify("Updates", "Up to date (" .. remoteShort .. ")", 3, "check")
                            else
                                updateStatusText = string.format('<font color="#F5B82E">Update available (%s -> %s)</font>', escapeRichText(localShort), remoteShort)
                                hub:notify("Updates", string.format("New commit available: %s -> %s", localShort, remoteShort), 5, "download")
                            end
                        else
                            updateStatusText = '<font color="#F87171">Invalid GitHub response</font>'
                            hub:notify("Updates", "Failed to parse GitHub commit response", 4, "alert-triangle")
                        end
                    else
                        updateStatusText = '<font color="#F87171">Check failed</font>'
                        hub:notify("Updates", "GitHub check failed: " .. tostring(bodyOrErr), 4, "alert-triangle")
                    end
                    refreshUpdatesLabel()
                    checkingUpdates = false
                end)
            end,
        }, {
            Text = "Hot-Reload Latest",
            Func = function()
                if reloadingLatest then
                    hub:notify("Hot-Reload", "Reload already in progress...", 2, "clock")
                    return
                end
                reloadingLatest = true
                hub:notify("Hot-Reload", "Fetching latest loader...", 3, "refresh-cw")
                task.spawn(function()
                    local repo = tostring(buildInfo.repo or "vxmpie/Genesis")
                    local branch = tostring(buildInfo.branch or "main")
                    local apiUrl = string.format("https://api.github.com/repos/%s/commits/%s?t=%d", repo, branch, os.time())
                    local okApi, apiBody = fetchUrlText(apiUrl, {
                        ["User-Agent"] = "GenesisHub",
                        ["Accept"] = "application/vnd.github+json",
                    })
                    local fullSha = nil
                    if okApi then
                        local okDec, data = pcall(function()
                            return HttpService:JSONDecode(apiBody)
                        end)
                        local sha = (okDec and type(data) == "table" and type(data.sha) == "string") and data.sha or nil
                        if sha and string.match(sha, "^[0-9a-fA-F]+$") and #sha >= 7 then
                            fullSha = sha
                        end
                    end

                    local baseUrl = tostring(buildInfo.loaderUrl or "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/loader.lua")
                    local sep = string.find(baseUrl, "?", 1, true) and "&" or "?"
                    local reloadUrl = fullSha
                        and string.format("https://raw.githubusercontent.com/%s/%s/Roblox/loader.lua?t=%d", repo, fullSha, os.time())
                        or (baseUrl .. sep .. "t=" .. tostring(os.time()))
                    local ok, bodyOrErr = fetchUrlText(reloadUrl, { ["User-Agent"] = "GenesisHub" })
                    if (not ok) and fullSha then
                        ok, bodyOrErr = fetchUrlText(baseUrl .. sep .. "t=" .. tostring(os.time()), { ["User-Agent"] = "GenesisHub" })
                    end
                    if not ok then
                        reloadingLatest = false
                        hub:notify("Hot-Reload", "Fetch failed: " .. tostring(bodyOrErr), 4, "alert-triangle")
                        return
                    end
                    local loaderFn, compileErr = loadstring(bodyOrErr)
                    if type(loaderFn) ~= "function" then
                        reloadingLatest = false
                        hub:notify("Hot-Reload", "Compile failed: " .. tostring(compileErr), 5, "alert-triangle")
                        return
                    end
                    if fullSha then
                        _G.GenesisReloadCommit = fullSha
                    end
                    hub:notify("Hot-Reload", "Compiled latest script, reloading now...", 3, "check")
                    local runOk, runErr = pcall(loaderFn)
                    reloadingLatest = false
                    if not runOk then
                        hub:notify("Hot-Reload", "Execution failed: " .. tostring(runErr), 5, "alert-triangle")
                    end
                end)
            end,
        })
    end

    local visualsTabbox = hub:addRightTabbox(uTab, "Visuals & Camera")
    local perfTab = visualsTabbox and visualsTabbox:AddTab("Visuals")
    local camTab = visualsTabbox and visualsTabbox:AddTab("Camera")

    _G.GenesisWeatherCache = _G.GenesisWeatherCache or {}
    local weatherCache = _G.GenesisWeatherCache

    local function applyNoWeather(enabled)
        state.noWeather = enabled == true
        if state.noWeather then
            pcall(function()
                local weather = Workspace:FindFirstChild("Weather")
                if weather then
                    weatherCache.weatherFolder = weather
                    weather.Parent = nil
                end
            end)
            pcall(function()
                local terrain = Workspace:FindFirstChildOfClass("Terrain") or Workspace.Terrain
                local clouds = terrain and terrain:FindFirstChildOfClass("Clouds")
                if clouds then
                    if weatherCache.cloudsEnabled == nil then
                        weatherCache.cloudsEnabled = clouds.Enabled
                    end
                    weatherCache.cloudsRef = clouds
                    clouds.Enabled = false
                end
            end)
            pcall(function()
                local season = Lighting:FindFirstChild("Season")
                if season and season:IsA("ColorCorrectionEffect") then
                    if weatherCache.seasonEnabled == nil then
                        weatherCache.seasonEnabled = season.Enabled
                    end
                    weatherCache.seasonRef = season
                    season.Enabled = false
                end
            end)
        else
            pcall(function()
                if weatherCache.weatherFolder and weatherCache.weatherFolder.Parent == nil then
                    weatherCache.weatherFolder.Parent = Workspace
                end
                weatherCache.weatherFolder = nil
            end)
            pcall(function()
                if weatherCache.cloudsRef and weatherCache.cloudsRef.Parent then
                    weatherCache.cloudsRef.Enabled = weatherCache.cloudsEnabled ~= false
                end
                weatherCache.cloudsRef = nil
                weatherCache.cloudsEnabled = nil
            end)
            pcall(function()
                if weatherCache.seasonRef and weatherCache.seasonRef.Parent then
                    weatherCache.seasonRef.Enabled = weatherCache.seasonEnabled ~= false
                end
                weatherCache.seasonRef = nil
                weatherCache.seasonEnabled = nil
            end)
        end
    end

    if perfTab then
        perfTab:AddToggle("u_lowgfx", {
            Text = "Low Graphics",
            Default = false,
            Tooltip = "Reversible low-graphics mode (shadows, particles, textures, terrain)",
            Callback = function(val)
                state.lowGfx = val == true
                if state.lowGfx then
                    applyLowGfx()
                else
                    restoreLowGfx()
                end
            end,
        })
        if opts.compactForGameHub ~= true then
            perfTab:AddToggle("u_render3d", {
                Text = "Turn Off 3D (AFK Blackscreen)",
                Default = false,
                Tooltip = "Disable 3D rendering and cap FPS to 15 with blackscreen overlay",
                Callback = function(val)
                    applyRender3d(val == true)
                end,
            })
        end
        perfTab:AddToggle("u_fullbright", {
            Text = "Fullbright & No-Fog",
            Default = false,
            Tooltip = "Reversible fullbright lighting and fog removal",
            Callback = function(val)
                applyFullbright(val == true)
            end,
        })
        perfTab:AddToggle("u_no_weather", {
            Text = "Disable Weather / Snow",
            Default = false,
            Tooltip = "Reversibly detach Workspace.Weather snow, Terrain.Clouds, and Lighting.Season",
            Callback = function(val)
                applyNoWeather(val == true)
            end,
        })
        perfTab:AddToggle("u_hide_players", {
            Text = "Hide Other Players",
            Default = false,
            Tooltip = "Continuously hide all other player characters and restore when disabled",
            Callback = function(val)
                pro.hidePlayers.apply(val == true)
            end,
        })
        perfTab:AddToggle("u_player_esp", {
            Text = "Player ESP & Nametags",
            Default = false,
            Tooltip = "Lightweight 0.5s-refreshed Highlight and distance nametag for other players",
            Callback = function(val)
                pro.esp.setEnabled(val == true)
            end,
        })
        if opts.compactForGameHub ~= true then
            hub:addDropdown(perfTab, "u_fps_cap", {
                Text = "FPS Cap",
                Values = { "Unlimited", "15", "30", "60", "120", "144", "240" },
                Default = "60",
                Multi = false,
                Callback = function(val)
                    if type(val) == "string" then
                        state.fpsCap = val
                        applyFpsCap()
                    end
                end,
            })
        end
        pro.perfExtras = attachPerfExtras(hub, perfTab, state, applyFpsCap, opts.compactForGameHub == true)
    end

    local spectateDropdown = nil
    local tpDropdown = nil

    local function refreshPlayerLists(showNotify)
        local updated = getOtherPlayerNames()
        if spectateDropdown and type(spectateDropdown.SetValues) == "function" then
            pcall(spectateDropdown.SetValues, spectateDropdown, updated)
        end
        if tpDropdown and type(tpDropdown.SetValues) == "function" then
            pcall(tpDropdown.SetValues, tpDropdown, updated)
        end

        if state.spectateTarget and not Players:FindFirstChild(state.spectateTarget) then
            fixCamera()
            if spectateDropdown and type(spectateDropdown.SetValue) == "function" then
                pcall(spectateDropdown.SetValue, spectateDropdown, nil)
            end
        end

        if not state.tpTarget or not Players:FindFirstChild(state.tpTarget) then
            state.tpTarget = updated[1]
            if tpDropdown and type(tpDropdown.SetValue) == "function" then
                pcall(tpDropdown.SetValue, tpDropdown, state.tpTarget)
            end
        end

        if showNotify then
            hub:notify("Players", string.format("Refreshed player list (%d other)", #updated), 2, "users")
        end
    end

    if camTab then
        camTab:AddSlider("u_fov", {
            Text = "FOV",
            Default = 70,
            Min = 50,
            Max = 120,
            Rounding = 0,
            Suffix = " deg",
            Callback = function(val)
                state.fov = tonumber(val) or 70
                local cam = Workspace.CurrentCamera
                if cam then
                    if savedFov == nil then
                        savedFov = cam.FieldOfView
                    end
                    cam.FieldOfView = state.fov
                end
            end,
        })
        camTab:AddToggle("u_unlock_zoom", {
            Text = "Unlock Max Zoom",
            Default = false,
            Callback = function(val)
                applyUnlockZoom(val == true)
            end,
        })
        if opts.compactForGameHub ~= true then
            local specNames = getOtherPlayerNames()
            spectateDropdown = hub:addDropdown(camTab, "u_spectate", {
                Text = "Spectate Player",
                Values = specNames,
                Default = nil,
                Multi = false,
                Searchable = true,
                Callback = function(val)
                    if type(val) == "string" and #val > 0 then
                        spectatePlayer(val)
                    end
                end,
            })
            camTab:AddButton({
                Text = "Refresh Players",
                Func = function()
                    refreshPlayerLists(true)
                end,
            })
        end
        camTab:AddButton({
            Text = "Fix Camera",
            Func = function()
                fixCamera()
                if spectateDropdown and type(spectateDropdown.SetValue) == "function" then
                    pcall(spectateDropdown.SetValue, spectateDropdown, nil)
                end
                hub:notify("Camera", "Restored camera to local player", 2, "eye")
            end,
        })
        camTab:AddToggle("u_mute_audio", {
            Text = "Mute Workspace Sounds",
            Default = false,
            Callback = function(val)
                applyMuteAudio(val == true)
            end,
        })
    end

    local socialTabbox = hub:addRightTabbox(uTab, "Server & Protection")
    local serverTab = socialTabbox and socialTabbox:AddTab("Server")
    local protectTab = socialTabbox and socialTabbox:AddTab("Protect")

    if serverTab then
        if opts.compactForGameHub ~= true then
            local playerNames = getOtherPlayerNames()
            state.tpTarget = playerNames[1]
            tpDropdown = hub:addDropdown(serverTab, "u_player_tp", {
                Text = "Player TP",
                Values = playerNames,
                Default = playerNames[1],
                Multi = false,
                Searchable = true,
                Callback = function(val)
                    state.tpTarget = val
                end,
            })
            serverTab:AddButton({
                Text = "Teleport to Player",
                Func = function()
                    local target = state.tpTarget and Players:FindFirstChild(state.tpTarget)
                    local targetRoot = target and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
                    local myRoot = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
                    if targetRoot and myRoot then
                        myRoot.CFrame = targetRoot.CFrame + Vector3.new(0, 3, 0)
                        hub:notify("Players", "Teleported to " .. tostring(state.tpTarget), 2, "navigation")
                    else
                        hub:notify("Players", "Target player not found", 2, "alert-triangle")
                    end
                end,
            })
            serverTab:AddButton({
                Text = "Refresh Players",
                Func = function()
                    refreshPlayerLists(true)
                end,
            })
        end

        if type(serverTab.AddDivider) == "function" then
            serverTab:AddDivider("Server Telemetry")
        end
        pro.telemetryLabel = serverTab:AddLabel({
            Text = "Ping: --ms | FPS: -- | Players: 0/0",
            DoesWrap = true,
        })
        hub:addPairedButtons(serverTab, {
            Text = "Copy JobId",
            Func = function()
                local ok = copyText(game.JobId)
                hub:notify("Server", ok and "Copied JobId" or "Clipboard unavailable", 2, "copy")
            end,
        }, {
            Text = "Join Script",
            Func = function()
                local ok = copyText(buildJoinScript(game.PlaceId, game.JobId))
                hub:notify("Server", ok and "Copied Lua Join Script" or "Clipboard unavailable", 2, "copy")
            end,
        })
        serverTab:AddInput("u_job_id", {
            Default = "",
            Text = "Join JobId",
            Placeholder = "Paste JobId here",
            Callback = function(val)
                state.joinJobId = tostring(val or "")
            end,
        })
        serverTab:AddButton({
            Text = "Join JobId",
            Func = function()
                local jid = string.gsub(state.joinJobId or "", "%s+", "")
                if #jid == 0 then
                    hub:notify("Server", "Enter a JobId first", 2, "info")
                    return
                end
                hub:notify("Server", "Joining instance...", 3, "server")
                _G.GenesisIntentionalTeleportAt = os.clock()
                pcall(function()
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, jid, LocalPlayer)
                end)
            end,
        })
        if opts.compactForGameHub ~= true then
            attachSmartHop(hub, serverTab, state)
        end
    end

    if protectTab then
        if opts.compactForGameHub ~= true then
            protectTab:AddToggle("u_staff_detect", {
                Text = "Staff / Mod Detector",
                Default = false,
                Tooltip = "Alert if the game creator or high-rank group staff (Rank >= 100) joins",
                Callback = function(val)
                    state.staffDetect = val == true
                    scanAllStaff(true)
                end,
            })
            protectTab:AddToggle("u_staff_autoleave", {
                Text = "Auto-Leave on Staff",
                Default = false,
                Risky = true,
                Tooltip = "Immediately disconnect if staff is detected while Staff Detector is active",
                Callback = function(val)
                    state.staffAutoLeave = val == true
                    if state.staffAutoLeave and state.staffDetect then
                        scanAllStaff(true)
                    end
                end,
            })
        end
        if opts.compactForGameHub ~= true then
            protectTab:AddToggle("u_auto_rejoin", {
                Text = "Auto-Rejoin on Disconnect",
                Default = false,
                Tooltip = "Automatically retry TeleportService:Teleport on Roblox disconnect error (skipped on Staff Auto-Leave)",
                Callback = function(val)
                    state.autoRejoin = val == true
                end,
            })
        end
        if opts.compactForGameHub ~= true then
            staffStatusLabel = enableRichText(protectTab:AddLabel({
                Text = formatStaffStatusText(),
                DoesWrap = true,
            }))

            if type(protectTab.AddDivider) == "function" then
                protectTab:AddDivider("Streamer / Privacy")
            end
            protectTab:AddToggle("u_streamer_mode", {
                Text = "Streamer / Privacy Mode",
                Default = false,
                Tooltip = "Mask username, JobId, and sensitive telemetry fields",
                Callback = function(val)
                    state.streamerMode = val == true
                    if type(hub.setPrivacyMode) == "function" then
                        hub:setPrivacyMode(state.streamerMode)
                    end
                    if infoLabel and type(infoLabel.SetText) == "function" then
                        local nextInfo = formatGameInfoText()
                        lastInfoText = nextInfo
                        pcall(infoLabel.SetText, infoLabel, nextInfo)
                    end
                end,
            })
        end
        protectTab:AddToggle("u_panic_hide", {
            Text = "Panic Hide UI",
            Default = false,
            Tooltip = "Hide both MainFrame and floating button immediately",
            Callback = function(val)
                state.panicHide = val == true
                if type(hub.setPanicHidden) == "function" then
                    hub:setPanicHidden(state.panicHide)
                end
            end,
        })
        if type(protectTab.AddDivider) == "function" then
            protectTab:AddDivider("Chat Monitor")
        end
        pro.chatSpy = attachChatSpy(hub, protectTab, state)
    end

    -- ================= RUNTIME LOOPS =================
    if LocalPlayer then
        if state.antiAfk then
            disableCoreIdledConnections(nil)
        end
        pro.antiAfkConn = LocalPlayer.Idled:Connect(function()
            if state.antiAfk then
                local now = os.clock()
                if _G.GenesisAntiAfkHandled and (now - _G.GenesisAntiAfkHandled) < 2 then
                    return
                end
                _G.GenesisAntiAfkHandled = now
                performAntiAfkPulse(false, opts.skipTimerResetPulse == true)
            end
        end)
        table.insert(connections, pro.antiAfkConn)

        pro.antiAfkHeartbeat = task.spawn(function()
            while state.running do
                local waitSec = math.random(60, 95)
                local elapsed = 0
                while state.running and elapsed < waitSec do
                    task.wait(5)
                    elapsed = elapsed + 5
                end
                if not state.running then
                    break
                end
                if state.antiAfk then
                    _G.GenesisAntiAfkHandled = os.clock()
                    performAntiAfkPulse(true, opts.skipTimerResetPulse == true)
                end
            end
        end)

        table.insert(connections, LocalPlayer.CharacterAdded:Connect(function(char)
            bindLocalCharacter(char)
            task.spawn(function()
                task.wait(0.1)
                if state.running then
                    captureCharacterDefaults(char)
                end
            end)
        end))
    end

    table.insert(connections, Players.PlayerAdded:Connect(function(plr)
        refreshPlayerLists(false)
        pro.hidePlayers.onPlayerAdded(plr)
        if state.staffDetect then
            task.spawn(function()
                checkPlayerStaff(plr, true)
            end)
        end
    end))

    table.insert(connections, Players.PlayerRemoving:Connect(function(plr)
        pro.hidePlayers.onPlayerRemoving(plr)
        pro.esp.onPlayerRemoving(plr)
        if state.spectateTarget == plr.Name then
            fixCamera()
            if spectateDropdown and type(spectateDropdown.SetValue) == "function" then
                pcall(spectateDropdown.SetValue, spectateDropdown, nil)
            end
        end
        if detectedStaff[plr.Name] then
            detectedStaff[plr.Name] = nil
            updateStaffLabel()
        end
        task.defer(function()
            if state.running then
                refreshPlayerLists(false)
            end
        end)
    end))

    table.insert(connections, UserInputService.JumpRequest:Connect(function()
        if not state.infJump then
            return
        end
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end))

    local okPrompt, promptConn = pcall(function()
        return ProximityPromptService.PromptShown:Connect(function(prompt)
            if not state.running then
                return
            end
            if prompt and prompt:IsA("ProximityPrompt") then
                if state.instantPrompt then
                    pcall(function()
                        if savedPromptHold[prompt] == nil then
                            savedPromptHold[prompt] = prompt.HoldDuration
                        end
                        prompt.HoldDuration = 0
                    end)
                end
                if state.promptReach then
                    pro.reach.applyToPrompt(prompt)
                end
            end
        end)
    end)
    if okPrompt and promptConn then
        table.insert(connections, promptConn)
    end

    table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
        if gameProcessed or not state.running or not state.clickTp then
            return
        end
        if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
            return
        end
        if not (UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)) then
            return
        end
        local cam = Workspace.CurrentCamera
        local char = LocalPlayer and LocalPlayer.Character
        local root = char and char:FindFirstChild("HumanoidRootPart")
        if not cam or not char or not root then
            return
        end
        local mousePos = UserInputService:GetMouseLocation()
        local unitRay = cam:ViewportPointToRay(mousePos.X, mousePos.Y)
        local rayParams = RaycastParams.new()
        rayParams.FilterType = Enum.RaycastFilterType.Exclude
        rayParams.FilterDescendantsInstances = { char }
        local hit = Workspace:Raycast(unitRay.Origin, unitRay.Direction * 500, rayParams)
        if hit and hit.Position then
            root.CFrame = CFrame.new(hit.Position + Vector3.new(0, 3.2, 0))
        end
    end))

    local function triggerAutoRejoin(reason)
        if not state.running or state.autoRejoin ~= true then
            return
        end
        if _G.GenesisIntentionalLeave == true or _G.GenesisRejoining == true or staffKickTriggered == true then
            return
        end
        _G.GenesisRejoining = true
        local cleanReason = tostring(reason or "Connection lost")
        appendRejoinHistory({
            source = "UNIVERSAL_REJOIN",
            reason = cleanReason,
        })
        task.spawn(function()
            task.wait(1.5)
            for attempt = 1, 4 do
                _G.GenesisIntentionalTeleportAt = os.clock()
                pcall(function()
                    TeleportService:Teleport(game.PlaceId, LocalPlayer)
                end)
                task.wait(2.0 * attempt)
            end
            _G.GenesisRejoining = false
        end)
    end

    pcall(function()
        local getter = getthreadidentity or getidentity or get_thread_identity or (syn and syn.get_thread_identity)
        local curId = nil
        if type(getter) == "function" then
            local okId, id = pcall(getter)
            if okId and type(id) == "number" then
                curId = id
            end
        end
        if curId and curId >= 8 then
            return
        end
        local setter = setthreadidentity or setidentity or set_thread_identity or (syn and syn.set_thread_identity)
        if type(setter) == "function" then
            for _, target in ipairs({ 8, 7, 4 }) do
                if pcall(setter, target) then
                    break
                end
            end
        end
    end)
    local okErrMsg, errMsgConn = pcall(function()
        return GuiService.ErrorMessageChanged:Connect(function(errMsg)
            if type(errMsg) ~= "string" or #errMsg == 0 then
                return
            end
            if string.find(errMsg, "DisconnectClientInitiated", 1, true) or isIntentionalTeleportWindow() then
                return
            end
            triggerAutoRejoin("GuiService Error: " .. errMsg)
        end)
    end)
    if okErrMsg and errMsgConn then
        table.insert(connections, errMsgConn)
    end

    local okPromptGui, promptGuiConn = pcall(function()
        local promptGui = CoreGui:FindFirstChild("RobloxPromptGui")
        local promptOverlay = promptGui and promptGui:FindFirstChild("promptOverlay")
        if not promptOverlay then
            return nil
        end
        return promptOverlay.ChildAdded:Connect(function(child)
            if child and child.Name == "ErrorPrompt" then
                if isIntentionalTeleportWindow() then
                    return
                end
                task.wait(0.25)
                if isIntentionalTeleportWindow() then
                    return
                end
                local detail = extractErrorPromptReason(child)
                triggerAutoRejoin("Roblox ErrorPrompt: " .. detail)
            end
        end)
    end)
    if okPromptGui and promptGuiConn then
        table.insert(connections, promptGuiConn)
    end

    local onTiming = type(opts.onTiming) == "function" and opts.onTiming or nil

    pro.onMovementStepped = function()
        if not state.running or steppedPaused then
            if pro.syncMovementSteppedConnection then
                pro.syncMovementSteppedConnection()
            end
            return
        end

        local extWalking, extSpeed = isExternalWalkActive()
        if not state.speed
            and not state.jump
            and not state.antiVoid
            and not state.antiFling
            and not state.fly
            and not state.noclip
            and not noclipWasOn
            and not extWalking
            and flyBodyVel == nil
            and flyBodyGyro == nil
        then
            if type(opts.isExternalWalk) ~= "function" and pro.syncMovementSteppedConnection then
                pro.syncMovementSteppedConnection()
            end
            return
        end

        local t0 = onTiming and os.clock() or 0

        local char = LocalPlayer and LocalPlayer.Character
        if char ~= localChar then
            bindLocalCharacter(char)
        end
        if not localChar then
            if flyBodyVel ~= nil or flyBodyGyro ~= nil then
                clearFlyInstances()
            end
            if onTiming then
                onTiming("universal_stepped", os.clock() - t0)
            end
            return
        end

        local hum = localHum
        if not hum or not hum.Parent then
            hum = localChar:FindFirstChildOfClass("Humanoid")
            localHum = hum
        end
        local root = localRoot
        if not root or not root.Parent then
            root = localChar:FindFirstChild("HumanoidRootPart")
            localRoot = root
        end

        local now = os.clock()
        if (now - lastAuxStepAt) >= 0.10 then
            lastAuxStepAt = now
            if hum then
                if extWalking then
                    local baseSpd = state.speed and state.speedVal or defaultWalkSpeed
                    local targetSpd = math.max(baseSpd, extSpeed)
                    if math.abs(hum.WalkSpeed - targetSpd) > 0.05 then
                        hum.WalkSpeed = targetSpd
                    end
                elseif state.speed then
                    if math.abs(hum.WalkSpeed - state.speedVal) > 0.05 then
                        hum.WalkSpeed = state.speedVal
                    end
                end

                if state.jump then
                    if hum.UseJumpPower then
                        if math.abs(hum.JumpPower - state.jumpVal) > 0.05 then
                            hum.JumpPower = state.jumpVal
                        end
                    else
                        local targetJumpHeight = math.max(7.2, state.jumpVal * 0.144)
                        if math.abs(hum.JumpHeight - targetJumpHeight) > 0.05 then
                            hum.JumpHeight = targetJumpHeight
                        end
                    end
                end

                if state.antiVoid and root then
                    if hum.FloorMaterial ~= Enum.Material.Air and root.Position.Y > -40 then
                        lastSafeCFrame = root.CFrame
                    elseif root.Position.Y < -80 and lastSafeCFrame then
                        root.CFrame = lastSafeCFrame + Vector3.new(0, 3, 0)
                        root.AssemblyLinearVelocity = Vector3.zero
                        root.AssemblyAngularVelocity = Vector3.zero
                    end
                end
            end

            if state.antiFling and root then
                if root.AssemblyLinearVelocity.Magnitude > 180 then
                    root.AssemblyLinearVelocity = Vector3.zero
                end
                if root.AssemblyAngularVelocity.Magnitude > 40 then
                    root.AssemblyAngularVelocity = Vector3.zero
                end
            end
        end

        updateFly(hum, root)

        if state.noclip then
            noclipWasOn = true
            for part in pairs(localCharParts) do
                if part and part.Parent then
                    if part.CanCollide then
                        part.CanCollide = false
                    end
                    noclipParts[part] = true
                else
                    localCharParts[part] = nil
                end
            end
        elseif noclipWasOn then
            restoreNoclipParts()
            if pro.syncMovementSteppedConnection then
                pro.syncMovementSteppedConnection()
            end
        end

        if onTiming then
            onTiming("universal_stepped", os.clock() - t0)
        end
    end

    pro.syncMovementSteppedConnection = function()
        local needStepped = state.running
            and (not steppedPaused)
            and (
                state.speed == true
                or state.jump == true
                or state.fly == true
                or state.noclip == true
                or state.antiVoid == true
                or state.antiFling == true
                or noclipWasOn == true
                or flyBodyVel ~= nil
                or flyBodyGyro ~= nil
                or type(opts.isExternalWalk) == "function"
            )
        if needStepped then
            if not pro.movementSteppedConn then
                pro.movementSteppedConn = RunService.Stepped:Connect(pro.onMovementStepped)
            end
        elseif pro.movementSteppedConn then
            pcall(function()
                pro.movementSteppedConn:Disconnect()
            end)
            pro.movementSteppedConn = nil
        end
    end

    pro.syncMovementSteppedConnection()

    local hostGetFps = type(opts.getFps) == "function" and opts.getFps or nil
    if not hostGetFps then
        table.insert(connections, RunService.RenderStepped:Connect(function(dt)
            if type(dt) == "number" and dt > 0.0001 then
                pro.fpsSample = (pro.fpsSample * 0.9) + ((1 / dt) * 0.1)
            end
        end))
    end

    task.spawn(function()
        local lastFullbrightAt = 0
        local lastAntiFlingScanAt = 0
        while state.running do
            pcall(function()
            local visible = type(hub.isVisible) ~= "function" or hub:isVisible()
            local isUniversalActive = (type(hub.getActiveTabName) ~= "function") or (hub:getActiveTabName() == "Universal")
            if visible and isUniversalActive and infoLabel and type(infoLabel.SetText) == "function" then
                local nextInfo = formatGameInfoText()
                if nextInfo ~= lastInfoText then
                    lastInfoText = nextInfo
                    pcall(infoLabel.SetText, infoLabel, nextInfo)
                end
            end
            if visible and isUniversalActive and pro.telemetryLabel and type(pro.telemetryLabel.SetText) == "function" then
                local nowTel = os.clock()
                if (nowTel - pro.lastTelemetryAt) >= 2.0 then
                    pro.lastTelemetryAt = nowTel
                    local shortJob = state.streamerMode
                        and "HIDDEN"
                        or (#tostring(game.JobId) > 12 and (string.sub(tostring(game.JobId), 1, 12) .. "...") or tostring(game.JobId))
                    local liveFps = hostGetFps and (tonumber(hostGetFps()) or 0) or (pro.fpsSample or 0)
                    local telText = string.format(
                        "Ping: %dms | FPS: %d | RAM: %.0fMB\nPlayers: %d/%d | JobId: %s",
                        getServerPingMs(),
                        math.floor(liveFps + 0.5),
                        getMemoryUsageMb(),
                        #Players:GetPlayers(),
                        Players.MaxPlayers or 0,
                        shortJob
                    )
                    if telText ~= pro.lastTelemetryText then
                        pro.lastTelemetryText = telText
                        pcall(pro.telemetryLabel.SetText, pro.telemetryLabel, telText)
                    end
                    if pro.deltaKey and type(pro.deltaKey.refresh) == "function" then
                        pcall(pro.deltaKey.refresh)
                    end
                end
            end
            if state.render3dOff and afkOverlayLabel then
                local nextAfk = getAfkText()
                if nextAfk ~= lastAfkText then
                    lastAfkText = nextAfk
                    afkOverlayLabel.Text = nextAfk
                end
            end
            if state.fullbright or state.lowGfx then
                local now = os.clock()
                if (now - lastFullbrightAt) >= 5 then
                    lastFullbrightAt = now
                    pcall(function()
                        if state.fullbright then
                            if Lighting.GlobalShadows ~= false then
                                Lighting.GlobalShadows = false
                            end
                            if math.abs(Lighting.ClockTime - 14) > 0.5 then
                                Lighting.ClockTime = 14
                            end
                        end
                        clearAtmosphereFog()
                    end)
                end
            end
            if state.antiFling then
                local now = os.clock()
                if (now - lastAntiFlingScanAt) >= 2.0 then
                    lastAntiFlingScanAt = now
                    for _, plr in ipairs(Players:GetPlayers()) do
                        if plr ~= LocalPlayer and plr.Character then
                            for _, part in ipairs(plr.Character:GetDescendants()) do
                                if part:IsA("BasePart") and part.CanCollide then
                                    part.CanCollide = false
                                end
                            end
                        end
                    end
                end
            end
            if state.noWeather then
                local w = Workspace:FindFirstChild("Weather")
                if w then
                    applyNoWeather(true)
                end
            end
            end)
            task.wait(1)
        end
    end)

    local controller = {
        tab = uTab,
    }

    function controller.setSteppedPaused(paused)
        steppedPaused = paused == true
        if steppedPaused and noclipWasOn then
            restoreNoclipParts()
        end
        if pro.syncMovementSteppedConnection then
            pro.syncMovementSteppedConnection()
        end
    end

    function controller.setHidePlayers(enabled)
        local want = enabled == true
        local tog = hub.Toggles and hub.Toggles.u_hide_players
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, want)
        else
            pro.hidePlayers.apply(want)
        end
    end

    function controller.setLowGfx(enabled)
        local want = enabled == true
        local tog = hub.Toggles and hub.Toggles.u_lowgfx
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, want)
        else
            state.lowGfx = want
            if want then
                applyLowGfx()
            else
                restoreLowGfx()
            end
        end
    end

    function controller.setNoWeather(enabled)
        local want = enabled == true
        local tog = hub.Toggles and hub.Toggles.u_no_weather
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, want)
        else
            applyNoWeather(want)
        end
    end

    function controller.setRender3dOff(enabled)
        local want = enabled == true
        local tog = hub.Toggles and hub.Toggles.u_render3d
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, want)
        else
            applyRender3d(want)
        end
    end

    function controller.setAutoRejoin(enabled)
        local want = enabled == true
        state.autoRejoin = want
        local tog = hub.Toggles and hub.Toggles.u_auto_rejoin
        if tog and type(tog.SetValue) == "function" then
            pcall(tog.SetValue, tog, want)
        end
    end

    function controller.setFpsCap(capStr)
        local val = tostring(capStr or "60")
        state.fpsCap = val
        local opt = hub.Options and hub.Options.u_fps_cap
        if opt and type(opt.SetValue) == "function" then
            pcall(opt.SetValue, opt, val)
            applyFpsCap()
            return
        end
        local num = (val == "Unlimited") and 0 or (tonumber(val) or FPS_CAP_MAP[val] or 60)
        local sld = hub.Options and hub.Options.u_fps_cap_slider
        if num > 0 and sld and type(sld.SetValue) == "function" then
            pcall(sld.SetValue, sld, math.clamp(math.floor(num), 10, 240))
        end
        applyFpsCap()
    end

    function controller.getPerfMeta()
        return {
            lowGfx = state.lowGfx == true,
            noWeather = state.noWeather == true,
            hidePlayers = state.hidePlayers == true,
            playerEsp = state.playerEsp == true,
            promptReach = state.promptReach == true,
            fullbright = state.fullbright == true,
            noclip = state.noclip == true,
            speed = state.speed == true,
            fly = state.fly == true,
            antiFling = state.antiFling == true,
            antiVoid = state.antiVoid == true,
            render3dOff = state.render3dOff == true,
            fpsCap = state.fpsCap,
        }
    end

    function controller:destroy()
        state.running = false
        liveNoclipActive = false
        _G.GenesisUniversalNoclip = false
        if pro.syncMovementSteppedConnection then
            pro.syncMovementSteppedConnection()
        end
        if pro.antiAfkHeartbeat and type(task.cancel) == "function" then
            pcall(task.cancel, pro.antiAfkHeartbeat)
            pro.antiAfkHeartbeat = nil
        end
        disconnectLocalCharConns()
        for _, conn in ipairs(connections) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        connections = {}

        pro.hidePlayers.destroy()
        pro.esp.destroy()
        pro.reach.destroy()
        if pro.perfExtras then
            pro.perfExtras.destroy()
        end
        if pro.antiSit then
            pro.antiSit.destroy()
        end
        if pro.chatSpy then
            pro.chatSpy.destroy()
        end

        if Dumper and type(Dumper.destroy) == "function" then
            pcall(Dumper.destroy)
        end

        restoreLowGfx(true)
        applyNoWeather(false)
        applyFullbright(false)
        applyMuteAudio(false)
        applyUnlockZoom(false)
        restoreInstantPrompts()
        restoreNoclipParts()
        clearFlyInstances()
        fixCamera()

        if type(hub.setPanicHidden) == "function" then
            hub:setPanicHidden(false)
        end
        if type(hub.setPrivacyMode) == "function" then
            hub:setPrivacyMode(false)
        end

        if savedFov ~= nil then
            local cam = Workspace.CurrentCamera
            if cam then
                pcall(function()
                    cam.FieldOfView = savedFov
                end)
            end
            savedFov = nil
        end

        state.render3dOff = false
        pcall(function()
            RunService:Set3dRenderingEnabled(true)
        end)
        destroyAfkOverlay()
        if type(setfpscap) == "function" then
            pcall(setfpscap, 60)
        end

        restoreWalkSpeed()
        restoreJumpPower()
    end

    if not state.render3dOff then
        applyFpsCap()
    end

    return controller
end

return UniversalTab
