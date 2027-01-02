-- ================= SERVICES =================
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local Players = game:GetService("Players")
local VirtualUser = game:GetService("VirtualUser")
local VirtualInputManager = nil
pcall(function()
    VirtualInputManager = game:GetService("VirtualInputManager")
end)
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")

-- ================= RECONNECT MODULE =================
local Reconnect = {}
local LocalPlayer = Players.LocalPlayer
local isReconnecting = false
local initialized = false
local heartbeatInFlight = false
local runtimeState = {
    active = false,
    sessionToken = 0,
    expectedToken = nil,
    connections = {},
    hbFailStreak = 0,
    rejoinAttemptId = 0,
}

local LOADER_URL = "https://raw.githubusercontent.com/vxmpie/Genesis/main/Roblox/loader.lua"
local CDN_LOADER_URL = "https://cdn.jsdelivr.net/gh/vxmpie/Genesis@main/Roblox/loader.lua"
local LOCAL_CACHE_FALLBACK = "GenesisHub/cache/universal_main.lua"
local AUTOSTART_FILE = "GenesisHub/autostart.json"
local DIAGNOSTICS_DIR = "GenesisHub/diagnostics"
local REJOIN_HISTORY_FILE = "GenesisHub/diagnostics/rejoin_history.json"

-- ================= DIAGNOSTIC LOGGING =================
local function ensureDiagnosticsDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(function()
        if type(isfolder) ~= "function" or not isfolder("GenesisHub") then
            makefolder("GenesisHub")
        end
        if type(isfolder) ~= "function" or not isfolder(DIAGNOSTICS_DIR) then
            makefolder(DIAGNOSTICS_DIR)
        end
    end)
end

local function appendRejoinHistory(entry)
    if type(writefile) ~= "function" then
        return
    end
    pcall(function()
        ensureDiagnosticsDir()
        local list = {}
        if type(isfile) == "function" and type(readfile) == "function" then
            local okEx, exists = pcall(isfile, REJOIN_HISTORY_FILE)
            if okEx and exists then
                local okRd, raw = pcall(readfile, REJOIN_HISTORY_FILE)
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
        writefile(REJOIN_HISTORY_FILE, HttpService:JSONEncode(list))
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

local function readAutoStartConfig()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then
        return { mode = "Off", placeId = 0 }
    end
    local okExists, exists = pcall(isfile, AUTOSTART_FILE)
    if not okExists or not exists then
        return { mode = "Off", placeId = 0 }
    end
    local okRead, raw = pcall(readfile, AUTOSTART_FILE)
    if not okRead or type(raw) ~= "string" or #raw == 0 then
        return { mode = "Off", placeId = 0 }
    end
    local okDec, decoded = pcall(function()
        return HttpService:JSONDecode(raw)
    end)
    if not okDec or type(decoded) ~= "table" then
        return { mode = "Off", placeId = 0 }
    end
    local mode = decoded.mode
    if mode ~= "This Game" and mode ~= "All Games" then
        mode = "Off"
    end
    return {
        mode = mode,
        placeId = tonumber(decoded.placeId) or 0,
    }
end

local function shouldAutoStart()
    local cfg = readAutoStartConfig()
    if cfg.mode == "All Games" then
        return true
    end
    if cfg.mode == "This Game" then
        return cfg.placeId == game.PlaceId
    end
    return false
end

local function sendDashboardHeartbeat(status, extra)
    if heartbeatInFlight then
        return
    end
    pcall(function()
        local req = (syn and syn.request) or (http and http.request) or http_request or request
        if not req then
            return
        end

        local payload = {
            status = status or "playing",
            place_id = game.PlaceId,
            job_id = game.JobId,
            player = LocalPlayer and LocalPlayer.Name or "Player",
            timestamp = os.time(),
            extra = extra or {},
        }

        local body = HttpService:JSONEncode(payload)
        heartbeatInFlight = true

        task.spawn(function()
            local okReq, resp = pcall(function()
                return req({
                    Url = "http://10.0.2.2:7700/api/bot/heartbeat",
                    Method = "POST",
                    Headers = { ["Content-Type"] = "application/json" },
                    Body = body,
                    Timeout = 3,
                })
            end)
            local statusCode = type(resp) == "table" and (tonumber(resp.StatusCode or resp.status) or 0) or 0
            local okStatus = okReq and type(resp) == "table" and resp.Success ~= false and statusCode >= 200 and statusCode < 400
            if okStatus then
                runtimeState.hbFailStreak = 0
            else
                runtimeState.hbFailStreak = runtimeState.hbFailStreak + 1
            end
            heartbeatInFlight = false
        end)
    end)
end

local function clickNativeReconnectButton()
    local success, clicked = pcall(function()
        local promptGui = CoreGui:FindFirstChild("RobloxPromptGui")
        if not promptGui then
            return false
        end

        local promptOverlay = promptGui:FindFirstChild("promptOverlay")
        if not promptOverlay then
            return false
        end

        local function searchAndClick(parent)
            for _, child in ipairs(parent:GetChildren()) do
                if child:IsA("GuiObject") and child.Visible ~= true then
                    continue
                end
                if (child:IsA("GuiButton") or child:IsA("TextButton") or child:IsA("ImageButton")) and child.Visible == true then
                    local text = (child:IsA("TextButton") and child.Text) or child.Name
                    if string.find(text:lower(), "reconnect") or string.find(text:lower(), "retry") then
                        warn("[GENESIS AUTO-RECONNECT] Found Native Reconnect Button: " .. child:GetFullName())

                        pcall(function()
                            if firesignal then
                                firesignal(child.Activated)
                                firesignal(child.MouseButton1Click)
                            end
                        end)

                        pcall(function()
                            if VirtualInputManager then
                                local inset = GuiService:GetGuiInset()
                                local pos = child.AbsolutePosition + (child.AbsoluteSize / 2) + inset
                                VirtualInputManager:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 1)
                                task.wait(0.05)
                                VirtualInputManager:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 1)
                            end
                        end)

                        return true
                    end
                end
                if searchAndClick(child) then
                    return true
                end
            end
            return false
        end

        return searchAndClick(promptOverlay)
    end)
    return success and clicked
