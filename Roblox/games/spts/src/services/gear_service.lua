-- --- Services ---
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Config = require("config")
local Movement = require("movement")
local Registry = require("registry")
local State = require("state")
local Watcher = require("watcher")

-- --- Module ---
local GearService = {}

local LocalPlayer = Players.LocalPlayer
local lastInvCount = -1
local lastRollAt = 0
local lastHiddenRollAt = 0
local rollBackoffUntil = 0
local lastEquipBestAt = 0
local lastSeenTrainStat = nil
local trainStatChangedAt = 0
local lastPresenceSyncStat = nil
local lastEquippedPresence = nil
local lastSmartSwapAt = 0
local lastSmartContext = "Idle"
local lastSmartEquipped = {}
local lastSmartScanSeq = -1
local lastSmartScanContext = nil
local lastSmartScanAt = 0
local SMART_SCAN_REFRESH_SEC = 15.0
local VERIFIED_SMART_SLOTS = { "Helmet", "Body", "Shoulder", "Hand", "Leg", "Wing" }
local VERIFIED_SMART_SLOT_SET = {
    Helmet = true,
    Body = true,
    Shoulder = true,
    Hand = true,
    Leg = true,
    Wing = true,
}
local SMART_SWAP_DEBOUNCE_SEC = 6.0
local SMART_MULTI_SLOT_PACE_SEC = 0.55
local slotBackoffUntil = {}
local pendingSlotEquip = {}
local mirroredEquipment = nil
local smartSyncMeta = { lastSmartDual = nil, lastAuraDual = nil, invSeq = -1, paceSec = 0.55 }
local needShardNpcProximity = false
local isAutoRolling = false
local isRollInFlight = false
local requestedFullInvBoot = false
local invHandlerConn = nil
local lastRngResultSeq = 0
local lastInvDeltaSeq = 0
local shopCollectState = { lastBuyAt = 0, backoffById = {} }

local function ensureInvRemoteHook()
    if invHandlerConn and invHandlerConn.Connected then
        return
    end
    local rem = ReplicatedStorage:FindFirstChild("RemoteEvent")
    if not rem or not rem:IsA("RemoteEvent") then
        return
    end
    invHandlerConn = rem.OnClientEvent:Connect(function(...)
        local args = { ... }
        if type(args[1]) == "table" then
            args = args[1]
        end
        local ev = args[1]
        if ev == "RNG_Result_Handler" then
            lastRngResultSeq = lastRngResultSeq + 1
        elseif ev == "Inv_Handler" then
            local action = args[2]
            local payload = args[3]
            if action == "ItemAdded" or action == "ItemUpdated" or action == "Full" or action == "EquipmentUpdated" then
                lastInvDeltaSeq = lastInvDeltaSeq + 1
            end
            if action == "Full" and type(payload) == "table" and type(payload.Equipment) == "table" then
                mirroredEquipment = payload.Equipment
            elseif action == "EquipmentUpdated" and type(payload) == "table" then
                mirroredEquipment = payload
            end
        end
    end)
end

local FULL_STAT_NAMES = {
    FS = "FistStrength",
    BT = "BodyToughness",
    PP = "PsychicPower",
    MS = "MovementSpeed",
    JF = "JumpForce",
}

-- --- Helpers ---
local function countInventoryItems()
    local data = State.getClientData()
    local items = type(data) == "table" and data.Items or nil
    if type(items) ~= "table" then
        return 0
    end
    local count = 0
    for k, v in pairs(items) do
        if k ~= "Shard" and k ~= "Shards" then
            local qty = tonumber(v) or (type(v) == "table" and (tonumber(v.Qty) or tonumber(v.Amount) or tonumber(v.Count) or 1)) or 0
            if qty > 0 then
                count = count + qty
            end
        end
    end
    return count
end

local function resolveCraftMeta(packId)
    local out = {
        packType = "",
        hasX1 = false,
        hasX3 = false,
        hasX9 = false,
        foundButton = false,
    }
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local cf = sg and sg:FindFirstChild("CraftFrame")
    if not cf then
        return out
    end
    local container = cf:FindFirstChild("Container")
    local itemLists = container and container:FindFirstChild("ItemLists")
    local btn = itemLists and itemLists:FindFirstChild(tostring(packId))
    if btn then
        out.foundButton = true
        local attrType = nil
        pcall(function()
            attrType = btn:GetAttribute("Type")
        end)
        if attrType ~= nil then
            out.packType = tostring(attrType)
        end
    end
    out.hasX1 = cf:FindFirstChild("Craft_x1_Btn", true) ~= nil
    out.hasX3 = cf:FindFirstChild("Craft_x3_Btn", true) ~= nil
    out.hasX9 = cf:FindFirstChild("Craft_x9_Btn", true) ~= nil
    return out
end

function GearService.inspectCraftMeta(packId)
    return resolveCraftMeta(tonumber(packId) or 1)
end

local function findShardCollectorPosition()
    local shopPart = ReplicatedStorage:FindFirstChild("ShopPart")
    if shopPart and shopPart:IsA("BasePart") then
        return shopPart.Position
    end
    local map = Workspace:FindFirstChild("Map")
    local npcFolder = map and map:FindFirstChild("QuestNPC")
    local npc = npcFolder and npcFolder:FindFirstChild("Shard Collector")
    if npc then
        local part = npc:IsA("BasePart") and npc
            or npc:FindFirstChild("HumanoidRootPart")
            or npc:FindFirstChildWhichIsA("BasePart", true)
        if part then
            return part.Position
        end
    end
    return nil
end

function GearService.getShardCollectorDistance()
    local npcPos = findShardCollectorPosition()
    local hrp = State.getHRP()
    if not npcPos or not hrp then
        return nil
    end
    return (hrp.Position - npcPos).Magnitude
end

local function hideClaimPopupIfEnabled()
    if Config.get("pack_suppress_popup") ~= true then
        return
    end
    local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    if not sg then
        return
    end
    local frame = sg:FindFirstChild("Claim_Item_Frame")
    if frame and frame:IsA("GuiObject") and frame.Visible then
        pcall(function()
            frame.Visible = false
        end)
    end
    if (os.clock() - lastHiddenRollAt) <= 5.5 then
        local craftFrame = sg:FindFirstChild("CraftFrame")
        if craftFrame and craftFrame:IsA("GuiObject") and craftFrame.Visible then
            pcall(function()
                craftFrame.Visible = false
            end)
        end
    end
end

