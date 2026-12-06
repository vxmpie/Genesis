-- ================= SERVICES =================
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")

-- ================= MODULES =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")

-- ================= CONSTANTS =================
local FX_TAGS = {
    "Spin",
    "Rgb",
    "RgbFrame",
    "ScreenAnim",
    "PatienceBubble",
    "HomeFx",
    "CeilingLight",
    "NearLight",
    "HomeLamp",
}

local ALL_OTHER_LOT_TAGS = {
    "Person",
    "Spin",
    "Rgb",
    "RgbFrame",
    "ScreenAnim",
    "PatienceBubble",
    "HomeFx",
    "CeilingLight",
    "NearLight",
    "HomeLamp",
}

local VIP_TELEPORT_KEYS = {
    computer = true,
    furniture = true,
    decor = true,
    kitchen = true,
    minimart = true,
    home = true,
    cafe = true,
}

local QUICK_TRAVEL_LABELS = {
    computer = "Computer Store",
    furniture = "Furniture Store",
    decor = "Decor Store",
    kitchen = "Kitchen Store",
    minimart = "Minimart",
    home = "Home Store",
    byte = "Professor Byte",
    cafe = "My Cafe",
    floor3 = "Floor 3 Home",
}

-- ================= MODULE =================
local PerfService = {}
local LocalPlayer = Players.LocalPlayer

local function newWeakKeyTable()
    return setmetatable({}, { __mode = "k" })
end

local initialized = false
local universalCtrl = nil
local notifier = nil
local toggleSyncFn = nil

local npcConns = {}
local npcChildConns = newWeakKeyTable()
local nukedModels = newWeakKeyTable()
local nukedNpcCount = 0
local removedNpcTags = {
    Person = newWeakKeyTable(),
    PatienceBubble = newWeakKeyTable(),
}
local hiddenNpcRoots = newWeakKeyTable()

local trafficConns = {}
local removedTrafficTags = newWeakKeyTable()
local hiddenTrafficParts = newWeakKeyTable()
local hiddenTrafficDecals = newWeakKeyTable()
local disabledTrafficFx = newWeakKeyTable()

local otherLotConns = {}
local removedOtherLotTags = {}
local hiddenOtherLotParts = newWeakKeyTable()
local disabledOtherLotFx = newWeakKeyTable()

local fxConns = {}
local removedFxTags = {}
local disabledFxLights = newWeakKeyTable()

local extremeAfkActive = false
local prevFpsCap = "60"
local prevRender3d = false

local lastNpcSweepAt = 0
local lastSavedAt = 0
local lastPopupCheckAt = 0
local lastChimeAt = 0
local quickTravelToken = 0

local function disconnectList(list)
    for _, conn in ipairs(list) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    table.clear(list)
end

local function isInLotsPeople(inst)
    local lots = Workspace:FindFirstChild("Lots")
    if not lots or not inst or not inst:IsDescendantOf(lots) then
        return false, nil, nil
    end
    local cur = inst
    local personModel = nil
    local peopleFolder = nil
    local lotFolder = nil
    while cur and cur ~= lots do
        local parent = cur.Parent
        if parent and parent.Name == "People" and parent.Parent and parent.Parent.Parent == lots then
            personModel = cur
            peopleFolder = parent
            lotFolder = parent.Parent
            break
        end
        cur = parent
    end
    if personModel and peopleFolder and lotFolder then
        return true, lotFolder, personModel
    end
    return false, nil, nil
end