end

local function resolveGameCachePath()
    if type(_G.GenesisGameCachePath) == "string" and #_G.GenesisGameCachePath > 0 then
        return _G.GenesisGameCachePath
    end
    local pid = tonumber(game.PlaceId) or 0
    local gid = tonumber(game.GameId) or 0
    if pid == 2202352383 or gid == 767752328 then
        return "GenesisHub/cache/spts_main.lua"
    elseif pid == 106267220422944 or gid == 10774759040 then
        return "GenesisHub/cache/warnetopia_main.lua"
    end
    return LOCAL_CACHE_FALLBACK
end

local function queueScriptOnTeleport()
    if _G.GenesisTeleportQueued then
        return
    end
    if not shouldAutoStart() then
        return
    end
    pcall(function()
        local qot = queue_on_teleport
            or (syn and syn.queue_on_teleport)
            or (fluxus and fluxus.queue_on_teleport)
        if type(qot) ~= "function" then
            return
        end
        _G.GenesisTeleportQueued = true
        local cacheFallback = resolveGameCachePath()
        local code = "_G.GenesisFromTeleport=true;pcall(function()"
            .. "local s;local ok=pcall(function()s=game:HttpGet('" .. LOADER_URL .. "?t='..tostring(os.time()))end);"
            .. "if not ok or type(s)~='string' or #s<128 then ok=pcall(function()s=game:HttpGet('" .. CDN_LOADER_URL .. "?t='..tostring(os.time()))end) end;"
            .. "if (not ok or type(s)~='string' or #s<128) and type(isfile)=='function' and isfile('" .. cacheFallback .. "') then s=readfile('" .. cacheFallback .. "') end;"
            .. "if type(s)=='string' and #s>=128 then local f=loadstring(s);if type(f)=='function' then f() end end end)"
        qot(code)
    end)
end

local function isHardDisconnectMessage(msg)
    local low = string.lower(tostring(msg or ""))
    if #low == 0 then
        return false
    end
    local tokens = {
        "266",
        "267",
        "272",
        "274",
        "275",
        "277",
        "278",
        "279",
        "285",
        "291",
        "292",
        "529",
        "769",
        "770",
        "771",
        "772",
        "773",
        "774",
        "lost connection",
        "internet connection",
        "failed to connect",
        "id_connection_lost",
    }
    for _, tok in ipairs(tokens) do
        if string.find(low, tok, 1, true) ~= nil then
            return true
        end
    end
    return false
