-- ================= SERVICES =================
local CoreGui = game:GetService("CoreGui")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

local PlayerService = {
    connections = {},
    lowGfxApplied = false,
    lowGfxConn = nil,
    savedGfx = {
        lighting = nil,
        terrain = nil,
        quality = nil,
        postEffects = {},
        parts = {},
        decals = {},
        effects = {},
    },
    render3dDisabled = false,
    afkOverlay = nil,
    afkOverlayLabel = nil,
    noclipParts = {},
    noclipWasOn = false,
    flyBodyVel = nil,
    flyBodyGyro = nil,
}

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

local function applyLowGfxToInstance(inst)
    if not inst then
        return
    end
    local saved = PlayerService.savedGfx
    if inst:IsA("BasePart") then
        pcall(function()
            if saved.parts[inst] == nil then
                saved.parts[inst] = {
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
            if saved.decals[inst] == nil then
                saved.decals[inst] = inst.Transparency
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
            if saved.effects[inst] == nil then
                saved.effects[inst] = inst.Enabled
            end
            inst.Enabled = false
        end)
    end
end

local function applyLowGfx()
    if PlayerService.lowGfxApplied then
        return
    end
    PlayerService.lowGfxApplied = true
    local saved = PlayerService.savedGfx

    pcall(function()
        local terrain = Workspace:FindFirstChildOfClass("Terrain")
        if terrain then
            if saved.terrain == nil then
                saved.terrain = {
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
        if saved.lighting == nil then
            saved.lighting = {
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
                if saved.postEffects[child] == nil then
                    saved.postEffects[child] = child.Enabled
                end
                child.Enabled = false
            end
        end
        if saved.quality == nil then
            saved.quality = settings().Rendering.QualityLevel
        end
        settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
    end)

    for _, inst in ipairs(Workspace:GetDescendants()) do
        applyLowGfxToInstance(inst)
    end

    if not PlayerService.lowGfxConn then
        PlayerService.lowGfxConn = Workspace.DescendantAdded:Connect(function(inst)
            if Config.get("p_lowgfx") then
                applyLowGfxToInstance(inst)
            end
        end)
    end
end

local function restoreLowGfx()
    if PlayerService.lowGfxConn then
        pcall(function()
            PlayerService.lowGfxConn:Disconnect()
        end)
        PlayerService.lowGfxConn = nil
    end

    local saved = PlayerService.savedGfx
    if saved.terrain then
        pcall(function()
            local terrain = Workspace:FindFirstChildOfClass("Terrain")
            if terrain then
                terrain.WaterWaveSize = saved.terrain.WaterWaveSize
                terrain.WaterWaveSpeed = saved.terrain.WaterWaveSpeed
                terrain.WaterReflectance = saved.terrain.WaterReflectance
                terrain.WaterTransparency = saved.terrain.WaterTransparency
            end
        end)
    end

    if saved.lighting then
        pcall(function()
            Lighting.GlobalShadows = saved.lighting.GlobalShadows
            Lighting.FogEnd = saved.lighting.FogEnd
            Lighting.FogStart = saved.lighting.FogStart
        end)
    end

    if saved.quality ~= nil then
        pcall(function()
            settings().Rendering.QualityLevel = saved.quality
        end)
    end

    for inst, origEnabled in pairs(saved.postEffects) do
        if inst and inst.Parent then
            pcall(function()
                inst.Enabled = origEnabled
            end)
        end
    end

    for inst, props in pairs(saved.parts) do
        if inst and inst.Parent then
            pcall(function()
                inst.CastShadow = props.CastShadow
                inst.Material = props.Material
                inst.Reflectance = props.Reflectance
            end)
        end
    end

    for inst, origTransp in pairs(saved.decals) do
        if inst and inst.Parent then
            pcall(function()
                inst.Transparency = origTransp
            end)
        end
    end

    for inst, origEnabled in pairs(saved.effects) do
        if inst and inst.Parent then
            pcall(function()
                inst.Enabled = origEnabled
            end)
        end
    end

    PlayerService.savedGfx = {
        lighting = nil,
        terrain = nil,
        quality = nil,
        postEffects = {},
        parts = {},
        decals = {},
        effects = {},
    }
    PlayerService.lowGfxApplied = false
end

local function restoreNoclipParts()
    for part in pairs(PlayerService.noclipParts) do
        if part and part.Parent then
            pcall(function()
                part.CanCollide = true
            end)
        end
    end
    PlayerService.noclipParts = {}
    PlayerService.noclipWasOn = false
end

local function clearFlyInstances()
    if PlayerService.flyBodyVel then
        pcall(function()
            PlayerService.flyBodyVel:Destroy()
        end)
        PlayerService.flyBodyVel = nil
    end
    if PlayerService.flyBodyGyro then
        pcall(function()
            PlayerService.flyBodyGyro:Destroy()
        end)
        PlayerService.flyBodyGyro = nil
    end
    local char = LocalPlayer and LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum and hum.PlatformStand then
        hum.PlatformStand = false
    end
end

local function updateFly(char, hum, root)
    if not Config.get("p_fly") or not root or not hum then
        clearFlyInstances()
        return
    end

    local cam = Workspace.CurrentCamera
    if not cam then
        return
    end

    if not PlayerService.flyBodyGyro or PlayerService.flyBodyGyro.Parent ~= root then
        clearFlyInstances()
        local gyro = Instance.new("BodyGyro")
        gyro.P = 9e4
        gyro.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
        gyro.CFrame = root.CFrame
        gyro.Parent = root
        PlayerService.flyBodyGyro = gyro

        local bv = Instance.new("BodyVelocity")
        bv.MaxForce = Vector3.new(9e9, 9e9, 9e9)
        bv.Velocity = Vector3.zero
        bv.Parent = root
        PlayerService.flyBodyVel = bv
    end

    hum.PlatformStand = true
    PlayerService.flyBodyGyro.CFrame = cam.CFrame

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

    local flySpeed = tonumber(Config.get("p_fly_v")) or 50
    if moveVec.Magnitude > 0.05 then
        PlayerService.flyBodyVel.Velocity = moveVec.Unit * flySpeed
    else
        PlayerService.flyBodyVel.Velocity = Vector3.zero
    end
end

local function formatAfkStats()
    local snap = State.snap
    local cashStr = State.formatMoney(State.getMoney())
    local dayNum = (type(snap) == "table" and tonumber(snap.day)) or 1
    local queueCount = (type(snap) == "table" and type(snap.queue) == "table") and #snap.queue or 0
    return string.format("GENESIS AFK MODE\nCash: %s | Day: %d | Queue: %d", cashStr, dayNum, queueCount)
end

local function showAfkOverlay()
    if PlayerService.afkOverlay and PlayerService.afkOverlay.Parent then
        if PlayerService.afkOverlayLabel then
            PlayerService.afkOverlayLabel.Text = formatAfkStats()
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
    label.Size = UDim2.new(0.8, 0, 0, 80)
    label.Position = UDim2.fromScale(0.5, 0.5)
    label.AnchorPoint = Vector2.new(0.5, 0.5)
    label.BackgroundTransparency = 1
    label.Font = Enum.Font.Code
    label.TextSize = 18
    label.TextColor3 = Color3.fromRGB(212, 175, 55)
    label.Text = formatAfkStats()
    label.Parent = bg

    gui.Parent = getUiContainer()
    PlayerService.afkOverlay = gui
    PlayerService.afkOverlayLabel = label
end

local function destroyAfkOverlay()
    if PlayerService.afkOverlay then
        pcall(function()
            PlayerService.afkOverlay:Destroy()
        end)
        PlayerService.afkOverlay = nil
        PlayerService.afkOverlayLabel = nil
    end
end

function PlayerService.applyRender3d()
    local turnOff = Config.get("p_render3d") == true
    if turnOff ~= PlayerService.render3dDisabled then
        PlayerService.render3dDisabled = turnOff
        pcall(function()
            RunService:Set3dRenderingEnabled(not turnOff)
        end)
        if turnOff then
            showAfkOverlay()
            if type(setfpscap) == "function" then
                pcall(setfpscap, 15)
            end
        else
            destroyAfkOverlay()
            if type(setfpscap) == "function" then
                pcall(setfpscap, 60)
            end
        end
    elseif turnOff and PlayerService.afkOverlayLabel then
        PlayerService.afkOverlayLabel.Text = formatAfkStats()
    end
end

function PlayerService.getPlayerNames()
    local names = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            table.insert(names, plr.Name)
        end
    end
    table.sort(names)
    return names
end

function PlayerService.teleportTo(playerName)
    if type(playerName) ~= "string" or #playerName == 0 then
        return false
    end
    local target = Players:FindFirstChild(playerName)
    local targetRoot = target and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
    local myRoot = LocalPlayer and LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
    if targetRoot and myRoot then
        local ok = pcall(function()
            myRoot.CFrame = targetRoot.CFrame + Vector3.new(0, 3, 0)
        end)
        return ok
    end
    return false
end

function PlayerService.init()
    if LocalPlayer then
        local idleConn = LocalPlayer.Idled:Connect(function()
            if Config.get("p_afk") then
                pcall(function()
                    VirtualUser:CaptureController()
                    VirtualUser:ClickButton2(Vector2.new())
                end)
            end
        end)
        table.insert(PlayerService.connections, idleConn)
    end

    local jumpConn = UserInputService.JumpRequest:Connect(function()
        if not Config.get("p_infjump") then
            return
        end
        local char = LocalPlayer and LocalPlayer.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            hum:ChangeState(Enum.HumanoidStateType.Jumping)
        end
    end)
    table.insert(PlayerService.connections, jumpConn)

    local stepConn = RunService.Stepped:Connect(function()
        local char = LocalPlayer and LocalPlayer.Character
        if not char then
            clearFlyInstances()
            return
        end
        local hum = char:FindFirstChildOfClass("Humanoid")
        local root = char:FindFirstChild("HumanoidRootPart")

        if hum then
            if Movement.isWalkingPath() then
                local baseSpeed = Config.get("p_speed") and (tonumber(Config.get("p_speed_v")) or 24) or 16
                local pathSpeed = tonumber(Config.get("m_walk_speed")) or 36
                hum.WalkSpeed = math.max(baseSpeed, pathSpeed)
            elseif Config.get("p_speed") then
                hum.WalkSpeed = tonumber(Config.get("p_speed_v")) or 24
            elseif hum.WalkSpeed ~= 16 then
                hum.WalkSpeed = 16
            end
        end

        updateFly(char, hum, root)

        if Config.get("p_noclip") then
            PlayerService.noclipWasOn = true
            for _, part in ipairs(char:GetDescendants()) do
                if part:IsA("BasePart") then
                    part.CanCollide = false
                    PlayerService.noclipParts[part] = true
                end
            end
        elseif PlayerService.noclipWasOn then
            restoreNoclipParts()
        end
    end)
    table.insert(PlayerService.connections, stepConn)

    PlayerService.applyRender3d()
end

function PlayerService.step()
    if Config.get("p_lowgfx") then
        applyLowGfx()
    elseif PlayerService.lowGfxApplied then
        restoreLowGfx()
    end
    PlayerService.applyRender3d()
end

function PlayerService.destroy()
    for _, conn in ipairs(PlayerService.connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    PlayerService.connections = {}

    restoreLowGfx()
    restoreNoclipParts()
    clearFlyInstances()

    PlayerService.render3dDisabled = false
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
        hum.WalkSpeed = 16
    end
end

return PlayerService
