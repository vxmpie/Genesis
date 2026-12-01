-- ================= SERVICES =================
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")

local PlayerService = {
    connections = {},
    lowGfxApplied = false,
    render3dDisabled = false,
    flyBodyVel = nil,
    flyBodyGyro = nil,
}

local LocalPlayer = Players.LocalPlayer

local function applyLowGfx()
    if PlayerService.lowGfxApplied then
        return
    end
    PlayerService.lowGfxApplied = true
    pcall(function()
        Lighting.GlobalShadows = false
        Lighting.FogEnd = 9e9
        settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
    end)
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") then
            inst.Enabled = false
        end
    end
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

function PlayerService.applyRender3d()
    local turnOff = Config.get("p_render3d") == true
    if turnOff ~= PlayerService.render3dDisabled then
        PlayerService.render3dDisabled = turnOff
        pcall(function()
            RunService:Set3dRenderingEnabled(not turnOff)
        end)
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
            if Config.get("p_speed") then
                hum.WalkSpeed = tonumber(Config.get("p_speed_v")) or 24
            elseif hum.WalkSpeed ~= 16 then
                hum.WalkSpeed = 16
            end
        end

        updateFly(char, hum, root)

        if Config.get("p_noclip") and root then
            local isFalling = hum and hum:GetState() == Enum.HumanoidStateType.Freefall
            local moving = hum and hum.MoveDirection.Magnitude > 0.05
            if moving or not isFalling then
                for _, part in ipairs(char:GetDescendants()) do
                    if part:IsA("BasePart") and part.Name ~= "HumanoidRootPart" then
                        part.CanCollide = false
                    end
                end
            end
        end
    end)
    table.insert(PlayerService.connections, stepConn)

    PlayerService.applyRender3d()
end

function PlayerService.step()
    if Config.get("p_lowgfx") then
        applyLowGfx()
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

    clearFlyInstances()

    PlayerService.render3dDisabled = false
    pcall(function()
        RunService:Set3dRenderingEnabled(true)
    end)

    local char = LocalPlayer and LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        hum.WalkSpeed = 16
    end
end

return PlayerService