-- --- Pack Ownership Intelligence ---
local function buildOwnedItemGroups(data, cfgItems)
    local ownedGroups = {}
    local owned = type(data) == "table" and type(data.Items) == "table" and data.Items or {}
    local function markOwned(k)
        ownedGroups[k] = true
        local meta = type(cfgItems) == "table" and cfgItems[k] or nil
        if type(meta) == "table" and meta.Type == "Wing" and meta.ItemGroup ~= nil and tostring(meta.ItemGroup) ~= "" then
            ownedGroups[tostring(meta.ItemGroup)] = true
        end
    end

    for k, qty in pairs(owned) do
        local qtyNum = (type(qty) == "table" and (tonumber(qty.Amount or qty.Qty or qty.Count or qty.Value) or 0))
            or (tonumber(qty) or 0)
        if qtyNum > 0 then
            markOwned(k)
        end
    end

    local unlocksLog = type(data) == "table" and type(data.UnlocksLog) == "table" and data.UnlocksLog or nil
    if unlocksLog then
        local itemIndex = type(unlocksLog.ItemIndex) == "table" and unlocksLog.ItemIndex or nil
        if itemIndex then
            for k, unlocked in pairs(itemIndex) do
                if unlocked == true then
                    markOwned(k)
                end
            end
        end
        for k, unlocked in pairs(unlocksLog) do
            if k ~= "ItemIndex" and unlocked == true then
                markOwned(k)
            end
        end
    end
    return ownedGroups
end

function GearService.buildOwnedItemGroups(data, cfgItems)
    local srcData = type(data) == "table" and data or State.getClientData()
    local srcCfgItems = cfgItems
    if type(srcCfgItems) ~= "table" then
        local itemCfg = Registry.getItemConfig()
        srcCfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
    end
    return buildOwnedItemGroups(srcData, srcCfgItems)
end

function GearService.isPackOwned(packId, prebuiltGroups)
    local packItems = Registry.getPackItems(packId)
    if #packItems == 0 then
        return false, 0, 0
    end
    local data = State.getClientData()
    local ownedGroups = prebuiltGroups
    if type(ownedGroups) ~= "table" then
        local itemCfg = Registry.getItemConfig()
        local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
        ownedGroups = buildOwnedItemGroups(data, cfgItems)
    end
    local requireTopWing = Config.get("pack_require_top_wing") ~= false
    local rawItems = type(data) == "table" and type(data.Items) == "table" and data.Items or {}
    local itemIndex = type(data) == "table"
        and type(data.UnlocksLog) == "table"
        and type(data.UnlocksLog.ItemIndex) == "table"
        and data.UnlocksLog.ItemIndex
        or {}

    local ownedCount = 0
    for _, entry in ipairs(packItems) do
        local itemId = tostring(entry.key or "")
        local isBaseTopWing = (string.match(itemId, "^Wing%d+$") ~= nil)
        if requireTopWing and isBaseTopWing then
            local rawQty = rawItems[itemId]
            local qty = type(rawQty) == "number" and rawQty
                or (type(rawQty) == "table" and (tonumber(rawQty.Amount or rawQty.Count or rawQty.Value or rawQty.Qty) or 0) or 0)
            if qty > 0 or itemIndex[itemId] == true then
                ownedCount = ownedCount + 1
            end
        elseif ownedGroups[entry.groupKey] or ownedGroups[entry.key] then
            ownedCount = ownedCount + 1
        end
    end
    return ownedCount >= #packItems, ownedCount, #packItems
end

function GearService.getPackPlannerSummary()
    local packs = Registry.getPacks()
    local totalPacks = type(packs) == "table" and #packs or 0
    local shards = tonumber(State.getStat("Shards")) or 0
    if totalPacks == 0 then
        return string.format('<font color="#94A3B8"><b>Pack Planner:</b> Loading... | Shards: %s</font>', State.formatNumber(shards)), nil
    end

    local data = State.getClientData()
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
    local ownedGroups = buildOwnedItemGroups(data, cfgItems)

    local completedCount = 0
    local nextIncompletePackId = nil
    local incompleteLines = {}
    for _, p in ipairs(packs) do
        local isDone, ownedCnt, totalCnt = GearService.isPackOwned(p.id, ownedGroups)
        if isDone then
            completedCount = completedCount + 1
        else
            if nextIncompletePackId == nil then
                nextIncompletePackId = p.id
            end
            if #incompleteLines < 4 then
                local missing = math.max(0, (tonumber(totalCnt) or 0) - (tonumber(ownedCnt) or 0))
                local price = tonumber(p.price) or 0
                local x9Cost = price * 9
                local readyTag = (x9Cost > 0 and shards >= x9Cost) and ' <font color="#34D399"><b>[READY x9]</b></font>' or ""
                table.insert(
                    incompleteLines,
                    string.format(
                        '<font color="#CBD5E1">Pack #%d: %d/%d (%d left | x9: %s)</font>%s',
                        tonumber(p.id) or 0,
                        tonumber(ownedCnt) or 0,
                        tonumber(totalCnt) or 0,
                        missing,
                        State.formatNumber(x9Cost),
                        readyTag
                    )
                )
            end
        end
    end

    if nextIncompletePackId == nil then
        return string.format(
            '<font color="#94A3B8"><b>SHARD PACK PLANNER</b></font>\n<font color="#34D399"><b>All Shard Packs 100%% Owned!</b></font> (%d/%d | Shards: %s)',
            completedCount,
            totalPacks,
            State.formatNumber(shards)
        ), nil
    end

    local header = string.format(
        '<font color="#94A3B8"><b>SHARD PACK PLANNER</b></font>\n<font color="#F5B82E"><b>%d/%d Packs 100%%</b></font> | Shards: %s',
        completedCount,
        totalPacks,
        State.formatNumber(shards)
    )
    return header .. "\n" .. table.concat(incompleteLines, "\n"), nextIncompletePackId
end

-- --- Equipment Controls ---
function GearService.equipBestNow()
    local ok = State.fireRemote({ "InvRequest", "EquipBestEquipment_Request" })
    if ok then
        lastEquipBestAt = os.clock()
        lastPresenceSyncStat = nil
        Watcher.recordAction("GEAR", "Equipped best equipment")
    end
    return ok
end

function GearService.unequipAllNow()
    local ok = State.fireRemote({ "InvRequest", "UnequipAllEquipment_Request" })
    if ok then
        Watcher.recordAction("GEAR", "Unequipped all equipment")
    end
    return ok
end

-- --- Skin Slots (Update 1.24) ---
function GearService.getEquippableSkinItems()
    local data = State.getClientData()
    if type(data) ~= "table" then
        return {}
    end
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or nil
    local items = type(data.Items) == "table" and data.Items or {}
    local activeSkins = State.getMirroredSkins()
    local out = {}

    for itemId, rawQty in pairs(items) do
        local qty = type(rawQty) == "number" and rawQty or (type(rawQty) == "table" and tonumber(rawQty.Amount or rawQty.Count or rawQty.Value) or 0)
        if qty > 0 then
            local meta = type(cfgItems) == "table" and cfgItems[itemId] or nil
            local itemType = type(meta) == "table" and meta.Type or nil
            if itemType == "Armor" or itemType == "Wing" or itemType == "Aura" then
                local slotName = (itemType == "Armor" and meta.Category) or itemType
                local rawEq = activeSkins[slotName]
                local eqId = (type(rawEq) == "table") and (rawEq.UID or rawEq.itemID or rawEq.ItemId or rawEq.ItemID) or rawEq
                table.insert(out, {
                    uid = itemId,
                    name = tostring(meta.Name or itemId),
                    slotName = tostring(slotName or itemType),
                    itemId = itemId,
                    equipped = (eqId ~= nil and tostring(eqId) == tostring(itemId)),
                })
            end
        end
    end
    table.sort(out, function(a, b)
        return a.name < b.name
    end)
    return out
