-- --- Services ---
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local XP_FRAME_NAMES = {
    PPXpFrame = true,
    BT_XpFrame = true,
    FS_XpFrame = true,
    MS_XpFrame = true,
    JF_XpFrame = true,
}

-- --- Module ---
local PerfService = {}

local LocalPlayer = Players.LocalPlayer
local effectsConn = nil
local wsDropConn = nil
local sgConn = nil
local pgLowHpConn = nil
local lowHpEnabledConn = nil
local privacyCharConn = nil
local universalCtrl = nil
local toggleSyncFn = nil
local notifier = nil
local nukedCount = 0
local suppressedEffects = setmetatable({}, { __mode = "k" })
local savedLighting = nil
local potatoApplied = false
local renderDisabled = false
local privacyApplied = false
local vfxNukeApplied = false
local hideDropVfxApplied = false
local lowHpActive = false
local lastGcStepAt = 0

-- --- Helpers ---
local function notify(title, msg, dur, icon)
    if type(notifier) == "function" then
        pcall(notifier, title, msg, dur or 3, icon)
    end
end

function PerfService.setNotifier(fn)
    notifier = fn
end

local function applyFpsCapFor3d(disabled)
    local capStr = disabled and "15" or "60"
    local capNum = disabled and 15 or 60
    if universalCtrl and type(universalCtrl.setFpsCap) == "function" then
        pcall(universalCtrl.setFpsCap, capStr)
    elseif type(setfpscap) == "function" then
        pcall(setfpscap, capNum)
    end
end

function PerfService.setUniversalController(ctrl)
    universalCtrl = ctrl
    if renderDisabled == true and universalCtrl and type(universalCtrl.setFpsCap) == "function" then
        pcall(universalCtrl.setFpsCap, "15")
    end
    if potatoApplied == true and universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
        pcall(universalCtrl.setHidePlayers, true)
    end
end

function PerfService.setToggleSync(fn)
    toggleSyncFn = fn
end

-- --- VFX & Effects Nuker ---
local function isDodgeTrackingActive()
    return Config.get("cb_mob_auto_dodge") == true
        or Config.get("surv_ui_dodge") == true
        or Config.get("surv_auto_counter") == true
end

local function suppressSingleVisual(obj)
    if obj:IsA("BasePart") then
        obj.Transparency = 1
        obj.CastShadow = false
    elseif obj:IsA("ParticleEmitter")
        or obj:IsA("Beam")
        or obj:IsA("Trail")
        or obj:IsA("Light")
        or obj:IsA("Fire")
        or obj:IsA("Smoke")
        or obj:IsA("Sparkles")
    then
        obj.Enabled = false
    end
end

local function suppressEffectVisuals(inst)
    if not inst or not inst.Parent then
        return
    end
    if not suppressedEffects[inst] then
        suppressedEffects[inst] = true
        nukedCount = nukedCount + 1
    end
    pcall(suppressSingleVisual, inst)
    for _, desc in ipairs(inst:GetDescendants()) do
        pcall(suppressSingleVisual, desc)
    end
end

local function cleanSpecialFolder(folderName)
    local folder = Workspace:FindFirstChild(folderName)
    if not folder then
        return
    end
    for _, child in ipairs(folder:GetChildren()) do
        pcall(function()
            child:Destroy()
            nukedCount = nukedCount + 1
        end)
    end
end

local function cleanEffectsFolder()
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        local dodgeActive = isDodgeTrackingActive()
        for _, child in ipairs(effects:GetChildren()) do
            if dodgeActive then
                suppressEffectVisuals(child)
            else
                pcall(function()
                    child:Destroy()
                    nukedCount = nukedCount + 1
                end)
            end
        end
    end
    if Config.get("perf_vfx_nuke") == true or Config.get("perf_extreme_afk") == true then
        cleanSpecialFolder("SpecialSkillVFX_Local")
        cleanSpecialFolder("SpecialChainLinks")
    end
end

