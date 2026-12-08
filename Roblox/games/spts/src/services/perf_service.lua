-- --- Services ---
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Watcher = require("watcher")

-- --- Module ---
local PerfService = {}

local LocalPlayer = Players.LocalPlayer
local effectsConn = nil
local guiConn = nil
local universalCtrl = nil
local toggleSyncFn = nil
local notifier = nil
local nukedCount = 0
local savedLighting = nil
local potatoApplied = false
local renderDisabled = false

-- --- Helpers ---
local function notify(title, msg, dur, icon)
    if type(notifier) == "function" then
        pcall(notifier, title, msg, dur or 3, icon)
    end
end

function PerfService.setNotifier(fn)
    notifier = fn
end

function PerfService.setUniversalController(ctrl)
    universalCtrl = ctrl
end

function PerfService.setToggleSync(fn)
    toggleSyncFn = fn
end

-- --- VFX & Effects Nuker ---
local function cleanEffectsFolder()
    local effects = Workspace:FindFirstChild("Effects")
    if not effects then
        return
    end
    for _, child in ipairs(effects:GetChildren()) do
        pcall(function()
            child:Destroy()
            nukedCount = nukedCount + 1
        end)
    end
end

function PerfService.applyVfxNuke(enabled)
    if effectsConn then
        pcall(function()
            effectsConn:Disconnect()
        end)
        effectsConn = nil
    end
    if not enabled then
        return
    end
    cleanEffectsFolder()
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        effectsConn = effects.ChildAdded:Connect(function(child)
            if Config.get("perf_vfx_nuke") == true then
                task.defer(function()
                    pcall(function()
                        if child and child.Parent then
                            child:Destroy()
                            nukedCount = nukedCount + 1
                        end
                    end)
                end)
            end
        end)
    end
end

-- --- DropVFX / XP Popup Suppressor ---
local function suppressDropPopups()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return
    end
    for _, name in ipairs({ "DropVFX", "Lootdrop_VFX", "XPFrame" }) do
        local obj = pg:FindFirstChild(name, true)
        if obj and obj:IsA("GuiObject") then
            obj.Visible = false
        elseif obj and obj:IsA("ScreenGui") then
            obj.Enabled = false
        end
    end
end

function PerfService.applyHideDropVfx(enabled)
    if guiConn then
        pcall(function()
            guiConn:Disconnect()
        end)
        guiConn = nil
    end
    if not enabled then
        return
    end
    suppressDropPopups()
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if pg then
        guiConn = pg.DescendantAdded:Connect(function(desc)
            if Config.get("perf_hide_drop_vfx") ~= true then
                return
            end
            local n = desc.Name
            if n == "DropVFX" or n == "Lootdrop_VFX" or n == "XPFrame" then
                pcall(function()
                    if desc:IsA("GuiObject") then
                        desc.Visible = false
                    elseif desc:IsA("ScreenGui") then
                        desc.Enabled = false
                    end
                end)
            end
        end)
    end
end

-- --- 3D Rendering Control ---
function PerfService.set3dRenderDisabled(disabled)
    renderDisabled = disabled == true
    pcall(function()
        RunService:Set3dRenderingEnabled(not renderDisabled)
    end)
    if type(toggleSyncFn) == "function" then
        pcall(toggleSyncFn, "perf_3d_disabled", renderDisabled)
    end
end

-- --- Extreme AFK / Potato Mode ---
local function captureLighting()
    if savedLighting then
        return
    end
    savedLighting = {
        GlobalShadows = Lighting.GlobalShadows,
        FogEnd = Lighting.FogEnd,
        Brightness = Lighting.Brightness,
        Effects = {},
    }
    for _, child in ipairs(Lighting:GetChildren()) do
        if child:IsA("PostEffect") then
            savedLighting.Effects[child] = child.Enabled
        end
    end
end

local function restoreLighting()
    if not savedLighting then
        return
    end
    pcall(function()
        Lighting.GlobalShadows = savedLighting.GlobalShadows
        Lighting.FogEnd = savedLighting.FogEnd
        Lighting.Brightness = savedLighting.Brightness
        for eff, wasEnabled in pairs(savedLighting.Effects) do
            if eff and eff.Parent then
                eff.Enabled = wasEnabled
            end
        end
    end)
    savedLighting = nil
end

function PerfService.applyExtremeAfk(enabled)
    potatoApplied = enabled == true
    if potatoApplied then
        captureLighting()
        pcall(function()
            Lighting.GlobalShadows = false
            Lighting.FogEnd = 9e9
            for _, child in ipairs(Lighting:GetChildren()) do
                if child:IsA("PostEffect") then
                    child.Enabled = false
                end
            end
        end)
        Config.set("perf_vfx_nuke", true)
        Config.set("perf_hide_drop_vfx", true)
        PerfService.applyVfxNuke(true)
        PerfService.applyHideDropVfx(true)
        if type(toggleSyncFn) == "function" then
            pcall(toggleSyncFn, "perf_vfx_nuke", true)
            pcall(toggleSyncFn, "perf_hide_drop_vfx", true)
        end
        if universalCtrl and type(universalCtrl.setHideOtherPlayers) == "function" then
            pcall(universalCtrl.setHideOtherPlayers, universalCtrl, true)
        end
        Watcher.recordAction("PERF", "Extreme AFK / Potato Mode enabled")
        notify("Extreme AFK", "Potato Mode & VFX Nuker enabled", 3, "cpu")
    else
        restoreLighting()
        if universalCtrl and type(universalCtrl.setHideOtherPlayers) == "function" then
            pcall(universalCtrl.setHideOtherPlayers, universalCtrl, false)
        end
        Watcher.recordAction("PERF", "Extreme AFK / Potato Mode disabled")
    end
end

-- --- Lifecycle ---
function PerfService.init()
    if Config.get("perf_vfx_nuke") == true then
        PerfService.applyVfxNuke(true)
    end
    if Config.get("perf_hide_drop_vfx") == true then
        PerfService.applyHideDropVfx(true)
    end
    if Config.get("perf_extreme_afk") == true then
        PerfService.applyExtremeAfk(true)
    end
    if Config.get("perf_3d_disabled") == true then
        PerfService.set3dRenderDisabled(true)
    end
end

function PerfService.stepFast()
    if Config.get("perf_vfx_nuke") == true and not effectsConn then
        PerfService.applyVfxNuke(true)
    end
end

function PerfService.getStats()
    return {
        nukedCount = nukedCount,
        potatoApplied = potatoApplied,
        renderDisabled = renderDisabled,
    }
end

function PerfService.destroy()
    if effectsConn then
        pcall(function()
            effectsConn:Disconnect()
        end)
        effectsConn = nil
    end
    if guiConn then
        pcall(function()
            guiConn:Disconnect()
        end)
        guiConn = nil
    end
    restoreLighting()
    if renderDisabled then
        pcall(function()
            RunService:Set3dRenderingEnabled(true)
        end)
        renderDisabled = false
    end
    universalCtrl = nil
    toggleSyncFn = nil
    notifier = nil
end

return PerfService