local function isProtectedNpc(inst)
    if not inst then
        return true
    end
    local myChar = LocalPlayer and LocalPlayer.Character
    if myChar and (inst == myChar or inst:IsDescendantOf(myChar)) then
        return true
    end
    local byteTop = Workspace:FindFirstChild("ProfessorByte")
    if byteTop and (inst == byteTop or inst:IsDescendantOf(byteTop)) then
        return true
    end
    local map = Workspace:FindFirstChild("Map")
    local town = map and map:FindFirstChild("Town")
    local byteTown = town and town:FindFirstChild("ProfessorByte")
    if byteTown and (inst == byteTown or inst:IsDescendantOf(byteTown)) then
        return true
    end
    local clientLife = Workspace:FindFirstChild("ClientLife")
    if clientLife and (inst == clientLife or inst:IsDescendantOf(clientLife)) then
        return true
    end
    local inPeople = isInLotsPeople(inst)
    local traffic = Workspace:FindFirstChild("ClientTraffic")
    local inTraffic = traffic ~= nil and inst:IsDescendantOf(traffic)
    if not inPeople and not inTraffic then
        return true
    end
    return false
end

local function hasProximityPromptDescendant(inst)
    if not inst then
        return false
    end
    if inst:IsA("ProximityPrompt") then
        return true
    end
    return inst:FindFirstChildWhichIsA("ProximityPrompt", true) ~= nil
end

local function isVisualStripClass(inst)
    return inst:IsA("Accessory")
        or inst:IsA("Clothing")
        or inst:IsA("Shirt")
        or inst:IsA("Pants")
        or inst:IsA("ShirtGraphic")
        or inst:IsA("BillboardGui")
        or inst:IsA("SurfaceGui")
        or inst:IsA("ParticleEmitter")
        or inst:IsA("Trail")
        or inst:IsA("Beam")
        or inst:IsA("Light")
        or inst:IsA("Highlight")
        or inst:IsA("Decal")
        or inst:IsA("Texture")
end

-- ================= SMART NPC NUKER =================
local function stripMyLotNpcChild(child, rootPart)
    if not child or not child.Parent or child == rootPart then
        return
    end
    if child:IsA("ProximityPrompt") then
        return
    end
    if child:IsA("BasePart") then
        if hasProximityPromptDescendant(child) then
            pcall(function()
                if hiddenNpcRoots[child] == nil then
                    hiddenNpcRoots[child] = {
                        canCollide = child.CanCollide,
                        castShadow = child.CastShadow,
                    }
                end
                child.LocalTransparencyModifier = 1
                child.CanCollide = false
                child.CastShadow = false
            end)
            for _, sub in ipairs(child:GetChildren()) do
                if isVisualStripClass(sub) then
                    pcall(function()
                        sub:Destroy()
                    end)
                end
            end
        else
            pcall(function()
                child:Destroy()
            end)
        end
    elseif isVisualStripClass(child) then
        pcall(function()
            child:Destroy()
        end)
    end
end

