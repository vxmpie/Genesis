-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Watcher = {}
Watcher.ringSeq = 0
local MAX_LOGS = 40
local BYTE_HISTORY_CAP = 12
local FRAME_SAMPLE_CAP = 60
local HUB_DIR = "GenesisHub"
local DIAG_DIR = "GenesisHub/diagnostics"
local DIAG_REL_PATH = DIAG_DIR .. "/warnetopia_diag.json"
local DIAG_FULL_PATH = "/storage/emulated/0/Delta/Workspace/" .. DIAG_REL_PATH

local LocalPlayer = Players.LocalPlayer
local ringBuffer = {}
local byteHistory = {}
local ringSeq = 0

local frameSamples = table.create(FRAME_SAMPLE_CAP, 0)
local frameIdx = 0
local frameCount = 0
local perfBuckets = {}
local perfMetaProvider = nil
local abBenchmarkResults = nil

local renderSteppedConn = RunService.RenderStepped:Connect(function(dt)
    if type(dt) == "number" and dt > 0 then
        frameIdx = (frameIdx % FRAME_SAMPLE_CAP) + 1
        frameSamples[frameIdx] = dt
        if frameCount < FRAME_SAMPLE_CAP then
            frameCount = frameCount + 1
        end
    end
end)

local function formatPayload(payload)
    if type(payload) ~= "table" then
        return tostring(payload or "")
    end
    local parts = {}
    for k, v in pairs(payload) do
        table.insert(parts, tostring(k) .. "=" .. tostring(v))
    end
    table.sort(parts)
    local joined = table.concat(parts, ", ")
    if #joined > 160 then
        joined = string.sub(joined, 1, 157) .. "..."
    end
    return joined
end

local function pushEntry(kind, name, detail)
    ringSeq = ringSeq + 1
    Watcher.ringSeq = ringSeq
    local entry = {
        seq = ringSeq,
        clock = os.clock(),
        time = os.date("%H:%M:%S"),
        kind = kind,
        name = tostring(name or ""),
        detail = tostring(detail or ""),
    }
    table.insert(ringBuffer, entry)
    while #ringBuffer > MAX_LOGS do
        table.remove(ringBuffer, 1)
    end
    return entry
end

function Watcher.recordAction(actionName, payload)
    local entry = pushEntry("ACT", actionName, formatPayload(payload))
    if type(actionName) == "string" and string.sub(actionName, 1, 5) == "byte_" then
        table.insert(byteHistory, entry)
        while #byteHistory > BYTE_HISTORY_CAP do
            table.remove(byteHistory, 1)
        end
    end
end

function Watcher.recordToast(data)
    if type(data) == "table" then
        local kind = tostring(data.kind or "info")
        local text = tostring(data.text or data.message or "")
        pushEntry("TOAST", kind, text)
    else
        pushEntry("TOAST", "raw", tostring(data))
    end
end

function Watcher.getLogs()
    local copy = {}
    for i, entry in ipairs(ringBuffer) do
        copy[i] = entry
    end
    return copy
end