end

function GearService.equipSkin(uid)
    if not uid then
        return false, "invalid uid"
    end
    local ok, err = State.fireRemoteThrottled("equip_skin", 1.0, { "InvRequest", "EquipSkin", { UID = uid } })
    if ok then
        Watcher.recordAction("SKIN", "Equipped skin UID " .. tostring(uid))
    end
    return ok, err
end

function GearService.unequipSkin(slotName)
    if not slotName or tostring(slotName) == "" then
        return false, "invalid slotName"
    end
    local ok, err = State.fireRemoteThrottled("unequip_skin", 1.0, { "InvRequest", "UnequipSkin", { SlotName = tostring(slotName) } })
    if ok then
        Watcher.recordAction("SKIN", "Unequipped skin slot " .. tostring(slotName))
    end
    return ok, err
end

function GearService.unequipAllSkinsNow()
    local ok, err = State.fireRemoteThrottled("unequip_all_skins", 1.0, { "InvRequest", "UnequipAllSkins_Request" })
    if ok then
        Watcher.recordAction("SKIN", "Unequipped all skins")
    end
    return ok, err
end

function GearService.saveSkinPreset()
    local preset = {}
    local mirrored = State.getMirroredSkins()
    if type(mirrored) == "table" then
        for slotName, val in pairs(mirrored) do
            if type(val) == "table" and (val.UID or val.itemID or val.ItemId) then
                preset[tostring(slotName)] = val.UID or val.itemID or val.ItemId
            elseif val ~= nil and val ~= false and val ~= "" then
                preset[tostring(slotName)] = val
            end
        end
    end
    if next(preset) == nil then
        local pg = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")
        local eqFrame = pg and pg:FindFirstChild("EquipItemFrame", true)
        if eqFrame then
            for _, child in ipairs(eqFrame:GetDescendants()) do
                if child:IsA("TextLabel") or child:IsA("StringValue") then
                    local slotAttr = child:GetAttribute("SlotName") or child:GetAttribute("Category")
                    local itemAttr = child:GetAttribute("ItemId") or child:GetAttribute("ItemID")
                    if slotAttr and itemAttr and tostring(itemAttr) ~= "" then
                        preset[tostring(slotAttr)] = itemAttr
                    end
                end
            end
        end
    end
    if next(preset) == nil then
        for _, item in ipairs(GearService.getEquippableSkinItems()) do
            if item.equipped then
                preset[item.slotName] = item.uid
            end
        end
    end
    if next(preset) == nil then
        Watcher.recordAction("SKIN", "Skin preset empty; kept existing saved preset")
        return 0
    end
    Config.set("gear_skin_preset", preset)
    Config.save()
    local count = 0
    for _ in pairs(preset) do
        count = count + 1
    end
    Watcher.recordAction("SKIN", string.format("Saved skin preset (%d slot(s))", count))
    return count
end

function GearService.applySkinPreset()
    local preset = Config.get("gear_skin_preset")
    if type(preset) ~= "table" or next(preset) == nil then
        return 0
    end
    local applied = 0
    for _, uid in pairs(preset) do
        if uid ~= nil then
            if applied > 0 then
                task.wait(0.35)
            end
            local ok = State.fireRemote({ "InvRequest", "EquipSkin", { UID = uid } })
            if ok then
                applied = applied + 1
            end
        end
    end
    if applied > 0 then
        Watcher.recordAction("SKIN", string.format("Applied skin preset (%d slot(s))", applied))
    end
    return applied
end

-- --- Shard Packs & Shop ---
local function getPackPrice(packId)
    for _, p in ipairs(Registry.getPacks()) do
        if p.id == packId then
            return p.price
        end
    end
    return 0
end