end

local function isIntentionalTeleportWindow()
    return (os.clock() - (tonumber(_G.GenesisIntentionalTeleportAt) or 0)) < 25
end

local function executeRejoin(reason)
    if _G.GenesisAutoRejoinEnabled == false then
        return
    end
    if _G.GenesisIntentionalLeave == true or _G.GenesisRejoining == true or isReconnecting then
        return
    end
    isReconnecting = true
    _G.GenesisRejoining = true
    runtimeState.rejoinAttemptId = (runtimeState.rejoinAttemptId or 0) + 1
    local myAttemptId = runtimeState.rejoinAttemptId
    local myToken = runtimeState.sessionToken
    local cleanReason = tostring(reason or "Connection lost")
    warn("[GENESIS AUTO-RECONNECT] Triggered: " .. cleanReason)

    task.delay(45, function()
        if (not runtimeState.active) or runtimeState.sessionToken ~= myToken or runtimeState.rejoinAttemptId ~= myAttemptId then
            return
        end
        if isReconnecting or _G.GenesisRejoining == true then
            warn("[GENESIS AUTO-RECONNECT] 45s watchdog resetting stuck isReconnecting state.")
            isReconnecting = false
            _G.GenesisRejoining = false
        end
    end)

    appendRejoinHistory({
        source = "RECONNECT",
        reason = cleanReason,
    })

    sendDashboardHeartbeat("disconnected", { reason = cleanReason })

    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = "GENESIS AUTO-RECONNECT",
            Text = "Disconnect detected! Auto-rejoining...",
            Duration = 5,
        })
    end)

    queueScriptOnTeleport()

    task.spawn(function()
        for _ = 1, 5 do
            if (not runtimeState.active) or runtimeState.sessionToken ~= myToken or runtimeState.rejoinAttemptId ~= myAttemptId then
                return
            end
            local clicked = clickNativeReconnectButton()
            if clicked then
                warn("[GENESIS AUTO-RECONNECT] Successfully clicked native modal Reconnect button.")
                break
            end
            task.wait(0.5)
        end
    end)

    task.spawn(function()
        local isHardDisc = isHardDisconnectMessage(cleanReason)
        task.wait(isHardDisc and 0.6 or 2)
        if (not runtimeState.active) or runtimeState.sessionToken ~= myToken or runtimeState.rejoinAttemptId ~= myAttemptId then
            return
        end
        local placeId = game.PlaceId
        local jobId = game.JobId

        local anySuccess = false
        for attempt = 1, 6 do
            if (not runtimeState.active) or runtimeState.sessionToken ~= myToken or runtimeState.rejoinAttemptId ~= myAttemptId then
                return
            end
            warn("[GENESIS AUTO-RECONNECT] Teleport attempt " .. attempt .. "/6...")
            _G.GenesisIntentionalTeleportAt = os.clock()
            local success = pcall(function()
                if (not isHardDisc) and jobId and #jobId > 0 and #Players:GetPlayers() > 1 then
                    TeleportService:TeleportToPlaceInstance(placeId, jobId, LocalPlayer)
                else
                    TeleportService:Teleport(placeId, LocalPlayer)
                end
            end)

            if success then
                anySuccess = true
                break
            end
            task.wait(attempt * 2)
        end
        if (not runtimeState.active) or runtimeState.sessionToken ~= myToken or runtimeState.rejoinAttemptId ~= myAttemptId then
            return
        end
        if not anySuccess then
            isReconnecting = false
            _G.GenesisRejoining = false
        end
    end)
end

-- ================= LIFECYCLE =================
function Reconnect.SyncAutoStart()
    queueScriptOnTeleport()
end

