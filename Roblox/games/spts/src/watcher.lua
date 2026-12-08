-- --- Services ---
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local Stats = game:GetService("Stats")
local Workspace = game:GetService("Workspace")

-- --- Modules ---
local Registry = require("registry")
local State = require("state")
local okBi, BuildInfo = pcall(require, "build_info")

-- --- Constants ---
local HUB_DIR = "GenesisHub"
local DIAG_DIR = "GenesisHub/diagnostics"
local DIAG_PATH = "GenesisHub/diagnostics/spts_diag.json"
local AUTO_DUMP_INTERVAL = 30
local MAX_ACTIONS = 40
local FPS_SLOTS = 60

-- --- Module ---
local Watcher = {}

local frameTimes = {}
local frameIdx = 0
local frameCount = 0
local renderConn = nil
local buckets = {}
local recentActions = {}
local lastDumpAt = 0
local perfMetaProvider = nil

-- --- Helpers ---
local function ensureDirs()
    if type(makefolder) == "function" then
        pcall(makefolder, HUB_DIR)
        pcall(makefolder, DIAG_DIR)
    end
end

local function computeFps()
    if frameCount == 0 then
        return 0
    end
    local sum = 0
    for i = 1, frameCount do
        sum = sum + (frameTimes[i] or 0)
    end
    if sum <= 0 then
        return 0
    end
    return math.floor((frameCount / sum) + 0.5)
end

local function getRamMB()
    local ok, mem = pcall(function()
        return Stats:GetTotalMemoryUsageMb()
    end)
    if ok and type(mem) == "number" then
        return math.floor(mem * 10) / 10
    end
    return 0
end

-- --- Public API ---
function Watcher.init()
    if renderConn then
        return
    end
    renderConn = RunService.RenderStepped:Connect(function(dt)
        frameIdx = (frameIdx % FPS_SLOTS) + 1
        frameTimes[frameIdx] = dt
        if frameCount < FPS_SLOTS then
            frameCount = frameCount + 1
        end
    end)
end

function Watcher.recordTiming(bucket, elapsedSec)
    local b = buckets[bucket]
    if not b then
        b = { count = 0, totalMs = 0, maxMs = 0 }
        buckets[bucket] = b
    end
    local ms = (tonumber(elapsedSec) or 0) * 1000
    b.count = b.count + 1
    b.totalMs = b.totalMs + ms
    if ms > b.maxMs then
        b.maxMs = ms
    end
end

function Watcher.recordAction(tag, detail)
    local msg = string.sub(tostring(detail or ""), 1, 160)
    table.insert(recentActions, {
        t = os.date("%H:%M:%S"),
        tag = tostring(tag or "SYS"),
        detail = msg,
    })
    if #recentActions > MAX_ACTIONS then
        table.remove(recentActions, 1)
    end
end

function Watcher.getRecentActions()
    return recentActions
end

function Watcher.getRecentActionsText(limit)
    local maxLines = tonumber(limit) or 8
    local total = #recentActions
    if total == 0 then
        return "No actions recorded yet."
    end
    local lines = {}
    local startIdx = math.max(1, total - maxLines + 1)
    for i = total, startIdx, -1 do
        local entry = recentActions[i]
        table.insert(lines, string.format("[%s] [%s] %s", tostring(entry.t), tostring(entry.tag), tostring(entry.detail)))
    end
    return table.concat(lines, "\n")
end

function Watcher.setPerfMetaProvider(fn)
    perfMetaProvider = fn
end

function Watcher.getPerfSnapshot()
    local bucketSummary = {}
    for k, b in pairs(buckets) do
        bucketSummary[k] = {
            count = b.count,
            avgMs = b.count > 0 and (math.floor((b.totalMs / b.count) * 100) / 100) or 0,
            maxMs = math.floor(b.maxMs * 100) / 100,
        }
    end
    local okInst, instCount = pcall(function()
        return #Workspace:GetChildren()
    end)
    return {
        fps = computeFps(),
        ramMB = getRamMB(),
        workspaceChildren = okInst and instCount or 0,
        buckets = bucketSummary,
    }
end

function Watcher.dumpNow()
    if type(writefile) ~= "function" then
        return false, "writefile unavailable"
    end
    ensureDirs()
    local data = State.getClientData()
    local nextQuestSummary = "N/A"
    local qInfo = Registry.getQuestInfo()
    local nextNo = State.getStat("MainQuestNo") + 1
    local nextQ = type(qInfo) == "table" and (qInfo[nextNo] or qInfo[tostring(nextNo)]) or nil
    if type(nextQ) == "table" and type(Registry.parseMainQuestReqs) == "function" then
        local reqs = Registry.parseMainQuestReqs(nextQ)
        local parts = {}
        for _, r in ipairs(reqs) do
            table.insert(parts, string.format("%s %s/%s", tostring(r.statCode or r.key), State.formatNumber(r.current), State.formatNumber(r.req)))
        end
        nextQuestSummary = string.format("#%d: %s", nextNo, #parts > 0 and table.concat(parts, ", ") or "None")
    end

    local payload = {
        app = "SPTS",
        version = (okBi and type(BuildInfo) == "table" and BuildInfo.version) or "v2",
        commit = (okBi and type(BuildInfo) == "table" and BuildInfo.commit) or "dev",
        timestamp = os.date("%Y-%m-%d %H:%M:%S"),
        placeId = game.PlaceId,
        gameId = game.GameId,
        stats = State.getAllStats(),
        rankName = State.getRankName(),
        nextQuestSummary = nextQuestSummary,
        rates = State.getSessionRates(),
        activeMode = State.activeMode,
        doing = State.doing,
        currentZone = State.currentZone,
        combatTarget = State.combatTarget,
        equippedWeight = data and data.EquippedWeight or nil,
        equippedDumbbell = data and (data.EquippedFSWeight or data.FSWeight) or nil,
        equippedChain = data and (data.EquippedBTWeight or data.BTWeight) or nil,
        mobKills = State.mobKills,
        deaths = State.deaths,
        griefDeaths = State.griefDeaths,
        proxDodgeCount = State.proxDodgeCount,
        evading = State.isEvading,
        remoteCount = State.remoteCount,
        discoveredCounts = Registry.getDiscoveredCounts(),
        perf = Watcher.getPerfSnapshot(),
        meta = (type(perfMetaProvider) == "function") and select(2, pcall(perfMetaProvider)) or nil,
        recentActions = recentActions,
    }
    local okEnc, json = pcall(function()
        return HttpService:JSONEncode(payload)
    end)
    if not okEnc or type(json) ~= "string" then
        return false, "JSONEncode failed"
    end
    local okWrite, err = pcall(writefile, DIAG_PATH, json)
    if okWrite then
        lastDumpAt = os.clock()
        return true, DIAG_PATH
    end
    return false, tostring(err)
end

function Watcher.stepAutoDump()
    if (os.clock() - lastDumpAt) >= AUTO_DUMP_INTERVAL then
        Watcher.dumpNow()
    end
end

function Watcher.destroy()
    if renderConn then
        pcall(function()
            renderConn:Disconnect()
        end)
        renderConn = nil
    end
    perfMetaProvider = nil
end

return Watcher