local function nukeCafeNpc(model, lotFolder)
    if not model or not model.Parent or isProtectedNpc(model) then
        return
    end
    if not model:IsA("Model") then
        return
    end

    if CollectionService:HasTag(model, "Person") then
        removedNpcTags.Person[model] = true
        pcall(function()
            CollectionService:RemoveTag(model, "Person")
        end)
    end
    if CollectionService:HasTag(model, "PatienceBubble") then
        removedNpcTags.PatienceBubble[model] = true
        pcall(function()
            CollectionService:RemoveTag(model, "PatienceBubble")
        end)
    end
    for _, desc in ipairs(model:GetDescendants()) do
        if CollectionService:HasTag(desc, "PatienceBubble") then
            removedNpcTags.PatienceBubble[desc] = true
            pcall(function()
                CollectionService:RemoveTag(desc, "PatienceBubble")
            end)
        end
    end

    if not nukedModels[model] then
        nukedModels[model] = true
        nukedNpcCount = nukedNpcCount + 1
    end

    local myLot = Movement.getMyLotFolder()
    local isMyLot = (myLot ~= nil and lotFolder == myLot)

    if isMyLot then
        local rootPart = model:FindFirstChild("Root") or model.PrimaryPart
        if rootPart and rootPart:IsA("BasePart") then
            pcall(function()
                if hiddenNpcRoots[rootPart] == nil then
                    hiddenNpcRoots[rootPart] = {
                        canCollide = rootPart.CanCollide,
                        castShadow = rootPart.CastShadow,
                    }
                end
                rootPart.LocalTransparencyModifier = 1
                rootPart.CanCollide = false
                rootPart.CastShadow = false
            end)
            for _, sub in ipairs(rootPart:GetChildren()) do
                if isVisualStripClass(sub) then
                    pcall(function()
                        sub:Destroy()
                    end)
                end
            end
        end

        for _, child in ipairs(model:GetChildren()) do
            stripMyLotNpcChild(child, rootPart)
        end

        if npcChildConns[model] == nil then
            npcChildConns[model] = model.ChildAdded:Connect(function(newChild)
                if Config.get("p_hide_npcs") ~= true then
                    return
                end
                task.defer(function()
                    if not model.Parent or Config.get("p_hide_npcs") ~= true then
                        return
                    end
                    local rp = model:FindFirstChild("Root") or model.PrimaryPart
                    stripMyLotNpcChild(newChild, rp)
                end)
            end)
        end
    else
        for _, desc in ipairs(model:GetDescendants()) do
            if desc:IsA("BasePart") or isVisualStripClass(desc) then
                pcall(function()
                    desc:Destroy()
                end)
            end
        end
    end
end

local function sweepCafeNpcs()
    local lots = Workspace:FindFirstChild("Lots")
    if not lots then
        return
    end
    for _, lot in ipairs(lots:GetChildren()) do
        local people = lot:FindFirstChild("People")
        if people then
            for _, child in ipairs(people:GetChildren()) do
                nukeCafeNpc(child, lot)
            end
        end
    end
end

local function hookLotPeople(lot)
    if not lot then
        return
    end
    local function attachPeople(peopleFolder)
        if not peopleFolder then
            return
        end
        table.insert(npcConns, peopleFolder.ChildAdded:Connect(function(child)
            if Config.get("p_hide_npcs") == true then
                task.defer(nukeCafeNpc, child, lot)
            end
        end))
        for _, child in ipairs(peopleFolder:GetChildren()) do
            nukeCafeNpc(child, lot)
        end
    end

    local people = lot:FindFirstChild("People")
    if people then
        attachPeople(people)
    else
        table.insert(npcConns, lot.ChildAdded:Connect(function(child)
            if child.Name == "People" and Config.get("p_hide_npcs") == true then
                attachPeople(child)
            end
        end))
    end
end

local function applyHideNpcs(enabled)
    disconnectList(npcConns)
    for model, conn in pairs(npcChildConns) do
        pcall(function()
            conn:Disconnect()
        end)
        npcChildConns[model] = nil
    end

    if enabled then
        table.insert(npcConns, CollectionService:GetInstanceAddedSignal("Person"):Connect(function(inst)
            if Config.get("p_hide_npcs") ~= true then
                return
            end
            local inPeople, lotFolder, personModel = isInLotsPeople(inst)
            if inPeople and personModel then
                task.defer(nukeCafeNpc, personModel, lotFolder)
            end
        end))

        local lots = Workspace:FindFirstChild("Lots")
        if lots then
            for _, lot in ipairs(lots:GetChildren()) do
                hookLotPeople(lot)
            end
            table.insert(npcConns, lots.ChildAdded:Connect(function(newLot)
                if Config.get("p_hide_npcs") == true then
                    hookLotPeople(newLot)
                end
            end))
        end
        sweepCafeNpcs()
    else
        for tagName, map in pairs(removedNpcTags) do
            for inst in pairs(map) do
                if inst and inst.Parent then
                    pcall(function()
                        CollectionService:AddTag(inst, tagName)
                    end)
                end
                map[inst] = nil
            end
        end
        for part, orig in pairs(hiddenNpcRoots) do
            if part and part.Parent then
                pcall(function()
                    part.LocalTransparencyModifier = 0
                    if type(orig) == "table" then
                        part.CanCollide = orig.canCollide
                        part.CastShadow = orig.castShadow
                    end
                end)
            end
            hiddenNpcRoots[part] = nil
        end
    end