function PerfService.applyVfxNuke(enabled)
    local target = enabled == true
    if target == vfxNukeApplied and ((not target) or effectsConn ~= nil) then
        return
    end
    vfxNukeApplied = target
    if effectsConn then
        pcall(function()
            effectsConn:Disconnect()
        end)
        effectsConn = nil
    end
    if not target then
        return
    end
    cleanEffectsFolder()
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        effectsConn = effects.ChildAdded:Connect(function(child)
            if Config.get("perf_vfx_nuke") ~= true then
                return
            end
            if isDodgeTrackingActive() then
                task.defer(function()
                    if child and child.Parent then
                        suppressEffectVisuals(child)
                    end
                end)
                task.delay(3.5, function()
                    pcall(function()
                        if child and child.Parent == effects then
                            child:Destroy()
                        end
                    end)
                end)
            else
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

-- --- Workspace DropVFX & Real XP Popup Suppressor ---
local DROP_LOOT_NAMES = {
    Helmet = true,
    Body = true,
    Shoulder = true,
    Hand = true,
    Leg = true,
    Wing = true,
    Aura = true,
    Shard = true,
}

local function isDropVfxInstance(inst)
    if not inst then
        return false
    end
    local n = inst.Name
    if n == "DropVFX" or n == "GroundCrack" or string.find(n, "DropVFX", 1, true) ~= nil then
        return true
    end
    if DROP_LOOT_NAMES[n] and inst:IsA("Model") then
        if inst:FindFirstChild("LootDropVFXSound", true) ~= nil then
            return true
        end
        local pp = inst.PrimaryPart
        if pp and pp.Anchored == true and pp.CanCollide == false then
            return true
        end
    end
    return false
end

local function cleanWorkspaceDropVfx()
    for _, child in ipairs(Workspace:GetChildren()) do
        if isDropVfxInstance(child) then
            pcall(function()
                child:Destroy()
                nukedCount = nukedCount + 1
            end)
        end
    end
end

local function suppressScreenGuiPopups(hide)
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    if not sg then
        return
    end
    for _, child in ipairs(sg:GetChildren()) do
        if XP_FRAME_NAMES[child.Name] and child:IsA("GuiObject") then
            pcall(function()
                child.Visible = not hide
            end)
        elseif child.Name == "Claim_Item_Frame" and child:IsA("GuiObject") and hide and Config.get("pack_suppress_popup") == true then
            pcall(function()
                child.Visible = false
            end)
        end
    end
end

local function shouldSuppressLowHealth()
    return Config.get("perf_hide_drop_vfx") == true or Config.get("perf_extreme_afk") == true
end

local function disconnectLowHealthGuards()
    if lowHpEnabledConn then
        pcall(function()
            lowHpEnabledConn:Disconnect()
        end)
        lowHpEnabledConn = nil
    end
    if pgLowHpConn then
        pcall(function()
            pgLowHpConn:Disconnect()
        end)
        pgLowHpConn = nil
    end
end

local function attachLowHealthGui(gui)
    if not gui or gui.Name ~= "LowHealthGui" then
        return
    end
    if lowHpEnabledConn then
        pcall(function()
            lowHpEnabledConn:Disconnect()
        end)
        lowHpEnabledConn = nil
    end
    pcall(function()
        gui.Enabled = false
    end)
    local ok, conn = pcall(function()
        return gui:GetPropertyChangedSignal("Enabled"):Connect(function()
            if lowHpActive and gui.Enabled ~= false then
                pcall(function()
                    gui.Enabled = false
                end)
            end
        end)
    end)
    if ok then
        lowHpEnabledConn = conn
    end
end

local function suppressLowHealthGui(hide)
    local active = hide == true
    if active == lowHpActive and ((not active) or pgLowHpConn ~= nil) then
        if active then
            local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
            local gui = pg and pg:FindFirstChild("LowHealthGui")
            if gui and gui.Enabled ~= false then
                attachLowHealthGui(gui)
            end
        end
        return
    end
    lowHpActive = active
    disconnectLowHealthGuards()
    if not active then
        return
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then
        return
    end
    local gui = pg:FindFirstChild("LowHealthGui")
    if gui then
        attachLowHealthGui(gui)
    end
    pgLowHpConn = pg.ChildAdded:Connect(function(child)
        if lowHpActive and child and child.Name == "LowHealthGui" then
            attachLowHealthGui(child)
        end
    end)
end

function PerfService.applyHideDropVfx(enabled)
    local target = enabled == true
    if target == hideDropVfxApplied and ((not target) or (wsDropConn ~= nil and sgConn ~= nil)) then
        suppressLowHealthGui(shouldSuppressLowHealth())
        return
    end
    hideDropVfxApplied = target
    if wsDropConn then
        pcall(function()
            wsDropConn:Disconnect()
        end)
        wsDropConn = nil
    end
    if sgConn then
        pcall(function()
            sgConn:Disconnect()
        end)
        sgConn = nil
    end
    if not target then
        suppressScreenGuiPopups(false)
        suppressLowHealthGui(shouldSuppressLowHealth())
        return
    end

    cleanWorkspaceDropVfx()
    suppressScreenGuiPopups(true)
    suppressLowHealthGui(true)

    wsDropConn = Workspace.ChildAdded:Connect(function(child)
        if Config.get("perf_hide_drop_vfx") == true and isDropVfxInstance(child) then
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

    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    if sg then
        sgConn = sg.ChildAdded:Connect(function(child)
            if Config.get("perf_hide_drop_vfx") ~= true then
                return
            end
            if XP_FRAME_NAMES[child.Name] and child:IsA("GuiObject") then
                pcall(function()
                    child.Visible = false
                end)
            elseif child.Name == "Claim_Item_Frame" and child:IsA("GuiObject") and Config.get("pack_suppress_popup") == true then
                pcall(function()
                    child.Visible = false
                end)
            end
        end)
    end
end

-- --- Streamer Privacy Mode ---
local function setOverheadTagsVisible(char, visible)
    if not char then
        return
    end
    local head = char:FindFirstChild("Head")
    if head then
        for _, child in ipairs(head:GetChildren()) do
            if child:IsA("BillboardGui") or string.find(string.lower(child.Name), "nametag", 1, true) then
                pcall(function()
                    if child:IsA("BillboardGui") then
                        child.Enabled = visible
                    end
                end)
            end
        end
    end
    for _, child in ipairs(char:GetChildren()) do
        if child:IsA("BillboardGui") then
            pcall(function()
                child.Enabled = visible
            end)
        end
    end
end

function PerfService.applyStreamerPrivacy(enabled)
    local target = enabled == true
    if target == privacyApplied then
        return
    end
    privacyApplied = target
    if privacyCharConn then
        pcall(function()
            privacyCharConn:Disconnect()
        end)
        privacyCharConn = nil
    end

    if LocalPlayer and LocalPlayer.Character then
        setOverheadTagsVisible(LocalPlayer.Character, not privacyApplied)
    end

    pcall(function()
        StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, not privacyApplied)
    end)

    pcall(function()
        local data = State.getClientData()
        local cur = type(data) == "table" and type(data.Settings) == "table" and data.Settings.HideNameOnBoards or nil
        if cur ~= privacyApplied then
            State.fireRemote({ "Setting", "HideNameOnBoards", privacyApplied })
        end
    end)

    if privacyApplied and LocalPlayer then
        privacyCharConn = LocalPlayer.CharacterAdded:Connect(function(char)
            task.delay(1.0, function()
                if privacyApplied then
                    setOverheadTagsVisible(char, false)
                end
            end)
        end)
        Watcher.recordAction("PERF", "Streamer Privacy enabled")
    else
        Watcher.recordAction("PERF", "Streamer Privacy disabled")
    end
end

-- --- 3D Rendering Control ---
function PerfService.set3dRenderDisabled(disabled)
    local target = disabled == true
    if target == renderDisabled then
        return
    end
    renderDisabled = target
    pcall(function()
        RunService:Set3dRenderingEnabled(not renderDisabled)
    end)
    applyFpsCapFor3d(renderDisabled)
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
    local target = enabled == true
    if target == potatoApplied then
        return
    end
    potatoApplied = target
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
        suppressLowHealthGui(true)
        if type(toggleSyncFn) == "function" then
            pcall(toggleSyncFn, "perf_vfx_nuke", true)
            pcall(toggleSyncFn, "perf_hide_drop_vfx", true)
        end
        if universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
            pcall(universalCtrl.setHidePlayers, true)
        end
        Watcher.recordAction("PERF", "Extreme AFK / Potato Mode enabled")
        notify("Extreme AFK", "Potato Mode & VFX Nuker enabled", 3, "cpu")
    else
        restoreLighting()
        suppressLowHealthGui(shouldSuppressLowHealth())
        if universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
            pcall(universalCtrl.setHidePlayers, false)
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
    if Config.get("perf_streamer_privacy") == true then
        PerfService.applyStreamerPrivacy(true)
    end
end

function PerfService.stepFast()
    if Config.get("perf_vfx_nuke") == true and not effectsConn then
        PerfService.applyVfxNuke(true)
    end
    if Config.get("perf_hide_drop_vfx") == true and sgConn == nil then
        suppressScreenGuiPopups(true)
        PerfService.applyHideDropVfx(true)
    end
    if shouldSuppressLowHealth() then
        if (not lowHpActive) or pgLowHpConn == nil then
            suppressLowHealthGui(true)
        end
    elseif lowHpActive then
        suppressLowHealthGui(false)
    end
    if Config.get("perf_extreme_afk") == true then
        local now = os.clock()
        if (now - lastGcStepAt) >= 60.0 then
            lastGcStepAt = now
            pcall(collectgarbage, "step", 200)
        end
    end
end

function PerfService.getStats()
    return {
        nukedCount = nukedCount,
        potatoApplied = potatoApplied,
        renderDisabled = renderDisabled,
        privacyApplied = privacyApplied,
    }
end

function PerfService.destroy()
    if effectsConn then
        pcall(function()
            effectsConn:Disconnect()
        end)
        effectsConn = nil
    end
    if wsDropConn then
        pcall(function()
            wsDropConn:Disconnect()
        end)
        wsDropConn = nil
    end
    if sgConn then
        pcall(function()
            sgConn:Disconnect()
        end)
        sgConn = nil
    end
    lowHpActive = false
    disconnectLowHealthGuards()
    if privacyApplied then
        PerfService.applyStreamerPrivacy(false)
    elseif privacyCharConn then
        pcall(function()
            privacyCharConn:Disconnect()
        end)
        privacyCharConn = nil
    end
    suppressScreenGuiPopups(false)
    restoreLighting()
    if renderDisabled then
        pcall(function()
            RunService:Set3dRenderingEnabled(true)
        end)
        applyFpsCapFor3d(false)
        renderDisabled = false
    end
    universalCtrl = nil
    toggleSyncFn = nil
    notifier = nil
    vfxNukeApplied = false
    hideDropVfxApplied = false
    potatoApplied = false
    lastGcStepAt = 0
end

return PerfService