function GearService.rollPack(packId, count, opts)
    if isRollInFlight then
        return false
    end
    ensureInvRemoteHook()
    isRollInFlight = true
    local okRoll, rollRes = pcall(function()
        local idNum = tonumber(packId) or 1
        local mult = tonumber(count) or 1
        if mult ~= 1 and mult ~= 3 and mult ~= 9 then
            mult = 1
        end
        local meta = resolveCraftMeta(idNum)
        local payload = {
            craftID = tostring(idNum),
            Type = meta.packType or "",
        }
        if mult == 3 or mult == 9 then
            payload.MultipleRoll = mult
        end

        local beforeShards = State.getStat("Shards")
        local packPrice = getPackPrice(idNum)
        local totalCost = packPrice * mult
        if packPrice <= 0 or beforeShards < totalCost then
            return false
        end
        local beforeInvCount = countInventoryItems()
        local beforeRngSeq = lastRngResultSeq
        local beforeInvSeq = lastInvDeltaSeq
        local npcPos = findShardCollectorPosition()
        local hrp = State.getHRP()
        local distToNpc = (npcPos and hrp) and (hrp.Position - npcPos).Magnitude or 0
        local allowProximity = not (type(opts) == "table" and opts.noProximityFallback == true)
        local isForceRoll = type(opts) == "table" and opts.force == true
        local deferNpcTp = (not isForceRoll) and (
            State.isCombatEngaged == true
            or State.isEvading == true
            or State.isCombatRetreating == true
            or State.isUltraInstinctDodging == true
            or State.isQuestTalking == true
            or State.isDead == true
            or State.isCounterAttacking == true
            or State.uiDodgeHopRequested == true
        )

        local function hasRollConfirmed(curShards)
            return (curShards < beforeShards)
                or (countInventoryItems() > beforeInvCount)
                or (lastRngResultSeq > beforeRngSeq)
                or (lastInvDeltaSeq > beforeInvSeq)
        end

        local function fireNearNpc()
            local liveHrp = State.getHRP()
            if not npcPos or not liveHrp or State.isQuestTalking == true then
                return beforeShards, true
            end
            if not State.acquireActionLock("gear_roll_npc", 4.0) then
                return beforeShards, true
            end
            local char = State.getCharacter()
            local lpAttr = LocalPlayer and tonumber(LocalPlayer:GetAttribute("SPTS_BT_Weight")) or 0
            local charAttr = char and tonumber(char:GetAttribute("SPTS_BT_Weight")) or 0
            local data = State.getClientData()
            local eqBt = type(data) == "table" and (tonumber(data.EquippedBTWeight or data.BTWeight) or 0) or 0
            local hasChain = (char and char:FindFirstChild("BTWeight") ~= nil) or lpAttr > 0 or charAttr > 0 or eqBt > 0
            if hasChain then
                local okTs, ts = pcall(require, "services/train_service")
                if okTs and type(ts) == "table" and type(ts.applyBodyChainNow) == "function" then
                    local okUn, res = pcall(ts.applyBodyChainNow, 0, "emergency")
                    if not (okUn and res == true) then
                        if type(ts.unequipChainIfNeeded) == "function" then
                            pcall(ts.unequipChainIfNeeded)
                        end
                        State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })
                    end
                else
                    State.fireRemote({ "BTWeight_Request", 0 }, { priority = true })
                    local hum = State.getHumanoid()
                    if hum then
                        pcall(hum.UnequipTools, hum)
                    end
                end
                task.wait(0.12)
            end
            State.isRollingPack = true
            local after = beforeShards
            local ok, err = pcall(function()
                local prevCf = liveHrp.CFrame
                local prevAirborne = (prevCf.Position.Y >= 40)
                Movement.tpTo(CFrame.new(npcPos + Vector3.new(0, 3, 4)), { skyPlatform = false })
                task.wait(0.2)
                State.fireRemote({ "Craft_Request", payload })
                task.wait(0.45)
                after = State.getStat("Shards")
                Movement.tpTo(prevCf, { skyPlatform = prevAirborne })
            end)
            State.isRollingPack = false
            State.releaseActionLock("gear_roll_npc")
            if not ok then
                Watcher.recordAction("GEAR", "fireNearNpc error: " .. tostring(err))
            end
            return after, false
        end

        local afterShards = beforeShards
        local confirmed = false
        if allowProximity and needShardNpcProximity and npcPos and distToNpc > 20 then
            if deferNpcTp then
                return false
            end
            local aborted = false
            afterShards, aborted = fireNearNpc()
            if aborted then
                return false
            end
            confirmed = hasRollConfirmed(afterShards)
            if not confirmed then
                needShardNpcProximity = false
            end
        else
            local ok = State.fireRemote({ "Craft_Request", payload })
            if not ok then
                return false
            end
            task.wait(0.55)
            afterShards = State.getStat("Shards")
            confirmed = hasRollConfirmed(afterShards)
            if allowProximity and (not deferNpcTp) and (not confirmed) and beforeShards >= totalCost and npcPos and distToNpc > 20 then
                local aborted = false
                afterShards, aborted = fireNearNpc()
                if not aborted then
                    confirmed = hasRollConfirmed(afterShards)
                    if confirmed then
                        needShardNpcProximity = true
                    end
                end
            end
        end

        lastRollAt = os.clock()
        lastHiddenRollAt = os.clock()
        task.delay(0.25, hideClaimPopupIfEnabled)
        task.delay(1.75, hideClaimPopupIfEnabled)
        task.delay(4.00, hideClaimPopupIfEnabled)

        local delta = beforeShards - afterShards
        if confirmed then
            rollBackoffUntil = 0
            if delta > 0 then
                Watcher.recordAction("PACK", string.format("Rolled Pack #%d x%d (-%s Shards)", idNum, mult, State.formatNumber(delta)))
            else
                Watcher.recordAction("PACK", string.format("Rolled Pack #%d x%d (item/RNG confirmed)", idNum, mult))
            end
            return true
        end

        rollBackoffUntil = os.clock() + 6.0
        Watcher.recordAction("PACK", string.format("Roll Pack #%d x%d rejected (no shard/item delta)", idNum, mult))
        return false
    end)
    isRollInFlight = false
    if not okRoll then
        Watcher.recordAction("GEAR", "rollPack error: " .. tostring(rollRes))
        return false
    end
    return rollRes == true
end

function GearService.buyShopItem(itemId)
    if not itemId or tostring(itemId) == "" then
        return false
    end
    local ok = State.fireRemote({ "ShopRequest", "BuyShard", { ItemID = tostring(itemId) } })
    if ok then
        Watcher.recordAction("SHOP", "Purchased Shop item " .. tostring(itemId))
    end
    return ok
end

function GearService.getUnownedShopCollectionItems()
    local shopItems = Registry.getShopItems()
    local data = State.getClientData()
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
    local ownedGroups = buildOwnedItemGroups(data, cfgItems)
    local out = {}
    if type(shopItems) == "table" then
        for _, entry in ipairs(shopItems) do
            if type(entry) == "table" then
                local price = tonumber(entry.price) or 0
                local id = entry.id
                if price > 0 and type(id) == "string" and #id > 0 and not ownedGroups[id] then
                    local meta = type(cfgItems) == "table" and cfgItems[id] or nil
                    local groupOwned = type(meta) == "table"
                        and meta.ItemGroup ~= nil
                        and ownedGroups[tostring(meta.ItemGroup)] == true
                    if not groupOwned then
                        table.insert(out, {
                            id = id,
                            name = tostring(entry.name or id),
                            price = price,
                            itemType = tostring(entry.itemType or ""),
                            rarity = tostring(entry.rarity or ""),
                        })
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.price ~= b.price then
            return a.price < b.price
        end
        return a.name < b.name
    end)
    return out
end

function GearService.buyNextUnownedShopItem(respectReserve)
    local now = os.clock()
    local shards = tonumber(State.getStat("Shards")) or 0
    local reserve = (respectReserve == true) and math.max(0, tonumber(Config.get("pack_shard_reserve")) or 0) or 0
    for _, item in ipairs(GearService.getUnownedShopCollectionItems()) do
        local backoffUntil = tonumber(shopCollectState.backoffById[item.id]) or 0
        if now >= backoffUntil and (shards - item.price) >= reserve then
            shopCollectState.lastBuyAt = now
            shopCollectState.backoffById[item.id] = now + 30.0
            local ok = GearService.buyShopItem(item.id)
            return ok == true, item
        end
    end
    return false, nil
end

local function getEquippedFunctionalAura(data, cfgItems)
    local sources = {}
    if type(mirroredEquipment) == "table" then
        table.insert(sources, mirroredEquipment)
    end
    if type(data) == "table" then
        for _, fieldName in ipairs({ "Equipped", "Equipment", "EquippedItems" }) do
            if type(data[fieldName]) == "table" then
                table.insert(sources, data[fieldName])
            end
        end
    end
    for _, tbl in ipairs(sources) do
        if tbl.Aura ~= nil then
            return tbl.Aura
        end
        if cfgItems then
            for k, v in pairs(tbl) do
                local cand = (type(v) == "string" or type(v) == "number") and v or k
                local meta = cfgItems[cand]
                if type(meta) == "table" and meta.Type == "Aura" then
                    return cand
                end
            end
        end
    end
    return nil
end

local function resolveSmartLoadoutContext()
    if (Config.get("rep_enabled") == true and State.isRepQuestDetour ~= true)
        or State.isCounterAttacking == true
        or tostring(State.activeMode or "") == "Rep"
        or tostring(State.activeMode or "") == "Counter"
    then
        return "PvP"
    end
    if State.isCombatEngaged == true or tostring(State.activeMode or "") == "Combat" then
        return "Combat"
    end
    local stat = tostring(State.activeTrainStat or Config.get("tr_stat") or "FS")
    if FULL_STAT_NAMES[stat] then
        return stat
    end
    return "FS"
end

