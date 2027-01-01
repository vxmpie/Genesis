-- --- Services ---
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local State = require("state")
local Watcher = require("watcher")

-- --- Constants ---
local XP_FRAME_NAMES = {
    FSXpFrame = true,
    BTXpFrame = true,
    MSXpFrame = true,
    JFXpFrame = true,
    PPXpFrame = true,
}

local SKILL_DEBRIS_NAMES = {
    PhysicsDebrisScatter = true,
    ShockwaveRing = true,
    LightningPart = true,
    ImpactFlash = true,
    Afterimage = true,
    SpecialSkillVFX_Point = true,
    SphereBurst = true,
    LaserBeam = true,
}

local PHASE2_LIMITS = {
    MAX_EFFECT_QUEUE = 256,
    MAX_DROP_CONN_QUEUE = 128,
    EFFECT_QUEUE_TTL_SEC = 3.5,
    STALE_EFFECT_TTL_SEC = 6.5,
    DROP_CONN_TTL_SEC = 4.0,
}

local RANK_OVERHEAD_TAGS = {
    SPTS_PN_BG = true,
    SPTS_RK_BG = true,
    SPTS_LT_BG = true,
}

-- --- Module ---
local PerfService = {}

local LocalPlayer = Players.LocalPlayer
local effectsConn = nil
local specialVfxConn = nil
local chainLinksConn = nil
local wsFolderConn = nil
local wsDropConn = nil
local sgConn = nil
local pgLowHpConn = nil
local lowHpEnabledConn = nil
local privacyCharConn = nil
local privacyDescConn = nil
local universalCtrl = nil
local toggleSyncFn = nil
local notifier = nil
local nukedCount = 0
local suppressedEffects = setmetatable({}, { __mode = "k" })
local effectExpiryQueue = {}
local dropConnQueue = {}
local savedLighting = nil
local savedMapFx = setmetatable({}, { __mode = "k" })
local savedFpsCapBefore3d = "60"
local potatoApplied = false
local potatoGen = 0
local renderDisabled = false
local privacyApplied = false
local vfxNukeApplied = false
local hideDropVfxApplied = false
local lowHpActive = false
local lastGcStepAt = 0
local lastChainPurgeAt = 0
local cpuKillState = {
    parkedTextures = {},
    disabledRankFx = {},
    disabledGradients = {},
    playerAddedConn = nil,
    playerRemovingConn = nil,
    playerConns = {},
    charDescConns = {},
    effectFirstSeenAt = setmetatable({}, { __mode = "k" }),
    cpuFxSuppressedCount = 0,
    staleEffectsPurged = 0,
    hideXpPopupsApplied = false,
    fpsCapManagedBy3d = false,
    lastV138FxSweepAt = 0,
    disabledPowerSenseGui = nil,
    disabledSkillLooks = {},
    nutcrackerFxConn = nil,
    prevChatTagSetting = nil,
    adaptiveFpsMode = "OFF",
    adaptiveFpsTarget = 0,
    adaptiveFpsHighUntil = 0,
    adaptiveFpsPvpUntil = 0,
    lastAdaptiveFpsAt = 0,
}

-- --- Helpers ---
local function notify(title, msg, dur, icon)
    if type(notifier) == "function" then
        pcall(notifier, title, msg, dur or 3, icon)
    end
end

function PerfService.setNotifier(fn)
    notifier = fn
end

local function resolveNon15FpsCap()
    if savedFpsCapBefore3d ~= nil and tostring(savedFpsCapBefore3d) ~= "15" then
        return tostring(savedFpsCapBefore3d)
    end
    if universalCtrl and type(universalCtrl.getPerfMeta) == "function" then
        local okMeta, meta = pcall(universalCtrl.getPerfMeta)
        if okMeta and type(meta) == "table" and meta.fpsCap ~= nil and tostring(meta.fpsCap) ~= "15" then
            savedFpsCapBefore3d = tostring(meta.fpsCap)
            return tostring(meta.fpsCap)
        end
    end
    return "60"
end

local function applyFpsCapFor3d(disabled)
    if disabled then
        if universalCtrl and type(universalCtrl.getPerfMeta) == "function" then
            local okMeta, meta = pcall(universalCtrl.getPerfMeta)
            if okMeta and type(meta) == "table" and meta.fpsCap ~= nil and tostring(meta.fpsCap) ~= "15" then
                savedFpsCapBefore3d = tostring(meta.fpsCap)
            end
        end
        cpuKillState.fpsCapManagedBy3d = true
        if type(setfpscap) == "function" then
            pcall(setfpscap, 15)
        end
        return
    end
    cpuKillState.fpsCapManagedBy3d = false
    local capStr = resolveNon15FpsCap()
    local capNum = (capStr == "Unlimited") and 0 or (tonumber(capStr) or 60)
    if universalCtrl and type(universalCtrl.setFpsCap) == "function" then
        pcall(universalCtrl.setFpsCap, capStr)
    end
    if type(setfpscap) == "function" then
        pcall(setfpscap, capNum <= 0 and 0 or capNum)
    end
end

function PerfService.setUniversalController(ctrl)
    universalCtrl = ctrl
    if renderDisabled == true then
        if type(setfpscap) == "function" then
            pcall(setfpscap, 15)
        end
    elseif renderDisabled == false and cpuKillState.fpsCapManagedBy3d == true and Config.get("perf_3d_disabled") ~= true then
        applyFpsCapFor3d(false)
    end
    if potatoApplied == true and universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
        pcall(universalCtrl.setHidePlayers, true)
    end
    if potatoApplied == true and universalCtrl and type(universalCtrl.setLowGfx) == "function" then
        pcall(universalCtrl.setLowGfx, true)
    end
end

function PerfService.setToggleSync(fn)
    toggleSyncFn = fn
end

-- --- VFX & Effects Nuker ---
local function shouldVfxNuke()
    return Config.get("perf_vfx_nuke") == true or Config.get("perf_extreme_afk") == true
end

local function shouldHideDropVfx()
    return Config.get("perf_hide_drop_vfx") == true or Config.get("perf_extreme_afk") == true
end

local function shouldHideXpPopups()
    return Config.get("perf_hide_xp_popups") == true
end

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
        or obj:IsA("BillboardGui")
        or obj:IsA("SurfaceGui")
        or obj:IsA("Highlight")
    then
        obj.Enabled = false
    elseif obj:IsA("Decal") or obj:IsA("Texture") then
        obj.Transparency = 1
    elseif obj:IsA("Sound") then
        obj.Volume = 0
        obj.Playing = false
        pcall(function()
            obj:Stop()
        end)
    elseif obj:IsA("Explosion") then
        obj.Visible = false
        obj.BlastRadius = 0
    end
end

local function suppressEffectVisuals(inst)
    if not inst or not inst.Parent then
        return
    end
    if suppressedEffects[inst] then
        return
    end
    suppressedEffects[inst] = true
    nukedCount = nukedCount + 1
    pcall(suppressSingleVisual, inst)
    for _, desc in ipairs(inst:GetDescendants()) do
        pcall(suppressSingleVisual, desc)
    end
