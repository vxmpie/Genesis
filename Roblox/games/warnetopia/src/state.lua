-- ================= SERVICES =================
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ================= MODULES =================
local Watcher = require("watcher")

-- ================= STATE MODULE =================
local State = {
    snap = nil,
    lastAssign = nil,
    lastAssignAt = 0,
    lastDayReport = nil,
    lastPlaceResult = nil,
    lastToast = nil,
    lastTutorial = nil,
    connections = {},
    lastSent = {},
    running = true,
    paused = false,
    doingText = "Idle",
    lastActionAt = 0,
    assignSuppressed = false,
    suppressedAssignConns = {},
    ownAssignFn = nil,
    assignHandler = nil,
    dayReportSuppressed = false,
    suppressedDayReportConns = {},
    ownDayReportFn = nil,
    dayReportHandler = nil,
    sessionStartClock = os.clock(),
    initialMoney = nil,
    rareSnipes = 0,
    lastSnipeName = nil,
    itemsBought = 0,
    questsDone = 0,
    mahakaryaClaimed = 0,
}

local LocalPlayer = Players.LocalPlayer
local Remotes = ReplicatedStorage:WaitForChild("Remotes", 15)
local ActionRemote = Remotes and Remotes:WaitForChild("Action", 10)

local function bindRemote(name, handler)
    if not Remotes then
        return nil
    end
    local remote = Remotes:FindFirstChild(name)
    if remote and remote:IsA("RemoteEvent") then
        local conn = remote.OnClientEvent:Connect(handler)
        table.insert(State.connections, conn)
        return conn
    end
    return nil
end

local function isOwnConnection(conn, ownFn)
    if not conn then
        return false
    end
    local ok, fn = pcall(function()
        return conn.Function
    end)
    return ok and fn ~= nil and fn == ownFn
end

local function setRemoteSuppress(remoteName, enabled, flagKey, listKey, ownFn)
    local want = enabled == true
    if want then
        if State[flagKey] then
            return
        end
        State[flagKey] = true
        local remote = Remotes and Remotes:FindFirstChild(remoteName)
        if remote and remote:IsA("RemoteEvent") and type(getconnections) == "function" then
            local ok, conns = pcall(getconnections, remote.OnClientEvent)
            if ok and type(conns) == "table" then
                for _, conn in ipairs(conns) do
                    if not isOwnConnection(conn, ownFn) then
                        pcall(function()
                            if conn.Enabled ~= false and type(conn.Disable) == "function" then
                                conn:Disable()
                                table.insert(State[listKey], conn)
                            end
                        end)
                    end
                end
            end
        end
        return
    end

    if not State[flagKey] and #State[listKey] == 0 then
        return
    end
    State[flagKey] = false
    for _, conn in ipairs(State[listKey]) do
        pcall(function()
            if type(conn.Enable) == "function" then
                conn:Enable()
            end
        end)
    end
    State[listKey] = {}
    local remote = Remotes and Remotes:FindFirstChild(remoteName)
    if remote and remote:IsA("RemoteEvent") and type(getconnections) == "function" then
        local ok, conns = pcall(getconnections, remote.OnClientEvent)
        if ok and type(conns) == "table" then
            for _, conn in ipairs(conns) do
                if not isOwnConnection(conn, ownFn) then
                    pcall(function()
                        if type(conn.Enable) == "function" then
                            conn:Enable()
                        end
                    end)
                end
            end
        end
    end
end

local function isAssignModalFrame(modal)
    for _, desc in ipairs(modal:GetDescendants()) do
        if desc:IsA("TextLabel") or desc:IsA("TextButton") then
            local lower = string.lower(desc.Text or "")
            if string.find(lower, "assign", 1, true)
                or string.find(lower, "pilih", 1, true)
                or string.find(lower, "station", 1, true)
                or string.find(lower, "otomatis", 1, true)
            then
                return true
            end
        end
    end
    return false
end

local function isDayReportModalFrame(modal)
    for _, desc in ipairs(modal:GetDescendants()) do
        if desc:IsA("TextLabel") or desc:IsA("TextButton") then
            local lower = string.lower(desc.Text or "")
            if string.find(lower, "day report", 1, true)
                or string.find(lower, "laporan hari", 1, true)
                or string.find(lower, "next day", 1, true)
                or string.find(lower, "hari berikutnya", 1, true)
                or string.find(lower, "lanjut", 1, true)
            then
                return true
            end
        end
    end
    return false