local function findBestPresenceAuraForStat(statCode, items, cfgItems, dualStatCode)
    local isPvp = (tostring(statCode or "") == "PvP")
    local fullStatName = (not isPvp) and FULL_STAT_NAMES[tostring(statCode or "")] or nil
    local dualFullName = (not isPvp) and dualStatCode and FULL_STAT_NAMES[tostring(dualStatCode)] or nil
    if ((not isPvp) and (not fullStatName)) or type(items) ~= "table" or type(cfgItems) ~= "table" then
        return nil, -1, ""
    end
    local bestUid = nil
    local bestScore = -1
    local bestPrimary = -1
    local bestTotal = -1
    local bestName = ""
    for itemId, rawQty in pairs(items) do
        local qty = type(rawQty) == "number" and rawQty
            or (type(rawQty) == "table" and (tonumber(rawQty.Amount) or tonumber(rawQty.Count) or tonumber(rawQty.Value) or tonumber(rawQty.Qty) or 0) or 0)
        if qty > 0 then
            local meta = cfgItems[itemId]
            if type(meta) == "table" and meta.Type == "Aura" then
                local st = type(meta.Stat) == "table" and meta.Stat or {}
                local primaryBonus = 0
                local score = 0
                if isPvp then
                    local dmg = tonumber(st.Damage) or 0
                    local hp = tonumber(st.MaxHealth) or 0
                    local fs = tonumber(st.FistStrength) or 0
                    local pp = tonumber(st.PsychicPower) or 0
                    local bt = tonumber(st.BodyToughness) or 0
                    primaryBonus = math.max(dmg, hp, fs, pp)
                    score = (dmg * 1200) + (hp * 4) + ((fs + pp) * 0.5) + (bt * 0.5)
                else
                    primaryBonus = tonumber(st[fullStatName]) or tonumber(st[statCode]) or 0
                    local dualBonus = (dualFullName and dualFullName ~= fullStatName)
                        and (tonumber(st[dualFullName]) or tonumber(st[dualStatCode]) or 0)
                        or 0
                    score = primaryBonus + (dualBonus * 0.45)
                end
                local totalBonus = (tonumber(st.FistStrength) or 0)
                    + (tonumber(st.BodyToughness) or 0)
                    + (tonumber(st.PsychicPower) or 0)
                    + (tonumber(st.MovementSpeed) or 0)
                    + (tonumber(st.JumpForce) or 0)
                    + (tonumber(st.Damage) or 0)
                    + (tonumber(st.MaxHealth) or 0)
                if score > bestScore or (score == bestScore and primaryBonus > bestPrimary) or (score == bestScore and primaryBonus == bestPrimary and totalBonus > bestTotal) then
                    bestScore = score
                    bestPrimary = primaryBonus
                    bestTotal = totalBonus
                    bestUid = itemId
                    bestName = tostring(meta.Name or itemId)
                end
            end
        end
    end
    return bestUid, bestPrimary, bestName
end

local function equipBestPresenceForStat(statCode)
    local sCode = tostring(statCode or "")
    if sCode ~= "PvP" and not FULL_STAT_NAMES[sCode] then
        return nil
    end
    if State.getStat("PP") < 1e9 then
        return false
    end
    local data = State.getClientData()
    local itemCfg = Registry.getItemConfig()
    local items = type(data) == "table" and type(data.Items) == "table" and data.Items or nil
    local cfgItems = type(itemCfg) == "table" and type(itemCfg.Items) == "table" and itemCfg.Items or nil
    if not items or not cfgItems or next(cfgItems) == nil then
        return nil
    end

    local bestUid, bestPrimary, bestName = findBestPresenceAuraForStat(statCode, items, cfgItems, State.activeTrainDualStat)

    if not bestUid or bestPrimary <= 0 then
        return true
    end

    local equippedAura = getEquippedFunctionalAura(data, cfgItems)
    if equippedAura ~= nil and tostring(equippedAura) == tostring(bestUid) then
        return true
    end

    local ok = State.fireRemote({ "InvRequest", "Equip", { UID = bestUid } })
    if ok then
        lastEquipBestAt = os.clock()
        lastEquippedPresence = {
            uid = bestUid,
            name = bestName,
            primaryBonus = bestPrimary,
            stat = tostring(statCode),
            at = lastEquipBestAt,
        }
        Watcher.recordAction("GEAR", string.format("Presence %s -> %s", tostring(statCode), bestName))
    end
    return ok
end

function GearService.getActivePresenceInfo()
    local data = State.getClientData()
    local itemCfg = Registry.getItemConfig()
    local items = type(data) == "table" and type(data.Items) == "table" and data.Items or nil
    local cfgItems = type(itemCfg) == "table" and type(itemCfg.Items) == "table" and itemCfg.Items or nil
    local activeStat = (resolveSmartLoadoutContext() == "PvP") and "PvP" or (State.activeTrainStat or Config.get("tr_stat") or "FS")
    local bestUid, bestPrimary = findBestPresenceAuraForStat(activeStat, items, cfgItems, State.activeTrainDualStat)
    local canWearAura = (State.getStat("PP") >= 1e9)

    local equippedAura = getEquippedFunctionalAura(data, cfgItems)
    local charAccAura = nil
    local char = LocalPlayer and LocalPlayer.Character
    if char then
        local acc = char:FindFirstChild("SPTS_InvAcc_Aura")
        if acc then
            charAccAura = acc:GetAttribute("UID") or acc:GetAttribute("ItemID") or acc:GetAttribute("ItemId")
            if charAccAura == nil and acc:IsA("StringValue") then
                charAccAura = acc.Value
            end
            if charAccAura == nil then
                charAccAura = "SPTS_InvAcc_Aura"
            end
        end
    end
    if equippedAura == nil then
        if charAccAura ~= nil and charAccAura ~= "SPTS_InvAcc_Aura" then
            equippedAura = charAccAura
        elseif type(lastEquippedPresence) == "table" and lastEquippedPresence.uid ~= nil then
            equippedAura = lastEquippedPresence.uid
        elseif charAccAura ~= nil then
            equippedAura = charAccAura
        end
    end
    local eqMeta = (equippedAura ~= nil and cfgItems) and cfgItems[equippedAura] or nil
    local fallbackName = (type(lastEquippedPresence) == "table" and tostring(lastEquippedPresence.uid) == tostring(equippedAura))
        and lastEquippedPresence.name
        or nil
    local itemName = (type(eqMeta) == "table" and tostring(eqMeta.Name or equippedAura))
        or (fallbackName and tostring(fallbackName))
        or (equippedAura ~= nil and tostring(equippedAura) or "None")
    local eqSt = (type(eqMeta) == "table" and type(eqMeta.Stat) == "table") and eqMeta.Stat or {}
    local fullStatName = FULL_STAT_NAMES[tostring(activeStat)]
    local primaryBonus = (activeStat == "PvP")
        and math.max(
            tonumber(eqSt.Damage) or 0,
            tonumber(eqSt.MaxHealth) or 0,
            tonumber(eqSt.FistStrength) or 0,
            tonumber(eqSt.PsychicPower) or 0
        )
        or (fullStatName and (tonumber(eqSt[fullStatName]) or tonumber(eqSt[activeStat]) or 0) or 0)
    if primaryBonus == 0 and type(lastEquippedPresence) == "table"
        and tostring(lastEquippedPresence.uid) == tostring(equippedAura)
        and tostring(lastEquippedPresence.stat) == tostring(activeStat)
    then
        primaryBonus = tonumber(lastEquippedPresence.primaryBonus) or 0
    end
    local verified = false
    if not canWearAura then
        verified = false
    elseif bestPrimary <= 0 then
        verified = (equippedAura ~= nil)
    elseif equippedAura ~= nil then
        if bestUid ~= nil then
            verified = (tostring(equippedAura) == tostring(bestUid))
        else
            verified = (primaryBonus > 0)
        end
    end
    return {
        stat = tostring(activeStat),
        itemName = itemName,
        itemId = equippedAura,
        primaryBonus = primaryBonus,
        verified = verified,
    }