function Reconnect.Stop(expectedToken)
    if expectedToken ~= nil and runtimeState.expectedToken ~= nil and expectedToken ~= runtimeState.expectedToken then
        return
    end
    runtimeState.active = false
    runtimeState.sessionToken = runtimeState.sessionToken + 1
    runtimeState.expectedToken = nil
    for _, conn in ipairs(runtimeState.connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    runtimeState.connections = {}
    isReconnecting = false
    _G.GenesisRejoining = false
    heartbeatInFlight = false
    initialized = false
    _G.GenesisReconnectStarted = false
end

function Reconnect.Start(sessionToken)
    if initialized or _G.GenesisReconnectStarted then
        return
    end
    initialized = true
    _G.GenesisReconnectStarted = true
    runtimeState.active = true
    runtimeState.hbFailStreak = 0
    runtimeState.sessionToken = runtimeState.sessionToken + 1
    runtimeState.expectedToken = sessionToken or _G.GenesisReconnectSessionToken
    local myToken = runtimeState.sessionToken
    _G.GenesisReconnectStop = Reconnect.Stop

    print("[GENESIS] Universal Smart Auto-Reconnect & Anti-AFK Active.")
    queueScriptOnTeleport()

    pcall(function()
        local conn = TeleportService.TeleportInitFailed:Connect(function(_, result, errMsg)
            if isReconnecting or _G.GenesisRejoining == true then
                warn("[GENESIS AUTO-RECONNECT] TeleportInitFailed (" .. tostring(result) .. "): " .. tostring(errMsg or ""))
                runtimeState.rejoinAttemptId = (runtimeState.rejoinAttemptId or 0) + 1
                isReconnecting = false
                _G.GenesisRejoining = false
            end
        end)
        table.insert(runtimeState.connections, conn)
    end)

    pcall(function()
        local conn = LocalPlayer.Idled:Connect(function()
            local now = os.clock()
            if _G.GenesisAntiAfkHandled and (now - _G.GenesisAntiAfkHandled) < 2 then
                return
            end
            _G.GenesisAntiAfkHandled = now
            pcall(function()
                VirtualUser:CaptureController()
                local cam = workspace.CurrentCamera
                local cf = cam and cam.CFrame or CFrame.new()
                VirtualUser:Button2Down(Vector2.new(0, 0), cf)
                task.wait(0.12)
                VirtualUser:Button2Up(Vector2.new(0, 0), cf)
            end)
        end)
        table.insert(runtimeState.connections, conn)
    end)

    pcall(function()
        local conn = GuiService.ErrorMessageChanged:Connect(function(errorMessage)
            if errorMessage and #errorMessage > 0 then
                local errStr = tostring(errorMessage)
                local hardDisc = isHardDisconnectMessage(errStr)
                if not hardDisc then
                    if string.find(errStr, "DisconnectClientInitiated", 1, true) or isIntentionalTeleportWindow() then
                        return
                    end
                end
                pcall(function()
                    GuiService:ClearError()
                end)
                executeRejoin("GuiService Error: " .. errStr)
            end
        end)
        table.insert(runtimeState.connections, conn)
    end)

    task.spawn(function()
        pcall(function()
            local promptGui = CoreGui:WaitForChild("RobloxPromptGui", 10)
            if promptGui and runtimeState.active and runtimeState.sessionToken == myToken then
                local promptOverlay = promptGui:WaitForChild("promptOverlay", 10)
                if promptOverlay and runtimeState.active and runtimeState.sessionToken == myToken then
                    local function handleErrorPrompt(child)
                        if child and child.Name == "ErrorPrompt" then
                            task.wait(0.25)
                            if not runtimeState.active or runtimeState.sessionToken ~= myToken then
                                return
                            end
                            local detail = extractErrorPromptReason(child)
                            if (not isHardDisconnectMessage(detail)) and isIntentionalTeleportWindow() then
                                return
                            end
                            executeRejoin("Roblox ErrorPrompt: " .. detail)
                        end
                    end
                    local conn = promptOverlay.ChildAdded:Connect(handleErrorPrompt)
                    table.insert(runtimeState.connections, conn)
                    for _, existing in ipairs(promptOverlay:GetChildren()) do
                        if existing and existing.Name == "ErrorPrompt" then
                            task.spawn(handleErrorPrompt, existing)
                        end
                    end
                end
            end
        end)
    end)

    task.spawn(function()
        sendDashboardHeartbeat("playing")

        while runtimeState.active and runtimeState.sessionToken == myToken do
            local interval = (runtimeState.hbFailStreak >= 3) and 60 or 15
            task.wait(interval)
            if not runtimeState.active or runtimeState.sessionToken ~= myToken then
                break
            end
            if not isReconnecting then
                sendDashboardHeartbeat("playing")
            end
        end
    end)
end

return Reconnect