end

local function cleanSpecialFolder(folderName)
    local folder = Workspace:FindFirstChild(folderName)
    if not folder then
        return 0
    end
    local count = 0
    for _, child in ipairs(folder:GetChildren()) do
        pcall(function()
            child:Destroy()
            nukedCount = nukedCount + 1
            count = count + 1
        end)
    end
    return count
end

local function cleanDirectSkillDebris()
    local count = 0
    for _, child in ipairs(Workspace:GetChildren()) do
        if SKILL_DEBRIS_NAMES[child.Name] then
            pcall(function()
                child:Destroy()
                nukedCount = nukedCount + 1
                count = count + 1
            end)
        end
    end
    return count
end

local function pushBoundedQueue(queue, entry, maxLen, onEvict)
    while #queue >= maxLen do
        local evicted = table.remove(queue, 1)
        if evicted and type(onEvict) == "function" then
            onEvict(evicted)
        end
    end
    table.insert(queue, entry)
end

function cpuKillState.isProtectedEffectContainer(inst)
    if not inst or not inst.Parent then
        return false
    end
    return inst:IsA("Folder") and inst.Name == "SkillLooks"
end

function cpuKillState.isActivePlayerAuraOrSkill(inst)
    if not inst or not inst.Parent then
        return false
    end
    if cpuKillState.isProtectedEffectContainer(inst) then
        return true
    end
    if SKILL_DEBRIS_NAMES[inst.Name] then
        return false
    end
    if inst:IsA("Folder") or inst:IsA("Model") or inst:IsA("Attachment") or inst:IsA("BillboardGui") then
        local low = string.lower(inst.Name)
        if string.find(low, "aura", 1, true) ~= nil
            or string.find(low, "shield", 1, true) ~= nil
            or string.find(low, "wings", 1, true) ~= nil
        then
            return true
        end
        if Players:FindFirstChild(inst.Name) ~= nil
            or inst:GetAttribute("Owner") ~= nil
            or inst:GetAttribute("Player") ~= nil
            or inst:FindFirstChild("Owner") ~= nil
            or inst:FindFirstChild("Player") ~= nil
        then
            return true
        end
    end
    return false
end

function cpuKillState.sweepV138Fx(now)
    if (now - (cpuKillState.lastV138FxSweepAt or 0)) < 3.0 then
        return
    end
    cpuKillState.lastV138FxSweepAt = now
    if not shouldVfxNuke() then
        return
    end
    local psActive = false
    pcall(function()
        local info = State.getPowerSenseInfo()
        psActive = type(info) == "table" and info.active == true
    end)
    pcall(function()
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        local psNames = pg and pg:FindFirstChild("PowerSense_Names")
        if psNames and psNames:IsA("LayerCollector") then
            if not psActive then
                if cpuKillState.disabledPowerSenseGui == nil then
                    cpuKillState.disabledPowerSenseGui = { inst = psNames, enabled = psNames.Enabled }
                end
                psNames.Enabled = false
            elseif cpuKillState.disabledPowerSenseGui and cpuKillState.disabledPowerSenseGui.inst == psNames then
                psNames.Enabled = cpuKillState.disabledPowerSenseGui.enabled
                cpuKillState.disabledPowerSenseGui = nil
            end
        end
    end)
    pcall(function()
        local psLocal = Workspace:FindFirstChild("PowerSense_Local")
        if psLocal and not psActive then
            for _, desc in ipairs(psLocal:GetDescendants()) do
                if desc:IsA("Highlight") and desc.Enabled == true then
                    if cpuKillState.disabledSkillLooks[desc] == nil then
                        cpuKillState.disabledSkillLooks[desc] = true
                    end
                    desc.Enabled = false
                end
            end
        end
    end)
    for inst in pairs(cpuKillState.disabledSkillLooks) do
        if not inst or not inst.Parent then
            cpuKillState.disabledSkillLooks[inst] = nil
        end
    end
    local hideOthersActive = false
    if universalCtrl and type(universalCtrl.getPerfMeta) == "function" then
        local okMeta, meta = pcall(universalCtrl.getPerfMeta)
        hideOthersActive = okMeta and type(meta) == "table" and meta.hidePlayers == true
    end
    if hideOthersActive then
        return
    end
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer and plr.Character then
            for _, desc in ipairs(plr.Character:GetDescendants()) do
                if string.find(desc.Name, "SkillLook", 1, true) ~= nil then
                    if desc:IsA("ParticleEmitter") and desc.Enabled == true then
                        if cpuKillState.disabledSkillLooks[desc] == nil then
                            cpuKillState.disabledSkillLooks[desc] = true
                        end
                        desc.Enabled = false
                    else
                        for _, child in ipairs(desc:GetDescendants()) do
                            if child:IsA("ParticleEmitter") and child.Enabled == true then
                                if cpuKillState.disabledSkillLooks[child] == nil then
                                    cpuKillState.disabledSkillLooks[child] = true
                                end
                                child.Enabled = false
                            end
                        end
                    end
                end
            end
        end
    end
end

function cpuKillState.restoreV138Fx()
    if cpuKillState.disabledPowerSenseGui then
        local entry = cpuKillState.disabledPowerSenseGui
        if entry.inst and entry.inst.Parent then
            pcall(function()
                entry.inst.Enabled = entry.enabled
            end)
        end
        cpuKillState.disabledPowerSenseGui = nil
    end
    for inst, wasEnabled in pairs(cpuKillState.disabledSkillLooks) do
        if inst and inst.Parent then
            pcall(function()
                inst.Enabled = wasEnabled
            end)
        end
        cpuKillState.disabledSkillLooks[inst] = nil
    end
    cpuKillState.lastV138FxSweepAt = 0
end