end

-- --- Smart Context Gear Optimizer (v1672 verified) ---
local function scoreItemForContext(meta, context)
    if type(meta) ~= "table" or type(meta.Stat) ~= "table" then
        return 0
    end
    local st = meta.Stat
    local dmg = tonumber(st.Damage) or 0
    local bt = tonumber(st.BodyToughness) or 0
    local hp = tonumber(st.MaxHealth) or 0
    local fs = tonumber(st.FistStrength) or 0
    local pp = tonumber(st.PsychicPower) or 0
    local ms = tonumber(st.MovementSpeed) or 0
    local jf = tonumber(st.JumpForce) or 0
    local dualStat = State.activeTrainDualStat
    local dualBonus = 0
    if dualStat and dualStat ~= context then
        local dualMap = { FS = fs, BT = bt, PP = pp, MS = ms, JF = jf }
        dualBonus = (dualMap[dualStat] or 0) * 0.45
    end
    if context == "PvP" then
        return (dmg * 1200) + (hp * 4) + ((fs + pp) * 0.5) + (bt * 0.5)
    elseif context == "Combat" then
        return (dmg * 1000) + ((fs + pp) * 0.5) + (hp * 0.05)
    elseif context == "BT" then
        return bt + hp + dualBonus
    elseif context == "FS" then
        return fs + (dmg * 0.01) + dualBonus
    elseif context == "PP" then
        return pp + (dmg * 0.01) + dualBonus
    elseif context == "MS" then
        return ms + (jf * 0.01) + dualBonus
    elseif context == "JF" then
        return jf + (ms * 0.01) + dualBonus
    end
    return dmg + bt + fs + pp
end

GearService.resolveSmartLoadoutContext = resolveSmartLoadoutContext
GearService.scoreItemForContext = scoreItemForContext

local function resolveDynamicSmartSlots(cfgItems)
    if type(cfgItems) ~= "table" or next(cfgItems) == nil then
        return VERIFIED_SMART_SLOTS, VERIFIED_SMART_SLOT_SET
    end
    local slotSet = { Wing = true }
    local armorCats = {}
    local seen = { Wing = true }
    for _, meta in pairs(cfgItems) do
        if type(meta) == "table" and meta.Type == "Armor" and meta.Category ~= nil then
            local cat = tostring(meta.Category)
            if #cat > 0 and not seen[cat] then
                seen[cat] = true
                slotSet[cat] = true
                table.insert(armorCats, cat)
            end
        end
    end
    if #armorCats == 0 then
        return VERIFIED_SMART_SLOTS, VERIFIED_SMART_SLOT_SET
    end
    table.sort(armorCats)
    local slots = {}
    for _, cat in ipairs(armorCats) do
        table.insert(slots, cat)
    end
    table.insert(slots, "Wing")
    return slots, slotSet
end

local function getEquippedNonAuraBySlot(data, cfgItems, slotSet)
    local equipped = {}
    local activeSlotSet = type(slotSet) == "table" and slotSet or select(2, resolveDynamicSmartSlots(cfgItems))
    local sources = {}
    if type(mirroredEquipment) == "table" then
        table.insert(sources, mirroredEquipment)
    end
    if type(data) == "table" then
        for _, fieldName in ipairs({ "Equipped", "Equipment", "EquippedItems" }) do
            if type(data[fieldName]) == "table" then
                table.insert(sources, data[fieldName])
            end
        end
    end
    for _, tbl in ipairs(sources) do
        for k, v in pairs(tbl) do
            local itemId = (type(v) == "string" or type(v) == "number") and v or k
            local meta = type(cfgItems) == "table" and cfgItems[itemId] or nil
            if type(meta) == "table" and meta.Type ~= "Aura" then
                local slotName = (meta.Type == "Armor" and meta.Category) or meta.Type
                if slotName and activeSlotSet[tostring(slotName)] and equipped[tostring(slotName)] == nil then
                    equipped[tostring(slotName)] = itemId
                end
            elseif activeSlotSet[tostring(k)] and itemId ~= nil and itemId ~= false and itemId ~= "" and equipped[tostring(k)] == nil then
                equipped[tostring(k)] = itemId
            end
        end
    end
    return equipped
end

