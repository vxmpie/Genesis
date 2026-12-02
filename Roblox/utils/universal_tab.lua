-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TeleportService = game:GetService("TeleportService")
local UserInputService = game:GetService("UserInputService")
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
        antiAfk = true,
        lowGfx = false,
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
    local noclipParts = {}
    local noclipWasOn = false
    local flyBodyVel = nil
    local flyBodyGyro = nil

    local lowGfxApplied = false
    local lowGfxConn = nil
    local savedGfx = {
        lighting = nil,
        terrain = nil,
        quality = nil,
        postEffects = {},
        parts = {},
        decals = {},
        effects = {},
    }

    local fullbrightApplied = false
    local savedFullbright = nil

    local savedMaxZoom = nil
    local savedFov = nil
    local mutedSounds = {}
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
        if cap ~= nil then
            pcall(setfpscap, cap)
        end
    end

    local function formatDefaultAfkText()
        local info = Dumper and Dumper.getGameInfo() or { gameName = "Roblox" }
        return string.format(
            "GENESIS AFK MODE\n%s | PlaceId: %d | Players: %d",
            tostring(info.gameName),
            game.PlaceId,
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
    end

    local function applyRender3d(turnOff)
        state.render3dOff = turnOff == true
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

    local function applyLowGfxToInstance(inst)
        if not inst then
            return
        end
        if inst:IsA("BasePart") then
            pcall(function()
                if savedGfx.parts[inst] == nil then
                    savedGfx.parts[inst] = {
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
                if savedGfx.decals[inst] == nil then
                    savedGfx.decals[inst] = inst.Transparency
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
                if savedGfx.effects[inst] == nil then
                    savedGfx.effects[inst] = inst.Enabled
                end
                inst.Enabled = false
            end)
        end
    end

    local function applyLowGfx()
        if lowGfxApplied then
            return
        end
        lowGfxApplied = true
        pcall(function()
            local terrain = Workspace:FindFirstChildOfClass("Terrain")
            if terrain then
                if savedGfx.terrain == nil then
                    savedGfx.terrain = {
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

        pcall(function()
            if savedGfx.lighting == nil then
                savedGfx.lighting = {
                    GlobalShadows = Lighting.GlobalShadows,
                    FogEnd = Lighting.FogEnd,
                    FogStart = Lighting.FogStart,
                }
            end
            Lighting.GlobalShadows = false
            Lighting.FogEnd = 9e9
            Lighting.FogStart = 9e9
            for _, child in ipairs(Lighting:GetChildren()) do
                if child:IsA("PostEffect") then
                    if savedGfx.postEffects[child] == nil then
                        savedGfx.postEffects[child] = child.Enabled
                    end
                    child.Enabled = false
                end
            end
            if savedGfx.quality == nil then
                savedGfx.quality = settings().Rendering.QualityLevel
            end
            settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
        end)

        for _, inst in ipairs(Workspace:GetDescendants()) do
            applyLowGfxToInstance(inst)
        end

        if not lowGfxConn then
            lowGfxConn = Workspace.DescendantAdded:Connect(function(inst)
                if state.lowGfx then
                    applyLowGfxToInstance(inst)
                end
            end)
        end
    end

    local function restoreLowGfx()
        if lowGfxConn then
            pcall(function()
                lowGfxConn:Disconnect()
            end)
            lowGfxConn = nil
        end
        if not lowGfxApplied then
            return
        end
        if savedGfx.terrain then
            pcall(function()
                local terrain = Workspace:FindFirstChildOfClass("Terrain")
                if terrain then
                    terrain.WaterWaveSize = savedGfx.terrain.WaterWaveSize
                    terrain.WaterWaveSpeed = savedGfx.terrain.WaterWaveSpeed
                    terrain.WaterReflectance = savedGfx.terrain.WaterReflectance
                    terrain.WaterTransparency = savedGfx.terrain.WaterTransparency
                end
            end)
        end
        if savedGfx.lighting and not fullbrightApplied then
            pcall(function()
                Lighting.GlobalShadows = savedGfx.lighting.GlobalShadows
                Lighting.FogEnd = savedGfx.lighting.FogEnd
                Lighting.FogStart = savedGfx.lighting.FogStart
            end)
        end
        if savedGfx.quality ~= nil then
            pcall(function()
                settings().Rendering.QualityLevel = savedGfx.quality
            end)
        end
        for inst, origEnabled in pairs(savedGfx.postEffects) do
            if inst and inst.Parent then
                pcall(function()
                    inst.Enabled = origEnabled
                end)
            end
        end
        for inst, props in pairs(savedGfx.parts) do
            if inst and inst.Parent then
                pcall(function()
                    inst.CastShadow = props.CastShadow
                    inst.Material = props.Material
                    inst.Reflectance = props.Reflectance
                end)
            end
        end
        for inst, origTransp in pairs(savedGfx.decals) do
            if inst and inst.Parent then
                pcall(function()
                    inst.Transparency = origTransp
                end)
            end
        end
        for inst, origEnabled in pairs(savedGfx.effects) do
            if inst and inst.Parent then
                pcall(function()
                    inst.Enabled = origEnabled
                end)
            end
        end
        savedGfx = {
            lighting = nil,
            terrain = nil,
            quality = nil,
            postEffects = {},
            parts = {},
            decals = {},
            effects = {},
        }
        lowGfxApplied = false
    end

    local function applyFullbright(enabled)
        state.fullbright = enabled == true
        if state.fullbright then
            if not fullbrightApplied then
                fullbrightApplied = true
                savedFullbright = {
                    Brightness = Lighting.Brightness,
                    ClockTime = Lighting.ClockTime,
                    FogEnd = Lighting.FogEnd,
                    FogStart = Lighting.FogStart,
                    GlobalShadows = Lighting.GlobalShadows,
                    Ambient = Lighting.Ambient,
                    OutdoorAmbient = Lighting.OutdoorAmbient,
                }
            end
            pcall(function()
                Lighting.Brightness = 2
                Lighting.ClockTime = 14
                Lighting.FogEnd = 1e6
                Lighting.FogStart = 1e6
                Lighting.GlobalShadows = false
                Lighting.Ambient = Color3.fromRGB(178, 178, 178)
                Lighting.OutdoorAmbient = Color3.fromRGB(178, 178, 178)
            end)
        elseif fullbrightApplied and savedFullbright then
            pcall(function()
                Lighting.Brightness = savedFullbright.Brightness
                Lighting.ClockTime = savedFullbright.ClockTime
                Lighting.FogEnd = savedFullbright.FogEnd
                Lighting.FogStart = savedFullbright.FogStart
                Lighting.GlobalShadows = savedFullbright.GlobalShadows
                Lighting.Ambient = savedFullbright.Ambient
                Lighting.OutdoorAmbient = savedFullbright.OutdoorAmbient
            end)
            savedFullbright = nil
            fullbrightApplied = false
        end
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
            mutedSounds = {}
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

    local function fixCamera()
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
        if type(playerName) ~= "string" or #playerName == 0 then
            fixCamera()
            return false
        end
        local target = Players:FindFirstChild(playerName)
        local hum = target and target.Character and target.Character:FindFirstChildOfClass("Humanoid")
        local cam = Workspace.CurrentCamera
        if hum and cam then
            state.spectateTarget = playerName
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
        noclipParts = {}
        noclipWasOn = false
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
            clearFlyInstances()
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
        local info = Dumper and Dumper.getGameInfo() or {
            gameName = "Roblox",
            placeId = game.PlaceId,
            gameId = game.GameId,
            jobId = game.JobId,
            executor = "Unknown",
            dumpDir = "GenesisHub/dumps",
        }
        local spy = Dumper and Dumper.getSpyStats() or { enabled = false, seen = 0, logged = 0, unique = 0 }
        local shortJob = #tostring(info.jobId) > 16 and (string.sub(tostring(info.jobId), 1, 16) .. "...") or tostring(info.jobId)
        return string.format(
            "Game: %s\nPlaceId: %d | GameId: %d\nJobId: %s | Players: %d\nExecutor: %s\nSpy: %s (Seen: %d | Logged: %d)\nDump Dir: %s",
            tostring(info.gameName),
            info.placeId,
            info.gameId,
            shortJob,
            #Players:GetPlayers(),
            tostring(info.executor),
            spy.enabled and "ACTIVE" or "OFF",
            spy.seen,
            spy.logged,
            tostring(info.dumpDir)
        )
    end

    -- ================= UI CONSTRUCTION =================
    local uTab = hub:addTab("Universal", "globe")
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
                hub:notify("Universal Dumper", "Starting Full Game Dump + Decompile...", 3, "database")
                task.spawn(function()
                    local ok, outOrErr = Dumper.runFullDump()
                    hub:notify(
                        "Universal Dumper",
                        ok and ("Saved to " .. tostring(outOrErr)) or ("Dump failed: " .. tostring(outOrErr)),
                        6,
                        ok and "check" or "alert-triangle"
                    )
                end)
            end,
        })

        inspBox:AddToggle("u_remote_spy", {
            Text = "Remote Spy (Safe)",
            Default = false,
            Tooltip = "Log FireServer/InvokeServer calls safely without touching _G or getgenv metatables",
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
        inspBox:AddButton({
            Text = "Copy JobId",
            Func = function()
                local ok = copyText(game.JobId)
                hub:notify("Clipboard", ok and "Copied JobId" or "Clipboard unavailable", 2, "copy")
            end,
        })
    end

    local moveBox = hub:addLeftGroupbox(uTab, "Movement & Waypoints", "compass")
    if moveBox then
        local speedToggle = moveBox:AddToggle("u_speed", {
            Text = "Speed",
            Default = false,
            Callback = function(val)
                state.speed = val == true
            end,
        })
        local speedDep = hub:addDependencyBox(moveBox)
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

        local jumpToggle = moveBox:AddToggle("u_jump", {
            Text = "JumpPower",
            Default = false,
            Callback = function(val)
                state.jump = val == true
            end,
        })
        local jumpDep = hub:addDependencyBox(moveBox)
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

        local flyToggle = moveBox:AddToggle("u_fly", {
            Text = "Fly",
            Default = false,
            Callback = function(val)
                state.fly = val == true
                if not state.fly then
                    clearFlyInstances()
                end
            end,
        })
        local flyDep = hub:addDependencyBox(moveBox)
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

        moveBox:AddToggle("u_noclip", {
            Text = "Noclip",
            Default = false,
            Callback = function(val)
                state.noclip = val == true
                if not state.noclip then
                    restoreNoclipParts()
                end
            end,
        })
        moveBox:AddToggle("u_infjump", {
            Text = "Infinite Jump",
            Default = false,
            Callback = function(val)
                state.infJump = val == true
            end,
        })
        moveBox:AddToggle("u_antiafk", {
            Text = "Anti-AFK",
            Default = true,
            Callback = function(val)
                state.antiAfk = val == true
            end,
        })
        moveBox:AddButton({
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

        if type(moveBox.AddDivider) == "function" then
            moveBox:AddDivider("Waypoints")
        end

        local wpNames = getWaypointNames(waypoints)
        state.selectedWaypoint = wpNames[1]
        moveBox:AddInput("u_wp_name", {
            Default = "",
            Text = "Waypoint Name",
            Placeholder = "e.g. Spawn / Farm",
            Callback = function(val)
                state.waypointName = tostring(val or "")
            end,
        })
        local wpDropdown = hub:addDropdown(moveBox, "u_wp_select", {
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

        moveBox:AddButton({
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
        moveBox:AddButton({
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
        moveBox:AddButton({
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

    local perfBox = hub:addRightGroupbox(uTab, "Performance & Visuals", "cpu")
    if perfBox then
        perfBox:AddToggle("u_lowgfx", {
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
        perfBox:AddToggle("u_render3d", {
            Text = "Turn Off 3D (AFK Blackscreen)",
            Default = false,
            Tooltip = "Disable 3D rendering and cap FPS to 15 with blackscreen overlay",
            Callback = function(val)
                applyRender3d(val == true)
            end,
        })
        perfBox:AddToggle("u_fullbright", {
            Text = "Fullbright & No-Fog",
            Default = false,
            Tooltip = "Reversible fullbright lighting and fog removal",
            Callback = function(val)
                applyFullbright(val == true)
            end,
        })
        hub:addDropdown(perfBox, "u_fps_cap", {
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

    local camBox = hub:addRightGroupbox(uTab, "Camera & Audio", "eye")
    local spectateDropdown = nil
    if camBox then
        camBox:AddSlider("u_fov", {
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
        camBox:AddToggle("u_unlock_zoom", {
            Text = "Unlock Max Zoom",
            Default = false,
            Callback = function(val)
                applyUnlockZoom(val == true)
            end,
        })
        local specNames = getOtherPlayerNames()
        spectateDropdown = hub:addDropdown(camBox, "u_spectate", {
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
        camBox:AddButton({
            Text = "Fix Camera",
            Func = function()
                fixCamera()
                hub:notify("Camera", "Restored camera to local player", 2, "eye")
            end,
        })
        camBox:AddToggle("u_mute_audio", {
            Text = "Mute Workspace Sounds",
            Default = false,
            Callback = function(val)
                applyMuteAudio(val == true)
            end,
        })
    end

    local serverBox = hub:addRightGroupbox(uTab, "Players & Server", "users")
    local tpDropdown = nil
    if serverBox then
        local playerNames = getOtherPlayerNames()
        state.tpTarget = playerNames[1]
        tpDropdown = hub:addDropdown(serverBox, "u_player_tp", {
            Text = "Player TP",
            Values = playerNames,
            Default = playerNames[1],
            Multi = false,
            Searchable = true,
            Callback = function(val)
                state.tpTarget = val
            end,
        })
        serverBox:AddButton({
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
        serverBox:AddButton({
            Text = "Refresh Players",
            Func = function()
                local updated = getOtherPlayerNames()
                state.tpTarget = updated[1]
                if tpDropdown and type(tpDropdown.SetValues) == "function" then
                    pcall(tpDropdown.SetValues, tpDropdown, updated)
                    pcall(tpDropdown.SetValue, tpDropdown, updated[1])
                end
                if spectateDropdown and type(spectateDropdown.SetValues) == "function" then
                    pcall(spectateDropdown.SetValues, spectateDropdown, updated)
                end
            end,
        })

        if type(serverBox.AddDivider) == "function" then
            serverBox:AddDivider("Server")
        end
        serverBox:AddInput("u_job_id", {
            Default = "",
            Text = "Join JobId",
            Placeholder = "Paste JobId here",
            Callback = function(val)
                state.joinJobId = tostring(val or "")
            end,
        })
        serverBox:AddButton({
            Text = "Join JobId",
            Func = function()
                local jid = string.gsub(state.joinJobId or "", "%s+", "")
                if #jid == 0 then
                    hub:notify("Server", "Enter a JobId first", 2, "info")
                    return
                end
                hub:notify("Server", "Joining instance...", 3, "server")
                pcall(function()
                    TeleportService:TeleportToPlaceInstance(game.PlaceId, jid, LocalPlayer)
                end)
            end,
        })
    end

    -- ================= RUNTIME LOOPS =================
    if LocalPlayer then
        table.insert(connections, LocalPlayer.Idled:Connect(function()
            if state.antiAfk then
                pcall(function()
                    VirtualUser:CaptureController()
                    VirtualUser:ClickButton2(Vector2.new())
                end)
            end
        end))
    end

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

    table.insert(connections, RunService.Stepped:Connect(function()
        if not state.running then
            return
        end
        local char = LocalPlayer and LocalPlayer.Character
        if not char then
            clearFlyInstances()
            return
        end
        local hum = char:FindFirstChildOfClass("Humanoid")
        local root = char:FindFirstChild("HumanoidRootPart")

        if hum then
            local extWalking = false
            local extSpeed = 16
            if type(opts.isExternalWalk) == "function" then
                local okExt, w, spd = pcall(opts.isExternalWalk)
                if okExt and w == true then
                    extWalking = true
                    extSpeed = tonumber(spd) or 36
                end
            end

            if extWalking then
                local baseSpd = state.speed and state.speedVal or 16
                hum.WalkSpeed = math.max(baseSpd, extSpeed)
            elseif state.speed then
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

        updateFly(hum, root)

        if state.noclip then
            noclipWasOn = true
            for _, part in ipairs(char:GetDescendants()) do
                if part:IsA("BasePart") then
                    part.CanCollide = false
                    noclipParts[part] = true
                end
            end
        elseif noclipWasOn then
            restoreNoclipParts()
        end
    end))

    task.spawn(function()
        while state.running do
            if infoLabel and type(infoLabel.SetText) == "function" then
                pcall(infoLabel.SetText, infoLabel, formatGameInfoText())
            end
            if state.render3dOff and afkOverlayLabel then
                afkOverlayLabel.Text = getAfkText()
            end
            if state.fullbright then
                pcall(function()
                    Lighting.ClockTime = 14
                    Lighting.FogEnd = 1e6
                end)
            end
            task.wait(1)
        end
    end)

    local controller = {
        tab = uTab,
    }

    function controller:destroy()
        state.running = false
        for _, conn in ipairs(connections) do
            pcall(function()
                conn:Disconnect()
            end)
        end
        connections = {}

        if Dumper and type(Dumper.destroy) == "function" then
            pcall(Dumper.destroy)
        end

        restoreLowGfx()
        applyFullbright(false)
        applyMuteAudio(false)
        applyUnlockZoom(false)
        restoreNoclipParts()
        clearFlyInstances()
        fixCamera()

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

        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            pcall(function()
                hum.WalkSpeed = 16
            end)
        end
    end

    return controller
end

return UniversalTab