end

function State.setAssignHandler(fn)
    State.assignHandler = type(fn) == "function" and fn or nil
end

function State.setAssignSuppress(enabled)
    setRemoteSuppress("OpenAssign", enabled, "assignSuppressed", "suppressedAssignConns", State.ownAssignFn)
end

function State.setDayReportHandler(fn)
    State.dayReportHandler = type(fn) == "function" and fn or nil
end

function State.setDayReportSuppress(enabled)
    setRemoteSuppress("DayReport", enabled, "dayReportSuppressed", "suppressedDayReportConns", State.ownDayReportFn)
end

function State.init()
    State.running = true
    State.sessionStartClock = os.clock()
    State.initialMoney = nil
    State.rareSnipes = 0
    State.lastSnipeName = nil
    State.itemsBought = 0
    State.questsDone = 0
    State.mahakaryaClaimed = 0

    bindRemote("Snapshot", function(snap)
        if type(snap) == "table" then
            State.snap = snap
            if State.initialMoney == nil and type(snap.money) == "number" then
                State.initialMoney = snap.money
            end
        end
    end)

    State.ownAssignFn = function(data)
        State.lastAssign = data
        State.lastAssignAt = os.clock()
        if State.assignHandler then
            pcall(State.assignHandler, data)
        end
    end
    bindRemote("OpenAssign", State.ownAssignFn)

    State.ownDayReportFn = function(data)
        State.lastDayReport = data
        if State.dayReportHandler then
            pcall(State.dayReportHandler, data)
        end
    end
    bindRemote("DayReport", State.ownDayReportFn)

    bindRemote("PlaceResult", function(data)
        State.lastPlaceResult = data
    end)

    bindRemote("Toast", function(data)
        State.lastToast = data
        Watcher.recordToast(data)
    end)

    bindRemote("Tutorial", function(data)
        State.lastTutorial = data
    end)
end

function State.setPaused(paused)
    State.paused = paused == true
    if State.paused then
        State.doingText = "Paused"
        State.setAssignSuppress(false)
        State.setDayReportSuppress(false)
    elseif State.doingText == "Paused" then
        State.doingText = "Idle"
    end
end

function State.setDoing(text)
    if type(text) == "string" and #text > 0 then
        State.doingText = text
        State.lastActionAt = os.clock()
    end
end

function State.dismissAssignModal()
    if not LocalPlayer then
        return false
    end
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui then
        return false
    end

    local dismissed = false
    local warnetUi = playerGui:FindFirstChild("WarnetopiaUI")
    if warnetUi then
        for _, child in ipairs(warnetUi:GetChildren()) do
            if child.Name == "Modal" and isAssignModalFrame(child) then
                if child:IsA("GuiObject") then
                    child.Visible = false
                end
                pcall(function()
                    child:Destroy()
                end)
                dismissed = true
            end
        end
    end

    for _, gui in ipairs(playerGui:GetChildren()) do
        if gui:IsA("ScreenGui") and gui.Name == "OpenAssign" then
            gui.Enabled = false
            pcall(function()
                gui:Destroy()
            end)
            dismissed = true
        end
    end

    return dismissed
end

function State.dismissDayReportModal()
    if not LocalPlayer then
        return false
    end
    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui then
        return false
    end

    local dismissed = false
    local warnetUi = playerGui:FindFirstChild("WarnetopiaUI")
    if warnetUi then
        for _, child in ipairs(warnetUi:GetChildren()) do
            if child.Name == "Modal" and isDayReportModalFrame(child) then
                if child:IsA("GuiObject") then
                    child.Visible = false
                end
                pcall(function()
                    child:Destroy()
                end)
                dismissed = true
            end
        end
    end

    for _, gui in ipairs(playerGui:GetChildren()) do
        if gui:IsA("ScreenGui") and (gui.Name == "DayReport" or gui.Name == "DayReportGui") then
            gui.Enabled = false
            pcall(function()
                gui:Destroy()
            end)
            dismissed = true
        end
    end

    return dismissed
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

    local body = payload or {}
    local ok = pcall(function()
        ActionRemote:FireServer(actionName, body)
    end)
    if ok then
        Watcher.recordAction(actionName, body)
    end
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

