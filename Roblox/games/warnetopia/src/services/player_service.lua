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
end

function PlayerService.step()
    if Config.get("p_lowgfx") then
        applyLowGfx()
    end
end

function PlayerService.destroy()
    for _, conn in ipairs(PlayerService.connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    PlayerService.connections = {}

    local char = LocalPlayer and LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        hum.WalkSpeed = 16
    end
end

return PlayerService
