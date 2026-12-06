-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Config = require("config")
local Movement = require("movement")
local State = require("state")
local Watcher = require("watcher")
local WebhookService = require("services/webhook_service")
local PerfService = require("services/perf_service")

local ByteService = {}
local notifier = nil
local slotBackoff = {}
local travelBackoffUntil = 0
local remoteRequiresProximity = false
local lastByteHere = false

ByteService.PRIORITY_MODES = {
    "Tip% First, Then Others",
    "Tip% Only",
    "Hardest First",
    "Slot Order",
}

local DIFF_RANK = {
    sulit = 3,
    sedang = 2,
    mudah = 1,
}

local Shared = ReplicatedStorage:FindFirstChild("Shared")
local DataFolder = Shared and Shared:FindFirstChild("Data")

local function safeRequire(inst)
    if not inst then
        return nil
    end
    local ok, mod = pcall(require, inst)
    return ok and mod or nil
end

local Catalog = safeRequire(DataFolder and DataFolder:FindFirstChild("Catalog"))
local CatalogMahakarya = safeRequire(DataFolder and DataFolder:FindFirstChild("CatalogMahakarya"))
local GameConfig = safeRequire(Shared and Shared:FindFirstChild("GameConfig"))

local MK_BY_ID = {}
if type(CatalogMahakarya) == "table" then
    for _, entry in ipairs(CatalogMahakarya) do
        if type(entry) == "table" and entry.id then
            MK_BY_ID[entry.id] = entry
        end
    end
end

local function formatDuration(sec)
    local s = math.max(0, math.floor(tonumber(sec) or 0))
    local h = s // 3600
    local m = (s % 3600) // 60
    local r = s % 60
    if h > 0 then
        return string.format("%dh %02dm", h, m)
    end
    return string.format("%02d:%02d", m, r)
end

local function getItemName(itemId)
    if type(Catalog) == "table" and type(Catalog.BY_ID) == "table" and Catalog.BY_ID[itemId] then
        return tostring(Catalog.BY_ID[itemId].name or itemId)
    end
    if MK_BY_ID[itemId] then
        return tostring(MK_BY_ID[itemId].name or itemId)
    end
    return tostring(itemId)
end

local function getTipBonus(itemId)
    local item = (type(Catalog) == "table" and type(Catalog.BY_ID) == "table" and Catalog.BY_ID[itemId]) or MK_BY_ID[itemId]
    if item and type(GameConfig) == "table" and type(GameConfig.rareTip) == "function" then
        local ok, tip = pcall(GameConfig.rareTip, item)
        if ok and type(tip) == "number" then
            return tip
        end
    end
    local mk = MK_BY_ID[itemId]
    if type(mk) == "table" and mk.like ~= nil then
        return 0.2
    end
    return 0
end