end

-- ================= STREET TRAFFIC NUKER =================
local function hideTrafficDescendant(inst)
    if not inst or not inst.Parent then
        return
    end
    if CollectionService:HasTag(inst, "Person") then
        removedTrafficTags[inst] = true
        pcall(function()
            CollectionService:RemoveTag(inst, "Person")
        end)
    end
    if inst:IsA("BasePart") then
        pcall(function()
            if hiddenTrafficParts[inst] == nil then
                hiddenTrafficParts[inst] = {
                    canCollide = inst.CanCollide,
                    castShadow = inst.CastShadow,
                }
            end
            inst.LocalTransparencyModifier = 1
            inst.CastShadow = false
            inst.CanCollide = false
        end)
    elseif inst:IsA("Decal") or inst:IsA("Texture") then
        pcall(function()
            if hiddenTrafficDecals[inst] == nil then
                hiddenTrafficDecals[inst] = inst.Transparency
            end
            inst.Transparency = 1
        end)
    elseif inst:IsA("BillboardGui") or inst:IsA("SurfaceGui") or inst:IsA("Light") or inst:IsA("ParticleEmitter") then
        pcall(function()
            if disabledTrafficFx[inst] == nil then
                disabledTrafficFx[inst] = inst.Enabled
            end
            inst.Enabled = false
        end)
    end
end

local function hideTrafficSubtree(root)
    if not root then
        return
    end
    hideTrafficDescendant(root)
    for _, desc in ipairs(root:GetDescendants()) do
        hideTrafficDescendant(desc)
    end
end

local function attachTrafficFolder(traffic)
    if not traffic then
        return
    end
    hideTrafficSubtree(traffic)
    table.insert(trafficConns, traffic.ChildAdded:Connect(function(child)
        if Config.get("p_hide_traffic") == true then
            task.defer(hideTrafficSubtree, child)
        end
    end))
    table.insert(trafficConns, traffic.DescendantAdded:Connect(function(desc)
        if Config.get("p_hide_traffic") == true then
            hideTrafficDescendant(desc)
        end
    end))
end

local function applyHideTraffic(enabled)
    disconnectList(trafficConns)
    if enabled then
        local traffic = Workspace:FindFirstChild("ClientTraffic")
        if traffic then
            attachTrafficFolder(traffic)
        end
        table.insert(trafficConns, Workspace.ChildAdded:Connect(function(child)
            if child.Name == "ClientTraffic" and Config.get("p_hide_traffic") == true then
                attachTrafficFolder(child)
            end
        end))
        table.insert(trafficConns, CollectionService:GetInstanceAddedSignal("Person"):Connect(function(inst)
            if Config.get("p_hide_traffic") ~= true then
                return
            end
            local tr = Workspace:FindFirstChild("ClientTraffic")
            if tr and inst:IsDescendantOf(tr) then
                hideTrafficDescendant(inst)
            end
        end))
    else
        for inst in pairs(removedTrafficTags) do
            if inst and inst.Parent then
                pcall(function()
                    CollectionService:AddTag(inst, "Person")
                end)
            end
            removedTrafficTags[inst] = nil
        end
        for part, orig in pairs(hiddenTrafficParts) do
            if part and part.Parent then
                pcall(function()
                    part.LocalTransparencyModifier = 0
                    if type(orig) == "table" then
                        part.CanCollide = orig.canCollide
                        part.CastShadow = orig.castShadow
                    end
                end)
            end
            hiddenTrafficParts[part] = nil
        end
        for decal, origTransp in pairs(hiddenTrafficDecals) do
            if decal and decal.Parent then
                pcall(function()
                    decal.Transparency = origTransp
                end)
            end
            hiddenTrafficDecals[decal] = nil
        end
        for fx, origEnabled in pairs(disabledTrafficFx) do
            if fx and fx.Parent then
                pcall(function()
                    fx.Enabled = origEnabled
                end)
            end
            disabledTrafficFx[fx] = nil
        end
    end