local function sweepEffectExpiryQueue(now)
    local effects = Workspace:FindFirstChild("Effects")
    local writeIdx = 1
    local count = 0
    for readIdx = 1, #effectExpiryQueue do
        local entry = effectExpiryQueue[readIdx]
        local inst = entry and entry.inst
        if (not inst) or (not inst.Parent) then
            count = count + 1
        elseif now >= entry.expireAt then
            if effects and inst.Parent == effects then
                if cpuKillState.isActivePlayerAuraOrSkill(inst) then
                    effectExpiryQueue[writeIdx] = { inst = inst, expireAt = now + PHASE2_LIMITS.EFFECT_QUEUE_TTL_SEC }
                    writeIdx = writeIdx + 1
                else
                    pcall(function()
                        inst:Destroy()
                    end)
                    nukedCount = nukedCount + 1
                    cpuKillState.staleEffectsPurged = cpuKillState.staleEffectsPurged + 1
                    cpuKillState.effectFirstSeenAt[inst] = nil
                    count = count + 1
                end
            else
                cpuKillState.effectFirstSeenAt[inst] = nil
                count = count + 1
            end
        else
            effectExpiryQueue[writeIdx] = entry
            writeIdx = writeIdx + 1
        end
    end
    for i = writeIdx, #effectExpiryQueue do
        effectExpiryQueue[i] = nil
    end
    if effects and isDodgeTrackingActive() then
        for _, child in ipairs(effects:GetChildren()) do
            if not cpuKillState.isActivePlayerAuraOrSkill(child) then
                local seenAt = cpuKillState.effectFirstSeenAt[child]
                if seenAt == nil then
                    cpuKillState.effectFirstSeenAt[child] = now
                elseif (now - seenAt) >= PHASE2_LIMITS.STALE_EFFECT_TTL_SEC then
                    pcall(function()
                        child:Destroy()
                    end)
                    cpuKillState.effectFirstSeenAt[child] = nil
                    nukedCount = nukedCount + 1
                    cpuKillState.staleEffectsPurged = cpuKillState.staleEffectsPurged + 1
                    count = count + 1
                end
            end
        end
    end
    if shouldVfxNuke() then
        local nutFx = Workspace:FindFirstChild("XMAS_Nutcracker_FX")
        if nutFx then
            for _, child in ipairs(nutFx:GetChildren()) do
                local seenAt = cpuKillState.effectFirstSeenAt[child]
                if seenAt == nil then
                    cpuKillState.effectFirstSeenAt[child] = now
                elseif (now - seenAt) >= PHASE2_LIMITS.STALE_EFFECT_TTL_SEC then
                    pcall(function()
                        child:Destroy()
                    end)
                    cpuKillState.effectFirstSeenAt[child] = nil
                    nukedCount = nukedCount + 1
                    cpuKillState.staleEffectsPurged = cpuKillState.staleEffectsPurged + 1
                    count = count + 1
                end
            end
        end
        local directLooks = Workspace:FindFirstChild("SkillLooks")
        if directLooks then
            for _, child in ipairs(directLooks:GetChildren()) do
                local seenAt = cpuKillState.effectFirstSeenAt[child]
                if seenAt == nil then
                    cpuKillState.effectFirstSeenAt[child] = now
                elseif (now - seenAt) >= PHASE2_LIMITS.STALE_EFFECT_TTL_SEC then
                    pcall(function()
                        child:Destroy()
                    end)
                    cpuKillState.effectFirstSeenAt[child] = nil
                    nukedCount = nukedCount + 1
                    cpuKillState.staleEffectsPurged = cpuKillState.staleEffectsPurged + 1
                    count = count + 1
                end
            end
        end
        local effectsLooks = effects and effects:FindFirstChild("SkillLooks") or nil
        if effectsLooks and effectsLooks:IsA("Folder") then
            local dodgeActive = isDodgeTrackingActive()
            for _, child in ipairs(effectsLooks:GetChildren()) do
                if dodgeActive and not suppressedEffects[child] then
                    suppressEffectVisuals(child)
                end
                local seenAt = cpuKillState.effectFirstSeenAt[child]
                if seenAt == nil then
                    cpuKillState.effectFirstSeenAt[child] = now
                elseif (now - seenAt) >= PHASE2_LIMITS.STALE_EFFECT_TTL_SEC then
                    pcall(function()
                        child:Destroy()
                    end)
                    cpuKillState.effectFirstSeenAt[child] = nil
                    nukedCount = nukedCount + 1
                    cpuKillState.staleEffectsPurged = cpuKillState.staleEffectsPurged + 1
                    count = count + 1
                end
            end
        end
    end
    return count
end

local function sweepDropConnQueue(now, forceAll)
    local writeIdx = 1
    local count = 0
    for readIdx = 1, #dropConnQueue do
        local entry = dropConnQueue[readIdx]
        local inst = entry and entry.inst
        if forceAll or (not inst) or (not inst.Parent) or now >= entry.expireAt then
            if entry and entry.conn then
                pcall(function()
                    entry.conn:Disconnect()
                end)
            end
            count = count + 1
        else
            dropConnQueue[writeIdx] = entry
            writeIdx = writeIdx + 1
        end
    end
    for i = writeIdx, #dropConnQueue do
        dropConnQueue[i] = nil
    end
    return count
end