local function isPinnedItem(itemId, priorityMap)
    if type(priorityMap) ~= "table" then
        return false
    end
    if priorityMap[itemId] == true then
        return true
    end
    local suffix = "[" .. tostring(itemId) .. "]"
    for key, enabled in pairs(priorityMap) do
        if enabled == true and type(key) == "string" and key:sub(-#suffix) == suffix then
            return true
        end
    end
    return false
end

function ByteService.getCraftableItemOptions()
    local items = {}
    if type(CatalogMahakarya) == "table" then
        for _, entry in ipairs(CatalogMahakarya) do
            if type(entry) == "table" and entry.id then
                table.insert(items, {
                    id = entry.id,
                    name = tostring(entry.name or entry.id),
                    tip = getTipBonus(entry.id),
                })
            end
        end
    end
    table.sort(items, function(a, b)
        if a.tip ~= b.tip then
            return a.tip > b.tip
        end
        return a.name:lower() < b.name:lower()
    end)
    local options = {}
    for _, item in ipairs(items) do
        if item.tip > 0 then
            table.insert(options, string.format("%s (+%d%% Tip) [%s]", item.name, math.floor(item.tip * 100 + 0.5), item.id))
        else
            table.insert(options, string.format("%s [%s]", item.name, item.id))
        end
    end
    return options
end

-- ================= PRESENCE & TRAVEL =================
local function isBytePresent(snap, now)
    local byte = type(snap) == "table" and type(snap.byte) == "table" and snap.byte or nil
    if byte and byte.here == true then
        local byteEnds = ReplicatedStorage:GetAttribute("ByteEnds")
        if type(byteEnds) == "number" and byteEnds > now then
            return true, byteEnds - now
        end
        local summonLeft = tonumber(byte.summonLeft) or 0
        if summonLeft > 0 then
            return true, summonLeft
        end
        if type(GameConfig) == "table" and type(GameConfig.byteWindow) == "function" then
            local ok, startTs, endTs = pcall(GameConfig.byteWindow, now)
            if ok and type(startTs) == "number" and type(endTs) == "number" and now >= startTs and now < endTs then
                return true, endTs - now
            end
        end
        return true, 0
    end

    local byteNext = ReplicatedStorage:GetAttribute("ByteNext")
    if type(byteNext) == "number" and byteNext > now then
        return false, byteNext - now
    end
    if type(GameConfig) == "table" and type(GameConfig.byteWindow) == "function" then
        local ok, startTs = pcall(GameConfig.byteWindow, now)
        if ok and type(startTs) == "number" and startTs > now then
            return false, startTs - now
        end
    end
    return false, 0
end

local function getInstancePos(inst)
    if not inst then
        return nil
    end
    if inst:IsA("BasePart") then
        return inst.Position
    end
    if inst:IsA("Model") then
        if inst.PrimaryPart then
            return inst.PrimaryPart.Position
        end
        local ok, pivot = pcall(function()
            return inst:GetPivot()
        end)
        if ok and typeof(pivot) == "CFrame" then
            return pivot.Position
        end
        local part = inst:FindFirstChildWhichIsA("BasePart", true)
        if part then
            return part.Position
        end
    end
    return nil
end

local function findProfessorByteContainer()
    local container = Workspace:FindFirstChild("ProfessorByte")
    if not container then
        local map = Workspace:FindFirstChild("Map")
        local town = map and map:FindFirstChild("Town")
        container = town and town:FindFirstChild("ProfessorByte")
    end
    return container
end

local function findProfessorByteNpc()
    local container = findProfessorByteContainer()
    if not container then
        return nil
    end
    return container:FindFirstChild("Professor Byte")
end

local function findProfessorBytePos()
    local container = findProfessorByteContainer()
    if not container then
        return nil
    end
    local target = container:FindFirstChild("Professor Byte")
        or container:FindFirstChild("byte_lab")
        or container:FindFirstChildWhichIsA("Model")
        or container:FindFirstChildWhichIsA("BasePart", true)
    return getInstancePos(target) or getInstancePos(container)
end

local function getNpcLookXZ(npc)
    local rawLook = nil
    if npc then
        if npc:IsA("Model") and npc.PrimaryPart then
            rawLook = npc.PrimaryPart.CFrame.LookVector
        elseif npc:IsA("BasePart") then
            rawLook = npc.CFrame.LookVector
        elseif npc:IsA("Model") then
            local ok, pivot = pcall(function()
                return npc:GetPivot()
            end)
            if ok and typeof(pivot) == "CFrame" then
                rawLook = pivot.LookVector
            end
        end
    end
    local lookXZ = rawLook and Vector3.new(rawLook.X, 0, rawLook.Z) or Vector3.new(0, 0, 1)
    if lookXZ.Magnitude < 0.05 then
        return Vector3.new(0, 0, 1)
    end
    return lookXZ.Unit
end

local function buildByteRaycastExcludes(container, includeByte)
    local excludes = {}
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    if char then
        table.insert(excludes, char)
    end
    local traffic = Workspace:FindFirstChild("ClientTraffic")
    if traffic then
        table.insert(excludes, traffic)
    end
    local life = Workspace:FindFirstChild("ClientLife")
    if life then
        table.insert(excludes, life)
    end
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp and plr.Character then
            table.insert(excludes, plr.Character)
        end
    end
    if includeByte and container then
        table.insert(excludes, container)
    end
    return excludes
end

local function validateStandCandidate(x, z, npcY, container, groundParams, charParams)
    local groundHit = Workspace:Raycast(Vector3.new(x, npcY + 6, z), Vector3.new(0, -14, 0), groundParams)
    if not (groundHit and groundHit.Position) then
        return nil
    end
    local gy = groundHit.Position.Y
    if math.abs(gy - npcY) > 4.5 then
        return nil
    end

    local boothHit = Workspace:Raycast(Vector3.new(x, gy + 12, z), Vector3.new(0, -11.5, 0), charParams)
    if boothHit and boothHit.Instance and container and boothHit.Instance:IsDescendantOf(container) then
        return nil
    end

    local torsoOrigin = Vector3.new(x, gy + 2.0, z)
    if Workspace:Raycast(torsoOrigin, Vector3.new(1.8, 0, 0), charParams)
        or Workspace:Raycast(torsoOrigin, Vector3.new(-1.8, 0, 0), charParams)
        or Workspace:Raycast(torsoOrigin, Vector3.new(0, 0, 1.8), charParams)
        or Workspace:Raycast(torsoOrigin, Vector3.new(0, 0, -1.8), charParams)
    then
        return nil
    end

    return Vector3.new(x, gy, z)
end

local function getPlayerPos()
    local lp = Players.LocalPlayer
    local char = lp and lp.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    return root and root.Position or nil
end

local function findProfessorBytePrompt()
    local container = findProfessorByteContainer()
    if not container then
        return nil
    end
    for _, desc in ipairs(container:GetDescendants()) do
        if desc:IsA("ProximityPrompt") and desc.Enabled then
            return desc
        end
    end
    return nil
end

local function findProfessorBytePromptPos()
    local prompt = findProfessorBytePrompt()
    if not prompt then
        return nil, nil
    end
    local parent = prompt.Parent
    local pos = nil
    if parent and parent:IsA("Attachment") then
        pos = parent.WorldPosition
    elseif parent then
        pos = getInstancePos(parent)
    end
    if not pos then
        return nil, nil
    end
    local maxDist = tonumber(prompt.MaxActivationDistance)
    return pos, maxDist
end

local function findProfessorByteStandPos()
    local container = findProfessorByteContainer()
    local npc = findProfessorByteNpc()
    local npcPos = (npc and getInstancePos(npc)) or findProfessorBytePos()
    local promptPos, promptMaxDist = findProfessorBytePromptPos()
    local anchorPos = promptPos or npcPos
    if not anchorPos then
        return nil
    end

    local frontDir = nil
    if promptPos and npcPos then
        local deltaXZ = Vector3.new(promptPos.X - npcPos.X, 0, promptPos.Z - npcPos.Z)
        if deltaXZ.Magnitude > 0.25 then
            frontDir = deltaXZ.Unit
        end
    end
    if not frontDir then
        frontDir = getNpcLookXZ(npc)
    end

    local maxStandDist = promptPos and math.min(8.5, (promptMaxDist or 10.15) - 1.0) or 11.0
    local function withinPromptRange(pos)
        if not promptPos then
            return true
        end
        local dx = pos.X - promptPos.X
        local dz = pos.Z - promptPos.Z
        return math.sqrt(dx * dx + dz * dz) <= maxStandDist
    end

    local groundParams = RaycastParams.new()
    groundParams.FilterType = Enum.RaycastFilterType.Exclude
    groundParams.FilterDescendantsInstances = buildByteRaycastExcludes(container, true)
    groundParams.RespectCanCollide = true

    local charParams = RaycastParams.new()
    charParams.FilterType = Enum.RaycastFilterType.Exclude
    charParams.FilterDescendantsInstances = buildByteRaycastExcludes(container, false)
    charParams.RespectCanCollide = true

    if promptPos then
        local perpDir = Vector3.new(-frontDir.Z, 0, frontDir.X)
        local frontOffsets = {
            { d = 3.5, lat = 0 },
            { d = 4.5, lat = 0 },
            { d = 2.5, lat = 0 },
            { d = 5.5, lat = 0 },
            { d = 3.5, lat = 2.5 },
            { d = 3.5, lat = -2.5 },
            { d = 4.5, lat = 2.5 },
            { d = 4.5, lat = -2.5 },
        }
        for _, off in ipairs(frontOffsets) do
            local cx = promptPos.X + frontDir.X * off.d + perpDir.X * off.lat
            local cz = promptPos.Z + frontDir.Z * off.d + perpDir.Z * off.lat
            local valid = validateStandCandidate(cx, cz, anchorPos.Y, container, groundParams, charParams)
            if valid and withinPromptRange(valid) then
                return valid
            end
        end
    else
        for _, d in ipairs({ 5, 7, 9 }) do
            for _, sign in ipairs({ 1, -1 }) do
                local cx = anchorPos.X + frontDir.X * d * sign
                local cz = anchorPos.Z + frontDir.Z * d * sign
                local valid = validateStandCandidate(cx, cz, anchorPos.Y, container, groundParams, charParams)
                if valid then
                    return valid
                end
            end
        end
    end

    local playerPos = getPlayerPos()
    local radial = {}
    for i = 0, 7 do
        local angle = i * (math.pi / 4)
        local dx = math.cos(angle)
        local dz = math.sin(angle)
        for _, d in ipairs({ 2.5, 4.5, 6.5, 8.0 }) do
            local cx = anchorPos.X + dx * d
            local cz = anchorPos.Z + dz * d
            local playerDistSq = playerPos
                and ((cx - playerPos.X) ^ 2 + (cz - playerPos.Z) ^ 2)
                or 0
            table.insert(radial, {
                x = cx,
                z = cz,
                anchorDistSq = d * d,
                playerDistSq = playerDistSq,
            })
        end
    end
    table.sort(radial, function(a, b)
        if math.abs(a.anchorDistSq - b.anchorDistSq) > 0.01 then
            return a.anchorDistSq < b.anchorDistSq
        end
        return a.playerDistSq < b.playerDistSq
    end)

    for _, cand in ipairs(radial) do
        local valid = validateStandCandidate(cand.x, cand.z, anchorPos.Y, container, groundParams, charParams)
        if valid and withinPromptRange(valid) then
            return valid
        end
    end

    return Vector3.new(anchorPos.X + frontDir.X * 2.5, anchorPos.Y, anchorPos.Z + frontDir.Z * 2.5)
end

local function isOrderReady(order, now)
    if type(order) ~= "table" then
        return false
    end
    if order.ready == true then
        return true
    end
    local t1 = tonumber(order.t1)
    if not t1 then
        return false
    end
    if order.ready == false then
        return now >= (t1 + 3)
    end
    return now >= (t1 + 2)
end

local function isNearProfessorByte(maxDist)
    local promptPos = findProfessorBytePromptPos()
    local pos = promptPos or findProfessorBytePos()
    local playerPos = getPlayerPos()
    return pos ~= nil and playerPos ~= nil and (playerPos - pos).Magnitude <= maxDist
end

local function getPlayerDistToByte(bytePos)
    local p = getPlayerPos()
    local b = bytePos or findProfessorBytePos()
    if not (p and b) then
        return -1
    end
    return math.round((p - b).Magnitude * 10) / 10
end

local function travelToProfessorByte()
    local promptPos, promptMaxDist = findProfessorBytePromptPos()
    local bytePos = findProfessorBytePos()
    local interactAnchor = promptPos or bytePos
    if not interactAnchor then
        travelBackoffUntil = os.clock() + 60
        Watcher.recordAction("byte_travel", { ok = false, reason = "no_pos" })
        return false, false
    end
    local maxInteractDist = promptPos and math.max(7.5, math.min(10.0, (promptMaxDist or 10.15) - 0.5)) or 13.0
    local playerPos = getPlayerPos()
    if playerPos and (playerPos - interactAnchor).Magnitude <= math.min(8.0, maxInteractDist) then
        return true, false
    end
    local standPos = findProfessorByteStandPos() or interactAnchor
    local reached, moveErr = Movement.goTo(standPos, Config.get("m_town"), 2.0, 45, { exactGoal = true })
    local afterPos = getPlayerPos()
    local afterAnchorDist = afterPos and (afterPos - interactAnchor).Magnitude or -1
    if afterPos ~= nil and afterAnchorDist > maxInteractDist and afterAnchorDist <= 28 then
        reached, moveErr = Movement.goTo(standPos, Config.get("m_town"), 1.5, 12, { exactGoal = true })
        afterPos = getPlayerPos()
        afterAnchorDist = afterPos and (afterPos - interactAnchor).Magnitude or -1
    end
    local inRange = afterPos ~= nil and afterAnchorDist <= maxInteractDist
    local roundedAnchorDist = afterAnchorDist >= 0 and (math.round(afterAnchorDist * 10) / 10) or -1
    local afterDist = getPlayerDistToByte(bytePos)
    local standX = math.round(standPos.X * 10) / 10
    local standZ = math.round(standPos.Z * 10) / 10
    if inRange then
        Watcher.recordAction("byte_travel", {
            ok = true,
            reached = reached == true,
            dist = afterDist,
            anchorDist = roundedAnchorDist,
            standX = standX,
            standZ = standZ,
        })
        return true, true
    end
    local px = afterPos and (math.round(afterPos.X * 10) / 10) or -1
    local pz = afterPos and (math.round(afterPos.Z * 10) / 10) or -1
    Watcher.recordAction("byte_travel", {
        ok = false,
        reason = "out_of_range",
        err = tostring(moveErr or "none"),
        px = px,
        pz = pz,
        dist = afterDist,
        anchorDist = roundedAnchorDist,
        standX = standX,
        standZ = standZ,
    })
    travelBackoffUntil = os.clock() + 60
    return false, true
end

local function waitForOrderState(expectOrder, timeoutSec)
    local deadline = os.clock() + (tonumber(timeoutSec) or 2.0)
    while os.clock() < deadline do
        if (not State.running) or State.paused then
            return false
        end
        local snap = State.snap
        local order = (type(snap) == "table" and type(snap.byte) == "table") and snap.byte.order or nil
        if (order ~= nil) == expectOrder then
            return true
        end
        task.wait(0.1)
    end
    local snap = State.snap
    local order = (type(snap) == "table" and type(snap.byte) == "table") and snap.byte.order or nil
    return (order ~= nil) == expectOrder
end

local function evaluateOffer(snap, byte, slot, itemId, reserve)
    local mk = MK_BY_ID[itemId]
    if type(mk) ~= "table" then
        return false, "Unknown"
    end
    if type(byte.used) == "table" and byte.used[tostring(slot)] == true then
        return false, "Crafted"
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    if type(mahakarya) ~= "table" then
        return false, "No Config"
    end

    local reqQty = (type(mahakarya.qty) == "table" and tonumber(mahakarya.qty[mk.diff])) or 1
    local fee = (type(mahakarya.fee) == "table" and tonumber(mahakarya.fee[mk.diff])) or 0
    local inv = type(snap.inventory) == "table" and snap.inventory or {}

    local missing = {}
    if type(mk.recipe) == "table" then
        for _, ingId in ipairs(mk.recipe) do
            local have = tonumber(inv[ingId]) or 0
            if have < reqQty then
                table.insert(missing, string.format("%s %d/%d", getItemName(ingId), have, reqQty))
            end
        end
    end

    if #missing > 0 then
        return false, "Need " .. table.concat(missing, ", "), fee, mk
    end
    if not State.canAfford(fee, reserve) then
        return false, "Fee " .. State.formatMoney(fee), fee, mk
    end
    return true, "Ready (" .. State.formatMoney(fee) .. ")", fee, mk
end

function ByteService.setNotifier(fn)
    notifier = type(fn) == "function" and fn or nil
end

local function onClaimConfirmed(itemId)
    travelBackoffUntil = 0
    local itemName = getItemName(itemId)
    State.recordMahakaryaClaim()
    State.setDoing("Claimed Mahakarya: " .. itemName)
    WebhookService.notifyByte("Mahakarya Claimed", {
        { name = "Item", value = itemName, inline = true },
        { name = "Cash", value = State.formatMoney(State.getMoney()), inline = true },
    }, nil, 5025616)
    if notifier then
        pcall(notifier, "Professor Byte", "Claimed " .. itemName, 4, "sparkles")
    end
    pcall(PerfService.playChime, "byte")
end

function ByteService.claimNow()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end
    local order = snap.byte.order
    local now = Workspace:GetServerTimeNow()
    if not isOrderReady(order, now) then
        return false
    end

    if not remoteRequiresProximity then
        local remoteConfirmed = false
        if State.send("byteClaim", {}, 1.5) then
            remoteConfirmed = waitForOrderState(false, 1.2)
        end
        if remoteConfirmed then
            Watcher.recordAction("byte_claim", {
                ok = true,
                remote = true,
                item = order.item,
            })
            onClaimConfirmed(order.item)
            return true
        end
        if not isNearProfessorByte(16) then
            remoteRequiresProximity = true
        end
    end

    local inRange = travelToProfessorByte()
    if not inRange then
        return false
    end

    local curSnap = State.snap
    local curOrder = (type(curSnap) == "table" and type(curSnap.byte) == "table" and curSnap.byte.here == true)
        and curSnap.byte.order
        or nil
    if not isOrderReady(curOrder, Workspace:GetServerTimeNow()) then
        return false
    end

    local confirmed = false
    if State.send("byteClaim", {}, 1.5) then
        confirmed = waitForOrderState(false, 2.0)
    end
    if not confirmed then
        local prompt = findProfessorBytePrompt()
        if prompt and type(Movement.firePromptDirect) == "function" then
            Movement.firePromptDirect(prompt)
            task.wait(0.2)
            if State.send("byteClaim", {}, 1.5) then
                confirmed = waitForOrderState(false, 2.0)
            end
        end
    end

    Watcher.recordAction("byte_claim", {
        ok = confirmed,
        remote = false,
        dist = getPlayerDistToByte(),
        item = curOrder.item or order.item,
    })

    if confirmed then
        onClaimConfirmed(curOrder.item or order.item)
    else
        travelBackoffUntil = os.clock() + 45
    end

    return confirmed
end

local function getReadyCandidates(snap, byte, reserve)
    local mode = Config.get("b_priority") or "Tip% First, Then Others"
    local priorityMap = Config.get("b_priority_items")
    local nowClock = os.clock()
    local candidates = {}

    for slot, itemId in ipairs(byte.offers or {}) do
        local backoffUntil = slotBackoff[slot]
        if not (backoffUntil and nowClock < backoffUntil) then
            local ok, _, fee, mk = evaluateOffer(snap, byte, slot, itemId, reserve)
            if ok and mk then
                local tip = getTipBonus(itemId)
                local pinned = isPinnedItem(itemId, priorityMap)
                if mode ~= "Tip% Only" or tip > 0 or pinned then
                    table.insert(candidates, {
                        slot = slot,
                        itemId = itemId,
                        fee = fee,
                        mk = mk,
                        tip = tip,
                        pinned = pinned,
                        diffRank = DIFF_RANK[mk.diff] or 0,
                    })
                end
            end
        end
    end

    table.sort(candidates, function(a, b)
        if a.pinned ~= b.pinned then
            return a.pinned
        end
        if mode == "Hardest First" then
            if a.diffRank ~= b.diffRank then
                return a.diffRank > b.diffRank
            end
            if a.tip ~= b.tip then
                return a.tip > b.tip
            end
        elseif mode == "Slot Order" then
            return a.slot < b.slot
        else
            if a.tip ~= b.tip then
                return a.tip > b.tip
            end
            if a.diffRank ~= b.diffRank then
                return a.diffRank > b.diffRank
            end
        end
        return a.slot < b.slot
    end)

    return candidates
end

local function onCraftConfirmed(pick)
    slotBackoff[pick.slot] = nil
    travelBackoffUntil = 0
    local itemName = tostring(pick.mk.name or pick.itemId)
    State.setDoing(string.format("Crafting %s (%s)", itemName, State.formatMoney(pick.fee)))
    WebhookService.notifyByte("Mahakarya Craft Started", {
        { name = "Item", value = itemName, inline = true },
        { name = "Fee", value = State.formatMoney(pick.fee or 0), inline = true },
        { name = "Cash", value = State.formatMoney(State.getMoney()), inline = true },
    }, nil, 15048717)
    if notifier then
        pcall(notifier, "Professor Byte", "Started craft: " .. itemName, 4, "wrench")
    end
end

function ByteService.craftAvailable()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end

    local byte = snap.byte
    if byte.order ~= nil then
        return false
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
    if State.getLevel() < minLevel then
        return false
    end

    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local candidates = getReadyCandidates(snap, byte, reserve)
    local pick = candidates[1]
    if not pick then
        return false
    end

    if not remoteRequiresProximity then
        local remoteConfirmed = false
        if State.send("byteCraft", { slot = pick.slot, id = pick.itemId }, 1.5) then
            remoteConfirmed = waitForOrderState(true, 1.2)
        end
        if remoteConfirmed then
            Watcher.recordAction("byte_craft", {
                ok = true,
                remote = true,
                slot = pick.slot,
                item = pick.itemId,
            })
            onCraftConfirmed(pick)
            return true
        end
        if not isNearProfessorByte(16) then
            remoteRequiresProximity = true
        end
    end

    local inRange = travelToProfessorByte()
    if not inRange then
        return false
    end

    local curSnap = State.snap
    if type(curSnap) ~= "table" or type(curSnap.byte) ~= "table" or curSnap.byte.here ~= true or curSnap.byte.order ~= nil then
        return false
    end

    local confirmed = false
    if State.send("byteCraft", { slot = pick.slot, id = pick.itemId }, 1.5) then
        confirmed = waitForOrderState(true, 2.0)
    end
    if not confirmed then
        local prompt = findProfessorBytePrompt()
        if prompt and type(Movement.firePromptDirect) == "function" then
            Movement.firePromptDirect(prompt)
            task.wait(0.2)
            if State.send("byteCraft", { slot = pick.slot, id = pick.itemId }, 1.5) then
                confirmed = waitForOrderState(true, 2.0)
            end
        end
    end

    Watcher.recordAction("byte_craft", {
        ok = confirmed,
        remote = false,
        dist = getPlayerDistToByte(),
        slot = pick.slot,
        item = pick.itemId,
    })

    if confirmed then
        onCraftConfirmed(pick)
    else
        slotBackoff[pick.slot] = os.clock() + 45
        travelBackoffUntil = os.clock() + 45
    end

    return confirmed
end

function ByteService.resumeSummon()
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" then
        return false
    end
    local byte = snap.byte
    local queued = tonumber(byte.summon) or 0
    local left = tonumber(byte.summonLeft) or 0
    local now = Workspace:GetServerTimeNow()
    local present = isBytePresent(snap, now)

    if queued > 0 and left <= 0 and not byte.summonOn and not present then
        if State.send("byteSummonResume", {}, 5.0) then
            State.setDoing("Resumed Professor Byte summon")
            return true
        end
    end
    return false
end

function ByteService.getSummaryText()
    local snap = State.snap
    if type(snap) ~= "table" then
        return "Waiting for snapshot..."
    end

    local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
    local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
    local now = Workspace:GetServerTimeNow()
    local present, delta = isBytePresent(snap, now)
    local presenceLine
    if present then
        presenceLine = delta > 0
            and ("Professor Byte: Present (" .. formatDuration(delta) .. " left)")
            or "Professor Byte: Present"
    else
        presenceLine = delta > 0
            and ("Professor Byte: Away (Next in " .. formatDuration(delta) .. ")")
            or "Professor Byte: Away"
    end

    local lines = { presenceLine }
    if State.getLevel() < minLevel then
        table.insert(lines, string.format("Unlocks at Level %d", minLevel))
        return table.concat(lines, "\n")
    end

    local byte = type(snap.byte) == "table" and snap.byte or nil
    if not byte then
        table.insert(lines, "Byte Data: Unavailable")
        return table.concat(lines, "\n")
    end

    if type(byte.order) == "table" then
        local orderName = getItemName(byte.order.item)
        if isOrderReady(byte.order, now) then
            table.insert(lines, "Order: READY -> " .. orderName)
        else
            local rem = math.max(0, (tonumber(byte.order.t1) or 0) - now)
            table.insert(lines, string.format("Order: %s (%s)", orderName, formatDuration(rem)))
        end
    else
        table.insert(lines, "Order: Idle")
    end

    if present and (tonumber(byte.next) or 0) > 0 then
        table.insert(lines, "Offers Reset In: " .. formatDuration(byte.next))
    end

    local priorityMap = Config.get("b_priority_items")
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
    local offers = byte.offers or {}
    if #offers == 0 then
        table.insert(lines, "Offers: None")
    else
        for slot, itemId in ipairs(offers) do
            local _, statusStr, _, mk = evaluateOffer(snap, byte, slot, itemId, reserve)
            local name = (mk and mk.name) or getItemName(itemId)
            local tags = {}
            if getTipBonus(itemId) > 0 then
                table.insert(tags, "+20% Tip")
            end
            if isPinnedItem(itemId, priorityMap) then
                table.insert(tags, "PIN")
            end
            local tagStr = #tags > 0 and (" [" .. table.concat(tags, "] [") .. "]") or ""
            table.insert(lines, string.format("[%d] %s%s: %s", slot, tostring(name), tagStr, statusStr))
        end
    end

    return table.concat(lines, "\n")
end

function ByteService.hasPendingWork()
    if State.paused then
        return false
    end
    if os.clock() < travelBackoffUntil then
        return false
    end
    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" or snap.byte.here ~= true then
        return false
    end
    if remoteRequiresProximity and not findProfessorBytePos() then
        return false
    end
    local byte = snap.byte
    local now = Workspace:GetServerTimeNow()

    if Config.get("b_claim") and isOrderReady(byte.order, now) then
        return true
    end

    if Config.get("b_craft") and byte.order == nil then
        local mahakarya = type(GameConfig) == "table" and GameConfig.MAHAKARYA or nil
        local minLevel = (type(mahakarya) == "table" and tonumber(mahakarya.minLevel)) or 8
        if State.getLevel() >= minLevel then
            local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)
            local candidates = getReadyCandidates(snap, byte, reserve)
            if #candidates > 0 then
                return true
            end
        end
    end

    return false