end

-- ================= HIDE OTHER CAFES =================
local function hideOtherLotDescendant(inst)
    if not inst or not inst.Parent then
        return
    end
    for _, tagName in ipairs(ALL_OTHER_LOT_TAGS) do
        if CollectionService:HasTag(inst, tagName) then
            removedOtherLotTags[tagName] = removedOtherLotTags[tagName] or newWeakKeyTable()
            removedOtherLotTags[tagName][inst] = true
            pcall(function()
                CollectionService:RemoveTag(inst, tagName)
            end)
        end
    end
    if inst:IsA("BasePart") then
        pcall(function()
            if hiddenOtherLotParts[inst] == nil then
                hiddenOtherLotParts[inst] = inst.CastShadow
            end
            inst.LocalTransparencyModifier = 1
            inst.CastShadow = false
        end)
    elseif inst:IsA("SurfaceGui")
        or inst:IsA("BillboardGui")
        or inst:IsA("Light")
        or inst:IsA("ParticleEmitter")
        or inst:IsA("Fire")
        or inst:IsA("Smoke")
    then
        pcall(function()
            if disabledOtherLotFx[inst] == nil then
                disabledOtherLotFx[inst] = inst.Enabled
            end
            inst.Enabled = false
        end)
    end
end

local function processOtherLot(lot)
    local myLot = Movement.getMyLotFolder()
    if not lot or (myLot ~= nil and lot == myLot) then
        return
    end
    table.insert(otherLotConns, lot.DescendantAdded:Connect(function(desc)
        if Config.get("p_hide_other_lots") == true then
            hideOtherLotDescendant(desc)
        end
    end))
    task.spawn(function()
        local descendants = lot:GetDescendants()
        for i = 1, #descendants do
            if Config.get("p_hide_other_lots") ~= true then
                return
            end
            hideOtherLotDescendant(descendants[i])
            if (i % 400) == 0 then
                task.wait()
            end
        end
    end)
end

local function applyHideOtherLots(enabled)
    disconnectList(otherLotConns)
    if enabled then
        local lots = Workspace:FindFirstChild("Lots")
        if lots then
            for _, lot in ipairs(lots:GetChildren()) do
                processOtherLot(lot)
            end
            table.insert(otherLotConns, lots.ChildAdded:Connect(function(newLot)
                if Config.get("p_hide_other_lots") == true then
                    processOtherLot(newLot)
                end
            end))
        end
    else
        for tagName, map in pairs(removedOtherLotTags) do
            for inst in pairs(map) do
                if inst and inst.Parent then
                    pcall(function()
                        CollectionService:AddTag(inst, tagName)
                    end)
                end
                map[inst] = nil
            end
        end
        for part, origShadow in pairs(hiddenOtherLotParts) do
            if part and part.Parent then
                pcall(function()
                    part.LocalTransparencyModifier = 0
                    part.CastShadow = origShadow
                end)
            end
            hiddenOtherLotParts[part] = nil
        end
        for fx, origEnabled in pairs(disabledOtherLotFx) do
            if fx and fx.Parent then
                pcall(function()
                    fx.Enabled = origEnabled
                end)
            end
            disabledOtherLotFx[fx] = nil
        end
    end
end

-- ================= GAME FX LOOP KILLER =================
local function disableLightsInInstance(inst)
    if not inst or not inst.Parent then
        return
    end
    local function handleOne(obj)
        if obj:IsA("Light") or obj:IsA("Fire") or obj:IsA("Smoke") then
            pcall(function()
                if disabledFxLights[obj] == nil then
                    disabledFxLights[obj] = obj.Enabled
                end
                obj.Enabled = false
            end)
        end
    end
    handleOne(inst)
    for _, desc in ipairs(inst:GetDescendants()) do
        handleOne(desc)
    end