local function stepSmartLoadout(now)
    if Config.get("gear_smart_loadout_enabled") ~= true then
        return false
    end
    if State.isRollingPack == true or State.isDead == true or State.isEvading == true then
        return false
    end
    local paceSec = smartSyncMeta.paceSec or SMART_MULTI_SLOT_PACE_SEC
    if (now - lastSmartSwapAt) < paceSec then
        return false
    end
    local context = resolveSmartLoadoutContext()
    lastSmartContext = context
    local dualChanged = (context ~= "PvP" and context ~= "Combat" and State.activeTrainDualStat ~= smartSyncMeta.lastSmartDual)
    if (not dualChanged)
        and next(pendingSlotEquip) == nil
        and lastSmartScanSeq == lastInvDeltaSeq
        and lastSmartScanContext == context
        and lastSmartScanAt > 0
        and (now - lastSmartScanAt) < SMART_SCAN_REFRESH_SEC
    then
        return false
    end
    local data = State.getClientData()
    local itemCfg = Registry.getItemConfig()
    local items = type(data) == "table" and type(data.Items) == "table" and data.Items or nil
    local cfgItems = type(itemCfg) == "table" and type(itemCfg.Items) == "table" and itemCfg.Items or nil
    if not items or not cfgItems or next(cfgItems) == nil then
        return false
    end
    local smartSlots, smartSlotSet = resolveDynamicSmartSlots(cfgItems)
    local currentBySlot = getEquippedNonAuraBySlot(data, cfgItems, smartSlotSet)

    for pSlot, pInfo in pairs(pendingSlotEquip) do
        if type(pInfo) == "table" then
            if tostring(currentBySlot[pSlot] or "") == tostring(pInfo.uid) then
                pendingSlotEquip[pSlot] = nil
                slotBackoffUntil[pSlot] = nil
            elseif (now - (tonumber(pInfo.at) or 0)) >= 1.5 then
                slotBackoffUntil[pSlot] = now + 20.0
                pendingSlotEquip[pSlot] = nil
                Watcher.recordAction("GEAR", string.format("Smart Gear backoff %s (20s)", tostring(pSlot)))
            end
        else
            pendingSlotEquip[pSlot] = nil
        end
    end

    local bestBySlot = {}
    for itemId, rawQty in pairs(items) do
        local qty = type(rawQty) == "number" and rawQty
            or (type(rawQty) == "table" and (tonumber(rawQty.Amount) or tonumber(rawQty.Count) or tonumber(rawQty.Value) or tonumber(rawQty.Qty) or 0) or 0)
        if qty > 0 then
            local meta = cfgItems[itemId]
            if type(meta) == "table" and (meta.Type == "Armor" or meta.Type == "Wing") then
                local slotName = (meta.Type == "Armor" and meta.Category) or meta.Type
                slotName = tostring(slotName or "")
                if smartSlotSet[slotName] then
                    local score = scoreItemForContext(meta, context)
                    local prev = bestBySlot[slotName]
                    if (not prev) or score > prev.score then
                        bestBySlot[slotName] = {
                            uid = itemId,
                            name = tostring(meta.Name or itemId),
                            score = score,
                        }
                    end
                end
            end
        end
    end

    local swappedSlot = nil
    local swappedName = nil
    for _, slotName in ipairs(smartSlots) do
        local best = bestBySlot[slotName]
        local curId = currentBySlot[slotName]
        local isBackedOff = (slotBackoffUntil[slotName] or 0) > now
        local isPending = pendingSlotEquip[slotName] ~= nil
        if (not isBackedOff) and (not isPending) and best and best.score > 0 and tostring(curId or "") ~= tostring(best.uid) then
            local ok = State.fireRemoteThrottled("smart_gear_" .. slotName, 1.0, { "InvRequest", "Equip", { UID = best.uid } })
            if ok then
                lastSmartSwapAt = now
                smartSyncMeta.paceSec = SMART_MULTI_SLOT_PACE_SEC
                pendingSlotEquip[slotName] = { uid = best.uid, at = now }
                lastSmartEquipped[slotName] = best.name
                swappedSlot = slotName
                swappedName = best.name
                Watcher.recordAction("GEAR", string.format("Smart Gear [%s] %s -> %s", context, slotName, best.name))
                break
            end
        elseif curId ~= nil and cfgItems[curId] then
            lastSmartEquipped[slotName] = tostring(cfgItems[curId].Name or curId)
        end
    end

    if swappedSlot == nil and next(pendingSlotEquip) == nil then
        lastSmartScanSeq = lastInvDeltaSeq
        lastSmartScanContext = context
        lastSmartScanAt = now
        smartSyncMeta.lastSmartDual = (context ~= "PvP" and context ~= "Combat") and State.activeTrainDualStat or nil
        smartSyncMeta.paceSec = SMART_MULTI_SLOT_PACE_SEC
    end
    return swappedSlot ~= nil, swappedSlot, swappedName
end