function State.getTomorrowBill(snap)
    local target = snap or State.snap
    if type(target) ~= "table" or type(target.bills) ~= "table" then
        return 0
    end
    local b = target.bills
    return (tonumber(b.rent) or 0)
        + (tonumber(b.internet) or 0)
        + (tonumber(b.salaries) or 0)
        + (tonumber(b.power) or 0)
end

function State.formatMoney(amount)
    local n = math.round(tonumber(amount) or 0)
    local neg = n < 0
    local str = tostring(math.abs(n))
    local rev = string.reverse(str)
    local grouped = string.gsub(rev, "(%d%d%d)", "%1,")
    local out = string.reverse(grouped)
    if string.sub(out, 1, 1) == "," then
        out = string.sub(out, 2)
    end
    return (neg and "-$" or "$") .. out
end

function State.canAfford(cost, keepReserve)
    local money = State.getMoney()
    local reserve = tonumber(keepReserve) or 0
    local price = tonumber(cost) or 0
    return (money - price) >= reserve
end

function State.recordSnipe(itemName)
    State.rareSnipes = (State.rareSnipes or 0) + 1
    if type(itemName) == "string" and #itemName > 0 then
        State.lastSnipeName = itemName
    end
end

function State.recordBuy(qty)
    State.itemsBought = (State.itemsBought or 0) + (tonumber(qty) or 1)
end

function State.recordQuest()
    State.questsDone = (State.questsDone or 0) + 1
end

function State.recordMahakaryaClaim()
    State.mahakaryaClaimed = (State.mahakaryaClaimed or 0) + 1
end

function State.resetSessionStats()
    State.sessionStartClock = os.clock()
    State.initialMoney = State.getMoney()
    State.rareSnipes = 0
    State.lastSnipeName = nil
    State.itemsBought = 0
    State.questsDone = 0
    State.mahakaryaClaimed = 0
end

local function formatUptime(sec)
    local total = math.max(0, math.floor(tonumber(sec) or 0))
    local h = total // 3600
    local m = (total % 3600) // 60
    local s = total % 60
    return string.format("%02d:%02d:%02d", h, m, s)
end

local function computeTodayNet(snap)
    local todayIncome = 0
    local todayExpense = 0
    if type(snap) == "table" and type(snap.today) == "table" then
        if type(snap.today.income) == "table" then
            for _, v in pairs(snap.today.income) do
                if type(v) == "number" then
                    todayIncome = todayIncome + v
                end
            end
        end
        if type(snap.today.expense) == "table" then
            for _, v in pairs(snap.today.expense) do
                if type(v) == "number" then
                    todayExpense = todayExpense + v
                end
            end
        end
    end
    return todayIncome - todayExpense
end