end

local function untagFxInstance(tagName, inst)
    if not inst or not inst.Parent then
        return
    end
    removedFxTags[tagName] = removedFxTags[tagName] or newWeakKeyTable()
    removedFxTags[tagName][inst] = true
    pcall(function()
        CollectionService:RemoveTag(inst, tagName)
    end)
    if tagName == "CeilingLight" or tagName == "NearLight" or tagName == "HomeLamp" or tagName == "HomeFx" then
        disableLightsInInstance(inst)
    end
end

local function applyKillFxLoops(enabled)
    disconnectList(fxConns)
    if enabled then
        for _, tagName in ipairs(FX_TAGS) do
            for _, inst in ipairs(CollectionService:GetTagged(tagName)) do
                untagFxInstance(tagName, inst)
            end
            table.insert(fxConns, CollectionService:GetInstanceAddedSignal(tagName):Connect(function(inst)
                if Config.get("p_kill_fx_loops") == true then
                    untagFxInstance(tagName, inst)
                end
            end))
        end
    else
        for tagName, map in pairs(removedFxTags) do
            for inst in pairs(map) do
                if inst and inst.Parent then
                    pcall(function()
                        CollectionService:AddTag(inst, tagName)
                    end)
                end
                map[inst] = nil
            end
        end
        for fx, origEnabled in pairs(disabledFxLights) do
            if fx and fx.Parent then
                pcall(function()
                    fx.Enabled = origEnabled
                end)
            end
            disabledFxLights[fx] = nil
        end
    end
end

-- ================= QOL HELPERS =================
local function syncFlag(key, value)
    Config.set(key, value == true)
    if type(toggleSyncFn) == "function" then
        pcall(toggleSyncFn, key, value == true)
    end
end

function PerfService.setUniversalController(ctrl)
    universalCtrl = type(ctrl) == "table" and ctrl or nil
end

function PerfService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

function PerfService.setToggleSync(fn)
    toggleSyncFn = type(fn) == "function" and fn or nil
end

function PerfService.setHideNpcs(enabled)
    Config.set("p_hide_npcs", enabled == true)
    applyHideNpcs(enabled == true)
end

function PerfService.setHideTraffic(enabled)
    Config.set("p_hide_traffic", enabled == true)
    applyHideTraffic(enabled == true)
end

function PerfService.setHideOtherLots(enabled)
    Config.set("p_hide_other_lots", enabled == true)
    applyHideOtherLots(enabled == true)
end

function PerfService.setKillFxLoops(enabled)
    Config.set("p_kill_fx_loops", enabled == true)
    applyKillFxLoops(enabled == true)
end

function PerfService.setExtremeAfk(enabled)
    local want = enabled == true
    Config.set("p_extreme_afk", want)
    if want then
        if not extremeAfkActive then
            extremeAfkActive = true
            if universalCtrl and type(universalCtrl.getPerfMeta) == "function" then
                local ok, meta = pcall(universalCtrl.getPerfMeta)
                if ok and type(meta) == "table" then
                    prevFpsCap = tostring(meta.fpsCap or "60")
                    prevRender3d = meta.render3dOff == true
                end
            end
        end
        syncFlag("p_hide_npcs", true)
        applyHideNpcs(true)
        syncFlag("p_hide_traffic", true)
        applyHideTraffic(true)
        syncFlag("p_hide_other_lots", true)
        applyHideOtherLots(true)
        syncFlag("p_kill_fx_loops", true)
        applyKillFxLoops(true)
        if universalCtrl then
            if type(universalCtrl.setHidePlayers) == "function" then
                pcall(universalCtrl.setHidePlayers, true)
            end
            if type(universalCtrl.setLowGfx) == "function" then
                pcall(universalCtrl.setLowGfx, true)
            end
            if type(universalCtrl.setNoWeather) == "function" then
                pcall(universalCtrl.setNoWeather, true)
            end
            if type(universalCtrl.setFpsCap) == "function" then
                pcall(universalCtrl.setFpsCap, "15")
            end
            if type(universalCtrl.setRender3dOff) == "function" then
                pcall(universalCtrl.setRender3dOff, true)
            end
        end
    else
        extremeAfkActive = false
        if universalCtrl then
            if type(universalCtrl.setRender3dOff) == "function" then
                pcall(universalCtrl.setRender3dOff, prevRender3d == true and false or false)
            end
            if type(universalCtrl.setFpsCap) == "function" then
                pcall(universalCtrl.setFpsCap, (prevFpsCap and prevFpsCap ~= "15") and prevFpsCap or "60")
            end
        end
    end