function GearService.getSmartLoadoutStatus()
    local itemCfg = Registry.getItemConfig()
    local cfgItems = type(itemCfg) == "table" and type(itemCfg.Items) == "table" and itemCfg.Items or nil
    local smartSlots = resolveDynamicSmartSlots(cfgItems)
    local parts = {}
    for _, slotName in ipairs(smartSlots) do
        local nm = lastSmartEquipped[slotName]
        if nm and nm ~= "" then
            table.insert(parts, slotName .. ":" .. nm)
        end
    end
    local summary = (#parts > 0) and table.concat(parts, " | ") or "Awaiting swap / inventory"
    return {
        context = lastSmartContext,
        equippedSummary = summary,
        lastSwapAt = lastSmartSwapAt,
        verifiedSlots = smartSlots,
    }
end

function GearService.stepFast()
    return stepSmartLoadout(os.clock())
end

-- --- Auto Step ---
local function computePackMissProb(packId, ownedGroups)
    local packItems = Registry.getPackItems(packId)
    if type(packItems) ~= "table" or #packItems == 0 then
        return 0.50
    end
    local shardWeight = (type(Registry.getPackShardWeight) == "function")
        and math.max(0, tonumber(Registry.getPackShardWeight(packId)) or 0)
        or 0
    local hasRealOdds = (shardWeight > 0)
    for _, entry in ipairs(packItems) do
        local rawW = tonumber(entry.chance or entry.Chance or entry.weight or entry.Weight or entry.Rate or entry.rate) or 0
        if rawW > 0 then
            hasRealOdds = true
            break
        end
    end
    local missWeight = 0
    local totalWeight = hasRealOdds and shardWeight or 0
    local missingCount = 0
    for _, entry in ipairs(packItems) do
        local w = hasRealOdds
            and math.max(0, tonumber(entry.chance or entry.Chance or entry.weight or entry.Weight or entry.Rate or entry.rate) or 0)
            or 1
        totalWeight = totalWeight + w
        if not (ownedGroups[entry.groupKey] or ownedGroups[entry.key]) then
            missWeight = missWeight + w
            missingCount = missingCount + 1
        end
    end
    if missingCount == 0 then
        return 0
    end
    if totalWeight > 0 then
        return math.clamp(missWeight / totalWeight, 0, 1)
    end
    return math.clamp(missingCount / #packItems, 0, 1)
end

function GearService.stepAuto()
    local now = os.clock()
    ensureInvRemoteHook()
    hideClaimPopupIfEnabled()

    if not requestedFullInvBoot and State.isSaveLoaded() then
        local mirrored = State.getMirroredSkins()
        if type(mirrored) ~= "table" or next(mirrored) == nil then
            requestedFullInvBoot = true
            State.fireRemote({ "InvRequest", "Full" })
        else
            requestedFullInvBoot = true
        end
    end

    local curInvCount = countInventoryItems()
    local autoBestActive = (Config.get("gear_auto_best") == true and Config.get("gear_smart_loadout_enabled") ~= true)
    local shouldAdvanceInvCount = (lastInvCount < 0) or (curInvCount <= lastInvCount) or (not autoBestActive)
    if lastInvCount >= 0 and curInvCount > lastInvCount then
        if autoBestActive and (now - lastEquipBestAt) >= 3.0 then
            GearService.equipBestNow()
            shouldAdvanceInvCount = true
        end
    end
    if shouldAdvanceInvCount then
        lastInvCount = curInvCount
    end

    local desiredPresenceStat = (resolveSmartLoadoutContext() == "PvP") and "PvP" or State.activeTrainStat
    local desiredDualStat = (desiredPresenceStat == "PvP") and nil or State.activeTrainDualStat
    if Config.get("gear_auto_best_on_stat_switch") == true and desiredPresenceStat ~= nil and (not State.isDead) and (not State.isEvading) then
        local dualChanged = (desiredDualStat ~= smartSyncMeta.lastAuraDual)
        local invChanged = (lastInvDeltaSeq ~= smartSyncMeta.invSeq)
        if desiredPresenceStat ~= lastSeenTrainStat then
            lastSeenTrainStat = desiredPresenceStat
            trainStatChangedAt = now
        elseif dualChanged then
            smartSyncMeta.lastAuraDual = desiredDualStat
            lastPresenceSyncStat = nil
            trainStatChangedAt = now
        elseif invChanged then
            lastPresenceSyncStat = nil
        end
        local settleSec = (desiredPresenceStat == "PvP") and 0.4 or 1.5
        local equipCd = (desiredPresenceStat == "PvP") and 1.5 or 5.0
        if (now - trainStatChangedAt) >= settleSec and lastPresenceSyncStat ~= lastSeenTrainStat and (now - lastEquipBestAt) >= equipCd then
            local presenceRes = equipBestPresenceForStat(lastSeenTrainStat)
            if presenceRes == nil then
                if GearService.equipBestNow() then
                    lastPresenceSyncStat = lastSeenTrainStat
                    smartSyncMeta.lastAuraDual = desiredDualStat
                    smartSyncMeta.invSeq = lastInvDeltaSeq
                end
            elseif presenceRes == true then
                lastPresenceSyncStat = lastSeenTrainStat
                smartSyncMeta.lastAuraDual = desiredDualStat
                smartSyncMeta.invSeq = lastInvDeltaSeq
            end
        end
    end

    stepSmartLoadout(now)

    if Config.get("gear_auto_buy_shop_collection") == true
        and not isAutoRolling
        and not State.isQuestTalking
        and not State.isDead
        and not State.isEvading
        and not State.isCounterAttacking
        and not State.uiDodgeHopRequested
        and (now - (shopCollectState.lastBuyAt or 0)) >= 3.5
    then
        GearService.buyNextUnownedShopItem(true)
    end

    if Config.get("pack_auto_roll") == true
        and not isAutoRolling
        and not State.isQuestTalking
        and not State.isActionLockedByOther("gear_roll_npc")
        and not State.isDead
        and not State.isCounterAttacking
        and not State.uiDodgeHopRequested
        and now >= rollBackoffUntil
        and (now - lastRollAt) >= 2.0
    then
        local packId = tonumber(Config.get("pack_id")) or 1
        local wantSmartCollection = Config.get("pack_smart_collection") == true
        local wantStop = Config.get("pack_stop_when_owned") == true
        local wantAdvance = Config.get("pack_auto_advance") == true
        if wantSmartCollection then
            local data = State.getClientData()
            local itemCfg = Registry.getItemConfig()
            local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
            local ownedGroups = buildOwnedItemGroups(data, cfgItems)
            local bestPack = nil
            for _, p in ipairs(Registry.getPacks()) do
                if not GearService.isPackOwned(p.id, ownedGroups) then
                    local pPrice = tonumber(p.price) or 0
                    if pPrice > 0 then
                        local bPrice = bestPack and (tonumber(bestPack.price) or math.huge) or math.huge
                        if (not bestPack) or pPrice < bPrice or (pPrice == bPrice and (tonumber(p.id) or math.huge) < (tonumber(bestPack.id) or math.huge)) then
                            bestPack = p
                        end
                    end
                end
            end
            if not bestPack then
                return
            end
            if bestPack.id ~= packId then
                packId = bestPack.id
                Config.set("pack_id", packId)
                Watcher.recordAction("PACK", "Smart Collection selected Pack #" .. tostring(packId))
            end
        elseif wantStop or wantAdvance then
            local data = State.getClientData()
            local itemCfg = Registry.getItemConfig()
            local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
            local ownedGroups = buildOwnedItemGroups(data, cfgItems)
            if GearService.isPackOwned(packId, ownedGroups) then
                if wantAdvance then
                    local nextUnowned = nil
                    local packs = Registry.getPacks()
                    for _, p in ipairs(packs) do
                        if p.id > packId and not GearService.isPackOwned(p.id, ownedGroups) then
                            nextUnowned = p.id
                            break
                        end
                    end
                    if not nextUnowned then
                        for _, p in ipairs(packs) do
                            if not GearService.isPackOwned(p.id, ownedGroups) then
                                nextUnowned = p.id
                                break
                            end
                        end
                    end
                    if nextUnowned then
                        packId = nextUnowned
                        Config.set("pack_id", packId)
                        Watcher.recordAction("PACK", "Advanced auto-roll to Pack #" .. tostring(packId))
                    else
                        return
                    end
                else
                    return
                end
            end
        end

        local rollCount = tonumber(Config.get("pack_roll_count")) or 1
        local reserve = tonumber(Config.get("pack_shard_reserve")) or 0
        local shards = State.getStat("Shards")
        local packPrice = getPackPrice(packId)
        if wantSmartCollection then
            local data = State.getClientData()
            local itemCfg = Registry.getItemConfig()
            local cfgItems = type(itemCfg) == "table" and itemCfg.Items or {}
            local ownedGroups = buildOwnedItemGroups(data, cfgItems)
            local pMiss = computePackMissProb(packId, ownedGroups)
            local preferredMult = (pMiss >= 0.40) and 1 or ((pMiss >= 0.15) and 3 or 9)
            local capMult = math.min(preferredMult, rollCount)
            local chosenCount = 0
            for _, mult in ipairs({ 9, 3, 1 }) do
                if mult <= capMult and packPrice > 0 and (shards - reserve) >= (packPrice * mult) then
                    chosenCount = mult
                    break
                end
            end
            if chosenCount <= 0 then
                return
            end
            rollCount = chosenCount
        end
        local totalCost = packPrice * rollCount
        if packPrice > 0 and shards >= totalCost and (shards - totalCost) >= reserve then
            isAutoRolling = true
            task.spawn(function()
                pcall(GearService.rollPack, packId, rollCount)
                isAutoRolling = false
            end)
        end
    end
end

function GearService.destroy()
    if invHandlerConn then
        pcall(function()
            invHandlerConn:Disconnect()
        end)
        invHandlerConn = nil
    end
    needShardNpcProximity = false
    requestedFullInvBoot = false
    isAutoRolling = false
    isRollInFlight = false
    rollBackoffUntil = 0
    lastSeenTrainStat = nil
    trainStatChangedAt = 0
    lastPresenceSyncStat = nil
    lastEquippedPresence = nil
    lastSmartSwapAt = 0
    lastSmartContext = "Idle"
    lastSmartEquipped = {}
    lastSmartScanSeq = -1
    lastSmartScanContext = nil
    lastSmartScanAt = 0
    slotBackoffUntil = {}
    pendingSlotEquip = {}
    mirroredEquipment = nil
    smartSyncMeta.lastSmartDual = nil
    smartSyncMeta.lastAuraDual = nil
    smartSyncMeta.invSeq = -1
    smartSyncMeta.paceSec = SMART_MULTI_SLOT_PACE_SEC
    shopCollectState.lastBuyAt = 0
    shopCollectState.backoffById = {}
end

return GearService