end

function ByteService.getMiniStatusText()
    local snap = State.snap
    if type(snap) ~= "table" then
        return "--:--"
    end
    local now = Workspace:GetServerTimeNow()
    local present, delta = isBytePresent(snap, now)
    if present then
        return delta > 0 and ("HERE " .. formatDuration(delta)) or "HERE"
    end
    return delta > 0 and formatDuration(delta) or "Away"
end

function ByteService.stepWebhook()
    if State.paused then
        return
    end
    local snap = State.snap
    local isHere = type(snap) == "table" and type(snap.byte) == "table" and snap.byte.here == true
    if isHere and not lastByteHere then
        pcall(PerfService.playChime, "byte")
    end
    lastByteHere = isHere

    if not isHere or Config.get("wh_byte") ~= true then
        return
    end

    local byte = snap.byte
    local offers = type(byte.offers) == "table" and byte.offers or {}
    local offerIds = {}
    local offerLines = {}
    local priorityMap = Config.get("b_priority_items")
    local reserve = (tonumber(Config.get("u_keep")) or 0) + State.getTomorrowBill(snap)

    for slot, itemId in ipairs(offers) do
        table.insert(offerIds, tostring(itemId))
        local _, statusStr, _, mk = evaluateOffer(snap, byte, slot, itemId, reserve)
        local name = (mk and mk.name) or getItemName(itemId)
        local tags = {}
        if isPinnedItem(itemId, priorityMap) then
            table.insert(tags, "PIN")
        end
        if getTipBonus(itemId) > 0 then
            table.insert(tags, "+20% Tip")
        end
        local tagStr = #tags > 0 and (" [" .. table.concat(tags, "] [") .. "]") or ""
        table.insert(offerLines, string.format("[%d] %s%s - %s", slot, tostring(name), tagStr, statusStr))
    end

    local byteEnds = ReplicatedStorage:GetAttribute("ByteEnds")
    local dedupKey
    if type(byteEnds) == "number" and byteEnds > 0 then
        dedupKey = "visit:" .. tostring(math.floor(byteEnds)) .. ":" .. table.concat(offerIds, ",")
    else
        dedupKey = "offers:" .. table.concat(offerIds, ",")
    end

    local now = Workspace:GetServerTimeNow()
    local _, timeLeft = isBytePresent(snap, now)
    local fields = {
        { name = "Time Left", value = timeLeft > 0 and formatDuration(timeLeft) or "Active", inline = true },
        { name = "Cash", value = State.formatMoney(State.getMoney()), inline = true },
        { name = "Offers", value = #offerLines > 0 and table.concat(offerLines, "\n") or "None", inline = false },
    }
    WebhookService.notifyByte("Professor Byte Present", fields, dedupKey)
end

function ByteService.step()
    if State.paused then
        return
    end

    local snap = State.snap
    if type(snap) ~= "table" or type(snap.byte) ~= "table" then
        return
    end

    if Config.get("b_claim") and ByteService.claimNow() then
        task.wait(0.2)
    end
    if Config.get("b_resume") and ByteService.resumeSummon() then
        return
    end
    if Config.get("b_craft") then
        ByteService.craftAvailable()
    end
end

function ByteService.destroy()
    notifier = nil
    slotBackoff = {}
    travelBackoffUntil = 0
    remoteRequiresProximity = false
    lastByteHere = false
end

return ByteService