end

function PerfService.saveNow(force)
    local ok = State.send("saveNow", {}, force and 1.0 or 10.0)
    if ok then
        lastSavedAt = os.clock()
    end
    return ok
end

function PerfService.playChime(kind)
    if Config.get("f_alert_chime") ~= true then
        return false
    end
    local now = os.clock()
    if (now - lastChimeAt) < 4.0 then
        return false
    end
    lastChimeAt = now
    pcall(function()
        local snd = Instance.new("Sound")
        snd.SoundId = kind == "byte" and "rbxassetid://4590657391" or "rbxassetid://9118828562"
        snd.Volume = 0.45
        snd.PlaybackSpeed = kind == "byte" and 1.15 or 1.0
        SoundService:PlayLocalSound(snd)
        task.delay(2.5, function()
            pcall(function()
                snd:Destroy()
            end)
        end)
    end)
    return true
end

local function stepCleanPopups()
    local snap = State.snap
    if type(snap) ~= "table" then
        return
    end
    if snap.priceNews ~= nil and snap.priceNewsSeen ~= true then
        State.send("priceNewsSeen", {}, 15.0)
    end
    if type(snap.unseenIndex) == "table" and next(snap.unseenIndex) ~= nil then
        State.send("indexSeen", {}, 15.0)
    elseif snap.indexNew == true or snap.hasNewIndex == true then
        State.send("indexSeen", {}, 15.0)
    end
    if snap.adminGift ~= nil and snap.adminGiftSeen ~= true then
        State.send("adminGiftSeen", {}, 15.0)
    end
end

