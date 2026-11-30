-- ================= SERVICES =================
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ================= STATE MODULE =================
local State = {
    snap = nil,
    lastAssign = nil,
    lastDayReport = nil,
    lastPlaceResult = nil,
    lastToast = nil,
    lastTutorial = nil,
    connections = {},
    lastSent = {},
    running = true,
}

local Remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
local ActionRemote = Remotes and Remotes:WaitForChild("Action", 10)

local function bindRemote(name, handler)
    if not Remotes then
        return
    end
    local remote = Remotes:FindFirstChild(name)
    if remote and remote:IsA("RemoteEvent") then
        local conn = remote.OnClientEvent:Connect(handler)
        table.insert(State.connections, conn)
    end
end

function State.init()
    State.running = true

    bindRemote("Snapshot", function(snap)
        if type(snap) == "table" then
            State.snap = snap
        end
    end)

    bindRemote("OpenAssign", function(data)
        State.lastAssign = data
    end)

    bindRemote("DayReport", function(data)
        State.lastDayReport = data
    end)

    bindRemote("PlaceResult", function(data)
        State.lastPlaceResult = data
    end)

    bindRemote("Toast", function(data)
        State.lastToast = data
    end)

    bindRemote("Tutorial", function(data)
        State.lastTutorial = data
    end)
end

function State.send(actionName, payload, cooldownSec)
    if not State.running or not ActionRemote then
        return false
    end

    local cd = cooldownSec or 0.35
    local now = os.clock()
    local prev = State.lastSent[actionName]
    if prev and (now - prev) < cd then
        return false
    end
    State.lastSent[actionName] = now

    local ok = pcall(function()
        ActionRemote:FireServer(actionName, payload or {})
    end)
    return ok
end

function State.getMoney()
    local snap = State.snap
    if type(snap) == "table" and type(snap.money) == "number" then
        return snap.money
    end
    return 0
end

function State.getLevel()
    local snap = State.snap
    if type(snap) == "table" and type(snap.level) == "number" then
        return snap.level
    end
    return 1
end

function State.canAfford(cost, keepReserve)
    local money = State.getMoney()
    local reserve = tonumber(keepReserve) or 0
    local price = tonumber(cost) or 0
    return (money - price) >= reserve
end

function State.destroy()
    State.running = false
    for _, conn in ipairs(State.connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    State.connections = {}
end

return State