function State.getTelemetryRichText(privacyMode)
    local snap = State.snap
    if type(snap) ~= "table" then
        return '<font color="#F5B82E"><b>[SYNCING]</b></font> Waiting for Warnetopia Snapshot...'
    end

    local statusTag = State.paused
        and '<font color="#F87171"><b>[PAUSED]</b></font>'
        or '<font color="#4ADE80"><b>[ACTIVE]</b></font>'
    local dayNum = tonumber(snap.day) or 1
    local levelNum = tonumber(snap.level) or 1
    local openTag = snap.open
        and '<font color="#4ADE80">Open</font>'
        or '<font color="#F87171">Closed</font>'

    local curMoney = tonumber(snap.money) or 0
    local startMoney = State.initialMoney ~= nil and State.initialMoney or curMoney
    local sessionNet = curMoney - startMoney
    local elapsedSec = math.max(1, os.clock() - (State.sessionStartClock or os.clock()))
    local cashPerHr = elapsedSec >= 10 and (sessionNet / (elapsedSec / 3600)) or 0
    local uptimeStr = formatUptime(elapsedSec)
    local todayNet = computeTodayNet(snap)
    local tomorrowBill = State.getTomorrowBill(snap)

    local cashStr = privacyMode == true and "HIDDEN" or State.formatMoney(curMoney)
    local netColor = sessionNet >= 0 and "#4ADE80" or "#F87171"
    local netSign = sessionNet > 0 and "+" or ""
    local netStr = privacyMode == true and "HIDDEN" or (netSign .. State.formatMoney(sessionNet))
    local rateStr = privacyMode == true and "HIDDEN" or (State.formatMoney(cashPerHr) .. "/hr")
    local todayColor = todayNet >= 0 and "#4ADE80" or "#F87171"
    local todaySign = todayNet > 0 and "+" or ""
    local todayStr = privacyMode == true and "HIDDEN" or (todaySign .. State.formatMoney(todayNet))
    local billStr = privacyMode == true and "HIDDEN" or State.formatMoney(tomorrowBill)

    local queueCount = type(snap.queue) == "table" and #snap.queue or 0
    local trashCount = 0
    if type(snap.trash) == "table" then
        trashCount = #snap.trash
    elseif type(snap.trashCount) == "number" then
        trashCount = snap.trashCount
    end

    local playingCount = 0
    local brokenCount = 0
    local stationCount = 0
    if type(snap.stations) == "table" then
        stationCount = #snap.stations
        for _, st in ipairs(snap.stations) do
            if type(st) == "table" then
                if st.playing then
                    playingCount = playingCount + 1
                end
                if st.broken then
                    brokenCount = brokenCount + 1
                end
            end
        end
    end

    local doing = State.paused and "PAUSED" or (State.doingText or "Idle")
    if not State.paused and State.lastActionAt > 0 and (os.clock() - State.lastActionAt) > 6 then
        doing = "Idle"
    end

    return string.format(
        '%s Day %d | Lv.%d | Cafe: %s | Up: %s\nCash: <font color="#F5B82E"><b>%s</b></font> | Net: <font color="%s">%s</font>\nRate: <font color="#60A5FA">%s</font> | Today: <font color="%s">%s</font> | Bill: %s\nSnipes: <font color="#C084FC">%d</font> | MK Claimed: <font color="#F5B82E">%d</font>\nQueue: %d | Playing: %d/%d | Trash: %d | Broken: %d\nDoing: <font color="#D1D5DB">%s</font>',
        statusTag,
        dayNum,
        levelNum,
        openTag,
        uptimeStr,
        cashStr,
        netColor,
        netStr,
        rateStr,
        todayColor,
        todayStr,
        billStr,
        State.rareSnipes or 0,
        State.mahakaryaClaimed or 0,
        queueCount,
        playingCount,
        stationCount,
        trashCount,
        brokenCount,
        doing
    )
end

function State.getStatusSummary()
    local snap = State.snap
    if type(snap) ~= "table" then
        return "Waiting for Warnetopia Snapshot..."
    end

    local cashStr = State.formatMoney(snap.money or 0)
    local levelNum = tonumber(snap.level) or 1
    local dayNum = tonumber(snap.day) or 1
    local openStr = snap.open and "Open" or "Closed"
    local queueCount = type(snap.queue) == "table" and #snap.queue or 0

    local playingCount = 0
    local stationCount = 0
    if type(snap.stations) == "table" then
        stationCount = #snap.stations
        for _, st in ipairs(snap.stations) do
            if type(st) == "table" and st.playing then
                playingCount = playingCount + 1
            end
        end
    end

    local ratingNum = math.round((tonumber(snap.rep) or 0) * 10) / 10

    local todayIncome = 0
    local todayExpense = 0
    if type(snap.today) == "table" then
        if type(snap.today.income) == "table" then
            for _, v in pairs(snap.today.income) do
                if type(v) == "number" then
                    todayIncome = todayIncome + v
                end
            end
        end
        if type(snap.today.expense) == "table" then
            for _, v in pairs(snap.today.expense) do
                if type(v) == "number" then
                    todayExpense = todayExpense + v
                end
            end
        end
    end

    local todayNet = todayIncome - todayExpense
    local doing = State.paused and "PAUSED" or (State.doingText or "Idle")
    if not State.paused and State.lastActionAt > 0 and (os.clock() - State.lastActionAt) > 6 then
        doing = "Idle"
    end

    return string.format(
        "Cash: %s | Level: %d | Day: %d\nCafe: %s | Queue: %d | Playing: %d/%d\nRating: %.1f | Today Net: %s\nDoing: %s",
        cashStr,
        levelNum,
        dayNum,
        openStr,
        queueCount,
        playingCount,
        stationCount,
        ratingNum,
        State.formatMoney(todayNet),
        doing
    )
end

function State.destroy()
    State.running = false
    State.assignHandler = nil
    State.dayReportHandler = nil
    State.setAssignSuppress(false)
    State.setDayReportSuppress(false)
    for _, conn in ipairs(State.connections) do
        pcall(function()
            conn:Disconnect()
        end)
    end
    State.connections = {}
end

return State