-- ================= QUICK-TRAVEL HUB =================
function PerfService.quickTravel(destKey, useVip)
    local key = tostring(destKey or "")
    local label = QUICK_TRAVEL_LABELS[key] or key
    local isVipAttr = LocalPlayer ~= nil and LocalPlayer:GetAttribute("Vip") == true

    if (useVip == true or isVipAttr) and VIP_TELEPORT_KEYS[key] then
        local sent = State.send("teleport", { to = key }, 1.0)
        if notifier then
            pcall(
                notifier,
                "Quick-Travel",
                sent and ("VIP Instant TP -> " .. label) or ("VIP TP cooldown for " .. label),
                3,
                sent and "zap" or "clock"
            )
        end
        return sent
    end

    quickTravelToken = quickTravelToken + 1
    local myToken = quickTravelToken
    if type(Movement.cancel) == "function" then
        pcall(Movement.cancel)
    end

    if notifier then
        pcall(notifier, "Quick-Travel", "Traveling to " .. label .. "...", 3, "navigation")
    end

    task.spawn(function()
        if myToken ~= quickTravelToken or not State.running then
            return
        end
        local ok = false
        local reason = nil

        if key == "cafe" then
            ok, reason = Movement.returnToCafe(Config.get("m_town"))
        elseif key == "floor3" then
            local prevDest = Config.get("m_return_dest")
            Config.set("m_return_dest", "Floor 3 (Home)")
            ok, reason = Movement.goToReturnSpot(Config.get("m_town"), true)
            Config.set("m_return_dest", prevDest)
        elseif key == "byte" then
            local container = Workspace:FindFirstChild("ProfessorByte")
            if not container then
                local map = Workspace:FindFirstChild("Map")
                local town = map and map:FindFirstChild("Town")
                container = town and town:FindFirstChild("ProfessorByte")
            end
            local target = container and (
                container:FindFirstChild("Professor Byte")
                or container:FindFirstChild("byte_lab")
                or container:FindFirstChildWhichIsA("Model")
                or container:FindFirstChildWhichIsA("BasePart", true)
            )
            local pos = Movement.getInstancePosition(target or container)
            if pos then
                ok, reason = Movement.goTo(pos, Config.get("m_town"), 6, 45)
            else
                reason = "Professor Byte not present"
            end
        else
            local door = Movement.findSpot("store", key) or Movement.findStoreDoor(key)
            local pos = Movement.getInstancePosition(door)
            if pos then
                ok, reason = Movement.goTo(pos, Config.get("m_stores"), 8, 35)
            else
                reason = "Destination spot not found"
            end
        end

        if myToken ~= quickTravelToken or not State.running then
            return
        end
        if notifier then
            pcall(
                notifier,
                "Quick-Travel",
                ok and ("Arrived at " .. label) or ("Travel to " .. label .. " ended: " .. tostring(reason or "stopped")),
                3,
                ok and "check" or "alert-triangle"
            )
        end
    end)
    return true
end

-- ================= LIFECYCLE =================
function PerfService.applyAll()
    applyHideNpcs(Config.get("p_hide_npcs") == true)
    applyHideTraffic(Config.get("p_hide_traffic") == true)
    applyHideOtherLots(Config.get("p_hide_other_lots") == true)
    applyKillFxLoops(Config.get("p_kill_fx_loops") == true)
end

function PerfService.init()
    if initialized then
        return
    end
    initialized = true
    lastNpcSweepAt = 0
    lastSavedAt = os.clock()
    lastPopupCheckAt = 0
    PerfService.applyAll()
end

function PerfService.stepFast()
    local now = os.clock()
    if Config.get("p_hide_npcs") == true and (now - lastNpcSweepAt) >= 2.5 then
        lastNpcSweepAt = now
        sweepCafeNpcs()
    end

    if Config.get("f_autosave") == true then
        local intervalSec = math.clamp(tonumber(Config.get("f_autosave_min")) or 5, 1, 30) * 60
        if (now - lastSavedAt) >= intervalSec then
            PerfService.saveNow(false)
        end
    end

    if Config.get("f_clean_popups") == true and (now - lastPopupCheckAt) >= 15.0 then
        lastPopupCheckAt = now
        stepCleanPopups()
    end
end

function PerfService.getStats()
    return {
        nukedNpcCount = nukedNpcCount,
        hideNpcs = Config.get("p_hide_npcs") == true,
        hideTraffic = Config.get("p_hide_traffic") == true,
        hideOtherLots = Config.get("p_hide_other_lots") == true,
        killFxLoops = Config.get("p_kill_fx_loops") == true,
        extremeAfk = Config.get("p_extreme_afk") == true,
        lastSavedAgo = lastSavedAt > 0 and math.floor(os.clock() - lastSavedAt) or -1,
    }
end

function PerfService.destroy()
    initialized = false
    quickTravelToken = quickTravelToken + 1
    applyHideNpcs(false)
    applyHideTraffic(false)
    applyHideOtherLots(false)
    applyKillFxLoops(false)
    extremeAfkActive = false
    universalCtrl = nil
    notifier = nil
    toggleSyncFn = nil
    nukedModels = newWeakKeyTable()
    nukedNpcCount = 0
end

return PerfService
