-- ================= SERVICES =================
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- ================= MODULE =================
local Blink = require("blink")

local Watcher = {}
local MAX_LOGS = 40
local DIAG_FILENAME = "warnetopia_diag.json"
local DIAG_FULL_PATH = "/storage/emulated/0/Delta/Workspace/" .. DIAG_FILENAME

local LocalPlayer = Players.LocalPlayer
local ringBuffer = {}
local ringSeq = 0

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
    if #joined > 72 then
        joined = string.sub(joined, 1, 69) .. "..."
    end
    return joined
end

local function pushEntry(kind, name, detail)
    ringSeq = ringSeq + 1
    table.insert(ringBuffer, {
        seq = ringSeq,
        clock = os.clock(),
        time = os.date("%H:%M:%S"),
        kind = kind,
        name = tostring(name or ""),
        detail = tostring(detail or ""),
    })
    while #ringBuffer > MAX_LOGS do
        table.remove(ringBuffer, 1)
    end
end

function Watcher.recordAction(actionName, payload)
    pushEntry("ACT", actionName, formatPayload(payload))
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

local function collectLotPrompts()
    local list = {}
    local char = LocalPlayer and LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local rootPos = root and root.Position

    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("ProximityPrompt") and Blink.isPromptOnMyLot(inst) then
            local pos = Blink.getPromptPosition(inst)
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
                pos = pos and { x = math.round(pos.X * 100) / 100, y = math.round(pos.Y * 100) / 100, z = math.round(pos.Z * 100) / 100 } or nil,
            })
        end
    end
    return list
end

function Watcher.dumpDiagnostics(snap)
    local char = LocalPlayer and LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local pos = root and root.Position

    local snapSlice = nil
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
    end

    local payload = {
        exportedAt = os.date("%Y-%m-%d %H:%M:%S"),
        lotId = LocalPlayer and LocalPlayer:GetAttribute("LotId"),
        playerPos = pos and { x = math.round(pos.X * 100) / 100, y = math.round(pos.Y * 100) / 100, z = math.round(pos.Z * 100) / 100 } or nil,
        prompts = collectLotPrompts(),
        snap = snapSlice,
        logs = Watcher.getLogs(),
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

    local wrote = pcall(writefile, DIAG_FILENAME, encoded)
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
    ringBuffer = {}
    ringSeq = 0
end

return Watcher