local function attachSpecialFolderListener(folder)
    if not folder or not folder.Parent then
        return
    end
    local name = folder.Name
    if name == "SpecialSkillVFX_Local" then
        if specialVfxConn and specialVfxConn.Connected then
            return
        end
        if specialVfxConn then
            pcall(function()
                specialVfxConn:Disconnect()
            end)
        end
        specialVfxConn = folder.ChildAdded:Connect(function(child)
            if not shouldVfxNuke() then
                return
            end
            if isDodgeTrackingActive() then
                task.defer(function()
                    if child and child.Parent then
                        suppressEffectVisuals(child)
                    end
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
    elseif name == "SpecialChainLinks" then
        if chainLinksConn and chainLinksConn.Connected then
            return
        end
        if chainLinksConn then
            pcall(function()
                chainLinksConn:Disconnect()
            end)
        end
        chainLinksConn = folder.ChildAdded:Connect(function(child)
            if not shouldVfxNuke() then
                return
            end
            task.defer(function()
                pcall(function()
                    if child and child.Parent then
                        if isDodgeTrackingActive() then
                            suppressEffectVisuals(child)
                        else
                            child:Destroy()
                            nukedCount = nukedCount + 1
                        end
                    end
                end)
            end)
        end)
    elseif name == "XMAS_Nutcracker_FX" then
        if cpuKillState.nutcrackerFxConn and cpuKillState.nutcrackerFxConn.Connected then
            return
        end
        if cpuKillState.nutcrackerFxConn then
            pcall(function()
                cpuKillState.nutcrackerFxConn:Disconnect()
            end)
        end
        cpuKillState.nutcrackerFxConn = folder.ChildAdded:Connect(function(child)
            if not shouldVfxNuke() then
                return
            end
            cpuKillState.effectFirstSeenAt[child] = os.clock()
            if isDodgeTrackingActive() then
                task.defer(suppressEffectVisuals, child)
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

local function ensureSpecialFolderListeners()
    if not shouldVfxNuke() then
        return
    end
    local sv = Workspace:FindFirstChild("SpecialSkillVFX_Local")
    if sv then
        attachSpecialFolderListener(sv)
    end
    local cl = Workspace:FindFirstChild("SpecialChainLinks")
    if cl then
        attachSpecialFolderListener(cl)
    end
    local nutFx = Workspace:FindFirstChild("XMAS_Nutcracker_FX")
    if nutFx then
        attachSpecialFolderListener(nutFx)
    end
    if not (wsFolderConn and wsFolderConn.Connected) then
        if wsFolderConn then
            pcall(function()
                wsFolderConn:Disconnect()
            end)
        end
        wsFolderConn = Workspace.ChildAdded:Connect(function(child)
            if not shouldVfxNuke() then
                return
            end
            local n = child.Name
            if n == "SpecialSkillVFX_Local" or n == "SpecialChainLinks" or n == "XMAS_Nutcracker_FX" then
                attachSpecialFolderListener(child)
            elseif SKILL_DEBRIS_NAMES[n] then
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

local function disconnectVfxListeners()
    if effectsConn then
        pcall(function()
            effectsConn:Disconnect()
        end)
        effectsConn = nil
    end
    if specialVfxConn then
        pcall(function()
            specialVfxConn:Disconnect()
        end)
        specialVfxConn = nil
    end
    if chainLinksConn then
        pcall(function()
            chainLinksConn:Disconnect()
        end)
        chainLinksConn = nil
    end
    if cpuKillState.nutcrackerFxConn then
        pcall(function()
            cpuKillState.nutcrackerFxConn:Disconnect()
        end)
        cpuKillState.nutcrackerFxConn = nil
    end
    if wsFolderConn then
        pcall(function()
            wsFolderConn:Disconnect()
        end)
        wsFolderConn = nil
    end
end

local function cleanEffectsFolder()
    local cleaned = 0
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        local dodgeActive = isDodgeTrackingActive()
        for _, child in ipairs(effects:GetChildren()) do
            if cpuKillState.isProtectedEffectContainer(child) then
                if dodgeActive then
                    for _, sub in ipairs(child:GetChildren()) do
                        suppressEffectVisuals(sub)
                        cleaned = cleaned + 1
                    end
                end
            elseif dodgeActive then
                suppressEffectVisuals(child)
                cleaned = cleaned + 1
            else
                pcall(function()
                    child:Destroy()
                    nukedCount = nukedCount + 1
                    cleaned = cleaned + 1
                end)
            end
        end
    end
    if shouldVfxNuke() then
        cleaned = cleaned + cleanSpecialFolder("SpecialSkillVFX_Local")
        cleaned = cleaned + cleanSpecialFolder("SpecialChainLinks")
        cleaned = cleaned + cleanSpecialFolder("XMAS_Nutcracker_FX")
        cleaned = cleaned + cleanDirectSkillDebris()
    end
    return cleaned
end

function PerfService.applyVfxNuke(enabled)
    local target = enabled == true
    if target == vfxNukeApplied and ((not target) or (effectsConn ~= nil and effectsConn.Connected)) then
        if target then
            ensureSpecialFolderListeners()
        end
        return
    end
    vfxNukeApplied = target
    disconnectVfxListeners()
    if not target then
        return
    end
    cleanEffectsFolder()
    ensureSpecialFolderListeners()
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        effectsConn = effects.ChildAdded:Connect(function(child)
            if not shouldVfxNuke() then
                return
            end
            if cpuKillState.isProtectedEffectContainer(child) then
                return
            end
            if isDodgeTrackingActive() then
                cpuKillState.effectFirstSeenAt[child] = os.clock()
                task.defer(function()
                    if child and child.Parent then
                        suppressEffectVisuals(child)
                    end
                end)
                pushBoundedQueue(effectExpiryQueue, {
                    inst = child,
                    expireAt = os.clock() + PHASE2_LIMITS.EFFECT_QUEUE_TTL_SEC,
                }, PHASE2_LIMITS.MAX_EFFECT_QUEUE)
            else
                task.defer(function()
                    pcall(function()
                        if child and child.Parent and not cpuKillState.isProtectedEffectContainer(child) then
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

local function suppressDropVfxInstance(inst)
    if not inst or not inst.Parent then
        return
    end
    suppressEffectVisuals(inst)
    local okConn, conn = pcall(function()
        return inst.DescendantAdded:Connect(function(desc)
            if desc and desc.Parent and shouldHideDropVfx() then
                pcall(suppressSingleVisual, desc)
            end
        end)
    end)
    if okConn and conn then
        pushBoundedQueue(dropConnQueue, {
            inst = inst,
            conn = conn,
            expireAt = os.clock() + PHASE2_LIMITS.DROP_CONN_TTL_SEC,
        }, PHASE2_LIMITS.MAX_DROP_CONN_QUEUE, function(evicted)
            if evicted.conn then
                pcall(function()
                    evicted.conn:Disconnect()
                end)
            end
        end)
    end
end

local function cleanWorkspaceDropVfx()
    for _, child in ipairs(Workspace:GetChildren()) do
        if isDropVfxInstance(child) then
            suppressDropVfxInstance(child)
        end
    end
end

local function suppressXpPopupFrames(hide)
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
        if child.Name == "Claim_Item_Frame" and child:IsA("GuiObject") and hide and Config.get("pack_suppress_popup") == true then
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

local function disconnectScreenGuiConnIfIdle()
    if sgConn and (not shouldHideDropVfx()) and (not shouldHideXpPopups()) then
        pcall(function()
            sgConn:Disconnect()
        end)
        sgConn = nil
    end
end

local function attachScreenGuiConn()
    if not shouldHideDropVfx() and not shouldHideXpPopups() then
        disconnectScreenGuiConnIfIdle()
        return
    end
    if sgConn and sgConn.Connected then
        return
    end
    if sgConn then
        pcall(function()
            sgConn:Disconnect()
        end)
        sgConn = nil
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    if sg then
        sgConn = sg.ChildAdded:Connect(function(child)
            if XP_FRAME_NAMES[child.Name] and child:IsA("GuiObject") and shouldHideXpPopups() then
                pcall(function()
                    child.Visible = false
                end)
            elseif child.Name == "Claim_Item_Frame" and child:IsA("GuiObject") and shouldHideDropVfx() and Config.get("pack_suppress_popup") == true then
                pcall(function()
                    child.Visible = false
                end)
            end
        end)
    end
end

function PerfService.applyHideXpPopups(enabled)
    local target = enabled == true
    cpuKillState.hideXpPopupsApplied = target
    suppressXpPopupFrames(target)
    if target then
        attachScreenGuiConn()
    else
        disconnectScreenGuiConnIfIdle()
    end
end

function PerfService.applyHideDropVfx(enabled)
    local target = enabled == true
    if target == hideDropVfxApplied and ((not target) or (wsDropConn ~= nil and wsDropConn.Connected)) then
        if target then
            attachScreenGuiConn()
        else
            disconnectScreenGuiConnIfIdle()
        end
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
    if not target then
        sweepDropConnQueue(os.clock(), true)
        suppressScreenGuiPopups(false)
        suppressLowHealthGui(shouldSuppressLowHealth())
        disconnectScreenGuiConnIfIdle()
        return
    end

    cleanWorkspaceDropVfx()
    suppressScreenGuiPopups(true)
    suppressLowHealthGui(true)

    wsDropConn = Workspace.ChildAdded:Connect(function(child)
        if shouldHideDropVfx() and isDropVfxInstance(child) then
            task.defer(function()
                if child and child.Parent then
                    suppressDropVfxInstance(child)
                end
            end)
        end
    end)

    attachScreenGuiConn()
end

-- --- Streamer Privacy Mode ---
local PRIVACY_HRP_TAGS = {
    SPTS_PN_BG = true,
    SPTS_RK_BG = true,
    SPTS_LT_BG = true,
}

local function setKillLogGuiVisible(visible)
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local killLogBg = pg and pg:FindFirstChild("KillLog_BG")
    if killLogBg and killLogBg:IsA("GuiObject") then
        pcall(function()
            killLogBg.Visible = visible
        end)
    elseif killLogBg and killLogBg:IsA("ScreenGui") then
        pcall(function()
            killLogBg.Enabled = visible
        end)
    end
end

local function setOverheadTagsVisible(char, visible)
    if char then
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
        local hrp = char:FindFirstChild("HumanoidRootPart")
        if hrp then
            for _, child in ipairs(hrp:GetChildren()) do
                if PRIVACY_HRP_TAGS[child.Name] and child:IsA("BillboardGui") then
                    pcall(function()
                        child.Enabled = visible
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
    setKillLogGuiVisible(visible)
end

local function disconnectPrivacyConns()
    if privacyCharConn then
        pcall(function()
            privacyCharConn:Disconnect()
        end)
        privacyCharConn = nil
    end
    if privacyDescConn then
        pcall(function()
            privacyDescConn:Disconnect()
        end)
        privacyDescConn = nil
    end
end

local function bindPrivacyCharDesc(char)
    if privacyDescConn then
        pcall(function()
            privacyDescConn:Disconnect()
        end)
        privacyDescConn = nil
    end
    if not char or not privacyApplied then
        return
    end
    local ok, conn = pcall(function()
        return char.DescendantAdded:Connect(function(desc)
            if privacyApplied and desc and desc:IsA("BillboardGui") then
                if PRIVACY_HRP_TAGS[desc.Name]
                    or (desc.Parent and (desc.Parent.Name == "Head" or desc.Parent == char))
                then
                    pcall(function()
                        desc.Enabled = false
                    end)
                end
            end
        end)
    end)
    if ok then
        privacyDescConn = conn
    end
end

function PerfService.applyStreamerPrivacy(enabled)
    local target = enabled == true
    if target == privacyApplied then
        return
    end
    privacyApplied = target
    disconnectPrivacyConns()

    if LocalPlayer and LocalPlayer.Character then
        setOverheadTagsVisible(LocalPlayer.Character, not privacyApplied)
        if privacyApplied then
            bindPrivacyCharDesc(LocalPlayer.Character)
        end
    else
        setKillLogGuiVisible(not privacyApplied)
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
        local curChatTag = type(data) == "table" and type(data.Settings) == "table" and data.Settings.Show_TPLbPos_ChatTag
        if curChatTag == nil and LocalPlayer then
            curChatTag = LocalPlayer:GetAttribute("Show_TPLbPos_ChatTag")
        end
        if privacyApplied then
            cpuKillState.prevChatTagSetting = curChatTag
            if curChatTag ~= false then
                State.fireRemote({ "Setting", "Show_TPLbPos_ChatTag", false })
            end
        else
            local restoreVal = cpuKillState.prevChatTagSetting
            cpuKillState.prevChatTagSetting = nil
            if restoreVal == true then
                State.fireRemote({ "Setting", "Show_TPLbPos_ChatTag", true })
            end
        end
    end)

    if privacyApplied and LocalPlayer then
        privacyCharConn = LocalPlayer.CharacterAdded:Connect(function(char)
            if privacyApplied then
                bindPrivacyCharDesc(char)
            end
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
    if renderDisabled == true then
        cpuKillState.adaptiveFpsMode = "3D_OFF_15"
        cpuKillState.adaptiveFpsTarget = 15
    elseif Config.get("perf_adaptive_fps") ~= true then
        cpuKillState.adaptiveFpsMode = "OFF"
        cpuKillState.adaptiveFpsTarget = 0
    end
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
        QualityLevel = nil,
        Terrain = nil,
    }
    pcall(function()
        savedLighting.QualityLevel = settings().Rendering.QualityLevel
    end)
    pcall(function()
        local terrain = Workspace:FindFirstChildOfClass("Terrain")
        if terrain then
            savedLighting.Terrain = {
                WaterWaveSize = terrain.WaterWaveSize,
                WaterWaveSpeed = terrain.WaterWaveSpeed,
                WaterReflectance = terrain.WaterReflectance,
                WaterTransparency = terrain.WaterTransparency,
            }
        end
    end)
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
        if savedLighting.QualityLevel ~= nil then
            pcall(function()
                settings().Rendering.QualityLevel = savedLighting.QualityLevel
            end)
        end
        if savedLighting.Terrain then
            local terrain = Workspace:FindFirstChildOfClass("Terrain")
            if terrain then
                terrain.WaterWaveSize = savedLighting.Terrain.WaterWaveSize
                terrain.WaterWaveSpeed = savedLighting.Terrain.WaterWaveSpeed
                terrain.WaterReflectance = savedLighting.Terrain.WaterReflectance
                terrain.WaterTransparency = savedLighting.Terrain.WaterTransparency
            end
        end
    end)
    savedLighting = nil
end

local function disableFxTree(root)
    if not root then
        return
    end
    local function handle(inst)
        if inst:IsA("Light")
            or inst:IsA("ParticleEmitter")
            or inst:IsA("Beam")
            or inst:IsA("Trail")
            or inst:IsA("Fire")
            or inst:IsA("Smoke")
            or inst:IsA("Sparkles")
        then
            if savedMapFx[inst] == nil then
                savedMapFx[inst] = inst.Enabled
            end
            inst.Enabled = false
        end
    end
    pcall(handle, root)
    for _, desc in ipairs(root:GetDescendants()) do
        pcall(handle, desc)
    end
end

-- --- SPTS v1.35 AFK CPU Kill-Switches ---
local function parkTextureChildren(container)
    if not container then
        return 0
    end
    local count = 0
    for _, child in ipairs(container:GetChildren()) do
        if child:IsA("Texture") and cpuKillState.parkedTextures[child] == nil then
            local origParent = child.Parent
            local ok = pcall(function()
                child.Parent = nil
            end)
            if ok and origParent then
                cpuKillState.parkedTextures[child] = origParent
                cpuKillState.cpuFxSuppressedCount = cpuKillState.cpuFxSuppressedCount + 1
                count = count + 1
            end
        end
    end
    return count
end

local function applyVolcanoLavaKillSwitch()
    local map = Workspace:FindFirstChild("Map")
    local volcano = nil
    local lavaPart2 = nil

    if map then
        local td = map:FindFirstChild("Training_Decorations")
        local bt = td and td:FindFirstChild("BodyToughness")
        volcano = bt and bt:FindFirstChild("Volcano")
        if not volcano then
            volcano = map:FindFirstChild("Volcano", true)
        end
        local ta = map:FindFirstChild("TrainingArea")
        lavaPart2 = ta and ta:FindFirstChild("LavaPart2")
        if not lavaPart2 then
            lavaPart2 = map:FindFirstChild("LavaPart2", true)
        end
    end
    if not volcano then
        volcano = Workspace:FindFirstChild("Volcano", true)
    end
    if not lavaPart2 then
        lavaPart2 = Workspace:FindFirstChild("LavaPart2", true)
    end

    local lava = volcano and volcano:FindFirstChild("Lava")
    if lava then
        for _, child in ipairs(lava:GetChildren()) do
            if child.Name == "LavaPart" then
                pcall(parkTextureChildren, child)
            end
        end
    end
    if lavaPart2 then
        pcall(parkTextureChildren, lavaPart2)
    end
end

local function isRankOrSquadBillboard(bb)
    if not bb or not bb:IsA("BillboardGui") then
        return false
    end
    if RANK_OVERHEAD_TAGS[bb.Name] then
        return true
    end
    local lowerName = string.lower(bb.Name)
    return string.find(lowerName, "rank", 1, true) ~= nil
        or string.find(lowerName, "squad", 1, true) ~= nil
end

local function suppressOverheadCpuNode(inst)
    if not inst or not inst.Parent then
        return
    end
    if inst.Name == "RankFx_Shine" and inst:IsA("GuiObject") then
        pcall(function()
            if cpuKillState.disabledRankFx[inst] == nil then
                cpuKillState.disabledRankFx[inst] = inst.Visible
                cpuKillState.cpuFxSuppressedCount = cpuKillState.cpuFxSuppressedCount + 1
            end
            inst.Visible = false
        end)
        for _, child in ipairs(inst:GetChildren()) do
            if child:IsA("UIGradient") then
                pcall(function()
                    if cpuKillState.disabledGradients[child] == nil then
                        cpuKillState.disabledGradients[child] = child.Enabled
                        cpuKillState.cpuFxSuppressedCount = cpuKillState.cpuFxSuppressedCount + 1
                    end
                    child.Enabled = false
                end)
            end
        end
    elseif inst:IsA("UIGradient") then
        local cur = inst.Parent
        local inOverhead = false
        while cur and cur ~= Workspace and cur ~= game do
            if isRankOrSquadBillboard(cur) then
                inOverhead = true
                break
            end
            cur = cur.Parent
        end
        if inOverhead then
            pcall(function()
                if cpuKillState.disabledGradients[inst] == nil then
                    cpuKillState.disabledGradients[inst] = inst.Enabled
                    cpuKillState.cpuFxSuppressedCount = cpuKillState.cpuFxSuppressedCount + 1
                end
                inst.Enabled = false
            end)
        end
    end
end

local function sweepCharacterOverheadFx(char)
    if not char then
        return
    end
    for _, desc in ipairs(char:GetDescendants()) do
        if desc.Name == "RankFx_Shine" or desc:IsA("UIGradient") then
            suppressOverheadCpuNode(desc)
        end
    end
end

local function disconnectCpuPlayerConns(plr)
    local dc = cpuKillState.charDescConns[plr]
    if dc then
        pcall(function()
            dc:Disconnect()
        end)
        cpuKillState.charDescConns[plr] = nil
    end
    local pc = cpuKillState.playerConns[plr]
    if pc then
        pcall(function()
            pc:Disconnect()
        end)
        cpuKillState.playerConns[plr] = nil
    end
end

local function bindCpuPlayerChar(plr, char)
    local prevDc = cpuKillState.charDescConns[plr]
    if prevDc then
        pcall(function()
            prevDc:Disconnect()
        end)
        cpuKillState.charDescConns[plr] = nil
    end
    if not char or not potatoApplied then
        return
    end
    sweepCharacterOverheadFx(char)
    local ok, conn = pcall(function()
        return char.DescendantAdded:Connect(function(desc)
            if potatoApplied and (desc.Name == "RankFx_Shine" or desc:IsA("UIGradient")) then
                suppressOverheadCpuNode(desc)
            end
        end)
    end)
    if ok and conn then
        cpuKillState.charDescConns[plr] = conn
    end
end

local function bindCpuPlayer(plr)
    if not plr or not potatoApplied then
        return
    end
    disconnectCpuPlayerConns(plr)
    if plr.Character then
        bindCpuPlayerChar(plr, plr.Character)
    end
    local ok, conn = pcall(function()
        return plr.CharacterAdded:Connect(function(newChar)
            if potatoApplied then
                task.defer(bindCpuPlayerChar, plr, newChar)
            end
        end)
    end)
    if ok and conn then
        cpuKillState.playerConns[plr] = conn
    end
end

local function sweepAllPlayersOverheadFx()
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr.Character then
            pcall(sweepCharacterOverheadFx, plr.Character)
        end
    end
end

local function disconnectCpuKillListeners()
    if cpuKillState.playerAddedConn then
        pcall(function()
            cpuKillState.playerAddedConn:Disconnect()
        end)
        cpuKillState.playerAddedConn = nil
    end
    if cpuKillState.playerRemovingConn then
        pcall(function()
            cpuKillState.playerRemovingConn:Disconnect()
        end)
        cpuKillState.playerRemovingConn = nil
    end
    for plr in pairs(cpuKillState.playerConns) do
        disconnectCpuPlayerConns(plr)
    end
    for plr, dc in pairs(cpuKillState.charDescConns) do
        if dc then
            pcall(function()
                dc:Disconnect()
            end)
        end
        cpuKillState.charDescConns[plr] = nil
    end
end

local function applyRankAndSquadCpuKillSwitch()
    disconnectCpuKillListeners()
    for _, plr in ipairs(Players:GetPlayers()) do
        bindCpuPlayer(plr)
    end
    local okAdd, addConn = pcall(function()
        return Players.PlayerAdded:Connect(function(plr)
            if potatoApplied then
                bindCpuPlayer(plr)
            end
        end)
    end)
    if okAdd and addConn then
        cpuKillState.playerAddedConn = addConn
    end
    local okRem, remConn = pcall(function()
        return Players.PlayerRemoving:Connect(function(plr)
            disconnectCpuPlayerConns(plr)
            for fx in pairs(cpuKillState.disabledRankFx) do
                if not fx or not fx.Parent then
                    cpuKillState.disabledRankFx[fx] = nil
                end
            end
            for grad in pairs(cpuKillState.disabledGradients) do
                if not grad or not grad.Parent then
                    cpuKillState.disabledGradients[grad] = nil
                end
            end
        end)
    end)
    if okRem and remConn then
        cpuKillState.playerRemovingConn = remConn
    end
end

local function restoreCpuKillSwitches()
    disconnectCpuKillListeners()
    for tex, origParent in pairs(cpuKillState.parkedTextures) do
        if tex and origParent and origParent.Parent then
            pcall(function()
                tex.Parent = origParent
            end)
        end
        cpuKillState.parkedTextures[tex] = nil
    end
    for fx, wasVisible in pairs(cpuKillState.disabledRankFx) do
        if fx and fx.Parent then
            pcall(function()
                fx.Visible = wasVisible
            end)
        end
        cpuKillState.disabledRankFx[fx] = nil
    end
    for grad, wasEnabled in pairs(cpuKillState.disabledGradients) do
        if grad and grad.Parent then
            pcall(function()
                grad.Enabled = wasEnabled
            end)
        end
        cpuKillState.disabledGradients[grad] = nil
    end
end

local function applyModernNightAndMapKillSwitch(gen)
    pcall(RunService.UnbindFromRenderStep, RunService, "Modern_NightGrade")
    pcall(applyVolcanoLavaKillSwitch)
    pcall(applyRankAndSquadCpuKillSwitch)
    for _, tag in ipairs({ "Modern_StreetLight", "Modern_Lantern" }) do
        pcall(function()
            for _, tagged in ipairs(CollectionService:GetTagged(tag)) do
                disableFxTree(tagged)
            end
        end)
    end
    local map = Workspace:FindFirstChild("Map")
    if map then
        local myGen = gen or potatoGen
        task.spawn(function()
            local descendants = map:GetDescendants()
            for i = 1, #descendants do
                if (not potatoApplied) or myGen ~= potatoGen then
                    return
                end
                local inst = descendants[i]
                if inst:IsA("Light")
                    or inst:IsA("ParticleEmitter")
                    or inst:IsA("Beam")
                    or inst:IsA("Trail")
                    or inst:IsA("Fire")
                    or inst:IsA("Smoke")
                    or inst:IsA("Sparkles")
                then
                    pcall(function()
                        if savedMapFx[inst] == nil then
                            savedMapFx[inst] = inst.Enabled
                        end
                        inst.Enabled = false
                    end)
                end
                if (i % 400) == 0 then
                    task.wait()
                end
            end
        end)
    end
end

local function restoreMapFx()
    restoreCpuKillSwitches()
    for inst, wasEnabled in pairs(savedMapFx) do
        if inst and inst.Parent then
            pcall(function()
                inst.Enabled = wasEnabled
            end)
        end
        savedMapFx[inst] = nil
    end
end

function PerfService.applyExtremeAfk(enabled)
    local target = enabled == true
    if target == potatoApplied then
        return
    end
    potatoApplied = target
    potatoGen = potatoGen + 1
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
        pcall(function()
            settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
        end)
        pcall(function()
            local terrain = Workspace:FindFirstChildOfClass("Terrain")
            if terrain then
                terrain.WaterWaveSize = 0
                terrain.WaterWaveSpeed = 0
                terrain.WaterReflectance = 0
                terrain.WaterTransparency = 1
            end
        end)
        applyModernNightAndMapKillSwitch(potatoGen)
        PerfService.applyVfxNuke(true)
        PerfService.applyHideDropVfx(true)
        PerfService.applyHideXpPopups(Config.get("perf_hide_xp_popups") == true)
        suppressLowHealthGui(true)
        if universalCtrl and type(universalCtrl.setLowGfx) == "function" then
            pcall(universalCtrl.setLowGfx, true)
        end
        if universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
            pcall(universalCtrl.setHidePlayers, true)
        end
        Watcher.recordAction("PERF", "Extreme AFK / Potato Mode enabled")
        notify("Extreme AFK", "Potato Mode & VFX Nuker enabled", 3, "cpu")
    else
        restoreLighting()
        restoreMapFx()
        PerfService.applyVfxNuke(Config.get("perf_vfx_nuke") == true)
        PerfService.applyHideDropVfx(Config.get("perf_hide_drop_vfx") == true)
        PerfService.applyHideXpPopups(Config.get("perf_hide_xp_popups") == true)
        suppressLowHealthGui(shouldSuppressLowHealth())
        if universalCtrl and type(universalCtrl.setLowGfx) == "function" then
            pcall(universalCtrl.setLowGfx, false)
        end
        if universalCtrl and type(universalCtrl.setHidePlayers) == "function" then
            pcall(universalCtrl.setHidePlayers, false)
        end
        Watcher.recordAction("PERF", "Extreme AFK / Potato Mode disabled")
    end
end

-- --- Runtime Memory Purger ---
local function readTotalMemoryMb()
    local ok, mb = pcall(function()
        return Stats:GetTotalMemoryUsageMb()
    end)
    if ok and type(mb) == "number" then
        return mb
    end
    return 0
end

function PerfService.purgeRuntimeGarbage()
    local beforeMb = readTotalMemoryMb()
    local now = os.clock()
    local cleaned = 0
    cleaned = cleaned + cleanSpecialFolder("SpecialSkillVFX_Local")
    cleaned = cleaned + cleanSpecialFolder("SpecialChainLinks")
    cleaned = cleaned + cleanDirectSkillDebris()
    cleaned = cleaned + sweepEffectExpiryQueue(now)
    cleaned = cleaned + sweepDropConnQueue(now, false)
    if potatoApplied then
        pcall(sweepAllPlayersOverheadFx)
    end
    local effects = Workspace:FindFirstChild("Effects")
    if effects then
        local dodgeActive = isDodgeTrackingActive()
        for _, child in ipairs(effects:GetChildren()) do
            if cpuKillState.isProtectedEffectContainer(child) then
                if dodgeActive then
                    for _, sub in ipairs(child:GetChildren()) do
                        if cpuKillState.effectFirstSeenAt[sub] == nil then
                            cpuKillState.effectFirstSeenAt[sub] = now
                        end
                        if not suppressedEffects[sub] then
                            suppressEffectVisuals(sub)
                        end
                    end
                end
            elseif dodgeActive then
                if cpuKillState.effectFirstSeenAt[child] == nil then
                    cpuKillState.effectFirstSeenAt[child] = now
                end
                if not suppressedEffects[child] then
                    suppressEffectVisuals(child)
                end
            elseif not cpuKillState.isActivePlayerAuraOrSkill(child) then
                pcall(function()
                    child:Destroy()
                    nukedCount = nukedCount + 1
                    cleaned = cleaned + 1
                end)
                cpuKillState.effectFirstSeenAt[child] = nil
            end
        end
    end
    for inst in pairs(cpuKillState.effectFirstSeenAt) do
        if not inst or not inst.Parent then
            cpuKillState.effectFirstSeenAt[inst] = nil
        end
    end
    for inst in pairs(suppressedEffects) do
        if not inst or not inst.Parent then
            suppressedEffects[inst] = nil
            cleaned = cleaned + 1
        end
    end
    for tex, origParent in pairs(cpuKillState.parkedTextures) do
        if (not tex) or (not origParent) or (not origParent.Parent) then
            cpuKillState.parkedTextures[tex] = nil
            cleaned = cleaned + 1
        end
    end
    for fx in pairs(cpuKillState.disabledRankFx) do
        if not fx or not fx.Parent then
            cpuKillState.disabledRankFx[fx] = nil
            cleaned = cleaned + 1
        end
    end
    for grad in pairs(cpuKillState.disabledGradients) do
        if not grad or not grad.Parent then
            cpuKillState.disabledGradients[grad] = nil
            cleaned = cleaned + 1
        end
    end
    for inst in pairs(cpuKillState.disabledSkillLooks) do
        if not inst or not inst.Parent then
            cpuKillState.disabledSkillLooks[inst] = nil
            cleaned = cleaned + 1
        end
    end
    local afterMb = readTotalMemoryMb()
    return {
        beforeMb = beforeMb,
        afterMb = afterMb,
        freedMb = math.max(0, beforeMb - afterMb),
        cleaned = cleaned,
    }
end

-- --- Lifecycle ---
function PerfService.init()
    if Config.get("perf_vfx_nuke") == true then
        PerfService.applyVfxNuke(true)
    end
    if Config.get("perf_hide_drop_vfx") == true then
        PerfService.applyHideDropVfx(true)
    end
    if Config.get("perf_hide_xp_popups") == true then
        PerfService.applyHideXpPopups(true)
    end
    if Config.get("perf_extreme_afk") == true then
        PerfService.applyExtremeAfk(true)
    end
    if Config.get("perf_3d_disabled") == true then
        PerfService.set3dRenderDisabled(true)
    else
        applyFpsCapFor3d(false)
    end
    if Config.get("perf_streamer_privacy") == true then
        PerfService.applyStreamerPrivacy(true)
    end
end

function cpuKillState.stepAdaptiveFps(now)
    if renderDisabled == true then
        cpuKillState.adaptiveFpsMode = "3D_OFF_15"
        cpuKillState.adaptiveFpsTarget = 15
        return
    end
    if Config.get("perf_adaptive_fps") ~= true then
        if cpuKillState.adaptiveFpsMode == "3D_OFF_15" then
            cpuKillState.adaptiveFpsMode = "OFF"
            cpuKillState.adaptiveFpsTarget = 0
        elseif cpuKillState.adaptiveFpsMode ~= "OFF" then
            cpuKillState.adaptiveFpsMode = "OFF"
            cpuKillState.adaptiveFpsTarget = 0
            applyFpsCapFor3d(false)
        end
        return
    end
    local isPvpDemand = (Config.get("rep_enabled") == true)
        or (State.isCounterAttacking == true)
        or (State.activeMode == "Rep")
        or (State.activeMode == "Counter")
    local isHighDemand = isPvpDemand
        or (State.isCombatEngaged == true)
        or (State.isUltraInstinctDodging == true)
        or (State.isBtRetreating == true)
        or (State.isQuestTalking == true)
        or (State.activeMode == "Combat")
    if isPvpDemand then
        cpuKillState.adaptiveFpsPvpUntil = now + 6.0
    end
    if isHighDemand then
        cpuKillState.adaptiveFpsHighUntil = math.max(tonumber(cpuKillState.adaptiveFpsHighUntil) or 0, now + 5.0)
    end
    local wantFps = 15
    local wantMode = "AFK_15"
    if now < (cpuKillState.adaptiveFpsPvpUntil or 0) then
        wantFps = 60
        wantMode = "PVP_60"
    elseif now < (cpuKillState.adaptiveFpsHighUntil or 0) then
        wantFps = 30
        wantMode = "HIGH_30"
    end
    local curTarget = tonumber(cpuKillState.adaptiveFpsTarget) or 0
    local isUpshift = wantFps > curTarget
    if wantFps ~= curTarget and (isUpshift or (now - (cpuKillState.lastAdaptiveFpsAt or 0)) >= 1.0) then
        cpuKillState.adaptiveFpsTarget = wantFps
        cpuKillState.adaptiveFpsMode = wantMode
        cpuKillState.lastAdaptiveFpsAt = now
        if type(setfpscap) == "function" then
            pcall(setfpscap, wantFps)
        end
    else
        cpuKillState.adaptiveFpsMode = wantMode
    end
end

function PerfService.stepFast()
    local now = os.clock()
    cpuKillState.stepAdaptiveFps(now)
    if shouldVfxNuke() then
        if not effectsConn or not effectsConn.Connected then
            PerfService.applyVfxNuke(true)
        else
            ensureSpecialFolderListeners()
        end
        if (now - lastChainPurgeAt) >= 15.0 then
            lastChainPurgeAt = now
            cleanSpecialFolder("SpecialChainLinks")
        end
    end
    if shouldHideDropVfx() then
        if not wsDropConn or not wsDropConn.Connected then
            PerfService.applyHideDropVfx(true)
        else
            attachScreenGuiConn()
        end
    end
    if shouldHideXpPopups() then
        if not cpuKillState.hideXpPopupsApplied then
            PerfService.applyHideXpPopups(true)
        else
            attachScreenGuiConn()
        end
    elseif cpuKillState.hideXpPopupsApplied then
        PerfService.applyHideXpPopups(false)
    end
    if shouldSuppressLowHealth() then
        if (not lowHpActive) or pgLowHpConn == nil then
            suppressLowHealthGui(true)
        end
    elseif lowHpActive then
        suppressLowHealthGui(false)
    end
    sweepEffectExpiryQueue(now)
    sweepDropConnQueue(now, false)
    cpuKillState.sweepV138Fx(now)
    if (now - lastGcStepAt) >= 60.0 then
        lastGcStepAt = now
        PerfService.purgeRuntimeGarbage()
    end
end

function PerfService.getStats()
    return {
        nukedCount = nukedCount,
        potatoApplied = potatoApplied,
        renderDisabled = renderDisabled,
        fpsCapManagedBy3d = cpuKillState.fpsCapManagedBy3d == true,
        privacyApplied = privacyApplied,
        cpuFxSuppressedCount = cpuKillState.cpuFxSuppressedCount,
        staleEffectsPurged = cpuKillState.staleEffectsPurged,
        adaptiveFpsMode = tostring(cpuKillState.adaptiveFpsMode or "OFF"),
        adaptiveFpsTarget = tonumber(cpuKillState.adaptiveFpsTarget) or 0,
    }
end

function PerfService.destroy()
    disconnectVfxListeners()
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
    effectExpiryQueue = {}
    cpuKillState.effectFirstSeenAt = setmetatable({}, { __mode = "k" })
    sweepDropConnQueue(os.clock(), true)
    lowHpActive = false
    disconnectLowHealthGuards()
    disconnectPrivacyConns()
    if privacyApplied then
        privacyApplied = false
        if LocalPlayer and LocalPlayer.Character then
            setOverheadTagsVisible(LocalPlayer.Character, true)
        else
            setKillLogGuiVisible(true)
        end
        pcall(function()
            StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, true)
        end)
        pcall(function()
            if cpuKillState.prevChatTagSetting == true then
                State.fireRemote({ "Setting", "Show_TPLbPos_ChatTag", true })
            end
            cpuKillState.prevChatTagSetting = nil
        end)
    end
    suppressScreenGuiPopups(false)
    suppressXpPopupFrames(false)
    cpuKillState.hideXpPopupsApplied = false
    cpuKillState.restoreV138Fx()
    restoreLighting()
    restoreMapFx()
    if renderDisabled then
        pcall(function()
            RunService:Set3dRenderingEnabled(true)
        end)
        renderDisabled = false
        applyFpsCapFor3d(false)
    elseif Config.get("perf_3d_disabled") ~= true then
        applyFpsCapFor3d(false)
    end
    universalCtrl = nil
    toggleSyncFn = nil
    notifier = nil
    vfxNukeApplied = false
    hideDropVfxApplied = false
    potatoApplied = false
    potatoGen = potatoGen + 1
    lastGcStepAt = 0
    lastChainPurgeAt = 0
    cpuKillState.adaptiveFpsMode = "OFF"
    cpuKillState.adaptiveFpsTarget = 0
    cpuKillState.adaptiveFpsHighUntil = 0
    cpuKillState.adaptiveFpsPvpUntil = 0
    cpuKillState.lastAdaptiveFpsAt = 0
end

return PerfService