function Watcher.getFeedText(maxLines)
    local count = #ringBuffer
    if count == 0 then
        return "No Action or Toast events recorded yet."
    end
    local limit = math.min(count, maxLines or 10)
    local lines = {}
    for i = count - limit + 1, count do
        local e = ringBuffer[i]
        local detail = (#e.detail > 0) and (" (" .. e.detail .. ")") or ""
        table.insert(lines, string.format("[%s] %s %s%s", e.time, e.kind, e.name, detail))
    end
    return table.concat(lines, "\n")
end

-- ================= PROFILER =================
function Watcher.recordTiming(bucketName, durationSec)
    if type(bucketName) ~= "string" or type(durationSec) ~= "number" then
        return
    end
    local ms = durationSec * 1000
    if ms < 0 then
        ms = 0
    end
    local b = perfBuckets[bucketName]
    if not b then
        b = {
            calls = 0,
            totalMs = 0,
            maxMs = 0,
            lastMs = 0,
        }
        perfBuckets[bucketName] = b
    end
    b.calls = b.calls + 1
    b.totalMs = b.totalMs + ms
    b.lastMs = ms
    if ms > b.maxMs then
        b.maxMs = ms
    end
end

function Watcher.setPerfMetaProvider(fn)
    perfMetaProvider = type(fn) == "function" and fn or nil
end

function Watcher.setBenchmarkResults(results)
    abBenchmarkResults = type(results) == "table" and results or nil
end

function Watcher.getPerfSnapshot()
    local sumDt = 0
    local maxDt = 0
    local sortedMs = {}
    for i = 1, frameCount do
        local dt = frameSamples[i]
        if type(dt) == "number" and dt > 0 then
            sumDt = sumDt + dt
            if dt > maxDt then
                maxDt = dt
            end
            table.insert(sortedMs, dt * 1000)
        end
    end

    local count = #sortedMs
    local avgFrameMs = count > 0 and ((sumDt / count) * 1000) or 0
    local fps = avgFrameMs > 0 and (1000 / avgFrameMs) or 0
    local p95FrameMs = 0
    if count > 0 then
        table.sort(sortedMs)
        local p95Idx = math.max(1, math.min(count, math.ceil(count * 0.95)))
        p95FrameMs = sortedMs[p95Idx]
    end

    local okMem, memMb = pcall(function()
        return Stats:GetTotalMemoryUsageMb()
    end)
    local okInst, instCount = pcall(function()
        return Stats.InstanceCount
    end)

    local bucketsOut = {}
    for name, b in pairs(perfBuckets) do
        local avgMs = b.calls > 0 and (b.totalMs / b.calls) or 0
        bucketsOut[name] = {
            calls = b.calls,
            avgMs = math.round(avgMs * 1000) / 1000,
            maxMs = math.round(b.maxMs * 1000) / 1000,
            lastMs = math.round(b.lastMs * 1000) / 1000,
        }
    end

    local metaOut = nil
    if type(perfMetaProvider) == "function" then
        local okMeta, res = pcall(perfMetaProvider)
        if okMeta and type(res) == "table" then
            metaOut = res
        end
    end

    return {
        fps = math.round(fps * 10) / 10,
        avgFrameMs = math.round(avgFrameMs * 100) / 100,
        p95FrameMs = math.round(p95FrameMs * 100) / 100,
        maxFrameMs = math.round((maxDt * 1000) * 100) / 100,
        luaHeapKb = math.floor(collectgarbage("count")),
        robloxMemMb = (okMem and type(memMb) == "number") and (math.round(memMb * 100) / 100) or nil,
        instanceCount = (okInst and type(instCount) == "number") and instCount or nil,
        buckets = bucketsOut,
        meta = metaOut,
        abBenchmark = abBenchmarkResults,
    }
end

-- ================= DIAGNOSTICS =================
local STORE_IDS = { "computer", "furniture", "decor", "kitchen", "minimart", "home" }

local function roundPos(pos)
    if not pos then
        return nil
    end
    return {
        x = math.round(pos.X * 100) / 100,
        y = math.round(pos.Y * 100) / 100,
        z = math.round(pos.Z * 100) / 100,
    }
end

local function checkModuleTable(parent, name)
    local inst = parent and parent:FindFirstChild(name)
    if not inst then
        return false
    end
    local ok, mod = pcall(require, inst)
    return ok and type(mod) == "table"
end

local function collectModulesLoaded()
    local shared = ReplicatedStorage:FindFirstChild("Shared")
    local data = shared and shared:FindFirstChild("Data")
    return {
        Catalog = checkModuleTable(data, "Catalog"),
        Stores = checkModuleTable(data, "Stores"),
        Content = checkModuleTable(data, "Content"),
        GameConfig = checkModuleTable(shared, "GameConfig"),
        LifeSpots = checkModuleTable(data, "LifeSpots"),
        Life = checkModuleTable(data, "Life"),
        CatalogMahakarya = checkModuleTable(data, "CatalogMahakarya"),
        PlaceLogic = checkModuleTable(shared, "PlaceLogic"),
    }
end

local function collectStoreSpots(Movement)
    local stores = {}
    for _, storeId in ipairs(STORE_IDS) do
        local spot = Movement.findSpot("store", storeId)
        local door = spot or Movement.findStoreDoor(storeId)
        local pos = Movement.getInstancePosition(door)
        stores[storeId] = {
            foundBySpot = spot ~= nil,
            foundByFallback = (spot == nil and door ~= nil),
            fullName = door and door:GetFullName() or nil,
            pos = roundPos(pos),
        }
    end
    return stores
end

local function collectShelvesSummary(snap)
    local summary = {}
    local shelves = type(snap) == "table" and type(snap.shops) == "table" and snap.shops.shelves or nil
    if type(shelves) ~= "table" then
        return summary
    end
    for storeId, shelf in pairs(shelves) do
        if type(shelf) == "table" then
            local distinct, totalQty = 0, 0
            for _, qty in pairs(shelf) do
                if type(qty) == "number" and qty > 0 then
                    distinct = distinct + 1
                    totalQty = totalQty + qty
                end
            end
            summary[storeId] = {
                distinctItems = distinct,
                totalQty = totalQty,
            }
        end
    end
    return summary
end

local function collectClientLifeSummary(Movement)
    local items = {}
    local clientLife = Workspace:FindFirstChild("ClientLife")
    if not clientLife then
        return items
    end
    for _, child in ipairs(clientLife:GetChildren()) do
        local prompts = {}
        for _, desc in ipairs(child:GetDescendants()) do
            if desc:IsA("ProximityPrompt") then
                table.insert(prompts, {
                    name = desc.Name,
                    enabled = desc.Enabled,
                    actionText = desc.ActionText,
                    objectText = desc.ObjectText,
                    maxDistance = desc.MaxActivationDistance,
                    pos = roundPos(Movement.getPromptPosition(desc)),
                })
            end
        end
        table.insert(items, {
            name = child.Name,
            className = child.ClassName,
            idAttr = child:GetAttribute("Id") or child:GetAttribute("GiftId") or child:GetAttribute("CardId"),
            kindAttr = child:GetAttribute("Kind") or child:GetAttribute("Type"),
            pos = roundPos(Movement.getInstancePosition(child)),
            prompts = prompts,
        })
    end
    return items
end

local function collectLotPrompts(Movement)
    local list = {}
    local lotFolder = Movement.getMyLotFolder()
    if not lotFolder then
        return list
    end
    local char = LocalPlayer and LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local rootPos = root and root.Position

    for _, inst in ipairs(lotFolder:GetDescendants()) do
        if inst:IsA("ProximityPrompt") then
            local pos = Movement.getPromptPosition(inst)
            local dist = (pos and rootPos) and (pos - rootPos).Magnitude or -1
            table.insert(list, {
                name = inst.Name,
                actionText = inst.ActionText,
                objectText = inst.ObjectText,
                enabled = inst.Enabled,
                maxDistance = inst.MaxActivationDistance,
                lotId = inst:GetAttribute("LotId"),
                visitor = inst:GetAttribute("Visitor"),
                kind = inst:GetAttribute("Kind"),
                id = inst:GetAttribute("Id"),
                parent = inst.Parent and inst.Parent:GetFullName() or "",
                distance = math.round(dist * 100) / 100,
                pos = roundPos(pos),
            })
        end
    end
    return list
end

local function collectByteSummary(Movement, playerPos)
    local container = Workspace:FindFirstChild("ProfessorByte")
    if not container then
        local map = Workspace:FindFirstChild("Map")
        local town = map and map:FindFirstChild("Town")
        container = town and town:FindFirstChild("ProfessorByte")
    end
    if not container then
        return { present = false }
    end

    local npc = container:FindFirstChild("Professor Byte")
    local lab = container:FindFirstChild("byte_lab")
    local npcPos = Movement.getInstancePosition(npc or lab or container)
    local labPos = lab and Movement.getInstancePosition(lab) or nil

    local lookVec = nil
    if npc then
        if npc:IsA("Model") and npc.PrimaryPart then
            lookVec = npc.PrimaryPart.CFrame.LookVector
        elseif npc:IsA("BasePart") then
            lookVec = npc.CFrame.LookVector
        elseif npc:IsA("Model") then
            local ok, pivot = pcall(function()
                return npc:GetPivot()
            end)
            if ok and typeof(pivot) == "CFrame" then
                lookVec = pivot.LookVector
            end
        end
    end

    local promptInst = nil
    for _, desc in ipairs(container:GetDescendants()) do
        if desc:IsA("ProximityPrompt") then
            promptInst = desc
            if desc.Enabled then
                break
            end
        end
    end

    local promptInfo = nil
    if promptInst then
        promptInfo = {
            pos = roundPos(Movement.getPromptPosition(promptInst)),
            maxDistance = promptInst.MaxActivationDistance,
            enabled = promptInst.Enabled,
            parent = promptInst.Parent and promptInst.Parent:GetFullName() or nil,
        }
    end

    return {
        present = true,
        containerPath = container:GetFullName(),
        npcPos = roundPos(npcPos),
        npcLook = roundPos(lookVec),
        labPos = roundPos(labPos),
        distToPlayer = (npcPos and playerPos) and (math.round((npcPos - playerPos).Magnitude * 100) / 100) or nil,
        prompt = promptInfo,
    }
end

local function ensureDiagDir()
    if type(makefolder) ~= "function" then
        return
    end
    pcall(makefolder, HUB_DIR)
    pcall(makefolder, DIAG_DIR)
end

function Watcher.dumpDiagnostics(snap)
    local Movement = require("movement")
    local char = LocalPlayer and LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local pos = root and root.Position

    local snapSlice = nil
    local lifeSummary = nil
    if type(snap) == "table" then
        snapSlice = {
            money = snap.money,
            level = snap.level,
            day = snap.day,
            open = snap.open,
            plus = snap.plus,
            stock = snap.stock,
            shops = snap.shops,
            byte = snap.byte,
            life = snap.life,
            orders = snap.orders,
            menu = snap.menu,
        }
        if type(snap.life) == "table" then
            lifeSummary = {
                gifts = snap.life.gifts,
                cardsOut = snap.life.cardsOut,
                active = snap.life.active,
            }
        end
    end

    local payload = {
        exportedAt = os.date("%Y-%m-%d %H:%M:%S"),
        lotId = LocalPlayer and LocalPlayer:GetAttribute("LotId"),
        playerPos = roundPos(pos),
        modulesLoaded = collectModulesLoaded(),
        stores = collectStoreSpots(Movement),
        shelvesSummary = collectShelvesSummary(snap),
        lifeSummary = lifeSummary,
        clientLife = collectClientLifeSummary(Movement),
        byteWorld = collectByteSummary(Movement, pos),
        prompts = collectLotPrompts(Movement),
        perf = Watcher.getPerfSnapshot(),
        snap = snapSlice,
        logs = Watcher.getLogs(),
        byteHistory = byteHistory,
    }

    local ok, encoded = pcall(function()
        return HttpService:JSONEncode(payload)
    end)
    if not ok or not encoded then
        return false, "JSONEncode failed"
    end

    if not writefile then
        return false, "writefile unavailable"
    end

    ensureDiagDir()

    local wrote = pcall(writefile, DIAG_REL_PATH, encoded)
    if wrote then
        return true, DIAG_FULL_PATH
    end

    local wroteFull = pcall(writefile, DIAG_FULL_PATH, encoded)
    if wroteFull then
        return true, DIAG_FULL_PATH
    end

    return false, "writefile failed"
end

function Watcher.destroy()
    if renderSteppedConn then
        pcall(function()
            renderSteppedConn:Disconnect()
        end)
        renderSteppedConn = nil
    end
    for i = 1, FRAME_SAMPLE_CAP do
        frameSamples[i] = 0
    end
    frameIdx = 0
    frameCount = 0
    perfBuckets = {}
    perfMetaProvider = nil
    abBenchmarkResults = nil
    ringBuffer = {}
    byteHistory = {}
    ringSeq = 0
    Watcher.ringSeq = 0
end

return Watcher
